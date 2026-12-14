import XCTest

@MainActor final class RepositorySearchUITests: XCTestCase {
    override func tearDownWithError() throws {
        XCUIApplication().terminate()
        XCUIDevice.shared.orientation = .portrait
        try super.tearDownWithError()
    }
    private func openSearch(large: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://127.0.0.1:18580/gittok"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.search-tests.\(UUID().uuidString)"
        if large { app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchForReturningUser()
        XCTAssertTrue(app.buttons["repo.cli/cli"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["repo.example/unlisted-project"].exists)
        app.buttons["search.open"].tap()
        XCTAssertTrue(app.textFields["feed.search"].waitForExistence(timeout: 5))
        return app
    }
    private func search(_ query: String, in app: XCUIApplication) {
        let field = app.textFields["feed.search"]
        field.tap(); field.typeText(query + "\n")
    }
    func testSearchFindsProjectOutsideDiscoverAndOpensItsOwnPreview() {
        let app = openSearch()
        search("unlisted", in: app)
        let result = app.buttons["search.example/unlisted-project"]
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "remote-search-outside-feed"; attachment.lifetime = .keepAlways; add(attachment)
        result.tap()
        XCTAssertTrue(app.staticTexts["Project preview"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Outside the feed"].waitForExistence(timeout: 10))
    }
    func testMetadataDescriptionIsNotPresentedAsSourceVerifiedBehavior() {
        let app = openSearch()
        search("unlisted", in: app)
        let result = app.buttons["search.example/unlisted-project"]
        XCTAssertTrue(result.waitForExistence(timeout: 15)); result.tap()
        XCTAssertTrue(app.staticTexts["Outside the feed"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["preview.attribution"].label, "01 / REPOSITORY DESCRIPTION")
        let qualification = app.staticTexts["preview.source-mode"]
        for _ in 0..<5 { if qualification.isHittable { break }; app.swipeUp() }
        XCTAssertEqual(qualification.label, "Description only · Code and behavior unverified")
        XCTAssertTrue(qualification.isHittable)
        XCTAssertFalse(app.staticTexts["SOURCE OVERVIEW"].exists)
        XCTAssertEqual(app.staticTexts["preview.position"].label, "1 / 1")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "metadata-description-attribution"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testSearchFailureIsDistinctFromEmptyAndCanBeCleared() {
        let app = openSearch()
        search("offline", in: app)
        XCTAssertTrue(app.staticTexts["search.error"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["search.empty"].exists)
        app.buttons["search.clear"].tap()
        search("nothing", in: app)
        XCTAssertTrue(app.staticTexts["search.empty"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["search.error"].exists)
    }
    func testSearchRetryAndPaginationKeepResultsIndependentOfFeed() {
        let app = openSearch()
        search("retry-\(UUID().uuidString)", in: app)
        XCTAssertTrue(app.buttons["search.retry"].waitForExistence(timeout: 10))
        app.buttons["search.retry"].tap()
        XCTAssertTrue(app.buttons["search.example/unlisted-project"].waitForExistence(timeout: 10))
        let more = app.buttons["search.more"]
        for _ in 0..<5 { if more.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(more.isHittable); more.tap()
        XCTAssertTrue(app.buttons["search.example/another-project"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "search.example/unlisted-project").count, 1)
    }
    func testEmptyKeyboardSubmissionDoesNotStartLoading() {
        let app = openSearch()
        app.textFields["feed.search"].typeText("\n")
        XCTAssertFalse(app.progressIndicators["search.loading"].exists)
        XCTAssertFalse(app.staticTexts["search.empty"].exists)
    }
    func testLargestTextSearchKeyboardAndLongResultInPortrait() {
        completeLargeTextSearch(landscape: false)
    }
    func testLargestTextSearchKeyboardAndLongResultInLandscape() {
        completeLargeTextSearch(landscape: true)
    }
    private func completeLargeTextSearch(landscape: Bool) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = openSearch(large: true)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Require the real software keyboard.")
        // A pristine Simulator can show the system's slide-to-type introduction.
        // Dismiss that actual system control before measuring the app's keyboard layout.
        let keyboardIntroduction = app.buttons["Continue"]
        if keyboardIntroduction.waitForExistence(timeout: 2) { keyboardIntroduction.tap() }
        XCTAssertTrue(app.keyboards.buttons["Search"].waitForExistence(timeout: 5))
        if landscape { XCUIDevice.shared.orientation = .landscapeLeft }
        let oriented = expectation(for: NSPredicate { _, _ in
            (app.frame.width > app.frame.height) == landscape
        }, evaluatedWith: app)
        wait(for: [oriented], timeout: 5)
        var previousKeyboardFrame = CGRect.zero
        var unchangedSince = Date()
        let keyboardSettled = expectation(for: NSPredicate { _, _ in
            guard app.keyboards.firstMatch.exists else { return false }
            let frame = app.keyboards.firstMatch.frame
            // Simulator can expose a hidden or unrotated keyboard in the hierarchy.
            guard frame.intersects(app.frame), frame.width > frame.height else { return false }
            let screenshot = XCUIScreen.main.screenshot()
            guard (screenshot.image.size.width > screenshot.image.size.height) == landscape else { return false }
            if frame != previousKeyboardFrame {
                previousKeyboardFrame = frame; unchangedSince = Date(); return false
            }
            return !frame.isEmpty && Date().timeIntervalSince(unchangedSince) >= 0.4
        }, evaluatedWith: app)
        wait(for: [keyboardSettled], timeout: 5)
        let name = landscape ? "landscape" : "portrait"
        let field = app.textFields["feed.search"]
        let close = app.buttons["Close dialog"]
        captureSearch("keyboard-AX5-" + name, app: app, elements: [field, close, app.keyboards.firstMatch])
        checkKeyboardControl(field, app: app)
        checkKeyboardControl(close, app: app, minimumTarget: true)
        XCTAssertFalse(field.frame.intersects(close.frame))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        field.typeText("unlisted")
        XCTAssertEqual(field.value as? String, "unlisted")
        let ordinary = app.buttons["search.example/unlisted-project"]
        XCTAssertTrue(ordinary.waitForExistence(timeout: 10))
        let clear = app.buttons["search.clear"]
        captureSearch("clear-AX5-" + name, app: app, elements: [field, clear, app.keyboards.firstMatch])
        checkKeyboardControl(clear, app: app, minimumTarget: true)
        clear.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        XCTAssertFalse((field.value as? String ?? "").contains("unlisted"))
        XCTAssertFalse(ordinary.exists)
        XCTAssertFalse(app.progressIndicators["search.loading"].exists)
        XCTAssertFalse(app.staticTexts["search.error"].exists)
        XCTAssertFalse(app.staticTexts["search.empty"].exists)
        checkKeyboardControl(close, app: app, minimumTarget: true)
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        let search = app.buttons["search.open"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        checkKeyboardControl(field, app: app)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        field.typeText("accessibility-long-result")
        XCTAssertEqual(field.value as? String, "accessibility-long-result")
        field.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        captureSearch("submitted-sheet-AX5-" + name, app: app, elements: [field, close])
        if !landscape {
            // Expand the existing smaller detent by a real drag in its fixed header.
            let heading = app.staticTexts["Search projects"]
            let before = field.frame.minY
            let start = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: app.frame.height * 0.15))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
            let expanded = expectation(for: NSPredicate { _, _ in field.frame.minY < before - 20 }, evaluatedWith: app)
            wait(for: [expanded], timeout: 5)
            captureSearch("expanded-sheet-AX5-" + name, app: app, elements: [field, close])
        }
        let slug = "accessibility-fixture/long-repository-name-for-keyboard-and-large-text-navigation"
        let result = app.buttons["search." + slug]
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertTrue(result.label.contains(slug))
        XCTAssertGreaterThanOrEqual(result.frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(result.frame.maxX, app.frame.maxX)
        let identity = result.staticTexts[slug]
        revealSearchAnchor(identity, app: app)
        captureSearch("long-identity-AX5-" + name, app: app, elements: [field, result, identity])
        let language = result.staticTexts["TypeScript"]
        revealSearchAnchor(language, app: app)
        captureSearch("long-result-AX5-" + name, app: app, elements: [field, result, language])
        let summary = result.staticTexts.matching(NSPredicate(format: "label == %@", "Synthetic search presentation data for long repository names. This deliberately extended description checks readable wrapping and the existing two-line summary while opening the matching metadata preview.")).firstMatch
        revealSearchAnchor(summary, app: app, fullyVisible: true)
        XCTAssertGreaterThanOrEqual(summary.frame.minY, field.frame.maxY + 12)
        XCTAssertLessThanOrEqual(summary.frame.maxY, app.frame.maxY - 16)
        captureSearch("long-summary-AX5-" + name, app: app, elements: [field, result, summary])
        summary.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Project preview"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Long search result opened"].waitForExistence(timeout: 10))
        captureSearch("long-result-opened-AX5-" + name, app: app, elements: [app.staticTexts["Long search result opened"]])
    }
    private func checkKeyboardControl(_ element: XCUIElement, app: XCUIApplication, minimumTarget: Bool = false) {
        XCTAssertTrue(element.exists)
        let frame = element.frame
        XCTAssertFalse(frame.isEmpty)
        XCTAssertGreaterThanOrEqual(frame.minX, app.frame.minX)
        XCTAssertGreaterThanOrEqual(frame.minY, app.frame.minY)
        XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX)
        XCTAssertLessThanOrEqual(frame.maxY, app.keyboards.firstMatch.frame.minY)
        if minimumTarget {
            guard let pixels = XCUIScreen.main.screenshot().image.cgImage else {
                return XCTFail("Require the actual screen raster for target-size measurement.")
            }
            // The raster can retain portrait orientation metadata after rotation.
            let scale = CGFloat(max(pixels.width, pixels.height)) / max(app.frame.width, app.frame.height)
            let shortAxisScale = CGFloat(min(pixels.width, pixels.height)) / min(app.frame.width, app.frame.height)
            XCTAssertEqual(scale, shortAxisScale, accuracy: 0.001)
            // Accessibility bounds quantize the nominal target by up to one pixel.
            // Containment above stays strict; this allowance only measures target size.
            let minimumPixels = (44 * scale).rounded() - 1
            XCTAssertGreaterThanOrEqual((frame.width * scale).rounded(), minimumPixels)
            XCTAssertGreaterThanOrEqual((frame.height * scale).rounded(), minimumPixels)
        }
    }
    private func revealSearchAnchor(_ element: XCUIElement, app: XCUIApplication, fullyVisible: Bool = false) {
        let viewport = app.scrollViews.containing(.button, identifier: "lookup.open").firstMatch
        XCTAssertTrue(viewport.exists)
        let gutterX = app.buttons["lookup.open"].frame.minX - 8
        for _ in 0..<16 {
            let bounds = viewport.frame
            let top = bounds.minY + 4
            let bottom = min(bounds.maxY, app.frame.maxY - 16)
            let step = min(140, (bottom - top) / 2 - 8)
            XCTAssertGreaterThan(step, 0, "Pinned search chrome must leave a content viewport.")
            let frame = element.exists ? element.frame : .zero
            if !frame.isEmpty {
                let visible = fullyVisible
                    ? frame.minY >= top && frame.maxY <= bottom
                    : frame.midY > top && frame.midY < bottom
                if visible { return }
            }
            let delta = frame.isEmpty ? -step : max(-step, min(step, (top + bottom) / 2 - frame.midY))
            // Start in the content gutter so the drag belongs to the results scroll view.
            let start = viewport.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: gutterX - bounds.minX, dy: (top + bottom) / 2 - bounds.minY))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: delta)), withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTFail("Search result anchor is unreachable: \(element.debugDescription)")
    }
    private func captureSearch(_ name: String, app: XCUIApplication, elements: [XCUIElement]) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name; picture.lifetime = .keepAlways; add(picture)
        let geometry = XCTAttachment(string: "app=\(app.frame)\n" + elements.map { "\($0.identifier): \($0.label), frame=\($0.frame)" }.joined(separator: "\n"))
        geometry.name = name + "-frames"; geometry.lifetime = .keepAlways; add(geometry)
    }
}

@MainActor final class RepositorySearchLiveUITests: XCTestCase {
    func testStagingSearchOpensRepositoryPreview() throws {
        guard ProcessInfo.processInfo.environment["GITTOK_VERIFY_STAGING"] == "1" else {
            throw XCTSkip("Set GITTOK_VERIFY_STAGING=1 to exercise the app's configured staging deployment.")
        }
        continueAfterFailure = false
        let slug = "taniarascia/mvc"
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.staging." + UUID().uuidString
        app.launchForReturningUser()
        let search = app.buttons["search.open"]
        XCTAssertTrue(search.waitForExistence(timeout: 20))
        search.tap()
        let input = app.textFields["feed.search"]
        input.tap()
        input.typeText(slug + "\n")
        let match = app.buttons["search." + slug]
        XCTAssertTrue(match.waitForExistence(timeout: 60))
        match.tap()
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 60))
        XCTAssertTrue(app.buttons["save." + slug].exists)
        let screen = XCTAttachment(screenshot: app.screenshot())
        screen.name = "GitTok staging repository preview"
        screen.lifetime = .keepAlways
        add(screen)
    }

    func testRealPublicMetadataSearchOutsideDiscover() throws {
        guard ProcessInfo.processInfo.environment["GITTOK_LIVE_SEARCH"] == "1" else { throw XCTSkip("Opt-in live metadata search; no walkthrough generation") }
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = ProcessInfo.processInfo.environment["GITTOK_LIVE_SEARCH_BASE_URL"] ?? "http://127.0.0.1:18082"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.live-search.\(UUID().uuidString)"
        app.launchForReturningUser()
        XCTAssertTrue(app.buttons["search.open"].waitForExistence(timeout: 15)); app.buttons["search.open"].tap()
        let input = app.textFields["feed.search"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("excalidraw\n")
        XCTAssertTrue(app.buttons["search.excalidraw/excalidraw"].waitForExistence(timeout: 25))
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "actual-github-search-excalidraw"; attachment.lifetime = .keepAlways; add(attachment)
        app.buttons["search.clear"].tap()
        input.tap(); input.typeText("pocketbase/pocketbase\n")
        XCTAssertTrue(app.buttons["search.pocketbase/pocketbase"].waitForExistence(timeout: 25))
        let exact = XCTAttachment(screenshot: app.screenshot()); exact.name = "actual-github-search-exact-repository"; exact.lifetime = .keepAlways; add(exact)
        // Do not open either preview: this acceptance run exercises metadata only.
    }
}
