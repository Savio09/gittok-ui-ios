import SwiftUI
import GitTokCore

struct SettingsView: View {
    @AppStorage("backendURL", store: AppConnection.preferences) private var savedURL: String?
    @State private var address = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form {
            if let override = ProcessInfo.processInfo.environment["GITTOK_BASE_URL"] {
                Section {
                    Text(verbatim: override).textSelection(.enabled)
                        .accessibilityIdentifier("settings.active")
                } header: { Text("Active simulator server") } footer: {
                    Text("This launch uses the server set by Xcode. Changes below apply on a normal launch.")
                }
            }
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
                Text("Use an HTTPS address for a hosted server.")
            }
        }
        .scrollContentBackground(.hidden).background(Folio.paper).foregroundStyle(Folio.ink)
        .navigationTitle("Connection").navigationBarTitleDisplayMode(.inline)
        .onAppear { address = savedURL ?? AppConnection.defaultAddress }
    }
}
