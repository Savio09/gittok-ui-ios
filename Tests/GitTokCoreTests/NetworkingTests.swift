import XCTest
@testable import GitTokCore

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)
    static let lock = NSLock()
    nonisolated(unsafe) static var handlers: [String: Handler] = [:]
    static func register(_ handler: @escaping Handler) -> URL {
        let host = "\(UUID().uuidString.lowercased()).test"
        lock.withLock { handlers[host] = handler }
        return URL(string: "https://\(host)")!
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let handler = Self.lock.withLock { Self.handlers[request.url!.host!]! }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
final class NetworkingTests: XCTestCase {
    private func client(_ handler: @escaping StubProtocol.Handler) -> APIClient {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        return APIClient(baseURL: StubProtocol.register(handler), session: URLSession(configuration: config))
    }
    func testRepositorySearchEncodesQueryAndCursorAsSeparateParameters() async throws {
        let api = client { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let values = Dictionary(uniqueKeysWithValues: components.queryItems!.map { ($0.name, $0.value!) })
            XCTAssertEqual(request.url?.path, "/v1/repos/search")
            XCTAssertEqual(values, ["q": "C++ & language:Swift", "cursor": "a+/b=&?"])
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return (200, Data(#"{"items":[],"next_cursor":"next"}"#.utf8))
        }
        let page = try await api.search(query: "C++ & language:Swift", cursor: "a+/b=&?")
        XCTAssertEqual(page.nextCursor, "next")
    }
    func testHTTPErrorBodySurvivesBoundary() async {
        let api = client { _ in (429, Data(#"{"error":"Rate limit reached"}"#.utf8)) }
        do { _ = try await api.feed(cursor: nil); XCTFail("Expected HTTP error") }
        catch { XCTAssertEqual(error as? APIError, .http(429, "Rate limit reached")) }
    }
    func testMalformedSuccessIsDecodingFailure() async {
        let api = client { _ in (200, Data("not JSON".utf8)) }
        do { _ = try await api.feed(cursor: nil); XCTFail("Expected decoding error") }
        catch { XCTAssertEqual(error as? APIError, .decoding) }
    }
    func testTimeoutIsReadable() async {
        let api = client { _ in throw URLError(.timedOut) }
        do { _ = try await api.feed(cursor: nil); XCTFail("Expected transport error") }
        catch { XCTAssertEqual(error as? APIError, .transport("The server took too long. Try again.")) }
    }
    func testOpaquePaginationCursorIsEncoded() async throws {
        let cursor = "a+/b=&?"
        let api = client { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            guard components.queryItems?.first?.value == cursor else { throw APIError.invalidResponse }
            XCTAssertEqual(request.timeoutInterval, 20)
            XCTAssertEqual(request.url?.path, "/v1/feed")
            return (200, Data(#"{"items":[],"next_cursor":"next"}"#.utf8))
        }
        let page = try await api.feed(cursor: cursor)
        XCTAssertEqual(page.nextCursor, "next")
    }
    func testActualBackendFixturesDecodeAndPreserveAllSources() throws {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: Self.self)
        #endif
        let directory = try XCTUnwrap(bundle.url(forResource: "Fixtures", withExtension: nil))
        let feed = try Wire.decoder().decode(Feed.self, from: Data(contentsOf: directory.appendingPathComponent("feed.captured.json")))
        XCTAssertFalse(feed.items.isEmpty)
        let repo = try Wire.decoder().decode(RepoPreview.self, from: Data(contentsOf: directory.appendingPathComponent("preview.inferred.json")))
        let claims = (repo.sections ?? []).flatMap { $0.claims ?? [] }
        XCTAssertTrue(claims.contains { $0.status == .inferred })
        XCTAssertTrue(claims.contains { $0.allSources.count > 1 })
        XCTAssertEqual(repo.executionLabel, "Not executed")
        for name in ["preview.unknown", "preview.partial", "pocketbase__pocketbase.preview", "charmbracelet__glow.preview", "rack__rack.preview"] {
            _ = try Wire.decoder().decode(RepoPreview.self, from: Data(contentsOf: directory.appendingPathComponent(name+".json")))
        }
    }

    func testWalkthroughStartPostsEmptyJSONAndAcceptsQueuedResponse() async throws {
        let api = client { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/repos/o/r/walkthrough")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            return (202, Data(#"{"id":"job-1","state":"queued","stage":"Reading sources","poll_after_ms":700}"#.utf8))
        }
        let job = try await api.startWalkthrough(RepoAddress("o/r"))
        XCTAssertEqual(job.id, "job-1")
        XCTAssertEqual(job.state, "queued")
        XCTAssertEqual(job.pollAfterMs, 700)
    }
    func testWalkthroughLookupDecodesTerminalStateAndOptionalFields() async throws {
        let api = client { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v1/walkthroughs/job-1")
            return (200, Data(#"{"id":"job-1","state":"interrupted","poll_after_ms":0,"message":"The worker restarted."}"#.utf8))
        }
        let job = try await api.walkthrough("job-1")
        XCTAssertEqual(job.state, "interrupted")
        XCTAssertNil(job.preview)
        XCTAssertEqual(job.message, "The worker restarted.")
    }

}

extension NetworkingTests {
    func testSessionTokenOnlyReachesProtectedTrustedRequests() async throws {
        let base = StubProtocol.register { request in
            if request.url!.path == "/v1/feed" {
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return (200, Data(#"{"items":[]}"#.utf8))
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture.session.token")
            return (202, Data(#"{"id":"job-1","state":"queued","poll_after_ms":1000}"#.utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let auth = APIAuthentication(trustedOrigin: base) { "fixture.session.token" }
        let api = APIClient(baseURL: base, session: URLSession(configuration: configuration), authentication: auth)
        _ = try await api.feed(cursor: nil)
        _ = try await api.startWalkthrough(RepoAddress("o/r"))
        _ = try await api.walkthrough("job-1")
    }
    func testEditedBackendCannotRequestOrReceiveSessionToken() async {
        let base = StubProtocol.register { _ in XCTFail("Untrusted request dispatched"); return (500, Data()) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let auth = APIAuthentication(trustedOrigin: URL(string:"https://trusted.test")!) {
            XCTFail("Untrusted origin requested token"); return "fixture.session.token"
        }
        let api = APIClient(baseURL:base, session:URLSession(configuration:configuration),authentication:auth)
        do { _ = try await api.startWalkthrough(RepoAddress("o/r")); XCTFail("Expected origin rejection") }
        catch { XCTAssertEqual(error as? APIError, .untrustedAuthenticationOrigin) }
    }
    func testAuthenticationOriginAndTokenBounds() async {
        for origin in ["http://api.test", "https://api.test/path", "https://user:password@api.test", "https://api.test?query=1"] {
            let auth=APIAuthentication(trustedOrigin:URL(string:origin)!) { XCTFail("Invalid configured origin requested token"); return "token" }
            do { _ = try await auth.authorization(for:URL(string:"https://api.test/v1/walkthroughs/job")!);XCTFail("Expected origin rejection") }
            catch {XCTAssertEqual(error as? APIError,.untrustedAuthenticationOrigin)}
        }
        for token in [nil, "", "bad\r\nheader", String(repeating:"a",count:16*1024+1)] as [String?] {
            let auth=APIAuthentication(trustedOrigin:URL(string:"https://api.test")!) { token }
            do { _ = try await auth.authorization(for:URL(string:"https://api.test/v1/walkthroughs/job")!);XCTFail("Expected token rejection") }
            catch {XCTAssertEqual(error as? APIError,.authenticationRequired)}
        }
    }
}

extension NetworkingTests {
    func testProtectedUnauthorizedResponseExplainsSignIn() async throws {
        let api = client { _ in (401, Data(#"{"error":"Unauthorized"}"#.utf8)) }
        do { _ = try await api.walkthrough("receipt"); XCTFail("Expected sign-in error") }
        catch { XCTAssertEqual(error as? APIError, .authenticationRequired) }
    }
    func testTrustedOriginComparesSchemeHostAndEffectivePort() async throws {
        let auth = APIAuthentication(trustedOrigin: URL(string: "https://API.test")!) { "fixture.token" }
        let trusted = try await auth.authorization(for: URL(string: "https://api.test:443/v1/walkthroughs/x")!) // gitleaks:allow -- reserved .test URL, not a credential
        XCTAssertEqual(trusted, "Bearer fixture.token")
        for raw in ["http://api.test/x", "https://api.test:444/x", "https://api.test.attacker.test/x", "https://api.test@attacker.test/x"] {
            do { _ = try await auth.authorization(for: URL(string: raw)!); XCTFail("Unexpected trust: \(raw)") }
            catch { XCTAssertEqual(error as? APIError, .untrustedAuthenticationOrigin) }
        }
        let local = APIAuthentication(trustedOrigin: URL(string: "http://127.0.0.1:8080")!, allowHTTPForLoopback: true) { "fixture.token" }
        let localToken = try await local.authorization(for: URL(string: "http://127.0.0.1:8080/v1/walkthroughs/x")!)
        XCTAssertEqual(localToken, "Bearer fixture.token")
    }
}
