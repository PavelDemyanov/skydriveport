import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CallCore
import Foundation

/// User input only. Never read or replace either clipboard. Prepare every
/// key-up before posting any key-down, even for an entire Unicode fragment.
enum DesktopKeyboard {
    private static let physical: [String: CGKeyCode] = Dictionary(uniqueKeysWithValues:
        zip(DesktopAction.keyCaps.map(String.init), [
            0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6,
            29,18,19,20,21,23,22,26,28,25,27,24,33,30,42,41,39,43,47,44,50
        ].map { CGKeyCode($0) }))

    static func code(_ key: DesktopKey) -> CGKeyCode {
        let v: Int
        switch key {
        case .escape: v = kVK_Escape
        case .tab: v = kVK_Tab
        case .space: v = kVK_Space
        case .enter: v = kVK_Return
        case .backspace: v = kVK_Delete
        case .forwardDelete: v = kVK_ForwardDelete
        case .left: v = kVK_LeftArrow
        case .right: v = kVK_RightArrow
        case .up: v = kVK_UpArrow
        case .down: v = kVK_DownArrow
        case .home: v = kVK_Home
        case .end: v = kVK_End
        case .pageUp: v = kVK_PageUp
        case .pageDown: v = kVK_PageDown
        case .f1: v = kVK_F1
        case .f2: v = kVK_F2
        case .f3: v = kVK_F3
        case .f4: v = kVK_F4
        case .f5: v = kVK_F5
        case .f6: v = kVK_F6
        case .f7: v = kVK_F7
        case .f8: v = kVK_F8
        case .f9: v = kVK_F9
        case .f10: v = kVK_F10
        case .f11: v = kVK_F11
        case .f12: v = kVK_F12
        }
        return CGKeyCode(v)
    }

    private static func flags(_ mask: KeyMask) -> CGEventFlags {
        var result: CGEventFlags = []
        if mask.contains(.command) { result.insert(.maskCommand) }
        if mask.contains(.control) { result.insert(.maskControl) }
        if mask.contains(.option) { result.insert(.maskAlternate) }
        if mask.contains(.shift) { result.insert(.maskShift) }
        return result
    }

    // Keep the modifier release in the same prebuilt batch as the keystroke.
    // The WindowServer can otherwise keep Control set after a flagged key-up.
    private static let releases: [(KeyMask, Int)] = [
        (.shift, kVK_Shift), (.option, kVK_Option), (.control, kVK_Control), (.command, kVK_Command)
    ]

    static func events(_ action: DesktopAction, restoring state: CGEventFlags = [],
                       sourceID: CGEventSourceStateID = .privateState, wheelLocation: CGPoint? = nil) -> [CGEvent]? {
        guard action.valid, let source = CGEventSource(stateID: sourceID) else { return nil }
        source.localEventsSuppressionInterval = 0
        var result: [CGEvent] = []
        func pair(_ code: CGKeyCode, _ mask: KeyMask, _ units: [UniChar] = []) -> Bool {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return false }
            var stroke = flags(mask)
            // Mission Control matches the hardware arrow flags as well as Control.
            if mask.contains(.control) && [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(Int(code)) {
                stroke.formUnion([.maskNumericPad, .maskSecondaryFn])
            }
            for event in [down, up] {
                event.flags = stroke
                if !units.isEmpty {
                    event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                }
                result.append(event)
            }
            var held = mask
            for (modifier, key) in releases where held.contains(modifier) {
                guard let release = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: false)
                else { return false }
                held.remove(modifier)
                release.type = .flagsChanged
                release.flags = flags(held).union(state.intersection(.maskAlphaShift))
                result.append(release)
            }
            return true
        }
        switch action {
        case .key(let key, let mods):
            guard pair(code(key), mods) else { return nil }
        case .chord(let key, let mods):
            guard let code = physical[key], pair(code, mods) else { return nil }
        case .text(let value):
            // Split only at grapheme boundaries. A key event is intentionally small.
            var chunk = [UniChar]()
            for ch in value {
                let units = Array(String(ch).utf16)
                if chunk.count + units.count > 20 {
                    guard pair(0, [], chunk) else { return nil }
                    chunk.removeAll(keepingCapacity: true)
                }
                chunk += units
            }
            guard !chunk.isEmpty, pair(0, [], chunk) else { return nil }
        case .scroll(let x, let y):
            guard let wheel = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                      wheel1: Int32(y), wheel2: Int32(x), wheel3: 0) else { return nil }
            if let wheelLocation {
                guard wheelLocation.x.isFinite && wheelLocation.y.isFinite else { return nil }
                wheel.location = wheelLocation
            }
            wheel.flags = []
            result.append(wheel)
        case .renewPreview, .manual: return nil
        }
        return result
    }

    /// Avoid overriding a local chord. Never hold a modifier across callbacks.
    static func post(_ action: DesktopAction, sourceID: CGEventSourceStateID = .privateState,
                     wheelLocation: CGPoint? = nil, authorized: () -> Bool = { true }) -> InputReceipt.Status {
        let local = CGEventSource.flagsState(.combinedSessionState)
        guard local.intersection(flags(.all)).isEmpty else { return .busy }
        guard let batch = events(action, restoring: local, sourceID: sourceID, wheelLocation: wheelLocation) else { return .unavailable }
        // Perform the last focus check after building the batch. Never break
        // a down/up pair in half, even on a subsequent change of focus.
        guard authorized() else { return .protected }
        guard CGEventSource.flagsState(.combinedSessionState).intersection(flags(.all)).isEmpty else { return .busy }
        for event in batch { event.post(tap: .cghidEventTap) }
        return .sent
    }
}

/// Metadata only. Never read a field's value, title, selection or its contents.
/// Use a bounded query on the front app, not an unrestricted AX tree search.
/// If macOS withholds the responder, the prompt stays local.
struct SecureResponder: Equatable {
    let front: pid_t
    let owner: pid_t
    let element: AXUIElement

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.front == rhs.front && lhs.owner == rhs.owner && CFEqual(lhs.element, rhs.element)
    }

    static func current(frontmost: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }) -> SecureResponder? {
        guard AXIsProcessTrusted(), let pid = frontmost(), pid > 0 else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var object: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(app, 0.045) == .success,
              AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &object) == .success,
              let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        let element = object as! AXUIElement
        var subrole: CFTypeRef?
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner > 0,
              AXUIElementSetMessagingTimeout(element, 0.045) == .success,
              AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success,
              subrole as? String == kAXSecureTextFieldSubrole,
              frontmost() == pid else { return nil }
        return SecureResponder(front: pid, owner: owner, element: element)
    }
}

extension DesktopPointer {
    func keyboardFocus(_ query: KeyboardQuery, at now: Double) -> KeyboardFocus {
        guard available == .sent else { return .retry }
        let secure = IsSecureEventInputEnabled()
        let field = secure ? SecureResponder.current() : nil
        guard secure == IsSecureEventInputEnabled() else { return .retry }
        return keyboardGrant.inspect(query, secure: secure, field: field, at: now)
    }

    func desktopAction(_ action: DesktopAction, scrollTarget: ScreenPoint?, live: Bool, at now: Double) -> InputReceipt.Status {
        switch available {
        case .sent: break
        case .busy: return .busy
        case .unavailable: return .unavailable
        default: return .stale
        }
        if case .scroll = action {
            if let scrollTarget {
                guard let location = scrollTarget.location(in: bounds) else { return .outside }
                return DesktopKeyboard.post(action, wheelLocation: location)
            }
            guard let location = CGEvent(source: nil)?.location, bounds.contains(location) else { return .outside }
        } else {
            guard scrollTarget == nil else { return .stale }
            // The secure-input flag is global, not proof of a particular
            // destination. Never post a batch or a shortcut while it is set.
            if case .manual(let token, let key) = action {
                guard let stroke = key.action else { return .protected }
                // Same system keyboard route as ordinary keys. A receipt says
                // only that Quartz was called. Never retry or invoke a dialog.
                return DesktopKeyboard.post(stroke) {
                    let field = IsSecureEventInputEnabled() ? SecureResponder.current() : nil
                    return keyboardGrant.accepts(token, live: live, secure: IsSecureEventInputEnabled(),
                                                 field: field, at: now) && available == .sent && IsSecureEventInputEnabled()
                }
            }
            guard !IsSecureEventInputEnabled() else { return .protected }
            return DesktopKeyboard.post(action) { !IsSecureEventInputEnabled() }
        }
        return DesktopKeyboard.post(action)
    }
}
