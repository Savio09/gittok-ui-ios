import SwiftUI
import GitTokCore

struct FolioHeader: View {
    let onSearch: () -> Void
    var body: some View {
        HStack {
            BrandWordmark()
            Spacer()
            Button(action: onSearch) { Image(systemName: "magnifyingglass").font(.system(size: 19)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("Search repositories").accessibilityIdentifier("search.open")
        }.padding(.horizontal, 20).frame(minHeight: 58).foregroundStyle(Folio.ink)
    }
}
