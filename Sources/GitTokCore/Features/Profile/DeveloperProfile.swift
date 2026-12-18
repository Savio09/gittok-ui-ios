import Foundation

public enum ContributionGoal: String, Codable, CaseIterable, Sendable {
    case firstContribution, learnCodebase, developSkills, findCommunity
    public var title: String {
        switch self {
        case .firstContribution: "Make my first contribution"
        case .learnCodebase: "Understand an unfamiliar codebase"
        case .developSkills: "Build skills through real projects"
        case .findCommunity: "Find a project to return to"
        }
    }
}
public enum LearnMix: String, Codable, CaseIterable, Sendable {
    case mostlyFamiliar = "mostly_familiar"
    case aMix = "a_mix"
    case mostlyNew = "mostly_new"
    public var title: String {
        switch self {
        case .mostlyFamiliar: "Mostly familiar"
        case .aMix: "A mix"
        case .mostlyNew: "Mostly new"
        }
    }
    public var subtitle: String {
        switch self {
        case .mostlyFamiliar: "Lean toward languages you already use."
        case .aMix: "Balance familiar stacks with new ones."
        case .mostlyNew: "Prioritize languages you want to explore."
        }
    }
}

public enum ContributionExperience: String, Codable, CaseIterable, Sendable {
    case never = "never"
    case smallPRs = "small_prs"
    case mergedChanges = "merged_changes"
    case maintainer = "maintainer"
    public var title: String {
        switch self {
        case .never: "Never contributed"
        case .smallPRs: "A few small PRs"
        case .mergedChanges: "Merged code changes"
        case .maintainer: "Maintainer"
        }
    }
}

public enum WeeklyTimeBudget: String, Codable, CaseIterable, Sendable {
    case under2h = "under_2h"
    case twoTo5h = "2_to_5h"
    case fivePlus = "5h_plus"
    public var title: String {
        switch self {
        case .under2h: "Under 2h / week"
        case .twoTo5h: "2–5h / week"
        case .fivePlus: "5h+ / week"
        }
    }
}

public enum SkipReason: String, Codable, CaseIterable, Identifiable, Sendable {
    case setupTooHeavy = "setup_too_heavy"
    case wrongStack = "wrong_stack"
    case notMyDomain = "not_my_domain"
    case tooComplex = "too_complex"
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .setupTooHeavy: "Setup too heavy"
        case .wrongStack: "Wrong stack"
        case .notMyDomain: "Not my domain"
        case .tooComplex: "Too complex"
        }
    }
}

public struct APIProfile: Codable, Equatable, Sendable {
    public var known: [String]
    public var learning: [String]
    public var mix: String?
    public var domains: [String]
    public var projectTypes: [String]
    public var experience: String?
    public var goals: [String]
    public var timePerWeek: String?

    public init(known: [String] = [], learning: [String] = [], mix: String? = nil,
                domains: [String] = [], projectTypes: [String] = [],
                experience: String? = nil, goals: [String] = [], timePerWeek: String? = nil) {
        self.known = known; self.learning = learning; self.mix = mix
        self.domains = domains; self.projectTypes = projectTypes
        self.experience = experience; self.goals = goals; self.timePerWeek = timePerWeek
    }
    public var isEmpty: Bool {
        known.isEmpty && learning.isEmpty && domains.isEmpty && projectTypes.isEmpty
            && (mix ?? "").isEmpty && (experience ?? "").isEmpty && (timePerWeek ?? "").isEmpty && goals.isEmpty
    }
}

public struct TriageEventPayload: Codable, Equatable, Sendable {
    public let repoId: String
    public let action: String
    public let reasons: [String]?
    public init(repoId: String, action: String, reasons: [String]? = nil) {
        self.repoId = repoId; self.action = action; self.reasons = reasons
    }
}

public struct DeveloperProfile: Codable, Equatable, Sendable {
    public var knownTechnologies: [String]
    public var learningTechnologies: [String]
    public var domains: [String]
    public var goal: ContributionGoal?
    public var learnMix: LearnMix?
    public var experience: ContributionExperience?
    public var timePerWeek: WeeklyTimeBudget?
    public var projectTypes: [String]

    public init(knownTechnologies: [String] = [], learningTechnologies: [String] = [],
                domains: [String] = [], goal: ContributionGoal? = nil,
                learnMix: LearnMix? = nil, experience: ContributionExperience? = nil,
                timePerWeek: WeeklyTimeBudget? = nil, projectTypes: [String] = []) {
        self.knownTechnologies = Self.unique(knownTechnologies)
        self.learningTechnologies = Self.unique(learningTechnologies)
        self.domains = Self.unique(domains)
        self.goal = goal
        self.learnMix = learnMix
        self.experience = experience
        self.timePerWeek = timePerWeek
        self.projectTypes = Self.unique(projectTypes)
    }

    private enum CodingKeys: String, CodingKey {
        case knownTechnologies, learningTechnologies, domains, goal, learnMix, experience, timePerWeek, projectTypes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        knownTechnologies = Self.unique(try c.decodeIfPresent([String].self, forKey: .knownTechnologies) ?? [])
        learningTechnologies = Self.unique(try c.decodeIfPresent([String].self, forKey: .learningTechnologies) ?? [])
        domains = Self.unique(try c.decodeIfPresent([String].self, forKey: .domains) ?? [])
        goal = try c.decodeIfPresent(ContributionGoal.self, forKey: .goal)
        learnMix = try c.decodeIfPresent(LearnMix.self, forKey: .learnMix)
        experience = try c.decodeIfPresent(ContributionExperience.self, forKey: .experience)
        timePerWeek = try c.decodeIfPresent(WeeklyTimeBudget.self, forKey: .timePerWeek)
        projectTypes = Self.unique(try c.decodeIfPresent([String].self, forKey: .projectTypes) ?? [])
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(knownTechnologies, forKey: .knownTechnologies)
        try c.encode(learningTechnologies, forKey: .learningTechnologies)
        try c.encode(domains, forKey: .domains)
        try c.encodeIfPresent(goal, forKey: .goal)
        try c.encodeIfPresent(learnMix, forKey: .learnMix)
        try c.encodeIfPresent(experience, forKey: .experience)
        try c.encodeIfPresent(timePerWeek, forKey: .timePerWeek)
        if !projectTypes.isEmpty {
            try c.encode(projectTypes, forKey: .projectTypes)
        }
    }

    public var isEmpty: Bool {
        knownTechnologies.isEmpty && learningTechnologies.isEmpty && domains.isEmpty
            && projectTypes.isEmpty && goal == nil && learnMix == nil && experience == nil && timePerWeek == nil
    }

    public var interests: [String] { Self.unique(knownTechnologies + learningTechnologies + domains + projectTypes) }

    public func toAPIProfile() -> APIProfile {
        let normalizedTypes = Self.unique(projectTypes + domains).compactMap { value -> String? in
            switch value.lowercased() {
            case "frontend": "frontend"
            case "backend": "backend"
            case "library": "library"
            case "cli", "command line": "cli"
            case "mobile": "mobile"
            default: nil
            }
        }
        let nonTypeDomains = domains.filter {
            !["frontend", "backend", "library", "cli", "command line", "mobile"].contains($0.lowercased())
        }
        let resolvedMix: String? = learnMix?.rawValue ?? (goal == .learnCodebase ? LearnMix.mostlyFamiliar.rawValue : goal == .developSkills ? LearnMix.mostlyNew.rawValue : nil)
        return APIProfile(
            known: knownTechnologies,
            learning: learningTechnologies,
            mix: resolvedMix,
            domains: Self.unique(nonTypeDomains),
            projectTypes: Self.unique(normalizedTypes),
            experience: experience?.rawValue,
            goals: goal.map { [$0.rawValue] } ?? [],
            timePerWeek: timePerWeek?.rawValue
        )
    }

    public init(apiProfile: APIProfile) {
        let typeLabels = apiProfile.projectTypes.compactMap { kind -> String? in
            switch kind.lowercased() {
            case "frontend": "Frontend"
            case "backend": "Backend"
            case "library": "Library"
            case "cli": "Command line"
            case "mobile": "Mobile"
            default: nil
            }
        }
        self.init(
            knownTechnologies: apiProfile.known,
            learningTechnologies: apiProfile.learning,
            domains: Self.unique(typeLabels + apiProfile.domains),
            goal: apiProfile.goals.first.flatMap(ContributionGoal.init(rawValue:)),
            learnMix: apiProfile.mix.flatMap(LearnMix.init(rawValue:)),
            experience: apiProfile.experience.flatMap(ContributionExperience.init(rawValue:)),
            timePerWeek: apiProfile.timePerWeek.flatMap(WeeklyTimeBudget.init(rawValue:)),
            projectTypes: apiProfile.projectTypes
        )
    }

    static func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}
public enum OnboardingStep: Int, Codable, CaseIterable, Sendable {
    // Keep the persisted raw values. A draft on the retired second language
    // screen resumes with both sets of selections visible in one place.
    case welcome, skills, learning, domains, goals

    public var screen: Self { self == .learning ? .skills : self }
    public var number: Int {
        switch self {
        case .welcome: 0
        case .skills, .learning: 1
        case .domains: 2
        case .goals: 3
        }
    }
    public var next: Self {
        switch self {
        case .welcome: .skills
        case .skills, .learning: .domains
        case .domains, .goals: .goals
        }
    }
    public var previous: Self {
        switch self {
        case .skills, .learning, .welcome: .welcome
        case .domains: .skills
        case .goals: .domains
        }
    }
}
public struct OnboardingDraft: Codable, Equatable, Sendable {
    public var step: OnboardingStep
    public var profile: DeveloperProfile
    public init(step: OnboardingStep = .welcome, profile: DeveloperProfile = DeveloperProfile()) { self.step = step; self.profile = profile }
}
public enum PreferenceOwner: Hashable, Sendable {
    case guest
    case account(instance: String, userID: String)
    public var storageID: String {
        switch self {
        case .guest: "guest"
        case let .account(instance, userID): "account." + Data((instance + "\0" + userID).utf8).base64EncodedString()
        }
    }
}

public enum OnboardingDisposition: String, Codable, Sendable { case notStarted, completed, skipped }

/// Shared selection identity for existing, migrated, and newly offered choices.
public enum ProfileSelection {
    public static func contains(_ value: String, in values: [String]) -> Bool {
        values.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
    }
    public static func options(available: [String], selected: [String]) -> [String] {
        DeveloperProfile.unique(available + selected)
    }
    public static func toggling(_ value: String, in values: [String]) -> [String] {
        contains(value, in: values) ? values.filter { $0.caseInsensitiveCompare(value) != .orderedSame } : values + [value]
    }
}
