import Foundation

extension IntentSnapshot {
    /// Dedicated verified-advice origin. Availability is never a durable outcome.
    func adviceRow(_ advice: VerifiedWalkthroughAdvice) throws -> Int {
        let action = advice.request.action
        guard let index = records.firstIndex(where: { $0.scope == action.scope.digest && $0.key == action.key.rawValue }),
              try records[index].storedRequest == action.request else { throw WalkthroughReceiptError.invalidBinding }
        let row = records[index]
        guard row.receiptID == advice.predecessor.id.rawValue,
              row.receiptID == advice.request.target.predecessorReceiptID.rawValue else { throw WalkthroughReceiptError.conflictingReceipt }
        if let known = row.githubID, advice.predecessor.githubID != known { throw WalkthroughReceiptError.conflictingGitHubID }
        if let asserted = action.request.successor?.expectedGitHubID, let incoming = advice.predecessor.githubID, asserted != incoming {
            throw WalkthroughReceiptError.conflictingGitHubID
        }
        return index
    }
    func recordingAdvice(_ advice: VerifiedWalkthroughAdvice, now: Int64) throws -> Self? {
        try validate()
        let index = try adviceRow(advice), row = records[index]
        guard !advice.predecessor.durableState.pending else { return nil }
        let incoming = WalkthroughActionState(rawValue: advice.predecessor.durableState.rawValue)!
        let expiryProjection = (row.state == .unavailable || row.state == .expired) && row.reasonCode == "receipt_expired"
            && advice.predecessor.availability.state == .unavailable && advice.predecessor.availability.reason == "receipt_expired"
        var updated = row
        if !expiryProjection {
            if row.phase == .terminal, row.state != incoming, row.state != .unknown,
               !(row.state == .ready && (incoming == .unavailable || incoming == .expired)) { throw WalkthroughReceiptError.conflictingState }
            updated.state = incoming; updated.phase = .terminal
            let reason = advice.predecessor.durableReason.rawValue
            updated.reasonCode = reason.isEmpty ? nil : reason
        }
        updated.githubID = row.githubID ?? advice.predecessor.githubID
        if let retry = advice.predecessor.retryUntil {
            updated.serverRetryUntil = min(row.serverRetryUntil ?? retry, retry)
            updated.replayUntil = min(row.replayUntil, updated.serverRetryUntil!)
        }
        let observed = max(wallHighWater, now)
        guard try IntentEncoding.encode(row) != IntentEncoding.encode(updated) || observed != wallHighWater else { return nil }
        let (next, overflow) = sequence.addingReportingOverflow(1)
        guard !overflow else { throw WalkthroughIntentError.arithmeticOverflow }
        var candidate = self
        candidate.records[index] = updated; candidate.sequence = next; candidate.wallHighWater = observed; candidate.checksum = nil
        try candidate.validate()
        _ = try IntentSnapshotCodec.reservation(for: candidate)
        return candidate
    }
}
