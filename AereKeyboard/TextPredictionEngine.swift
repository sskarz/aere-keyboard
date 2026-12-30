import Foundation
import UIKit

struct TextSuggestion: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Exact characters currently typed (displayed in quotes so user can keep literal spelling).
        case literal
        /// Active spelling correction — highlighted and automatically applied on Space / Return / Punctuation.
        case autocorrect
        /// Word completion or next-word prediction.
        case prediction
        /// Apple iOS-style undo chip shown immediately after an autocorrect so one tap restores the original word.
        case revert
        /// Smart chip (calculator, My Info, email domain, clipboard, emoji, 🔑); `text` is its label.
        case chip(ChipAction)
    }

    let id: String
    let text: String
    let kind: Kind
    /// SF Symbol shown before the label (chips only).
    let systemImage: String?

    init(text: String, kind: Kind, systemImage: String? = nil) {
        self.id = "\(kind)-\(text)"
        self.text = text
        self.kind = kind
        self.systemImage = systemImage
    }

    var isChip: Bool {
        if case .chip = kind { return true }
        return false
    }

    var displayLabel: String {
        switch kind {
        case .literal, .revert:
            return "“\(text)”"
        case .autocorrect, .prediction, .chip:
            return text
        }
    }
}

/// One automatic correction, kept so Backspace or the revert chip can undo it. For a retroactive multi-word fix
/// `originalWord`/`correctedWord` hold the whole replaced span ("tye cat" → "the cat").
struct AutocorrectRecord: Equatable {
    let originalWord: String
    let correctedWord: String
    let triggerText: String

    private var pairedTokens: [(original: Substring, corrected: Substring)]? {
        let o = originalWord.split(separator: " "), c = correctedWord.split(separator: " ")
        guard o.count > 1, o.count == c.count else { return nil }
        return Array(zip(o, c))
    }

    /// What the revert chip shows: the original word(s) the correction actually changed.
    var revertLabel: String {
        guard let pairs = pairedTokens else { return originalWord }
        let changed = pairs.filter { $0.original != $0.corrected }.map { String($0.original) }
        return changed.isEmpty ? originalWord : changed.joined(separator: " ")
    }

    /// Literal words the user rejects by reverting this record (never autocorrected again).
    var revertedLiterals: [String] {
        guard let pairs = pairedTokens else { return [originalWord] }
        let changed = pairs.filter { $0.original != $0.corrected }.map { String($0.original) }
        return changed.isEmpty ? [originalWord] : changed
    }
}

/// A fix to already-committed text: delete `deleteCount` characters before the cursor (`original`) and insert
/// `replacement` (the caller appends the commit trigger).
struct RetroactiveCorrection: Equatable {
    let deleteCount: Int
    let replacement: String
    /// What the user typed for the span (restored by Backspace / the revert chip).
    let original: String
    /// The previous word's new form, or nil when the two pieces were merged into one word ("th e" → "the").
    var previousFinal: String? = nil
    /// The word being committed, as it ends up (its own correction, possibly re-decided after the previous word
    /// changed).
    var currentFinal: String = ""
    /// How many words differ from what was on screen.
    var changedWords: Int = 1
}

/// Dedicated background worker owned strictly by a single serial queue: language-model decoding and the
/// `UITextChecker` fallback validity check (IPC-backed) never run on the main thread during fast typing.
private final class BackgroundTextCheckerWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.sanskarthapa.aere.textchecker", qos: .userInitiated)
    private let checker = UITextChecker()

    struct AnalysisResult: Sendable {
        let analysis: AutocorrectDecoder.WordAnalysis
        /// `UITextChecker` verdict for `validityTarget`, when one was requested and the word is out of vocabulary.
        let checkerValid: Bool?
    }

    /// Decodes `word` with the language model and, for out-of-vocabulary words, asks `UITextChecker` whether it is a
    /// real (rare) word.
    func analyze(
        decoder: AutocorrectDecoder,
        word: String,
        taps: [[Character: Double]]?,
        context: AutocorrectDecoder.Context,
        validityTarget: String?,
        language: String,
        realWordAlternatives: Bool,
        completion: @escaping @Sendable (AnalysisResult) -> Void
    ) {
        queue.async { [self] in
            let analysis = decoder.analyze(typed: word, taps: taps, context: context,
                                           realWordAlternatives: realWordAlternatives)
            var valid: Bool?
            if let target = validityTarget, !analysis.literalInVocabulary {
                let ns = target as NSString
                if ns.length > 0 {
                    let misspelled = checker.rangeOfMisspelledWord(
                        in: target, range: NSRange(location: 0, length: ns.length),
                        startingAt: 0, wrap: false, language: language)
                    valid = misspelled.location == NSNotFound
                }
            }
            completion(AnalysisResult(analysis: analysis, checkerValid: valid))
        }
    }

    /// Tests: blocks until every analysis already queued has finished.
    func waitUntilIdle() { queue.sync {} }
}

/// Apple-style on-device predictive text & autocorrect engine.
///
/// Primary source: the memory-mapped `LanguageModel` (60k words, bigrams, trigrams) through `AutocorrectDecoder`,
/// a noisy-channel decoder whose channel cost uses the real tap positions of the word being typed. On top of it:
/// `UILexicon` (contacts + Text Replacements), curated Apple-parity rules (contractions, brand capitalisation,
/// standalone "i"), retroactive multi-word fixes, and undo/revert tracking. `UITextChecker` is only a fallback
/// validity oracle for real words outside the 60k vocabulary.
@MainActor
final class TextPredictionEngine {
    private let checker = UITextChecker()
    private let backgroundWorker = BackgroundTextCheckerWorker()
    private let language: String
    private let languageModel: LanguageModel?
    private let decoder: AutocorrectDecoder?
    /// The language this engine types (`TypingLanguageProfile`): English runs every rule below; other languages
    /// leave out English's own (contractions, "i" → "I", brand names, lone-letter words, the neural model).
    let profile: TypingLanguageProfile
    private var english: Bool { profile.isEnglish }

    private var lexiconShortcuts: [String: String] = [:]
    private var lexiconWords: Set<String> = []

    /// Words explicitly kept or reverted during this session so we never re-autocorrect them.
    private var sessionIgnoredWords: Set<String> = []

    /// Words permanently learned (persisted in App Group) from explicit literal/revert taps.
    private var learnedWords: Set<String> = []

    /// Tracks the immediately preceding automatic correction so Backspace or tapping `↩ “word”` reverts it.
    private(set) var lastAutocorrect: AutocorrectRecord?

    /// Recent automatic corrections in this editing session so backspacing back onto a corrected word
    /// still surfaces the `↩ “original”` revert option in Slot 1 (just like iOS 17+ undo autocorrect).
    private var recentAutocorrects: [AutocorrectRecord] = []

    /// Cache to avoid recomputing suggestions for identical context.
    private var lastContextKey: String?
    private var cachedSuggestions: [TextSuggestion] = []

    /// `UITextChecker` validity verdicts (fallback for words outside the language model's vocabulary).
    private var validWordCache: [String: Bool] = [:]

    /// Decoder results per (word, context, tap geometry). Filled off-main by `computeSuggestionsAsync` so the
    /// space bar usually finds its correction precomputed; computed synchronously on a miss.
    private var analysisCache: [String: AutocorrectDecoder.WordAnalysis] = [:]

    /// Ranked completions injected for prefixes (tests / legacy UITextChecker prefetch). Empty arrays mark dead prefixes.
    private var letterPriorCompletions: [String: [String]] = [:]

    /// Per-tap spatial log-likelihoods (letter -> log P(tap | letter)) for the word being typed,
    /// aligned 1:1 with its characters. Used to rank corrections by where the user actually tapped.
    private var activeTapWord: String = ""
    private var activeTapGeometry: [[Character: Double]]?
    private var tapGeneration = 0

    /// The last few committed words (most recent last), for retroactive multi-word correction.
    private struct CommittedWord {
        let typed: String
        let inserted: String
        let taps: [[Character: Double]]?
        let locked: Bool
        /// Where the space tap right after this word landed (letter log-likelihoods plus the space bar's " "), when
        /// it was close enough to the bottom letter row to have been one of them (`noteSpaceTapAfterLastWord`).
        var spaceTap: [Character: Double]? = nil
    }
    private var committedWords: [CommittedWord] = []

    /// Correction candidates for the last committed word, as `retroactiveCorrection` will ask for them on the
    /// next space. Searched off-main right after that word is committed (see `prefetchRetroactiveCandidates`),
    /// because the trie search is the most expensive part of a space tap (~1 ms median, ~6 ms p95 on main).
    private struct RetroCandidatesKey: Equatable, @unchecked Sendable {
        let typed: String
        let taps: [[Character: Double]]?
        let context: AutocorrectDecoder.Context
        let maxCost: Double
        /// Also search two-word readings (the word was left as typed and isn't in the vocabulary).
        var splits = false
    }

    /// The earlier word's readings for the joint decision: its corrections, plus its two-word readings when asked.
    private static func retroCandidates(_ key: RetroCandidatesKey, decoder: AutocorrectDecoder) -> [AutocorrectDecoder.Candidate] {
        var out = decoder.corrections(typed: key.typed, taps: key.taps, context: key.context, maxCost: key.maxCost,
                                      limit: retroCandidateLimit)
        if key.splits {
            out += decoder.splits(typed: key.typed, taps: key.taps, context: key.context, limit: jointSplitReadings)
        }
        return out
    }
    private var retroPrefetch: (key: RetroCandidatesKey, candidates: [AutocorrectDecoder.Candidate])?
    private static let retroQueue = DispatchQueue(label: "com.sanskarthapa.aere.retroactive", qos: .userInitiated)
    private static let retroCandidateLimit = 8

    // MARK: - Curated Apple-Parity Dictionaries

    /// Unambiguous contractions & high-frequency typos that Apple always autocorrects immediately.
    static let unconditionalFixes: [String: String] = [
        // Contractions (unambiguous — not standard standalone English words)
        "im": "I'm",
        "ive": "I've",
        "i'm": "I'm",
        "i've": "I've",
        "i'll": "I'll",
        "i'd": "I'd",
        "dont": "don't",
        "cant": "can't",
        "wont": "won't",
        "didnt": "didn't",
        "doesnt": "doesn't",
        "isnt": "isn't",
        "arent": "aren't",
        "wasnt": "wasn't",
        "werent": "weren't",
        "hasnt": "hasn't",
        "havent": "haven't",
        "hadnt": "hadn't",
        "wouldnt": "wouldn't",
        "couldnt": "couldn't",
        "shouldnt": "shouldn't",
        "mustnt": "mustn't",
        "mightnt": "mightn't",
        "neednt": "needn't",
        "aint": "ain't",
        "youre": "you're",
        "youve": "you've",
        "youll": "you'll",
        "youd": "you'd",
        "theyre": "they're",
        "theyve": "they've",
        "theyll": "they'll",
        "theyd": "they'd",
        "weve": "we've",
        "thats": "that's",
        "whats": "what's",
        "heres": "here's",
        "theres": "there's",
        "whos": "who's",
        "wheres": "where's",
        "whens": "when's",
        "hows": "how's",
        "whys": "why's",
        "hes": "he's",
        "shes": "she's",
        "itll": "it'll",
        "itd": "it'd",
        "yall": "y'all",
        "oclock": "o'clock",
        "maam": "ma'am",
        "couldve": "could've",
        "wouldve": "would've",
        "shouldve": "should've",
        "mightve": "might've",
        "mustve": "must've",

        // Classic Apple missed-space splits
        "inthe": "in the",
        "ofthe": "of the",
        "tothe": "to the",
        "onthe": "on the",
        "atthe": "at the",
        "forthe": "for the",
        "andthe": "and the",
        "thankyou": "thank you",
        "alot": "a lot",
        "ofcourse": "of course",
        "noone": "no one",
        "rightnow": "right now",
        "goodmorning": "good morning",

        // High-frequency everyday typos
        "teh": "the",
        "adn": "and",
        "yuo": "you",
        "helo": "hello",
        "wrold": "world",
        "jsut": "just",
        "waht": "what",
        "taht": "that",
        "wiht": "with",
        "htis": "this",
        "thnak": "thank",
        "thnaks": "thanks",
        "recieve": "receive",
        "definately": "definitely",
        "definitly": "definitely",
        "seperate": "separate",
        "occured": "occurred",
        "untill": "until",
        "becuase": "because",
        "becasue": "because",
        "beacuse": "because",
        "thier": "their",
        "freind": "friend",
        "tommorow": "tomorrow",
        "tomorow": "tomorrow",
        "wierd": "weird",
        "accomodate": "accommodate",
        "restaraunt": "restaurant",
        "probly": "probably",
        "prolly": "probably",
        "peopel": "people",
        "knwo": "know",
        "realy": "really",
        "absoultely": "absolutely",
        "beleive": "believe",
        "calender": "calendar",
        "collegue": "colleague",
        "comming": "coming",
        "enviroment": "environment",
        "existance": "existence",
        "goverment": "government",
        "grammer": "grammar",
        "immediatly": "immediately",
        "independant": "independent",
        "knowlege": "knowledge",
        "maintainance": "maintenance",
        "neccessary": "necessary",
        "noticable": "noticeable",
        "occurence": "occurrence",
        "priviledge": "privilege",
        "recomend": "recommend",
        "refered": "referred",
        "rythm": "rhythm",
        "succesful": "successful",
        "suprise": "surprise",
        "truely": "truly"
    ]

    /// Proper-noun & Apple-brand capitalizations that Apple's iOS keyboard fixes automatically.
    private static let properCapitalizations: [String: String] = [
        "iphone": "iPhone",
        "ipad": "iPad",
        "ios": "iOS",
        "macos": "macOS",
        "ipados": "iPadOS",
        "watchos": "watchOS",
        "tvos": "tvOS",
        "visionos": "visionOS",
        "airpods": "AirPods",
        "imessage": "iMessage",
        "facetime": "FaceTime",
        "icloud": "iCloud",
        "airdrop": "AirDrop",
        "carplay": "CarPlay",
        "macbook": "MacBook",
        "imac": "iMac",
        "xcode": "Xcode",
        "github": "GitHub",
        "instagram": "Instagram",
        "openai": "OpenAI",
        "whatsapp": "WhatsApp",
        "facebook": "Facebook",
        "youtube": "YouTube",
        "linkedin": "LinkedIn",
        "monday": "Monday",
        "tuesday": "Tuesday",
        "wednesday": "Wednesday",
        "thursday": "Thursday",
        "friday": "Friday",
        "saturday": "Saturday",
        "sunday": "Sunday",
        "january": "January",
        "february": "February",
        "april": "April",
        "august": "August",
        "september": "September",
        "october": "October",
        "november": "November",
        "december": "December"
    ]

    /// Brand names the language model doesn't hold as words, so a slip in one ("githbu") has no reading to decode to.
    /// Every adjacent-letter swap of the name maps to the proper form (Hex's autocorrect benchmark has "githbu" and
    /// "opneai"; Hex fixes both, we didn't). The table holds only the names' own swaps; that none is a real word is
    /// pinned by `BrandTypoTests.testNoBrandTypoIsARealWord`, and `isLexiconWord` guards the user's own words.
    static let brandTypoFixes: [String: String] = {
        var map: [String: String] = [:]
        for (name, proper) in [("github", "GitHub"), ("openai", "OpenAI"), ("youtube", "YouTube"), ("linkedin", "LinkedIn"),
                               ("whatsapp", "WhatsApp"), ("facebook", "Facebook"), ("instagram", "Instagram")] {
            let letters = Array(name)
            for i in 0..<(letters.count - 1) where letters[i] != letters[i + 1] {
                var swapped = letters
                swapped.swapAt(i, i + 1)
                map[String(swapped)] = proper
            }
        }
        return map
    }()

    /// Valid words that are often meant as contractions — offer the contraction as a non-forced prediction pill.
    private static let softContractionAlternatives: [String: String] = [
        "were": "we're",
        "well": "we'll",
        "hell": "he'll",
        "shell": "she'll",
        "wed": "we'd",
        "its": "it's",
        "wont": "won't"
    ]

    /// Previous words where `"ill"` means sick rather than `"I'll"`.
    private static let literalIllPredecessors: Set<String> = [
        "feel", "feeling", "felt", "very", "so", "too", "mentally", "physically",
        "terminally", "seriously", "gravely", "critically", "chronically",
        "becoming", "became", "become", "grew", "fell", "fall", "falling",
        "look", "looking", "looks", "seem", "seems", "seemed",
        "am", "is", "was", "are", "were", "be", "been", "being", "an", "the"
    ]

    /// Previous words where `"id"` means identification rather than `"I'd"`.
    private static let literalIdPredecessors: Set<String> = [
        "my", "your", "his", "her", "our", "their", "the", "an", "a",
        "photo", "face", "touch", "apple", "user", "student", "caller", "tax",
        "order", "track", "tracking", "device", "account", "member", "badge",
        "valid", "fake", "state", "gov", "government", "national", "employee",
        "patient", "unique", "new", "old", "no", "with", "without", "for", "by"
    ]

    /// Previous words where `"lets"` is the verb "allows" rather than `"let's"`.
    private static let literalLetsPredecessors: Set<String> = [
        "he", "she", "it", "that", "this", "who", "which", "never", "always",
        "just", "often", "rarely", "sometimes", "usually", "barely", "hardly"
    ]

    /// High-frequency everyday English words used as a clean frequency prior when ranking QWERTY candidates.
    private static let commonWords: Set<String> = [
        "the", "be", "to", "of", "and", "a", "in", "that", "have", "i",
        "it", "for", "not", "on", "with", "he", "as", "you", "do", "at",
        "this", "but", "his", "by", "from", "they", "we", "say", "her", "she",
        "or", "an", "will", "my", "one", "all", "would", "there", "their", "what",
        "so", "up", "out", "if", "about", "who", "get", "which", "go", "me",
        "when", "make", "can", "like", "time", "no", "just", "him", "know", "take",
        "people", "into", "year", "your", "good", "some", "could", "them", "see", "other",
        "than", "then", "now", "look", "only", "come", "its", "over", "think", "also",
        "back", "after", "use", "two", "how", "our", "work", "first", "well", "way",
        "even", "new", "want", "because", "any", "these", "give", "day", "most", "us",
        "is", "are", "was", "were", "been", "being", "has", "had", "does", "did",
        "hello", "hey", "hi", "thanks", "thank", "please", "sorry", "yes", "yeah", "okay",
        "great", "really", "going", "right", "where", "here", "thing", "things", "still", "should",
        "need", "feel", "never", "always", "something", "everything", "nothing", "someone", "everyone", "anyone",
        "tomorrow", "today", "tonight", "yesterday", "morning", "afternoon", "evening", "night", "week", "month",
        "friend", "friends", "family", "phone", "message", "email", "working", "meeting", "dinner", "lunch",
        "breakfast", "coffee", "home", "house", "school", "office", "place", "world", "life", "love",
        "happy", "awesome", "amazing", "wonderful", "beautiful", "terrible", "definitely", "probably", "actually", "literally",
        "basically", "seriously", "obviously", "especially", "usually", "finally", "quickly", "slowly", "maybe", "pretty",
        "little", "better", "best", "worse", "worst", "much", "many", "more", "very", "down",
        "before", "again", "around", "through", "between", "under", "every", "might", "must", "while",
        "since", "until", "without", "though", "although", "however", "already", "almost", "enough", "together",
        "remember", "understand", "different", "important", "possible", "available", "believe", "receive", "separate", "weird",
        "piece", "quiet", "quite", "sure", "cool", "nice", "fine", "true", "false", "wrong",
        "long", "short", "high", "small", "large", "next", "last", "same", "able", "help",
        "keep", "let", "begin", "seem", "talk", "turn", "start", "show", "hear", "play",
        "run", "move", "live", "hold", "bring", "happen", "write", "provide", "sit", "stand",
        "lose", "pay", "meet", "include", "continue", "set", "learn", "change", "lead", "watch",
        "follow", "stop", "create", "speak", "read", "allow", "add", "spend", "grow", "open",
        "walk", "win", "offer", "love", "consider", "appear", "buy", "wait", "serve", "die",
        "send", "expect", "build", "stay", "fall", "cut", "reach", "kill", "remain", "check",
        "call", "try", "ask", "tell", "find", "put", "mean", "leave", "done", "doing",
        "made", "making", "getting", "coming", "looking", "thinking", "trying", "saying", "having", "taking",
        "using", "finding", "giving", "telling", "asking", "calling", "waiting", "sending", "reading", "writing",
        "keyboard", "typing", "autocorrect", "dictation", "testing", "test", "app", "apple", "screen", "button",
        "minutes", "minute", "hours", "hour", "seconds", "second", "days", "weeks", "months", "years",
        "soon", "later", "early", "late", "ready", "busy", "free", "done", "left", "both",
        "each", "few", "such", "own", "why", "who", "whose", "whom", "myself", "yourself",
        "himself", "herself", "itself", "ourselves", "themselves", "another", "others", "either", "neither", "whether"
    ]

    private static let sentenceStarters: [String] = ["I", "The", "Hey"]

    /// Precomputed next-letter sets for prefixes of common English words (up to 6 chars)
    /// plus high-frequency English bigrams for O(1) dynamic hit-target biasing on border taps.
    private static let prefixNextLetters: [String: Set<Character>] = {
        var map: [String: Set<Character>] = [:]
        for word in commonWords {
            let chars = Array(word)
            guard chars.count >= 2 else { continue }
            var prefix = ""
            for i in 0..<min(chars.count - 1, 6) {
                prefix.append(chars[i])
                map[prefix, default: []].insert(chars[i + 1])
            }
        }
        return map
    }()

    private static let commonEnglishBigrams: [Character: Set<Character>] = [
        "a": ["n", "t", "r", "l", "s", "i", "c", "d", "m", "p", "v"],
        "b": ["e", "o", "a", "u", "r", "l", "i", "y"],
        "c": ["o", "h", "a", "e", "k", "t", "i", "r", "l", "u"],
        "d": ["e", "i", "o", "a", "r", "s", "u", "y"],
        "e": ["r", "n", "s", "d", "a", "t", "l", "v", "c", "i", "m", "x"],
        "f": ["o", "i", "r", "e", "a", "u", "l", "t"],
        "g": ["e", "o", "h", "i", "r", "a", "n", "u", "l"],
        "h": ["e", "a", "i", "o", "t", "u", "y"],
        "i": ["n", "s", "t", "o", "c", "l", "r", "e", "f", "g", "d", "m", "v"],
        "j": ["u", "o", "a", "e"],
        "k": ["e", "i", "n", "s", "a", "o", "y"],
        "l": ["e", "i", "l", "o", "a", "y", "d", "s", "u", "t"],
        "m": ["e", "a", "o", "i", "p", "u", "y", "b"],
        "n": ["d", "t", "g", "e", "o", "i", "a", "s", "c", "k", "y"],
        "o": ["n", "r", "u", "f", "t", "o", "m", "w", "s", "l", "d", "p", "v"],
        "p": ["e", "r", "o", "a", "l", "i", "p", "h", "t", "u"],
        "q": ["u"],
        "r": ["e", "i", "o", "a", "t", "s", "d", "y", "n", "k", "u", "m"],
        "s": ["t", "e", "i", "o", "h", "a", "u", "p", "c", "s", "w", "m", "l"],
        "t": ["h", "e", "i", "o", "r", "a", "s", "t", "u", "y", "w"],
        "u": ["r", "s", "t", "n", "l", "p", "c", "e", "i", "m", "g"],
        "v": ["e", "i", "a", "o"],
        "w": ["h", "a", "i", "o", "e", "r", "n"],
        "x": ["t", "p", "c", "i", "e"],
        "y": ["o", "e", "s", "i", "a"],
        "z": ["e", "a", "i", "o"]
    ]

    /// O(1) lookup of statistically likely next lowercase letters for subtle hit-target biasing on key seams.
    static func likelyNextLetters(forPrefix prefix: String) -> Set<Character> {
        let lower = prefix.lowercased()
        guard !lower.isEmpty else { return [] }
        if lower.count <= 6, let exact = prefixNextLetters[lower], !exact.isEmpty {
            return exact
        }
        if let last = lower.last {
            return commonEnglishBigrams[last] ?? []
        }
        return []
    }

    init(languageModel: LanguageModel? = LanguageModel.shared, profile: TypingLanguageProfile = .english) {
        self.profile = profile
        let preferred = Locale.preferredLanguages.first ?? "en_US"
        let available = UITextChecker.availableLanguages
        if !profile.isEnglish, let checker = profile.checkerLanguage(available: available) {
            self.language = checker
        } else if available.contains(preferred) {
            self.language = preferred
        } else if let prefix = preferred.split(separator: "-").first,
                  let match = available.first(where: { $0.hasPrefix(String(prefix)) }) {
            self.language = match
        } else {
            self.language = available.first ?? "en_US"
        }
        self.languageModel = languageModel
        self.decoder = languageModel.map {
            AutocorrectDecoder(lm: $0, completionLimit: profile.hasFreeSpelling ? TextPredictionEngine.freeSpellingCandidates : 6)
        }
        reloadLearnedWords()
    }

    /// True when the bundled language model loaded (it always should; without it only the curated rules run).
    var hasLanguageModel: Bool { languageModel != nil }

    // MARK: - Next-Letter Prior (Probabilistic Key Resolution)

    /// Probability distribution over the next lowercase letter after `prefix`, from the language model's trie
    /// (each branch weighted by its most frequent word), blended with learned / lexicon words and injected
    /// completions. Returns `[:]` when there is no useful signal (the grid then uses plain geometry).
    /// The next-letter prior reads through apostrophes the user leaves out ("im" → "i'm"). A var for the dev-set tests.
    nonisolated(unsafe) static var apostropheSkippingPrior = true

    /// Trie nodes the typed letters `key` reach: the plain path, plus paths through one apostrophe the user skipped
    /// ("dont" → "don't", "im" → "i'm"). A key that has its own apostrophe takes only the plain path.
    static func trieNodes(_ lm: LanguageModel, typedWithoutApostrophe key: [UInt8]) -> [Int] {
        var out: [Int] = []
        func walk(_ node: LanguageModel.Node, _ i: Int, _ skipped: Bool) {
            if i == key.count {
                out.append(Int(node.index))
                return
            }
            if let next = lm.child(of: node, byte: key[i]) { walk(next, i + 1, skipped) }
            if !skipped, i > 0, key[i] != 0x27, let apostrophe = lm.child(of: node, byte: 0x27),
               let next = lm.child(of: apostrophe, byte: key[i]) {
                walk(next, i + 1, true)
            }
        }
        walk(LanguageModel.root, 0, key.contains(0x27))
        return out
    }

    /// Share of the next-letter prior that comes from the previous word (or the sentence start), for the first
    /// `contextLetterPriorMaxPrefix` letters of a word: after "<s> I" the next letter is "m" ("I'm") far more often
    /// than the context-free trie says ("in"). 0 turns it off. docs/research/short-word-correction.md.
    nonisolated(unsafe) static var contextLetterPriorWeight = 0.5
    nonisolated(unsafe) static var contextLetterPriorMaxPrefix = 2

    /// Next-letter weights from the bigram successors of the word before `prefix` (the sentence start's when there
    /// is none) among the words starting with `prefix`, normalised; an apostrophe right after the prefix is read
    /// through ("i'm" counts for "m"). `nil` without a usable context or attested successor.
    private func contextLetterWeights(_ lower: String, key: [UInt8], contextBefore: String, typed: String) -> [Character: Double]? {
        guard let lm = languageModel else { return nil }
        let ctx = decodeContext(before: contextBefore, activeWord: typed)
        let prevID: Int?
        if let prev = ctx.prev1 {
            guard let id = lm.wordID(prev) else { return nil }
            prevID = id
        } else {
            guard ctx.startsSentence else { return nil }
            prevID = nil
        }
        let n = key.count
        var weights: [Character: Double] = [:]
        var total = 0.0
        for succ in lm.bigramSuccessors(prevID: prevID, in: lm.idRange(prefix: key)) {
            guard !lm.isOffensive(id: succ.id) else { continue }
            let byte: UInt8? = lm.withKeyBytes(of: succ.id) { b in
                guard b.count > n else { return nil }
                if b[n] == 0x27 { return b.count > n + 1 ? b[n + 1] : nil }
                return b[n]
            }
            guard let byte, byte >= 0x61, byte <= 0x7A else { continue }
            let w = exp(Double(succ.logProbability))
            weights[Character(UnicodeScalar(byte)), default: 0] += w
            total += w
        }
        guard total > 0 else { return nil }
        return weights.mapValues { $0 / total }
    }

    func nextLetterPrior(forPrefix prefix: String, contextBefore: String? = nil) -> [Character: Double] {
        let lower = prefix.lowercased()
        guard !lower.isEmpty, lower.count <= 24, lower.allSatisfy({ $0.isLetter }) else { return [:] }
        let n = lower.count

        var lmWeights: [Character: Double] = [:]
        if let lm = languageModel, let key = lm.lookupKey(for: lower) {
            let scale = Double(lm.logScale)
            func addChildren(of nodeIndex: Int, skipping: Bool) {
                for child in lm.trieChildren(of: nodeIndex) {
                    let q = lm.trieBestQ(child)
                    let byte = lm.trieByte(child)
                    guard q < 255 else { continue }
                    if byte == 0x27 {
                        // Apostrophes are left to autocorrect ("im" for "I'm", "dont"): the letter after one is a
                        // next letter too, or "i" + a tap between m and n always types "in".
                        if skipping { addChildren(of: child, skipping: false) }
                        continue
                    }
                    if byte >= 0xC2, byte <= 0xDF, lm.keysAreUnicode {
                        // An accented letter (two UTF-8 bytes) is a next letter as its plain letter (ñ → n).
                        for grandchild in lm.trieChildren(of: child) {
                            let gq = lm.trieBestQ(grandchild)
                            guard gq < 255, let letter = FoldedText.trieLetter(lead: byte, cont: lm.trieByte(grandchild))
                            else { continue }
                            lmWeights[Character(UnicodeScalar(letter)), default: 0] += exp(-Double(gq) / scale)
                        }
                        continue
                    }
                    guard byte >= 0x61, byte <= 0x7A else { continue }
                    lmWeights[Character(UnicodeScalar(byte)), default: 0] += exp(-Double(q) / scale)
                }
            }
            for nodeIndex in Self.apostropheSkippingPrior ? Self.trieNodes(lm, typedWithoutApostrophe: key)
                    : lm.node(forPrefix: key).map({ [Int($0.index)] }) ?? [] {
                addChildren(of: nodeIndex, skipping: Self.apostropheSkippingPrior && !key.contains(0x27))
            }
        }

        var extra: [Character: Double] = [:]
        func add(_ word: String, _ weight: Double) {
            guard word.count > n, word.hasPrefix(lower) else { return }
            let ch = word[word.index(word.startIndex, offsetBy: n)]
            guard ch.isLetter, ch.isASCII else { return }
            extra[ch, default: 0] += weight
        }
        if let ranked = letterPriorCompletions[lower] {
            for (rank, word) in ranked.enumerated() {
                add(word.lowercased(), 1.0 / Double(rank + 2))
            }
        }
        for word in learnedWords { add(word, 0.45) }
        for word in lexiconWords { add(word, 0.30) }
        if languageModel == nil && english {
            for word in Self.commonWords { add(word, 0.45) }
        }

        var weights: [Character: Double] = [:]
        let lmTotal = lmWeights.values.reduce(0, +)
        let extraTotal = extra.values.reduce(0, +)
        if lmTotal > 0 {
            let lmShare = extraTotal > 0 ? 0.85 : 1.0
            for (ch, w) in lmWeights { weights[ch, default: 0] += lmShare * w / lmTotal }
        }
        if extraTotal > 0 {
            let share = lmTotal > 0 ? 0.15 : 1.0
            for (ch, w) in extra { weights[ch, default: 0] += share * w / extraTotal }
        }

        // A prefix no dictionary word starts with (e.g. "rhisbfe" after an earlier mis-hit) carries no
        // next-letter signal: a bigram guess there would override perfectly good taps, so report none.
        if weights.isEmpty, isKnownDeadPrefix(lower) {
            return [:]
        }
        if weights.isEmpty, english, let last = lower.last, let set = Self.commonEnglishBigrams[last] {
            for ch in set { weights[ch] = 1.0 / Double(set.count) }
        }
        if Self.contextLetterPriorWeight > 0, n <= Self.contextLetterPriorMaxPrefix, !weights.isEmpty,
           let contextBefore, let key = languageModel?.lookupKey(for: lower),
           let ctxWeights = contextLetterWeights(lower, key: key, contextBefore: contextBefore, typed: prefix) {
            let total = weights.values.reduce(0, +)
            let w = Self.contextLetterPriorWeight
            var mixed: [Character: Double] = [:]
            for (ch, v) in weights { mixed[ch, default: 0] += (1 - w) * v / total }
            for (ch, v) in ctxWeights { mixed[ch, default: 0] += w * v }
            return mixed
        }
        return weights
    }

    /// Probability that the word being typed ends after `prefix` (the next key is space). Used by the grid
    /// to decide whether a tap on the lower part of a bottom-row letter, or in the gap above the space bar, was a
    /// thumb undershooting space. `contextBefore` (the text before the cursor) lets the previous word weigh in:
    /// "of th|e" usually ends, "i am th|e" less so.
    ///
    /// After AOSP LatinIME (Apache-2.0), which never lets a word end probability fall to nothing: a typo'd word is
    /// still very often finished, so a misspelled live prefix gets a length floor instead of a flat 0.03.
    /// `misspelledEnd`, when given, replaces the floors for a prefix that isn't a word: a "." on a broken word is not
    /// repaired the way a space is, so the "." key's edge rule passes `periodEndMisspelled`.
    func wordEndProbability(forPrefix prefix: String, contextBefore: String? = nil, misspelledEnd: Double? = nil) -> Double {
        let lower = prefix.lowercased()
        guard !lower.isEmpty, lower.count <= 24, lower.allSatisfy({ $0.isLetter }) else { return 0 }
        if lower.count == 1 {
            return (lower == "a" || lower == "i") ? 0.5 : 0.03
        }
        if isKnownWordWithoutIPC(lower) {
            // How likely the word ends here vs continues: its own frequency against the best word down each
            // continuing branch ("the" usually ends; "la" almost never: last, late, land…).
            if let lm = languageModel, let key = lm.lookupKey(for: lower), let node = lm.node(forPrefix: key),
               let own = lm.logFrequency(lower) {
                let scale = Double(lm.logScale)
                var continuation = 0.0
                for child in lm.trieChildren(of: Int(node.index)) {
                    let q = lm.trieBestQ(child)
                    guard q < 255 else { continue }
                    continuation += exp(-Double(q) / scale)
                }
                let ownP = exp(Double(own))
                var p = ownP / (ownP + continuation)
                if Self.wordEndContextWeight > 0, let contextBefore,
                   let ctxP = contextWordEnd(lower, key: key, lm: lm, contextBefore: contextBefore,
                                             unigramContinuation: continuation) {
                    p = (1 - Self.wordEndContextWeight) * p + Self.wordEndContextWeight * ctxP
                }
                return min(0.85, max(0.05, p))
            }
            return 0.5
        }
        // A word that is already broken is better ended (autocorrect repairs it at the space) than extended; a
        // misspelled word that is still a live prefix is often finished too.
        if let misspelledEnd { return misspelledEnd }
        let floor = lower.count == 2 ? Self.wordEndFloorTwoLetters : Self.wordEndFloorMisspelled
        return max(floor, isKnownDeadPrefix(lower) ? 0.25 : 0.03)
    }

    /// Word-end probability the "." key's top-edge rule uses for a typed prefix that isn't a word. Wave 2's live
    /// benchmark caught n/m taps mid-word read as "." ("se.d", "mvi.g") at the misspelled floors (0.15–0.25), which
    /// suit space (repaired at the boundary) but not a period. Negative = use the space floors.
    nonisolated(unsafe) static var periodEndMisspelled = 0.02

    /// Word-end floors for typed prefixes that aren't words (two letters; three or more).
    nonisolated(unsafe) static var wordEndFloorTwoLetters = 0.05
    nonisolated(unsafe) static var wordEndFloorMisspelled = 0.15
    /// Share of the word-end probability that comes from the previous word (0 = unigram only).
    nonisolated(unsafe) static var wordEndContextWeight = 0.7

    /// P(word ends | previous word): the word's own probability after the previous word against every attested
    /// continuation after it, plus the unattested continuations at the model's backoff weight.
    private func contextWordEnd(_ lower: String, key: [UInt8], lm: LanguageModel, contextBefore: String,
                                unigramContinuation: Double) -> Double? {
        let ctx = decodeContext(before: contextBefore, activeWord: lower)
        guard let decoder, let prev = ctx.prev1, let prevID = lm.wordID(prev), let id = lm.wordID(key: key) else { return nil }
        let own = exp(decoder.contextLogProb(id: id, context: ctx))
        // Unattested continuations back off to the unigram at the previous word's own stored backoff weight.
        let bow1 = lm.rows(for: LanguageModel.NGramContext(h1: Int32(prevID))).bow1
        var continuation = unigramContinuation * exp(Double(bow1))
        for succ in lm.bigramSuccessors(prevID: prevID, in: lm.idRange(prefix: key)) where succ.id != id {
            continuation += exp(Double(succ.logProbability))
        }
        return own / (own + continuation)
    }

    /// True once no vocabulary, everyday, learned or lexicon word starts with `lower` (or an injected empty
    /// completion list marks one of its leading prefixes as dead).
    func isKnownDeadPrefix(_ lower: String) -> Bool {
        var dead = false
        if let lm = languageModel, lower.count >= 2 {
            if let key = lm.lookupKey(for: lower) {
                dead = lm.node(forPrefix: key) == nil
            }
        }
        if !dead {
            var candidate = lower
            while candidate.count >= 2 {
                if let ranked = letterPriorCompletions[candidate], ranked.isEmpty {
                    dead = true
                    break
                }
                candidate.removeLast()
            }
        }
        guard dead else { return false }
        let startsKnownWord = (english && Self.commonWords.contains { $0.hasPrefix(lower) }) ||
            learnedWords.contains { $0.hasPrefix(lower) } ||
            lexiconWords.contains { $0.hasPrefix(lower) }
        return !startsKnownWord
    }

    /// Stores ranked completions for `prefix` (an empty list marks a dead prefix). Used by tests.
    func cacheLetterPriorCompletions(_ ranked: [String], forPrefix prefix: String) {
        if letterPriorCompletions.count >= 256 {
            letterPriorCompletions.removeAll(keepingCapacity: true)
        }
        letterPriorCompletions[prefix.lowercased()] = ranked
    }

    /// The language model answers next-letter queries synchronously in microseconds, so nothing needs prefetching.
    /// Kept for API compatibility with the grid / view model.
    func prefetchNextLetterPrior(forPrefix prefix: String) {}

    /// Sets the per-tap geometry for the word being typed (`nil` when unknown / misaligned).
    func setActiveTapGeometry(word rawWord: String, taps rawTaps: [[Character: Double]]?) {
        let word = rawWord
        var taps = rawTaps
        if profile.usesUnicodeKeys {
            // The decoder reads the typed word's plain letters one for one: a tap on the ñ or ü key counts for n / u.
            taps = rawTaps?.map(FoldedText.foldTaps)
        }
        let newTaps = (taps?.count == word.count && !(taps?.isEmpty ?? true)) ? taps : nil
        if activeTapWord == word && (activeTapGeometry == nil) == (newTaps == nil) && activeTapGeometry?.count == newTaps?.count {
            return
        }
        activeTapWord = word
        activeTapGeometry = newTaps
        tapGeneration &+= 1
        invalidateCache()
    }

    private func tapGeometry(for lowerWord: String) -> [[Character: Double]]? {
        guard let taps = activeTapGeometry, activeTapWord.lowercased() == lowerWord, taps.count == lowerWord.count else {
            return nil
        }
        return taps
    }

    func reloadLearnedWords() {
        learnedWords = Set(profile.learnedWords.map { $0.lowercased() })
        invalidateCache()
    }

    func updateLexicon(_ entries: [(input: String, text: String)]) {
        var shortcuts: [String: String] = [:]
        var words: Set<String> = []
        for entry in entries {
            let input = entry.input.trimmingCharacters(in: .whitespacesAndNewlines)
            let output = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !input.isEmpty, !output.isEmpty else { continue }
            if input.lowercased() != output.lowercased() {
                shortcuts[input.lowercased()] = output
            }
            words.insert(output.lowercased())
        }
        self.lexiconShortcuts = shortcuts
        self.lexiconBaseWords = words // words: My Words join the lexicon (see setVocabularyWords)
        self.lexiconWords = words.union(vocabularyWords)
        invalidateCache()
    }

    // MARK: - words (My Words and learned dictation fixes count as known words, so autocorrect leaves them alone)

    /// The `UILexicon` words alone, and the user's vocabulary words (lower-cased), kept apart so either can change.
    private var lexiconBaseWords: Set<String> = []
    private var vocabularyWords: Set<String> = []

    func setVocabularyWords(_ words: Set<String>) {
        guard words != vocabularyWords else { return }
        vocabularyWords = words
        lexiconWords = lexiconBaseWords.union(words)
        invalidateCache()
    }

    // MARK: - Swiped names

    /// The last names swiped that no dictionary has (lower case): the next key, a later word or the bar never corrects them. Not
    /// learned: they aren't stored, and aren't offered as completions.
    private var swipedNames: [String] = []
    private static let maxSwipedNames = 32

    /// `word` was swiped, and the keyboard only knows it from the names beside its dictionary.
    func noteSwipedName(_ word: String) {
        // As `currentWord` will read it back: "Anne-Marie" ends in Marie, and French "D'Angelo" in Angelo.
        for part in word.split(separator: "-") {
            let key = wordKey(currentWord(before: String(part)))
            swipedNames.removeAll { $0 == key }
            swipedNames.append(key)
        }
        swipedNames.removeFirst(max(0, swipedNames.count - Self.maxSwipedNames))
        invalidateCache()
    }

    private func isLexiconOrSwiped(_ lower: String) -> Bool { lexiconWords.contains(lower) || swipedNames.contains(lower) }

    /// Words the user taught the keyboard, lower case.
    var learnedWordSet: Set<String> { learnedWords }

    func invalidateCache() {
        lastContextKey = nil
        if profile.hasFreeSpelling { sentenceStartCache = nil } // it holds the user's own spellings
    }

    /// Privacy mode (password / code / card field): nothing typed is remembered, learned or analysed.
    var isPrivate = false {
        didSet {
            guard isPrivate != oldValue else { return }
            if isPrivate {
                clearCommittedWords()
                clearAllAutocorrectHistory()
                swipedNames = []
                activeTapWord = ""
                activeTapGeometry = nil
            }
            invalidateCache()
        }
    }

    /// Incognito (the keyboard's ••• switch, `AppGroupConfig.isIncognitoActive`), or a field that never said what it is
    /// (`FieldTraits.isBlank`): suggestions and autocorrect work, but nothing typed is learned (dictionary words, personal
    /// fixes, word pairs).
    var learnsNothing = false {
        didSet { if learnsNothing != oldValue { swipedNames = [] } }
    }

    /// Memory warning: drop everything that can be recomputed.
    func releaseCaches() {
        validWordCache.removeAll()
        analysisCache.removeAll()
        letterPriorCompletions.removeAll()
        cachedSuggestions = []
        invalidateCache()
        retroPrefetch = nil
        mergePrefetch = nil
        neuralTokenCache = nil
        NeuralPredictor.shared.unload(backOff: true) // else a pass asked for before this has run loads it again
    }

    func clearLastAutocorrect() {
        if lastAutocorrect != nil {
            lastAutocorrect = nil
            invalidateCache()
        }
    }

    func consumeRevertRecord(_ record: AutocorrectRecord) {
        if lastAutocorrect == record {
            lastAutocorrect = nil
        }
        recentAutocorrects.removeAll { $0 == record }
        invalidateCache()
    }

    func clearAllAutocorrectHistory() {
        lastAutocorrect = nil
        recentAutocorrects.removeAll()
        invalidateCache()
    }

    /// Records an automatic correction. A multi-word fix ("tye cat" → "the cat") keeps one record for the whole
    /// span (Backspace right after it restores everything) plus one per changed word, so the revert chip comes back
    /// on each fixed word when the cursor returns to it.
    func recordAutocorrect(original: String, corrected: String, triggerText: String) {
        let record = AutocorrectRecord(originalWord: original, correctedWord: corrected, triggerText: triggerText)
        lastAutocorrect = record
        var entries = [record]
        let o = original.split(separator: " "), c = corrected.split(separator: " ")
        if o.count > 1, o.count == c.count {
            for (i, (from, to)) in zip(o, c).enumerated() where from != to {
                // Words before the last were followed by a space; the last by the trigger.
                entries.append(AutocorrectRecord(originalWord: String(from), correctedWord: String(to),
                                                 triggerText: i == o.count - 1 ? triggerText : " "))
            }
        }
        for entry in entries {
            recentAutocorrects.removeAll { $0.correctedWord == entry.correctedWord }
            recentAutocorrects.append(entry)
        }
        if recentAutocorrects.count > Self.recentAutocorrectLimit {
            recentAutocorrects.removeFirst(recentAutocorrects.count - Self.recentAutocorrectLimit)
        }
        invalidateCache()
    }

    private static let recentAutocorrectLimit = 12

    /// Ignores a literal spelling for the current session (e.g. immediately after Backspace revert).
    func ignoreLiteralWord(_ word: String) {
        sessionIgnoredWords.insert(word.lowercased())
        invalidateCache()
    }

    #if DEBUG
    func isIgnoredForTesting(_ word: String) -> Bool { sessionIgnoredWords.contains(word.lowercased()) }
    #endif

    /// Permanently learns a word (when user explicitly taps `“word”` literal or `↩ “word”` revert chip),
    /// matching Apple's personal keyboard dictionary — except standalone `"i"`, which is only session-ignored.
    /// What this user's typing teaches (rejections, personal fixes, word pairs). Tests inject their own.
    var personal: PersonalLanguage = .shared

    /// The user kept `word` over a correction (revert / tapping the quoted literal): ignored for this session
    /// right away, learned as a real word only the second time (one accidental tap mustn't make a typo stick).
    func learnAndIgnoreWord(_ word: String) {
        guard !isPrivate else { return }
        if learnsNothing { sessionIgnoredWords.insert(word.lowercased()); invalidateCache(); return }
        let lower = word.lowercased()
        sessionIgnoredWords.insert(lower)
        personal.removeFix(for: lower)
        if lower != "i" && lower.count >= 2 && !lower.contains(" ") && personal.noteRejection(of: lower) {
            learnedWords.insert(lower)
            profile.addLearnedWord(lower)
            UITextChecker.learnWord(word)
            validWordCache[word] = true
            validWordCache[lower] = true
        }
        invalidateCache()
    }

    /// Adds `word` to the dictionary right away (touch and hold a suggestion): it is never autocorrected again
    /// and is offered as a completion. Returns false for things that aren't words.
    @discardableResult
    func learnWordNow(_ word: String) -> Bool {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        guard !isPrivate, !learnsNothing, lower.count >= 2, !lower.contains(" "),
              lower.contains(where: \.isLetter) else { return false }
        sessionIgnoredWords.insert(lower)
        personal.removeFix(for: lower)
        learnedWords.insert(lower)
        profile.addLearnedWord(lower)
        UITextChecker.learnWord(trimmed)
        validWordCache[trimmed] = true
        validWordCache[lower] = true
        invalidateCache()
        return true
    }

    /// Undoes `learnWordNow`.
    func forgetWord(_ word: String) {
        let lower = word.lowercased()
        learnedWords.remove(lower)
        sessionIgnoredWords.remove(lower)
        profile.removeLearnedWord(lower)
        UITextChecker.unlearnWord(word)
        validWordCache[word] = nil
        validWordCache[lower] = nil
        invalidateCache()
    }

    /// Whether `word` is already one of the user's own words.
    func isLearnedWord(_ word: String) -> Bool { learnedWords.contains(word.lowercased()) }

    /// Finds a matching autocorrect record for a tap on the `.revert` chip, given current context before cursor.
    func matchingRevertRecord(forContextBeforeInput context: String?) -> (record: AutocorrectRecord, includesTrigger: Bool)? {
        guard let context, !context.isEmpty else { return nil }

        // 1. Immediately after autocorrect (e.g. "hello " or "hello.")
        if let last = lastAutocorrect {
            let fullSuffix = last.correctedWord + last.triggerText
            if context.hasSuffix(fullSuffix) && hasWordBoundary(beforeSuffixLength: fullSuffix.count, in: context) {
                return (last, true)
            }
        }

        // 2. Cursor is right at the end of a recently autocorrected word (e.g. user backspaced back onto "hello")
        let active = currentWord(before: context)
        if !active.isEmpty,
           let match = recentAutocorrects.last(where: { $0.correctedWord == active }) {
            return (match, false)
        }

        return nil
    }

    /// Extracts the current word directly before the cursor (letters & apostrophes).
    func currentWord(before context: String?) -> String {
        guard let context, !context.isEmpty else { return "" }
        var chars: [Character] = []
        for ch in context.reversed() {
            if ch.isLetter || ch == "'" || ch == "’" {
                chars.append(ch)
            } else {
                break
            }
        }
        let word = String(chars.reversed())
        return profile.splitsElisions ? TypingLanguageProfile.afterElision(word) : word
    }

    /// Returns true if the cursor sits inside the middle of a word (letters immediately after the cursor).
    func isCursorMidWord(after contextAfter: String?) -> Bool {
        guard let first = contextAfter?.first else { return false }
        return first.isLetter || first == "'" || first == "’"
    }

    // MARK: - Context Words

    private static func isWordChar(_ ch: Character) -> Bool { ch.isLetter || ch == "'" || ch == "’" }

    private static func normalizedKey(_ word: String) -> String {
        word.lowercased().replacingOccurrences(of: "’", with: "'")
    }

    /// The model key of a typed or committed word: `normalizedKey` (lower case, `’` as `'`), precomposed for the
    /// Unicode-keyed models of the other languages ("Está" → "está").
    private func wordKey(_ word: String) -> String {
        profile.usesUnicodeKeys ? Self.normalizedKey(word.precomposedStringWithCanonicalMapping) : Self.normalizedKey(word)
    }

    /// Language-model context for the word being typed: up to two preceding words on the same sentence (lowercase
    /// keys), and whether the sentence starts right before them. Commas, quotes and other punctuation break context.
    func decodeContext(before context: String?, activeWord: String) -> AutocorrectDecoder.Context {
        guard var text = context else { return AutocorrectDecoder.Context(prev2: nil, prev1: nil, startsSentence: true) }
        if !activeWord.isEmpty, text.hasSuffix(activeWord) {
            text.removeLast(activeWord.count)
        }
        let chars = Array(text.suffix(96))
        var i = chars.count - 1

        func skipSpaces() {
            while i >= 0, chars[i] == " " || chars[i] == "\t" { i -= 1 }
        }
        func atSentenceBoundary() -> Bool {
            i < 0 || chars[i] == "\n" || chars[i] == "." || chars[i] == "!" || chars[i] == "?"
        }
        func readWord() -> String? {
            var w: [Character] = []
            while i >= 0, Self.isWordChar(chars[i]) {
                w.append(chars[i])
                i -= 1
            }
            guard !w.isEmpty else { return nil }
            // A word glued to other symbols ("@name", "foo.bar") is not prose context.
            if i >= 0, !(chars[i] == " " || chars[i] == "\t" || chars[i] == "\n") { return nil }
            if profile.splitsElisions { return wordKey(TypingLanguageProfile.afterElision(String(w.reversed()))) }
            return wordKey(String(w.reversed()))
        }

        skipSpaces()
        if atSentenceBoundary() {
            return AutocorrectDecoder.Context(prev2: nil, prev1: nil, startsSentence: true)
        }
        guard let w1 = readWord() else { return .none }
        skipSpaces()
        if atSentenceBoundary() {
            return AutocorrectDecoder.Context(prev2: nil, prev1: w1, startsSentence: true)
        }
        guard let w2 = readWord() else { return AutocorrectDecoder.Context(prev2: nil, prev1: w1, startsSentence: false) }
        skipSpaces()
        if atSentenceBoundary() {
            return AutocorrectDecoder.Context(prev2: w2, prev1: w1, startsSentence: true)
        }
        // A third word for the 4-gram model (nil when it isn't plain prose).
        return AutocorrectDecoder.Context(prev2: w2, prev1: w1, startsSentence: false, prev3: readWord())
    }

    /// Checks whether the character immediately preceding the active word indicates a URL, @handle, #tag, path, or alphanumeric token.
    private func isNonProseContext(beforeWord word: String, in context: String?) -> Bool {
        guard let context, context.count > word.count else { return false }
        let idx = context.index(context.endIndex, offsetBy: -word.count - 1)
        let prevChar = context[idx]
        if prevChar.isNumber { return true }
        if "@#/\\:._-".contains(prevChar) { return true }
        return false
    }

    private func hasWordBoundary(beforeSuffixLength suffixLen: Int, in context: String) -> Bool {
        guard context.count >= suffixLen else { return false }
        if context.count == suffixLen { return true }
        let idx = context.index(context.endIndex, offsetBy: -suffixLen - 1)
        let ch = context[idx]
        return !ch.isLetter && ch != "'" && ch != "’"
    }

    // MARK: - Decoding (language model)

    private func analysisKey(_ lower: String, _ ctx: AutocorrectDecoder.Context) -> String {
        let tapSig = tapGeometry(for: lower) == nil ? 0 : tapGeneration
        return "\(lower)|\(ctx.prev3 ?? "")|\(ctx.prev2 ?? "")|\(ctx.prev1 ?? "")|\(ctx.startsSentence)|\(tapSig)"
    }

    private func storeAnalysis(_ analysis: AutocorrectDecoder.WordAnalysis, forKey key: String) {
        if analysisCache.count >= 256 { analysisCache.removeAll(keepingCapacity: true) }
        analysisCache[key] = analysis
    }

    /// Decoder analysis for `lower` in `ctx`: precomputed off-main when available, computed synchronously otherwise.
    private func analysis(for lower: String, context ctx: AutocorrectDecoder.Context) -> AutocorrectDecoder.WordAnalysis? {
        guard let decoder else { return nil }
        let key = analysisKey(lower, ctx)
        if let cached = analysisCache[key] { return cached }
        // On main (the off-main analysis hasn't finished): the real-word neighbour search only when the neural
        // distribution it would be scored with is already cached. Otherwise it would nearly double a cold space tap
        // for nothing, and the rescorer's left-context path sits this word out.
        let result = decoder.analyze(typed: lower, taps: tapGeometry(for: lower), context: ctx,
                                     realWordAlternatives: RealWordRescorer.enabled && activeNeuralDistribution != nil)
        storeAnalysis(result, forKey: key)
        return result
    }

    /// The user picked `picked` from the bar in place of the non-word `typed`: twice the same way and it
    /// becomes a personal fix applied on space.
    func notePersonalFix(typed: String, picked: String) {
        guard !isPrivate, !learnsNothing, !isKnownWordWithoutIPC(typed.lowercased()) else { return }
        personal.noteFix(typed: typed, fixed: picked)
    }

    // MARK: Free spelling (Telugu in English letters, `TeluguSpelling`)

    /// Words asked of the model where several may be spellings of one.
    private static let freeSpellingCandidates = 16

    /// `words` with each word once, in the spelling this user types (when they have one that starts with `prefix`).
    private func distinctSpellings(_ words: [String], prefix: String = "") -> [String] {
        guard profile.hasFreeSpelling else { return words }
        var seen: Set<String> = []
        return words.compactMap { word in
            let sound = TeluguSpelling.offerKey(word)
            guard seen.insert(sound).inserted else { return nil }
            guard !isPrivate, let own = personal.spelling(forSound: sound), own.hasPrefix(prefix) else { return word }
            return own
        }
    }

    /// The bar without a second spelling of a word it already offers.
    private func distinctSpellings(_ items: [TextSuggestion]) -> [TextSuggestion] {
        guard profile.hasFreeSpelling else { return items }
        var seen: Set<String> = []
        return items.filter { $0.kind == .literal || seen.insert(TeluguSpelling.offerKey($0.text)).inserted }
    }

    /// Whether `word` is a word of this model with a Telugu case ending written on it ("officeki").
    func knowsStem(of word: String) -> Bool {
        guard let stem = TeluguSpelling.stem(of: word), let odds = unigramLogProb(of: stem) else { return false }
        return odds > Self.stemMinLogProb
    }

    /// Rarer words aren't taken for stems.
    private static let stemMinLogProb = -13.0

    /// The user's own replacement for `word`: a text replacement of iOS, or a fix they made twice.
    func hasOwnReplacement(for word: String) -> Bool {
        let lower = wordKey(word)
        if lexiconShortcuts[lower] != nil { return true }
        return !isPrivate && personal.fix(for: lower) != nil && !isKnownWordWithoutIPC(lower)
    }

    /// Whether one of English's written rules changes `word` ("teh", "alot", "githbu").
    func hasWrittenRule(for word: String) -> Bool {
        let lower = wordKey(word)
        return english && (Self.unconditionalFixes[lower] != nil || Self.brandTypoFixes[lower] != nil
            || Self.properCapitalizations[lower] != nil)
    }

    /// `readingScore` for a two-word reading ("isthe" → "is the"), nil when the decoder doesn't have it.
    func splitReadingScore(typed: String, candidate: String, contextBefore: String?) -> Double? {
        let ctx = decodeContext(before: contextBefore, activeWord: typed), key = wordKey(candidate)
        return analysis(for: wordKey(typed), context: ctx)?.splits.first { $0.word == key }?.score
    }

    /// Takes over what another language's engine was told since the keyboard opened: contacts, text replacements, the
    /// user's vocabulary, and the words kept as typed.
    func adoptWords(from other: TextPredictionEngine) {
        lexiconShortcuts = other.lexiconShortcuts
        lexiconBaseWords = other.lexiconBaseWords
        vocabularyWords = other.vocabularyWords
        lexiconWords = other.lexiconWords
        sessionIgnoredWords.formUnion(other.sessionIgnoredWords)
        invalidateCache()
    }

    /// Counts the last two words of `context` (just committed) as a pair this user types.
    func notePersonalPair(contextBefore context: String) {
        guard !isPrivate, !learnsNothing else { return }
        let sentence = context.split(whereSeparator: { ".!?\n".contains($0) }).last.map(String.init) ?? context
        let words = sentence.split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
        if profile.hasFreeSpelling, let word = words.last, word.count >= 3, word.utf8.allSatisfy({ $0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x7A }) {
            personal.noteSpelling(word, sound: TeluguSpelling.offerKey(word))
            invalidateCache()
        }
        guard words.count >= 2 else { return }
        personal.notePair(words[words.count - 2], words[words.count - 1])
    }

    /// A word the dictionary, the user's lexicon or learned words know (no `UITextChecker` IPC).
    func isKnownWord(_ word: String) -> Bool {
        isKnownWordWithoutIPC(word.lowercased())
    }

    /// Known word without any `UITextChecker` IPC: vocabulary, everyday list, learned, lexicon, or a cached verdict.
    private func isKnownWordWithoutIPC(_ lower: String) -> Bool {
        if languageModel?.contains(lower) == true { return true }
        if (english && Self.commonWords.contains(lower)) || learnedWords.contains(lower) || isLexiconOrSwiped(lower) { return true }
        return validWordCache[lower] == true
    }

    /// Runs language-model decoding and the `UITextChecker` fallback off the main thread, then computes the final
    /// suggestions on the MainActor (from the now-warm cache).
    func computeSuggestionsAsync(
        forContextBeforeInput context: String?,
        contextAfterInput contextAfter: String? = nil,
        enabled: Bool,
        isCapsLock: Bool = false,
        neuralReady: Bool = false,
        completion: @escaping @MainActor ([TextSuggestion]) -> Void
    ) {
        guard enabled else {
            completion([])
            return
        }

        let word = currentWord(before: context)
        // Neural next-word model: one forward pass when the left context changes (a space, a sentence start),
        // then this refresh continues from the cached distribution. Keystrokes inside a word hit the cache.
        if !neuralReady, let neural = activeNeural, neural.loadState == .loaded,
           let tokens = neuralContext(before: context, activeWord: word), neural.cachedDistribution(for: tokens) == nil {
            neural.request(tokens) { _ in
                Task { @MainActor [weak self] in
                    self?.computeSuggestionsAsync(forContextBeforeInput: context, contextAfterInput: contextAfter,
                                                  enabled: enabled, isCapsLock: isCapsLock, neuralReady: true,
                                                  completion: completion)
                }
            }
            return
        }
        let lower = wordKey(word)
        let isAllCaps = word.count >= 2 && word == word.uppercased() && word.contains(where: { $0.isLetter })
        let checkTarget = isAllCaps ? lower : word.replacingOccurrences(of: "’", with: "'")
        let ctx = decodeContext(before: context, activeWord: word)
        let key = analysisKey(lower, ctx)
        let needsAnalysis = decoder != nil && word.count >= 2 && analysisCache[key] == nil
        let needsValidity = profile.usesSpellChecker && word.count >= 2 && validWordCache[checkTarget] == nil &&
            !learnedWords.contains(lower) && !isLexiconOrSwiped(lower) && languageModel?.contains(lower) != true

        guard let decoder, needsAnalysis || needsValidity else {
            completion(suggestions(forContextBeforeInput: context, contextAfterInput: contextAfter,
                                   enabled: enabled, isCapsLock: isCapsLock))
            return
        }

        backgroundWorker.analyze(
            decoder: decoder,
            word: lower,
            taps: tapGeometry(for: lower),
            context: ctx,
            validityTarget: needsValidity ? checkTarget : nil,
            language: language,
            realWordAlternatives: wantsRealWordAlternatives
        ) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.storeAnalysis(result.analysis, forKey: key)
                if let valid = result.checkerValid {
                    if self.validWordCache.count >= 4000 { self.validWordCache.removeAll(keepingCapacity: true) }
                    self.validWordCache[checkTarget] = valid
                }
                self.invalidateCache()
                completion(
                    self.suggestions(forContextBeforeInput: context, contextAfterInput: contextAfter,
                                     enabled: enabled, isCapsLock: isCapsLock)
                )
            }
        }
    }

    /// Computes up to 3 native Apple-style suggestions for the prediction bar, in slot order
    /// [left, middle, right]: while typing, left is the quoted literal, middle the autocorrect candidate (applied on
    /// space) or best completion, right the next best; between words, the best next-word prediction sits in the
    /// middle (or the revert chip takes the left slot right after an autocorrection).
    func suggestions(
        forContextBeforeInput context: String?,
        contextAfterInput contextAfter: String? = nil,
        enabled: Bool,
        isCapsLock: Bool = false
    ) -> [TextSuggestion] {
        guard enabled else { return [] }

        let word = currentWord(before: context)
        let neuralDist = neuralDistribution(before: context, activeWord: word)
        let revertSig = lastAutocorrect.map { "\($0.originalWord)>\($0.correctedWord)>\($0.triggerText)" } ?? ""
        let afterSig = String((contextAfter ?? "").prefix(2))
        let key = "\(String((context ?? "").suffix(64)))|\(afterSig)|\(revertSig)|\(recentAutocorrects.count)|\(sessionIgnoredWords.count)|\(learnedWords.count)|\(isCapsLock)|\(neuralDist == nil ? 0 : 1)"
        if key == lastContextKey {
            return cachedSuggestions
        }
        lastContextKey = key

        let midWord = isCursorMidWord(after: contextAfter)
        activeNeuralDistribution = neuralDist
        defer { activeNeuralDistribution = nil }
        let result: [TextSuggestion]

        if word.isEmpty {
            result = betweenWordSuggestions(before: context)
        } else if midWord {
            // Cursor is in the middle of a word: show literal + completions, never autocorrect
            result = midWordSuggestions(for: word, context: decodeContext(before: context, activeWord: word))
        } else {
            result = activeWordSuggestions(for: word, fullContext: context, isCapsLock: isCapsLock)
        }

        cachedSuggestions = result
        return result
    }

    /// Returns the active autocorrect candidate (if any) to apply automatically on Space / Return / Punctuation.
    func pendingAutocorrect(
        forContextBeforeInput context: String?,
        contextAfterInput contextAfter: String? = nil,
        enabled: Bool,
        isCapsLock: Bool = false
    ) -> (original: String, replacement: String)? {
        guard enabled else { return nil }
        guard !isCursorMidWord(after: contextAfter) else { return nil }

        let word = currentWord(before: context)
        guard !word.isEmpty else { return nil }
        if word.count == 1, word.lowercased() != "i" || !english {
            guard english, let fix = loneLetterFix(word, contextBefore: context) else { return nil }
            return (word, fix)
        }

        let items = suggestions(
            forContextBeforeInput: context,
            contextAfterInput: contextAfter,
            enabled: true,
            isCapsLock: isCapsLock
        )
        if let auto = items.first(where: { $0.kind == .autocorrect }),
           auto.text != word {
            return (word, auto.text)
        }
        return nil
    }

    // MARK: - Between Words (Next-Word Predictions + Immediate Revert Chip)

    private func betweenWordSuggestions(before context: String?) -> [TextSuggestion] {
        let ranked = rankedNextWords(before: context)

        // If an autocorrect JUST fired (e.g. "helo" + " " -> "hello "), show `“helo”` in the left slot.
        if let match = matchingRevertRecord(forContextBeforeInput: context), match.includesTrigger {
            var out: [TextSuggestion] = [TextSuggestion(text: match.record.revertLabel, kind: .revert)]
            for word in ranked where word.lowercased() != match.record.originalWord.lowercased() {
                out.append(TextSuggestion(text: word, kind: .prediction))
                if out.count >= 3 { break }
            }
            return out
        }

        // Native layout: most likely prediction in the middle slot.
        var slots = Array(ranked.prefix(3))
        if slots.count >= 2 { slots.swapAt(0, 1) }
        return slots.map { TextSuggestion(text: $0, kind: .prediction) }
    }

    /// Next-word predictions, best first.
    private func rankedNextWords(before context: String?) -> [String] {
        guard let context, !context.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return activeNeuralDistribution.map { neuralNextWords($0, context: .init(prev2: nil, prev1: nil, startsSentence: true), limit: 3) }
                ?? sentenceStartPredictions()
        }
        let ctx = decodeContext(before: context, activeWord: "")
        if ctx.prev1 == nil && ctx.startsSentence {
            return activeNeuralDistribution.map { neuralNextWords($0, context: ctx, limit: 3) } ?? sentenceStartPredictions()
        }
        var out: [String]
        if let dist = activeNeuralDistribution {
            out = neuralNextWords(dist, context: ctx, limit: 3)
        } else {
            out = decoder?.nextWords(context: ctx, limit: profile.hasFreeSpelling ? Self.freeSpellingCandidates : 3) ?? []
        }
        // Word pairs this user types often come first.
        if !isPrivate, let prev = ctx.prev1, Self.personalNextMode == 0 || (Self.personalNextMode == 2 && activeNeuralDistribution == nil) {
            let personalNext = personal.frequentNext(after: prev, limit: 2)
            out = personalNext + out.filter { w in !personalNext.contains { $0.lowercased() == w.lowercased() } }
        }
        out = distinctSpellings(out)
        // After a comma or other context break, generic sentence-internal starters.
        let fallbacks = english ? (ctx.prev1 == nil ? ["I", "the", "and"] : ["the", "to", "and"]) : profile.fallbackNextWords
        for fallback in fallbacks where out.count < 3 && !out.contains(fallback) {
            out.append(fallback)
        }
        return out
    }

    /// First-word predictions from the language model's <s> context, capitalised as a sentence's first word. They
    /// depend only on the model, so they are computed once. The fixed starters are only a fallback without a model.
    private func sentenceStartPredictions() -> [String] {
        if let cached = sentenceStartCache { return cached }
        let start = AutocorrectDecoder.Context(prev2: nil, prev1: nil, startsSentence: true)
        let limit = profile.hasFreeSpelling ? Self.freeSpellingCandidates : 3
        let words = distinctSpellings(decoder?.nextWords(context: start, limit: limit) ?? []).prefix(3).map { w in
            w.prefix(1).uppercased() + w.dropFirst()
        }
        let out = words.count >= 3 || !english ? words : Self.sentenceStarters
        sentenceStartCache = out
        return out
    }

    private var sentenceStartCache: [String]?

    private func midWordSuggestions(for word: String, context ctx: AutocorrectDecoder.Context) -> [TextSuggestion] {
        var out: [TextSuggestion] = [TextSuggestion(text: word, kind: .literal)]
        for comp in completions(for: word, context: ctx, excluding: [word]).prefix(2) {
            out.append(TextSuggestion(text: comp, kind: .prediction))
        }
        return out
    }

    // MARK: - Active Word Suggestions & Apple-Accurate Autocorrect Pipeline

    // MARK: Autocorrect decision (tuned on the typing replay benchmark's dev set)

    /// Margin (units; 1 unit ≈ 8.3 nats) by which a correction must beat a correctly spelled literal. Hex: 7 nats.
    nonisolated(unsafe) static var realWordMargin = 0.6
    /// Largest edit allowed when replacing a real word (one cheap slip).
    nonisolated(unsafe) static var realWordMaxChannel = 0.6
    /// Only literals this unlikely in context are reconsidered (keeps "the" / "and" untouched and fast).
    nonisolated(unsafe) static var realWordLiteralMaxLogProb = -7.0
    nonisolated(unsafe) static var realWordCorrectionEnabled = true

    /// A correctly spelled but contextually wrong word ("hack" after "call me", "cone" after "ready"), fixed only
    /// when a one-slip alternative is far more likely after the previous word AND that pair is attested in the
    /// bigram table.
    private func realWordCorrection(for lower: String, context ctx: AutocorrectDecoder.Context,
                                    analysis: AutocorrectDecoder.WordAnalysis?) -> String? {
        if let fix = neuralRealWordCorrection(for: lower, context: ctx, analysis: analysis) { return fix }
        guard Self.realWordCorrectionEnabled, let decoder, let lm = languageModel, lower.count >= 3,
              let prev = ctx.prev1?.lowercased(), lm.contains(prev),
              let literalLP = decoder.contextLogProb(lower, context: ctx),
              literalLP <= Self.realWordLiteralMaxLogProb else { return nil }
        let literalScore = AutocorrectDecoder.lmWeight * (-literalLP)
        let candidates = decoder.corrections(typed: lower, taps: tapGeometry(for: lower), context: ctx,
                                             maxCost: Self.realWordMaxChannel, limit: 6)
        guard let best = candidates
            .filter({ $0.word != lower && !$0.isSplit && lm.bigramLogProb(prev: prev, word: $0.word) != nil &&
                      !lm.isOffensive(id: lm.wordID($0.word) ?? 0) })
            .min(by: { $0.channelCost + AutocorrectDecoder.lmWeight * (-$0.logProb) <
                       $1.channelCost + AutocorrectDecoder.lmWeight * (-$1.logProb) }) else { return nil }
        let bestScore = best.channelCost + AutocorrectDecoder.lmWeight * (-best.logProb)
        return literalScore - bestScore >= Self.realWordMargin ? best.display : nil
    }

    // MARK: Lone letters (docs/research/short-word-correction.md)

    /// A lone letter other than "a" / "i" ("u", "k", "j", "y", "t") is read as a short word when the language model
    /// says so: "i" aimed and "k" hit, "my" with its "m" lost. One tap gives the touch model almost nothing to go on,
    /// so the decision is the left context's (and, one word later, the right context's: `retroactiveCorrection`).
    nonisolated(unsafe) static var singleLetterCorrectionEnabled = true
    /// Score (channel units) of leaving a lone letter as typed: a deliberate "plan b", "room B", "vitamin d".
    /// Far under a non-word's `literalOOVCost`, since a single letter is often meant.
    nonisolated(unsafe) static var singleLetterLiteralCost = 1.6
    /// How much better a short-word reading must score than the literal.
    nonisolated(unsafe) static var singleLetterMargin = 0.2
    /// Largest edit from the typed letter: one substitution or one dropped tap.
    nonisolated(unsafe) static var singleLetterMaxChannel = 1.0
    /// Texting shorthand: a lone letter that stands for a word ("see u later", "k thanks"). The literal is then scored
    /// as that word (−ln P(word | context)) plus this many nats, so "u" stays where "you" fits better than any other
    /// reading of the tap, and becomes "I" where "I" does ("and u think" → "and I think").
    static let letterShorthand: [String: String] = ["u": "you", "r": "are", "k": "ok", "y": "why", "n": "and", "c": "see"]
    nonisolated(unsafe) static var shorthandPenaltyNats = 4.5
    /// What a lone letter may be read as: the one-letter words and the common two-letter words (one tap of them
    /// lost). Rarer two-letter words ("ox", "ma") are never targets.
    static let shortWordTargets: [String] = [
        "i", "a", "to", "of", "in", "it", "is", "my", "me", "we", "be", "he", "at", "on", "do", "go", "so", "no",
        "up", "us", "or", "if", "an", "as", "by", "am", "oh", "ok", "hi",
    ]

    /// What space turns the lone letter into (nil: it stays as typed). Never "a" (and "i" -> "I" is the bar's own
    /// rule); never a capital mid-sentence ("room B"), a letter after a number ("5 k"), non-prose, or a letter the
    /// user turned down, learned or has a shortcut for.
    func loneLetterFix(_ word: String, contextBefore context: String?) -> String? {
        let lower = word.lowercased()
        guard word.count == 1, lower != "a", lower != "i", lexiconShortcuts[lower] == nil,
              !sessionIgnoredWords.contains(lower), !learnedWords.contains(lower), !isLexiconOrSwiped(lower),
              !isNonProseContext(beforeWord: word, in: context), !followsNumber(word, in: context) else { return nil }
        let ctx = decodeContext(before: context, activeWord: word)
        guard !isCapitalizedMidSentence(word, context: ctx) else { return nil }
        return singleLetterCorrection(word: word, lower: lower, context: ctx, taps: tapGeometry(for: lower))
    }

    /// True when the word before `word` is a number ("5 k", "3 x 4", "2 b"): a lone letter there is a unit or a label.
    private func followsNumber(_ word: String, in context: String?) -> Bool {
        guard var text = context, text.hasSuffix(word) else { return false }
        text.removeLast(word.count)
        guard let last = text.last(where: { $0 != " " && $0 != "\t" }) else { return false }
        return last.isNumber
    }

    /// The reading of lone letter `lower` (typed as `word`) that clearly beats leaving it, case-matched, or nil.
    private func singleLetterCorrection(word: String, lower: String, context ctx: AutocorrectDecoder.Context,
                                        taps: [[Character: Double]]?) -> String? {
        guard Self.singleLetterCorrectionEnabled, let decoder, let lm = languageModel, lower.count == 1,
              lower != "a", lower != "i", let ch = lower.first, ch.isASCII, ch.isLetter else { return nil }
        let lambda = AutocorrectDecoder.lmWeight
        var literal = Self.singleLetterLiteralCost
        if let expansion = Self.letterShorthand[lower], let lp = decoder.contextLogProb(expansion, context: ctx) {
            literal = min(literal, lambda * (Self.shorthandPenaltyNats - lp))
        }
        var best: (target: String, score: Double)?
        for target in Self.shortWordTargets where target != lower {
            let channel = qwertyEditCost(from: lower, to: target, taps: taps)
            guard channel <= Self.singleLetterMaxChannel, let lp = decoder.contextLogProb(target, context: ctx),
                  lm.wordID(target).map({ !lm.isOffensive(id: $0) }) == true else { continue }
            let score = channel + lambda * -lp
            if best == nil || score < best!.score { best = (target, score) }
        }
        guard let best, literal - best.score >= Self.singleLetterMargin else { return nil }
        let display = best.target == "i" ? "I" : best.target
        return matchCase(of: word, onto: display, preserveProperI: false, isCapsLock: false)
    }

    /// The real-word rescorer on the word being committed (`RealWordRescorer`, left context only): the typed word
    /// and its spatially close vocabulary neighbours (from the word's analysis, searched off-main), each scored by
    /// its taps and by the neural model mixed with the 4-gram. Only with the neural distribution for this context
    /// (the n-gram alone gets the right context's help at the next word instead, in the joint decision).
    private func neuralRealWordCorrection(for lower: String, context ctx: AutocorrectDecoder.Context,
                                          analysis: AutocorrectDecoder.WordAnalysis?) -> String? {
        guard RealWordRescorer.enabled, let dist = activeNeuralDistribution, let neural = activeNeural, let lm = languageModel,
              let alts = analysis?.alternatives, alts.count > 1, let literal = alts.first(where: { $0.word == lower }),
              let literalID = lm.wordID(lower) else { return nil }
        func mixed(_ c: AutocorrectDecoder.Candidate, _ id: Int) -> Double {
            Self.mixedLogProb(neural: neural.modelID(kbdictID: id).map { dist.logProb($0) }, ngram: c.logProb)
        }
        let lit = RealWordRescorer.Reading(id: literalID, display: literal.display, channel: literal.channelCost,
                                           logProb: mixed(literal, literalID))
        var readings: [RealWordRescorer.Reading] = []
        for c in alts where c.word != lower && !c.isSplit {
            guard let id = lm.wordID(c.word), !lm.isOffensive(id: id) else { continue }
            readings.append(RealWordRescorer.Reading(id: id, display: c.display, channel: c.channelCost, logProb: mixed(c, id)))
        }
        return RealWordRescorer.best(literal: lit, alternatives: readings, typedLength: lower.count,
                                     marginNats: RealWordRescorer.leftMarginNats)?.display
    }

    /// Score of leaving a non-word as typed, in channel units (1 unit ≈ 8.3 nats). Hex uses 22 nats.
    nonisolated(unsafe) static var literalOOVCost = 3.8
    /// How much better (lower) a correction must score than the literal, in units (Hex: 2 nats ≈ 0.24).
    nonisolated(unsafe) static var correctionMargin = 0.24
    /// Upper bound on the edit (channel) cost regardless of how common the word is: the old length gate + slack.
    nonisolated(unsafe) static var channelCapSlack = 0.5

    /// Correct a non-word into `cost`/`logProb` only when that reading clearly beats leaving the literal:
    /// literalScore − (channel + λ·(−ln P)) ≥ margin. Rare words need a cheaper edit than common ones.
    /// `literal`: what leaving it costs, when that isn't the same for every non-word (`TypingLanguageProfile.literalCost`).
    static func shouldAutocorrect(cost: Double, logProb: Double, length: Int, literal: Double? = nil) -> Bool {
        guard cost <= AutocorrectDecoder.maxAutocorrectCost(forLength: length) + channelCapSlack else { return false }
        let score = cost + AutocorrectDecoder.lmWeight * (-logProb)
        return (literal ?? literalOOVCost) - score >= correctionMargin
    }

    private func activeWordSuggestions(
        for word: String,
        fullContext: String?,
        isCapsLock: Bool
    ) -> [TextSuggestion] {
        let normalizedWord = word.replacingOccurrences(of: "’", with: "'")
        let lower = english ? normalizedWord.lowercased() : wordKey(word)
        let ctx = decodeContext(before: fullContext, activeWord: word)
        let prevWord = ctx.prev1 ?? ""

        // If user backspaced right back onto a recently autocorrected word, surface `↩ “original”` in Slot 1!
        if let recentMatch = recentAutocorrects.last(where: { $0.correctedWord == word }) {
            var out: [TextSuggestion] = [
                TextSuggestion(text: recentMatch.originalWord, kind: .revert)
            ]
            for comp in completions(for: word, context: ctx, excluding: [word, recentMatch.originalWord]).prefix(2) {
                out.append(TextSuggestion(text: comp, kind: .prediction))
            }
            return out
        }

        let isIgnored = sessionIgnoredWords.contains(lower) || learnedWords.contains(lower)
        let isLexiconWord = isLexiconOrSwiped(lower)
        let inNonProse = isNonProseContext(beforeWord: word, in: fullContext)

        // 0. Never autocorrect URLs, @handles, #tags, file paths, or alphanumeric tokens
        if inNonProse {
            return midWordSuggestions(for: word, context: .none)
        }

        // 1. User Text Replacement shortcut from iOS Settings (e.g. "omw" -> "On my way!")
        if let shortcut = lexiconShortcuts[lower], !isIgnored {
            return [
                TextSuggestion(text: word, kind: .literal),
                TextSuggestion(text: shortcut, kind: .autocorrect)
            ]
        }

        // 2. Standalone lowercase "i" -> "I" (Apple's most iconic autocorrect!)
        if word == "i", english {
            if sessionIgnoredWords.contains("i") {
                return [
                    TextSuggestion(text: "i", kind: .literal),
                    TextSuggestion(text: "I", kind: .prediction),
                    TextSuggestion(text: "I'm", kind: .prediction)
                ]
            }
            return [
                TextSuggestion(text: "i", kind: .literal),
                TextSuggestion(text: "I", kind: .autocorrect),
                TextSuggestion(text: "I'm", kind: .prediction)
            ]
        }

        // Other single letters ("u", "k", "t"): a short word only when the context clearly says so ("k think" →
        // "I think", "in y car" → "in my car"); a capital mid-sentence was typed on purpose ("room B").
        // The bar keeps its completions here (one letter is usually the start of a longer word: "T" -> "Thanks"); a
        // short-word reading is applied on space by pendingAutocorrect (loneLetterFix).
        if word.count == 1 {
            return midWordSuggestions(for: word, context: ctx)
        }

        // 3. Preserve ALL-CAPS acronyms (when Caps Lock is OFF, e.g. NASA, JSON, HTML, API, FYI, LGTM)
        //    and preserve deliberate camelCase / PascalCase identifiers (e.g. myVar, SwiftUI, iPhone).
        let isAllCaps = word.count >= 2 && word == word.uppercased() && word.contains(where: { $0.isLetter })
        if isAllCaps && !isCapsLock && word.count <= 5 {
            // Short ALL-CAPS typed without Caps Lock is almost certainly an acronym
            return midWordSuggestions(for: word, context: ctx)
        }

        // 3b. Double-initial-capital Shift slip (e.g. "THe" -> "The", "THis" -> "This", "HEllo" -> "Hello")
        if !isIgnored, !isLexiconWord, let fixedCap = fixDoubleInitialCapital(word) {
            var out: [TextSuggestion] = [
                TextSuggestion(text: word, kind: .literal),
                TextSuggestion(text: fixedCap, kind: .autocorrect)
            ]
            if let third = completions(for: fixedCap, context: ctx, excluding: [word, fixedCap]).first {
                out.append(TextSuggestion(text: third, kind: .prediction))
            }
            return out
        }

        if isDeliberateMixedCase(word) {
            return midWordSuggestions(for: word, context: ctx)
        }

        // 4. Context-aware ambiguous contractions ("ill" -> "I'll", "id" -> "I'd", "lets" -> "let's")
        if english, !isIgnored, !isLexiconWord, let contextual = contextualContraction(for: lower, previousWord: prevWord) {
            let formatted = matchCase(of: word, onto: contextual.replacement, preserveProperI: true, isCapsLock: isCapsLock)
            let kind: TextSuggestion.Kind = contextual.shouldAutocorrect ? .autocorrect : .prediction
            var out: [TextSuggestion] = [
                TextSuggestion(text: word, kind: .literal),
                TextSuggestion(text: formatted, kind: kind)
            ]
            if let third = completions(for: word, context: ctx, excluding: [word, formatted]).first {
                out.append(TextSuggestion(text: third, kind: .prediction))
            }
            return out
        }

        // 4b. Personal fix: a non-word this user has fixed the same way twice.
        if !isPrivate, !isIgnored, !isLexiconWord, let fixed = personal.fix(for: lower),
           !isKnownWordWithoutIPC(lower) {
            let formatted = matchCase(of: word, onto: fixed, preserveProperI: true, isCapsLock: isCapsLock)
            if formatted != word {
                return [TextSuggestion(text: word, kind: .literal), TextSuggestion(text: formatted, kind: .autocorrect)]
            }
        }

        // 5. Unconditional contractions, missed-space pairs & high-frequency typos
        if english, let fixed = Self.unconditionalFixes[lower],
           !isIgnored,
           !isLexiconWord {
            let formatted = matchCase(of: word, onto: fixed, preserveProperI: true, isCapsLock: isCapsLock)
            if formatted != word {
                var out: [TextSuggestion] = [
                    TextSuggestion(text: word, kind: .literal),
                    TextSuggestion(text: formatted, kind: .autocorrect)
                ]
                if let third = secondaryAlternative(for: word, context: ctx, excluding: [word, formatted], isCapsLock: isCapsLock) {
                    out.append(TextSuggestion(text: third, kind: .prediction))
                }
                return out
            }
        }

        // 5b. A slip in a brand name the language model lacks ("githbu" -> "GitHub").
        if english, let proper = Self.brandTypoFixes[lower], !isIgnored, !isLexiconWord, !isAllCaps, word != proper {
            return [TextSuggestion(text: word, kind: .literal), TextSuggestion(text: proper, kind: .autocorrect)]
        }

        // 6. Apple brand & proper-noun capitalizations ("iphone" -> "iPhone", "monday" -> "Monday")
        if english, let proper = Self.properCapitalizations[lower],
           !isIgnored,
           !isAllCaps,
           word != proper {
            var out: [TextSuggestion] = [
                TextSuggestion(text: word, kind: .literal),
                TextSuggestion(text: proper, kind: .autocorrect)
            ]
            if let third = secondaryAlternative(for: proper, context: ctx, excluding: [word, proper], isCapsLock: isCapsLock) {
                out.append(TextSuggestion(text: third, kind: .prediction))
            }
            return out
        }

        // 7. Expressive trailing elongation guard (e.g. "heyyyy", "nooooo", "sooooo"):
        //    Do not mangle intentional elongated texting into unrelated words.
        if hasIntentionalElongation(lower) {
            return [TextSuggestion(text: word, kind: .literal)]
        }

        // 8. Language-model decode: validity + noisy-channel corrections (tap geometry + n-gram context).
        let checkTarget = isAllCaps ? lower : normalizedWord
        let analysis = self.analysis(for: lower, context: ctx)
        let inVocabulary = analysis?.literalInVocabulary ?? false
        let completionList = completions(for: word, context: ctx, excluding: [word], analysis: analysis)

        if inVocabulary || isLexiconWord || learnedWords.contains(lower) || validWordCache[checkTarget] == true ||
            (analysis == nil && isValidDictionaryWord(checkTarget)) {
            // Real-word slip ("call me hack" -> "back"): only with strong context evidence, never for the user's
            // own words, names, or anything they've already turned down.
            // Never between two Telugu words: the likelier one is as often another spelling or ending of the same verb.
            if inVocabulary, !profile.hasFreeSpelling, !isLexiconWord, !learnedWords.contains(lower), !isIgnored,
               !isCapitalizedMidSentence(word, context: ctx),
               let fix = realWordCorrection(for: lower, context: ctx, analysis: analysis) {
                let formatted = matchCase(of: word, onto: fix, preserveProperI: fix.hasPrefix("i'"), isCapsLock: isCapsLock)
                var out: [TextSuggestion] = [
                    TextSuggestion(text: word, kind: .literal),
                    TextSuggestion(text: formatted, kind: .autocorrect)
                ]
                if let comp = completionList.first(where: { $0.lowercased() != lower && $0.lowercased() != fix }) {
                    out.append(TextSuggestion(text: comp, kind: .prediction))
                }
                return out
            }
            if !english, !profile.hasFreeSpelling, let restored = accentRestoration(for: word, lower: lower, context: ctx, isIgnored: isIgnored,
                                                         completions: completionList) {
                return restored
            }
            return validWordSuggestions(for: word, lower: lower, completions: completionList, isCapsLock: isCapsLock)
        }

        // 9. Out-of-vocabulary literal: rank corrections and space repairs by score.
        let ranked = (analysis?.ranked ?? []).map { cand -> (text: String, cost: Double, logProb: Double) in
            (matchCase(of: word, onto: cand.display, preserveProperI: cand.display.hasPrefix("I'"), isCapsLock: isCapsLock),
             cand.channelCost, cand.logProb)
        }.filter { $0.text.lowercased() != lower && !(profile.hasFreeSpelling && TeluguSpelling.cutsEnding($0.text)) }
        let gate = AutocorrectDecoder.maxAutocorrectCost(forLength: lower.count)
        // Two-letter tokens are often deliberate (initials, chat abbreviations): only correct them into very
        // common words ("ot" -> "to"), never into rarer ones ("wh" -> "ah").
        let minLogProb = lower.count <= 2 ? -8.0 : -Double.infinity

        // If user already ignored/learned this word, NEVER auto-correct it — only show tappable predictions.
        // Capitalised words mid-sentence are names ("Sanskar"): offer, never force.
        let protectedName = isCapitalizedMidSentence(word, context: ctx)
        if isIgnored || protectedName {
            var out: [TextSuggestion] = [TextSuggestion(text: word, kind: .literal)]
            for cand in ranked.prefix(2) where cand.cost <= gate {
                out.append(TextSuggestion(text: cand.text, kind: .prediction))
            }
            for comp in completionList where out.count < 3 && !out.contains(where: { $0.text == comp }) {
                out.append(TextSuggestion(text: comp, kind: .prediction))
            }
            return distinctSpellings(Array(out.prefix(3)))
        }

        let literalCost = profile.literalCost(of: lower)
        let corrections = ranked.filter {
            Self.shouldAutocorrect(cost: $0.cost, logProb: $0.logProb, length: lower.count, literal: literalCost) &&
                $0.logProb >= minLogProb
        }
        // Another spelling of a word the model has is no typo: it stays, and the usual spelling is only offered.
        // So does a word with its ending ("officeki"). A missing space is still put in ("nenurepu" → "nenu repu").
        let isSpelling = profile.hasFreeSpelling && (knowsStem(of: lower)
            || profile.letters?.isUnlikely(lower) != true
                && corrections.contains { !$0.text.contains(" ") && TeluguSpelling.isSameWord($0.text, lower) }
            || corrections.first.map { TeluguSpelling.mayBeSpelling(lower, of: $0.text, letters: profile.letters) } == true)
        if !isSpelling, let best = corrections.first {
            // Real word outside the 60k vocabulary? `UITextChecker` is the fallback oracle (usually pre-warmed
            // off-main by computeSuggestionsAsync; a synchronous lookup only happens when we would correct).
            if isValidDictionaryWord(checkTarget) {
                return validWordSuggestions(for: word, lower: lower, completions: completionList, isCapsLock: isCapsLock)
            }
            // Classic Apple 3-slot layout when autocorrecting:
            // [ “typed” | Bold autocorrect (applied on space) | next best guess / completion ]
            var out: [TextSuggestion] = [
                TextSuggestion(text: word, kind: .literal),
                TextSuggestion(text: best.text, kind: .autocorrect)
            ]
            // The right slot: with the neural model, the best completion of what's typed so far ("surp" →
            // "surprise" next to the correction "usurp"); otherwise the runner-up correction. The correction applied
            // on space (the middle slot) is the same either way.
            let neuralNext = activeNeuralDistribution == nil ? nil
                : completionList.first(where: { $0.lowercased() != best.text.lowercased() })
            let isOther = { [free = profile.hasFreeSpelling] (text: String) in // not `best` again, nor another spelling of it
                text != best.text && !(free && TeluguSpelling.isSameWord(text, best.text))
            }
            let next = neuralNext ?? ranked.first(where: { isOther($0.text) && $0.cost <= gate + 0.6 })?.text
                ?? completionList.first(where: isOther)
            if let next {
                out.append(TextSuggestion(text: next, kind: .prediction))
            }
            return out
        }

        // Low-confidence / gibberish word (e.g. "asdfgh", "xzqwp"): do NOT auto-replace on Space!
        var out: [TextSuggestion] = [TextSuggestion(text: word, kind: .literal)]
        // With the neural model, a word still being typed ("alm", "remi") is more often a prefix than a typo: its
        // best completion comes before the (low-confidence) corrections. Display order only; nothing is applied.
        if activeNeuralDistribution != nil || profile.hasFreeSpelling, let comp = completionList.first {
            out.append(TextSuggestion(text: comp, kind: .prediction))
        }
        for cand in ranked.prefix(2) where cand.cost <= gate + 0.6 && out.count < 3 && !out.contains(where: { $0.text == cand.text }) {
            out.append(TextSuggestion(text: cand.text, kind: .prediction))
        }
        for comp in completionList where out.count < 3 && !out.contains(where: { $0.text == comp }) {
            out.append(TextSuggestion(text: comp, kind: .prediction))
        }
        return distinctSpellings(Array(out.prefix(3)))
    }

    private func validWordSuggestions(for word: String, lower: String, completions: [String], isCapsLock: Bool) -> [TextSuggestion] {
        var out: [TextSuggestion] = [TextSuggestion(text: word, kind: .literal)]
        // Offer soft contraction alternative (e.g. "were" -> "we're", "its" -> "it's") as non-forced prediction
        if english, let soft = Self.softContractionAlternatives[lower] {
            let formatted = matchCase(of: word, onto: soft, preserveProperI: false, isCapsLock: isCapsLock)
            if formatted != word {
                out.append(TextSuggestion(text: formatted, kind: .prediction))
            }
        }
        for comp in completions where out.count < 3 && !out.contains(where: { $0.text == comp }) {
            out.append(TextSuggestion(text: comp, kind: .prediction))
        }
        return Array(out.prefix(3))
    }

    /// A correctly spelled word of another language whose other spellings differ only in accents ("esta" / "está",
    /// "ou" / "où", "si" / "sí"): they are offered in the bar, nothing is forced (a word typed without its accents
    /// that ISN'T a word, "cafe", is corrected by the decoder: `AutocorrectDecoder.accentRestoreCost`). A German noun
    /// typed lower case ("haus") gets its capital, which its model's display form carries.
    /// How much likelier (nats, in context) an accented spelling must be than the typed plain one to be applied.
    nonisolated(unsafe) static var contextAccentMarginNats = 3.0

    private func accentRestoration(for word: String, lower: String, context ctx: AutocorrectDecoder.Context,
                                   isIgnored: Bool, completions: [String]) -> [TextSuggestion]? {
        guard let lm = languageModel, let decoder, let id = lm.wordID(lower) else { return nil }
        var out: [TextSuggestion] = [TextSuggestion(text: word, kind: .literal)]
        let display = lm.displayForm(of: id)
        if profile.capitalizesNouns, !isIgnored, word.first?.isLowercase == true, display.first?.isUppercase == true,
           display.lowercased() == word.lowercased() {
            out.append(TextSuggestion(text: display, kind: .autocorrect))
        }
        // The other spellings of the same plain letters, likeliest here first.
        let plain = FoldedText.decoderKey(lower)
        let found = decoder.corrections(typed: lower, taps: nil, context: ctx, maxCost: AutocorrectDecoder.accentChangeCost + 0.01,
                                        limit: 6)
            .filter { $0.word != lower && FoldedText.decoderKey($0.word) == plain }
        let variants = found.map { matchCase(of: word, onto: $0.display, preserveProperI: false, isCapsLock: false) }
        // Typed without accents and the context clearly wants an accented spelling ("ella esta" → "está", "você
        // nao": the model's context odds beat the typed spelling by `contextAccentMarginNats`): that spelling is
        // applied on space, as W5a's evaluation found the model right ~95% of the time on such folds.
        if out.count == 1, !isIgnored, !FoldedText.hasAccent(word), let best = found.max(by: { $0.logProb < $1.logProb }),
           let typedLP = decoder.contextLogProb(lower, context: ctx), ctx != .none,
           best.logProb - typedLP >= Self.contextAccentMarginNats {
            out.append(TextSuggestion(text: matchCase(of: word, onto: best.display, preserveProperI: false, isCapsLock: false),
                                      kind: .autocorrect))
        }
        for v in variants where out.count < 3 && !out.contains(where: { $0.text == v }) {
            out.append(TextSuggestion(text: v, kind: .prediction))
        }
        guard out.count > 1 else { return nil }
        for comp in completions where out.count < 3 && !out.contains(where: { $0.text == comp }) {
            out.append(TextSuggestion(text: comp, kind: .prediction))
        }
        return Array(out.prefix(3))
    }

    private func isCapitalizedMidSentence(_ word: String, context ctx: AutocorrectDecoder.Context) -> Bool {
        guard let first = word.first, first.isUppercase else { return false }
        // German capitalises every noun: a capital mid-sentence isn't a name there.
        if profile.capitalizesNouns { return false }
        let isAllCaps = word.count >= 2 && word == word.uppercased()
        if isAllCaps { return false }
        let atSentenceStart = ctx.prev1 == nil && ctx.startsSentence
        return !atSentenceStart
    }

    // MARK: - Completions

    /// Context-ranked completions (display forms, case-matched to the typed word), excluding `excluding`.
    private func completions(
        for word: String,
        context ctx: AutocorrectDecoder.Context,
        excluding: [String],
        analysis: AutocorrectDecoder.WordAnalysis? = nil
    ) -> [String] {
        let lower = wordKey(word)
        let excludedLower = Set(excluding.map { wordKey($0) })
        var seen = excludedLower
        var out: [String] = []

        let raw: [AutocorrectDecoder.Completion]
        if let analysis {
            raw = analysis.completions
        } else if let decoder {
            raw = decoder.completions(prefix: lower, context: ctx, limit: decoder.completionLimit)
        } else {
            raw = []
        }
        var scored: [(display: String, logProb: Double)]
        if let dist = activeNeuralDistribution, let mixed = neuralCompletions(prefix: lower, context: ctx, distribution: dist, ngram: raw) {
            scored = mixed
        } else {
            scored = raw.map { ($0.display, $0.logProb) }
        }
        // Personal vocabulary (learned words, contacts) completes too.
        for w in learnedWords.union(lexiconWords) where w.count > lower.count && w.hasPrefix(lower) {
            scored.append((w, -9.0))
        }
        scored.sort { $0.logProb > $1.logProb }
        if profile.hasFreeSpelling {
            // Each word once, never one the bar already shows, in the user's spelling; then the endings the model lacks in
            // the spelling being typed.
            let shown = Set(excluding.map(TeluguSpelling.offerKey))
            var words = distinctSpellings(scored.map(\.display), prefix: lower)
            if languageModel?.contains(lower) == true || profile.letters?.looksTelugu(lower) == true {
                words = distinctSpellings(words + TeluguSpelling.otherEndings(of: lower))
            }
            return words.filter { !shown.contains(TeluguSpelling.offerKey($0)) }.prefix(3)
                .map { matchCase(of: word, onto: $0, preserveProperI: false, isCapsLock: false) }
        }
        for item in scored {
            let key = wordKey(item.display)
            guard seen.insert(key).inserted else { continue }
            out.append(matchCase(of: word, onto: item.display, preserveProperI: item.display.hasPrefix("I'"), isCapsLock: false))
            if out.count >= 3 { break }
        }
        return out
    }

    /// Third-slot alternative for rule-based corrections: a completion first, then a decoder correction.
    private func secondaryAlternative(
        for word: String,
        context ctx: AutocorrectDecoder.Context,
        excluding: [String],
        isCapsLock: Bool
    ) -> String? {
        if let comp = completions(for: word, context: ctx, excluding: excluding).first {
            return comp
        }
        let excludedLower = Set(excluding.map { wordKey($0) })
        guard let analysis = analysis(for: wordKey(word), context: ctx) else { return nil }
        for cand in analysis.ranked where !cand.isSplit && !excludedLower.contains(cand.word) {
            return matchCase(of: word, onto: cand.display, preserveProperI: false, isCapsLock: isCapsLock)
        }
        return nil
    }

    // MARK: - Neural next-word model (predictions only; autocorrect never reads it)

    /// Interpolation weight of the neural model: P(w) = λ·P_neural(w) + (1 − λ)·P_ngram(w). Words outside the
    /// model's 16k vocabulary get only the n-gram term. Tuned on the bench's 40 sentences + the replay dev set.
    nonisolated(unsafe) static var neuralWeight = 0.7
    /// Forces the neural model on or off (tests, benchmarks); nil follows `NeuralPredictor.isEnabled`.
    nonisolated(unsafe) static var neuralOverride: Bool?
    /// Tests and benchmarks: compute a missing distribution inline in `suggestions` (the keyboard never blocks on it;
    /// `computeSuggestionsAsync` runs the pass off main first).
    nonisolated(unsafe) static var neuralSynchronous = ProcessInfo.processInfo.environment["NEURAL_PREDICTOR_SYNC"] == "1"

    /// Whether a word's analysis should also search its close vocabulary neighbours: only the real-word rescorer's
    /// left-context path reads them, and only with the neural model on (`neuralRealWordCorrection`).
    private var wantsRealWordAlternatives: Bool { RealWordRescorer.enabled && activeNeural != nil }

    /// The neural predictor when it is switched on and bundled (never in privacy mode).
    var activeNeural: NeuralPredictor? {
        guard english, !isPrivate, languageModel != nil, Self.neuralOverride ?? NeuralPredictor.isEnabled else { return nil }
        let neural = NeuralPredictor.shared
        return neural.isAvailable ? neural : nil
    }

    /// The distribution for the refresh in progress (set by `suggestions` for its duration).
    private var activeNeuralDistribution: NeuralPredictor.Distribution?
    /// Tokens of the last sentence text seen (the context only changes at word boundaries).
    private var neuralTokenCache: (text: String, tokens: [Int32])?

    /// Model tokens of the current sentence before `activeWord` (the last `NeuralPredictor.maxContext`): kbdict words
    /// the model knows, `<unk>` for other words, digits and symbols, and commas.
    func neuralContext(before context: String?, activeWord: String) -> [Int32]? {
        guard let neural = activeNeural, let lm = languageModel else { return nil }
        var text = Substring((context ?? "").suffix(240))
        if !activeWord.isEmpty, text.hasSuffix(activeWord) { text = text.dropLast(activeWord.count) }
        if let end = text.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" || $0 == "\n" }) {
            text = text[text.index(after: end)...]
        }
        let sentence = String(text)
        if let cached = neuralTokenCache, cached.text == sentence { return cached.tokens }
        var tokens: [Int32] = []
        var word = ""
        var junk = false
        func flush() {
            if junk {
                tokens.append(NeuralPredictor.unk)
            } else if !word.isEmpty {
                if let id = lm.wordID(wordKey(word)), let m = neural.modelID(kbdictID: id) {
                    tokens.append(Int32(m))
                } else {
                    tokens.append(NeuralPredictor.unk)
                }
            }
            word = ""
            junk = false
        }
        for ch in sentence {
            if Self.isWordChar(ch) {
                word.append(ch)
            } else if ch == " " || ch == "\t" {
                flush()
            } else if ch == "," {
                flush()
                if let last = tokens.last, last != NeuralPredictor.comma { tokens.append(NeuralPredictor.comma) }
            } else {
                junk = true
            }
        }
        flush()
        if tokens.count > NeuralPredictor.maxContext { tokens = Array(tokens.suffix(NeuralPredictor.maxContext)) }
        neuralTokenCache = (sentence, tokens)
        return tokens
    }

    /// Tests (the live-timing prediction replay): blocks until the off-main analysis and the neural pass queued so
    /// far have finished. Their main-thread completions still need the main run loop.
    func waitForBackgroundWork() {
        backgroundWorker.waitUntilIdle()
        NeuralPredictor.shared.waitUntilIdle()
    }

    /// Whether a word boundary refreshed synchronously (a space, a bar pick, punctuation: the view model's
    /// `refreshSuggestionsImmediate`) also starts the model's pass for it. On by default. Without it the bar after a
    /// space kept the n-gram's words until the next letter's refresh asked for the pass. The typing replay turns it
    /// off (see `TypingReplayTests.setUp`).
    nonisolated(unsafe) static var boundaryPrefetch = true

    /// Starts the model's pass for the boundary before the cursor when it isn't cached yet, and calls `completion`
    /// on main once the distribution is ready. Returns whether a pass was started. Off main: the pass itself.
    @discardableResult
    func prefetchNeuralBoundary(contextBefore context: String?, completion: @escaping @MainActor () -> Void) -> Bool {
        guard Self.boundaryPrefetch, let neural = activeNeural, neural.loadState == .loaded else { return false }
        let word = currentWord(before: context)
        guard word.isEmpty, let tokens = neuralContext(before: context, activeWord: word),
              neural.cachedDistribution(for: tokens) == nil else { return false }
        neural.request(tokens) { dist in
            guard dist != nil else { return }
            Task { @MainActor in completion() }
        }
        return true
    }

    /// The cached distribution for this context (computed inline only when `neuralSynchronous`).
    private func neuralDistribution(before context: String?, activeWord: String) -> NeuralPredictor.Distribution? {
        guard let neural = activeNeural, let tokens = neuralContext(before: context, activeWord: activeWord) else { return nil }
        if let hit = neural.cachedDistribution(for: tokens) { return hit }
        return Self.neuralSynchronous ? neural.computeNow(tokens) : nil
    }

    // Experiment knobs (set by tests only).
    nonisolated(unsafe) static var neuralMixLogLinear = false
    /// λ by the n-gram's longest stored context (index = order 1...4); nil = `neuralWeight` everywhere.
    nonisolated(unsafe) static var neuralWeightByOrder: [Double]?
    /// λ += slope · (ref − H(neural)), clamped to [0.05, 0.98].
    nonisolated(unsafe) static var neuralEntropySlope = 0.0
    nonisolated(unsafe) static var neuralEntropyRef = 5.0
    /// 0 = personal pairs first (shipped), 1 = off, 2 = mixed into the score.
    nonisolated(unsafe) static var personalNextMode = 0
    nonisolated(unsafe) static var personalNextMu = 0.3
    nonisolated(unsafe) static var neuralPoolTop = 24
    nonisolated(unsafe) static var ngramPoolNext = 8
    /// Nats taken off one-letter next words ("I", "a") between words.
    nonisolated(unsafe) static var oneLetterPenalty = 0.0

    /// The neural weight for one context.
    private func neuralLambda(_ dist: NeuralPredictor.Distribution, context ctx: AutocorrectDecoder.Context) -> Double {
        var lambda = Self.neuralWeight
        if let byOrder = Self.neuralWeightByOrder, let lm = languageModel, let decoder {
            let r = lm.rows(for: decoder.ngramContext(ctx))
            let order = r.r4 >= 0 ? 4 : r.r3 >= 0 ? 3 : r.h1 >= 0 ? 2 : 1
            lambda = byOrder[min(order, byOrder.count - 1)]
        }
        if Self.neuralEntropySlope != 0 {
            lambda = min(0.98, max(0.05, lambda + Self.neuralEntropySlope * (Self.neuralEntropyRef - Double(dist.entropy))))
        }
        return lambda
    }

    /// ln(λ·P_neural + (1 − λ)·P_ngram), both given as natural logs (nil: no such term).
    private static func mixedLogProb(neural: Float?, ngram: Double?, lambda: Double = neuralWeight) -> Double {
        if neuralMixLogLinear {
            // Geometric mix (unnormalised; ranking within one context only). A missing term counts as very unlikely.
            let ln = neural.map(Double.init) ?? -14
            let lg = ngram ?? -14
            return lambda * ln + (1 - lambda) * lg
        }
        let pn = neural.map { Double(expf($0)) } ?? 0
        let pg = ngram.map { exp($0) } ?? 0
        let p = lambda * pn + (1 - lambda) * pg
        return p > 0 ? log(p) : -50
    }

    /// Next words after a boundary: the model's best words and the n-gram's, ranked by the mixture.
    private func neuralNextWords(_ dist: NeuralPredictor.Distribution, context ctx: AutocorrectDecoder.Context, limit: Int) -> [String] {
        guard let neural = activeNeural, let lm = languageModel, let decoder else { return [] }
        let sentenceStart = ctx.prev1 == nil && ctx.startsSentence
        // At a sentence start the n-gram's rows are news-register; the model alone ranks the first word.
        let useNgram = ctx.prev1 != nil
        let lambda = useNgram ? neuralLambda(dist, context: ctx) : 1
        var pool: [Int: Double] = [:]
        for m in dist.top.prefix(Self.neuralPoolTop) {
            let id = neural.kbdictID(modelID: Int(m))
            guard !lm.isOffensive(id: id) else { continue }
            pool[id] = useNgram ? Self.mixedLogProb(neural: dist.logProb(Int(m)),
                                                    ngram: decoder.contextLogProb(id: id, context: ctx), lambda: lambda)
                : Double(dist.logProb(Int(m)))
        }
        if useNgram {
            let ngramNext = decoder.nextWords(context: ctx, limit: Self.ngramPoolNext).compactMap { lm.wordID(wordKey($0)) }
            for id in ngramNext where pool[id] == nil && !lm.isOffensive(id: id) {
                pool[id] = Self.mixedLogProb(neural: neural.modelID(kbdictID: id).map { dist.logProb($0) },
                                             ngram: decoder.contextLogProb(id: id, context: ctx), lambda: lambda)
            }
        }
        if Self.personalNextMode == 2, !isPrivate, let prev = ctx.prev1 {
            // Personal pairs as a cache component: P = (1 − μ)·P_mix + μ·c(prev, w) / Σ c(prev, ·).
            let counts = personal.nextCounts(after: prev)
            let total = Double(counts.values.reduce(0, +))
            let mu = Self.personalNextMu
            if total > 0 {
                var ids = Set(pool.keys)
                for (w, _) in counts { if let id = lm.wordID(w), !lm.isOffensive(id: id) { ids.insert(id) } }
                for id in ids {
                    let base = pool[id] ?? Self.mixedLogProb(neural: neural.modelID(kbdictID: id).map { dist.logProb($0) },
                                                             ngram: decoder.contextLogProb(id: id, context: ctx), lambda: lambda)
                    let c = Double(counts[lm.key(of: id)] ?? 0)
                    pool[id] = log((1 - mu) * exp(base) + mu * c / total)
                }
            }
        }
        if Self.oneLetterPenalty > 0 {
            for (id, lp) in pool where lm.key(of: id).count == 1 { pool[id] = lp - Self.oneLetterPenalty }
        }
        return pool.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
            .prefix(limit)
            .map { entry in
                let display = lm.displayForm(of: entry.key)
                guard sentenceStart, let first = display.first, first.isLowercase else { return display }
                return first.uppercased() + display.dropFirst()
            }
    }

    /// Completions of the typed prefix ranked by the mixture: the n-gram's pool plus the model's best words in the
    /// prefix's id range (a contiguous slice of the cached log-probabilities; no inference per keystroke).
    private func neuralCompletions(prefix lower: String, context ctx: AutocorrectDecoder.Context,
                                   distribution dist: NeuralPredictor.Distribution,
                                   ngram raw: [AutocorrectDecoder.Completion]) -> [(display: String, logProb: Double)]? {
        guard ctx != .none, let neural = activeNeural, let lm = languageModel, let decoder,
              let key = lm.lookupKey(for: lower), !key.isEmpty else { return nil }
        let lambda = neuralLambda(dist, context: ctx)
        var pool: [Int: (display: String, logProb: Double)] = [:]
        for c in raw {
            guard let id = lm.wordID(c.word) else { continue }
            pool[id] = (c.display, Self.mixedLogProb(neural: neural.modelID(kbdictID: id).map { dist.logProb($0) }, ngram: c.logProb,
                                                     lambda: lambda))
        }
        let range = neural.modelRange(kbdictRange: lm.idRange(prefix: key))
        var best: [(lp: Float, m: Int)] = []
        for m in range {
            let lp = dist.logProbs[m]
            if best.count < 6 || lp > best[best.count - 1].lp {
                let at = best.firstIndex { $0.lp < lp } ?? best.count
                best.insert((lp, m), at: at)
                if best.count > 6 { best.removeLast() }
            }
        }
        for (lp, m) in best {
            let id = neural.kbdictID(modelID: m)
            guard pool[id] == nil, !lm.isOffensive(id: id) else { continue }
            pool[id] = (lm.displayForm(of: id), Self.mixedLogProb(neural: lp, ngram: decoder.contextLogProb(id: id, context: ctx),
                                                                  lambda: lambda))
        }
        return pool.values.sorted { $0.logProb > $1.logProb || ($0.logProb == $1.logProb && $0.display < $1.display) }
    }

    // MARK: - Retroactive Multi-Word Correction

    /// Records a word the view model just committed (space / punctuation / bar pick). `locked` words (picked from
    /// the bar, reverted) are never changed retroactively. Non-space triggers break the context window.
    func noteCommittedWord(typed: String, inserted: String, taps: [[Character: Double]]?, locked: Bool, trigger: String) {
        guard !isPrivate else { return }
        guard !typed.isEmpty || !inserted.isEmpty else { return }
        // A two-word reading of one typed token ("thisbis" → "this is") enters the look-back window as both words,
        // each with its own typed letters and taps, so the next commit can still revise the second one.
        if !locked, inserted.split(separator: " ").count == 2, !typed.contains(" "),
           let halves = typedHalves(of: typed, taps: taps, reading: inserted) {
            committedWords.append(CommittedWord(typed: halves.left, inserted: halves.leftWord, taps: halves.leftTaps, locked: false))
            committedWords.append(CommittedWord(typed: halves.right, inserted: halves.rightWord, taps: halves.rightTaps, locked: false))
        } else {
            committedWords.append(CommittedWord(typed: typed, inserted: inserted, taps: taps, locked: locked))
        }
        if committedWords.count > 3 { committedWords.removeFirst(committedWords.count - 3) }
        if trigger != " " { committedWords.removeAll() }
    }

    /// Where a typed token splits into the two words of `reading`: the boundary (a skipped space, or one tap that
    /// was the space) whose halves are cheapest to edit into the two words.
    func typedHalves(of typed: String, taps: [[Character: Double]]?, reading: String)
        -> (left: String, right: String, leftWord: String, rightWord: String,
            leftTaps: [[Character: Double]]?, rightTaps: [[Character: Double]]?)? {
        let words = reading.split(separator: " ").map(String.init)
        let chars = Array(typed)
        guard words.count == 2, chars.count >= 2 else { return nil }
        let aligned = taps?.count == chars.count ? taps : nil
        let l = words[0].lowercased(), r = words[1].lowercased()
        var best: (cost: Double, b: Int, skip: Int)?
        for b in 1..<chars.count {
            for skip in 0...1 where b + skip < chars.count {
                let left = String(chars[..<b]).lowercased(), right = String(chars[(b + skip)...]).lowercased()
                let cost = qwertyEditCost(from: left, to: l) + qwertyEditCost(from: right, to: r) + Double(skip) * 0.3
                if best == nil || cost < best!.cost { best = (cost, b, skip) }
            }
        }
        guard let best else { return nil }
        let rs = best.b + best.skip
        return (String(chars[..<best.b]), String(chars[rs...]), words[0], words[1],
                aligned.map { Array($0[..<best.b]) }, aligned.map { Array($0[rs...]) })
    }

    func clearCommittedWords() {
        committedWords.removeAll()
    }

    /// Updates the window after `fix` was applied while committing the word `currentTyped`. The earlier word is
    /// locked (it is never revised twice); the current word stays open for the next commit's look-back.
    func didApplyRetroactiveCorrection(_ fix: RetroactiveCorrection, currentTyped: String,
                                       taps: [[Character: Double]]?, trigger: String) {
        guard let last = committedWords.popLast() else { return }
        if let previous = fix.previousFinal {
            committedWords.append(CommittedWord(typed: last.typed, inserted: previous, taps: last.taps, locked: true))
            noteCommittedWord(typed: currentTyped, inserted: fix.currentFinal, taps: taps, locked: false, trigger: trigger)
        } else {
            noteCommittedWord(typed: last.typed + currentTyped, inserted: fix.replacement, taps: nil, locked: true, trigger: trigger)
        }
    }

    // MARK: Joint decision of the previous word and this one (docs/research/multi-word-autocorrect.md, Stage 2)

    /// Margins in nats (Hex's decoder rule): how much better a changed pair must score than keeping what is shown.
    /// Replacing a non-word needs a little evidence, replacing a correctly spelled word a lot; changing a word the
    /// user has already moved past costs `jointAgePenaltyNats` more.
    nonisolated(unsafe) static var jointNonWordMarginNats = 2.0
    nonisolated(unsafe) static var jointRealWordMarginNats = 2.5
    nonisolated(unsafe) static var jointAgePenaltyNats = 0.5
    /// A correctly spelled earlier word is only replaced by a one-slip edit (channel units).
    nonisolated(unsafe) static var jointRealWordMaxChannel = 0.75
    /// How far past the space bar's length gate the earlier word's candidate search reaches (channel units). The
    /// pair's evidence decides; edits past the space bar's own cap also need an observed pair.
    nonisolated(unsafe) static var jointCandidateSlack = 1.2
    /// Absolute cap on that search (the trie search grows quickly with its cost bound; long words need it most).
    nonisolated(unsafe) static var jointMaxSearchCost = 2.1
    nonisolated(unsafe) static var jointDecisionEnabled = true

    static func jointSearchCost(forLength length: Int) -> Double {
        min(AutocorrectDecoder.maxAutocorrectCost(forLength: length) + jointCandidateSlack, jointMaxSearchCost)
    }
    /// The earlier word's candidate search budget. A vocabulary word only ever yields readings within
    /// `jointRealWordMaxChannel`, so its search stops there (the trie walk grows steeply with its budget, and on a
    /// space that found nothing prefetched it runs on main).
    private static func retroSearchCost(typed: String, lm: LanguageModel) -> Double {
        let cost = jointSearchCost(forLength: typed.count)
        return lm.contains(typed) ? min(cost, jointRealWordChannelCap) : cost
    }
    /// Largest edit from a correctly spelled earlier word (the real-word rescorer's when it is on).
    private static var jointRealWordChannelCap: Double {
        RealWordRescorer.enabled ? RealWordRescorer.maxChannel : jointRealWordMaxChannel
    }
    /// Tests: receives a dump of each joint decision's score table.
    nonisolated(unsafe) static var jointDebug: ((String) -> Void)?
    /// Longest edit a joint fix may make (characters deleted or inserted before the trigger).
    nonisolated(unsafe) static var maxJointEditSpan = 48
    /// Current-word readings scored per pair (with the previous word's `retroCandidateLimit`: at most ~10 × 10 pairs).
    private static let jointCurrentCandidateLimit = 8
    /// Two-word readings of either word scored per pair.
    private static let jointSplitReadings = 2

    private static func wantsRetroSplits(typed: String, inserted: String, lm: LanguageModel) -> Bool {
        typed.count >= 3 && inserted == typed && !lm.contains(typed)
    }

    /// Before committing the word being typed, decide it together with the previous word and return a fix for the
    /// pair when that clearly beats what is shown ("tye cat" → "the cat", "wnet ot" → "went to"), or merge a word
    /// split by a stray space ("th e" → "the"). Only when `contextBefore` still ends with exactly what we inserted,
    /// one space, and the typed word; never across punctuation or a sentence end; never for locked (picked), learned,
    /// reverted, contact or capitalised-mid-sentence words. The current word keeps its own rules: when the previous
    /// word changes, its correction is re-decided by the normal pipeline with the new left context.
    func retroactiveCorrection(contextBefore: String, currentTyped: String, currentFinal: String,
                               currentTaps: [[Character: Double]]? = nil, contextAfter: String? = nil,
                               isCapsLock: Bool = false) -> RetroactiveCorrection? {
        guard let lm = languageModel, let decoder, !currentTyped.isEmpty,
              currentTyped.allSatisfy(Self.isWordChar), contextBefore.hasSuffix(currentTyped) else { return nil }
        var before = String(contextBefore.dropLast(currentTyped.count))
        guard before.hasSuffix(" "), !before.hasSuffix("  ") else { return nil }
        before.removeLast()

        // Drop window entries that no longer match the document (cursor moved, text edited).
        while let last = committedWords.last, !before.hasSuffix(last.inserted) {
            committedWords.removeLast()
        }
        guard let w1 = committedWords.last, !w1.locked, !w1.inserted.isEmpty, !w1.inserted.contains(" "),
              !w1.typed.isEmpty, w1.typed.allSatisfy(Self.isWordChar), w1.inserted.allSatisfy(Self.isWordChar) else { return nil }
        let x = String(before.dropLast(w1.inserted.count))
        if let ch = x.last {
            guard ch == " " || ch == "\n" || ch == "\t" else { return nil }
        }
        let trimmedX = x.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        if let ch = trimmedX.last, ch.isNumber || "@#/\\:_-".contains(ch) { return nil }

        let typed1 = wordKey(w1.typed)
        let inserted1 = wordKey(w1.inserted)
        let typed2 = wordKey(currentTyped)
        for w in [typed1, inserted1] where sessionIgnoredWords.contains(w) || learnedWords.contains(w) || isLexiconOrSwiped(w) {
            return nil
        }
        let ctx0 = decodeContext(before: x, activeWord: "")
        let atStart = ctx0.prev1 == nil && ctx0.startsSentence
        if w1.typed.first?.isUppercase == true && !atStart { return nil }
        if w1.typed.count >= 2 && w1.typed == w1.typed.uppercased() { return nil }
        let spanDelete = w1.inserted.count + 1 + currentTyped.count
        guard spanDelete <= Self.maxJointEditSpan else { return nil }

        // 0. A space tap that was a letter of one word: "a out" → "about", "fi e" → "five" (when that space landed
        //    close enough to the bottom letter row; it also covers the extra-space merge below for those taps).
        if let fix = spaceMerge(w1: w1, ctx0: ctx0, typed1: typed1, inserted1: inserted1, typed2: typed2,
                                currentTyped: currentTyped, currentFinal: currentFinal, currentTaps: currentTaps,
                                spanDelete: spanDelete, lm: lm, decoder: decoder) {
            return fix
        }

        // 1. Extra space: "th e" → "the", "wh ich" → "which". Both TYPED pieces must be non-words; either may
        //    have been autocorrected on its own ("wh" → "who"), the merge wins.
        func isFragment(_ s: String) -> Bool {
            if s.count == 1 { return s != "a" && s != "i" }
            if lm.contains(s) || learnedWords.contains(s) || isLexiconOrSwiped(s) { return false }
            // UITextChecker accepts many short fragments ("th", "ing"); trust the vocabulary for those.
            return s.count <= 3 || !isValidDictionaryWord(s)
        }
        if isFragment(typed1), isFragment(typed2),
           let mergedID = lm.wordID(typed1 + typed2), !lm.isOffensive(id: mergedID) {
            let merged = matchCase(of: w1.typed, onto: lm.displayForm(of: mergedID), preserveProperI: false, isCapsLock: false)
            return RetroactiveCorrection(deleteCount: spanDelete, replacement: merged,
                                         original: w1.inserted + " " + currentTyped, previousFinal: nil,
                                         currentFinal: merged, changedWords: 1)
        }

        // 2. Joint decision over (previous word, this word). Either side may be a two-word reading of one typed token
        //    ("isthe cat" → "is the cat"; "teh catsat" → "the cat sat").
        guard Self.jointDecisionEnabled else { return nil }
        // A lone letter ("k", "u", "y") is re-read with the next word as evidence too ("k think" → "I think"); "a" and
        // "i" are words in their own right and stay.
        let loneLetter = typed1.count == 1
        if loneLetter {
            guard Self.singleLetterCorrectionEnabled, typed1 != "a", typed1 != "i",
                  typed1.first.map({ $0.isASCII && $0.isLetter }) == true else { return nil }
        }
        let final2 = wordKey(currentFinal)
        guard final2.split(separator: " ").count <= 2 else { return nil }
        let lambda = AutocorrectDecoder.lmWeight
        let oovNats = Self.literalOOVCost / lambda
        let backoff = Double(lm.backoffLogWeight)
        let shownID = lm.wordID(inserted1)
        // What kind of word the earlier slot holds: a correctly spelled word the user typed (or a rare word the
        // system dictionary knows), or a typo (left as typed, or shown as an earlier correction of it).
        // (`UITextChecker` accepts many short fragments, "jb", "th": trust the vocabulary for those.)
        let typed1IsWord = lm.contains(typed1) || (inserted1 == typed1 && typed1.count > 3 && isValidDictionaryWord(typed1))
        // A correctly spelled earlier word is the real-word rescorer's case (`RealWordRescorer`): its own margin, the
        // channel scaled by its weight, the typed word's taps priced like every other reading's, and the neural
        // model's view of the left context when its distribution is cached.
        let rescorer = typed1IsWord && RealWordRescorer.enabled && !loneLetter  // lone letters: `loneLiteral` and the short-word targets
        let realWordMargin = rescorer ? RealWordRescorer.jointMarginNats : Self.jointRealWordMarginNats
        let earlierMargin = (typed1IsWord ? realWordMargin : Self.jointNonWordMarginNats) + Self.jointAgePenaltyNats
        let channelNats = (rescorer ? RealWordRescorer.channelWeight : 1.0) / lambda

        // −ln P(word | left context) for the earlier word; a sentence start is the model's <s> context, so "food
        // luck" can become "good luck". The context is resolved once for every candidate.
        let baseContext = decoder.ngramContext(ctx0)
        let leftRows = lm.rows(for: baseContext)
        let leftNeural = rescorer ? activeNeural.flatMap { n in
            neuralContext(before: x, activeWord: "").flatMap { n.cachedDistribution(for: $0) }.map { (n, $0) }
        } : nil
        func leftNats(_ id: Int) -> Double {
            let ngram = Double(lm.logProb(id, rows: leftRows))
            guard let (neural, dist) = leftNeural else { return -ngram }
            return -Self.mixedLogProb(neural: neural.modelID(kbdictID: id).map { dist.logProb($0) }, ngram: ngram)
        }

        // Earlier-word readings: what is shown, plus the corrections of what was typed (searched off-main right
        // after that word was committed, see `prefetchRetroactiveCandidates`).
        // `id` is the reading's last word (the next word's context), `before` the word ahead of it in a two-word
        // reading (the next word's trigram context).
        struct Reading { let id: Int?; let display: String; let unary: Double; let channel: Double; var before: Int? = nil }
        var first: [Reading] = []
        let shownChannel = inserted1 == typed1 ? (rescorer ? qwertyEditCost(from: typed1, to: typed1, taps: w1.taps) : 0)
            : qwertyEditCost(from: typed1, to: inserted1, taps: w1.taps)
        // A lone letter left as typed scores as `singleLetterCorrection`'s literal does (a shorthand letter as its
        // word: "u" leads into the next word as "you").
        func loneLiteral() -> Reading {
            var unary = Self.singleLetterLiteralCost / lambda
            var id: Int?
            if let expansion = Self.letterShorthand[typed1], let eid = lm.wordID(expansion),
               Self.shorthandPenaltyNats + leftNats(eid) < unary {
                unary = Self.shorthandPenaltyNats + leftNats(eid)
                id = eid
            }
            return Reading(id: id, display: w1.typed, unary: unary, channel: 0)
        }
        let shown = loneLetter && inserted1 == typed1 ? loneLiteral()
            : Reading(id: shownID, display: w1.inserted,
                      unary: shownID.map { shownChannel * channelNats + leftNats($0) } ?? (typed1IsWord ? 15.0 : oovNats),
                      channel: shownChannel)
        first.append(shown)
        // A correctly spelled word the space bar already changed can still go back to what was typed (a lone
        // letter's literal is `loneLiteral`, below).
        if rescorer, !loneLetter, inserted1 != typed1, let typedID = lm.wordID(typed1) {
            let literalChannel = qwertyEditCost(from: typed1, to: typed1, taps: w1.taps)
            first.append(Reading(id: typedID, display: lm.displayForm(of: typedID),
                                 unary: literalChannel * channelNats + leftNats(typedID), channel: literalChannel))
        }
        if loneLetter {
            if inserted1 != typed1 { first.append(loneLiteral()) }
            for target in Self.shortWordTargets where target != typed1 && target != inserted1 {
                let channel = qwertyEditCost(from: typed1, to: target, taps: w1.taps)
                guard channel <= Self.singleLetterMaxChannel, let id = lm.wordID(target), !lm.isOffensive(id: id) else { continue }
                first.append(Reading(id: id, display: target == "i" ? "I" : target, unary: channel / lambda + leftNats(id),
                                     channel: channel))
            }
        }
        let gate = AutocorrectDecoder.maxAutocorrectCost(forLength: typed1.count)
        let retroKey = RetroCandidatesKey(typed: typed1, taps: w1.taps, context: ctx0, maxCost: Self.retroSearchCost(typed: typed1, lm: lm),
                                          splits: Self.wantsRetroSplits(typed: typed1, inserted: inserted1, lm: lm))
        let retroCandidates = loneLetter ? [] : retroPrefetch?.key == retroKey ? retroPrefetch!.candidates
            : Self.retroCandidates(retroKey, decoder: decoder)
        for cand in retroCandidates where cand.word != inserted1 && cand.word != typed1 && !cand.isSplit {
            guard let id = lm.wordID(cand.word) else { continue }
            if typed1IsWord && cand.channelCost > Self.jointRealWordChannelCap { continue }
            first.append(Reading(id: id, display: cand.display, unary: cand.channelCost * channelNats + leftNats(id),
                                 channel: cand.channelCost))
        }
        // A token left as typed may have been two words; the next word is more evidence ("isthe store").
        if !typed1IsWord {
            for cand in retroCandidates where cand.isSplit {
                let parts = cand.word.split(separator: " ").map(String.init)
                guard parts.count == 2, let a = lm.wordID(parts[0]), let b = lm.wordID(parts[1]) else { continue }
                let lpB = Double(lm.logProb(b, context: baseContext.appending(a)))
                first.append(Reading(id: b, display: cand.display,
                                     unary: cand.channelCost / lambda + leftNats(a) - lpB - AutocorrectDecoder.splitBonusNats,
                                     channel: cand.channelCost, before: a))
            }
        }
        guard first.count > 1 else { return nil }

        // Current-word readings: its own decision, the literal, and its corrections. A word the pipeline protects
        // (learned, a contact, a name, a rule's output) contributes only its decision.
        // The same context the space bar's own decision used (so its analysis is already cached).
        let ctx1Shown = decodeContext(before: contextBefore, activeWord: currentTyped)
        // `id` is the word the earlier reading must lead into; a two-word reading also pays for its second word
        // (`next`, after `id`).
        var second: [(id: Int?, channel: Double, next: Int?)] = []
        func addSecond(_ word: String, channel: Double) {
            let parts = word.split(separator: " ").map(String.init)
            if parts.count == 2 {
                guard let a = lm.wordID(parts[0]), let b = lm.wordID(parts[1]),
                      !second.contains(where: { $0.id == a && $0.next == b }) else { return }
                second.append((a, channel, b))
                return
            }
            let id = lm.wordID(word)
            if second.contains(where: { $0.id != nil && $0.id == id && $0.next == nil }) { return }
            second.append((id, channel, nil))
        }
        addSecond(final2, channel: final2 == typed2 ? 0 : (final2.contains(" ")
            ? (analysis(for: typed2, context: ctx1Shown)?.splits.first(where: { $0.word == final2 })?.channelCost ?? 1.0)
            : qwertyEditCost(from: typed2, to: final2, taps: currentTaps)))
        let currentProtected = sessionIgnoredWords.contains(typed2) || learnedWords.contains(typed2) ||
            isLexiconOrSwiped(typed2) || currentTyped.first?.isUppercase == true || Self.unconditionalFixes[typed2] != nil ||
            typed2.count < 2
        if !currentProtected {
            if final2 != typed2 { addSecond(typed2, channel: 0) }
            if !lm.contains(typed2), let analysis = analysis(for: typed2, context: ctx1Shown) {
                for cand in analysis.corrections.prefix(Self.jointCurrentCandidateLimit) where !cand.isSplit {
                    addSecond(cand.word, channel: cand.channelCost)
                }
                for cand in analysis.splits.prefix(Self.jointSplitReadings) {
                    addSecond(cand.word, channel: cand.channelCost)
                }
            }
        }

        // Pair cost in nats: channel₁ + channel₂ (as nats) − ln P(c₁ | ctx) − ln P(c₂ | ctx, c₁). A non-word literal
        // costs the flat out-of-vocabulary score and gives the next word no context.
        // ln P(c₂ | ctx, c₁) is the decoder's own model (the 4-gram backoff, <s> included), on word ids.
        let prev0ID = ctx0.prev1.flatMap { lm.wordID($0) }
        // Rows of each context a pair needs (the left context plus the reading's words), looked up once.
        var rowsCache: [LanguageModel.NGramContext: LanguageModel.Rows] = [:]
        func rows(_ c: LanguageModel.NGramContext) -> LanguageModel.Rows {
            if let cached = rowsCache[c] { return cached }
            let r = lm.rows(for: c)
            rowsCache[c] = r
            return r
        }
        func pairNats(_ r: Reading, _ s: (id: Int?, channel: Double, next: Int?)) -> Double {
            guard let id2 = s.id else { return r.unary + oovNats }
            var lp2: Double
            var after2: LanguageModel.NGramContext?
            if let id1 = r.id {
                var c = baseContext
                if let a = r.before { c = c.appending(a) }
                c = c.appending(id1)
                lp2 = Double(lm.logProb(id2, rows: rows(c)))
                after2 = c.appending(id2)
            } else {
                lp2 = Double(lm.logFrequency(id: id2)) + backoff
            }
            if let id3 = s.next {
                // A non-word earlier literal gives the split's first half no context; its second half still has the first.
                let c3 = after2 ?? LanguageModel.NGramContext.none.appending(id2)
                lp2 += Double(lm.logProb(id3, rows: rows(c3)))
                lp2 += AutocorrectDecoder.splitBonusNats
            }
            return r.unary + s.channel / lambda - lp2
        }

        var bestShown = Double.infinity
        var best: (r: Reading, s: (id: Int?, channel: Double, next: Int?), cost: Double)?
        for (i, r) in first.enumerated() {
            for s in second {
                let c = pairNats(r, s)
                if i == 0 { bestShown = min(bestShown, c) }
                if best == nil || c < best!.cost { best = (r, s, c) }
            }
        }
        if let debug = Self.jointDebug {
            let rows = first.map { r in
                "\(r.display)[u=\(String(format: "%.1f", r.unary)) ch=\(String(format: "%.2f", r.channel))]: " +
                    second.map { s in "\(s.id.map { lm.key(of: $0) } ?? "<oov>")=\(String(format: "%.1f", pairNats(r, s)))" }.joined(separator: " ")
            }
            debug("JOINT \(w1.typed)>\(w1.inserted) + \(currentTyped)>\(currentFinal) margin=\(earlierMargin)\n  " + rows.joined(separator: "\n  "))
        }
        guard let best, let bestID = best.r.id, best.r.id != shownID || shownID == nil,
              best.r.display != shown.display, bestShown - best.cost >= earlierMargin else { return nil }
        if lm.isOffensive(id: bestID) { return nil }
        // Replacing a real word also needs observed evidence on both sides ("I lobe you" → "I love you").
        if typed1IsWord {
            guard best.r.channel <= Self.jointRealWordChannelCap else { return nil }
            if let id2 = best.s.id, lm.bigramLogProb(prevID: bestID, wordID: id2) == nil { return nil }
            if !rescorer || RealWordRescorer.jointNeedsLeftBigram,
               let p0 = prev0ID, lm.bigramLogProb(prevID: p0, wordID: bestID) == nil { return nil }
        }
        // Two-letter tokens are often deliberate, and an edit bigger than the space bar would make on its own needs
        // the next word's support: only with an observed pair ("jb is" → "job is").
        if typed1.count <= 2 || best.r.channel > gate {
            guard let id2 = best.s.id, lm.bigramLogProb(prevID: bestID, wordID: id2) != nil else { return nil }
        }

        let corrected = matchCase(of: w1.typed, onto: best.r.display, preserveProperI: best.r.display.hasPrefix("I'"), isCapsLock: false)
        // The current word is re-decided by its own rules, now with the corrected word on its left. Its candidates
        // are re-ranked for the new context rather than searched again (keeps the space bar fast).
        let newContext = x + corrected + " " + currentTyped
        let newCtx = decodeContext(before: newContext, activeWord: currentTyped)
        let newKey = analysisKey(typed2, newCtx)
        if analysisCache[newKey] == nil, let old = analysisCache[analysisKey(typed2, ctx1Shown)] {
            storeAnalysis(decoder.rescored(old, typed: typed2, context: newCtx), forKey: newKey)
        }
        let newFinal = pendingAutocorrect(forContextBeforeInput: newContext, contextAfterInput: contextAfter,
                                          enabled: true, isCapsLock: isCapsLock)?.replacement ?? currentTyped
        let replacement = corrected + " " + newFinal
        guard replacement.count <= Self.maxJointEditSpan else { return nil }
        return RetroactiveCorrection(deleteCount: spanDelete, replacement: replacement,
                                     original: w1.typed + " " + currentTyped, previousFinal: corrected,
                                     currentFinal: newFinal, changedWords: 1 + (newFinal != currentTyped ? 1 : 0))
    }

    /// Call after a space committed a word (`contextBefore` = the text now before the cursor, ending in that word
    /// and the space). Starts the previous-word candidate search `retroactiveCorrection` needs on the NEXT space on a
    /// background queue; that call uses the result only if its inputs match exactly, else it searches itself, so
    /// corrections are identical either way.
    func prefetchRetroactiveCandidates(contextBefore: String?) {
        guard !isPrivate, let decoder, var before = contextBefore, before.hasSuffix(" "),
              let w1 = committedWords.last, !w1.locked, !w1.inserted.isEmpty else { return }
        before.removeLast()
        guard before.hasSuffix(w1.inserted) else { return }
        let x = String(before.dropLast(w1.inserted.count))
        let typed1 = wordKey(w1.typed)
        guard typed1.count >= 2 else { return }
        guard let lm = languageModel else { return }
        let key = RetroCandidatesKey(typed: typed1, taps: w1.taps, context: decodeContext(before: x, activeWord: ""),
                                     maxCost: Self.retroSearchCost(typed: typed1, lm: lm),
                                     splits: Self.wantsRetroSplits(typed: typed1, inserted: wordKey(w1.inserted), lm: lm))
        guard retroPrefetch?.key != key else { return }
        Self.retroQueue.async {
            let candidates = Self.retroCandidates(key, decoder: decoder)
            Task { @MainActor [weak self] in
                self?.retroPrefetch = (key, candidates)
            }
        }
    }

    // MARK: A space tap that was a letter (docs/research/space-merge-decoding.md)

    /// A thumb aimed at c, v, b, n or m lands on the space bar's top edge (or low on the key, where the grid gives
    /// it to space): one word comes out as two ("about" → "a out", "five" → "fi e"). The inverse of the decoder's
    /// letter-read-as-space split: at the next word boundary, the two pieces with that tap read as a letter are
    /// decoded as ONE token (typed₁ + letter + typed₂, each piece keeping its own typos) and the best one-word
    /// reading replaces both when it beats the two words on screen by `spaceMergeMarginNats`.
    nonisolated(unsafe) static var spaceMergeEnabled = true
    /// Price (channel units) of reading that space tap as the letter above it: base + slope × (space − best letter)
    /// tap log-likelihood, the mirror of the decoder's `spaceTapBaseCost` / `spaceTapSlope`. A tap costing more
    /// than `spaceMergeMaxTapCost` (well inside the space bar) opens no merge.
    nonisolated(unsafe) static var spaceMergeTapBaseCost = 0.20
    nonisolated(unsafe) static var spaceMergeTapSlope = 0.35
    nonisolated(unsafe) static var spaceMergeMaxTapCost = 1.5
    /// How much better (nats) the one-word reading must score than the pair on screen, and when both typed pieces
    /// are real words ("a out", "a other"). Tuned on dev400: a larger real-word margin (4) kept "a other" and
    /// "a out" split without saving a single false merge; the tap price and the guards below do that work.
    nonisolated(unsafe) static var spaceMergeMarginNats = 2.0
    nonisolated(unsafe) static var spaceMergeRealWordsMarginNats = 2.0
    /// Channel budget past the one-word length gate for the merged token (the tap's own price comes out of it).
    nonisolated(unsafe) static var spaceMergeChannelSlack = 0.0
    /// The merged word's own edits (beyond the tap) may cost at most this (channel units): a reading that needs a
    /// lot of editing is a guess ("cll her" → "cliche").
    nonisolated(unsafe) static var spaceMergeMaxChannel = 1.3
    /// How many letters the merged word may be shorter than the two pieces plus the tap: the tap must have been a
    /// letter of the word, not a stray key dropped with another ("room b" → "room", "a cat" typed "a ct" → "act").
    nonisolated(unsafe) static var spaceMergeMaxShortfall = 0
    private static let spaceMergeCandidateLimit = 4

    /// The merged token's decoder search, keyed exactly so a prefetched result is only used for the same inputs.
    struct SpaceMergeKey: Equatable, @unchecked Sendable {
        let typed: String
        let taps: [[Character: Double]]?
        let context: AutocorrectDecoder.Context
        let maxCost: Double
    }
    private var mergePrefetch: (key: SpaceMergeKey, candidates: [AutocorrectDecoder.Candidate])?
    /// The newest merge search asked for: an older one still queued is skipped (fast typing asks once a keystroke).
    private static let mergeLatest = MergeRequestBox()
    final class MergeRequestBox: @unchecked Sendable {
        private let lock = NSLock()
        private var key: SpaceMergeKey?
        func set(_ k: SpaceMergeKey) { lock.lock(); key = k; lock.unlock() }
        func isLatest(_ k: SpaceMergeKey) -> Bool { lock.lock(); defer { lock.unlock() }; return key == k }
    }

    /// The space tap after the word just committed (its `letterLogLikelihoods`, " " included), for the next word's
    /// merge check. Call right after a space committed a word.
    func noteSpaceTapAfterLastWord(_ geometry: [Character: Double]?) {
        guard !isPrivate, !committedWords.isEmpty else { return }
        committedWords[committedWords.count - 1].spaceTap = Self.spaceAsLetter(geometry) == nil ? nil : geometry
    }

    /// The merge reading of a space tap: its price (channel units), the letter it most likely was, and the tap's
    /// letter likelihoods (normalised over the letters, as a letter tap's are). nil for a tap far from the letters.
    static func spaceAsLetter(_ tap: [Character: Double]?) -> (cost: Double, letter: Character, letters: [Character: Double])? {
        guard spaceMergeEnabled, let tap, let space = tap[" "] else { return nil }
        var letters = tap
        letters[" "] = nil
        guard let best = letters.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }),
              best.key.isLetter else { return nil }
        let cost = spaceMergeTapBaseCost + spaceMergeTapSlope * max(0, space - best.value)
        guard cost <= spaceMergeMaxTapCost else { return nil }
        return (cost, best.key, letters)
    }

    /// typed₁ + letter + typed₂ as one token, with the space tap's letters in the slot (taps only when both pieces
    /// have theirs), and its search budget: the one-word length gate less the tap's price.
    private static func spaceMergeKey(typed1: String, taps1: [[Character: Double]]?, typed2: String,
                                      taps2: [[Character: Double]]?,
                                      slot: (cost: Double, letter: Character, letters: [Character: Double]),
                                      context: AutocorrectDecoder.Context) -> SpaceMergeKey? {
        let merged = typed1 + String(slot.letter) + typed2
        guard merged.count <= 24, merged.allSatisfy({ $0.isLetter }) else { return nil }
        let maxCost = AutocorrectDecoder.maxAutocorrectCost(forLength: merged.count) + spaceMergeChannelSlack - slot.cost
        guard maxCost > 0 else { return nil }
        var taps: [[Character: Double]]?
        if let t1 = taps1, t1.count == typed1.count, let t2 = taps2, t2.count == typed2.count {
            taps = t1 + [slot.letters] + t2
        }
        return SpaceMergeKey(typed: merged, taps: taps, context: context, maxCost: maxCost)
    }

    private static func spaceMergeCandidates(_ key: SpaceMergeKey, decoder: AutocorrectDecoder) -> [AutocorrectDecoder.Candidate] {
        decoder.corrections(typed: key.typed, taps: key.taps, context: key.context, maxCost: key.maxCost,
                            limit: spaceMergeCandidateLimit)
    }

    /// Step 0 of `retroactiveCorrection`: merge the earlier word and this one across a space tap that was a letter.
    private func spaceMerge(w1: CommittedWord, ctx0: AutocorrectDecoder.Context, typed1: String, inserted1: String,
                            typed2: String, currentTyped: String, currentFinal: String,
                            currentTaps: [[Character: Double]]?, spanDelete: Int,
                            lm: LanguageModel, decoder: AutocorrectDecoder) -> RetroactiveCorrection? {
        guard let slot = Self.spaceAsLetter(w1.spaceTap), currentTyped.allSatisfy({ $0.isLetter }),
              w1.typed.allSatisfy({ $0.isLetter }) else { return nil }
        // A protected current word (kept, learned, a contact, a capitalised name) stays as typed.
        if sessionIgnoredWords.contains(typed2) || learnedWords.contains(typed2) || isLexiconOrSwiped(typed2) ||
            currentTyped.first?.isUppercase == true { return nil }
        guard let key = Self.spaceMergeKey(typed1: typed1, taps1: w1.taps, typed2: typed2, taps2: currentTaps,
                                           slot: slot, context: ctx0) else { return nil }
        let candidates = mergePrefetch?.key == key ? mergePrefetch!.candidates : Self.spaceMergeCandidates(key, decoder: decoder)
        let minLength = key.typed.count - Self.spaceMergeMaxShortfall
        guard let best = candidates.first(where: { $0.word.count >= minLength && $0.channelCost <= Self.spaceMergeMaxChannel })
        else { return nil }

        // The pair on screen (the earlier word as shown, this word as it would commit or as typed), scored the way
        // the joint decision scores a pair: channel (as nats) − ln P(w₁ | ctx) − ln P(w₂ | ctx, w₁).
        let lambda = AutocorrectDecoder.lmWeight
        let oovNats = Self.literalOOVCost / lambda
        let baseContext = decoder.ngramContext(ctx0)
        let shownID = lm.wordID(inserted1)
        let typed1IsWord = lm.contains(typed1) || (inserted1 == typed1 && typed1.count > 3 && isValidDictionaryWord(typed1))
        let shownChannel = inserted1 == typed1 ? 0 : qwertyEditCost(from: typed1, to: inserted1, taps: w1.taps)
        let unary1 = shownID.map { shownChannel / lambda - Double(lm.logProb($0, context: baseContext)) }
            ?? (typed1IsWord ? 15.0 : oovNats)
        func secondNats(_ word: String, channel: Double) -> Double {
            let parts = word.split(separator: " ").map(String.init)
            guard let first = parts.first, let a = lm.wordID(first) else { return channel / lambda + oovNats }
            let c = shownID.map { baseContext.appending($0) }
            var nats = channel / lambda - (c.map { Double(lm.logProb(a, context: $0)) }
                ?? Double(lm.logFrequency(id: a)) + Double(lm.backoffLogWeight))
            if parts.count == 2 {
                guard let b = lm.wordID(parts[1]) else { return nats + oovNats }
                let cb = (c ?? LanguageModel.NGramContext.none).appending(a)
                nats += -Double(lm.logProb(b, context: cb)) - AutocorrectDecoder.splitBonusNats
            }
            return nats
        }
        let final2 = wordKey(currentFinal)
        let final2Channel = final2 == typed2 ? 0
            : (final2.contains(" ") ? 1.0 : qwertyEditCost(from: typed2, to: final2, taps: currentTaps))
        let pairNats = unary1 + min(secondNats(final2, channel: final2Channel), secondNats(typed2, channel: 0))
        let mergedNats = (best.channelCost + slot.cost) / lambda - best.logProb
        let bothWords = typed1IsWord && lm.contains(typed2)
        let margin = bothWords ? Self.spaceMergeRealWordsMarginNats : Self.spaceMergeMarginNats
        if let debug = Self.jointDebug {
            debug("MERGE \(w1.typed)>\(w1.inserted) + \(currentTyped)>\(currentFinal) slot=\(slot.letter) " +
                  "tap=\(String(format: "%.2f", slot.cost)) best=\(best.word) ch=\(String(format: "%.2f", best.channelCost)) " +
                  "merged=\(String(format: "%.1f", mergedNats)) pair=\(String(format: "%.1f", pairNats)) margin=\(margin)")
        }
        guard pairNats - mergedNats >= margin else { return nil }
        let merged = matchCase(of: w1.typed, onto: best.display, preserveProperI: false, isCapsLock: false)
        return RetroactiveCorrection(deleteCount: spanDelete, replacement: merged,
                                     original: w1.inserted + " " + currentTyped, previousFinal: nil,
                                     currentFinal: merged, changedWords: 1)
    }

    /// While the word after a merge-capable space is typed (`contextBefore` ends with the earlier word, one space and
    /// this word): search the merged token off-main, so the next space finds it ready. Same inputs as `spaceMerge`.
    func prefetchSpaceMerge(contextBefore: String?) {
        guard !isPrivate, let decoder, let context = contextBefore,
              let w1 = committedWords.last, !w1.locked, let slot = Self.spaceAsLetter(w1.spaceTap) else { return }
        let word = currentWord(before: context)
        guard !word.isEmpty, word.allSatisfy({ $0.isLetter }) else { return }
        var before = String(context.dropLast(word.count))
        guard before.hasSuffix(" "), !before.hasSuffix("  ") else { return }
        before.removeLast()
        guard before.hasSuffix(w1.inserted) else { return }
        let x = String(before.dropLast(w1.inserted.count))
        let typed2 = wordKey(word)
        guard let key = Self.spaceMergeKey(typed1: wordKey(w1.typed), taps1: w1.taps, typed2: typed2,
                                           taps2: tapGeometry(for: typed2), slot: slot,
                                           context: decodeContext(before: x, activeWord: "")),
              mergePrefetch?.key != key else { return }
        let latest = Self.mergeLatest
        latest.set(key)
        Self.retroQueue.async {
            guard latest.isLatest(key) else { return }
            let candidates = Self.spaceMergeCandidates(key, decoder: decoder)
            Task { @MainActor [weak self] in
                self?.mergePrefetch = (key, candidates)
            }
        }
    }

    // MARK: - QWERTY Channel Cost

    /// Weighted Damerau-Levenshtein distance using 2D QWERTY physical key distances.
    /// When `taps` (per-character spatial log-likelihoods of the ACTUAL touch points) are given, substitution
    /// costs come from where each tap really landed: a tap on the seam between `u` and `i` makes `u`->`i`
    /// nearly free, while a dead-center tap makes replacing that letter expensive. The decoder's trie search uses
    /// exactly these costs.
    /// Bilingual typing (`TypingLanguageEngine`): how well `candidate` reads the typed word here, in the decoder's units
    /// (edit cost from the taps + λ·−ln P(candidate | context)); nil when `candidate` isn't in this language's model.
    func readingScore(typed: String, candidate: String, contextBefore: String?) -> Double? {
        guard let decoder else { return nil }
        let typedKey = wordKey(typed), candidateKey = wordKey(candidate)
        let ctx = decodeContext(before: contextBefore, activeWord: typed)
        guard let lp = decoder.contextLogProb(candidateKey, context: ctx) else { return nil }
        // Accent-aware for the other languages ("manana" → "mañana" costs one accent).
        let channel = typedKey == candidateKey ? 0
            : qwertyEditCost(from: typedKey, to: candidateKey, taps: tapGeometry(for: typedKey))
        return channel + AutocorrectDecoder.lmWeight * -lp
    }

    /// Bilingual typing: ln P(word | the context before it) in this language's model, nil when it isn't a word here.
    func contextLogProb(of word: String, contextBefore: String?) -> Double? {
        guard let decoder else { return nil }
        let ctx = decodeContext(before: contextBefore, activeWord: "")
        return decoder.contextLogProb(wordKey(word), context: ctx)
    }

    /// Bilingual typing: the context-free ln P of `word` in this language's model (nil when it isn't a word here).
    func unigramLogProb(of word: String) -> Double? {
        languageModel?.logFrequency(word).map(Double.init)
    }

    /// Whether the language model has `word` (folded for a folding language).
    func modelContains(_ word: String) -> Bool { languageModel?.contains(word) ?? false }

    /// The model's written form of a word ("cafe" → "café", "haus" → "Haus"), nil when it isn't in the model.
    func displayForm(of word: String) -> String? {
        guard let lm = languageModel, let id = lm.wordID(word) else { return nil }
        return lm.displayForm(of: id)
    }

    func qwertyEditCost(from source: String, to target: String, taps: [[Character: Double]]? = nil) -> Double {
        guard profile.usesUnicodeKeys, !(source.utf8.allSatisfy { $0 < 0x80 } && target.utf8.allSatisfy { $0 < 0x80 }),
              let ps = FoldedText.decoderKey(source), let pt = FoldedText.decoderKey(target) else {
            return byteEditCost(from: source, to: target, taps: taps)
        }
        // Accented words: the edit on their plain letters (one for one, so taps stay aligned), plus the decoder's
        // accent costs (`AutocorrectDecoder.accentRestoreCost` / `accentChangeCost`).
        let plain = byteEditCost(from: String(decoding: ps, as: UTF8.self), to: String(decoding: pt, as: UTF8.self), taps: taps)
        var accents = 0.0
        if source.count == target.count {
            for (a, b) in zip(source.lowercased(), target.lowercased()) where a != b && FoldedText.decoderLetter(a) == FoldedText.decoderLetter(b) {
                accents += a.isASCII ? AutocorrectDecoder.accentRestoreCost : AutocorrectDecoder.accentChangeCost
            }
        } else {
            let accented = { (w: String) in w.filter { !$0.isASCII && $0.isLetter }.count }
            accents = AutocorrectDecoder.accentRestoreCost * Double(abs(accented(target) - accented(source)))
        }
        return plain + accents
    }

    private func byteEditCost(from source: String, to target: String, taps: [[Character: Double]]? = nil) -> Double {
        let s = Array(source.utf8)
        let t = Array(target.utf8)
        let m = s.count
        let n = t.count
        if m == 0 { return Double(n) }
        if n == 0 { return Double(m) }
        let alignedTaps = (taps?.count == m) ? taps : nil

        var dp = Array(repeating: Array(repeating: 0.0, count: n + 1), count: m + 1)
        for i in 1...m { dp[i][0] = Double(i) * 1.0 }
        for j in 1...n { dp[0][j] = Double(j) * 0.95 }

        for i in 1...m {
            let tap = alignedTaps?[i - 1]
            let tapBest = tap.flatMap(AutocorrectDecoder.bestLetterLogLikelihood)
            for j in 1...n {
                let sc = s[i - 1]
                let tc = t[j - 1]
                let subCost: Double = (tc == 0x20)
                    ? 1.40
                    : AutocorrectDecoder.substitutionCost(typed: sc, target: tc, tap: tap?.isEmpty == false ? tap : nil, tapBest: tapBest)

                // Deletion from typed word (user typed an extra accidental key)
                let delCost: Double
                if i >= 2 && s[i - 1] == s[i - 2] {
                    delCost = 0.35 // accidental double-tap ("helllo", "thhe")
                } else if (i >= 2 && AutocorrectDecoder.adjacent(s[i - 1], s[i - 2])) ||
                          (i < m && AutocorrectDecoder.adjacent(s[i - 1], s[i])) {
                    delCost = 0.65 // fat-fingered adjacent key alongside intended key
                } else {
                    delCost = 1.05
                }

                // Insertion into typed word (user missed a key)
                let insCost: Double
                if tc == 0x20 {
                    insCost = AutocorrectDecoder.missedSpaceCost // dropped Space tap between two real words
                } else if j < n && t[j - 1] == t[j] {
                    insCost = 0.45 // missed double letter ("helo"->"hello")
                } else {
                    // missed apostrophe 0.25, doubled letter 0.45, vowel 0.70, other 0.90
                    insCost = AutocorrectDecoder.insertionCost(tc, previous: j >= 2 ? t[j - 2] : nil)
                }

                var best = min(
                    dp[i - 1][j - 1] + subCost,
                    min(dp[i - 1][j] + delCost, dp[i][j - 1] + insCost)
                )

                // Adjacent transposition ("teh"->"the", "freind"->"friend")
                if i >= 2 && j >= 2 && s[i - 1] == t[j - 2] && s[i - 2] == t[j - 1] && s[i - 1] != s[i - 2] {
                    best = min(best, dp[i - 2][j - 2] + 0.55)
                }

                dp[i][j] = best
            }
        }

        return dp[m][n]
    }

    // MARK: - Context-Aware Contractions & Capitalization Helpers

    private func contextualContraction(
        for lower: String,
        previousWord prev: String
    ) -> (replacement: String, shouldAutocorrect: Bool)? {
        switch lower {
        case "ill":
            if Self.literalIllPredecessors.contains(prev) {
                return ("I'll", false)
            }
            return ("I'll", true)
        case "id":
            if Self.literalIdPredecessors.contains(prev) {
                return ("ID", false)
            }
            return ("I'd", true)
        case "lets":
            if Self.literalLetsPredecessors.contains(prev) {
                return ("let's", false)
            }
            return ("let's", true)
        default:
            return nil
        }
    }

    /// Fixes accidental Shift double-initial-cap slips like `"THe"` -> `"The"`, `"THis"` -> `"This"`, `"HEllo"` -> `"Hello"`.
    private func fixDoubleInitialCapital(_ word: String) -> String? {
        let chars = Array(word)
        guard chars.count >= 3 else { return nil }
        guard chars[0].isUppercase && chars[1].isUppercase else { return nil }
        let rest = chars.dropFirst(2)
        guard rest.allSatisfy({ $0.isLowercase }) else { return nil }

        let lower = word.lowercased()
        // Only apply when the lowercase word is a real everyday English word (protects MHz, GHz, etc.)
        let known = (english && Self.commonWords.contains(lower)) ||
            (chars.count >= 4 && (languageModel?.contains(lower) == true || isValidDictionaryWord(lower)))
        guard known else { return nil }
        return String(chars[0]) + lower.dropFirst()
    }

    /// Returns true for deliberate camelCase or PascalCase identifiers (e.g. `myVar`, `SwiftUI`, `iPhone`).
    private func isDeliberateMixedCase(_ word: String) -> Bool {
        let chars = Array(word)
        guard chars.count >= 2 else { return false }
        let hasLower = chars.contains(where: { $0.isLowercase })
        let hasUpperAfterFirst = chars.dropFirst().contains(where: { $0.isUppercase })
        return hasLower && hasUpperAfterFirst
    }

    /// Returns true for intentional expressive elongation like "heyyyy", "nooooo", "sooooo" (4+ identical consecutive chars).
    private func hasIntentionalElongation(_ lower: String) -> Bool {
        var run = 1
        var prev: Character?
        for ch in lower {
            if ch == prev {
                run += 1
                if run >= 4 { return true }
            } else {
                run = 1
                prev = ch
            }
        }
        return false
    }

    /// Validity with the `UITextChecker` fallback (synchronous IPC on a cache miss — only reached when the
    /// language model does not know the word and we are about to correct it).
    private func isValidDictionaryWord(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        if languageModel?.contains(word) == true || (english && Self.commonWords.contains(word)) {
            return true
        }
        if let cached = validWordCache[word] {
            return cached
        }
        guard profile.usesSpellChecker else { return false } // no iOS dictionary has the language: never ask English's
        let ns = word as NSString
        guard ns.length > 0 else { return false }
        let range = NSRange(location: 0, length: ns.length)
        let misspelled = checker.rangeOfMisspelledWord(
            in: word,
            range: range,
            startingAt: 0,
            wrap: false,
            language: language
        )
        let valid = misspelled.location == NSNotFound
        if validWordCache.count >= 4000 {
            validWordCache.removeAll(keepingCapacity: true)
        }
        validWordCache[word] = valid
        return valid
    }

    private func matchCase(
        of source: String,
        onto target: String,
        preserveProperI: Bool,
        isCapsLock: Bool
    ) -> String {
        let sourceIsAllCaps = source.count > 1 && source == source.uppercased() && source.contains(where: { $0.isLetter })
        if sourceIsAllCaps && isCapsLock {
            return target.uppercased()
        }
        if preserveProperI && target.hasPrefix("I'") {
            if sourceIsAllCaps {
                return target.uppercased()
            }
            return target
        }
        if sourceIsAllCaps {
            return target.uppercased()
        }
        if let first = source.first, first.isUppercase {
            return target.prefix(1).uppercased() + target.dropFirst()
        }
        return target
    }
}
