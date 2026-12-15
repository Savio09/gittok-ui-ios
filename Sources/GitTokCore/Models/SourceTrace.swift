import Foundation

public struct SourceTrace: Codable, Sendable {
    public let origin: String?
    public let repoId: Int64
    public let slug: String
    public let commit: String
    public let title: String
    public let tracked: Int
    public let indexed: Int
    public let partial: Bool
    public let unresolvedOrExternal: Int
    public let blocks: [Block]

    public struct TestReference: Codable, Sendable {
        public let symbol: String
        public let path: String
        public let start: Int
        public let end: Int
        public let callLine: Int?
        public let code: String?

        public var excerpt: Excerpt? {
            guard let code, !code.isEmpty, code.utf8.count <= 2048, start > 0, end >= start,
                  end - start <= 16, let callLine else { return nil }
            let excerpt = Excerpt(path: path, start: start, end: end, code: code, focusStart: callLine, focusEnd: callLine)
            return excerpt.highlightedLines == nil ? nil : excerpt
        }
    }

    public struct Block: Codable, Sendable {
        public let callName: String?
        public let callerCount: Int?
        let example: Example?
        public let title: String
        public let explanation: String
        public let symbol: String
        public let path: String
        public let start: Int
        public let end: Int
        public let code: String
        public let focusStart: Int?
        public let focusEnd: Int?
        public let contribution: String?
        public let test: TestReference?

        public var excerpt: Excerpt {
            Excerpt(path: path, start: start, end: end, code: code, focusStart: focusStart, focusEnd: focusEnd)
        }
    }

    public struct Excerpt: Sendable {
        public let path: String
        public let start: Int
        public let end: Int
        public let code: String
        let focusStart: Int?
        let focusEnd: Int?

        public var highlightedLines: ClosedRange<Int>? {
            guard let lo = focusStart, let hi = focusEnd,
                  start > 0, start <= lo, lo <= hi, hi <= end,
                  end - start == code.components(separatedBy: "\n").count - 1 else { return nil }
            return lo...hi
        }

        /// Trim only the common left margin. Keep the original for accessibility.
        public var displayLines: [String] {
            let lines = code.components(separatedBy: "\n")
            let margin = lines.filter { !$0.isEmpty }.map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
            return lines.map { String($0.dropFirst(margin)) }
        }
    }

    private var validRevision: Bool {
        [40, 64].contains(commit.utf8.count) && commit.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public func matches(_ repo: RepoPreview) -> Bool {
        repo.githubId == repoId && repo.slug == slug && (2...10).contains(blocks.count) && validRevision
    }

    public func citation(_ block: Block) -> URL? {
        citation(path: block.path, start: block.start, end: block.end)
    }

    public func testCitation(_ block: Block) -> URL? {
        guard let test = block.test, !test.symbol.isEmpty else { return nil }
        return citation(path: test.path, start: test.start, end: test.end)
    }

    func citation(path: String, start: Int, end: Int) -> URL? {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard validRevision, (try? RepoAddress(slug)) != nil, !segments.isEmpty,
              !path.contains("\\"), path.rangeOfCharacter(from: .controlCharacters) == nil,
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              start > 0, end >= start else { return nil }
        var url = URL(string: "https://github.com")!
        for segment in slug.split(separator: "/") + ["blob", Substring(commit)] + segments {
            url.appendPathComponent(String(segment))
        }
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = "L\(start)-L\(end)"
        return parts?.url
    }
}
