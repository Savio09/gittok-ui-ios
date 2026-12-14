import XCTest

@MainActor final class SourceTraceUITests: XCTestCase {
    func testFirstRunExampleReopensFromSavedOnStaging() throws {
        guard ProcessInfo.processInfo.environment["GITTOK_VERIFY_STAGING"] == "1" else {
            throw XCTSkip("Set GITTOK_VERIFY_STAGING=1 to verify the hosted example.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.example." + UUID().uuidString
        app.launch()
        let example = app.buttons["onboarding.example"]
        XCTAssertTrue(example.waitForExistence(timeout: 15))
        attachScreen(app, name: "Welcome")
        example.tap()
        let trace = app.buttons["trace.open"]
        XCTAssertTrue(trace.waitForExistence(timeout: 90))
        attachScreen(app, name: "Colorama")
        let bookmark = app.buttons["save.tartley/colorama"]
        XCTAssertEqual(bookmark.value as? String, "Not saved")
        trace.tap()
        let path = app.staticTexts["trace.path"]
        let signatures = ["def write(self, text)", "self.convert_ansi(*match.groups())",
                          "self.call_win32(command, params)", "if param in self.win32_calls"]
        let test = app.buttons["trace.test"]
        let assertions = ["assertFalse(stream.wrapped.write.called)", "('abc',), ('def',)", "", "[33, 11, 22]"]
        for (index, signature) in signatures.enumerated() {
            if index > 0 { app.buttons["trace.next"].tap() }
            XCTAssertTrue(path.waitForExistence(timeout: 8))
            XCTAssertEqual(path.label, "colorama/ansitowin32.py")
            let code = app.staticTexts["trace.code"]
            XCTAssertTrue(code.waitForExistence(timeout: 5))
            XCTAssertTrue(code.label.contains(signature))
            XCTAssertTrue(app.staticTexts["trace.contribution"].exists)
            XCTAssertEqual(test.exists, index != 2)
            assertSourceCitation(in: app)
            attachScreen(app, name: "Code step \(index + 1)")
            if index != 2 {
                for _ in 0..<3 {
                    if test.isHittable { break }
                    app.swipeUp()
                }
                XCTAssertTrue(test.isHittable)
                test.tap()
                let title = app.staticTexts["trace.test.name"]
                XCTAssertTrue(title.waitForExistence(timeout: 5))
                XCTAssertTrue(title.label.hasPrefix("test"))
                let snippet = app.staticTexts["trace.test.code"]
                XCTAssertTrue(snippet.waitForExistence(timeout: 5))
                XCTAssertTrue(snippet.label.contains(assertions[index]), snippet.label)
                assertSourceCitation(in: app, scope: "trace.test")
                attachScreen(app, name: "Test step \(index + 1)")
                app.buttons["trace.test.close"].tap()
                XCTAssertTrue(title.waitForNonExistence(timeout: 5))
                XCTAssertTrue(code.label.contains(signature))
            }
        }
        XCTAssertFalse(app.buttons["trace.next"].exists)
        app.buttons["trace.previous"].tap()
        XCTAssertTrue(app.staticTexts["trace.code"].label.contains(signatures[2]))
        let save = app.buttons["trace.save"]
        XCTAssertEqual(save.value as? String, "Not saved")
        save.tap()
        XCTAssertEqual(save.value as? String, "Saved")
        app.terminate()
        app.launch()
        let saved = app.tabBars.buttons["Saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 15))
        saved.tap()
        let row = app.buttons["saved.tartley/colorama"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        attachScreen(app, name: "Saved")
        row.tap()
        XCTAssertTrue(trace.waitForExistence(timeout: 90))
        trace.tap()
        XCTAssertTrue(path.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["trace.code"].label.contains(signatures[0]))
        XCTAssertEqual(save.value as? String, "Saved")
    }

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
            assertSourceCitation(in: app)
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

    func testSelectedPythonRepositoryPublishesConnectedBlocks() throws {
        let env = ProcessInfo.processInfo.environment
        guard let base = env["GITTOK_INDEX_BASE_URL"], let slug = env["GITTOK_INDEX_REPO"],
              let revision = env["GITTOK_INDEX_COMMIT"] else {
            throw XCTSkip("Requires a configured local source-index worker and a pinned public repository.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        app.launch()
        openRepository(in: app, slug: slug)
        if env["GITTOK_INDEX_EXPECT_COLD"] == "1" {
            XCTAssertTrue(app.descendants(matching: .any)["trace.preparing"].firstMatch.waitForExistence(timeout: 60))
        }
        let card = app.buttons["trace.open"]
        XCTAssertTrue(card.waitForExistence(timeout: 420))
        card.tap()
        let path = app.staticTexts["trace.path"]
        XCTAssertTrue(path.waitForExistence(timeout: 8))
        let first = path.label
        var visited: [String] = []
        let next = app.buttons["trace.next"]
        repeat {
            if !visited.isEmpty { next.tap() }
            XCTAssertTrue(path.label.hasSuffix(".py"))
            XCTAssertNotEqual(path.label, visited.last)
            XCTAssertTrue(app.staticTexts["trace.lines"].label.contains(revision.prefix(7)))
            XCTAssertFalse(app.staticTexts["trace.code"].label.isEmpty)
            assertSourceCitation(in: app)
            visited.append(path.label)
            attachScreen(app, name: "connected-block-\(visited.count)")
        } while next.exists && visited.count < 10
        XCTAssertFalse(next.exists)
        XCTAssertGreaterThanOrEqual(visited.count, 2)
        if let paths = env["GITTOK_INDEX_PATHS"] {
            XCTAssertEqual(visited, paths.components(separatedBy: ","))
        }
        for previous in visited.dropLast().reversed() {
            app.buttons["trace.previous"].tap()
            XCTAssertEqual(path.label, previous)
        }
        app.terminate()
        app.launch()
        openRepository(in: app, slug: slug)
        XCTAssertTrue(card.waitForExistence(timeout: 45))
        card.tap()
        XCTAssertEqual(path.label, first)
    }

    private func assertSourceCitation(in app: XCUIApplication, scope: String = "trace") {
        let citation = app.descendants(matching: .any).matching(identifier: scope + ".citation").firstMatch
        XCTAssertTrue(citation.waitForExistence(timeout: 5))
        XCTAssertTrue([XCUIElement.ElementType.link, .button].contains(citation.elementType))
        XCTAssertEqual(citation.label, "Open these lines on GitHub")
        XCTAssertTrue(citation.isEnabled)
        XCTAssertGreaterThanOrEqual(citation.frame.height, 44)
    }

    private func attachScreen(_ app: XCUIApplication, name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

}

@MainActor extension XCTestCase {
    func openRepository(in app: XCUIApplication, slug: String = "un33k/python-slugify") {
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
        input.typeText(slug)
        app.buttons["lookup.submit"].tap()
    }
}
