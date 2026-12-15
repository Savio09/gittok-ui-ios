import SwiftUI
import GitTokCore

struct GuideShelf: View {
    let openProject: (RepoAddress) -> Void
    let onLookup: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: CodeGuide?

    var body: some View {
        Group {
            if let guide = selected, let address = try? RepoAddress(guide.id) {
                SourceTraceReader(trace: guide.trace, guide: guide, destination: .library(open: {
                    openProject(address)
                    dismiss()
                }, close: { selected = nil }))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        HStack {
                            Text("Walkthroughs").font(Folio.serif(34)).accessibilityAddTraits(.isHeader)
                            Spacer()
                            Button { dismiss() } label: {
                                Image(systemName: "xmark").font(.subheadline.bold()).frame(width: 44, height: 44)
                            }.accessibilityLabel("Close library").accessibilityIdentifier("guides.close")
                        }
                        Text("Python · Available offline").font(.subheadline).foregroundStyle(Folio.secondary)
                        GuideList { selected = $0 }
                        Divider()
                        Button {
                            onLookup()
                            dismiss()
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "chevron.left.forwardslash.chevron.right")
                                    .font(.headline).frame(width: 44, height: 44)
                                    .background(Folio.accentText.opacity(0.09), in: Circle())
                                Text("Open a GitHub repository")
                                    .font(.body.weight(.medium)).multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.right").font(.subheadline.weight(.medium))
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(PressFeedbackStyle()).foregroundStyle(Folio.accentText)
                        .accessibilityIdentifier("guides.lookup")
                    }.padding(22).frame(maxWidth: 600).frame(maxWidth: .infinity)
                }
            }
        }
        .background(Folio.paper).foregroundStyle(Folio.ink).presentationDragIndicator(.visible)
    }
}

struct GuideList: View {
    var onboarding = false
    let open: (CodeGuide) -> Void
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(spacing: 12) {
            ForEach(CodeGuide.collection) { guide in
                let style = Cover(guide)
                Button { open(guide) } label: {
                    HStack(spacing: 14) {
                        if !type.isAccessibilitySize { style.art.accessibilityHidden(true) }
                        VStack(alignment: .leading, spacing: 7) {
                            Text(style.title).font(Folio.serif(22, relativeTo: .title3)).tracking(-0.45)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(style.name) · \(guide.trace.blocks.count) steps")
                                .font(.subheadline).opacity(0.84).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right").font(.subheadline.weight(.medium)).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 18).frame(maxWidth: .infinity, minHeight: 104)
                    .background(style.paper, in: RoundedRectangle(cornerRadius: 20))
                    .foregroundStyle(style.ink).multilineTextAlignment(.leading)
                }
                .buttonStyle(PressFeedbackStyle())
                .accessibilityIdentifier(onboarding && style == .color ? "onboarding.example" : "guide.\(guide.id)")
            }
        }
    }
}

/// Small, scalable illustrations for the three lessons.
private enum Cover {
    case color, time, link
    init(_ guide: CodeGuide) {
        switch guide.id {
        case "tartley/colorama": self = .color
        case "python-humanize/humanize": self = .time
        default: self = .link
        }
    }
    var name: String {
        switch self {
        case .color: "Colorama"
        case .time: "Humanize"
        case .link: "python-slugify"
        }
    }
    var title: String {
        switch self {
        case .color: "Color a terminal"
        case .time: "Turn time into words"
        case .link: "Trim a URL slug"
        }
    }
    var ink: Color { self == .color ? Folio.paper : Folio.ink }
    var paper: Color {
        switch self {
        case .color: Folio.olive
        case .time: Color(red: 0.88, green: 0.87, blue: 0.95)
        case .link: Color(red: 0.96, green: 0.85, blue: 0.73)
        }
    }
    var art: some View {
        ZStack {
            switch self {
            case .color:
                ForEach(0..<3, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 9)
                        .fill([Color(red: 1, green: 0.59, blue: 0.37), Color(red: 1, green: 0.82, blue: 0.46),
                               Color(red: 0.65, green: 0.88, blue: 0.73)][index])
                        .frame(width: 45, height: 36)
                        .overlay {
                            if index == 2 { Image(systemName: "terminal.fill").font(.system(size: 24)).foregroundStyle(Folio.olive) }
                        }
                        .offset(x: CGFloat(index - 1) * 5, y: CGFloat(index - 1) * 7)
                }.rotationEffect(.degrees(-12))
            case .time:
                let violet = Color(red: 0.33, green: 0.26, blue: 0.6)
                Circle().fill(violet).offset(x: 3, y: 4)
                Circle().fill(Folio.surface).overlay(Circle().strokeBorder(violet, lineWidth: 2))
                ForEach(0..<12, id: \.self) { tick in
                    Capsule().fill(violet).frame(width: 1.5, height: 4).offset(y: -21)
                        .rotationEffect(.degrees(Double(tick) * 30))
                }
                Capsule().fill(violet).frame(width: 3, height: 17).offset(y: -8).rotationEffect(.degrees(50))
                Capsule().fill(violet).frame(width: 3, height: 12).offset(y: -6).rotationEffect(.degrees(-60))
                Circle().fill(Folio.accent).frame(width: 6)
            case .link:
                ForEach(0..<2, id: \.self) { index in
                    Capsule().stroke(index == 0 ? Folio.accentText : Folio.olive, lineWidth: 7)
                        .frame(width: 31, height: 19).offset(x: index == 0 ? -12 : 12)
                }.rotationEffect(.degrees(-42))
            }
        }.frame(width: 54, height: 54).padding(.trailing, 3)
    }
}
