import XCTest
@testable import GitTokCore

final class WalkthroughReceiptWireTests: XCTestCase {
    private let preview = #"{"presentation":"walkthrough","id":"story","owner":"Owner","name":"Repo","slug":"owner/repo","kind":"library","description":"story","github_url":"https://github.com/owner/repo","github_id":42}"#
    private func decode(_ json: String, status: Int = 200) -> WalkthroughReceiptResponse {
        WalkthroughReceiptDecoder.decode(Data(json.utf8), statusCode: status, origin: .postResponse)
    }
    private func job(_ fields: String = "", state: String = "reading") -> String {
        #"{"id":"receipt_1","state":""# + state + #"""# + fields + "}"
    }
    func testEveryStateAndTypedUnavailabilityRetainsReceiptEvidence() throws {
        let states: [(String, WalkthroughReceiptDisposition)] = [
            ("probe", .probe), ("queued", .queued), ("reading", .reading), ("writing", .writing),
            ("reviewing", .reviewing), ("publishing", .publishing), ("ready", .ready),
            ("failed", .failed), ("interrupted", .interrupted), ("expired", .expired),
            ("cancelled", .cancelled), ("future-state_2", .unknownWireState)]
        for (state, expected) in states {
            let result = decode(job(state: state))
            XCTAssertEqual(result.receiptID?.rawValue, "receipt_1", state)
            XCTAssertEqual(result.observation?.disposition, expected, state)
            XCTAssertNil(result.metadataFailure, state)
        }
        for (kind, expected) in [("terminal", WalkthroughReceiptDisposition.concreteUnavailable), ("transient", .transientUnavailable), ("future", .unknownWireState)] {
            XCTAssertEqual(decode(job(#", "unavailability_kind":""# + kind + #"""#, state: "unavailable")).observation?.disposition, expected)
        }
        XCTAssertEqual(decode(job(state: "unavailable")).observation?.disposition, .unknownWireState)
        XCTAssertEqual(decode(job(#", "unavailability_kind":null"#, state: "unavailable")).observation?.disposition, .unknownWireState)
        XCTAssertNotNil(decode(job(#", "unavailability_kind":"transient"# + "\"")).metadataFailure)
    }
    func testCompleteJSONAndEligibleHTTPStatusAreMandatoryForAnyIdentity() {
        for raw in [#"{"id":"receipt_1","state":"reading""#, job() + "x", job() + "{}", "[" + job() + "]", #"{"id":"receipt_1","x":NaN}"#, #"{"id":"receipt_1","x":01}"#, #"{"id":"receipt_1","x":"\uD800"}"#, #"{"id":"receipt_1","x":[1,]}"#] {
            XCTAssertNil(decode(raw).receiptID, raw)
        }
        for status in [199, 201, 204, 302, 400, 401, 404, 429, 500] { XCTAssertNil(decode(job(), status: status).receiptID) }
        XCTAssertNotNil(decode(job(), status: 202).receiptID)
        var invalidUTF8 = Data(job().dropLast().utf8); invalidUTF8.append(contentsOf: [44,34,120,34,58,34,255,34,125])
        XCTAssertNil(WalkthroughReceiptDecoder.decode(invalidUTF8, statusCode: 200, origin: .receiptGET).receiptID)
    }
    func testDuplicateIdentityRefusesEvidenceButOtherComponentsRetainEarlierEvidence() {
        XCTAssertNil(decode(job(#", "\u0069d":"receipt_1"# + "\"")).receiptID)
        for field in ["state", "reason_code", "retry_until", "github_id", "unavailability_kind"] {
            let prefix = field == "state" ? "" : ",\"\(field)\":null"
            let result = decode(job(prefix + ",\"\(field)\":null"))
            XCTAssertEqual(result.receiptID?.rawValue, "receipt_1", field)
            XCTAssertNil(result.observation, field)
            XCTAssertNotNil(result.metadataFailure, field)
            XCTAssertEqual(result.captureObservation?.disposition, .identityOnly, field)
        }
        for field in ["stage", "poll_after_ms", "message", "preview"] {
            let result = decode(job(",\"\(field)\":null,\"\(field)\":null"))
            XCTAssertNotNil(result.observation, field)
            XCTAssertNil(result.presentation, field)
            XCTAssertNotNil(result.presentationFailure, field)
        }
        XCTAssertNil(decode(job(#", "\u0073tate":"reading"# + "\"")).observation)
        XCTAssertNotNil(decode(job(#", "unknown":1,"unknown":2"#)).observation)
    }
    func testMetadataTypesAndStringBoundsCannotBecomeAbsence() {
        for invalid in ["null", "true", "1", "[]", #""""#, #""Upper""#, #""1state""#, #""bad state""#, "\"" + String(repeating: "a", count: 33) + "\""] {
            let result = decode(#"{"id":"receipt_1","state":"# + invalid + "}")
            XCTAssertNotNil(result.receiptID); XCTAssertNil(result.observation); XCTAssertNotNil(result.metadataFailure)
        }
        XCTAssertNotNil(decode(job(state: String(repeating: "a", count: 32))).observation)
        for field in ["reason_code", "retry_until", "github_id", "unavailability_kind"] {
            XCTAssertNotNil(decode(job(",\"\(field)\":null")).observation, field)
            XCTAssertNil(decode(job(",\"\(field)\":true")).observation, field)
        }
        for reason in ["", String(repeating: "é", count: 65)] {
            XCTAssertNil(decode(job(",\"reason_code\":\"\(reason)\"")).observation)
        }
        XCTAssertNotNil(decode(job(",\"reason_code\":\"\(String(repeating: "é", count: 64))\"")).observation)
        for id in ["", "x/y", "é", String(repeating: "a", count: 201)] {
            XCTAssertNil(decode("{\"id\":\"\(id)\",\"state\":\"reading\"}").receiptID)
        }
    }
    func testIntegersAreLexicalExactAndPollingClampsOnlyValidInt64() throws {
        for number in ["9223372036854775807", "9007199254740993", "42"] {
            XCTAssertEqual(decode(job(",\"github_id\":\(number)")).observation?.githubID, UInt64(number))
        }
        for number in ["0", "-0", "-1", "9223372036854775808", "42.0", "4.2e1", "true", #""42""#] {
            XCTAssertNil(decode(job(",\"github_id\":\(number)")).observation, number)
        }
        for (number, expected) in [("-9223372036854775808", 250), ("9223372036854775807", 5000), ("-0", 250), ("1234", 1234), ("null", 1000)] {
            XCTAssertEqual(decode(job(",\"poll_after_ms\":\(number)")).presentation?.pollAfterMilliseconds, expected)
        }
        for number in ["9223372036854775808", "-9223372036854775809", "250.0", "1e3", "true", #""250""#] {
            let result = decode(job(",\"poll_after_ms\":\(number)"))
            XCTAssertNotNil(result.observation); XCTAssertNil(result.presentation); XCTAssertNotNil(result.presentationFailure, number)
        }
    }
    func testExactUTCMillisecondsValidateCalendarAndBoundaryYears() {
        for (stamp, value) in [("0001-01-01T00:00:00.000Z", Int64(-62135596800000)), ("9999-12-31T23:59:59.999Z", 253402300799999), ("1970-01-01T00:00:00.000Z", 0), ("1969-12-31T23:59:59.999Z", -1), ("2000-02-29T00:00:00.000Z", 951782400000)] {
            XCTAssertEqual(decode(job(",\"retry_until\":\"\(stamp)\"")).observation?.retryUntil, value, stamp)
        }
        for stamp in ["0000-01-01T00:00:00.000Z", "10000-01-01T00:00:00.000Z", "1900-02-29T00:00:00.000Z", "2024-02-30T00:00:00.000Z", "2024-04-31T00:00:00.000Z", "2024-01-01T24:00:00.000Z", "2024-01-01T00:60:00.000Z", "2024-01-01T00:00:60.000Z", "2024-01-01T00:00:00Z", "2024-01-01T00:00:00.00Z", "2024-01-01T00:00:00.0000Z", "2024-01-01T00:00:00.000+00:00", "2024-01-01t00:00:00.000z"] {
            let result = decode(job(",\"retry_until\":\"\(stamp)\""))
            XCTAssertNotNil(result.receiptID); XCTAssertNil(result.observation, stamp)
        }
    }
    func testPresentationFailurePreservesValidMetadataAndNeverInventsPending() {
        for raw in ["null", "{}", "true", #""bad""#] {
            let result = decode(job(",\"preview\":\(raw),\"retry_until\":\"1970-01-01T00:00:00.001Z\"", state: "ready"))
            XCTAssertEqual(result.observation?.disposition, .ready); XCTAssertEqual(result.observation?.retryUntil, 1)
            XCTAssertNil(result.presentation); XCTAssertNotNil(result.presentationFailure)
        }
        for state in ["reading", "failed", "unavailable", "future"] {
            let result = decode(job(",\"preview\":\(preview)", state: state))
            XCTAssertNotNil(result.observation); XCTAssertNil(result.presentation); XCTAssertNotNil(result.presentationFailure)
        }
        for fields in [#", "message":1"#, #", "stage":"BAD""#, #", "stage":[]"#, ",\"message\":\"\(String(repeating: "é", count: 2049))\"", ",\"stage\":\"\(String(repeating: "a", count: 65))\""] {
            XCTAssertNotNil(decode(job(fields)).observation); XCTAssertNil(decode(job(fields)).presentation)
        }
        XCTAssertNotNil(decode(job(#", "stage":"", "message":null"#)).presentation)
    }
    func testPreviewIdentityAndLexicalNumbersAreCheckedBeforeFoundationDecoding() {
        for bad in [preview.replacingOccurrences(of: "\"owner/repo\"", with: "\"owner/other\""), preview.replacingOccurrences(of: "\"Owner\"", with: "\"Öwner\""), preview.replacingOccurrences(of: "\"walkthrough\"", with: "\"source\""), preview.replacingOccurrences(of: "\"github_id\":42", with: "\"github_id\":42.0"), preview.replacingOccurrences(of: "\"github_id\":42", with: "\"github_id\":0"), preview.dropLast() + #", "\u006fwner":"Owner"}"#, preview.dropLast() + #", "githubId":42}"#] {
            let result = decode(job(",\"preview\":\(bad)", state: "ready"))
            XCTAssertNotNil(result.observation); XCTAssertNil(result.presentation, String(bad))
        }
        let mismatch = decode(job(",\"preview\":\(preview),\"github_id\":43", state: "ready"))
        XCTAssertEqual(mismatch.observation?.githubID, 43); XCTAssertNil(mismatch.presentation)
        XCTAssertNotNil(decode(job(",\"preview\":\(preview),\"github_id\":42", state: "ready")).presentation?.preview)
    }
    func testBindingCheckRequiresExactSavedReceiptAndAllPresentNumericIdentities() throws {
        let result = decode(job(",\"preview\":\(preview),\"github_id\":42", state: "ready"))
        let context = WalkthroughReceiptBinding(savedReceiptID: try WalkthroughReceiptID("receipt_1"), savedGitHubID: 42, currentSourceSlug: "OWNER/REPO", currentSourceGitHubID: 42)
        XCTAssertNoThrow(try result.validatePresentationBinding(context))
        for context in [
            WalkthroughReceiptBinding(savedReceiptID: try WalkthroughReceiptID("other"), savedGitHubID: 42, currentSourceSlug: "owner/repo", currentSourceGitHubID: 42),
            WalkthroughReceiptBinding(savedReceiptID: nil, savedGitHubID: 43, currentSourceSlug: "owner/repo", currentSourceGitHubID: 42),
            WalkthroughReceiptBinding(savedReceiptID: nil, savedGitHubID: nil, currentSourceSlug: "owner/other", currentSourceGitHubID: 42),
            WalkthroughReceiptBinding(savedReceiptID: nil, savedGitHubID: nil, currentSourceSlug: "owner/repo", currentSourceGitHubID: 0),
            WalkthroughReceiptBinding(savedReceiptID: nil, savedGitHubID: nil, currentSourceSlug: " owner/repo", currentSourceGitHubID: 42)] {
            XCTAssertThrowsError(try result.validatePresentationBinding(context))
        }
    }
    func testExistingGoProducedWalkthroughsKeepTheirOwnSourceContext() throws {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: Self.self)
        #endif
        let directory = try XCTUnwrap(bundle.url(forResource: "Fixtures", withExtension: nil))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        for name in ["selected", "limited", "mismatched", "metadata"] {
            let bytes = try Data(contentsOf: directory.appendingPathComponent("context-walkthrough-\(name).json"))
            let existing = try Wire.decoder().decode(RepoPreview.self, from: bytes)
            let raw = try XCTUnwrap(String(data: bytes, encoding: .utf8))
            let result = decode(job(",\"preview\":\(raw)", state: "ready"))
            let decoded = try XCTUnwrap(result.presentation?.preview)
            XCTAssertEqual(try encoder.encode(decoded), try encoder.encode(existing))
        }
    }
    func testDataSliceUsesBodyRelativePreviewOffsets() {
        let raw = job(",\"preview\":\(preview)", state: "ready")
        let prefixed = Data(("prefix" + raw).utf8)
        let result = WalkthroughReceiptDecoder.decode(prefixed.dropFirst(6), statusCode: 200, origin: .receiptGET)
        XCTAssertEqual(result.presentation?.preview?.slug, "owner/repo")
        XCTAssertEqual(result.captureObservation?.origin, .receiptGET)
    }
    func testCompletedBodyStillProducesCaptureEvidenceInCancelledTask() async {
        let body = Data(job(#", "poll_after_ms":true"#).utf8)
        let result = await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return WalkthroughReceiptDecoder.decode(body, statusCode: 200, origin: .receiptGET)
        }.value
        XCTAssertEqual(result.captureObservation?.receiptID.rawValue, "receipt_1")
        XCTAssertEqual(result.captureObservation?.disposition, .reading)
        XCTAssertNotNil(result.presentationFailure)
    }
    func testStrictStringEscapesAndNestedPreviewDuplicates() {
        let escaped = decode(#"{"\u0069d":"receipt_1","state":"reading","x":"\uD83D\uDE00\n\t\b\f\r\\\/\\\""}"#)
        XCTAssertNotNil(escaped.receiptID)
        for invalid in [#""\uDC00""#, #""\uD800\u0041""#, #""\q""#, #""unterminated"#, "\"line\nfeed\"", "1.", "1e", "--1", "+1", ".1", "undefined"] {
            XCTAssertNil(decode(job(",\"x\":\(invalid)")).receiptID, invalid)
        }
        let nested = preview.dropLast() + #", "ignored":{"one":1,"\u006fne":2}}"#
        let result = decode(job(",\"preview\":\(nested)", state: "ready"))
        XCTAssertEqual(result.observation?.disposition, .ready)
        XCTAssertNil(result.presentation)
    }
    func testGlobalTokenAndObjectCollectionBoundsHaveExactEdges() {
        let many = "[" + Array(repeating: "0", count: 9998).joined(separator: ",") + "]"
        for finalCount in [9989, 9990] {
            let last = "[" + Array(repeating: "0", count: finalCount).joined(separator: ",") + "]"
            let raw = job(",\"x\":[" + (Array(repeating: many, count: 19) + [last]).joined(separator: ",") + "]")
            XCTAssertEqual(decode(raw).receiptID != nil, finalCount == 9989)
        }
        for count in [5000, 5001] {
            let pairs = (0..<count).map { "\"key\($0)\":0" }.joined(separator: ",")
            XCTAssertEqual(decode(job(",\"x\":{\(pairs)}")).receiptID != nil, count == 5000)
        }
    }
    func testResourceLimitsApplyBeforeExposingEvenAnEarlyValidID() {
        let prefix = #"{"id":"receipt_1","state":"reading","x":"#
        for depth in [23, 24] {
            let raw = prefix + String(repeating: "[", count: depth) + "0" + String(repeating: "]", count: depth) + "}"
            XCTAssertEqual(decode(raw).receiptID != nil, depth == 23)
        }
        for count in [10_000, 10_001] {
            let raw = prefix + "[" + Array(repeating: "0", count: count).joined(separator: ",") + "]}"
            XCTAssertEqual(decode(raw).receiptID != nil, count == 10_000)
        }
        let base = job(#", "x":"""#)
        for count in [8 * 1024 * 1024, 8 * 1024 * 1024 + 1] {
            let raw = base.replacingOccurrences(of: #""x":"""#, with: #""x":""# + String(repeating: "a", count: count - base.utf8.count) + "\"")
            XCTAssertEqual(raw.utf8.count, count)
            XCTAssertEqual(decode(raw).receiptID != nil, count == 8 * 1024 * 1024)
        }
    }
}
