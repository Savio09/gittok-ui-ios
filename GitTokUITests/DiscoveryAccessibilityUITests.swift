import XCTest

@MainActor final class DiscoveryAccessibilityUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }
    override func tearDownWithError() throws {
        // XCTest assertion aborts need not unwind Swift defer blocks.
        XCUIApplication().terminate()
        XCUIDevice.shared.orientation = .portrait
        try super.tearDownWithError()
    }
    private func application(mode: String = "", large: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://127.0.0.1:18580/gittok" + mode
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.discovery-accessibility.\(UUID().uuidString)"
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", large ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        app.launchForReturningUser()
        XCTAssertTrue(app.buttons["search.open"].waitForExistence(timeout: 10))
        return app
    }
    private func reach(_ element: XCUIElement, in app: XCUIApplication, discover: Bool, towardStart: Bool = false) {
        for _ in 0..<24 {
            let top = (discover ? app.buttons["filter.All"].frame.maxY : app.buttons["search.open"].frame.maxY) + 8
            let bottom = app.tabBars.firstMatch.frame.minY - 8
            if element.exists && element.frame.minY >= top && element.frame.maxY <= bottom && element.isHittable { return }
            // Center the element with a bounded displacement; a fixed step can
            // oscillate across a short landscape viewport or move a clipped edge away.
            let step = min(140, (bottom - top) / 2 - 8)
            XCTAssertGreaterThan(step, 0, "Fixed chrome must leave a scrollable viewport")
            let delta: CGFloat = element.exists
                ? max(-step, min(step, (top + bottom) / 2 - element.frame.midY))
                : (towardStart ? step : -step)
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: (top + bottom) / 2))
            // End inside the viewport and hold before release to avoid inertial
            // overshoot past a small control in landscape.
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: delta)), withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTFail("Control is not wholly reachable between fixed chrome: \(element.debugDescription)")
    }
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.isHittable)
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
    private func capture(_ name: String, app: XCUIApplication, elements: [XCUIElement]) {
        var previous: Data?
        var unchangedSince = Date()
        var stable: XCUIScreenshot?
        let settled = expectation(for: NSPredicate { _, _ in
            let screenshot = XCUIScreen.main.screenshot(), bytes = screenshot.pngRepresentation
            guard (screenshot.image.size.width > screenshot.image.size.height) == (app.frame.width > app.frame.height) else { return false }
            if previous != bytes { previous = bytes; unchangedSince = Date(); return false }
            guard Date().timeIntervalSince(unchangedSince) >= 0.4 else { return false }
            stable = screenshot; return true
        }, evaluatedWith: app)
        wait(for: [settled], timeout: 8)
        let picture = XCTAttachment(screenshot: stable ?? XCUIScreen.main.screenshot())
        picture.name = name; picture.lifetime = .keepAlways; add(picture)
        let frames = XCTAttachment(string: elements.map { "\($0.identifier): \($0.label) frame=\($0.frame)" }.joined(separator: "\n"))
        frames.name = name + "-frames"; frames.lifetime = .keepAlways; add(frames)
    }
    func testRepositoryOwnerAndKindGrowAtLargestTextSize() {
        XCUIDevice.shared.orientation = .portrait
        var baseline: [CGRect] = []
        for large in [false, true] {
            let app = application(mode: "/p2-library", large: large)
            let owner = app.staticTexts["repo.owner.example/library"]
            let metadata = app.staticTexts["repo.metadata.example/library"]
            XCTAssertTrue(metadata.waitForExistence(timeout: 10))
            var frames: [CGRect] = []
            for (index, element) in [owner, metadata].enumerated() {
                reach(element, in: app, discover: true)
                XCTAssertEqual(element.label, index == 0 ? "example" : "LIBRARY")
                frames.append(element.frame)
                if large {
                    // Width growth of these short labels distinguishes scaling from wrapping.
                    XCTAssertGreaterThan(element.frame.width, baseline[index].width * 1.5)
                    XCTAssertGreaterThan(element.frame.height, baseline[index].height * 1.5)
                }
                capture("discover-\(large ? "AX5" : "normal")-\(index)", app: app, elements: [element])
            }
            if !large { baseline = frames }
            app.terminate()
        }
    }
    private func savedJourney(large: Bool, landscape: Bool) {
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = application(large: large)
        defer { app.terminate() }
        if landscape {
            XCUIDevice.shared.orientation = .landscapeLeft
            let settled = expectation(for: NSPredicate { _, _ in app.frame.width > app.frame.height }, evaluatedWith: app)
            wait(for: [settled], timeout: 5)
        }
        let size = large ? "AX5" : "normal", orientation = landscape ? "landscape" : "portrait"
        let searchY = app.buttons["search.open"].frame.minY
        let bookmark = app.buttons["save.cli/cli"]
        let source = app.buttons["sources.cli/cli"]
        reach(source, in: app, discover: true)
        XCTAssertTrue(source.isHittable)
        let preview = app.buttons["preview.open.cli/cli"]
        reach(preview, in: app, discover: true)
        XCTAssertTrue(preview.isHittable)
        capture("discover-actions-\(size)-\(orientation)", app: app, elements: [source, preview])
        reach(bookmark, in: app, discover: true, towardStart: true)
        XCTAssertEqual(app.buttons["search.open"].frame.minY, searchY, accuracy: 2)
        XCTAssertEqual(bookmark.value as? String, "Not saved")
        tap(bookmark)
        XCTAssertEqual(bookmark.value as? String, "Saved")
        let savedTab = app.tabBars.buttons["Saved"]; tap(savedTab)
        let selected = expectation(for: NSPredicate { _, _ in savedTab.isSelected }, evaluatedWith: savedTab)
        wait(for: [selected], timeout: 5)
        let row = app.buttons["saved.cli/cli"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        reach(bookmark, in: app, discover: false)
        XCTAssertTrue(row.label.contains("cli"))
        XCTAssertEqual(bookmark.value as? String, "Saved")
        capture("saved-row-\(size)-\(orientation)", app: app, elements: [row, bookmark])
        tap(bookmark)
        XCTAssertTrue(app.staticTexts["No saved projects yet"].waitForExistence(timeout: 5))
        XCTAssertFalse(row.exists)
        let explore = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Explore projects")).firstMatch
        reach(explore, in: app, discover: false)
        capture("saved-empty-\(size)-\(orientation)", app: app, elements: [explore])
        tap(explore)
        XCTAssertTrue(app.tabBars.buttons["Discover"].isSelected)
        reach(bookmark, in: app, discover: true, towardStart: true)
        XCTAssertEqual(bookmark.value as? String, "Not saved")
    }
    func testNormalTextSaveAndRemoveInPortrait() { savedJourney(large: false, landscape: false) }
    func testLargestTextSaveAndRemoveInPortrait() { savedJourney(large: true, landscape: false) }
    func testLargestTextSaveAndRemoveInLandscape() {
        executionTimeAllowance = 180
        savedJourney(large: true, landscape: true)
    }
}
