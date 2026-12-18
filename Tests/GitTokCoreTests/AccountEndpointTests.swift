import XCTest
@testable import GitTokCore

private final class AccountStubProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)
    static let lock = NSLock()
    nonisolated(unsafe) static var handlers: [String: Handler] = [:]
    static func register(host: String = "\(UUID().uuidString.lowercased()).test", _ handler: @escaping Handler) -> URL {
        lock.withLock { handlers[host] = handler }
        return URL(string: "https://\(host)")!
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let handler = Self.lock.withLock { Self.handlers[request.url!.host!]! }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

final class AccountEndpointTests: XCTestCase {
    private func stubSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [AccountStubProtocol.self]
        return URLSession(configuration: cfg)
    }

    func testCapabilitiesDecodesGuestAndAuthenticatedResponses() async throws {
        let base = AccountStubProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/v1/capabilities")
            let authed = req.value(forHTTPHeaderField: "Authorization") == "Bearer valid-jwt"
            let body = #"{"auth_enabled":true,"persistence":"postgres","walkthroughs_enabled":false,"github_oauth_enabled":false,"authenticated":\#(authed ? "true" : "false")}"#
            return (200, Data(body.utf8))
        }
        let guestClient = APIClient(baseURL: base, session: stubSession())
        let guestCaps = try await guestClient.capabilities()
        XCTAssertEqual(guestCaps, ServerCapabilities(authEnabled: true, persistence: "postgres", walkthroughsEnabled: false, githubOauthEnabled: false, authenticated: false))

        let authedClient = guestClient.withAccount(configuredBaseURL: base) { "valid-jwt" }
        let authedCaps = try await authedClient.capabilities()
        XCTAssertTrue(authedCaps.authenticated)
    }

    func testMeRequiresTrustedAccountAndHandles401And200() async throws {
        let base = AccountStubProtocol.register { req in
            XCTAssertEqual(req.url?.path, "/v1/me")
            if req.value(forHTTPHeaderField: "Authorization") == "Bearer good-token" {
                let body = #"{"principal_id":"clerk:abc123","auth_provider":"clerk","created_at":"2026-12-18T12:00:00Z","has_profile":true,"saved_count":3}"#
                return (200, Data(body.utf8))
            }
            return (401, Data(#"{"error":"Sign in to continue.","code":"authentication_required"}"#.utf8))
        }
        let guestClient = APIClient(baseURL: base, session: stubSession())
        do {
            _ = try await guestClient.me()
            XCTFail("guest /v1/me must fail before sending")
        } catch let error as APIError {
            XCTAssertEqual(error, .authenticationRequired)
        }

        // Untrusted browsing host must never receive token.
        let otherTrusted = URL(string: "https://other.example.com")!
        let untrustedClient = guestClient.withAccount(configuredBaseURL: otherTrusted) { "good-token" }
        do {
            _ = try await untrustedClient.me()
            XCTFail("untrusted origin must not receive token")
        } catch let error as APIError {
            XCTAssertEqual(error, .authenticationRequired)
        }

        // Valid trusted token succeeds.
        let authedClient = guestClient.withAccount(configuredBaseURL: base) { "good-token" }
        let identity = try await authedClient.me()
        XCTAssertEqual(identity.principalId, "clerk:abc123")
        XCTAssertEqual(identity.authProvider, "clerk")
        XCTAssertTrue(identity.hasProfile)
        XCTAssertEqual(identity.savedCount, 3)

        // Rejected token maps to authenticationRequired.
        let expiredClient = guestClient.withAccount(configuredBaseURL: base) { "expired-token" }
        do {
            _ = try await expiredClient.me()
            XCTFail("401 must map to authenticationRequired")
        } catch let error as APIError {
            XCTAssertEqual(error, .authenticationRequired)
        }
    }
}
