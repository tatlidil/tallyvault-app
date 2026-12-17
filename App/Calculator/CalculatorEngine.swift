import Foundation

enum CalcKey: Hashable {
    case digit(Int)
    case decimal
    case op(CalcOp)
    case equals
    case percent
    case negate
    case clear
    case backspace
}

enum CalcOp: Hashable {
    case add, subtract, multiply, divide
}

/// A four-function calculator that follows the order of operations like the
/// iPhone's (2 + 3 × 4 = 14), using `Decimal`, so 0.1 + 0.2 is exactly 0.3.
///
/// It also remembers the digits typed since the last non-digit key
/// (`rawDigits`). When "=" is pressed with no operation pending, that raw
/// sequence is handed back so the app can compare it with the secret code.
struct CalculatorEngine {
    static let maxDigits = 9
    static let maxRawDigits = 32

    private(set) var isError = false
    private var typed: String?            // what the user is typing, e.g. "-12.50"
    private var value: Decimal = 0        // shown when not typing
    private var hasEntry = false          // the shown number is a fresh operand
    private var sumAcc: Decimal?          // left side of a pending + or −
    private var sumOp: CalcOp?
    private var prodAcc: Decimal?         // left side of a pending × or ÷
    private var prodOp: CalcOp?
    private var lastOp: CalcOp?
    private var lastOperand: Decimal?
    private(set) var rawDigits = ""

    var locale: Locale = .current

    var current: Decimal {
        if let typed { return Decimal(string: typed, locale: Locale(identifier: "en_US_POSIX")) ?? 0 }
        return value
    }

    /// The operator to highlight (chosen, waiting for the second number).
    var highlightedOp: CalcOp? { hasEntry ? nil : (prodOp ?? sumOp) }

    private var hasPending: Bool { sumOp != nil || prodOp != nil }

    /// "C" clears the current entry, "AC" clears everything.
    var showsAllClear: Bool { typed == nil || typed == "0" }

    var display: String {
        if isError { return String(localized: "Error") }
        if let typed { return Self.formatTyped(typed, locale: locale) }
        return Self.format(value, locale: locale)
    }

    /// Returns the raw digit sequence when "=" ends a plain number entry.
    @discardableResult
    mutating func press(_ key: CalcKey) -> String? {
        if isError && key != .clear {
            reset()
            if case .digit = key {} else if key != .decimal { return nil }
        }
        switch key {
        case .digit(let d):
            guard (0...9).contains(d) else { return nil }
            if rawDigits.count < Self.maxRawDigits { rawDigits.append(String(d)) }
            inputDigit(d)
            return nil
        case .decimal:
            rawDigits = ""
            if typed == nil { startTyping() ; typed = "0." }
            else if !(typed!.contains(".")) { typed! += "." }
            return nil
        case .op(let op):
            rawDigits = ""
            applyOperator(op)
            return nil
        case .equals:
            // Only a plain run of digits counts (no operator, sign or point).
            let plainDigits = typed.map { !$0.isEmpty && $0.allSatisfy(\.isNumber) } ?? false
            let candidate = (!hasPending && plainDigits && !rawDigits.isEmpty) ? rawDigits : nil
            rawDigits = ""
            equals()
            return candidate
        case .percent:
            rawDigits = ""
            var v = current
            if prodOp == nil, let acc = sumAcc, sumOp != nil {
                v = acc * v / 100
            } else {
                v = v / 100
            }
            show(v)
            return nil
        case .negate:
            rawDigits = ""
            if var t = typed {
                if t.hasPrefix("-") { t.removeFirst() } else { t = "-" + t }
                typed = t
            } else if hasEntry || !hasPending {
                show(-value)
            } else {
                // Operator chosen, no second number yet: start "-0".
                startTyping()
                typed = "-0"
            }
            return nil
        case .clear:
            rawDigits = ""
            if isError || showsAllClear {
                reset()
            } else {
                // "C": clear only the number being typed; the operation stays.
                typed = "0"
            }
            return nil
        case .backspace:
            guard var t = typed else { return nil }
            t.removeLast()
            if t.isEmpty || t == "-" { t = "0" }
            typed = t
            if !rawDigits.isEmpty { rawDigits.removeLast() }
            // Keep the code in step with what's on screen (e.g. after
            // deleting a decimal point, "1" + "234" must read as 1234).
            if t == "0" {
                rawDigits = ""
            } else if t.allSatisfy(\.isNumber), !rawDigits.hasSuffix(t) {
                rawDigits = t
            }
            return nil
        }
    }

    mutating func reset() {
        self = CalculatorEngine(locale: locale)
    }

    init(locale: Locale = .current) {
        self.locale = locale
    }

    // MARK: Private

    private mutating func startTyping() {
        if !hasPending && !hasEntry {
            // A new calculation after "=": forget the old result.
            lastOp = nil
            lastOperand = nil
        }
        typed = "0"
        hasEntry = true
    }

    private mutating func inputDigit(_ d: Int) {
        if typed == nil { startTyping() }
        guard var t = typed else { return }
        let digitCount = t.filter(\.isNumber).count
        if t == "0" { t = String(d) }
        else if t == "-0" { t = "-" + String(d) }
        else if digitCount < Self.maxDigits { t += String(d) }
        typed = t
    }

    private static func isHigh(_ op: CalcOp) -> Bool { op == .multiply || op == .divide }

    private mutating func applyOperator(_ op: CalcOp) {
        defer {
            hasEntry = false
            lastOp = nil
            lastOperand = nil
        }
        if !hasEntry && hasPending {
            replaceOperator(with: op)
            return
        }
        var x = current
        if Self.isHigh(op) {
            if let pOp = prodOp, let p = prodAcc {
                guard let r = Self.apply(pOp, p, x) else { return fail() }
                x = r
            }
            prodAcc = x
            prodOp = op
        } else {
            if let pOp = prodOp, let p = prodAcc {
                guard let r = Self.apply(pOp, p, x) else { return fail() }
                x = r
                prodAcc = nil
                prodOp = nil
            }
            if let sOp = sumOp, let s = sumAcc {
                guard let r = Self.apply(sOp, s, x) else { return fail() }
                x = r
            }
            sumAcc = x
            sumOp = op
        }
        show(x, asEntry: false)
    }

    /// Operator pressed right after another one: the new one replaces it.
    private mutating func replaceOperator(with op: CalcOp) {
        if prodOp != nil {
            if Self.isHigh(op) {
                prodOp = op
            } else {
                var x = prodAcc ?? 0
                if let sOp = sumOp, let s = sumAcc {
                    guard let r = Self.apply(sOp, s, x) else { return fail() }
                    x = r
                }
                prodAcc = nil
                prodOp = nil
                sumAcc = x
                sumOp = op
                show(x, asEntry: false)
            }
        } else if Self.isHigh(op) {
            prodAcc = sumAcc
            prodOp = op
            sumAcc = nil
            sumOp = nil
        } else {
            sumOp = op
        }
    }

    private mutating func equals() {
        if hasPending {
            var x = hasEntry ? current : (prodOp != nil ? (prodAcc ?? 0) : (sumAcc ?? 0))
            if let pOp = prodOp, let p = prodAcc {
                lastOp = pOp
                lastOperand = x
                guard let r = Self.apply(pOp, p, x) else { return fail() }
                x = r
            } else {
                lastOp = sumOp
                lastOperand = x
            }
            if let sOp = sumOp, let s = sumAcc {
                guard let r = Self.apply(sOp, s, x) else { return fail() }
                x = r
            }
            sumAcc = nil
            sumOp = nil
            prodAcc = nil
            prodOp = nil
            show(x, asEntry: false)
        } else if let op = lastOp, let operand = lastOperand {
            guard let result = Self.apply(op, current, operand) else { return fail() }
            show(result, asEntry: false)
        } else {
            show(current, asEntry: false)
        }
    }

    private mutating func show(_ v: Decimal, asEntry: Bool = true) {
        typed = nil
        value = v
        hasEntry = asEntry
    }

    private mutating func fail() {
        reset()
        isError = true
    }

    static func apply(_ op: CalcOp, _ a: Decimal, _ b: Decimal) -> Decimal? {
        let result: Decimal
        switch op {
        case .add: result = a + b
        case .subtract: result = a - b
        case .multiply: result = a * b
        case .divide:
            guard b != 0 else { return nil }
            result = a / b
        }
        guard !result.isNaN, abs(result) < Decimal(sign: .plus, exponent: 100, significand: 1) else { return nil }
        return result
    }

    // MARK: Formatting

    static func format(_ v: Decimal, locale: Locale) -> String {
        if v.isZero { return "0" }
        let number = NSDecimalNumber(decimal: v)
        let magnitude = abs(number.doubleValue)
        let formatter = NumberFormatter()
        formatter.locale = locale
        if magnitude >= 1e9 || magnitude < 1e-8 {
            formatter.numberStyle = .scientific
            formatter.usesSignificantDigits = true
            formatter.maximumSignificantDigits = 6
            formatter.exponentSymbol = "e"
        } else {
            formatter.numberStyle = .decimal
            formatter.usesSignificantDigits = true
            formatter.maximumSignificantDigits = maxDigits
            formatter.roundingMode = .halfUp
        }
        return formatter.string(from: number) ?? "0"
    }

    /// Groups what the user typed without changing it ("1234.50" → "1,234.50").
    static func formatTyped(_ s: String, locale: Locale) -> String {
        var text = s
        let negative = text.hasPrefix("-")
        if negative { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let integer = String(parts.first ?? "0")
        let groupSep = locale.groupingSeparator ?? ","
        var grouped = ""
        for (i, ch) in integer.reversed().enumerated() {
            if i > 0 && i % 3 == 0 { grouped.insert(contentsOf: groupSep, at: grouped.startIndex) }
            grouped.insert(ch, at: grouped.startIndex)
        }
        var out = grouped
        if parts.count > 1 { out += (locale.decimalSeparator ?? ".") + parts[1] }
        return (negative ? "-" : "") + out
    }
}
