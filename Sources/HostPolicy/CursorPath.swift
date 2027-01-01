import CallCore
import Foundation

/// Scoped to one capture. A Mac with multiple displays may have its cursor
/// elsewhere. Only a deliberate movement brings it into this display.
public struct CursorPath {
    private var target: CGPoint?
    private var previousLocation: CGPoint?
    private var lastMove: UInt64 = 0
    private var movedAt = -Double.infinity
    private var primary: (location: CGPoint, time: TimeInterval)?
    public init() {}

    /// Account for a just-posted cursor move that Quartz has not painted yet.
    private func resolved(_ current: CGPoint, at now: Double) -> CGPoint {
        if let target, hypot(current.x-target.x, current.y-target.y) < 1 ||
            (previousLocation == current && now-movedAt < 0.065) { return target }
        return current
    }

    public func dragStart(_ request: MouseDrag, current: CGPoint, on bounds: CGRect, now: Double) -> CGPoint? {
        guard request.valid, request.phase == .begin else { return nil }
        if let origin = request.origin { return origin.location(in:bounds) }
        guard request.afterMotion == 0 || request.afterMotion == lastMove else { return nil }
        let here = resolved(current, at:now)
        guard let visible = ScreenPoint(location:here, in:bounds),
              request.viewport.contains(CGPoint(x:visible.x,y:visible.y)) else { return nil }
        return here
    }

    public mutating func apply(_ request: TrackpadCommand, current: CGPoint, on bounds: CGRect,
                               now: Double, doubleTime: Double,
                               post: (_ target: CGPoint, _ count: Int) -> Bool) -> CursorReply {
        let n = request.number
        guard request.valid, current.x.isFinite, current.y.isFinite, bounds.width >= 1, bounds.height >= 1,
              !bounds.isInfinite, !bounds.isNull else { return CursorReply(n, .stale) }
        let here = resolved(current, at:now)
        let location: CGPoint
        var count = 1
        switch request.action {
        case let .move(dx, dy):
            let start = bounds.contains(here) ? here : CGPoint(x: bounds.midX, y: bounds.midY)
            location = CGPoint(x: min(bounds.maxX-1, max(bounds.minX, start.x+dx*bounds.width)),
                               y: min(bounds.maxY-1, max(bounds.minY, start.y+dy*bounds.width)))
        case .primary, .secondary:
            // If the final motion was dropped, don't click the previous target.
            guard request.afterMotion == 0 || request.afterMotion == lastMove else { return CursorReply(n, .stale) }
            guard let visible = ScreenPoint(location: here, in: bounds),
                  request.viewport.contains(CGPoint(x: visible.x, y: visible.y)) else { return CursorReply(n, .outside) }
            location = here
            if request.action == .primary, let primary, now >= primary.time, now-primary.time <= doubleTime,
               hypot(primary.location.x-location.x, primary.location.y-location.y) < 4 { count = 2 }
        }
        guard let point = ScreenPoint(location: location, in: bounds),
              post(location, count) else { return CursorReply(n, .unavailable) }
        if request.action.isMotion {
            target = location
            previousLocation = current
            movedAt = now
            lastMove = n
        }
        primary = request.action == .primary && count == 1 ? (location, now) : nil
        return CursorReply(n, .sent, point)
    }
}
