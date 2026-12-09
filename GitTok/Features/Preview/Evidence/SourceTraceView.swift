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
                    Label("Traced in code", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.caption.weight(.semibold)).foregroundStyle(Folio.accentText)
                    Text(trace.title).font(Folio.serif(24)).foregroundStyle(Folio.ink)
                    Text("\(trace.blocks.count) connected code blocks").font(.subheadline).foregroundStyle(Folio.secondary)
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

    var body: some View {
        let block = trace.blocks[index]
        VStack(alignment: .leading, spacing: 0) {
            FolioSheetHeading(eyebrow: "TRACED IN CODE", title: trace.title)
                .padding(.horizontal, 22).padding(.bottom, 12)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Block \(index + 1) of \(trace.blocks.count)")
                            .font(.caption.weight(.semibold)).foregroundStyle(Folio.accentText).id("block-top")
                        Text(block.title).font(Folio.serif(25)).accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("trace.title")
                        Text(block.explanation).font(.body).fixedSize(horizontal: false, vertical: true)
                        VStack(alignment: .leading, spacing: 12) {
                            Text(block.path).font(.subheadline.monospaced().weight(.semibold))
                                .accessibilityIdentifier("trace.path")
                            Divider().overlay(.white.opacity(0.4))
                            ScrollView(.horizontal) {
                                Text(verbatim: block.code).font(.caption.monospaced()).textSelection(.enabled).multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: true, vertical: true).padding(.bottom, 4)
                                    .accessibilityIdentifier("trace.code")
                            }
                            Text("Lines \(block.start)–\(block.end) · \(trace.commit.prefix(7))")
                                .font(.caption.monospaced()).accessibilityIdentifier("trace.lines")
                        }
                        .padding(16).foregroundStyle(.white).background(Folio.olive, in: RoundedRectangle(cornerRadius: 8))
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
                            Text("\(trace.indexed) Python files indexed across \(trace.tracked) tracked files.")
                                .font(.footnote).foregroundStyle(Folio.secondary)
                            if trace.partial { Text("Some files could only be inventoried.").font(.footnote) }
                            Text("\(trace.unresolvedOrExternal) call sites were external or unresolved.")
                                .font(.footnote).foregroundStyle(Folio.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).padding(.vertical, 12)
                }
                .onChange(of: index) { _, _ in scroll.scrollTo("block-top", anchor: .top) }
            }
            HStack {
                if index > 0 {
                    Button { index -= 1 } label: { Label("Previous block", systemImage: "chevron.left") }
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
                }
            }.padding(.horizontal, 22).padding(.vertical, 10)
        }
        .padding(.top, 12).background(Folio.paper).foregroundStyle(Folio.ink)
        .presentationDragIndicator(.visible).presentationDetents([.large])
    }
}
