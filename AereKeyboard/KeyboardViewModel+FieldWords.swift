import Foundation

// The keyboard's hook for `FieldVocabulary` (kept apart so the app, which compiles FieldVocabulary.swift for its
// outside-the-keyboard dictation, doesn't need the keyboard's view model).

extension KeyboardViewModel {
    /// At each dictation's start: the names and terms in the text around the cursor, for that dictation's hints and
    /// final spelling. Nothing is read with the setting off, in a password / code / card field or one that may be, or in Incognito.
    func fieldWordsWillStartDictation() {
        guard AppGroupConfig.fieldWordsInDictationEnabled, !keepsNothing,
              !fieldTraits.isSecureTextEntry else {
            DictationVocabulary.fieldWords = []
            return
        }
        let known = Set(DictationVocabulary.current.spellings.map { $0.lowercased() })
        DictationVocabulary.fieldWords = FieldVocabulary.extract(
            before: documentContextBeforeInputProvider?(), after: documentContextAfterInputProvider?(),
            known: known, isDictionaryWord: DictationVocabulary.isDictionaryWord)
        #if DEBUG
        AppGroupConfig.appendLog("FieldWords", "\(DictationVocabulary.fieldWords.count) words from the text field")
        #endif
    }
}
