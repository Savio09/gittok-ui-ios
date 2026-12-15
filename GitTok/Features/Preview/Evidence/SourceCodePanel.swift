import SwiftUI
import GitTokCore

/// Keep the gutter still when panning. Both columns use the same scaled mono
/// font and row padding, including for blank lines.
struct SourceCodePanel: View {
    let excerpt: SourceTrace.Excerpt
    let url: URL?
    let commit: String
    var scope = "trace"
    @State private var moreCode = false
    private let gold = Color(red: 1, green: 0.80, blue: 0.48)
    private let canvas = Color(red: 0.09, green: 0.14, blue: 0.14)
    private var focus: ClosedRange<Int>? { excerpt.highlightedLines }

    var body: some View {
        let lines = excerpt.displayLines
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(verbatim: excerpt.path)
                    .font(.caption.monospaced().weight(.medium)).foregroundStyle(Folio.paper)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 8).accessibilityIdentifier(scope + ".path")
                Spacer(minLength: 0)
                if let url {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right").font(.subheadline.weight(.semibold))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Open these lines on GitHub")
                    .accessibilityAddTraits(.isLink).accessibilityIdentifier(scope + ".citation")
                }
            }.padding(.leading, 14).background(.white.opacity(0.055), in: Rectangle())
            HStack(alignment: .top, spacing: 0) {
                if excerpt.start > 0, excerpt.end >= excerpt.start, excerpt.end - excerpt.start == lines.count - 1 {
                    VStack(alignment: .trailing, spacing: 0) {
                        ForEach(lines.indices, id: \.self) { offset in
                            let number = excerpt.start + offset
                            let selected = focus?.contains(number) == true
                            Text(verbatim: String(number)).foregroundStyle(selected ? gold : .white.opacity(0.61))
                                .padding(.vertical, 3).padding(.horizontal, 8)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .background(selected ? gold.opacity(0.13) : .clear, in: Rectangle())
                                .overlay(alignment: .leading) {
                                    if selected { Rectangle().fill(gold).frame(width: 3) }
                                }
                        }
                    }.fixedSize().accessibilityHidden(true)
                }
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(lines.indices, id: \.self) { offset in
                            let selected = focus?.contains(excerpt.start + offset) == true
                            Text(painted(lines[offset])).fixedSize()
                                .padding(.vertical, 3).padding(.leading, 4).padding(.trailing, 16)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected ? gold.opacity(0.13) : .clear, in: Rectangle())
                        }
                    }
                    .frame(minWidth: columnWidth, alignment: .leading)
                    .accessibilityRepresentation {
                        Text(verbatim: excerpt.code).accessibilityIdentifier(scope + ".code")
                            .accessibilityHint(focus.map { "Highlighted lines \($0.lowerBound) to \($0.upperBound)" } ?? "")
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
                .onScrollGeometryChange(for: Bool.self) { $0.contentSize.width > $0.visibleRect.maxX + 1 } action: { _, more in
                    moreCode = more
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .scrollIndicators(.hidden)
                .mask {
                    HStack(spacing: 0) {
                        Rectangle()
                        if moreCode { LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 16) }
                    }
                }
            }
            .font(.system(.footnote, design: .monospaced))
            .padding(.vertical, 10)
            HStack {
                Text("Lines \(excerpt.start)–\(excerpt.end) · \(commit.prefix(7))")
                    .accessibilityIdentifier(scope + ".lines")
                Spacer()
                if moreCode { Image(systemName: "arrow.left.and.right").accessibilityLabel("Scroll code horizontally") }
            }
            .font(.caption2.monospaced()).foregroundStyle(.white.opacity(0.72))
            .padding(.horizontal, 14).padding(.bottom, 12)
        }
        .foregroundStyle(Folio.paper).tint(Folio.paper)
        .background(canvas, in: RoundedRectangle(cornerRadius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .contextMenu { Button("Copy code", systemImage: "doc.on.doc") { UIPasteboard.general.string = excerpt.code } }
    }

    @State private var columnWidth: CGFloat = 0

    // Color only local tokens. Copy, VoiceOver and source links use the exact original.
    private static let tokens = try? NSRegularExpression(
        pattern: #"'[^']*'|"[^"]*"|#.*|\b(?:if|def|for|in|return|or|and|else|elif|try|except|break|assert|not|True|False|None|lambda|raise)\b|\b[0-9]+(?:\.[0-9]+)?\b|\b\w+(?=\()"#
    )

    private func painted(_ line: String) -> AttributedString {
        var result = AttributedString(line.isEmpty ? " " : line)
        for match in Self.tokens?.matches(in: line, range: NSRange(line.startIndex..., in: line)) ?? [] {
            guard let range = Range(match.range, in: line), let span = Range(range, in: result) else { continue }
            let token = line[range]
            switch token.first {
            case "'", "\"": result[span].foregroundColor = Color(red: 0.59, green: 0.92, blue: 0.77)
            case "#": result[span].foregroundColor = .white.opacity(0.68)
            default:
                let call = range.upperBound < line.endIndex && line[range.upperBound] == "("
                result[span].foregroundColor = call || token.first?.isNumber == true
                    ? gold : Color(red: 0.83, green: 0.77, blue: 1)
            }
        }
        return result
    }
}
