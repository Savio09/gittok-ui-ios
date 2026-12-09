import Foundation

public struct SourceTrace: Codable, Sendable {
    public let repoId: Int64
    public let slug: String
    public let commit: String
    public let title: String
    public let tracked: Int
    public let indexed: Int
    public let partial: Bool
    public let unresolvedOrExternal: Int
    public let blocks: [Block]

    public struct Block: Codable, Sendable {
        public let title: String
        public let explanation: String
        public let symbol: String
        public let path: String
        public let start: Int
        public let end: Int
        public let code: String
    }

    public func matches(_ repo: RepoPreview) -> Bool {
        repo.githubId == repoId && repo.slug == slug && (2...10).contains(blocks.count)
            && [40, 64].contains(commit.utf8.count) && commit.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public func citation(_ block: Block) -> URL? {
        let segments = block.path.split(separator: "/", omittingEmptySubsequences: false)
        guard (try? RepoAddress(slug)) != nil, !segments.isEmpty else { return nil }
        guard segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              block.start > 0, block.end >= block.start else { return nil }
        var url = URL(string: "https://github.com")!
        for segment in slug.split(separator: "/") + ["blob", Substring(commit)] + segments {
            url.appendPathComponent(String(segment))
        }
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = "L\(block.start)-L\(block.end)"
        return parts?.url
    }
}
