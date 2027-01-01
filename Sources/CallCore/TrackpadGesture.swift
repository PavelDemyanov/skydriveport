import Foundation

/// One physical contact sequence has a single owner. Once a second finger
/// joins, no remaining finger can start a cursor drag or produce a left tap.
public struct TrackpadGesture: Sendable {
    public static let holdTime: TimeInterval = 0.33
    public static let slop = 5.5
    public enum Output: Equatable, Sendable {
        case primary, secondary, hold
        case motion(CGPoint, TimeInterval)
        case drag(CGPoint, TimeInterval)
    }

    private enum Phase { case waiting, single, cursor, armed, dragging, pair, ignored }
    private var phase = Phase.waiting
    private var origins: [Int: CGPoint] = [:]
    private var current: [Int: CGPoint] = [:]
    private var lifted = Set<Int>()
    private var since: TimeInterval = 0
    private var previous: TimeInterval = 0

    public init() {}

    public mutating func begin(_ id: Int, at point: CGPoint, time: TimeInterval) {
        guard point.x.isFinite, point.y.isFinite, time.isFinite, origins[id] == nil else { return cancel() }
        switch phase {
        case .waiting:
            since = time
            previous = time
            phase = .single
        case .single where time >= since && time-since <= 0.17:
            phase = .pair
        default:
            return cancel()
        }
        origins[id] = point
        current[id] = point
    }

    public mutating func cancel() { phase = .ignored }

    public mutating func hold(time: TimeInterval) -> Output? {
        guard phase == .single, time.isFinite, time >= previous, time-since >= Self.holdTime else { return nil }
        phase = .armed
        return .hold
    }

    private func separation(_ positions: [Int: CGPoint]) -> Double? {
        guard positions.count == 2, let a = positions.first,
              let b = positions.first(where: { $0.key != a.key }) else { return nil }
        return hypot(a.value.x-b.value.x, a.value.y-b.value.y)
    }

    public mutating func move(_ id: Int, to point: CGPoint, time: TimeInterval) -> Output? {
        guard !lifted.contains(id), let origin = origins[id], let prior = current[id],
              point.x.isFinite, point.y.isFinite, time.isFinite, time >= previous else { cancel(); return nil }
        current[id] = point
        let travel = hypot(point.x-origin.x, point.y-origin.y)
        let step = CGPoint(x: point.x-prior.x, y: point.y-prior.y)
        let elapsed = time-previous
        previous = time
        switch phase {
        case .pair:
            if travel > Self.slop { cancel() }
            if let a = separation(origins), let b = separation(current), abs(a-b) >= 5 { cancel() }
            return nil
        case .single where time-since >= Self.holdTime, .armed:
            // Wait out ordinary hand tremor. No down/up pair for a hold
            // that never left the target, even on a delayed timer.
            let justArmed = phase == .single
            phase = .armed
            guard travel > Self.slop else { return justArmed ? .hold : nil }
            phase = .dragging
            return .drag(CGPoint(x:point.x-origin.x,y:point.y-origin.y),elapsed)
        case .single:
            guard travel > Self.slop else { return nil }
            phase = .cursor
            // Consume only the start threshold, so a slow precise drag
            // doesn't begin with a jump when the finger leaves the dead zone.
            let scale = (travel-Self.slop) / travel
            return .motion(CGPoint(x: (point.x-origin.x)*scale, y: (point.y-origin.y)*scale), elapsed)
        case .cursor: return step == .zero ? nil : .motion(step, elapsed)
        case .dragging: return step == .zero ? nil : .drag(step,elapsed)
        case .waiting, .ignored: return nil
        }
    }

    /// Check the final locations too. UIKit may fold the final movement into
    /// touchesEnded. Keep pair ownership until *both* fingers have lifted.
    public mutating func end(_ id: Int, at point: CGPoint, time: TimeInterval) -> Output? {
        let last = move(id, to: point, time: time)
        lifted.insert(id)
        // Keep the first lift position for a pinch whose final sample is
        // delivered entirely in touchesEnded.
        guard lifted.count == current.count else { return nil }
        defer { phase = .ignored }
        switch phase {
        case .single where time-since < Self.holdTime: return .primary
        case .pair where time-since < Self.holdTime: return .secondary
        default: return last
        }
    }

    /// A short, slow stroke offers fine positioning; a flick crosses the
    /// screen. Width is the zoomed image width in UIKit points.
    public static func delta(_ step: CGPoint, seconds: TimeInterval, width: Double) -> CGPoint {
        guard width.isFinite, width > 0, step.x.isFinite, step.y.isFinite, seconds.isFinite else { return .zero }
        let velocity = hypot(step.x, step.y) / min(0.06, max(1.0/120, seconds))
        let gain = 0.32 + 1.18 * min(1, max(0, (velocity-40)/360))
        return CGPoint(x: step.x*gain/width, y: step.y*gain/width)
    }
}
