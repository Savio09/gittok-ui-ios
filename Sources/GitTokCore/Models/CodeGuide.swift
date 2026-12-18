import Foundation

/// A reviewed, offline edition. Never treat a matching repository name alone
/// as evidence that a live project still contains these lines.
public struct CodeGuide: Decodable, Sendable, Identifiable {
    public struct Question: Decodable, Sendable {
        public let step: Int
        public let prompt: String
        public let options: [String]
        public let answer: Int
        public let why: String
    }

    public let trace: SourceTrace
    public let question: Question
    /// A call may use a local import alias rather than the definition name.
    public let callNames: [String]?
    public let license: String
    public let purpose: String?
    public var id: String { trace.slug }

    public static let collection: [CodeGuide] = ["colorama", "humanize", "python-slugify"].compactMap { name in
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let resource = Bundle.module.url(forResource: name, withExtension: "json"),
              let data = try? Data(contentsOf: resource),
              let guide = try? decoder.decode(Self.self, from: data),
              guide.callNames == nil || guide.callNames?.count == guide.trace.blocks.count - 1,
              guide.trace.blocks.indices.contains(guide.question.step),
              guide.question.options.indices.contains(guide.question.answer),
              guide.trace.blocks[guide.question.step].test?.excerpt != nil else { return nil }
        return guide
    }

    func matchesRevision(of repo: RepoPreview) -> Bool {
        guard trace.matches(repo) else { return false }
        let revisions = [repo.indexRevision, repo.sourceContext?.commit, repo.sourceTrace?.commit].compactMap { $0 }
        if repo.isWalkthrough && repo.sourceContext?.commit == nil { return false }
        // Metadata-only previews can carry a revision solely in their pinned file sources.
        let prefix = "https://github.com/\(trace.slug)/blob/"
        let files = (repo.sections ?? []).flatMap { $0.claims ?? [] }.flatMap(\.allSources)
            .filter { $0.kind == "file" }.compactMap(\.url).filter { $0.hasPrefix(prefix) }
        return (!revisions.isEmpty || !files.isEmpty)
            && revisions.allSatisfy { $0 == trace.commit }
            && files.allSatisfy { $0.hasPrefix(prefix + trace.commit + "/") }
    }
}
