import XCTest
@testable import GitTokCore

final class ProfileRankingTests: XCTestCase {
    private func repository(_ name: String, language: String? = nil, kind: String = "other", status: String? = nil, description: String = "A project", headline: String? = nil, githubID: Int64 = 42) throws -> RepoPreview {
        var object: [String: Any] = ["id": "o/\(name)", "github_id": githubID, "owner": "o", "name": name, "slug": "o/\(name)", "kind": kind, "description": description, "github_url": "https://github.com/o/\(name)"]
        object["language"] = language; object["kind_evidence_status"] = status; object["headline"] = headline
        return try Wire.decoder().decode(RepoPreview.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private func ranked(_ repos: [RepoPreview], profile: DeveloperProfile, personalized: Bool = true, query: String = "", filter: String = "All") -> [RepoPreview] {
        ProfileRanking.results(repos, profile: profile, personalized: personalized, query: query, filter: filter).map(\.repository)
    }
    func testBothGoalDirectionsPrioritizeOnlyTheSelectedLanguageBucket() throws {
        let repos = try [repository("go", language: "Go"), repository("rust", language: "Rust", githubID: 43)]
        let known = DeveloperProfile(knownTechnologies: ["Go"], learningTechnologies: ["Rust"], goal: .learnCodebase)
        var learning = known; learning.goal = .developSkills
        XCTAssertEqual(ranked(repos, profile: known).map(\.name), ["go", "rust"])
        XCTAssertEqual(ranked(repos, profile: learning).map(\.name), ["rust", "go"])
        for goal: ContributionGoal? in [nil, .firstContribution, .findCommunity] {
            var neutral = known; neutral.goal = goal
            XCTAssertEqual(ranked(repos, profile: neutral).map(\.name), ["go", "rust"])
        }
    }
    func testUnknownKindsAndHeadlinePhrasesSupplyNoPositiveWeight() throws {
        let repos = try [repository("unknown"), repository("unsupported", kind: "backend", status: "unsupported", headline: "Open source developer tools"), repository("cross-field", description: "A developer", headline: "tools project")]
        let profile = DeveloperProfile(domains: ["Backend", "Open source", "Developer tools"])
        XCTAssertEqual(ranked(repos, profile: profile).map(\.name), ["unknown", "unsupported", "cross-field"])
    }
    func testLanguagePunctuationAndHyphensAreDistinctIdentities() throws {
        let repos = try [repository("c", language: "C"), repository("space", language: "Objective C"), repository("hyphen", language: "Objective-C"), repository("plus", language: "C++"), repository("sharp", language: "C#")]
        XCTAssertEqual(ranked(repos, profile: DeveloperProfile(knownTechnologies: ["Objective-C"])).first?.name, "hyphen")
        XCTAssertEqual(ranked(repos, profile: DeveloperProfile(knownTechnologies: ["C++"])).first?.name, "plus")
        XCTAssertEqual(ranked(repos, profile: DeveloperProfile(knownTechnologies: ["C#"])).first?.name, "sharp")
    }
    func testFrameworkTokensCannotMasqueradeAsReportedLanguages() throws {
        let repos = try [repository("ordinary", language: "Go"), repository("malformed", language: "React")]
        XCTAssertEqual(ranked(repos, profile: DeveloperProfile(knownTechnologies: ["React"], learningTechnologies: ["React"], domains: ["React"])).map(\.name), ["ordinary", "malformed"])
    }
    func testOneLanguageContributionAcrossAllBucketsAndLegacyOnlyMatches() throws {
        for language in ["Go", "Zig", "C#"] {
            let repo = try repository("candidate", language: language)
            let legacy = ProfileRanking.reasons(for: repo, profile: DeveloperProfile(domains: [language, " " + language.lowercased() + " "]))
            XCTAssertEqual(legacy, [.language(language, known: false, learning: false, savedInterest: true, priority: .none)])
            XCTAssertEqual(legacy.map(\.weight), [1])
            for goal: ContributionGoal? in [nil, .learnCodebase, .developSkills, .firstContribution] {
                let profile = DeveloperProfile(knownTechnologies: [language.lowercased()], learningTechnologies: [language.uppercased()], domains: [language], goal: goal)
                let reasons = ProfileRanking.reasons(for: repo, profile: profile)
                let priority: ProfileRanking.Priority = goal == .learnCodebase ? .known : goal == .developSkills ? .learning : .none
                XCTAssertEqual(reasons, [.language(language, known: true, learning: true, savedInterest: true, priority: priority)])
                XCTAssertEqual(reasons.map(\.weight), [priority == .none ? 1 : 2])
            }
        }
        let repo = try repository("whitespace", language: "Visual  Basic")
        XCTAssertEqual(ProfileRanking.reasons(for: repo, profile: DeveloperProfile(knownTechnologies: ["  visual\t BASIC  "])).count, 1)
    }
    func testTypeEvidenceAndLiteralDescriptionReasonsRetainProvenance() throws {
        let profile = DeveloperProfile(domains: ["Backend", " backend ", "Local-first", "local first", "Developer tools", "Open source", "Library", "Mobile"])
        for status in ["supported", "inferred"] {
            let repo = try repository("evidence", kind: "backend", status: status, description: "Not local-first; developer-tools. No open source license is claimed.")
            let reasons = ProfileRanking.reasons(for: repo, profile: profile)
            XCTAssertEqual(reasons, [.projectType("Backend", status: EvidenceStatus(rawValue: status)!), .descriptionPhrase("Developer tools"), .descriptionPhrase("Local-first"), .descriptionPhrase("Open source")])
            XCTAssertEqual(reasons[0].explanation, status == "inferred" ? "Inferred project type matches: Backend." : "Reported project type matches: Backend.")
            XCTAssertEqual(reasons[2].explanation, "The description mentions “Local-first”.")
        }
        for status: String? in [nil, "unknown", "unsupported"] {
            XCTAssertTrue(ProfileRanking.reasons(for: try repository("unknown", kind: "backend", status: status), profile: profile).isEmpty)
        }
        // Priority 3 promotes library and mobile to first-class project types; unknown future kinds still produce no weight.
        XCTAssertEqual(ProfileRanking.reasons(for: try repository("supported-lib", kind: "library", status: "supported"), profile: profile), [.projectType("Library", status: .supported)])
        XCTAssertEqual(ProfileRanking.reasons(for: try repository("supported-mob", kind: "mobile", status: "supported"), profile: profile), [.projectType("Mobile", status: .supported)])
        XCTAssertTrue(ProfileRanking.reasons(for: try repository("deferred", kind: "future", status: "supported"), profile: profile).isEmpty)
        XCTAssertTrue(ProfileRanking.reasons(for: try repository("boundary", description: "developer toolsets and local firsts"), profile: profile).isEmpty)
    }
    func testNeutralFilterAppendAndUnchangedCandidateOrdinals() throws {
        let repos = try [repository("rust", language: "Rust", githubID: 1), repository("go", language: "Go", githubID: 2), repository("go-again", language: "Go", githubID: 3), repository("unknown", githubID: 4)]
        let profile = DeveloperProfile(knownTechnologies: ["Go"], learningTechnologies: ["Rust"], goal: .developSkills)
        let neutral = ProfileRanking.results(repos, profile: profile, personalized: false)
        XCTAssertEqual(neutral.map(\.originalOrdinal), [0, 1, 2, 3])
        XCTAssertTrue(neutral.allSatisfy { $0.reasons.isEmpty && $0.weight == 0 })
        XCTAssertEqual(ProfileRanking.results(repos, profile: DeveloperProfile(), personalized: true).map(\.originalOrdinal), neutral.map(\.originalOrdinal))
        let filtered = ProfileRanking.results(repos, profile: profile, personalized: true, query: "go", filter: "Go")
        XCTAssertEqual(filtered.map(\.originalOrdinal), [1, 2])
        let next = try repository("new-rust", language: "Rust", githubID: 5)
        let appended = ProfileRanking.results(repos + [next], profile: profile, personalized: true)
        XCTAssertEqual(appended.map(\.originalOrdinal), [0, 4, 1, 2, 3])
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        for item in appended { XCTAssertEqual(try encoder.encode(item.repository), try encoder.encode((repos + [next])[item.originalOrdinal])) }
        XCTAssertEqual(appended.map(\.originalOrdinal), ProfileRanking.results(repos + [next], profile: profile, personalized: true).map(\.originalOrdinal))
    }
    func testFeedReasonsStayWithSnapshotWhenDetailDisagreesAndIDsOrSlugsRepeat() throws {
        let feed = try repository("reused", language: "Go", githubID: 42)
        let other = try repository("reused", language: "Rust", githubID: 43)
        let renamed = try repository("renamed", language: "Go", githubID: 42)
        let profile = DeveloperProfile(knownTechnologies: ["Go"], learningTechnologies: ["Rust"], goal: .learnCodebase)
        let result = ProfileRanking.results([other, feed, renamed], profile: profile, personalized: true)
        XCTAssertEqual(result.map(\.originalOrdinal), [1, 2, 0])
        XCTAssertEqual(result.map { $0.repository.githubId }, [42, 42, 43])
        let feedReasons = result[0].reasons
        let detail = try repository("reused", language: "Rust", githubID: 42)
        XCTAssertNotEqual(feedReasons, ProfileRanking.reasons(for: detail, profile: profile))
        XCTAssertEqual(result[0].reasons, [.language("Go", known: true, learning: false, savedInterest: false, priority: .known)])
        XCTAssertTrue(result[0].reasons[0].explanation.contains("familiar-language goal"))
        var learning = profile; learning.goal = .developSkills
        XCTAssertTrue(ProfileRanking.reasons(for: detail, profile: learning)[0].explanation.contains("learning-language goal"))
    }
}
