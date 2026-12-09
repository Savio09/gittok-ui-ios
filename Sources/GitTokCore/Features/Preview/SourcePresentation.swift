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
