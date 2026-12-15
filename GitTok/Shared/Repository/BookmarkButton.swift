import SwiftUI
import GitTokCore

struct BookmarkButton: View {
    let repo: RepoPreview
    var identifier: String?
    @Environment(DiscoveryPreferences.self) private var preferences
    var body: some View {
        Button { preferences.toggleSaved(repo) } label: {
            Image(systemName: preferences.isSaved(repo) ? "bookmark.fill" : "bookmark")
                .font(.system(size: 18)).foregroundStyle(preferences.isSaved(repo) ? Folio.accentText : Folio.secondary)
                .frame(width: 34, height: 34).background(preferences.isSaved(repo) ? Folio.accentLight : .clear, in: Circle()).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(PressFeedbackStyle()).accessibilityLabel("\(preferences.isSaved(repo) ? "Unsave" : "Save") \(repo.name)")
            .accessibilityValue(preferences.isSaved(repo) ? "Saved" : "Not saved")
            .accessibilityIdentifier(identifier ?? "save.\(repo.slug)")
    }
}
