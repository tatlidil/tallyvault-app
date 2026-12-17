import Foundation
import CryptoKit

enum PasscodeKind: String, Codable {
    case pin
    case password
}

enum UnlockMode: String, Codable, CaseIterable {
    /// PIN / password only.
    case passcode
    /// Face ID, with the passcode as a fallback.
    case biometricOrPasscode
    /// Face ID and the passcode, both required.
    case biometricAndPasscode

    var needsBiometrics: Bool { self != .passcode }
}

enum KeyVaultError: Error, Equatable {
    case notSetUp
    case wrongPasscode
    case wrongRecoveryKey
    case lockedOut(TimeInterval)
    case biometricsChanged
    case biometricCancelled
    case invalidInput
}

/// Plain-text vault header. It only holds salts and *wrapped* (encrypted)
/// copies of the master key; nothing in it reveals the files or the passcode.
struct VaultHeader: Codable, Equatable {
    var version = 1
    var binding: String
    var rounds: UInt32
    var passKind: PasscodeKind
    var pinLength: Int
    var passSalt: Data
    var mode: UnlockMode
    /// Master key sealed with the passcode key (modes passcode / biometricOrPasscode).
    var wrapPass: Data?
    /// Master key sealed with passcode + biometric secret (mode biometricAndPasscode).
    var wrapBoth: Data?
    var recoverySalt: Data
    var wrapRecovery: Data
    var triggerSalt: Data
    var triggerHash: Data
    /// Set at setup until the user confirms they saved the recovery key. If
    /// the app is killed before that, a new key is shown at the next unlock.
    var recoveryPending: Bool?
}

struct ThrottleState: Codable, Equatable {
    var failures = 0
    var lockedUntil: Date?
    /// The same pause on the monotonic clock, so moving the date forward in
    /// Settings doesn't end it. Only valid within the same boot session.
    var lockedUntilUptime: TimeInterval?
    var bootSession: String?
}

/// Monotonic time since boot plus an id for the current boot.
struct DeviceClock {
    var now: () -> Date = Date.init
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var bootSession: () -> String = DeviceClock.currentBootSession

    static func currentBootSession() -> String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }
}

/// What an unlocked vault keeps in memory until it locks again.
struct UnlockedKeys {
    let master: SymmetricKey
    /// Only in mode biometricAndPasscode: the secret released by Face ID,
    /// needed to re-wrap the master key when settings change.
    var biometricSecret: Data?
}

/// Owns the vault header and every key derivation.
///
/// Master key (random, 256 bit) encrypts the files. It is stored only in
/// wrapped form:
/// - with the passcode key: HKDF(PBKDF2(passcode), deviceSecret)
/// - with the recovery key: HKDF(PBKDF2(24-digit recovery key), deviceSecret)
/// - for Face ID: in a keychain item that only opens after Face ID
///   (or, in "both" mode, Face ID releases a second secret that is combined
///   with the passcode, so neither one alone opens the vault).
final class KeyVault: @unchecked Sendable {
    static let defaultRounds: UInt32 = 600_000
    static let pinLength = 6
    static let minPasswordLength = 6
    static let triggerLengths = 4...9
    static let recoveryKeyLength = 24

    private enum Account {
        static let biometricMaster = "bio.master"
        static let biometricSecret = "bio.secret"
        static let throttle = "throttle"
    }

    let directory: URL
    private let store: SecretStore
    private let device: DeviceSecretProvider
    private let rounds: UInt32
    private let lock = NSRecursiveLock()
    var clock = DeviceClock()
    private var loadedHeader: VaultHeader?
    /// Read lazily: the file can be unreadable for a moment (e.g. the app was
    /// pre-warmed before the first unlock after a reboot). A missing or
    /// unreadable header never causes anything to be deleted.
    private(set) var header: VaultHeader? {
        get {
            if loadedHeader == nil, let data = try? Data(contentsOf: headerURL) {
                loadedHeader = try? JSONDecoder().decode(VaultHeader.self, from: data)
            }
            return loadedHeader
        }
        set { loadedHeader = newValue }
    }

    var headerURL: URL { directory.appendingPathComponent("header.json") }
    var isSetUp: Bool { lock.withLock { header != nil } }
    /// A vault exists on disk (even if its header can't be read right now).
    var hasVaultOnDisk: Bool { FileManager.default.fileExists(atPath: headerURL.path) }
    var recoveryPending: Bool { lock.withLock { header?.recoveryPending == true } }
    var mode: UnlockMode? { lock.withLock { header?.mode } }
    var passKind: PasscodeKind? { lock.withLock { header?.passKind } }

    init(directory: URL, store: SecretStore, device: DeviceSecretProvider, rounds: UInt32 = KeyVault.defaultRounds) {
        self.directory = directory
        self.store = store
        self.device = device
        self.rounds = rounds
        if !FileManager.default.fileExists(atPath: directory.appendingPathComponent("header.json").path) {
            // Keychain items survive deleting the app. With no vault on disk,
            // anything left over belongs to an old install: remove it.
            try? store.deleteAll()
        }
    }

    // MARK: Validation

    static func isValidTrigger(_ code: String) -> Bool {
        triggerLengths.contains(code.count) && code.allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func isValidPasscode(_ passcode: String, kind: PasscodeKind) -> Bool {
        switch kind {
        case .pin: return passcode.count == pinLength && passcode.allSatisfy { $0.isASCII && $0.isNumber }
        case .password: return passcode.count >= minPasswordLength && passcode.count <= 128
        }
    }

    static func isRecoveryKeyShape(_ digits: String) -> Bool {
        digits.count == recoveryKeyLength && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    static func formatRecoveryKey(_ digits: String) -> String {
        stride(from: 0, to: digits.count, by: 4).map { i -> String in
            let start = digits.index(digits.startIndex, offsetBy: i)
            let end = digits.index(start, offsetBy: min(4, digits.count - i))
            return String(digits[start..<end])
        }.joined(separator: " ")
    }

    // MARK: Setup

    /// Creates a new vault. Returns the master key and the recovery key the
    /// user must write down (it is never stored in readable form).
    func setUp(trigger: String, passcode: String, kind: PasscodeKind) throws -> (UnlockedKeys, String) {
        guard Self.isValidTrigger(trigger), Self.isValidPasscode(passcode, kind: kind) else {
            throw KeyVaultError.invalidInput
        }
        guard kind == .password || passcode != trigger else { throw KeyVaultError.invalidInput }
        guard !hasVaultOnDisk else { throw KeyVaultError.invalidInput }
        return try lock.withLock {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            try? store.deleteAll()
            let binding = device.binding
            let deviceSecret = try device.secret(binding: binding, create: true)
            let master = SymmetricKey(size: .bits256)
            let passSalt = try Crypto.random(32)
            let passKey = try passcodeKey(passcode, salt: passSalt, deviceSecret: deviceSecret)
            let recovery = try Crypto.randomDigits(Self.recoveryKeyLength)
            let recoverySalt = try Crypto.random(32)
            let triggerSalt = try Crypto.random(32)
            let new = VaultHeader(
                binding: binding, rounds: rounds, passKind: kind,
                pinLength: kind == .pin ? passcode.count : 0, passSalt: passSalt, mode: .passcode,
                wrapPass: try Crypto.seal(master.rawData, key: passKey, aad: aad("pass")),
                wrapBoth: nil, recoverySalt: recoverySalt,
                wrapRecovery: try Crypto.seal(master.rawData,
                                              key: recoveryKey(recovery, salt: recoverySalt, deviceSecret: deviceSecret),
                                              aad: aad("recovery")),
                triggerSalt: triggerSalt, triggerHash: triggerHash(trigger, salt: triggerSalt),
                recoveryPending: true)
            try save(new)
            return (UnlockedKeys(master: master, biometricSecret: nil), recovery)
        }
    }

    // MARK: Trigger

    func matchesTrigger(_ code: String) -> Bool {
        guard let header = lock.withLock({ header }), Self.isValidTrigger(code) else { return false }
        return Crypto.constantTimeEqual(triggerHash(code, salt: header.triggerSalt), header.triggerHash)
    }

    func changeTrigger(_ code: String) throws {
        guard Self.isValidTrigger(code) else { throw KeyVaultError.invalidInput }
        try lock.withLock {
            guard var header else { throw KeyVaultError.notSetUp }
            header.triggerSalt = try Crypto.random(32)
            header.triggerHash = triggerHash(code, salt: header.triggerSalt)
            try save(header)
        }
    }

    // MARK: Unlock

    /// Passcode unlock for modes passcode / biometricOrPasscode, or the second
    /// step of biometricAndPasscode (pass the secret Face ID released).
    func unlock(passcode: String, biometricSecret: Data? = nil, now: Date? = nil) throws -> UnlockedKeys {
        let now = now ?? clock.now()
        return try lock.withLock {
            guard let header else { throw KeyVaultError.notSetUp }
            try checkThrottle(now: now)
            do {
                let master = try openMaster(header: header, passcode: passcode, biometricSecret: biometricSecret)
                resetThrottle()
                return UnlockedKeys(master: master,
                                    biometricSecret: header.mode == .biometricAndPasscode ? biometricSecret : nil)
            } catch KeyVaultError.wrongPasscode, VaultCryptoError.authenticationFailed {
                registerFailure(now: now)
                throw KeyVaultError.wrongPasscode
            }
        }
    }

    /// Face ID step. In biometricOrPasscode mode this returns the master key
    /// directly; in biometricAndPasscode it returns the secret to combine with
    /// the passcode. Blocks while the system prompt is up: call off main.
    func biometricRelease(reason: String) throws -> Data {
        guard let mode = mode, mode.needsBiometrics else { throw KeyVaultError.notSetUp }
        let account = mode == .biometricOrPasscode ? Account.biometricMaster : Account.biometricSecret
        do {
            guard let data = try store.readBiometric(account, reason: reason) else {
                throw KeyVaultError.biometricsChanged
            }
            return data
        } catch SecretStoreError.biometricCancelled {
            throw KeyVaultError.biometricCancelled
        } catch SecretStoreError.biometricFailed {
            throw KeyVaultError.biometricCancelled
        }
    }

    /// Turns what Face ID released in biometricOrPasscode mode into keys.
    func keys(fromBiometricRelease raw: Data) throws -> UnlockedKeys {
        guard mode == .biometricOrPasscode else { throw KeyVaultError.notSetUp }
        guard raw.count == Crypto.keyLength else { throw KeyVaultError.biometricsChanged }
        lock.withLock { resetThrottle() }
        return UnlockedKeys(master: SymmetricKey(data: raw), biometricSecret: nil)
    }

    func unlock(recoveryKey digits: String, now: Date? = nil) throws -> UnlockedKeys {
        let now = now ?? clock.now()
        return try lock.withLock {
            guard let header else { throw KeyVaultError.notSetUp }
            try checkThrottle(now: now)
            guard Self.isRecoveryKeyShape(digits) else {
                registerFailure(now: now)
                throw KeyVaultError.wrongRecoveryKey
            }
            let deviceSecret = try device.secret(binding: header.binding, create: false)
            let key = try recoveryKey(digits, salt: header.recoverySalt, deviceSecret: deviceSecret)
            do {
                let raw = try Crypto.open(header.wrapRecovery, key: key, aad: aad("recovery"))
                resetThrottle()
                return UnlockedKeys(master: SymmetricKey(data: raw), biometricSecret: nil)
            } catch {
                registerFailure(now: now)
                throw KeyVaultError.wrongRecoveryKey
            }
        }
    }

    /// Checks the passcode of an already unlocked vault (before sensitive
    /// changes). Counts towards the attempt limit like any other try.
    func verify(passcode: String, keys: UnlockedKeys, now: Date? = nil) throws {
        let opened = try unlock(passcode: passcode, biometricSecret: keys.biometricSecret, now: now)
        guard opened.master.rawData == keys.master.rawData else { throw KeyVaultError.wrongPasscode }
    }

    // MARK: Changes (vault must be unlocked; caller verified the passcode)

    /// Re-wraps the master key for a new passcode, keeping the unlock mode.
    /// Returns the keys to keep in memory (the biometric secret can change).
    func changePasscode(to passcode: String, kind: PasscodeKind, keys: UnlockedKeys) throws -> UnlockedKeys {
        guard Self.isValidPasscode(passcode, kind: kind) else { throw KeyVaultError.invalidInput }
        return try lock.withLock {
            guard var header else { throw KeyVaultError.notSetUp }
            header.passKind = kind
            header.pinLength = kind == .pin ? passcode.count : 0
            header.passSalt = try Crypto.random(32)
            return try rewrap(&header, mode: header.mode, passcode: passcode, keys: keys)
        }
    }

    /// Switches between passcode / Face ID modes.
    func setMode(_ mode: UnlockMode, passcode: String, keys: UnlockedKeys) throws -> UnlockedKeys {
        try lock.withLock {
            guard var header else { throw KeyVaultError.notSetUp }
            return try rewrap(&header, mode: mode, passcode: passcode, keys: keys)
        }
    }

    /// After a recovery-key unlock: new passcode. Face ID-only-as-a-shortcut
    /// mode is kept (its keychain item is still valid); "Face ID + passcode"
    /// drops to passcode only, because its Face ID secret may be gone.
    func resetAfterRecovery(passcode: String, kind: PasscodeKind, keys: UnlockedKeys) throws -> UnlockedKeys {
        guard Self.isValidPasscode(passcode, kind: kind) else { throw KeyVaultError.invalidInput }
        return try lock.withLock {
            guard var header else { throw KeyVaultError.notSetUp }
            header.passKind = kind
            header.pinLength = kind == .pin ? passcode.count : 0
            header.passSalt = try Crypto.random(32)
            var newMode = header.mode
            if newMode == .biometricAndPasscode { newMode = .passcode }
            return try rewrap(&header, mode: newMode, passcode: passcode, keys: keys)
        }
    }

    func regenerateRecoveryKey(keys: UnlockedKeys) throws -> String {
        try lock.withLock {
            guard var header else { throw KeyVaultError.notSetUp }
            let deviceSecret = try device.secret(binding: header.binding, create: false)
            let digits = try Crypto.randomDigits(Self.recoveryKeyLength)
            header.recoverySalt = try Crypto.random(32)
            header.wrapRecovery = try Crypto.seal(keys.master.rawData,
                                                  key: recoveryKey(digits, salt: header.recoverySalt, deviceSecret: deviceSecret),
                                                  aad: aad("recovery"))
            // Until the user taps Done on the new key, it is shown again at
            // the next unlock (the old key already stopped working).
            header.recoveryPending = true
            try save(header)
            return digits
        }
    }

    /// The user confirmed they saved the recovery key.
    func acknowledgeRecoveryKey() {
        lock.withLock {
            guard var header, header.recoveryPending == true else { return }
            header.recoveryPending = nil
            try? save(header)
        }
    }

    /// Face ID changed on the phone while in biometricOrPasscode mode: fall back
    /// to passcode only so a newly added face cannot open the vault.
    func dropBiometrics(passcode: String, keys: UnlockedKeys) throws -> UnlockedKeys {
        try setMode(.passcode, passcode: passcode, keys: keys)
    }

    /// Deletes the header, every key and the device secret. The caller removes
    /// the vault files.
    func erase() {
        lock.withLock {
            try? FileManager.default.removeItem(at: headerURL)
            try? store.deleteAll()
            device.destroy()
            header = nil
        }
    }

    // MARK: Throttle

    /// Seconds until the next attempt is allowed (0 = now).
    func lockoutRemaining(now: Date? = nil) -> TimeInterval {
        lock.withLock { remaining(throttle(), now: now ?? clock.now()) }
    }

    /// The longer of the wall-clock and the monotonic-clock pause.
    private func remaining(_ state: ThrottleState, now: Date) -> TimeInterval {
        var left: TimeInterval = 0
        if let until = state.lockedUntil { left = max(left, until.timeIntervalSince(now)) }
        if let until = state.lockedUntilUptime, state.bootSession == clock.bootSession() {
            left = max(left, until - clock.uptime())
        }
        return max(0, left)
    }

    var failedAttempts: Int { lock.withLock { throttle().failures } }

    /// 5 wrong tries: 30 s, then 1 min, 5 min, 15 min, then 1 hour each.
    static func lockoutDelay(afterFailures n: Int) -> TimeInterval {
        switch n {
        case ..<5: return 0
        case 5: return 30
        case 6: return 60
        case 7: return 300
        case 8: return 900
        default: return 3600
        }
    }

    private func throttle() -> ThrottleState {
        guard let data = try? store.read(Account.throttle),
              let state = try? JSONDecoder().decode(ThrottleState.self, from: data) else { return ThrottleState() }
        return state
    }

    private func checkThrottle(now: Date) throws {
        let left = remaining(throttle(), now: now)
        if left > 0 { throw KeyVaultError.lockedOut(left) }
    }

    private func registerFailure(now: Date) {
        var state = throttle()
        state.failures += 1
        let delay = Self.lockoutDelay(afterFailures: state.failures)
        state.lockedUntil = delay > 0 ? now.addingTimeInterval(delay) : nil
        state.lockedUntilUptime = delay > 0 ? clock.uptime() + delay : nil
        state.bootSession = clock.bootSession()
        if let data = try? JSONEncoder().encode(state) { try? store.write(Account.throttle, data) }
    }

    private func resetThrottle() {
        try? store.delete(Account.throttle)
    }

    // MARK: Internals

    private func rewrap(_ header: inout VaultHeader, mode: UnlockMode, passcode: String, keys: UnlockedKeys) throws -> UnlockedKeys {
        guard Self.isValidPasscode(passcode, kind: header.passKind) else { throw KeyVaultError.invalidInput }
        let deviceSecret = try device.secret(binding: header.binding, create: false)
        let passKey = try passcodeKey(passcode, salt: header.passSalt, deviceSecret: deviceSecret)
        var result = UnlockedKeys(master: keys.master, biometricSecret: nil)
        let previousMode = header.mode
        // New keychain items are written before the header is saved, and old
        // ones are only removed after it is saved, so a failure part-way
        // (e.g. a full disk) never leaves a header whose key is gone.
        switch mode {
        case .passcode:
            header.wrapPass = try Crypto.seal(keys.master.rawData, key: passKey, aad: aad("pass"))
            header.wrapBoth = nil
        case .biometricOrPasscode:
            if previousMode != .biometricOrPasscode {
                try store.writeBiometric(Account.biometricMaster, keys.master.rawData)
            }
            header.wrapPass = try Crypto.seal(keys.master.rawData, key: passKey, aad: aad("pass"))
            header.wrapBoth = nil
        case .biometricAndPasscode:
            let secret: Data
            if previousMode == .biometricAndPasscode, let existing = keys.biometricSecret {
                secret = existing
            } else {
                secret = try Crypto.random(32)
                try store.writeBiometric(Account.biometricSecret, secret)
            }
            header.wrapBoth = try Crypto.seal(keys.master.rawData,
                                              key: bothKey(passKey: passKey, biometricSecret: secret, deviceSecret: deviceSecret),
                                              aad: aad("both"))
            header.wrapPass = nil
            result.biometricSecret = secret
        }
        header.mode = mode
        try save(header)
        if mode != .biometricOrPasscode { try? store.delete(Account.biometricMaster) }
        if mode != .biometricAndPasscode { try? store.delete(Account.biometricSecret) }
        return result
    }

    private func openMaster(header: VaultHeader, passcode: String, biometricSecret: Data?) throws -> SymmetricKey {
        guard Self.isValidPasscode(passcode, kind: header.passKind) else { throw KeyVaultError.wrongPasscode }
        let deviceSecret = try device.secret(binding: header.binding, create: false)
        let passKey = try passcodeKey(passcode, salt: header.passSalt, deviceSecret: deviceSecret)
        switch header.mode {
        case .passcode, .biometricOrPasscode:
            guard let wrap = header.wrapPass else { throw VaultCryptoError.corrupt }
            return SymmetricKey(data: try Crypto.open(wrap, key: passKey, aad: aad("pass")))
        case .biometricAndPasscode:
            guard let wrap = header.wrapBoth else { throw VaultCryptoError.corrupt }
            guard let secret = biometricSecret else { throw KeyVaultError.biometricsChanged }
            let key = bothKey(passKey: passKey, biometricSecret: secret, deviceSecret: deviceSecret)
            return SymmetricKey(data: try Crypto.open(wrap, key: key, aad: aad("both")))
        }
    }

    private func passcodeKey(_ passcode: String, salt: Data, deviceSecret: Data) throws -> SymmetricKey {
        let stretched = try Crypto.pbkdf2(Crypto.normalized(passcode), salt: salt, rounds: rounds)
        return Crypto.hkdf(stretched, salt: deviceSecret, info: "tallyvault.kek.pass.v1")
    }

    private func bothKey(passKey: SymmetricKey, biometricSecret: Data, deviceSecret: Data) -> SymmetricKey {
        Crypto.hkdf(SymmetricKey(data: passKey.rawData + biometricSecret), salt: deviceSecret, info: "tallyvault.kek.both.v1")
    }

    private func recoveryKey(_ digits: String, salt: Data, deviceSecret: Data) throws -> SymmetricKey {
        let stretched = try Crypto.pbkdf2(Data(digits.utf8), salt: salt, rounds: rounds)
        return Crypto.hkdf(stretched, salt: deviceSecret, info: "tallyvault.kek.recovery.v1")
    }

    private func triggerHash(_ code: String, salt: Data) -> Data {
        Crypto.sha256(salt, Data("tallyvault.trigger.v1".utf8), Data(code.utf8))
    }

    private func aad(_ purpose: String) -> Data {
        Data("tallyvault.master.v1.\(purpose)".utf8)
    }

    private func save(_ new: VaultHeader) throws {
        let data = try JSONEncoder().encode(new)
        // Holds only salts and wrapped keys; readable after the first unlock
        // since boot so an early launch can still find it.
        try data.write(to: headerURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        header = new
    }
}
