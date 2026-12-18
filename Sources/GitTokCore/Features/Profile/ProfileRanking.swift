import Foundation

/// Pure ordering of the loaded snapshot. It cannot fetch, enrich or persist data.
public enum ProfileRanking {
    public enum Priority: Equatable, Sendable { case none, known, learning }
    public enum Reason: Equatable, Sendable {
        case language(String, known: Bool, learning: Bool, savedInterest: Bool, priority: Priority)
        case projectType(String, status: EvidenceStatus)
        case descriptionPhrase(String)
        public var weight: Int {
            if case let .language(_, _, _, _, priority) = self, priority != .none { return 2 }
            return 1
        }
        public var explanation: String {
            switch self {
            case let .language(language, known, learning, _, priority):
                let bucket = known && learning ? "known and learning choices" : known ? "what you know" : learning ? "what you want to explore" : "a saved interest"
                let preference = priority == .known ? " Prioritized by your familiar-language goal." : priority == .learning ? " Prioritized by your learning-language goal." : ""
                return "Reported language matches \(bucket): \(language)." + preference
            case let .projectType(type, status):
                return status == .inferred ? "Inferred project type matches: \(type)." : "Reported project type matches: \(type)."
            case let .descriptionPhrase(phrase):
                return "The description mentions “\(phrase)”."
            }
        }
        public var shortLabel: String {
            switch self {
            case let .language(language, known, learning, _, _):
                if known && learning { return "\(language) · familiar & learning" }
                if known { return "\(language) · familiar" }
                if learning { return "\(language) · learning" }
                return language
            case let .projectType(type, _):
                return type
            case let .descriptionPhrase(phrase):
                return "Mentions \(phrase)"
            }
        }
    }
    public struct RankedCandidate: Sendable {
        public let repository: RepoPreview
        public let originalOrdinal: Int
        public let reasons: [Reason]
        public var weight: Int { reasons.reduce(0) { $0 + $1.weight } }
    }
    public static func results(_ repositories: [RepoPreview], profile: DeveloperProfile, personalized: Bool,
                               query: String = "", filter: String = "All", skippedSlugs: Set<String> = []) -> [RankedCandidate] {
        // Keep the existing explicit filter semantics; ordinals belong to the
        // unfiltered provider snapshot, not to a previous personalized order.
        let candidates = repositories.enumerated().compactMap { ordinal, repository -> RankedCandidate? in
            guard !skippedSlugs.contains(repository.slug.lowercased()) else { return nil }
            guard !DiscoveryQuery.results([repository], query: query, filter: filter, interests: [], personalized: false).isEmpty else { return nil }
            return RankedCandidate(repository: repository, originalOrdinal: ordinal,
                                   reasons: personalized ? reasons(for: repository, profile: profile) : [])
        }
        guard personalized else { return candidates }
        return candidates.sorted { a, b in a.weight == b.weight ? a.originalOrdinal < b.originalOrdinal : a.weight > b.weight }
    }
    /// Matches this exact preview. Later detail metadata cannot explain an earlier feed position.
    public static func reasons(for repository: RepoPreview, profile: DeveloperProfile) -> [Reason] {
        var result: [Reason] = []
        let identity = ProfileChoicePolicy.languageIdentity
        if let language = repository.language, !identity(language).isEmpty, !ProfileChoicePolicy.isDeferredFramework(language) {
            let known = profile.knownTechnologies.contains { identity($0) == identity(language) }
            let learning = profile.learningTechnologies.contains { identity($0) == identity(language) }
            let saved = profile.domains.contains { !ProfileChoicePolicy.isDomain($0) && identity($0) == identity(language) }
            if known || learning || saved {
                let priority: Priority
                if profile.learnMix == .mostlyFamiliar && known { priority = .known }
                else if profile.learnMix == .mostlyNew && learning { priority = .learning }
                else if profile.goal == .learnCodebase && known { priority = .known }
                else if profile.goal == .developSkills && learning { priority = .learning }
                else { priority = .none }
                result.append(.language(language, known: known, learning: learning, savedInterest: saved, priority: priority))
            }
        }
        if repository.kindStatus == .supported || repository.kindStatus == .inferred,
           let type = ProfileChoicePolicy.projectTypes.first(where: { $0.kind == repository.kind }),
           profile.domains.contains(where: { identity($0) == identity(type.label) }) {
            result.append(.projectType(type.label, status: repository.kindStatus))
        }
        let words = ProfileChoicePolicy.words
        let description = " " + words(repository.description) + " "
        for phrase in ProfileChoicePolicy.descriptionPhrases {
            if profile.domains.contains(where: { words($0) == words(phrase) }), description.contains(" " + words(phrase) + " ") {
                result.append(.descriptionPhrase(phrase))
            }
        }
        return result
    }
}
