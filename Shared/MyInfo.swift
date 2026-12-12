import Foundation

/// The user's own contact details, typed once in the Aere app and offered as one-tap chips in the keyboard
/// (email / phone / address / name fields, and after "my email is" …). Stored only in the App Group on this
/// iPhone; the keyboard reads it (works even without Full Access) and never writes it.
struct MyInfo: Codable, Equatable, Sendable {
    var name: String = ""
    var emails: [String] = []
    var phones: [String] = []
    var address: String = ""

    var isEmpty: Bool {
        name.trimmed.isEmpty && emails.allSatisfy { $0.trimmed.isEmpty } &&
            phones.allSatisfy { $0.trimmed.isEmpty } && address.trimmed.isEmpty
    }

    /// Non-empty values only.
    var cleanEmails: [String] { emails.map(\.trimmed).filter { !$0.isEmpty } }
    var cleanPhones: [String] { phones.map(\.trimmed).filter { !$0.isEmpty } }

    /// The domains of the user's own emails, most-recent first ("work.com", "gmail.com").
    var ownDomains: [String] {
        var seen = Set<String>()
        return cleanEmails.compactMap { email in
            guard let at = email.lastIndex(of: "@") else { return nil }
            let domain = String(email[email.index(after: at)...]).lowercased()
            return domain.isEmpty || !seen.insert(domain).inserted ? nil : domain
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension AppGroupConfig {
    private static let myInfoKey = "smart.myInfo"
    private static let emojiSuggestionsKey = "smart.emojiSuggestions"
    private static let calculatorChipKey = "smart.calculatorChip"
    private static let clipboardChipKey = "smart.clipboardChip"
    private static let lastSeenPasteboardChangeKey = "smart.lastSeenPasteboardChange"
    private static let learnTouchOffsetsKey = "typing.learnTouchOffsets"

    /// "Learn How I Type": adapt key centres to where this user's taps land (see TouchModelStore).
    static var learnTouchOffsetsEnabled: Bool {
        get { defaults.object(forKey: learnTouchOffsetsKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: learnTouchOffsetsKey) }
    }

    /// `UIPasteboard.changeCount` of the last copy the keyboard offered or the user pasted (-1: never looked).
    static var lastSeenPasteboardChange: Int {
        get { defaults.object(forKey: lastSeenPasteboardChangeKey) as? Int ?? -1 }
        set { defaults.set(newValue, forKey: lastSeenPasteboardChangeKey) }
    }

    static var myInfo: MyInfo {
        get {
            guard let data = defaults.data(forKey: myInfoKey),
                  let info = try? JSONDecoder().decode(MyInfo.self, from: data) else { return MyInfo() }
            return info
        }
        set {
            if newValue.isEmpty {
                defaults.removeObject(forKey: myInfoKey)
            } else if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: myInfoKey)
            }
        }
    }

    /// 🍕 after "pizza": an emoji in the right suggestion slot, like Apple's keyboard.
    static var emojiSuggestionsEnabled: Bool {
        get { defaults.object(forKey: emojiSuggestionsKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: emojiSuggestionsKey) }
    }

    /// "= 90" after "12*7.5", "≈ 3.1 mi" after "5 km".
    static var calculatorChipEnabled: Bool {
        get { defaults.object(forKey: calculatorChipKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: calculatorChipKey) }
    }

    /// "📋 Paste code" / "📋 Paste link" after copying (needs Full Access; read only when tapped).
    static var clipboardChipEnabled: Bool {
        get { defaults.object(forKey: clipboardChipKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: clipboardChipKey) }
    }
}
