import SwiftUI
import UIKit

@main
struct TallyVaultApp: App {
    @StateObject private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .preferredColorScheme(.dark)
                // Fixed-height screens (keypads) stay usable at large sizes.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .onChange(of: scenePhase) { _, phase in
            app.scenePhaseChanged(phase)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var app: AppModel

    var body: some View {
        switch app.screen {
        case .onboarding:
            OnboardingView()
        case .calculator:
            CalculatorView()
        case .lock:
            LockView()
        case .recovery(let fromCalculator):
            RecoveryResetView(fromCalculator: fromCalculator)
        case .vault:
            if let vault = app.vault {
                VaultView(model: vault)
            } else {
                CalculatorView()
            }
        }
    }
}
