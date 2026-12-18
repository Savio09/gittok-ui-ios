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
    public private(set) var createConfirmation: WalkthroughOwner.CreateConfirmation?
    private var creationID: UUID?
    public var isCreatingNewWalkthrough: Bool { creationID != nil }
    public var canCreateNewWalkthrough: Bool { !isCreatingNewWalkthrough && walkthroughOwner?.canCreateNewWalkthrough(self) == true }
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
    public func beginCreateConfirmation() -> WalkthroughOwner.CreateConfirmation? {
        guard !isCreatingNewWalkthrough else { return nil }
        if let old = createConfirmation { walkthroughOwner?.cancelCreateConfirmation(old) }
        createConfirmation = walkthroughOwner?.beginCreateConfirmation(self)
        return createConfirmation
    }
    public func cancelCreateConfirmation(_ confirmation: WalkthroughOwner.CreateConfirmation) {
        walkthroughOwner?.cancelCreateConfirmation(confirmation)
        if createConfirmation?.id == confirmation.id { createConfirmation = nil }
    }
    public func confirmNewWalkthrough(_ confirmation: WalkthroughOwner.CreateConfirmation) {
        guard createConfirmation?.id == confirmation.id, !isCreatingNewWalkthrough else { return }
        walkthroughOwner?.confirmNewWalkthrough(self, confirmation: confirmation)
        if createConfirmation?.id == confirmation.id { createConfirmation = nil }
    }
    func creationState(_ id: UUID, active: Bool) {
        if active { creationID = id }
        else if creationID == id { creationID = nil }
    }
    func receiveAvailability(_ result: NewWalkthroughAvailability) {
        if result != .eligible, let confirmation = createConfirmation { cancelCreateConfirmation(confirmation) }
        newWalkthroughAvailability = result
    }
    private func invalidateCheck(cancelCreation: Bool = true) {
        if let confirmation = createConfirmation { cancelCreateConfirmation(confirmation) }
        newWalkthroughAvailability = nil
        walkthroughOwner?.cancelCheck(self)
        if cancelCreation { walkthroughOwner?.cancelCreation(self) }
    }
    private var selectedIdentity: WalkthroughSelectedIdentity?
    private var acceptedPresentation: PaidWalkthroughPresentation?
    private var savedPresentations: [WalkthroughActionIdentity: PaidWalkthroughPresentation] = [:]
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
    private var sourceCopyOwner: SourceCopyOwner?
    private var savedSourceOrigin: SavedSourceOrigin?
    public func bindSourceCopies(_ owner: SourceCopyOwner, origin: SavedSourceOrigin? = nil) {
        guard sourceCopyOwner !== owner || savedSourceOrigin != origin else { return }
        let retainedIdentity = sourceCopyOwner?.retainedIdentity(for: self)
        cancelSource(); sourceCopyOwner?.unregister(self)
        sourceCopyOwner = owner; savedSourceOrigin = origin
        if !owner.register(self, origin: origin, retainedSource: sourcePreview, previousIdentity: retainedIdentity) { holdSourceCopy() }
    }
    private var sourcePreview: RepoPreview?
    private var sourcePreviewIdentity: String?
    private let api: any RepositoryAPI
    private var generation = UUID()
    public private(set) var sourceDenied = false
    public private(set) var sourceRecoveryRequiresResume = false
    public private(set) var evidenceGeneration = UUID()
    public var indexSelection: SourceIndexSelection? {
        guard sourceCheck == .succeeded, !sourceDenied, !walkthroughIdentityMismatch,
              let repo = sourcePreview, preview?.isWalkthrough == false, let id = repo.githubId, id > 0,
              repo.sourceTrace == nil, visibleCodeGuide == nil, let commit = repo.indexRevision, commit.utf8.count == 40,
              commit.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let address = try? RepoAddress(repo.slug) else { return nil }
        return SourceIndexSelection(address: address, id: id, commit: commit)
    }
    /// The Azure bridge never blocks a preview request. Re-read the public
    /// preview on a bounded schedule while this exact selection stays visible.
    public var pendingReaderID: Int64? {
        guard !sourceDenied, !walkthroughIdentityMismatch, sourceCheck == .succeeded || sourceCheck == .checking,
              preview?.isWalkthrough == false, preview?.readerPending == true,
              let id = preview?.githubId, id > 0 else { return nil }
        return id
    }
    public func observeReader(_ id: Int64) async {
        for delay in [20, 30, 45, 60, 75, 90] {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, pendingReaderID == id, sourceIsCurrent(),
                  let loadedAddress, let context = sourceDemand.context, context.selected, context.foreground else { return }
            guard !isRefreshing, !isLoading, !isCreatingNewWalkthrough, createConfirmation == nil else { continue }
            requestSource(loadedAddress, automatic: true)
        }
    }

    private var requestedIndexRefresh: SourceIndexSelection?
    public private(set) var indexFeedback: SourceIndexState?
    public func observeIndex(_ selection: SourceIndexSelection) async {
        func current() -> Bool {
            !Task.isCancelled && indexSelection == selection && sourceIsCurrent()
                && (sourceDemand.context.map { $0.selected && $0.foreground } ?? false)
        }
        guard current() else { return }
        guard requestedIndexRefresh != selection else {
            indexFeedback = .failed
            return
        }
        indexFeedback = nil
        do {
            for attempt in 0..<90 {
                if attempt > 0 { try await Task.sleep(for: .seconds(5)) }
                guard current() else { return }
                let state = try await api.sourceIndex(selection, start: attempt == 0)
                guard current() else { return }
                indexFeedback = state
                if state == .ready, let loadedAddress {
                    requestedIndexRefresh = selection
                    requestSource(loadedAddress, automatic: true)
                }
                if state != .preparing { return }
            }
            if current() { indexFeedback = .unavailable }
        } catch { if current() { indexFeedback = .unavailable } }
    }
    public var visibleRecording: RuntimeRecording? {
        guard sourceCheck == .succeeded, !sourceDenied, !walkthroughIdentityMismatch,
              let sourcePreview, let recording = sourcePreview.recording, recording.valid,
              sourcePreview.githubId == recording.repoId, sourcePreview.slug == recording.slug,
              let preview, preview.githubId == recording.repoId, preview.slug == recording.slug,
              !preview.isWalkthrough || preview.sourceContext?.commit == recording.commit else { return nil }
        return recording
    }
    public func recordingData(_ recording: RuntimeRecording, admission: SourceEvidenceAdmission?) async throws -> Data {
        func current() -> Bool {
            guard let preview, visibleRecording == recording else { return false }
            return mayPresentEvidence(preview, admission: admission)
        }
        guard current() else { throw CancellationError() }
        let bytes = try await api.recordingData(recording)
        try Task.checkCancellation()
        guard current() else { throw CancellationError() }
        return bytes
    }
    public var visibleCodeGuide: CodeGuide? {
        guard !sourceDenied, !walkthroughIdentityMismatch, let sourcePreview, let preview else { return nil }
        return CodeGuide.collection.first { guide in
            guide.matchesRevision(of: sourcePreview) && guide.matchesRevision(of: preview)
        }
    }
    public var visibleSourceTrace: SourceTrace? {
        guard !sourceDenied, !walkthroughIdentityMismatch, let sourcePreview,
              let trace = sourcePreview.sourceTrace, trace.matches(sourcePreview),
              let preview, trace.matches(preview) else { return nil }
        if preview.isWalkthrough && preview.sourceContext?.commit != trace.commit { return nil }
        return trace
    }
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
    func attachWalkthrough(coordinator: WalkthroughCoordinator, routeID: UUID, resume: WalkthroughOwner.ResumeCommand? = nil) {
        guard walkthroughDesiredActive, !sourceDenied, !sourceRecoveryRequiresResume || resume != nil else { return }
        self.coordinator = coordinator; self.routeID = routeID
        if let loadedAddress {
            if let subscriptionID, let resume { coordinator.resume(subscriptionID: subscriptionID, command: resume) }
            else { subscribe(loadedAddress, resume: resume) }
        }
    }
    func suspendWalkthrough() {
        invalidateCheck()
        unsubscribe()
        if walkthroughOwner != nil { coordinator = nil; routeID = nil }
        if preview?.isWalkthrough == true { publish(sourcePreview, identity: sourcePreviewIdentity, cause: .suspension) }
    }
    func detachWalkthroughOwner() {
        evidenceGeneration = UUID()
        selectedIdentity = nil; walkthroughIdentityMismatch = false; acceptedPresentation = nil; savedPresentations = [:]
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
            if let expected = selectedIdentity.action.request.successor?.expectedGitHubID {
                walkthroughIdentityMismatch = identity.githubID.map { $0 > 0 && UInt64($0) == expected } != true
                    || identity.relationship(to: selectedIdentity.githubID ?? acceptedID) == .mismatch
            } else { walkthroughIdentityMismatch = identity.relationship(to: selectedIdentity.githubID ?? acceptedID) == .mismatch }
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
    private func subscribe(_ address: RepoAddress, resume: WalkthroughOwner.ResumeCommand? = nil) {
        guard walkthroughDesiredActive, !sourceDenied, !sourceRecoveryRequiresResume || resume != nil, subscriptionID == nil, let coordinator, let routeID, coordinator.matchesRoute(routeID, address: address) else { return }
        let token = resolverGeneration
        subscriptionID = coordinator.subscribe(routeID: routeID, source: sourcePreview, resume: resume) { [weak self] update in
            guard let self, !self.sourceDenied, self.resolverGeneration == token, self.loadedAddress == address else { return }
            if case .selected(let selected) = update { self.observeSelection(selected); return }
            guard !self.sourceRecoveryRequiresResume else { return }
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
                guard self.retainSavedPresentation() else { return }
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
            invalidateCheck(cancelCreation: false) // The coordinator fences other selections; owned B must finish its handoff.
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
        if checkSelection?.request.version != 1, walkthroughOwner?.resume(self) == true { return }
        if sourceRecoveryRequiresResume {
            guard canResumeAfterSourceRecovery, walkthroughOwner?.canResumeAfterSourceRecovery(self) == true else { return }
            sourceRecoveryRequiresResume = false
        }
        if checkSelection?.request.version == 1 { walkthroughOwner?.resume(self) }
        guard let loadedAddress else { return }
        if subscriptionID == nil { subscribe(loadedAddress) }
        else if let subscriptionID { coordinator?.resume(subscriptionID: subscriptionID) }
    }
    func acknowledgeResume(_ action: WalkthroughActionIdentity, isCurrent: () -> Bool) {
        guard selectedIdentity?.action == action, !sourceDenied, isCurrent() else { return }
        let required = sourceRecoveryRequiresResume
        sourceRecoveryRequiresResume = false
        // The latch's own will-change observer can also retire the command synchronously.
        if !isCurrent() { sourceRecoveryRequiresResume = required }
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
        walkthroughOwner?.cancelResume(self)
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
            selectedIdentity = nil; walkthroughIdentityMismatch = false; acceptedPresentation = nil; savedPresentations = [:]
            unsubscribe(); publish(nil, identity: nil, cause: .initial); sourcePreview = nil; sourcePreviewIdentity = nil
            loadedAddress = address
        }
        if let request = sourceRequest, generation == request.id, request.address == address,
           request.context == sourceDemand.context, request.isCurrent(), !request.cancellation.isCancelled, sourceTask?.isCancelled == false { return request.id }
        if let pending = pendingSource, pending.address == address, pending.context == sourceDemand.context,
           !pending.cancellation.isCancelled, pending.isCurrent() { return pending.id }
        walkthroughOwner?.cancelResume(self)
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
        let copyTicket = sourceCopyOwner?.begin(self, address: request.address, retained: sourcePreview ?? preview,
                                               isCurrent: { [weak self] in self?.currentSource(request) == true })
        if sourceCopyOwner != nil && copyTicket == nil {
            holdSourceCopy(); sourceRequest = nil; isLoading = false; isRefreshing = false
            return
        }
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
                guard repo.presentation != SourceCopyPresentation.held else { throw APIError.decoding }
                if let sourceCopyOwner, let copyTicket, !sourceCopyOwner.succeeded(copyTicket, preview: repo) { throw CancellationError() }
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
                if case APIError.http(404, _) = error {
                    if let sourceCopyOwner, let copyTicket {
                        guard sourceCopyOwner.denied(copyTicket) else { return }
                    }
                    denySource(); return
                }
                else { sourceCheck = .unverified }
                if preview == nil { self.error = sourceDenied ? unavailableMessage : RepositoryFailureMessage.message(for: error) }
                else if !request.automatic { refreshError = sourceCheckMessage }
            }
        }
        if let sourceTask { request.cancellation.install(sourceTask) }
    }
    func holdSourceCopy() { denySource() }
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
        if publication.cause == .source, let sourceCopyOwner {
            sourceCopyOwner.updateSavedSource(self, preview: preview, preferences: preferences)
        } else { preferences.updateSaved(preview) }
        _ = retainSavedPresentation()
    }
    private func publish(_ preview: RepoPreview?, identity: String?, cause: PreviewPublication.Cause) {
        self.preview = preview; previewIdentity = identity; publication = PreviewPublication(cause)
    }
    /// Keep only the exact locally accepted descriptor that still matches registered Saved bytes.
    private func retainSavedPresentation() -> Bool {
        guard let walkthroughOwner else { return true }
        savedPresentations = savedPresentations.filter { walkthroughOwner.isStillSaved($0.value, for: self) }
        guard let accepted = acceptedPresentation, walkthroughOwner.isStillSaved(accepted, for: self) else { return true }
        if let old = savedPresentations[accepted.identity.action], old.fingerprint != accepted.fingerprint {
            return false // Never silently discard a second still-Saved fingerprint for this action.
        }
        guard savedPresentations[accepted.identity.action] != nil || savedPresentations.count < IntentSnapshotCodec.maximumRecords else { return false }
        savedPresentations[accepted.identity.action] = accepted
        return true
    }
    func withdraw(_ withdrawal: WalkthroughWithdrawal, preferences: DiscoveryPreferences? = nil, mayApply: () -> Bool = { true }) {
        guard mayApply() else { return }
        _ = retainSavedPresentation()
        let current = acceptedPresentation.flatMap { withdrawal.matches($0.identity) ? $0 : nil }
        let saved = savedPresentations[withdrawal.action].flatMap { withdrawal.matches($0.identity) ? $0 : nil }
        guard let accepted = current ?? saved else { return }
        // Saved reconciliation is independent of an already-emitted copied-token signal.
        if let preferences, preferences.owner == accepted.identity.owner {
            if let saved { preferences.withdrawPaidSnapshot(saved, source: sourcePreview) }
            guard mayApply() else { return }
            if let current, current.fingerprint != saved?.fingerprint { preferences.withdrawPaidSnapshot(current, source: sourcePreview) }
        }
        guard mayApply() else { return }
        guard withdrawnWalkthroughPresentationToken != accepted.token else { return }
        withdrawnWalkthroughPresentationToken = accepted.token
        guard current != nil, selectedIdentity?.action == withdrawal.action else { return }
        if preview?.isWalkthrough == true, previewIdentity == accepted.fingerprint {
            publish(sourcePreview, identity: sourcePreviewIdentity, cause: .withdrawal)
        } else { publication = PreviewPublication(.withdrawal) }
        walkthroughProgress = nil; preparationPaused = true
        walkthroughMessage = "This saved walkthrough is unavailable. You can keep reading sources."
    }

}
