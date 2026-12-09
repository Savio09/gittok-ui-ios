import Foundation
import Security

/// One-way witness outside the intent directory, shared across accounts and backend selections.
/// Keychain survives deletion of application files (including reinstall). Missing established history
/// must be recovered explicitly; neither an auth change nor a storage failure grants first-use authority.
enum WalkthroughInstallation {
    static func claimFirstUse() throws -> Bool {
        guard let bundle = Bundle.main.bundleIdentifier else { throw WalkthroughOwner.Failure.unavailable }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: bundle + ".walkthrough-installation-v1",
            kSecAttrAccount as String: "intent-store-established",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: Data("claimed-v1".utf8)
        ]
        switch SecItemAdd(query as CFDictionary, nil) {
        case errSecSuccess: return true
        case errSecDuplicateItem: return false
        default: throw WalkthroughOwner.Failure.unavailable
        }
    }
}
