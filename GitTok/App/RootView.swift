import SwiftUI
import GitTokCore

struct RootView: View {
    let baseURL: String
    let walkthrough: WalkthroughOwner
    let navigation: FolioNavigation
    let foregroundReturn: UInt64
    @Environment(AccountSession.self) private var account
    private var api: any RepositoryAPI {
        if let url = try? APIClient.validatedBaseURL(baseURL) { return account.browsingAPI(at: url) }
        return UnavailableRepositoryAPI()
    }
    var body: some View {
        FolioAppShell(api: api, owner: account.owner, walkthrough: walkthrough, navigation: navigation,
                      sourceEndpoint: try? APIClient.validatedBaseURL(baseURL), foregroundReturn: foregroundReturn)
            .id(walkthrough.navigationGeneration)
            .onChange(of: account.owner) { _, _ in account.isPresented = false }
    }
}
