import Foundation
import Observation

// Observation keeps request state separate from presentation.
// https://developer.apple.com/documentation/swiftui/managing-model-data-in-your-app
@MainActor @Observable public final class FeedStore {
    public private(set) var subtitle: String?
    public private(set) var mode: String?
    public private(set) var items: [RepoPreview] = []
    public private(set) var nextCursor: String?
    public private(set) var isLoading = false
    public private(set) var isLoadingMore = false
    public private(set) var error: String?
    public private(set) var paginationFailed = false
    private let api: any RepositoryAPI
    private var generation = UUID()
    public init(api: any RepositoryAPI) { self.api = api }
    public func refresh(mode: String? = nil) async {
        let token = UUID(); generation = token
        self.mode = mode
        isLoading = true; isLoadingMore = false; error = nil; paginationFailed = false
        defer { if generation == token { isLoading = false } }
        do {
            let page = try await api.feed(cursor: nil, mode: mode)
            try Task.checkCancellation()
            guard generation == token else { return }
            subtitle = page.subtitle.flatMap { $0.isEmpty ? nil : $0 }
            items = unique(page.items)
            nextCursor = page.nextCursor.flatMap { $0.isEmpty ? nil : $0 }
        } catch {
            guard generation == token, !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = RepositoryFailureMessage.message(for: error)
        }
    }
    public func loadMore() async {
        guard !isLoading, !isLoadingMore, let cursor = nextCursor else { return }
        let token = generation
        let activeMode = mode
        isLoadingMore = true; error = nil; paginationFailed = false
        defer { if generation == token { isLoadingMore = false } }
        do {
            let page = try await api.feed(cursor: cursor, mode: activeMode)
            try Task.checkCancellation()
            guard generation == token else { return }
            items = unique(items + page.items)
            nextCursor = page.nextCursor.flatMap { $0.isEmpty || $0 == cursor ? nil : $0 }
        } catch {
            guard generation == token, !Task.isCancelled, !(error is CancellationError) else { return }
            self.error = RepositoryFailureMessage.message(for: error)
            paginationFailed = true
            if case APIError.http(400, _) = error { nextCursor = nil }
        }
    }
    public func retry() async {
        if paginationFailed, nextCursor != nil { await loadMore() }
        else { await refresh(mode: mode) }
    }
    /// Clears in-memory feed items and cancels any in-flight refresh (used on sign-out).
    public func reset() {
        generation = UUID()
        subtitle = nil
        mode = nil
        items = []
        nextCursor = nil
        isLoading = false
        isLoadingMore = false
        error = nil
        paginationFailed = false
    }
    private func unique(_ repos: [RepoPreview]) -> [RepoPreview] {
        var slugs: Set<String> = []
        var identities: Set<Int64> = []
        return repos.filter { repo in
            let slug = repo.slug.lowercased()
            let identity = repo.githubId.flatMap { $0 > 0 ? $0 : nil }
            guard !slugs.contains(slug), identity.map({ !identities.contains($0) }) ?? true else { return false }
            slugs.insert(slug)
            if let identity { identities.insert(identity) }
            return true
        }
    }
}
