import XCTest
@testable import GitTokCore

final class SourcePredictionTests: XCTestCase {
    private func trace(inline: Bool = false, changing transform: (inout [String: Any]) -> Void = { _ in }) throws -> SourceTrace {
        var example: [String: Any] = ["kind": "test", "line": 9, "expression": "value", "expected": "42", "alternative": "43"]
        transform(&example)
        let block: [String: Any] = [
            "title": "Add", "explanation": "Increment a number", "symbol": "next_value", "caller_count": 2,
            "path": "lib.py", "start": 2, "end": 2, "code": "return inc(n)", "example": example,
            "test": ["path": "test_lib.py", "symbol": "test_next", "start": 8, "end": 9, "call_line": inline ? 9 : 8,
                     "code": inline ? "n = 41\nassert next_value(n) == 42" : "value = next_value(41)\nassert value == 42"] as [String: Any]
        ]
        let data = try JSONSerialization.data(withJSONObject: [
            "repo_id": 1, "slug": "org/lib", "commit": String(repeating: "b", count: 40), "origin": "local_static",
            "title": "Count", "tracked": 2, "indexed": 2, "partial": false, "unresolved_or_external": 3,
            "blocks": [block, block]
        ])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(SourceTrace.self, from: data)
    }

    func testPredictionHidesExpectedValueAndRevealsTheExactTest() throws {
        let prediction = try XCTUnwrap(trace().prediction(at: 0))
        XCTAssertNil(prediction.expression)
        XCTAssertTrue(prediction.question.prompt.contains("value"))
        XCTAssertEqual(prediction.context?.code, "value = next_value(41)")
        XCTAssertEqual(prediction.question.options[prediction.question.answer], "42")
        XCTAssertEqual(prediction.source.highlightedLines, 9...9)
        XCTAssertEqual(prediction.citation.fragment, "L8-L9")
        XCTAssertTrue(prediction.isAssertion)
    }

    func testInlineAssertionShowsSetupWithoutGivingAwayTheAnswer() throws {
        let prediction = try XCTUnwrap(trace(inline: true) { $0["expression"] = "next_value(n)" }.prediction(at: 0))
        XCTAssertEqual(prediction.context?.code, "n = 41")
        XCTAssertNil(prediction.context?.highlightedLines)
        XCTAssertEqual(prediction.source.highlightedLines, 9...9)
    }

    func testDocumentationAndTestsStayDistinct() throws {
        let t = try trace {
            $0["kind"] = "doc"
            $0["expression"] = "next_value(41)"
            $0["code"] = "    >>> next_value(41)\n    42"
        }
        let prediction = try XCTUnwrap(t.prediction(at: 0))
        XCTAssertFalse(prediction.isAssertion)
        XCTAssertEqual(prediction.expression, "next_value(41)")
        XCTAssertNil(prediction.context)
        XCTAssertEqual(prediction.source.path, "lib.py")
        XCTAssertEqual(prediction.citation.fragment, "L9-L10")
        XCTAssertEqual(t.testCitation(t.blocks[0])?.fragment, "L8-L9")
    }

    func testUncitedOrAmbiguousAnswersAreNeverOffered() throws {
        XCTAssertNil(try trace { $0["expected"] = "99" }.prediction(at: 0))
        XCTAssertNil(try trace { $0["alternative"] = "42" }.prediction(at: 0))
        XCTAssertNil(try trace { $0["line"] = 8 }.prediction(at: 0))
        XCTAssertNil(try trace { $0["kind"] = "doc" }.prediction(at: 0))
        XCTAssertNil(try trace().prediction(at: 2))
    }
}
