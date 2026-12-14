import Foundation

/// Bounded receipt observations per explicitly requested run. Owns workers through capture and physical retirement.
@MainActor final class WalkthroughCoordinator {
    private struct RouteEntry { let route: WalkthroughRoute; var command: WalkthroughFirstOpenCommand? }
    private struct Subscription {
        let routeID: UUID
        var source: WalkthroughSourceIdentity?
        var requested = false
        var selectionReadPending = false
        var observationOnlyRead = false
        var selected: WalkthroughActionIdentity?
        var identityMismatch = false
        var resume: WalkthroughOwner.ResumeCommand?
        let receive: @MainActor (WalkthroughUpdate) -> Void
    }
    var checkStateChanged: (@MainActor () -> Void)?
    var storageRefused: (@MainActor (Error) -> Void)?
    var receiptUnavailable: (@MainActor (WalkthroughWithdrawal, WalkthroughResolverSession) -> Void)?
    var selectionObserved: (@MainActor (WalkthroughSelectedIdentity, WalkthroughResolverSession) -> Void)?
    var selectionAcknowledged: (@MainActor (WalkthroughSelection) -> Void)?
    private let location: IntentStoreLocation
    private let environment: WalkthroughResolverEnvironment
    private var store: WalkthroughActions?
    private var session: WalkthroughResolverSession?
    private var routes: [UUID: RouteEntry] = [:]
    private var subscriptions: [UUID: Subscription] = [:]
    private var operations: [WalkthroughSelection: WalkthroughOperation] = [:]
    private var memory: [WalkthroughActionIdentity: WalkthroughActionMemory] = [:]
    private var currentSelections: [WalkthroughSelection: WalkthroughSelectionStamp] = [:]
    private var observedStoreID: String?
    private struct SelectionRead { let id: UUID; let task: Task<Void, Never> }
    private var selectionReads: [WalkthroughSelection: SelectionRead] = [:]
    private var checks: [WalkthroughSelection: WalkthroughCheckOperation] = [:]
    private var creations: [WalkthroughSelection: WalkthroughOwner.CreateCommand] = [:]
    private var highWater: Int64 = .min
    private var blocked = false
    private var closed = false
    private var recovering = false
    private var recoveryTask: Task<Void, Error>?
    private var closingTask: Task<Void, Error>?
    #if DEBUG && targetEnvironment(simulator)
    @MainActor private final class OfflineChildSetup {
        let id = UUID(), selection: WalkthroughSelection, routeID: UUID
        var task: Task<Void, Error>?, watchdog: Task<Void, Never>?
        init(_ route: WalkthroughRoute) { selection = route.selection; routeID = route.id }
    }
    private var offlineChildSetup: OfflineChildSetup?
    #endif

    /// One concrete wire attempt, constructible only by this bound worker.
    @MainActor final class SuccessorAttempt {
        private let action: WalkthroughActionIdentity
        private let validate: @MainActor () throws -> Void
        private var claimed = false
        fileprivate init(action: WalkthroughActionIdentity, validate: @escaping @MainActor () throws -> Void) {
            self.action = action; self.validate = validate
        }
        func claim() throws -> WalkthroughActionIdentity {
            guard !claimed, action.request.version == 2 else { throw CancellationError() }
            try validate(); claimed = true
            return action
        }
    }

    init(location: IntentStoreLocation, environment: WalkthroughResolverEnvironment, store: WalkthroughActions) {
        self.location = location; self.environment = environment; self.store = store
    }
    static func initializeEmpty(at location: IntentStoreLocation, environment: WalkthroughResolverEnvironment = .init()) async throws -> WalkthroughCoordinator {
        let store = try await WalkthroughActions.initializeEmpty(at: location, clock: environment.wall, makeKey: environment.makeKey, beforeFileOperation: environment.beforeFileOperation)
        return WalkthroughCoordinator(location: location, environment: environment, store: store)
    }
    static func openExisting(at location: IntentStoreLocation, environment: WalkthroughResolverEnvironment = .init()) async throws -> WalkthroughCoordinator {
        let store = try await WalkthroughActions.openExisting(at: location, clock: environment.wall, makeKey: environment.makeKey, beforeFileOperation: environment.beforeFileOperation)
        return WalkthroughCoordinator(location: location, environment: environment, store: store)
    }
    func installSession(_ newSession: WalkthroughResolverSession?) {
        guard !closed else { return }
        if session?.epoch == newSession?.epoch, session?.eligible == newSession?.eligible,
           session?.scope == newSession?.scope, session?.sessionID == newSession?.sessionID { return }
        #if DEBUG && targetEnvironment(simulator)
        offlineChildSetup?.task?.cancel()
        #endif
        for operation in operations.values { retire(operation) }
        for read in selectionReads.values { read.task.cancel() }
        for operation in checks.values { retireCheck(operation) }
        for command in creations.values { retireCreation(command) }
        for id in subscriptions.keys {
            subscriptions[id]?.resume?.cancelled = true; subscriptions[id]?.resume = nil
            subscriptions[id]?.requested = false; subscriptions[id]?.selectionReadPending = false
        }
        session = newSession
        if let newSession {
            for id in routes.keys where routes[id]?.route.scope != newSession.scope { routes[id]?.command = nil }
        } // nil suspends eligibility; confirmed revocation explicitly dismisses routes.
    }
    func registerRoute(_ route: WalkthroughRoute, firstOpen: WalkthroughFirstOpenCommand?) {
        guard !closed else { return }
        if routes[route.id] != nil { dismissRoute(route.id) }
        let valid = firstOpen.map { $0.route.id == route.id && $0.route.generation == route.generation && $0.route.selection == route.selection } ?? false
        routes[route.id] = RouteEntry(route: route, command: valid ? firstOpen : nil)
    }
    func matchesRoute(_ id: UUID, address: RepoAddress) -> Bool {
        guard let route = routes[id]?.route, let request = try? WalkthroughRequest(address) else { return false }
        return route.request.sameRoute(as: request)
    }
    private func canObserve(_ route: WalkthroughRoute) -> Bool {
        !closed && !blocked && !recovering && session?.eligible == true && session?.scope == route.scope && session?.isCurrent() == true
    }
    private func canRequest(_ route: WalkthroughRoute) -> Bool {
        guard creations[route.selection] == nil else { return false }
        #if DEBUG && targetEnvironment(simulator)
        if offlineChildSetup?.selection == route.selection { return false }
        #endif
        return canObserve(route)
    }
    func subscribe(routeID: UUID, source: RepoPreview?, resume command: WalkthroughOwner.ResumeCommand? = nil,
                   receive: @escaping @MainActor (WalkthroughUpdate) -> Void) -> UUID {
        let id = UUID()
        guard !closed, let route = routes[routeID]?.route else { receive(.sourceOnly); return id }
        let identity = source.flatMap { try? WalkthroughSourceIdentity($0, request: route.request) }
        subscriptions[id] = Subscription(routeID: routeID, source: identity, requested: canRequest(route), receive: receive)
        if let command { resume(subscriptionID: id, command: command); return id }
        if creations[route.selection] != nil {
            subscriptions[id]?.selectionReadPending = true; subscriptions[id]?.observationOnlyRead = true
            return id
        }
        if operations[route.selection] != nil {
            subscriptions[id]?.selectionReadPending = true
            refreshSelection(route.selection)
            return id
        }
        kick(route.selection)
        return id
    }
    /// A subscription can discover the current row while an older worker still owns its physical slot.
    private func refreshSelection(_ selection: WalkthroughSelection) {
        guard creations[selection] == nil else { return }
        guard selectionReads[selection] == nil, let store, let context = session,
              context.scope == selection.scope, context.eligible, context.isCurrent(), !closed, !blocked, !recovering else { return }
        let id = UUID(), started = environment.monotonic()
        let task = Task {
            let cohort = self.selectionCohort(selection)
            let observationOnly = cohort.contains { self.subscriptions[$0]?.observationOnlyRead == true }
            defer {
                if self.selectionReads[selection]?.id == id {
                    self.selectionReads.removeValue(forKey: selection)
                    if self.subscriptions.values.contains(where: { $0.selectionReadPending && self.routes[$0.routeID]?.route.selection == selection }) {
                        self.refreshSelection(selection)
                    }
                }
            }
            do {
                let acknowledged = try await store.readSelection(scope: selection.scope, request: selection.request)
                await self.environment.afterSelectionRead(acknowledged)
                await self.environment.afterSubscriptionSelectionRead()
                try Task.checkCancellation()
                guard self.store === store, !self.closed, !self.blocked, !self.recovering,
                      self.session?.epoch == context.epoch, self.session?.scope == context.scope,
                      self.session?.sessionID == context.sessionID, self.session?.eligible == true, context.isCurrent(),
                      self.subscriptions.values.contains(where: { self.routes[$0.routeID]?.route.selection == selection }) else { return }
                if self.creations[selection] != nil {
                    for id in cohort where self.subscriptions[id]?.selectionReadPending == true {
                        self.subscriptions[id]?.observationOnlyRead = true
                    }
                    return
                }
                if let acknowledged { _ = try self.acceptSelection(acknowledged, context: context, started: started, cohort: cohort, observationOnly: observationOnly) }
                else { for id in cohort { self.subscriptions[id]?.selectionReadPending = false; self.subscriptions[id]?.observationOnlyRead = false } }
                if !observationOnly { self.kick(selection) }
            } catch {
                if !(error is CancellationError) {
                    if !Task.isCancelled {
                        // This cohort's read completed with a refusal. Only a later
                        // subscriber or explicit new observation may request another.
                        for id in cohort { self.subscriptions[id]?.selectionReadPending = false }
                    }
                    self.storageFailure(error)
                }
            }
        }
        selectionReads[selection] = SelectionRead(id: id, task: task)
    }
    func canCheck(routeID: UUID, action: WalkthroughActionIdentity) -> Bool {
        guard let route = routes[routeID]?.route, canRequest(route), route.selection == action.selection,
              currentSelections[route.selection]?.action == action, let entry = memory[action],
              entry.receiptID != nil, !entry.quarantined, entry.pending == nil else { return false }
        if let old = checks[route.selection], old.task != nil || old.pending != nil { return false }
        return true
    }
    @discardableResult func checkNewWalkthrough(routeID: UUID, action: WalkthroughActionIdentity,
        source: WalkthroughCheckSource, isCurrent: @escaping @MainActor () -> Bool,
        receive: @escaping @MainActor (NewWalkthroughAvailability) -> Void) -> Bool {
        guard canCheck(routeID: routeID, action: action), source.isCurrent(), isCurrent(),
              let route = routes[routeID]?.route, let session, let stamp = currentSelections[action.selection] else { return false }
        let (deadline, overflow) = environment.monotonic().addingReportingOverflow(180_000)
        guard !overflow else { return false }
        if let old = checks[route.selection] {
            if old.acknowledged != nil, old.isCurrent(), old.source.isCurrent(), old.session.isCurrent(),
               old.session.epoch == session.epoch, currentSelections[route.selection] == old.selectionStamp {
                old.receive(.expired) // Revoke the still-live label before cancelling its expiry timer.
            }
            guard checks[route.selection]?.id == old.id else { return false }
            retireCheck(old)
            guard canCheck(routeID: routeID, action: action), source.isCurrent(), isCurrent(),
                  self.session?.epoch == session.epoch, currentSelections[route.selection] == stamp else { return false }
        }
        let operation = WalkthroughCheckOperation(route: route, selectionStamp: stamp, session: session, source: source,
            deadline: deadline, isCurrent: isCurrent, receive: receive)
        operation.expectedHighWater = highWater
        checks[route.selection] = operation
        operation.task = Task { await self.runCheck(operation) }
        operation.watchdog = Task {
            do {
                try await self.environment.sleep(180_000)
                guard !Task.isCancelled, self.checks[route.selection]?.id == operation.id else { return }
                if operation.isCurrent(), operation.source.isCurrent() { operation.receive(.paused) }
                self.retireCheck(operation)
            } catch {}
        }
        receive(.checking)
        checkStateChanged?() // Callbacks must observe the physical request already reserved.
        return true
    }
    func isCurrentSelection(_ stamp: WalkthroughSelectionStamp) -> Bool { currentSelections[stamp.action.selection] == stamp }
    func createExpiry(_ offer: WalkthroughCheckOperation) -> Int64? {
        guard let advice = offer.acknowledged?.advice else { return nil }
        let (expiry, overflow) = advice.dispatchedAt.addingReportingOverflow(30_000)
        guard !overflow, environment.monotonic() < min(expiry, offer.deadline) else { return nil }
        return min(expiry, offer.deadline)
    }
    func createOffer(routeID: UUID, action: WalkthroughActionIdentity, source: WalkthroughCheckSource) -> WalkthroughCheckOperation? {
        guard let offer = checks[action.selection], offer.route.id == routeID, offer.action == action,
              offer.source.revision == source.revision, offer.task == nil, offer.pending == nil,
              offer.acknowledged?.advice.decision == .eligible, createExpiry(offer) != nil,
              creations[action.selection] == nil else { return nil }
        do { try checkCommand(offer); return offer } catch { return nil }
    }
    func createNewWalkthrough(_ command: WalkthroughOwner.CreateCommand) {
        let offer = command.offer, selection = offer.action.selection
        guard command.isCurrent(), command.offer.source.isCurrent(),
              createOffer(routeID: offer.route.id, action: offer.action, source: offer.source) === offer,
              createExpiry(offer) == command.bindBefore, let advice = offer.acknowledged else { return }
        creations[selection] = command
        command.task = Task { await self.runCreation(command, advice: advice) }
        command.watchdog = Task {
            do {
                try await self.environment.sleep(max(0, command.bindBefore - self.environment.monotonic()))
                guard !Task.isCancelled, self.creations[selection] === command else { return }
                self.retireCreation(command)
            } catch {}
        }
        if let operation = operations[selection] { retire(operation); operation.subscribers.removeAll() }
        for id in selectionCohort(selection) {
            subscriptions[id]?.resume?.cancelled = true; subscriptions[id]?.resume = nil; subscriptions[id]?.requested = false
        }
        retireCheck(offer) // The creation task and original-expiry watchdog are already reserved.
        command.stateChanged(true)
    }
    func cancelCreation(routeID: UUID) {
        for command in creations.values where command.offer.route.id == routeID { retireCreation(command) }
    }
    private func retireCreation(_ command: WalkthroughOwner.CreateCommand) {
        command.cancelled = true; command.task?.cancel(); command.watchdog?.cancel(); command.demand?.cancelled = true
        for id in subscriptions.keys where subscriptions[id]?.resume === command.demand && command.demand != nil {
            subscriptions[id]?.resume = nil; subscriptions[id]?.requested = false
        }
    }
    private func checkCreation(_ command: WalkthroughOwner.CreateCommand) throws {
        try Task.checkCancellation()
        let offer = command.offer
        guard creations[offer.action.selection] === command, !command.cancelled, command.isCurrent(), offer.source.isCurrent(),
              environment.monotonic() < min(command.bindBefore, command.deadline), canObserve(offer.route),
              session?.epoch == offer.session.epoch, session?.sessionID == offer.session.sessionID, offer.session.isCurrent(),
              routes[offer.route.id]?.route.generation == offer.route.generation,
              currentSelections[offer.action.selection] == (command.child?.selection ?? offer.selectionStamp),
              try environment.wall() >= highWater else { throw CancellationError() }
        if command.child == nil {
            guard memory[offer.action]?.pending == nil, memory[offer.action]?.quarantined == false,
                  offer.expectedHighWater == highWater else { throw CancellationError() }
        }
    }
    private func runCreation(_ command: WalkthroughOwner.CreateCommand, advice: AcknowledgedWalkthroughAdvice) async {
        let offer = command.offer, selection = offer.action.selection, cohort = selectionCohort(offer.action.selection)
        var installed = false
        defer {
            command.watchdog?.cancel(); command.task = nil
            if !installed { retireCreation(command) }
            if creations[selection] === command { creations.removeValue(forKey: selection) }
            checkStateChanged?()
            command.stateChanged(false)
            if installed, let demand = command.demand, !demand.cancelled, demand.isCurrent(), demand.source.isCurrent(),
               subscriptions.values.contains(where: { $0.resume === demand }) { kick(selection) }
            if subscriptions.values.contains(where: { $0.selectionReadPending && routes[$0.routeID]?.route.selection == selection }) {
                refreshSelection(selection) // Original observation need only; its deferred read cannot join/kick a worker.
            }
        }
        do {
            try checkCreation(command)
            guard let store else { throw IntentFileStoreError.closed }
            let result = try await store.prepareSuccessor(advice)
            command.child = result // A real late acknowledgment remains a fact, never consent.
            let accepted = try acceptSelection(result.acknowledgedSelection, context: offer.session,
                started: command.deadline - 180_000, cohort: cohort, creation: command, observationOnly: true)
            guard accepted, result.kind == .newlyPrepared else { return }
            try checkCreation(command)
            guard let demand = command.makeDemand(result) else { return }
            command.demand = demand // Exact-command admission is reserved before attachment callbacks.
            command.attach(demand)
            try checkCreation(command)
            guard subscriptions.values.contains(where: { $0.resume === demand && $0.routeID == offer.route.id }),
                  !demand.cancelled, demand.isCurrent(), demand.source.isCurrent() else { return }
            installed = true
        } catch {
            if !(error is WalkthroughSuccessorError) { storageFailure(error) }
        }
    }
    private func canProject(_ route: WalkthroughRoute, creation: WalkthroughOwner.CreateCommand?) -> Bool {
        if canRequest(route) { return true }
        guard let creation, creations[route.selection] === creation, canObserve(route),
              session?.epoch == creation.offer.session.epoch, session?.sessionID == creation.offer.session.sessionID,
              session?.scope == creation.offer.session.scope,
              creation.offer.session.isCurrent(), routes[route.id]?.route.generation == route.generation,
              let child = creation.child, currentSelections[route.selection] == child.selection else { return false }
        // A durable acknowledgment remains observable after Create consent is cancelled.
        // Source/consent checks still govern exact demand admission, never this fact projection.
        return true
    }
    private func ownsCreatedDemand(_ command: WalkthroughOwner.ResumeCommand, route: WalkthroughRoute) -> Bool {
        guard let creation = creations[route.selection], creation.demand === command, !creation.cancelled,
              creation.isCurrent(), creation.offer.route.id == route.id, creation.offer.source.isCurrent(),
              let child = creation.child, child.kind == .newlyPrepared,
              command.expectedSelection == child.selection, currentSelections[route.selection] == child.selection else { return false }
        return canObserve(route)
    }
    func cancelCheck(routeID: UUID) {
        #if DEBUG && targetEnvironment(simulator)
        if offlineChildSetup?.routeID == routeID { offlineChildSetup?.task?.cancel() }
        #endif
        for operation in checks.values where operation.route.id == routeID { retireCheck(operation) }
    }
    private func retireCheck(_ operation: WalkthroughCheckOperation) {
        operation.retiring = true; operation.task?.cancel(); operation.watchdog?.cancel(); operation.expiry?.cancel()
        operation.acknowledged = nil
        checkStateChanged?()
    }
    private func checkCommand(_ operation: WalkthroughCheckOperation) throws {
        try Task.checkCancellation()
        guard !closed, !blocked, !recovering, !operation.retiring, operation.isCurrent(), operation.source.isCurrent(),
              environment.monotonic() < operation.deadline, operation.expectedHighWater == highWater,
              session?.epoch == operation.session.epoch, session?.scope == operation.session.scope,
              session?.sessionID == operation.session.sessionID, session?.eligible == true, operation.session.isCurrent(),
              routes[operation.route.id]?.route.generation == operation.route.generation,
              checks[operation.action.selection]?.id == operation.id,
              currentSelections[operation.action.selection] == operation.selectionStamp else { throw CancellationError() }
        guard try environment.wall() >= highWater else { throw CancellationError() }
        guard let entry = memory[operation.action], !entry.quarantined else { throw IntentFileStoreError.blocked }
    }
    private func runCheck(_ operation: WalkthroughCheckOperation) async {
        defer {
            operation.task = nil; operation.watchdog?.cancel(); operation.watchdog = nil
            if operation.pending == nil, operation.acknowledged == nil,
               checks[operation.action.selection]?.id == operation.id { checks.removeValue(forKey: operation.action.selection) }
            checkStateChanged?()
        }
        do {
            try checkCommand(operation)
            guard let store else { throw IntentFileStoreError.closed }
            let acknowledged: AcknowledgedWalkthroughSelection?
            do { acknowledged = try await store.readSelection(scope: operation.action.scope, request: operation.action.request) }
            catch { storageFailure(error); throw error }
            try checkCommand(operation)
            guard let acknowledged, acknowledged.selection == operation.selectionStamp else { throw CancellationError() }
            let request = try WalkthroughAdviceRequest(saved: acknowledged.saved, source: operation.source.identity)
            let context = operation.session
            let authentication = APIAuthentication(trustedOrigin: context.endpoint.originURL, allowHTTPForLoopback: context.endpoint.scheme == "http") {
                try await self.checkCommand(operation)
                let token = try await context.token()
                try await self.checkCommand(operation)
                return token
            }
            let api = APIClient(protectedEndpoint: context.endpoint, session: environment.urlSession, authentication: authentication,
                beforeProtectedDispatch: {
                    try await self.checkCommand(operation)
                    try await self.environment.afterDispatchGate()
                    try await self.checkCommand(operation)
                }, adviceMonotonic: environment.monotonic, afterAdviceCompletion: environment.afterAdviceCompletion)
            let advice = try await api.successorAdvice(request)
            // A complete verified fact belongs to this slot even after cancellation.
            operation.pending = advice
            let captured = try await captureAdvice(operation, store: store)
            guard captured.currentTip == operation.selectionStamp else { throw CancellationError() }
            try checkCommand(operation)
            let (age, overflow) = environment.monotonic().subtractingReportingOverflow(advice.dispatchedAt)
            guard !overflow, age >= 0, age < 30_000 else { operation.receive(.expired); return }
            operation.acknowledged = captured
            operation.receive(advice.decision == .eligible ? .eligible : .refused)
            operation.expiry = Task {
                do {
                    try await self.environment.sleep(min(30_000 - age, max(0, operation.deadline - self.environment.monotonic())))
                    guard !Task.isCancelled, self.checks[operation.action.selection]?.id == operation.id else { return }
                    if operation.isCurrent(), operation.source.isCurrent() { operation.receive(.expired) }
                    guard self.checks[operation.action.selection]?.id == operation.id else { return }
                    self.retireCheck(operation)
                    if operation.task == nil, operation.pending == nil,
                       self.checks[operation.action.selection]?.id == operation.id {
                        self.checks.removeValue(forKey: operation.action.selection)
                    }
                } catch {}
            }
        } catch {
            if operation.isCurrent(), operation.source.isCurrent(), !closed, !blocked { operation.receive(.paused) }
        }
    }
    private func captureAdvice(_ operation: WalkthroughCheckOperation, store: WalkthroughActions) async throws -> AcknowledgedWalkthroughAdvice {
        guard let fact = operation.pending, fact.request.action == operation.action else { throw WalkthroughReceiptError.invalidBinding }
        let captured: AcknowledgedWalkthroughAdvice
        do {
            #if DEBUG && targetEnvironment(simulator)
            captured = try await store.recordAdvice(fact, offlineFailure: environment.adviceCaptureFailure)
            #else
            captured = try await store.recordAdvice(fact)
            #endif
        }
        catch {
            if error is WalkthroughReceiptError || isIntentRefusal(error) {
                memory[operation.action]?.quarantined = true
                if error is WalkthroughReceiptError { operation.pending = nil }
            } else { blockStorage(error) }
            throw error
        }
        // Only this owned advice acknowledgment clears this advice; receipt pending is independent.
        operation.pending = nil
        operation.expectedHighWater = captured.captured.wallHighWater
        _ = try rememberFact(captured.captured, sequence: captured.snapshotSequence, started: operation.deadline - 180_000)
        if fact.predecessor.durableReason == .sourceUnavailable, captured.captured.state == .unavailable {
            receiptUnavailable?(WalkthroughWithdrawal(action: operation.action, receiptID: fact.predecessor.id,
                githubID: captured.captured.githubID, owner: operation.session.owner), operation.session)
        }
        return captured
    }
    func updateSource(subscriptionID: UUID, source: RepoPreview) {
        updateSourceLocally(subscriptionID: subscriptionID, source: source)
        if let sub = subscriptions[subscriptionID], let route = routes[sub.routeID]?.route { kick(route.selection) }
    }
    /// Source return may retire incompatible participation but never grants observation demand.
    func updateSourceLocally(subscriptionID: UUID, source: RepoPreview) {
        guard var sub = subscriptions[subscriptionID], let route = routes[sub.routeID]?.route else { return }
        let identity = try? WalkthroughSourceIdentity(source, request: route.request)
        if identity != sub.source, sub.selected != nil { sub.requested = false }
        sub.source = identity
        if identity == nil { sub.identityMismatch = false }
        subscriptions[subscriptionID] = sub
        if let operation = operations[route.selection], identity != operation.source {
            operation.subscribers.remove(subscriptionID)
            if participants(operation).isEmpty { retire(operation) }
        }
        _ = projectIdentity(subscriptionID)
    }
    func resume(subscriptionID: UUID) {
        guard let sub = subscriptions[subscriptionID], let route = routes[sub.routeID]?.route else { return }
        if projectIdentity(subscriptionID) { return }
        subscriptions[subscriptionID]?.requested = canRequest(route); kick(route.selection)
    }
    func resume(subscriptionID: UUID, command: WalkthroughOwner.ResumeCommand) {
        guard let sub = subscriptions[subscriptionID], let route = routes[sub.routeID]?.route,
              (canRequest(route) || ownsCreatedDemand(command, route: route)), route.id == command.route.id, route.generation == command.route.generation,
              command.isCurrent(), command.source.isCurrent(), environment.monotonic() < command.deadline,
              // Publishing a pause makes Resume available before the worker releases its slot.
              // Allow one fresh command to wait for that slot, never a duplicate in flight.
              operations[route.selection]?.resume == nil || operations[route.selection]?.retiring == true,
              !subscriptions.values.contains(where: { $0.resume != nil && routes[$0.routeID]?.route.selection == route.selection }) else { return }
        if let creation = creations[route.selection], ownsCreatedDemand(command, route: route) {
            subscriptions[subscriptionID]?.selected = creation.child?.selection.action
            subscriptions[subscriptionID]?.selectionReadPending = false
            _ = projectIdentity(subscriptionID, creation: creation)
            guard ownsCreatedDemand(command, route: route), subscriptions[subscriptionID] != nil,
                  command.isCurrent(), command.source.isCurrent(), !command.cancelled else { return }
        }
        subscriptions[subscriptionID]?.resume = command
        subscriptions[subscriptionID]?.requested = true
        // Explicit consent gets its own acknowledged read after any old physical worker drains.
        if let operation = operations[route.selection] { retire(operation) }
        kick(route.selection)
    }
    func cancelResume(routeID: UUID) {
        for id in subscriptions.keys where subscriptions[id]?.routeID == routeID {
            if let command = subscriptions[id]?.resume {
                command.cancelled = true; subscriptions[id]?.resume = nil; subscriptions[id]?.requested = false
            }
        }
        for operation in operations.values where operation.resume?.route.id == routeID { retire(operation) }
    }
    /// Local facts only: no action lookup, observation demand, or transport.
    @discardableResult private func projectIdentity(_ id: UUID, creation: WalkthroughOwner.CreateCommand? = nil) -> Bool {
        guard let sub = subscriptions[id], let route = routes[sub.routeID]?.route,
              canProject(route, creation: creation), let observedSession = session, let source = sub.source, let selected = sub.selected,
              selected.selection == route.selection, let entry = memory[selected] else { return false }
        guard currentSelections[route.selection]?.action == selected else { return false }
        let mismatch = !source.matches(entry.saved)
        let wasMismatch = sub.identityMismatch
        subscriptions[id]?.identityMismatch = mismatch
        if mismatch || wasMismatch { subscriptions[id]?.requested = false }
        sub.receive(.selected(WalkthroughSelectedIdentity(action: selected, githubID: entry.saved.githubID)))
        // The first callback may revoke the route/session or change this source.
        guard let current = subscriptions[id], current.source == source, current.selected == selected,
              routes[current.routeID]?.route.generation == route.generation,
              session?.epoch == observedSession.epoch, session?.sessionID == observedSession.sessionID,
              canProject(route, creation: creation) else { return mismatch }
        if mismatch { if !wasMismatch { current.receive(.identityMismatch) } }
        else if entry.saved.request.version == 2, entry.receiptID == nil {
            current.receive(.paused("Resume when you’re ready to submit this saved walkthrough action."))
        } else if wasMismatch { current.receive(.paused("Source preview changed. Resume to check the saved walkthrough.")) }
        return mismatch
    }
    func unsubscribe(_ id: UUID) {
        subscriptions[id]?.resume?.cancelled = true
        for operation in operations.values where operation.resumeSubscriberID == id { retire(operation) }
        guard let sub = subscriptions.removeValue(forKey: id), let route = routes[sub.routeID]?.route,
              let operation = operations[route.selection], participants(operation).isEmpty else { return }
        retire(operation)
    }
    func dismissRoute(_ id: UUID) {
        for token in subscriptions.filter({ $0.value.routeID == id }).keys { unsubscribe(token) }
        cancelCheck(routeID: id); cancelCreation(routeID: id)
        let selection = routes.removeValue(forKey: id)?.route.selection
        if let selection, !routes.values.contains(where: { $0.route.selection == selection }) { selectionReads[selection]?.task.cancel() }
    }
    private func participants(_ operation: WalkthroughOperation) -> [UUID] {
        subscriptions.compactMap { id, sub in
            guard operation.subscribers.contains(id), let route = routes[sub.routeID]?.route,
                  route.selection == operation.selection, sub.source == operation.source else { return nil }
            return id
        }
    }
    private func kick(_ selection: WalkthroughSelection) {
        guard creations[selection] == nil else { return }
        #if DEBUG && targetEnvironment(simulator)
        if offlineChildSetup?.selection == selection { return }
        #endif
        guard !closed, !blocked, !recovering, let session, session.eligible, session.scope == selection.scope, session.isCurrent() else { return }
        for id in subscriptions.keys {
            if let command = subscriptions[id]?.resume,
               command.cancelled || !command.isCurrent() || !command.source.isCurrent() || environment.monotonic() >= command.deadline {
                command.cancelled = true; subscriptions[id]?.resume = nil; subscriptions[id]?.requested = false
            }
        }
        let eligible = subscriptions.filter { _, sub in routes[sub.routeID]?.route.selection == selection && sub.source != nil && !sub.identityMismatch && !sub.selectionReadPending }
        guard let first = eligible.first(where: { $0.value.requested && $0.value.resume != nil }) ?? eligible.first(where: { $0.value.requested }), let source = first.value.source else { return }
        if let operation = operations[selection] {
            if !operation.retiring {
                for (id, sub) in eligible where sub.source == operation.source {
                    operation.subscribers.insert(id); subscriptions[id]?.requested = false
                }
            }
            return
        }
        let (deadline, overflow) = environment.monotonic().addingReportingOverflow(180_000)
        guard !overflow else { return }
        let commands = eligible.values.compactMap { routes[$0.routeID]?.command }
        let command = first.value.resume
        let operation = WalkthroughOperation(selection: selection, session: session, source: source, commands: commands,
            deadline: command?.deadline ?? deadline, resume: command, resumeSubscriberID: command == nil ? nil : first.key)
        subscriptions[first.key]?.resume = nil
        operation.subscribers = Set(eligible.filter { $0.value.source == source }.keys)
        operations[selection] = operation // Reserve before actor hopping, including admission.
        for id in participants(operation) { subscriptions[id]?.requested = false }
        operation.task = Task { await self.run(operation) }
        armWatchdog(operation, deadline: operation.deadline)
        Task {
            await operation.task?.value // Actual worker completion includes receipt capture.
            if operation.resume != nil, let before = self.environment.beforeResumeRetirement { await before() }
            operation.resume?.cancelled = true
            operation.watchdog?.cancel()
            guard self.operations[selection]?.id == operation.id else { return }
            self.operations.removeValue(forKey: selection)
            self.kick(selection)
        }
    }
    private func armWatchdog(_ operation: WalkthroughOperation, deadline: Int64) {
        operation.watchdog?.cancel()
        let remaining = deadline.subtractingReportingOverflow(environment.monotonic())
        guard !remaining.overflow else { retire(operation); return }
        let delay = max(0, remaining.partialValue)
        operation.watchdog = Task {
            do {
                try await self.environment.sleep(delay)
                guard !Task.isCancelled, self.operations[operation.selection]?.id == operation.id else { return }
                self.retire(operation)
            } catch {}
        }
    }
    private func retire(_ operation: WalkthroughOperation) {
        operation.resume?.cancelled = true
        operation.retiring = true; operation.task?.cancel()
    }
    private func check(_ operation: WalkthroughOperation) throws {
        try Task.checkCancellation()
        if let command = operation.resume {
            guard !command.cancelled, command.isCurrent(), command.source.isCurrent(),
                  command.source.identity == operation.source,
                  operation.resumeSubscriberID.map({ subscriptions[$0] != nil }) == true,
                  command.action == nil || command.action == operation.action else { throw CancellationError() }
        }
        guard operation.session.isCurrent() else { retire(operation); throw CancellationError() }
        guard !closed, !blocked, !recovering, !operation.retiring, session?.epoch == operation.session.epoch,
              session?.scope == operation.selection.scope, session?.sessionID == operation.session.sessionID,
              session?.eligible == true, !participants(operation).isEmpty,
              environment.monotonic() < operation.deadline else { throw CancellationError() }
        if let action = operation.action, let entry = memory[action] {
            guard currentSelections[operation.selection]?.action == action else { throw CancellationError() }
            guard !entry.quarantined, entry.pending == nil, operation.source.matches(entry.saved) else { throw WalkthroughReceiptWireFailure.binding }
            if operation.posting {
                let now = try environment.wall()
                guard now >= highWater, now < entry.saved.replayUntil, environment.monotonic() < entry.replayCeiling else { throw CancellationError() }
            }
        }
    }
    private func observe(_ watermark: Int64) {
        highWater = max(highWater, watermark)
        for operation in checks.values where operation.expectedHighWater != highWater && !operation.retiring {
            if operation.acknowledged != nil, operation.isCurrent(), operation.source.isCurrent() { operation.receive(.expired) }
            retireCheck(operation)
        }
        let now = try? environment.wall(), monotonic = environment.monotonic()
        var shortened = Set<WalkthroughActionIdentity>()
        for (action, entry) in memory {
            let remaining = entry.saved.replayUntil.subtractingReportingOverflow(highWater)
            let ceiling = monotonic.addingReportingOverflow(max(0, remaining.partialValue))
            let bounded = remaining.overflow || ceiling.overflow ? monotonic : ceiling.partialValue
            if bounded < entry.replayCeiling { entry.replayCeiling = bounded; shortened.insert(action) }
        }
        for operation in operations.values where operation.posting && !operation.retiring {
            guard let action = operation.action, let entry = memory[action] else { continue }
            if now == nil || now! < highWater || highWater >= entry.saved.replayUntil || monotonic >= entry.replayCeiling {
                retire(operation)
            } else if shortened.contains(action) {
                armWatchdog(operation, deadline: min(operation.deadline, entry.replayCeiling))
            }
        }
    }
    private func rememberFact(_ saved: StoredWalkthroughIntent, sequence: UInt64, started: Int64) throws -> WalkthroughActionMemory {
        observe(saved.wallHighWater)
        let action = WalkthroughActionIdentity(selection: WalkthroughSelection(scope: saved.scope, request: saved.request), key: saved.key)
        if let entry = memory[action], entry.snapshotSequence > sequence { return entry }
        let remaining = saved.replayUntil.subtractingReportingOverflow(max(saved.wallHighWater, try environment.wall()))
        let ceiling = started.addingReportingOverflow(max(0, remaining.partialValue))
        guard !remaining.overflow, !ceiling.overflow else { throw WalkthroughIntentError.arithmeticOverflow }
        if let entry = memory[action] {
            if let id = saved.receiptID, let remembered = entry.receiptID, id != remembered { entry.quarantined = true }
            entry.saved = saved; entry.receiptID = entry.receiptID ?? saved.receiptID
            entry.replayCeiling = min(entry.replayCeiling, ceiling.partialValue)
        } else {
            guard memory.count < IntentSnapshotCodec.maximumRecords else { throw WalkthroughIntentError.capacity }
            memory[action] = WalkthroughActionMemory(saved: saved, ceiling: ceiling.partialValue)
        }
        memory[action]!.snapshotSequence = sequence
        return memory[action]!
    }
    private func selectionCohort(_ selection: WalkthroughSelection) -> Set<UUID> {
        Set(subscriptions.keys.filter { routes[subscriptions[$0]!.routeID]?.route.selection == selection })
    }
    @discardableResult private func acceptSelection(_ acknowledged: AcknowledgedWalkthroughSelection,
                                                   context: WalkthroughResolverSession, started: Int64, cohort: Set<UUID>,
                                                   creation: WalkthroughOwner.CreateCommand? = nil, observationOnly: Bool = false) throws -> Bool {
        let stamp = acknowledged.selection, selection = stamp.action.selection
        guard observedStoreID == nil || observedStoreID == stamp.storeID else { throw IntentFileStoreError.inconsistent }
        if let previous = currentSelections[selection] {
            guard stamp.creationRevision >= previous.creationRevision else { return false }
            guard stamp.creationRevision != previous.creationRevision || stamp.action == previous.action else { throw IntentFileStoreError.inconsistent }
        }
        let entry = try rememberFact(acknowledged.saved, sequence: acknowledged.snapshotSequence, started: started)
        let replacing = currentSelections[selection].map { $0.action != stamp.action } ?? false
        observedStoreID = stamp.storeID; currentSelections[selection] = stamp
        if let held = creations[selection], (held.child?.selection ?? held.offer.selectionStamp) != stamp { retireCreation(held) }
        if replacing {
            if let operation = operations[selection], operation.action != stamp.action {
                retire(operation); operation.subscribers.removeAll()
            }
            for id in subscriptions.keys where routes[subscriptions[id]!.routeID]?.route.selection == selection { subscriptions[id]?.requested = false }
        }
        func live() -> Bool {
            !closed && !blocked && !recovering && session?.epoch == context.epoch && session?.scope == context.scope
                && session?.sessionID == context.sessionID && session?.eligible == true && context.isCurrent() && currentSelections[selection] == stamp
        }
        guard live() else { return true }
        // Only recipients covered by this read may share its acknowledgment or worker.
        for id in cohort {
            guard let sub = subscriptions[id], let route = routes[sub.routeID]?.route,
                  route.selection == selection, canProject(route, creation: creation) else { continue }
            subscriptions[id]?.selected = stamp.action; subscriptions[id]?.selectionReadPending = false; subscriptions[id]?.observationOnlyRead = false
            if !observationOnly, creation == nil, sub.requested, let operation = operations[selection], operation.action == stamp.action,
               !operation.retiring, operation.source == sub.source, operation.session.epoch == context.epoch {
                operation.subscribers.insert(id); subscriptions[id]?.requested = false
            }
        }
        let identity = WalkthroughSelectedIdentity(action: stamp.action, githubID: entry.saved.githubID)
        selectionObserved?(identity, context)
        for id in cohort {
            guard live() else { break }
            if subscriptions[id]?.selected == stamp.action { projectIdentity(id, creation: creation) }
        }
        return true
    }
    private func consume(_ operation: WalkthroughOperation) {
        for command in operation.commands {
            if routes[command.route.id]?.route.generation == command.route.generation,
               routes[command.route.id]?.command?.id == command.id { routes[command.route.id]?.command = nil }
        }
    }
    private func emit(_ update: WalkthroughUpdate, operation: WalkthroughOperation) {
        switch update {
        case .preparing, .pending: break
        default: operation.retiring = true
        }
        for id in participants(operation) {
            // A recipient may synchronously change session, routes or another subscription.
            guard session?.epoch == operation.session.epoch, session?.scope == operation.selection.scope,
                  session?.sessionID == operation.session.sessionID, session?.owner == operation.session.owner, !closed else { return }
            guard let sub = subscriptions[id], sub.source == operation.source,
                  routes[sub.routeID]?.route.selection == operation.selection else { continue }
            if sub.identityMismatch { continue }
            if let action = operation.action {
                guard currentSelections[operation.selection]?.action == action, sub.selected == action else { continue }
            } else if sub.selected != nil { continue }
            switch update {
            case .ready, .pending, .unavailable:
                guard operation.session.isCurrent() else { retire(operation); return }
                guard !Task.isCancelled, !blocked, !recovering, session?.eligible == true,
                      environment.monotonic() < operation.deadline else { return }
                if case .pending = update {
                    guard !operation.retiring, operations[operation.selection]?.id == operation.id else { return }
                }
            default: break
            }
            sub.receive(update)
        }
    }
    private func isIntentRefusal(_ error: Error) -> Bool {
        guard let error = error as? WalkthroughIntentError else { return false }
        return [.capacity, .arithmeticOverflow, .invalidIdentity].contains(error)
    }
    private func blockStorage(_ error: Error = IntentFileStoreError.blocked) {
        #if DEBUG && targetEnvironment(simulator)
        offlineChildSetup?.task?.cancel()
        #endif
        let newlyBlocked = !blocked
        blocked = true
        for operation in operations.values { retire(operation) }
        for read in selectionReads.values { read.task.cancel() }
        for operation in checks.values { retireCheck(operation) }
        for command in creations.values { retireCreation(command) }
        if newlyBlocked { storageRefused?(error) }
    }
    private func storageFailure(_ error: Error) {
        if error is CancellationError || error is WalkthroughSubmissionError || error is WalkthroughReceiptError || isIntentRefusal(error) { return }
        blockStorage(error)
    }
    private func captureFailure(_ error: Error, entry: WalkthroughActionMemory) {
        if error is WalkthroughReceiptError {
            entry.pending = nil // Conclusively invalid metadata is not retryable I/O evidence.
        } else if !isIntentRefusal(error) {
            // Capture ignores caller cancellation: any unexpected failure remains uncertain.
            blockStorage(error); return
        }
        // Valid facts refused by a pure storage bound remain retained, never overwritten by GET.
        entry.quarantined = true
    }
    private func run(_ operation: WalkthroughOperation) async {
        emit(.preparing, operation: operation)
        do {
            try check(operation)
            guard let store else { throw IntentFileStoreError.closed }
            let selection = operation.selection
            var acknowledged: AcknowledgedWalkthroughSelection?
            var cohort = selectionCohort(selection) // Capture before the actual actor read starts.
            do {
                acknowledged = try await store.readSelection(scope: selection.scope, request: selection.request)
                await environment.afterSelectionRead(acknowledged)
                if acknowledged == nil {
                    try check(operation)
                    guard operation.commands.contains(where: { routes[$0.route.id]?.command?.id == $0.id }) else {
                        emit(.sourceOnly, operation: operation); return
                    }
                    guard memory.count < IntentSnapshotCodec.maximumRecords else { throw WalkthroughIntentError.capacity }
                    cohort = selectionCohort(selection)
                    acknowledged = try await store.prepareSelection(scope: selection.scope, request: selection.request)
                }
            } catch { storageFailure(error); throw error }
            let saved = acknowledged!.saved
            operation.action = acknowledged!.selection.action
            guard try acceptSelection(acknowledged!, context: operation.session, started: operation.deadline - 180_000, cohort: cohort) else { throw CancellationError() }
            if saved.request.version == 1 {
                consume(operation) // A completed v1 admission remains acknowledged even after cancellation.
                selectionAcknowledged?(selection)
            }
            let entry = memory[acknowledged!.selection.action]!
            try check(operation)
            if entry.saved.request.version == 2 {
                selectionAcknowledged?(selection) // Current-row control authority; no demand or latch clearance.
                if let command = operation.resume {
                    try command.bind(acknowledged!.selection)
                    try check(operation)
                } else if entry.receiptID == nil {
                    emit(.paused("Resume when you’re ready to submit this saved walkthrough action."), operation: operation); return
                }
            } else if let command = operation.resume {
                try command.bind(acknowledged!.selection)
                try check(operation)
            }
            if entry.receiptID == nil {
                operation.posting = true
                let status: WalkthroughSubmissionStatus
                do { status = try await store.prepareSubmission(scope: selection.scope, request: entry.saved.request, key: entry.saved.key) }
                catch { storageFailure(error); throw error }
                switch status {
                case .recorded(let record):
                    guard record.scope == entry.saved.scope, record.request == entry.saved.request, record.key == entry.saved.key else { throw WalkthroughSubmissionError.invalidBinding }
                    observe(record.wallHighWater)
                    armWatchdog(operation, deadline: min(operation.deadline, entry.replayCeiling))
                case .expired(let watermark), .clockRollback(let watermark):
                    observe(watermark); emit(.paused("This saved action cannot be submitted now."), operation: operation); return
                }
            }
            try check(operation)
            let context = operation.session
            let authentication = APIAuthentication(trustedOrigin: context.endpoint.originURL, allowHTTPForLoopback: context.endpoint.scheme == "http") {
                try await self.check(operation)
                let token = try await context.token()
                try await self.check(operation)
                return token
            }
            let api = APIClient(protectedEndpoint: context.endpoint, session: environment.urlSession, authentication: authentication,
                beforeProtectedDispatch: {
                    try await self.check(operation)
                    try await self.environment.afterDispatchGate()
                    try await self.check(operation)
                }, afterReceiptEOF: environment.afterReceiptEOF, afterReceiptCompletion: environment.afterReceiptCompletion)
            let expectedReceipt = entry.receiptID
            var getAttempts = 0
            var reconnects = 0
            func readReceipt(_ id: WalkthroughReceiptID, minimumDelay: Int64) async throws -> WalkthroughReceiptResponse {
                while true {
                    try check(operation)
                    getAttempts += 1 // Includes token acquisition and interrupted reads.
                    do { return try await api.walkthrough(id) }
                    catch let interruption as InterruptedReceiptRead {
                        guard entry.saved.state?.isPending == true, getAttempts < 120, reconnects < 2 else { throw interruption }
                        reconnects += 1
                        let delay = max(minimumDelay, Int64(reconnects * 1000))
                        let wake = environment.monotonic().addingReportingOverflow(delay)
                        guard !wake.overflow, wake.partialValue < operation.deadline else { throw interruption }
                        try check(operation)
                        try await environment.sleep(delay)
                    }
                }
            }
            var response: WalkthroughReceiptResponse
            if let expectedReceipt {
                response = try await readReceipt(expectedReceipt, minimumDelay: 0)
            } else if entry.saved.request.version == 2 {
                guard let action = operation.action, operation.resume?.action == action else { throw CancellationError() }
                let attempt = SuccessorAttempt(action: action) { try self.check(operation) }
                response = try await api.startSuccessor(attempt)
            } else { response = try await api.startWalkthrough(entry.saved.request, actionKey: entry.saved.key) }
            while true {
                guard try await capture(response, store: store, operation: operation, entry: entry) else { return }
                try check(operation)
                if entry.saved.state == .ready, response.observation?.disposition == .ready {
                    let preview = try response.validatePresentationBinding(.init(savedReceiptID: entry.receiptID, savedGitHubID: entry.saved.githubID,
                        currentSourceSlug: operation.source.slug, currentSourceGitHubID: operation.source.githubID))
                    if let expected = entry.saved.request.successor?.expectedGitHubID {
                        guard preview.githubId.map({ $0 > 0 && UInt64($0) == expected }) == true else { throw WalkthroughReceiptWireFailure.binding }
                    }
                    guard let action = operation.action, let receiptID = entry.receiptID else { throw WalkthroughReceiptError.invalidBinding }
                    let githubID = entry.saved.githubID ?? response.observation?.githubID
                        ?? preview.githubId.map(UInt64.init) ?? operation.source.githubID.map(UInt64.init)
                    emit(.ready(preview, WalkthroughAcceptedIdentity(action: action, receiptID: receiptID,
                        githubID: githubID, owner: operation.session.owner)), operation: operation); return
                }
                if let observation = response.observation, observation.disposition == .concreteUnavailable,
                   let action = operation.action, observation.receiptID == entry.receiptID {
                    let withdrawal = WalkthroughWithdrawal(action: action, receiptID: observation.receiptID,
                        githubID: entry.saved.githubID ?? observation.githubID, owner: operation.session.owner)
                    emit(.unavailable(withdrawal), operation: operation)
                    return
                }
                guard entry.saved.state?.isPending == true, response.observation?.disposition.storedState?.isPending == true,
                      let polling = response.polling else {
                    emit(.paused("Receipt saved. Resume to check it again."), operation: operation); return
                }
                let delay = Int64(try polling.get())
                emit(.pending, operation: operation)
                try check(operation) // A progress callback can synchronously revoke eligibility.
                let wake = environment.monotonic().addingReportingOverflow(delay)
                guard getAttempts < 120, !wake.overflow, wake.partialValue < operation.deadline else {
                    emit(.paused("Observation limit reached. Resume to check the saved receipt."), operation: operation); return
                }
                try await environment.sleep(delay)
                try check(operation)
                guard let id = entry.receiptID else { throw WalkthroughReceiptError.invalidBinding }
                response = try await readReceipt(id, minimumDelay: delay)
            }
        } catch {
            emit(.paused(blocked ? "Walkthrough storage is unavailable. Reopen it before continuing." : "Walkthrough observation paused. Source remains available."), operation: operation)
        }
    }
    private func capture(_ response: WalkthroughReceiptResponse, store: WalkthroughActions,
                         operation: WalkthroughOperation, entry: WalkthroughActionMemory) async throws -> Bool {
        // No cancellation/eligibility check before installing complete evidence and capturing it.
        let hadReplayWatchdog = operation.posting
        operation.posting = false
        guard let fact = response.captureObservation else { throw APIError.invalidResponse }
        if let known = entry.receiptID, known != fact.receiptID { entry.quarantined = true; throw WalkthroughReceiptError.conflictingReceipt }
        entry.receiptID = fact.receiptID; entry.pending = fact
        if hadReplayWatchdog { armWatchdog(operation, deadline: operation.deadline) }
        let captured: WalkthroughReceiptStatus
        do { captured = try await store.recordReceipt(scope: operation.selection.scope, request: entry.saved.request, key: entry.saved.key, observation: fact) }
        catch { captureFailure(error, entry: entry); throw error }
        switch captured {
        case .staleObservation:
            entry.pending = nil
            emit(.paused("The saved receipt needs a fresh observation."), operation: operation); return false
        case .recorded(let acknowledged):
            entry.pending = nil
            _ = try rememberFact(acknowledged.captured, sequence: acknowledged.snapshotSequence, started: operation.deadline - 180_000)
            if fact.disposition == .concreteUnavailable, fact.receiptID == entry.receiptID, let action = operation.action {
                receiptUnavailable?(WalkthroughWithdrawal(action: action, receiptID: fact.receiptID,
                    githubID: entry.saved.githubID ?? fact.githubID, owner: operation.session.owner), operation.session)
            }
            guard acknowledged.currentTip.action == operation.action,
                  currentSelections[operation.selection] == acknowledged.currentTip else {
                retire(operation); operation.subscribers.removeAll(); return false
            }
            for id in Array(subscriptions.keys) where subscriptions[id]?.selected == operation.action { projectIdentity(id) }
            return true
        }
    }
    func reopenExisting() async throws {
        guard !closed, !recovering else { throw IntentFileStoreError.closed }
        try Task.checkCancellation()
        recovering = true; blocked = true
        let task = Task { try await self.performReopen() }
        recoveryTask = task
        defer { recovering = false; recoveryTask = nil }
        try await task.value
    }
    private func performReopen() async throws {
        #if DEBUG && targetEnvironment(simulator)
        offlineChildSetup?.task?.cancel()
        _ = await offlineChildSetup?.task?.result
        #endif
        for operation in operations.values { retire(operation) }
        for read in selectionReads.values { read.task.cancel() }
        for operation in checks.values { retireCheck(operation) }
        for command in creations.values { retireCreation(command) }
        let tasks = operations.values.compactMap(\.task) + selectionReads.values.map(\.task) + checks.values.compactMap(\.task) + creations.values.compactMap(\.task)
        for task in tasks { await task.value }
        let previous = store; store = nil
        try await previous?.close()
        await environment.beforeReopenStore()
        guard !closed else { throw IntentFileStoreError.closed }
        let reopened = try await WalkthroughActions.openExisting(at: location, clock: environment.wall, makeKey: environment.makeKey, beforeFileOperation: environment.beforeFileOperation)
        if closed { try await reopened.close(); throw IntentFileStoreError.closed }
        store = reopened
        // Confirm continuity before replaying any retained historical fact into the reopened store.
        for (selection, held) in currentSelections {
            guard let current = try await reopened.readSelection(scope: selection.scope, request: selection.request),
                  current.selection.storeID == held.storeID,
                  current.selection.creationRevision >= held.creationRevision,
                  current.selection.creationRevision != held.creationRevision || current.selection.action == held.action else {
                throw IntentFileStoreError.inconsistent
            }
            guard !closed else { throw IntentFileStoreError.closed }
        }
        for (action, entry) in memory {
            guard !entry.quarantined, let fact = entry.pending else { continue }
            let status: WalkthroughReceiptStatus
            do { status = try await reopened.recordReceipt(scope: action.scope, request: action.request, key: action.key, observation: fact) }
            catch {
                captureFailure(error, entry: entry)
                if entry.quarantined { continue }
                throw error
            }
            switch status {
            case .recorded(let acknowledgment):
                entry.saved = acknowledgment.captured; entry.snapshotSequence = acknowledgment.snapshotSequence
                observe(acknowledgment.captured.wallHighWater)
            case .staleObservation: break
            }
            entry.pending = nil
        }
        for operation in Array(checks.values) where operation.pending != nil {
            do { _ = try await captureAdvice(operation, store: reopened) }
            catch {
                if memory[operation.action]?.quarantined != true { throw error }
            }
            if operation.pending == nil || memory[operation.action]?.quarantined == true { checks.removeValue(forKey: operation.action.selection) }
        }
        guard !closed else { throw IntentFileStoreError.closed }
        for id in subscriptions.keys { subscriptions[id]?.requested = false; subscriptions[id]?.selectionReadPending = false }
        blocked = false // Explicit resume is still required; reopening never dispatches.
    }
    func close() async throws {
        if let closingTask { return try await closingTask.value }
        closed = true; blocked = true
        #if DEBUG && targetEnvironment(simulator)
        offlineChildSetup?.task?.cancel()
        #endif
        for operation in operations.values { retire(operation) }
        for read in selectionReads.values { read.task.cancel() }
        for operation in checks.values { retireCheck(operation) }
        for command in creations.values { retireCreation(command) }
        let pendingRecovery = recoveryTask
        let task = Task {
            #if DEBUG && targetEnvironment(simulator)
            _ = await self.offlineChildSetup?.task?.result
            #endif
            let recoveryResult = await pendingRecovery?.result
            let tasks = self.operations.values.compactMap(\.task) + self.selectionReads.values.map(\.task) + self.checks.values.compactMap(\.task) + self.creations.values.compactMap(\.task)
            for task in tasks { await task.value }
            let previous = self.store; self.store = nil
            try await previous?.close()
            if case .failure(let error) = recoveryResult, error as? IntentFileStoreError != .closed { throw error }
        }
        closingTask = task // Every caller joins physical cleanup, even a cancelled waiter.
        try await task.value
    }
    #if DEBUG && targetEnvironment(simulator)
    /// Fixed offline setup only. It records real advice and transaction acknowledgments, never execution demand.
    func prepareOfflineChild(route: WalkthroughRoute, source: WalkthroughCheckSource,
                             known: WalkthroughActionIdentity, isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard let store, let context = session, canRequest(route), offlineChildSetup == nil,
              operations[route.selection] == nil, selectionReads[route.selection] == nil, checks[route.selection] == nil,
              !subscriptions.values.contains(where: { routes[$0.routeID]?.route.selection == route.selection && ($0.requested || $0.resume != nil) }),
              source.identity.githubID == 43, known.request.version == 1, known.selection == route.selection else { throw CancellationError() }
        let (deadline, overflow) = environment.monotonic().addingReportingOverflow(180_000)
        guard !overflow else { throw CancellationError() }
        let setup = OfflineChildSetup(route); offlineChildSetup = setup
        let task = Task {
            defer {
                setup.watchdog?.cancel()
                if self.offlineChildSetup?.id == setup.id { self.offlineChildSetup = nil }
                // Retirement never kicks, attaches, wakes or carries a deferred demand.
            }
            let check: @MainActor @Sendable () throws -> Void = {
                try Task.checkCancellation()
                guard self.offlineChildSetup?.id == setup.id, !self.closed, !self.blocked, !self.recovering,
                      self.environment.monotonic() < deadline, self.store === store,
                      self.session?.epoch == context.epoch, self.session?.sessionID == context.sessionID,
                      self.session?.scope == context.scope, self.session?.eligible == true, context.isCurrent(),
                      self.routes[route.id]?.route.generation == route.generation,
                      self.currentSelections[route.selection]?.action == known, source.isCurrent(), isCurrent() else { throw CancellationError() }
            }
            try check()
            guard let selected = try await store.readSelection(scope: known.scope, request: known.request),
                  selected.selection.action == known, selected.saved.state == .failed, selected.saved.githubID == 42 else { throw CancellationError() }
            try check()
            let authentication = APIAuthentication(trustedOrigin: context.endpoint.originURL, allowHTTPForLoopback: true) {
                try await check(); let token = try await context.token(); try await check(); return token
            }
            let api = APIClient(protectedEndpoint: context.endpoint, session: self.environment.urlSession, authentication: authentication,
                beforeProtectedDispatch: { try await check() }, adviceMonotonic: self.environment.monotonic)
            let fresh = try await api.preview(RepoAddress("cli/cli"))
            try check()
            let identity = try WalkthroughSourceIdentity(adviceSource: fresh, request: known.request)
            guard identity == source.identity else { throw CancellationError() }
            let fact = try await api.successorAdvice(WalkthroughAdviceRequest(saved: selected.saved, source: identity))
            // Complete verified history survives cancellation; successor creation does not.
            let acknowledged = try await store.recordAdvice(fact)
            try check()
            guard acknowledged.currentTip == selected.selection else { throw CancellationError() }
            let child = try await store.prepareSuccessor(acknowledged)
            try check()
            guard case .newlyPrepared = child.kind else { throw CancellationError() }
        }
        setup.task = task
        setup.watchdog = Task { do { try await self.environment.sleep(180_000); if !Task.isCancelled { task.cancel() } } catch {} }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    #endif
}
