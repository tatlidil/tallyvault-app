import Foundation
import CryptoKit
import CommonCrypto
import Security

enum VaultCryptoError: Error, Equatable {
    case randomFailed
    case kdfFailed
    case authenticationFailed
    case corrupt
    case io
}

/// Small wrappers around CryptoKit / CommonCrypto. Everything here uses only
/// the encryption that ships with iOS (no custom algorithms).
enum Crypto {
    static let keyLength = 32

    static func random(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else { throw VaultCryptoError.randomFailed }
        return data
    }

    /// Uniformly random decimal digits (rejection sampling, no modulo bias).
    static func randomDigits(_ count: Int) throws -> String {
        var out = ""
        while out.count < count {
            for byte in try random(count * 2) where byte < 250 {
                out.append(Character(String(byte % 10)))
                if out.count == count { break }
            }
        }
        return out
    }

    /// Passcodes are normalised so the same characters typed on different
    /// keyboards always derive the same key.
    static func normalized(_ secret: String) -> Data {
        Data(secret.precomposedStringWithCanonicalMapping.utf8)
    }

    static func pbkdf2(_ password: Data, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        guard !password.isEmpty, !salt.isEmpty, rounds > 0 else { throw VaultCryptoError.kdfFailed }
        var derived = Data(count: keyLength)
        let status = derived.withUnsafeMutableBytes { out in
            password.withUnsafeBytes { pw in
                salt.withUnsafeBytes { s in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pw.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                        s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
                        out.baseAddress?.assumingMemoryBound(to: UInt8.self), keyLength)
                }
            }
        }
        guard status == kCCSuccess else { throw VaultCryptoError.kdfFailed }
        return SymmetricKey(data: derived)
    }

    static func hkdf(_ ikm: SymmetricKey, salt: Data, info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data(info.utf8), outputByteCount: keyLength)
    }

    static func seal(_ plaintext: Data, key: SymmetricKey, aad: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        guard let combined = box.combined else { throw VaultCryptoError.corrupt }
        return combined
    }

    static func open(_ combined: Data, key: SymmetricKey, aad: Data) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: key, authenticating: aad)
        } catch {
            throw VaultCryptoError.authenticationFailed
        }
    }

    static func sha256(_ parts: Data...) -> Data {
        var hasher = SHA256()
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }

    /// Comparison that does not stop at the first differing byte.
    static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[a.startIndex + i] ^ b[b.startIndex + i] }
        return diff == 0
    }
}

extension SymmetricKey {
    var rawData: Data { withUnsafeBytes { Data($0) } }
}
