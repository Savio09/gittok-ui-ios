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
