import Foundation

/// Private storage schema. Only future store transactions may publish candidates durably.
struct IntentRecord: Codable, Sendable {
    var scope: String, key: String, owner: String, name: String
    var requestVersion = 1
    var sequence: UInt64
    var createdAt: Int64, replayUntil: Int64
    var phase = WalkthroughActionPhase.prepared
    var receiptID: String?, state: WalkthroughActionState?, reasonCode: String?, serverRetryUntil: Int64?, githubID: UInt64?
    var current = true
    var predecessorKey: String?, predecessorReceiptID: String?, expectedGitHubID: UInt64?

    enum CodingKeys: String, CodingKey {
        case scope, key, owner, name, requestVersion, sequence, createdAt, replayUntil, phase
        case receiptID, state, reasonCode, serverRetryUntil, githubID, current
        case predecessorKey, predecessorReceiptID, expectedGitHubID
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(scope, forKey: .scope); try c.encode(key, forKey: .key)
        try c.encode(owner, forKey: .owner); try c.encode(name, forKey: .name)
        try c.encode(requestVersion, forKey: .requestVersion); try c.encode(sequence, forKey: .sequence)
        try c.encode(createdAt, forKey: .createdAt); try c.encode(replayUntil, forKey: .replayUntil)
        try c.encode(phase, forKey: .phase); try c.encode(current, forKey: .current)
        // encode (not encodeIfPresent) deliberately emits all five optional fields as null.
        try c.encode(receiptID, forKey: .receiptID); try c.encode(state, forKey: .state)
        try c.encode(reasonCode, forKey: .reasonCode); try c.encode(serverRetryUntil, forKey: .serverRetryUntil)
        try c.encode(githubID, forKey: .githubID)
        if requestVersion == 2 {
            try c.encode(predecessorKey, forKey: .predecessorKey)
            try c.encode(predecessorReceiptID, forKey: .predecessorReceiptID)
            try c.encode(expectedGitHubID, forKey: .expectedGitHubID)
        }
    }
    var storedRequest: WalkthroughRequest {
        get throws {
            let address = try RepoAddress(owner + "/" + name)
            switch requestVersion {
            case 1:
                guard predecessorKey == nil, predecessorReceiptID == nil, expectedGitHubID == nil else { throw WalkthroughIntentError.invalidSnapshot }
                return try WalkthroughRequest(address)
            case 2:
                guard let predecessorKey, let predecessorReceiptID, let expectedGitHubID else { throw WalkthroughIntentError.invalidSnapshot }
                _ = try WalkthroughActionKey(predecessorKey)
                return try WalkthroughRequest(address, successor: WalkthroughSuccessorRequest(predecessorReceiptID: predecessorReceiptID, expectedGitHubID: expectedGitHubID))
            default: throw WalkthroughIntentError.invalidSnapshot
            }
        }
    }
    func validate(snapshotSequence: UInt64, wallHighWater: Int64) throws {
        let request = try storedRequest
        _ = try WalkthroughActionKey(key)
        let (ceiling, overflow) = createdAt.addingReportingOverflow(IntentSnapshot.replayWindowMilliseconds)
        guard IntentEncoding.isDigest(scope), request.owner == owner, request.name == name,
              sequence > 0, sequence <= snapshotSequence,
              !overflow, replayUntil <= ceiling, createdAt <= wallHighWater,
              githubID == nil || (githubID! > 0 && githubID! <= UInt64(Int64.max)) else { throw WalkthroughIntentError.invalidSnapshot }
        if let asserted = request.successor?.expectedGitHubID, let githubID {
            guard receiptID != nil, githubID == asserted else { throw WalkthroughIntentError.invalidSnapshot }
        }
        if let receiptID { _ = try WalkthroughReceiptID(receiptID) }
        if let reasonCode { _ = try WalkthroughReason(reasonCode) }
        if let serverRetryUntil, replayUntil > serverRetryUntil { throw WalkthroughIntentError.invalidSnapshot }
        switch phase {
        case .prepared, .possiblySubmitted:
            guard receiptID == nil, state == nil, reasonCode == nil, serverRetryUntil == nil, current else { throw WalkthroughIntentError.invalidSnapshot }
        case .receipt:
            guard receiptID != nil, let state, state.isPending, current else { throw WalkthroughIntentError.invalidSnapshot }
        case .terminal:
            guard receiptID != nil, let state, !state.isPending else { throw WalkthroughIntentError.invalidSnapshot }
        }
    }
    var selectionID: String { scope + "/" + owner + "/" + name }
}

struct IntentSnapshot: Codable, Sendable {
    static let replayWindowMilliseconds: Int64 = 7 * 24 * 60 * 60 * 1000
    var schema = 1
    var storeID: String
    var sequence: UInt64 = 0
    var wallHighWater: Int64
    var records: [IntentRecord] = []
    var checksum: String?
    init(storeID: UUID, now: Int64) { self.storeID = storeID.uuidString; wallHighWater = now }

    /// Pure candidate construction, not admission acknowledgment or dispatch permission.
    /// Client wall time is only a best-effort ceiling; retained server keys remain authoritative.
    func preparing(scope: WalkthroughScope, request: WalkthroughRequest, key: WalkthroughActionKey, now: Int64) throws -> Self {
        try validate()
        if records.contains(where: { $0.scope == scope.digest && $0.owner == request.owner && $0.name == request.name && $0.current }) { return self }
        guard request.version == 1 else { throw WalkthroughIntentError.invalidIdentity }
        guard records.count < IntentSnapshotCodec.maximumRecords else { throw WalkthroughIntentError.capacity }
        guard now >= wallHighWater else { throw WalkthroughIntentError.invalidSnapshot }
        let (next, sequenceOverflow) = sequence.addingReportingOverflow(1)
        let (deadline, timeOverflow) = now.addingReportingOverflow(Self.replayWindowMilliseconds)
        guard !sequenceOverflow, !timeOverflow else { throw WalkthroughIntentError.arithmeticOverflow }
        var candidate = self
        candidate.sequence = next; candidate.wallHighWater = now; candidate.checksum = nil
        candidate.records.append(IntentRecord(scope: scope.digest, key: key.rawValue, owner: request.owner, name: request.name, sequence: next, createdAt: now, replayUntil: deadline))
        try candidate.validate()
        _ = try IntentSnapshotCodec.reservation(for: candidate)
        return candidate
    }
    func validate() throws {
        guard schema == 1, let uuid = UUID(uuidString: storeID), uuid.uuidString == storeID,
              records.count <= IntentSnapshotCodec.maximumRecords,
              !records.isEmpty || sequence == 0 else { throw WalkthroughIntentError.invalidSnapshot }
        var keys = Set<String>(), selections = Set<String>(), currentSelections = Set<String>()
        for row in records {
            try row.validate(snapshotSequence: sequence, wallHighWater: wallHighWater)
            guard keys.insert(row.key).inserted else { throw WalkthroughIntentError.invalidSnapshot }
            selections.insert(row.selectionID)
            if row.current, !currentSelections.insert(row.selectionID).inserted { throw WalkthroughIntentError.invalidSnapshot }
        }
        guard selections == currentSelections else { throw WalkthroughIntentError.invalidSnapshot }
        var parents = Set<String>(), predecessorReceipts = Set<String>()
        for child in records where child.requestVersion == 2 {
            guard let parent = records.first(where: { $0.key == child.predecessorKey }),
                  parent.selectionID == child.selectionID, parent.receiptID == child.predecessorReceiptID,
                  parent.sequence < child.sequence, !parent.current, parent.phase == .terminal, parent.state != .unknown,
                  parents.insert(parent.key).inserted,
                  predecessorReceipts.insert(parent.scope + "/" + child.predecessorReceiptID!).inserted else { throw WalkthroughIntentError.invalidSnapshot }
        }
        // Edges strictly increase sequence and cannot fork. Requiring every historical
        // v2 row to have a child therefore makes each introduced chain end at its current tip.
        guard records.allSatisfy({ $0.requestVersion != 2 || $0.current || parents.contains($0.key) }) else {
            throw WalkthroughIntentError.invalidSnapshot
        }
    }
}

enum IntentSnapshotCodec {
    static let maximumRecords = 128, maximumBytes = 1024 * 1024, reservedRowBytes = 4096, maximumEnvelopeBytes = 4096
    struct Reservation { let largestRow: Int, envelope: Int, encodedFuture: Int, reservedTotal: Int }

    static func encode(_ value: IntentSnapshot) throws -> Data {
        try value.validate()
        _ = try reservation(for: value)
        let data = try checksummed(value)
        guard data.count <= maximumBytes else { throw WalkthroughIntentError.capacity }
        return data
    }
    static func decode(_ data: Data) throws -> IntentSnapshot {
        guard !data.isEmpty, data.count <= maximumBytes else { throw WalkthroughIntentError.invalidSnapshot }
        do {
            let value = try JSONDecoder().decode(IntentSnapshot.self, from: data)
            // Re-encoding rejects duplicate/unknown/missing members, whitespace, alternate
            // numeric spellings, invalid UTF-8 replacement, and noncanonical string escapes.
            guard let checksum = value.checksum, IntentEncoding.isDigest(checksum),
                  try IntentEncoding.encode(value) == data, try checksummed(value) == data else { throw WalkthroughIntentError.invalidSnapshot }
            try value.validate()
            _ = try reservation(for: value)
            return value
        } catch { throw WalkthroughIntentError.invalidSnapshot }
    }
    private static func checksummed(_ value: IntentSnapshot) throws -> Data {
        var body = value; body.checksum = nil
        body.checksum = IntentEncoding.digest(try IntentEncoding.encode(body))
        return try IntentEncoding.encode(body)
    }

    /// Encodes each versioned row with conservative independent future maxima.
    /// The phase/receipt combination is deliberately a size witness, not a valid state.
    static func reservation(for value: IntentSnapshot) throws -> Reservation {
        guard value.records.count <= maximumRecords else { throw WalkthroughIntentError.capacity }
        var future = value
        future.sequence = .max; future.wallHighWater = .min
        future.records = value.records.map { row in
            var result = row
            result.sequence = .max; result.createdAt = .min; result.replayUntil = .min
            result.phase = .possiblySubmitted; result.receiptID = String(repeating: "R", count: 200)
            result.state = WalkthroughActionState.allCases.max { $0.rawValue.utf8.count < $1.rawValue.utf8.count }; result.reasonCode = String(repeating: "\u{0000}", count: 128)
            result.serverRetryUntil = .min; result.githubID = .max; result.current = false
            if result.requestVersion == 2 {
                result.predecessorKey = String(repeating: "K", count: 128)
                result.predecessorReceiptID = String(repeating: "a", count: 32)
                result.expectedGitHubID = .max
            }
            return result
        }
        let sizes = try future.records.map { try IntentEncoding.encode($0).count }
        let largest = sizes.max() ?? 0, commas = max(0, sizes.count - 1)
        let encoded = try checksummed(future).count
        let envelope = encoded - sizes.reduce(0, +) - commas
        let reserved = sizes.count * reservedRowBytes + commas + maximumEnvelopeBytes
        guard largest <= 3023, largest <= reservedRowBytes, envelope <= maximumEnvelopeBytes,
              encoded <= reserved, reserved <= maximumBytes else { throw WalkthroughIntentError.capacity }
        return Reservation(largestRow: largest, envelope: envelope, encodedFuture: encoded, reservedTotal: reserved)
    }
}
