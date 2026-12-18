import XCTest
@testable import GitTokCore

final class SandboxObservationTests: XCTestCase {
    func testDecodesObservedRunningAndQueuedAndStaticOnlyStates() throws {
        let observedJSON = """
        {
          "id": "tartley/colorama",
          "owner": "tartley",
          "name": "colorama",
          "slug": "tartley/colorama",
          "kind": "library",
          "description": "Cross-platform colored terminal text",
          "github_url": "https://github.com/tartley/colorama",
          "sandbox": {
            "eligibility": "eligible_library",
            "recipe": "python-import-probe-v1",
            "reason": "Self-contained Python source",
            "status": "observed_running",
            "evidence_mode": "observed_running",
            "observation": {
              "observation_id": "0123456789abcdef0123456789abcdef",
              "repo_id": 18892209,
              "slug": "tartley/colorama",
              "commit": "841634ed2a0da5d5ac2d867db533da8131266cb2",
              "recipe": "python-import-probe-v1",
              "command": "python3 -c '<import-probe>'",
              "exit_code": 0,
              "stdout": "imported: colorama",
              "duration_ms": 142,
              "isolation": "docker --network=none --read-only --cap-drop=ALL",
              "observed_at": "2026-12-18T21:40:00Z",
              "evidence_mode": "observed_running"
            }
          }
        }
        """
        let observed = try Wire.decoder().decode(RepoPreview.self, from: Data(observedJSON.utf8))
        let sb = try XCTUnwrap(observed.sandbox)
        XCTAssertTrue(sb.isObservedRunning)
        XCTAssertFalse(sb.isQueued)
        XCTAssertEqual(sb.statusBadgeTitle, "Observed running")
        XCTAssertEqual(sb.observation?.exitCode, 0)
        XCTAssertEqual(sb.observation?.stdout, "imported: colorama")

        let queuedJSON = """
        {"eligibility":"eligible_cli","recipe":"go-inspect-probe-v1","reason":"Go CLI","status":"queued","evidence_mode":"not_executed"}
        """
        let queued = try Wire.decoder().decode(SandboxStatus.self, from: Data(queuedJSON.utf8))
        XCTAssertFalse(queued.isObservedRunning)
        XCTAssertTrue(queued.isQueued)
        XCTAssertEqual(queued.statusBadgeTitle, "Sandbox queued")

        let staticJSON = """
        {"eligibility":"static_only","reason":"Mobile / native platform build (Xcode/Android SDK)","status":"not_executed","evidence_mode":"not_executed"}
        """
        let staticOnly = try Wire.decoder().decode(SandboxStatus.self, from: Data(staticJSON.utf8))
        XCTAssertFalse(staticOnly.isObservedRunning)
        XCTAssertFalse(staticOnly.isQueued)
        XCTAssertEqual(staticOnly.statusBadgeTitle, "Static only")
    }
}
