import XCTest
@testable import GitTokCore

final class WalkthroughEndpointTests: XCTestCase {
    func testFreshInstallUsesHostedPathAndKeepsLoopbackForDevelopmentSimulators() {
        let hosted = "https://api.example.com/gittok"
        XCTAssertEqual(APIClient.defaultBrowsingAddress(configured: hosted, localSimulator: false), hosted)
        XCTAssertEqual(APIClient.defaultBrowsingAddress(configured: hosted, localSimulator: true), hosted)
        let local = "http://127.0.0.1:18080"
        XCTAssertEqual(APIClient.defaultBrowsingAddress(configured: local, localSimulator: true), local)
        for value in [nil, local, "http://example.com", "$(GITTOK_WALKTHROUGH_BASE_URL)", "https://example.com?token=x"] {
            XCTAssertEqual(APIClient.defaultBrowsingAddress(configured: value, localSimulator: false), "")
        }
        XCTAssertEqual(APIClient.defaultBrowsingAddress(configured: nil, localSimulator: true), "http://localhost:8080")
    }

    func testScopeDigestBytesCapturedBeforeEndpointExtraction() throws {
        let fixtures = [
            ("https://API.Example.com:443/api/", "08c52a5ad399672d442cefa4a92b8638d82253168a5c91b821b29d23243b7832"),
            ("https://api.example.com/api", "08c52a5ad399672d442cefa4a92b8638d82253168a5c91b821b29d23243b7832"),
            ("https://api.example.com", "8fc75a8009a781551ebe7477b89a57649fe966a440a3b2ec6c9703207152a68a"),
            ("https://api.example.com/", "8fc75a8009a781551ebe7477b89a57649fe966a440a3b2ec6c9703207152a68a"),
            ("https://api.example.com:444/api", "503c9c81f36b32cf0c07a5a47473998f87f74c0c4c6a619e250cbd76579b9a45"),
            ("http://localhost:8080/api/", "4b3d45d5cb9695aea17e5e6611b128d647569b5062027ac2a4dfe156c7b01de0"),
            ("http://127.0.0.1:8080/", "07ddcd2d2d8094555d841ae897d775e6b12382cacc048f2e40353808102a49ce"),
            ("http://[::1]:8080/api", "ee2b85052da8c45bd44e1314577d106cdb129bc6c845414f0fb196be31263d7e"),
            ("https://api.example.com/v1/a-b_c.~/", "bf64ed8cdecc3153dfc9200416394d3866f5037bcb31f020b61e7716628aafa8")
        ]
        for (raw, expected) in fixtures {
            let url = try XCTUnwrap(URL(string: raw))
            let endpoint = try WalkthroughEndpoint(configuredBaseURL: url, allowHTTPForLoopback: true)
            let scope = try WalkthroughScope(owner: .account(instance: "clerk.example", userID: "user_A"), configuredBaseURL: url, deployment: "deploy", realm: "realm", allowHTTPForLoopback: true)
            XCTAssertEqual(scope.digest, expected, raw)
            let canonical = try WalkthroughScope(owner: .account(instance: "clerk.example", userID: "user_A"), configuredBaseURL: endpoint.baseURL, deployment: "deploy", realm: "realm", allowHTTPForLoopback: true)
            XCTAssertEqual(scope, canonical)
        }
    }
    func testEndpointRejectsAmbiguousPathsAndScopeRetainsJointNamespaceBound() throws {
        for raw in ["http://api.example.com", "https://user@api.example.com", "https://api.example.com?a=b", "https://api.example.com#fragment", "https://api.example.com/a/../b", "https://api.example.com/%61pi", "https://api.example.com//api", "https://api.example.com/api//", "https://api.example.com:0", "https://api.example.com:65536", "https://api.example.com/./api", "https://api.example.com/%2fapi"] {
            XCTAssertThrowsError(try WalkthroughEndpoint(configuredBaseURL: URL(string: raw)!, allowHTTPForLoopback: true), raw)
        }
        let root = try WalkthroughEndpoint(configuredBaseURL: URL(string: "https://API.example.com:443/api/")!)
        XCTAssertEqual(root, try WalkthroughEndpoint(configuredBaseURL: URL(string: "https://api.example.com/api")!))
        XCTAssertNotEqual(root, try WalkthroughEndpoint(configuredBaseURL: URL(string: "https://api.example.com/other")!))
        let url = URL(string: "https://api.example.com/" + String(repeating: "a", count: 1021))!
        XCTAssertNoThrow(try WalkthroughEndpoint(configuredBaseURL: url))
        XCTAssertNoThrow(try WalkthroughScope(owner: .account(instance: "i", userID: "u"), configuredBaseURL: url, deployment: "d", realm: "r"))
        XCTAssertThrowsError(try WalkthroughScope(owner: .account(instance: "i", userID: "u"), configuredBaseURL: url, deployment: "dd", realm: "r"))
        XCTAssertThrowsError(try WalkthroughEndpoint(configuredBaseURL: URL(string: "http://localhost:8080")!))
    }
}
