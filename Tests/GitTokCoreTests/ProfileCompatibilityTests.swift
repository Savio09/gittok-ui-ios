import CryptoKit
import XCTest
@testable import GitTokCore

@MainActor final class ProfileCompatibilityTests: XCTestCase {
    private struct Manifest: Decodable {
        let baseline_commit: String
        let files: [File]
        struct File: Decodable { let path: String; let sha256: String; let bytes: Int }
    }
    func testLiteralOldProfilesRetainSavedEvidenceGoalsDraftAndDispositionThroughActualPersistence() throws {
        let directory = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/Profile")
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
        XCTAssertEqual(manifest.baseline_commit, "fdc61e6992e04ee8bb4e6f8b9e7fc2ba1dae0bb5")
        XCTAssertEqual(manifest.files.count, 8)
        for file in manifest.files {
            let raw = try Data(contentsOf: directory.appendingPathComponent(file.path))
            XCTAssertEqual(raw.count, file.bytes)
            XCTAssertEqual(SHA256.hash(data: raw).map { String(format: "%02x", $0) }.joined(), file.sha256)
            let suite = "dev.gittok.profile-compatibility.\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let legacy = file.path.contains("v1-")
            let key = legacy ? "gittok.folio.preferences.v1" : "gittok.folio.preferences.v2.guest"
            defaults.set(raw, forKey: key)
            let original = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? NSDictionary)
            let preferences = DiscoveryPreferences(defaults: defaults)
            XCTAssertEqual(defaults.data(forKey: key), raw)
            XCTAssertEqual(preferences.saved.map(\.githubId), [42])
            let claim = try XCTUnwrap(preferences.saved.first?.sections?.first?.claims?.first)
            XCTAssertEqual(claim.excerpt, "func main()")
            XCTAssertEqual(claim.allSources.map(\.ref), ["src/main.go", "go.mod"])
            XCTAssertEqual(claim.status, .supported)
            if legacy {
                XCTAssertEqual(preferences.profile.domains, original["interests"] as? [String])
                XCTAssertTrue(preferences.profile.knownTechnologies.isEmpty)
                XCTAssertTrue(preferences.profile.learningTechnologies.isEmpty)
            } else {
                let expected = try JSONDecoder().decode(DeveloperProfile.self, from: JSONSerialization.data(withJSONObject: original["profile"]!))
                XCTAssertEqual(preferences.profile, expected)
            }
            let profile = preferences.profile, draft = preferences.onboardingDraft
            let disposition = preferences.onboardingDisposition
            let beforePolicy = defaults.data(forKey: "gittok.folio.preferences.v2.guest")
            _ = ProfileRanking.results(preferences.saved, profile: profile, personalized: true)
            _ = ProfileChoicePolicy.languageChoices(reportedLanguages: ["Zig", "C#"], selected: profile.knownTechnologies + profile.learningTechnologies)
            _ = ProfileChoicePolicy.domainChoices(reportedLanguages: [], selected: profile.domains)
            XCTAssertEqual(defaults.data(forKey: "gittok.folio.preferences.v2.guest"), beforePolicy)
            if let draft { preferences.saveOnboardingDraft(draft) } else { preferences.discardOnboardingDraft() }
            let persisted = try XCTUnwrap(defaults.data(forKey: "gittok.folio.preferences.v2.guest"))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: persisted) as? NSDictionary)
            XCTAssertEqual(object["saved"] as? NSArray, original["saved"] as? NSArray)
            let rows = try XCTUnwrap(object["sourceRows"] as? [String: [String: Any]])
            XCTAssertEqual(Set(rows.keys), Set(preferences.saved.map(\.savedIdentity)))
            for repo in preferences.saved {
                let row = try XCTUnwrap(rows[repo.savedIdentity])
                XCTAssertEqual(Set(row.keys), ["incarnation", "address", "fingerprint"])
                XCTAssertEqual(row["address"] as? String, repo.slug.lowercased())
                XCTAssertEqual(row["fingerprint"] as? String, PreviewEvidenceIdentity.digest(repo))
                XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(row["incarnation"] as? String)))
                XCTAssertEqual(row["incarnation"] as? String, preferences.sourceOrigin(for: repo)?.incarnation.uuidString)
            }
            if !legacy {
                let priorFields = object.mutableCopy() as! NSMutableDictionary
                priorFields.removeObject(forKey: "sourceRows")
                XCTAssertEqual(priorFields, original, "Only additive source-copy metadata may differ")
            }
            let reopened = DiscoveryPreferences(defaults: defaults)
            for repo in reopened.saved {
                XCTAssertEqual(reopened.sourceOrigin(for: repo)?.incarnation, preferences.sourceOrigin(for: repo)?.incarnation)
                XCTAssertFalse(reopened.sourceIsHeld(repo))
            }
            XCTAssertEqual(reopened.profile, profile)
            XCTAssertEqual(reopened.onboardingDraft, draft)
            XCTAssertEqual(reopened.onboardingDisposition, disposition)
            XCTAssertEqual(defaults.data(forKey: key), legacy ? raw : persisted)
            let account = DiscoveryPreferences(defaults: defaults, owner: .account(instance: "synthetic-instance", userID: "other"))
            XCTAssertTrue(account.saved.isEmpty); XCTAssertEqual(account.profile, DeveloperProfile())
            reopened.resetProfile(); reopened.discardOnboardingDraft()
            let reset = DiscoveryPreferences(defaults: defaults)
            XCTAssertEqual(reset.profile, DeveloperProfile()); XCTAssertNil(reset.onboardingDraft)
            XCTAssertEqual(reset.saved.map(\.githubId), [42])
            XCTAssertEqual(ProfileRanking.results(reset.saved, profile: reset.profile, personalized: true).map(\.originalOrdinal), [0])
            XCTAssertTrue(ProfileRanking.results(reset.saved, profile: reset.profile, personalized: true)[0].reasons.isEmpty)
            let resetID = reset.resetID; reset.reset()
            XCTAssertNotEqual(reset.resetID, resetID); XCTAssertTrue(reset.saved.isEmpty)
        }
    }
}
