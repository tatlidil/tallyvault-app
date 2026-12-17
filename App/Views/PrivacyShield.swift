import SwiftUI
import UIKit

/// A window above everything else in the app (sheets, the full-screen
/// viewer, the share sheet, the camera). It shows the calculator while the
/// app is inactive, so the app switcher snapshot never contains the vault,
/// and a notice while the screen is recorded or mirrored.
@MainActor
final class PrivacyShield {
    enum Kind: Equatable {
        case calculator
        case recording
    }

    private var window: UIWindow?
    private var kind: Kind?

    func show(_ kind: Kind, app: AppModel) {
        guard self.kind != kind || window == nil else { return }
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState != .unattached }) ?? UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        let host = UIHostingController(rootView: ShieldView(kind: kind).environmentObject(app))
        host.view.backgroundColor = UIColor(Theme.background)
        let window = self.window ?? UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = host
        window.isHidden = false
        self.window = window
        self.kind = kind
    }

    func hide() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        kind = nil
    }
}

private struct ShieldView: View {
    let kind: PrivacyShield.Kind

    var body: some View {
        switch kind {
        case .calculator:
            CalculatorView(isCover: true)
        case .recording:
            ZStack {
                Theme.background.ignoresSafeArea()
                VStack(spacing: 12) {
                    Image(systemName: "eye.slash").font(.largeTitle)
                    Text("Hidden while the screen is being recorded or shared.")
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 40)
                }
                .foregroundStyle(Theme.secondaryText)
            }
            .accessibilityIdentifier("shield.recording")
        }
    }
}
