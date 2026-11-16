import Foundation
import XCTest
@testable import GitTokCore

extension WalkthroughSuccessorTests {
    func testReviewArithmeticRefusalDoesNotRetryOccupiedReadIndefinitely() async throws {
        let f = try await seed(.failed), reads = CoordinatorBox(0), calls = CoordinatorBox(0)
        let receiptHeld = expectation(description: "A completion held")
        let receiptRelease = DispatchSemaphore(value: 0), readRelease = CoordinatorGate()
        defer { receiptRelease.signal() }
        CoordinatorHTTP.lock.withLock { CoordinatorHTTP.handlers[endpoint.host!] = { _ in
            calls.change { $0 += 1 }
            return Data(#"{"id":"00000000000000000000000000000007","state":"failed","github_id":42}"#.utf8)
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CoordinatorHTTP.self]
        let urlSession = URLSession(configuration: config)
        defer { urlSession.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: urlSession)
        env.afterReceiptCompletion = { receiptHeld.fulfill(); XCTAssertEqual(receiptRelease.wait(timeout: .now() + 15), .success) }
        env.afterSelectionRead = { _ in
            var count = 0; reads.change { $0 += 1; count = $0 }
            if count >= 3 { await readRelease.wait() }
        }
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner)
        func context(_ id: String) throws -> WalkthroughResolverSession {
            try WalkthroughResolverSession(owner: .account(instance: "fixture", userID: "owner"), sessionID: id,
                endpoint: WalkthroughEndpoint(configuredBaseURL: endpoint), deployment: "d", realm: "r", token: { "fixture.token" })
        }
        func source(_ id: Int) throws -> RepoPreview {
            try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"owner/project\",\"owner\":\"owner\",\"name\":\"project\",\"slug\":\"owner/project\",\"kind\":\"other\",\"description\":\"source\",\"github_url\":\"https://github.com/owner/project\",\"github_id\":\(id)}".utf8))
        }
        let s1 = try context("s1"); coordinator.installSession(s1)
        let route = WalkthroughRoute(scope: s1.scope, request: request); coordinator.registerRoute(route, firstOpen: nil)
        _ = coordinator.subscribe(routeID: route.id, source: try source(42)) { _ in }
        await fulfillment(of: [receiptHeld], timeout: 2)
        let old = try await f.owner.readCurrent(scope: s1.scope, request: request)
        _ = try await f.owner.recordReceipt(scope: s1.scope, request: request, key: XCTUnwrap(old).key,
            observation: WalkthroughReceiptObservation(receiptID: receipt, origin: .receiptGET,
                disposition: .failed, retryUntil: .min, githubID: 42))
        _ = coordinator.subscribe(routeID: route.id, source: try source(42)) { _ in }
        for _ in 0..<100 where reads.read() < 3 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(reads.read(), 2, "One arithmetic-refused occupied read must not automatically retry forever")
        XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 1)
        coordinator.installSession(nil)
        await readRelease.release()
        receiptRelease.signal()
        try await coordinator.close()
    }
}
