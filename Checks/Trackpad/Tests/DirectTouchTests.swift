import XCTest

final class DirectTouchTests: XCTestCase {
    @MainActor func testDragAtZoomEdge() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }
        let screen = app.descendants(matching:.any)["RemoteCanvas"]
        let result=app.staticTexts["Result"], pad=app.staticTexts["Pad"]
        XCTAssertTrue(screen.waitForExistence(timeout:10))
        func read(_ prefix:String) -> Int {
            let item = (result.label+" "+pad.label).split(separator:" ").first { $0.hasPrefix(prefix) }
            return Int(item?.dropFirst() ?? "") ?? -9999
        }
        func touch(_ x:Double) -> XCUICoordinate {
            screen.coordinate(withNormalizedOffset:CGVector(dx:x,dy:0.5))
        }
        Thread.sleep(forTimeInterval:0.85)
        screen.doubleTap()
        Thread.sleep(forTimeInterval:0.6)
        XCTAssertEqual(read("Z"),25,accuracy:1)
        let before = read("P")
        touch(0.5).press(forDuration:0.69,thenDragTo:touch(0.978),
                         withVelocity:.slow,thenHoldForDuration:1.04)
        Thread.sleep(forTimeInterval:0.35)
        print("OBSERVED direct beyond viewport \(result.label) \(pad.label), from \(before)")
        XCTAssertGreaterThan(read("P"),before+24)
        XCTAssertGreaterThan(read("T"),224) // physical travel alone would be 191
        XCTAssertLessThanOrEqual(read("T"),510)
        XCTAssertEqual(read("O"),50,accuracy:2)
        XCTAssertEqual(read("G"),1)
        XCTAssertEqual(read("U"),1)
        XCTAssertEqual(read("A"),0)
        XCTAssertEqual(read("Z"),25,accuracy:1)
        for key in ["W","S","D","L","N","R"] { XCTAssertEqual(read(key),0,key) }
        let final = read("P")
        Thread.sleep(forTimeInterval:0.39)
        XCTAssertEqual(read("P"),final)
    }

    @MainActor func testRealDirectPinchAndHold() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer { app.terminate() }
        let screen = app.descendants(matching:.any)["RemoteCanvas"]
        let result=app.staticTexts["Result"], pad=app.staticTexts["Pad"]
        XCTAssertTrue(screen.waitForExistence(timeout:10))
        func read(_ prefix:String) -> Int {
            let item = (result.label+" "+pad.label).split(separator:" ").first { $0.hasPrefix(prefix) }
            return Int(item?.dropFirst() ?? "") ?? -9999
        }
        func touch(_ x:Double,_ y:Double) -> XCUICoordinate {
            screen.coordinate(withNormalizedOffset:CGVector(dx:x,dy:y))
        }
        func check(_ which:String, _ left:Int, _ right:Int, line:UInt = #line) {
            Thread.sleep(forTimeInterval:0.39)
            print("OBSERVED \(which) \(result.label) \(pad.label)")
            XCTAssertEqual(read("N"),left,line:line)
            XCTAssertEqual(read("R"),right,line:line)
            for key in ["W","S","D","L"] { XCTAssertEqual(read(key),0,key,line:line) }
        }
        Thread.sleep(forTimeInterval:0.9)
        for (a,b) in [(2.6,2.7),(0.3,-1.7),(2.6,2.5),(0.28,-2.1)] {
            screen.pinch(withScale:a, velocity:b)
            check("direct pinch \(a)",0,0)
            if a > 1 { XCTAssertGreaterThan(read("Z"),18) }
            else { XCTAssertEqual(read("Z"),10) }
        }
        screen.twoFingerTap()
        check("two fingers do not click",0,0)
        touch(0.50,0.04).press(forDuration:0.71)
        check("letterbox hold",0,0)
        touch(0.68,0.5).press(forDuration:0.76)
        check("hold uncluttered",0,1)
        XCTAssertEqual(read("X"),68,accuracy:2)
        XCTAssertEqual(read("Y"),50,accuracy:2)
        touch(0.3,0.5).tap()
        check("single after hold",1,1)
        XCTAssertEqual(read("X"),30,accuracy:2)
        screen.doubleTap()
        check("double to zoom",1,1)
        XCTAssertEqual(read("Z"),25,accuracy:1)
        touch(0.75,0.5).press(forDuration:0.73)
        check("hold zoomed",1,2)
        XCTAssertEqual(read("X"),60,accuracy:2)
        XCTAssertEqual(read("G"),0)
        let before = read("P")
        touch(0.75,0.5).press(forDuration:0.73,thenDragTo:touch(0.25,0.5))
        check("hold and select at zoom",1,2)
        XCTAssertEqual(read("G"),1)
        XCTAssertEqual(read("U"),1)
        XCTAssertEqual(read("A"),0)
        XCTAssertEqual(read("O"),60,accuracy:2)
        XCTAssertEqual(read("T"),-200,accuracy:14)
        XCTAssertEqual(read("P"),before,accuracy:2)
        touch(0.66,0.5).press(forDuration:0.08, thenDragTo:touch(0.30,0.50))
        check("pan consumes contact",1,2)
        XCTAssertGreaterThan(read("P"),before+40)
        screen.doubleTap()
        check("double to fit",1,2)
        XCTAssertEqual(read("Z"),10)
        touch(0.35,0.5).press(forDuration:0.72, thenDragTo:touch(0.65,0.50))
        check("one drag, no extra button at fit",1,2)
        XCTAssertEqual(read("O"),35,accuracy:2)
        XCTAssertEqual(read("T"),300,accuracy:14)
        XCTAssertEqual(read("G"),2)
        XCTAssertEqual(read("U"),2)
        XCTAssertEqual(read("A"),0)
        XCTAssertEqual(read("Z"),10)
    }
}
