import XCTest
final class TouchTests:XCTestCase {
    @MainActor
    func testTrackpad() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += ["--trackpad"]
        app.launch()
        defer { app.terminate() }
        let text = app.staticTexts["Result"], pad = app.staticTexts["Pad"]
        let screen = app.descendants(matching: .any)["RemoteCanvas"]
        XCTAssertTrue(screen.waitForExistence(timeout: 10))
        func loc(_ x: Double, _ y: Double) -> XCUICoordinate {
            screen.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }
        func read(_ prefix: String) -> Int {
            let item = pad.label.split(separator: " ").first { $0.hasPrefix(prefix) }
            return Int(item?.dropFirst() ?? "") ?? -99999
        }
        func check(_ label: String, _ l: Int, _ r: Int, line: UInt = #line) {
            Thread.sleep(forTimeInterval: 0.55)
            print("OBSERVED \(label) \(text.label) \(pad.label)")
            XCTAssertEqual(read("L"), l, line: line)
            XCTAssertEqual(read("R"), r, line: line)
            XCTAssertTrue(text.label.hasPrefix("N0"), line: line)
        }
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label BEGINSWITH 'N0'"),object:text)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:6),.completed)
        check("ready", 0, 0)
        loc(0.65,0.5).tap()
        check("primary", 1, 0)
        screen.twoFingerTap()
        check("secondary", 1, 1)
        XCTAssertEqual(read("D"),0)
        loc(0.2,0.5).press(forDuration: 0.02, thenDragTo: loc(0.7,0.5))
        check("relative motion", 1, 1)
        let travel = read("D")
        XCTAssertGreaterThan(travel, 100)
        loc(0.7,0.5).press(forDuration: 0.5)
        check("hold at fit", 1, 1)
        XCTAssertEqual(travel, read("D"))
        XCTAssertEqual(read("G"),0)
        loc(0.21,0.5).press(forDuration:0.6,thenDragTo:loc(0.70,0.5))
        check("drag from Mac cursor at fit",1,1)
        XCTAssertEqual(read("G"),1)
        XCTAssertEqual(read("U"),1)
        XCTAssertEqual(read("A"),0)
        XCTAssertEqual(read("O"),-1)
        XCTAssertGreaterThan(read("T"),300)
        screen.pinch(withScale: 2.6, velocity: 2.8)
        check("pinch", 1, 1)
        XCTAssertFalse(text.label.hasSuffix("Z10"))
        XCTAssertEqual(travel, read("D"))
        let before = read("P")
        loc(0.72,0.5).press(forDuration: 0.58, thenDragTo: loc(0.32,0.5))
        check("hold and drag zoomed", 1, 1)
        XCTAssertEqual(read("G"),2)
        XCTAssertEqual(read("U"),2)
        XCTAssertEqual(read("A"),0)
        XCTAssertLessThan(read("T"),-60)
        XCTAssertEqual(read("P"),before,accuracy:2)
        XCTAssertEqual(travel, read("D"))
        let after = read("P")
        let priorZoom = text.label.components(separatedBy: " Z").last
        app.buttons["Resize"].tap()
        check("resize with focus", 1, 1)
        XCTAssertEqual(text.label.components(separatedBy: " Z").last, priorZoom)
        app.buttons["Resize"].tap()
        check("restore with focus", 1, 1)
        XCTAssertLessThanOrEqual(abs(after - read("P")), 2)
        XCTAssertEqual(text.label.components(separatedBy: " Z").last, priorZoom)
        loc(0.8,0.5).press(forDuration: 0.02, thenDragTo: loc(0.25,0.5))
        check("motion while zoomed", 1, 1)
        XCTAssertLessThanOrEqual(abs(after - read("P")), 2)
        XCTAssertLessThan(read("D"), travel-25)
        screen.tap(withNumberOfTaps: 1, numberOfTouches: 2)
        check("secondary zoomed",1,2)
        app.buttons["Scale"].tap()
        check("back to fit",1,2)
        XCTAssertTrue(text.label.hasSuffix("Z10"))
        loc(0.5,0.5).doubleTap()
        check("double-click",3,2)
        XCTAssertTrue(text.label.hasSuffix("Z10"))
        let beforeScale = read("D")
        app.buttons["Scale"].tap()
        check("zoom shortcut",3,2)
        XCTAssertTrue(text.label.hasSuffix("Z25"))
        loc(0.72,0.5).press(forDuration:0.66, thenDragTo:loc(0.976,0.5),
                            withVelocity:.slow, thenHoldForDuration:1.04)
        check("edge continues held Mac cursor past maximum physical stroke",3,2)
        XCTAssertEqual(read("G"),3)
        XCTAssertEqual(read("U"),3)
        XCTAssertEqual(read("A"),0)
        XCTAssertEqual(read("O"),-1)
        XCTAssertGreaterThan(read("T"),170)
        let drop = read("T")
        Thread.sleep(forTimeInterval:0.3)
        XCTAssertEqual(read("T"),drop)
        screen.pinch(withScale: 0.30, velocity: -2.0)
        check("pinch back",3,2)
        XCTAssertTrue(text.label.hasSuffix("Z10"))
        XCTAssertEqual(beforeScale,read("D"))
        loc(0.5,0.12).tap()
        check("pad includes letterbox",4,2)
    }

    @MainActor
    func testFoldedPad() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += ["--trackpad", "--foldpad"]
        app.launch()
        defer { app.terminate() }
        let count = app.staticTexts["Pad"]
        let zoom = app.staticTexts["Result"]
        let video = app.descendants(matching: .any)["RemoteCanvas"]
        let panel = app.descendants(matching: .any)["session.foldpad"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format:"label BEGINSWITH 'N0'"), object: zoom)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        XCTAssertTrue(panel.isHittable)
        func loc(_ x: Double) -> XCUICoordinate {
            panel.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5))
        }
        func value(_ prefix: String) -> Int {
            let item = count.label.split(separator: " ").first { $0.hasPrefix(prefix) }
            return Int(item?.dropFirst() ?? "") ?? -99999
        }
        func verify(_ left: Int, _ right: Int, line: UInt = #line) {
            Thread.sleep(forTimeInterval: 0.45)
            print("OBSERVED foldpad \(count.label) \(zoom.label)")
            XCTAssertEqual(value("L"), left, line: line)
            XCTAssertEqual(value("R"), right, line: line)
        }
        panel.tap()
        panel.twoFingerTap()
        verify(1, 1)
        loc(0.2).press(forDuration: 0.02, thenDragTo: loc(0.76))
        verify(1, 1)
        let travel = value("D")
        XCTAssertGreaterThan(travel, 100)
        panel.pinch(withScale: 2.1, velocity: 2.2)
        verify(1, 1)
        XCTAssertFalse(zoom.label.hasSuffix("Z10"))
        XCTAssertEqual(value("D"), travel)
        let pan = value("P")
        loc(0.73).press(forDuration: 0.56, thenDragTo: loc(0.30))
        verify(1, 1)
        XCTAssertEqual(value("G"),1)
        XCTAssertEqual(value("U"),1)
        XCTAssertEqual(value("A"),0)
        XCTAssertLessThan(value("T"),-40)
        XCTAssertEqual(value("P"),pan,accuracy:2)
        XCTAssertEqual(value("D"), travel)
        video.tap()
        verify(2, 1)
        app.buttons["Resize"].tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 3))
        video.twoFingerTap()
        verify(2, 2)
    }

    @MainActor
    func testViewOnly() throws {
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments += ["--view-only"]
        app.launch()
        defer { app.terminate() }
        let screen = app.descendants(matching: .any)["RemoteCanvas"]
        XCTAssertTrue(screen.waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 0.9)
        screen.tap()
        screen.twoFingerTap()
        screen.swipeRight()
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(app.staticTexts["Pad"].label.hasPrefix("L0 R0 D0 "))
        XCTAssertTrue(app.staticTexts["Result"].label.hasPrefix("N0"))
    }

    @MainActor
    func testTouch() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let text=app.staticTexts["Result"]
        let screen=app.descendants(matching:.any)["RemoteCanvas"]
        XCTAssertTrue(text.waitForExistence(timeout:10))
        XCTAssertTrue(screen.waitForExistence(timeout:10))
        func check(_ expected: String) {
            let test=NSPredicate(format:"label BEGINSWITH %@", expected)
            let wait = XCTNSPredicateExpectation(predicate:test,object:text)
            let result=XCTWaiter.wait(for:[wait],timeout:4)
            print("OBSERVED \(text.label) EXPECTED \(expected)")
            XCTAssertEqual(result,.completed)
        }
        func loc(_ x:Double, _ y:Double) -> XCUICoordinate {
            screen.coordinate(withNormalizedOffset:CGVector(dx:x,dy:y))
        }
        check("N0 X0 Y0 Z10")
        loc(0.5,0.1).tap()
        Thread.sleep(forTimeInterval:0.65)
        check("N0 X0 Y0 Z10")
        loc(0.5,0.5).tap()
        check("N1 X50 Y50 Z10")
        loc(0.5,0.5).doubleTap()
        check("N1 X50 Y50 Z25")
        loc(0.75,0.5).tap()
        check("N2 X60 Y50 Z25")
        loc(0.72,0.5).press(forDuration:0.05,thenDragTo:loc(0.3,0.5))
        Thread.sleep(forTimeInterval:1.0)
        check("N2 X60 Y50 Z25")
        loc(0.5,0.5).doubleTap()
        check("N2 X60 Y50 Z10")
        loc(0.75,0.5).tap()
        check("N3 X75 Y50 Z10")
        app.terminate()
    }
}
