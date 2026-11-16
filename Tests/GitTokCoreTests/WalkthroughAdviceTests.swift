import Foundation
import XCTest
@testable import GitTokCore

private final class AdviceRequestHTTP: URLProtocol, @unchecked Sendable {
    static let body = CoordinatorBox(Data())
    static let captured = CoordinatorBox<(URLRequest, Data)?>(nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var sent = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; sent.append(contentsOf: buffer.prefix(n)) }
        }
        Self.captured.change { $0 = (request, sent) }
        let data = Self.body.read()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["GitTok-Action-Advice-SHA256": IntentEncoding.digest(data)])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor final class WalkthroughAdviceTests: XCTestCase {
    let receipt = "00000000000000000000000000000007"
    var fixtures: URL { Bundle.module.resourceURL!.appendingPathComponent("Fixtures/SuccessorAdvice") }
    func fixture(_ name: String = "source_changed") throws -> Data { try Data(contentsOf: fixtures.appendingPathComponent(name + ".json")) }
    func binding(_ url: URL, target: Int64 = 43, oldID: UInt64? = 42, v2Expected: UInt64? = nil) throws -> WalkthroughAdviceRequest {
        let scope = try WalkthroughScope(owner: .account(instance: "fixture", userID: "owner"), configuredBaseURL: url,
                                        deployment: "d", realm: "r", allowHTTPForLoopback: true)
        let request = try WalkthroughRequest(RepoAddress("owner/project"))
        var row = IntentRecord(scope: scope.digest, key: "old-action-key01", owner: "owner", name: "project", sequence: 1,
                               createdAt: 0, replayUntil: 1000, phase: .terminal, receiptID: receipt, state: .ready, githubID: oldID)
        if let v2Expected {
            row.requestVersion = 2; row.predecessorKey = "parent-action-01"
            row.predecessorReceiptID = String(repeating: "a", count: 32); row.expectedGitHubID = v2Expected
        }
        let saved = try StoredWalkthroughIntent(row: row, scope: scope, request: request, wallHighWater: 0)
        let source = try Wire.decoder().decode(RepoPreview.self, from: Data("{\"id\":\"owner/project\",\"owner\":\"owner\",\"name\":\"project\",\"slug\":\"owner/project\",\"kind\":\"other\",\"description\":\"source\",\"github_url\":\"https://github.com/owner/project\",\"github_id\":\(target)}".utf8))
        return try WalkthroughAdviceRequest(saved: saved, source: source)
    }
    func reply(_ data: Data, status: Int = 200, header: String = "GitTok-Action-Advice-SHA256", proof: String? = nil) -> Data {
        Data("HTTP/1.1 \(status) Test\r\nContent-Length: \(data.count)\r\n\(header): \(proof ?? IntentEncoding.digest(data))\r\n\r\n".utf8) + data
    }
    func api(_ url: URL, clock: @escaping @Sendable () -> Int64 = { 100 }, afterEOF: @escaping @Sendable () -> Void = {}) throws -> APIClient {
        APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: url, allowHTTPForLoopback: true),
                  authentication: APIAuthentication(trustedOrigin: url, allowHTTPForLoopback: true) { "fixture.token" },
                  beforeProtectedDispatch: { try Task.checkCancellation() }, adviceMonotonic: clock, afterAdviceEOF: afterEOF)
    }
    func testActualProtectedAdviceEndpointAcceptsCompleteProducerBody() async throws {
        let data = try fixture(), response = reply(data), server = try ResponseServer { _ in response }; defer { server.stop() }
        let request = try binding(server.url)
        let result = try await api(server.url).successorAdvice(request)
        XCTAssertEqual(result.request, request); XCTAssertEqual(result.dispatchedAt, 100)
        XCTAssertEqual(result.decision, .eligible); XCTAssertEqual(result.predecessor.durableState, .unavailable)
        XCTAssertEqual(result.predecessor.githubID, 42); XCTAssertEqual(result.request.target.expectedGitHubID, 43)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertTrue(server.requests[0].hasPrefix("POST /v1/walkthroughs/\(receipt)/successor-advice HTTP/1.1"))
        XCTAssertFalse(server.requests[0].lowercased().contains("idempotency-key"))
        XCTAssertTrue(server.requests[0].contains("Bearer fixture.token"))
    }
    func testAdviceRefusesReceiptHeaderAndWrongTarget() async throws {
        for wrongProof in [true, false] {
            let data = try fixture(), response = reply(data, header: wrongProof ? "GitTok-Receipt-SHA256" : "GitTok-Action-Advice-SHA256")
            let server = try ResponseServer { _ in response }; defer { server.stop() }
            do { _ = try await api(server.url).successorAdvice(binding(server.url, target: wrongProof ? 43 : 44)); XCTFail("Invalid advice accepted") }
            catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
        }
    }

    func fetch(_ data: Data, target: Int64 = 43, oldID: UInt64? = 42, v2Expected: UInt64? = nil) async throws -> VerifiedWalkthroughAdvice {
        let response = reply(data), server = try ResponseServer { _ in response }; defer { server.stop() }
        return try await api(server.url).successorAdvice(binding(server.url, target: target, oldID: oldID, v2Expected: v2Expected))
    }
    func altered(_ mutate: (inout [String: Any]) -> Void) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture()) as? [String: Any]); mutate(&object)
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    func assertRejected(_ data: Data, file: StaticString = #filePath, line: UInt = #line) async throws {
        do { _ = try await fetch(data); XCTFail("Invalid advice accepted", file: file, line: line) }
        catch { XCTAssertEqual(error as? APIError, .invalidResponse, "\(error)", file: file, line: line) }
    }
    func testAllEightImmutableProducerFixturesAndSeparateAvailability() async throws {
        struct Manifest: Decodable {
            struct Entry: Decodable { let sha256: String; let bytes: Int }
            let producer_revision: String; let fixtures: [String: Entry]
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: fixtures.appendingPathComponent("manifest.json")))
        XCTAssertEqual(manifest.producer_revision, "34885d682d37cbe9a24cc247a9e816d1b5dadd65"); XCTAssertEqual(manifest.fixtures.count, 8)
        for (name, expected) in manifest.fixtures {
            let data = try Data(contentsOf: fixtures.appendingPathComponent(name))
            XCTAssertEqual(data.count, expected.bytes); XCTAssertEqual(IntentEncoding.digest(data), expected.sha256); XCTAssertEqual(data.last, 10)
            let ready = name.hasPrefix("ready_"), result = try await fetch(data, target: ready ? 42 : 43, oldID: name == "no_paid_cancelled.json" ? nil : 42)
            if name == "failed_expired.json" || name == "interrupted_expired.json" {
                XCTAssertEqual(result.predecessor.durableState.rawValue, name.hasPrefix("failed") ? "failed" : "interrupted")
                XCTAssertEqual(result.predecessor.availability.state, .unavailable); XCTAssertEqual(result.predecessor.availability.reason, "receipt_expired")
            }
            if name == "ready_existing.json" {
                XCTAssertEqual(result.predecessor.durableState, .ready); XCTAssertEqual(result.predecessor.availability.state, .unverified)
                XCTAssertEqual(result.predecessor.availability.reason, "artifact_not_checked"); XCTAssertEqual(result.reason, .useExisting)
            }
            if name == "ready_expired.json" { XCTAssertEqual(result.predecessor.durableState, .ready); XCTAssertEqual(result.predecessor.availability.reason, "receipt_expired") }
        }
    }
    func testStrictMembersLexicalNumbersAndBinding() async throws {
        for (key, value): (String, Any) in [("version", 2), ("owner", "OWNER"), ("name", "another"), ("expected_github_id", 44), ("expected_github_id", 0), ("expected_github_id", NSNull()), ("decision", "unknown"), ("reason", "new_reason"), ("preview", [:])] {
            try await assertRejected(altered { $0[key] = value })
        }
        for key in ["version", "owner", "name", "expected_github_id", "decision", "reason", "predecessor"] {
            try await assertRejected(altered { $0.removeValue(forKey: key) })
        }
        for (key, value): (String, Any) in [("id", String(repeating: "A", count: 32)), ("id", String(repeating: "b", count: 32)), ("durable_state", "unknown"), ("durable_state", "publishing"), ("durable_reason", "arbitrary"), ("github_id", 44), ("github_id", NSNull()), ("retry_until", NSNull()), ("retry_until", "2026-02-30T00:00:00.000Z"), ("source", [:])] {
            try await assertRejected(altered { object in var predecessor = object["predecessor"] as! [String: Any]; predecessor[key] = value; object["predecessor"] = predecessor })
        }
        try await assertRejected(altered { object in var p = object["predecessor"] as! [String: Any]; p.removeValue(forKey: "github_id"); object["predecessor"] = p })
        let original = String(decoding: try fixture(), as: UTF8.self)
        for text in [original.replacingOccurrences(of: "\"version\":1", with: "\"version\":1.0"),
                     original.replacingOccurrences(of: "\"expected_github_id\":43", with: "\"expected_github_id\":4.3e1"),
                     original.replacingOccurrences(of: "\"github_id\":42", with: "\"github_id\":9223372036854775808"),
                     original.replacingOccurrences(of: "\"version\":1", with: "\"version\":1,\"version\":1"),
                     original.replacingOccurrences(of: "\"durable_state\":", with: "\"id\":\"\(receipt)\",\"durable_state\":"),
                     original.replacingOccurrences(of: "\"availability\":{", with: "\"availability\":{\"state\":\"unavailable\","),
                     original + "{}", original.replacingOccurrences(of: "\"owner\"", with: "\"bad\\uD800\"")] {
            try await assertRejected(Data(text.utf8))
        }
        var invalidUTF8 = try fixture(); invalidUTF8.insert(0xff, at: 0); try await assertRejected(invalidUTF8)
    }
    func testContradictoryDecisionAvailabilityAndOldV2AssertionRefuse() async throws {
        for (state, reason) in [("ready", ""), ("unverified", "artifact_not_checked"), ("unavailable", "arbitrary"), ("unavailable", "artifact_not_checked"), ("unverified", "source_unavailable")] {
            try await assertRejected(altered { object in var p = object["predecessor"] as! [String: Any]; p["availability"] = ["state": state, "reason": reason]; object["predecessor"] = p })
        }
        try await assertRejected(altered { $0["decision"] = "refused" })
        try await assertRejected(altered { $0["reason"] = "prior_active" })
        try await assertRejected(altered { object in var p = object["predecessor"] as! [String: Any]; p["durable_reason"] = "provider_outcome_unknown"; p["availability"] = ["state": "unavailable", "reason": "provider_outcome_unknown"]; object["predecessor"] = p })
        let ready = try fixture("ready_existing")
        var readyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: ready) as? [String: Any])
        readyObject["decision"] = "eligible"; readyObject["reason"] = "eligible"
        do { _ = try await fetch(JSONSerialization.data(withJSONObject: readyObject), target: 42); XCTFail("Ready is not permission to replace") } catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
        do { _ = try await fetch(fixture(), oldID: nil, v2Expected: 41); XCTFail("Old v2 assertion changed") } catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
        let matching = try await fetch(fixture(), oldID: nil, v2Expected: 42)
        XCTAssertEqual(matching.request.action.request.version, 2); XCTAssertEqual(matching.request.action.request.successor?.expectedGitHubID, 42)
        XCTAssertEqual(matching.request.target.expectedGitHubID, 43)
    }
    func testFixedRefusalVocabularyDoesNotInferFinancialSafetyFromState() async throws {
        for reason in ["unsupported_predecessor", "prior_active", "accounting_unresolved", "prior_draining", "target_cooldown", "admission_limited", "source_unverified", "target_unverified"] {
            let result = try await fetch(altered { $0["decision"] = "refused"; $0["reason"] = reason })
            XCTAssertEqual(result.reason.rawValue, reason); XCTAssertEqual(result.decision, .refused)
        }
        let absent = try await fetch(fixture("no_paid_cancelled"), oldID: nil)
        XCTAssertNil(absent.predecessor.githubID)
    }
    func testOnly200WithExactAdviceProofCanReturnFacts() async throws {
        for status in [202, 401, 404, 405, 500] {
            let data = try fixture(), response = reply(data, status: status), server = try ResponseServer { _ in response }; defer { server.stop() }
            do { _ = try await api(server.url).successorAdvice(binding(server.url)); XCTFail("Status \(status) admitted advice") }
            catch { if status == 401 { XCTAssertEqual(error as? APIError, .authenticationRequired) } else if case .http(let code, _) = error as? APIError { XCTAssertEqual(code, status) } else { XCTFail("\(error)") } }
        }
        for proof in ["", "abc", String(repeating: "a", count: 64), IntentEncoding.digest(try fixture()).uppercased()] {
            let data = try fixture(), response = reply(data, proof: proof), server = try ResponseServer { _ in response }; defer { server.stop() }
            do { _ = try await api(server.url).successorAdvice(binding(server.url)); XCTFail("Bad proof accepted") } catch { XCTAssertEqual(error as? APIError, .invalidResponse) }
        }
    }

    func testExactOutgoingBodyAndOriginalBindingAreRetained() async throws {
        AdviceRequestHTTP.body.change { $0 = try! fixture() }; AdviceRequestHTTP.captured.change { $0 = nil }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [AdviceRequestHTTP.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let url = URL(string: "https://advice.test/api")!, request = try binding(url, oldID: nil, v2Expected: 42)
        let api = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: url), session: session,
            authentication: APIAuthentication(trustedOrigin: URL(string: "https://advice.test")) { "fixture.token" }, beforeProtectedDispatch: {})
        let result = try await api.successorAdvice(request), captured = try XCTUnwrap(AdviceRequestHTTP.captured.read())
        XCTAssertEqual(captured.1, Data(#"{"expected_github_id":43}"#.utf8))
        XCTAssertEqual(captured.0.httpMethod, "POST"); XCTAssertEqual(captured.0.url?.path, "/api/v1/walkthroughs/\(receipt)/successor-advice")
        XCTAssertEqual(captured.0.value(forHTTPHeaderField: "Authorization"), "Bearer fixture.token")
        XCTAssertEqual(captured.0.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertNil(captured.0.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertEqual(result.request.action, request.action); XCTAssertEqual(result.request.action.request.version, 2)
        XCTAssertEqual(result.request.action.key.rawValue, "old-action-key01")
    }
    func testAdviceDecodedByteLimitIncludesErrorsAndUnterminatedStreams() async throws {
        let original = try fixture(), exact = original + Data(repeating: 32, count: 2048 - original.count)
        XCTAssertEqual(exact.count, 2048); _ = try await fetch(exact)
        try await assertRejected(exact + Data([32])) // Finite exact 2049-byte boundary.
        for status in [200, 500] {
            for declared in [false, true] {
                let body = exact + Data([32])
                let framing = declared ? "Content-Length: 2049\r\n\r\n{" : "Transfer-Encoding: chunked\r\n\r\n801\r\n" + String(decoding: body, as: UTF8.self) + "\r\n"
                let response = Data("HTTP/1.1 \(status) Test\r\nContent-Type: application/json\r\nX-Content-Type-Options: nosniff\r\nGitTok-Action-Advice-SHA256: \(IntentEncoding.digest(body))\r\n\(framing)".utf8)
                let server = try ResponseServer { _ in response }; defer { server.stop() }
                let configuration = URLSessionConfiguration.ephemeral; configuration.timeoutIntervalForRequest = 2; configuration.timeoutIntervalForResource = 1
                let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
                let api = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: server.url, allowHTTPForLoopback: true), session: session,
                    authentication: APIAuthentication(trustedOrigin: server.url, allowHTTPForLoopback: true) { "fixture.token" }, beforeProtectedDispatch: {})
                do { _ = try await api.successorAdvice(binding(server.url)); XCTFail("Oversize stream admitted") } catch { XCTAssertEqual(error as? APIError, .invalidResponse, "status=\(status), declared=\(declared)") }
                let tasks = await session.allTasks; XCTAssertFalse(tasks.contains { $0.state == .running || $0.state == .suspended })
            }
        }
        // Connection-close framing is bounded too; no Content-Length is required.
        let response = Data("HTTP/1.1 200 OK\r\nGitTok-Action-Advice-SHA256: \(IntentEncoding.digest(original))\r\nConnection: close\r\n\r\n".utf8) + original
        let server = try ResponseServer(closeAfterReply: true) { _ in response }; defer { server.stop() }
        _ = try await api(server.url).successorAdvice(binding(server.url))
    }
    func testCompleteLookingPrefixDoesNotBecomeAdviceAndMidstreamCancellationClosesTask() async throws {
        let data = try fixture(), full = data + Data(" ".utf8)
        let truncated = Data("HTTP/1.1 200 OK\r\nContent-Length: \(full.count)\r\nGitTok-Action-Advice-SHA256: \(IntentEncoding.digest(full))\r\n\r\n".utf8) + data
        let closed = try ResponseServer(closeAfterReply: true) { _ in truncated }; defer { closed.stop() }
        do { _ = try await api(closed.url).successorAdvice(binding(closed.url)); XCTFail("Truncated origin buffer admitted") } catch { XCTAssertTrue(error is APIError) }
        let response = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nGitTok-Action-Advice-SHA256: \(IntentEncoding.digest(data))\r\n\r\n\(String(data.count, radix: 16))\r\n".utf8) + data + Data("\r\n".utf8)
        let hanging = try ResponseServer { _ in response }; defer { hanging.stop() }
        let session = URLSession(configuration: .ephemeral); defer { session.invalidateAndCancel() }
        let client = APIClient(protectedEndpoint: try WalkthroughEndpoint(configuredBaseURL: hanging.url, allowHTTPForLoopback: true), session: session,
            authentication: APIAuthentication(trustedOrigin: hanging.url, allowHTTPForLoopback: true) { "fixture.token" }, beforeProtectedDispatch: {}, afterAdviceEOF: { XCTFail("Missing terminating chunk reached EOF") })
        let request = try binding(hanging.url), task = Task { try await client.successorAdvice(request) }
        for _ in 0..<100 { if !hanging.requests.isEmpty { break }; try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(hanging.requests.count, 1); task.cancel()
        do { _ = try await task.value; XCTFail("Incomplete response returned facts") } catch { XCTAssertTrue(error is CancellationError) }
        let tasks = await session.allTasks; XCTAssertFalse(tasks.contains { $0.state == .running || $0.state == .suspended })
    }
    func testLateCancellationRetainsVerifiedFactsAndOriginalDispatchTime() async throws {
        for chunked in [false, true] {
            let data = try fixture(), clock = CoordinatorBox<Int64>(100)
            let response = chunked
                ? Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nGitTok-Action-Advice-SHA256: \(IntentEncoding.digest(data))\r\n\r\n\(String(data.count, radix: 16))\r\n".utf8) + data + Data("\r\n0\r\n\r\n".utf8)
                : reply(data)
            let server = try ResponseServer { _ in clock.change { $0 = 40_000 }; return response }; defer { server.stop() }
            let request = try binding(server.url), client = try api(server.url, clock: { clock.read() }, afterEOF: { withUnsafeCurrentTask { $0?.cancel() } })
            let task = Task { let result = try await client.successorAdvice(request); XCTAssertTrue(Task.isCancelled); return result }
            let result = try await task.value
            XCTAssertEqual(result.request, request); XCTAssertEqual(result.dispatchedAt, 100); XCTAssertEqual(clock.read(), 40_000)
        }
        for invalidProof in [true, false] {
            let data = try fixture(), response = reply(data, proof: invalidProof ? String(repeating: "a", count: 64) : nil)
            let server = try ResponseServer { _ in response }; defer { server.stop() }
            let request = try binding(server.url, target: invalidProof ? 43 : 44)
            let client = try api(server.url, afterEOF: { withUnsafeCurrentTask { $0?.cancel() } })
            let task = Task { try await client.successorAdvice(request) }
            do { _ = try await task.value; XCTFail("Invalid completed evidence accepted") } catch { XCTAssertEqual(error as? APIError, .invalidResponse, "Late cancellation must not hide proof/binding failure") }
        }
    }
    func testCancellationAndTrustedOriginFencesPrecedeAdviceDispatch() async throws {
        let data = try fixture(), response = reply(data), server = try ResponseServer { _ in response }; defer { server.stop() }
        let request = try binding(server.url), endpoint = try WalkthroughEndpoint(configuredBaseURL: server.url, allowHTTPForLoopback: true)
        for stage in ["before", "token", "gate", "origin"] {
            let tokens = CoordinatorBox(0), dispatches = CoordinatorBox(0)
            let auth = APIAuthentication(trustedOrigin: stage == "origin" ? URL(string: "https://foreign.test")! : server.url, allowHTTPForLoopback: true) {
                tokens.change { $0 += 1 }
                if stage == "token" { withUnsafeCurrentTask { $0?.cancel() } }
                return "fixture.token"
            }
            let client = APIClient(protectedEndpoint: endpoint, authentication: auth, beforeProtectedDispatch: {
                dispatches.change { $0 += 1 }; if stage == "gate" { throw APIError.authenticationRequired }
            })
            let task = Task {
                if stage == "before" { withUnsafeCurrentTask { $0?.cancel() } }
                return try await client.successorAdvice(request)
            }
            do { _ = try await task.value; XCTFail("Fence bypassed") } catch {
                if stage == "origin" { XCTAssertEqual(error as? APIError, .untrustedAuthenticationOrigin) }
                else if stage == "gate" { XCTAssertEqual(error as? APIError, .authenticationRequired) }
                else { XCTAssertTrue(error is CancellationError) }
            }
            XCTAssertEqual(tokens.read(), stage == "before" || stage == "origin" ? 0 : 1)
            XCTAssertEqual(dispatches.read(), stage == "gate" ? 1 : 0); XCTAssertTrue(server.requests.isEmpty)
        }
        XCTAssertThrowsError(try binding(server.url, target: 0))
    }
    func testAdviceRedirectNeverForwardsCredentialsOrPost() async throws {
        let data = try fixture(), response = reply(data), target = try ResponseServer { _ in response }; defer { target.stop() }
        let redirect = Data("HTTP/1.1 307 Temporary Redirect\r\nLocation: \(target.url)/forward\r\nContent-Length: 0\r\n\r\n".utf8)
        let origin = try ResponseServer { _ in redirect }; defer { origin.stop() }
        do { _ = try await api(origin.url).successorAdvice(binding(origin.url)); XCTFail("Redirect forwarded") } catch { if case .http(let code, _) = error as? APIError { XCTAssertEqual(code, 307) } else { XCTFail("\(error)") } }
        XCTAssertEqual(origin.requests.count, 1); XCTAssertTrue(target.requests.isEmpty)
    }

    func testFixedDurableVocabularyAndOmittedOptionalDate() async throws {
        for state in ["queued", "reading", "writing", "reviewing", "ready", "failed", "interrupted", "expired", "cancelled", "unavailable"] {
            let result = try await fetch(altered { object in
                object["decision"] = "refused"; object["reason"] = "accounting_unresolved"
                var p = object["predecessor"] as! [String: Any]; p["durable_state"] = state; p["durable_reason"] = ""; p.removeValue(forKey: "retry_until")
                p["availability"] = state == "ready" ? ["state": "unverified", "reason": "artifact_not_checked"]
                    : state == "expired" ? ["state": "unavailable", "reason": "receipt_expired"] : ["state": state, "reason": ""]
                object["predecessor"] = p
            })
            XCTAssertEqual(result.predecessor.durableState.rawValue, state); XCTAssertNil(result.predecessor.retryUntil)
        }
        for reason in ["", "interrupted", "legacy_artifact_missing", "source_unavailable", "identity_withheld", "generation_failed", "provider_outcome_unknown", "queue_expired", "artifact_expired", "receipt_expired", "artifact_unavailable", "cancelled", "budget_exhausted", "storage_capacity_exhausted"] {
            let result = try await fetch(altered { object in
                object["decision"] = "refused"; object["reason"] = "accounting_unresolved"
                var p = object["predecessor"] as! [String: Any]; p["durable_state"] = "failed"; p["durable_reason"] = reason
                p["availability"] = ["state": "failed", "reason": reason]; object["predecessor"] = p
            })
            XCTAssertEqual(result.predecessor.durableReason.rawValue, reason)
        }
        for member in ["id", "durable_state", "durable_reason", "availability"] {
            try await assertRejected(altered { object in var p = object["predecessor"] as! [String: Any]; p.removeValue(forKey: member); object["predecessor"] = p })
        }
        for availability: [String: Any] in [["state": "unavailable"], ["reason": "source_unavailable"], ["state": "unavailable", "reason": "source_unavailable", "extra": true], ["state": NSNull(), "reason": "source_unavailable"]] {
            try await assertRejected(altered { object in var p = object["predecessor"] as! [String: Any]; p["availability"] = availability; object["predecessor"] = p })
        }
        let active = try JSONSerialization.jsonObject(with: fixture("active")) as! [String: Any]
        var impossible = active; impossible["decision"] = "eligible"; impossible["reason"] = "eligible"
        try await assertRejected(JSONSerialization.data(withJSONObject: impossible))
    }
}
