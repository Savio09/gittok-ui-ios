import XCTest

/// Actual AccountSession/owner controls against the isolated synthetic advice endpoint.
@MainActor final class WalkthroughCheckUITests: XCTestCase {
    private func app(failCapture: Bool = false) throws -> (XCUIApplication, URL) {
        let env = ProcessInfo.processInfo.environment
        let isolation = try XCTUnwrap(env["GITTOK_OFFLINE_RUN"] ?? env["TEST_RUNNER_GITTOK_OFFLINE_RUN"])
        let id = UUID().uuidString.lowercased(), app = XCUIApplication()
        let url = URL(string: "http://127.0.0.1:18580/gittok/owner/\(id)/identity-mismatch")!
        app.launchEnvironment["GITTOK_OFFLINE_RUN"] = isolation
        app.launchEnvironment["GITTOK_SESSION_FIXTURE"] = id
        app.launchEnvironment["GITTOK_BASE_URL"] = url.absoluteString
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.uitests.\(id)"
        if failCapture { app.launchEnvironment["GITTOK_CHECK_CAPTURE_FAILURE"] = "1" }
        return (app, url)
    }
    private func metrics(_ url: URL) async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: url.appendingPathComponent("fixture/metrics"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func openChangedSource(_ app: XCUIApplication) {
        app.launchForReturningUser()
        let card = app.buttons["repo.cli/cli"]; XCTAssertTrue(card.waitForExistence(timeout: 15)); card.tap()
        XCTAssertTrue(app.buttons["walkthrough.resume"].waitForExistence(timeout: 10))
        let refresh = app.buttons["detail.refresh"]
        for _ in 0..<10 { if refresh.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(refresh.isHittable); refresh.tap()
        XCTAssertTrue(app.staticTexts["walkthrough.identity-mismatch"].waitForExistence(timeout: 5))
        let check = app.buttons["walkthrough.check-new"]
        for _ in 0..<7 {
            if check.isHittable && check.frame.minY >= app.navigationBars.firstMatch.frame.maxY &&
                check.frame.maxY <= app.tabBars.firstMatch.frame.minY { break }
            app.swipeDown()
        }
    }
    private func state(_ text: String, _ app: XCUIApplication) {
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: app.staticTexts["fixture.state"])], timeout: 5), .completed)
    }
    private func action(_ name: String, _ app: XCUIApplication) {
        app.buttons["fixture.controls"].tap()
        let button = app.buttons["fixture." + name]; XCTAssertTrue(button.waitForExistence(timeout: 3)); button.tap()
    }
    private func assertMinimumHeight(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // Subtracting fractional screen coordinates can report 44 as
        // 43.999999999999986. Allow only floating-point roundoff.
        XCTAssertGreaterThanOrEqual(control.frame.height, 44 - 1e-9, file: file, line: line)
    }
    private func check(_ app: XCUIApplication) {
        let button = app.buttons["walkthrough.check-new"]
        let ready = NSPredicate(format: "exists == true AND hittable == true AND enabled == true")
        guard XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: button)], timeout: 5) == .completed else {
            XCTFail("Walkthrough availability check never became tappable")
            return
        }
        assertMinimumHeight(button)
        button.tap()
    }
    private func available(_ app: XCUIApplication) {
        let label = app.staticTexts["walkthrough.availability"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "A new walkthrough may be available"), object: label)], timeout: 8), .completed)
        XCTAssertTrue(app.buttons["walkthrough.create-new"].isEnabled)
        XCTAssertFalse(app.buttons.matching(identifier: "walkthrough.confirm-create").firstMatch.exists)
    }
    func testExplicitCheckShowsAvailabilityWithoutAnotherAction() async throws {
        let (app, url) = try app(); openChangedSource(app)
        let before = try await metrics(url); XCTAssertEqual(before["posts"] as? Int, 1)
        check(app); available(app)
        let after = try await metrics(url)
        XCTAssertEqual(after["advice"] as? Int, 1); XCTAssertEqual(after["posts"] as? Int, 1); XCTAssertEqual(after["gets"] as? Int, 0)
        XCTAssertEqual(after["keys"] as? [String], before["keys"] as? [String])
        XCTAssertTrue(app.staticTexts["preview.title"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "explicit-check-source-retained"; shot.lifetime = .keepAlways; add(shot)
    }
    func testFailedSignOutRequiresSeparateNonspendingAccessRearmBeforeCheck() async throws {
        let (app, url) = try app(); openChangedSource(app)
        action("fail-signout", app); state("disarmed", app)
        let before = try await metrics(url)
        let checkButton = app.buttons["walkthrough.check-new"]
        XCTAssertFalse(checkButton.exists && checkButton.isEnabled)
        let access = app.buttons["walkthrough.resume-access"]
        XCTAssertTrue(access.waitForExistence(timeout: 5)); XCTAssertTrue(access.isEnabled); access.tap(); state("/armed/", app)
        let rearmed = try await metrics(url)
        XCTAssertEqual(rearmed["advice"] as? Int, before["advice"] as? Int)
        XCTAssertEqual(rearmed["posts"] as? Int, before["posts"] as? Int); XCTAssertEqual(rearmed["gets"] as? Int, before["gets"] as? Int)
        check(app); available(app)
        let after = try await metrics(url); XCTAssertEqual(after["advice"] as? Int, 1); XCTAssertEqual(after["posts"] as? Int, 1)
        XCTAssertEqual(after["keys"] as? [String], before["keys"] as? [String])
    }
    func testCaptureFailureUsesActualRetryWithoutReissuingAdviceOrWakingReceipt() async throws {
        // First launch on a fresh hosted simulator took 77s before the first UI query.
        // Allow for that startup without extending any individual interaction deadline.
        executionTimeAllowance = 180
        let (app, url) = try app(failCapture: true); openChangedSource(app); check(app)
        let retry = app.buttons["walkthrough.storage-retry"]
        guard retry.waitForExistence(timeout: 8) else {
            let counts = try await metrics(url)
            XCTFail("Storage retry control missing after \(counts["advice"] as? Int ?? 0) availability requests")
            return
        }
        assertMinimumHeight(retry)
        retry.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: retry)], timeout: 8), .completed)
        let recovered = try await metrics(url)
        XCTAssertEqual(recovered["advice"] as? Int, 1); XCTAssertEqual(recovered["posts"] as? Int, 1); XCTAssertEqual(recovered["gets"] as? Int, 0)
        XCTAssertFalse(app.staticTexts["walkthrough.availability"].exists)
        let access = app.buttons["walkthrough.resume-access"]
        XCTAssertTrue(access.waitForExistence(timeout: 5))
        assertMinimumHeight(access)
        access.tap()
        check(app); available(app)
        let after = try await metrics(url)
        XCTAssertEqual(after["advice"] as? Int, 2); XCTAssertEqual(after["posts"] as? Int, 1); XCTAssertEqual(after["gets"] as? Int, 0)
        XCTAssertEqual(after["keys"] as? [String], recovered["keys"] as? [String])
    }
}
