import XCTest

@MainActor final class PairFormTests: XCTestCase {
    private func start(_ flags: String...) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["--pair", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"] + flags
        app.launch()
        XCTAssertTrue(app.textFields["pair.field"].waitForExistence(timeout:8))
        let visible = app.keyboards.firstMatch.waitForExistence(timeout:5)
        if !visible {
            let item = XCTAttachment(screenshot: app.screenshot())
            item.lifetime = .keepAlways
            add(item)
        }
        XCTAssertTrue(visible)
        return app
    }
    func testReplaceRotateAndConfirm() {
        let app = start("--replace")
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let submit = app.buttons["pair.submit"]
        XCTAssertFalse(submit.isEnabled)
        app.typeText("0042081")
        XCTAssertFalse(submit.isEnabled)
        app.typeText("5")
        XCTAssertTrue(submit.isEnabled)
        XCTAssertFalse(app.staticTexts["pairResult"].exists)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(submit.wait(for: \.isHittable, toEqual: true,timeout: 4))
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        let result = app.staticTexts["pairResult"]
        XCTAssertTrue(result.waitForExistence(timeout:5))
        XCTAssertEqual(result.label,"ok")
    }
    func testCorrectOneExtraDigit() {
        let app = start()
        defer { app.terminate() }
        app.typeText("004208159")
        XCTAssertFalse(app.buttons["pair.submit"].isEnabled)
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(app.buttons["pair.submit"].isEnabled)
        app.buttons["pair.submit"].tap()
        let result = app.staticTexts["pairResult"]
        XCTAssertTrue(result.waitForExistence(timeout:5))
        XCTAssertEqual(result.label,"ok")
    }
    func testOverflowClearCancel() {
        let app = start()
        defer { app.terminate() }
        app.typeText("004208159")
        XCTAssertTrue(app.staticTexts["pair.error"].waitForExistence(timeout:3))
        XCTAssertFalse(app.buttons["pair.submit"].isEnabled)
        app.buttons["pair.clear"].tap()
        let cleared = app.staticTexts["pair.error"].waitForNonExistence(timeout:3)
        if !cleared { add(XCTAttachment(screenshot: app.screenshot())) }
        XCTAssertTrue(cleared)
        app.typeText("00420815")
        XCTAssertTrue(app.buttons["pair.submit"].isEnabled)
        app.buttons["pair.close"].tap()
        let result = app.staticTexts["pairResult"]
        XCTAssertTrue(result.waitForExistence(timeout:5))
        XCTAssertEqual(result.label,"closed")
    }
}
