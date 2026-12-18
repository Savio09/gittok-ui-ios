import XCTest

@MainActor final class SourceTraceUITests: XCTestCase {
    private func openSearch(_ app: XCUIApplication) {
        let search = app.buttons["search.open"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["guides.open"].exists)
        search.tap()
    }
    private func openExample(_ button: XCUIElement, app: XCUIApplication) {
        for _ in 0..<5 where !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.isHittable)
        button.tap()
    }

    func testOfflineGuidesConnectCallsPredictionsAndTests() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://localhost:1"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.guides." + UUID().uuidString
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        app.launch()
        openSearch(app)
        let examples = [
            ("python-humanize/humanize", ["_date_and_delta(value", "round(value)", "return abs(delta)"], "24 seconds ago", 1),
            ("un33k/python-slugify", ["_legacy_slugify(", "smart_truncate(", "elif save_order:"], "jaja-lol-a", 0)
        ]
        for (slug, calls, expected, correct) in examples {
            let name = String(slug.split(separator: "/").last!)
            let item = app.buttons["guide." + slug]
            XCTAssertTrue(item.waitForExistence(timeout: 8))
            if name == "humanize" { attachScreen(app, name: "Library") }
            openExample(item, app: app)
            let code = app.staticTexts["trace.code"]
            XCTAssertTrue(code.waitForExistence(timeout: 6))
            XCTAssertTrue(code.label.contains(calls[0]))
            XCTAssertFalse(app.buttons["trace.save"].exists)
            attachScreen(app, name: name + " start")
            let test = app.buttons["trace.test"]
            if !test.isHittable { app.swipeUp() }
            test.tap()
            let wrong = app.buttons["trace.choice.\(1 - correct)"]
            XCTAssertTrue(wrong.waitForExistence(timeout: 5))
            wrong.tap()
            XCTAssertTrue(app.staticTexts["trace.result"].label.hasPrefix("Look again"))
            app.buttons["trace.choice.\(correct)"].tap()
            XCTAssertTrue(app.staticTexts["trace.result"].label.hasPrefix("Correct"))
            XCTAssertTrue(app.staticTexts["trace.test.code"].label.contains(expected))
            attachScreen(app, name: name + " prediction")
            app.buttons["trace.test.close"].tap()
            for (i, call) in calls.dropFirst().enumerated() {
                app.buttons["trace.next"].tap()
                XCTAssertTrue(code.label.contains(call))
                attachScreen(app, name: name + " step \(i + 2)")
            }
            XCTAssertFalse(app.buttons["trace.next"].exists)
            app.buttons["trace.previous"].tap()
            XCTAssertTrue(code.label.contains(calls[1]))
            app.buttons["trace.close"].tap()
        }
    }

    func testLargeTextGuideKeepsNavigationInReach() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = "http://localhost:1"
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.guides." + UUID().uuidString
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        openSearch(app)
        let first = app.buttons["guide.tartley/colorama"]
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        openExample(first, app: app)
        let next = app.buttons["trace.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 6))
        XCTAssertTrue(next.isHittable)
        attachScreen(app, name: "Large type")
        next.tap()
        let back = app.buttons["trace.previous"]
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(app.staticTexts["trace.code"].label.contains("def write("))
        XCTAssertTrue(app.buttons["trace.close"].isHittable)
    }

    func testNewGuidesOpenTheirMatchingProjectsOnStaging() throws {
        guard ProcessInfo.processInfo.environment["GITTOK_VERIFY_STAGING"] == "1" else {
            throw XCTSkip("Set GITTOK_VERIFY_STAGING=1 for hosted public previews.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        for (slug, call) in [("python-humanize/humanize", "_date_and_delta(value"), ("un33k/python-slugify", "_legacy_slugify(")] {
            app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.newguide." + UUID().uuidString
            app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
            app.launch()
            openSearch(app)
            let button = app.buttons["guide." + slug]
            XCTAssertTrue(button.waitForExistence(timeout: 12))
            openExample(button, app: app)
            app.buttons["guide.project"].tap()
            let card = app.buttons["trace.open"]
            XCTAssertTrue(card.waitForExistence(timeout: 90))
            XCTAssertTrue(app.buttons["save." + slug].exists)
            attachScreen(app, name: String(slug.split(separator: "/").last!) + " project")
            card.tap()
            let code = app.staticTexts["trace.code"]
            XCTAssertTrue(code.waitForExistence(timeout: 8))
            XCTAssertTrue(code.label.contains(call))
            let save = app.buttons["trace.save"]
            save.tap()
            XCTAssertEqual(save.value as? String, "Saved")
            app.terminate()
        }
    }

    func testOfflineReaderCanOpenCurrentProjectOnStaging() throws {
        guard ProcessInfo.processInfo.environment["GITTOK_VERIFY_STAGING"] == "1" else {
            throw XCTSkip("Set GITTOK_VERIFY_STAGING=1 for the live project handoff.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.handoff." + UUID().uuidString
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        app.launch()
        openSearch(app)
        let lesson = app.buttons["guide.python-humanize/humanize"]
        XCTAssertTrue(lesson.waitForExistence(timeout: 5))
        openExample(lesson, app: app)
        let project = app.buttons["guide.project"]
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        project.tap()
        XCTAssertTrue(app.buttons["save.python-humanize/humanize"].waitForExistence(timeout: 90))
        XCTAssertFalse(project.exists)
        XCTAssertTrue(app.buttons["trace.open"].exists)
    }

    func testFirstRunExampleReopensFromSavedOnStaging() throws {
        guard ProcessInfo.processInfo.environment["GITTOK_VERIFY_STAGING"] == "1" else {
            throw XCTSkip("Set GITTOK_VERIFY_STAGING=1 to verify the hosted example.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.example." + UUID().uuidString
        app.launch()
        let example = app.buttons["onboarding.example"]
        XCTAssertTrue(example.waitForExistence(timeout: 15))
        attachScreen(app, name: "Welcome")
        example.tap()
        let trace = app.buttons["trace.open"]
        XCTAssertTrue(trace.waitForExistence(timeout: 90))
        attachScreen(app, name: "Colorama")
        let bookmark = app.buttons["save.tartley/colorama"]
        XCTAssertEqual(bookmark.value as? String, "Not saved")
        trace.tap()
        let path = app.staticTexts["trace.path"]
        let signatures = ["def write(self, text)", "self.convert_ansi(*match.groups())",
                          "self.call_win32(command, params)", "if param in self.win32_calls"]
        let test = app.buttons["trace.test"]
        let assertions = ["assertFalse(stream.wrapped.write.called)", "('abc',), ('def',)", "", "[33, 11, 22]"]
        for (index, signature) in signatures.enumerated() {
            if index > 0 { app.buttons["trace.next"].tap() }
            XCTAssertTrue(path.waitForExistence(timeout: 8))
            XCTAssertEqual(path.label, "colorama/ansitowin32.py")
            let code = app.staticTexts["trace.code"]
            XCTAssertTrue(code.waitForExistence(timeout: 5))
            XCTAssertTrue(code.label.contains(signature))
            XCTAssertTrue(app.staticTexts["trace.contribution"].exists)
            XCTAssertEqual(test.exists, index != 2)
            assertSourceCitation(in: app)
            attachScreen(app, name: "Code step \(index + 1)")
            if index != 2 {
                for _ in 0..<3 {
                    if test.isHittable { break }
                    app.swipeUp()
                }
                XCTAssertTrue(test.isHittable)
                test.tap()
                let title = app.staticTexts["trace.test.name"]
                XCTAssertTrue(title.waitForExistence(timeout: 5))
                XCTAssertTrue(title.label.hasPrefix("test"))
                let snippet = app.staticTexts["trace.test.code"]
                XCTAssertTrue(snippet.waitForExistence(timeout: 5))
                XCTAssertTrue(snippet.label.contains(assertions[index]), snippet.label)
                assertSourceCitation(in: app, scope: "trace.test")
                attachScreen(app, name: "Test step \(index + 1)")
                app.buttons["trace.test.close"].tap()
                XCTAssertTrue(title.waitForNonExistence(timeout: 5))
                XCTAssertTrue(code.label.contains(signature))
            }
        }
        XCTAssertFalse(app.buttons["trace.next"].exists)
        app.buttons["trace.previous"].tap()
        XCTAssertTrue(app.staticTexts["trace.code"].label.contains(signatures[2]))
        let save = app.buttons["trace.save"]
        XCTAssertEqual(save.value as? String, "Not saved")
        save.tap()
        XCTAssertEqual(save.value as? String, "Saved")
        app.terminate()
        app.launch()
        let saved = app.tabBars.buttons["Saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 15))
        saved.tap()
        let row = app.buttons["saved.tartley/colorama"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        attachScreen(app, name: "Saved")
        row.tap()
        XCTAssertTrue(trace.waitForExistence(timeout: 90))
        trace.tap()
        XCTAssertTrue(path.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["trace.code"].label.contains(signatures[0]))
        XCTAssertEqual(save.value as? String, "Saved")
    }

    func testOpenRepositoryAndFollowIndexedCalls() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_LIVE_TRACE_BASE_URL"] else {
            throw XCTSkip("Requires the backend serving the verified Azure index.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        app.launch()
        openRepository(in: app)
        let card = app.buttons["trace.open"]
        XCTAssertTrue(card.waitForExistence(timeout: 60))
        card.tap()
        let files = ["slugify/__main__.py", "slugify/slugify.py", "slugify/_legacy.py"]
        let calls = ["slugify(**params)", "_legacy_slugify(", "text.lower()"]
        let citations = ["103–108", "263–270", "145–152"]
        for index in files.indices {
            let path = app.staticTexts["trace.path"]
            XCTAssertTrue(path.waitForExistence(timeout: 6))
            XCTAssertEqual(path.label, files[index])
            XCTAssertTrue(app.staticTexts["trace.code"].label.contains(calls[index]))
            XCTAssertTrue(app.staticTexts["trace.lines"].label.contains(citations[index] + " · 061663b"))
            assertSourceCitation(in: app)
            let picture = XCTAttachment(screenshot: app.screenshot())
            picture.name = "source-block-\(index + 1)"
            picture.lifetime = .keepAlways
            add(picture)
            if index + 1 < files.count {
                XCTAssertTrue(app.buttons["trace.next"].isHittable)
                app.buttons["trace.next"].tap()
            }
        }
        app.buttons["trace.previous"].tap()
        XCTAssertEqual(app.staticTexts["trace.path"].label, files[1])
        app.buttons["Close dialog"].tap()
        app.terminate()
        app.launch()
        openRepository(in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 60))
        card.tap()
        XCTAssertTrue(app.staticTexts["trace.lines"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["trace.lines"].label.contains("061663b"))
    }

    func testLargeTextWelcomeReachesScheduleAndItsInstallSource() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_REVIEW_BASE_URL"] else {
            throw XCTSkip("Requires the simulator review server.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.review." + UUID().uuidString
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let schedule = app.buttons["onboarding.schedule"]
        XCTAssertTrue(schedule.waitForExistence(timeout: 12))
        for _ in 0..<8 {
            if schedule.isHittable && schedule.frame.midY < app.frame.height * 0.7 { break }
            app.swipeUp()
        }
        XCTAssertTrue(schedule.isHittable)
        attachScreen(app, name: "Schedule at large type")
        schedule.tap()
        XCTAssertTrue(app.staticTexts["project.purpose"].waitForExistence(timeout: 45))
        let install = app.descendants(matching: .any)["setup.install"]
        XCTAssertTrue(install.waitForExistence(timeout: 8))
        for _ in 0..<18 where !install.isHittable { app.swipeUp() }
        XCTAssertTrue(install.isHittable)
        XCTAssertTrue(install.label.contains("pip install schedule"))
        XCTAssertTrue(install.label.contains("README.rst:27"))
        attachScreen(app, name: "Accessible setup")
    }

    func testWelcomeOffersThreeProjectsAndOpensTheJavaScriptGuide() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_REVIEW_BASE_URL"] else {
            throw XCTSkip("Requires the simulator review server.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.review." + UUID().uuidString
        app.launch()
        XCTAssertTrue(app.buttons["onboarding.example"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["onboarding.schedule"].exists)
        let choice = app.buttons["onboarding.slugify"]
        XCTAssertTrue(choice.exists)
        attachScreen(app, name: "First launch")
        openExample(choice, app: app)
        XCTAssertTrue(app.staticTexts["project.purpose"].waitForExistence(timeout: 45))
        let install = app.descendants(matching: .any)["setup.install"]
        for _ in 0..<8 where !install.isHittable { app.swipeUp() }
        XCTAssertTrue(install.isHittable)
        XCTAssertTrue(install.label.contains("npm install @sindresorhus/slugify"))
        XCTAssertTrue(install.label.contains("readme.md:12"))
        XCTAssertTrue(app.descendants(matching: .any)["setup.ci"].label.contains("npm test"))
        XCTAssertFalse(app.segmentedControls["setup.platform"].exists)
        attachScreen(app, name: "JavaScript installation")
    }

    func testAzureReaderDeliversNewProjectWithoutManualRefresh() throws {
        let env = ProcessInfo.processInfo.environment
        guard let base = env["GITTOK_READER_BASE_URL"], let slug = env["GITTOK_READER_NEW_SLUG"] else {
            throw XCTSkip("Requires an active review bridge and a new public repository.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.reader." + UUID().uuidString
        app.launchForReturningUser()
        openRepository(in: app, slug: slug)
        let pending = app.staticTexts["reader.pending"]
        XCTAssertTrue(pending.waitForExistence(timeout: 50))
        for _ in 0..<6 where !pending.isHittable { app.swipeUp(velocity: .slow) }
        attachScreen(app, name: "Review in progress")
        let heading = app.staticTexts["reader.heading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 240))
        XCTAssertFalse(pending.exists)
        let citation = app.descendants(matching: .any)["reader.source"].firstMatch
        for _ in 0..<7 where !citation.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(citation.isHittable)
        XCTAssertTrue(citation.label.contains(":"))
        attachScreen(app, name: "First public review")
        let setup = app.buttons["reader.pick.setup"]
        XCTAssertTrue(setup.isHittable)
        setup.tap()
        XCTAssertTrue(citation.label.contains("package.json"), citation.label)
        attachScreen(app, name: "First public setup")
    }

    func testAzureReaderFollowsRealFilesAcrossWelcomeProjects() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_READER_BASE_URL"] else {
            throw XCTSkip("Requires Azure-generated, host-checked notes on the simulator API.")
        }
        continueAfterFailure = false
        for (project, key, file) in [("Colorama", "example", "pyproject.toml:12"),
                                     ("Schedule", "schedule", "pyproject.toml:12"),
                                     ("Slugify", "slugify", "package.json:16")] {
            let app = XCUIApplication()
            app.launchEnvironment["GITTOK_BASE_URL"] = base
            app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.reader." + UUID().uuidString
            app.launch()
            let sample = app.buttons["onboarding." + key]
            XCTAssertTrue(sample.waitForExistence(timeout: 15), project)
            openExample(sample, app: app)
            XCTAssertTrue(app.staticTexts["project.purpose"].waitForExistence(timeout: 45), project)
            let notes = app.staticTexts["reader.heading"]
            for _ in 0..<10 where !notes.isHittable { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(notes.isHittable, project)
            let setup = app.buttons["reader.pick.setup"]
            for _ in 0..<3 where !setup.isHittable { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(setup.isHittable, project)
            let note = app.descendants(matching: .any)["reader.source"].firstMatch
            XCTAssertTrue(note.exists, project)
            if note.frame.maxY > app.frame.height * 0.78 { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(note.label.contains(":"), note.label)
            attachScreen(app, name: project + " code")
            setup.tap()
            XCTAssertTrue(note.label.contains(file), note.label)
            attachScreen(app, name: project + " setup")
            if project == "Colorama" {
                app.buttons["reader.pick.contribute"].tap()
                XCTAssertTrue(note.label.contains("README-hacking.md"), note.label)
                XCTAssertTrue(app.staticTexts["reader.summary"].label.contains("Generally, we are not keen"))
                attachScreen(app, name: project + " guidance")
            } else {
                app.buttons["reader.pick.practice"].tap()
                XCTAssertTrue(note.label.contains("test"), note.label)
                XCTAssertFalse(app.buttons["reader.pick.contribute"].exists)
                attachScreen(app, name: project + " practice")
            }
            app.terminate()
        }
    }

    func testCheckoutSeparatesPackageInstallFromLinuxAndWindowsDevelopment() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_REVIEW_BASE_URL"] else {
            throw XCTSkip("Requires a local GitTok API with the public project index.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.review." + UUID().uuidString
        app.launch()
        let sample = app.buttons["onboarding.example"]
        XCTAssertTrue(sample.waitForExistence(timeout: 12))
        attachScreen(app, name: "Welcome")
        sample.tap()
        XCTAssertTrue(app.staticTexts["project.purpose"].waitForExistence(timeout: 45))
        func revealStep(_ kind: String, _ value: String, _ source: String) {
            let step = app.descendants(matching: .any)["setup." + kind]
            for _ in 0..<9 where !step.isHittable { app.swipeUp() }
            XCTAssertTrue(step.isHittable, kind)
            XCTAssertTrue(step.label.contains(value), step.label)
            XCTAssertTrue(step.label.contains(source), step.label)
        }
        revealStep("runtime", "Python >=3.9", "pyproject.toml:12")
        revealStep("prepare", "make bootstrap", "README-hacking.md:57")
        revealStep("test", "make test", "README-hacking.md:58")
        attachScreen(app, name: "Linux checkout")
        let windows = app.buttons["Windows"]
        for _ in 0..<3 where !windows.isHittable { app.swipeDown() }
        XCTAssertTrue(windows.isHittable)
        windows.tap()
        revealStep("prepare", #".\bootstrap.ps1"#, "README-hacking.md:57")
        revealStep("test", #".\test.ps1"#, "README-hacking.md:58")
        attachScreen(app, name: "Windows checkout")
        revealStep("install", "pip install colorama", "README.rst:38")
        revealStep("contribution", "compatibility", "README-hacking.md:46")
        XCTAssertTrue(app.staticTexts["setup.scope"].exists)
        XCTAssertFalse(app.staticTexts["No setup file was cited."].exists)
        XCTAssertFalse(app.staticTexts["No setup steps in the files checked."].exists)
        attachScreen(app, name: "Package and contributions")
    }

    func testDecisionPreviewConnectsPurposeToRealUsageAndCode() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_REVIEW_BASE_URL"] else {
            throw XCTSkip("Requires a local GitTok API with the public project index.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.review." + UUID().uuidString
        app.launch()
        let sample = app.buttons["onboarding.example"]
        XCTAssertTrue(sample.waitForExistence(timeout: 12))
        attachScreen(app, name: "Welcome")
        sample.tap()
        let purpose = app.staticTexts["project.purpose"]
        XCTAssertTrue(purpose.waitForExistence(timeout: 50))
        XCTAssertTrue(purpose.label.contains("Windows"))
        let example = app.buttons["project.example"]
        XCTAssertTrue(example.waitForExistence(timeout: 6))
        XCTAssertTrue(example.label.contains("Fore.RED"))
        attachScreen(app, name: "Project purpose")
        example.tap()
        let excerpt = app.staticTexts["evidence.excerpt"]
        XCTAssertTrue(excerpt.waitForExistence(timeout: 8))
        XCTAssertTrue(excerpt.label.contains("print(Fore.RED"))
        XCTAssertFalse(app.buttons["Claim 1"].exists)
        attachScreen(app, name: "Usage proof")
        let tab = app.buttons.matching(NSPredicate(format: "label == %@", "What it does")).firstMatch
        XCTAssertTrue(tab.isHittable)
        tab.tap()
        XCTAssertTrue(app.staticTexts["evidence.purpose"].label.contains("terminal"))
        XCTAssertFalse(app.staticTexts["GitHub primary language"].exists)
        attachScreen(app, name: "What it does")
        app.buttons["Close dialog"].tap()
        let code = app.buttons["trace.open"]
        for _ in 0..<3 where !code.isHittable { app.swipeUp() }
        code.tap()
        XCTAssertTrue(app.staticTexts["trace.code"].waitForExistence(timeout: 6))
        app.buttons["trace.next"].tap()
        XCTAssertTrue(app.staticTexts["trace.code"].label.contains("convert_ansi"))
        attachScreen(app, name: "Inside Colorama")
    }

    func testSameFileReadingPathConnectsDisplayInputAndResult() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_REVIEW_BASE_URL"] else {
            throw XCTSkip("Requires the local API and public display sample.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.display." + UUID().uuidString
        app.launchForReturningUser()
        openRepository(in: app, slug: "LewisOrton/tailremote")
        let card = app.buttons["trace.open"]
        XCTAssertTrue(card.waitForExistence(timeout: 40))
        for _ in 0..<4 where !card.isHittable { app.swipeUp() }
        attachScreen(app, name: "Display project")
        card.tap()
        let path = app.staticTexts["trace.path"]
        XCTAssertTrue(path.waitForExistence(timeout: 5))
        XCTAssertEqual(path.label, "web/display-mode.js")
        XCTAssertTrue(app.staticTexts["trace.code"].label.contains("viewerMatchTarget('windows')"))
        XCTAssertTrue(app.staticTexts["trace.explanation"].label.contains("width"))
        let commit = String(app.staticTexts["trace.lines"].label.suffix(7))
        assertSourceCitation(in: app)
        attachScreen(app, name: "Display input")
        app.buttons["trace.next"].tap()
        XCTAssertEqual(path.label, "web/display-mode.js")
        XCTAssertTrue(app.staticTexts["trace.code"].label.contains("platform === 'windows'"))
        XCTAssertTrue(app.staticTexts["trace.explanation"].label.contains("height"))
        XCTAssertTrue(app.staticTexts["trace.lines"].label.hasSuffix(commit))
        assertSourceCitation(in: app)
        attachScreen(app, name: "Display result")
        XCTAssertFalse(app.buttons["trace.next"].exists)
    }

    func testProjectFromDiscoveryExplainsContributionRules() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_REVIEW_BASE_URL"] else {
            throw XCTSkip("Requires the local API with the public discovery sample.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.contribution." + UUID().uuidString
        app.launchForReturningUser()
        openRepository(in: app, slug: "wrong-nebula/sculta")
        let purpose = app.staticTexts["project.purpose"]
        XCTAssertTrue(purpose.waitForExistence(timeout: 45))
        XCTAssertTrue(purpose.label.contains("3D"))
        XCTAssertFalse(app.staticTexts["Repository checked."].exists)
        XCTAssertFalse(app.staticTexts["Unclassified"].exists)
        let sample = app.buttons["project.example"]
        XCTAssertTrue(sample.label.contains("box("))
        XCTAssertFalse(sample.label.contains("curl"))
        attachScreen(app, name: "Discover project")
        let contribution = app.buttons["project.contribution"]
        for _ in 0..<5 where !contribution.isHittable { app.swipeUp() }
        XCTAssertTrue(contribution.label.contains("GitHub Issues only"))
        XCTAssertTrue(contribution.label.contains("Pull requests are disabled"))
        attachScreen(app, name: "Before contributing")
        contribution.tap()
        let proof = app.staticTexts["evidence.excerpt"]
        XCTAssertTrue(proof.waitForExistence(timeout: 6))
        XCTAssertTrue(proof.label.contains("Pull requests are disabled"))
        XCTAssertTrue(app.staticTexts["CONTRIBUTING.md"].exists)
        attachScreen(app, name: "Contribution source")
    }

    func testDocumentedJavaScriptExampleReachesExportAndTest() throws {
        guard let base = ProcessInfo.processInfo.environment["GITTOK_REVIEW_BASE_URL"] else {
            throw XCTSkip("Requires the local API and a readable public ES module.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.example." + UUID().uuidString
        app.launchForReturningUser()
        openRepository(in: app, slug: "sindresorhus/slugify")
        let sample = app.buttons["project.example"]
        XCTAssertTrue(sample.waitForExistence(timeout: 40))
        XCTAssertTrue(sample.label.contains("I ♥ Dogs"))
        XCTAssertTrue(sample.label.contains("i-love-dogs"))
        let card = app.buttons["trace.open"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        attachScreen(app, name: "JavaScript project")
        for _ in 0..<4 where !card.isHittable { app.swipeUp() }
        card.tap()
        let files = ["readme.md", "index.js", "test.js"]
        let snippets = ["i-love-dogs", "export default function slugify", "assert.equal(slugify("]
        var revision: String?
        for (i, file) in files.enumerated() {
            if i > 0 { app.buttons["trace.next"].tap() }
            let path = app.staticTexts["trace.path"]
            XCTAssertTrue(path.waitForExistence(timeout: 5))
            XCTAssertEqual(path.label.lowercased(), file)
            XCTAssertTrue(app.staticTexts["trace.code"].label.contains(snippets[i]))
            if i == 1 {
                XCTAssertTrue(app.staticTexts["trace.explanation"].label.contains("separator"))
                XCTAssertTrue(app.staticTexts["trace.explanation"].label.contains("lowercase"))
            } else if i == 2 {
                XCTAssertTrue(app.staticTexts["trace.explanation"].label.contains("foo-bar"))
            }
            let current = String(app.staticTexts["trace.lines"].label.suffix(7))
            if let revision { XCTAssertEqual(revision, current) }
            revision = current
            assertSourceCitation(in: app)
            attachScreen(app, name: "JavaScript step \(i + 1)")
        }
        XCTAssertFalse(app.buttons["trace.next"].exists)
        XCTAssertTrue(app.staticTexts["trace.contribution"].exists)
        app.buttons["About these sources"].tap()
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Python files")).firstMatch.exists)
    }

    func testSelectedPythonRepositoryPublishesConnectedBlocks() throws {
        let env = ProcessInfo.processInfo.environment
        guard let base = env["GITTOK_INDEX_BASE_URL"], let slug = env["GITTOK_INDEX_REPO"],
              let revision = env["GITTOK_INDEX_COMMIT"] else {
            throw XCTSkip("Requires a configured local source-index worker and a pinned public repository.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["GITTOK_BASE_URL"] = base
        app.launchEnvironment["GITTOK_PREFERENCES_SUITE"] = "dev.gittok.index." + UUID().uuidString
        app.launchEnvironment["GITTOK_ONBOARDING"] = "skip"
        app.launch()
        openSearch(app)
        let lookup = app.buttons["lookup.open"]
        XCTAssertTrue(lookup.waitForExistence(timeout: 8))
        if !lookup.isHittable { app.swipeUp() }
        attachScreen(app, name: "Search")
        lookup.tap()
        let input = app.textFields["lookup.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText(slug)
        attachScreen(app, name: "Lookup")
        app.buttons["lookup.submit"].tap()
        if env["GITTOK_INDEX_EXPECT_COLD"] == "1" {
            XCTAssertTrue(app.descendants(matching: .any)["trace.preparing"].firstMatch.waitForExistence(timeout: 60))
            attachScreen(app, name: "Indexing")
        }
        let card = app.buttons["trace.open"]
        XCTAssertTrue(card.waitForExistence(timeout: 180))
        attachScreen(app, name: "Project")
        card.tap()
        let path = app.staticTexts["trace.path"]
        XCTAssertTrue(path.waitForExistence(timeout: 8))
        let first = path.label
        var visited: [String] = []
        var locations: [String] = []
        let next = app.buttons["trace.next"]
        let lines = app.staticTexts["trace.lines"]
        let expect = env["GITTOK_INDEX_EXPECT_EXAMPLE"]
        repeat {
            if !visited.isEmpty { next.tap() }
            XCTAssertTrue(path.label.hasSuffix(".py"))
            // Two connected functions may live in the same file.
            let location = path.label + "#" + lines.label
            XCTAssertFalse(locations.contains(location))
            locations.append(location)
            XCTAssertTrue(lines.label.contains(revision.prefix(7)))
            XCTAssertFalse(app.staticTexts["trace.code"].label.isEmpty)
            XCTAssertFalse(app.staticTexts["trace.explanation"].label.isEmpty)
            XCTAssertFalse(app.staticTexts["trace.contribution"].label.isEmpty)
            assertSourceCitation(in: app)
            visited.append(path.label)
            attachScreen(app, name: "Step \(visited.count)")
            if visited.count == 1, let expect {
                exercisePrediction(in: app, kind: expect)
                let test = app.buttons["trace.test"]
                for _ in 0..<4 where !test.isHittable { app.swipeUp() }
                XCTAssertTrue(test.isHittable)
                attachScreen(app, name: "Contribution")
                test.tap()
                XCTAssertTrue(app.staticTexts["trace.test.code"].waitForExistence(timeout: 5))
                XCTAssertFalse(app.staticTexts["trace.test.code"].label.isEmpty)
                assertSourceCitation(in: app, scope: "trace.test")
                attachScreen(app, name: "Direct test")
                app.buttons["trace.test.close"].tap()
            }
        } while next.exists && visited.count < 10
        XCTAssertFalse(next.exists)
        XCTAssertGreaterThanOrEqual(visited.count, 2)
        if let paths = env["GITTOK_INDEX_PATHS"] {
            XCTAssertEqual(visited, paths.components(separatedBy: ","))
        }
        for previous in locations.dropLast().reversed() {
            app.buttons["trace.previous"].tap()
            XCTAssertEqual(path.label + "#" + lines.label, previous)
        }
        let save = app.buttons["trace.save"]
        save.tap()
        XCTAssertEqual(save.value as? String, "Saved")
        app.terminate()
        app.launch()
        let saved = app.tabBars.buttons["Saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 15))
        saved.tap()
        let row = app.buttons["saved." + slug]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 45))
        card.tap()
        XCTAssertTrue(path.waitForExistence(timeout: 6))
        XCTAssertEqual(path.label, first)
        XCTAssertEqual(lines.label, String(locations[0].dropFirst(first.count + 1)))
        XCTAssertEqual(save.value as? String, "Saved")
    }

    private func exercisePrediction(in app: XCUIApplication, kind: String) {
        let button = app.buttons["trace.predict"]
        for _ in 0..<4 where !button.isHittable { app.swipeUp() }
        XCTAssertTrue(button.isHittable)
        button.tap()
        let heading = app.staticTexts["trace.predict.kind"]
        XCTAssertTrue(heading.waitForExistence(timeout: 6))
        XCTAssertTrue(heading.label.contains(kind == "test" ? "Test source" : "Documented example"))
        if kind == "doc" {
            XCTAssertFalse(app.staticTexts["trace.predict.expression"].label.isEmpty)
        }
        let proof = app.staticTexts["trace.proof.code"]
        XCTAssertFalse(proof.exists)
        attachScreen(app, name: "Prediction")
        app.buttons["trace.choice.0"].tap()
        XCTAssertTrue(proof.waitForExistence(timeout: 5))
        if !app.staticTexts["trace.result"].label.hasPrefix("Correct") {
            app.buttons["trace.choice.1"].tap()
        }
        XCTAssertTrue(app.staticTexts["trace.result"].label.hasPrefix("Correct"))
        XCTAssertFalse(proof.label.isEmpty)
        assertSourceCitation(in: app, scope: "trace.proof")
        attachScreen(app, name: "Evidence")
        app.buttons["trace.predict.close"].tap()
    }

    private func assertSourceCitation(in app: XCUIApplication, scope: String = "trace") {
        let citation = app.descendants(matching: .any).matching(identifier: scope + ".citation").firstMatch
        XCTAssertTrue(citation.waitForExistence(timeout: 5))
        XCTAssertTrue([XCUIElement.ElementType.link, .button].contains(citation.elementType))
        XCTAssertEqual(citation.label, "Open these lines on GitHub")
        XCTAssertTrue(citation.isEnabled)
        XCTAssertGreaterThanOrEqual(citation.frame.height, 44)
    }

    private func attachScreen(_ app: XCUIApplication, name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

}

@MainActor extension XCTestCase {
    func openRepository(in app: XCUIApplication, slug: String = "un33k/python-slugify") {
        let profile = app.tabBars.buttons["You"]
        XCTAssertTrue(profile.waitForExistence(timeout: 15))
        profile.tap()
        let lookup = app.buttons["profile.lookup"]
        for _ in 0..<5 where !lookup.isHittable { app.swipeUp() }
        XCTAssertTrue(lookup.isHittable)
        lookup.tap()
        let input = app.textFields["lookup.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText(slug)
        app.buttons["lookup.submit"].tap()
    }
}
