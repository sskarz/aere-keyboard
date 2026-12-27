import UIKit
import XCTest

final class FieldRoleTests: XCTestCase {
    func testClassifiesFromContentType() {
        func role(_ type: UITextContentType?, secure: Bool = false, keyboard: UIKeyboardType = .default) -> FieldRole {
            FieldRole.classify(contentType: type, isSecureTextEntry: secure, keyboardType: keyboard)
        }
        XCTAssertEqual(role(.password), .password)
        XCTAssertEqual(role(.newPassword), .newPassword)
        XCTAssertEqual(role(.oneTimeCode), .oneTimeCode)
        XCTAssertEqual(role(.username), .username)
        XCTAssertEqual(role(.emailAddress), .email)
        XCTAssertEqual(role(.creditCardNumber), .creditCard)
        XCTAssertEqual(role(.creditCardSecurityCode), .creditCard)
        XCTAssertEqual(role(.telephoneNumber), .phone)
        XCTAssertEqual(role(nil, secure: true), .password, "secure entry without a content type is a password")
        XCTAssertEqual(role(nil, keyboard: .emailAddress), .email)
        XCTAssertEqual(role(.name), .standard)
        XCTAssertEqual(role(nil), .standard)
    }

    func testSensitiveAndAutoFillRoles() {
        for sensitive in [FieldRole.password, .newPassword, .oneTimeCode, .creditCard] {
            XCTAssertTrue(sensitive.isSensitive, "\(sensitive)")
        }
        for normal in [FieldRole.standard, .username, .email, .phone, .url] {
            XCTAssertFalse(normal.isSensitive, "\(normal)")
        }
        for autofill in [FieldRole.username, .email, .password, .newPassword, .oneTimeCode] {
            XCTAssertTrue(autofill.offersAutoFillSwitch, "\(autofill)")
        }
        XCTAssertFalse(FieldRole.creditCard.offersAutoFillSwitch)
        XCTAssertFalse(FieldRole.standard.offersAutoFillSwitch)
        XCTAssertEqual(FieldRole.oneTimeCode.autoFillChipTitle, "AutoFill Code")
        XCTAssertEqual(FieldRole.password.autoFillChipTitle, "Passwords")
    }

    /// Chat apps label their message box as a code field to hide iOS's password bar.
    func testAMessageBoxLabelledAsACodeFieldIsAnOrdinaryField() {
        XCTAssertEqual(FieldTraits(textContentType: .oneTimeCode).role, .standard)
        XCTAssertEqual(FieldTraits(returnKeyType: .send, textContentType: .oneTimeCode).role, .standard)
        for appearance in [UIKeyboardAppearance.light, .dark] { // an app that turns autocorrect on itself
            XCTAssertEqual(FieldTraits(autocorrectionType: .yes, textContentType: .oneTimeCode, keyboardAppearance: appearance).role, .standard)
        }
    }

    func testRealCodeFieldsStayCodeFields() {
        for keyboard in [UIKeyboardType.numberPad, .asciiCapableNumberPad, .decimalPad, .numbersAndPunctuation, .asciiCapable] {
            XCTAssertEqual(FieldTraits(keyboardType: keyboard, textContentType: .oneTimeCode).role, .oneTimeCode, "keys \(keyboard.rawValue)")
        }
        for caps in [UITextAutocapitalizationType.none, .allCharacters, .words] {
            XCTAssertEqual(FieldTraits(autocapitalizationType: caps, textContentType: .oneTimeCode).role, .oneTimeCode, "caps \(caps.rawValue)")
        }
        for key in [UIReturnKeyType.done, .next, .continue, .go] {
            XCTAssertEqual(FieldTraits(returnKeyType: key, textContentType: .oneTimeCode).role, .oneTimeCode, "return \(key.rawValue)")
        }
        for autocorrect in [UITextAutocorrectionType.no, .yes] { // a web page's: one of these, and no light or dark keyboard
            XCTAssertEqual(FieldTraits(autocorrectionType: autocorrect, textContentType: .oneTimeCode, keyboardAppearance: .default).role, .oneTimeCode)
        }
        XCTAssertEqual(FieldTraits(autocorrectionType: .no, textContentType: .oneTimeCode, keyboardAppearance: .light).role, .oneTimeCode)
        XCTAssertEqual(FieldTraits(isSecureTextEntry: true, textContentType: .oneTimeCode).role, .oneTimeCode)
    }

    /// Only the code label is doubted: a shown password looks like a message box too, and stays private.
    func testOtherPrivateLabelsAreAlwaysBelieved() {
        XCTAssertEqual(FieldTraits(textContentType: .password).role, .password)
        XCTAssertEqual(FieldTraits(textContentType: .newPassword).role, .newPassword)
        XCTAssertEqual(FieldTraits(textContentType: .creditCardNumber).role, .creditCard)
    }
}

@MainActor
final class PrivacyModeTests: XCTestCase {
    private var text = ""
    private var vm: KeyboardViewModel!
    private var switches = 0

    override func setUp() async throws {
        try await super.setUp()
        text = ""
        switches = 0
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.showPasswordsChip = true
        AppGroupConfig.interruptedDictation = nil
        HeldDictationStore.removeAll()
        InProgressRecording.removeAll()
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.text.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.advanceToNextInputModeHandler = { [unowned self] in self.switches += 1 }
        vm.postProcessorProvider = { nil }
    }

    override func tearDown() async throws {
        AppGroupConfig.interruptedDictation = nil
        HeldDictationStore.removeAll()
        InProgressRecording.removeAll()
        try await super.tearDown()
    }

    private func enter(_ type: UITextContentType?, secure: Bool = false, keyboard: UIKeyboardType = .default) {
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true,
                        traits: FieldTraits(keyboardType: keyboard, isSecureTextEntry: secure, textContentType: type))
    }

    private func type(_ s: String) {
        for ch in s { ch == " " ? vm.handleSpaceTap() : vm.handleCharacterTap(String(ch)) }
    }

    func testPasswordFieldShowsNoPredictionsAndNeverAutocorrects() {
        enter(.password)
        XCTAssertTrue(vm.isPrivacyMode)
        type("teh ")
        XCTAssertEqual(text, "teh ", "no autocorrect in a password field")
        vm.refreshSuggestionsImmediate()
        XCTAssertTrue(vm.suggestions.isEmpty, "no predictions built from a password")
    }

    func testNormalFieldStillAutocorrects() {
        enter(nil)
        XCTAssertFalse(vm.isPrivacyMode)
        type("teh ")
        XCTAssertEqual(text, "the ")
    }

    func testAMessageBoxLabelledAsACodeFieldTypesLikeAnyOther() {
        AppGroupConfig.slideToTypeEnabled = true
        enter(.oneTimeCode, keyboard: .numberPad)
        XCTAssertTrue(vm.showsAutoFillChip)
        XCTAssertFalse(vm.keys.swipeTypingEnabled)

        // Moving on to the chat's box, without the keyboard reappearing.
        vm.handleTextDidChange(traits: FieldTraits(textContentType: .oneTimeCode))
        XCTAssertFalse(vm.isPrivacyMode)
        XCTAssertFalse(vm.showsAutoFillChip, "no AutoFill Code button over the suggestions")
        XCTAssertTrue(vm.keys.swipeTypingEnabled)
        type("teh")
        vm.refreshSuggestionsImmediate()
        XCTAssertFalse(vm.suggestions.isEmpty)
        type(" ")
        XCTAssertEqual(text.lowercased(), "the ")
    }

    func testNoDictationOrRecoveryChipInPrivacyMode() {
        enter(.oneTimeCode, keyboard: .numberPad)
        vm.hasFullAccess = true
        vm.startDictation()
        XCTAssertEqual(vm.state, .idle, "dictation never starts in a code field")

        HeldDictationStore.hold(HeldDictation(source: .interruptedKeyboard, text: "my secret plan"))
        vm.offerInterruptedDictationIfAny()
        XCTAssertNil(vm.recoverableDictation, "a saved dictation is never offered in a code field")
    }

    func testPasswordsChipShowsInLoginFieldsAndSwitchesKeyboards() {
        enter(.username)
        XCTAssertTrue(vm.showsAutoFillChip)
        XCTAssertFalse(vm.isPrivacyMode, "usernames are not secret: predictions stay on")
        vm.useAutoFillKeyboard()
        XCTAssertEqual(switches, 1)

        enter(.password)
        XCTAssertTrue(vm.showsAutoFillChip)
        enter(nil)
        XCTAssertFalse(vm.showsAutoFillChip)

        AppGroupConfig.showPasswordsChip = false
        enter(.password)
        XCTAssertFalse(vm.showsAutoFillChip, "the app setting turns it off")
        XCTAssertTrue(vm.isPrivacyMode, "privacy mode stays on regardless")
    }

    func testPrivacyModeForgetsRecentWords() {
        let engine = TextPredictionEngine()
        engine.noteCommittedWord(typed: "hunter", inserted: "hunter", taps: nil, locked: false, trigger: " ")
        engine.isPrivate = true
        engine.noteCommittedWord(typed: "secret", inserted: "secret", taps: nil, locked: false, trigger: " ")
        engine.learnAndIgnoreWord("zxqvpassword")
        XCTAssertFalse(AppGroupConfig.learnedWords.contains("zxqvpassword"), "nothing is learned in privacy mode")
    }
}

/// Going from an app's field to a web page's with the keyboard open: iOS sends no settings until it is asked (`FieldSettingsCheck`).
@MainActor
final class FieldSettingsCheckTests: XCTestCase {
    private let blank = FieldTraits(keyboardAppearance: .default)
    private let webText = FieldTraits(autocorrectionType: .yes, keyboardAppearance: .default)
    private let webCode = FieldTraits(autocorrectionType: .yes, textContentType: .oneTimeCode, keyboardAppearance: .default)
    private var text = ""
    private var asked = 0
    private var now: CFTimeInterval = 10
    private var vm: KeyboardViewModel!

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.autocorrectEnabled = true
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.text.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.adjustTextPositionHandler = { [unowned self] in
            XCTAssertEqual($0, 0, "the cursor never moves")
            self.asked += 1
        }
        vm.postProcessorProvider = { nil }
        vm.settingsClock = { [unowned self] in self.now }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
    }

    override func tearDown() async throws {
        vm = nil // a field left blank is asked about again and again: the clock stands still
        try await super.tearDown()
    }

    private func type(_ s: String) {
        for ch in s { ch == " " ? vm.handleSpaceTap() : vm.handleCharacterTap(String(ch)) }
    }

    func testAsksOnceAboutEachBlankField() {
        for _ in 1...20 { // the answer, and echoes of keys
            vm.handleTextDidChange(traits: blank)
            now += 0.3
        }
        XCTAssertEqual(asked, 1, "no loop")
        vm.handleTextDidChange(traits: FieldTraits())
        XCTAssertEqual(asked, 1)
        vm.handleTextDidChange(traits: blank)
        XCTAssertEqual(asked, 2, "another field")
    }

    func testAsksAgainForAWhileIfTheFieldStaysBlank() async throws {
        vm.handleTextDidChange(traits: blank)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertGreaterThan(asked, 1)
        now += 2
        let before = asked
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(asked, before)
    }

    func testGoesOnAskingAfterAnInterruption() async throws {
        vm.handleTextDidChange(traits: blank)
        vm.state = .recording
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(asked, 1)
        vm.state = .idle
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertGreaterThan(asked, 1)
    }

    func testStopsAskingOnceAnswered() async throws {
        vm.handleTextDidChange(traits: blank)
        vm.handleTextDidChange(traits: webText)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(asked, 1)
    }

    func testAFieldThatTurnsOutToBeForCodesIsPrivate() {
        vm.handleTextDidChange(traits: blank)
        vm.handleTextDidChange(traits: webCode)
        XCTAssertTrue(vm.isPrivacyMode)
        type("teh ")
        XCTAssertEqual(text, "teh ")
    }

    func testAnOrdinaryFieldIsCorrectedAfterTheAnswer() {
        vm.handleTextDidChange(traits: blank)
        vm.handleTextDidChange(traits: webText)
        type("teh ")
        XCTAssertEqual(text, "the ")
    }

    func testNothingIsCorrectedOrLearnedBeforeTheAnswer() {
        var reported = 0
        vm.onWordCommitted = { _, _ in reported += 1 }
        vm.handleTextDidChange(traits: blank)
        type("teh ")
        XCTAssertEqual(text, "teh ")
        XCTAssertEqual(reported, 0)
    }

    func testWithoutAnAnswerTypingGoesOnAsUsual() {
        vm.handleTextDidChange(traits: blank)
        now += 2
        type("teh ")
        XCTAssertEqual(text, "the ")
    }

    func testAFieldThatStaysBlankTeachesNothing() {
        let word = "zqvblankword"
        var reported = 0
        vm.onWordCommitted = { _, _ in reported += 1 }
        vm.handleTextDidChange(traits: blank)
        now += 60
        type("teh ")
        XCTAssertEqual(text, "the ", "autocorrect goes on")
        XCTAssertEqual(reported, 0, "where the taps landed isn't learned")
        vm.addSuggestionToDictionary(TextSuggestion(text: word, kind: .prediction))
        vm.keysApplyIncognito(false) // Incognito turned off again doesn't start it
        vm.addSuggestionToDictionary(TextSuggestion(text: word, kind: .prediction))
        XCTAssertFalse(AppGroupConfig.learnedWords.contains(word))

        vm.handleTextDidChange(traits: webText)
        type("hello ")
        XCTAssertEqual(reported, 1, "the answer came")
    }

    func testAKeyboardThatOpensInABlankFieldTeachesNothing() {
        var reported = 0
        vm.onWordCommitted = { _, _ in reported += 1 }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: blank)
        type("hello ")
        XCTAssertEqual(reported, 0)
        XCTAssertTrue(vm.keepsNothing)
    }

    func testNothingDictatedInABlankFieldIsKept() {
        var history: [String] = []
        vm.words.historyEnabled = { true }
        vm.words.appendHistory = { text, _ in history.append(text) }
        vm.handleTextDidChange(traits: blank)
        now += 60
        vm.prepareDictationCapture()
        XCTAssertFalse(vm.webViewEngine.recordsForRecovery, "no recording")
        vm.dictationDidEnd()
        vm.wordsDidInsert("one two three", before: "")
        XCTAssertEqual(history, [])
        XCTAssertNil(vm.words.lastDictationText)

        vm.handleTextDidChange(traits: webText)
        vm.prepareDictationCapture()
        XCTAssertTrue(vm.webViewEngine.recordsForRecovery)
        vm.dictationDidEnd()
        vm.wordsDidInsert("one two three", before: "")
        XCTAssertEqual(history, ["one two three"])
    }

    func testAnAnswerRightAfterAKeyClearsTheBar() async throws {
        vm.handleTextDidChange(traits: blank)
        type("hel")
        vm.refreshSuggestionsImmediate()
        XCTAssertTrue(vm.suggestions.contains { $0.kind == .prediction || $0.kind == .literal })
        vm.handleTextDidChange(traits: webCode)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(vm.suggestions.contains { $0.kind == .prediction || $0.kind == .autocorrect || $0.kind == .literal })
    }

    func testLiveDictationIsLeftAlone() {
        vm.state = .recording
        vm.handleTextDidChange(traits: blank)
        XCTAssertEqual(asked, 0)
        vm.state = .error("No microphone") // stays until it is dismissed, and nothing is being recorded
        vm.handleTextDidChange(traits: blank)
        XCTAssertEqual(asked, 1)
    }
}
