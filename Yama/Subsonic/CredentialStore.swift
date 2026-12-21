import Foundation
import Security

/// Keeps the server address and username in UserDefaults and the password in the Keychain.
/// The Keychain item is readable after first unlock so CarPlay works while the phone is locked.
enum CredentialStore {
    private static let urlKey = "server.url"
    private static let userKey = "server.username"
    private static let service = "com.abluelark.yama.subsonic"

    static func load() -> ServerConfig? {
        let defaults = UserDefaults.standard
        guard let urlString = defaults.string(forKey: urlKey), let url = URL(string: urlString),
              let username = defaults.string(forKey: userKey), let password = readPassword(account: username)
        else { return nil }
        return ServerConfig(baseURL: url, username: username, password: password)
    }

    static func save(_ config: ServerConfig) throws {
        if let previous = UserDefaults.standard.string(forKey: userKey) { deletePassword(account: previous) }
        try writePassword(config.password, account: config.username)
        UserDefaults.standard.set(config.baseURL.absoluteString, forKey: urlKey)
        UserDefaults.standard.set(config.username, forKey: userKey)
    }

    static func clear() {
        if let username = UserDefaults.standard.string(forKey: userKey) { deletePassword(account: username) }
        UserDefaults.standard.removeObject(forKey: urlKey)
        UserDefaults.standard.removeObject(forKey: userKey)
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private static func readPassword(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func writePassword(_ password: String, account: String) throws {
        deletePassword(account: account)
        var query = baseQuery(account: account)
        query[kSecValueData as String] = Data(password.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SubsonicClientError(message: "The password could not be saved to the Keychain (\(status)).")
        }
    }

    private static func deletePassword(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }
}
