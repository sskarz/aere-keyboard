import Foundation

/// Settings for the text field's words as dictation vocabulary (`FieldVocabulary`, keyboard) and emoji by meaning
/// (`EmojiMeaning`, keyboard). The app's switches are in `Aere/ContextSmartsToggleRows.swift`.
extension AppGroupConfig {
    private static let fieldWordsInDictationKey = "dictation.fieldWords"
    private static let emojiMeaningKey = "smart.emojiMeaning"

    /// Settings › Dictation › "Use Words From the Text Box": names and terms already in the text around the cursor
    /// bias the next dictation toward their spelling. Never read in password, code or card fields, or in Incognito.
    static var fieldWordsInDictationEnabled: Bool {
        get { defaults.object(forKey: fieldWordsInDictationKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: fieldWordsInDictationKey) }
    }

    /// Settings › Smart Suggestions › "Emoji by Meaning": 🎉 after "celebrate", 😋 after "delicious", from the bundled
    /// table; emoji search finds 🍔 for "starving". Only with Emoji Suggestions on.
    static var emojiMeaningEnabled: Bool {
        get { defaults.object(forKey: emojiMeaningKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: emojiMeaningKey) }
    }
}
