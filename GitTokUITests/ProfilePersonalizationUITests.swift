import XCTest

@MainActor final class ProfilePersonalizationUITests: XCTestCase {
    private func application(suite: String = UUID().uuidString) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://127.0.0.1:18580/gittok/profile-policy"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.profile-ui.\(suite)"
        app.launchEnvironment["GITTOK_AUTH_DISABLED"] = "1"
        return app
    }
    private func reach(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 {
            if element.exists && element.isHittable { return }
            if element.exists && element.frame.maxY < app.frame.minY + 100 { app.swipeDown() }
            else { app.swipeUp() }
        }
    }
    func testFirstOnboardingOffersLoadedLanguageAfterDeselection() {
        let app = application(); app.launch()
        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 10))
        app.buttons["onboarding.continue"].tap()
        let zig = app.buttons["onboarding.choice.Zig"]
        continueAfterFailure = false
        for expected in ["Selected", "Not selected", "Selected"] {
            // A partly visible language can be hittable behind Continue. Keep its
            // center in the editor and verify each tap before sending the next.
            reachEditorControl(zig, in: app)
            XCTAssertTrue(zig.isHittable)
            zig.tap()
            let selection = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == true AND value == %@", expected), object: zig)
            XCTAssertEqual(XCTWaiter.wait(for: [selection], timeout: 5), .completed,
                           "Zig should remain in the editor and read \(expected) after one tap")
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "loaded-language-selection"; screenshot.lifetime = .keepAlways; add(screenshot)
    }
    private func continueFlow(_ app: XCUIApplication) { app.buttons["onboarding.continue"].tap() }
    private func reachEditorControl(_ choice: XCUIElement, in app: XCUIApplication) {
        if !choice.exists { reach(choice, in: app) }
        for _ in 0..<20 {
            let top = app.navigationBars.firstMatch.frame.maxY + 8
            let bottom = app.buttons["onboarding.continue"].frame.minY - 8
            let midpoint = choice.frame.midY
            if choice.isHittable && midpoint > top && midpoint < bottom { return }
            let center = (top + bottom) / 2
            let travel = (bottom - top) * 0.4
            let delta = max(-travel, min(travel, center - midpoint))
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: app.frame.width / 2, dy: center - app.frame.minY))
            // Keep the drag in the scrollable content and release after inertia subsides.
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: delta)),
                        withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTFail("Could not position \(choice.identifier) between the navigation bar and Continue")
    }
    private func choose(_ language: String, in app: XCUIApplication, explore: Bool = false) {
        let choice = app.buttons[(explore ? "onboarding.explore." : "onboarding.choice.") + language]; reachEditorControl(choice, in: app)
        let wasSelected = choice.value as? String == "Selected"
        XCTAssertTrue(choice.isHittable); choice.tap()
        if choice.exists { XCTAssertEqual(choice.value as? String, wasSelected ? "Not selected" : "Selected") }
    }
    private func configureProfile(_ app: XCUIApplication, goal: String = "developSkills") {
        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 10)); continueFlow(app)
        choose("Go", in: app)
        choose("Rust", in: app, explore: true); continueFlow(app); continueFlow(app)
        let goalChoice = app.buttons["onboarding.goal." + goal]; reachEditorControl(goalChoice, in: app)
        goalChoice.tap(); XCTAssertEqual(goalChoice.value as? String, "Selected"); continueFlow(app)
        XCTAssertTrue(app.buttons["feed.for-you"].waitForExistence(timeout: 10))
    }
    private func edit(_ app: XCUIApplication) {
        app.tabBars.buttons["You"].tap()
        let button = app.buttons["profile.edit"]
        reach(button, in: app)
        XCTAssertTrue(button.isHittable); button.tap()
        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 5))
    }
    private func forYou(_ app: XCUIApplication) {
        let button = app.buttons["profile.for-you"]; reach(button, in: app); button.tap()
        XCTAssertTrue(app.buttons["feed.for-you"].waitForExistence(timeout: 5))
    }
    private func firstRepository(_ app: XCUIApplication) -> String {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "repo.profile/")).firstMatch.identifier
    }
    private func capture(_ name: String, app: XCUIApplication, focus: XCUIElement, relativeTop: CGFloat? = nil) {
        if let relativeTop {
            for _ in 0..<6 {
                let offset = app.frame.height * relativeTop - focus.frame.minY
                if abs(offset) < 35 { break }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.57))
                start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: max(-180, min(180, offset)))))
            }
        }
        captureSettledLayout(name, app: app, elements: [focus])
    }
    private func metrics() async throws -> [String: Int] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:18580/gittok/profile-policy/fixture/metrics")!)
        return try JSONDecoder().decode([String: Int].self, from: data)
    }
    func testGoalOrderReasonsNeutralAndCurrentDetailAreDistinct() async throws {
        let app = application(); app.launch(); configureProfile(app)
        XCTAssertEqual(firstRepository(app), "repo.profile/project-1")
        let learning = app.staticTexts["feed.reasons.profile/project-1"]; reach(learning, in: app)
        let preview = app.buttons["preview.open.profile/project-1"]
        XCTAssertTrue(preview.exists)
        XCTAssertLessThanOrEqual(learning.frame.maxY, preview.frame.minY)
        XCTAssertTrue(learning.label.contains("learning-language goal")); capture("learning-priority", app: app, focus: learning, relativeTop: 0.65)
        let before = try await metrics()
        edit(app); for _ in 0..<3 { continueFlow(app) }
        app.buttons["onboarding.goal.learnCodebase"].tap(); continueFlow(app); forYou(app)
        XCTAssertEqual(firstRepository(app), "repo.profile/project-0")
        let familiar = app.staticTexts["feed.reasons.profile/project-0"]; reach(familiar, in: app)
        XCTAssertTrue(familiar.label.contains("familiar-language goal"))
        let afterEditing = try await metrics(); XCTAssertEqual(afterEditing, before, "Editing and local ranking must not fetch or submit.")
        app.buttons["feed.discover"].tap()
        XCTAssertEqual(firstRepository(app), "repo.profile/project-0")
        XCTAssertFalse(app.staticTexts["feed.reasons.profile/project-0"].exists)
        app.buttons["feed.for-you"].tap()
        let open = app.buttons["repo.profile/project-0"]
        // A partially scrolled artwork can be hittable beneath the pinned feed chrome.
        for _ in 0..<8 {
            let top = app.buttons["filter.All"].frame.maxY + 12
            let bottom = app.tabBars.firstMatch.frame.minY - 12
            if open.isHittable && open.frame.midY > top && open.frame.midY < bottom { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.57))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: open.frame.midY <= top ? 180 : -180)))
        }
        open.tap()
        XCTAssertTrue(app.staticTexts["Project preview"].waitForExistence(timeout: 10))
        let detail = app.staticTexts["detail.profile-matches"]; reach(detail, in: app)
        XCTAssertTrue(detail.label.contains("Rust")); XCTAssertFalse(detail.label.contains("familiar-language goal"))
        let summary = app.staticTexts["detail.repository-summary"]; reach(summary, in: app)
        XCTAssertTrue(summary.label.contains("generic repository summary")); capture("current-preview-separate-summary", app: app, focus: summary)
        app.buttons["BackButton"].tap()
        reach(app.staticTexts["feed.reasons.profile/project-0"], in: app)
        XCTAssertTrue(app.staticTexts["feed.reasons.profile/project-0"].label.contains("Go"))
        let afterDetail = try await metrics(); XCTAssertEqual(afterDetail["posts"], before["posts"])
    }
    func testProfileResetThenCancelKeepsSavedAndNeutralOrdering() {
        continueAfterFailure = false
        let app = application(); app.launch(); configureProfile(app)
        let save = app.buttons["save.profile/project-1"]; reach(save, in: app); save.tap()
        app.tabBars.buttons["You"].tap()
        let reset = app.buttons["profile.reset"]; reach(reset, in: app); reset.tap()
        let alert = app.alerts["Reset discovery profile?"]
        let confirm = alert.buttons["Reset profile"]
        let ready = NSPredicate(format: "exists == true AND hittable == true AND enabled == true")
        let confirmation = XCTNSPredicateExpectation(predicate: ready, object: confirm)
        XCTAssertEqual(XCTWaiter.wait(for: [confirmation], timeout: 5), .completed,
                       "Reset confirmation never became tappable")
        confirm.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5), "Reset confirmation stayed open after one tap")
        let cancel = app.buttons["onboarding.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        forYou(app)
        XCTAssertEqual(firstRepository(app), "repo.profile/project-0")
        XCTAssertFalse(app.staticTexts["feed.reasons.profile/project-0"].exists)
        app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons["saved.profile/project-1"].waitForExistence(timeout: 5)); capture("reset-retains-saved", app: app, focus: app.buttons["saved.profile/project-1"])
    }
    private func historicalApplication(_ fixture: String, validIsolation: Bool = true) -> XCUIApplication {
        let id = UUID().uuidString, app = application(suite: id)
        let env = ProcessInfo.processInfo.environment
        app.launchEnvironment["GITTOK_PROFILE_FIXTURE_ID"] = id
        app.launchEnvironment["GITTOK_PROFILE_FIXTURE"] = fixture
        app.launchEnvironment["GITTOK_OFFLINE_RUN"] = validIsolation ? (env["GITTOK_OFFLINE_RUN"] ?? env["TEST_RUNNER_GITTOK_OFFLINE_RUN"]) : UUID().uuidString
        return app
    }
    func testHistoricalInactiveChoicesCanBeRemovedWithoutLosingBucketsOrReseeding() {
        let app = historicalApplication("deferred"); app.launch()
        XCTAssertTrue(app.tabBars.buttons["You"].waitForExistence(timeout: 10)); edit(app); continueFlow(app)
        choose("React", in: app); XCTAssertFalse(app.buttons["onboarding.choice.React"].exists)
        XCTAssertEqual(app.buttons["onboarding.explore.Go"].value as? String, "Selected")
        choose("SwiftUI", in: app); continueFlow(app); continueFlow(app)
        let remove = app.buttons["onboarding.goal.remove"]; reach(remove, in: app)
        XCTAssertTrue(remove.exists); capture("inactive-historical-goal", app: app, focus: remove); remove.tap(); continueFlow(app)
        app.terminate(); app.launch(); edit(app); continueFlow(app)
        XCTAssertEqual(app.buttons["onboarding.choice.Go"].value as? String, "Selected")
        reach(app.buttons["onboarding.choice.Zig"], in: app); XCTAssertFalse(app.buttons["onboarding.choice.React"].exists)
        XCTAssertEqual(app.buttons["onboarding.explore.Go"].value as? String, "Selected")
        continueFlow(app); continueFlow(app)
        XCTAssertFalse(app.buttons["onboarding.goal.remove"].exists)
        XCTAssertEqual(app.buttons["onboarding.goal.none"].value as? String, "Selected")
    }
    func testHistoricalGoalDraftRestoresAndInvalidFixtureIsolationDoesNotSeed() {
        let invalid = historicalApplication("deferred", validIsolation: false); invalid.launch()
        XCTAssertTrue(invalid.buttons["onboarding.continue"].waitForExistence(timeout: 10))
        XCTAssertTrue(invalid.staticTexts["onboarding.welcome"].exists)
        invalid.terminate()
        let app = historicalApplication("draft"); app.launch()
        XCTAssertTrue(app.tabBars.buttons["You"].waitForExistence(timeout: 10)); edit(app)
        XCTAssertTrue(app.staticTexts["What should come first?"].exists)
        XCTAssertTrue(app.buttons["onboarding.goal.developSkills"].exists); capture("restored-goal-draft", app: app, focus: app.buttons["onboarding.goal.developSkills"])
        continueFlow(app)
        XCTAssertTrue(app.tabBars.buttons["You"].waitForExistence(timeout: 5))
    }
    func testLargestTextKeepsProfileReasonsAndEditActionsReachable() {
        executionTimeAllowance = 180
        let app = application()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch(); configureProfile(app)
        let reason = app.staticTexts["feed.reasons.profile/project-1"]; reach(reason, in: app)
        XCTAssertTrue(reason.isHittable); XCTAssertTrue(reason.label.contains("learning-language goal"))
        capture("largest-text-ranked-reasons", app: app, focus: reason, relativeTop: 0.4)
        edit(app); continueFlow(app)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let landscape = expectation(for: NSPredicate { _, _ in app.frame.width > app.frame.height }, evaluatedWith: app)
        wait(for: [landscape], timeout: 5)
        let swift = app.buttons["onboarding.choice.Swift"]
        let before = XCTAttachment(string: "nav=\(app.navigationBars.firstMatch.frame)\nswift=\(swift.frame)\nfooter=\(app.buttons["onboarding.continue"].frame)")
        before.name = "landscape-editor-before-position"; before.lifetime = .keepAlways; add(before)
        choose("Swift", in: app)
        XCTAssertEqual(swift.value as? String, "Selected")
        XCTAssertGreaterThan(swift.frame.midY, app.navigationBars.firstMatch.frame.maxY + 8)
        XCTAssertLessThan(swift.frame.midY, app.buttons["onboarding.continue"].frame.minY - 8)
        let after = XCTAttachment(string: "nav=\(app.navigationBars.firstMatch.frame)\nswift=\(swift.frame)\nfooter=\(app.buttons["onboarding.continue"].frame)")
        after.name = "landscape-editor-after-position"; after.lifetime = .keepAlways; add(after)
        XCTAssertTrue(app.buttons["onboarding.cancel"].isHittable)
        XCTAssertTrue(app.buttons["onboarding.continue"].isHittable)
        capture("largest-text-editor-landscape", app: app, focus: swift, relativeTop: 0.4)
    }
    func testLargestTextLandscapeProfileTabAfterLayoutSettles() {
        let app = application()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch(); configureProfile(app)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let landscape = expectation(for: NSPredicate { _, _ in app.frame.width > app.frame.height }, evaluatedWith: app)
        wait(for: [landscape], timeout: 5)
        let profileTab = app.tabBars.buttons["You"]
        XCTAssertTrue(profileTab.isHittable)
        let frames = XCTAttachment(string: "app=\(app.frame)\nprofileTab=\(profileTab.frame)")
        frames.name = "settled-landscape-tab-frames"; frames.lifetime = .keepAlways; add(frames)
        capture("settled-landscape-before-profile", app: app, focus: profileTab)
        profileTab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let selected = expectation(for: NSPredicate { _, _ in profileTab.isSelected }, evaluatedWith: profileTab)
        wait(for: [selected], timeout: 5)
        capture("settled-landscape-after-profile", app: app, focus: profileTab)
        let edit = app.buttons["profile.edit"]; reach(edit, in: app)
        XCTAssertTrue(edit.isHittable)
    }
    private func checkGroupedProfileAndInactiveEditor(large: Bool) {
        let app = historicalApplication("deferred")
        if large { app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["You"].waitForExistence(timeout: 10)); app.tabBars.buttons["You"].tap()
        let size = large ? "largest" : "normal"
        let known = app.staticTexts["Languages I know"]; reach(known, in: app)
        XCTAssertTrue(known.isHittable); capture("grouped-profile-" + size + "-known", app: app, focus: known, relativeTop: 0.25)
        let learning = app.staticTexts["Languages I want to explore"]; reach(learning, in: app)
        XCTAssertTrue(learning.isHittable); capture("grouped-profile-" + size + "-learning", app: app, focus: learning, relativeTop: 0.25)
        edit(app); continueFlow(app)
        let swift = app.buttons["onboarding.choice.Swift"]
        reach(swift, in: app); capture("language-editor-" + size, app: app, focus: swift, relativeTop: 0.25)
        let typeScript = app.buttons["onboarding.choice.TypeScript"]
        let explore = app.buttons["onboarding.explore.Swift"]
        XCTAssertEqual(swift.frame.minX, typeScript.frame.minX, accuracy: 1)
        XCTAssertLessThan(swift.frame.midY, typeScript.frame.midY)
        XCTAssertGreaterThanOrEqual(swift.frame.height, 44)
        XCTAssertGreaterThanOrEqual(explore.frame.minX, swift.frame.maxX)
        let inactive = app.buttons["onboarding.choice.React"]; reach(inactive, in: app)
        XCTAssertTrue(inactive.isHittable); XCTAssertTrue(inactive.label.contains("not used for ordering"))
        capture("inactive-language-editor-" + size, app: app, focus: inactive)
        app.terminate()
    }
    func testGroupedProfileAndInactiveEditorAtNormalTextSize() { checkGroupedProfileAndInactiveEditor(large: false) }
    func testGroupedProfileAndInactiveEditorAtLargestTextSize() {
        executionTimeAllowance = 180
        checkGroupedProfileAndInactiveEditor(large: true)
    }
    func testFilterThenAppendKeepsEachDisplayedReasonWithItsRepository() async throws {
        // First launch on a fresh hosted simulator took 98s before the first UI query.
        // Allow for that startup without extending any individual interaction deadline.
        executionTimeAllowance = 180
        let app = application(); app.launch(); configureProfile(app)
        let before = try await metrics()
        let go = app.buttons["filter.Go"]
        if !go.isHittable { app.buttons["filter.Backend"].swipeLeft() }
        XCTAssertTrue(go.isHittable); go.tap()
        XCTAssertEqual(firstRepository(app), "repo.profile/project-0")
        let goReason = app.staticTexts["feed.reasons.profile/project-0"]; reach(goReason, in: app)
        XCTAssertTrue(goReason.label.contains("Go")); XCTAssertFalse(goReason.label.contains("learning-language goal"))
        let afterFilter = try await metrics(); XCTAssertEqual(afterFilter, before)
        let all = app.buttons["filter.All"]
        if !all.isHittable { go.swipeRight() }; all.tap()
        let more = app.buttons["feed.more"]; reach(more, in: app); XCTAssertTrue(more.isHittable); more.tap()
        let appended = app.staticTexts["feed.reasons.profile/project-6"]
        for _ in 0..<12 { if appended.isHittable { break }; app.swipeDown() }
        XCTAssertTrue(appended.isHittable)
        XCTAssertTrue(appended.label.contains("Rust")); XCTAssertTrue(appended.label.contains("learning-language goal"))
        capture("appended-project-own-reason", app: app, focus: appended)
        let afterAppend = try await metrics()
        XCTAssertEqual(afterAppend["feeds"], before["feeds"].map { $0 + 1 })
        XCTAssertEqual(afterAppend["previews"], before["previews"])
        XCTAssertEqual(afterAppend["posts"], before["posts"])
    }
}
