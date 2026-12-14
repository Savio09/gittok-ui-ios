import SwiftUI
import GitTokCore

struct BrowsingProgress: View {
    let label: String
    @State private var delayed = false

    var body: some View {
        ProgressView(delayed ? "Still connecting. This can take a minute." : label)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .task {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                delayed = true
            }
    }
}

struct StateMessage: View {
    let title: String
    let message: String
    let symbol: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Folio.accentText).accessibilityHidden(true)
            Text(title).font(Folio.serif(26)).accessibilityAddTraits(.isHeader)
            Text(message).font(.footnote).foregroundStyle(Folio.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
