import Foundation
import CryptoKit
import Security

/// A secret that exists only on this iPhone. It is mixed into every key the
/// vault derives, so a copy of the vault files is useless on any other
/// device: guessing a PIN offline would also need this secret, which never
/// leaves the phone.
protocol DeviceSecretProvider: AnyObject {
    /// "se" when the Secure Enclave is used, "kc" for the keychain fallback.
    var binding: String { get }
    func secret(binding: String, create: Bool) throws -> Data
    func destroy()
}

enum DeviceKeyError: Error {
    case missing
}

final class DeviceKey: DeviceSecretProvider {
    private let store: SecretStore
    private let seKey = "device.se.key"
    private let sePeer = "device.se.peer"
    private let pepper = "device.pepper"

    init(store: SecretStore) {
        self.store = store
    }

    var binding: String { SecureEnclave.isAvailable ? "se" : "kc" }

    func secret(binding: String, create: Bool) throws -> Data {
        if binding == "se" {
            return try enclaveSecret(create: create)
        }
        if let existing = try store.read(pepper) { return existing }
        guard create else { throw DeviceKeyError.missing }
        let fresh = try Crypto.random(32)
        try store.write(pepper, fresh)
        return fresh
    }

    /// ECDH between a Secure Enclave private key (which can never be exported)
    /// and a fixed public key. Only this phone's Secure Enclave can produce
    /// the result.
    private func enclaveSecret(create: Bool) throws -> Data {
        let privateKey: SecureEnclave.P256.KeyAgreement.PrivateKey
        let peer: P256.KeyAgreement.PublicKey
        if let blob = try store.read(seKey), let peerRaw = try store.read(sePeer) {
            privateKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob)
            peer = try P256.KeyAgreement.PublicKey(rawRepresentation: peerRaw)
        } else {
            guard create else { throw DeviceKeyError.missing }
            var error: Unmanaged<CFError>?
            guard let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, &error) else {
                throw DeviceKeyError.missing
            }
            privateKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
            peer = P256.KeyAgreement.PrivateKey().publicKey
            try store.write(seKey, privateKey.dataRepresentation)
            try store.write(sePeer, peer.rawRepresentation)
        }
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("tallyvault.device.v1".utf8),
                                              sharedInfo: Data(), outputByteCount: 32).rawData
    }

    func destroy() {
        try? store.delete(seKey)
        try? store.delete(sePeer)
        try? store.delete(pepper)
    }
}
