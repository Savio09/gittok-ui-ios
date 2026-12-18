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
        var initial = preferences.onboardingDraft ?? OnboardingDraft(profile: preferences.profile)
        initial.step = initial.step.screen
        _draft = State(initialValue: initial)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    BrandWordmark(size: 31).padding(.top, 16)
                    if draft.step == .welcome { welcome }
                    else {
                        Text("Step \(draft.step.number) of 3").font(.subheadline.weight(.medium)).foregroundStyle(Folio.accentText)
                        Text(title).font(Folio.serif(36, relativeTo: .largeTitle)).accessibilityAddTraits(.isHeader)
                        Text(subtitle).font(.body).foregroundStyle(Folio.secondary)
                        if draft.step == .goals { goals }
                        else if draft.step == .skills { languages }
                        else { choices }
                    }
                    if dynamicTypeSize.isAccessibilitySize && draft.step != .welcome { editabilityNote }
                }.padding(.horizontal, 24).padding(.bottom, 28).frame(maxWidth: 600).frame(maxWidth: .infinity)
            }.id(draft.step).scrollDismissesKeyboard(.interactively)
                .background(Folio.paper)
                .safeAreaInset(edge: .bottom, spacing: 0) { actions }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if draft.step != .welcome { Button("Back", systemImage: "chevron.left") { draft.step = draft.step.previous }.accessibilityIdentifier("onboarding.back") }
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
        VStack(alignment: .leading, spacing: 16) {
            Text(editing ? "Your interests" : "Find a project worth your time.")
                .font(Folio.serif(42, relativeTo: .largeTitle)).tracking(-1.2)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding.welcome")
            if editing {
                Text("Choose your stack, project types, and contribution cadence.")
                    .font(.body).foregroundStyle(Folio.secondary)
            } else {
                Text("Triage active open-source codebases in seconds with honest readiness signals and code-derived walkthroughs.")
                    .font(.body).foregroundStyle(Folio.secondary).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 12) {
                    Label("Curated active OSS — no viral hype dumps", systemImage: "checkmark.seal")
                    Label("Ready-to-contribute signals & quick setup", systemImage: "terminal")
                    Label("Ranked to your stack, goals, and weekly time", systemImage: "slider.horizontal.3")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Folio.paper)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Folio.olive, in: RoundedRectangle(cornerRadius: 20))
            }
            if !account.signedIn && account.clerk != nil {
                Button("Sign in", action: onSignIn).font(.subheadline.weight(.medium)).frame(minHeight: 44).accessibilityIdentifier("onboarding.sign-in")
            }
        }
    }
    private var title: String {
        switch draft.step {
        case .welcome: "Welcome"
        case .skills, .learning: "Which languages interest you?"
        case .domains: "Which projects interest you?"
        case .goals: "What should come first?"
        }
    }
    private var subtitle: String {
        switch draft.step {
        case .welcome: ""
        case .skills, .learning: "Mark the ones you use or want to explore."
        case .domains: "Choose the kinds of projects you’d like to see."
        case .goals: "Set the order of projects in For you."
        }
    }
    private var languages: some View {
        let selected = draft.profile.knownTechnologies + draft.profile.learningTechnologies
        let offered = ProfileChoicePolicy.languageChoices(reportedLanguages: reportedLanguages, selected: selected)
        return VStack(spacing: 0) {
            ForEach(offered, id: \.value) { choice in
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    Text(choice.label).font(.headline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if choice.support.isSelectable {
                        HStack(spacing: 6) {
                            languageToggle(choice, learning: false)
                            languageToggle(choice, learning: true)
                        }
                    } else {
                        Button {
                            draft.profile.knownTechnologies.removeAll(where: choice.matches)
                            draft.profile.learningTechnologies.removeAll(where: choice.matches)
                        } label: {
                            Label("Remove", systemImage: "minus.circle").font(.subheadline)
                                .frame(minHeight: 44)
                        }.accessibilityLabel("\(choice.label). \(choice.support.explanation) Remove saved choice")
                            .accessibilityIdentifier("onboarding.choice.\(choice.value)")
                    }
                }.padding(.vertical, 4)
                if choice.support != .reportedLanguage {
                    Text(choice.support.explanation).font(.caption).foregroundStyle(Folio.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
                }
                Divider()
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Familiar vs. new tech mix")
                    .font(.headline)
                    .padding(.top, 18)
                ForEach(LearnMix.allCases, id: \.self) { mix in
                    let selected = draft.profile.learnMix == mix
                    Button { draft.profile.learnMix = mix } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(mix.title).font(.subheadline.weight(.semibold))
                                Text(mix.subtitle).font(.caption).foregroundStyle(selected ? Folio.accentText : Folio.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        }
                        .multilineTextAlignment(.leading)
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(selected ? Folio.accentText : Folio.ink)
                        .background(selected ? Folio.accentLight : Folio.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Folio.accent : Folio.rule))
                    }
                    .accessibilityIdentifier("onboarding.mix.\(mix.rawValue)")
                }
            }
        }
    }
    private func languageToggle(_ choice: ProfileChoicePolicy.Choice, learning: Bool) -> some View {
        let selected = (learning ? draft.profile.learningTechnologies : draft.profile.knownTechnologies)
            .contains(where: choice.matches)
        let title = learning ? "Explore" : "I use it"
        return Button {
            let field: WritableKeyPath<DeveloperProfile, [String]> = learning ? \.learningTechnologies : \.knownTechnologies
            if selected { draft.profile[keyPath: field].removeAll(where: choice.matches) }
            else { draft.profile[keyPath: field].append(choice.value) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 8)
            .frame(minWidth: 91, maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, minHeight: 44)
            .foregroundStyle(selected ? Folio.paper : Folio.secondary)
            .background(selected ? Folio.olive : Folio.surface, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(PressFeedbackStyle())
            .accessibilityLabel(learning ? "Explore \(choice.label)" : "I use \(choice.label)")
            .accessibilityIdentifier((learning ? "onboarding.explore." : "onboarding.choice.") + choice.value)
            .accessibilityValue(selected ? "Selected" : "Not selected")
    }
    private var selection: [String] { draft.profile.domains }
    private var offeredChoices: [ProfileChoicePolicy.Choice] {
        ProfileChoicePolicy.domainChoices(reportedLanguages: reportedLanguages, selected: selection)
    }
    @ViewBuilder private var choices: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 12) { projectTypes }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 10)], spacing: 12) { projectTypes }
        }
    }
    private var projectTypes: some View {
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
    private func toggle(_ choice: ProfileChoicePolicy.Choice) {
        let selected = selection.contains(where: choice.matches)
        guard selected || choice.support.isSelectable else { return }
        let values = selected ? selection.filter { !choice.matches($0) } : selection + [choice.value]
        draft.profile.domains = values
    }
    private var goals: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Open-source experience").font(.headline)
                FolioFlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(ContributionExperience.allCases, id: \.self) { exp in
                        let selected = draft.profile.experience == exp
                        Button { draft.profile.experience = exp } label: {
                            Text(exp.title)
                                .font(.footnote.weight(.medium))
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .frame(minHeight: 44)
                                .foregroundStyle(selected ? Folio.paper : Folio.ink)
                                .background(selected ? Folio.olive : Folio.surface, in: Capsule())
                                .overlay(Capsule().stroke(selected ? Folio.olive : Folio.rule))
                        }
                        .accessibilityIdentifier("onboarding.exp.\(exp.rawValue)")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Time you can give per week").font(.headline)
                FolioFlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(WeeklyTimeBudget.allCases, id: \.self) { budget in
                        let selected = draft.profile.timePerWeek == budget
                        Button { draft.profile.timePerWeek = budget } label: {
                            Text(budget.title)
                                .font(.footnote.weight(.medium))
                                .padding(.horizontal, 12).padding(.vertical, 10)
                                .frame(minHeight: 44)
                                .foregroundStyle(selected ? Folio.paper : Folio.ink)
                                .background(selected ? Folio.olive : Folio.surface, in: Capsule())
                                .overlay(Capsule().stroke(selected ? Folio.olive : Folio.rule))
                        }
                        .accessibilityIdentifier("onboarding.time.\(budget.rawValue)")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("Primary focus").font(.headline)
                ForEach(ProfileChoicePolicy.supportedGoals, id: \.self) { value in
                    Button { draft.profile.goal = value } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 6) { Text(value.title); Text(ProfileChoicePolicy.goalExplanation(value)).font(.footnote) }
                            Spacer(minLength: 8); Image(systemName: draft.profile.goal == value ? "checkmark.circle.fill" : "circle")
                        }.multilineTextAlignment(.leading).font(.body).padding(16).frame(maxWidth: .infinity, minHeight: 60).foregroundStyle(draft.profile.goal == value ? Folio.accentText : Folio.ink)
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
    }
    private var actions: some View {
        VStack(spacing: 10) {
            Button {
                if draft.step == .goals { finish() }
                else { draft.step = draft.step.next }
            } label: { HStack { Text(draft.step == .welcome ? "Set up my developer profile" : draft.step == .goals ? editing ? "Save profile" : "Explore projects" : "Continue"); Spacer(); Image(systemName: "arrow.right") } }
                .buttonStyle(FolioButtonStyle()).clipShape(RoundedRectangle(cornerRadius: 14)).accessibilityIdentifier("onboarding.continue")
            if draft.step == .welcome && !editing {
                Button("Browse curated active OSS") { finish(skipped: true) }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Folio.secondary)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("onboarding.browse")
            }
            if !dynamicTypeSize.isAccessibilitySize && draft.step != .welcome { editabilityNote }
        }.padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 12).background(Folio.paper)
    }
    private var editabilityNote: some View { Text("Change these later in the You tab.").font(.caption).foregroundStyle(Folio.secondary) }
    private func finish(skipped: Bool = false) { preferences.completeOnboarding(draft.profile, skipped: skipped); onFinish() }
}

private struct WelcomeProject: Identifiable {
    let id: String
    let slug: String
    let name: String
    let language: String
    let icon: String
    let question: String

    static let examples: [Self] = [
        .init(id: "example", slug: "tartley/colorama", name: "Colorama", language: "Python",
              icon: "terminal", question: "How does a terminal print in color?"),
        .init(id: "slugify", slug: "sindresorhus/slugify", name: "Slugify", language: "JavaScript",
              icon: "link", question: "How does “Hello World” become “hello-world”?"),
        .init(id: "schedule", slug: "dbader/schedule", name: "Schedule", language: "Python",
              icon: "clock", question: "What makes a task run every hour?")
    ]
}
