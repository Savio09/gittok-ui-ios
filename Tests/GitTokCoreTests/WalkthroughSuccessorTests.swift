import Foundation
import XCTest
@testable import GitTokCore

@MainActor final class WalkthroughSuccessorTests: XCTestCase {
    let endpoint = URL(string: "https://advice.test/api")!
    let request = try! WalkthroughRequest(RepoAddress("owner/project"))
    let receipt = try! WalkthroughReceiptID("00000000000000000000000000000007")
    var scope: WalkthroughScope { get throws { try WalkthroughScope(owner: .account(instance: "fixture", userID: "owner"), configuredBaseURL: endpoint, deployment: "d", realm: "r") } }
    struct Fixture {
        let owner: WalkthroughActions
        let location: IntentStoreLocation
        let wall: CoordinatorBox<Int64>
        let monotonic: CoordinatorBox<Int64>
        let keys: CoordinatorBox<Int>
    }
    func seed(_ disposition: WalkthroughReceiptDisposition = .unknownWireState, reason: String? = nil, githubID: UInt64? = 42,
              keyHook: @escaping @Sendable (Int) -> Void = { _ in },
              hook: @escaping @Sendable (IntentFileOperation) throws -> Void = { _ in }) async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("successor-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let location = try IntentStoreLocation(trustedLibrary: root, directoryName: "intents")
        let wall = CoordinatorBox<Int64>(2000), monotonic = CoordinatorBox<Int64>(100), keys = CoordinatorBox(0)
        let owner = try await WalkthroughActions.initializeEmpty(at: location, clock: { wall.read() }, monotonic: { monotonic.read() }, makeKey: {
            var key = 0; keys.change { $0 += 1; key = $0 }; keyHook(key); return try WalkthroughActionKey(String(format: "%016d", key))
        }, beforeFileOperation: hook)
        let action = try await owner.prepare(scope: scope, request: request)
        _ = try await owner.recordReceipt(scope: scope, request: request, key: action.key,
            observation: WalkthroughReceiptObservation(receiptID: receipt, origin: .postResponse, disposition: disposition, reason: reason, githubID: githubID))
        return Fixture(owner: owner, location: location, wall: wall, monotonic: monotonic, keys: keys)
    }
    func bytes(_ f: Fixture) throws -> [Data] { try ["snapshot.json", "transaction.json"].map { try Data(contentsOf: f.location.storeURL.appendingPathComponent($0)) } }
    func snapshot(_ f: Fixture) throws -> IntentSnapshot { try IntentSnapshotCodec.decode(bytes(f)[0]) }
    func advice(_ f: Fixture, name: String = "failed_expired", target: Int64 = 43,
                saved: StoredWalkthroughIntent? = nil, transform: ((inout [String: Any]) -> Void)? = nil) async throws -> VerifiedWalkthroughAdvice {
        let current: StoredWalkthroughIntent
        if let saved { current = saved } else { let selected = try await f.owner.readCurrent(scope: scope, request: request); current = try XCTUnwrap(selected) }
        let path = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/SuccessorAdvice/" + name + ".json")
        var data = try Data(contentsOf: path)
        // Synthetic derivatives remain test-local; the eight producer captures stay immutable.
        if let transform {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            transform(&object); data = try JSONSerialization.data(withJSONObject: object)
        }
        AdviceRequestHTTP.body.change { $0 = data }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [AdviceRequestHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let source = try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"owner/project\",\"owner\":\"owner\",\"name\":\"project\",\"slug\":\"owner/project\",\"kind\":\"other\",\"description\":\"source\",\"github_url\":\"https://github.com/owner/project\",\"github_id\":\(target)}".utf8))
        let client = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: endpoint), session: session,
            authentication: APIAuthentication(trustedOrigin: URL(string: "https://advice.test")) { "fixture.token" },
            beforeProtectedDispatch: {}, adviceMonotonic: { f.monotonic.read() })
        return try await client.successorAdvice(WalkthroughAdviceRequest(saved: current, source: source))
    }
    func testAdviceCaptureReconcilesUnknownWithoutExpiryRewrite() async throws {
        for (name, expected): (String, WalkthroughActionState) in [("failed_expired", .failed), ("interrupted_expired", .interrupted)] {
            let f = try await seed(), verified = try await advice(f, name: name)
            let acknowledged = try await f.owner.recordAdvice(verified)
            XCTAssertEqual(acknowledged.captured.state, expected)
            XCTAssertEqual(acknowledged.advice.predecessor.availability.reason, "receipt_expired")
            XCTAssertEqual(acknowledged.advice.dispatchedAt, 100)
            XCTAssertEqual(try snapshot(f).records[0].state, expected); XCTAssertEqual(f.keys.read(), 1)
            try await f.owner.close()
        }
    }
    func testSuccessorPublicationIsNewOnceThenObservationOnlyDuplicate() async throws {
        let f = try await seed(), verified = try await advice(f)
        let acknowledged = try await f.owner.recordAdvice(verified), before = try snapshot(f)
        let first = try await f.owner.prepareSuccessor(acknowledged)
        XCTAssertEqual(first.kind, .newlyPrepared); XCTAssertEqual(first.saved.request.version, 2)
        XCTAssertEqual(first.saved.request.successor?.expectedGitHubID, 43); XCTAssertNil(first.saved.githubID)
        let committed = try bytes(f), duplicate = try await f.owner.prepareSuccessor(acknowledged)
        XCTAssertEqual(duplicate.kind, .alreadyCurrent); XCTAssertEqual(duplicate.saved.key, first.saved.key)
        XCTAssertEqual(try bytes(f), committed); XCTAssertEqual(f.keys.read(), 2)
        var old = before.records[0]; old.current = false
        let after = try snapshot(f)
        XCTAssertEqual(try IntentEncoding.encode(after.records[0]), try IntentEncoding.encode(old)); XCTAssertEqual(after.records.count, 2)
        try await f.owner.close()
        let reopened = try await WalkthroughActions.openExisting(at: f.location)
        let restored = try await reopened.readCurrent(scope: scope, request: request)
        XCTAssertEqual(restored?.request, first.saved.request); XCTAssertEqual(restored?.key, first.saved.key)
        try await reopened.close()
    }

    private func expect<E: Error & Equatable>(_ expected: E, _ operation: () async throws -> Void,
                                               file: StaticString = #filePath, line: UInt = #line) async {
        do { try await operation(); XCTFail("expected \(expected)", file: file, line: line) }
        catch { XCTAssertEqual(error as? E, expected, file: file, line: line) }
    }
    func testExpiryProjectionRetainedButUnrelatedTerminalConflictRefuses() async throws {
        for state: WalkthroughReceiptDisposition in [.expired, .concreteUnavailable] {
            let f = try await seed(state, reason: "receipt_expired"), verified = try await advice(f)
            let oldDeadline = try snapshot(f).records[0].replayUntil
            f.wall.change { $0 = oldDeadline + 1 }
            let ack = try await f.owner.recordAdvice(verified)
            XCTAssertEqual(ack.captured.state, state.storedState)
            XCTAssertEqual(try snapshot(f).records[0].reasonCode, "receipt_expired")
            let result = try await f.owner.prepareSuccessor(ack)
            XCTAssertEqual(result.kind, .newlyPrepared)
            XCTAssertEqual(try snapshot(f).records[0].replayUntil, oldDeadline)
            try await f.owner.close()
        }
        for state: WalkthroughReceiptDisposition in [.interrupted, .cancelled, .concreteUnavailable] {
            let f = try await seed(state, reason: "source_unavailable"), verified = try await advice(f), before = try bytes(f)
            await expect(WalkthroughReceiptError.conflictingState) { _ = try await f.owner.recordAdvice(verified) }
            XCTAssertEqual(try bytes(f), before); XCTAssertEqual(f.keys.read(), 1)
            try await f.owner.close()
        }
    }
    func testCaptureRechecksNumericIdentityAndFullStoredRequest() async throws {
        let f = try await seed(githubID: nil), verified = try await advice(f)
        let old = try await f.owner.readCurrent(scope: scope, request: request)
        _ = try await f.owner.recordReceipt(scope: scope, request: request, key: XCTUnwrap(old).key,
            observation: WalkthroughReceiptObservation(receiptID: receipt, origin: .receiptGET, disposition: .failed, githubID: 44))
        let before = try bytes(f)
        await expect(WalkthroughReceiptError.conflictingGitHubID) { _ = try await f.owner.recordAdvice(verified) }
        XCTAssertEqual(try bytes(f), before); try await f.owner.close()

        let g = try await seed(), original = try await advice(g)
        let ack = try await g.owner.recordAdvice(original), child = try await g.owner.prepareSuccessor(ack)
        let childReceipt = try WalkthroughReceiptID("00000000000000000000000000000008")
        _ = try await g.owner.recordReceipt(scope: scope, request: child.saved.request, key: child.saved.key,
            observation: WalkthroughReceiptObservation(receiptID: childReceipt, origin: .postResponse, disposition: .failed, githubID: 43))
        var row = try snapshot(g).records[1]
        row.requestVersion = 1; row.predecessorKey = nil; row.predecessorReceiptID = nil; row.expectedGitHubID = nil
        // A route-only description can enter the API; storage must still reject it for this v2 key.
        let incorrect = try StoredWalkthroughIntent(row: row, scope: scope, request: request, wallHighWater: 2000)
        let mismatched = try await advice(g, target: 44, saved: incorrect) { value in
            value["expected_github_id"] = 44
            var predecessor = value["predecessor"] as! [String: Any]
            predecessor["id"] = childReceipt.rawValue; predecessor["github_id"] = 43; value["predecessor"] = predecessor
        }
        let unchanged = try bytes(g)
        await expect(WalkthroughReceiptError.invalidBinding) { _ = try await g.owner.recordAdvice(mismatched) }
        XCTAssertEqual(try bytes(g), unchanged); try await g.owner.close()
    }
    func testActiveAdviceIsObservationOnlyAndReadyInvalidationUsesDurableState() async throws {
        let f = try await seed(), before = try bytes(f), active = try await advice(f, name: "active")
        let ack = try await f.owner.recordAdvice(active)
        XCTAssertEqual(ack.captured.state, .unknown); XCTAssertEqual(try bytes(f), before)
        await expect(WalkthroughSuccessorError.ineligible) { _ = try await f.owner.prepareSuccessor(ack) }
        XCTAssertEqual(f.keys.read(), 1); try await f.owner.close()
        let g = try await seed(.ready), revoked = try await advice(g, name: "source_changed")
        let captured = try await g.owner.recordAdvice(revoked)
        XCTAssertEqual(captured.captured.state, .unavailable)
        XCTAssertEqual(try snapshot(g).records[0].reasonCode, "source_unavailable")
        try await g.owner.close()
    }
    func testConcurrentDuplicatesAndLateHistoricalCaptureNeverReselectParent() async throws {
        let f = try await seed(), verified = try await advice(f), ack = try await f.owner.recordAdvice(verified)
        async let a = f.owner.prepareSuccessor(ack)
        async let b = f.owner.prepareSuccessor(ack)
        let results = try await [a, b]
        XCTAssertEqual(results.filter { $0.kind == .newlyPrepared }.count, 1)
        XCTAssertEqual(results.filter { $0.kind == .alreadyCurrent }.count, 1)
        XCTAssertEqual(Set(results.map { $0.saved.key }).count, 1); XCTAssertEqual(f.keys.read(), 2)
        let child = results[0].saved
        f.wall.change { $0 += 1 }; f.monotonic.change { $0 += 10 }
        let late = try await f.owner.recordAdvice(verified)
        XCTAssertEqual(late.captured.key, ack.captured.key); XCTAssertEqual(late.currentTip.action.key, child.key)
        XCTAssertEqual(late.advice.dispatchedAt, 100)
        let before = try bytes(f), duplicate = try await f.owner.prepareSuccessor(late)
        XCTAssertEqual(duplicate.kind, .alreadyCurrent); XCTAssertEqual(try bytes(f), before)
        let selected = try await f.owner.readCurrent(scope: scope, request: request)
        XCTAssertEqual(selected?.key, child.key); XCTAssertEqual(f.keys.read(), 2)
        try await f.owner.close()
    }
    func testOriginalTTLClockAndInterveningAcknowledgmentChecksPrecedeKey() async throws {
        let f = try await seed(), verified = try await advice(f), ack = try await f.owner.recordAdvice(verified), before = try bytes(f)
        for now: Int64 in [30_100, 99, .min] {
            f.monotonic.change { $0 = now }
            await expect(WalkthroughSuccessorError.staleAdvice) { _ = try await f.owner.prepareSuccessor(ack) }
            let recaptured = try await f.owner.recordAdvice(verified)
            XCTAssertEqual(recaptured.advice.dispatchedAt, 100)
            await expect(WalkthroughSuccessorError.staleAdvice) { _ = try await f.owner.prepareSuccessor(recaptured) }
        }
        f.monotonic.change { $0 = 101 }; f.wall.change { $0 = 1999 }
        await expect(WalkthroughIntentError.invalidSnapshot) { _ = try await f.owner.prepareSuccessor(ack) }
        XCTAssertEqual(try bytes(f), before); XCTAssertEqual(f.keys.read(), 1)
        f.wall.change { $0 = 2001 }
        _ = try await f.owner.recordAdvice(verified)
        let changed = try bytes(f)
        await expect(WalkthroughSuccessorError.staleAcknowledgment) { _ = try await f.owner.prepareSuccessor(ack) }
        XCTAssertEqual(try bytes(f), changed); XCTAssertEqual(f.keys.read(), 1)
        try await f.owner.close()
        let reopened = try await WalkthroughActions.openExisting(at: f.location, clock: { 2001 }, monotonic: { 101 }, makeKey: { XCTFail("reopened acknowledgment allocated"); return try WalkthroughActionKey("unexpected-key-1") })
        await expect(WalkthroughSuccessorError.staleAcknowledgment) { _ = try await reopened.prepareSuccessor(ack) }
        try await reopened.close()
    }
    func testExactChildDuplicateRefusesDifferentTargetAndOlderGeneration() async throws {
        let f = try await seed(), firstAdvice = try await advice(f), ack = try await f.owner.recordAdvice(firstAdvice)
        let child = try await f.owner.prepareSuccessor(ack)
        let other = try await advice(f, target: 44, saved: ack.captured) { $0["expected_github_id"] = 44 }
        let otherAck = try await f.owner.recordAdvice(other), before = try bytes(f)
        await expect(WalkthroughSuccessorError.changedSelection) { _ = try await f.owner.prepareSuccessor(otherAck) }
        XCTAssertEqual(try bytes(f), before)
        let nextReceipt = try WalkthroughReceiptID("00000000000000000000000000000008")
        _ = try await f.owner.recordReceipt(scope: scope, request: child.saved.request, key: child.saved.key,
            observation: WalkthroughReceiptObservation(receiptID: nextReceipt, origin: .postResponse, disposition: .failed, githubID: 43))
        let secondAdvice = try await advice(f, target: 44) { value in
            value["expected_github_id"] = 44
            var p = value["predecessor"] as! [String: Any]; p["id"] = nextReceipt.rawValue; p["github_id"] = 43; value["predecessor"] = p
        }
        let secondAck = try await f.owner.recordAdvice(secondAdvice), grandchild = try await f.owner.prepareSuccessor(secondAck)
        XCTAssertEqual(grandchild.kind, .newlyPrepared); XCTAssertEqual(grandchild.saved.request.successor?.expectedGitHubID, 44)
        let late = try await f.owner.recordAdvice(firstAdvice), frozen = try bytes(f)
        XCTAssertEqual(late.currentTip.action.key, grandchild.saved.key)
        await expect(WalkthroughSuccessorError.changedSelection) { _ = try await f.owner.prepareSuccessor(late) }
        XCTAssertEqual(try bytes(f), frozen); XCTAssertEqual(f.keys.read(), 3)
        try await f.owner.close()
    }

    /// Closed-file fixture setup for valid but exhausted stores; no acknowledged value is forged.
    private func reopen(_ f: Fixture, changing change: (inout IntentSnapshot) throws -> Void,
                        key: (@Sendable () throws -> WalkthroughActionKey)? = nil) async throws -> Fixture {
        try await f.owner.close()
        var value = try snapshot(f); try change(&value)
        let encoded = try IntentSnapshotCodec.encode(value), decoded = try IntentSnapshotCodec.decode(encoded)
        let marker = IntentTransactionMarker(schema: 1, storeID: decoded.storeID, transactionID: UUID().uuidString,
            sequence: decoded.sequence, checksum: decoded.checksum!, phase: .committed)
        for (name, data) in [("snapshot.json", encoded), ("transaction.json", try marker.encoded())] {
            let file = try FileHandle(forWritingTo: f.location.storeURL.appendingPathComponent(name))
            try file.write(contentsOf: data); try file.truncate(atOffset: UInt64(data.count)); try file.synchronize(); try file.close()
        }
        let owner = try await WalkthroughActions.openExisting(at: f.location, clock: { f.wall.read() }, monotonic: { f.monotonic.read() }, makeKey: key ?? {
            var count = 0; f.keys.change { $0 += 1; count = $0 }; return try WalkthroughActionKey(String(format: "%016d", count))
        })
        return Fixture(owner: owner, location: f.location, wall: f.wall, monotonic: f.monotonic, keys: f.keys)
    }
    func testCapacitySequenceAndTimeExhaustionRefuseBeforeAllocation() async throws {
        for boundary in ["capacity", "sequence", "time"] {
            let f = try await seed(), verified = try await advice(f)
            _ = try await f.owner.recordAdvice(verified)
            let g = try await reopen(f, changing: { value in
                if boundary == "sequence" { value.sequence = .max }
                if boundary == "capacity" {
                    for i in 1..<128 {
                        value = try value.preparing(scope: scope, request: WalkthroughRequest(RepoAddress("owner/repo\(i)")),
                            key: WalkthroughActionKey("capacity-key-\(1000 + i)"), now: 2000)
                    }
                }
            })
            let ack = try await g.owner.recordAdvice(verified), before = try bytes(g)
            if boundary == "time" { g.wall.change { $0 = .max } }
            await expect(boundary == "capacity" ? WalkthroughIntentError.capacity : .arithmeticOverflow) {
                _ = try await g.owner.prepareSuccessor(ack)
            }
            XCTAssertEqual(g.keys.read(), 1); XCTAssertEqual(try bytes(g), before)
            try await g.owner.close()
        }
    }
    func testCollisionAllocatesOnceWithoutMutationOrRetry() async throws {
        let f = try await seed(), verified = try await advice(f)
        _ = try await f.owner.recordAdvice(verified)
        let g = try await reopen(f, changing: { _ in }, key: {
            f.keys.change { $0 += 1 }; return try WalkthroughActionKey("0000000000000001")
        })
        let ack = try await g.owner.recordAdvice(verified), before = try bytes(g)
        await expect(WalkthroughIntentError.invalidIdentity) { _ = try await g.owner.prepareSuccessor(ack) }
        XCTAssertEqual(g.keys.read(), 2); XCTAssertEqual(try bytes(g), before); try await g.owner.close()
    }
    func testCancelledCapturePersistsButCancelledPreparationDoesNotAllocate() async throws {
        let f = try await seed(), verified = try await advice(f)
        let capturing = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await f.owner.recordAdvice(verified)
        }
        let ack = try await capturing.value, before = try bytes(f)
        XCTAssertEqual(ack.captured.state, .failed)
        let preparing = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await f.owner.prepareSuccessor(ack)
        }
        do { _ = try await preparing.value; XCTFail("cancelled preparation succeeded") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(try bytes(f), before); XCTAssertEqual(f.keys.read(), 1); try await f.owner.close()
    }
    func testCancellationAfterCandidateAllocationDoesNotPublishButAfterPublicationAcknowledges() async throws {
        let f = try await seed(keyHook: { count in if count == 2 { withUnsafeCurrentTask { $0?.cancel() } } })
        let verified = try await advice(f), ack = try await f.owner.recordAdvice(verified), before = try bytes(f)
        let candidate = Task { try await f.owner.prepareSuccessor(ack) }
        do { _ = try await candidate.value; XCTFail("cancelled unpublished candidate succeeded") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(try bytes(f), before); XCTAssertEqual(f.keys.read(), 2)
        let next = try await f.owner.prepareSuccessor(ack)
        XCTAssertEqual(next.kind, .newlyPrepared); XCTAssertEqual(next.saved.key.rawValue, "0000000000000003")
        try await f.owner.close()

        let armed = CoordinatorBox(false)
        let g = try await seed(hook: { step in if armed.read() && step == .pendingWrite { withUnsafeCurrentTask { $0?.cancel() } } })
        let received = try await advice(g), captured = try await g.owner.recordAdvice(received)
        armed.change { $0 = true }
        let publishing = Task { try await g.owner.prepareSuccessor(captured) }
        let published = try await publishing.value
        XCTAssertEqual(published.kind, .newlyPrepared)
        let restored = try await g.owner.readCurrent(scope: scope, request: request)
        XCTAssertEqual(restored?.key, published.saved.key); XCTAssertEqual(g.keys.read(), 2)
        try await g.owner.close()
    }
    func testUnknownPublicationAcknowledgmentBlocksRetryAndReopenNeverCreatesThirdKey() async throws {
        for cut: IntentFileOperation in [.markerPrivacy, .pendingWrite, .temporaryWrite, .renameSnapshot, .committedWrite, .committedFullSync, .finalValidation] {
            let armed = CoordinatorBox(false)
            let f = try await seed(hook: { step in if armed.read() && step == cut { throw IntentFileStoreError.unavailable } })
            let verified = try await advice(f), ack = try await f.owner.recordAdvice(verified)
            armed.change { $0 = true }
            await expect(IntentFileStoreError.unavailable) { _ = try await f.owner.prepareSuccessor(ack) }
            let failedPair = try bytes(f)
            await expect(IntentFileStoreError.blocked) { _ = try await f.owner.prepareSuccessor(ack) }
            XCTAssertEqual(f.keys.read(), 2); XCTAssertEqual(try bytes(f), failedPair)
            try await f.owner.close()
            if [.temporaryWrite, .renameSnapshot, .committedWrite].contains(cut) {
                await expect(IntentFileStoreError.pendingRecovery) { _ = try await WalkthroughActions.openExisting(at: f.location) }
            } else {
                let reopened = try await WalkthroughActions.openExisting(at: f.location, clock: { 2000 }, monotonic: { 100 }, makeKey: {
                    XCTFail("recovery allocated a third key"); return try WalkthroughActionKey("unexpected-key-1")
                })
                let selected = try await reopened.readCurrent(scope: scope, request: request)
                XCTAssertEqual(selected?.key.rawValue, [.markerPrivacy, .pendingWrite].contains(cut) ? "0000000000000001" : "0000000000000002")
                await expect(WalkthroughSuccessorError.staleAcknowledgment) { _ = try await reopened.prepareSuccessor(ack) }
                try await reopened.close()
            }
            XCTAssertEqual(f.keys.read(), 2); XCTAssertEqual(try bytes(f), failedPair)
        }
    }

    func testLostAdviceCaptureAcknowledgmentDoesNotEscapeOrGrantPreparation() async throws {
        for cut: IntentFileOperation in [.temporaryWrite, .finalValidation] {
            let armed = CoordinatorBox(false)
            let f = try await seed(hook: { step in if armed.read() && step == cut { throw IntentFileStoreError.unavailable } })
            let verified = try await advice(f)
            armed.change { $0 = true }
            await expect(IntentFileStoreError.unavailable) { _ = try await f.owner.recordAdvice(verified) }
            let failedPair = try bytes(f)
            await expect(IntentFileStoreError.blocked) { _ = try await f.owner.recordAdvice(verified) }
            XCTAssertEqual(f.keys.read(), 1); XCTAssertEqual(try bytes(f), failedPair)
            try await f.owner.close()
            if cut == .temporaryWrite {
                await expect(IntentFileStoreError.pendingRecovery) { _ = try await WalkthroughActions.openExisting(at: f.location) }
            } else {
                let reopened = try await WalkthroughActions.openExisting(at: f.location)
                let selected = try await reopened.readCurrent(scope: scope, request: request)
                XCTAssertEqual(selected?.state, .failed); XCTAssertEqual(selected?.key.rawValue, "0000000000000001")
                try await reopened.close()
            }
            XCTAssertEqual(f.keys.read(), 1); XCTAssertEqual(try bytes(f), failedPair)
        }
    }
}
