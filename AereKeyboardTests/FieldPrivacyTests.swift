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
            XCTAssertEqual(FieldTraits(autocorrectionType: autocorrect, textContentType: .oneTimeCode).role, .oneTimeCode)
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
