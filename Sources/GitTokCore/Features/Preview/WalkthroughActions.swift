import Foundation

/// Storage ownership only. A saved action is not authorization to dispatch a request.
actor WalkthroughActions {
    typealias Clock = @Sendable () throws -> Int64
    typealias KeyFactory = @Sendable () throws -> WalkthroughActionKey
    typealias FileOperationHook = @Sendable (IntentFileOperation) throws -> Void

    private let clock: Clock
    private let monotonic: @Sendable () -> Int64
    private let makeKey: KeyFactory
    private let beforeFileOperation: FileOperationHook
    private var started = false
    private var store: IntentFileStore?

    private init(clock: @escaping Clock, monotonic: @escaping @Sendable () -> Int64, makeKey: @escaping KeyFactory, beforeFileOperation: @escaping FileOperationHook) {
        self.clock = clock; self.monotonic = monotonic; self.makeKey = makeKey; self.beforeFileOperation = beforeFileOperation
    }
    static func initializeEmpty(at location: IntentStoreLocation, clock: @escaping Clock = wallTimeMilliseconds,
                                monotonic: @escaping @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) },
                                makeKey: @escaping KeyFactory = { try WalkthroughActionKey(UUID().uuidString) },
                                beforeFileOperation: @escaping FileOperationHook = { _ in }) async throws -> WalkthroughActions {
        let owner = WalkthroughActions(clock: clock, monotonic: monotonic, makeKey: makeKey, beforeFileOperation: beforeFileOperation)
        try await owner.start(at: location, initialize: true)
        return owner
    }
    static func openExisting(at location: IntentStoreLocation, clock: @escaping Clock = wallTimeMilliseconds,
                                monotonic: @escaping @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) },
                             makeKey: @escaping KeyFactory = { try WalkthroughActionKey(UUID().uuidString) },
                             beforeFileOperation: @escaping FileOperationHook = { _ in }) async throws -> WalkthroughActions {
        let owner = WalkthroughActions(clock: clock, monotonic: monotonic, makeKey: makeKey, beforeFileOperation: beforeFileOperation)
        try await owner.start(at: location, initialize: false)
        return owner
    }
    private func start(at location: IntentStoreLocation, initialize: Bool) throws {
        guard !started else { throw IntentFileStoreError.closed }
        started = true
        try Task.checkCancellation()
        // Construct descriptor ownership and non-Sendable hooks only inside this actor.
        let hooks = IntentFileHooks(before: beforeFileOperation)
        store = try initialize ? IntentFileStore.initializeEmpty(at: location, now: clock(), hooks: hooks)
                               : IntentFileStore.openExisting(at: location, hooks: hooks)
    }
    func readCurrent(scope: WalkthroughScope, request: WalkthroughRequest) throws -> StoredWalkthroughIntent? {
        try readSelection(scope: scope, request: request)?.saved
    }
    func readSelection(scope: WalkthroughScope, request: WalkthroughRequest) throws -> AcknowledgedWalkthroughSelection? {
        try Task.checkCancellation()
        return try requireStore().readSelection(scope: scope, request: request)
    }
    func prepare(scope: WalkthroughScope, request: WalkthroughRequest) throws -> StoredWalkthroughIntent {
        try prepareSelection(scope: scope, request: request).saved
    }
    func prepareSelection(scope: WalkthroughScope, request: WalkthroughRequest) throws -> AcknowledgedWalkthroughSelection {
        try Task.checkCancellation()
        let store = try requireStore()
        if let selected = try store.readSelection(scope: scope, request: request) { return selected }
        return try store.prepareSelection(scope: scope, request: request, now: clock(), makeKey: makeKey)
    }
    func prepareSubmission(scope: WalkthroughScope, request: WalkthroughRequest,
                           key: WalkthroughActionKey) throws -> WalkthroughSubmissionStatus {
        try Task.checkCancellation()
        let store = try requireStore()
        return try store.prepareSubmission(scope: scope, request: request, key: key, now: clock())
    }
    /// Persist an already-received fact under its captured identity, even when its caller is cancelled.
    func recordReceipt(scope: WalkthroughScope, request: WalkthroughRequest, key: WalkthroughActionKey,
                       observation: WalkthroughReceiptObservation) throws -> WalkthroughReceiptStatus {
        let store = try requireStore()
        return try store.recordReceipt(scope: scope, request: request, key: key, observation: observation, now: clock())
    }
    /// Capture complete historical advice even after cancellation; never publish a selection.
    func recordAdvice(_ advice: VerifiedWalkthroughAdvice) throws -> AcknowledgedWalkthroughAdvice {
        try requireStore().recordAdvice(advice, now: clock())
    }
    #if DEBUG && targetEnvironment(simulator)
    func recordAdvice(_ advice: VerifiedWalkthroughAdvice, offlineFailure: OfflineAdviceCaptureFailure?) throws -> AcknowledgedWalkthroughAdvice {
        // Scope the fixed cut to this actor turn; a concurrent receipt cannot consume it.
        offlineFailure?.arm(); defer { offlineFailure?.disarm() }
        return try recordAdvice(advice)
    }
    #endif
    /// Storage only. The owner must separately establish live explicit consent before integration.
    func prepareSuccessor(_ advice: AcknowledgedWalkthroughAdvice) throws -> StoredSuccessorSelection {
        try Task.checkCancellation()
        return try requireStore().prepareSuccessor(advice, now: clock(), monotonic: monotonic(), makeKey: makeKey)
    }
    func close() throws {
        guard let store else { return }
        self.store = nil // Permanent even when descriptor close throws. Cancellation cannot skip cleanup.
        try store.close()
    }
    private func requireStore() throws -> IntentFileStore {
        guard let store else { throw IntentFileStoreError.closed }
        return store
    }
    private static func wallTimeMilliseconds() throws -> Int64 {
        guard let value = Int64(exactly: (Date().timeIntervalSince1970 * 1000).rounded(.towardZero)) else {
            throw WalkthroughIntentError.arithmeticOverflow
        }
        return value
    }
}
