import XCTest

@MainActor final class NativePolishUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://127.0.0.1:18580/gittok"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.polish.\(UUID().uuidString)"
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        app.launchEnvironment["GITTOK_AUTH_DISABLED"] = "1"
        app.launch()
        return app
    }
    func testDiscoverHeaderAndFiltersRemainAvailableWhileScrolling() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        for identifier in ["search.open", "filter.open"] {
            let app = launch()
            let control = app.buttons[identifier]
            XCTAssertTrue(control.waitForExistence(timeout: 10))
            let firstCard = app.buttons["repo.cli/cli"]
            XCTAssertTrue(firstCard.waitForExistence(timeout: 10))
            let cardY = firstCard.frame.minY
            let originalFrame = control.frame
            app.swipeUp(); app.swipeUp()
            XCTAssertTrue(!firstCard.exists || firstCard.frame.minY < cardY - 100,
                          "The feed must actually scroll before checking fixed controls")
            XCTAssertEqual(control.frame.minY, originalFrame.minY, accuracy: 2)
            XCTAssertTrue(app.frame.contains(control.frame))
            // Verify the visible control's actual response; scroll-inset elements
            // can report an unavailable accessibility hit point after scrolling.
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if identifier == "search.open" {
                XCTAssertTrue(app.textFields["feed.search"].waitForExistence(timeout: 5))
            } else {
                XCTAssertTrue(app.buttons["sheet-filter.All"].waitForExistence(timeout: 5))
            }
            app.terminate()
        }
    }
    func testNativeTabsPreserveRepositoryNavigation() {
        let app = launch()
        let repo = app.buttons["repo.cli/cli"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15)); repo.tap()
        XCTAssertTrue(app.staticTexts["Project preview"].waitForExistence(timeout: 10))
        let saved = app.tabBars.buttons["Saved"]
        XCTAssertTrue(saved.exists, "Navigation must use the native tab bar")
        guard saved.exists else { return }
        saved.tap(); app.tabBars.buttons["Discover"].tap()
        XCTAssertTrue(app.staticTexts["Project preview"].exists)
        app.buttons["Back"].tap()
        XCTAssertTrue(repo.waitForExistence(timeout: 5))
    }
}

@MainActor extension XCUIApplication {
    func configureWalkthroughFixture(_ mode: String, id: String = UUID().uuidString) {
        let env = ProcessInfo.processInfo.environment
        guard let isolation = env["GITTOK_OFFLINE_RUN"] ?? env["TEST_RUNNER_GITTOK_OFFLINE_RUN"] else {
            XCTFail("Use scripts/test-ios.sh for isolated walkthrough fixtures"); return
        }
        launchEnvironment["GITTOK_OFFLINE_RUN"] = isolation
        launchEnvironment["GITTOK_SESSION_FIXTURE"] = id
        launchEnvironment["GITTOK_BASE_URL"] = "http://127.0.0.1:18580/gittok/owner/\(id)/\(mode)"
        launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.uitests.\(id)"
    }
    func launchForReturningUser() {
        launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        launchEnvironment["GITTOK_AUTH_DISABLED"] = "1"
        launch()
    }

    func tapRefreshSources(file: StaticString = #filePath, line: UInt = #line) {
        let refresh = buttons["detail.refresh"]
        let top = navigationBars.firstMatch.frame.maxY
        let bottom = tabBars.firstMatch.frame.minY
        // XCTest can report a button as hittable while the tab bar covers part of it.
        for _ in 0..<10 {
            let frame = refresh.exists ? refresh.frame : .zero
            if !frame.isEmpty && frame.minY >= top && frame.maxY <= bottom {
                XCTAssertGreaterThanOrEqual(frame.height, 44 - 1e-9, file: file, line: line)
                let ready = NSPredicate(format: "hittable == true AND enabled == true")
                let expectation = XCTNSPredicateExpectation(predicate: ready, object: refresh)
                guard XCTWaiter.wait(for: [expectation], timeout: 5) == .completed else {
                    XCTFail("Refresh sources did not become tappable", file: file, line: line)
                    return
                }
                refresh.tap()
                return
            }
            if !frame.isEmpty && frame.minY < top { swipeDown() } else { swipeUp() }
        }
        XCTFail("Could not bring Refresh sources fully into view", file: file, line: line)
    }
}

@MainActor extension XCTestCase {
    /// Verify the layout we are documenting. The clock and other system pixels can change
    /// independently of our content, even when every control has stopped moving.
    func captureSettledLayout(_ name: String, app: XCUIApplication, elements: [XCUIElement],
                              file: StaticString = #filePath, line: UInt = #line) {
        // XCTest can block on the accessibility service and on screenshot transfer.
        // Keep those operations out of timed expectation callbacks. Compare actual
        // samples across the stability interval, even on a busy simulator.
        func frames() -> [CGRect] { [app.frame] + elements.map { $0.frame } }
        var previous = frames()
        let deadline = ContinuousClock.now + .seconds(8)
        var screenshot: XCUIScreenshot?
        repeat {
            let sampleAt = ContinuousClock.now + .milliseconds(400)
            while ContinuousClock.now < sampleAt {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            }
            let current = frames()
            if previous == current {
                let image = XCUIScreen.main.screenshot()
                let size = image.image.size
                if (size.width > size.height) == (current[0].width > current[0].height) {
                    screenshot = image
                    break
                }
            }
            previous = current
        } while ContinuousClock.now < deadline
        let picture = XCTAttachment(screenshot: screenshot ?? XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
        XCTAssertNotNil(screenshot, "Layout did not settle for \(name). Frames \(previous)", file: file, line: line)
    }
}
