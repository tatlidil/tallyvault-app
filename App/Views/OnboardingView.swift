import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var app: AppModel

    private enum Step: Equatable {
        case welcome, code, passcode, mode, creating, recovery, done
    }

    @State private var step: Step = .welcome
    @State private var code = ""
    @State private var passcode = ""
    @State private var kind: PasscodeKind = .pin
    @State private var recoveryKey = ""
    @State private var error: String?
    @State private var biometricsFailed = false

    var body: some View {
        VStack(spacing: 0) {
            if step != .welcome && step != .done {
                progressBar.padding(.top, 8).padding(.bottom, 24)
            }
            Group {
                switch step {
                case .welcome: welcome
                case .code:
                    NewSecretCodeStep { code = $0; go(.passcode) }
                case .passcode:
                    NewPasscodeStep(secretCode: code) { value, k in
                        passcode = value
                        kind = k
                        if Biometrics.isAvailable { go(.mode) } else { create(.passcode) }
                    }
                case .mode:
                    UnlockModeStep { create($0) }
                case .creating:
                    VStack(spacing: 16) {
                        Spacer()
                        ProgressView().tint(.white).controlSize(.large)
                        Text("Creating your vault…").foregroundStyle(Theme.secondaryText)
                        Spacer()
                    }
                case .recovery:
                    RecoveryKeyStep(key: recoveryKey) {
                        recoveryKey = ""
                        app.keys.acknowledgeRecoveryKey()
                        go(.done)
                    }
                case .done: done
                }
            }
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
        }
        .padding(.bottom, 16)
        .vaultPage()
        .alert(String(localized: "\(Biometrics.name) couldn't be turned on"), isPresented: $biometricsFailed) {
            Button(String(localized: "OK")) {}
        } message: {
            Text("The vault uses your passcode for now. You can turn on \(Biometrics.name) later in the vault's settings.")
        }
        .alert(String(localized: "Something went wrong"), isPresented: .constant(error != nil)) {
            Button(String(localized: "OK")) { error = nil; go(.passcode) }
        } message: {
            Text(error ?? "")
        }
    }

    private var progressBar: some View {
        let order: [Step] = [.code, .passcode, .mode, .recovery]
        let index = order.firstIndex(of: step == .creating ? .mode : step) ?? 0
        return HStack(spacing: 6) {
            ForEach(order.indices, id: \.self) { i in
                Capsule()
                    .fill(i <= index ? Theme.accent : Theme.raised)
                    .frame(height: 4)
            }
        }
        .padding(.horizontal, 24)
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            Spacer()
            Image("Glyph")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.bottom, 22)
            Text("Tally Vault")
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(.white)
            Text("A real calculator with a private, encrypted vault hidden behind it.")
                .font(.body)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 18) {
                bullet("equal.square", String(localized: "Type your secret code, then =, to open the vault."))
                bullet("lock.shield", String(localized: "Files are encrypted on this iPhone only. They're not in Photos, Files or iCloud."))
                bullet(Biometrics.symbol, String(localized: "Unlock with \(Biometrics.name), a PIN or a password."))
                bullet("trash", String(localized: "Deleting the app deletes the vault, so export anything you want to keep first."))
            }
            .padding(.horizontal, 32)
            .padding(.top, 32)
            Spacer()
            PrimaryButton(title: String(localized: "Set Up")) { go(.code) }
                .accessibilityIdentifier("onboarding.start")
                .padding(.horizontal, 24)
        }
    }

    private func bullet(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 28)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var done: some View {
        VStack(spacing: 0) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 64))
                .foregroundStyle(Theme.accent)
                .padding(.bottom, 20)
            Text("You're all set")
                .font(.title.weight(.bold))
                .foregroundStyle(.white)
            Text("The app now opens as a calculator. To open your vault, type")
                .font(.body)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.top, 10)
            HStack(spacing: 10) {
                Text(code).monospacedDigit()
                Image(systemName: "equal")
            }
            .font(.system(size: 36, weight: .semibold, design: .rounded))
            .foregroundStyle(Theme.accentInk)
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.top, 18)
            .accessibilityIdentifier("done.code")
            Spacer()
            PrimaryButton(title: String(localized: "Open Calculator")) {
                code = ""
                app.finishOnboarding()
            }
            .accessibilityIdentifier("onboarding.finish")
            .padding(.horizontal, 24)
        }
    }

    private func go(_ next: Step) {
        withAnimation(.easeInOut(duration: 0.28)) { step = next }
    }

    private func create(_ mode: UnlockMode) {
        go(.creating)
        let keys = app.keys
        let code = self.code, passcode = self.passcode, kind = self.kind
        Task {
            let result: Result<(UnlockedKeys, String), Error> = await Task.detached(priority: .userInitiated) {
                Result { try keys.setUp(trigger: code, passcode: passcode, kind: kind) }
            }.value
            switch result {
            case .success(let (unlocked, recovery)):
                if mode != .passcode {
                    // Asks for Face ID once; falls back to passcode only if it
                    // can't be used.
                    let (_, ok) = await app.enableBiometrics(mode, passcode: passcode, keys: unlocked)
                    if !ok { biometricsFailed = true }
                }
                self.passcode = ""
                recoveryKey = recovery
                go(.recovery)
            case .failure:
                self.passcode = ""
                error = String(localized: "The vault couldn't be created. Please try again.")
            }
        }
    }
}
