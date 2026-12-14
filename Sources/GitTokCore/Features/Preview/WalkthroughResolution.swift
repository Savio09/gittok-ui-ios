import Foundation

/// Built from trusted configuration and a captured account session, never browsing preferences.
struct WalkthroughResolverSession: Sendable {
    let owner: PreferenceOwner
    let sessionID: String
    let endpoint: WalkthroughEndpoint
    let scope: WalkthroughScope
    let epoch: UUID
    let eligible: Bool
    let token: @Sendable () async throws -> String?
    let isCurrent: @MainActor @Sendable () -> Bool
    init(owner: PreferenceOwner, sessionID: String, endpoint: WalkthroughEndpoint, deployment: String, realm: String,
         epoch: UUID = UUID(), eligible: Bool = true, token: @escaping @Sendable () async throws -> String?,
         isCurrent: @escaping @MainActor @Sendable () -> Bool = { true }) throws {
        guard !sessionID.isEmpty else { throw WalkthroughIntentError.invalidIdentity }
        self.owner = owner; self.sessionID = sessionID; self.endpoint = endpoint; self.epoch = epoch
        self.eligible = eligible; self.token = token; self.isCurrent = isCurrent
        scope = try WalkthroughScope(owner: owner, configuredBaseURL: endpoint.baseURL, deployment: deployment, realm: realm,
                                     allowHTTPForLoopback: endpoint.scheme == "http")
    }
}
struct WalkthroughRoute: Sendable {
    let id: UUID
    let generation: UUID
    let scope: WalkthroughScope
    let request: WalkthroughRequest
    init(id: UUID = UUID(), generation: UUID = UUID(), scope: WalkthroughScope, request: WalkthroughRequest) {
        self.id = id; self.generation = generation; self.scope = scope; self.request = request
    }
    var selection: WalkthroughSelection { WalkthroughSelection(scope: scope, request: request) }
}
struct WalkthroughFirstOpenCommand: Sendable {
    let id = UUID()
    let route: WalkthroughRoute
    init(route: WalkthroughRoute) { self.route = route }
}
enum WalkthroughUpdate: Sendable {
    case sourceOnly, preparing, pending, paused(String)
    case ready(RepoPreview, WalkthroughAcceptedIdentity), unavailable(WalkthroughWithdrawal)
    case selected(WalkthroughSelectedIdentity), identityMismatch
}
/// One acknowledged current selection, retained locally across same-binding suspension.
struct WalkthroughSelectedIdentity: Sendable {
    let action: WalkthroughActionIdentity
    let githubID: UInt64?
}
/// Concrete deterministic inputs for this resolver, not a replaceable storage/transport framework.
struct WalkthroughResolverEnvironment: Sendable {
    var wall: @Sendable () throws -> Int64 = {
        guard let value = Int64(exactly: (Date().timeIntervalSince1970 * 1000).rounded(.towardZero)) else { throw WalkthroughIntentError.arithmeticOverflow }
        return value
    }
    var monotonic: @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
    var sleep: @Sendable (Int64) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }
    var makeKey: WalkthroughActions.KeyFactory = { try WalkthroughActionKey(UUID().uuidString) }
    var beforeFileOperation: WalkthroughActions.FileOperationHook = { _ in }
    var urlSession: URLSession?
    var afterSubscriptionSelectionRead: @Sendable () async -> Void = {}
    var afterSelectionRead: @Sendable (AcknowledgedWalkthroughSelection?) async -> Void = { _ in }
    var beforeReopenStore: @Sendable () async -> Void = {}
    var afterDispatchGate: @Sendable () async throws -> Void = {}
    var afterReceiptEOF: @Sendable () -> Void = {}
    var afterReceiptCompletion: @Sendable () -> Void = {}
    var beforeResumeRetirement: (@Sendable () async -> Void)?
    var afterAdviceCompletion: @Sendable () -> Void = {}
    #if DEBUG && targetEnvironment(simulator)
    var adviceCaptureFailure: OfflineAdviceCaptureFailure?
    #endif
}
struct WalkthroughSelection: Hashable, Sendable {
    let scope: WalkthroughScope
    let request: WalkthroughRequest
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.scope == rhs.scope && lhs.request.sameRoute(as: rhs.request) }
    func hash(into hasher: inout Hasher) { hasher.combine(scope); hasher.combine(request.owner); hasher.combine(request.name) }
}
struct WalkthroughActionIdentity: Hashable, Sendable {
    let scope: WalkthroughScope
    let request: WalkthroughRequest
    let key: WalkthroughActionKey
    var selection: WalkthroughSelection { WalkthroughSelection(scope: scope, request: request) }
    init(selection: WalkthroughSelection, key: WalkthroughActionKey) {
        scope = selection.scope; request = selection.request; self.key = key
    }
}
struct WalkthroughSourceIdentity: Equatable, Sendable {
    enum Relationship { case unconfirmed, same, mismatch }
    let slug: String
    let githubID: Int64?
    init(_ source: RepoPreview, request: WalkthroughRequest) throws {
        slug = try ReceiptWireValidation.slug(source.slug)
        guard slug == request.owner + "/" + request.name, source.githubId == nil || source.githubId! > 0 else {
            throw WalkthroughReceiptWireFailure.binding
        }
        githubID = source.githubId
    }
    init(adviceSource source: RepoPreview, request: WalkthroughRequest) throws {
        try self.init(source, request: request)
        guard let githubID, githubID > 0,
              try ReceiptWireValidation.slug(source.owner + "/" + source.name) == slug else { throw WalkthroughIntentError.invalidIdentity }
    }
    func matches(_ saved: StoredWalkthroughIntent) -> Bool {
        if let expected = saved.request.successor?.expectedGitHubID {
            return githubID.map { $0 > 0 && UInt64($0) == expected } == true
                && relationship(to: saved.githubID) != .mismatch
        }
        return relationship(to: saved.githubID) != .mismatch
    }
    func relationship(to savedID: UInt64?) -> Relationship {
        guard let savedID, savedID > 0, savedID <= UInt64(Int64.max), let githubID else { return .unconfirmed }
        return savedID == UInt64(githubID) ? .same : .mismatch
    }
}
@MainActor final class WalkthroughOperation {
    let id = UUID()
    let selection: WalkthroughSelection
    let session: WalkthroughResolverSession
    let source: WalkthroughSourceIdentity
    let commands: [WalkthroughFirstOpenCommand]
    let deadline: Int64
    let resume: WalkthroughOwner.ResumeCommand?
    let resumeSubscriberID: UUID?
    var subscribers: Set<UUID> = []
    var action: WalkthroughActionIdentity?
    var posting = false
    var retiring = false
    var task: Task<Void, Never>?
    var watchdog: Task<Void, Never>?
    init(selection: WalkthroughSelection, session: WalkthroughResolverSession, source: WalkthroughSourceIdentity,
         commands: [WalkthroughFirstOpenCommand], deadline: Int64, resume: WalkthroughOwner.ResumeCommand? = nil, resumeSubscriberID: UUID? = nil) {
        self.selection = selection; self.session = session; self.source = source; self.commands = commands; self.deadline = deadline
        self.resume = resume; self.resumeSubscriberID = resumeSubscriberID
    }
}
@MainActor final class WalkthroughActionMemory {
    var saved: StoredWalkthroughIntent
    var snapshotSequence: UInt64 = 0
    var receiptID: WalkthroughReceiptID?
    var pending: WalkthroughReceiptObservation?
    var quarantined = false
    var replayCeiling: Int64
    init(saved: StoredWalkthroughIntent, ceiling: Int64) {
        self.saved = saved; receiptID = saved.receiptID; replayCeiling = ceiling
    }
}
