import XCTest

final class GitTokUITests: XCTestCase {
    @MainActor func testConnectionAndRepositoryValidation() {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://localhost:1"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.uitests.\(UUID().uuidString)"
        app.launchForReturningUser()
        XCTAssertTrue(app.buttons["search.open"].waitForExistence(timeout: 10))
        app.buttons["search.open"].tap()
        app.swipeUp()
        XCTAssertTrue(app.buttons["lookup.open"].waitForExistence(timeout: 5))
        app.buttons["lookup.open"].tap()
        let input = app.textFields["lookup.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap(); input.typeText("invalid")
        app.buttons["lookup.submit"].tap()
        XCTAssertTrue(app.staticTexts["lookup.error"].exists)
        XCTAssertTrue(app.staticTexts["lookup.error"].label.contains("owner/repository"))
    }
    @MainActor func testBackendFailureHasRetryAndSettings() {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://localhost:1"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.uitests.\(UUID().uuidString)"
        app.launchForReturningUser()
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 15))
        app.buttons["settings.open"].tap()
        XCTAssertTrue(app.textFields["settings.url"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settings.save"].exists)
        XCTAssertFalse(app.staticTexts["About this collection"].exists)
    }
}

/// These tests call the checked-in local Postman simulation, never live GitHub.
/// Start the simulation before xcodebuild test; see README.md.
@MainActor final class GitTokIntegrationUITests: XCTestCase {
    private let baseURL = "http://127.0.0.1:18580/gittok"
    private func launch(_ scenario: String = "") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = baseURL + scenario
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.uitests.\(UUID().uuidString)"
        app.launchForReturningUser()
        return app
    }
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 {
            if element.isHittable { return }
            app.swipeUp()
        }
    }
    func testRealSnapshotFeedToAllClassificationSources() {
        let app = launch()
        let repo = app.buttons["repo.cli/cli"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15), "Start the local Postman simulation on port 18580 before running native tests.")
        capture(app, "01-folio-discover-real-snapshots")
        reveal(repo, in: app); repo.tap()
        let claim = app.buttons["claim.Why this is a CLI"]
        XCTAssertTrue(claim.waitForExistence(timeout: 10))
        reveal(claim, in: app)
        capture(app, "02-cli-source-preview")
        claim.tap()
        XCTAssertTrue(app.staticTexts["Project sources"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Evidence: Inferred"].exists)
        XCTAssertTrue(app.staticTexts["Not executed"].exists)
        capture(app, "03-inferred-evidence-excerpt-and-limits")
        for (index, path) in ["cmd/gen-docs/main.go", "cmd/gh/main.go", "go.mod"].enumerated() {
            let source = app.descendants(matching: .any).matching(identifier: "evidence.path.\(index)").firstMatch
            for _ in 0..<12 {
                if source.exists && source.frame.intersects(app.frame) { break }
                app.scrollViews["evidence.scroll"].swipeUp()
            }
            XCTAssertTrue(source.exists)
            XCTAssertTrue(source.frame.intersects(app.frame))
            XCTAssertTrue((source.label + " " + (source.value as? String ?? "")).contains(path))
        }
        capture(app, "04-all-additional-sources")
    }
    func testEvidenceClaimSelectionExposesExclusiveAccessibilityState() {
        let app = launch()
        let repo = app.buttons["repo.cli/cli"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15)); reveal(repo, in: app); repo.tap()
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 10))
        let position = app.staticTexts["preview.position"].label
        let source = app.buttons["source.fact.0"]
        reveal(source, in: app); XCTAssertTrue(source.isHittable); source.tap()
        XCTAssertTrue(app.staticTexts["Project sources"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Why this is a CLI"].exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "evidence.path.0").firstMatch.label, "cmd/gen-docs/main.go")
        let first = app.buttons["evidence.claim.0"]
        let second = app.buttons["evidence.claim.1"]
        XCTAssertTrue(first.isSelected, "The displayed claim must expose its selected accessibility state.")
        XCTAssertFalse(second.isSelected)
        capture(app, "evidence-selection-first-claim")
        XCTAssertTrue(second.isHittable); second.tap()
        XCTAssertTrue(app.staticTexts["evidence.purpose"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["evidence.purpose"].label.contains("GitHub CLI"))
        XCTAssertFalse(app.buttons["Claim 1"].exists)
        app.buttons["Original passage"].tap()
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "evidence.path.0").firstMatch.label, "README.md")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "evidence.excerpt").firstMatch.label.contains("GitHub CLI, or the gh CLI, is GitHub on the command line."))
        XCTAssertFalse(first.isSelected, "The previous claim must lose its selected state.")
        XCTAssertTrue(second.isSelected)
        capture(app, "evidence-selection-second-claim")
        app.buttons["Close dialog"].tap()
        XCTAssertFalse(app.staticTexts["Project sources"].exists)
        XCTAssertEqual(app.staticTexts["preview.position"].label, position)
        XCTAssertTrue(app.staticTexts["preview.title"].exists)
    }
    func testSourcePreviewExplainsPurposeWithoutOpeningEvidence() {
        let app = launch()
        let repo = app.buttons["repo.cli/cli"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15)); reveal(repo, in: app); repo.tap()
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 10))
        let purpose = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "GitHub CLI, or the gh CLI, is GitHub on the command line.")).firstMatch
        reveal(purpose, in: app)
        XCTAssertTrue(purpose.isHittable, "The attributed README description must be readable before opening an evidence sheet.")
        XCTAssertFalse(app.staticTexts["Project sources"].exists)
        capture(app, "source-preview-readable-purpose")
    }
    func testSourcePresentationBackendWithWeakREADME() { verifySourcePresentation("p2-backend") }
    func testSourcePresentationLibraryWithoutREADME() { verifySourcePresentation("p2-library") }
    func testSourcePresentationFrontendCanonical() { verifySourcePresentation("p2-frontend") }
    func testSourcePresentationPartialCanonical() { verifySourcePresentation("p2-partial") }
    private func verifySourcePresentation(_ mode: String) {
        // Two explicitly hand-authored UI fixtures and two unchanged canonical bodies.
        // These are engineering reading checks, not backend-semantic or human study evidence.
        let cases: [(mode: String, slug: String, missingDescription: Bool, pages: [[String]], citations: [(Int, String)?], setup: String, coverage: [String])] = [
            ("p2-backend", "example/backend", true,
             [["package.json", "package.json declares express as a dependency.", "does not verify installation"]], [(0, "Express declaration")],
             "No setup steps in the files checked.", ["contains only a project heading"]),
            ("p2-library", "example/library", true,
             [["report.go", "The API comment describes Summarize as turning rows into a report.", "behavior was not executed"],
              ["go.mod", "go.mod declares the example/report module."]], [(0, "Report API"), (0, "Go module")],
             "No setup steps in the files checked.", ["No README was included"]),
            ("p2-frontend", "owner/project", false,
             [["A source description", "Description only · Code and behavior unverified"],
              ["README.md", "Transforms input in a browser.", "its described behavior was not verified"],
              ["package.json", "declares \"react\""],
              ["package.json", "scripts → dev", "command was not executed"]], [nil, (1, "README passage"), (0, "Declares react"), (1, "Declares command test")],
             "scripts → dev", ["Some files could not be read in full"]),
            ("p2-partial", "any/repo", false,
             [["Author purpose", "Description only · Code and behavior unverified"],
              ["README.md", "An example with evidence.", "its described behavior was not verified"],
              ["web/package.json", "devDependencies"],
              ["web/package.json", "vite build", "command was not executed"]], [nil, (0, "README passage"), (1, "Declares react"), (0, "Declares command build")],
             "vite build", ["Some files could not be read in full", "part of a large repository", "project type could not be confirmed"])
        ]
        for row in cases where row.mode == mode {
            let app = launch("/" + row.mode)
            defer { app.terminate() }
            let repo = app.buttons["repo.\(row.slug)"]
            guard repo.waitForExistence(timeout: 15) else { XCTFail("Missing fixture \(row.mode)"); return }
            repo.tap()
            guard app.staticTexts["preview.title"].waitForExistence(timeout: 10) else { XCTFail("Missing reader \(row.mode)"); return }
            let missing = app.staticTexts["detail.missing-description"]
            if row.missingDescription {
                capture(app, row.mode + "-description-state")
                guard missing.exists else { XCTFail("Missing explicit repository-description absence for \(row.mode)"); return }
                XCTAssertEqual(missing.label, "No repository description was supplied in this preview. The available source facts may provide more context.")
                reveal(missing, in: app); XCTAssertTrue(missing.isHittable)
            } else { XCTAssertFalse(missing.exists) }
            for (index, texts) in row.pages.enumerated() {
                for text in texts {
                    // The overview can repeat the README excerpt. Verify the
                    // cited facts on the current page even after it scrolls away.
                    let fact = app.staticTexts.matching(NSPredicate(
                        format: "label CONTAINS %@ AND identifier != %@ AND identifier != %@",
                        text, "project.purpose", "setup.summary")).firstMatch
                    reveal(fact, in: app)
                    guard fact.isHittable else { XCTFail("Unreadable \(row.mode) page \(index): \(text)"); return }
                }
                if row.mode == "p2-frontend" && index == 3 {
                    let testCommand = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "scripts → test", "vitest")).firstMatch
                    reveal(testCommand, in: app); XCTAssertTrue(testCommand.isHittable)
                    let limits = app.staticTexts.matching(NSPredicate(format: "label == %@", "The command was not executed; success and required environment were not verified."))
                    XCTAssertEqual(limits.count, 2, "Both supplied commands retain their nonexecution qualification.")
                    let secondLimit = limits.element(boundBy: 1)
                    reveal(secondLimit, in: app); XCTAssertTrue(secondLimit.isHittable)
                }
                if let (claimIndex, label) = row.citations[index] {
                    let citation = app.buttons["source.fact.\(claimIndex)"]
                    reveal(citation, in: app)
                    XCTAssertEqual(citation.label, "Inspect source: \(label)")
                    XCTAssertTrue(citation.isHittable, "The matching contextual source must be available without opening the sheet.")
                }
                capture(app, row.mode + "-source-and-citation-\(index + 1)")
                let position = app.staticTexts["preview.position"]
                reveal(position, in: app)
                XCTAssertEqual(position.label, "\(index + 1) / \(row.pages.count)")
                XCTAssertFalse(app.staticTexts["Project sources"].exists)
                if index + 1 < row.pages.count {
                    let next = app.buttons["preview.next"]
                    reveal(next, in: app); XCTAssertTrue(next.isHittable); next.tap()
                }
            }
            let setup = app.staticTexts.matching(identifier: "setup.summary")
                .matching(NSPredicate(format: "label CONTAINS %@", row.setup)).firstMatch
            reveal(setup, in: app)
            XCTAssertTrue(setup.isHittable, "The declared setup summary must contain its own command, independent of duplicate reader text.")
            capture(app, row.mode + "-setup-summary")
            if row.missingDescription {
                XCTAssertFalse(app.staticTexts["No setup file was cited."].exists)
                XCTAssertTrue(app.descendants(matching: .any)["setup.readme"].exists)
            }
            for text in row.coverage + (row.missingDescription ? [] : ["No commands were run."]) {
                let fact = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
                reveal(fact, in: app)
                guard fact.isHittable else { XCTFail("Unreadable setup/limit \(row.mode): \(text)"); return }
            }
            XCTAssertFalse(app.staticTexts["Project sources"].exists)
            capture(app, row.mode + "-setup-and-limits")
        }
    }
    func testExpandedSourceFactOpensItsOwnEvidence() {
        let app = launch()
        let repo = app.buttons["repo.cli/cli"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15)); reveal(repo, in: app); repo.tap()
        XCTAssertTrue(app.staticTexts["preview.title"].waitForExistence(timeout: 10))
        let next = app.buttons["preview.next"]
        reveal(next, in: app); next.tap()
        XCTAssertEqual(app.staticTexts["preview.title"].label, "Inspected source constructs")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "gh at verify")).firstMatch.exists)
        reveal(next, in: app); next.tap()
        XCTAssertEqual(app.staticTexts["preview.title"].label, "Declared stack")
        let more = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "More source facts")).firstMatch
        reveal(more, in: app)
        XCTAssertTrue(more.isHittable); more.tap()
        let source = app.buttons["source.fact.2"]
        reveal(source, in: app); XCTAssertTrue(source.isHittable); source.tap()
        XCTAssertTrue(app.staticTexts["Project sources"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["GitHub primary language"].exists)
        XCTAssertTrue(app.staticTexts["GitHub reports language as \"Go\"."].exists)
    }
    func testSetupSummaryShowsDeclarationAndItsOwnSource() {
        let app = launch("/source-context")
        let repo = app.buttons["repo.owner/project"]
        XCTAssertTrue(repo.waitForExistence(timeout: 15)); repo.tap()
        let setup = app.staticTexts["detail.before-clone"]
        XCTAssertTrue(setup.waitForExistence(timeout: 10))
        reveal(setup, in: app); XCTAssertTrue(setup.isHittable)
        let declaration = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "declares field \"scripts → dev\" as \"vite\"")).firstMatch
        XCTAssertTrue(declaration.exists, "Show the actual declared command, not generic evidence-support boilerplate.")
        XCTAssertTrue(app.staticTexts["package.json"].exists, "Setup source must come from its declaration, not the first narrative claim.")
        capture(app, "source-context-concrete-setup")
    }
    func testEmptyCollectionAndHTTPFailureAreActionable() {
        var app = launch("/empty")
        XCTAssertTrue(app.staticTexts["No projects yet"].waitForExistence(timeout: 10))
        capture(app, "05-empty-collection")
        app.terminate()
        app = launch("/unavailable")
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["GitHub couldn’t provide repository data right now. Try again later."].exists)
        capture(app, "06-http-error-and-retry")
        app.buttons["Try again"].tap()
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 10))
    }
    func testMalformedJSONHasReadableError() {
        let app = launch("/malformed")
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["We couldn’t read this response. Please try again."].exists)
        capture(app, "07-malformed-response")
    }
    func testLoadMoreKeepsEarlierRepositories() {
        let app = launch("/paginated")
        XCTAssertTrue(app.buttons["repo.cli/cli"].waitForExistence(timeout: 10))
        let more = app.buttons["feed.more"]
        reveal(more, in: app); XCTAssertTrue(more.isHittable); more.tap()
        let last = app.buttons["repo.rack/rack"]
        reveal(last, in: app); XCTAssertTrue(last.isHittable)
        capture(app, "08-paginated-collection")
        for _ in 0..<8 { if app.buttons["repo.cli/cli"].isHittable { break }; app.swipeDown() }
        XCTAssertTrue(app.buttons["repo.cli/cli"].exists)
    }
    func testOptInLiveDiscoveryLoadsBeyondFirstPage() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let base = environment["GITTOK_LIVE_BASE_URL"],
              let first = environment["GITTOK_LIVE_FEED_FIRST"],
              let next = environment["GITTOK_LIVE_FEED_NEXT"] else {
            throw XCTSkip("Opt in with the real backend URL and independently fetched first/second page repository slugs.")
        }
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.live-discovery.\(UUID().uuidString)"
        app.launchForReturningUser()
        XCTAssertTrue(app.buttons["repo.\(first)"].waitForExistence(timeout: 25))
        XCTAssertTrue(app.staticTexts["feed.selection"].exists)
        capture(app, "live-public-discovery-first-page")
        let more = app.buttons["feed.more"]
        for _ in 0..<55 { if more.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(more.isHittable)
        guard more.isHittable else { return }
        more.tap()
        let secondPage = app.buttons["repo.\(next)"]
        XCTAssertTrue(secondPage.waitForExistence(timeout: 25))
        for _ in 0..<5 { if secondPage.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(secondPage.isHittable)
        capture(app, "live-public-discovery-second-page")
    }
}
