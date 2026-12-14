import Foundation

/// Construct only from trusted configuration. Browsing URLs and disk scopes grant no authority.
struct WalkthroughEndpoint: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: Int
    let path: String
    let baseURL: URL

    var originURL: URL {
        var origin = URLComponents()
        origin.scheme = scheme; origin.host = host; origin.port = port
        return origin.url! // The same components were validated during construction.
    }

    init(configuredBaseURL: URL, allowHTTPForLoopback: Bool = false) throws {
        guard let url = URLComponents(url: configuredBaseURL, resolvingAgainstBaseURL: false),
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
        guard (1...65535).contains(port), path.utf8.count <= 1024,
              IntentEncoding.ascii(path, alphabet: IntentEncoding.alphanumeric + "/-._~"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { throw WalkthroughIntentError.invalidIdentity }
        var canonical = URLComponents()
        canonical.scheme = scheme; canonical.host = host; canonical.port = port; canonical.percentEncodedPath = path
        guard let baseURL = canonical.url else { throw WalkthroughIntentError.invalidIdentity }
        self.scheme = scheme; self.host = host; self.port = port; self.path = path; self.baseURL = baseURL
    }
}
