import AppKit
import CoreGraphics
import CallCore
import HostPolicy
import LeaseKit

enum SkydiveKeys {
    static let bundleID = "com.openai.sky.dive"
    static let chatGPT = URL(fileURLWithPath: "/Applications/ChatGPT.app")
    static var runningSkydive: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }
    }
    static var hasChatGPT: Bool {
        guard let id = Bundle(url: chatGPT)?.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { !$0.isTerminated }
    }
    static var unlocked: Bool {
        guard let state = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (state["CGSSessionScreenIsLocked"] as? Bool) != true
            && (state["kCGSessionOnConsoleKey"] as? Bool) != false
    }

    static func open() -> Bool {
        guard CGPreflightPostEventAccess(), hasChatGPT, runningSkydive == nil, unlocked else { return false }
        return launchShortcut()
    }

    // Only geometry for the verified process is used. Do not fetch any
    // window titles, image data or text from other applications.
    private static func hasPanel(_ task: SPIdentity) -> Bool? {
        guard CGPreflightScreenCaptureAccess(),
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String:Any]] else { return nil }
        var incomplete = false
        for item in list where (item[kCGWindowOwnerPID as String] as? Int) == Int(task.pid) {
            guard let box = item[kCGWindowBounds as String] as? [String:Any],
                  let frame = CGRect(dictionaryRepresentation: box as CFDictionary),
                  let alpha = item[kCGWindowAlpha as String] as? Double else { incomplete = true; continue }
            // Ignore zero-alpha backing surfaces and small status items.
            if alpha > 0 && frame.width >= 60 && frame.height >= 20 { return true }
        }
        return incomplete ? nil : false
    }

    static func probe(_ task: SPIdentity) -> PanelObservation {
        guard AXIsProcessTrusted() else { return .access }
        guard unlocked, sp_matches(task) == 1, let visible = hasPanel(task) else { return .unreadable }
        guard visible else { return .hidden }
        guard let reading = readVoice(task) else { return .unreadable }
        return .visible(reading)
    }

    /// One user gesture, one foreground operation. A missing AX attribute
    /// alone is never permission to toggle the global presentation shortcut.
    static func showPanel(_ task: SPIdentity, valid: () -> Bool) -> Bool {
        guard valid(), sp_matches(task) == 1, AXIsProcessTrusted(), CGPreflightPostEventAccess(),
              let app = runningSkydive, app.processIdentifier == task.pid, hasChatGPT,
              hasPanel(task) == false, unlocked, valid() else { return false }
        if app.isHidden { return app.unhide() }
        guard sp_matches(task) == 1, hasPanel(task) == false, unlocked, valid() else { return false }
        return launchShortcut()
    }

    /// Inspect the current composer's controls without activating anything.
    /// Only the usage label adjacent to Continue can have its value queried.
    static func readVoice(_ task: SPIdentity) -> VoiceReading? {
        surface(task, interactive: false)?.reading
    }

    static func surface(_ task: SPIdentity, interactive: Bool = true) -> VoiceSurface? {
        guard AXIsProcessTrusted(), sp_matches(task) == 1, unlocked else { return nil }
        let root = AXUIElementCreateApplication(task.pid)
        let deadline = sp_clock() + 0.60
        var left = 448
        var incomplete = false
        func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            guard sp_clock() < deadline else { incomplete = true; return nil }
            AXUIElementSetMessagingTimeout(element, 0.10)
            var result: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, key as CFString, &result)
            if error == .cannotComplete || error == .invalidUIElement { incomplete = true }
            return error == .success ? result : nil
        }
        func children(_ element: AXUIElement) -> [AXUIElement] {
            value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        func belongs(_ element: AXUIElement) -> Bool {
            var pid: pid_t = 0
            return AXUIElementGetPid(element, &pid) == .success && pid == task.pid
        }
        func press(_ target: AXUIElement, role: String, valid: () -> Bool) -> Bool {
            var names: CFArray?
            guard AXIsProcessTrusted(), belongs(target), sp_matches(task) == 1,
                  value(target, kAXRoleAttribute) as? String == role,
                  value(target, kAXEnabledAttribute) as? Bool == true,
                  AXUIElementCopyActionNames(target, &names) == .success,
                  (names as? [String])?.contains(kAXPressAction) == true,
                  sp_clock() < deadline, unlocked, !incomplete,
                  hasPanel(task) == true, valid() else { return false }
            AXUIElementSetMessagingTimeout(target, 0.22)
            return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
        }
        func buttonName(_ button: AXUIElement) -> String? {
            for key in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
                if let name = value(button, key) as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return name
                }
            }
            return nil
        }
        var voiceButton = false
        var pause: VoiceSurface?
        func inspect(_ parent: AXUIElement, _ depth: Int) {
            guard depth < 14, sp_clock() < deadline else { incomplete = true; return }
            var label: AXUIElement?
            var button: AXUIElement?
            var ambiguous = false
            for node in children(parent) {
                guard left > 0 else { incomplete = true; return }
                left -= 1
                guard let role = value(node, kAXRoleAttribute) as? String else { continue }
                switch role {
                case kAXGroupRole, kAXToolbarRole, kAXSplitGroupRole, kAXScrollAreaRole, kAXSheetRole:
                    inspect(node, depth+1)
                    if pause != nil { return }
                case kAXButtonRole:
                    guard let name = buttonName(node) else { continue }
                    if VoiceDiagnostics.continueButton(name) {
                        if button != nil { ambiguous = true }
                        button = node
                    } else if VoiceDiagnostics.voiceButton(name) { voiceButton = true }
                case kAXStaticTextRole:
                    if let name = value(node, kAXDescriptionAttribute) as? String, VoiceDiagnostics.usageLabel(name) {
                        if label != nil { ambiguous = true }
                        label = node
                    }
                default: break
                }
            }
            if let label, let button {
                func currentLimit() -> UsageLimit? {
                    guard let name = value(label, kAXDescriptionAttribute) as? String, VoiceDiagnostics.usageLabel(name),
                          let action = buttonName(button), VoiceDiagnostics.continueButton(action),
                          let text = value(label, kAXValueAttribute) as? String else { return nil }
                    return VoiceDiagnostics.usagePause(label: name, value: text, button: action)
                }
                guard let limit = currentLimit() else { incomplete = true; return }
                pause = VoiceSurface(.paused(limit))
                guard interactive, !ambiguous else { return }
                // Only the exact, enabled Continue beside this Usage label. The
                // group, text, PID, and live session must still match at press time.
                pause = VoiceSurface(.paused(limit)) { valid in
                    let now = children(parent)
                    guard now.contains(where: { CFEqual($0, label) }),
                          now.contains(where: { CFEqual($0, button) }),
                          belongs(label), currentLimit() == limit else { return false }
                    return press(button, role: kAXButtonRole, valid: valid)
                }
            }
        }
        func modeOfItem(_ node: AXUIElement) -> VoiceMode? {
            guard let title = value(node, kAXTitleAttribute) as? String else { return nil }
            return VoiceDiagnostics.mode(menuTitle: title)
        }
        func menuControl(_ node: AXUIElement, _ depth: Int) -> VoiceSurface? {
            guard depth < 6, left > 0, sp_clock() < deadline else { return nil }
            left -= 1
            guard let role = value(node, kAXRoleAttribute) as? String else { return nil }
            if role == kAXMenuItemRole {
                guard let mode = modeOfItem(node) else { return nil }
                return VoiceSurface(.mode(mode)) { valid in
                    guard modeOfItem(node) == mode else { return false }
                    return press(node, role: kAXMenuItemRole, valid: valid)
                }
            }
            guard [kAXMenuBarRole, kAXMenuBarItemRole, kAXMenuRole].contains(role) else { return nil }
            for child in children(node).prefix(left) {
                if let control = menuControl(child, depth+1) { return control }
            }
            return nil
        }
        guard let windows = value(root, kAXWindowsAttribute) as? [AXUIElement], !windows.isEmpty else { return nil }
        // Cursor panels and tooltips can outlive a task. An arbitrary count
        // of six such windows previously suppressed every later observation.
        guard windows.count <= 32 else { return nil }
        for window in windows {
            if (value(window, kAXMinimizedAttribute) as? Bool) == true { continue }
            inspect(window, 0)
            if pause != nil { break }
        }
        guard sp_matches(task) == 1 else { return nil }
        if let pause { return pause }
        guard !incomplete else { return nil }
        left = 256
        var item: VoiceSurface?
        if let bar = value(root, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() {
            item = menuControl(bar as! AXUIElement, 0)
        }
        guard !incomplete else { return nil }
        if let item { return item }
        return voiceButton ? VoiceSurface(.mode(.voice)) : nil
    }

    private static func launchShortcut() -> Bool {
        DesktopKeyboard.post(.key(.space, .control), sourceID: .hidSystemState) == .sent
    }
}
