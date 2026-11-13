import XCTest
import Network
@testable import GitTokCore

/// Real loopback HTTP, so redirects and streaming cancellation pass through
/// Foundation's transport rather than a URLProtocol response shortcut.
private final class ResponseServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "gittok.response-test")
    private let lock = NSLock()
    private var accepted: [NWConnection] = []
    private var received: [String] = []
    let port: UInt16
    var requests: [String] { lock.withLock { received } }
    init(closeAfterReply: Bool = false, reply: @escaping @Sendable (String) -> Data) throws {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else { throw URLError(.cannotConnectToHost) }
        self.port = port
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.lock.withLock { self.accepted.append(connection) }
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { data, _, _, _ in
                guard let data else { connection.cancel(); return }
                let request = String(decoding: data, as: UTF8.self)
                self.lock.withLock { self.received.append(request) }
                connection.send(content: reply(request), completion: .contentProcessed { _ in if closeAfterReply { connection.cancel() } })
                // Default to keeping the connection open: bounds must stop nonterminating
                // responses. Explicit closure exercises Foundation's framing tolerance.
            }
        }
    }
    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }
    func stop() { listener.cancel(); lock.withLock { accepted }.forEach { $0.cancel() } }
}

final class BoundedResponseTests: XCTestCase {
    func testChunkedSuccessAndErrorBodiesAreBoundedBeforeEOF() async throws {
        for status in [200, 500] {
            let payload = String(repeating: "x", count: 4097)
            let response = "HTTP/1.1 \(status) Test\r\nTransfer-Encoding: chunked\r\n\r\n1001\r\n\(payload)\r\n"
            let server = try ResponseServer { _ in Data(response.utf8) }; defer { server.stop() }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 2
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            do { _ = try await BoundedResponse.load(session: session, request: URLRequest(url: server.url), limit: 4096); XCTFail("Expected early bound") }
            catch { XCTAssertEqual(error as? APIError, .invalidResponse, "\(error)") }
            let tasks = await session.allTasks
            XCTAssertFalse(tasks.contains { $0.state == .running || $0.state == .suspended })
        }
    }
    func testDeclaredOversizeRejectsWithoutAwaitingCompleteBody() async throws {
        let server = try ResponseServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 9000000\r\n\r\n{".utf8) }; defer { server.stop() }
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 2
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        do { _ = try await BoundedResponse.load(session: session, request: URLRequest(url: server.url), limit: 4096); XCTFail("Expected early bound") }
        catch { XCTAssertEqual(error as? APIError, .invalidResponse, "\(error)") }
            let tasks = await session.allTasks
            XCTAssertFalse(tasks.contains { $0.state == .running || $0.state == .suspended })
    }
    func testProtectedRedirectDoesNotReachOtherOrigin() async throws {
        let target = try ResponseServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}".utf8) }; defer { target.stop() }
        let location = target.url.absoluteString + "/stolen"
        let origin = try ResponseServer { _ in Data("HTTP/1.1 307 Temporary Redirect\r\nLocation: \(location)\r\nContent-Length: 0\r\n\r\n".utf8) }; defer { origin.stop() }
        let auth = APIAuthentication(trustedOrigin: origin.url, allowHTTPForLoopback: true) { "fixture.session" }
        let api = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: origin.url, allowHTTPForLoopback: true), authentication: auth, beforeProtectedDispatch: { try Task.checkCancellation() })
        do { _ = try await api.startWalkthrough(WalkthroughRequest(RepoAddress("o/r")), actionKey: WalkthroughActionKey("0123456789abcdef")); XCTFail("Expected refused redirect") }
        catch { XCTAssertEqual(error as? APIError, .http(307, "Request failed. Try again.")) }
        XCTAssertEqual(origin.requests.count, 1)
        XCTAssertTrue(origin.requests[0].lowercased().contains("authorization: bearer fixture.session"))
        XCTAssertTrue(target.requests.isEmpty)
    }
}

extension BoundedResponseTests {
    func testCompressedBodyLimitCountsDecodedBytes() async throws {
        // gzip of 4097 'x' bytes: 38 wire bytes must not bypass the 4096 decoded cap.
        let compressed = Data(base64Encoded: "H4sIAAAAAAAC/+3BAQ0AAADCoNqPbw8HFAAAAHBv0vSBYAEQAAA=")!
        var response = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Encoding: gzip\r\nContent-Length: \(compressed.count)\r\n\r\n".utf8)
        response.append(compressed)
        let reply = response
        let server = try ResponseServer { _ in reply }; defer { server.stop() }
        let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
        do { _ = try await BoundedResponse.load(session: session, request: URLRequest(url: server.url), limit: 4096); XCTFail("Expected decoded bound") }
        catch { XCTAssertEqual(error as? APIError, .invalidResponse, "\(error)") }
            let tasks = await session.allTasks
            XCTAssertFalse(tasks.contains { $0.state == .running || $0.state == .suspended })
    }
    func testExactLimitIsAcceptedAndCancellationClosesRequest() async throws {
        let body = Data(repeating: 120, count: 4096)
        var response = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 4096\r\n\r\n".utf8)
        response.append(body)
        let reply = response
        let server = try ResponseServer { _ in reply }; defer { server.stop() }
        let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
        let (actual, _) = try await BoundedResponse.load(session: session, request: URLRequest(url: server.url), limit: 4096)
        XCTAssertEqual(actual, body)

        let hanging = try ResponseServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n1\r\nx\r\n".utf8) }
        defer { hanging.stop() }
        let api = APIClient(baseURL: hanging.url, session: session)
        let request = Task { try await api.feed(cursor: nil) }
        for _ in 0..<100 {
            if !hanging.requests.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(hanging.requests.count, 1)
        request.cancel()
        do { _ = try await request.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        let tasks = await session.allTasks
        XCTAssertFalse(tasks.contains { $0.state == .running || $0.state == .suspended })
    }
}

extension BoundedResponseTests {
    func testCompletedReceiptEOFDeliversEvidenceDespiteLateCancellation() async throws {
        for chunked in [false, true] {
            for (body, expected): (String, WalkthroughReceiptDisposition) in [
                (#"{"id":"receipt","state":"queued"}"#, .queued),
                (#"{"id":"receipt","state":42}"#, .identityOnly),
                (#"{"id":"receipt","state":"ready","preview":17}"#, .ready)
            ] {
                let header = chunked ? "Transfer-Encoding: chunked" : "Content-Length: \(body.utf8.count)"
                let payload = chunked ? "\(String(body.utf8.count, radix: 16))\r\n\(body)\r\n0\r\n\r\n" : body
                let reply = Data("HTTP/1.1 202 Accepted\r\nGitTok-Receipt-SHA256: \(IntentEncoding.digest(Data(body.utf8)))\r\n\(header)\r\n\r\n\(payload)".utf8)
                let server = try ResponseServer { _ in reply }; defer { server.stop() }
                let auth = APIAuthentication(trustedOrigin: server.url, allowHTTPForLoopback: true) { "fixture.token" }
                let api = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: server.url, allowHTTPForLoopback: true), authentication: auth, beforeProtectedDispatch: { try Task.checkCancellation() },
                    afterReceiptEOF: { withUnsafeCurrentTask { $0?.cancel() } })
                let operation = Task {
                    let response = try await api.startWalkthrough(WalkthroughRequest(RepoAddress("o/r")), actionKey: WalkthroughActionKey("0123456789abcdef"))
                    XCTAssertTrue(Task.isCancelled, "must cancel strictly after successful real EOF")
                    return response
                }
                let result = try await operation.value
                XCTAssertEqual(result.receiptID?.rawValue, "receipt")
                XCTAssertEqual(result.captureObservation?.disposition, expected)
                if expected == .ready { XCTAssertEqual(result.observation?.disposition, .ready); XCTAssertNotNil(result.presentationFailure) }
                if expected == .identityOnly { XCTAssertNil(result.observation); XCTAssertNotNil(result.metadataFailure) }
            }
        }
    }
    func testPublicReadStillRejectsCancellationAfterSuccessfulEOF() async throws {
        let server = try ResponseServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}".utf8) }; defer { server.stop() }
        let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
        let operation = Task {
            try await BoundedResponse.load(session: session, request: URLRequest(url: server.url), afterEOF: { withUnsafeCurrentTask { $0?.cancel() } })
        }
        do { _ = try await operation.value; XCTFail("ordinary GET changed cancellation semantics") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
    func testIncompleteReceiptStreamNeverReachesCompletionHandoff() async throws {
        let body = #"{"id":"receipt","state":"queued"}"#
        // A complete JSON object is not successful HTTP EOF: the terminating chunk is absent.
        let reply = Data("HTTP/1.1 202 Accepted\r\nGitTok-Receipt-SHA256: \(IntentEncoding.digest(Data(body.utf8)))\r\nTransfer-Encoding: chunked\r\n\r\n\(String(body.utf8.count, radix: 16))\r\n\(body)\r\n".utf8)
        let server = try ResponseServer { _ in reply }; defer { server.stop() }
        let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
        let api = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: server.url, allowHTTPForLoopback: true), session: session,
            authentication: APIAuthentication(trustedOrigin: server.url, allowHTTPForLoopback: true) { "fixture.token" }, beforeProtectedDispatch: { try Task.checkCancellation() },
            afterReceiptEOF: { XCTFail("incomplete body claimed EOF") })
        let operation = Task { try await api.walkthrough(WalkthroughReceiptID("receipt")) }
        for _ in 0..<100 {
            if !server.requests.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(server.requests.count, 1)
        operation.cancel()
        do { _ = try await operation.value; XCTFail("incomplete response became evidence") }
        catch { XCTAssertTrue(error is CancellationError) }
        let tasks = await session.allTasks
        XCTAssertFalse(tasks.contains { $0.state == .running || $0.state == .suspended })
    }
}

extension BoundedResponseTests {
    func testCompletedGETReceiptRetainsOriginAfterLateCancellation() async throws {
        let body = #"{"id":"receipt","state":"ready","preview":17}"# + "\n"
        let reply = Data("HTTP/1.1 200 OK\r\nGitTok-Receipt-SHA256: \(IntentEncoding.digest(Data(body.utf8)))\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
        let server = try ResponseServer { _ in reply }; defer { server.stop() }
        let api = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: server.url, allowHTTPForLoopback: true),
            authentication: APIAuthentication(trustedOrigin: server.url, allowHTTPForLoopback: true) { "fixture.token" }, beforeProtectedDispatch: { try Task.checkCancellation() },
            afterReceiptCompletion: { withUnsafeCurrentTask { $0?.cancel() } })
        let operation = Task { try await api.walkthrough(WalkthroughReceiptID("receipt")) }
        let result = try await operation.value
        XCTAssertEqual(result.origin, .receiptGET); XCTAssertEqual(result.captureObservation?.disposition, .ready)
        XCTAssertNotNil(result.presentationFailure)
    }
    func testTruncatedValidJSONPrefixMismatchesCompleteOriginProof() async throws {
        let body = #"{"id":"receipt","state":"queued"}"#
        let reply = Data("HTTP/1.1 202 Accepted\r\nGitTok-Receipt-SHA256: \(IntentEncoding.digest(Data((body + String(repeating: " ", count: 20)).utf8)))\r\nContent-Length: \(body.utf8.count + 20)\r\n\r\n\(body)".utf8)
        let server = try ResponseServer(closeAfterReply: true) { _ in reply }; defer { server.stop() }
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 2
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        do {
            _ = try await BoundedResponse.loadReceiptCompletion(session: session, request: URLRequest(url: server.url), afterVerifiedCompletion: { XCTFail("truncation passed payload proof") })
            XCTFail("truncated HTTP became evidence")
        } catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
    }
    func testReceiptCompletionPreservesDecodedBoundsAndReleasesRequest() async throws {
        let compressed = Data(base64Encoded: "H4sIAAAAAAAC/+3BAQ0AAADCoNqPbw8HFAAAAHBv0vSBYAEQAAA=")!
        var gzip = Data("HTTP/1.1 202 Accepted\r\nGitTok-Receipt-SHA256: \(IntentEncoding.digest(Data(repeating: 120, count: 4097)))\r\nContent-Type: application/json\r\nContent-Encoding: gzip\r\nContent-Length: \(compressed.count)\r\n\r\n".utf8); gzip.append(compressed)
        let responses = [gzip,
            Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 9000000\r\n\r\n{".utf8),
            Data("HTTP/1.1 202 Accepted\r\nTransfer-Encoding: chunked\r\n\r\n1001\r\n\(String(repeating: "x", count: 4097))\r\n".utf8)]
        for (index, reply) in responses.enumerated() {
            let server = try ResponseServer { _ in reply }; defer { server.stop() }
            let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 2
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            do {
                _ = try await BoundedResponse.loadReceiptCompletion(session: session, request: URLRequest(url: server.url), limit: 4096, afterEOF: { XCTFail("oversized response reached completion") })
                XCTFail("receipt path lost decoded bound")
            } catch { XCTAssertEqual(error as? APIError, .invalidResponse, "case \(index): \(error)") }
            let tasks = await session.allTasks
            XCTAssertFalse(tasks.contains { $0.state == .running || $0.state == .suspended })
        }
    }
}

extension BoundedResponseTests {
    func testCompleteOriginPayloadMaySurviveMissingChunkTerminator() async throws {
        let body = #"{"id":"receipt","state":"queued"}"#
        let reply = Data("HTTP/1.1 202 Accepted\r\nGitTok-Receipt-SHA256: \(IntentEncoding.digest(Data(body.utf8)))\r\nTransfer-Encoding: chunked\r\n\r\n\(String(body.utf8.count, radix: 16))\r\n\(body)\r\n".utf8)
        let server = try ResponseServer(closeAfterReply: true) { _ in reply }; defer { server.stop() }
        let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
        let (data, response) = try await BoundedResponse.loadReceiptCompletion(session: session, request: URLRequest(url: server.url))
        XCTAssertEqual(data, Data(body.utf8))
        XCTAssertEqual(WalkthroughReceiptDecoder.decode(data, statusCode: response.statusCode, origin: .receiptGET).receiptID?.rawValue, "receipt")
    }
}

extension BoundedResponseTests {
    func testGzipReceiptProofUsesExactDecodedEncoderBytesIncludingNewline() async throws {
        // Independent gzip/SHA fixture: escaped JSON string plus the encoder's final newline.
        let body = Data(base64Encoded: "eyJpZCI6InJlY2VpcHQiLCJzdGF0ZSI6InF1ZXVlZCIsIm1lc3NhZ2UiOiJlc2NhcGVkIFxcIGFuZCBcbiJ9Cg==")!
        let compressed = Data(base64Encoded: "H4sIAAAAAAAC/6tWykxRslIqSk1OzSwoUdJRKi5JLEkFihSWppampgAFclOLixPTQUKpxcmJBakpCjExCol5QCpPqZYLAGnWg1hAAAAA")!
        let proof = "0b06d4718fc7bdd731f5a57f21600204e4ca6c5083c598ba8024e04279c1076a"
        XCTAssertEqual(IntentEncoding.digest(body), proof)
        var reply = Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Encoding: gzip\r\ngittok-receipt-sha256: \(proof)\r\nContent-Length: \(compressed.count)\r\n\r\n".utf8)
        reply.append(compressed)
        let response = reply
        for cancelAtEOF in [false, true] {
            let server = try ResponseServer { _ in response }; defer { server.stop() }
            let api = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: server.url, allowHTTPForLoopback: true),
                authentication: APIAuthentication(trustedOrigin: server.url, allowHTTPForLoopback: true) { "fixture.token" }, beforeProtectedDispatch: { try Task.checkCancellation() },
                afterReceiptEOF: { if cancelAtEOF { withUnsafeCurrentTask { $0?.cancel() } } })
            let operation = Task { try await api.walkthrough(WalkthroughReceiptID("receipt")) }
            let receipt = try await operation.value
            XCTAssertEqual(receipt.receiptID?.rawValue, "receipt")
            XCTAssertEqual(receipt.observation?.disposition, .queued)
            XCTAssertNil(receipt.presentationFailure)
        }
    }
}
