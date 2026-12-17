import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    enum Screen: Equatable {
        case onboarding
        case calculator
        case lock
        /// Unlocked with the recovery key; the user must pick a new passcode
        /// (and a new secret code if they came from the calculator).
        case recovery(fromCalculator: Bool)
        case vault
    }

    @Published private(set) var screen: Screen {
        didSet { updateShield() }
    }
    @Published var calculator = CalculatorEngine()
    @Published private(set) var vault: VaultModel?
    @Published var notice: String?

    let keys: KeyVault
    let rootURL: URL
    private(set) var recoveredKeys: UnlockedKeys?
    /// A vault that locked while a camera capture was still being saved.
    private var closingVault: VaultModel?
    /// Face ID shows a system sheet that makes the app inactive; no cover then.
    var authInProgress = false {
        didSet { updateShield() }
    }
    private let shield = PrivacyShield()
    /// A recovery key (or one being typed) is on screen.
    var showingSecret = false {
        didSet { updateShield() }
    }
    private var isInactive = false
    private var isCaptured = UIScreen.main.isCaptured
    /// Bumped on every lock, so slow unlock work started before a lock is
    /// thrown away instead of reopening the vault.
    private(set) var generation = 0

    var vaultDirectory: URL { rootURL.appendingPathComponent("Vault", isDirectory: true) }

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var root = support.appendingPathComponent("TallyVault", isDirectory: true)
        Self.prepare(&root)
        rootURL = root
        TempArea.wipe()
        let store = KeychainStore()
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-uiReset") {
            try? FileManager.default.removeItem(at: root)
            try? store.deleteAll()
            Self.prepare(&root)
        }
        let rounds: UInt32 = args.contains("-fastKDF") ? 2_000 : KeyVault.defaultRounds
        #else
        let rounds = KeyVault.defaultRounds
        #endif
        keys = KeyVault(directory: root, store: store, device: DeviceKey(store: store), rounds: rounds)
        screen = keys.hasVaultOnDisk ? .calculator : .onboarding
        if !keys.hasVaultOnDisk {
            // Leftovers from a vault that was erased half-way.
            try? FileManager.default.removeItem(at: root.appendingPathComponent("Vault"))
        }
        NotificationCenter.default.addObserver(forName: UIScreen.capturedDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isCaptured = UIScreen.main.isCaptured
                self?.updateShield()
            }
        }
    }

    // MARK: Privacy shield

    /// The vault is hidden whenever it isn't the calculator on screen and
    /// the app is inactive (app switcher, Control Center) or being recorded.
    private func updateShield() {
        let sensitive = screen != .calculator
        // While recording or mirroring, only real secrets are hidden, so the
        // setup and lock screens stay usable.
        let secretOnScreen = screen == .vault || showingSecret
        if sensitive && isInactive && !authInProgress {
            shield.show(.calculator, app: self)
        } else if secretOnScreen && isCaptured {
            shield.show(.recording, app: self)
        } else {
            shield.hide()
        }
    }

    private static func prepare(_ root: inout URL) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
    }

    // MARK: Calculator

    func press(_ key: CalcKey) {
        guard let code = calculator.press(key) else { return }
        if keys.matchesTrigger(code) {
            calculator.reset()
            withAnimation(.easeInOut(duration: 0.25)) { screen = .lock }
        } else if KeyVault.isRecoveryKeyShape(code), keys.lockoutRemaining() == 0 {
            // Forgot the secret code: typing the 24-digit recovery key and "="
            // opens the reset screen.
            let keys = self.keys
            let startGeneration = generation
            Task {
                let result = await Task.detached(priority: .userInitiated) {
                    try? keys.unlock(recoveryKey: code)
                }.value
                guard let result, screen == .calculator, generation == startGeneration else { return }
                calculator.reset()
                startRecovery(result, fromCalculator: true)
            }
        }
    }

    // MARK: Unlocking

    /// Turns on a Face ID mode and asks for Face ID once right away. If that
    /// fails (permission denied, not enrolled, locked out) the vault goes back
    /// to passcode only, so nobody gets locked out by a mode they can't use.
    func enableBiometrics(_ mode: UnlockMode, passcode: String, keys unlocked: UnlockedKeys) async -> (UnlockedKeys, Bool) {
        let keys = self.keys
        let reason = String(localized: "Confirm \(Biometrics.name) for your vault")
        authInProgress = true
        defer { authInProgress = false }
        return await Task.detached(priority: .userInitiated) { () -> (UnlockedKeys, Bool) in
            guard let new = try? keys.setMode(mode, passcode: passcode, keys: unlocked) else { return (unlocked, false) }
            if (try? keys.biometricRelease(reason: reason)) != nil { return (new, true) }
            let back = (try? keys.setMode(.passcode, passcode: passcode, keys: new)) ?? new
            return (back, false)
        }.value
    }

    func unlocked(_ unlocked: UnlockedKeys) async {
        // Let a capture from the previous session finish writing first, so
        // two stores never write the same index.
        if let closing = closingVault {
            await closing.waitForCaptures()
            closingVault = nil
        }
        do {
            let repo = try VaultRepository(root: vaultDirectory, key: unlocked.master)
            let model = VaultModel(repository: repo, keys: unlocked, app: self)
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-uiSeed"), repo.allItems.isEmpty {
                Self.seed(repo)
            }
            if ProcessInfo.processInfo.arguments.contains("-uiDemo"), repo.allItems.isEmpty {
                DemoContent.fill(repo)
            }
            #endif
            // One plain (non-animated) change: a NavigationStack inserted in an
            // animated transition sometimes never appears.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                vault = model
                screen = .vault
            }
        } catch {
            notice = String(localized: "The vault could not be opened.")
            lock()
        }
    }

    func startRecovery(_ unlocked: UnlockedKeys, fromCalculator: Bool) {
        recoveredKeys = unlocked
        withAnimation { screen = .recovery(fromCalculator: fromCalculator) }
    }

    func finishRecovery(_ unlocked: UnlockedKeys) async {
        recoveredKeys = nil
        await self.unlocked(unlocked)
    }

    func cancelToCalculator() {
        lock()
    }

    func finishOnboarding() {
        calculator.reset()
        withAnimation(.easeInOut(duration: 0.3)) { screen = .calculator }
    }

    /// Forget every key in memory, wipe plain-text temp files and show the
    /// calculator again.
    func lock() {
        generation += 1
        authInProgress = false
        vault?.close()
        if let vault, vault.hasCapturesInFlight { closingVault = vault }
        vault = nil
        recoveredKeys = nil
        TempArea.wipe(keepImports: closingVault != nil)
        calculator.reset()
        Self.dismissPresented()
        screen = keys.isSetUp ? .calculator : .onboarding
    }

    func eraseEverything() {
        generation += 1
        vault?.close()
        vault = nil
        recoveredKeys = nil
        keys.erase()
        try? FileManager.default.removeItem(at: vaultDirectory)
        TempArea.wipe()
        calculator.reset()
        Self.dismissPresented()
        screen = .onboarding
    }

    // MARK: App lifecycle

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isInactive = false
        case .inactive:
            isInactive = true
        case .background:
            isInactive = true
            // Anything still running from before (e.g. a recovery-key check
            // typed on the calculator) must not open a screen now.
            generation += 1
            switch screen {
            case .vault, .lock, .recovery: lock()
            case .calculator, .onboarding: break
            }
        @unknown default:
            break
        }
        updateShield()
    }

    #if DEBUG
    /// UI tests: a sample photo and document to open.
    private static func seed(_ repo: VaultRepository) {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600)).image { ctx in
            UIColor(red: 0.2, green: 0.5, blue: 0.6, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 300, y: 150, width: 300, height: 300))
        }
        guard let png = image.pngData() else { return }
        _ = try? repo.importData(png, name: "Sample.png", type: .png, parent: nil, thumbnail: Thumbnailer.thumbnail(imageData: png))
        _ = try? repo.importData(Data("Hello from the vault".utf8), name: "Note.txt", type: .plainText, parent: nil, thumbnail: nil)
        _ = try? repo.createFolder(name: "Trips", parent: nil)
    }
    #endif

    private static func dismissPresented() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.rootViewController?.dismiss(animated: false)
            }
        }
    }
}
