import Foundation
import XCTest
@testable import GitTokCore

@MainActor final class WalkthroughSuccessorWireTests: XCTestCase {
    private let parentID = "00000000000000000000000000000007"
    private let childID = "00000000000000000000000000000008"
    private var fixtures: URL { Bundle.module.resourceURL!.appendingPathComponent("Fixtures/SuccessorAuthority") }
    private func fixture(_ name: String) throws -> Data { try Data(contentsOf: fixtures.appendingPathComponent(name + ".json")) }
    private func client(_ url: URL) throws -> APIClient {
        APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: url, allowHTTPForLoopback: true),
            authentication: APIAuthentication(trustedOrigin: url, allowHTTPForLoopback: true) { "fixture.token" },
            beforeProtectedDispatch: { try Task.checkCancellation() }, adviceMonotonic: { 100 })
    }
    private func reply(_ data: Data, advice: Bool = true, status: Int = 200) -> Data {
        let header = advice ? "GitTok-Action-Advice-SHA256" : "GitTok-Receipt-SHA256"
        return Data("HTTP/1.1 \(status) Test\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\(header): \(IntentEncoding.digest(data))\r\n\r\n".utf8) + data
    }
    private func request(_ url: URL, changed: Bool, target: Int64? = nil, asserted: UInt64 = 43) throws -> WalkthroughAdviceRequest {
        let scope = try WalkthroughScope(owner: .account(instance: "fixture", userID: "owner"), configuredBaseURL: url,
            deployment: "d", realm: "r", allowHTTPForLoopback: true)
        let route = try WalkthroughRequest(RepoAddress("owner/project"))
        var row = IntentRecord(scope: scope.digest, key: "0000000000000001", owner: "owner", name: "project", sequence: 1,
            createdAt: 0, replayUntil: 1000, phase: .terminal, receiptID: changed ? childID : parentID, state: changed ? .failed : .cancelled)
        if changed {
            row.requestVersion = 2; row.predecessorKey = "0000000000000002"
            row.predecessorReceiptID = parentID; row.expectedGitHubID = asserted
        }
        let saved = try StoredWalkthroughIntent(row: row, scope: scope, request: route, wallHighWater: 0)
        let source = try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"owner/project\",\"owner\":\"owner\",\"name\":\"project\",\"slug\":\"owner/project\",\"kind\":\"other\",\"description\":\"source\",\"github_url\":\"https://github.com/owner/project\",\"github_id\":\(target ?? (changed ? 44 : 43))}".utf8))
        return try WalkthroughAdviceRequest(saved: saved, source: source)
    }
    private func fetch(_ data: Data, changed: Bool, target: Int64? = nil, asserted: UInt64 = 43) async throws -> VerifiedWalkthroughAdvice {
        let response = reply(data), server = try ResponseServer(closeAfterReply: true) { _ in response }; defer { server.stop() }
        return try await client(server.url).successorAdvice(request(server.url, changed: changed, target: target, asserted: asserted))
    }
    func testFivePayloadsMatchPinnedBackendProducer() throws {
        struct Manifest: Decodable {
            struct Entry: Decodable { let bytes: Int; let sha256: String; let terminal_newline: Bool }
            let producer_revision: String; let fixtures: [String: Entry]
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: fixture("manifest"))
        XCTAssertEqual(manifest.producer_revision, "0f95eb50c8b8d145da504ce1f641648f83d41c92")
        XCTAssertEqual(Set(manifest.fixtures.keys), Set(["request.json", "successor_exists_advice.json", "successor_exists_error.json", "target_changed_advice.json", "target_changed_receipt.json"]))
        for (name, entry) in manifest.fixtures {
            let bytes = try Data(contentsOf: fixtures.appendingPathComponent(name))
            XCTAssertEqual(bytes.count, entry.bytes); XCTAssertEqual(IntentEncoding.digest(bytes), entry.sha256)
            XCTAssertEqual(bytes.last == 10, entry.terminal_newline)
        }
    }
    func testCommittedSuccessorRefusalRemainsObservationOnly() async throws {
        let result = try await fetch(fixture("successor_exists_advice"), changed: false)
        XCTAssertEqual(result.decision, .refused); XCTAssertEqual(result.reason.rawValue, "successor_exists")
        XCTAssertEqual(result.predecessor.id.rawValue, parentID); XCTAssertNil(result.predecessor.githubID)
        XCTAssertEqual(result.predecessor.durableState, .cancelled)
        XCTAssertEqual(result.request.action.request.version, 1)
    }
    func testTargetChangedAdviceRetainsPriorAssertionWithoutInventingObservedID() async throws {
        let result = try await fetch(fixture("target_changed_advice"), changed: true)
        XCTAssertEqual(result.decision, .eligible); XCTAssertEqual(result.predecessor.durableState, .failed)
        XCTAssertEqual(result.predecessor.durableReason.rawValue, "target_identity_changed")
        XCTAssertEqual(result.predecessor.availability.state, .failed)
        XCTAssertEqual(result.predecessor.availability.reason, "target_identity_changed")
        XCTAssertNil(result.predecessor.githubID)
        XCTAssertEqual(result.request.action.request.successor?.expectedGitHubID, 43)
        XCTAssertEqual(result.request.target.expectedGitHubID, 44)
    }
    func testNewAdviceVocabularyStillRequiresExactBindingAndKnownReason() async throws {
        let original = String(decoding: try fixture("target_changed_advice"), as: UTF8.self)
        for (body, target): (String, Int64) in [
            (original, 45),
            (original.replacingOccurrences(of: childID, with: parentID), 44),
            (original.replacingOccurrences(of: "target_identity_changed", with: "future_target_reason"), 44),
            (original.replacingOccurrences(of: "\"durable_state\"", with: "\"github_id\":44,\"durable_state\""), 44)
        ] {
            do { _ = try await fetch(Data(body.utf8), changed: true, target: target); XCTFail("Invalid binding or vocabulary accepted") }
            catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
        }
    }
    func testTargetChangedReceiptIsTerminalWithoutReplacementIdentity() async throws {
        let data = try fixture("target_changed_receipt"), response = reply(data, advice: false)
        let server = try ResponseServer(closeAfterReply: true) { _ in response }; defer { server.stop() }
        let result = try await client(server.url).walkthrough(WalkthroughReceiptID(childID))
        XCTAssertEqual(result.receiptID?.rawValue, childID)
        XCTAssertEqual(result.observation?.disposition, .failed)
        XCTAssertEqual(result.observation?.reason?.rawValue, "target_identity_changed")
        XCTAssertNil(result.observation?.githubID); XCTAssertNil(result.presentation?.preview)
        XCTAssertNil(result.metadataFailure); XCTAssertNil(result.presentationFailure)
    }
    func testFixedConflictCannotBecomeReceiptOrAutomaticRetry() async throws {
        let data = try fixture("successor_exists_error"), response = reply(data, advice: false, status: 409)
        let server = try ResponseServer(closeAfterReply: true) { _ in response }; defer { server.stop() }
        do {
            _ = try await client(server.url).startWalkthrough(WalkthroughRequest(RepoAddress("owner/project")), actionKey: WalkthroughActionKey("0000000000000001"))
            XCTFail("Conflict became a successful receipt")
        } catch { XCTAssertEqual(error as? APIError, .http(409, "This action already has a successor.")) }
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertNil(WalkthroughReceiptDecoder.decode(data, statusCode: 409, origin: .postResponse).receiptID)
    }
}
