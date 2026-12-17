import XCTest
@testable import TallyVault

final class CalculatorEngineTests: XCTestCase {
    private var engine = CalculatorEngine(locale: Locale(identifier: "en_US"))

    override func setUp() {
        engine = CalculatorEngine(locale: Locale(identifier: "en_US"))
    }

    @discardableResult
    private func type(_ keys: String) -> String? {
        var last: String?
        for ch in keys {
            let key: CalcKey
            switch ch {
            case "0"..."9": key = .digit(Int(String(ch))!)
            case ".": key = .decimal
            case "+": key = .op(.add)
            case "-": key = .op(.subtract)
            case "*": key = .op(.multiply)
            case "/": key = .op(.divide)
            case "=": key = .equals
            case "%": key = .percent
            case "n": key = .negate
            case "c": key = .clear
            case "<": key = .backspace
            default: fatalError("bad key \(ch)")
            }
            last = engine.press(key)
        }
        return last
    }

    func testBasicOperations() {
        type("12+7="); XCTAssertEqual(engine.display, "19")
        engine.reset(); type("9-12="); XCTAssertEqual(engine.display, "-3")
        engine.reset(); type("6*7="); XCTAssertEqual(engine.display, "42")
        engine.reset(); type("1/4="); XCTAssertEqual(engine.display, "0.25")
    }

    func testDecimalIsExact() {
        type(".1+.2=")
        XCTAssertEqual(engine.display, "0.3")
        XCTAssertEqual(engine.current, Decimal(string: "0.3"))
    }

    func testOrderOfOperations() {
        type("2+3*4=")
        XCTAssertEqual(engine.display, "14")
        engine.reset(); type("2*3+4=")
        XCTAssertEqual(engine.display, "10")
        engine.reset(); type("6/2*3=")
        XCTAssertEqual(engine.display, "9")
        engine.reset(); type("1+2*3*4-5=")
        XCTAssertEqual(engine.display, "20")
        engine.reset(); type("10-2-3=")
        XCTAssertEqual(engine.display, "5")
    }

    func testIntermediateDisplay() {
        type("2+3*4+")
        XCTAssertEqual(engine.display, "14")
        XCTAssertEqual(engine.highlightedOp, .add)
    }

    func testRepeatedEqualsAfterPrecedence() {
        type("2+3*4==")
        XCTAssertEqual(engine.display, "56")
    }

    func testReplacingHighWithLowOperator() {
        type("2+3*-1=")
        XCTAssertEqual(engine.display, "4")
        engine.reset(); type("2+*3=")
        XCTAssertEqual(engine.display, "6")
    }

    func testRepeatedEquals() {
        type("2+3===")
        XCTAssertEqual(engine.display, "11")
    }

    func testOperandReuseWhenNoSecondNumber() {
        type("5+=")
        XCTAssertEqual(engine.display, "10")
    }

    func testOperatorReplacement() {
        type("8+-3=")
        XCTAssertEqual(engine.display, "5")
    }

    func testPercent() {
        type("50+10%=")
        XCTAssertEqual(engine.display, "55")
        engine.reset()
        type("25%")
        XCTAssertEqual(engine.display, "0.25")
        engine.reset()
        type("200*10%=")
        XCTAssertEqual(engine.display, "20")
    }

    func testNegate() {
        type("5n")
        XCTAssertEqual(engine.display, "-5")
        type("+8=")
        XCTAssertEqual(engine.display, "3")
    }

    func testDivideByZeroShowsErrorAndRecovers() {
        type("7/0=")
        XCTAssertTrue(engine.isError)
        XCTAssertEqual(engine.display, "Error")
        type("3+1=")
        XCTAssertFalse(engine.isError)
        XCTAssertEqual(engine.display, "4")
    }

    func testClearAndAllClear() {
        type("12+34")
        XCTAssertFalse(engine.showsAllClear)
        type("c")
        XCTAssertEqual(engine.display, "0")
        XCTAssertTrue(engine.showsAllClear)
        type("5=")
        XCTAssertEqual(engine.display, "17")
        type("c")
        XCTAssertEqual(engine.display, "0")
    }

    func testBackspace() {
        type("123<")
        XCTAssertEqual(engine.display, "12")
        type("<<<")
        XCTAssertEqual(engine.display, "0")
    }

    func testDigitLimitAndGrouping() {
        type("12345678901")
        XCTAssertEqual(engine.display, "123,456,789")
    }

    func testTypedDecimalKeepsTrailingZeros() {
        type("1.50")
        XCTAssertEqual(engine.display, "1.50")
    }

    func testLargeResultsUseScientific() {
        type("999999999*999999999=")
        XCTAssertTrue(engine.display.contains("e"), engine.display)
    }

    func testRepeatingDecimalRounds() {
        type("2/3=")
        XCTAssertEqual(engine.display, "0.666666667")
    }

    func testOtherLocaleSeparators() {
        engine = CalculatorEngine(locale: Locale(identifier: "tr_TR"))
        type("1234.5")
        XCTAssertEqual(engine.display, "1.234,5")
    }

    // MARK: Secret code detection

    func testEqualsReturnsTypedDigits() {
        XCTAssertEqual(type("77777="), "77777")
    }

    func testEqualsAfterOperatorReturnsNothing() {
        XCTAssertNil(type("5+77777="))
    }

    func testCodeAfterPreviousResultStillDetected() {
        type("2+2=")
        XCTAssertEqual(type("77777="), "77777")
    }

    func testRawDigitsKeepLeadingZerosAndDigitsPastDisplayLimit() {
        let recovery = "012345678901234567890123"
        XCTAssertEqual(type(recovery + "="), recovery)
    }

    func testDecimalPointBreaksCode() {
        XCTAssertNil(type("777.77="))
    }

    func testBackspaceEditsCode() {
        XCTAssertEqual(type("77778<7="), "77777")
    }

    func testDeletingDecimalPointKeepsCodeInStep() {
        XCTAssertEqual(type("1.<234="), "1234")
        engine.reset()
        XCTAssertEqual(type("5.<2580="), "52580")
        engine.reset()
        XCTAssertEqual(type("0<77777="), "77777")
    }

    func testClearResetsCode() {
        XCTAssertEqual(type("123c77777="), "77777")
    }
}
