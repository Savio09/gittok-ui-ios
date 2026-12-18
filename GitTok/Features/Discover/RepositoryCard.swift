import SwiftUI
import GitTokCore

struct FolioStoryCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var metadataFontSize: CGFloat = 11
    let repo: RepoPreview
    let reasons: [ProfileRanking.Reason]
    let onOpen: () -> Void
    let onEvidence: () -> Void
    var onSkip: (() -> Void)? = nil

    private var hasArtwork: Bool {
        (repo.media?.renderingKind == .image && repo.media?.safeURL != nil)
            || repo.evidenceEntries.contains { !$0.claim.allSources.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 11) {
                if !dynamicTypeSize.isAccessibilitySize { RepositoryMark(repo: repo) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(repo.owner)
                        .font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("repo.owner.\(repo.slug)")
                    Text(repo.displayCategory.uppercased())
                        .font(.system(size: metadataFontSize, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(Folio.secondary)
                        .accessibilityIdentifier("repo.metadata.\(repo.slug)")
                }
                Spacer(minLength: 8)
                BookmarkButton(repo: repo)
            }
            .padding(.top, 16).padding(.bottom, 6)

            if hasArtwork {
                Button(action: onOpen) { RepositoryArtwork(repo: repo) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Read about \(repo.name)")
                    .accessibilityIdentifier("repo.\(repo.slug)")
            }

            Button(action: onOpen) {
                Text(repo.name)
                    .font(Folio.serif(31, relativeTo: .largeTitle))
                    .tracking(-0.8)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(hasArtwork ? "repo.title.\(repo.slug)" : "repo.\(repo.slug)")
            .padding(.top, hasArtwork ? 10 : 0)

            if !repo.description.isEmpty {
                Text(repo.description)
                    .font(.callout).lineSpacing(2)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                    .foregroundStyle(Folio.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            RepositoryStats(repo: repo).padding(.vertical, 10)

            if let readiness = repo.readiness {
                ReadinessStrip(readiness: readiness)
                    .padding(.bottom, 10)
                    .accessibilityIdentifier("feed.readiness.\(repo.slug)")
            }

            SetupSummaryRow(summary: repo.cardSetupSummary)
                .padding(.bottom, 12)
                .accessibilityIdentifier("feed.setup.\(repo.slug)")

            if let fitSummary = repo.fit?.summary, !fitSummary.isEmpty {
                Label(fitSummary, systemImage: "sparkles")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Folio.accentText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Folio.accentLight, in: Capsule())
                    .padding(.bottom, 12)
                    .accessibilityIdentifier("feed.reasons.\(repo.slug)")
            } else if !reasons.isEmpty {
                FolioFlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(Array(reasons.prefix(3).enumerated()), id: \.offset) { _, reason in
                        Label(reason.shortLabel, systemImage: "sparkles")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Folio.accentText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Folio.accentLight, in: Capsule())
                    }
                }
                .padding(.bottom, 12)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("feed.reasons.\(repo.slug)")
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) { actions }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { actions }
                    VStack(alignment: .leading, spacing: 4) { actions }
                }
            }
        }
        .padding(.bottom, 18)
        .overlay(alignment: .top) { Rectangle().fill(Folio.rule).frame(height: 1) }
    }

    @ViewBuilder private var actions: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                Text("Open preview")
                Image(systemName: "arrow.forward")
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Folio.paper)
            .padding(.horizontal, 18).frame(minHeight: 44).background(Folio.olive, in: Capsule())
        }
        .buttonStyle(PressFeedbackStyle())
        .accessibilityIdentifier("preview.open.\(repo.slug)")

        Button(action: onEvidence) {
            Label(repo.sourceCount > 0 ? "\(repo.sourceCount) sources" : "View sources", systemImage: "link")
                .font(.footnote.weight(.medium))
                .frame(minHeight: 44)
        }
        .foregroundStyle(Folio.secondary)
        .accessibilityIdentifier("sources.\(repo.slug)")

        if let onSkip {
            Button(action: onSkip) {
                Label("Skip", systemImage: "xmark")
                    .font(.footnote.weight(.medium))
                    .frame(minHeight: 44)
            }
            .foregroundStyle(Folio.secondary)
            .accessibilityLabel("Skip \(repo.name)")
            .accessibilityIdentifier("preview.skip.\(repo.slug)")
        }
    }
}
