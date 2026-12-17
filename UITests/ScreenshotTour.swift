import XCTest

/// Walks through the main screens and saves a screenshot of each. Skipped unless
/// TV_SCREENSHOTS is set (TEST_RUNNER_TV_SCREENSHOTS=<output dir> on the xcodebuild line).
final class ScreenshotTour: XCTestCase {
    func testCaptureScreenshots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["TV_SCREENSHOTS"], !out.isEmpty, out != "0" else {
            throw XCTSkip("Set TEST_RUNNER_TV_SCREENSHOTS=<output dir> to capture screenshots.")
        }
        let dir = URL(fileURLWithPath: out, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let app = XCUIApplication()
        app.launchArguments = ["-uiReset", "-fastKDF", "-uiDemo"]
        app.launch()

        func shot(_ name: String) {
            usleep(700_000)
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: dir.appendingPathComponent(name + ".png"))
        }
        func text(_ l: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label == %@", l)).firstMatch }
        func step(_ title: String) {
            XCTAssertTrue(text(title).waitForExistence(timeout: 5))
            usleep(600_000)
        }
        func pad(_ s: String) { for d in s { app.buttons["pad.\(d)"].tap() } }
        func calc(_ s: String) {
            for k in s {
                switch k {
                case "+": app.buttons["calc.add"].tap()
                case "*": app.buttons["calc.multiply"].tap()
                case "=": app.buttons["calc.equals"].tap()
                case ".": app.buttons["calc.decimal"].tap()
                default: app.buttons["calc.\(k)"].tap()
                }
            }
        }

        shot("01-welcome")
        app.buttons["onboarding.start"].tap()
        step("Choose your secret code")
        pad("2580")
        shot("02-secret-code")
        app.buttons["code.continue"].tap()
        step("Type it again")
        pad("2580")
        app.buttons["code.continue"].tap()
        step("Create a passcode")
        pad("482913")
        step("Confirm your passcode")
        pad("482913")
        if app.buttons["mode.continue"].waitForExistence(timeout: 2) {
            app.buttons["mode.continue"].tap()
        }
        XCTAssertTrue(app.staticTexts["recovery.key"].waitForExistence(timeout: 10))
        app.switches["recovery.saved"].coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        app.buttons["recovery.continue"].tap()
        XCTAssertTrue(app.buttons["onboarding.finish"].waitForExistence(timeout: 5))
        app.buttons["onboarding.finish"].tap()
        XCTAssertTrue(app.staticTexts["calc.display"].waitForExistence(timeout: 5))
        usleep(600_000)
        calc("1249.5*12=")
        shot("03-calculator")
        app.buttons["calc.clear"].tap()
        calc("2580=")
        XCTAssertTrue(app.staticTexts["lock.title"].waitForExistence(timeout: 5))
        usleep(600_000)
        pad("482")
        shot("04-lock")
        pad("913")
        XCTAssertTrue(app.buttons["vault.lock"].waitForExistence(timeout: 8))
        shot("05-vault")
        app.buttons["vault.add"].tap()
        shot("06-add-menu")
        app.buttons["add.folder"].tap()
        app.alerts.firstMatch.buttons["Cancel"].tap()
        app.descendants(matching: .any)["item.IMG_2041.jpg"].tap()
        XCTAssertTrue(app.buttons["viewer.close"].waitForExistence(timeout: 5))
        shot("07-viewer")
        app.buttons["viewer.close"].tap()
        app.buttons["vault.settings"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 5))
        shot("08-settings")
    }
}
