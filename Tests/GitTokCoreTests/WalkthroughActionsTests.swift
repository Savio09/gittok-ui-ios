import Foundation
import XCTest
@testable import GitTokCore

/// Test-only shared fixtures: every mutable member is protected by the lock.
private final class ActionFixtures: @unchecked Sendable {
    private let lock = NSLock()
    private var clocks = 0, keys = 0, failing = false
    var clockCount: Int { lock.withLock { clocks } }
    var keyCount: Int { lock.withLock { keys } }
    func fail(_ value: Bool) { lock.withLock { failing = value } }
    func clock() throws -> Int64 {
        try lock.withLock { clocks += 1; if failing { throw IntentFileStoreError.unavailable }; return 100 }
    }
    func key() throws -> WalkthroughActionKey {
        try lock.withLock {
            keys += 1
            if failing { throw IntentFileStoreError.unavailable }
            return try WalkthroughActionKey(String(format: "%016d", keys))
        }
    }
}

/// Test-only gate. The actor's synchronous factory waits; the test resumes it from another executor.
private final class ActionGate: @unchecked Sendable {
    private let lock = NSLock(), release = DispatchSemaphore(value: 0)
    private var entered = false
    func stop() throws {
        lock.withLock { entered = true }
        guard release.wait(timeout: .now() + 5) == .success else { throw IntentFileStoreError.unavailable }
    }
    func waitUntilEntered() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !lock.withLock({ entered }) {
            guard ContinuousClock.now < deadline else { throw IntentFileStoreError.unavailable }
            await Task.yield()
        }
    }
    func resume() { release.signal() }
}

@MainActor
final class WalkthroughActionsTests: XCTestCase {
    private let scope = try! WalkthroughScope(owner: .account(instance: "example", userID: "user"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
    private let request = try! WalkthroughRequest(RepoAddress("owner/repo"))
    private func location() throws -> IntentStoreLocation {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("intent-actor-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return try IntentStoreLocation(trustedLibrary: root, directoryName: "intents")
    }
    private func bytes(_ location: IntentStoreLocation, _ name: String = "snapshot.json") throws -> Data {
        try Data(contentsOf: location.storeURL.appendingPathComponent(name))
    }
    func testConcurrentSameRequestAdmitsOneKeyAndOneSequenceThenReopens() async throws {
        let location = try location(), fixtures = ActionFixtures()
        let owner = try await WalkthroughActions.initializeEmpty(at: location, clock: { try fixtures.clock() }, makeKey: { try fixtures.key() })
        let scope = scope, request = request
        let results = await withTaskGroup(of: StoredWalkthroughIntent?.self) { group in
            for _ in 0..<24 { group.addTask { try? await owner.prepare(scope: scope, request: request) } }
            var results: [StoredWalkthroughIntent] = []
            for await result in group { if let result { results.append(result) } }
            return results
        }
        XCTAssertEqual(results.count, 24)
        XCTAssertEqual(Set(results.map(\.key)).count, 1)
        XCTAssertEqual(fixtures.keyCount, 1)
        XCTAssertEqual(fixtures.clockCount, 2) // Empty initialization plus the single new action.
        let snapshot = try IntentSnapshotCodec.decode(bytes(location))
        XCTAssertEqual(snapshot.records.count, 1); XCTAssertEqual(snapshot.sequence, 1)
        try await owner.close()
        fixtures.fail(true)
        let reopened = try await WalkthroughActions.openExisting(at: location, clock: { try fixtures.clock() }, makeKey: { try fixtures.key() })
        let selected = try await reopened.readCurrent(scope: scope, request: request)
        XCTAssertEqual(selected?.key.rawValue, "0000000000000001")
        try await reopened.close()
    }
    func testExistingSelectionAndReadsNeverConsultThrowingFactoriesOrWrite() async throws {
        let location = try location(), fixtures = ActionFixtures()
        let owner = try await WalkthroughActions.initializeEmpty(at: location, clock: { try fixtures.clock() }, makeKey: { try fixtures.key() })
        let first = try await owner.prepare(scope: scope, request: request)
        let snapshot = try bytes(location), marker = try bytes(location, "transaction.json")
        fixtures.fail(true)
        let selected = try await owner.prepare(scope: scope, request: request)
        let read = try await owner.readCurrent(scope: scope, request: request)
        XCTAssertEqual(selected.key, first.key); XCTAssertEqual(read?.key, first.key)
        XCTAssertEqual(fixtures.clockCount, 2); XCTAssertEqual(fixtures.keyCount, 1)
        XCTAssertEqual(try bytes(location), snapshot); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        try await owner.close()
        let reopened = try await WalkthroughActions.openExisting(at: location, clock: { try fixtures.clock() }, makeKey: { try fixtures.key() })
        let again = try await reopened.prepare(scope: scope, request: request)
        XCTAssertEqual(again.key, first.key)
        try await reopened.close()
    }
    func testConcurrentDistinctScopesRemainPartitioned() async throws {
        let location = try location(), fixtures = ActionFixtures()
        let owner = try await WalkthroughActions.initializeEmpty(at: location, clock: { try fixtures.clock() }, makeKey: { try fixtures.key() })
        let other = try WalkthroughScope(owner: .account(instance: "example", userID: "other"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
        let scope = scope, request = request
        async let first = owner.prepare(scope: scope, request: request)
        async let second = owner.prepare(scope: other, request: request)
        let pair = try await (first, second)
        XCTAssertNotEqual(pair.0.key, pair.1.key)
        let own = try await owner.readCurrent(scope: scope, request: request), theirs = try await owner.readCurrent(scope: other, request: request)
        XCTAssertEqual(own?.key, pair.0.key); XCTAssertEqual(theirs?.key, pair.1.key)
        XCTAssertEqual(fixtures.keyCount, 2)
        XCTAssertEqual(try IntentSnapshotCodec.decode(bytes(location)).sequence, 2)
        try await owner.close()
    }

    private func expect(_ expected: IntentFileStoreError, operation: () async throws -> Void,
                        file: StaticString = #filePath, line: UInt = #line) async {
        do { try await operation(); XCTFail("expected \(expected)", file: file, line: line) }
        catch { XCTAssertEqual(error as? IntentFileStoreError, expected, file: file, line: line) }
    }
    func testFactoriesKeepAbsenceRefusalAndLifetimeLockExplicit() async throws {
        let location = try location(), fixtures = ActionFixtures()
        await expect(.uninitialized) { _ = try await WalkthroughActions.openExisting(at: location) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.supportURL.path))
        let owner = try await WalkthroughActions.initializeEmpty(at: location, clock: { try fixtures.clock() }, makeKey: { try fixtures.key() })
        let snapshot = try bytes(location), marker = try bytes(location, "transaction.json")
        let empty = try await owner.readCurrent(scope: scope, request: request)
        XCTAssertNil(empty); XCTAssertEqual(fixtures.keyCount, 0)
        await expect(.busy) { _ = try await WalkthroughActions.openExisting(at: location) }
        await expect(.busy) { _ = try await WalkthroughActions.initializeEmpty(at: location) }
        try await owner.close()
        await expect(.alreadyInitialized) { _ = try await WalkthroughActions.initializeEmpty(at: location) }
        XCTAssertEqual(try bytes(location), snapshot); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        await expect(.closed) { _ = try await owner.readCurrent(scope: scope, request: request) }
        await expect(.closed) { _ = try await owner.prepare(scope: scope, request: request) }
        try await owner.close()
        let reopened = try await WalkthroughActions.openExisting(at: location)
        try await reopened.close()
    }
    func testClockAndKeyFailuresDoNotCreateActionsOrPoisonOwner() async throws {
        let location = try location(), fixtures = ActionFixtures()
        let owner = try await WalkthroughActions.initializeEmpty(at: location, clock: { try fixtures.clock() }, makeKey: { try fixtures.key() })
        let snapshot = try bytes(location), marker = try bytes(location, "transaction.json")
        fixtures.fail(true)
        await expect(.unavailable) { _ = try await owner.prepare(scope: scope, request: request) }
        XCTAssertEqual(fixtures.keyCount, 0)
        let read = try await owner.readCurrent(scope: scope, request: request)
        XCTAssertNil(read)
        XCTAssertEqual(try bytes(location), snapshot); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        try await owner.close()
        let keyFailure = try await WalkthroughActions.openExisting(at: location, clock: { 100 }, makeKey: { try fixtures.key() })
        await expect(.unavailable) { _ = try await keyFailure.prepare(scope: scope, request: request) }
        XCTAssertEqual(try bytes(location), snapshot); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        fixtures.fail(false)
        let admitted = try await keyFailure.prepare(scope: scope, request: request)
        XCTAssertEqual(admitted.key.rawValue, "0000000000000002")
        try await keyFailure.close()
    }
    func testMutationFailuresBlockActorAndLostAcknowledgementReopensExactKey() async throws {
        for failure in [IntentFileOperation.temporaryWrite, .committedFullSync] {
            let location = try location(), fixtures = ActionFixtures()
            let initial = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 })
            try await initial.close()
            let owner = try await WalkthroughActions.openExisting(at: location, clock: { 100 }, makeKey: { try fixtures.key() }, beforeFileOperation: { step in
                if step == failure { throw IntentFileStoreError.unavailable }
            })
            await expect(.unavailable) { _ = try await owner.prepare(scope: scope, request: request) }
            let snapshot = try bytes(location), marker = try bytes(location, "transaction.json")
            await expect(.blocked) { _ = try await owner.prepare(scope: scope, request: request) }
            await expect(.blocked) { _ = try await owner.readCurrent(scope: scope, request: request) }
            await expect(.busy) { _ = try await WalkthroughActions.openExisting(at: location) }
            XCTAssertEqual(fixtures.keyCount, 1)
            XCTAssertEqual(try bytes(location), snapshot); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
            try await owner.close()
            if failure == .temporaryWrite {
                await expect(.pendingRecovery) { _ = try await WalkthroughActions.openExisting(at: location) }
                await expect(.pendingRecovery) { _ = try await WalkthroughActions.initializeEmpty(at: location) }
                XCTAssertEqual(try bytes(location), snapshot); XCTAssertEqual(try bytes(location, "transaction.json"), marker)
            } else {
                fixtures.fail(true)
                let reopened = try await WalkthroughActions.openExisting(at: location, clock: { try fixtures.clock() }, makeKey: { try fixtures.key() })
                let selected = try await reopened.prepare(scope: scope, request: request)
                XCTAssertEqual(selected.key.rawValue, "0000000000000001")
                XCTAssertEqual(fixtures.keyCount, 1)
                try await reopened.close()
            }
        }
    }
    func testStartupFailureNeverReturnsOwnerOrFallsBackToInitialization() async throws {
        let location = try location()
        await expect(.unavailable) {
            _ = try await WalkthroughActions.initializeEmpty(at: location, clock: { 0 }, beforeFileOperation: { step in
                if step == .pendingFileSync { throw IntentFileStoreError.unavailable }
            })
        }
        let marker = try bytes(location, "transaction.json")
        await expect(.pendingRecovery) { _ = try await WalkthroughActions.openExisting(at: location) }
        await expect(.pendingRecovery) { _ = try await WalkthroughActions.initializeEmpty(at: location) }
        XCTAssertEqual(try bytes(location, "transaction.json"), marker)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.storeURL.appendingPathComponent("snapshot.json").path))
    }
    func testCancelledStartupChecksAfterHopBeforeAnyIOOrClock() async throws {
        for opening in [false, true] {
            let location = try location(), fixtures = ActionFixtures()
            if opening {
                let initial = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 })
                try await initial.close()
            }
            let operation = Task { @MainActor in
                withUnsafeCurrentTask { $0?.cancel() }
                do {
                    let owner = try await opening
                        ? WalkthroughActions.openExisting(at: location, clock: { try fixtures.clock() })
                        : WalkthroughActions.initializeEmpty(at: location, clock: { try fixtures.clock() })
                    try await owner.close()
                    XCTFail("cancelled startup returned owner")
                } catch { XCTAssertTrue(error is CancellationError) }
            }
            await operation.value
            XCTAssertEqual(fixtures.clockCount, 0)
            if opening {
                let reopened = try await WalkthroughActions.openExisting(at: location)
                try await reopened.close()
            } else { XCTAssertFalse(FileManager.default.fileExists(atPath: location.supportURL.path)) }
        }
    }
    func testQueuedCancelledPrepareAndReadCannotRunAfterActorHop() async throws {
        let location = try location(), fixtures = ActionFixtures(), gate = ActionGate()
        defer { gate.resume() }
        let owner = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, makeKey: { try gate.stop(); return try fixtures.key() })
        let scope = scope, request = request, other = try WalkthroughRequest(RepoAddress("owner/other"))
        let first = Task { try await owner.prepare(scope: scope, request: request) }
        try await gate.waitUntilEntered()
        var prepareBegan = false, readBegan = false
        let waitingPrepare = Task { @MainActor in
            prepareBegan = true
            do { _ = try await owner.prepare(scope: scope, request: other); XCTFail("cancelled prepare ran") }
            catch { XCTAssertTrue(error is CancellationError) }
        }
        let waitingRead = Task { @MainActor in
            readBegan = true
            do { _ = try await owner.readCurrent(scope: scope, request: request); XCTFail("cancelled read ran") }
            catch { XCTAssertTrue(error is CancellationError) }
        }
        while !prepareBegan || !readBegan { await Task.yield() }
        waitingPrepare.cancel(); waitingRead.cancel(); gate.resume()
        _ = try await first.value
        await waitingPrepare.value; await waitingRead.value
        XCTAssertEqual(fixtures.keyCount, 1)
        XCTAssertEqual(try IntentSnapshotCodec.decode(bytes(location)).sequence, 1)
        try await owner.close()
    }
    func testCloseWaitsForActiveCommitAndCancelledCloseStillReleasesOwnership() async throws {
        let location = try location(), fixtures = ActionFixtures(), gate = ActionGate()
        defer { gate.resume() }
        let owner = try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, makeKey: { try gate.stop(); return try fixtures.key() })
        let scope = scope, request = request
        let preparing = Task { try await owner.prepare(scope: scope, request: request) }
        try await gate.waitUntilEntered() // Prepare is inside the actor, not merely submitted first.
        var closeBegan = false
        let closing = Task { @MainActor in
            closeBegan = true
            try await owner.close()
        }
        while !closeBegan { await Task.yield() }
        closing.cancel(); gate.resume()
        let admitted = try await preparing.value
        try await closing.value // Establish completion instead of assuming actor FIFO.
        await expect(.closed) { _ = try await owner.prepare(scope: scope, request: request) }
        await expect(.closed) { _ = try await owner.readCurrent(scope: scope, request: request) }
        let reopened = try await WalkthroughActions.openExisting(at: location)
        let selected = try await reopened.readCurrent(scope: scope, request: request)
        XCTAssertEqual(selected?.key, admitted.key)
        try await reopened.close()
    }
    func testCancellationAfterMutationDoesNotConvertAcknowledgedStartupOrPrepare() async throws {
        let location = try location()
        let startup = Task { @MainActor in
            try await WalkthroughActions.initializeEmpty(at: location, clock: { 100 }, beforeFileOperation: { step in
                if step == .markerPrivacy { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        let initial = try await startup.value
        try await initial.close()
        let fixtures = ActionFixtures()
        let owner = try await WalkthroughActions.openExisting(at: location, clock: { 100 }, makeKey: { try fixtures.key() }, beforeFileOperation: { step in
            if step == .pendingTruncate { withUnsafeCurrentTask { $0?.cancel() } }
        })
        let scope = scope, request = request
        let preparing = Task { try await owner.prepare(scope: scope, request: request) }
        let admitted = try await preparing.value
        XCTAssertEqual(admitted.key.rawValue, "0000000000000001")
        let read = try await owner.readCurrent(scope: scope, request: request)
        XCTAssertEqual(read?.key, admitted.key)
        try await owner.close()
    }
}
