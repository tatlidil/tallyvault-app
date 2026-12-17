import Foundation
import LocalAuthentication
import Security

enum SecretStoreError: Error, Equatable {
    case unexpected(OSStatus)
    case biometricCancelled
    case biometricFailed
    case biometricUnavailable
}

/// Where the vault keeps its small secrets. All items are "this device only":
/// they never sync to iCloud Keychain and never move to another phone through
/// a backup.
protocol SecretStore: AnyObject {
    func read(_ account: String) throws -> Data?
    func write(_ account: String, _ data: Data) throws
    /// Item that can only be read after Face ID / Touch ID with the biometric
    /// set that exists right now. Enrolling a new face invalidates it.
    func writeBiometric(_ account: String, _ data: Data) throws
    /// Shows the biometric prompt. Blocks: call off the main thread.
    func readBiometric(_ account: String, reason: String) throws -> Data?
    func delete(_ account: String) throws
    func deleteAll() throws
}

final class KeychainStore: SecretStore {
    let service: String

    init(service: String = "com.tatlidil.tallyvault") {
        self.service = service
    }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    func read(_ account: String) throws -> Data? {
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound, errSecInteractionNotAllowed: return nil
        default: throw SecretStoreError.unexpected(status)
        }
    }

    func write(_ account: String, _ data: Data) throws {
        try? delete(account)
        var query = base(account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw SecretStoreError.unexpected(status) }
    }

    func writeBiometric(_ account: String, _ data: Data) throws {
        try? delete(account)
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, &error) else {
            throw SecretStoreError.biometricUnavailable
        }
        var query = base(account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessControl as String] = access
        let status = SecItemAdd(query as CFDictionary, nil)
        switch status {
        case errSecSuccess: return
        case errSecAuthFailed, errSecNotAvailable, errSecDecode: throw SecretStoreError.biometricUnavailable
        default: throw SecretStoreError.unexpected(status)
        }
    }

    func readBiometric(_ account: String, reason: String) throws -> Data? {
        let context = LAContext()
        context.localizedReason = reason
        context.localizedFallbackTitle = ""
        var query = base(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationContext as String] = context
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        case errSecUserCanceled: throw SecretStoreError.biometricCancelled
        case errSecAuthFailed: throw SecretStoreError.biometricFailed
        default: throw SecretStoreError.unexpected(status)
        }
    }

    func delete(_ account: String) throws {
        let status = SecItemDelete(base(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.unexpected(status)
        }
    }

    func deleteAll() throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.unexpected(status)
        }
    }
}
