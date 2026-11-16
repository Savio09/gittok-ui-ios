import Foundation
import XCTest
import Observation
@testable import GitTokCore

private struct WithdrawalSourceAPI: RepositoryAPI {
    let source: RepoPreview
    func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
    func preview(_ address: RepoAddress) async throws -> RepoPreview { source }
}

extension WalkthroughCoordinatorTests {
    func testPaidWithdrawalConcreteUnavailableRestoresExactIndependentSource() async throws {
        try await checkPaidWithdrawal(terminal: true)
    }

    func testPaidWithdrawalTransientUnavailableRetainsAcceptedPresentation() async throws {
        try await checkPaidWithdrawal(terminal: false)
    }

    private func checkPaidWithdrawal(terminal: Bool) async throws {
        let requests = CoordinatorBox<[URLRequest]>([]), keys = CoordinatorBox(0)
        let ready = Data(#"{"id":"receipt","state":"ready","github_id":42,"preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted walkthrough","github_url":"https://github.com/o/r","github_id":42}}"#.utf8)
        let unavailable = Data((terminal
            ? #"{"id":"receipt","state":"unavailable","github_id":42,"reason_code":"source_unavailable","unavailability_kind":"terminal"}"#
            : #"{"id":"receipt","state":"unavailable","github_id":42,"reason_code":"visibility_unverified","unavailability_kind":"transient"}"#).utf8)
        let url = CoordinatorHTTP.register { request in
            requests.change { $0.append(request) }
            return request.httpMethod == "POST" ? ready : unavailable
        }
        let location = try location(), context = try session(url), route = route(context)
        let independentSource = try source(), sourceBytes = try IntentEncoding.encode(independentSource)
        var env = environment()
        let originalKey = key
        env.makeKey = { keys.change { $0 += 1 }; return originalKey }
        let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
        do {
            coordinator.installSession(context)
            coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
            let detail = DetailStore(api: WithdrawalSourceAPI(source: independentSource), coordinator: coordinator, routeID: route.id)
            await detail.load(try RepoAddress("o/r"))
            try await waitForPaidWithdrawal { detail.preview?.isWalkthrough == true }
            let acceptedBytes = try IntentEncoding.encode(XCTUnwrap(detail.preview))
            XCTAssertEqual(try snapshot(location).records.first?.state, .ready)

            detail.resumeWalkthrough()
            try await waitForPaidWithdrawal {
                requests.read().count == 2 && (detail.preparationPaused || detail.preview?.isWalkthrough == false)
            }
            let saved = try XCTUnwrap(snapshot(location).records.first)
            XCTAssertEqual(saved.receiptID, "receipt")
            XCTAssertEqual(saved.githubID, 42)
            XCTAssertEqual(saved.key, originalKey.rawValue)
            XCTAssertEqual(saved.state, terminal ? .unavailable : .ready)
            XCTAssertEqual(requests.read().map(\.httpMethod), ["POST", "GET"])
            XCTAssertEqual(requests.read().first?.value(forHTTPHeaderField: "Idempotency-Key"), originalKey.rawValue)
            XCTAssertNil(requests.read().last?.value(forHTTPHeaderField: "Idempotency-Key"))
            XCTAssertEqual(keys.read(), 1, "Observing unavailability must never allocate another paid intent")

            // A historical terminal receipt invalidates its paid artifact, not independently acquired source.
            // Transient visibility uncertainty supplies no concrete withdrawal authority.
            XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(detail.preview)), terminal ? sourceBytes : acceptedBytes,
                           terminal ? "Concrete receipt unavailability must replace paid content with the exact independent source" : "Transient unavailability must retain the accepted presentation")
            detail.cancel()
            XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(detail.preview)), sourceBytes,
                           "Ordinary suspension must retain the same independent source in both cases")
            try await coordinator.close()
        } catch {
            try? await coordinator.close()
            throw error
        }
    }

    private func waitForPaidWithdrawal(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Paid walkthrough observation did not complete within five seconds")
    }
}


extension WalkthroughCoordinatorTests {
    func testPaidWithdrawalRetainsAcceptedSourceIdentityWhenReceiptOmitsIt() async throws {
        for previewID in [true, false] {
            for incoming in [UInt64(43), UInt64(42), nil] {
                let finished = CoordinatorBox(false)
                let readyID = previewID ? ",\"github_id\":42" : ""
                let ready = Data((#"{"id":"receipt","state":"ready","preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted walkthrough","github_url":"https://github.com/o/r""# + readyID + "}}").utf8)
                let nextID = incoming.map { ",\"github_id\":\($0)" } ?? ""
                let ending = Data((#"{"id":"receipt","state":"unavailable","reason_code":"source_unavailable","unavailability_kind":"terminal""# + nextID + "}").utf8)
                let url = CoordinatorHTTP.register { request in request.httpMethod == "POST" ? ready : ending }
                var env = environment(); env.afterReceiptCompletion = { finished.change { $0 = true } }
                let location = try location(), context = try session(url), route = route(context)
                let coordinator = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: env)
                coordinator.installSession(context); coordinator.registerRoute(route, firstOpen: WalkthroughFirstOpenCommand(route: route))
                let source = try source(), detail = DetailStore(api: WithdrawalSourceAPI(source: source), coordinator: coordinator, routeID: route.id)
                await detail.load(try RepoAddress("o/r")); try await waitForPaidWithdrawal { detail.preview?.isWalkthrough == true }
                XCTAssertNil(try snapshot(location).records.first?.githubID)
                let token = detail.walkthroughPresentationToken; XCTAssertNotNil(token)
                finished.change { $0 = false }; detail.resumeWalkthrough()
                try await waitForPaidWithdrawal { finished.read() && (detail.walkthroughIdentityMismatch || detail.preparationPaused) }
                if incoming == 43 {
                    XCTAssertTrue(detail.walkthroughIdentityMismatch, "The existing mismatch projection remains independent")
                    XCTAssertNil(detail.withdrawnWalkthroughPresentationToken, "Learning conflicting metadata cannot withdraw an accepted source42 binding")
                } else {
                    XCTAssertEqual(detail.withdrawnWalkthroughPresentationToken, token)
                    XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(detail.preview)), try IntentEncoding.encode(source))
                }
                try await coordinator.close()
            }
        }
    }

    func testPaidWithdrawalOwnerReconcilesUnmountedSavedAndPublicationCause() async throws {
        for savedIsNewerSource in [false, true] {
            let terminal = CoordinatorBox(false), calls = CoordinatorBox(0)
            let ready = Data(#"{"id":"receipt","state":"ready","github_id":42,"preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted walkthrough","github_url":"https://github.com/o/r","github_id":42}}"#.utf8)
            let unavailable = Data(#"{"id":"receipt","state":"unavailable","github_id":42,"reason_code":"source_unavailable","unavailability_kind":"terminal"}"#.utf8)
            let url = CoordinatorHTTP.register { _ in calls.change { $0 += 1 }; return terminal.read() ? unavailable : ready }
            let context = try session(url), location = try location()
            let owner = WalkthroughOwner(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: location, environment: environment())
            let suite = "paid-withdrawal-" + UUID().uuidString
            // Use one explicit suite for the immediate reload check and its cleanup.
            let storage = UserDefaults(suiteName: suite)!
            defer { storage.removePersistentDomain(forName: suite) }
            let preferences = DiscoveryPreferences(defaults: storage, owner: context.owner)
            let replaced = DiscoveryPreferences(defaults: storage, owner: context.owner)
            owner.registerPreferences(replaced, owner: context.owner)
            owner.registerPreferences(preferences, owner: context.owner)
            owner.unregisterPreferences(replaced) // Must not clear the replacement dependency.
            try owner.installSession(.init(owner: context.owner, sessionID: context.sessionID, browsingBaseURL: url,
                isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
            let source = try source(), routeA = owner.openProject(try RepoAddress("o/r")), routeB = owner.openProject(try RepoAddress("o/r"))
            let a = owner.makeDetailStore(api: WithdrawalSourceAPI(source: source), route: routeA)
            let b = owner.makeDetailStore(api: WithdrawalSourceAPI(source: source), route: routeB)
            a.setWalkthroughActive(true); b.setWalkthroughActive(true)
            await a.load(routeA.address); await b.load(routeB.address)
            try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
            try await waitForPaidWithdrawal { a.preview?.isWalkthrough == true && b.preview?.isWalkthrough == true }
            let paid = try XCTUnwrap(a.preview), token = b.walkthroughPresentationToken
            b.setWalkthroughActive(false) // Retained model, no mounted DetailView or subscription.
            let newer = try Wire.decoder().decode(RepoPreview.self, from: Data(#"{"id":"o/r","owner":"o","name":"r","slug":"o/r","kind":"other","description":"New independently valid source","github_url":"https://github.com/o/r","github_id":42}"#.utf8))
            preferences.toggleSaved(savedIsNewerSource ? newer : paid)
            let before = try IntentEncoding.encode(preferences.saved)
            terminal.change { $0 = true }; a.resumeWalkthrough()
            try await waitForPaidWithdrawal { b.withdrawnWalkthroughPresentationToken == token }
            XCTAssertNotNil(token)
            let expected = try IntentEncoding.encode(savedIsNewerSource ? [newer] : [source])
            XCTAssertEqual(try IntentEncoding.encode(preferences.saved), expected)
            XCTAssertEqual(try IntentEncoding.encode(DiscoveryPreferences(defaults: storage, owner: context.owner).saved), expected)
            // These are the actual generic save consumers, invoked after exact reconciliation.
            a.updateSavedPreview(in: preferences, publication: a.publication)
            b.updateSavedPreview(in: preferences, publication: b.publication)
            b.cancel(); b.updateSavedPreview(in: preferences, publication: b.publication)
            XCTAssertEqual(try IntentEncoding.encode(preferences.saved), expected, "Generic callbacks must not overwrite newer Saved with withdrawal fallback")
            if savedIsNewerSource { XCTAssertEqual(expected, before) }
            let previous = b.publication
            await b.load(routeB.address) // Same bytes/page IDs, but a genuine new source publication.
            XCTAssertNotEqual(b.publication, previous)
            b.updateSavedPreview(in: preferences, publication: b.publication)
            XCTAssertEqual(try IntentEncoding.encode(preferences.saved), try IntentEncoding.encode([source]))
            let count = calls.read(); XCTAssertLessThanOrEqual(count, 3)
            XCTAssertEqual(try snapshot(location).records.count, 1)
            try await owner.close()
        }
    }
}

extension WalkthroughCoordinatorTests {
    func testPaidWithdrawalPreferencesMustBeRegisteredBeforeConsumerAttachment() async throws {
        let calls = CoordinatorBox(0)
        let url = CoordinatorHTTP.register { _ in calls.change { $0 += 1 }; return Data(#"{"id":"receipt","state":"failed","github_id":42}"#.utf8) }
        let context = try session(url), location = try location()
        let owner = WalkthroughOwner(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: location, environment: environment())
        try owner.installSession(.init(owner: context.owner, sessionID: context.sessionID, browsingBaseURL: url,
            isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
        let route = owner.openProject(try RepoAddress("o/r")), source = try source()
        let detail = owner.makeDetailStore(api: WithdrawalSourceAPI(source: source), route: route)
        detail.setWalkthroughActive(true); await detail.load(route.address)
        try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        XCTAssertEqual(calls.read(), 0)
        let suite = "registration-" + UUID().uuidString
        let storage = UserDefaults(suiteName: suite)!
        defer { storage.removePersistentDomain(forName: suite) }
        let wrong = DiscoveryPreferences(defaults: storage, owner: .guest)
        owner.registerPreferences(wrong, owner: context.owner)
        XCTAssertEqual(calls.read(), 0)
        let right = DiscoveryPreferences(defaults: storage, owner: context.owner)
        owner.registerPreferences(right, owner: context.owner)
        try await waitForPaidWithdrawal { detail.preparationPaused }
        XCTAssertEqual(calls.read(), 1)
        owner.registerPreferences(right, owner: context.owner)
        XCTAssertEqual(calls.read(), 1, "Same binding cannot resume a paused receipt")
        try await owner.close()
    }
}


extension WalkthroughCoordinatorTests {
    func testPaidWithdrawalRechecksSessionBetweenOwnerRecipients() async throws {
        let terminal = CoordinatorBox(false), changes = CoordinatorBox(0)
        let ready = Data(#"{"id":"receipt","state":"ready","github_id":42,"preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted","github_url":"https://github.com/o/r","github_id":42}}"#.utf8)
        let unavailable = Data(#"{"id":"receipt","state":"unavailable","github_id":42,"unavailability_kind":"terminal"}"#.utf8)
        let url = CoordinatorHTTP.register { _ in terminal.read() ? unavailable : ready }
        let context = try session(url)
        let owner = ownerWithPreferences(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: try location(), environment: environment())
        try owner.installSession(.init(owner: context.owner, sessionID: context.sessionID, browsingBaseURL: url,
            isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
        let address = try RepoAddress("o/r"), source = try source()
        let a = owner.makeDetailStore(api: WithdrawalSourceAPI(source: source), route: owner.openProject(address))
        let b = owner.makeDetailStore(api: WithdrawalSourceAPI(source: source), route: owner.openProject(address))
        a.setWalkthroughActive(true); b.setWalkthroughActive(true)
        await a.load(address); await b.load(address)
        try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        try await waitForPaidWithdrawal { a.walkthroughPresentationToken != nil && b.walkthroughPresentationToken != nil }
        for detail in [a, b] {
            withObservationTracking { _ = detail.withdrawnWalkthroughPresentationToken } onChange: {
                MainActor.assumeIsolated { changes.change { $0 += 1 }; owner.invalidateEligibility() }
            }
        }
        terminal.change { $0 = true }; a.resumeWalkthrough()
        try await waitForPaidWithdrawal { changes.read() > 0 }
        XCTAssertEqual(changes.read(), 1, "The first recipient's synchronous session revocation must fence the other recipient")
        XCTAssertEqual([a, b].filter { $0.withdrawnWalkthroughPresentationToken != nil }.count, 1)
        XCTAssertFalse(a.preview?.isWalkthrough == true); XCTAssertFalse(b.preview?.isWalkthrough == true)
        try await owner.close()
    }
}


extension WalkthroughCoordinatorTests {
    func testPaidWithdrawalConflictingLearnedIdentityCannotMutateSaved() async throws {
        let terminal = CoordinatorBox(false), calls = CoordinatorBox(0)
        let ready = Data(#"{"id":"receipt","state":"ready","preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted without wire numeric identity","github_url":"https://github.com/o/r"}}"#.utf8)
        let unavailable = Data(#"{"id":"receipt","state":"unavailable","github_id":43,"unavailability_kind":"terminal"}"#.utf8)
        let url = CoordinatorHTTP.register { _ in calls.change { $0 += 1 }; return terminal.read() ? unavailable : ready }
        let context = try session(url), location = try location()
        let owner = WalkthroughOwner(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: location, environment: environment())
        let suite = "conflicting-withdrawal-" + UUID().uuidString
        let storage = UserDefaults(suiteName: suite)!
        defer { storage.removePersistentDomain(forName: suite) }
        let preferences = DiscoveryPreferences(defaults: storage, owner: context.owner)
        owner.registerPreferences(preferences, owner: context.owner)
        try owner.installSession(.init(owner: context.owner, sessionID: context.sessionID, browsingBaseURL: url,
            isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
        let source = try source(), route = owner.openProject(try RepoAddress("o/r"))
        let detail = owner.makeDetailStore(api: WithdrawalSourceAPI(source: source), route: route)
        detail.setWalkthroughActive(true); await detail.load(route.address)
        try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
        try await waitForPaidWithdrawal { detail.preview?.isWalkthrough == true }
        XCTAssertNil(try snapshot(location).records.first?.githubID)
        preferences.toggleSaved(try XCTUnwrap(detail.preview))
        let paidSaved = try IntentEncoding.encode(preferences.saved)
        terminal.change { $0 = true }; detail.resumeWalkthrough()
        try await waitForPaidWithdrawal { detail.walkthroughIdentityMismatch }
        XCTAssertEqual(try IntentEncoding.encode(XCTUnwrap(detail.preview)), try IntentEncoding.encode(source),
                       "Existing identity-mismatch fallback is distinct from authorized withdrawal")
        XCTAssertNil(detail.withdrawnWalkthroughPresentationToken)
        detail.updateSavedPreview(in: preferences, publication: detail.publication)
        XCTAssertEqual(try IntentEncoding.encode(preferences.saved), paidSaved,
                       "Conflicting learned receipt ID43 cannot reconcile a presentation accepted against source42")
        XCTAssertEqual(try IntentEncoding.encode(DiscoveryPreferences(defaults: storage, owner: context.owner).saved), paidSaved)
        XCTAssertEqual(calls.read(), 2)
        try await owner.close()
    }
}


private struct ReviewSourceAPI: RepositoryAPI {
 let source: CoordinatorBox<RepoPreview>
 func feed(cursor: String?) async throws -> Feed { Feed(items: [], nextCursor: nil) }
 func preview(_ address: RepoAddress) async throws -> RepoPreview { source.read() }
}
extension WalkthroughCoordinatorTests {
 func testReviewWithdrawalMismatchThenCancelCannotRelabelFallback() async throws {
  let terminal = CoordinatorBox(false)
  let ready = Data(#"{"id":"receipt","state":"ready","github_id":42,"preview":{"presentation":"walkthrough","id":"story","owner":"o","name":"r","slug":"o/r","kind":"library","description":"Accepted","github_url":"https://github.com/o/r","github_id":42}}"#.utf8)
  let ending = Data(#"{"id":"receipt","state":"unavailable","github_id":42,"unavailability_kind":"terminal"}"#.utf8)
  let url = CoordinatorHTTP.register { _ in terminal.read() ? ending : ready }
  let context = try session(url), location = try location()
  let owner = WalkthroughOwner(configuration: try .init(configuredBaseURL: url, deployment: "d", realm: "r"), location: location, environment: environment())
  let suite = "review-withdrawal-" + UUID().uuidString, storage: UserDefaults
  storage = UserDefaults(suiteName: suite)!
  defer { storage.removePersistentDomain(forName: suite) }
  let preferences = DiscoveryPreferences(defaults: storage, owner: context.owner)
  owner.registerPreferences(preferences, owner: context.owner)
  try owner.installSession(.init(owner: context.owner, sessionID: context.sessionID, browsingBaseURL: url, isActive: true, eligible: true, token: { "fixture.token" }, isCurrent: { true }))
  let address = try RepoAddress("o/r"), sourceA = CoordinatorBox(try source()), sourceB = CoordinatorBox(try source())
  let a = owner.makeDetailStore(api: ReviewSourceAPI(source: sourceA), route: owner.openProject(address))
  let b = owner.makeDetailStore(api: ReviewSourceAPI(source: sourceB), route: owner.openProject(address))
  a.setWalkthroughActive(true); b.setWalkthroughActive(true)
  await a.load(address); await b.load(address)
  try await owner.start(.firstUseInspection); try await owner.initializeNewStore()
  for _ in 0..<500 { if a.walkthroughPresentationToken != nil && b.walkthroughPresentationToken != nil { break }; try await Task.sleep(for: .milliseconds(10)) }
  let token = try XCTUnwrap(b.walkthroughPresentationToken)
  func source43(_ description: String) throws -> RepoPreview {
   try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"o/r\",\"owner\":\"o\",\"name\":\"r\",\"slug\":\"o/r\",\"kind\":\"other\",\"description\":\"\(description)\",\"github_url\":\"https://github.com/o/r\",\"github_id\":43}".utf8))
  }
  sourceB.change { $0 = try! source43("Older source43 retained by detail") }
  await b.load(address)
  XCTAssertTrue(b.walkthroughIdentityMismatch)
  let newer = try source43("Newer source43 saved by another detail")
  preferences.toggleSaved(newer)
  let expected = try IntentEncoding.encode([newer])
  terminal.change { $0 = true }; a.resumeWalkthrough()
  for _ in 0..<500 { if b.withdrawnWalkthroughPresentationToken == token { break }; try await Task.sleep(for: .milliseconds(10)) }
  XCTAssertEqual(b.withdrawnWalkthroughPresentationToken, token)
  XCTAssertEqual(b.publication.cause, .withdrawal)
  b.updateSavedPreview(in: preferences, publication: b.publication)
  XCTAssertEqual(try IntentEncoding.encode(preferences.saved), expected, "Withdrawal callback must preserve newer Saved")
  b.cancel()
  XCTAssertEqual(b.publication.cause, .withdrawal, "No-op suspension must preserve withdrawal cause")
  b.updateSavedPreview(in: preferences, publication: b.publication)
  XCTAssertEqual(try IntentEncoding.encode(preferences.saved), expected, "Cancel must not overwrite newer Saved through generic callback")
  XCTAssertEqual(try IntentEncoding.encode(DiscoveryPreferences(defaults: storage, owner: context.owner).saved), expected)
  let withdrawnPublication = b.publication
  await b.load(address) // Identical source bytes, newly acquired while the numeric mismatch remains.
  XCTAssertTrue(b.walkthroughIdentityMismatch)
  XCTAssertNotEqual(b.publication, withdrawnPublication)
  XCTAssertEqual(b.publication.cause, .source)
  b.updateSavedPreview(in: preferences, publication: b.publication)
  XCTAssertEqual(try IntentEncoding.encode(preferences.saved), try IntentEncoding.encode([sourceB.read()]))
  try await owner.close()
 }
}
