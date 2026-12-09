import Foundation

enum WalkthroughReceiptError: Error, Equatable {
    case invalidBinding, conflictingReceipt, conflictingGitHubID, conflictingState
}
enum WalkthroughReceiptOrigin: Sendable { case postResponse, receiptGET }

/// A later reviewed wire mapper must distinguish durable invalidation from transient visibility failure.
enum WalkthroughReceiptDisposition: Sendable, CaseIterable {
    case probe, queued, reading, writing, reviewing, publishing, ready, failed, interrupted, expired, cancelled
    case concreteUnavailable, transientUnavailable, unknownWireState, identityOnly

    var storedState: WalkthroughActionState? {
        switch self {
        case .probe: .probe
        case .queued: .queued
        case .reading: .reading
        case .writing: .writing
        case .reviewing: .reviewing
        case .publishing: .publishing
        case .ready: .ready
        case .failed: .failed
        case .interrupted: .interrupted
        case .expired: .expired
        case .cancelled: .cancelled
        case .concreteUnavailable: .unavailable
        case .transientUnavailable, .identityOnly: nil
        case .unknownWireState: .unknown
        }
    }
}
struct WalkthroughReceiptObservation: Sendable {
    let receiptID: WalkthroughReceiptID
    let origin: WalkthroughReceiptOrigin
    let disposition: WalkthroughReceiptDisposition
    let reason: WalkthroughReason?
    let retryUntil: Int64?
    let githubID: UInt64?

    init(identityOnly receiptID: WalkthroughReceiptID, origin: WalkthroughReceiptOrigin) {
        self.receiptID = receiptID; self.origin = origin; self.disposition = .identityOnly
        self.reason = nil; self.retryUntil = nil; self.githubID = nil
    }

    init(receiptID: WalkthroughReceiptID, origin: WalkthroughReceiptOrigin, disposition: WalkthroughReceiptDisposition,
         reason: String? = nil, retryUntil: Int64? = nil, githubID: UInt64? = nil) throws {
        guard disposition != .identityOnly, githubID == nil || (githubID! > 0 && githubID! <= UInt64(Int64.max)) else { throw WalkthroughIntentError.invalidIdentity }
        self.receiptID = receiptID; self.origin = origin; self.disposition = disposition
        self.reason = try reason.map(WalkthroughReason.init); self.retryUntil = retryUntil; self.githubID = githubID
    }
}
/// Storage acknowledgement only. Unknown/transient observations still require withholding presentation.
enum WalkthroughReceiptStatus: Sendable {
    case recorded(CapturedWalkthroughReceipt)
    case staleObservation
}
enum IntentReceiptStatus: Sendable {
    case recorded(StoredWalkthroughIntent)
    case staleObservation
}
struct IntentReceiptTransition {
    let candidate: IntentSnapshot?
    let status: IntentReceiptStatus
}
extension IntentSnapshot {
    func recordingReceipt(scope: WalkthroughScope, request: WalkthroughRequest, key: WalkthroughActionKey,
                          observation: WalkthroughReceiptObservation, now: Int64) throws -> IntentReceiptTransition {
        try validate()
        guard let index = records.firstIndex(where: {
            $0.scope == scope.digest && $0.owner == request.owner && $0.name == request.name && $0.key == key.rawValue
        }) else { throw WalkthroughReceiptError.invalidBinding }
        let row = records[index]
        guard try row.storedRequest == request else { throw WalkthroughReceiptError.invalidBinding }
        guard row.receiptID == nil || row.receiptID == observation.receiptID.rawValue else { throw WalkthroughReceiptError.conflictingReceipt }
        if let saved = row.githubID, let incoming = observation.githubID, saved != incoming { throw WalkthroughReceiptError.conflictingGitHubID }
        if let asserted = request.successor?.expectedGitHubID, let incoming = observation.githubID, asserted != incoming {
            throw WalkthroughReceiptError.conflictingGitHubID
        }
        var updated = row
        let incoming = observation.disposition.storedState
        if row.receiptID == nil {
            updated.receiptID = observation.receiptID.rawValue
            updated.state = incoming ?? .unknown
            updated.phase = updated.state!.isPending ? .receipt : .terminal
        } else if let incoming {
            if row.phase == .terminal, incoming != row.state {
                if row.state == .unknown {
                    // Quarantine is observation uncertainty, not a conclusively terminal server outcome.
                    guard observation.origin == .receiptGET, !incoming.isPending || row.current else {
                        return IntentReceiptTransition(candidate: nil, status: .staleObservation)
                    }
                    updated.state = incoming
                    updated.phase = incoming.isPending ? .receipt : .terminal
                } else if incoming.isPending {
                    return IntentReceiptTransition(candidate: nil, status: .staleObservation)
                } else if incoming == .unknown {
                    // Withhold presentation, but do not erase a known terminal disposition.
                } else if row.state == .ready, incoming == .unavailable || incoming == .expired {
                    updated.state = incoming
                } else { throw WalkthroughReceiptError.conflictingState }
            } else {
                updated.state = incoming
                updated.phase = incoming.isPending ? .receipt : .terminal
            }
        }
        // Identity-only capture cannot overwrite receipt metadata with absence.
        // A transient visibility observation still follows normal metadata semantics.
        if observation.disposition != .identityOnly {
            updated.reasonCode = observation.reason?.rawValue
            updated.githubID = row.githubID ?? observation.githubID
            if let retry = observation.retryUntil {
                updated.serverRetryUntil = min(row.serverRetryUntil ?? retry, retry)
                updated.replayUntil = min(row.replayUntil, updated.serverRetryUntil!)
            }
        }
        let observed = max(wallHighWater, now)
        let status = IntentReceiptStatus.recorded(try StoredWalkthroughIntent(row: updated, scope: scope, request: request, wallHighWater: observed))
        let rowChanged = try IntentEncoding.encode(row) != IntentEncoding.encode(updated)
        guard rowChanged || observed != wallHighWater else { return IntentReceiptTransition(candidate: nil, status: status) }
        let (next, overflow) = sequence.addingReportingOverflow(1)
        guard !overflow else { throw WalkthroughIntentError.arithmeticOverflow }
        var candidate = self
        candidate.records[index] = updated
        candidate.wallHighWater = observed; candidate.sequence = next; candidate.checksum = nil
        try candidate.validate()
        _ = try IntentSnapshotCodec.reservation(for: candidate)
        return IntentReceiptTransition(candidate: candidate, status: status)
    }
}
