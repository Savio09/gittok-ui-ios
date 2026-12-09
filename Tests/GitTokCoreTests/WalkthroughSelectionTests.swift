import Foundation
import XCTest
@testable import GitTokCore

private struct SelectionSourceAPI: RepositoryAPI {
    let source: RepoPreview
    func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
    func preview(_ address: RepoAddress) async throws -> RepoPreview { source }
}
extension WalkthroughSuccessorTests {
    private func selectionSource(_ id: Int64) throws -> RepoPreview {
        try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"owner/project\",\"owner\":\"owner\",\"name\":\"project\",\"slug\":\"owner/project\",\"kind\":\"other\",\"description\":\"source\",\"github_url\":\"https://github.com/owner/project\",\"github_id\":\(id)}".utf8))
    }
    func testOccupiedSubscriptionAcknowledgesChildBeforeHeldHistoricalCaptureReturns() async throws {
        let f = try await seed(.ready), calls = CoordinatorBox(0), completed = CoordinatorBox(0)
        let held = expectation(description: "complete A receipt held"), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let ready = Data(#"{"id":"00000000000000000000000000000007","state":"ready","github_id":42,"preview":{"presentation":"walkthrough","id":"story","owner":"owner","name":"project","slug":"owner/project","kind":"library","description":"Accepted A","github_url":"https://github.com/owner/project","github_id":42}}"#.utf8)
        let unavailable = Data(#"{"id":"00000000000000000000000000000007","state":"unavailable","github_id":42,"reason_code":"source_unavailable","unavailability_kind":"terminal"}"#.utf8)
        CoordinatorHTTP.lock.withLock { CoordinatorHTTP.handlers[endpoint.host!] = { _ in
            var count = 0; calls.change { $0 += 1; count = $0 }; return count == 1 ? ready : unavailable
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CoordinatorHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        env.afterReceiptCompletion = {
            var count = 0; completed.change { $0 += 1; count = $0 }
            if count == 2 { held.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success) }
        }
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner)
        let context = try WalkthroughResolverSession(owner: .account(instance: "fixture", userID: "owner"), sessionID: "s",
            endpoint: WalkthroughEndpoint(configuredBaseURL: endpoint), deployment: "d", realm: "r", token: { "fixture.token" })
        coordinator.installSession(context)
        let route = WalkthroughRoute(scope: context.scope, request: request); coordinator.registerRoute(route, firstOpen: nil)
        let source = try selectionSource(42), detail = DetailStore(api: SelectionSourceAPI(source: source), coordinator: coordinator, routeID: route.id)
        await detail.load(try RepoAddress("owner/project"))
        for _ in 0..<200 where detail.walkthroughPresentationToken == nil { try await Task.sleep(for: .milliseconds(5)) }
        let oldToken = try XCTUnwrap(detail.walkthroughPresentationToken)
        detail.resumeWalkthrough(); await fulfillment(of: [held], timeout: 2)
        let verified = try await advice(f, name: "source_changed"), ack = try await f.owner.recordAdvice(verified)
        let child = try await f.owner.prepareSuccessor(ack)
        var selected: WalkthroughActionKey?
        _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(43)) { if case .selected(let value) = $0 { selected = value.action.key } }
        for _ in 0..<100 where selected != child.saved.key { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(selected, child.saved.key, "occupied subscription must acknowledge B before A returns")
        XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(detail.preview)), try IntentEncoding.encode(source))
        XCTAssertNil(detail.walkthroughPresentationToken, "selected B cannot retain A's active token \(oldToken)")
        let publication = detail.publication, message = detail.walkthroughMessage, paused = detail.preparationPaused
        release.signal()
        try await coordinator.close()
        XCTAssertEqual(detail.publication, publication); XCTAssertEqual(detail.walkthroughMessage, message); XCTAssertEqual(detail.preparationPaused, paused)
        XCTAssertEqual(try snapshot(f).records.last?.key, child.saved.key.rawValue)
        XCTAssertEqual(try snapshot(f).records.first?.state, .unavailable)
        XCTAssertEqual(calls.read(), 2); XCTAssertEqual(f.keys.read(), 2)
    }

    func testOwnerReplacementRetiresInactiveCopyButHistoricalWithdrawalCannotChangeChildUI() async throws {
        let f = try await seed(.ready), armed = CoordinatorBox(false), terminal = CoordinatorBox(false)
        let held = expectation(description: "complete historical A held"), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let ready = Data(#"{"id":"00000000000000000000000000000007","state":"ready","github_id":42,"preview":{"presentation":"walkthrough","id":"story","owner":"owner","name":"project","slug":"owner/project","kind":"library","description":"Accepted A","github_url":"https://github.com/owner/project","github_id":42}}"#.utf8)
        let unavailable = Data(#"{"id":"00000000000000000000000000000007","state":"unavailable","github_id":42,"reason_code":"source_unavailable","unavailability_kind":"terminal"}"#.utf8)
        CoordinatorHTTP.lock.withLock { CoordinatorHTTP.handlers[endpoint.host!] = { _ in terminal.read() ? unavailable : ready } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CoordinatorHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        env.afterReceiptCompletion = {
            var stop = false; armed.change { stop = $0; $0 = false }
            if stop { held.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success) }
        }
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner)
        let owner = WalkthroughOwner(configuration: try .init(configuredBaseURL: endpoint, deployment: "d", realm: "r"), location: f.location, environment: env, coordinator: coordinator)
        let account = PreferenceOwner.account(instance: "fixture", userID: "owner")
        let suite = "selection-" + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: defaults, owner: account)
        owner.registerPreferences(preferences, owner: account)
        try owner.installSession(.init(owner: account, sessionID: "s", browsingBaseURL: endpoint, isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
        let source = try selectionSource(42), address = try RepoAddress("owner/project")
        let routeA = owner.restoreProject(address), routeB = owner.restoreProject(address)
        let a = owner.makeDetailStore(api: SelectionSourceAPI(source: source), route: routeA)
        let b = owner.makeDetailStore(api: SelectionSourceAPI(source: source), route: routeB)
        a.setWalkthroughActive(true); b.setWalkthroughActive(true)
        await a.load(address); await b.load(address)
        for _ in 0..<200 where a.walkthroughPresentationToken == nil || b.walkthroughPresentationToken == nil { try await Task.sleep(for: .milliseconds(5)) }
        let tokenA = try XCTUnwrap(a.walkthroughPresentationToken), tokenB = try XCTUnwrap(b.walkthroughPresentationToken)
        preferences.toggleSaved(try XCTUnwrap(a.preview))
        let historicalSaved = try IntentEncoding.encode(preferences.saved)
        b.setWalkthroughActive(false)
        XCTAssertNil(b.replacedWalkthroughPresentationToken, "ordinary evidence suspension cannot retire its copy")
        armed.change { $0 = true }; terminal.change { $0 = true }; a.resumeWalkthrough()
        await fulfillment(of: [held], timeout: 2)
        let verified = try await advice(f, name: "source_changed"), ack = try await f.owner.recordAdvice(verified)
        _ = try await f.owner.prepareSuccessor(ack)
        let routeC = owner.restoreProject(address), c = owner.makeDetailStore(api: SelectionSourceAPI(source: try selectionSource(43)), route: routeC)
        c.setWalkthroughActive(true); await c.load(address)
        for _ in 0..<200 where a.replacedWalkthroughPresentationToken == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(a.replacedWalkthroughPresentationToken, tokenA); XCTAssertEqual(b.replacedWalkthroughPresentationToken, tokenB)
        XCTAssertNil(a.walkthroughPresentationToken); XCTAssertNil(b.walkthroughPresentationToken)
        XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(a.preview)), try IntentEncoding.encode(source))
        XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(b.preview)), try IntentEncoding.encode(source))
        a.updateSavedPreview(in: preferences, publication: a.publication); b.updateSavedPreview(in: preferences, publication: b.publication)
        XCTAssertEqual(try IntentEncoding.encode(preferences.saved), historicalSaved)
        let publicationA = a.publication, publicationB = b.publication
        let messageA = a.walkthroughMessage, messageB = b.walkthroughMessage
        let pausedA = a.preparationPaused, pausedB = b.preparationPaused
        release.signal()
        for _ in 0..<200 where a.withdrawnWalkthroughPresentationToken == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(a.withdrawnWalkthroughPresentationToken, tokenA); XCTAssertEqual(b.withdrawnWalkthroughPresentationToken, tokenB)
        XCTAssertEqual(try IntentEncoding.encode(preferences.saved), try IntentEncoding.encode([source]))
        XCTAssertEqual(try IntentEncoding.encode(DiscoveryPreferences(defaults: defaults, owner: account).saved), try IntentEncoding.encode([source]))
        XCTAssertEqual(a.publication, publicationA); XCTAssertEqual(b.publication, publicationB)
        XCTAssertEqual(a.walkthroughMessage, messageA); XCTAssertEqual(b.walkthroughMessage, messageB)
        XCTAssertEqual(a.preparationPaused, pausedA); XCTAssertEqual(b.preparationPaused, pausedB)
        XCTAssertNil(a.walkthroughPresentationToken); XCTAssertNil(b.walkthroughPresentationToken)
        try await owner.close()
    }

    private func selectionContext() throws -> WalkthroughResolverSession {
        try WalkthroughResolverSession(owner: .account(instance: "fixture", userID: "owner"), sessionID: "s",
            endpoint: WalkthroughEndpoint(configuredBaseURL: endpoint), deployment: "d", realm: "r", token: { "fixture.token" })
    }
    private func selectionEnvironment(_ f: Fixture, calls: CoordinatorBox<Int>) -> WalkthroughResolverEnvironment {
        CoordinatorHTTP.lock.withLock { CoordinatorHTTP.handlers[endpoint.host!] = { _ in
            calls.change { $0 += 1 }; return Data(#"{"id":"00000000000000000000000000000007","state":"failed","github_id":42}"#.utf8)
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CoordinatorHTTP.self]
        return WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: URLSession(configuration: config))
    }
    func testDelayedOldReadCannotReplaceNewerAcknowledgedChildOrSend() async throws {
        let f = try await seed(.failed), calls = CoordinatorBox(0), reads = CoordinatorBox(0), gate = CoordinatorGate()
        let held = expectation(description: "A read held"), returned = CoordinatorBox(false)
        var env = selectionEnvironment(f, calls: calls)
        env.afterSelectionRead = { _ in
            var first = false; reads.change { $0 += 1; first = $0 == 1 }
            if first { held.fulfill(); await gate.wait(); returned.change { $0 = true } }
        }
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner), context = try selectionContext()
        coordinator.installSession(context)
        let route = WalkthroughRoute(scope: context.scope, request: request); coordinator.registerRoute(route, firstOpen: nil)
        var selections: [WalkthroughActionKey] = []
        _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(42)) { if case .selected(let value) = $0 { selections.append(value.action.key) } }
        await fulfillment(of: [held], timeout: 2)
        let verified = try await advice(f), ack = try await f.owner.recordAdvice(verified), child = try await f.owner.prepareSuccessor(ack)
        _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(43)) { if case .selected(let value) = $0 { selections.append(value.action.key) } }
        for _ in 0..<200 where !selections.contains(child.saved.key) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(selections.isEmpty); XCTAssertTrue(selections.allSatisfy { $0 == child.saved.key })
        await gate.release()
        for _ in 0..<200 where !returned.read() { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(selections.allSatisfy { $0 == child.saved.key }); XCTAssertEqual(calls.read(), 0)
        XCTAssertEqual(f.keys.read(), 2)
        try await coordinator.close()
    }
    func testOccupiedReadsCoalesceAndCloseOwnsBothReadAndReceiptCompletion() async throws {
        let f = try await seed(.failed), calls = CoordinatorBox(0), reads = CoordinatorBox(0)
        let receiptHeld = expectation(description: "receipt proof held"), readHeld = expectation(description: "observation read held")
        let releaseReceipt = DispatchSemaphore(value: 0), releaseRead = CoordinatorGate()
        defer { releaseReceipt.signal() }
        var env = selectionEnvironment(f, calls: calls)
        env.afterReceiptCompletion = { receiptHeld.fulfill(); XCTAssertEqual(releaseReceipt.wait(timeout: .now() + 5), .success) }
        env.afterSelectionRead = { _ in
            var count = 0; reads.change { $0 += 1; count = $0 }
            if count == 2 { readHeld.fulfill(); await releaseRead.wait() }
        }
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner), context = try selectionContext()
        coordinator.installSession(context)
        let route = WalkthroughRoute(scope: context.scope, request: request); coordinator.registerRoute(route, firstOpen: nil)
        _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(42)) { _ in }
        await fulfillment(of: [receiptHeld], timeout: 2)
        let before = try bytes(f)
        var lateSelections = 0
        for _ in 0..<12 {
            _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(42)) { if case .selected = $0 { lateSelections += 1 } }
        }
        await fulfillment(of: [readHeld], timeout: 2)
        XCTAssertEqual(reads.read(), 2); XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 1)
        XCTAssertEqual(lateSelections, 0); XCTAssertEqual(try bytes(f), before)
        coordinator.installSession(nil)
        var closed = false
        let closing = Task { try await coordinator.close(); closed = true }
        await Task.yield(); releaseReceipt.signal()
        try await Task.sleep(for: .milliseconds(30)); XCTAssertFalse(closed, "close must retain the held observation read")
        await releaseRead.release(); try await closing.value
        XCTAssertTrue(closed); XCTAssertEqual(lateSelections, 0); XCTAssertEqual(calls.read(), 1)
        XCTAssertEqual(f.keys.read(), 1); XCTAssertEqual(try bytes(f), before)
    }
    func testSelectionFanoutStopsAfterSynchronousSessionRevocation() async throws {
        let f = try await seed(.failed), calls = CoordinatorBox(0)
        let env = selectionEnvironment(f, calls: calls)
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner), context = try selectionContext()
        coordinator.installSession(context)
        let route = WalkthroughRoute(scope: context.scope, request: request); coordinator.registerRoute(route, firstOpen: nil)
        let selected = expectation(description: "first selected callback revokes session")
        var callbacks = 0
        for _ in 0..<8 {
            _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(42)) { update in
                if case .selected = update {
                    callbacks += 1; coordinator.installSession(nil); selected.fulfill()
                }
            }
        }
        await fulfillment(of: [selected], timeout: 2)
        try await coordinator.close()
        XCTAssertEqual(callbacks, 1); XCTAssertEqual(calls.read(), 0); XCTAssertEqual(f.keys.read(), 1)
    }

    private nonisolated static func overwriteSelectionPair(_ location: IntentStoreLocation, snapshot: IntentSnapshot) throws -> [Data] {
        let data = try IntentSnapshotCodec.encode(snapshot), value = try IntentSnapshotCodec.decode(data)
        let marker = try IntentTransactionMarker(schema: 1, storeID: value.storeID, transactionID: UUID().uuidString,
            sequence: value.sequence, checksum: value.checksum!, phase: .committed).encoded()
        for (name, bytes) in [("snapshot.json", data), ("transaction.json", marker)] {
            let file = try FileHandle(forWritingTo: location.storeURL.appendingPathComponent(name))
            try file.write(contentsOf: bytes); try file.truncate(atOffset: UInt64(bytes.count)); try file.synchronize(); try file.close()
        }
        return [data, marker]
    }
    func testReopenRejectsChangedStoreBeforeReplayingPendingHistoricalFact() async throws {
        let fail = CoordinatorBox(false), calls = CoordinatorBox(0), replacement = CoordinatorBox<[Data]>([])
        let f = try await seed(hook: { if fail.read() && $0 == .markerPrivacy { throw IntentFileStoreError.unavailable } })
        fail.change { $0 = true }
        var foreign = try snapshot(f); foreign.storeID = UUID().uuidString
        let foreignSnapshot = foreign
        var env = selectionEnvironment(f, calls: calls)
        env.beforeFileOperation = { if fail.read() && $0 == .markerPrivacy { throw IntentFileStoreError.unavailable } }
        env.beforeReopenStore = { replacement.change { $0 = try! Self.overwriteSelectionPair(f.location, snapshot: foreignSnapshot) } }
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner), context = try selectionContext()
        coordinator.installSession(context)
        let route = WalkthroughRoute(scope: context.scope, request: request); coordinator.registerRoute(route, firstOpen: nil)
        let blocked = expectation(description: "capture is retained pending storage")
        _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(42)) { if case .paused = $0 { blocked.fulfill() } }
        await fulfillment(of: [blocked], timeout: 2)
        fail.change { $0 = false }
        do { try await coordinator.reopenExisting(); XCTFail("changed store must refuse before pending replay") }
        catch { XCTAssertEqual(error as? IntentFileStoreError, .inconsistent) }
        XCTAssertEqual(try bytes(f), replacement.read(), "pending A must not mutate a different confirmed store")
        XCTAssertEqual(try snapshot(f).records.first?.state, .unknown)
        XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 1)
        try await coordinator.close()
    }
    func testReopenRejectsOlderCurrentTipBeforeRestoringParticipation() async throws {
        let f = try await seed(.failed), original = try snapshot(f), calls = CoordinatorBox(0), replacement = CoordinatorBox<[Data]>([])
        var env = selectionEnvironment(f, calls: calls)
        env.beforeReopenStore = { replacement.change { $0 = try! Self.overwriteSelectionPair(f.location, snapshot: original) } }
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner), context = try selectionContext()
        coordinator.installSession(context)
        let route = WalkthroughRoute(scope: context.scope, request: request); coordinator.registerRoute(route, firstOpen: nil)
        let paused = expectation(description: "A observed")
        _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(42)) { if case .paused = $0 { paused.fulfill() } }
        await fulfillment(of: [paused], timeout: 2)
        let verified = try await advice(f), ack = try await f.owner.recordAdvice(verified), child = try await f.owner.prepareSuccessor(ack)
        var selected: WalkthroughActionKey?
        _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(43)) { if case .selected(let value) = $0 { selected = value.action.key } }
        for _ in 0..<200 where selected != child.saved.key { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(selected, child.saved.key)
        do { try await coordinator.reopenExisting(); XCTFail("older tip must not restore participation") }
        catch { XCTAssertEqual(error as? IntentFileStoreError, .inconsistent) }
        XCTAssertEqual(try bytes(f), replacement.read()); XCTAssertEqual(selected, child.saved.key)
        XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 2)
        try await coordinator.close()
    }

    func testFreshWorkerAcknowledgmentKeepsReadStartCohortWhileItsSeparateReadIsHeld() async throws {
        let f = try await seed(.failed), calls = CoordinatorBox(0), gates = CoordinatorBox(0)
        let observerRead = CoordinatorGate(), dispatch = CoordinatorGate()
        let observerHeld = expectation(description: "observer read held")
        let dispatchHeld = expectation(description: "first dispatch held"), finished = expectation(description: "matching peer completes")
        let returned = CoordinatorBox(false), cancelled = CoordinatorBox(false)
        var env = selectionEnvironment(f, calls: calls)
        env.afterSubscriptionSelectionRead = { observerHeld.fulfill(); await observerRead.wait() }
        env.afterDispatchGate = {
            var n = 0; gates.change { $0 += 1; n = $0 }
            if n == 1 { dispatchHeld.fulfill(); await dispatch.wait(); cancelled.change { $0 = Task.isCancelled }; returned.change { $0 = true } }
        }
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner), context = try selectionContext()
        coordinator.installSession(context)
        let route = WalkthroughRoute(scope: context.scope, request: request); coordinator.registerRoute(route, firstOpen: nil)
        let changing = coordinator.subscribe(routeID: route.id, source: try selectionSource(42)) { _ in }
        // Both subscribers exist before the worker starts its real current-selection read.
        _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(42)) { if case .paused = $0 { finished.fulfill() } }
        await fulfillment(of: [observerHeld, dispatchHeld], timeout: 2)
        coordinator.updateSource(subscriptionID: changing, source: try selectionSource(43))
        await dispatch.release()
        for _ in 0..<200 where !returned.read() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertFalse(cancelled.read(), "fresh read-start cohort must keep the matching peer in this worker")
        await observerRead.release(); await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(gates.read(), 1); XCTAssertEqual(calls.read(), 1)
        try await coordinator.close()
    }
    func testLateWorkerReadCannotProjectIntoLaterOccupiedWaiter() async throws {
        let f = try await seed(.failed), calls = CoordinatorBox(0), reads = CoordinatorBox(0)
        let worker = CoordinatorGate(), observer = CoordinatorGate()
        let workerHeld = expectation(description: "old A read held"), observerHeld = expectation(description: "new B lookup held")
        let oldReturned = CoordinatorBox(false)
        var env = selectionEnvironment(f, calls: calls)
        env.afterSelectionRead = { _ in
            var first = false; reads.change { $0 += 1; first = $0 == 1 }
            if first { workerHeld.fulfill(); await worker.wait(); oldReturned.change { $0 = true } }
        }
        env.afterSubscriptionSelectionRead = { observerHeld.fulfill(); await observer.wait() }
        let coordinator = WalkthroughCoordinator(location: f.location, environment: env, store: f.owner), context = try selectionContext()
        coordinator.installSession(context)
        let route = WalkthroughRoute(scope: context.scope, request: request); coordinator.registerRoute(route, firstOpen: nil)
        _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(42)) { _ in }
        await fulfillment(of: [workerHeld], timeout: 2)
        let verified = try await advice(f), ack = try await f.owner.recordAdvice(verified), child = try await f.owner.prepareSuccessor(ack)
        var laterSelections: [WalkthroughActionKey] = []
        _ = coordinator.subscribe(routeID: route.id, source: try selectionSource(43)) { if case .selected(let value) = $0 { laterSelections.append(value.action.key) } }
        await fulfillment(of: [observerHeld], timeout: 2)
        await worker.release()
        for _ in 0..<200 where !oldReturned.read() { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(laterSelections.isEmpty, "later waiter must not inherit the earlier A read")
        await observer.release()
        for _ in 0..<200 where !laterSelections.contains(child.saved.key) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(laterSelections, [child.saved.key])
        try await coordinator.close()
    }
}
