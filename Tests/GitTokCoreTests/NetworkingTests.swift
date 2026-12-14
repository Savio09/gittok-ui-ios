import XCTest
@testable import GitTokCore

private final class StubProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)
    enum Proof: Sendable { case automatic, missing, value(String), recording }
    static let lock = NSLock()
    nonisolated(unsafe) static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) static var proofs: [String: Proof] = [:]
    static func register(host: String = "\(UUID().uuidString.lowercased()).test", proof: Proof = .automatic, _ handler: @escaping Handler) -> URL {
        lock.withLock { handlers[host] = handler; proofs[host] = proof }
        return URL(string: "https://\(host)")!
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (handler, proof) = Self.lock.withLock { (Self.handlers[request.url!.host!]!, Self.proofs[request.url!.host!]!) }
            let (status, data) = try handler(request)
            var headers = ["Content-Type": "application/json"]
            switch proof {
            case .automatic: headers["GitTok-Receipt-SHA256"] = IntentEncoding.digest(data)
            case .recording: headers["Content-Type"] = "video/mp4"
            case .missing: break
            case .value(let value): headers["GitTok-Receipt-SHA256"] = value
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
final class NetworkingTests: XCTestCase {
    func testTraceHighlightsAndTestCitationsUseOneRevision() throws {
        let sha = String(repeating: "a", count: 40)
        let json = #"""
        {
          "repo_id": 42, "slug": "o/r", "commit": "\#(sha)", "title": "Write", "tracked": 2,
          "indexed": 2, "partial": false, "unresolved_or_external": 1,
          "blocks": [
            {"path":"lib.py","title":"Print","symbol":"write","explanation":"Write text",
             "start":7,"end":8,"code":"    def write():\n        send()","focus_start":8,"focus_end":8,
             "contribution":"Compare outputs.","test":{"path":"tests/t.py","symbol":"test_write","start":2,"end":5,
              "code":"def test_write():\n    send()\n    write()\n    assert sent","call_line":4}},
            {"path":"out.py","title":"Send","symbol":"send","explanation":"Send text",
             "start":1,"end":1,"code":"def send(): pass"}
          ]
        }
        """#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let trace = try decoder.decode(SourceTrace.self, from: Data(json.utf8))
        let block = trace.blocks[0]
        XCTAssertEqual(block.excerpt.displayLines, ["def write():", "    send()"])
        XCTAssertEqual(block.excerpt.highlightedLines, 8...8)
        XCTAssertEqual(block.test?.excerpt?.highlightedLines, 4...4)
        XCTAssertEqual(block.test?.excerpt?.displayLines[2], "    write()")
        XCTAssertEqual(block.contribution, "Compare outputs.")
        XCTAssertEqual(trace.testCitation(block)?.absoluteString, "https://github.com/o/r/blob/\(sha)/tests/t.py#L2-L5")
        XCTAssertEqual(trace.citation(block)?.fragment, "L7-L8")
        XCTAssertNil(trace.blocks[1].excerpt.highlightedLines)
        XCTAssertNil(trace.testCitation(trace.blocks[1]))
        let invalid = json.replacingOccurrences(of: "tests/t.py", with: "../t.py")
            .replacingOccurrences(of: #""focus_end":8"#, with: #""focus_end":9"#)
            .replacingOccurrences(of: #""call_line":4"#, with: #""call_line":6"#)
        let bad = try decoder.decode(SourceTrace.self, from: Data(invalid.utf8))
        XCTAssertNil(bad.testCitation(bad.blocks[0]))
        XCTAssertNil(bad.blocks[0].excerpt.highlightedLines)
        XCTAssertNil(bad.blocks[0].test?.excerpt)
    }

    func testRecordingRecognizesOnlySupportedInteractions() {
        func recording(_ scenario: String) -> RuntimeRecording {
            RuntimeRecording(id: String(repeating: "1", count: 64), repoId: 199115298,
                slug: "taniarascia/mvc", commit: String(repeating: "a", count: 40),
                scenario: scenario, capturedAt: "2026-12-06T23:00:00Z",
                durationMs: 4000, mediaBytes: 1000, mediaSha256: String(repeating: "b", count: 64))
        }
        XCTAssertTrue(recording("todo-persistence-v1").valid)
        XCTAssertEqual(recording("todo-persistence-v1").observedScenario, .todoPersistence)
        XCTAssertEqual(recording("2048-arrow-v1").observedScenario, .tileMove)
        XCTAssertFalse(recording("unreviewed-example").valid)
    }

    func testRecordingBindsAccountToConfiguredPathAndChecksDeliveredBytes() async throws {
        let data = Data("recording fixture".utf8)
        let recording = RuntimeRecording(id: String(repeating: "b", count: 64), repoId: 7, slug: "o/game",
            commit: String(repeating: "a", count: 40), scenario: "2048-arrow-v1", capturedAt: "2026-12-02T20:00:00Z",
            durationMs: 3417, mediaBytes: data.count, mediaSha256: IntentEncoding.digest(data))
        let origin = StubProtocol.register(proof: .recording) { request in
            XCTAssertEqual(request.url?.path, "/app/v1/repos/o/game/recordings/" + recording.id)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-GitTok-Playback"), "1")
            return (200, data)
        }
        let base = origin.appendingPathComponent("app")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let browse = APIClient(baseURL: base, session: URLSession(configuration: config))
        let trusted = browse.withRecordingAccount(configuredBaseURL: base) { "fixture" }
        let received = try await trusted.recordingData(recording)
        XCTAssertEqual(received, data)
        let wrong = browse.withRecordingAccount(configuredBaseURL: origin.appendingPathComponent("other")) {
            XCTFail("Credential requested for another deployment"); return nil
        }
        do { _ = try await wrong.recordingData(recording); XCTFail("Wrong path accepted") }
        catch { XCTAssertEqual(error as? APIError, .untrustedAuthenticationOrigin) }
        let corrupt = StubProtocol.register(proof: .recording) { _ in (200, Data(repeating: 0, count: data.count)) }
        let corruptAPI = APIClient(baseURL: corrupt, session: URLSession(configuration: config))
            .withRecordingAccount(configuredBaseURL: corrupt) { "fixture" }
        do { _ = try await corruptAPI.recordingData(recording); XCTFail("Modified MP4 accepted") }
        catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
    }
    private func client(_ handler: @escaping StubProtocol.Handler) -> APIClient {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        return APIClient(baseURL: StubProtocol.register(handler), session: URLSession(configuration: config))
    }
    private let key = try! WalkthroughActionKey("0123456789abcdef")
    private func protectedClient(proof: StubProtocol.Proof = .automatic, _ handler: @escaping StubProtocol.Handler) throws -> APIClient {
        let base = StubProtocol.register(proof: proof, handler)
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        return APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: base), session: URLSession(configuration: config),
            authentication: APIAuthentication(trustedOrigin: base) { "fixture.token" }, beforeProtectedDispatch: { try Task.checkCancellation() })
    }
    func testBrowsingConstructionCannotDispatchPaidRequest() async throws {
        let api = client { _ in XCTFail("browsing client dispatched paid request"); return (202, Data(#"{"id":"receipt","state":"queued"}"#.utf8)) }
        do { _ = try await api.startWalkthrough(WalkthroughRequest(RepoAddress("o/r")), actionKey: key); XCTFail("missing protected authority accepted") }
        catch { XCTAssertEqual(error as? APIError, .authenticationRequired) }
    }
    @MainActor func testDetailLoadingUsesPublicSourceOnly() async throws {
        let api = client { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertTrue(request.url!.path.hasSuffix("/preview"))
            if request.httpMethod == "POST" { return (200, Data(#"{"id":"receipt","state":"failed"}"#.utf8)) }
            return (200, Data(#"{"id":"o/r","owner":"o","name":"r","slug":"o/r","kind":"other","description":"source","github_url":"https://github.com/o/r"}"#.utf8))
        }
        let store = DetailStore(api: api)
        await store.load(try RepoAddress("o/r"))
        XCTAssertNotNil(store.preview); XCTAssertNil(store.walkthroughMessage); XCTAssertFalse(store.preparationPaused)
    }
    func testStagingCanWakeUpDuringOnePublicRead() async throws {
        let requests = CoordinatorBox(0)
        let base = StubProtocol.register(host: "gittok-api-staging.onrender.com") { request in
            requests.change { $0 += 1 }
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(request.timeoutInterval, 55)
            return (200, Data(#"{"items":[]}"#.utf8))
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let deployment = try XCTUnwrap(APIClient.stagingBrowsingConfiguration(for: base))
        XCTAssertEqual(deployment.timeoutIntervalForResource, 60)
        XCTAssertNil(APIClient.stagingBrowsingConfiguration(for: base.appendingPathComponent("other")))
        let api = APIClient(baseURL: base, session: URLSession(configuration: config))
        _ = try await api.search(query: "colorama", cursor: nil)
        XCTAssertEqual(requests.read(), 1)
    }

    func testRepositorySearchEncodesQueryAndCursorAsSeparateParameters() async throws {
        let api = client { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let values = Dictionary(uniqueKeysWithValues: components.queryItems!.map { ($0.name, $0.value!) })
            XCTAssertEqual(request.url?.path, "/v1/repos/search")
            XCTAssertEqual(request.timeoutInterval, 20)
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
        let api = try protectedClient { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/repos/o/r/walkthrough")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            return (202, Data(#"{"id":"job-1","state":"queued","stage":"reading","poll_after_ms":700}"#.utf8))
        }
        let job = try await api.startWalkthrough(WalkthroughRequest(RepoAddress("o/r")), actionKey: key)
        XCTAssertEqual(job.receiptID?.rawValue, "job-1")
        XCTAssertEqual(job.observation?.disposition, .queued)
        XCTAssertEqual(try job.polling?.get(), 700)
    }
    func testWalkthroughLookupDecodesTerminalStateAndOptionalFields() async throws {
        let api = try protectedClient { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v1/walkthroughs/job-1")
            return (200, Data(#"{"id":"job-1","state":"interrupted","poll_after_ms":0,"message":"The worker restarted."}"#.utf8))
        }
        let job = try await api.walkthrough(WalkthroughReceiptID("job-1"))
        XCTAssertEqual(job.observation?.disposition, .interrupted)
        XCTAssertNil(job.presentation?.preview)
        XCTAssertEqual(job.presentation?.message, "The worker restarted.")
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
        let api = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: base), session: URLSession(configuration: configuration), authentication: auth, beforeProtectedDispatch: { try Task.checkCancellation() })
        _ = try await api.feed(cursor: nil)
        _ = try await api.startWalkthrough(WalkthroughRequest(RepoAddress("o/r")), actionKey: key)
        _ = try await api.walkthrough(WalkthroughReceiptID("job-1"))
    }
    func testEditedBackendCannotRequestOrReceiveSessionToken() async {
        let base = StubProtocol.register { _ in XCTFail("Untrusted request dispatched"); return (500, Data()) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let auth = APIAuthentication(trustedOrigin: URL(string:"https://trusted.test")!) {
            XCTFail("Untrusted origin requested token"); return "fixture.session.token"
        }
        let api = APIClient(baseURL:base, session:URLSession(configuration:configuration),authentication:auth)
        do { _ = try await api.startWalkthrough(WalkthroughRequest(RepoAddress("o/r")), actionKey: key); XCTFail("Expected origin rejection") }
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
        let api = try protectedClient { _ in (401, Data(#"{"error":"Unauthorized"}"#.utf8)) }
        do { _ = try await api.walkthrough(WalkthroughReceiptID("receipt")); XCTFail("Expected sign-in error") }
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

private actor TokenGate {
    private var continuation: CheckedContinuation<String?, Never>?
    func token() async -> String? { await withCheckedContinuation { continuation = $0 } }
    func waitUntilRequested() async { while continuation == nil { await Task.yield() } }
    func resume() { continuation?.resume(returning: "fixture.token"); continuation = nil }
}
extension NetworkingTests {
    private static func requestBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 128)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { return result }
            result.append(contentsOf: buffer.prefix(count))
        }
    }
    func testConfiguredPrefixExactKeyBodyAndReceiptGETHasNoKey() async throws {
        let base = StubProtocol.register { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            if request.httpMethod == "POST" {
                XCTAssertEqual(request.url?.path, "/configured/api/v1/repos/o/r/walkthrough")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "0123456789abcdef")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture.token")
                XCTAssertEqual(Self.requestBody(request), Data("{}".utf8))
            } else if request.url!.path.hasSuffix("/feed") {
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
                return (200, Data(#"{"items":[]}"#.utf8))
            } else {
                XCTAssertEqual(request.url?.path, "/configured/api/v1/walkthroughs/receipt")
                XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture.token")
            }
            return (200, Data(#"{"id":"receipt","state":"queued"}"#.utf8))
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        let api: any ProtectedWalkthroughAPI = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: base.appendingPathComponent("configured/api/")),
            session: URLSession(configuration: config), authentication: APIAuthentication(trustedOrigin: base) { "fixture.token" }, beforeProtectedDispatch: { try Task.checkCancellation() })
        for _ in 0..<2 { _ = try await api.startWalkthrough(WalkthroughRequest(RepoAddress("O/R")), actionKey: key) }
        let receipt = try await api.walkthrough(WalkthroughReceiptID("receipt"))
        XCTAssertEqual(receipt.origin, .receiptGET)
        _ = try await (api as! APIClient).feed(cursor: nil)
    }
    func testBrowsingConstructorWithMatchingAuthStillCannotAuthorizePaidRequests() async throws {
        let base = StubProtocol.register { request in
            XCTAssertEqual(request.url?.path, "/configured/api/v1/feed")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization")); XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
            return (200, Data(#"{"items":[]}"#.utf8))
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        let api = APIClient(baseURL: base.appendingPathComponent("configured/api"), session: URLSession(configuration: config),
            authentication: APIAuthentication(trustedOrigin: base) { XCTFail("browsing requested token"); return "fixture.token" })
        _ = try await api.feed(cursor: nil)
        do { _ = try await api.startWalkthrough(WalkthroughRequest(RepoAddress("o/r")), actionKey: key); XCTFail("browsing paid POST") }
        catch { XCTAssertEqual(error as? APIError, .untrustedAuthenticationOrigin) }
        do { _ = try await api.walkthrough(WalkthroughReceiptID("receipt")); XCTFail("browsing protected GET") }
        catch { XCTAssertEqual(error as? APIError, .untrustedAuthenticationOrigin) }
    }
    func testProtectedOriginAndKeyRefuseBeforeTokenOrNetwork() async throws {
        let base = StubProtocol.register { _ in XCTFail("invalid authority dispatched"); return (500, Data()) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        let endpoint = try WalkthroughEndpoint(configuredBaseURL: base)
        for origin in [nil, URL(string: "https://different.test")] as [URL?] {
            let api = APIClient(protectedEndpoint: endpoint, session: URLSession(configuration: config),
                authentication: APIAuthentication(trustedOrigin: origin) { XCTFail("invalid origin requested token"); return "fixture.token" }, beforeProtectedDispatch: { try Task.checkCancellation() })
            do { _ = try await api.walkthrough(WalkthroughReceiptID("receipt")); XCTFail("invalid origin accepted") }
            catch { XCTAssertEqual(error as? APIError, .untrustedAuthenticationOrigin) }
        }
        let api = APIClient(protectedEndpoint: endpoint, session: URLSession(configuration: config),
            authentication: APIAuthentication(trustedOrigin: base) { XCTFail("invalid key requested token"); return "fixture.token" }, beforeProtectedDispatch: { try Task.checkCancellation() })
        do { _ = try await api.startWalkthrough(WalkthroughRequest(RepoAddress("o/r")), actionKey: WalkthroughActionKey("short")); XCTFail("invalid key accepted") }
        catch { XCTAssertEqual(error as? WalkthroughIntentError, .invalidIdentity) }
    }
    func testCancellationBeforeAndDuringTokenAcquisitionNeverDispatches() async throws {
        let base = StubProtocol.register { _ in XCTFail("canceled token dispatched"); return (500, Data()) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        let endpoint = try WalkthroughEndpoint(configuredBaseURL: base)
        let before = APIClient(protectedEndpoint: endpoint, session: URLSession(configuration: config),
            authentication: APIAuthentication(trustedOrigin: base) { XCTFail("canceled operation requested token"); return "fixture.token" }, beforeProtectedDispatch: { try Task.checkCancellation() })
        let canceled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await before.walkthrough(WalkthroughReceiptID("receipt"))
        }
        do { _ = try await canceled.value; XCTFail("pre-token cancellation ignored") }
        catch { XCTAssertTrue(error is CancellationError) }
        let gate = TokenGate()
        let during = APIClient(protectedEndpoint: endpoint, session: URLSession(configuration: config),
            authentication: APIAuthentication(trustedOrigin: base) { await gate.token() }, beforeProtectedDispatch: { try Task.checkCancellation() })
        let acquiring = Task { try await during.walkthrough(WalkthroughReceiptID("receipt")) }
        await gate.waitUntilRequested(); acquiring.cancel(); await gate.resume()
        do { _ = try await acquiring.value; XCTFail("post-token cancellation ignored") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
    func testOnly200And202ProduceReceiptEvidence() async throws {
        for code in [200, 202, 201, 204, 206, 300, 400, 401, 404, 429, 500] {
            let api = try protectedClient { _ in (code, Data(#"{"id":"receipt","state":"queued","error":"refused"}"#.utf8)) }
            do {
                let result = try await api.walkthrough(WalkthroughReceiptID("receipt"))
                XCTAssertTrue([200, 202].contains(code)); XCTAssertEqual(result.receiptID?.rawValue, "receipt")
            } catch {
                XCTAssertFalse([200, 202].contains(code))
                if code == 401 { XCTAssertEqual(error as? APIError, .authenticationRequired) }
                else { guard case .http(let actual, _) = error as? APIError else { return XCTFail("wrong HTTP failure: \(error)") }; XCTAssertEqual(actual, code) }
            }
        }
    }
    func testReceiptDecoderEvidenceIsReturnedWithoutDTOConversion() async throws {
        for code in [200, 202] {
            for body in [#"{"id":"receipt","state":42}"#, #"{"id":"receipt","state":"ready","github_id":42,"preview":17}"#, #"{"id":"receipt","state":"new_state"}"#, "{"] {
                let api = try protectedClient { _ in (code, Data(body.utf8)) }
                let result = try await api.walkthrough(WalkthroughReceiptID("receipt"))
                if body == "{" { XCTAssertNil(result.receiptID); XCTAssertNotNil(result.documentFailure) }
                else {
                    XCTAssertEqual(result.receiptID?.rawValue, "receipt"); XCTAssertNotNil(result.captureObservation)
                    if body.contains("preview") {
                        XCTAssertEqual(result.observation?.githubID, 42); XCTAssertEqual(result.observation?.disposition, .ready)
                        XCTAssertNil(result.metadataFailure); XCTAssertNotNil(result.presentationFailure)
                    } else if body.contains("new_state") { XCTAssertEqual(result.observation?.disposition, .unknownWireState) }
                    else { XCTAssertEqual(result.captureObservation?.disposition, .identityOnly); XCTAssertNotNil(result.metadataFailure) }
                }
            }
        }
    }
    func testReadyEvidenceRetainsExistingSlugAndNumericBindingChecks() throws {
        for (slug, sourceID, previewID, accepted): (String, Int64?, Int64?, Bool) in [
            ("new-owner/new-name", 42, 42, true), ("other/repo", 42, 42, false),
            ("new-owner/new-name", 42, 43, false), ("new-owner/new-name", nil, 42, true), ("new-owner/new-name", 42, nil, true)
        ] {
            var preview: [String: Any] = ["id": slug, "owner": String(slug.split(separator: "/")[0]), "name": String(slug.split(separator: "/")[1]), "slug": slug, "kind": "other", "description": "source", "github_url": "https://github.com/" + slug, "presentation": "walkthrough"]
            if let previewID { preview["github_id"] = previewID }
            let data = try JSONSerialization.data(withJSONObject: ["id": "receipt", "state": "ready", "preview": preview])
            let receipt = WalkthroughReceiptDecoder.decode(data, statusCode: 200, origin: .receiptGET)
            let binding = WalkthroughReceiptBinding(savedReceiptID: nil, savedGitHubID: nil, currentSourceSlug: "new-owner/new-name", currentSourceGitHubID: sourceID)
            if accepted { XCTAssertNoThrow(try receipt.validatePresentationBinding(binding)) }
            else { XCTAssertThrowsError(try receipt.validatePresentationBinding(binding)) }
        }
    }
}

extension NetworkingTests {
    func testProtectedReceiptProofRefusesBeforeDecoder() async throws {
        let body = Data(#"{"id":"receipt","state":"queued"}"#.utf8), valid = IntentEncoding.digest(Data(#"{"id":"receipt","state":"queued"}"#.utf8))
        let proofs: [StubProtocol.Proof] = [.missing, .value(""), .value(String(valid.dropLast())), .value(valid.uppercased()),
            .value(String(repeating: "0", count: 64)), .value("g" + String(valid.dropFirst())), .value(valid + "," + valid),
            .value(String(valid.prefix(32)) + " " + String(valid.suffix(32)))]
        for proof in proofs {
            let api = try protectedClient(proof: proof) { _ in (200, body) }
            do { _ = try await api.walkthrough(WalkthroughReceiptID("receipt")); XCTFail("unproven receipt became evidence") }
            catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
        }
    }
    func testProofFailureAfterEOFCancellationRemainsActualRefusal() async throws {
        let base = StubProtocol.register(proof: .missing) { _ in (202, Data(#"{"id":"receipt","state":"queued"}"#.utf8)) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [StubProtocol.self]
        let api = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: base), session: URLSession(configuration: config),
            authentication: APIAuthentication(trustedOrigin: base) { "fixture.token" }, beforeProtectedDispatch: { try Task.checkCancellation() }, afterReceiptEOF: { withUnsafeCurrentTask { $0?.cancel() } })
        let operation = Task { try await api.walkthrough(WalkthroughReceiptID("receipt")) }
        do { _ = try await operation.value; XCTFail("missing proof became receipt") }
        catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
    }
}

extension NetworkingTests {
    func testProofIncludesSerializedWhitespaceRatherThanDecodedDTO() async throws {
        let json = Data(#"{"id":"receipt","state":"queued"}"#.utf8)
        var withNewline = json; withNewline.append(10)
        let encoded = withNewline
        let mismatched = try protectedClient(proof: .value(IntentEncoding.digest(json))) { _ in (200, encoded) }
        do { _ = try await mismatched.walkthrough(WalkthroughReceiptID("receipt")); XCTFail("whitespace omitted from proof") }
        catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
        let matching = try protectedClient { _ in (202, encoded) }
        let response = try await matching.walkthrough(WalkthroughReceiptID("receipt"))
        XCTAssertEqual(response.receiptID?.rawValue, "receipt")
    }
}
