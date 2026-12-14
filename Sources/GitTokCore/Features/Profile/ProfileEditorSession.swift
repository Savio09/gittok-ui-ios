import Foundation

/// One editor presentation owns only the preferences instance it opened.
@MainActor public final class ProfileEditorSession: Identifiable {
    public let id = UUID()
    public let preferences: DiscoveryPreferences
    private var dismissed = false
    public init(preferences: DiscoveryPreferences) { self.preferences = preferences }
    public func dismiss(currentSessionID: UUID?) {
        guard !dismissed else { return }
        dismissed = true
        // A late disappearing view must not discard a newer editor's draft.
        guard currentSessionID == nil || currentSessionID == id else { return }
        preferences.discardOnboardingDraft()
    }
}
