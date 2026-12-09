import Foundation
import XCTest
@testable import GitTokCore

struct CheckSourceAPI: RepositoryAPI {
    let source: RepoPreview
    func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
    func preview(_ address: RepoAddress) async throws -> RepoPreview { source }
}
extension WalkthroughSuccessorTests {
    func checkSource(_ id: Int64 = 42) throws -> RepoPreview {
        try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"owner/project\",\"owner\":\"owner\",\"name\":\"project\",\"slug\":\"owner/project\",\"kind\":\"other\",\"description\":\"source\",\"github_url\":\"https://github.com/owner/project\",\"github_id\":\(id)}".utf8))
    }
    func testRuntimeCaptureFailureExposesActualOwnerRecoveryWithoutNewDemand() async throws {
        let fail = CoordinatorBox(false), calls = CoordinatorBox(0)
        let f = try await seed(hook: { if fail.read(), $0 == .pendingWrite { throw IntentFileStoreError.unavailable } })
        CoordinatorHTTP.lock.withLock { CoordinatorHTTP.handlers[endpoint.host!] = { _ in
            calls.change { $0 += 1 }
            return Data(#"{"id":"00000000000000000000000000000007","state":"failed","github_id":42,"reason_code":"generation_failed"}"#.utf8)
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CoordinatorHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() },
            beforeFileOperation: { if fail.read(), $0 == .pendingWrite { throw IntentFileStoreError.unavailable } }, urlSession: session)
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner)
        let owner = WalkthroughOwner(configuration: try .init(configuredBaseURL: endpoint, deployment: "d", realm: "r"), location: f.location, environment: env, coordinator: coordinator)
        let account = PreferenceOwner.account(instance: "fixture", userID: "owner")
        let suite = "check-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults, owner: account); owner.registerPreferences(preferences, owner: account)
        try owner.installSession(.init(owner: account, sessionID: "s", browsingBaseURL: endpoint, isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
        let address = try RepoAddress("owner/project"), route = owner.restoreProject(address)
        let detail = owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource()), route: route)
        fail.change { $0 = true }; detail.setWalkthroughActive(true); await detail.load(address)
        for _ in 0..<100 where !detail.preparationPaused && detail.walkthroughStorageFailure == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(detail.walkthroughStorageFailure, "runtime refusal must expose the real Retry saved walkthroughs control")
        fail.change { $0 = false }
        if detail.walkthroughStorageFailure != nil { try await detail.retryWalkthroughStorage() }
        XCTAssertNil(detail.walkthroughStorageFailure)
        XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 1)
        XCTAssertEqual(try snapshot(f).records[0].state, .failed, "explicit reopen replays the retained complete fact")
        try await owner.close()
    }
}

final class CheckHTTP: URLProtocol, @unchecked Sendable {
    static let handler = CoordinatorBox<(@Sendable (URLRequest) throws -> Data)?>(nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let data = try Self.handler.read()!(request)
            let advice = request.url!.lastPathComponent == "successor-advice"
            let response = HTTPURLResponse(url: request.url!, statusCode: advice ? 200 : 202, httpVersion: "HTTP/1.1",
                headerFields: [advice ? "GitTok-Action-Advice-SHA256" : "GitTok-Receipt-SHA256": IntentEncoding.digest(data)])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

extension WalkthroughSuccessorTests {
    struct CheckComposition {
        let owner: WalkthroughOwner
        let coordinator: WalkthroughCoordinator
        let detail: DetailStore
        let preferences: DiscoveryPreferences
    }
    func composeCheck(_ f: Fixture, env: WalkthroughResolverEnvironment, sourceID: Int64 = 43, sourceAPI: (any RepositoryAPI)? = nil,
                      token: @escaping @Sendable () async throws -> String? = { "fixture.token" }) async throws -> CheckComposition {
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner)
        let owner = WalkthroughOwner(configuration: try .init(configuredBaseURL: endpoint, deployment: "d", realm: "r"), location: f.location, environment: env, coordinator: coordinator)
        let account = PreferenceOwner.account(instance: "fixture", userID: "owner")
        let suite = "check-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults, owner: account); owner.registerPreferences(preferences, owner: account)
        try owner.installSession(.init(owner: account, sessionID: "s", browsingBaseURL: endpoint, isActive: true, eligible: true, token: token, isCurrent: { true }))
        let address = try RepoAddress("owner/project"), route = owner.restoreProject(address)
        let detail = owner.makeDetailStore(api: try sourceAPI ?? CheckSourceAPI(source: checkSource(sourceID)), route: route)
        detail.setWalkthroughActive(true); await detail.load(address)
        for _ in 0..<100 where detail.checkSelection == nil { try await Task.sleep(for: .milliseconds(5)) }
        return CheckComposition(owner: owner, coordinator: coordinator, detail: detail, preferences: preferences)
    }
    func checkBody(_ name: String = "failed_expired") throws -> Data {
        try Data(contentsOf: Bundle.module.resourceURL!.appendingPathComponent("Fixtures/SuccessorAdvice/" + name + ".json"))
    }
    func testExplicitCheckUsesRealAdviceAndCaptureWithoutPreparingAnotherAction() async throws {
        let f = try await seed(), calls = CoordinatorBox<[String]>([]), body = try checkBody()
        CheckHTTP.handler.change { $0 = { request in calls.change { $0.append(request.url!.lastPathComponent) }; return body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env)
        XCTAssertTrue(c.detail.walkthroughIdentityMismatch)
        XCTAssertEqual(calls.read(), [], "source mismatch must not start an old receipt request")
        XCTAssertTrue(c.detail.canCheckNewWalkthrough)
        c.detail.checkNewWalkthrough()
        for _ in 0..<100 where c.detail.newWalkthroughAvailability != .eligible { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(c.detail.newWalkthroughAvailability, .eligible)
        XCTAssertEqual(calls.read(), ["successor-advice"])
        XCTAssertEqual(try snapshot(f).records[0].state, .failed)
        XCTAssertEqual(f.keys.read(), 1); XCTAssertEqual(try snapshot(f).records.count, 1)
        XCTAssertEqual(c.detail.preview?.githubId, 43)
        try await c.owner.close()
    }
}

extension WalkthroughSuccessorTests {
    func testCheckTokenWaitUses180SecondCommandDeadlineNot30SecondOfferAge() async throws {
        for elapsed: Int64 in [31_000, 180_000] {
            let f = try await seed(), calls = CoordinatorBox(0), body = try checkBody(), gate = CoordinatorGate()
            let entered = expectation(description: "token started")
            CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env, token: { entered.fulfill(); await gate.wait(); return "fixture.token" })
            c.detail.checkNewWalkthrough(); await fulfillment(of: [entered], timeout: 2)
            f.monotonic.change { $0 += elapsed }
            XCTAssertFalse(c.detail.canCheckNewWalkthrough, "held physical Check cannot be replaced")
            c.detail.checkNewWalkthrough(); XCTAssertEqual(calls.read(), 0)
            await gate.release()
            for _ in 0..<100 where c.detail.newWalkthroughAvailability == .checking { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(c.detail.newWalkthroughAvailability, elapsed == 31_000 ? .eligible : .paused)
            XCTAssertEqual(calls.read(), elapsed == 31_000 ? 1 : 0)
            XCTAssertEqual(f.keys.read(), 1)
            try await c.owner.close()
        }
    }
    func testAdviceCaptureFailureRequiresExplicitReopenAndFreshCheckWithoutWake() async throws {
        let fail = CoordinatorBox(false), calls = CoordinatorBox(0)
        let hook: @Sendable (IntentFileOperation) throws -> Void = { if fail.read(), $0 == .pendingWrite { throw IntentFileStoreError.unavailable } }
        let f = try await seed(hook: hook), body = try checkBody()
        CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, beforeFileOperation: hook, urlSession: session)
        let c = try await composeCheck(f, env: env)
        fail.change { $0 = true }; c.detail.checkNewWalkthrough()
        for _ in 0..<100 where c.detail.walkthroughStorageFailure == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(c.detail.walkthroughStorageFailure)
        XCTAssertFalse(c.detail.canCheckNewWalkthrough); c.detail.checkNewWalkthrough(); XCTAssertEqual(calls.read(), 1)
        XCTAssertEqual(try snapshot(f).records[0].state, .unknown)
        fail.change { $0 = false }; try await c.detail.retryWalkthroughStorage()
        XCTAssertNil(c.detail.walkthroughStorageFailure); XCTAssertNil(c.detail.newWalkthroughAvailability)
        XCTAssertEqual(try snapshot(f).records[0].state, .failed)
        XCTAssertTrue(c.detail.recoveryRequired); XCTAssertTrue(c.detail.canResumeWalkthroughAccess)
        XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 1)
        let account = PreferenceOwner.account(instance: "fixture", userID: "owner")
        try c.owner.installSession(.init(owner: account, sessionID: "s", browsingBaseURL: endpoint, isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
        XCTAssertTrue(c.owner.resumeAccess(for: c.detail, binding: c.owner.sessionBindingGeneration))
        XCTAssertTrue(c.detail.recoveryRequired, "access acknowledgment cannot rearm participation")
        XCTAssertNil(c.detail.newWalkthroughAvailability); XCTAssertEqual(calls.read(), 1)
        c.detail.checkNewWalkthrough()
        for _ in 0..<100 where c.detail.newWalkthroughAvailability != .eligible { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(c.detail.newWalkthroughAvailability, .eligible)
        XCTAssertEqual(calls.read(), 2); XCTAssertEqual(f.keys.read(), 1)
        try await c.owner.close()
    }
    func testSelectionOwnedCheckSlotRefusesSecondRouteAndRetainsCancellationUntilReturn() async throws {
        let f = try await seed(), calls = CoordinatorBox(0), gate = CoordinatorGate(), body = try checkBody()
        let entered = expectation(description: "first route token held")
        CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env, token: { entered.fulfill(); await gate.wait(); return "fixture.token" })
        let address = try RepoAddress("owner/project"), route = c.owner.restoreProject(address)
        let other = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: route)
        other.setWalkthroughActive(true); await other.load(address)
        for _ in 0..<100 where other.checkSelection == nil { try await Task.sleep(for: .milliseconds(5)) }
        c.detail.checkNewWalkthrough(); await fulfillment(of: [entered], timeout: 2)
        XCTAssertFalse(other.canCheckNewWalkthrough); other.checkNewWalkthrough()
        c.detail.setWalkthroughActive(false)
        XCTAssertFalse(other.canCheckNewWalkthrough, "cancelled token still owns physical slot")
        await gate.release()
        for _ in 0..<100 where !other.canCheckNewWalkthrough { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(other.canCheckNewWalkthrough); XCTAssertNil(c.detail.newWalkthroughAvailability)
        XCTAssertEqual(calls.read(), 0); XCTAssertEqual(f.keys.read(), 1)
        try await c.owner.close()
    }
}

extension WalkthroughSuccessorTests {
    func testReceiptAndAdvicePendingFactsSurviveBothCaptureOrdersAcrossTwoRoutes() async throws {
        for adviceFirst in [false, true] {
            let fail = CoordinatorBox(false), writes = CoordinatorBox(0), tokenCalls = CoordinatorBox(0), calls = CoordinatorBox<[String]>([])
            let receiptComplete = expectation(description: "receipt complete"), adviceComplete = expectation(description: "advice complete")
            let firstWrite = expectation(description: "first capture owns actor")
            let receiptRelease = DispatchSemaphore(value: 0), writeRelease = DispatchSemaphore(value: 0), tokenGate = CoordinatorGate()
            defer { receiptRelease.signal(); writeRelease.signal() }
            let hook: @Sendable (IntentFileOperation) throws -> Void = { step in
                guard fail.read(), step == .pendingWrite else { return }
                var count = 0; writes.change { $0 += 1; count = $0 }
                if count == 1 { firstWrite.fulfill(); XCTAssertEqual(writeRelease.wait(timeout: .now() + 8), .success) }
                throw IntentFileStoreError.unavailable
            }
            let f = try await seed(hook: hook), body = try checkBody()
            CheckHTTP.handler.change { $0 = { request in
                calls.change { $0.append(request.url!.lastPathComponent) }
                if request.url!.lastPathComponent == "successor-advice" { return body }
                return Data(#"{"id":"00000000000000000000000000000007","state":"failed","github_id":42,"reason_code":"generation_failed"}"#.utf8)
            } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, beforeFileOperation: hook, urlSession: session)
            env.afterReceiptCompletion = { receiptComplete.fulfill(); XCTAssertEqual(receiptRelease.wait(timeout: .now() + 8), .success) }
            env.afterAdviceCompletion = { adviceComplete.fulfill() }
            let checkToken = expectation(description: "Check has read selection and reached token")
            let c = try await composeCheck(f, env: env, token: {
                var n = 0; tokenCalls.change { $0 += 1; n = $0 }
                if n == 2 { checkToken.fulfill(); await tokenGate.wait() }
                return "fixture.token"
            })
            let address = try RepoAddress("owner/project"), route = c.owner.restoreProject(address)
            let peer = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(42)), route: route)
            peer.setWalkthroughActive(true); await peer.load(address)
            await fulfillment(of: [receiptComplete], timeout: 2)
            c.detail.checkNewWalkthrough(); await fulfillment(of: [checkToken], timeout: 2)
            fail.change { $0 = true }
            if adviceFirst {
                await tokenGate.release(); await fulfillment(of: [adviceComplete, firstWrite], timeout: 2)
                receiptRelease.signal()
            } else {
                receiptRelease.signal(); await fulfillment(of: [firstWrite], timeout: 2)
                await tokenGate.release(); await fulfillment(of: [adviceComplete], timeout: 2)
            }
            // Both complete origins are now allowed to reach their independently owned pending slots.
            try await Task.sleep(for: .milliseconds(40)); writeRelease.signal()
            for _ in 0..<100 where c.detail.walkthroughStorageFailure == nil { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertNotNil(c.detail.walkthroughStorageFailure)
            XCTAssertEqual(calls.read().count, 2)
            fail.change { $0 = false }; try await c.detail.retryWalkthroughStorage()
            let row = try snapshot(f).records[0]
            XCTAssertEqual(row.state, .failed); XCTAssertNotNil(row.serverRetryUntil, "advice retry fact must survive receipt acknowledgment")
            XCTAssertEqual(row.receiptID, receipt.rawValue)
            XCTAssertNil(c.detail.newWalkthroughAvailability); XCTAssertEqual(f.keys.read(), 1)
            XCTAssertEqual(calls.read().count, 2, "reopen replays facts without HTTP")
            try await c.owner.close()
        }
    }
    func testDispatchAgeIncludesCaptureAndLateFactNeverPublishesFreshAvailability() async throws {
        let f = try await seed(), body = try checkBody(), calls = CoordinatorBox(0)
        CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        env.afterAdviceCompletion = { f.monotonic.change { $0 += 30_000 } }
        let c = try await composeCheck(f, env: env); c.detail.checkNewWalkthrough()
        for _ in 0..<100 where c.detail.newWalkthroughAvailability != .expired { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(c.detail.newWalkthroughAvailability, .expired)
        XCTAssertEqual(try snapshot(f).records[0].state, .failed); XCTAssertEqual(f.keys.read(), 1); XCTAssertEqual(calls.read(), 1)
        try await c.owner.close()
    }
}

actor CheckSourceTransport: RepositoryAPI {
    var source: RepoPreview
    var held = false
    var pending: CheckedContinuation<RepoPreview, Error>?
    init(_ source: RepoPreview) { self.source = source }
    func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
    func preview(_ address: RepoAddress) async throws -> RepoPreview {
        if held { return try await withCheckedThrowingContinuation { pending = $0 } }
        return source
    }
    func hold() { held = true }
    func finish(_ result: Result<RepoPreview, Error>) { held = false; pending?.resume(with: result); pending = nil; if case .success(let next) = result { source = next } }
    func wait() async throws {
        for _ in 0..<100 { if pending != nil { return }; try await Task.sleep(for: .milliseconds(5)) }
        XCTFail("source did not start")
    }
}
extension WalkthroughSuccessorTests {
    func testIndependentSourceStampAdvancesUnderUnchangedPaidDisplayAndFailsClosedOnRefreshAndABA() async throws {
        let f = try await seed(.ready), source = try checkSource(), api = CheckSourceTransport(source)
        let paid = Data(#"{"id":"00000000000000000000000000000007","state":"ready","github_id":42,"preview":{"presentation":"walkthrough","id":"story","owner":"owner","name":"project","slug":"owner/project","kind":"library","description":"Accepted A","github_url":"https://github.com/owner/project","github_id":42}}"#.utf8)
        CheckHTTP.handler.change { $0 = { _ in paid } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env, sourceID: 42, sourceAPI: api)
        for _ in 0..<100 where c.detail.walkthroughPresentationToken == nil { try await Task.sleep(for: .milliseconds(5)) }
        let paidToken = try XCTUnwrap(c.detail.walkthroughPresentationToken)
        let address = try RepoAddress("owner/project"), epoch = UUID()
        // First context notification cannot turn retained source into newly checked source.
        c.detail.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 0, selected: true, foreground: true), isCurrent: { true })
        XCTAssertNil(c.detail.checkSource)
        await api.hold()
        c.detail.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 1, selected: true, foreground: true), isCurrent: { true })
        try await api.wait(); let publication = c.detail.publication
        await api.finish(.success(source))
        for _ in 0..<100 where c.detail.checkSource == nil { try await Task.sleep(for: .milliseconds(5)) }
        let first = try XCTUnwrap(c.detail.checkSource)
        XCTAssertEqual(c.detail.walkthroughPresentationToken, paidToken); XCTAssertEqual(c.detail.publication, publication)
        await api.hold()
        c.detail.updateSourceContext(address, context: .init(generation: epoch, foregroundReturn: 2, selected: true, foreground: true), isCurrent: { true })
        try await api.wait(); XCTAssertNil(c.detail.checkSource); XCTAssertFalse(first.isCurrent())
        await api.finish(.success(source))
        for _ in 0..<100 where c.detail.checkSource == nil { try await Task.sleep(for: .milliseconds(5)) }
        let second = try XCTUnwrap(c.detail.checkSource)
        XCTAssertNotEqual(first.revision, second.revision); XCTAssertEqual(c.detail.publication, publication)
        let b = UUID(), newA = UUID()
        c.detail.updateSourceContext(address, context: .init(generation: b, foregroundReturn: 2, selected: true, foreground: true), isCurrent: { true })
        c.detail.updateSourceContext(address, context: .init(generation: newA, foregroundReturn: 2, selected: true, foreground: true), isCurrent: { true })
        XCTAssertFalse(second.isCurrent()); XCTAssertNil(c.detail.checkSource)
        await api.hold(); let load = Task { await c.detail.load(address) }; try await api.wait()
        await api.finish(.failure(APIError.http(503, "unavailable"))); await load.value
        XCTAssertNil(c.detail.checkSource); XCTAssertFalse(c.detail.canCheckNewWalkthrough)
        await api.hold(); let changed = Task { await c.detail.load(address) }; try await api.wait()
        await api.finish(.success(try checkSource(43))); await changed.value
        XCTAssertEqual(c.detail.checkSource?.identity.githubID, 43)
        XCTAssertTrue(c.detail.canCheckNewWalkthrough, "new numeric source permits Check, not Resume of A42")
        try await c.owner.close()
    }
}

extension WalkthroughSuccessorTests {
    func testCompleteCancelledAdviceAfterChildSelectionCapturesOnlyHistoricalFacts() async throws {
        let f = try await seed(), body = try checkBody(), complete = expectation(description: "complete advice held")
        let release = DispatchSemaphore(value: 0); defer { release.signal() }
        CheckHTTP.handler.change { $0 = { _ in body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        env.afterAdviceCompletion = { complete.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success) }
        let c = try await composeCheck(f, env: env); c.detail.checkNewWalkthrough()
        await fulfillment(of: [complete], timeout: 2); c.detail.setWalkthroughActive(false)
        let verified = try await advice(f), acknowledgment = try await f.owner.recordAdvice(verified)
        let child = try await f.owner.prepareSuccessor(acknowledgment)
        let address = try RepoAddress("owner/project"), route = c.owner.restoreProject(address)
        let peer = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: route)
        peer.setWalkthroughActive(true); await peer.load(address)
        for _ in 0..<100 where c.detail.checkSelection != child.selection.action { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(c.detail.checkSelection, child.selection.action)
        release.signal(); try await c.owner.close()
        XCTAssertEqual(c.detail.checkSelection, child.selection.action); XCTAssertNil(c.detail.newWalkthroughAvailability)
        let rows = try snapshot(f).records
        XCTAssertEqual(rows[0].state, .failed); XCTAssertFalse(rows[0].current)
        XCTAssertEqual(rows.last?.key, child.saved.key.rawValue); XCTAssertEqual(f.keys.read(), 2)
    }
    func testChangedSource40To43CancelsHeldCheckWithoutTransferringItsTarget() async throws {
        let f = try await seed(), body = try checkBody(), api = CheckSourceTransport(try checkSource(40))
        let entered = expectation(description: "target40 token held"), gate = CoordinatorGate(), calls = CoordinatorBox(0)
        CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env, sourceAPI: api, token: { entered.fulfill(); await gate.wait(); return "fixture.token" })
        c.detail.checkNewWalkthrough(); await fulfillment(of: [entered], timeout: 2)
        let old = try XCTUnwrap(c.detail.checkSource)
        await api.hold(); let refresh = Task { await c.detail.load(try RepoAddress("owner/project")) }; try await api.wait()
        XCTAssertFalse(old.isCurrent()); await api.finish(.success(try checkSource(43))); try await refresh.value
        XCTAssertNil(c.detail.newWalkthroughAvailability)
        await gate.release()
        for _ in 0..<100 where !c.detail.canCheckNewWalkthrough { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(c.detail.canCheckNewWalkthrough); XCTAssertEqual(calls.read(), 0); XCTAssertEqual(f.keys.read(), 1)
        try await c.owner.close()
    }
    func testRefusedAndExpiredInterruptedAdviceKeepOutcomeSeparateFromAvailability() async throws {
        for name in ["active", "interrupted_expired"] {
            let f = try await seed(), body = try checkBody(name)
            CheckHTTP.handler.change { $0 = { _ in body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env); c.detail.checkNewWalkthrough()
            let expected: NewWalkthroughAvailability = name == "active" ? .refused : .eligible
            for _ in 0..<100 where c.detail.newWalkthroughAvailability != expected { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(c.detail.newWalkthroughAvailability, expected)
            XCTAssertEqual(try snapshot(f).records[0].state, name == "active" ? .unknown : .interrupted)
            XCTAssertEqual(f.keys.read(), 1); XCTAssertEqual(try snapshot(f).records.count, 1)
            try await c.owner.close()
        }
    }
}

extension WalkthroughSuccessorTests {
    func testRecoveredSourceAllowsCheckWithoutClearingItsExplicitResumeLatch() async throws {
        let f = try await seed(), body = try checkBody(), api = CheckSourceTransport(try checkSource(43))
        CheckHTTP.handler.change { $0 = { _ in body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env, sourceAPI: api), selected = c.detail.checkSelection
        await api.hold(); let denied = Task { await c.detail.load(try RepoAddress("owner/project")) }; try await api.wait()
        await api.finish(.failure(APIError.http(404, "missing"))); try await denied.value
        XCTAssertTrue(c.detail.sourceRecoveryRequiresResume); XCTAssertFalse(c.detail.canCheckNewWalkthrough)
        await api.hold(); let recovered = Task { await c.detail.load(try RepoAddress("owner/project")) }; try await api.wait()
        await api.finish(.success(try checkSource(43))); try await recovered.value
        XCTAssertTrue(c.detail.canCheckNewWalkthrough); c.detail.checkNewWalkthrough()
        for _ in 0..<100 where c.detail.newWalkthroughAvailability != .eligible { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(c.detail.newWalkthroughAvailability, .eligible)
        XCTAssertTrue(c.detail.sourceRecoveryRequiresResume); XCTAssertEqual(c.detail.checkSelection, selected); XCTAssertEqual(f.keys.read(), 1)
        try await c.owner.close()
    }
}
