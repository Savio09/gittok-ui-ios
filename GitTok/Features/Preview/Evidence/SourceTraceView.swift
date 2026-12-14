import SwiftUI
import GitTokCore

struct SourceTraceCard: View {
    let trace: SourceTrace
    let repo: RepoPreview
    let canOpen: () -> Bool
    @State private var opened = false
    private var detail: String {
        let tests = trace.blocks.filter { trace.testCitation($0) != nil }.count
        let count = "\(trace.blocks.count) steps"
        return tests > 0 ? "\(count) · \(tests) linked \(tests == 1 ? "test" : "tests")" : "\(count) · \(trace.slug)"
    }

    var body: some View {
        Button {
            if canOpen() { opened = true }
        } label: {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Follow the code", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.caption.weight(.semibold)).foregroundStyle(Folio.accentText)
                    Text(trace.title).font(Folio.serif(24)).foregroundStyle(Folio.ink)
                    Text(detail).font(.subheadline).foregroundStyle(Folio.secondary)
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
        .sheet(isPresented: $opened) { SourceTraceReader(trace: trace, repo: repo, canSave: canOpen) }
    }
}

private struct SourceTraceReader: View {
    let trace: SourceTrace
    let repo: RepoPreview
    let canSave: () -> Bool
    @Environment(DiscoveryPreferences.self) private var preferences
    @State private var index = 0
    private let highlight = Color(red: 1, green: 0.8, blue: 0.54)
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let block = trace.blocks[index]
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(trace.slug, systemImage: "book.pages")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Folio.secondary)
                Spacer()
                let saved = preferences.isSaved(repo)
                Button {
                    if !preferences.isSaved(repo), canSave() { preferences.toggleSaved(repo) }
                } label: {
                    Label(saved ? "Saved" : "Save", systemImage: saved ? "bookmark.fill" : "bookmark")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Folio.accentText)
                        .frame(minHeight: 44).fixedSize(horizontal: true, vertical: false)
                }
                .disabled(saved)
                .accessibilityIdentifier("trace.save")
                .accessibilityValue(saved ? "Saved" : "Not saved")
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.subheadline.weight(.semibold))
                        .frame(width: 32, height: 32).background(Folio.surface, in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Close dialog")
            }.padding(.horizontal, 22)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 5) {
                                ForEach(trace.blocks.indices, id: \.self) { step in
                                    Capsule().fill(step <= index ? Folio.accent : Folio.rule).frame(height: 4)
                                }
                            }.accessibilityHidden(true)
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("Step \(index + 1) of \(trace.blocks.count)")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(Folio.accentText)
                                if block.title != block.symbol {
                                    Spacer(minLength: 0)
                                    Text(verbatim: block.symbol).font(.footnote.monospaced())
                                        .foregroundStyle(Folio.secondary)
                                        .accessibilityIdentifier("trace.symbol")
                                }
                            }
                        }.id("block-top")
                        Text(verbatim: block.title).font(block.title == block.symbol ? .title2.monospaced().weight(.semibold) : Folio.serif(30))
                            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("trace.title")
                        Text(block.explanation).font(.body).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("trace.explanation")
                        codePanel(block).id(index)
                        if let prompt = block.contribution, !prompt.isEmpty {
                            contributorNote(prompt, block: block)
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
                        .buttonStyle(FolioButtonStyle()).accessibilityLabel("Follow call to " + trace.blocks[index + 1].symbol)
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

    private func contributorNote(_ prompt: String, block: SourceTrace.Block) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Before you contribute", systemImage: "pencil.and.list.clipboard")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Folio.accentText)
            Text(prompt).font(.subheadline).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("trace.contribution")
            if let url = trace.testCitation(block) {
                Link(destination: url) {
                    Label("Read the test on GitHub", systemImage: "arrow.up.right")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Folio.accentText)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityHint(block.test?.symbol ?? "").accessibilityIdentifier("trace.test")
            }
        }
    }

    private func codePanel(_ block: SourceTrace.Block) -> some View {
        let lines = block.displayLines
        let focus = block.highlightedLines
        let numbered = block.start > 0 && block.end >= block.start && block.end - block.start == lines.count - 1
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(block.path).font(.caption.monospaced().weight(.medium))
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("trace.path")
                Spacer(minLength: 0)
                if let url = trace.citation(block) {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right").font(.subheadline.weight(.semibold))
                            .foregroundStyle(Folio.accentLight).frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Open these lines on GitHub")
                    .accessibilityAddTraits(.isLink).accessibilityIdentifier("trace.citation")
                }
            }.padding(.leading, 14)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { offset in
                    let number = numbered ? block.start + offset : 0
                    let emphasized = focus?.contains(number) == true
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if numbered {
                            Text(String(block.end)).hidden()
                                .overlay(alignment: .trailing) { Text(String(number)) }
                                .foregroundStyle(emphasized ? highlight : Folio.paper.opacity(0.65))
                        }
                        Text(verbatim: lines[offset].isEmpty ? " " : lines[offset])
                            .foregroundStyle(emphasized ? highlight : Folio.paper)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 2.5)
                    .background { if emphasized { Rectangle().fill(highlight.opacity(0.09)) } }
                    .overlay(alignment: .leading) {
                        if emphasized { Rectangle().fill(highlight).frame(width: 3) }
                    }
                }
            }
            .font(.caption.monospaced()).textSelection(.enabled)
            .accessibilityRepresentation {
                Text(verbatim: block.code).accessibilityIdentifier("trace.code")
                    .accessibilityHint(focus.map { "Highlighted lines \($0.lowerBound) to \($0.upperBound)" } ?? "")
            }
            Text("Lines \(block.start)–\(block.end) · \(trace.commit.prefix(7))")
                .font(.caption.monospaced()).foregroundStyle(Folio.paper.opacity(0.8))
                .padding(.horizontal, 14).padding(.vertical, 6).accessibilityIdentifier("trace.lines")
        }
        .padding(.bottom, 6).foregroundStyle(Folio.paper).background(Folio.olive, in: RoundedRectangle(cornerRadius: 12))
    }
}
