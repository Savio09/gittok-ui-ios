import SwiftUI
import GitTokCore

struct SettingsView: View {
    @AppStorage("backendURL", store: AppConnection.preferences) private var savedURL: String?
    @State private var address = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form {
            Section {
                TextField("Server address", text: $address).keyboardType(.URL).textContentType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityIdentifier("settings.url")
                if let error { Text(error).foregroundStyle(Folio.accentText).accessibilityIdentifier("settings.error") }
                Button("Save connection") {
                    do {
                        let url = try APIClient.validatedBaseURL(address)
                        savedURL = url.absoluteString; dismiss()
                    } catch { self.error = error.localizedDescription }
                }.frame(minHeight: 44).accessibilityIdentifier("settings.save")
                if savedURL != nil && !AppConnection.defaultAddress.isEmpty {
                    Button("Use app default") { savedURL = nil; dismiss() }
                        .frame(minHeight: 44).accessibilityIdentifier("settings.use-default")
                }
            } header: { Text("Backend connection") } footer: {
                Text("Use an HTTPS address for a hosted server. For local development, connect your iPhone and computer to the same network.")
            }
            Section("About this collection") {
                Text("GitTok shows sources from public repositories. When available, a preview also includes connected code blocks or a recording from a sandbox run.")
            }
        }
        .scrollContentBackground(.hidden).background(Folio.paper).foregroundStyle(Folio.ink)
        .navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
        .onAppear { address = savedURL ?? AppConnection.defaultAddress }
    }
}
