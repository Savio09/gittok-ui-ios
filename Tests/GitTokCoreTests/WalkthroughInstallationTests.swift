import Foundation
import XCTest
@testable import GitTokCore

extension WalkthroughCoordinatorTests {
    func testInstallationClaimConcurrentStartsJoinInitialization() async throws {
        let reached = expectation(description: "initialization held"), release = DispatchSemaphore(value: 0)
        var env = environment(); env.beforeFileOperation = { step in
            if step == .finalValidation { reached.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 5), .success) }
        }
        let config = try WalkthroughOwner.Configuration(configuredBaseURL: URL(string: "https://configured.test")!, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: try location(), environment: env)
        let finished = CoordinatorBox(0), claims = CoordinatorBox(0)
        let first = Task { try await owner.startForInstallation(claimFirstUse: { claims.change { $0 += 1 }; return true }); finished.change { $0 += 1 } }
        await fulfillment(of: [reached], timeout: 5)
        let second = Task { try await owner.startForInstallation(claimFirstUse: { XCTFail("claimed twice"); return false }); finished.change { $0 += 1 } }
        await Task.yield()
        XCTAssertEqual(finished.read(), 0)
        release.signal()
        try await first.value; try await second.value
        XCTAssertEqual(finished.read(), 2); XCTAssertEqual(claims.read(), 1)
        XCTAssertEqual(owner.status, .ready)
        try await owner.close()
    }
    func testInstallationClaimTemporaryFailureCanRecoverFreshInstallAndClosedOwnerCannotClaim() async throws {
        let config = try WalkthroughOwner.Configuration(configuredBaseURL: URL(string: "https://configured.test")!, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: try location(), environment: environment())
        let claims = CoordinatorBox(0)
        do {
            try await owner.startForInstallation(claimFirstUse: {
                claims.change { $0 += 1 }
                if claims.read() == 1 { throw WalkthroughOwner.Failure.unavailable }
                return true
            }); XCTFail("failed claim accepted")
        } catch { }
        try await owner.reopenExistingStore()
        XCTAssertEqual(owner.status, .ready)
        XCTAssertEqual(claims.read(), 2)
        try await owner.startForInstallation(claimFirstUse: { XCTFail("ready owner claimed again"); return false })
        try await owner.close()
        do { try await owner.startForInstallation(claimFirstUse: { XCTFail("closed owner claimed"); return true }); XCTFail("closed startup succeeded") } catch { }
    }
    func testInstallationClaimFailureCannotBeBypassedByStorageRetry() async throws {
        let location = try location()
        let established = try await WalkthroughCoordinator.initializeEmpty(at: location, environment: environment())
        try await established.close()
        let config = try WalkthroughOwner.Configuration(configuredBaseURL: URL(string: "https://configured.test")!, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        let claims = CoordinatorBox(0)
        do {
            try await owner.startForInstallation(claimFirstUse: { claims.change { $0 += 1 }; throw WalkthroughOwner.Failure.unavailable })
            XCTFail("claim failure accepted")
        } catch { }
        do { try await owner.reopenExistingStore(); XCTFail("storage retry bypassed installation witness") } catch { }
        XCTAssertEqual(owner.status, .refused(.unavailable))
        XCTAssertEqual(claims.read(), 2)
        do { try await owner.startForInstallation(claimFirstUse: { XCTFail("new claim after failed startup"); return true }); XCTFail("failed startup reported success") } catch { }
        try await owner.close()
    }
    func testInstallationClaimCreatesOnceAndMissingHistoryCannotInitializeAgain() async throws {
        for removeDirectory in [true, false] {
            let location = try location()
            let config = try WalkthroughOwner.Configuration(configuredBaseURL: URL(string: "https://configured.test")!, deployment: "d", realm: "r")
            let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
            try await owner.startForInstallation(claimFirstUse: { true })
            XCTAssertEqual(owner.status, .ready)
            try await owner.close()
            if removeDirectory { try FileManager.default.removeItem(at: location.storeURL) }
            else {
                for url in try FileManager.default.contentsOfDirectory(at: location.storeURL, includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: url) }
            }
            let next = ownerWithPreferences(configuration: config, location: location, environment: environment())
            do { try await next.startForInstallation(claimFirstUse: { false }); XCTFail("lost established history recreated") }
            catch { XCTAssertEqual(next.status, .refused(.absence)) }
            try await next.close()
        }
    }
    func testInstallationClaimFailureAndInterruptedFirstUseFailClosed() async throws {
        let config = try WalkthroughOwner.Configuration(configuredBaseURL: URL(string: "https://configured.test")!, deployment: "d", realm: "r")
        for unavailable in [true, false] {
            let location = try location(), owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
            do {
                try await owner.startForInstallation(claimFirstUse: {
                    if unavailable { throw WalkthroughOwner.Failure.unavailable }
                    return false // Claim survived a crash before the store was initialized.
                }); XCTFail("uncertain first use accepted")
            } catch { XCTAssertEqual(owner.status, .refused(unavailable ? .unavailable : .absence)) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: location.storeURL.path))
            try await owner.close()
        }
        let disabled = WalkthroughOwner(configuration: .disabled)
        try await disabled.startForInstallation(claimFirstUse: { XCTFail("disabled accessed Keychain"); return true })
        XCTAssertEqual(disabled.status, .disabled)
    }
    func testInstallationClaimReopensExistingHistoryWithoutReplacingIdentity() async throws {
        let location = try location()
        let config = try WalkthroughOwner.Configuration(configuredBaseURL: URL(string: "https://configured.test")!, deployment: "d", realm: "r")
        let owner = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try await owner.startForInstallation(claimFirstUse: { true })
        let previous = try snapshot(location).storeID
        try await owner.close()
        let next = ownerWithPreferences(configuration: config, location: location, environment: environment())
        try await next.startForInstallation(claimFirstUse: { false })
        XCTAssertEqual(next.status, .ready)
        XCTAssertEqual(try snapshot(location).storeID, previous)
        try await next.close()
    }
}
