import Foundation

/// A chord is one atomic action. No packet can put the Mac into a held-key state.
public struct KeyMask: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let shift = KeyMask(rawValue: 1)
    public static let control = KeyMask(rawValue: 2)
    public static let option = KeyMask(rawValue: 4)
    public static let command = KeyMask(rawValue: 8)
    public static let all: KeyMask = [.shift, .control, .option, .command]
    public var valid: Bool { isSubset(of: .all) }
}

/// Logical keys only. No raw event flags, event types or system key codes on the wire.
public enum DesktopKey: String, Codable, CaseIterable, Sendable {
    case escape, tab, space, enter, backspace, forwardDelete
    case left, right, up, down, home, end, pageUp, pageDown
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
}

public enum DesktopAction: Equatable, Codable, Sendable {
    case text(String)
    // A distinct case fails closed on legacy peers. Never downgrade to plain text.
    case manual(UUID, ManualKey)
    case key(DesktopKey, KeyMask)
    case chord(String, KeyMask)
    case scroll(Int, Int)
    case renewPreview

    public static let maxUnits = 240
    /// Pasting mobile text must never trigger an implicit Enter, Tab or Escape.
    /// Text is UTF-8 on the wire, and converted to UTF-16 only at the Quartz boundary.
    public static func acceptsText(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= maxUnits * 3, text.utf16.count <= maxUnits else { return false }
        return text.unicodeScalars.allSatisfy {
            let code = $0.value
            return code >= 32 && !(127...159).contains(code) && code != 0x2028 && code != 0x2029 &&
                !(0xF700...0xF8FF).contains(code)
        } && text.allSatisfy { $0.utf16.count <= 20 }
    }

    /// The physical letter under the Russian key is used only for shortcuts.
    /// Unmodified text never depends on which keyboard layout the Mac is using.
    private static let rows = [
        ("йцукенгшщзхъ", "qwertyuiop[]"),
        ("фывапролджэ", "asdfghjkl;'"),
        ("ячсмитьбю", "zxcvbnm,."),
        ("ё", "\u{60}")
    ]
    public static let keyCaps = "abcdefghijklmnopqrstuvwxyz0123456789-=[]\\;',./\u{60}"
    public static func typing(_ input: String, with mask: KeyMask) -> DesktopAction? {
        guard mask.valid else { return nil }
        if input == "\n" || input == "\r" { return .key(.enter, mask) }
        if input == "\t" { return .key(.tab, mask) }
        if input == " " { return .key(.space, mask) }
        guard acceptsText(input) else { return nil }
        if mask.isEmpty { return .text(input) }
        guard input.count == 1 else { return nil }
        if mask == .shift && input.lowercased() != input.uppercased() {
            let upper = input.uppercased()
            return acceptsText(upper) ? .text(upper) : nil
        }
        let lower = input.lowercased()
        if lower.utf8.count == 1 && keyCaps.contains(lower) { return .chord(lower, mask) }
        for (ru,en) in rows {
            if let index = Array(ru).firstIndex(where: { String($0) == lower }) {
                return .chord(String(Array(en)[index]), mask)
            }
        }
        if let index = Array("!@#$%^&*()_+{}|:\"<>?~").firstIndex(where: { String($0) == input }) {
            return .chord(String(Array("1234567890-=[]\\;',./\u{60}")[index]), mask.union(.shift))
        }
        return nil
    }
    public var valid: Bool {
        switch self {
        case let .text(value): return Self.acceptsText(value)
        case let .manual(_, key): return key.action != nil
        case let .key(_, mask): return mask.valid
        case let .chord(key, mask):
            return mask.valid && !mask.isEmpty && key.utf8.count == 1 && Self.keyCaps.contains(key)
        case let .scroll(x,y):
            return (-480...480).contains(x) && (-480...480).contains(y) && (x != 0 || y != 0)
        case .renewPreview: return true
        }
    }
}

public struct DesktopInput: Codable, Equatable, Sendable {
    public let number: UInt64
    public let display: UInt32
    public let frame: UInt64
    public let live: Bool
    public let action: DesktopAction
    /// Fixed at the initial midpoint, never retargeted while coasting.
    public let scrollTarget: ScreenPoint?
    public init(number: UInt64, display: UInt32, frame: UInt64, live: Bool, action: DesktopAction,
                scrollTarget: ScreenPoint? = nil) {
        self.number = number
        self.display = display
        self.frame = frame
        self.live = live
        self.action = action
        self.scrollTarget = scrollTarget
    }
    public var valid: Bool {
        if let scrollTarget {
            guard case .scroll = action, scrollTarget.isValid else { return false }
        }
        return number > 0 && frame > 0 && action.valid && (!live || action != .renewPreview)
    }
    public var packet: Frame? {
        guard valid, let encoded = try? Frame(.desktopInput, self), encoded.payload.count <= 2048 else { return nil }
        return encoded
    }
    public static func parse(_ packet: Frame) -> DesktopInput? {
        guard packet.kind == .desktopInput, packet.payload.count <= 2048,
              let value = try? packet.read(Self.self), value.valid else { return nil }
        return value
    }
}

/// No key, text, window content or application name is reflected in the acknowledgement.
public struct InputReceipt: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case sent, unavailable, busy, stale, protected, outside }
    public let number: UInt64
    public let status: Status
    public init(_ number: UInt64, _ status: Status) { self.number = number; self.status = status }
}
