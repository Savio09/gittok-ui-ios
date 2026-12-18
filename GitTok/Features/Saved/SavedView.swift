import SwiftUI
import GitTokCore

struct FolioSavedView: View {
    let onSearch: () -> Void
    let onProfile: () -> Void
    let onExplore: () -> Void
    let onOpen: (SavedSourceOrigin) -> Void
    @Environment(DiscoveryPreferences.self) private var preferences
    @Environment(AccountSession.self) private var account
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    if preferences.saved.isEmpty {
                        VStack(alignment: .leading, spacing: 20) {
                            StateMessage(title: "No saved projects yet", message: "Tap a project’s bookmark to save it here.", symbol: "bookmark")
                            Button(action: onExplore) { HStack { Text("Explore projects"); Spacer(); Image(systemName: "arrow.right") } }.buttonStyle(FolioButtonStyle())
                        }.padding(.vertical, 36)
                    } else {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Saved projects").font(Folio.serif(32)).accessibilityAddTraits(.isHeader)
                            Spacer()
                            Text(preferences.saved.count, format: .number).font(.headline.monospacedDigit()).foregroundStyle(Folio.secondary)
                        }.padding(.bottom, 8)
                        if !account.signedIn && account.clerk != nil {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Saved on this device").font(.footnote.weight(.semibold)).foregroundStyle(Folio.ink)
                                    Text("Sign in to keep your shortlist synced across devices.")
                                        .font(.caption).foregroundStyle(Folio.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 4)
                                Button("Sign in") { account.isPresented = true }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12).frame(minHeight: 36)
                                    .foregroundStyle(Folio.paper)
                                    .background(Folio.olive, in: Capsule())
                                    .accessibilityIdentifier("saved.sign-in-banner")
                            }
                            .padding(14)
                            .background(Folio.accentLight, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Folio.rule))
                        }
                    }
                    ForEach(preferences.saved, id: \.savedIdentity) { repo in
                        let origin = preferences.sourceOrigin(for: repo)
                        HStack(spacing: 4) {
                            Button {
                                guard let origin, preferences.isCurrentSourceOrigin(origin),
                                      let current = preferences.sourceOrigin(for: repo) else { return }
                                onOpen(current)
                            } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    RepositoryMark(repo: repo)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(repo.owner).font(.caption).foregroundStyle(Folio.secondary)
                                        Text(repo.name).font(Folio.serif(22)).foregroundStyle(Folio.ink)
                                        Text(repo.description).font(.caption).foregroundStyle(Folio.secondary).lineLimit(2).multilineTextAlignment(.leading)
                                        Text(preferences.sourceIsHeld(repo) ? "Source check required" : [repo.language, repo.kindTitle].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption2).foregroundStyle(Folio.accentText)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.right").font(.caption).padding(.top, 4)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("saved.\(repo.slug)")
                            BookmarkButton(repo: repo)
                        }.padding(13).background(Folio.surface, in: RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).stroke(Folio.rule)).padding(.top, 2)
                    }
                }.padding(.horizontal, 20).padding(.top, 28)
                Spacer(minLength: 30)
            }.frame(maxWidth: 600).frame(maxWidth: .infinity)
        }.background(Folio.paper)
            .safeAreaInset(edge: .top, spacing: 0) {
                FolioHeader(onSearch: onSearch, onProfile: onProfile).background(Folio.paper).overlay(alignment: .bottom) { Rectangle().fill(Folio.rule).frame(height: 0.5) }
            }
    }
}
