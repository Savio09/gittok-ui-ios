import Foundation
import Testing
@testable import GitTokCore

@Suite("Priority 2 readiness and setup summary models")
struct ReadinessModelsTests {
    @Test("Decodes additive Feed subtitle, readiness signals, and setup summary")
    func decodesPriorityTwoFeed() throws {
        let json = """
        {
          "subtitle": "Curated active open source · contributor-ready",
          "next_cursor": "cursor-2",
          "items": [
            {
              "id": "pocketbase/pocketbase",
              "github_id": 484417150,
              "owner": "pocketbase",
              "name": "pocketbase",
              "slug": "pocketbase/pocketbase",
              "kind": "backend",
              "language": "Go",
              "description": "Open Source realtime backend in 1 file",
              "github_url": "https://github.com/pocketbase/pocketbase",
              "license": "MIT",
              "metrics": [
                { "key": "stars", "label": "stars", "value": "45.2k" },
                { "key": "open_issues", "label": "open issues", "value": "38" }
              ],
              "readiness": {
                "status": "ready",
                "signals": [
                  { "key": "active_push", "label": "Active 2d ago", "state": "pass", "basis": "metadata" },
                  { "key": "contributing_guide", "label": "CONTRIBUTING", "state": "pass", "basis": "source" }
                ]
              },
              "setup_summary": {
                "runtime": "Go 1.24",
                "command": "go test ./...",
                "burden": "low",
                "evidence_mode": "not_executed",
                "source_ref": "README.md"
              }
            }
          ]
        }
        """
        let feed = try Wire.decoder().decode(Feed.self, from: Data(json.utf8))
        #expect(feed.subtitle == "Curated active open source · contributor-ready")
        #expect(feed.items.count == 1)
        let repo = feed.items[0]
        #expect(repo.openIssuesCount == "38")
        #expect(repo.displayCategory == "Backend")
        #expect(repo.readiness?.isReady == true)
        #expect(repo.readiness?.statusTitle == "Ready to contribute")
        #expect(repo.readiness?.signals.count == 2)
        #expect(repo.cardSetupSummary?.runtime == "Go 1.24")
        #expect(repo.cardSetupSummary?.command == "go test ./...")
        #expect(repo.cardSetupSummary?.burdenLabel == "Low setup")
        #expect(repo.cardSetupSummary?.sourceRef == "README.md")
    }

    @Test("Remains backward compatible with legacy P1 feed JSON without new fields")
    func decodesLegacyFeedWithoutReadiness() throws {
        let json = """
        {
          "items": [
            {
              "id": "acme/tool",
              "owner": "acme",
              "name": "tool",
              "slug": "acme/tool",
              "kind": "other",
              "language": "Rust",
              "description": "A Rust tool",
              "github_url": "https://github.com/acme/tool"
            }
          ]
        }
        """
        let feed = try Wire.decoder().decode(Feed.self, from: Data(json.utf8))
        #expect(feed.subtitle == nil)
        #expect(feed.items.count == 1)
        #expect(feed.items[0].readiness == nil)
        #expect(feed.items[0].cardSetupSummary == nil)
        #expect(feed.items[0].displayCategory == "Rust")
    }

    @Test("ProfileRanking shortLabel is concise while explanation stays intact")
    func rankingShortLabelsAreConcise() {
        let reason = ProfileRanking.Reason.language("Go", known: true, learning: false, savedInterest: false, priority: .known)
        #expect(reason.shortLabel == "Go · familiar")
        #expect(reason.explanation.contains("Reported language matches"))
    }
}
