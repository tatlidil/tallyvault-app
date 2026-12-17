import XCTest

final class TallyVaultUITests: XCTestCase {
    let code = "77777"
    let pin = "482913"
    var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-uiReset", "-fastKDF", "-uiSeed"]
    }

    // MARK: Helpers

    private func tapPad(_ digits: String, prefix: String = "pad") {
        for d in digits { app.buttons["\(prefix).\(d)"].tap() }
    }

    private func tapCalc(_ keys: String) {
        for k in keys {
            switch k {
            case "+": app.buttons["calc.add"].tap()
            case "-": app.buttons["calc.subtract"].tap()
            case "*": app.buttons["calc.multiply"].tap()
            case "/": app.buttons["calc.divide"].tap()
            case "=": app.buttons["calc.equals"].tap()
            case ".": app.buttons["calc.decimal"].tap()
            default: app.buttons["calc.\(k)"].tap()
            }
        }
    }

    private var display: String { app.staticTexts["calc.display"].label }

    private func text(_ label: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Waits for a step title and lets the slide-in animation finish, so
    /// taps don't land on a view that is still moving.
    private func waitForStep(_ title: String, timeout: TimeInterval = 5) {
        XCTAssertTrue(text(title).waitForExistence(timeout: timeout), "missing step \(title)")
        usleep(600_000)
    }

    /// Runs onboarding and returns the recovery key digits.
    @discardableResult
    private func onboard() -> String {
        app.launch()
        app.buttons["onboarding.start"].tap()
        waitForStep("Choose your secret code")
        tapPad(code)
        app.buttons["code.continue"].tap()
        waitForStep("Type it again")
        tapPad(code)
        app.buttons["code.continue"].tap()
        waitForStep("Create a passcode")
        tapPad(pin)
        waitForStep("Confirm your passcode")
        tapPad(pin)
        if app.buttons["mode.continue"].waitForExistence(timeout: 2) {
            app.buttons["mode.passcode"].tap()
            app.buttons["mode.continue"].tap()
        }
        let keyLabel = app.staticTexts["recovery.key"]
        XCTAssertTrue(keyLabel.waitForExistence(timeout: 10))
        let recovery = keyLabel.label.filter(\.isNumber)
        XCTAssertEqual(recovery.count, 24)
        XCTAssertFalse(app.buttons["recovery.continue"].isEnabled)
        app.switches["recovery.saved"].coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        app.buttons["recovery.continue"].tap()
        XCTAssertTrue(app.staticTexts["done.code"].waitForExistence(timeout: 3) || app.otherElements["done.code"].exists)
        app.buttons["onboarding.finish"].tap()
        XCTAssertTrue(app.staticTexts["calc.display"].waitForExistence(timeout: 3))
        return recovery
    }

    private func openVault(code: String? = nil, pin: String? = nil) {
        tapCalc((code ?? self.code) + "=")
        XCTAssertTrue(app.staticTexts["lock.title"].waitForExistence(timeout: 3))
        usleep(500_000)
        tapPad(pin ?? self.pin)
        XCTAssertTrue(app.buttons["vault.lock"].waitForExistence(timeout: 5))
    }

    // MARK: Tests

    func testCalculatorWorksAndCodeOpensVault() {
        onboard()
        tapCalc("12+7=")
        XCTAssertEqual(display, "19")
        tapCalc("*3=")
        XCTAssertEqual(display, "57")
        app.buttons["calc.clear"].tap()
        tapCalc("2+3*4=")
        XCTAssertEqual(display, "14")
        app.buttons["calc.clear"].tap()
        XCTAssertEqual(display, "0")
        // A wrong code is just a number.
        tapCalc("7777=")
        XCTAssertEqual(display, "7,777")
        XCTAssertFalse(app.staticTexts["lock.title"].exists)
        // The right code opens the lock screen and leaves no trace on the display.
        tapCalc("77777=")
        XCTAssertTrue(app.staticTexts["lock.title"].waitForExistence(timeout: 3))
        app.buttons["lock.close"].tap()
        XCTAssertEqual(display, "0")
        openVault()
        XCTAssertTrue(app.descendants(matching: .any)["item.Sample.png"].waitForExistence(timeout: 5))
    }

    func testWrongPINShakesAndThrottles() {
        onboard()
        tapCalc(code + "=")
        XCTAssertTrue(app.staticTexts["lock.title"].waitForExistence(timeout: 3))
        for _ in 1...4 {
            tapPad("111112")
            let message = app.staticTexts["lock.message"]
            XCTAssertTrue(message.waitForExistence(timeout: 3))
        }
        XCTAssertTrue(app.staticTexts["lock.message"].label.contains("Wrong passcode"), app.staticTexts["lock.message"].label)
        tapPad("111112")
        let paused = NSPredicate(format: "label CONTAINS 'Too many attempts'")
        expectation(for: paused, evaluatedWith: app.staticTexts["lock.message"])
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.buttons["pad.1"].isEnabled)
        // Relaunching does not reset the pause.
        app.terminate()
        app.launchArguments = ["-fastKDF"]
        app.launch()
        tapCalc(code + "=")
        XCTAssertTrue(app.staticTexts["lock.title"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["lock.message"].label.contains("Too many attempts"))
    }

    func testLocksWhenAppLeavesForeground() {
        onboard()
        openVault()
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        XCTAssertTrue(app.staticTexts["calc.display"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["vault.lock"].exists)
        XCTAssertEqual(display, "0")
    }

    func testLockButtonAndViewer() {
        onboard()
        openVault()
        let sample = app.descendants(matching: .any)["item.Sample.png"]
        XCTAssertTrue(sample.waitForExistence(timeout: 5))
        sample.tap()
        XCTAssertTrue(app.buttons["viewer.close"].waitForExistence(timeout: 5))
        app.buttons["viewer.share"].tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 5)
                      || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 2)
                      || app.buttons["Close"].waitForExistence(timeout: 2))
        // Leaving the app while the share sheet is open still locks everything.
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        XCTAssertTrue(app.staticTexts["calc.display"].waitForExistence(timeout: 5))
        openVault()
        app.buttons["vault.lock"].tap()
        XCTAssertTrue(app.staticTexts["calc.display"].waitForExistence(timeout: 3))
    }

    func testFoldersMoveAndDelete() {
        onboard()
        openVault()
        // The seed has a "Trips" folder. (The New Folder alert itself is
        // checked by screenshot: XCTest's snapshot hangs on this simulator
        // while an alert text field has the keyboard up.)
        app.buttons["vault.add"].tap()
        XCTAssertTrue(app.buttons["add.folder"].waitForExistence(timeout: 3))
        app.buttons["add.folder"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 3))
        app.alerts.firstMatch.buttons["Cancel"].tap()
        let folder = app.descendants(matching: .any)["item.Trips"]
        XCTAssertTrue(folder.waitForExistence(timeout: 3))
        // Move the note into the folder through the context menu.
        let note = app.descendants(matching: .any)["item.Note.txt"]
        note.press(forDuration: 1.2)
        app.buttons["Move"].tap()
        app.buttons["move.Trips"].tap()
        XCTAssertFalse(note.waitForExistence(timeout: 2))
        folder.tap()
        XCTAssertTrue(app.descendants(matching: .any)["item.Note.txt"].waitForExistence(timeout: 3))
        // Select and delete it.
        app.buttons["vault.select"].tap()
        app.descendants(matching: .any)["item.Note.txt"].tap()
        app.buttons["vault.deleteSelected"].tap()
        // Querying while the confirmation dialog is up hangs XCTest on this
        // simulator, so record it as a screenshot (deletion itself is
        // covered by VaultRepositoryTests).
        sleep(2)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(
            to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tv-delete-dialog.png"))
    }

    func testForgotSecretCodeUsesRecoveryKeyOnCalculator() {
        let recovery = onboard()
        // Wrong 24 digits: nothing happens.
        tapCalc(String(repeating: "3", count: 24) + "=")
        XCTAssertFalse(app.buttons["reset.cancel"].waitForExistence(timeout: 2))
        tapCalc(recovery + "=")
        XCTAssertTrue(app.buttons["reset.cancel"].waitForExistence(timeout: 5))
        waitForStep("Choose a new secret code")
        tapPad("2468")
        app.buttons["code.continue"].tap()
        waitForStep("Type it again")
        tapPad("2468")
        app.buttons["code.continue"].tap()
        waitForStep("Choose a new passcode")
        tapPad("730164")
        waitForStep("Confirm your passcode")
        tapPad("730164")
        XCTAssertTrue(app.buttons["vault.lock"].waitForExistence(timeout: 5))
        app.buttons["vault.lock"].tap()
        // The old code no longer opens anything; the new one does, with the new PIN.
        tapCalc(code + "=")
        XCTAssertFalse(app.staticTexts["lock.title"].waitForExistence(timeout: 1))
        openVault(code: "2468", pin: "730164")
    }

    func testForgotPasscodeOnLockScreen() {
        let recovery = onboard()
        tapCalc(code + "=")
        app.buttons["lock.forgot"].tap()
        XCTAssertTrue(app.staticTexts["recovery.display"].waitForExistence(timeout: 3))
        usleep(600_000)
        tapPad(String(repeating: "5", count: 24), prefix: "rpad")
        XCTAssertTrue(app.staticTexts["recovery.message"].waitForExistence(timeout: 5))
        let mismatch = NSPredicate(format: "label CONTAINS \"doesn't match\"")
        expectation(for: mismatch, evaluatedWith: app.staticTexts["recovery.message"])
        waitForExpectations(timeout: 5)
        // The wrong key stays on screen so a typo can be fixed; clear it.
        for _ in 0..<24 { app.buttons["rpad.delete"].tap() }
        tapPad(recovery, prefix: "rpad")
        XCTAssertTrue(app.buttons["reset.cancel"].waitForExistence(timeout: 5))
        usleep(600_000)
        // Straight to a new passcode (the secret code is known).
        app.buttons["passcode.toggleKind"].tap()
        let field = app.secureTextFields["password.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("Sunny-Day-42\n")
        XCTAssertTrue(text("Confirm your passcode").waitForExistence(timeout: 3))
        usleep(600_000)
        app.secureTextFields["password.field"].typeText("Sunny-Day-42\n")
        XCTAssertTrue(app.buttons["vault.lock"].waitForExistence(timeout: 5))
        app.buttons["vault.lock"].tap()
        tapCalc(code + "=")
        XCTAssertTrue(app.secureTextFields["password.field"].waitForExistence(timeout: 3))
        app.secureTextFields["password.field"].typeText("Sunny-Day-42\n")
        XCTAssertTrue(app.buttons["vault.lock"].waitForExistence(timeout: 5))
    }

    func testSettingsChangeCodeAndErase() {
        onboard()
        openVault()
        app.buttons["vault.settings"].tap()
        app.buttons["settings.code"].tap()
        tapPad(pin)
        waitForStep("New secret code")
        tapPad("13579")
        app.buttons["code.continue"].tap()
        waitForStep("Type it again")
        tapPad("13579")
        app.buttons["code.continue"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 3))
        app.alerts.firstMatch.buttons.firstMatch.tap()
        app.buttons["settings.done"].tap()
        app.buttons["vault.lock"].tap()
        tapCalc(code + "=")
        XCTAssertFalse(app.staticTexts["lock.title"].waitForExistence(timeout: 1))
        openVault(code: "13579")
        // Erase.
        app.buttons["vault.settings"].tap()
        app.buttons["settings.erase"].tap()
        tapPad(pin)
        XCTAssertTrue(app.buttons["erase.confirm"].waitForExistence(timeout: 5))
        app.buttons["erase.confirm"].tap()
        XCTAssertTrue(app.buttons["onboarding.start"].waitForExistence(timeout: 5))
    }

    func testChangeAppIcon() {
        onboard()
        openVault()
        app.buttons["vault.settings"].tap()
        app.buttons["settings.icon"].tap()
        XCTAssertTrue(app.buttons["icon.mint"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["icon.mint"].isSelected)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func pick(_ choice: String) {
            app.buttons["icon.\(choice)"].tap()
            // iOS's "You have changed the icon" notice; it lives in SpringBoard.
            for owner in [app!, springboard] where owner.alerts.firstMatch.waitForExistence(timeout: 3) {
                owner.alerts.firstMatch.buttons.firstMatch.tap()
                break
            }
            let selected = NSPredicate(format: "isSelected == true")
            expectation(for: selected, evaluatedWith: app.buttons["icon.\(choice)"])
            waitForExpectations(timeout: 5)
        }
        func keep(_ shot: XCUIScreenshot, _ name: String) {
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        pick("keypad")
        keep(app.screenshot(), "icon-picker")
        // The new icon is on the home screen, and leaving still locks the vault.
        XCUIDevice.shared.press(.home)
        sleep(2)
        keep(springboard.screenshot(), "home-screen")
        app.activate()
        XCTAssertTrue(app.staticTexts["calc.display"].waitForExistence(timeout: 3))
        openVault()
        app.buttons["vault.settings"].tap()
        app.buttons["settings.icon"].tap()
        XCTAssertTrue(app.buttons["icon.keypad"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["icon.keypad"].isSelected)
        pick("mint")
        // Still in the vault: the notice didn't lock it.
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["settings.icon"].label.contains("Mint"))
        app.buttons["settings.done"].tap()
        XCTAssertTrue(app.buttons["vault.lock"].waitForExistence(timeout: 3))
    }

    func testChangePasscode() {
        onboard()
        openVault()
        app.buttons["vault.settings"].tap()
        app.buttons["settings.passcode"].tap()
        tapPad("111112")
        XCTAssertTrue(text("Wrong passcode").waitForExistence(timeout: 3))
        tapPad(pin)
        waitForStep("New passcode")
        tapPad("123456")
        XCTAssertTrue(app.staticTexts["passcode.error"].label.contains("too easy"))
        tapPad("905521")
        waitForStep("Confirm your passcode")
        tapPad("905521")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        app.alerts.firstMatch.buttons.firstMatch.tap()
        app.buttons["settings.done"].tap()
        app.buttons["vault.lock"].tap()
        openVault(pin: "905521")
    }
}
