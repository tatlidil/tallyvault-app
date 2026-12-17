import SwiftUI
import UIKit

/// The home-screen icons the app can switch between. All of them are
/// calculators, so the disguise holds whichever one is picked.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case mint, graphite, keypad, light

    var id: String { rawValue }

    /// Alternate icon set name; nil is the main icon.
    var iconName: String? {
        switch self {
        case .mint: return nil
        case .graphite: return "AppIcon-Graphite"
        case .keypad: return "AppIcon-Keypad"
        case .light: return "AppIcon-Light"
        }
    }

    var preview: String {
        switch self {
        case .mint: return "IconPreview-Mint"
        case .graphite: return "IconPreview-Graphite"
        case .keypad: return "IconPreview-Keypad"
        case .light: return "IconPreview-Light"
        }
    }

    var title: String {
        switch self {
        case .mint: return String(localized: "Mint")
        case .graphite: return String(localized: "Graphite")
        case .keypad: return String(localized: "Keypad")
        case .light: return String(localized: "Light")
        }
    }

    static var current: AppIconChoice {
        let name = UIApplication.shared.alternateIconName
        return allCases.first { $0.iconName == name } ?? .mint
    }
}

struct AppIconView: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var model: VaultModel
    @Binding var current: AppIconChoice
    @State private var busy = false

    var body: some View {
        List {
            Section {
                ForEach(AppIconChoice.allCases) { choice in
                    Button { pick(choice) } label: {
                        HStack(spacing: 14) {
                            Image(choice.preview)
                                .resizable()
                                .frame(width: 60, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 13.4, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 13.4, style: .continuous)
                                    .stroke(.white.opacity(0.12), lineWidth: 0.5))
                            Text(choice.title).foregroundStyle(.white)
                            Spacer()
                            if choice == current {
                                Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("icon.\(choice.rawValue)")
                    .accessibilityAddTraits(choice == current ? .isSelected : [])
                }
            } footer: {
                Text("The name under the icon stays \"Calc\". iOS shows a short notice when the icon changes.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle(Text("App Icon"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func pick(_ choice: AppIconChoice) {
        guard choice != current, UIApplication.shared.supportsAlternateIcons, !busy else { return }
        busy = true
        // The system notice makes the app inactive for a moment; don't cover
        // the vault with the calculator for it.
        app.authInProgress = true
        UIApplication.shared.setAlternateIconName(choice.iconName) { error in
            Task { @MainActor in
                app.authInProgress = false
                busy = false
                if error == nil {
                    current = choice
                } else {
                    current = AppIconChoice.current
                    model.settingsNotice = String(localized: "The icon couldn't be changed. Please try again.")
                }
            }
        }
    }
}
