import SwiftUI
import GitTokCore

struct FolioSearchSheet: View {
    @Bindable var store: RepositorySearchStore
    let onOpen: (RepoPreview) -> Void
    let onLookup: () -> Void
    let onExample: (RepoAddress) -> Void
    @State private var sample: CodeGuide?
    @State private var openAfterReading: RepoAddress?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            results
        }
        .background(Folio.surface)
        .presentationDetents([.fraction(0.68), .large]).presentationDragIndicator(.visible).presentationCornerRadius(28)
        .presentationContentInteraction(.scrolls)
        .task { searching = true }
        .task(id: store.requestID) { await store.performRequest() }
        .onDisappear { store.cancel() }
        .sheet(item: $sample, onDismiss: {
            if let address = openAfterReading {
                onExample(address)
                dismiss()
            }
        }) { guide in
            SourceTraceReader(trace: guide.trace, guide: guide, destination: .library(open: {
                openAfterReading = try? RepoAddress(guide.id)
                sample = nil
            }, close: { sample = nil }))
            .background(Folio.paper).foregroundStyle(Folio.ink)
        }
    }

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Filter by language with a query like language:Swift.")
                    .font(.caption).foregroundStyle(Folio.secondary)
                Button { onLookup(); dismiss() } label: {
                    HStack { Text("Open a repository by name"); Spacer(); Image(systemName: "arrow.up.right") }
                }.buttonStyle(FolioButtonStyle(secondary: true)).accessibilityIdentifier("lookup.open")
                if store.query.isEmpty {
                    Text("Example projects · Offline").font(.subheadline.weight(.medium)).foregroundStyle(Folio.secondary)
                    GuideList { guide in
                        searching = false
                        sample = guide
                    }
                }
                if store.isLoading {
                    BrowsingProgress(label: "Searching GitHub…").id(store.requestID).frame(maxWidth: .infinity).padding(.vertical, 18).accessibilityIdentifier("search.loading")
                }
                ForEach(store.items, id: \.slug) { repo in
                    Button { onOpen(repo); dismiss() } label: {
                        HStack(spacing: 12) {
                            if !dynamicTypeSize.isAccessibilitySize { RepositoryMark(repo: repo) }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(repo.slug).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                                if let language = repo.language { Text(language).font(.caption2).foregroundStyle(Folio.accentText) }
                                if !repo.description.isEmpty { Text(repo.description).font(.caption).foregroundStyle(Folio.secondary).lineLimit(2).multilineTextAlignment(.leading) }
                            }
                            Spacer(minLength: 0)
                            if !dynamicTypeSize.isAccessibilitySize { Image(systemName: "arrow.right").font(.caption) }
                        }.frame(minHeight: 44).padding(.vertical, 6).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("search.\(repo.slug)")
                    Rectangle().fill(Folio.rule).frame(height: 0.5)
                }
                if let error = store.error {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Search couldn’t finish.").font(.subheadline.weight(.semibold))
                        Text(error).font(.footnote).foregroundStyle(Folio.secondary).accessibilityIdentifier("search.error")
                        Button("Try again") { store.retry() }.buttonStyle(FolioButtonStyle(secondary: true)).accessibilityIdentifier("search.retry")
                    }
                } else if store.hasSearched && store.items.isEmpty && !store.isLoading {
                    Text("No matching public projects. Try a different name or a broader search.").font(.footnote).foregroundStyle(Folio.secondary).accessibilityIdentifier("search.empty")
                }
                if store.isLoadingMore { ProgressView("Loading more projects…").frame(maxWidth: .infinity) }
                else if store.nextCursor != nil && store.error == nil {
                    Button("Load more results") { store.requestMore() }.buttonStyle(FolioButtonStyle(secondary: true)).accessibilityIdentifier("search.more")
                }
                if store.hasSearched {
                    Text("GitHub ranks results by relevance and returns up to 1,000 matches.").font(.caption2).foregroundStyle(Folio.secondary)
                }
            }.padding(.horizontal, 23).padding(.vertical, 18)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var searchHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Folio.secondary)
                TextField("Name, topic, or owner/repository", text: $store.query)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().focused($searching)
                    .submitLabel(.search).onSubmit { searching = false; store.retry() }.accessibilityIdentifier("feed.search")
                if !store.query.isEmpty {
                    Button { store.query = "" } label: { Image(systemName: "xmark.circle.fill").frame(width: 48, height: 48).contentShape(Rectangle()) }
                        .accessibilityLabel("Clear search").accessibilityIdentifier("search.clear")
                }
            }.font(.footnote).padding(.horizontal, 14).frame(minHeight: 52)
                .background(Folio.paper, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).stroke(Folio.rule))
        }.padding(.horizontal, 23).padding(.top, 14).padding(.bottom, 12).background(Folio.surface)
    }

    @ViewBuilder private var heading: some View {
        if dynamicTypeSize.isAccessibilitySize && verticalSizeClass == .compact {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 9) {
                    Text("PUBLIC GITHUB REPOSITORIES")
                        .font(.system(size: 9, weight: .semibold)).tracking(1.2).foregroundStyle(Folio.accentText)
                    Text("Search projects").font(Folio.serif(28)).tracking(-0.7).accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.caption).frame(width: 32, height: 32)
                        .background(Folio.paper, in: Circle()).frame(width: 48, height: 48).contentShape(Rectangle())
                }.accessibilityLabel("Close dialog")
            }
        } else {
            FolioSheetHeading(eyebrow: "PUBLIC GITHUB REPOSITORIES", title: "Search projects")
        }
    }
}
