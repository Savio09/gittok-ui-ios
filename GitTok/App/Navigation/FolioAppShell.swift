import SwiftUI
import Observation
import GitTokCore

struct RepositoryRoute: Hashable {
    let intent: WalkthroughOwner.Route
    var evidence = false
    var sourceOrigin: SavedSourceOrigin?
    var address: RepoAddress { intent.address }
}
enum AppTab: String, CaseIterable { case discover, saved, profile }
enum AppSheet: String, Identifiable { case search, filters, lookup, settings, account; var id: String { rawValue } }

/// Retained outside source-client, current-account and session view identities.
@MainActor @Observable final class FolioNavigation {
    var tab = AppTab.discover
    var paths: [AppTab: [RepositoryRoute]] = [:]
    var sheetOrigin = AppTab.discover
    var sheet: AppSheet?
    var pendingRoute: RepositoryRoute?
    var pendingLookup = false
    private var generation: UUID?
    func synchronize(_ generation: UUID, owner: WalkthroughOwner) {
        guard self.generation != generation else { return }
        for routes in paths.values { for route in routes { owner.dismiss(route.intent) } }
        if let pendingRoute { owner.dismiss(pendingRoute.intent) }
        paths = [:]; pendingRoute = nil; pendingLookup = false; sheet = nil; tab = .discover
        self.generation = generation
    }
    func replacePath(_ routes: [RepositoryRoute], for tab: AppTab, owner: WalkthroughOwner) {
        let retained = Set(routes.map(\.intent))
        for old in paths[tab, default: []] where !retained.contains(old.intent) { owner.dismiss(old.intent) }
        paths[tab] = routes
    }
    func stage(_ route: RepositoryRoute?, owner: WalkthroughOwner) {
        if let pendingRoute, pendingRoute != route { owner.dismiss(pendingRoute.intent) }
        pendingRoute = route
    }
}

struct FolioAppShell: View {
    let api: any RepositoryAPI
    let owner: PreferenceOwner
    let walkthrough: WalkthroughOwner
    let sourceEndpoint: URL?
    let foregroundReturn: UInt64
    @Bindable var navigation: FolioNavigation
    @State private var feed: FeedStore
    @State private var search: RepositorySearchStore
    @State private var preferences: DiscoveryPreferences
    @State private var observedPreferenceResetID: UUID
    @State private var personalized = false
    @State private var filter = "All"
    @State private var toast: String?
    @State private var pendingSkip: RepoPreview?
    @State private var pendingSkipReason: SkipReason?
    @State private var showOnboarding: Bool
    @State private var profileEditor: ProfileEditorSession?
    private var editingProfile: Bool { profileEditor != nil }
    @Environment(AccountSession.self) private var account

    init(api: any RepositoryAPI, owner: PreferenceOwner, walkthrough: WalkthroughOwner, navigation: FolioNavigation, sourceEndpoint: URL?, foregroundReturn: UInt64) {
        self.api = api; self.owner = owner; self.walkthrough = walkthrough; self.navigation = navigation
        self.sourceEndpoint = sourceEndpoint; self.foregroundReturn = foregroundReturn
        _feed = State(initialValue: FeedStore(api: api))
        _search = State(initialValue: RepositorySearchStore(api: api))
        let suite = ProcessInfo.processInfo.environment["GITTOK_PREFERENCES_SUITE"]
        let defaults = suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        #if DEBUG && targetEnvironment(simulator)
        ProfileFixtureSeed.installIfRequested(defaults: defaults, owner: owner)
        #endif
        let profile = DiscoveryPreferences(defaults: defaults, owner: owner)
        _preferences = State(initialValue: profile)
        _observedPreferenceResetID = State(initialValue: profile.resetID)
        #if DEBUG
        let skipOnboarding = ProcessInfo.processInfo.environment["GITTOK_ONBOARDING"] == "skip"
        #else
        let skipOnboarding = false
        #endif
        _showOnboarding = State(initialValue: profile.shouldPresentOnboarding && !skipOnboarding)
    }
    private var results: [ProfileRanking.RankedCandidate] {
        ProfileRanking.results(feed.items, profile: preferences.profile, personalized: personalized && !account.signedIn, filter: filter, skippedSlugs: preferences.skippedSlugs)
    }
    private var languages: [String] { Array(Set(feed.items.compactMap(\.language).filter { !$0.isEmpty })).sorted() }

    var body: some View {
        TabView(selection: $navigation.tab) {
            navigationStack(for: .discover) {
                FolioDiscoverView(store: feed, results: results, personalized: $personalized, filter: $filter, languages: languages,
                    onSearch: { present(.search) }, onProfile: { select(.profile, reset: true) }, onFilters: { present(.filters) }, onSettings: { present(.settings) }, onOpen: open, onSkip: skipRepository)
            }.tabItem { Label("Discover", systemImage: "safari").accessibilityIdentifier("nav.discover") }.tag(AppTab.discover)
            navigationStack(for: .saved) {
                FolioSavedView(onSearch: { present(.search) }, onProfile: { select(.profile, reset: true) }, onExplore: { select(.discover, reset: true) }, onOpen: openSaved)
            }.tabItem { Label("Saved", systemImage: "bookmark").accessibilityIdentifier("nav.saved") }.tag(AppTab.saved)
            navigationStack(for: .profile) {
                FolioProfileView(languages: languages, onSearch: { present(.search) }, onForYou: { personalized = true; select(.discover, reset: true) }, onSettings: { present(.settings) }, onLookup: { present(.lookup) }, onEdit: { profileEditor = ProfileEditorSession(preferences: preferences) })
            }.tabItem { Label("You", systemImage: "person").accessibilityIdentifier("nav.profile") }.tag(AppTab.profile)
        }
        .toolbarBackground(Folio.paper, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .background(Folio.paper).foregroundStyle(Folio.ink).environment(preferences)
        .task {
            await feed.refresh(mode: personalized && account.signedIn ? "for_you" : nil)
            if account.signedIn { await syncAccountState() }
            #if DEBUG
            if let slug = ProcessInfo.processInfo.environment["GITTOK_OPEN_REPO"],
               let address = try? RepoAddress(slug),
               navigation.paths[.discover, default: []].isEmpty {
                navigation.paths[.discover, default: []].append(RepositoryRoute(intent: walkthrough.openProject(address), evidence: false))
            }
            #endif
        }
        .onChange(of: personalized) { _, isForYou in
            guard account.signedIn else { return }
            Task { await feed.refresh(mode: isForYou ? "for_you" : nil) }
        }
        .onChange(of: ObjectIdentifier(preferences), initial: true) { _, _ in
            walkthrough.registerPreferences(preferences, owner: owner)
            retireInvalidSavedRoutes()
        }
        .onChange(of: preferences.saved.compactMap { preferences.sourceOrigin(for: $0) }) { _, _ in retireInvalidSavedRoutes() }
        .sheet(item: $navigation.sheet, onDismiss: finishSheet) { item in
            switch item {
            case .search:
                FolioSearchSheet(store: search, onOpen: { repo in navigation.stage(route(for: repo, evidence: false), owner: walkthrough) }, onLookup: { navigation.pendingLookup = true }, onExample: { address in
                    navigation.stage(RepositoryRoute(intent: walkthrough.restoreProject(address)), owner: walkthrough)
                }).environment(preferences)
            case .filters:
                FolioFilterSheet(selection: $filter, languages: languages, count: results.count)
            case .lookup: LookupView { address in navigation.stage(RepositoryRoute(intent: walkthrough.openProject(address)), owner: walkthrough) }
            case .account: AccountSheet()
            case .settings:
                NavigationStack {
                    SettingsView(onEditProfile: {
                        navigation.sheet = nil
                        profileEditor = ProfileEditorSession(preferences: preferences)
                    })
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { navigation.sheet = nil } } }
                }
            }
        }
        .fullScreenCover(isPresented: $showOnboarding) {
            let onboardingPreferences = preferences
            OnboardingFlow(preferences: onboardingPreferences, reportedLanguages: languages, onFinish: {
                guard preferences === onboardingPreferences else { return }
                showOnboarding = false; personalized = !onboardingPreferences.interests.isEmpty
                if account.signedIn { Task { await syncProfileToServer(onboardingPreferences.profile) } }
            }, onSignIn: { account.isPresented = true }, onOpenExample: { address in
                guard preferences === onboardingPreferences else { return }
                // Reading the example never initiates a new capture.
                let route = RepositoryRoute(intent: walkthrough.restoreProject(address))
                navigation.paths[.discover, default: []].append(route)
                navigation.tab = .discover
            })
        }
        .sheet(item: $profileEditor) { editor in
            OnboardingFlow(preferences: editor.preferences, reportedLanguages: languages, editing: true,
                onFinish: {
                    guard profileEditor?.id == editor.id else { return }
                    profileEditor = nil
                    if account.signedIn { Task { await syncProfileToServer(editor.preferences.profile) } }
                }, onSignIn: { account.isPresented = true })
                .onDisappear { editor.dismiss(currentSessionID: profileEditor?.id) }
        }
        .onChange(of: owner) { oldOwner, current in
            let previousPreferences = preferences
            let suite = ProcessInfo.processInfo.environment["GITTOK_PREFERENCES_SUITE"]
            let defaults = suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
            let replacement = DiscoveryPreferences(defaults: defaults, owner: current)
            walkthrough.unregisterPreferences(preferences)
            walkthrough.registerPreferences(replacement, owner: current)
            observedPreferenceResetID = replacement.resetID; preferences = replacement
            retireInvalidSavedRoutes()
            personalized = false; filter = "All"; profileEditor = nil
            showOnboarding = false
            if navigation.sheet == .account || (oldOwner != .guest && current == .guest && navigation.sheet == .settings) {
                navigation.sheet = nil
            }
            if oldOwner == .guest, current != .guest {
                Task { await syncAccountState(guestProfile: previousPreferences.profile, guestSaved: previousPreferences.saved) }
            } else if oldOwner != .guest, current == .guest {
                for tab in AppTab.allCases { navigation.replacePath([], for: tab, owner: walkthrough) }
                navigation.tab = .discover
                pendingSkip = nil; pendingSkipReason = nil
                search.query = ""; search.cancel()
                feed.reset()
                toast = "Signed out · Browsing as guest"
                Task { await feed.refresh(mode: nil) }
            }
        }
        .onChange(of: account.isPresented) { _, presented in
            if presented && !showOnboarding && !editingProfile { account.isPresented = false; present(.account) }
        }
        .onChange(of: preferences.resetID) { _, value in
            guard value != observedPreferenceResetID else { return }
            observedPreferenceResetID = value; personalized = false; filter = "All"; select(.discover); toast = "Preferences reset"
        }
        .onChange(of: preferences.saved.map(\.slug)) { old, new in
            toast = new.count > old.count ? "Saved to your shortlist" : "Removed from saved projects"
            guard account.signedIn else { return }
            let oldSet = Set(old.map { $0.lowercased() }), newSet = Set(new.map { $0.lowercased() })
            for added in newSet.subtracting(oldSet) {
                if let repo = preferences.saved.first(where: { $0.slug.lowercased() == added }) {
                    Task {
                        try? await api.saveRepository(repo)
                        try? await api.recordEvent(TriageEventPayload(repoId: repo.slug, action: "save"))
                    }
                }
            }
            for removed in oldSet.subtracting(newSet) {
                if let address = try? RepoAddress(removed) {
                    Task { try? await api.unsaveRepository(address) }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let skipped = pendingSkip {
                SkipReasonToast(
                    repo: skipped,
                    selectedReason: pendingSkipReason,
                    onUndo: { undoSkip(skipped) },
                    onReason: { reason in submitSkipReason(skipped, reason: reason) },
                    onDismiss: { pendingSkip = nil; pendingSkipReason = nil }
                )
                .padding(.bottom, 76)
            } else if let toast {
                Label(toast, systemImage: "checkmark").font(.caption).padding(14).foregroundStyle(Folio.paper).background(Folio.ink, in: Capsule()).padding(.bottom, 76).accessibilityIdentifier("save.feedback")
            }
        }
        .task(id: pendingSkip?.slug) {
            guard pendingSkip != nil else { return }
            do { try await Task.sleep(for: .seconds(5)); pendingSkip = nil; pendingSkipReason = nil } catch { }
        }
        .task(id: toast) {
            guard toast != nil else { return }
            do { try await Task.sleep(for: .seconds(2)); toast = nil } catch { }
        }
    }
    private func navigationStack<Content: View>(for value: AppTab, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack(path: Binding(get: { navigation.paths[value, default: []] }, set: { navigation.replacePath($0, for: value, owner: walkthrough) })) {
            content()
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: RepositoryRoute.self) { route in
                    let generation = account.sourceGeneration, sourceOwner = account.owner, session = account.sessionID
                    let sourceCopies = account.sourceCopyOwner(for: preferences, endpoint: sourceEndpoint)
                    let validOrigin = route.sourceOrigin.map(preferences.isCurrentSourceOrigin) ?? true
                    DetailView(route: route.intent, api: api, walkthrough: walkthrough, sourceCopies: sourceCopies,
                        savedSourceOrigin: route.sourceOrigin, validSourceOrigin: validOrigin, openEvidenceOnLoad: route.evidence,
                        sourceContext: SourceReadingContext(generation: generation, foregroundReturn: foregroundReturn,
                            selected: navigation.tab == value && navigation.paths[value]?.last == route, foreground: account.foreground, readingIdentity: account.sourceReadingIdentity),
                        sourceIsCurrent: {
                            navigation.tab == value && navigation.paths[value]?.last == route
                                && preferences.owner == account.owner && (route.sourceOrigin.map(preferences.isCurrentSourceOrigin) ?? true)
                                && account.sourceContextIsCurrent(generation, owner: sourceOwner, session: session, endpoint: sourceEndpoint)
                        },
                        isActive: navigation.tab == value && navigation.paths[value]?.last == route && navigation.sheet == nil && !showOnboarding && !editingProfile && account.foreground,
                        onSkip: { select(.discover, reset: true) })
                }
        }
    }
    private func retireInvalidSavedRoutes() {
        guard preferences.owner == account.owner else { return }
        for tab in AppTab.allCases {
            let old = navigation.paths[tab, default: []]
            let valid = old.filter { $0.sourceOrigin.map(preferences.isCurrentSourceOrigin) ?? true }
            if old != valid { navigation.replacePath(valid, for: tab, owner: walkthrough) }
        }
        if let pending = navigation.pendingRoute, let origin = pending.sourceOrigin, !preferences.isCurrentSourceOrigin(origin) {
            navigation.stage(nil, owner: walkthrough)
        }
    }
    private func openSaved(_ origin: SavedSourceOrigin) {
        guard preferences.isCurrentSourceOrigin(origin) else { return }
        let route = RepositoryRoute(intent: walkthrough.openProject(origin.address), sourceOrigin: origin)
        navigation.paths[navigation.tab, default: []].append(route)
    }
    private func present(_ value: AppSheet) { navigation.sheetOrigin = navigation.tab; navigation.sheet = value }
    private func select(_ value: AppTab, reset: Bool = false) {
        if reset { navigation.replacePath([], for: value, owner: walkthrough) }
        navigation.tab = value
    }
    private func route(for repo: RepoPreview, evidence: Bool) -> RepositoryRoute? { (try? RepoAddress(repo.slug)).map { RepositoryRoute(intent: walkthrough.openProject($0), evidence: evidence) } }
    private func open(_ repo: RepoPreview, _ evidence: Bool) {
        if let route = route(for: repo, evidence: evidence) {
            navigation.paths[navigation.tab, default: []].append(route)
            if account.signedIn {
                Task { try? await api.recordEvent(TriageEventPayload(repoId: repo.slug, action: "inspect")) }
            }
        }
    }
    private func skipRepository(_ repo: RepoPreview) {
        preferences.skip(repo)
        pendingSkip = repo
        pendingSkipReason = nil
        if account.signedIn {
            Task { try? await api.recordEvent(TriageEventPayload(repoId: repo.slug, action: "skip")) }
        }
    }
    private func undoSkip(_ repo: RepoPreview) {
        preferences.unskip(repo.slug)
        pendingSkip = nil
        pendingSkipReason = nil
        toast = "Restored \(repo.name)"
    }
    private func submitSkipReason(_ repo: RepoPreview, reason: SkipReason) {
        pendingSkipReason = reason
        if account.signedIn {
            Task { try? await api.recordEvent(TriageEventPayload(repoId: repo.slug, action: "skip", reasons: [reason.rawValue])) }
        }
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if pendingSkip?.slug == repo.slug {
                pendingSkip = nil
                pendingSkipReason = nil
            }
        }
    }
    private func syncProfileToServer(_ profile: DeveloperProfile) async {
        guard account.signedIn else { return }
        _ = try? await api.updateProfile(profile.toAPIProfile())
        if personalized { await feed.refresh(mode: "for_you") }
    }
    private func syncAccountState(guestProfile: DeveloperProfile? = nil, guestSaved: [RepoPreview] = []) async {
        guard account.signedIn else { return }
        if let remoteProfile = try? await api.profile() {
            if remoteProfile.isEmpty {
                let candidate = !preferences.profile.isEmpty ? preferences.profile : (guestProfile ?? DeveloperProfile())
                if !candidate.isEmpty {
                    preferences.completeOnboarding(candidate)
                    _ = try? await api.updateProfile(candidate.toAPIProfile())
                }
            } else {
                preferences.applyRemoteProfile(remoteProfile)
            }
        }
        if let remoteSaved = try? await api.savedRepositories() {
            preferences.mergeRemoteSaved(remoteSaved)
            let remoteSlugs = Set(remoteSaved.map { $0.slug.lowercased() })
            for local in (preferences.saved + guestSaved) where !remoteSlugs.contains(local.slug.lowercased()) {
                try? await api.saveRepository(local)
            }
        }
    }
    private func finishSheet() {
        if let route = navigation.pendingRoute { navigation.pendingRoute = nil; navigation.paths[navigation.sheetOrigin, default: []].append(route) }
        if navigation.pendingLookup { navigation.pendingLookup = false; Task { @MainActor in await Task.yield(); navigation.sheet = .lookup } }
    }
}
