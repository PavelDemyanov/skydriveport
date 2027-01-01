import CallCore
import Foundation

public enum VoiceReading: Sendable, Equatable {
    case mode(VoiceMode)
    case paused(UsageLimit)
}

public extension VoiceDiagnostics {
    static func usageLabel(_ label: String) -> Bool {
        ["usage", "использование", "использование лимита", "расход лимита"].contains(normalize(label))
    }
    static func continueButton(_ label: String) -> Bool {
        ["continue", "продолжить", "возобновить"].contains(normalize(label))
    }

    /// Called only for the Usage static label beside Continue in one AX group.
    /// Dismissible usage notices and ordinary Continue buttons are not pauses.
    static func usagePause(label: String, value: String, button: String) -> UsageLimit? {
        guard usageLabel(label), continueButton(button), value.count <= 160 else { return nil }
        let text = normalize(value)
        guard ["paused", "приостановлено", "приостановлен", "пауза", "на паузе"].contains(where: {
            text == $0 || text.hasPrefix($0 + " ") || text.hasPrefix($0 + "·") || text.hasPrefix($0 + ",")
        }) else { return nil }
        let period: UsageLimit.Period
        if text.contains("weekly") || text.contains("недель") { period = .weekly }
        else if ["5-hour","5 hour","5‑hour","5–hour","5-час","5 час","пятичас"].contains(where: text.contains) {
            period = .fiveHours
        } else { period = .unspecified }

        // Only show a percentage explicitly described as remaining. Never
        // turn a "used" percentage into an estimate of the remaining budget.
        var remaining: Int?
        if text.contains("left") || text.contains("remaining") || text.contains("остал") || text.contains("остаток") {
            let parts = text.split(separator: "%", omittingEmptySubsequences: false)
            if parts.count == 2 {
                let prefix = parts[0].trimmingCharacters(in: .whitespaces)
                let digits = prefix.reversed().prefix(while: { $0.isNumber })
                if (1...3).contains(digits.count),
                   prefix.dropLast(digits.count).last.map({ $0.isWhitespace || $0 == "·" }) ?? true {
                    remaining = Int(String(digits.reversed()))
                }
            }
        }
        return UsageLimit(period, percentLeft: remaining)
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// Per-call state. Starting, polling and unmuting can never trigger a shortcut.
/// Only a manual request, checked against a fresh reading, can authorize one.
public struct VoiceControl {
    public enum Request: Equatable, Sendable { case toggle, resume(UUID) }
    public private(set) var prompt: UsagePrompt?
    public private(set) var mode: VoiceMode?
    private var changingUntil: Double?
    private var observedAt: Double?
    public init() {}

    public private(set) var issue: VoiceIssue?
    public var changing: Bool { changingUntil != nil }
    public var blocksMic: Bool { changing || prompt != nil || mode != .voice }

    public mutating func observe(_ reading: VoiceReading?, at now: Double) {
        if let until = changingUntil, now >= until { changingUntil = nil }
        guard let reading else {
            // Never interpret a slow/inaccessible AX window as consent.
            if let observedAt, now - observedAt >= 2.5 { mode = nil }
            return
        }
        observedAt = now
        let oldID = prompt?.id
        let oldMode = mode
        defer { if oldID != prompt?.id || oldMode != mode { issue = nil } }
        switch reading {
        case .paused(let limit):
            if prompt?.limit != limit { prompt = UsagePrompt(limit); changingUntil = nil }
            mode = nil
        case .mode(let newMode):
            if newMode != mode || prompt != nil { changingUntil = nil }
            mode = newMode
            prompt = nil
        }
    }

    public func matches(_ request: Request) -> Bool {
        guard !changing else { return false }
        switch request {
        case .toggle: return prompt == nil && mode != nil
        case .resume(let id): return prompt?.id == id
        }
    }

    /// If the limit changed, the user continued on the Mac, or the current
    /// state could not be verified, refresh the UI without pressing a key.
    public mutating func authorize(_ request: Request, refreshed: VoiceReading?, at now: Double) -> Bool {
        let priorMode = mode
        let allowed = matches(request)
        observe(refreshed, at: now)
        guard allowed, refreshed != nil, matches(request), mode == priorMode else { return false }
        if let prompt { self.prompt = UsagePrompt(prompt.limit) } // consume the previous ticket
        issue = nil
        changingUntil = now + 4
        return true
    }

    public mutating func completed(_ outcome: VoiceOutcome, at now: Double) {
        changingUntil = nil
        observe(outcome.observed, at: now)
        // Revoke the consumed ticket even if the exact same notice reappears.
        if let prompt { self.prompt = UsagePrompt(prompt.limit) }
        issue = outcome.issue
    }

    public mutating func expire(at now: Double) { observe(nil, at: now) }
}
