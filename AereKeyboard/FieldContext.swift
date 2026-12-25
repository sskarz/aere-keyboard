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

    /// The traits the role is decided from, for the Debug log.
    var logSummary: String {
        "keys=\(keyboardType.rawValue), caps=\(autocapitalizationType.rawValue), autocorrect=\(autocorrectionType.rawValue), return=\(returnKeyType.rawValue), appearance=\(keyboardAppearance.rawValue)"
    }
}
