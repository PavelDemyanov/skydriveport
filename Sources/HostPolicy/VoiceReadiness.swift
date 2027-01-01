import Foundation
import CallCore

/// Missing, slow, and untrusted UI are deliberately different. Only positive
/// evidence of a hidden panel can make a presentation command available.
public enum PanelObservation: Equatable, Sendable {
    case visible(VoiceReading)
    case hidden, unreadable, access
    public var reading: VoiceReading? {
        if case .visible(let value) = self { return value }
        return nil
    }
}

/// Pure policy for the lifetime of one managed call. This is separate from
/// the video lease, session cap, silence timer and the process watchdog.
/// No retry, heartbeat or audio packet renews the recovery deadline.
public struct VoiceReadiness {
    public static let recoveryLimit: Double = 20
    private var observation: PanelObservation?
    private var observedAt: Double?
    private var consecutiveSince: Double?
    private var routeSince: Double?
    private var routeAt: Double?
    private var direct: VoiceInput = .waiting
    private var service: VoiceInput = .waiting
    private var recoverySince: Double?
    private var reveal: UUID?
    private var revealUsed = false
    private var permit: UUID?
    private var lastPress: UInt64 = 0
    public private(set) var speaking: UUID?
    public private(set) var state: VoiceStatus.State = .checking
    public init() {}

    public mutating func observe(_ sample: PanelObservation, at now: Double) {
        if observation != sample || !fresh(observedAt, now, 2.5) {
            consecutiveSince = now
            reveal = nil
        }
        // A new period of successful use is required before another reveal.
        // Rapid hidden/unknown flicker cannot toggle the global shortcut.
        if case .visible = sample, now - (consecutiveSince ?? now) >= 1 { revealUsed = false }
        observedAt = now
        observation = sample
    }
    public mutating func audio(_ route: VoiceInput, service: VoiceInput, at now: Double) {
        if route != direct || self.service != service || !fresh(routeAt, now, 1.65) { routeSince = now }
        direct = route
        self.service = service
        routeAt = now
    }

    private func fresh(_ stamp: Double?, _ now: Double, _ age: Double) -> Bool {
        guard let stamp else { return false }
        return now >= stamp && now - stamp < age
    }
    private func classify(control: VoiceControl, acting: Bool, now: Double) -> VoiceStatus.State {
        if direct == .other { return .wrongInput }
        if acting || control.changing { return .switching }
        guard fresh(observedAt, now, 2.5), let observation else {
            return observedAt == nil ? .checking : .unreadable
        }
        switch observation {
        case .access: return .access
        case .hidden: return .hidden
        case .unreadable: return .unreadable
        case .visible(.paused): return .paused
        case .visible(.mode(.typing)): return .typing
        case .visible(.mode(.voice)):
            guard !control.blocksMic, control.mode == .voice else { return .checking }
            guard fresh(routeAt, now, 1.65),
                  direct == .virtual || VoiceDiagnostics.systemMic(direct: direct, mode: control.mode, service: service)
                else { return .waitingInput }
            // One transient Stop Voice at startup may be immediately followed
            // by a usage pause. Require distinct settled observations.
            guard let since = consecutiveSince, let observedAt, observedAt - since >= 0.35,
                  let routeSince, let routeAt, routeAt - routeSince >= 0.35 else { return .checking }
            return .ready
        }
    }

    @discardableResult
    public mutating func update(control: VoiceControl, acting: Bool, live: Bool, at now: Double) -> VoiceStatus {
        // A callback that arrives between the deadline and the next tick
        // must never clear an elapsed deadline or reopen speech.
        if expired(at: now) {
            reveal = nil
            permit = nil
            speaking = nil
            return status(at: now)
        }
        state = classify(control: control, acting: acting, now: now)
        if !live || state != .ready {
            permit = nil
            speaking = nil
        } else if permit == nil { permit = UUID() }
        if state != .hidden || !live { reveal = nil }
        else if reveal == nil, !revealUsed, let observedAt, let since = consecutiveSince, observedAt - since >= 0.4 {
            reveal = UUID()
        }
        if live && (state.needsRecovery || state == .switching) && recoverySince == nil { recoverySince = now }
        // A confirmed text composer and a recognized pause are valid states.
        // They are still subject to the normal silence and total session caps.
        if state == .ready || state == .typing || state == .paused { recoverySince = nil }
        return status(at: now)
    }

    public func status(at now: Double) -> VoiceStatus {
        let remaining = recoverySince.map { max(0, Int(ceil(Self.recoveryLimit - max(0, now - $0)))) }
        return VoiceStatus(state, stopIn: remaining, permit: permit, reveal: reveal, speaking: speaking)
    }
    public func expired(at now: Double) -> Bool {
        guard let recoverySince else { return false }
        return now - recoverySince >= Self.recoveryLimit
    }
    public var failure: String {
        switch state {
        case .hidden: return "Окно Skydive не появилось за 20 секунд. Запустите новый сеанс."
        case .access: return "SkyPort не может прочитать режим. Проверьте доступ к управлению Mac."
        case .waitingInput: return "За 20 секунд Skydive не открыл SkyPort Mic. Проверьте доступ Skydive к микрофону."
        default: return "Не удалось подтвердить готовность Skydive за 20 секунд. Запустите новый сеанс."
        }
    }
    public mutating func takeReveal(_ ticket: UUID, at now: Double) -> Bool {
        guard observation == .hidden, state == .hidden, reveal == ticket, !revealUsed, !expired(at: now),
              fresh(observedAt, now, 2.5) else { return false }
        revealUsed = true
        reveal = nil
        return true
    }
    public func allowsAudio(at now: Double) -> Bool {
        state == .ready && permit != nil && observation == .visible(.mode(.voice)) &&
        (direct == .virtual || (direct == .waiting && service == .virtual)) &&
        fresh(routeAt, now, 1.65) && fresh(observedAt, now, 2.5)
    }
    public mutating func grant(_ request: SpeechRequest, at now: Double) -> Bool {
        guard allowsAudio(at: now), request.permit == permit, speaking == nil,
              request.number > lastPress else { return false }
        lastPress = request.number
        speaking = request.id
        return true
    }
    public mutating func mute() { speaking = nil }
    public mutating func invalidateObservation() {
        observation = nil
        observedAt = nil
        consecutiveSince = nil
        reveal = nil
        permit = nil
        speaking = nil
    }
}
