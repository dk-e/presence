import Foundation
import Security

/// Reads the secret from the login Keychain, for people who'd rather not keep
/// it in a plain file. Store it once with:
///
///     security add-generic-password -s presence -a secret -w
///
/// macOS will ask whether Presence may read it — choose Always Allow. An
/// ad-hoc signed build changes identity on every rebuild, so expect the prompt
/// again after rebuilding.
enum Keychain {
    static let service = "presence"
    static let account = "secret"

    static func secret() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let secret = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !secret.isEmpty
        else { return nil }
        return secret
    }
}
