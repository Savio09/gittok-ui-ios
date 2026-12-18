import Foundation

extension Claim {
    /// Display supplied source interpretation without turning a quote into a new claim.
    /// Evidence status and execution qualification remain separate in the view.
    public var readableSourceSummary: String? {
        nonblank(explanation) ?? nonblank(excerpt)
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

    init(_ repo: RepoPreview) {
        let entries = repo.evidenceEntries
        let files = entries.filter { $0.claim.source.kind == "file" }
        let passages = files.filter {
            $0.claim.label == "README passage" && $0.claim.status == .supported && Self.prose($0.claim.excerpt) != nil
        }
        let readme = passages.first { !$0.claim.source.ref.contains("/") }
        let description = nonblank(repo.description)
        let summary = readme.flatMap { Self.prose($0.claim.excerpt) }
        let useReadme = summary.map { $0.count <= 310 || description == nil } ?? false
        purpose = useReadme ? summary : description
        purposeID = useReadme ? readme?.id : entries.first { $0.claim.source.ref == "description" }?.id
        let usage = files.first {
            $0.sectionKind == "how" && $0.claim.label == "Usage example"
                && $0.claim.status == .supported && nonblank($0.claim.excerpt) != nil
        }
        example = usage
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
        let display = text.replacingOccurrences(of: #"\[([^\]]+)\]\(https?://[^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "``", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return display.hasPrefix("> ") ? String(display.dropFirst(2)) : display
    }
}

extension RepoPreview {
    public var projectBrief: ProjectBrief { ProjectBrief(self) }
}

extension EvidenceEntry {
    public var topic: String {
        switch claim.label {
        case "README passage": return "What it does"
        case "Usage example": return "Example"
        case "Contribution document": return "Contributing"
        case "Testing document": return "Tests"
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
