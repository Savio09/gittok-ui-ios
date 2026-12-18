import Foundation

public enum EvidenceStatus: String, Codable, Sendable {
    case supported, inferred, unknown
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
    public var title: String { rawValue.capitalized }
}

public struct Source: Codable, Hashable, Sendable {
    public let kind: String?
    public let ref: String
    public let lines: String?
    public let url: String?
}
public struct Claim: Codable, Sendable {
    public let id: String?
    public let label: String
    public let source: Source
    public let additionalSources: [Source]?
    public let excerpt: String?
    public let explanation: String
    public let supports: String?
    public let limit: String?
    public let confidence: String?
    public let stance: String?
    public let evidenceStatus: EvidenceStatus?
    public let visual: StoryVisual?
    public var status: EvidenceStatus { evidenceStatus ?? .unknown }
    public var allSources: [Source] { [source] + (additionalSources ?? []) }
    private enum CodingKeys: String, CodingKey {
        case id, label, source, additionalSources, excerpt, explanation, supports, limit, confidence, stance, evidenceStatus, visual
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(String.self, forKey: .id)
        label = try values.decode(String.self, forKey: .label)
        source = try values.decode(Source.self, forKey: .source)
        additionalSources = try values.decodeIfPresent([Source].self, forKey: .additionalSources)
        excerpt = try values.decodeIfPresent(String.self, forKey: .excerpt)
        explanation = try values.decode(String.self, forKey: .explanation)
        supports = try values.decodeIfPresent(String.self, forKey: .supports)
        limit = try values.decodeIfPresent(String.self, forKey: .limit)
        confidence = try values.decodeIfPresent(String.self, forKey: .confidence)
        stance = try values.decodeIfPresent(String.self, forKey: .stance)
        evidenceStatus = try values.decodeIfPresent(EvidenceStatus.self, forKey: .evidenceStatus)
        // Additive presentation data must never make the accepted evidence unreadable.
        visual = try? values.decodeIfPresent(StoryVisual.self, forKey: .visual)
    }
}
public struct Metric: Codable, Sendable {
    public let key: String
    public let label: String
    public let value: String
    public let source: Source?
    public let confidence: String?
    public let evidenceStatus: EvidenceStatus?
    public var status: EvidenceStatus { evidenceStatus ?? .unknown }
}
public struct PreviewSection: Codable, Sendable {
    public let id: String?
    public let media: PreviewMedia?
    public let kind: String
    public let title: String
    public let body: String?
    public let claims: [Claim]?
    public let evidenceMode: String?
    public let storyboard: Storyboard?
    private enum CodingKeys: String, CodingKey {
        case id, media, kind, title, body, claims, evidenceMode, storyboard
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(String.self, forKey: .id)
        media = try values.decodeIfPresent(PreviewMedia.self, forKey: .media)
        kind = try values.decode(String.self, forKey: .kind)
        title = try values.decode(String.self, forKey: .title)
        body = try values.decodeIfPresent(String.self, forKey: .body)
        claims = try values.decodeIfPresent([Claim].self, forKey: .claims)
        evidenceMode = try values.decodeIfPresent(String.self, forKey: .evidenceMode)
        storyboard = try? values.decodeIfPresent(Storyboard.self, forKey: .storyboard)
    }
}
/// Deterministic source facts retained alongside the accepted narrative.
public struct SourceContext: Codable, Sendable {
    public let scope: String
    public let commit: String?
    public let capturedAt: String?
    public let metadataObservedAt: String?
    public let sections: [PreviewSection]
    public var scopeLabel: String {
        switch scope {
        case "selected_source": "Context from the repository source inspection."
        case "story_sources": "Context is limited to the sources inspected for this walkthrough."
        case "metadata_only": "Only repository metadata is available for this context."
        default: "The scope of this source context is unknown."
        }
    }
    public var metadataObservedDate: Date? {
        guard let metadataObservedAt else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: metadataObservedAt) ?? ISO8601DateFormatter().date(from: metadataObservedAt)
    }
}
public struct ReadinessSignal: Codable, Hashable, Identifiable, Sendable {
    public let key: String
    public let label: String
    public let state: String
    public let basis: String
    public var id: String { key }
    public var isPass: Bool { state == "pass" }
    public var isSourceBacked: Bool { basis == "source" }
}

public struct ContributionReadiness: Codable, Hashable, Sendable {
    public let status: String
    public let signals: [ReadinessSignal]
    public var isReady: Bool { status == "ready" }
    public var statusTitle: String {
        switch status {
        case "ready": "Ready to contribute"
        case "partial": "Active · inspect source"
        default: "Limited signals"
        }
    }
    public var statusSymbol: String {
        switch status {
        case "ready": "checkmark.seal.fill"
        case "partial": "clock.badge.checkmark"
        default: "info.circle"
        }
    }
}

public struct SetupSummary: Codable, Hashable, Sendable {
    public let runtime: String?
    public let command: String?
    public let burden: String?
    public let evidenceMode: String?
    public let sourceRef: String?
    public var burdenLabel: String? {
        switch burden {
        case "low": "Low setup"
        case "moderate": "Moderate setup"
        case "heavy": "Heavy setup"
        default: nil
        }
    }
}

public struct ArchitectureModule: Codable, Hashable, Identifiable, Sendable {
    public let name: String
    public let path: String
    public let role: String
    public let fileCount: Int
    public let url: String?
    public var id: String { path }
    public var safeURL: URL? { SafeURL.link(url) }
}

public struct CodeSurface: Codable, Hashable, Identifiable, Sendable {
    public let kind: String
    public let label: String
    public let detail: String?
    public let path: String?
    public let lines: String?
    public let url: String?
    public var id: String { "\(kind)|\(label)|\(path ?? "")|\(lines ?? "")" }
    public var safeURL: URL? { SafeURL.link(url) }
}

public struct CodeArchitecture: Codable, Hashable, Sendable {
    public let lens: String
    public let summary: String
    public let readmeIndependent: Bool
    public let evidenceMode: String
    public let commit: String?
    public let modules: [ArchitectureModule]?
    public let entryPoints: [CodeSurface]?
    public let highlights: [CodeSurface]?
}

public struct NarratedWalkthrough: Codable, Sendable {
    public let tier: String
    public let provider: String?
    public let model: String?
    public let commit: String?
    public let evidenceMode: String
    public let sections: [PreviewSection]

    public var isAIEnhanced: Bool { tier == "ai_enhanced" }
    public var badgeTitle: String {
        isAIEnhanced ? "AI-enhanced · Cited from source" : "Code-derived · Free"
    }
}

public struct RuntimeObservation: Codable, Equatable, Sendable {
    public let observationId: String
    public let repoId: Int64
    public let slug: String
    public let commit: String
    public let recipe: String
    public let command: String
    public let exitCode: Int
    public let stdout: String?
    public let stderr: String?
    public let durationMs: Int
    public let isolation: String
    public let observedAt: String
    public let evidenceMode: String
}

public struct SandboxStatus: Codable, Equatable, Sendable {
    public let eligibility: String
    public let recipe: String?
    public let reason: String
    public let status: String
    public let evidenceMode: String
    public let observation: RuntimeObservation?

    public var isObservedRunning: Bool {
        status == "observed_running" && evidenceMode == "observed_running" && observation != nil
    }
    public var isQueued: Bool { status == "queued" }
    public var statusBadgeTitle: String {
        if isObservedRunning { return "Observed running" }
        if isQueued { return "Sandbox queued" }
        return "Static only"
    }
}

public struct RepoPreview: Codable, Identifiable, Sendable {
    public var recording: RuntimeRecording? = nil
    public var indexRevision: String? = nil
    public var sourceTrace: SourceTrace? = nil
    var setupGuide: [SetupDeclaration]? = nil
    var repositoryNotes: [ReaderInterpretation]? = nil
    public var readerPending: Bool? = nil
    public let presentation: String?
    public var isWalkthrough: Bool { presentation == "walkthrough" }
    public let media: PreviewMedia?
    public let fit: PreviewFit?
    public var readiness: ContributionReadiness? = nil
    public var cardSetupSummary: SetupSummary? = nil
    public var architecture: CodeArchitecture? = nil
    public var narratedWalkthrough: NarratedWalkthrough? = nil
    public var sandbox: SandboxStatus? = nil
    public let signals: [PreviewSignal]?
    public let id: String
    public let githubId: Int64?
    public let owner: String
    public let name: String
    public let slug: String
    public let kind: String
    public let language: String?
    public let headline: String?
    public let description: String
    public let githubUrl: String
    public let license: String?
    public let metrics: [Metric]?
    public let sections: [PreviewSection]?
    public let sourceContext: SourceContext?
    public let kindEvidenceStatus: EvidenceStatus?
    public let evidenceMode: String?
    public var kindStatus: EvidenceStatus { kindEvidenceStatus ?? .unknown }
    public var kindTitle: String {
        switch kind {
        case "frontend": "Frontend"
        case "backend": "Backend"
        case "library": "Library"
        case "cli": "Command line"
        case "mobile": "Mobile"
        default: "Unclassified"
        }
    }
    /// Presentation-friendly category that avoids shouting "Unclassified" on cards.
    public var displayCategory: String {
        if kind != "other", !kind.isEmpty { return kindTitle }
        if let language, !language.isEmpty { return language }
        return "Open source"
    }
    public var executionLabel: String {
        ExecutionEvidence.label(for: evidenceMode)
    }
    private enum CodingKeys: String, CodingKey {
        case recording, indexRevision, sourceTrace, setupGuide, repositoryNotes, readerPending
        case presentation, media, fit, readiness
        case cardSetupSummary = "setupSummary"
        case architecture, narratedWalkthrough, sandbox
        case signals, id, githubId, owner, name, slug, kind, language, headline, description
        case githubUrl, license, metrics, sections, sourceContext, kindEvidenceStatus, evidenceMode
    }
}
/// Background preparation never changes the provenance of its preview.
public struct WalkthroughJob: Codable, Sendable {
    public let id: String
    public let state: String
    public let stage: String?
    public let pollAfterMs: Int?
    public let preview: RepoPreview?
    public let message: String?
    public var isPending: Bool { ["queued", "reading", "writing", "reviewing"].contains(state) }
    public var pollingDelay: Duration { .milliseconds(min(5_000, max(250, pollAfterMs ?? 1_000))) }
    public var progressLabel: String {
        switch state {
        case "reading": "Reading the project’s sources…"
        case "writing": "Preparing the walkthrough…"
        case "reviewing": "Checking the walkthrough’s sources…"
        default: "Preparing the walkthrough…"
        }
    }
}
public struct Feed: Codable, Sendable {
    public var subtitle: String? = nil
    public let items: [RepoPreview]
    public let nextCursor: String?
}
public enum Wire {
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}
public struct RepoAddress: Hashable, Sendable {
    public let owner: String
    public let name: String
    public var slug: String { "\(owner)/\(name)" }
    public init(_ value: String) throws {
        let parts = value.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw APIError.invalidRepository }
        let owner = String(parts[0]), name = String(parts[1])
        let ownerChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        let repoChars = ownerChars.union(CharacterSet(charactersIn: "._"))
        guard !owner.isEmpty, owner.count <= 39, !name.isEmpty, name.count <= 100,
              owner.unicodeScalars.allSatisfy(ownerChars.contains), name.unicodeScalars.allSatisfy(repoChars.contains),
              name != ".", name != ".." else { throw APIError.invalidRepository }
        self.owner = owner; self.name = name
    }
}
public enum SafeURL {
    public static func link(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

/// Execution knowledge is independent of confidence and evidence status.
public enum ExecutionEvidence {
    public static func label(for mode: String?) -> String {
        switch mode {
        case "not_executed": "Not executed"
        case "observed_running": "Observed running"
        default: "Execution unknown"
        }
    }
}
