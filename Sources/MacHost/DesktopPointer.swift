import AppKit
import ApplicationServices
import CallCore
import HostPolicy

/// The call queue owns the pointer. The single, explicitly leased button
/// also has an independent release timer, even if the call queue stalls.
final class DesktopPointer {
    let display: CGDirectDisplayID
    let bounds: CGRect
    private var cursor = CursorPath()
    var keyboardGrant = KeyboardGrant<SecureResponder>()
    func expireFocus(at now: Double) { keyboardGrant.expire(at: now) }
    private var held: DragButton?
    var dragging: Bool { held?.active == true }
    var dragID: UInt64? { dragging ? held?.gesture : nil }
    deinit { held?.cancel() }

    func cancelDrag() {
        held?.cancel()
        held = nil
    }

    func checkDrag(_ now: Double) {
        guard let held else { return }
        if held.expired(now) || !canContinue { cancelDrag() }
    }

    private var canContinue: Bool {
        SkydiveKeys.unlocked && CGPreflightPostEventAccess() &&
            CGDisplayIsOnline(display) != 0 && CGDisplayIsActive(display) != 0 &&
            CGDisplayIsAsleep(display) == 0 && CGDisplayBounds(display) == bounds &&
            !CGEventSource.buttonState(.combinedSessionState, button:.right) &&
            !CGEventSource.buttonState(.combinedSessionState, button:.center)
    }

    func drag(_ request: MouseDrag, at now: Double) -> CursorReply {
        let n = request.number
        if request.phase == .begin {
            let state = available
            guard state == .sent else { return CursorReply(n,state) }
            guard let here = CGEvent(source:nil)?.location,
                  let start = cursor.dragStart(request, current:here, on:bounds, now:now),
                  let path = DragPath(request, at:start, on:bounds, now:now) else { return CursorReply(n,.outside) }
            guard let button = DragButton(path, post:{ $0.post(tap:.cghidEventTap) }) else {
                return CursorReply(n,.unavailable)
            }
            cursor = CursorPath()
            held = button
            return CursorReply(n,.sent,ScreenPoint(location:path.point,in:bounds))
        }
        guard let held, request.gesture == held.gesture else { return CursorReply(n,.stale) }
        guard request.phase != .cancel, canContinue, let next = held.advance(request, now:now) else {
            cancelDrag()
            return CursorReply(n,.stale)
        }
        if request.phase == .finish { self.held = nil }
        return CursorReply(n,.sent,ScreenPoint(location:next,in:bounds))
    }
    init?(_ display: CGDirectDisplayID) {
        guard CGDisplayIsOnline(display) != 0, CGDisplayIsActive(display) != 0 else { return nil }
        self.display = display
        bounds = CGDisplayBounds(display)
        guard !bounds.isEmpty, !bounds.isInfinite else { return nil }
    }

    var visiblePoint: ScreenPoint? {
        guard CGDisplayBounds(display) == bounds, let here = CGEvent(source: nil)?.location else { return nil }
        return ScreenPoint(location: here, in: bounds)
    }

    var available: CursorReply.Status {
        guard !dragging else { return .busy }
        guard CGDisplayIsOnline(display) != 0, CGDisplayIsActive(display) != 0,
              CGDisplayIsAsleep(display) == 0, CGDisplayBounds(display) == bounds else { return .stale }
        guard SkydiveKeys.unlocked, CGPreflightPostEventAccess() else { return .unavailable }
        guard !CGEventSource.buttonState(.combinedSessionState, button: .left),
              !CGEventSource.buttonState(.combinedSessionState, button: .right),
              !CGEventSource.buttonState(.combinedSessionState, button: .center) else { return .busy }
        return .sent
    }
    func click(_ point: ScreenPoint, button: DirectButton) -> ClickResult.Status {
        switch available {
        case .busy: return .busy
        case .unavailable: return .unavailable
        case .sent: break
        default: return .stale
        }
        guard let location = point.location(in: bounds), bounds.contains(location) else { return .stale }
        guard let events = Self.directEvents(at: location, button: button) else { return .unavailable }
        cursor = CursorPath()
        for event in events { event.post(tap: .cghidEventTap) }
        return .sent
    }
    func trackpad(_ request: TrackpadCommand, at now: TimeInterval) -> CursorReply {
        let status = available
        guard status == .sent else { return CursorReply(request.number, status) }
        guard let here = CGEvent(source: nil)?.location else { return CursorReply(request.number, .unavailable) }
        return cursor.apply(request, current: here, on: bounds, now: now, doubleTime: NSEvent.doubleClickInterval) { at, count in
            guard let events = Self.events(at: at, action: request.action, count: count) else { return false }
            for event in events { event.post(tap: .cghidEventTap) }
            return true
        }
    }

    // Prepare the move and both button edges before posting anything.
    static func directEvents(at location: CGPoint, button: DirectButton) -> [CGEvent]? {
        events(at: location, action:button == .secondary ? .secondary : nil, absolute:true)
    }

    /// Build the complete sequence before posting. Nil action is the original
    /// absolute click. A trackpad button never repositions to the finger.
    static func events(at location: CGPoint, action: TrackpadAction? = nil, count: Int = 1, absolute: Bool = false) -> [CGEvent]? {
        guard let source = CGEventSource(stateID: .privateState) else { return nil }
        source.localEventsSuppressionInterval = 0
        let kinds: [CGEventType]
        switch action {
        case nil: kinds = [.mouseMoved, .leftMouseDown, .leftMouseUp]
        case .move: kinds = [.mouseMoved]
        case .primary: kinds = [.leftMouseDown, .leftMouseUp]
        case .secondary: kinds = absolute ? [.mouseMoved, .rightMouseDown, .rightMouseUp] : [.rightMouseDown, .rightMouseUp]
        }
        var events: [CGEvent] = []
        for kind in kinds {
            guard let event = CGEvent(mouseEventSource: source, mouseType: kind,
                                      mouseCursorPosition: location, mouseButton: kind != .mouseMoved && action == .secondary ? .right : .left)
            else { return nil }
            event.flags = []
            if kind != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: Int64(count)) }
            events.append(event)
        }
        return events
    }
}

/// Only this owner may release the button. All paths use the same event
/// source and click number. Construct the return and up events before down,
/// so low memory cannot strand the button half way through a drag.
final class DragButton: @unchecked Sendable {
    private let lock = NSLock()
    private let source: CGEventSource
    private let post: (CGEvent) -> Void
    private var path: DragPath
    private let emergency: [CGEvent]
    let gesture: UInt64
    private let watchdog: DispatchSourceTimer
    private var deadline: UInt64 = 0

    init?(_ initial: DragPath, post: @escaping (CGEvent) -> Void) {
        let n = initial.gesture
        guard let source = CGEventSource(stateID:.privateState) else { return nil }
        source.localEventsSuppressionInterval = 0
        var rescue = initial
        guard let release = Self.events(rescue.cancel(), source:source, gesture:n, from:initial.point),
              let opening = Self.events(initial.opening, source:source, gesture:n, from:initial.origin),
              !release.isEmpty, !opening.isEmpty else { return nil }
        self.source = source
        self.post = post
        self.path = initial
        self.gesture = n
        self.emergency = release
        watchdog = DispatchSource.makeTimerSource(queue:.global(qos:.userInitiated))
        watchdog.setEventHandler { [weak self] in self?.checkSilence() }
        watchdog.resume()
        lock.withLock {
            arm()
            opening.forEach(post)
        }
    }

    deinit { cancel() }
    var active: Bool { lock.withLock { path.pressed } }
    func expired(_ now:Double) -> Bool { lock.withLock { !path.pressed || path.expired(at:now) } }
    private func arm() {
        let end = DispatchTime.now() + MouseDrag.silence
        deadline = end.uptimeNanoseconds
        watchdog.schedule(deadline:end, leeway:.milliseconds(8))
    }
    private func checkSilence() {
        lock.withLock {
            guard path.pressed else { return }
            if DispatchTime.now().uptimeNanoseconds >= deadline { cancelLocked() }
            else { watchdog.schedule(deadline:DispatchTime(uptimeNanoseconds:deadline)) }
        }
    }

    func advance(_ request: MouseDrag, now:Double) -> CGPoint? {
        lock.withLock {
            var next = path
            guard DispatchTime.now().uptimeNanoseconds < deadline,
                  let steps = next.advance(request, at:now),
                  let events = Self.events(steps, source:source, gesture:gesture, from:path.point) else {
                cancelLocked()
                return nil
            }
            path = next
            if path.pressed { arm() } else { watchdog.cancel() }
            events.forEach(post)
            return path.point
        }
    }

    func cancel() { lock.withLock { cancelLocked() } }
    private func cancelLocked() {
        guard path.pressed else { return }
        watchdog.cancel()
        let start = path.point
        let steps = path.cancel()
        (Self.events(steps, source:source, gesture:gesture, from:start) ?? emergency).forEach(post)
    }

    private static func events(_ steps:[DragPath.Step], source:CGEventSource, gesture:UInt64,
                               from start:CGPoint) -> [CGEvent]? {
        var result: [CGEvent] = []
        var previous = start
        for step in steps {
            let kind: CGEventType, point: CGPoint
            switch step {
            case .position(let p): kind = .mouseMoved; point = p
            case .down(let p): kind = .leftMouseDown; point = p
            case .drag(let p): kind = .leftMouseDragged; point = p
            case .up(let p): kind = .leftMouseUp; point = p
            }
            guard let event = CGEvent(mouseEventSource:source, mouseType:kind,
                                      mouseCursorPosition:point, mouseButton:.left) else { return nil }
            event.flags = []
            if kind != .mouseMoved {
                event.setIntegerValueField(.mouseEventClickState,value:1)
                event.setIntegerValueField(.mouseEventNumber,value:Int64(1 + gesture % 32766))
            }
            if kind == .leftMouseDragged {
                event.setIntegerValueField(.mouseEventDeltaX,value:Int64((point.x-previous.x).rounded()))
                event.setIntegerValueField(.mouseEventDeltaY,value:Int64((point.y-previous.y).rounded()))
            }
            previous = point
            result.append(event)
        }
        return result
    }
}
