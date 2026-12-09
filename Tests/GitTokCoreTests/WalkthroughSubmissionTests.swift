import Foundation
import XCTest
@testable import GitTokCore

@MainActor
final class WalkthroughSubmissionTests: XCTestCase {
    private let scope = try! WalkthroughScope(owner: .account(instance: "example", userID: "user"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
    private let request = try! WalkthroughRequest(RepoAddress("owner/repo"))
    private let key = try! WalkthroughActionKey("0123456789abcdef")
    private func location() throws -> IntentStoreLocation {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("intent-submission-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return try IntentStoreLocation(trustedLibrary: root, directoryName: "intents")
    }
    private func bytes(_ location: IntentStoreLocation, _ name: String = "snapshot.json") throws -> Data {
        try Data(contentsOf: location.storeURL.appendingPathComponent(name))
    }
    private func fixture() throws -> IntentSnapshot {
        try IntentSnapshot(storeID: UUID(), now: 100).preparing(scope: scope, request: request, key: key, now: 100)
    }
    private func seed() throws -> IntentStoreLocation {
        let location = try location(), store = try IntentFileStore.initializeEmpty(at: location, now: 100)
        _ = try store.prepare(scope: scope, request: request, now: 100, makeKey: { key })
        try store.close()
        return location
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
    private func assertError<T, E: Error & Equatable>(_ expected: E, _ action: @autoclosure () throws -> T,
                                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) { XCTAssertEqual($0 as? E, expected, file: file, line: line) }
    }
    private func refusalHighWater(_ status: WalkthroughSubmissionStatus) -> Int64? {
        switch status {
        case let .expired(watermark), let .clockRollback(watermark): watermark
        case .recorded: nil
        }
    }
    func testActorRefusalsReturnAcknowledgedHighWaterIncludingExpiredNoOpAfterReopen() async throws {
        let location = try seed(), original = try bytes(location), marker = try bytes(location, "transaction.json")
        let rollback = try await WalkthroughActions.openExisting(at: location, clock: { 99 })
        let refused = try await rollback.prepareSubmission(scope: scope, request: request, key: key)
        XCTAssertEqual(refusalHighWater(refused), 100)
        XCTAssertEqual(try bytes(location), original); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        try await rollback.close()

        let observed = try IntentSnapshotCodec.decode(original).records[0].replayUntil + 7
        let expiring = try await WalkthroughActions.openExisting(at: location, clock: { observed })
        let expired = try await expiring.prepareSubmission(scope: scope, request: request, key: key)
        XCTAssertEqual(refusalHighWater(expired), observed)
        let acknowledged = try bytes(location), committed = try bytes(location, "transaction.json")
        XCTAssertEqual(try IntentSnapshotCodec.decode(acknowledged).wallHighWater, observed)
        try await expiring.close()

        let reopened = try await WalkthroughActions.openExisting(at: location, clock: { 99 }, beforeFileOperation: { _ in XCTFail("expired no-op mutated") })
        let stillExpired = try await reopened.prepareSubmission(scope: scope, request: request, key: key)
        XCTAssertEqual(refusalHighWater(stillExpired), observed)
        XCTAssertEqual(try bytes(location), acknowledged); XCTAssertEqual(try bytes(location, "transaction.json"), committed)
        try await reopened.close()
    }
    func testActorFailedExpiryBarriersReturnNoAcknowledgement() async throws {
        for failure in [IntentFileOperation.pendingFileSync, .committedFullSync] {
            let location = try seed(), old = try IntentSnapshotCodec.decode(bytes(location)), observed = old.records[0].replayUntil + 7
            let owner = try await WalkthroughActions.openExisting(at: location, clock: { observed }, beforeFileOperation: { point in
                if point == failure { throw IntentFileStoreError.unavailable }
            })
            var acknowledgement: WalkthroughSubmissionStatus?
            do { acknowledgement = try await owner.prepareSubmission(scope: scope, request: request, key: key); XCTFail("failed durability acknowledged") }
            catch { XCTAssertEqual(error as? IntentFileStoreError, .unavailable) }
            XCTAssertNil(acknowledgement)
            do { _ = try await owner.readCurrent(scope: scope, request: request); XCTFail("uncertain owner remained usable") }
            catch { XCTAssertEqual(error as? IntentFileStoreError, .blocked) }
            try await owner.close()
            if failure == .pendingFileSync {
                assertError(IntentFileStoreError.pendingRecovery, try IntentFileStore.openExisting(at: location))
            } else {
                let reopened = try await WalkthroughActions.openExisting(at: location, clock: { 99 })
                let acknowledged = try await reopened.prepareSubmission(scope: scope, request: request, key: key)
                XCTAssertEqual(refusalHighWater(acknowledged), observed)
                try await reopened.close()
            }
        }
    }
    func testActorExpiryFinalValidationCancellationKeepsAcknowledgedWatermark() async throws {
        let location = try seed(), observed = try IntentSnapshotCodec.decode(bytes(location)).records[0].replayUntil + 7
        let owner = try await WalkthroughActions.openExisting(at: location, clock: { observed }, beforeFileOperation: { point in
            if point == .finalValidation { withUnsafeCurrentTask { $0?.cancel() } }
        })
        let scope = scope, request = request, key = key
        let task = Task {
            let acknowledged = try await owner.prepareSubmission(scope: scope, request: request, key: key)
            XCTAssertTrue(Task.isCancelled)
            return acknowledged
        }
        let result = try await task.value
        XCTAssertEqual(refusalHighWater(result), observed)
        XCTAssertEqual(try IntentSnapshotCodec.decode(bytes(location)).wallHighWater, observed)
        try await owner.close()
    }
    func testHighWaterStatusDoesNotChangeCanonicalExpirySnapshot() throws {
        let original = try IntentSnapshot(storeID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, now: 100)
            .preparing(scope: scope, request: request, key: key, now: 100)
        let transition = try original.preparingSubmission(scope: scope, request: request, key: key, now: original.records[0].replayUntil + 7)
        let encoded = try IntentSnapshotCodec.encode(XCTUnwrap(transition.candidate))
        // Exact bytes captured from the pre-change reducer, including its checksum.
        let originalBytes = Data(#"{"checksum":"d6a14b5fe6d6d464be0759b22cf4ffbcaa2121cb871e15575b882dea844bbe43","records":[{"createdAt":100,"current":true,"githubID":null,"key":"0123456789abcdef","name":"repo","owner":"owner","phase":"prepared","reasonCode":null,"receiptID":null,"replayUntil":604800100,"requestVersion":1,"scope":"6f5dc74c4856246a3aac90492641343f53dcdf3c401fb5373643c8565da42734","sequence":1,"serverRetryUntil":null,"state":null}],"schema":1,"sequence":2,"storeID":"00000000-0000-0000-0000-000000000001","wallHighWater":604800107}"#.utf8)
        XCTAssertEqual(encoded, originalBytes)
        XCTAssertEqual(try IntentSnapshotCodec.encode(IntentSnapshotCodec.decode(encoded)), encoded)
    }
    func testPureTransitionPreservesAdmissionIdentityAndOtherRows() throws {
        let otherRequest = try WalkthroughRequest(RepoAddress("owner/other")), otherKey = try WalkthroughActionKey("another-valid-key")
        let original = try fixture().preparing(scope: scope, request: otherRequest, key: otherKey, now: 101)
        let transition = try original.preparingSubmission(scope: scope, request: request, key: key, now: 102)
        let candidate = try XCTUnwrap(transition.candidate)
        XCTAssertEqual(candidate.storeID, original.storeID)
        XCTAssertEqual(candidate.sequence, original.sequence + 1); XCTAssertEqual(candidate.wallHighWater, 102)
        XCTAssertEqual(candidate.records[0].phase, .possiblySubmitted)
        var preserved = candidate.records[0]; preserved.phase = original.records[0].phase
        XCTAssertEqual(try IntentEncoding.encode(preserved), try IntentEncoding.encode(original.records[0]))
        XCTAssertEqual(try IntentEncoding.encode(candidate.records[1]), try IntentEncoding.encode(original.records[1]))
        XCTAssertEqual(transition.status, .recorded(.init(scope: scope, request: request, key: key, phase: .possiblySubmitted, replayUntil: original.records[0].replayUntil, wallHighWater: 102)))
        let sameTime = try candidate.preparingSubmission(scope: scope, request: request, key: key, now: 102)
        XCTAssertNil(sameTime.candidate); XCTAssertEqual(sameTime.status, transition.status)
        let rollback = try candidate.preparingSubmission(scope: scope, request: request, key: key, now: 101)
        XCTAssertNil(rollback.candidate); XCTAssertEqual(rollback.status, .clockRollback(wallHighWater: 102))
    }
    func testExpiredObservationIsDurableAndCannotReviveAfterRollbackAndReopen() throws {
        let location = try seed(), original = try IntentSnapshotCodec.decode(bytes(location)), deadline = original.records[0].replayUntil
        let owner = try IntentFileStore.openExisting(at: location)
        XCTAssertEqual(try owner.prepareSubmission(scope: scope, request: request, key: key, now: deadline), .expired(wallHighWater: deadline))
        let expiredBytes = try bytes(location), expired = try IntentSnapshotCodec.decode(expiredBytes)
        XCTAssertEqual(expired.wallHighWater, deadline); XCTAssertEqual(expired.sequence, original.sequence + 1)
        XCTAssertEqual(try IntentEncoding.encode(expired.records), try IntentEncoding.encode(original.records))
        XCTAssertEqual(try owner.prepareSubmission(scope: scope, request: request, key: key, now: 100), .expired(wallHighWater: deadline))
        XCTAssertEqual(try bytes(location), expiredBytes)
        try owner.close()
        let reopened = try IntentFileStore.openExisting(at: location)
        XCTAssertEqual(try reopened.prepareSubmission(scope: scope, request: request, key: key, now: 99), .expired(wallHighWater: deadline))
        XCTAssertEqual(try bytes(location), expiredBytes)
        XCTAssertEqual(try reopened.readCurrent(scope: scope, request: request)?.key, key)
        try reopened.close()
    }
    func testMaximumSequenceRefusesEveryStatusIncludingNoOpsWithoutChangingBytes() throws {
        for disposition in ["recorded", "expired", "rollback"] {
            let location = try seed()
            var fullSequence = try IntentSnapshotCodec.decode(bytes(location))
            fullSequence.sequence = .max; fullSequence.records[0].phase = .possiblySubmitted
            if disposition == "expired" { fullSequence.wallHighWater = fullSequence.records[0].replayUntil }
            try install(fullSequence, at: location)
            let owner = try IntentFileStore.openExisting(at: location), original = try bytes(location), marker = try bytes(location, "transaction.json")
            let now: Int64 = disposition == "rollback" ? 99 : fullSequence.wallHighWater
            assertError(WalkthroughIntentError.arithmeticOverflow, try owner.prepareSubmission(scope: scope, request: request, key: key, now: now))
            XCTAssertEqual(try bytes(location), original); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
            XCTAssertEqual(try owner.readCurrent(scope: scope, request: request)?.key, key)
            XCTAssertEqual(try owner.prepare(scope: scope, request: request, now: 0, makeKey: { XCTFail("allocated replacement"); return key }).key, key)
            try owner.close()
        }
    }

    func testBindingAndReceiptOrTerminalRefusalNeverMutate() throws {
        for variant in ["scope", "request", "key", "missing", "noncurrent", "receipt", "terminal"] {
            let location = try seed()
            var snapshot = try IntentSnapshotCodec.decode(bytes(location))
            if variant == "missing" { snapshot.records = []; snapshot.sequence = 0 }
            if ["noncurrent", "receipt", "terminal"].contains(variant) {
                snapshot.records[0].receiptID = "receipt"
                snapshot.records[0].phase = variant == "receipt" ? .receipt : .terminal
                snapshot.records[0].state = variant == "receipt" ? .queued : .failed
            }
            if variant == "noncurrent" {
                snapshot.records[0].current = false
                snapshot.sequence = 2
                snapshot.records.append(IntentRecord(scope: scope.digest, key: "another-valid-key", owner: request.owner, name: request.name,
                                                     sequence: 2, createdAt: 100, replayUntil: snapshot.records[0].replayUntil))
            }
            try install(snapshot, at: location)
            let owner = try IntentFileStore.openExisting(at: location), original = try bytes(location), marker = try bytes(location, "transaction.json")
            let givenScope = variant == "scope" ? try WalkthroughScope(owner: .account(instance: "example", userID: "other"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r") : scope
            let givenRequest = variant == "request" ? try WalkthroughRequest(RepoAddress("owner/other")) : request
            let givenKey = variant == "key" ? try WalkthroughActionKey("another-valid-key") : key
            let expected: WalkthroughSubmissionError = ["receipt", "terminal"].contains(variant) ? .invalidPhase : .invalidBinding
            assertError(expected, try owner.prepareSubmission(scope: givenScope, request: givenRequest, key: givenKey, now: 101))
            XCTAssertEqual(try bytes(location), original); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
            try owner.close()
        }
    }
    func testFullCapacityTransitionAndExpiryPreserveEveryReservedRow() throws {
        let location = try seed()
        var full = try IntentSnapshotCodec.decode(bytes(location))
        full.sequence = 128
        let deadline = 100 + IntentSnapshot.replayWindowMilliseconds
        full.records = (0..<128).map { index -> IntentRecord in
            let rowKey = index == 0 ? key.rawValue : String(format: "%016d", index)
            let name = index == 0 ? request.name : "repo\(index)"
            return IntentRecord(scope: scope.digest, key: rowKey, owner: request.owner, name: name,
                                sequence: UInt64(index + 1), createdAt: 100, replayUntil: deadline)
        }
        try install(full, at: location)
        let owner = try IntentFileStore.openExisting(at: location)
        guard case .recorded = try owner.prepareSubmission(scope: scope, request: request, key: key, now: 101) else { return XCTFail("not recorded") }
        let submitted = try IntentSnapshotCodec.decode(bytes(location))
        XCTAssertEqual(submitted.records.count, 128); XCTAssertEqual(submitted.sequence, 129)
        var restored = submitted.records; restored[0].phase = .prepared
        XCTAssertEqual(try IntentEncoding.encode(restored), try IntentEncoding.encode(full.records))
        XCTAssertEqual(try owner.prepareSubmission(scope: scope, request: request, key: key, now: .max), .expired(wallHighWater: .max))
        let expired = try IntentSnapshotCodec.decode(bytes(location))
        XCTAssertEqual(expired.wallHighWater, .max); XCTAssertEqual(expired.sequence, 130)
        XCTAssertEqual(try IntentEncoding.encode(expired.records), try IntentEncoding.encode(submitted.records))
        XCTAssertLessThanOrEqual(try IntentSnapshotCodec.reservation(for: expired).reservedTotal, IntentSnapshotCodec.maximumBytes)
        try owner.close()
    }
    func testOtherScopeHighWaterCanExpireButNeverExtendOriginalDeadline() throws {
        let location = try seed(), initial = try IntentSnapshotCodec.decode(bytes(location)), deadline = initial.records[0].replayUntil
        let other = try WalkthroughScope(owner: .account(instance: "example", userID: "other"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
        let otherKey = try WalkthroughActionKey("another-valid-key")
        let both = try initial.preparing(scope: other, request: request, key: otherKey, now: deadline - 10)
        try install(both, at: location)
        let owner = try IntentFileStore.openExisting(at: location)
        guard case .recorded = try owner.prepareSubmission(scope: other, request: request, key: otherKey, now: deadline + 1) else { return XCTFail("other scope not recorded") }
        let watermarkBytes = try bytes(location), marker = try bytes(location, "transaction.json")
        XCTAssertEqual(try owner.prepareSubmission(scope: scope, request: request, key: key, now: 100), .expired(wallHighWater: deadline + 1))
        XCTAssertEqual(try bytes(location), watermarkBytes); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        XCTAssertEqual(try IntentEncoding.encode(IntentSnapshotCodec.decode(watermarkBytes).records[0]), try IntentEncoding.encode(initial.records[0]))
        try owner.close()
    }
    func testReplayNoOpRollbackAndAdvancingTimeUseOnlyNecessaryCommits() throws {
        let location = try seed(), owner = try IntentFileStore.openExisting(at: location)
        let first = try owner.prepareSubmission(scope: scope, request: request, key: key, now: 101)
        let original = try bytes(location), marker = try bytes(location, "transaction.json")
        XCTAssertEqual(try owner.prepareSubmission(scope: scope, request: request, key: key, now: 101), first)
        XCTAssertEqual(try owner.prepareSubmission(scope: scope, request: request, key: key, now: 100), .clockRollback(wallHighWater: 101))
        XCTAssertEqual(try bytes(location), original); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        guard case let .recorded(replay) = try owner.prepareSubmission(scope: scope, request: request, key: key, now: 102) else { return XCTFail("not recorded") }
        let later = try IntentSnapshotCodec.decode(bytes(location)), earlier = try IntentSnapshotCodec.decode(original)
        XCTAssertEqual(replay.key, key); XCTAssertEqual(replay.wallHighWater, 102)
        XCTAssertEqual(later.sequence, earlier.sequence + 1)
        XCTAssertEqual(try IntentEncoding.encode(later.records), try IntentEncoding.encode(earlier.records))
        try owner.close()
    }
    func testEveryPhaseAndExpiryCommitFaultReturnsNoStatusAndRetainsIdentityOrRefusal() throws {
        let points = IntentFileOperation.allCases.filter { ![.createMarker, .pendingSupportSync, .pendingLibrarySync].contains($0) }
        for expiry in [false, true] {
            for failure in points {
                let location = try seed(), old = try IntentSnapshotCodec.decode(bytes(location))
                let now: Int64 = expiry ? old.records[0].replayUntil : 101
                var reached = false
                let owner = try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(before: { step in
                    if step == failure { reached = true; throw IntentFileStoreError.unavailable }
                }))
                assertError(IntentFileStoreError.unavailable, try owner.prepareSubmission(scope: scope, request: request, key: key, now: now))
                XCTAssertTrue(reached, "\(expiry):\(failure)")
                let retained = try bytes(location), markerBytes = try bytes(location, "transaction.json")
                assertError(IntentFileStoreError.blocked, try owner.prepareSubmission(scope: scope, request: request, key: key, now: 100))
                assertError(IntentFileStoreError.blocked, try owner.readCurrent(scope: scope, request: request))
                assertError(IntentFileStoreError.blocked, try owner.prepare(scope: scope, request: request, now: 100, makeKey: { XCTFail("replacement factory"); return key }))
                XCTAssertEqual(try bytes(location), retained); XCTAssertEqual(try bytes(location, "transaction.json"), markerBytes)
                try owner.close()
                let preMarker = [.markerPrivacy, .pendingWrite].contains(failure)
                let committed = [.committedTruncate, .committedFileSync, .committedDirectorySync, .committedFullSync, .finalValidation].contains(failure)
                if preMarker || committed {
                    let reopened = try IntentFileStore.openExisting(at: location)
                    XCTAssertEqual(try reopened.readCurrent(scope: scope, request: request)?.key, key)
                    if preMarker {
                        // Failed observations were not persisted. Reopen retains only the old baseline.
                        XCTAssertEqual(try IntentSnapshotCodec.decode(retained).wallHighWater, old.wallHighWater)
                        guard case let .recorded(saved) = try reopened.prepareSubmission(scope: scope, request: request, key: key, now: 100) else { return XCTFail("old baseline cannot record original key") }
                        XCTAssertEqual(saved.key, key)
                    } else if expiry {
                        XCTAssertEqual(try reopened.prepareSubmission(scope: scope, request: request, key: key, now: 99), .expired(wallHighWater: now))
                    } else {
                        guard case let .recorded(saved) = try reopened.prepareSubmission(scope: scope, request: request, key: key, now: now) else { return XCTFail("lost ack key not recorded") }
                        XCTAssertEqual(saved.key, key)
                    }
                    try reopened.close()
                } else {
                    let expected: IntentFileStoreError = failure == .pendingTruncate ? .invalidEncoding : .pendingRecovery
                    assertError(expected, try IntentFileStore.openExisting(at: location))
                    assertError(expected, try IntentFileStore.initializeEmpty(at: location, now: 100))
                    if failure == .committedWrite {
                        let pending = try IntentTransactionMarker.decode(markerBytes)
                        XCTAssertTrue(pending.matches(try IntentSnapshotCodec.decode(retained)))
                        XCTAssertEqual(pending.phase, .pending)
                    }
                    XCTAssertEqual(try bytes(location), retained); XCTAssertEqual(try bytes(location, "transaction.json"), markerBytes)
                }
            }
        }
    }
    func testSubmissionCannotAdoptChangedUnacknowledgedBaseline() throws {
        let location = try seed(), owner = try IntentFileStore.openExisting(at: location)
        var changed = try IntentSnapshotCodec.decode(bytes(location)); changed.wallHighWater = 101
        try install(changed, at: location)
        let original = try bytes(location), marker = try bytes(location, "transaction.json")
        assertError(IntentFileStoreError.inconsistent, try owner.prepareSubmission(scope: scope, request: request, key: key, now: 102))
        XCTAssertEqual(try bytes(location), original); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        try owner.close()
    }
    func testActorCancellationForPhaseAndExpiryCommitsPreservesActualOutcomeAndNeverAllocates() async throws {
        for expiry in [false, true] {
            for timing in ["entry", "clock", "after", "io"] {
                let location = try seed(), old = try bytes(location), marker = try bytes(location, "transaction.json")
                let now: Int64 = expiry ? try IntentSnapshotCodec.decode(old).records[0].replayUntil : 101
                let owner = try await WalkthroughActions.openExisting(at: location, clock: {
                    if timing == "entry" { XCTFail("clock ran despite entry cancellation") }
                    if timing == "clock" { withUnsafeCurrentTask { $0?.cancel() } }
                    return now
                }, makeKey: { XCTFail("submission generated key"); throw IntentFileStoreError.unavailable }, beforeFileOperation: { step in
                    if step == .pendingTruncate, ["after", "io"].contains(timing) {
                        withUnsafeCurrentTask { $0?.cancel() }
                        if timing == "io" { throw IntentFileStoreError.unavailable }
                    }
                })
                let scope = scope, request = request, key = key
                let operation = Task { @MainActor in
                    if timing == "entry" { withUnsafeCurrentTask { $0?.cancel() } }
                    return try await owner.prepareSubmission(scope: scope, request: request, key: key)
                }
                switch await operation.result {
                case let .success(status):
                    XCTAssertEqual(timing, "after")
                    if expiry { XCTAssertEqual(status, .expired(wallHighWater: now)) }
                    else if case let .recorded(saved) = status { XCTAssertEqual(saved.key, key) }
                    else { XCTFail("missing recorded status") }
                case let .failure(error):
                    if timing == "io" { XCTAssertEqual(error as? IntentFileStoreError, .unavailable) }
                    else { XCTAssertTrue(["entry", "clock"].contains(timing)); XCTAssertTrue(error is CancellationError) }
                }
                if ["entry", "clock"].contains(timing) {
                    XCTAssertEqual(try bytes(location), old); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
                    let readable = try await owner.readCurrent(scope: scope, request: request)
                    XCTAssertEqual(readable?.phase, .prepared)
                } else if timing == "io" {
                    do { _ = try await owner.prepareSubmission(scope: scope, request: request, key: key); XCTFail("blocked owner reused") }
                    catch { XCTAssertEqual(error as? IntentFileStoreError, .blocked) }
                }
                try await owner.close()
                if timing == "after" {
                    let reopened = try IntentFileStore.openExisting(at: location)
                    let status = try reopened.prepareSubmission(scope: scope, request: request, key: key, now: expiry ? 99 : now)
                    if expiry { XCTAssertEqual(status, .expired(wallHighWater: now)) }
                    else if case let .recorded(saved) = status { XCTAssertEqual(saved.key, key) }
                    else { XCTFail("saved status lost") }
                    try reopened.close()
                } else if timing == "io" { XCTAssertThrowsError(try IntentFileStore.openExisting(at: location)) }
            }
        }
    }

    func testCancellationDuringBaselineReadPreventsBothKindsOfMutation() async throws {
        for expiry in [false, true] {
            let location = try seed(), old = try bytes(location), marker = try bytes(location, "transaction.json")
            let now: Int64 = expiry ? try IntentSnapshotCodec.decode(old).records[0].replayUntil : 101
            let operation = Task { @MainActor in
                var armed = false, cancelled = false, writes = 0
                let owner = try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(before: { _ in writes += 1 }, lookupFailure: { point in
                    if armed, !cancelled, point == .snapshotOpen {
                        cancelled = true
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                    return nil
                }))
                defer { try? owner.close() }
                armed = true
                do { _ = try owner.prepareSubmission(scope: self.scope, request: self.request, key: self.key, now: now); XCTFail("cancelled candidate committed") }
                catch { XCTAssertTrue(error is CancellationError) }
                XCTAssertTrue(cancelled); XCTAssertEqual(writes, 0)
                XCTAssertEqual(try owner.readCurrent(scope: self.scope, request: self.request)?.phase, .prepared)
            }
            try await operation.value
            XCTAssertEqual(try bytes(location), old); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        }
    }
}
