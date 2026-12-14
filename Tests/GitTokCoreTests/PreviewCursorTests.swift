import XCTest
@testable import GitTokCore

final class PreviewCursorTests: XCTestCase {
    func testSourceAndWalkthroughRoundTripKeepIndependentExactEvidenceCursors() {
        var memory = PreviewCursorMemory()
        memory.activate(identity: "source-a", walkthrough: false)
        memory.save(PreviewCursor(index: 2), identity: "source-a", walkthrough: false)
        memory.activate(identity: "film-a", walkthrough: true)
        memory.save(PreviewCursor(index: 5, started: true), identity: "film-a", walkthrough: true)
        XCTAssertEqual(memory.restore(identity: "source-a", walkthrough: false, count: 3), PreviewCursor(index: 2))
        XCTAssertEqual(memory.restore(identity: "film-a", walkthrough: true, count: 12), PreviewCursor(index: 5, started: true))
        XCTAssertEqual(memory.restore(identity: "film-b", walkthrough: true, count: 12), PreviewCursor())
        memory.activate(identity: "film-b", walkthrough: true)
        memory.save(PreviewCursor(index: 1), identity: "film-b", walkthrough: true)
        memory.save(PreviewCursor(index: 8, started: true), identity: "film-a", walkthrough: true)
        XCTAssertEqual(memory.restore(identity: "film-b", walkthrough: true, count: 12), PreviewCursor(index: 1))
        XCTAssertEqual(memory.restore(identity: "film-a", walkthrough: true, count: 12), PreviewCursor())
        XCTAssertEqual(memory.restore(identity: "source-a", walkthrough: false, count: 3), PreviewCursor(index: 2))
    }

    func testUnavailableIdentityAndInvalidCursorCannotRestoreStartedState() {
        for index in [-1, 3, Int.max] {
            var memory = PreviewCursorMemory()
            memory.activate(identity: "exact", walkthrough: true)
            memory.save(PreviewCursor(index: index, started: true), identity: "exact", walkthrough: true)
            XCTAssertEqual(memory.restore(identity: "exact", walkthrough: true, count: 3), PreviewCursor())
        }
        var memory = PreviewCursorMemory()
        memory.activate(identity: "exact", walkthrough: true)
        memory.save(PreviewCursor(index: 0, started: true), identity: "exact", walkthrough: true)
        XCTAssertEqual(memory.restore(identity: "exact", walkthrough: true, count: 0), PreviewCursor())
        XCTAssertEqual(memory.restore(identity: nil, walkthrough: true, count: 3), PreviewCursor())
        memory.activate(identity: nil, walkthrough: true)
        memory.save(PreviewCursor(index: 2, started: true), identity: nil, walkthrough: true)
        XCTAssertEqual(memory.restore(identity: "exact", walkthrough: true, count: 3), PreviewCursor())
    }

    func testVariableCountsRestoreOnlyAnInBoundsCursor() {
        for count in [1, 2, 12] {
            var memory = PreviewCursorMemory()
            memory.activate(identity: "exact", walkthrough: true)
            memory.save(PreviewCursor(index: count - 1, started: true), identity: "exact", walkthrough: true)
            XCTAssertEqual(memory.restore(identity: "exact", walkthrough: true, count: count), PreviewCursor(index: count - 1, started: true))
            XCTAssertEqual(memory.restore(identity: "exact", walkthrough: true, count: count - 1), PreviewCursor())
        }
    }
}
