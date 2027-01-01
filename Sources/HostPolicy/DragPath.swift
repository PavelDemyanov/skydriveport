import Foundation
import CallCore

/// One lifetime per real left-button drag. Only an explicit, timely finish
/// may drop at the destination. On interruption the host returns to the
/// initial point before releasing. No keys are sent to unrelated applications.
public struct DragPath: Sendable {
    public enum Step: Equatable, Sendable {
        case position(CGPoint), down(CGPoint), drag(CGPoint), up(CGPoint)
    }

    public let gesture: UInt64
    public let origin: CGPoint
    public let bounds: CGRect
    private let display: UInt32
    private let live: Bool
    private let direct: Bool
    public private(set) var point: CGPoint
    public private(set) var latest: UInt64
    private var lastTime: TimeInterval
    private var lastTravel: CGPoint
    public private(set) var pressed = false

    public init?(_ command: MouseDrag, at origin: CGPoint, on bounds: CGRect, now: Double) {
        guard command.phase == .begin, command.valid, now.isFinite,
              ScreenPoint(location:origin,in:bounds) != nil,
              bounds.width >= 1, bounds.height >= 1 else { return nil }
        self.gesture = command.gesture
        self.origin = origin
        self.bounds = bounds
        self.display = command.display
        self.live = command.live
        self.direct = command.origin != nil
        self.point = origin
        self.latest = command.number
        self.lastTime = now
        self.lastTravel = .zero
        self.point = destination(command.travel)
        self.lastTravel = command.travel
        // At a physical edge, motion entirely outside the display is not a click.
        guard hypot(point.x-origin.x, point.y-origin.y) >= 1 else { return nil }
        self.pressed = true
    }

    public var opening: [Step] {
        guard pressed, latest == gesture else { return [] }
        var events: [Step] = direct ? [.position(origin)] : []
        events.append(.down(origin))
        // Cross the system drag threshold near the source, even if a fast
        // stroke arrived as only one coalesced move.
        let dx = point.x-origin.x, dy = point.y-origin.y
        let distance = hypot(dx,dy)
        if distance > 12 {
            events.append(.drag(CGPoint(x:origin.x+dx*8/distance, y:origin.y+dy*8/distance)))
        }
        events.append(.drag(point))
        return events
    }

    public func expired(at now: TimeInterval) -> Bool {
        !now.isFinite || now < lastTime || now-lastTime >= MouseDrag.silence
    }

    private func destination(_ offset: CGPoint) -> CGPoint {
        // An absolute drag follows the finger. A relative drag can reverse
        // immediately at the edge, without paying back overshoot.
        let base = direct ? origin : point
        let prior = direct ? CGPoint.zero : lastTravel
        return CGPoint(x:min(bounds.maxX-1, max(bounds.minX,base.x+(offset.x-prior.x)*bounds.width)),
                       y:min(bounds.maxY-1, max(bounds.minY,base.y+(offset.y-prior.y)*bounds.width)))
    }

    /// Empty means a stationary heartbeat. Nil means the command was denied.
    public mutating func advance(_ command: MouseDrag, at now: TimeInterval) -> [Step]? {
        guard pressed, command.valid, command.gesture == gesture, command.number > latest,
              command.display == display, command.live == live, !expired(at:now),
              command.phase == .update || command.phase == .finish else { return nil }
        latest = command.number
        lastTime = now
        let next = destination(command.travel)
        var steps: [Step] = []
        if next != point { steps.append(.drag(next)) }
        point = next
        lastTravel = command.travel
        if command.phase == .finish {
            pressed = false
            steps.append(.up(next))
        }
        return steps
    }

    public mutating func cancel() -> [Step] {
        guard pressed else { return [] }
        pressed = false
        let move = point != origin
        point = origin
        return move ? [.drag(origin), .up(origin)] : [.up(origin)]
    }
}
