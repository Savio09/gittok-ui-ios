import SwiftUI
import GitTokCore

struct SkipReasonToast: View {
    let repo: RepoPreview
    let selectedReason: SkipReason?
    let onUndo: () -> Void
    let onReason: (SkipReason) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label("Skipped \(repo.name)", systemImage: "eye.slash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Folio.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Undo", action: onUndo)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Folio.accentText)
                    .frame(minHeight: 36)
                    .accessibilityIdentifier("skip.undo")
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Folio.secondary)
                        .frame(width: 32, height: 32)
                }
                .accessibilityLabel("Dismiss")
            }

            Text("What decided it? (optional)")
                .font(.caption2)
                .foregroundStyle(Folio.secondary)

            FolioFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(SkipReason.allCases) { reason in
                    let active = selectedReason == reason
                    Button { onReason(reason) } label: {
                        Text(reason.title)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .foregroundStyle(active ? Folio.paper : Folio.ink)
                            .background(active ? Folio.olive : Folio.paper, in: Capsule())
                            .overlay(Capsule().stroke(active ? Folio.olive : Folio.rule, lineWidth: 0.75))
                    }
                    .buttonStyle(PressFeedbackStyle())
                    .accessibilityIdentifier("skip.reason.\(reason.rawValue)")
                }
            }
        }
        .padding(14)
        .background(Folio.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Folio.rule, lineWidth: 1))
        .shadow(color: Folio.ink.opacity(0.08), radius: 10, y: 4)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("skip.toast")
    }
}
