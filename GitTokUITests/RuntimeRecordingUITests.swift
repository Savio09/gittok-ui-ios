import XCTest

@MainActor final class RuntimeRecordingUITests: XCTestCase {
    func testPlayReviewedMoveAndReopenFromSaved() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_RECORDING_BASE_URL"] else {
            throw XCTSkip("Requires the local backend with the signed Azure capture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        let slug = "gabrielecirulli/2048"
        app.launch()
        openRepository(in: app, slug: slug)
        let card = app.buttons["recording.open"]
        XCTAssertTrue(card.waitForExistence(timeout: 45))
        let bookmark = app.buttons["save." + slug]
        XCTAssertTrue(bookmark.exists)
        let previouslySaved = bookmark.value as? String == "Saved"
        if !previouslySaved { bookmark.tap() }
        card.tap()
        assertFinishedPlayback(in: app)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "2048-recorded-move"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["recording.control"].tap()
        assertFinishedPlayback(in: app)

        app.terminate()
        app.launch()
        let saved = app.tabBars.buttons["Saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 12))
        saved.tap()
        let row = app.buttons["saved." + slug]
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        row.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 45))
        card.tap()
        assertFinishedPlayback(in: app)
        app.buttons["Close dialog"].tap()
        if !previouslySaved { bookmark.tap() }
    }

    private func assertFinishedPlayback(in app: XCUIApplication) {
        let commit = app.staticTexts["recording.commit"]
        XCTAssertTrue(commit.waitForExistence(timeout: 12))
        XCTAssertTrue(commit.label.contains("478b6ec"))
        let control = app.buttons["recording.control"]
        XCTAssertTrue(control.waitForExistence(timeout: 20))
        let end = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Replay"), object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [end], timeout: 15), .completed)
    }
}
