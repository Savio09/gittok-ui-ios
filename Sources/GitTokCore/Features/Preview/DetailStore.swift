import Foundation
import Observation

/// Source browsing remains available while durable walkthrough composition is disabled.
@MainActor @Observable public final class DetailStore {
    public private(set) var preview: RepoPreview?
    public private(set) var isLoading = false
    public private(set) var error: String?
    public private(set) var isRefreshing = false
    public private(set) var refreshError: String?
    public private(set) var walkthroughProgress: String?
    public private(set) var walkthroughMessage: String?
    public private(set) var preparationPaused = false
    private let api: any RepositoryAPI
    private var generation = UUID()
    private var loadedAddress: RepoAddress?
    public init(api: any RepositoryAPI) { self.api = api }
    public func cancel() {
        generation = UUID()
        if isLoading && preview == nil { error = "Preview loading paused. Please try again." }
        isLoading = false; isRefreshing = false
    }
    public func loadIfNeeded(_ address: RepoAddress) async {
        guard loadedAddress != address else { return }
        await load(address)
    }
    public func load(_ address: RepoAddress) async {
        guard !Task.isCancelled else { return }
        if loadedAddress != address { preview = nil }
        loadedAddress = address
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
            preview = repo
        } catch {
            guard generation == token, !Task.isCancelled, !(error is CancellationError) else { return }
            if preview == nil { self.error = error.localizedDescription }
            else { refreshError = error.localizedDescription }
        }
    }
}
