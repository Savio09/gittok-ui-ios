import CryptoKit
import Foundation

/// Bound decoded bytes as they arrive, including error bodies and responses
/// without Content-Length. Foundation handles transfer/content decoding.
/// https://developer.apple.com/documentation/foundation/urlsession/asyncbytes
// Internal limit injection lets transport tests use small real HTTP streams.
enum BoundedResponse {
    struct AdviceCompletion: Sendable {
        let data: Data
        let response: HTTPURLResponse
        let request: WalkthroughAdviceRequest
        let dispatchedAt: Int64
        fileprivate init(data: Data, response: HTTPURLResponse, request: WalkthroughAdviceRequest, dispatchedAt: Int64) {
            self.data = data; self.response = response; self.request = request; self.dispatchedAt = dispatchedAt
        }
    }
    static func loadAdviceCompletion(session: URLSession, dispatch: APIClient.AdviceDispatch,
                                     afterEOF: @Sendable () -> Void = {},
                                     afterVerifiedCompletion: @Sendable () -> Void = {}) async throws -> AdviceCompletion {
        let (data, response) = try await readThroughEOF(session: session, request: dispatch.outgoing, limit: 2048, afterEOF: afterEOF)
        if response.statusCode == 200 {
            guard let proof = response.value(forHTTPHeaderField: "GitTok-Action-Advice-SHA256"),
                  IntentEncoding.isDigest(proof), proof == IntentEncoding.digest(data) else { throw APIError.invalidResponse }
            afterVerifiedCompletion()
        }
        return AdviceCompletion(data: data, response: response, request: dispatch.request, dispatchedAt: dispatch.dispatchedAt)
    }

    /// Exact origin payload proof survives late cancellation; this does not persist or publish it.
    static func loadReceiptCompletion(session: URLSession, request: URLRequest, limit: Int = 8 * 1024 * 1024,
                                      afterEOF: @Sendable () -> Void = {},
                                      afterVerifiedCompletion: @Sendable () -> Void = {}) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await readThroughEOF(session: session, request: request, limit: limit, afterEOF: afterEOF)
        // Error statuses retain their bounded HTTP body, but can never supply receipt identity.
        guard response.statusCode == 200 || response.statusCode == 202 else { return (data, response) }
        // Foundation can tolerate truncated framing. Prove the exact decoded origin payload,
        // including serialization whitespace, before extracting any ID. No cancellation check
        // may discard a complete matching payload or replace an actual proof failure.
        guard let proof = response.value(forHTTPHeaderField: "GitTok-Receipt-SHA256"), proof.utf8.count == 64,
              proof.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              proof == SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() else { throw APIError.invalidResponse }
        afterVerifiedCompletion()
        return (data, response)
    }
    static func load(session: URLSession, request: URLRequest, limit: Int = 8 * 1024 * 1024,
                     afterEOF: @Sendable () -> Void = {}) async throws -> (Data, URLResponse) {
        let completed = try await readThroughEOF(session: session, request: request, limit: limit, afterEOF: afterEOF)
        try Task.checkCancellation()
        return completed
    }
    // Internal default-inert hook establishes the actual EOF boundary in cancellation tests.
    private static func readThroughEOF(session: URLSession, request: URLRequest, limit: Int,
                                       afterEOF: @Sendable () -> Void) async throws -> (Data, HTTPURLResponse) {
        guard limit > 0 else { throw APIError.invalidResponse }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request, delegate: APIRequestDelegate())
        return try await withTaskCancellationHandler {
            // Breaking an AsyncSequence alone need not close its network task.
            // Cancel on every early exit, including invalid headers and limits.
            defer { bytes.task.cancel() }
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse, response.expectedContentLength <= Int64(limit) else {
                throw APIError.invalidResponse
            }
            var data = Data()
            data.reserveCapacity(min(limit, 64 * 1024))
            for try await byte in bytes {
                guard data.count < limit else { throw APIError.invalidResponse }
                data.append(byte)
                if data.count.isMultiple(of: 4096) { try Task.checkCancellation() }
            }
            afterEOF()
            return (data, response)
        } onCancel: {
            bytes.task.cancel()
        }
    }
}
