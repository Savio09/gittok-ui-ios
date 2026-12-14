import SwiftUI
import GitTokCore

enum AppConnection {
    static var preferences: UserDefaults {
        #if DEBUG && targetEnvironment(simulator)
        // A fresh UI-test profile must not inherit a developer's saved server.
        if let suite = ProcessInfo.processInfo.environment["GITTOK_PREFERENCES_SUITE"],
           suite.hasPrefix("dev.gittok."), let defaults = UserDefaults(suiteName: suite) {
            return defaults
        }
        #endif
        return .standard
    }
    static let defaultAddress: String = {
        #if DEBUG && targetEnvironment(simulator)
        let localSimulator = true
        #else
        let localSimulator = false
        #endif
        let configured = Bundle.main.object(forInfoDictionaryKey: "GITTOK_WALKTHROUGH_BASE_URL") as? String
        let publicAddress = Bundle.main.object(forInfoDictionaryKey: "GITTOK_PUBLIC_BASE_URL") as? String
        let address = configured?.isEmpty == false ? configured : publicAddress
        return APIClient.defaultBrowsingAddress(configured: address, localSimulator: localSimulator)
    }()
}

@main struct GitTokApp: App {
    @State private var account: AccountSession
    @State private var walkthrough: WalkthroughOwner
    @State private var navigation = FolioNavigation()
    @State private var backgrounded = false
    @State private var foregroundReturn: UInt64 = 0
    @AppStorage("backendURL", store: AppConnection.preferences) private var storedURL: String?
    @Environment(\.scenePhase) private var scenePhase
    private var baseURL: String { ProcessInfo.processInfo.environment["GITTOK_BASE_URL"] ?? storedURL ?? AppConnection.defaultAddress }
    init() {
        let account = AccountSession()
        let walkthrough = account.makeWalkthroughOwner()
        account.connect(walkthrough)
        _account = State(initialValue: account); _walkthrough = State(initialValue: walkthrough)
    }
    var body: some Scene {
        WindowGroup {
            RootView(baseURL: baseURL, walkthrough: walkthrough, navigation: navigation, foregroundReturn: foregroundReturn).id(baseURL)
                .environment(account).tint(Folio.accentText).preferredColorScheme(.light)
                .onOpenURL { url in Task { await account.handle(url) } }
                // Only background → active creates return demand; inactive interruptions merely pause.
                // https://developer.apple.com/documentation/swiftui/scenephase
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .background { backgrounded = true }
                    if phase == .active && backgrounded { foregroundReturn &+= 1; backgrounded = false }
                    account.updateContext(baseURL: baseURL, foreground: phase == .active, sourceReturn: foregroundReturn)
                }
                .onChange(of: baseURL) { _, value in account.updateContext(baseURL: value, foreground: scenePhase == .active) }
                .onChange(of: walkthrough.navigationGeneration, initial: true) { _, generation in navigation.synchronize(generation, owner: walkthrough) }
                .task { await account.startWalkthroughOwner() }
                #if DEBUG && targetEnvironment(simulator)
                .safeAreaInset(edge: .top, spacing: 0) { SessionFixtureControls(account: account, owner: walkthrough) }
                #endif
        }
    }
}
