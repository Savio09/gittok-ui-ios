import SwiftUI
import GitTokCore

/// Repo-type-adaptive technical blueprint derived strictly from commit-pinned
/// source tree, manifests, and inspected code (never README prose).
struct AdaptivePreviewCard: View {
    let repo: RepoPreview
    let blueprint: AdaptiveBlueprint

    private var accent: Color { Folio.tint(for: repo.kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            Text(verbatim: blueprint.summary)
                .font(.subheadline)
                .lineSpacing(3)
                .foregroundStyle(Folio.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("adaptive.summary")

            if blueprint.lens == .cli, !blueprint.commands.isEmpty {
                cliCommandStrip
            }

            if blueprint.lens == .library, let callout = blueprint.packageCallout {
                libraryCallout(callout)
            }

            if !blueprint.highlights.isEmpty {
                highlightsSection
            }

            if !blueprint.entryPoints.isEmpty {
                entryPointsSection
            }

            if !blueprint.modules.isEmpty {
                ModuleMapSection(modules: blueprint.modules, accent: accent)
            }

            provenanceFooter
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Folio.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Folio.rule))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("adaptive.card")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: blueprint.lens.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Folio.ink)
                    .frame(width: 28, height: 28)
                    .background(accent.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                Text(blueprint.lens.eyebrow)
                    .font(.caption2.weight(.semibold))
                    .tracking(0.8)
                    .foregroundStyle(Folio.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
            }
            Text(blueprint.lens.title)
                .font(Folio.serif(24))
                .foregroundStyle(Folio.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("adaptive.lens")
            if blueprint.lens.isUnconfirmed {
                Text("Partial tree · type unconfirmed")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Folio.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Folio.paper, in: Capsule())
                    .overlay(Capsule().stroke(Folio.rule))
            }
        }
    }

    private var cliCommandStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Declared commands")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Folio.paper.opacity(0.75))
            FolioFlowLayout(spacing: 8) {
                ForEach(blueprint.commands) { cmd in
                    if let url = cmd.safeURL {
                        Link(destination: url) {
                            HStack(spacing: 4) {
                                Text(verbatim: cmd.label)
                                    .font(.caption.monospaced().weight(.semibold))
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2)
                            }
                            .foregroundStyle(Folio.paper)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(minHeight: 44)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }
                    } else {
                        Text(verbatim: cmd.label)
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(Folio.paper)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.09, green: 0.14, blue: 0.14), in: RoundedRectangle(cornerRadius: 12))
    }

    private func libraryCallout(_ callout: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "cube.box")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Folio.accentText)
            Text(verbatim: callout)
                .font(.caption.monospaced().weight(.medium))
                .foregroundStyle(Folio.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Folio.paper, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Folio.rule))
    }

    private var highlightsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(blueprint.lens.highlightsHeading)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Folio.secondary)
            if blueprint.lens == .backend || blueprint.lens == .frontend || blueprint.lens == .mobile {
                FolioFlowLayout(spacing: 8) {
                    ForEach(blueprint.highlights) { item in
                        highlightPill(item)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(blueprint.highlights) { item in
                        surfaceRow(item)
                    }
                }
            }
        }
        .accessibilityIdentifier("adaptive.highlights")
    }

    @ViewBuilder
    private func highlightPill(_ item: CodeSurface) -> some View {
        let isMono = item.kind == "route" || item.kind == "container" || item.kind == "script"
        let pillContent = HStack(spacing: 5) {
            Text(verbatim: item.label)
                .font(isMono ? .caption.monospaced().weight(.medium) : .caption.weight(.medium))
                .foregroundStyle(Folio.ink)
                .fixedSize(horizontal: false, vertical: true)
            if item.safeURL != nil {
                Image(systemName: "arrow.up.right")
                    .font(.caption2)
                    .foregroundStyle(Folio.accentText)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minHeight: item.safeURL == nil ? nil : 44)
        .background(Folio.paper, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Folio.rule))

        if let url = item.safeURL {
            Link(destination: url) { pillContent }
        } else {
            pillContent
        }
    }

    private var entryPointsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Entry points")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Folio.secondary)
            ForEach(blueprint.entryPoints) { entry in
                surfaceRow(entry)
            }
        }
        .accessibilityIdentifier("adaptive.entrypoints")
    }

    @ViewBuilder
    private func surfaceRow(_ surface: CodeSurface) -> some View {
        let rowBody = HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: surface.label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Folio.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let path = surface.path, !path.isEmpty {
                    let loc = surface.lines.map { "\(path)#L\($0)" } ?? path
                    Text(verbatim: loc)
                        .font(.caption.monospaced())
                        .foregroundStyle(Folio.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let detail = surface.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(Folio.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if surface.safeURL != nil {
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Folio.accentText)
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(Rectangle())

        if let url = surface.safeURL {
            Link(destination: url) { rowBody }
                .buttonStyle(PressFeedbackStyle())
        } else {
            rowBody
        }
    }

    private var provenanceFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(spacing: 6) {
                Text(blueprint.provenanceLabel)
                    .font(.caption2)
                    .foregroundStyle(Folio.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let sha = blueprint.commitShort {
                    Spacer(minLength: 4)
                    Text(verbatim: sha)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Folio.secondary)
                }
            }
            .accessibilityIdentifier("adaptive.provenance")
        }
    }
}

private struct ModuleMapSection: View {
    let modules: [ArchitectureModule]
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Codebase modules")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Folio.secondary)
            FolioFlowLayout(spacing: 8) {
                ForEach(modules) { module in
                    moduleChip(module)
                }
            }
        }
        .accessibilityIdentifier("adaptive.modules")
    }

    @ViewBuilder
    private func moduleChip(_ module: ArchitectureModule) -> some View {
        let chip = HStack(spacing: 6) {
            Text(verbatim: module.path + "/")
                .font(.caption.monospaced().weight(.medium))
                .foregroundStyle(Folio.ink)
            Text(verbatim: module.role)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(accent)
            Text(verbatim: "\(module.fileCount)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Folio.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minHeight: 44)
        .background(Folio.paper, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Folio.rule))

        if let url = module.safeURL {
            Link(destination: url) { chip }
                .buttonStyle(PressFeedbackStyle())
        } else {
            chip
        }
    }
}
