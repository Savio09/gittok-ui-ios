import XCTest
@testable import GitTokCore

@MainActor final class ProfileEditorSessionTests: XCTestCase {
    func testLateDismissalCannotDiscardReplacementOwnerOrNewEditorDraft() {
        let suite = "dev.gittok.editor-session.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = DiscoveryPreferences(defaults: defaults, owner: .guest)
        let next = DiscoveryPreferences(defaults: defaults, owner: .account(instance: "offline", userID: "replacement"))
        let oldSession = ProfileEditorSession(preferences: old)
        old.saveOnboardingDraft(.init(step: .skills, profile: .init(knownTechnologies: ["Go"])))
        let nextSession = ProfileEditorSession(preferences: next)
        let replacement = OnboardingDraft(step: .learning, profile: .init(learningTechnologies: ["Rust"]))
        next.saveOnboardingDraft(replacement)
        oldSession.dismiss(currentSessionID: nextSession.id)
        XCTAssertEqual(next.onboardingDraft, replacement)
        XCTAssertEqual(DiscoveryPreferences(defaults: defaults, owner: next.owner).onboardingDraft, replacement)
        let newer = ProfileEditorSession(preferences: next)
        next.saveOnboardingDraft(.init(step: .goals, profile: replacement.profile))
        nextSession.dismiss(currentSessionID: newer.id)
        XCTAssertEqual(next.onboardingDraft?.step, .goals)
        newer.dismiss(currentSessionID: nil)
        XCTAssertNil(next.onboardingDraft)
        next.saveOnboardingDraft(replacement)
        newer.dismiss(currentSessionID: nil)
        XCTAssertEqual(next.onboardingDraft, replacement, "A retired callback cannot run cleanup twice.")
    }
}
