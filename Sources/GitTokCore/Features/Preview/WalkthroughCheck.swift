import Foundation

/// Availability only. It cannot create an action or authorize a paid request.
public enum NewWalkthroughAvailability: Equatable, Sendable {
    case checking, eligible, refused, expired, paused
    public var message: String {
        switch self {
        case .checking: "Checking new walkthrough availability…"
        case .eligible: "A new walkthrough may be available. Creating one is not available in this version."
        case .refused: "A new walkthrough is not available right now. You can keep reading sources."
        case .expired: "This availability check has expired. Check again when you’re ready."
        case .paused: "Availability checking paused. You can try again when you’re ready."
        }
    }
}

/// Captured only after a successful independent source response, including unchanged paid display.
@MainActor struct WalkthroughCheckSource {
    let revision: UUID
    let identity: WalkthroughSourceIdentity
    let isCurrent: @MainActor () -> Bool
    init?(revision: UUID, preview: RepoPreview, address: RepoAddress, isCurrent: @escaping @MainActor () -> Bool) {
        guard let route = try? WalkthroughRequest(address),
              let identity = try? WalkthroughSourceIdentity(adviceSource: preview, request: route) else { return nil }
        self.revision = revision; self.identity = identity; self.isCurrent = isCurrent
    }
}

@MainActor final class WalkthroughCheckOperation {
    let id = UUID()
    let route: WalkthroughRoute
    let selectionStamp: WalkthroughSelectionStamp
    var action: WalkthroughActionIdentity { selectionStamp.action }
    let session: WalkthroughResolverSession
    let source: WalkthroughCheckSource
    let deadline: Int64
    let isCurrent: @MainActor () -> Bool
    let receive: @MainActor (NewWalkthroughAvailability) -> Void
    var task: Task<Void, Never>?
    var watchdog: Task<Void, Never>?
    var expiry: Task<Void, Never>?
    var retiring = false
    var pending: VerifiedWalkthroughAdvice?
    var acknowledged: AcknowledgedWalkthroughAdvice?
    var expectedHighWater: Int64 = .min
    init(route: WalkthroughRoute, selectionStamp: WalkthroughSelectionStamp, session: WalkthroughResolverSession,
         source: WalkthroughCheckSource, deadline: Int64, isCurrent: @escaping @MainActor () -> Bool,
         receive: @escaping @MainActor (NewWalkthroughAvailability) -> Void) {
        self.route = route; self.selectionStamp = selectionStamp; self.session = session; self.source = source
        self.deadline = deadline; self.isCurrent = isCurrent; self.receive = receive
    }
}

#if DEBUG && targetEnvironment(simulator)
/// One fixed, pre-write failure after a typed advice response in the isolated offline app.
final class OfflineAdviceCaptureFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var used = false
    func arm() { lock.withLock { if !used { armed = true } } }
    func disarm() { lock.withLock { armed = false } }
    func before(_ step: IntentFileOperation) throws {
        let fail = lock.withLock {
            guard armed, !used, step == .pendingWrite else { return false }
            used = true; armed = false; return true
        }
        if fail { throw IntentFileStoreError.unavailable }
    }
}
#endif
