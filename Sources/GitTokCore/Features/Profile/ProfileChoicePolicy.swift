import Foundation

/// Supported local preferences; this policy never edits the stored selections.
public enum ProfileChoicePolicy {
    public enum Support: Equatable, Sendable {
        case reportedLanguage, noMatchingReportedLanguage, projectType, descriptionPhrase
        case deferredFramework, deferredDomain
        public var explanation: String {
            switch self {
            case .reportedLanguage: "Matches a project's reported language."
            case .noMatchingReportedLanguage: "No matching reported language in the loaded projects."
            case .projectType: "Matches a reported or inferred project type."
            case .descriptionPhrase: "Matches a literal phrase in the description."
            case .deferredFramework, .deferredDomain: "Saved choice; not used for ordering yet."
            }
        }
        public var isSelectable: Bool { self != .deferredFramework && self != .deferredDomain }
    }
    public struct Choice: Equatable, Sendable {
        public let value: String
        public let label: String
        public let support: Support
        /// Compare only within the displayed bucket; never rewrite saved tokens.
        public func matches(_ storedValue: String) -> Bool {
            support == .descriptionPhrase
                ? ProfileChoicePolicy.words(value) == ProfileChoicePolicy.words(storedValue)
                : ProfileChoicePolicy.languageIdentity(value) == ProfileChoicePolicy.languageIdentity(storedValue)
        }
    }
    public static let supportedGoals: [ContributionGoal] = [.learnCodebase, .developSkills]
    public static func goalExplanation(_ goal: ContributionGoal) -> String {
        switch goal {
        case .learnCodebase: "Start with languages I know."
        case .developSkills: "Prioritize languages I want to learn."
        case .firstContribution, .findCommunity: "Saved goal; not used for ordering yet."
        }
    }
    public static func languageChoices(reportedLanguages: [String], selected: [String]) -> [Choice] {
        let reported = reportedLanguages.filter { !isDeferredFramework($0) }
        return choices(fixedLanguages + reported + selected, reportedLanguages: reportedLanguages)
    }
    public static func domainChoices(reportedLanguages: [String], selected: [String]) -> [Choice] {
        choices(projectTypes.map(\.label) + descriptionPhrases + selected, reportedLanguages: reportedLanguages, domains: true)
    }
    static let fixedLanguages = ["Swift", "TypeScript", "JavaScript", "Python", "Go", "Rust", "Java", "Kotlin", "C", "C++", "Dart", "Vue"]
    static let projectTypes = [
        (kind: "frontend", label: "Frontend"),
        (kind: "backend", label: "Backend"),
        (kind: "library", label: "Library"),
        (kind: "cli", label: "Command line"),
        (kind: "mobile", label: "Mobile")
    ]
    static let descriptionPhrases = ["Developer tools", "Local-first", "Open source"]
    static func languageIdentity(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
    static func words(_ value: String) -> String {
        value.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
    static func isDeferredFramework(_ value: String) -> Bool {
        ["swiftui", "react", "node.js", "django", "fastapi", "gin"].contains(languageIdentity(value))
    }
    static func isDomain(_ value: String) -> Bool {
        projectTypes.contains { languageIdentity($0.label) == languageIdentity(value) }
            || descriptionPhrases.contains { words($0) == words(value) }
            || ["library", "mobile"].contains(languageIdentity(value))
    }
    private static func choices(_ values: [String], reportedLanguages: [String], domains: Bool = false) -> [Choice] {
        let languages = Set((fixedLanguages + reportedLanguages).map(languageIdentity))
        var seen: Set<String> = []
        return values.compactMap { value in
            let identity = languageIdentity(value)
            let phrase = domains && descriptionPhrases.contains { words($0) == words(value) }
            let choiceIdentity = phrase ? "phrase:" + words(value) : "value:" + identity
            guard !identity.isEmpty, seen.insert(choiceIdentity).inserted else { return nil }
            let support: Support
            if isDeferredFramework(value) { support = .deferredFramework }
            else if domains && projectTypes.contains(where: { languageIdentity($0.label) == identity }) { support = .projectType }
            else if phrase { support = .descriptionPhrase }
            else { support = languages.contains(identity) ? .reportedLanguage : .noMatchingReportedLanguage }
            return Choice(value: value, label: identity == "vue" ? "Vue (reported language)" : value, support: support)
        }
    }
}
