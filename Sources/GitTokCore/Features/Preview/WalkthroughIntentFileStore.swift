import Darwin
import Foundation

struct IntentStoreLocation {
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
enum IntentFileLookup {
    case libraryOpen, libraryStat, supportOpen, supportStat, storeOpen, storeStat
    case markerOpen, markerStat, snapshotOpen, snapshotStat, temporaryStat
}
struct IntentFileHooks {
    var before: (IntentFileOperation) throws -> Void = { _ in }
    var lookupFailure: (IntentFileLookup) -> Int32? = { _ in nil }
}

struct StoredWalkthroughIntent {
    let key: WalkthroughActionKey
    let phase: WalkthroughActionPhase
    let receiptID: WalkthroughReceiptID?
}

/// Synchronous, non-Sendable resource. A future actor will be its sole owner.
final class IntentFileStore {
    private let directories: IntentStoreDirectories
    private var markerFD: Int32
    private init(directories: IntentStoreDirectories, markerFD: Int32) {
        self.directories = directories; self.markerFD = markerFD
    }
    deinit { if markerFD >= 0 { _ = Darwin.close(markerFD) } }

    static func initializeEmpty(at location: IntentStoreLocation, storeID: UUID = UUID(), now: Int64,
                                hooks: IntentFileHooks = IntentFileHooks()) throws -> IntentFileStore {
        try Task.checkCancellation()
        let bytes = try IntentSnapshotCodec.encode(IntentSnapshot(storeID: storeID, now: now))
        let snapshot = try IntentSnapshotCodec.decode(bytes)
        let directories = try IntentStoreDirectories(location, create: true, hooks: hooks)
        guard try directories.entries().isEmpty else {
            let existing = try openExisting(at: location, hooks: hooks)
            try existing.close()
            throw IntentFileStoreError.alreadyInitialized
        }
        try hooks.before(.createMarker)
        let fd = openat(directories.store, "transaction.json", O_RDWR | O_CREAT | O_EXCL | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw errno == EEXIST ? IntentFileStoreError.alreadyInitialized : .unavailable }
        let store = IntentFileStore(directories: directories, markerFD: fd)
        // No store escapes on failure; deinit closes descriptors without removing artifacts.
        guard try directories.entries() == ["transaction.json"] else { throw IntentFileStoreError.inconsistent }
        try hooks.before(.markerPrivacy)
        try store.privacy(fd: directories.store, name: nil, apply: true)
        try store.privacy(fd: fd, name: "transaction.json", apply: true)
        var marker = IntentTransactionMarker(schema: 1, storeID: snapshot.storeID, transactionID: UUID().uuidString,
                                             sequence: 0, checksum: snapshot.checksum!, phase: .pending)
        try store.write(try marker.encoded(), to: fd, writeStep: .pendingWrite, truncateStep: .pendingTruncate, hooks: hooks)
        try store.sync(fd, fileStep: .pendingFileSync, directoryStep: .pendingStoreSync, fullStep: .pendingFullSync,
                       initializeAncestors: true, hooks: hooks)
        try hooks.before(.createTemporary)
        var temporary = openat(directories.store, "snapshot.pending", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard temporary >= 0 else { throw IntentFileStoreError.unavailable }
        defer { if temporary >= 0 { _ = Darwin.close(temporary) } }
        try hooks.before(.temporaryPrivacy)
        try store.privacy(fd: temporary, name: "snapshot.pending", apply: true)
        try store.write(bytes, to: temporary, writeStep: .temporaryWrite, truncateStep: .temporaryTruncate, hooks: hooks)
        try store.sync(temporary, fileStep: .temporaryFileSync, directoryStep: .temporaryDirectorySync, fullStep: .temporaryFullSync, hooks: hooks)
        try directories.verifyFile(fd, name: "transaction.json")
        try directories.verifyFile(temporary, name: "snapshot.pending")
        guard try directories.entries() == ["transaction.json", "snapshot.pending"] else { throw IntentFileStoreError.inconsistent }
        try hooks.before(.renameSnapshot)
        guard renameat(directories.store, "snapshot.pending", directories.store, "snapshot.json") == 0 else { throw IntentFileStoreError.unavailable }
        try hooks.before(.snapshotPrivacy)
        try store.privacy(fd: temporary, name: "snapshot.json", apply: true)
        try store.sync(temporary, fileStep: .snapshotFileSync, directoryStep: .snapshotDirectorySync, fullStep: .snapshotFullSync, hooks: hooks)
        try hooks.before(.closeSnapshot)
        let published = temporary; temporary = -1
        guard Darwin.close(published) == 0 else { throw IntentFileStoreError.unavailable }
        marker.phase = .committed
        try store.write(try marker.encoded(), to: fd, writeStep: .committedWrite, truncateStep: .committedTruncate, hooks: hooks)
        try store.privacy(fd: fd, name: "transaction.json", apply: false)
        try store.sync(fd, fileStep: .committedFileSync, directoryStep: .committedDirectorySync, fullStep: .committedFullSync, hooks: hooks)
        try hooks.before(.finalValidation)
        _ = try store.readSnapshot()
        return store
    }
    static func openExisting(at location: IntentStoreLocation, hooks: IntentFileHooks = IntentFileHooks()) throws -> IntentFileStore {
        let directories = try IntentStoreDirectories(location, create: false, hooks: hooks)
        let entries = try directories.entries()
        guard !entries.isEmpty else { throw IntentFileStoreError.uninitialized }
        guard entries.contains("transaction.json") else { throw IntentFileStoreError.inconsistent }
        let store = IntentFileStore(directories: directories, markerFD: try directories.openFile("transaction.json", locked: true))
        _ = try store.readSnapshot()
        return store
    }
    func close() throws {
        guard markerFD >= 0 else { return }
        let fd = markerFD; markerFD = -1
        let markerClosed = Darwin.close(fd) == 0
        try directories.close()
        guard markerClosed else { throw IntentFileStoreError.unavailable }
    }
    func readCurrent(scope: WalkthroughScope, request: WalkthroughRequest) throws -> StoredWalkthroughIntent? {
        let snapshot = try readSnapshot()
        guard let row = snapshot.records.first(where: { $0.current && $0.scope == scope.digest && $0.owner == request.owner && $0.name == request.name }) else { return nil }
        return try StoredWalkthroughIntent(key: WalkthroughActionKey(row.key), phase: row.phase,
                                           receiptID: row.receiptID.map(WalkthroughReceiptID.init))
    }
    private func readSnapshot() throws -> IntentSnapshot {
        guard markerFD >= 0 else { throw IntentFileStoreError.closed }
        let entries = try directories.entries()
        try privacy(fd: directories.store, name: nil, apply: false)
        try privacy(fd: markerFD, name: "transaction.json", apply: false)
        let markerBytes = try read(markerFD, name: "transaction.json", limit: IntentTransactionMarker.maximumBytes)
        let marker = try IntentTransactionMarker.decode(markerBytes)
        guard marker.phase == .committed, !entries.contains("snapshot.pending") else { throw IntentFileStoreError.pendingRecovery }
        let fd = try directories.openFile("snapshot.json")
        defer { _ = Darwin.close(fd) }
        try privacy(fd: fd, name: "snapshot.json", apply: false)
        let snapshot: IntentSnapshot
        do { snapshot = try IntentSnapshotCodec.decode(read(fd, name: "snapshot.json", limit: IntentSnapshotCodec.maximumBytes)) }
        catch let error as IntentFileStoreError { throw error }
        catch { throw IntentFileStoreError.invalidEncoding }
        guard marker.matches(snapshot), try read(markerFD, name: "transaction.json", limit: IntentTransactionMarker.maximumBytes) == markerBytes else { throw IntentFileStoreError.inconsistent }
        return snapshot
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
