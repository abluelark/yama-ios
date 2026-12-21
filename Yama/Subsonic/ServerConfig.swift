import Foundation

/// Where and as whom to connect. The password stays in the Keychain; see `CredentialStore`.
nonisolated struct ServerConfig: Hashable, Sendable {
    let baseURL: URL
    let username: String
    let password: String

    /// Accepts what people type: a bare host, a host and port, or a full URL with a trailing slash.
    /// Without a scheme, plain HTTP is assumed because self-hosted servers usually start there.
    static func normalizedURL(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix("/rest") { text.removeLast("/rest".count) }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host() != nil else { return nil }
        return url
    }
}
