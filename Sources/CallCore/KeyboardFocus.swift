import Foundation

/// Only a single, deliberate character or a deletion. No clipboard,
/// completion, control sequences, navigation, or implicit submission.
public enum ManualKey: Codable, Equatable, Sendable {
    case character(String)
    case backspace

    public var action: DesktopAction? {
        switch self {
        case .backspace: return .key(.backspace, [])
        case .character(let value):
            guard DesktopAction.acceptsText(value), value.count == 1 else { return nil }
            return .text(value)
        }
    }
}

/// Scoped to the current presentation, monitor, phase and acknowledged frame.
public struct KeyboardQuery: Codable, Sendable {
    public let id: UUID
    public let deck: UUID
    public let display: UInt32
    public let frame: UInt64
    public let live: Bool
    public init(deck: UUID, display: UInt32, frame: UInt64, live: Bool) {
        id = UUID()
        self.deck = deck
        self.display = display
        self.frame = frame
        self.live = live
    }
}

public enum KeyboardFocus: Codable, Equatable, Sendable {
    case ordinary
    case manual(UUID)
    case onMac
    case retry
}

public struct KeyboardAnswer: Codable, Equatable, Sendable {
    public let id: UUID
    public let focus: KeyboardFocus
    public init(_ id: UUID, _ focus: KeyboardFocus) { self.id = id; self.focus = focus }
}

/// Do not silently resume ordinary input when a protected prompt disappears,
/// or move the remaining characters to another field. The user can refocus.
public enum KeyboardEntry: Equatable, Sendable {
    case checking, ordinary, manual(UUID), onMac, changed

    public func updating(_ focus: KeyboardFocus) -> Self {
        switch (self, focus) {
        case (_, .retry): return self
        case (.changed, _): return .changed
        case (.manual(let before), .manual(let after)) where before == after: return self
        case (.manual, _): return .changed
        case (.onMac, .ordinary): return .changed
        case (_, .ordinary): return .ordinary
        case (_, .onMac): return .onMac
        case (_, .manual(let id)): return .manual(id)
        }
    }

    public func allows(_ action: DesktopAction) -> Bool {
        guard action.valid else { return false }
        switch (self, action) {
        case (_, .renewPreview), (.ordinary, .manual): return false
        case (.ordinary, _): return true
        case (.manual(let expected), .manual(let token, _)): return expected == token
        default: return false
        }
    }
}
