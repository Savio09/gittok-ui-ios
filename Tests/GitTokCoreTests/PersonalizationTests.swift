import Foundation
import Testing
@testable import GitTokCore

@Suite("Priority 3 profile, ranking, skip, and sync tests")
struct PersonalizationTests {
    @Test("Legacy DeveloperProfile JSON decodes cleanly with new optional axes nil")
    func decodesLegacyDeveloperProfile() throws {
        let legacyJSON = """
        {
          "knownTechnologies": ["Go"],
          "learningTechnologies": ["Rust"],
          "domains": ["Backend"]
        }
        """
        let decoded = try JSONDecoder().decode(DeveloperProfile.self, from: Data(legacyJSON.utf8))
        #expect(decoded.knownTechnologies == ["Go"])
        #expect(decoded.learningTechnologies == ["Rust"])
        #expect(decoded.domains == ["Backend"])
        #expect(decoded.learnMix == nil)
        #expect(decoded.experience == nil)
        #expect(decoded.timePerWeek == nil)
        #expect(decoded.projectTypes.isEmpty)
    }

    @Test("APIProfile round-trips all 6 axes cleanly")
    func apiProfileRoundTrip() {
        let profile = DeveloperProfile(
            knownTechnologies: ["Go", "TypeScript"],
            learningTechnologies: ["Rust"],
            domains: ["Frontend", "Library", "Developer tools"],
            goal: .developSkills,
            learnMix: .mostlyNew,
            experience: .smallPRs,
            timePerWeek: .under2h,
            projectTypes: ["cli"]
        )
        let api = profile.toAPIProfile()
        #expect(api.known == ["Go", "TypeScript"])
        #expect(api.learning == ["Rust"])
        #expect(api.mix == "mostly_new")
        #expect(api.projectTypes.contains("cli"))
        #expect(api.projectTypes.contains("frontend"))
        #expect(api.projectTypes.contains("library"))
        #expect(api.domains == ["Developer tools"])
        #expect(api.experience == "small_prs")
        #expect(api.timePerWeek == "under_2h")

        let restored = DeveloperProfile(apiProfile: api)
        #expect(restored.learnMix == .mostlyNew)
        #expect(restored.experience == .smallPRs)
        #expect(restored.timePerWeek == .under2h)
        #expect(restored.knownTechnologies == ["Go", "TypeScript"])
        #expect(restored.learningTechnologies == ["Rust"])
    }

    @Test("ProfileRanking suppresses skippedSlugs and prioritizes LearnMix")
    func rankingRespectsSkipAndLearnMix() throws {
        let json = """
        [
          {
            "id": "acme/go-api", "owner": "acme", "name": "go-api", "slug": "acme/go-api",
            "kind": "backend", "language": "Go", "description": "Go server", "github_url": "https://github.com/acme/go-api"
          },
          {
            "id": "acme/rust-cli", "owner": "acme", "name": "rust-cli", "slug": "acme/rust-cli",
            "kind": "cli", "language": "Rust", "description": "Rust CLI", "github_url": "https://github.com/acme/rust-cli"
          }
        ]
        """
        let repos = try Wire.decoder().decode([RepoPreview].self, from: Data(json.utf8))
        let profile = DeveloperProfile(knownTechnologies: ["Go"], learningTechnologies: ["Rust"], learnMix: .mostlyNew)

        let ranked = ProfileRanking.results(repos, profile: profile, personalized: true)
        #expect(ranked.first?.repository.slug == "acme/rust-cli")

        let withSkip = ProfileRanking.results(repos, profile: profile, personalized: true, skippedSlugs: ["acme/rust-cli"])
        #expect(withSkip.count == 1)
        #expect(withSkip[0].repository.slug == "acme/go-api")
    }
}
