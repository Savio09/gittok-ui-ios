import SwiftUI
import GitTokCore

struct SourceTraceCard: View {
    let trace: SourceTrace
    let canOpen: () -> Bool
    @State private var opened = false

    var body: some View {
        Button {
            if canOpen() { opened = true }
        } label: {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Follow the code", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.caption.weight(.semibold)).foregroundStyle(Folio.accentText)
                    Text(trace.title).font(Folio.serif(24)).foregroundStyle(Folio.ink)
                    Text("\(trace.blocks.count) steps · \(trace.slug)").font(.subheadline).foregroundStyle(Folio.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.right").foregroundStyle(Folio.accentText)
            }
            .multilineTextAlignment(.leading).padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Folio.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Folio.rule))
        }
        .buttonStyle(.plain).accessibilityHint("Open the first code block")
        .accessibilityIdentifier("trace.open")
        .sheet(isPresented: $opened) { SourceTraceReader(trace: trace) }
    }
}

private struct SourceTraceReader: View {
    let trace: SourceTrace
    @State private var index = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let block = trace.blocks[index]
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(trace.slug, systemImage: "book.pages")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Folio.secondary)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.subheadline.weight(.semibold))
                        .frame(width: 32, height: 32).background(Folio.surface, in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Close dialog")
            }.padding(.horizontal, 22)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 5) {
                                ForEach(trace.blocks.indices, id: \.self) { step in
                                    Capsule().fill(step <= index ? Folio.accent : Folio.rule).frame(height: 4)
                                }
                            }.accessibilityHidden(true)
                            Text("Step \(index + 1) of \(trace.blocks.count)")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Folio.accentText)
                        }.id("block-top")
                        Text(block.title).font(.title2.monospaced().weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("trace.title")
                        Text(block.explanation).font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        codePanel(block).id(index)
                        if let url = trace.citation(block) {
                            Link(destination: url) {
                                Label("Open these lines on GitHub", systemImage: "arrow.up.right")
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Folio.accentText)
                            .accessibilityAddTraits(.isLink).accessibilityIdentifier("trace.citation")
                        }
                        if index == trace.blocks.count - 1 {
                            Divider()
                            DisclosureGroup("What the index covers") {
                                Text("\(trace.indexed) Python files indexed across \(trace.tracked) tracked files.")
                                if trace.partial { Text("Some files could only be inventoried.") }
                                Text("\(trace.unresolvedOrExternal) calls were external or unresolved.")
                            }.font(.footnote).foregroundStyle(Folio.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).padding(.vertical, 12)
                }
                .onChange(of: index) { _, _ in scroll.scrollTo("block-top", anchor: .top) }
            }
            HStack {
                if index > 0 {
                    Button { index -= 1 } label: { Label("Back", systemImage: "chevron.left") }
                        .buttonStyle(FolioButtonStyle(secondary: true)).accessibilityIdentifier("trace.previous")
                }
                Spacer(minLength: 4)
                if index + 1 < trace.blocks.count {
                    Button { index += 1 } label: {
                        HStack(spacing: 8) {
                            Text("Follow call")
                            Image(systemName: "arrow.right")
                        }
                    }
                        .buttonStyle(FolioButtonStyle()).accessibilityLabel("Follow call to " + trace.blocks[index + 1].title)
                        .accessibilityIdentifier("trace.next")
                } else {
                    Button("Done") { dismiss() }.buttonStyle(FolioButtonStyle())
                }
            }.padding(.horizontal, 22).padding(.vertical, 10)
                .overlay(alignment: .top) { Divider() }
        }
        .padding(.top, 12).background(Folio.paper).foregroundStyle(Folio.ink)
        .presentationDragIndicator(.visible).presentationDetents([.large])
    }

    private func codePanel(_ block: SourceTrace.Block) -> some View {
        let lineCount = block.code.components(separatedBy: "\n").count
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "doc.plaintext").foregroundStyle(Folio.accentLight)
                Text(block.path).font(.footnote.monospaced().weight(.medium))
                    .accessibilityIdentifier("trace.path")
            }
            Divider().overlay(.white.opacity(0.3))
            HStack(alignment: .top, spacing: 12) {
                if block.start > 0, block.end >= block.start, block.end - block.start == lineCount - 1 {
                    Text(verbatim: (block.start...block.end).map(String.init).joined(separator: "\n"))
                        .multilineTextAlignment(.trailing).foregroundStyle(Folio.paper.opacity(0.65))
                        .fixedSize().accessibilityHidden(true)
                }
                ScrollView(.horizontal) {
                    Text(highlightedCode(block)).textSelection(.enabled)
                        .fixedSize().padding(.bottom, 8).accessibilityIdentifier("trace.code")
                }
            }.font(.footnote.monospaced()).lineSpacing(6)
            Text("Lines \(block.start)–\(block.end) · \(trace.commit.prefix(7))")
                .font(.caption.monospaced()).foregroundStyle(Folio.paper.opacity(0.85))
                .accessibilityIdentifier("trace.lines")
        }
        .padding(16).foregroundStyle(Folio.paper).background(Folio.olive, in: RoundedRectangle(cornerRadius: 12))
    }

    private func highlightedCode(_ block: SourceTrace.Block) -> AttributedString {
        var text = AttributedString(block.code)
        let symbol = trace.blocks[min(index + 1, trace.blocks.count - 1)].symbol
        if !symbol.isEmpty, let range = text.range(of: symbol) {
            text[range].foregroundColor = Color(red: 1, green: 0.77, blue: 0.5)
            text[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return text
    }
}
