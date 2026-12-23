import XCTest

/// Uses the app against a test channel on this Mac (see .github/workflows/check.yml).
final class FlowTests: XCTestCase {
    let app = XCUIApplication()

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways; add(a)
    }
    private func allowAlerts() {
        let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let b = sb.buttons["Allow"]
        if b.waitForExistence(timeout: 4) { b.tap() }
    }
    private func text(_ s: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", s)).firstMatch
    }

    func testEverything() throws {
        continueAfterFailure = true
        app.launch()
        XCTAssertTrue(app.buttons["Add my own playlist"].waitForExistence(timeout: 20))
        shot("1-first-run")
        app.buttons["Add my own playlist"].tap()
        let field = app.textFields["https://…/playlist.m3u8"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("http://localhost:8765/list.m3u8")
        app.buttons["Add link"].tap()
        XCTAssertTrue(app.staticTexts["Test Channel"].waitForExistence(timeout: 20), "channel added")
        sleep(5)
        shot("2-channels")

        // Schedule from the guide, then leave the app before it starts
        app.tabBars.buttons["Guide"].tap()
        XCTAssertTrue(app.staticTexts["Test Channel"].waitForExistence(timeout: 15), "guide loaded")
        shot("3-guide")
        app.staticTexts["Test Channel"].firstMatch.tap()
        let rec = app.buttons["Record Scheduled Show"].firstMatch
        XCTAssertTrue(rec.waitForExistence(timeout: 10), "programme listed")
        rec.tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 5))
        shot("4-schedule-editor")
        app.buttons["Save"].tap()
        allowAlerts()
        app.tabBars.buttons["Schedule"].tap()
        XCTAssertTrue(text("On standby").waitForExistence(timeout: 5) || text("Scheduled Show").exists)
        shot("5-schedule")
        XCTAssertFalse(app.tabBars.buttons["Recordings"].value as? String == "1", "not started early")
        XCUIDevice.shared.press(.home)
        sleep(200)
        app.activate()
        app.tabBars.buttons["Recordings"].tap()
        sleep(2)
        shot("6-after-background")
        XCTAssertTrue(app.staticTexts["Scheduled Show"].waitForExistence(timeout: 10), "scheduled recording started in the background")

        // Watch it from the start while it's still recording
        if app.buttons["Watch from start"].firstMatch.waitForExistence(timeout: 5) {
            app.buttons["Watch from start"].firstMatch.tap()
            sleep(9)
            shot("7-watch-while-recording")
            app.buttons["Done"].firstMatch.tap()
            sleep(2)
            app.buttons["Stop"].firstMatch.tap()
        }
        XCTAssertTrue(app.buttons["Options for Scheduled Show"].waitForExistence(timeout: 20), "recording finished")
        shot("8-library")

        // Live, record, rewind
        app.tabBars.buttons["Channels"].tap()
        app.staticTexts["Test Channel"].firstMatch.tap()
        sleep(9)
        shot("9-live")
        app.buttons["Pause and rewind live TV"].tap()
        sleep(20)
        shot("10-rewind")
        XCTAssertTrue(text("Pause and rewind are on").exists, "rewind switched over")
        app.buttons["Record now"].firstMatch.tap()
        app.buttons["Until I stop it"].tap()
        sleep(8)
        app.buttons["Stop recording"].tap()
        app.buttons["Close"].tap()

        app.tabBars.buttons["Recordings"].tap()
        sleep(3)
        app.buttons["Options for Scheduled Show"].firstMatch.tap()
        app.buttons["Save as MP4"].tap()
        sleep(8)
        shot("11-exported")
    }
}
