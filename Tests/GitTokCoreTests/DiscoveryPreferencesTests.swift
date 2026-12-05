import XCTest
@testable import GitTokCore

@MainActor final class DiscoveryPreferencesTests: XCTestCase {
    func testReturningAccountCanOpenSavedAndStillResumeAnUnfinishedProfile() throws {
        let defaults = UserDefaults(suiteName: "dev.gittok.test.welcome." + UUID().uuidString)!
        let owner = PreferenceOwner.account(instance: "dev", userID: "reader")
        let preferences = DiscoveryPreferences(defaults: defaults, owner: owner)
        XCTAssertTrue(preferences.shouldPresentOnboarding)
        preferences.toggleSaved(try repository("gabrielecirulli/2048"))
        let restored = DiscoveryPreferences(defaults: defaults, owner: owner)
        XCTAssertFalse(restored.shouldPresentOnboarding)
        XCTAssertFalse(restored.hasCompletedOnboarding)
        XCTAssertTrue(DiscoveryPreferences(defaults: defaults, owner: .guest).shouldPresentOnboarding)
        restored.saveOnboardingDraft(OnboardingDraft(step: .goals, profile: restored.profile))
        XCTAssertTrue(DiscoveryPreferences(defaults: defaults, owner: owner).shouldPresentOnboarding)
    }

    private func repository(_ slug: String, kind: String = "other", language: String = "Go") throws -> RepoPreview {
        let parts = slug.split(separator: "/")
        let object: [String: Any] = ["id": slug, "owner": String(parts[0]), "name": String(parts[1]), "slug": slug, "kind": kind, "language": language, "description": "A repository", "github_url": "https://github.com/\(slug)"]
        return try Wire.decoder().decode(RepoPreview.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private func isolatedDefaults() -> UserDefaults {
        UserDefaults(suiteName: "dev.gittok.tests.\(UUID().uuidString)")!
    }
    func testBookmarksPersistAndUseCaseInsensitiveRepositoryIdentity() throws {
        let defaults = isolatedDefaults()
        let first = DiscoveryPreferences(defaults: defaults)
        let repo = try repository("Owner/Project")
        first.toggleSaved(repo)
        XCTAssertTrue(first.isSaved(try repository("owner/project")))
        let reloaded = DiscoveryPreferences(defaults: defaults)
        XCTAssertEqual(reloaded.saved.map(\.slug), ["Owner/Project"])
        reloaded.toggleSaved(try repository("owner/project"))
        XCTAssertTrue(reloaded.saved.isEmpty)
        XCTAssertTrue(DiscoveryPreferences(defaults: defaults).saved.isEmpty)
    }
    func testResetClearsBookmarksAndRestoresDefaultInterests() throws {
        let defaults = isolatedDefaults()
        let subject = DiscoveryPreferences(defaults: defaults)
        subject.toggleSaved(try repository("o/r"))
        subject.toggleInterest("TypeScript")
        subject.reset()
        let restored = DiscoveryPreferences(defaults: defaults)
        XCTAssertTrue(restored.saved.isEmpty)
        XCTAssertEqual(restored.interests, DiscoveryPreferences.defaultInterests)
    }
    func testInterestsPersistAndDoNotDuplicateCaseVariants() {
        let defaults = isolatedDefaults()
        let subject = DiscoveryPreferences(defaults: defaults)
        subject.toggleInterest("TypeScript")
        XCTAssertTrue(DiscoveryPreferences(defaults: defaults).interests.contains("TypeScript"))
        subject.toggleInterest("typescript")
        XCTAssertFalse(subject.interests.contains { $0.lowercased() == "typescript" })
    }
    func testForYouUsesMetadataAndRetainsProviderOrderForTies() throws {
        let repos = try [repository("o/first", language: "Rust"), repository("o/second", kind: "backend"), repository("o/third", kind: "backend")]
        let ranked = DiscoveryQuery.results(repos, query: "", filter: "All", interests: ["Backend", "Go"], personalized: true)
        XCTAssertEqual(ranked.map(\.slug), ["o/second", "o/third", "o/first"])
        XCTAssertEqual(DiscoveryQuery.results(repos, query: "", filter: "All", interests: [], personalized: true).map(\.slug), repos.map(\.slug))
    }
    func testSearchAndFilterApplyTogetherForArbitraryKindsAndLanguages() throws {
        let repos = try [repository("o/runner", kind: "cli", language: "Zig"), repository("o/other", kind: "library", language: "Zig")]
        XCTAssertEqual(DiscoveryQuery.results(repos, query: "runner", filter: "Zig", interests: [], personalized: false).map(\.slug), ["o/runner"])
        XCTAssertEqual(DiscoveryQuery.results(repos, query: "", filter: "Command line", interests: [], personalized: false).map(\.slug), ["o/runner"])
        XCTAssertTrue(DiscoveryQuery.results(repos, query: "missing", filter: "All", interests: [], personalized: false).isEmpty)
    }
    func testSavedSnapshotsPreserveAllEvidenceButCanBeUpdatedAfterLiveFetch() throws {
        let json = #"{"id":"o/r","owner":"o","name":"r","slug":"o/r","kind":"cli","description":"D","github_url":"https://github.com/o/r","sections":[{"kind":"how","title":"How","evidence_mode":"not_executed","claims":[{"label":"Entry","source":{"ref":"main.go","lines":"1-2"},"additional_sources":[{"ref":"go.mod"}],"evidence_status":"inferred","explanation":"E","excerpt":"func main(){}","supports":"S","limit":"L"}]}]}"#
        let repo = try Wire.decoder().decode(RepoPreview.self, from: Data(json.utf8))
        let defaults = isolatedDefaults()
        let subject = DiscoveryPreferences(defaults: defaults)
        subject.toggleSaved(repo)
        let restored = DiscoveryPreferences(defaults: defaults).saved[0]
        let claim = try XCTUnwrap(restored.sections?.first?.claims?.first)
        XCTAssertEqual(claim.allSources.count, 2)
        XCTAssertEqual(claim.status, .inferred)
        XCTAssertEqual(claim.excerpt, "func main(){}")
        XCTAssertEqual(claim.limit, "L")
        subject.updateSaved(try repository("o/r", kind: "library", language: "Rust"))
        XCTAssertEqual(DiscoveryPreferences(defaults: defaults).saved.first?.language, "Rust")
    }
    func testLanguageInterestsRequireLanguageMetadata() throws {
        for description in ["Django and MongoDB", "An algorithm library", "Explains migration from Go to Python"] {
            let object: [String: Any] = ["id":"o/r", "owner":"o", "name":"r", "slug":"o/r", "kind":"backend", "language":"Python", "description":description, "github_url":"https://github.com/o/r"]
            let repo = try Wire.decoder().decode(RepoPreview.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertTrue(DiscoveryQuery.matchingInterests(repo, interests: ["Go"]).isEmpty)
        }
    }
    private func identifiedRepository(_ slug: String, githubID: Int64?) throws -> RepoPreview {
        let parts = slug.split(separator: "/")
        var object: [String: Any] = ["id": slug, "owner": String(parts[0]), "name": String(parts[1]), "slug": slug,
                                   "kind": "other", "description": "A repository", "github_url": "https://github.com/\(slug)"]
        if let githubID { object["github_id"] = githubID }
        return try Wire.decoder().decode(RepoPreview.self, from: JSONSerialization.data(withJSONObject: object))
    }
    func testSavedRenameUpdatesCanonicalSnapshotAndPersists() throws {
        let defaults = isolatedDefaults()
        let subject = DiscoveryPreferences(defaults: defaults)
        let original = try identifiedRepository("old-owner/old-name", githubID: 42)
        let renamed = try identifiedRepository("new-owner/new-name", githubID: 42)
        subject.toggleSaved(original)
        XCTAssertTrue(subject.isSaved(renamed))
        subject.updateSaved(renamed)
        XCTAssertTrue(subject.isSaved(renamed))
        XCTAssertEqual(subject.saved.map(\.slug), [renamed.slug])
        let reopened = DiscoveryPreferences(defaults: defaults)
        XCTAssertEqual(reopened.saved.map(\.slug), [renamed.slug])
        XCTAssertEqual(reopened.saved.first?.githubId, 42)
    }
    func testTogglingRenamedRepositoryRemovesExistingBookmark() throws {
        let defaults = isolatedDefaults()
        let subject = DiscoveryPreferences(defaults: defaults)
        subject.toggleSaved(try identifiedRepository("o/old", githubID: 42))
        subject.toggleSaved(try identifiedRepository("o/new", githubID: 42))
        XCTAssertTrue(subject.saved.isEmpty)
        XCTAssertTrue(DiscoveryPreferences(defaults: defaults).saved.isEmpty)
    }
    func testReusedSlugDoesNotReplaceOrRemoveDifferentGitHubIdentity() throws {
        let defaults = isolatedDefaults()
        let subject = DiscoveryPreferences(defaults: defaults)
        let old = try identifiedRepository("o/reused", githubID: 41)
        let new = try identifiedRepository("o/reused", githubID: 42)
        subject.toggleSaved(old)
        XCTAssertTrue(subject.isSaved(old))
        XCTAssertFalse(subject.isSaved(new))
        subject.updateSaved(new)
        XCTAssertEqual(subject.saved.map(\.githubId), [41])
        subject.toggleSaved(new)
        XCTAssertEqual(subject.saved.map(\.githubId), [41, 42])
        let reopened = DiscoveryPreferences(defaults: defaults)
        XCTAssertEqual(reopened.saved.map(\.githubId), [41, 42])
        XCTAssertEqual(Set(reopened.saved.map(\.savedIdentity)).count, 2)
        reopened.toggleSaved(new)
        XCTAssertEqual(reopened.saved.map(\.githubId), [41])
    }
    func testLegacySlugSnapshotPromotesToKnownIdentityWithoutLosingRenameSupport() throws {
        for missingID: Int64? in [nil, 0, -1] {
            let defaults = isolatedDefaults()
            let subject = DiscoveryPreferences(defaults: defaults)
            subject.toggleSaved(try identifiedRepository("Owner/Project", githubID: missingID))
            subject.updateSaved(try identifiedRepository("owner/project", githubID: 42))
            XCTAssertEqual(subject.saved.first?.githubId, 42)
            let reopened = DiscoveryPreferences(defaults: defaults)
            reopened.toggleSaved(try identifiedRepository("o/renamed", githubID: 42))
            XCTAssertTrue(reopened.saved.isEmpty)
        }
    }
    func testLegacySnapshotNormalizationRetainsDistinctIDsAndCollapsesRenamedDuplicates() throws {
        let defaults = isolatedDefaults()
        struct Legacy: Encodable { let saved: [RepoPreview]; let interests: [String] }
        let repos = try [identifiedRepository("o/reused", githubID: nil),
                         identifiedRepository("o/reused", githubID: 41),
                         identifiedRepository("o/reused", githubID: 42),
                         identifiedRepository("o/renamed", githubID: 42)]
        defaults.set(try JSONEncoder().encode(Legacy(saved: repos, interests: [])), forKey: "gittok.folio.preferences.v1")
        let migrated = DiscoveryPreferences(defaults: defaults)
        XCTAssertEqual(migrated.saved.map(\.githubId), [41, 42])
        XCTAssertEqual(migrated.saved.map(\.slug), ["o/reused", "o/renamed"])
        XCTAssertEqual(DiscoveryPreferences(defaults: defaults).saved.map(\.slug), ["o/reused", "o/renamed"])
    }

    func testLegacyResponseDoesNotEraseKnownGitHubIdentity() throws {
        let defaults = isolatedDefaults()
        let subject = DiscoveryPreferences(defaults: defaults)
        subject.toggleSaved(try identifiedRepository("o/project", githubID: 42))
        subject.updateSaved(try identifiedRepository("o/project", githubID: nil))
        XCTAssertEqual(DiscoveryPreferences(defaults: defaults).saved.first?.githubId, 42)
        XCTAssertTrue(subject.isSaved(try identifiedRepository("o/renamed", githubID: 42)))
    }

    func testCurrentSnapshotNormalizationPersistsLatestAliasAndPreservesProfile() throws {
        let defaults = isolatedDefaults()
        struct Snapshot: Codable {
            let saved: [RepoPreview]
            let profile: DeveloperProfile
            let onboardingVersion: Int
            let disposition: OnboardingDisposition
            let draft: OnboardingDraft?
        }
        let profile = DeveloperProfile(knownTechnologies: ["Go"], goal: .firstContribution)
        let draft = OnboardingDraft(step: .learning, profile: profile)
        let repos = try [identifiedRepository("o/old", githubID: 42),
                         identifiedRepository("o/old", githubID: 43),
                         identifiedRepository("new-owner/new-name", githubID: 42)]
        let key = "gittok.folio.preferences.v2.guest"
        defaults.set(try JSONEncoder().encode(Snapshot(saved: repos, profile: profile, onboardingVersion: 1,
                                                       disposition: .completed, draft: draft)), forKey: key)
        let subject = DiscoveryPreferences(defaults: defaults)
        XCTAssertEqual(subject.saved.map(\.slug), ["o/old", "new-owner/new-name"])
        let persisted = try JSONDecoder().decode(Snapshot.self, from: XCTUnwrap(defaults.data(forKey: key)))
        XCTAssertEqual(persisted.saved.map(\.githubId), [43, 42])
        XCTAssertEqual(persisted.saved.map(\.slug), ["o/old", "new-owner/new-name"])
        XCTAssertEqual(persisted.profile, profile)
        XCTAssertEqual(persisted.onboardingVersion, 1)
        XCTAssertEqual(persisted.disposition, .completed)
        XCTAssertEqual(persisted.draft, draft)
        let reopened = DiscoveryPreferences(defaults: defaults)
        XCTAssertEqual(reopened.saved.map(\.slug), ["o/old", "new-owner/new-name"])
    }

}
