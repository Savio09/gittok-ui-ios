import Foundation
import Observation
import XCTest
@testable import GitTokCore

struct ResumeSourceAPI: RepositoryAPI {
    let value: CoordinatorBox<RepoPreview>
    var failure: CoordinatorBox<APIError?>? = nil
    func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
    func preview(_ address: RepoAddress) async throws -> RepoPreview {
        if let error = failure?.read() { throw error }
        return value.read()
    }
}

extension WalkthroughSuccessorTests {
    func testLegacyNilIDPaidBytesCannotBecomeChildSavedAuthority() async throws {
        for childPreviewID: Int64? in [nil, 43] {
            let f = try await seed(.ready), a = try legacyReady("Identical preview", previewID: nil)
            var childJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: a) as? [String: Any])
            childJSON["id"] = "00000000000000000000000000000008"; childJSON["github_id"] = 43
            var paid = childJSON["preview"] as! [String: Any]; paid["github_id"] = childPreviewID; childJSON["preview"] = paid
            let b = try JSONSerialization.data(withJSONObject: childJSON), source = CoordinatorBox(try checkSource(42))
            var adviceJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: checkBody("source_changed")) as? [String: Any])
            adviceJSON["expected_github_id"] = 42; let oldAdvice = try JSONSerialization.data(withJSONObject: adviceJSON)
            let held = expectation(description: "complete A advice retained"), release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            CheckHTTP.handler.change { $0 = { request in
                if request.url?.lastPathComponent == "successor-advice" { return oldAdvice }
                return request.httpMethod == "POST" ? b : a
            } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            env.afterAdviceCompletion = { held.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success) }
            let c = try await composeCheck(f, env: env, sourceAPI: ResumeSourceAPI(value: source))
            try await waitForResume { c.detail.preview?.isWalkthrough == true }
            XCTAssertNil(c.detail.preview?.githubId, "Legacy v1 remains compatible")
            c.preferences.toggleSaved(try XCTUnwrap(c.detail.preview))
            let original = PreviewEvidenceIdentity.digest(try XCTUnwrap(c.detail.preview))
            c.detail.checkNewWalkthrough(); await fulfillment(of: [held], timeout: 2)
            let verified = try await advice(f, name: "source_changed"), ack = try await f.owner.recordAdvice(verified)
            let child = try await f.owner.prepareSuccessor(ack), address = try RepoAddress("owner/project")
            source.change { $0 = try! checkSource(43) }; await c.detail.load(address); c.detail.suspendWalkthrough()
            let peer = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: c.owner.restoreProject(address))
            peer.setWalkthroughActive(true); await peer.load(address)
            try await waitForResume { peer.preparationPaused && c.detail.checkSelection?.key == child.saved.key }
            c.detail.resumeWalkthrough()
            try await waitForResume {
                childPreviewID == 43 ? c.detail.preview?.isWalkthrough == true
                    : c.detail.walkthroughMessage == "Walkthrough observation paused. Source remains available."
            }
            XCTAssertEqual(try snapshot(f).records.last?.state, .ready)
            XCTAssertEqual(c.detail.preview?.isWalkthrough, childPreviewID == 43)
            if childPreviewID == 43 {
                c.detail.updateSavedPreview(in: c.preferences, publication: c.detail.publication)
                XCTAssertEqual(c.preferences.saved.first?.githubId, 43)
                XCTAssertNotEqual(c.detail.previewIdentity, original)
            } else {
                XCTAssertNil(c.detail.walkthroughPresentationToken)
                XCTAssertEqual(c.preferences.saved.first.flatMap(PreviewEvidenceIdentity.digest), original)
            }
            release.signal(); try await waitForResume { c.detail.canCheckNewWalkthrough }
            if childPreviewID == 43 {
                XCTAssertEqual(c.preferences.saved.first?.githubId, 43)
                XCTAssertTrue(c.preferences.saved.first?.isWalkthrough == true)
                XCTAssertNotNil(c.detail.walkthroughPresentationToken)
            } else { XCTAssertFalse(c.preferences.saved.contains(where: \.isWalkthrough)) }
            XCTAssertEqual(f.keys.read(), 2); try await c.owner.close()
        }
    }
    func testNeverSubscribedDetailResumeBindsItsFirstAcknowledgedChildOnce() async throws {
        let f = try await seed(), child = try await resumeChild(f), calls = CoordinatorBox(0), body = resumeReady()
        CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env)
        try await waitForResume { c.detail.preparationPaused }
        let address = try RepoAddress("owner/project"), route = c.owner.restoreProject(address)
        let detail = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: route)
        await detail.load(address); XCTAssertNil(detail.checkSelection)
        detail.setWalkthroughActive(true); detail.resumeWalkthrough(); detail.resumeWalkthrough()
        try await waitForResume { detail.preview?.isWalkthrough == true }
        XCTAssertEqual(detail.checkSelection?.key, child.key); XCTAssertEqual(calls.read(), 1); XCTAssertEqual(f.keys.read(), 2)
        try await c.owner.close()
    }
    func testChildSourceRecoveryLatchClearsOnlyAfterLiveExactResumeRead() async throws {
        for cancelRead in [false, true] {
            let f = try await seed(), _ = try await resumeChild(f), body = resumeReady(), calls = CoordinatorBox(0)
            let source = CoordinatorBox(try checkSource(43)), failure = CoordinatorBox<APIError?>(nil), hold = CoordinatorBox(false), gate = CoordinatorGate()
            let entered = expectation(description: "recovery child read held")
            CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            env.afterSelectionRead = { _ in if hold.read() { entered.fulfill(); await gate.wait() } }
            let c = try await composeCheck(f, env: env, sourceAPI: ResumeSourceAPI(value: source, failure: failure))
            try await waitForResume { c.detail.preparationPaused }
            let address = try RepoAddress("owner/project")
            failure.change { $0 = .http(404, "missing") }; await c.detail.load(address)
            failure.change { $0 = nil }; await c.detail.load(address)
            XCTAssertTrue(c.detail.sourceRecoveryRequiresResume); XCTAssertTrue(c.detail.canResumeAfterSourceRecovery)
            hold.change { $0 = true }; c.detail.resumeWalkthrough()
            await fulfillment(of: [entered], timeout: 2)
            XCTAssertTrue(c.detail.sourceRecoveryRequiresResume); XCTAssertEqual(calls.read(), 0)
            if cancelRead { await c.detail.load(address) } // Even identical refreshed bytes revoke the captured source revision.
            hold.change { $0 = false }; await gate.release()
            if cancelRead {
                try await waitForResume { c.detail.checkSource != nil }
                try await c.owner.close() // Drain the canceled physical read before asserting no dispatch.
                XCTAssertTrue(c.detail.sourceRecoveryRequiresResume); XCTAssertEqual(calls.read(), 0)
            } else {
                try await waitForResume { c.detail.preview?.isWalkthrough == true }
                XCTAssertFalse(c.detail.sourceRecoveryRequiresResume); XCTAssertEqual(calls.read(), 1)
                try await c.owner.close()
            }
        }
    }
    func testResumeAfterPausedPublicationQueuesOneReceiptReadWhileWorkerRetires() async throws {
        let f = try await seed(), child = try await resumeChild(f)
        let calls = CoordinatorBox<[String]>([])
        let gate = CoordinatorGate(), retiring = CoordinatorBox(false)
        CheckHTTP.handler.change { $0 = { request in
            calls.change { $0.append(request.httpMethod ?? "GET") }
            return Data(#"{"id":"00000000000000000000000000000008","state":"failed","github_id":43}"#.utf8)
        } }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        env.beforeResumeRetirement = {
            retiring.change { $0 = true }
            await gate.wait()
        }
        let c = try await composeCheck(f, env: env)
        try await waitForResume { c.detail.preparationPaused }
        c.detail.resumeWalkthrough()
        try await waitForResume { retiring.read() }
        XCTAssertEqual(c.detail.walkthroughMessage, "Receipt saved. Resume to check it again.")
        c.detail.resumeWalkthrough()
        c.detail.resumeWalkthrough()
        XCTAssertEqual(calls.read(), ["POST"], "The previous worker still owns its slot")
        await gate.release()
        try await waitForResume { calls.read().count == 2 }
        try await c.owner.close()
        XCTAssertEqual(calls.read(), ["POST", "GET"])
        XCTAssertEqual(try snapshot(f).records.last?.key, child.key.rawValue)
        XCTAssertEqual(f.keys.read(), 2)
    }

    func testWaitingKnownChildChangedBeforeResumeReadCannotClearRecoveryLatch() async throws {
        let f = try await seed(), child = try await resumeChild(f), calls = CoordinatorBox<[String]>([])
        let source = CoordinatorBox(try checkSource(43)), failure = CoordinatorBox<APIError?>(nil), hold = CoordinatorBox(false)
        let held = expectation(description: "B receipt retained through capture"), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        CheckHTTP.handler.change { $0 = { request in
            calls.change { $0.append(request.httpMethod ?? "GET") }
            return Data(#"{"id":"00000000000000000000000000000008","state":"failed","github_id":43}"#.utf8)
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        env.afterReceiptCompletion = { if hold.read() { held.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success) } }
        let c = try await composeCheck(f, env: env, sourceAPI: ResumeSourceAPI(value: source, failure: failure))
        try await waitForResume { c.detail.preparationPaused }; c.detail.resumeWalkthrough()
        try await waitForResume { (try? self.snapshot(f).records.last?.state) == .failed }
        try await waitForResume { c.detail.walkthroughMessage == "Receipt saved. Resume to check it again." }
        hold.change { $0 = true }; c.detail.resumeWalkthrough(); await fulfillment(of: [held], timeout: 2)
        let address = try RepoAddress("owner/project")
        failure.change { $0 = .http(404, "missing") }; await c.detail.load(address)
        failure.change { $0 = nil }; await c.detail.load(address)
        XCTAssertTrue(c.detail.sourceRecoveryRequiresResume); XCTAssertEqual(c.detail.checkSelection?.key, child.key)
        c.detail.resumeWalkthrough() // B command waits behind the physical B receipt capture.
        let currentRow = try await f.owner.readCurrent(scope: scope, request: request)
        let current = try XCTUnwrap(currentRow)
        let verified = try await advice(f, target: 43, saved: current, transform: { object in
            var old = object["predecessor"] as! [String: Any]; old["id"] = "00000000000000000000000000000008"; old["github_id"] = 43
            object["predecessor"] = old
        })
        let ack = try await f.owner.recordAdvice(verified), next = try await f.owner.prepareSuccessor(ack)
        hold.change { $0 = false }; release.signal()
        try await waitForResume { c.detail.checkSelection?.key == next.saved.key }
        try await c.owner.close()
        XCTAssertTrue(c.detail.sourceRecoveryRequiresResume)
        XCTAssertEqual(calls.read(), ["POST", "GET"]); XCTAssertEqual(f.keys.read(), 3)
    }
    func legacyReady(_ description: String, previewID: Int64? = 42) throws -> Data {
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: resumeReady()) as? [String: Any])
        root["id"] = receipt.rawValue; root["github_id"] = 42
        var preview = root["preview"] as! [String: Any]
        preview["description"] = description; preview["github_id"] = previewID
        root["preview"] = preview
        return try JSONSerialization.data(withJSONObject: root)
    }
    func testHistoricalSavedFingerprintSurvivesSameActionReplacementThenChildReady() async throws {
        for replaceSaved in [false, true] {
            let f = try await seed(.ready), a0 = try legacyReady("A0 saved"), a1 = try legacyReady("A1 displayed"), b = resumeReady()
            let gets = CoordinatorBox(0), source = CoordinatorBox(try checkSource(42))
            var adviceJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: checkBody("source_changed")) as? [String: Any])
            adviceJSON["expected_github_id"] = 42
            let oldAdvice = try JSONSerialization.data(withJSONObject: adviceJSON)
            let held = expectation(description: "complete historical A advice held"), release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            CheckHTTP.handler.change { $0 = { request in
                if request.url?.lastPathComponent == "successor-advice" { return oldAdvice }
                if request.httpMethod == "POST" { return b }
                var first = false; gets.change { $0 += 1; first = $0 == 1 }; return first ? a0 : a1
            } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            env.afterAdviceCompletion = { held.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success) }
            let c = try await composeCheck(f, env: env, sourceAPI: ResumeSourceAPI(value: source))
            try await waitForResume { c.detail.preview?.description == "A0 saved" }
            c.preferences.toggleSaved(try XCTUnwrap(c.detail.preview))
            let savedA = try XCTUnwrap(c.preferences.saved.first)
            c.detail.resumeWalkthrough()
            try await waitForResume { c.detail.preview?.description == "A1 displayed" }
            XCTAssertEqual(c.preferences.saved.first?.description, "A0 saved", "The generic Saved callback has not published A1")
            c.detail.checkNewWalkthrough(); await fulfillment(of: [held], timeout: 2)
            // Actual independent verified advice/atomic transaction advances durable current selection.
            let verified = try await advice(f, name: "source_changed"), ack = try await f.owner.recordAdvice(verified)
            let child = try await f.owner.prepareSuccessor(ack)
            let address = try RepoAddress("owner/project")
            source.change { $0 = try! checkSource(43) }; await c.detail.load(address)
            c.detail.suspendWalkthrough()
            let peer = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: c.owner.restoreProject(address))
            peer.setWalkthroughActive(true); await peer.load(address)
            try await waitForResume { peer.preparationPaused && c.detail.checkSelection?.key == child.saved.key }
            c.detail.resumeWalkthrough()
            try await waitForResume { c.detail.preview?.description == "Accepted child" && c.detail.preview?.isWalkthrough == true }
            c.preferences.toggleSaved(try XCTUnwrap(c.detail.preview))
            if replaceSaved {
                var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(savedA)) as? [String: Any])
                object["description"] = "Newer independent Saved A"
                c.preferences.updateSaved(try Wire.decoder().decode(RepoPreview.self, from: JSONSerialization.data(withJSONObject: object)))
            }
            let displayed = try IntentEncoding.encode(XCTUnwrap(c.detail.preview)), token = c.detail.walkthroughPresentationToken
            let publication = c.detail.publication, message = c.detail.walkthroughMessage, paused = c.detail.preparationPaused
            release.signal()
            try await waitForResume { c.detail.canCheckNewWalkthrough }
            XCTAssertEqual(c.preferences.saved.filter { $0.githubId == 42 }.count, replaceSaved ? 1 : 0)
            XCTAssertEqual(c.preferences.saved.filter { $0.githubId == 43 }.count, 1)
            XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(c.detail.preview)), displayed)
            XCTAssertEqual(c.detail.walkthroughPresentationToken, token); XCTAssertEqual(c.detail.publication, publication)
            XCTAssertEqual(c.detail.walkthroughMessage, message); XCTAssertEqual(c.detail.preparationPaused, paused)
            XCTAssertEqual(f.keys.read(), 2)
            try await c.owner.close()
        }
    }
}

extension WalkthroughSuccessorTests {
    func resumeChild(_ f: Fixture) async throws -> StoredWalkthroughIntent {
        let verified = try await advice(f)
        let acknowledged = try await f.owner.recordAdvice(verified)
        return try await f.owner.prepareSuccessor(acknowledged).saved
    }
    func resumeReady(previewID: Int64? = 43) -> Data {
        let id = previewID.map { ",\"github_id\":\($0)" } ?? ""
        return Data((#"{"id":"00000000000000000000000000000008","state":"ready","github_id":43,"preview":{"presentation":"walkthrough","id":"story","owner":"owner","name":"project","slug":"owner/project","kind":"library","description":"Accepted child","github_url":"https://github.com/owner/project""# + id + "}}").utf8)
    }
    func waitForResume(_ condition: @escaping () -> Bool) async throws {
        for _ in 0..<200 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        XCTFail("Expected bounded Resume state did not arrive")
    }
    func testRestoredReceiptlessChildNeverBorrowsOrdinarySubscriptionDemand() async throws {
        for possiblySubmitted in [false, true] {
            let f = try await seed(), child = try await resumeChild(f), calls = CoordinatorBox(0), tokens = CoordinatorBox(0), body = resumeReady()
            if possiblySubmitted { _ = try await f.owner.prepareSubmission(scope: child.scope, request: child.request, key: child.key) }
            let before = try bytes(f)
            CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env, token: { tokens.change { $0 += 1 }; return "fixture.token" })
            try await waitForResume { c.detail.preparationPaused }
            XCTAssertEqual(calls.read(), 0); XCTAssertEqual(tokens.read(), 0)
            XCTAssertEqual(try bytes(f), before); XCTAssertEqual(f.keys.read(), 2)
            try await c.owner.close()
        }
    }
    func testDetachedExplicitOwnerResumeUsesExactChildBodyAndOriginalKey() async throws {
        let f = try await seed(), child = try await resumeChild(f), requests = CoordinatorBox<[URLRequest]>([]), body = resumeReady()
        CheckHTTP.handler.change { $0 = { request in
            var captured = request, sent = request.httpBody ?? Data()
            if let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 1024)
                while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; sent.append(contentsOf: buffer.prefix(n)) }
            }
            captured.httpBody = sent; requests.change { $0.append(captured) }; return body
        } }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
        let c = try await composeCheck(f, env: env)
        try await waitForResume { c.detail.preparationPaused }
        XCTAssertTrue(requests.read().isEmpty)
        c.detail.suspendWalkthrough() // Keep the actual registered route, but remove its subscription.
        c.detail.resumeWalkthrough()
        try await waitForResume { c.detail.preview?.isWalkthrough == true }
        XCTAssertEqual(requests.read().count, 1)
        if let sent = requests.read().first {
            XCTAssertEqual(sent.httpMethod, "POST")
            XCTAssertEqual(sent.value(forHTTPHeaderField: "Idempotency-Key"), child.key.rawValue)
            let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(sent.httpBody)) as? [String: Any])
            XCTAssertEqual(Set(json.keys), ["request_version", "predecessor_receipt_id", "expected_github_id"])
            XCTAssertEqual(json["request_version"] as? Int, 2); XCTAssertEqual(json["expected_github_id"] as? Int, 43)
            XCTAssertEqual(json["predecessor_receipt_id"] as? String, receipt.rawValue)
        }
        XCTAssertEqual(c.detail.preview?.githubId, 43); XCTAssertNotNil(c.detail.walkthroughPresentationToken)
        XCTAssertEqual(try snapshot(f).records.last?.state, .ready); XCTAssertEqual(f.keys.read(), 2)
        try await c.owner.close()
    }
}

extension WalkthroughSuccessorTests {
    func testChildReadyRequiresItsOwnPositiveExpectedPreviewIDAfterFactCapture() async throws {
        for id: Int64? in [nil, 43, 44] {
            let f = try await seed(), _ = try await resumeChild(f), calls = CoordinatorBox(0), body = resumeReady(previewID: id)
            CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env)
            try await waitForResume { c.detail.preparationPaused }; c.detail.resumeWalkthrough()
            try await waitForResume {
                calls.read() == 1 && ((id == 43 && c.detail.preview?.isWalkthrough == true)
                    || (id != 43 && c.detail.walkthroughMessage == "Walkthrough observation paused. Source remains available."))
            }
            XCTAssertEqual(c.detail.preview?.isWalkthrough, id == 43)
            XCTAssertEqual(c.detail.walkthroughPresentationToken != nil, id == 43)
            XCTAssertEqual(try snapshot(f).records.last?.state, .ready, "Complete valid receipt fact capture is independent of presentation refusal")
            XCTAssertEqual(c.detail.preview?.githubId, 43); XCTAssertEqual(f.keys.read(), 2)
            try await c.owner.close()
        }
    }
    func testChildExpectedIdentityRefusesMissingOrDifferentSourceBeforeToken() async throws {
        for id: Int64? in [nil, 44] {
            let f = try await seed(), _ = try await resumeChild(f), calls = CoordinatorBox(0), tokens = CoordinatorBox(0), body = resumeReady()
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(checkSource())) as? [String: Any])
            object["github_id"] = id
            let source = try Wire.decoder().decode(RepoPreview.self, from: JSONSerialization.data(withJSONObject: object))
            CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env, sourceAPI: CheckSourceAPI(source: source), token: { tokens.change { $0 += 1 }; return "fixture.token" })
            XCTAssertTrue(c.detail.walkthroughIdentityMismatch); c.detail.resumeWalkthrough()
            XCTAssertEqual(calls.read(), 0); XCTAssertEqual(tokens.read(), 0)
            XCTAssertEqual(try snapshot(f).records.last?.phase, .prepared)
            try await c.owner.close()
        }
    }
    func testChildResumeSourceABAOrDeadlineWhileTokenHeldCannotDispatch() async throws {
        for changeSource in [true, false] {
            let f = try await seed(), _ = try await resumeChild(f), calls = CoordinatorBox(0), body = resumeReady(), gate = CoordinatorGate()
            let entered = expectation(description: "explicit child token held")
            let source = CoordinatorBox(try checkSource(43))
            CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env, sourceAPI: ResumeSourceAPI(value: source), token: { entered.fulfill(); await gate.wait(); return "fixture.token" })
            try await waitForResume { c.detail.preparationPaused }; c.detail.resumeWalkthrough()
            await fulfillment(of: [entered], timeout: 2)
            if changeSource {
                source.change { $0 = try! checkSource(44) }; await c.detail.load(try RepoAddress("owner/project"))
                source.change { $0 = try! checkSource(43) }; await c.detail.load(try RepoAddress("owner/project"))
            } else { f.monotonic.change { $0 += 180_000 } }
            await gate.release()
            try await waitForResume { c.detail.walkthroughProgress == nil }
            XCTAssertEqual(calls.read(), 0); XCTAssertEqual(f.keys.read(), 2)
            XCTAssertEqual(try snapshot(f).records.last?.phase, .possiblySubmitted)
            try await c.owner.close()
        }
    }
    func testWaitingChildResumeExpiresOrCancelsWithoutLendingDemandToOrdinaryPeer() async throws {
        for mode in ["expiry", "cancel", "submit"] {
            let f = try await seed(.failed), requests = CoordinatorBox<[String]>([]), ready = resumeReady()
            let held = expectation(description: "old A complete receipt handoff held"), release = DispatchSemaphore(value: 0), completions = CoordinatorBox(0)
            defer { release.signal() }
            CheckHTTP.handler.change { $0 = { request in
                requests.change { $0.append(request.httpMethod ?? "GET") }
                if request.httpMethod == "GET" {
                    return Data(#"{"id":"00000000000000000000000000000007","state":"failed","github_id":42}"#.utf8)
                }
                return ready
            } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            var env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            env.afterReceiptCompletion = {
                var first = false; completions.change { $0 += 1; first = $0 == 1 }
                if first { held.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success) }
            }
            let c = try await composeCheck(f, env: env, sourceID: 42)
            await fulfillment(of: [held], timeout: 2)
            let child = try await resumeChild(f), address = try RepoAddress("owner/project")
            let route = c.owner.restoreProject(address), detail = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: route)
            detail.setWalkthroughActive(true); await detail.load(address)
            try await waitForResume { detail.checkSelection?.key == child.key }
            detail.resumeWalkthrough(); detail.resumeWalkthrough() // A second tap cannot queue another attempt.
            let peer = c.owner.makeDetailStore(api: CheckSourceAPI(source: try checkSource(43)), route: c.owner.restoreProject(address))
            peer.setWalkthroughActive(true); await peer.load(address)
            try await waitForResume { peer.checkSelection?.key == child.key }
            XCTAssertEqual(requests.read(), ["GET"])
            if mode == "expiry" { f.monotonic.change { $0 += 180_000 } }
            if mode == "cancel" { detail.setWalkthroughActive(false) }
            release.signal()
            if mode == "submit" { try await waitForResume { detail.preview?.isWalkthrough == true } }
            else { try await waitForResume { peer.preparationPaused } }
            XCTAssertEqual(requests.read(), mode == "submit" ? ["GET", "POST"] : ["GET"])
            XCTAssertEqual(f.keys.read(), 2)
            try await c.owner.close()
        }
    }
}

// Independent review regression: preserve the exact observer-driven cancellation oracle.
extension WalkthroughSuccessorTests {
    func testReviewResumeBindCancellationKeepsSourceRecoveryLatch() async throws {
        for cancelDuringBind in [false, true] {
            let f = try await seed(), _ = try await resumeChild(f), calls = CoordinatorBox(0), body = resumeReady()
            let source = CoordinatorBox(try checkSource(43)), failure = CoordinatorBox<APIError?>(nil)
            CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env, sourceAPI: ResumeSourceAPI(value: source, failure: failure))
            try await waitForResume { c.detail.preparationPaused }
            let address = try RepoAddress("owner/project")
            failure.change { $0 = .http(404, "missing") }; await c.detail.load(address)
            failure.change { $0 = nil }; await c.detail.load(address)
            XCTAssertTrue(c.detail.sourceRecoveryRequiresResume)
            let changes = CoordinatorBox(0)
            withObservationTracking { _ = c.detail.recoveryRequired } onChange: {
                MainActor.assumeIsolated {
                    changes.change { $0 += 1 }
                    withObservationTracking { _ = c.detail.recoveryRequired } onChange: {
                        MainActor.assumeIsolated {
                            changes.change { $0 += 1 }
                            if cancelDuringBind { c.detail.setWalkthroughActive(false) }
                        }
                    }
                }
            }
            c.detail.resumeWalkthrough()
            if cancelDuringBind {
                try await waitForResume { !c.detail.walkthroughDesiredActive }
                try await c.owner.close()
                XCTAssertEqual(changes.read(), 2)
                XCTAssertEqual(calls.read(), 0)
                XCTAssertTrue(c.detail.sourceRecoveryRequiresResume, "Cancellation during exact-action binding must not clear recovery")
            } else {
                try await waitForResume { c.detail.preview?.isWalkthrough == true }
                XCTAssertEqual(changes.read(), 2)
                XCTAssertFalse(c.detail.sourceRecoveryRequiresResume)
                XCTAssertEqual(calls.read(), 1)
                try await c.owner.close()
            }
        }
    }
}

extension WalkthroughSuccessorTests {
    func testResumeLatchObserverCancellationRestoresRecoveryRequirement() async throws {
        for cancelDuringBind in [false, true] {
            let f = try await seed(), _ = try await resumeChild(f), calls = CoordinatorBox(0), body = resumeReady()
            let source = CoordinatorBox(try checkSource(43)), failure = CoordinatorBox<APIError?>(nil)
            CheckHTTP.handler.change { $0 = { _ in calls.change { $0 += 1 }; return body } }
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CheckHTTP.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            let env = WalkthroughResolverEnvironment(wall: { f.wall.read() }, monotonic: { f.monotonic.read() }, urlSession: session)
            let c = try await composeCheck(f, env: env, sourceAPI: ResumeSourceAPI(value: source, failure: failure))
            try await waitForResume { c.detail.preparationPaused }
            let address = try RepoAddress("owner/project")
            failure.change { $0 = .http(404, "missing") }; await c.detail.load(address)
            failure.change { $0 = nil }; await c.detail.load(address)
            XCTAssertTrue(c.detail.sourceRecoveryRequiresResume)
            let changes = CoordinatorBox(0)
            withObservationTracking { _ = c.detail.sourceRecoveryRequiresResume } onChange: {
                MainActor.assumeIsolated {
                    changes.change { $0 += 1 }
                    if cancelDuringBind { c.detail.setWalkthroughActive(false) }
                }
            }
            c.detail.resumeWalkthrough()
            if cancelDuringBind {
                try await waitForResume { !c.detail.walkthroughDesiredActive }
                try await c.owner.close()
                XCTAssertEqual(changes.read(), 1)
                XCTAssertEqual(calls.read(), 0)
                XCTAssertTrue(c.detail.sourceRecoveryRequiresResume, "Cancellation during exact-action binding must not clear recovery")
            } else {
                try await waitForResume { c.detail.preview?.isWalkthrough == true }
                XCTAssertEqual(changes.read(), 1)
                XCTAssertFalse(c.detail.sourceRecoveryRequiresResume)
                XCTAssertEqual(calls.read(), 1)
                try await c.owner.close()
            }
        }
    }
}
