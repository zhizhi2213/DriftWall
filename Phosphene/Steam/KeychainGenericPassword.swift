import Foundation
import Security

/// The keychain calls `KeychainGenericPassword` makes. Injected so tests never touch the keychain.
nonisolated protocol KeychainItemCalls: Sendable {
    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, item: CFTypeRef?)
    func update(_ query: [String: Any], with attributes: [String: Any]) -> OSStatus
    func add(_ attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

/// The Security framework's calls, on the user's login keychain.
nonisolated struct SystemKeychain: KeychainItemCalls {
    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, item: CFTypeRef?) {
        var item: CFTypeRef?
        let status = unsafe SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item)
    }

    func update(_ query: [String: Any], with attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }
}

nonisolated struct KeychainFailure: Error, Equatable, CustomStringConvertible {
    let status: OSStatus
    var description: String { "\(status)" }
}

nonisolated struct KeychainRemovalFailed: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

/// One generic password in the user's login keychain, found by service and account.
nonisolated struct KeychainGenericPassword: Sendable {
    let service: String
    let account: String
    let label: String
    private let calls: any KeychainItemCalls

    init(service: String, account: String, label: String, calls: any KeychainItemCalls = SystemKeychain()) {
        self.service = service
        self.account = account
        self.label = label
        self.calls = calls
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let answer = calls.copyMatching(request)
        switch answer.status {
        case errSecSuccess: return answer.item as? Data
        case errSecItemNotFound: return nil
        default: throw KeychainFailure(status: answer.status)
        }
    }

    func write(_ data: Data) throws {
        var status = calls.update(query, with: [kSecValueData as String: data])
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = label
            status = calls.add(item)
        }
        guard status == errSecSuccess else { throw KeychainFailure(status: status) }
    }

    func remove() throws {
        let deleted = calls.delete(query)
        guard deleted != errSecSuccess, deleted != errSecItemNotFound else { return }
        let emptied = calls.update(query, with: [kSecValueData as String: Data()])
        guard emptied != errSecSuccess, emptied != errSecItemNotFound else {
            SteamLog.info("\(label) could not be deleted from the keychain (\(deleted)); it was emptied instead")
            return
        }
        SteamLog.warn("\(label) could not be removed from the keychain (\(deleted), then \(emptied))")
        throw KeychainRemovalFailed(reason: SecCopyErrorMessageString(emptied, nil) as String? ?? "\(emptied)")
    }
}
