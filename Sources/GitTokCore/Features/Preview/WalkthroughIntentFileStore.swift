import Darwin
import Foundation

struct IntentStoreLocation: Sendable {
    let trustedLibrary: URL
    let directoryName: String
    var supportURL: URL { trustedLibrary.appendingPathComponent("Application Support", isDirectory: true) }
    var storeURL: URL { supportURL.appendingPathComponent(directoryName, isDirectory: true) }
    init(trustedLibrary: URL, directoryName: String) throws {
        guard trustedLibrary.isFileURL, !directoryName.isEmpty, directoryName != ".", directoryName != "..",
              directoryName.utf8.count <= 200,
              IntentEncoding.ascii(directoryName, alphabet: IntentEncoding.alphanumeric + "._-") else { throw IntentFileStoreError.invalidFiles }
        self.trustedLibrary = trustedLibrary.resolvingSymlinksInPath()
        self.directoryName = directoryName
    }
}

/// Fixed transaction boundaries for fault tests; not a filesystem abstraction.
enum IntentFileOperation: CaseIterable {
    case createMarker, markerPrivacy, pendingWrite, pendingTruncate, pendingFileSync
    case pendingStoreSync, pendingSupportSync, pendingLibrarySync, pendingFullSync
    case createTemporary, temporaryPrivacy, temporaryWrite, temporaryTruncate
    case temporaryFileSync, temporaryDirectorySync, temporaryFullSync
    case renameSnapshot, snapshotPrivacy, snapshotFileSync, snapshotDirectorySync, snapshotFullSync, closeSnapshot
    case committedWrite, committedTruncate, committedFileSync, committedDirectorySync, committedFullSync, finalValidation
}
enum IntentConfirmationOperation: CaseIterable {
    case snapshotFileSync, storeSync, supportSync, librarySync, snapshotFullSync, closeSnapshot
    case markerFileSync, markerDirectorySync, markerFullSync, finalValidation
}
enum IntentFileLookup {
    case libraryOpen, libraryStat, supportOpen, supportStat, storeOpen, storeStat
    case markerOpen, markerStat, snapshotOpen, snapshotStat, temporaryStat
}
struct IntentFileHooks {
    var before: (IntentFileOperation) throws -> Void = { _ in }
    var beforeConfirmation: (IntentConfirmationOperation) throws -> Void = { _ in }
    var lookupFailure: (IntentFileLookup) -> Int32? = { _ in nil }
}

/// Validated storage facts, never dispatch or presentation authorization.
struct StoredWalkthroughIntent: Sendable {
    let scope: WalkthroughScope
    let request: WalkthroughRequest
    let key: WalkthroughActionKey
    let phase: WalkthroughActionPhase
    let receiptID: WalkthroughReceiptID?
    let state: WalkthroughActionState?
    let githubID: UInt64?
    let replayUntil: Int64
    let wallHighWater: Int64

    init(row: IntentRecord, scope: WalkthroughScope, request: WalkthroughRequest, wallHighWater: Int64) throws {
        guard row.scope == scope.digest, row.owner == request.owner, row.name == request.name else {
            throw WalkthroughReceiptError.invalidBinding
        }
        try row.validate(snapshotSequence: row.sequence, wallHighWater: wallHighWater)
        self.scope = scope; self.request = try row.storedRequest
        key = try WalkthroughActionKey(row.key); phase = row.phase
        receiptID = try row.receiptID.map(WalkthroughReceiptID.init)
        state = row.state; githubID = row.githubID
        replayUntil = row.replayUntil; self.wallHighWater = wallHighWater
    }
}

/// Acknowledged selection facts; never user consent or dispatch authority.
struct WalkthroughSelectionStamp: Equatable, Sendable {
    let storeID: String
    let action: WalkthroughActionIdentity
    let creationRevision: UInt64
    fileprivate init(snapshot: IntentSnapshot, row: IntentRecord, scope: WalkthroughScope) throws {
        storeID = snapshot.storeID; creationRevision = row.sequence
        action = try WalkthroughActionIdentity(selection: WalkthroughSelection(scope: scope, request: row.storedRequest), key: WalkthroughActionKey(row.key))
    }
}
struct AcknowledgedWalkthroughSelection: Sendable {
    let saved: StoredWalkthroughIntent
    let selection: WalkthroughSelectionStamp
    let snapshotSequence: UInt64
    fileprivate init(snapshot: IntentSnapshot, row: IntentRecord, scope: WalkthroughScope) throws {
        snapshotSequence = snapshot.sequence
        saved = try StoredWalkthroughIntent(row: row, scope: scope, request: row.storedRequest, wallHighWater: snapshot.wallHighWater)
        selection = try WalkthroughSelectionStamp(snapshot: snapshot, row: row, scope: scope)
    }
}
struct CapturedWalkthroughReceipt: Sendable {
    let snapshotSequence: UInt64
    let captured: StoredWalkthroughIntent
    let currentTip: WalkthroughSelectionStamp
    fileprivate init(snapshot: IntentSnapshot, captured: StoredWalkthroughIntent) throws {
        self.captured = captured; snapshotSequence = snapshot.sequence
        guard let tip = snapshot.records.first(where: { $0.current && $0.scope == captured.scope.digest && $0.owner == captured.request.owner && $0.name == captured.request.name }) else {
            throw WalkthroughReceiptError.invalidBinding
        }
        currentTip = try WalkthroughSelectionStamp(snapshot: snapshot, row: tip, scope: captured.scope)
    }
}
struct AcknowledgedWalkthroughAdvice: Sendable {
    let advice: VerifiedWalkthroughAdvice
    let captured: StoredWalkthroughIntent
    let currentTip: WalkthroughSelectionStamp
    fileprivate let lifetime: UUID
    let snapshotSequence: UInt64
    fileprivate let checksum: String
    fileprivate let wallHighWater: Int64
    fileprivate init(advice: VerifiedWalkthroughAdvice, snapshot: IntentSnapshot, captured: IntentRecord, tip: IntentRecord, lifetime: UUID) throws {
        self.advice = advice; self.lifetime = lifetime
        snapshotSequence = snapshot.sequence; checksum = snapshot.checksum!; wallHighWater = snapshot.wallHighWater
        self.captured = try StoredWalkthroughIntent(row: captured, scope: advice.request.action.scope, request: advice.request.action.request, wallHighWater: snapshot.wallHighWater)
        currentTip = try WalkthroughSelectionStamp(snapshot: snapshot, row: tip, scope: advice.request.action.scope)
    }
}
struct StoredSuccessorSelection: Sendable {
    enum Kind: Sendable { case newlyPrepared, alreadyCurrent }
    let kind: Kind
    let saved: StoredWalkthroughIntent
    let selection: WalkthroughSelectionStamp
    let acknowledgedSelection: AcknowledgedWalkthroughSelection
    fileprivate init(kind: Kind, snapshot: IntentSnapshot, row: IntentRecord, scope: WalkthroughScope) throws {
        self.kind = kind
        acknowledgedSelection = try AcknowledgedWalkthroughSelection(snapshot: snapshot, row: row, scope: scope)
        saved = try StoredWalkthroughIntent(row: row, scope: scope, request: row.storedRequest, wallHighWater: snapshot.wallHighWater)
        selection = try WalkthroughSelectionStamp(snapshot: snapshot, row: row, scope: scope)
    }
}
enum WalkthroughSuccessorError: Error, Equatable { case staleAdvice, staleAcknowledgment, ineligible, changedSelection }

/// Synchronous, non-Sendable resource. A future actor will be its sole owner.
final class IntentFileStore {
    private let lifetime = UUID()
    private let directories: IntentStoreDirectories
    private let hooks: IntentFileHooks
    private var markerFD: Int32
    private var blocked = false
    private struct PairIdentity: Equatable {
        let markerBytes: Data, snapshotBytes: Data
        let device: dev_t, inode: ino_t
    }
    private struct Baseline {
        let snapshotFD: Int32
        let snapshot: IntentSnapshot
        let identity: PairIdentity
    }
    private var acknowledged: PairIdentity?
    private init(directories: IntentStoreDirectories, markerFD: Int32, hooks: IntentFileHooks) {
        self.directories = directories; self.markerFD = markerFD; self.hooks = hooks
    }
    deinit { if markerFD >= 0 { _ = Darwin.close(markerFD) } }

    static func initializeEmpty(at location: IntentStoreLocation, storeID: UUID = UUID(), now: Int64,
                                hooks: IntentFileHooks = IntentFileHooks()) throws -> IntentFileStore {
        try Task.checkCancellation()
        let bytes = try IntentSnapshotCodec.encode(IntentSnapshot(storeID: storeID, now: now))
        let directories = try IntentStoreDirectories(location, create: true, hooks: hooks)
        guard try directories.entries().isEmpty else {
            let existing = try openExisting(at: location, hooks: hooks)
            try existing.close()
            throw IntentFileStoreError.alreadyInitialized
        }
        try hooks.before(.createMarker)
        try Task.checkCancellation()
        let fd = openat(directories.store, "transaction.json", O_RDWR | O_CREAT | O_EXCL | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw errno == EEXIST ? IntentFileStoreError.alreadyInitialized : .unavailable }
        let store = IntentFileStore(directories: directories, markerFD: fd, hooks: hooks)
        // No store escapes on failure; deinit closes descriptors without removing artifacts.
        try store.commit(bytes, replacing: nil)
        return store
    }
    static func openExisting(at location: IntentStoreLocation, hooks: IntentFileHooks = IntentFileHooks()) throws -> IntentFileStore {
        let directories = try IntentStoreDirectories(location, create: false, hooks: hooks)
        let entries = try directories.entries()
        guard !entries.isEmpty else { throw IntentFileStoreError.uninitialized }
        guard entries.contains("transaction.json") else { throw IntentFileStoreError.inconsistent }
        let store = IntentFileStore(directories: directories, markerFD: try directories.openFile("transaction.json", locked: true), hooks: hooks)
        try store.confirmOpen()
        return store
    }
    func prepare(scope: WalkthroughScope, request: WalkthroughRequest, now: Int64,
                 makeKey: () throws -> WalkthroughActionKey) throws -> StoredWalkthroughIntent {
        try prepareSelection(scope: scope, request: request, now: now, makeKey: makeKey).saved
    }
    func prepareSelection(scope: WalkthroughScope, request: WalkthroughRequest, now: Int64,
                          makeKey: () throws -> WalkthroughActionKey) throws -> AcknowledgedWalkthroughSelection {
        try requireUsable()
        let baseline = try readBaseline()
        defer { _ = Darwin.close(baseline.snapshotFD) }
        try requireAcknowledged(baseline)
        if let selected = try acknowledgedSelection(in: baseline.snapshot, scope: scope, request: request) { return selected }
        guard request.version == 1 else { throw WalkthroughIntentError.invalidIdentity }
        let candidate = try baseline.snapshot.preparing(scope: scope, request: request, key: makeKey(), now: now)
        let bytes = try IntentSnapshotCodec.encode(candidate)
        try commit(bytes, replacing: baseline)
        return try acknowledgedSelection(in: candidate, scope: scope, request: request)!
    }
    func prepareSubmission(scope: WalkthroughScope, request: WalkthroughRequest, key: WalkthroughActionKey,
                           now: Int64) throws -> WalkthroughSubmissionStatus {
        try requireUsable()
        try Task.checkCancellation()
        let baseline = try readBaseline()
        defer { _ = Darwin.close(baseline.snapshotFD) }
        try requireAcknowledged(baseline)
        let transition = try baseline.snapshot.preparingSubmission(scope: scope, request: request, key: key, now: now)
        if let candidate = transition.candidate { try commit(IntentSnapshotCodec.encode(candidate), replacing: baseline) }
        return transition.status
    }
    func recordReceipt(scope: WalkthroughScope, request: WalkthroughRequest, key: WalkthroughActionKey,
                       observation: WalkthroughReceiptObservation, now: Int64) throws -> WalkthroughReceiptStatus {
        try requireUsable()
        let baseline = try readBaseline()
        defer { _ = Darwin.close(baseline.snapshotFD) }
        try requireAcknowledged(baseline)
        let transition = try baseline.snapshot.recordingReceipt(scope: scope, request: request, key: key, observation: observation, now: now)
        let snapshot = transition.candidate ?? baseline.snapshot
        if let candidate = transition.candidate { try commitReceipt(IntentSnapshotCodec.encode(candidate), replacing: baseline) }
        switch transition.status {
        case .staleObservation: return .staleObservation
        case .recorded(let captured): return .recorded(try CapturedWalkthroughReceipt(snapshot: snapshot, captured: captured))
        }
    }
    func recordAdvice(_ advice: VerifiedWalkthroughAdvice, now: Int64) throws -> AcknowledgedWalkthroughAdvice {
        try requireUsable()
        let baseline = try readBaseline()
        defer { _ = Darwin.close(baseline.snapshotFD) }
        try requireAcknowledged(baseline)
        var acknowledgedSnapshot = baseline.snapshot
        if let candidate = try baseline.snapshot.recordingAdvice(advice, now: now) {
            let bytes = try IntentSnapshotCodec.encode(candidate)
            acknowledgedSnapshot = try IntentSnapshotCodec.decode(bytes)
            try commitReceipt(bytes, replacing: baseline)
        }
        let index = try acknowledgedSnapshot.adviceRow(advice), row = acknowledgedSnapshot.records[index]
        let tip = acknowledgedSnapshot.records.first { $0.selectionID == row.selectionID && $0.current }!
        return try AcknowledgedWalkthroughAdvice(advice: advice, snapshot: acknowledgedSnapshot, captured: row, tip: tip, lifetime: lifetime)
    }
    func prepareSuccessor(_ acknowledgedAdvice: AcknowledgedWalkthroughAdvice, now: Int64, monotonic: Int64,
                          makeKey: () throws -> WalkthroughActionKey) throws -> StoredSuccessorSelection {
        try requireUsable()
        try Task.checkCancellation()
        let baseline = try readBaseline()
        defer { _ = Darwin.close(baseline.snapshotFD) }
        try requireAcknowledged(baseline)
        let snapshot = baseline.snapshot, advice = acknowledgedAdvice.advice, action = advice.request.action
        guard acknowledgedAdvice.lifetime == lifetime, acknowledgedAdvice.currentTip.storeID == snapshot.storeID else {
            throw WalkthroughSuccessorError.staleAcknowledgment
        }
        let (age, overflow) = monotonic.subtractingReportingOverflow(advice.dispatchedAt)
        guard !overflow, age >= 0, age < 30_000 else { throw WalkthroughSuccessorError.staleAdvice }
        guard advice.decision == .eligible, !advice.predecessor.durableState.pending else { throw WalkthroughSuccessorError.ineligible }
        let parentIndex = try snapshot.adviceRow(advice), parent = snapshot.records[parentIndex]
        guard parent.phase == .terminal, parent.state != .unknown else { throw WalkthroughSuccessorError.ineligible }
        // Recheck terminal compatibility without publishing or changing the original advice time.
        _ = try snapshot.recordingAdvice(advice, now: snapshot.wallHighWater)
        guard now >= snapshot.wallHighWater else { throw WalkthroughIntentError.invalidSnapshot }
        let tip = snapshot.records.first { $0.selectionID == parent.selectionID && $0.current }!
        let target = advice.request.target
        if tip.requestVersion == 2, tip.predecessorKey == parent.key,
           tip.predecessorReceiptID == target.predecessorReceiptID.rawValue, tip.expectedGitHubID == target.expectedGitHubID {
            return try StoredSuccessorSelection(kind: .alreadyCurrent, snapshot: snapshot, row: tip, scope: action.scope)
        }
        guard parent.current else { throw WalkthroughSuccessorError.changedSelection }
        guard snapshot.sequence == acknowledgedAdvice.snapshotSequence, snapshot.checksum == acknowledgedAdvice.checksum,
              snapshot.wallHighWater == acknowledgedAdvice.wallHighWater else { throw WalkthroughSuccessorError.staleAcknowledgment }
        guard snapshot.records.count < IntentSnapshotCodec.maximumRecords else { throw WalkthroughIntentError.capacity }
        let reservation = try IntentSnapshotCodec.reservation(for: snapshot)
        guard reservation.reservedTotal + IntentSnapshotCodec.reservedRowBytes + 1 <= IntentSnapshotCodec.maximumBytes else {
            throw WalkthroughIntentError.capacity
        }
        let (next, sequenceOverflow) = snapshot.sequence.addingReportingOverflow(1)
        let (deadline, timeOverflow) = now.addingReportingOverflow(IntentSnapshot.replayWindowMilliseconds)
        guard !sequenceOverflow, !timeOverflow else { throw WalkthroughIntentError.arithmeticOverflow }
        try Task.checkCancellation()
        let key = try makeKey()
        guard !snapshot.records.contains(where: { $0.key == key.rawValue }) else { throw WalkthroughIntentError.invalidIdentity }
        let child = IntentRecord(scope: action.scope.digest, key: key.rawValue, owner: action.request.owner, name: action.request.name,
            requestVersion: 2, sequence: next, createdAt: now, replayUntil: deadline,
            predecessorKey: parent.key, predecessorReceiptID: target.predecessorReceiptID.rawValue, expectedGitHubID: target.expectedGitHubID)
        var candidate = snapshot
        candidate.records[parentIndex].current = false; candidate.records.append(child)
        candidate.sequence = next; candidate.wallHighWater = now; candidate.checksum = nil
        let bytes = try IntentSnapshotCodec.encode(candidate)
        let confirmed = try IntentSnapshotCodec.decode(bytes)
        try commit(bytes, replacing: baseline)
        return try StoredSuccessorSelection(kind: .newlyPrepared, snapshot: confirmed, row: child, scope: action.scope)
    }
    func close() throws {
        guard markerFD >= 0 else { return }
        let fd = markerFD; markerFD = -1
        let markerClosed = Darwin.close(fd) == 0
        try directories.close()
        guard markerClosed else { throw IntentFileStoreError.unavailable }
    }
    func readCurrent(scope: WalkthroughScope, request: WalkthroughRequest) throws -> StoredWalkthroughIntent? {
        try readSelection(scope: scope, request: request)?.saved
    }
    func readSelection(scope: WalkthroughScope, request: WalkthroughRequest) throws -> AcknowledgedWalkthroughSelection? {
        try requireUsable()
        let baseline = try readBaseline()
        defer { _ = Darwin.close(baseline.snapshotFD) }
        try requireAcknowledged(baseline)
        return try acknowledgedSelection(in: baseline.snapshot, scope: scope, request: request)
    }
    private func requireUsable() throws {
        guard markerFD >= 0 else { throw IntentFileStoreError.closed }
        guard !blocked else { throw IntentFileStoreError.blocked }
    }
    private func requireAcknowledged(_ baseline: Baseline) throws {
        guard baseline.identity == acknowledged else { throw IntentFileStoreError.inconsistent }
    }
    private func acknowledgedSelection(in snapshot: IntentSnapshot, scope: WalkthroughScope, request: WalkthroughRequest) throws -> AcknowledgedWalkthroughSelection? {
        guard let row = snapshot.records.first(where: { $0.current && $0.scope == scope.digest && $0.owner == request.owner && $0.name == request.name }) else { return nil }
        return try AcknowledgedWalkthroughSelection(snapshot: snapshot, row: row, scope: scope)
    }
    private func confirmOpen() throws {
        let baseline = try readBaseline()
        var fd = baseline.snapshotFD
        defer { if fd >= 0 { _ = Darwin.close(fd) } }
        try hooks.beforeConfirmation(.snapshotFileSync); try status { fsync(fd) }
        try hooks.beforeConfirmation(.storeSync); try status { fsync(directories.store) }
        try hooks.beforeConfirmation(.supportSync); try status { fsync(directories.support) }
        try hooks.beforeConfirmation(.librarySync); try status { fsync(directories.library) }
        try hooks.beforeConfirmation(.snapshotFullSync); try status { fcntl(fd, F_FULLFSYNC) }
        try hooks.beforeConfirmation(.closeSnapshot)
        let closing = fd; fd = -1
        guard Darwin.close(closing) == 0 else { throw IntentFileStoreError.unavailable }
        try hooks.beforeConfirmation(.markerFileSync); try status { fsync(markerFD) }
        try hooks.beforeConfirmation(.markerDirectorySync); try status { fsync(directories.store) }
        try hooks.beforeConfirmation(.markerFullSync); try status { fcntl(markerFD, F_FULLFSYNC) }
        try hooks.beforeConfirmation(.finalValidation)
        let confirmed = try readBaseline()
        defer { _ = Darwin.close(confirmed.snapshotFD) }
        guard confirmed.identity == baseline.identity else { throw IntentFileStoreError.inconsistent }
        acknowledged = confirmed.identity
    }
    /// Admission/submission may cancel before replacement. Initialization already created its marker.
    private func commit(_ bytes: Data, replacing baseline: Baseline?) throws {
        let publication = try validatePublication(bytes, replacing: baseline)
        if baseline != nil { try Task.checkCancellation() }
        try publish(bytes, replacing: baseline, publication: publication)
    }
    /// Fixed semantic entry for already-received receipt facts; no caller-selectable cancellation mode.
    private func commitReceipt(_ bytes: Data, replacing baseline: Baseline) throws {
        let publication = try validatePublication(bytes, replacing: baseline)
        try publish(bytes, replacing: baseline, publication: publication)
    }
    private func validatePublication(_ bytes: Data, replacing baseline: Baseline?) throws -> (marker: IntentTransactionMarker, pendingBytes: Data) {
        let snapshot = try IntentSnapshotCodec.decode(bytes)
        if let baseline {
            try requireUsable()
            try directories.verifyFile(baseline.snapshotFD, name: "snapshot.json")
            let current = try readBaseline()
            defer { _ = Darwin.close(current.snapshotFD) }
            try requireAcknowledged(current)
            guard current.identity == baseline.identity else { throw IntentFileStoreError.inconsistent }
        } else {
            guard try directories.entries() == ["transaction.json"] else { throw IntentFileStoreError.inconsistent }
            try directories.verifyFile(markerFD, name: "transaction.json")
        }
        let marker = IntentTransactionMarker(schema: 1, storeID: snapshot.storeID, transactionID: UUID().uuidString,
                                             sequence: snapshot.sequence, checksum: snapshot.checksum!, phase: .pending)
        let pendingBytes = try marker.encoded()
        return (marker, pendingBytes)
    }
    /// Only the fixed typed transaction entries above can reach the shared mutating protocol.
    private func publish(_ bytes: Data, replacing baseline: Baseline?,
                         publication: (marker: IntentTransactionMarker, pendingBytes: Data)) throws {
        var marker = publication.marker
        let pendingBytes = publication.pendingBytes
        // Never clear uncertainty from read-back. Only completed barriers can unblock this owner.
        blocked = true
        try hooks.before(.markerPrivacy)
        try privacy(fd: directories.store, name: nil, apply: baseline == nil)
        try privacy(fd: markerFD, name: "transaction.json", apply: baseline == nil)
        try write(pendingBytes, to: markerFD, writeStep: .pendingWrite, truncateStep: .pendingTruncate, hooks: hooks)
        try sync(markerFD, fileStep: .pendingFileSync, directoryStep: .pendingStoreSync, fullStep: .pendingFullSync,
                 initializeAncestors: baseline == nil, hooks: hooks)
        try hooks.before(.createTemporary)
        var temporary = openat(directories.store, "snapshot.pending", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard temporary >= 0 else { throw IntentFileStoreError.unavailable }
        defer { if temporary >= 0 { _ = Darwin.close(temporary) } }
        try hooks.before(.temporaryPrivacy)
        try privacy(fd: temporary, name: "snapshot.pending", apply: true)
        try write(bytes, to: temporary, writeStep: .temporaryWrite, truncateStep: .temporaryTruncate, hooks: hooks)
        try sync(temporary, fileStep: .temporaryFileSync, directoryStep: .temporaryDirectorySync, fullStep: .temporaryFullSync, hooks: hooks)
        try directories.verifyFile(markerFD, name: "transaction.json")
        try directories.verifyFile(temporary, name: "snapshot.pending")
        let expected: Set<String> = baseline == nil ? ["transaction.json", "snapshot.pending"] : ["transaction.json", "snapshot.pending", "snapshot.json"]
        guard try directories.entries() == expected,
              try read(markerFD, name: "transaction.json", limit: IntentTransactionMarker.maximumBytes) == pendingBytes else { throw IntentFileStoreError.inconsistent }
        if let baseline {
            guard try read(baseline.snapshotFD, name: "snapshot.json", limit: IntentSnapshotCodec.maximumBytes) == baseline.identity.snapshotBytes else { throw IntentFileStoreError.inconsistent }
        }
        try hooks.before(.renameSnapshot)
        guard renameat(directories.store, "snapshot.pending", directories.store, "snapshot.json") == 0 else { throw IntentFileStoreError.unavailable }
        try hooks.before(.snapshotPrivacy)
        try privacy(fd: temporary, name: "snapshot.json", apply: true)
        try sync(temporary, fileStep: .snapshotFileSync, directoryStep: .snapshotDirectorySync, fullStep: .snapshotFullSync, hooks: hooks)
        try hooks.before(.closeSnapshot)
        let publishedIdentity = try IntentStoreDirectories.information(temporary)
        let published = temporary; temporary = -1
        guard Darwin.close(published) == 0 else { throw IntentFileStoreError.unavailable }
        marker.phase = .committed
        let committedBytes = try marker.encoded()
        try write(committedBytes, to: markerFD, writeStep: .committedWrite, truncateStep: .committedTruncate, hooks: hooks)
        try privacy(fd: markerFD, name: "transaction.json", apply: false)
        try sync(markerFD, fileStep: .committedFileSync, directoryStep: .committedDirectorySync, fullStep: .committedFullSync, hooks: hooks)
        try hooks.before(.finalValidation)
        let committed = try readBaseline()
        defer { _ = Darwin.close(committed.snapshotFD) }
        guard committed.identity.snapshotBytes == bytes, committed.identity.markerBytes == committedBytes,
              committed.identity.device == publishedIdentity.st_dev, committed.identity.inode == publishedIdentity.st_ino else { throw IntentFileStoreError.inconsistent }
        acknowledged = committed.identity
        blocked = false
    }
    /// Caller owns the returned snapshot descriptor, including on validation-only reads.
    private func readBaseline() throws -> Baseline {
        guard markerFD >= 0 else { throw IntentFileStoreError.closed }
        let entries = try directories.entries()
        try privacy(fd: directories.store, name: nil, apply: false)
        try privacy(fd: markerFD, name: "transaction.json", apply: false)
        let markerBytes = try read(markerFD, name: "transaction.json", limit: IntentTransactionMarker.maximumBytes)
        let marker = try IntentTransactionMarker.decode(markerBytes)
        guard marker.phase == .committed, !entries.contains("snapshot.pending") else { throw IntentFileStoreError.pendingRecovery }
        let fd = try directories.openFile("snapshot.json")
        do {
            try privacy(fd: fd, name: "snapshot.json", apply: false)
            let snapshotBytes = try read(fd, name: "snapshot.json", limit: IntentSnapshotCodec.maximumBytes)
            let snapshot: IntentSnapshot
            do { snapshot = try IntentSnapshotCodec.decode(snapshotBytes) }
            catch { throw IntentFileStoreError.invalidEncoding }
            guard marker.matches(snapshot), try read(markerFD, name: "transaction.json", limit: IntentTransactionMarker.maximumBytes) == markerBytes else { throw IntentFileStoreError.inconsistent }
            let info = try IntentStoreDirectories.information(fd)
            return Baseline(snapshotFD: fd, snapshot: snapshot,
                            identity: PairIdentity(markerBytes: markerBytes, snapshotBytes: snapshotBytes, device: info.st_dev, inode: info.st_ino))
        } catch { _ = Darwin.close(fd); throw error }
    }
    private func read(_ fd: Int32, name: String, limit: Int) throws -> Data {
        try directories.verifyFile(fd, name: name)
        let size = try IntentStoreDirectories.information(fd).st_size
        guard size > 0, size <= limit else { throw IntentFileStoreError.invalidEncoding }
        var bytes = [UInt8](repeating: 0, count: Int(size) + 1), offset = 0
        while offset < bytes.count {
            let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress!.advanced(by: offset), $0.count - offset, off_t(offset)) }
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw IntentFileStoreError.unavailable }
            if count == 0 { break }
            offset += count
        }
        guard offset == size, try IntentStoreDirectories.information(fd).st_size == size else { throw IntentFileStoreError.invalidFiles }
        try directories.verifyFile(fd, name: name)
        return Data(bytes.prefix(offset))
    }
    private func write(_ bytes: Data, to fd: Int32, writeStep: IntentFileOperation,
                       truncateStep: IntentFileOperation, hooks: IntentFileHooks) throws {
        try hooks.before(writeStep)
        var offset = 0
        while offset < bytes.count {
            let count = bytes.withUnsafeBytes { pwrite(fd, $0.baseAddress!.advanced(by: offset), $0.count - offset, off_t(offset)) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw IntentFileStoreError.unavailable }
            offset += count
        }
        try hooks.before(truncateStep)
        try status { ftruncate(fd, off_t(bytes.count)) }
    }
    private func status(_ call: () -> Int32) throws {
        while call() != 0 {
            guard errno == EINTR else { throw IntentFileStoreError.unavailable }
        }
    }
    private func sync(_ fd: Int32, fileStep: IntentFileOperation, directoryStep: IntentFileOperation,
                      fullStep: IntentFileOperation, initializeAncestors: Bool = false, hooks: IntentFileHooks) throws {
        try hooks.before(fileStep); try status { fsync(fd) }
        try hooks.before(directoryStep); try status { fsync(directories.store) }
        if initializeAncestors {
            // Existence is not a durability baseline: an interrupted initializer may have made these.
            try hooks.before(.pendingSupportSync); try status { fsync(directories.support) }
            try hooks.before(.pendingLibrarySync); try status { fsync(directories.library) }
        }
        try hooks.before(fullStep); try status { fcntl(fd, F_FULLFSYNC) }
    }
    static func verifyBackupExclusion(_ value: Bool?) throws {
        guard value == true else { throw IntentFileStoreError.unavailable }
    }
    static func verifyCompleteProtection(_ value: String?) throws {
        guard value == FileProtectionType.complete.rawValue else { throw IntentFileStoreError.unavailable }
    }
    private func privacy(fd: Int32, name: String?, apply: Bool) throws {
        try directories.verifyIdentity()
        if let name { try directories.verifyFile(fd, name: name) }
        let url = name.map { directories.location.storeURL.appendingPathComponent($0) } ?? directories.location.storeURL
        do {
            // Simulator lacks complete-protection metadata. Device builds never bypass it.
            // https://developer.apple.com/forums/thread/780632
            #if os(iOS) && !targetEnvironment(simulator)
            if apply { try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path) }
            let value = try FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey]
            try Self.verifyCompleteProtection((value as? FileProtectionType)?.rawValue ?? value as? String)
            #endif
            if apply {
                var mutableURL = url, values = URLResourceValues()
                values.isExcludedFromBackup = true
                try mutableURL.setResourceValues(values)
            }
            // A fresh URL avoids accepting cached metadata; unsupported setters may silently do nothing.
            try Self.verifyBackupExclusion(URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup)
        } catch { throw IntentFileStoreError.unavailable }
        try directories.verifyIdentity()
        if let name { try directories.verifyFile(fd, name: name) }
    }
}

private final class IntentStoreDirectories {
    let location: IntentStoreLocation
    private(set) var library: Int32 = -1, support: Int32 = -1, store: Int32 = -1
    private let hooks: IntentFileHooks
    init(_ location: IntentStoreLocation, create: Bool, hooks: IntentFileHooks) throws {
        self.location = location; self.hooks = hooks
        library = lookup(.libraryOpen) { Darwin.open(location.trustedLibrary.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard library >= 0 else { throw IntentFileStoreError.unavailable }
        do {
            try Self.validateDirectory(library, privateMode: false)
            support = try child(parent: library, name: "Application Support", create: create, privateMode: false)
            store = try child(parent: support, name: location.directoryName, create: create, privateMode: true)
            try verifyIdentity()
        } catch { closeDescriptors(); throw error }
    }
    deinit { closeDescriptors() }
    private func closeDescriptors() { try? close() }
    func close() throws {
        let descriptors = [store, support, library]
        store = -1; support = -1; library = -1
        var failed = false
        for fd in descriptors where fd >= 0 { if Darwin.close(fd) != 0 { failed = true } }
        if failed { throw IntentFileStoreError.unavailable }
    }
    private func child(parent: Int32, name: String, create: Bool, privateMode: Bool) throws -> Int32 {
        var info = stat()
        if lookup(statPoint(name), { fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) }) != 0 {
            guard errno == ENOENT else { throw lookupError() }
            guard create else { throw IntentFileStoreError.uninitialized }
            if mkdirat(parent, name, 0o700) != 0, errno != EEXIST { throw lookupError() }
        } else if info.st_mode & S_IFMT != S_IFDIR {
            throw IntentFileStoreError.invalidFiles
        }
        let fd = lookup(name == "Application Support" ? .supportOpen : .storeOpen) { openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else { throw lookupError() }
        do { try Self.validateDirectory(fd, privateMode: privateMode); return fd }
        catch { _ = Darwin.close(fd); throw error }
    }
    private func lookupError(locked: Bool = false) -> IntentFileStoreError {
        switch errno {
        case ENOENT: .inconsistent
        case ELOOP, ENOTDIR: .invalidFiles
        case EWOULDBLOCK where locked: .busy
        default: .unavailable
        }
    }
    private func statPoint(_ name: String) -> IntentFileLookup {
        switch name {
        case "Application Support": .supportStat
        case "transaction.json": .markerStat
        case "snapshot.json": .snapshotStat
        case "snapshot.pending": .temporaryStat
        default: .storeStat
        }
    }
    private func lookup(_ point: IntentFileLookup, _ call: () -> Int32) -> Int32 {
        if let failure = hooks.lookupFailure(point) { errno = failure; return -1 }
        return call()
    }
    static func information(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw IntentFileStoreError.unavailable }
        return info
    }
    private static func validateDirectory(_ fd: Int32, privateMode: Bool) throws {
        let info = try information(fd)
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              privateMode ? info.st_mode & 0o7777 == 0o700 : info.st_mode & 0o022 == 0 else { throw IntentFileStoreError.invalidFiles }
    }
    func verifyIdentity() throws {
        try Self.validateDirectory(library, privateMode: false)
        try Self.validateDirectory(support, privateMode: false)
        try Self.validateDirectory(store, privateMode: true)
        var named = stat()
        guard lookup(.libraryStat, { lstat(location.trustedLibrary.path, &named) }) == 0 else { throw lookupError() }
        guard Self.same(named, try Self.information(library)) else { throw IntentFileStoreError.invalidFiles }
        try compare(parent: library, name: "Application Support", fd: support)
        try compare(parent: support, name: location.directoryName, fd: store)
    }
    private static func same(_ lhs: stat, _ rhs: stat) -> Bool { lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino }
    private func compare(parent: Int32, name: String, fd: Int32) throws {
        var named = stat()
        guard lookup(statPoint(name), { fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) }) == 0 else { throw lookupError() }
        guard Self.same(named, try Self.information(fd)) else { throw IntentFileStoreError.invalidFiles }
    }
    func verifyFile(_ fd: Int32, name: String) throws {
        try verifyIdentity()
        let info = try Self.information(fd)
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o7777 == 0o600, info.st_nlink == 1,
              info.st_dev == (try Self.information(store)).st_dev else { throw IntentFileStoreError.invalidFiles }
        try compare(parent: store, name: name, fd: fd)
    }
    func openFile(_ name: String, locked: Bool = false) throws -> Int32 {
        var info = stat()
        guard lookup(statPoint(name), { fstatat(store, name, &info, AT_SYMLINK_NOFOLLOW) }) == 0 else { throw lookupError() }
        guard info.st_mode & S_IFMT == S_IFREG else { throw IntentFileStoreError.invalidFiles }
        let fd = lookup(locked ? .markerOpen : .snapshotOpen) { openat(store, name, (locked ? O_RDWR | O_EXLOCK : O_RDONLY) | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else { throw lookupError(locked: locked) }
        do { try verifyFile(fd, name: name); return fd }
        catch { _ = Darwin.close(fd); throw error }
    }
    func entries() throws -> Set<String> {
        try verifyIdentity()
        let scan = openat(store, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard scan >= 0 else { throw IntentFileStoreError.unavailable }
        guard let directory = fdopendir(scan) else { _ = Darwin.close(scan); throw IntentFileStoreError.unavailable }
        defer { closedir(directory) }
        var result = Set<String>()
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else { throw IntentFileStoreError.unavailable }
                return result
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            guard ["transaction.json", "snapshot.json", "snapshot.pending"].contains(name) else { throw IntentFileStoreError.invalidFiles }
            result.insert(name)
        }
    }
}
