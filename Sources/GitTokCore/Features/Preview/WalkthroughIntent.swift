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

/// The immutable route for the fixed version-one `{}` request body.
public struct WalkthroughRequest: Hashable, Sendable {
    public let owner: String
    public let name: String
    public init(_ address: RepoAddress) throws {
        // RepoAddress enforces the backend's ASCII grammar and 39/100 limits.
        let validated = try RepoAddress(address.slug)
        owner = validated.owner.lowercased(); name = validated.name.lowercased()
    }
}

/// A partition reconstructed from trusted account/build inputs, never authentication authority.
public struct WalkthroughScope: Hashable, Sendable {
    let digest: String
    public init(owner: PreferenceOwner, configuredBaseURL: URL, deployment: String, realm: String,
                allowHTTPForLoopback: Bool = false) throws {
        guard case let .account(instance, userID) = owner,
              Self.bounded(instance, 256), Self.bounded(userID, 256),
              Self.bounded(deployment, 1024), Self.bounded(realm, 1024),
              let url = URLComponents(url: configuredBaseURL, resolvingAgainstBaseURL: false),
              let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(),
              !host.isEmpty, host.utf8.count <= 253,
              IntentEncoding.ascii(host, alphabet: IntentEncoding.alphanumeric + ".-:[]"),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { throw WalkthroughIntentError.invalidIdentity }
        let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        guard scheme == "https" || (scheme == "http" && allowHTTPForLoopback && loopback) else { throw WalkthroughIntentError.invalidIdentity }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        var path = url.percentEncodedPath
        guard !path.contains("//") else { throw WalkthroughIntentError.invalidIdentity }
        if path.hasSuffix("/") { path.removeLast() }
        guard (1...65535).contains(port),
              IntentEncoding.ascii(path, alphabet: IntentEncoding.alphanumeric + "/-._~"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              path.utf8.count + deployment.utf8.count + realm.utf8.count <= 1024 else { throw WalkthroughIntentError.invalidIdentity }
        // Versioned structured encoding prevents ambiguous delimiter concatenation.
        digest = IntentEncoding.digest(try IntentEncoding.encode(["walkthrough-scope-v1", instance, userID, scheme, host, String(port), path, deployment, realm]))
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
