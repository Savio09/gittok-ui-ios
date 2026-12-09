import Foundation
import XCTest
import Observation
@testable import GitTokCore

extension WalkthroughCoordinatorTests {
    func ownerWithPreferences(configuration: WalkthroughOwner.Configuration, location: IntentStoreLocation,
                              environment: WalkthroughResolverEnvironment) -> WalkthroughOwner {
        let owner = WalkthroughOwner(configuration: configuration, location: location, environment: environment)
        let suite = "owner-preferences-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let identity = PreferenceOwner.account(instance: "instance", userID: "user")
        let preferences = DiscoveryPreferences(defaults: defaults, owner: identity)
        owner.registerPreferences(preferences, owner: identity)
        addTeardownBlock { @MainActor in
            owner.unregisterPreferences(preferences)
            defaults.removePersistentDomain(forName: suite)
        }
        return owner
    }
    func testOwnerCommandCanRegisterBeforeSessionAndSurvivesNilSuspension() async throws {
        for beforeSession in [true, false] {
            let calls = CoordinatorBox(0)
            let url = CoordinatorHTTP.register { _ in calls.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"failed"}"#.utf8) }
            let context = try session(url), route = route(context), location = try location()
            let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
            if !beforeSession { coordinator.installSession(context) }
            coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            coordinator.installSession(nil)
            coordinator.installSession(context)
            let finished = expectation(description: "original command resolves")
            _ = coordinator.subscribe(routeID: route.id, source: try source()) {
                switch $0 { case .paused, .sourceOnly: finished.fulfill(); default: break }
            }
            await fulfillment(of: [finished], timeout: 5)
            XCTAssertEqual(calls.read(), 1)
            XCTAssertEqual(try snapshot(location).records.first?.key, key.rawValue)
            try await coordinator.close()
        }
    }
    func testOwnerDisabledNeverTouchesStorageOrProtectedAuthentication() async throws {
        let location = try location(), tokens = CoordinatorBox(0)
        var env = environment(); env.beforeFileOperation = { _ in XCTFail("disabled storage mutation") }
        let owner = ownerWithPreferences(configuration: .disabled, location: location, environment: env)
        let url = CoordinatorHTTP.register { _ in XCTFail("disabled protected request"); return Data() }
        try owner.installSession(WalkthroughOwner.Session(owner: .account(instance: "instance", userID: "user"), sessionID: "s", browsingBaseURL: url,
            isActive: true, eligible: true, token: { tokens.change { $0 += 1 }; return "fixture.token" }, isCurrent: { true }))
        let route = owner.openProject(try RepoAddress("o/r"))
        let detail = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: route)
        detail.setWalkthroughActive(true); await detail.load(route.address)
        try await owner.start(.firstUseInspection)
        XCTAssertEqual(owner.status, .disabled); XCTAssertFalse(detail.recoveryRequired)
        XCTAssertEqual(detail.preview?.description, "source"); XCTAssertEqual(tokens.read(), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.storeURL.path))
        try await owner.close()
    }
    func testOwnerFirstAbsenceRequiresExplicitInitializationAndEstablishedAbsenceNeverResets() async throws {
        let url = URL(string: "https://configured.test/api")!
        let config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let location = try location(), owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try await owner.start(.firstUseInspection)
        XCTAssertEqual(owner.status, .firstUseAbsent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.storeURL.path))
        try await owner.initializeNewStore(); XCTAssertEqual(owner.status, .ready)
        do { try await owner.initializeNewStore(); XCTFail("initialized twice") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .invalidTransition) }
        try await owner.close()
        let reopened = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try await reopened.start(.established); XCTAssertEqual(reopened.status, .ready); try await reopened.close()
        let absent = try self.location(), established = ownerWithPreferences(configuration: config, location: absent, environment: environment())
        do { try await established.start(.established); XCTFail("absent established store opened") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .absence) }
        do { try await established.initializeNewStore(); XCTFail("refusal reset storage") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .invalidTransition) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.storeURL.path)); try await established.close()
    }
    func testOwnerRealDetailCommandBeforeBootstrapWakesOnlyAfterAcknowledgedInitialization() async throws {
        let source = try source(), posted = expectation(description: "retained command admitted"), calls = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in calls.change { $0 += 1 }; posted.fulfill(); return Data(#"{"id":"receipt","state":"failed"}"#.utf8) }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try owner.installSession(WalkthroughOwner.Session(owner: .account(instance: "instance", userID: "user"), sessionID: "s", browsingBaseURL: url,
            isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
        let route = owner.openProject(try RepoAddress("o/r")), detail = owner.makeDetailStore(api: OwnerSourceAPI(preview: source), route: route)
        detail.setWalkthroughActive(true); await detail.load(route.address)
        XCTAssertEqual(calls.read(), 0); XCTAssertEqual(detail.preview?.description, "source")
        try await owner.start(.firstUseInspection); XCTAssertEqual(calls.read(), 0)
        try await owner.initializeNewStore()
        await fulfillment(of: [posted], timeout: 5); await ownerUntil { detail.preparationPaused }; try await owner.close()
        XCTAssertEqual(calls.read(), 1); XCTAssertEqual(try snapshot(location).records.first?.key, key.rawValue)
        XCTAssertEqual(try snapshot(location).records.first?.receiptID, "receipt")
    }

    private func ownerUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }
    func testOwnerLivePredicateRevokesAfterTokenAndAfterDispatchGateWithoutEventDelivery() async throws {
        for cut in ["token", "gate"] {
            let live = CoordinatorBox(true), calls = CoordinatorBox(0), reached = expectation(description: cut), gate = CoordinatorGate()
            let url = CoordinatorHTTP.register { _ in calls.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"failed"}"#.utf8) }
            let base = try session(url)
            let context = try WalkthroughResolverSession(owner: base.owner, sessionID: base.sessionID, endpoint: base.endpoint,
                deployment: "d", realm: "r", token: {
                    if cut == "token" { reached.fulfill(); await gate.wait() }
                    return "fixture.token"
                }, isCurrent: { live.read() })
            var env = environment(); env.afterDispatchGate = { if cut == "gate" { reached.fulfill(); await gate.wait() } }
            let location = try location(), route = route(context)
            let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
            coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let paused = expectation(description: "stale session paused")
            _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { paused.fulfill() } }
            await fulfillment(of: [reached], timeout: 5)
            live.change { $0 = false }; await gate.release()
            await fulfillment(of: [paused], timeout: 5)
            XCTAssertEqual(calls.read(), 0, cut)
            try await coordinator.close()
        }
    }
    func testOwnerLivePredicateFencesEachPendingRecipient() async throws {
        let live = CoordinatorBox(true), calls = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in calls.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"queued"}"#.utf8) }
        let base = try session(url)
        let context = try WalkthroughResolverSession(owner: base.owner, sessionID: base.sessionID, endpoint: base.endpoint,
            deployment: "d", realm: "r", token: { "fixture.token" }, isCurrent: { live.read() })
        let location = try location(), route = route(context), coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let delivered = expectation(description: "first pending")
        var count = 0
        for _ in 0..<2 {
            _ = coordinator.subscribe(routeID: route.id, source: try source()) {
                if case .pending = $0 { count += 1; if count == 1 { live.change { $0 = false }; delivered.fulfill() } }
            }
        }
        await fulfillment(of: [delivered], timeout: 5)
        try await coordinator.close()
        XCTAssertEqual(count, 1); XCTAssertEqual(calls.read(), 1)
        XCTAssertEqual(try snapshot(location).records.first?.receiptID, "receipt")
    }

    private func ownerSession(_ url: URL, id: String = "s", active: Bool = true, eligible: Bool = true,
                              live: @escaping @MainActor @Sendable () -> Bool = { true }) -> WalkthroughOwner.Session {
        WalkthroughOwner.Session(owner: .account(instance: "instance", userID: "user"), sessionID: id, browsingBaseURL: url,
            isActive: active, eligible: eligible, token: { "fixture.token" }, isCurrent: live)
    }
    func testOwnerNewOpenDuringNilDoesNotUpgradeButOriginalCommandSurvives() async throws {
        let forbidden = CoordinatorBox(true), unexpected = expectation(description: "nil-origin route stays source-only"), calls = CoordinatorBox(0)
        unexpected.isInverted = true
        let url = CoordinatorHTTP.register { _ in if forbidden.read() { unexpected.fulfill() }; calls.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"failed"}"#.utf8) }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        try owner.installSession(ownerSession(url))
        let original = owner.openProject(try RepoAddress("o/r")), nav = owner.navigationGeneration, binding = owner.sessionBindingGeneration
        try owner.installSession(nil)
        let unresolved = owner.openProject(try RepoAddress("o/r"))
        try owner.installSession(ownerSession(url))
        XCTAssertEqual(owner.navigationGeneration, nav); XCTAssertEqual(owner.sessionBindingGeneration, binding)
        let noAuthority = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: unresolved)
        noAuthority.setWalkthroughActive(true); await noAuthority.load(unresolved.address)
        await fulfillment(of: [unexpected], timeout: 1)
        XCTAssertTrue(try snapshot(location).records.isEmpty)
        noAuthority.cancel(); forbidden.change { $0 = false }
        let retained = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: original)
        retained.setWalkthroughActive(true); await retained.load(original.address)
        await ownerUntil { retained.preparationPaused }
        try await owner.close(); XCTAssertEqual(calls.read(), 1)
    }

    func testOwnerInitializationWaitersAndBothCloseCallersJoinPhysicalAcquisition() async throws {
        let reached = expectation(description: "durable initialization held"), release = DispatchSemaphore(value: 0), armed = CoordinatorBox(false)
        var env = environment(); env.beforeFileOperation = { step in
            if step == .finalValidation && armed.read() {
                reached.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            }
        }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: URL(string: "https://configured.test")!, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: env)
        try await owner.start(.firstUseInspection); armed.change { $0 = true }
        let first = Task { try await owner.initializeNewStore() }
        await fulfillment(of: [reached], timeout: 5)
        let joined = Task { try await owner.initializeNewStore() }
        await Task.yield()
        do { try await owner.start(.established); XCTFail("incompatible bootstrap joined") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .invalidTransition) }
        let finished = CoordinatorBox(0)
        let closeA = Task { try await owner.close(); finished.change { $0 += 1 } }
        await ownerUntil { owner.status == .closing }
        let closeB = Task { try await owner.close(); finished.change { $0 += 1 } }
        first.cancel(); closeA.cancel(); await Task.yield()
        XCTAssertEqual(finished.read(), 0)
        do { let other = try await WalkthroughActions.openExisting(at: location); try await other.close(); XCTFail("lock released while acquiring") }
        catch { XCTAssertEqual(error as? IntentFileStoreError, .busy) }
        release.signal()
        for result in [await first.result, await joined.result] {
            guard case .failure(let error) = result else { XCTFail("closed acquisition returned usable owner"); continue }
            XCTAssertEqual(error as? WalkthroughOwner.Failure, .closed)
        }
        try await closeA.value; try await closeB.value
        XCTAssertEqual(finished.read(), 2); XCTAssertEqual(owner.status, .closed(nil))
        let reopened = try await WalkthroughActions.openExisting(at: location); try await reopened.close()
    }
    func testOwnerInitializationLostAcknowledgementRequiresOpenAndNeverResets() async throws {
        let location = try location(), fail = CoordinatorBox(true)
        var env = environment(); env.beforeFileOperation = { if $0 == .finalValidation && fail.read() { throw IntentFileStoreError.unavailable } }
        let config = try WalkthroughOwner.Configuration(configuredBaseURL: URL(string: "https://configured.test")!, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: env)
        try await owner.start(.firstUseInspection)
        do { try await owner.initializeNewStore(); XCTFail("lost acknowledgement succeeded") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .unavailable) }
        let bytes = try Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json"))
        do { try await owner.initializeNewStore(); XCTFail("uncertain initialization retried") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .invalidTransition) }
        fail.change { $0 = false }; try await owner.reopenExistingStore()
        XCTAssertEqual(owner.status, .ready); XCTAssertEqual(try Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json")), bytes)
        try await owner.close()
    }
    func testOwnerPairAppearingAfterFirstInspectionRequiresSeparateOpen() async throws {
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: URL(string: "https://configured.test")!, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try await owner.start(.firstUseInspection)
        let competing = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }); try await competing.close()
        let bytes = try Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json"))
        do { try await owner.initializeNewStore(); XCTFail("existing pair overwritten") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .integrity) }
        XCTAssertEqual(try Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json")), bytes)
        try await owner.reopenExistingStore(); XCTAssertEqual(owner.status, .ready); try await owner.close()
    }
    func testOwnerInactiveConsumersAndSameContextReconciliationCannotRestartPausedRun() async throws {
        let methods = CoordinatorBox<[String]>([])
        let url = CoordinatorHTTP.register { request in methods.change { $0.append(request.httpMethod!) }; return Data(#"{"id":"receipt","state":"failed"}"#.utf8) }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try owner.installSession(ownerSession(url))
        let route = owner.openProject(try RepoAddress("o/r")), originalGeneration = route.generation
        let preservedSource = try Wire.decoder().decode(RepoPreview.self, from: Data(#"{"id":"o/r","owner":"o","name":"r","slug":"o/r","kind":"other","description":"source","github_url":"https://github.com/o/r","github_id":42,"source_context":{"scope":"metadata_only","metadata_observed_at":"2026-11-01T11:59:59Z","sections":[]}}"#.utf8))
        let a = owner.makeDetailStore(api: OwnerSourceAPI(preview: preservedSource), route: route)
        let b = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: route)
        a.setWalkthroughActive(true); await a.load(route.address); await b.load(route.address)
        a.setWalkthroughActive(false)
        try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        XCTAssertEqual(methods.read(), []); XCTAssertNil(a.walkthroughProgress); XCTAssertNil(b.walkthroughProgress)
        a.setWalkthroughActive(true); await ownerUntil { a.preparationPaused }
        XCTAssertEqual(methods.read(), ["POST"]); XCTAssertFalse(b.preparationPaused)
        let navigation = owner.navigationGeneration, sessionGeneration = owner.sessionBindingGeneration, original = a.preview
        try owner.installSession(ownerSession(url)); try owner.installSession(ownerSession(url))
        XCTAssertEqual(owner.sessionBindingGeneration, sessionGeneration)
        try owner.installSession(nil); XCTAssertEqual(a.preview?.id, original?.id)
        try owner.installSession(ownerSession(url, id: "renewed"))
        await ownerUntil { a.preparationPaused }
        XCTAssertEqual(owner.navigationGeneration, navigation); XCTAssertNotEqual(owner.sessionBindingGeneration, sessionGeneration)
        XCTAssertEqual(route.generation, originalGeneration); XCTAssertEqual(a.preview?.sourceContext?.metadataObservedAt, "2026-11-01T11:59:59Z"); XCTAssertEqual(a.preview?.previewPages.map(\.id), original?.previewPages.map(\.id))
        XCTAssertEqual(methods.read(), ["POST", "GET"]); XCTAssertFalse(b.preparationPaused)
        try await owner.close()
    }
    func testOwnerRecoveryProjectionSurvivesUnsubscribeAndOnlyExplicitValidResumeRearms() async throws {
        let live = CoordinatorBox(true), methods = CoordinatorBox<[String]>([])
        let url = CoordinatorHTTP.register { request in methods.change { $0.append(request.httpMethod!) }; return Data(#"{"id":"receipt","state":"failed"}"#.utf8) }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try owner.installSession(ownerSession(url, live: { live.read() }))
        let route = owner.openProject(try RepoAddress("o/r"))
        var first: DetailStore? = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: route)
        first!.setWalkthroughActive(true); await first!.load(route.address)
        owner.requireRecovery(); first!.cancel()
        XCTAssertTrue(first!.recoveryRequired); XCTAssertNil(first!.walkthroughMessage); XCTAssertFalse(first!.preparationPaused)
        first = nil
        let replacement = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: route)
        replacement.setWalkthroughActive(true); await replacement.load(route.address)
        try owner.installSession(ownerSession(url, live: { live.read() }))
        try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        replacement.setWalkthroughActive(false); replacement.setWalkthroughActive(true)
        XCTAssertTrue(replacement.recoveryRequired); XCTAssertEqual(methods.read(), [])
        live.change { $0 = false }; replacement.resumeWalkthrough()
        XCTAssertTrue(replacement.recoveryRequired); XCTAssertEqual(methods.read(), [])
        live.change { $0 = true }; replacement.resumeWalkthrough()
        await ownerUntil { replacement.preparationPaused }
        XCTAssertFalse(replacement.recoveryRequired); XCTAssertEqual(methods.read(), ["POST"])
        XCTAssertEqual(try snapshot(location).records.first?.key, key.rawValue); try await owner.close()
    }
    func testOwnerRegistrationsAndRouteOverflowStayPermanentlySourceOnly() async throws {
        let url = URL(string: "https://configured.test")!, config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: try location(), environment: environment()), api = OwnerSourceAPI(preview: try source())
        try owner.installSession(ownerSession(url))
        let routes = (0..<128).map { _ in owner.openProject(try! RepoAddress("o/r")) }
        let overflowRoute = owner.openProject(try RepoAddress("o/r"))
        owner.dismiss(routes.last!)
        let rejectedRouteStore = owner.makeDetailStore(api: api, route: overflowRoute)
        var registered = (0..<256).map { _ in owner.makeDetailStore(api: api, route: routes[0]) }
        let overflowStore = owner.makeDetailStore(api: api, route: routes[0])
        weak var expired = registered.last; registered.removeLast(); XCTAssertNil(expired)
        let admittedAfterPrune = owner.makeDetailStore(api: api, route: routes[0])
        owner.requireRecovery()
        XCTAssertTrue(registered.allSatisfy(\.recoveryRequired)); XCTAssertTrue(admittedAfterPrune.recoveryRequired)
        XCTAssertFalse(overflowStore.recoveryRequired); XCTAssertFalse(rejectedRouteStore.recoveryRequired)
        XCTAssertFalse(owner.makeDetailStore(api: api, route: overflowRoute).recoveryRequired)
        owner.dismiss(routes[0]); XCTAssertFalse(registered[0].recoveryRequired)
        try await owner.close()
    }

    func testOwnerDeferredAcquisitionFailureIsJoinedByEveryCloseCaller() async throws {
        let reached = expectation(description: "failure held"), release = DispatchSemaphore(value: 0)
        var env = environment(); env.beforeFileOperation = { if $0 == .finalValidation {
            reached.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success); throw IntentFileStoreError.unavailable
        } }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: URL(string: "https://configured.test")!, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: env)
        try await owner.start(.firstUseInspection)
        let initializer = Task { try await owner.initializeNewStore() }
        await fulfillment(of: [reached], timeout: 5)
        let closeA = Task { try await owner.close() }
        await ownerUntil { owner.status == .closing }
        let closeB = Task { try await owner.close() }; closeA.cancel(); release.signal()
        _ = await initializer.result
        for result in [await closeA.result, await closeB.result] {
            guard case .failure(let error) = result else { XCTFail("close lost acquisition error"); continue }
            XCTAssertEqual(error as? WalkthroughOwner.Failure, .unavailable)
        }
        XCTAssertEqual(owner.status, .closed(.unavailable))
        do { try await owner.close(); XCTFail("later close lost shared error") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .unavailable) }
        let reopened = try await WalkthroughActions.openExisting(at: location); try await reopened.close()
    }
    func testOwnerSourceRetryFulfillsOriginalCommandButNeverResumesPausedObservation() async throws {
        let failSource = CoordinatorBox(true), calls = CoordinatorBox<[String]>([])
        let url = CoordinatorHTTP.register { request in calls.change { $0.append(request.httpMethod!) }; return Data(#"{"id":"receipt","state":"failed"}"#.utf8) }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try owner.installSession(ownerSession(url)); try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        let route = owner.openProject(try RepoAddress("o/r"))
        let detail = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source(), failing: failSource), route: route)
        detail.setWalkthroughActive(true); await detail.load(route.address)
        XCTAssertNotNil(detail.error); XCTAssertTrue(try snapshot(location).records.isEmpty)
        failSource.change { $0 = false }; await detail.load(route.address); await ownerUntil { detail.preparationPaused }
        let bytes = try Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json"))
        await detail.load(route.address); await detail.loadIfNeeded(route.address)
        XCTAssertEqual(calls.read(), ["POST"]); XCTAssertEqual(try Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json")), bytes)
        detail.resumeWalkthrough(); await ownerUntil { calls.read().count == 2 && detail.preparationPaused }
        try await owner.close(); XCTAssertEqual(calls.read(), ["POST", "GET"])
    }
    func testOwnerLateCompletedReceiptCapturesAfterLiveEligibilityRevocation() async throws {
        let live = CoordinatorBox(true), completed = expectation(description: "receipt proof completed")
        let url = CoordinatorHTTP.register { _ in Data(#"{"id":"receipt","state":"writing","reason_code":"accepted","github_id":42}"#.utf8) }
        var env = environment(); env.afterReceiptCompletion = { live.change { $0 = false }; completed.fulfill() }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: env)
        try owner.installSession(ownerSession(url, live: { live.read() })); try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        let route = owner.openProject(try RepoAddress("o/r")), detail = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: owner.restoreProject(try RepoAddress("o/other")))
        let actual = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: route)
        actual.setWalkthroughActive(true); await actual.load(route.address)
        await fulfillment(of: [completed], timeout: 5)
        owner.invalidateEligibility(); try await owner.close()
        let row = try XCTUnwrap(snapshot(location).records.first)
        XCTAssertEqual(row.receiptID, "receipt"); XCTAssertEqual(row.state, .writing); XCTAssertEqual(row.reasonCode, "accepted")
        XCTAssertEqual(actual.preview?.description, "source"); XCTAssertNil(actual.walkthroughProgress); XCTAssertFalse(detail.recoveryRequired)
    }
    func testOwnerGuestDismissalAndBrowsingPathMismatchCannotCreateOrRestoreAuthority() async throws {
        let calls = CoordinatorBox(0), forbidden = CoordinatorBox(true), unexpected = expectation(description: "revoked routes stay public")
        unexpected.isInverted = true
        let url = CoordinatorHTTP.register { _ in if forbidden.read() { unexpected.fulfill() }; calls.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"failed"}"#.utf8) }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment()), address = try RepoAddress("o/r")
        let guest = owner.openProject(address)
        try owner.installSession(ownerSession(url))
        let dismissed = owner.openProject(address); owner.dismiss(dismissed)
        let wrongPath = owner.openProject(address), navigation = owner.navigationGeneration
        try owner.installSession(ownerSession(url.appendingPathComponent("other")))
        XCTAssertNotEqual(owner.navigationGeneration, navigation)
        try owner.installSession(ownerSession(url)); try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        var stores: [DetailStore] = []
        for route in [guest, dismissed, wrongPath, owner.restoreProject(address)] {
            let detail = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: route)
            detail.setWalkthroughActive(true); await detail.load(address); stores.append(detail)
        }
        await fulfillment(of: [unexpected], timeout: 1)
        XCTAssertTrue(try snapshot(location).records.isEmpty)
        forbidden.change { $0 = false }
        let deliberate = owner.openProject(address), detail = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: deliberate)
        XCTAssertNotEqual(deliberate.generation, wrongPath.generation)
        detail.setWalkthroughActive(true); await detail.load(address); await ownerUntil { detail.preparationPaused }
        try await owner.close(); XCTAssertEqual(calls.read(), 1)
    }
    func testOwnerInactiveSDKStatusBlocksTokenButPreservesAlreadyKnownCommand() async throws {
        let calls = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in calls.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"failed"}"#.utf8) }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try owner.installSession(ownerSession(url))
        let route = owner.openProject(try RepoAddress("o/r"))
        try owner.installSession(ownerSession(url, active: false))
        let detail = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: route)
        detail.setWalkthroughActive(true); await detail.load(route.address)
        try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        XCTAssertEqual(calls.read(), 0); XCTAssertTrue(try snapshot(location).records.isEmpty)
        try owner.installSession(ownerSession(url)); await ownerUntil { detail.preparationPaused }
        try await owner.close(); XCTAssertEqual(calls.read(), 1)
    }

    func testOwnerReopenRetainsFullFactAndRequiresExplicitResumeAfterRecovery() async throws {
        let fail = CoordinatorBox(false), forbidden = CoordinatorBox(false), calls = CoordinatorBox<[String]>([])
        let unexpected = expectation(description: "reopen and reconciliation do not dispatch"); unexpected.isInverted = true
        let url = CoordinatorHTTP.register { request in
            if forbidden.read() { unexpected.fulfill() }
            calls.change { $0.append(request.httpMethod!) }
            if request.httpMethod == "POST" {
                fail.change { $0 = true }
                return Data(#"{"id":"receipt","state":"writing","reason_code":"retained","poll_after_ms":250}"#.utf8)
            }
            return Data(#"{"id":"receipt","state":"failed"}"#.utf8)
        }
        var env = environment(); env.beforeFileOperation = { if $0 == .markerPrivacy && fail.read() { throw IntentFileStoreError.unavailable } }
        let location = try location(), config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: env)
        try owner.installSession(ownerSession(url)); try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        let route = owner.openProject(try RepoAddress("o/r")), detail = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: route)
        detail.setWalkthroughActive(true); await detail.load(route.address); await ownerUntil { detail.walkthroughStorageFailure != nil }
        XCTAssertNil(try snapshot(location).records.first?.receiptID)
        fail.change { $0 = false }; forbidden.change { $0 = true }
        try await owner.reopenExistingStore()
        XCTAssertEqual(try snapshot(location).records.first?.reasonCode, "retained")
        try owner.installSession(ownerSession(url))
        await fulfillment(of: [unexpected], timeout: 1)
        XCTAssertTrue(detail.recoveryRequired); XCTAssertEqual(calls.read(), ["POST"])
        forbidden.change { $0 = false }; detail.resumeWalkthrough(); await ownerUntil { detail.preparationPaused }
        try await owner.close(); XCTAssertEqual(calls.read(), ["POST", "GET"])
    }

    func testOwnerWeakRegistrationBookkeepingDoesNotInvalidateConstructingView() async throws {
        let url = URL(string: "https://configured.test")!, config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: try location(), environment: environment())
        try owner.installSession(ownerSession(url))
        let route = owner.openProject(try RepoAddress("o/r")), api = OwnerSourceAPI(preview: try source())
        let invalidated = CoordinatorBox(0)
        let first = withObservationTracking { owner.makeDetailStore(api: api, route: route) } onChange: { invalidated.change { $0 += 1 } }
        let second = owner.makeDetailStore(api: api, route: route)
        XCTAssertEqual(invalidated.read(), 0, "SwiftUI destination construction must not invalidate itself through weak registration")
        let recoveryChanged = CoordinatorBox(false)
        withObservationTracking { XCTAssertFalse(first.recoveryRequired) } onChange: { recoveryChanged.change { $0 = true } }
        owner.requireRecovery()
        XCTAssertTrue(recoveryChanged.read()); XCTAssertTrue(first.recoveryRequired); XCTAssertTrue(second.recoveryRequired)
        try await owner.close()
    }

}


private struct OwnerSourceAPI: RepositoryAPI {
    let preview: RepoPreview
    var failing: CoordinatorBox<Bool>? = nil
    func feed(cursor: String?) async throws -> Feed { throw APIError.invalidResponse }
    func preview(_ address: RepoAddress) async throws -> RepoPreview {
        if failing?.read() == true { throw URLError(.notConnectedToInternet) }; return preview
    }
}

extension WalkthroughCoordinatorTests {
    func testOwnerStorageRefusalIsObservableOnlyForExactRetainedConsumerAndRetryDoesNotInitialize() async throws {
        let url = URL(string: "https://configured.test/api")!, location = try location()
        let config = try WalkthroughOwner.Configuration(configuredBaseURL: url, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        let api = OwnerSourceAPI(preview: try source())
        let guest = owner.makeDetailStore(api: api, route: owner.openProject(try RepoAddress("o/r")))
        try owner.installSession(WalkthroughOwner.Session(owner: .account(instance: "instance", userID: "user"), sessionID: "s",
            browsingBaseURL: url, isActive: true, eligible: false, token: { XCTFail("storage retry acquired token"); return nil }, isCurrent: { true }))
        let route = owner.openProject(try RepoAddress("o/r")), detail = owner.makeDetailStore(api: api, route: route)
        await detail.load(route.address)
        let changed = CoordinatorBox(false)
        withObservationTracking { XCTAssertNil(detail.walkthroughStorageFailure) } onChange: { changed.change { $0 = true } }
        do { try await owner.start(.established); XCTFail("established absence") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .absence) }
        XCTAssertTrue(changed.read()); XCTAssertEqual(detail.walkthroughStorageFailure, .absence)
        XCTAssertNil(guest.walkthroughStorageFailure)
        owner.requireRecovery()
        do { try await detail.retryWalkthroughStorage(); XCTFail("retry initialized absence") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .absence) }
        XCTAssertEqual(detail.walkthroughStorageFailure, .absence); XCTAssertTrue(detail.recoveryRequired)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.storeURL.path))
        let initialized = try await WalkthroughActions.initializeEmpty(at: location)
        try await initialized.close()
        try await detail.retryWalkthroughStorage()
        XCTAssertNil(detail.walkthroughStorageFailure); XCTAssertTrue(detail.recoveryRequired)
        XCTAssertEqual(try snapshot(location).records.count, 0)
        owner.dismiss(route)
        XCTAssertNil(detail.walkthroughStorageFailure)
        do { try await detail.retryWalkthroughStorage(); XCTFail("dismissed consumer retried") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .invalidTransition) }
        try await owner.close()
    }
    func testOwnerMismatchedSourceAndRegistrationOverflowCannotRetryStorage() async throws {
        let url = URL(string: "https://configured.test/api")!, location = try location()
        let owner = ownerWithPreferences(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: location, environment: environment())
        try owner.installSession(WalkthroughOwner.Session(owner: .account(instance: "instance", userID: "user"), sessionID: "s",
            browsingBaseURL: url, isActive: true, eligible: false, token: { nil }, isCurrent: { true }))
        let route = owner.openProject(try RepoAddress("o/r")), api = OwnerSourceAPI(preview: try source())
        let registered = (0..<256).map { _ in owner.makeDetailStore(api: api, route: route) }
        let overflow = owner.makeDetailStore(api: api, route: route)
        await registered[0].load(try RepoAddress("other/repo")); await overflow.load(route.address)
        do { try await owner.start(.established) } catch {}
        for store in [registered[0], overflow] {
            XCTAssertNil(store.walkthroughStorageFailure)
            do { try await store.retryWalkthroughStorage(); XCTFail("ineligible consumer retried") } catch { XCTAssertEqual(error as? WalkthroughOwner.Failure, .invalidTransition) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.storeURL.path)); try await owner.close()
    }
}

extension WalkthroughCoordinatorTests {
    func testDisabledOwnerTracksPresentationBindingWithoutStorageOrProtectedWork() async throws {
        let location = try location(), url = URL(string: "https://configured.test/api")!
        var env = environment(); env.beforeFileOperation = { _ in XCTFail("Disabled presentation binding touched storage") }
        let owner = ownerWithPreferences(configuration: .disabled, location: location, environment: env)
        func session(_ user: String, _ id: String) -> WalkthroughOwner.Session {
            .init(owner: .account(instance: "instance", userID: user), sessionID: id, browsingBaseURL: url,
                isActive: true, eligible: true, token: { XCTFail("Disabled owner acquired a token"); return nil }, isCurrent: { true })
        }
        try owner.installSession(session("A", "A"))
        let navigationA = owner.navigationGeneration, bindingA = owner.sessionBindingGeneration
        try owner.installSession(nil); try owner.installSession(session("A", "B"))
        XCTAssertEqual(owner.navigationGeneration, navigationA); XCTAssertNotEqual(owner.sessionBindingGeneration, bindingA)
        let bindingB = owner.sessionBindingGeneration
        try owner.installSession(session("A", "B")); XCTAssertEqual(owner.sessionBindingGeneration, bindingB)
        try owner.installSession(session("C", "C")); XCTAssertNotEqual(owner.navigationGeneration, navigationA)
        let navigationC = owner.navigationGeneration
        owner.revokeBinding(); XCTAssertNotEqual(owner.navigationGeneration, navigationC)
        XCTAssertEqual(owner.status, .disabled)
        try await owner.start(.firstUseInspection)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.storeURL.path)); try await owner.close()
    }
}

extension WalkthroughCoordinatorTests {
    func testBrowsingMismatchRevokesRetainedAuthorityEvenWhileSessionIsNil() async throws {
        for target in [URL(string: "https://other.test/api"), URL(string: "https://configured.test/other"), nil] {
            let url = URL(string: "https://configured.test/api")!, location = try location()
            let owner = ownerWithPreferences(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: location, environment: environment())
            let context = WalkthroughOwner.Session(owner: .account(instance: "instance", userID: "user"), sessionID: "A", browsingBaseURL: url,
                isActive: true, eligible: true, token: { XCTFail("Unstarted owner acquired token"); return nil }, isCurrent: { true })
            try owner.installSession(context)
            let route = owner.openProject(try RepoAddress("o/r")), generation = owner.navigationGeneration
            owner.requireRecovery(); try owner.installSession(nil)
            owner.updateBrowsingEndpoint(URL(string: "https://CONFIGURED.test:443/api/")!)
            XCTAssertEqual(owner.navigationGeneration, generation); XCTAssertTrue(owner.recoveryRequired(for: route))
            owner.updateBrowsingEndpoint(target)
            XCTAssertNotEqual(owner.navigationGeneration, generation); XCTAssertFalse(owner.recoveryRequired(for: route))
            owner.updateBrowsingEndpoint(url); try owner.installSession(context)
            XCTAssertFalse(owner.recoveryRequired(for: route), "Matching endpoint return cannot resurrect the old command")
            let detail = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: route)
            XCTAssertFalse(detail.recoveryRequired)
            XCTAssertFalse(FileManager.default.fileExists(atPath: location.storeURL.path)); try await owner.close()
        }
    }
}

extension WalkthroughCoordinatorTests {
    func testDetailEvidenceIdentityIsStableAcrossWithdrawalAndChangesWithAcceptedContent() async throws {
        let changed = CoordinatorBox(false)
        let url = CoordinatorHTTP.register { _ in
            let description = changed.read() ? "changed" : "story"
            return Data("{\"id\":\"receipt\",\"state\":\"ready\",\"preview\":{\"presentation\":\"walkthrough\",\"id\":\"story\",\"owner\":\"o\",\"name\":\"r\",\"slug\":\"o/r\",\"kind\":\"library\",\"description\":\"\(description)\",\"github_url\":\"https://github.com/o/r\",\"github_id\":42}}".utf8)
        }
        let owner = ownerWithPreferences(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: try location(), environment: environment())
        try owner.installSession(ownerSession(url)); try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        let route = owner.openProject(try RepoAddress("o/r")), detail = owner.makeDetailStore(api: OwnerSourceAPI(preview: try source()), route: route)
        await detail.load(route.address)
        let sourceID = try XCTUnwrap(detail.previewIdentity); XCTAssertEqual(sourceID.count, 64)
        detail.setWalkthroughActive(true); await ownerUntil { detail.preview?.isWalkthrough == true }
        let acceptedID = try XCTUnwrap(detail.previewIdentity); XCTAssertNotEqual(acceptedID, sourceID)
        detail.setWalkthroughActive(false); XCTAssertEqual(detail.previewIdentity, sourceID)
        detail.setWalkthroughActive(true); await ownerUntil { detail.preview?.isWalkthrough == true }
        XCTAssertEqual(detail.previewIdentity, acceptedID)
        detail.setWalkthroughActive(false); changed.change { $0 = true }
        detail.setWalkthroughActive(true); await ownerUntil { detail.preview?.description == "changed" }
        XCTAssertNotEqual(detail.previewIdentity, acceptedID)
        owner.invalidateEligibility(); XCTAssertEqual(detail.previewIdentity, sourceID)
        try await owner.close()
    }
}
