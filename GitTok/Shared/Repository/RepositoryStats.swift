import SwiftUI
import GitTokCore

struct RepositoryStats: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let repo: RepoPreview
    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                FolioFlowLayout(spacing: 10, lineSpacing: 6) {
                    if let stars = repo.starCount {
                        Label(stars, systemImage: "star").fixedSize(horizontal: true, vertical: false)
                    }
                    if let language = repo.language, !language.isEmpty {
                        Text(language).fixedSize(horizontal: true, vertical: false)
                    }
                    if let issues = repo.openIssuesCount {
                        Label(issues, systemImage: "exclamationmark.circle").fixedSize(horizontal: true, vertical: false)
                    }
                    if let license = repo.license, !license.isEmpty {
                        licenseBadge(license).fixedSize(horizontal: true, vertical: false)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    if let stars = repo.starCount { Label(stars, systemImage: "star") }
                    if let language = repo.language, !language.isEmpty {
                        Circle().fill(Folio.accentText.opacity(0.7)).frame(width: 5, height: 5)
                        Text(language)
                    }
                    if let issues = repo.openIssuesCount {
                        Circle().fill(Folio.rule).frame(width: 4, height: 4)
                        Label(issues, systemImage: "exclamationmark.circle")
                    }
                    Spacer(minLength: 4)
                    if let license = repo.license, !license.isEmpty {
                        licenseBadge(license)
                    }
                }
            }
        }.font(.caption).foregroundStyle(Folio.secondary)
    }

    private func licenseBadge(_ license: String) -> some View {
        Text(license)
            .font(.system(.caption2, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Folio.rule))
    }
}

/// A sketch of the files actually supplied, never a fabricated product screenshot.
