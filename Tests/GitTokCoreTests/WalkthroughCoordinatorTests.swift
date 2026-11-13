import Foundation
import XCTest
@testable import GitTokCore

private final class CoordinatorHTTP: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var handlers: [String: @Sendable (URLRequest) throws -> Data] = [:]
    static func register(_ handler: @escaping @Sendable (URLRequest) throws -> Data) -> URL {
        let url = URL(string: "https://\(UUID().uuidString.lowercased()).test/api")!
        lock.withLock { handlers[url.host!] = handler }; return url
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let handler = Self.lock.withLock { Self.handlers[request.url!.host!]! }
            let data = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: "HTTP/1.1", headerFields: ["GitTok-Receipt-SHA256": IntentEncoding.digest(data)])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
private final class CoordinatorBox<Value>: @unchecked Sendable {
    private let lock = NSLock(); private var stored: Value
    init(_ value: Value) { stored = value }
    func read() -> Value { lock.withLock { stored } }
    func change(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}
private actor CoordinatorGate {
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async { if !released { await withCheckedContinuation { waiting.append($0) } } }
    func release() { released = true; let all = waiting; waiting = []; for waiter in all { waiter.resume() } }
}
@MainActor final class WalkthroughCoordinatorTests: XCTestCase {
    private let key = try! WalkthroughActionKey("0123456789abcdef")
    private let request = try! WalkthroughRequest(RepoAddress("o/r"))
    private func location() throws -> IntentStoreLocation {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("coordinator-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return try IntentStoreLocation(trustedLibrary: root, directoryName: "actions")
    }
    private func source(_ slug: String = "o/r") throws -> RepoPreview {
        let parts = slug.split(separator: "/")
        return try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"\(slug)\",\"owner\":\"\(parts[0])\",\"name\":\"\(parts[1])\",\"slug\":\"\(slug)\",\"kind\":\"other\",\"description\":\"source\",\"github_url\":\"https://github.com/\(slug)\",\"github_id\":42}".utf8))
    }
    private func environment() -> WalkthroughResolverEnvironment {
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [CoordinatorHTTP.self]
        let key = key
        return WalkthroughResolverEnvironment(wall: { 100 }, monotonic: { 0 }, makeKey: { key }, urlSession: URLSession(configuration: configuration))
    }
    private func session(_ url: URL, token: @escaping @Sendable () async throws -> String? = { "fixture.token" }) throws -> WalkthroughResolverSession {
        try WalkthroughResolverSession(owner: .account(instance: "instance", userID: "user"), sessionID: "session", endpoint: WalkthroughEndpoint(configuredBaseURL: url), deployment: "d", realm: "r", token: token)
    }
    private func route(_ session: WalkthroughResolverSession) -> WalkthroughRoute { WalkthroughRoute(scope: session.scope, request: request) }
    private func snapshot(_ location: IntentStoreLocation) throws -> IntentSnapshot {
        try IntentSnapshotCodec.decode(Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json")))
    }
    func testSimultaneousSubscribersAdmitOneKeyAndPauseAfterOnePost() async throws {
        let requests = CoordinatorBox<[URLRequest]>([])
        let url = CoordinatorHTTP.register { request in requests.change { $0.append(request) }; return Data(#"{"id":"receipt","state":"queued","github_id":42}"#.utf8) }
        let location = try location(), coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        let session = try session(url), route = route(session)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let done = expectation(description: "both paused"); done.expectedFulfillmentCount = 2
        for _ in 0..<2 { _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { done.fulfill() } } }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(requests.read().count, 1); XCTAssertEqual(requests.read().first?.value(forHTTPHeaderField: "Idempotency-Key"), key.rawValue)
        let stored = try snapshot(location); XCTAssertEqual(stored.records.count, 1); XCTAssertEqual(stored.records[0].receiptID, "receipt")
        XCTAssertEqual(stored.records[0].state, .queued)
        try await coordinator.close()
    }
    func testRestorationWithoutCommandNeverAdmitsOrPosts() async throws {
        let url = CoordinatorHTTP.register { _ in XCTFail("restoration posted"); return Data() }
        let location = try location(), coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        let session = try session(url), route = route(session)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: nil)
        let done = expectation(description: "source only")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .sourceOnly = $0 { done.fulfill() } }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertTrue(try snapshot(location).records.isEmpty)
        try await coordinator.close()
    }
    func testKnownReceiptReopensGetOnlyAndNeverAllocates() async throws {
        let requests = CoordinatorBox<[URLRequest]>([])
        let url = CoordinatorHTTP.register { request in requests.change { $0.append(request) }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
        let location = try location(), session = try session(url), route = route(session)
        let first = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        first.installSession(session); first.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let posted = expectation(description: "post captured")
        _ = first.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { posted.fulfill() } }
        await fulfillment(of: [posted], timeout: 5); try await first.close()
        var env = environment(); env.makeKey = { XCTFail("reopen allocated"); throw WalkthroughIntentError.capacity }
        let reopened = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
        reopened.installSession(session); reopened.registerRoute(route, firstOpen: nil)
        let fetched = expectation(description: "get captured")
        _ = reopened.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { fetched.fulfill() } }
        await fulfillment(of: [fetched], timeout: 5)
        XCTAssertEqual(requests.read().map(\.httpMethod), ["POST", "GET"])
        XCTAssertNil(requests.read().last?.value(forHTTPHeaderField: "Idempotency-Key"))
        try await reopened.close()
    }
    func testExplicitResumeFromPausedCallbackWaitsRetirementThenGetsSameReceipt() async throws {
        let requests = CoordinatorBox<[String]>([])
        let url = CoordinatorHTTP.register { request in requests.change { $0.append(request.httpMethod!) }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
        let location = try location(), session = try session(url), route = route(session)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let done = expectation(description: "explicit resume finishes")
        var subscription: UUID?, pauses = 0
        subscription = coordinator.subscribe(routeID: route.id, source: try source()) { update in
            if case .paused = update {
                pauses += 1
                if pauses == 1 { coordinator.resume(subscriptionID: subscription!) }
                if pauses == 2 { done.fulfill() }
            }
        }
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(requests.read(), ["POST", "GET"])
        try await coordinator.close()
    }

    func testSourceAndSessionInvalidationAfterGatePreventTransport() async throws {
        for invalidateSource in [true, false] {
            let requests = CoordinatorBox(0), gate = CoordinatorGate(), reached = expectation(description: "gate checked"), cancelled = expectation(description: "eligibility revoked worker")
            let url = CoordinatorHTTP.register { _ in requests.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
            var env = environment(); env.afterDispatchGate = { await withTaskCancellationHandler { reached.fulfill(); await gate.wait() } onCancel: { cancelled.fulfill() } }
            let location = try location(), session = try session(url), route = route(session)
            let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
            coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let subscription = coordinator.subscribe(routeID: route.id, source: try source()) { _ in }
            await fulfillment(of: [reached], timeout: 5)
            if invalidateSource { coordinator.updateSource(subscriptionID: subscription, source: try source("o/other")) }
            else { coordinator.installSession(nil) }
            await fulfillment(of: [cancelled], timeout: 5)
            await gate.release(); try await coordinator.close()
            XCTAssertEqual(requests.read(), 0)
            XCTAssertEqual(try snapshot(location).records.first?.phase, .possiblySubmitted)
        }
    }
    func testDetailStoreDifferentAddressNeverAdmitsInjectedRoute() async throws {
        let paid = CoordinatorBox(0)
        let data = try JSONEncoder().encode(source("o/other"))
        let url = CoordinatorHTTP.register { request in
            if !request.url!.path.hasSuffix("/preview") { paid.change { $0 += 1 } }
            return data
        }
        let env = environment(), location = try location(), session = try session(url), route = route(session)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let detail = DetailStore(api: APIClient(baseURL: url, session: env.urlSession), coordinator: coordinator, routeID: route.id)
        await detail.load(try RepoAddress("o/other")); detail.resumeWalkthrough()
        try await coordinator.close()
        XCTAssertTrue(try snapshot(location).records.isEmpty); XCTAssertEqual(paid.read(), 0)
        XCTAssertEqual(detail.preview?.slug, "o/other"); XCTAssertFalse(detail.isLoading); XCTAssertNil(detail.error)
    }
    func testCancelledCompleteResponseStillCapturesFullMetadata() async throws {
        let url = CoordinatorHTTP.register { _ in Data(#"{"id":"receipt","state":"reading","reason_code":"accepted","github_id":42,"retry_until":"1970-01-01T00:00:01.000Z","preview":false}"#.utf8) }
        var env = environment(); env.afterReceiptEOF = { withUnsafeCurrentTask { $0?.cancel() } }
        let location = try location(), session = try session(url), route = route(session)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let done = expectation(description: "cancelled capture completed")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { done.fulfill() } }
        await fulfillment(of: [done], timeout: 5)
        let row = try XCTUnwrap(snapshot(location).records.first)
        XCTAssertEqual(row.receiptID, "receipt"); XCTAssertEqual(row.state, .reading); XCTAssertEqual(row.reasonCode, "accepted")
        XCTAssertEqual(row.githubID, 42); XCTAssertEqual(row.replayUntil, 1000)
        try await coordinator.close()
    }
    func testCancelledAdmissionAcknowledgementConsumesCommandAndReusesKey() async throws {
        let armed = CoordinatorBox(false), allocated = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
        var env = environment(); let key = key
        env.makeKey = { allocated.change { $0 += 1 }; return key }
        env.beforeFileOperation = { point in
            if point == .finalValidation, armed.read() { armed.change { $0 = false }; withUnsafeCurrentTask { $0?.cancel() } }
        }
        let location = try location(), session = try session(url), route = route(session)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route)); armed.change { $0 = true }
        let first = expectation(description: "admission cancellation"), second = expectation(description: "same action resumed")
        var pauses = 0
        let subscription = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { pauses += 1; if pauses == 1 { first.fulfill() } else { second.fulfill() } } }
        await fulfillment(of: [first], timeout: 5)
        XCTAssertEqual(try snapshot(location).records.first?.phase, .prepared)
        coordinator.resume(subscriptionID: subscription)
        await fulfillment(of: [second], timeout: 5)
        XCTAssertEqual(allocated.read(), 1); XCTAssertEqual(try snapshot(location).records.first?.receiptID, "receipt")
        try await coordinator.close()
    }
    func testUncertainReceiptCaptureReopenRetainsFullObservation() async throws {
        let failing = CoordinatorBox(false), requests = CoordinatorBox<[String]>([])
        let url = CoordinatorHTTP.register { request in
            requests.change { $0.append(request.httpMethod!) }; failing.change { $0 = true }
            return Data(#"{"id":"receipt","state":"reading","reason_code":"accepted","github_id":42,"retry_until":"1970-01-01T00:00:01.000Z"}"#.utf8)
        }
        var env = environment(); env.beforeFileOperation = { point in if point == .markerPrivacy, failing.read() { throw IntentFileStoreError.unavailable } }
        let location = try location(), session = try session(url), route = route(session)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let done = expectation(description: "capture failed")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { done.fulfill() } }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertNil(try snapshot(location).records.first?.receiptID)
        failing.change { $0 = false }; try await coordinator.reopenExisting()
        let row = try XCTUnwrap(snapshot(location).records.first)
        XCTAssertEqual(row.receiptID, "receipt"); XCTAssertEqual(row.state, .reading); XCTAssertEqual(row.reasonCode, "accepted")
        XCTAssertEqual(row.githubID, 42); XCTAssertEqual(row.replayUntil, 1000); XCTAssertEqual(requests.read(), ["POST"])
        try await coordinator.close()
    }

    func testRejoinWaitsCompleteReceiptCaptureAndCannotReceiveRetiringUpdates() async throws {
        let proofReached = expectation(description: "complete proof held"), nextGate = expectation(description: "successor gate")
        let releaseProof = DispatchSemaphore(value: 0), successor = CoordinatorGate()
        let count = CoordinatorBox(0), gates = CoordinatorBox(0), requests = CoordinatorBox<[String]>([])
        let url = CoordinatorHTTP.register { request in requests.change { $0.append(request.httpMethod!) }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
        var env = environment()
        env.afterReceiptCompletion = {
            count.change { $0 += 1 }
            if count.read() == 1 { proofReached.fulfill(); _ = releaseProof.wait(timeout: .now() + 5) }
        }
        env.afterDispatchGate = { gates.change { $0 += 1 }; if gates.read() == 2 { nextGate.fulfill(); await successor.wait() } }
        let location = try location(), session = try session(url), route = route(session)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let first = coordinator.subscribe(routeID: route.id, source: try source()) { _ in }
        await fulfillment(of: [proofReached], timeout: 5)
        coordinator.unsubscribe(first)
        var pauses = 0
        let finished = expectation(description: "successor observed")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { pauses += 1; if pauses == 1 { finished.fulfill() } } }
        XCTAssertEqual(gates.read(), 1); XCTAssertEqual(requests.read(), ["POST"])
        releaseProof.signal()
        await fulfillment(of: [nextGate], timeout: 5)
        XCTAssertEqual(try snapshot(location).records.first?.receiptID, "receipt")
        XCTAssertEqual(pauses, 0, "retiring worker delivered an update to a later subscriber")
        await successor.release()
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(requests.read(), ["POST", "GET"])
        try await coordinator.close()
    }

    func testAcknowledgedOtherActionExpiryRevokesPassedGateWithOrWithoutRollback() async throws {
        for rollback in [false, true] {
            let clock = CoordinatorBox<Int64>(100), armed = CoordinatorBox(false), requests = CoordinatorBox(0)
            let gate = CoordinatorGate(), entered = expectation(description: "A passed gate")
            let url = CoordinatorHTTP.register { _ in requests.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
            let location = try location(), session = try session(url), route = route(session)
            let other = WalkthroughRoute(scope: session.scope, request: try WalkthroughRequest(RepoAddress("o/other")))
            let seed = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, makeKey: { try WalkthroughActionKey("other-action-key") })
            let saved = try await seed.prepare(scope: session.scope, request: other.request); try await seed.close()
            var env = environment(); env.wall = { clock.read() }; env.afterDispatchGate = { entered.fulfill(); await gate.wait() }
            env.beforeFileOperation = { point in if rollback && armed.read() && point == .finalValidation { clock.change { $0 = 100 } } }
            let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
            coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route)); coordinator.registerRoute(other, firstOpen: nil)
            let aDone = expectation(description: "A finished"), bDone = expectation(description: "B acknowledged expiry")
            _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { aDone.fulfill() } }
            await fulfillment(of: [entered], timeout: 5)
            clock.change { $0 = saved.replayUntil }; armed.change { $0 = true }
            _ = coordinator.subscribe(routeID: other.id, source: try source("o/other")) { if case .paused = $0 { bDone.fulfill() } }
            await fulfillment(of: [bDone], timeout: 5)
            XCTAssertEqual(try snapshot(location).wallHighWater, saved.replayUntil)
            await gate.release(); await fulfillment(of: [aDone], timeout: 5)
            XCTAssertEqual(requests.read(), 0, "expiry acknowledgement must revoke A even without rollback")
            try await coordinator.close()
        }
    }

    func testAdmissionWaitAndResumeCannotExtendOriginalMonotonicReplayCeiling() async throws {
        let monotonic = CoordinatorBox<Int64>(0), armed = CoordinatorBox(false), requests = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in requests.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
        var env = environment(); env.monotonic = { monotonic.read() }
        env.beforeFileOperation = { point in if point == .finalValidation && armed.read() { armed.change { $0 = false }; monotonic.change { $0 = 180_001 } } }
        let location = try location(), session = try session(url), route = route(session)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route)); armed.change { $0 = true }
        let first = expectation(description: "admission timeout"), second = expectation(description: "replay horizon refusal")
        var pauses = 0
        let subscription = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { pauses += 1; if pauses == 1 { first.fulfill() } else { second.fulfill() } } }
        await fulfillment(of: [first], timeout: 5)
        XCTAssertEqual(try snapshot(location).records.first?.phase, .prepared)
        monotonic.change { $0 = IntentSnapshot.replayWindowMilliseconds + 1 }
        coordinator.resume(subscriptionID: subscription)
        await fulfillment(of: [second], timeout: 5)
        XCTAssertEqual(requests.read(), 0, "time spent awaiting admission must not extend the action ceiling")
        try await coordinator.close()
    }

    func testConcurrentCloseWaitersJoinInFlightReopenAndCancellationCannotDiscardCleanup() async throws {
        let gate = CoordinatorGate(), reached = expectation(description: "reopen boundary held")
        var env = environment(); env.beforeReopenStore = { reached.fulfill(); await gate.wait() }
        let location = try location(), coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        let reopening = Task { try await coordinator.reopenExisting() }
        await fulfillment(of: [reached], timeout: 5)
        var completions = 0
        let entered = expectation(description: "both close callers entered"); entered.expectedFulfillmentCount = 2
        let first = Task { entered.fulfill(); try await coordinator.close(); completions += 1 }
        let second = Task { entered.fulfill(); try await coordinator.close(); completions += 1 }
        await fulfillment(of: [entered], timeout: 5)
        first.cancel()
        XCTAssertEqual(completions, 0, "close returned before the in-flight lifecycle completed")
        await gate.release()
        try await first.value; try await second.value
        do { try await reopening.value; XCTFail("reopen installed ownership after close") }
        catch { XCTAssertEqual(error as? IntentFileStoreError, .closed) }
        XCTAssertEqual(completions, 2)
        let independent = try await WalkthroughActions.openExisting(at: location)
        try await independent.close()
    }

    func testConclusiveMetadataConflictCannotPoisonAnotherActionsRecovery() async throws {
        let failing = CoordinatorBox(false)
        let url = CoordinatorHTTP.register { request in
            if request.httpMethod == "GET" { return Data(#"{"id":"known","state":"queued","github_id":43}"#.utf8) }
            failing.change { $0 = true }; return Data(#"{"id":"other_receipt","state":"reading","reason_code":"kept"}"#.utf8)
        }
        let location = try location(), session = try session(url), route = route(session)
        let seed = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, makeKey: { try WalkthroughActionKey("known-action-key") })
        let selected = try await seed.prepare(scope: session.scope, request: request)
        _ = try await seed.recordReceipt(scope: session.scope, request: request, key: selected.key,
            observation: WalkthroughReceiptObservation(receiptID: WalkthroughReceiptID("known"), origin: .receiptGET, disposition: .ready, githubID: 42))
        try await seed.close()
        var env = environment(); env.beforeFileOperation = { point in if point == .markerPrivacy && failing.read() { throw IntentFileStoreError.unavailable } }
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: nil)
        let refused = expectation(description: "known receipt conflict")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { refused.fulfill() } }
        await fulfillment(of: [refused], timeout: 5)
        let other = WalkthroughRoute(scope: session.scope, request: try WalkthroughRequest(RepoAddress("o/other")))
        coordinator.registerRoute(other, firstOpen: WalkthroughFirstOpenCommand(route: other))
        let failed = expectation(description: "other capture failed")
        _ = coordinator.subscribe(routeID: other.id, source: try source("o/other")) { if case .paused = $0 { failed.fulfill() } }
        await fulfillment(of: [failed], timeout: 5)
        failing.change { $0 = false }
        try await coordinator.reopenExisting()
        let rows = try snapshot(location).records
        XCTAssertEqual(rows.first(where: { $0.name == "r" })?.state, .ready)
        XCTAssertEqual(rows.first(where: { $0.name == "r" })?.githubID, 42)
        XCTAssertEqual(rows.first(where: { $0.name == "other" })?.receiptID, "other_receipt")
        XCTAssertEqual(rows.first(where: { $0.name == "other" })?.reasonCode, "kept")
        try await coordinator.close()
    }

    func testReadyThenStalePendingAllowsExplicitSameReceiptGetWithoutReopen() async throws {
        let requests = CoordinatorBox<[String]>([])
        let preview = #"{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"story","github_url":"https://github.com/o/r","github_id":42}"#
        let url = CoordinatorHTTP.register { request in
            requests.change { $0.append(request.httpMethod!) }
            return requests.read().count == 1 ? Data(#"{"id":"known","state":"queued"}"#.utf8)
                : Data((#"{"id":"known","state":"ready","github_id":42,"preview":"# + preview + "}").utf8)
        }
        let location = try location(), session = try session(url), route = route(session)
        let seed = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, makeKey: { try WalkthroughActionKey("known-action-key") })
        let selected = try await seed.prepare(scope: session.scope, request: request)
        _ = try await seed.recordReceipt(scope: session.scope, request: request, key: selected.key,
            observation: WalkthroughReceiptObservation(receiptID: WalkthroughReceiptID("known"), origin: .receiptGET, disposition: .ready, githubID: 42))
        try await seed.close()
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: environment())
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: nil)
        let stale = expectation(description: "pending refused"), ready = expectation(description: "same receipt resolved")
        let subscription = coordinator.subscribe(routeID: route.id, source: try source()) {
            if case .paused = $0 { stale.fulfill() }
            if case .ready(let preview) = $0 { XCTAssertTrue(preview.isWalkthrough); ready.fulfill() }
        }
        await fulfillment(of: [stale], timeout: 5)
        XCTAssertEqual(try snapshot(location).records.first?.state, .ready)
        coordinator.resume(subscriptionID: subscription)
        await fulfillment(of: [ready], timeout: 5)
        XCTAssertEqual(requests.read(), ["GET", "GET"])
        try await coordinator.close()
    }
    func testReplayCeilingWatchdogRevokesRequestAlreadyPastGate() async throws {
        let timer = CoordinatorGate(), dispatch = CoordinatorGate(), mono = CoordinatorBox<Int64>(0), requests = CoordinatorBox(0)
        let timerArmed = expectation(description: "short replay timer"), passedGate = expectation(description: "gate passed"), timerReturned = expectation(description: "watchdog cancelled worker")
        let url = CoordinatorHTTP.register { _ in requests.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
        let location = try location(), session = try session(url), route = route(session)
        let seed = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, makeKey: { try WalkthroughActionKey("known-action-key") })
        let saved = try await seed.prepare(scope: session.scope, request: request); try await seed.close()
        var env = environment(); env.wall = { saved.replayUntil - 10 }; env.monotonic = { mono.read() }
        env.sleep = { duration in
            if duration <= 10 { timerArmed.fulfill(); await timer.wait() }
            else { try await Task.sleep(for: .milliseconds(duration)) }
        }
        env.afterDispatchGate = { await withTaskCancellationHandler { passedGate.fulfill(); await dispatch.wait() } onCancel: { timerReturned.fulfill() } }
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: nil)
        let done = expectation(description: "deadline refused")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { done.fulfill() } }
        await fulfillment(of: [timerArmed, passedGate], timeout: 5)
        mono.change { $0 = 10 }; await timer.release()
        await fulfillment(of: [timerReturned], timeout: 5)
        await dispatch.release(); await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(requests.read(), 0)
        try await coordinator.close()
    }

    func testDetailSourceRetryConsumesRetainedCommandAndRefreshFailureKeepsSourceUsable() async throws {
        let previews = CoordinatorBox(0), posts = CoordinatorBox(0), gate = CoordinatorGate(), entered = expectation(description: "source retry admitted")
        let data = try JSONEncoder().encode(source())
        let url = CoordinatorHTTP.register { request in
            if request.url!.path.hasSuffix("/preview") {
                previews.change { $0 += 1 }
                if previews.read() != 2 { throw URLError(.notConnectedToInternet) }
                return data
            }
            posts.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8)
        }
        var env = environment(); env.afterDispatchGate = { entered.fulfill(); await gate.wait() }
        let location = try location(), session = try session(url), route = route(session)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let detail = DetailStore(api: APIClient(baseURL: url, session: env.urlSession), coordinator: coordinator, routeID: route.id)
        await detail.load(try RepoAddress("o/r"))
        XCTAssertNotNil(detail.error); XCTAssertTrue(try snapshot(location).records.isEmpty)
        await detail.load(try RepoAddress("o/r")); await fulfillment(of: [entered], timeout: 5)
        let done = expectation(description: "real detail paused with source")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { done.fulfill() } }
        await gate.release(); await fulfillment(of: [done], timeout: 5)
        XCTAssertTrue(detail.preparationPaused); XCTAssertNil(detail.walkthroughProgress)
        XCTAssertEqual(detail.preview?.description, "source"); XCTAssertFalse(detail.isLoading); XCTAssertNil(detail.error)
        await detail.load(try RepoAddress("o/r"))
        XCTAssertNotNil(detail.refreshError); XCTAssertNil(detail.error); XCTAssertFalse(detail.isLoading)
        XCTAssertEqual(detail.preview?.description, "source"); XCTAssertEqual(posts.read(), 1)
        detail.cancel(); try await coordinator.close()
    }
    func testCapacityRefusesNewAdmissionButExistingActionStillCapturesReceipt() async throws {
        let requests = CoordinatorBox(0), allocations = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in requests.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
        let location = try location(), session = try session(url), route = route(session)
        let seed = try IntentFileStore.initializeEmpty(at: location, now: 100); try seed.close()
        var full = IntentSnapshot(storeID: UUID(), now: 100)
        for index in 0..<128 {
            full = try full.preparing(scope: session.scope, request: WalkthroughRequest(RepoAddress(index == 0 ? "o/r" : "o/r\(index)")),
                                      key: WalkthroughActionKey(String(format: "%016d", index)), now: 100)
        }
        let bytes = try IntentSnapshotCodec.encode(full), checked = try IntentSnapshotCodec.decode(bytes)
        let marker = IntentTransactionMarker(schema: 1, storeID: checked.storeID, transactionID: UUID().uuidString, sequence: checked.sequence, checksum: checked.checksum!, phase: .committed)
        for (name, data) in [("snapshot.json", bytes), ("transaction.json", try marker.encoded())] {
            var url = location.storeURL.appendingPathComponent(name); try data.write(to: url)
            var resources = URLResourceValues(); resources.isExcludedFromBackup = true; try url.setResourceValues(resources)
        }
        var env = environment(); let key = key; env.makeKey = { allocations.change { $0 += 1 }; return key }
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
        coordinator.installSession(session)
        let missing = WalkthroughRoute(scope: session.scope, request: try WalkthroughRequest(RepoAddress("o/other")))
        coordinator.registerRoute(missing, firstOpen: WalkthroughFirstOpenCommand(route: missing))
        let refused = expectation(description: "capacity refusal")
        _ = coordinator.subscribe(routeID: missing.id, source: try source("o/other")) { if case .paused = $0 { refused.fulfill() } }
        await fulfillment(of: [refused], timeout: 5)
        XCTAssertEqual(requests.read(), 0)
        let allocatedBeforeExisting = allocations.read()
        coordinator.registerRoute(route, firstOpen: nil)
        let accepted = expectation(description: "existing selection at capacity")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { accepted.fulfill() } }
        await fulfillment(of: [accepted], timeout: 5)
        XCTAssertEqual(allocations.read(), allocatedBeforeExisting); XCTAssertEqual(requests.read(), 1)
        XCTAssertEqual(try snapshot(location).records.count, 128); XCTAssertEqual(try snapshot(location).records[0].receiptID, "receipt")
        try await coordinator.close()
    }

    func testIndependentSubscribersAndTokenRetirementPreventOverlappingRequests() async throws {
        let tokenGate = CoordinatorGate(), tokenEntered = expectation(description: "token refresh entered")
        let calls = CoordinatorBox(0), cancelled = CoordinatorBox(false), requests = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in requests.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
        let session = try session(url) {
            calls.change { $0 += 1 }
            if calls.read() == 1 {
                await withTaskCancellationHandler { tokenEntered.fulfill(); await tokenGate.wait() } onCancel: { cancelled.change { $0 = true } }
            }
            return "fixture.token"
        }
        let location = try location(), route = route(session)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let first = coordinator.subscribe(routeID: route.id, source: try source()) { _ in }
        let second = coordinator.subscribe(routeID: route.id, source: try source()) { _ in }
        await fulfillment(of: [tokenEntered], timeout: 5)
        coordinator.unsubscribe(first); XCTAssertFalse(cancelled.read())
        coordinator.unsubscribe(second); XCTAssertTrue(cancelled.read())
        let done = expectation(description: "successor owns dispatch")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { done.fulfill() } }
        XCTAssertEqual(calls.read(), 1); XCTAssertEqual(requests.read(), 0)
        await tokenGate.release(); await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(calls.read(), 2); XCTAssertEqual(requests.read(), 1)
        try await coordinator.close()
    }
    func testMalformedMetadataCapturesDurableIdentityAndRestartResolvesOnlyByGet() async throws {
        let requests = CoordinatorBox<[String]>([])
        let url = CoordinatorHTTP.register { request in
            requests.change { $0.append(request.httpMethod!) }
            return request.httpMethod == "POST" ? Data(#"{"id":"receipt","state":"ready","github_id":"malformed"}"#.utf8)
                : Data(#"{"id":"receipt","state":"reading","github_id":42}"#.utf8)
        }
        let location = try location(), session = try session(url), route = route(session)
        let first = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        first.installSession(session); first.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let captured = expectation(description: "identity quarantined")
        _ = first.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { captured.fulfill() } }
        await fulfillment(of: [captured], timeout: 5)
        XCTAssertEqual(try snapshot(location).records.first?.state, .unknown)
        XCTAssertEqual(try snapshot(location).records.first?.receiptID, "receipt")
        try await first.close()
        let reopened = try await WalkthroughCoordinator.openExisting(at: location, environment: environment())
        reopened.installSession(session); reopened.registerRoute(route, firstOpen: nil)
        let resolved = expectation(description: "same receipt resolved")
        _ = reopened.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { resolved.fulfill() } }
        await fulfillment(of: [resolved], timeout: 5)
        XCTAssertEqual(try snapshot(location).records.first?.state, .reading)
        XCTAssertEqual(requests.read(), ["POST", "GET"])
        try await reopened.close()
    }

    func testHighWaterAdvanceShortensWaitingActionsReplayWatchdog() async throws {
        let clock = CoordinatorBox<Int64>(100), mono = CoordinatorBox<Int64>(0), requests = CoordinatorBox(0)
        let dispatch = CoordinatorGate(), timer = CoordinatorGate()
        let passed = expectation(description: "A passed gate"), shortTimer = expectation(description: "shortened A timer"), cancelled = expectation(description: "shortened deadline cancelled A")
        let url = CoordinatorHTTP.register { _ in requests.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
        let location = try location(), session = try session(url), route = route(session)
        let other = WalkthroughRoute(scope: session.scope, request: try WalkthroughRequest(RepoAddress("o/other")))
        let seed = try await WalkthroughActions.initializeEmpty(at: location, clock: { 99 }, makeKey: { try WalkthroughActionKey("earlier-action-key") })
        let earlier = try await seed.prepare(scope: session.scope, request: other.request); try await seed.close()
        var env = environment(); env.wall = { clock.read() }; env.monotonic = { mono.read() }
        env.afterDispatchGate = { await withTaskCancellationHandler { passed.fulfill(); await dispatch.wait() } onCancel: { cancelled.fulfill() } }
        env.sleep = { delay in
            if delay == 1 { shortTimer.fulfill(); await timer.wait() }
            else { try await Task.sleep(for: .milliseconds(delay)) }
        }
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route)); coordinator.registerRoute(other, firstOpen: nil)
        let done = expectation(description: "A stopped"), expired = expectation(description: "B expired")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { done.fulfill() } }
        await fulfillment(of: [passed], timeout: 5)
        clock.change { $0 = earlier.replayUntil }
        _ = coordinator.subscribe(routeID: other.id, source: try source("o/other")) { if case .paused = $0 { expired.fulfill() } }
        await fulfillment(of: [expired, shortTimer], timeout: 2)
        mono.change { $0 = 1 }; await timer.release()
        await fulfillment(of: [cancelled], timeout: 2)
        await dispatch.release(); await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(requests.read(), 0)
        try await coordinator.close()
    }


    func testReadyCallbackRevocationFencesEveryLaterRecipient() async throws {
        for revocation in ["signout", "sameEpochOwner", "source"] {
            let preview = #"{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"story","github_url":"https://github.com/o/r","github_id":42}"#
            let url = CoordinatorHTTP.register { _ in Data((#"{"id":"receipt","state":"ready","github_id":42,"preview":"# + preview + "}").utf8) }
            let location = try location(), session = try session(url), route = route(session), invalidSource = try source("o/other")
            let replacement = try WalkthroughResolverSession(owner: .account(instance: "instance", userID: "another"), sessionID: session.sessionID,
                endpoint: session.endpoint, deployment: "d", realm: "r", epoch: session.epoch, token: { "fixture.token" })
            let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
            coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let delivered = expectation(description: "one ready callback revokes eligibility")
            var readyCount = 0
            let tokens = CoordinatorBox<[UUID]>([])
            for _ in 0..<2 {
                let token = coordinator.subscribe(routeID: route.id, source: try source()) { update in
                    if case .ready = update {
                        readyCount += 1
                        if readyCount == 1 {
                            if revocation == "source" { for token in tokens.read() { coordinator.updateSource(subscriptionID: token, source: invalidSource) } }
                            else { coordinator.installSession(revocation == "signout" ? nil : replacement) }
                            delivered.fulfill()
                        }
                    }
                }
                tokens.change { $0.append(token) }
            }
            await fulfillment(of: [delivered], timeout: 5)
            XCTAssertEqual(readyCount, 1, "a later recipient received ready after synchronous \(revocation)")
            XCTAssertEqual(try snapshot(location).records.first?.state, .ready)
            try await coordinator.close()
        }
    }
    func testExhaustedCaptureQuarantinesPendingFactWithoutBlockingHealthyNoOpAction() async throws {
        let primaryRequests = CoordinatorBox(0), healthyRequests = CoordinatorBox(0)
        let primaryPreview = #"{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"story","github_url":"https://github.com/o/r","github_id":42}"#
        let healthyPreview = primaryPreview.replacingOccurrences(of: "o/r", with: "o/other").replacingOccurrences(of: #""name":"r""#, with: #""name":"other""#)
        let url = CoordinatorHTTP.register { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url!.path.hasSuffix("/known") {
                primaryRequests.change { $0 += 1 }
                if primaryRequests.read() == 1 {
                    return Data(#"{"id":"known","state":"ready","github_id":42,"reason_code":"new-fact","retry_until":"1970-01-01T00:00:01.000Z","preview":false}"#.utf8)
                }
                // This exact old-row no-op must never replace the unacknowledged shorter deadline.
                return Data((#"{"id":"known","state":"ready","github_id":42,"preview":"# + primaryPreview + "}").utf8)
            }
            healthyRequests.change { $0 += 1 }
            return Data((#"{"id":"healthy","state":"ready","github_id":42,"preview":"# + healthyPreview + "}").utf8)
        }
        let location = try location(), session = try session(url), route = route(session)
        let other = WalkthroughRoute(scope: session.scope, request: try WalkthroughRequest(RepoAddress("o/other")))
        let files = try IntentFileStore.initializeEmpty(at: location, now: 100); try files.close()
        var exhausted = try IntentSnapshot(storeID: UUID(), now: 100)
            .preparing(scope: session.scope, request: request, key: key, now: 100)
            .preparing(scope: session.scope, request: other.request, key: WalkthroughActionKey("healthy-action-key"), now: 100)
        for index in exhausted.records.indices {
            exhausted.records[index].phase = .terminal; exhausted.records[index].state = .ready
            exhausted.records[index].receiptID = index == 0 ? "known" : "healthy"
            exhausted.records[index].githubID = 42
        }
        exhausted.sequence = .max
        let original = try IntentSnapshotCodec.encode(exhausted), checked = try IntentSnapshotCodec.decode(original)
        let marker = try IntentTransactionMarker(schema: 1, storeID: checked.storeID, transactionID: UUID().uuidString, sequence: checked.sequence, checksum: checked.checksum!, phase: .committed).encoded()
        for (name, data) in [("snapshot.json", original), ("transaction.json", marker)] {
            var url = location.storeURL.appendingPathComponent(name); try data.write(to: url)
            var resources = URLResourceValues(); resources.isExcludedFromBackup = true; try url.setResourceValues(resources)
        }
        var env = environment(); env.makeKey = { XCTFail("receipt recovery allocated a key"); throw WalkthroughIntentError.capacity }
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
        coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: nil); coordinator.registerRoute(other, firstOpen: nil)
        let refused = expectation(description: "changed capture refused"), resumed = expectation(description: "resume stays quarantined")
        let afterReopen = expectation(description: "quarantine survives reopen")
        var completions = 0, readyCount = 0
        let primary = coordinator.subscribe(routeID: route.id, source: try source()) { update in
            if case .preparing = update { return }
            if case .ready = update { readyCount += 1 }
            completions += 1
            if completions == 1 { refused.fulfill() }
            else if completions == 2 { resumed.fulfill() }
            else if completions == 3 { afterReopen.fulfill() }
        }
        await fulfillment(of: [refused], timeout: 5)
        coordinator.resume(subscriptionID: primary)
        await fulfillment(of: [resumed], timeout: 5)
        XCTAssertEqual(primaryRequests.read(), 1); XCTAssertEqual(readyCount, 0)
        let healthy = expectation(description: "other exact-no-op action stays available")
        let healthyAgain = expectation(description: "other action available after reopen")
        var healthyCompletions = 0
        let secondary = coordinator.subscribe(routeID: other.id, source: try source("o/other")) {
            if case .ready = $0 { healthyCompletions += 1; if healthyCompletions == 1 { healthy.fulfill() } else { healthyAgain.fulfill() } }
        }
        await fulfillment(of: [healthy], timeout: 5)
        try await coordinator.reopenExisting()
        coordinator.resume(subscriptionID: primary); coordinator.resume(subscriptionID: secondary)
        await fulfillment(of: [afterReopen, healthyAgain], timeout: 5)
        XCTAssertEqual(primaryRequests.read(), 1); XCTAssertEqual(readyCount, 0); XCTAssertEqual(healthyRequests.read(), 2)
        XCTAssertEqual(try Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json")), original)
        XCTAssertEqual(try Data(contentsOf: location.storeURL.appendingPathComponent("transaction.json")), marker)
        try await coordinator.close()
    }

}
