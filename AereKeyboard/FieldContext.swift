import UIKit

/// What kind of field the keyboard is typing into, from the host's `UITextInputTraits`
/// (`textContentType`, `isSecureTextEntry`, `keyboardType`). Drives privacy mode and the 🔑 Passwords chip.
///
/// Custom keyboards can't show iOS AutoFill (passwords, passkeys, Hide My Email, codes from Messages):
/// Apple's keyboard is the only one that can. iOS already swaps in its own keyboard for secure-entry and
/// phone-pad fields, but a "show password" field (secure entry off, content type `.password`) or a
/// verification-code field keeps a third-party keyboard up, so Aere must handle those itself.
enum FieldRole: Equatable, Sendable {
    case standard
    case username
    case email
    case password
    case newPassword
    case oneTimeCode
    case creditCard
    case phone
    case url

    static func classify(contentType: UITextContentType?, isSecureTextEntry: Bool,
                         keyboardType: UIKeyboardType) -> FieldRole {
        if let contentType {
            switch contentType {
            case .password: return .password
            case .newPassword: return .newPassword
            case .oneTimeCode: return .oneTimeCode
            case .username: return .username
            case .emailAddress: return .email
            case .telephoneNumber: return .phone
            case .URL: return .url
            default: break
            }
            if Self.creditCardTypes.contains(contentType) { return .creditCard }
        }
        if isSecureTextEntry { return .password }
        switch keyboardType {
        case .emailAddress: return .email
        case .phonePad: return .phone
        case .URL: return .url
        default: return .standard
        }
    }

    /// Card fields (iOS 17 split the card into number / expiry / security code; all count).
    private static var creditCardTypes: Set<UITextContentType> {
        var types: Set<UITextContentType> = [.creditCardNumber]
        if #available(iOS 17.0, *) {
            types.formUnion([.creditCardSecurityCode, .creditCardExpiration, .creditCardExpirationMonth,
                             .creditCardExpirationYear, .creditCardName, .creditCardGivenName,
                             .creditCardFamilyName, .creditCardMiddleName, .creditCardType])
        }
        return types
    }

    /// Privacy mode: nothing typed here is predicted, autocorrected, learned, logged, dictated or sent to
    /// Apple Intelligence, and the suggestion bar shows no words built from it.
    var isSensitive: Bool {
        switch self {
        case .password, .newPassword, .oneTimeCode, .creditCard: return true
        default: return false
        }
    }

    /// Fields where Apple's keyboard would offer AutoFill, so Aere offers a way to get to it.
    var offersAutoFillSwitch: Bool {
        switch self {
        case .username, .email, .password, .newPassword, .oneTimeCode: return true
        default: return false
        }
    }

    /// Label of the chip that switches to the next keyboard for AutoFill.
    var autoFillChipTitle: String {
        self == .oneTimeCode ? "AutoFill Code" : "Passwords"
    }
}

extension FieldTraits {
    /// A chat's message box that calls itself a verification-code field. Apps set `.oneTimeCode` on ordinary boxes
    /// because it hides iOS's password bar; taken at its word, the box lost swipes, suggestions and dictation for good.
    /// A code field gives itself away by something else too: digit or ASCII keys, hidden text, no capitals, no
    /// autocorrect, or a return key such as Done or Continue. Only a box with none of those counts as a message box.
    /// Autocorrection turned on counts only outside web pages: WebKit turns it on by itself, and a page's code box can
    /// have no other sign.
    var isMessageBoxLabelledAsCode: Bool {
        textContentType == .oneTimeCode && !isSecureTextEntry && keyboardType == .default
            && autocapitalizationType == .sentences
            && (autocorrectionType == .default || (autocorrectionType == .yes && isAppField))
            && (returnKeyType == .default || returnKeyType == .send)
    }

    /// An app's own field, not a web page's: iOS fills in a light or dark keyboard there and leaves it open in web pages
    /// (measurements and the exception: docs/research/smart-features-and-autofill.md).
    private var isAppField: Bool { keyboardAppearance != .default }

    /// Nothing is known about this field: every one measured has its own autocorrection setting (web pages) or its own
    /// light or dark keyboard (apps).
    var isBlank: Bool { textContentType == nil && autocorrectionType == .default && !isAppField }

    /// The traits the role is decided from, for the Debug log.
    var logSummary: String {
        "keys=\(keyboardType.rawValue), caps=\(autocapitalizationType.rawValue), autocorrect=\(autocorrectionType.rawValue), return=\(returnKeyType.rawValue), appearance=\(keyboardAppearance.rawValue)"
    }
}

/// Asks iOS for the settings of a field that came without any, by moving the cursor by nothing. That happens when the person
/// goes from an app's field to a web page's with the keyboard open (docs/research/smart-features-and-autofill.md).
struct FieldSettingsCheck {
    /// iOS answers in 1 to 114 ms, but a page's first field can stay blank for longer, so it is asked every `retryAfter`.
    /// After `answerWait`, autocorrect goes on with what is known. Learning doesn't (`keepsNothing`).
    static let answerWait: CFTimeInterval = 1.6
    static let retryAfter: Duration = .milliseconds(300)

    private var askedAt: CFTimeInterval?

    /// Whether to start asking now that iOS reported a change. Once for each blank field: the answer is a change too.
    mutating func asks(about traits: FieldTraits, now: CFTimeInterval) -> Bool {
        guard traits.isBlank else { askedAt = nil; return false }
        guard askedAt == nil else { return false }
        askedAt = now
        return true
    }

    /// Asked and not answered yet: nothing is corrected until then.
    func isWaiting(now: CFTimeInterval) -> Bool { askedAt.map { now - $0 < Self.answerWait } ?? false }
}

/// Whether the field that has the focus asked for a dark keyboard on a light phone, once per document
/// (`KeyboardViewController.applyLightOrDark`).
struct KeyboardLightOrDark: Equatable {
    var document: UUID
    var asksForDark: Bool

    /// iOS makes a new controller for almost every appearance.
    @MainActor static var latest: KeyboardLightOrDark?

    /// iOS often ends the keyboard while its app is in the background, so the latest is also in the keyboard's own settings. A
    /// document's identifier is a random number.
    private static let key = "keyboard.lightOrDark"
    private static let queue = DispatchQueue(label: "com.sanskarthapa.aere.light-or-dark", qos: .utility)

    @MainActor static func save() {
        guard let latest else { return }
        queue.async { UserDefaults.standard.set([latest.document.uuidString, latest.asksForDark ? "dark" : ""], forKey: key) }
    }

    /// Read only when a field of a light phone says dark, which is rare.
    static func saved(for document: UUID) -> KeyboardLightOrDark? {
        queue.sync {
            guard let saved = UserDefaults.standard.stringArray(forKey: key), saved.count == 2, saved[0] == document.uuidString else { return nil }
            return KeyboardLightOrDark(document: document, asksForDark: saved[1] == "dark")
        }
    }
}
