import XCTest

/// Real AccountSession confirmation and atomic child preparation; never invokes the offline seed control.
@MainActor final class WalkthroughCreateUITests: XCTestCase {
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
    private func reveal(_ element: XCUIElement, _ app: XCUIApplication) {
        for _ in 0..<10 { if element.isHittable { break }; app.swipeUp() }
    }
    private func top(_ app: XCUIApplication) { for _ in 0..<7 { app.swipeDown() } }
    private func open(_ app: XCUIApplication) throws {
        try require(app.buttons["repo.cli/cli"], timeout: 15).tap()
        _ = try require(app.staticTexts["preview.title"])
    }
    private func mismatchedSource(_ app: XCUIApplication) throws {
        app.launchForReturningUser(); try open(app)
        _ = try require(app.buttons["walkthrough.resume"])
        let refresh = app.buttons["detail.refresh"]; reveal(refresh, app); try require(refresh).tap()
        _ = try require(app.staticTexts["walkthrough.identity-mismatch"]); top(app)
    }
    private func check(_ app: XCUIApplication) throws {
        try require(app.buttons["walkthrough.check-new"]).tap()
        _ = try require(app.buttons["walkthrough.create-new"])
    }
    private func begin(_ app: XCUIApplication) throws {
        try require(app.buttons["walkthrough.create-new"]).tap()
        _ = try require(app.staticTexts["Create a new walkthrough for cli/cli?"])
        _ = try require(app.buttons.matching(identifier: "walkthrough.confirm-create").firstMatch)
    }
    private func confirm(_ app: XCUIApplication) throws {
        try require(app.buttons.matching(identifier: "walkthrough.confirm-create").firstMatch).tap()
        _ = try require(app.staticTexts["preview.story"])
    }
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testCheckAndCancelAreNonspendingThenSeparateConfirmationCreatesOneChild() async throws {
        let (app, url) = try application(); try mismatchedSource(app); try check(app)
        let checked = try await metrics(url)
        XCTAssertEqual(checked["posts"] as? Int, 1); XCTAssertEqual(checked["advice"] as? Int, 1)
        XCTAssertEqual(checked["childPosts"] as? Int, 0)
        try begin(app); capture("create-confirmation-current-repository", app)
        // Native iOS popover exposes outside dismissal rather than a Cancel button.
        try require(app.otherElements["PopoverDismissRegion"]).tap()
        XCTAssertFalse(app.buttons.matching(identifier: "walkthrough.confirm-create").firstMatch.exists)
        let cancelled = try await metrics(url)
        XCTAssertEqual(cancelled["posts"] as? Int, 1); XCTAssertEqual(cancelled["childPosts"] as? Int, 0)
        XCTAssertEqual(cancelled["keys"] as? [String], checked["keys"] as? [String])
        try begin(app); try confirm(app); capture("created-walkthrough", app)
        let created = try await metrics(url), body = try XCTUnwrap(created["childBody"] as? [String: Any])
        XCTAssertEqual(created["posts"] as? Int, 2); XCTAssertEqual(created["childPosts"] as? Int, 1)
        XCTAssertEqual(created["advice"] as? Int, 1); XCTAssertEqual(created["gets"] as? Int, 0)
        XCTAssertEqual(body["expected_github_id"] as? Int, 43); XCTAssertEqual(body["request_version"] as? Int, 2)
        XCTAssertEqual(Set(body.keys), ["request_version", "predecessor_receipt_id", "expected_github_id"])
        let keys = try XCTUnwrap(created["keys"] as? [String]); XCTAssertEqual(Set(keys).count, 2)
        app.terminate(); app.launchForReturningUser(); try open(app)
        _ = try require(app.staticTexts["preview.story"])
        let restored = try await metrics(url)
        XCTAssertEqual(restored["gets"] as? Int, 1); XCTAssertEqual(restored["posts"] as? Int, 2)
        XCTAssertEqual(restored["keys"] as? [String], keys)
    }
    func testSourceRecoveryStaysSourceOnlyThroughCheckAndDialogUntilCreateBindsChild() async throws {
        let (app, url) = try application(); try mismatchedSource(app)
        try await control("source-unavailable", url)
        let refresh = app.buttons["detail.refresh"]; reveal(refresh, app); try require(refresh).tap()
        _ = try require(app.staticTexts["This repository preview is unavailable at this address."])
        try await control("recover-source", url); try require(app.buttons["detail.retry"]).tap()
        _ = try require(app.staticTexts["walkthrough.identity-mismatch"]); top(app)
        try check(app); XCTAssertFalse(app.staticTexts["preview.story"].exists)
        try begin(app)
        let pending = try await metrics(url)
        XCTAssertEqual(pending["childPosts"] as? Int, 0); XCTAssertEqual(pending["posts"] as? Int, 1)
        try confirm(app)
        let ready = try await metrics(url)
        XCTAssertEqual(ready["childPosts"] as? Int, 1); XCTAssertEqual(ready["posts"] as? Int, 2)
    }
    func testCreateRequiresSeparateNonspendingAccessRearmAfterFailedSignOut() async throws {
        let (app, url) = try application(); try mismatchedSource(app)
        try require(app.buttons["fixture.controls"]).tap(); try require(app.buttons["fixture.fail-signout"]).tap()
        _ = try require(app.buttons["walkthrough.resume-access"])
        XCTAssertFalse(app.buttons["walkthrough.create-new"].exists)
        let disarmed = try await metrics(url)
        try require(app.buttons["walkthrough.resume-access"]).tap()
        let access = try await metrics(url)
        XCTAssertEqual(access["advice"] as? Int, 0); XCTAssertEqual(access["childPosts"] as? Int, 0)
        XCTAssertEqual(access["posts"] as? Int, disarmed["posts"] as? Int)
        XCTAssertEqual(access["keys"] as? [String], disarmed["keys"] as? [String])
        try check(app); try begin(app); try confirm(app)
        let ready = try await metrics(url)
        XCTAssertEqual(ready["childPosts"] as? Int, 1); XCTAssertEqual(ready["advice"] as? Int, 1)
    }
}
