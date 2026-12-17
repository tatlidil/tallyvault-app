import SwiftUI
import UIKit

enum Theme {
    static let background = Color(red: 0.055, green: 0.063, blue: 0.075)
    static let surface = Color(red: 0.105, green: 0.118, blue: 0.137)
    static let raised = Color(red: 0.16, green: 0.173, blue: 0.196)
    static let function = Color(red: 0.27, green: 0.29, blue: 0.32)
    static let accent = Color(red: 0.36, green: 0.86, blue: 0.72)
    static let accentInk = Color(red: 0.02, green: 0.12, blue: 0.10)
    static let secondaryText = Color.white.opacity(0.58)
    static let danger = Color(red: 1.0, green: 0.42, blue: 0.42)

    static func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }

    static func errorHaptic() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}

/// Rounded key used by the calculator and every number pad.
struct PadKey<Label: View>: View {
    var fill: Color = Theme.raised
    var ink: Color = .white
    var height: CGFloat = 72
    var action: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button {
            Theme.haptic()
            action()
        } label: {
            label()
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .foregroundStyle(ink)
                .background(fill, in: RoundedRectangle(cornerRadius: height * 0.3, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: height * 0.3, style: .continuous))
        }
        .buttonStyle(PressStyle())
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? 0.12 : 0)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct PrimaryButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .foregroundStyle(enabled ? Theme.accentInk : Theme.secondaryText)
                .background(enabled ? Theme.accent : Theme.raised,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
    }
}

/// 0–9 pad with delete. Used for PINs, secret codes and recovery keys.
struct DigitPad: View {
    var keyHeight: CGFloat = 64
    /// Accessibility id prefix ("pad.7"); a pad shown over another uses its own.
    var idPrefix = "pad"
    var enabled = true
    let onDigit: (Int) -> Void
    let onDelete: () -> Void
    var accessory: AnyView? = nil

    var body: some View {
        let rows = [[1, 2, 3], [4, 5, 6], [7, 8, 9]]
        VStack(spacing: 12) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 12) {
                    ForEach(row, id: \.self) { d in digit(d) }
                }
            }
            HStack(spacing: 12) {
                // Stays usable while the digits are paused (e.g. Face ID).
                if let accessory {
                    accessory.frame(maxWidth: .infinity).frame(height: keyHeight)
                } else {
                    Color.clear.frame(maxWidth: .infinity).frame(height: keyHeight)
                }
                digit(0)
                PadKey(fill: .clear, height: keyHeight, action: onDelete) {
                    Image(systemName: "delete.left").font(.title2)
                }
                .accessibilityLabel(Text("Delete"))
                .accessibilityIdentifier("\(idPrefix).delete")
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.4)
            }
        }
    }

    private func digit(_ d: Int) -> some View {
        PadKey(height: keyHeight, action: { onDigit(d) }) {
            Text("\(d)").font(.system(size: 30, weight: .regular, design: .rounded))
        }
        .accessibilityIdentifier("\(idPrefix).\(d)")
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }
}

/// Filled / empty dots for a fixed-length PIN.
struct PinDots: View {
    let count: Int
    let filled: Int
    var shake = 0

    var body: some View {
        HStack(spacing: 16) {
            ForEach(0..<count, id: \.self) { i in
                Circle()
                    .fill(i < filled ? Theme.accent : Color.clear)
                    .overlay(Circle().stroke(i < filled ? Theme.accent : Theme.secondaryText, lineWidth: 1.5))
                    .frame(width: 14, height: 14)
            }
        }
        .modifier(Shake(animatableData: CGFloat(shake)))
        .accessibilityElement()
        .accessibilityLabel(Text("\(filled) of \(count) digits entered"))
        .accessibilityIdentifier("pin.dots")
    }
}

struct Shake: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 10 * sin(animatableData * .pi * 4), y: 0))
    }
}

extension View {
    /// Dark full-screen page background.
    func vaultPage() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background.ignoresSafeArea())
    }
}

enum Format {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded(.up))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
