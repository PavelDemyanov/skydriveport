import Foundation

/// A capability exchange confined to authenticated Internet desktop preview.
/// No payload here grants input, renews a lease, or starts speech. The host
/// still accepts only .viewed for a genuinely presented, recent frame.
public struct PreviewSignal: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case regular, metered     // phone opts in on the selected display
        case refresh              // phone requests an independent picture
        case reset                // host discards references through 'frame'
        case restored             // host accepted presentation of 'frame'
    }

    public let kind: Kind
    public let display: UInt32
    public let frame: UInt64
    public let focusFrame: Bool?

    public init(_ kind: Kind, display: UInt32, frame: UInt64 = 0, focusFrame: Bool? = nil) {
        self.kind = kind
        self.display = display
        self.frame = frame
        self.focusFrame = focusFrame
    }

    public init?(packet: Frame, display: UInt32) {
        guard packet.kind == .previewSignal, packet.payload.count <= 160,
              let value = try? packet.read(Self.self), value.display == display else { return nil }
        switch value.kind {
        case .regular, .metered: guard value.frame == 0 else { return nil }
        case .refresh, .reset, .restored: guard value.frame > 0 else { return nil }
        }
        self = value
    }

    public var packet: Frame? { try? Frame(.previewSignal, self) }
}

/// Do not lift the input shield on a burst of old frames following a stall.
/// The same connection and zoom survive, but the Mac must accept a new
/// post-barrier receipt before any of the controls become available again.
public struct PreviewGate: Sendable {
    private var start: Double?
    private var barrier: UInt64?
    private var acknowledged = Set<UInt64>()
    private var restored: UInt64?
    public init() {}

    public var waiting: Bool { start != nil }
    public func expired(at now: Double) -> Bool {
        guard let start else { return false }
        return now < start || now - start >= 7
    }
    public mutating func suspend(at now: Double) {
        if start == nil { start = now }
    }
    public mutating func reset(after frame: UInt64, at now: Double) {
        guard frame > 0, !expired(at:now), frame > (barrier ?? 0) else { return }
        suspend(at:now)
        barrier = frame
        acknowledged.removeAll(keepingCapacity:true)
        restored = nil
    }
    public func accepts(_ frame: UInt64) -> Bool {
        if !waiting { return true }
        guard let barrier else { return false }
        return frame > barrier
    }
    public mutating func sentReceipt(_ frame: UInt64) {
        guard waiting, accepts(frame) else { return }
        // Ten receipts per second for at most seven seconds.
        if acknowledged.count < 80 { acknowledged.insert(frame) }
    }
    public mutating func confirmed(_ frame: UInt64) {
        guard waiting, accepts(frame), acknowledged.contains(frame) else { return }
        restored = frame
    }
    public mutating func resumeIfReady(at now: Double, lastView: Double) -> Bool {
        guard waiting, !expired(at:now), restored != nil, lastView > 0,
              now >= lastView, now - lastView < 1.8 else { return false }
        self = Self()
        return true
    }
}
