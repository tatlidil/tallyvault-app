import SwiftUI

/// PIN pad with dots, or a password field, depending on the vault's kind.
struct PasscodeInput: View {
    let kind: PasscodeKind
    @Binding var text: String
    var enabled = true
    var shake = 0
    var submitTitle = String(localized: "Unlock")
    var accessory: AnyView? = nil
    let onSubmit: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        switch kind {
        case .pin:
            VStack(spacing: 34) {
                PinDots(count: KeyVault.pinLength, filled: text.count, shake: shake)
                DigitPad(enabled: enabled, onDigit: { d in
                    guard text.count < KeyVault.pinLength else { return }
                    text.append(String(d))
                    if text.count == KeyVault.pinLength { onSubmit(text) }
                }, onDelete: {
                    if !text.isEmpty { text.removeLast() }
                }, accessory: accessory)
            }
        case .password:
            VStack(spacing: 16) {
                SecureField(String(localized: "Password"), text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .privacySensitive()
                    .submitLabel(.go)
                    .focused($focused)
                    .onSubmit {
                        if enabled && !text.isEmpty { onSubmit(text) }
                        // Keep the keyboard up for the next entry (confirm, retry).
                        DispatchQueue.main.async { focused = true }
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 54)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .modifier(Shake(animatableData: CGFloat(shake)))
                    .accessibilityIdentifier("password.field")
                    .disabled(!enabled)
                PrimaryButton(title: submitTitle, enabled: enabled && !text.isEmpty) {
                    onSubmit(text)
                    focused = true
                }
                    .accessibilityIdentifier("password.submit")
                if let accessory { accessory.frame(height: 54) }
            }
            .onAppear { focused = true }
            .onChange(of: enabled) { _, isEnabled in if isEnabled { focused = true } }
        }
    }
}
