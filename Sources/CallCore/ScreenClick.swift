import Foundation

/// UIKit's canvas and Quartz's global desktop both have a top-left origin.
/// A fractional position is independent of the encoder size and Retina scale.
public struct ScreenPoint: Equatable, Codable, Sendable {
    public let x: Double
    public let y: Double
    public var isValid: Bool { x.isFinite && y.isFinite && x >= 0 && y >= 0 && x < 1 && y < 1 }

    public init?(location: CGPoint, in bounds: CGRect) {
        guard bounds.width > 0, bounds.height > 0, !bounds.isInfinite else { return nil }
        x = (location.x - bounds.minX) / bounds.width
        y = (location.y - bounds.minY) / bounds.height
        guard isValid else { return nil }
    }
    public func location(in display: CGRect) -> CGPoint? {
        guard isValid, !display.isInfinite, display.width >= 1, display.height >= 1,
              display.minX.isFinite, display.minY.isFinite else { return nil }
        // Keep the last pixel inside the selected display, even for adjacent displays.
        return CGPoint(x: display.minX + floor(x * display.width),
                       y: display.minY + floor(y * display.height))
    }
}

/// A position for local layout only. It cannot authorize or target a click.
public struct CursorObservation: Equatable, Codable, Sendable {
    public let display: UInt32
    public let frame: UInt64
    public let point: ScreenPoint
    public init(display: UInt32, frame: UInt64, point: ScreenPoint) {
        self.display = display
        self.frame = frame
        self.point = point
    }
    public func matches(display: UInt32, lastViewed: UInt64) -> Bool {
        self.display == display && point.isValid && frame > 0 && frame <= lastViewed
    }
}

public enum DirectButton: Sendable {
    case primary, secondary

    public func message(for desktop: Desktop) -> MessageKind? {
        guard desktop.tapToClick == true else { return nil }
        switch self {
        case .primary: return .screenClick
        case .secondary: return desktop.directActions == true ? .screenRightClick : nil
        }
    }
}

public struct ScreenClick: Equatable, Codable, Sendable {
    public let number: UInt64
    public let display: UInt32
    public let frame: UInt64
    public let live: Bool
    public let point: ScreenPoint
    public init(number: UInt64, display: UInt32, frame: UInt64, live: Bool, point: ScreenPoint) {
        self.number = number
        self.display = display
        self.frame = frame
        self.live = live
        self.point = point
    }
}
public struct ClickResult: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case sent, stale, unavailable, busy }
    public let number: UInt64
    public let status: Status
    public init(_ number: UInt64, _ status: Status) { self.number = number; self.status = status }
}
