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
    public private(set) var newWalkthroughAvailability: NewWalkthroughAvailability?
    private var sourceObservation: WalkthroughCheckSource?
    var checkSelection: WalkthroughActionIdentity? { selectedIdentity?.action }
    var checkSource: WalkthroughCheckSource? {
        guard walkthroughDesiredActive, !sourceDenied, sourceCheck == .succeeded,
              let sourceObservation, sourceObservation.isCurrent(),
              sourceObservation.identity.githubID.map({ $0 > 0 }) == true else { return nil }
        return sourceObservation
    }
    public var canCheckNewWalkthrough: Bool { walkthroughOwner?.canCheckNewWalkthrough(self) == true }
    public var canResumeWalkthroughAccess: Bool { walkthroughOwner?.requiresAccessRecovery(self) == true }
    public func checkNewWalkthrough() { walkthroughOwner?.checkNewWalkthrough(self) }
    func receiveAvailability(_ result: NewWalkthroughAvailability) { newWalkthroughAvailability = result }
    private func invalidateCheck() {
        newWalkthroughAvailability = nil
        walkthroughOwner?.cancelCheck(self)
    }
    private var selectedIdentity: WalkthroughSelectedIdentity?
    private var acceptedPresentation: PaidWalkthroughPresentation?
    public private(set) var withdrawnWalkthroughPresentationToken: UUID?
    public private(set) var replacedWalkthroughPresentationToken: UUID?
    public var walkthroughPresentationToken: UUID? {
        guard preview?.isWalkthrough == true, let acceptedPresentation,
              selectedIdentity?.action == acceptedPresentation.identity.action,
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
    public private(set) var sourceDenied = false
    public private(set) var sourceRecoveryRequiresResume = false
    public private(set) var evidenceGeneration = UUID()
    public var evidenceAdmission: SourceEvidenceAdmission? {
        guard !sourceDenied, let previewIdentity else { return nil }
        return SourceEvidenceAdmission(generation: evidenceGeneration, fingerprint: previewIdentity)
    }
    public func mayPresentEvidence(_ repo: RepoPreview, admission: SourceEvidenceAdmission?) -> Bool {
        guard let admission, isEvidenceCurrent(admission), sourceIsCurrent(),
              sourceDemand.context.map({ $0.selected && $0.foreground }) ?? true else { return false }
        return previewIdentity == admission.fingerprint && PreviewEvidenceIdentity.digest(repo) == admission.fingerprint
    }
    public func isEvidenceCurrent(_ admission: SourceEvidenceAdmission) -> Bool {
        !sourceDenied && admission.generation == evidenceGeneration
    }
    /// Availability of the explicit account-consent control; execution rechecks live paid eligibility.
    public var canResumeAfterSourceRecovery: Bool {
        sourceRecoveryRequiresResume && !sourceDenied && sourcePreview != nil && !walkthroughIdentityMismatch
            && walkthroughDesiredActive && sourceIsCurrent() && (sourceDemand.context.map { $0.selected && $0.foreground } ?? true)
            && walkthroughOwner?.hasSourceRecoveryResumeAuthority(self) == true
    }
    private let unavailableMessage = "This repository preview is unavailable at this address."
    public private(set) var sourceCheck = SourceCheckState.retained
    public var sourceCheckMessage: String? { sourceCheck.message(showingWalkthrough: preview?.isWalkthrough == true) }
    private var sourceDemand = SourceReturnDemand()
    private var sourceIsCurrent: @MainActor () -> Bool = { true }
    private struct SourceRequest {
        let id = UUID()
        let cancellation = SourceRequestCancellation()
        let address: RepoAddress
        let automatic: Bool
        let context: SourceReadingContext?
        let isCurrent: @MainActor () -> Bool
    }
    private var sourceRequest: SourceRequest?
    private var sourceTask: Task<Void, Never>?
    private var pendingSource: SourceRequest?
    private var sourcePublicationIsCurrent: @MainActor () -> Bool = { true }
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
        guard walkthroughDesiredActive, !sourceDenied, !sourceRecoveryRequiresResume else { return }
        self.coordinator = coordinator; self.routeID = routeID
        if let loadedAddress { subscribe(loadedAddress) }
    }
    func suspendWalkthrough() {
        invalidateCheck()
        unsubscribe()
        if walkthroughOwner != nil { coordinator = nil; routeID = nil }
        if preview?.isWalkthrough == true { publish(sourcePreview, identity: sourcePreviewIdentity, cause: .suspension) }
    }
    func detachWalkthroughOwner() {
        evidenceGeneration = UUID()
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
        guard !sourceDenied else { return }
        let previous = walkthroughIdentityMismatch
        walkthroughIdentityMismatch = false
        if let selectedIdentity, let sourcePreview, let loadedAddress,
           let request = try? WalkthroughRequest(loadedAddress), request.sameRoute(as: selectedIdentity.action.request),
           let identity = try? WalkthroughSourceIdentity(sourcePreview, request: request) {
            let acceptedID = acceptedPresentation?.identity.action == selectedIdentity.action ? acceptedPresentation?.identity.githubID : nil
            walkthroughIdentityMismatch = identity.relationship(to: selectedIdentity.githubID ?? acceptedID) == .mismatch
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
        guard walkthroughDesiredActive, !sourceDenied, !sourceRecoveryRequiresResume, subscriptionID == nil, let coordinator, let routeID, coordinator.matchesRoute(routeID, address: address) else { return }
        let token = resolverGeneration
        subscriptionID = coordinator.subscribe(routeID: routeID, source: sourcePreview) { [weak self] update in
            guard let self, !self.sourceDenied, !self.sourceRecoveryRequiresResume, self.resolverGeneration == token, self.loadedAddress == address else { return }
            switch update {
            case .selected(let selected):
                self.observeSelection(selected)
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
                guard self.selectedIdentity?.action == identity.action else { return }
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
    /// Active subscriptions receive only their own read cohort's acknowledgment.
    func observeRetainedSelection(_ selected: WalkthroughSelectedIdentity) {
        guard subscriptionID == nil, selectedIdentity != nil else { return }
        observeSelection(selected)
    }
    /// Local selection projection only; it cannot clear recovery or grant observation demand.
    func observeSelection(_ selected: WalkthroughSelectedIdentity) {
        let changed = selectedIdentity?.action != selected.action
        selectedIdentity = selected
        if changed {
            invalidateCheck()
            walkthroughProgress = nil; walkthroughMessage = nil; preparationPaused = false
            if let accepted = acceptedPresentation, accepted.identity.action != selected.action {
                // Keep passive receipt identity for a later genuine historical Saved withdrawal.
                replacedWalkthroughPresentationToken = accepted.token
                if !sourceDenied { publish(sourcePreview, identity: sourcePreviewIdentity, cause: .identityProjection) }
            }
        }
        projectIdentity()
    }
    public func resumeWalkthrough() {
        guard !sourceDenied, !walkthroughIdentityMismatch else { return }
        if sourceRecoveryRequiresResume {
            guard canResumeAfterSourceRecovery, walkthroughOwner?.canResumeAfterSourceRecovery(self) == true else { return }
            sourceRecoveryRequiresResume = false
        }
        walkthroughOwner?.resume(self)
        guard let loadedAddress else { return }
        if subscriptionID == nil { subscribe(loadedAddress) }
        else if let subscriptionID { coordinator?.resume(subscriptionID: subscriptionID) }
    }
    public func cancel() {
        if walkthroughOwner != nil { walkthroughDesiredActive = false }
        suspendWalkthrough()
        cancelSource()
        if isLoading && preview == nil { error = sourceDenied ? unavailableMessage : "Preview loading paused. Please try again." }
        isLoading = false; isRefreshing = false
    }
    public func loadIfNeeded(_ address: RepoAddress) async {
        guard loadedAddress != address else { if !Task.isCancelled { subscribe(address) }; return }
        await load(address)
    }
    /// Context delivery is synchronous so departure fences precede any late network completion.
    public func updateSourceContext(_ address: RepoAddress, context: SourceReadingContext, isCurrent: @escaping @MainActor () -> Bool) {
        let old = sourceDemand.context
        if let old, old.readingIdentity != context.readingIdentity { evidenceGeneration = UUID() }
        let automatic = sourceDemand.update(context, eligible: isCurrent())
        sourceIsCurrent = isCurrent
        if old != context || !context.selected || !context.foreground || !isCurrent() { cancelSource() }
        guard context.selected, context.foreground, isCurrent(), let automatic else { return }
        if !automatic, loadedAddress == address { return }
        _ = requestSource(address, automatic: automatic)
    }
    public func cancelSourceIfInactive() {
        if !sourceIsCurrent() { cancelSource() }
    }
    private func cancelSource() {
        sourceObservation = nil; invalidateCheck()
        generation = UUID(); pendingSource = nil; sourceTask?.cancel()
        if isLoading && preview == nil { error = sourceDenied ? unavailableMessage : "Preview loading paused. Please try again." }
        isLoading = false; isRefreshing = false
        if sourceCheck == .checking { sourceCheck = .retained }
    }
    public func load(_ address: RepoAddress) async {
        guard !Task.isCancelled else { return }
        let activeID = sourceRequest?.id, pendingID = pendingSource?.id
        let id = requestSource(address, automatic: false)
        let owns = id != activeID && id != pendingID
        let cancellation = sourceRequest?.id == id ? sourceRequest?.cancellation : pendingSource?.cancellation
        await withTaskCancellationHandler {
            while sourceRequest?.id == id || pendingSource?.id == id {
                guard let task = sourceTask else { break }
                await task.value
            }
        } onCancel: { if owns { cancellation?.cancel() } }
    }
    @discardableResult private func requestSource(_ address: RepoAddress, automatic: Bool) -> UUID {
        if loadedAddress != address {
            cancelSource(); sourceDenied = false; sourceRecoveryRequiresResume = false; evidenceGeneration = UUID()
            selectedIdentity = nil; walkthroughIdentityMismatch = false; acceptedPresentation = nil
            unsubscribe(); publish(nil, identity: nil, cause: .initial); sourcePreview = nil; sourcePreviewIdentity = nil
            loadedAddress = address
        }
        if let request = sourceRequest, generation == request.id, request.address == address,
           request.context == sourceDemand.context, request.isCurrent(), !request.cancellation.isCancelled, sourceTask?.isCancelled == false { return request.id }
        if let pending = pendingSource, pending.address == address, pending.context == sourceDemand.context,
           !pending.cancellation.isCancelled, pending.isCurrent() { return pending.id }
        sourceObservation = nil; invalidateCheck()
        let request = SourceRequest(address: address, automatic: automatic, context: sourceDemand.context, isCurrent: sourceIsCurrent)
        if sourceTask != nil { pendingSource = request }
        else { startSource(request) }
        return request.id
    }
    private func currentSource(_ request: SourceRequest, allowCancelled: Bool = false) -> Bool {
        (allowCancelled || !request.cancellation.isCancelled) && generation == request.id && loadedAddress == request.address && request.isCurrent()
            && (request.context == nil || sourceDemand.context == request.context)
    }
    private func startSource(_ request: SourceRequest) {
        guard !request.cancellation.isCancelled, request.isCurrent(), request.context == sourceDemand.context, loadedAddress == request.address else { return }
        sourceRequest = request; generation = request.id
        error = nil; refreshError = nil; sourceCheck = .checking
        isLoading = preview == nil; isRefreshing = preview != nil
        if !request.automatic { subscribe(request.address) }
        sourceTask = Task { [self] in
            defer {
                if currentSource(request, allowCancelled: true) {
                    if Task.isCancelled || request.cancellation.isCancelled { sourceCheck = .retained; if preview == nil { error = sourceDenied ? unavailableMessage : "Preview loading paused. Please try again." } }
                    isLoading = false; isRefreshing = false
                }
                request.cancellation.retire()
                sourceTask = nil; sourceRequest = nil
                if let pending = pendingSource { pendingSource = nil; startSource(pending) }
            }
            do {
                try Task.checkCancellation()
                guard currentSource(request) else { return }
                let repo = try await api.preview(request.address)
                try Task.checkCancellation()
                guard currentSource(request) else { return }
                let identity = PreviewEvidenceIdentity.digest(repo)
                sourceDenied = false
                sourcePreview = repo; sourcePreviewIdentity = identity; sourceCheck = .succeeded
                let revision = UUID()
                sourceObservation = WalkthroughCheckSource(revision: revision, preview: repo, address: request.address, isCurrent: { [weak self] in
                    guard let self else { return false }
                    return self.sourceObservation?.revision == revision && self.currentSource(request)
                        && self.sourceCheck == .succeeded && !self.sourceDenied
                })
                guard currentSource(request) else { return }
                if request.automatic {
                    let accepted = acceptedPresentation
                    let paid = walkthroughPresentationToken != nil && withdrawnWalkthroughPresentationToken != accepted?.token
                    let conflict = accepted?.identity.githubID.map { id in repo.githubId.map { $0 > 0 && UInt64($0) != id } ?? false } ?? false
                    if paid && conflict {
                        publish(repo, identity: identity, cause: .identityProjection)
                        walkthroughIdentityMismatch = true
                        walkthroughMessage = "The saved walkthrough belongs to a different repository than this source preview. You can keep reading sources."
                    } else if !paid { publishSource(repo, identity: identity, request: request) }
                    projectIdentity()
                    if let subscriptionID { coordinator?.updateSourceLocally(subscriptionID: subscriptionID, source: repo) }
                } else {
                    publishSource(repo, identity: identity, request: request); projectIdentity()
                    if let subscriptionID { coordinator?.updateSource(subscriptionID: subscriptionID, source: repo) }
                }
            } catch {
                guard currentSource(request), !Task.isCancelled else { return }
                if error is CancellationError {
                    sourceCheck = .retained
                    if preview == nil { self.error = sourceDenied ? unavailableMessage : "Preview loading paused. Please try again." }
                    return
                }
                if case APIError.http(404, _) = error { denySource(); return }
                else { sourceCheck = .unverified }
                if preview == nil { self.error = sourceDenied ? unavailableMessage : RepositoryFailureMessage.message(for: error) }
                else if !request.automatic { refreshError = sourceCheckMessage }
            }
        }
        if let sourceTask { request.cancellation.install(sourceTask) }
    }
    private func denySource() {
        // Gate callbacks before subscription retirement; the receipt remains historical authority only.
        sourceDenied = true; sourceRecoveryRequiresResume = true; evidenceGeneration = UUID()
        sourcePreview = nil; sourcePreviewIdentity = nil
        publish(nil, identity: nil, cause: .sourceDenial)
        suspendWalkthrough()
        sourceCheck = .unavailable; error = unavailableMessage; refreshError = nil
    }
    private func publishSource(_ preview: RepoPreview, identity: String?, request: SourceRequest) {
        sourcePublicationIsCurrent = { [weak self] in self?.currentSource(request) == true }
        publish(preview, identity: identity, cause: .source)
    }
    /// Uses the current publication, so a delayed SwiftUI callback cannot bypass withdrawal reconciliation.
    public func updateSavedPreview(in preferences: DiscoveryPreferences, publication expected: PreviewPublication) {
        guard expected == publication, let preview else { return }
        switch publication.cause {
        case .source: guard sourcePublicationIsCurrent() else { return }
        case .accepted, .suspension: break
        case .initial, .identityProjection, .withdrawal, .sourceDenial: return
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
        withdrawnWalkthroughPresentationToken = accepted.token
        guard selectedIdentity?.action == withdrawal.action else { return }
        if preview?.isWalkthrough == true, previewIdentity == accepted.fingerprint {
            publish(sourcePreview, identity: sourcePreviewIdentity, cause: .withdrawal)
        } else { publication = PreviewPublication(.withdrawal) }
        walkthroughProgress = nil; preparationPaused = true
        walkthroughMessage = "This saved walkthrough is unavailable. You can keep reading sources."
    }

}
