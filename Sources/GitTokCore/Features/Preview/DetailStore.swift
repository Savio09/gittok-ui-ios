import Foundation
import Observation

/// Public initialization is source-only; internal composition can observe durable walkthroughs.
@MainActor @Observable public final class DetailStore {
    public private(set) var preview: RepoPreview?
    /// Cached at publication, never recomputed by SwiftUI body evaluation. Nil cannot restore a cursor.
    public private(set) var previewIdentity: String?
    public private(set) var publication = PreviewPublication(.initial)
    public private(set) var isLoading = false
    public private(set) var error: String?
    public private(set) var isRefreshing = false
    public private(set) var refreshError: String?
    public private(set) var walkthroughProgress: String?
    public private(set) var walkthroughMessage: String?
    public private(set) var preparationPaused = false
    public private(set) var walkthroughIdentityMismatch = false
    private var selectedIdentity: WalkthroughSelectedIdentity?
    private var acceptedPresentation: PaidWalkthroughPresentation?
    public private(set) var withdrawnWalkthroughPresentationToken: UUID?
    public var walkthroughPresentationToken: UUID? {
        guard preview?.isWalkthrough == true, let acceptedPresentation,
              previewIdentity == acceptedPresentation.fingerprint else { return nil }
        return acceptedPresentation.token
    }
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
        if preview?.isWalkthrough == true { publish(sourcePreview, identity: sourcePreviewIdentity, cause: .suspension) }
    }
    func detachWalkthroughOwner() {
        selectedIdentity = nil; walkthroughIdentityMismatch = false; acceptedPresentation = nil
        suspendWalkthrough(); walkthroughOwner = nil; ownerRoute = nil; coordinator = nil; routeID = nil
    }
    private func unsubscribe() {
        resolverGeneration = UUID()
        if let subscriptionID { coordinator?.unsubscribe(subscriptionID) }
        subscriptionID = nil
        walkthroughProgress = nil; walkthroughMessage = nil; preparationPaused = false
        projectIdentity()
    }
    /// Re-evaluate only the held source and acknowledged selection. Suspension
    /// and source refresh cannot grant a request or discover an unread action.
    private func projectIdentity() {
        let previous = walkthroughIdentityMismatch
        walkthroughIdentityMismatch = false
        if let selectedIdentity, let sourcePreview, let loadedAddress,
           let request = try? WalkthroughRequest(loadedAddress), request == selectedIdentity.action.selection.request,
           let identity = try? WalkthroughSourceIdentity(sourcePreview, request: request) {
            walkthroughIdentityMismatch = identity.relationship(to: selectedIdentity.githubID) == .mismatch
        }
        if walkthroughIdentityMismatch {
            // Only a displaced paid presentation needs a new publication. Rechecking an already
            // displayed source must preserve its withdrawal or genuine-source provenance.
            if preview?.isWalkthrough == true {
                publish(sourcePreview, identity: sourcePreviewIdentity, cause: .identityProjection)
            }
            walkthroughProgress = nil; preparationPaused = false
            walkthroughMessage = "The saved walkthrough belongs to a different repository than this source preview. You can keep reading sources."
        } else if previous {
            walkthroughProgress = nil; preparationPaused = true
            walkthroughMessage = "Source preview changed. Resume to check the saved walkthrough."
        }
    }
    private func subscribe(_ address: RepoAddress) {
        guard walkthroughDesiredActive, subscriptionID == nil, let coordinator, let routeID, coordinator.matchesRoute(routeID, address: address) else { return }
        let token = resolverGeneration
        subscriptionID = coordinator.subscribe(routeID: routeID, source: sourcePreview) { [weak self] update in
            guard let self, self.resolverGeneration == token, self.loadedAddress == address else { return }
            switch update {
            case .selected(let selected):
                self.selectedIdentity = selected; self.projectIdentity()
            case .identityMismatch:
                self.projectIdentity()
            case .sourceOnly:
                self.walkthroughProgress = nil; self.walkthroughMessage = nil; self.preparationPaused = false
            case .preparing:
                guard !self.walkthroughIdentityMismatch else { return }
                self.walkthroughProgress = "Checking saved walkthrough…"; self.walkthroughMessage = nil; self.preparationPaused = false
            case .pending:
                self.walkthroughProgress = "Walkthrough preparation is in progress…"; self.walkthroughMessage = nil; self.preparationPaused = false
            case .paused(let message):
                self.walkthroughProgress = nil; self.walkthroughMessage = message; self.preparationPaused = true
            case .ready(let preview, let identity):
                guard let fingerprint = PreviewEvidenceIdentity.digest(preview) else { return }
                let old = self.acceptedPresentation
                let token = old?.identity == identity && old?.fingerprint == fingerprint ? old!.token : UUID()
                self.acceptedPresentation = PaidWalkthroughPresentation(identity: identity, fingerprint: fingerprint, token: token)
                self.publish(preview, identity: fingerprint, cause: .accepted); self.walkthroughProgress = nil; self.walkthroughMessage = nil; self.preparationPaused = false
            case .unavailable(let withdrawal):
                self.walkthroughProgress = nil; self.preparationPaused = true
                if !self.walkthroughIdentityMismatch { self.walkthroughMessage = "This saved walkthrough is unavailable. You can keep reading sources." }
                self.withdraw(withdrawal)
            }
        }
    }
    public func resumeWalkthrough() {
        guard !walkthroughIdentityMismatch else { return }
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
        if loadedAddress != address {
            selectedIdentity = nil; walkthroughIdentityMismatch = false; acceptedPresentation = nil
            unsubscribe(); publish(nil, identity: nil, cause: .initial); sourcePreview = nil; sourcePreviewIdentity = nil
        }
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
            let identity = PreviewEvidenceIdentity.digest(repo)
            sourcePreview = repo; sourcePreviewIdentity = identity; publish(repo, identity: identity, cause: .source)
            projectIdentity()
            if let subscriptionID { coordinator?.updateSource(subscriptionID: subscriptionID, source: repo) }
        } catch {
            guard generation == token, !Task.isCancelled, !(error is CancellationError) else { return }
            if preview == nil { self.error = error.localizedDescription }
            else { refreshError = error.localizedDescription }
        }
    }
    /// Uses the current publication, so a delayed SwiftUI callback cannot bypass withdrawal reconciliation.
    public func updateSavedPreview(in preferences: DiscoveryPreferences, publication expected: PreviewPublication) {
        guard expected == publication, let preview else { return }
        switch publication.cause {
        case .source, .accepted, .suspension: break
        case .initial, .identityProjection, .withdrawal: return
        }
        if let owner = acceptedPresentation?.identity.owner, preferences.owner != owner { return }
        preferences.updateSaved(preview)
    }
    private func publish(_ preview: RepoPreview?, identity: String?, cause: PreviewPublication.Cause) {
        self.preview = preview; previewIdentity = identity; publication = PreviewPublication(cause)
    }
    func withdraw(_ withdrawal: WalkthroughWithdrawal, preferences: DiscoveryPreferences? = nil, mayApply: () -> Bool = { true }) {
        guard mayApply(), let accepted = acceptedPresentation, withdrawal.matches(accepted.identity),
              withdrawnWalkthroughPresentationToken != accepted.token else { return }
        if let preferences, preferences.owner == accepted.identity.owner {
            preferences.withdrawPaidSnapshot(accepted, source: sourcePreview)
        }
        guard mayApply() else { return }
        if preview?.isWalkthrough == true, previewIdentity == accepted.fingerprint {
            publish(sourcePreview, identity: sourcePreviewIdentity, cause: .withdrawal)
        } else { publication = PreviewPublication(.withdrawal) }
        walkthroughProgress = nil; preparationPaused = true
        walkthroughMessage = "This saved walkthrough is unavailable. You can keep reading sources."
        withdrawnWalkthroughPresentationToken = accepted.token
    }

}
