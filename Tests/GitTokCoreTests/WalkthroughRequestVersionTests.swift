import Foundation
import XCTest
@testable import GitTokCore

@MainActor final class WalkthroughRequestVersionTests: XCTestCase {
    private let scope = try! WalkthroughScope(owner: .account(instance: "clerk.example", userID: "user_A"), configuredBaseURL: URL(string: "https://api.example.com/api")!, deployment: "deploy", realm: "realm")
    private let route = try! WalkthroughRequest(RepoAddress("owner/repository"))
    private var fixtures: URL { Bundle.module.resourceURL!.appendingPathComponent("Fixtures/IntentV1") }
    private func literal(_ name: String) throws -> Data { try Data(contentsOf: fixtures.appendingPathComponent(name + ".json")) }

    func testAllSeventeenFrozenV1SnapshotsRemainExactLiteralBytes() throws {
        struct Manifest: Decodable {
            struct Fixture: Decodable { let sha256: String; let bytes: Int }
            let producer_revision: String
            let fixtures: [String: Fixture]
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: fixtures.appendingPathComponent("manifest.json")))
        XCTAssertEqual(manifest.producer_revision, "fdc61e6992e04ee8bb4e6f8b9e7fc2ba1dae0bb5")
        XCTAssertEqual(manifest.fixtures.count, 17)
        for (name, fact) in manifest.fixtures {
            let bytes = try Data(contentsOf: fixtures.appendingPathComponent(name))
            XCTAssertEqual(bytes.count, fact.bytes, name); XCTAssertEqual(IntentEncoding.digest(bytes), fact.sha256, name)
            XCTAssertEqual(try IntentSnapshotCodec.encode(IntentSnapshotCodec.decode(bytes)), bytes, name)
        }
    }

    private func childBytes() throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: literal("terminal-history-and-current-v1")) as? [String: Any])
        var rows = try XCTUnwrap(object["records"] as? [[String: Any]])
        rows[1]["requestVersion"] = 2
        rows[1]["predecessorKey"] = rows[0]["key"]
        rows[1]["predecessorReceiptID"] = rows[0]["receiptID"]
        rows[1]["expectedGitHubID"] = 43
        object["records"] = rows; object.removeValue(forKey: "checksum")
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        object["checksum"] = IntentEncoding.digest(try JSONSerialization.data(withJSONObject: object, options: options))
        return try JSONSerialization.data(withJSONObject: object, options: options)
    }

    func testValidVersionTwoChildRestoresFullStoredRequestFromVersionOneRouteLookup() throws {
        let bytes = try childBytes()
        let snapshot = try IntentSnapshotCodec.decode(bytes)
        XCTAssertEqual(try IntentSnapshotCodec.encode(snapshot), bytes)
        let saved = try StoredWalkthroughIntent(row: snapshot.records[1], scope: scope, request: route, wallHighWater: snapshot.wallHighWater)
        XCTAssertNotEqual(saved.request, route, "A stored v2 child must not inherit the caller's slug-only v1 description")
        XCTAssertEqual(saved.key.rawValue, "fedcba9876543210")
        XCTAssertNil(saved.githubID, "Expected identity is not a receipt-observed fact")
    }

    func testRouteSelectionEqualityDoesNotWeakenExactActionBinding() throws {
        let snapshot = try IntentSnapshotCodec.decode(childBytes()), child = try snapshot.records[1].storedRequest
        let lookup = WalkthroughSelection(scope: scope, request: route), selected = WalkthroughSelection(scope: scope, request: child)
        XCTAssertEqual(lookup, selected); XCTAssertEqual(Set([lookup, selected]).count, 1)
        let key = try WalkthroughActionKey(snapshot.records[1].key)
        XCTAssertNotEqual(WalkthroughActionIdentity(selection: lookup, key: key), WalkthroughActionIdentity(selection: selected, key: key))
        let other = try WalkthroughRequest(RepoAddress("owner/repository"), successor: WalkthroughSuccessorRequest(predecessorReceiptID: String(repeating: "a", count: 32), expectedGitHubID: 44))
        XCTAssertNotEqual(child, other); XCTAssertTrue(child.sameRoute(as: other))
    }

    private func install(_ snapshot: IntentSnapshot) throws -> IntentStoreLocation {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("request-version-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let location = try IntentStoreLocation(trustedLibrary: root, directoryName: "intents")
        let empty = try IntentFileStore.initializeEmpty(at: location, now: 2000); try empty.close()
        let bytes = try IntentSnapshotCodec.encode(snapshot), checked = try IntentSnapshotCodec.decode(bytes)
        let marker = IntentTransactionMarker(schema: 1, storeID: checked.storeID, transactionID: UUID().uuidString,
                                             sequence: checked.sequence, checksum: checked.checksum!, phase: .committed)
        for (name, data) in [("snapshot.json", bytes), ("transaction.json", try marker.encoded())] {
            var url = location.storeURL.appendingPathComponent(name); try data.write(to: url)
            var values = URLResourceValues(); values.isExcludedFromBackup = true; try url.setResourceValues(values)
        }
        return location
    }
    private func pair(_ location: IntentStoreLocation) throws -> [Data] {
        try ["snapshot.json", "transaction.json"].map { try Data(contentsOf: location.storeURL.appendingPathComponent($0)) }
    }
    func testRestoredChildPlainPrepareReusesExactRequestAndRefusesWrongSubmissionAndCapture() throws {
        let snapshot = try IntentSnapshotCodec.decode(childBytes()), location = try install(snapshot)
        let store = try IntentFileStore.openExisting(at: location); defer { try? store.close() }
        let original = try pair(location), child = try XCTUnwrap(store.readCurrent(scope: scope, request: route))
        XCTAssertEqual(child.request, try snapshot.records[1].storedRequest)
        let reused = try store.prepare(scope: scope, request: route, now: 2001, makeKey: { XCTFail("Allocated during route lookup"); throw WalkthroughIntentError.capacity })
        XCTAssertEqual(reused.request, child.request); XCTAssertEqual(reused.key, child.key)
        let wrongTarget = try WalkthroughRequest(RepoAddress("owner/repository"), successor: WalkthroughSuccessorRequest(predecessorReceiptID: String(repeating: "a", count: 32), expectedGitHubID: 44))
        let wrongParent = try WalkthroughRequest(RepoAddress("owner/repository"), successor: WalkthroughSuccessorRequest(predecessorReceiptID: String(repeating: "b", count: 32), expectedGitHubID: 43))
        let fact = try WalkthroughReceiptObservation(receiptID: WalkthroughReceiptID("childreceipt"), origin: .postResponse, disposition: .failed, githubID: 43)
        for wrong in [route, wrongTarget, wrongParent] {
            XCTAssertThrowsError(try store.prepareSubmission(scope: scope, request: wrong, key: child.key, now: 2001))
            XCTAssertThrowsError(try store.recordReceipt(scope: scope, request: wrong, key: child.key, observation: fact, now: 2001))
            XCTAssertEqual(try pair(location), original)
        }
        let transition = try snapshot.preparingSubmission(scope: scope, request: child.request, key: child.key, now: 2001)
        guard case .recorded(let submission) = transition.status else { return XCTFail("Expected exact submission") }
        XCTAssertEqual(submission.request, child.request)
    }

    func testInterimAPIRefusesVersionTwoBeforeTokenOrTransport() async throws {
        let requests = CoordinatorBox(0), tokens = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in requests.change { $0 += 1 }; return Data(#"{"id":"childreceipt","state":"failed","github_id":43}"#.utf8) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CoordinatorHTTP.self]
        let endpoint = try WalkthroughEndpoint(configuredBaseURL: url)
        let auth = APIAuthentication(trustedOrigin: endpoint.originURL) { tokens.change { $0 += 1 }; return "fixture.token" }
        let api = APIClient(protectedEndpoint: endpoint, session: URLSession(configuration: config), authentication: auth, beforeProtectedDispatch: {})
        let child = try IntentSnapshotCodec.decode(childBytes()).records[1]
        do { _ = try await api.startWalkthrough(child.storedRequest, actionKey: WalkthroughActionKey(child.key)); XCTFail("Interim consumer accepted v2") } catch {}
        XCTAssertEqual(tokens.read(), 0); XCTAssertEqual(requests.read(), 0)
    }

    func testRestorationFirstOpenAndUntypedResumeCannotSubmitVersionTwo() async throws {
        for phase: WalkthroughActionPhase in [.prepared, .possiblySubmitted, .terminal] {
            let tokens = CoordinatorBox(0), requests = CoordinatorBox(0), writes = CoordinatorBox(0), keys = CoordinatorBox(0)
            let url = CoordinatorHTTP.register { request in
                XCTAssertEqual(request.httpMethod, "GET", "Receipt-bearing restoration grants only bounded observation")
                requests.change { $0 += 1 }; return Data(#"{"id":"childreceipt","state":"failed","github_id":43}"#.utf8)
            }
            let session = try WalkthroughResolverSession(owner: .account(instance: "clerk.example", userID: "user_A"), sessionID: "session",
                endpoint: WalkthroughEndpoint(configuredBaseURL: url), deployment: "deploy", realm: "realm", token: { tokens.change { $0 += 1 }; return "fixture.token" })
            var snapshot = try IntentSnapshotCodec.decode(childBytes())
            for i in snapshot.records.indices { snapshot.records[i].scope = session.scope.digest }
            snapshot.records[1].phase = phase
            if phase == .terminal { snapshot.records[1].receiptID = "childreceipt"; snapshot.records[1].state = .failed; snapshot.records[1].githubID = 43 }
            let location = try install(snapshot), original = try pair(location)
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [CoordinatorHTTP.self]
            var environment = WalkthroughResolverEnvironment(wall: { 2000 }, monotonic: { 0 },
                makeKey: { keys.change { $0 += 1 }; return try WalkthroughActionKey("unexpectednewkey1") },
                beforeFileOperation: { _ in writes.change { $0 += 1 } }, urlSession: URLSession(configuration: config))
            environment.sleep = { _ in try await Task.sleep(for: .seconds(60)) }
            let coordinator = try await WalkthroughCoordinator.openExisting(at: location, environment: environment)
            let route = WalkthroughRoute(scope: session.scope, request: self.route)
            coordinator.installSession(session); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let source = try Wire.decoder().decode(RepoPreview.self, from: Data(#"{"id":"owner/repository","owner":"owner","name":"repository","slug":"owner/repository","kind":"other","description":"source","github_url":"https://github.com/owner/repository","github_id":43}"#.utf8))
            let paused = expectation(description: "restored and resumed stay paused"), expected = try snapshot.records[1].storedRequest
            var count = 0, subscription: UUID?
            subscription = coordinator.subscribe(routeID: route.id, source: source) { update in
                if case .selected(let identity) = update { XCTAssertEqual(identity.action.selection.request, expected) }
                if case .paused = update {
                    count += 1
                    if count == 1 { coordinator.resume(subscriptionID: subscription!) }
                    else if count == 2 { paused.fulfill() }
                }
            }
            await fulfillment(of: [paused], timeout: 5)
            try await coordinator.close()
            let observations = phase == .terminal ? 2 : 0
            XCTAssertEqual(tokens.read(), observations, "\(phase)"); XCTAssertEqual(requests.read(), observations)
            XCTAssertEqual(writes.read(), 0); XCTAssertEqual(keys.read(), 0)
            XCTAssertEqual(try pair(location), original)
        }
    }

    private func changedBytes(_ change: (inout [[String: Any]]) -> Void) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: childBytes()) as? [String: Any])
        var rows = try XCTUnwrap(object["records"] as? [[String: Any]]); change(&rows); object["records"] = rows
        object.removeValue(forKey: "checksum")
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        object["checksum"] = IntentEncoding.digest(try JSONSerialization.data(withJSONObject: object, options: options))
        return try JSONSerialization.data(withJSONObject: object, options: options)
    }
    func testMalformedVersionedDescriptionsFailClosedAfterValidChecksum() throws {
        let invalid: [Any] = [NSNull(), 0, -1, 1.5, NSNumber(value: UInt64.max), "43", true]
        for value in invalid {
            XCTAssertThrowsError(try IntentSnapshotCodec.decode(changedBytes { $0[1]["expectedGitHubID"] = value }), "\(value)")
        }
        for member in ["predecessorKey", "predecessorReceiptID", "expectedGitHubID"] {
            XCTAssertThrowsError(try IntentSnapshotCodec.decode(changedBytes { $0[1].removeValue(forKey: member) }), member)
            XCTAssertThrowsError(try IntentSnapshotCodec.decode(changedBytes { $0[0][member] = NSNull() }), "v1 must omit \(member)")
        }
        for receipt in ["", "legacy_receipt", String(repeating: "A", count: 32), String(repeating: "a", count: 33)] {
            XCTAssertThrowsError(try IntentSnapshotCodec.decode(changedBytes { $0[1]["predecessorReceiptID"] = receipt }))
        }
        for version in [0, 3] { XCTAssertThrowsError(try IntentSnapshotCodec.decode(changedBytes { $0[1]["requestVersion"] = version })) }
        XCTAssertThrowsError(try IntentSnapshotCodec.decode(changedBytes { $0[1]["unknownMember"] = 1 }))
        let max = try IntentSnapshotCodec.decode(changedBytes { $0[1]["expectedGitHubID"] = NSNumber(value: Int64.max) })
        XCTAssertEqual(try max.records[1].storedRequest.successor?.expectedGitHubID, UInt64(Int64.max))
    }
    func testInvalidPredecessorChainsFailClosed() throws {
        let mutations: [(String, (inout [[String: Any]]) -> Void)] = [
            ("missing", { $0[1]["predecessorKey"] = "missingparentkey" }),
            ("self", { $0[1]["predecessorKey"] = $0[1]["key"] }),
            ("wrong receipt", { $0[1]["predecessorReceiptID"] = String(repeating: "b", count: 32) }),
            ("wrong scope", { $0[0]["scope"] = String(repeating: "b", count: 64) }),
            ("wrong route", { $0[0]["name"] = "different" }),
            ("not older", { $0[0]["sequence"] = 2 }),
            ("two current", { $0[0]["current"] = true }),
            ("unknown parent", { $0[0]["state"] = "unknown" }),
            ("pending parent", { $0[0]["phase"] = "receipt"; $0[0]["state"] = "queued" }),
            ("cycle", { $0[0]["requestVersion"] = 2; $0[0]["predecessorKey"] = $0[1]["key"]; $0[0]["predecessorReceiptID"] = String(repeating: "b", count: 32); $0[0]["expectedGitHubID"] = 43 })
        ]
        for (name, mutate) in mutations { XCTAssertThrowsError(try IntentSnapshotCodec.decode(changedBytes(mutate)), name) }
        var fork = try IntentSnapshotCodec.decode(childBytes())
        fork.sequence = 3; fork.records[1].current = false; fork.records[1].phase = .terminal
        fork.records[1].state = .failed; fork.records[1].receiptID = String(repeating: "b", count: 32)
        var sibling = fork.records[1]; sibling.key = "secondchildkey01"; sibling.sequence = 3; sibling.current = true
        fork.records.append(sibling)
        XCTAssertThrowsError(try IntentSnapshotCodec.encode(fork), "Two different child keys cannot claim one predecessor")
    }
    func testHistoricalChildCaptureStillRequiresExactVersionedDescription() throws {
        var snapshot = try IntentSnapshotCodec.decode(childBytes())
        snapshot.sequence = 3; snapshot.records[1].current = false; snapshot.records[1].phase = .terminal
        snapshot.records[1].state = .failed; snapshot.records[1].receiptID = String(repeating: "b", count: 32)
        var third = snapshot.records[1]; third.key = "thirdchildkey001"; third.sequence = 3; third.current = true
        third.predecessorKey = snapshot.records[1].key; third.predecessorReceiptID = snapshot.records[1].receiptID
        third.receiptID = String(repeating: "c", count: 32); snapshot.records.append(third)
        let location = try install(snapshot), original = try pair(location)
        let store = try IntentFileStore.openExisting(at: location); defer { try? store.close() }
        let fact = try WalkthroughReceiptObservation(receiptID: WalkthroughReceiptID(snapshot.records[1].receiptID!), origin: .receiptGET, disposition: .failed, githubID: 43)
        let key = try WalkthroughActionKey(snapshot.records[1].key)
        XCTAssertThrowsError(try store.recordReceipt(scope: scope, request: route, key: key, observation: fact, now: 2001))
        XCTAssertEqual(try pair(location), original)
        _ = try store.recordReceipt(scope: scope, request: snapshot.records[1].storedRequest, key: key, observation: fact, now: 2001)
        let selected = try XCTUnwrap(store.readCurrent(scope: scope, request: route))
        XCTAssertEqual(selected.key.rawValue, third.key)
        XCTAssertEqual(selected.request, try third.storedRequest)
    }
    func testPlainPrepareCannotManufactureVersionTwoOrAllocateItsKey() throws {
        let empty = IntentSnapshot(storeID: UUID(), now: 2000), location = try install(empty), original = try pair(location)
        let store = try IntentFileStore.openExisting(at: location); defer { try? store.close() }
        let child = try IntentSnapshotCodec.decode(childBytes()).records[1].storedRequest
        XCTAssertThrowsError(try store.prepare(scope: scope, request: child, now: 2001, makeKey: { XCTFail("Allocated a v2 key through plain prepare"); return try WalkthroughActionKey("unexpectedkey001") }))
        XCTAssertEqual(try pair(location), original)
        XCTAssertThrowsError(try empty.preparing(scope: scope, request: child, key: WalkthroughActionKey("unexpectedkey001"), now: 2001))
    }
    func testFullMixedVersionChainFitsUnchangedReservation() throws {
        var snapshot = try IntentSnapshotCodec.decode(childBytes())
        let template = snapshot.records[1]; snapshot.records = []; snapshot.sequence = 128
        for i in 0..<128 {
            var row = template
            row.owner = String(repeating: "o", count: 39); row.name = String(repeating: "n", count: 100)
            row.key = String(repeating: "k", count: 125) + String(format: "%03d", i); row.sequence = UInt64(i + 1)
            row.phase = .terminal; row.state = .failed; row.current = i == 127
            row.receiptID = String(format: "%032x", i + 1); row.reasonCode = String(repeating: "\u{0000}", count: 128)
            row.githubID = UInt64(Int64.max); row.expectedGitHubID = UInt64(Int64.max)
            if let parent = snapshot.records.last { row.predecessorKey = parent.key; row.predecessorReceiptID = parent.receiptID }
            else { row.requestVersion = 1; row.predecessorKey = nil; row.predecessorReceiptID = nil; row.expectedGitHubID = nil }
            snapshot.records.append(row)
        }
        let bytes = try IntentSnapshotCodec.encode(snapshot)
        XCTAssertEqual(try IntentSnapshotCodec.encode(IntentSnapshotCodec.decode(bytes)), bytes)
        let reservation = try IntentSnapshotCodec.reservation(for: snapshot)
        XCTAssertEqual(IntentSnapshotCodec.reservedRowBytes, 4096); XCTAssertEqual(IntentSnapshotCodec.maximumRecords, 128)
        XCTAssertEqual(IntentSnapshotCodec.maximumBytes, 1_048_576)
        XCTAssertLessThanOrEqual(reservation.largestRow, 3023)
        XCTAssertLessThanOrEqual(reservation.encodedFuture, reservation.reservedTotal)
        XCTAssertLessThanOrEqual(reservation.reservedTotal, IntentSnapshotCodec.maximumBytes)
        print("v2 reservation: largestRow=\(reservation.largestRow), envelope=\(reservation.envelope), encodedFuture=\(reservation.encodedFuture), reservedTotal=\(reservation.reservedTotal), actual=\(bytes.count)")
        snapshot.records.append(template); XCTAssertThrowsError(try IntentSnapshotCodec.encode(snapshot))
    }

    func testVersionTwoObservedIdentityRequiresReceiptAndMustMatchAssertion() throws {
        for phase: WalkthroughActionPhase in [.prepared, .possiblySubmitted] {
            for id in [43, 44] {
                XCTAssertThrowsError(try IntentSnapshotCodec.decode(changedBytes { rows in
                    rows[1]["phase"] = phase.rawValue; rows[1]["githubID"] = id
                }), "Receipt-less \(phase) cannot contain observed ID\(id)")
            }
        }
        for state in ["queued", "ready", "failed"] {
            let change: (inout [[String: Any]], Int) -> Void = { rows, id in
                rows[1]["phase"] = state == "queued" ? "receipt" : "terminal"
                rows[1]["state"] = state; rows[1]["receiptID"] = String(repeating: "b", count: 32); rows[1]["githubID"] = id
            }
            XCTAssertThrowsError(try IntentSnapshotCodec.decode(changedBytes { change(&$0, 44) }), state)
            let valid = try IntentSnapshotCodec.decode(changedBytes { change(&$0, 43) })
            XCTAssertEqual(valid.records[1].githubID, 43)
        }
    }
    func testVersionTwoConflictingReceiptIdentityRefusesBeforeFileMutation() throws {
        let snapshot = try IntentSnapshotCodec.decode(childBytes()), location = try install(snapshot), original = try pair(location)
        let store = try IntentFileStore.openExisting(at: location); defer { try? store.close() }
        let child = try XCTUnwrap(store.readCurrent(scope: scope, request: route))
        let receiptID = try WalkthroughReceiptID(String(repeating: "b", count: 32))
        let wrong = try WalkthroughReceiptObservation(receiptID: receiptID, origin: .postResponse, disposition: .ready, githubID: 44)
        XCTAssertThrowsError(try store.recordReceipt(scope: scope, request: child.request, key: child.key, observation: wrong, now: 2001)) {
            XCTAssertEqual($0 as? WalkthroughReceiptError, .conflictingGitHubID)
        }
        XCTAssertEqual(try pair(location), original, "Refusal must not change row or watermark/marker")
        let absent = try WalkthroughReceiptObservation(receiptID: receiptID, origin: .postResponse, disposition: .ready)
        let transition = try snapshot.recordingReceipt(scope: scope, request: child.request, key: child.key, observation: absent, now: 2001)
        XCTAssertNil(try XCTUnwrap(transition.candidate).records[1].githubID, "The assertion never supplies an observed fact")
        let correct = try WalkthroughReceiptObservation(receiptID: receiptID, origin: .postResponse, disposition: .ready, githubID: 43)
        _ = try store.recordReceipt(scope: scope, request: child.request, key: child.key, observation: correct, now: 2001)
        XCTAssertEqual(try store.readCurrent(scope: scope, request: route)?.githubID, 43)
        // Legacy v1 has no expected-ID assertion; preserve its existing capture semantics.
        let legacy = try IntentSnapshotCodec.decode(literal("terminal-history-and-current-v1"))
        let legacyCapture = try legacy.recordingReceipt(scope: scope, request: route, key: child.key, observation: wrong, now: 2001)
        XCTAssertEqual(try XCTUnwrap(legacyCapture.candidate).records[1].githubID, 44)
    }
    func testEveryVersionTwoChainMustReachTheCurrentRouteTip() throws {
        var snapshot = try IntentSnapshotCodec.decode(childBytes())
        snapshot.sequence = 3; snapshot.records[1].current = false; snapshot.records[1].phase = .terminal
        snapshot.records[1].state = .failed; snapshot.records[1].receiptID = String(repeating: "b", count: 32)
        var unrelated = snapshot.records[1]
        unrelated.key = "unrelatedroot001"; unrelated.sequence = 3; unrelated.current = true
        unrelated.requestVersion = 1; unrelated.predecessorKey = nil; unrelated.predecessorReceiptID = nil; unrelated.expectedGitHubID = nil
        snapshot.records.append(unrelated)
        XCTAssertThrowsError(try IntentSnapshotCodec.encode(snapshot), "Historical A→B cannot be detached from the current v1 C")
        // The same third row is valid only when it continues B's introduced chain.
        snapshot.records[2].requestVersion = 2; snapshot.records[2].predecessorKey = snapshot.records[1].key
        snapshot.records[2].predecessorReceiptID = snapshot.records[1].receiptID; snapshot.records[2].expectedGitHubID = 43
        snapshot.records[2].receiptID = String(repeating: "c", count: 32)
        XCTAssertNoThrow(try IntentSnapshotCodec.encode(snapshot))
        // Old v1 history need not belong to the new chain.
        var oldHistory = snapshot.records[0]; oldHistory.key = "oldhistorykey001"; oldHistory.receiptID = "legacy_history"
        snapshot.records.append(oldHistory)
        XCTAssertNoThrow(try IntentSnapshotCodec.encode(snapshot))
    }
}
