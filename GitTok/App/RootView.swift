import SwiftUI
import GitTokCore

struct RootView: View {
    let baseURL: String
    @Environment(AccountSession.self) private var account
    private var api: any RepositoryAPI {
        if let url = try? APIClient.validatedBaseURL(baseURL) {
            let owner = account.owner
            let sessionID = account.sessionID
            let authentication: APIAuthentication? = account.signedIn ? APIAuthentication(
                trustedOrigin: trustedAuthenticationOrigin,
                allowHTTPForLoopback: allowLocalAuthentication
            ) { try await account.token(for: owner, sessionID: sessionID) } : nil
            return APIClient(baseURL: url, authentication: authentication)
        }
        return UnavailableRepositoryAPI()
    }
    // This authority comes from the build, independently of editable settings.
    private var trustedAuthenticationOrigin: URL? {
        #if DEBUG
        if let configured = ProcessInfo.processInfo.environment["GITTOK_AUTH_ORIGIN"] {
            return URL(string: configured)
        }
        #endif
        return (Bundle.main.object(forInfoDictionaryKey: "GITTOK_AUTH_ORIGIN") as? String).flatMap(URL.init(string:))
    }
    private var allowLocalAuthentication: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }
    var body: some View {
        FolioAppShell(api: api, owner: account.owner)
            .id(account.owner.storageID + ":" + (account.sessionID ?? "guest"))
            .onChange(of: account.owner) { _, _ in account.isPresented = false }
    }
}
