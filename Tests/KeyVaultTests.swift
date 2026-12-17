import XCTest
import CryptoKit
@testable import TallyVault

final class KeyVaultTests: XCTestCase {
    var dir: URL!
    var store: MemorySecretStore!
    var device: FixedDevice!

    override func setUp() {
        dir = makeTempDir()
        store = MemorySecretStore()
        device = FixedDevice()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Seconds since a fixed start, for both the wall clock and uptime.
    var elapsed: TimeInterval = 0
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var boot = "boot-1"

    private func makeVault() -> KeyVault {
        let vault = KeyVault(directory: dir, store: store, device: device, rounds: 1_000)
        vault.clock = DeviceClock(now: { [unowned self] in start.addingTimeInterval(elapsed) },
                                  uptime: { [unowned self] in 1000 + elapsed },
                                  bootSession: { [unowned self] in boot })
        return vault
    }

    @discardableResult
    private func setUpVault(_ vault: KeyVault, passcode: String = "482913", kind: PasscodeKind = .pin) throws -> (UnlockedKeys, String) {
        try vault.setUp(trigger: "77777", passcode: passcode, kind: kind)
    }

    func testSetUpAndUnlock() throws {
        let vault = makeVault()
        XCTAssertFalse(vault.isSetUp)
        let (keys, recovery) = try setUpVault(vault)
        XCTAssertTrue(vault.isSetUp)
        XCTAssertTrue(KeyVault.isRecoveryKeyShape(recovery))
        let opened = try vault.unlock(passcode: "482913")
        XCTAssertEqual(opened.master.rawData, keys.master.rawData)
    }

    func testHeaderPersistsAndHoldsNoSecrets() throws {
        let vault = makeVault()
        let (keys, recovery) = try setUpVault(vault)
        let raw = try Data(contentsOf: vault.headerURL)
        for secret in ["482913", "77777", recovery] {
            XCTAssertFalse(raw.contains(Data(secret.utf8)), "header contains \(secret)")
        }
        XCTAssertFalse(raw.contains(keys.master.rawData))
        XCTAssertFalse(raw.contains(keys.master.rawData.base64EncodedData()))
        // A fresh instance reads the same header.
        let again = makeVault()
        XCTAssertTrue(again.isSetUp)
        XCTAssertEqual(try again.unlock(passcode: "482913").master.rawData, keys.master.rawData)
    }

    func testWrongPasscodeAndThrottle() throws {
        let vault = makeVault()
        try setUpVault(vault)
        for i in 1...4 {
            XCTAssertThrowsError(try vault.unlock(passcode: "000001")) {
                XCTAssertEqual($0 as? KeyVaultError, .wrongPasscode, "try \(i)")
            }
            XCTAssertEqual(vault.lockoutRemaining(), 0)
        }
        XCTAssertThrowsError(try vault.unlock(passcode: "000001"))
        XCTAssertEqual(vault.lockoutRemaining(), 30, accuracy: 0.01)
        // Even the right passcode is refused while paused.
        elapsed = 10
        XCTAssertThrowsError(try vault.unlock(passcode: "482913")) {
            guard case KeyVaultError.lockedOut = $0 else { return XCTFail("\($0)") }
        }
        elapsed = 31
        XCTAssertNoThrow(try vault.unlock(passcode: "482913"))
        XCTAssertEqual(vault.failedAttempts, 0)
    }

    func testMovingTheDateForwardDoesNotEndThePause() throws {
        let vault = makeVault()
        try setUpVault(vault)
        for _ in 1...5 { _ = try? vault.unlock(passcode: "000001") }
        // Wall clock jumps a day ahead, monotonic uptime only 1 s.
        vault.clock.now = { [unowned self] in start.addingTimeInterval(86_400) }
        elapsed = 1
        XCTAssertEqual(vault.lockoutRemaining(), 29, accuracy: 0.01)
        XCTAssertThrowsError(try vault.unlock(passcode: "482913"))
        // Moving the date back doesn't help either (wall clock still counts).
        vault.clock.now = { [unowned self] in start }
        XCTAssertGreaterThan(vault.lockoutRemaining(), 0)
        // After a reboot only the wall clock is left.
        boot = "boot-2"
        vault.clock.now = { [unowned self] in start.addingTimeInterval(40) }
        XCTAssertEqual(vault.lockoutRemaining(), 0)
    }

    func testOnlyWrongPasscodesCount() throws {
        let vault = makeVault()
        try setUpVault(vault)
        device.destroyed = true // e.g. Secure Enclave key unavailable
        for _ in 1...6 { _ = try? vault.unlock(passcode: "482913") }
        device.destroyed = false
        XCTAssertEqual(vault.failedAttempts, 0)
        XCTAssertNoThrow(try vault.unlock(passcode: "482913"))
    }

    func testUnreadableHeaderNeverWipesAnything() throws {
        let vault = makeVault()
        try setUpVault(vault)
        _ = try? vault.unlock(passcode: "000001") // leaves a throttle item in the keychain
        let header = try Data(contentsOf: vault.headerURL)
        try Data("garbage".utf8).write(to: vault.headerURL)
        let broken = makeVault()
        XCTAssertFalse(broken.isSetUp)
        XCTAssertTrue(broken.hasVaultOnDisk)
        XCTAssertFalse(store.items.isEmpty, "keychain was wiped")
        XCTAssertThrowsError(try broken.setUp(trigger: "2468", passcode: "903417", kind: .pin))
        // Once the file is readable again everything works.
        try header.write(to: vault.headerURL)
        XCTAssertNoThrow(try makeVault().unlock(passcode: "482913"))
    }

    func testRecoveryPendingUntilAcknowledged() throws {
        let vault = makeVault()
        let (keys, _) = try setUpVault(vault)
        XCTAssertTrue(vault.recoveryPending)
        XCTAssertTrue(makeVault().recoveryPending)
        vault.acknowledgeRecoveryKey()
        XCTAssertFalse(vault.recoveryPending)
        XCTAssertFalse(makeVault().recoveryPending)
        // A regenerated key stays pending until confirmed.
        _ = try vault.regenerateRecoveryKey(keys: keys)
        XCTAssertTrue(vault.recoveryPending)
        vault.acknowledgeRecoveryKey()
        XCTAssertFalse(vault.recoveryPending)
    }

    func testFailedHeaderSaveKeepsBothModeOpenable() throws {
        let vault = makeVault()
        let (keys, _) = try setUpVault(vault)
        let both = try vault.setMode(.biometricAndPasscode, passcode: "482913", keys: keys)
        // Make the header unwritable, then try to switch to passcode only.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: vault.headerURL.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: vault.headerURL.path) }
        XCTAssertThrowsError(try vault.setMode(.passcode, passcode: "482913", keys: both))
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: vault.headerURL.path)
        let fresh = makeVault()
        let secret = try fresh.biometricRelease(reason: "t")
        XCTAssertNoThrow(try fresh.unlock(passcode: "482913", biometricSecret: secret))
    }

    func testLockoutGrows() {
        XCTAssertEqual(KeyVault.lockoutDelay(afterFailures: 4), 0)
        XCTAssertEqual(KeyVault.lockoutDelay(afterFailures: 5), 30)
        XCTAssertEqual(KeyVault.lockoutDelay(afterFailures: 7), 300)
        XCTAssertEqual(KeyVault.lockoutDelay(afterFailures: 20), 3600)
    }

    func testThrottleSurvivesNewInstance() throws {
        let vault = makeVault()
        try setUpVault(vault)
        for _ in 1...5 { _ = try? vault.unlock(passcode: "000001") }
        XCTAssertGreaterThan(makeVault().lockoutRemaining(), 0)
    }

    func testTrigger() throws {
        let vault = makeVault()
        try setUpVault(vault)
        XCTAssertTrue(vault.matchesTrigger("77777"))
        XCTAssertFalse(vault.matchesTrigger("7777"))
        XCTAssertFalse(vault.matchesTrigger("777777"))
        try vault.changeTrigger("2468")
        XCTAssertFalse(vault.matchesTrigger("77777"))
        XCTAssertTrue(vault.matchesTrigger("2468"))
        XCTAssertThrowsError(try vault.changeTrigger("12"))
        XCTAssertThrowsError(try vault.changeTrigger("12a4"))
    }

    func testInputValidation() {
        let vault = makeVault()
        XCTAssertThrowsError(try vault.setUp(trigger: "12", passcode: "482913", kind: .pin))
        XCTAssertThrowsError(try vault.setUp(trigger: "77777", passcode: "12345", kind: .pin))
        XCTAssertThrowsError(try vault.setUp(trigger: "77777", passcode: "abc", kind: .password))
        // PIN equal to the secret code is refused.
        XCTAssertThrowsError(try vault.setUp(trigger: "482913", passcode: "482913", kind: .pin))
        XCTAssertFalse(vault.isSetUp)
    }

    func testPasswordKind() throws {
        let vault = makeVault()
        try setUpVault(vault, passcode: "Correct horse ✓", kind: .password)
        XCTAssertNoThrow(try vault.unlock(passcode: "Correct horse ✓"))
        XCTAssertThrowsError(try vault.unlock(passcode: "correct horse ✓"))
    }

    func testRecoveryUnlockAndReset() throws {
        let vault = makeVault()
        let (keys, recovery) = try setUpVault(vault)
        XCTAssertThrowsError(try vault.unlock(recoveryKey: String(repeating: "1", count: 24)))
        let recovered = try vault.unlock(recoveryKey: recovery)
        XCTAssertEqual(recovered.master.rawData, keys.master.rawData)
        _ = try vault.resetAfterRecovery(passcode: "Brand-new pass", kind: .password, keys: recovered)
        XCTAssertThrowsError(try vault.unlock(passcode: "482913"))
        XCTAssertEqual(try vault.unlock(passcode: "Brand-new pass").master.rawData, keys.master.rawData)
        // The same recovery key keeps working.
        XCTAssertNoThrow(try vault.unlock(recoveryKey: recovery))
    }

    func testWrongRecoveryKeysCountTowardsThrottle() throws {
        let vault = makeVault()
        try setUpVault(vault)
        for _ in 1...5 { _ = try? vault.unlock(recoveryKey: String(repeating: "2", count: 24)) }
        XCTAssertGreaterThan(vault.lockoutRemaining(), 0)
    }

    func testRegenerateRecoveryKey() throws {
        let vault = makeVault()
        let (keys, old) = try setUpVault(vault)
        let new = try vault.regenerateRecoveryKey(keys: keys)
        XCTAssertNotEqual(old, new)
        XCTAssertThrowsError(try vault.unlock(recoveryKey: old))
        XCTAssertNoThrow(try vault.unlock(recoveryKey: new))
    }

    func testChangePasscode() throws {
        let vault = makeVault()
        let (keys, _) = try setUpVault(vault)
        _ = try vault.changePasscode(to: "903417", kind: .pin, keys: keys)
        XCTAssertThrowsError(try vault.unlock(passcode: "482913"))
        XCTAssertNoThrow(try vault.unlock(passcode: "903417"))
    }

    func testVerify() throws {
        let vault = makeVault()
        let (keys, _) = try setUpVault(vault)
        XCTAssertNoThrow(try vault.verify(passcode: "482913", keys: keys))
        XCTAssertThrowsError(try vault.verify(passcode: "111112", keys: keys))
    }

    func testBiometricOrPasscodeMode() throws {
        let vault = makeVault()
        let (keys, _) = try setUpVault(vault)
        _ = try vault.setMode(.biometricOrPasscode, passcode: "482913", keys: keys)
        XCTAssertEqual(vault.mode, .biometricOrPasscode)
        let released = try vault.biometricRelease(reason: "test")
        XCTAssertEqual(try vault.keys(fromBiometricRelease: released).master.rawData, keys.master.rawData)
        XCTAssertNoThrow(try vault.unlock(passcode: "482913"))
        // The master key only sits behind the biometric item, never in a plain item.
        XCTAssertFalse(store.items.values.contains(keys.master.rawData))

        store.biometricResult = .failure(.biometricCancelled)
        XCTAssertThrowsError(try vault.biometricRelease(reason: "test")) {
            XCTAssertEqual($0 as? KeyVaultError, .biometricCancelled)
        }
    }

    func testBiometricsChangedIsDetected() throws {
        let vault = makeVault()
        let (keys, _) = try setUpVault(vault)
        _ = try vault.setMode(.biometricOrPasscode, passcode: "482913", keys: keys)
        store.biometricItems = [:] // what iOS does when a new face is enrolled
        XCTAssertThrowsError(try vault.biometricRelease(reason: "t")) {
            XCTAssertEqual($0 as? KeyVaultError, .biometricsChanged)
        }
        let unlocked = try vault.unlock(passcode: "482913")
        _ = try vault.dropBiometrics(passcode: "482913", keys: unlocked)
        XCTAssertEqual(vault.mode, .passcode)
    }

    func testBiometricAndPasscodeNeedsBoth() throws {
        let vault = makeVault()
        let (keys, recovery) = try setUpVault(vault)
        let both = try vault.setMode(.biometricAndPasscode, passcode: "482913", keys: keys)
        XCTAssertNotNil(both.biometricSecret)
        // Passcode alone is not enough.
        XCTAssertThrowsError(try vault.unlock(passcode: "482913")) {
            XCTAssertEqual($0 as? KeyVaultError, .biometricsChanged)
        }
        // Face ID alone is not enough: it releases a secret, not the key.
        let secret = try vault.biometricRelease(reason: "t")
        XCTAssertNotEqual(secret, keys.master.rawData)
        // Wrong passcode with the right secret fails.
        XCTAssertThrowsError(try vault.unlock(passcode: "111112", biometricSecret: secret))
        // Right secret with a forged one fails.
        XCTAssertThrowsError(try vault.unlock(passcode: "482913", biometricSecret: Data(repeating: 1, count: 32)))
        let opened = try vault.unlock(passcode: "482913", biometricSecret: secret)
        XCTAssertEqual(opened.master.rawData, keys.master.rawData)
        // Changing the passcode keeps both factors.
        let changed = try vault.changePasscode(to: "905521", kind: .pin, keys: opened)
        XCTAssertNoThrow(try vault.unlock(passcode: "905521", biometricSecret: try vault.biometricRelease(reason: "t")))
        XCTAssertNoThrow(try vault.verify(passcode: "905521", keys: changed))
        // Recovery still works and falls back to passcode only.
        let recovered = try vault.unlock(recoveryKey: recovery)
        _ = try vault.resetAfterRecovery(passcode: "773311", kind: .pin, keys: recovered)
        XCTAssertEqual(vault.mode, .passcode)
        XCTAssertNoThrow(try vault.unlock(passcode: "773311"))
        XCTAssertTrue(store.biometricItems.isEmpty)
    }

    func testSwitchBackToPasscodeRemovesBiometricItems() throws {
        let vault = makeVault()
        let (keys, _) = try setUpVault(vault)
        let k = try vault.setMode(.biometricOrPasscode, passcode: "482913", keys: keys)
        _ = try vault.setMode(.passcode, passcode: "482913", keys: k)
        XCTAssertTrue(store.biometricItems.isEmpty)
        XCTAssertNoThrow(try vault.unlock(passcode: "482913"))
    }

    func testDeviceBinding() throws {
        let vault = makeVault()
        try setUpVault(vault)
        // Same files and passcode on "another phone" (different device secret).
        device.value = Data(repeating: 9, count: 32)
        XCTAssertThrowsError(try vault.unlock(passcode: "482913"))
    }

    func testEraseRemovesEverything() throws {
        let vault = makeVault()
        let (_, recovery) = try setUpVault(vault)
        _ = try? vault.unlock(passcode: "000001")
        vault.erase()
        XCTAssertFalse(vault.isSetUp)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.headerURL.path))
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(device.destroyed)
        XCTAssertThrowsError(try vault.unlock(recoveryKey: recovery))
    }

    func testStaleKeychainItemsAreClearedWithoutAHeader() throws {
        store.items["throttle"] = Data("x".utf8)
        _ = makeVault()
        XCTAssertTrue(store.items.isEmpty)
    }

    func testRecoveryKeyFormatting() {
        XCTAssertEqual(KeyVault.formatRecoveryKey("123456789012345678901234"), "1234 5678 9012 3456 7890 1234")
        XCTAssertFalse(KeyVault.isRecoveryKeyShape("12345"))
        XCTAssertFalse(KeyVault.isRecoveryKeyShape("12345678901234567890123x"))
    }

    func testWeakPINs() {
        for pin in ["111111", "123456", "987654", "121212", "123123", "000000"] {
            XCTAssertTrue(NewPasscodeStep.isWeakPIN(pin), pin)
        }
        for pin in ["482913", "905521", "730164"] {
            XCTAssertFalse(NewPasscodeStep.isWeakPIN(pin), pin)
        }
        XCTAssertNotNil(NewPasscodeStep.problem(with: "482913", kind: .pin, secretCode: "482913"))
        XCTAssertNil(NewPasscodeStep.problem(with: "482913", kind: .pin, secretCode: "77777"))
    }
}
