import XCTest
@testable import GitTokCore

final class AccountConfigurationTests: XCTestCase {
    private func key(_ host: String, prefix: String = "pk_test_") -> String { prefix + Data(host.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "") }
    func testAcceptsNormalizedKeysForDevelopmentAndCustomProductionDomains() {
        let dev = key("example.clerk.accounts.dev$")
        XCTAssertEqual(AccountConfiguration.publishableKey("  " + dev + "\n"), dev)
        let live = key("clerk.example.com$", prefix: "pk_live_")
        XCTAssertEqual(AccountConfiguration.publishableKey(live), live)
    }
    func testRejectsMalformedOrNonHostValuesBeforeConfiguringSDK() {
        for value in ["", "$(CLERK_PUBLISHABLE_KEY)", "pk_test_!", "pk_test_", "sk_test_secret", key("$"), key("https://example.com$"), key("user@example.com$"), key("example.com/path$"), key("example.com:443$"), key("example.com"), key("-bad.example.com$"), key("example..com$")] {
            XCTAssertNil(AccountConfiguration.publishableKey(value), value)
        }
    }
    func testEquivalentKeysHaveTheSameInstanceNamespace() {
        let unpadded = key("Example.clerk.accounts.dev$")
        let padded = "pk_test_" + Data("example.clerk.accounts.dev$".utf8).base64EncodedString()
        XCTAssertEqual(AccountConfiguration.instanceID(unpadded), AccountConfiguration.instanceID(padded))
    }
    @MainActor func testPaidCapabilityRequiresExplicitCompleteTrustedBuildConfiguration() {
        let publishable = key("example.clerk.accounts.dev$")
        func enabled(_ flag: String = "YES", _ endpoint: String = "https://api.example.com", _ deployment: String = "local-v1", _ clerk: String? = nil, debug: Bool = false) -> Bool {
            WalkthroughOwner(configuration: AccountConfiguration.walkthrough(enabled: flag, baseURL: endpoint, deployment: deployment, publishableKey: clerk ?? publishable, allowHTTPForLoopback: debug)).isProtectedCapabilityEnabled
        }
        XCTAssertTrue(enabled())
        XCTAssertFalse(enabled("")); XCTAssertFalse(enabled("$(GITTOK_WALKTHROUGH_ENABLED)"))
        XCTAssertFalse(enabled("YES", "https://api.example.com", ""))
        XCTAssertFalse(enabled("YES", "https://api.example.com", "$(GITTOK_WALKTHROUGH_DEPLOYMENT)"))
        XCTAssertFalse(enabled("YES", "https://api.example.com", "local", "invalid"))
        XCTAssertFalse(enabled("YES", "http://127.0.0.1:18080"))
        XCTAssertTrue(enabled("YES", "http://127.0.0.1:18080", debug: true))
        XCTAssertFalse(enabled("YES", "http://example.com", debug: true))
        for url in ["", "$(GITTOK_WALKTHROUGH_BASE_URL)", "https://user:secret@api.example.com", "https://api.example.com?q=token", "https://api.example.com#fragment"] {
            XCTAssertFalse(enabled("YES", url), url)
        }
    }

}
