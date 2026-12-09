import Foundation

enum IntentFileStoreError: Error, Equatable {
    case uninitialized, alreadyInitialized, busy, invalidFiles, invalidEncoding
    case inconsistent, pendingRecovery, unavailable, closed, blocked
}

/// The marker inode is stable: replacing it would release the store's lock identity.
struct IntentTransactionMarker: Codable, Equatable {
    enum Phase: String, Codable { case pending, committed }
    static let maximumBytes = 4096
    let schema: Int
    let storeID: String
    let transactionID: String
    let sequence: UInt64
    let checksum: String
    var phase: Phase

    func encoded() throws -> Data {
        guard schema == 1, UUID(uuidString: storeID)?.uuidString == storeID,
              UUID(uuidString: transactionID)?.uuidString == transactionID,
              IntentEncoding.isDigest(checksum) else { throw IntentFileStoreError.invalidEncoding }
        let data = try IntentEncoding.encode(self)
        guard data.count <= Self.maximumBytes else { throw IntentFileStoreError.invalidEncoding }
        return data
    }
    static func decode(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= maximumBytes else { throw IntentFileStoreError.invalidEncoding }
        do {
            let value = try JSONDecoder().decode(Self.self, from: data)
            guard try value.encoded() == data else { throw IntentFileStoreError.invalidEncoding }
            return value
        } catch { throw IntentFileStoreError.invalidEncoding }
    }
    func matches(_ snapshot: IntentSnapshot) -> Bool {
        schema == snapshot.schema && storeID == snapshot.storeID
            && sequence == snapshot.sequence && checksum == snapshot.checksum
    }
}
