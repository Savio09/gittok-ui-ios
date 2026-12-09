import Foundation
import XCTest
@testable import GitTokCore

private struct MismatchSourceAPI: RepositoryAPI {
    let value: CoordinatorBox<RepoPreview>
    let failing = CoordinatorBox(false)
    init(value: RepoPreview) { self.value = CoordinatorBox(value) }
    func feed(cursor: String?) async throws -> Feed { throw APIError.invalidResponse }
    func preview(_ address: RepoAddress) async throws -> RepoPreview {
        if failing.read() { throw URLError(.notConnectedToInternet) }
        return value.read()
    }
}

extension WalkthroughCoordinatorTests {
    private func mismatchSource(_ id: Int64) throws -> RepoPreview {
        try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"o/r\",\"owner\":\"o\",\"name\":\"r\",\"slug\":\"o/r\",\"kind\":\"other\",\"description\":\"source\",\"github_url\":\"https://github.com/o/r\",\"github_id\":\(id)}".utf8))
    }
    private func seedMismatch(_ location: IntentStoreLocation, session: WalkthroughResolverSession,
                              disposition: WalkthroughReceiptDisposition = .failed) async throws {
        let key = key
        let actions = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, makeKey: { key })
        let selected = try await actions.prepare(scope: session.scope, request: request)
        _ = try await actions.recordReceipt(scope: session.scope, request: request, key: selected.key,
            observation: WalkthroughReceiptObservation(receiptID: WalkthroughReceiptID("known"), origin: .receiptGET,
                                                       disposition: disposition, githubID: 42))
        try await actions.close()
    }
    private func mismatchBytes(_ location: IntentStoreLocation) throws -> [Data] {
        try ["snapshot.json", "transaction.json"].map { try Data(contentsOf: location.storeURL.appendingPathComponent($0)) }
    }
    func testSavedNumericMismatchIsNotGenericResumablePause() async throws {
        for disposition in [WalkthroughReceiptDisposition.ready, .failed, .unknownWireState] {
            let calls = CoordinatorBox(0), tokens = CoordinatorBox(0), keys = CoordinatorBox(0)
            let url = CoordinatorHTTP.register { _ in calls.change { $0 += 1 }; throw APIError.invalidResponse }
            let context = try session(url, token: { tokens.change { $0 += 1 }; return "fixture.token" })
            let location = try location(), route = route(context)
            try await seedMismatch(location, session: context, disposition: disposition)
            let bytes = try mismatchBytes(location)
            var env = environment(); env.makeKey = { keys.change { $0 += 1 }; throw WalkthroughIntentError.capacity }
            let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
            coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let finished = expectation(description: "saved/source mismatch explained")
            _ = coordinator.subscribe(routeID: route.id, source: try mismatchSource(43)) { update in
                switch update {
                case .preparing, .selected: break
                case .paused(let message):
                    XCTFail("Numeric mismatch must have a typed non-resumable explanation, not generic pause: \(message)")
                    finished.fulfill()
                case .ready, .pending: XCTFail("mismatched repository became usable"); finished.fulfill()
                case .identityMismatch: finished.fulfill()
                default: XCTFail("Mismatch became source-only without explanation"); finished.fulfill()
                }
            }
            await fulfillment(of: [finished], timeout: 2)
            try await coordinator.close()
            XCTAssertEqual(calls.read(), 0); XCTAssertEqual(tokens.read(), 0); XCTAssertEqual(keys.read(), 0)
            XCTAssertEqual(try mismatchBytes(location), bytes)
            XCTAssertEqual(try snapshot(location).records.first?.key, key.rawValue)
        }
    }
    func testOwnerNumericMismatchRetainsSourceWithoutResumeAndSurvivesRecovery() async throws {
        let calls = CoordinatorBox(0), tokens = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { request in
            XCTAssertEqual(request.httpMethod, "GET"); XCTAssertTrue(request.url!.path.hasSuffix("/known"))
            calls.change { $0 += 1 }; return Data(#"{"id":"known","state":"failed","github_id":42}"#.utf8)
        }
        let context = try session(url), location = try location()
        try await seedMismatch(location, session: context)
        let before = try mismatchBytes(location)
        var env = environment(); env.makeKey = { XCTFail("mismatch allocated replacement key"); throw WalkthroughIntentError.capacity }
        let owner = ownerWithPreferences(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: location, environment: env)
        let session = WalkthroughOwner.Session(owner: context.owner, sessionID: context.sessionID, browsingBaseURL: url,
            isActive: true, eligible: true, token: { tokens.change { $0 += 1 }; return "fixture.token" }, isCurrent: { true })
        try owner.installSession(session); try await owner.start(.established)
        let route = owner.openProject(try RepoAddress("o/r")), source = try mismatchSource(43)
        let api = MismatchSourceAPI(value: source)
        let detail = owner.makeDetailStore(api: api, route: route)
        detail.setWalkthroughActive(true); await detail.load(route.address)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while detail.walkthroughMessage == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(detail.walkthroughMessage, "The saved walkthrough belongs to a different repository than this source preview. You can keep reading sources.")
        XCTAssertFalse(detail.preparationPaused, "This mismatch cannot be fixed by generic Resume")
        XCTAssertTrue(detail.walkthroughIdentityMismatch)
        XCTAssertNil(detail.walkthroughProgress); XCTAssertEqual(detail.preview?.githubId, 43)
        let sourceIdentity = detail.previewIdentity
        api.failing.change { $0 = true }; await detail.load(route.address)
        XCTAssertNotNil(detail.refreshError); XCTAssertTrue(detail.walkthroughIdentityMismatch)
        XCTAssertEqual(detail.previewIdentity, sourceIdentity)
        api.failing.change { $0 = false }
        owner.requireRecovery(); try owner.installSession(session)
        try await owner.reopenExistingStore(); try owner.installSession(session)
        detail.resumeWalkthrough()
        XCTAssertTrue(detail.recoveryRequired, "Mismatch Resume must not disarm owner recovery")
        XCTAssertEqual(detail.previewIdentity, sourceIdentity)
        XCTAssertEqual(detail.walkthroughMessage, "The saved walkthrough belongs to a different repository than this source preview. You can keep reading sources.")
        api.value.change { $0 = try! mismatchSource(42) }; await detail.load(route.address)
        XCTAssertFalse(detail.walkthroughIdentityMismatch); XCTAssertTrue(detail.preparationPaused)
        XCTAssertEqual(calls.read(), 0); XCTAssertEqual(tokens.read(), 0)
        detail.resumeWalkthrough()
        let resumed = ContinuousClock.now.advanced(by: .seconds(2))
        while calls.read() == 0, ContinuousClock.now < resumed { try await Task.sleep(for: .milliseconds(10)) }
        try await owner.close()
        XCTAssertEqual(calls.read(), 1); XCTAssertEqual(tokens.read(), 1)
        XCTAssertEqual(try mismatchBytes(location), before)
    }

    func testChangedSourceSubscriberDoesNotRetireMatchingPeer() async throws {
        let calls = CoordinatorBox(0), cancelled = CoordinatorBox(false), gate = CoordinatorGate()
        let entered = expectation(description: "original GET gated"), mismatch = expectation(description: "changed subscriber explained"), finished = expectation(description: "matching subscriber retained worker")
        let url = CoordinatorHTTP.register { request in
            XCTAssertEqual(request.httpMethod, "GET"); calls.change { $0 += 1 }
            return Data(#"{"id":"known","state":"failed","github_id":42}"#.utf8)
        }
        let context = try session(url), route = route(context), location = try location()
        try await seedMismatch(location, session: context)
        var env = environment()
        env.afterDispatchGate = { entered.fulfill(); await gate.wait(); cancelled.change { $0 = Task.isCancelled } }
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: nil)
        let changed = coordinator.subscribe(routeID: route.id, source: try source()) { if case .identityMismatch = $0 { mismatch.fulfill() } }
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { finished.fulfill() } }
        await fulfillment(of: [entered], timeout: 2)
        coordinator.updateSource(subscriptionID: changed, source: try mismatchSource(43))
        await fulfillment(of: [mismatch], timeout: 2)
        await gate.release(); await fulfillment(of: [finished], timeout: 2)
        try await coordinator.close()
        XCTAssertFalse(cancelled.read()); XCTAssertEqual(calls.read(), 1)
    }

    func testNumericMismatchProjectionNeedsTwoValidPositiveIDs() throws {
        let source = try WalkthroughSourceIdentity(mismatchSource(43), request: request)
        XCTAssertEqual(source.relationship(to: 42), .mismatch)
        XCTAssertEqual(source.relationship(to: 43), .same)
        for value in [nil, 0, UInt64.max] as [UInt64?] { XCTAssertEqual(source.relationship(to: value), .unconfirmed) }
        XCTAssertThrowsError(try WalkthroughSourceIdentity(mismatchSource(0), request: request))
        XCTAssertThrowsError(try WalkthroughSourceIdentity(self.source("o/other"), request: request))
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(mismatchSource(43))) as? [String: Any])
        payload.removeValue(forKey: "github_id"); payload.removeValue(forKey: "githubId")
        let absent = try Wire.decoder().decode(RepoPreview.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(try WalkthroughSourceIdentity(absent, request: request).relationship(to: 42), .unconfirmed)
        payload["githubId"] = 43; payload["slug"] = "O/R"
        let normalized = try Wire.decoder().decode(RepoPreview.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(try WalkthroughSourceIdentity(normalized, request: request).relationship(to: 42), .mismatch)
    }

    func testMismatchAdvisoryRechecksEligibilityAfterSelectionCallback() async throws {
        let url = CoordinatorHTTP.register { _ in XCTFail("revoked local mismatch dispatched"); throw APIError.invalidResponse }
        let context = try session(url), route = route(context), location = try location()
        try await seedMismatch(location, session: context)
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: environment())
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: nil)
        let selected = expectation(description: "acknowledged current selection")
        var advisories = 0
        _ = coordinator.subscribe(routeID: route.id, source: try mismatchSource(43)) { update in
            if case .selected = update { coordinator.installSession(nil); selected.fulfill() }
            if case .identityMismatch = update { advisories += 1 }
        }
        await fulfillment(of: [selected], timeout: 2)
        try await coordinator.close()
        XCTAssertEqual(advisories, 0)
    }
}

// Regression probes contributed by independent implementation review.
extension WalkthroughCoordinatorTests {
    func testReviewNoCrossSessionProjectionAfterSelectedCallback() async throws {
        let url = CoordinatorHTTP.register { _ in XCTFail("unexpected traffic"); throw APIError.invalidResponse }
        let context = try session(url), route = route(context), location = try location()
        let replacement = try WalkthroughResolverSession(owner: context.owner, sessionID: "renewed", endpoint: context.endpoint, deployment: "d", realm: "r", token: { "fixture.token" })
        try await seedMismatch(location, session: context)
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: environment())
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: nil)
        let first = expectation(description: "first selected callback changes epoch")
        var switched = false, staleSelected = 0, staleMismatch = 0
        for _ in 0..<2 {
            _ = coordinator.subscribe(routeID: route.id, source: try mismatchSource(43)) { update in
                if case .selected = update {
                    if !switched {
                        switched = true
                        coordinator.installSession(replacement)
                        first.fulfill()
                    } else { staleSelected += 1 }
                }
                if case .identityMismatch = update { staleMismatch += 1 }
            }
        }
        await fulfillment(of: [first], timeout: 2)
        try await coordinator.close()
        XCTAssertEqual(staleSelected, 0, "old operation published selected identity after same-scope epoch replacement")
        XCTAssertEqual(staleMismatch, 0, "old operation published advisory after same-scope epoch replacement")
    }
}

extension WalkthroughCoordinatorTests {
    func testReviewLateSubscriberProjectsKnownSelectionBeforePeerCompletes() async throws {
        let gate = CoordinatorGate(), reached = expectation(description: "matching peer at dispatch gate")
        let advisory = expectation(description: "late mismatched subscriber uses held selection")
        let url = CoordinatorHTTP.register { _ in Data(#"{"id":"known","state":"failed","github_id":42}"#.utf8) }
        let context = try session(url), route = route(context), location = try location()
        try await seedMismatch(location, session: context)
        var env = environment(); env.afterDispatchGate = { reached.fulfill(); await gate.wait() }
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: nil)
        _ = coordinator.subscribe(routeID: route.id, source: try mismatchSource(42)) { _ in }
        await fulfillment(of: [reached], timeout: 2)
        _ = coordinator.subscribe(routeID: route.id, source: try mismatchSource(43)) { update in
            if case .identityMismatch = update { advisory.fulfill() }
        }
        await fulfillment(of: [advisory], timeout: 0.25)
        await gate.release(); try await coordinator.close()
    }
}
