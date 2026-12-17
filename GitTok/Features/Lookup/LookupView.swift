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
                        Text("Open a repository").font(Folio.serif(32)).accessibilityAddTraits(.isHeader)
                        Text("Enter the owner and name of a public GitHub project.")
                            .font(.subheadline).foregroundStyle(Folio.secondary).padding(.bottom, 8)
                        TextField("owner/repository", text: $input).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .font(.body.monospaced()).keyboardType(.URL).submitLabel(.go).onSubmit(open)
                            .onChange(of: input) { error = nil }
                            .padding(14).frame(minHeight: 50)
                            .background(Folio.surface, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(error == nil ? Folio.rule : Folio.accentText))
                            .accessibilityIdentifier("lookup.input")
                        if let error { Text(error).foregroundStyle(Folio.accentText).font(.subheadline).accessibilityIdentifier("lookup.error") }
                    }
                    Button(action: open) { Label("Open project", systemImage: "arrow.right").frame(maxWidth: .infinity) }
                        .buttonStyle(FolioButtonStyle()).accessibilityIdentifier("lookup.submit")
                }.padding(24)
            }
            .background(Folio.paper).foregroundStyle(Folio.ink)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.frame(minHeight: 44) } }
        }
    }
    private func open() {
        do { let address = try RepoAddress(input); error = nil; onOpen(address); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
