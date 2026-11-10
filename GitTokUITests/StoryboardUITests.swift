import XCTest

/// Explicit HTTP fixture and manual narration events test the UI contract, not audible speech.
@MainActor final class StoryboardUITests: XCTestCase {
    private func launch(manual: Bool = true, unavailable: Bool = false, suite: String = UUID().uuidString) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://127.0.0.1:18580/gittok/visual-walkthrough"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.storyboard.\(suite)"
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
        XCTAssertTrue(app.staticTexts["Evidence, not guesswork."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not executed"].exists)
        app.buttons["Close dialog"].tap()
        XCTAssertEqual(position.label, secondPosition)
        XCTAssertEqual(app.buttons["preview.play"].label, "Resume narration")
        reveal(app.buttons["preview.replay"], in: app); app.buttons["preview.replay"].tap()
        XCTAssertEqual(position.label, secondPosition)
        XCTAssertEqual(app.buttons["preview.play"].label, "Pause narration")
        XCUIDevice.shared.press(.home); app.activate()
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
        XCTAssertTrue(app.staticTexts["Setup notes"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "folio-handoff-and-before-clone"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testGoSourceContextRemainsAccessibleAlongsideNarration() {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://127.0.0.1:18580/gittok/source-context"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.source-context.\(UUID().uuidString)"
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
        XCTAssertTrue(app.staticTexts["A static command declaration in the repository root."].exists)
        let observed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Repository information observed:")).firstMatch
        XCTAssertTrue(observed.exists)
        let commands = app.buttons["Inspect the declared setup commands →"]
        reveal(commands, in: app); XCTAssertTrue(commands.isHittable)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "go-source-context-before-clone"; attachment.lifetime = .keepAlways; add(attachment)
        commands.tap()
        XCTAssertTrue(app.staticTexts["Evidence, not guesswork."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Declares command dev"].exists)
        XCTAssertTrue(app.staticTexts["Not executed"].exists)
        app.buttons["Close dialog"].tap()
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
        guard let repository = environment["GITTOK_LIVE_REPOSITORY"], !repository.isEmpty,
              let baseURL = environment["GITTOK_LIVE_BASE_URL"], !baseURL.isEmpty else {
            throw XCTSkip("Set both GITTOK_LIVE_REPOSITORY and GITTOK_LIVE_BASE_URL for an authorized prepared-backend smoke test.")
        }
        guard repository.split(separator: "/").count == 2 else { XCTFail("Use an explicit owner/repository."); return }
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = baseURL
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.live-storyboard.\(UUID().uuidString)"
        app.launchEnvironment["GITTOK_NARRATION_DRIVER"] = "native"
        app.launchForReturningUser()
        XCTAssertTrue(app.tabBars.buttons["You"].waitForExistence(timeout: 10)); app.tabBars.buttons["You"].tap()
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
        app.terminate(); app.launchForReturningUser(); app.tabBars.buttons["Saved"].tap()
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "saved.")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10)); saved.tap()
        XCTAssertTrue(caption.waitForExistence(timeout: 45))
        XCTAssertEqual(caption.label, firstNarration, "Online reopening preserves the prepared accepted story.")
        let source = app.buttons["preview.sources"]
        reveal(source, in: app); source.tap()
        XCTAssertTrue(app.staticTexts["Evidence, not guesswork."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not executed"].exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "evidence.path.0").firstMatch.exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "folio-opt-in-prepared-live-repository-evidence"; attachment.lifetime = .keepAlways; add(attachment)
    }

}
