import Foundation
import Observation

/// App-lifetime composition. Owns routes and consumers, not a second action/evidence registry.
@MainActor @Observable public final class WalkthroughOwner {
    @MainActor public final class CreateConfirmation: Identifiable {
        public let id = UUID()
        public let repository: String
        fileprivate let offer: WalkthroughCheckOperation
        fileprivate let current: @MainActor () -> Bool
        fileprivate var claimed = false
        fileprivate init(repository: String, offer: WalkthroughCheckOperation, current: @escaping @MainActor () -> Bool) {
            self.repository = repository; self.offer = offer; self.current = current
        }
    }
    /// One deliberate Create tap and its bounded storage task; never restored from disk.
    @MainActor final class CreateCommand {
        let id: UUID, offer: WalkthroughCheckOperation, deadline: Int64, bindBefore: Int64
        let isCurrent: @MainActor () -> Bool
        let makeDemand: @MainActor (StoredSuccessorSelection) -> ResumeCommand?
        let attach: @MainActor (ResumeCommand) -> Void
        let stateChanged: @MainActor (Bool) -> Void
        var task: Task<Void, Never>?, watchdog: Task<Void, Never>?
        var cancelled = false
        var child: StoredSuccessorSelection?
        var demand: ResumeCommand?
        fileprivate init(id: UUID, offer: WalkthroughCheckOperation, deadline: Int64, bindBefore: Int64,
                         isCurrent: @escaping @MainActor () -> Bool,
                         makeDemand: @escaping @MainActor (StoredSuccessorSelection) -> ResumeCommand?,
                         attach: @escaping @MainActor (ResumeCommand) -> Void,
                         stateChanged: @escaping @MainActor (Bool) -> Void) {
            self.id = id; self.offer = offer; self.deadline = deadline; self.bindBefore = bindBefore
            self.isCurrent = isCurrent; self.makeDemand = makeDemand; self.attach = attach; self.stateChanged = stateChanged
        }
    }
    public struct Configuration: Sendable {
        fileprivate let endpoint: WalkthroughEndpoint?
        fileprivate let deployment: String
        fileprivate let realm: String
        public static let disabled = Configuration()
        private init() { endpoint = nil; deployment = ""; realm = "" }
        public init(configuredBaseURL: URL, deployment: String, realm: String, allowHTTPForLoopback: Bool = false) throws {
            let endpoint = try WalkthroughEndpoint(configuredBaseURL: configuredBaseURL, allowHTTPForLoopback: allowHTTPForLoopback)
            guard !deployment.isEmpty, !realm.isEmpty,
                  endpoint.path.utf8.count + deployment.utf8.count + realm.utf8.count <= 1024,
                  !(deployment + realm).unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw WalkthroughIntentError.invalidIdentity }
            self.endpoint = endpoint; self.deployment = deployment; self.realm = realm
        }
    }
    public struct Session: Sendable {
        fileprivate let owner: PreferenceOwner
        fileprivate let sessionID: String
        fileprivate let browsingBaseURL: URL
        fileprivate let isActive: Bool
        fileprivate let eligible: Bool
        fileprivate let token: @Sendable () async throws -> String?
        fileprivate let isCurrent: @MainActor @Sendable () -> Bool
        /// isCurrent must read current identity, active session status, foreground and disarming.
        public init(owner: PreferenceOwner, sessionID: String, browsingBaseURL: URL, isActive: Bool, eligible: Bool,
                    token: @escaping @Sendable () async throws -> String?, isCurrent: @escaping @MainActor @Sendable () -> Bool) {
            self.owner = owner; self.sessionID = sessionID; self.browsingBaseURL = browsingBaseURL
            self.isActive = isActive; self.eligible = eligible; self.token = token; self.isCurrent = isCurrent
        }
    }
    public struct Route: Hashable, Sendable {
        public let address: RepoAddress
        public let generation: UUID
        fileprivate let id: UUID
        fileprivate init(address: RepoAddress) { self.address = address; generation = UUID(); id = UUID() }
    }
    public enum BootstrapMode: Sendable { case firstUseInspection, established }
    public enum Operation: Equatable, Sendable { case inspect, open, initialize, reopen }
    public enum Failure: Error, Equatable, Sendable { case absence, unavailable, busy, integrity, invalidTransition, closed }
    public enum Status: Equatable, Sendable {
        case disabled, idle, acquiring(Operation), firstUseAbsent, ready, refused(Failure), closing, closed(Failure?)
    }
    public var isProtectedCapabilityEnabled: Bool { configuration.endpoint != nil }
    public private(set) var status: Status
    public private(set) var navigationGeneration = UUID()
    public private(set) var sessionBindingGeneration = UUID()
    private let configuration: Configuration
    private let environment: WalkthroughResolverEnvironment
    private var location: IntentStoreLocation?
    private var coordinator: WalkthroughCoordinator?
    private var session: WalkthroughResolverSession?
    @ObservationIgnored private weak var preferences: DiscoveryPreferences?
    private var boundOwner: PreferenceOwner?
    private var boundSessionID: String?
    private var recoveryDisarmed = false
    private var checkRevision = UUID()
    private var acquisition: Task<Void, Error>?
    private var closing: Task<Void, Error>?
    private var installationStartup: Task<Void, Error>?
    private var pendingInstallationClaim: (() throws -> Bool)?
    private(set) var underlyingFailure: Error?
    private struct RouteEntry {
        let route: Route
        let captured: WalkthroughRoute
        var command: WalkthroughFirstOpenCommand?
        var handedOff = false
        var hasRecoveryAuthority: Bool
        var recoveryRequired = false
    }
    private struct Registration { weak var store: DetailStore?; let routeID: UUID }
    private var routes: [UUID: RouteEntry] = [:]
    @ObservationIgnored private var registrations: [ObjectIdentifier: Registration] = [:]
    public init(configuration: Configuration = .disabled) {
        self.configuration = configuration; environment = .init()
        status = configuration.endpoint == nil ? .disabled : .idle
    }
    #if DEBUG && targetEnvironment(simulator)
    /// Available only for the existing runner's fully validated offline session tuple.
    public static func offlineAdviceCaptureFailure(configuration: Configuration, fixtureID: String) -> WalkthroughOwner? {
        let env = ProcessInfo.processInfo.environment
        guard env["GITTOK_CHECK_CAPTURE_FAILURE"] == "1", UUID(uuidString: fixtureID) != nil,
              env["GITTOK_SESSION_FIXTURE"] == fixtureID,
              let simulator = env["SIMULATOR_UDID"], UUID(uuidString: simulator) != nil,
              env["GITTOK_OFFLINE_RUN"] == simulator, env["GITTOK_AUTH_DISABLED"] == "1",
              env["GITTOK_PREFERENCES_SUITE"] == "dev.gittok.uitests." + fixtureID,
              let endpoint = configuration.endpoint,
              endpoint.baseURL.absoluteString == "http://127.0.0.1:18580/gittok/owner/" + fixtureID + "/identity-mismatch",
              env["GITTOK_BASE_URL"] == endpoint.baseURL.absoluteString else { return nil }
        let cut = OfflineAdviceCaptureFailure()
        var environment = WalkthroughResolverEnvironment()
        environment.adviceCaptureFailure = cut
        environment.beforeFileOperation = { try cut.before($0) }
        return WalkthroughOwner(configuration: configuration, offlineEnvironment: environment)
    }
    private init(configuration: Configuration, offlineEnvironment: WalkthroughResolverEnvironment) {
        self.configuration = configuration; environment = offlineEnvironment
        status = configuration.endpoint == nil ? .disabled : .idle
    }
    public func prepareOfflineExistingChild(fixtureID: String) async throws {
        let env = ProcessInfo.processInfo.environment
        let expectedOwner = PreferenceOwner.account(instance: "offline-fixture", userID: "A-" + fixtureID)
        guard UUID(uuidString: fixtureID) != nil, env["GITTOK_SESSION_FIXTURE"] == fixtureID,
              let simulator = env["SIMULATOR_UDID"], UUID(uuidString: simulator) != nil,
              env["GITTOK_OFFLINE_RUN"] == simulator, env["GITTOK_AUTH_DISABLED"] == "1",
              env["GITTOK_PREFERENCES_SUITE"] == "dev.gittok.uitests." + fixtureID,
              configuration.deployment == fixtureID, configuration.realm == "offline-ui",
              let endpoint = configuration.endpoint,
              endpoint.baseURL.absoluteString == "http://127.0.0.1:18580/gittok/owner/" + fixtureID + "/existing-child",
              env["GITTOK_BASE_URL"] == endpoint.baseURL.absoluteString,
              boundOwner == expectedOwner, session?.owner == expectedOwner, session?.sessionID == "A",
              eligible, !recoveryDisarmed, status == .ready, let coordinator else { throw Failure.invalidTransition }
        pruneRegistrations()
        let matches = registrations.compactMap { id, registered -> (ObjectIdentifier, DetailStore, RouteEntry, WalkthroughCheckSource, WalkthroughActionIdentity)? in
            guard let detail = registered.store, let entry = checkRoute(detail), entry.route.address.slug == "cli/cli",
                  let source = detail.checkSource, source.identity.githubID == 43,
                  let known = detail.checkSelection, known.request.version == 1 else { return nil }
            return (id, detail, entry, source, known)
        }
        guard matches.count == 1 else { throw Failure.invalidTransition }
        let (registration, detail, entry, source, known) = matches[0], binding = sessionBindingGeneration
        try await coordinator.prepareOfflineChild(route: entry.captured, source: source, known: known,
            isCurrent: { [weak self, weak detail] in
                guard let self, let detail, self.sessionBindingGeneration == binding,
                      self.session?.owner == expectedOwner, self.session?.sessionID == "A",
                      self.registrations[registration]?.store === detail else { return false }
                return self.checkRoute(detail)?.route == entry.route && detail.checkSelection == known
                    && detail.checkSource?.revision == source.revision
            })
    }
    #endif
    init(configuration: Configuration, location: IntentStoreLocation, environment: WalkthroughResolverEnvironment,
         coordinator: WalkthroughCoordinator? = nil) {
        self.configuration = configuration; self.location = location; self.environment = environment
        status = configuration.endpoint == nil ? .disabled : .idle
        if let coordinator, configuration.endpoint != nil {
            self.coordinator = coordinator; status = .ready; connect(coordinator)
        }
    }
    private func connect(_ coordinator: WalkthroughCoordinator) {
        coordinator.checkStateChanged = { [weak self] in self?.checkRevision = UUID() }
        coordinator.storageRefused = { [weak self] error in
            guard let self, !self.isClosing else { return }
            self.underlyingFailure = error; self.status = .refused(Self.failure(error))
            self.requireRecovery()
        }
        coordinator.receiptUnavailable = { [weak self] withdrawal, session in self?.withdraw(withdrawal, observed: session) }
        coordinator.selectionAcknowledged = { [weak self] selection in self?.selected(selection) }
        coordinator.selectionObserved = { [weak self] selection, session in self?.observeSelection(selection, observed: session) }
    }
    private var isClosing: Bool { closing != nil || status == .closing }
    private var eligible: Bool { session?.eligible == true && session?.isCurrent() == true && !isClosing }

    /// The installation witness is separate from paid-action files. Never remove it to recover history.
    public func startForInstallation() async throws {
        try await startForInstallation(claimFirstUse: WalkthroughInstallation.claimFirstUse)
    }
    func startForInstallation(claimFirstUse: @escaping () throws -> Bool) async throws {
        guard !isClosing else { throw Failure.closed }
        if let installationStartup { return try await installationStartup.value }
        if status == .disabled || status == .ready { return }
        if case .refused(let failure) = status { throw failure }
        guard status == .idle else { throw Failure.invalidTransition }
        pendingInstallationClaim = claimFirstUse
        try await acquireInstallation()
    }
    private func acquireInstallation() async throws {
        guard !isClosing, let claim = pendingInstallationClaim else { throw Failure.invalidTransition }
        let firstUse: Bool
        do { firstUse = try claim() }
        catch {
            underlyingFailure = error; status = .refused(.unavailable)
            throw Failure.unavailable
        }
        pendingInstallationClaim = nil
        status = .idle
        let task = Task { @MainActor in
            guard !self.isClosing else { throw Failure.closed }
            try await self.start(firstUse ? .firstUseInspection : .established)
            guard !self.isClosing else { throw Failure.closed }
            if firstUse, self.status == .firstUseAbsent { try await self.initializeNewStore() }
        }
        installationStartup = task
        defer { installationStartup = nil }
        try await task.value
    }

    public func start(_ mode: BootstrapMode) async throws {
        if status == .disabled { return }
        let operation: Operation = mode == .firstUseInspection ? .inspect : .open
        if let acquisition {
            guard status == .acquiring(operation), !isClosing else { throw Failure.invalidTransition }
            return try await acquisition.value
        }
        if status == .ready || (status == .firstUseAbsent && operation == .inspect) { return }
        guard status == .idle, !isClosing else { throw Failure.invalidTransition }
        try await acquire(operation)
    }
    public func initializeNewStore() async throws {
        if let acquisition, status == .acquiring(.initialize), !isClosing { return try await acquisition.value }
        guard status == .firstUseAbsent, !isClosing else { throw Failure.invalidTransition }
        try await acquire(.initialize)
    }
    public func reopenExistingStore() async throws {
        guard !isClosing else { throw Failure.closed }
        if let installationStartup { return try await installationStartup.value }
        if pendingInstallationClaim != nil {
            requireRecovery()
            return try await acquireInstallation()
        }
        if let acquisition, status == .acquiring(.reopen), !isClosing { return try await acquisition.value }
        guard !isClosing, status == .ready || isRefused else { throw Failure.invalidTransition }
        requireRecovery() // Reopening restores storage; it does not grant a new observation demand.
        try await acquire(.reopen)
    }
    private var isRefused: Bool { if case .refused = status { return true }; return false }
    private func acquire(_ operation: Operation) async throws {
        status = .acquiring(operation)
        let task = Task { try await self.performAcquisition(operation) }
        acquisition = task
        try await task.value
    }
    private func storeLocation() throws -> IntentStoreLocation {
        if let location { return location }
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier else { throw Failure.unavailable }
        let location = try IntentStoreLocation(trustedLibrary: library, directoryName: bundleID + ".walkthrough-intents-v1")
        self.location = location; return location
    }
    private func performAcquisition(_ operation: Operation) async throws {
        defer { acquisition = nil }
        do {
            guard pendingInstallationClaim == nil else { throw Failure.unavailable }
            let acquired: WalkthroughCoordinator
            if operation == .reopen, let coordinator {
                try await coordinator.reopenExisting(); acquired = coordinator
            } else if operation == .initialize {
                acquired = try await WalkthroughCoordinator.initializeEmpty(at: storeLocation(), environment: environment)
            } else {
                acquired = try await WalkthroughCoordinator.openExisting(at: storeLocation(), environment: environment)
            }
            if isClosing {
                if acquired !== coordinator { try await acquired.close() }
                throw Failure.closed
            }
            coordinator = acquired
            connect(acquired)
            acquired.installSession(session)
            for id in routes.keys { handOff(id) }
            underlyingFailure = nil; status = .ready
            if operation != .reopen { wakeConsumers() }
        } catch {
            if isClosing { throw error }
            if operation == .inspect, error as? IntentFileStoreError == .uninitialized {
                status = .firstUseAbsent; return
            }
            underlyingFailure = error
            let failure = Self.failure(error); status = .refused(failure); throw failure
        }
    }
    private static func failure(_ error: Error) -> Failure {
        if let error = error as? Failure { return error }
        switch error as? IntentFileStoreError {
        case .uninitialized: return .absence
        case .busy: return .busy
        case .unavailable, .blocked: return .unavailable
        case .closed: return .closed
        default: return .integrity
        }
    }
    public func close() async throws {
        if let closing { return try await closing.value }
        status = .closing
        suspendConsumers(); coordinator?.installSession(nil)
        let pending = acquisition
        let task = Task {
            var failure: Error?
            if case .failure(let error) = await pending?.result, error as? Failure != .closed { failure = error }
            let previous = self.coordinator; self.coordinator = nil
            do { try await previous?.close() } catch { failure = error }
            if let failure {
                self.underlyingFailure = failure
                let typed = Self.failure(failure); self.status = .closed(typed); throw typed
            }
            self.status = .closed(nil)
        }
        closing = task
        try await task.value
    }

    /// Configuration revocation is independent of whether identity is currently available.
    public func updateBrowsingEndpoint(_ url: URL?) {
        guard !isClosing else { return }
        guard let url else { revokeBinding(); return }
        guard let endpoint = configuration.endpoint else { return }
        let browsing = try? WalkthroughEndpoint(configuredBaseURL: url, allowHTTPForLoopback: endpoint.scheme == "http")
        if browsing != endpoint { revokeBinding() }
    }
    public func installSession(_ input: Session?) throws {
        guard !isClosing else { return }
        guard let input else { invalidateEligibility(); return }
        if configuration.endpoint == nil {
            // Disabled capability still owns presentation identity, but creates no paid session/client.
            if let boundOwner, boundOwner != input.owner { revokeBinding() }
            if boundOwner != input.owner || boundSessionID != input.sessionID { sessionBindingGeneration = UUID() }
            boundOwner = input.owner; boundSessionID = input.sessionID
            return
        }
        let endpoint = configuration.endpoint!
        let browsing = try? WalkthroughEndpoint(configuredBaseURL: input.browsingBaseURL, allowHTTPForLoopback: endpoint.scheme == "http")
        guard browsing == endpoint else { revokeBinding(); return }
        let next: WalkthroughResolverSession
        do {
            next = try WalkthroughResolverSession(owner: input.owner, sessionID: input.sessionID, endpoint: endpoint,
                deployment: configuration.deployment, realm: configuration.realm,
                eligible: input.isActive && input.eligible, token: input.token, isCurrent: input.isCurrent)
        } catch { invalidateEligibility(); throw error }
        if let boundOwner, boundOwner != input.owner { revokeBinding() }
        let replaced = boundOwner != input.owner || boundSessionID != input.sessionID
        if replaced { sessionBindingGeneration = UUID() }
        boundOwner = input.owner; boundSessionID = input.sessionID
        let changed = replaced || session?.eligible != next.eligible || session == nil
        if changed { suspendConsumers() }
        // Same-context reconciliation keeps the request epoch and cannot restart a paused observer.
        let epoch = changed ? UUID() : session!.epoch
        session = try WalkthroughResolverSession(owner: next.owner, sessionID: next.sessionID, endpoint: endpoint,
            deployment: configuration.deployment, realm: configuration.realm, epoch: epoch,
            eligible: next.eligible, token: input.token, isCurrent: input.isCurrent)
        coordinator?.installSession(session)
        if changed { wakeConsumers() }
    }
    /// Temporary nil/scene suspension preserves route commands and the last known owner binding.
    public func invalidateEligibility() {
        session = nil; coordinator?.installSession(nil); suspendConsumers()
    }
    /// Call synchronously before app sign-out awaits. Recovery is independent of callback delivery.
    public func requireRecovery() {
        recoveryDisarmed = true
        for id in routes.keys where routes[id]?.hasRecoveryAuthority == true { routes[id]?.recoveryRequired = true }
        invalidateEligibility()
    }
    /// Only confirmed owner/configuration revocation discards navigation/command authority.
    public func revokeBinding() {
        invalidateEligibility()
        for entry in routes.values { coordinator?.dismissRoute(entry.captured.id) }
        for registration in registrations.values { registration.store?.detachWalkthroughOwner() }
        registrations.removeAll(); routes.removeAll()
        if boundOwner != nil { navigationGeneration = UUID(); sessionBindingGeneration = UUID() }
        boundOwner = nil; boundSessionID = nil; recoveryDisarmed = false
    }
    public func openProject(_ address: RepoAddress) -> Route { makeRoute(address, deliberate: true) }
    public func restoreProject(_ address: RepoAddress) -> Route { makeRoute(address, deliberate: false) }
    private func makeRoute(_ address: RepoAddress, deliberate: Bool) -> Route {
        let route = Route(address: address)
        guard !isClosing, configuration.endpoint != nil, routes.count < 128, session != nil, let boundOwner,
              let endpoint = configuration.endpoint, let request = try? WalkthroughRequest(address),
              let scope = try? WalkthroughScope(owner: boundOwner, configuredBaseURL: endpoint.baseURL,
                    deployment: configuration.deployment, realm: configuration.realm, allowHTTPForLoopback: endpoint.scheme == "http") else { return route }
        let captured = WalkthroughRoute(id: route.id, generation: route.generation, scope: scope, request: request)
        routes[route.id] = RouteEntry(route: route, captured: captured,
            command: deliberate ? WalkthroughFirstOpenCommand(route: captured) : nil,
            hasRecoveryAuthority: deliberate, recoveryRequired: deliberate && recoveryDisarmed)
        handOff(route.id)
        return route
    }
    private func handOff(_ id: UUID) {
        guard let coordinator, var entry = routes[id], !entry.handedOff else { return }
        coordinator.registerRoute(entry.captured, firstOpen: entry.command)
        entry.command = nil; entry.handedOff = true; routes[id] = entry
    }
    public func dismiss(_ route: Route) {
        guard let entry = routes.removeValue(forKey: route.id), entry.route == route else { return }
        coordinator?.dismissRoute(entry.captured.id)
        for (id, registration) in registrations where registration.routeID == route.id {
            registration.store?.detachWalkthroughOwner(); registrations.removeValue(forKey: id)
        }
    }
    public func recoveryRequired(for route: Route) -> Bool { routes[route.id]?.recoveryRequired == true }
    public func makeDetailStore(api: any RepositoryAPI, route: Route) -> DetailStore {
        pruneRegistrations()
        guard !isClosing, routes[route.id]?.route == route, registrations.count < 256 else { return DetailStore(api: api) }
        let store = DetailStore(api: api, owner: self, route: route)
        registrations[ObjectIdentifier(store)] = Registration(store: store, routeID: route.id)
        return store
    }
    func storageFailure(for store: DetailStore) -> Failure? {
        guard !isClosing, let registered = registrations[ObjectIdentifier(store)], registered.store === store,
              let entry = routes[registered.routeID], store.matchesWalkthroughAddress(entry.route.address),
              case .refused(let failure) = status else { return nil }
        return failure
    }
    func retryStorage(for store: DetailStore) async throws {
        guard storageFailure(for: store) != nil else { throw Failure.invalidTransition }
        try await reopenExistingStore()
    }
    private func pruneRegistrations() { registrations = registrations.filter { $0.value.store != nil } }
    private func suspendConsumers() {
        pruneRegistrations()
        for registration in registrations.values { registration.store?.suspendWalkthrough() }
    }
    private func wakeConsumers() {
        pruneRegistrations()
        for registration in registrations.values { if let store = registration.store { attach(store) } }
    }
    func attach(_ store: DetailStore) {
        guard status == .ready, eligible, preferences?.owner == boundOwner, preferences != nil, !recoveryDisarmed, let coordinator,
              let registered = registrations[ObjectIdentifier(store)], let entry = routes[registered.routeID],
              !entry.recoveryRequired, store.walkthroughDesiredActive else { return }
        store.attachWalkthrough(coordinator: coordinator, routeID: entry.captured.id)
    }
    func hasSourceRecoveryResumeAuthority(_ store: DetailStore) -> Bool {
        guard status == .ready, preferences?.owner == boundOwner, preferences != nil, coordinator != nil,
              let registration = registrations[ObjectIdentifier(store)], registration.store === store,
              let entry = routes[registration.routeID], entry.hasRecoveryAuthority,
              store.matchesWalkthroughAddress(entry.route.address) else { return false }
        return true
    }
    func canResumeAfterSourceRecovery(_ store: DetailStore) -> Bool {
        eligible && hasSourceRecoveryResumeAuthority(store)
    }
    private func checkRoute(_ store: DetailStore) -> RouteEntry? {
        guard status == .ready, eligible, !recoveryDisarmed, preferences?.owner == boundOwner,
              preferences != nil, store.walkthroughDesiredActive,
              let registered = registrations[ObjectIdentifier(store)], registered.store === store,
              let entry = routes[registered.routeID], store.matchesWalkthroughAddress(entry.route.address) else { return nil }
        return entry // Participation recovery is deliberately not Check authorization.
    }
    func requiresAccessRecovery(_ store: DetailStore) -> Bool {
        recoveryDisarmed && hasSourceRecoveryResumeAuthority(store)
    }
    public func resumeAccess(for store: DetailStore, binding: UUID) -> Bool {
        guard binding == sessionBindingGeneration, eligible, requiresAccessRecovery(store) else { return false }
        recoveryDisarmed = false // No attach/wake, route/source latch clear, or request.
        return true
    }
    func canCheckNewWalkthrough(_ store: DetailStore) -> Bool {
        _ = checkRevision // Shared physical ownership changes must refresh every route’s control.
        guard let entry = checkRoute(store), let action = store.checkSelection, store.checkSource != nil else { return false }
        return coordinator?.canCheck(routeID: entry.captured.id, action: action) == true
    }
    func checkNewWalkthrough(_ store: DetailStore) {
        guard let entry = checkRoute(store), let action = store.checkSelection, let source = store.checkSource,
              let coordinator else { return }
        let registration = ObjectIdentifier(store), binding = sessionBindingGeneration
        _ = coordinator.checkNewWalkthrough(routeID: entry.captured.id, action: action, source: source,
            isCurrent: { [weak self, weak store] in
                guard let self, let store, self.sessionBindingGeneration == binding,
                      self.registrations[registration]?.store === store else { return false }
                return self.checkRoute(store)?.route == entry.route && store.checkSelection == action
                    && store.checkSource?.revision == source.revision
            }, receive: { [weak store] result in store?.receiveAvailability(result) })
    }
    func canCreateNewWalkthrough(_ store: DetailStore) -> Bool {
        _ = checkRevision
        guard let entry = checkRoute(store), let action = store.checkSelection, let source = store.checkSource else { return false }
        return coordinator?.createOffer(routeID: entry.captured.id, action: action, source: source) != nil
    }
    func beginCreateConfirmation(_ store: DetailStore) -> CreateConfirmation? {
        guard let entry = checkRoute(store), let action = store.checkSelection, let source = store.checkSource,
              let offer = coordinator?.createOffer(routeID: entry.captured.id, action: action, source: source) else { return nil }
        let registration = ObjectIdentifier(store), binding = sessionBindingGeneration
        return CreateConfirmation(repository: entry.route.address.slug, offer: offer) { [weak self, weak store] in
            guard let self, let store, self.sessionBindingGeneration == binding,
                  self.registrations[registration]?.store === store else { return false }
            return self.checkRoute(store)?.route == entry.route && store.checkSource?.revision == source.revision
        }
    }
    func cancelCreateConfirmation(_ confirmation: CreateConfirmation) { confirmation.claimed = true }
    func confirmNewWalkthrough(_ store: DetailStore, confirmation: CreateConfirmation) {
        guard !confirmation.claimed, confirmation.current(), let entry = checkRoute(store), let coordinator,
              entry.captured.id == confirmation.offer.route.id,
              let expiry = coordinator.createExpiry(confirmation.offer) else { return }
        confirmation.claimed = true // Claim before any observable callback.
        let (deadline, overflow) = environment.monotonic().addingReportingOverflow(180_000)
        guard !overflow else { return }
        let current = confirmation.current, source = confirmation.offer.source
        let command = CreateCommand(id: confirmation.id, offer: confirmation.offer, deadline: deadline, bindBefore: expiry,
            isCurrent: current, makeDemand: { [weak self, weak store] child in
                guard child.kind == .newlyPrepared, current(), let self, let store,
                      store.checkSelection == child.selection.action else { return nil }
                return self.resumeCommand(store, entry: entry, source: source, known: child.selection.action,
                    deadline: deadline, expectedSelection: child.selection, bindBefore: expiry, current: current)
            }, attach: { [weak store] demand in
                store?.attachWalkthrough(coordinator: coordinator, routeID: entry.captured.id, resume: demand)
            }, stateChanged: { [weak store] active in store?.creationState(confirmation.id, active: active) })
        coordinator.createNewWalkthrough(command)
    }
    func cancelCreation(_ store: DetailStore) {
        guard let registered = registrations[ObjectIdentifier(store)] else { return }
        coordinator?.cancelCreation(routeID: registered.routeID)
    }
    func cancelCheck(_ store: DetailStore) {
        guard let registered = registrations[ObjectIdentifier(store)], let entry = routes[registered.routeID] else { return }
        coordinator?.cancelCheck(routeID: entry.captured.id)
    }
    /// Created only by the registered owner's deliberate Resume entry; never by attachment.
    @MainActor final class ResumeCommand {
        let id = UUID()
        let route: WalkthroughRoute
        let source: WalkthroughCheckSource
        let knownAction: WalkthroughActionIdentity?
        let deadline: Int64
        let isCurrent: @MainActor () -> Bool
        let didBind: @MainActor (ResumeCommand, WalkthroughActionIdentity) -> Void
        let expectedSelection: WalkthroughSelectionStamp?
        let bindingIsCurrent: @MainActor () -> Bool
        private(set) var action: WalkthroughActionIdentity?
        var cancelled = false
        fileprivate init(route: WalkthroughRoute, source: WalkthroughCheckSource, knownAction: WalkthroughActionIdentity?,
                         deadline: Int64, isCurrent: @escaping @MainActor () -> Bool,
                         expectedSelection: WalkthroughSelectionStamp? = nil,
                         bindingIsCurrent: @escaping @MainActor () -> Bool = { true },
                         didBind: @escaping @MainActor (ResumeCommand, WalkthroughActionIdentity) -> Void) {
            self.route = route; self.source = source; self.knownAction = knownAction; self.deadline = deadline
            self.isCurrent = isCurrent; self.didBind = didBind
            self.expectedSelection = expectedSelection; self.bindingIsCurrent = bindingIsCurrent
        }
        func bind(_ selected: WalkthroughSelectionStamp) throws {
            guard !cancelled, action == nil, isCurrent(), source.isCurrent(), bindingIsCurrent(),
                  expectedSelection == nil || expectedSelection == selected,
                  selected.action.selection == route.selection, knownAction == nil || knownAction == selected.action else { throw CancellationError() }
            action = selected.action; didBind(self, selected.action)
            guard !cancelled, isCurrent(), source.isCurrent(), bindingIsCurrent() else { throw CancellationError() }
        }
    }
    /// True means this entry handled (or safely refused) exact-action Resume.
    @discardableResult func resume(_ store: DetailStore) -> Bool {
        guard !store.walkthroughIdentityMismatch, eligible, let registered = registrations[ObjectIdentifier(store)], routes[registered.routeID] != nil,
              store.walkthroughDesiredActive else { return true }
        if store.checkSelection?.request.version != 1, let source = store.checkSource {
            guard status == .ready, preferences?.owner == boundOwner, preferences != nil, let coordinator,
                  let entry = routes[registered.routeID] else { return true }
            let binding = sessionBindingGeneration, registration = ObjectIdentifier(store), known = store.checkSelection
            let (deadline, overflow) = environment.monotonic().addingReportingOverflow(180_000)
            guard !overflow else { return true }
            recoveryDisarmed = false
            let current: @MainActor () -> Bool = { [weak self, weak store] in
                guard let self, let store, self.sessionBindingGeneration == binding,
                      self.registrations[registration]?.store === store else { return false }
                return self.checkRoute(store)?.route == entry.route && store.checkSource?.revision == source.revision
            }
            let command = resumeCommand(store, entry: entry, source: source, known: known, deadline: deadline, current: current)
            store.attachWalkthrough(coordinator: coordinator, routeID: entry.captured.id, resume: command)
            return true
        }
        guard store.checkSelection?.request.version != 2 else { return true }
        recoveryDisarmed = false; routes[registered.routeID]?.recoveryRequired = false
        attach(store)
        return false // Preserve the legacy consumer's source/receipt rules.
    }
    private func resumeCommand(_ store: DetailStore, entry: RouteEntry, source: WalkthroughCheckSource,
                               known: WalkthroughActionIdentity?, deadline: Int64,
                               expectedSelection: WalkthroughSelectionStamp? = nil, bindBefore: Int64? = nil,
                               current: @escaping @MainActor () -> Bool) -> ResumeCommand {
        ResumeCommand(route: entry.captured, source: source, knownAction: known, deadline: deadline,
            isCurrent: current, expectedSelection: expectedSelection,
            bindingIsCurrent: { [weak self] in
                guard let self else { return false }
                return (bindBefore.map { self.environment.monotonic() < $0 } ?? true)
                    && (expectedSelection.map { self.coordinator?.isCurrentSelection($0) == true } ?? true)
            }, didBind: { [weak self, weak store] command, action in
                guard let self, let store else { return }
                let live = { !command.cancelled && command.action == action && current() && source.isCurrent()
                    && command.bindingIsCurrent() && self.environment.monotonic() < deadline && store.checkSelection == action }
                guard live() else { return }
                self.routes[entry.captured.id]?.recoveryRequired = false
                guard live() else { return }
                self.routes[entry.captured.id]?.hasRecoveryAuthority = true
                guard live() else { return }
                store.acknowledgeResume(action, isCurrent: live)
            })
    }
    func cancelResume(_ store: DetailStore) {
        guard let registered = registrations[ObjectIdentifier(store)], let entry = routes[registered.routeID] else { return }
        coordinator?.cancelResume(routeID: entry.captured.id)
    }
    func isStillSaved(_ accepted: PaidWalkthroughPresentation, for store: DetailStore) -> Bool {
        guard !isClosing, let registered = registrations[ObjectIdentifier(store)], registered.store === store,
              routes[registered.routeID] != nil, let preferences, preferences.owner == accepted.identity.owner,
              preferences.owner == boundOwner else { return false }
        return preferences.retainsPaidSnapshot(accepted)
    }
    /// The shell owns this concrete instance; never reconstruct preferences during a receipt callback.
    public func registerPreferences(_ value: DiscoveryPreferences, owner: PreferenceOwner) {
        guard !isClosing, value.owner == owner, boundOwner == nil || boundOwner == owner else { return }
        guard preferences !== value else { return }
        preferences = value
        wakeConsumers() // attach is idempotent; paused subscriptions do not acquire fresh demand.
    }
    public func unregisterPreferences(_ value: DiscoveryPreferences) {
        guard preferences === value else { return }
        preferences = nil
        suspendConsumers()
    }
    private func observeSelection(_ selection: WalkthroughSelectedIdentity, observed: WalkthroughResolverSession) {
        func current() -> Bool {
            !isClosing && session?.epoch == observed.epoch && session?.sessionID == observed.sessionID
                && session?.scope == observed.scope && session?.owner == observed.owner
                && session?.eligible == true && observed.isCurrent() && !recoveryDisarmed
        }
        pruneRegistrations()
        for (id, registration) in Array(registrations) {
            guard current() else { return }
            guard let store = registration.store, let entry = routes[registration.routeID],
                  entry.captured.selection == selection.action.selection, store.matchesWalkthroughAddress(entry.route.address),
                  preferences?.owner == observed.owner, registrations[id]?.store === store else { continue }
            store.observeRetainedSelection(selection)
        }
    }
    private func withdraw(_ withdrawal: WalkthroughWithdrawal, observed: WalkthroughResolverSession) {
        func current() -> Bool {
            !isClosing && session?.epoch == observed.epoch && session?.sessionID == observed.sessionID
                && session?.scope == observed.scope && session?.owner == observed.owner
                && session?.eligible == true && observed.isCurrent() && !recoveryDisarmed
        }
        pruneRegistrations()
        for (id, registration) in Array(registrations) {
            guard current() else { return }
            guard let store = registration.store, let entry = routes[registration.routeID],
                  entry.captured.selection == withdrawal.action.selection,
                  store.matchesWalkthroughAddress(entry.route.address),
                  let preferences, preferences.owner == observed.owner else { continue }
            // Each preceding recipient may replace routes, the session or the current preferences instance.
            guard current(), self.preferences === preferences, registrations[id]?.store === store,
                  routes[registration.routeID]?.route == entry.route else { continue }
            store.withdraw(withdrawal, preferences: preferences) {
                current() && self.preferences === preferences && self.registrations[id]?.store === store
                    && self.routes[registration.routeID]?.route == entry.route
            }
        }
    }
    private func selected(_ selection: WalkthroughSelection) {
        for id in routes.keys where routes[id]?.captured.selection == selection {
            routes[id]?.hasRecoveryAuthority = true
            if recoveryDisarmed { routes[id]?.recoveryRequired = true }
        }
    }
}
