import XCTest

/// The typing languages on the live keyboard, on every configuration (iPhone, Duo closed and unfolded): each
/// language's layout comes up with all its keys drawn, types its own letters, and the globe key switches languages.
/// `TEST_RUNNER_AERE_KEYBOARD_SHOTS=<folder>` saves the screenshots. Each launch sets the languages
/// (`--typing-languages`); the next test's launch without it puts English back.
final class TypingLanguagesUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = true
        DuoPosture.applyRequested()
    }

    private func launch(_ codes: String, bilingual: Bool = false) -> LiveKeyboard {
        LiveKeyboard.launch(self, prefill: "", extraArguments: ["--typing-languages", codes, "--bilingual", bilingual ? "1" : "0"])
    }

    private func assertKeys(_ keyboard: LiveKeyboard, _ keys: [String], _ context: String,
                            file: StaticString = #filePath, line: UInt = #line) {
        guard let frames = keyboard.frames(file: file, line: line) else { return }
        for name in keys {
            guard let hit = frames.key(name) else {
                XCTFail("\(context): key \(name) missing (\(keyboard.configuration))", file: file, line: line)
                continue
            }
            XCTAssertTrue(frames.view.insetBy(dx: -0.5, dy: -0.5).contains(hit),
                          "\(context): key \(name) \(hit) inside \(frames.view)", file: file, line: line)
        }
    }

    func testGermanQWERTZ() throws {
        let keyboard = launch("de")
        assertKeys(keyboard, Array("qwertzuiopüasdfghjklöäyxcvbnm").map(String.init), "German")
        keyboard.screenshot("lang-de")
        keyboard.type("züge", wait: 0.2)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(keyboard.value.lowercased(), "züge", "the umlaut keys type")
    }

    func testFrenchAZERTY() throws {
        let keyboard = launch("fr")
        assertKeys(keyboard, Array("azertyuiopqsdfghjklmwxcvbn").map(String.init) + ["´"], "French")
        if let frames = keyboard.frames(), let a = frames.key("a"), let q = frames.key("q") {
            XCTAssertLessThan(a.midY, q.midY, "AZERTY: a is on the top row, q on the home row")
        }
        keyboard.screenshot("lang-fr")
        keyboard.type("l", wait: 0.2)
        keyboard.tapKey("´")
        keyboard.type("eau", wait: 0.2)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(keyboard.value.lowercased(), "l’eau", "the apostrophe key types ’ after a letter")
    }

    func testSpanishWithEnye() throws {
        let keyboard = launch("es")
        assertKeys(keyboard, Array("qwertyuiopasdfghjklñzxcvbnm").map(String.init), "Spanish")
        keyboard.screenshot("lang-es")
        keyboard.type("año", wait: 0.2)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(keyboard.value.lowercased(), "año")
    }

    func testPortugueseQWERTY() throws {
        let keyboard = launch("pt")
        assertKeys(keyboard, KeyboardFrames.letters, "Portuguese")
        keyboard.screenshot("lang-pt")
    }

    /// Two languages, bilingual typing off: the globe key switches the layout (and the space bar names it).
    func testGlobeSwitchesTypingLanguage() throws {
        let keyboard = launch("en,de")
        assertKeys(keyboard, KeyboardFrames.letters, "English first")
        XCTAssertFalse(keyboard.key("ü").exists, "English layout first")
        XCTAssertTrue(keyboard.key("globe").waitForExistence(timeout: 2), "a language key on every iPhone")
        keyboard.tapKey("globe", wait: 0.6)
        XCTAssertTrue(keyboard.key("ü").waitForExistence(timeout: 3), "the globe switched to German")
        keyboard.screenshot("lang-switch-de")
        _ = keyboard.waitForKeys()
        assertKeys(keyboard, ["ü", "ö", "ä", "z", "y"], "German after the globe")
    }

    /// Holding the globe with several languages opens iOS's list of keyboards (as Apple's keyboard does): the press is
    /// iOS's from touch-down, so letting go leaves Aere active and doesn't switch the language. A tap still switches
    /// the language and never opens the list (`testGlobeSwitchesTypingLanguage`). The list is closed afterwards so
    /// the next tests find Aere.
    func testHoldingTheGlobeOpensTheKeyboardListNotTheNextLanguage() throws {
        let keyboard = launch("en,de")
        let globe = keyboard.key("globe")
        XCTAssertTrue(globe.waitForExistence(timeout: 2))
        let point = keyboard.coordinate(CGPoint(x: globe.frame.midX, y: globe.frame.midY))
        point.press(forDuration: 1.5, thenDragTo: keyboard.coordinate(CGPoint(x: globe.frame.midX + 1, y: globe.frame.midY - 2)),
                    withVelocity: .slow, thenHoldForDuration: 0.5)
        Thread.sleep(forTimeInterval: 0.5)
        keyboard.screenshot("lang-globe-hold")
        keyboard.tap(CGPoint(x: 20, y: 140), wait: 0.8) // closes the list, above the keyboard
        XCTAssertTrue(keyboard.key("q").waitForExistence(timeout: 3), "Aere is still the keyboard after a hold")
        XCTAssertFalse(keyboard.key("ü").exists, "a held globe doesn't switch to German")
    }

    /// Bilingual typing: the primary language's layout, both languages on the space bar for a moment.
    func testBilingualUsesThePrimaryLayout() throws {
        let keyboard = launch("en,es", bilingual: true)
        assertKeys(keyboard, KeyboardFrames.letters, "English + Spanish")
        XCTAssertFalse(keyboard.key("ñ").exists, "English's QWERTY, ñ held on n")
        keyboard.screenshot("lang-bilingual-en-es")
    }

    /// Telugu in English letters, added in the app beside English: how the Languages page names it, then a mixed
    /// sentence on the keyboard, whose Telugu words stay and whose English slip is corrected.
    func testTeluguAddedInTheAppThenTypedWithEnglish() throws {
        // English alone first (a launch with languages sets them; the page then edits them).
        let app = XCUIApplication()
        app.launchArguments = ["--skip-onboarding", "--open-page", "languages", "--typing-languages", "en"]
        app.launch()
        let addLanguage = app.buttons["languages.add"]
        XCTAssertTrue(addLanguage.waitForExistence(timeout: 6), "the Languages page")
        XCTAssertTrue(app.staticTexts["Needs two languages"].exists)
        addLanguage.tap()
        let telugu = app.buttons["Telugu in English letters"]
        XCTAssertTrue(telugu.waitForExistence(timeout: 3), "offered by that name")
        telugu.tap()
        XCTAssertTrue(app.staticTexts["In English letters"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Telugu"].exists)
        XCTAssertTrue(app.staticTexts["Not available in Telugu"].exists, "Two-Language Dictation says why")
        XCTAssertFalse(app.switches["toggle.twoLanguageDictation"].isEnabled)
        XCTAssertTrue(app.switches["toggle.bilingualTyping"].isEnabled)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "languages-telugu"
        shot.lifetime = .keepAlways
        add(shot)
        app.terminate()

        let keyboard = launch("en,te-Latn", bilingual: true)
        assertKeys(keyboard, KeyboardFrames.letters, "English + Telugu")
        XCTAssertFalse(keyboard.key("ñ").exists)
        Thread.sleep(forTimeInterval: 1) // Telugu comes in just after the keyboard does
        for word in ["nenu", "repu", "vasthanu", "movie", "wathc"] {
            keyboard.type(word, wait: 0.12)
            keyboard.tapKey("space", wait: 0.3)
        }
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(keyboard.value.lowercased().trimmingCharacters(in: .whitespaces), "nenu repu vasthanu movie watch")
        keyboard.screenshot("lang-bilingual-en-te")
    }
}
