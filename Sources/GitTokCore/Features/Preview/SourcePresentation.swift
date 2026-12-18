import Foundation

extension Claim {
    /// Display supplied source interpretation without turning a quote into a new claim.
    /// Evidence status and execution qualification remain separate in the view.
    public var readableSourceSummary: String? {
        if label == "Usage example", let example = nonblank(excerpt) { return example }
        return nonblank(explanation) ?? nonblank(excerpt)
    }
}

extension RepoPreview {
    /// Reports only absent repository metadata; source facts may still explain the project.
    public var isRepositoryDescriptionMissing: Bool {
        !isWalkthrough && nonblank(description) == nil
    }

    /// The same entry owns the summary, cited setup file and evidence-sheet target.
    public var setupEvidenceEntry: EvidenceEntry? {
        evidenceEntries.first { $0.sectionKind == "setup" }
    }
    public var setupSummary: String? {
        setupEvidenceEntry?.claim.readableSourceSummary ?? nonblank(setupSection?.body)
    }
    public var setupSource: Source? {
        setupEvidenceEntry?.claim.allSources.first { $0.kind == "file" && nonblank($0.ref) != nil }
    }
}

private func nonblank(_ value: String?) -> String? {
    guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return value
}

/// Pick a short reading path without changing the original claims or their IDs.
public struct ProjectBrief: Sendable {
    public let purpose: String?
    public let purposeID: String?
    public let example: EvidenceEntry?
    public let sources: [EvidenceEntry]
    public let contribution: (source: EvidenceEntry, summary: String)?

    init(_ repo: RepoPreview) {
        let entries = repo.evidenceEntries
        let files = entries.filter { $0.claim.source.kind == "file" }
        let passages = files.filter {
            $0.claim.label == "README passage" && $0.claim.status == .supported && Self.prose($0.claim.excerpt) != nil
        }
        let readme = passages.first { !$0.claim.source.ref.contains("/") }
        let description = nonblank(repo.description)
        let summary = readme.flatMap { Self.prose($0.claim.excerpt) }
        // A long introductory paragraph can be a status report or project
        // history. Prefer the concise repository summary when it stands alone.
        let concise = description.map { (30...120).contains($0.count) } ?? false
        let useReadme = summary.map { $0.count <= (concise ? 190 : 310) || description == nil } ?? false
        purpose = useReadme ? summary : description
        purposeID = useReadme ? readme?.id : entries.first { $0.claim.source.ref == "description" }?.id
        let usage = files.first {
            $0.sectionKind == "how" && $0.claim.label == "Usage example"
                && $0.claim.status == .supported && nonblank($0.claim.excerpt) != nil
        }
        example = usage
        contribution = files.lazy.compactMap { entry -> (EvidenceEntry, String)? in
            guard entry.sectionKind == "decision", entry.claim.label == "Contribution document",
                  entry.claim.status == .supported, let summary = Self.prose(entry.claim.excerpt),
                  let url = entry.claim.source.url, url.hasPrefix("https://github.com/\(repo.slug)/blob/"),
                  let commit = URL(string: url)?.pathComponents.dropFirst(4).first,
                  commit.utf8.count == 40, commit.allSatisfy(\.isHexDigit),
                  entry.claim.source.lines != nil else { return nil }
            return (entry, summary)
        }.first
        let useful = files.filter { $0.claim.label != "README passage" || Self.prose($0.claim.excerpt) != nil }
        var seen = Set<String>()
        let priorities = [readme, usage, useful.first { $0.sectionKind == "decision" },
                          useful.first { $0.sectionKind == "setup" }].compactMap { $0 }
        sources = (priorities + useful).filter { seen.insert($0.id).inserted }
    }

    // Older deployments may still send a badge or an underlined title.
    private static func prose(_ quote: String?) -> String? {
        guard let text = nonblank(quote)?.trimmingCharacters(in: .whitespacesAndNewlines),
              ![".. ", "![", "[!", "<", "#", "|", "+--"].contains(where: text.hasPrefix),
              !text.contains("shields.io"), !text.contains("/badge.svg"),
              !text.split(whereSeparator: \.isNewline).contains(where: {
                  $0.count > 2 && $0.allSatisfy { "=-~^".contains($0) }
              }) else { return nil }
        guard text.range(of: #"^\**\[[^\]]+\]\([^)]+\)\**[.!]?$"#, options: .regularExpression) == nil else { return nil }
        let cleaned = text
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"`([^`]+)`_"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
        let paragraphs = cleaned.components(separatedBy: "\n\n").compactMap { paragraph -> String? in
            let line = paragraph.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return nonblank(line.hasPrefix("> ") ? String(line.dropFirst(2)) : line)
        }
        guard var first = paragraphs.first else { return nil }
        for next in paragraphs.dropFirst() {
            if let last = first.last, !last.isPunctuation { first += "." }
            first += " " + next
        }
        return first
    }
}

extension RepoPreview {
    public var projectBrief: ProjectBrief { ProjectBrief(self) }
}

extension EvidenceEntry {
    public var topic: String {
        switch claim.label {
        case "README passage":
            if claim.source.ref.contains("/") {
                return claim.source.ref.split(separator: "/").dropLast().last.map(String.init) ?? "Documentation"
            }
            return "What it does"
        case "Usage example": return "Example"
        case "Contribution document": return "Contributing"
        case "Testing document": return "Tests"
        case "Architecture document": return "Architecture"
        case "GitHub description": return "Description"
        case "GitHub primary language": return "Language"
        default:
            if claim.label.hasPrefix("Why this is") { return "Project type" }
            if claim.label.hasPrefix("Declares command ") { return String(claim.label.dropFirst(17)).capitalized }
            if claim.label.hasPrefix("Declares ") { return String(claim.label.dropFirst(9)) }
            return claim.label
        }
    }
}

/// Format the small preview only. The full excerpt and its line range stay intact
/// for inspection. Never infer a return value by evaluating code or comments.
public struct DocumentedExample: Sendable {
    public let operation: String
    public let output: String?

    public init(_ excerpt: String) {
        let lines = excerpt.split(whereSeparator: \.isNewline).map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let indent = lines.map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
        var code = lines.map { String($0.dropFirst(indent)) }
        var result: String?
        if let first = code.first, first.hasPrefix(">>> ") {
            let input = code.prefix { $0.hasPrefix(">>> ") || $0.hasPrefix("... ") || $0 == "..." }
            let values = code.dropFirst(input.count)
            if let value = values.first, !value.hasPrefix("Traceback"), !value.hasPrefix("<"),
               !values.contains(where: { $0.hasPrefix(">>> ") }) {
                code = input.filter { $0 != "..." }.map { String($0.dropFirst(4)) }
                result = values.joined(separator: "\n")
            }
        } else if let i = code.firstIndex(where: { $0.hasPrefix("//=>") || $0.hasPrefix("# =>") }), i > 0 {
            result = nonblank(String(code[i].dropFirst(4)).trimmingCharacters(in: .whitespaces))
            code = Array(code.prefix(i))
        } else if code.first?.hasPrefix("$ ") == true {
            code = Array(code.prefix(1))
        } else if let i = code.firstIndex(where: { $0.hasPrefix("print(") && $0.hasSuffix(")") }) {
            code = Array(code.prefix(i + 1))
        }
        if let first = code.first, first.contains("<<"), let marker = first.components(separatedBy: "<<").last,
           code.last == marker.trimmingCharacters(in: CharacterSet(charactersIn: " '" + "\"")), code.count > 2 {
            code.removeFirst()
            code.removeLast()
        }
        if result != nil || code.count > 4 {
            let body = code.drop(while: { $0.hasPrefix("import ") || $0.hasPrefix("from ") })
            if !body.isEmpty { code = Array(body) }
        }
        operation = code.map { line in
            line.replacingOccurrences(of: #"(?<=\S) {3,}(?=# )"#, with: "  ", options: .regularExpression)
        }.joined(separator: "\n")
        output = result
    }
}
