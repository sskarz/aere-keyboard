import Foundation

// Dictation vocabulary: My Words, sounds-like spellings, replacements and learned fixes, applied to every
// engine's final text (Parakeet's especially, which takes no recognition hints), plus the hints SpeechAnalyzer
// gets. `VocabularySpelling`, `SoundAlikeSpelling` and `DictationCorrections` are ported from Hex
// (MIT, Copyright (c) 2026 Christopher Langton, github.com/anomalyco/hex, commit bfa2520); see
// THIRD_PARTY_NOTICES.md.

/// Rewrites words a transcript likely misheard so they use the vocabulary's spelling.
///
/// Matching works across case, spaces, tabs, a single hyphen, and possessive
/// apostrophes, and never changes anything outside a matched span. The listed
/// spelling is kept exactly, even at a sentence start. A term that spells its own
/// boundaries ("iPhone 7", "X-ray") matches those boundaries exactly, and a
/// compound term ("WeChat") can also match the plain phrase ("we chat"). A word
/// that carries its own apostrophe only matches a term that has one.
enum VocabularySpelling {
    private static let maxWindowLength = 4
    private static let quoteMarks: Set<Character> = ["'", "’", "‘", "\"", "“", "”", "`"]

    private struct Spelling {
        let text: String
        let hasApostrophe: Bool
        let isCompound: Bool
    }

    private struct Word {
        let range: Range<String.Index>
        let key: String
        let hasApostrophe: Bool
        let possessive: String?
        let stemKey: String?
        let stemHasApostrophe: Bool
    }

    private struct Match {
        let wordCount: Int
        let spelling: String
        let possessive: String?
    }

    /// The letters and digits that decide whether two terms are the same word.
    /// Settings and the editor use this so a term is judged the same way everywhere.
    static func normalizedKey(_ term: String) -> String {
        normalize(term)
    }

    static func apply(_ terms: [String], to text: String) -> String {
        var glued: [String: Spelling] = [:]
        var phrases: [[String]: Spelling] = [:]
        for term in terms {
            let key = normalize(term)
            guard key.count >= 2, glued[key] == nil else { continue }
            let spelling = Spelling(
                text: term,
                hasApostrophe: term.contains(where: isApostrophe),
                isCompound: looksCompound(term)
            )
            glued[key] = spelling

            let wordKeys = termWordKeys(term)
            if wordKeys.count > 1 {
                phrases[wordKeys] = spelling
            }
        }
        guard !glued.isEmpty, !text.isEmpty else { return text }

        let tokens = words(in: text)
        guard !tokens.isEmpty else { return text }

        var output = ""
        output.reserveCapacity(text.count)
        var copiedThrough = text.startIndex
        var index = 0

        while index < tokens.count {
            guard let matched = match(
                startingAt: index,
                words: tokens,
                text: text,
                glued: glued,
                phrases: phrases
            ) else {
                index += 1
                continue
            }

            let lastWord = index + matched.wordCount - 1
            output.append(contentsOf: text[copiedThrough..<tokens[index].range.lowerBound])
            output.append(matched.spelling)
            if let possessive = matched.possessive {
                output.append(possessive)
            }
            copiedThrough = tokens[lastWord].range.upperBound
            index = lastWord + 1
        }

        output.append(contentsOf: text[copiedThrough...])
        return output
    }

    private static func match(
        startingAt index: Int,
        words: [Word],
        text: String,
        glued: [String: Spelling],
        phrases: [[String]: Spelling]
    ) -> Match? {
        let longest = min(maxWindowLength, words.count - index)
        for wordCount in stride(from: longest, through: 1, by: -1) {
            guard canJoinWindow(from: index, count: wordCount, words: words, text: text) else {
                continue
            }

            let window = words[index..<(index + wordCount)]
            let keys = window.map(\.key)
            let hasApostrophe = window.contains(where: \.hasApostrophe)
            let lastWord = words[index + wordCount - 1]

            var stemKeys: [String]?
            var stemHasApostrophe = false
            if let stemKey = lastWord.stemKey {
                var candidate = keys
                candidate[candidate.count - 1] = stemKey
                stemKeys = candidate
                stemHasApostrophe = window.dropLast().contains(where: \.hasApostrophe)
                    || lastWord.stemHasApostrophe
            }

            // A term that spells its own boundaries ("iPhone 7", "X-ray") matches
            // them exactly, even when one of them is a single letter.
            if wordCount > 1,
               let spelling = phrases[keys],
               accepts(spelling, hasApostrophe: hasApostrophe, needsCompound: false) {
                return Match(wordCount: wordCount, spelling: spelling.text, possessive: nil)
            }

            if wordCount > 1,
               let stemKeys,
               let possessive = lastWord.possessive,
               let spelling = phrases[stemKeys],
               accepts(
                   spelling,
                   hasApostrophe: stemHasApostrophe,
                   needsCompound: false
               ) {
                return Match(
                    wordCount: wordCount,
                    spelling: spelling.text,
                    possessive: possessive
                )
            }

            // Only a glued match remains, and that never spans a one-letter word
            // because ordinary speech would match by accident.
            guard wordCount == 1 || !keys.contains(where: { $0.count < 2 }) else {
                continue
            }

            if let spelling = glued[keys.joined()],
               accepts(
                   spelling,
                   hasApostrophe: hasApostrophe,
                   needsCompound: wordCount > 1
               ) {
                return Match(wordCount: wordCount, spelling: spelling.text, possessive: nil)
            }

            if let stemKeys,
               let possessive = lastWord.possessive,
               let spelling = glued[stemKeys.joined()],
               accepts(
                   spelling,
                   hasApostrophe: stemHasApostrophe,
                   needsCompound: wordCount > 1
               ) {
                return Match(
                    wordCount: wordCount,
                    spelling: spelling.text,
                    possessive: possessive
                )
            }
        }
        return nil
    }

    private static func accepts(
        _ spelling: Spelling,
        hasApostrophe: Bool,
        needsCompound: Bool
    ) -> Bool {
        // "she'll" must never match "Shell"; a possessive is handled by its stem
        // candidate, which carries the apostrophe separately.
        if hasApostrophe && !spelling.hasApostrophe {
            return false
        }
        // Gluing ordinary words together is only safe for a compound term.
        if needsCompound && !spelling.isCompound {
            return false
        }
        return true
    }

    /// A window of several words only spans spaces, tabs, or a single hyphen.
    private static func canJoinWindow(
        from index: Int,
        count: Int,
        words: [Word],
        text: String
    ) -> Bool {
        guard count > 1 else { return true }

        for wordIndex in (index + 1)..<(index + count) {
            let separator = text[
                words[wordIndex - 1].range.upperBound..<words[wordIndex].range.lowerBound
            ]
            let isSpaceOrTab = separator.allSatisfy { $0 == " " || $0 == "\t" }
            if separator != "-" && !isSpaceOrTab {
                return false
            }
        }
        return true
    }

    private static func words(in text: String) -> [Word] {
        var words: [Word] = []
        var wordStart: String.Index?

        for index in text.indices {
            let character = text[index]
            if isWordCharacter(character) {
                if wordStart == nil {
                    wordStart = index
                }
            } else if let start = wordStart {
                appendWord(text[start..<index], to: &words)
                wordStart = nil
            }
        }

        if let start = wordStart {
            appendWord(text[start...], to: &words)
        }
        return words
    }

    private static func appendWord(_ substring: Substring, to words: inout [Word]) {
        var start = substring.startIndex
        var end = substring.endIndex
        while start < end, quoteMarks.contains(substring[start]) {
            start = substring.index(after: start)
        }
        while start < end, quoteMarks.contains(substring[substring.index(before: end)]) {
            end = substring.index(before: end)
        }
        guard start < end else { return }

        let word = String(substring[start..<end])
        let key = normalize(word)
        guard !key.isEmpty else { return }

        let possessiveInfo = possessive(in: word)
        words.append(
            Word(
                range: start..<end,
                key: key,
                hasApostrophe: word.contains(where: isApostrophe),
                possessive: possessiveInfo?.suffix,
                stemKey: possessiveInfo?.stemKey,
                stemHasApostrophe: possessiveInfo?.stemHasApostrophe ?? false
            )
        )
    }

    /// Splits a trailing English possessive so the stem can match a term.
    private static func possessive(
        in word: String
    ) -> (suffix: String, stemKey: String, stemHasApostrophe: Bool)? {
        for suffix in ["'s", "’s"] where word.hasSuffix(suffix) {
            let stem = String(word.dropLast(suffix.count))
            let stemKey = normalize(stem)
            guard !stemKey.isEmpty else { return nil }
            return (suffix, stemKey, stem.contains(where: isApostrophe))
        }
        return nil
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || isApostrophe(character)
    }

    private static func isApostrophe(_ character: Character) -> Bool {
        character == "'" || character == "’"
    }

    /// Splits a term on its own spaces and hyphens so each word keeps its key.
    /// This lets "iPhone 7", "Plan B", and "X-ray" match one-letter words exactly
    /// where the term puts them, without letting glued matches span one-letter words.
    private static func termWordKeys(_ term: String) -> [String] {
        var keys: [String] = []
        var current = ""
        for character in term {
            guard character.isWhitespace || character == "-" else {
                current.append(character)
                continue
            }
            if !current.isEmpty {
                keys.append(normalize(current))
                current = ""
            }
        }
        if !current.isEmpty {
            keys.append(normalize(current))
        }
        return keys.filter { !$0.isEmpty }
    }

    /// A compound is a term people say as one word: it has a space, a hyphen, a
    /// digit, or a capital after a lowercase letter ("OpenCode", "iPhone 17").
    private static func looksCompound(_ term: String) -> Bool {
        var previous: Character?
        for character in term {
            if character.isWhitespace || character == "-" || character.isNumber {
                return true
            }
            if let previous, previous.isLowercase, character.isUppercase {
                return true
            }
            previous = character
        }
        return false
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

/// Custom vocabulary's sound-alike spellings, English only: a transcribed name that sounds
/// like a listed term and is spelled nearly the same takes the listed spelling ("Stacy" →
/// "Stacey", "John" → "Jon", "Sarah's" → "Sara's"). Speech engines write a name's commonest
/// spelling, so `VocabularySpelling`'s exact match never reached a list entry spelled any
/// other way. Runs after it, on every engine.
///
/// A term qualifies if it is one word of at least three letters that starts with a capital
/// (a name or a product, never a lowercase word like "kubectl"). A transcript word is a
/// candidate only if the engine capitalized it and it isn't itself listed. It takes a term
/// when, after the interchangeable spellings `folded` evens out, it is spelled the same
/// ("Catherine" and "Katherine" both read "katherine"). Inside a sentence, where only a name
/// keeps a capital, and not right after another capitalized word (a title such as "A Study in
/// Scarlet"), it may instead sound the same by `SoundKey` and be at most two edits away
/// ("Jeff" → "Geoff", "Versal" → "Vercel"). Two terms that fit equally well leave the
/// word as heard. Self-contained, so it ports to the shared core as it is.
enum SoundAlikeSpelling {
    private static let maxEdits = 2

    static func apply(_ terms: [String], to text: String, language: String) -> String {
        guard language.lowercased().hasPrefix("en"), !text.isEmpty else { return text }
        let listed = Set(terms.map(letters))
        let candidates = terms.compactMap(Term.init)
        guard !candidates.isEmpty else { return text }

        var output = ""
        var copied = text.startIndex
        let all = words(in: text)
        for (index, word) in all.enumerated() {
            let opensSentence = startsSentence(word.range.lowerBound, in: text)
            let followsCapital = index > 0 && !opensSentence
                && all[index - 1].stem.first?.isUppercase == true
                && !startsSentence(all[index - 1].range.lowerBound, in: text)
            guard let term = match(word, candidates: candidates, listed: listed, soundsAlike: !opensSentence && !followsCapital)
            else { continue }
            output.append(contentsOf: text[copied..<word.range.lowerBound])
            output.append(term)
            output.append(word.possessive)
            copied = word.range.upperBound
        }
        output.append(contentsOf: text[copied...])
        return output
    }

    private struct Term {
        let text: String
        let letters: String
        let folded: String
        let key: SoundKey

        init?(_ term: String) {
            let trimmed = term.trimmingCharacters(in: .whitespaces)
            guard trimmed.count >= 3, trimmed.allSatisfy(\.isLetter),
                  trimmed.first?.isUppercase == true else { return nil }
            text = trimmed
            letters = SoundAlikeSpelling.letters(trimmed)
            guard letters.count >= 3 else { return nil }
            folded = SoundAlikeSpelling.folded(letters)
            key = SoundKey(letters)
        }
    }

    private struct Word {
        let range: Range<String.Index>
        let stem: String
        let possessive: String
    }

    private static func match(_ word: Word, candidates: [Term], listed: Set<String>, soundsAlike: Bool) -> String? {
        let stem = word.stem
        guard stem.count >= 3, stem.allSatisfy(\.isLetter), stem.first?.isUppercase == true,
              !(stem.count > 1 && stem == stem.uppercased()) else { return nil }
        let heard = letters(stem)
        guard !listed.contains(heard) else { return nil }
        let heardFolded = folded(heard)
        let heardKey = SoundKey(heard)

        // Rank: spelled the same once folded (0), else sounds the same (1 + edits).
        var best: (term: String, rank: Int)?
        var tied = false
        for term in candidates {
            let rank: Int
            if term.folded == heardFolded {
                rank = 0
            } else if soundsAlike, term.key == heardKey,
                      let edits = editDistance(heard, term.letters, limit: maxEdits) {
                rank = 1 + edits
            } else {
                continue
            }
            if let current = best, rank >= current.rank {
                if rank == current.rank, term.text != current.term { tied = true }
                continue
            }
            best = (term.text, rank)
            tied = false
        }
        return tied ? nil : best?.term
    }

    // MARK: - Spelling

    /// Lowercase ASCII letters, diacritics removed.
    static func letters(_ word: String) -> String {
        String(word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased().filter { ("a"..."z").contains($0) })
    }

    /// Evens out spellings English names write interchangeably: "ph" is "f", "ck" and a hard
    /// "c" are "k", "chr" is "kr", a soft "c" is "s", "ae" is "e", a leading "ai" is "a",
    /// a final "y", "ey", "ie", "ee" or "i" is "i", any other "y" is "i", a silent "h"
    /// (after a vowel before a consonant or the end, or after g, k, r, d, b, j or w) goes,
    /// and doubled letters are single.
    static func folded(_ word: String) -> String {
        var s = Array(letters(word))
        func replace(_ from: String, _ to: String) {
            let f = Array(from), t = Array(to)
            var out: [Character] = []
            var i = 0
            while i < s.count {
                if i + f.count <= s.count, Array(s[i..<(i + f.count)]) == f {
                    out += t
                    i += f.count
                } else {
                    out.append(s[i])
                    i += 1
                }
            }
            s = out
        }
        replace("ph", "f")
        replace("chr", "kr")
        replace("ck", "k")
        if s.starts(with: ["a", "i"]) { s.remove(at: 1) }
        for (i, c) in s.enumerated() where c == "c" {
            let next = i + 1 < s.count ? s[i + 1] : nil
            if next == "h" { continue }
            s[i] = next.map { "eiy".contains($0) } == true ? "s" : "k"
        }
        replace("ae", "e")
        for ending in ["ey", "ie", "ee"] where s.count > 3 && String(s.suffix(2)) == ending {
            s.removeLast(2)
            s.append("i")
        }
        s = s.map { $0 == "y" ? "i" : $0 }
        var kept: [Character] = []
        for (i, c) in s.enumerated() {
            if c == "h", i > 0 {
                let previous = s[i - 1]
                let next = i + 1 < s.count ? s[i + 1] : nil
                if isVowel(previous), next.map(isVowel) != true { continue }
                if "gkrdbjw".contains(previous) { continue }
            }
            if let last = kept.last, last == c { continue }
            kept.append(c)
        }
        return String(kept)
    }

    /// How a word sounds, roughly: Metaphone's consonants (Lawrence Philips, 1990) with
    /// voicing kept (d, g and v stay apart from t, k and f), "chr" read as "kr" and "y" read
    /// as a vowel after the first letter; plus the first vowel sound, whether the word ends
    /// on a vowel sound, and how many vowel groups it has.
    struct SoundKey: Equatable {
        let consonants: String
        let firstVowel: String
        let endsOnVowel: Bool
        let syllables: Int

        init(_ word: String) {
            let w = Array(SoundAlikeSpelling.letters(word))
            consonants = SoundAlikeSpelling.consonants(w)
            var start = 0
            while start < w.count, !(isVowel(w[start]) || (w[start] == "y" && start > 0)) { start += 1 }
            var end = start
            while end < w.count, isVowel(w[end]) || w[end] == "y" { end += 1 }
            firstVowel = Self.vowelSound(String(w[start..<end]))
            var tail = w
            if tail.count > 2, tail.last == "h", isVowel(tail[tail.count - 2]) { tail.removeLast() }
            if let last = tail.last {
                endsOnVowel = "aiouy".contains(last)
                    || (last == "e" && tail.count > 1 && isVowel(tail[tail.count - 2]))
            } else {
                endsOnVowel = false
            }
            var groups = 0
            var inGroup = false
            for (i, c) in tail.enumerated() {
                let vowel = isVowel(c) || (c == "y" && i > 0)
                if vowel, !inGroup { groups += 1 }
                inGroup = vowel
            }
            if tail.count > 2, tail.last == "e", !isVowel(tail[tail.count - 2]), groups > 1 { groups -= 1 }
            syllables = groups
        }

        private static let sounds: [String: String] = [
            "a": "a", "ai": "a", "ay": "a", "ae": "a", "aa": "a",
            "e": "e", "ee": "e", "ea": "e", "ei": "e", "ey": "e", "eo": "e",
            "i": "i", "y": "i", "ia": "i", "ya": "i", "ie": "i", "yi": "i", "io": "i", "yo": "i",
            "o": "o", "oa": "o", "oe": "o", "au": "o", "aw": "o",
            "oi": "oi", "oy": "oi", "ou": "ou", "ow": "ou",
            "u": "u", "ue": "u", "oo": "u", "ui": "u",
        ]

        private static func vowelSound(_ group: String) -> String {
            sounds[group] ?? sounds[String(group.prefix(2))] ?? sounds[String(group.prefix(1))] ?? ""
        }
    }

    private static func consonants(_ letters: [Character]) -> String {
        var w = letters
        for (prefix, replacement) in [("kn", "n"), ("gn", "n"), ("pn", "n"), ("ae", "e"), ("wr", "r")]
        where w.starts(with: Array(prefix)) {
            w = Array(replacement) + w.dropFirst(prefix.count)
            break
        }
        if w.first == "x" { w[0] = "s" }
        if w.starts(with: ["w", "h"]) { w.remove(at: 1) }
        var single: [Character] = []
        for c in w where !(single.last == c && c != "c") { single.append(c) }
        w = single

        func at(_ i: Int) -> Character? { i >= 0 && i < w.count ? w[i] : nil }
        func vowel(_ c: Character?) -> Bool { c.map { isVowel($0) || $0 == "y" } ?? false }
        func soft(_ c: Character?) -> Bool { c.map { "eiy".contains($0) } ?? false }
        var out: [Character] = []
        for (i, c) in w.enumerated() {
            let next = at(i + 1), previous = at(i - 1)
            if isVowel(c) || (c == "y" && i > 0) {
                if i == 0 { out.append(c) }
                continue
            }
            switch c {
            case "b":
                if !(previous == "m" && i == w.count - 1) { out.append("b") }
            case "c":
                if next == "h" {
                    out.append(previous == "s" || at(i + 2) == "r" ? "k" : "x")
                } else if next == "i", at(i + 2) == "a" {
                    out.append("x")
                } else if soft(next) {
                    if previous != "s" { out.append("s") }
                } else {
                    out.append("k")
                }
            case "d":
                out.append(next == "g" && soft(at(i + 2)) ? "j" : "d")
            case "g":
                if next == "h", !(i + 2 >= w.count || vowel(at(i + 2))) { continue }
                if next == "n", i + 2 == w.count { continue }
                if previous == "d", soft(next) { continue }
                out.append(soft(next) ? "j" : "g")
            case "h":
                if let previous, "cspgt".contains(previous) { continue }
                if i > 0, !vowel(next) { continue }
                out.append("h")
            case "k":
                if previous != "c" { out.append("k") }
            case "p":
                out.append(next == "h" ? "f" : "p")
            case "q":
                out.append("k")
            case "s":
                out.append(next == "h" || (next == "i" && (at(i + 2) == "o" || at(i + 2) == "a")) ? "x" : "s")
            case "t":
                if next == "i", at(i + 2) == "o" || at(i + 2) == "a" {
                    out.append("x")
                } else if next == "h" {
                    out.append("0")
                } else if !(next == "c" && at(i + 2) == "h") {
                    out.append("t")
                }
            case "w":
                if vowel(next) { out.append("w") }
            case "x":
                out += ["k", "s"]
            case "y":
                if vowel(next) { out.append("y") }
            case "z":
                out.append("s")
            default:
                out.append(c)
            }
        }
        var key: [Character] = []
        for c in out where key.last != c { key.append(c) }
        return String(key)
    }

    private static func isVowel(_ c: Character) -> Bool {
        "aeiou".contains(c)
    }

    /// Edits (insert, delete, substitute, swap two neighbours) from `a` to `b`, or nil past `limit`.
    private static func editDistance(_ a: String, _ b: String, limit: Int) -> Int? {
        let a = Array(a), b = Array(b)
        guard abs(a.count - b.count) <= limit else { return nil }
        var d = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in stride(from: 1, through: a.count, by: 1) {
            for j in stride(from: 1, through: b.count, by: 1) {
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        return d[a.count][b.count] <= limit ? d[a.count][b.count] : nil
    }

    // MARK: - Words

    private static func words(in text: String) -> [Word] {
        var words: [Word] = []
        var start: String.Index?
        for index in text.indices {
            let c = text[index]
            if c.isLetter || c.isNumber || c == "'" || c == "’" {
                if start == nil { start = index }
            } else if let s = start {
                append(s..<index, of: text, to: &words)
                start = nil
            }
        }
        if let s = start { append(s..<text.endIndex, of: text, to: &words) }
        return words
    }

    private static func append(_ range: Range<String.Index>, of text: String, to words: inout [Word]) {
        var word = text[range]
        while let last = word.last, last == "'" || last == "’" { word = word.dropLast() }
        guard let first = word.first, first.isLetter else { return }
        var stem = String(word), possessive = ""
        for suffix in ["'s", "’s"] where stem.hasSuffix(suffix) {
            stem.removeLast(2)
            possessive = suffix
        }
        guard !stem.contains("'"), !stem.contains("’") else { return }
        let end = text.index(range.lowerBound, offsetBy: stem.count + possessive.count)
        words.append(Word(range: range.lowerBound..<end, stem: stem, possessive: possessive))
    }

    /// Whether only spaces, quotes or an opening bracket separate the word from the text's
    /// start or the end of a sentence, where every word has a capital.
    private static func startsSentence(_ index: String.Index, in text: String) -> Bool {
        var i = index
        while i > text.startIndex {
            i = text.index(before: i)
            let c = text[i]
            if c == " " || c == "\t" || "\"“”'‘(".contains(c) { continue }
            return ".!?…:\n".contains(c)
        }
        return true
    }
}

/// One learned dictation fix: words the speech model keeps getting wrong, and what you meant.
struct DictationCorrection: Equatable, Sendable {
    let heard: String
    let meant: String
}

/// Applies learned dictation fixes after transcription, with word boundaries and case.
enum DictationCorrections {
    static let maxPhraseWords = 3
    private static let joiners: Set<Character> = ["-", "_", "/", "\\", "@", "#", "&", "+", "=", "~", "*", "."]

    /// Replaces each heard word or phrase (matched ignoring case, whole words only, never
    /// inside a longer word or a hyphenated, dotted, or slashed token) with what you meant.
    /// The meant spelling is kept when it has capitals; otherwise it follows the original's
    /// capitalization, so a fix at a sentence start still starts the sentence. `maxWords` is
    /// the longest heard phrase that matches: Word replacements allow 8.
    static func apply(_ corrections: [DictationCorrection], to text: String, maxWords: Int = maxPhraseWords) -> String {
        guard !corrections.isEmpty, !text.isEmpty else { return text }
        var table: [[String]: String] = [:]
        var longest = 1
        for correction in corrections {
            let keys = DictationText.words(in: correction.heard).map { DictationText.key($0.text) }
            let meant = correction.meant.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keys.isEmpty, keys.count <= maxWords, !meant.isEmpty, table[keys] == nil else { continue }
            table[keys] = meant
            longest = max(longest, keys.count)
        }
        guard !table.isEmpty else { return text }

        let words = DictationText.words(in: text)
        var output = ""
        output.reserveCapacity(text.count)
        var copied = text.startIndex
        var index = 0
        while index < words.count {
            var matched = 0
            for count in stride(from: min(longest, words.count - index), through: 1, by: -1) {
                let window = Array(words[index..<(index + count)])
                guard isJoinedBySpaces(window, in: text) else { continue }
                let lower = window[0].range.lowerBound
                var upper = window[count - 1].range.upperBound
                var keys = window.map { DictationText.key($0.text) }
                var suffix = ""
                var meant = table[keys]
                if meant == nil, let last = keys.last, last.count > 2, last.hasSuffix("'s") {
                    keys[count - 1] = String(last.dropLast(2))
                    if let stemMeant = table[keys] {
                        meant = stemMeant
                        suffix = String(window[count - 1].text.suffix(2))
                        upper = text.index(upper, offsetBy: -2)
                    }
                }
                guard let meant, isBounded(lower..<window[count - 1].range.upperBound, in: text) else { continue }
                output.append(contentsOf: text[copied..<lower])
                output.append(matchCase(meant, like: String(text[lower..<upper])))
                output.append(suffix)
                copied = window[count - 1].range.upperBound
                matched = count
                break
            }
            index += max(1, matched)
        }
        output.append(contentsOf: text[copied...])
        return output
    }

    /// Learned spellings with capitals ("Claude", "OpenCode"), which formatting must not undo.
    static func spellings(_ corrections: [DictationCorrection]) -> [String] {
        corrections.map(\.meant).filter { $0.contains(where: \.isUppercase) }
    }

    static func matchCase(_ meant: String, like original: String) -> String {
        let letters = original.filter(\.isLetter)
        if letters.count >= 2, letters == letters.uppercased(), letters != letters.lowercased() {
            return meant.uppercased()
        }
        if meant.contains(where: \.isUppercase) { return meant }
        if let first = original.first(where: \.isLetter), first.isUppercase, let head = meant.first {
            return head.uppercased() + meant.dropFirst()
        }
        return meant
    }

    private static func isJoinedBySpaces(_ window: [DictationWord], in text: String) -> Bool {
        for index in window.indices.dropFirst() {
            let gap = text[window[index - 1].range.upperBound..<window[index].range.lowerBound]
            guard !gap.isEmpty, gap.allSatisfy({ $0 == " " || $0 == "\t" }) else { return false }
        }
        return true
    }

    /// Not part of a longer token: no joiner right before, and none right after except a
    /// sentence-ending period.
    private static func isBounded(_ range: Range<String.Index>, in text: String) -> Bool {
        if range.lowerBound > text.startIndex, joiners.contains(text[text.index(before: range.lowerBound)]) {
            return false
        }
        guard range.upperBound < text.endIndex else { return true }
        let next = text[range.upperBound]
        guard joiners.contains(next) else { return true }
        guard next == "." else { return false }
        let afterDot = text.index(after: range.upperBound)
        guard afterDot < text.endIndex else { return true }
        let following = text[afterDot]
        return following.isWhitespace || following == "." || "\"”’')]".contains(following)
    }
}

// MARK: - The user's vocabulary, as dictation uses it

/// A snapshot of My Words and the learned fixes. `current` is re-read each time the keyboard appears and after a
/// fix is learned; the speech backend and the dictation pipeline read it.
struct DictationVocabulary: Equatable {
    var terms: [VocabularyTerm] = []
    var replacements: [WordReplacement] = []
    /// Learned fixes that are on (`DictationLearningRule.active`).
    var learned: [LearnedDictationFix] = []
    /// Contact names go to SpeechAnalyzer as hints (`lexiconHints` keeps or drops them).
    var includeContacts = true
    /// Language for the sound-alike pass (English only).
    var language = Locale.preferredLanguages.first ?? "en"

    static var current = DictationVocabulary()

    /// The text field's names and terms for the dictation in progress (`FieldVocabulary.extract`), set when it
    /// starts (`KeyboardViewModel.fieldWordsWillStartDictation`), empty with the setting off or in private fields.
    /// Kept apart from `current`, which is re-read on every appearance.
    static var fieldWords: [String] = []

    /// `learnedRecords`: the learned-fix records to use (nil: the App Group's).
    static func load(learnedRecords: [LearnedDictationFix]? = nil) -> DictationVocabulary {
        var vocabulary = DictationVocabulary()
        if AppGroupConfig.myWordsEnabled {
            vocabulary.terms = AppGroupConfig.vocabularyTerms
            vocabulary.replacements = AppGroupConfig.wordReplacements
        }
        if AppGroupConfig.learnFromDictationEdits {
            vocabulary.learned = DictationLearningRule.active(learnedRecords ?? AppGroupConfig.learnedDictationFixes)
        }
        vocabulary.includeContacts = AppGroupConfig.includeContactNamesInDictation
        return vocabulary
    }

    static func reload(learnedRecords: [LearnedDictationFix]? = nil) { current = load(learnedRecords: learnedRecords) }

    var isEmpty: Bool { terms.isEmpty && replacements.isEmpty && learned.isEmpty }

    /// Heard → written, in priority order: your replacements, your sounds-like spellings, then learned fixes.
    /// For the same heard words the first one wins.
    var corrections: [DictationCorrection] {
        replacements.map { DictationCorrection(heard: $0.heard, meant: $0.write) }
            + terms.flatMap { term in term.soundsLike.map { DictationCorrection(heard: $0, meant: term.written) } }
            + learned.map { DictationCorrection(heard: $0.heard, meant: $0.meant) }
    }

    /// Spellings kept exactly wherever their letters appear (case, spaces, hyphen and possessive aware): your
    /// words, replacements written with capitals, and learned fixes with capitals.
    var spellings: [String] {
        terms.map(\.written)
            + replacements.map(\.write).filter { $0.contains(where: \.isUppercase) && DictationText.words(in: $0).count <= 4 }
            + DictationCorrections.spellings(learned.map { DictationCorrection(heard: $0.heard, meant: $0.meant) })
    }

    /// The finished transcript with your words applied. Runs before cleanup, so the model sees the right names.
    func apply(to transcript: String) -> String {
        guard !isEmpty, !transcript.isEmpty else { return transcript }
        var text = DictationCorrections.apply(corrections, to: transcript, maxWords: MyWordsRules.maxWords)
        text = VocabularySpelling.apply(spellings, to: text)
        text = SoundAlikeSpelling.apply(terms.map(\.written), to: text, language: language)
        return text
    }

    /// `apply(to:)`, also saying whether your own words changed anything and whether a learned fix did.
    func applyReporting(to transcript: String) -> (text: String, usedMyWords: Bool, usedLearned: Bool) {
        let text = apply(to: transcript)
        guard text != transcript else { return (text, false, false) }
        guard !learned.isEmpty else { return (text, true, false) }
        var mine = self
        mine.learned = []
        let withoutLearned = mine.apply(to: transcript)
        return (text, withoutLearned != transcript, withoutLearned != text)
    }

    /// Puts your spellings back after cleanup (which may lower-case them, as Casual does), then the field's words
    /// (`applyFieldWords`). Idempotent.
    func finalSpelling(_ text: String, fieldWords: [String] = DictationVocabulary.fieldWords) -> String {
        guard !text.isEmpty else { return text }
        let spelled = isEmpty ? text : VocabularySpelling.apply(spellings, to: text)
        return applyFieldWords(spelled, fieldWords: fieldWords)
    }

    /// The text field's words spelled in the transcript, never over your own words and never in place of a word the
    /// keyboard's dictionary knows (`FieldVocabulary.spell`). Runs after `apply(to:)`.
    func applyFieldWords(_ text: String, fieldWords: [String] = DictationVocabulary.fieldWords,
                         isProtected: (String) -> Bool = DictationVocabulary.isDictionaryWord) -> String {
        guard !fieldWords.isEmpty, !text.isEmpty else { return text }
        let mine = Set(spellings.map(VocabularySpelling.normalizedKey))
        let terms = fieldWords.filter { !mine.contains(VocabularySpelling.normalizedKey($0)) }
        return FieldVocabulary.spell(terms, in: text, language: language, isProtected: isProtected)
    }

    /// A lower-cased word the keyboard's dictionary (the language model's word list) knows.
    static func isDictionaryWord(_ lower: String) -> Bool {
        LanguageModel.shared?.contains(lower) == true
    }

    static let maxHints = 100

    /// SpeechAnalyzer's contextual strings: your words first, then learned spellings, then short replacement
    /// outputs, then the text field's words (`fieldWords`), then `lexicon` (contact names and Text Replacement
    /// phrases, already filtered by `lexiconHints`). No duplicates, at most 100.
    func hints(fieldWords: [String] = DictationVocabulary.fieldWords, appendingLexicon lexicon: [String]) -> [String] {
        let replacementWords = replacements.map(\.write).filter {
            DictationText.words(in: $0).count <= 3 && !$0.contains("@") && $0.contains(where: \.isLetter)
        }
        var seen = Set<String>()
        var hints: [String] = []
        for term in terms.map(\.written) + learned.map(\.meant) + replacementWords + fieldWords + lexicon {
            let key = VocabularySpelling.normalizedKey(term)
            guard key.count >= 2, seen.insert(key).inserted else { continue }
            hints.append(term)
            if hints.count == Self.maxHints { break }
        }
        return hints
    }

    /// The keyboard's `UILexicon` entries as dictation hints: Text Replacement phrases always, contact names
    /// (entries whose input is their own text) only with Include Contact Names on.
    static func lexiconHints(_ entries: [(input: String, text: String)], includeContacts: Bool) -> [String] {
        var seen = Set<String>()
        var hints: [String] = []
        for entry in entries {
            let isContactName = entry.input.trimmingCharacters(in: .whitespaces) == entry.text.trimmingCharacters(in: .whitespaces)
            guard includeContacts || !isContactName else { continue }
            guard entry.text.count > 2, seen.insert(entry.text.lowercased()).inserted else { continue }
            hints.append(entry.text)
            if hints.count == maxHints { break }
        }
        return hints
    }

    /// Lower-cased single words autocorrect must leave alone: the words of your terms, replacement outputs and
    /// learned fixes.
    var knownWords: Set<String> { Set(writtenWords.map { $0.lowercased() }) }

    /// The same words as you write them ("McKenna"), in the order you added them.
    var writtenWords: [String] {
        var words: [String] = []
        for phrase in writtenPhrases {
            for word in DictationText.words(in: phrase) where word.text.count >= 2 {
                words.append(word.text)
            }
        }
        return words
    }

    /// What Slide to Type learns from: the same words, and a double name whole ("Anne-Marie", not only Anne and Marie).
    var swipeWords: [String] { writtenPhrases + writtenWords }

    private var writtenPhrases: [String] { terms.map(\.written) + replacements.map(\.write) + learned.map(\.meant) }
}
