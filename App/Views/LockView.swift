import SwiftUI
import Combine

struct LockView: View {
    @EnvironmentObject private var app: AppModel
    @State private var text = ""
    @State private var shake = 0
    @State private var busy = false
    @State private var message: String?
    @State private var lockout: TimeInterval = 0
    @State private var biometricSecret: Data?
    @State private var biometricsChanged = false
    @State private var triedAutomatically = false
    @State private var showRecovery = false
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var mode: UnlockMode { app.keys.mode ?? .passcode }
    private var kind: PasscodeKind { app.keys.passKind ?? .pin }
    private var canUseBiometrics: Bool { mode.needsBiometrics && Biometrics.isAvailable && !biometricsChanged }
    /// Face ID + passcode: the passcode step comes after Face ID.
    private var waitingForBiometrics: Bool { mode == .biometricAndPasscode && biometricSecret == nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    app.cancelToCalculator()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .foregroundStyle(Theme.secondaryText)
                }
                .accessibilityLabel(Text("Close"))
                .accessibilityIdentifier("lock.close")
                Spacer()
            }
            .padding(.horizontal, 8)

            Spacer(minLength: 12)
            Image(systemName: biometricSecret != nil ? "lock.open.fill" : "lock.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .padding(.bottom, 14)
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .accessibilityIdentifier("lock.title")
            Text(subtitle ?? " ")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(lockout > 0 || message != nil ? Theme.danger : Theme.secondaryText)
                .frame(minHeight: 40)
                .padding(.horizontal, 32)
                .padding(.top, 6)
                .accessibilityIdentifier("lock.message")
            Spacer(minLength: 12)

            if waitingForBiometrics {
                biometricsFirst
            } else {
                PasscodeInput(kind: kind, text: $text, enabled: !busy && lockout == 0, shake: shake,
                              accessory: biometricAccessory, onSubmit: submit)
                    .padding(.horizontal, 36)
            }

            Button(String(localized: "Forgot passcode?")) { showRecovery = true }
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .padding(.vertical, 18)
                .accessibilityIdentifier("lock.forgot")
        }
        .vaultPage()
        .overlay { if busy { ProgressView().tint(.white).controlSize(.large) } }
        .onAppear {
            lockout = app.keys.lockoutRemaining()
            if !triedAutomatically && canUseBiometrics && lockout == 0 {
                triedAutomatically = true
                runBiometrics()
            }
        }
        .onReceive(ticker) { _ in lockout = app.keys.lockoutRemaining() }
        .sheet(isPresented: $showRecovery) {
            RecoveryEntryView().environmentObject(app)
        }
    }

    private var title: String {
        if waitingForBiometrics { return String(localized: "Unlock with \(Biometrics.name)") }
        if mode == .biometricAndPasscode {
            return kind == .pin ? String(localized: "Now enter your PIN") : String(localized: "Now enter your password")
        }
        return kind == .pin ? String(localized: "Enter PIN") : String(localized: "Enter Password")
    }

    private var subtitle: String? {
        if lockout > 0 { return String(localized: "Too many attempts. Try again in \(Format.duration(lockout)).") }
        if let message { return message }
        if waitingForBiometrics && biometricsChanged {
            return String(localized: "\(Biometrics.name) changed on this iPhone. Use your recovery key to get back in.")
        }
        if waitingForBiometrics && !canUseBiometrics {
            return String(localized: "\(Biometrics.name) isn't available right now. Tap \"Forgot passcode?\" and use your recovery key.")
        }
        return nil
    }

    private var biometricsFirst: some View {
        VStack(spacing: 20) {
            Button {
                runBiometrics()
            } label: {
                Image(systemName: Biometrics.symbol)
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 120, height: 120)
                    .background(Theme.surface, in: Circle())
            }
            .disabled(!canUseBiometrics || busy)
            .accessibilityLabel(Text("Unlock with \(Biometrics.name)"))
            .accessibilityIdentifier("lock.biometrics")
            Spacer().frame(height: 160)
        }
    }

    private var biometricAccessory: AnyView? {
        guard mode == .biometricOrPasscode, canUseBiometrics else { return nil }
        return AnyView(
            Button { runBiometrics() } label: {
                Image(systemName: Biometrics.symbol).font(.system(size: 28)).foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .accessibilityLabel(Text("Unlock with \(Biometrics.name)"))
            .accessibilityIdentifier("lock.biometrics")
        )
    }

    private func runBiometrics() {
        guard !busy else { return }
        let keys = app.keys
        let mode = self.mode
        let generation = app.generation
        let reason = String(localized: "Unlock your vault")
        app.authInProgress = true
        Task {
            let result: Result<Data, Error> = await Task.detached(priority: .userInitiated) {
                Result { try keys.biometricRelease(reason: reason) }
            }.value
            app.authInProgress = false
            guard app.generation == generation, app.screen == .lock else { return }
            switch result {
            case .success(let data):
                if mode == .biometricOrPasscode {
                    if let unlocked = try? keys.keys(fromBiometricRelease: data) {
                        await app.unlocked(unlocked)
                    } else {
                        biometricsChanged = true
                    }
                } else {
                    biometricSecret = data
                    message = nil
                }
            case .failure(KeyVaultError.biometricsChanged):
                biometricsChanged = true
                if mode == .biometricOrPasscode {
                    message = String(localized: "\(Biometrics.name) changed on this iPhone. Enter your passcode.")
                }
            case .failure:
                break
            }
        }
    }

    private func submit(_ passcode: String) {
        guard !busy, lockout == 0 else { return }
        busy = true
        let keys = app.keys
        let secret = biometricSecret
        let generation = app.generation
        let dropBiometrics = biometricsChanged && mode == .biometricOrPasscode
        Task {
            let result: Result<UnlockedKeys, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    let unlocked = try keys.unlock(passcode: passcode, biometricSecret: secret)
                    return dropBiometrics ? try keys.dropBiometrics(passcode: passcode, keys: unlocked) : unlocked
                }
            }.value
            busy = false
            guard app.generation == generation, app.screen == .lock else { return }
            switch result {
            case .success(let unlocked):
                text = ""
                if dropBiometrics {
                    app.notice = String(localized: "\(Biometrics.name) was turned off because it changed on this iPhone. You can turn it on again in Settings.")
                }
                await app.unlocked(unlocked)
            case .failure(KeyVaultError.lockedOut(let remaining)):
                text = ""
                lockout = remaining
            case .failure:
                text = ""
                Theme.errorHaptic()
                withAnimation(.linear(duration: 0.4)) { shake += 1 }
                lockout = keys.lockoutRemaining()
                let tries = keys.failedAttempts
                message = tries >= 3 && lockout == 0
                    ? String(localized: "Wrong passcode. \(5 - min(tries, 4)) more before a pause.")
                    : String(localized: "Wrong passcode")
                if lockout > 0 { message = nil }
            }
        }
    }
}

/// Forgot passcode: unlock with the recovery key, or erase as a last resort.
struct RecoveryEntryView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var digits = ""
    @State private var busy = false
    @State private var shake = 0
    @State private var message: String?
    @State private var confirmErase = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Text("Type the 24-digit recovery key you saved when you set up the vault.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Text(digits.isEmpty ? "•••• •••• •••• •••• •••• ••••" : KeyVault.formatRecoveryKey(digits))
                    .font(.system(.title3, design: .monospaced).weight(.medium))
                    .foregroundStyle(digits.isEmpty ? Theme.secondaryText : .white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 64)
                    .padding(.horizontal, 20)
                    .modifier(Shake(animatableData: CGFloat(shake)))
                    .accessibilityIdentifier("recovery.display")
                Text(message ?? " ")
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("recovery.message")
                DigitPad(keyHeight: 56, idPrefix: "rpad", enabled: !busy, onDigit: { d in
                    guard digits.count < KeyVault.recoveryKeyLength else { return }
                    digits.append(String(d))
                    message = nil
                    if digits.count == KeyVault.recoveryKeyLength { submit() }
                }, onDelete: {
                    if !digits.isEmpty { digits.removeLast() }
                })
                .padding(.horizontal, 36)
                Button(String(localized: "Lost the recovery key too?")) { confirmErase = true }
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("recovery.lost")
            }
            .padding(.top, 8)
            .vaultPage()
            .overlay { if busy { ProgressView().tint(.white).controlSize(.large) } }
            .onAppear { app.showingSecret = true }
            .onDisappear { app.showingSecret = false }
            .navigationTitle(Text("Recovery Key"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
            }
            .confirmationDialog(String(localized: "Erase the vault?"), isPresented: $confirmErase, titleVisibility: .visible) {
                Button(String(localized: "Erase Vault and Start Over"), role: .destructive) { erase() }
                    .accessibilityIdentifier("recovery.erase")
            } message: {
                Text("Without your passcode or recovery key nobody can decrypt the files, not even us. Erasing deletes every file in the vault for good so you can set it up again.")
            }
        }
        .preferredColorScheme(.dark)
    }

    private func submit() {
        let keys = app.keys
        let code = digits
        let generation = app.generation
        let remaining = keys.lockoutRemaining()
        guard remaining == 0 else {
            message = String(localized: "Too many attempts. Try again in \(Format.duration(remaining)).")
            digits = ""
            return
        }
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try keys.unlock(recoveryKey: code) } }.value
            busy = false
            guard app.generation == generation else { return }
            switch result {
            case .success(let unlocked):
                dismiss()
                app.startRecovery(unlocked, fromCalculator: false)
            case .failure(KeyVaultError.lockedOut(let t)):
                digits = ""
                message = String(localized: "Too many attempts. Try again in \(Format.duration(t)).")
            case .failure:
                // Keep what was typed so a single typo can be fixed.
                Theme.errorHaptic()
                withAnimation(.linear(duration: 0.4)) { shake += 1 }
                message = String(localized: "That recovery key doesn't match. Check it and fix any typo.")
            }
        }
    }

    private func erase() {
        Task {
            app.authInProgress = true
            let ok = await Biometrics.confirmDeviceOwner(reason: String(localized: "Confirm it's you to erase the vault"))
            app.authInProgress = false
            guard ok else { return }
            dismiss()
            app.eraseEverything()
        }
    }
}
