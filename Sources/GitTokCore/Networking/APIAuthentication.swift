import Foundation

/// Credentials are requested only for protected operations at a build-configured
/// origin. The user's editable browsing URL is not an authority to share a token.
public struct APIAuthentication: Sendable {
    private let trustedOrigin: String?
    private let tokenProvider: @Sendable () async throws -> String?

    public init(trustedOrigin: URL?, allowHTTPForLoopback: Bool = false,
                tokenProvider: @escaping @Sendable () async throws -> String?) {
        self.trustedOrigin = trustedOrigin.flatMap { Self.origin($0, configuration: true, allowLoopback: allowHTTPForLoopback) }
        self.tokenProvider = tokenProvider
    }
    func authorization(for url: URL) async throws -> String {
        guard let trustedOrigin, Self.origin(url, configuration: false, allowLoopback: true) == trustedOrigin else {
            throw APIError.untrustedAuthenticationOrigin
        }
        try Task.checkCancellation()
        let token = try await tokenProvider()
        try Task.checkCancellation()
        guard let token, !token.isEmpty, token.utf8.count <= 16 * 1024,
              token.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }) else {
            throw APIError.authenticationRequired
        }
        return "Bearer " + token
    }
    private static func origin(_ url: URL, configuration: Bool, allowLoopback: Bool) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil,
              !configuration || ((url.path.isEmpty || url.path == "/") && url.query == nil) else { return nil }
        let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        guard scheme == "https" || (scheme == "http" && allowLoopback && loopback) else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }
}

/// Never forward an API request through a redirect, even to the same host:
/// it could repeat a paid POST or carry credentials to an unintended endpoint.
/// https://developer.apple.com/documentation/foundation/urlsessiontaskdelegate/urlsession(_:task:willperformhttpredirection:newrequest:completionhandler:)
final class APIRequestDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
