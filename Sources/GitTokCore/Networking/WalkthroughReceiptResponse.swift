import Foundation

enum WalkthroughReceiptWireFailure: Error, Equatable, Sendable {
    case ineligibleHTTPStatus, invalidDocument, invalidIdentity
    case metadata(String), presentation(String), binding
}

struct WalkthroughReceiptPresentation: Sendable {
    let preview: RepoPreview?
    let stage: String?
    let message: String?
}

/// Complete-body decoding only. Neither this value nor a binding check authorizes publication,
/// polling or replay. The owner must capture evidence before applying its cancellation fences.
struct WalkthroughReceiptResponse: Sendable {
    let receiptID: WalkthroughReceiptID?
    let observation: WalkthroughReceiptObservation?
    let presentation: WalkthroughReceiptPresentation?
    let polling: Result<Int, WalkthroughReceiptWireFailure>?
    let documentFailure: WalkthroughReceiptWireFailure?
    let metadataFailure: WalkthroughReceiptWireFailure?
    let presentationFailure: WalkthroughReceiptWireFailure?
    let origin: WalkthroughReceiptOrigin

    var captureObservation: WalkthroughReceiptObservation? {
        if let observation { return observation }
        return receiptID.map { WalkthroughReceiptObservation(identityOnly: $0, origin: origin) }
    }

    /// Equality checks against an immutable caller-supplied snapshot, not visibility or liveness
    /// proof. Storage acknowledgement and current operation/subscriber fences remain mandatory.
    func validatePresentationBinding(_ binding: WalkthroughReceiptBinding) throws -> RepoPreview {
        guard let receiptID, let observation, observation.disposition == .ready,
              let preview = presentation?.preview,
              binding.savedReceiptID == nil || binding.savedReceiptID == receiptID,
              try ReceiptWireValidation.slug(binding.currentSourceSlug) == ReceiptWireValidation.slug(preview.slug)
        else { throw WalkthroughReceiptWireFailure.binding }
        var identities = [UInt64]()
        if let id = observation.githubID { identities.append(id) }
        if let id = binding.savedGitHubID { identities.append(id) }
        for id in [binding.currentSourceGitHubID, preview.githubId].compactMap({ $0 }) {
            guard id > 0 else { throw WalkthroughReceiptWireFailure.binding }
            identities.append(UInt64(id))
        }
        guard identities.allSatisfy({ $0 > 0 && $0 <= UInt64(Int64.max) && $0 == identities.first }) else {
            throw WalkthroughReceiptWireFailure.binding
        }
        return preview
    }
}

struct WalkthroughReceiptBinding: Sendable {
    let savedReceiptID: WalkthroughReceiptID?
    let savedGitHubID: UInt64?
    let currentSourceSlug: String
    let currentSourceGitHubID: Int64?
}

enum ReceiptWireValidation {
    static func slug(_ value: String) throws -> String {
        let address = try RepoAddress(value)
        guard address.slug == value else { throw WalkthroughReceiptWireFailure.binding }
        // RepoAddress proved ASCII before case conversion.
        return address.slug.lowercased()
    }
    static func integer(_ value: ReceiptJSONDocument.Value) -> Int64? {
        guard value.kind == .number, let text = value.text,
              !text.contains("."), !text.contains("e"), !text.contains("E") else { return nil }
        return Int64(text)
    }
    static func label(_ text: String, maximum: Int, required: Bool) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count <= maximum, !required || (!bytes.isEmpty && (97...122).contains(bytes[0])) else { return false }
        return bytes.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
    }

    /// Exact UTC Gregorian wire form; no DateFormatter normalization, floating-point conversion,
    /// locale, timezone or rounding. Checked Int64 arithmetic also covers pre-epoch instants.
    static func milliseconds(_ text: String) throws -> Int64 {
        let bytes = Array(text.utf8)
        func invalid() -> WalkthroughReceiptWireFailure { .metadata("retry_until") }
        guard bytes.count == 24, bytes[4] == 45, bytes[7] == 45, bytes[10] == 84,
              bytes[13] == 58, bytes[16] == 58, bytes[19] == 46, bytes[23] == 90 else { throw invalid() }
        func decimal(_ range: Range<Int>) throws -> Int64 {
            var value: Int64 = 0
            for index in range {
                guard (48...57).contains(bytes[index]) else { throw invalid() }
                value = value * 10 + Int64(bytes[index] - 48)
            }
            return value
        }
        let year = try decimal(0..<4), month = try decimal(5..<7), day = try decimal(8..<10)
        let hour = try decimal(11..<13), minute = try decimal(14..<16), second = try decimal(17..<19)
        let fraction = try decimal(20..<23)
        guard (1...9999).contains(year), (1...12).contains(month), hour < 24, minute < 60, second < 60 else { throw invalid() }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let daysInMonths: [Int64] = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day >= 1, day <= daysInMonths[Int(month - 1)] else { throw invalid() }
        let priorYear = year - 1
        let days = priorYear * 365 + priorYear / 4 - priorYear / 100 + priorYear / 400
            + daysInMonths.prefix(Int(month - 1)).reduce(0, +) + day - 1 - 719162
        var result = days
        for (multiplier, addition): (Int64, Int64) in [(24, hour), (60, minute), (60, second), (1000, fraction)] {
            let multiplied = result.multipliedReportingOverflow(by: multiplier)
            let added = multiplied.partialValue.addingReportingOverflow(addition)
            guard !multiplied.overflow, !added.overflow else { throw invalid() }
            result = added.partialValue
        }
        return result
    }
}
