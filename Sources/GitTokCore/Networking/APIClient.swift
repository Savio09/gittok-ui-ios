import Foundation
import CryptoKit

public enum APIError: LocalizedError, Equatable, Sendable {
    case authenticationRequired, untrustedAuthenticationOrigin
    case invalidBaseURL, invalidRepository, invalidSearch, invalidResponse, http(Int, String), decoding, transport(String)
    public var errorDescription: String? { RepositoryFailureMessage.message(for: self) }
}
public enum SourceIndexState: String, Codable, Sendable { case preparing, ready, unsupported, failed, unavailable }

/// Only a dispatched receipt GET can produce this error. Auth and payload validation stay terminal.
struct InterruptedReceiptRead: Error {}

public struct SourceIndexSelection: Equatable, Sendable {
    public let address: RepoAddress
    public let id: Int64
    public let commit: String
}

public protocol RepositoryAPI: Sendable {
    func recordingData(_ reference: RuntimeRecording) async throws -> Data
    func sourceIndex(_ selection: SourceIndexSelection, start: Bool) async throws -> SourceIndexState
    func capabilities() async throws -> ServerCapabilities
    func me() async throws -> AccountIdentity
    func feed(cursor: String?) async throws -> Feed
    func feed(cursor: String?, mode: String?) async throws -> Feed
    func search(query: String, cursor: String?) async throws -> Feed
    func preview(_ address: RepoAddress) async throws -> RepoPreview
    func profile() async throws -> APIProfile
    func updateProfile(_ profile: APIProfile) async throws -> APIProfile
    func savedRepositories() async throws -> [RepoPreview]
    func saveRepository(_ repo: RepoPreview) async throws
    func unsaveRepository(_ address: RepoAddress) async throws
    func recordEvent(_ event: TriageEventPayload) async throws
    func enhanceWalkthrough(_ address: RepoAddress) async throws -> NarratedWalkthrough
    func githubConnection() async throws -> GitHubConnection
    func startGitHubOAuth() async throws -> GitHubOAuthStartResponse
    func disconnectGitHub() async throws
}
extension RepositoryAPI {
    public func recordingData(_ reference: RuntimeRecording) async throws -> Data { throw APIError.invalidResponse }
    public func sourceIndex(_ selection: SourceIndexSelection, start: Bool) async throws -> SourceIndexState { .unavailable }
    public func capabilities() async throws -> ServerCapabilities {
        ServerCapabilities(authEnabled: false, persistence: "unknown", walkthroughsEnabled: false, githubOauthEnabled: false, authenticated: false)
    }
    public func me() async throws -> AccountIdentity { throw APIError.authenticationRequired }
    public func feed(cursor: String?, mode: String?) async throws -> Feed { try await feed(cursor: cursor) }
    public func search(query: String, cursor: String?) async throws -> Feed { throw APIError.http(501, "Repository search is unavailable on this backend.") }
    public func profile() async throws -> APIProfile { throw APIError.authenticationRequired }
    public func updateProfile(_ profile: APIProfile) async throws -> APIProfile { throw APIError.authenticationRequired }
    public func savedRepositories() async throws -> [RepoPreview] { throw APIError.authenticationRequired }
    public func saveRepository(_ repo: RepoPreview) async throws { throw APIError.authenticationRequired }
    public func unsaveRepository(_ address: RepoAddress) async throws { throw APIError.authenticationRequired }
    public func recordEvent(_ event: TriageEventPayload) async throws { throw APIError.authenticationRequired }
    public func enhanceWalkthrough(_ address: RepoAddress) async throws -> NarratedWalkthrough { throw APIError.authenticationRequired }
    public func githubConnection() async throws -> GitHubConnection { throw APIError.authenticationRequired }
    public func startGitHubOAuth() async throws -> GitHubOAuthStartResponse { throw APIError.authenticationRequired }
    public func disconnectGitHub() async throws { throw APIError.authenticationRequired }
}
/// Internal evidence boundary; callers still require durable admission and live operation fences.
protocol ProtectedWalkthroughAPI: Sendable {
    func startWalkthrough(_ request: WalkthroughRequest, actionKey: WalkthroughActionKey) async throws -> WalkthroughReceiptResponse
    func walkthrough(_ receiptID: WalkthroughReceiptID) async throws -> WalkthroughReceiptResponse
}
public struct APIClient: RepositoryAPI, ProtectedWalkthroughAPI, Sendable {
    public let baseURL: URL
    private let session: URLSession
    private let browsingSession: URLSession
    private let browsingTimeout: TimeInterval
    private let authentication: APIAuthentication?
    private var recordingAuthentication: APIAuthentication?
    private var beforeProtectedDispatch: (@Sendable () async throws -> Void)?
    private var protectedEndpoint: WalkthroughEndpoint?
    private var afterReceiptEOF: @Sendable () -> Void = {}
    private var afterReceiptCompletion: @Sendable () -> Void = {}
    private var adviceMonotonic: @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
    private var afterAdviceEOF: @Sendable () -> Void = {}
    private var afterAdviceCompletion: @Sendable () -> Void = {}
    public init(baseURL: URL, session: URLSession? = nil, authentication: APIAuthentication? = nil) {
        self.authentication = authentication
        self.baseURL = baseURL
        self.session = session ?? URLSession(configuration: Self.configuration())
        // Free staging can sleep between visits. Let one anonymous GET wait for startup
        // without extending recording, indexing or authenticated walkthrough requests.
        if let staging = Self.stagingBrowsingConfiguration(for: baseURL) {
            browsingTimeout = staging.timeoutIntervalForRequest
            browsingSession = session ?? URLSession(configuration: staging)
        } else {
            browsingTimeout = 20
            browsingSession = self.session
        }
    }
    private static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        return configuration
    }
    static func stagingBrowsingConfiguration(for baseURL: URL) -> URLSessionConfiguration? {
        guard baseURL.absoluteString == "https://gittok-api-staging.onrender.com" else { return nil }
        let configuration = configuration()
        configuration.timeoutIntervalForRequest = 55
        configuration.timeoutIntervalForResource = 60
        return configuration
    }
    init(protectedEndpoint: WalkthroughEndpoint, session: URLSession? = nil, authentication: APIAuthentication,
         beforeProtectedDispatch: @escaping @Sendable () async throws -> Void,
         afterReceiptEOF: @escaping @Sendable () -> Void = {}, afterReceiptCompletion: @escaping @Sendable () -> Void = {},
         adviceMonotonic: @escaping @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) },
         afterAdviceEOF: @escaping @Sendable () -> Void = {}, afterAdviceCompletion: @escaping @Sendable () -> Void = {}) {
        self.init(baseURL: protectedEndpoint.baseURL, session: session, authentication: authentication)
        self.protectedEndpoint = protectedEndpoint
        self.beforeProtectedDispatch = beforeProtectedDispatch
        self.afterReceiptEOF = afterReceiptEOF
        self.afterReceiptCompletion = afterReceiptCompletion
        self.adviceMonotonic = adviceMonotonic; self.afterAdviceEOF = afterAdviceEOF; self.afterAdviceCompletion = afterAdviceCompletion
    }
    public static func validatedBaseURL(_ value: String) throws -> URL {
        guard let url = SafeURL.link(value.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.query == nil, url.fragment == nil else { throw APIError.invalidBaseURL }
        return url
    }
    public static func defaultBrowsingAddress(configured: String?, localSimulator: Bool) -> String {
        if let configured, let url = URL(string: configured),
           (try? WalkthroughEndpoint(configuredBaseURL: url, allowHTTPForLoopback: localSimulator)) != nil {
            return url.absoluteString
        }
        return localSimulator ? "http://localhost:8080" : ""
    }
    public func feed(cursor: String?) async throws -> Feed {
        try await feed(cursor: cursor, mode: nil)
    }
    public func feed(cursor: String?, mode: String?) async throws -> Feed {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/feed"), resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = []
        if let cursor, !cursor.isEmpty { items.append(URLQueryItem(name: "cursor", value: cursor)) }
        if let mode, !mode.isEmpty { items.append(URLQueryItem(name: "mode", value: mode)) }
        if !items.isEmpty { components.queryItems = items }
        let url = components.url!
        var request = URLRequest(url: url)
        request.timeoutInterval = browsingTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let auth = recordingAuthentication, let header = try? await auth.authorization(for: url) {
            request.setValue(header, forHTTPHeaderField: "Authorization")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: browsingSession, request: request) }
        catch { throw transportError(error) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw httpError(http.statusCode, data: data) }
        do { return try Wire.decoder().decode(Feed.self, from: data) }
        catch { throw APIError.decoding }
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
    public func enhanceWalkthrough(_ address: RepoAddress) async throws -> NarratedWalkthrough {
        guard let auth = recordingAuthentication else { throw APIError.authenticationRequired }
        let url = baseURL
            .appendingPathComponent("v1/repos")
            .appendingPathComponent(address.owner)
            .appendingPathComponent(address.name)
            .appendingPathComponent("walkthrough")
            .appendingPathComponent("enhance")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let header = try await auth.authorization(for: url)
        request.setValue(header, forHTTPHeaderField: "Authorization")
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: session, request: request, limit: 256 * 1024) }
        catch { throw transportError(error) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 401 { throw APIError.authenticationRequired }
        guard (200..<300).contains(http.statusCode) else { throw httpError(http.statusCode, data: data) }
        do { return try Wire.decoder().decode(NarratedWalkthrough.self, from: data) }
        catch { throw APIError.decoding }
    }
    public func githubConnection() async throws -> GitHubConnection {
        guard let auth = recordingAuthentication else { throw APIError.authenticationRequired }
        let url = baseURL.appendingPathComponent("v1/github/connection")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let header = try await auth.authorization(for: url)
        request.setValue(header, forHTTPHeaderField: "Authorization")
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: session, request: request, limit: 32 * 1024) }
        catch { throw transportError(error) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 401 { throw APIError.authenticationRequired }
        guard (200..<300).contains(http.statusCode) else { throw httpError(http.statusCode, data: data) }
        do { return try Wire.decoder().decode(GitHubConnection.self, from: data) }
        catch { throw APIError.decoding }
    }
    public func startGitHubOAuth() async throws -> GitHubOAuthStartResponse {
        guard let auth = recordingAuthentication else { throw APIError.authenticationRequired }
        let url = baseURL.appendingPathComponent("v1/github/oauth/start")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let header = try await auth.authorization(for: url)
        request.setValue(header, forHTTPHeaderField: "Authorization")
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: session, request: request, limit: 32 * 1024) }
        catch { throw transportError(error) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 401 { throw APIError.authenticationRequired }
        guard (200..<300).contains(http.statusCode) else { throw httpError(http.statusCode, data: data) }
        do { return try Wire.decoder().decode(GitHubOAuthStartResponse.self, from: data) }
        catch { throw APIError.decoding }
    }
    public func disconnectGitHub() async throws {
        guard let auth = recordingAuthentication else { throw APIError.authenticationRequired }
        let url = baseURL.appendingPathComponent("v1/github/connection")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "DELETE"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let header = try await auth.authorization(for: url)
        request.setValue(header, forHTTPHeaderField: "Authorization")
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: session, request: request, limit: 32 * 1024) }
        catch { throw transportError(error) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 401 { throw APIError.authenticationRequired }
        guard (200..<300).contains(http.statusCode) else { throw httpError(http.statusCode, data: data) }
    }
    /// Only the deployment configured in the build can receive the account token.
    /// A user-editable browsing address can also contain a base path.
    public func withAccount(configuredBaseURL: URL, allowHTTPForLoopback: Bool = false, token: @escaping @Sendable () async throws -> String?) -> Self {
        var client = self
        client.recordingAuthentication = nil
        if let trusted = try? WalkthroughEndpoint(configuredBaseURL: configuredBaseURL, allowHTTPForLoopback: allowHTTPForLoopback),
           let browsing = try? WalkthroughEndpoint(configuredBaseURL: baseURL, allowHTTPForLoopback: allowHTTPForLoopback),
           trusted == browsing {
            client.recordingAuthentication = APIAuthentication(trustedOrigin: trusted.originURL, allowHTTPForLoopback: allowHTTPForLoopback, tokenProvider: token)
        }
        return client
    }
    public func withRecordingAccount(configuredBaseURL: URL, token: @escaping @Sendable () async throws -> String?) -> Self {
        withAccount(configuredBaseURL: configuredBaseURL, allowHTTPForLoopback: false, token: token)
    }
    public func capabilities() async throws -> ServerCapabilities {
        let url = baseURL.appendingPathComponent("v1/capabilities")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = browsingTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let auth = recordingAuthentication, let header = try? await auth.authorization(for: url) {
            request.setValue(header, forHTTPHeaderField: "Authorization")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: browsingSession, request: request, limit: 64 * 1024) }
        catch { throw transportError(error) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 401 { throw APIError.authenticationRequired }
        guard (200..<300).contains(http.statusCode) else { throw httpError(http.statusCode, data: data) }
        do { return try Wire.decoder().decode(ServerCapabilities.self, from: data) }
        catch { throw APIError.decoding }
    }
    public func me() async throws -> AccountIdentity {
        guard let auth = recordingAuthentication else { throw APIError.authenticationRequired }
        let url = baseURL.appendingPathComponent("v1/me")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(try await auth.authorization(for: url), forHTTPHeaderField: "Authorization")
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: session, request: request, limit: 64 * 1024) }
        catch { throw transportError(error) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 401 { throw APIError.authenticationRequired }
        guard (200..<300).contains(http.statusCode) else { throw httpError(http.statusCode, data: data) }
        do { return try Wire.decoder().decode(AccountIdentity.self, from: data) }
        catch { throw APIError.decoding }
    }
    public func profile() async throws -> APIProfile {
        try await authenticatedJSON(method: "GET", path: "v1/profile", body: Optional<Int>.none)
    }
    public func updateProfile(_ profile: APIProfile) async throws -> APIProfile {
        try await authenticatedJSON(method: "PUT", path: "v1/profile", body: profile)
    }
    public func savedRepositories() async throws -> [RepoPreview] {
        struct SavedList: Decodable, Sendable { let items: [RepoPreview] }
        let result: SavedList = try await authenticatedJSON(method: "GET", path: "v1/saved", body: Optional<Int>.none)
        return result.items
    }
    public func saveRepository(_ repo: RepoPreview) async throws {
        let address = try RepoAddress(repo.slug)
        let _: RepoPreview = try await authenticatedJSON(method: "PUT", path: "v1/saved/\(address.owner)/\(address.name)", body: repo)
    }
    public func unsaveRepository(_ address: RepoAddress) async throws {
        try await authenticatedNoContent(method: "DELETE", path: "v1/saved/\(address.owner)/\(address.name)", body: Optional<Int>.none)
    }
    public func recordEvent(_ event: TriageEventPayload) async throws {
        try await authenticatedNoContent(method: "POST", path: "v1/events", body: event)
    }
    private func authenticatedJSON<Body: Encodable, Response: Decodable & Sendable>(method: String, path: String, body: Body?) async throws -> Response {
        guard let auth = recordingAuthentication else { throw APIError.authenticationRequired }
        let url = baseURL.appendingPathComponent(path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(try await auth.authorization(for: url), forHTTPHeaderField: "Authorization")
        if let body {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            request.httpBody = try encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: session, request: request, limit: 512 * 1024) }
        catch { throw transportError(error) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 401 { throw APIError.authenticationRequired }
        guard (200..<300).contains(http.statusCode) else { throw httpError(http.statusCode, data: data) }
        do { return try Wire.decoder().decode(Response.self, from: data) }
        catch { throw APIError.decoding }
    }
    private func authenticatedNoContent<Body: Encodable>(method: String, path: String, body: Body?) async throws {
        guard let auth = recordingAuthentication else { throw APIError.authenticationRequired }
        let url = baseURL.appendingPathComponent(path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(try await auth.authorization(for: url), forHTTPHeaderField: "Authorization")
        if let body {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            request.httpBody = try encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: session, request: request, limit: 64 * 1024) }
        catch { throw transportError(error) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if http.statusCode == 401 { throw APIError.authenticationRequired }
        guard (200..<300).contains(http.statusCode) else { throw httpError(http.statusCode, data: data) }
    }
    public func recordingData(_ reference: RuntimeRecording) async throws -> Data {
        guard reference.valid else { throw APIError.invalidResponse }
        let address = try RepoAddress(reference.slug)
        let url = baseURL.appendingPathComponent("v1/repos").appendingPathComponent(address.owner)
            .appendingPathComponent(address.name).appendingPathComponent("recordings").appendingPathComponent(reference.id)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("video/mp4", forHTTPHeaderField: "Accept")
        request.setValue("1", forHTTPHeaderField: "X-GitTok-Playback")
        if let recordingAuthentication {
            request.setValue(try await recordingAuthentication.authorization(for: url), forHTTPHeaderField: "Authorization")
        } else if !["localhost", "127.0.0.1", "[::1]", "::1"].contains(baseURL.host?.lowercased() ?? "") {
            throw APIError.untrustedAuthenticationOrigin
        }
        try Task.checkCancellation()
        let (bytes, response) = try await BoundedResponse.load(session: session, request: request, limit: reference.mediaBytes)
        if (response as? HTTPURLResponse)?.statusCode == 401 { throw APIError.authenticationRequired }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.mimeType == "video/mp4",
              http.url == url, bytes.count == reference.mediaBytes,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == reference.mediaSha256
        else { throw APIError.invalidResponse }
        return bytes
    }
    public func sourceIndex(_ selection: SourceIndexSelection, start: Bool) async throws -> SourceIndexState {
        guard ["127.0.0.1", "localhost", "[::1]", "::1"].contains(baseURL.host?.lowercased() ?? "") else { return .unavailable }
        let path = baseURL.appendingPathComponent("v1/repos").appendingPathComponent(selection.address.owner)
            .appendingPathComponent(selection.address.name).appendingPathComponent("source-index")
        guard var url = URLComponents(url: path, resolvingAgainstBaseURL: false) else { throw APIError.invalidBaseURL }
        url.queryItems = [URLQueryItem(name: "id", value: String(selection.id)), URLQueryItem(name: "commit", value: selection.commit)]
        guard let destination = url.url else { throw APIError.invalidBaseURL }
        var request = URLRequest(url: destination)
        request.httpMethod = start ? "POST" : "GET"
        request.setValue("1", forHTTPHeaderField: "X-GitTok-Selection")
        let (data, response) = try await BoundedResponse.load(session: session, request: request, limit: 512)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return .unavailable }
        struct Reply: Decodable { let state: SourceIndexState }
        return try JSONDecoder().decode(Reply.self, from: data).state
    }
    func startWalkthrough(_ request: WalkthroughRequest, actionKey: WalkthroughActionKey) async throws -> WalkthroughReceiptResponse {
        // Fail before authentication; a v2 stored action must never become the legacy `{}` body.
        guard request.version == 1 else { throw WalkthroughIntentError.invalidIdentity }
        let endpoint = try requireProtectedEndpoint()
        let url = endpoint.baseURL.appendingPathComponent("v1/repos").appendingPathComponent(request.owner).appendingPathComponent(request.name).appendingPathComponent("walkthrough")
        var outgoing = URLRequest(url: url)
        outgoing.httpMethod = "POST"; outgoing.httpBody = Data("{}".utf8)
        outgoing.setValue("application/json", forHTTPHeaderField: "Content-Type")
        outgoing.setValue(actionKey.rawValue, forHTTPHeaderField: "Idempotency-Key")
        return try await receipt(outgoing, origin: .postResponse)
    }
    func walkthrough(_ receiptID: WalkthroughReceiptID) async throws -> WalkthroughReceiptResponse {
        let endpoint = try requireProtectedEndpoint()
        let url = endpoint.baseURL.appendingPathComponent("v1/walkthroughs").appendingPathComponent(receiptID.rawValue)
        return try await receipt(URLRequest(url: url), origin: .receiptGET)
    }
    private struct SuccessorBody: Encodable {
        let request_version = 2
        let predecessor_receipt_id: String
        let expected_github_id: UInt64
    }
    func startSuccessor(_ attempt: WalkthroughCoordinator.SuccessorAttempt) async throws -> WalkthroughReceiptResponse {
        let action = try await attempt.claim()
        guard let successor = action.request.successor else { throw WalkthroughIntentError.invalidIdentity }
        let endpoint = try requireProtectedEndpoint()
        let url = endpoint.baseURL.appendingPathComponent("v1/repos").appendingPathComponent(action.request.owner)
            .appendingPathComponent(action.request.name).appendingPathComponent("walkthrough")
        var outgoing = URLRequest(url: url); outgoing.httpMethod = "POST"
        outgoing.httpBody = try IntentEncoding.encode(SuccessorBody(predecessor_receipt_id: successor.predecessorReceiptID.rawValue,
            expected_github_id: successor.expectedGitHubID))
        outgoing.setValue("application/json", forHTTPHeaderField: "Content-Type")
        outgoing.setValue(action.key.rawValue, forHTTPHeaderField: "Idempotency-Key")
        return try await receipt(outgoing, origin: .postResponse)
    }
    /// Created only by this protected API after authentication and the live dispatch gate.
    struct AdviceDispatch: Sendable {
        let outgoing: URLRequest
        let request: WalkthroughAdviceRequest
        let dispatchedAt: Int64
        fileprivate init(outgoing: URLRequest, request: WalkthroughAdviceRequest, dispatchedAt: Int64) {
            self.outgoing = outgoing; self.request = request; self.dispatchedAt = dispatchedAt
        }
    }
    func successorAdvice(_ advice: WalkthroughAdviceRequest) async throws -> VerifiedWalkthroughAdvice {
        let endpoint = try requireProtectedEndpoint()
        guard let authentication, let beforeProtectedDispatch else { throw APIError.untrustedAuthenticationOrigin }
        let url = endpoint.baseURL.appendingPathComponent("v1/walkthroughs").appendingPathComponent(advice.target.predecessorReceiptID.rawValue).appendingPathComponent("successor-advice")
        var outgoing = URLRequest(url: url); outgoing.httpMethod = "POST"; outgoing.timeoutInterval = 20
        outgoing.httpBody = try IntentEncoding.encode(["expected_github_id": advice.target.expectedGitHubID])
        outgoing.setValue("application/json", forHTTPHeaderField: "Content-Type")
        outgoing.setValue("application/json", forHTTPHeaderField: "Accept")
        outgoing.setValue(try await authentication.authorization(for: url), forHTTPHeaderField: "Authorization")
        try await beforeProtectedDispatch()
        try Task.checkCancellation()
        let dispatch = AdviceDispatch(outgoing: outgoing, request: advice, dispatchedAt: adviceMonotonic())
        let completion: BoundedResponse.AdviceCompletion
        do {
            completion = try await BoundedResponse.loadAdviceCompletion(session: session, dispatch: dispatch,
                afterEOF: afterAdviceEOF, afterVerifiedCompletion: afterAdviceCompletion)
        } catch {
            if let failure = error as? APIError { throw failure }
            throw transportError(error)
        }
        if completion.response.statusCode == 401 { throw APIError.authenticationRequired }
        guard completion.response.statusCode == 200 else { throw httpError(completion.response.statusCode, data: completion.data) }
        return try WalkthroughAdviceDecoder.decode(completion)
    }
    private func requireProtectedEndpoint() throws -> WalkthroughEndpoint {
        guard authentication != nil else { throw APIError.authenticationRequired }
        guard let protectedEndpoint else { throw APIError.untrustedAuthenticationOrigin }
        return protectedEndpoint
    }
    private func receipt(_ outgoing: URLRequest, origin: WalkthroughReceiptOrigin) async throws -> WalkthroughReceiptResponse {
        guard let authentication else { throw APIError.authenticationRequired }
        var request = outgoing
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(try await authentication.authorization(for: request.url!), forHTTPHeaderField: "Authorization")
        guard let beforeProtectedDispatch else { throw APIError.untrustedAuthenticationOrigin }
        try await beforeProtectedDispatch()
        try Task.checkCancellation()
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await BoundedResponse.loadReceiptCompletion(session: session, request: request, afterEOF: afterReceiptEOF, afterVerifiedCompletion: afterReceiptCompletion) }
        catch {
            if origin == .receiptGET, let network = error as? URLError,
               [.networkConnectionLost, .timedOut, .notConnectedToInternet, .cannotConnectToHost].contains(network.code) {
                throw InterruptedReceiptRead()
            }
            if let failure = error as? APIError { throw failure }
            throw transportError(error)
        }
        // Verified complete payload is evidence even after cancellation. Durable handoff belongs to the owner.
        if response.statusCode == 401 { throw APIError.authenticationRequired }
        if origin == .receiptGET, [502, 503, 504].contains(response.statusCode),
           response.value(forHTTPHeaderField: "Retry-After") == nil { throw InterruptedReceiptRead() }
        guard response.statusCode == 200 || response.statusCode == 202 else { throw httpError(response.statusCode, data: data) }
        return WalkthroughReceiptDecoder.decode(data, statusCode: response.statusCode, origin: origin)
    }
    private struct ErrorBody: Decodable { let error: String }
    private func get<T: Decodable & Sendable>(_ url: URL) async throws -> T {
        var request = URLRequest(url: url)
        request.timeoutInterval = browsingTimeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data, response: URLResponse
        do { (data, response) = try await BoundedResponse.load(session: browsingSession, request: request) }
        catch { throw transportError(error) }
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw httpError(response.statusCode, data: data) }
        do { return try Wire.decoder().decode(T.self, from: data) }
        catch { throw APIError.decoding }
    }
    private func transportError(_ error: Error) -> Error {
        if Task.isCancelled || (error as? URLError)?.code == .cancelled { return CancellationError() }
        if let error = error as? APIError { return error }
        return APIError.transport((error as? URLError)?.code == .timedOut ? "The server took too long. Try again." : "Could not reach the backend. Check its address and that the server is running.")
    }
    private func httpError(_ code: Int, data: Data) -> APIError {
        let message = (try? JSONDecoder().decode(ErrorBody.self, from: data).error) ?? "Request failed. Try again."
        return .http(code, String(message.prefix(400)))
    }
}
