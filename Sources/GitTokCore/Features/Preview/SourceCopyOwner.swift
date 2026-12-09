import Foundation

/// A bookmark locator, not cached presentation or paid execution authority.
public struct SavedSourceOrigin: Hashable, Sendable {
    let preferences: UUID
    public let savedIdentity: String
    public let incarnation: UUID
    public let address: RepoAddress
    public let githubID: Int64?
    let fingerprint: String?
    let importedHold: UUID?
}

enum SourceCopyPresentation {
    static let held = "source-check-required"
    static func bookmark(_ repo: RepoPreview) -> RepoPreview {
        RepoPreview(presentation: held, media: nil, fit: nil, signals: nil, id: repo.id,
                    githubId: repo.githubId, owner: repo.owner, name: repo.name, slug: repo.slug,
                    kind: "other", language: nil, headline: nil,
                    description: "Check sources to view this saved project.", githubUrl: "https://github.com/" + repo.slug,
                    license: nil, metrics: nil, sections: nil, sourceContext: nil,
                    kindEvidenceStatus: nil, evidenceMode: nil)
    }
}

struct SavedSourceRecord: Codable {
    var incarnation = UUID()
    var address: String
    var fingerprint: String?
    var hold: UUID?
    var paidFingerprint: String?
}

/// Source presentation policy only; no request dispatch or paid intent authority.
@MainActor public final class SourceCopyOwner {
    private let id = UUID()
    private let preferences: DiscoveryPreferences
    private let isCurrent: @MainActor () -> Bool
    private var ordinal: UInt64 = 0
    struct Identity {
        let githubID: Int64?
        let address: String
        let fingerprint: String?
        func matches(_ other: Identity) -> Bool {
            if let githubID { return other.githubID == githubID }
            return other.githubID == nil && address == other.address && fingerprint != nil && fingerprint == other.fingerprint
        }
    }
    private final class Consumer {
        let id = UUID()
        weak var store: DetailStore?
        let origin: SavedSourceOrigin?
        var address: RepoAddress?
        var identity: Identity?
        var success: UInt64 = 0
        var barrier: UInt64 = 0
        var active: UUID?
        var publication: Ticket?
        init(_ store: DetailStore, origin: SavedSourceOrigin?) { self.store = store; self.origin = origin }
    }
    private struct RowOrder {
        let base: UUID?
        var success: UInt64 = 0
        var barrier: UInt64 = 0
    }
    private var consumers: [ObjectIdentifier: Consumer] = [:]
    private var rows: [UUID: RowOrder] = [:]
    private var current: Bool { isCurrent() && preferences.ownsSourceCopies(id) }
    public init(preferences: DiscoveryPreferences, isCurrent: @escaping @MainActor () -> Bool = { true }) {
        self.preferences = preferences; self.isCurrent = isCurrent
        preferences.claimSourceCopies(id)
    }
    func retainedIdentity(for store: DetailStore) -> Identity? { consumers[ObjectIdentifier(store)]?.identity }
    @discardableResult func register(_ store: DetailStore, origin: SavedSourceOrigin? = nil,
                                    retainedSource: RepoPreview? = nil, previousIdentity: Identity? = nil) -> Bool {
        prune()
        guard current, origin.map(preferences.matchesSourceOrigin) ?? true else { return false }
        if let old = consumers[ObjectIdentifier(store)], old.origin == origin { return true }
        guard consumers.count < 256 else { return false }
        let consumer = Consumer(store, origin: origin)
        consumer.identity = retainedSource.map(identity) ?? previousIdentity ?? origin.map(identity)
        consumers[ObjectIdentifier(store)] = consumer
        if let origin, origin.importedHold != nil { store.holdSourceCopy() }
        return true
    }
    func unregister(_ store: DetailStore) { consumers.removeValue(forKey: ObjectIdentifier(store)); prune() }
    private func prune() {
        consumers = consumers.filter { $0.value.store != nil }
        let retained = Set(preferences.savedSourceOrigins.map(\.incarnation))
        rows = rows.filter { retained.contains($0.key) }
    }
    private func identity(_ origin: SavedSourceOrigin) -> Identity {
        Identity(githubID: origin.githubID, address: origin.address.slug.lowercased(), fingerprint: origin.fingerprint)
    }
    private func identity(_ preview: RepoPreview) -> Identity {
        Identity(githubID: preview.githubId.flatMap { $0 > 0 ? $0 : nil }, address: preview.slug.lowercased(), fingerprint: PreviewEvidenceIdentity.digest(preview))
    }
    final class Ticket {
        fileprivate let id = UUID()
        fileprivate let owner: UUID
        fileprivate let consumer: UUID
        fileprivate let ordinal: UInt64
        fileprivate let sourceIdentity: Identity?
        fileprivate let recipients: Set<UUID>
        fileprivate let saved: [SavedSourceOrigin]
        fileprivate let positiveSaved: [SavedSourceOrigin]
        fileprivate let bases: [UUID: UUID]
        fileprivate let live: @MainActor () -> Bool
        fileprivate var consumed = false
        fileprivate var publicationOrigin: SavedSourceOrigin?
        fileprivate var publishedRows: [UUID: SavedSourceOrigin] = [:]
        fileprivate init(owner: UUID, consumer: UUID, ordinal: UInt64, sourceIdentity: Identity?, recipients: Set<UUID>,
                         saved: [SavedSourceOrigin], positiveSaved: [SavedSourceOrigin], bases: [UUID: UUID], live: @escaping @MainActor () -> Bool) {
            self.owner = owner; self.consumer = consumer; self.ordinal = ordinal; self.sourceIdentity = sourceIdentity; self.recipients = recipients
            self.saved = saved; self.positiveSaved = positiveSaved; self.bases = bases; self.live = live
        }
    }
    func begin(_ store: DetailStore, address: RepoAddress, retained: RepoPreview?,
               isCurrent: @escaping @MainActor () -> Bool = { true }) -> Ticket? {
        prune()
        guard current, isCurrent(), let consumer = consumers[ObjectIdentifier(store)],
              consumer.origin.map(preferences.matchesSourceOrigin) ?? true,
              consumer.origin.map({ $0.address == address }) ?? true, ordinal < UInt64.max else { return nil }
        if let old = consumer.address, old != address {
            // The old consumer incarnation cannot target a newly loaded route.
            consumers.removeValue(forKey: ObjectIdentifier(store))
            guard register(store) else { return nil }
            return begin(store, address: address, retained: nil, isCurrent: isCurrent)
        }
        consumer.address = address
        if consumer.identity == nil, let retained, retained.presentation != SourceCopyPresentation.held { consumer.identity = identity(retained) }
        ordinal += 1
        let targets = Set(consumers.values.filter { candidate in
            candidate.id == consumer.id || (consumer.identity.flatMap { known in candidate.identity.map(known.matches) } ?? false)
        }.map(\.id))
        let saved = preferences.savedSourceOrigins.filter { candidate in
            consumer.origin?.incarnation == candidate.incarnation || consumer.identity?.matches(identity(candidate)) == true
        }
        // Same-route candidates grant no negative authority. Only a successful response
        // can select their compatible identity, and only their dispatch-time incarnation/base.
        let positiveSaved = preferences.savedSourceOrigins.filter { candidate in
            candidate.address.slug.lowercased() == address.slug.lowercased() || saved.contains(where: { $0.incarnation == candidate.incarnation })
        }
        var bases: [UUID: UUID] = [:]
        for origin in positiveSaved {
            if rows[origin.incarnation] == nil { rows[origin.incarnation] = RowOrder(base: origin.importedHold) }
            if let base = rows[origin.incarnation]?.base { bases[origin.incarnation] = base }
        }
        let ticket = Ticket(owner: id, consumer: consumer.id, ordinal: ordinal, sourceIdentity: consumer.identity, recipients: targets, saved: saved, positiveSaved: positiveSaved, bases: bases, live: isCurrent)
        consumer.active = ticket.id
        if let origin = consumer.origin, preferences.savedSourceOrigins.contains(where: { $0.incarnation == origin.incarnation && $0.importedHold != nil }) {
            store.holdSourceCopy()
        }
        return ticket
    }
    private func consumer(_ ticket: Ticket) -> Consumer? {
        guard current, ticket.owner == id, !ticket.consumed, ticket.live(),
              let consumer = consumers.values.first(where: { $0.id == ticket.consumer }), consumer.active == ticket.id,
              consumer.origin.map(preferences.matchesSourceOrigin) ?? true else { return nil }
        return consumer
    }
    private func rowMatches(_ origin: SavedSourceOrigin, ticket: Ticket) -> Bool {
        preferences.matchesSourceOrigin(origin) && rows[origin.incarnation]?.base == ticket.bases[origin.incarnation]
    }
    private func publicationCurrent(_ ticket: Ticket, consumer: Consumer) -> Bool {
        guard current, ticket.live(), consumer.active == ticket.id,
              consumers.values.contains(where: { $0 === consumer }), consumer.success == ticket.ordinal,
              ticket.ordinal > consumer.barrier,
              ticket.publicationOrigin.map(preferences.matchesSourceOrigin) ?? true else { return false }
        return ticket.publishedRows.values.allSatisfy {
            preferences.matchesSourceOrigin($0) && ticket.ordinal > (rows[$0.incarnation]?.barrier ?? 0)
        }
    }
    private func commitRow(_ updated: SavedSourceOrigin, replacing origin: SavedSourceOrigin, ticket: Ticket) {
        var state = rows[origin.incarnation] ?? RowOrder(base: updated.importedHold)
        if updated.incarnation != origin.incarnation { state = RowOrder(base: updated.importedHold) }
        state.success = ticket.ordinal; rows[updated.incarnation] = state
        ticket.publishedRows[origin.incarnation] = updated
        if ticket.publicationOrigin?.incarnation == origin.incarnation { ticket.publicationOrigin = updated }
    }
    func succeeded(_ ticket: Ticket, preview: RepoPreview) -> Bool {
        // Reject the local marker before changing success ordinals or any hold.
        guard preview.presentation != SourceCopyPresentation.held, let consumer = consumer(ticket) else { return false }
        let resultIdentity = identity(preview)
        let differentID = consumer.identity?.githubID.map { old in resultIdentity.githubID.map { $0 != old } ?? false } ?? false
        guard differentID || ticket.ordinal > consumer.barrier else { return false }
        let matchingSaved = ticket.saved.filter { origin in
            if let githubID = origin.githubID { return resultIdentity.githubID == githubID }
            return origin.address.slug.lowercased() == resultIdentity.address
        }
        for origin in matchingSaved where rowMatches(origin, ticket: ticket) {
            if let state = rows[origin.incarnation], ticket.ordinal <= state.barrier { return false }
        }
        ticket.consumed = true; ticket.publicationOrigin = consumer.origin
        consumer.success = ticket.ordinal; consumer.identity = resultIdentity; consumer.publication = ticket
        if differentID { consumer.barrier = 0 }
        for origin in matchingSaved {
            guard publicationCurrent(ticket, consumer: consumer) else { return false }
            guard rowMatches(origin, ticket: ticket), let state = rows[origin.incarnation], ticket.ordinal > state.barrier else { continue }
            let admitted = preferences.recoverSource(origin, preview: preview, mayApply: {
                self.publicationCurrent(ticket, consumer: consumer) && self.rowMatches(origin, ticket: ticket)
                    && ticket.ordinal > (self.rows[origin.incarnation]?.barrier ?? 0)
            }, didCommit: { self.commitRow($0, replacing: origin, ticket: ticket) })
            if !admitted { return false }
        }
        return publicationCurrent(ticket, consumer: consumer)
    }
    /// The actual source-to-Saved publication supplies its dispatch ordinal; arbitrary saves cannot.
    func updateSavedSource(_ store: DetailStore, preview: RepoPreview, preferences target: DiscoveryPreferences) {
        guard target === preferences, let consumer = consumers[ObjectIdentifier(store)],
              let ticket = consumer.publication, publicationCurrent(ticket, consumer: consumer),
              PreviewEvidenceIdentity.digest(preview) == consumer.identity?.fingerprint,
              let origin = (Array(ticket.publishedRows.values) + ticket.positiveSaved).first(where: { origin in
                  guard self.rowMatches(origin, ticket: ticket) else { return false }
                  if let githubID = origin.githubID { return preview.githubId == githubID }
                  return origin.address.slug.lowercased() == preview.slug.lowercased()
                      && (consumer.origin?.incarnation == origin.incarnation
                          || ticket.sourceIdentity?.fingerprint == origin.fingerprint && origin.fingerprint != nil)
              }) else { return }
        _ = preferences.recoverSource(origin, preview: preview, preservePaid: false, mayApply: {
            self.publicationCurrent(ticket, consumer: consumer) && self.rowMatches(origin, ticket: ticket)
                && ticket.ordinal > (self.rows[origin.incarnation]?.barrier ?? 0)
                && ticket.ordinal >= (self.rows[origin.incarnation]?.success ?? 0)
        }, didCommit: { self.commitRow($0, replacing: origin, ticket: ticket) })
    }
    @discardableResult func denied(_ ticket: Ticket) -> Bool {
        guard consumer(ticket) != nil else { return false }
        ticket.consumed = true
        for origin in ticket.saved {
            guard current else { return false }
            guard rowMatches(origin, ticket: ticket), var state = rows[origin.incarnation], state.success <= ticket.ordinal else { continue }
            state.barrier = max(state.barrier, ticket.ordinal); rows[origin.incarnation] = state
            _ = preferences.holdSource(origin, mayApply: {
                self.current && self.rowMatches(origin, ticket: ticket)
                    && (self.rows[origin.incarnation]?.success ?? 0) <= ticket.ordinal
            })
        }
        for recipient in Array(consumers.values) {
            guard current else { return false }
            guard ticket.recipients.contains(recipient.id), recipient.success <= ticket.ordinal,
                  recipient.id == ticket.consumer || ticket.sourceIdentity.flatMap({ known in recipient.identity.map(known.matches) }) == true,
                  let store = recipient.store, consumers[ObjectIdentifier(store)] === recipient,
                  recipient.origin.map(preferences.matchesSourceOrigin) ?? true else { continue }
            recipient.barrier = max(recipient.barrier, ticket.ordinal)
            store.holdSourceCopy()
        }
        return current && ticket.live()
    }
}
