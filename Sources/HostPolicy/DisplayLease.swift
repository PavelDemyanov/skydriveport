import Foundation
import CallCore

/// Only a newer frame acknowledged within its original deadline may renew a session.
/// TCP keepalives, audio, buffered data and stale picture acknowledgements have no effect.
public struct DisplayLease {
    private var sent = [UInt64: Double]()
    private var newest: UInt64 = 0
    private var clickFrames = [UInt64:Double]()
    private var lastInput: UInt64 = 0
    private var motionBudget = 10.0
    private var motionTime: Double?
    private var focusTime: Double?
    private var inputBudget = 18.0
    private var textBudget = 480.0
    private var inputTime: Double?
    private var clickTime: Double?
    private var previousButton: Double?
    private var confirmed: Double?
    private var initial: Double
    public init(now: Double) { initial = now }
    public mutating func record(_ id: UInt64, at now: Double) {
        // Keep a bounded history even after newer acknowledgements. A single
        // tap can become a double-tap zoom or a single long press.
        if clickFrames.count >= 128 { clickFrames = clickFrames.filter { now - $0.value < 2.0 } }
        if clickFrames.count < 160 { clickFrames[id] = now }
        if sent.count > 120 { sent = sent.filter { now - $0.value < SkyPort.pictureTimeout } }
        if sent.count < 180 { sent[id] = now }
    }
    public mutating func confirm(_ id: UInt64, at now: Double) -> Bool {
        guard id > newest, let time = sent[id], now >= time, now - time < SkyPort.pictureTimeout,
              !expired(now) else { return false }
        confirmed = time; newest = id
        sent = sent.filter { $0.key > id }
        return true
    }
    public var hasConfirmedFrame: Bool { confirmed != nil }
    public func fresh(_ now: Double) -> Bool {
        guard let confirmed else { return false }
        return now >= confirmed && now - confirmed < SkyPort.pictureTimeout
    }
    /// Input never extends a viewing lease. Commands do not survive display
    /// changes, ownership changes, stale video or duplicate deliveries.
    public mutating func acceptClick(_ tap: ScreenClick, display: UInt32, live: Bool, at now: Double) -> Bool {
        guard tap.display == display, tap.live == live, tap.point.isValid else { return false }
        return acceptInput(tap.number, frame: tap.frame, at: now, motion: false)
    }

    public mutating func acceptTrackpad(_ command: TrackpadCommand, display: UInt32, live: Bool, at now: Double) -> Bool {
        guard command.valid, command.display == display, command.live == live else { return false }
        return acceptInput(command.number, frame: command.frame, at: now, motion: command.action.isMotion,
                           allowDouble: command.action == .primary)
    }

    /// Drag renewals are input, never display receipts. Use only frames
    /// already confirmed by actual presentation, including when ending.
    public mutating func acceptDrag(_ d: MouseDrag, display: UInt32, live: Bool, at now: Double) -> Bool {
        guard d.valid, d.display == display, d.live == live, d.frame <= newest,
              d.phase != .cancel else { return false }
        return acceptInput(d.number, frame:d.frame, at:now, motion:d.phase != .begin)
    }

    /// A read-only focus probe does not consume any click numbers, renew
    /// viewing or alter the key budget. Limit even a paired client.
    public mutating func acceptFocus(_ query: KeyboardQuery, display: UInt32, live: Bool, at now: Double) -> Bool {
        guard query.display == display, query.live == live,
              fresh(now), query.frame > 0, query.frame <= newest,
              let stamp = clickFrames[query.frame], now >= stamp, now - stamp < 2,
              focusTime.map({ now - $0 >= 0.10 }) ?? true else { return false }
        focusTime = now
        return true
    }

    /// One sequence shared with the pointer. The device cites the most recent
    /// viewed receipt, not any frame that was merely sent down the link.
    public mutating func acceptDesktop(_ command: DesktopInput, display: UInt32, live: Bool, at now: Double) -> Bool {
        guard command.valid, command.number > lastInput,
              command.display == display, command.live == live,
              fresh(now), command.frame <= newest,
              let stamp = clickFrames[command.frame], now >= stamp, now - stamp < 2 else { return false }
        lastInput = command.number
        let elapsed = max(0, now - (inputTime ?? now))
        inputTime = now
        inputBudget = min(18, inputBudget + elapsed * 50)
        textBudget = min(480, textBudget + elapsed * 120)
        var units = 0.0
        if case .text(let str) = command.action { units = Double(str.utf16.count) }
        if case .manual(_, .character(let str)) = command.action { units = Double(str.utf16.count) }
        guard inputBudget >= 1 && textBudget >= units else { return false }
        inputBudget -= 1
        textBudget -= units
        return true
    }

    private mutating func acceptInput(_ number: UInt64, frame: UInt64, at now: Double, motion: Bool, allowDouble: Bool = false) -> Bool {
        guard number > lastInput, fresh(now),
              let stamp = clickFrames[frame], now >= stamp, now - stamp < 2.0 else { return false }
        lastInput = number
        if motion {
            // Absorb a small burst after network jitter. Never use up the
            // separate button budget, especially on the last stroke before a tap.
            if let motionTime { motionBudget = min(10, motionBudget + max(0, now-motionTime)*45) }
            motionTime = now
            guard motionBudget >= 1 else { return false }
            motionBudget -= 1
        } else {
            // Two sequential primary taps can arrive in one TCP batch. The
            // sequence counter still excludes duplicates, and a third is gated.
            if let clickTime, now - clickTime < 0.12 {
                guard allowDouble, let previousButton, now-previousButton >= 0.12 else { return false }
            }
            previousButton = allowDouble ? (clickTime ?? -Double.infinity) : nil
            clickTime = now
        }
        return true
    }

    public func expired(_ now: Double) -> Bool {
        if let confirmed { return now - confirmed >= SkyPort.pictureTimeout }
        return now - initial >= 8
    }
}
