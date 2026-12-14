import Foundation

/// Where the gateway lives and how to authenticate to it.
/// The URL is kept in UserDefaults; the token only in the Keychain.
struct DAXServerConfig: Equatable {
    var baseURL: URL
    var token: String

    private static let urlKey = "dax.server.baseURL"
    private static let tokenKey = "dax.server.token"

    static func load() -> DAXServerConfig? {
        guard let raw = UserDefaults.standard.string(forKey: urlKey),
              let url = URL(string: raw),
              let token = KeychainStore.get(tokenKey), !token.isEmpty else { return nil }
        return DAXServerConfig(baseURL: url, token: token)
    }

    func save() {
        UserDefaults.standard.set(baseURL.absoluteString, forKey: Self.urlKey)
        KeychainStore.set(token, for: Self.tokenKey)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: urlKey)
        KeychainStore.delete(tokenKey)
    }

    /// Accepts "dax.tailnet.ts.net", "100.64.0.5:8088" or a full URL.
    static func normalizedURL(from input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.host != nil else { return nil }
        return url
    }
}
