import Foundation
@testable import TallyVault

/// In-memory store for unit tests.
final class MemorySecretStore: SecretStore {
    var items: [String: Data] = [:]
    var biometricItems: [String: Data] = [:]
    /// What the next biometric read does.
    var biometricResult: Result<Void, SecretStoreError> = .success(())
    var biometricPrompts = 0

    func read(_ account: String) throws -> Data? { items[account] }
    func write(_ account: String, _ data: Data) throws { items[account] = data }
    func writeBiometric(_ account: String, _ data: Data) throws { biometricItems[account] = data }
    func readBiometric(_ account: String, reason: String) throws -> Data? {
        biometricPrompts += 1
        if case .failure(let error) = biometricResult { throw error }
        return biometricItems[account]
    }
    func delete(_ account: String) throws {
        items[account] = nil
        biometricItems[account] = nil
    }
    func deleteAll() throws {
        items = [:]
        biometricItems = [:]
    }
}

final class FixedDevice: DeviceSecretProvider {
    var value: Data
    var destroyed = false
    init(_ byte: UInt8 = 7) { value = Data(repeating: byte, count: 32) }
    var binding: String { "kc" }
    func secret(binding: String, create: Bool) throws -> Data {
        if destroyed { throw DeviceKeyError.missing }
        return value
    }
    func destroy() { destroyed = true }
}

func makeTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("tvtests-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

extension Data {
    init(hex: String) {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self = data
    }

    func contains(_ needle: Data) -> Bool { range(of: needle) != nil }
}
