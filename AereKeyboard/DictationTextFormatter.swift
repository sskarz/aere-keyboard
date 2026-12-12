import Foundation

/// Fits dictated text to where it lands: a dictation in the middle of a sentence starts in lowercase. Spoken
/// punctuation and emoji ("comma", "new line", "laughing emoji") are `SpokenSymbols` (`applySpokenCommands`, keyboard
/// only). Pure and deterministic (unit tested); no model involved.
enum DictationTextFormatter {
    private static let sentenceEnders: Set<Character> = [".", "!", "?"]

    // MARK: Context

    /// Common words that a recognizer capitalizes only because they start the dictation. Mid-sentence they
    /// go back to lowercase; anything else (names, places, acronyms, "I") keeps its capital.
    static let lowercaseStarters: Set<String> = [
        "a", "about", "after", "again", "also", "an", "and", "another", "any", "are", "as", "at", "be",
        "because", "before", "but", "by", "can", "could", "did", "do", "does", "don't", "each", "either",
        "even", "every", "for", "from", "had", "has", "have", "he", "her", "here", "his", "how", "if", "in",
        "into", "is", "it", "it's", "its", "just", "let", "let's", "like", "maybe", "me", "more", "most",
        "my", "no", "not", "now", "of", "oh", "ok", "okay", "on", "one", "or", "our", "plus", "please",
        "probably", "she", "should", "since", "so", "some", "still", "than", "thanks", "that", "that's",
        "the", "their", "them", "then", "there", "there's", "these", "they", "they're", "this", "those",
        "though", "to", "too", "until", "us", "was", "we", "we're", "well", "were", "what", "what's",
        "when", "where", "which", "while", "who", "why", "will", "with", "without", "would", "yeah", "yes",
        "yet", "you", "you're", "your",
    ]

    /// Fits `text` to the text before the cursor: mid-sentence, a capitalized common first word goes
    /// lowercase ("I was thinking" + "Maybe we go" -> "maybe we go"); after a sentence end or at the
    /// start of the field, the first letter is capitalized.
    /// `capitalizesSentenceStart: false` (Casual, which is all lower case) leaves a sentence start as it is.
    static func adaptToContext(_ text: String, before context: String, capitalizesSentenceStart: Bool = true) -> String {
        guard let firstIndex = text.firstIndex(where: { $0.isLetter }) else { return text }
        // Only the leading word matters; text that starts with a line break or symbol is left alone.
        guard text[..<firstIndex].allSatisfy({ $0 == " " }) else { return text }
        let trimmedContext = context.reversed().drop(while: { $0 == " " || $0 == "\t" })
        let lastChar = trimmedContext.first
        let startsSentence = lastChar == nil || lastChar == "\n" || sentenceEnders.contains(lastChar!)

        var result = text
        if startsSentence {
            guard capitalizesSentenceStart else { return result }
            let first = String(result[firstIndex])
            result.replaceSubrange(firstIndex...firstIndex, with: first.uppercased())
            return result
        }
        let wordEnd = result[firstIndex...].firstIndex(where: { !($0.isLetter || $0 == "'" || $0 == "’") }) ?? result.endIndex
        let word = String(result[firstIndex..<wordEnd])
        let normalized = word.replacingOccurrences(of: "’", with: "'")
        let isTitleCase = word.first?.isUppercase == true && word.dropFirst().allSatisfy { !$0.isUppercase }
        if isTitleCase, lowercaseStarters.contains(normalized.lowercased()) {
            result.replaceSubrange(firstIndex..<wordEnd, with: word.lowercased())
        }
        return result
    }
}

/// The "!" and "?" that spoken commands put into the last finished dictation ("that's great exclamation point" →
/// "that's great!"), each with the two words before it, and the commas likewise. Casual drops the "!" an engine adds
/// on its own but keeps one the speaker asked for, and Remove Fillers and Casual put back one the model dropped
/// (`DictationCleanupOutputCheck.restoringSpokenMarks`). Set by `SpokenSymbols` (keyboard), read by the cleanup.
enum DictationSpokenMarks {
    struct Mark: Equatable {
        /// Up to two words before the mark, lower-cased.
        var before: [String]
        var symbol: Character
    }

    private static let lock = NSLock()
    private static var storage: [Mark] = []

    static var last: [Mark] {
        get { lock.lock(); defer { lock.unlock() }; return storage }
        set { lock.lock(); storage = newValue; lock.unlock() }
    }
}
