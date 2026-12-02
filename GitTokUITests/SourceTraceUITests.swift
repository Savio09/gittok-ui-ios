import XCTest

@MainActor final class SourceTraceUITests: XCTestCase {
    func testOpenRepositoryAndFollowIndexedCalls() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_LIVE_TRACE_BASE_URL"] else {
            throw XCTSkip("Requires the backend serving the verified Azure index.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        app.launch()
        openRepository(in: app)
        let card = app.buttons["trace.open"]
        XCTAssertTrue(card.waitForExistence(timeout: 60))
        card.tap()
        let files = ["slugify/__main__.py", "slugify/slugify.py", "slugify/_legacy.py"]
        let calls = ["slugify(**params)", "_legacy_slugify(", "text.lower()"]
        let citations = ["103–108", "263–270", "145–152"]
        for index in files.indices {
            let path = app.staticTexts["trace.path"]
            XCTAssertTrue(path.waitForExistence(timeout: 6))
            XCTAssertEqual(path.label, files[index])
            XCTAssertTrue(app.staticTexts["trace.code"].label.contains(calls[index]))
            XCTAssertTrue(app.staticTexts["trace.lines"].label.contains(citations[index] + " · 061663b"))
            XCTAssertTrue(app.links["trace.citation"].exists)
            let picture = XCTAttachment(screenshot: app.screenshot())
            picture.name = "source-block-\(index + 1)"
            picture.lifetime = .keepAlways
            add(picture)
            if index + 1 < files.count {
                XCTAssertTrue(app.buttons["trace.next"].isHittable)
                app.buttons["trace.next"].tap()
            }
        }
        app.buttons["trace.previous"].tap()
        XCTAssertEqual(app.staticTexts["trace.path"].label, files[1])
        app.buttons["Close dialog"].tap()
        app.terminate()
        app.launch()
        openRepository(in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 60))
        card.tap()
        XCTAssertTrue(app.staticTexts["trace.lines"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["trace.lines"].label.contains("061663b"))
    }

    private func openRepository(in app: XCUIApplication) {
        let profile = app.tabBars.buttons["You"]
        XCTAssertTrue(profile.waitForExistence(timeout: 15))
        profile.tap()
        let lookup = app.buttons["profile.lookup"]
        for _ in 0..<5 where !lookup.isHittable { app.swipeUp() }
        XCTAssertTrue(lookup.isHittable)
        lookup.tap()
        let input = app.textFields["lookup.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText("un33k/python-slugify")
        app.buttons["lookup.submit"].tap()
    }
}
