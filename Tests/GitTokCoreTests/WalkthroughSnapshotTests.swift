import Foundation
import XCTest
@testable import GitTokCore

final class WalkthroughSnapshotTests: XCTestCase {
    private let scope = try! WalkthroughScope(owner: .account(instance: "clerk.example", userID: "user_A"), configuredBaseURL: URL(string: "https://api.example.com/api")!, deployment: "deploy", realm: "realm")
    private let request = try! WalkthroughRequest(RepoAddress("owner/repository"))
    private let key = try! WalkthroughActionKey("0123456789abcdef")

    private func sample() throws -> IntentSnapshot {
        try IntentSnapshot(storeID: UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!, now: 1000).preparing(scope: scope, request: request, key: key, now: 1000)
    }
    private func altered(_ data: Data, _ change: (inout [String: Any]) -> Void) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        change(&object)
        object.removeValue(forKey: "checksum")
        object["checksum"] = IntentEncoding.digest(try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]))
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    private func alteredRow(_ data: Data, _ change: (inout [String: Any]) -> Void) throws -> Data {
        try altered(data) { object in
            var rows = object["records"] as! [[String: Any]]
            change(&rows[0]); object["records"] = rows
        }
    }

    func testCanonicalRoundTripContainsOnlyFixedShapeAndDigestScope() throws {
        let snapshot = try sample(), data = try IntentSnapshotCodec.encode(snapshot)
        let decoded = try IntentSnapshotCodec.decode(data)
        XCTAssertEqual(try IntentSnapshotCodec.encode(decoded), data)
        XCTAssertEqual(decoded.records.first?.key, key.rawValue)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["schema", "storeID", "sequence", "wallHighWater", "records", "checksum"])
        let row = try XCTUnwrap((object["records"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(row.keys), ["scope", "key", "owner", "name", "requestVersion", "sequence", "createdAt", "replayUntil", "phase", "receiptID", "state", "reasonCode", "serverRetryUntil", "githubID", "current"])
        XCTAssertTrue(row["receiptID"] is NSNull)
        let text = String(decoding: data, as: UTF8.self)
        for absent in ["user_A", "clerk.example", "api.example", "deploy", "realm", "token", "payload"] { XCTAssertFalse(text.contains(absent)) }
    }

    func testRefusesNoncanonicalUnknownDuplicateAndCorruptBytes() throws {
        let data = try IntentSnapshotCodec.encode(sample())
        var values = [Data(), Data([0xff]), Data("[]".utf8), data + Data("\n".utf8), Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"schema\":1", with: "\"schema\":1,\"schema\":1").utf8)]
        values.append(try altered(data) { $0["unexpected"] = 1 })
        values.append(try altered(data) { $0["schema"] = 2 })
        values.append(try alteredRow(data) { $0.removeValue(forKey: "reasonCode") })
        values.append(Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "repository", with: "tampered").utf8))
        values.append(Data(repeating: 32, count: 1024 * 1024 + 1))
        for value in values { XCTAssertThrowsError(try IntentSnapshotCodec.decode(value)) }
    }

    func testChecksSemanticsEvenWithMatchingChecksum() throws {
        let data = try IntentSnapshotCodec.encode(sample())
        let invalidFields: [(String, Any)] = [("scope", "user_A"), ("key", "invalid"), ("owner", String(repeating: "a", count: 40)), ("name", ".."), ("owner", "OWNER"), ("requestVersion", 2), ("sequence", 0), ("sequence", 2), ("replayUntil", 604802000), ("phase", "bogus"), ("phase", "receipt"), ("receiptID", "receipt"), ("state", "ready"), ("reasonCode", "code"), ("serverRetryUntil", 2000), ("githubID", 0), ("current", false)]
        for (field, value) in invalidFields {
            XCTAssertThrowsError(try IntentSnapshotCodec.decode(alteredRow(data) { $0[field] = value }), field)
        }
        XCTAssertThrowsError(try IntentSnapshotCodec.decode(altered(data) { $0["wallHighWater"] = 999 }))
        XCTAssertThrowsError(try IntentSnapshotCodec.decode(altered(data) { $0["storeID"] = "not-a-uuid" }))
    }

    func testDuplicateKeysRequestsAndUnresolvedHistoryAreRefused() throws {
        let data = try IntentSnapshotCodec.encode(sample())
        for kind in 0...2 {
            let invalid = try altered(data) { object in
                var row = (object["records"] as! [[String: Any]])[0]
                if kind > 0 { row["key"] = "fedcba9876543210" }
                if kind == 2 { row["current"] = false }
                object["records"] = [(object["records"] as! [[String: Any]])[0], row]
            }
            XCTAssertThrowsError(try IntentSnapshotCodec.decode(invalid))
        }
    }

    func testReceiptStatesAndBoundedMetadataCannotContradictPhase() throws {
        let data = try IntentSnapshotCodec.encode(sample())
        let receipt = try alteredRow(data) { $0["phase"] = "terminal"; $0["receiptID"] = String(repeating: "R", count: 200); $0["state"] = "unknown"; $0["reasonCode"] = String(repeating: "\u{0000}", count: 128); $0["githubID"] = Int64.max }
        XCTAssertNoThrow(try IntentSnapshotCodec.decode(receipt))
        XCTAssertThrowsError(try IntentSnapshotCodec.decode(alteredRow(receipt) { $0["githubID"] = UInt64.max }))
        for (field, value) in [("receiptID", "bad/id"), ("receiptID", String(repeating: "a", count: 201)), ("state", "future-wire-state"), ("state", "queued"), ("reasonCode", String(repeating: "é", count: 65)), ("phase", "prepared")] {
            XCTAssertThrowsError(try IntentSnapshotCodec.decode(alteredRow(receipt) { $0[field] = value }), field)
        }
        XCTAssertNoThrow(try IntentSnapshotCodec.decode(alteredRow(receipt) { $0["phase"] = "receipt"; $0["state"] = "queued" }))
    }

    func testCandidateSelectionNeverReplacesKeyAndChecksClockAndSequenceOverflow() throws {
        let snapshot = try sample()
        let same = try snapshot.preparing(scope: scope, request: request, key: WalkthroughActionKey("fedcba9876543210"), now: 2000)
        XCTAssertEqual(try IntentSnapshotCodec.encode(snapshot), try IntentSnapshotCodec.encode(same))
        var exhausted = snapshot; exhausted.sequence = UInt64.max
        XCTAssertThrowsError(try exhausted.preparing(scope: scope, request: WalkthroughRequest(RepoAddress("owner/other")), key: WalkthroughActionKey("fedcba9876543210"), now: 2000))
        XCTAssertThrowsError(try IntentSnapshot(storeID: UUID(), now: Int64.max).preparing(scope: scope, request: request, key: key, now: Int64.max))
        XCTAssertThrowsError(try snapshot.preparing(scope: scope, request: WalkthroughRequest(RepoAddress("owner/other")), key: WalkthroughActionKey("fedcba9876543210"), now: 999))
    }

    func testAll128RowsReserveFutureGrowthBeforeCapacityRefusal() throws {
        var snapshot = IntentSnapshot(storeID: UUID(), now: 1000)
        for index in 0..<128 {
            snapshot = try snapshot.preparing(scope: scope, request: WalkthroughRequest(RepoAddress(String(repeating: "o", count: 39) + "/" + String(repeating: "n", count: 97) + String(format: "%03d", index))), key: WalkthroughActionKey(String(repeating: "K", count: 125) + String(format: "%03d", index)), now: 1000)
        }
        let reservation = try IntentSnapshotCodec.reservation(for: snapshot)
        XCTAssertLessThanOrEqual(reservation.largestRow, 3023)
        XCTAssertLessThanOrEqual(reservation.envelope, 4096)
        XCTAssertEqual(reservation.reservedTotal, 128 * 4096 + 127 + 4096)
        XCTAssertLessThanOrEqual(reservation.encodedFuture, reservation.reservedTotal)
        XCTAssertLessThanOrEqual(reservation.reservedTotal, 1024 * 1024)
        for i in snapshot.records.indices {
            snapshot.records[i].phase = .terminal; snapshot.records[i].receiptID = String(repeating: "r", count: 200)
            snapshot.records[i].state = .unavailable; snapshot.records[i].reasonCode = String(repeating: "\u{0000}", count: 128)
            snapshot.records[i].githubID = UInt64(Int64.max); snapshot.records[i].serverRetryUntil = .max
        }
        let full = try IntentSnapshotCodec.encode(snapshot)
        XCTAssertEqual(try IntentSnapshotCodec.decode(full).records.count, 128)
        XCTAssertThrowsError(try snapshot.preparing(scope: scope, request: request, key: key, now: 2000))
        let existing = try snapshot.preparing(scope: scope, request: WalkthroughRequest(RepoAddress(snapshot.records[0].owner + "/" + snapshot.records[0].name)), key: key, now: 2000)
        XCTAssertEqual(existing.records[0].receiptID, snapshot.records[0].receiptID)
        print("Intent capacity proof: row=\(reservation.largestRow), envelope=\(reservation.envelope), future=\(reservation.encodedFuture), reserved=\(reservation.reservedTotal), populated=\(full.count)")
    }
}
