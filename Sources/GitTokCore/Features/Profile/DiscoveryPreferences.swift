import Foundation
import Observation

/// Device-local preferences; server-backed identity and sync are separate concerns.
/// https://developer.apple.com/documentation/swiftui/managing-model-data-in-your-app
@MainActor @Observable public final class DiscoveryPreferences {
    @ObservationIgnored var snapshotEncoder = JSONEncoder()
    private let sourceBinding = UUID()
    private var sourceCopyOwner: UUID?
    func claimSourceCopies(_ id: UUID) { sourceCopyOwner = id }
    func ownsSourceCopies(_ id: UUID) -> Bool { sourceCopyOwner == id }
    @ObservationIgnored private var sourceRecords: [String: SavedSourceRecord] = [:]
    public private(set) var savedPersistenceFailed = false
    public func sourceOrigin(for repo: RepoPreview) -> SavedSourceOrigin? {
        guard let index = savedIndex(for: repo) else { return nil }
        let row = saved[index]
        guard let record = sourceRecords[row.savedIdentity], let address = try? RepoAddress(row.slug) else { return nil }
        return SavedSourceOrigin(preferences: sourceBinding, savedIdentity: row.savedIdentity,
                                 incarnation: record.incarnation, address: address, githubID: row.savedGitHubID,
                                 fingerprint: record.fingerprint, importedHold: record.hold)
    }
    /// A retained route must return to Saved instead of upgrading a stale bookmark origin.
    public func isCurrentSourceOrigin(_ origin: SavedSourceOrigin) -> Bool { matchesSourceOrigin(origin) }
    func matchesSourceOrigin(_ origin: SavedSourceOrigin) -> Bool {
        origin.preferences == sourceBinding && sourceRecords[origin.savedIdentity]?.incarnation == origin.incarnation
            && sourceRecords[origin.savedIdentity]?.address == origin.address.slug.lowercased()
            && saved.contains { $0.savedIdentity == origin.savedIdentity }
    }
    var savedSourceOrigins: [SavedSourceOrigin] { saved.compactMap { sourceOrigin(for: $0) } }
    public func sourceIsHeld(_ repo: RepoPreview) -> Bool {
        guard let index = savedIndex(for: repo) else { return repo.presentation == SourceCopyPresentation.held }
        return saved[index].presentation == SourceCopyPresentation.held || sourceRecords[saved[index].savedIdentity]?.hold != nil
    }
    @discardableResult func holdSource(_ origin: SavedSourceOrigin, mayApply: () -> Bool = { true }) -> Bool {
        var committed = false
        withMutation(keyPath: \.saved) {
            // Observation callbacks run before this body. Recheck the exact row here.
            guard mayApply(), matchesSourceOrigin(origin),
                  let index = savedRows.firstIndex(where: { $0.savedIdentity == origin.savedIdentity }),
                  var record = sourceRecords[origin.savedIdentity] else { return }
            if record.hold == nil { record.hold = UUID() }
            if savedRows[index].isWalkthrough { record.paidFingerprint = PreviewEvidenceIdentity.digest(savedRows[index]) }
            sourceRecords[origin.savedIdentity] = record
            savedRows[index] = SourceCopyPresentation.bookmark(savedRows[index])
            committed = true
        }
        if committed { persist() }
        return committed
    }
    @discardableResult func recoverSource(_ origin: SavedSourceOrigin, preview: RepoPreview,
                                          preservePaid: Bool = true, mayApply: () -> Bool = { true },
                                          didCommit: (SavedSourceOrigin) -> Void = { _ in }) -> Bool {
        guard matchesSourceOrigin(origin), preview.presentation != SourceCopyPresentation.held,
              !preview.isWalkthrough,
              origin.githubID.map({ preview.savedGitHubID == $0 }) ?? (preview.slug.lowercased() == origin.address.slug.lowercased()),
              let index = saved.firstIndex(where: { $0.savedIdentity == origin.savedIdentity }) else { return false }
        if preservePaid && saved[index].isWalkthrough && !sourceIsHeld(saved[index]) {
            guard mayApply() else { return false }
            didCommit(origin); return true
        }
        let hold = sourceRecords[origin.savedIdentity]?.hold
        var committed = false
        withMutation(keyPath: \.saved) {
            guard mayApply(), matchesSourceOrigin(origin), sourceRecords[origin.savedIdentity]?.hold == hold,
                  let currentIndex = savedRows.firstIndex(where: { $0.savedIdentity == origin.savedIdentity }) else { return }
            replaceSavedContents(at: currentIndex, with: preview)
            if let updated = sourceOrigin(for: preview) { didCommit(updated) }
            committed = true
        }
        if committed { persist() }
        return committed
    }
    func retainsPaidSnapshot(_ accepted: PaidWalkthroughPresentation) -> Bool {
        guard owner == accepted.identity.owner else { return false }
        return saved.contains { row in
            let fingerprint = sourceIsHeld(row) ? sourceRecords[row.savedIdentity]?.paidFingerprint : (row.isWalkthrough ? PreviewEvidenceIdentity.digest(row) : nil)
            return fingerprint == accepted.fingerprint
                && (accepted.identity.githubID == nil || row.githubId == nil || row.githubId.flatMap(UInt64.init(exactly:)) == accepted.identity.githubID)
        }
    }
    private func replaceSaved(at index: Int, with repo: RepoPreview) {
        guard let origin = sourceOrigin(for: saved[index]) else { return }
        withMutation(keyPath: \.saved) {
            guard matchesSourceOrigin(origin), let currentIndex = savedRows.firstIndex(where: { $0.savedIdentity == origin.savedIdentity }),
                  !sourceIsHeld(savedRows[currentIndex]) else { return }
            replaceSavedContents(at: currentIndex, with: repo)
        }
    }
    private func replaceSavedContents(at index: Int, with repo: RepoPreview) {
        let old = savedRows[index], previous = sourceRecords[old.savedIdentity]
        sourceRecords.removeValue(forKey: old.savedIdentity)
        var record = SavedSourceRecord(address: repo.slug.lowercased(), fingerprint: PreviewEvidenceIdentity.digest(repo))
        if old.savedIdentity == repo.savedIdentity && old.slug.lowercased() == repo.slug.lowercased(), let previous {
            record.incarnation = previous.incarnation
        }
        sourceRecords[repo.savedIdentity] = record
        savedRows[index] = repo
        savedRows = Self.uniqueSaved(savedRows)
        let retained = Set(savedRows.map(\.savedIdentity))
        sourceRecords = sourceRecords.filter { retained.contains($0.key) }
    }
    private func restoreSourceRows(_ records: [String: SavedSourceRecord]?, malformed: Bool) {
        for index in saved.indices {
            let row = saved[index]
            let previous = records?[row.savedIdentity]
            let invalid = malformed || (records != nil && previous == nil) || (previous != nil && (previous?.address != row.slug.lowercased()
                || (previous?.hold == nil && previous?.fingerprint != PreviewEvidenceIdentity.digest(row))))
            var record = invalid ? nil : previous
            if record == nil { record = SavedSourceRecord(address: row.slug.lowercased(), fingerprint: PreviewEvidenceIdentity.digest(row)) }
            if invalid || row.presentation == SourceCopyPresentation.held || record?.hold != nil {
                record!.hold = record!.hold ?? UUID()
                saved[index] = SourceCopyPresentation.bookmark(row)
            }
            sourceRecords[row.savedIdentity] = record
        }
    }

    public static let defaultInterests: [String] = []
    @ObservationIgnored private var savedRows: [RepoPreview] = []
    public private(set) var saved: [RepoPreview] {
        get { access(keyPath: \.saved); return savedRows }
        set { withMutation(keyPath: \.saved) { savedRows = newValue } }
    }
    public var interests: [String] { profile.interests }
    public private(set) var profile = DeveloperProfile()
    public private(set) var skippedSlugs: Set<String> = []
    public private(set) var hasCompletedOnboarding = false
    public private(set) var onboardingDisposition = OnboardingDisposition.notStarted
    public private(set) var onboardingDraft: OnboardingDraft?
    public var shouldPresentOnboarding: Bool {
        !hasCompletedOnboarding && (saved.isEmpty || onboardingDraft != nil)
    }
    public private(set) var resetID = UUID()
    public let owner: PreferenceOwner
    private let defaults: UserDefaults
    private let key: String
    private struct LegacySnapshot: Codable { let saved: [RepoPreview]; let interests: [String] }
    private struct Snapshot: Codable {
        let saved: [RepoPreview]
        let profile: DeveloperProfile
        let onboardingVersion: Int
        let disposition: OnboardingDisposition?
        let draft: OnboardingDraft?
        let sourceRows: [String: SavedSourceRecord]?
        let skippedSlugs: [String]?
        var malformedSourceRows = false
        enum CodingKeys: String, CodingKey { case saved, profile, onboardingVersion, disposition, draft, sourceRows, skippedSlugs }
        init(saved: [RepoPreview], profile: DeveloperProfile, onboardingVersion: Int,
             disposition: OnboardingDisposition?, draft: OnboardingDraft?, sourceRows: [String: SavedSourceRecord], skippedSlugs: [String]?) {
            self.saved = saved; self.profile = profile; self.onboardingVersion = onboardingVersion
            self.disposition = disposition; self.draft = draft; self.sourceRows = sourceRows; self.skippedSlugs = skippedSlugs
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            saved = try c.decode([RepoPreview].self, forKey: .saved)
            profile = try c.decode(DeveloperProfile.self, forKey: .profile)
            onboardingVersion = try c.decode(Int.self, forKey: .onboardingVersion)
            disposition = try c.decodeIfPresent(OnboardingDisposition.self, forKey: .disposition)
            draft = try c.decodeIfPresent(OnboardingDraft.self, forKey: .draft)
            skippedSlugs = try c.decodeIfPresent([String].self, forKey: .skippedSlugs)
            do { sourceRows = c.contains(.sourceRows) ? try c.decode([String: SavedSourceRecord].self, forKey: .sourceRows) : nil }
            catch { sourceRows = nil; malformedSourceRows = true }
        }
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
            skippedSlugs = Set((snapshot.skippedSlugs ?? []).map { $0.lowercased() })
            restoreSourceRows(snapshot.sourceRows, malformed: snapshot.malformedSourceRows)
            if saved.count != snapshot.saved.count { persist() }
        } else if owner == .guest, defaults.data(forKey: key) == nil,
                  let old = defaults.data(forKey: "gittok.folio.preferences.v1"),
                  let legacy = try? JSONDecoder().decode(LegacySnapshot.self, from: old) {
            saved = Self.uniqueSaved(legacy.saved)
            // Preserve ambiguous old defaults for review without claiming user intent.
            profile = DeveloperProfile(domains: legacy.interests)
            restoreSourceRows(nil, malformed: false)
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
    public func skip(_ repo: RepoPreview) {
        let key = repo.slug.lowercased()
        guard !key.isEmpty else { return }
        skippedSlugs.insert(key)
        persist()
    }
    public func unskip(_ slug: String) {
        skippedSlugs.remove(slug.lowercased())
        persist()
    }
    public func resetSkipped() {
        guard !skippedSlugs.isEmpty else { return }
        skippedSlugs = []
        persist()
    }
    public func applyRemoteProfile(_ remote: APIProfile) {
        guard !remote.isEmpty else { return }
        profile = DeveloperProfile(apiProfile: remote)
        hasCompletedOnboarding = true
        onboardingDisposition = .completed
        persist()
    }
    public func mergeRemoteSaved(_ remote: [RepoPreview]) {
        guard !remote.isEmpty else { return }
        var changed = false
        for repo in remote where repo.presentation != SourceCopyPresentation.held && savedIndex(for: repo) == nil {
            saved.append(repo)
            sourceRecords[repo.savedIdentity] = SavedSourceRecord(address: repo.slug.lowercased(), fingerprint: PreviewEvidenceIdentity.digest(repo))
            changed = true
        }
        if changed { persist() }
    }
    public func isSaved(_ repo: RepoPreview) -> Bool { savedIndex(for: repo) != nil }
    public func toggleSaved(_ repo: RepoPreview) {
        if let index = savedIndex(for: repo) {
            sourceRecords.removeValue(forKey: saved[index].savedIdentity); saved.remove(at: index)
        } else {
            guard repo.presentation != SourceCopyPresentation.held else { return }
            saved.append(repo)
            sourceRecords[repo.savedIdentity] = SavedSourceRecord(address: repo.slug.lowercased(), fingerprint: PreviewEvidenceIdentity.digest(repo))
        }
        persist()
    }
    /// Cards may use a saved snapshot; a freshly fetched detail replaces that snapshot.
    public func updateSaved(_ repo: RepoPreview) {
        guard repo.presentation != SourceCopyPresentation.held, let index = savedIndex(for: repo), !sourceIsHeld(saved[index]) else { return }
        // Do not let a legacy response erase the identity learned from GitHub.
        guard saved[index].savedGitHubID == nil || repo.savedGitHubID != nil else { return }
        replaceSaved(at: index, with: repo)
        persist()
    }
    /// Compare exact paid bytes, never an informational receipt reason or a reused slug alone.
    func withdrawPaidSnapshot(_ accepted: PaidWalkthroughPresentation, source: RepoPreview?) {
        guard owner == accepted.identity.owner else { return }
        if let held = saved.first(where: { row in
            sourceIsHeld(row) && sourceRecords[row.savedIdentity]?.paidFingerprint == accepted.fingerprint
                && (accepted.identity.githubID == nil || row.githubId == nil || row.githubId.flatMap(UInt64.init(exactly:)) == accepted.identity.githubID)
        }) {
            sourceRecords[held.savedIdentity]?.paidFingerprint = nil
            persist(); return
        }
        guard let index = saved.firstIndex(where: { candidate in
            candidate.isWalkthrough && PreviewEvidenceIdentity.digest(candidate) == accepted.fingerprint
                && (accepted.identity.githubID == nil || candidate.githubId == nil || candidate.githubId.flatMap(UInt64.init(exactly:)) == accepted.identity.githubID)
        }) else { return }
        let old = saved[index]
        if let source, !source.isWalkthrough,
           source.slug.caseInsensitiveCompare(old.slug) == .orderedSame,
           (old.savedGitHubID == nil || source.savedGitHubID == old.savedGitHubID),
           (accepted.identity.githubID == nil || source.githubId.flatMap(UInt64.init(exactly:)) == accepted.identity.githubID) {
            replaceSaved(at: index, with: source)
        } else { sourceRecords.removeValue(forKey: old.savedIdentity); saved.remove(at: index) }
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
        saved = []; sourceRecords = [:]; skippedSlugs = []; profile = DeveloperProfile(); onboardingDraft = nil; hasCompletedOnboarding = false; onboardingDisposition = .notStarted; resetID = UUID()
        persist()
    }
    private func persist() {
        let skipped = skippedSlugs.isEmpty ? nil : Array(skippedSlugs).sorted()
        if let data = try? snapshotEncoder.encode(Snapshot(saved: saved, profile: profile, onboardingVersion: hasCompletedOnboarding ? 1 : 0, disposition: onboardingDisposition, draft: onboardingDraft, sourceRows: sourceRecords, skippedSlugs: skipped)) { defaults.set(data, forKey: key); savedPersistenceFailed = false } else { savedPersistenceFailed = true }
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
