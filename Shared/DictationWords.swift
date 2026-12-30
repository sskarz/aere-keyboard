import Foundation

// My Words, What Aere Learned and Dictation History: the data both the app and the keyboard read.
// Everything is stored in the App Group on this iPhone and never leaves it. The app edits My Words; the keyboard
// writes learned fixes and history (it needs Full Access for that, which dictation needs anyway).

// MARK: - My Words

/// A word or name dictation should know ("Aere", "Sanskar", "TestFlight"), with spellings speech tends to write
/// instead ("air", "sun scar"). Used as recognition hints, as the spelling dictation keeps, and as a known word
/// for autocorrect.
struct VocabularyTerm: Codable, Equatable, Hashable, Identifiable, Sendable {
    var written: String
    var soundsLike: [String] = []

    var id: String { DictationText.letters(written) }

    static let maxSoundsLike = 5
}

/// "When I say this, write that" ("aere" → "Aere", "pm" → "PM").
struct WordReplacement: Codable, Equatable, Hashable, Identifiable, Sendable {
    var heard: String
    var write: String

    var id: String { DictationText.phraseKey(heard) }
}

// MARK: - What Aere learned

/// A word fix learned from the user's edits to dictations: "heard" (as speech wrote it) → "meant".
/// Holds at most three words a side, never the dictation itself.
struct LearnedDictationFix: Codable, Equatable, Identifiable, Sendable {
    /// Phrase key of what speech wrote (lowercased words joined by single spaces).
    var heard: String
    /// What the user changed it to, with their capitals.
    var meant: String
    /// Times the user made this fix.
    var count: Int
    /// Times the user showed it is wrong (kept the heard words, changed the fix back, or fixed it another way).
    var contradictions: Int = 0
    /// The user's switch on the What Aere Learned page.
    var isEnabled: Bool = true
    var lastAt: TimeInterval

    var id: String { heard + " → " + DictationText.phraseKey(meant) }
}

/// When a learned fix is applied: seen at least twice, never contradicted, and the only fix for those heard words.
enum DictationLearningRule {
    static let minimumCount = 2
    static let maxRecords = 200

    /// The fixes dictation applies (switched off ones excluded).
    static func active(_ records: [LearnedDictationFix]) -> [LearnedDictationFix] {
        learned(records).filter(\.isEnabled)
    }

    /// Fixes that passed the rule, whether or not the user switched them off.
    static func learned(_ records: [LearnedDictationFix]) -> [LearnedDictationFix] {
        var meanings: [String: Int] = [:]
        for record in records { meanings[record.heard, default: 0] += 1 }
        return records.filter { $0.count >= minimumCount && $0.contradictions == 0 && meanings[$0.heard] == 1 }
    }

    static func isLearned(_ record: LearnedDictationFix, in records: [LearnedDictationFix]) -> Bool {
        learned(records).contains { $0.id == record.id }
    }
}

// MARK: - Dictation history

struct DictationHistoryItem: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var text: String
    var at: Date
}

/// The last dictations, newest first: at most `maxItems`, none older than `maxAge`. Pure so it can be tested.
enum DictationHistory {
    static let maxItems = 20
    static let maxAge: TimeInterval = 7 * 24 * 3600
    /// Longest text kept per item (a very long dictation is cut, not dropped).
    static let maxLength = 5_000

    static func adding(_ text: String, at date: Date, to items: [DictationHistoryItem]) -> [DictationHistoryItem] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return pruned(items, now: date) }
        var next = pruned(items, now: date)
        // Paste Last or a repeat of the same text moves it to the top instead of keeping two.
        next.removeAll { $0.text == String(trimmed.prefix(maxLength)) }
        next.insert(DictationHistoryItem(text: String(trimmed.prefix(maxLength)), at: date), at: 0)
        return Array(next.prefix(maxItems))
    }

    static func pruned(_ items: [DictationHistoryItem], now: Date) -> [DictationHistoryItem] {
        Array(items.filter { now.timeIntervalSince($0.at) < maxAge && $0.at.timeIntervalSince(now) < 60 }
            .sorted { $0.at > $1.at }
            .prefix(maxItems))
    }

    static func search(_ items: [DictationHistoryItem], for query: String) -> [DictationHistoryItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { $0.text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}

// MARK: - Settings and storage

extension AppGroupConfig {
    private enum WordsKeys {
        static let enabled = "words.enabled"
        static let vocabulary = "words.vocabulary"
        static let replacements = "words.replacements"
        static let includeContacts = "words.includeContacts"
        static let learnFromEdits = "words.learnFromEdits"
        static let learnedFixes = "words.learnedFixes"
        static let historyEnabled = "dictation.historyEnabled"
        static let history = "dictation.history"
    }

    static let maxVocabularyTerms = 100
    static let maxWordReplacements = 500

    /// My Words on or off (terms, sounds-like spellings and replacements). On by default.
    static var myWordsEnabled: Bool {
        get { defaults.object(forKey: WordsKeys.enabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: WordsKeys.enabled) }
    }

    static var vocabularyTerms: [VocabularyTerm] {
        get { decode([VocabularyTerm].self, WordsKeys.vocabulary) ?? [] }
        set { encode(Array(newValue.prefix(maxVocabularyTerms)), WordsKeys.vocabulary) }
    }

    static var wordReplacements: [WordReplacement] {
        get { decode([WordReplacement].self, WordsKeys.replacements) ?? [] }
        set { encode(Array(newValue.prefix(maxWordReplacements)), WordsKeys.replacements) }
    }

    /// Contact names (from the keyboard's `UILexicon`, no Contacts permission) as hints for dictation. On by default.
    static var includeContactNamesInDictation: Bool {
        get { defaults.object(forKey: WordsKeys.includeContacts) as? Bool ?? true }
        set { defaults.set(newValue, forKey: WordsKeys.includeContacts) }
    }

    /// Learn from my fixes. On by default.
    static var learnFromDictationEdits: Bool {
        get { defaults.object(forKey: WordsKeys.learnFromEdits) as? Bool ?? true }
        set { defaults.set(newValue, forKey: WordsKeys.learnFromEdits) }
    }

    static var learnedDictationFixes: [LearnedDictationFix] {
        get { decode([LearnedDictationFix].self, WordsKeys.learnedFixes) ?? [] }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: WordsKeys.learnedFixes) } else { encode(newValue, WordsKeys.learnedFixes) }
        }
    }

    /// Keep a history of dictations (last 20, 7 days). On by default.
    static var dictationHistoryEnabled: Bool {
        get { defaults.object(forKey: WordsKeys.historyEnabled) as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: WordsKeys.historyEnabled)
            if !newValue { clearDictationHistory() }
        }
    }

    /// Newest first, already pruned to 20 items / 7 days.
    static var dictationHistory: [DictationHistoryItem] {
        DictationHistory.pruned(decode([DictationHistoryItem].self, WordsKeys.history) ?? [], now: Date())
    }

    static func appendDictationHistory(_ text: String, at date: Date = Date()) {
        guard dictationHistoryEnabled else { return }
        let stored = decode([DictationHistoryItem].self, WordsKeys.history) ?? []
        encode(DictationHistory.adding(text, at: date, to: stored), WordsKeys.history)
    }

    static func removeDictationHistoryItem(_ id: UUID) {
        let stored = decode([DictationHistoryItem].self, WordsKeys.history) ?? []
        encode(stored.filter { $0.id != id }, WordsKeys.history)
    }

    /// The last text dictated outside the keyboard, shown on the app's Home page (`OutsideDictationHistory`).
    static let lastOutsideDictationKey = "outsideDictation.last"

    /// Posted in this process: Home can be on screen beside the page that clears the history (unfolded iPhone Duo).
    static let dictationHistoryCleared = Notification.Name("aere.dictationHistoryCleared")

    static func clearDictationHistory() {
        defaults.removeObject(forKey: WordsKeys.history)
        defaults.removeObject(forKey: lastOutsideDictationKey)
        NotificationCenter.default.post(name: dictationHistoryCleared, object: nil)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encode<T: Encodable>(_ value: T, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}

// MARK: - Words in text

/// A word in dictated or typed text: letters and digits, with apostrophes inside it.
/// Ported from Hex (MIT, github.com/anomalyco/hex `DictationEditInference.swift`).
struct DictationWord: Equatable, Sendable {
    let text: String
    let range: Range<String.Index>
}

enum DictationText {
    static func words(in text: String) -> [DictationWord] {
        var result: [DictationWord] = []
        var start: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            let isWordCharacter = character.isLetter || character.isNumber
                || (isApostrophe(character) && start != nil && next < text.endIndex && text[next].isLetter)
            if isWordCharacter {
                if start == nil { start = index }
            } else if let wordStart = start {
                result.append(DictationWord(text: String(text[wordStart..<index]), range: wordStart..<index))
                start = nil
            }
            index = next
        }
        if let wordStart = start {
            result.append(DictationWord(text: String(text[wordStart...]), range: wordStart..<text.endIndex))
        }
        return result
    }

    static func isApostrophe(_ character: Character) -> Bool {
        character == "'" || character == "’"
    }

    /// How two words compare: lowercased, with curly apostrophes made straight.
    static func key(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    /// A phrase's word keys joined by single spaces.
    static func phraseKey(_ phrase: String) -> String {
        words(in: phrase).map { key($0.text) }.joined(separator: " ")
    }

    /// Letters and digits only, lowercased, so spacing and punctuation don't count.
    static func letters(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var row = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                row[j] = min(previous[j] + 1, row[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = row
        }
        return previous[b.count]
    }
}

// MARK: - Words file (import / export)

/// A plain text file of My Words, one entry per line:
///
///     # Aere words
///     Sanskar
///     Aere (sounds like: air, arey)
///     pm -> PM
///
/// Lines starting with "#" are notes. "a -> b" (or "a → b") is a replacement. Anything else is a word, with an
/// optional "(sounds like: …)" list of spellings speech writes instead.
enum MyWordsFile {
    struct Parsed: Equatable {
        var terms: [VocabularyTerm] = []
        var replacements: [WordReplacement] = []
        /// Lines that couldn't be read (too long, no letters).
        var skipped: Int = 0
    }

    static let maxLineLength = 200
    static let fileExtension = "txt"

    static func export(terms: [VocabularyTerm], replacements: [WordReplacement]) -> String {
        var lines = ["# Aere words. One per line. \"heard -> written\" is a replacement."]
        for term in terms {
            lines.append(term.soundsLike.isEmpty ? term.written
                         : "\(term.written) (sounds like: \(term.soundsLike.joined(separator: ", ")))")
        }
        for replacement in replacements {
            lines.append("\(replacement.heard) -> \(replacement.write)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func parse(_ text: String) -> Parsed {
        var parsed = Parsed()
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard line.count <= maxLineLength else { parsed.skipped += 1; continue }
            if let arrow = line.range(of: "->") ?? line.range(of: "→") {
                let heard = line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
                let write = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
                guard let replacement = MyWordsRules.cleanReplacement(heard: heard, write: write) else {
                    parsed.skipped += 1
                    continue
                }
                parsed.replacements.append(replacement)
                continue
            }
            var written = line
            var soundsLike: [String] = []
            if let open = line.firstIndex(of: "("), line.hasSuffix(")") {
                written = line[..<open].trimmingCharacters(in: .whitespaces)
                var inside = String(line[line.index(after: open)..<line.index(before: line.endIndex)])
                for prefix in ["sounds like:", "sounds like"] where inside.lowercased().hasPrefix(prefix) {
                    inside = String(inside.dropFirst(prefix.count))
                    break
                }
                soundsLike = inside.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }
            guard let term = MyWordsRules.cleanTerm(written: written, soundsLike: soundsLike) else {
                parsed.skipped += 1
                continue
            }
            parsed.terms.append(term)
        }
        return parsed
    }

    /// Adds what's new; an entry already in the list (same word, same heard words) is kept as it was.
    static func merge(_ parsed: Parsed, intoTerms terms: [VocabularyTerm], replacements: [WordReplacement])
        -> (terms: [VocabularyTerm], replacements: [WordReplacement], added: Int) {
        var terms = terms, replacements = replacements, added = 0
        for term in parsed.terms where !terms.contains(where: { $0.id == term.id }) && terms.count < AppGroupConfig.maxVocabularyTerms {
            terms.append(term)
            added += 1
        }
        for replacement in parsed.replacements
        where !replacements.contains(where: { $0.id == replacement.id }) && replacements.count < AppGroupConfig.maxWordReplacements {
            replacements.append(replacement)
            added += 1
        }
        return (terms, replacements, added)
    }
}

/// What the editor and the file accept.
enum MyWordsRules {
    static let maxWords = 6

    static func cleanTerm(written: String, soundsLike: [String] = []) -> VocabularyTerm? {
        let written = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DictationText.letters(written).count >= 2, written.count <= 60,
              DictationText.words(in: written).count <= maxWords else { return nil }
        var seen: Set<String> = [DictationText.phraseKey(written)]
        let alike = soundsLike.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
            !$0.isEmpty && $0.count <= 60 && DictationText.words(in: $0).count <= maxWords
                && seen.insert(DictationText.phraseKey($0)).inserted
        }
        return VocabularyTerm(written: written, soundsLike: Array(alike.prefix(VocabularyTerm.maxSoundsLike)))
    }

    static func cleanReplacement(heard: String, write: String) -> WordReplacement? {
        let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let write = write.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !DictationText.words(in: heard).isEmpty, DictationText.words(in: heard).count <= maxWords,
              heard.count <= 80, !write.isEmpty, write.count <= 200, heard != write else { return nil }
        return WordReplacement(heard: heard, write: write)
    }
}
