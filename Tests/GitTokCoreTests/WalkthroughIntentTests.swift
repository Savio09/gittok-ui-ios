import XCTest
@testable import GitTokCore

final class WalkthroughIntentTests: XCTestCase {
    func testActionKeyUsesExactLiteralAlphabetAndByteBounds() throws {
        for value in [String(repeating: "a", count: 16), String(repeating: "Z", count: 128), "AbC012_:.--------"] {
            XCTAssertEqual(try WalkthroughActionKey(value).rawValue, value)
        }
        for value in ["", String(repeating: "a", count: 15), String(repeating: "a", count: 129), "abcdefghijklmnop\n", "abcdefghijklmnop/", "abcdefghijklmnopé", "abcdefghijklmnop "] {
            XCTAssertThrowsError(try WalkthroughActionKey(value), value)
        }
    }

    func testEveryASCIIByteAgainstLiteralActionKeyGrammar() throws {
        let alphabet = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_:.-"
        for byte in UInt8(0)...UInt8(127) {
            let suffix = String(UnicodeScalar(byte))
            let candidate = "abcdefghijklmnop" + suffix
            if alphabet.contains(suffix) { XCTAssertNoThrow(try WalkthroughActionKey(candidate)) }
            else { XCTAssertThrowsError(try WalkthroughActionKey(candidate), "byte \(byte)") }
        }
    }

    func testRequestPreservesBackendValidityAndCanonicalizesCase() throws {
        let request = try WalkthroughRequest(RepoAddress("Owner/Project.Name"))
        XCTAssertEqual(request.owner, "owner")
        XCTAssertEqual(request.name, "project.name")
        XCTAssertNoThrow(try WalkthroughRequest(RepoAddress(String(repeating: "a", count: 39) + "/" + String(repeating: "b", count: 100))))
        XCTAssertThrowsError(try RepoAddress(String(repeating: "a", count: 40) + "/repo"))
        XCTAssertThrowsError(try RepoAddress("owner/" + String(repeating: "a", count: 101)))
    }

    func testScopeNormalizesOriginButPartitionsAccountRealmAndPath() throws {
        let scope = try makeScope()
        XCTAssertEqual(scope, try makeScope(url: "https://API.example.com:443/api/"))
        for other in [try makeScope(instance: "other"), try makeScope(user: "other"), try makeScope(url: "https://api.example.com:444/api"), try makeScope(url: "https://api.example.com/other"), try makeScope(deployment: "other"), try makeScope(realm: "other")] {
            XCTAssertNotEqual(scope, other)
        }
        XCTAssertEqual(scope.digest.count, 64)
        XCTAssertTrue(scope.digest.allSatisfy { "0123456789abcdef".contains($0) })
        // Structured inputs cannot collide through delimiter placement.
        XCTAssertNotEqual(try makeScope(instance: "a:b", user: "c"), try makeScope(instance: "a", user: "b:c"))
    }

    func testScopeRejectsGuestUntrustedURLAndUnboundedMaterial() throws {
        XCTAssertThrowsError(try WalkthroughScope(owner: .guest, configuredBaseURL: URL(string: "https://api.example.com")!, deployment: "d", realm: "r"))
        for url in ["http://api.example.com", "https://user@api.example.com", "https://api.example.com?a=b", "https://api.example.com#fragment", "https://api.example.com/a/../b", "https://api.example.com/%61pi", "https://api.example.com//api", "https://api.example.com/api//", "https://api.example.com:0"] {
            XCTAssertThrowsError(try makeScope(url: url), url)
        }
        XCTAssertThrowsError(try makeScope(instance: String(repeating: "a", count: 257)))
        XCTAssertThrowsError(try makeScope(user: String(repeating: "é", count: 129)))
        XCTAssertThrowsError(try makeScope(deployment: String(repeating: "x", count: 1024)))
        XCTAssertNoThrow(try makeScope(instance: String(repeating: "a", count: 256), user: String(repeating: "b", count: 256)))
    }

    private func makeScope(instance: String = "clerk.example", user: String = "user_A", url: String = "https://api.example.com/api", deployment: String = "deploy", realm: String = "realm") throws -> WalkthroughScope {
        try WalkthroughScope(owner: .account(instance: instance, userID: user), configuredBaseURL: URL(string: url)!, deployment: deployment, realm: realm)
    }
}
