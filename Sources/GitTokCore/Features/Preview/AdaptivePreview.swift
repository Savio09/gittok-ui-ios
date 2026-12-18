import Foundation

/// Visual and structural lens that adapts DetailView to a repository's type.
public enum AdaptivePreviewLens: String, Equatable, Sendable {
    case frontend
    case backend
    case library
    case cli
    case mobile
    case other

    public init(kind: String) {
        self = Self(rawValue: kind.lowercased()) ?? .other
    }

    public var title: String {
        switch self {
        case .frontend: "Web App Blueprint"
        case .backend: "Service & API Surface"
        case .library: "Package & Public API"
        case .cli: "Command & Binary Surface"
        case .mobile: "Mobile App Blueprint"
        case .other: "Codebase Map"
        }
    }

    public var eyebrow: String {
        switch self {
        case .frontend: "FRONTEND · CODE-DERIVED"
        case .backend: "BACKEND · CODE-DERIVED"
        case .library: "LIBRARY · CODE-DERIVED"
        case .cli: "CLI · CODE-DERIVED"
        case .mobile: "MOBILE · CODE-DERIVED"
        case .other: "CODEBASE · TYPE UNCONFIRMED"
        }
    }

    public var systemImage: String {
        switch self {
        case .frontend: "macwindow"
        case .backend: "server.rack"
        case .library: "shippingbox"
        case .cli: "terminal"
        case .mobile: "iphone"
        case .other: "folder.badge.questionmark"
        }
    }

    public var highlightsHeading: String {
        switch self {
        case .frontend: "App surface"
        case .backend: "API & service surface"
        case .library: "Public API & package"
        case .cli: "Commands & flags"
        case .mobile: "Platforms & screens"
        case .other: "Observed structure"
        }
    }

    public var isUnconfirmed: Bool { self == .other }
}

/// View-ready adaptive technical blueprint derived from commit-pinned code.
public struct AdaptiveBlueprint: Equatable, Sendable {
    public let lens: AdaptivePreviewLens
    public let summary: String
    public let commitShort: String?
    public let modules: [ArchitectureModule]
    public let entryPoints: [CodeSurface]
    public let highlights: [CodeSurface]
    public let commands: [CodeSurface]
    public let packageCallout: String?
    public let readmeIndependent: Bool
    public let provenanceLabel: String
}

extension RepoPreview {
    /// Returns the code-derived adaptive blueprint when the backend supplied one.
    public var adaptiveBlueprint: AdaptiveBlueprint? {
        guard let arch = architecture else { return nil }
        let lens = AdaptivePreviewLens(kind: arch.lens.isEmpty ? kind : arch.lens)
        let allHighlights = arch.highlights ?? []
        let commands = lens == .cli ? allHighlights.filter { $0.kind == "command" } : []
        let remainingHighlights = lens == .cli
            ? allHighlights.filter { $0.kind != "command" }
            : allHighlights

        let packageCallout: String?
        if lens == .library {
            let pkg = allHighlights.first { $0.kind == "package" }?.label
            let deps = allHighlights.first { $0.kind == "dependency_footprint" }?.label
            let parts = [pkg, deps].compactMap { $0 }
            packageCallout = parts.isEmpty ? nil : parts.joined(separator: " · ")
        } else {
            packageCallout = nil
        }

        let shortCommit = arch.commit.flatMap { $0.isEmpty ? nil : String($0.prefix(7)) }
        let provenance = arch.readmeIndependent
            ? "Derived from source code · README not required · Not executed"
            : "Derived from source code · Not executed"

        return AdaptiveBlueprint(
            lens: lens,
            summary: arch.summary,
            commitShort: shortCommit,
            modules: arch.modules ?? [],
            entryPoints: arch.entryPoints ?? [],
            highlights: remainingHighlights,
            commands: commands,
            packageCallout: packageCallout,
            readmeIndependent: arch.readmeIndependent,
            provenanceLabel: provenance
        )
    }
}
