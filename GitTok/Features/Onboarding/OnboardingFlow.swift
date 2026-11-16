import SwiftUI
import GitTokCore

struct OnboardingFlow: View {
    let preferences: DiscoveryPreferences
    let editing: Bool
    let reportedLanguages: [String]
    let onFinish: () -> Void
    let onSignIn: () -> Void
    @State private var draft: OnboardingDraft
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AccountSession.self) private var account
    init(preferences: DiscoveryPreferences, reportedLanguages: [String] = [], editing: Bool = false, onFinish: @escaping () -> Void, onSignIn: @escaping () -> Void) {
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
                        Text("\(draft.step.rawValue) OF 4 · YOUR DISCOVERY PROFILE").font(.caption2.weight(.medium)).tracking(1.5).foregroundStyle(Folio.accentText)
                        Text(title).font(Folio.serif(36, relativeTo: .largeTitle)).accessibilityAddTraits(.isHeader)
                        Text(subtitle).font(.body).foregroundStyle(Folio.secondary)
                        if draft.step == .goals { goals }
                        else { choices }
                    }
                    if dynamicTypeSize.isAccessibilitySize { editabilityNote }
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
            Text("OPEN SOURCE.\nPERSONAL CURIOSITY.").font(.caption2.weight(.semibold)).tracking(2).foregroundStyle(Folio.accentText)
            Text("Find the projects\nworth your time.").font(Folio.serif(44, relativeTo: .largeTitle)).tracking(-1.2).accessibilityAddTraits(.isHeader)
            Text("Get the idea. Follow the evidence. Choose where you want to go deeper.").font(.title3).foregroundStyle(Folio.secondary)
            VStack(alignment: .leading, spacing: 20) {
                welcomeRow("sparkle.magnifyingglass", "Discover with direction", "Tell us what you know and what you want to learn.")
                welcomeRow("play.rectangle", "Understand before you clone", "Short visual walkthroughs make unfamiliar projects easier to explore.")
                welcomeRow("text.magnifyingglass", "Stay close to the source", "Check the evidence behind an explanation, then continue on GitHub.")
            }.padding(20).background(Folio.surface, in: RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Folio.rule))
            if !account.signedIn {
                Button("Already have an account? Sign in", action: onSignIn).font(.footnote.weight(.medium)).frame(minHeight: 44).accessibilityIdentifier("onboarding.sign-in")
            }
        }.accessibilityIdentifier("onboarding.welcome")
    }
    private func welcomeRow(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Folio.accentText).frame(width: 26)
            VStack(alignment: .leading, spacing: 5) { Text(title).font(.subheadline.weight(.semibold)); Text(detail).font(.footnote).foregroundStyle(Folio.secondary) }
        }
    }
    private var title: String {
        switch draft.step {
        case .welcome: "Welcome"
        case .skills: "Start with what you know."
        case .learning: "Make room for something new."
        case .domains: "What catches your curiosity?"
        case .goals: "What brings you here?"
        }
    }
    private var subtitle: String {
        switch draft.step {
        case .welcome: ""
        case .skills: "Which languages do you use?"
        case .learning: "Which languages would you like to explore?"
        case .domains: "Choose project types or phrases you’d like to see in descriptions."
        case .goals: "Choose whether familiar languages or languages you want to learn come first."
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
            } label: { HStack { Text(draft.step == .welcome ? "Make it yours" : draft.step == .goals ? editing ? "Save profile" : "Explore projects" : "Continue"); Spacer(); Image(systemName: "arrow.right") } }
                .buttonStyle(FolioButtonStyle()).accessibilityIdentifier("onboarding.continue")
            if !dynamicTypeSize.isAccessibilitySize { editabilityNote }
        }.padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 12).background(Folio.paper)
    }
    private var editabilityNote: some View { Text("Your choices stay editable in You.").font(.caption).foregroundStyle(Folio.secondary) }
    private func finish(skipped: Bool = false) { preferences.completeOnboarding(draft.profile, skipped: skipped); onFinish() }
}
