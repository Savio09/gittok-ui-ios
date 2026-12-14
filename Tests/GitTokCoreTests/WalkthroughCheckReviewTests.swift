import Foundation
import Observation
import XCTest
@testable import GitTokCore

extension WalkthroughSuccessorTests {
    func testReplacingCheckRevokesOnlyTheOldStillCurrentRoutesAvailability() async throws {
        for oldCurrent in [true, false] {
            let f = try await seed(), body = try checkBody()
            CheckHTTP.handler.change { $0 = { _ in body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env)
            let address = try RepoAddress("owner/project"), route = c.owner.restoreProject(address)
            let other = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: route)
            other.setWalkthroughActive(true); await other.load(address)
            for _ in 0..<100 where other.checkSelection == nil { try await Task.sleep(for: .milliseconds(5)) }
            c.detail.checkNewWalkthrough()
            for _ in 0..<100 where c.detail.newWalkthroughAvailability != .eligible { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(c.detail.newWalkthroughAvailability, .eligible)
            if !oldCurrent { c.detail.setWalkthroughActive(false) }
            XCTAssertTrue(other.canCheckNewWalkthrough); other.checkNewWalkthrough()
            XCTAssertEqual(c.detail.newWalkthroughAvailability, oldCurrent ? .expired : nil,
                "Replacing the one selection-owned result must revoke its old live label without stale-route callbacks")
            for _ in 0..<100 where other.newWalkthroughAvailability != .eligible { try await Task.sleep(for: .milliseconds(5)) }
            XCTAssertEqual(other.newWalkthroughAvailability, .eligible); XCTAssertEqual(f.keys.read(), 1)
            try await c.owner.close()
        }
    }
    func testAdviceCurrentTipRejectsAvailabilityAfterStoreOnlyChildAdvance() async throws {
        let f = try await seed(), body = try checkBody(), complete = expectation(description: "old complete advice held")
        let release = DispatchSemaphore(value: 0); defer { release.signal() }
        CheckHTTP.handler.change { $0 = { _ in body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        env.afterAdviceCompletion = { complete.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success) }
        let c = try await composeCheck(f, env: env), old = c.detail.checkSelection
        c.detail.checkNewWalkthrough(); await fulfillment(of: [complete], timeout: 2)
        let verified = try await advice(f), acknowledged = try await f.owner.recordAdvice(verified)
        let child = try await f.owner.prepareSuccessor(acknowledged)
        XCTAssertEqual(c.detail.checkSelection, old, "No peer read/cancellation may mask the captured current-tip fence")
        release.signal()
        for _ in 0..<100 where !c.detail.canCheckNewWalkthrough { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotEqual(c.detail.newWalkthroughAvailability, .eligible)
        XCTAssertNotEqual(c.detail.newWalkthroughAvailability, .refused)
        XCTAssertEqual(c.detail.checkSelection, old, "Historical capture is not a selection publication")
        let rows = try snapshot(f).records
        XCTAssertEqual(rows[0].state, .failed); XCTAssertFalse(rows[0].current)
        XCTAssertEqual(rows.last?.key, child.saved.key.rawValue); XCTAssertEqual(f.keys.read(), 2)
        try await c.owner.close()
    }
}

extension WalkthroughSuccessorTests {
    func testOwnerObservationCannotReplaceCheckBeforePhysicalTaskReservation() async throws {
        let f = try await seed(), body = try checkBody(), calls = CoordinatorBox(0)
        CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env)
        let callbackCanStart = CoordinatorBox<Bool?>(nil)
        withObservationTracking {
            _ = c.detail.canCheckNewWalkthrough
        } onChange: {
            MainActor.assumeIsolated {
                guard callbackCanStart.read() == nil else { return }
                callbackCanStart.change { $0 = c.detail.canCheckNewWalkthrough }
                if c.detail.canCheckNewWalkthrough { c.detail.checkNewWalkthrough() }
            }
        }
        c.detail.checkNewWalkthrough()
        XCTAssertEqual(callbackCanStart.read(), false, "Actual owner observation must see the physical Check already reserved")
        for _ in 0..<100 where c.detail.newWalkthroughAvailability != .eligible { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(c.detail.newWalkthroughAvailability, .eligible)
        XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 1)
        try await c.owner.close()
    }

    func testOwnerObservationReplacementSurvivesOldCheckExpiryCleanup() async throws {
        let f = try await seed(), body = try checkBody(), calls = CoordinatorBox(0), expiry = CoordinatorGate()
        let expiryEntered = expectation(description: "first offer expiry scheduled")
        let expiryCount = CoordinatorBox(0)
        CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        env.sleep = { milliseconds in
            if milliseconds <= 30_000 {
                var first = false
                expiryCount.change { value in value += 1; first = value == 1 }
                if first { expiryEntered.fulfill(); await expiry.wait(); return }
            }
            try await Task.sleep(for: .milliseconds(milliseconds))
        }
        let c = try await composeCheck(f, env: env)
        c.detail.checkNewWalkthrough(); await fulfillment(of: [expiryEntered], timeout: 2)
        for _ in 0..<100 where !c.detail.canCheckNewWalkthrough { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(c.detail.newWalkthroughAvailability, .eligible)
        let replaced = CoordinatorBox(false)
        withObservationTracking {
            _ = c.detail.canCheckNewWalkthrough
        } onChange: {
            MainActor.assumeIsolated {
                guard !replaced.read() else { return }
                if c.detail.canCheckNewWalkthrough {
                    replaced.change { $0 = true }; c.detail.checkNewWalkthrough()
                }
            }
        }
        await expiry.release()
        for _ in 0..<100 where calls.read() < 2 || c.detail.newWalkthroughAvailability == .checking { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(replaced.read(), "Expiry must exercise the real owner's synchronous observation callback")
        XCTAssertEqual(calls.read(), 2, "Old expiry cleanup cannot erase the replacement slot")
        XCTAssertEqual(c.detail.newWalkthroughAvailability, .eligible)
        XCTAssertEqual(f.keys.read(), 1)
        try await c.owner.close()
    }
}
