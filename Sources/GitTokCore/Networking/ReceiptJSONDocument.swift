import Foundation

/// RFC 8259 validation before Foundation sees any receipt evidence. Keeps lexical numbers and
/// decoded member names; unknown values are still checked against every resource ceiling.
/// Token/collection accounting matches backend boundedArtifactJSON (keys and closes count).
struct ReceiptJSONDocument {
    static let maximumBytes = 8 * 1024 * 1024
    static let maximumDepth = 24
    static let maximumTokens = 200_000
    static let maximumCollectionTokens = 10_000

    struct Value {
        enum Kind { case object, array, string, number, boolean, null }
        let kind: Kind
        let range: Range<Int>
        let text: String?
        let members: [Member]
        let ambiguousKeys: Bool
        func values(for key: String) -> [Value] { members.filter { $0.key == key }.map(\.value) }
    }
    struct Member { let key: String; let value: Value }
    enum Failure: Error { case invalidJSON, limitExceeded }

    static func parse(_ data: Data) throws -> Value {
        guard !data.isEmpty, data.count <= maximumBytes else { throw Failure.limitExceeded }
        var scanner = Scanner(bytes: Array(data))
        let root = try scanner.value(depth: 0)
        scanner.whitespace()
        guard scanner.index == scanner.bytes.count, root.kind == .object else { throw Failure.invalidJSON }
        return root
    }

    // Shared by preview duplicate detection and its decoder; no alias can bypass the check.
    static func modelKey(_ key: String) -> String {
        guard let first = key.firstIndex(where: { $0 != "_" }),
              let last = key.lastIndex(where: { $0 != "_" }) else { return key }
        let end = key.index(after: last)
        let parts = key[first..<end].split(separator: "_")
        guard parts.count > 1 else { return key }
        return String(key[..<first]) + parts[0].lowercased()
            + parts.dropFirst().map { $0.capitalized }.joined() + String(key[end...])
    }

    private struct Scanner {
        let bytes: [UInt8]
        var index = 0
        var tokens = 0
        var current: UInt8? { index < bytes.count ? bytes[index] : nil }
        mutating func whitespace() { while let c = current, [9, 10, 13, 32].contains(c) { index += 1 } }
        mutating func take(_ byte: UInt8) -> Bool {
            guard current == byte else { return false }
            index += 1; return true
        }
        mutating func require(_ byte: UInt8) throws {
            guard take(byte) else { throw Failure.invalidJSON }
        }
        mutating func token() throws {
            tokens += 1
            guard tokens <= maximumTokens else { throw Failure.limitExceeded }
        }
        mutating func value(depth: Int) throws -> Value {
            whitespace(); try token()
            let start = index
            guard let c = current else { throw Failure.invalidJSON }
            var kind: Value.Kind
            var text: String?
            var members: [Member] = []
            var ambiguous = false
            switch c {
            case 123, 91:
                guard depth < maximumDepth else { throw Failure.limitExceeded }
                let object = c == 123, close: UInt8 = object ? 125 : 93
                kind = object ? .object : .array
                index += 1; whitespace()
                var count = 0, rawKeys = Set<String>(), modelKeys = Set<String>()
                if !take(close) {
                    while true {
                        var key: String?
                        if object {
                            try token(); count += 1
                            guard count <= maximumCollectionTokens else { throw Failure.limitExceeded }
                            key = try string(); whitespace(); try require(58)
                            if !rawKeys.insert(key!).inserted || !modelKeys.insert(modelKey(key!)).inserted { ambiguous = true }
                        }
                        count += 1
                        guard count <= maximumCollectionTokens else { throw Failure.limitExceeded }
                        let child = try value(depth: depth + 1)
                        ambiguous = ambiguous || child.ambiguousKeys
                        // Only the envelope and preview object require retained member lookups.
                        if let key, depth <= 1 { members.append(Member(key: key, value: child)) }
                        whitespace()
                        if take(close) { break }
                        try require(44); whitespace()
                    }
                }
                try token() // Closing delimiters count globally, not against their parent.
            case 34: kind = .string; text = try string()
            case 45, 48...57: kind = .number; text = try number()
            case 110: kind = .null; try literal("null")
            case 116: kind = .boolean; try literal("true")
            case 102: kind = .boolean; try literal("false")
            default: throw Failure.invalidJSON
            }
            return Value(kind: kind, range: start..<index, text: text, members: members, ambiguousKeys: ambiguous)
        }
        mutating func literal(_ literal: String) throws { for byte in literal.utf8 { try require(byte) } }
        mutating func number() throws -> String {
            let start = index
            _ = take(45)
            if !take(48) {
                guard let c = current, (49...57).contains(c) else { throw Failure.invalidJSON }
                digits()
            }
            if take(46) { try requiredDigits() }
            if take(101) || take(69) { if !take(43) { _ = take(45) }; try requiredDigits() }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }
        mutating func digits() { while let c = current, (48...57).contains(c) { index += 1 } }
        mutating func requiredDigits() throws {
            let start = index; digits()
            guard index > start else { throw Failure.invalidJSON }
        }
        mutating func string() throws -> String {
            try require(34)
            var decoded: [UInt8] = []
            while let c = current {
                index += 1
                if c == 34 {
                    guard let result = String(bytes: decoded, encoding: .utf8) else { throw Failure.invalidJSON }
                    return result
                }
                guard c >= 32 else { throw Failure.invalidJSON }
                if c != 92 { decoded.append(c); continue }
                guard let escape = current else { throw Failure.invalidJSON }
                index += 1
                switch escape {
                case 34, 47, 92: decoded.append(escape)
                case 98: decoded.append(8)
                case 102: decoded.append(12)
                case 110: decoded.append(10)
                case 114: decoded.append(13)
                case 116: decoded.append(9)
                case 117:
                    var scalar = try hexQuad()
                    if (0xD800...0xDBFF).contains(scalar) {
                        try require(92); try require(117)
                        let low = try hexQuad()
                        guard (0xDC00...0xDFFF).contains(low) else { throw Failure.invalidJSON }
                        scalar = 0x10000 + (scalar - 0xD800) * 1024 + low - 0xDC00
                    }
                    guard let unicode = Unicode.Scalar(scalar) else { throw Failure.invalidJSON }
                    decoded.append(contentsOf: String(unicode).utf8)
                default: throw Failure.invalidJSON
                }
            }
            throw Failure.invalidJSON
        }
        mutating func hexQuad() throws -> UInt32 {
            var result: UInt32 = 0
            for _ in 0..<4 {
                guard let c = current else { throw Failure.invalidJSON }
                let digit: UInt8
                switch c { case 48...57: digit = c - 48; case 65...70: digit = c - 55; case 97...102: digit = c - 87; default: throw Failure.invalidJSON }
                result = result * 16 + UInt32(digit); index += 1
            }
            return result
        }
    }
}
