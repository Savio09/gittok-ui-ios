import XCTest
@testable import GitTokCore

private let diagnosticMarker = "PRIVATE_DIAGNOSTIC /internal/source/file HTTP 503"
private struct FailureAPI: RepositoryAPI {
    let failure: any Error
    func feed(cursor: String?) async throws -> Feed { throw failure }
    func search(query: String, cursor: String?) async throws -> Feed { throw failure }
    func preview(_ address: RepoAddress) async throws -> RepoPreview { throw failure }
}
private actor PaginationFailureAPI: RepositoryAPI {
    private var calls = 0
    func feed(cursor: String?) async throws -> Feed {
        calls += 1
        if calls == 1 { return Feed(items: [], nextCursor: "next") }
        throw APIError.http(400, diagnosticMarker)
    }
    func preview(_ address: RepoAddress) async throws -> RepoPreview { throw APIError.invalidResponse }
}
private final class DescriptionProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    func read() -> String { lock.withLock { count += 1 }; return diagnosticMarker }
}
private struct DiagnosticFailure: LocalizedError {
    let probe: DescriptionProbe
    var errorDescription: String? { probe.read() }
}

@MainActor final class RepositoryFailureMessageTests: XCTestCase {
    func testActualHTTPFailureWithholdsBodyInAllBrowsingStores() async throws {
        let body = try JSONEncoder().encode(["error": diagnosticMarker])
        var response = Data("HTTP/1.1 503 Test\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: \(body.count)\r\n\r\n".utf8)
        response.append(body)
        let reply = response
        let server = try ResponseServer(closeAfterReply: true) { _ in reply }; defer { server.stop() }
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let api = APIClient(baseURL: server.url, session: session)
        // Typed diagnostics remain intact for classification; they are not UI copy.
        do { _ = try await api.feed(cursor: nil); XCTFail("expected status") }
        catch { XCTAssertEqual(error as? APIError, .http(503, diagnosticMarker)) }
        try await assertBrowsingCopy(api, expected: "GitTok is temporarily unavailable. Please try again later.")
    }
    func testUnknownErrorsDoNotConsultOrPublishDiagnosticDescriptions() async throws {
        let probe = DescriptionProbe()
        try await assertBrowsingCopy(FailureAPI(failure: DiagnosticFailure(probe: probe)), expected: "We couldn’t load this information. Please try again.")
        XCTAssertEqual(probe.calls, 0)
        try await assertBrowsingCopy(FailureAPI(failure: NSError(domain: "private.host", code: 71, userInfo: [NSLocalizedDescriptionKey: diagnosticMarker])), expected: "We couldn’t load this information. Please try again.")
    }
    func testLocalizedAPIErrorDoesNotExposeBodyOrTransportDiagnostics() {
        XCTAssertEqual(APIError.http(429, diagnosticMarker).localizedDescription, "Requests are temporarily limited. Wait a moment and try again.")
        XCTAssertEqual(APIError.transport(diagnosticMarker).localizedDescription, "We couldn’t connect to GitTok. Check your connection and try again.")
        XCTAssertEqual(APIError.decoding.localizedDescription, "We couldn’t read this response. Please try again.")
    }
    func testPaginationUsesSafeCopyWithoutLosingInvalidCursorHandling() async {
        let feed = FeedStore(api: PaginationFailureAPI())
        await feed.refresh(); XCTAssertEqual(feed.nextCursor, "next")
        await feed.loadMore()
        XCTAssertEqual(feed.error, "We couldn’t load this information. Please try again.")
        XCTAssertTrue(feed.paginationFailed); XCTAssertNil(feed.nextCursor)
        XCTAssertFalse(feed.isLoadingMore)
    }
    func testFixedCategoriesNeverEchoDiagnosticsOrStatusNumbers() {
        let cases: [(APIError, String)] = [
            (.http(401, diagnosticMarker), "Sign in to continue."),
            (.http(403, diagnosticMarker), "This information isn’t accessible right now."),
            (.http(404, diagnosticMarker), "This information is no longer available at this address."),
            (.http(408, diagnosticMarker), "This is taking longer than expected. Please try again."),
            (.http(504, diagnosticMarker), "This is taking longer than expected. Please try again."),
            (.http(502, diagnosticMarker), "GitTok is temporarily unavailable. Please try again later."),
            (.http(503, "GitHub temporarily unavailable"), "GitHub couldn’t provide repository data right now. Try again later."),
            (.http(307, diagnosticMarker), "We couldn’t load this information. Please try again."),
            (.http(999, diagnosticMarker), "We couldn’t load this information. Please try again."),
            (.invalidResponse, "We couldn’t read this response. Please try again."),
            (.invalidSearch, "Try a shorter search using ordinary text."),
            (.invalidRepository, "Enter a GitHub repository as owner/repository."),
            (.authenticationRequired, "Sign in to generate or reopen an account walkthrough."),
            (.untrustedAuthenticationOrigin, "Account walkthroughs are unavailable right now. You can still browse projects.")
        ]
        for (error, copy) in cases { XCTAssertEqual(error.localizedDescription, copy) }
        XCTAssertEqual(RepositoryFailureMessage.message(for: URLError(.timedOut)), "This is taking longer than expected. Please try again.")
        XCTAssertEqual(RepositoryFailureMessage.message(for: URLError(.notConnectedToInternet)), "We couldn’t connect to GitTok. Check your connection and try again.")
    }
    private func assertBrowsingCopy(_ api: any RepositoryAPI, expected: String) async throws {
        let feed = FeedStore(api: api); await feed.refresh()
        XCTAssertEqual(feed.error, expected)
        let search = RepositorySearchStore(api: api, debounce: .zero); search.query = "project"; await search.performRequest()
        XCTAssertEqual(search.error, expected)
        let detail = DetailStore(api: api); await detail.load(try RepoAddress("fixture/project"))
        XCTAssertEqual(detail.error, expected)
    }
}
