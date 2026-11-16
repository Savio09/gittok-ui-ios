import SwiftUI
import GitTokCore

@main struct GitTokApp: App {
    @State private var account: AccountSession
    @State private var walkthrough: WalkthroughOwner
    @State private var navigation = FolioNavigation()
    @AppStorage("backendURL") private var storedURL = "http://localhost:8080"
    @Environment(\.scenePhase) private var scenePhase
    private var baseURL: String { ProcessInfo.processInfo.environment["GITTOK_BASE_URL"] ?? storedURL }
    init() {
        let account = AccountSession()
        let walkthrough = WalkthroughOwner(configuration: account.walkthroughConfiguration)
        account.connect(walkthrough)
        _account = State(initialValue: account); _walkthrough = State(initialValue: walkthrough)
    }
    var body: some Scene {
        WindowGroup {
            RootView(baseURL: baseURL, walkthrough: walkthrough, navigation: navigation).id(baseURL)
                .environment(account).tint(Folio.accentText).preferredColorScheme(.light)
                .onOpenURL { url in Task { await account.handle(url) } }
                .onChange(of: scenePhase, initial: true) { _, phase in account.updateContext(baseURL: baseURL, foreground: phase == .active) }
                .onChange(of: baseURL) { _, value in account.updateContext(baseURL: value, foreground: scenePhase == .active) }
                .onChange(of: walkthrough.navigationGeneration, initial: true) { _, generation in navigation.synchronize(generation, owner: walkthrough) }
                .task { await account.startWalkthroughOwner() }
                #if DEBUG && targetEnvironment(simulator)
                .safeAreaInset(edge: .top, spacing: 0) { SessionFixtureControls(account: account, owner: walkthrough) }
                #endif
        }
    }
}
