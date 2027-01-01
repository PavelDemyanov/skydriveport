// Compile with the actual DesktopPointer. Inspect without posting any event.
import AppKit
import CallCore
import HostPolicy

enum SkydiveKeys { static var unlocked: Bool { false } }

func check(_ point: CGPoint, _ action: TrackpadAction?, _ expected: [CGEventType], count: Int = 1) {
    guard let events = DesktopPointer.events(at: point, action: action, count: count),
          events.map(\.type) == expected else { fatalError("Incorrect mouse sequence") }
    for event in events {
        precondition(event.flags.isEmpty && event.location == point)
        if event.type != .mouseMoved {
            precondition(event.getIntegerValueField(.mouseEventClickState) == Int64(count))
            precondition(event.getIntegerValueField(.mouseEventButtonNumber) == (action == .secondary ? 1 : 0))
            guard let native = NSEvent(cgEvent: event) else { fatalError("NSEvent conversion failed") }
            precondition(native.clickCount == count)
            precondition(native.buttonNumber == (action == .secondary ? 1 : 0))
        }
    }
}

for p in [CGPoint.zero, CGPoint(x: 1039, y: 36), CGPoint(x: -1920, y: -205), CGPoint(x: 411.25, y: 512.75)] {
    check(p, nil, [.mouseMoved, .leftMouseDown, .leftMouseUp])
    check(p, .move(dx: 0.1, dy: -0.02), [.mouseMoved])
    check(p, .primary, [.leftMouseDown, .leftMouseUp])
    check(p, .primary, [.leftMouseDown, .leftMouseUp], count: 2)
    check(p, .secondary, [.rightMouseDown, .rightMouseUp])
}
print("PASS 20 unposted Quartz mouse sequences, including right and double clicks")

// Inspect the real Quartz factory. These events are never posted.
for p in [CGPoint.zero, CGPoint(x: 1039,y: 36), CGPoint(x:-1920,y:-205), CGPoint(x:411.25,y:512.75)] {
    for button in [DirectButton.primary, .secondary] {
        let expected:[CGEventType] = button == .primary
            ? [.mouseMoved,.leftMouseDown,.leftMouseUp] : [.mouseMoved,.rightMouseDown,.rightMouseUp]
        let sequence = DesktopPointer.directEvents(at:p,button:button)!
        precondition(sequence.map(\.type) == expected)
        precondition(sequence.allSatisfy{ $0.location == p && $0.flags.isEmpty })
        precondition(sequence.dropFirst().allSatisfy{
            $0.getIntegerValueField(.mouseEventClickState) == 1 &&
            $0.getIntegerValueField(.mouseEventButtonNumber) == (button == .secondary ? 1 : 0)
        })
    }
    for y in [-7,13] {
        let wheel = DesktopKeyboard.events(.scroll(0,y),wheelLocation:p)!
        precondition(wheel.count == 1 && wheel[0].type == .scrollWheel && wheel[0].location == p)
        precondition(wheel[0].getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == Int64(y))
    }
}
precondition(DesktopKeyboard.events(.scroll(1,2),wheelLocation:CGPoint(x:CGFloat.nan,y:0)) == nil)
print("PASS 8 direct clicks and 8 anchored wheel events without posting")

func checkKeys() {
    var count = 0
    for letter in DesktopAction.keyCaps {
        let chord = DesktopAction.chord(String(letter), [.command,.shift])
        guard let events = DesktopKeyboard.events(chord) else { fatalError("Missing physical key") }
        precondition(events.map(\.type) == [.keyDown,.keyUp,.flagsChanged,.flagsChanged])
        precondition(events.prefix(2).allSatisfy { $0.flags == [.maskCommand,.maskShift] })
        precondition(events[2].flags == .maskCommand && events[3].flags.isEmpty)
        if letter == "c" { precondition(events[0].getIntegerValueField(.keyboardEventKeycode) == 8) }
        if letter == "v" { precondition(events[0].getIntegerValueField(.keyboardEventKeycode) == 9) }
        count += 1
    }
    for key in DesktopKey.allCases {
        let source = DesktopAction.key(key,[.option,.control])
        guard let events = DesktopKeyboard.events(source) else { fatalError("Missing Mac key") }
        precondition(events.map(\.type) == [.keyDown,.keyUp,.flagsChanged,.flagsChanged])
        let arrow = [DesktopKey.left, .right, .up, .down].contains(key)
        let flags: CGEventFlags = arrow ? [.maskAlternate,.maskControl,.maskNumericPad,.maskSecondaryFn] : [.maskAlternate,.maskControl]
        precondition(events[2].flags == .maskControl && events[3].flags.isEmpty)
        for e in events.prefix(2) {
            precondition(e.flags == flags)
            precondition(e.getIntegerValueField(.keyboardEventKeycode) == Int64(DesktopKeyboard.code(key)))
        }
        count += 1
    }
    for value in ["Я", "Hello, мир 🌎", "👩🏽‍🚀е\u{301}😅",String(repeating:"я", count:240),String(repeating:"👩‍👩‍👦",count:16)] {
        guard let events=DesktopKeyboard.events(.text(value)) else { fatalError("Missing Unicode") }
        var result = ""
        for (i,event) in events.enumerated() {
            precondition(event.type == (i%2 == 0 ? .keyDown : .keyUp))
            precondition(event.flags.isEmpty)
            var chars=[UniChar](repeating:0,count:32)
            var n=0
            event.keyboardGetUnicodeString(maxStringLength:chars.count,actualStringLength:&n,unicodeString:&chars)
            precondition(n <= 20 && n > 0)
            let fragment=String(decoding:chars.prefix(n),as:UTF16.self)
            precondition(!fragment.contains("\u{fffd}"))
            if i%2 == 0 { result += fragment }
        }
        precondition(result == value)
        count += 1
    }
    let scroll = DesktopKeyboard.events(.scroll(0, -89))
    precondition(scroll?.count==1 && scroll?.first?.type == .scrollWheel)
    for distance in [-248, -11, 11, 248] {
        let wheel = DesktopKeyboard.events(.scroll(0, distance))!.first!
        precondition(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == Int64(distance))
        precondition(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 0)
        precondition(wheel.getIntegerValueField(.scrollWheelEventIsContinuous) == 1)
    }
    for (direction, keyCode) in [(PageDirection.next,124),(.previous,123)] {
        let pair = DesktopKeyboard.events(direction.spaceShortcut)!
        precondition(pair.map(\.type) == [.keyDown,.keyUp,.flagsChanged])
        precondition(pair.prefix(2).allSatisfy{ $0.flags == [.maskControl,.maskNumericPad,.maskSecondaryFn] &&
            $0.getIntegerValueField(.keyboardEventKeycode) == Int64(keyCode) })
        precondition(pair[2].getIntegerValueField(.keyboardEventKeycode) == 59 && pair[2].flags.isEmpty)
    }
    for raw in UInt8(0)...15 {
        let mask = KeyMask(rawValue:raw)
        for caps: CGEventFlags in [[], .maskAlphaShift] {
            let press = DesktopKeyboard.events(.key(.space,mask), restoring:caps)!
            precondition(press.count == 2 + raw.nonzeroBitCount)
            precondition(press[0].flags == press[1].flags)
            var held = press[1].flags
            for e in press.dropFirst(2) {
                precondition(e.type == .flagsChanged)
                let released: CGEventFlags
                switch e.getIntegerValueField(.keyboardEventKeycode) {
                case 56: released = .maskShift
                case 58: released = .maskAlternate
                case 59: released = .maskControl
                case 55: released = .maskCommand
                default: fatalError("Unknown modifier")
                }
                precondition(held.contains(released))
                held.remove(released)
                precondition(e.flags == held.union(caps))
            }
            precondition(held.isEmpty)
        }
    }
    print("PASS 32 modifier sequences, explicit release and preserved Caps Lock on chords")
    print("PASS natural pixel deltas in both directions and Ctrl-Left/Right down-up pairs")
    precondition(DesktopKeyboard.events(.renewPreview) == nil)
    precondition(DesktopKeyboard.events(.text("hidden\nreturn")) == nil)
    precondition(DesktopKeyboard.events(.key(.enter, KeyMask(rawValue:31))) == nil)
    print("PASS \(count) unposted Quartz key sequences, scrolling and invalid inputs")
}
checkKeys()

// Feed an offscreen text view directly. No event is posted, and no existing
// key window, focus, selection, clipboard, or running app participates.
final class LocalField: NSTextView {
    override func doCommand(by selector: Selector) {
        if self.responds(to: selector) { self.perform(selector, with: nil) }
    }
}
func checkAppKitInput() {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let view = LocalField(frame: NSRect(x: 0,y:0,width:600,height:240))
    let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    window.contentView = view
    precondition(window.makeFirstResponder(view))
    defer { window.contentView = nil }
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticSpellingCorrectionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.isContinuousSpellCheckingEnabled = false
    view.allowsUndo = false
    func stroke(_ a: DesktopAction) {
        guard let seq = DesktopKeyboard.events(a) else { fatalError("Missing sequence") }
        for item in seq where item.type == .keyDown {
            guard let native = NSEvent(cgEvent: item) else { fatalError("Missing native event") }
            // Bind the unposted event to this private window before interpreting key bindings.
            let scoped = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: native.modifierFlags,
                timestamp: native.timestamp, windowNumber: window.windowNumber, context: nil,
                characters: native.characters ?? "", charactersIgnoringModifiers: native.charactersIgnoringModifiers ?? "",
                isARepeat:false,keyCode: native.keyCode)!
            view.interpretKeyEvents([scoped])
        }
    }
    for value in ["Привет!", "Á 漢字 🎹", "A👩🏽‍🚀е\u{301}😅",String(repeating:"ю",count:240)] {
        view.string = ""
        stroke(.text(value))
        guard view.string == value else { print("FAIL synthetic length \(value.utf16.count) -> \(view.string.utf16.count)");exit(12) }
    }
    view.string = ""
    stroke(.text("SkyPot"))
    stroke(.key(.left,[]))
    stroke(.text("r"))
    precondition(view.string == "SkyPort")
    stroke(.key(.backspace,[]))
    precondition(view.string == "SkyPot")
    stroke(.key(.right, .shift))
    precondition(view.selectedRange() == NSRange(location: 5, length: 1))
    stroke(.text("rt"))
    precondition(view.string == "SkyPort")
    stroke(.key(.enter, []))
    stroke(.text("Готово"))
    precondition(view.string == "SkyPort\nГотово")
    print("PASS AppKit offscreen native field, Russian, emoji, 240 units, arrows, selection, Backspace, Return")
}
checkAppKitInput()

/// No real field or session. These are synthetic inputs interpreted only by
/// the field editor of our own invisible window, never sent to WindowServer.
func checkSecureField() {
    let win = NSWindow(contentRect:NSRect(x:0,y:0,width:420,height:90), styleMask:[.borderless],
                       backing:.buffered,defer:true)
    let field = NSSecureTextField(frame:NSRect(x:8,y:22,width:380,height:32))
    win.contentView?.addSubview(field)
    defer { _ = win.makeFirstResponder(nil); win.contentView = nil }
    precondition(!win.isVisible && win.makeFirstResponder(field))
    guard let editor = field.currentEditor() as? NSTextView else { fatalError("Missing offscreen field editor") }
    let target = NSAccessibility.unignoredDescendant(of:field) as? NSAccessibilityProtocol
    precondition(target?.accessibilitySubrole()?.rawValue == kAXSecureTextFieldSubrole)
    let original = editor.selectedRange().location
    precondition(DesktopKeyboard.events(.manual(UUID(),.character("a"))) == nil)
    for (key, offset) in [(ManualKey.character("a"),1), (.character("Б"),2),
                          (.character("3"),3), (.character("!"),4), (.backspace,3)] {
        guard let action = key.action, let pair = DesktopKeyboard.events(action),
              pair.map(\.type) == [.keyDown,.keyUp], let native = NSEvent(cgEvent:pair[0]) else {
            fatalError("Invalid manual keystroke")
        }
        let scoped = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:native.modifierFlags,
            timestamp:native.timestamp,windowNumber:win.windowNumber,context:nil,
            characters:native.characters ?? "", charactersIgnoringModifiers:native.charactersIgnoringModifiers ?? "",
            isARepeat:false,keyCode:native.keyCode)!
        editor.interpretKeyEvents([scoped])
        precondition(editor.selectedRange().location == original + offset && !win.isVisible)
    }
    print("PASS isolated NSSecureTextField, first letter, Cyrillic, digit, symbol, Backspace, no global dispatch")
}
checkSecureField()

// Optional second, hidden test process, with two distinct protected fields.
// The AX queries are restricted to our own child. Never query the active app.
func checkAccessibilityFixture() throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath:CommandLine.arguments[0])
        .deletingLastPathComponent().appendingPathComponent("FieldApp")
    let reader = Pipe(), writer = Pipe()
    child.standardInput = writer
    child.standardOutput = reader
    try child.run()
    defer { writer.fileHandleForWriting.closeFile(); child.waitUntilExit() }
    func select(_ index:Int) throws {
        if index > 0 { try writer.fileHandleForWriting.write(contentsOf:Data("\(index)\n".utf8)) }
        let label = String(decoding:reader.fileHandleForReading.availableData,as:UTF8.self)
        guard label == "ready \(index)\n", child.isRunning else { throw CocoaError(.fileReadUnknown) }
        Thread.sleep(forTimeInterval:0.15)
    }
    func readFixture() -> SecureResponder? {
        SecureResponder.current(frontmost: { child.isRunning ? child.processIdentifier : nil })
    }
    try select(0)
    guard let first = readFixture(), first.owner == child.processIdentifier, first == readFixture()
    else { throw CocoaError(.fileReadUnknown) }
    try select(1)
    guard let second = readFixture(), second.owner == child.processIdentifier, first != second
    else { throw CocoaError(.fileReadUnknown) }
    try select(2)
    precondition(readFixture() == nil && child.isRunning)
    print("PASS separate hidden AppKit process, stable AX identity, second field detected, ordinary field rejected")
}
if CommandLine.arguments.contains("--field-app") { try checkAccessibilityFixture() }

private final class TestPage: NSView {
    override var isFlipped: Bool { true }
}

// A scroll wheel's sign must match the natural motion of the *content*.
// Hand events only to this private document. Never post to the HID event tap.
func checkNaturalScrolling() {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let scroll = NSScrollView(frame: NSRect(x:0, y:0, width:400, height:280))
    let window = NSWindow(contentRect:scroll.frame, styleMask:[.borderless], backing:.buffered, defer:true)
    window.contentView = scroll
    defer { window.contentView = nil }
    scroll.documentView = TestPage(frame: NSRect(x:0, y:0, width:3200, height:4800))
    let pane = scroll.contentView
    pane.scroll(to: CGPoint(x:1200, y:2400))
    scroll.reflectScrolledClipView(pane)
    func send(_ x:Int, _ y:Int) {
        guard let event = DesktopKeyboard.events(.scroll(x,y))?.first,
              let native = NSEvent(cgEvent:event), native.hasPreciseScrollingDeltas else {
            fatalError("Missing native pixel scroll")
        }
        let start = pane.bounds.origin
        scroll.scrollWheel(with:native)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let dx = pane.bounds.minX - start.x, dy = pane.bounds.minY - start.y
        precondition(abs(dx+CGFloat(x)) <= 1 && abs(dy+CGFloat(y)) <= 1 && hypot(dx,dy)>0)
    }
    for distance in [-5,-57,-203,57,203,5] {
        send(0,distance)
        send(distance,0)
    }
    print("PASS offscreen scrolling follows both axes without global event dispatch")
}
checkNaturalScrolling()

// Feed the production mouse event stream to a private sink. No event is
// posted to WindowServer, and the two sample folders exist only as rectangles.
private final class DragSink {
    private let lock = NSLock()
    private var received = [CGEvent]()
    private let released = DispatchSemaphore(value:0)
    func post(_ event:CGEvent) {
        lock.withLock { received.append(event) }
        if event.type == .leftMouseUp { released.signal() }
    }
    var events:[CGEvent] { lock.withLock { received } }
    func wait() -> Bool { released.wait(timeout:.now()+MouseDrag.silence+0.9) == .success }
}

private func checkDrags() {
    let area = CGRect(x:-1600,y:-80,width:1600,height:1000)
    let origin = CGPoint(x:-1250,y:120)
    func action(_ phase:MouseDrag.Phase, n:UInt64, x:Double, y:Double, direct:Bool=false) -> MouseDrag {
        MouseDrag(number:n,gesture:10,display:1,frame:58,live:false,phase:phase,travel:CGPoint(x:x,y:y),
                  origin:direct ? ScreenPoint(location:origin,in:area) : nil)
    }
    for absolute in [false,true] {
        let start = action(.begin,n:10,x:0.02,y:0.01,direct:absolute)
        let path = DragPath(start,at:origin,on:area,now:0)!
        let sink = DragSink()
        let button = DragButton(path,post:sink.post)!
        precondition(button.active)
        let target = CGPoint(x:-850,y:320)
        precondition(button.advance(action(.update,n:11,x:0.25,y:0.125),now:0.15) == target)
        let before = sink.events.count
        precondition(button.advance(action(.update,n:12,x:0.25,y:0.125),now:0.6) == target)
        precondition(sink.events.count == before)
        precondition(button.advance(action(.finish,n:13,x:0.25,y:0.125),now:0.8) == target)
        button.cancel()
        precondition(!button.active && sink.wait())
        let stream = sink.events
        let kinds = stream.map(\.type)
        let expected:[CGEventType] = [.leftMouseDown,.leftMouseDragged,.leftMouseDragged,.leftMouseDragged,.leftMouseUp]
        precondition(kinds == (absolute ? [.mouseMoved] : []) + expected)
        let held = stream.filter { $0.type != .mouseMoved }
        for item in held {
            precondition(item.flags.isEmpty && item.getIntegerValueField(.mouseEventClickState) == 1)
            precondition(item.getIntegerValueField(.mouseEventNumber) == 11)
            let native = NSEvent(cgEvent:item)!
            precondition(native.buttonNumber == 0)
            precondition([.leftMouseDown,.leftMouseUp,.leftMouseDragged].contains(native.type))
        }
        let first = held.first!.location, last = held.last!.location
        precondition(first == origin && last == target)
        let selection = CGRect(x:first.x,y:first.y,width:last.x-first.x,height:last.y-first.y)
        let folders = [CGPoint(x:-1160,y:190),CGPoint(x:-897,y:288),CGPoint(x:-501,y:468)]
        let selected = folders.filter { selection.contains($0) }
        precondition(selected.count == 2)
        let motion = CGSize(width:last.x-first.x,height:last.y-first.y)
        let moved = selected.map { CGPoint(x:$0.x+motion.width,y:$0.y+motion.height) }
        precondition(moved == [CGPoint(x:-760,y:390),CGPoint(x:-497,y:488)])
    }
    print("PASS relative and direct Quartz drags, one down/up, two simulated folders, no system dispatch")
    for mode in 0...3 {
        let path = DragPath(action(.begin,n:10,x:0.1,y:0.15),at:origin,on:area,now:0)!
        let sink = DragSink()
        var button = DragButton(path,post:sink.post)
        switch mode {
        case 0: button?.cancel()
        case 1: button = nil
        case 2: precondition(button?.advance(action(.finish,n:11,x:0.6,y:0.4),now:2) == nil)
        default: break // leave the real watchdog alone
        }
        precondition(sink.wait())
        button?.cancel()
        precondition(button?.active != true)
        precondition(sink.events.filter { $0.type == .leftMouseUp }.count == 1)
        precondition(sink.events.last?.location == origin && sink.events.dropLast().last?.location == origin)
        precondition(sink.events.dropLast().last?.type == .leftMouseDragged)
    }
    print("PASS drag abort, deinit, delayed finish and independent release on missing heartbeat")
}
checkDrags()

// Feed the emitted positions and click state through AppKit's own tracking
// loop. Only the hidden test window sees these local events.
private func dispatchLocalDrag(_ stream:[CGEvent], to view:NSView, in window:NSWindow) {
    precondition(!window.isVisible && view.window === window)
    let input = stream.map { event in
        let native = NSEvent(cgEvent:event)!
        let position = view.convert(event.location, to:nil)
        return NSEvent.mouseEvent(with:native.type,location:position,modifierFlags:native.modifierFlags,
                                  timestamp:native.timestamp,windowNumber:window.windowNumber,context:nil,
                                  eventNumber:native.eventNumber,clickCount:native.clickCount,pressure:1)!
    }
    precondition(input.first?.type == .leftMouseDown && input.last?.type == .leftMouseUp)
    // NSTextView consumes its own events synchronously. NSCollectionView
    // receives the remaining events from the application's local queue.
    let app = NSApplication.shared
    for event in input.dropFirst() { app.postEvent(event,atStart:false) }
    view.mouseDown(with:input.first!)
    while let next = app.nextEvent(matching:[.leftMouseDragged,.leftMouseUp],
                                   until:.distantPast,inMode:.eventTracking,dequeue:true) {
        if next.type == .leftMouseDragged { view.mouseDragged(with:next) }
        else { view.mouseUp(with:next); break }
    }
}

private func checkLocalSelection() {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let view = NSTextView(frame:CGRect(x:0,y:0,width:500,height:140))
    view.font = .monospacedSystemFont(ofSize:18, weight:.regular)
    view.textContainerInset = NSSize(width:8,height:8)
    view.string = "Первая   Вторая   Третья"
    view.isEditable = false
    view.isSelectable = true
    let win = NSWindow(contentRect:view.frame,styleMask:[.borderless],backing:.buffered,defer:false)
    win.contentView = view
    defer { win.contentView = nil }
    precondition(!win.isVisible && win.makeFirstResponder(view))
    view.layoutManager!.ensureLayout(for:view.textContainer!)
    let line = (view.string as NSString).range(of:"Вторая")
    let rect = view.layoutManager!.boundingRect(forGlyphRange:line,in:view.textContainer!)
    let left = view.textContainerOrigin.x + rect.minX + 0.5
    let right = view.textContainerOrigin.x + rect.maxX - 0.5
    let y = view.textContainerOrigin.y + rect.midY
    let display = CGRect(x:0,y:0,width:500,height:140)
    let start = CGPoint(x:left,y:y)
    let command = MouseDrag(number:6,gesture:6,display:1,frame:9,live:false,phase:.begin,
                            travel:CGPoint(x:12/display.width,y:0))
    let sink = DragSink()
    let button = DragButton(DragPath(command,at:start,on:display,now:0)!,post:sink.post)!
    for n in 7...8 {
        let packet = MouseDrag(number:UInt64(n),gesture:6,display:1,frame:10,live:false,
                               phase:n == 8 ? .finish : .update,travel:CGPoint(x:(right-left)/display.width,y:0))
        precondition(button.advance(packet,now:Double(n)/10) != nil)
    }
    dispatchLocalDrag(sink.events,to:view,in:win)
    let actual = view.selectedRange()
    precondition(actual == line && !win.isVisible)
    print("PASS native AppKit selection during a drag in a hidden window")
}
checkLocalSelection()

private final class LocalGrid: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
    var offered = Set<IndexPath>()
    func collectionView(_ collectionView:NSCollectionView,canDragItemsAt paths:Set<IndexPath>,with event:NSEvent) -> Bool {
        offered = paths
        return false // Never export items or begin a system drag.
    }
    func collectionView(_ collectionView:NSCollectionView,pasteboardWriterForItemAt path:IndexPath) -> NSPasteboardWriting? { nil }
    func collectionView(_ collectionView:NSCollectionView,numberOfItemsInSection section:Int) -> Int { 4 }
    func collectionView(_ collectionView:NSCollectionView,itemForRepresentedObjectAt path:IndexPath) -> NSCollectionViewItem {
        let item = NSCollectionViewItem()
        item.view = NSView(frame:NSRect(x:0,y:0,width:72,height:58))
        return item
    }
}
private func checkGrid() {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let grid = NSCollectionView(frame:NSRect(x:0,y:0,width:520,height:240))
    let source = LocalGrid()
    let layout = NSCollectionViewFlowLayout()
    layout.itemSize = NSSize(width:72,height:58)
    layout.minimumInteritemSpacing = 24
    layout.minimumLineSpacing = 24
    layout.sectionInset = NSEdgeInsets(top:36,left:36,bottom:40,right:36)
    let win = NSWindow(contentRect:grid.frame,styleMask:[.borderless],backing:.buffered,defer:true)
    let scroll = NSScrollView(frame:grid.frame)
    win.contentView = scroll
    scroll.documentView = grid
    defer { win.contentView = nil }
    grid.dataSource = source
    grid.delegate = source
    grid.collectionViewLayout = layout
    grid.isSelectable = true
    grid.allowsMultipleSelection = true
    grid.allowsEmptySelection = true
    grid.reloadData()
    scroll.layoutSubtreeIfNeeded()
    grid.layoutSubtreeIfNeeded()
    layout.prepare()
    _ = layout.layoutAttributesForElements(in:grid.bounds)
    _ = win.makeFirstResponder(grid)
    let targets = (0..<4).map { grid.layoutAttributesForItem(at:IndexPath(item:$0,section:0))?.frame ?? .zero }

    precondition(!win.isVisible && targets[0].width > 0 && targets[0].minX > 17 && targets[0].minY > 15 && targets[1].minX>targets[0].maxX)
    func stroke(_ start:CGPoint,_ end:CGPoint) {
        let display = grid.bounds
        func send(_ n:UInt64,_ phase:MouseDrag.Phase,_ factor:CGFloat) -> MouseDrag {
            MouseDrag(number:n,gesture:6,display:1,frame:9,live:false,phase:phase,
                      travel:CGPoint(x:(end.x-start.x)*factor/display.width,y:(end.y-start.y)*factor/display.width))
        }
        let sink = DragSink()
        let button = DragButton(DragPath(send(6,.begin,0.06),at:start,on:display,now:0)!,post:sink.post)!
        for n in 7...14 {
            let packet = send(UInt64(n),n == 14 ? .finish : .update,min(1,CGFloat(n-6)/7))
            precondition(button.advance(packet,now:Double(n-6)/20) != nil)
        }
        dispatchLocalDrag(sink.events,to:grid,in:win)
    }
    let start = CGPoint(x:targets[0].minX-17,y:targets[0].minY-15)
    let end = CGPoint(x:targets[1].maxX+5,y:targets[1].maxY+6)
    stroke(start,end)
    precondition(grid.selectionIndexPaths == Set([IndexPath(item:0,section:0),IndexPath(item:1,section:0)]) && !win.isVisible)
    let expected = grid.selectionIndexPaths
    stroke(CGPoint(x:targets[1].midX,y:targets[1].midY),CGPoint(x:targets[3].midX,y:targets[3].maxY+45))
    precondition(source.offered == expected && !win.isVisible)
    withExtendedLifetime(source) {}
    print("PASS native AppKit marquee selects two of four items and offers both for drag in a hidden window")
}
checkGrid()
