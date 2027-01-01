import Foundation

/// The same contact may pan immediately, or drag an object after a hold.
/// Delay the right button until lift, when it can no longer become a drag.
public struct DirectContact: Sendable {
    public static let holdTime: TimeInterval = 0.48
    public static let tolerance: CGFloat = 8
    public static let doubleInterval: TimeInterval = 0.26

    public enum Output: Equatable, Sendable {
        case primary, armed, secondary
        case pan(CGPoint)
        case drag(CGPoint) // total translation since touch-down
    }

    private enum Phase { case waiting, touching, armed, dragging, panning, finished }
    private var phase = Phase.waiting
    private var origin = CGPoint.zero
    private var previous = CGPoint.zero
    private var began = 0.0
    private var latest = 0.0
    public init() {}

    public static func isDouble(from origin: CGPoint, to next: CGPoint, interval: Double) -> Bool {
        interval >= 0 && interval <= doubleInterval && hypot(origin.x - next.x, origin.y - next.y) <= 28
    }

    public mutating func begin(_ point: CGPoint, at time: TimeInterval) {
        guard phase == .waiting, point.x.isFinite, point.y.isFinite, time.isFinite else { return cancel() }
        phase = .touching
        origin = point
        previous = point
        began = time
        latest = time
    }

    public mutating func cancel() { phase = .finished }

    public mutating func hold(at time: TimeInterval) -> Output? {
        guard phase == .touching, time.isFinite, time >= latest,
              time - began >= Self.holdTime else { return nil }
        phase = .armed
        return .armed
    }

    public mutating func move(_ point: CGPoint, at time: TimeInterval) -> Output? {
        guard point.x.isFinite, point.y.isFinite, time.isFinite, time >= latest else {
            cancel()
            return nil
        }
        let delta = CGPoint(x: point.x - previous.x, y: point.y - previous.y)
        previous = point
        latest = time
        switch phase {
        case .touching, .armed:
            let x = point.x - origin.x, y = point.y - origin.y
            let distance = hypot(x,y)
            if distance <= Self.tolerance { return hold(at: time) }
            if phase == .armed || time-began >= Self.holdTime {
                phase = .dragging
                return .drag(CGPoint(x:x,y:y))
            }
            phase = .panning
            let gain = 1 - Self.tolerance / distance
            return .pan(CGPoint(x:x*gain, y:y*gain))
        case .dragging:
            return delta == .zero ? nil : .drag(CGPoint(x:point.x-origin.x,y:point.y-origin.y))
        case .panning:
            return delta == .zero ? nil : .pan(delta)
        case .waiting, .finished: return nil
        }
    }

    public mutating func end(_ point: CGPoint, at time: TimeInterval) -> Output? {
        let final = move(point, at:time)
        defer { cancel() }
        if phase == .armed { return .secondary }
        return phase == .touching ? .primary : final
    }
}
