import SwiftUI
import ClerkKit
import ClerkKitUI

struct AccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AccountSession.self) private var account
    var body: some View {
        if account.signedIn && account.requiresControlledAccountSurface {
            NavigationStack {
                VStack(alignment: .leading, spacing: 18) {
                    Text(account.displayName).font(Folio.serif(25))
                    Text("Your profile and shortlist are scoped to this account.")
                        .font(.footnote).foregroundStyle(Folio.secondary)
                    Button(account.signingOut ? "Signing out…" : "Sign out") { Task { await account.signOut() } }
                        .disabled(account.signingOut).buttonStyle(FolioButtonStyle())
                        .accessibilityIdentifier("account.controlled-sign-out")
                    if let error = account.error {
                        Text(error).font(.caption).foregroundStyle(Folio.accentText).accessibilityIdentifier("account.controlled-error")
                    }
                    Spacer()
                }.padding(20).background(Folio.paper).navigationTitle("Your account")
                    .toolbar { ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { account.isPresented = false; dismiss() }.accessibilityIdentifier("account.controlled-done")
                    } }
            }
        } else if let clerk = account.clerk {
            Group {
                if account.signedIn { UserProfileView() }
                else { AuthView() }
            }.environment(clerk).tint(Folio.accentText)
        } else {
            NavigationStack {
                ContentUnavailableView("Sign-in is unavailable", systemImage: "person.crop.circle.badge.exclamationmark", description: Text("You can keep exploring public projects as a guest. Account sign-in will be available when this build is connected."))
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { account.isPresented = false; dismiss() } } }
            }
        }
    }
}

/// Reusable sign-in prompt presented when a guest taps a gated capability.
struct SignInGateSheet: View {
    let title: String
    let reason: String
    @Environment(\.dismiss) private var dismiss
    @Environment(AccountSession.self) private var account
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text(title).font(Folio.serif(28)).fixedSize(horizontal: false, vertical: true)
                Text(reason).font(.body).foregroundStyle(Folio.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Sign in or create an account") {
                    dismiss()
                    account.isPresented = true
                }
                .buttonStyle(FolioButtonStyle())
                .accessibilityIdentifier("gate.sign-in")
                Button("Continue as guest") { dismiss() }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Folio.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("gate.continue-guest")
                Spacer()
            }
            .padding(24)
            .background(Folio.paper)
            .foregroundStyle(Folio.ink)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

struct AccountSummary: View {
    @Environment(AccountSession.self) private var account
    @State private var confirmingSignOut = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label(account.signedIn ? account.displayName : "Guest", systemImage: "person.crop.circle")
                    .font(.headline).foregroundStyle(Folio.ink)
                Spacer(minLength: 4)
                verificationBadge
            }
            if account.signedIn {
                Text(signedInSubtitle)
                    .font(.footnote).foregroundStyle(Folio.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(account.requiresControlledAccountSurface ? "Your account" : "Manage account") { account.isPresented = true }
                    .buttonStyle(FolioButtonStyle()).accessibilityIdentifier("account.sign-in")
            } else if account.clerk != nil {
                Text("Your shortlist is saved on this device. Sign in to sync across devices and unlock personalized features.")
                    .font(.footnote).foregroundStyle(Folio.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Sign in or create an account") { account.isPresented = true }
                    .buttonStyle(FolioButtonStyle()).accessibilityIdentifier("account.sign-in")
            } else {
                Text("Browsing as a guest. You can explore and save public projects on this device.")
                    .font(.footnote).foregroundStyle(Folio.secondary).accessibilityIdentifier("account.guest")
            }
            if case .failed = account.verificationState {
                Button("Retry verification") { account.retryBackendVerification() }
                    .font(.footnote.weight(.medium)).foregroundStyle(Folio.accentText)
                    .frame(minHeight: 44).accessibilityIdentifier("account.retry-verification")
            }
            if account.signedIn {
                Button(account.signingOut ? "Signing out…" : "Sign out") { confirmingSignOut = true }
                    .disabled(account.signingOut).font(.footnote).frame(minHeight: 44).accessibilityIdentifier("account.sign-out")
            }
            if let error = account.error { Text(error).font(.caption).foregroundStyle(Folio.accentText).accessibilityIdentifier("account.error") }
        }.padding(18).background(Folio.surface, in: RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).stroke(Folio.rule))
        .confirmationDialog("Sign out of GitTok?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await account.signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your cloud profile and shortlist remain safely stored on your account. This device will return to guest browsing.")
        }
    }

    @ViewBuilder private var verificationBadge: some View {
        switch account.verificationState {
        case .guest:
            EmptyView()
        case .verifying:
            ProgressView().controlSize(.mini).accessibilityLabel("Verifying session")
        case .verified:
            Label("Verified", systemImage: "checkmark.seal.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Folio.olive)
                .accessibilityIdentifier("account.verified")
        case .failed:
            Label("Offline", systemImage: "exclamationmark.triangle")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Folio.accentText)
                .accessibilityIdentifier("account.verification-failed")
        }
    }

    private var signedInSubtitle: String {
        switch account.verificationState {
        case .verified:
            return "Signed in and connected to GitTok."
        case .verifying:
            return "Verifying your session with GitTok…"
        case .failed(let message):
            return message
        case .guest:
            return "Your projects and interests are private to this profile."
        }
    }
}
