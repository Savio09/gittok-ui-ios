import Foundation

struct SetupDeclaration: Codable, Sendable {
    let kind: String
    let text: String
    let windows: String?
    let source: Source
    let origin: String?
}

/// The app displays a declaration alongside its exact GitHub citation. A row
/// never supplies an executable action or a link from repository prose.
public struct SetupInstruction: Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case runtime, requirements, environment, prepare, test, ci, suite, install, guide, contribution
        public var title: String {
            switch self {
            case .runtime: "Requires"
            case .requirements: "System requirements"
            case .environment: "Create the environment"
            case .suite: "Test suite"
            case .prepare: "Prepare the checkout"
            case .test: "Run the tests"
            case .ci: "Test command in CI"
            case .install: "Try the package"
            case .guide: "In the project guide"
            case .contribution: "Ways to help"
            }
        }
    }
    public let kind: Kind
    public let text: String
    public let windows: String?
    public let citationLabel: String
    public let link: URL
    public var id: String { kind.rawValue }
}

extension RepoPreview {
    /// Validate the whole path together. A command from the wrong checkout
    /// could otherwise be paired with a test from a different version.
    public var setupSteps: [SetupInstruction] {
        guard let setupGuide, (1...10).contains(setupGuide.count),
              (try? RepoAddress(slug))?.slug == slug, owner + "/" + name == slug,
              !isWalkthrough || sourceContext?.commit != nil else { return [] }
        var revisions = inspectedRevisions
        var kinds = Set<SetupInstruction.Kind>()
        var rows: [SetupInstruction] = []
        for step in setupGuide {
            let source = step.source
            guard let kind = SetupInstruction.Kind(rawValue: step.kind), kinds.insert(kind).inserted,
                  let citation = checkedFile(source),
                  (1...300).contains(step.text.utf8.count), step.text.utf8.allSatisfy({ (32...126).contains($0) }) else { return [] }
            if let windows = step.windows {
                guard kind == .prepare || kind == .test,
                      windows.hasPrefix(".\\"), windows.hasSuffix(".ps1"), windows.count <= 60,
                      windows.dropFirst(2).dropLast(4).allSatisfy({ $0.isASCII && $0.isLetter }) else { return [] }
            }
            revisions.insert(citation.revision)
            rows.append(SetupInstruction(kind: kind, text: step.text, windows: step.windows,
                                         citationLabel: citation.label, link: citation.link))
        }
        return revisions.count == 1 ? rows : []
    }
}

struct ReaderInterpretation: Codable, Sendable {
    let kind, summary, model: String
    let source: Source
}

public struct ReaderNote: Identifiable, Sendable {
    public enum Kind: String, Sendable {
        case behavior, setup, contribute, practice
        public var title: String {
            switch self {
            case .behavior: "Code"
            case .setup: "Setup"
            case .contribute: "Contributing"
            case .practice: "Try it"
            }
        }
    }
    public let kind: Kind
    public let summary: String
    public let citationLabel: String
    public let link: URL
    public var id: String { kind.rawValue }
}

extension RepoPreview {
    private var inspectedRevisions: Set<String> {
        let prefix = "https://github.com/\(slug)/blob/"
        var revisions = Set([indexRevision, sourceTrace?.commit, recording?.commit, sourceContext?.commit].compactMap { $0 })
        for entry in evidenceEntries where entry.claim.source.kind == "file" {
            if let link = entry.claim.source.url, link.hasPrefix(prefix),
               let revision = link.dropFirst(prefix.count).split(separator: "/").first {
                revisions.insert(String(revision))
            }
        }
        return revisions
    }

    private func checkedFile(_ source: Source) -> (revision: String, label: String, link: URL)? {
        let prefix = "https://github.com/\(slug)/blob/"
        guard source.kind == "file", let url = source.url, url.hasPrefix(prefix),
              let sha = url.dropFirst(prefix.count).split(separator: "/").first, sha.utf8.count == 40,
              sha.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              source.ref.utf8.count <= 150,
              source.ref.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,47,95].contains($0) }),
              source.ref.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              let lines = source.lines?.split(separator: "-", omittingEmptySubsequences: false),
              lines.count == 2, let start = Int(lines[0]), let end = Int(lines[1]),
              start > 0, end >= start, end - start <= 3,
              url == "\(prefix)\(sha)/\(source.ref)#L\(start)-L\(end)", let link = URL(string: url) else { return nil }
        let range = start == end ? "\(start)" : "\(start)–\(end)"
        return (String(sha), "\(source.ref):\(range)", link)
    }

    /// A model's interpretation must refer to this exact checkout. Never
    /// interpret its summary as Markdown, a command or a navigation target.
    public var readerNotes: [ReaderNote] {
        guard let repositoryNotes, (1...3).contains(repositoryNotes.count),
              !isWalkthrough, (githubId ?? 0) > 0,
              (try? RepoAddress(slug))?.slug == slug, owner + "/" + name == slug else { return [] }
        var revisions = inspectedRevisions
        for step in setupGuide ?? [] {
            guard let citation = checkedFile(step.source) else { return [] }
            revisions.insert(citation.revision)
        }
        var kinds = Set<ReaderNote.Kind>()
        var notes: [ReaderNote] = []
        for note in repositoryNotes {
            guard let kind = ReaderNote.Kind(rawValue: note.kind), kinds.insert(kind).inserted,
                  note.model == "Qwen3-4B-Instruct-2507-Q4_K_M",
                  (14...235).contains(note.summary.count), note.summary.utf8.count <= 940,
                  note.summary.rangeOfCharacter(from: .controlCharacters) == nil,
                  !note.summary.lowercased().contains("://"),
                  let citation = checkedFile(note.source) else { return [] }
            revisions.insert(citation.revision)
            notes.append(ReaderNote(kind: kind, summary: note.summary, citationLabel: citation.label, link: citation.link))
        }
        return revisions.count == 1 ? notes : []
    }
}
