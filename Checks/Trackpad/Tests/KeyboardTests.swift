import XCTest

final class KeyboardTests: XCTestCase {
    @MainActor
    func testManualEntry() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--keyboard", "--field", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let status = app.staticTexts["keyResult"]
        let kb = app.keyboards.firstMatch
        func expect(_ label: String, line: UInt = #line) {
            let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@",label),object:status)
            XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:4),.completed,status.label,line:line)
            XCTAssertTrue(kb.exists,line:line)
            XCTAssertTrue(app.buttons["keys.close"].isHittable,line:line)
        }
        XCTAssertTrue(kb.waitForExistence(timeout:8))
        if kb.buttons["Continue"].exists { kb.buttons["Continue"].tap() }
        XCTAssertTrue(app.staticTexts["keys.field"].exists)
        XCTAssertFalse(app.buttons["keys.options"].exists)
        XCTAssertFalse(app.buttons["keys.enter"].exists)
        kb.keys["a"].tap()
        expect("1 single")
        kb.keys["b"].tap()
        expect("2 second")
        app.buttons["keys.backspace"].tap()
        expect("3 erase")
        app.buttons["Change"].tap()
        kb.keys["a"].tap()
        expect("3 rejected")
        app.buttons["keys.recheck"].tap()
        XCTAssertTrue(app.buttons["keys.command"].waitForExistence(timeout:4))
        kb.keys["a"].tap()
        expect("4 letter")
        app.buttons["keys.command"].tap()
        app.buttons["Local"].tap()
        kb.keys["b"].tap()
        expect("4 rejected")
        app.buttons["Secret"].tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["keys.stop"].waitForExistence(timeout:4))
        kb.keys["a"].tap()
        expect("5 single")
        app.buttons["keys.software"].tap()
        XCTAssertTrue(kb.waitForNonExistence(timeout:5))
        app.buttons["keys.software"].tap()
        XCTAssertTrue(kb.waitForExistence(timeout:6))
        kb.keys["a"].tap()
        expect("6 single")
        app.buttons["keys.close"].tap()
        XCTAssertTrue(kb.waitForNonExistence(timeout:6))
    }

    @MainActor
    func testInput() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--keyboard", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let status = app.staticTexts["keyResult"]
        func button(_ id: String) -> XCUIElement { app.buttons["keys."+id] }
        func expect(_ value: String, line: UInt = #line) {
            let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@",value),object:status)
            XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:4),.completed,status.label,line:line)
        }
        XCTAssertTrue(button("enter").waitForExistence(timeout:8))
        guard app.keyboards.firstMatch.waitForExistence(timeout:5) else {
            XCTFail("No software keyboard"); return
        }
        if app.keyboards.firstMatch.buttons["Continue"].exists { app.keyboards.firstMatch.buttons["Continue"].tap() }
        expect("0 Ready")
        app.typeText("a")
        expect("1 letter")
        button("shift").tap()
        app.typeText("a")
        expect("2 uppercase")
        button("command").tap()
        app.typeText("c")
        expect("3 copy")
        button("left").tap()
        expect("4 left-0")
        button("control").tap()
        button("shift").tap()
        button("right").tap()
        expect("5 right-3")
        button("option").tap()
        button("option").tap()
        button("tab").tap()
        expect("6 tab-0")
        button("enter").tap()
        expect("7 enter-0")
        button("command").tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(button("escape").waitForExistence(timeout:4))
        button("escape").tap()
        expect("8 escape-0")
        button("software").tap()
        let area=app.descendants(matching:.any).matching(identifier:"keys.scroll").firstMatch
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout:6))
        XCTAssertFalse(area.exists)
        XCTAssertLessThanOrEqual(button("enter").frame.height, 48)
        XCTAssertLessThanOrEqual(abs(button("enter").frame.midY-button("software").frame.midY), 1)
        if button("secondary").isHittable { button("secondary").tap() }
        else {
            button("options").tap()
            let secondary = button("menu.secondary")
            let list = app.scrollViews["keys.menu.list"]
            for _ in 0..<4 where !secondary.isHittable { list.swipeUp() }
            secondary.tap()
        }
        XCTAssertTrue(status.label.hasSuffix("mouse"))
        button("close").tap()
        XCTAssertTrue(status.label.hasSuffix("closed"))
        XCTAssertFalse(app.keyboards.firstMatch.waitForExistence(timeout:1))
        XCUIDevice.shared.orientation = .portrait
    }
    @MainActor
    func testScrollableOptionsDoNotJumpOnRefresh() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = ["--keyboard", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let key = app.buttons["keys.options"]
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        key.tap()
        let list = app.scrollViews["keys.menu.list"]
        let first = app.buttons["keys.bank.Клавиши Mac"]
        let last = app.buttons["keys.menu.software"]
        XCTAssertTrue(list.waitForExistence(timeout:4))
        XCTAssertTrue(first.isHittable)
        for _ in 0..<4 where !last.isHittable { list.swipeUp() }
        XCTAssertTrue(last.isHittable)
        Thread.sleep(forTimeInterval: 1.4)
        XCTAssertTrue(last.isHittable)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        for _ in 0..<4 where !first.isHittable { list.swipeDown() }
        Thread.sleep(forTimeInterval: 1.4)
        XCTAssertTrue(first.isHittable)
        first.tap()
        XCTAssertTrue(list.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        app.buttons["keys.tab"].tap()
        XCTAssertEqual(app.staticTexts["keyResult"].label, "1 tab-0")
    }

    @MainActor
    func testBanksAndHold() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app=XCUIApplication()
        app.launchArguments=["--keyboard"]
        app.launch()
        defer { app.terminate() }
        let status=app.staticTexts["keyResult"]
        let left=app.buttons["keys.left"]
        XCTAssertTrue(left.waitForExistence(timeout:10))
        left.press(forDuration:1.04)
        let count = Int(status.label.split(separator:" ").first ?? "0") ?? 0
        XCTAssertGreaterThan(count,2)
        XCTAssertLessThan(count,18)
        let option=app.buttons["keys.options"]
        option.tap()
        func bank(_ name: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@", name, "keys.bank." + name)).firstMatch
        }
        let commands=bank("Быстрые команды")
        XCTAssertTrue(commands.waitForExistence(timeout:4), app.debugDescription)
        commands.tap()
        let copy=app.buttons["keys.command.⌘C"]
        XCTAssertTrue(copy.waitForExistence(timeout:4))
        copy.tap()
        XCTAssertEqual(status.label,"\(count+1) copy")
        option.tap()
        bank("Навигация").tap()
        app.buttons["keys.pageDown"].tap()
        XCTAssertEqual(status.label,"\(count+2) pageDown-0")
        option.tap()
        bank("F1 – F12").tap()
        app.buttons["keys.f1"].tap()
        XCTAssertEqual(status.label,"\(count+3) f1-0")
        app.buttons["keys.stop"].tap()
        XCTAssertTrue(status.label.hasSuffix("stopped"))
    }
}
