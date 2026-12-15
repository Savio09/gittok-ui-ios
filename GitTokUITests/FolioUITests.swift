import XCTest

@MainActor final class FolioUITests: XCTestCase {
    private func application(server: String = "http://localhost:1", suite: String = UUID().uuidString) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = server
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.uitests.\(suite)"
        if let mode = URL(string: server)?.lastPathComponent, ["walkthrough", "walkthrough-failed"].contains(mode) {
            app.configureWalkthroughFixture(mode, id: suite)
        }
        return app
    }
    func testFolioNavigationAndInterests() {
        let app = application()
        app.launchForReturningUser()
        XCTAssertTrue(app.tabBars.buttons["Saved"].waitForExistence(timeout: 10))
        app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(app.staticTexts["No saved projects yet"].waitForExistence(timeout: 5))
        app.tabBars.buttons["You"].tap()
        app.buttons["profile.edit"].tap()
        XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 5)); app.buttons["onboarding.continue"].tap()
        app.buttons["onboarding.choice.TypeScript"].tap()
        for _ in 0..<4 { app.buttons["onboarding.continue"].tap() }
        app.buttons["profile.for-you"].tap()
        XCTAssertTrue(app.buttons["feed.for-you"].waitForExistence(timeout: 5))
        let ranking = app.buttons["How projects are ranked"]
        XCTAssertTrue(ranking.waitForExistence(timeout: 5))
        ranking.tap()
        XCTAssertTrue(app.buttons["Edit interests"].isHittable)
    }

    func testFirstRepositoryCanBeOpenedWithoutScrollingPastAnIntroduction() {
        let app = application(server: "http://127.0.0.1:18580/gittok")
        app.launchForReturningUser()
        let action = app.buttons["preview.open.cli/cli"]
        XCTAssertTrue(action.waitForExistence(timeout: 15))
        XCTAssertLessThanOrEqual(action.frame.maxY, app.tabBars.firstMatch.frame.minY)
        XCTAssertTrue(action.isHittable)
        let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        capture.name = "first-repository"
        capture.lifetime = .keepAlways
        add(capture)
        action.tap()
        XCTAssertTrue(app.staticTexts["Project preview"].waitForExistence(timeout: 8))
    }
    func testSavedProjectSurvivesRestartAndOpensFreshPreview() {
        let app = application(server: "http://127.0.0.1:18580/gittok")
        app.launchForReturningUser()
        let bookmark = app.buttons["save.cli/cli"]
        XCTAssertTrue(bookmark.waitForExistence(timeout: 15))
        bookmark.tap()
        app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons["saved.cli/cli"].waitForExistence(timeout: 5))
        app.terminate(); app.launchForReturningUser()
        app.tabBars.buttons["Saved"].tap()
        app.buttons["saved.cli/cli"].tap()
        XCTAssertTrue(app.staticTexts["Project preview"].waitForExistence(timeout: 10))
        let position = app.staticTexts["preview.position"]
        for _ in 0..<6 { if position.exists && position.frame.intersects(app.frame) { break }; app.swipeUp() }
        XCTAssertTrue(position.exists, app.debugDescription)
        XCTAssertEqual(app.buttons["save.cli/cli"].value as? String, "Saved")
        app.buttons["save.cli/cli"].tap()
        app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(app.staticTexts["No saved projects yet"].waitForExistence(timeout: 5))
    }
    func testFeedSourceShortcutLoadsActualEvidence() {
        let app = application(server: "http://127.0.0.1:18580/gittok")
        app.launchForReturningUser()
        let source = app.buttons["sources.cli/cli"]
        XCTAssertTrue(source.waitForExistence(timeout: 15))
        // XCTest may report a scrolled row as hittable while pinned chrome covers it.
        for _ in 0..<8 {
            let top = app.buttons["filter.All"].frame.maxY + 12
            let bottom = app.tabBars.firstMatch.frame.minY - 12
            if source.isHittable && source.frame.midY > top && source.frame.midY < bottom { break }
            let delta: CGFloat = source.frame.midY <= top ? 180 : -180
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.57))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: delta)))
        }
        source.tap()
        XCTAssertTrue(app.staticTexts["Project sources"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Evidence: Inferred"].exists)
        XCTAssertTrue(app.staticTexts["cmd/gen-docs/main.go"].exists)
    }
    func testVariableMediaPagesLoadImagesThroughHTTP() {
        continueAfterFailure = false
        let app = application(server: "http://127.0.0.1:18580/gittok/presentation")
        app.launchForReturningUser()
        let repo = app.buttons["repo.cli/cli"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15), "Presentation repository did not load")
        repo.tap()
        // Let navigation finish before asking XCTest to locate the async image.
        // The preview exposes its caption only after the image has decoded.
        let counter = app.staticTexts["preview.position"]
        XCTAssertTrue(counter.waitForExistence(timeout: 20), "Preview did not open")
        let parts = counter.label.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertGreaterThanOrEqual(Int(parts.last ?? "") ?? 0, 5)
        let image = app.otherElements["preview.image"]
        for page in 1...5 {
            let caption = "HTTP image transport fixture \(page)"
            let loaded = NSPredicate(format: "exists == true AND label == %@", caption)
            let ready = XCTNSPredicateExpectation(predicate: loaded, object: image)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, "Missing image on page \(page)")
            XCTAssertTrue(counter.label.hasPrefix("\(page) /"), "Image and page counter disagree on page \(page)")
            if page == 5 { break }
            let next = app.buttons["preview.next"]
            for _ in 0..<5 { if next.isHittable { break }; app.swipeUp() }
            XCTAssertTrue(next.isHittable, "Next is unreachable on page \(page)")
            next.tap()
        }
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "folio-variable-media-pages"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testLookupRetainsSharedNavigationAndSkipReturnsToDiscover() {
        let app = application(server: "http://127.0.0.1:18580/gittok")
        app.launchForReturningUser(); app.buttons["search.open"].tap()
        let lookup = app.buttons["lookup.open"]
        for _ in 0..<6 { if lookup.isHittable { break }; app.swipeUp() }
        lookup.tap()
        let input = app.textFields["lookup.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5)); input.tap(); input.typeText("cli/cli")
        app.buttons["lookup.submit"].tap()
        XCTAssertTrue(app.buttons["preview.next"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.tabBars.buttons["Saved"].exists)
        let skip = app.buttons["detail.skip"]
        for _ in 0..<12 { if skip.isHittable { break }; app.swipeUp() }
        skip.tap()
        XCTAssertTrue(app.tabBars.buttons["Discover"].isSelected)
        XCTAssertTrue(app.buttons["preview.next"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["search.open"].waitForExistence(timeout: 5))
    }
    func testCurrentPageEvidencePausesPlaybackAndSelectsItsOwnClaim() {
        let app = application(server: "http://127.0.0.1:18580/gittok")
        app.launchForReturningUser()
        let repo = app.buttons["repo.cli/cli"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15)); repo.tap()
        let title = app.staticTexts["preview.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        for _ in 0..<6 {
            if title.label == "Declared stack" { break }
            let next = app.buttons["preview.next"]
            for _ in 0..<6 { if next.isHittable { break }; app.swipeUp() }
            next.tap()
        }
        XCTAssertEqual(title.label, "Declared stack")
        XCTAssertGreaterThanOrEqual(title.frame.minY, app.buttons["BackButton"].frame.maxY, "Explicit source-page navigation returns to the readable page beginning.")
        XCTAssertTrue(title.isHittable)
        XCTAssertLessThan(title.frame.maxY, app.frame.maxY - 100)
        XCTAssertTrue(app.staticTexts["preview.reading-mode"].exists)
        XCTAssertFalse(app.buttons["preview.play"].exists)
        let source = app.buttons["source.fact.0"]
        for _ in 0..<8 {
            if source.isHittable && source.frame.minY > app.buttons["BackButton"].frame.maxY && source.frame.maxY < app.frame.maxY - 100 { break }
            if source.frame.minY <= app.buttons["BackButton"].frame.maxY { app.swipeDown() } else { app.swipeUp() }
        }
        XCTAssertTrue(source.isHittable)
        XCTAssertGreaterThan(source.frame.minY, app.buttons["BackButton"].frame.maxY)
        XCTAssertLessThan(source.frame.maxY, app.frame.maxY - 100)
        source.tap()
        XCTAssertTrue(app.staticTexts["Project sources"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Declares github.com/spf13/cobra"].exists)
        app.buttons["Close dialog"].tap()
        XCTAssertEqual(title.label, "Declared stack")
    }
    /// Explicit HTTP fixture verifies client presentation; no model or repository execution.
    func testAcceptedWalkthroughReplacesSourcePagesAndKeepsContextualEvidence() {
        let app = application(server: "http://127.0.0.1:18580/gittok/walkthrough")
        app.launchForReturningUser()
        let repo = app.buttons["repo.example/row-report"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15)); repo.tap()
        let story = app.staticTexts["preview.story"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        XCTAssertEqual(story.label, "This test project turns incoming rows into a report.")
        let counter = app.staticTexts["preview.position"]
        XCTAssertEqual(counter.label, "1 / 2")
        XCTAssertFalse(app.staticTexts["SOURCE OVERVIEW"].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "preview.image").firstMatch.exists)
        var attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "walkthrough-accepted-purpose"; attachment.lifetime = .keepAlways; add(attachment)
        let next = app.buttons["preview.next"]
        for _ in 0..<6 { if next.isHittable { break }; app.swipeUp() }
        next.tap()
        XCTAssertEqual(counter.label, "2 / 2")
        XCTAssertEqual(app.staticTexts["preview.title"].label, "One workflow")
        XCTAssertEqual(story.label, "A caller passes rows to Summarize.\n\nSummarize aggregates the rows into totals.\n\nThe totals become the returned report.")
        attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "walkthrough-accepted-workflow"; attachment.lifetime = .keepAlways; add(attachment)
        XCTAssertTrue(app.staticTexts["preview.reading-mode"].exists)
        XCTAssertFalse(app.buttons["preview.play"].exists)
        let source = app.buttons["preview.sources"]
        for _ in 0..<6 { if source.isHittable { break }; app.swipeDown() }
        source.tap()
        XCTAssertTrue(app.staticTexts["A caller passes rows to Summarize."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["report.go"].exists)
        XCTAssertTrue(app.staticTexts["L2-2"].exists)
        XCTAssertTrue(app.staticTexts["Evidence: Inferred"].exists)
        XCTAssertTrue(app.staticTexts["Not executed"].exists)
        app.buttons["evidence.claim.2"].tap()
        XCTAssertTrue(app.staticTexts["Summarize aggregates the rows into totals."].exists)
        XCTAssertTrue(app.staticTexts["L3-3"].exists)
        app.buttons["evidence.claim.3"].tap()
        XCTAssertTrue(app.staticTexts["The totals become the returned report."].exists)
        XCTAssertTrue(app.staticTexts["L4-4"].exists)
        app.buttons["Close dialog"].tap()
        XCTAssertEqual(counter.label, "2 / 2")
        XCTAssertEqual(app.staticTexts["preview.title"].label, "One workflow")
    }

    func testBackgroundingAcceptedWalkthroughPreservesSelectedPage() {
        let app = application(server: "http://127.0.0.1:18580/gittok/walkthrough")
        app.launchForReturningUser()
        let repo = app.buttons["repo.example/row-report"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15)); repo.tap()
        let story = app.staticTexts["preview.story"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        let next = app.buttons["preview.next"]
        for _ in 0..<6 { if next.isHittable { break }; app.swipeUp() }
        next.tap()
        XCTAssertEqual(app.staticTexts["preview.position"].label, "2 / 2")
        let workflow = "A caller passes rows to Summarize.\n\nSummarize aggregates the rows into totals.\n\nThe totals become the returned report."
        XCTAssertEqual(story.label, workflow)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["preview.position"].label, "2 / 2")
        XCTAssertEqual(story.label, workflow)
        XCTAssertEqual(app.staticTexts["preview.title"].label, "One workflow")
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = "walkthrough-foreground-retains-workflow"; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testFailedWalkthroughStatusAppearsBeforeSourcePreview() {
        let app = application(server: "http://127.0.0.1:18580/gittok/walkthrough-failed")
        app.launchForReturningUser()
        let card = app.buttons["repo.example/row-report"]
        XCTAssertTrue(card.waitForExistence(timeout: 15)); card.tap()
        let message = app.staticTexts["walkthrough.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        XCTAssertTrue(message.isHittable, "Generation failure must be visible without scrolling past the source preview.")
        XCTAssertLessThan(message.frame.minY, app.staticTexts["preview.title"].frame.minY)
    }

}

/// Synthetic account transitions on the runner-created simulator; no Clerk/provider configured.
@MainActor final class WalkthroughCompositionUITests: XCTestCase {
    private func application(_ mode: String = "paused") throws -> (XCUIApplication, URL) {
        let environment = ProcessInfo.processInfo.environment
        let isolation = try XCTUnwrap(environment["GITTOK_OFFLINE_RUN"] ?? environment["TEST_RUNNER_GITTOK_OFFLINE_RUN"], "Use scripts/test-ios.sh for isolated session fixtures")
        let id = UUID().uuidString.lowercased()
        let url = URL(string: "http://127.0.0.1:18580/gittok/owner/\(id)/\(mode)")!
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_OFFLINE_RUN"] = isolation
        app.launchEnvironment["GITTOK_SESSION_FIXTURE"] = id
        app.launchEnvironment["GITTOK_BASE_URL"] = url.absoluteString
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.uitests.\(id)"
        return (app, url)
    }
    private func metrics(_ url: URL) async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: url.appendingPathComponent("fixture/metrics"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<10 { if element.isHittable { return }; app.swipeUp() }
    }
    private func openProject(_ app: XCUIApplication) {
        let repo = app.buttons["repo.cli/cli"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15)); repo.tap()
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 10))
    }
    private func fixtureControl(_ endpoint: URL, _ name: String) async throws -> [String: Any] {
        var request = URLRequest(url: endpoint.appendingPathComponent("fixture/" + name)); request.httpMethod = "POST"
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    func testOpeningRepositoryDeliversWalkthroughAfterInterruptedStatusRead() async throws {
        let (app, endpoint) = try application("ready")
        _ = try await fixtureControl(endpoint, "interrupt-status")
        app.launchForReturningUser()
        openProject(app)
        XCTAssertTrue(app.staticTexts["preview.story"].waitForExistence(timeout: 15))
        let delivered = try await metrics(endpoint)
        XCTAssertEqual(delivered["posts"] as? Int, 1)
        XCTAssertEqual(delivered["gets"] as? Int, 2)
        XCTAssertEqual((delivered["keys"] as? [String])?.count, 1)
    }

    func testHistoricalPaidWithdrawalPreservesNewerSavedThroughActualViewCallbacks() async throws {
        let (app, endpoint) = try application("paid-withdrawal")
        app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.staticTexts["preview.story"].waitForExistence(timeout: 10))
        app.buttons["save.cli/cli"].tap()
        app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons["saved.cli/cli"].waitForExistence(timeout: 5))
        _ = try await fixtureControl(endpoint, "newer-source")
        _ = try await fixtureControl(endpoint, "arm-withdrawal")
        app.buttons["saved.cli/cli"].tap()
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 10))
        let deadline = Date().addingTimeInterval(5)
        var pending = try await metrics(endpoint)
        while pending["gets"] as? Int != 1 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50)); pending = try await metrics(endpoint)
        }
        XCTAssertEqual(pending["gets"] as? Int, 1)
        let released = try await fixtureControl(endpoint, "release-withdrawal")
        XCTAssertEqual(released["released"] as? Int, 1)
        // Returning to the old detail processes its withdrawal-caused source fallback callback.
        app.tabBars.buttons["Discover"].tap()
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["preview.story"].exists)
        app.terminate(); app.launchForReturningUser(); app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons["saved.cli/cli"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["New independent source survives historical withdrawal"].exists)
        XCTAssertFalse(app.staticTexts["Withdrawal fixture accepted paid description"].exists)
        let after = try await metrics(endpoint)
        XCTAssertEqual(after["posts"] as? Int, 1)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "newer-source-saved-after-historical-withdrawal"; shot.lifetime = .keepAlways; add(shot)
    }

    func testConcreteWithdrawalClosesCopiedPaidEvidenceAndPersistsSourceSaved() async throws {
        // Includes the initial cold launch and a second launch to verify persistence.
        executionTimeAllowance = 180
        continueAfterFailure = false
        let (app, endpoint) = try application("paid-withdrawal")
        app.launchForReturningUser(); openProject(app)
        let story = app.staticTexts["preview.story"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        let bookmark = app.buttons["save.cli/cli"]
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5)); bookmark.tap()
        XCTAssertEqual(bookmark.value as? String, "Saved")
        let before = try await metrics(endpoint)
        XCTAssertEqual(before["posts"] as? Int, 1)
        // The peer GET has a real 20-second network deadline. Finish scrolling
        // before it starts and attach the captured image after releasing it.
        let evidenceButton = app.buttons["preview.sources"]
        reveal(evidenceButton, in: app)
        XCTAssertTrue(evidenceButton.isHittable)
        _ = try await fixtureControl(endpoint, "arm-withdrawal")
        action("observe-paid-peer", app)
        let deadline = Date().addingTimeInterval(5)
        var pending = try await metrics(endpoint)
        while pending["gets"] as? Int != 1 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50)); pending = try await metrics(endpoint)
        }
        XCTAssertEqual(pending["gets"] as? Int, 1)
        evidenceButton.tap()
        let sheet = app.otherElements["evidence.sheet"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "Ordinary evidence opening must preserve its paid copy")
        let snapshot = XCUIScreen.main.screenshot()
        let released = try await fixtureControl(endpoint, "release-withdrawal")
        let opened = XCTAttachment(screenshot: snapshot)
        opened.name = "paid-evidence-before-concrete-withdrawal"
        opened.lifetime = .keepAlways
        add(opened)
        XCTAssertEqual(released["released"] as? Int, 1)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 10), "Withdrawal must dismiss the copied evidence")
        XCTAssertFalse(story.exists, "The invalid paid story must not return after copied sheet dismissal")
        XCTAssertTrue(app.staticTexts["preview.title"].exists)
        let after = try await metrics(endpoint)
        XCTAssertEqual(after["posts"] as? Int, 1)
        XCTAssertEqual(after["keys"] as? [String], before["keys"] as? [String])
        let withdrawn = XCTAttachment(screenshot: app.screenshot()); withdrawn.name = "independent-source-after-paid-withdrawal"; withdrawn.lifetime = .keepAlways; add(withdrawn)
        app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons["saved.cli/cli"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Withdrawal fixture accepted paid description"].exists)
        app.terminate(); app.launchForReturningUser(); app.tabBars.buttons["Saved"].tap()
        XCTAssertTrue(app.buttons["saved.cli/cli"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Withdrawal fixture accepted paid description"].exists, "Exact reconciliation must persist without remounting the old detail")
    }

    func testDeliberateOpenUsesDurableReceiptAndExplicitResume() async throws {
        let (app, endpoint) = try application(); app.launchForReturningUser(); openProject(app)
        let resume = app.buttons["walkthrough.resume"]
        guard resume.waitForExistence(timeout: 10) else { XCTFail("Actual owner must expose paused receipt beside source"); return }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "synthetic-offline-source-and-recovery-controls"; screenshot.lifetime = .keepAlways; add(screenshot)
        XCTAssertFalse(app.buttons["walkthrough.retry"].exists)
        let before = try await metrics(endpoint); XCTAssertEqual(before["posts"] as? Int, 1)
        reveal(resume, in: app); resume.tap()
        let deadline = Date().addingTimeInterval(5)
        var after = try await metrics(endpoint)
        while after["gets"] as? Int != 1 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)); after = try await metrics(endpoint) }
        XCTAssertEqual(after["posts"] as? Int, 1); XCTAssertEqual(after["gets"] as? Int, 1)
        XCTAssertEqual(before["keys"] as? [String], after["keys"] as? [String])
        XCTAssertTrue(app.staticTexts["preview.title"].exists)
    }
    private func action(_ value: String, _ app: XCUIApplication) {
        app.buttons["fixture.controls"].tap()
        let button = app.buttons["fixture." + value]
        XCTAssertTrue(button.waitForExistence(timeout: 3)); button.tap()
    }
    private func waitState(_ contains: String, _ app: XCUIApplication) {
        let state = app.staticTexts["fixture.state"]
        XCTAssertTrue(NSPredicate(format: "label CONTAINS %@", contains).evaluate(with: state) ||
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", contains), object: state)], timeout: 5) == .completed)
    }
    func testNilRenewAndStaleSignOutPreserveSourcePageAndDoNotResume() async throws {
        let (app, endpoint) = try application(); app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 10))
        let bookmark = app.buttons["save.cli/cli"]
        bookmark.tap(); XCTAssertEqual(bookmark.value as? String, "Saved")
        let next = app.buttons["preview.next"]; reveal(next, in: app); next.tap()
        let position = app.staticTexts["preview.position"].label
        action("nil", app); waitState("nil/", app)
        XCTAssertNotEqual(bookmark.value as? String, "Saved", "Current guest preferences replace account preferences independently")
        XCTAssertTrue(app.staticTexts["preview.title"].exists)
        XCTAssertEqual(app.staticTexts["preview.position"].label, position)
        action("renew", app); waitState("B/active", app)
        XCTAssertEqual(bookmark.value as? String, "Saved")
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 5))
        let renewed = try await metrics(endpoint)
        XCTAssertEqual(renewed["gets"] as? Int, 1, "New eligible visible B subscription may observe the same receipt")
        action("old-signout", app); action("deleted", app); action("reconcile", app)
        XCTAssertEqual(app.staticTexts["preview.position"].label, position)
        let result = try await metrics(endpoint)
        XCTAssertEqual(result["sources"] as? Int, 1); XCTAssertEqual(result["posts"] as? Int, 1); XCTAssertEqual(result["gets"] as? Int, renewed["gets"] as? Int)
        action("different", app); waitState("C/active", app)
        XCTAssertTrue(app.buttons["repo.cli/cli"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["preview.title"].exists)
    }
    func testFailedSignOutRemainsDisarmedUntilExplicitResumeEvenBeforeCallback() async throws {
        let (app, endpoint) = try application(); app.launchForReturningUser()
        action("hold-token", app); openProject(app); waitState("token-wait", app)
        action("fail-signout", app); waitState("disarmed", app)
        action("release-token", app); action("reconcile", app)
        let resume = app.buttons["walkthrough.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5)); XCTAssertTrue(resume.isEnabled)
        let beforeResume = try await metrics(endpoint); XCTAssertEqual(beforeResume["posts"] as? Int, 0)
        reveal(resume, in: app); resume.tap()
        waitState("/armed/", app)
        let deadline = Date().addingTimeInterval(5)
        while try await metrics(endpoint)["posts"] as? Int == 0 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let afterResume = try await metrics(endpoint); XCTAssertEqual(afterResume["posts"] as? Int, 1)
    }
    func testOldSignOutCompletionCannotRevokeNewSessionAndRestartUsesGET() async throws {
        let (app, endpoint) = try application(); app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 10))
        action("hold-signout", app); waitState("disarmed", app)
        action("renew", app); waitState("B/active", app)
        action("finish-signout", app); action("old-signout", app)
        XCTAssertTrue(app.staticTexts["preview.title"].exists); waitState("B/active", app)
        let before = try await metrics(endpoint); XCTAssertEqual(before["posts"] as? Int, 1)
        app.terminate(); app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 10))
        let after = try await metrics(endpoint)
        XCTAssertEqual(after["posts"] as? Int, 1); XCTAssertEqual(after["gets"] as? Int, 1)
        XCTAssertEqual(after["keys"] as? [String], before["keys"] as? [String])
    }
    func testSourceRetryAndRefreshFailureDoNotResumeReceipt() async throws {
        let (app, endpoint) = try application("retry"); app.launchForReturningUser()
        let repo = app.buttons["repo.cli/cli"]; XCTAssertTrue(repo.waitForExistence(timeout: 15)); repo.tap()
        let retry = app.buttons["detail.retry"]; XCTAssertTrue(retry.waitForExistence(timeout: 5)); retry.tap()
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 10))
        let refresh = app.buttons["detail.refresh"]; reveal(refresh, in: app); refresh.tap()
        XCTAssertTrue(app.staticTexts["detail.refresh-error"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["preview.title"].exists)
        let after = try await metrics(endpoint)
        XCTAssertEqual(after["sources"] as? Int, 3); XCTAssertEqual(after["posts"] as? Int, 1); XCTAssertEqual(after["gets"] as? Int, 0)
    }

    func testSavedIdentityMismatchExplainsWithoutResumeAndKeepsSources() async throws {
        let (app, endpoint) = try application("identity-mismatch"); app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 10))
        let before = try await metrics(endpoint)
        let refresh = app.buttons["detail.refresh"]
        reveal(refresh, in: app); refresh.tap()
        let explanation = app.staticTexts["walkthrough.identity-mismatch"]
        XCTAssertTrue(explanation.waitForExistence(timeout: 5))
        XCTAssertEqual(explanation.label, "The saved walkthrough belongs to a different repository than this source preview. You can keep reading sources.")
        XCTAssertEqual(app.staticTexts.matching(identifier: "walkthrough.identity-mismatch").count, 1)
        XCTAssertFalse(app.buttons["walkthrough.resume"].exists); XCTAssertFalse(app.otherElements["walkthrough.progress"].exists)
        XCTAssertTrue(app.staticTexts["preview.title"].exists)
        action("fail-signout", app); waitState("disarmed", app)
        XCTAssertTrue(explanation.exists); XCTAssertFalse(app.buttons["walkthrough.resume"].exists)
        reveal(refresh, in: app); refresh.tap()
        XCTAssertTrue(app.staticTexts["detail.refresh-error"].waitForExistence(timeout: 5))
        XCTAssertTrue(explanation.exists); XCTAssertFalse(app.buttons["walkthrough.resume"].exists)
        let mismatch = try await metrics(endpoint)
        XCTAssertEqual(mismatch["posts"] as? Int, 1); XCTAssertEqual(mismatch["gets"] as? Int, 0)
        XCTAssertEqual(mismatch["keys"] as? [String], before["keys"] as? [String])
        for _ in 0..<8 { if explanation.isHittable { break }; app.swipeDown() }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "saved-identity-mismatch-source-retained"; screenshot.lifetime = .keepAlways; add(screenshot)
        reveal(refresh, in: app); refresh.tap()
        let resume = app.buttons["walkthrough.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5)); XCTAssertFalse(explanation.exists)
        let cleared = try await metrics(endpoint); XCTAssertEqual(cleared["gets"] as? Int, 0)
        for _ in 0..<8 { if resume.isHittable { break }; app.swipeDown() }
        resume.tap()
        let deadline = Date().addingTimeInterval(5)
        var after = try await metrics(endpoint)
        while after["gets"] as? Int != 1 && Date() < deadline { try await Task.sleep(for: .milliseconds(100)); after = try await metrics(endpoint) }
        XCTAssertEqual(after["gets"] as? Int, 1); XCTAssertEqual(after["posts"] as? Int, 1)
        XCTAssertEqual(after["keys"] as? [String], before["keys"] as? [String])
    }

    func testEstablishedAbsenceShowsSourceAndRetryNeverInitializes() async throws {
        let env = ProcessInfo.processInfo.environment
        guard (env["GITTOK_EMPTY_STORE"] ?? env["TEST_RUNNER_GITTOK_EMPTY_STORE"]) == "1" else {
            throw XCTSkip("Run this selector alone using scripts/test-ios.sh for a fresh isolated container")
        }
        let (app, endpoint) = try application(); app.launchEnvironment["GITTOK_EMPTY_STORE"] = "1"
        app.launchForReturningUser(); openProject(app)
        let retry = app.buttons["walkthrough.storage-retry"]
        guard retry.waitForExistence(timeout: 5) else { XCTFail("Registered detail must expose the established-store refusal and safe retry"); return }
        XCTAssertTrue(app.staticTexts["walkthrough.storage-error"].exists)
        action("fail-signout", app); waitState("disarmed", app)
        reveal(retry, in: app); retry.tap()
        XCTAssertTrue(app.staticTexts["walkthrough.storage-error"].waitForExistence(timeout: 5))
        waitState("disarmed", app); XCTAssertTrue(app.staticTexts["preview.title"].exists)
        let result = try await metrics(endpoint)
        XCTAssertEqual(result["posts"] as? Int, 0); XCTAssertEqual(result["gets"] as? Int, 0)
    }
    func testInactiveSessionAtTokenReturnPreventsPostWithoutEvent() async throws {
        let (app, endpoint) = try application(); app.launchForReturningUser()
        action("hold-token", app); openProject(app); waitState("token-wait", app)
        action("inactive-silent", app); action("release-token-silent", app)
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["walkthrough.resume"].isEnabled)
        let result = try await metrics(endpoint); XCTAssertEqual(result["posts"] as? Int, 0)
        action("active", app)
        let resume = app.buttons["walkthrough.resume"]; reveal(resume, in: app); resume.tap()
        let deadline = Date().addingTimeInterval(5)
        while try await metrics(endpoint)["posts"] as? Int == 0 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let after = try await metrics(endpoint); XCTAssertEqual(after["posts"] as? Int, 1)
    }

    func testNewGuestOriginRouteNeverUpgradesAndInvalidFixtureIsSourceOnly() async throws {
        for invalid in [false, true] {
            let (app, endpoint) = try application()
            if invalid { app.launchEnvironment["GITTOK_OFFLINE_RUN"] = UUID().uuidString }
            app.launchForReturningUser()
            if !invalid { action("nil", app) }
            openProject(app)
            if !invalid { action("renew", app) }
            else { XCTAssertFalse(app.buttons["fixture.controls"].exists) }
            XCTAssertFalse(app.buttons["walkthrough.resume"].exists)
            XCTAssertFalse(app.buttons["walkthrough.storage-retry"].exists)
            let result = try await metrics(endpoint)
            XCTAssertEqual(result["posts"] as? Int, 0); XCTAssertEqual(result["gets"] as? Int, 0)
            app.terminate()
        }
    }
    func testTwoTabRoutesShareSavedActionWhileRetainingTheirSourcePages() async throws {
        let (app, endpoint) = try application(); app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 10))
        app.buttons["save.cli/cli"].tap()
        let next = app.buttons["preview.next"]; reveal(next, in: app); next.tap()
        let position = app.staticTexts["preview.position"].label
        app.tabBars.buttons["Saved"].tap()
        let saved = app.buttons["saved.cli/cli"]; XCTAssertTrue(saved.waitForExistence(timeout: 5)); saved.tap()
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 5))
        app.tabBars.buttons["Discover"].tap()
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["preview.position"].label, position)
        // Returning to Discover rechecks sources without creating another paid action.
        let result = try await waitForSourceCount(3, at: endpoint)
        XCTAssertEqual(result["posts"] as? Int, 1); XCTAssertEqual((result["keys"] as? [String])?.count, 1)
    }

    private func waitForSourceCount(_ count: Int, at endpoint: URL) async throws -> [String: Any] {
        let deadline = Date().addingTimeInterval(5)
        var result = try await metrics(endpoint)
        while (result["sources"] as? Int ?? 0) < count && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50)); result = try await metrics(endpoint)
        }
        XCTAssertEqual(result["sources"] as? Int, count)
        return result
    }
    func testGuestNavigationReturnChecksSourceButEvidenceCloseDoesNot() async throws {
        let (app, endpoint) = try application(); app.launchEnvironment["GITTOK_PAID_FIXTURE"] = "0"
        app.launchForReturningUser(); openProject(app); action("nil", app)
        let next = app.buttons["preview.next"]; reveal(next, in: app); next.tap()
        let position = app.staticTexts["preview.position"].label, title = app.staticTexts["preview.title"].label
        let sources = app.buttons["detail.sources"]; reveal(sources, in: app); sources.tap()
        let sheet = app.otherElements["evidence.sheet"]; XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        let top = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
        top.press(forDuration: 0.1, thenDragTo: sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        await fulfillment(of: [expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: sheet)], timeout: 5)
        let afterEvidence = try await metrics(endpoint); XCTAssertEqual(afterEvidence["sources"] as? Int, 1)
        app.tabBars.buttons["Saved"].tap(); app.tabBars.buttons["Discover"].tap()
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5))
        let returned = try await waitForSourceCount(2, at: endpoint)
        XCTAssertEqual(returned["posts"] as? Int, 0); XCTAssertEqual(returned["gets"] as? Int, 0)
        XCTAssertEqual(returned["keys"] as? [String], [])
        XCTAssertEqual(app.staticTexts["preview.position"].label, position); XCTAssertEqual(app.staticTexts["preview.title"].label, title)
    }
    private let sourceCopyRecheckMessage = "Check sources to view this saved project."
    private let sourceCopyFreshDescription = "New independent source survives historical withdrawal"
    private func captureSourceCopy(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }
    private func tapSourceCopyControl(_ element: XCUIElement, in app: XCUIApplication) throws {
        guard element.waitForExistence(timeout: 5) else {
            XCTFail("Missing source-copy control: \(element)"); throw NSError(domain: "SourceCopyUITest", code: 1)
        }
        for _ in 0..<8 {
            let frame = element.frame, bounds = app.frame
            let top = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY + 4 : bounds.minY + 4
            let bottom = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY - 4 : bounds.maxY - 4
            if frame.width > 0 && frame.height > 0 && frame.minY >= top && frame.maxY <= bottom
                && frame.minX >= bounds.minX && frame.maxX <= bounds.maxX {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); return
            }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: frame.midY < top ? 250 : -250)))
        }
        XCTFail("Control never entered the visible viewport: \(element.frame)")
        throw NSError(domain: "SourceCopyUITest", code: 2)
    }
    private func heldSourceCopyRow(_ app: XCUIApplication, screenshot: String) -> Bool {
        let row = app.buttons["saved.cli/cli"]
        guard row.waitForExistence(timeout: 5) else { XCTFail("The bookmark must remain saved"); return false }
        let held = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", sourceCopyRecheckMessage), object: row)], timeout: 5) == .completed
        captureSourceCopy(screenshot, app)
        XCTAssertTrue(held, "Saved must expose only the bookmark and recheck message: \(row.label)")
        XCTAssertFalse(row.label.contains("Withdrawal fixture accepted paid description"))
        XCTAssertEqual(app.buttons["save.cli/cli"].value as? String, "Saved")
        return held
    }
    private func assertSourceCopyPaidTraffic(_ actual: [String: Any], equals expected: [String: Any]) {
        XCTAssertEqual(actual["posts"] as? Int, expected["posts"] as? Int)
        XCTAssertEqual(actual["gets"] as? Int, expected["gets"] as? Int)
        XCTAssertEqual(actual["keys"] as? [String], expected["keys"] as? [String])
    }
    func testSourceCopyDenialWithdrawsPaidEvidenceAndRetainedPeer() async throws {
        let (app, endpoint) = try application("paid-withdrawal"); defer { app.terminate() }
        app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.staticTexts["preview.story"].waitForExistence(timeout: 10))
        app.buttons["save.cli/cli"].tap()
        app.tabBars.buttons["Saved"].tap()
        try tapSourceCopyControl(app.buttons["saved.cli/cli"], in: app)
        XCTAssertTrue(app.staticTexts["preview.story"].waitForExistence(timeout: 10))
        let twoRoutes = try await waitForSourceCount(2, at: endpoint)
        XCTAssertEqual(twoRoutes["posts"] as? Int, 1)
        _ = try await fixtureControl(endpoint, "hold-source")
        app.tabBars.buttons["Discover"].tap()
        _ = try await waitForSourceCount(3, at: endpoint)
        try tapSourceCopyControl(app.buttons["preview.sources"], in: app)
        let sheet = app.otherElements["evidence.sheet"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        captureSourceCopy("source-copy-paid-evidence-before-denial", app)
        let before = try await metrics(endpoint)
        let released = try await fixtureControl(endpoint, "release-source-denied")
        XCTAssertEqual(released["released"] as? Int, 1)
        await fulfillment(of: [expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: sheet)], timeout: 5)
        XCTAssertTrue(app.staticTexts["This repository preview is unavailable at this address."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["preview.story"].exists); XCTAssertFalse(app.staticTexts["preview.title"].exists)
        captureSourceCopy("source-copy-current-paid-route-denied", app)
        // The peer's next request stays pending: its own response cannot explain hidden content.
        _ = try await fixtureControl(endpoint, "hold-source")
        app.tabBars.buttons["Saved"].tap()
        _ = try await waitForSourceCount(4, at: endpoint)
        let peerHidden = app.staticTexts["This repository preview is unavailable at this address."].waitForExistence(timeout: 5)
        captureSourceCopy("source-copy-peer-hidden-before-own-check-completes", app)
        XCTAssertTrue(peerHidden, "A retained matching peer must not keep its old paid presentation")
        XCTAssertFalse(app.staticTexts["preview.story"].exists); XCTAssertFalse(app.staticTexts["preview.title"].exists)
        let pending = try await metrics(endpoint); assertSourceCopyPaidTraffic(pending, equals: before)
        _ = try await fixtureControl(endpoint, "release-source-denied")
        guard peerHidden else { return }
        app.navigationBars.buttons.firstMatch.tap()
        _ = heldSourceCopyRow(app, screenshot: "source-copy-paid-bookmark-retained")
    }
    func testSourceCopyGuestHoldSurvivesRelaunchAnd503ThenFreshRetry() async throws {
        let (app, endpoint) = try application("paid-withdrawal"); defer { app.terminate() }
        app.launchEnvironment["GITTOK_PAID_FIXTURE"] = "0"
        app.launchForReturningUser(); action("nil", app); waitState("nil/", app); openProject(app)
        app.buttons["save.cli/cli"].tap()
        _ = try await fixtureControl(endpoint, "source-unavailable")
        XCUIDevice.shared.press(.home); app.activate()
        _ = try await waitForSourceCount(2, at: endpoint)
        XCTAssertTrue(app.staticTexts["This repository preview is unavailable at this address."].waitForExistence(timeout: 5))
        app.tabBars.buttons["Saved"].tap()
        guard heldSourceCopyRow(app, screenshot: "source-copy-guest-held-before-relaunch") else { return }
        _ = try await fixtureControl(endpoint, "source-transient")
        app.terminate(); app.launchForReturningUser(); action("nil", app); waitState("nil/", app)
        app.tabBars.buttons["Saved"].tap()
        guard heldSourceCopyRow(app, screenshot: "source-copy-guest-held-after-relaunch") else { return }
        try tapSourceCopyControl(app.buttons["saved.cli/cli"], in: app)
        _ = try await waitForSourceCount(3, at: endpoint)
        let retry = app.buttons["detail.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        await fulfillment(of: [expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: retry)], timeout: 5)
        XCTAssertTrue(app.staticTexts["This repository preview is unavailable at this address."].exists)
        XCTAssertFalse(app.staticTexts["preview.title"].exists); XCTAssertFalse(app.staticTexts["preview.story"].exists)
        captureSourceCopy("source-copy-guest-503-retains-hold", app)
        _ = try await fixtureControl(endpoint, "newer-source")
        _ = try await fixtureControl(endpoint, "recover-source")
        try tapSourceCopyControl(retry, in: app)
        _ = try await waitForSourceCount(4, at: endpoint)
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5)); XCTAssertFalse(app.staticTexts["preview.story"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        let row = app.buttons["saved.cli/cli"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        await fulfillment(of: [expectation(for: NSPredicate(format: "label CONTAINS %@", sourceCopyFreshDescription), evaluatedWith: row)], timeout: 5)
        XCTAssertFalse(row.label.contains(sourceCopyRecheckMessage))
        XCTAssertEqual(app.buttons["save.cli/cli"].value as? String, "Saved")
        captureSourceCopy("source-copy-guest-fresh-bytes-replace-held-bookmark", app)
        let after = try await metrics(endpoint)
        XCTAssertEqual(after["posts"] as? Int, 0); XCTAssertEqual(after["gets"] as? Int, 0); XCTAssertEqual(after["keys"] as? [String], [])
    }
    func testSourceCopySavedOriginRetiresOnPreferencesReplacementAndRequiresReselection() async throws {
        let (app, endpoint) = try application("paid-withdrawal"); defer { app.terminate() }
        app.launchEnvironment["GITTOK_PAID_FIXTURE"] = "0"
        app.launchForReturningUser(); openProject(app)
        app.buttons["save.cli/cli"].tap()
        app.tabBars.buttons["Saved"].tap()
        try tapSourceCopyControl(app.buttons["saved.cli/cli"], in: app)
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5))
        _ = try await waitForSourceCount(2, at: endpoint)
        // These real account transitions execute FolioAppShell's preferences replacement.
        // A connection-only fixture action would not reconstruct preferences.
        action("nil", app); waitState("nil/", app)
        XCTAssertTrue(app.staticTexts["No saved projects yet"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["preview.title"].exists)
        action("renew", app); waitState("B/active", app)
        let row = app.buttons["saved.cli/cli"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["preview.title"].exists)
        XCTAssertEqual(app.buttons["save.cli/cli"].value as? String, "Saved")
        captureSourceCopy("source-copy-stale-saved-route-retired-before-reselection", app)
        let before = try await metrics(endpoint)
        XCTAssertEqual(before["sources"] as? Int, 2, "Replacing preferences must not silently reopen the old Saved route")
        try tapSourceCopyControl(row, in: app)
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5))
        let after = try await waitForSourceCount(3, at: endpoint)
        XCTAssertEqual(after["sources"] as? Int, 3)
        XCTAssertEqual(after["posts"] as? Int, 0); XCTAssertEqual(after["gets"] as? Int, 0)
        captureSourceCopy("source-copy-fresh-saved-selection-after-preferences-replacement", app)
    }
    func testSourceCopyHeldRouteRenewalRetainsDenialAndExplicitResumeLatch() async throws {
        let (app, endpoint) = try application("paid-withdrawal"); defer { app.terminate() }
        app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.staticTexts["preview.story"].waitForExistence(timeout: 10))
        app.buttons["save.cli/cli"].tap()
        _ = try await fixtureControl(endpoint, "source-unavailable")
        XCUIDevice.shared.press(.home); app.activate()
        _ = try await waitForSourceCount(2, at: endpoint)
        let denied = app.staticTexts["This repository preview is unavailable at this address."]
        XCTAssertTrue(denied.waitForExistence(timeout: 5))
        let before = try await metrics(endpoint)
        action("nil", app); waitState("nil/", app)
        XCTAssertTrue(denied.exists); XCTAssertFalse(app.staticTexts["preview.title"].exists)
        action("renew", app); waitState("B/active", app)
        XCTAssertTrue(denied.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["preview.story"].exists)
        XCTAssertFalse(app.buttons["walkthrough.resume"].exists)
        let renewed = try await metrics(endpoint)
        XCTAssertEqual(renewed["sources"] as? Int, 2)
        assertSourceCopyPaidTraffic(renewed, equals: before)
        captureSourceCopy("source-copy-held-route-after-nil-and-renew", app)
        _ = try await fixtureControl(endpoint, "newer-source")
        _ = try await fixtureControl(endpoint, "recover-source")
        try tapSourceCopyControl(app.buttons["detail.retry"], in: app)
        _ = try await waitForSourceCount(3, at: endpoint)
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["preview.story"].exists)
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 5))
        captureSourceCopy("source-copy-renewed-held-route-fresh-source-still-requires-resume", app)
        let after = try await metrics(endpoint); assertSourceCopyPaidTraffic(after, equals: before)
    }
    func testSourceCopyOriginlessPendingAnd503CreateNoPaidDemand() async throws {
        let (app, endpoint) = try application("paid-withdrawal"); defer { app.terminate() }
        app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.staticTexts["preview.story"].waitForExistence(timeout: 10))
        app.buttons["save.cli/cli"].tap()
        _ = try await fixtureControl(endpoint, "source-unavailable")
        XCUIDevice.shared.press(.home); app.activate()
        _ = try await waitForSourceCount(2, at: endpoint)
        XCTAssertTrue(app.staticTexts["This repository preview is unavailable at this address."].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        let before = try await metrics(endpoint)
        _ = try await fixtureControl(endpoint, "hold-source")
        // Deliberately open from Discover, carrying no Saved-origin authority.
        try tapSourceCopyControl(app.buttons["repo.cli/cli"], in: app)
        _ = try await waitForSourceCount(3, at: endpoint)
        let pending = try await metrics(endpoint)
        assertSourceCopyPaidTraffic(pending, equals: before)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "detail.loading").firstMatch.waitForExistence(timeout: 5))
        captureSourceCopy("source-copy-originless-source-pending-without-paid-demand", app)
        XCTAssertFalse(app.staticTexts["preview.story"].exists); XCTAssertFalse(app.staticTexts["preview.title"].exists)
        let retry = app.buttons["detail.retry"]
        // Assertions do not short-circuit: release the pending request even on baseline failure.
        let released = try await fixtureControl(endpoint, "release-source-transient")
        XCTAssertEqual(released["released"] as? Int, 1)
        let hidden = retry.waitForExistence(timeout: 5)
        captureSourceCopy("source-copy-originless-503-must-not-restore-paid-copy", app)
        XCTAssertTrue(hidden, "An unverified source response must retain an honest source retry without paid presentation")
        XCTAssertFalse(app.staticTexts["preview.story"].exists); XCTAssertFalse(app.staticTexts["preview.title"].exists)
        XCTAssertFalse(app.buttons["walkthrough.resume"].exists)
        let after = try await metrics(endpoint)
        assertSourceCopyPaidTraffic(after, equals: before)
        app.tabBars.buttons["Saved"].tap()
        _ = heldSourceCopyRow(app, screenshot: "source-copy-originless-failure-keeps-held-bookmark")
    }
    func testSourceCopyPaidSavedRecoveryRequiresExplicitResume() async throws {
        executionTimeAllowance = 180
        let (app, endpoint) = try application("paid-withdrawal"); defer { app.terminate() }
        app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.staticTexts["preview.story"].waitForExistence(timeout: 10))
        app.buttons["save.cli/cli"].tap()
        let before = try await metrics(endpoint)
        _ = try await fixtureControl(endpoint, "source-unavailable")
        XCUIDevice.shared.press(.home); app.activate()
        _ = try await waitForSourceCount(2, at: endpoint)
        XCTAssertTrue(app.staticTexts["This repository preview is unavailable at this address."].waitForExistence(timeout: 5))
        app.tabBars.buttons["Saved"].tap()
        guard heldSourceCopyRow(app, screenshot: "source-copy-paid-held-before-recovery") else { return }
        // Foreground restoration can check the receipt before source denial is observed.
        // Once held, source recovery must not restart paid observation or generation.
        let held = try await metrics(endpoint)
        XCTAssertEqual(held["posts"] as? Int, before["posts"] as? Int)
        XCTAssertEqual(held["keys"] as? [String], before["keys"] as? [String])
        app.tabBars.buttons["Discover"].tap()
        _ = try await waitForSourceCount(3, at: endpoint)
        let retry = app.buttons["detail.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        await fulfillment(of: [expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: retry)], timeout: 5)
        _ = try await fixtureControl(endpoint, "newer-source")
        _ = try await fixtureControl(endpoint, "recover-source")
        try tapSourceCopyControl(retry, in: app)
        _ = try await waitForSourceCount(4, at: endpoint)
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["preview.story"].exists)
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 5))
        captureSourceCopy("source-copy-paid-fresh-source-requires-resume", app)
        try tapSourceCopyControl(app.buttons["detail.sources"], in: app)
        let sheet = app.otherElements["evidence.sheet"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        captureSourceCopy("source-copy-fresh-evidence-after-recovery", app)
        let top = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
        top.press(forDuration: 0.1, thenDragTo: sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        await fulfillment(of: [expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: sheet)], timeout: 5)
        app.tabBars.buttons["Saved"].tap()
        let row = app.buttons["saved.cli/cli"]; XCTAssertTrue(row.waitForExistence(timeout: 5))
        await fulfillment(of: [expectation(for: NSPredicate(format: "label CONTAINS %@", sourceCopyFreshDescription), evaluatedWith: row)], timeout: 5)
        XCTAssertFalse(row.label.contains("Withdrawal fixture accepted paid description"))
        captureSourceCopy("source-copy-paid-saved-replaced-by-checked-source", app)
        let after = try await metrics(endpoint); assertSourceCopyPaidTraffic(after, equals: held)
    }

    func testSourceDenialClosesEvidenceOpenedDuringReturnCheckAndRetryRestoresSourcesOnly() async throws {
        for paid in [false, true] {
            let (app, endpoint) = try application(paid ? "paid-withdrawal" : "paused")
            app.launchEnvironment["GITTOK_PAID_FIXTURE"] = paid ? "1" : "0"
            app.launchForReturningUser(); openProject(app)
            if paid { XCTAssertTrue(app.staticTexts["preview.story"].waitForExistence(timeout: 10)) }
            _ = try await fixtureControl(endpoint, "hold-source")
            XCUIDevice.shared.press(.home); app.activate()
            _ = try await waitForSourceCount(2, at: endpoint)
            let sources = app.buttons["detail.sources"]; reveal(sources, in: app); sources.tap()
            let sheet = app.otherElements["evidence.sheet"]; XCTAssertTrue(sheet.waitForExistence(timeout: 5))
            let before = try await metrics(endpoint)
            let released = try await fixtureControl(endpoint, "release-source-denied")
            XCTAssertEqual(released["released"] as? Int, 1)
            await fulfillment(of: [expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: sheet)], timeout: 5)
            XCTAssertTrue(app.staticTexts["This repository preview is unavailable at this address."].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["This repository preview is unavailable at this address."].exists)
            XCTAssertFalse(app.staticTexts["preview.title"].exists); XCTAssertFalse(app.staticTexts["preview.story"].exists)
            XCTAssertFalse(app.buttons["walkthrough.resume"].exists)
            _ = try await fixtureControl(endpoint, "recover-source")
            app.buttons["detail.retry"].tap()
            _ = try await waitForSourceCount(3, at: endpoint)
            XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["preview.story"].exists)
            let recoveredSources = app.buttons["detail.sources"]; reveal(recoveredSources, in: app); recoveredSources.tap()
            XCTAssertTrue(sheet.waitForExistence(timeout: 5))
            let top = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02))
            top.press(forDuration: 0.1, thenDragTo: sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
            await fulfillment(of: [expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: sheet)], timeout: 5)
            XCUIDevice.shared.press(.home); app.activate()
            let result = try await waitForSourceCount(4, at: endpoint)
            XCTAssertFalse(app.staticTexts["preview.story"].exists)
            XCTAssertEqual(result["posts"] as? Int, before["posts"] as? Int); XCTAssertEqual(result["gets"] as? Int, before["gets"] as? Int)
            XCTAssertEqual(result["keys"] as? [String], before["keys"] as? [String])
            if paid { XCTAssertTrue(app.buttons["walkthrough.resume"].exists) }
            else { XCTAssertFalse(app.buttons["walkthrough.resume"].exists) }
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = paid ? "paid-route-source-recovery-requires-resume" : "guest-source-recovery"; shot.lifetime = .keepAlways; add(shot)
            app.terminate()
        }
    }
    func testSourceReturnTransientFailureKeepsReadingAndShowsUnverifiedStatus() async throws {
        let (app, endpoint) = try application(); app.launchEnvironment["GITTOK_PAID_FIXTURE"] = "0"
        app.launchForReturningUser(); openProject(app)
        let next = app.buttons["preview.next"]; reveal(next, in: app); next.tap()
        let position = app.staticTexts["preview.position"].label, title = app.staticTexts["preview.title"].label
        _ = try await fixtureControl(endpoint, "source-transient")
        XCUIDevice.shared.press(.home); app.activate()
        let result = try await waitForSourceCount(2, at: endpoint)
        let status = app.staticTexts["detail.source-check"]
        await fulfillment(of: [expectation(for: NSPredicate(format: "label CONTAINS %@", "Couldn’t check this repository"), evaluatedWith: status)], timeout: 5)
        XCTAssertEqual(app.staticTexts["preview.position"].label, position); XCTAssertEqual(app.staticTexts["preview.title"].label, title)
        XCTAssertEqual(result["posts"] as? Int, 0); XCTAssertEqual(result["gets"] as? Int, 0)
        XCTAssertEqual(result["keys"] as? [String], [])
    }

    func testSourceOnlyBackgroundReturnFetchesOneFreshPreviewWithoutPaidWork() async throws {
        let (app, endpoint) = try application()
        app.launchEnvironment["GITTOK_PAID_FIXTURE"] = "0"
        app.launchForReturningUser(); openProject(app)
        XCTAssertFalse(app.buttons["walkthrough.resume"].exists)
        let next = app.buttons["preview.next"]; reveal(next, in: app); next.tap()
        let position = app.staticTexts["preview.position"].label
        let title = app.staticTexts["preview.title"].label
        let before = try await metrics(endpoint)
        XCTAssertEqual(before["sources"] as? Int, 1)
        XCTAssertEqual(before["posts"] as? Int, 0)
        XCTAssertEqual(before["gets"] as? Int, 0)

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.wait(for: .runningBackgroundSuspended, timeout: 1))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 5))
        let deadline = Date().addingTimeInterval(5)
        var after = try await metrics(endpoint)
        while after["sources"] as? Int == 1 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50)); after = try await metrics(endpoint)
        }
        XCTAssertEqual(after["sources"] as? Int, 2, "A genuine background return must fetch exactly one fresh public source preview")
        XCTAssertEqual(after["posts"] as? Int, 0)
        XCTAssertEqual(after["gets"] as? Int, 0)
        XCTAssertEqual(after["keys"] as? [String], [])
        XCTAssertEqual(app.staticTexts["preview.position"].label, position)
        XCTAssertEqual(app.staticTexts["preview.title"].label, title)
    }

    func testDisabledAccountRevocationAndUserlessEventClearOnlyConfirmedNavigation() async throws {
        let (app, endpoint) = try application(); app.launchEnvironment["GITTOK_PAID_FIXTURE"] = "0"
        app.launchForReturningUser(); openProject(app)
        action("nil", app); action("renew", app); action("old-userless-signout", app)
        XCTAssertTrue(app.staticTexts["preview.title"].exists, "Same-account nil/renew and stale A event preserve source")
        XCTAssertFalse(app.buttons["walkthrough.resume"].exists)
        action("different", app)
        XCTAssertTrue(app.buttons["repo.cli/cli"].waitForExistence(timeout: 5)); XCTAssertFalse(app.staticTexts["preview.title"].exists)
        openProject(app); action("signout-userless", app)
        XCTAssertTrue(app.buttons["repo.cli/cli"].waitForExistence(timeout: 5)); XCTAssertFalse(app.staticTexts["preview.title"].exists)
        let result = try await metrics(endpoint); XCTAssertEqual(result["posts"] as? Int, 0); XCTAssertEqual(result["gets"] as? Int, 0)
    }
    func testConnectionMismatchDuringNilDiscardsCommandBeforeEndpointReturns() async throws {
        try await checkEndpointChangeDuringNil("connection-other")
    }

    func testInvalidConnectionDuringNilDiscardsCommandBeforeEndpointReturns() async throws {
        try await checkEndpointChangeDuringNil("connection-invalid")
    }

    private func checkEndpointChangeDuringNil(_ mismatch: String) async throws {
        let (app, endpoint) = try application()
        app.launchForReturningUser()
        defer { app.terminate() }
        action("hold-token", app)
        openProject(app)
        waitState("token-wait", app)
        action("nil", app)
        action(mismatch, app)
        XCTAssertTrue(app.buttons["repo.cli/cli"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["preview.title"].exists)
        action("connection-original", app)
        action("renew", app)
        action("release-token", app)
        XCTAssertFalse(app.staticTexts["preview.title"].exists)
        let result = try await metrics(endpoint)
        XCTAssertEqual(result["posts"] as? Int, 0)
        XCTAssertEqual(result["gets"] as? Int, 0)
    }
    func testPaidAccountSheetUsesDisarmingSignOutAndExplicitResume() async throws {
        let (app, endpoint) = try application(); app.launchForReturningUser()
        action("hold-token", app); openProject(app); waitState("token-wait", app)
        app.tabBars.buttons["You"].tap()
        let manage = app.buttons["account.sign-in"]; reveal(manage, in: app); manage.tap()
        let signout = app.buttons["account.controlled-sign-out"]
        guard signout.waitForExistence(timeout: 5) else { XCTFail("Paid account sheet must use app-controlled signout"); return }
        signout.tap()
        XCTAssertTrue(app.staticTexts["account.controlled-error"].waitForExistence(timeout: 5))
        app.buttons["account.controlled-done"].tap()
        app.tabBars.buttons["Discover"].tap(); action("release-token", app); waitState("disarmed", app)
        let resume = app.buttons["walkthrough.resume"]; XCTAssertTrue(resume.waitForExistence(timeout: 5))
        let before = try await metrics(endpoint); XCTAssertEqual(before["posts"] as? Int, 0)
        reveal(resume, in: app); resume.tap(); waitState("/armed/", app)
        let deadline = Date().addingTimeInterval(5)
        while try await metrics(endpoint)["posts"] as? Int == 0 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let after = try await metrics(endpoint); XCTAssertEqual(after["posts"] as? Int, 1)
    }

    func testFailedSignoutEndpointRoundTripKeepsNewRouteResumeReachable() async throws {
        let (app, endpoint) = try application(); app.launchForReturningUser(); openProject(app)
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 10))
        let original = try await metrics(endpoint)
        XCTAssertEqual(original["posts"] as? Int, 1); XCTAssertEqual(original["gets"] as? Int, 0)
        action("fail-signout", app); waitState("disarmed", app)
        action("connection-other", app)
        XCTAssertTrue(app.buttons["repo.cli/cli"].waitForExistence(timeout: 5))
        action("connection-original", app); openProject(app)
        let resume = app.buttons["walkthrough.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5), "A new deliberate route must retain reachable recovery after configuration revocation")
        waitState("disarmed", app)
        let before = try await metrics(endpoint)
        XCTAssertEqual(before["posts"] as? Int, 1); XCTAssertEqual(before["gets"] as? Int, 0)
        reveal(resume, in: app); resume.tap(); waitState("/armed/", app)
        let deadline = Date().addingTimeInterval(5)
        while try await metrics(endpoint)["gets"] as? Int == 0 && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        let after = try await metrics(endpoint)
        XCTAssertEqual(after["posts"] as? Int, 1); XCTAssertEqual(after["gets"] as? Int, 1)
        XCTAssertEqual(after["keys"] as? [String], original["keys"] as? [String])
    }

}
