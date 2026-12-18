import XCTest

@MainActor final class RuntimeRecordingUITests: XCTestCase {
    func testPlayReviewedMoveAndReopenFromSaved() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_RECORDING_BASE_URL"] else {
            throw XCTSkip("Requires the local backend with the signed Azure capture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.playback." + UUID().uuidString
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        app.launch()
        verifyPlaybackAndSavedReopen(in: app)
    }

    func testPlayReviewedMoveFromConfiguredDeploymentWithClerk() throws {
        guard ProcessInfo.processInfo.environment["GITTOK_RECORDING_CLERK_TEST"] == "1" else {
            throw XCTSkip("Requires a GitTok build configured for a test deployment and a Clerk development account.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.recording-review." + UUID().uuidString
        app.launch()
        let skip = app.buttons["onboarding.skip"]
        if skip.waitForExistence(timeout: 5) { skip.tap() }
        let profile = app.tabBars.buttons["You"]
        XCTAssertTrue(profile.waitForExistence(timeout: 15))
        profile.tap()
        guard !app.buttons["account.sign-out"].exists else {
            throw XCTSkip("A user is already signed in on this device.")
        }
        let signIn = app.buttons["account.sign-in"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 10))
        for _ in 0..<5 where !signIn.isHittable { app.swipeUp() }
        XCTAssertTrue(signIn.isHittable)
        signIn.tap()
        try completeDevelopmentClerkSignIn(app)
        verifyPlaybackAndSavedReopen(in: app)
        profile.tap()
        let signOut = app.buttons["account.sign-out"]
        XCTAssertTrue(signOut.waitForExistence(timeout: 10))
        signOut.tap()
        XCTAssertTrue(signOut.waitForNonExistence(timeout: 15))
        if skip.waitForExistence(timeout: 5) { skip.tap() }
        profile.tap()
        XCTAssertTrue(app.buttons["account.sign-in"].waitForExistence(timeout: 10))
        XCTAssertFalse(signOut.exists)
    }

    private func verifyPlaybackAndSavedReopen(in app: XCUIApplication) {
        let slug = "gabrielecirulli/2048"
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
