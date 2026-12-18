import SwiftUI
import GitTokCore

struct SetupSummaryRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let summary: SetupSummary?

    var body: some View {
        if let summary {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Label("Quick setup", systemImage: "terminal")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Folio.ink)
                    if let runtime = summary.runtime, !runtime.isEmpty {
                        Text(runtime)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Folio.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Folio.paper, in: Capsule())
                            .overlay(Capsule().stroke(Folio.rule, lineWidth: 0.75))
                    }
                    Spacer(minLength: 4)
                    if let burden = summary.burdenLabel {
                        Text(burden)
                            .font(.caption2)
                            .foregroundStyle(Folio.secondary)
                    }
                }

                if let command = summary.command, !command.isEmpty {
                    Text(command)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Folio.ink)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    if let sourceRef = summary.sourceRef, !sourceRef.isEmpty {
                        Label("From \(sourceRef)", systemImage: "doc.text")
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Text(ExecutionEvidence.label(for: summary.evidenceMode))
                }
                .font(.caption2)
                .foregroundStyle(Folio.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Folio.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Folio.rule, lineWidth: 0.75))
            .accessibilityElement(children: .combine)
        } else {
            Label("Setup steps inspected when you open preview", systemImage: "wrench.and.screwdriver")
                .font(.caption)
                .foregroundStyle(Folio.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
