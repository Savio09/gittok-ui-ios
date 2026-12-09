import XCTest

/// Actual AccountSession commands, real advice/atomic child setup, and isolated loopback transport.
@MainActor final class WalkthroughResumeUITests: XCTestCase {
    private func application() throws -> (XCUIApplication, URL) {
        let env = ProcessInfo.processInfo.environment
        let isolation = try XCTUnwrap(env["GITTOK_OFFLINE_RUN"] ?? env["TEST_RUNNER_GITTOK_OFFLINE_RUN"])
        let id = UUID().uuidString.lowercased(), app = XCUIApplication()
        let url = URL(string: "http://127.0.0.1:18580/gittok/owner/\(id)/existing-child")!
        app.launchEnvironment["GITTOK_OFFLINE_RUN"] = isolation
        app.launchEnvironment["GITTOK_SESSION_FIXTURE"] = id
        app.launchEnvironment["GITTOK_BASE_URL"] = url.absoluteString
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.uitests.\(id)"
        return (app, url)
    }
    private func require(_ element: XCUIElement, timeout: TimeInterval = 10) throws -> XCUIElement {
        try XCTUnwrap(element.waitForExistence(timeout: timeout) ? element : nil)
    }
    private func metrics(_ url: URL) async throws -> [String: Any] {
        let (data, _) = try await URLSession.shared.data(from: url.appendingPathComponent("fixture/metrics"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func control(_ name: String, _ url: URL) async throws {
        var request = URLRequest(url: url.appendingPathComponent("fixture/" + name)); request.httpMethod = "POST"
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }
    private func action(_ name: String, _ app: XCUIApplication) throws {
        try require(app.buttons["fixture.controls"]).tap()
        try require(app.buttons["fixture." + name]).tap()
    }
    private func open(_ app: XCUIApplication) throws {
        try require(app.buttons["repo.cli/cli"], timeout: 15).tap()
        _ = try require(app.staticTexts["preview.title"])
    }
    private func reveal(_ element: XCUIElement, _ app: XCUIApplication) {
        for _ in 0..<10 { if element.isHittable { break }; app.swipeUp() }
    }
    private func top(_ app: XCUIApplication) { for _ in 0..<7 { app.swipeDown() } }
    private func prepareRestoredChild(_ app: XCUIApplication, _ url: URL) async throws {
        app.launchForReturningUser(); try open(app)
        _ = try require(app.buttons["walkthrough.resume"])
        let refresh = app.buttons["detail.refresh"]; reveal(refresh, app); try require(refresh).tap()
        _ = try require(app.staticTexts["walkthrough.identity-mismatch"]); top(app)
        try action("prepare-existing-child", app)
        let prepared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "prepared"), object: app.staticTexts["fixture.child-seed"])
        XCTAssertEqual(XCTWaiter.wait(for: [prepared], timeout: 10), .completed)
        let seeded = try await metrics(url)
        XCTAssertEqual(seeded["posts"] as? Int, 1); XCTAssertEqual(seeded["advice"] as? Int, 1); XCTAssertEqual(seeded["childPosts"] as? Int, 0)
        app.terminate(); app.launchForReturningUser(); try open(app)
        _ = try require(app.buttons["walkthrough.resume"])
        XCTAssertFalse(app.staticTexts["preview.story"].exists)
        let restored = try await metrics(url)
        XCTAssertEqual(restored["childPosts"] as? Int, 0); XCTAssertEqual(restored["gets"] as? Int, 0)
        XCTAssertEqual(restored["keys"] as? [String], seeded["keys"] as? [String])
    }
    private func resume(_ app: XCUIApplication) throws {
        let button = try require(app.buttons["walkthrough.resume"]); reveal(button, app); XCTAssertTrue(button.isEnabled); button.tap()
        _ = try require(app.staticTexts["preview.story"])
    }
    func testRestoredChildNeedsExplicitResumeAndReceiptRestoreUsesOnlyGET() async throws {
        let (app, url) = try application(); try await prepareRestoredChild(app, url)
        try resume(app)
        let ready = try await metrics(url), body = try XCTUnwrap(ready["childBody"] as? [String: Any])
        XCTAssertEqual(ready["posts"] as? Int, 2); XCTAssertEqual(ready["childPosts"] as? Int, 1); XCTAssertEqual(ready["gets"] as? Int, 0)
        XCTAssertEqual(body["request_version"] as? Int, 2); XCTAssertEqual(body["expected_github_id"] as? Int, 43)
        XCTAssertEqual(Set(body.keys), ["request_version", "predecessor_receipt_id", "expected_github_id"])
        let keys = try XCTUnwrap(ready["keys"] as? [String]); XCTAssertEqual(Set(keys).count, 2)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "explicit-existing-child-resume"; shot.lifetime = .keepAlways; add(shot)
        app.terminate(); app.launchForReturningUser(); try open(app)
        _ = try require(app.staticTexts["preview.story"])
        let observed = try await metrics(url)
        XCTAssertEqual(observed["posts"] as? Int, 2); XCTAssertEqual(observed["gets"] as? Int, 1)
        XCTAssertEqual(observed["keys"] as? [String], keys)
    }
    func testFailedSignOutAccessRearmDoesNotSubmitUntilExplicitChildResume() async throws {
        let (app, url) = try application(); try await prepareRestoredChild(app, url)
        try action("fail-signout", app)
        let disarmed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "disarmed"), object: app.staticTexts["fixture.state"])
        XCTAssertEqual(XCTWaiter.wait(for: [disarmed], timeout: 5), .completed)
        let before = try await metrics(url)
        try require(app.buttons["walkthrough.resume-access"]).tap()
        let rearmed = try await metrics(url)
        XCTAssertEqual(rearmed["childPosts"] as? Int, 0); XCTAssertEqual(rearmed["gets"] as? Int, 0)
        XCTAssertEqual(rearmed["keys"] as? [String], before["keys"] as? [String])
        try resume(app)
        let after = try await metrics(url); XCTAssertEqual(after["childPosts"] as? Int, 1); XCTAssertEqual(after["posts"] as? Int, 2)
    }
    func testSourceRecoveryRemainsSourceOnlyUntilExactChildResume() async throws {
        let (app, url) = try application(); try await prepareRestoredChild(app, url)
        try await control("source-unavailable", url)
        let refresh = app.buttons["detail.refresh"]; reveal(refresh, app); try require(refresh).tap()
        _ = try require(app.staticTexts["This repository preview is unavailable at this address."])
        XCTAssertFalse(app.buttons["walkthrough.resume"].exists)
        try await control("recover-source", url); try require(app.buttons["detail.retry"]).tap()
        _ = try require(app.buttons["walkthrough.resume"])
        XCTAssertFalse(app.staticTexts["preview.story"].exists)
        let recovered = try await metrics(url); XCTAssertEqual(recovered["childPosts"] as? Int, 0); XCTAssertEqual(recovered["gets"] as? Int, 0)
        try resume(app)
        let after = try await metrics(url); XCTAssertEqual(after["childPosts"] as? Int, 1); XCTAssertEqual(after["posts"] as? Int, 2)
    }
}
