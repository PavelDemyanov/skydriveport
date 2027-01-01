import Foundation

/// A drag starts with actual movement. A stationary long press never sends
/// button-down. Later packets carry total travel, so coalescing loses no motion.
public struct MouseDrag: Equatable, Sendable {
    public enum Phase: UInt8, Sendable { case begin, update, finish, cancel }
    public static let silence: TimeInterval = 1.15
    public static let renewal: TimeInterval = 0.22
    public let number: UInt64
    public let gesture: UInt64
    public let display: UInt32
    public let frame: UInt64
    public let live: Bool
    public let phase: Phase
    /// Both axes are fractions of display width, in the remote coordinate system.
    public let travel: CGPoint
    /// Only the first packet may choose a starting point (nil means Mac cursor).
    public let origin: ScreenPoint?
    public let viewport: CGRect
    public let afterMotion: UInt64

    public init(number: UInt64, gesture: UInt64, display: UInt32, frame: UInt64,
                live: Bool, phase: Phase, travel: CGPoint, origin: ScreenPoint? = nil,
                viewport: CGRect = TrackpadCommand.unit, afterMotion: UInt64 = 0) {
        self.number = number
        self.gesture = gesture
        self.display = display
        self.frame = frame
        self.live = live
        self.phase = phase
        self.travel = travel
        self.origin = origin
        self.viewport = viewport
        self.afterMotion = afterMotion
    }

    public var valid: Bool {
        guard gesture > 0, frame > 0, abs(travel.x) <= 16, abs(travel.y) <= 16,
              travel.x.isFinite, travel.y.isFinite else { return false }
        if phase != .begin {
            return gesture < number && origin == nil && afterMotion == 0 &&
                viewport == TrackpadCommand.unit && (phase != .cancel || travel == .zero)
        }
        guard number == gesture, afterMotion < number, travel != .zero,
              viewport.size.width > 0, viewport.size.height > 0,
              TrackpadCommand.unit.contains(viewport) else { return false }
        if let origin {
            return afterMotion == 0 && origin.isValid && viewport.contains(CGPoint(x:origin.x,y:origin.y))
        }
        return true
    }

    public var packet: Frame {
        guard valid else { return Frame(kind:.mouseDrag) }
        var b = Data()
        b.appendUInt64BE(number)
        b.appendUInt64BE(gesture)
        b.appendUInt32BE(display)
        b.appendUInt64BE(frame)
        b.append((live ? 1 : 0) | (origin == nil ? 0 : 2))
        b.append(phase.rawValue)
        func scalar(_ v: CGFloat) { b.appendUInt32BE(Float(v).bitPattern) }
        scalar(travel.x)
        scalar(travel.y)
        if phase == .begin {
            b.appendUInt64BE(afterMotion)
            for v in [viewport.minX, viewport.minY, viewport.maxX, viewport.maxY] { scalar(v) }
            if let origin { scalar(origin.x); scalar(origin.y) }
        }
        return Frame(kind: .mouseDrag, payload: b)
    }

    public init?(packet: Frame) {
        let b = packet.payload, i = b.startIndex
        guard packet.kind == .mouseDrag, b.count >= 38, b[i+28] <= 3,
              let phase = Phase(rawValue:b[i+29]),
              phase == .begin ? b.count == (b[i+28] & 2 == 0 ? 62 : 70) : (b.count == 38 && b[i+28] <= 1) else { return nil }
        func value(_ p: Int) -> CGFloat { CGFloat(Float(bitPattern:b.readUInt32BE(at:i+p))) }
        var box = TrackpadCommand.unit
        var start: ScreenPoint?
        var last: UInt64 = 0
        if phase == .begin {
            last = b.readUInt64BE(at:i+38)
            box = CGRect(x:value(46), y:value(50), width:value(54)-value(46), height:value(58)-value(50))
            if b.count == 70 {
                guard let point = ScreenPoint(location:CGPoint(x:value(62), y:value(66)), in:TrackpadCommand.unit)
                else { return nil }
                start = point
            }
        }
        self.init(number:b.readUInt64BE(at:i), gesture:b.readUInt64BE(at:i+8), display:b.readUInt32BE(at:i+16),
                  frame:b.readUInt64BE(at:i+20), live:b[i+28] & 1 == 1, phase:phase,
                  travel:CGPoint(x:value(30), y:value(34)), origin:start, viewport:box, afterMotion:last)
        guard valid else { return nil }
    }
}

/// Extend a held drag beyond the visible portion of a zoomed desktop.
/// Measure the finger in the stationary window, never in the moving canvas.
public struct DragEdge: Sendable {
    private struct Axis: Sendable {
        var strength: CGFloat = 0
        var since: TimeInterval = 0
        var used: CGFloat = 0

        mutating func update(_ location: CGFloat, from start: CGFloat, span: CGFloat, at time: TimeInterval) {
            let band = min(30, span*0.095)
            let travel = location-start
            let next: CGFloat
            if travel >= 12 && location > span-band {
                next = min(1,1-(span-location)/band)
            } else if travel <= -12 && location < band {
                next = -min(1,1-location/band)
            } else { next = 0 }
            if next*strength <= 0 || time < since {
                since = time
                used = 0
            }
            strength = next
        }

        mutating func step(at time: TimeInterval, elapsed: TimeInterval,
                           visible: CGFloat, extent: CGFloat) -> CGFloat {
            guard strength != 0, visible > 0, extent > used else { return 0 }
            let ramp = min(1, max(0,(time-since-0.25)/0.35))
            let distance = min(extent-used, visible*0.76*abs(strength)*ramp*elapsed)
            // Bound even an indefinitely parked finger to one display of travel.
            used += distance
            return strength > 0 ? distance : -distance
        }
    }

    private var x = Axis(), y = Axis()
    private var last: TimeInterval?
    public init() {}

    @discardableResult
    public mutating func update(from start: CGPoint, to point: CGPoint, in pad: CGSize, at time: TimeInterval) -> Bool {
        guard time.isFinite, pad.width > 0, pad.height > 0, start.x.isFinite, start.y.isFinite,
              (-4...pad.width+4).contains(point.x), (-4...pad.height+4).contains(point.y) else {
            self = DragEdge()
            return false
        }
        x.update(point.x, from:start.x, span:pad.width, at:time)
        y.update(point.y, from:start.y, span:pad.height, at:time)
        let active = x.strength != 0 || y.strength != 0
        if !active || last == nil { last = time }
        return active
    }

    public mutating func step(at time: TimeInterval, viewport: CGSize, canvas: CGSize) -> CGPoint {
        guard time.isFinite, let previous = last, time >= previous else { return .zero }
        last = time
        let elapsed = min(1.0/24,time-previous)
        return CGPoint(x:x.step(at:time,elapsed:elapsed,visible:viewport.width,extent:canvas.width),
                       y:y.step(at:time,elapsed:elapsed,visible:viewport.height,extent:canvas.height))
    }
}
