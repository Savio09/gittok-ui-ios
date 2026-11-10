import Foundation
import Observation

@MainActor @Observable public final class DetailStore {
    public private(set) var preview: RepoPreview?
    public private(set) var isLoading = false
    public private(set) var error: String?
    public private(set) var walkthroughProgress: String?
    public private(set) var walkthroughMessage: String?
    public private(set) var preparationPaused = false
    private let api: any RepositoryAPI
    private let maximumPolls: Int
    private let maximumDuration: Duration
    private let wait: @Sendable (Duration) async throws -> Void
    private var generation = UUID()
    private var loadedAddress: RepoAddress?
    private var isPreparingWalkthrough = false
    private static let unavailableMessage = "Walkthrough unavailable. You can still explore the source preview."
    public init(api: any RepositoryAPI) {
        self.api = api; maximumPolls = 120; maximumDuration = .seconds(180)
        wait = { try await Task.sleep(for: $0) }
    }
    init(api: any RepositoryAPI, maximumPolls: Int, maximumDuration: Duration = .seconds(180), wait: @escaping @Sendable (Duration) async throws -> Void) {
        self.api = api; self.maximumPolls = maximumPolls; self.maximumDuration = maximumDuration; self.wait = wait
    }
    public func cancel() {
        generation = UUID()
        if isLoading && preview == nil { error = "Preview loading paused. Please try again." }
        isLoading = false
        if isPreparingWalkthrough { preparationPaused = true; walkthroughMessage = nil }
        isPreparingWalkthrough = false
        walkthroughProgress = nil
    }
    /// A tab retains its preview, including an honest failed/source fallback.
    /// Returning to it must not automatically submit another paid generation.
    public func loadIfNeeded(_ address: RepoAddress) async {
        guard loadedAddress != address else { return }
        await load(address)
    }
    public func load(_ address: RepoAddress) async {
        loadedAddress = address; preparationPaused = false
        let token = UUID(); generation = token
        preview = nil; error = nil; walkthroughProgress = nil; walkthroughMessage = nil; isLoading = true
        defer {
            if generation == token {
                if Task.isCancelled && preview == nil && error == nil { error = "Preview loading paused. Please try again." }
                if Task.isCancelled && isPreparingWalkthrough {
                    preparationPaused = true; walkthroughMessage = nil
                }
                isPreparingWalkthrough = false
                isLoading = false; walkthroughProgress = nil
            }
        }
        do {
            let repo = try await api.preview(address)
            try Task.checkCancellation()
            guard generation == token else { return }
            preview = repo
            isPreparingWalkthrough = true
            isLoading = false
        } catch {
            guard generation == token, !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = error.localizedDescription
            return
        }
        // Source content remains usable during preparation. Structured children inherit
        // view-task cancellation; a separate deadline bounds even a slow poll response.
        // https://developer.apple.com/documentation/swift/taskgroup
        let deadline = maximumDuration
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.prepareWalkthrough(address, token: token) }
            group.addTask { try? await Task.sleep(for: deadline) }
            await group.next()
            group.cancelAll()
        }
        guard generation == token, !Task.isCancelled else { return }
        if walkthroughProgress != nil {
            walkthroughMessage = "The walkthrough is taking longer than expected. You can still explore the source preview."
        }
    }
    private func prepareWalkthrough(_ address: RepoAddress, token: UUID) async {
        guard generation == token, !Task.isCancelled else { return }
        guard let expectedSlug = preview?.slug else { return }
        let expectedGitHubID = preview?.githubId
        walkthroughProgress = "Preparing the walkthrough…"
        do {
            var job = try await api.startWalkthrough(address)
            var polls = 0
            while true {
                try Task.checkCancellation()
                guard generation == token else { return }
                if job.state == "ready", let accepted = job.preview, accepted.isWalkthrough, accepted.slug.lowercased() == expectedSlug.lowercased(),
                   expectedGitHubID == nil || accepted.githubId == nil || expectedGitHubID == accepted.githubId {
                    preview = accepted
                    isPreparingWalkthrough = false
                    walkthroughProgress = nil
                    return
                }
                guard job.isPending else {
                    isPreparingWalkthrough = false
                    walkthroughMessage = Self.unavailableMessage
                    walkthroughProgress = nil
                    return
                }
                guard polls < maximumPolls else {
                    isPreparingWalkthrough = false
                    walkthroughMessage = "The walkthrough is taking longer than expected. You can still explore the source preview."
                    walkthroughProgress = nil
                    return
                }
                walkthroughProgress = job.progressLabel
                try await wait(job.pollingDelay)
                try Task.checkCancellation()
                guard generation == token else { return }
                job = try await api.walkthrough(job.id)
                polls += 1
            }
        } catch {
            guard generation == token, !Task.isCancelled, !(error is CancellationError) else { return }
            isPreparingWalkthrough = false
            if let failure = error as? APIError,
               failure == .authenticationRequired || failure == .untrustedAuthenticationOrigin {
                walkthroughMessage = failure.localizedDescription
            } else {
                walkthroughMessage = Self.unavailableMessage
            }
            walkthroughProgress = nil
        }
    }
}
