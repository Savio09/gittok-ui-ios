import XCTest

@MainActor final class SourceOverviewAccessibilityUITests: XCTestCase {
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
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.source-overview.\(UUID().uuidString)"
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", large ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        app.launchForReturningUser()
        XCTAssertTrue(app.buttons["search.open"].waitForExistence(timeout: 10))
        return app
    }
    private func reach(_ element: XCUIElement, in app: XCUIApplication, discover: Bool, towardStart: Bool = false, preview: Bool = false) {
        for _ in 0..<24 {
            let top = preview ? app.navigationBars.firstMatch.frame.maxY + 8 : (discover ? app.buttons["filter.All"].frame.maxY : app.buttons["search.open"].frame.maxY) + 8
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

    func testSourceListArtworkGrowsWithoutOverlappingAdjacentContentAtLargestTextSize() {
        XCUIDevice.shared.orientation = .portrait
        var normalSlotHeight: CGFloat = 0
        var normalArtworkHeight: CGFloat = 0
        for large in [false, true] {
            let app = application(mode: "/p2-library", large: large)
            defer { app.terminate() }
            let size = large ? "AX5" : "normal"
            let metadata = app.staticTexts["repo.metadata.example/library"]
            let bookmark = app.buttons["save.example/library"]
            let artwork = app.buttons["repo.example/library"]
            let title = app.buttons.matching(NSPredicate(format: "label == %@", "library")).firstMatch

            // Reach adjacent small elements, never the entire artwork: its
            // corrected AX5 height is allowed to exceed the available viewport.
            reach(metadata, in: app, discover: true)
            XCTAssertEqual(metadata.label, "LIBRARY")
            XCTAssertTrue(artwork.exists)
            capture("source-list-\(size)-top", app: app, elements: [metadata, bookmark, artwork, title])
            let topGap = artwork.frame.minY - metadata.frame.maxY

            reach(title, in: app, discover: true)
            capture("source-list-\(size)-bottom", app: app, elements: [metadata, bookmark, artwork, title])
            let bottomGap = title.frame.minY - artwork.frame.maxY
            // Adjacent layout anchors measure allocated space. The artwork's
            // accessibility frame alone may include overflowing descendants.
            let slotHeight = title.frame.minY - bookmark.frame.maxY
            let artworkHeight = artwork.frame.height

            if large {
                XCTAssertGreaterThan(slotHeight, normalSlotHeight + 40,
                                     "AX5 source content needs more allocated space than the fixed 205pt panel")
                XCTAssertGreaterThan(artworkHeight, normalArtworkHeight,
                                     "Source artwork must grow with its text")
            } else {
                normalSlotHeight = slotHeight
                normalArtworkHeight = artworkHeight
                XCTAssertEqual(artworkHeight, 205, accuracy: 2,
                               "Keep the normal Folio source panel height")
            }
            XCTAssertGreaterThanOrEqual(topGap, -1, "Source artwork must start below card metadata")
            XCTAssertGreaterThanOrEqual(bottomGap, -1, "Source artwork must end before the following repository title")
            // Review both screenshots for header/footer containment in the tint;
            // the enclosing button does not reliably expose those text children.
        }
    }

    func testMetadataPreviewGrowsAndKeepsHeaderAndFooterBetweenItsNeighborsAtLargestTextSize() {
        XCUIDevice.shared.orientation = .portrait
        var normalSlotHeight: CGFloat = 0
        var normalHeaderHeight: CGFloat = 0
        for large in [false, true] {
            let app = application(mode: "/p2-frontend", large: large)
            defer { app.terminate() }
            let size = large ? "AX5" : "normal"
            // Use the small reader action; the feed artwork need not fit onscreen.
            let open = app.buttons["preview.open.owner/project"]
            reach(open, in: app, discover: true)
            tap(open)
            XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.navigationBars.firstMatch.exists)

            // The canonical frontend's first page contains repository metadata,
            // not file sources. These text elements are outside a button here.
            let header = app.staticTexts["REPOSITORY METADATA"]
            let footer = app.staticTexts["preview.byline"]
            XCTAssertTrue(footer.label.contains("owner"))
            let segment = app.buttons["Preview segment 1 of 4"]
            let attribution = app.staticTexts["preview.attribution"]
            let title = app.staticTexts["preview.title"]
            XCTAssertTrue(header.exists)
            XCTAssertTrue(footer.exists)
            XCTAssertTrue(segment.exists)
            XCTAssertEqual(attribution.label, "01 / REPOSITORY DESCRIPTION")

            capture("metadata-preview-\(size)-initial", app: app, elements: [segment, header, footer, attribution, title])
            reach(header, in: app, discover: false, preview: true)
            capture("metadata-preview-\(size)-top", app: app, elements: [segment, header, footer, attribution, title])
            let topGap = header.frame.minY - segment.frame.maxY
            let headerHeight = header.frame.height

            reach(footer, in: app, discover: false, preview: true)
            capture("metadata-preview-\(size)-bottom", app: app, elements: [segment, header, footer, attribution, title])
            let bottomGap = attribution.frame.minY - footer.frame.maxY
            // Both anchors belong to the nonlazy PreviewPlayer stack; their
            // distance is independent of the scroll offset used for this capture.
            let slotHeight = attribution.frame.minY - segment.frame.maxY
            if large {
                XCTAssertGreaterThan(slotHeight, normalSlotHeight + 40,
                                     "AX5 metadata needs a taller SourceOverview layout slot")
                XCTAssertGreaterThan(headerHeight, normalHeaderHeight * 1.5,
                                     "The small source header must scale with Dynamic Type")
            } else {
                normalSlotHeight = slotHeight
                normalHeaderHeight = headerHeight
            }
            XCTAssertGreaterThanOrEqual(topGap, 0, "The metadata header must follow the segment controls")
            XCTAssertGreaterThanOrEqual(bottomGap, 0, "The metadata footer must precede attribution and title")
            XCTAssertEqual(app.staticTexts["preview.source-mode"].label,
                           "Repository metadata does not verify implementation or runtime behavior.")
        }
    }
}
