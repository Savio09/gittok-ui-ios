import SwiftUI
import GitTokCore

struct OnboardingFlow: View {
    let preferences: DiscoveryPreferences
    let editing: Bool
    let reportedLanguages: [String]
    let onFinish: () -> Void
    let onSignIn: () -> Void
    let onOpenExample: ((RepoAddress) -> Void)?
    @State private var draft: OnboardingDraft
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AccountSession.self) private var account
    init(preferences: DiscoveryPreferences, reportedLanguages: [String] = [], editing: Bool = false, onFinish: @escaping () -> Void, onSignIn: @escaping () -> Void, onOpenExample: ((RepoAddress) -> Void)? = nil) {
        self.onOpenExample = onOpenExample
        self.preferences = preferences; self.reportedLanguages = reportedLanguages; self.editing = editing; self.onFinish = onFinish; self.onSignIn = onSignIn
        _draft = State(initialValue: preferences.onboardingDraft ?? OnboardingDraft(profile: preferences.profile))
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    BrandWordmark(size: 31).padding(.top, 16)
                    if draft.step == .welcome { welcome }
                    else {
                        Text("Interests · \(draft.step.rawValue) of 4").font(.subheadline.weight(.medium)).foregroundStyle(Folio.accentText)
                        Text(title).font(Folio.serif(36, relativeTo: .largeTitle)).accessibilityAddTraits(.isHeader)
                        Text(subtitle).font(.body).foregroundStyle(Folio.secondary)
                        if draft.step == .goals { goals }
                        else { choices }
                    }
                    if dynamicTypeSize.isAccessibilitySize && draft.step != .welcome { editabilityNote }
                }.padding(.horizontal, 24).padding(.bottom, 28).frame(maxWidth: 600).frame(maxWidth: .infinity)
            }.scrollDismissesKeyboard(.interactively)
                .background(Folio.paper)
                .safeAreaInset(edge: .bottom, spacing: 0) { actions }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if draft.step != .welcome { Button("Back", systemImage: "chevron.left") { draft.step = OnboardingStep(rawValue: draft.step.rawValue - 1) ?? .welcome }.accessibilityIdentifier("onboarding.back") }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        if editing { Button("Cancel") { preferences.discardOnboardingDraft(); onFinish() }.accessibilityIdentifier("onboarding.cancel") }
                        else { Button("Skip for now") { finish(skipped: true) }.accessibilityIdentifier("onboarding.skip") }
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Folio.paper, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }.tint(Folio.accentText)
            .sheet(isPresented: Binding(get: { account.isPresented }, set: { account.isPresented = $0 })) { AccountSheet() }
            .onChange(of: draft) { _, value in preferences.saveOnboardingDraft(value) }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: draft.step)
            .sensoryFeedback(.selection, trigger: draft.profile)
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text(editing ? "Your interests" : "Learn from real code.")
                .font(Folio.serif(44, relativeTo: .largeTitle)).tracking(-1.2)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding.welcome")
            Text(editing ? "Choose the languages and projects you want to see first." : "Explore a GitHub project and follow a function from one file to the next.")
                .font(.body).foregroundStyle(Folio.secondary).fixedSize(horizontal: false, vertical: true)
            if let onOpenExample, let example = try? RepoAddress("tartley/colorama") {
                Button {
                    finish(skipped: true)
                    onOpenExample(example)
                } label: {
                    VStack(alignment: .leading, spacing: 18) {
                        Label(example.slug, systemImage: "book.pages")
                            .font(.subheadline.monospaced()).foregroundStyle(Folio.accentLight)
                        Text("How does Colorama set up a Windows terminal?")
                            .font(Folio.serif(26)).fixedSize(horizontal: false, vertical: true)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("main()")
                            Label("just_fix_windows_console()", systemImage: "arrow.turn.down.right")
                                .foregroundStyle(Folio.tint(for: "backend"))
                        }.font(.footnote.monospaced()).fixedSize(horizontal: false, vertical: true)
                        Divider().overlay(Folio.paper.opacity(0.35))
                        HStack {
                            Text("Open Python example")
                            Spacer()
                            Image(systemName: "arrow.right")
                        }.font(.subheadline.weight(.semibold))
                    }
                    .multilineTextAlignment(.leading).foregroundStyle(Folio.paper)
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Folio.olive, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain).accessibilityIdentifier("onboarding.example")
            }
            if !account.signedIn && account.clerk != nil {
                Button("Sign in", action: onSignIn).font(.subheadline.weight(.medium)).frame(minHeight: 44).accessibilityIdentifier("onboarding.sign-in")
            }
        }
    }
    private var title: String {
        switch draft.step {
        case .welcome: "Welcome"
        case .skills: "Which languages do you use?"
        case .learning: "What do you want to learn?"
        case .domains: "Which projects interest you?"
        case .goals: "What should come first?"
        }
    }
    private var subtitle: String {
        switch draft.step {
        case .welcome: ""
        case .skills: "Pick as many as you like."
        case .learning: "Choose languages you’d like to try."
        case .domains: "Select project types or words to look for in descriptions."
        case .goals: "Set the order of projects in For you."
        }
    }
    private var selection: [String] {
        switch draft.step {
        case .skills: draft.profile.knownTechnologies
        case .learning: draft.profile.learningTechnologies
        default: draft.profile.domains
        }
    }
    private var offeredChoices: [ProfileChoicePolicy.Choice] {
        draft.step == .domains
            ? ProfileChoicePolicy.domainChoices(reportedLanguages: reportedLanguages, selected: selection)
            : ProfileChoicePolicy.languageChoices(reportedLanguages: reportedLanguages, selected: selection)
    }
    private var choices: some View {
        LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 132), spacing: 10)], spacing: 12) {
            ForEach(offeredChoices, id: \.value) { choice in
                let selected = selection.contains(where: choice.matches)
                Button { toggle(choice) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Text(choice.label).multilineTextAlignment(.leading).layoutPriority(1); Spacer(minLength: 4); Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle").accessibilityHidden(true) }
                        if !choice.support.isSelectable || choice.support == .noMatchingReportedLanguage {
                            Text(choice.support.explanation).font(.caption).fontWeight(.regular)
                            if selected && !choice.support.isSelectable { Text("Remove saved choice").font(.caption.weight(.semibold)) }
                        }
                    }.font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 8)
                        .foregroundStyle(selected ? Folio.accentText : Folio.ink)
                        .background(selected ? Folio.accentLight : Folio.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Folio.accent : Folio.rule))
                }.disabled(!selected && !choice.support.isSelectable)
                    .accessibilityValue(selected ? "Selected" : "Not selected").accessibilityIdentifier("onboarding.choice.\(choice.value)")
            }
        }
    }
    private func toggle(_ choice: ProfileChoicePolicy.Choice) {
        let selected = selection.contains(where: choice.matches)
        guard selected || choice.support.isSelectable else { return }
        let values = selected ? selection.filter { !choice.matches($0) } : selection + [choice.value]
        switch draft.step {
        case .skills: draft.profile.knownTechnologies = values
        case .learning: draft.profile.learningTechnologies = values
        default: draft.profile.domains = values
        }
    }
    private var goals: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(ProfileChoicePolicy.supportedGoals, id: \.self) { value in
                Button { draft.profile.goal = value } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) { Text(value.title); Text(ProfileChoicePolicy.goalExplanation(value)).font(.footnote) }
                        Spacer(minLength: 8); Image(systemName: draft.profile.goal == value ? "checkmark.circle.fill" : "circle")
                    }.multilineTextAlignment(.leading).font(.body).padding(18).frame(maxWidth: .infinity, minHeight: 64).foregroundStyle(draft.profile.goal == value ? Folio.accentText : Folio.ink)
                        .background(draft.profile.goal == value ? Folio.accentLight : Folio.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Folio.rule))
                }.accessibilityIdentifier("onboarding.goal.\(value.rawValue)").accessibilityValue(draft.profile.goal == value ? "Selected" : "Not selected")
            }
            if let saved = draft.profile.goal, !ProfileChoicePolicy.supportedGoals.contains(saved) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(saved.title).font(.subheadline)
                    Text(ProfileChoicePolicy.goalExplanation(saved)).font(.footnote).foregroundStyle(Folio.secondary)
                    Button("Remove saved goal") { draft.profile.goal = nil }.frame(minHeight: 44).accessibilityIdentifier("onboarding.goal.remove")
                }.padding(14).background(Folio.surface, in: RoundedRectangle(cornerRadius: 12))
            }
            Button("No language priority") { draft.profile.goal = nil }.frame(minHeight: 44)
                .accessibilityValue(draft.profile.goal == nil ? "Selected" : "Not selected").accessibilityIdentifier("onboarding.goal.none")
        }
    }
    private var actions: some View {
        VStack(spacing: 10) {
            Button {
                if draft.step == .goals { finish() }
                else { draft.step = OnboardingStep(rawValue: draft.step.rawValue + 1) ?? .goals }
            } label: { HStack { Text(draft.step == .welcome ? "Choose interests" : draft.step == .goals ? editing ? "Save profile" : "Explore projects" : "Continue"); Spacer(); Image(systemName: "arrow.right") } }
                .buttonStyle(FolioButtonStyle()).accessibilityIdentifier("onboarding.continue")
            if !dynamicTypeSize.isAccessibilitySize && draft.step != .welcome { editabilityNote }
        }.padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 12).background(Folio.paper)
    }
    private var editabilityNote: some View { Text("Change these later in the You tab.").font(.caption).foregroundStyle(Folio.secondary) }
    private func finish(skipped: Bool = false) { preferences.completeOnboarding(draft.profile, skipped: skipped); onFinish() }
}
