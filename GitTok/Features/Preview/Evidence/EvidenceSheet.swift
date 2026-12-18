import SwiftUI
import GitTokCore

struct EvidenceItem: Identifiable {
    let id: String
    let title: String
    let topic: String
    let status: EvidenceStatus
    let sources: [Source]
    let excerpt: String?
    let explanation: String
    let supports: String?
    let limit: String?
    let evidenceMode: String?
    init(entry: EvidenceEntry) {
        if entry.topic.count > 28, let lines = entry.claim.source.lines {
            topic = "L" + lines.split(separator: "-").prefix(1).joined()
        } else {
            topic = entry.topic
        }
        id = entry.id; title = entry.claim.label; status = entry.claim.status; sources = entry.claim.allSources
        excerpt = entry.claim.excerpt; explanation = entry.claim.explanation; supports = entry.claim.supports; limit = entry.claim.limit; evidenceMode = entry.evidenceMode
    }
    init(metric: Metric, index: Int) {
        topic = metric.label
        id = "metric|\(index)|\(metric.key)"; title = "\(metric.label): \(metric.value)"; status = metric.status
        sources = metric.source.map { [$0] } ?? []; excerpt = nil; explanation = "This repository note is attributed to the source below."
        supports = nil; limit = "Repository metadata does not verify runtime behavior."
        evidenceMode = ["metadata", "api"].contains(metric.source?.kind ?? "") ? "not_executed" : nil
    }
}
struct EvidencePresentation: Identifiable {
    let id = UUID()
    let repo: RepoPreview
    let items: [EvidenceItem]
    let brief: ProjectBrief
    let trace: SourceTrace?
    let purpose: String?
    let selectedID: String?
    let sourceAdmission: SourceEvidenceAdmission?
    let paidPresentationToken: UUID?
    init(repo: RepoPreview, trace: SourceTrace? = nil, guidePurpose: String? = nil, selectedID: String? = nil, metric: Metric? = nil, metricIndex: Int = 0, paidPresentationToken: UUID? = nil, sourceAdmission: SourceEvidenceAdmission? = nil, walkthrough: NarratedWalkthrough? = nil) {
        self.sourceAdmission = sourceAdmission
        self.paidPresentationToken = paidPresentationToken
        self.repo = repo
        self.trace = metric == nil ? trace : nil
        brief = repo.projectBrief
        purpose = metric == nil ? (guidePurpose ?? brief.purpose) : nil
        self.selectedID = selectedID ?? (metric == nil && !repo.isWalkthrough ? brief.purposeID : nil)
        if let metric {
            items = [EvidenceItem(metric: metric, index: metricIndex)]
        } else if let selectedID, selectedID.hasPrefix("nw|"),
                  let nwEntries = (walkthrough ?? repo.narratedWalkthrough)?.evidenceEntries,
                  !nwEntries.isEmpty {
            items = nwEntries.map(EvidenceItem.init(entry:))
        } else {
            items = repo.evidenceEntries.map(EvidenceItem.init(entry:))
        }
    }
}

struct EvidenceSheet: View {
    let presentation: EvidencePresentation
    let sourceCheckMessage: String?
    @State private var selectedID: String?
    init(presentation: EvidencePresentation, sourceCheckMessage: String? = nil) {
        self.presentation = presentation; self.sourceCheckMessage = sourceCheckMessage
        _selectedID = State(initialValue: presentation.selectedID ?? presentation.items.first?.id)
    }
    private var item: EvidenceItem? { presentation.items.first(where: { $0.id == selectedID }) ?? presentation.items.first }
    // Preserve original entry identities for deep links, including secondary
    // metadata, without turning every GitHub field into a reading step.
    private var topics: [(offset: Int, element: EvidenceItem)] {
        let all = Array(presentation.items.enumerated())
        if presentation.repo.isWalkthrough || all.count <= 1 { return all }
        let priorities = presentation.brief.sources.map(\.id)
        let sourceTopics = priorities.compactMap { id in all.first { $0.element.id == id } }
        let extra = all.filter { candidate in
            !priorities.contains(candidate.element.id) &&
                (candidate.element.id == presentation.selectedID || candidate.element.id == presentation.brief.purposeID)
        }
        let metadata = extra.filter { $0.element.id != presentation.brief.purposeID }
        let primary = extra.filter { $0.element.id == presentation.brief.purposeID }
        return sourceTopics.isEmpty && extra.isEmpty ? all : primary + sourceTopics + metadata
    }
    var body: some View {
        VStack(spacing: 0) {
            FolioSheetHeading(eyebrow: presentation.repo.slug, title: "Project sources").padding(.horizontal, 23)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let sourceCheckMessage, sourceCheckMessage != "Repository checked." {
                            Text(sourceCheckMessage).font(.caption).foregroundStyle(Folio.secondary)
                                .accessibilityIdentifier("evidence.source-check")
                        }
                        Color.clear.frame(height: 0).id("top")
                        if topics.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(topics, id: \.element.id) { index, candidate in
                                        Button { selectedID = candidate.id } label: {
                                            Text(verbatim: candidate.topic).font(.subheadline.weight(.medium)).lineLimit(1)
                                                .padding(.horizontal, 12).frame(minHeight: 44)
                                                .foregroundStyle(item?.id == candidate.id ? Folio.paper : Folio.ink)
                                                .background(item?.id == candidate.id ? Folio.olive : Folio.paper, in: Capsule())
                                        }.accessibilityLabel(candidate.topic).accessibilityIdentifier("evidence.claim.\(index)")
                                            .accessibilityAddTraits(item?.id == candidate.id ? .isSelected : [])
                                    }
                                }
                            }
                        }
                        if let item {
                            evidenceContent(item)
                            if let trace = presentation.trace, !presentation.repo.isWalkthrough {
                                traceEvidence(trace)
                            }
                        }
                        else { StateMessage(title: "Source evidence is limited", message: "No source claims were supplied for this repository. Open the repository to investigate further.", symbol: "doc.text.magnifyingglass") }
                    }.padding(.horizontal, 23).padding(.vertical, 16)
                }.accessibilityIdentifier("evidence.scroll").onChange(of: selectedID) { _, _ in proxy.scrollTo("top", anchor: .top) }
            }
        }.background(Folio.surface).foregroundStyle(Folio.ink).presentationDetents([.fraction(0.85), .large]).presentationDragIndicator(.visible).presentationCornerRadius(28).accessibilityElement(children: .contain).accessibilityIdentifier("evidence.sheet")
    }
    private func traceEvidence(_ trace: SourceTrace) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            Text("How it works").font(Folio.serif(24)).accessibilityAddTraits(.isHeader)
            ForEach(Array(trace.blocks.enumerated()), id: \.offset) { _, block in
                if let url = trace.citation(block) {
                    Link(destination: url) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(verbatim: trace.origin == "documented_example" ? block.title : block.symbol).font(.subheadline.weight(.semibold))
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.caption)
                            }.foregroundStyle(Folio.accentText)
                            Text(verbatim: block.explanation).font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true).foregroundStyle(Folio.ink)
                        }.multilineTextAlignment(.leading).frame(minHeight: 44)
                    }
                }
            }
        }.accessibilityIdentifier("evidence.behavior")
    }
    private func evidenceContent(_ item: EvidenceItem) -> some View {
        let purpose = item.id == presentation.brief.purposeID
        let example = item.id == presentation.brief.example?.id
        let contribution = item.id == presentation.brief.contribution?.source.id
        let narrative = presentation.repo.isWalkthrough
        return VStack(alignment: .leading, spacing: 14) {
            if !narrative, !contribution, let summary = presentation.purpose {
                Text(verbatim: summary).font(purpose ? Folio.serif(25) : .subheadline)
                    .foregroundStyle(purpose ? Folio.ink : Folio.secondary)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("evidence.purpose")
            }
            if !purpose && !example || narrative {
                Text(verbatim: item.title).font(.headline).accessibilityAddTraits(.isHeader)
            }
            if !purpose && !example && !contribution && (!narrative || item.explanation != item.title) {
                Text(verbatim: item.explanation).font(.subheadline).lineSpacing(2)
                    .foregroundStyle(Folio.secondary).textSelection(.enabled)
            }
            if let source = item.sources.first, source.kind != "metadata" {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "doc.text")
                        Text(verbatim: source.ref).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .ignore).accessibilityLabel(source.ref).accessibilityIdentifier("evidence.path.0")
                        if let lines = source.lines, !lines.isEmpty { Text("L\(lines)") }
                    }.font(.caption.monospaced()).foregroundStyle(Folio.secondary).padding(12)
                    if let excerpt = item.excerpt, !excerpt.isEmpty {
                        if purpose && !narrative {
                            DisclosureGroup("Original passage") {
                                excerptText(excerpt)
                            }.font(.subheadline).tint(Folio.accentText).padding(.horizontal, 12).padding(.bottom, 12)
                        } else {
                            Divider()
                            excerptText(excerpt).padding(14)
                        }
                    }
                }.background(Folio.paper, in: RoundedRectangle(cornerRadius: 12))
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Evidence: \(item.status.title)").accessibilityIdentifier("evidence.status")
                Text("·").accessibilityHidden(true)
                Text(ExecutionEvidence.label(for: item.evidenceMode))
            }.font(.caption).foregroundStyle(Folio.secondary)
            if !purpose && !example, let supports = item.supports, !supports.isEmpty, narrative {
                Text(verbatim: supports).font(.subheadline).textSelection(.enabled)
            }
            if let limit = item.limit, !limit.isEmpty, !purpose && !example {
                DisclosureGroup("Scope of this source") {
                    Text(verbatim: limit).font(.footnote).textSelection(.enabled).padding(.vertical, 6)
                }.font(.footnote).tint(Folio.secondary)
            }
            if item.sources.isEmpty { Text("No source was supplied. Treat this note as unknown.").font(.footnote).foregroundStyle(Folio.secondary) }
            ForEach(Array(item.sources.enumerated()), id: \.offset) { index, source in
                VStack(alignment: .leading, spacing: 8) {
                    if item.sources.count > 1 { Text("Source \(index + 1) of \(item.sources.count)").font(.caption).foregroundStyle(Folio.secondary) }
                    if index > 0 { Text(source.ref).font(.system(.caption, design: .monospaced)).textSelection(.enabled).accessibilityElement(children: .ignore).accessibilityLabel(source.ref).accessibilityIdentifier("evidence.path.\(index)") }
                    if index > 0, let lines = source.lines, !lines.isEmpty { Text("Lines \(lines)").font(.caption2).foregroundStyle(Folio.secondary) }
                    if let url = SafeURL.link(source.url) {
                        Link(destination: url) { HStack { Text(index == 0 ? "View source on GitHub" : "Open supporting source \(index + 1)"); Spacer(); Image(systemName: "arrow.right") } }.buttonStyle(FolioButtonStyle(secondary: index > 0))
                    } else { Text("No usable source link was supplied.").font(.caption).foregroundStyle(Folio.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .contain).accessibilityIdentifier("evidence.source.\(index)")
            }
        }
    }
    private func excerptText(_ excerpt: String) -> some View {
        Text(verbatim: excerpt).font(.footnote.monospaced()).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("evidence.excerpt")
    }
}
