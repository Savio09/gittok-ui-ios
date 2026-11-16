import Foundation
import Observation

/// Public initialization is source-only; internal composition can observe durable walkthroughs.
@MainActor @Observable public final class DetailStore {
    public private(set) var preview: RepoPreview?
    /// Cached at publication, never recomputed by SwiftUI body evaluation. Nil cannot restore a cursor.
    public private(set) var previewIdentity: String?
    public private(set) var isLoading = false
    public private(set) var error: String?
    public private(set) var isRefreshing = false
    public private(set) var refreshError: String?
    public private(set) var walkthroughProgress: String?
    public private(set) var walkthroughMessage: String?
    public private(set) var preparationPaused = false
    private weak var walkthroughOwner: WalkthroughOwner?
    private var ownerRoute: WalkthroughOwner.Route?
    private(set) var walkthroughDesiredActive = false
    public var recoveryRequired: Bool {
        guard let ownerRoute else { return false }
        return walkthroughOwner?.recoveryRequired(for: ownerRoute) == true
    }
    public var walkthroughStorageFailure: WalkthroughOwner.Failure? { walkthroughOwner?.storageFailure(for: self) }
    public func retryWalkthroughStorage() async throws {
        guard let walkthroughOwner else { throw WalkthroughOwner.Failure.invalidTransition }
        try await walkthroughOwner.retryStorage(for: self)
    }
    func matchesWalkthroughAddress(_ address: RepoAddress) -> Bool { loadedAddress == address }
    private var coordinator: WalkthroughCoordinator?
    private var routeID: UUID?
    private var subscriptionID: UUID?
    private var resolverGeneration = UUID()
    private var sourcePreview: RepoPreview?
    private var sourcePreviewIdentity: String?
    private let api: any RepositoryAPI
    private var generation = UUID()
    private var loadedAddress: RepoAddress?
    public init(api: any RepositoryAPI) { self.api = api }
    init(api: any RepositoryAPI, coordinator: WalkthroughCoordinator, routeID: UUID) {
        self.api = api; self.coordinator = coordinator; self.routeID = routeID; walkthroughDesiredActive = true
    }
    init(api: any RepositoryAPI, owner: WalkthroughOwner, route: WalkthroughOwner.Route) {
        self.api = api; walkthroughOwner = owner; ownerRoute = route
    }
    public func setWalkthroughActive(_ active: Bool) {
        walkthroughDesiredActive = active
        if active { walkthroughOwner?.attach(self) }
        else { suspendWalkthrough() }
    }
    func attachWalkthrough(coordinator: WalkthroughCoordinator, routeID: UUID) {
        guard walkthroughDesiredActive else { return }
        self.coordinator = coordinator; self.routeID = routeID
        if let loadedAddress { subscribe(loadedAddress) }
    }
    func suspendWalkthrough() {
        unsubscribe()
        if walkthroughOwner != nil { coordinator = nil; routeID = nil }
        if preview?.isWalkthrough == true { preview = sourcePreview; previewIdentity = sourcePreviewIdentity }
    }
    func detachWalkthroughOwner() {
        suspendWalkthrough(); walkthroughOwner = nil; ownerRoute = nil; coordinator = nil; routeID = nil
    }
    private func unsubscribe() {
        resolverGeneration = UUID()
        if let subscriptionID { coordinator?.unsubscribe(subscriptionID) }
        subscriptionID = nil
        walkthroughProgress = nil; walkthroughMessage = nil; preparationPaused = false
    }
    private func subscribe(_ address: RepoAddress) {
        guard walkthroughDesiredActive, subscriptionID == nil, let coordinator, let routeID, coordinator.matchesRoute(routeID, address: address) else { return }
        let token = resolverGeneration
        subscriptionID = coordinator.subscribe(routeID: routeID, source: sourcePreview) { [weak self] update in
            guard let self, self.resolverGeneration == token, self.loadedAddress == address else { return }
            switch update {
            case .sourceOnly:
                self.walkthroughProgress = nil; self.walkthroughMessage = nil; self.preparationPaused = false
            case .preparing:
                self.walkthroughProgress = "Checking saved walkthrough…"; self.walkthroughMessage = nil; self.preparationPaused = false
            case .pending:
                self.walkthroughProgress = "Walkthrough preparation is in progress…"; self.walkthroughMessage = nil; self.preparationPaused = false
            case .paused(let message):
                self.walkthroughProgress = nil; self.walkthroughMessage = message; self.preparationPaused = true
            case .ready(let preview):
                self.preview = preview; self.previewIdentity = Self.evidenceIdentity(preview); self.walkthroughProgress = nil; self.walkthroughMessage = nil; self.preparationPaused = false
            }
        }
    }
    public func resumeWalkthrough() {
        walkthroughOwner?.resume(self)
        guard let loadedAddress else { return }
        if subscriptionID == nil { subscribe(loadedAddress) }
        else if let subscriptionID { coordinator?.resume(subscriptionID: subscriptionID) }
    }
    public func cancel() {
        if walkthroughOwner != nil { walkthroughDesiredActive = false }
        suspendWalkthrough()
        generation = UUID()
        if isLoading && preview == nil { error = "Preview loading paused. Please try again." }
        isLoading = false; isRefreshing = false
    }
    public func loadIfNeeded(_ address: RepoAddress) async {
        guard loadedAddress != address else { if !Task.isCancelled { subscribe(address) }; return }
        await load(address)
    }
    public func load(_ address: RepoAddress) async {
        guard !Task.isCancelled else { return }
        if loadedAddress != address { unsubscribe(); preview = nil; sourcePreview = nil; previewIdentity = nil; sourcePreviewIdentity = nil }
        if let coordinator, let routeID, !coordinator.matchesRoute(routeID, address: address) { unsubscribe() }
        loadedAddress = address
        subscribe(address)
        let token = UUID(); generation = token
        error = nil; refreshError = nil
        // DetailView checks blocking flags before preview. A refresh keeps retained source usable.
        isLoading = preview == nil; isRefreshing = preview != nil
        defer {
            if generation == token {
                if Task.isCancelled && preview == nil && error == nil { error = "Preview loading paused. Please try again." }
                isLoading = false; isRefreshing = false
            }
        }
        do {
            try Task.checkCancellation()
            let repo = try await api.preview(address)
            try Task.checkCancellation()
            guard generation == token else { return }
            let identity = Self.evidenceIdentity(repo)
            preview = repo; sourcePreview = repo; previewIdentity = identity; sourcePreviewIdentity = identity
            if let subscriptionID { coordinator?.updateSource(subscriptionID: subscriptionID, source: repo) }
        } catch {
            guard generation == token, !Task.isCancelled, !(error is CancellationError) else { return }
            if preview == nil { self.error = error.localizedDescription }
            else { refreshError = error.localizedDescription }
        }
    }
    private static func evidenceIdentity(_ preview: RepoPreview) -> String? {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(preview) else { return nil }
        return IntentEncoding.digest(data)
    }

}
