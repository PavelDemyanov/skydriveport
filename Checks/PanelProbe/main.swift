import AppKit
import CallCore
import HostPolicy
import LeaseKit

func check(_ name: String, _ condition: () -> Bool) {
    for _ in 0..<38 {
        if condition() { print("PASS", name); return }
        usleep(70_000)
    }
    print("FAILED", name)
    exit(4)
}
guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess(), SkydiveKeys.unlocked else {
    print("An unlocked session, AX and screen recording permissions are required")
    exit(3)
}
let fm = FileManager.default
check("fixture started") { fm.fileExists(atPath: "ready") }
let task = sp_current()
guard task.pid > 1, String(task.pid) == CommandLine.arguments[1] else { exit(6) }
check("tiny status panels do not qualify") { SkydiveKeys.probe(task) == .hidden }
guard !SkydiveKeys.showPanel(task, valid: { false }), !fm.fileExists(atPath: "show") else { exit(7) }
guard SkydiveKeys.showPanel(task, valid: { true }) else { exit(8) }
check("usage notice visible among auxiliary windows") {
    SkydiveKeys.probe(task) == .visible(.paused(UsageLimit(.weekly, percentLeft: 38)))
}
let root = AXUIElementCreateApplication(task.pid)
var value: CFTypeRef?
_ = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value)
let count = (value as? [AXUIElement])?.count ?? 0
print("AX windows", count)
guard count > 6, !SkydiveKeys.showPanel(task, valid: { true }) else { exit(9) }
_ = fm.createFile(atPath: "voice", contents: nil)
check("voice control visible") { SkydiveKeys.probe(task) == .visible(.mode(.voice)) }
_ = fm.createFile(atPath: "close", contents: nil)
check("closing panel revokes visibility") { SkydiveKeys.probe(task) == .hidden }
print("PASS no shortcut, no AX press, no capture")
