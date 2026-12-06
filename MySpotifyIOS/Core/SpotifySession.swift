import Foundation
import Observation
import Security
import WebKit

@MainActor
@Observable
final class SpotifySession {
    private(set) var accessToken = ""
    private(set) var clientToken = ""
    private(set) var expiresAt = Date.distantPast
    private(set) var isAnonymous = true
    var isLoginPresented = false
    var lastError: String?
    private var isClearingWebsiteData = false

    var isSignedIn: Bool {
        !accessToken.isEmpty && !isAnonymous && expiresAt > Date()
    }

    var hasIdentity: Bool {
        !accessToken.isEmpty && expiresAt > Date()
    }

    init() {
        restore()
    }

    func update(from payload: [String: Any]) {
        guard !isClearingWebsiteData else { return }
        let tokenPayload = payload["token"] as? [String: Any]
        let token = tokenPayload?["accessToken"] as? String
            ?? payload["bearer"] as? String
            ?? ""
        guard !token.isEmpty else { return }
        let nextClientToken = payload["clientToken"] as? String ?? clientToken
        if token == accessToken, nextClientToken == clientToken, expiresAt > Date() { return }

        accessToken = token
        clientToken = nextClientToken
        isAnonymous = tokenPayload?["isAnonymous"] as? Bool ?? true
        if let milliseconds = tokenPayload?["accessTokenExpirationTimestampMs"] as? Double {
            expiresAt = Date(timeIntervalSince1970: milliseconds / 1_000)
        } else if let milliseconds = tokenPayload?["accessTokenExpirationTimestampMs"] as? Int64 {
            expiresAt = Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1_000)
        } else {
            expiresAt = Date().addingTimeInterval(45 * 60)
        }
        persist()
        if isSignedIn { isLoginPresented = false }
    }

    func requireLogin() {
        isLoginPresented = true
    }

    func signOut(webView: WKWebView?) async {
        isClearingWebsiteData = true
        defer { isClearingWebsiteData = false }
        accessToken = ""
        clientToken = ""
        expiresAt = .distantPast
        isAnonymous = true
        lastError = nil
        KeychainStore.delete("spotify.identity")

        let store = webView?.configuration.websiteDataStore ?? .default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        let spotifyRecords = records.filter {
            $0.displayName.contains("spotify.com") || $0.displayName.contains("spotifycdn.com")
        }
        await store.removeData(ofTypes: types, for: spotifyRecords)
    }

    private func persist() {
        let snapshot = Snapshot(
            accessToken: accessToken,
            clientToken: clientToken,
            expiresAt: expiresAt,
            isAnonymous: isAnonymous
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        KeychainStore.set(data, for: "spotify.identity")
    }

    private func restore() {
        guard
            let data = KeychainStore.get("spotify.identity"),
            let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
            snapshot.expiresAt > Date()
        else { return }
        accessToken = snapshot.accessToken
        clientToken = snapshot.clientToken
        expiresAt = snapshot.expiresAt
        isAnonymous = snapshot.isAnonymous
    }

    private struct Snapshot: Codable {
        let accessToken: String
        let clientToken: String
        let expiresAt: Date
        let isAnonymous: Bool
    }
}

enum KeychainStore {
    private static let service = "dev.margbug.myspotify.ios"

    static func set(_ data: Data, for account: String) {
        delete(account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func get(_ account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

