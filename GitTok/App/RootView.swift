import SwiftUI
import GitTokCore

struct RootView: View {
    let baseURL: String
    let walkthrough: WalkthroughOwner
    let navigation: FolioNavigation
    @Environment(AccountSession.self) private var account
    private var api: any RepositoryAPI {
        if let url = try? APIClient.validatedBaseURL(baseURL) { return APIClient(baseURL: url) }
        return UnavailableRepositoryAPI()
    }
    var body: some View {
        FolioAppShell(api: api, owner: account.owner, walkthrough: walkthrough, navigation: navigation)
            .id(walkthrough.navigationGeneration)
            .onChange(of: account.owner) { _, _ in account.isPresented = false }
    }
}
