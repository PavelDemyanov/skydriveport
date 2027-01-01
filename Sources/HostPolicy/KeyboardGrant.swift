import Foundation
import CallCore

/// Only an opaque random handle leaves the host. A handle can never move
/// between responders, desktop views or phases. Keystrokes cannot extend it.
public struct KeyboardGrant<Field: Equatable> {
    private struct Binding {
        let field: Field
        let deck: UUID
        let live: Bool
        let token: UUID
        var checked: Double
    }
    private var bound: Binding?
    public init() {}

    public mutating func expire(at now: Double) {
        if let value = bound, !(0..<3.0).contains(now - value.checked) { bound = nil }
    }

    public mutating func inspect(_ query: KeyboardQuery, secure: Bool, field: Field?, at now: Double) -> KeyboardFocus {
        expire(at: now)
        guard secure else { bound = nil; return .ordinary }
        guard let field else { bound = nil; return .onMac }
        if var value = bound, value.field == field, value.deck == query.deck, value.live == query.live {
            value.checked = now
            bound = value
            return .manual(value.token)
        }
        let token = UUID()
        bound = Binding(field: field, deck: query.deck, live: query.live, token: token, checked: now)
        return .manual(token)
    }

    public mutating func accepts(_ token: UUID, live: Bool, secure: Bool, field: Field?, at now: Double) -> Bool {
        expire(at: now)
        guard let value = bound, value.token == token else { return false }
        guard secure, value.live == live, value.field == field else {
            bound = nil
            return false
        }
        return true
    }
}
