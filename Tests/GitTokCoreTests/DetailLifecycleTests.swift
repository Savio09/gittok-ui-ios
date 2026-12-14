import XCTest
@testable import GitTokCore

private actor SourceAPI: RepositoryAPI {
    let suspendAt: Int?
    let failAt: Int?
    private(set) var previews = 0
    private var response: CheckedContinuation<RepoPreview, any Error>?
    init(suspendAt: Int? = nil, failAt: Int? = nil) { self.suspendAt = suspendAt; self.failAt = failAt }
    func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
    func preview(_ address: RepoAddress) async throws -> RepoPreview {
        previews += 1
        if previews == failAt { throw APIError.http(503, "Source temporarily unavailable") }
        if previews == suspendAt { return try await withCheckedThrowingContinuation { response = $0 } }
        return try source()
    }
    func waitForSource() async { while response == nil { await Task.yield() } }
    func resolve() throws { response?.resume(returning: try source()); response = nil }
    private func source() throws -> RepoPreview {
        try Wire.decoder().decode(RepoPreview.self, from: Data(#"{"id":"o/r","owner":"o","name":"r","slug":"o/r","kind":"other","description":"Source","github_url":"https://github.com/o/r"}"#.utf8))
    }
}

@MainActor final class DetailLifecycleTests: XCTestCase {
    func testReturningToRetainedSourceDoesNotReloadOrPretendToPrepare() async throws {
        let api = SourceAPI(), store = DetailStore(api: api), address = try RepoAddress("o/r")
        await store.loadIfNeeded(address); store.cancel(); await store.loadIfNeeded(address)
        let count = await api.previews
        XCTAssertEqual(count, 1); XCTAssertNotNil(store.preview)
        XCTAssertNil(store.walkthroughMessage); XCTAssertNil(store.walkthroughProgress); XCTAssertFalse(store.preparationPaused)
        XCTAssertFalse(store.isLoading); XCTAssertFalse(store.isRefreshing); XCTAssertNil(store.error)
    }
    func testSameAddressRefreshFailureRetainsUsableSourceAndOriginalSnapshot() async throws {
        let api = SourceAPI(failAt: 2), store = DetailStore(api: api), address = try RepoAddress("o/r")
        await store.loadIfNeeded(address)
        let before = try IntentEncoding.encode(XCTUnwrap(store.preview))
        await store.load(address)
        XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(store.preview)), before)
        XCTAssertNil(store.error); XCTAssertNotNil(store.refreshError); XCTAssertFalse(store.isLoading); XCTAssertFalse(store.isRefreshing)
        store.cancel(); await store.loadIfNeeded(address)
        let count = await api.previews; XCTAssertEqual(count, 2)
        XCTAssertNil(store.walkthroughMessage)
    }
    func testSourceLessFailureRemainsVisibleAndExplicitRetryRecovers() async throws {
        let api = SourceAPI(failAt: 1), store = DetailStore(api: api), address = try RepoAddress("o/r")
        await store.loadIfNeeded(address)
        XCTAssertNil(store.preview); XCTAssertNotNil(store.error); XCTAssertNil(store.refreshError)
        await store.loadIfNeeded(address)
        var count = await api.previews; XCTAssertEqual(count, 1)
        await store.load(address)
        count = await api.previews; XCTAssertEqual(count, 2)
        XCTAssertNotNil(store.preview); XCTAssertNil(store.error); XCTAssertNil(store.walkthroughMessage)
    }
    func testCancellationOrderingPreservesUsableRefreshOrInitialPause() async throws {
        for suspendAt in [1, 2] {
            for frameworkFirst in [true, false] {
                let api = SourceAPI(suspendAt: suspendAt), store = DetailStore(api: api), address = try RepoAddress("o/r")
                if suspendAt == 2 { await store.loadIfNeeded(address) }
                let original = try store.preview.map(IntentEncoding.encode)
                let loading = Task { await store.load(address) }; await api.waitForSource()
                XCTAssertEqual(store.isLoading, suspendAt == 1); XCTAssertEqual(store.isRefreshing, suspendAt == 2)
                if !frameworkFirst { store.cancel() }
                loading.cancel(); try await api.resolve(); await loading.value
                if frameworkFirst { store.cancel() }
                await store.loadIfNeeded(address)
                let count = await api.previews; XCTAssertEqual(count, suspendAt)
                XCTAssertEqual(try store.preview.map(IntentEncoding.encode), original)
                XCTAssertEqual(store.error != nil, suspendAt == 1)
                XCTAssertNil(store.refreshError); XCTAssertFalse(store.isLoading); XCTAssertFalse(store.isRefreshing)
                XCTAssertNil(store.walkthroughMessage); XCTAssertNil(store.walkthroughProgress); XCTAssertFalse(store.preparationPaused)
            }
        }
    }
}
