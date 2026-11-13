import Darwin
import Foundation
import XCTest
@testable import GitTokCore

final class WalkthroughIntentFileStoreTests: XCTestCase {
    private let scope = try! WalkthroughScope(owner: .account(instance: "example", userID: "user"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
    private let request = try! WalkthroughRequest(RepoAddress("owner/repo"))
    private func location() throws -> IntentStoreLocation {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("intent-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return try IntentStoreLocation(trustedLibrary: root, directoryName: "intents")
    }
    private func assertError<T>(_ expected: IntentFileStoreError, _ action: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try action(), file: file, line: line) { XCTAssertEqual($0 as? IntentFileStoreError, expected, file: file, line: line) }
    }
    func testOpenNeverInitializesAndInitializationReopensAsExactCommittedPair() throws {
        let location = try location()
        assertError(.uninitialized, try IntentFileStore.openExisting(at: location))
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.supportURL.path))
        let store = try IntentFileStore.initializeEmpty(at: location, now: 1000)
        XCTAssertNil(try store.readCurrent(scope: scope, request: request))
        try store.close()
        let bytes = try Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json"))
        let marker = try IntentTransactionMarker.decode(Data(contentsOf: location.storeURL.appendingPathComponent("transaction.json")))
        XCTAssertEqual(marker.phase, .committed)
        XCTAssertTrue(marker.matches(try IntentSnapshotCodec.decode(bytes)))
        let reopened = try IntentFileStore.openExisting(at: location)
        XCTAssertNil(try reopened.readCurrent(scope: scope, request: request))
        try reopened.close()
        assertError(.alreadyInitialized, try IntentFileStore.initializeEmpty(at: location, now: 2000))
        XCTAssertEqual(try Data(contentsOf: location.storeURL.appendingPathComponent("snapshot.json")), bytes)
        assertError(.closed, try store.readCurrent(scope: scope, request: request))
    }
    func testIndependentOpenCannotOwnSameMarkerUntilClosed() throws {
        let location = try location(), store = try IntentFileStore.initializeEmpty(at: location, now: 0)
        assertError(.busy, try IntentFileStore.openExisting(at: location))
        assertError(.busy, try IntentFileStore.initializeEmpty(at: location, now: 0))
        #if os(macOS)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", "import fcntl,sys\nf=open(sys.argv[1], 'r+b')\ntry:\n fcntl.flock(f, fcntl.LOCK_EX|fcntl.LOCK_NB)\nexcept BlockingIOError:\n sys.exit(0)\nsys.exit(1)", location.storeURL.appendingPathComponent("transaction.json").path]
        try process.run(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        #endif
        try store.close()
        try IntentFileStore.openExisting(at: location).close()
    }
    #if os(macOS)
    func testCloseReleasesDirectoryDescriptorsWhileStoreRemainsAlive() throws {
        let location = try location(), store = try IntentFileStore.initializeEmpty(at: location, now: 0)
        let identities = try [location.trustedLibrary, location.supportURL, location.storeURL].map { url -> stat in
            var value = stat()
            guard stat(url.path, &value) == 0 else { throw IntentFileStoreError.unavailable }
            return value
        }
        func countOwnedDescriptors() -> Int {
            (0..<getdtablesize()).filter { fd in
                var value = stat()
                return fstat(fd, &value) == 0 && identities.contains { $0.st_dev == value.st_dev && $0.st_ino == value.st_ino }
            }.count
        }
        XCTAssertGreaterThan(countOwnedDescriptors(), 0)
        try store.close()
        XCTAssertEqual(countOwnedDescriptors(), 0)
        assertError(.closed, try store.readCurrent(scope: scope, request: request))
    }
    #endif
    func testLookupIOErrorsStayUnavailableAndPreserveCommittedBytes() throws {
        let location = try location()
        try IntentFileStore.initializeEmpty(at: location, now: 0).close()
        let snapshotURL = location.storeURL.appendingPathComponent("snapshot.json"), markerURL = location.storeURL.appendingPathComponent("transaction.json")
        let snapshotBytes = try Data(contentsOf: snapshotURL), markerBytes = try Data(contentsOf: markerURL)
        let points: [(IntentFileLookup, Int)] = [(.libraryOpen, 1), (.libraryStat, 1), (.supportOpen, 1), (.storeOpen, 1), (.supportStat, 2), (.storeStat, 2), (.markerStat, 1), (.markerStat, 2), (.markerOpen, 1), (.snapshotStat, 1), (.snapshotStat, 2), (.snapshotOpen, 1)]
        for (point, occurrence) in points {
            for failure in [EACCES, EPERM, EIO] {
                var seen = 0
                let hooks = IntentFileHooks(lookupFailure: { candidate in
                    guard candidate == point else { return nil }
                    seen += 1
                    return seen == occurrence ? failure : nil
                })
                assertError(.unavailable, try IntentFileStore.openExisting(at: location, hooks: hooks))
                XCTAssertEqual(seen, occurrence)
                XCTAssertEqual(try Data(contentsOf: snapshotURL), snapshotBytes)
                XCTAssertEqual(try Data(contentsOf: markerURL), markerBytes)
                try IntentFileStore.openExisting(at: location).close()
            }
        }
        assertError(.unavailable, try IntentFileStore.initializeEmpty(at: location, now: 1, hooks: IntentFileHooks(lookupFailure: { $0 == .libraryStat ? EIO : nil })))
        XCTAssertEqual(try Data(contentsOf: snapshotURL), snapshotBytes)
    }
    func testEveryInitializationBoundaryFailureLeavesNoFalseAcknowledgement() throws {
        for failure in IntentFileOperation.allCases {
            let location = try location()
            var reached = false
            let hooks = IntentFileHooks(before: { step in
                if step == failure { reached = true; throw IntentFileStoreError.unavailable }
            })
            assertError(.unavailable, try IntentFileStore.initializeEmpty(at: location, now: 0, hooks: hooks))
            XCTAssertTrue(reached, "\(failure)")
            if failure == .createMarker {
                assertError(.uninitialized, try IntentFileStore.openExisting(at: location))
            } else if [.committedTruncate, .committedFileSync, .committedDirectorySync, .committedFullSync, .finalValidation].contains(failure) {
                // Committed bytes may be visible before acknowledgment; reopen must validate them.
                let reopened = try IntentFileStore.openExisting(at: location)
                XCTAssertNil(try reopened.readCurrent(scope: scope, request: request)); try reopened.close()
            } else {
                XCTAssertThrowsError(try IntentFileStore.openExisting(at: location), "\(failure)")
                XCTAssertThrowsError(try IntentFileStore.initializeEmpty(at: location, now: 0), "\(failure)")
                XCTAssertTrue(FileManager.default.fileExists(atPath: location.storeURL.appendingPathComponent("transaction.json").path))
            }
        }
    }
    func testExistingEmptyDirectoriesStillSyncEveryAncestorBeforeStaging() throws {
        let location = try location()
        try FileManager.default.createDirectory(at: location.storeURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var steps: [IntentFileOperation] = []
        let store = try IntentFileStore.initializeEmpty(at: location, now: 0, hooks: IntentFileHooks(before: { steps.append($0) }))
        try store.close()
        let staged = try XCTUnwrap(steps.firstIndex(of: .createTemporary))
        for required in [IntentFileOperation.pendingStoreSync, .pendingSupportSync, .pendingLibrarySync] {
            XCTAssertLessThan(try XCTUnwrap(steps.firstIndex(of: required)), staged)
        }
    }
    func testUnsafeEntriesAndMissingPairsAreNeverReset() throws {
        for variant in ["missingSnapshot", "missingMarker", "temp", "symlink", "hardlink", "permissions", "oversize", "unexpected"] {
            let location = try location(), store = try IntentFileStore.initializeEmpty(at: location, now: 0)
            try store.close()
            let snapshot = location.storeURL.appendingPathComponent("snapshot.json"), marker = location.storeURL.appendingPathComponent("transaction.json")
            let original = try Data(contentsOf: snapshot)
            switch variant {
            case "missingSnapshot": try FileManager.default.removeItem(at: snapshot)
            case "missingMarker": try FileManager.default.removeItem(at: marker)
            case "temp": try Data("partial".utf8).write(to: location.storeURL.appendingPathComponent("snapshot.pending"))
            case "symlink": try FileManager.default.removeItem(at: snapshot); try FileManager.default.createSymbolicLink(at: snapshot, withDestinationURL: marker)
            case "hardlink": XCTAssertEqual(link(snapshot.path, location.trustedLibrary.appendingPathComponent("linked").path), 0)
            case "permissions": XCTAssertEqual(chmod(snapshot.path, 0o644), 0)
            case "oversize": try Data(repeating: 0, count: 1_048_577).write(to: snapshot)
            default: try Data().write(to: location.storeURL.appendingPathComponent("unexpected"))
            }
            XCTAssertThrowsError(try IntentFileStore.openExisting(at: location), variant)
            XCTAssertThrowsError(try IntentFileStore.initializeEmpty(at: location, now: 0), variant)
            if ["missingMarker", "temp", "hardlink", "permissions", "unexpected"].contains(variant) { XCTAssertEqual(try Data(contentsOf: snapshot), original) }
        }
    }
    private func overwriteFixture(_ bytes: Data, at url: URL) throws {
        try bytes.write(to: url)
        var fresh = url, values = URLResourceValues(); values.isExcludedFromBackup = true
        try fresh.setResourceValues(values)
    }
    func testReadSelectsValidatedScopedActionAndRefusesPendingOrMismatchedMarker() throws {
        let location = try location(), storeID = UUID()
        try IntentFileStore.initializeEmpty(at: location, storeID: storeID, now: 0).close()
        let key = try WalkthroughActionKey("0123456789abcdef")
        let snapshot = try IntentSnapshotCodec.decode(IntentSnapshotCodec.encode(IntentSnapshot(storeID: storeID, now: 0).preparing(scope: scope, request: request, key: key, now: 0)))
        let snapshotURL = location.storeURL.appendingPathComponent("snapshot.json"), markerURL = location.storeURL.appendingPathComponent("transaction.json")
        let bytes = try IntentSnapshotCodec.encode(snapshot)
        var marker = IntentTransactionMarker(schema: 1, storeID: snapshot.storeID, transactionID: UUID().uuidString, sequence: snapshot.sequence, checksum: snapshot.checksum!, phase: .committed)
        try overwriteFixture(bytes, at: snapshotURL)
        try overwriteFixture(marker.encoded(), at: markerURL)
        let reader = try IntentFileStore.openExisting(at: location)
        XCTAssertEqual(try reader.readCurrent(scope: scope, request: request)?.key, key)
        let other = try WalkthroughScope(owner: .account(instance: "example", userID: "other"), configuredBaseURL: URL(string: "https://example.com")!, deployment: "d", realm: "r")
        XCTAssertNil(try reader.readCurrent(scope: other, request: request))
        try reader.close()
        marker.phase = .pending
        try overwriteFixture(marker.encoded(), at: markerURL)
        assertError(.pendingRecovery, try IntentFileStore.openExisting(at: location))
        assertError(.pendingRecovery, try IntentFileStore.initializeEmpty(at: location, now: 1))
        marker = .init(schema: 1, storeID: snapshot.storeID, transactionID: UUID().uuidString, sequence: snapshot.sequence + 1, checksum: snapshot.checksum!, phase: .committed)
        try overwriteFixture(marker.encoded(), at: markerURL)
        assertError(.inconsistent, try IntentFileStore.openExisting(at: location))
        XCTAssertEqual(try Data(contentsOf: snapshotURL), bytes)
    }
    func testSymlinkedAncestorsForeignOwnershipAndReplacedDirectoryAreRefused() throws {
        for name in ["Application Support", "intents"] {
            let location = try location()
            if name == "intents" { try FileManager.default.createDirectory(at: location.supportURL, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
            let link = name == "intents" ? location.storeURL : location.supportURL
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: location.trustedLibrary)
            assertError(.invalidFiles, try IntentFileStore.initializeEmpty(at: location, now: 0))
            assertError(.invalidFiles, try IntentFileStore.openExisting(at: location))
        }
        #if os(macOS)
        if geteuid() != 0 {
            let foreign = try IntentStoreLocation(trustedLibrary: URL(fileURLWithPath: "/"), directoryName: "never-created")
            assertError(.invalidFiles, try IntentFileStore.initializeEmpty(at: foreign, now: 0))
        }
        #endif
        let location = try location(), store = try IntentFileStore.initializeEmpty(at: location, now: 0)
        try FileManager.default.moveItem(at: location.storeURL, to: location.trustedLibrary.appendingPathComponent("moved"))
        try FileManager.default.createDirectory(at: location.storeURL, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        assertError(.invalidFiles, try store.readCurrent(scope: scope, request: request))
        try store.close()
    }
    func testBackupVerifierRefusesMissingOrFalseMetadata() throws {
        // Temporary-directory exclusion may be inherited, so setting a child false is not a reliable fault fixture.
        XCTAssertNoThrow(try IntentFileStore.verifyBackupExclusion(true))
        assertError(.unavailable, try IntentFileStore.verifyBackupExclusion(nil))
        assertError(.unavailable, try IntentFileStore.verifyBackupExclusion(false))
    }
    func testPhysicalProtectionVerifierRefusesMissingAndWeakerMetadata() throws {
        XCTAssertNoThrow(try IntentFileStore.verifyCompleteProtection(FileProtectionType.complete.rawValue))
        for value in [nil, FileProtectionType.completeUntilFirstUserAuthentication.rawValue, FileProtectionType.none.rawValue] {
            assertError(.unavailable, try IntentFileStore.verifyCompleteProtection(value))
        }
    }
}
