import Darwin
import Foundation
import XCTest
@testable import GitTokCore

final class WalkthroughIntentPrepareTests: XCTestCase {
    private let scope = try! WalkthroughScope(owner: .account(instance: "example", userID: "user"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
    private let request = try! WalkthroughRequest(RepoAddress("owner/repo"))
    private let key = try! WalkthroughActionKey("0123456789abcdef")
    private func location() throws -> IntentStoreLocation {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("intent-prepare-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return try IntentStoreLocation(trustedLibrary: root, directoryName: "intents")
    }
    private func bytes(_ location: IntentStoreLocation, _ name: String) throws -> Data {
        try Data(contentsOf: location.storeURL.appendingPathComponent(name))
    }
    private func inode(_ location: IntentStoreLocation, _ name: String) throws -> ino_t {
        var info = stat()
        guard lstat(location.storeURL.appendingPathComponent(name).path, &info) == 0 else { throw IntentFileStoreError.unavailable }
        return info.st_ino
    }
    private func assertError<T>(_ expected: IntentFileStoreError, _ action: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) { XCTAssertEqual($0 as? IntentFileStoreError, expected, file: file, line: line) }
    }
    func testPreparePersistsExactKeyReusesMarkerAndSelectsBeforeFactoryOrClockCheck() throws {
        let location = try location(), store = try IntentFileStore.initializeEmpty(at: location, now: 100)
        let markerInode = try inode(location, "transaction.json")
        XCTAssertEqual(try store.prepare(scope: scope, request: request, now: 101, makeKey: { key }).key, key)
        XCTAssertEqual(try inode(location, "transaction.json"), markerInode)
        let snapshotBytes = try bytes(location, "snapshot.json"), markerBytes = try bytes(location, "transaction.json")
        XCTAssertEqual(try IntentSnapshotCodec.decode(snapshotBytes).sequence, 1)
        XCTAssertEqual(try store.prepare(scope: scope, request: request, now: 0, makeKey: { XCTFail("allocated replacement key"); return key }).key, key)
        XCTAssertEqual(try bytes(location, "snapshot.json"), snapshotBytes)
        XCTAssertEqual(try bytes(location, "transaction.json"), markerBytes)
        try store.close()
        let reopened = try IntentFileStore.openExisting(at: location)
        XCTAssertEqual(try reopened.readCurrent(scope: scope, request: request)?.key, key)
        XCTAssertEqual(try reopened.prepare(scope: scope, request: request, now: 0, makeKey: { XCTFail("allocated after reopen"); return key }).key, key)
        try reopened.close()
    }
    func testEveryConfirmationBarrierMustSucceedWithoutRewritingPair() throws {
        let location = try location()
        try IntentFileStore.initializeEmpty(at: location, now: 0).close()
        let snapshot = try bytes(location, "snapshot.json"), marker = try bytes(location, "transaction.json")
        for failure in IntentConfirmationOperation.allCases {
            var reached = false
            assertError(.unavailable, try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(beforeConfirmation: { step in
                if step == failure { reached = true; throw IntentFileStoreError.unavailable }
            })))
            XCTAssertTrue(reached, "\(failure)")
            XCTAssertEqual(try bytes(location, "snapshot.json"), snapshot)
            XCTAssertEqual(try bytes(location, "transaction.json"), marker)
            try IntentFileStore.openExisting(at: location).close()
        }
        var steps: [IntentConfirmationOperation] = []
        try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(beforeConfirmation: { steps.append($0) })).close()
        XCTAssertEqual(steps, IntentConfirmationOperation.allCases)
    }
    func testLostAcknowledgementBlocksOwnerAndReopenConfirmsExactSavedKey() throws {
        let location = try location()
        try IntentFileStore.initializeEmpty(at: location, now: 0).close()
        let store = try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(before: { if $0 == .committedFullSync { throw IntentFileStoreError.unavailable } }))
        assertError(.unavailable, try store.prepare(scope: scope, request: request, now: 1, makeKey: { key }))
        assertError(.blocked, try store.readCurrent(scope: scope, request: request))
        assertError(.blocked, try store.prepare(scope: scope, request: request, now: 2, makeKey: { XCTFail("blocked owner allocated"); return key }))
        try store.close()
        assertError(.unavailable, try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(beforeConfirmation: { if $0 == .markerFullSync { throw IntentFileStoreError.unavailable } })))
        let reopened = try IntentFileStore.openExisting(at: location)
        XCTAssertEqual(try reopened.readCurrent(scope: scope, request: request)?.key, key)
        try reopened.close()
    }

    private func overwrite(_ bytes: Data, at url: URL) throws {
        try bytes.write(to: url)
        var url = url, values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
    private func install(_ snapshot: IntentSnapshot, at location: IntentStoreLocation) throws {
        let encoded = try IntentSnapshotCodec.encode(snapshot), checked = try IntentSnapshotCodec.decode(encoded)
        let marker = IntentTransactionMarker(schema: 1, storeID: checked.storeID, transactionID: UUID().uuidString,
                                             sequence: checked.sequence, checksum: checked.checksum!, phase: .committed)
        try overwrite(encoded, at: location.storeURL.appendingPathComponent("snapshot.json"))
        try overwrite(marker.encoded(), at: location.storeURL.appendingPathComponent("transaction.json"))
    }
    func testExistingTerminalSelectionAtCapacityDoesNotAllocateOrWrite() throws {
        let location = try location(), id = UUID()
        try IntentFileStore.initializeEmpty(at: location, storeID: id, now: 100).close()
        var full = IntentSnapshot(storeID: id, now: 100)
        full.sequence = 128
        full.records = (0..<128).map { index in
            IntentRecord(scope: scope.digest, key: String(format: "%016d", index), owner: "owner", name: index == 0 ? "repo" : "repo\(index)",
                         sequence: UInt64(index + 1), createdAt: 100, replayUntil: 100 + IntentSnapshot.replayWindowMilliseconds)
        }
        full.records[0].phase = .terminal; full.records[0].receiptID = "receipt"; full.records[0].state = .ready
        try install(full, at: location)
        var steps: [IntentFileOperation] = []
        let store = try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(before: { steps.append($0) }))
        let original = try bytes(location, "snapshot.json"), marker = try bytes(location, "transaction.json")
        let selected = try store.prepare(scope: scope, request: request, now: 0, makeKey: { XCTFail("existing allocated at capacity"); return key })
        XCTAssertEqual(selected.key.rawValue, full.records[0].key)
        XCTAssertEqual(selected.phase, .terminal)
        let other = try WalkthroughRequest(RepoAddress("owner/new"))
        XCTAssertThrowsError(try store.prepare(scope: scope, request: other, now: 101, makeKey: { key })) { XCTAssertEqual($0 as? WalkthroughIntentError, .capacity) }
        XCTAssertEqual(try bytes(location, "snapshot.json"), original)
        XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        XCTAssertTrue(steps.isEmpty)
        XCTAssertEqual(try store.readCurrent(scope: scope, request: request)?.key, selected.key)
        try store.close()
    }
    func testPreflightInvalidDuplicateKeyClockAndArithmeticLeaveOwnerUsable() throws {
        for variant in ["invalidKey", "duplicateKey", "clock", "sequence", "deadline"] {
            let location = try location(), id = UUID()
            try IntentFileStore.initializeEmpty(at: location, storeID: id, now: 100).close()
            var fixture = try IntentSnapshot(storeID: id, now: 100).preparing(scope: scope, request: request, key: key, now: 100)
            if variant == "sequence" { fixture.sequence = .max }
            try install(fixture, at: location)
            var steps: [IntentFileOperation] = []
            let store = try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(before: { steps.append($0) }))
            let original = try bytes(location, "snapshot.json"), marker = try bytes(location, "transaction.json")
            let other = try WalkthroughRequest(RepoAddress("owner/new"))
            let now: Int64 = variant == "clock" ? 0 : variant == "deadline" ? .max : 101
            XCTAssertThrowsError(try store.prepare(scope: scope, request: other, now: now, makeKey: {
                try WalkthroughActionKey(variant == "invalidKey" ? "short" : variant == "duplicateKey" ? key.rawValue : "another-valid-key")
            })) { error in
                let expected: WalkthroughIntentError = variant == "invalidKey" ? .invalidIdentity : ["sequence", "deadline"].contains(variant) ? .arithmeticOverflow : .invalidSnapshot
                XCTAssertEqual(error as? WalkthroughIntentError, expected)
            }
            XCTAssertEqual(try bytes(location, "snapshot.json"), original)
            XCTAssertEqual(try bytes(location, "transaction.json"), marker)
            XCTAssertTrue(steps.isEmpty)
            XCTAssertEqual(try store.readCurrent(scope: scope, request: request)?.key, key)
            try store.close()
        }
    }
    func testEveryPrepareMutationFailureBlocksOwnerAndRestartNeverReplacesKey() throws {
        let points = IntentFileOperation.allCases.filter { ![.createMarker, .pendingSupportSync, .pendingLibrarySync].contains($0) }
        for failure in points {
            let location = try location(), initial = try IntentFileStore.initializeEmpty(at: location, now: 0)
            _ = try initial.prepare(scope: scope, request: request, now: 1, makeKey: { key })
            try initial.close()
            var reached = false
            let store = try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(before: { step in
                if step == failure { reached = true; throw IntentFileStoreError.unavailable }
            }))
            let other = try WalkthroughRequest(RepoAddress("owner/new")), newKey = try WalkthroughActionKey("another-valid-key")
            assertError(.unavailable, try store.prepare(scope: scope, request: other, now: 2, makeKey: { newKey }))
            XCTAssertTrue(reached, "\(failure)")
            let marker = try bytes(location, "transaction.json"), snapshot = try bytes(location, "snapshot.json")
            assertError(.blocked, try store.readCurrent(scope: scope, request: request))
            assertError(.blocked, try store.prepare(scope: scope, request: other, now: 3, makeKey: { XCTFail("blocked allocated"); return newKey }))
            XCTAssertEqual(try bytes(location, "transaction.json"), marker)
            XCTAssertEqual(try bytes(location, "snapshot.json"), snapshot)
            try store.close()
            if failure == .committedWrite {
                let pending = try IntentTransactionMarker.decode(marker)
                XCTAssertEqual(pending.phase, .pending)
                XCTAssertTrue(pending.matches(try IntentSnapshotCodec.decode(snapshot)))
            }
            if [.markerPrivacy, .pendingWrite, .committedTruncate, .committedFileSync, .committedDirectorySync, .committedFullSync, .finalValidation].contains(failure) {
                let reopened = try IntentFileStore.openExisting(at: location)
                XCTAssertEqual(try reopened.readCurrent(scope: scope, request: request)?.key, key)
                let expected = [.markerPrivacy, .pendingWrite].contains(failure) ? nil : newKey
                XCTAssertEqual(try reopened.readCurrent(scope: scope, request: other)?.key, expected)
                if let expected {
                    XCTAssertEqual(try reopened.prepare(scope: scope, request: other, now: 0, makeKey: { XCTFail("restart replaced key"); return key }).key, expected)
                }
                try reopened.close()
            } else {
                let expected: IntentFileStoreError = failure == .pendingTruncate ? .invalidEncoding : .pendingRecovery
                assertError(expected, try IntentFileStore.openExisting(at: location))
                assertError(expected, try IntentFileStore.initializeEmpty(at: location, now: 3))
            }
        }
    }
    func testCandidateFactoryCannotChangeBaselineBytesOrIdentity() throws {
        for variant in ["markerBytes", "snapshotPair", "snapshotIdentity"] {
            let location = try location(), store = try IntentFileStore.initializeEmpty(at: location, now: 0)
            let originalSnapshot = try bytes(location, "snapshot.json")
            var alteredMarker: Data?
            XCTAssertThrowsError(try store.prepare(scope: scope, request: request, now: 1, makeKey: {
                switch variant {
                case "markerBytes":
                    let old = try IntentTransactionMarker.decode(bytes(location, "transaction.json"))
                    let changed = IntentTransactionMarker(schema: old.schema, storeID: old.storeID, transactionID: UUID().uuidString, sequence: old.sequence, checksum: old.checksum, phase: old.phase)
                    try overwrite(changed.encoded(), at: location.storeURL.appendingPathComponent("transaction.json"))
                case "snapshotPair":
                    var changed = try IntentSnapshotCodec.decode(originalSnapshot); changed.wallHighWater = 999
                    try install(changed, at: location)
                default:
                    let url = location.storeURL.appendingPathComponent("snapshot.json")
                    try FileManager.default.moveItem(at: url, to: location.trustedLibrary.appendingPathComponent("old-snapshot"))
                    try overwrite(originalSnapshot, at: url)
                    XCTAssertEqual(chmod(url.path, 0o600), 0)
                }
                alteredMarker = try bytes(location, "transaction.json")
                return key
            })) { XCTAssertTrue([IntentFileStoreError.inconsistent, .invalidFiles].contains($0 as? IntentFileStoreError ?? .unavailable)) }
            XCTAssertEqual(try bytes(location, "transaction.json"), alteredMarker)
            XCTAssertFalse(FileManager.default.fileExists(atPath: location.storeURL.appendingPathComponent("snapshot.pending").path))
            try store.close()
        }
    }
    func testDifferentScopeCreatesDistinctActionWithoutChangingOriginalIdentity() throws {
        let location = try location(), store = try IntentFileStore.initializeEmpty(at: location, now: 0)
        _ = try store.prepare(scope: scope, request: request, now: 1, makeKey: { key })
        let first = try IntentSnapshotCodec.decode(bytes(location, "snapshot.json"))
        let other = try WalkthroughScope(owner: .account(instance: "example", userID: "other"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
        let secondKey = try WalkthroughActionKey("another-valid-key")
        _ = try store.prepare(scope: other, request: request, now: 2, makeKey: { secondKey })
        let second = try IntentSnapshotCodec.decode(bytes(location, "snapshot.json"))
        XCTAssertEqual(second.storeID, first.storeID)
        XCTAssertEqual(second.sequence, 2); XCTAssertEqual(second.wallHighWater, 2)
        XCTAssertEqual(try IntentEncoding.encode(second.records[0]), try IntentEncoding.encode(first.records[0]))
        XCTAssertEqual(try store.readCurrent(scope: scope, request: request)?.key, key)
        XCTAssertEqual(try store.readCurrent(scope: other, request: request)?.key, secondKey)
        try store.close()
    }
    func testPublishedSnapshotIdentityCannotChangeBeforeAcknowledgement() throws {
        let location = try location()
        try IntentFileStore.initializeEmpty(at: location, now: 0).close()
        let store = try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(before: { step in
            if step == .committedWrite {
                let url = location.storeURL.appendingPathComponent("snapshot.json"), contents = try self.bytes(location, "snapshot.json")
                try FileManager.default.moveItem(at: url, to: location.trustedLibrary.appendingPathComponent("unexpected-replaced"))
                try self.overwrite(contents, at: url)
                XCTAssertEqual(chmod(url.path, 0o600), 0)
            }
        }))
        assertError(.inconsistent, try store.prepare(scope: scope, request: request, now: 1, makeKey: { key }))
        assertError(.blocked, try store.readCurrent(scope: scope, request: request))
        try store.close()
    }

    @MainActor
    func testCancellationBeforeMutationAndAfterWriteReportsActualOutcome() async throws {
        for timing in ["before", "after", "afterWithIOFailure"] {
            let location = try location()
            try IntentFileStore.initializeEmpty(at: location, now: 0).close()
            let original = try bytes(location, "snapshot.json"), marker = try bytes(location, "transaction.json")
            let operation = Task { @MainActor in
                var steps: [IntentFileOperation] = []
                let store = try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(before: { step in
                    steps.append(step)
                    if step == .pendingTruncate, timing != "before" {
                        withUnsafeCurrentTask { task in XCTAssertNotNil(task); task?.cancel() }
                        if timing == "afterWithIOFailure" { throw IntentFileStoreError.unavailable }
                    }
                }))
                defer { try? store.close() }
                do {
                    let selected = try store.prepare(scope: self.scope, request: self.request, now: 1, makeKey: {
                        if timing == "before" { withUnsafeCurrentTask { task in XCTAssertNotNil(task); task?.cancel() } }
                        return self.key
                    })
                    XCTAssertEqual(timing, "after")
                    XCTAssertEqual(selected.key, self.key)
                    XCTAssertEqual(try store.readCurrent(scope: self.scope, request: self.request)?.key, self.key)
                } catch {
                    if timing == "before" {
                        XCTAssertTrue(error is CancellationError)
                        XCTAssertTrue(steps.isEmpty)
                        XCTAssertNil(try store.readCurrent(scope: self.scope, request: self.request))
                    } else {
                        XCTAssertEqual(timing, "afterWithIOFailure")
                        XCTAssertEqual(error as? IntentFileStoreError, .unavailable)
                        self.assertError(.blocked, try store.readCurrent(scope: self.scope, request: self.request))
                    }
                }
            }
            try await operation.value
            if timing == "before" {
                XCTAssertEqual(try bytes(location, "snapshot.json"), original)
                XCTAssertEqual(try bytes(location, "transaction.json"), marker)
            } else if timing == "after" {
                let reopened = try IntentFileStore.openExisting(at: location)
                XCTAssertEqual(try reopened.readCurrent(scope: scope, request: request)?.key, key)
                try reopened.close()
            } else {
                XCTAssertThrowsError(try IntentFileStore.openExisting(at: location))
            }
        }
    }

    func testOwnerNeverAdoptsUnconfirmedPairAndConfirmationRejectsReplacement() throws {
        let location = try location(), store = try IntentFileStore.initializeEmpty(at: location, now: 0)
        var changed = try IntentSnapshotCodec.decode(bytes(location, "snapshot.json"))
        changed.wallHighWater = 1
        try install(changed, at: location)
        assertError(.inconsistent, try store.readCurrent(scope: scope, request: request))
        assertError(.inconsistent, try store.prepare(scope: scope, request: request, now: 2, makeKey: { XCTFail("unconfirmed baseline allocated"); return key }))
        try store.close()
        assertError(.inconsistent, try IntentFileStore.openExisting(at: location, hooks: IntentFileHooks(beforeConfirmation: { step in
            if step == .finalValidation {
                let url = location.storeURL.appendingPathComponent("snapshot.json"), contents = try self.bytes(location, "snapshot.json")
                try FileManager.default.moveItem(at: url, to: location.trustedLibrary.appendingPathComponent("old-confirmed"))
                try self.overwrite(contents, at: url)
                XCTAssertEqual(chmod(url.path, 0o600), 0)
            }
        })))
        // A new owner can confirm this matching pair; the refused owner never escaped.
        try IntentFileStore.openExisting(at: location).close()
    }

    @MainActor
    func testInitializationCancellationAfterMarkerCreationCompletesOrReportsIOFailure() async throws {
        for failWrite in [false, true] {
            let location = try location()
            let operation = Task { @MainActor in
                var cancelledAfterCreation = false, reachedWrite = false
                let hooks = IntentFileHooks(before: { step in
                    if step == .pendingWrite {
                        reachedWrite = true
                        if failWrite { throw IntentFileStoreError.unavailable }
                    }
                }, lookupFailure: { point in
                    if point == .markerStat, !cancelledAfterCreation {
                        XCTAssertTrue(FileManager.default.fileExists(atPath: location.storeURL.appendingPathComponent("transaction.json").path))
                        cancelledAfterCreation = true
                        withUnsafeCurrentTask { task in XCTAssertNotNil(task); task?.cancel() }
                    }
                    return nil
                })
                do {
                    let owner = try IntentFileStore.initializeEmpty(at: location, now: 0, hooks: hooks)
                    XCTAssertFalse(failWrite, "I/O failure must not return an owner")
                    XCTAssertNil(try owner.readCurrent(scope: self.scope, request: self.request))
                    try owner.close()
                } catch {
                    XCTAssertTrue(failWrite, "Cancellation after marker creation must finish initialization: \(error)")
                    XCTAssertEqual(error as? IntentFileStoreError, .unavailable)
                }
                XCTAssertTrue(cancelledAfterCreation)
                XCTAssertTrue(reachedWrite)
            }
            await operation.value
            if failWrite {
                // The actual write error retains artifacts, releases the lock and returns no owner.
                XCTAssertTrue(FileManager.default.fileExists(atPath: location.storeURL.appendingPathComponent("transaction.json").path))
                assertError(.invalidEncoding, try IntentFileStore.openExisting(at: location))
            } else {
                let reopened = try IntentFileStore.openExisting(at: location)
                XCTAssertNil(try reopened.readCurrent(scope: scope, request: request))
                try reopened.close()
            }
        }
    }
}
