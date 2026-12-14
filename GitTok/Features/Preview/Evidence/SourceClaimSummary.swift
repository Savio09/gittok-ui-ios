import SwiftUI
import GitTokCore

/// Readable source facts remain distinct from an accepted narrated walkthrough.
struct SourceClaimSummaries: View {
    let page: PreviewPage
    let onEvidence: (String?) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(page.claims.prefix(2).enumerated()), id: \.offset) { index, claim in
                summary(claim, at: index)
            }
            if page.claims.count > 2 {
                DisclosureGroup("More source facts (\(page.claims.count - 2))") {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(page.claims.enumerated()).dropFirst(2), id: \.offset) { index, claim in
                            summary(claim, at: index)
                        }
                    }.padding(.top, 10)
                }.font(.footnote).tint(Folio.paper)
            }
        }.foregroundStyle(Folio.paper)
    }
    private func summary(_ claim: Claim, at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(claim.label).font(.footnote.weight(.semibold))
            Text("Evidence: \(claim.status.title)").font(.caption2).foregroundStyle(Folio.paper.opacity(0.8))
            Text(claim.readableSourceSummary ?? "No explanation was supplied for this source claim.")
                .font(.footnote).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let limit = claim.limit, !limit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(limit).font(.caption).foregroundStyle(Folio.paper.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            }
            if page.evidenceIDs.indices.contains(index), !page.evidenceIDs[index].isEmpty {
                Button { onEvidence(page.evidenceIDs[index]) } label: {
                    Label("Inspect this source", systemImage: "link").font(.caption.weight(.semibold)).frame(minHeight: 44)
                }.accessibilityIdentifier("source.fact.\(index)").accessibilityLabel("Inspect source: \(claim.label)")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
