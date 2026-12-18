import Foundation

/// Public deployment capabilities reported by GET /v1/capabilities.
public struct ServerCapabilities: Codable, Equatable, Sendable {
    public let authEnabled: Bool
    public let persistence: String
    public let walkthroughsEnabled: Bool
    public let codeWalkthroughsEnabled: Bool
    public let aiWalkthroughsEnabled: Bool
    public let aiBudgetAvailable: Bool
    public let githubOauthEnabled: Bool
    public let authenticated: Bool

    public init(
        authEnabled: Bool,
        persistence: String,
        walkthroughsEnabled: Bool,
        githubOauthEnabled: Bool,
        authenticated: Bool,
        codeWalkthroughsEnabled: Bool = false,
        aiWalkthroughsEnabled: Bool = false,
        aiBudgetAvailable: Bool = false
    ) {
        self.authEnabled = authEnabled
        self.persistence = persistence
        self.walkthroughsEnabled = walkthroughsEnabled
        self.codeWalkthroughsEnabled = codeWalkthroughsEnabled
        self.aiWalkthroughsEnabled = aiWalkthroughsEnabled
        self.aiBudgetAvailable = aiBudgetAvailable
        self.githubOauthEnabled = githubOauthEnabled
        self.authenticated = authenticated
    }

    private enum CodingKeys: String, CodingKey {
        case authEnabled, persistence, walkthroughsEnabled
        case codeWalkthroughsEnabled, aiWalkthroughsEnabled, aiBudgetAvailable
        case githubOauthEnabled, authenticated
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        authEnabled = try values.decode(Bool.self, forKey: .authEnabled)
        persistence = try values.decode(String.self, forKey: .persistence)
        walkthroughsEnabled = try values.decode(Bool.self, forKey: .walkthroughsEnabled)
        codeWalkthroughsEnabled = try values.decodeIfPresent(Bool.self, forKey: .codeWalkthroughsEnabled) ?? false
        aiWalkthroughsEnabled = try values.decodeIfPresent(Bool.self, forKey: .aiWalkthroughsEnabled) ?? false
        aiBudgetAvailable = try values.decodeIfPresent(Bool.self, forKey: .aiBudgetAvailable) ?? false
        githubOauthEnabled = try values.decode(Bool.self, forKey: .githubOauthEnabled)
        authenticated = try values.decode(Bool.self, forKey: .authenticated)
    }
}

/// Verified server-side account state reported by GET /v1/me.
public struct AccountIdentity: Codable, Equatable, Sendable {
    public let principalId: String
    public let authProvider: String
    public let createdAt: String
    public let hasProfile: Bool
    public let savedCount: Int

    public init(principalId: String, authProvider: String, createdAt: String, hasProfile: Bool, savedCount: Int) {
        self.principalId = principalId
        self.authProvider = authProvider
        self.createdAt = createdAt
        self.hasProfile = hasProfile
        self.savedCount = savedCount
    }
}

/// Optional read-only GitHub identity connection reported by GET /v1/github/connection.
public struct GitHubConnection: Codable, Equatable, Sendable {
    public let connected: Bool
    public let githubLogin: String?
    public let profileUrl: String?
    public let scope: String?
    public let connectedAt: String?

    public var safeProfileURL: URL? { SafeURL.link(profileUrl) }

    public init(connected: Bool, githubLogin: String? = nil, profileUrl: String? = nil, scope: String? = nil, connectedAt: String? = nil) {
        self.connected = connected
        self.githubLogin = githubLogin
        self.profileUrl = profileUrl
        self.scope = scope
        self.connectedAt = connectedAt
    }
}

/// Authorization URL and single-use state returned by POST /v1/github/oauth/start.
public struct GitHubOAuthStartResponse: Codable, Equatable, Sendable {
    public let authorizeUrl: String
    public let state: String

    public var safeAuthorizeURL: URL? { SafeURL.link(authorizeUrl) }

    public init(authorizeUrl: String, state: String) {
        self.authorizeUrl = authorizeUrl
        self.state = state
    }
}
