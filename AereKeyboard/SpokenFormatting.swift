import Foundation

// Deterministic spoken formatting (A11): numbers as digits, spoken lists as lines and spoken email addresses, with
// string rules and no model, so every speech engine (Apple's, Parakeet) reads the same and it works without Apple
// Intelligence. `KeyboardViewModel.finishDictation(with:)` runs it right after `SpokenSymbols` and before the cleanup,
// and again on the cleanup's answer (both passes are idempotent).
//
// `SpokenNumbers` and `SpokenLists` are ported from Hex (github.com/anomalyco/hex, MIT, Copyright (c) 2026 Christopher
// Langton; `ios/HEXShared/Formatting/SpokenNumbers.swift` and `SpokenLists.swift` at commit bfa2520, 2026-11-26), with
// their guard sentences as tests (`SpokenFormattingTests`). Aere's changes:
// - Numbers: "at five thirty" (a time after "at", "by", "until", …) is 5:30 without "am" / "pm"; Hex leaves it.
// - Lists: English only; line breaks and "dash" bullets stay with `SpokenSymbols`; a list said without commas
//   ("one milk two eggs") is a list when its items are short (`looseList`).
// - Emails: Hex's "at the rate" / "at sign" plus a plain "at" before a spoken mail domain ("sam at gmail dot com").
// See THIRD_PARTY_NOTICES.md.

enum SpokenFormatting {
    /// The whole pass: emails, then lists (they read the number words), then numbers. `lists: false` for the live
    /// words (a list would jump about while it is said).
    /// Other languages: spoken lists where a table exists (Spanish, from Hex); numbers and emails stay English only.
    static func apply(_ text: String, language: String? = "en", lists: Bool = true) -> String {
        guard !text.isEmpty else { return text }
        guard isEnglish(language) else { return lists ? SpokenLists.format(text, language: language) : text }
        var result = SpokenEmails.addresses(in: text)
        if lists { result = SpokenLists.format(result, language: language) }
        return SpokenNumbers.digits(in: result, language: language)
    }

    /// Whether the dictation language is English (the rules are English); nil counts as English.
    static func isEnglish(_ language: String?) -> Bool {
        guard let language else { return true }
        let code = Locale(identifier: language).language.languageCode?.identifier ?? language
        return code.lowercased().hasPrefix("en")
    }

    /// The dictation language Aere recognizes in ("en" for English locales).
    static var dictationLanguage: String? {
        DictationLanguageRouter.current().speechLanguageCode
    }
}

// MARK: - Spoken email addresses

/// "sam at gmail dot com" → "sam@gmail.com". After Hex's `SpokenCleanupRules.spokenSymbols` (MIT): "at the rate" (said
/// for @ in India) and "at sign" before a domain; plus a plain "at" when the domain is a mail provider ("gmail",
/// "outlook", "icloud" …), or when the sentence already talks about an email ("my email is sam at acme dot com").
/// The word before (with "dot"-joined parts: "john dot smith at …") is the local part; the address is lower-cased.
/// `SpokenSymbols` has already turned "dot com" into ".com", so a written domain ("gmail.com") counts too.
/// "Meet me at the office", "I work at Google dot com" (no email cue) and "look at that dot" stay.
enum SpokenEmails {
    static let mailProviders: Set<String> = [
        "gmail", "googlemail", "yahoo", "ymail", "outlook", "hotmail", "live", "msn", "icloud", "me", "mac", "aol",
        "proton", "protonmail", "pm", "gmx", "fastmail", "hey", "zoho", "yandex", "mail", "qq",
    ]
    static let emailCues: Set<String> = ["email", "e-mail", "emails", "mail", "address", "contact", "reach"]
    private static let closingMarks: Set<Character> = [",", ".", ";", ":", "!", "?", "…", "\"", "”", ")"]

    static func addresses(in text: String) -> String {
        guard text.range(of: "at", options: .caseInsensitive) != nil else { return text }
        let tokens = splitTokens(text)
        var edits: [(range: Range<String.Index>, text: String)] = []
        var index = 0
        while index < tokens.count {
            guard let marker = marker(tokens, at: index) else {
                index += 1
                continue
            }
            let next = marker.end + 1
            guard let domain = domain(tokens, from: next),
                  marker.kind != .plain || isMailProvider(domain.labels) || hasEmailCue(tokens, before: index) else {
                index = marker.end + 1
                continue
            }
            var start = index
            var local: [String] = []
            if index >= 1, let part = localPart(tokens[index - 1].word) {
                local = [part]
                start = index - 1
                while start >= 2, bare(tokens[start - 1].word) == "dot", let part = localPart(tokens[start - 2].word) {
                    local.insert(part, at: 0)
                    start -= 2
                }
            }
            // A plain "at" needs someone's name before it: "at gmail dot com" alone is no address.
            if marker.kind == .plain, local.isEmpty || stopWords.contains(local.last!.lowercased()) {
                index = marker.end + 1
                continue
            }
            let address = (local.joined(separator: ".") + "@" + domain.labels.joined(separator: ".")).lowercased()
            let lead = String(tokens[start].word.prefix { !$0.isLetter && !$0.isNumber })
            edits.append((tokens[start].range.lowerBound..<tokens[domain.end].range.upperBound, lead + address + domain.trailing))
            index = domain.end + 1
        }
        guard !edits.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        for edit in edits {
            result += text[cursor..<edit.range.lowerBound] + edit.text
            cursor = edit.range.upperBound
        }
        return result + text[cursor...]
    }

    /// Words that are never the name before "at" ("meet me at …", "look at …").
    static let stopWords: Set<String> = [
        "me", "us", "you", "him", "her", "them", "it", "is", "was", "are", "be", "look", "looking", "work", "works",
        "worked", "working", "meet", "here", "there", "stay", "staying", "live", "lives", "living", "arrive", "arrived",
        "home", "good", "great", "bad", "best", "better", "and", "or", "the", "a", "an", "that", "this", "just",
        "only", "even", "still", "go", "went", "come", "came", "see", "saw", "online", "find", "found", "sale",
    ]

    private struct Token {
        let word: String
        let range: Range<String.Index>
    }

    private enum Kind { case plain, sign, rate }

    private static func splitTokens(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var start: String.Index?
        for index in text.indices {
            if text[index].isWhitespace {
                if let begin = start {
                    tokens.append(Token(word: String(text[begin..<index]), range: begin..<index))
                    start = nil
                }
            } else if start == nil {
                start = index
            }
        }
        if let begin = start { tokens.append(Token(word: String(text[begin...]), range: begin..<text.endIndex)) }
        return tokens
    }

    private static func bare(_ word: String) -> String {
        var core = Substring(word)
        while let first = core.first, "\"“(".contains(first) { core = core.dropFirst() }
        while let last = core.last, closingMarks.contains(last) { core = core.dropLast() }
        return core.lowercased()
    }

    /// "at" (plain, no mark after it), "at sign", "at the rate"; returns the last word of the marker.
    private static func marker(_ tokens: [Token], at index: Int) -> (end: Int, kind: Kind)? {
        guard tokens[index].word.lowercased() == "at" else { return nil }
        if index + 1 < tokens.count, bare(tokens[index + 1].word) == "sign",
           !tokens[index + 1].word.contains(where: closingMarks.contains) || tokens[index + 1].word.hasSuffix(",") {
            return (index + 1, .sign)
        }
        if index + 2 < tokens.count, tokens[index + 1].word.lowercased() == "the", bare(tokens[index + 2].word) == "rate" {
            return (index + 2, .rate)
        }
        return (index, .plain)
    }

    /// A domain from `index`: labels joined by "dot" or already by ".", at least two, ending in letters ("com").
    private static func domain(_ tokens: [Token], from index: Int) -> (labels: [String], end: Int, trailing: String)? {
        var labels: [String] = []
        var position = index
        var trailing = ""
        while position < tokens.count {
            let word = tokens[position].word
            let core = String(word.reversed().drop { closingMarks.contains($0) }.reversed())
            let parts = core.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !core.isEmpty, parts.allSatisfy(isLabel) else { return nil }
            labels += parts
            trailing = String(word.dropFirst(core.count))
            guard trailing.isEmpty, position + 2 < tokens.count, tokens[position + 1].word.lowercased() == "dot" else { break }
            let following = tokens[position + 2].word
            let firstLabel = String(following.reversed().drop { closingMarks.contains($0) }.reversed())
                .split(separator: ".").first.map(String.init) ?? ""
            guard isLabel(firstLabel) else { break }
            position += 2
        }
        guard labels.count >= 2, let top = labels.last, (2...6).contains(top.count), top.allSatisfy(\.isLetter) else {
            return nil
        }
        return (labels, position, trailing)
    }

    private static func isLabel(_ label: String) -> Bool {
        !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
            && label.allSatisfy { ($0.isLetter || $0.isNumber || $0 == "-") && $0.isASCII }
    }

    private static func localPart(_ word: String) -> String? {
        guard !word.isEmpty, let last = word.last, last.isLetter || last.isNumber,
              word.first.map({ $0.isLetter || $0.isNumber }) == true,
              word.allSatisfy({ ($0.isLetter || $0.isNumber || "._-+".contains($0)) && $0.isASCII }) else { return nil }
        return word
    }

    private static func isMailProvider(_ labels: [String]) -> Bool {
        labels.first.map { mailProviders.contains($0.lowercased()) } ?? false
    }

    /// "email", "address", … earlier in the same sentence.
    private static func hasEmailCue(_ tokens: [Token], before index: Int) -> Bool {
        var i = index - 1
        while i >= 0 {
            let word = tokens[i].word
            if i < index - 1, word.last.map({ ".!?".contains($0) }) == true { return false }
            if emailCues.contains(bare(word)) { return true }
            i -= 1
        }
        return false
    }
}

// MARK: - Numbers as digits (ported from Hex)

/// English numbers said in words written in digits, as Apple's `SpeechTranscriber` writes them,
/// with string rules and no model, so every speech model reads the same. Parakeet V2 switches a
/// whole sentence into words now and then ("The ratio is five point five.", "november twenty
/// second"), most often in a real voice: in Ryan's cloned voice it wrote words where Apple wrote
/// digits in 53 of 80 sentences, against 11 of 80 in macOS voices (macOS 27.2.1, FluidAudio
/// 0.15.5, `experiments/2026-11-22-hex-numbers`). Runs in `CleanupTagger.cleanIfEnabled` after
/// `SpokenCleanupRules.spokenCounts` and before the tagger, in every style but Verbatim. Text
/// that already has digits keeps them as written ("2,400", "$4.99", "7:15").
///
/// What becomes digits:
/// - decimals ("five point five" 5.5, "zero point two" 0.2, "three point one point four" 3.1.4,
///   "one point two million" 1.2 million), percentages ("twenty percent" 20%);
/// - numbers from ten up and compounds ("twenty five" 25, "three hundred and twelve" 312,
///   "fifteen thousand" 15,000; commas from 10,000, as Apple writes "8000" and "15,000");
/// - years ("nineteen ninety nine", "twenty twenty six");
/// - money with "dollars" ("five dollars" $5, "fifteen dollars and forty cents" $15.40);
/// - two to nine right before a plural noun or a unit ("two dogs", "four options", "six foot"),
///   and "one" only before a unit ("one mile"), as a decimal, a percentage or money;
/// - ranges ending in a plural noun or unit ("five to ten minutes"), times with "am", "pm" or
///   "o'clock" ("six am", "seven fifteen pm" 7:15), ordinals in dates ("November twenty second"
///   November 22nd, "the fourth of July"), three or more spoken digits ("four seven two nine"
///   4729, "oh four seven two" 0472 mid-sentence; ten as 555-123-4567), and "minus" or
///   "negative" before a number (-5, -$40).
///
/// All of a number goes into digits or none of it: "a hundred and fifty" is 150, "one point twenty
/// one" 1.21, "one in ten" 1 in 10, "five foot six" 5 foot 6, never "a hundred and 50".
///
/// What stays as said: a number the engine capitalised as a name, mid-sentence or with a capital
/// inside, before another capitalised word ("Twenty One Pilots", "Fifty Shades", "Ten Thousand
/// Villages"); custom vocabulary and learned words (`protectedTerms`), the person's fix for
/// names the engine writes in lower case ("five guys"); arithmetic ("ten minus five is five");
/// and, for now, "one" alone ("one of them", "no one"), times and prices without
/// a marker ("three thirty", "four ninety nine", "twelve fifty"), ranges and scores without a
/// unit ("eight to twelve", "three to one"), fractions ("two thirds", "one and a half"),
/// ordinals outside dates ("finished first", "the twenty first floor", "a second"), small
/// numbers before anything but a plural noun or unit ("at eight", "GPT five"), and any run of
/// number words that could be read two ways ("one thirty", "seven fifteen"). Other languages are
/// left as they are.
enum SpokenNumbers {
    /// `protectedTerms` (custom vocabulary and learned words) stay as said wherever they match,
    /// whatever their case: someone who adds "Five Guys" or "Seven Eleven" keeps it.
    static func digits(in text: String, language: String?, protectedTerms: [String] = []) -> String {
        guard SpokenFormatting.isEnglish(language), !text.isEmpty else { return text }
        let tokens = protect(tokenize(text), terms: protectedTerms)
        guard tokens.contains(where: { isNumberish($0) || isOrdinal($0.word) }) else { return text }
        var edits: [(range: Range<String.Index>, text: String)] = []
        var index = 0
        while index < tokens.count {
            switch match(tokens, at: index) {
            case let .edit(first, last, written):
                edits.append((tokens[first].range.lowerBound..<tokens[last].range.upperBound, written))
                index = last + 1
            case let .skip(last):
                index = max(last, index) + 1
            case .none:
                index += 1
            }
        }
        guard !edits.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        for edit in edits {
            result += text[cursor..<edit.range.lowerBound] + edit.text
            cursor = edit.range.upperBound
        }
        return result + text[cursor...]
    }

    // MARK: Tokens

    /// A word between spaces: the marks before it, the word, the marks after it.
    private struct Token {
        let range: Range<String.Index>
        let lead: String
        let core: String
        let trail: String
        let hasDigit: Bool
        /// First in the text, or after "." "!" "?" ":" or a line break.
        let startsSentence: Bool
        /// Inside a protected term.
        var protected = false
        var word: String { core.lowercased() }
        /// Nothing but the word: no mark after it ends the number.
        var open: Bool { trail.isEmpty }
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else {
                index = text.index(after: index)
                continue
            }
            var end = index
            while end < text.endIndex, !text[end].isWhitespace { end = text.index(after: end) }
            let chunk = text[index..<end]
            let startsSentence: Bool = {
                guard let previous = tokens.last else { return true }
                if text[previous.range.upperBound..<index].contains(where: \.isNewline) { return true }
                return previous.trail.last.map { ".!?…:".contains($0) } ?? false
            }()
            let lead = chunk.prefix { !$0.isLetter && !$0.isNumber }
            let rest = chunk.dropFirst(lead.count)
            let core = String(rest.reversed().drop { !$0.isLetter && !$0.isNumber }.reversed())
            tokens.append(Token(
                range: index..<end,
                lead: String(lead),
                core: core,
                trail: String(rest.dropFirst(core.count)),
                hasDigit: chunk.contains(where: \.isNumber),
                startsSentence: startsSentence
            ))
            index = end
        }
        return tokens
    }

    /// Marks the tokens of every match of a term, compared word by word without case or marks
    /// ("seven-eleven" matches "Seven Eleven").
    private static func protect(_ tokens: [Token], terms: [String]) -> [Token] {
        func words(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        var flat: [(word: String, token: Int)] = []
        for (index, token) in tokens.enumerated() {
            for word in words(token.core) { flat.append((word, index)) }
        }
        var result = tokens
        for term in terms {
            let wanted = words(term)
            guard !wanted.isEmpty, wanted.count <= flat.count,
                  wanted.contains(where: { kind($0) != nil || ordinals[$0] != nil || $0 == "oh" }) else { continue }
            for start in 0...(flat.count - wanted.count)
            where (0..<wanted.count).allSatisfy({ flat[start + $0].word == wanted[$0] }) {
                for offset in 0..<wanted.count { result[flat[start + offset].token].protected = true }
            }
        }
        return result
    }

    private enum Outcome {
        /// Tokens `first` through `last` become `text`.
        case edit(Int, Int, String)
        /// Tokens up to `last` stay as said.
        case skip(Int)
        case none
    }

    // MARK: Words

    private enum Kind {
        case digit(Int), teen(Int), tens(Int), tensUnit(Int), hundred, big(Int)
    }

    private static let digitWords: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
    ]
    private static let teenWords: [String: Int] = [
        "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
        "seventeen": 17, "eighteen": 18, "nineteen": 19,
    ]
    private static let tensWords: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]
    private static let bigWords: [String: Int] = [
        "thousand": 1_000, "million": 1_000_000, "billion": 1_000_000_000, "trillion": 1_000_000_000_000,
    ]
    private static let ordinals: [String: Int] = [
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "sixth": 6, "seventh": 7, "eighth": 8,
        "ninth": 9, "tenth": 10, "eleventh": 11, "twelfth": 12, "thirteenth": 13, "fourteenth": 14,
        "fifteenth": 15, "sixteenth": 16, "seventeenth": 17, "eighteenth": 18, "nineteenth": 19,
        "twentieth": 20, "thirtieth": 30, "fortieth": 40, "fiftieth": 50, "sixtieth": 60, "seventieth": 70,
        "eightieth": 80, "ninetieth": 90, "hundredth": 100, "thousandth": 1_000,
    ]
    private static let months: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december",
    ]
    /// Units after a number, singular or short: "six foot", "five K", "ten GB".
    private static let units: Set<String> = [
        "k", "km", "kg", "mph", "kph", "gb", "mb", "tb", "kb", "lb", "lbs", "oz", "ml", "mg", "cm", "mm", "ft",
        "mile", "foot", "inch", "kilo", "kilogram", "gram", "pound", "ounce", "degree", "liter", "litre",
        "gallon", "meter", "metre", "kilometer", "kilometre",
    ]
    /// The units "one" becomes 1 before ("one mile"); not "foot" ("one foot in the door").
    private static let oneUnits: Set<String> = [
        "km", "kg", "mph", "gb", "mb", "tb", "kb", "lb", "oz", "mile", "inch", "kilo", "kilogram", "gram",
        "pound", "ounce", "degree", "liter", "litre", "gallon", "meter", "metre", "kilometer", "kilometre",
    ]
    private static let irregularPlurals: Set<String> = [
        "people", "children", "men", "women", "feet", "teeth", "mice", "geese", "cattle",
    ]
    /// Words that may stand between a number and its plural noun: "two more minutes".
    private static let bridges: Set<String> = [
        "more", "other", "extra", "new", "old", "big", "small", "little", "different", "separate",
        "additional", "whole", "full", "main", "quick", "short", "long", "free", "good", "great", "bad",
        "major", "minor", "key", "young", "large", "huge", "tiny",
    ]
    /// Words ending in "s" that aren't plural nouns, or after which a number stays a word: verbs
    /// ("two equals"), fractions ("two thirds"), decades ("the nineteen nineties").
    private static let notPlural: Set<String> = [
        "this", "his", "hers", "its", "yes", "less", "unless", "perhaps", "always", "towards", "besides",
        "whereas", "across", "plus", "minus", "thus", "was", "has", "does", "goes", "gets", "says", "seems",
        "means", "makes", "equals", "times", "ours", "yours", "theirs", "sometimes", "lets", "afterwards",
        "nowadays", "looks", "sounds", "needs", "wants", "takes", "comes", "works", "feels", "stays",
        "becomes", "remains", "keeps", "tells", "gives", "knows", "thinks",
    ]
    private static let fractions: Set<String> = [
        "half", "halves", "third", "thirds", "quarter", "quarters", "fourths", "fifths", "sixths", "sevenths",
        "eighths", "ninths", "tenths",
    ]
    private static let decades: Set<String> = [
        "twenties", "thirties", "forties", "fifties", "sixties", "seventies", "eighties", "nineties",
        "hundreds", "thousands", "millions", "billions", "dozen", "dozens",
    ]

    private static func kind(_ word: String) -> Kind? {
        if let value = digitWords[word] { return .digit(value) }
        if let value = teenWords[word] { return .teen(value) }
        if let value = tensWords[word] { return .tens(value) }
        if word == "hundred" { return .hundred }
        if let value = bigWords[word] { return .big(value) }
        // "twenty-five", as some models write it.
        let parts = word.split(separator: "-")
        if parts.count == 2, let tens = tensWords[String(parts[0])], let unit = digitWords[String(parts[1])], unit > 0 {
            return .tensUnit(tens + unit)
        }
        return nil
    }

    private static func isNumberish(_ token: Token) -> Bool {
        !token.hasDigit && !token.protected && kind(token.word) != nil
    }

    private static func isOrdinal(_ word: String) -> Bool {
        if ordinals[word] != nil { return true }
        let parts = word.split(separator: "-")
        return parts.count == 2 && tensWords[String(parts[0])] != nil && ordinals[String(parts[1])] != nil
    }

    /// A single digit in a run or after "point": "oh" too.
    private static func spokenDigit(_ token: Token) -> Int? {
        guard !token.hasDigit, !token.protected else { return nil }
        return token.word == "oh" ? 0 : digitWords[token.word]
    }

    // MARK: Matching

    private static func match(_ t: [Token], at i: Int) -> Outcome {
        let token = t[i]
        guard !token.hasDigit, !token.protected else { return .none }
        // "November twenty second", "July fourth": "May" and "March" only with a capital.
        if months.contains(token.word), token.open,
           !["may", "march"].contains(token.word) || token.core.first?.isUppercase == true,
           let day = ordinal(t, at: i + 1) {
            return .edit(i + 1, day.end, t[i + 1].lead + day.text + t[day.end].trail)
        }
        // "the fourth of July".
        if token.word == "the", token.open, let day = ordinal(t, at: i + 1), t[day.end].open,
           day.end + 2 < t.count, t[day.end + 1].word == "of", t[day.end + 1].open,
           months.contains(t[day.end + 2].word) {
            return .edit(i + 1, day.end, t[i + 1].lead + day.text)
        }
        if token.word == "minus" || token.word == "negative", token.open, !followsNumber(t, i) {
            if case let .edit(first, last, written) = number(t, at: i + 1, forced: true), first == i + 1 {
                return .edit(i, last, token.lead + "-" + written)
            }
            return .none
        }
        if let run = digitRun(t, at: i) { return run }
        return number(t, at: i, forced: false)
    }

    /// "a hundred" or "a thousand" that a number goes on from: "a hundred and fifty" is 150.
    private static func leadsScale(_ t: [Token], _ i: Int) -> Bool {
        t[i].word == "a" && t[i].open && i + 2 < t.count && t[i + 1].open && !t[i + 1].protected
            && !t[i + 1].hasDigit && ["hundred", "thousand"].contains(t[i + 1].word)
    }

    /// A number the engine capitalised mid-sentence, or with a capital on a later word even at a
    /// sentence start: with a capitalised word after it, a name ("Twenty One Pilots", "Fifty
    /// Shades", "Eleven Labs", "Ten Thousand Villages"). "Twenty people" at a sentence start
    /// can't be told from a title, so it is a number.
    private static func isName(_ t: [Token], from i: Int, to end: Int) -> Bool {
        func capitalised(_ token: Token) -> Bool {
            token.core.first?.isUppercase == true && token.core != token.core.uppercased()
        }
        guard t[i].core.first?.isUppercase == true, end + 1 < t.count, t[end + 1].core.first?.isUppercase == true,
              !t[i].startsSentence || (i < end && t[(i + 1)...end].contains(where: capitalised)) else { return false }
        let next = t[end + 1].word
        return next != "i" && !next.hasPrefix("i'") && !next.hasPrefix("i’")
    }

    private static func followsNumber(_ t: [Token], _ i: Int) -> Bool {
        guard i > 0, t[i - 1].open else { return false }
        return t[i - 1].hasDigit || isNumberish(t[i - 1])
    }

    /// A day said as an ordinal, 1st to 31st: "third", "twenty second", "thirty-first".
    private static func ordinal(_ t: [Token], at j: Int) -> (text: String, end: Int)? {
        guard j < t.count, !t[j].hasDigit, !t[j].protected else { return nil }
        let word = t[j].word
        var value: Int?
        var end = j
        if let single = ordinals[word] {
            value = single
        } else if let tens = tensWords[word], t[j].open, j + 1 < t.count, !t[j + 1].hasDigit, !t[j + 1].protected,
                  let unit = ordinals[t[j + 1].word], unit < 10 {
            value = tens + unit
            end = j + 1
        } else {
            let parts = word.split(separator: "-")
            if parts.count == 2, let tens = tensWords[String(parts[0])], let unit = ordinals[String(parts[1])], unit < 10 {
                value = tens + unit
            }
        }
        guard let value, (1...31).contains(value) else { return nil }
        return ("\(value)\(suffix(value))", end)
    }

    private static func suffix(_ value: Int) -> String {
        if (11...13).contains(value % 100) { return "th" }
        switch value % 10 {
        case 1: return "st"
        case 2: return "nd"
        case 3: return "rd"
        default: return "th"
        }
    }

    /// Three or more digits said one by one: "four seven two nine" 4729, "nine one one" 911,
    /// and ten (with or without commas between groups of 3, 3 and 4) as 555-123-4567.
    private static func digitRun(_ t: [Token], at i: Int) -> Outcome? {
        // "oh" leads a run only mid-sentence and in lower case ("the code is oh four seven two"),
        // never "Oh, one more thing"; a run right after such an "Oh" stays in words.
        let leadingOh = t[i].word == "oh"
        if leadingOh, t[i].startsSentence || t[i].core != "oh" || !t[i].open { return nil }
        if !leadingOh, i > 0, t[i - 1].word == "oh", t[i - 1].open { return .skip(clusterEnd(t, from: i)) }
        guard let first = spokenDigit(t[i]), !followsNumber(t, i) else { return nil }
        var digits = [first]
        var groups: [Int] = []
        var group = 1
        var end = i
        while end + 1 < t.count, let next = spokenDigit(t[end + 1]), t[end].open || t[end].trail == "," {
            if !t[end].open {
                groups.append(group)
                group = 0
            }
            digits.append(next)
            group += 1
            end += 1
        }
        groups.append(group)
        guard digits.count >= 3 else { return nil }
        if leadingOh, groups.count > 1 { return nil }
        if t[end].open, end + 1 < t.count {
            // "seven oh five am" is a time.
            if isMeridiem(t[end + 1]) { return nil }
            if isNumberish(t[end + 1]) || t[end + 1].hasDigit { return .skip(end) }
        }
        let joined = digits.map(String.init).joined()
        if digits.count == 10, groups == [10] || groups == [3, 3, 4] {
            let phone = Array(joined)
            return .edit(i, end, t[i].lead + String(phone[0..<3]) + "-" + String(phone[3..<6]) + "-"
                + String(phone[6...]) + t[end].trail)
        }
        // A list said with commas ("five, six, seven") isn't one number.
        guard groups.count == 1 else { return nil }
        return .edit(i, end, t[i].lead + joined + t[end].trail)
    }

    // MARK: Numbers

    private struct Cardinal {
        var value: Int
        var end: Int
        var words: Int
        var isYear = false
        var hasScale = false
        /// "five million": the value and word of the last scale when it ends the number.
        var bigScale: (value: Int, word: String)?
        var bigScales = 0
        var ambiguous = false
        /// The value when the number is one digit word ("two").
        var single: Int?
    }

    private enum Last { case none, unit, teen, tens, hundred, big, and }

    /// "nineteen ninety nine", "twenty twenty six", "nineteen oh five".
    private static func year(_ t: [Token], at i: Int) -> Cardinal? {
        guard t[i].open, i + 1 < t.count, !t[i + 1].hasDigit else { return nil }
        let century: Int
        switch t[i].word {
        case "nineteen": century = 19
        case "twenty": century = 20
        default: return nil
        }
        let j = i + 1
        var rest: Int?
        var end = j
        func digit(after k: Int) -> Int? {
            guard t[k].open, k + 1 < t.count, !t[k + 1].hasDigit, case let .digit(value)? = kind(t[k + 1].word),
                  value > 0 else { return nil }
            return value
        }
        switch kind(t[j].word) {
        case let .teen(value)?:
            rest = value
        case let .tens(value)?:
            rest = value
            if let unit = digit(after: j) {
                rest = value + unit
                end = j + 1
            }
        case let .tensUnit(value)?:
            rest = value
        default:
            if t[j].word == "oh", let unit = digit(after: j) {
                rest = unit
                end = j + 1
            }
        }
        guard let rest else { return nil }
        return Cardinal(value: century * 100 + rest, end: end, words: end - i + 1, isYear: true)
    }

    private static func cardinal(_ t: [Token], at i: Int) -> Cardinal? {
        guard i < t.count, isNumberish(t[i]) || leadsScale(t, i) else { return nil }
        var parsed: Cardinal
        if let year = year(t, at: i) {
            parsed = year
        } else {
            let fromA = leadsScale(t, i)
            var total = 0
            var current = fromA ? 1 : 0
            var last = fromA ? Last.unit : Last.none
            var words = fromA ? 1 : 0
            var end = i
            var j = fromA ? i + 1 : i
            var hasScale = false
            var lastBig: (value: Int, word: String)?
            var bigScales = 0
            var ambiguous = false
            var zero = false
            scan: while j < t.count {
                let token = t[j]
                if token.hasDigit { break }
                if token.word == "and", last == .hundred || last == .big, token.open, j + 1 < t.count,
                   isNumberish(t[j + 1]), additive(kind(t[j + 1].word)) {
                    last = .and
                    j += 1
                    continue
                }
                guard let found = kind(token.word) else { break }
                let adds: Set<Last> = [.none, .hundred, .big, .and]
                switch found {
                case let .digit(value):
                    if value == 0 {
                        guard words == 0 else { ambiguous = true; break scan }
                        zero = true
                    } else {
                        guard adds.contains(last) || last == .tens else { ambiguous = true; break scan }
                        current += value
                    }
                    last = .unit
                case let .teen(value), let .tens(value), let .tensUnit(value):
                    guard adds.contains(last) else { ambiguous = true; break scan }
                    current += value
                    if case .tens = found { last = .tens } else if case .teen = found { last = .teen } else { last = .unit }
                case .hundred:
                    guard [.unit, .teen, .tens].contains(last), (1...99).contains(current) else {
                        ambiguous = words > 0
                        break scan
                    }
                    current *= 100
                    last = .hundred
                    hasScale = true
                case let .big(value):
                    guard [.unit, .teen, .tens, .hundred].contains(last), current > 0,
                          lastBig.map({ value < $0.value }) ?? true else {
                        ambiguous = words > 0
                        break scan
                    }
                    total += current * value
                    current = 0
                    last = .big
                    hasScale = true
                    lastBig = (value, token.word)
                    bigScales += 1
                }
                words += 1
                end = j
                j += 1
                if zero || !token.open { break }
            }
            guard words > 0 else { return nil }
            // "a hundred" alone stays: "a hundred percent", "a hundred dollars".
            if fromA, end <= i + 1 { return nil }
            parsed = Cardinal(value: total + current, end: end, words: words, hasScale: hasScale)
            parsed.bigScale = last == .big ? lastBig : nil
            parsed.bigScales = bigScales
            parsed.ambiguous = ambiguous
            if words == 1, case let .digit(value)? = kind(t[i].word) { parsed.single = value }
        }
        // Another number word right after, or before, makes it two numbers or a time: "three
        // thirty", "four ninety nine", "twenty twenty five hundred".
        if t[parsed.end].open, parsed.end + 1 < t.count, isNumberish(t[parsed.end + 1]) { parsed.ambiguous = true }
        if followsNumber(t, i), !t[i - 1].hasDigit { parsed.ambiguous = true }
        // The rest of a number we didn't take whole: "… hundred and fifty", "… point twenty one".
        if i >= 2, t[i - 1].open, t[i - 2].open, !t[i - 2].hasDigit, !t[i - 2].protected,
           (t[i - 1].word == "and" && (t[i - 2].word == "hundred" || bigWords[t[i - 2].word] != nil))
            || (t[i - 1].word == "point" && kind(t[i - 2].word) != nil) {
            parsed.ambiguous = true
        }
        return parsed
    }

    private static func additive(_ kind: Kind?) -> Bool {
        switch kind {
        case let .digit(value)?: value > 0
        case .teen?, .tens?, .tensUnit?: true
        default: false
        }
    }

    /// The last token of the run of number words from `i`.
    private static func clusterEnd(_ t: [Token], from i: Int) -> Int {
        var j = i
        while j + 1 < t.count, t[j].open, isNumberish(t[j + 1]) || t[j + 1].word == "point" { j += 1 }
        return j
    }

    private static func written(_ number: Cardinal) -> String {
        if number.isYear { return String(number.value) }
        if let big = number.bigScale, number.bigScales == 1, big.value >= 1_000_000, number.value % big.value == 0 {
            return "\(number.value / big.value) \(big.word)"
        }
        return grouped(number.value)
    }

    /// Commas from 10,000 up: Apple writes "8000" and "2400" but "15,000".
    private static func grouped(_ value: Int) -> String {
        let plain = String(value)
        guard value >= 10_000 else { return plain }
        var result = ""
        for (offset, character) in plain.reversed().enumerated() {
            if offset > 0, offset % 3 == 0 { result.append(",") }
            result.append(character)
        }
        return String(result.reversed())
    }

    /// "point five", "point one point four" after a number, and a scale after one decimal
    /// ("one point two million").
    private static func decimal(_ t: [Token], after number: Cardinal, from i: Int) -> (text: String, end: Int, ambiguous: Bool)? {
        guard !number.isYear, number.bigScale == nil, t[number.end].open, number.end + 2 < t.count,
              t[number.end + 1].word == "point", t[number.end + 1].open, !t[number.end + 1].hasDigit else { return nil }
        // "at one point", "that one point".
        if number.value == 1, number.words == 1, i > 0,
           ["at", "some", "that", "this", "any", "the", "one", "a"].contains(t[i - 1].word) { return nil }
        var text = String(number.value)
        var end = number.end
        var points = 0
        var j = number.end + 1
        while j + 1 < t.count, t[end].open, t[j].word == "point", t[j].open, !t[j].hasDigit {
            var digits = ""
            var k = j + 1
            if let pair = twoDigits(t, at: k) {
                // "one point twenty one" is 1.21.
                digits = pair.text
                end = pair.end
                k = pair.end + 1
            } else {
                while k < t.count, let digit = spokenDigit(t[k]) {
                    digits += String(digit)
                    end = k
                    k += 1
                    if !t[end].open { break }
                }
            }
            guard !digits.isEmpty else { break }
            text += "." + digits
            points += 1
            j = k
        }
        guard points > 0 else { return nil }
        if points == 1, t[end].open, end + 1 < t.count, let big = bigWords[t[end + 1].word], big >= 1_000_000,
           !t[end + 1].hasDigit {
            text += " " + t[end + 1].word
            end += 1
        }
        let ambiguous = t[end].open && end + 1 < t.count && isNumberish(t[end + 1])
        return (text, end, ambiguous)
    }

    /// "twenty one", "fifteen", "forty" after "point".
    private static func twoDigits(_ t: [Token], at k: Int) -> (text: String, end: Int)? {
        guard k < t.count, !t[k].hasDigit, !t[k].protected else { return nil }
        switch kind(t[k].word) {
        case let .teen(value)?, let .tensUnit(value)?:
            return (String(value), k)
        case let .tens(value)?:
            if t[k].open, k + 1 < t.count, !t[k + 1].hasDigit, !t[k + 1].protected,
               case let .digit(unit)? = kind(t[k + 1].word), unit > 0 {
                return (String(value + unit), k + 1)
            }
            return (String(value), k)
        default:
            return nil
        }
    }

    private static func number(_ t: [Token], at i: Int, forced: Bool) -> Outcome {
        guard i < t.count, isNumberish(t[i]) || leadsScale(t, i) else { return .none }
        if let time = clockTime(t, at: i) { return time }
        guard let number = cardinal(t, at: i) else { return .none }
        if number.ambiguous { return .skip(clusterEnd(t, from: i)) }
        var text = written(number)
        var end = number.end
        var isDecimal = false
        if let point = decimal(t, after: number, from: i) {
            if point.ambiguous { return .skip(clusterEnd(t, from: point.end)) }
            text = point.text
            end = point.end
            isDecimal = true
        }
        let lead = t[i].lead
        let next = end + 1
        let open = t[end].open && next < t.count
        // Digits right beside it: the model already wrote this number its way.
        if open, t[next].hasDigit { return .skip(end) }
        if i > 0, t[i - 1].open, t[i - 1].hasDigit { return .skip(end) }
        if !forced, isName(t, from: i, to: end) { return .skip(end) }
        let plain = !isDecimal && !number.isYear && !number.hasScale
        // "ten minus five is five": arithmetic stays as said, whole.
        if open, !forced, ["minus", "plus", "times", "over", "equals"].contains(t[next].word), t[next].open,
           next + 1 < t.count, isNumberish(t[next + 1]) {
            var last = clusterEnd(t, from: next + 1)
            // …and its result: "ten times two is twenty".
            if t[last].open, last + 2 < t.count, ["is", "equals", "makes"].contains(t[last + 1].word), t[last + 1].open,
               isNumberish(t[last + 2]) {
                last = clusterEnd(t, from: last + 2)
            }
            return .skip(last)
        }
        // "one in ten people", "eight out of ten", "nine times out of ten": with the second
        // number in digits, the first goes too.
        if open, !forced, plain, let second = ratioSecond(t, after: end),
           case let .edit(first, _, _) = Self.number(t, at: second, forced: false), first == second {
            return .edit(i, end, lead + text)
        }
        // "five foot six": inches after a height in digits.
        if !forced, plain, number.value <= 11, i >= 2, ["foot", "feet"].contains(t[i - 1].word), t[i - 1].open,
           t[i - 2].open, t[i - 2].hasDigit || height(t, at: i - 2) {
            return .edit(i, end, lead + text + t[end].trail)
        }
        if open {
            let word = t[next].word
            if word == "percent" { return .edit(i, next, lead + text + "%" + t[next].trail) }
            if word == "per", t[next].open, next + 1 < t.count, t[next + 1].word == "cent" {
                return .edit(i, next + 1, lead + text + "%" + t[next + 1].trail)
            }
            if word == "dollar" || word == "dollars" {
                return money(t, at: i, amount: text, isDecimal: isDecimal, dollars: next)
            }
            // "twenty first": an ordinal, outside dates for now.
            if isOrdinal(word) { return .skip(next) }
            if plain, (1...12).contains(number.value), isMeridiem(t[next]) || word == "o'clock" || word == "o’clock" {
                return .edit(i, end, lead + text)
            }
            if !forced, plain, number.value < 100, let range = range(t, number, at: i, end: end, text: lead + text) {
                return range
            }
            if isCountNoun(t, next) {
                if forced || !plain || number.value >= 10 { return .edit(i, end, lead + text) }
                if let single = number.single {
                    let possessive = i > 0 && ["my", "your", "his", "her", "our", "their"].contains(t[i - 1].word)
                    if single >= 2, !(word == "cents" && possessive) { return .edit(i, end, lead + text) }
                    if single == 1, oneUnits.contains(word) { return .edit(i, end, lead + text) }
                }
                return .skip(end)
            }
            if fractions.contains(word) || decades.contains(word) { return .skip(end) }
            if word == "and", next + 2 < t.count, t[next + 1].word == "a", fractions.contains(t[next + 2].word) {
                return .skip(end)
            }
        }
        if forced || !plain || number.value >= 10 { return .edit(i, end, lead + text + t[end].trail) }
        return .skip(end)
    }

    /// Where the second number of "one in ten", "eight out of ten", "nine times out of ten" starts.
    private static func ratioSecond(_ t: [Token], after end: Int) -> Int? {
        func word(_ k: Int) -> String? { k < t.count && t[k].open ? t[k].word : nil }
        var k = end + 1
        if word(k) == "times" { k += 1 }
        if word(k) == "in", k == end + 1 {
            k += 1
        } else if word(k) == "out", word(k + 1) == "of" {
            k += 2
        } else {
            return nil
        }
        return k < t.count && isNumberish(t[k]) ? k : nil
    }

    /// The feet of a height said in words: "five" in "five foot six".
    private static func height(_ t: [Token], at k: Int) -> Bool {
        guard let feet = cardinal(t, at: k), !feet.ambiguous, feet.end == k, let value = feet.single else { return false }
        return value >= 2
    }

    /// "five to ten minutes", "two or three days", "between five and ten minutes": the first
    /// number goes into digits with the second, which its own rule writes, only when a plural
    /// noun or unit follows. Without one it may be a score, a time or "nine to five", so both
    /// stay as said. "one or two" stays too.
    private static func range(_ t: [Token], _ first: Cardinal, at i: Int, end: Int, text: String) -> Outcome? {
        let link = end + 1
        let word = t[link].word
        let between = word == "and" && i > 0 && t[i - 1].word == "between"
        guard ["to", "through", "or", "past"].contains(word) || between, t[link].open,
              let second = cardinal(t, at: link + 1), !second.ambiguous else { return nil }
        var secondEnd = second.end
        var secondPlain = !second.isYear && !second.hasScale && second.value < 100
        if let point = decimal(t, after: second, from: link + 1) {
            secondEnd = point.end
            secondPlain = false
        }
        // "from zero to one hundred": a second number that is plainly a number takes the first.
        guard secondPlain else {
            // "two to three hundred" and "one or two hundred" mean hundreds: both stay as said.
            let endsWithScale = t[secondEnd].word == "hundred" || bigWords[t[secondEnd].word] != nil
            if word == "past" || (endsWithScale && (word == "or" || first.value >= 2)) { return .skip(secondEnd) }
            return .edit(i, end, text)
        }
        let after = secondEnd + 1 < t.count && t[secondEnd].open ? t[secondEnd + 1].word : ""
        let percent = after == "percent" || (after == "per" && secondEnd + 2 < t.count && t[secondEnd + 2].word == "cent")
        let unitAfter = t[secondEnd].open && (isCountNoun(t, secondEnd + 1) || percent)
        if word == "past" || !unitAfter || (word == "or" && first.single == 1) { return .skip(secondEnd) }
        return .edit(i, end, text)
    }

    /// After these a clock time needs no "am" / "pm" (Aere): "at five thirty", "by ten fifteen".
    private static let timePrepositions: Set<String> = [
        "at", "by", "until", "till", "til", "around", "before", "after", "since", "from",
    ]

    /// "seven fifteen pm" as 7:15, "seven oh five am" as 7:05: the marker stays as written. Aere: also after "at",
    /// "by", "until" … without a marker ("meet at five thirty" 5:30), unless a unit or a number follows.
    private static func clockTime(_ t: [Token], at i: Int) -> Outcome? {
        guard i + 1 < t.count, t[i].open, !t[i + 1].hasDigit, !t[i + 1].protected else { return nil }
        let hour: Int
        switch kind(t[i].word) {
        case let .digit(value)? where value > 0: hour = value
        case let .teen(value)? where value <= 12: hour = value
        default: return nil
        }
        var minutes: Int?
        var end = i + 1
        let unit: Int? = {
            guard t[i + 1].open, i + 2 < t.count, !t[i + 2].hasDigit, !t[i + 2].protected,
                  case let .digit(value)? = kind(t[i + 2].word), value > 0 else {
                return nil
            }
            return value
        }()
        switch kind(t[i + 1].word) {
        case let .teen(value)?:
            minutes = value
        case let .tens(value)? where value <= 50:
            minutes = value
            if let unit {
                minutes = value + unit
                end = i + 2
            }
        case let .tensUnit(value)? where value < 60:
            minutes = value
        default:
            if t[i + 1].word == "oh", let unit {
                minutes = unit
                end = i + 2
            }
        }
        guard let minutes else { return nil }
        let time = t[i].lead + "\(hour):" + (minutes < 10 ? "0" : "") + "\(minutes)"
        if t[end].open, end + 1 < t.count, isMeridiem(t[end + 1]) { return .edit(i, end, time) }
        guard i > 0, t[i - 1].open, !t[i - 1].protected, timePrepositions.contains(t[i - 1].word) else { return nil }
        if t[end].open, end + 1 < t.count {
            let next = t[end + 1]
            if next.hasDigit || isNumberish(next) || isOrdinal(next.word) || isCountNoun(t, end + 1)
                || ["percent", "per", "dollar", "dollars", "cents", "point"].contains(next.word) { return nil }
        }
        return .edit(i, end, time + t[end].trail)
    }

    private static func isMeridiem(_ token: Token) -> Bool {
        let plain = token.word.replacingOccurrences(of: ".", with: "")
        return !token.hasDigit && (plain == "am" || plain == "pm")
    }

    /// "$5", "$15.40" (with "and forty cents"), "$1.2 million", "$5.50".
    private static func money(_ t: [Token], at i: Int, amount: String, isDecimal: Bool, dollars: Int) -> Outcome {
        var written = amount
        var end = dollars
        if isDecimal, let dot = written.firstIndex(of: "."), written.distance(from: dot, to: written.endIndex) == 2 {
            written += "0"
        }
        if !isDecimal, !written.contains(" "), t[dollars].open {
            var j = dollars + 1
            if j < t.count, t[j].word == "and", t[j].open { j += 1 }
            if let cents = cardinal(t, at: j), !cents.ambiguous, !cents.isYear, !cents.hasScale,
               (1...99).contains(cents.value), t[cents.end].open, cents.end + 1 < t.count,
               ["cents", "cent"].contains(t[cents.end + 1].word) {
                written += "." + (cents.value < 10 ? "0" : "") + "\(cents.value)"
                end = cents.end + 1
            }
        }
        return .edit(i, end, t[i].lead + "$" + written + t[end].trail)
    }

    /// A plural noun or a unit: "dogs", "people", "more minutes", "foot", "K".
    private static func isCountNoun(_ t: [Token], _ k: Int) -> Bool {
        guard k < t.count, !t[k].hasDigit, !t[k].core.isEmpty else { return false }
        let word = t[k].word
        if units.contains(word) { return true }
        if bridges.contains(word), t[k].open { return isPlural(t, k + 1) }
        return isPlural(t, k)
    }

    private static func isPlural(_ t: [Token], _ k: Int) -> Bool {
        guard k < t.count, !t[k].hasDigit, t[k].core.first?.isLowercase == true,
              t[k].core.allSatisfy(\.isLetter) else { return false }
        let word = t[k].word
        if irregularPlurals.contains(word) { return true }
        guard word.count >= 3, word.hasSuffix("s"), !notPlural.contains(word), !fractions.contains(word),
              !decades.contains(word) else { return false }
        return !["ss", "us", "is"].contains { word.hasSuffix($0) }
    }
}

// MARK: - Lists (ported from Hex)

/// Dictated lists as lines, with string rules and no model, in English and Spanish (ported from Hex's `SpokenLists`,
/// MIT; other languages are left as they are). Line breaks ("new line", "new paragraph") are `SpokenSymbols`' job, which runs first.
///
/// - Numbered lists: "first … second …" ("1st … 2nd …"), "number one … number two …" ("step", "item", "point"), or
///   "one, … two, …" ("1. … 2. …") become "1. …" lines. The markers count up from one, there are at least two items,
///   none is empty, and every marker starts a clause: the start, after a mark (".", ",", ";", ":", …) or a line break,
///   or after "and"/"then" that do. A bare number needs its comma ("one, …"), except in a short list said without
///   commas (`looseList`: "one milk two eggs"); "finally" or "lastly" ends a list of two or more.
/// - Bullets: "bullet", "bullet point", "next bullet", "next item" said at least twice become "- …" lines.
///   "bullet" may follow any word but "a", "the", "to", … ("a bullet hit the wall").
/// - Text before the first marker is its own line, given a colon unless it ends a sentence; a last item ends at its
///   first sentence, and what follows is its own line. Items start with a capital and lose a trailing comma, period,
///   "and" or "or".
enum SpokenLists {
    static func format(_ text: String, language: String?) -> String {
        guard let table = Table.forLanguage(language), !text.isEmpty else { return text }
        return listing(text, table)
    }

    // MARK: Words

    private struct Token {
        let text: String
        let isWord: Bool
        /// Lowercased, accents and "ñ" folded: "Viñeta" reads "vineta".
        let folded: String
    }

    /// Alternating words (letters, digits, apostrophes) and the separators between them.
    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var currentIsWord: Bool?
        func flush() {
            guard let isWord = currentIsWord else { return }
            let folded = isWord ? current.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) : current
            tokens.append(Token(text: current, isWord: isWord, folded: folded))
        }
        for character in text {
            let isWord = character.isLetter || character.isNumber || character == "'" || character == "’"
            if currentIsWord == isWord {
                current.append(character)
            } else {
                flush()
                current = String(character)
                currentIsWord = isWord
            }
        }
        flush()
        return tokens
    }

    private static func joined(_ tokens: ArraySlice<Token>) -> String {
        tokens.map(\.text).joined()
    }

    /// Marks that end a clause, so a marker after them starts one.
    private static let clauseBoundaries: Set<Character> = [".", ",", ";", ":", "!", "?", "…", "—", "–", "\n", "(", "¿", "¡"]

    private struct Words {
        let tokens: [Token]
        let table: Table

        func isWord(_ index: Int) -> Bool { tokens.indices.contains(index) && tokens[index].isWord }

        func spacesOnly(_ index: Int) -> Bool {
            tokens.indices.contains(index) && !tokens[index].isWord
                && tokens[index].text.allSatisfy { $0 == " " || $0 == "\t" }
        }

        /// Where `words` said one after another (spaces between) starting at `index` end.
        func phrase(_ words: [String], at index: Int) -> Int? {
            var position = index
            for (number, word) in words.enumerated() {
                if number > 0 {
                    guard spacesOnly(position) else { return nil }
                    position += 1
                }
                guard isWord(position), tokens[position].folded == word else { return nil }
                position += 1
            }
            return position
        }

        /// The word right after the separator at `end`, when only spaces come between.
        func nextWord(after end: Int) -> String? {
            spacesOnly(end) && isWord(end + 1) ? tokens[end + 1].folded : nil
        }

        /// The word right before `index`, when only spaces come between.
        func previousWord(before index: Int) -> String? {
            index >= 2 && spacesOnly(index - 1) && isWord(index - 2) ? tokens[index - 2].folded : nil
        }

        /// Whether the word at `index` starts a clause: the text's start, after a mark or a
        /// line break, or after connectors ("and then") that start one.
        func startsClause(_ index: Int) -> Bool {
            var position = index
            while position >= 2 {
                if tokens[position - 1].text.contains(where: clauseBoundaries.contains) { return true }
                guard table.connectors.contains(tokens[position - 2].folded) else { return false }
                position -= 2
            }
            return true
        }

        /// The separator after the word ending at `end`, "" at the end of the text.
        func separator(at end: Int) -> String {
            tokens.indices.contains(end) && !tokens[end].isWord ? tokens[end].text : ""
        }

        /// A number said as a word or written in digits ("two", "dos", "2"), 1 to 20.
        func number(at index: Int) -> Int? {
            guard isWord(index) else { return nil }
            let word = tokens[index].folded
            if let value = table.cardinals[word] { return value }
            guard word.count <= 2, word.allSatisfy(\.isASCII), let value = Int(word), (1...20).contains(value) else { return nil }
            return value
        }
    }

    // MARK: Lists

    private enum Family: Equatable {
        case ordinal
        case cardinal
        case keyword(String)
        case bullet
    }

    private struct Marker {
        let family: Family
        /// The item's number; 0 for "finally".
        let value: Int
        let start: Int
        let end: Int
    }

    private static func markers(_ words: Words) -> [Marker] {
        var found: [Marker] = []
        var index = 0
        while index < words.tokens.count {
            if words.isWord(index), let marker = marker(at: index, words) {
                found.append(marker)
                index = marker.end
            } else {
                index += 1
            }
        }
        return found
    }

    private static func marker(at index: Int, _ words: Words) -> Marker? {
        let table = words.table
        let word = words.tokens[index].folded

        for (phrase, needsMark) in table.finals {
            guard let end = words.phrase(phrase, at: index), words.startsClause(index) else { continue }
            let after = words.separator(at: end)
            if needsMark, !after.hasPrefix(","), !after.hasPrefix(":") { continue }
            return Marker(family: .ordinal, value: 0, start: index, end: end)
        }
        for (phrase, value) in table.ordinalPhrases {
            guard let end = words.phrase(phrase, at: index), words.startsClause(index) else { continue }
            return Marker(family: .ordinal, value: value, start: index, end: end)
        }
        if table.keywords.contains(word), words.spacesOnly(index + 1), let value = words.number(at: index + 2),
           words.startsClause(index) {
            return Marker(family: .keyword(word), value: value, start: index, end: index + 3)
        }
        for (phrase, strict) in table.bullets {
            guard let end = words.phrase(phrase, at: index) else { continue }
            let previous = words.previousWord(before: index)
            let starts = words.startsClause(index)
                || (!strict && !(previous.map(table.determiners.contains) ?? false))
            if !starts { return nil }
            if let next = words.nextWord(after: end), table.bulletFollowers.contains(next) { return nil }
            return Marker(family: .bullet, value: 1, start: index, end: end)
        }
        if let value = table.ordinal(word), words.startsClause(index) {
            if words.spacesOnly(index + 1), words.phrase(table.ofAll, at: index + 2) != nil {
                return Marker(family: .ordinal, value: value, start: index, end: index + 1 + 2 * table.ofAll.count)
            }
            if let next = words.nextWord(after: index + 1), table.ordinalFollowers.contains(next) { return nil }
            return Marker(family: .ordinal, value: value, start: index, end: index + 1)
        }
        if let value = words.number(at: index), words.startsClause(index) {
            // A bare number counts only with its mark and a space after: "one, eggs", "1. eggs",
            // never "1:30" or "1.5".
            let separator = words.separator(at: index + 1)
            guard let mark = separator.first, ",:.)".contains(mark),
                  separator.dropFirst().first?.isWhitespace ?? (index + 2 >= words.tokens.count) else { return nil }
            return Marker(family: .cardinal, value: value, start: index, end: index + 1)
        }
        return nil
    }

    /// The lists among `markers` in order: numbered runs counting up from 1, and two bullets or
    /// more.
    private static func lists(_ markers: [Marker]) -> [[Marker]] {
        var runs: [[Marker]] = []
        for (position, first) in markers.enumerated() {
            if first.family == .bullet {
                let run = markers[position...].filter { $0.family == .bullet }
                if run.count >= 2 { runs.append(Array(run)) }
                continue
            }
            guard first.value == 1 else { continue }
            var run = [first]
            for marker in markers[(position + 1)...] where marker.family == first.family {
                if marker.value == run.count + 1 {
                    run.append(marker)
                } else if marker.value == 0, run.count >= 2 {
                    run.append(marker)
                    break
                }
            }
            if run.count >= 2 { runs.append(run) }
        }
        return runs
    }

    private static func listing(_ text: String, _ table: Table) -> String {
        let words = Words(tokens: tokenize(text), table: table)
        for run in lists(markers(words)) {
            // A run with an empty item ("one, two, three, go") is no list; a later one may be.
            if let formatted = format(run, words) { return formatted }
        }
        return looseList(words) ?? text
    }

    // MARK: Lists said without commas (Aere)

    /// Words before "one" that lead a list said without commas: "shopping list one milk two eggs".
    private static let looseLeads: Set<String> = ["list", "lists", "items", "things", "groceries", "list:"]
    /// Words right after a number that make it prose, not a list: "one of them", "one more thing", "one day".
    private static let looseStops: Set<String> = [
        "of", "more", "less", "or", "and", "to", "by", "another", "at", "in", "on", "is", "was", "are", "were", "for",
        "with", "day", "days", "time", "times", "thing", "things", "way", "person", "last", "other", "others", "which",
        "that", "who", "thousand", "hundred", "million", "point", "percent", "minute", "minutes", "second", "seconds",
        "hour", "hours", "week", "weeks", "year", "years", "month", "months", "a", "an", "the", "i", "it", "you", "we",
        "he", "she", "they", "am", "pm", "o'clock",
    ]

    /// "one milk two eggs three bread" → "1. Milk\n2. Eggs\n3. Bread": bare cardinals counting up from one, the
    /// first starting a clause (or after "list"), every item one to three words with only spaces or commas between
    /// them and not starting like prose ("one of them", "one more"), two items or more. The last item ends at its
    /// sentence; what follows is its own line.
    private static func looseList(_ words: Words) -> String? {
        let tokens = words.tokens
        let positions = tokens.indices.filter { tokens[$0].isWord }
        func value(_ p: Int) -> Int? { words.table.cardinals[tokens[positions[p]].folded] }
        func joinsItem(_ from: Int, _ to: Int) -> Bool {
            // Between two words of one item (or a marker and its item): spaces and commas only.
            (from + 1..<to).allSatisfy { !tokens[$0].isWord && tokens[$0].text.allSatisfy { " \t,".contains($0) } }
        }
        for first in positions.indices where value(first) == 1 {
            let index = positions[first]
            let leads = first > 0 && looseLeads.contains(tokens[positions[first - 1]].folded) && words.spacesOnly(index - 1)
            guard words.startsClause(index) || leads else { continue }
            var markers = [first]
            var current = first
            while true {
                let expected = markers.count + 1
                let low = current + 2, high = min(current + 4, positions.count - 1)
                guard low <= high,
                      let next = (low...high).first(where: { value($0) == expected }),
                      (current..<next).allSatisfy({ joinsItem(positions[$0], positions[$0 + 1]) }) else { break }
                markers.append(next)
                current = next
            }
            guard markers.count >= 2 else { continue }
            // The last item: up to three words, to its sentence's end or the text's.
            var lastEnd = current
            while lastEnd + 1 < positions.count, lastEnd - current < 3, joinsItem(positions[lastEnd], positions[lastEnd + 1]),
                  value(lastEnd + 1) == nil {
                lastEnd += 1
            }
            guard lastEnd > current else { continue }
            let afterLast = positions[lastEnd] + 1
            if afterLast < tokens.count {
                let separator = tokens[afterLast].text
                guard separator.contains(where: { ".!?\n".contains($0) }) || afterLast + 1 == tokens.count else { continue }
            }
            var items: [String] = []
            for (n, marker) in markers.enumerated() {
                let startWord = marker + 1
                let endWord = n + 1 < markers.count ? markers[n + 1] - 1 : lastEnd
                guard startWord <= endWord, endWord - startWord < 3,
                      !looseStops.contains(tokens[positions[startWord]].folded),
                      (startWord...endWord).allSatisfy({ value($0) == nil }) else { items = []; break }
                items.append(cleanItem(joined(tokens[positions[startWord]...positions[endWord]]), words.table))
            }
            guard items.count == markers.count, !items.contains(where: \.isEmpty) else { continue }
            var output = ""
            var lead = joined(tokens[..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
            while let mark = lead.last, ",;-–—".contains(mark) { lead.removeLast() }
            if let mark = lead.last {
                if mark.isLetter || mark.isNumber { lead += ":" }
                output = lead + "\n"
            }
            output += items.enumerated().map { "\($0.offset + 1). " + $0.element }.joined(separator: "\n")
            if afterLast < tokens.count {
                let tail = joined(tokens[afterLast...]).drop { " \t.,".contains($0) }
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !tail.isEmpty { output += "\n" + tail }
            }
            return output
        }
        return nil
    }

    private static func format(_ run: [Marker], _ words: Words) -> String? {
        let tokens = words.tokens
        let table = words.table
        guard let last = run.last else { return nil }

        // The last item ends at its first sentence (or line); what follows is its own line.
        var itemsEnd = tokens.count
        var tailBreak = "\n"
        var sawWord = false
        for index in last.end..<tokens.count {
            if tokens[index].isWord {
                sawWord = true
                continue
            }
            guard sawWord, index + 1 < tokens.count else { continue }
            let separator = tokens[index].text
            if separator.contains("\n") || endsSentence(separator, after: tokens[index - 1].folded) {
                itemsEnd = index
                tailBreak = separator.contains("\n\n") ? "\n\n" : "\n"
                break
            }
        }

        var items: [String] = []
        for (number, marker) in run.enumerated() {
            let end = number + 1 < run.count ? run[number + 1].start : itemsEnd
            var raw = joined(tokens[marker.end..<end])
            // The last item keeps its sentence's mark ("?", "!") but not what follows.
            if number + 1 == run.count, itemsEnd < tokens.count {
                let separator = tokens[itemsEnd].text
                raw += separator.prefix { !$0.isWhitespace }
            }
            let item = cleanItem(raw, table)
            guard !item.isEmpty else { return nil }
            items.append(item)
        }

        var output = ""
        let leadIn = joined(tokens[..<run[0].start])
        let leadTrimmed = String(leadIn.reversed().drop { $0 == " " || $0 == "\t" }.reversed())
        if leadTrimmed.hasSuffix("\n") {
            output = leadTrimmed
        } else {
            var lead = stripTrailingConnectors(leadIn.trimmingCharacters(in: .whitespacesAndNewlines), table)
            while let mark = lead.last, ",;-–—".contains(mark) {
                lead.removeLast()
                lead = lead.trimmingCharacters(in: .whitespaces)
            }
            if let mark = lead.last {
                if mark.isLetter || mark.isNumber { lead += ":" }
                output = lead + "\n"
            }
        }

        let isBullet = run[0].family == .bullet
        output += items.enumerated()
            .map { isBullet ? "- " + $0.element : "\($0.offset + 1). " + $0.element }
            .joined(separator: "\n")

        if itemsEnd < tokens.count {
            let tail = joined(tokens[(itemsEnd + 1)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                output += tailBreak + listing(tail, table)
            }
        }
        return output
    }

    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "jr", "sr", "prof", "vs", "etc", "inc", "ltd", "approx", "sra", "dra", "ud", "uds",
    ]

    /// Whether `separator` ends a sentence after `word`: ".", "!", "?" or "…" then a space,
    /// never after "Dr" or an initial.
    private static func endsSentence(_ separator: String, after word: String) -> Bool {
        guard let markIndex = separator.firstIndex(where: { ".!?…".contains($0) }),
              separator[separator.index(after: markIndex)...].first?.isWhitespace == true else { return false }
        if separator[markIndex] == "." && (abbreviations.contains(word) || (word.count == 1 && word.first?.isLetter == true)) {
            return false
        }
        return true
    }

    /// An item's text: no leading marks, no trailing comma, period, "and" or "or", and a capital
    /// first letter (never on "iPhone" or an address).
    private static func cleanItem(_ raw: String, _ table: Table) -> String {
        var item = String(raw.drop { " \t\n,:.;)-–—".contains($0) })
        var previous = ""
        while previous != item {
            previous = item
            item = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !item.hasSuffix("..."), let mark = item.last, ",;:.".contains(mark) {
                item.removeLast()
            }
            item = stripTrailingConnectors(item, table)
        }
        return capitalizingFirstWord(item)
    }

    /// `text` without the connectors ("and", "y luego") a next item's marker leaves at its end.
    private static func stripTrailingConnectors(_ text: String, _ table: Table) -> String {
        var text = text
        while let space = text.lastIndex(where: { $0 == " " || $0 == "," }) {
            let last = text[text.index(after: space)...].folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            guard table.connectors.contains(last) || table.alternatives.contains(last) else { break }
            text = String(text[..<space]).trimmingCharacters(in: .whitespaces)
            while text.last == "," { text.removeLast() }
        }
        return text
    }

    private static func capitalizingFirstWord(_ text: String) -> String {
        guard let first = text.firstIndex(where: \.isLetter) else { return text }
        let word = text[first...].prefix { !$0.isWhitespace }
        if word.contains("@") || word.dropFirst().contains(where: \.isUppercase) { return text }
        var result = text
        result.replaceSubrange(first...first, with: String(text[first]).uppercased())
        return result
    }

    // MARK: Words per language

    private struct Table {
        /// Phrases that break a line.
        let breaks: [([String], String)]
        /// Words before a phrase that make it a noun, not a command: "a new line", "the bullet".
        let determiners: Set<String>
        /// Words after "new line" that make it a noun: "new line of shoes".
        let breakFollowers: Set<String>
        let connectors: Set<String>
        /// "or", stripped from an item's end like a connector.
        let alternatives: Set<String>
        let ordinals: [String: Int]
        /// Ordinal suffixes written after digits: "1st", "2nd".
        let digitOrdinalSuffixes: [String]
        let ordinalPhrases: [([String], Int)]
        /// Words right after an ordinal that keep it prose: "first time", "second guess".
        let ordinalFollowers: Set<String>
        /// "first of all".
        let ofAll: [String]
        /// "finally", "lastly"; the flag asks for a comma after ("last, …").
        let finals: [([String], Bool)]
        let cardinals: [String: Int]
        /// "number one", "step one".
        let keywords: Set<String>
        /// Bullet phrases, longest first; the flag asks for a clause start.
        let bullets: [([String], Bool)]
        /// Words right after "bullet" that keep it prose: "bullet points", "bullet train".
        let bulletFollowers: Set<String>

        func ordinal(_ word: String) -> Int? {
            if let value = ordinals[word] { return value }
            for suffix in digitOrdinalSuffixes where word.hasSuffix(suffix) {
                let digits = word.dropLast(suffix.count)
                if !digits.isEmpty, digits.count <= 2, digits.allSatisfy(\.isASCII), let value = Int(digits),
                   (1...20).contains(value) {
                    return value
                }
            }
            return nil
        }

        static func forLanguage(_ language: String?) -> Table? {
            let code = language.flatMap { Locale(identifier: $0).language.languageCode?.identifier } ?? "en"
            switch code {
            case "en": return english
            case "es": return spanish
            default: return nil
            }
        }

        /// Hex's Spanish table (`ios/HEXShared/Formatting/SpokenLists.swift`, MIT), words without accents (they are
        /// matched folded).
        static let spanish = Table(
            breaks: [
                (["nuevo", "parrafo"], "\n\n"), (["nueva", "linea"], "\n"), (["salto", "de", "linea"], "\n"),
            ],
            determiners: [
                "un", "una", "el", "la", "los", "las", "este", "esta", "estos", "estas", "ese", "esa", "eso", "mi",
                "mis", "tu", "tus", "su", "sus", "nuestra", "nuestro", "otra", "otro", "cada", "de", "del", "con",
                "en", "para", "por", "al", "a",
            ],
            breakFollowers: ["de", "del", "es", "fue", "que", "para", "y"],
            connectors: ["y", "e", "luego", "despues", "tambien"],
            alternatives: ["o", "u"],
            ordinals: [
                "primero": 1, "primera": 1, "primeramente": 1, "segundo": 2, "segunda": 2, "tercero": 3,
                "tercera": 3, "cuarto": 4, "cuarta": 4, "quinto": 5, "quinta": 5, "sexto": 6, "sexta": 6,
                "septimo": 7, "septima": 7, "octavo": 8, "octava": 8, "noveno": 9, "novena": 9, "decimo": 10,
                "decima": 10,
            ],
            digitOrdinalSuffixes: ["º", "ª"],
            ordinalPhrases: [
                (["en", "primer", "lugar"], 1), (["en", "segundo", "lugar"], 2), (["en", "tercer", "lugar"], 3),
                (["en", "cuarto", "lugar"], 4), (["en", "quinto", "lugar"], 5),
            ],
            ordinalFollowers: [
                "vez", "veces", "lugar", "dia", "dias", "plato", "piso", "mano", "grado", "premio", "parte", "nombre",
                "ano", "anos", "mes", "semana", "momento", "paso", "pasos", "hijo", "hija", "ministro", "ministra",
                "actor", "plano", "mundo", "tiempo", "ciclo", "curso", "nivel", "puesto", "de", "del", "en", "que",
                "es", "fue", "y", "o", "a", "con", "amor", "intento", "capitulo", "temporada", "clase", "fila",
            ],
            ofAll: ["de", "todo"],
            finals: [
                (["en", "ultimo", "lugar"], false), (["por", "ultimo"], false), (["finalmente"], false),
            ],
            cardinals: [
                "uno": 1, "una": 1, "dos": 2, "tres": 3, "cuatro": 4, "cinco": 5, "seis": 6, "siete": 7, "ocho": 8,
                "nueve": 9, "diez": 10,
            ],
            keywords: ["numero", "paso"],
            bullets: [
                (["siguiente", "vineta"], false), (["siguiente", "elemento"], false), (["vineta"], false),
                (["guion"], true),
            ],
            bulletFollowers: ["de", "del", "es", "fue", "que"]
        )

        static let english = Table(
            breaks: [(["new", "paragraph"], "\n\n"), (["new", "line"], "\n"), (["line", "break"], "\n")],
            determiners: [
                "a", "an", "the", "this", "that", "these", "those", "my", "your", "his", "her", "its", "our", "their",
                "one", "another", "every", "each", "any", "some", "no", "to", "of", "in", "on", "with", "for", "at",
                "by", "from", "silver", "magic", "rubber", "plastic", "stray", "whole", "entire",
            ],
            breakFollowers: [
                "of", "items", "item", "is", "was", "are", "were", "has", "had", "will", "would", "that", "which",
                "for", "from", "cook", "cooks", "worker", "workers", "manager", "managers", "up", "breaks",
            ],
            connectors: ["and", "then", "also", "plus"],
            alternatives: ["or"],
            ordinals: [
                "first": 1, "firstly": 1, "second": 2, "secondly": 2, "third": 3, "thirdly": 3, "fourth": 4,
                "fourthly": 4, "fifth": 5, "fifthly": 5, "sixth": 6, "seventh": 7, "eighth": 8, "ninth": 9,
                "tenth": 10,
            ],
            digitOrdinalSuffixes: ["st", "nd", "rd", "th"],
            ordinalPhrases: [],
            ordinalFollowers: [
                "time", "times", "place", "thing", "things", "one", "ones", "day", "days", "week", "weeks", "month",
                "months", "year", "years", "half", "class", "person", "people", "hand", "floor", "grade", "round",
                "prize", "guess", "guessed", "guessing", "nature", "rate", "aid", "base", "cousin", "cousins", "date",
                "name", "impression", "choice", "language", "lady", "world", "edition", "gear", "love", "sight",
                "glance", "mate", "chance", "try", "attempt", "look", "night", "kiss", "draft", "opinion", "wave",
                "quarter", "season", "episode", "chapter", "page", "row", "team", "degree", "letter", "word", "words",
                "course", "act", "part", "period", "hour", "minute", "thought", "thoughts", "off", "up", "to", "in",
                "on", "at", "and", "or", "is", "was", "came", "come", "served", "last", "of", "string", "fiddle",
                "semester", "term", "born", "child", "son", "daughter", "baby", "wife", "husband", "job", "line",
                "generation", "step", "steps", "officer", "lieutenant", "amendment", "street", "avenue", "best",
                "most", "largest", "biggest",
            ],
            ofAll: ["of", "all"],
            finals: [(["last", "but", "not", "least"], false), (["finally"], false), (["lastly"], false), (["last"], true)],
            cardinals: [
                "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9,
                "ten": 10,
            ],
            keywords: ["number", "step", "item", "point"],
            bullets: [
                (["bullet", "point"], false), (["next", "bullet"], false), (["next", "item"], false),
                (["bullet"], false),
            ],
            bulletFollowers: [
                "points", "proof", "proofs", "train", "trains", "wound", "wounds", "hole", "holes", "journal",
                "journals", "casing", "casings", "shell", "shells", "ant", "ants", "is", "was", "hit", "hits",
                "went", "flew", "of", "in", "list", "lists",
            ]
        )

    }
}
