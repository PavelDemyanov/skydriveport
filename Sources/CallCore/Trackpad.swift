import Foundation

/// Directions are fractions of *width* on both axes to preserve angles
/// across Retina scaling, aspect ratios and changes in encoder resolution.
public enum TrackpadAction: Equatable, Sendable {
    case move(dx: Double, dy: Double)
    case primary, secondary

    public var isMotion: Bool {
        if case .move = self { return true }
        return false
    }
    public var valid: Bool {
        if case let .move(x, y) = self {
            return x.isFinite && y.isFinite && abs(x) <= 2 && abs(y) <= 2 && (x != 0 || y != 0)
        }
        return true
    }
}

/// A click never supplies its own target. The Mac reads the current cursor and
/// verifies that it is inside the part of the selected display the phone sees.
public struct TrackpadCommand: Equatable, Sendable {
    public let number: UInt64
    public let display: UInt32
    public let frame: UInt64
    public let live: Bool
    public let action: TrackpadAction
    public let viewport: CGRect
    public let afterMotion: UInt64
    public static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    public init(number: UInt64, display: UInt32, frame: UInt64, live: Bool, action: TrackpadAction,
                viewport: CGRect = Self.unit, afterMotion: UInt64 = 0) {
        self.number = number
        self.display = display
        self.frame = frame
        self.live = live
        self.action = action
        self.viewport = viewport
        self.afterMotion = afterMotion
    }
    public var valid: Bool {
        number > 0 && frame > 0 && action.valid && afterMotion < number &&
        viewport.size.width > 0 && viewport.size.height > 0 && Self.unit.contains(viewport)
    }

    /// Movement runs at up to 30 Hz. A fixed-size packet leaves room for
    /// voice, video and the independent frame receipts on slow relay links.
    public var packet: Frame {
        var b = Data()
        b.appendUInt64BE(number)
        b.appendUInt32BE(display)
        b.appendUInt64BE(frame)
        b.append(live ? 1 : 0)
        switch action {
        case let .move(x, y):
            b.append(0)
            b.appendUInt32BE(Float(x).bitPattern)
            b.appendUInt32BE(Float(y).bitPattern)
        case .primary, .secondary:
            b.append(action == .primary ? 1 : 2)
            b.appendUInt64BE(afterMotion)
            for v in [viewport.minX, viewport.minY, viewport.maxX, viewport.maxY] {
                b.appendUInt32BE(Float(v).bitPattern)
            }
        }
        return Frame(kind: .trackpad, payload: b)
    }

    public init?(packet: Frame) {
        let b = packet.payload, i = b.startIndex
        guard packet.kind == .trackpad, b.count == 30 || b.count == 46, b[i+20] <= 1 else { return nil }
        func value(_ offset: Int) -> Double { Double(Float(bitPattern: b.readUInt32BE(at: i+offset))) }
        let action: TrackpadAction
        let box: CGRect
        let after: UInt64
        switch (b[i+21], b.count) {
        case (0, 30):
            action = .move(dx: value(22), dy: value(26))
            box = Self.unit
            after = 0
        case (1, 46), (2, 46):
            action = b[i+21] == 1 ? .primary : .secondary
            after = b.readUInt64BE(at: i+22)
            box = CGRect(x: value(30), y: value(34), width: value(38)-value(30), height: value(42)-value(34))
        default: return nil
        }
        self.init(number: b.readUInt64BE(at: i), display: b.readUInt32BE(at: i+8), frame: b.readUInt64BE(at: i+12),
                  live: b[i+20] == 1, action: action, viewport: box, afterMotion: after)
        guard valid else { return nil }
    }
}

/// The marker follows only acknowledged Mac coordinates, never the finger.
public struct CursorReply: Equatable, Sendable {
    public enum Status: UInt8, Sendable { case sent = 0, unavailable, busy, stale, outside }
    public let number: UInt64
    public let status: Status
    public let point: ScreenPoint?
    public init(_ number: UInt64, _ status: Status, _ point: ScreenPoint? = nil) {
        self.number = number
        self.status = status
        self.point = point
    }
    public var packet: Frame {
        var b = Data()
        b.appendUInt64BE(number)
        b.append(status.rawValue)
        if let point {
            b.appendUInt32BE(Float(point.x).bitPattern)
            b.appendUInt32BE(Float(point.y).bitPattern)
        }
        return Frame(kind: .cursor, payload: b)
    }
    public init?(packet: Frame) {
        let b = packet.payload, i = b.startIndex
        guard packet.kind == .cursor, b.count == 9 || b.count == 17,
              let status = Status(rawValue: b[i+8]) else { return nil }
        let number = b.readUInt64BE(at: i)
        guard number > 0 else { return nil }
        if status == .sent {
            guard b.count == 17, let point = ScreenPoint(location: CGPoint(
                x: Double(Float(bitPattern: b.readUInt32BE(at: i+9))),
                y: Double(Float(bitPattern: b.readUInt32BE(at: i+13)))), in: TrackpadCommand.unit) else { return nil }
            self.init(number, status, point)
        } else {
            guard b.count == 9 else { return nil }
            self.init(number, status)
        }
    }
}
