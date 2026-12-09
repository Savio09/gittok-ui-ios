import Foundation

/// Copy for ordinary browsing screens. Typed error details remain available to control flow.
public enum RepositoryFailureMessage {
    private static let unavailable = "We couldn’t load this information. Please try again."
    private static let connection = "We couldn’t connect to GitTok. Check your connection and try again."
    private static let timeout = "This is taking longer than expected. Please try again."

    public static func message(for error: any Error) -> String {
        guard let error = error as? APIError else {
            if let network = error as? URLError { return network.code == .timedOut ? timeout : connection }
            return unavailable
        }
        switch error {
        case .authenticationRequired: return "Sign in to generate or reopen an account walkthrough."
        case .untrustedAuthenticationOrigin: return "Account walkthroughs are unavailable right now. You can still browse projects."
        case .invalidBaseURL: return "Enter an HTTP or HTTPS server address without credentials, query, or fragment."
        case .invalidRepository: return "Enter a GitHub repository as owner/repository."
        case .invalidSearch: return "Try a shorter search using ordinary text."
        case .invalidResponse, .decoding: return "We couldn’t read this response. Please try again."
        case .transport: return connection
        case .http(503, "GitHub temporarily unavailable"):
            return "GitHub couldn’t provide repository data right now. Try again later."
        case .http(let status, _):
            switch status {
            case 401: return "Sign in to continue."
            case 403: return "This information isn’t accessible right now."
            case 404: return "This information is no longer available at this address."
            case 408, 504: return timeout
            case 429: return "Requests are temporarily limited. Wait a moment and try again."
            case 500...599: return "GitTok is temporarily unavailable. Please try again later."
            default: return unavailable
            }
        }
    }
}
