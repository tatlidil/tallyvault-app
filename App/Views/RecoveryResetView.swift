import SwiftUI

/// After unlocking with the recovery key: choose a new passcode, and a new
/// secret code when the old one was forgotten.
struct RecoveryResetView: View {
    @EnvironmentObject private var app: AppModel
    let fromCalculator: Bool
    @State private var newCode: String?
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(String(localized: "Cancel")) { app.cancelToCalculator() }
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("reset.cancel")
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
            if fromCalculator && newCode == nil {
                NewSecretCodeStep(title: String(localized: "Choose a new secret code")) { newCode = $0 }
            } else {
                NewPasscodeStep(title: String(localized: "Choose a new passcode"), secretCode: newCode,
                                matchesSecretCode: { newCode == nil && app.keys.matchesTrigger($0) }) { passcode, kind in
                    apply(passcode, kind)
                }
            }
        }
        .padding(.bottom, 16)
        .vaultPage()
        .overlay { if busy { ProgressView().tint(.white).controlSize(.large) } }
        .alert(String(localized: "Something went wrong"), isPresented: $failed) {
            Button(String(localized: "OK")) {}
        }
    }

    private func apply(_ passcode: String, _ kind: PasscodeKind) {
        guard let recovered = app.recoveredKeys else { return app.cancelToCalculator() }
        busy = true
        let keys = app.keys
        let code = newCode
        let generation = app.generation
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    // Passcode first: if it fails, nothing has changed yet.
                    let unlocked = try keys.resetAfterRecovery(passcode: passcode, kind: kind, keys: recovered)
                    if let code { try keys.changeTrigger(code) }
                    return unlocked
                }
            }.value
            busy = false
            guard app.generation == generation else { return }
            switch result {
            case .success(let unlocked): await app.finishRecovery(unlocked)
            case .failure: failed = true
            }
        }
    }
}
