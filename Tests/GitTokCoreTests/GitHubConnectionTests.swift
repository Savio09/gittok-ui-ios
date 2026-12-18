import XCTest
@testable import GitTokCore

final class GitHubConnectionTests: XCTestCase {
    func testDecodesConnectedAndDisconnectedGitHubConnection() throws {
        let connectedJSON = """
        {"connected":true,"github_login":"octocat","profile_url":"https://github.com/octocat","scope":"read:user","connected_at":"2026-12-18T21:00:00Z"}
        """
        let connected = try Wire.decoder().decode(GitHubConnection.self, from: Data(connectedJSON.utf8))
        XCTAssertTrue(connected.connected)
        XCTAssertEqual(connected.githubLogin, "octocat")
        XCTAssertEqual(connected.scope, "read:user")
        XCTAssertEqual(connected.safeProfileURL?.absoluteString, "https://github.com/octocat")

        let disconnected = try Wire.decoder().decode(GitHubConnection.self, from: Data(#"{"connected":false}"#.utf8))
        XCTAssertFalse(disconnected.connected)
        XCTAssertNil(disconnected.githubLogin)
        XCTAssertNil(disconnected.safeProfileURL)
    }

    func testDecodesOAuthStartResponse() throws {
        let json = """
        {"authorize_url":"https://github.com/login/oauth/authorize?scope=read%3Auser&state=abc","state":"abc"}
        """
        let resp = try Wire.decoder().decode(GitHubOAuthStartResponse.self, from: Data(json.utf8))
        XCTAssertEqual(resp.state, "abc")
        XCTAssertEqual(resp.safeAuthorizeURL?.host, "github.com")
    }

    @MainActor
    func testFeedStoreResetClearsSignedInItemsForSignOut() async throws {
        struct StubAPI: RepositoryAPI {
            func feed(cursor: String?) async throws -> Feed {
                let json = """
                {"subtitle":"For You","items":[{"id":"acme/a","owner":"acme","name":"a","slug":"acme/a","kind":"cli","description":"d","github_url":"https://github.com/acme/a"}],"next_cursor":"c2"}
                """
                return try Wire.decoder().decode(Feed.self, from: Data(json.utf8))
            }
            func preview(_ address: RepoAddress) async throws -> RepoPreview { throw APIError.invalidResponse }
        }
        let store = FeedStore(api: StubAPI())
        await store.refresh(mode: "for_you")
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.subtitle, "For You")
        XCTAssertEqual(store.nextCursor, "c2")

        store.reset()
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(store.subtitle)
        XCTAssertNil(store.mode)
        XCTAssertNil(store.nextCursor)
    }
}
