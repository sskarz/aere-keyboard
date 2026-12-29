import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

// "✨ Fix" and the writing-tools panel (docs/research/capabilities/00-master-list.md A8). A cheap check runs once
// per finished sentence (spelling via UITextChecker and the keyboard's own dictionary, a few rules, and iOS 27's
// grammar checker when it answers); the chip shows only when something looks wrong. Apple Intelligence runs only on
// a tap, on this iPhone, and every change it makes can be undone.

// MARK: - Finding the sentence

/// A piece of the host's text before the cursor that a tool rewrites: `text`, then `trailing` (the spaces / return
/// typed after it, kept as they are).
struct RewriteTarget: Equatable {
    enum Source: Equatable { case sentence, selection }
    var text: String
    var trailing: String = ""
    var source: Source = .sentence
}

enum SentenceFinder {
    static let terminators: Set<Character> = [".", "?", "!", "…"]
    private static let closers: Set<Character> = ["\"", "”", "’", "'", ")", "]"]

    /// The sentence the user just finished (ended with . ? ! or return), with what was typed after it. Nil while a
    /// sentence is still being typed.
    static func endedSentence(in context: String) -> RewriteTarget? {
        let trailing = String(context.reversed().prefix(while: { $0 == " " || $0 == "\n" }).reversed())
        let body = String(context.dropLast(trailing.count))
        guard !body.isEmpty else { return nil }
        var tail = body.reversed().drop(while: { closers.contains($0) })
        let ended = tail.first.map { terminators.contains($0) } ?? false
        guard ended || trailing.contains("\n") else { return nil }
        if ended { tail = tail.dropFirst() }
        let sentence = String(body.suffix(from: sentenceStart(in: body, searchingBefore: tail.count)))
            .trimmingCharacters(in: .whitespaces)
        guard !sentence.isEmpty else { return nil }
        return RewriteTarget(text: sentence, trailing: trailing)
    }

    /// The sentence around the end of `context`: the finished one (with its trailing spaces), else the one being
    /// typed. Nil when there is nothing but spaces.
    static func currentSentence(in context: String) -> RewriteTarget? {
        if let ended = endedSentence(in: context) { return ended }
        let trailing = String(context.reversed().prefix(while: { $0 == " " }).reversed())
        let body = String(context.dropLast(trailing.count))
        let sentence = String(body.suffix(from: sentenceStart(in: body, searchingBefore: body.count)))
            .trimmingCharacters(in: .whitespaces)
        guard !sentence.isEmpty else { return nil }
        return RewriteTarget(text: sentence, trailing: trailing)
    }

    /// Where the sentence ending at `limit` (a character count into `body`) starts: after the last sentence end
    /// followed by a space, or the last return, before it.
    private static func sentenceStart(in body: String, searchingBefore limit: Int) -> String.Index {
        let chars = Array(body)
        var i = min(limit, chars.count) - 1
        while i >= 0 {
            let c = chars[i]
            if c == "\n" { return body.index(body.startIndex, offsetBy: i + 1) }
            if c == " ", i > 0 {
                var j = i - 1
                while j >= 0, closers.contains(chars[j]) { j -= 1 }
                if j >= 0, terminators.contains(chars[j]) { return body.index(body.startIndex, offsetBy: i + 1) }
            }
            i -= 1
        }
        return body.startIndex
    }

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).filter { $0.contains(where: \.isLetter) }.count
    }
}

// MARK: - The cheap check

/// Counts the likely problems in a sentence without Apple Intelligence: misspelled words (UITextChecker, ignoring
/// words the keyboard knows and capitalised names), a repeated word, common slips ("could of", "alot") and grammar
/// slips with no spelling error ("i has went", `grammarSlipCount`). Pure apart from the injected spell checker, so
/// it is unit tested.
enum ProofreadPrecheck {
    /// Words UITextChecker says are misspelled (closure so tests can fake it): returns the flagged words.
    typealias SpellCheck = (String) -> [String]

    /// Misspellings the dictionary may know from chat text, and two-word slips no spell checker flags.
    static let slipWords: Set<String> = [
        "alot", "irregardless", "definately", "seperate", "recieve", "untill", "wich", "thier", "teh", "dont",
        "doesnt", "didnt", "isnt", "im", "ive", "thats", "whats", "becuase", "tommorow", "freind", "wierd",
    ]
    static let slipPairs: Set<String> = ["could of", "should of", "would of", "must of", "your welcome"]

    /// `isForeign`: words of a language the checks don't know, which are never a problem ("malli malli").
    static func issueCount(in sentence: String, spellCheck: SpellCheck, isKnownWord: (String) -> Bool,
                           isForeign: (String) -> Bool = { _ in false }) -> Int {
        guard SentenceFinder.wordCount(sentence) >= 3 else { return 0 }
        let words = sentence.split(whereSeparator: { $0.isWhitespace }).map {
            $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
        }.filter { !$0.isEmpty }
        let lower = words.map { $0.lowercased() }
        var flaggedWords = Set<String>()
        for flagged in spellCheck(sentence).prefix(5) {
            // Names and words this keyboard knows (the dictionary, contacts, learned words) aren't errors.
            if flagged.first?.isUppercase == true, words.first != flagged { continue }
            if isKnownWord(flagged) || isForeign(flagged) { continue }
            flaggedWords.insert(flagged.lowercased())
        }
        flaggedWords.formUnion(lower.filter { slipWords.contains($0) && !isForeign($0) })
        var count = flaggedWords.count
        for i in lower.indices.dropFirst() {
            let pair = lower[i - 1] + " " + lower[i]
            // A doubled word ("the the"), except the ones English doubles ("that that", "had had").
            if lower[i] == lower[i - 1], lower[i].count > 1, !["that", "had", "very", "no", "bye"].contains(lower[i]),
               !isForeign(lower[i]) {
                count += 1
            }
            if slipPairs.contains(pair) { count += 1 }
        }
        return count + grammarSlipCount(in: sentence)
    }

    // MARK: Grammar slips with no spelling error

    /// Subject–verb slips ("i has", "they was", "he don't") and wrong past forms ("has went", "have saw") that no
    /// spell checker flags. A short curated list plus a few rules, so ordinary mistakes get ✨ Fix even when iOS's
    /// grammar checker says nothing. A lowercase "i" on its own is never a slip (the Casual style is all lower case).
    /// Pairs never cross punctuation ("get it, have fun"), and a question's helper verb before the subject ("does
    /// he have", "where'd she go") keeps the verb's plain form correct.
    static func grammarSlipCount(in sentence: String) -> Int {
        var count = 0
        for clause in clauses(of: sentence) {
            for i in clause.indices {
                let word = clause[i]
                let next = i + 1 < clause.count ? clause[i + 1] : nil
                let previous = i > 0 ? clause[i - 1] : nil
                if let next, agreementSlip(subject: word, verb: next, previous: previous) { count += 1 }
                if isHaveWord(word), wrongPastAfterHave(clause, from: i + 1),
                   !isRelativeClauseHave(clause, at: i) {
                    count += 1
                }
                // "i seen it", "we seen him": "seen" needs have / be before it.
                if next == "seen", ["i", "he", "she", "we", "they"].contains(word),
                   previous.map({ !isHelper($0) && !beWords.contains($0) }) ?? true {
                    count += 1
                }
            }
        }
        return count
    }

    /// The sentence's clauses (split at punctuation), each as lowercase words; apostrophes stay ("don't", "i've").
    static func clauses(of sentence: String) -> [[String]] {
        let breaks = CharacterSet(charactersIn: ",;:.!?()\"“”—–…\n")
        return sentence.replacingOccurrences(of: "’", with: "'").lowercased()
            .components(separatedBy: breaks)
            .map { clause in
                clause.split(whereSeparator: { $0.isWhitespace })
                    .map { $0.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols)
                        .subtracting(CharacterSet(charactersIn: "'"))) }
                    .filter { !$0.isEmpty }
            }
            .filter { !$0.isEmpty }
    }

    /// Third-person verbs that are wrong after i / you / we / they.
    static let thirdPersonVerbs: Set<String> = [
        "has", "is", "does", "doesn't", "goes", "wants", "likes", "needs", "knows", "thinks", "says", "gets", "makes",
    ]
    /// The verb forms that are wrong right after each subject (nothing is guessed for other words).
    static let wrongVerbsAfter: [String: Set<String>] = [
        "i": thirdPersonVerbs.union(["are"]),
        "you": thirdPersonVerbs.union(["was"]),
        "we": thirdPersonVerbs.union(["was"]),
        "they": thirdPersonVerbs.union(["was"]),
        // Not "like" ("she like totally forgot" is a filler) and not "need" ("he need not worry").
        "he": ["have", "are", "don't", "do", "go", "want", "know", "think", "say", "get", "make"],
        "she": ["have", "are", "don't", "do", "go", "want", "know", "think", "say", "get", "make"],
        "it": ["have", "are", "don't"],
    ]
    /// Helper verbs that can come before a subject in a question or after "let" / "make" ("does he have", "can she
    /// go", "let it have"): the plain verb after the subject is right there.
    static let helperWords: Set<String> = [
        "do", "does", "did", "don't", "doesn't", "didn't", "dont", "doesnt", "didnt",
        "can", "could", "will", "would", "shall", "should", "may", "might", "must",
        "can't", "cant", "cannot", "couldn't", "couldnt", "won't", "wont", "wouldn't", "wouldnt",
        "shouldn't", "shouldnt", "mustn't", "let", "make", "makes", "made", "help", "helps", "helped",
        "have", "has", "had", "watch", "watched", "see", "saw", "hear", "heard",
    ]
    static let beWords: Set<String> = ["am", "is", "are", "was", "were", "be", "been", "being", "isn't", "aren't",
                                       "wasn't", "weren't"]
    /// Words that start a new clause, after which "you" / "it" are the subject ("and you is", "if it have").
    static let clauseOpeners: Set<String> = [
        "and", "but", "so", "or", "then", "because", "cause", "cuz", "bc", "if", "when", "whether", "that", "after",
        "before", "since", "while", "think", "guess", "hope", "bet", "said", "says", "yesterday", "today", "tonight",
        "now", "also", "actually", "honestly", "literally", "basically", "well", "oh", "ok", "okay", "yeah", "yes",
        "no", "lol", "um", "uh",
    ]

    private static func isHelper(_ word: String) -> Bool {
        helperWords.contains(word) || word.hasSuffix("'d") || word.hasSuffix("'ll") // "where'd he go", "who'll she"
    }

    private static func agreementSlip(subject: String, verb: String, previous: String?) -> Bool {
        guard let wrong = wrongVerbsAfter[subject], wrong.contains(verb) else { return false }
        if let previous, isHelper(previous) { return false } // "does he have", "would she like"
        // "you" and "it" are objects too ("the gift I gave you is lovely", "get it done"): only after a clause start.
        if subject == "you" || subject == "it" {
            guard previous.map(clauseOpeners.contains) ?? true else { return false }
        }
        return true
    }

    /// Past tenses that are wrong where a past participle belongs ("has went" → "has gone").
    static let pastNotParticiple: Set<String> = [
        "went", "came", "saw", "did", "ate", "ran", "wrote", "took", "gave", "began", "drank", "swam", "sang", "rang",
        "spoke", "stole", "chose", "froze", "knew", "grew", "threw", "flew", "drove", "rode", "fell", "became", "wore",
        "tore", "shook", "sank", "shrank",
    ]
    /// Words that may sit between have and its participle ("have already went", "hasn't ever saw").
    private static let haveAdverbs: Set<String> = ["already", "just", "never", "not", "ever", "finally", "also", "all",
                                                   "both", "recently", "really", "actually", "only", "even"]

    private static func isHaveWord(_ word: String) -> Bool {
        ["has", "have", "had", "having", "hasn't", "haven't", "hadn't", "hasnt", "havent", "hadnt"].contains(word)
            || word.hasSuffix("'ve") || word.hasSuffix("'d") // "i've went"; "i'd went" is wrong as had or would
    }

    private static func wrongPastAfterHave(_ clause: [String], from start: Int) -> Bool {
        var j = start
        if j < clause.count, haveAdverbs.contains(clause[j]) { j += 1 }
        return j < clause.count && pastNotParticiple.contains(clause[j])
    }

    /// "everything I had went to rent", "the money we had went …": here "had" ends a relative clause and the past
    /// tense is the sentence's own verb. Told apart by a word before the pronoun that isn't a clause start.
    private static func isRelativeClauseHave(_ clause: [String], at i: Int) -> Bool {
        guard i >= 2, ["i", "you", "he", "she", "it", "we", "they"].contains(clause[i - 1]) else { return false }
        let before = clause[i - 2]
        return !(clauseOpeners.contains(before) && before != "that")
    }

    /// UITextChecker's misspelled words in `text`.
    static func misspelledWords(_ text: String, checker: UITextChecker, language: String) -> [String] {
        let ns = text as NSString
        var found: [String] = []
        var offset = 0
        while offset < ns.length, found.count < 6 {
            let range = checker.rangeOfMisspelledWord(in: text, range: NSRange(location: 0, length: ns.length),
                                                      startingAt: offset, wrap: false, language: language)
            guard range.location != NSNotFound else { break }
            found.append(ns.substring(with: range))
            offset = range.location + range.length
        }
        return found
    }
}

// MARK: - The tools

enum WritingTool: String, CaseIterable, Identifiable, Equatable {
    case proofread, shorten, friendlier, professional, emojify

    var id: String { rawValue }

    var title: String {
        switch self {
        case .proofread: return "Proofread"
        case .shorten: return "Shorten"
        case .friendlier: return "Friendlier"
        case .professional: return "Professional"
        case .emojify: return "Emojify"
        }
    }

    var systemImage: String {
        switch self {
        case .proofread: return "checkmark.circle"
        case .shorten: return "arrow.down.right.and.arrow.up.left"
        case .friendlier: return "face.smiling"
        case .professional: return "briefcase"
        case .emojify: return "sparkles"
        }
    }

    /// The rules every tool follows (the session's instructions).
    static let instructions = "You rewrite a short piece of text that someone is typing on their phone, as asked. Answer with the rewritten text only: no quotes, no notes, no greeting, no explanation. Keep the same language, the same person speaking, and every fact, name, number and link."

    /// What this tool asks for (the start of the prompt, before the text).
    var task: String {
        switch self {
        case .proofread:
            return "Correct the spelling, grammar, punctuation and capital letters in this text. Keep the words, the order and the tone otherwise. When the text says when something happened (yesterday, last week, an hour ago), use the simple past: \"i has went there yesterday\" becomes \"I went there yesterday\", not \"I have gone there yesterday\"."
        case .shorten:
            return "Rewrite this text so it says the same thing in clearly fewer words."
        case .friendlier:
            return "Rewrite this text in a warm, upbeat, friendly tone, the way a good friend would say it, with correct spelling and capital letters."
        case .professional:
            return "Rewrite this text so it sounds polished and professional, as for a colleague or a client, with full sentences, correct capital letters and punctuation."
        case .emojify:
            return "Add two or three fitting emoji to this text where they belong. Keep the words as they are."
        }
    }

    func prompt(for text: String) -> String {
        task + "\n\nText:\n" + text
    }
}

enum WritingToolsError: Error, Equatable {
    case unavailable
    case rejected
    case timedOut
}

/// Runs a tool with Apple Intelligence (on this iPhone, like the dictation cleanup).
enum WritingToolsEngine {
    /// Apple Intelligence is on and ready. When it isn't, the ✨ chip never shows and the panel says why.
    static var isAvailable: Bool {
        #if DEBUG
        if AppGroupConfig.defaults.string(forKey: debugFakeResultKey) != nil { return true }
        #endif
        return DictationCleaner.availability == .available
    }

    #if DEBUG
    /// Simulator testing: when set (App Group), every tool answers with this text after a short pause instead of
    /// calling Apple Intelligence. "{input}" is replaced by the text sent; "{fix}" by a built-in fix of common slips.
    static let debugFakeResultKey = "debug.writingToolsFakeResult"
    #endif

    static func run(_ tool: WritingTool, on text: String) async throws -> String {
        #if DEBUG
        if let fake = AppGroupConfig.defaults.string(forKey: debugFakeResultKey) {
            try await Task.sleep(nanoseconds: 700_000_000)
            try Task.checkCancellation()
            return fake.replacingOccurrences(of: "{input}", with: text)
                .replacingOccurrences(of: "{fix}", with: debugFix(text))
        }
        #endif
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard DictationCleaner.availability == .available else { throw WritingToolsError.unavailable }
            let session = LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations),
                                               instructions: WritingTool.instructions)
            let options = GenerationOptions(samplingMode: .greedy,
                                            maximumResponseTokens: min(1024, max(96, text.count)))
            let response = try await session.respond(to: tool.prompt(for: text), options: options)
            try Task.checkCancellation()
            guard let checked = validate(response.content, input: text, tool: tool) else { throw WritingToolsError.rejected }
            return checked
        }
        #endif
        throw WritingToolsError.unavailable
    }

    /// The model's answer, tidied (quotes, "Here is…"), or nil when it isn't an edit of the text (empty, a refusal,
    /// far longer than asked).
    static func validate(_ answer: String, input: String, tool: WritingTool) -> String? {
        var text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Text:", "Here is the edited text:", "Here's the edited text:", "Edited text:", "Here is the text:"]
        where text.lowercased().hasPrefix(prefix.lowercased()) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let quotes: [(Character, Character)] = [("\"", "\""), ("“", "”")]
        for (open, close) in quotes where text.count >= 2 && text.first == open && text.last == close
            && !(input.first == open && input.last == close) {
            text = String(text.dropFirst().dropLast())
        }
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let refusals = ["i'm sorry", "i am sorry", "i can't", "i cannot", "as an ai", "i'm unable", "sorry, but"]
        if refusals.contains(where: lower.hasPrefix), !input.lowercased().hasPrefix(String(lower.prefix(8))) { return nil }
        let limit = tool == .emojify ? input.count * 2 + 40 : input.count * 2 + 30
        guard text.count <= limit else { return nil }
        // Keep the sentence end the user typed (the model sometimes drops or adds the final period).
        if tool != .emojify, let last = input.last, SentenceFinder.terminators.contains(last),
           let mine = text.last, !SentenceFinder.terminators.contains(mine), !(mine.unicodeScalars.first?.properties.isEmoji ?? false) {
            text.append(last)
        }
        return text
    }

    #if DEBUG
    /// A rules-only "fix" for the simulator demo hook: the precheck's slips and a few spellings.
    static func debugFix(_ text: String) -> String {
        let fixes = ["teh": "the", "recieve": "receive", "definately": "definitely", "seperate": "separate",
                     "alot": "a lot", "could of": "could have", "should of": "should have", "would of": "would have",
                     "wich": "which", "thier": "their", "untill": "until", "dont": "don't", "cant": "can't",
                     "im": "I'm", "i": "I", "tommorow": "tomorrow", "tomorow": "tomorrow", "meating": "meeting",
                     "becuase": "because", "freind": "friend", "wierd": "weird"]
        var out = text
        for (wrong, right) in fixes {
            out = out.replacingOccurrences(of: "\\b\(wrong)\\b", with: right, options: [.regularExpression, .caseInsensitive])
        }
        if let first = out.first, first.isLowercase { out = first.uppercased() + out.dropFirst() }
        return out
    }
    #endif
}

// MARK: - Undo

/// What a tool replaced, so Undo can put it back: the host's text before the cursor must still end with
/// `replacement + trailing`.
struct TextReplacementRecord: Equatable {
    var original: String
    var replacement: String
    var trailing: String
    var source: RewriteTarget.Source

    func canUndo(contextBefore: String) -> Bool {
        contextBefore.hasSuffix(replacement + trailing)
    }
}

// MARK: - The ✨ Fix offer

/// The finished sentence the cheap check found problems in. The chip shows while it is still the last sentence before
/// the cursor; spaces or returns typed after it don't hide it (the lesson says "type a period", and many people type
/// ". ").
struct ProofreadOffer: Equatable {
    var target: RewriteTarget
    var issues: Int
    var isFixing = false

    func matches(contextBefore: String) -> Bool {
        updated(contextBefore: contextBefore) != nil
    }

    /// This offer with the spaces now typed after the sentence, or nil when the sentence isn't the last one any more.
    func updated(contextBefore: String) -> ProofreadOffer? {
        guard let ended = SentenceFinder.endedSentence(in: contextBefore), ended.text == target.text,
              contextBefore.hasSuffix(ended.text + ended.trailing) else { return nil }
        var offer = self
        offer.target.trailing = ended.trailing
        return offer
    }
}
