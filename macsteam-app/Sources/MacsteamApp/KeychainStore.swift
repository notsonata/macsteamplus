import Foundation
import Security

/// One generic-password item in the user's login keychain.
///
/// macSteam+ is ad-hoc signed (`make_app.sh` runs `codesign -fs -`) and has no team ID or
/// keychain-access-groups entitlement, so it can't use the data-protection keychain. Items go in the
/// file-based login keychain, whose access list trusts the app that created the item by its code
/// signature. An ad-hoc signature changes with every build, so after an update macOS may ask once
/// whether macSteam+ may use the item ("Always Allow" stops the prompt until the next update). If the
/// user denies, reads throw `KeychainStore.Failure.accessDenied` and callers treat it as "no saved data".
struct KeychainStore: Sendable {
    let service: String
    let account: String

    enum Failure: Error, Equatable {
        /// The user denied access, or the keychain is locked and can't prompt.
        case accessDenied
        case unexpectedStatus(OSStatus)
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    /// The stored bytes, or nil when there's no item.
    func read() throws -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw Self.failure(for: status)
        }
    }

    func write(_ data: Data) throws {
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = service
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Self.failure(for: status) }
    }

    func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Self.failure(for: status)
        }
    }

    private static func failure(for status: OSStatus) -> Failure {
        switch status {
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed, errSecNoAccessForItem:
            .accessDenied
        default:
            .unexpectedStatus(status)
        }
    }
}
