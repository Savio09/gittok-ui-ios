import XCTest
@testable import GitTokCore

final class SourceContextFixtureTests: XCTestCase {
    private func fixture(_ name: String) throws -> RepoPreview {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: Self.self)
        #endif
        let directory = try XCTUnwrap(bundle.url(forResource: "Fixtures", withExtension: nil))
        return try Wire.decoder().decode(RepoPreview.self, from: Data(contentsOf: directory.appendingPathComponent("context-" + name + ".json")))
    }
    func testGoComposedFixturesKeepNarrationAndSourceEvidenceSeparate() throws {
        let source = try fixture("source-report")
        XCTAssertFalse(source.isWalkthrough)
        XCTAssertNil(source.sourceContext)
        XCTAssertEqual(source.kind, "frontend")
        XCTAssertNotNil(source.setupSection)
        for (name, scope) in [("selected", "selected_source"), ("limited", "story_sources"), ("mismatched", "story_sources"), ("metadata", "metadata_only")] {
            let repo = try fixture("walkthrough-" + name)
            XCTAssertEqual(repo.githubId, source.githubId)
            XCTAssertEqual(repo.sourceContext?.scope, scope)
            XCTAssertEqual(repo.sourceContext?.commit, String(repeating: "a", count: 40))
            XCTAssertEqual(repo.previewPages.count, 3)
            let beats = try XCTUnwrap(repo.storyboardBeats)
            XCTAssertEqual(beats.count, 5)
            XCTAssertEqual(beats.last?.sceneKind, "handoff")
            XCTAssertEqual(Set(beats.map(\.evidenceID)).count, 5)
            XCTAssertEqual(repo.previewPages.flatMap(\.evidenceIDs), beats.map(\.evidenceID))
            XCTAssertEqual(Set(repo.evidenceEntries.map(\.id)).count, repo.evidenceEntries.count)
            XCTAssertEqual(repo.evidenceMode, "not_executed")
            if scope == "metadata_only" {
                XCTAssertNil(repo.sourceContext?.metadataObservedDate)
                XCTAssertNil(repo.setupSection)
                XCTAssertEqual(repo.kindStatus, .unknown)
                XCTAssertEqual(repo.evidenceEntries.count, 5)
            } else {
                XCTAssertEqual(repo.sourceContext?.metadataObservedAt, "2026-11-01T11:59:59Z")
                XCTAssertNotNil(repo.sourceContext?.metadataObservedDate)
                XCTAssertNotNil(repo.setupSection)
                XCTAssertGreaterThan(repo.evidenceEntries.count, beats.count)
            }
            XCTAssertFalse(repo.coverageNotes.isEmpty)
        }
        let selected = try fixture("walkthrough-selected")
        XCTAssertEqual(selected.kind, source.kind)
        XCTAssertEqual(selected.kindStatus, source.kindStatus)
        XCTAssertEqual(selected.metrics?.map(\.value), source.metrics?.map(\.value))
        XCTAssertEqual(selected.setupSection?.claims?.map(\.excerpt), source.setupSection?.claims?.map(\.excerpt))
    }
    func testContributionDocumentsRemainQualifiedPinnedEvidenceOutsideSetupAndScenes() throws {
        let linked = "The linked documents are source evidence. Their guidance and applicability have not been verified."
        for name in ["source-report", "walkthrough-selected", "walkthrough-limited", "walkthrough-mismatched"] {
            let repo = try fixture(name)
            let documents = repo.evidenceEntries.filter { $0.sectionTitle == "Contribution documents" }
            XCTAssertEqual(documents.count, 1, name)
            let entry = try XCTUnwrap(documents.first, name)
            XCTAssertEqual(entry.sectionKind, "decision")
            XCTAssertEqual(entry.evidenceMode, "not_executed")
            XCTAssertEqual(entry.claim.label, "Contribution document")
            XCTAssertEqual(entry.claim.status, .supported)
            XCTAssertEqual(entry.claim.source.kind, "file")
            XCTAssertEqual(entry.claim.source.ref, "CONTRIBUTING.md")
            XCTAssertEqual(entry.claim.source.lines, "3-3")
            XCTAssertEqual(entry.claim.source.url, "https://github.com/owner/project/blob/" + String(repeating: "a", count: 40) + "/CONTRIBUTING.md#L3-L3")
            XCTAssertEqual(entry.claim.excerpt, "Read the tests.")
            XCTAssertEqual(entry.claim.readableSourceSummary, "The inspected document \"CONTRIBUTING.md\" states: \"Read the tests.\".")
            XCTAssertEqual(entry.claim.limit, "Its instructions were not executed or verified; this document's path does not establish repository-wide applicability.")
            XCTAssertTrue(repo.coverageNotes.contains(linked), name)
            XCTAssertEqual(repo.setupEvidenceEntry?.sectionKind, "setup")
            XCTAssertEqual(repo.setupSource?.ref, "package.json")
            XCTAssertTrue(repo.setupSummary?.contains("scripts → dev") == true)
            XCTAssertFalse(repo.previewPages.flatMap(\.evidenceIDs).contains(entry.id))
            XCTAssertFalse(repo.storyboardBeats?.contains(where: { $0.evidenceID == entry.id }) == true)
        }
    }
    func testContributionUnavailableMetadataKeepsExistingScenesAndCoverage() throws {
        let repo = try fixture("walkthrough-metadata")
        XCTAssertTrue(repo.coverageNotes.contains(where: { $0.contains("Contribution guidance is unavailable in the inspected sources.") }))
        XCTAssertTrue(repo.coverageNotes.contains(where: { $0.contains("Source analysis is unavailable for this walkthrough.") }))
        XCTAssertFalse(repo.evidenceEntries.contains(where: { $0.sectionTitle == "Contribution documents" }))
        XCTAssertNil(repo.setupEvidenceEntry)
        XCTAssertEqual(repo.previewPages.count, 3)
        XCTAssertEqual(repo.storyboardBeats?.count, 5)
    }
    func testStandaloneDocumentsPreserveProducerLabelsAndQualifiedEvidenceOutsideSetupAndNarration() throws {
        let cases = [
            ("mixed", ["Contribution document", "Architecture document"], ["CONTRIBUTING.md", "ARCHITECTURE.md"],
             ["Read the tests.", "The document separates the browser from its data adapter."]),
            ("standalone", ["Setup document", "Testing document"], ["SETUP.md", "TESTING.md"],
             ["The document recommends installing the declared dependencies.", "The document recommends running the declared test script."])
        ]
        for (name, labels, paths, excerpts) in cases {
            let repo = try fixture("standalone-walkthrough-" + name)
            let documents = repo.evidenceEntries.filter { $0.sectionTitle == "Contribution documents" }
            XCTAssertTrue(repo.isWalkthrough, name)
            XCTAssertEqual(repo.sourceContext?.scope, "selected_source", name)
            XCTAssertEqual(documents.map(\.claim.label), labels, name)
            XCTAssertEqual(documents.compactMap(\.claim.excerpt), excerpts, name)
            XCTAssertEqual(documents.map(\.claim.source.ref), paths, name)
            for (entry, path) in zip(documents, paths) {
                XCTAssertEqual(entry.sectionKind, "decision", name)
                XCTAssertEqual(entry.evidenceMode, "not_executed", name)
                XCTAssertEqual(entry.claim.status, .supported, name)
                XCTAssertEqual(entry.claim.source.kind, "file", name)
                XCTAssertEqual(entry.claim.source.lines, "3-3", name)
                XCTAssertEqual(entry.claim.source.url, "https://github.com/owner/project/blob/" + String(repeating: "a", count: 40) + "/" + path + "#L3-L3", name)
                XCTAssertEqual(entry.claim.supports, "An attributed passage from this document at the cited revision.", name)
                XCTAssertEqual(entry.claim.limit, "Its instructions were not executed or verified; this document's path does not establish repository-wide applicability.", name)
                XCTAssertFalse(repo.previewPages.flatMap(\.evidenceIDs).contains(entry.id), name)
                XCTAssertFalse(repo.storyboardBeats?.contains(where: { $0.evidenceID == entry.id }) == true, name)
            }
            XCTAssertTrue(repo.coverageNotes.contains("The linked documents are source evidence. Their guidance and applicability have not been verified."), name)
            XCTAssertEqual(repo.setupSection?.claims?.map(\.label), ["Declares command dev", "Declares command test"], name)
            XCTAssertEqual(repo.setupSource?.ref, "package.json", name)
            XCTAssertTrue(repo.setupSummary?.contains("scripts → dev") == true, name)
            XCTAssertEqual(repo.previewPages.count, 3, name)
            XCTAssertEqual(repo.previewPages.map(\.kind), ["how", "idea", "idea"], name)
            XCTAssertEqual(repo.previewPages.map(\.title), ["How it works", "What it does", "What it does"], name)
            let narrative = repo.previewPages.flatMap(\.claims)
            XCTAssertEqual(narrative.map(\.label), ["Purpose", "Input", "Mechanism", "Result", "Purpose", "Purpose"], name)
            let narrativePath = name == "mixed" ? "ARCHITECTURE.md" : "Dockerfile"
            let narrativeExcerpt = name == "mixed" ? "# Architecture" : "FROM node:20"
            XCTAssertEqual(narrative.map(\.source.ref), Array(repeating: narrativePath, count: 6), name)
            XCTAssertEqual(narrative.compactMap(\.excerpt), Array(repeating: narrativeExcerpt, count: 6), name)
            XCTAssertEqual(narrative.compactMap(\.source.lines), Array(repeating: "1-1", count: 6), name)
            XCTAssertEqual(narrative.compactMap(\.source.url), Array(repeating: "https://github.com/owner/project/blob/" + String(repeating: "a", count: 40) + "/" + narrativePath + "#L1-L1", count: 6), name)
            XCTAssertNil(repo.storyboardBeats, "These literal producer fixtures retain legacy pages without storyboard metadata.")
        }
    }
    func testUnavailableStandaloneDocumentsKeepDeclaredSetupAndHonestCoverage() throws {
        for name in ["standalone-walkthrough-unavailable", "standalone-source-refused"] {
            let repo = try fixture(name)
            XCTAssertEqual(repo.isWalkthrough, name.contains("walkthrough"), name)
            XCTAssertFalse(repo.evidenceEntries.contains(where: { $0.sectionTitle == "Contribution documents" }), name)
            XCTAssertTrue(repo.coverageNotes.contains("Contribution guidance is unavailable in the inspected sources."), name)
            XCTAssertEqual(repo.setupSection?.claims?.map(\.label), ["Declares command dev", "Declares command test"], name)
            XCTAssertEqual(repo.setupSource?.ref, "package.json", name)
            XCTAssertTrue(repo.setupSummary?.contains("scripts → dev") == true, name)
        }
    }
    func testMismatchedSnapshotAddsNoFieldsToLimitedContext() throws {
        let limited = try fixture("walkthrough-limited")
        let mismatched = try fixture("walkthrough-mismatched")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(try encoder.encode(limited), try encoder.encode(mismatched))
    }
    @MainActor func testGoSourceContextSurvivesSaveAndReopenWithoutChangingPlayback() throws {
        let name = "dev.gittok.source-context-fixture.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let repo = try fixture("walkthrough-selected")
        DiscoveryPreferences(defaults: defaults).toggleSaved(repo)
        let saved = try XCTUnwrap(DiscoveryPreferences(defaults: defaults).saved.first)
        XCTAssertEqual(saved.githubId, repo.githubId)
        XCTAssertEqual(saved.kind, repo.kind)
        XCTAssertEqual(saved.storyboardBeats?.map(\.id), repo.storyboardBeats?.map(\.id))
        XCTAssertEqual(saved.evidenceEntries.map(\.id), repo.evidenceEntries.map(\.id))
        XCTAssertEqual(saved.coverageNotes, repo.coverageNotes)
        XCTAssertEqual(saved.sourceContext?.metadataObservedAt, repo.sourceContext?.metadataObservedAt)
        XCTAssertEqual(saved.setupSection?.claims?.map(\.excerpt), repo.setupSection?.claims?.map(\.excerpt))
    }
}
