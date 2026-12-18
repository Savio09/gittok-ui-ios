import XCTest
@testable import GitTokCore

final class PreviewContentTests: XCTestCase {
    private func preview(_ fields: [String: Any]) throws -> RepoPreview {
        let base: [String: Any] = ["id":"o/r", "owner":"o", "name":"r", "slug":"o/r", "kind":"other", "description":"", "github_url":"https://github.com/o/r"]
        return try Wire.decoder().decode(RepoPreview.self, from: JSONSerialization.data(withJSONObject: base.merging(fields) { _, new in new }))
    }
    func testRepositoryNotesAreCitedInterpretationsFromOneCheckout() throws {
        let commit = String(repeating: "a", count: 40)
        func note(_ revision: String, kind: String = "behavior", path: String = "src/main.py",
                  host: String = "github.com", summary: String = "The handler removes whitespace.") -> [String: Any] {
            ["kind": kind, "summary": summary, "model": "Qwen3-4B-Instruct-2507-Q4_K_M",
             "source": ["kind":"file", "ref":path, "lines":"5-6",
                        "url":"https://\(host)/o/r/blob/\(revision)/\(path)#L5-L6"]]
        }
        let valid = note(commit)
        let result = try preview(["github_id": 12, "repository_notes":[valid], "index_revision":commit])
        let row = try XCTUnwrap(result.readerNotes.first)
        XCTAssertEqual(row.kind, .behavior)
        XCTAssertEqual(row.citationLabel, "src/main.py:5–6")
        XCTAssertEqual(row.summary, "The handler removes whitespace.")
        XCTAssertTrue(result.setupSteps.isEmpty)
        XCTAssertTrue(try preview(["reader_pending": true]).readerPending == true)
        XCTAssertTrue(try preview([:]).readerNotes.isEmpty)
        for values in [[valid, valid], [note("main")], [note(commit, kind: "shell")],
                       [note(commit, path: "../evil.py")], [note(commit, host: "github.com.example.org")],
                       [note(commit, summary: "Run this: https://example.org")],
                       [note(String(repeating: "b", count: 40))]] {
            let project = try preview(["github_id":12, "repository_notes": values, "index_revision":commit])
            XCTAssertTrue(project.readerNotes.isEmpty)
        }
        let mismatched: [String: Any] = ["kind":"install","text":"npm install demo",
              "source":["kind":"file","ref":"README.md","lines":"1-1",
                        "url":"https://github.com/o/r/blob/\(String(repeating: "b", count: 40))/README.md#L1-L1"]]
        XCTAssertTrue(try preview(["github_id":12, "repository_notes":[valid],"setup_guide":[mismatched]]).readerNotes.isEmpty)
    }

    func testSetupSeparatesLinuxAndWindowsAndRejectsMismatchedCitations() throws {
        let revision = String(repeating: "a", count: 40)
        func step(_ revision: String, kind: String = "prepare", path: String = "README-hacking.md",
                  anchor: String = "#L57-L57", slug: String = "o/r") -> [String: Any] {
            ["kind":kind, "text":"make bootstrap", "windows":#".\bootstrap.ps1"#, "origin":"local_static",
             "source":["ref":path, "kind":"file", "lines":"57-57",
                       "url":"https://github.com/\(slug)/blob/\(revision)/\(path)\(anchor)"]]
        }
        let good = step(revision)
        let project = try preview(["setup_guide":[good], "index_revision":revision])
        let row = try XCTUnwrap(project.setupSteps.first)
        XCTAssertEqual(row.text, "make bootstrap")
        XCTAssertEqual(row.windows, #".\bootstrap.ps1"#)
        XCTAssertEqual(row.citationLabel, "README-hacking.md:57")
        XCTAssertEqual(row.link.absoluteString, "https://github.com/o/r/blob/\(revision)/README-hacking.md#L57-L57")
        XCTAssertTrue(try preview([:]).setupSteps.isEmpty)
        for invalid in [step("main"), step(revision, slug:"o/other"), step(revision, path:"../file"),
                        step(revision, anchor:"#L91-L91"), step(revision, kind:"shell")] {
            XCTAssertTrue(try preview(["setup_guide":[invalid]]).setupSteps.isEmpty)
        }
        XCTAssertTrue(try preview(["setup_guide":[good],"index_revision":String(repeating: "b", count: 40)]).setupSteps.isEmpty)
        let other = step(String(repeating: "b", count: 40), kind: "test")
        XCTAssertTrue(try preview(["setup_guide":[good, other]]).setupSteps.isEmpty)
        XCTAssertTrue(try preview(["setup_guide":[good, good]]).setupSteps.isEmpty)
    }

    func testBriefPrioritizesBehaviorAndKeepsExactProvenance() throws {
        func fact(_ label: String, _ excerpt: String, _ ref: String) -> [String: Any] {
            ["label": label, "explanation": "Provenance", "evidence_status": "supported",
             "source": ["ref": ref, "kind": ref == "language" ? "metadata" : "file"], "excerpt": excerpt]
        }
        let project = try preview(["description": "A library", "sections": [
            ["kind": "idea", "title": "Project", "claims": [
                fact("GitHub primary language", "English", "language"),
                fact("README passage", "Reader\n======", "README.rst"),
                fact("README passage", "Turns a folder of notes\ninto a website.", "README.md")
            ]],
            ["kind": "how", "title": "Usage", "claims": [fact("Usage example", "    build('notes')", "README.md")]]
        ]])
        let brief = project.projectBrief
        XCTAssertEqual(brief.purpose, "Turns a folder of notes into a website.")
        XCTAssertEqual(brief.purposeID, project.evidenceEntries[2].id)
        XCTAssertEqual(brief.example?.claim.excerpt, "    build('notes')")
        XCTAssertEqual(brief.sources.first?.id, brief.purposeID)
        XCTAssertFalse(brief.sources.contains { $0.claim.source.ref == "language" })
    }
    func testDocumentedExampleSeparatesOutputOnlyWhenTheSourceShowsIt() {
        let slug = DocumentedExample("import slugify from 'slugify';\n\nslugify('I ♥ Dogs');\n//=> 'i-love-dogs'")
        XCTAssertEqual(slug.operation, "slugify('I ♥ Dogs');")
        XCTAssertEqual(slug.output, "'i-love-dogs'")
        let interactive = DocumentedExample("    >>> items = [[1, 2]]\r\n    >>> list(flatten(items))\r\n    [1, 2]")
        XCTAssertEqual(interactive.operation, "items = [[1, 2]]\nlist(flatten(items))")
        XCTAssertEqual(interactive.output, "[1, 2]")
        let color = DocumentedExample("    from colorama import Fore\n    print(Fore.RED + 'red')\n    print('next')")
        XCTAssertEqual(color.operation, "from colorama import Fore\nprint(Fore.RED + 'red')")
        XCTAssertNil(color.output)
        XCTAssertNil(DocumentedExample("print(value)\n# expected: True").output)
        XCTAssertNil(DocumentedExample("call()\n//=>").output)
        XCTAssertNil(DocumentedExample(">>> missing()\nTraceback (most recent call last):").output)
        XCTAssertEqual(DocumentedExample("    import schedule\n    import time\n\n    def job():\n        print('work')\n\n    schedule.every(10).seconds.do(job)").operation,
                       "def job():\n    print('work')\nschedule.every(10).seconds.do(job)")
    }
    func testBriefKeepsTheProjectAndContributionAdviceReadable() throws {
        func row(_ label: String, _ file: String, _ quote: String) -> [String: Any] {
            ["label": label, "explanation":"Source", "evidence_status":"supported", "excerpt":quote,
             "source":["kind":"file","ref":file, "lines":"1-2",
                       "url":"https://github.com/o/r/blob/" + String(repeating:"a",count:40) + "/" + file + "#L1-L2"]]
        }
        let quote = "**Report a [bug](docs/reporting.md) first.** Patches need a test."
        let project = try preview(["sections":[
            ["kind":"idea","title":"Project","claims":[row("README passage","README.md","> Slugify a string\n\nUseful for URLs, filenames, and IDs.")]],
            ["kind":"decision","title":"Contribution documents","claims":[row("Contribution document","CONTRIBUTING.md",quote)]]
        ]])
        XCTAssertEqual(project.projectBrief.purpose, "Slugify a string. Useful for URLs, filenames, and IDs.")
        XCTAssertEqual(project.projectBrief.contribution?.summary, "Report a bug first. Patches need a test.")
        XCTAssertEqual(project.projectBrief.contribution?.source.claim.excerpt,quote)
        let missing = try preview(["description":"Small library."])
        XCTAssertNil(missing.projectBrief.contribution)
        let description = "A code editor rebuilt from scratch in Rust."
        let report = try preview(["description": description, "sections": [
            ["kind":"idea","title":"Project","claims":[row("README passage","README.md", String(repeating:"The ledger tracks project milestones. ",count:6))]]
        ]])
        XCTAssertEqual(report.projectBrief.purpose, description)
        let choices = DocumentedExample("tool start                                   # start here\ntool stop   # stop")
        XCTAssertEqual(choices.operation,"tool start  # start here\ntool stop  # stop")
        XCTAssertEqual(DocumentedExample("renderer <<'EOF'\nbox(2, 3)\nEOF").operation, "box(2, 3)")
    }

    func testBriefRejectsDecorationAndDoesNotInventMissingBehavior() throws {
        for badge in ["[Compare releases](https://example.org).", ".. image:: https://example.org/build.svg", "[![CI](badge.svg)](url)", "Project\n------", ""] {
            let p = try preview(["description": "Send events.", "sections": [["kind":"idea","title":"Project","claims":[
                ["label":"README passage", "explanation":"Documentation", "excerpt": badge, "source":["kind":"file","ref":"README.rst"],"evidence_status":"supported"]
            ]]]])
            XCTAssertEqual(p.projectBrief.purpose, "Send events.")
            XCTAssertNil(p.projectBrief.example)
        }
        XCTAssertNil(try preview([:]).projectBrief.purpose)
    }
    func testMissingRepositoryDescriptionReportsOnlyTheExactSourceMetadataField() throws {
        for description in ["", "  \n\t"] {
            let empty = try preview(["description": description])
            XCTAssertTrue(empty.isRepositoryDescriptionMissing)
            let purpose: [String: Any] = ["label": "Purpose", "source": ["kind": "file", "ref": "README.md"], "explanation": "Turns rows into a report."]
            let classifier: [String: Any] = ["label": "Classification", "source": ["kind": "file", "ref": "package.json"], "explanation": "Classified as a backend from an Express declaration."]
            for claim in [purpose, classifier] {
                let repo = try preview(["description": description, "sections": [["kind": "idea", "title": "Repository descriptions", "claims": [claim]]]])
                XCTAssertTrue(repo.isRepositoryDescriptionMissing, "Source text neither supplies nor disproves the separate repository metadata field.")
                XCTAssertEqual(repo.previewPages.first?.claims.first?.readableSourceSummary, claim["explanation"] as? String)
            }
        }
        XCTAssertFalse(try preview(["description": "  Author description\n"]).isRepositoryDescriptionMissing)
        XCTAssertFalse(try preview(["presentation": "walkthrough", "description": ""]).isRepositoryDescriptionMissing)
        XCTAssertFalse(try preview(["presentation": "walkthrough", "description": " \n"]).isRepositoryDescriptionMissing)
    }
    func testDescriptionPagesAreAttributedToRepositoryMetadata() throws {
        let description = "A repository owner's description."
        let synthetic = try preview(["description": description])
        XCTAssertEqual(synthetic.previewPages.first?.provenance, .repositoryDescription)
        let duplicate = try preview(["description": description, "sections": [["kind": "idea", "title": "Purpose", "body": description]]])
        XCTAssertEqual(duplicate.previewPages.count, 1)
        XCTAssertEqual(duplicate.previewPages.first?.provenance, .repositoryDescription)
        let fileClaim: [String: Any] = ["label": "Purpose", "source": ["kind": "file", "ref": "README.md"], "explanation": description]
        let sourced = try preview(["description": description, "sections": [["kind": "idea", "title": "Purpose", "body": description, "claims": [fileClaim]]]])
        XCTAssertEqual(sourced.previewPages.count, 1)
        XCTAssertEqual(sourced.previewPages.first?.provenance, .sourceSection)
    }
    func testWalkthroughAndMediaDoNotInheritDescriptionHeuristic() throws {
        let body = "Accepted source narrative."
        let section: [String: Any] = ["kind": "idea", "title": "Purpose", "body": body]
        let story = try preview(["presentation": "walkthrough", "description": body, "sections": [section]])
        XCTAssertEqual(story.previewPages.first?.provenance, .sourceSection)
        let metadata: [String: Any] = ["label": "Description", "source": ["kind": "metadata", "ref": "description"], "explanation": body]
        let capture = try preview(["sections": [["kind": "idea", "title": "Description", "body": body, "claims": [metadata], "evidence_mode": "not_executed", "media": ["kind": "video", "url": "https://example.com/demo.mp4", "evidence_mode": "observed_running"]]]])
        XCTAssertEqual(capture.previewPages.first?.provenance, .repositoryMetadata)
        XCTAssertEqual(capture.previewPages.first?.media?.evidenceMode, "observed_running")
        XCTAssertEqual(capture.previewPages.first?.evidenceMode, "not_executed")
    }
    func testMetadataAttributionRequiresEveryClaimSourceToBeExplicitMetadata() throws {
        let metadata: [String: Any] = ["label": "Language", "source": ["kind": "metadata", "ref": "language"], "explanation": "GitHub reports Swift."]
        func page(_ claims: [[String: Any]]) throws -> PreviewPage {
            try XCTUnwrap(preview(["sections": [["kind": "stack", "title": "Stack", "body": "Context", "claims": claims]]]).previewPages.first)
        }
        XCTAssertEqual(try page([metadata]).provenance, .repositoryMetadata)
        for kind in ["file", "future", ""] {
            var mixed = metadata
            mixed["additional_sources"] = [["kind": kind, "ref": "README.md"]]
            XCTAssertEqual(try page([mixed]).provenance, .sourceSection)
        }
        var absent = metadata; absent["source"] = ["ref": "language"]
        XCTAssertEqual(try page([absent]).provenance, .sourceSection)
        XCTAssertEqual(try page([]).provenance, .sourceSection)
    }
    func testSetupSummarySourceAndEvidenceStayOnTheSameClaim() throws {
        let narrative: [String: Any] = ["label":"Handoff", "source":["kind":"file", "ref":"CONTRIBUTING.md"], "explanation":"Read the contribution guide."]
        let commands: [[String: Any]] = ["web/package.json", "tools/package.json"].map { path in
            ["label":"Declared build", "source":["kind":"file", "ref":path], "explanation":"\(path) declares vite build.", "supports":"A generic declaration.", "evidence_status":"supported"]
        }
        let repo = try preview(["sections":[["kind":"handoff", "title":"Next", "claims":[narrative]]], "source_context":["scope":"selected_source", "commit":String(repeating:"a", count:40), "sections":[["kind":"setup", "title":"Commands", "claims":commands]]]])
        XCTAssertEqual(repo.setupSummary, "web/package.json declares vite build.")
        XCTAssertEqual(repo.setupSource?.ref, "web/package.json")
        XCTAssertEqual(repo.setupEvidenceEntry?.id, repo.evidenceEntries[1].id)
        XCTAssertNotEqual(repo.setupEvidenceEntry?.id, repo.evidenceEntries[2].id)
        XCTAssertEqual(repo.setupEvidenceEntry?.claim.status, .supported)
    }
    func testSetupFallbackPreservesExactExcerptThenBodyWithoutInventingAFile() throws {
        var claim: [String: Any] = ["label":"Command", "source":["kind":"metadata", "ref":"description"], "explanation":"  ", "excerpt":"  make test\n", "supports":"Generic evidence wording"]
        func make(_ claim: [String: Any]) throws -> RepoPreview {
            try preview(["sections":[["kind":"setup", "title":"Setup", "body":"Read the platform-specific setup notes.", "claims":[claim]]]])
        }
        XCTAssertEqual(try make(claim).setupSummary, "  make test\n")
        XCTAssertNil(try make(claim).setupSource)
        XCTAssertEqual(try make(claim).setupEvidenceEntry?.claim.status, .unknown)
        claim["excerpt"] = "\n "
        XCTAssertEqual(try make(claim).setupSummary, "Read the platform-specific setup notes.")
        XCTAssertNil(try preview([:]).setupSummary)
        XCTAssertNil(try preview([:]).setupEvidenceEntry)
        let bodyOnly = try preview(["sections":[["kind":"setup", "title":"Setup", "body":"Declared setup is unavailable."]]])
        XCTAssertEqual(bodyOnly.setupSummary, "Declared setup is unavailable.")
        XCTAssertNil(bodyOnly.setupSource)
        XCTAssertNil(bodyOnly.setupEvidenceEntry)
    }
    func testZeroOneAndManyPreviewPagesFollowActualContent() throws {
        XCTAssertTrue(try preview([:]).previewPages.isEmpty)
        XCTAssertEqual(try preview(["description":"Actual provider description"]).previewPages.count, 1)
        let sections = (0..<12).map { ["kind":"how", "title":"Capture \($0)", "media":["kind":"image", "url":"https://example.com/\($0).png", "evidence_mode":"observed_running"]] as [String: Any] }
        let repo = try preview(["sections":sections])
        XCTAssertEqual(repo.previewPages.count, 12)
        XCTAssertEqual(repo.previewPages.map(\.title), (0..<12).map { "Capture \($0)" })
        XCTAssertEqual(Set(repo.previewPages.map(\.id)).count, 12)
    }
    func testMediaExecutionDoesNotPromoteSourceClaims() throws {
        let claim: [String: Any] = ["label":"Declared function", "source":["ref":"main.go"], "explanation":"A source declaration"]
        let repo = try preview(["evidence_mode":"observed_running", "media":["kind":"video", "url":"https://example.com/demo.mp4", "evidence_mode":"observed_running"], "sections":[["kind":"how", "title":"Source", "claims":[claim]]]])
        XCTAssertEqual(repo.previewPages.first?.media?.evidenceMode, "observed_running")
        XCTAssertNil(repo.previewPages.first?.evidenceMode)
        XCTAssertNil(repo.previewPages.last?.evidenceMode)
        XCTAssertNil(repo.evidenceEntries.first?.evidenceMode)
    }
    func testMissingMediaModeRemainsUnknownEvenWhenSectionIsObserved() throws {
        let repo = try preview(["sections":[["kind":"how", "title":"Capture", "evidence_mode":"observed_running", "media":["kind":"image", "url":"https://example.com/shot.png"]]]])
        XCTAssertEqual(repo.previewPages.first?.evidenceMode, "observed_running")
        XCTAssertNil(repo.previewPages.first?.media?.evidenceMode)
        XCTAssertEqual(ExecutionEvidence.label(for: repo.previewPages.first?.media?.evidenceMode), "Execution unknown")
    }
    func testDuplicateClaimLabelsRemainIndependentlySelectable() throws {
        let claims = ["a/package.json", "b/package.json"].map { ["label":"Declares command build", "source":["ref":$0, "lines":"6"], "explanation":$0] as [String: Any] }
        let repo = try preview(["sections":[["kind":"setup", "title":"Commands", "claims":claims]]])
        XCTAssertEqual(repo.evidenceEntries.count, 2)
        XCTAssertNotEqual(repo.evidenceEntries[0].id, repo.evidenceEntries[1].id)
        XCTAssertEqual(repo.evidenceEntries[1].claim.source.ref, "b/package.json")
    }
    func testOptionalMediaFitAndSignalsRoundTripWithoutLosingSources() throws {
        let repo = try preview(["media":["kind":"image", "url":"https://example.com/shot.png"], "fit":["summary":"Provider fit", "dimensions":[["name":"Setup", "level":2, "word":"Some setup"]]], "signals":[["value":"Go", "reason":"you_know"]]])
        let saved = try JSONDecoder().decode(RepoPreview.self, from: JSONEncoder().encode(repo))
        XCTAssertEqual(saved.media?.url, "https://example.com/shot.png")
        XCTAssertEqual(saved.fit?.summary, "Provider fit")
        XCTAssertEqual(saved.signals?.first?.value, "Go")
    }
    func testUnknownArtifactKindAndUnsafeURLHaveConservativeRendering() throws {
        let repo = try preview(["media":["kind":"future_format", "url":"javascript:alert(1)"]])
        XCTAssertEqual(repo.media?.renderingKind, .unsupported)
        XCTAssertNil(repo.media?.safeURL)
        XCTAssertEqual(repo.previewPages.count, 1)
    }
    func testMixedCaptureAndSourceSectionRetainsIndependentSourceMode() throws {
        let section: [String: Any] = ["kind":"how", "title":"How", "body":"A source explanation", "evidence_mode":"not_executed", "media":["kind":"image", "url":"https://example.com/capture.png", "evidence_mode":"observed_running"]]
        let repo = try preview(["sections":[section]])
        XCTAssertEqual(repo.previewPages.first?.evidenceMode, "not_executed")
        XCTAssertEqual(repo.previewPages.first?.media?.evidenceMode, "observed_running")
    }
    func testInsertingContentDoesNotReassignExistingPageOrClaimIdentity() throws {
        func section(_ name: String) -> [String: Any] {
            ["kind":"how", "title":name, "claims":[["label":"Same label", "source":["ref":"\(name).go"], "explanation":name]]]
        }
        let before = try preview(["sections":[section("A"), section("B")]])
        let after = try preview(["sections":[section("X"), section("A"), section("B")]])
        XCTAssertEqual(before.previewPages[0].id, after.previewPages[1].id)
        XCTAssertEqual(before.evidenceEntries[0].id, after.evidenceEntries[1].id)
    }
    func testEvidenceIdentityIncludesItsSectionProvenance() throws {
        let claim: [String: Any] = ["label":"Same", "source":["ref":"main.go"], "explanation":"E"]
        let source: [String: Any] = ["kind":"how", "title":"Same title", "evidence_mode":"not_executed", "claims":[claim]]
        let captured: [String: Any] = ["kind":"how", "title":"Same title", "evidence_mode":"observed_running", "claims":[claim]]
        let before = try preview(["sections":[source]])
        let after = try preview(["sections":[captured, source]])
        XCTAssertEqual(before.evidenceEntries[0].id, after.evidenceEntries[1].id)
        XCTAssertNotEqual(before.evidenceEntries[0].id, after.evidenceEntries[0].id)
    }
    func testBodyOnlyActivityIsAvailableAsOrderedPreviewContent() throws {
        let repo = try preview(["sections":[["kind":"activity", "title":"Project activity", "body":"The inspected activity context."]]])
        XCTAssertEqual(repo.previewPages.count, 1)
        XCTAssertEqual(repo.previewPages.first?.body, "The inspected activity context.")
    }
    func testSameTitledSectionsAssociateTheCorrectClaimsWithEachPage() throws {
        let claim: [String: Any] = ["label":"Declared command", "source":["ref":"package.json"], "explanation":"E"]
        let repo = try preview(["sections":[["kind":"how", "title":"Shared heading", "claims":[claim]], ["kind":"setup", "title":"Shared heading", "claims":[claim]]]])
        let setup = try XCTUnwrap(repo.previewPages.first(where: { $0.kind == "setup" }))
        let setupEntry = try XCTUnwrap(repo.evidenceEntries.first(where: { $0.sectionKind == "setup" }))
        XCTAssertEqual(setup.evidenceIDs, [setupEntry.id])
        XCTAssertNotEqual(setup.evidenceIDs.first, repo.evidenceEntries.first?.id)
    }
    func testSetupSummarySkipsCaptureOnlySectionsAndRetainsLaterBodyNotes() throws {
        let capture: [String: Any] = ["kind":"setup", "title":"Capture", "media":["kind":"image", "url":"https://example.com/setup.png"]]
        let body: [String: Any] = ["kind":"setup", "title":"Setup notes", "body":"Requires the declared toolchain."]
        let command: [String: Any] = ["kind":"setup", "title":"Commands", "claims":[["label":"Declared command", "source":["ref":"package.json"], "explanation":"E"]]]
        XCTAssertEqual(try preview(["sections":[capture, body]]).setupSection?.body, "Requires the declared toolchain.")
        XCTAssertEqual(try preview(["sections":[capture, body, command]]).setupSection?.title, "Commands")
        XCTAssertNil(try preview(["sections":[capture]]).setupSection)
    }


    func testOnlyAcceptedWalkthroughSuppressesRedundantDescriptionPage() throws {
        let section: [String: Any] = ["id":"scene-1", "kind":"how", "title":"How it works", "body":"A request reaches the handler.", "claims":[["id":"statement-1", "label":"A request reaches the handler.", "source":["ref":"handler.go"], "explanation":"The handler receives the request."]]]
        let legacy = try preview(["description":"A provider description.", "sections":[section]])
        let story = try preview(["description":"A provider description.", "presentation":"walkthrough", "sections":[section]])
        XCTAssertEqual(legacy.previewPages.count, 2)
        XCTAssertEqual(story.previewPages.count, 1)
        XCTAssertEqual(story.previewPages.first?.body, "A request reaches the handler.")
        XCTAssertEqual(story.sections?.first?.id, "scene-1")
        XCTAssertEqual(story.sections?.first?.claims?.first?.id, "statement-1")
        XCTAssertEqual(story.evidenceEntries.first?.claim.allSources.map(\.ref), ["handler.go"])
    }
    func testAcceptedStatementAndSceneIdentitiesSurviveEditorialChanges() throws {
        func story(_ body: String) throws -> RepoPreview {
            try preview(["presentation":"walkthrough", "sections":[["id":"scene-1", "kind":"how", "title":"How it works", "body":body, "claims":[["id":"statement-1", "label":body, "source":["ref":"main.go"], "explanation":body]]]]])
        }
        let before = try story("First accepted wording.")
        let after = try story("Revised accepted wording.")
        XCTAssertEqual(before.previewPages.first?.id, after.previewPages.first?.id)
        XCTAssertEqual(before.evidenceEntries.first?.id, after.evidenceEntries.first?.id)
    }

    func testLimitedContextKeepsBodyOnlyCoverageAndOriginalObservationTime() throws {
        let sections: [[String: Any]] = [["kind": "setup", "title": "Setup notes", "body": "No command was established."], ["kind": "decision", "title": "Inspection limits", "body": "Only six source files were inspected."]]
        let context: [String: Any] = ["scope": "story_sources", "commit": String(repeating: "a", count: 40), "captured_at": "2026-11-02T10:00:00Z", "metadata_observed_at": "2026-11-01T12:00:00.123Z", "sections": sections]
        let repo = try preview(["source_context": context])
        XCTAssertEqual(repo.setupSection?.body, "No command was established.")
        XCTAssertEqual(repo.coverageNotes, ["Only six source files were inspected."])
        XCTAssertEqual(repo.sourceContext?.scopeLabel, "Context is limited to the sources inspected for this walkthrough.")
        XCTAssertEqual(repo.sourceContext?.metadataObservedDate?.timeIntervalSince1970 ?? 0, 1793534400.123, accuracy: 0.001)
        XCTAssertTrue(repo.previewPages.isEmpty)
        let reopened = try JSONDecoder().decode(RepoPreview.self, from: JSONEncoder().encode(repo))
        XCTAssertEqual(reopened.sourceContext?.metadataObservedAt, "2026-11-01T12:00:00.123Z")
        XCTAssertEqual(reopened.coverageNotes, repo.coverageNotes)
        for timestamp: Any in [NSNull(), "invalid"] {
            let unknown = try preview(["source_context": ["scope": "future_scope", "metadata_observed_at": timestamp, "sections": sections]])
            XCTAssertEqual(unknown.sourceContext?.scopeLabel, "The scope of this source context is unknown.")
            XCTAssertNil(unknown.sourceContext?.metadataObservedDate)
            XCTAssertEqual(unknown.setupSection?.body, repo.setupSection?.body)
        }
        XCTAssertNil(try preview([:]).sourceContext)
    }
    func testContextClaimIdentityIsSeparateAndStableWithoutExplicitIDs() throws {
        let claim: [String: Any] = ["label": "Same", "source": ["ref": "README.md"], "explanation": "Declared behavior"]
        let section: [String: Any] = ["kind": "how", "title": "Shared heading", "claims": [claim]]
        let old = try preview(["sections": [section]])
        let composed = try preview(["sections": [section], "source_context": ["scope": "selected_source", "sections": [section]]])
        let inserted = try preview(["sections": [section], "source_context": ["scope": "selected_source", "sections": [["kind": "setup", "title": "Other", "claims": [claim]], section]]])
        XCTAssertEqual(composed.evidenceEntries.count, 2)
        XCTAssertEqual(Set(composed.evidenceEntries.map(\.id)).count, 2)
        XCTAssertEqual(composed.evidenceEntries.first?.id, old.evidenceEntries.first?.id)
        XCTAssertEqual(composed.evidenceEntries.last?.id, inserted.evidenceEntries.last?.id)
        XCTAssertEqual(composed.previewPages.first?.evidenceIDs, old.previewPages.first?.evidenceIDs)
    }

}
