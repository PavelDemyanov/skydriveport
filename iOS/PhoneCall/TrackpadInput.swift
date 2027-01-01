import CallCore
import UIKit
import UIKit.UIGestureRecognizerSubclass

enum SwipeTarget: String, CaseIterable {
    case automatic, spaces, screens

    var title: String {
        switch self {
        case .automatic: return "Автоматически"
        case .spaces: return "Рабочие столы macOS"
        case .screens: return "Дисплеи Mac"
        }
    }
    var symbol: String {
        switch self {
        case .automatic: return "arrow.left.arrow.right"
        case .spaces: return "rectangle.on.rectangle"
        case .screens: return "display.2"
        }
    }
    func usesMonitors(_ count: Int) -> Bool { self == .screens || (self == .automatic && count > 1) }
    func hint(displays: Int) -> String {
        if usesMonitors(displays) {
            return displays < 2 ? "Для переключения нужен второй дисплей. Можно выбрать рабочие столы macOS." :
                "Влево — следующий дисплей, вправо — предыдущий. При смене дисплея микрофон выключается."
        }
        return "Влево — следующий рабочий стол, вправо — предыдущий. На Mac должны работать сочетания ⌃→ и ⌃← в Mission Control."
    }
}

enum ScreenMode: String, CaseIterable {
    case trackpad, direct, viewOnly

    var title: String {
        switch self {
        case .trackpad: return "Тачпад"
        case .direct: return "Прямое касание"
        case .viewOnly: return "Только просмотр"
        }
    }
    var symbol: String {
        switch self {
        case .trackpad: return "cursorarrow.motionlines"
        case .direct: return "hand.tap"
        case .viewOnly: return "eye"
        }
    }
    var hint: String {
        switch self {
        case .trackpad:
            return "Ведите пальцем для движения курсора. Для выделения или переноса удержите палец до вибрации и ведите. Тап — клик, двумя — правый. Два пальца — прокрутка и масштаб, три — смена экрана."
        case .direct:
            return "Тап — левый клик. Удержите и отпустите — правый. Удержите и ведите для выделения или переноса. Сразу ведите для сдвига картинки. Два пальца — масштаб и прокрутка, три — смена экрана."
        case .viewOnly:
            return "Двойной тап и щипок меняют масштаб. Увеличенное изображение можно двигать одним пальцем. Клики выключены."
        }
    }
}

/// Classify all simultaneous contacts before changing zoom or sending input.
/// Locations are window-relative, so moving the viewport cannot feed its own
/// shift back into the next sample. The recognizer resets only after all lifts.
final class TrackpadRecognizer: UIGestureRecognizer {
    var directMode = false
    var start: (() -> Void)?
    var additionalFinger: (() -> Void)?
    var output: ((TrackpadGesture.Output) -> Void)?
    var directStart: ((CGPoint) -> Void)?
    var directOutput: ((DirectContact.Output) -> Void)?
    var pairOrigin: ((CGPoint) -> Void)?
    var groupLift: (() -> Void)?
    var groupOutput: ((FingerGroup.Output) -> Void)?
    var finish: ((_ cancelled: Bool) -> Void)?
    private var group = FingerGroup()
    private var direct = DirectContact()
    private var lifted = false
    private var discarded = false
    private var contacts = [ObjectIdentifier: Int]()
    var hasContacts: Bool { !contacts.isEmpty }
    private(set) var finger: (start: CGPoint, position: CGPoint)?
    private var sequence = 0
    private var gesture = TrackpadGesture()
    private var timer: Timer?

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let first = contacts.isEmpty
        if first {
            gesture = TrackpadGesture()
            direct = DirectContact()
            group = FingerGroup()
            lifted = false
            discarded = false
            start?()
        }
        if lifted { abandon() }
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            sequence += 1
            contacts[ObjectIdentifier(touch)] = sequence
            if !directMode { gesture.begin(sequence, at: touch.location(in:nil), time:touch.timestamp) }
        }
        guard !discarded else { return }
        if contacts.count > 1 {
            finger = nil
            timer?.invalidate()
            direct.cancel()
            additionalFinger?()
            guard !discarded else { return }
            let points = snapshot(event)
            guard points.count == contacts.count else { return abandon() }
            if points.count == 2 {
                let p = Array(points.values)
                pairOrigin?(CGPoint(x:(p[0].x+p[1].x)*0.5, y:(p[0].y+p[1].y)*0.5))
            }
            group.begin(points, at:event.timestamp)
        } else if first, let touch = touches.first {
            let origin = touch.location(in:nil)
            finger = (origin,origin)
            if directMode {
                direct.begin(origin, at: touch.timestamp)
                directStart?(origin)
            }
            let delay = directMode ? DirectContact.holdTime : TrackpadGesture.holdTime
            let hold = Timer(fireAt:Date(timeIntervalSinceNow:delay + 0.006), interval:0, target:self,
                             selector:#selector(holdFired), userInfo:nil, repeats:false)
            RunLoop.main.add(hold, forMode: .common)
            timer = hold
        }
    }

    private func snapshot(_ event: UIEvent) -> [Int: CGPoint] {
        var points = [Int: CGPoint]()
        for touch in event.allTouches ?? [] {
            if let id = contacts[ObjectIdentifier(touch)] { points[id] = touch.location(in: nil) }
        }
        return points
    }

    private func sample(_ event: UIEvent) {
        guard !discarded, !lifted, contacts.count >= 2 else { return }
        if let effect = group.sample(snapshot(event), at: event.timestamp) {
            gesture.cancel()
            groupOutput?(effect)
        }
    }
    private func emit(_ effect: DirectContact.Output?) {
        guard let effect, !discarded else { return }
        timer?.invalidate()
        directOutput?(effect)
    }
    @objc private func holdFired() {
        guard !discarded, !lifted, contacts.count == 1 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if directMode { emit(direct.hold(at: now)) }
        else if let effect = gesture.hold(time: now) { output?(effect) }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !discarded, !lifted else { return }
        sample(event)
        for touch in touches {
            guard let id = contacts[ObjectIdentifier(touch)] else { continue }
            finger?.position = touch.location(in:nil)
            if directMode {
                if contacts.count == 1 { emit(direct.move(touch.location(in:nil), at: touch.timestamp)) }
            } else if let effect = gesture.move(id, to: touch.location(in: nil), time: touch.timestamp) {
                timer?.invalidate()
                output?(effect)
            }
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        timer?.invalidate()
        sample(event)
        if !discarded, !lifted, contacts.count > 1 { groupLift?() }
        let single = !lifted && contacts.count == 1
        lifted = true
        group.cancel()
        for touch in touches {
            guard let id = contacts.removeValue(forKey: ObjectIdentifier(touch)), !discarded else { continue }
            if directMode {
                if single { emit(direct.end(touch.location(in:nil), at:touch.timestamp)) }
            } else if let effect = gesture.end(id, at: touch.location(in: nil), time: touch.timestamp) {
                output?(effect)
            }
        }
        if contacts.isEmpty {
            finish?(discarded)
            state = .failed
        }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        abandon()
        state = .failed
    }
    func abandon() {
        timer?.invalidate()
        discarded = true
        group.cancel()
        direct.cancel()
        gesture.cancel()
        finish?(true)
    }
    override func reset() {
        if !contacts.isEmpty { abandon() }
        super.reset()
        timer?.invalidate()
        timer = nil
        finger = nil
        contacts.removeAll(keepingCapacity: true)
        sequence = 0
        gesture = TrackpadGesture()
        direct = DirectContact()
    }
}

/// Keep only a summed displacement, never a queue of touch samples. Flush
/// before lifting so an immediate tap is ordered after the last movement.
@MainActor
final class TrackpadMotion {
    var send: ((TrackpadAction) -> Bool)?
    var relay = false
    private var pending = CGPoint.zero
    private var timer: Timer?
    private var sentAt = -Double.infinity
    private var earliest = -Double.infinity

    func begin(_ sender: ((TrackpadAction) -> Bool)?) {
        cancel()
        // Briefly buffer a flick until both contacts of a pinch can land.
        // Taps are not delayed, and lifting flushes a short one-finger stroke.
        earliest = CACurrentMediaTime()+0.05
        send = sender
    }

    func add(_ step: CGPoint) {
        pending.x += step.x
        pending.y += step.y
        guard timer == nil else { return }
        let interval = relay ? 1.0/18 : 1.0/30
        let wait = max(earliest, sentAt+interval) - CACurrentMediaTime()
        if wait <= 0 { flush(); return }
        let next = Timer(timeInterval: wait, target: self, selector: #selector(flush), userInfo: nil, repeats: false)
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }
    @objc func flush() {
        timer?.invalidate()
        timer = nil
        let delta = pending
        pending = .zero
        guard delta != .zero, let send else { return }
        let action = TrackpadAction.move(dx: max(-2, min(2, delta.x)), dy: max(-2, min(2, delta.y)))
        if send(action) { sentAt = CACurrentMediaTime() } else { cancel() }
    }
    func discardTravel() {
        timer?.invalidate()
        timer = nil
        pending = .zero
    }
    func cancel() {
        discardTravel()
        send = nil
    }
}

/// The host sees the first real movement, one bounded stream of total
/// travel, then exactly one end. Renew only while the same touch is down.
@MainActor
final class DragDelivery {
    typealias Sender = (MouseDrag.Phase, CGPoint) -> Bool
    private var send: Sender?
    private var travel = CGPoint.zero
    private var delivered = CGPoint.zero
    private var timer: Timer?
    private var last = 0.0
    private var cadence = 1.0 / 30
    var active: Bool { send != nil }
    var onFailure: (() -> Void)?

    @discardableResult
    func begin(_ first: CGPoint, relay: Bool, send: @escaping Sender) -> Bool {
        guard !active, first != .zero, send(.begin,first) else { return false }
        self.send = send
        travel = first
        delivered = first
        cadence = relay ? 1.0 / 18 : 1.0 / 30
        last = CACurrentMediaTime()
        schedule(after:MouseDrag.renewal)
        return true
    }

    func move(_ step: CGPoint, absolute: Bool) {
        guard active else { return }
        travel = absolute ? step : CGPoint(x:travel.x+step.x, y:travel.y+step.y)
        let wait = last + cadence - CACurrentMediaTime()
        if wait <= 0 { flush() } else { schedule(after:wait) }
    }

    private func schedule(after delay: Double) {
        timer?.invalidate()
        let next = Timer(timeInterval:max(0.001,delay),target:self,
                         selector:#selector(flush),userInfo:nil,repeats:false)
        timer = next
        RunLoop.main.add(next, forMode:.common)
    }

    @objc private func flush() {
        guard let send else { return }
        let elapsed = CACurrentMediaTime()-last
        if travel == delivered && elapsed < MouseDrag.renewal-0.002 {
            return schedule(after:MouseDrag.renewal-elapsed)
        }
        guard elapsed < MouseDrag.silence, send(.update,travel) else {
            end(cancelled:true)
            onFailure?()
            return
        }
        last = CACurrentMediaTime()
        delivered = travel
        schedule(after:MouseDrag.renewal)
    }

    func end(cancelled: Bool) {
        timer?.invalidate()
        timer = nil
        guard let send else { return }
        self.send = nil
        if cancelled || CACurrentMediaTime()-last >= MouseDrag.silence || !send(.finish,travel) {
            _ = send(.cancel,.zero)
        }
    }
}

/// One coalescing timer for both contact and momentum. A new touch, a
/// failed send, or any change to the input lease also stops the momentum.
@MainActor
final class TrackpadWheel {
    private var send: ((DesktopAction) -> Bool)?
    private var travel = WheelTravel()
    var coasting: Bool { travel.running }
    private var timer: Timer?
    private var sentAt = -Double.infinity
    private var relay = false
    private var nextInterval: Double { relay ? 1/22.0 : 1/40.0 }

    func begin(relay: Bool, send: ((DesktopAction) -> Bool)?) {
        cancel()
        self.relay = relay
        self.send = send
    }

    func add(_ step: CGPoint, elapsed: Double) {
        guard send != nil else { return }
        travel.add(step, elapsed: elapsed, now: CACurrentMediaTime())
        schedule()
    }

    func end() {
        guard send != nil else { return }
        travel.release(at: CACurrentMediaTime(), reduceMotion: UIAccessibility.isReduceMotionEnabled)
        flush()
        if !travel.running { cancel() }
    }

    private func schedule() {
        guard timer == nil, send != nil else { return }
        let wait = sentAt + nextInterval - CACurrentMediaTime()
        if wait <= 0 { flush(); return }
        let t = Timer(timeInterval: wait, target: self, selector: #selector(flush), userInfo: nil, repeats: false)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @objc private func flush() {
        timer?.invalidate()
        timer = nil
        guard let send else { return }
        let now = CACurrentMediaTime()
        let coasting = travel.running
        if let action = travel.packet(at: now), !send(action) { cancel(); return }
        sentAt = now
        if travel.running { schedule() }
        else if coasting { cancel() }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        travel = WheelTravel()
        send = nil
    }
}
