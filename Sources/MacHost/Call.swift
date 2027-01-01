import Network
import Foundation
import CallCore
import PairKit
import HostPolicy
/// Applies AddressPolicy to a Network framework endpoint.
enum PeerFilter {
    static func overlay(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let a): return AddressPolicy.overlay(Array(a.rawValue))
        case .ipv6(let a): return AddressPolicy.overlay(Array(a.rawValue))
        default: return false
        }
    }
    static func isAllowed(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return AddressPolicy.isAllowed(ipv4: [UInt8](address.rawValue))
        case .ipv6(let address): return AddressPolicy.isAllowed(ipv6: [UInt8](address.rawValue))
        default: return false
        }
    }
}

/// One phone connection: handshake (small limits, deadline), then sealed frames both ways.
final class Call {
    private enum Phase {
        case awaitingHello(ServerHandshake)
        case awaitingProof(ServerHandshake)
        case ready(SecureChannel)
        case closed
    }

    var beginCode: (() throws -> CodeExchange)?
    private(set) var byCode = false
    var onReady: (() -> Void)?
    var onFrame: ((Frame) -> Void)?
    var onClosed: ((String) -> Void)?
    /// The link caught up after audio and video were dropped.
    var onCaughtUp: (() -> Void)?

    private let link: CallLink
    private let queue: DispatchQueue
    private var phase: Phase
    private var deframer = StreamDeframer(maxBlobSize: HandshakeLimits.maxHandshakeBlob)
    private var backlog = SendBacklog()
    private var waitingForKeyframe = false
    private(set) var networkAudio: NetworkAudio?
    private var quietPackets = 0
    private var compressedSequence: UInt32 = 0
    func configureAudio(_ preview: Frame) {
        guard remote, preview.kind == .preview, preview.payload == NetworkAudio.offer else { return }
        networkAudio = NetworkAudio()
    }
    private var liveness = LivenessMonitor()

    var remote: Bool { link.kind == .relay || PeerFilter.overlay(link.connection.endpoint) }
    var peerDescription: String { link.kind == .relay ? "via relay" : "\(link.connection.endpoint)" }
    var isSilentTooLong: Bool { liveness.isExpired() }
    var silence: TimeInterval { liveness.silence() }

    init(link: CallLink, pairing: PairingKey, queue: DispatchQueue) {
        self.link = link
        self.queue = queue
        self.phase = .awaitingHello(ServerHandshake(pairing: pairing))
    }

    func start() {
        link.connection.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.fail("network error (\(NetworkErrorSummary.summary(error)))") }
            if case .cancelled = state { self?.fail("cancelled") }
        }
        link.start(queue: queue)
        queue.asyncAfter(deadline: .now() + HandshakeLimits.handshakeTimeout) { [weak self] in
            guard let self else { return }
            switch self.phase {
            case .awaitingHello, .awaitingProof: self.fail("handshake timeout")
            case .ready, .closed: break
            }
        }
        receive()
    }

    /// Sends a short message for the phone to show.
    func sendStatus(_ text: String) { send(Frame(kind: .status, payload: Data(text.utf8))) }

    func send(_ frame: Frame) {
        guard case .ready(var channel) = phase else { return }
        do {
            let sealed = try channel.seal(frame)
            phase = .ready(channel)
            write(try StreamFraming.encode(sealed))
        } catch {
            fail("send failed (\(type(of: error)))")
        }
    }

    @discardableResult func sendVideo(_ packet: VideoPacket) -> Bool {
        if backlog.isCongested { waitingForKeyframe = true; return false }
        if waitingForKeyframe && !packet.isKeyframe { return false }
        waitingForKeyframe = false
        send(packet.frame)
        return true
    }

    func sendAudio(_ packet: AudioPacket) {
        guard !backlog.isCongested else { return }
        guard let codec = networkAudio else { return send(packet.frame(.audioDown)) }
        // A silent desktop does not need a constant stream of zero packets.
        // Leave enough tail to drain the codec and keep sequences contiguous.
        if packet.samples.allSatisfy({ $0 == 0 }) {
            quietPackets = min(quietPackets+1, 15)
            if quietPackets >= 15 { return }
        } else { quietPackets = 0 }
        let compact = AudioPacket(sequence:compressedSequence,samples:packet.samples)
        do {
            send(try codec.encode(compact,as:.audioDown))
            compressedSequence &+= 1
        } catch { fail("audio encoding failed") }
    }

    /// Closes without calling onClosed (the owner already knows).
    func close(sendBye: Bool) {
        if case .closed = phase { return }
        if sendBye {
            send(Frame(kind: .bye))
            // Let the bye reach the phone before the connection is torn down.
            link.finish(queue: queue)
        } else {
            link.cancel()
        }
        phase = .closed
    }

    private func write(_ bytes: Data) {
        backlog.queued(bytes.count)
        link.send(bytes) { [weak self] error in
            guard let self else { return }
            let caughtUp = self.backlog.sent(bytes.count)
            if let error {
                self.fail("write failed (\(NetworkErrorSummary.summary(error)))")
            } else if caughtUp {
                self.onCaughtUp?()
            }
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
                self.fail("protocol error (\(type(of: error)))")
                return
            }
            if let error = read.error { self.fail("receive failed (\(NetworkErrorSummary.summary(error)))"); return }
            if read.isClosed { self.fail("phone closed the connection"); return }
            self.receive()
        }
    }

    private func handle(_ blob: Data) throws {
        switch phase {
        case .awaitingHello(var handshake):
            // Only the first frame of an explicit local invitation may request
            // this prelude. The QR/paired handshake itself is unchanged.
            if CodeExchange.isRequest(blob) {
                guard !byCode, !remote, let beginCode else { throw HandshakeError.wrongState }
                self.beginCode = nil
                let exchange = try beginCode()
                let key = try exchange.finish(blob)
                byCode = true
                phase = .awaitingHello(ServerHandshake(pairing: key))
                write(try StreamFraming.encode(exchange.hello))
                return
            }
            beginCode = nil
            let serverHello = try handshake.receive(clientHello: blob)
            phase = .awaitingProof(handshake)
            write(try StreamFraming.encode(serverHello))
        case .awaitingProof(var handshake):
            let channel = try handshake.receive(clientProof: blob)
            phase = .ready(channel)
            deframer.maxBlobSize = StreamFraming.maxBlobSize
            liveness.heard()
            onReady?()
        case .ready(var channel):
            let frame = try channel.open(blob)
            phase = .ready(channel)
            liveness.heard()
            onFrame?(frame)
        case .closed:
            break
        }
    }

    private func fail(_ reason: String) {
        if case .closed = phase { return }
        phase = .closed
        link.cancel()
        onClosed?(reason)
    }
}
