import Foundation

/// An immutable historical binding, not proof of current selection or permission to replace it.
struct WalkthroughAdviceRequest: Equatable, Sendable {
    let action: WalkthroughActionIdentity
    let target: WalkthroughSuccessorRequest
    let knownGitHubID: UInt64?
    init(saved: StoredWalkthroughIntent, source: RepoPreview) throws {
        try self.init(saved: saved, source: WalkthroughSourceIdentity(adviceSource: source, request: saved.request))
    }
    init(saved: StoredWalkthroughIntent, source: WalkthroughSourceIdentity) throws {
        guard let receipt = saved.receiptID, let id = source.githubID, id > 0,
              source.slug == saved.request.owner + "/" + saved.request.name else { throw WalkthroughIntentError.invalidIdentity }
        action = WalkthroughActionIdentity(selection: WalkthroughSelection(scope: saved.scope, request: saved.request), key: saved.key)
        target = try WalkthroughSuccessorRequest(predecessorReceiptID: receipt.rawValue, expectedGitHubID: UInt64(id))
        knownGitHubID = saved.githubID
    }
}
enum WalkthroughAdviceDecision: String, Sendable { case eligible, refused }
enum WalkthroughAdviceState: String, Sendable {
    case queued, reading, writing, reviewing, ready, failed, interrupted, expired, cancelled, unavailable
    var pending: Bool { [.queued, .reading, .writing, .reviewing].contains(self) }
}
enum WalkthroughAdviceAvailabilityState: String, Sendable {
    case queued, reading, writing, reviewing, failed, interrupted, cancelled, unavailable, unverified
}
enum WalkthroughAdviceReason: String, Sendable {
    case eligible, unsupportedPredecessor = "unsupported_predecessor", priorActive = "prior_active"
    case accountingUnresolved = "accounting_unresolved", priorDraining = "prior_draining", targetCooldown = "target_cooldown"
    case admissionLimited = "admission_limited", sourceUnverified = "source_unverified", targetUnverified = "target_unverified", useExisting = "use_existing"
    case successorExists = "successor_exists"
}
enum WalkthroughAdviceOutcomeReason: String, Sendable {
    case none = "", interrupted, legacyArtifactMissing = "legacy_artifact_missing", sourceUnavailable = "source_unavailable"
    case identityWithheld = "identity_withheld", generationFailed = "generation_failed", providerOutcomeUnknown = "provider_outcome_unknown"
    case queueExpired = "queue_expired", artifactExpired = "artifact_expired", receiptExpired = "receipt_expired"
    case artifactUnavailable = "artifact_unavailable", cancelled, budgetExhausted = "budget_exhausted", storageCapacityExhausted = "storage_capacity_exhausted"
    case targetIdentityChanged = "target_identity_changed"
}
struct WalkthroughAdviceAvailability: Sendable {
    let state: WalkthroughAdviceAvailabilityState
    // Validated against outcome reasons plus artifact_not_checked; separate from durable outcome.
    let reason: String
}
struct WalkthroughAdvicePredecessor: Sendable {
    let id: WalkthroughReceiptID
    let durableState: WalkthroughAdviceState
    let durableReason: WalkthroughAdviceOutcomeReason
    let githubID: UInt64?
    let retryUntil: Int64?
    let availability: WalkthroughAdviceAvailability
}
/// Complete origin payload evidence only. No initializer can rebind arbitrary data to an action.
struct VerifiedWalkthroughAdvice: Sendable {
    let request: WalkthroughAdviceRequest
    let dispatchedAt: Int64
    let decision: WalkthroughAdviceDecision
    let reason: WalkthroughAdviceReason
    let predecessor: WalkthroughAdvicePredecessor
    fileprivate init(completion: BoundedResponse.AdviceCompletion, decision: WalkthroughAdviceDecision,
                     reason: WalkthroughAdviceReason, predecessor: WalkthroughAdvicePredecessor) {
        request = completion.request; dispatchedAt = completion.dispatchedAt
        self.decision = decision; self.reason = reason; self.predecessor = predecessor
    }
}
enum WalkthroughAdviceDecoder {
    static func decode(_ completion: BoundedResponse.AdviceCompletion) throws -> VerifiedWalkthroughAdvice {
        do { return try checked(completion) } catch { throw APIError.invalidResponse }
    }
    private typealias Members = [String: ReceiptJSONDocument.Value]
    private static func object(_ value: ReceiptJSONDocument.Value, required: Set<String>, optional: Set<String> = []) throws -> Members {
        let keys = Set(value.members.map(\.key))
        guard value.kind == .object, !value.ambiguousKeys, keys.count == value.members.count,
              required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else { throw APIError.invalidResponse }
        return Dictionary(uniqueKeysWithValues: value.members.map { ($0.key, $0.value) })
    }
    private static func string(_ members: Members, _ key: String) throws -> String {
        guard let value = members[key], value.kind == .string, let text = value.text else { throw APIError.invalidResponse }
        return text
    }
    private static func positive(_ value: ReceiptJSONDocument.Value?) throws -> UInt64 {
        guard let value, let id = ReceiptWireValidation.integer(value), id > 0 else { throw APIError.invalidResponse }
        return UInt64(id)
    }
    private static func checked(_ completion: BoundedResponse.AdviceCompletion) throws -> VerifiedWalkthroughAdvice {
        guard completion.response.statusCode == 200, completion.data.count <= 2048 else { throw APIError.invalidResponse }
        let root = try object(ReceiptJSONDocument.parse(completion.data),
                              required: ["version", "owner", "name", "expected_github_id", "decision", "reason", "predecessor"])
        guard let version = root["version"], ReceiptWireValidation.integer(version) == 1,
              let decision = WalkthroughAdviceDecision(rawValue: try string(root, "decision")),
              let reason = WalkthroughAdviceReason(rawValue: try string(root, "reason")),
              (decision == .eligible) == (reason == .eligible), let rawPredecessor = root["predecessor"] else { throw APIError.invalidResponse }
        let predecessor = try object(rawPredecessor, required: ["id", "durable_state", "durable_reason", "availability"], optional: ["github_id", "retry_until"])
        let owner = try string(root, "owner"), name = try string(root, "name")
        let route = try WalkthroughRequest(RepoAddress(owner + "/" + name))
        let request = completion.request
        let target = try WalkthroughSuccessorRequest(predecessorReceiptID: string(predecessor, "id"), expectedGitHubID: positive(root["expected_github_id"]))
        guard route.owner == owner, route.name == name, route.sameRoute(as: request.action.request), target == request.target,
              let state = WalkthroughAdviceState(rawValue: try string(predecessor, "durable_state")),
              let outcomeReason = WalkthroughAdviceOutcomeReason(rawValue: try string(predecessor, "durable_reason")),
              let rawAvailability = predecessor["availability"] else { throw APIError.invalidResponse }
        let githubID = try predecessor["github_id"].map { try positive($0) }
        if let known = request.knownGitHubID { guard githubID == known else { throw APIError.invalidResponse } }
        if let asserted = request.action.request.successor?.expectedGitHubID, let githubID {
            guard asserted == githubID else { throw APIError.invalidResponse }
        }
        let retryUntil = try predecessor["retry_until"].map { _ in try ReceiptWireValidation.milliseconds(string(predecessor, "retry_until")) }
        // The shared scanner retains root/immediate-child members. Reparse only this
        // bounded nested object; do not increase retained depth for ordinary receipt bodies.
        let availability = try object(ReceiptJSONDocument.parse(completion.data.subdata(in: rawAvailability.range)), required: ["state", "reason"])
        guard let availabilityState = WalkthroughAdviceAvailabilityState(rawValue: try string(availability, "state")) else { throw APIError.invalidResponse }
        let availabilityReason = try string(availability, "reason")
        switch (availabilityState, availabilityReason) {
        case (.unverified, "artifact_not_checked"):
            guard state == .ready else { throw APIError.invalidResponse }
        case (.unavailable, "receipt_expired"): break
        case (.unavailable, "cancelled") where state == .ready: break
        default:
            guard availabilityState.rawValue == state.rawValue, availabilityReason == outcomeReason.rawValue else { throw APIError.invalidResponse }
        }
        if decision == .eligible {
            guard !state.pending, state != .ready, outcomeReason != .providerOutcomeUnknown else { throw APIError.invalidResponse }
        }
        if reason == .useExisting {
            guard state == .ready, githubID == target.expectedGitHubID else { throw APIError.invalidResponse }
        }
        return VerifiedWalkthroughAdvice(completion: completion, decision: decision, reason: reason,
            predecessor: WalkthroughAdvicePredecessor(id: target.predecessorReceiptID, durableState: state, durableReason: outcomeReason,
                githubID: githubID, retryUntil: retryUntil, availability: WalkthroughAdviceAvailability(state: availabilityState, reason: availabilityReason)))
    }
}
