import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    @Environment(\.dismiss) private var dismiss
    @State private var icon = AppIconChoice.current

    private var modeTitle: String {
        switch app.keys.mode ?? .passcode {
        case .passcode: return String(localized: "Passcode only")
        case .biometricOrPasscode: return String(localized: "\(Biometrics.name) or passcode")
        case .biometricAndPasscode: return String(localized: "\(Biometrics.name) and passcode")
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        UnlockMethodFlow(model: model)
                    } label: {
                        LabeledContent(String(localized: "Unlock With"), value: modeTitle)
                    }
                    .accessibilityIdentifier("settings.mode")
                    NavigationLink(String(localized: "Change Passcode")) { ChangePasscodeFlow(model: model) }
                        .accessibilityIdentifier("settings.passcode")
                    NavigationLink(String(localized: "Change Secret Code")) { ChangeCodeFlow(model: model) }
                        .accessibilityIdentifier("settings.code")
                    NavigationLink(String(localized: "New Recovery Key")) { NewRecoveryKeyFlow(model: model) }
                        .accessibilityIdentifier("settings.recovery")
                } header: {
                    Text("Security")
                } footer: {
                    Text("The vault locks as soon as you leave the app. After 5 wrong passcodes it pauses before the next try.")
                }

                Section("Disguise") {
                    NavigationLink {
                        AppIconView(model: model, current: $icon)
                    } label: {
                        LabeledContent(String(localized: "App Icon"), value: icon.title)
                    }
                    .accessibilityIdentifier("settings.icon")
                }

                Section("Vault") {
                    LabeledContent(String(localized: "Items"), value: "\(model.repo.allItems.filter { !$0.isFolder }.count)")
                    LabeledContent(String(localized: "Size"), value: Format.bytes(model.repo.totalSize))
                    NavigationLink(String(localized: "How It Works")) { HowItWorksView() }
                }

                Section {
                    NavigationLink {
                        EraseFlow(model: model)
                    } label: {
                        Text("Erase Vault").foregroundStyle(Theme.danger)
                    }
                    .accessibilityIdentifier("settings.erase")
                } footer: {
                    Text("Tally Vault \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(Text("Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .alert(model.settingsNotice ?? "", isPresented: Binding(get: { model.settingsNotice != nil },
                                                                     set: { if !$0 { model.settingsNotice = nil } })) {
                Button(String(localized: "OK")) { model.settingsNotice = nil }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                        .accessibilityIdentifier("settings.done")
                }
            }
        }
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
    }
}

/// "Enter your current passcode" before a sensitive change.
struct VerifyPasscodeStage: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    let onVerified: (String) -> Void
    @State private var text = ""
    @State private var shake = 0
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        VStack(spacing: 0) {
            StepHeader(title: String(localized: "Enter current passcode"),
                       subtitle: message ?? String(localized: "To keep your vault safe, confirm it's you."))
            Spacer(minLength: 20)
            PasscodeInput(kind: app.keys.passKind ?? .pin, text: $text, enabled: !busy, shake: shake,
                          submitTitle: String(localized: "Continue"), onSubmit: submit)
                .padding(.horizontal, 36)
        }
        .padding(.vertical, 16)
        .overlay { if busy { ProgressView().tint(.white) } }
    }

    private func submit(_ passcode: String) {
        let keys = app.keys
        let unlocked = model.keys
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try keys.verify(passcode: passcode, keys: unlocked) }
            }.value
            busy = false
            text = ""
            switch result {
            case .success:
                onVerified(passcode)
            case .failure(KeyVaultError.lockedOut(let t)):
                message = String(localized: "Too many attempts. Try again in \(Format.duration(t)).")
            case .failure:
                Theme.errorHaptic()
                withAnimation(.linear(duration: 0.4)) { shake += 1 }
                let remaining = keys.lockoutRemaining()
                message = remaining > 0
                    ? String(localized: "Too many attempts. Try again in \(Format.duration(remaining)).")
                    : String(localized: "Wrong passcode")
            }
        }
    }
}

struct UnlockMethodFlow: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    @Environment(\.dismiss) private var dismiss
    @State private var pending: UnlockMode?
    @State private var failed = false
    @State private var busy = false

    var body: some View {
        Group {
            if let pending {
                VerifyPasscodeStage(model: model) { apply(pending, passcode: $0) }
            } else {
                List {
                    Section {
                        ForEach(UnlockModeStep.options, id: \.mode) { option in
                            Button {
                                if option.mode != app.keys.mode { pending = option.mode }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(option.title).foregroundStyle(.white)
                                        Text(option.detail).font(.footnote).foregroundStyle(Theme.secondaryText)
                                    }
                                    Spacer()
                                    if option.mode == app.keys.mode {
                                        Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                                    }
                                }
                            }
                            .disabled(option.mode.needsBiometrics && !Biometrics.isAvailable)
                            .accessibilityIdentifier("method.\(option.mode.rawValue)")
                        }
                    } footer: {
                        if !Biometrics.isAvailable {
                            Text("Set up \(Biometrics.name) and an iPhone passcode in the Settings app to use it here.")
                        } else {
                            Text("If someone adds a new face or fingerprint to this iPhone, \(Biometrics.name) stops opening the vault until you turn it on again.")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(Theme.background)
        .overlay { if busy { ProgressView().tint(.white) } }
        .navigationTitle(Text("Unlock With"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(String(localized: "\(Biometrics.name) couldn't be turned on."), isPresented: $failed) {
            Button(String(localized: "OK")) {}
        } message: {
            Text("The vault stays on passcode only. Check that \(Biometrics.name) is set up and allowed for this app in the Settings app.")
        }
    }

    private func apply(_ mode: UnlockMode, passcode: String) {
        let keys = app.keys
        let unlocked = model.keys
        busy = true
        Task {
            if mode.needsBiometrics {
                let (new, ok) = await app.enableBiometrics(mode, passcode: passcode, keys: unlocked)
                busy = false
                pending = nil
                model.updateKeys(new)
                if ok {
                    model.settingsNotice = String(localized: "Unlock method changed.")
                    dismiss()
                } else {
                    failed = true
                }
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try keys.setMode(mode, passcode: passcode, keys: unlocked) }
            }.value
            busy = false
            pending = nil
            switch result {
            case .success(let new):
                model.updateKeys(new)
                model.settingsNotice = String(localized: "Unlock method changed.")
                dismiss()
            case .failure:
                model.settingsNotice = String(localized: "The unlock method wasn't changed. Please try again.")
            }
        }
    }
}

struct ChangePasscodeFlow: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    @Environment(\.dismiss) private var dismiss
    @State private var verified = false
    @State private var busy = false

    var body: some View {
        Group {
            if verified {
                NewPasscodeStep(title: String(localized: "New passcode"),
                                matchesSecretCode: { app.keys.matchesTrigger($0) }) { passcode, kind in apply(passcode, kind) }
                    .padding(.vertical, 16)
            } else {
                VerifyPasscodeStage(model: model) { _ in verified = true }
            }
        }
        .vaultPage()
        .overlay { if busy { ProgressView().tint(.white) } }
        .navigationTitle(Text("Change Passcode"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func apply(_ passcode: String, _ kind: PasscodeKind) {
        let keys = app.keys
        let unlocked = model.keys
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try keys.changePasscode(to: passcode, kind: kind, keys: unlocked) }
            }.value
            busy = false
            switch result {
            case .success(let new):
                model.updateKeys(new)
                model.settingsNotice = String(localized: "Passcode changed.")
                dismiss()
            case .failure:
                model.settingsNotice = String(localized: "The passcode wasn't changed. Please try again.")
                dismiss()
            }
        }
    }
}

struct ChangeCodeFlow: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    @Environment(\.dismiss) private var dismiss
    @State private var passcode: String?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let passcode {
                NewSecretCodeStep(title: String(localized: "New secret code")) { code in
                    if app.keys.passKind == .pin && code == passcode {
                        error = String(localized: "Pick a secret code that's different from your PIN.")
                        attempt += 1
                        return
                    }
                    do {
                        try app.keys.changeTrigger(code)
                        model.settingsNotice = String(localized: "Secret code changed. Type \(code) then = to open the vault.")
                        dismiss()
                    } catch {
                        self.error = String(localized: "The code wasn't changed. Please try again.")
                    }
                }
                .id(attempt)
                .padding(.vertical, 16)
            } else {
                VerifyPasscodeStage(model: model) { passcode = $0 }
            }
        }
        .vaultPage()
        .navigationTitle(Text("Change Secret Code"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(error ?? "", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(String(localized: "OK")) { error = nil }
        }
    }
}

struct NewRecoveryKeyFlow: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    @Environment(\.dismiss) private var dismiss
    @State private var key: String?
    @State private var busy = false

    var body: some View {
        Group {
            if let key {
                RecoveryKeyStep(key: key, buttonTitle: String(localized: "Done")) {
                    app.keys.acknowledgeRecoveryKey()
                    self.key = nil
                    dismiss()
                }
                .padding(.vertical, 16)
                .interactiveDismissDisabled()
            } else {
                VStack(spacing: 0) {
                    Text("A new key replaces the old one. The old key stops working.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.top, 12)
                    VerifyPasscodeStage(model: model) { _ in generate() }
                }
            }
        }
        .vaultPage()
        .overlay { if busy { ProgressView().tint(.white) } }
        .navigationTitle(Text("New Recovery Key"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(key != nil)
    }

    private func generate() {
        let keys = app.keys
        let unlocked = model.keys
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try keys.regenerateRecoveryKey(keys: unlocked) }
            }.value
            busy = false
            switch result {
            case .success(let new): key = new
            case .failure:
                model.settingsNotice = String(localized: "A new recovery key couldn't be made. Your old one still works.")
                dismiss()
            }
        }
    }
}

struct EraseFlow: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    @State private var verified = false

    var body: some View {
        Group {
            if verified {
                VStack(spacing: 20) {
                    Spacer()
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(Theme.danger)
                    StepHeader(title: String(localized: "Erase everything?"),
                               subtitle: String(localized: "Every file, folder, key and setting in the vault is deleted from this iPhone. This can't be undone."))
                    Spacer()
                    Button(role: .destructive) {
                        app.eraseEverything()
                    } label: {
                        Text("Erase Vault")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .frame(height: 54)
                            .foregroundStyle(.white)
                            .background(Theme.danger, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .accessibilityIdentifier("erase.confirm")
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
            } else {
                VerifyPasscodeStage(model: model) { _ in verified = true }
            }
        }
        .vaultPage()
        .navigationTitle(Text("Erase Vault"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct HowItWorksView: View {
    var body: some View {
        List {
            row("equal.square", String(localized: "Hidden behind a calculator"),
                String(localized: "The app opens as a working calculator. Your secret code followed by = opens the lock screen."))
            row("lock.shield", String(localized: "Encrypted on this iPhone"),
                String(localized: "Every file, thumbnail and file name is encrypted with AES-256. The key is protected by your passcode and this iPhone's Secure Enclave, so a copy of the files is useless anywhere else."))
            row("icloud.slash", String(localized: "Nowhere else"),
                String(localized: "Vault files are not in Photos, the Files app, iCloud or computer backups. Nothing is ever sent over the internet."))
            row("key", String(localized: "Recovery key"),
                String(localized: "Forgot your passcode? Tap \"Forgot passcode?\" on the lock screen. Forgot the secret code? Type the recovery key on the calculator and press =."))
            row("trash", String(localized: "Deleting the app"),
                String(localized: "Deleting the app, or erasing the iPhone, deletes the vault for good. Export anything you want to keep first."))
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle(Text("How It Works"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.vertical, 4)
    }
}
