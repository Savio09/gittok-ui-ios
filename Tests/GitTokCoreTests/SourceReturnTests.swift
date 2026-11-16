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
        let failures: [APIError] = [.http(404, "missing"), .http(401, "auth"), .http(403, "auth"), .http(429, "rate"), .http(502, "upstream"), .http(503, "temporary"), .http(504, "timeout"), .decoding, .transport("offline")]
        for failure in failures {
            let api = ReturnSourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r"), epoch = UUID()
            store.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 0, selected: true, foreground: true), isCurrent: { true })
            try await api.wait(1); await api.finish(1, .success(try returnSource())); try await settle { store.preview != nil }
            let before = try IntentEncoding.encode(XCTUnwrap(store.preview)), publication = store.publication
            let returning = SourceReadingContext(generation: epoch, foregroundReturn: 1, selected: true, foreground: true)
            store.updateSourceContext(address, context: returning, isCurrent: { true }); try await api.wait(2)
            await api.finish(2, .failure(failure)); try await settle { !store.isRefreshing }
            XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(store.preview)), before); XCTAssertEqual(store.publication, publication)
            XCTAssertEqual(store.sourceCheck, failure == .http(404, "missing") ? .unavailable : .unverified)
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
            if outcome == "404" || outcome == "503" {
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
