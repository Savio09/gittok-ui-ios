import XCTest

/// Explicit HTTP fixture and manual narration events test the UI contract, not audible speech.
@MainActor final class StoryboardUITests: XCTestCase {
    private let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")

    private func restoreReduceMotion(_ original: String) throws {
        XCUIApplication().terminate()
        var restorationError: Error?
        do {
            // A suspended Settings process can disappear between finding the
            // switch and reading its value. Restore in a fresh session.
            settings.launch()
            let toggle = try reduceMotionSwitch()
            try setReduceMotion(toggle, value: original)
            motionCapture("reduce-motion-restored-\(original)", app: settings, elements: [toggle])
        } catch {
            motionCapture("reduce-motion-restore-failed", app: settings, elements: [])
            restorationError = error
        }
        settings.terminate()
        XCUIDevice.shared.orientation = .portrait
        if let restorationError { throw restorationError }
    }

    // These two cases exercise the actual system setting, not an injected SwiftUI environment.
    func testSystemReduceMotionOffKeepsCueDrivenTerminal() throws {
        try systemReduceMotionTerminal(enabled: false)
    }
    func testSystemReduceMotionOnKeepsTerminalReadable() throws {
        try systemReduceMotionTerminal(enabled: true)
    }

    private func reduceMotionSwitch() throws -> XCUIElement {
        let toggle = settings.switches["Reduce Motion"]
        if toggle.exists { return toggle }
        for name in ["Accessibility", "Motion"] {
            let row = settings.staticTexts.matching(NSPredicate(format: "label == %@", name)).firstMatch
            try motionReach(row, in: settings, systemSettings: true)
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        guard toggle.waitForExistence(timeout: 3) else {
            motionCapture("reduce-motion-switch-missing", app: settings, elements: [])
            throw NSError(domain: "ReduceMotionSettingsSetup", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Settings Accessibility → Motion did not expose Reduce Motion"])
        }
        return toggle
    }
    private func setReduceMotion(_ toggle: XCUIElement, value: String) throws {
        try motionReach(toggle, in: settings, systemSettings: true)
        if toggle.value as? String != value {
            // Settings exposes a row-sized named switch containing the actual thumb control.
            let control = toggle.switches.firstMatch
            guard control.exists else {
                motionCapture("reduce-motion-control-missing", app: settings, elements: [toggle])
                throw NSError(domain: "ReduceMotionSettingsSetup", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "Named Reduce Motion row has no nested switch"])
            }
            try motionReach(control, in: settings, systemSettings: true)
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: toggle)
        guard XCTWaiter.wait(for: [changed], timeout: 3) == .completed else {
            motionCapture("reduce-motion-value-change-failed", app: settings, elements: [toggle])
            throw NSError(domain: "ReduceMotionSettingsSetup", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Actual Reduce Motion switch did not reach \(value)"])
        }
    }
    private func motionReach(_ element: XCUIElement, in app: XCUIApplication, systemSettings: Bool = false) throws {
        for _ in 0..<(systemSettings ? 8 : 16) {
            let top = app.navigationBars.firstMatch.frame.maxY + 8
            let bottom = systemSettings ? app.frame.maxY - 40 : app.tabBars.firstMatch.frame.minY - 8
            if element.exists && element.frame.minY >= top && element.frame.maxY <= bottom && element.isHittable { return }
            let step = min(140, (bottom - top) / 2 - 8)
            guard step > 0 else { break }
            let delta = element.exists ? max(-step, min(step, (top + bottom) / 2 - element.frame.midY)) : -step
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: (top + bottom) / 2))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: delta)),
                        withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        motionCapture("reduce-motion-unreachable", app: app, elements: [])
        throw NSError(domain: "ReduceMotionReach", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Element not wholly reachable: \(element.debugDescription)"])
    }
    private func motionCapture(_ name: String, app: XCUIApplication, elements: [XCUIElement]) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name; picture.lifetime = .keepAlways; add(picture)
        let values = elements.map { "\($0.identifier): \($0.label); value=\(String(describing: $0.value)); frame=\($0.frame)" }.joined(separator: "\n")
        let hierarchy = XCTAttachment(string: values + "\n" + app.debugDescription)
        hierarchy.name = name + "-values-hierarchy"; hierarchy.lifetime = .keepAlways; add(hierarchy)
    }

    private func systemReduceMotionTerminal(enabled: Bool) throws {
        executionTimeAllowance = 180
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        settings.launch()
        let toggle = try reduceMotionSwitch()
        let original = try XCTUnwrap(toggle.value as? String)
        XCTAssertTrue(["0", "1"].contains(original), "Require a verified actual switch value")
        // XCTest's MainActor teardown block runs even after an app assertion aborts.
        addTeardownBlock { @MainActor [self] in try restoreReduceMotion(original) }
        motionCapture("reduce-motion-original-\(enabled)", app: settings, elements: [toggle])
        try setReduceMotion(toggle, value: enabled ? "1" : "0")
        motionCapture("reduce-motion-requested-\(enabled)", app: settings, elements: [toggle])
        settings.terminate()

        let app = XCUIApplication()
        app.configureWalkthroughFixture("visual-walkthrough")
        app.launchEnvironment["GITTOK_NARRATION_DRIVER"] = "manual"
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launchForReturningUser(); open(app)
        let next = app.buttons["preview.next"], previous = app.buttons["preview.previous"]
        let play = app.buttons["preview.play"], position = app.staticTexts["preview.position"]
        try motionReach(next, in: app); next.tap()
        XCTAssertEqual(position.label, "2 / 6")
        XCTAssertEqual(app.staticTexts["preview.title"].label, "One useful path")
        // Existing runtime captures show the inherited kind identifier on terminal text descendants.
        let terminal = app.staticTexts.matching(identifier: "storyboard.visual.terminal")
        let title = terminal.matching(NSPredicate(format: "label == %@", "Provide rows")).firstMatch
        let kind = terminal.matching(NSPredicate(format: "label == %@", "COMMAND / RESULT")).firstMatch
        let fullLine = "rows := []Row{{Value: 2}, {Value: 3}}"
        let full = terminal.matching(NSPredicate(format: "label == %@", fullLine)).firstMatch
        let second = terminal.matching(NSPredicate(format: "label == %@", "Summarize(rows)")).firstMatch
        XCTAssertTrue(title.exists); XCTAssertTrue(full.exists); XCTAssertTrue(second.exists)
        XCTAssertEqual(play.label, "Play narration")
        try motionReach(play, in: app); play.tap()
        XCTAssertEqual(play.label, "Pause narration")
        XCTAssertEqual(position.label, "2 / 6")
        let cursor = terminal.matching(NSPredicate(format: "label == %@", "▍")).firstMatch
        let beforeCue = enabled ? full : cursor
        XCTAssertTrue(beforeCue.waitForExistence(timeout: 3))
        if enabled { XCTAssertFalse(cursor.exists) }
        else { XCTAssertFalse(full.exists) }
        XCTAssertTrue(second.exists)
        XCTAssertEqual(kind.value as? String, "Waiting for narration cue")
        try motionReach(beforeCue, in: app)
        motionCapture("reduce-motion-before-cue-\(enabled)", app: app, elements: [beforeCue, second, kind, play, position])
        XCTAssertEqual(play.label, "Pause narration", "Capture must remain actively playing")

        let caption = app.staticTexts["storyboard.caption"], word = app.buttons["storyboard.test.word"]
        let narration = "Pass input rows to the summarizer when you need totals for a report."
        XCTAssertEqual(caption.label, narration)
        try motionReach(word, in: app)
        for expected in ["Pass", "input", "rows"] {
            word.tap()
            let spoken = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: caption)
            XCTAssertEqual(XCTWaiter.wait(for: [spoken], timeout: 3), .completed)
        }
        XCTAssertEqual(caption.label, narration)
        XCTAssertEqual(kind.value as? String, "Cue reached")
        let partial = terminal.matching(NSPredicate(format: "label ENDSWITH %@", "▍")).firstMatch
        let afterCue = enabled ? full : partial
        XCTAssertTrue(afterCue.exists)
        if enabled {
            XCTAssertEqual(afterCue.label, fullLine); XCTAssertFalse(partial.exists)
        } else {
            let prefix = String(afterCue.label.dropLast())
            XCTAssertFalse(prefix.isEmpty); XCTAssertTrue(fullLine.hasPrefix(prefix))
            XCTAssertLessThan(prefix.count, fullLine.count); XCTAssertFalse(full.exists)
        }
        XCTAssertTrue(second.exists)
        try motionReach(afterCue, in: app)
        motionCapture("reduce-motion-after-cue-\(enabled)", app: app, elements: [afterCue, second, kind, caption, play, position])
        XCTAssertEqual(play.label, "Pause narration")
        XCTAssertEqual(position.label, "2 / 6")
        try motionReach(next, in: app); next.tap()
        XCTAssertEqual(position.label, "3 / 6")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@", "storyboard.visual.flow", "Follow the rows")).firstMatch.exists)
        try motionReach(previous, in: app); previous.tap()
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "2 / 6"), object: position)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed)
        XCTAssertEqual(play.label, "Play narration")
        XCTAssertTrue(full.exists); XCTAssertTrue(second.exists)
    }

    private func launch(manual: Bool = true, unavailable: Bool = false, suite: String = UUID().uuidString) -> XCUIApplication {
        let app = XCUIApplication()
        app.configureWalkthroughFixture("visual-walkthrough", id: suite)
        if unavailable { app.launchEnvironment["GITTOK_NARRATION_DRIVER"] = "unavailable" }
        else if manual { app.launchEnvironment["GITTOK_NARRATION_DRIVER"] = "manual" }
        app.launchForReturningUser()
        return app
    }
    private func open(_ app: XCUIApplication) {
        let repo = app.buttons["repo.example/row-report"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15), "Start the explicit visual-walkthrough HTTP fixture.")
        repo.tap()
        XCTAssertTrue(app.staticTexts["storyboard.caption"].waitForExistence(timeout: 10))
    }
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, up: Bool = true) {
        for _ in 0..<10 {
            if element.isHittable { return }
            if up { app.swipeUp() } else { app.swipeDown() }
        }
    }
    func testManualNarrationEventsControlCuePauseEvidenceAndReplay() {
        let app = launch(); open(app)
        let position = app.staticTexts["preview.position"]
        let firstPosition = position.label
        XCTAssertTrue(app.staticTexts["Manual narration test driver · no speech audio"].exists)
        XCTAssertEqual(app.buttons["preview.play"].label, "Play narration")
        reveal(app.buttons["preview.play"], in: app); app.buttons["preview.play"].tap()
        XCTAssertEqual(app.buttons["preview.play"].label, "Pause narration")
        let word = app.buttons["storyboard.test.word"]
        reveal(word, in: app); word.tap()
        XCTAssertFalse((app.staticTexts["storyboard.caption"].value as? String ?? "").isEmpty)
        let visual = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@", "storyboard.visual.concept", "THE IDEA")).element(boundBy: 0)
        for _ in 0..<24 {
            if visual.value as? String == "Cue reached" { break }
            word.tap()
        }
        XCTAssertEqual(visual.value as? String, "Cue reached", "The accepted literal cue reveals the visual from word events.")
        app.buttons["preview.play"].tap()
        XCTAssertEqual(app.buttons["preview.play"].label, "Resume narration")
        app.buttons["preview.play"].tap()
        app.buttons["storyboard.test.finish"].tap()
        XCTAssertNotEqual(position.label, firstPosition)
        let secondPosition = position.label
        app.buttons["storyboard.test.stale"].tap()
        XCTAssertEqual(position.label, secondPosition, "A completed old utterance cannot advance the new beat.")
        let source = app.buttons["preview.sources"]
        reveal(source, in: app, up: false); source.tap()
        XCTAssertTrue(app.staticTexts["Project sources"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not executed"].exists)
        app.buttons["Close dialog"].tap()
        XCTAssertTrue(app.staticTexts["storyboard.caption"].waitForExistence(timeout: 10))
        XCTAssertEqual(position.label, secondPosition)
        XCTAssertEqual(app.buttons["preview.play"].label, "Resume narration")
        reveal(app.buttons["preview.replay"], in: app); app.buttons["preview.replay"].tap()
        XCTAssertEqual(position.label, secondPosition)
        XCTAssertEqual(app.buttons["preview.play"].label, "Pause narration")
        XCUIDevice.shared.press(.home); app.activate()
        XCTAssertTrue(app.staticTexts["storyboard.caption"].waitForExistence(timeout: 10))
        XCTAssertEqual(position.label, secondPosition)
        XCTAssertEqual(app.buttons["preview.play"].label, "Resume narration")
    }
    func testHandoffDoesNotHideBeforeYouClone() {
        let app = launch(); open(app)
        let handoff = app.staticTexts["detail.handoff"]
        reveal(handoff, in: app)
        XCTAssertTrue(handoff.isHittable)
        let setup = app.staticTexts["detail.before-clone"]
        reveal(setup, in: app)
        XCTAssertTrue(setup.isHittable, "Setup and repository notes remain available alongside the narrative handoff.")
        XCTAssertTrue(app.staticTexts["Declared setup"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "folio-handoff-and-before-clone"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testGoSourceContextRemainsAccessibleAlongsideNarration() throws {
        let app = XCUIApplication()
        app.configureWalkthroughFixture("source-context")
        app.launchEnvironment["GITTOK_NARRATION_DRIVER"] = "manual"
        app.launchForReturningUser()
        let repository = app.buttons["repo.owner/project"]
        XCTAssertTrue(repository.waitForExistence(timeout: 15)); repository.tap()
        XCTAssertTrue(app.staticTexts["storyboard.caption"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["preview.position"].label, "1 / 5")
        let handoff = app.staticTexts["detail.handoff"]
        reveal(handoff, in: app); XCTAssertTrue(handoff.isHittable)
        let setup = app.staticTexts["detail.before-clone"]
        reveal(setup, in: app); XCTAssertTrue(setup.isHittable)
        XCTAssertTrue(app.staticTexts["setup.summary"].exists)
        // Match the time in context-walkthrough-selected.json, independent of the label prefix.
        let timestamp = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T11:59:59Z"))
        let expected = timestamp.formatted(date: .abbreviated, time: .shortened)
        let observed = app.staticTexts["detail.metadata-observed"]
        XCTAssertTrue(observed.waitForExistence(timeout: 5))
        let expectedWords = expected.split(whereSeparator: \.isWhitespace)
        let observedWords = observed.label.split(whereSeparator: \.isWhitespace)
        XCTAssertEqual(Array(observedWords.suffix(expectedWords.count)), expectedWords)
        let commands = app.buttons["Inspect setup sources →"]
        reveal(commands, in: app); XCTAssertTrue(commands.isHittable)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "go-source-context-before-clone"; attachment.lifetime = .keepAlways; add(attachment)
        commands.tap()
        XCTAssertTrue(app.staticTexts["Project sources"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Declares command dev"].exists)
        XCTAssertTrue(app.staticTexts["Not executed"].exists)
        app.buttons["Close dialog"].tap()
        XCTAssertTrue(app.staticTexts["storyboard.caption"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["preview.position"].label, "1 / 5")
    }
    func testConcreteVisualsAndSavedStorySurviveReopen() {
        let app = launch(); open(app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "storyboard.visual.concept").firstMatch.exists)
        var kinds: Set<String> = []
        let counter = app.staticTexts["preview.position"]
        let count = Int(counter.label.split(separator: "/").last?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(count, 6)
        for _ in 0..<count {
            for kind in ["concept", "terminal", "flow", "comparison", "source"] {
                if app.descendants(matching: .any).matching(identifier: "storyboard.visual.\(kind)").firstMatch.exists { kinds.insert(kind) }
            }
            let next = app.buttons["preview.next"]
            if next.isEnabled { reveal(next, in: app); next.tap() }
        }
        XCTAssertEqual(kinds, ["concept", "terminal", "flow", "comparison", "source"])
        XCTAssertFalse(app.staticTexts["Verified setup"].exists)
        let save = app.buttons["save.example/row-report"]
        reveal(save, in: app, up: false); save.tap()
        app.terminate(); app.launchForReturningUser(); app.tabBars.buttons["Saved"].tap()
        let saved = app.buttons["saved.example/row-report"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5)); saved.tap()
        XCTAssertTrue(app.staticTexts["storyboard.caption"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "storyboard.visual.concept").firstMatch.exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "folio-native-visual-walkthrough"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testInjectedUnavailableVoiceKeepsReadableManualNavigation() {
        let app = launch(unavailable: true); open(app)
        XCTAssertTrue(app.staticTexts["storyboard.unavailable"].exists)
        XCTAssertFalse(app.buttons["preview.play"].isEnabled)
        XCTAssertTrue(app.staticTexts["Rows of data"].exists)
        let next = app.buttons["preview.next"]
        reveal(next, in: app); next.tap()
        XCTAssertEqual(app.staticTexts["preview.position"].label, "2 / 6")
        XCTAssertTrue(app.staticTexts["storyboard.caption"].exists)
    }
    /// Real AVSpeechSynthesizer callbacks, separate from the deterministic event tests.
    func testNativeSpeechProducesWordCallbacks() throws {
        let app = launch(manual: false); open(app)
        if app.staticTexts["storyboard.unavailable"].exists {
            throw XCTSkip("No native simulator voice is installed; readable fallback is active.")
        }
        XCTAssertFalse(app.buttons["storyboard.test.word"].exists)
        let play = app.buttons["preview.play"]
        reveal(play, in: app); play.tap()
        let caption = app.staticTexts["storyboard.caption"]
        let spokenWord = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !(caption.value as? String ?? "").isEmpty
        }, object: caption)
        XCTAssertEqual(XCTWaiter.wait(for: [spokenWord], timeout: 15), .completed, "Native voice must deliver real word callbacks.")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "folio-real-native-speech-word-callback"; attachment.lifetime = .keepAlways; add(attachment)
        if app.buttons["preview.play"].label == "Pause narration" { app.buttons["preview.play"].tap() }
        XCTAssertEqual(app.buttons["preview.play"].label, "Resume narration")
    }

    /// Opt-in only: the coordinator authorizes real backend generation before running.
    func testOptInPreparedLiveRepositoryThroughLookupSpeechSaveAndEvidence() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GITTOK_LIVE_AUTH"] == "1",
              let repository = environment["GITTOK_LIVE_REPOSITORY"], !repository.isEmpty,
              let baseURL = environment["GITTOK_LIVE_BASE_URL"], !baseURL.isEmpty else {
            throw XCTSkip("Set GITTOK_LIVE_AUTH=1, GITTOK_LIVE_REPOSITORY and GITTOK_LIVE_BASE_URL for authorized real generation with a Clerk development account.")
        }
        guard repository.split(separator: "/").count == 2 else { XCTFail("Use an explicit owner/repository."); return }
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = baseURL
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.live-storyboard.\(UUID().uuidString)"
        app.launchEnvironment["GITTOK_NARRATION_DRIVER"] = "native"
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["You"].waitForExistence(timeout: 10)); app.tabBars.buttons["You"].tap()
        guard !app.buttons["account.sign-out"].exists else { throw XCTSkip("Use a fresh test simulator; do not replace an existing user's session.") }
        app.buttons["account.sign-in"].tap()
        try completeDevelopmentClerkSignIn(app)
        let lookup = app.buttons["profile.lookup"]
        reveal(lookup, in: app); lookup.tap()
        let input = app.textFields["lookup.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText(repository)
        app.buttons["lookup.submit"].tap()
        let expectCold = environment["GITTOK_LIVE_EXPECT_COLD"] == "yes"
        if expectCold {
            let progress = app.descendants(matching: .any).matching(identifier: "walkthrough.progress").firstMatch
            XCTAssertTrue(progress.waitForExistence(timeout: 15), "A cold user request must visibly prepare its own walkthrough.")
            XCTAssertTrue(progress.isHittable)
        }
        let caption = app.staticTexts["storyboard.caption"]
        let terminal = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            caption.exists || app.staticTexts["walkthrough.message"].exists
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [terminal], timeout: expectCold ? 180 : 45), .completed)
        XCTAssertTrue(caption.exists, "The real backend must return a complete storyboard; message: \(app.staticTexts["walkthrough.message"].exists ? app.staticTexts["walkthrough.message"].label : "none")")
        guard caption.exists else { return }
        let firstNarration = caption.label
        let overview = XCTAttachment(screenshot: app.screenshot())
        overview.name = "actual-repository-visual-walkthrough"; overview.lifetime = .keepAlways; add(overview)
        XCTAssertFalse(firstNarration.isEmpty)
        XCTAssertTrue(["concept", "terminal", "flow", "comparison", "source"].contains { kind in
            app.descendants(matching: .any).matching(identifier: "storyboard.visual.\(kind)").firstMatch.exists
        })
        XCTAssertFalse(app.buttons["storyboard.test.word"].exists)
        if !app.staticTexts["storyboard.unavailable"].exists {
            let play = app.buttons["preview.play"]
            reveal(play, in: app); play.tap()
            let word = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                !(caption.value as? String ?? "").isEmpty
            }, object: caption)
            XCTAssertEqual(XCTWaiter.wait(for: [word], timeout: 15), .completed, "Expect actual native speech callbacks.")
            if play.label == "Pause narration" { play.tap() }
        } else {
            let note = XCTAttachment(string: "No native voice is installed; verified readable fallback instead of speech callbacks.")
            note.lifetime = .keepAlways; add(note)
        }
        let save = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "save.")).firstMatch
        reveal(save, in: app, up: false); XCTAssertTrue(save.isHittable); save.tap()
        XCTAssertEqual(save.value as? String, "Saved")
        app.terminate(); app.launch(); app.tabBars.buttons["Saved"].tap()
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "saved.")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10)); saved.tap()
        XCTAssertTrue(caption.waitForExistence(timeout: 45))
        XCTAssertEqual(caption.label, firstNarration, "Online reopening preserves the prepared accepted story.")
        let source = app.buttons["preview.sources"]
        reveal(source, in: app); source.tap()
        XCTAssertTrue(app.staticTexts["Project sources"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not executed"].exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "evidence.path.0").firstMatch.exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "folio-opt-in-prepared-live-repository-evidence"; attachment.lifetime = .keepAlways; add(attachment)
    }

}
