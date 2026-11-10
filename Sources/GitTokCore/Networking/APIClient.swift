import Foundation

public enum APIError: LocalizedError, Equatable, Sendable {
    case authenticationRequired, untrustedAuthenticationOrigin
    case invalidBaseURL, invalidRepository, invalidSearch, invalidResponse, http(Int, String), decoding, transport(String)
    public var errorDescription: String? {
        switch self {
        case .authenticationRequired: "Sign in to generate or reopen an account walkthrough."
        case .untrustedAuthenticationOrigin: "Walkthrough authentication is not configured for this backend. Public browsing is still available."
        case .invalidBaseURL: "Enter an HTTP or HTTPS server address without credentials, query, or fragment."
        case .invalidRepository: "Enter a GitHub repository as owner/repository."
        case .invalidSearch: "Enter a search up to 256 bytes without control characters."
        case .invalidResponse: "The server returned an invalid response."
        case .http(let code, let message): "Server error \(code): \(message)"
        case .decoding: "The server response could not be read. Check that this backend supports GitTok’s preview API."
        case .transport(let message): message
        }
    }
}
public protocol RepositoryAPI: Sendable {
    func feed(cursor: String?) async throws -> Feed
    func search(query: String, cursor: String?) async throws -> Feed
    func preview(_ address: RepoAddress) async throws -> RepoPreview
    func startWalkthrough(_ address: RepoAddress) async throws -> WalkthroughJob
    func walkthrough(_ id: String) async throws -> WalkthroughJob
}
extension RepositoryAPI {
    public func search(query: String, cursor: String?) async throws -> Feed { throw APIError.http(501, "Repository search is unavailable on this backend.") }
    public func startWalkthrough(_ address: RepoAddress) async throws -> WalkthroughJob { throw APIError.http(501, "Walkthrough unavailable") }
    public func walkthrough(_ id: String) async throws -> WalkthroughJob { throw APIError.http(501, "Walkthrough unavailable") }
}
public struct APIClient: RepositoryAPI, Sendable {
    public let baseURL: URL
    private let session: URLSession
    private let authentication: APIAuthentication?
    public init(baseURL: URL, session: URLSession? = nil, authentication: APIAuthentication? = nil) {
        self.authentication = authentication
        self.baseURL = baseURL
        if let session { self.session = session } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: configuration)
        }
    }
    public static func validatedBaseURL(_ value: String) throws -> URL {
        guard let url = SafeURL.link(value.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.query == nil, url.fragment == nil else { throw APIError.invalidBaseURL }
        return url
    }
    public func feed(cursor: String?) async throws -> Feed {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/feed"), resolvingAgainstBaseURL: false)!
        if let cursor, !cursor.isEmpty { components.queryItems = [URLQueryItem(name: "cursor", value: cursor)] }
        return try await get(components.url!)
    }
    public static func validatedSearchQuery(_ value: String) throws -> String {
        let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.utf8.count <= 256,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw APIError.invalidSearch }
        return query
    }
    public func search(query: String, cursor: String?) async throws -> Feed {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/repos/search"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "q", value: try Self.validatedSearchQuery(query))]
        if let cursor, !cursor.isEmpty { components.queryItems!.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await get(components.url!)
    }
    public func preview(_ address: RepoAddress) async throws -> RepoPreview {
        try await get(baseURL.appendingPathComponent("v1/repos").appendingPathComponent(address.owner).appendingPathComponent(address.name).appendingPathComponent("preview"))
    }
    public func startWalkthrough(_ address: RepoAddress) async throws -> WalkthroughJob {
        try await get(baseURL.appendingPathComponent("v1/repos").appendingPathComponent(address.owner).appendingPathComponent(address.name).appendingPathComponent("walkthrough"), method: "POST", protected: true)
    }
    public func walkthrough(_ id: String) async throws -> WalkthroughJob {
        guard !id.isEmpty, id.utf8.count <= 200, id.unicodeScalars.allSatisfy(CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_").contains) else { throw APIError.invalidResponse }
        return try await get(baseURL.appendingPathComponent("v1/walkthroughs").appendingPathComponent(id), protected: true)
    }
    // BoundedResponse cancels streams before they exceed the decoded byte ceiling.
    private struct ErrorBody: Decodable { let error: String }
    private func get<T: Decodable & Sendable>(_ url: URL, method: String = "GET", protected: Bool = false) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if method == "POST" {
            request.httpBody = Data("{}".utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if protected, let authentication {
            request.setValue(try await authentication.authorization(for: url), forHTTPHeaderField: "Authorization")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: session, request: request) }
        catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if let error = error as? APIError { throw error }
            throw APIError.transport((error as? URLError)?.code == .timedOut ? "The server took too long. Try again." : "Could not reach the backend. Check its address and that the server is running.")
        }
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if protected, response.statusCode == 401 { throw APIError.authenticationRequired }
        guard (200..<300).contains(response.statusCode) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data).error) ?? "Request failed. Try again."
            throw APIError.http(response.statusCode, String(message.prefix(400)))
        }
        do { return try Wire.decoder().decode(T.self, from: data) }
        catch { throw APIError.decoding }
    }
}
