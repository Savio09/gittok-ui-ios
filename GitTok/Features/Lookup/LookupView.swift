import SwiftUI
import GitTokCore

struct LookupView: View {
    let onOpen: (RepoAddress) -> Void
    @State private var input = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("GitHub repository").font(Folio.serif(30)).accessibilityAddTraits(.isHeader)
                        Text("Enter a public repository, such as tartley/colorama.").font(.subheadline).foregroundStyle(Folio.secondary)
                        TextField("owner/repository", text: $input).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.go).onSubmit(open)
                            .padding(12).frame(minHeight: 48).overlay(Rectangle().stroke(Folio.rule)).accessibilityIdentifier("lookup.input")
                        if let error { Text(error).foregroundStyle(Folio.accentText).font(.subheadline).accessibilityIdentifier("lookup.error") }
                    }
                    Button(action: open) { Label("Open project", systemImage: "arrow.right").frame(maxWidth: .infinity) }
                        .buttonStyle(FolioButtonStyle()).accessibilityIdentifier("lookup.submit")
                }.padding(24)
            }
            .background(Folio.paper).foregroundStyle(Folio.ink)
            .navigationTitle("Open repository").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.frame(minHeight: 44) } }
        }
    }
    private func open() {
        do { let address = try RepoAddress(input); error = nil; onOpen(address); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
