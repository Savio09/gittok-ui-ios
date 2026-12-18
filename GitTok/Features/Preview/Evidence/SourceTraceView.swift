import SwiftUI
import GitTokCore

private extension SourceTrace {
    var followsExample: Bool { origin == "documented_example" }
    var comparesSource: Bool { origin == "source_pair" }
    var sourceLabel: String {
        (comparesSource ? "Same file · " : "From source · ") + String(commit.prefix(7))
    }

    var cardTitle: String {
        if indexedLesson, title.count > 55, let first = blocks.first, let next = first.callName {
            return "How \(first.symbol) uses \(next)"
        }
        return title
    }
}

struct SourceTraceCard: View {
    let trace: SourceTrace
    let guide: CodeGuide?
    let repo: RepoPreview
    let canOpen: () -> Bool
    @State private var opened = false

    var body: some View {
        Button {
            if canOpen() { opened = true }
        } label: {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label(guide == nil ? trace.sourceLabel : trace.slug,
                          systemImage: "chevron.left.forwardslash.chevron.right")
                        .font(.footnote.monospaced()).foregroundStyle(Folio.tint(for: "backend"))
                    Spacer(minLength: 0)
                }
                Text(verbatim: trace.cardTitle).font(Folio.serif(29)).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text("Walk through code").font(.subheadline.bold())
                    Spacer()
                    Text("\(trace.blocks.count) steps").font(.caption).foregroundStyle(Folio.paper.opacity(0.84))
                    Image(systemName: "arrow.right").font(.footnote.bold())
                }.padding(.top, 4)
            }
            .multilineTextAlignment(.leading).foregroundStyle(Folio.paper)
            .padding(20).background(Folio.olive, in: RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(PressFeedbackStyle()).accessibilityHint("Open the first code block")
        .accessibilityIdentifier("trace.open")
        .sheet(isPresented: $opened) {
            SourceTraceReader(trace: trace, guide: guide, destination: .live(repo, canOpen))
        }
    }
}

struct SourceTraceReader: View {
    enum Destination {
        case live(RepoPreview, () -> Bool)
        case library(open: () -> Void, close: () -> Void)
    }
    let trace: SourceTrace
    let guide: CodeGuide?
    let destination: Destination
    @Environment(DiscoveryPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.layoutDirection) private var direction
    @State private var index = 0
    @State private var forward = true
    @State private var showingTest = false
    @State private var showingPrediction = false
    @State private var answer: Int?
    private var block: SourceTrace.Block { trace.blocks[index] }
    private var question: CodeGuide.Question? { guide?.question.step == index ? guide?.question : nil }
    private var last: Bool { index == trace.blocks.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 5) {
                ForEach(trace.blocks.indices, id: \.self) { step in
                    Capsule().fill(step <= index ? Folio.accent : Folio.rule).frame(height: 4)
                }
            }.padding(.horizontal, 20).accessibilityHidden(true)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    let stepLayout = type.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
                    stepLayout {
                        Text("Step \(index + 1) of \(trace.blocks.count)").font(.footnote.bold())
                            .foregroundStyle(Folio.accentText).fixedSize(horizontal: true, vertical: false)
                        if !type.isAccessibilitySize { Spacer(minLength: 4) }
                        if block.title != block.symbol {
                            Text(verbatim: block.symbol).font(.footnote.monospaced())
                                .foregroundStyle(Folio.secondary).accessibilityIdentifier("trace.symbol")
                        }
                    }
                    Text(verbatim: block.title)
                        .font(block.title == block.symbol ? .title2.monospaced().bold() : Folio.serif(31))
                        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("trace.title")
                    Text(block.explanation).font(.body).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("trace.explanation")
                    SourceCodePanel(excerpt: block.excerpt, url: trace.citation(block), commit: trace.commit)
                    if trace.indexedLesson {
                        contribution
                    } else {
                        testLink
                    }
                    if !trace.indexedLesson, let prompt = block.contribution, !prompt.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("For practice", systemImage: "pencil.and.outline")
                                .font(.subheadline.bold()).foregroundStyle(Folio.accentText)
                            Text(prompt).font(.subheadline).lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("trace.contribution")
                        }.padding(.top, 4)
                    }
                    if last { attribution }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .background(Folio.paper, in: Rectangle())
            .id(index)
            .transition(stepTransition)
            .clipped()
            footer
        }
        .foregroundStyle(Folio.ink).background(Folio.paper)
        .presentationDragIndicator(.visible).presentationDetents([.large])
        .sheet(isPresented: $showingPrediction) {
            if let check = trace.prediction(at: index) {
                PredictionSheet(check: check, commit: trace.commit)
            }
        }
        .sheet(isPresented: $showingTest) {
            if let test = block.test, let excerpt = test.excerpt, let url = trace.testCitation(block) {
                testReader(test, excerpt: excerpt, url: url)
            }
        }
    }

    private var stepTransition: AnyTransition {
        if reduced { return .opacity }
        let distance: CGFloat = (forward == (direction == .leftToRight)) ? 18 : -18
        return .asymmetric(insertion: .offset(x: distance).combined(with: .opacity),
                           removal: .offset(x: -distance).combined(with: .opacity))
    }

    private func move(_ delta: Int) {
        guard trace.blocks.indices.contains(index + delta) else { return }
        forward = delta > 0
        withAnimation(reduced ? .linear(duration: 0.1) : .timingCurve(0.23, 1, 0.32, 1, duration: 0.20)) { index += delta }
    }

    private func close() {
        if case .library(_, let close) = destination { close() } else { dismiss() }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(verbatim: trace.slug).font(.subheadline.weight(.medium))
                .foregroundStyle(Folio.secondary).lineLimit(2).minimumScaleFactor(0.85)
            Spacer(minLength: 0)
            switch destination {
            case .live(let repo, let canSave):
                let saved = preferences.isSaved(repo)
                Button {
                    if !preferences.isSaved(repo), canSave() { preferences.toggleSaved(repo) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: saved ? "bookmark.fill" : "bookmark")
                        if !type.isAccessibilitySize { Text(saved ? "Saved" : "Save") }
                    }
                    .frame(minWidth: 44, minHeight: 44).fixedSize(horizontal: true, vertical: false)
                }
                .disabled(saved).accessibilityLabel(saved ? "Saved" : "Save").accessibilityIdentifier("trace.save")
                .accessibilityValue(saved ? "Saved" : "Not saved")
                .sensoryFeedback(.selection, trigger: saved)
            case .library(let open, _):
                Button(action: open) {
                    if type.isAccessibilitySize {
                        Image(systemName: "folder").frame(width: 44, height: 44)
                    } else {
                        Text("Project").frame(minHeight: 44)
                    }
                }.accessibilityLabel("Open current project").accessibilityIdentifier("guide.project")
            }
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).foregroundStyle(Folio.ink)
                    .frame(width: 32, height: 32).background(Folio.rule.opacity(0.65), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("Close dialog").accessibilityIdentifier("trace.close")
        }
        .font(.subheadline.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(Folio.accentText).buttonStyle(PressFeedbackStyle())
        .padding(.leading, 20).padding(.trailing, 12).padding(.top, 14).padding(.bottom, 10)
    }

    @ViewBuilder private var contribution: some View {
        if trace.prediction(at: index) != nil {
            Button { showingPrediction = true } label: {
                HStack {
                    Label("Predict the result", systemImage: "lightbulb")
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.bold())
                }
                .padding(.horizontal, 15).frame(minHeight: 48).font(.subheadline.weight(.semibold))
                .background(Folio.tint(for: "backend"), in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(PressFeedbackStyle()).accessibilityIdentifier("trace.predict")
        }
        VStack(alignment: .leading, spacing: 8) {
            Label("Try it yourself", systemImage: "pencil.and.outline")
                .font(.subheadline.bold()).foregroundStyle(Folio.accentText)
            if let text = block.contribution {
                Text(verbatim: text).font(.subheadline).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("trace.contribution")
            }
            if let test = block.test, test.excerpt != nil, trace.testCitation(block) != nil {
                Button { showingTest = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "flask")
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: test.symbol.replacingOccurrences(of: "_", with: "_\u{200B}"))
                                .font(.footnote.monospaced().weight(.medium))
                                .accessibilityLabel(Text(verbatim: test.symbol))
                            Text(verbatim: test.path).font(.caption.monospaced()).foregroundStyle(Folio.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.bold())
                    }
                    .multilineTextAlignment(.leading).padding(12).frame(minHeight: 50)
                    .background(Folio.surface, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Folio.rule))
                }.buttonStyle(PressFeedbackStyle()).accessibilityHint("Read the test that calls this function")
                    .accessibilityIdentifier("trace.test")
            } else { testLink }
            if let count = block.callerCount, count > 1 {
                Text("\(count) project functions call \(block.symbol).")
                    .font(.caption).foregroundStyle(Folio.secondary).accessibilityIdentifier("trace.callers")
            }
        }.padding(.top, 4)
    }

    @ViewBuilder private var testLink: some View {
        if let url = trace.testCitation(block) {
            if block.test?.excerpt != nil {
                Button { showingTest = true } label: {
                    HStack {
                        Label(question == nil ? "Read the test" : "Predict the result", systemImage: "flask")
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.bold())
                    }
                    .padding(.horizontal, 15).frame(minHeight: 48).font(.subheadline.weight(.semibold))
                    .background(Folio.tint(for: "backend"), in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(PressFeedbackStyle()).accessibilityIdentifier("trace.test")
            } else {
                Link(destination: url) {
                    Label("Read the test on GitHub", systemImage: "arrow.up.right").frame(minHeight: 44)
                }.accessibilityIdentifier("trace.test")
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button { move(-1) } label: {
                Image(systemName: "arrow.backward").font(.system(size: 19, weight: .semibold)).frame(width: 50, height: 50)
                    .background(Folio.surface, in: Circle()).overlay(Circle().strokeBorder(Folio.rule))
            }
            .accessibilityLabel("Back").accessibilityIdentifier("trace.previous")
            .disabled(index == 0).opacity(index == 0 ? 0.4 : 1)
            if last {
                Button(action: close) {
                    Text("Done").frame(maxWidth: .infinity, minHeight: 50)
                        .foregroundStyle(.white).background(Folio.accentText, in: Capsule())
                }
            } else {
                let next = guide?.callNames?[index] ?? block.callName ?? trace.blocks[index + 1].symbol
                let destination = trace.comparesSource ? "See definition" :
                    (trace.followsExample ? (index == 0 ? "See implementation" : "Read the test") : next + "()")
                Button { move(1) } label: {
                    HStack {
                        Text(verbatim: type.isAccessibilitySize ? "Next" : destination).font(.subheadline.monospaced().weight(.medium))
                            .lineLimit(1).truncationMode(.middle)
                        Image(systemName: "arrow.forward")
                    }
                    .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(.white).background(Folio.accentText, in: Capsule())
                }
                .accessibilityLabel(trace.followsExample || trace.comparesSource ? destination : "Follow call to " + next).accessibilityIdentifier("trace.next")
            }
        }
        .buttonStyle(PressFeedbackStyle()).font(.subheadline.bold()).padding(.horizontal, 20)
        .padding(.vertical, 12).background(Folio.paper).overlay(alignment: .top) { Divider() }
    }

    private var attribution: some View {
        DisclosureGroup(trace.followsExample || trace.comparesSource ? "About these sources" : (guide == nil ? "About this index" : "Source and license")) {
            VStack(alignment: .leading, spacing: 8) {
                if trace.indexedLesson {
                    Text("This path follows calls found in the source. The app didn’t run the project or its tests.")
                }
                if trace.comparesSource {
                    Text("The call and a single function definition share a name in this file. GitTok compared the source without running it or resolving runtime behavior.")
                } else if trace.followsExample {
                    Text("The README import matches the package entry and exported name at this commit. GitTok compared the files without running the code.")
                } else {
                    Text("\(trace.indexed) Python files indexed across \(trace.tracked) tracked files.")
                    if trace.partial { Text("Some files could only be inventoried.") }
                    Text("\(trace.unresolvedOrExternal) external or unresolved calls.")
                }
                if let guide { Text(verbatim: guide.license).textSelection(.enabled) }
            }
        }.font(.footnote).foregroundStyle(Folio.secondary).padding(.top, 6)
    }

    private func testReader(_ test: SourceTrace.TestReference, excerpt: SourceTrace.Excerpt, url: URL) -> some View {
        VStack(spacing: 0) {
            HStack {
                Label("Test source · Not run", systemImage: "flask").foregroundStyle(Folio.secondary)
                Spacer()
                Button("Done") { showingTest = false }
                    .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("trace.test.close")
            }.font(.subheadline.weight(.medium)).padding(.horizontal, 20).padding(.top, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let question { PredictionChoices(question: question, answer: $answer) }
                    Text(verbatim: test.symbol).font(.subheadline.monospaced().weight(.medium))
                        .accessibilityIdentifier("trace.test.name")
                    SourceCodePanel(excerpt: excerpt, url: url, commit: trace.commit, scope: "trace.test")
                }.padding(20)
            }
        }.background(Folio.paper).foregroundStyle(Folio.ink).presentationDragIndicator(.visible)
    }

}

private struct PredictionChoices: View {
    let question: CodeGuide.Question
    @Binding var answer: Int?
    var expression: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question.prompt).font(Folio.serif(25)).fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
            if let expression {
                // Let chained calls wrap at a member boundary. Keep the cited source unchanged.
                Text(verbatim: expression.replacingOccurrences(of: ").", with: ")\u{200B}."))
                    .font(.subheadline.monospaced().weight(.medium))
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                    .accessibilityLabel(Text(verbatim: expression))
                    .accessibilityIdentifier("trace.predict.expression")
            }
            ForEach(question.options.indices, id: \.self) { option in
                let correct = answer != nil && option == question.answer
                let wrong = answer == option && !correct
                Button { answer = option } label: {
                    HStack {
                        Text(verbatim: question.options[option]).font(.subheadline.monospaced().weight(.medium))
                        Spacer()
                        Image(systemName: correct ? "checkmark.circle.fill" : wrong ? "xmark.circle" : "circle")
                    }
                    .padding(.horizontal, 14).frame(minHeight: 48)
                    .background(correct ? Folio.tint(for: "backend") : wrong ? Folio.accentLight : Folio.surface,
                                in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Folio.rule))
                }
                .buttonStyle(PressFeedbackStyle()).accessibilityIdentifier("trace.choice.\(option)")
                .accessibilityValue(correct ? "Correct" : wrong ? "Incorrect" : "")
            }
            if let answer {
                Text((answer == question.answer ? "Correct. " : "Look again. ") + question.why)
                    .font(.subheadline).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trace.result")
            }
        }
    }
}

private struct PredictionSheet: View {
    let check: SourceTrace.Prediction
    let commit: String
    @State private var answer: Int?
    @State private var revealed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(check.isAssertion ? "Test source · Not run" : "Documented example",
                      systemImage: check.isAssertion ? "flask" : "text.book.closed")
                    .foregroundStyle(Folio.secondary).accessibilityIdentifier("trace.predict.kind")
                Spacer()
                Button("Done") { dismiss() }.frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("trace.predict.close")
            }.font(.subheadline.weight(.medium)).padding(.horizontal, 20).padding(.top, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    PredictionChoices(question: check.question, answer: $answer, expression: check.expression)
                    if answer != nil || revealed {
                        SourceCodePanel(excerpt: check.source, url: check.citation, commit: commit, scope: "trace.proof")
                    } else {
                        if let context = check.context {
                            SourceCodePanel(excerpt: context, url: nil, commit: commit, scope: "trace.setup")
                        }
                        Button("Show the source") { revealed = true }
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                            .accessibilityIdentifier("trace.reveal")
                    }
                }.padding(20)
            }
        }.background(Folio.paper).foregroundStyle(Folio.ink).presentationDragIndicator(.visible)
    }
}
