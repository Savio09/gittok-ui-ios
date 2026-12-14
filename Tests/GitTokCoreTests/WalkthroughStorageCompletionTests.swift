import Foundation
import XCTest
@testable import GitTokCore

@MainActor final class WalkthroughStorageCompletionTests: XCTestCase {
    private let scope = try! WalkthroughScope(owner: .account(instance: "example", userID: "user"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
    private let request = try! WalkthroughRequest(RepoAddress("owner/repo"))
    private let key = try! WalkthroughActionKey("0123456789abcdef")
    private let id = try! WalkthroughReceiptID("receipt_A")

    func testExactAdditionalVocabularyAndPhaseValidation() throws {
        for (raw, pending) in [("probe", true), ("publishing", true), ("expired", false), ("cancelled", false)] {
            let state = try XCTUnwrap(WalkthroughActionState(rawValue: raw))
            XCTAssertEqual(state.isPending, pending)
            var snapshot = try fixture(state: state)
            XCTAssertNoThrow(try IntentSnapshotCodec.decode(IntentSnapshotCodec.encode(snapshot)))
            snapshot.records[0].phase = pending ? .terminal : .receipt
            XCTAssertThrowsError(try snapshot.validate())
        }
    }
    func testIdentityOnlyPreservesEveryRowFieldIncludingHistoricalSelection() throws {
        for state in WalkthroughActionState.allCases {
            for historical in [false, true] where !historical || !state.isPending {
                let original = try fixture(state: state, historical: historical)
                let fact = WalkthroughReceiptObservation(identityOnly: id, origin: .postResponse)
                let transition = try original.recordingReceipt(scope: scope, request: request, key: key, observation: fact, now: 101)
                let next = try XCTUnwrap(transition.candidate)
                XCTAssertEqual(try IntentEncoding.encode(next.records), try IntentEncoding.encode(original.records), "\(state):\(historical)")
                XCTAssertEqual(next.wallHighWater, 101); XCTAssertEqual(next.sequence, original.sequence + 1)
                guard case let .recorded(saved) = transition.status else { return XCTFail("missing acknowledgement") }
                XCTAssertEqual(saved.scope, scope); XCTAssertEqual(saved.request, request); XCTAssertEqual(saved.key, key)
                XCTAssertEqual(saved.state, state); XCTAssertEqual(saved.githubID, 42); XCTAssertEqual(saved.wallHighWater, 101)
                XCTAssertEqual(saved.replayUntil, original.records[0].replayUntil)
                let noChange = try next.recordingReceipt(scope: scope, request: request, key: key, observation: fact, now: 99)
                XCTAssertNil(noChange.candidate)
            }
        }
    }

    func testReadyCanExpireButNoOtherTerminalOutcomeCanChange() throws {
        for previous in [WalkthroughActionState.ready, .failed, .interrupted, .unavailable, .expired, .cancelled] {
            for (disposition, state) in [(WalkthroughReceiptDisposition.expired, WalkthroughActionState.expired), (.cancelled, .cancelled)] {
                let original = try fixture(state: previous)
                let fact = try WalkthroughReceiptObservation(receiptID: id, origin: .receiptGET, disposition: disposition)
                if previous == state || (previous == .ready && state == .expired) {
                    let transition = try original.recordingReceipt(scope: scope, request: request, key: key, observation: fact, now: 101)
                    XCTAssertEqual(try XCTUnwrap(transition.candidate).records[0].state, state)
                } else {
                    XCTAssertThrowsError(try original.recordingReceipt(scope: scope, request: request, key: key, observation: fact, now: 101)) {
                        XCTAssertEqual($0 as? WalkthroughReceiptError, .conflictingState)
                    }
                }
            }
        }
    }

    func testIdentityOnlyFirstCaptureBindingOverflowAndNoMetadataInput() throws {
        var original = try fixture()
        original.records[0].githubID = 42
        let fact = WalkthroughReceiptObservation(identityOnly: id, origin: .postResponse)
        let transition = try original.recordingReceipt(scope: scope, request: request, key: key, observation: fact, now: 99)
        let next = try XCTUnwrap(transition.candidate)
        var expected = original.records[0]
        expected.receiptID = id.rawValue; expected.phase = .terminal; expected.state = .unknown
        XCTAssertEqual(try IntentEncoding.encode(next.records[0]), try IntentEncoding.encode(expected))
        XCTAssertEqual(next.wallHighWater, 100)
        for reason in [nil, "should-not-apply"] as [String?] {
            XCTAssertThrowsError(try WalkthroughReceiptObservation(receiptID: id, origin: .receiptGET, disposition: .identityOnly, reason: reason))
        }
        var maxed = next; maxed.sequence = .max
        XCTAssertNil(try maxed.recordingReceipt(scope: scope, request: request, key: key, observation: fact, now: 100).candidate)
        XCTAssertThrowsError(try maxed.recordingReceipt(scope: scope, request: request, key: key, observation: fact, now: 101)) {
            XCTAssertEqual($0 as? WalkthroughIntentError, .arithmeticOverflow)
        }
        XCTAssertThrowsError(try next.recordingReceipt(scope: scope, request: request, key: key,
            observation: WalkthroughReceiptObservation(identityOnly: WalkthroughReceiptID("other"), origin: .receiptGET), now: 101)) {
            XCTAssertEqual($0 as? WalkthroughReceiptError, .conflictingReceipt)
        }
        XCTAssertThrowsError(try next.recordingReceipt(scope: scope, request: WalkthroughRequest(RepoAddress("owner/other")), key: key, observation: fact, now: 101)) {
            XCTAssertEqual($0 as? WalkthroughReceiptError, .invalidBinding)
        }
    }

    func testNewPendingQuarantineReconciliationAndHistoricalRefusal() throws {
        for (disposition, state) in [(WalkthroughReceiptDisposition.probe, WalkthroughActionState.probe), (.publishing, .publishing)] {
            for historical in [false, true] {
                let original = try fixture(state: .unknown, historical: historical)
                let transition = try original.recordingReceipt(scope: scope, request: request, key: key,
                    observation: WalkthroughReceiptObservation(receiptID: id, origin: .receiptGET, disposition: disposition), now: 101)
                if historical {
                    guard case .staleObservation = transition.status else { return XCTFail("historical pending escaped") }
                    XCTAssertNil(transition.candidate)
                } else {
                    XCTAssertEqual(try XCTUnwrap(transition.candidate).records[0].state, state)
                }
            }
        }
    }

    func testProjectionMatchesAcknowledgedActorReadCaptureAndReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("intent-projection-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let location = try IntentStoreLocation(trustedLibrary: root, directoryName: "intents")
        let key = key
        let actor = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, makeKey: { key })
        let admitted = try await actor.prepare(scope: scope, request: request)
        XCTAssertEqual(admitted.scope, scope); XCTAssertEqual(admitted.request, request); XCTAssertEqual(admitted.key, key)
        XCTAssertNil(admitted.state); XCTAssertNil(admitted.githubID)
        XCTAssertEqual(admitted.replayUntil, 100 + IntentSnapshot.replayWindowMilliseconds); XCTAssertEqual(admitted.wallHighWater, 100)
        let unknown = try await actor.recordReceipt(scope: scope, request: request, key: key,
            observation: WalkthroughReceiptObservation(identityOnly: id, origin: .postResponse))
        guard case let .recorded(quarantineAck) = unknown else { return XCTFail("missing acknowledgement") }
        let quarantine = quarantineAck.captured
        XCTAssertEqual(quarantine.state, .unknown); XCTAssertEqual(quarantine.phase, .terminal)
        let ready = try await actor.recordReceipt(scope: scope, request: request, key: key,
            observation: WalkthroughReceiptObservation(receiptID: id, origin: .receiptGET, disposition: .ready, retryUntil: 150, githubID: 42))
        guard case let .recorded(savedAck) = ready else { return XCTFail("missing acknowledgement") }
        let saved = savedAck.captured
        XCTAssertEqual(saved.state, .ready); XCTAssertEqual(saved.githubID, 42); XCTAssertEqual(saved.replayUntil, 150)
        try await actor.close()
        let reopened = try await WalkthroughActions.openExisting(at: location, clock: { 99 })
        let selected = try await reopened.readCurrent(scope: scope, request: request)
        let read = try XCTUnwrap(selected)
        XCTAssertEqual(read.scope, saved.scope); XCTAssertEqual(read.request, saved.request); XCTAssertEqual(read.key, saved.key)
        XCTAssertEqual(read.phase, saved.phase); XCTAssertEqual(read.receiptID, saved.receiptID); XCTAssertEqual(read.state, saved.state)
        XCTAssertEqual(read.githubID, saved.githubID); XCTAssertEqual(read.replayUntil, saved.replayUntil); XCTAssertEqual(read.wallHighWater, saved.wallHighWater)
        try await reopened.close()
    }

    func testProjectionRejectsMismatchedBindingAndInvalidRow() throws {
        let original = try fixture(state: .ready)
        XCTAssertThrowsError(try StoredWalkthroughIntent(row: original.records[0], scope: scope,
            request: WalkthroughRequest(RepoAddress("owner/other")), wallHighWater: 100))
        XCTAssertThrowsError(try StoredWalkthroughIntent(row: original.records[0], scope: scope, request: request, wallHighWater: 99))
        var invalid = original.records[0]; invalid.phase = .receipt
        XCTAssertThrowsError(try StoredWalkthroughIntent(row: invalid, scope: scope, request: request, wallHighWater: 100))
    }

    func testEveryStateFitsReservedGrowthAtFullCapacity() throws {
        var full = try fixture(); full.sequence = 128
        full.records = (0..<128).map { index in
            IntentRecord(scope: scope.digest, key: String(repeating: "K", count: 125) + String(format: "%03d", index),
                owner: String(repeating: "o", count: 39), name: String(repeating: "n", count: 97) + String(format: "%03d", index),
                sequence: UInt64(index + 1), createdAt: 100, replayUntil: 100 + IntentSnapshot.replayWindowMilliseconds)
        }
        let first = full.records[0], firstRequest = try WalkthroughRequest(RepoAddress(first.owner + "/" + first.name))
        let captured = try full.recordingReceipt(scope: scope, request: firstRequest, key: WalkthroughActionKey(first.key),
            observation: WalkthroughReceiptObservation(identityOnly: id, origin: .postResponse), now: 100)
        XCTAssertEqual(try XCTUnwrap(captured.candidate).records.count, 128)
        XCTAssertEqual(captured.candidate?.records[0].state, .unknown)
        let reservation = try IntentSnapshotCodec.reservation(for: full)
        for state in WalkthroughActionState.allCases {
            var filled = full
            for index in filled.records.indices {
                filled.records[index].phase = state.isPending ? .receipt : .terminal
                filled.records[index].state = state; filled.records[index].receiptID = String(repeating: "R", count: 200)
                filled.records[index].reasonCode = String(repeating: "\u{0000}", count: 128)
                filled.records[index].serverRetryUntil = .min; filled.records[index].replayUntil = .min
                filled.records[index].githubID = UInt64(Int64.max)
            }
            let encoded = try IntentSnapshotCodec.encode(filled)
            XCTAssertEqual(try IntentSnapshotCodec.decode(encoded).records.count, 128)
            XCTAssertLessThanOrEqual(encoded.count, reservation.encodedFuture)
            for row in filled.records { XCTAssertLessThanOrEqual(try IntentEncoding.encode(row).count, reservation.largestRow) }
            let first = filled.records[0], request = try WalkthroughRequest(RepoAddress(first.owner + "/" + first.name))
            let transition = try filled.recordingReceipt(scope: scope, request: request, key: WalkthroughActionKey(first.key),
                observation: WalkthroughReceiptObservation(identityOnly: WalkthroughReceiptID(first.receiptID!), origin: .receiptGET), now: 101)
            XCTAssertEqual(try XCTUnwrap(transition.candidate).records.count, 128)
        }
        XCTAssertEqual(reservation.largestRow, 1629); XCTAssertEqual(reservation.envelope, 221)
        XCTAssertEqual(reservation.reservedTotal, 528511)
        XCTAssertLessThanOrEqual(reservation.reservedTotal, IntentSnapshotCodec.maximumBytes)
    }

    func testOriginalCanonicalSnapshotVocabularyReencodesByteForByte() throws {
        // Fixed canonical/checksummed fixture also verified by the archived fac80cf decoder.
        let bytes = Data(#"{"checksum":"c4ed86cc517eb3f80f6108bf0294a117df6ac2e36212dcbb9d290e87e860b19a","records":[{"createdAt":100,"current":true,"githubID":null,"key":"0000000000000000","name":"repo0","owner":"owner","phase":"prepared","reasonCode":null,"receiptID":null,"replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":1,"serverRetryUntil":null,"state":null},{"createdAt":100,"current":true,"githubID":null,"key":"0000000000000001","name":"repo1","owner":"owner","phase":"possiblySubmitted","reasonCode":null,"receiptID":null,"replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":2,"serverRetryUntil":null,"state":null},{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000002","name":"repo2","owner":"owner","phase":"receipt","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":3,"serverRetryUntil":150,"state":"queued"},{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000003","name":"repo3","owner":"owner","phase":"receipt","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":4,"serverRetryUntil":150,"state":"reading"},{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000004","name":"repo4","owner":"owner","phase":"receipt","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":5,"serverRetryUntil":150,"state":"writing"},{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000005","name":"repo5","owner":"owner","phase":"receipt","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":6,"serverRetryUntil":150,"state":"reviewing"},{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000006","name":"repo6","owner":"owner","phase":"terminal","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":7,"serverRetryUntil":150,"state":"ready"},{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000007","name":"repo7","owner":"owner","phase":"terminal","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":8,"serverRetryUntil":150,"state":"failed"},{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000008","name":"repo8","owner":"owner","phase":"terminal","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":9,"serverRetryUntil":150,"state":"interrupted"},{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000009","name":"repo9","owner":"owner","phase":"terminal","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":10,"serverRetryUntil":150,"state":"unavailable"},{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000010","name":"repo10","owner":"owner","phase":"terminal","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":11,"serverRetryUntil":150,"state":"unknown"}],"schema":1,"sequence":11,"storeID":"00000000-0000-0000-0000-000000000001","wallHighWater":100}"#.utf8)
        let snapshot = try IntentSnapshotCodec.decode(bytes)
        XCTAssertEqual(snapshot.records.count, 11)
        XCTAssertEqual(try IntentSnapshotCodec.encode(snapshot), bytes)
    }

    func testCurrentCodecAcceptsExactNewFixturesRefusedByArchivedCodec() throws {
        let fixtures = [
            #"{"checksum":"fd9c3da90c9037309aac317419d36a5b6a190acb73a53600239ad4947372d062","records":[{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000002","name":"repo2","owner":"owner","phase":"receipt","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":1,"serverRetryUntil":150,"state":"probe"}],"schema":1,"sequence":1,"storeID":"00000000-0000-0000-0000-000000000001","wallHighWater":100}"#,
            #"{"checksum":"e997b9316f61b49657115091e486b2f389f17029b09edf630eb4e6f871c5bd1d","records":[{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000002","name":"repo2","owner":"owner","phase":"receipt","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":1,"serverRetryUntil":150,"state":"publishing"}],"schema":1,"sequence":1,"storeID":"00000000-0000-0000-0000-000000000001","wallHighWater":100}"#,
            #"{"checksum":"c2ae4afb6125d806c1b9381347db41f37386d879726a15c766d76bab3955ffd4","records":[{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000002","name":"repo2","owner":"owner","phase":"terminal","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":1,"serverRetryUntil":150,"state":"expired"}],"schema":1,"sequence":1,"storeID":"00000000-0000-0000-0000-000000000001","wallHighWater":100}"#,
            #"{"checksum":"b18c4d57e597a1e15c440e6afe9ac90b60c725aca10c97397f17dca6cd100e18","records":[{"createdAt":100,"current":true,"githubID":42,"key":"0000000000000002","name":"repo2","owner":"owner","phase":"terminal","reasonCode":"retained","receiptID":"receipt_A","replayUntil":150,"requestVersion":1,"scope":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","sequence":1,"serverRetryUntil":150,"state":"cancelled"}],"schema":1,"sequence":1,"storeID":"00000000-0000-0000-0000-000000000001","wallHighWater":100}"#
        ]
        for text in fixtures {
            let bytes = Data(text.utf8)
            XCTAssertEqual(try IntentSnapshotCodec.encode(IntentSnapshotCodec.decode(bytes)), bytes)
        }
    }

    private func fixture(state: WalkthroughActionState? = nil, historical: Bool = false) throws -> IntentSnapshot {
        var snapshot = try IntentSnapshot(storeID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, now: 100)
            .preparing(scope: scope, request: request, key: key, now: 100)
        if let state {
            snapshot.records[0].state = state; snapshot.records[0].receiptID = id.rawValue
            snapshot.records[0].phase = state.isPending ? .receipt : .terminal
            snapshot.records[0].reasonCode = "retained"; snapshot.records[0].githubID = 42
            snapshot.records[0].serverRetryUntil = 200; snapshot.records[0].replayUntil = 200
        }
        if historical {
            snapshot.records[0].current = false; snapshot.sequence = 2
            snapshot.records.append(IntentRecord(scope: scope.digest, key: "another-valid-key", owner: request.owner, name: request.name,
                sequence: 2, createdAt: 100, replayUntil: 100 + IntentSnapshot.replayWindowMilliseconds))
        }
        try snapshot.validate()
        return snapshot
    }
}
