import Foundation
import Observation

/// Device-local preferences; server-backed identity and sync are separate concerns.
/// https://developer.apple.com/documentation/swiftui/managing-model-data-in-your-app
@MainActor @Observable public final class DiscoveryPreferences {
    public static let defaultInterests: [String] = []
    public private(set) var saved: [RepoPreview] = []
    public var interests: [String] { profile.interests }
    public private(set) var profile = DeveloperProfile()
    public private(set) var hasCompletedOnboarding = false
    public private(set) var onboardingDisposition = OnboardingDisposition.notStarted
    public private(set) var onboardingDraft: OnboardingDraft?
    public private(set) var resetID = UUID()
    let owner: PreferenceOwner
    private let defaults: UserDefaults
    private let key: String
    private struct LegacySnapshot: Codable { let saved: [RepoPreview]; let interests: [String] }
    private struct Snapshot: Codable {
        let saved: [RepoPreview]
        let profile: DeveloperProfile
        let onboardingVersion: Int
        let disposition: OnboardingDisposition?
        let draft: OnboardingDraft?
    }
    public init(defaults: UserDefaults = .standard, owner: PreferenceOwner = .guest) {
        self.defaults = defaults; self.owner = owner
        key = "gittok.folio.preferences.v2." + owner.storageID
        if let data = defaults.data(forKey: key), let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) {
            saved = Self.uniqueSaved(snapshot.saved)
            profile = snapshot.profile
            hasCompletedOnboarding = snapshot.onboardingVersion >= 1
            onboardingDisposition = snapshot.disposition ?? (hasCompletedOnboarding ? .completed : .notStarted)
            onboardingDraft = snapshot.draft
            if saved.count != snapshot.saved.count { persist() }
        } else if owner == .guest, defaults.data(forKey: key) == nil,
                  let old = defaults.data(forKey: "gittok.folio.preferences.v1"),
                  let legacy = try? JSONDecoder().decode(LegacySnapshot.self, from: old) {
            saved = Self.uniqueSaved(legacy.saved)
            // Preserve ambiguous old defaults for review without claiming user intent.
            profile = DeveloperProfile(domains: legacy.interests)
            persist()
        }
    }
    private static func uniqueSaved(_ repos: [RepoPreview]) -> [RepoPreview] {
        // An identified snapshot supersedes legacy snapshots at the same slug.
        // Two identified repositories can legitimately reuse a slug over time.
        let knownSlugs = Set(repos.filter { $0.savedGitHubID != nil }.map { $0.slug.lowercased() })
        var seen: Set<String> = []
        // Historical toggles appended later snapshots; retain the newest alias.
        return repos.reversed().filter { repo in
            guard repo.savedGitHubID != nil || !knownSlugs.contains(repo.slug.lowercased()) else { return false }
            return seen.insert(repo.savedIdentity).inserted
        }.reversed()
    }
    private func savedIndex(for repo: RepoPreview) -> Int? {
        if let id = repo.savedGitHubID, let index = saved.firstIndex(where: { $0.savedGitHubID == id }) { return index }
        return saved.firstIndex { existing in
            // A conflicting immutable identity must never fall back to a reused name.
            (existing.savedGitHubID == nil || repo.savedGitHubID == nil)
                && existing.slug.caseInsensitiveCompare(repo.slug) == .orderedSame
        }
    }
    public func saveOnboardingDraft(_ draft: OnboardingDraft) { onboardingDraft = draft; persist() }
    public func discardOnboardingDraft() { onboardingDraft = nil; persist() }
    public func completeOnboarding(_ value: DeveloperProfile, skipped: Bool = false) {
        profile = value
        onboardingDisposition = skipped ? .skipped : .completed
        hasCompletedOnboarding = true; onboardingDraft = nil; persist()
    }
    public func resetProfile() {
        profile = DeveloperProfile(); hasCompletedOnboarding = false; onboardingDisposition = .notStarted; onboardingDraft = nil
        persist()
    }
    public func isSaved(_ repo: RepoPreview) -> Bool { savedIndex(for: repo) != nil }
    public func toggleSaved(_ repo: RepoPreview) {
        if let index = savedIndex(for: repo) { saved.remove(at: index) }
        else { saved.append(repo) }
        persist()
    }
    /// Cards may use a saved snapshot; a freshly fetched detail replaces that snapshot.
    public func updateSaved(_ repo: RepoPreview) {
        guard let index = savedIndex(for: repo) else { return }
        // Do not let a legacy response erase the identity learned from GitHub.
        guard saved[index].savedGitHubID == nil || repo.savedGitHubID != nil else { return }
        saved[index] = repo
        saved = Self.uniqueSaved(saved)
        persist()
    }
    /// Compare exact paid bytes, never an informational receipt reason or a reused slug alone.
    func withdrawPaidSnapshot(_ accepted: PaidWalkthroughPresentation, source: RepoPreview?) {
        guard owner == accepted.identity.owner else { return }
        guard let index = saved.firstIndex(where: { candidate in
            candidate.isWalkthrough && PreviewEvidenceIdentity.digest(candidate) == accepted.fingerprint
                && (accepted.identity.githubID == nil || candidate.githubId == nil || candidate.githubId.flatMap(UInt64.init(exactly:)) == accepted.identity.githubID)
        }) else { return }
        let old = saved[index]
        if let source, !source.isWalkthrough,
           source.slug.caseInsensitiveCompare(old.slug) == .orderedSame,
           (old.savedGitHubID == nil || source.savedGitHubID == old.savedGitHubID),
           (accepted.identity.githubID == nil || source.githubId.flatMap(UInt64.init(exactly:)) == accepted.identity.githubID) {
            saved[index] = source
        } else { saved.remove(at: index) }
        persist()
    }
    public func toggleInterest(_ raw: String) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let matches: (String) -> Bool = { $0.caseInsensitiveCompare(value) == .orderedSame }
        if interests.contains(where: matches) {
            profile.knownTechnologies.removeAll(where: matches)
            profile.learningTechnologies.removeAll(where: matches)
            profile.domains.removeAll(where: matches)
        } else { profile.domains.append(value) }
        onboardingDraft = nil
        persist()
    }
    public func reset() {
        saved = []; profile = DeveloperProfile(); onboardingDraft = nil; hasCompletedOnboarding = false; onboardingDisposition = .notStarted; resetID = UUID()
        persist()
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(Snapshot(saved: saved, profile: profile, onboardingVersion: hasCompletedOnboarding ? 1 : 0, disposition: onboardingDisposition, draft: onboardingDraft)) { defaults.set(data, forKey: key) }
    }
}

public enum DiscoveryQuery {
    public static func results(_ repos: [RepoPreview], query: String, filter: String, interests: [String], personalized: Bool) -> [RepoPreview] {
        let search = normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let filtered = repos.filter { repo in
            let matchesFilter = filter == "All" || normalized(repo.kindTitle) == normalized(filter) || normalized(repo.language ?? "") == normalized(filter)
            let text = normalized([repo.slug, repo.description, repo.headline ?? "", repo.kindTitle, repo.language ?? ""].joined(separator: " "))
            return matchesFilter && (search.isEmpty || text.contains(search))
        }
        guard personalized else { return filtered }
        return filtered.enumerated().sorted { a, b in
            let first = matchingInterests(a.element, interests: interests).count
            let second = matchingInterests(b.element, interests: interests).count
            return first == second ? a.offset < b.offset : first > second
        }.map(\.element)
    }
    /// Local lexical matching uses provider metadata, never excerpts, limits, or inferred runtime facts.
    public static func matchingInterests(_ repo: RepoPreview, interests: [String]) -> [String] {
        let metadata = words([repo.description, repo.headline ?? ""].joined(separator: " "))
        return interests.filter {
            let value = normalized($0)
            if value == normalized(repo.kindTitle) || value == normalized(repo.language ?? "") { return true }
            // Language/type choices require the corresponding metadata field. In
            // particular, Go must not match Django, MongoDB, or a migration note.
            guard ["developer tools", "local first", "open source"].contains(value) else { return false }
            return (" " + metadata + " ").contains(" " + words(value) + " ")
        }
    }
    private static func words(_ value: String) -> String {
        value.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
    private static func normalized(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "-", with: " ")
    }
}

extension RepoPreview {
    fileprivate var savedGitHubID: Int64? { githubId.flatMap { $0 > 0 ? $0 : nil } }
    /// Stable row identity for a shortlist that can contain historical slug reuse.
    public var savedIdentity: String { savedGitHubID.map { "github:\($0)" } ?? "slug:\(slug.lowercased())" }
}
