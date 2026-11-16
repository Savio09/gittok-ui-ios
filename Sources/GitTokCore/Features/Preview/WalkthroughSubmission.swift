import Foundation

enum WalkthroughSubmissionError: Error, Equatable { case invalidBinding, invalidPhase }

/// A recorded local transition is not permission to dispatch or to replace this action.
struct RecordedWalkthroughSubmission: Sendable, Equatable {
    let scope: WalkthroughScope
    let request: WalkthroughRequest
    let key: WalkthroughActionKey
    let phase: WalkthroughActionPhase
    let replayUntil: Int64
    let wallHighWater: Int64
}
enum WalkthroughSubmissionStatus: Sendable, Equatable {
    case recorded(RecordedWalkthroughSubmission)
    // Refusals expose the checked baseline/committed watermark, not dispatch permission.
    case expired(wallHighWater: Int64)
    case clockRollback(wallHighWater: Int64)
}

/// Only the file adapter consumes candidates; actor callers receive the status after acknowledgement.
struct IntentSubmissionTransition {
    let candidate: IntentSnapshot?
    let status: WalkthroughSubmissionStatus
}
extension IntentSnapshot {
    func preparingSubmission(scope: WalkthroughScope, request: WalkthroughRequest, key: WalkthroughActionKey,
                             now: Int64) throws -> IntentSubmissionTransition {
        try validate()
        guard let index = records.firstIndex(where: {
            $0.current && $0.scope == scope.digest && $0.owner == request.owner && $0.name == request.name && $0.key == key.rawValue
        }) else { throw WalkthroughSubmissionError.invalidBinding }
        let row = records[index]
        guard try row.storedRequest == request else { throw WalkthroughSubmissionError.invalidBinding }
        guard row.phase == .prepared || row.phase == .possiblySubmitted else { throw WalkthroughSubmissionError.invalidPhase }
        // Exhaustion refuses even no-op submission preparation, while reads remain available.
        let (next, overflow) = sequence.addingReportingOverflow(1)
        guard !overflow else { throw WalkthroughIntentError.arithmeticOverflow }
        let observed = max(wallHighWater, now)
        let phase: WalkthroughActionPhase
        let status: WalkthroughSubmissionStatus
        if observed >= row.replayUntil {
            phase = row.phase // Expiry does not resolve an unknown outcome or create a terminal receipt.
            status = .expired(wallHighWater: observed)
        } else if now < wallHighWater {
            return IntentSubmissionTransition(candidate: nil, status: .clockRollback(wallHighWater: wallHighWater))
        } else {
            phase = .possiblySubmitted
            status = .recorded(try RecordedWalkthroughSubmission(
                scope: scope, request: row.storedRequest,
                key: WalkthroughActionKey(row.key), phase: phase, replayUntil: row.replayUntil, wallHighWater: observed))
        }
        guard observed != wallHighWater || phase != row.phase else {
            return IntentSubmissionTransition(candidate: nil, status: status)
        }
        var candidate = self
        candidate.records[index].phase = phase
        candidate.wallHighWater = observed; candidate.sequence = next; candidate.checksum = nil
        try candidate.validate()
        _ = try IntentSnapshotCodec.reservation(for: candidate)
        return IntentSubmissionTransition(candidate: candidate, status: status)
    }
}
