import Foundation

/// Public deployment capabilities reported by GET /v1/capabilities.
public struct ServerCapabilities: Codable, Equatable, Sendable {
    public let authEnabled: Bool
    public let persistence: String
    public let walkthroughsEnabled: Bool
    public let githubOauthEnabled: Bool
    public let authenticated: Bool

    public init(authEnabled: Bool, persistence: String, walkthroughsEnabled: Bool, githubOauthEnabled: Bool, authenticated: Bool) {
        self.authEnabled = authEnabled
        self.persistence = persistence
        self.walkthroughsEnabled = walkthroughsEnabled
        self.githubOauthEnabled = githubOauthEnabled
        self.authenticated = authenticated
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
