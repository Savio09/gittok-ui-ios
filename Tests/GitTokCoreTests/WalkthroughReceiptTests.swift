import Foundation
import XCTest
@testable import GitTokCore

@MainActor
final class WalkthroughReceiptTests: XCTestCase {
    private let scope = try! WalkthroughScope(owner: .account(instance: "example", userID: "user"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
    private let request = try! WalkthroughRequest(RepoAddress("owner/repo"))
    private let key = try! WalkthroughActionKey("0123456789abcdef")
    private let receiptID = try! WalkthroughReceiptID("receipt_A")
    private let dispositions: [(WalkthroughReceiptDisposition, WalkthroughActionState?)] = [
        (.probe, .probe), (.publishing, .publishing), (.expired, .expired), (.cancelled, .cancelled),
        (.queued, .queued), (.reading, .reading), (.writing, .writing), (.reviewing, .reviewing),
        (.ready, .ready), (.failed, .failed), (.interrupted, .interrupted), (.concreteUnavailable, .unavailable),
        (.transientUnavailable, nil), (.unknownWireState, .unknown)
    ]
    private func observation(_ state: WalkthroughReceiptDisposition, origin: WalkthroughReceiptOrigin = .receiptGET,
                             reason: String? = nil, retryUntil: Int64? = nil, githubID: UInt64? = nil,
                             id: WalkthroughReceiptID? = nil) throws -> WalkthroughReceiptObservation {
        try .init(receiptID: id ?? receiptID, origin: origin, disposition: state, reason: reason, retryUntil: retryUntil, githubID: githubID)
    }
    private func fixture(state: WalkthroughActionState? = nil, historical: Bool = false) throws -> IntentSnapshot {
        var snapshot = try IntentSnapshot(storeID: UUID(), now: 100).preparing(scope: scope, request: request, key: key, now: 100)
        if let state {
            snapshot.records[0].state = state; snapshot.records[0].receiptID = receiptID.rawValue
            snapshot.records[0].phase = state.isPending ? .receipt : .terminal
        }
        if historical {
            snapshot.records[0].current = false; snapshot.sequence = 2
            snapshot.records.append(IntentRecord(scope: scope.digest, key: "another-valid-key", owner: request.owner, name: request.name,
                                                 sequence: 2, createdAt: 100, replayUntil: snapshot.records[0].replayUntil))
        }
        try snapshot.validate()
        return snapshot
    }
    private func location() throws -> IntentStoreLocation {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("intent-receipt-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return try IntentStoreLocation(trustedLibrary: root, directoryName: "intents")
    }
    private func bytes(_ location: IntentStoreLocation, _ name: String = "snapshot.json") throws -> Data {
        try Data(contentsOf: location.storeURL.appendingPathComponent(name))
    }
    private func install(_ snapshot: IntentSnapshot, at location: IntentStoreLocation) throws {
        let encoded = try IntentSnapshotCodec.encode(snapshot), checked = try IntentSnapshotCodec.decode(encoded)
        let marker = IntentTransactionMarker(schema: 1, storeID: checked.storeID, transactionID: UUID().uuidString,
                                             sequence: checked.sequence, checksum: checked.checksum!, phase: .committed)
        for (name, contents) in [("snapshot.json", encoded), ("transaction.json", try marker.encoded())] {
            var url = location.storeURL.appendingPathComponent(name)
            try contents.write(to: url)
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        }
    }
    private func seed(state: WalkthroughActionState? = nil, historical: Bool = false) throws -> IntentStoreLocation {
        let location = try location()
        try IntentFileStore.initializeEmpty(at: location, now: 100).close()
        try install(fixture(state: state, historical: historical), at: location)
        return location
    }
    private func assertError<T, E: Error & Equatable>(_ expected: E, _ action: @autoclosure () throws -> T,
                                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) { XCTAssertEqual($0 as? E, expected, file: file, line: line) }
    }
    private func recorded(_ status: IntentReceiptStatus, file: StaticString = #filePath, line: UInt = #line) throws -> StoredWalkthroughIntent {
        guard case let .recorded(value) = status else { XCTFail("expected recording", file: file, line: line); throw WalkthroughReceiptError.invalidBinding }
        return value
    }
    private func recorded(_ status: WalkthroughReceiptStatus, file: StaticString = #filePath, line: UInt = #line) throws -> StoredWalkthroughIntent {
        guard case let .recorded(value) = status else { XCTFail("expected recording", file: file, line: line); throw WalkthroughReceiptError.invalidBinding }
        return value.captured
    }
    func testFirstReceiptPreservesAdmissionIdentityAndOnlyShortensDeadline() throws {
        let original = try fixture(), deadline = original.records[0].replayUntil
        let transition = try original.recordingReceipt(scope: scope, request: request, key: key,
            observation: observation(.reading, origin: .postResponse, reason: "info", retryUntil: deadline - 10, githubID: 42), now: 99)
        let result = try recorded(transition.status), next = try XCTUnwrap(transition.candidate)
        XCTAssertEqual(result.key, key); XCTAssertEqual(result.receiptID, receiptID); XCTAssertEqual(result.phase, .receipt)
        XCTAssertEqual(next.storeID, original.storeID); XCTAssertEqual(next.wallHighWater, 100); XCTAssertEqual(next.sequence, 2)
        XCTAssertEqual(next.records[0].sequence, 1); XCTAssertEqual(next.records[0].createdAt, 100)
        XCTAssertEqual(next.records[0].key, key.rawValue); XCTAssertEqual(next.records[0].scope, scope.digest)
        XCTAssertEqual(next.records[0].owner, request.owner); XCTAssertEqual(next.records[0].name, request.name)
        XCTAssertEqual(next.records[0].requestVersion, 1); XCTAssertTrue(next.records[0].current)
        XCTAssertEqual(next.records[0].replayUntil, deadline - 10); XCTAssertEqual(next.records[0].githubID, 42)
        let later = try XCTUnwrap(next.recordingReceipt(scope: scope, request: request, key: key,
            observation: observation(.reviewing, retryUntil: deadline + 100), now: 101).candidate)
        XCTAssertEqual(later.records[0].serverRetryUntil, deadline - 10)
        XCTAssertEqual(later.records[0].replayUntil, deadline - 10); XCTAssertEqual(later.records[0].githubID, 42)
        XCTAssertNil(later.records[0].reasonCode)
    }
    func testUnknownPendingReconciliationRequiresGETAndCurrentRow() throws {
        for historical in [false, true] {
            let original = try fixture(state: .unknown, historical: historical)
            for origin in [WalkthroughReceiptOrigin.postResponse, .receiptGET] {
                let transition = try original.recordingReceipt(scope: scope, request: request, key: key,
                    observation: observation(.reading, origin: origin, reason: "must-not-leak", retryUntil: 1, githubID: 42), now: 1000)
                if !historical && origin == .receiptGET {
                    let next = try XCTUnwrap(transition.candidate)
                    XCTAssertEqual(next.records[0].phase, .receipt); XCTAssertEqual(next.records[0].state, .reading)
                } else {
                    guard case .staleObservation = transition.status else { return XCTFail("historical/POST reconciliation escaped") }
                    XCTAssertNil(transition.candidate)
                }
            }
            let terminal = try XCTUnwrap(original.recordingReceipt(scope: scope, request: request, key: key, observation: observation(.ready), now: 101).candidate)
            XCTAssertEqual(terminal.records[0].phase, .terminal); XCTAssertEqual(terminal.records[0].state, .ready)
            XCTAssertEqual(terminal.records[0].current, !historical)
            if historical { XCTAssertEqual(try IntentEncoding.encode(terminal.records[1]), try IntentEncoding.encode(original.records[1])) }
        }
    }
    func testFirstReceiptReopensAndConflictingIDNeverReplacesIt() throws {
        let location = try seed(), owner = try IntentFileStore.openExisting(at: location)
        let result = try recorded(owner.recordReceipt(scope: scope, request: request, key: key, observation: observation(.ready), now: 100))
        XCTAssertEqual(result.receiptID, receiptID)
        try owner.close()
        let reopened = try IntentFileStore.openExisting(at: location), old = try bytes(location), marker = try bytes(location, "transaction.json")
        XCTAssertEqual(try reopened.readCurrent(scope: scope, request: request)?.receiptID, receiptID)
        assertError(WalkthroughReceiptError.conflictingReceipt, try reopened.recordReceipt(scope: scope, request: request, key: key,
            observation: observation(.ready, id: WalkthroughReceiptID("receipt_B")), now: 101))
        XCTAssertEqual(try bytes(location), old); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        try reopened.close()
    }

    func testCancelledLateCaptureKeepsOriginalScopeAndActualStorageOutcome() async throws {
        for (timing, identityOnly) in ["entry", "clock", "markerPrivacy", "pendingTruncate", "finalValidation", "io"].flatMap({ timing in [false, true].map { (timing, $0) } }) {
            let location = try seed()
            let otherScope = try WalkthroughScope(owner: .account(instance: "example", userID: "other"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
            let otherKey = try WalkthroughActionKey("another-valid-key")
            let both = try IntentSnapshotCodec.decode(bytes(location)).preparing(scope: otherScope, request: request, key: otherKey, now: 100)
            try install(both, at: location)
            let owner = try await WalkthroughActions.openExisting(at: location, clock: {
                if ["clock", "io"].contains(timing) { withUnsafeCurrentTask { $0?.cancel() } }
                return 101
            }, makeKey: { XCTFail("receipt capture generated key"); throw IntentFileStoreError.unavailable }, beforeFileOperation: { step in
                if (timing == "markerPrivacy" && step == .markerPrivacy) || (timing == "pendingTruncate" && step == .pendingTruncate) || (timing == "finalValidation" && step == .finalValidation) {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                if timing == "io", step == .pendingTruncate { throw IntentFileStoreError.unavailable }
            })
            let scope = scope, request = request, key = key, fact = try identityOnly ? WalkthroughReceiptObservation(identityOnly: receiptID, origin: .postResponse) : observation(.reading, origin: .postResponse)
            let operation = Task { @MainActor in
                if timing == "entry" { withUnsafeCurrentTask { $0?.cancel() } }
                return try await owner.recordReceipt(scope: scope, request: request, key: key, observation: fact)
            }
            switch await operation.result {
            case let .success(status):
                XCTAssertNotEqual(timing, "io")
                let saved = try recorded(status)
                XCTAssertEqual(saved.key, key); XCTAssertEqual(saved.receiptID, receiptID)
            case let .failure(error):
                XCTAssertEqual(timing, "io", "capture must survive cancellation")
                XCTAssertEqual(error as? IntentFileStoreError, .unavailable)
            }
            if timing == "io" {
                let retry = Task { try await owner.recordReceipt(scope: scope, request: request, key: key, observation: fact) }
                switch await retry.result {
                case .success: XCTFail("failed owner reused")
                case .failure(let error): XCTAssertEqual(error as? IntentFileStoreError, .blocked)
                }
            } else {
                let saved = try IntentSnapshotCodec.decode(bytes(location))
                XCTAssertEqual(saved.records[0].receiptID, receiptID.rawValue)
                XCTAssertEqual(saved.records[0].scope, scope.digest)
                XCTAssertEqual(try IntentEncoding.encode(saved.records[1]), try IntentEncoding.encode(both.records[1]))
                let other = try await owner.readCurrent(scope: otherScope, request: request)
                XCTAssertEqual(other?.key, otherKey); XCTAssertNil(other?.receiptID)
            }
            try await owner.close()
            if timing != "io" {
                let reopened = try IntentFileStore.openExisting(at: location)
                XCTAssertEqual(try reopened.readCurrent(scope: scope, request: request)?.receiptID, receiptID)
                try reopened.close()
            }
        }
    }

    func testInitialAndPendingObservationMatrixDoesNotRankStages() throws {
        for initial in [WalkthroughActionPhase.prepared, .possiblySubmitted, .receipt] {
            var original = try fixture(state: initial == .receipt ? .reviewing : nil)
            original.records[0].phase = initial
            for (disposition, mappedState) in dispositions {
                let transition = try original.recordingReceipt(scope: scope, request: request, key: key,
                    observation: observation(disposition, origin: .postResponse), now: 101)
                let next = transition.candidate ?? original
                let expected = mappedState ?? (initial == .receipt ? .reviewing : .unknown)
                XCTAssertEqual(next.records[0].state, expected, "\(initial):\(disposition)")
                XCTAssertEqual(next.records[0].phase, expected.isPending ? .receipt : .terminal)
                XCTAssertEqual(try recorded(transition.status).receiptID, receiptID)
                XCTAssertEqual(next.records[0].sequence, original.records[0].sequence)
                XCTAssertEqual(next.records[0].createdAt, original.records[0].createdAt)
                XCTAssertEqual(next.records[0].replayUntil, original.records[0].replayUntil)
            }
        }
    }
    func testKnownTerminalMatrixNeverRestartsAndUnavailableIsExplicit() throws {
        for state in [WalkthroughActionState.ready, .failed, .interrupted, .unavailable, .expired, .cancelled] {
            for (disposition, mappedState) in dispositions {
                let original = try fixture(state: state)
                let fact = try observation(disposition, reason: "observed", retryUntil: 10, githubID: 42)
                if let incoming = mappedState, !incoming.isPending, incoming != .unknown,
                   incoming != state, !(state == .ready && [.concreteUnavailable, .expired].contains(disposition)) {
                    assertError(WalkthroughReceiptError.conflictingState,
                        try original.recordingReceipt(scope: scope, request: request, key: key, observation: fact, now: 101))
                } else {
                    let transition = try original.recordingReceipt(scope: scope, request: request, key: key, observation: fact, now: 101)
                    if mappedState?.isPending == true {
                        guard case .staleObservation = transition.status else { return XCTFail("known terminal restarted") }
                        XCTAssertNil(transition.candidate)
                    } else {
                        let next = try XCTUnwrap(transition.candidate)
                        let expected: WalkthroughActionState = state == .ready && [.concreteUnavailable, .expired].contains(disposition) ? mappedState! : state
                        XCTAssertEqual(next.records[0].state, expected, "\(state):\(disposition)")
                        XCTAssertEqual(next.records[0].phase, .terminal)
                    }
                }
            }
        }
        let firstTransient = try fixture().recordingReceipt(scope: scope, request: request, key: key,
            observation: observation(.transientUnavailable), now: 100)
        XCTAssertEqual(try XCTUnwrap(firstTransient.candidate).records[0].state, .unknown)
        // Recognized interrupted may carry unknown accounting, but is not unknown client wire state.
        let interrupted = try fixture(state: .interrupted)
        assertError(WalkthroughReceiptError.conflictingState,
            try interrupted.recordingReceipt(scope: scope, request: request, key: key, observation: observation(.ready), now: 101))
    }
    func testHistoricalUnknownPendingIsNoWriteButTerminalMetadataRemainsHistorical() throws {
        let location = try seed(state: .unknown, historical: true), owner = try IntentFileStore.openExisting(at: location)
        let original = try bytes(location), marker = try bytes(location, "transaction.json")
        let incoming = try observation(.reading, reason: "must-not-apply", retryUntil: .min, githubID: UInt64(Int64.max))
        let status = try owner.recordReceipt(scope: scope, request: request, key: key, observation: incoming, now: .max)
        guard case .staleObservation = status else { return XCTFail("historical pending escaped") }
        XCTAssertEqual(try bytes(location), original); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        _ = try recorded(owner.recordReceipt(scope: scope, request: request, key: key, observation: observation(.ready, reason: "known"), now: 101))
        let next = try IntentSnapshotCodec.decode(bytes(location)), old = try IntentSnapshotCodec.decode(original)
        XCTAssertFalse(next.records[0].current); XCTAssertEqual(next.records[0].state, .ready)
        XCTAssertEqual(next.records[0].sequence, old.records[0].sequence)
        XCTAssertEqual(try IntentEncoding.encode(next.records[1]), try IntentEncoding.encode(old.records[1]))
        XCTAssertEqual(try owner.readCurrent(scope: scope, request: request)?.key.rawValue, "another-valid-key")
        try owner.close()
    }
    func testMalformedMetadataAndBindingOrNumericConflictsNeverPartiallyApply() throws {
        let location = try seed(), owner = try IntentFileStore.openExisting(at: location)
        let original = try bytes(location), marker = try bytes(location, "transaction.json")
        for reason in ["", String(repeating: "x", count: 129), String(repeating: "é", count: 65)] {
            assertError(WalkthroughIntentError.invalidIdentity, try owner.recordReceipt(scope: scope, request: request, key: key,
                observation: observation(.reading, reason: reason), now: 101))
        }
        for id in [UInt64(0), UInt64(Int64.max) + 1, UInt64.max] {
            assertError(WalkthroughIntentError.invalidIdentity, try owner.recordReceipt(scope: scope, request: request, key: key,
                observation: observation(.reading, githubID: id), now: 101))
        }
        for id in ["", "../receipt", "é", String(repeating: "R", count: 201)] {
            assertError(WalkthroughIntentError.invalidIdentity, try owner.recordReceipt(scope: scope, request: request, key: key,
                observation: observation(.reading, id: WalkthroughReceiptID(id)), now: 101))
        }
        let otherScope = try WalkthroughScope(owner: .account(instance: "example", userID: "other"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
        let otherRequest = try WalkthroughRequest(RepoAddress("owner/other")), otherKey = try WalkthroughActionKey("another-valid-key")
        for (scope, request, key) in [(otherScope, request, key), (scope, otherRequest, key), (scope, request, otherKey)] {
            assertError(WalkthroughReceiptError.invalidBinding, try owner.recordReceipt(scope: scope, request: request, key: key,
                observation: observation(.reading), now: 101))
        }
        XCTAssertEqual(try bytes(location), original); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        _ = try owner.recordReceipt(scope: scope, request: request, key: key, observation: observation(.reading, githubID: 42), now: 100)
        let bound = try bytes(location), boundMarker = try bytes(location, "transaction.json")
        assertError(WalkthroughReceiptError.conflictingGitHubID, try owner.recordReceipt(scope: scope, request: request, key: key,
            observation: observation(.reading, reason: "must-not-change", retryUntil: .min, githubID: 43), now: .max))
        XCTAssertEqual(try bytes(location), bound); XCTAssertEqual(try bytes(location, "transaction.json"), boundMarker)
        _ = try owner.recordReceipt(scope: scope, request: request, key: key, observation: observation(.reading), now: 100)
        XCTAssertEqual(try bytes(location), bound)
        try owner.close()
    }
    func testReceiptSurvivesExpiryAndRollbackWhileRetryCeilingOnlyShortens() throws {
        let location = try seed(), original = try IntentSnapshotCodec.decode(bytes(location)), deadline = original.records[0].replayUntil
        let owner = try IntentFileStore.openExisting(at: location)
        XCTAssertEqual(try owner.prepareSubmission(scope: scope, request: request, key: key, now: deadline), .expired(wallHighWater: deadline))
        _ = try recorded(owner.recordReceipt(scope: scope, request: request, key: key, observation: observation(.reading, reason: "pending", retryUntil: deadline - 1), now: 99))
        _ = try recorded(owner.recordReceipt(scope: scope, request: request, key: key, observation: observation(.reviewing), now: 98))
        var snapshot = try IntentSnapshotCodec.decode(bytes(location))
        XCTAssertEqual(snapshot.wallHighWater, deadline); XCTAssertEqual(snapshot.records[0].serverRetryUntil, deadline - 1)
        XCTAssertEqual(snapshot.records[0].replayUntil, deadline - 1); XCTAssertNil(snapshot.records[0].reasonCode)
        _ = try owner.recordReceipt(scope: scope, request: request, key: key, observation: observation(.ready, retryUntil: .min), now: 100)
        _ = try owner.recordReceipt(scope: scope, request: request, key: key, observation: observation(.ready, retryUntil: .max), now: 100)
        snapshot = try IntentSnapshotCodec.decode(bytes(location))
        XCTAssertEqual(snapshot.records[0].serverRetryUntil, .min); XCTAssertEqual(snapshot.records[0].replayUntil, .min)
        XCTAssertEqual(snapshot.records[0].createdAt, original.records[0].createdAt)
        XCTAssertEqual(snapshot.records[0].sequence, original.records[0].sequence)
        try owner.close()
    }
    func testSequenceExhaustionAllowsExactDuplicatesButRefusesAnyRequiredWrite() throws {
        let location = try seed(state: .ready)
        var maxed = try IntentSnapshotCodec.decode(bytes(location)); maxed.sequence = .max; maxed.records[0].reasonCode = "retained"
        try install(maxed, at: location)
        let owner = try IntentFileStore.openExisting(at: location), original = try bytes(location), marker = try bytes(location, "transaction.json")
        let exact = try observation(.ready, reason: "retained")
        XCTAssertEqual(try recorded(owner.recordReceipt(scope: scope, request: request, key: key, observation: exact, now: 99)).receiptID, receiptID)
        for fact in [try observation(.ready), try observation(.ready, reason: "retained", retryUntil: 1), try observation(.ready, reason: "retained", githubID: 42), try observation(.concreteUnavailable, reason: "retained")] {
            assertError(WalkthroughIntentError.arithmeticOverflow, try owner.recordReceipt(scope: scope, request: request, key: key, observation: fact, now: 100))
        }
        assertError(WalkthroughIntentError.arithmeticOverflow, try owner.recordReceipt(scope: scope, request: request, key: key, observation: exact, now: 101))
        XCTAssertEqual(try bytes(location), original); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        XCTAssertEqual(try owner.readCurrent(scope: scope, request: request)?.receiptID, receiptID)
        try owner.close()
    }
    func testFullCapacityWithMaximalReceiptFieldsUsesExistingReservation() throws {
        let location = try seed()
        var full = try IntentSnapshotCodec.decode(bytes(location)); full.sequence = 128
        let reason = String(repeating: "\u{0000}", count: 128), id = try WalkthroughReceiptID(String(repeating: "R", count: 200))
        full.records = (0..<128).map { index -> IntentRecord in
            let rowKey = index == 127 ? key.rawValue : String(format: "%016d", index)
            let name = index == 127 ? request.name : "repo\(index)"
            var row = IntentRecord(scope: scope.digest, key: rowKey, owner: request.owner, name: name,
                                   sequence: UInt64(index + 1), createdAt: 100, replayUntil: 100 + IntentSnapshot.replayWindowMilliseconds)
            if index < 127 {
                row.phase = .receipt; row.state = .reviewing; row.receiptID = id.rawValue; row.reasonCode = reason
                row.githubID = UInt64(Int64.max); row.serverRetryUntil = .min; row.replayUntil = .min
            }
            return row
        }
        try install(full, at: location)
        let owner = try IntentFileStore.openExisting(at: location)
        _ = try recorded(owner.recordReceipt(scope: scope, request: request, key: key,
            observation: observation(.reviewing, reason: reason, retryUntil: .min, githubID: UInt64(Int64.max), id: id), now: 100))
        let finalBytes = try bytes(location), next = try IntentSnapshotCodec.decode(finalBytes)
        XCTAssertEqual(next.records.count, 128); XCTAssertEqual(next.sequence, 129)
        XCTAssertEqual(next.records[127].reasonCode, reason); XCTAssertEqual(next.records[127].receiptID, id.rawValue)
        XCTAssertEqual(try IntentEncoding.encode(Array(next.records.prefix(127))), try IntentEncoding.encode(Array(full.records.prefix(127))))
        XCTAssertLessThanOrEqual(finalBytes.count, IntentSnapshotCodec.maximumBytes)
        XCTAssertLessThanOrEqual(try IntentSnapshotCodec.reservation(for: next).largestRow, IntentSnapshotCodec.reservedRowBytes)
        try owner.close()
    }

    func testEveryFirstReceiptAndRevocationFaultPreservesIdentityOrRefusesReopen() throws {
        let points = IntentFileOperation.allCases.filter { ![.createMarker, .pendingSupportSync, .pendingLibrarySync].contains($0) }
        for scenario in ["first", "revocation", "identity", "expiry"] {
            let revocation = ["revocation", "expiry"].contains(scenario)
            for failure in points {
                let location = try seed(state: revocation ? .ready : nil)
                let finalState: WalkthroughActionState = scenario == "identity" ? .unknown : (scenario == "expiry" ? .expired : (revocation ? .unavailable : .ready))
                let fact = try scenario == "identity" ? WalkthroughReceiptObservation(identityOnly: receiptID, origin: .postResponse) : observation(scenario == "expiry" ? .expired : (revocation ? .concreteUnavailable : .ready), reason: "observed", retryUntil: 1, githubID: 42)
                var reached = false
                let owner = try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(before: { step in
                    if step == failure { reached = true; throw IntentFileStoreError.unavailable }
                }))
                assertError(IntentFileStoreError.unavailable, try owner.recordReceipt(scope: scope, request: request, key: key, observation: fact, now: 101))
                XCTAssertTrue(reached, "\(revocation):\(failure)")
                let retained = try bytes(location), marker = try bytes(location, "transaction.json")
                assertError(IntentFileStoreError.blocked, try owner.recordReceipt(scope: scope, request: request, key: key, observation: fact, now: 101))
                assertError(IntentFileStoreError.blocked, try owner.readCurrent(scope: scope, request: request))
                assertError(IntentFileStoreError.blocked, try owner.prepareSubmission(scope: scope, request: request, key: key, now: 101))
                assertError(IntentFileStoreError.blocked, try owner.prepare(scope: scope, request: request, now: 101, makeKey: { XCTFail("blocked capture allocated key"); return key }))
                XCTAssertEqual(try bytes(location), retained); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
                try owner.close()
                let preMarker = [.markerPrivacy, .pendingWrite].contains(failure)
                let committed = [.committedTruncate, .committedFileSync, .committedDirectorySync, .committedFullSync, .finalValidation].contains(failure)
                if preMarker || committed {
                    let reopened = try IntentFileStore.openExisting(at: location)
                    let before = try reopened.readCurrent(scope: scope, request: request)
                    XCTAssertEqual(before?.key, key)
                    XCTAssertEqual(before?.receiptID, revocation || committed ? receiptID : nil)
                    if committed {
                        let snapshot = try IntentSnapshotCodec.decode(retained)
                        XCTAssertEqual(snapshot.records[0].state, finalState)
                    }
                    let result = try recorded(reopened.recordReceipt(scope: scope, request: request, key: key, observation: fact, now: 101))
                    XCTAssertEqual(result.key, key); XCTAssertEqual(result.receiptID, receiptID)
                    if committed {
                        XCTAssertEqual(try bytes(location), retained); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
                    }
                    assertError(WalkthroughReceiptError.conflictingReceipt, try reopened.recordReceipt(scope: scope, request: request, key: key,
                        observation: observation(.ready, id: WalkthroughReceiptID("replacement")), now: 101))
                    try reopened.close()
                } else {
                    let expected: IntentFileStoreError = failure == .pendingTruncate ? .invalidEncoding : .pendingRecovery
                    assertError(expected, try IntentFileStore.openExisting(at: location))
                    assertError(expected, try IntentFileStore.initializeEmpty(at: location, now: 101))
                    if failure == .committedWrite {
                        let pending = try IntentTransactionMarker.decode(marker)
                        XCTAssertEqual(pending.phase, .pending)
                        XCTAssertTrue(pending.matches(try IntentSnapshotCodec.decode(retained)))
                    }
                    XCTAssertEqual(try bytes(location), retained); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
                }
            }
        }
    }
    func testCaptureIgnoresCancellationDuringBaselineRead() async throws {
        let location = try seed(), fact = try observation(.reading)
        let operation = Task { @MainActor in
            var armed = false, cancelled = false
            let owner = try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(lookupFailure: { point in
                if armed, !cancelled, point == .snapshotOpen {
                    cancelled = true
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                return nil
            }))
            defer { try? owner.close() }
            armed = true
            let result = try self.recorded(owner.recordReceipt(scope: self.scope, request: self.request, key: self.key, observation: fact, now: 101))
            XCTAssertTrue(cancelled); XCTAssertEqual(result.receiptID, self.receiptID)
        }
        try await operation.value
        let reopened = try IntentFileStore.openExisting(at: location)
        XCTAssertEqual(try reopened.readCurrent(scope: scope, request: request)?.receiptID, receiptID)
        try reopened.close()
    }
    func testReceiptRefusesUnacknowledgedBaselineWithoutChangingIt() throws {
        let location = try seed(), owner = try IntentFileStore.openExisting(at: location)
        var changed = try IntentSnapshotCodec.decode(bytes(location)); changed.wallHighWater = 101
        try install(changed, at: location)
        let original = try bytes(location), marker = try bytes(location, "transaction.json")
        assertError(IntentFileStoreError.inconsistent, try owner.recordReceipt(scope: scope, request: request, key: key,
            observation: observation(.ready), now: 102))
        XCTAssertEqual(try bytes(location), original); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        try owner.close()
    }
}
