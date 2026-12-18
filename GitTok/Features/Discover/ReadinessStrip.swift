import SwiftUI
import GitTokCore

/// Wrapping horizontal layout for scannable pills that adapts cleanly across
/// standard and accessibility Dynamic Type sizes without horizontal clipping.
struct FolioFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

struct ReadinessStrip: View {
    let readiness: ContributionReadiness

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: readiness.statusSymbol)
                    .font(.caption2.weight(.semibold))
                Text(readiness.statusTitle)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(readiness.isReady ? Folio.accentText : Folio.secondary)

            FolioFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(readiness.signals.prefix(4)) { signal in
                    HStack(spacing: 4) {
                        Image(systemName: symbol(for: signal))
                            .font(.caption2)
                        Text(signal.label)
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundStyle(signal.isPass ? Folio.ink : Folio.secondary)
                    .background(
                        signal.isPass && signal.isSourceBacked ? Folio.accentLight : Folio.surface,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(signal.isPass && signal.isSourceBacked ? Folio.accent.opacity(0.45) : Folio.rule, lineWidth: 0.75)
                    )
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func symbol(for signal: ReadinessSignal) -> String {
        switch signal.key {
        case "active_push": signal.isPass ? "clock.fill" : "clock"
        case "license": signal.isPass ? "doc.badge.gearshape" : "exclamationmark.triangle"
        case "open_issues": signal.isPass ? "bubble.left.and.bubble.right" : "nosign"
        case "contributing_guide": "book.pages"
        case "tests_or_ci": "checkmark.shield"
        default: signal.isPass ? "checkmark.circle" : "questionmark.circle"
        }
    }
}
