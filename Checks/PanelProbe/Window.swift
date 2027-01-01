import AppKit

let app = NSApplication.shared
_ = app.setActivationPolicy(.accessory)
func panel(_ frame: NSRect) -> NSPanel {
    let win = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
    win.hidesOnDeactivate = false
    win.alphaValue = 0.02
    win.isExcludedFromWindowsMenu = true
    win.ignoresMouseEvents = true
    win.hasShadow = false
    win.isReleasedWhenClosed = false
    return win
}
// Synthetic small status items must not qualify as a visible composer.
let extra = (0..<8).map { offset in
    panel(NSRect(x: 80 + offset*18, y: 120, width: 14, height: 14))
}
extra.forEach { $0.orderFrontRegardless() }
let win = panel(NSRect(x: 80, y: 172, width: 409, height: 155))
let label = NSTextField(labelWithString: "Paused · 38% of weekly limit left")
label.setAccessibilityLabel("Usage")
let button = NSButton(title: "Continue", target: nil, action: nil)
button.setAccessibilityLabel("Continue")
let stack = NSStackView(views: [label, button])
stack.orientation = .vertical
stack.setAccessibilityElement(true)
stack.setAccessibilityRole(.group)
stack.frame = NSRect(x: 5, y: 5, width: 397, height: 140)
win.contentView?.addSubview(stack)
let fm = FileManager.default
var phase = 0
_ = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
    if phase == 0 && fm.fileExists(atPath: "show") { phase = 1; win.orderFrontRegardless() }
    if phase == 1 && fm.fileExists(atPath: "voice") {
        phase = 2
        label.stringValue = ""
        label.setAccessibilityLabel("")
        button.title = "Expand voice input"
        button.setAccessibilityLabel(button.title)
    }
    if phase == 2 && fm.fileExists(atPath: "close") { phase = 3; win.orderOut(nil) }
}
DispatchQueue.main.asyncAfter(deadline: .now()+0.2) { _ = fm.createFile(atPath: "ready", contents: nil) }
DispatchQueue.main.asyncAfter(deadline: .now()+14) { app.terminate(nil) }
app.run()
