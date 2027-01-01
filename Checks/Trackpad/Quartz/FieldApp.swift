// Optional, standalone test process. No window is ever shown. Its own
// accessibility focus changes only in response to fixed test stage numbers.
import AppKit

let app = NSApplication.shared
_ = app.setActivationPolicy(.prohibited)
let win = NSWindow(contentRect:NSRect(x:0,y:0,width:420,height:160), styleMask:[.borderless],
                   backing:.buffered,defer:true)
let fields = [NSSecureTextField(frame:NSRect(x:5,y:5,width:390,height:32)),
              NSSecureTextField(frame:NSRect(x:5,y:45,width:390,height:32)),
              NSTextField(frame:NSRect(x:5,y:85,width:390,height:32))]
for field in fields { win.contentView?.addSubview(field) }
func selectFixture(_ n:Int) {
    precondition(!win.isVisible && win.makeFirstResponder(fields[n]))
    let child = NSAccessibility.unignoredDescendant(of:fields[n])
    app.setAccessibilityApplicationFocusedUIElement(child)
    print("ready",n)
    fflush(stdout)
}
app.finishLaunching()
selectFixture(0)
DispatchQueue.global().async {
    while let row = readLine(), let n = Int(row), (0...2).contains(n) {
        DispatchQueue.main.sync { selectFixture(n) }
    }
    exit(0)
}
DispatchQueue.main.asyncAfter(deadline:.now()+20){ exit(0) }
app.run()
