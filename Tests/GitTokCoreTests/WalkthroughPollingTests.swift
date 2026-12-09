import Foundation
import XCTest
@testable import GitTokCore

extension WalkthroughCoordinatorTests {
    private var readyBody: Data {
        Data(#"{"id":"receipt","state":"ready","github_id":42,"preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"story","github_url":"https://github.com/o/r","github_id":42}}"#.utf8)
    }
    private func validPollingDelay(_ response: WalkthroughReceiptResponse) -> Int? {
        try? response.polling?.get()
    }
    func testPollingDelaySurvivesMalformedPendingDisplayFields() throws {
        for invalid in [#""preview":false"#, #""stage":false"#, #""message":3"#] {
            let response = WalkthroughReceiptDecoder.decode(Data((#"{"id":"receipt","state":"queued","poll_after_ms":5000,"# + invalid + "}").utf8), statusCode: 202, origin: .receiptGET)
            XCTAssertEqual(response.observation?.disposition, .queued)
            XCTAssertNotNil(response.presentationFailure)
            XCTAssertEqual(validPollingDelay(response), 5000)
        }
    }
    func testPollingPostPendingCaptureThenPacedGetAndReady() async throws {
        let location = try location(), requests = CoordinatorBox<[String]>([]), delays = CoordinatorBox<[Int64]>([]), mono = CoordinatorBox<Int64>(0)
        let ready = readyBody
        let url = CoordinatorHTTP.register { request in
            requests.change { $0.append(request.httpMethod!) }
            if request.httpMethod == "POST" { return Data(#"{"id":"receipt","state":"queued","github_id":42,"poll_after_ms":5000,"preview":false}"#.utf8) }
            let stored = try IntentSnapshotCodec.decode(Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json")))
            XCTAssertEqual(stored.records.first?.receiptID, "receipt"); XCTAssertEqual(stored.records.first?.state, .queued)
            return ready
        }
        var env = environment(); env.monotonic = { mono.read() }
        env.sleep = { delay in
            if delay <= 5000 { delays.change { $0.append(delay) }; mono.change { $0 += delay } }
            else { try await Task.sleep(for: .milliseconds(delay)) }
        }
        let context = try session(url), route = route(context), coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let done = expectation(description: "run finishes"), displayed = CoordinatorBox(false)
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { update in
            if case .ready = update { displayed.change { $0 = true }; done.fulfill() }
            if case .paused = update { done.fulfill() }
        }
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(requests.read(), ["POST", "GET"]); XCTAssertEqual(delays.read(), [5000]); XCTAssertTrue(displayed.read())
        XCTAssertEqual(try snapshot(location).records.first?.state, .ready)
        try await coordinator.close()
    }
    func testPollingIneligibleDemandCannotReviveThroughSessionOrSourceUpdate() async throws {
        let requests = CoordinatorBox<[String]>([]), unexpected = expectation(description: "no latent request")
        unexpected.isInverted = true
        let forbidden = CoordinatorBox(true)
        let url = CoordinatorHTTP.register { request in
            if forbidden.read() { unexpected.fulfill() }
            requests.change { $0.append(request.httpMethod!) }
            return Data(#"{"id":"receipt","state":"failed"}"#.utf8)
        }
        let context = try session(url)
        let inactive = try WalkthroughResolverSession(owner: context.owner, sessionID: context.sessionID, endpoint: context.endpoint,
            deployment: "d", realm: "r", epoch: context.epoch, eligible: false, token: { "fixture.token" })
        let location = try location(), route = route(context), coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        coordinator.installSession(inactive); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let done = expectation(description: "explicit eligible resume")
        let subscription = coordinator.subscribe(routeID: route.id, source: nil) { if case .paused = $0, !forbidden.read() { done.fulfill() } }
        coordinator.resume(subscriptionID: subscription)
        coordinator.installSession(context); coordinator.updateSource(subscriptionID: subscription, source: try source())
        await fulfillment(of: [unexpected], timeout: 1)
        XCTAssertTrue(try snapshot(location).records.isEmpty); XCTAssertTrue(requests.read().isEmpty)
        forbidden.change { $0 = false }; coordinator.resume(subscriptionID: subscription)
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(requests.read(), ["POST"])
        try await coordinator.close()
    }
    func testPollingPendingCallbacksRecheckEligibilityForEveryRecipient() async throws {
        for cut in ["ineligible", "deadline", "source", "cancel"] {
            let requests = CoordinatorBox<[String]>([]), mono = CoordinatorBox<Int64>(0)
            let url = CoordinatorHTTP.register { request in requests.change { $0.append(request.httpMethod!) }; return Data(#"{"id":"receipt","state":"queued","poll_after_ms":250}"#.utf8) }
            let context = try session(url), route = route(context), invalidSource = try source("o/other")
            let inactive = try WalkthroughResolverSession(owner: context.owner, sessionID: context.sessionID, endpoint: context.endpoint,
                deployment: "d", realm: "r", epoch: context.epoch, eligible: false, token: { "fixture.token" })
            var env = environment(); env.monotonic = { mono.read() }
            let location = try location(), coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
            coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let delivered = expectation(description: "first pending revokes \(cut)")
            var count = 0
            let tokens = CoordinatorBox<[UUID]>([])
            for _ in 0..<2 {
                let token = coordinator.subscribe(routeID: route.id, source: try source()) {
                    if case .pending = $0 {
                        count += 1
                        if count == 1 {
                            switch cut {
                            case "ineligible": coordinator.installSession(inactive)
                            case "deadline": mono.change { $0 = 180_000 }
                            case "source": for token in tokens.read() { coordinator.updateSource(subscriptionID: token, source: invalidSource) }
                            default: withUnsafeCurrentTask { $0?.cancel() }
                            }
                            delivered.fulfill()
                        }
                    }
                }
                tokens.change { $0.append(token) }
            }
            await fulfillment(of: [delivered], timeout: 5)
            try await coordinator.close()
            XCTAssertEqual(count, 1, cut); XCTAssertEqual(requests.read(), ["POST"])
            XCTAssertEqual(try snapshot(location).records.first?.state, .queued)
        }
    }

    private func seedPollingReceipt(at location: IntentStoreLocation, context: WalkthroughResolverSession) async throws {
        let key = key
        let store = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, makeKey: { key })
        let selected = try await store.prepare(scope: context.scope, request: request)
        _ = try await store.recordReceipt(scope: context.scope, request: request, key: selected.key,
            observation: WalkthroughReceiptObservation(receiptID: WalkthroughReceiptID("receipt"), origin: .postResponse, disposition: .queued, githubID: 42))
        try await store.close()
    }
    func testPollingCountsAtMost120GetsIncludingInitialSavedReceiptAndLastTokenFailure() async throws {
        for mode in ["post", "saved", "tokenFailure"] {
            let calls = CoordinatorBox<[String]>([]), tokens = CoordinatorBox(0), mono = CoordinatorBox<Int64>(0), sleeps = CoordinatorBox(0)
            let url = CoordinatorHTTP.register { request in calls.change { $0.append(request.httpMethod!) }; return Data(#"{"id":"receipt","state":"queued","github_id":42,"poll_after_ms":250}"#.utf8) }
            let context = try session(url) { tokens.change { $0 += 1 }; return mode == "tokenFailure" && tokens.read() == 120 ? nil : "fixture.token" }
            var env = environment(); env.monotonic = { mono.read() }
            env.sleep = { delay in
                if delay == 250 { sleeps.change { $0 += 1 }; mono.change { $0 += delay } }
                else { try await Task.sleep(for: .milliseconds(delay)) }
            }
            let location = try location(), route = route(context)
            let coordinator: WalkthroughCoordinator
            if mode == "post" { coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env) }
            else {
                try await seedPollingReceipt(at: location, context: context)
                coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
            }
            coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: mode == "post" ? WalkthroughFirstOpenCommand(route: route) : nil)
            let stopped = expectation(description: "bounded \(mode) observation")
            var pending = 0, subscription: UUID?
            let source = try source()
            subscription = coordinator.subscribe(routeID: route.id, source: source) {
                if case .pending = $0 {
                    pending += 1
                    if pending == 60 { _ = coordinator.subscribe(routeID: route.id, source: source) { _ in } }
                    if pending == 80 { coordinator.resume(subscriptionID: subscription!) }
                }
                if case .paused = $0 { stopped.fulfill() }
            }
            await fulfillment(of: [stopped], timeout: 15)
            XCTAssertEqual(calls.read().filter { $0 == "POST" }.count, mode == "post" ? 1 : 0)
            XCTAssertEqual(calls.read().filter { $0 == "GET" }.count, mode == "tokenFailure" ? 119 : 120)
            XCTAssertEqual(tokens.read(), mode == "post" ? 121 : 120)
            XCTAssertEqual(sleeps.read(), mode == "post" ? 120 : 119)
            XCTAssertLessThan(mono.read(), 180_000)
            coordinator.updateSource(subscriptionID: subscription!, source: source)
            coordinator.installSession(context) // Neither unchanged input can restart the exhausted run.
            try await coordinator.close()
        }
    }
    func testPollingOriginalRunDeadlineIncludesEveryWaitAndNeverResets() async throws {
        for cut in ["paced", "token", "storage", "sleep"] {
            let mono = CoordinatorBox<Int64>(0), requests = CoordinatorBox<[String]>([]), capturing = CoordinatorBox(false)
            let url = CoordinatorHTTP.register { request in
                requests.change { $0.append(request.httpMethod!) }; capturing.change { $0 = true }
                return Data(#"{"id":"receipt","state":"queued","poll_after_ms":5000}"#.utf8)
            }
            let context = try session(url) { if cut == "token" { mono.change { $0 = 180_000 } }; return "fixture.token" }
            var env = environment(); env.monotonic = { mono.read() }
            env.beforeFileOperation = { step in if cut == "storage" && capturing.read() && step == .finalValidation { mono.change { $0 = 180_000 } } }
            env.sleep = { delay in
                if delay == 5000 { mono.change { $0 = cut == "sleep" ? 180_000 : $0 + delay } }
                else { try await Task.sleep(for: .milliseconds(delay)) }
            }
            let location = try location(), route = route(context), coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
            coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let stopped = expectation(description: "deadline includes \(cut)")
            _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { stopped.fulfill() } }
            await fulfillment(of: [stopped], timeout: 10)
            XCTAssertEqual(requests.read().filter { $0 == "POST" }.count, cut == "token" ? 0 : 1)
            XCTAssertEqual(requests.read().filter { $0 == "GET" }.count, cut == "paced" ? 35 : 0)
            XCTAssertEqual(mono.read(), cut == "paced" ? 175_000 : 180_000)
            XCTAssertEqual(try snapshot(location).records.first?.receiptID, cut == "token" ? nil : "receipt")
            try await coordinator.close()
        }
    }
    func testPollingEachCompletedGetCapturesBeforeLateCancellation() async throws {
        let location = try location(), requests = CoordinatorBox<[String]>([]), completed = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { request in
            requests.change { $0.append(request.httpMethod!) }
            if request.httpMethod == "POST" { return Data(#"{"id":"receipt","state":"queued","reason_code":"first","poll_after_ms":250}"#.utf8) }
            let stored = try IntentSnapshotCodec.decode(Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json")))
            XCTAssertEqual(stored.records.first?.reasonCode, "first")
            return Data(#"{"id":"receipt","state":"writing","reason_code":"last","poll_after_ms":250}"#.utf8)
        }
        var env = environment()
        env.sleep = { delay in if delay != 250 { try await Task.sleep(for: .milliseconds(delay)) } }
        env.afterReceiptEOF = { completed.change { $0 += 1 }; if completed.read() == 2 { withUnsafeCurrentTask { $0?.cancel() } } }
        let context = try session(url), route = route(context), coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let stopped = expectation(description: "late GET captured")
        _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { stopped.fulfill() } }
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertEqual(requests.read(), ["POST", "GET"])
        XCTAssertEqual(try snapshot(location).records.first?.state, .writing); XCTAssertEqual(try snapshot(location).records.first?.reasonCode, "last")
        try await coordinator.close()
    }
    func testPollingLearnedIdentityReplacesOnlyPostReplayWatchdog() async throws {
        let mono = CoordinatorBox<Int64>(0), wall = CoordinatorBox<Int64>(100), calls = CoordinatorBox<[String]>([])
        let replayGate = CoordinatorGate(), pollGate = CoordinatorGate()
        let replayArmed = expectation(description: "replay watchdog"), polling = expectation(description: "pending sleep"), obsoleteReturned = expectation(description: "obsolete watchdog cancelled")
        let ready = readyBody
        let url = CoordinatorHTTP.register { request in
            calls.change { $0.append(request.httpMethod!) }
            return request.httpMethod == "POST" ? Data(#"{"id":"receipt","state":"queued","poll_after_ms":250}"#.utf8) : ready
        }
        let location = try location(), context = try session(url), route = route(context), key = key
        let seed = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, makeKey: { key })
        let saved = try await seed.prepare(scope: context.scope, request: request); try await seed.close()
        wall.change { $0 = saved.replayUntil - 10 }
        var env = environment(); env.wall = { wall.read() }; env.monotonic = { mono.read() }
        env.sleep = { delay in
            if delay == 10 { replayArmed.fulfill(); await replayGate.wait(); XCTAssertTrue(Task.isCancelled); obsoleteReturned.fulfill() }
            else if delay == 250 { polling.fulfill(); await pollGate.wait(); mono.change { $0 += 250 } }
            else { try await Task.sleep(for: .milliseconds(delay)) }
        }
        let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: env)
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: nil)
        let finished = expectation(description: "receipt GET survives original replay expiry")
        var readyCount = 0
        _ = coordinator.subscribe(routeID: route.id, source: try source()) {
            if case .ready = $0 { readyCount += 1; finished.fulfill() }
            if case .paused = $0 { finished.fulfill() }
        }
        await fulfillment(of: [replayArmed, polling], timeout: 5)
        XCTAssertEqual(try snapshot(location).records.first?.receiptID, "receipt")
        mono.change { $0 = 20 }; wall.change { $0 = saved.replayUntil + 1 }
        await replayGate.release(); await fulfillment(of: [obsoleteReturned], timeout: 5)
        await pollGate.release(); await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(calls.read(), ["POST", "GET"]); XCTAssertEqual(readyCount, 1)
        try await coordinator.close()
    }

    func testPollingHintValidityIsIndependentButReadyAcceptanceRemainsStrict() throws {
        for (fragment, expected) in [("", 1000), (#","poll_after_ms":null"#, 1000), (#","poll_after_ms":-1"#, 250), (#","poll_after_ms":9223372036854775807"#, 5000)] {
            let json = #"{"id":"receipt","state":"queued","preview":false"# + fragment + "}"
            let response = WalkthroughReceiptDecoder.decode(Data(json.utf8), statusCode: 202, origin: .receiptGET)
            XCTAssertEqual(validPollingDelay(response), expected); XCTAssertNotNil(response.presentationFailure)
        }
        for fragment in [#""poll_after_ms":true"#, #""poll_after_ms":1.0"#, #""poll_after_ms":1e3"#, #""poll_after_ms":"250""#, #""poll_after_ms":9223372036854775808"#, #""poll_after_ms":250,"poll_after_ms":250"#] {
            let response = WalkthroughReceiptDecoder.decode(Data((#"{"id":"receipt","state":"queued","preview":false,"# + fragment + "}").utf8), statusCode: 202, origin: .receiptGET)
            XCTAssertNil(validPollingDelay(response)); XCTAssertEqual(response.observation?.disposition, .queued)
            let ready = String(decoding: readyBody, as: UTF8.self).dropLast() + "," + fragment + "}"
            let rejectedReady = WalkthroughReceiptDecoder.decode(Data(ready.utf8), statusCode: 202, origin: .receiptGET)
            XCTAssertEqual(rejectedReady.observation?.disposition, .ready); XCTAssertNil(rejectedReady.presentation)
        }
    }
    func testPollingProtocolAndTrustFailuresPauseWithoutAutomaticRetry() async throws {
        let endings = [#"{"id":"receipt","state":"unavailable","unavailability_kind":"transient"}"#,
            #"{"id":"receipt","state":"future"}"#, #"{"id":"receipt","state":"failed"}"#,
            #"{"id":"receipt","state":"queued","poll_after_ms":false}"#,
            #"{"id":"receipt","state":"queued","github_id":false}"#, "untrusted"]
        for ending in endings {
            let calls = CoordinatorBox<[String]>([]), sleeps = CoordinatorBox(0)
            let url = CoordinatorHTTP.register { request in
                calls.change { $0.append(request.httpMethod!) }
                if request.httpMethod == "POST" { return Data(#"{"id":"receipt","state":"queued","poll_after_ms":250}"#.utf8) }
                if ending == "untrusted" { throw URLError(.serverCertificateUntrusted) }
                return Data(ending.utf8)
            }
            var env = environment(); env.sleep = { delay in
                if delay == 250 { sleeps.change { $0 += 1 } } else { try await Task.sleep(for: .milliseconds(delay)) }
            }
            let location = try location(), context = try session(url), route = route(context)
            let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
            coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let stopped = expectation(description: ending)
            _ = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { stopped.fulfill() } }
            await fulfillment(of: [stopped], timeout: 5)
            try await coordinator.close()
            XCTAssertEqual(calls.read(), ["POST", "GET"]); XCTAssertEqual(sleeps.read(), 1)
            XCTAssertEqual(try snapshot(location).records.first?.receiptID, "receipt")
        }
    }
    func testInterruptedReceiptReadsRecoverOrPauseWithinTheSameJob() async throws {
        for interruptions in [1, 3] {
            let methods = CoordinatorBox<[String]>([]), delays = CoordinatorBox<[Int64]>([])
            let ready = readyBody
            let url = CoordinatorHTTP.register { request in
                methods.change { $0.append(request.httpMethod!) }
                if request.httpMethod == "POST" {
                    return Data(#"{"id":"receipt","state":"queued","github_id":42,"poll_after_ms":1500}"#.utf8)
                }
                XCTAssertTrue(request.url!.path.hasSuffix("/v1/walkthroughs/receipt"))
                if methods.read().count - 1 <= interruptions { throw URLError(.networkConnectionLost) }
                return ready
            }
            var env = environment()
            env.sleep = { delay in
                if delay <= 2000 { delays.change { $0.append(delay) } }
                else { try await Task.sleep(for: .milliseconds(delay)) }
            }
            let location = try location(), context = try session(url), route = route(context)
            let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
            coordinator.installSession(context)
            coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let done = expectation(description: "delivery or bounded pause")
            _ = coordinator.subscribe(routeID: route.id, source: try source()) { update in
                switch update {
                case .ready: XCTAssertEqual(interruptions, 1); done.fulfill()
                case .paused: XCTAssertEqual(interruptions, 3); done.fulfill()
                default: break
                }
            }
            await fulfillment(of: [done], timeout: 5)
            try await coordinator.close()
            XCTAssertEqual(methods.read(), interruptions == 1 ? ["POST", "GET", "GET"] : ["POST", "GET", "GET", "GET"])
            XCTAssertEqual(delays.read(), interruptions == 1 ? [1500, 1500] : [1500, 1500, 2000])
            let saved = try snapshot(location).records
            XCTAssertEqual(saved.count, 1)
            XCTAssertEqual(saved.first?.receiptID, "receipt")
            XCTAssertEqual(saved.first?.state, interruptions == 1 ? .ready : .queued)
        }
    }
    func testPollingLaterCaptureFailureRetainsLatestFullFactForReopen() async throws {
        let failing = CoordinatorBox(false), calls = CoordinatorBox<[String]>([])
        let url = CoordinatorHTTP.register { request in
            calls.change { $0.append(request.httpMethod!) }
            if request.httpMethod == "POST" { return Data(#"{"id":"receipt","state":"queued","reason_code":"first","poll_after_ms":250}"#.utf8) }
            failing.change { $0 = true }
            return Data(#"{"id":"receipt","state":"writing","reason_code":"last","github_id":42,"retry_until":"1970-01-01T00:00:01.000Z","poll_after_ms":250}"#.utf8)
        }
        var env = environment()
        env.sleep = { delay in if delay != 250 { try await Task.sleep(for: .milliseconds(delay)) } }
        env.beforeFileOperation = { if $0 == .markerPrivacy && failing.read() { throw IntentFileStoreError.unavailable } }
        let location = try location(), context = try session(url), route = route(context)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let stopped = expectation(description: "GET capture failed")
        let subscription = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { stopped.fulfill() } }
        await fulfillment(of: [stopped], timeout: 5)
        coordinator.resume(subscriptionID: subscription)
        XCTAssertEqual(try snapshot(location).records.first?.reasonCode, "first")
        failing.change { $0 = false }; try await coordinator.reopenExisting()
        let row = try XCTUnwrap(snapshot(location).records.first)
        XCTAssertEqual(row.state, .writing); XCTAssertEqual(row.reasonCode, "last"); XCTAssertEqual(row.githubID, 42); XCTAssertEqual(row.replayUntil, 1000)
        try await coordinator.close(); XCTAssertEqual(calls.read(), ["POST", "GET"])
    }
    func testPollingDetailKeepsSourceUsableWhilePendingAndCloseWaitsForWorker() async throws {
        let gate = CoordinatorGate(), sleeping = expectation(description: "pending pacing"), cancelled = expectation(description: "worker cancelled")
        let calls = CoordinatorBox<[String]>([]), sourceData = try JSONEncoder().encode(source())
        let url = CoordinatorHTTP.register { request in
            if request.url!.path.hasSuffix("/preview") { return sourceData }
            calls.change { $0.append(request.httpMethod!) }; return Data(#"{"id":"receipt","state":"queued","poll_after_ms":250}"#.utf8)
        }
        var env = environment(); env.sleep = { delay in
            if delay == 250 { await withTaskCancellationHandler { sleeping.fulfill(); await gate.wait() } onCancel: { cancelled.fulfill() } }
            else { try await Task.sleep(for: .milliseconds(delay)) }
        }
        let location = try location(), context = try session(url), route = route(context)
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let detail = DetailStore(api: APIClient(baseURL: url, session: env.urlSession), coordinator: coordinator, routeID: route.id)
        await detail.load(try RepoAddress("o/r")); await fulfillment(of: [sleeping], timeout: 5)
        XCTAssertEqual(detail.preview?.description, "source"); XCTAssertNotNil(detail.walkthroughProgress)
        XCTAssertFalse(detail.preparationPaused); XCTAssertFalse(detail.isLoading); XCTAssertNil(detail.error)
        let finished = CoordinatorBox(0)
        let first = Task { try await coordinator.close(); finished.change { $0 += 1 } }
        await fulfillment(of: [cancelled], timeout: 5)
        let second = Task { try await coordinator.close(); finished.change { $0 += 1 } }
        first.cancel(); await Task.yield(); XCTAssertEqual(finished.read(), 0)
        do { let owner = try await WalkthroughActions.openExisting(at: location); try await owner.close(); XCTFail("close released owner before worker completion") }
        catch { XCTAssertEqual(error as? IntentFileStoreError, .busy) }
        await gate.release(); try await first.value; try await second.value
        XCTAssertEqual(finished.read(), 2); XCTAssertEqual(calls.read(), ["POST"])
        let owner = try await WalkthroughActions.openExisting(at: location); try await owner.close()
    }

    func testPollingRetiringJoinDemandIsClearedByEligibilityReplacement() async throws {
        let gate = CoordinatorGate(), sleeping = expectation(description: "first run sleeps"), calls = CoordinatorBox<[String]>([])
        let forbidden = CoordinatorBox(false), unexpected = expectation(description: "cleanup cannot resurrect revoked demand")
        unexpected.isInverted = true
        let url = CoordinatorHTTP.register { request in
            if forbidden.read() { unexpected.fulfill() }
            calls.change { $0.append(request.httpMethod!) }
            return request.httpMethod == "POST" ? Data(#"{"id":"receipt","state":"queued","poll_after_ms":250}"#.utf8) : Data(#"{"id":"receipt","state":"failed"}"#.utf8)
        }
        var env = environment(); env.sleep = { delay in
            if delay == 250 { sleeping.fulfill(); await gate.wait() } else { try await Task.sleep(for: .milliseconds(delay)) }
        }
        let location = try location(), context = try session(url), route = route(context)
        let inactive = try WalkthroughResolverSession(owner: context.owner, sessionID: context.sessionID, endpoint: context.endpoint,
            deployment: "d", realm: "r", epoch: context.epoch, eligible: false, token: { "fixture.token" })
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
        let original = coordinator.subscribe(routeID: route.id, source: try source()) { _ in }
        await fulfillment(of: [sleeping], timeout: 5)
        coordinator.unsubscribe(original)
        let resumed = expectation(description: "explicitly resumed after retirement")
        let waiting = coordinator.subscribe(routeID: route.id, source: try source()) { if case .paused = $0 { resumed.fulfill() } }
        coordinator.installSession(inactive); coordinator.installSession(context)
        coordinator.updateSource(subscriptionID: waiting, source: try source())
        forbidden.change { $0 = true }; await gate.release()
        await fulfillment(of: [unexpected], timeout: 1)
        XCTAssertEqual(calls.read(), ["POST"])
        forbidden.change { $0 = false }; coordinator.resume(subscriptionID: waiting)
        await fulfillment(of: [resumed], timeout: 5)
        try await coordinator.close(); XCTAssertEqual(calls.read(), ["POST", "GET"])
    }

}
