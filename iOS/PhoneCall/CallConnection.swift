import CallCore
import PairKit
import Foundation
import Network

/// Phone side of the connection: handshake first; media only after the Mac proves it holds the
/// same pairing key (and the phone proves it too).
final class CallConnection: @unchecked Sendable {
    var onProgress: ((String) -> Void)?
    private var opening = RelayOpening()
    var onFrame: ((Frame) -> Void)?
    /// `codeRefused`: the other side answered, but with a different pairing code.
    var onClosed: ((_ reason: String, _ codeRefused: Bool) -> Void)?

    private enum Phase {
        case entering(CodeExchange)
        case awaitingServerHello(ClientHandshake)
        case ready(SecureChannel)
        case closed
    }

    let link: CallLink
    var metered: Bool {
        guard let path = link.connection.currentPath else { return true }
        return path.isExpensive || path.isConstrained || path.usesInterfaceType(.cellular)
    }
    private let queue = DispatchQueue(label: "call-connection")
    private var phase: Phase
    private var deframer = StreamDeframer(maxBlobSize: HandshakeLimits.maxHandshakeBlob)
    private var liveness = LivenessMonitor()
    private var pingTimer: DispatchSourceTimer?
    private var pendingAudio = 0
    private var networkAudio: NetworkAudio?
    private var compressed = false

    /// How long to wait for the Mac's answer before giving up on this route.
    private let answerTimeout: TimeInterval

    init(link: CallLink, pairing: PairingKey, answerTimeout: TimeInterval = HandshakeLimits.handshakeTimeout) {
        self.link = link
        self.answerTimeout = answerTimeout
        phase = .awaitingServerHello(ClientHandshake(pairing: pairing))
    }

    init(link: CallLink, code: PairDigits, service: PairAdvertisement, answerTimeout: TimeInterval) throws {
        guard link.kind == .direct else { throw PairingError.badCode }
        self.link = link
        self.answerTimeout = answerTimeout
        phase = .entering(try CodeExchange(.phone, code: code, service: service))
    }

    private var failureText: String {
        link.kind == .relay
            ? opening.failure.message
            : "Mac не ответил. Проверьте Wi-Fi, разрешение на локальную сеть и фоновую службу."
    }

    private func networkState(_ state: NWConnection.State) {
        if case .closed = phase { return }
        switch state {
        case .ready:
            guard opening.openOnce() else { return }
            if link.kind == .relay { onProgress?("Сервер на связи. Жду Mac…") }
            switch phase {
            case .entering(let exchange): write(exchange.hello)
            case .awaitingServerHello(let handshake): write(handshake.clientHello())
            default: break
            }
        case .failed(let error), .waiting(let error):
            let waiting: Bool
            if case .waiting = state { waiting = true } else { waiting = false }
            if link.kind == .direct {
                // Initial local network permission can present an iOS sheet.
                if !waiting || answerTimeout < 9 || opening.ready { fail(failureText) }
                return
            }
            if opening.ready {
                if case .ready = phase { fail("Соединение с Mac потеряно.") }
                else { fail(failureText) }
                return
            }
            let cause = RelayOpening.Failure(error,
                cellularDenied:link.connection.currentPath?.unsatisfiedReason == .cellularDenied)
            if waiting && opening.waiting(cause) {
                onProgress?("Жду доступную сеть…")
            } else { fail(cause.message) }
        case .cancelled: fail("Соединение прервано.")
        default: break
        }
    }

    func start() {
        link.connection.stateUpdateHandler = { [weak self] state in self?.networkState(state) }
        link.start(queue: queue)
        queue.asyncAfter(deadline: .now() + answerTimeout) { [weak self] in
            guard let self else { return }
            switch self.phase {
            case .entering, .awaitingServerHello: self.fail(self.failureText)
            default: break
            }
        }
        receive()
    }

    func send(_ frame: Frame) {
        let captured = ProcessInfo.processInfo.systemUptime
        queue.async {
            guard case .ready(var channel) = self.phase else { return }
            let speech = frame.kind == .audioUp
            if speech && (self.pendingAudio >= 8 || ProcessInfo.processInfo.systemUptime - captured > 0.18) {
                return // Do not play a queue of old speech when connectivity returns.
            }
            do {
                var outbound = frame
                if frame.kind == .preview {
                    self.networkAudio = NetworkAudio()
                    if self.networkAudio != nil { outbound = Frame(kind:.preview,payload:NetworkAudio.offer) }
                } else if self.compressed, let codec = self.networkAudio {
                    if speech { outbound = try codec.encode(AudioPacket(frame:frame),as:.audioUp) }
                    if frame.kind == .mute { codec.resetEncoder() }
                }
                let sealed = try channel.seal(outbound)
                self.phase = .ready(channel)
                self.write(sealed, speech:speech)
            } catch {
                self.fail("Не удалось отправить данные на Mac.")
            }
        }
    }

    /// Closes without calling onClosed (the caller already knows).
    func close(sendBye: Bool) {
        if sendBye { send(Frame(kind: .bye)) }
        queue.async {
            if case .closed = self.phase { return }
            self.stopPings()
            self.phase = .closed
            // Close after the bye so it reaches the Mac, then tear down.
            self.link.finish(queue: self.queue)
        }
    }

    private func startPings() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Liveness.pingInterval, repeating: Liveness.pingInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if self.liveness.isExpired() {
                self.fail("Mac перестал отвечать.")
            } else {
                self.send(Frame(kind: .ping))
            }
        }
        timer.resume()
        pingTimer = timer
    }

    private func stopPings() {
        pingTimer?.cancel()
        pingTimer = nil
    }

    private func write(_ blob: Data, speech:Bool = false) {
        guard let framed = try? StreamFraming.encode(blob) else { return }
        if speech { pendingAudio += 1 }
        link.send(framed) { [weak self] error in
            if speech { self?.pendingAudio -= 1 }
            if error != nil { self?.fail("Не удалось отправить данные на Mac.") }
        }
    }

    private func receive() {
        link.receive { [weak self] read in
            guard let self else { return }
            if case .closed = self.phase { return }
            if let data = read.bytes { self.deframer.append(data) }
            do {
                while let blob = try self.deframer.next() { try self.handle(blob) }
            } catch {
                if case .awaitingServerHello = self.phase {
                    self.fail("Ключ Mac не совпадает. Запросите новый QR-код на Mac.", codeRefused: true)
                } else {
                    self.fail("Проверка данных не прошла.")
                }
                return
            }
            if read.error != nil || read.isClosed {
                if case .awaitingServerHello = self.phase, self.link.kind == .relay {
                    self.fail(self.failureText)
                } else { self.fail(read.error == nil ? "Mac закрыл соединение." : "Соединение с Mac потеряно.") }
                return
            }
            self.receive()
        }
    }

    private func handle(_ blob: Data) throws {
        switch phase {
        case .entering(let exchange):
            let handshake = ClientHandshake(pairing: try exchange.finish(blob))
            phase = .awaitingServerHello(handshake)
            write(handshake.clientHello())
        case .awaitingServerHello(var handshake):
            let (proof, channel) = try handshake.receive(serverHello: blob)
            write(proof)
            phase = .ready(channel)
            deframer.maxBlobSize = StreamFraming.maxBlobSize
            liveness.heard()
            startPings()
            if link.kind == .relay { onProgress?("Mac ответил. Проверяю подключение…") }
        case .ready(var channel):
            let frame = try channel.open(blob)
            phase = .ready(channel)
            liveness.heard()
            if frame.kind == .desktop {
                compressed = try frame.read(Desktop.self).opus == true
                if compressed && networkAudio == nil { throw MessageError.truncated }
            }
            if frame.kind == .audioDown, compressed, let codec = networkAudio {
                onFrame?(try codec.decode(frame).frame(.audioDown))
            } else if frame.kind != .ping { onFrame?(frame) }
        case .closed:
            break
        }
    }

    private func fail(_ reason: String, codeRefused: Bool = false) {
        if case .closed = phase { return }
        stopPings()
        phase = .closed
        link.cancel()
        onClosed?(reason, codeRefused)
    }
}
