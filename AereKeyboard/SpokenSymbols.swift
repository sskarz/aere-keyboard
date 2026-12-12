import Foundation

extension DictationTextFormatter {
    /// The finished dictation's spoken symbols ("comma", "new line", "laughing emoji") as symbols, before cleanup, so
    /// the model and Undo both see them. Records the "!" and "?" it put in (`DictationSpokenMarks`), so Casual keeps
    /// them. `KeyboardViewModel.finishDictation(with:)` calls it for every engine's final text.
    static func applySpokenCommands(_ text: String) -> String {
        SpokenSymbols.apply(text, recordsMarks: true)
    }
}

/// Spoken punctuation and emoji, the way Apple's dictation writes them: "period" → ".", "question mark" → "?",
/// "new line" → a line break, "open quote" → a quote, "laughing emoji" → 😂, "smiley face" → 🙂. One deterministic
/// pass over any engine's text (Apple's SpeechTranscriber, which converts a few commands itself and puts its own commas
/// around the rest; DictationTranscriber's live text; Parakeet, which writes every command as words), so a mark the
/// engine already wrote ("Really? Question mark.") is never doubled. Pure apart from the emoji catalog lookup.
///
/// A punctuation word is a command at a pause, an end or a clause boundary, not inside a noun phrase: right after an
/// article or possessive ("a period", "the comma", "her period started") or before "of" or a noun it qualifies
/// ("the period of time", "a comma separated list") it stays a word. The engines' own commas and periods stand in for
/// pauses (no word timings reach the keyboard's final-text seam). An emoji needs the word "emoji" (or a fixed phrase
/// such as "smiley face"): "I was laughing" stays words.
///
/// Spacing and capitals around what it inserts only (the rest of the text is left exactly as recognized): no space
/// before ".", ",", "?" or "!" and one after; no space inside quotes, brackets, "-", "'" or "@"; a capital after an
/// inserted sentence end or line break.
enum SpokenSymbols {
    /// Where an inserted symbol sits relative to its neighbours.
    enum Placement: Equatable {
        /// `. , ? ! : ; …` and `% ) ]` and a closing quote: no space before, one after.
        case closing
        /// `( [` and an opening quote: a space before, none after.
        case opening
        /// `- ' _ @ —`: no space either side ("well-known", "Sam's", "me@example.com").
        case joining
        /// `# $`: a space before, none after ("#blessed", "$50").
        case prefix
        /// `& –`: one space either side.
        case spaced
        case lineBreak
        case emoji
    }

    struct Command {
        let words: [String]
        let symbol: String
        let placement: Placement
    }

    /// Apple's spoken punctuation (English), longest phrases first so "new paragraph" wins over "new".
    static let commands: [Command] = {
        let list: [(String, String, Placement)] = [
            ("new paragraph", "\n\n", .lineBreak), ("next paragraph", "\n\n", .lineBreak),
            ("new line", "\n", .lineBreak), ("next line", "\n", .lineBreak),
            ("exclamation point", "!", .closing), ("exclamation mark", "!", .closing),
            ("question mark", "?", .closing), ("full stop", ".", .closing), ("period", ".", .closing),
            ("comma", ",", .closing), ("semicolon", ";", .closing), ("semi colon", ";", .closing), ("colon", ":", .closing),
            ("ellipsis", "…", .closing), ("dot dot dot", "…", .closing),
            ("em dash", "—", .joining), ("en dash", "–", .spaced), ("dash", "–", .spaced), ("hyphen", "-", .joining),
            ("open quote", "\"", .opening), ("begin quote", "\"", .opening), ("start quote", "\"", .opening),
            ("close quote", "\"", .closing), ("end quote", "\"", .closing), ("unquote", "\"", .closing),
            ("quote", "\"", .opening),
            ("open parenthesis", "(", .opening), ("open parentheses", "(", .opening), ("open parenth", "(", .opening),
            ("open paren", "(", .opening), ("left parenthesis", "(", .opening), ("left paren", "(", .opening),
            ("close parenthesis", ")", .closing), ("close parentheses", ")", .closing), ("close parenth", ")", .closing),
            ("close paren", ")", .closing), ("right parenthesis", ")", .closing), ("right paren", ")", .closing),
            ("open bracket", "[", .opening), ("left bracket", "[", .opening),
            ("close bracket", "]", .closing), ("right bracket", "]", .closing),
            ("apostrophe", "'", .joining), ("at sign", "@", .joining),
            ("hashtag", "#", .prefix), ("hash tag", "#", .prefix), ("hash sign", "#", .prefix),
            ("dollar sign", "$", .prefix), ("percent sign", "%", .closing), ("ampersand", "&", .spaced),
            ("dot com", ".com", .joining),
        ]
        return list.map { Command(words: $0.0.split(separator: " ").map(String.init), symbol: $0.1, placement: $0.2) }
            .sorted { $0.words.count > $1.words.count }
    }()

    /// "smiley face" and friends: emoji without the word "emoji" (Apple writes ":-)"; people expect the emoji).
    static let faceCommands: [Command] = [
        ("smiley face", "🙂"), ("winky face", "😉"), ("frowny face", "🙁"), ("kissy face", "😘"),
    ].map { Command(words: $0.0.split(separator: " ").map(String.init), symbol: $0.1, placement: .emoji) }

    /// Words that make an emoji command: "<name> emoji".
    static let emojiTriggers: Set<String> = ["emoji", "emojis", "emoticon"]

    /// Spoken names whose emoji people expect but the CLDR names give differently ("laughing" is 😆 there, people
    /// mean 😂). Checked first, then the typing strip's words (`EmojiSuggester.curated`), then the catalog's names.
    static let emojiAliases: [String: String] = [
        "laughing": "😂", "laugh": "😂", "lol": "😂", "crying laughing": "😂", "laughing crying": "😂", "joy": "😂",
        "tears of joy": "😂", "crying": "😭", "loudly crying": "😭", "sobbing": "😭", "heart": "❤️", "red heart": "❤️",
        "love heart": "❤️", "thumbs up": "👍", "thumb up": "👍", "thumbs down": "👎", "skull": "💀", "dead": "💀",
        "smiley": "🙂", "smiley face": "🙂", "smile": "😊", "smiling": "😊", "happy": "😊", "blush": "😊",
        "blushing": "😊", "fire": "🔥", "party": "🎉", "party popper": "🎉", "celebrate": "🎉", "celebration": "🎉",
        "tada": "🎉", "100": "💯", "hundred": "💯", "one hundred": "💯", "a hundred": "💯", "hundred points": "💯",
        "wink": "😉", "winking": "😉", "winky": "😉", "kiss": "😘", "kissing": "😘", "kissy": "😘", "heart eyes": "😍",
        "sad": "😢", "frowny": "🙁", "pray": "🙏", "praying": "🙏", "prayer": "🙏", "prayer hands": "🙏",
        "praying hands": "🙏", "please": "🙏", "clap": "👏", "clapping": "👏", "eyes": "👀", "thinking": "🤔",
        "eye roll": "🙄", "eye rolling": "🙄", "rolling eyes": "🙄", "shrug": "🤷", "shrugging": "🤷",
        "facepalm": "🤦", "face palm": "🤦", "sparkles": "✨", "sparkle": "✨", "ok": "👌", "okay": "👌", "ok hand": "👌",
        "muscle": "💪", "flex": "💪", "strong": "💪", "wave": "👋", "waving": "👋", "upside down": "🙃",
        "sweat smile": "😅", "nervous": "😅", "pleading": "🥺", "puppy eyes": "🥺", "cool": "😎", "sunglasses": "😎",
        "angry": "😠", "mad": "😠", "mind blown": "🤯", "exploding head": "🤯", "star struck": "🤩", "star eyes": "🤩",
        "broken heart": "💔", "poop": "💩", "check mark": "✅", "check": "✅", "checkmark": "✅", "raised hands": "🙌",
        "hug": "🤗", "hugging": "🤗", "melting": "🫠", "salute": "🫡", "rocket": "🚀", "money": "💰", "cake": "🎂",
        "birthday": "🎂", "thank you": "🙏", "thanks": "🙏", "yawn": "🥱", "sleepy": "😴", "sleeping": "😴",
        "scream": "😱", "shocked": "😱", "omg": "😱", "sick": "🤢", "vomit": "🤮", "nerd": "🤓", "devil": "😈",
        "angel": "😇", "ghost": "👻", "clown": "🤡", "alien": "👽", "robot": "🤖", "unicorn": "🦄", "sweat": "😅",
        // The names Apple's own dictation lists ("Commands for dictating text", iPhone User Guide).
        "laugh out loud": "😂", "halo": "😇", "amazing": "🤩", "yum": "😋", "congrats": "🎉", "goofy": "🤪",
        "fingers crossed": "🤞", "purple heart": "💜", "cheers": "🥂", "speech balloon": "💬", "puppy": "🐶",
        "music": "🎵", "rainbow": "🌈", "present": "🎁", "gift": "🎁",
    ]

    /// One-word names that are adjectives or determiners in "the perfect emoji", "a nice emoji": never an emoji name.
    static let notEmojiNames: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "my", "your", "his", "her", "its", "our", "their", "any",
        "some", "no", "one", "each", "every", "which", "what", "whose", "perfect", "nice", "great", "good", "best",
        "better", "right", "wrong", "new", "old", "same", "other", "favorite", "favourite", "random", "weird", "cute",
        "correct", "whole", "funny", "only", "first", "last", "next", "an", "yes", "work", "think", "of", "with",
        "and", "or", "to", "in", "on", "send", "sent", "use", "used", "using", "add", "more", "love", "like", "hate",
        "need", "want", "many", "these", "those",
    ]

    // MARK: Context

    /// Before a command word these make it a noun ("a period", "the comma", "my colon", "the word comma").
    static let determiners: Set<String> = [
        "a", "an", "the", "my", "your", "his", "her", "its", "our", "their", "no", "any", "some", "each", "every",
        "another", "whose", "word", "called", "named", "extra", "missing", "stray",
    ]
    /// Adjectives that name a kind of period / comma / dash rather than ending a sentence ("a trial period", "the
    /// Oxford comma", "a mad dash").
    static let qualifiers: [String: Set<String>] = [
        "period": ["long", "short", "brief", "difficult", "dark", "hard", "tough", "rough", "quiet", "busy", "trial",
                   "grace", "waiting", "time", "cooling", "transition", "holiday", "billing", "notice", "probation",
                   "warranty", "school", "class", "free", "study", "lunch", "extended", "limited", "initial", "given",
                   "certain", "specific", "set", "fixed", "same", "entire", "whole", "historical", "reporting", "tax",
                   "fiscal", "rental", "lockout", "blackout", "honeymoon", "adjustment", "incubation", "sixth", "fifth",
                   "fourth", "third", "second", "first", "last", "final", "next"],
        "comma": ["oxford", "serial", "inverted", "decimal"],
        "dash": ["mad", "quick", "little", "final", "last", "yard", "meter", "metre", "to"],
        "colon": ["sigmoid", "transverse", "spastic", "irritable"],
    ]
    /// After a command word these make it a noun ("the period of time", "comma separated", "colon cancer").
    static let continuations: Set<String> = [
        "of", "separated", "delimited", "splice", "splices", "key", "button", "symbol", "character", "placement",
        "rule", "rules", "usage", "cancer", "cleanse", "surgery", "polyp", "polyps", "drama", "dramas", "piece",
        "pieces", "costume", "costumes", "cramps", "pain", "tracker",
    ]
    /// After "dash": a dash to somewhere is running ("dash home", "dash off").
    static let dashMotion: Set<String> = [
        "home", "off", "out", "over", "across", "through", "back", "into", "away", "around", "to", "down", "up", "in",
        "inside", "outside", "upstairs", "downstairs", "cam", "camera", "board", "boards", "for",
    ]
    /// After a prefix symbol ("hashtag", "dollar sign", "at sign") the next word is what it marks; these never are.
    static let functionWords: Set<String> = [
        "is", "was", "are", "were", "that", "which", "and", "or", "for", "on", "in", "to", "of", "the", "a", "an", "it",
        "this", "be", "has", "had", "with",
    ]
    /// After a "!" the engine wrote for "exclamation", a leftover "point" (SpeechTranscriber: "See you soon! Point")
    /// is the rest of the command, unless one of these follows ("Point taken").
    static let pointContinuations: Set<String> = [
        "of", "taken", "is", "was", "being", "made", "to", "guard", "out", "blank", "here", "there", "that", "where",
        "at", "in", "and", "by", "for",
    ]

    // MARK: Pass

    /// `recordsMarks`: remember the "!" / "?" put in for `DictationSpokenMarks` (the final text only, not the live
    /// caption). `loadsCatalog`: may parse the emoji catalog on this thread for a name the built-in tables don't know
    /// (the live caption only uses an already loaded one).
    /// `language`: the dictation language's code ("es"); nil is the language dictation is in now
    /// (`DictationLanguageRouter`, English for English alone). Spanish, French, German and Portuguese have their own
    /// words (`Vocabulary`); any other language gets English's, as before.
    static func apply(_ text: String, recordsMarks: Bool = false, loadsCatalog: Bool = true,
                      language: String? = nil) -> String {
        let vocabulary = Vocabulary.forLanguage(language ?? DictationLanguageRouter.currentCode)
        let tokens = tokenize(text)
        guard tokens.contains(where: { $0.kind == .word && vocabulary.triggerWords.contains($0.lower) }) else {
            if recordsMarks { DictationSpokenMarks.last = [] }
            return text
        }
        let spans = findCommands(tokens, loadsCatalog: loadsCatalog, vocabulary: vocabulary)
        guard !spans.isEmpty else {
            if recordsMarks { DictationSpokenMarks.last = [] }
            return text
        }
        let (result, marks) = render(tokens, spans: spans, vocabulary: vocabulary)
        if recordsMarks { DictationSpokenMarks.last = marks }
        return result
    }

    /// Any word that can start (or, for emoji, end) a command: the cheap test that leaves most text untouched.
    static let triggerWords: Set<String> = {
        var words = Set(commands.flatMap(\.words)).union(faceCommands.flatMap(\.words)).union(emojiTriggers)
        words.insert("point")
        words.insert("sign")
        return words
    }()

    // MARK: Tokens

    enum Kind { case word, space, newline, mark, other }

    struct Token {
        let text: String
        let kind: Kind
        let lower: String
    }

    static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber }

    /// Words (letters and digits, with inner apostrophes and hyphens: "don't", "comma-separated"), runs of spaces,
    /// line breaks, single punctuation marks, and anything else (an emoji) one character at a time.
    static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if isWordCharacter(c) {
                var j = i + 1
                while j < chars.count {
                    if isWordCharacter(chars[j]) { j += 1; continue }
                    if "'’-".contains(chars[j]), j + 1 < chars.count, isWordCharacter(chars[j + 1]) { j += 2; continue }
                    break
                }
                let word = String(chars[i..<j])
                tokens.append(Token(text: word, kind: .word, lower: word.lowercased()))
                i = j
            } else if c == " " || c == "\t" {
                var j = i + 1
                while j < chars.count, chars[j] == " " || chars[j] == "\t" { j += 1 }
                tokens.append(Token(text: String(chars[i..<j]), kind: .space, lower: ""))
                i = j
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                tokens.append(Token(text: "\n", kind: .newline, lower: ""))
                i += 1
            } else if c.isPunctuation || (c.isASCII && !c.isWhitespace) {
                tokens.append(Token(text: String(c), kind: .mark, lower: String(c)))
                i += 1
            } else {
                tokens.append(Token(text: String(c), kind: .other, lower: String(c)))
                i += 1
            }
        }
        return tokens
    }

    // MARK: Finding commands

    struct Span {
        /// Token range the command replaces.
        var start: Int
        var end: Int
        var symbol: String
        var placement: Placement
    }

    private static func findCommands(_ tokens: [Token], loadsCatalog: Bool, vocabulary v: Vocabulary) -> [Span] {
        var spans: [Span] = []
        var taken = Set<Int>()
        func free(_ range: ClosedRange<Int>) -> Bool { range.allSatisfy { !taken.contains($0) } }
        func take(_ span: Span) {
            spans.append(span)
            taken.formUnion(span.start...span.end)
        }

        // Emoji first: "<name> emoji", the longest name the tables know.
        for (index, token) in tokens.enumerated() where token.kind == .word && v.emojiTriggers.contains(token.lower) {
            guard !taken.contains(index) else { continue }
            let names = wordsBefore(index, in: tokens, limit: 6, taken: taken)
            for count in stride(from: names.count, through: 1, by: -1) {
                let chosen = Array(names.suffix(count))
                let name = chosen.map { tokens[$0].lower }
                if count == 1, notEmojiNames.contains(name[0]) { continue }
                guard let glyph = emoji(named: name, loadsCatalog: loadsCatalog) else { continue }
                take(Span(start: chosen[0], end: index, symbol: glyph, placement: .emoji))
                break
            }
        }

        let closesQuote = v.closingQuotePhrases.contains { phraseOccurs($0, in: tokens, vocabulary: v) }

        var index = 0
        while index < tokens.count {
            defer { index += 1 }
            guard tokens[index].kind == .word, !taken.contains(index) else { continue }
            // "smiley face" and friends.
            if let (command, end) = match(v.faceCommands, at: index, in: tokens, vocabulary: v), free(index...end),
               !isNoun(command, start: index, end: end, in: tokens, vocabulary: v) {
                take(Span(start: index, end: end, symbol: command.symbol, placement: .emoji))
                index = end
                continue
            }
            if let (command, end) = match(v.commands, at: index, in: tokens, vocabulary: v), free(index...end) {
                if v.toggleQuotes.contains(command.words), !closesQuote { continue }
                if isNoun(command, start: index, end: end, in: tokens, vocabulary: v) { continue }
                // "punto", "point", "Punkt": a sentence end only before a pause, the end or a new clause.
                if v.strict.contains(command.words), !startsClause(after: end, in: tokens, vocabulary: v) { continue }
                if command.placement == .prefix || command.symbol == "@" {
                    // "hashtag blessed", "dollar sign 50": the symbol marks the next word.
                    guard let next = wordAfter(end, in: tokens),
                          !v.functionWords.contains(tokens[next].lower) else { continue }
                }
                take(Span(start: index, end: end, symbol: command.symbol, placement: command.placement))
                index = end
                continue
            }
            // Leftovers of a command the engine half-converted: "soon! Point" (exclamation point), "50% sign".
            let lower = tokens[index].lower
            if v.isEnglish, lower == "point" || lower == "sign", let previous = previousNonSpace(index, in: tokens),
               tokens[previous].kind == .mark, tokens[previous].text == (lower == "point" ? "!" : "%") {
                let next = wordAfter(index, in: tokens).map { tokens[$0].lower }
                let continues = lower == "point" ? pointContinuations : ["up", "in", "off", "out", "on"]
                if next.map({ continues.contains($0) }) != true {
                    take(Span(start: previous, end: index, symbol: tokens[previous].text, placement: .closing))
                }
            }
        }
        return spans.sorted { $0.start < $1.start }
    }

    /// The command among `list` whose words start at `index` (case-insensitive; spaces between, and commas between the
    /// words of "dot dot dot"), with the index of its last word.
    private static func match(_ list: [Command], at index: Int, in tokens: [Token],
                              vocabulary v: Vocabulary) -> (Command, Int)? {
        for command in list where command.words[0] == tokens[index].lower {
            var position = index
            var matched = true
            let repeated = Set(command.words).count == 1
            for word in command.words.dropFirst() {
                var next = position + 1
                while next < tokens.count, tokens[next].kind == .space || (repeated && tokens[next].text == ",") { next += 1 }
                guard next < tokens.count, tokens[next].kind == .word,
                      tokens[next].lower == word || (!v.isEnglish && v.normalized(tokens[next].lower) == word) else {
                    matched = false
                    break
                }
                // "question Mark": a capital mid-command after a lower-case start is a name (not in German, where
                // every noun has one: "neue Zeile").
                if v.capitalMidCommandIsName, tokens[index].text.first?.isLowercase == true,
                   tokens[next].text.first?.isUppercase == true {
                    matched = false
                    break
                }
                position = next
            }
            if matched { return (command, position) }
        }
        return nil
    }

    private static func phraseOccurs(_ words: [String], in tokens: [Token], vocabulary v: Vocabulary) -> Bool {
        let command = Command(words: words, symbol: "", placement: .closing)
        return tokens.indices.contains {
            tokens[$0].kind == .word && match([command], at: $0, in: tokens, vocabulary: v) != nil
        }
    }

    /// After a strict command: the end, a pause the engine marked, a line break, or a word that starts a clause (one
    /// of the language's starters, or a capital where sentences start with one).
    private static func startsClause(after end: Int, in tokens: [Token], vocabulary v: Vocabulary) -> Bool {
        var i = end + 1
        while i < tokens.count, tokens[i].kind == .space { i += 1 }
        guard i < tokens.count else { return true }
        guard tokens[i].kind == .word else { return true }
        if v.starters.contains(tokens[i].lower) { return true }
        if v.starterPrefixes.contains(where: { tokens[i].lower.hasPrefix($0) }) { return true }
        return v.capitalizesSentences && tokens[i].text.first?.isUppercase == true
    }

    /// Whether the command words are a noun here: right after an article, possessive or qualifier ("a period", "her
    /// period started", "the Oxford comma") or before "of" or a word they qualify ("the period of time", "comma
    /// separated"). The engine's own punctuation between them is a pause, so it never counts.
    private static func isNoun(_ command: Command, start: Int, end: Int, in tokens: [Token],
                               vocabulary v: Vocabulary) -> Bool {
        let head = command.words.last ?? ""
        let next = wordAfter(end, in: tokens).map { tokens[$0].lower }
        if let next {
            if v.continuations.contains(next) { return true }
            if v.continuationPrefixes.contains(where: { next.hasPrefix($0) }) { return true }
            if head == "dash", v.dashMotion.contains(next) { return true }
        }
        // "comma-separated" is one word already; "comma - separated" too.
        if end + 1 < tokens.count, tokens[end + 1].text == "-" { return true }
        guard let previous = wordBefore(start, in: tokens) else { return false }
        let before = tokens[previous].lower
        if v.isEnglish, before == "her" { return next != nil } // "tell her period" ends a sentence; "her period started" doesn't
        if v.determiners.contains(before) { return true }
        return v.qualifiers[head]?.contains(before) == true
    }

    private static func previousNonSpace(_ index: Int, in tokens: [Token]) -> Int? {
        var i = index - 1
        while i >= 0, tokens[i].kind == .space { i -= 1 }
        return i >= 0 ? i : nil
    }

    /// The word right before `index` with only spaces between (nil at a pause, a line break or the start).
    private static func wordBefore(_ index: Int, in tokens: [Token]) -> Int? {
        guard let i = previousNonSpace(index, in: tokens), tokens[i].kind == .word else { return nil }
        return i
    }

    /// The word right after `index` with only spaces between.
    private static func wordAfter(_ index: Int, in tokens: [Token]) -> Int? {
        var i = index + 1
        while i < tokens.count, tokens[i].kind == .space { i += 1 }
        return i < tokens.count && tokens[i].kind == .word ? i : nil
    }

    /// Up to `limit` word indices before `index`, nearest last, across spaces and the engine's commas ("thumbs up,
    /// emoji") but not a sentence end, a line break or another command.
    private static func wordsBefore(_ index: Int, in tokens: [Token], limit: Int, taken: Set<Int>) -> [Int] {
        var result: [Int] = []
        var i = index - 1
        while i >= 0, result.count < limit, !taken.contains(i) {
            switch tokens[i].kind {
            case .word: result.insert(i, at: 0)
            case .space: break
            case .mark where tokens[i].text == ",": break
            default: return result
            }
            i -= 1
        }
        return result
    }

    // MARK: Emoji names

    /// The emoji for a spoken name: `emojiAliases`, the typing strip's words (`EmojiSuggester.curated`), then the
    /// emoji catalog's CLDR names ("thumbs up", "skull", "face with tears of joy"), with "face" added ("grinning")
    /// and a plural's "s" dropped ("hearts").
    static func emoji(named words: [String], loadsCatalog: Bool = true) -> String? {
        let name = words.joined(separator: " ")
        var candidates = [name]
        if name.hasSuffix("s"), name.count > 3 { candidates.append(String(name.dropLast())) }
        for candidate in candidates {
            if let glyph = emojiAliases[candidate] ?? EmojiSuggester.curated[candidate] { return glyph }
        }
        guard let index = catalogNames(loading: loadsCatalog) else { return nil }
        for candidate in candidates {
            if let glyph = index[candidate] ?? index[candidate + " face"] { return glyph }
        }
        return nil
    }

    private static var cachedNames: [String: String]?
    private static weak var cachedCatalog: EmojiCatalog?

    /// CLDR name → emoji for the bundled catalog ("upside-down face" as "upside down face"), built once.
    static func catalogNames(loading: Bool) -> [String: String]? {
        guard let catalog = EmojiCatalog.loadedCatalog ?? (loading ? EmojiCatalog.shared() : nil) else {
            if !loading { EmojiCatalog.prewarm() }
            return nil
        }
        if let cachedNames, cachedCatalog === catalog { return cachedNames }
        var names: [String: String] = [:]
        for item in catalog.allItems {
            let key = normalizedName(item.label)
            if names[key] == nil { names[key] = item.glyph }
        }
        cachedNames = names
        cachedCatalog = catalog
        return names
    }

    static func normalizedName(_ label: String) -> String {
        String(label.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " })
            .split(separator: " ").joined(separator: " ")
    }

    // MARK: Rendering

    /// The text with each span's symbol in place, spaced for its placement, and the "!" / "?" marks put in.
    private static func render(_ tokens: [Token], spans: [Span],
                               vocabulary v: Vocabulary) -> (String, [DictationSpokenMarks.Mark]) {
        var out: [Character] = []
        var marks: [DictationSpokenMarks.Mark] = []
        /// Characters before this index were put in by a command: never replaced as the engine's own punctuation.
        var protected = 0
        var capitalizeNext = false
        var pendingSpace = false
        let engineMarks: Set<Character> = [".", ",", ";", ":", "!", "?"]

        func trimSpaces() { while out.last == " " || out.last == "\t" { out.removeLast() } }
        func dropEngineMark(_ allowed: Set<Character>) {
            if out.count > protected, let last = out.last, allowed.contains(last) { out.removeLast() }
        }
        /// Right after an opening quote or bracket a command put in: no space.
        var justOpened = false
        func spaceBefore() {
            guard !justOpened, let last = out.last, last != " ", last != "\n", !"([“".contains(last),
                  !v.extraOpeners.contains(last) else { return }
            out.append(" ")
        }

        var spanIndex = 0
        var i = 0
        while i < tokens.count {
            if spanIndex < spans.count, spans[spanIndex].start == i {
                let span = spans[spanIndex]
                spanIndex += 1
                var next = span.end + 1
                func skip(_ absorbed: Set<Character>) {
                    while next < tokens.count,
                          tokens[next].kind == .space || (tokens[next].kind == .mark && absorbed.contains(Character(tokens[next].text))) {
                        next += 1
                    }
                }
                switch span.placement {
                case .closing:
                    trimSpaces()
                    let isQuoteOrBracket = "\")]".contains(span.symbol) || v.extraClosers.contains(span.symbol)
                    dropEngineMark(isQuoteOrBracket ? [","] : engineMarks)
                    trimSpaces()
                    out.append(contentsOf: span.symbol)
                    if ["!", "?", ","].contains(span.symbol) {
                        marks.append(.init(before: lastWordsBefore(out), symbol: Character(span.symbol)))
                    }
                    if [".", "!", "?"].contains(span.symbol) { capitalizeNext = true }
                    skip(isQuoteOrBracket ? [","] : engineMarks)
                    pendingSpace = true
                case .opening:
                    spaceBefore()
                    out.append(contentsOf: span.symbol)
                    skip([","])
                    pendingSpace = false
                case .joining:
                    trimSpaces()
                    dropEngineMark([","])
                    out.append(contentsOf: span.symbol)
                    skip([","])
                    pendingSpace = false
                case .prefix:
                    spaceBefore()
                    out.append(contentsOf: span.symbol)
                    skip([","])
                    pendingSpace = false
                case .spaced:
                    trimSpaces()
                    dropEngineMark([","])
                    if !out.isEmpty, out.last != "\n" { out.append(" ") }
                    out.append(contentsOf: span.symbol)
                    skip([","])
                    pendingSpace = true
                case .lineBreak:
                    trimSpaces()
                    out.append(contentsOf: span.symbol)
                    capitalizeNext = true
                    skip([",", ".", ";", ":"])
                    pendingSpace = false
                case .emoji:
                    trimSpaces()
                    dropEngineMark([","])
                    trimSpaces()
                    spaceBefore()
                    out.append(contentsOf: span.symbol)
                    skip([","])
                    // An engine's final period after an emoji ("I'm laughing emoji.") goes.
                    var rest = next
                    if rest < tokens.count, tokens[rest].text == "." {
                        rest += 1
                        while rest < tokens.count, tokens[rest].kind == .space { rest += 1 }
                        if rest == tokens.count { next = rest }
                    }
                    pendingSpace = true
                }
                protected = out.count
                justOpened = span.placement == .opening
                i = next
                continue
            }

            let token = tokens[i]
            i += 1
            justOpened = false
            switch token.kind {
            case .space:
                if let last = out.last, last != " ", last != "\n" { out.append(" ") }
                pendingSpace = false
            case .newline:
                trimSpaces()
                out.append("\n")
                pendingSpace = false
            case .word, .other:
                if pendingSpace, let last = out.last, last != " ", last != "\n" { out.append(" ") }
                pendingSpace = false
                var text = token.text
                if capitalizeNext, token.kind == .word {
                    if text.first?.isLetter == true { text = text.prefix(1).uppercased() + text.dropFirst() }
                    capitalizeNext = false
                }
                out.append(contentsOf: text)
            case .mark:
                if pendingSpace, "([\"“#$@".contains(token.text) || v.extraOpeners.contains(token.text),
                   let last = out.last, last != " " { out.append(" ") }
                pendingSpace = false
                out.append(contentsOf: token.text)
            }
        }
        trimSpaces()
        return (String(out), marks)
    }

    /// The last two words before the mark just appended, lower-cased.
    private static func lastWordsBefore(_ out: [Character]) -> [String] {
        DictationCleanupOutputCheck.words(String(out.dropLast())).suffix(2).map { $0.lowercased() }
    }
}
