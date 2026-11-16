import Foundation

/// Bounded receipt observations per explicitly requested run. Owns workers through capture and physical retirement.
@MainActor final class WalkthroughCoordinator {
    private struct RouteEntry { let route: WalkthroughRoute; var command: WalkthroughFirstOpenCommand? }
    private struct Subscription {
        let routeID: UUID
        var source: WalkthroughSourceIdentity?
        var requested = false
        var selected: WalkthroughActionIdentity?
        var identityMismatch = false
        let receive: @MainActor (WalkthroughUpdate) -> Void
    }
    var receiptUnavailable: (@MainActor (WalkthroughWithdrawal, WalkthroughResolverSession) -> Void)?
    var selectionAcknowledged: (@MainActor (WalkthroughSelection) -> Void)?
    private let location: IntentStoreLocation
    private let environment: WalkthroughResolverEnvironment
    private var store: WalkthroughActions?
    private var session: WalkthroughResolverSession?
    private var routes: [UUID: RouteEntry] = [:]
    private var subscriptions: [UUID: Subscription] = [:]
    private var operations: [WalkthroughSelection: WalkthroughOperation] = [:]
    private var memory: [WalkthroughActionIdentity: WalkthroughActionMemory] = [:]
    private var highWater: Int64 = .min
    private var blocked = false
    private var closed = false
    private var recovering = false
    private var recoveryTask: Task<Void, Error>?
    private var closingTask: Task<Void, Error>?

    private init(location: IntentStoreLocation, environment: WalkthroughResolverEnvironment, store: WalkthroughActions) {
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
        for operation in operations.values { retire(operation) }
        for id in subscriptions.keys { subscriptions[id]?.requested = false }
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
    private func canRequest(_ route: WalkthroughRoute) -> Bool {
        !closed && !blocked && !recovering && session?.eligible == true && session?.scope == route.scope && session?.isCurrent() == true
    }
    func subscribe(routeID: UUID, source: RepoPreview?, receive: @escaping @MainActor (WalkthroughUpdate) -> Void) -> UUID {
        let id = UUID()
        guard !closed, let route = routes[routeID]?.route else { receive(.sourceOnly); return id }
        let identity = source.flatMap { try? WalkthroughSourceIdentity($0, request: route.request) }
        subscriptions[id] = Subscription(routeID: routeID, source: identity, requested: canRequest(route), receive: receive)
        // An existing worker may be physically held after acknowledging the
        // exact current action. A new consumer can use that local fact now.
        if let operation = operations[route.selection], let action = operation.action,
           session?.epoch == operation.session.epoch, session?.scope == operation.selection.scope,
           session?.sessionID == operation.session.sessionID, operation.session.isCurrent(), canRequest(route) {
            subscriptions[id]?.selected = action
            projectIdentity(id)
        }
        kick(route.selection)
        return id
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
    /// Local facts only: no action lookup, observation demand, or transport.
    @discardableResult private func projectIdentity(_ id: UUID) -> Bool {
        guard let sub = subscriptions[id], let route = routes[sub.routeID]?.route,
              canRequest(route), let observedSession = session, let source = sub.source, let selected = sub.selected,
              selected.selection == route.selection, let entry = memory[selected] else { return false }
        let mismatch = source.relationship(to: entry.saved.githubID) == .mismatch
        let wasMismatch = sub.identityMismatch
        subscriptions[id]?.identityMismatch = mismatch
        if mismatch || wasMismatch { subscriptions[id]?.requested = false }
        sub.receive(.selected(WalkthroughSelectedIdentity(action: selected, githubID: entry.saved.githubID)))
        // The first callback may revoke the route/session or change this source.
        guard let current = subscriptions[id], current.source == source, current.selected == selected,
              routes[current.routeID]?.route.generation == route.generation,
              session?.epoch == observedSession.epoch, session?.sessionID == observedSession.sessionID,
              canRequest(route) else { return mismatch }
        if mismatch { if !wasMismatch { current.receive(.identityMismatch) } }
        else if wasMismatch { current.receive(.paused("Source preview changed. Resume to check the saved walkthrough.")) }
        return mismatch
    }
    func unsubscribe(_ id: UUID) {
        guard let sub = subscriptions.removeValue(forKey: id), let route = routes[sub.routeID]?.route,
              let operation = operations[route.selection], participants(operation).isEmpty else { return }
        retire(operation)
    }
    func dismissRoute(_ id: UUID) {
        for token in subscriptions.filter({ $0.value.routeID == id }).keys { unsubscribe(token) }
        routes.removeValue(forKey: id)
    }
    private func participants(_ operation: WalkthroughOperation) -> [UUID] {
        subscriptions.compactMap { id, sub in
            guard operation.subscribers.contains(id), let route = routes[sub.routeID]?.route,
                  route.selection == operation.selection, sub.source == operation.source else { return nil }
            return id
        }
    }
    private func kick(_ selection: WalkthroughSelection) {
        guard !closed, !blocked, !recovering, let session, session.eligible, session.scope == selection.scope, session.isCurrent() else { return }
        let eligible = subscriptions.filter { _, sub in routes[sub.routeID]?.route.selection == selection && sub.source != nil && !sub.identityMismatch }
        guard let first = eligible.first(where: { $0.value.requested }), let source = first.value.source else { return }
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
        let operation = WalkthroughOperation(selection: selection, session: session, source: source, commands: commands, deadline: deadline)
        operation.subscribers = Set(eligible.filter { $0.value.source == source }.keys)
        operations[selection] = operation // Reserve before actor hopping, including admission.
        for id in participants(operation) { subscriptions[id]?.requested = false }
        operation.task = Task { await self.run(operation) }
        armWatchdog(operation, deadline: operation.deadline)
        Task {
            await operation.task?.value // Actual worker completion includes receipt capture.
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
        operation.retiring = true; operation.task?.cancel()
    }
    private func check(_ operation: WalkthroughOperation) throws {
        try Task.checkCancellation()
        guard operation.session.isCurrent() else { retire(operation); throw CancellationError() }
        guard !closed, !blocked, !recovering, !operation.retiring, session?.epoch == operation.session.epoch,
              session?.scope == operation.selection.scope, session?.sessionID == operation.session.sessionID,
              session?.eligible == true, !participants(operation).isEmpty,
              environment.monotonic() < operation.deadline else { throw CancellationError() }
        if let action = operation.action, let entry = memory[action] {
            guard !entry.quarantined, entry.pending == nil, operation.source.matches(entry.saved) else { throw WalkthroughReceiptWireFailure.binding }
            if operation.posting {
                let now = try environment.wall()
                guard now >= highWater, now < entry.saved.replayUntil, environment.monotonic() < entry.replayCeiling else { throw CancellationError() }
            }
        }
    }
    private func observe(_ watermark: Int64) {
        highWater = max(highWater, watermark)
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
    private func remember(_ saved: StoredWalkthroughIntent, operation: WalkthroughOperation) throws -> WalkthroughActionMemory {
        observe(saved.wallHighWater)
        let action = WalkthroughActionIdentity(selection: WalkthroughSelection(scope: saved.scope, request: saved.request), key: saved.key)
        let remaining = saved.replayUntil.subtractingReportingOverflow(max(saved.wallHighWater, try environment.wall()))
        // Charge selection/admission wait against the first conservative replay ceiling too.
        let started = operation.deadline - 180_000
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
        operation.action = action
        // A late acknowledged selection can explain a changed source locally;
        // it cannot make a retiring worker publish ready/pending content.
        for id in Array(subscriptions.keys) {
            // Any earlier recipient can synchronously replace the session.
            guard session?.epoch == operation.session.epoch, session?.scope == operation.selection.scope,
                  session?.sessionID == operation.session.sessionID, operation.session.isCurrent() else { break }
            guard let sub = subscriptions[id], let route = routes[sub.routeID]?.route,
                  route.selection == operation.selection, canRequest(route) else { continue }
            subscriptions[id]?.selected = action
            projectIdentity(id)
        }
        return memory[action]!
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
    private func blockStorage() {
        blocked = true
        for operation in operations.values { retire(operation) }
    }
    private func storageFailure(_ error: Error) {
        if error is CancellationError || error is WalkthroughSubmissionError || error is WalkthroughReceiptError || isIntentRefusal(error) { return }
        blockStorage()
    }
    private func captureFailure(_ error: Error, entry: WalkthroughActionMemory) {
        if error is WalkthroughReceiptError {
            entry.pending = nil // Conclusively invalid metadata is not retryable I/O evidence.
        } else if !isIntentRefusal(error) {
            // Capture ignores caller cancellation: any unexpected failure remains uncertain.
            blockStorage(); return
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
            var saved: StoredWalkthroughIntent?
            do {
                saved = try await store.readCurrent(scope: selection.scope, request: selection.request)
                if saved == nil {
                    try check(operation)
                    guard operation.commands.contains(where: { routes[$0.route.id]?.command?.id == $0.id }) else {
                        emit(.sourceOnly, operation: operation); return
                    }
                    guard memory.count < IntentSnapshotCodec.maximumRecords else { throw WalkthroughIntentError.capacity }
                    saved = try await store.prepare(scope: selection.scope, request: selection.request)
                }
            } catch { storageFailure(error); throw error }
            if saved!.request.version == 1 {
                consume(operation) // A completed v1 admission remains acknowledged even after cancellation.
                selectionAcknowledged?(selection)
            }
            let entry = try remember(saved!, operation: operation)
            try check(operation)
            // Representation-only increment: no v2 submission or observation until the
            // exact-action consent and versioned wire consumer are implemented together.
            guard entry.saved.request.version == 1 else {
                emit(.paused("This saved action requires a newer walkthrough consumer."), operation: operation); return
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
            var response: WalkthroughReceiptResponse
            if let expectedReceipt {
                getAttempts += 1 // Charge before APIClient can acquire a token, including failed attempts.
                response = try await api.walkthrough(expectedReceipt)
            } else { response = try await api.startWalkthrough(entry.saved.request, actionKey: entry.saved.key) }
            while true {
                guard try await capture(response, store: store, operation: operation, entry: entry) else { return }
                try check(operation)
                if entry.saved.state == .ready, response.observation?.disposition == .ready {
                    let preview = try response.validatePresentationBinding(.init(savedReceiptID: entry.receiptID, savedGitHubID: entry.saved.githubID,
                        currentSourceSlug: operation.source.slug, currentSourceGitHubID: operation.source.githubID))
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
                    receiptUnavailable?(withdrawal, operation.session)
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
                getAttempts += 1
                response = try await api.walkthrough(id)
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
            _ = try remember(acknowledged, operation: operation)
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
        for operation in operations.values { retire(operation) }
        let tasks = operations.values.compactMap(\.task)
        for task in tasks { await task.value }
        let previous = store; store = nil
        try await previous?.close()
        await environment.beforeReopenStore()
        guard !closed else { throw IntentFileStoreError.closed }
        let reopened = try await WalkthroughActions.openExisting(at: location, clock: environment.wall, makeKey: environment.makeKey, beforeFileOperation: environment.beforeFileOperation)
        if closed { try await reopened.close(); throw IntentFileStoreError.closed }
        store = reopened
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
            case .recorded(let saved): entry.saved = saved; observe(saved.wallHighWater)
            case .staleObservation: break
            }
            entry.pending = nil
        }
        guard !closed else { throw IntentFileStoreError.closed }
        for id in subscriptions.keys { subscriptions[id]?.requested = false }
        blocked = false // Explicit resume is still required; reopening never dispatches.
    }
    func close() async throws {
        if let closingTask { return try await closingTask.value }
        closed = true; blocked = true
        for operation in operations.values { retire(operation) }
        let pendingRecovery = recoveryTask
        let task = Task {
            let recoveryResult = await pendingRecovery?.result
            let tasks = self.operations.values.compactMap(\.task)
            for task in tasks { await task.value }
            let previous = self.store; self.store = nil
            try await previous?.close()
            if case .failure(let error) = recoveryResult, error as? IntentFileStoreError != .closed { throw error }
        }
        closingTask = task // Every caller joins physical cleanup, even a cancelled waiter.
        try await task.value
    }
}
