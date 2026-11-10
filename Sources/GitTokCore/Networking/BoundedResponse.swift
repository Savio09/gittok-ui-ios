import Foundation

/// Bound decoded bytes as they arrive, including error bodies and responses
/// without Content-Length. Foundation handles transfer/content decoding.
/// https://developer.apple.com/documentation/foundation/urlsession/asyncbytes
// Internal limit injection lets transport tests use small real HTTP streams.
enum BoundedResponse {
    static func load(session: URLSession, request: URLRequest, limit: Int = 8 * 1024 * 1024) async throws -> (Data, URLResponse) {
        guard limit > 0 else { throw APIError.invalidResponse }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request, delegate: APIRequestDelegate())
        return try await withTaskCancellationHandler {
            // Breaking an AsyncSequence alone need not close its network task.
            // Cancel on every early exit, including invalid headers and limits.
            defer { bytes.task.cancel() }
            try Task.checkCancellation()
            guard response is HTTPURLResponse, response.expectedContentLength <= Int64(limit) else {
                throw APIError.invalidResponse
            }
            var data = Data()
            data.reserveCapacity(min(limit, 64 * 1024))
            for try await byte in bytes {
                guard data.count < limit else { throw APIError.invalidResponse }
                data.append(byte)
                if data.count.isMultiple(of: 4096) { try Task.checkCancellation() }
            }
            try Task.checkCancellation()
            return (data, response)
        } onCancel: {
            bytes.task.cancel()
        }
    }
}
