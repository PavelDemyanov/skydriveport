import Foundation

/// A leftward swipe carries the current desktop off the left edge.
public enum PageDirection: Int, Sendable {
    case previous = -1, next = 1

    public func neighbour(of id: UInt32, in screens: [UInt32]) -> UInt32? {
        guard screens.count > 1, let index = screens.firstIndex(of: id) else { return nil }
        return screens[(index + rawValue + screens.count) % screens.count]
    }

    public var spaceShortcut: DesktopAction {
        .key(self == .next ? .right : .left, .control)
    }
}

/// A complete sample is required. Processing a set of touches sequentially
/// would briefly change their separation on every parallel scroll.
public struct FingerGroup: Sendable {
    public enum Output: Equatable, Sendable {
        case scroll(CGPoint, TimeInterval)
        case pinch(scale: CGFloat, anchor: CGPoint, center: CGPoint)
        case swipe(PageDirection)
    }
    private enum Phase { case waiting, pair, scroll, pinch, triple, done }
    private var phase = Phase.waiting
    private var ids = [Int]()
    private var origin = [CGPoint]()
    private var last = CGPoint.zero
    private var lastTime: TimeInterval = 0
    private var axisIsVertical = true
    public init() {}

    public mutating func begin(_ contacts: [Int: CGPoint], at time: TimeInterval) {
        guard time.isFinite, contacts.values.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return cancel() }
        switch (phase, contacts.count) {
        case (.waiting, 2): phase = .pair
        case (.waiting, 3), (.pair, 3): phase = .triple
        default: return cancel()
        }
        ids = contacts.keys.sorted()
        origin = ids.compactMap { contacts[$0] }
        last = .zero
        lastTime = time
    }

    public mutating func cancel() { phase = .done }

    public mutating func sample(_ contacts: [Int: CGPoint], at time: TimeInterval) -> Output? {
        guard phase != .done, phase != .waiting else { return nil }
        guard time.isFinite, time >= lastTime, contacts.count == ids.count,
              contacts.values.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { cancel(); return nil }
        let points = ids.compactMap { contacts[$0] }
        guard points.count == origin.count else { cancel(); return nil }
        let steps = zip(points, origin).map { CGPoint(x: $0.x - $1.x, y: $0.y - $1.y) }
        let delta = average(steps)
        if phase == .triple {
            // Require three intentional parallel strokes. A third finger resting
            // during a two-finger scroll must not switch desktops.
            let distance = abs(delta.x)
            if abs(delta.y) > max(36, distance) { cancel(); return nil }
            guard distance >= 46, distance >= 1.65 * abs(delta.y),
                  steps.allSatisfy({ $0.x * delta.x > 0 && abs($0.x) >= 0.53 * distance }) else { return nil }
            phase = .done
            return .swipe(delta.x < 0 ? .next : .previous)
        }
        let originalSpan = span(origin), currentSpan = span(points)
        if phase == .pair {
            let spread = abs(currentSpan - originalSpan)
            let travel = hypot(delta.x, delta.y)
            let aligned = steps[0].x * steps[1].x + steps[0].y * steps[1].y
            // Pinching with one stationary finger is a zoom too.
            if spread >= 5 && (spread > travel * 0.85 || aligned <= 0) {
                phase = .pinch
            } else if travel >= 5.5 && aligned > 0 && spread <= max(4, travel * 0.8) {
                // In a horizontal swipe the third contact can land a few
                // frames later. Avoid sending a stray horizontal wheel event.
                if abs(delta.x) > abs(delta.y) && time - lastTime < 0.048 { return nil }
                phase = .scroll
                axisIsVertical = abs(delta.y) * 1.22 >= abs(delta.x)
                let fraction = 4 / travel
                last = CGPoint(x: delta.x * fraction, y: delta.y * fraction)
            } else { return nil }
        }
        switch phase {
        case .pinch:
            // Contacts can first resolve a few points apart. Wait for a
            // useful baseline before amplifying that separation. Growing a
            // pinch must never briefly zoom out from the current scale.
            let scale = currentSpan >= originalSpan
                ? max(1, currentSpan / max(12, originalSpan))
                : max(0.01, currentSpan / max(1, originalSpan))
            return .pinch(scale: scale,
                          anchor: average(origin), center: average(points))
        case .scroll:
            let part = axisIsVertical ? CGPoint(x: 0, y: delta.y - last.y)
                                      : CGPoint(x: delta.x - last.x, y: 0)
            guard part != .zero else { return nil }
            defer { last = delta; lastTime = time }
            return .scroll(part, time - lastTime)
        default: return nil
        }
    }

    private func average(_ points: [CGPoint]) -> CGPoint {
        let n = CGFloat(points.count)
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / n, y: sum.y / n)
    }
    private func span(_ points: [CGPoint]) -> CGFloat {
        hypot(points[1].x - points[0].x, points[1].y - points[0].y)
    }
}

/// Natural scrolling in Mac pixels. Keep fractions between packets, cap
/// momentum, and use time rather than frame counts for the decay.
public struct WheelTravel: Sendable {
    private var pending = CGPoint.zero
    private var velocity = CGPoint.zero
    private var lastMoved: Double?
    private var coastStart: Double?
    private var previous: Double = 0
    public init() {}

    public mutating func add(_ step: CGPoint, elapsed: Double, now: Double) {
        guard step.x.isFinite, step.y.isFinite, elapsed.isFinite, now.isFinite else { return }
        let dt = min(0.1, max(1.0 / 120, elapsed))
        let speed = hypot(step.x, step.y) / dt
        let gain = 1.7 + min(1.55, speed / 530)
        func axis(_ travel: CGFloat, _ old: CGFloat) -> CGFloat {
            let target = max(-3700, min(3700, travel * gain / dt))
            return old * target <= 0 ? target : old * 0.53 + target * 0.47
        }
        velocity = CGPoint(x: axis(step.x, velocity.x), y: axis(step.y, velocity.y))
        pending.x += step.x * gain
        pending.y += step.y * gain
        lastMoved = now
    }

    public mutating func release(at now: Double, reduceMotion: Bool) {
        guard !reduceMotion, let lastMoved, now >= lastMoved, now - lastMoved < 0.08,
              hypot(velocity.x, velocity.y) >= 230 else { return }
        previous = now
        coastStart = now
    }

    public var running: Bool { coastStart != nil }

    public mutating func packet(at now: Double) -> DesktopAction? {
        if let began = coastStart, now > previous {
            let dt = now - previous
            previous = now
            if dt > 0.135 || now - began > 0.48 { coastStart = nil }
            else {
                let fade = exp(-dt * 9.5)
                pending.x += velocity.x * (1 - fade) / 9.5
                pending.y += velocity.y * (1 - fade) / 9.5
                velocity = CGPoint(x: velocity.x * fade, y: velocity.y * fade)
                if hypot(velocity.x, velocity.y) < 38 { coastStart = nil }
            }
        }
        func pixel(_ value: inout CGFloat) -> Int {
            let whole = value.rounded()
            value -= whole
            return Int(max(-480, min(480, whole)))
        }
        let x = pixel(&pending.x), y = pixel(&pending.y)
        return x == 0 && y == 0 ? nil : .scroll(x, y)
    }
}
