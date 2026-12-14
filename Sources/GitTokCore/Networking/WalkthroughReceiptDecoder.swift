import Foundation

/// Pure decoder: call only after a transport has established complete successful EOF.
/// The status gate deliberately excludes arbitrary error bodies from receipt identity recovery.
enum WalkthroughReceiptDecoder {
    static func decode(_ data: Data, statusCode: Int, origin: WalkthroughReceiptOrigin) -> WalkthroughReceiptResponse {
        func rejected(_ failure: WalkthroughReceiptWireFailure) -> WalkthroughReceiptResponse {
            WalkthroughReceiptResponse(receiptID: nil, observation: nil, presentation: nil, polling: nil,
                documentFailure: failure, metadataFailure: nil, presentationFailure: nil, origin: origin)
        }
        guard statusCode == 200 || statusCode == 202 else { return rejected(.ineligibleHTTPStatus) }
        let document: ReceiptJSONDocument.Value
        do { document = try ReceiptJSONDocument.parse(data) }
        catch { return rejected(.invalidDocument) }
        let ids = document.values(for: "id")
        guard ids.count == 1, ids[0].kind == .string, let text = ids[0].text else { return rejected(.invalidIdentity) }
        let receiptID: WalkthroughReceiptID
        do { receiptID = try WalkthroughReceiptID(text) }
        catch { return rejected(.invalidIdentity) }
        let observation: WalkthroughReceiptObservation
        do { observation = try metadata(document, receiptID: receiptID, origin: origin) }
        catch {
            return WalkthroughReceiptResponse(receiptID: receiptID, observation: nil, presentation: nil, polling: nil,
                documentFailure: nil, metadataFailure: (error as? WalkthroughReceiptWireFailure) ?? .metadata("receipt"),
                presentationFailure: nil, origin: origin)
        }
        let polling: Result<Int, WalkthroughReceiptWireFailure>
        do { polling = .success(try pollingDelay(document)) }
        catch { polling = .failure((error as? WalkthroughReceiptWireFailure) ?? .presentation("poll_after_ms")) }
        do {
            return WalkthroughReceiptResponse(receiptID: receiptID, observation: observation,
                presentation: try presentation(document, data: data, observation: observation, polling: polling), polling: polling,
                documentFailure: nil, metadataFailure: nil, presentationFailure: nil, origin: origin)
        } catch {
            return WalkthroughReceiptResponse(receiptID: receiptID, observation: observation, presentation: nil, polling: polling,
                documentFailure: nil, metadataFailure: nil,
                presentationFailure: (error as? WalkthroughReceiptWireFailure) ?? .presentation("preview"), origin: origin)
        }
    }

    private static func member(_ document: ReceiptJSONDocument.Value, _ key: String,
                               failure: WalkthroughReceiptWireFailure) throws -> ReceiptJSONDocument.Value? {
        let values = document.values(for: key)
        guard values.count <= 1 else { throw failure }
        guard let value = values.first, value.kind != .null else { return nil }
        return value
    }
    private static func string(_ document: ReceiptJSONDocument.Value, _ key: String,
                               failure: WalkthroughReceiptWireFailure) throws -> String? {
        guard let value = try member(document, key, failure: failure) else { return nil }
        guard value.kind == .string, let text = value.text else { throw failure }
        return text
    }
    private static func metadata(_ document: ReceiptJSONDocument.Value, receiptID: WalkthroughReceiptID,
                                 origin: WalkthroughReceiptOrigin) throws -> WalkthroughReceiptObservation {
        guard let state = try string(document, "state", failure: .metadata("state")),
              ReceiptWireValidation.label(state, maximum: 32, required: true) else { throw WalkthroughReceiptWireFailure.metadata("state") }
        let reason = try string(document, "reason_code", failure: .metadata("reason_code"))
        if let reason, reason.isEmpty || reason.utf8.count > 128 { throw WalkthroughReceiptWireFailure.metadata("reason_code") }
        let retry = try string(document, "retry_until", failure: .metadata("retry_until"))
        let retryUntil = try retry.map(ReceiptWireValidation.milliseconds)
        var githubID: UInt64?
        if let value = try member(document, "github_id", failure: .metadata("github_id")) {
            guard let id = ReceiptWireValidation.integer(value), id > 0 else { throw WalkthroughReceiptWireFailure.metadata("github_id") }
            githubID = UInt64(id)
        }
        let unavailable = try string(document, "unavailability_kind", failure: .metadata("unavailability_kind"))
        guard unavailable == nil || state == "unavailable" else { throw WalkthroughReceiptWireFailure.metadata("unavailability_kind") }
        let disposition: WalkthroughReceiptDisposition
        switch state {
        case "probe": disposition = .probe
        case "queued": disposition = .queued
        case "reading": disposition = .reading
        case "writing": disposition = .writing
        case "reviewing": disposition = .reviewing
        case "publishing": disposition = .publishing
        case "ready": disposition = .ready
        case "failed": disposition = .failed
        case "interrupted": disposition = .interrupted
        case "expired": disposition = .expired
        case "cancelled": disposition = .cancelled
        case "unavailable":
            switch unavailable {
            case "terminal": disposition = .concreteUnavailable
            case "transient": disposition = .transientUnavailable
            default: disposition = .unknownWireState
            }
        default: disposition = .unknownWireState
        }
        return try WalkthroughReceiptObservation(receiptID: receiptID, origin: origin, disposition: disposition,
            reason: reason, retryUntil: retryUntil, githubID: githubID)
    }

    private static func pollingDelay(_ document: ReceiptJSONDocument.Value) throws -> Int {
        guard let value = try member(document, "poll_after_ms", failure: .presentation("poll_after_ms")) else { return 1000 }
        guard let integer = ReceiptWireValidation.integer(value) else { throw WalkthroughReceiptWireFailure.presentation("poll_after_ms") }
        return Int(min(5000, max(250, integer)))
    }
    private static func presentation(_ document: ReceiptJSONDocument.Value, data: Data,
                                     observation: WalkthroughReceiptObservation, polling: Result<Int, WalkthroughReceiptWireFailure>) throws -> WalkthroughReceiptPresentation {
        let stage = try string(document, "stage", failure: .presentation("stage"))
        if let stage, !ReceiptWireValidation.label(stage, maximum: 64, required: false) { throw WalkthroughReceiptWireFailure.presentation("stage") }
        let message = try string(document, "message", failure: .presentation("message"))
        if let message, message.utf8.count > 4096 { throw WalkthroughReceiptWireFailure.presentation("message") }
        _ = try polling.get() // Preserve strict ready acceptance even though pending can ignore display failures.
        let value = try member(document, "preview", failure: .presentation("preview"))
        var preview: RepoPreview?
        if observation.disposition == .ready {
            guard let value, value.kind == .object, !value.ambiguousKeys else { throw WalkthroughReceiptWireFailure.presentation("preview") }
            // Check the exact token before JSONDecoder, which may accept mathematically integral
            // fractions/exponents. Use the same key mapping as the decoder, including aliases.
            let numeric = value.members.filter { ReceiptJSONDocument.modelKey($0.key) == "githubId" }.map(\.value)
            guard numeric.count <= 1 else { throw WalkthroughReceiptWireFailure.presentation("preview.github_id") }
            if let numeric = numeric.first, numeric.kind != .null {
                guard let id = ReceiptWireValidation.integer(numeric), id > 0 else { throw WalkthroughReceiptWireFailure.presentation("preview.github_id") }
                if let bound = observation.githubID, bound != UInt64(id) { throw WalkthroughReceiptWireFailure.presentation("preview.github_id") }
            }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .custom { path in PreviewKey(stringValue: ReceiptJSONDocument.modelKey(path.last!.stringValue)) }
            let lower = data.index(data.startIndex, offsetBy: value.range.lowerBound)
            let upper = data.index(data.startIndex, offsetBy: value.range.upperBound)
            let decoded = try decoder.decode(RepoPreview.self, from: data.subdata(in: lower..<upper))
            guard decoded.isWalkthrough,
                  try ReceiptWireValidation.slug(decoded.owner + "/" + decoded.name) == ReceiptWireValidation.slug(decoded.slug)
            else { throw WalkthroughReceiptWireFailure.presentation("preview.identity") }
            preview = decoded
        } else if value != nil {
            throw WalkthroughReceiptWireFailure.presentation("preview.state")
        }
        return WalkthroughReceiptPresentation(preview: preview, stage: stage, message: message)
    }

    private struct PreviewKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
}
