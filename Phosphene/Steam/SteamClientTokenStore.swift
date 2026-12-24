import Foundation

/// Keeps the QR sign-in between launches. Injected so tests never touch the keychain.
nonisolated protocol SteamClientTokenStoring: Sendable {
    func load() async -> SteamRefreshToken?
    func save(_ token: SteamRefreshToken) throws
    func remove() throws
}

nonisolated struct KeychainSteamClientTokenStore: SteamClientTokenStoring {
    static let service = "app.driftwall.steam-client"
    static let account = "refresh-token"

    private struct Saved: Codable {
        var accountName: String
        var token: String
    }

    private let item: KeychainGenericPassword

    init(calls: any KeychainItemCalls = SystemKeychain()) {
        item = KeychainGenericPassword(
            service: Self.service,
            account: Self.account,
            label: "DriftWall Steam sign-in (QR code)",
            calls: calls,
        )
    }

    func load() -> SteamRefreshToken? {
        let data: Data?
        do {
            data = try item.read()
        } catch {
            SteamLog.warn("Steam QR sign-in could not be read from the keychain (\(error))")
            return nil
        }
        guard let data, let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        do {
            return try SteamRefreshToken(saved.token, accountName: saved.accountName)
        } catch {
            SteamLog.warn("The saved Steam QR sign-in is unusable and is ignored (\(error.localizedDescription))")
            return nil
        }
    }

    func save(_ token: SteamRefreshToken) throws {
        let data = try JSONEncoder().encode(Saved(accountName: token.accountName, token: token.value))
        do {
            try item.write(data)
        } catch {
            SteamLog.warn("Steam QR sign-in could not be saved in the keychain (\(error))")
            throw error
        }
    }

    func remove() throws {
        try item.remove()
    }
}
