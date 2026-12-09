import Foundation
import XCTest
@testable import GitTokCore

final class WalkthroughIntentMarkerTests: XCTestCase {
    private func marker() -> IntentTransactionMarker {
        .init(schema: 1, storeID: "00112233-4455-6677-8899-AABBCCDDEEFF", transactionID: "11223344-5566-7788-99AA-BBCCDDEEFF00", sequence: .max, checksum: String(repeating: "a", count: 64), phase: .pending)
    }
    func testBothMaximumMarkerPhasesRoundTripWithinReservation() throws {
        var value = marker()
        for phase in [IntentTransactionMarker.Phase.pending, .committed] {
            value.phase = phase
            let data = try value.encoded()
            XCTAssertLessThanOrEqual(data.count, 4096)
            XCTAssertEqual(try IntentTransactionMarker.decode(data), value)
        }
    }
    func testMarkerRejectsNoncanonicalShapeAndIdentity() throws {
        let data = try marker().encoded(), text = String(decoding: data, as: UTF8.self)
        let invalid = [text + "\n", text.replacingOccurrences(of: "\"schema\":1", with: "\"schema\":1,\"schema\":1"), text.replacingOccurrences(of: "\"schema\":1", with: "\"extra\":1,\"schema\":1"), text.replacingOccurrences(of: "\"schema\":1", with: "\"schema\":2"), text.replacingOccurrences(of: "AABBCCDDEEFF", with: "aabbccddeeff"), text.replacingOccurrences(of: String(repeating: "a", count: 64), with: "bad")]
        for value in invalid { XCTAssertThrowsError(try IntentTransactionMarker.decode(Data(value.utf8))) }
        for value in [Data(), Data([255]), Data(repeating: 32, count: 4097)] { XCTAssertThrowsError(try IntentTransactionMarker.decode(value)) }
    }
    func testMarkerBindsSnapshotIdentitySequenceAndChecksum() throws {
        let snapshot = try IntentSnapshotCodec.decode(IntentSnapshotCodec.encode(IntentSnapshot(storeID: UUID(), now: 0)))
        let value = IntentTransactionMarker(schema: 1, storeID: snapshot.storeID, transactionID: UUID().uuidString, sequence: snapshot.sequence, checksum: snapshot.checksum!, phase: .committed)
        XCTAssertTrue(value.matches(snapshot))
        var altered = snapshot; altered.sequence = 1
        XCTAssertFalse(value.matches(altered))
        altered = snapshot; altered.storeID = UUID().uuidString
        XCTAssertFalse(value.matches(altered))
        altered = snapshot; altered.checksum = String(repeating: "0", count: 64)
        XCTAssertFalse(value.matches(altered))
    }
}
