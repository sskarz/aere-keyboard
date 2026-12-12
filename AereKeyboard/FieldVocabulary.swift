import Foundation

// Words from the text field as dictation vocabulary: the phone version of Hex 3.5.0's "Words on screen" lab. Names
// and terms already in the text around the cursor ("Qdrant", "@sskarz", "iOS", "GPT4", "kubectl") bias the next
// dictation toward their spelling: they go to SpeechAnalyzer as contextual strings after My Words, and a
// conservative pass spells them in the final text (Parakeet's especially, which takes no hints). Read once at
// dictation start, never saved, never in password, code or card fields, nor in Incognito.
//
// `extract`'s rules (acronyms, mixed case, a capital away from a sentence start, plausible digits, the window-label
// stoplist) are ported from Hex's src/dictation/screen_vocabulary.rs (MIT, Copyright (c) 2026 Christopher Langton,
// github.com/anomalyco/hex); see THIRD_PARTY_NOTICES.md. Aere adds @handles and lowercase words the keyboard's
// dictionary doesn't know, and the guarded spelling pass.

enum FieldVocabulary {
    /// Most terms one dictation takes from the field.
    static let maxTerms = 24
    /// How much of the text around the cursor is read: the end of the text before it and the start of the text after.
    static let maxCharactersBefore = 1_500
    static let maxCharactersAfter = 500
    private static let minCharacters = 3
    private static let maxCharacters = 32
    private static let minAcronym = 2
    private static let maxAcronym = 6
    /// Shortest lowercase word kept only because the dictionary doesn't know it (shorter ones are mostly typos).
    private static let minUnknownLowercase = 4

    /// Common labels capitalised only because they are labels (Hex's list), and the calendar's names.
    private static let stoplist: Set<String> = [
        "recent", "sidebar", "settings", "search", "home", "file", "edit", "view", "window", "help", "new", "open",
        "save", "close", "share", "more", "today", "info", "debug", "error", "warn", "todo", "fixme", "note", "trace",
        // Aere: days and months are capitalised everywhere and every recognizer knows them.
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march",
        "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]
    private static let unitSuffixes = [
        "fps", "khz", "mhz", "ghz", "px", "kb", "mb", "gb", "tb", "ms", "hz", "db", "kw", "cm", "mm", "km", "kg", "mg",
        "ml", "ns", "us", "ps", "s", "x", "p", "m", "g", "h", "w", "v", "k", "b",
    ]

    // MARK: - The words in the field

    /// Terms in the text around the cursor that look like names or technical terms, each once, never one in `known`
    /// (lower-cased; My Words and the like). Words the dictionary doesn't know come first, then the rest; within each,
    /// the most frequent first, then by first appearance. At most `maxTerms`.
    /// `isDictionaryWord` gets a lower-cased word.
    static func extract(before: String?, after: String?, known: Set<String> = [],
                        isDictionaryWord: (String) -> Bool) -> [String] {
        let text = String((before ?? "").suffix(maxCharactersBefore)) + " " + String((after ?? "").prefix(maxCharactersAfter))
        struct Candidate { let term: String; var count: Int; let first: Int; let unknown: Bool }
        var candidates: [Candidate] = []
        var slots: [String: Int] = [:]
        // This runs on the main thread at every mic press: the dictionary is asked once per word, and only about a word
        // that can be a term at all (`termShape`).
        var unknownByKey: [String: Bool] = [:]
        for (index, token) in tokens(text).enumerated() {
            let term = token.text
            let length = term.count
            let minimum = isAcronym(term) ? minAcronym : minCharacters
            guard length >= minimum, length <= maxCharacters else { continue }
            let key = term.lowercased()
            guard !stoplist.contains(key), !known.contains(key) else { continue }
            let shape = termShape(token)
            guard shape != .no else { continue }
            let unknown: Bool
            if let cached = unknownByKey[key] {
                unknown = cached
            } else {
                unknown = !isDictionaryWord(key)
                unknownByKey[key] = unknown
            }
            guard shape == .yes || unknown else { continue }
            if let slot = slots[key] {
                candidates[slot].count += 1
            } else {
                slots[key] = candidates.count
                candidates.append(Candidate(term: term, count: 1, first: index, unknown: unknown))
            }
        }
        candidates.sort {
            if $0.unknown != $1.unknown { return $0.unknown }
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.first < $1.first
        }
        return candidates.prefix(maxTerms).map(\.term)
    }

    struct Token {
        let text: String
        /// Only whitespace separates it from the start of the text, a line or a sentence-ending mark.
        let sentenceStart: Bool
        /// Written as "@name".
        let isHandle: Bool
    }

    /// Words, keeping ".", "-" and "_" inside one ("Node.js", "gpt-4o", "my_var") and trimming them at its edges;
    /// possessives lose their "'s" and contractions are skipped. An
    /// "@" right before a word marks a handle; an e-mail address ("sam@gmail.com") is skipped whole.
    static func tokens(_ text: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(text)
        var i = 0
        func isWordChar(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "." || c == "-" || c == "_" || c == "'" || c == "’"
        }
        while i < chars.count {
            guard isWordChar(chars[i]) else { i += 1; continue }
            var start = i
            while i < chars.count, isWordChar(chars[i]) { i += 1 }
            var end = i
            // An e-mail address or a URL-ish run: skip it all.
            if i < chars.count, chars[i] == "@" || chars[i] == "/" || chars[i] == ":" {
                while i < chars.count, !chars[i].isWhitespace { i += 1 }
                continue
            }
            while start < end, ".-_'’".contains(chars[start]) { start += 1 }
            while end > start, ".-_'’".contains(chars[end - 1]) { end -= 1 }
            // A possessive is the name ("Qdrant's"); any other apostrophe is a contraction ("doesn't"), no term.
            if end - start > 2, chars[end - 1] == "s", "'’".contains(chars[end - 2]) { end -= 2 }
            guard start < end, !chars[start..<end].contains(where: { "'’".contains($0) }) else { continue }
            let handle = start > 0 && chars[start - 1] == "@" && (start < 2 || chars[start - 2].isWhitespace || "(\"'".contains(chars[start - 2]))
            let sentenceStart = Self.sentenceStart(chars, before: handle ? start - 1 : start)
            tokens.append(Token(text: String(chars[start..<end]), sentenceStart: sentenceStart, isHandle: handle))
        }
        return tokens
    }

    private static func sentenceStart(_ chars: [Character], before index: Int) -> Bool {
        var j = index - 1
        while j >= 0 {
            let c = chars[j]
            if c == "\n" || c == "\r" { return true }
            if c.isWhitespace || "\"“”'‘(".contains(c) { j -= 1; continue }
            return ".!?".contains(c)
        }
        return true
    }

    static func isAcronym(_ text: String) -> Bool {
        guard text.allSatisfy({ $0.isLetter && $0.isUppercase }) else { return false }
        return (minAcronym...maxAcronym).contains(text.count)
    }

    /// More than an ordinary word or a capitalised one at a sentence's start: an acronym, a mixed-case name, letters
    /// with plausible digits, a capital away from a sentence's start, a handle, or a lowercase word the dictionary
    /// doesn't know.
    static func looksLikeTerm(_ token: Token, unknownToDictionary: Bool) -> Bool {
        switch termShape(token) {
        case .yes: return true
        case .no: return false
        case .ifUnknown: return unknownToDictionary
        }
    }

    /// `looksLikeTerm` before the dictionary is asked: a term, not one, or a term only if the dictionary doesn't know it.
    enum TermShape { case yes, no, ifUnknown }

    static func termShape(_ token: Token) -> TermShape {
        let chars = Array(token.text)
        let letters = chars.filter(\.isLetter).count
        guard letters > 0 else { return .no }
        if chars.contains(where: \.isNumber) { return plausibleDigits(chars) ? .yes : .no }
        if isAcronym(token.text) { return .yes }
        let uppercase = chars.filter(\.isUppercase).count
        if uppercase == letters { return .no } // WARNING, CHANGELOG
        if chars.dropFirst().contains(where: \.isUppercase) { return .yes } // PostgreSQL, iPhone
        if chars[0].isUppercase { return token.sentenceStart ? .no : .yes } // Qdrant, mid-sentence
        // Lowercase: a handle, or a word the dictionary doesn't know (kubectl). Plain letters only.
        guard chars.allSatisfy({ $0.isLetter }) else { return token.isHandle ? .yes : .no }
        if token.isHandle { return .yes }
        return chars.count >= minUnknownLowercase ? .ifUnknown : .no
    }

    /// Digits that belong to a name, not a hash, ordinal, clock time, measurement or random id (Hex's rule).
    static func plausibleDigits(_ chars: [Character]) -> Bool {
        let length = chars.count
        let digits = chars.filter(\.isNumber).count
        let letters = chars.filter(\.isLetter).count
        guard digits > 0, letters > 0 else { return false }
        if chars.allSatisfy(\.isHexDigit) { return false } // 353ad51d, cafe2
        let lower = String(chars).lowercased()
        func strip(_ suffixes: [String], allowing extra: String) -> Bool {
            suffixes.contains { suffix in
                guard lower.hasSuffix(suffix) else { return false }
                let prefix = lower.dropLast(suffix.count)
                return !prefix.isEmpty && prefix.contains(where: \.isNumber)
                    && prefix.allSatisfy { $0.isNumber || extra.contains($0) }
            }
        }
        if strip(["st", "nd", "rd", "th"], allowing: "") || strip(["am", "pm"], allowing: ".:")
            || strip(unitSuffixes, allowing: ".-") { return false }
        if digits * 3 > length * 2 { return false }
        let hasUpper = chars.contains(where: \.isUppercase)
        if !hasUpper && digits * 2 >= length { return false } // v10, abc123
        if length > 12 && hasUpper && chars.contains(where: \.isLowercase) { return false } // random tokens
        return true
    }

    // MARK: - Spelling field words in the final text

    /// Spells `terms` in a finished transcript, conservatively: only terms the dictionary doesn't know, and that carry a
    /// capital or a digit (a name or a product: "Qdrant", "Vercel", "GPT4"), and never in place of a word the
    /// dictionary knows. A transcript word takes a term when its letters and digits are the term's ("qdrant" ->
    /// "Qdrant"), or when `SoundAlikeSpelling` would give it the term ("Versal" -> "Vercel"). Every other character
    /// is kept. `isProtected` gets a lower-cased word: true for any word the dictionary knows.
    static func spell(_ terms: [String], in text: String, language: String,
                      isProtected: (String) -> Bool) -> String {
        let eligible = terms.filter { term in
            term.count >= minCharacters && term.allSatisfy({ $0.isLetter || $0.isNumber })
                && term.contains(where: { $0.isUppercase || $0.isNumber }) && !isProtected(term.lowercased())
        }
        guard !eligible.isEmpty, !text.isEmpty else { return text }
        var byKey: [String: String] = [:]
        for term in eligible {
            let key = Self.key(term)
            if byKey[key] == nil { byKey[key] = term }
        }

        // 1. Same letters and digits, one word at a time.
        var words = text.components(separatedBy: " ")
        for (index, word) in words.enumerated() {
            guard let parts = split(word) else { continue }
            guard let term = byKey[key(parts.stem)], term != parts.stem, !isProtected(parts.stem.lowercased()) else { continue }
            words[index] = parts.leading + term + parts.possessive + parts.trailing
        }
        let exact = words.joined(separator: " ")

        // 2. Sounds alike (names: letters only, capitalised), each change checked against the dictionary.
        let names = eligible.filter { $0.allSatisfy(\.isLetter) && $0.first?.isUppercase == true }
        guard !names.isEmpty else { return exact }
        let sounded = SoundAlikeSpelling.apply(names, to: exact, language: language)
        guard sounded != exact else { return exact }
        let before = exact.components(separatedBy: " ")
        let after = sounded.components(separatedBy: " ")
        guard before.count == after.count else { return exact }
        var kept = before
        for index in before.indices where before[index] != after[index] {
            guard let parts = split(before[index]), !isProtected(parts.stem.lowercased()) else { continue }
            kept[index] = after[index]
        }
        return kept.joined(separator: " ")
    }

    /// Lower-cased letters and digits.
    static func key(_ term: String) -> String {
        term.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// A space-separated piece of text as leading punctuation, the word, a possessive "'s" and trailing punctuation.
    private static func split(_ piece: String) -> (leading: String, stem: String, possessive: String, trailing: String)? {
        let chars = Array(piece)
        guard let first = chars.firstIndex(where: { $0.isLetter || $0.isNumber }),
              let last = chars.lastIndex(where: { $0.isLetter || $0.isNumber }) else { return nil }
        var word = String(chars[first...last])
        guard word.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "'" || $0 == "’" }) else { return nil }
        var possessive = ""
        for suffix in ["'s", "’s"] where word.hasSuffix(suffix) && word.count > 2 {
            word.removeLast(2)
            possessive = suffix
        }
        guard !word.contains("'"), !word.contains("’") else { return nil }
        return (String(chars[..<first]), word, possessive, String(chars[(last + 1)...]))
    }
}
