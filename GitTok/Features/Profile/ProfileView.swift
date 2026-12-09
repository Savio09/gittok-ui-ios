import SwiftUI
import GitTokCore

struct FolioProfileView: View {
    let languages: [String]
    let onSearch: () -> Void
    let onForYou: () -> Void
    let onSettings: () -> Void
    let onLookup: () -> Void
    let onEdit: () -> Void
    @State private var confirmReset = false
    @Environment(DiscoveryPreferences.self) private var preferences
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                VStack(spacing: 12) {
                    Image(systemName: "person").font(.system(size: 30, weight: .light)).foregroundStyle(Folio.accentText).frame(width: 76, height: 76).background(Folio.accentLight, in: RoundedRectangle(cornerRadius: 24))
                    Text("Your developer profile").font(Folio.serif(26)).accessibilityAddTraits(.isHeader)
                    Text("Make discovery feel a little more like you.").font(.caption).foregroundStyle(Folio.secondary)
                }.padding(.top, 25).padding(.bottom, 36)
                AccountSummary().padding(.horizontal, 24).padding(.bottom, 24)
                VStack(alignment: .leading, spacing: 16) {
                    Button("Edit my discovery profile", action: onEdit).buttonStyle(FolioButtonStyle(secondary: true)).accessibilityIdentifier("profile.edit")
                    Text("Orders the projects loaded here using reported language, reported or inferred type, and selected description phrases. Missing information stays unknown.").font(.caption).foregroundStyle(Folio.secondary)
                    profileGroup("Languages I know", values: preferences.profile.knownTechnologies, domains: false, identifier: "known")
                    profileGroup("Languages I want to explore", values: preferences.profile.learningTechnologies, domains: false, identifier: "learning")
                    profileGroup("Other saved interests", values: preferences.profile.domains, domains: true, identifier: "domains")
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Language priority").font(.subheadline.weight(.semibold))
                        if let goal = preferences.profile.goal {
                            Text(goal.title).font(.footnote)
                            Text(ProfileChoicePolicy.goalExplanation(goal)).font(.caption).foregroundStyle(Folio.secondary)
                        } else { Text("Known and learning languages have equal ordering influence.").font(.caption).foregroundStyle(Folio.secondary) }
                    }.accessibilityIdentifier("profile.goal")
                    Button(action: onForYou) { HStack { Text("See my For you feed"); Spacer(); Image(systemName: "arrow.right") } }.buttonStyle(FolioButtonStyle()).padding(.top, 10).accessibilityIdentifier("profile.for-you")
                    HStack {
                        profileCount(preferences.saved.count, "Saved projects")
                        Rectangle().fill(Folio.rule).frame(width: 0.5, height: 44)
                        profileCount(preferences.interests.count, "Interests")
                    }.padding(.vertical, 18).background(Folio.surface, in: RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).stroke(Folio.rule)).padding(.vertical, 8)
                    Label("Your saved projects and interests stay on this device.", systemImage: "info.circle").font(.caption).foregroundStyle(Folio.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(action: onLookup) { Label("Open a repository by name", systemImage: "arrow.up.right").frame(maxWidth: .infinity, alignment: .leading) }.font(.footnote).frame(minHeight: 44).accessibilityIdentifier("profile.lookup")
                    Button(action: onSettings) { Label("Connection settings", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading) }.font(.footnote).frame(minHeight: 44).accessibilityIdentifier("settings.open")
                    Button("Reset discovery profile") { confirmReset = true }.frame(maxWidth: .infinity).buttonStyle(FolioButtonStyle(secondary: true)).accessibilityIdentifier("profile.reset")
                }.padding(.horizontal, 24).padding(.bottom, 30)
            }.frame(maxWidth: 600).frame(maxWidth: .infinity)
        }.background(Folio.paper)
            .alert("Reset discovery profile?", isPresented: $confirmReset) {
                Button("Cancel", role: .cancel) {}
                Button("Reset profile", role: .destructive) { preferences.resetProfile(); onEdit() }
            } message: { Text("Your saved projects will be kept. You can choose new interests in the profile setup.") }
            .safeAreaInset(edge: .top, spacing: 0) {
                FolioHeader(onSearch: onSearch, onProfile: {}).background(Folio.paper).overlay(alignment: .bottom) { Rectangle().fill(Folio.rule).frame(height: 0.5) }
            }
    }
    private func profileGroup(_ title: String, values: [String], domains: Bool, identifier: String) -> some View {
        let offered = domains ? ProfileChoicePolicy.domainChoices(reportedLanguages: languages, selected: values) : ProfileChoicePolicy.languageChoices(reportedLanguages: languages, selected: values)
        let selected = offered.filter { choice in values.contains(where: choice.matches) }
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            if selected.isEmpty { Text("None selected").font(.caption).foregroundStyle(Folio.secondary) }
            ForEach(selected, id: \.value) { choice in
                VStack(alignment: .leading, spacing: 3) {
                    Text(choice.label).font(.footnote)
                    if domains || !choice.support.isSelectable || choice.support == .noMatchingReportedLanguage {
                        Text(choice.support.explanation).font(.caption).foregroundStyle(Folio.secondary)
                    }
                }.accessibilityIdentifier("profile.\(identifier).\(choice.value)")
            }
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("profile.\(identifier)")
    }
    private func profileCount(_ count: Int, _ label: String) -> some View {
        VStack(spacing: 5) { Text("\(count)").font(.title2.weight(.semibold)); Text(label).font(.caption2).foregroundStyle(Folio.secondary) }.frame(maxWidth: .infinity)
    }
}
