import Foundation
import Observation
import XCTest
@testable import GitTokCore

extension WalkthroughSuccessorTests {
    func testCreateRequiresSeparateConfirmationAndHandsActiveMismatchToExactChild() async throws {
        let f = try await seed(), calls = CoordinatorBox<[String]>([])
        let advice = try checkBody(), ready = resumeReady()
        CheckHTTP.handler.change { $0 = { request in
            let path = request.url!.lastPathComponent
            calls.change { $0.append(request.httpMethod! + " " + path) }
            return path == "successor-advice" ? advice : ready
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env)
        XCTAssertTrue(c.detail.walkthroughIdentityMismatch)
        XCTAssertNil(c.detail.beginCreateConfirmation(), "a label or source alone is not a verified offer")
        c.detail.checkNewWalkthrough()
        try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
        let before = try bytes(f), oldAction = c.detail.checkSelection
        let cancelled = try XCTUnwrap(c.detail.beginCreateConfirmation())
        XCTAssertEqual(cancelled.repository, "owner/project")
        c.detail.cancelCreateConfirmation(cancelled)
        c.detail.confirmNewWalkthrough(cancelled)
        XCTAssertEqual(try bytes(f), before); XCTAssertEqual(f.keys.read(), 1)
        XCTAssertEqual(calls.read(), ["POST successor-advice"])
        let confirmed = try XCTUnwrap(c.detail.beginCreateConfirmation())
        c.detail.confirmNewWalkthrough(confirmed)
        c.detail.confirmNewWalkthrough(confirmed)
        try await waitForResume { c.detail.preview?.isWalkthrough == true }
        XCTAssertFalse(c.detail.walkthroughIdentityMismatch)
        XCTAssertNotEqual(c.detail.checkSelection, oldAction)
        XCTAssertEqual(c.detail.checkSelection?.request.successor?.expectedGitHubID, 43)
        XCTAssertEqual(f.keys.read(), 2); XCTAssertEqual(try snapshot(f).records.count, 2)
        XCTAssertEqual(calls.read(), ["POST successor-advice", "POST walkthrough"])
        XCTAssertEqual(c.detail.preview?.githubId, 43)
        try await c.owner.close()
    }
}

extension WalkthroughSuccessorTests {
    func testCreateOldConfirmationRefusesRefreshABAAndOriginalOfferExpiry() async throws {
        for change in ["identical", "ABA", "expiry"] {
            let f = try await seed(), calls = CoordinatorBox(0), body = try checkBody(), source = CoordinatorBox(try checkSource(43))
            CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env, sourceAPI: ResumeSourceAPI(value: source))
            c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
            let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation()), before = try bytes(f)
            if change == "expiry" { f.monotonic.change { $0 += 30_000 } }
            else {
                if change == "ABA" { source.change { $0 = try! checkSource(44) }; await c.detail.load(try RepoAddress("owner/project")) }
                source.change { $0 = try! checkSource(43) }; await c.detail.load(try RepoAddress("owner/project"))
            }
            c.detail.confirmNewWalkthrough(confirmation)
            XCTAssertEqual(try bytes(f), before); XCTAssertEqual(f.keys.read(), 1); XCTAssertEqual(calls.read(), 1)
            XCTAssertFalse(c.detail.isCreatingNewWalkthrough); XCTAssertNil(c.detail.beginCreateConfirmation())
            try await c.owner.close()
        }
    }

    func testCreateActiveProjectionRejectsReentrantOrdinaryResume() async throws {
        let f = try await seed(), calls = CoordinatorBox(0), reentered = CoordinatorBox(0)
        let advice = try checkBody(), ready = resumeReady()
        CheckHTTP.handler.change { $0 = { request in
            calls.change { $0 += 1 }; return request.url!.lastPathComponent == "successor-advice" ? advice : ready
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env)
        c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
        let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation())
        withObservationTracking { _ = c.detail.walkthroughMessage } onChange: {
            MainActor.assumeIsolated {
                // Selection first clears A's explanation; the next changed message follows B's mismatch projection.
                withObservationTracking { _ = c.detail.walkthroughMessage } onChange: {
                    MainActor.assumeIsolated {
                        XCTAssertFalse(c.detail.walkthroughIdentityMismatch)
                        XCTAssertEqual(c.detail.checkSelection?.request.version, 2)
                        reentered.change { $0 += 1 }; c.detail.resumeWalkthrough()
                    }
                }
            }
        }
        c.detail.confirmNewWalkthrough(confirmation)
        try await waitForResume { c.detail.preview?.isWalkthrough == true }
        XCTAssertEqual(reentered.read(), 1); XCTAssertEqual(calls.read(), 2); XCTAssertEqual(f.keys.read(), 2)
        XCTAssertEqual(c.detail.checkSelection?.request.version, 2); XCTAssertFalse(c.detail.walkthroughIdentityMismatch)
        try await c.owner.close()
    }

    func testCreateLateCancelledCommitCoalescesOrdinaryArrivalsWithoutDemand() async throws {
        let armed = CoordinatorBox(false), committed = expectation(description: "child committed before acknowledgment")
        let release = DispatchSemaphore(value: 0), calls = CoordinatorBox(0), tokens = CoordinatorBox(0), reads = CoordinatorBox(0)
        defer { release.signal() }
        let hook: @Sendable (IntentFileOperation) throws -> Void = { step in
            if step == .finalValidation, armed.read() {
                armed.change { $0 = false }; committed.fulfill()
                guard release.wait(timeout: .now() + 10) == .success else { throw IntentFileStoreError.unavailable }
            }
        }
        let f = try await seed(hook: hook), body = try checkBody()
        CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, beforeFileOperation: hook, urlSession: session)
        env.afterSelectionRead = { _ in reads.change { $0 += 1 } }
        let c = try await composeCheck(f, env: env, token: { tokens.change { $0 += 1 }; return "fixture.token" })
        c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
        let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation()), beforeReads = reads.read()
        armed.change { $0 = true }; c.detail.confirmNewWalkthrough(confirmation)
        await fulfillment(of: [committed], timeout: 3)
        XCTAssertEqual(try snapshot(f).records.last?.requestVersion, 2)
        let address = try RepoAddress("owner/project")
        var peers: [DetailStore] = []
        for _ in 0..<3 {
            let peer = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: c.owner.restoreProject(address))
            peer.setWalkthroughActive(true); await peer.load(address); peers.append(peer)
        }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(reads.read(), beforeReads, "no worker is needed to retain a creation-time observation request")
        c.detail.setWalkthroughActive(false); release.signal()
        try await waitForResume { peers.allSatisfy { $0.checkSelection?.request.version == 2 } && !c.detail.isCreatingNewWalkthrough }
        XCTAssertEqual(reads.read(), beforeReads + 1, "ordinary arrivals share one current-row read after physical retirement")
        XCTAssertEqual(calls.read(), 1); XCTAssertEqual(tokens.read(), 1); XCTAssertEqual(f.keys.read(), 2)
        XCTAssertTrue(peers.allSatisfy { $0.preview?.isWalkthrough == false })
        XCTAssertTrue(peers.allSatisfy(\.preparationPaused), "observing saved B must leave an explicit Resume affordance")
        try await c.owner.close()
    }
}

extension WalkthroughSuccessorTests {
    func testCreateWaitsForOldPhysicalCaptureWithoutLendingExpiredOrCancelledDemand() async throws {
        for mode in ["submit", "expiry", "cancel"] {
            let f = try await seed(.failed), requests = CoordinatorBox<[String]>([]), source = CoordinatorBox(try checkSource(42))
            let held = expectation(description: "A complete receipt held"), release = DispatchSemaphore(value: 0), completions = CoordinatorBox(0)
            defer { release.signal() }
            let advice = try checkBody(), ready = resumeReady()
            CheckHTTP.handler.change { $0 = { request in
                requests.change { $0.append(request.httpMethod! + " " + request.url!.lastPathComponent) }
                if request.httpMethod == "GET" { return Data(#"{"id":"00000000000000000000000000000007","state":"failed","github_id":42}"#.utf8) }
                return request.url!.lastPathComponent == "successor-advice" ? advice : ready
            } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            env.afterReceiptCompletion = {
                var first = false; completions.change { $0 += 1; first = $0 == 1 }
                if first { held.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 10), .success) }
            }
            let c = try await composeCheck(f, env: env, sourceID: 42, sourceAPI: ResumeSourceAPI(value: source))
            await fulfillment(of: [held], timeout: 2)
            source.change { $0 = try! checkSource(43) }; await c.detail.load(try RepoAddress("owner/project"))
            c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
            let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation())
            c.detail.confirmNewWalkthrough(confirmation)
            try await waitForResume { c.detail.checkSelection?.request.version == 2 && !c.detail.isCreatingNewWalkthrough }
            let peer = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: c.owner.restoreProject(try RepoAddress("owner/project")))
            peer.setWalkthroughActive(true); await peer.load(try RepoAddress("owner/project"))
            try await waitForResume { peer.checkSelection?.request.version == 2 }
            XCTAssertEqual(requests.read().count, 2, "B cannot dispatch while A physically owns the receipt slot")
            if mode == "expiry" { f.monotonic.change { $0 += 30_000 } }
            if mode == "cancel" { c.detail.setWalkthroughActive(false) }
            release.signal()
            if mode == "submit" { try await waitForResume { c.detail.preview?.isWalkthrough == true } }
            else { try await c.owner.close() }
            XCTAssertEqual(requests.read().filter { $0 == "POST walkthrough" }.count, mode == "submit" ? 1 : 0)
            XCTAssertEqual(f.keys.read(), 2); XCTAssertEqual(try snapshot(f).records.last?.requestVersion, 2)
            XCTAssertEqual(try snapshot(f).records[0].state, .failed); XCTAssertFalse(try snapshot(f).records[0].current)
            if mode == "submit" { try await c.owner.close() }
        }
    }

    func testCreateOriginalCheckDeadlineCancelsActorQueuedTransactionBeforeKeyAllocation() async throws {
        for expired in [false, true] {
            let original = try await seed(); try await original.owner.close()
            let blockClock = CoordinatorBox(false), clockEntered = expectation(description: "real actor occupied by no-op advice capture")
            let clockRelease = DispatchSemaphore(value: 0), tokenGate = CoordinatorGate(), expiryGate = CoordinatorGate()
            defer { clockRelease.signal() }
            let tokenEntered = expectation(description: "Check token held"), timers = expectation(description: "original offer and transferred expiry timers")
            timers.expectedFulfillmentCount = 2
            let actions = try await WalkthroughActions.openExisting(at: original.location, clock: {
                if blockClock.read() {
                    blockClock.change { $0 = false }; clockEntered.fulfill()
                    guard clockRelease.wait(timeout: .now() + 10) == .success else { throw IntentFileStoreError.unavailable }
                }
                return original.wall.read()
            }, monotonic: { original.monotonic.read() }, makeKey: {
                var key = 0; original.keys.change { $0 += 1; key = $0 }
                return try WalkthroughActionKey(String(format: "%016d", key))
            })
            let f = Fixture(owner: actions, location: original.location, wall: original.wall, monotonic: original.monotonic, keys: original.keys)
            let calls = CoordinatorBox(0), tokenCalls = CoordinatorBox(0), body = try checkBody(), ready = resumeReady()
            CheckHTTP.handler.change { $0 = { request in
                calls.change { $0 += 1 }; return request.url!.lastPathComponent == "successor-advice" ? body : ready
            } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            env.sleep = { delay in
                if delay <= 5_000 { timers.fulfill(); await expiryGate.wait(); try Task.checkCancellation() }
                else { try await Task.sleep(for: .milliseconds(delay)) }
            }
            let c = try await composeCheck(f, env: env, token: {
                var first = false; tokenCalls.change { $0 += 1; first = $0 == 1 }
                if first { tokenEntered.fulfill(); await tokenGate.wait() }
                return "fixture.token"
            })
            c.detail.checkNewWalkthrough(); await fulfillment(of: [tokenEntered], timeout: 2)
            f.monotonic.change { $0 = 175_100 }; await tokenGate.release()
            try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
            let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation())
            let equivalent = try await advice(f) // Real verified response; its repeated capture is a storage no-op.
            blockClock.change { $0 = true }
            let occupied = Task { try await f.owner.recordAdvice(equivalent) }
            await fulfillment(of: [clockEntered], timeout: 2)
            c.detail.confirmNewWalkthrough(confirmation)
            await fulfillment(of: [timers], timeout: 2)
            if expired {
                f.monotonic.change { $0 = 180_101 } // Past Check.deadline, still well inside dispatch+30s.
                await expiryGate.release()
                for _ in 0..<20 { await Task.yield() }
            }
            clockRelease.signal(); _ = try await occupied.value
            if expired { try await waitForResume { !c.detail.isCreatingNewWalkthrough } }
            else { try await waitForResume { c.detail.preview?.isWalkthrough == true } }
            await expiryGate.release()
            XCTAssertEqual(f.keys.read(), expired ? 1 : 2)
            XCTAssertEqual(try snapshot(f).records.count, expired ? 1 : 2)
            XCTAssertEqual(calls.read(), expired ? 1 : 2)
            try await c.owner.close()
        }
    }
}

extension WalkthroughSuccessorTests {
    func testCreateAlreadyCurrentIsObservationOnlyAndRecoveryNeedsFreshResume() async throws {
        let f = try await seed(), calls = CoordinatorBox(0), source = CoordinatorBox(try checkSource(43)), failure = CoordinatorBox<APIError?>(nil)
        let adviceBody = try checkBody(), ready = resumeReady()
        CheckHTTP.handler.change { $0 = { request in
            calls.change { $0 += 1 }; return request.url!.lastPathComponent == "successor-advice" ? adviceBody : ready
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env, sourceAPI: ResumeSourceAPI(value: source, failure: failure)), address = try RepoAddress("owner/project")
        failure.change { $0 = .http(404, "missing") }; await c.detail.load(address)
        failure.change { $0 = nil }; await c.detail.load(address)
        c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
        let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation())
        let verified = try await advice(f), captured = try await f.owner.recordAdvice(verified)
        let existing = try await f.owner.prepareSuccessor(captured), committed = try bytes(f)
        c.detail.confirmNewWalkthrough(confirmation)
        try await waitForResume { !c.detail.isCreatingNewWalkthrough && c.detail.checkSelection == existing.selection.action }
        XCTAssertEqual(try bytes(f), committed); XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 2)
        XCTAssertTrue(c.detail.sourceRecoveryRequiresResume); XCTAssertFalse(c.detail.preview!.isWalkthrough)
        c.detail.resumeWalkthrough()
        try await waitForResume { c.detail.preview?.isWalkthrough == true }
        XCTAssertFalse(c.detail.sourceRecoveryRequiresResume); XCTAssertEqual(calls.read(), 2)
        XCTAssertEqual(c.detail.checkSelection?.key, existing.saved.key); XCTAssertEqual(f.keys.read(), 2)
        try await c.owner.close()
    }

    func testCreateRecoveryObserversCannotClearLatchAfterCommandCancellation() async throws {
        for point in ["none", "route", "latch"] {
            let f = try await seed(), calls = CoordinatorBox(0), source = CoordinatorBox(try checkSource(43)), failure = CoordinatorBox<APIError?>(nil)
            let advice = try checkBody(), ready = resumeReady()
            CheckHTTP.handler.change { $0 = { request in
                calls.change { $0 += 1 }; return request.url!.lastPathComponent == "successor-advice" ? advice : ready
            } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env, sourceAPI: ResumeSourceAPI(value: source, failure: failure)), address = try RepoAddress("owner/project")
            failure.change { $0 = .http(404, "missing") }; await c.detail.load(address)
            failure.change { $0 = nil }; await c.detail.load(address)
            c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
            XCTAssertTrue(c.detail.sourceRecoveryRequiresResume)
            let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation()), cancelled = CoordinatorBox(false)
            if point == "route" {
                withObservationTracking { _ = c.detail.recoveryRequired } onChange: {
                    MainActor.assumeIsolated {
                        withObservationTracking { _ = c.detail.recoveryRequired } onChange: {
                            MainActor.assumeIsolated { cancelled.change { $0 = true }; c.detail.setWalkthroughActive(false) }
                        }
                    }
                }
            } else if point == "latch" {
                withObservationTracking { _ = c.detail.sourceRecoveryRequiresResume } onChange: {
                    MainActor.assumeIsolated { cancelled.change { $0 = true }; c.detail.setWalkthroughActive(false) }
                }
            }
            c.detail.confirmNewWalkthrough(confirmation)
            if point == "none" {
                try await waitForResume { c.detail.preview?.isWalkthrough == true }
                XCTAssertFalse(c.detail.sourceRecoveryRequiresResume); XCTAssertEqual(calls.read(), 2)
            } else {
                try await waitForResume { cancelled.read() }
                try await c.owner.close()
                XCTAssertTrue(c.detail.sourceRecoveryRequiresResume); XCTAssertEqual(calls.read(), 1)
                XCTAssertFalse(c.detail.walkthroughDesiredActive)
            }
            XCTAssertEqual(f.keys.read(), 2)
            if point == "none" { try await c.owner.close() }
        }
    }

    func testCreateBoundDemandUsesOriginal180SecondsRatherThanExpiredOfferDuringTokenWait() async throws {
        for elapsed: Int64 in [31_000, 180_000] {
            let f = try await seed(), calls = CoordinatorBox(0), tokens = CoordinatorBox(0), gate = CoordinatorGate()
            let entered = expectation(description: "child token held after exact binding"), advice = try checkBody(), ready = resumeReady()
            CheckHTTP.handler.change { $0 = { request in
                calls.change { $0 += 1 }; return request.url!.lastPathComponent == "successor-advice" ? advice : ready
            } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env, token: {
                var child = false; tokens.change { $0 += 1; child = $0 == 2 }
                if child { entered.fulfill(); await gate.wait() }
                return "fixture.token"
            })
            c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
            c.detail.confirmNewWalkthrough(try XCTUnwrap(c.detail.beginCreateConfirmation()))
            await fulfillment(of: [entered], timeout: 2)
            XCTAssertEqual(try snapshot(f).records.last?.phase, .possiblySubmitted)
            f.monotonic.change { $0 += elapsed }; await gate.release()
            if elapsed == 31_000 { try await waitForResume { c.detail.preview?.isWalkthrough == true } }
            else { try await waitForResume { c.detail.walkthroughProgress == nil } }
            XCTAssertEqual(calls.read(), elapsed == 31_000 ? 2 : 1); XCTAssertEqual(f.keys.read(), 2)
            try await c.owner.close()
        }
    }

    func testCreateUnknownPublicationAcknowledgmentReopensWithoutAnotherKeyOrDispatch() async throws {
        let armed = CoordinatorBox(false), calls = CoordinatorBox(0)
        let hook: @Sendable (IntentFileOperation) throws -> Void = { if armed.read(), $0 == .finalValidation { throw IntentFileStoreError.unavailable } }
        let f = try await seed(hook: hook), advice = try checkBody(), ready = resumeReady()
        CheckHTTP.handler.change { $0 = { request in
            calls.change { $0 += 1 }; return request.url!.lastPathComponent == "successor-advice" ? advice : ready
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, beforeFileOperation: hook, urlSession: session)
        let c = try await composeCheck(f, env: env)
        c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
        let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation())
        armed.change { $0 = true }; c.detail.confirmNewWalkthrough(confirmation)
        try await waitForResume { c.detail.walkthroughStorageFailure != nil && !c.detail.isCreatingNewWalkthrough }
        XCTAssertEqual(f.keys.read(), 2); XCTAssertEqual(calls.read(), 1)
        c.detail.confirmNewWalkthrough(confirmation); c.detail.checkNewWalkthrough(); c.detail.resumeWalkthrough()
        XCTAssertEqual(f.keys.read(), 2); XCTAssertEqual(calls.read(), 1)
        armed.change { $0 = false }; try await c.detail.retryWalkthroughStorage()
        XCTAssertNil(c.detail.walkthroughStorageFailure); XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 2)
        let account = PreferenceOwner.account(instance: "fixture", userID: "owner")
        try c.owner.installSession(.init(owner: account, sessionID: "s", browsingBaseURL: endpoint, isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
        XCTAssertTrue(c.owner.resumeAccess(for: c.detail, binding: c.owner.sessionBindingGeneration))
        let address = try RepoAddress("owner/project")
        let returned = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: c.owner.restoreProject(address))
        returned.setWalkthroughActive(true); await returned.load(address)
        try await waitForResume { returned.preparationPaused && returned.checkSelection?.request.version == 2 }
        XCTAssertEqual(calls.read(), 1, "reopen and ordinary observation must not submit the recovered child")
        returned.resumeWalkthrough(); try await waitForResume { returned.preview?.isWalkthrough == true }
        XCTAssertEqual(calls.read(), 2); XCTAssertEqual(f.keys.read(), 2)
        try await c.owner.close()
    }
}

extension WalkthroughSuccessorTests {
    func testCreateDefersInFlightOldSelectionReadAndCoalescesLaterObservationWithoutKick() async throws {
        let armCommit = CoordinatorBox(false), committed = expectation(description: "B committed, creation still physically owned")
        let commitRelease = DispatchSemaphore(value: 0), receiptRelease = DispatchSemaphore(value: 0)
        let receiptHeld = expectation(description: "A receipt held"), readHeld = expectation(description: "old A read held"), readReturned = expectation(description: "old A read released")
        let readGate = CoordinatorGate(), reads = CoordinatorBox(0), subscriptionReads = CoordinatorBox(0), receipts = CoordinatorBox(0), calls = CoordinatorBox(0)
        defer { commitRelease.signal(); receiptRelease.signal() }
        let hook: @Sendable (IntentFileOperation) throws -> Void = { step in
            if step == .finalValidation, armCommit.read() {
                armCommit.change { $0 = false }; committed.fulfill()
                guard commitRelease.wait(timeout: .now() + 10) == .success else { throw IntentFileStoreError.unavailable }
            }
        }
        let f = try await seed(.failed, hook: hook), source = CoordinatorBox(try checkSource(42)), body = try checkBody()
        CheckHTTP.handler.change { $0 = { request in
            calls.change { $0 += 1 }
            if request.httpMethod == "GET" { return Data(#"{"id":"00000000000000000000000000000007","state":"failed","github_id":42}"#.utf8) }
            return body
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, beforeFileOperation: hook, urlSession: session)
        env.afterReceiptCompletion = {
            var first = false; receipts.change { $0 += 1; first = $0 == 1 }
            if first { receiptHeld.fulfill(); XCTAssertEqual(receiptRelease.wait(timeout: .now() + 10), .success) }
        }
        env.afterSelectionRead = { _ in reads.change { $0 += 1 } }
        env.afterSubscriptionSelectionRead = {
            var first = false; subscriptionReads.change { $0 += 1; first = $0 == 1 }
            if first { readHeld.fulfill(); await readGate.wait(); readReturned.fulfill() }
        }
        let c = try await composeCheck(f, env: env, sourceID: 42, sourceAPI: ResumeSourceAPI(value: source)), address = try RepoAddress("owner/project")
        await fulfillment(of: [receiptHeld], timeout: 2)
        source.change { $0 = try! checkSource(43) }; await c.detail.load(address)
        let oldPeer = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: c.owner.restoreProject(address))
        oldPeer.setWalkthroughActive(true); await oldPeer.load(address)
        await fulfillment(of: [readHeld], timeout: 2)
        c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
        let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation()), beforeReads = reads.read()
        armCommit.change { $0 = true }; c.detail.confirmNewWalkthrough(confirmation)
        await fulfillment(of: [committed], timeout: 2)
        let latePeer = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: c.owner.restoreProject(address))
        latePeer.setWalkthroughActive(true); await latePeer.load(address)
        await readGate.release(); await fulfillment(of: [readReturned], timeout: 2)
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(reads.read(), beforeReads, "old-read completion must not loop while creation blocks projection")
        XCTAssertNil(oldPeer.checkSelection); XCTAssertNil(latePeer.checkSelection)
        c.detail.setWalkthroughActive(false); commitRelease.signal()
        try await waitForResume { oldPeer.checkSelection?.request.version == 2 && latePeer.checkSelection?.request.version == 2 }
        XCTAssertEqual(reads.read(), beforeReads + 1)
        XCTAssertTrue(oldPeer.preparationPaused); XCTAssertTrue(latePeer.preparationPaused)
        receiptRelease.signal(); try await c.owner.close()
        XCTAssertEqual(calls.read(), 2, "deferred observation cannot join, kick, or borrow a receipt worker")
        XCTAssertEqual(f.keys.read(), 2)
    }
}

extension WalkthroughSuccessorTests {
    func testCreateDialogHandleIsRevokedByActualOfferExpiry() async throws {
        let f = try await seed(), calls = CoordinatorBox(0), timer = CoordinatorGate(), armed = expectation(description: "real offer expiry armed")
        let body = try checkBody()
        CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        env.sleep = { delay in
            if delay == 30_000 { armed.fulfill(); await timer.wait(); try Task.checkCancellation() }
            else { try await Task.sleep(for: .milliseconds(delay)) }
        }
        let c = try await composeCheck(f, env: env)
        c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
        let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation())
        await fulfillment(of: [armed], timeout: 2)
        f.monotonic.change { $0 += 30_000 }; await timer.release()
        try await waitForResume { c.detail.newWalkthroughAvailability == .expired }
        XCTAssertNil(c.detail.createConfirmation, "the app's presenting data must revoke the stale dialog")
        c.detail.confirmNewWalkthrough(confirmation)
        XCTAssertEqual(f.keys.read(), 1); XCTAssertEqual(calls.read(), 1)
        try await c.owner.close()
    }
}

extension WalkthroughSuccessorTests {
    func testCreateCancelledCommittedChildStillProjectsToOriginalActiveDetailWithoutDemand() async throws {
        for cancellation in ["identical refresh", "selection callback"] {
            let armed = CoordinatorBox(false), committed = expectation(description: "child committed")
            let release = DispatchSemaphore(value: 0), calls = CoordinatorBox(0), reentered = CoordinatorBox(false)
            defer { release.signal() }
            let hook: @Sendable (IntentFileOperation) throws -> Void = { step in
                if step == .finalValidation, armed.read() {
                    armed.change { $0 = false }; committed.fulfill()
                    guard release.wait(timeout: .now() + 10) == .success else { throw IntentFileStoreError.unavailable }
                }
            }
            let f = try await seed(hook: hook), body = try checkBody(), ready = resumeReady()
            CheckHTTP.handler.change { $0 = { request in
                calls.change { $0 += 1 }; return request.url!.lastPathComponent == "successor-advice" ? body : ready
            } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, beforeFileOperation: hook, urlSession: session)
            let c = try await composeCheck(f, env: env)
            c.detail.checkNewWalkthrough(); try await waitForResume { c.detail.newWalkthroughAvailability == .eligible }
            let confirmation = try XCTUnwrap(c.detail.beginCreateConfirmation())
            armed.change { $0 = true }; c.detail.confirmNewWalkthrough(confirmation)
            await fulfillment(of: [committed], timeout: 2)
            if cancellation == "identical refresh" {
                await c.detail.load(try RepoAddress("owner/project"))
            } else {
                withObservationTracking { _ = c.detail.walkthroughMessage } onChange: {
                    MainActor.assumeIsolated {
                        reentered.change { $0 = true }; c.owner.cancelCreation(c.detail)
                    }
                }
            }
            release.signal(); try await waitForResume { !c.detail.isCreatingNewWalkthrough }
            XCTAssertEqual(c.detail.checkSelection?.request.version, 2, cancellation)
            XCTAssertFalse(c.detail.walkthroughIdentityMismatch, cancellation)
            XCTAssertTrue(c.detail.preparationPaused, "cancelled durable B needs an explicit Resume affordance: \(cancellation)")
            XCTAssertEqual(c.detail.preview?.isWalkthrough, false)
            XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 2)
            if cancellation == "selection callback" { XCTAssertTrue(reentered.read()) }
            if c.detail.checkSelection?.request.version == 2 && c.detail.preparationPaused {
                c.detail.resumeWalkthrough(); try await waitForResume { c.detail.preview?.isWalkthrough == true }
                XCTAssertEqual(calls.read(), 2); XCTAssertEqual(f.keys.read(), 2)
            }
            try await c.owner.close()
        }
    }
}
