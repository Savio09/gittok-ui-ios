import SwiftUI
import Observation
import ClerkKit
import GitTokCore

/// Clerk credentials stay separate from public browsing. The app owner outlives view identities.
@MainActor @Observable final class AccountSession {
    enum SessionVerificationState: Equatable {
        case guest
        case verifying
        case verified(AccountIdentity)
        case failed(String)
    }

    let clerk: Clerk?
    let instance: String
    var isPresented = false
    var error: String?
    private(set) var signingOut = false
    private(set) var foreground = false
    private(set) var walkthroughDisarmed = false
    private(set) var capabilities: ServerCapabilities?
    private(set) var githubConnection: GitHubConnection?
    private(set) var isUpdatingGitHub = false
    var githubError: String?
    private(set) var verificationState: SessionVerificationState = .guest
    private var verificationTask: Task<Void, Never>?
    private weak var walkthrough: WalkthroughOwner?
    private var browsingURL: URL?
    private(set) var sourceReadingIdentity = UUID()
    private(set) var sourceGeneration = UUID()
    private var sourceReturn: UInt64 = 0
    private struct SourceBinding: Equatable { let owner: PreferenceOwner; let session: String?; let endpoint: URL? }
    private var sourceBinding: SourceBinding?
    func sourceContextIsCurrent(_ generation: UUID, owner: PreferenceOwner, session: String?, endpoint: URL?) -> Bool {
        sourceGeneration == generation && self.owner == owner && sessionID == session
            && browsingURL == endpoint && foreground
    }
    @ObservationIgnored private var sourceCopies: SourceCopyOwner?
    @ObservationIgnored private var sourceCopyPreferences: DiscoveryPreferences?
    @ObservationIgnored private var sourceCopyReadingIdentity: UUID?
    @ObservationIgnored private var sourceCopyPreferenceOwner: PreferenceOwner?
    @ObservationIgnored private var sourceCopySession: String?
    @ObservationIgnored private var sourceCopyEndpoint: URL?
    /// One passive binding. Foreground/selection still belong to individual source requests.
    func sourceCopyOwner(for preferences: DiscoveryPreferences, endpoint: URL?) -> SourceCopyOwner? {
        guard preferences.owner == owner, browsingURL == endpoint else { return nil }
        if let sourceCopies, sourceCopyPreferences === preferences, sourceCopyReadingIdentity == sourceReadingIdentity,
           sourceCopyPreferenceOwner == owner, sourceCopySession == sessionID, sourceCopyEndpoint == endpoint { return sourceCopies }
        let reading = sourceReadingIdentity, expectedOwner = owner, session = sessionID
        let replacement = SourceCopyOwner(preferences: preferences, isCurrent: { [weak self] in
            guard let self else { return false }
            return self.sourceCopyPreferences === preferences && self.sourceReadingIdentity == reading
                && self.owner == expectedOwner && self.sessionID == session && self.browsingURL == endpoint
        })
        sourceCopyPreferences = preferences; sourceCopyReadingIdentity = reading; sourceCopyPreferenceOwner = expectedOwner
        sourceCopySession = session; sourceCopyEndpoint = endpoint; sourceCopies = replacement
        return replacement
    }
    private var retainedOwner: PreferenceOwner?
    private var retainedSession: String?
    private var eventTask: Task<Void, Never>?
    private struct SignOutOperation: Equatable {
        let id = UUID()
        let owner: PreferenceOwner
        let session: String
        let generation: UUID
    }
    private var signOutOperation: SignOutOperation?
    #if DEBUG && targetEnvironment(simulator)
    let fixture: SessionFixture?
    #endif

    init() {
        #if DEBUG && targetEnvironment(simulator)
        fixture = SessionFixture.validated()
        if fixture != nil { clerk = nil; instance = "offline-fixture"; return }
        #endif
        let raw = (Bundle.main.object(forInfoDictionaryKey: "CLERK_PUBLISHABLE_KEY") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        #if DEBUG
        let disabled = ProcessInfo.processInfo.environment["GITTOK_AUTH_DISABLED"] == "1"
        #else
        let disabled = false
        #endif
        if !disabled, let key = AccountConfiguration.publishableKey(raw), let instanceID = AccountConfiguration.instanceID(raw) {
            clerk = Clerk.configure(publishableKey: key); instance = instanceID
        } else { clerk = nil; instance = "unconfigured" }
    }
    var owner: PreferenceOwner {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture { return fixture.session == nil ? .guest : fixture.owner }
        #endif
        guard let user = clerk?.user else { return .guest }
        return .account(instance: instance, userID: user.id)
    }
    var sessionID: String? {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture { return fixture.session }
        #endif
        return clerk?.session?.id
    }
    var activeSession: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture { return fixture.session != nil && fixture.active }
        #endif
        return clerk?.session?.status == .active
    }
    var signedIn: Bool { owner != .guest }
    var requiresControlledAccountSurface: Bool { walkthrough?.isProtectedCapabilityEnabled == true }
    var displayName: String { clerk?.user?.firstName ?? "Your account" }
    var walkthroughConfiguration: WalkthroughOwner.Configuration {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture { return fixture.paidCapability ? (try? .init(configuredBaseURL: fixture.endpoint, deployment: fixture.id, realm: "offline-ui", allowHTTPForLoopback: true)) ?? .disabled : .disabled }
        #endif
        guard clerk != nil else { return .disabled }
        func setting(_ name: String) -> String { Bundle.main.object(forInfoDictionaryKey: name) as? String ?? "" }
        #if DEBUG
        let allowLoopback = true
        #else
        let allowLoopback = false
        #endif
        return AccountConfiguration.walkthrough(enabled: setting("GITTOK_WALKTHROUGH_ENABLED"),
            baseURL: setting("GITTOK_WALKTHROUGH_BASE_URL"), deployment: setting("GITTOK_WALKTHROUGH_DEPLOYMENT"),
            publishableKey: setting("CLERK_PUBLISHABLE_KEY"), allowHTTPForLoopback: allowLoopback)
    }
    func makeWalkthroughOwner() -> WalkthroughOwner {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture, let owner = WalkthroughOwner.offlineAdviceCaptureFailure(configuration: walkthroughConfiguration, fixtureID: fixture.id) { return owner }
        #endif
        return WalkthroughOwner(configuration: walkthroughConfiguration)
    }
    func connect(_ walkthrough: WalkthroughOwner) {
        guard self.walkthrough == nil else { return }
        self.walkthrough = walkthrough
        if let clerk {
            // Clerk 1.7.1 streams future events: register before reading the initial current state.
            let events = clerk.auth.events
            eventTask = Task { [weak self] in
                for await event in events {
                    guard !Task.isCancelled, let self else { return }
                    switch event {
                    case .signedOut(let removed):
                        let account = removed.user.map { PreferenceOwner.account(instance: self.instance, userID: $0.id) }
                        self.signedOut(owner: account, session: removed.id)
                    default: self.reconcile() // accountDeleted has no identity payload; it cannot revoke by itself.
                    }
                }
            }
        }
        reconcile()
    }
    func updateContext(baseURL: String, foreground: Bool, sourceReturn: UInt64? = nil) {
        // Revoke pre-background source completions before foreground becomes true or views reconcile.
        if let sourceReturn, self.sourceReturn != sourceReturn {
            self.sourceReturn = sourceReturn; sourceGeneration = UUID()
        }
        let nextURL = try? APIClient.validatedBaseURL(baseURL)
        if self.foreground != foreground || browsingURL != nextURL { walkthrough?.invalidateEligibility() }
        walkthrough?.updateBrowsingEndpoint(nextURL)
        self.foreground = foreground; browsingURL = nextURL
        reconcile()
        if foreground, let nextURL {
            scheduleSessionRefresh(at: nextURL)
        }
    }
    func retryBackendVerification() {
        guard let browsingURL else { return }
        scheduleSessionRefresh(at: browsingURL)
    }
    private func scheduleSessionRefresh(at url: URL) {
        verificationTask?.cancel()
        let expectedOwner = owner
        let expectedSession = sessionID
        let api = browsingAPI(at: url)
        if expectedOwner == .guest {
            verificationState = .guest
        } else {
            verificationState = .verifying
        }
        verificationTask = Task { [weak self] in
            let caps = try? await api.capabilities()
            guard !Task.isCancelled, let self, self.owner == expectedOwner, self.sessionID == expectedSession else { return }
            if let caps { self.capabilities = caps }
            guard expectedOwner != .guest else {
                self.githubConnection = nil
                self.verificationState = .guest
                return
            }
            do {
                let identity = try await api.me()
                guard !Task.isCancelled, self.owner == expectedOwner, self.sessionID == expectedSession else { return }
                self.verificationState = .verified(identity)
                if let gh = try? await api.githubConnection(),
                   !Task.isCancelled, self.owner == expectedOwner, self.sessionID == expectedSession {
                    self.githubConnection = gh
                }
            } catch is CancellationError {
                return
            } catch APIError.authenticationRequired {
                guard !Task.isCancelled, self.owner == expectedOwner else { return }
                self.verificationState = .failed("Session needs sign-in.")
            } catch {
                guard !Task.isCancelled, self.owner == expectedOwner else { return }
                self.verificationState = .failed("Couldn’t verify your session right now.")
            }
        }
    }
    func startWalkthroughOwner() async {
        guard let walkthrough else { return }
        do {
            #if DEBUG && targetEnvironment(simulator)
            if let fixture {
                if fixture.establishedOnly { try await walkthrough.start(.established); return }
                try await walkthrough.start(.firstUseInspection)
                if walkthrough.status == .firstUseAbsent { try await walkthrough.initializeNewStore() }
                return
            }
            #endif
            try await walkthrough.startForInstallation()
        } catch { /* Source browsing remains usable; typed owner status retains the refusal. */ }
    }
    private func current(_ expectedOwner: PreferenceOwner, _ expectedSession: String) -> Bool {
        owner == expectedOwner && sessionID == expectedSession && activeSession && !signingOut && !walkthroughDisarmed && foreground
    }
    func reconcile() {
        let binding = SourceBinding(owner: owner, session: sessionID, endpoint: browsingURL)
        if sourceBinding != binding { sourceBinding = binding; sourceGeneration = UUID(); sourceReadingIdentity = UUID() }
        guard let walkthrough else { return }
        guard signedIn, let sessionID, let browsingURL else { walkthrough.invalidateEligibility(); return }
        let currentOwner = owner
        if let retainedOwner, retainedOwner != currentOwner {
            walkthrough.revokeBinding(); walkthroughDisarmed = false
        }
        if retainedOwner != currentOwner || retainedSession != sessionID {
            signOutOperation = nil; signingOut = false
        }
        retainedOwner = currentOwner; retainedSession = sessionID
        if walkthroughDisarmed { walkthrough.requireRecovery() }
        do {
            try walkthrough.installSession(.init(owner: currentOwner, sessionID: sessionID, browsingBaseURL: browsingURL,
                isActive: activeSession, eligible: foreground && !signingOut && !walkthroughDisarmed,
                token: { [weak self] in try await self?.token(for: currentOwner, sessionID: sessionID) },
                isCurrent: { [weak self] in self?.current(currentOwner, sessionID) == true }))
        } catch { walkthrough.invalidateEligibility() }
    }
    private var trustedAccountBaseURL: URL? {
        for key in ["GITTOK_AUTH_ORIGIN", "GITTOK_WALKTHROUGH_BASE_URL", "GITTOK_PUBLIC_BASE_URL"] {
            if let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !trimmed.contains("$("), let url = URL(string: trimmed) {
                    return url
                }
            }
        }
        return nil
    }
    func browsingAPI(at url: URL) -> APIClient {
        let client = APIClient(baseURL: url)
        guard signedIn, let expectedSession = sessionID else { return client }
        let expectedOwner = owner
        #if DEBUG
        let allowLoopback = true
        let trusted = (["localhost", "127.0.0.1", "[::1]", "::1"].contains(url.host?.lowercased() ?? "")) ? url : trustedAccountBaseURL
        #else
        let allowLoopback = false
        let trusted = trustedAccountBaseURL
        #endif
        guard let trusted else { return client }
        return client.withAccount(configuredBaseURL: trusted, allowHTTPForLoopback: allowLoopback) { [weak self] in
            try await self?.token(for: expectedOwner, sessionID: expectedSession)
        }
    }
    func token(for expectedOwner: PreferenceOwner, sessionID expectedSession: String?) async throws -> String? {
        try Task.checkCancellation()
        guard let expectedSession, current(expectedOwner, expectedSession) else { throw APIError.authenticationRequired }
        let token: String?
        #if DEBUG && targetEnvironment(simulator)
        if let fixture { token = await fixture.token() }
        else { token = try await clerk?.auth.getToken() }
        #else
        token = try await clerk?.auth.getToken()
        #endif
        try Task.checkCancellation()
        guard current(expectedOwner, expectedSession) else { throw CancellationError() }
        return token
    }
    var canResumeWalkthrough: Bool { signedIn && activeSession && foreground && !signingOut }
    var canCheckNewWalkthrough: Bool { canResumeWalkthrough && !walkthroughDisarmed }
    func checkNewWalkthrough(_ store: DetailStore) {
        guard canCheckNewWalkthrough else { return }
        reconcile()
        guard canCheckNewWalkthrough else { return }
        store.checkNewWalkthrough()
    }
    func beginCreateConfirmation(_ store: DetailStore) -> WalkthroughOwner.CreateConfirmation? {
        guard canCheckNewWalkthrough else { return nil }
        reconcile()
        guard canCheckNewWalkthrough else { return nil }
        return store.beginCreateConfirmation()
    }
    func confirmNewWalkthrough(_ store: DetailStore, confirmation: WalkthroughOwner.CreateConfirmation) {
        guard canCheckNewWalkthrough else { store.cancelCreateConfirmation(confirmation); return }
        reconcile()
        guard canCheckNewWalkthrough else { store.cancelCreateConfirmation(confirmation); return }
        store.confirmNewWalkthrough(confirmation)
    }
    func cancelCreateConfirmation(_ store: DetailStore, confirmation: WalkthroughOwner.CreateConfirmation) {
        store.cancelCreateConfirmation(confirmation)
    }
    func resumeWalkthroughAccess(_ store: DetailStore) {
        guard canResumeWalkthrough, store.canResumeWalkthroughAccess, let walkthrough,
              let capturedSession = sessionID else { return }
        let capturedOwner = owner, binding = walkthrough.sessionBindingGeneration
        walkthroughDisarmed = false
        reconcile() // Owner recovery still blocks wake/attach during this reconciliation.
        guard owner == capturedOwner, sessionID == capturedSession, canCheckNewWalkthrough,
              walkthrough.resumeAccess(for: store, binding: binding) else {
            // An invalid registration or changed binding cannot silently rearm access.
            walkthroughDisarmed = true; reconcile(); return
        }
    }
    func resumeWalkthrough(_ store: DetailStore) {
        guard canResumeWalkthrough, !store.walkthroughIdentityMismatch else { return }
        walkthroughDisarmed = false
        reconcile()
        store.resumeWalkthrough() // Core still enforces exact configured path, route and explicit demand.
    }
    func signOut() async {
        guard !signingOut, signedIn, let sessionID, let walkthrough else { return }
        let operation = SignOutOperation(owner: owner, session: sessionID, generation: walkthrough.sessionBindingGeneration)
        signOutOperation = operation; signingOut = true; walkthroughDisarmed = true; error = nil
        walkthrough.requireRecovery() // Synchronous cancellation precedes any SDK suspension.
        defer { if signOutOperation == operation { signOutOperation = nil; signingOut = false } }
        do {
            #if DEBUG && targetEnvironment(simulator)
            if let fixture { try await fixture.signOut() }
            else { try await clerk?.auth.signOut(sessionId: operation.session) }
            #else
            try await clerk?.auth.signOut(sessionId: operation.session)
            #endif
            guard matches(operation) else { return }
            #if DEBUG && targetEnvironment(simulator)
            fixture?.session = nil
            #endif
            revokeRetainedBinding()
        } catch {
            guard matches(operation) else { return }
            self.error = "Couldn’t sign out. Check your connection and try again."
            // The persistent disarm survives defer and ordinary event/foreground reconciliation.
        }
    }
    private func matches(_ operation: SignOutOperation) -> Bool {
        signOutOperation == operation && walkthrough?.sessionBindingGeneration == operation.generation
            && retainedOwner == operation.owner && retainedSession == operation.session
            && (sessionID == nil || (owner == operation.owner && sessionID == operation.session))
    }
    private func signedOut(owner removedOwner: PreferenceOwner?, session removedSession: String) {
        reconcile() // A new current B wins over an old A payload, regardless of stream ordering.
        guard let retainedOwner, case .account(let retainedInstance, _) = retainedOwner, retainedInstance == instance,
              retainedSession == removedSession, removedOwner == nil || removedOwner == retainedOwner,
              sessionID == nil || (owner == retainedOwner && sessionID == removedSession && !activeSession) else { return }
        revokeRetainedBinding()
    }
    private func revokeRetainedBinding() {
        verificationTask?.cancel(); verificationTask = nil
        verificationState = .guest; capabilities = nil
        githubConnection = nil; githubError = nil; isUpdatingGitHub = false
        URLCache.shared.removeAllCachedResponses()
        walkthrough?.revokeBinding(); retainedOwner = nil; retainedSession = nil
        signOutOperation = nil; signingOut = false; walkthroughDisarmed = false
        if let url = browsingURL {
            scheduleSessionRefresh(at: url)
        }
    }
    func startGitHubConnect() async -> URL? {
        guard signedIn, let url = browsingURL else { return nil }
        isUpdatingGitHub = true; githubError = nil
        defer { isUpdatingGitHub = false }
        do {
            let resp = try await browsingAPI(at: url).startGitHubOAuth()
            guard let authorizeURL = resp.safeAuthorizeURL else {
                githubError = "Server returned an invalid GitHub authorization address."
                return nil
            }
            return authorizeURL
        } catch {
            githubError = error.localizedDescription
            return nil
        }
    }
    func disconnectGitHub() async {
        guard signedIn, let url = browsingURL else { return }
        isUpdatingGitHub = true; githubError = nil
        defer { isUpdatingGitHub = false }
        do {
            try await browsingAPI(at: url).disconnectGitHub()
            githubConnection = GitHubConnection(connected: false)
        } catch {
            githubError = error.localizedDescription
        }
    }
    func refreshGitHubConnection() async {
        guard signedIn, let url = browsingURL else { githubConnection = nil; return }
        if let gh = try? await browsingAPI(at: url).githubConnection() {
            githubConnection = gh
        }
    }
    func handle(_ url: URL) async {
        if url.scheme?.lowercased() == "dev.gittok.ios", url.host?.lowercased() == "github-oauth" {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let status = items.first(where: { $0.name == "status" })?.value
            if status == "connected" {
                githubError = nil
                await refreshGitHubConnection()
            } else {
                let reason = items.first(where: { $0.name == "reason" })?.value ?? "cancelled"
                githubError = reason == "access_denied"
                    ? "GitHub linking was cancelled."
                    : "Couldn’t link your GitHub account. Please try again."
            }
            return
        }
        do { _ = try await clerk?.handle(url) }
        catch { self.error = "Sign-in couldn’t be completed. Please try again." }
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Only the offline runner's isolated simulator tuple can construct this fixture.
@MainActor @Observable final class SessionFixture {
    let id: String
    let endpoint: URL
    let establishedOnly: Bool
    let paidCapability: Bool
    var user = "A"
    var session: String? = "A"
    var active = true
    var holdToken = false
    var tokenWaiting = false
    var holdSignOut = false
    var withdrawalPeer: DetailStore?
    var childSeedState = "idle"
    private var tokenWaiters: [CheckedContinuation<Void, Never>] = []
    private var signOutWaiter: CheckedContinuation<Void, Error>?
    var owner: PreferenceOwner { .account(instance: "offline-fixture", userID: user + "-" + id) }
    private init(id: String, endpoint: URL, establishedOnly: Bool, paidCapability: Bool) { self.id = id; self.endpoint = endpoint; self.establishedOnly = establishedOnly; self.paidCapability = paidCapability }
    static func validated() -> SessionFixture? {
        let env = ProcessInfo.processInfo.environment
        guard let simulator = env["SIMULATOR_UDID"], UUID(uuidString: simulator) != nil,
              env["GITTOK_OFFLINE_RUN"] == simulator, env["GITTOK_AUTH_DISABLED"] == "1",
              let id = env["GITTOK_SESSION_FIXTURE"], UUID(uuidString: id) != nil,
              env["GITTOK_PREFERENCES_SUITE"] == "dev.gittok.uitests." + id,
              let raw = env["GITTOK_BASE_URL"], let url = URL(string: raw),
              ["paused", "ready", "retry", "identity-mismatch", "existing-child", "paid-withdrawal", "walkthrough", "visual-walkthrough", "source-context", "walkthrough-failed"].contains(url.lastPathComponent),
              raw == "http://127.0.0.1:18580/gittok/owner/" + id + "/" + url.lastPathComponent else { return nil }
        return SessionFixture(id: id, endpoint: url, establishedOnly: env["GITTOK_EMPTY_STORE"] == "1", paidCapability: env["GITTOK_PAID_FIXTURE"] != "0")
    }
    func token() async -> String {
        if holdToken { tokenWaiting = true; await withCheckedContinuation { tokenWaiters.append($0) }; tokenWaiting = false }
        return "offline-session-fixture"
    }
    func releaseToken() { holdToken = false; let waiting = tokenWaiters; tokenWaiters = []; for waiter in waiting { waiter.resume() } }
    func signOut() async throws {
        if holdSignOut { try await withCheckedThrowingContinuation { signOutWaiter = $0 } }
        else { throw URLError(.notConnectedToInternet) }
    }
    func finishSignOut() { let waiter = signOutWaiter; signOutWaiter = nil; holdSignOut = false; waiter?.resume() }
}
extension AccountSession {
    func fixtureAction(_ action: String) {
        guard let fixture else { return }
        switch action {
        case "prepare-existing-child":
            guard fixture.endpoint.lastPathComponent == "existing-child", fixture.childSeedState != "preparing", let walkthrough else { return }
            fixture.childSeedState = "preparing"
            Task {
                do { try await walkthrough.prepareOfflineExistingChild(fixtureID: fixture.id); fixture.childSeedState = "prepared" }
                catch { fixture.childSeedState = "refused" }
            }
            return
        case "observe-paid-peer":
            guard fixture.endpoint.lastPathComponent == "paid-withdrawal", fixture.withdrawalPeer == nil,
                  let walkthrough, let address = try? RepoAddress("cli/cli") else { return }
            let route = walkthrough.openProject(address)
            let peer = walkthrough.makeDetailStore(api: APIClient(baseURL: fixture.endpoint), route: route)
            fixture.withdrawalPeer = peer; peer.setWalkthroughActive(true)
            Task { await peer.load(address) }
            return
        case "nil": fixture.session = nil
        case "renew": fixture.session = "B"; fixture.active = true
        case "inactive-silent": fixture.active = false; return
        case "release-token-silent": fixture.releaseToken(); return
        case "inactive": fixture.active = false
        case "active": fixture.active = true
        case "different": fixture.user = "C"; fixture.session = "C"; fixture.active = true
        case "connection-other": updateContext(baseURL: "http://127.0.0.1:18580/different", foreground: foreground); return
        case "connection-invalid": updateContext(baseURL: "not a URL", foreground: foreground); return
        case "connection-original": updateContext(baseURL: fixture.endpoint.absoluteString, foreground: foreground); return
        case "signout-userless":
            let previous = fixture.session; fixture.session = nil
            if let previous { signedOut(owner: nil, session: previous) }; return
        case "old-userless-signout": signedOut(owner: nil, session: "A")
        case "old-signout": signedOut(owner: .account(instance: instance, userID: "A-" + fixture.id), session: "A")
        case "deleted": break // Identity-free event only reconciles the current SDK state.
        case "hold-token": fixture.holdToken = true
        case "release-token": fixture.releaseToken()
        case "fail-signout": Task { await self.signOut() }; return
        case "hold-signout": fixture.holdSignOut = true; Task { await self.signOut() }; return
        case "finish-signout": fixture.finishSignOut()
        default: break
        }
        reconcile()
    }
}
struct SessionFixtureControls: View {
    let account: AccountSession
    let owner: WalkthroughOwner
    var body: some View {
        if let fixture = account.fixture {
            HStack {
                Text("\(fixture.session ?? "nil")/\(fixture.active ? "active" : "inactive")/\(account.walkthroughDisarmed ? "disarmed" : "armed")/\(fixture.tokenWaiting ? "token-wait" : "idle")")
                    .font(.caption2).accessibilityIdentifier("fixture.state")
                Spacer()
                Menu("Session fixture") {
                    if fixture.endpoint.lastPathComponent == "existing-child" {
                        Button("Prepare existing child fixture") { account.fixtureAction("prepare-existing-child") }
                            .accessibilityIdentifier("fixture.prepare-existing-child")
                    }
                    ForEach(["observe-paid-peer", "nil", "renew", "connection-other", "connection-invalid", "connection-original", "signout-userless", "old-userless-signout", "inactive-silent", "release-token-silent", "inactive", "active", "different", "old-signout", "deleted", "hold-token", "release-token", "fail-signout", "hold-signout", "finish-signout", "reconcile"], id: \.self) { action in
                        Button(action) { account.fixtureAction(action) }.accessibilityIdentifier("fixture." + action)
                    }
                }.accessibilityIdentifier("fixture.controls")
                if fixture.endpoint.lastPathComponent == "existing-child" {
                    Text(fixture.childSeedState).font(.caption2).accessibilityIdentifier("fixture.child-seed")
                }
            }.padding(.horizontal).frame(minHeight: 44)
                .accessibilityValue(owner.navigationGeneration.uuidString + ":" + owner.sessionBindingGeneration.uuidString)
        }
    }
}
#endif
