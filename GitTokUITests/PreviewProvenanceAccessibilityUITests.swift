import XCTest

@MainActor final class PreviewProvenanceAccessibilityUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        // These journeys measure complete normal and accessibility-size layouts.
        executionTimeAllowance = 180
    }
    override func tearDownWithError() throws {
        // XCTest assertion aborts need not unwind Swift defer blocks.
        XCUIApplication().terminate()
        XCUIDevice.shared.orientation = .portrait
        try super.tearDownWithError()
    }
    private func reach(_ element: XCUIElement, in app: XCUIApplication, discover: Bool, towardStart: Bool = false, preview: Bool = false) {
        for _ in 0..<24 {
            let top = preview ? app.navigationBars.firstMatch.frame.maxY + 8 : (discover ? app.buttons["filter.All"].frame.maxY : app.buttons["search.open"].frame.maxY) + 8
            let bottom = app.tabBars.firstMatch.frame.minY - 8
            let frame = element.exists ? element.frame : nil
            if let frame, frame.minY >= top && frame.maxY <= bottom && element.isHittable { return }
            // Center the element with a bounded displacement; a fixed step can
            // oscillate across a short landscape viewport or move a clipped edge away.
            let step = min(140, (bottom - top) / 2 - 8)
            XCTAssertGreaterThan(step, 0, "Fixed chrome must leave a scrollable viewport")
            let delta: CGFloat
            if let frame { delta = max(-step, min(step, (top + bottom) / 2 - frame.midY)) }
            else { delta = towardStart ? step : -step }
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
            let appFrame = app.frame
            guard (screenshot.image.size.width > screenshot.image.size.height) == (appFrame.width > appFrame.height) else { return false }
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

    private func open(mode: String, slug: String, large: Bool, walkthrough: Bool = false) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        if walkthrough {
            app.configureWalkthroughFixture(mode)
            app.launchEnvironment["GITTOK_NARRATION_DRIVER"] = "manual"
        } else {
            app.launchEnvironment["GITTOK_BASE_URL"] = "http://127.0.0.1:18580/gittok/" + mode
            app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.preview-provenance.\(UUID().uuidString)"
        }
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", large ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        app.launchForReturningUser()
        XCTAssertTrue(app.buttons["search.open"].waitForExistence(timeout: 10))
        let reader = app.buttons["preview.open.\(slug)"]
        reach(reader, in: app, discover: true)
        tap(reader)
        let ready = app.staticTexts[mode == "visual-walkthrough" ? "storyboard.caption" : (mode == "walkthrough" ? "preview.story" : "preview.title")]
        XCTAssertTrue(ready.waitForExistence(timeout: 10))
        return app
    }

    private func checkGrowth(_ current: [String: CGSize], baseline: [String: CGSize], singleLine: Set<String>) {
        for key in current.keys.sorted() {
            guard let normal = baseline[key], let large = current[key] else {
                XCTFail("Missing normal/AX5 measurement for \(key)"); return
            }
            XCTAssertGreaterThan(large.height, normal.height * 1.5, "\(key) must grow at AX5")
            if singleLine.contains(key) {
                XCTAssertGreaterThan(large.width, normal.width * 1.5,
                                     "\(key) must show wider glyphs, not only more wrapped lines")
            }
        }
    }

    func testStoryboardControlsAdaptAndNarrationTitlesRemainReadable() {
        for large in [false, true] {
            let app = open(mode: "visual-walkthrough", slug: "example/row-report", large: large, walkthrough: true)
            defer { app.terminate() }
            let size = large ? "AX5" : "normal"
            let previous = app.buttons["preview.previous"], play = app.buttons["preview.play"], next = app.buttons["preview.next"]
            let position = app.staticTexts["preview.position"]
            XCTAssertEqual(position.label, "1 / 6")
            XCTAssertFalse(previous.isEnabled)
            XCTAssertTrue(next.isEnabled)
            XCTAssertEqual(play.label, "Play narration")
            reach(play, in: app, discover: false, preview: true)
            capture("storyboard-controls-play-\(size)", app: app, elements: [previous, play, next, position])
            XCTAssertGreaterThanOrEqual(play.frame.minX, app.frame.minX)
            XCTAssertLessThanOrEqual(play.frame.maxX, app.frame.maxX)
            if large {
                XCTAssertGreaterThanOrEqual(play.frame.minY, previous.frame.maxY - 1,
                                           "AX narration must receive a separate row after Previous")
                XCTAssertGreaterThanOrEqual(next.frame.minY, play.frame.maxY - 1,
                                           "AX Next must follow the narration row")
                tap(play)
                let playing = expectation(for: NSPredicate(format: "label == %@", "Pause narration"), evaluatedWith: play)
                wait(for: [playing], timeout: 3)
                reach(play, in: app, discover: false, preview: true)
                capture("storyboard-controls-pause-AX5", app: app, elements: [previous, play, next, position])
                tap(play)
                let paused = expectation(for: NSPredicate(format: "label == %@", "Resume narration"), evaluatedWith: play)
                wait(for: [paused], timeout: 3)
                reach(play, in: app, discover: false, preview: true)
                capture("storyboard-controls-resume-AX5", app: app, elements: [previous, play, next, position])
                XCTAssertEqual(position.label, "1 / 6")
            } else {
                XCTAssertLessThanOrEqual(previous.frame.maxX, play.frame.minX + 1)
                XCTAssertLessThanOrEqual(play.frame.maxX, next.frame.minX + 1)
                XCTAssertLessThan(max(previous.frame.minY, max(play.frame.minY, next.frame.minY)),
                                  min(previous.frame.maxY, min(play.frame.maxY, next.frame.maxY)))
            }
        }
    }

    func testAX5StoryboardNavigationReplayAndEvidencePreserveState() {
        let app = open(mode: "visual-walkthrough", slug: "example/row-report", large: true, walkthrough: true)
        defer { app.terminate() }
        let previous = app.buttons["preview.previous"], play = app.buttons["preview.play"], next = app.buttons["preview.next"]
        let position = app.staticTexts["preview.position"], title = app.staticTexts["preview.title"]
        XCTAssertEqual(position.label, "1 / 6")
        XCTAssertFalse(previous.isEnabled)
        reach(next, in: app, discover: false, preview: true)
        tap(next)
        XCTAssertEqual(position.label, "2 / 6")
        XCTAssertEqual(title.label, "One useful path")
        XCTAssertEqual(play.label, "Play narration")
        reach(previous, in: app, discover: false, towardStart: true, preview: true)
        tap(previous)
        XCTAssertEqual(position.label, "1 / 6")
        XCTAssertEqual(title.label, "The idea")
        XCTAssertFalse(previous.isEnabled)
        let replay = app.buttons["preview.replay"]
        reach(replay, in: app, discover: false, preview: true)
        capture("storyboard-controls-replay-AX5", app: app, elements: [replay, position, play, next])
        tap(replay)
        let playing = expectation(for: NSPredicate(format: "label == %@", "Pause narration"), evaluatedWith: play)
        wait(for: [playing], timeout: 3)
        XCTAssertEqual(position.label, "1 / 6")
        let source = app.buttons["preview.sources"]
        reach(source, in: app, discover: false, towardStart: true, preview: true)
        tap(source)
        let evidence = app.staticTexts["Evidence, not guesswork."]
        XCTAssertTrue(evidence.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not executed"].exists)
        capture("storyboard-controls-evidence-AX5", app: app, elements: [evidence, app.buttons["Close dialog"]])
        tap(app.buttons["Close dialog"])
        XCTAssertTrue(app.staticTexts["storyboard.caption"].waitForExistence(timeout: 10))
        XCTAssertEqual(position.label, "1 / 6")
        XCTAssertEqual(play.label, "Resume narration")
    }

    func testSourceAttributionScalesBeforeItsTitle() {
        attribution(mode: "p2-library", slug: "example/library", text: "01 / SOURCE STORY", position: "1 / 2", metadata: false)
    }
    func testMetadataAttributionScalesAndRetainsItsQualification() {
        attribution(mode: "p2-frontend", slug: "owner/project", text: "01 / REPOSITORY DESCRIPTION", position: "1 / 4", metadata: true)
    }
    private func attribution(mode: String, slug: String, text: String, position: String, metadata: Bool) {
        var normal: [String: CGSize] = [:]
        for large in [false, true] {
            let app = open(mode: mode, slug: slug, large: large)
            defer { app.terminate() }
            let size = large ? "AX5" : "normal"
            let label = app.staticTexts["preview.attribution"], title = app.staticTexts["preview.title"]
            XCTAssertEqual(label.label, text)
            XCTAssertEqual(app.staticTexts["preview.position"].label, position)
            reach(label, in: app, discover: false, preview: true)
            capture("\(mode)-attribution-\(size)", app: app, elements: [label, title])
            let measured = ["attribution": label.frame.size]
            XCTAssertLessThanOrEqual(label.frame.maxY, title.frame.minY + 1)
            let sourceMode = app.staticTexts["preview.source-mode"]
            XCTAssertEqual(sourceMode.label, metadata
                           ? "Repository metadata does not verify implementation or runtime behavior."
                           : "Source context · Execution unknown")
            reach(sourceMode, in: app, discover: false, preview: true)
            capture("\(mode)-qualification-\(size)", app: app, elements: [sourceMode, app.buttons["preview.next"]])
            XCTAssertLessThanOrEqual(sourceMode.frame.maxY, app.buttons["preview.next"].frame.minY + 1)
            if large { checkGrowth(measured, baseline: normal, singleLine: metadata ? [] : ["attribution"]) }
            else { normal = measured }
        }
    }

    func testLegacyWalkthroughHeaderScalesBeforeReadableBody() {
        var normal: [String: CGSize] = [:]
        for large in [false, true] {
            let app = open(mode: "walkthrough", slug: "example/row-report", large: large, walkthrough: true)
            defer { app.terminate() }
            let size = large ? "AX5" : "normal"
            let header = app.staticTexts["SOURCE WALKTHROUGH"]
            let body = app.staticTexts["preview.story"]
            let attribution = app.staticTexts["preview.attribution"], title = app.staticTexts["preview.title"]
            XCTAssertEqual(body.label, "This test project turns incoming rows into a report.")
            XCTAssertEqual(app.staticTexts["preview.position"].label, "1 / 2")
            XCTAssertFalse(app.buttons["preview.play"].exists)
            reach(header, in: app, discover: false, preview: true)
            capture("legacy-header-\(size)", app: app, elements: [header, body])
            let measured = ["legacy header": header.frame.size]
            XCTAssertLessThanOrEqual(header.frame.maxY, body.frame.minY + 1)
            // The body may exceed a viewport at AX5. Reach the small next label,
            // not the body or whole scene, and inspect both captured regions.
            reach(attribution, in: app, discover: false, preview: true)
            capture("legacy-body-bottom-\(size)", app: app, elements: [body, attribution, title])
            XCTAssertLessThanOrEqual(body.frame.maxY, attribution.frame.minY + 1)
            XCTAssertLessThanOrEqual(attribution.frame.maxY, title.frame.minY + 1)
            if large { checkGrowth(measured, baseline: normal, singleLine: ["legacy header"]) }
            else { normal = measured }
        }
    }

    func testConceptKindAndStoryboardProvenanceScale() {
        visual(kind: "concept", beat: 1, title: "Rows become a report", label: "THE IDEA", bodyAnchor: "Rows of data")
    }
    func testTerminalKindScalesAndSourceExampleRemainsReadable() {
        visual(kind: "terminal", beat: 2, title: "Provide rows", label: "COMMAND / RESULT", bodyAnchor: "rows := []Row{{Value: 2}, {Value: 3}}")
    }
    func testFlowKindScalesAboveItsSteps() {
        visual(kind: "flow", beat: 3, title: "Follow the rows", label: "FOLLOW THE PATH", bodyAnchor: "Aggregate")
    }
    func testComparisonLabelsScaleAboveInputAndResult() {
        visual(kind: "comparison", beat: 4, title: "From input to report", label: "INPUT → RESULT", bodyAnchor: "Total: 5")
    }
    func testSourceKindScalesAndOriginalExcerptRemainsReadable() {
        visual(kind: "source", beat: 5, title: "report.go", label: "IN THE SOURCE", bodyAnchor: "\ttotals := aggregate(rows)")
    }
    private func visual(kind: String, beat: Int, title expectedTitle: String, label expectedLabel: String, bodyAnchor: String) {
        var normal: [String: CGSize] = [:]
        for large in [false, true] {
            let app = open(mode: "visual-walkthrough", slug: "example/row-report", large: large, walkthrough: true)
            defer { app.terminate() }
            let size = large ? "AX5" : "normal"
            XCTAssertTrue(app.staticTexts["Manual narration test driver · no speech audio"].exists)
            let target = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Walkthrough beat \(beat) of 6:")).firstMatch
            reach(target, in: app, discover: false, towardStart: true, preview: true)
            if beat != 1 { tap(target) }
            XCTAssertTrue(target.isSelected)
            XCTAssertEqual(app.staticTexts["preview.position"].label, "\(beat) / 6")
            XCTAssertEqual(app.buttons["preview.play"].label, "Play narration")
            let title = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@", "storyboard.visual.\(kind)", expectedTitle)).firstMatch
            XCTAssertEqual(title.label, expectedTitle)
            let kindLabel = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@", "storyboard.visual.\(kind)", expectedLabel)).firstMatch
            let header = app.staticTexts["SOURCE WALKTHROUGH"], scene = app.staticTexts["preview.title"]
            var measured: [String: CGSize] = [:]
            if kind == "concept" {
                reach(header, in: app, discover: false, preview: true)
                capture("storyboard-header-\(size)", app: app, elements: [scene, header, kindLabel])
                XCTAssertFalse(scene.frame.insetBy(dx: 1, dy: 1).intersects(header.frame.insetBy(dx: 1, dy: 1)))
                if large { XCTAssertGreaterThanOrEqual(header.frame.minY, scene.frame.maxY - 1, "AX5 provenance must follow the scene title at full width") }
                measured["storyboard header"] = header.frame.size
            }
            reach(kindLabel, in: app, discover: false, preview: true)
            capture("\(kind)-label-\(size)", app: app, elements: [kindLabel, title])
            XCTAssertEqual(kindLabel.label, expectedLabel)
            XCTAssertLessThanOrEqual(kindLabel.frame.maxY, title.frame.minY + 1)
            measured["kind"] = kindLabel.frame.size

            // Touch no playback controls. Paused visuals show their complete
            // source text; no native voice, callback, cue, or network provider.
            if kind == "comparison" {
                for text in ["INPUT", "RESULT"] {
                    let role = app.staticTexts[text]
                    let value = app.staticTexts[text == "INPUT" ? "Rows: 2, 3" : "Total: 5"]
                    reach(role, in: app, discover: false, preview: true)
                    capture("comparison-\(text)-\(size)", app: app, elements: [role, value])
                    XCTAssertLessThanOrEqual(role.frame.maxY, value.frame.minY + 1)
                    measured[text] = role.frame.size
                }
            } else {
                let anchor = app.staticTexts.matching(NSPredicate(format: "label == %@", bodyAnchor)).firstMatch
                reach(anchor, in: app, discover: false, preview: true)
                capture("\(kind)-body-\(size)", app: app, elements: [anchor, title])
                XCTAssertEqual(anchor.label, bodyAnchor)
            }
            if kind == "source" {
                for line in ["func Summarize(rows []Row) Report {", "\ttotals := aggregate(rows)", "\treturn Report{Totals: totals}", "}"] {
                    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", line)).firstMatch.exists,
                                  "Keep the original source excerpt: \(line)")
                }
            }
            let footerText = kind == "source" ? "Original source excerpt · not executed" : "Illustrated from source · not executed"
            let footer = app.staticTexts[footerText], caption = app.staticTexts["storyboard.caption"]
            reach(footer, in: app, discover: false, preview: true)
            capture("\(kind)-footer-\(size)", app: app, elements: [footer, caption])
            XCTAssertEqual(footer.label, footerText)
            XCTAssertFalse(caption.label.isEmpty)
            XCTAssertLessThanOrEqual(footer.frame.maxY, caption.frame.minY + 1)
            let sourceMode = app.staticTexts["preview.source-mode"]
            XCTAssertEqual(sourceMode.label, "Source only · Not executed")
            if kind == "concept" {
                let sources = app.buttons["preview.sources"], next = app.buttons["preview.next"]
                reach(sourceMode, in: app, discover: false, preview: true)
                capture("storyboard-provenance-\(size)", app: app, elements: [sources, sourceMode, caption, next])
                XCTAssertFalse(sources.frame.insetBy(dx: 1, dy: 1).intersects(sourceMode.frame.insetBy(dx: 1, dy: 1)))
                if large { XCTAssertGreaterThanOrEqual(sourceMode.frame.minY, sources.frame.maxY - 1, "AX5 qualification must follow the source action at full width") }
                XCTAssertLessThanOrEqual(caption.frame.maxY, sourceMode.frame.minY + 1)
                measured["storyboard provenance"] = sourceMode.frame.size
                reach(next, in: app, discover: false, preview: true)
                XCTAssertTrue(next.isEnabled)
                XCTAssertFalse(app.buttons["preview.previous"].isEnabled)
            }
            if large {
                let singleLine: Set<String> = kind == "comparison" ? ["INPUT", "RESULT"] : (kind == "concept" ? ["kind"] : [])
                checkGrowth(measured, baseline: normal, singleLine: singleLine)
            } else { normal = measured }
        }
    }
}
