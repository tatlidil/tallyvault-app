import SwiftUI

struct CalculatorView: View {
    @EnvironmentObject private var app: AppModel
    /// The static copy shown over the vault in the app switcher.
    var isCover = false

    var body: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 12
            let side: CGFloat = 18
            let keyWidth = max(1, (geo.size.width - side * 2 - spacing * 3) / 4)
            let keyHeight = max(1, min(keyWidth * 0.84, (geo.size.height - 220) / 5 - spacing))
            VStack(spacing: spacing) {
                Spacer(minLength: 0)
                display
                    .padding(.horizontal, side + 6)
                    .padding(.bottom, 8)
                ForEach(Self.rows.indices, id: \.self) { r in
                    HStack(spacing: spacing) {
                        ForEach(Self.rows[r], id: \.self) { key in
                            keyView(key, height: keyHeight)
                                .frame(width: key == .digit(0) ? keyWidth * 2 + spacing : keyWidth)
                        }
                    }
                }
            }
            .padding(.horizontal, side)
            .padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .allowsHitTesting(!isCover)
    }

    private var engine: CalculatorEngine { isCover ? CalculatorEngine() : app.calculator }

    private var display: some View {
        HStack {
            Spacer(minLength: 0)
            Text(engine.display)
                .font(.system(size: 88, weight: .light, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.35)
                .foregroundStyle(.white)
                .accessibilityIdentifier("calc.display")
                .accessibilityAction(named: Text("Delete last digit")) { app.press(.backspace) }
        }
        .frame(height: 110)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 24).onEnded { value in
            if abs(value.translation.width) > 40 && abs(value.translation.height) < 60 {
                app.press(.backspace)
            }
        })
    }

    static let rows: [[CalcKey]] = [
        [.clear, .negate, .percent, .op(.divide)],
        [.digit(7), .digit(8), .digit(9), .op(.multiply)],
        [.digit(4), .digit(5), .digit(6), .op(.subtract)],
        [.digit(1), .digit(2), .digit(3), .op(.add)],
        [.digit(0), .decimal, .equals],
    ]

    @ViewBuilder
    private func keyView(_ key: CalcKey, height: CGFloat) -> some View {
        let style = style(for: key)
        PadKey(fill: style.fill, ink: style.ink, height: height, action: { app.press(key) }) {
            label(for: key)
                .frame(maxWidth: .infinity, alignment: key == .digit(0) ? .leading : .center)
                .padding(.leading, key == .digit(0) ? height * 0.42 : 0)
        }
        .accessibilityIdentifier(Self.identifier(key))
        .accessibilityLabel(key == .clear ? Text(engine.showsAllClear ? "All clear" : "Clear") : Self.spoken(key))
    }

    private func style(for key: CalcKey) -> (fill: Color, ink: Color) {
        switch key {
        case .op(let op):
            return engine.highlightedOp == op ? (.white, Theme.accentInk) : (Theme.accent, Theme.accentInk)
        case .equals:
            return (Theme.accent, Theme.accentInk)
        case .clear, .negate, .percent:
            return (Theme.function, .white)
        default:
            return (Theme.raised, .white)
        }
    }

    @ViewBuilder
    private func label(for key: CalcKey) -> some View {
        let symbolSize = height(for: key)
        switch key {
        case .digit(let d): Text("\(d)").font(.system(size: 34, weight: .regular, design: .rounded))
        case .decimal: Text(engine.locale.decimalSeparator ?? ".").font(.system(size: 34, weight: .medium, design: .rounded))
        case .clear: Text(engine.showsAllClear ? "AC" : "C").font(.system(size: 26, weight: .medium, design: .rounded))
        case .negate: Image(systemName: "plus.forwardslash.minus").font(.system(size: symbolSize, weight: .medium))
        case .percent: Image(systemName: "percent").font(.system(size: symbolSize, weight: .medium))
        case .op(.add): Image(systemName: "plus").font(.system(size: symbolSize, weight: .semibold))
        case .op(.subtract): Image(systemName: "minus").font(.system(size: symbolSize, weight: .semibold))
        case .op(.multiply): Image(systemName: "multiply").font(.system(size: symbolSize, weight: .semibold))
        case .op(.divide): Image(systemName: "divide").font(.system(size: symbolSize, weight: .semibold))
        case .equals: Image(systemName: "equal").font(.system(size: symbolSize, weight: .semibold))
        case .backspace: Image(systemName: "delete.left")
        }
    }

    private func height(for key: CalcKey) -> CGFloat { 26 }

    static func identifier(_ key: CalcKey) -> String {
        switch key {
        case .digit(let d): return "calc.\(d)"
        case .decimal: return "calc.decimal"
        case .op(.add): return "calc.add"
        case .op(.subtract): return "calc.subtract"
        case .op(.multiply): return "calc.multiply"
        case .op(.divide): return "calc.divide"
        case .equals: return "calc.equals"
        case .percent: return "calc.percent"
        case .negate: return "calc.negate"
        case .clear: return "calc.clear"
        case .backspace: return "calc.backspace"
        }
    }

    static func spoken(_ key: CalcKey) -> Text {
        switch key {
        case .digit(let d): return Text("\(d)")
        case .decimal: return Text("Decimal point")
        case .op(.add): return Text("Plus")
        case .op(.subtract): return Text("Minus")
        case .op(.multiply): return Text("Multiply")
        case .op(.divide): return Text("Divide")
        case .equals: return Text("Equals")
        case .percent: return Text("Percent")
        case .negate: return Text("Plus minus")
        case .clear: return Text("Clear")
        case .backspace: return Text("Delete")
        }
    }
}
