import CryptoKit
import Foundation

public enum WalkthroughIntentError: Error, Equatable, Sendable {
    case invalidIdentity, invalidSnapshot, capacity, arithmeticOverflow
}

public struct WalkthroughActionKey: Hashable, Sendable {
    public let rawValue: String
    public init(_ value: String) throws {
        guard (16...128).contains(value.utf8.count), IntentEncoding.ascii(value, alphabet: IntentEncoding.alphanumeric + "_:.-") else { throw WalkthroughIntentError.invalidIdentity }
        rawValue = value
    }
}

/// Immutable submission description. Route lookup deliberately uses only owner/name.
struct WalkthroughSuccessorRequest: Hashable, Sendable {
    let predecessorReceiptID: WalkthroughReceiptID
    let expectedGitHubID: UInt64
    init(predecessorReceiptID: String, expectedGitHubID: UInt64) throws {
        guard predecessorReceiptID.utf8.count == 32,
              IntentEncoding.ascii(predecessorReceiptID, alphabet: "0123456789abcdef"),
              expectedGitHubID > 0, expectedGitHubID <= UInt64(Int64.max) else { throw WalkthroughIntentError.invalidIdentity }
        self.predecessorReceiptID = try WalkthroughReceiptID(predecessorReceiptID)
        self.expectedGitHubID = expectedGitHubID
    }
}

public struct WalkthroughRequest: Hashable, Sendable {
    public let owner: String
    public let name: String
    private enum Description: Hashable, Sendable { case v1, successor(WalkthroughSuccessorRequest) }
    private let description: Description
    var version: Int { successor == nil ? 1 : 2 }
    var successor: WalkthroughSuccessorRequest? {
        if case let .successor(value) = description { return value }; return nil
    }
    func sameRoute(as other: Self) -> Bool { owner == other.owner && name == other.name }
    init(_ address: RepoAddress, successor: WalkthroughSuccessorRequest) throws {
        let route = try Self(address)
        owner = route.owner; name = route.name; description = .successor(successor)
    }
    public init(_ address: RepoAddress) throws {
        // RepoAddress enforces the backend's ASCII grammar and 39/100 limits.
        let validated = try RepoAddress(address.slug)
        owner = validated.owner.lowercased(); name = validated.name.lowercased(); description = .v1
    }
}

/// A partition reconstructed from trusted account/build inputs, never authentication authority.
public struct WalkthroughScope: Hashable, Sendable {
    let digest: String
    public init(owner: PreferenceOwner, configuredBaseURL: URL, deployment: String, realm: String,
                allowHTTPForLoopback: Bool = false) throws {
        guard case let .account(instance, userID) = owner,
              Self.bounded(instance, 256), Self.bounded(userID, 256),
              Self.bounded(deployment, 1024), Self.bounded(realm, 1024) else { throw WalkthroughIntentError.invalidIdentity }
        let endpoint = try WalkthroughEndpoint(configuredBaseURL: configuredBaseURL, allowHTTPForLoopback: allowHTTPForLoopback)
        guard endpoint.path.utf8.count + deployment.utf8.count + realm.utf8.count <= 1024 else { throw WalkthroughIntentError.invalidIdentity }
        // Versioned structured encoding prevents ambiguous delimiter concatenation.
        digest = IntentEncoding.digest(try IntentEncoding.encode(["walkthrough-scope-v1", instance, userID, endpoint.scheme, endpoint.host, String(endpoint.port), endpoint.path, deployment, realm]))
    }
    private static func bounded(_ value: String, _ limit: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= limit && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }
}

struct WalkthroughReceiptID: Hashable, Sendable {
    let rawValue: String
    init(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 200, IntentEncoding.ascii(value, alphabet: IntentEncoding.alphanumeric + "-_") else { throw WalkthroughIntentError.invalidIdentity }
        rawValue = value
    }
}

/// Bounded informational code; never a source of retry or replacement permission.
struct WalkthroughReason: Equatable, Sendable {
    let rawValue: String
    init(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count <= 128 else { throw WalkthroughIntentError.invalidIdentity }
        rawValue = value
    }
}

enum WalkthroughActionPhase: String, Codable, Sendable { case prepared, possiblySubmitted, receipt, terminal }
enum WalkthroughActionState: String, Codable, CaseIterable, Sendable {
    case probe, queued, reading, writing, reviewing, publishing, ready, failed, interrupted, unavailable, expired, cancelled, unknown
    var isPending: Bool { [.probe, .queued, .reading, .writing, .reviewing, .publishing].contains(self) }
}

enum IntentEncoding {
    static let alphanumeric = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    static func ascii(_ value: String, alphabet: String) -> Bool { value.utf8.allSatisfy { alphabet.utf8.contains($0) } }
    // https://developer.apple.com/documentation/foundation/jsonencoder/outputformatting-swift.struct/sortedkeys
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
    // https://developer.apple.com/documentation/cryptokit/sha256
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func isDigest(_ value: String) -> Bool { value.utf8.count == 64 && ascii(value, alphabet: "0123456789abcdef") }
}
