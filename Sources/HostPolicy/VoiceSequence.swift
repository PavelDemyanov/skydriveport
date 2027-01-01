import Foundation
import CallCore

/// A single short-lived control in the signed owner's UI. Construct and consume
/// it on the same worker. Never cache AX objects in a session or on the phone.
public struct VoiceSurface {
    public let reading: VoiceReading
    public let invoke: ((() -> Bool) -> Bool)?
    public init(_ reading: VoiceReading, invoke: ((() -> Bool) -> Bool)? = nil) {
        self.reading = reading
        self.invoke = invoke
    }
}

public struct VoiceOutcome: Equatable {
    public let observed: VoiceReading?
    public let issue: VoiceIssue?
    public init(_ observed: VoiceReading?, _ issue: VoiceIssue? = nil) {
        self.observed = observed
        self.issue = issue
    }
}

/// Runs only for an explicit gesture. A Continue action and a Start Voice
/// action are separate, targeted controls. No blind keyboard toggle, retries,
/// network queue sleeps, or implicit approval of a second limit.
public enum VoiceSequence {
    public static func run(
        clock: () -> Double,
        inspect: () -> VoiceSurface?,
        authorize: (VoiceReading?) -> Bool,
        supervised: () -> Bool,
        wait: () -> Void
    ) -> VoiceOutcome {
        let begin = clock()
        guard supervised() else { return VoiceOutcome(nil, .expired) }
        let first = inspect()
        guard clock() - begin < 1.0, supervised() else { return VoiceOutcome(nil, .expired) }
        guard authorize(first?.reading), let first else {
            return VoiceOutcome(first?.reading, first == nil ? .unavailable : .changed)
        }
        guard let press = first.invoke else { return VoiceOutcome(first.reading, .unavailable) }
        guard supervised() else { return VoiceOutcome(nil, .expired) }
        let wanted: VoiceReading = first.reading == .mode(.voice) ? .mode(.typing) : .mode(.voice)
        let paused: Bool
        if case .paused = first.reading { paused = true } else { paused = false }
        // An AX timeout is ambiguous, so inspect the result instead of pressing again.
        var delivered = press(supervised)
        var sentStart = false
        var dismissed = false
        var textSince: Double?
        var last: VoiceReading? = first.reading
        let deadline = begin + 3.4
        for _ in 0..<32 {
            guard clock() < deadline, supervised() else { break }
            wait()
            guard clock() < deadline, supervised() else { break }
            guard let current = inspect() else { textSince = nil; continue }
            let now = clock()
            last = current.reading
            guard supervised() else { return VoiceOutcome(last, .expired) }
            if current.reading == wanted { return VoiceOutcome(current.reading) }
            switch current.reading {
            case .paused:
                // A changed percentage or period, or a pause after disappearance,
                // requires new consent. Do not press it from this request.
                if dismissed || current.reading != first.reading { return VoiceOutcome(last, .changed) }
            case .mode(.typing):
                guard paused else { continue }
                dismissed = true
                guard !sentStart else { continue }
                // Allow the composer to enter voice on its own. The next action
                // must be Start Voice in verified text mode, never another Continue.
                guard let since = textSince else { textSince = now; continue }
                guard now-since >= 0.35, now < deadline-0.5 else { continue }
                guard let start = current.invoke else { continue }
                guard supervised() else { return VoiceOutcome(last, .expired) }
                sentStart = true
                delivered = start(supervised)
            case .mode(.voice):
                break
            }
        }
        if !supervised() { return VoiceOutcome(last, .expired) }
        if case .paused = last { return VoiceOutcome(last, delivered ? .stillPaused : .unavailable) }
        if last == .mode(.typing), wanted == .mode(.voice) { return VoiceOutcome(last, .stillText) }
        return VoiceOutcome(last, delivered ? .unchanged : .unavailable)
    }
}
