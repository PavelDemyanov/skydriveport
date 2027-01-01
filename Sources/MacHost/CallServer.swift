import AppKit
import CallCore
import PairKit
import HostPolicy
import LeaseKit
import Network
import Security
import OSLog

/// All session state lives on this serial queue. UI changes are one-way notifications.
/// Preview, pairing and agent control are different states, with different capabilities.
final class CallServer: @unchecked Sendable {
    enum Phase: String { case idle, choosing, enrolling, preview, preparing, live, stopping }
    enum Event {
        case listener(Bool, String?)
        case pair(Bool)
        case invitationEnded(PairAdvertisement)
        case codeRemaining(PairAdvertisement, Int)
        case phase(Phase, String)
        case relay(RelayStatus)
        case notice(String)
    }
    let queue = DispatchQueue(label: "org.skydriveport.host", qos: .userInitiated)
    var onEvent: ((Event) -> Void)?
    private var service = false
    private var canUseInternet = false
    private var permitted = true
    private var listener: NWListener?
    private var paired: PairingKey?
    private var invite: (window: PairWindow, until: Double)?
    private var codeBudget = CodeBudget()
    private var pendingGrant: (id: UUID, key: PairingKey)?
    private var relayConfig: RelayConfig?
    private lazy var relay = RelayLink(queue: queue)
    private var pending = [ObjectIdentifier: Call]()
    private var order = PendingHandshakes<ObjectIdentifier>(capacity: 4)
    private var active: Call?
    private var phase = Phase.idle
    private var ending = ""
    // Only the most recent completed session, until restart, revocation or replacement.
    private var receipt: (ticket: UUID, report: StopReport)?
    private var ticket: UUID?
    private var onShutdown: (() -> Void)?
    private var handshakeBeganAt = 0.0
    private var agentSince = 0.0
    private var lastSound = 0.0
    private var lastPing = 0.0
    private var lastHealth = 0.0
    private var selected: UInt32 = 0
    private var pointer: DesktopPointer?
    private var observeCursor = false
    private var lastObservation: ScreenPoint?
    private var cursorQuietUntil: Double = 0
    private var screens = [Monitor]()
    private var timer: DispatchSourceTimer?
    private var lease = DisplayLease(now: 0)
    private var sequence: UInt64 = 0
    private var capture: ScreenCapture?
    private var encoder: VideoEncoder?
    private var remoteVideo = RemoteVideo()
    private var previewRecovery = PreviewRecovery()

    // Bounded diagnostics for Internet screen preview only. No user content,
    // pairing identifiers, endpoint addresses, or per-frame logging.
    private struct PreviewStart {
        let began: Double
        var queued = 0
        var rejected = 0
        var pings = 0
    }
    private var startingPreview: PreviewStart?
    private static let previewLog = Logger(subsystem: "org.skydriveport.mac", category: "PreviewHealth")
    private func finishPreviewStart(_ outcome: String) {
        guard let start = startingPreview else { return }
        startingPreview = nil
        let elapsed = Int(max(0,sp_clock()-start.began) * 1000)
        let metadataReply = observeCursor
        Self.previewLog.notice("start=\(outcome, privacy: .public) ms=\(elapsed, privacy: .public) queued=\(start.queued, privacy: .public) rejectedACK=\(start.rejected, privacy: .public) pings=\(start.pings, privacy: .public) metadataReply=\(metadataReply, privacy: .public)")
    }
    private var focusEnabled = false
    private var detailDelivery = FocusDelivery()
    private var lastWindowChange = -Double.infinity
    private var pendingDetailWindow: DetailWindow?
    private var captureChain: Task<Void, Never>?
    private var packetizer = AudioPacketizer()
    private var micRenewal:Double = 0
    private let mic = PhoneMicOutput()
    private var input = InputSwitcher()
    private var keeper: SessionKeeper?
    private static let log = Logger(subsystem: "org.skydriveport.mac", category: "VoiceHealth")
    private var checkedSpeech = false
    private var readiness = VoiceReadiness()
    private let modeQueue = DispatchQueue(label: "org.skydriveport.voice-mode", qos: .utility)
    private var probingMode = false
    private var probeAfter = 0.0
    private var voice = VoiceControl()
    private var checkingAction = false
    private var lastRoute = VoiceInput.waiting
    private var serviceMic = false
    private var micSignal = MicSignal()
    private var unmuted = false
    private var readyAt: Double?
    private var activity: NSObjectProtocol?
    private var limit = 600
    private var idleLimit = 120
    private var initialOwner = SPIdentity()
    private var failedAudioAt: Double?
    private var lastRenderCount = 0
    private var wrongRouteSince: Double?
    private var level = SpeechActivity()
    private var update: SessionUpdate?
    private var lastVoiceAction = 0.0

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [weak self] in self?.onEvent?(event) }
    }
    private func change(_ next: Phase, _ text: String) {
        if next != .preview {
            previewRecovery = PreviewRecovery()
            pendingDetailWindow = nil
            encoder?.prioritize(nil)
            focusEnabled = false
            remoteVideo.leavePreview()
            detailDelivery = FocusDelivery()
        }
        phase = next
        emit(.phase(next, text))
    }
    func configure(paired: PairingKey?, relay config: RelayConfig?, enabled: Bool, internet: Bool) {
        queue.async { [self] in
            self.paired = paired
            self.relayConfig = config
            self.relay.onJoined = { [weak self] link in self?.accept(link) }
            self.relay.onStatus = { [weak self] status in self?.onEvent?(.relay(status)) }
            if sp_current().pid == 0 { self.restoreMic() }
            self.apply(enabled: enabled, internet: internet)
        }
    }
    func setService(_ enabled: Bool, internet: Bool) {
        queue.async { self.apply(enabled: enabled, internet: internet) }
    }
    func newRelay(_ config: RelayConfig) {
        queue.async {
            self.relayConfig = config
            self.updateRelay()
        }
    }
    private func apply(enabled: Bool, internet: Bool) {
        service = enabled
        canUseInternet = internet
        if !enabled || !permitted {
            cancelInvitationNow()
            dropPending()
            listener?.cancel()
            listener = nil
            end("Служба остановлена или Mac заблокирован.")
            emit(.listener(false, nil))
        } else {
            if !internet {
                if active?.remote == true { end("Доступ через интернет отключён.") }
                dropPending()
            }
            if listener == nil { listen() }
        }
        updateRelay()
    }
    func allowSession(_ yes: Bool) {
        queue.async {
            self.permitted = yes
            self.apply(enabled: self.service, internet: self.canUseInternet)
        }
    }
    private func updateRelay() {
        guard service, permitted, canUseInternet, let config = relayConfig, let key = paired else {
            return relay.stop()
        }
        relay.start(config: config, pairing: key)
    }
    func shutdown(_ completion: @escaping () -> Void) {
        queue.async {
            self.onShutdown = completion
            self.apply(enabled:false,internet:false)
            if self.active == nil { self.shutdownComplete() }
        }
    }
    private func shutdownComplete() {
        guard let done = onShutdown else { return }
        onShutdown = nil
        queue.asyncAfter(deadline:.now()+0.18) { DispatchQueue.main.async { done() } }
    }
    func close() {
        queue.sync { self.apply(enabled: false, internet: false) }
    }
    func hangUp() { queue.async { self.end("Остановлено на Mac.") } }

    /// Same port for invitations and paired sessions. The invitation name is
    /// independent of the code, keys, hostname and device owner.
    private func advertise() {
        guard let listener else { return }
        if service && permitted, let offer = invite {
            listener.service = codeBudget.remaining > 0 && current(offer) ?
                NWListener.Service(name: offer.window.service.name, type: LocalPeer.serviceType, domain: "local.") : nil
            return
        }
        guard service && permitted, let paired else {
            listener.service = nil
            return
        }
        let name = LocalPeer.advertisement(for:paired)
        listener.service = NWListener.Service(name:name,type:LocalPeer.serviceType,domain:"local.")
    }

    private func listen() {
        do {
            // A routed private overlay is also permitted. Never accept public IPs.
            let p = CallLink.tcpParameters()
            let l = try NWListener(using: p, on: NWEndpoint.Port(rawValue: SkyPort.port)!)
            listener = l
            advertise()
            l.newConnectionHandler = { [weak self, weak l] connection in
                guard let self, self.listener === l, PeerFilter.isAllowed(connection.endpoint) else { connection.cancel(); return }
                self.accept(CallLink(kind: .direct, connection: connection))
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                guard let self, let l, self.listener === l else { return }
                switch state {
                case .ready: self.emit(.listener(true, nil))
                case .failed, .waiting:
                    self.emit(.listener(false, "Локальный порт недоступен. Повтор через 5 с."))
                    l.cancel()
                    self.listener = nil
                    self.queue.asyncAfter(deadline: .now()+5) {
                        if self.service && self.permitted && self.listener == nil { self.listen() }
                    }
                default: break
                }
            }
            l.start(queue: queue)
        } catch { emit(.listener(false, "Не удалось открыть локальный порт.")) }
    }

    /// Registration channels cannot stream or control the desktop. Both types
    /// share a one-shot window, with a continuous and a wall-clock deadline.
    private func current(_ offer: (window: PairWindow, until: Double)) -> Bool {
        offer.until > sp_clock() && offer.window.remaining() > 0
    }
    func offer(_ window: PairWindow) {
        queue.async {
            // Retire the visible invitation even if an old enrollment reached
            // the queue between the refresh tap and this block.
            self.cancelInvitationNow()
            let time = window.remaining()
            guard self.service, self.permitted, self.active == nil, time > 0,
                  SkydiveKeys.unlocked, !window.invitation.hosts.isEmpty
            else { return self.emit(.invitationEnded(window.service)) }
            self.dropPending()
            self.invite = (window, sp_clock()+time)
            self.codeBudget = CodeBudget()
            self.advertise()
            let id = window.service
            self.queue.asyncAfter(deadline: .now()+time) {
                if self.invite?.window.service == id { self.cancelInvitationNow() }
            }
        }
    }
    func cancelInvitation() { queue.async { self.cancelInvitationNow() } }
    private func cancelInvitationNow() {
        guard let offer = invite else { return }
        invite = nil
        pendingGrant = nil
        advertise()
        dropPending()
        if phase == .enrolling { end("Код уже недействителен.") }
        emit(.invitationEnded(offer.window.service))
    }
    private func codeExchange(for key: PairingKey) throws -> CodeExchange {
        guard service, permitted, active == nil, let offer = invite,
              offer.window.key == key, current(offer), SkydiveKeys.unlocked,
              codeBudget.reserve() else { throw PairingError.badCode }
        emit(.codeRemaining(offer.window.service, codeBudget.remaining))
        if codeBudget.remaining == 0 { advertise() }
        return try CodeExchange(.mac, code: offer.window.digits, service: offer.window.service)
    }
    private func commitEnrollment(_ key: PairingKey) throws {
        guard let offer = invite, current(offer), service, permitted, SkydiveKeys.unlocked
        else { throw PairingError.badCode }
        try SettingsStore.save(key)
        invite = nil
        pendingGrant = nil
        paired = key
        advertise()
        receipt = nil
        emit(.invitationEnded(offer.window.service))
        emit(.pair(true))
        updateRelay()
    }
    func revoke() {
        queue.async {
            self.cancelInvitationNow()
            self.dropPending()
            self.paired = nil
            self.advertise()
            self.receipt = nil
            self.ticket = nil
            self.end("Доступ отозван на Mac.")
            self.updateRelay()
            self.emit(.pair(false))
            do { try SettingsStore.revoke() } catch {
                self.emit(.notice("Связка ключей недоступна. Телефон отключён. Повторите отзыв перед новой привязкой."))
            }
        }
    }
    private func dropPending() {
        for id in order.removeAll() { pending.removeValue(forKey: id)?.close(sendBye: false) }
    }
    private func accept(_ link: CallLink) {
        let registration = invite != nil
        guard service, permitted, active == nil,
              link.kind != .relay || (canUseInternet && !registration),
              let key = invite?.window.key ?? paired else { link.cancel(); return }
        let call = Call(link: link, pairing: key, queue: queue)
        guard !call.remote || canUseInternet else { link.cancel(); return }
        let id = ObjectIdentifier(call)
        if let evicted = order.insert(id) { pending.removeValue(forKey: evicted)?.close(sendBye: false) }
        pending[id] = call
        if registration && !call.remote {
            call.beginCode = { [weak self, weak call] in
                guard let self, let call, self.pending[id] === call else { throw PairingError.badCode }
                return try self.codeExchange(for: key)
            }
        }
        call.onReady = { [weak self, weak call] in
            guard let self, let call, self.pending.removeValue(forKey: id) != nil else { return }
            self.order.remove(id)
            guard self.service, self.permitted, self.active == nil, SkydiveKeys.unlocked,
                  (!call.remote || self.canUseInternet),
                  (registration ? self.invite.map({ $0.window.key == key && self.current($0) }) == true
                                : self.paired == key && self.invite == nil) else {
                call.close(sendBye: true); return
            }
            self.dropPending()
            self.active = call
            self.handshakeBeganAt = sp_clock()
            self.change(registration ? .enrolling : .choosing, registration ? "Привязка iPhone" : "Подключение")
            self.beginTimer()
            call.send(Frame(kind: .accepted))
        }
        call.onFrame = { [weak self, weak call] frame in
            guard let self, let call, self.active === call else { return }
            self.handle(frame, from: call)
        }
        call.onCaughtUp = { [weak self, weak call] in
            guard let self, let call, self.active === call else { return }
            self.encoder?.requestKeyframe()
        }
        call.onClosed = { [weak self, weak call] _ in
            guard let self, let call else { return }
            self.pending[id] = nil
            self.order.remove(id)
            if self.active === call { self.end("Связь с iPhone потеряна.") }
        }
        call.start()
    }
    private func handle(_ frame: Frame, from call: Call) {
        if phase == .stopping { return }
        if frame.kind == .bye { return end("Звонок завершён с iPhone.") }
        if frame.kind == .ping {
            startingPreview?.pings += 1
            return
        }
        if [.start,.showPanel,.voice,.resumeVoice].contains(frame.kind) { pointer?.cancelDrag() }
        do {
            switch (phase,frame.kind) {
            case (.enrolling, .enroll):
                guard let offer = invite, current(offer), SkydiveKeys.unlocked,
                      frame.payload.isEmpty, pendingGrant == nil else {
                    return end("Срок действия кода истёк. Создайте новый.")
                }
                let key = PairingKey.generate()
                let credential = Credential(key: key, relay: relayConfig)
                if call.byCode {
                    // Preserve the existing phone until the new phone has
                    // authenticated and its protected Keychain write succeeded.
                    let grant = CodeGrant(invitation: offer.window.invitation, credential: credential)
                    guard grant.valid else { return end("Проверьте имя и сеть Mac.") }
                    pendingGrant = (grant.id, key)
                    call.send(try Frame(.credential, grant))
                } else {
                    try commitEnrollment(key)
                    call.send(try Frame(.credential, credential))
                    finish(.preview, reason: "iPhone подключён. Можно открыть рабочий стол.")
                }
            case (.enrolling, .codeSaved):
                guard call.byCode, let draft = pendingGrant, try frame.read(UUID.self) == draft.id
                else { return end("Не удалось подтвердить привязку.") }
                try commitEnrollment(draft.key)
                call.send(try Frame(.codeCommit, draft.id))
                finish(.preview, reason: "iPhone подключён. Можно открыть рабочий стол.")
            case (.choosing, .receipt):
                let requested = try frame.read(UUID.self)
                if let receipt, receipt.ticket == requested {
                    finish(receipt.report.verification,reason:receipt.report.reason)
                } else if sp_current().pid == 0 && SkydiveKeys.runningSkydive == nil {
                    finish(.absent, reason:"Проверено на Mac. Точное время завершения предыдущего сеанса неизвестно.")
                } else {
                    finish(.unknown, reason:"На Mac запущен Skydive. Проверьте его на компьютере.")
                }
            case (.choosing, .preview):
                guard CGPreflightScreenCaptureAccess(), SkydiveKeys.unlocked else {
                    return end("Разрешите запись экрана для SkyPort на Mac и перезапустите приложение.")
                }
                call.configureAudio(frame)
                limit = SettingsStore.minutes * 60
                idleLimit = SettingsStore.idle * 60
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Просмотр Mac с iPhone")
                change(.preview, call.remote ? "Рабочий стол через интернет" : "Рабочий стол по локальной сети")
                beginCapture(nil)
            case (.preview, .screen), (.live, .screen):
                let id = try frame.read(UInt32.self)
                guard screens.contains(where: { $0.id == id }), id != selected else { return }
                quietMic()
                beginCapture(id)
            case (.preview, .previewSignal):
                guard call.remote, !screens.isEmpty, ticket == nil, keeper == nil,
                      let signal = PreviewSignal(packet:frame,display:selected) else { return }
                switch signal.kind {
                case .regular, .metered:
                    guard previewRecovery.metered == nil else { return }
                    previewRecovery.negotiate(metered:signal.kind == .metered)
                    focusEnabled = signal.focusFrame == true
                    remoteVideo.setFocusPreview(focusEnabled)
                    remoteVideo.setMeteredPreview(signal.kind == .metered)
                    encoder?.apply(remoteVideo.plan(at:sp_clock()))
                case .refresh:
                    // The phone may have sent a request while our reset was
                    // already in flight. Never start a second grace period.
                    guard signal.frame > previewRecovery.boundary, signal.frame <= sequence else { return }
                    _ = recoverPreview(call,at:sp_clock())
                default: break
                }
            case (.live, .previewSignal), (.preparing, .previewSignal):
                break
            case (.preview, .detailWindow):
                // A window hint does not acknowledge video, renew a lease,
                // or alter the selected display. Ignore out-of-phase hints.
                let now = sp_clock()
                guard call.remote, focusEnabled, !screens.isEmpty,
                      let hint = DetailWindow(packet:frame), hint.display == selected,
                      lease.fresh(now) else { return }
                pendingDetailWindow = hint
                applyDetailWindow(at:now)
            case (.preparing, .detailWindow), (.live, .detailWindow), (.stopping, .detailWindow):
                break
            case (.preview, .observeCursor), (.live, .observeCursor):
                guard let id = try? frame.read(UInt32.self), id == selected,
                      pointer?.display == id else { return }
                observeCursor = true
            case (.preview, .viewed), (.live, .viewed), (.preparing, .viewed):
                let now = sp_clock()
                if previewRecovery.expired(at:now) { return previewFailed() }
                guard let id = frame.viewedID, lease.confirm(id, at:now) else {
                    startingPreview?.rejected += 1
                    return
                }
                finishPreviewStart("confirmed")
                if let elapsed = previewRecovery.finish(id,at:now) {
                    guard phase == .preview, keeper == nil, ticket == nil, call.remote,
                          let reply = PreviewSignal(.restored,display:selected,frame:id).packet
                    else { return end("Не удалось восстановить изображение.") }
                    call.send(reply)
                    Self.previewLog.notice("recovery=confirmed ms=\(elapsed, privacy: .public)")
                }
                if let keeper, !keeper.renew() { return end("Не отвечает защита сеанса.") }
                // Sample only after a real rendered frame, at most at the
                // existing acknowledgement frequency. No additional timer.
                if observeCursor, now >= cursorQuietUntil, phase != .preparing, pointer?.dragging != true,
                   let point = pointer?.visiblePoint, point != lastObservation {
                    lastObservation = point
                    call.send(try Frame(.cursorPosition, CursorObservation(display:selected, frame:id, point:point)))
                }
                if call.remote {
                    remoteVideo.feedback(id,at:now)
                    encoder?.apply(remoteVideo.plan(at:now))
                }
            case (.preview, .screenClick), (.live, .screenClick),
                 (.preview, .screenRightClick), (.live, .screenRightClick):
                let tap = try frame.read(ScreenClick.self)
                let status = screenClick(tap, button: frame.kind == .screenRightClick ? .secondary : .primary)
                call.send(try Frame(.clickResult, ClickResult(tap.number, status)))
            case (.preview, .mouseDrag), (.live, .mouseDrag):
                guard let request = MouseDrag(packet:frame) else { pointer?.cancelDrag(); return }
                call.send(drag(request).packet)
            case (.preview, .trackpad), (.live, .trackpad):
                guard let request = TrackpadCommand(packet: frame) else { return }
                call.send(trackpad(request).packet)
            case (.preview, .keyboardFocus), (.live, .keyboardFocus):
                guard frame.payload.count <= 512, let query = try? frame.read(KeyboardQuery.self) else { return }
                let now = sp_clock()
                let result: KeyboardFocus
                if let pointer, pointerAccess(at: now) == .sent,
                   lease.acceptFocus(query, display: selected, live: phase == .live, at: now) {
                    result = pointer.keyboardFocus(query, at: now)
                } else { result = .retry }
                call.send(try Frame(.keyboardFocus, KeyboardAnswer(query.id, result)))
            case (.preview, .desktopInput), (.live, .desktopInput):
                guard let request = DesktopInput.parse(frame) else { return }
                let status = desktopInput(request)
                call.send(try Frame(.inputReceipt, InputReceipt(request.number, status)))
            case (.preview, .start):
                guard lease.fresh(sp_clock()) else { return end("Нет подтверждения видео с iPhone.") }
                let request = try frame.read(StartRequest.self)
                ticket = request.ticket
                checkedSpeech = request.checkedSpeech == true
                try prepare(allowExisting:request.allowExisting)
            case (.live, .mute):
                if try frame.read(Bool.self) { quietMic(); publishVoice() }
                else if !checkedSpeech { enableSpeech(nil) }
            case (.live, .beginSpeech):
                guard checkedSpeech else { return }
                enableSpeech(try frame.read(SpeechRequest.self))
            case (.live, .showPanel):
                guard checkedSpeech else { return }
                requestPanel(try frame.read(UUID.self))
            case (.live, .voice):
                // Build 5 uses an empty toggle. It cannot approve a usage pause.
                if !frame.payload.isEmpty, try frame.read(VoiceMode.self) != voice.mode { return }
                requestVoice(.toggle)
            case (.live, .resumeVoice):
                requestVoice(.resume(try frame.read(UUID.self)))
            case (.live, .audioUp):
                let now = sp_clock()
                guard unmuted, !checkingAction, !voice.blocksMic, lease.fresh(now),
                      readiness.allowsAudio(at: now), !checkedSpeech || readiness.speaking != nil else { return }
                let packet:AudioPacket
                if let codec = call.networkAudio { packet = try codec.decode(frame) }
                else {
                    guard frame.payload.count == 4 + CallAudio.samplesPerPacket*2 else { throw MessageError.truncated }
                    packet = try AudioPacket(frame:frame)
                }
                guard packet.samples.count == CallAudio.samplesPerPacket else { throw MessageError.truncated }
                micRenewal = sp_clock()
                if level.hear(packet.samples,at:sp_clock()) { lastSound = sp_clock() }
                mic.receive(packet)
            default: break
            }
        } catch { end("Не удалось безопасно выполнить запрос.") }
    }

    private func pointerAccess(at now: Double) -> CursorReply.Status {
        guard service, permitted, active != nil, capture != nil, SkydiveKeys.unlocked,
              let pointer, pointer.display == selected else { return .unavailable }
        guard phase != .live || (!checkingAction && !voice.changing) else { return .busy }
        let live = phase == .live
        if live {
            guard let keeper, keeper.began, sp_matches(keeper.owner) == 1,
                  now - agentSince < Double(limit), now - lastSound < Double(idleLimit)
            else { return .stale }
        } else if phase != .preview { return .stale }
        return .sent
    }

    private func desktopInput(_ request: DesktopInput) -> InputReceipt.Status {
        let now = sp_clock()
        switch pointerAccess(at: now) {
        case .sent: break
        case .busy: return .busy
        case .unavailable: return .unavailable
        default: return .stale
        }
        guard let pointer, lease.acceptDesktop(request, display: selected, live: phase == .live, at: now)
        else { return .stale }
        if request.action == .renewPreview {
            // Legacy iPhones can still send this command. No desktop deadline
            // exists, and it never counts as a video receipt or speech.
            return phase == .preview && keeper == nil ? .sent : .stale
        }
        let status = pointer.desktopAction(request.action, scrollTarget: request.scrollTarget, live: request.live, at: now)
        if status == .sent, phase == .live { probeAfter = 0 }
        return status
    }

    private func drag(_ request: MouseDrag) -> CursorReply {
        let n = request.number, now = sp_clock()
        guard let pointer else { return CursorReply(n,.unavailable) }
        let owns = pointer.dragID == request.gesture
        // A cancel never changes the drop target and is allowed even after
        // an old frame expires. It may affect only its own live gesture.
        if request.phase == .cancel {
            if owns { pointer.cancelDrag() }
            return CursorReply(n,.stale)
        }
        let access = pointerAccess(at:now)
        guard access == .sent, lease.acceptDrag(request, display:selected, live:phase == .live, at:now)
        else {
            if owns { pointer.cancelDrag() }
            return CursorReply(n,access == .sent ? .stale : access)
        }
        if request.phase == .begin {
            guard !pointer.dragging else { return CursorReply(n,.busy) }
        } else if !owns { return CursorReply(n,.stale) }
        let reply = pointer.drag(request,at:now)
        if let position = reply.point {
            cursorQuietUntil = now + 0.26
            lastObservation = position
        }
        if request.phase == .finish, reply.status == .sent { probeAfter = 0 }
        return reply
    }

    private func trackpad(_ request: TrackpadCommand) -> CursorReply {
        let now = sp_clock()
        let access = pointerAccess(at: now)
        guard access == .sent, let pointer else { return CursorReply(request.number, access) }
        guard lease.acceptTrackpad(request, display: selected, live: phase == .live, at: now)
        else { return CursorReply(request.number, .stale) }
        let reply = pointer.trackpad(request, at: now)
        if let position = reply.point {
            cursorQuietUntil = now + 0.26
            lastObservation = position
        }
        if reply.status == .sent && !request.action.isMotion { probeAfter = 0 }
        return reply
    }

    private func screenClick(_ tap: ScreenClick, button: DirectButton) -> ClickResult.Status {
        let now = sp_clock()
        switch pointerAccess(at: now) {
        case .unavailable: return .unavailable
        case .busy: return .busy
        case .sent: break
        default: return .stale
        }
        guard let pointer, lease.acceptClick(tap, display: selected, live: phase == .live, at: now)
        else { return .stale }
        let result = pointer.click(tap.point, button: button)
        if result == .sent {
            // A manual click is not an authorization to issue any other input.
            // Refresh the mode promptly, without restarting speech or any timer.
            probeAfter = 0
        }
        return result
    }

    // A mobile link may deliver the end of a pinch in one burst. Keep
    // only its latest hint; the phone deduplicates unchanged viewports.
    // The existing timer drains a deferred hint even if no more arrive.
    private func applyDetailWindow(at now:Double) {
        guard let hint = pendingDetailWindow, now-lastWindowChange >= 0.05 else { return }
        pendingDetailWindow = nil
        guard phase == .preview, hint.display == selected, lease.fresh(now) else { return }
        lastWindowChange = now
        encoder?.prioritize(hint)
    }

    private func beginCapture(_ id: UInt32?) {
        guard let call = active else { return }
        stopCapture()
        let c = ScreenCapture(), e = VideoEncoder()
        let remote = call.remote
        focusEnabled = false
        remoteVideo = RemoteVideo(compactStart:remote && phase == .preview)
        previewRecovery = PreviewRecovery()
        detailDelivery = FocusDelivery()
        lastWindowChange = -Double.infinity
        pendingDetailWindow = nil
        if remote { e.apply(remoteVideo.plan(at:sp_clock())) }
        capture = c; encoder = e
        pointer = nil
        observeCursor = false
        lastObservation = nil
        cursorQuietUntil = 0
        screens = []
        let captureBegan = sp_clock()
        lease = DisplayLease(now: captureBegan)
        if remote && phase == .preview { startingPreview = PreviewStart(began:captureBegan) }
        c.onScreens = { [weak self, weak c] screens, selected in
            self?.queue.async {
                guard let self, let c, self.capture === c, let call = self.active else { return }
                self.screens = screens; self.selected = selected
                self.initialOwner = sp_current()
                var info = Desktop(screens: screens, selected: selected, open: self.initialOwner.pid > 0,
                                   limit: self.limit, idle:self.idleLimit, unavailable: self.blocker())
                info.opus = call.networkAudio != nil
                if remote && self.phase == .preview {
                    info.focusFrame = true
                    info.previewRecovery = true
                }
                info.checkedSpeech = true
                self.pointer?.cancelDrag()
                self.pointer = DesktopPointer(selected)
                info.tapToClick = self.pointer != nil && CGPreflightPostEventAccess()
                info.trackpad = info.tapToClick
                info.keyboard = info.tapToClick
                info.protectedKeys = info.keyboard
                info.directActions = info.tapToClick
                info.mouseDrag = info.tapToClick
                info.cursorObservation = self.pointer != nil
                if let frame = try? Frame(.desktop,info) { call.send(frame) }
            }
        }
        c.refining = { [weak e] in e?.wantsFreshScreen == true }
        c.onVideo = { [weak e] buffer, time in e?.encode(buffer, time: time) }
        e.onPacket = { [weak self,weak c] packet, plan, sample in
            self?.queue.async {
                guard let self, let c, self.capture === c, let call = self.active, !self.screens.isEmpty else { return }
                let bytes = packet.avccData.count + packet.parameterSets.reduce(160) { $0 + $1.count }
                if let plan, !self.remoteVideo.admit(plan,bytes:bytes,keyframe:packet.isKeyframe,at:sp_clock()) {
                    self.encoder?.refining(true)
                    self.encoder?.apply(self.remoteVideo.plan(at:sp_clock()))
                    return
                }
                self.sequence &+= 1
                var p = packet
                p.presentationMicros = self.sequence
                if remote, self.phase == .preview, self.focusEnabled {
                    let budget = self.remoteVideo.detailBudget(base:bytes,at:sp_clock())
                    p.focus = self.detailDelivery.packet(sample,serial:self.sequence,budget:budget)
                    self.encoder?.refining(self.detailDelivery.incomplete)
                }
                if call.sendVideo(p) {
                    let now = sp_clock()
                    self.lease.record(self.sequence,at:now)
                    self.startingPreview?.queued += 1
                    if remote {
                        self.remoteVideo.published(self.sequence,bytes:bytes+(p.focus?.cost ?? 0),at:now)
                        self.encoder?.apply(self.remoteVideo.plan(at:now))
                    }
                } else { self.detailDelivery = FocusDelivery() }
            }
        }
        c.onAudio = { [weak self,weak c] samples in
            self?.queue.async {
                guard let self, let c, self.capture === c, let call = self.active else { return }
                guard self.phase == .live || self.phase == .preparing else { return }
                for packet in self.packetizer.push(samples) { call.sendAudio(packet) }
            }
        }
        c.onStopped = { [weak self,weak c] _ in
            self?.queue.async { if let self, let c, self.capture === c { self.end("Остановилась трансляция.") } }
        }
        let old = captureChain
        captureChain = Task { [weak self] in
            await old?.value
            guard self?.queue.sync(execute: { self?.capture === c }) == true else { return }
            do { try await c.start(display: id, remote: remote) } catch {
                self?.queue.async {
                    guard let self, self.capture === c else { return }
                    self.end("Захват экрана недоступен. Проверьте разрешения на Mac.")
                }
            }
        }
    }
    private func stopCapture() {
        finishPreviewStart("interrupted")
        pointer?.cancelDrag()
        guard let c = capture, let e = encoder else { return }
        capture = nil; encoder = nil
        pointer = nil
        let old = captureChain
        captureChain = Task {
            await old?.value
            await c.stop()
            e.stop()
        }
        packetizer = AudioPacketizer()
    }
    private func blocker() -> String? {
        if !AXIsProcessTrusted() { return "На Mac откройте «Конфиденциальность и безопасность» → «Универсальный доступ» и разрешите SkyPort читать режим Skydive." }
        if !CGPreflightPostEventAccess() { return "В настройках конфиденциальности macOS разрешите SkyPort управлять устройством." }
        if AudioDevices.find(named: PhoneMicOutput.deviceName) == nil { return "На Mac установите SkyPort Mic." }
        if !FileManager.default.fileExists(atPath: SkydiveKeys.chatGPT.path) { return "Установите ChatGPT в папку «Программы»." }
        if SkydiveKeys.runningSkydive != nil && sp_current().pid == 0 { return "Не удалось проверить подпись Skydive." }
        return nil
    }
    private func prepare(allowExisting: Bool) throws {
        if let message = blocker() { return end(message) }
        let target = sp_current()
        guard target.pid == initialOwner.pid, target.birth == initialOwner.birth,
              (target.pid == 0 || allowExisting), SkydiveKeys.unlocked else {
            return end("Состояние Skydive изменилось. Подключитесь ещё раз.")
        }
        change(.preparing, "Подготовка Skydive")
        let now = sp_clock()
        agentSince = now; lastSound = now; failedAudioAt = nil
        readiness = VoiceReadiness()
        micSignal = MicSignal()
        lastVoiceAction = 0
        voice = VoiceControl()
        checkingAction = false
        lastRoute = .waiting
        serviceMic = false
        probeAfter = now
        lastRenderCount = 0; wrongRouteSince = nil; update = nil; level = SpeechActivity()
        // Once the owner has agreed to hand off a running session, protect it before
        // making any input changes. Do not leave an unguarded audio startup interval.
        if target.pid > 0 {
            try arm()
            guard phase == .preparing, keeper?.began == true else { return }
        }
        do { try mic.start() }
        catch { return end("Не удалось открыть выход SkyPort Mic. На Mac нажмите «Проверить».") }
        if case .failed = input.callStarted() { return end("Не удалось включить SkyPort Mic.") }
        guard let device = AudioDevices.find(named: PhoneMicOutput.deviceName),
              AudioDevices.defaultInput() == device, mic.isRouted(to:device) else {
            return end("Не удалось подтвердить SkyPort Mic после смены входа.")
        }
        if target.pid > 0 { return }
        if !SkydiveKeys.hasChatGPT {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.queue.sync(execute: { self.phase == .preparing && self.agentSince == now }) else { return }
                NSWorkspace.shared.openApplication(at: SkydiveKeys.chatGPT, configuration: .init())
            }
            readyAt = now + 4
        } else {
            readyAt = now + 0.6
        }
    }
    private func arm() throws {
        guard lease.fresh(sp_clock()), SkydiveKeys.unlocked else { return end("Нет свежей картинки с Mac.") }
        let owner = sp_current()
        guard owner.pid == initialOwner.pid, owner.birth == initialOwner.birth else { return end("Сеанс изменился на Mac.") }
        if owner.pid == 0 && !SkydiveKeys.hasChatGPT {
            if sp_clock() - agentSince > 14 { end("Не удалось открыть ChatGPT на Mac.") }
            return
        }
        let k = try SessionKeeper(queue: queue, owner: owner, limit: limit)
        k.onExit = { [weak self, weak k] result in
            guard let self, let k, self.keeper === k else { return }
            self.keeper = nil
            if self.phase != .stopping { self.shutMedia("Сеанс завершён защитой или на Mac.") }
            self.finish(result, reason: self.ending)
        }
        keeper = k
        guard lease.fresh(sp_clock()) else { return end("Картинка устарела.") }
        try k.arm()
        readyAt = nil
        if owner.pid == 0 {
            guard SkydiveKeys.open() else { return end("Не удалось открыть Skydive. Проверьте сочетание ⌃Пробел.") }
        } else { SkydiveKeys.runningSkydive?.activate() }
    }
    private func enableSpeech(_ request: SpeechRequest?) {
        let now = sp_clock()
        guard let k = keeper, k.began, sp_matches(k.owner) == 1, lease.fresh(now),
              wrongRouteSince == nil, !checkingAction, !voice.blocksMic,
              readiness.allowsAudio(at: now), !unmuted, SkydiveKeys.unlocked else {
            publishVoice()
            return
        }
        if let request, !readiness.grant(request, at: now) { return }
        micSignal.reset(renders: mic.snapshot().stats.phoneRendersWithSound)
        active?.networkAudio?.resetDecoder()
        level = SpeechActivity()
        unmuted = true
        probeAfter = 0
        micRenewal = now
        publishVoice()
    }

    /// The phone must hold the one-shot ticket for this exact interval in
    /// which the owned process has no visible panel. No voice/limit action.
    private func requestPanel(_ ticket: UUID) {
        let start = sp_clock()
        guard let k = keeper, k.began, !checkingAction, !voice.changing, lease.fresh(start),
              wrongRouteSince == nil, readiness.takeReveal(ticket, at: start) else { return }
        quietMic()
        checkingAction = true
        lastVoiceAction = start
        let owner = k.owner
        publishVoice()
        modeQueue.async { [weak self, weak k] in
            guard let self, let k else { return }
            let shown = SkydiveKeys.showPanel(owner) {
                self.queue.sync {
                    let now = sp_clock()
                    return self.keeper === k && k.began && self.phase == .live && self.checkingAction &&
                        self.lastVoiceAction == start && now - start < 1.5 && self.lease.fresh(now) &&
                        !self.readiness.expired(at: now) && self.service && self.permitted &&
                        self.wrongRouteSince == nil && now-self.agentSince < Double(self.limit) &&
                        now-self.lastSound < Double(self.idleLimit)
                }
            }
            self.queue.async { [weak self, weak k] in
                guard let self, let k, self.keeper === k, self.phase == .live,
                      self.lastVoiceAction == start else { return }
                self.checkingAction = false
                self.readiness.invalidateObservation()
                self.probeAfter = sp_clock() + (shown ? 0.25 : 0)
                self.publishVoice()
            }
        }
    }

    private func quietMic() {
        readiness.mute()
        unmuted = false
        mic.silence()
        micSignal.reset(renders: mic.snapshot().stats.phoneRendersWithSound)
        active?.networkAudio?.resetDecoder()
        level = SpeechActivity()
    }

    /// An observation cannot trigger a UI action or confirm a usage pause.
    private func pollVoice(_ k: SessionKeeper, now: Double) {
        voice.expire(at: now)
        guard !probingMode, !checkingAction, now >= probeAfter else { return }
        probingMode = true
        probeAfter = now + (readiness.state == .ready && !unmuted ? 0.8 : 0.38)
        let owner = k.owner
        let action = lastVoiceAction
        modeQueue.async { [weak self, weak k] in
            let result = SkydiveKeys.probe(owner)
            self?.queue.async { [weak self, weak k] in
                guard let self else { return }
                self.probingMode = false
                guard let k, self.keeper === k, self.lastVoiceAction == action,
                      self.phase == .live || self.phase == .preparing,
                      sp_clock() - now < 1 else { return }
                self.voice.observe(result.reading, at: now)
                self.readiness.observe(result, at: now)
                if self.voice.blocksMic && self.unmuted { self.quietMic() }
                if self.phase == .live { self.publishVoice() }
            }
        }
    }

    /// Only paired, live and actively supervised callers can request an
    /// action. Re-read the signed owner's UI off the media queue. Invalidate
    /// old results on a new call, stop, loss of video or a changed prompt.
    private func requestVoice(_ request: VoiceControl.Request) {
        let now = sp_clock()
        guard let k = keeper, k.began, !checkingAction, now-lastVoiceAction >= 0.18,
              lease.fresh(now), wrongRouteSince == nil, voice.matches(request),
              !readiness.expired(at: now), readiness.state == .typing || readiness.state == .paused ||
                readiness.state == .ready || readiness.state == .waitingInput else { return }
        quietMic()
        readiness.invalidateObservation()
        lastVoiceAction = now
        checkingAction = true
        publishVoice()
        let owner = k.owner
        modeQueue.async { [weak self, weak k] in
            guard let self, let k else { return }
            // All potentially blocking AX calls stay off the media and lease
            // queue, including checks after a UI action. No extra keep-alives.
            func allowed() -> Bool {
                let stamp = sp_clock()
                return self.keeper === k && self.phase == .live && k.began &&
                    self.checkingAction && self.lastVoiceAction == now && stamp - now < 4.3 &&
                    self.lease.fresh(stamp) && !self.readiness.expired(at: stamp) && self.wrongRouteSince == nil &&
                    stamp - self.agentSince < Double(self.limit) &&
                    stamp - self.lastSound < Double(self.idleLimit)
            }
            let outcome = VoiceSequence.run(
                clock: sp_clock,
                inspect: { SkydiveKeys.surface(owner) },
                authorize: { reading in
                    self.queue.sync {
                        allowed() && sp_clock()-now < 1.2 &&
                        self.voice.authorize(request, refreshed: reading, at: sp_clock())
                    }
                },
                supervised: { self.queue.sync { allowed() } },
                wait: { usleep(130_000) })
            self.queue.async { [weak self, weak k] in
                guard let self, let k, self.keeper === k, self.lastVoiceAction == now,
                      self.phase == .live else { return }
                self.checkingAction = false
                let stamp = sp_clock()
                self.probeAfter = stamp + 0.20
                self.voice.completed(outcome, at: stamp)
                if let observed = outcome.observed { self.readiness.observe(.visible(observed), at: stamp) }
                self.publishVoice()
            }
        }
    }

    private func publishVoice() {
        guard phase == .live else { return }
        let now = sp_clock()
        guard !readiness.expired(at: now) else { return end(readiness.failure) }
        let state = readiness.update(control: voice, acting: checkingAction, live: true, at: now)
        if unmuted && !readiness.allowsAudio(at: now) { quietMic() }
        var current = SessionUpdate(seconds: max(0,limit-Int(now-agentSince)),
                                    quiet: max(0,idleLimit-Int(now-lastSound)), input: lastRoute)
        current.readiness = state
        current.voiceMode = voice.mode
        current.usagePrompt = voice.prompt
        current.changingVoice = checkingAction || voice.changing
        current.voiceIssue = checkingAction ? nil : voice.issue
        if voice.mode == .voice, lastRoute == .waiting { current.systemMic = serviceMic }
        current.micSignal = micSignal.sample(renders: mic.snapshot().stats.phoneRendersWithSound,
                                             enabled: unmuted && !voice.blocksMic && !checkingAction, now: now)
        if current != update, let packet = try? Frame(.activity, current) {
            if current.readiness?.state != update?.readiness?.state || update?.voiceIssue != current.voiceIssue {
                // No device IDs, window strings, call identifiers or audio.
                let mode = state.state.rawValue
                let route = lastRoute.rawValue
                let system = serviceMic
                Self.log.notice("State=\(mode, privacy: .public) route=\(route, privacy: .public) service=\(system, privacy: .public)")
                let label: String
                switch state.state {
                case .switching, .checking: label = "Проверяю готовность Skydive…"
                case .hidden: label = "Окно Skydive не видно. Откройте его с iPhone."
                case .unreadable: label = "Режим Skydive пока не определён"
                case .access: label = "Проверьте разрешение на управление Mac"
                case .waitingInput: label = "Жду подключения SkyPort Mic к Skydive"
                case .wrongInput: label = "Выбран другой микрофон"
                case .typing: label = "В Skydive выбран текст"
                case .paused: label = current.voiceIssue == .stillPaused ? "Skydive остался на паузе." :
                        "Skydive на паузе. Подтвердите расход на iPhone."
                case .ready: label = "Голос включён. Звуковой вход доступен"
                }
                change(.live, label)
            }
            active?.send(packet)
            update = current
        }
    }

    private func checkAudio() {
        guard phase == .live || phase == .preparing else { return }
        guard let device = AudioDevices.find(named: PhoneMicOutput.deviceName),
              AudioDevices.defaultInput() == device else { return end("Вход звука на Mac изменился.") }
        switch mic.recoverIfStopped() {
        case .stopped: return end("Виртуальный микрофон недоступен.")
        case .restarted: failedAudioAt = sp_clock()
        case .notNeeded: break
        }
        let snap = mic.snapshot()
        let now = sp_clock()
        if snap.engineRunning && !mic.isRouted(to:device) { return end("Изменился выход SkyPort Mic.") }
        if snap.engineRunning && snap.stats.renderCalls > lastRenderCount { failedAudioAt = nil }
        else if let t = failedAudioAt, now-t > 2 { return end("Нет сигнала SkyPort Mic.") }
        else if failedAudioAt == nil { failedAudioAt = now }
        lastRenderCount = snap.stats.renderCalls
        guard let keeper, keeper.owner.pid > 0 else { return }
        pollVoice(keeper, now: now)
        let route = AudioDevices.inputRoute(bundlePrefix:SkydiveKeys.bundleID, expected:device)
        if route == .other {
            unmuted = false
            mic.silence()
            if let started = wrongRouteSince, now-started >= 0.7 {
                return end("Skydive выбрал другой микрофон. Проверьте вход звука на Mac.")
            }
            if wrongRouteSince == nil { wrongRouteSince = now }
        } else { wrongRouteSince = nil }
        lastRoute = route
        serviceMic = false
        let serviceRoute: VoiceInput = route == .waiting ?
            AudioDevices.inputRoute(bundlePrefix: VoiceDiagnostics.captureService, expected: device) : .waiting
        serviceMic = VoiceDiagnostics.systemMic(direct: route, mode: voice.mode, service: serviceRoute)
        readiness.audio(route, service: serviceRoute, at: now)
        publishVoice()
    }
    private func beginTimer() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now()+0.1, repeating: 0.15, leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in self?.tick() }
        timer = t
        t.resume()
    }
    /// Only a negotiated Internet *desktop* may wait for a new independent
    /// image. There is no reconnect, agent start, or renewal of the old lease.
    private func recoverPreview(_ call: Call, at now: Double) -> Bool {
        guard phase == .preview, active === call, call.remote, keeper == nil, ticket == nil,
              startingPreview == nil, service, permitted, canUseInternet,
              !screens.isEmpty, SkydiveKeys.unlocked, let encoder,
              let reset = PreviewSignal(.reset,display:selected,frame:sequence).packet,
              previewRecovery.begin(after:sequence,at:now,lease:&lease)
        else { return false }
        pointer?.cancelDrag()
        pendingDetailWindow = nil
        lastObservation = nil
        detailDelivery = FocusDelivery()
        // The ordered reset precedes the first independent picture. Discard
        // old callbacks and request a new capture even on an idle desktop.
        call.send(reset)
        let previous = remoteVideo.tier.rawValue
        remoteVideo.restartPreview(at:now)
        encoder.refining(true)
        encoder.apply(remoteVideo.plan(at:now))
        let limited = previewRecovery.metered == true
        Self.previewLog.notice("recovery=started tier=\(previous, privacy: .public) metered=\(limited, privacy: .public)")
        return true
    }
    private func previewFailed() {
        Self.previewLog.notice("recovery=expired")
        end("Сеть не успела передать свежий кадр. Подключитесь ещё раз.")
    }
    private func tick() {
        guard let call = active, phase != .stopping else { return }
        let now = sp_clock()
        pointer?.expireFocus(at: now)
        if let pointer, pointer.dragging {
            if pointerAccess(at:now) != .sent || !lease.fresh(now) { pointer.cancelDrag() }
            else { pointer.checkDrag(now) }
        }
        if now-lastPing > Liveness.pingInterval { lastPing = now; call.send(Frame(kind:.ping)) }
        if call.isSilentTooLong { return end("iPhone перестал отвечать.") }
        if phase == .choosing || phase == .enrolling {
            if now-handshakeBeganAt > 6 { end("Время подключения истекло.") }
            return
        }
        if previewRecovery.expired(at:now) { return previewFailed() }
        if lease.expired(now) {
            if recoverPreview(call,at:now) { return }
            if let start = startingPreview, phase == .preview {
                finishPreviewStart("expired")
                if start.queued == 0 { return end("Mac не успел подготовить первый кадр за 8 с.") }
                if start.rejected > 0 { return end("За 8 с не получено подтверждение свежего кадра с iPhone.") }
                return end("За 8 с Mac не получил от iPhone подтверждение показа экрана.")
            }
            if phase == .preview && call.remote {
                Self.previewLog.notice("preview=lost tier=\(self.remoteVideo.tier.rawValue, privacy: .public)")
            }
            return end("Потеряно подтверждение видео с iPhone.")
        }
        if call.remote {
            applyDetailWindow(at:now)
            encoder?.apply(remoteVideo.plan(at:now))
        }
        if now-lastHealth > 0.45 {
            lastHealth = now
            guard SkydiveKeys.unlocked else { return end("Mac заблокирован.") }
            checkAudio()
        }
        guard phase == .preparing || phase == .live else { return }
        if phase == .live && readiness.expired(at: now) { return end(readiness.failure) }
        if phase == .live && unmuted && now-micRenewal > 2.5 {
            return end("Прервалась передача звука с iPhone.")
        }
        if now-agentSince > Double(limit) { return end("Достигнут лимит сеанса.") }
        if now-lastSound > Double(idleLimit) { return end("Нет речи дольше установленного лимита.") }
        if phase == .preparing {
            if let readyAt, now >= readyAt, keeper == nil {
                // Starting Skydive is allowed only after the hardware has actually
                // requested audio and the destination has survived the input change.
                guard let device = AudioDevices.find(named:PhoneMicOutput.deviceName),
                      AudioDevices.defaultInput() == device, mic.isRouted(to:device),
                      mic.snapshot().stats.renderCalls > 0 else {
                    if now - readyAt > 1.5 { end("SkyPort Mic не готов. Проверьте звук на Mac.") }
                    return
                }
                do { try arm() } catch { return end("Защита не запущена. Проверьте SkyPort на Mac.") }
            }
            guard let k = keeper, k.began else { return }
            if k.owner.pid == 0 {
                let owner = sp_current()
                if owner.pid == 0 { return }
                k.observeLaunch(owner)
                SkydiveKeys.runningSkydive?.activate()
            }
            // The keeper now owns an identified process. Phone controls for
            // speech require a separate, revocable readiness grant.
            guard lease.fresh(now) else { return }
            guard sp_matches(k.owner) == 1 else { return end("Не удалось подтвердить процесс Skydive.") }
            guard let device = AudioDevices.find(named:PhoneMicOutput.deviceName),
                  AudioDevices.defaultInput() == device, mic.isRouted(to:device),
                  mic.snapshot().stats.renderCalls > 0 else {
                return end("Недоступен SkyPort Mic.")
            }
            guard wrongRouteSince == nil else { return }
            change(.live, "Проверяю окно Skydive…")
            call.send(Frame(kind: .active))
            publishVoice()
        }
    }
    private func end(_ reason: String) {
        guard active != nil, phase != .stopping else { return }
        keeper?.stop()
        shutMedia(reason)
        if keeper == nil { finish(.preview, reason: reason) }
    }
    private func shutMedia(_ reason: String) {
        ending = reason
        change(.stopping, "Завершаю сеанс…")
        unmuted = false
        timer?.cancel()
        timer = nil
        stopCapture()
        mic.stop()
        readyAt = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
    }
    private func restoreMic() {
        if case .failed = input.restore() { emit(.notice("Проверьте выбранный микрофон в настройках звука.")) }
    }
    private func finish(_ verification: StopReport.Verification, reason: String) {
        let processGone = sp_current().pid == 0 && SkydiveKeys.runningSkydive == nil
        let actual:StopReport.Verification = ticket != nil && verification == .preview ?
            (processGone ? .absent : .unknown) : verification
        let report = StopReport(actual, reason)
        if let ticket, paired != nil {
            if verification == .forced || verification == .stopped { receipt = (ticket,report) }
            self.ticket = nil
        }
        let old = active
        pendingGrant = nil
        active = nil
        if let frame = try? Frame(.ended,report) { old?.send(frame) }
        old?.close(sendBye: true)
        if processGone || actual == .stopped || actual == .forced { restoreMic() }
        else if input.needsRestore { emit(.notice("Закройте Skydive на Mac. Вход оставлен на SkyPort Mic.")) }
        shutdownComplete()
        change(.idle, actual == .preview ? reason : report.title + ". " + reason)
    }
}
