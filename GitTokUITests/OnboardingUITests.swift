import XCTest

@MainActor final class OnboardingUITests: XCTestCase {
    override func tearDownWithError() throws {
        XCUIApplication().terminate()
        XCUIDevice.shared.orientation = .portrait
        try super.tearDownWithError()
    }
    private func app(suite: String = UUID().uuidString) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://127.0.0.1:18580/gittok"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.onboarding.\(suite)"
        app.launchEnvironment["GITTOK_AUTH_DISABLED"] = "1"
        return app
    }
    func testGuestChoosesLanguagesOnceThenMovesDirectlyToProjectTypes() {
        continueAfterFailure = false
        let app = app()
        app.launch()
        let next = app.buttons["onboarding.continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        next.tap()
        let swift = app.buttons["onboarding.choice.Swift"]
        XCTAssertTrue(swift.waitForExistence(timeout: 5))
        tapChoice(swift, in: app)
        captureCompletion("one-language-step", app: app, choice: swift)
        XCTAssertEqual(swift.value as? String, "Selected")
        next.tap()
        XCTAssertTrue(app.buttons["onboarding.choice.Backend"].waitForExistence(timeout: 5),
                      "After languages, guests should see project types without a second language list.")
        XCTAssertFalse(swift.exists)
        captureCompletion("project-types", app: app, choice: app.buttons["onboarding.choice.Backend"])
        app.buttons["onboarding.back"].tap()
        XCTAssertTrue(swift.waitForExistence(timeout: 5))
        XCTAssertEqual(swift.value as? String, "Selected")
    }
    func testFirstRunCapturesProfileAndDoesNotRepeatAfterRelaunch() {
        let app = app(); app.launch()
        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 10))
        app.buttons["onboarding.continue"].tap()
        let swift = app.buttons["onboarding.choice.Swift"]
        XCTAssertTrue(swift.waitForExistence(timeout: 5)); swift.tap()
        let explore = app.buttons["onboarding.explore.Go"]
        tapChoice(explore, in: app)
        XCTAssertEqual(explore.value as? String, "Selected")
        XCTAssertEqual(app.buttons["onboarding.choice.Go"].value as? String, "Not selected")
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.choice.Backend"].tap()
        app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.goal.learnCodebase"].tap()
        app.buttons["onboarding.continue"].tap()
        XCTAssertTrue(app.tabBars.buttons["You"].waitForExistence(timeout: 10))
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["You"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["onboarding.continue"].exists)
        app.tabBars.buttons["You"].tap()
        for _ in 0..<8 { if app.staticTexts["Swift"].isHittable { break }; app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Swift"].isHittable)
        XCTAssertTrue(app.staticTexts["Languages I know"].exists)
    }
    func testInterruptedDraftResumesAndBackRetainsChoices() {
        let app = app(); app.launch()
        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 10)); app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.choice.Rust"].tap()
        app.buttons["onboarding.continue"].tap()
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["Which projects interest you?"].waitForExistence(timeout: 10))
        app.buttons["onboarding.back"].tap()
        XCTAssertEqual(app.buttons["onboarding.choice.Rust"].value as? String, "Selected")
        app.buttons["onboarding.skip"].tap()
        XCTAssertTrue(app.tabBars.buttons["Discover"].waitForExistence(timeout: 10))
    }
    func testUnconfiguredAccountIsHonestAndPublicDiscoveryRemainsAvailable() {
        let app = app(); app.launch()
        XCTAssertTrue(app.buttons["onboarding.skip"].waitForExistence(timeout: 10)); app.buttons["onboarding.skip"].tap()
        app.tabBars.buttons["You"].tap()
        XCTAssertTrue(app.staticTexts["account.guest"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["account.sign-in"].exists)
        app.tabBars.buttons["Discover"].tap()
        XCTAssertTrue(app.buttons["repo.cli/cli"].waitForExistence(timeout: 10))
    }
    func testLargestTextKeepsOnboardingActionsUsableAfterRotation() {
        let app = app()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let next = app.buttons["onboarding.continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 10)); XCTAssertTrue(next.isHittable)
        next.tap()
        let heading = app.staticTexts["Which languages interest you?"]
        XCTAssertGreaterThan(heading.frame.height, 120, "The test must actually render an accessibility text size.")
        let swift = app.buttons["onboarding.choice.Swift"]
        for _ in 0..<10 {
            if swift.isHittable && swift.frame.midY > app.navigationBars.firstMatch.frame.maxY && swift.frame.midY < next.frame.minY { break }
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(swift.isHittable); swift.tap()
        XCTAssertEqual(swift.value as? String, "Selected")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(next.isHittable)
        next.tap()
        XCTAssertTrue(app.buttons["onboarding.skip"].isHittable)
        app.buttons["onboarding.skip"].tap()
        XCTAssertTrue(app.tabBars.buttons["Discover"].waitForExistence(timeout: 10))
    }

    func testLargestTextCompletesDomainsAndGoalsInPortrait() {
        completeLargeTextProfile(landscape: false)
    }
    func testLargestTextCompletesDomainsAndGoalsInLandscape() {
        completeLargeTextProfile(landscape: true)
    }
    private func completeLargeTextProfile(landscape: Bool) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = app()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let next = app.buttons["onboarding.continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 10)); next.tap()
        let skills = app.staticTexts["Which languages interest you?"]
        XCTAssertTrue(skills.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(skills.frame.height, 120, "Render actual accessibility text before testing completion.")
        next.tap()
        XCTAssertTrue(app.staticTexts["Which projects interest you?"].waitForExistence(timeout: 5))
        if landscape { XCUIDevice.shared.orientation = .landscapeLeft }
        let oriented = expectation(for: NSPredicate { _, _ in
            (app.frame.width > app.frame.height) == landscape
        }, evaluatedWith: app)
        wait(for: [oriented], timeout: 5)
        let orientation = landscape ? "landscape" : "portrait"
        let domain = app.buttons["onboarding.choice.Backend"]
        tapChoice(domain, in: app)
        XCTAssertEqual(domain.value as? String, "Selected")
        captureCompletion("domains-AX5-" + orientation, app: app, choice: domain)
        next.tap()
        XCTAssertTrue(app.staticTexts["What should come first?"].waitForExistence(timeout: 5))
        let goal = app.buttons["onboarding.goal.learnCodebase"]
        tapChoice(goal, in: app)
        XCTAssertEqual(goal.value as? String, "Selected")
        captureCompletion("goals-AX5-" + orientation, app: app, choice: goal)
        captureGoalDescription(in: app, goal: goal, orientation: orientation)
        app.buttons["onboarding.back"].tap()
        XCTAssertTrue(domain.waitForExistence(timeout: 5))
        XCTAssertEqual(domain.value as? String, "Selected")
        next.tap()
        XCTAssertTrue(goal.waitForExistence(timeout: 5))
        XCTAssertEqual(goal.value as? String, "Selected")
        XCTAssertTrue(next.label.contains("Explore projects"))
        XCTAssertGreaterThanOrEqual(next.frame.height, 44)
        XCTAssertGreaterThan(next.frame.minY, app.navigationBars.firstMatch.frame.maxY)
        XCTAssertLessThanOrEqual(next.frame.maxY, app.frame.maxY)
        next.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.tabBars.buttons["Discover"].waitForExistence(timeout: 10))
        XCTAssertFalse(next.exists)
    }
    private func tapChoice(_ choice: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<20 {
            let top = app.navigationBars.firstMatch.frame.maxY + 8
            let bottom = app.buttons["onboarding.continue"].frame.minY - 8
            let step = min(140, (bottom - top) / 2 - 8)
            XCTAssertGreaterThan(step, 0, "Fixed navigation and footer must leave a usable viewport.")
            let hasFrame = choice.exists && !choice.frame.isEmpty
            if hasFrame && choice.frame.midY > top && choice.frame.midY < bottom {
                // A goal card can exceed the viewport at AX5; its activation point
                // must still be visible, and the selected value proves the tap.
                choice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                return
            }
            let delta = hasFrame ? max(-step, min(step, (top + bottom) / 2 - choice.frame.midY)) : -step
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: (top + bottom) / 2))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: delta)), withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTFail("Onboarding choice is unreachable: \(choice.debugDescription)")
    }
    private func captureGoalDescription(in app: XCUIApplication, goal: XCUIElement, orientation: String) {
        let description = goal.staticTexts["Start with languages I know."].firstMatch
        XCTAssertTrue(description.waitForExistence(timeout: 5), "Inspect the actual goal description child, not the combined button label.")
        for _ in 0..<12 {
            let top = app.navigationBars.firstMatch.frame.maxY + 8
            let bottom = app.buttons["onboarding.continue"].frame.minY - 8
            let frame = description.frame
            if !frame.isEmpty && frame.minY >= top && frame.maxY <= bottom { break }
            let step = min(140, (bottom - top) / 2 - 8)
            XCTAssertGreaterThan(step, 0)
            let delta = max(-step, min(step, (top + bottom) / 2 - frame.midY))
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: (top + bottom) / 2))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: delta)), withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTAssertFalse(description.frame.isEmpty)
        XCTAssertGreaterThanOrEqual(description.frame.minY, app.navigationBars.firstMatch.frame.maxY + 8)
        XCTAssertLessThanOrEqual(description.frame.maxY, app.buttons["onboarding.continue"].frame.minY - 8)
        XCTAssertEqual(goal.value as? String, "Selected")
        captureCompletion("goal-description-AX5-" + orientation, app: app, choice: description)
    }
    private func captureCompletion(_ name: String, app: XCUIApplication, choice: XCUIElement) {
        captureSettledLayout(name, app: app, elements: [choice])
        let geometry = XCTAttachment(string: "choice=\(choice.frame), label=\(choice.label), value=\(choice.value ?? "nil"), navigation=\(app.navigationBars.firstMatch.frame), footer=\(app.buttons["onboarding.continue"].frame), app=\(app.frame)")
        geometry.name = name + "-frames"; geometry.lifetime = .keepAlways; add(geometry)
    }
}
