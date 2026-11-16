import XCTest
@testable import GitTokCore

final class ProfileChoicePolicyTests: XCTestCase {
    func testDynamicLanguagesRemainSelectableAfterDeselectionAndPreserveIdentity() {
        let reported = ["Zig", "C#", "Svelte", "Objective-C", "React", "Vue", " zig "]
        for selected in [["Zig"], []] {
            let choices = ProfileChoicePolicy.languageChoices(reportedLanguages: reported, selected: selected)
            for language in ["Zig", "C#", "Svelte", "Objective-C"] {
                XCTAssertEqual(choices.first { $0.value == language }?.support, .reportedLanguage)
            }
            XCTAssertEqual(choices.filter { $0.value.lowercased().contains("zig") }.count, 1)
            XCTAssertFalse(choices.contains { $0.value == "React" })
            XCTAssertEqual(choices.first { $0.value == "Vue" }?.label, "Vue (reported language)")
        }
        XCTAssertTrue(ProfileChoicePolicy.languageChoices(reportedLanguages: [], selected: []).contains { $0.value == "Go" })
    }
    func testSavedDeferredAndUnmatchedChoicesRemainVisibleWithoutReinterpretation() {
        let selected = ["React", "SwiftUI", "Node.js", "Django", "FastAPI", "Gin", "Unusual Saved Language"]
        let choices = ProfileChoicePolicy.languageChoices(reportedLanguages: selected, selected: selected)
        for token in selected.dropLast() {
            XCTAssertEqual(choices.first { $0.value == token }?.support, .deferredFramework)
            XCTAssertEqual(choices.first { $0.value == token }?.support.isSelectable, false)
        }
        let unmatched = ProfileChoicePolicy.languageChoices(reportedLanguages: [], selected: ["Unusual Saved Language"])
        XCTAssertEqual(unmatched.last?.support, .noMatchingReportedLanguage)
        XCTAssertEqual(unmatched.last?.support.explanation, "No matching reported language in the loaded projects.")
        let domains = ProfileChoicePolicy.domainChoices(reportedLanguages: ["Zig"], selected: ["Mobile", "Library", "Zig", "Go", "Custom"])
        XCTAssertEqual(domains.first { $0.value == "Mobile" }?.support, .deferredDomain)
        XCTAssertEqual(domains.first { $0.value == "Library" }?.support, .deferredDomain)
        XCTAssertEqual(domains.first { $0.value == "Zig" }?.support, .reportedLanguage)
        XCTAssertEqual(domains.first { $0.value == "Go" }?.support, .reportedLanguage)
        XCTAssertEqual(domains.first { $0.value == "Custom" }?.support, .noMatchingReportedLanguage)
        XCTAssertEqual(ProfileChoicePolicy.supportedGoals, [.learnCodebase, .developSkills])
        XCTAssertEqual(ProfileChoicePolicy.goalExplanation(.findCommunity), "Saved goal; not used for ordering yet.")
    }
    func testDomainPhraseOptionsDeduplicateWithoutCollapsingLanguagePunctuation() {
        let domains = ProfileChoicePolicy.domainChoices(reportedLanguages: ["Objective-C", "Objective C"], selected: ["local first", "LOCAL-FIRST", "Developer-tools", "Objective-C", "Objective C"])
        XCTAssertEqual(domains.filter { $0.support == .descriptionPhrase }.map(\.value), ["Developer tools", "Local-first", "Open source"])
        XCTAssertEqual(domains.filter { $0.support == .reportedLanguage }.map(\.value), ["Objective-C", "Objective C"])
    }
}
