import XCTest
@testable import GitTokCore

final class NarratedWalkthroughTests: XCTestCase {
    func testDecodeAndResolveAllSevenVisualKinds() throws {
        let json = """
        {
          "id": "acme/demo",
          "owner": "acme",
          "name": "demo",
          "slug": "acme/demo",
          "kind": "backend",
          "description": "Fast API service",
          "github_url": "https://github.com/acme/demo",
          "evidence_mode": "not_executed",
          "narrated_walkthrough": {
            "tier": "code_derived",
            "provider": "deterministic",
            "model": "code-walkthrough-v1",
            "commit": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "evidence_mode": "not_executed",
            "sections": [
              {
                "id": "s1", "kind": "idea", "title": "What it does", "evidence_mode": "not_executed",
                "storyboard": {"version": 1, "beats": [{"id": "b1", "claim_id": "c1"}]},
                "claims": [{
                  "id": "c1", "label": "Use", "source": {"kind": "metadata", "ref": "description"},
                  "explanation": "Fast API service", "supports": "Demo handles fast API requests.",
                  "visual": {"kind": "concept", "title": "Demo", "lines": ["Fast API service"], "focus": 1, "cue": "fast API"}
                }]
              },
              {
                "id": "s2", "kind": "how", "title": "Request surface", "evidence_mode": "not_executed",
                "storyboard": {"version": 1, "beats": [{"id": "b2", "claim_id": "c2"}]},
                "claims": [{
                  "id": "c2", "label": "Route", "source": {"kind": "file", "ref": "server.go"},
                  "explanation": "Exposes GET /v1/items", "supports": "Requests enter through GET items.",
                  "visual": {"kind": "request", "title": "HTTP Route", "lines": ["GET /v1/items", "handler: listItems"], "focus": 1, "cue": "GET items"}
                }]
              },
              {
                "id": "s3", "kind": "how", "title": "App surface", "evidence_mode": "not_executed",
                "storyboard": {"version": 1, "beats": [{"id": "b3", "claim_id": "c3"}]},
                "claims": [{
                  "id": "c3", "label": "UI", "source": {"kind": "file", "ref": "App.tsx"},
                  "explanation": "Renders dashboard", "supports": "The browser view renders dashboard state.",
                  "visual": {"kind": "browser", "title": "Dashboard UI", "lines": ["React 19", "App.tsx"], "focus": 1, "cue": "browser view"}
                }]
              },
              {
                "id": "s4", "kind": "how", "title": "Under the hood", "evidence_mode": "not_executed",
                "storyboard": {"version": 1, "beats": [{"id": "b4", "claim_id": "c4"}]},
                "claims": [{
                  "id": "c4", "label": "Source", "source": {"kind": "file", "ref": "server.go"},
                  "excerpt": "func main() {\\n\\tserve()\\n}",
                  "explanation": "Verbatim entry", "supports": "Under the hood main starts serving.",
                  "visual": {"kind": "source", "title": "server.go", "lines": ["func main() {", "\\tserve()"], "focus": 1, "cue": "Under the hood"}
                }]
              }
            ]
          }
        }
        """
        let repo = try Wire.decoder().decode(RepoPreview.self, from: Data(json.utf8))
        let nw = try XCTUnwrap(repo.narratedWalkthrough)
        XCTAssertEqual(nw.tier, "code_derived")
        XCTAssertFalse(nw.isAIEnhanced)
        XCTAssertEqual(nw.badgeTitle, "Code-derived · Free")

        let beats = try XCTUnwrap(repo.resolvedWalkthroughBeats)
        XCTAssertEqual(beats.count, 4)
        XCTAssertEqual(beats.map(\.visual.kind), ["concept", "request", "browser", "source"])
        XCTAssertEqual(beats.map(\.evidenceID), nw.evidenceEntries.map(\.id))
        XCTAssertTrue(beats.allSatisfy { $0.evidenceID.hasPrefix("nw|") })
    }

    func testRejectsInvalidCueOrNonVerbatimSource() throws {
        let badCue = """
        {
          "tier": "ai_enhanced", "evidence_mode": "not_executed",
          "sections": [{
            "id": "s1", "kind": "idea", "title": "Bad", "evidence_mode": "not_executed",
            "storyboard": {"version": 1, "beats": [{"id": "b1", "claim_id": "c1"}]},
            "claims": [{
              "id": "c1", "label": "Use", "source": {"kind": "metadata", "ref": "description"},
              "explanation": "x", "supports": "Spoken caption without cue.",
              "visual": {"kind": "request", "title": "Route", "lines": ["GET /health"], "focus": 1, "cue": "missing phrase"}
            }]
          }]
        }
        """
        let nw = try Wire.decoder().decode(NarratedWalkthrough.self, from: Data(badCue.utf8))
        XCTAssertNil(nw.resolvedBeats)
        XCTAssertTrue(nw.isAIEnhanced)
    }

    func testServerCapabilitiesBackwardCompatibility() throws {
        let legacyJSON = """
        {"auth_enabled":true,"persistence":"postgres","walkthroughs_enabled":false,"github_oauth_enabled":false,"authenticated":false}
        """
        let legacy = try Wire.decoder().decode(ServerCapabilities.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(legacy.codeWalkthroughsEnabled)
        XCTAssertFalse(legacy.aiWalkthroughsEnabled)
        XCTAssertFalse(legacy.aiBudgetAvailable)

        let modernJSON = """
        {"auth_enabled":true,"persistence":"postgres","walkthroughs_enabled":false,"code_walkthroughs_enabled":true,"ai_walkthroughs_enabled":true,"ai_budget_available":true,"github_oauth_enabled":false,"authenticated":true}
        """
        let modern = try Wire.decoder().decode(ServerCapabilities.self, from: Data(modernJSON.utf8))
        XCTAssertTrue(modern.codeWalkthroughsEnabled)
        XCTAssertTrue(modern.aiWalkthroughsEnabled)
        XCTAssertTrue(modern.aiBudgetAvailable)
    }
}
