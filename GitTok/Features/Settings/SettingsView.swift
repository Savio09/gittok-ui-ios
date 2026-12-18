import AuthenticationServices
import SwiftUI
import UIKit
import GitTokCore

@MainActor private final class OAuthPresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}

struct SettingsView: View {
    var onEditProfile: (() -> Void)? = nil
    @AppStorage("backendURL", store: AppConnection.preferences) private var savedURL: String?
    @State private var address = ""
    @State private var error: String?
    @State private var confirmingSignOut = false
    @State private var confirmingDisconnectGitHub = false
    @State private var authSession: ASWebAuthenticationSession?
    @State private var anchor = OAuthPresentationAnchor()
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
                        confirmingSignOut = true
                    }.disabled(account.signingOut).frame(minHeight: 44).accessibilityIdentifier("settings.sign-out")
                } else if account.clerk != nil {
                    Button("Sign in or create an account") {
                        dismiss()
                        account.isPresented = true
                    }.frame(minHeight: 44).accessibilityIdentifier("settings.sign-in")
                }
            }

            Section {
                HStack {
                    Label("GitHub", systemImage: "person.badge.key")
                    Spacer()
                    if let gh = account.githubConnection, gh.connected, let login = gh.githubLogin {
                        if let profileURL = gh.safeProfileURL {
                            Link("@\(login)", destination: profileURL)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Folio.accentText)
                                .accessibilityIdentifier("settings.github-login")
                        } else {
                            Text("@\(login)").foregroundStyle(Folio.secondary)
                                .accessibilityIdentifier("settings.github-login")
                        }
                    } else {
                        Text("Not connected").foregroundStyle(Folio.secondary)
                            .accessibilityIdentifier("settings.github-status")
                    }
                }
                if account.signedIn {
                    if account.githubConnection?.connected == true {
                        Button("Disconnect GitHub", role: .destructive) {
                            confirmingDisconnectGitHub = true
                        }
                        .disabled(account.isUpdatingGitHub)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("settings.github-disconnect")
                    } else if account.capabilities?.githubOauthEnabled == true {
                        Button(account.isUpdatingGitHub ? "Connecting GitHub…" : "Connect GitHub (read-only)") {
                            beginGitHubConnect()
                        }
                        .disabled(account.isUpdatingGitHub)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("settings.github-connect")
                    } else {
                        Text("GitHub account linking isn’t enabled on this server yet.")
                            .font(.footnote).foregroundStyle(Folio.secondary)
                            .accessibilityIdentifier("settings.github-unavailable")
                    }
                } else {
                    Text("Sign in to link your GitHub account.")
                        .font(.footnote).foregroundStyle(Folio.secondary)
                }
                if let ghError = account.githubError {
                    Text(ghError).font(.caption).foregroundStyle(Folio.accentText)
                        .accessibilityIdentifier("settings.github-error")
                }
            } header: {
                Text("Connected Accounts")
            } footer: {
                Text("Read-only (read:user) scope only. GitTok never writes to your repositories or modifies stars.")
            }

            if let onEditProfile {
                Section("Personalization") {
                    Button {
                        dismiss()
                        onEditProfile()
                    } label: {
                        Label("Edit developer profile", systemImage: "slider.horizontal.3")
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("settings.edit-profile")
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    scopeRow("Static analysis only", detail: "GitTok inspects public GitHub repositories without running repository code on your device.")
                    scopeRow("Read-only GitHub linking", detail: "Linking GitHub only verifies your username and never modifies repositories, stars, or commits.")
                    scopeRow("Guest vs. Account", detail: "As a guest, your interests and shortlist stay on this device. Signing in syncs your profile and shortlist securely across devices.")
                }
                .padding(.vertical, 4)
            } header: { Text("v1 Scope & Privacy") }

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
        .confirmationDialog("Sign out of GitTok?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) {
                Task {
                    await account.signOut()
                    if !account.signedIn { dismiss() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your cloud profile and shortlist remain safely stored on your account. This device will return to guest browsing.")
        }
        .confirmationDialog("Disconnect GitHub?", isPresented: $confirmingDisconnectGitHub, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                Task { await account.disconnectGitHub() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your GitHub username link will be removed from GitTok.")
        }
    }

    private func scopeRow(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Folio.ink)
            Text(detail).font(.footnote).foregroundStyle(Folio.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func beginGitHubConnect() {
        Task { @MainActor in
            guard let authorizeURL = await account.startGitHubConnect() else { return }
            let session = ASWebAuthenticationSession(url: authorizeURL, callbackURLScheme: "dev.gittok.ios") { callbackURL, authError in
                Task { @MainActor in
                    authSession = nil
                    if let callbackURL {
                        await account.handle(callbackURL)
                    } else if let err = authError as? ASWebAuthenticationSessionError, err.code == .canceledLogin {
                        account.githubError = nil
                    } else if authError != nil {
                        account.githubError = "Couldn’t complete GitHub sign-in."
                    }
                }
            }
            session.presentationContextProvider = anchor
            session.prefersEphemeralWebBrowserSession = false
            authSession = session
            session.start()
        }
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
