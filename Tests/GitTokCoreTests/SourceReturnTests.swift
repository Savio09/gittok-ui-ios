import Foundation
import XCTest
@testable import GitTokCore

private actor ReturnSourceAPI: RepositoryAPI {
    private(set) var calls = 0
    private(set) var maximum = 0
    private var waiting: [Int: CheckedContinuation<RepoPreview, any Error>] = [:]
    func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
    func preview(_ address: RepoAddress) async throws -> RepoPreview {
        calls += 1; let index = calls
        return try await withCheckedThrowingContinuation {
            waiting[index] = $0; maximum = max(maximum, waiting.count)
        }
    }
    func finish(_ index: Int, _ result: Result<RepoPreview, any Error>) { waiting.removeValue(forKey: index)?.resume(with: result) }
    func wait(_ count: Int) async throws {
        for _ in 0..<500 { if calls >= count { return }; try await Task.sleep(for: .milliseconds(10)) }
        XCTFail("Source request did not start")
    }
}
private func returnSource(_ text: String = "Source", id: Int = 42) throws -> RepoPreview {
    try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"o/r\",\"owner\":\"o\",\"name\":\"r\",\"slug\":\"o/r\",\"kind\":\"other\",\"description\":\"\(text)\",\"github_url\":\"https://github.com/o/r\",\"github_id\":\(id)}".utf8))
}
@MainActor private func settle(_ condition: () -> Bool) async throws {
    for _ in 0..<500 { if condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
    XCTFail("Source publication did not settle")
}
@MainActor final class SourceReturnTests: XCTestCase {
    func testIneligibleContextCannotConsumeInitialOrReturnDemand() async throws {
        var demand = SourceReturnDemand()
        let epoch = UUID(), initial = SourceReadingContext(generation: epoch, foregroundReturn: 0, selected: true, foreground: true)
        XCTAssertNil(demand.update(initial, eligible: false))
        XCTAssertEqual(demand.update(initial, eligible: true), false)
        let returning = SourceReadingContext(generation: epoch, foregroundReturn: 1, selected: true, foreground: true)
        XCTAssertNil(demand.update(returning, eligible: false))
        XCTAssertEqual(demand.update(returning, eligible: true), true)
        XCTAssertNil(demand.update(returning, eligible: true))
        // Account/configuration replacement invalidates requests but alone does not create return demand.
        XCTAssertNil(demand.update(.init(generation: UUID(), foregroundReturn: 1, selected: true, foreground: true), eligible: true))
    }
    func testGenuineReturnDemandCoalescesAndPreservesEvidenceIdentity() async throws {
        let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r"), epoch = UUID()
        func context(_ generation: UInt64 = 0, _ selected: Bool = true, _ foreground: Bool = true) {
            store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: generation, selected: selected, foreground: foreground), isCurrent: { true })
        }
        context(); try await api.wait(1); await api.finish(1, .success(try returnSource())); try await settle { !store.isLoading }
        let identity = store.previewIdentity, original = store.publication
        context(); context(0, true, false); context() // Inactive alone is not a return demand.
        var count = await api.calls; XCTAssertEqual(count, 1)
        context(1); try await api.wait(2)
        let refresh = Task { await store.load(address) }; await Task.yield()
        context(1); count = await api.calls; XCTAssertEqual(count, 2)
        XCTAssertEqual(store.previewIdentity, identity); XCTAssertEqual(store.publication, original)
        await api.finish(2, .success(try returnSource())); await refresh.value
        try await settle { store.sourceCheck == .succeeded }
        XCTAssertEqual(store.previewIdentity, identity); XCTAssertNotEqual(store.publication, original)
        context(1, false); context(1); try await api.wait(3)
        await api.finish(3, .success(try returnSource())); try await settle { !store.isRefreshing }
        let maximum = await api.maximum; XCTAssertEqual(maximum, 1)
    }
    func testCancelledWorkerRetiresBeforeLatestReturnAndLateResultsCannotPublish() async throws {
        for late404 in [false, true] {
            let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r")
            let epoch = UUID(), replacement = UUID()
            var live = true
            func context(_ generation: UUID, _ selected: Bool) {
                store.updateSourceContext(address, context: .init(generation: generation, foregroundReturn: 0, selected: selected, foreground: true), isCurrent: { live })
            }
            context(epoch, true); try await api.wait(1)
            context(epoch, false); context(replacement, true); context(replacement, true)
            let count = await api.calls; XCTAssertEqual(count, 1, "Cancelled transport still owns its slot")
            await api.finish(1, late404 ? .failure(APIError.http(404, "old")) : .success(try returnSource("Old")))
            try await api.wait(2); XCTAssertNil(store.preview); XCTAssertEqual(store.sourceCheck, .checking)
            live = false // Fence before a view observer reconciles account/backend/route replacement.
            await api.finish(2, .success(try returnSource("Stale")))
            for _ in 0..<20 { await Task.yield() }
            XCTAssertNil(store.preview)
            context(replacement, false); live = true; context(UUID(), true); try await api.wait(3)
            await api.finish(3, .success(try returnSource("Current"))); try await settle { store.preview != nil }
            XCTAssertEqual(store.preview?.description, "Current")
            let maximum = await api.maximum; XCTAssertEqual(maximum, 1)
        }
    }
    func testIndependentTransportCancellationRetainsHonestStatus() async throws {
        let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r"), epoch = UUID()
        store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 0, selected: true, foreground: true), isCurrent: { true })
        try await api.wait(1); await api.finish(1, .success(try returnSource())); try await settle { store.preview != nil }
        let original = store.publication
        store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 1, selected: true, foreground: true), isCurrent: { true })
        try await api.wait(2); await api.finish(2, .failure(CancellationError())); try await settle { !store.isRefreshing }
        XCTAssertEqual(store.sourceCheck, .retained); XCTAssertEqual(store.publication, original)
        XCTAssertNil(store.refreshError); XCTAssertNil(store.error)
    }
    func testReturnFailureRetainsSourceWithoutPublicationOrAutomaticRetry() async throws {
        let failures: [APIError] = [.http(401, "auth"), .http(403, "auth"), .http(429, "rate"), .http(502, "upstream"), .http(503, "temporary"), .http(504, "timeout"), .decoding, .transport("offline")]
        for failure in failures {
            let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r"), epoch = UUID()
            store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 0, selected: true, foreground: true), isCurrent: { true })
            try await api.wait(1); await api.finish(1, .success(try returnSource())); try await settle { store.preview != nil }
            let before = try IntentEncoding.encode(XCTUnwrap(store.preview)), publication = store.publication
            let returning = SourceReadingContext(generation: epoch, foregroundReturn: 1, selected: true, foreground: true)
            store.updateSourceContext(address, context: returning, isCurrent: { true }); try await api.wait(2)
            await api.finish(2, .failure(failure)); try await settle { !store.isRefreshing }
            XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(store.preview)), before); XCTAssertEqual(store.publication, publication)
            XCTAssertEqual(store.sourceCheck, .unverified)
            store.updateSourceContext(address, context: returning, isCurrent: { true })
            let count = await api.calls; XCTAssertEqual(count, 2)
        }
    }
}

extension WalkthroughCoordinatorTests {
    func testAutomaticSourceReturnPreservesPaidInBothCompletionOrdersAndManualJoin() async throws {
        for paidFirst in [false, true] {
            for changed in [false, true] {
                let calls = CoordinatorBox(0), tokenAsked = CoordinatorBox(false), gate = CoordinatorGate()
                let url = CoordinatorHTTP.register { _ in
                    calls.change { $0 += 1 }
                    return Data(#"{"id":"receipt","state":"ready","preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted","github_url":"https://github.com/o/r"}}"#.utf8)
                }
                let env = environment()
                let location = try location(), context = try session(url, token: { tokenAsked.change { $0 = true }; await gate.wait(); return "fixture.token" }), route = route(context)
                let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
                coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
                let api = ReturnSourceAPI(), store = DetailStore(api: api, coordinator: coordinator, routeID: route.id), address = try RepoAddress("o/r"), epoch = UUID()
                store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 0, selected: true, foreground: true), isCurrent: { true })
                try await api.wait(1); await api.finish(1, .success(try returnSource())); try await settle { tokenAsked.read() && !store.isLoading }
                store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 1, selected: true, foreground: true), isCurrent: { true }); try await api.wait(2)
                let manual = Task { await store.load(address) }; await Task.yield()
                let newSource = try returnSource(changed ? "Changed compatible source" : "Source")
                if !paidFirst { await api.finish(2, .success(newSource)); await manual.value }
                await gate.release(); try await settle { store.preview?.isWalkthrough == true }
                let paid = try IntentEncoding.encode(XCTUnwrap(store.preview)), identity = store.previewIdentity, token = store.walkthroughPresentationToken, publication = store.publication
                let suite = "source-return-" + UUID().uuidString, defaults: UserDefaults
                defaults = UserDefaults(suiteName: suite)!; defer { defaults.removePersistentDomain(forName: suite) }
                let preferences = DiscoveryPreferences(defaults: defaults, owner: context.owner); preferences.toggleSaved(try XCTUnwrap(store.preview))
                let saved = try IntentEncoding.encode(preferences.saved)
                if paidFirst { await api.finish(2, .success(newSource)); await manual.value }
                XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(store.preview)), paid)
                XCTAssertEqual(store.previewIdentity, identity); XCTAssertEqual(store.walkthroughPresentationToken, token); XCTAssertEqual(store.publication, publication)
                XCTAssertEqual(try IntentEncoding.encode(preferences.saved), saved)
                XCTAssertEqual(calls.read(), 1); XCTAssertEqual(try snapshot(location).records.count, 1)
                store.cancel(); XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(store.preview)), try IntentEncoding.encode(newSource))
                try await coordinator.close()
            }
        }
    }
}

extension SourceReturnTests {
    func testCancelledPendingOwnerDoesNotDispatchAndCancelledJoinerDoesNotCancelWorker() async throws {
        let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r")
        let first = Task { await store.load(address) }; try await api.wait(1); store.cancel()
        let pending = Task { await store.load(address) }
        for _ in 0..<20 { await Task.yield() }
        pending.cancel(); await api.finish(1, .success(try returnSource("Old")))
        await first.value; await pending.value
        var calls = await api.calls; XCTAssertEqual(calls, 1); XCTAssertNil(store.preview)
        let owner = Task { await store.load(address) }; try await api.wait(2)
        let joiner = Task { await store.load(address) }
        for _ in 0..<20 { await Task.yield() }
        joiner.cancel(); await api.finish(2, .success(try returnSource("Current")))
        await owner.value; await joiner.value
        XCTAssertEqual(store.preview?.description, "Current")
        calls = await api.calls; XCTAssertEqual(calls, 2)
    }
}

extension WalkthroughCoordinatorTests {
    func testAutomaticSourceReturnConflictSuspensionWithdrawalAndFailures() async throws {
        for outcome in ["conflict", "suspended", "withdrawn", "404", "503"] {
            let calls = CoordinatorBox(0), terminal = CoordinatorBox(false)
            let url = CoordinatorHTTP.register { _ in
                calls.change { $0 += 1 }
                return Data((terminal.read()
                    ? #"{"id":"receipt","state":"unavailable","unavailability_kind":"terminal"}"#
                    : #"{"id":"receipt","state":"ready","preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted","github_url":"https://github.com/o/r"}}"#).utf8)
            }
            let location = try location(), context = try session(url), route = route(context)
            let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
            coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let api = ReturnSourceAPI(), store = DetailStore(api: api, coordinator: coordinator, routeID: route.id), address = try RepoAddress("o/r"), epoch = UUID()
            store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 0, selected: true, foreground: true), isCurrent: { true })
            try await api.wait(1); await api.finish(1, .success(try returnSource())); try await settle { store.preview?.isWalkthrough == true }
            let paid = try IntentEncoding.encode(XCTUnwrap(store.preview)), token = store.walkthroughPresentationToken, publication = store.publication
            let suite = "return-outcome-" + UUID().uuidString, defaults: UserDefaults
            defaults = UserDefaults(suiteName: suite)!; defer { defaults.removePersistentDomain(forName: suite) }
            let preferences = DiscoveryPreferences(defaults: defaults, owner: context.owner); preferences.toggleSaved(try XCTUnwrap(store.preview))
            let saved = try IntentEncoding.encode(preferences.saved)
            store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 1, selected: true, foreground: true), isCurrent: { true }); try await api.wait(2)
            if outcome == "suspended" { store.setWalkthroughActive(false) }
            if outcome == "withdrawn" {
                terminal.change { $0 = true }; store.resumeWalkthrough()
                try await settle { store.withdrawnWalkthroughPresentationToken == token }
            }
            if let code = Int(outcome) { await api.finish(2, .failure(APIError.http(code, "fixture"))) }
            else { await api.finish(2, .success(try returnSource("Returned", id: outcome == "conflict" ? 43 : 42))) }
            try await settle { !store.isRefreshing }
            if outcome == "404" {
                XCTAssertNil(store.preview); XCTAssertTrue(store.sourceDenied)
                XCTAssertNil(store.withdrawnWalkthroughPresentationToken)
            } else if outcome == "503" {
                XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(store.preview)), paid)
                XCTAssertEqual(store.publication, publication); XCTAssertEqual(store.walkthroughPresentationToken, token)
                XCTAssertNil(store.withdrawnWalkthroughPresentationToken)
            } else {
                XCTAssertFalse(store.preview?.isWalkthrough == true); XCTAssertEqual(store.preview?.description, "Returned")
                if outcome == "conflict" {
                    XCTAssertTrue(store.walkthroughIdentityMismatch); XCTAssertEqual(store.publication.cause, .identityProjection)
                    store.updateSavedPreview(in: preferences, publication: store.publication)
                }
                if outcome == "withdrawn" { XCTAssertEqual(store.withdrawnWalkthroughPresentationToken, token) }
            }
            XCTAssertEqual(try IntentEncoding.encode(preferences.saved), saved)
            XCTAssertEqual(calls.read(), outcome == "withdrawn" ? 2 : 1)
            XCTAssertEqual(try snapshot(location).records.count, 1)
            try await coordinator.close()
        }
    }
}

private actor ReviewHeldAPI: RepositoryAPI {
    var calls = 0
    var cancelled: Set<Int> = []
    var waiting: [Int: CheckedContinuation<RepoPreview, any Error>] = [:]
    func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
    func preview(_ address: RepoAddress) async throws -> RepoPreview {
        calls += 1; let n = calls
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting[n] = $0 }
        } onCancel: { Task { await self.markCancelled(n) } }
    }
    func markCancelled(_ n: Int) { cancelled.insert(n) }
    func finish(_ n: Int, _ repo: RepoPreview) { waiting.removeValue(forKey: n)?.resume(returning: repo) }
    func wait(_ count: Int) async throws {
        for _ in 0..<500 { if calls >= count { return }; try await Task.sleep(for: .milliseconds(10)) }
        XCTFail("request missing")
    }
}
@MainActor final class SourceReturnReviewProbeTests: XCTestCase {
    func source(_ text: String) throws -> RepoPreview {
        try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"o/r\",\"owner\":\"o\",\"name\":\"r\",\"slug\":\"o/r\",\"kind\":\"other\",\"description\":\"\(text)\",\"github_url\":\"https://github.com/o/r\",\"github_id\":42}".utf8))
    }
    func testPendingOwnerCancellationAfterDispatchCancelsTransport() async throws {
        let api = ReviewHeldAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r")
        let first = Task { await store.load(address) }; try await api.wait(1)
        store.cancel()
        let second = Task { await store.load(address) }
        try await Task.sleep(for: .milliseconds(50))
        await api.finish(1, try source("Old")); try await api.wait(2)
        second.cancel()
        try await Task.sleep(for: .milliseconds(100))
        let cancelled = await api.cancelled
        XCTAssertTrue(cancelled.contains(2), "Active transport owned by formerly pending load must receive cancellation")
        await api.finish(2, try source("Stale")); await first.value; await second.value
    }
    func testDelayedSourceSavedCallbackMustReadLiveFence() async throws {
        let api = ReviewHeldAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r"), generation = UUID()
        var live = true
        store.updateSourceContext(address, context: .init(generation: generation, foregroundReturn: 0, selected: true, foreground: true), isCurrent: { live })
        try await api.wait(1); await api.finish(1, try source("Original"))
        for _ in 0..<100 where store.isLoading { try await Task.sleep(for: .milliseconds(10)) }
        let suite = "source-return-review-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults, owner: .guest)
        preferences.toggleSaved(try XCTUnwrap(store.preview))
        store.updateSourceContext(address, context: .init(generation: generation, foregroundReturn: 1, selected: true, foreground: true), isCurrent: { live })
        try await api.wait(2); await api.finish(2, try source("Returned"))
        for _ in 0..<100 where store.isRefreshing { try await Task.sleep(for: .milliseconds(10)) }
        let publication = store.publication
        live = false // departure/replacement occurred before SwiftUI processes onChange
        store.updateSavedPreview(in: preferences, publication: publication)
        XCTAssertEqual(preferences.saved.first?.description, "Original", "Invalid context cannot write Saved from delayed source publication")
    }
}

extension WalkthroughCoordinatorTests {
    func testReviewSourceReturnRepairsMismatchWithoutActivePaidSubscription() async throws {
        let url = CoordinatorHTTP.register { _ in
            Data(#"{"id":"receipt","state":"ready","preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted","github_url":"https://github.com/o/r"}}"#.utf8)
        }
        let location = try location(), session = try session(url), route = route(session)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let api = ReviewHeldAPI(), store = DetailStore(api: api, coordinator: coordinator, routeID: route.id), address = try RepoAddress("o/r"), epoch = UUID()
        func context(_ n: UInt64) {
            store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: n, selected: true, foreground: true), isCurrent: { true })
        }
        context(0); try await api.wait(1); await api.finish(1, try source())
        for _ in 0..<500 { if store.preview?.isWalkthrough == true { break }; try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(store.preview?.isWalkthrough == true)
        context(1); try await api.wait(2)
        let mismatch = try Wire.decoder().decode(RepoPreview.self, from: Data(#"{"id":"o/r","owner":"o","name":"r","slug":"o/r","kind":"other","description":"source","github_url":"https://github.com/o/r","github_id":43}"#.utf8))
        XCTAssertEqual(mismatch.githubId, 43)
        await api.finish(2, mismatch)
        for _ in 0..<500 { if !store.isRefreshing { break }; try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(store.walkthroughIdentityMismatch)
        context(2); try await api.wait(3)
        store.setWalkthroughActive(false) // opening evidence suspends paid, leaves source request alive
        await api.finish(3, try source())
        for _ in 0..<500 { if !store.isRefreshing { break }; try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.preview?.githubId, 42)
        XCTAssertFalse(store.walkthroughIdentityMismatch, "Successful compatible source must clear the obsolete mismatch even while evidence is open")
        try await coordinator.close()
    }
}

extension SourceReturnReviewProbeTests {
    func testSourcePublicationCannotSaveAfterContextAtoBtoAReplacement() async throws {
        let api = ReviewHeldAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r"), epoch = UUID()
        var owner = "A"
        store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 0, selected: true, foreground: true), isCurrent: { owner == "A" })
        try await api.wait(1); await api.finish(1, try source("Original")); try await settle { store.preview != nil }
        let suite = "return-context-replacement-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults, owner: .guest); preferences.toggleSaved(try XCTUnwrap(store.preview))
        store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 1, selected: true, foreground: true), isCurrent: { owner == "A" })
        try await api.wait(2); await api.finish(2, try source("Returned")); try await settle { !store.isRefreshing }
        let publication = store.publication
        owner = "B"
        store.updateSourceContext(address, context: .init(generation: UUID(), foregroundReturn: 1, selected: true, foreground: true), isCurrent: { owner == "B" })
        owner = "A"
        store.updateSourceContext(address, context: .init(generation: UUID(), foregroundReturn: 1, selected: true, foreground: true), isCurrent: { owner == "A" })
        store.updateSavedPreview(in: preferences, publication: publication)
        XCTAssertEqual(preferences.saved.first?.description, "Original")
        XCTAssertEqual(DiscoveryPreferences(defaults: defaults, owner: .guest).saved.first?.description, "Original")
        let calls = await api.calls; XCTAssertEqual(calls, 2, "Context replacement alone grants no return request")
    }
}

extension SourceReturnTests {
    func testCoalescedReturnContextRetiresOldWorkerBeforeFreshDemand() async throws {
        let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r"), epoch = UUID()
        func context(_ returned: UInt64) {
            store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: returned, selected: true, foreground: true), isCurrent: { true })
        }
        context(0); try await api.wait(1); await api.finish(1, .success(try returnSource("Original")))
        try await settle { !store.isLoading }
        context(1); try await api.wait(2)
        context(2) // Intermediate background notification was coalesced before reaching this retained view.
        await api.finish(2, .success(try returnSource("Stale")))
        for _ in 0..<500 { if await api.calls == 3 { break }; try await Task.sleep(for: .milliseconds(10)) }
        let calls = await api.calls
        XCTAssertEqual(calls, 3, "The latest genuine return must fetch after the old-context worker retires")
        XCTAssertEqual(store.preview?.description, "Original", "Old-context source must not publish")
        if calls == 3 {
            await api.finish(3, .success(try returnSource("Current")))
            try await settle { !store.isRefreshing }
            XCTAssertEqual(store.preview?.description, "Current")
        }
        store.cancel()
    }
}

extension SourceReturnTests {
    func testLiveReturnEpochRejectsCompletionBeforeDetailObserver() async throws {
        let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r"), original = UUID()
        var liveEpoch = original
        store.updateSourceContext(address, context: .init(generation: original, foregroundReturn: 0, selected: true, foreground: true), isCurrent: { liveEpoch == original })
        try await api.wait(1)
        let returned = UUID(); liveEpoch = returned // App context advances synchronously before foreground reactivation.
        await api.finish(1, .success(try returnSource("Old")))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertNil(store.preview)
        store.updateSourceContext(address, context: .init(generation: returned, foregroundReturn: 1, selected: true, foreground: true), isCurrent: { liveEpoch == returned })
        try await api.wait(2); await api.finish(2, .success(try returnSource("Current"))); try await settle { !store.isLoading }
        XCTAssertEqual(store.preview?.description, "Current")
    }
}


extension SourceReturnTests {
    func testCurrentSourceDenialClearsRouteWithoutMutatingSaved() async throws {
        let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r")
        let initial = Task { await store.load(address) }; try await api.wait(1)
        await api.finish(1, .success(try returnSource())); await initial.value
        let suite = "denial-source-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults, owner: .guest)
        preferences.toggleSaved(try XCTUnwrap(store.preview))
        let saved = try IntentEncoding.encode(preferences.saved), oldPublication = store.publication
        let aliasAPI = ReturnSourceAPI(), aliasAddress = try RepoAddress("o/old-name")
        let peer = DetailStore(api: aliasAPI)
        let aliasLoad = Task { await peer.load(aliasAddress) }; try await aliasAPI.wait(1)
        await aliasAPI.finish(1, .success(try returnSource("Canonical source through alias"))); await aliasLoad.value
        let peerBytes = try IntentEncoding.encode(XCTUnwrap(peer.preview)), peerAdmission = try XCTUnwrap(peer.evidenceAdmission)
        let refresh = Task { await store.load(address) }; try await api.wait(2)
        await api.finish(2, .failure(APIError.http(404, "missing"))); await refresh.value
        XCTAssertNil(store.preview, "Current address denial must remove this route's retained source")
        XCTAssertEqual(store.error, "This repository preview is unavailable at this address.")
        store.updateSavedPreview(in: preferences, publication: oldPublication)
        store.updateSavedPreview(in: preferences, publication: store.publication)
        store.cancel()
        XCTAssertNil(store.preview, "Suspension must not restore the refused fallback")
        XCTAssertEqual(try IntentEncoding.encode(preferences.saved), saved)
        XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(peer.preview)), peerBytes)
        XCTAssertTrue(peer.isEvidenceCurrent(peerAdmission), "Alias reading and copied evidence remain independent of this route's denial")
    }
}

extension WalkthroughCoordinatorTests {
    func testCurrentSourceDenialClearsPaidRouteWithoutChangingIntentOrSaved() async throws {
        let calls = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in
            calls.change { $0 += 1 }
            return Data(#"{"id":"receipt","state":"ready","preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted","github_url":"https://github.com/o/r"}}"#.utf8)
        }
        let location = try location(), context = try session(url), route = route(context)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let api = ReturnSourceAPI(), store = DetailStore(api: api, coordinator: coordinator, routeID: route.id), address = try RepoAddress("o/r")
        let initial = Task { await store.load(address) }; try await api.wait(1)
        await api.finish(1, .success(try returnSource())); await initial.value
        try await settle { store.preview?.isWalkthrough == true }
        let suite = "denial-paid-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults, owner: context.owner)
        preferences.toggleSaved(try XCTUnwrap(store.preview))
        let saved = try IntentEncoding.encode(preferences.saved), before = try IntentEncoding.encode(snapshot(location)), count = calls.read()
        let refresh = Task { await store.load(address) }; try await api.wait(2)
        await api.finish(2, .failure(APIError.http(404, "missing"))); await refresh.value
        XCTAssertNil(store.preview, "Current address denial must remove this route's paid presentation")
        store.setWalkthroughActive(false); store.setWalkthroughActive(true)
        store.updateSavedPreview(in: preferences, publication: store.publication)
        XCTAssertNil(store.preview, "Lifecycle suspension must not refill the refused route")
        XCTAssertEqual(try IntentEncoding.encode(preferences.saved), saved)
        XCTAssertEqual(try IntentEncoding.encode(snapshot(location)), before)
        XCTAssertEqual(calls.read(), count)
        try await coordinator.close()
    }
}


extension WalkthroughCoordinatorTests {
    func testSourceDenialRecoveryRequiresExplicitEligibleResumeAcrossOwnerWake() async throws {
        for acceptedFirst in [false, true] {
            let calls = CoordinatorBox<[String]>([])
            let url = CoordinatorHTTP.register { request in
                calls.change { $0.append(request.httpMethod ?? "") }
                return Data(#"{"id":"receipt","state":"ready","preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted","github_url":"https://github.com/o/r"}}"#.utf8)
            }
            let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
            let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
            func session() -> WalkthroughOwner.Session {
                .init(owner: .account(instance: "instance", userID: "user"), sessionID: "s", browsingBaseURL: url,
                      isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true })
            }
            try owner.installSession(session())
            let route = owner.openProject(try RepoAddress("o/r")), api = ReturnSourceAPI()
            let detail = owner.makeDetailStore(api: api, route: route)
            detail.setWalkthroughActive(true)
            if acceptedFirst { try await owner.start(.firstUseInspection); try await owner.initializeNewStore() }
            let first = Task { await detail.load(route.address) }; try await api.wait(1)
            await api.finish(1, acceptedFirst ? .success(try returnSource()) : .failure(APIError.http(404, "missing"))); await first.value
            var n = 1
            if acceptedFirst {
                try await settle { detail.preview?.isWalkthrough == true }
                n += 1; let denied = Task { await detail.load(route.address) }; try await api.wait(n)
                await api.finish(n, .failure(APIError.http(404, "missing"))); await denied.value
            } else { try await owner.start(.firstUseInspection); try await owner.initializeNewStore() }
            let count = calls.read().count
            XCTAssertTrue(detail.sourceDenied); detail.resumeWalkthrough()
            XCTAssertTrue(detail.sourceRecoveryRequiresResume, "Refused resume cannot clear local consent")
            n += 1; let recover = Task { await detail.load(route.address) }; try await api.wait(n)
            await api.finish(n, .success(try returnSource("Recovered"))); await recover.value
            XCTAssertFalse(detail.sourceDenied); XCTAssertTrue(detail.sourceRecoveryRequiresResume)
            for _ in 0..<2 {
                detail.setWalkthroughActive(false); detail.setWalkthroughActive(true)
                owner.invalidateEligibility(); try owner.installSession(session())
                await detail.loadIfNeeded(route.address)
            }
            XCTAssertEqual(detail.preview?.description, "Recovered"); XCTAssertEqual(calls.read().count, count)
            detail.resumeWalkthrough()
            try await settle { detail.preview?.isWalkthrough == true }
            XCTAssertFalse(detail.sourceRecoveryRequiresResume)
            XCTAssertEqual(calls.read().count, count + 1)
            XCTAssertEqual(calls.read().filter { $0 == "POST" }.count, 1)
            XCTAssertEqual(try snapshot(location).records.count, 1)
            XCTAssertEqual(try snapshot(location).records.first?.key, key.rawValue)
            try await owner.close()
        }
    }
}

extension SourceReturnTests {
    func testSourceDenialSurvivesAllUnverifiedRetriesAndGuestRecoveryHasNoPaidConsent() async throws {
        let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r")
        let first = Task { await store.load(address) }; try await api.wait(1)
        await api.finish(1, .failure(APIError.http(404, "missing"))); await first.value
        let failures: [any Error] = [APIError.http(401, "auth"), APIError.http(403, "auth"), APIError.http(429, "rate"), APIError.http(500, "server"), APIError.http(503, "temporary"), APIError.decoding, APIError.transport("offline"), CancellationError()]
        for (index, failure) in failures.enumerated() {
            let retry = Task { await store.load(address) }; try await api.wait(index + 2)
            XCTAssertTrue(store.sourceDenied); XCTAssertNil(store.preview)
            await api.finish(index + 2, .failure(failure)); await retry.value
            store.setWalkthroughActive(false); store.setWalkthroughActive(true); store.resumeWalkthrough()
            XCTAssertTrue(store.sourceDenied); XCTAssertNil(store.preview)
            XCTAssertTrue(store.sourceRecoveryRequiresResume)
        }
        let retry = Task { await store.load(address) }; try await api.wait(failures.count + 2)
        await api.finish(failures.count + 2, .success(try returnSource("Recovered"))); await retry.value
        XCTAssertFalse(store.sourceDenied); XCTAssertEqual(store.preview?.description, "Recovered")
        store.resumeWalkthrough(); XCTAssertTrue(store.sourceRecoveryRequiresResume)
    }
}


extension SourceReturnTests {
    func testSourceDenialEvidenceGenerationRejectsStaleAdmissionAndPreservesRecoveredCopy() async throws {
        let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r"), binding = UUID()
        func context(_ epoch: UUID, _ returning: UInt64, _ identity: UUID) {
            store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: returning, selected: true, foreground: true, readingIdentity: identity), isCurrent: { true })
        }
        context(UUID(), 0, binding); try await api.wait(1)
        await api.finish(1, .success(try returnSource())); try await settle { store.preview != nil }
        let old = try XCTUnwrap(store.preview), oldAdmission = try XCTUnwrap(store.evidenceAdmission)
        XCTAssertTrue(store.mayPresentEvidence(old, admission: oldAdmission))
        context(UUID(), 1, binding); try await api.wait(2)
        XCTAssertTrue(store.isEvidenceCurrent(oldAdmission), "A genuine return leaves copied evidence while its check is pending")
        XCTAssertTrue(store.mayPresentEvidence(old, admission: oldAdmission), "Opening evidence during the check is permitted")
        await api.finish(2, .failure(APIError.http(404, "missing"))); try await settle { store.sourceDenied }
        XCTAssertFalse(store.isEvidenceCurrent(oldAdmission)); XCTAssertFalse(store.mayPresentEvidence(old, admission: oldAdmission))
        let retry = Task { await store.load(address) }; try await api.wait(3)
        await api.finish(3, .success(old)); await retry.value // Identical recovered bytes are still a new context.
        let recovered = try XCTUnwrap(store.evidenceAdmission)
        XCTAssertTrue(store.mayPresentEvidence(old, admission: recovered)); XCTAssertFalse(store.mayPresentEvidence(old, admission: oldAdmission))
        XCTAssertTrue(store.isEvidenceCurrent(recovered), "A delayed invalidation observer must check the current copy")
        context(UUID(), 2, UUID()); try await api.wait(4) // Identity replacement can coincide with genuine return.
        XCTAssertFalse(store.isEvidenceCurrent(recovered)); XCTAssertFalse(store.mayPresentEvidence(old, admission: recovered))
        await api.finish(4, .success(try returnSource("New context"))); try await settle { !store.isRefreshing }
        let current = try XCTUnwrap(store.evidenceAdmission)
        XCTAssertTrue(store.isEvidenceCurrent(current)); XCTAssertFalse(store.isEvidenceCurrent(oldAdmission))
        XCTAssertFalse(store.mayPresentEvidence(old, admission: current), "A new generation cannot authorize mismatched captured bytes")
    }
    func testSourceDenialLate404CannotDenyReplacedAddressOrContext() async throws {
        let api = ReturnSourceAPI(), store = DetailStore(api: api), original = try RepoAddress("o/r"), replacement = try RepoAddress("o/new")
        let first = Task { await store.load(original) }; try await api.wait(1)
        let second = Task { await store.load(replacement) }
        for _ in 0..<20 { await Task.yield() }
        await api.finish(1, .failure(APIError.http(404, "old"))); await first.value
        try await api.wait(2); XCTAssertFalse(store.sourceDenied)
        await api.finish(2, .success(try returnSource("New"))); await second.value
        XCTAssertFalse(store.sourceDenied); XCTAssertEqual(store.preview?.description, "New")
        let pending = Task { await store.load(replacement) }; try await api.wait(3)
        var generation = UUID(); let captured = generation
        store.updateSourceContext(replacement, context: .init(generation: captured, foregroundReturn: 0, selected: true, foreground: true), isCurrent: { generation == captured })
        generation = UUID(); generation = UUID() // A→B→A still has a different epoch before observer delivery.
        await api.finish(3, .failure(APIError.http(404, "stale"))); await pending.value
        XCTAssertFalse(store.sourceDenied); XCTAssertEqual(store.preview?.description, "New")
    }
}


extension WalkthroughCoordinatorTests {
    func testSourceDenialKeepsPeerAndSavedThenIndependentWithdrawalRemainsExact() async throws {
        let calls = CoordinatorBox(0), terminal = CoordinatorBox(false)
        let url = CoordinatorHTTP.register { _ in
            calls.change { $0 += 1 }
            return Data((terminal.read()
                ? #"{"id":"receipt","state":"unavailable","github_id":42,"reason_code":"source_unavailable","unavailability_kind":"terminal"}"#
                : #"{"id":"receipt","state":"ready","github_id":42,"preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted","github_url":"https://github.com/o/r","github_id":42}}"#).utf8)
        }
        let location = try location(), context = try session(url)
        let owner = WalkthroughOwner(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: location, environment: environment())
        let suite = "denial-peer-" + UUID().uuidString, defaults: UserDefaults
        defaults = UserDefaults(suiteName: suite)!; defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults, owner: context.owner)
        owner.registerPreferences(preferences, owner: context.owner)
        try owner.installSession(.init(owner: context.owner, sessionID: "s", browsingBaseURL: url, isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
        try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        let route = owner.openProject(try RepoAddress("o/r")), api = ReturnSourceAPI(), peerAPI = ReturnSourceAPI()
        let peerRoute = owner.openProject(try RepoAddress("o/r"))
        let detail = owner.makeDetailStore(api: api, route: route), peer = owner.makeDetailStore(api: peerAPI, route: peerRoute)
        detail.setWalkthroughActive(true)
        let initial = Task { await detail.load(route.address) }; try await api.wait(1)
        await api.finish(1, .success(try returnSource())); await initial.value; try await settle { detail.preview?.isWalkthrough == true }
        peer.setWalkthroughActive(true)
        let peerLoad = Task { await peer.load(peerRoute.address) }; try await peerAPI.wait(1)
        await peerAPI.finish(1, .success(try returnSource("Peer"))); await peerLoad.value; try await settle { peer.preview?.isWalkthrough == true }
        let peerBytes = try IntentEncoding.encode(XCTUnwrap(peer.preview)), peerAdmission = try XCTUnwrap(peer.evidenceAdmission)
        let token = detail.walkthroughPresentationToken
        preferences.toggleSaved(try returnSource("Newer Saved", id: 43))
        let saved = try IntentEncoding.encode(preferences.saved), history = try IntentEncoding.encode(snapshot(location)), count = calls.read()
        let denied = Task { await detail.load(route.address) }; try await api.wait(2)
        await api.finish(2, .failure(APIError.http(404, "missing"))); await denied.value
        detail.updateSavedPreview(in: preferences, publication: detail.publication)
        XCTAssertNil(detail.preview); XCTAssertNil(detail.withdrawnWalkthroughPresentationToken)
        XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(peer.preview)), peerBytes); XCTAssertTrue(peer.isEvidenceCurrent(peerAdmission))
        XCTAssertEqual(try IntentEncoding.encode(preferences.saved), saved); XCTAssertEqual(try IntentEncoding.encode(snapshot(location)), history)
        XCTAssertEqual(calls.read(), count)
        // An independent, exact receipt withdrawal remains paid-only authority while this source route is denied.
        terminal.change { $0 = true }; peer.resumeWalkthrough()
        try await settle { detail.withdrawnWalkthroughPresentationToken == token }
        XCTAssertTrue(detail.sourceDenied); XCTAssertNil(detail.preview); XCTAssertTrue(detail.sourceRecoveryRequiresResume)
        XCTAssertEqual(try IntentEncoding.encode(preferences.saved), saved, "Newer independent Saved content survives the separate paid event")
        let recover = Task { await detail.load(route.address) }; try await api.wait(3)
        await api.finish(3, .success(try returnSource("Reused address", id: 43))); await recover.value
        XCTAssertTrue(detail.walkthroughIdentityMismatch); XCTAssertFalse(detail.canResumeAfterSourceRecovery)
        let afterWithdrawal = calls.read(); detail.resumeWalkthrough(); XCTAssertEqual(calls.read(), afterWithdrawal)
        XCTAssertTrue(detail.sourceRecoveryRequiresResume); XCTAssertEqual(detail.preview?.githubId, 43)
        let compatible = Task { await detail.load(route.address) }; try await api.wait(4)
        await api.finish(4, .success(try returnSource("Compatible recovery"))); await compatible.value
        XCTAssertFalse(detail.walkthroughIdentityMismatch); XCTAssertTrue(detail.canResumeAfterSourceRecovery)
        detail.setWalkthroughActive(false); detail.setWalkthroughActive(true)
        XCTAssertEqual(calls.read(), afterWithdrawal); XCTAssertFalse(detail.preview?.isWalkthrough == true)
        try await owner.close()
    }
}


extension WalkthroughCoordinatorTests {
    func testSourceDenialRecoveryAffordanceSurvivesDisarmingWithoutGrantingDemand() async throws {
        let calls = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in
            calls.change { $0 += 1 }
            return Data(#"{"id":"receipt","state":"ready","preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted","github_url":"https://github.com/o/r"}}"#.utf8)
        }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        func session() -> WalkthroughOwner.Session {
            .init(owner: .account(instance: "instance", userID: "user"), sessionID: "s", browsingBaseURL: url, isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true })
        }
        try owner.installSession(session()); try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        let route = owner.openProject(try RepoAddress("o/r")), api = ReturnSourceAPI()
        let store = owner.makeDetailStore(api: api, route: route)
        store.setWalkthroughActive(true)
        let initial = Task { await store.load(route.address) }; try await api.wait(1)
        await api.finish(1, .success(try returnSource())); await initial.value; try await settle { store.preview?.isWalkthrough == true }
        let denial = Task { await store.load(route.address) }; try await api.wait(2)
        await api.finish(2, .failure(APIError.http(404, "missing"))); await denial.value
        let recovery = Task { await store.load(route.address) }; try await api.wait(3)
        await api.finish(3, .success(try returnSource())); await recovery.value
        let count = calls.read()
        owner.requireRecovery() // AccountSession does this before awaiting sign-out; a failed sign-out leaves the route.
        XCTAssertTrue(store.recoveryRequired)
        XCTAssertTrue(store.canResumeAfterSourceRecovery, "The control must remain reachable so explicit account consent can reconcile eligibility")
        store.resumeWalkthrough() // No AccountSession consent/reconcile yet: execution must still refuse.
        XCTAssertTrue(store.sourceRecoveryRequiresResume); XCTAssertEqual(calls.read(), count)
        try owner.installSession(session()) // Model only the existing explicit account consent boundary.
        XCTAssertTrue(store.sourceRecoveryRequiresResume); XCTAssertEqual(calls.read(), count)
        store.resumeWalkthrough(); try await settle { store.preview?.isWalkthrough == true }
        XCTAssertFalse(store.sourceRecoveryRequiresResume); XCTAssertEqual(calls.read(), count + 1)
        try await owner.close()
    }
}
