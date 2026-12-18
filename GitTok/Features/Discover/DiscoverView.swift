import SwiftUI
import GitTokCore

struct FolioDiscoverView: View {
    let store: FeedStore
    let results: [ProfileRanking.RankedCandidate]
    @Binding var personalized: Bool
    @Binding var filter: String
    let languages: [String]
    let onSearch: () -> Void
    let onProfile: () -> Void
    let onFilters: () -> Void
    let onSettings: () -> Void
    let onOpen: (RepoPreview, Bool) -> Void
    let onSkip: (RepoPreview) -> Void
    @Environment(DiscoveryPreferences.self) private var preferences
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var chips: [String] { Array((["All", "Frontend", "Backend"] + languages.prefix(3) + (filter == "All" ? [] : [filter])).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }) }
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    if personalized { rankingDetails }
                    Text(store.subtitle ?? "Curated active open source · contributor-ready")
                        .font(.caption).foregroundStyle(Folio.secondary)
                        .padding(.vertical, 10).accessibilityIdentifier("feed.selection")
                    if store.isLoading && store.items.isEmpty {
                        BrowsingProgress(label: "Opening the collection…").padding(.vertical, 44).frame(maxWidth: .infinity).accessibilityIdentifier("feed.loading")
                    }
                    if let error = store.error {
                        VStack(alignment: .leading, spacing: 16) {
                            StateMessage(title: store.paginationFailed ? "Couldn’t load the next page" : "Couldn’t load the collection", message: error, symbol: "wifi.exclamationmark").accessibilityIdentifier("feed.error")
                            Button("Try again") { Task { await store.retry() } }.buttonStyle(FolioButtonStyle())
                            Button("Connection settings", action: onSettings).font(.footnote).frame(minHeight: 44).accessibilityIdentifier("settings.open")
                        }.padding(.vertical, 24)
                    }
                    if !store.isLoading && store.error == nil && results.isEmpty {
                        VStack(alignment: .leading, spacing: 16) {
                            let allSkipped = !store.items.isEmpty && !preferences.skippedSlugs.isEmpty && filter == "All"
                            StateMessage(
                                title: store.items.isEmpty ? "No projects yet" : allSkipped ? "All loaded projects skipped" : "No matching projects",
                                message: store.items.isEmpty ? "Try again later or search GitHub." : allSkipped ? "Reset skipped projects or load more from the catalog." : "Try another filter or search for a repository.",
                                symbol: allSkipped ? "eye.slash" : "magnifyingglass"
                            )
                            if allSkipped {
                                Button("Reset skipped projects") { preferences.resetSkipped() }.buttonStyle(FolioButtonStyle(secondary: true))
                            } else {
                                Button("Show all projects") { filter = "All" }.buttonStyle(FolioButtonStyle(secondary: true))
                            }
                            Button("Open a repository", action: onSearch).font(.footnote).frame(minHeight: 44).accessibilityIdentifier("lookup.open")
                        }.padding(.vertical, 30)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(results, id: \.repository.savedIdentity) { result in
                            FolioStoryCard(
                                repo: result.repository, reasons: result.reasons,
                                onOpen: { onOpen(result.repository, false) },
                                onEvidence: { onOpen(result.repository, true) },
                                onSkip: { onSkip(result.repository) }
                            )
                        }
                    }
                    if store.nextCursor != nil {
                        Button { Task { await store.loadMore() } } label: {
                            HStack { Text("Load more projects"); Spacer(); if store.isLoadingMore { ProgressView() } else { Image(systemName: "arrow.down") } }
                        }.buttonStyle(FolioButtonStyle(secondary: true)).disabled(store.isLoading || store.isLoadingMore).padding(.vertical, 18).accessibilityIdentifier("feed.more")
                    }
                }.padding(.horizontal, 20).padding(.bottom, 24)
            }.frame(maxWidth: 600).frame(maxWidth: .infinity)
        }.background(Folio.paper).refreshable { await store.refresh() }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                FolioHeader(onSearch: onSearch)
                feedTabs
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 7) { ForEach(chips, id: \.self) { value in chip(value) } }.padding(.horizontal, 22)
                }.padding(.vertical, 4)
                }.background(Folio.paper).overlay(alignment: .bottom) { Rectangle().fill(Folio.rule).frame(height: 0.5) }
            }
    }
    private var rankingDetails: some View {
        VStack(alignment: .leading, spacing: 0) {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Projects matching your languages and interests appear first.")
                    if let goal = preferences.profile.goal, ProfileChoicePolicy.supportedGoals.contains(goal) {
                        Text(ProfileChoicePolicy.goalExplanation(goal))
                    }
                    Button("Edit interests", action: onProfile)
                        .frame(minHeight: 44)
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("How projects are ranked")
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
            }
            if !results.isEmpty && results.allSatisfy({ $0.reasons.isEmpty }) {
                Text("No matches yet. Showing projects in Discover order.")
                    .font(.caption)
                    .foregroundStyle(Folio.secondary)
            }
        }
        .tint(Folio.accentText)
    }
    private var feedTabs: some View {
        HStack(spacing: dynamicTypeSize.isAccessibilitySize ? 14 : 22) {
            feedTab("Discover", selected: !personalized) { personalized = false }
            feedTab("For you", selected: personalized) { personalized = true }
            Spacer()
            Button(action: onFilters) { Image(systemName: "line.3.horizontal.decrease").frame(width: 44, height: 44) }.foregroundStyle(Folio.secondary).accessibilityLabel("Filter repositories").accessibilityIdentifier("filter.open")
        }.overlay(alignment: .bottom) { Rectangle().fill(Folio.rule).frame(height: 0.5) }.padding(.horizontal, 22)
    }
    private func feedTab(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { HStack(spacing: 5) { Text(title).lineLimit(1).fixedSize(horizontal: true, vertical: false); if title == "For you" { Circle().fill(Folio.accentText).frame(width: 4, height: 4) } }.font(.subheadline.weight(.semibold)).frame(minHeight: 44) }
            .foregroundStyle(selected ? Folio.ink : Folio.secondary).overlay(alignment: .bottom) { if selected { Capsule().fill(Folio.accent).frame(height: 3) } }
            .accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier(title == "For you" ? "feed.for-you" : "feed.discover")
    }
    private func chip(_ value: String) -> some View {
        Button { filter = value } label: {
            Text(value == "All" ? "Popular" : value).font(.caption.weight(.medium)).padding(.horizontal, 13).padding(.vertical, 7)
                .foregroundStyle(filter == value ? Folio.paper : Folio.ink).background(filter == value ? Folio.ink : .clear, in: Capsule())
                .overlay(Capsule().stroke(filter == value ? Folio.ink : Folio.rule)).frame(minHeight: 44)
        }.accessibilityAddTraits(filter == value ? .isSelected : []).accessibilityIdentifier("filter.\(value)")
    }
}
