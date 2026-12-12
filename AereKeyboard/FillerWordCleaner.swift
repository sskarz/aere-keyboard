import Foundation

/// Deterministic, rule-based dictation cleanup: the Remove Fillers style without Apple Intelligence, the
/// safety net for every style when the model's output fails the sanity check or times out, and a final pass over
/// an accepted rewrite (`DictationCleanupOutputCheck.finish`).
///
/// - Drops filler tokens (um, uh, ah, er, erm, hmm …) as whole words only, so "umbrella" and "her" are untouched.
/// - Drops verbal tics where their role is unambiguous (`removeVerbalTics`): "like," and "you know," / "I mean,"
///   set off by commas, "kinda" / "sorta", "Okay, so" / "So yeah" openers, a "Yeah," / "And," / "So" that only
///   starts a later sentence, a trailing ", yeah", and leftover fragments such as "Though." or "Um, but, yeah".
///   "like" and "so" inside a sentence are kept: they are too often real words ("I like it so much").
/// - Keeps only the corrected value of a spoken self-correction between two numbers, weekdays, months or names
///   ("Tuesday, no wait, Wednesday" → "Wednesday", "at 3, sorry, at 4" → "at 4", "Sarah, I mean Sandra" →
///   "Sandra", "at 5 nevermind lets do 6" → "at 6"), and splices in a value the next sentence only restates ("I'm
///   thinking around 5. Actually, nevermind, let's do 6." → "I'm thinking around 6.": `resolveRestatedValues`).
/// - Collapses immediate repeats ("I I think", "the the", "I want I want to") except common intentional
///   doubles ("had had", "that that", "very very", "bye bye" …).
/// - Removes spaces before punctuation, drops stray leading punctuation, capitalizes the first letter, letters
///   after a sentence end, and a lone "i".
enum FillerWordCleaner {
    /// Filler words, matched against a token's lower-cased letters.
    static let fillers: Set<String> = ["um", "umm", "ummm", "uh", "uhh", "uhhh", "uhm", "ah", "ahh", "ahhh", "er", "erm",
                                       "hmm", "hmmm", "hm", "mmm"]

    /// Hedges dropped wherever they appear ("I'm kinda torn" → "I'm torn").
    static let hedges: Set<String> = ["kinda", "sorta"]

    /// Words that only start a sentence as a tic when a comma follows ("And, um, yeah, the rest is fine").
    static let leadingTics: Set<String> = ["and", "but", "so", "yeah", "yep", "yup", "well", "like", "okay", "ok", "oh",
                                           "anyway", "anyways", "alright", "basically"]
    /// The first sentence may be a real reply ("Yeah, sounds good", "Okay, see you then"): only these go there.
    static let firstSentenceLeadingTics: Set<String> = ["so", "like", "basically", "anyway", "anyways"]
    /// Two-word openers dropped together, commas or not ("Okay, so the app works" → "The app works").
    static let ticOpeners: [[String]] = [["okay", "so"], ["ok", "so"], ["so", "yeah"], ["yeah", "so"], ["alright", "so"],
                                         ["and", "yeah"], ["but", "yeah"], ["so", "basically"], ["so", "anyway"]]
    /// A sentence made only of these is a leftover ("Though.", "Um, but, yeah", "Or whatever.") when the line has
    /// other sentences. The first sentence keeps "yeah" / "okay": it may be the whole answer.
    static let fragmentWords: Set<String> = ["and", "but", "so", "or", "yeah", "yep", "yup", "okay", "ok", "oh", "well",
                                             "like", "though", "anyway", "anyways", "whatever", "you", "know", "i", "mean",
                                             "alright", "basically"]
    private static let replyWords: Set<String> = ["yeah", "yep", "yup", "okay", "ok", "oh", "well", "alright"]

    /// Words whose immediate repeat is usually intentional, so it is kept.
    static let allowedRepeats: Set<String> = ["had", "that", "is", "very", "really", "bye", "no", "yeah", "yes", "ha", "haha", "now", "well", "so", "go", "knock"]

    static func clean(_ text: String) -> String {
        text
            .components(separatedBy: "\n")
            .map(cleanLine)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The dictation language's cleanup: English (and any language without rules) is `clean(_:)` exactly; Spanish,
    /// French, German and Portuguese drop their own hesitation sounds and comma-set filler phrases, collapse
    /// stutters, and fix spacing and capitals (`LanguageFillers`). English's tics, self-corrections and lone "i"
    /// stay English only: their cue words mean other things elsewhere.
    static func clean(_ text: String, language: String?) -> String {
        guard let rules = LanguageFillers.rules(for: language) else { return clean(text) }
        return text
            .components(separatedBy: "\n")
            .map { cleanLine($0, rules: rules) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanLine(_ line: String, rules: LanguageFillers) -> String {
        var tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(Token.init)
        tokens = removing(Set(tokens.indices.filter { rules.isHesitation(tokens[$0].key) }), from: tokens)
        tokens = removing(rules.fillerPhraseIndices(in: tokens), from: tokens)
        tokens = collapseRepeats(tokens, allowed: rules.allowedRepeats)
        var out = tokens.map(\.text).joined(separator: " ")
        out = fixPunctuationSpacing(out, keepsSpaceBeforeHighMarks: rules.spaceBeforeHighMarks)
        return capitalize(out, pronounI: false)
    }

    // MARK: - Tokens

    /// A whitespace-separated chunk split into leading punctuation, the word, and trailing punctuation.
    struct Token: Equatable {
        var leading: String
        var core: String
        var trailing: String

        init(_ chunk: Substring) {
            var start = chunk.startIndex
            var end = chunk.endIndex
            while start < end, !Token.isWordCharacter(chunk[start]) { start = chunk.index(after: start) }
            while end > start, !Token.isWordCharacter(chunk[chunk.index(before: end)]) { end = chunk.index(before: end) }
            leading = String(chunk[chunk.startIndex..<start])
            core = String(chunk[start..<end])
            trailing = String(chunk[end..<chunk.endIndex])
        }

        var text: String { leading + core + trailing }
        var key: String { core.lowercased() }
        var isFiller: Bool { FillerWordCleaner.fillers.contains(key) }

        static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber }
    }

    private static let sentenceEnders: Set<Character> = [".", "!", "?"]

    /// True when `clean` would drop or change a word (not just punctuation or capitals): the transcript has a
    /// filler, tic, repeat or self-correction in it.
    static func changesWords(_ text: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.split(whereSeparator: { $0.isWhitespace }).map { Token($0).key }.filter { !$0.isEmpty }
        }
        return words(text) != words(clean(text))
    }

    private static func cleanLine(_ line: String) -> String {
        var tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(Token.init)
        tokens = removeFillers(tokens)
        tokens = resolveSelfCorrections(tokens)
        tokens = resolveRestatedValues(tokens)
        tokens = removeVerbalTics(tokens)
        tokens = collapseRepeats(tokens)
        var out = tokens.map(\.text).joined(separator: " ")
        out = fixPunctuationSpacing(out)
        return capitalize(out)
    }

    private static func removeFillers(_ tokens: [Token]) -> [Token] {
        removing(Set(tokens.indices.filter { tokens[$0].isFiller }), from: tokens)
    }

    /// Drops the tokens at `indices`. A sentence end on a dropped word moves onto the previous kept word (replacing
    /// a dangling comma: "… go um." → "… go."), and a dropped word's leading quote or bracket onto the next one.
    static func removing(_ indices: Set<Int>, from tokens: [Token]) -> [Token] {
        guard !indices.isEmpty else { return tokens }
        var kept: [Token] = []
        var pendingLeading = ""
        for (index, token) in tokens.enumerated() {
            guard indices.contains(index) else {
                var token = token
                if !pendingLeading.isEmpty { token.leading = pendingLeading + token.leading; pendingLeading = "" }
                kept.append(token)
                continue
            }
            pendingLeading += token.leading.filter { "\"“‘([".contains($0) }
            if let end = token.trailing.first(where: { sentenceEnders.contains($0) }), !kept.isEmpty {
                var last = kept[kept.count - 1]
                if !last.trailing.contains(where: { sentenceEnders.contains($0) }) {
                    last.trailing = last.trailing.filter { !",;:".contains($0) } + String(end)
                    kept[kept.count - 1] = last
                }
            }
        }
        return kept
    }

    // MARK: - Verbal tics

    /// Index ranges of the sentences in a line: a sentence ends at a word with ".", "!" or "?" after it.
    private static func sentenceRanges(_ tokens: [Token]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        for (index, token) in tokens.enumerated() where token.trailing.contains(where: { sentenceEnders.contains($0) }) {
            ranges.append(start..<(index + 1))
            start = index + 1
        }
        if start < tokens.count { ranges.append(start..<tokens.count) }
        return ranges
    }

    /// Words before which "you know" is a real question or clause ("do you know", "if you know").
    private static let youKnowVerbs: Set<String> = ["do", "did", "does", "don't", "didn't", "if", "would", "will",
                                                    "you'll", "to", "what", "as", "let", "whether", "might", "could"]

    /// After a sentence-initial "so" these mean it is a discourse marker ("So can you…"), not "so far" / "so much".
    private static let discourseFollowers: Set<String> = [
        "i", "we", "you", "they", "he", "she", "it", "it's", "i'm", "we're", "you're", "they're", "i'll", "we'll", "i've",
        "can", "could", "would", "will", "should", "do", "did", "the", "my", "our", "your", "if", "now", "then", "let's",
        "there", "there's", "this", "what", "how", "when", "where", "why", "basically", "anyway",
    ]

    static func removeVerbalTics(_ tokens: [Token]) -> [Token] {
        var drop = Set<Int>()
        func endsSentence(_ i: Int) -> Bool { tokens[i].trailing.contains(where: { sentenceEnders.contains($0) }) }
        func hasComma(_ i: Int) -> Bool { tokens[i].trailing.hasPrefix(",") }

        // Inside a sentence: hedges and comma-delimited "like", "you know", "I mean".
        for i in tokens.indices {
            let key = tokens[i].key
            if hedges.contains(key) { drop.insert(i) }
            if key == "like", hasComma(i) { drop.insert(i) }
            guard i + 1 < tokens.count, tokens[i].trailing.isEmpty else { continue }
            let next = tokens[i + 1].key
            let startsClause = i == 0 || endsSentence(i - 1) || hasComma(i - 1)
            if key == "you", next == "know", i == 0 || !youKnowVerbs.contains(tokens[i - 1].key),
               hasComma(i + 1) || (startsClause && endsSentence(i + 1)) {
                drop.formUnion([i, i + 1])
            }
            if key == "i", next == "mean", hasComma(i + 1), startsClause { drop.formUnion([i, i + 1]) }
        }

        let ranges = sentenceRanges(tokens)
        for (number, range) in ranges.enumerated() {
            let isFirst = number == 0
            let words = range.filter { !drop.contains($0) && !tokens[$0].core.isEmpty }
            guard !words.isEmpty else { continue }
            // A leftover fragment: "Though.", "Um, but, yeah".
            let fragmentSet = isFirst ? fragmentWords.subtracting(replyWords) : fragmentWords
            if ranges.count > 1, words.allSatisfy({ fragmentSet.contains(tokens[$0].key) }) {
                drop.formUnion(range)
                continue
            }
            var next = 0
            // "Okay, so …", "So yeah, …".
            if words.count > 2, ticOpeners.contains([tokens[words[0]].key, tokens[words[1]].key]),
               !endsSentence(words[0]) {
                drop.formUnion(words[0...1])
                next = 2
            }
            // "And, yeah, the rest is fine" → "The rest is fine"; a later sentence's "So can you…" → "Can you…".
            let allowed = isFirst ? firstSentenceLeadingTics : leadingTics
            while next < words.count - 1 {
                let token = tokens[words[next]]
                if allowed.contains(token.key) && hasComma(words[next]) {
                    drop.insert(words[next])
                    next += 1
                } else {
                    if !isFirst && token.key == "so" && token.trailing.isEmpty,
                       discourseFollowers.contains(tokens[words[next + 1]].key) {
                        drop.insert(words[next])
                    }
                    break
                }
            }
            // "…it's fine, yeah." → "…it's fine."
            if words.count >= 3, let last = words.last, ["yeah", "yep"].contains(tokens[last].key),
               hasComma(words[words.count - 2]) {
                drop.insert(last)
            }
        }
        return removing(drop, from: tokens)
    }

    // MARK: - Self-corrections

    /// Cues for a spoken self-correction between two values ("3, no wait, 4").
    static let correctionCues: [[String]] = [
        ["no", "wait"], ["no", "actually"], ["no", "sorry"], ["actually", "nevermind"], ["actually", "never", "mind"],
        ["sorry"], ["i", "mean"], ["actually"], ["wait"], ["or", "rather"], ["make", "that"], ["make", "it"],
        ["never", "mind"], ["nevermind"], ["scratch", "that"], ["no"],
    ]

    /// Words that may stand between a correction cue and the new value ("at 5, nevermind, let's do 6", "10 minutes.
    /// Actually, more like 20.") without saying anything new.
    static let bridgeWords: Set<String> = ["let's", "lets", "do", "make", "it", "like", "more", "maybe", "say", "about",
                                           "around", "at", "on", "in", "by", "just", "instead", "then", "the", "for"]
    private static let prepositions: Set<String> = ["on", "at", "in", "by", "around", "for", "until", "till", "from", "to", "before", "after"]

    private static let weekdays: Set<String> = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    private static let months: Set<String> = ["january", "february", "march", "april", "may", "june", "july", "august",
                                              "september", "october", "november", "december"]
    private static let numberWords: Set<String> = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
                                                   "ten", "eleven", "twelve", "fifteen", "twenty", "thirty", "forty", "fifty",
                                                   "hundred", "noon", "midnight"]

    /// What kind of value a word is, for matching the two sides of a self-correction; nil for an ordinary word.
    private static func valueKind(_ key: String) -> Int? {
        if let first = key.first, first.isNumber { return 0 }
        if numberWords.contains(key) { return 0 }
        if weekdays.contains(key) || ["today", "tonight", "tomorrow"].contains(key) { return 1 }
        if months.contains(key) && key != "may" && key != "march" { return 2 }
        return nil
    }

    /// "Tuesday, no wait, Wednesday" → "Wednesday"; "at 3, sorry, at 4" → "at 4". Only between two values of the
    /// same kind (numbers and times, weekdays, months), where the correction is unambiguous.
    static func resolveSelfCorrections(_ tokens: [Token]) -> [Token] {
        var result = tokens
        var i = 0
        // A capitalized word inside a sentence: a name ("with Sarah, I mean Sandra").
        func isName(_ index: Int) -> Bool {
            index > 0 && !result[index - 1].trailing.contains(where: { sentenceEnders.contains($0) })
                && result[index].core.first?.isUppercase == true && result[index].key != "i" && valueKind(result[index].key) == nil
        }
        func kindOf(_ index: Int) -> Int? { valueKind(result[index].key) ?? (isName(index) ? 3 : nil) }
        while i < result.count {
            guard let kind = kindOf(i) else { i += 1; continue }
            var replaced = false
            for cue in correctionCues where i + cue.count + 1 < result.count {
                let cueRange = (i + 1)...(i + cue.count)
                guard cueRange.map({ result[$0].key }) == cue,
                      cueRange.dropLast().allSatisfy({ result[$0].trailing.isEmpty || result[$0].trailing == "," }) else { continue }
                var b = i + cue.count + 1
                // "at 3, sorry, at 4": the repeated preposition goes with the correction.
                if i > 0, b + 1 < result.count, result[b].key == result[i - 1].key, kindOf(b + 1) == kind {
                    b += 1
                }
                // "at 5 nevermind lets do 6": up to three bridge words in the same sentence, never across one.
                if !result[i].trailing.contains(where: { sentenceEnders.contains($0) }) {
                    var bridged = 0
                    while bridged < 3, b + 1 < result.count, valueKind(result[b].key) == nil,
                          bridgeWords.contains(result[b].key), result[b].trailing.isEmpty {
                        b += 1
                        bridged += 1
                    }
                }
                // The same value again ("5. Wait, 5 or 6?") is not a correction.
                guard kindOf(b) == kind, kind != 3 || cue != ["no"], result[b].key != result[i].key else { continue }
                var corrected = result[b]
                corrected.leading = result[i].leading
                if result[i].trailing.contains(where: { sentenceEnders.contains($0) }) { corrected.trailing = result[i].trailing }
                result.replaceSubrange(i...b, with: [corrected])
                replaced = true
                break
            }
            if !replaced { i += 1 }
        }
        return result
    }

    /// A sentence that only restates a value of the sentence before, after a correction cue: "I'll be there in 10
    /// minutes. Actually, more like 20." → "I'll be there in 20 minutes."; "I'm thinking around 5. Actually,
    /// nevermind, let's do 6." → "I'm thinking around 6."; "Book a table for four at 7:30. Wait, make it six at 8."
    /// → "Book a table for six at 8."; "Call Dad tomorrow. Or rather, on Sunday." → "Call Dad on Sunday." The
    /// repair may hold only the new values, words of the sentence it corrects and bridge words, so anything that
    /// says more ("Actually, the concert starts at 7, so…") is left to the model.
    static func resolveRestatedValues(_ tokens: [Token]) -> [Token] {
        var result = tokens
        var searchFrom = 1
        while true {
            let ranges = sentenceRanges(result)
            guard let index = ranges.indices.first(where: { $0 >= searchFrom }) else { return result }
            searchFrom = index + 1
            let previous = ranges[index - 1], repair = ranges[index]
            // The cue run: tics, then at least one cue ("Oh wait,", "Hmm, actually, nevermind,", "I mean").
            var k = repair.lowerBound
            while k < repair.upperBound, ["oh", "okay", "ok", "so", "well"].contains(result[k].key) { k += 1 }
            var sawCue = false
            cueLoop: while k < repair.upperBound {
                for cue in correctionCues.sorted(by: { $0.count > $1.count }) where k + cue.count <= repair.upperBound
                    && (k..<(k + cue.count)).map({ result[$0].key }) == cue {
                    let last = k + cue.count - 1
                    // A single "actually" / "sorry" / "wait" / "no" only counts set off by a comma.
                    if cue.count == 1, ["actually", "sorry", "wait", "no"].contains(cue[0]), !result[last].trailing.hasPrefix(",") { continue }
                    sawCue = true
                    k += cue.count
                    continue cueLoop
                }
                break
            }
            guard sawCue, k < repair.upperBound else { continue }
            let repairWords = Array(k..<repair.upperBound)
            let previousKeys = Set(previous.map { result[$0].key })
            guard repairWords.allSatisfy({ valueKind(result[$0].key) != nil || bridgeWords.contains(result[$0].key)
                || previousKeys.contains(result[$0].key) }) else { continue }
            let newValues = repairWords.filter { valueKind(result[$0].key) != nil }
            let oldValues = previous.filter { valueKind(result[$0].key) != nil }
            guard !newValues.isEmpty, oldValues.count >= newValues.count else { continue }
            let targets = Array(oldValues.suffix(newValues.count))
            guard zip(targets, newValues).allSatisfy({ valueKind(result[$0].key) == valueKind(result[$1].key) }) else { continue }
            var corrected = Array(result[previous])
            var inserted = 0
            for (old, new) in zip(targets, newValues) {
                let position = old - previous.lowerBound + inserted
                corrected[position].core = result[new].core
                // "tomorrow" → "on Sunday": the repair's preposition comes along when the old value had none.
                if new > k, prepositions.contains(result[new - 1].key),
                   position == 0 || !prepositions.contains(corrected[position - 1].key) {
                    var preposition = result[new - 1]
                    preposition.leading = corrected[position].leading
                    preposition.trailing = ""
                    corrected[position].leading = ""
                    corrected.insert(preposition, at: position)
                    inserted += 1
                }
            }
            result.replaceSubrange(previous.lowerBound..<repair.upperBound, with: corrected)
            searchFrom = index
        }
    }

    /// Drops the first of two identical words (and the first of two identical word pairs) with nothing between them.
    private static func collapseRepeats(_ tokens: [Token], allowed: Set<String> = allowedRepeats) -> [Token] {
        var result = tokens
        var changed = true
        while changed {
            changed = false
            // Single words: "I I think" → "I think".
            var i = 0
            while i + 1 < result.count {
                let a = result[i], b = result[i + 1]
                if !a.core.isEmpty, a.key == b.key, a.trailing.isEmpty, b.leading.isEmpty,
                   !allowed.contains(a.key) {
                    var merged = b
                    merged.leading = a.leading
                    result[i + 1] = merged
                    result.remove(at: i)
                    changed = true
                } else {
                    i += 1
                }
            }
            // Word pairs: "I want I want to go" → "I want to go".
            i = 0
            while i + 3 < result.count {
                let pair1 = result[i...i + 1], pair2 = result[i + 2...i + 3]
                let plain = (pair1 + pair2).allSatisfy { !$0.core.isEmpty } &&
                    pair1.allSatisfy { $0.trailing.isEmpty } && pair2.first!.leading.isEmpty
                if plain, pair1.map(\.key) == pair2.map(\.key) {
                    var first = result[i + 2]
                    first.leading = result[i].leading
                    result[i + 2] = first
                    result.removeSubrange(i...i + 1)
                    changed = true
                } else {
                    i += 1
                }
            }
        }
        return result
    }

    /// `keepsSpaceBeforeHighMarks`: French keeps its space before "?", "!", ";" and ":".
    private static func fixPunctuationSpacing(_ text: String, keepsSpaceBeforeHighMarks: Bool = false) -> String {
        var s = text
        // "word , next" → "word, next"
        s = s.replacingOccurrences(of: keepsSpaceBeforeHighMarks ? "\\s+([.,])" : "\\s+([.,!?;:])", with: "$1",
                                   options: .regularExpression)
        // ",," / ", ." left behind by removals → the stronger mark.
        s = s.replacingOccurrences(of: "[,;:]+([.!?])", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: ",{2,}", with: ",", options: .regularExpression)
        s = s.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
        // A sentence can't start with a comma (e.g. after "Um," was removed).
        s = s.replacingOccurrences(of: "^[\\s,;:]+", with: "", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Words whose period is part of the word ("a.m.", "Dr.").
    static let abbreviations: Set<String> = ["a.m.", "p.m.", "e.g.", "i.e.", "etc.", "vs.", "mr.", "mrs.", "ms.", "dr.",
                                             "st.", "jr.", "sr.", "approx."]

    private static func isAbbreviation(_ word: String) -> Bool {
        let core = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"“‘'(["))
        return abbreviations.contains(core)
    }

    private static func capitalize(_ text: String, pronounI: Bool = true) -> String {
        // Lone "i" (and "i'm", "i've", "i'll", "i'd") → "I".
        var s = pronounI
            ? text.replacingOccurrences(of: "\\bi\\b(?=$|[\\s'’,!?;:]|\\.(?!e\\.))", with: "I", options: .regularExpression)
            : text
        var out = ""
        out.reserveCapacity(s.count)
        var capitalizeNext = true
        var previous: Character?
        var word = "" // the current whitespace-separated chunk, lower-cased
        for c in s {
            if capitalizeNext, c.isLetter {
                out.append(contentsOf: c.uppercased())
                capitalizeNext = false
            } else {
                out.append(c)
                if c.isLetter || c.isNumber { capitalizeNext = false }
            }
            // "8 a.m. flight", "Dr. Lee": a period that belongs to an abbreviation doesn't end the sentence.
            if c.isWhitespace, let p = previous, sentenceEnders.contains(p), !(p == "." && isAbbreviation(word)) {
                capitalizeNext = true
            }
            word = c.isWhitespace ? "" : word + c.lowercased()
            previous = c
        }
        s = out
        return s
    }
}

/// Hesitation sounds and filler phrases per language. Each language trims only its own sounds: English "er" is
/// German's "er" (he), "um" is Portuguese's "um" (a), Spanish "e" is "and". The sounds follow Hex's lists
/// (`TranscriptFormatter.fillerPattern`, `SpokenCleanupRules`: Spanish "eh", "em", "mmm", "o sea" and "este" set
/// off by commas; German "äh", "ähm", "öhm"), with French and Portuguese added the same way.
struct LanguageFillers {
    /// Whole-word sounds dropped anywhere.
    let hesitations: Set<String>
    /// Regex patterns for drawn-out sounds ("eeeh", "mmmm"), matched against the whole lower-cased word.
    let patterns: [String]
    /// Phrases dropped only when set off by commas, or at a sentence start before a comma ("o sea,", "du coup,").
    let phrases: [[String]]
    let allowedRepeats: Set<String>
    let spaceBeforeHighMarks: Bool

    static func rules(for language: String?) -> LanguageFillers? {
        switch language.flatMap({ Locale(identifier: $0).language.languageCode?.identifier }) {
        case "es": return spanish
        case "fr": return french
        case "de": return german
        case "pt": return portuguese
        default: return nil
        }
    }

    func isHesitation(_ word: String) -> Bool {
        if hesitations.contains(word) { return true }
        return patterns.contains { word.range(of: "^(?:\($0))$", options: .regularExpression) != nil }
    }

    /// Indices of filler phrases set off by commas (or opening a sentence before one).
    func fillerPhraseIndices(in tokens: [FillerWordCleaner.Token]) -> Set<Int> {
        var drop = Set<Int>()
        for phrase in phrases where !phrase.isEmpty {
            var i = 0
            while i + phrase.count <= tokens.count {
                let range = i..<(i + phrase.count)
                let words = range.map { tokens[$0].key }
                let lastTrailing = tokens[range.upperBound - 1].trailing
                let previousEnds = i == 0 || tokens[i - 1].trailing.contains(where: { ",.!?;:".contains($0) })
                let innerPlain = range.dropLast().allSatisfy { tokens[$0].trailing.isEmpty }
                if words == phrase, previousEnds, innerPlain, lastTrailing.hasPrefix(",") {
                    drop.formUnion(range)
                    i = range.upperBound
                } else {
                    i += 1
                }
            }
        }
        return drop
    }

    static let spanish = LanguageFillers(
        hesitations: ["eh", "ehm", "em", "mm", "mmm", "hmm", "hm", "ejem"],
        patterns: ["e+h+m*", "e{2,}m*", "m{3,}", "h+m+"],
        phrases: [["o", "sea"], ["este"], ["pues", "nada"], ["bueno", "pues"]],
        allowedRepeats: ["no", "sí", "si", "ya", "muy", "más", "ja", "jaja", "adiós", "chao"],
        spaceBeforeHighMarks: false
    )

    static let french = LanguageFillers(
        hesitations: ["euh", "heu", "euhm", "hum", "hmm", "hm", "bah", "mmm"],
        patterns: ["e+u+h+", "h+e+u+", "h+u+m+", "m{3,}"],
        phrases: [["du", "coup"], ["en", "fait"], ["genre"], ["tu", "vois"]],
        allowedRepeats: ["non", "oui", "très", "si", "ha", "haha", "bon", "allez", "vite"],
        spaceBeforeHighMarks: true
    )

    static let german = LanguageFillers(
        hesitations: ["äh", "ähm", "öhm", "öh", "hm", "hmm", "mmm"],
        patterns: ["ä+h+m*", "ö+h+m*", "h+m+", "m{3,}"],
        phrases: [["also"], ["sozusagen"], ["quasi"], ["halt"]],
        allowedRepeats: ["nein", "ja", "sehr", "so", "ha", "haha", "tschüss", "gut"],
        spaceBeforeHighMarks: false
    )

    static let portuguese = LanguageFillers(
        hesitations: ["hã", "ãh", "hum", "hmm", "hm", "ahn", "éé", "mmm"],
        patterns: ["h+ã+", "ã+h+", "h+u+m+", "m{3,}", "é{2,}"],
        phrases: [["tipo"], ["né"], ["então", "tipo"], ["sabe"]],
        allowedRepeats: ["não", "sim", "muito", "já", "ha", "haha", "tchau"],
        spaceBeforeHighMarks: false
    )
}
