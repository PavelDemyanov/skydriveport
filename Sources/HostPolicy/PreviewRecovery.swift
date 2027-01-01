import CallCore

/// One bounded attempt per interruption of an already confirmed preview.
/// A new, empty DisplayLease is installed at the barrier. Acks for any
/// older picture can no longer reach input, even on a delayed ordered pipe.
public struct PreviewRecovery: Sendable {
    public private(set) var metered: Bool?
    public private(set) var boundary: UInt64 = 0
    private var began: Double?
    public init() {}

    public var recovering: Bool { began != nil }

    public mutating func negotiate(metered: Bool) {
        guard self.metered == nil else { return }
        self.metered = metered
    }

    public mutating func begin(after sequence: UInt64, at now: Double,
                               lease: inout DisplayLease) -> Bool {
        guard metered != nil, !recovering, sequence > boundary,
              lease.hasConfirmedFrame else { return false }
        began = now
        boundary = sequence
        lease = DisplayLease(now:now)
        return true
    }

    public func expired(at now: Double) -> Bool {
        guard let began else { return false }
        return now < began || now-began >= 5
    }

    /// Called only following DisplayLease.confirm on the new lease.
    public mutating func finish(_ frame: UInt64, at now: Double) -> Int? {
        guard let began, !expired(at:now), frame > boundary else { return nil }
        self.began = nil
        return Int((now-began)*1000)
    }
}
