import Foundation

/// Exact authority for one accepted paid presentation; never a current-visibility claim.
struct WalkthroughAcceptedIdentity: Sendable, Equatable {
    let action: WalkthroughActionIdentity
    let receiptID: WalkthroughReceiptID
    let githubID: UInt64?
    let owner: PreferenceOwner
}
struct WalkthroughWithdrawal: Sendable {
    let action: WalkthroughActionIdentity
    let receiptID: WalkthroughReceiptID
    let githubID: UInt64?
    let owner: PreferenceOwner

    func matches(_ accepted: WalkthroughAcceptedIdentity) -> Bool {
        action == accepted.action && receiptID == accepted.receiptID && owner == accepted.owner
            && (githubID == nil || accepted.githubID == nil || githubID == accepted.githubID)
    }
}
struct PaidWalkthroughPresentation {
    let identity: WalkthroughAcceptedIdentity
    let fingerprint: String
    let token: UUID
}

/// Shared by publication and bounded Saved comparisons; never computed in a view body.
enum PreviewEvidenceIdentity {
    static func digest(_ preview: RepoPreview) -> String? {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(preview) else { return nil }
        return IntentEncoding.digest(data)
    }
}

public struct PreviewPublication: Equatable, Sendable {
    public let revision: UUID
    enum Cause: Sendable { case initial, source, accepted, suspension, identityProjection, withdrawal, sourceDenial }
    let cause: Cause
    init(_ cause: Cause) { revision = UUID(); self.cause = cause }
}
