import SwiftUI
import GitTokCore

struct SettingsView: View {
    @AppStorage("backendURL", store: AppConnection.preferences) private var savedURL: String?
    @State private var address = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(AccountSession.self) private var account

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        Form {
            Section("Account") {
                HStack {
                    Text("Status")
                    Spacer()
                    Text(accountStatusLabel).foregroundStyle(Folio.secondary)
                }
                if account.signedIn {
                    Button(account.requiresControlledAccountSurface ? "Your account" : "Manage account") {
                        dismiss()
                        account.isPresented = true
                    }.frame(minHeight: 44).accessibilityIdentifier("settings.manage-account")
                    Button(account.signingOut ? "Signing out…" : "Sign out", role: .destructive) {
                        Task { await account.signOut() }
                    }.disabled(account.signingOut).frame(minHeight: 44).accessibilityIdentifier("settings.sign-out")
                } else if account.clerk != nil {
                    Button("Sign in or create an account") {
                        dismiss()
                        account.isPresented = true
                    }.frame(minHeight: 44).accessibilityIdentifier("settings.sign-in")
                }
            }

            Section {
                Text("Public repository previews are fetched from GitHub through GitTok. As a guest, your interests and shortlist stay on this device. Signing in enables verified account access.")
                    .font(.footnote)
                    .foregroundStyle(Folio.secondary)
            } header: { Text("Privacy & Data") }

            Section("About") {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(appVersion).foregroundStyle(Folio.secondary)
                }
                if let caps = account.capabilities {
                    HStack {
                        Text("Storage")
                        Spacer()
                        Text(caps.persistence == "postgres" ? "Cloud persistent" : "Standard").foregroundStyle(Folio.secondary)
                    }
                }
            }

            #if DEBUG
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
            } header: { Text("Developer: Backend connection") } footer: {
                Text("Debug builds only. Use an HTTPS address for a hosted server.")
            }
            #endif
        }
        .scrollContentBackground(.hidden).background(Folio.paper).foregroundStyle(Folio.ink)
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .onAppear { address = savedURL ?? AppConnection.defaultAddress }
    }

    private var accountStatusLabel: String {
        if !account.signedIn { return "Guest" }
        switch account.verificationState {
        case .verified: return "Signed in · Verified"
        case .verifying: return "Signed in · Verifying…"
        case .failed: return "Signed in · Offline"
        case .guest: return "Signed in"
        }
    }
}
