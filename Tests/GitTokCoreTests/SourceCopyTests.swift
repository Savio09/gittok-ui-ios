import Foundation
import XCTest
import Observation
@testable import GitTokCore

private actor CopyAPI: RepositoryAPI {
    let result: RepoPreview
    init(_ result: RepoPreview) { self.result = result }
    func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
    func preview(_ address: RepoAddress) async throws -> RepoPreview { result }
}
private func copyPreview(_ text: String = "Private cached payload", id: Int = 42, slug: String = "o/r", presentation: String? = nil) throws -> RepoPreview {
    let parts = slug.split(separator: "/")
    var value: [String: Any] = ["id": slug, "github_id": id, "owner": String(parts[0]), "name": String(parts[1]), "slug": slug, "kind": "library", "description": text, "github_url": "https://github.com/" + slug]
    if let presentation { value["presentation"] = presentation }
    return try Wire.decoder().decode(RepoPreview.self, from: JSONSerialization.data(withJSONObject: value))
}
private actor DeferredCopyAPI: RepositoryAPI {
    private var waiting: CheckedContinuation<RepoPreview, any Error>?
    func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
    func preview(_ address: RepoAddress) async throws -> RepoPreview {
        try await withCheckedThrowingContinuation { waiting = $0 }
    }
    func waitUntilDispatched() async throws {
        for _ in 0..<500 {
            if waiting != nil { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("Expected source dispatch before invalidating its owner")
    }
    func finish(_ result: Result<RepoPreview, any Error>) async throws {
        for _ in 0..<500 {
            if let waiting { self.waiting = nil; waiting.resume(with: result); return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("Expected a dispatched source request")
    }
}
private final class RefusingPreferencesEncoder: JSONEncoder, @unchecked Sendable {
    override func encode<T>(_ value: T) throws -> Data where T: Encodable { throw CocoaError(.fileWriteUnknown) }
}
@MainActor final class SourceCopyTests: XCTestCase {
    func testHoldSanitizesLegacySavedBytesAndSurvivesPriorReaderRewrite() throws {
        let suite = "source-copy-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults)
        let repo = try copyPreview(presentation: "walkthrough")
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo))
        XCTAssertTrue(preferences.holdSource(origin))
        XCTAssertEqual(preferences.saved.count, 1)
        XCTAssertEqual(preferences.saved.first?.savedIdentity, repo.savedIdentity)
        XCTAssertEqual(preferences.saved.first?.presentation, "source-check-required")
        XCTAssertNil(try JSONEncoder().encode(preferences.saved).range(of: Data("Private cached payload".utf8)))
        let key = "gittok.folio.preferences.v2.guest"
        let stored = try XCTUnwrap(defaults.data(forKey: key))
        XCTAssertNil(stored.range(of: Data("Private cached payload".utf8)))
        // Exact pre-change Snapshot reader drops unknown extra metadata on rewrite.
        struct PriorSnapshot: Codable {
            let saved: [RepoPreview]; let profile: DeveloperProfile; let onboardingVersion: Int
            let disposition: OnboardingDisposition?; let draft: OnboardingDraft?
        }
        let prior = try JSONDecoder().decode(PriorSnapshot.self, from: stored)
        defaults.set(try JSONEncoder().encode(prior), forKey: key)
        let restored = DiscoveryPreferences(defaults: defaults)
        XCTAssertEqual(restored.saved.count, 1)
        XCTAssertTrue(restored.sourceIsHeld(try XCTUnwrap(restored.saved.first)))
        XCTAssertNil(try JSONEncoder().encode(restored.saved).range(of: Data("Private cached payload".utf8)))
    }
    func testRemovedAndReaddedBookmarkCannotReceiveOldHold() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let old = try XCTUnwrap(preferences.sourceOrigin(for: repo))
        preferences.toggleSaved(repo); preferences.toggleSaved(repo)
        let current = try XCTUnwrap(preferences.sourceOrigin(for: repo))
        XCTAssertNotEqual(old.incarnation, current.incarnation)
        XCTAssertFalse(preferences.holdSource(old))
        XCTAssertEqual(preferences.saved.first?.description, repo.description)
    }
    func testNewerSuccessStartedBeforeDenialCompletionCanRecover() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), old = try copyPreview()
        preferences.toggleSaved(old)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: old)), owner = SourceCopyOwner(preferences: preferences)
        let denied = DetailStore(api: CopyAPI(old)), success = DetailStore(api: CopyAPI(old))
        XCTAssertTrue(owner.register(denied, origin: origin)); XCTAssertTrue(owner.register(success, origin: origin))
        let d = try XCTUnwrap(owner.begin(denied, address: origin.address, retained: nil))
        let s = try XCTUnwrap(owner.begin(success, address: origin.address, retained: nil))
        owner.denied(d)
        XCTAssertTrue(preferences.sourceIsHeld(old))
        XCTAssertTrue(owner.succeeded(s, preview: try copyPreview("Fresh")))
        XCTAssertFalse(preferences.sourceIsHeld(old)); XCTAssertEqual(preferences.saved.first?.description, "Fresh")
    }
    func testReverseDenialsCannotLowerBarrierAndOldSuccessCannotRecover() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), old = try copyPreview()
        preferences.toggleSaved(old)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: old)), owner = SourceCopyOwner(preferences: preferences)
        let a = DetailStore(api: CopyAPI(old)), b = DetailStore(api: CopyAPI(old)), c = DetailStore(api: CopyAPI(old))
        for store in [a,b,c] { XCTAssertTrue(owner.register(store, origin: origin)) }
        let d1 = try XCTUnwrap(owner.begin(a, address: origin.address, retained: nil))
        let stale = try XCTUnwrap(owner.begin(b, address: origin.address, retained: nil))
        let d2 = try XCTUnwrap(owner.begin(c, address: origin.address, retained: nil))
        owner.denied(d2); owner.denied(d1)
        XCTAssertFalse(owner.succeeded(stale, preview: try copyPreview("Late stale")))
        XCTAssertTrue(preferences.sourceIsHeld(old))
        let fresh = try XCTUnwrap(owner.begin(b, address: origin.address, retained: nil))
        XCTAssertTrue(owner.succeeded(fresh, preview: try copyPreview("Fresh")))
        owner.denied(d1)
        XCTAssertEqual(preferences.saved.first?.description, "Fresh")
    }
    func testReservedMarkerDoesNotAdvanceSuccessOrClearHold() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), old = try copyPreview()
        preferences.toggleSaved(old)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: old)), owner = SourceCopyOwner(preferences: preferences)
        let store = DetailStore(api: CopyAPI(old)); XCTAssertTrue(owner.register(store, origin: origin))
        owner.denied(try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil)))
        let recovery = try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil))
        XCTAssertFalse(owner.succeeded(recovery, preview: try copyPreview(presentation: "source-check-required")))
        XCTAssertTrue(preferences.sourceIsHeld(old))
    }
    func testCurrentDetailDenialMasksPeerEvidenceAndSavedWithoutPaidOwner() async throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), old = try copyPreview()
        preferences.toggleSaved(old)
        let owner = SourceCopyOwner(preferences: preferences), origin = try XCTUnwrap(preferences.sourceOrigin(for: old))
        let firstAPI = DeferredCopyAPI(), peerAPI = DeferredCopyAPI()
        let first = DetailStore(api: firstAPI), peer = DetailStore(api: peerAPI)
        first.bindSourceCopies(owner, origin: origin); peer.bindSourceCopies(owner, origin: origin)
        var task = Task { await first.load(origin.address) }
        try await firstAPI.finish(.success(old)); await task.value
        task = Task { await peer.load(origin.address) }
        try await peerAPI.finish(.success(old)); await task.value
        let admission = try XCTUnwrap(peer.evidenceAdmission)
        task = Task { await first.load(origin.address) }
        try await firstAPI.finish(.failure(APIError.http(404, "missing"))); await task.value
        XCTAssertNil(peer.preview); XCTAssertTrue(peer.sourceDenied)
        XCTAssertFalse(peer.isEvidenceCurrent(admission))
        XCTAssertTrue(preferences.sourceIsHeld(old)); XCTAssertEqual(preferences.saved.count, 1)
        task = Task { await peer.load(origin.address) }
        try await peerAPI.finish(.failure(APIError.transport("offline"))); await task.value
        XCTAssertNil(peer.preview); XCTAssertTrue(preferences.sourceIsHeld(old))
        task = Task { await peer.load(origin.address) }
        try await peerAPI.finish(.success(try copyPreview("Fresh"))); await task.value
        XCTAssertEqual(peer.preview?.description, "Fresh"); XCTAssertFalse(peer.sourceDenied)
        XCTAssertTrue(peer.sourceRecoveryRequiresResume)
        XCTAssertEqual(preferences.saved.first?.description, "Fresh")
    }
    func testMalformedPresentHoldMetadataNeverReleasesRawPayload() throws {
        for bad: Any in [NSNull(), "bad", [:] as [String: String]] {
            let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
            preferences.toggleSaved(repo)
            let key = "gittok.folio.preferences.v2.guest"
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: key))) as? [String: Any])
            object["sourceRows"] = bad
            defaults.set(try JSONSerialization.data(withJSONObject: object), forKey: key)
            let hydrated = DiscoveryPreferences(defaults: defaults)
            XCTAssertEqual(hydrated.saved.count, 1)
            XCTAssertTrue(hydrated.sourceIsHeld(repo))
            XCTAssertNotEqual(hydrated.saved.first?.description, repo.description)
        }
    }
    func testRenameRetiresSavedOriginAndConflictingIdentityDoesNotRecover() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let old = try XCTUnwrap(preferences.sourceOrigin(for: repo))
        preferences.updateSaved(try copyPreview("Renamed", slug: "o/new"))
        XCTAssertFalse(preferences.matchesSourceOrigin(old)); XCTAssertFalse(preferences.holdSource(old))
        let renamed = try XCTUnwrap(preferences.sourceOrigin(for: repo))
        XCTAssertNotEqual(old.incarnation, renamed.incarnation)
        preferences.holdSource(renamed)
        XCTAssertFalse(preferences.recoverSource(renamed, preview: try copyPreview("Replacement", id: 43, slug: "o/new")))
        XCTAssertTrue(preferences.sourceIsHeld(repo))
    }
    func testOriginlessFirstDenialCannotBorrowSavedIdentity() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo); preferences.toggleSaved(try copyPreview("Other", id: 43))
        let owner = SourceCopyOwner(preferences: preferences), store = DetailStore(api: CopyAPI(repo))
        XCTAssertTrue(owner.register(store))
        owner.denied(try XCTUnwrap(owner.begin(store, address: RepoAddress("o/r"), retained: nil)))
        XCTAssertEqual(preferences.saved.count, 2); XCTAssertFalse(preferences.saved.contains { preferences.sourceIsHeld($0) })
    }
    func testNewerSuccessBeforeOldDenialProtectsSourceAndSaved() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences)
        let a = DetailStore(api: CopyAPI(repo)), b = DetailStore(api: CopyAPI(repo))
        owner.register(a, origin: origin); owner.register(b, origin: origin)
        let d = try XCTUnwrap(owner.begin(a, address: origin.address, retained: nil))
        let s = try XCTUnwrap(owner.begin(b, address: origin.address, retained: nil))
        XCTAssertTrue(owner.succeeded(s, preview: try copyPreview("Fresh")))
        owner.denied(d)
        XCTAssertFalse(b.sourceDenied); XCTAssertFalse(preferences.sourceIsHeld(repo))
        XCTAssertEqual(preferences.saved.first?.description, "Fresh")
    }
    func testHeldPaidWithdrawalKeepsBookmarkAndFreshSourceRecoverySurvivesOldWithdrawal() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = PreferenceOwner.account(instance: "fixture", userID: "one")
        let preferences = DiscoveryPreferences(defaults: defaults, owner: account), repo = try copyPreview(presentation: "walkthrough")
        let scope = try WalkthroughScope(owner: account, configuredBaseURL: URL(string: "https://fixture.example")!, deployment: "test", realm: "test")
        let action = try WalkthroughActionIdentity(selection: .init(scope: scope, request: WalkthroughRequest(RepoAddress("o/r"))), key: WalkthroughActionKey("source-copy-action-0001"))
        let accepted = try PaidWalkthroughPresentation(identity: .init(action: action, receiptID: WalkthroughReceiptID("receipt"), githubID: 42, owner: account), fingerprint: XCTUnwrap(PreviewEvidenceIdentity.digest(repo)), token: UUID())
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo))
        preferences.holdSource(origin)
        XCTAssertTrue(preferences.retainsPaidSnapshot(accepted))
        preferences.withdrawPaidSnapshot(accepted, source: nil)
        XCTAssertEqual(preferences.saved.count, 1); XCTAssertTrue(preferences.sourceIsHeld(repo))
        XCTAssertFalse(preferences.retainsPaidSnapshot(accepted))
        let restored = DiscoveryPreferences(defaults: defaults, owner: account)
        XCTAssertEqual(restored.saved.count, 1); XCTAssertTrue(restored.sourceIsHeld(repo))
        let freshOrigin = try XCTUnwrap(restored.sourceOrigin(for: repo))
        XCTAssertTrue(restored.recoverSource(freshOrigin, preview: try copyPreview("Fresh source")))
        restored.withdrawPaidSnapshot(accepted, source: nil)
        XCTAssertEqual(restored.saved.first?.description, "Fresh source")
    }
    func testNewOwnerAndReaddedRowRejectOldTickets() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences)
        let store = DetailStore(api: CopyAPI(repo)); owner.register(store, origin: origin)
        let old = try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil))
        preferences.toggleSaved(repo); preferences.toggleSaved(repo)
        XCTAssertFalse(owner.denied(old)); XCTAssertFalse(preferences.sourceIsHeld(repo))
        let newOwner = SourceCopyOwner(preferences: preferences)
        XCTAssertFalse(owner.register(store)); XCTAssertTrue(newOwner.register(store, origin: preferences.sourceOrigin(for: repo)))
    }
    func testEncodingFailureKeepsLiveMaskWithoutClaimingStoredHold() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let key = "gittok.folio.preferences.v2.guest", prior = defaults.data(forKey: "gittok.folio.preferences.v2.guest")
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo))
        preferences.snapshotEncoder = RefusingPreferencesEncoder()
        preferences.holdSource(origin)
        XCTAssertTrue(preferences.savedPersistenceFailed); XCTAssertTrue(preferences.sourceIsHeld(repo))
        XCTAssertNotEqual(preferences.saved.first?.description, repo.description)
        XCTAssertEqual(defaults.data(forKey: key), prior, "An encoding failure cannot claim stored restart protection")
        preferences.snapshotEncoder = JSONEncoder(); preferences.holdSource(origin)
        XCTAssertFalse(preferences.savedPersistenceFailed)
        XCTAssertTrue(DiscoveryPreferences(defaults: defaults).sourceIsHeld(repo))
    }
    func testSameIDAliasIsHeldButConflictingSavedIdentitySurvives() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), old = try copyPreview(), newer = try copyPreview("New repository", id: 43)
        preferences.toggleSaved(old); preferences.toggleSaved(newer)
        let owner = SourceCopyOwner(preferences: preferences), a = DetailStore(api: CopyAPI(old)), b = DetailStore(api: CopyAPI(old))
        owner.register(a); owner.register(b)
        _ = owner.begin(b, address: try RepoAddress("o/alias"), retained: try copyPreview("Alias", slug: "o/alias"))
        let denied = try XCTUnwrap(owner.begin(a, address: RepoAddress("o/r"), retained: old))
        owner.denied(denied)
        XCTAssertTrue(a.sourceDenied); XCTAssertTrue(b.sourceDenied)
        XCTAssertTrue(preferences.sourceIsHeld(old)); XCTAssertFalse(preferences.sourceIsHeld(newer))
        XCTAssertEqual(preferences.saved.first(where: { $0.githubId == 43 })?.description, "New repository")
    }
    func testCurrentBindingFailureAndReentrantReplacementStopFanout() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview(), live = CoordinatorBox(true)
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences, isCurrent: { live.read() })
        let a = DetailStore(api: CopyAPI(repo)), b = DetailStore(api: CopyAPI(repo))
        owner.register(a, origin: origin); owner.register(b, origin: origin)
        let d = try XCTUnwrap(owner.begin(a, address: origin.address, retained: nil))
        withObservationTracking { _ = preferences.saved } onChange: { live.change { $0 = false } }
        XCTAssertFalse(owner.denied(d))
        XCTAssertFalse(a.sourceDenied); XCTAssertFalse(b.sourceDenied)
        XCTAssertFalse(owner.register(a))
    }
    func testBoundedRegistrationRefusesUntrackedDetailAndPrunesReleasedConsumers() async throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview(), owner = SourceCopyOwner(preferences: preferences)
        var stores: [DetailStore] = []
        for _ in 0..<256 {
            let store = DetailStore(api: CopyAPI(repo)); XCTAssertTrue(owner.register(store)); stores.append(store)
        }
        let overflow = DetailStore(api: CopyAPI(repo)); overflow.bindSourceCopies(owner)
        await overflow.load(try RepoAddress("o/r"))
        XCTAssertNil(overflow.preview); XCTAssertTrue(overflow.sourceDenied)
        stores.removeLast()
        XCTAssertTrue(owner.register(overflow))
    }
    func testPersistedBaseAndNewBarrierCannotBeReleasedByEarlierRecovery() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let repo = try copyPreview(), first = DiscoveryPreferences(defaults: defaults)
        first.toggleSaved(repo); first.holdSource(try XCTUnwrap(first.sourceOrigin(for: repo)))
        let restored = DiscoveryPreferences(defaults: defaults), owner = SourceCopyOwner(preferences: restored)
        let origin = try XCTUnwrap(restored.sourceOrigin(for: repo)), r = DetailStore(api: CopyAPI(repo)), d = DetailStore(api: CopyAPI(repo))
        owner.register(r, origin: origin); owner.register(d, origin: origin)
        let recovery = try XCTUnwrap(owner.begin(r, address: origin.address, retained: nil))
        owner.denied(try XCTUnwrap(owner.begin(d, address: origin.address, retained: nil)))
        XCTAssertFalse(owner.succeeded(recovery, preview: repo))
        XCTAssertTrue(restored.sourceIsHeld(repo))
        let fresh = try XCTUnwrap(owner.begin(r, address: origin.address, retained: nil))
        XCTAssertTrue(owner.succeeded(fresh, preview: repo)); XCTAssertFalse(restored.sourceIsHeld(repo))
    }
    func testUnheldPaidSavedCopyIsPreservedUntilARealHold() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), paid = try copyPreview(presentation: "walkthrough")
        preferences.toggleSaved(paid)
        let bytes = try IntentEncoding.encode(preferences.saved)
        let owner = SourceCopyOwner(preferences: preferences), origin = try XCTUnwrap(preferences.sourceOrigin(for: paid))
        let store = DetailStore(api: CopyAPI(paid)); owner.register(store, origin: origin)
        let check = try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil))
        XCTAssertTrue(owner.succeeded(check, preview: try copyPreview("Checked source")))
        XCTAssertEqual(try IntentEncoding.encode(preferences.saved), bytes)
        owner.denied(try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil)))
        XCTAssertTrue(preferences.sourceIsHeld(paid))
        let recovery = try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil))
        XCTAssertTrue(owner.succeeded(recovery, preview: try copyPreview("Fresh source")))
        XCTAssertFalse(preferences.saved.first?.isWalkthrough == true)
        XCTAssertEqual(preferences.saved.first?.description, "Fresh source")
    }
    func testDifferentIdentitySuccessCanReadWithoutReleasingHeldBookmark() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences)
        let r = DetailStore(api: CopyAPI(repo)), d = DetailStore(api: CopyAPI(repo))
        owner.register(r, origin: origin); owner.register(d, origin: origin)
        let replacement = try XCTUnwrap(owner.begin(r, address: origin.address, retained: nil))
        owner.denied(try XCTUnwrap(owner.begin(d, address: origin.address, retained: nil)))
        XCTAssertTrue(owner.succeeded(replacement, preview: try copyPreview("Different repository", id: 43)))
        XCTAssertTrue(preferences.sourceIsHeld(repo)); XCTAssertEqual(preferences.saved.first?.githubId, 42)
    }
    func testCapturedDenialDoesNotMaskPeerThatLearnedDifferentIdentity() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview(), owner = SourceCopyOwner(preferences: preferences)
        let a = DetailStore(api: CopyAPI(repo)), b = DetailStore(api: CopyAPI(repo))
        owner.register(a); owner.register(b)
        let replacement = try XCTUnwrap(owner.begin(b, address: RepoAddress("o/r"), retained: repo))
        let denied = try XCTUnwrap(owner.begin(a, address: RepoAddress("o/r"), retained: repo))
        XCTAssertTrue(owner.succeeded(replacement, preview: try copyPreview("Different repository", id: 43)))
        owner.denied(denied)
        XCTAssertFalse(b.sourceDenied)
    }
    func testUnknownExactLineageDoesNotSweepKnownOrChangedCopies() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), unknown = try copyPreview(id: 0), known = try copyPreview()
        preferences.toggleSaved(known)
        XCTAssertEqual(preferences.saved.count, 1)
        let owner = SourceCopyOwner(preferences: preferences)
        let a = DetailStore(api: CopyAPI(unknown)), exact = DetailStore(api: CopyAPI(unknown)), different = DetailStore(api: CopyAPI(unknown)), identified = DetailStore(api: CopyAPI(known))
        for store in [a, exact, different, identified] { owner.register(store) }
        _ = owner.begin(exact, address: try RepoAddress("o/r"), retained: unknown)
        _ = owner.begin(different, address: try RepoAddress("o/r"), retained: try copyPreview("Different unknown payload", id: 0))
        _ = owner.begin(identified, address: try RepoAddress("o/r"), retained: known)
        owner.denied(try XCTUnwrap(owner.begin(a, address: RepoAddress("o/r"), retained: unknown)))
        XCTAssertTrue(exact.sourceDenied); XCTAssertFalse(different.sourceDenied); XCTAssertFalse(identified.sourceDenied)
        XCTAssertFalse(preferences.sourceIsHeld(known))
    }
    func testUnknownSavedOriginHoldsOnlyItsExactRowAndRecoversAtItsAddress() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), unknown = try copyPreview(id: 0)
        preferences.toggleSaved(unknown)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: unknown)), owner = SourceCopyOwner(preferences: preferences)
        XCTAssertNil(origin.githubID)
        let store = DetailStore(api: CopyAPI(unknown)); owner.register(store, origin: origin)
        owner.denied(try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil)))
        XCTAssertTrue(preferences.sourceIsHeld(unknown)); XCTAssertEqual(preferences.saved.count, 1)
        XCTAssertFalse(preferences.recoverSource(origin, preview: try copyPreview("Different route", id: 0, slug: "o/other")))
        XCTAssertTrue(preferences.recoverSource(origin, preview: try copyPreview("Fresh identified", id: 42)))
        XCTAssertEqual(preferences.saved.first?.githubId, 42)
        XCTAssertFalse(preferences.matchesSourceOrigin(origin), "Identity promotion retires the unknown row incarnation")
    }
    func testLiveOwnerFenceRejectsLateActual404AndSuccess() async throws {
        for response: Result<RepoPreview, any Error> in [.failure(APIError.http(404, "missing")), .success(try copyPreview("Late source"))] {
            let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview(), live = CoordinatorBox(true)
            preferences.toggleSaved(repo)
            let owner = SourceCopyOwner(preferences: preferences, isCurrent: { live.read() })
            let api = DeferredCopyAPI(), store = DetailStore(api: api)
            store.bindSourceCopies(owner, origin: preferences.sourceOrigin(for: repo))
            let request = Task { await store.load(try! RepoAddress("o/r")) }
            try await api.waitUntilDispatched(); live.change { $0 = false }
            try await api.finish(response); await request.value
            XCTAssertNil(store.preview); XCTAssertFalse(store.sourceDenied)
            XCTAssertEqual(preferences.saved.first?.description, repo.description)
        }
    }
    func testUnverifiedFailuresNeverStartHoldOrPurgeBookmark() async throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let owner = SourceCopyOwner(preferences: preferences), api = DeferredCopyAPI(), store = DetailStore(api: api)
        store.bindSourceCopies(owner, origin: preferences.sourceOrigin(for: repo))
        var request = Task { await store.load(try! RepoAddress("o/r")) }
        try await api.finish(.success(repo)); await request.value
        for error in [APIError.transport("offline"), APIError.http(500, "retry"), APIError.transport("timeout")] {
            request = Task { await store.load(try! RepoAddress("o/r")) }
            try await api.finish(.failure(error)); await request.value
            XCTAssertEqual(store.preview?.description, repo.description)
            XCTAssertEqual(preferences.saved.count, 1); XCTAssertFalse(preferences.sourceIsHeld(repo))
        }
    }
    func testRichPaidBookmarkSanitizationRemovesAllPresentationAndEvidenceFields() throws {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: Self.self)
        #endif
        let directory = try XCTUnwrap(bundle.url(forResource: "Fixtures", withExtension: nil))
        let rich = try Wire.decoder().decode(RepoPreview.self, from: Data(contentsOf: directory.appendingPathComponent("context-walkthrough-selected.json")))
        XCTAssertFalse(rich.evidenceEntries.isEmpty); XCTAssertFalse(rich.previewPages.isEmpty)
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults)
        preferences.toggleSaved(rich); preferences.holdSource(try XCTUnwrap(preferences.sourceOrigin(for: rich)))
        let held = try XCTUnwrap(preferences.saved.first)
        XCTAssertNil(held.sections); XCTAssertNil(held.sourceContext); XCTAssertNil(held.media)
        XCTAssertNil(held.fit); XCTAssertNil(held.signals); XCTAssertNil(held.headline)
        XCTAssertNil(held.language); XCTAssertNil(held.license); XCTAssertNil(held.metrics)
        XCTAssertNil(held.kindEvidenceStatus); XCTAssertNil(held.evidenceMode)
        XCTAssertTrue(held.evidenceEntries.isEmpty); XCTAssertFalse(held.isWalkthrough)
        XCTAssertEqual(held.githubId, rich.githubId); XCTAssertEqual(held.slug, rich.slug)
        let stored = try XCTUnwrap(defaults.data(forKey: "gittok.folio.preferences.v2.guest"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: stored) as? [String: Any])
        let row = try XCTUnwrap((object["saved"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(row.keys), ["presentation", "id", "githubId", "owner", "name", "slug", "kind", "description", "githubUrl"])
    }
    func testOriginlessNewerActualPublicationProtectsExactSavedCopy() async throws {
        for resultID in [42, 43] {
            let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let preferences = DiscoveryPreferences(defaults: defaults), old = try copyPreview(), other = try copyPreview("Other identity", id: 43), unrelated = try copyPreview("Unrelated", id: 44, slug: "x/y")
            for repo in [old, other, unrelated] { preferences.toggleSaved(repo) }
            let owner = SourceCopyOwner(preferences: preferences), dAPI = DeferredCopyAPI(), sAPI = DeferredCopyAPI()
            let d = DetailStore(api: dAPI), s = DetailStore(api: sAPI)
            d.bindSourceCopies(owner, origin: preferences.sourceOrigin(for: old)); s.bindSourceCopies(owner)
            let denial = Task { await d.load(try! RepoAddress("o/r")) }
            try await dAPI.waitUntilDispatched()
            let success = Task { await s.load(try! RepoAddress("o/r")) }
            try await sAPI.finish(.success(try copyPreview("Newer independently checked", id: resultID))); await success.value
            s.updateSavedPreview(in: preferences, publication: s.publication)
            XCTAssertEqual(preferences.saved.first(where: { $0.githubId == Int64(resultID) })?.description, "Newer independently checked")
            try await dAPI.finish(.failure(APIError.http(404, "missing"))); await denial.value
            XCTAssertTrue(d.sourceDenied); XCTAssertFalse(s.sourceDenied)
            XCTAssertEqual(preferences.saved.first(where: { $0.githubId == Int64(resultID) })?.description, "Newer independently checked")
            XCTAssertEqual(preferences.sourceIsHeld(old), resultID != 42)
            XCTAssertEqual(preferences.saved.first(where: { $0.githubId == 44 })?.description, unrelated.description)
        }
    }
    func testRecoveryObserverNewerDenialCannotRestoreSavedOrPublish() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences)
        let a = DetailStore(api: CopyAPI(repo)), b = DetailStore(api: CopyAPI(repo))
        owner.register(a, origin: origin); owner.register(b, origin: origin)
        owner.denied(try XCTUnwrap(owner.begin(b, address: origin.address, retained: nil)))
        let recovery = try XCTUnwrap(owner.begin(a, address: origin.address, retained: nil))
        let denial = CoordinatorBox(try XCTUnwrap(owner.begin(b, address: origin.address, retained: nil)))
        withObservationTracking { _ = preferences.saved } onChange: {
            MainActor.assumeIsolated { _ = owner.denied(denial.read()) }
        }
        XCTAssertFalse(owner.succeeded(recovery, preview: try copyPreview("Stale recovery")))
        XCTAssertTrue(preferences.sourceIsHeld(repo)); XCTAssertTrue(a.sourceDenied)
        XCTAssertNotEqual(preferences.saved.first?.description, "Stale recovery")
        XCTAssertTrue(DiscoveryPreferences(defaults: defaults).sourceIsHeld(repo))
    }
    func testRecoveryPersistenceObserverNewerDenialRetainsStoredHold() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences)
        let a = DetailStore(api: CopyAPI(repo)), b = DetailStore(api: CopyAPI(repo))
        owner.register(a, origin: origin); owner.register(b, origin: origin)
        preferences.snapshotEncoder = RefusingPreferencesEncoder()
        owner.denied(try XCTUnwrap(owner.begin(b, address: origin.address, retained: nil)))
        XCTAssertTrue(preferences.savedPersistenceFailed)
        preferences.snapshotEncoder = JSONEncoder()
        let recovery = try XCTUnwrap(owner.begin(a, address: origin.address, retained: nil))
        let denial = CoordinatorBox(try XCTUnwrap(owner.begin(b, address: origin.address, retained: nil)))
        withObservationTracking { _ = preferences.savedPersistenceFailed } onChange: {
            MainActor.assumeIsolated { _ = owner.denied(denial.read()) }
        }
        XCTAssertFalse(owner.succeeded(recovery, preview: try copyPreview("Late recovery")))
        XCTAssertTrue(preferences.sourceIsHeld(repo)); XCTAssertTrue(a.sourceDenied)
        XCTAssertTrue(DiscoveryPreferences(defaults: defaults).sourceIsHeld(repo))
    }
    func testSecondSavedNotificationCannotReinstallPayloadAfterDenial() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences)
        let store = DetailStore(api: CopyAPI(repo)); owner.register(store, origin: origin)
        let denial = CoordinatorBox(try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil)))
        withObservationTracking { _ = preferences.saved } onChange: {
            MainActor.assumeIsolated {
                withObservationTracking { _ = preferences.saved } onChange: {
                    MainActor.assumeIsolated { _ = owner.denied(denial.read()) }
                }
            }
        }
        preferences.updateSaved(try copyPreview("Second-boundary private paid payload", presentation: "walkthrough"))
        // An atomic replacement has no second boundary: admit the same denial after it.
        if !store.sourceDenied { owner.denied(denial.read()) }
        XCTAssertTrue(preferences.sourceIsHeld(repo))
        XCTAssertNotEqual(preferences.saved.first?.description, "Second-boundary private paid payload")
        let key = "gittok.folio.preferences.v2.guest", stored = try XCTUnwrap(defaults.data(forKey: "gittok.folio.preferences.v2.guest"))
        XCTAssertNil(stored.range(of: Data("Second-boundary private paid payload".utf8)))
        struct PriorSnapshot: Codable {
            let saved: [RepoPreview]; let profile: DeveloperProfile; let onboardingVersion: Int
            let disposition: OnboardingDisposition?; let draft: OnboardingDraft?
        }
        let prior = try JSONDecoder().decode(PriorSnapshot.self, from: stored)
        XCTAssertNotEqual(prior.saved.first?.description, "Second-boundary private paid payload")
        defaults.set(try JSONEncoder().encode(prior), forKey: key)
        let reopened = DiscoveryPreferences(defaults: defaults)
        XCTAssertTrue(reopened.sourceIsHeld(repo))
        XCTAssertNotEqual(reopened.saved.first?.description, "Second-boundary private paid payload")
    }
    func testOriginlessNewerDelayedPublicationRecoversOnlyDispatchCapturedRow() async throws {
        for replacement in ["none", "case", "readd", "rename", "owner", "missing", "imported"] {
            let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let preferences = DiscoveryPreferences(defaults: defaults), old = try copyPreview(), other = try copyPreview("Other identity", id: 43)
            if replacement != "missing" { preferences.toggleSaved(old) }
            preferences.toggleSaved(other)
            let owner = SourceCopyOwner(preferences: preferences), dAPI = DeferredCopyAPI(), sAPI = DeferredCopyAPI()
            let d = DetailStore(api: dAPI), s = DetailStore(api: sAPI)
            d.bindSourceCopies(owner, origin: preferences.sourceOrigin(for: old)); s.bindSourceCopies(owner)
            let denial = Task { await d.load(try! RepoAddress("o/r")) }; try await dAPI.waitUntilDispatched()
            let requestedAddress = try RepoAddress(replacement == "case" ? "O/R" : "o/r")
            let success = Task { await s.load(requestedAddress) }
            try await sAPI.finish(.success(try copyPreview("Newer delayed source"))); await success.value
            if replacement == "rename" { preferences.updateSaved(try copyPreview("Renamed row", slug: "o/renamed")) }
            try await dAPI.finish(.failure(APIError.http(404, "missing"))); await denial.value
            switch replacement {
            case "readd", "imported":
                preferences.toggleSaved(old); preferences.toggleSaved(try copyPreview("Replacement row"))
                if replacement == "imported" { preferences.holdSource(try XCTUnwrap(preferences.sourceOrigin(for: old))) }
            case "rename": break
            case "owner": _ = SourceCopyOwner(preferences: preferences)
            case "missing": preferences.toggleSaved(try copyPreview("Added after dispatch"))
            default: break
            }
            // Reconstruct the stored replacement hold to exercise a different imported binding/base.
            let target = replacement == "imported" ? DiscoveryPreferences(defaults: defaults) : preferences
            let before = try IntentEncoding.encode(target.saved)
            s.updateSavedPreview(in: target, publication: s.publication)
            if replacement == "none" || replacement == "case" {
                XCTAssertFalse(preferences.sourceIsHeld(old))
                XCTAssertEqual(preferences.saved.first(where: { $0.githubId == 42 })?.description, "Newer delayed source")
            } else { XCTAssertEqual(try IntentEncoding.encode(target.saved), before, replacement) }
            XCTAssertEqual(preferences.saved.first(where: { $0.githubId == 43 })?.description, other.description)
            XCTAssertFalse(s.sourceDenied)
            if replacement != "rename" { XCTAssertTrue(d.sourceDenied) }
        }
    }
    func testDelayedPaidSavedWriteCannotBypassReentrantSourceHold() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences)
        let store = DetailStore(api: CopyAPI(repo)); owner.register(store, origin: origin)
        let denial = CoordinatorBox(try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil)))
        withObservationTracking { _ = preferences.saved } onChange: {
            MainActor.assumeIsolated { _ = owner.denied(denial.read()) }
        }
        preferences.updateSaved(try copyPreview("Late paid copy", presentation: "walkthrough"))
        XCTAssertTrue(preferences.sourceIsHeld(repo))
        XCTAssertNotEqual(preferences.saved.first?.description, "Late paid copy")
        XCTAssertTrue(DiscoveryPreferences(defaults: defaults).sourceIsHeld(repo))
    }
    func testRecoveryObserverOwnerReplacementCannotMutateSaved() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences)
        let store = DetailStore(api: CopyAPI(repo)); owner.register(store, origin: origin)
        owner.denied(try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil)))
        let recovery = try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil))
        withObservationTracking { _ = preferences.saved } onChange: {
            MainActor.assumeIsolated { _ = SourceCopyOwner(preferences: preferences) }
        }
        XCTAssertFalse(owner.succeeded(recovery, preview: try copyPreview("Wrong owner")))
        XCTAssertTrue(preferences.sourceIsHeld(repo)); XCTAssertNotEqual(preferences.saved.first?.description, "Wrong owner")
    }
    func testRecoveryObserverRowReplacementPreservesNewIncarnation() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview(), replacement = try copyPreview("Explicit re-add")
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences)
        let store = DetailStore(api: CopyAPI(repo)); owner.register(store, origin: origin)
        owner.denied(try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil)))
        let recovery = try XCTUnwrap(owner.begin(store, address: origin.address, retained: nil))
        let fired = CoordinatorBox(false)
        withObservationTracking { _ = preferences.saved } onChange: {
            guard !fired.read() else { return }; fired.change { $0 = true }
            MainActor.assumeIsolated { preferences.toggleSaved(repo); preferences.toggleSaved(replacement) }
        }
        XCTAssertFalse(owner.succeeded(recovery, preview: try copyPreview("Old recovery")))
        XCTAssertEqual(preferences.saved.first?.description, "Explicit re-add")
        XCTAssertNotEqual(preferences.sourceOrigin(for: repo)?.incarnation, origin.incarnation)
    }
    func testAdmittedDenialNavigationDoesNotTruncateOtherCopies() throws {
        let suite = "source-copy-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview(), routeLive = CoordinatorBox(true)
        preferences.toggleSaved(repo)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: repo)), owner = SourceCopyOwner(preferences: preferences)
        let a = DetailStore(api: CopyAPI(repo)), b = DetailStore(api: CopyAPI(repo))
        owner.register(a, origin: origin); owner.register(b, origin: origin)
        let denial = try XCTUnwrap(owner.begin(a, address: origin.address, retained: nil, isCurrent: { routeLive.read() }))
        withObservationTracking { _ = preferences.saved } onChange: { routeLive.change { $0 = false } }
        owner.denied(denial)
        XCTAssertTrue(preferences.sourceIsHeld(repo)); XCTAssertTrue(b.sourceDenied)
    }
    func testSourceCopyRebindingPreservesReadingAndSeedsOnlyPassiveIdentity() async throws {
        let suite = "source-copy-rebind-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults), repo = try copyPreview()
        let original = SourceCopyOwner(preferences: preferences)
        let aAPI = DeferredCopyAPI(), bAPI = DeferredCopyAPI()
        let a = DetailStore(api: aAPI), b = DetailStore(api: bAPI), address = try RepoAddress("o/r")
        a.bindSourceCopies(original); b.bindSourceCopies(original)
        var request = Task { await a.load(address) }; try await aAPI.finish(.success(repo)); await request.value
        request = Task { await b.load(address) }; try await bAPI.finish(.success(repo)); await request.value
        let publication = b.publication, identity = b.previewIdentity
        let replacement = SourceCopyOwner(preferences: preferences)
        a.bindSourceCopies(replacement); b.bindSourceCopies(replacement)
        XCTAssertEqual(b.preview?.description, repo.description); XCTAssertEqual(b.previewIdentity, identity)
        XCTAssertEqual(b.publication, publication); XCTAssertFalse(b.isLoading)
        request = Task { await a.load(address) }; try await aAPI.finish(.failure(APIError.http(404, "missing"))); await request.value
        XCTAssertTrue(a.sourceDenied); XCTAssertTrue(b.sourceDenied)
        XCTAssertNil(b.preview, "A retained identity must participate in the new binding's passive hold without needing a new GET")
        let third = SourceCopyOwner(preferences: preferences)
        b.bindSourceCopies(third)
        XCTAssertTrue(b.sourceDenied); XCTAssertTrue(b.sourceRecoveryRequiresResume); XCTAssertNil(b.preview)
        request = Task { await b.load(address) }; try await bAPI.finish(.success(repo)); await request.value
        XCTAssertEqual(b.preview?.description, repo.description); XCTAssertTrue(b.sourceRecoveryRequiresResume)
    }
    func testReservedLocalMarkerCannotBecomeSourceSuccess() async throws {
        let store = DetailStore(api: CopyAPI(try copyPreview(presentation: "source-check-required")))
        await store.load(try RepoAddress("o/r"))
        XCTAssertNil(store.preview, "A local-only marker must never be admitted as a source response")
        XCTAssertNotEqual(store.sourceCheck, .succeeded)
    }
}


extension WalkthroughCoordinatorTests {
    func testSourceCopyHoldMasksAcceptedPaidPeersWithoutChangingDurableHistory() async throws {
        let calls = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in
            calls.change { $0 += 1 }
            return Data(#"{"id":"receipt","state":"ready","github_id":42,"preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Paid narrative","github_url":"https://github.com/o/r","github_id":42}}"#.utf8)
        }
        let location = try location(), context = try session(url)
        let paidOwner = WalkthroughOwner(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: location, environment: environment())
        let suite = "source-copy-paid-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults, owner: context.owner)
        preferences.toggleSaved(try copyPreview())
        paidOwner.registerPreferences(preferences, owner: context.owner)
        try paidOwner.installSession(.init(owner: context.owner, sessionID: "s", browsingBaseURL: url, isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
        try await paidOwner.start(.firstUseInspection); try await paidOwner.initializeNewStore()
        let copies = SourceCopyOwner(preferences: preferences)
        let origin = try XCTUnwrap(preferences.sourceOrigin(for: copyPreview()))
        let firstAPI = DeferredCopyAPI(), peerAPI = DeferredCopyAPI()
        let aRoute = paidOwner.openProject(origin.address), bRoute = paidOwner.openProject(origin.address)
        let a = paidOwner.makeDetailStore(api: firstAPI, route: aRoute), b = paidOwner.makeDetailStore(api: peerAPI, route: bRoute)
        a.bindSourceCopies(copies, origin: origin); b.bindSourceCopies(copies, origin: origin)
        a.setWalkthroughActive(true); b.setWalkthroughActive(true)
        var task = Task { await a.load(origin.address) }
        try await firstAPI.finish(.success(try copyPreview())); await task.value
        for _ in 0..<500 { if a.preview?.isWalkthrough == true { break }; try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(a.preview?.isWalkthrough == true)
        a.updateSavedPreview(in: preferences, publication: a.publication)
        task = Task { await b.load(origin.address) }
        try await peerAPI.finish(.success(try copyPreview())); await task.value
        for _ in 0..<500 { if b.preview?.isWalkthrough == true { break }; try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(b.preview?.isWalkthrough == true)
        let admission = try XCTUnwrap(b.evidenceAdmission)
        let history = try IntentEncoding.encode(snapshot(location)), beforeCalls = calls.read()
        task = Task { await a.load(origin.address) }
        try await firstAPI.finish(.failure(APIError.http(404, "missing"))); await task.value
        XCTAssertNil(a.preview); XCTAssertNil(b.preview); XCTAssertFalse(b.isEvidenceCurrent(admission))
        XCTAssertEqual(preferences.saved.count, 1); XCTAssertTrue(preferences.sourceIsHeld(try copyPreview()))
        XCTAssertEqual(try IntentEncoding.encode(snapshot(location)), history); XCTAssertEqual(calls.read(), beforeCalls)
        a.updateSavedPreview(in: preferences, publication: a.publication)
        b.setWalkthroughActive(false); b.setWalkthroughActive(true); b.resumeWalkthrough()
        XCTAssertNil(b.preview); XCTAssertEqual(calls.read(), beforeCalls)
        task = Task { await b.load(origin.address) }
        try await peerAPI.finish(.success(try copyPreview("Fresh source"))); await task.value
        XCTAssertFalse(b.preview?.isWalkthrough == true); XCTAssertEqual(b.preview?.description, "Fresh source")
        XCTAssertTrue(b.sourceRecoveryRequiresResume); XCTAssertEqual(calls.read(), beforeCalls)
        XCTAssertEqual(try IntentEncoding.encode(snapshot(location)), history)
        try await paidOwner.close()
    }
}
