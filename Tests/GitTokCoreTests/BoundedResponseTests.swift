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
    init(reply: @escaping @Sendable (String) -> Data) throws {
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
                connection.send(content: reply(request), completion: .contentProcessed { _ in })
                // Keep the connection open deliberately. A bounded client must
                // return/cancel even when an oversized response never ends.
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
            catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
            let tasks = await session.allTasks
            XCTAssertFalse(tasks.contains { $0.state == .running || $0.state == .suspended })
        }
    }
    func testDeclaredOversizeRejectsWithoutAwaitingCompleteBody() async throws {
        let server = try ResponseServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 9000000\r\n\r\n{".utf8) }; defer { server.stop() }
        let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 2
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        do { _ = try await BoundedResponse.load(session: session, request: URLRequest(url: server.url), limit: 4096); XCTFail("Expected early bound") }
        catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
            let tasks = await session.allTasks
            XCTAssertFalse(tasks.contains { $0.state == .running || $0.state == .suspended })
    }
    func testProtectedRedirectDoesNotReachOtherOrigin() async throws {
        let target = try ResponseServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}".utf8) }; defer { target.stop() }
        let location = target.url.absoluteString + "/stolen"
        let origin = try ResponseServer { _ in Data("HTTP/1.1 307 Temporary Redirect\r\nLocation: \(location)\r\nContent-Length: 0\r\n\r\n".utf8) }; defer { origin.stop() }
        let auth = APIAuthentication(trustedOrigin: origin.url, allowHTTPForLoopback: true) { "fixture.session" }
        let api = APIClient(baseURL: origin.url, authentication: auth)
        do { _ = try await api.startWalkthrough(RepoAddress("o/r")); XCTFail("Expected refused redirect") }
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
        catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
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
