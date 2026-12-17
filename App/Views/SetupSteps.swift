import SwiftUI
import UniformTypeIdentifiers

struct StepHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("step.title")
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 28)
    }
}

/// Pick the calculator code that opens the vault (entered twice).
struct NewSecretCodeStep: View {
    var title = String(localized: "Choose your secret code")
    let onDone: (String) -> Void
    @State private var first: String?
    @State private var entry = ""
    @State private var error: String?
    @State private var shake = 0

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(title: first == nil ? title : String(localized: "Type it again"),
                       subtitle: String(localized: "4 to 9 digits. Type it on the calculator and press = to open your vault."))
            Spacer(minLength: 16)
            Text(entry.isEmpty ? "–" : entry)
                .font(.system(size: 52, weight: .light, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(entry.isEmpty ? Theme.secondaryText : .white)
                .modifier(Shake(animatableData: CGFloat(shake)))
                .accessibilityIdentifier("code.display")
            Text(error ?? " ")
                .font(.footnote)
                .foregroundStyle(Theme.danger)
                .padding(.top, 4)
                .accessibilityIdentifier("code.error")
            Spacer(minLength: 16)
            DigitPad(keyHeight: 58, onDigit: { d in
                guard entry.count < KeyVault.triggerLengths.upperBound else { return }
                entry.append(String(d))
                error = nil
            }, onDelete: {
                if !entry.isEmpty { entry.removeLast() }
            })
            .padding(.horizontal, 36)
            PrimaryButton(title: String(localized: "Continue"), enabled: KeyVault.isValidTrigger(entry)) { next() }
                .accessibilityIdentifier("code.continue")
                .padding(.horizontal, 24)
                .padding(.top, 18)
        }
    }

    private func next() {
        guard let first else {
            first = entry
            entry = ""
            return
        }
        if entry == first {
            onDone(entry)
        } else {
            Theme.errorHaptic()
            withAnimation(.linear(duration: 0.4)) { shake += 1 }
            error = String(localized: "The codes didn't match. Start again.")
            self.first = nil
            entry = ""
        }
    }
}

/// Pick a 6-digit PIN or a password (entered twice).
struct NewPasscodeStep: View {
    var title = String(localized: "Create a passcode")
    /// The secret code: the PIN must be different.
    var secretCode: String?
    /// For when the code isn't known here (only its hash is stored).
    var matchesSecretCode: (String) -> Bool = { _ in false }
    let onDone: (String, PasscodeKind) -> Void
    @State private var kind: PasscodeKind = .pin
    @State private var first: String?
    @State private var entry = ""
    @State private var error: String?
    @State private var shake = 0

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(title: first == nil ? title : String(localized: "Confirm your passcode"),
                       subtitle: kind == .pin
                       ? String(localized: "A 6-digit PIN protects the vault. Pick one that's different from your secret code.")
                       : String(localized: "At least \(KeyVault.minPasswordLength) characters. Longer is stronger."))
            Spacer(minLength: 16)
            Text(error ?? " ")
                .font(.footnote)
                .foregroundStyle(Theme.danger)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.bottom, 14)
                .accessibilityIdentifier("passcode.error")
            PasscodeInput(kind: kind, text: $entry, shake: shake, submitTitle: String(localized: "Continue")) { _ in next() }
                .padding(.horizontal, 36)
            Button(kind == .pin ? String(localized: "Use a password instead") : String(localized: "Use a 6-digit PIN instead")) {
                kind = kind == .pin ? .password : .pin
                first = nil
                entry = ""
                error = nil
            }
            .font(.subheadline)
            .foregroundStyle(Theme.accent)
            .padding(.top, 18)
            .accessibilityIdentifier("passcode.toggleKind")
        }
    }

    private func next() {
        if first == nil {
            if let problem = Self.problem(with: entry, kind: kind, secretCode: secretCode) {
                fail(problem)
                return
            }
            if kind == .pin && matchesSecretCode(entry) {
                fail(String(localized: "Pick a passcode that's different from your secret code."))
                return
            }
            first = entry
            entry = ""
            error = nil
        } else if entry == first {
            onDone(entry, kind)
        } else {
            first = nil
            fail(String(localized: "The passcodes didn't match. Start again."))
        }
    }

    private func fail(_ message: String) {
        Theme.errorHaptic()
        withAnimation(.linear(duration: 0.4)) { shake += 1 }
        error = message
        entry = ""
    }

    static func problem(with passcode: String, kind: PasscodeKind, secretCode: String?) -> String? {
        guard KeyVault.isValidPasscode(passcode, kind: kind) else {
            return kind == .pin ? String(localized: "Use exactly 6 digits.")
                : String(localized: "Use at least \(KeyVault.minPasswordLength) characters.")
        }
        if let secretCode, passcode == secretCode {
            return String(localized: "Pick a passcode that's different from your secret code.")
        }
        if kind == .pin && isWeakPIN(passcode) {
            return String(localized: "That PIN is too easy to guess. Try another.")
        }
        return nil
    }

    static func isWeakPIN(_ pin: String) -> Bool {
        let digits = pin.compactMap(\.wholeNumberValue)
        guard digits.count > 1 else { return true }
        if Set(digits).count == 1 { return true }
        let steps = zip(digits, digits.dropFirst()).map { $1 - $0 }
        if steps.allSatisfy({ $0 == 1 }) || steps.allSatisfy({ $0 == -1 }) { return true }
        // Two- or three-digit patterns repeated: 121212, 123123.
        for size in [2, 3] where digits.count % size == 0 {
            let chunk = Array(digits.prefix(size))
            if stride(from: 0, to: digits.count, by: size).allSatisfy({ Array(digits[$0..<$0 + size]) == chunk }) {
                return true
            }
        }
        return ["111111", "123456", "654321", "000000", "112233", "696969", "159753"].contains(pin)
    }
}

/// Face ID choice.
struct UnlockModeStep: View {
    let onDone: (UnlockMode) -> Void
    @State private var choice: UnlockMode = .biometricOrPasscode

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(title: String(localized: "Use \(Biometrics.name)?"),
                       subtitle: String(localized: "You can change this later in the vault's settings."))
            Spacer(minLength: 16)
            VStack(spacing: 12) {
                ForEach(UnlockModeStep.options, id: \.mode) { option in
                    Button { choice = option.mode } label: {
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: choice == option.mode ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(choice == option.mode ? Theme.accent : Theme.secondaryText)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(option.title).font(.headline).foregroundStyle(.white)
                                Text(option.detail).font(.footnote).foregroundStyle(Theme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .multilineTextAlignment(.leading)
                        .padding(16)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(choice == option.mode ? Theme.accent : .clear, lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("mode.\(option.mode.rawValue)")
                }
            }
            .padding(.horizontal, 24)
            Spacer(minLength: 16)
            PrimaryButton(title: String(localized: "Continue")) { onDone(choice) }
                .accessibilityIdentifier("mode.continue")
                .padding(.horizontal, 24)
        }
    }

    struct Option {
        let mode: UnlockMode
        let title: String
        let detail: String
    }

    static var options: [Option] {
        [Option(mode: .biometricOrPasscode,
                title: String(localized: "\(Biometrics.name) or passcode"),
                detail: String(localized: "Quickest. \(Biometrics.name) opens the vault; the passcode always works too.")),
         Option(mode: .biometricAndPasscode,
                title: String(localized: "\(Biometrics.name) and passcode"),
                detail: String(localized: "Strongest. Both are needed every time.")),
         Option(mode: .passcode,
                title: String(localized: "Passcode only"),
                detail: String(localized: "Never use \(Biometrics.name) for the vault."))]
    }
}

/// Shows the 24-digit recovery key once.
struct RecoveryKeyStep: View {
    @EnvironmentObject private var app: AppModel
    let key: String
    var buttonTitle = String(localized: "Continue")
    let onDone: () -> Void
    @State private var saved = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(title: String(localized: "Your recovery key"),
                       subtitle: String(localized: "Write it down and keep it somewhere safe, away from this phone. It's the only way back in if you forget your passcode or secret code."))
            Spacer(minLength: 16)
            Text(KeyVault.formatRecoveryKey(key))
                .font(.system(size: 24, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineSpacing(8)
                .padding(.vertical, 22)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 24)
                .privacySensitive()
                .textSelection(.disabled)
                .accessibilityIdentifier("recovery.key")
            Button {
                UIPasteboard.general.setItems([[UTType.plainText.identifier: key]],
                                              options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                copied = true
            } label: {
                Label(copied ? String(localized: "Copied for 2 minutes") : String(localized: "Copy"),
                      systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
            }
            .padding(.top, 14)
            Text("Forgot your secret code? Type this key on the calculator and press =.")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.top, 18)
            Spacer(minLength: 16)
            Toggle(isOn: $saved) {
                Text("I wrote down my recovery key").font(.subheadline).foregroundStyle(.white)
            }
            .tint(Theme.accent)
            .padding(.horizontal, 28)
            .padding(.bottom, 14)
            .accessibilityIdentifier("recovery.saved")
            PrimaryButton(title: buttonTitle, enabled: saved) { onDone() }
                .accessibilityIdentifier("recovery.continue")
                .padding(.horizontal, 24)
        }
        .onAppear { app.showingSecret = true }
        .onDisappear { app.showingSecret = false }
    }
}
