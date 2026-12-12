import SwiftUI

/// Settings › Dictation › While You Speak: "Use Words From the Text Box" (`AppGroupConfig.fieldWordsInDictationEnabled`,
/// read by the keyboard at each dictation's start; `AereKeyboard/FieldVocabulary.swift`).
struct FieldWordsToggleRow: View {
    @State private var on = AppGroupConfig.fieldWordsInDictationEnabled

    var body: some View {
        StyledToggleRow(title: "Use Words From the Text Box",
                        subtitle: "Names and terms already in the text, like “Qdrant” or “@sam”, help dictation spell them. Read on this iPhone as you start, never saved, never in password fields or Incognito.",
                        isOn: $on, identifier: "toggle.fieldWords")
            .onChange(of: on) { _, new in AppGroupConfig.fieldWordsInDictationEnabled = new }
    }
}

/// Settings › Smart Suggestions › In the Suggestion Bar: "Emoji by Meaning" (`AppGroupConfig.emojiMeaningEnabled`;
/// `AereKeyboard/EmojiMeaning.swift`).
struct EmojiMeaningToggleRow: View {
    @State private var on = AppGroupConfig.emojiMeaningEnabled

    var body: some View {
        StyledToggleRow(title: "Emoji by Meaning",
                        subtitle: "Also offers 🎉 after “celebrate” and 😋 after “delicious”, and emoji search finds 🍔 for “starving”.",
                        isOn: $on, identifier: "toggle.emojiMeaning")
            .onChange(of: on) { _, new in AppGroupConfig.emojiMeaningEnabled = new }
    }
}
