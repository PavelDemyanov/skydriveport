// Included only for Checks/Integration/run.py --menus or --drag-ui. No physical device.
#if !targetEnvironment(simulator)
#error("Simulation only")
#endif
extension KeyboardTests {
    @MainActor
    func testDragThroughSession() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "org.skydriveport.simfixture")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        XCUIDevice.shared.orientation = .landscapeRight
        Thread.sleep(forTimeInterval:0.8)
        let surface = app.descendants(matching:.any)["RemoteCanvas"]
        let zoom = app.buttons["session.zoom"]
        func tap(_ id:String) {
            let item = app.buttons[id]
            XCTAssertTrue(item.waitForExistence(timeout:5))
            XCTAssertTrue(item.isEnabled)
            if item.isHittable { item.tap() }
            else {
                let box=item.frame
                let origin=app.coordinate(withNormalizedOffset:.zero)
                origin.withOffset(CGVector(dx:box.midX-app.frame.minX,dy:box.midY-app.frame.minY)).tap()
            }
            Thread.sleep(forTimeInterval:0.55)
        }
        func mode(_ name:String) {
            tap("session.tools")
            let list = app.scrollViews["session.menu.list"]
            XCTAssertTrue(list.waitForExistence(timeout:4))
            let id = "session.mode." + name
            for _ in 0..<4 {
                let item = app.buttons[id]
                if item.exists && item.frame.intersection(list.frame).height >= 42 { break }
                list.swipeUp()
            }
            tap(id)
        }
        func at(_ x:CGFloat,_ y:CGFloat) -> XCUICoordinate {
            surface.coordinate(withNormalizedOffset:CGVector(dx:x,dy:y))
        }
        func pull(_ x:CGFloat,_ y:CGFloat,_ endX:CGFloat,_ endY:CGFloat) {
            at(x,y).press(forDuration:0.68,thenDragTo:at(endX,endY),withVelocity:.slow,thenHoldForDuration:0.62)
            Thread.sleep(forTimeInterval:0.65)
            XCTAssertTrue(surface.exists)
        }
        tap("session.fullscreen")
        XCTAssertTrue(surface.waitForExistence(timeout:5))
        let fit = zoom.value as? String
        XCTAssertNotNil(fit)
        tap("session.zoom")
        XCTAssertNotEqual(zoom.value as? String,fit)
        print("OBSERVED live trackpad zoom \(String(describing:zoom.value))")
        pull(0.39,0.40,0.61,0.60)
        at(0.53,0.53).press(forDuration:0.06,thenDragTo:at(0.46,0.46))
        Thread.sleep(forTimeInterval:0.58)
        pull(0.60,0.59,0.40,0.39)
        mode("direct")
        if zoom.value as? String == fit { tap("session.zoom") }
        XCTAssertNotEqual(zoom.value as? String,fit)
        print("OBSERVED live direct zoom \(String(describing:zoom.value))")
        pull(0.38,0.40,0.62,0.62)
        tap("session.fullscreen")
        mode("viewOnly")
    }

    @MainActor
    func testMenusThroughSession() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "org.skydriveport.simfixture")
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        func button(_ id:String) -> XCUIElement { app.buttons[id] }
        func tap(_ id:String) {
            let item = button(id)
            XCTAssertTrue(item.waitForExistence(timeout:4), id)
            // The very top of the full-screen view can be reported as
            // non-hittable while within the hidden system overlays' inset.
            let center=item.frame
            XCTAssertTrue(item.isEnabled)
            XCTAssertTrue(app.frame.contains(center))
            if item.isHittable { item.tap() }
            else {
                let origin=app.coordinate(withNormalizedOffset: .zero)
                origin.withOffset(CGVector(dx: center.midX-app.frame.minX,dy:center.midY-app.frame.minY)).tap()
            }
            Thread.sleep(forTimeInterval:0.36)
        }
        let keyboard = app.keyboards.firstMatch
        func visible(_ item:XCUIElement, in list:XCUIElement) -> Bool {
            item.exists && item.isEnabled && item.frame.intersection(list.frame).height >= 42
        }
        func swipe(_ list:XCUIElement, up:Bool) {
            let frame=list.frame
            let origin=app.coordinate(withNormalizedOffset: .zero)
            let x = frame.midX-app.frame.minX
            let bottom = origin.withOffset(CGVector(dx:x, dy:frame.maxY-20-app.frame.minY))
            let top = origin.withOffset(CGVector(dx:x, dy:frame.minY+20-app.frame.minY))
            (up ? bottom : top).press(forDuration:0.06,thenDragTo:up ? top : bottom)
            Thread.sleep(forTimeInterval:0.78)
        }
        func sweep(_ id:String,_ first:String,_ last:String,editing:Bool) {
            let list = app.scrollViews[id]
            XCTAssertTrue(list.waitForExistence(timeout:6))
            let a = button(first), b = button(last)
            XCTAssertTrue(visible(a,in:list))
            XCTAssertFalse(visible(b,in:list))
            for _ in 0..<5 where !visible(b,in:list) { swipe(list,up:true) }
            XCTAssertTrue(visible(b,in:list))
            let bottom = b.frame.midY
            Thread.sleep(forTimeInterval: 2.4)
            XCTAssertTrue(visible(b,in:list))
            XCTAssertEqual(bottom,b.frame.midY,accuracy:2)
            if editing { XCTAssertTrue(keyboard.exists) }
            for _ in 0..<5 where !visible(a,in:list) { swipe(list,up:false) }
            XCTAssertTrue(visible(a,in:list))
            let top = a.frame.midY
            Thread.sleep(forTimeInterval: 2.4)
            XCTAssertTrue(visible(a,in:list))
            XCTAssertEqual(top,a.frame.midY,accuracy:2)
            if editing { XCTAssertTrue(keyboard.exists) }
            print("OBSERVED \(id) remained scrolled under continuous video")
        }
        XCUIDevice.shared.orientation = .landscapeRight
        Thread.sleep(forTimeInterval:0.8)
        tap("session.fullscreen")
        XCTAssertTrue(button("session.move").waitForExistence(timeout:4))
        let y=button("session.move").frame.midY
        tap("session.move")
        Thread.sleep(forTimeInterval: 0.78)
        XCTAssertLessThan(button("session.move").frame.midY, y - 100)
        tap("session.tools")
        let collapseList=app.scrollViews["session.menu.list"]
        XCTAssertTrue(collapseList.waitForExistence(timeout:4))
        for _ in 0..<4 where !visible(button("session.menu.collapse"),in:collapseList) { swipe(collapseList,up:true) }
        tap("session.menu.collapse")
        let restore=button("session.restore")
        XCTAssertTrue(restore.waitForExistence(timeout:5))
        let window=app.windows.firstMatch
        print("OBSERVED tucked restore \(restore.frame) in \(window.frame)")
        XCTAssertGreaterThanOrEqual(restore.frame.minY-window.frame.minY, 16)
        XCTAssertGreaterThanOrEqual(window.frame.maxX-restore.frame.maxX, 16)
        XCTAssertGreaterThanOrEqual(restore.frame.height, 43)
        XCTAssertGreaterThanOrEqual(restore.frame.width, 43)
        tap("session.restore")
        tap("session.tools")
        sweep("session.menu.list","session.menu.type","session.target.screens",editing:false)
        tap("session.menu.type")
        XCTAssertTrue(keyboard.waitForExistence(timeout:5))
        tap("keys.options")
        sweep("keys.menu.list","keys.bank.Клавиши Mac","keys.menu.software",editing:true)
        tap("keys.menu.close")
        tap("keys.software")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout:5))
        Thread.sleep(forTimeInterval:0.65)
        let margin = app.windows.firstMatch.frame.maxY-button("keys.close").frame.maxY
        print("OBSERVED collapsed keyboard gap \(margin)")
        XCTAssertGreaterThanOrEqual(margin, 0)
        XCTAssertLessThanOrEqual(margin, 9)
        XCTAssertGreaterThanOrEqual(button("keys.software").frame.minX-window.frame.minX,14)
        XCTAssertGreaterThanOrEqual(window.frame.maxX-button("keys.close").frame.maxX,14)
        XCTAssertFalse(app.staticTexts["Прокрутка"].exists)
        XCTAssertFalse(app.buttons["Прокрутка"].exists)
        tap("keys.close")
        tap("session.tools")
        let modeList=app.scrollViews["session.menu.list"]
        XCTAssertTrue(modeList.waitForExistence(timeout:4))
        for _ in 0..<5 where !visible(button("session.mode.direct"),in:modeList) { swipe(modeList,up:true) }
        tap("session.mode.direct")
        let surface=app.descendants(matching:.any)["RemoteCanvas"]
        XCTAssertTrue(surface.waitForExistence(timeout:5))
        let zoom=button("session.zoom")
        XCTAssertTrue(zoom.waitForExistence(timeout:4))
        let initialValue=zoom.value as? String
        XCTAssertNotNil(initialValue)
        surface.pinch(withScale:2.4,velocity:2.6)
        Thread.sleep(forTimeInterval:0.6)
        print("OBSERVED direct pinch on live video \(String(describing:zoom.value))")
        XCTAssertNotEqual(zoom.value as? String,initialValue)
        surface.pinch(withScale:0.22,velocity:-2.1)
        Thread.sleep(forTimeInterval:0.6)
        print("OBSERVED direct fit on live video \(String(describing:zoom.value))")
        XCTAssertEqual(zoom.value as? String,initialValue)
        tap("session.fullscreen")
        tap("session.tools")
        let list = app.scrollViews["session.menu.list"]
        XCTAssertTrue(list.waitForExistence(timeout:4))
        for _ in 0..<5 where !visible(button("session.mode.viewOnly"),in:list) { swipe(list,up:true) }
        tap("session.mode.viewOnly")
    }
}
