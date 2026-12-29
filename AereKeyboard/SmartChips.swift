import Foundation

/// What a chip in the suggestion bar does when tapped.
enum ChipAction: Equatable {
    /// Deletes `replacing` characters before the cursor, then inserts `text` (+ a space when `trailingSpace`).
    case insert(String, replacing: Int, trailingSpace: Bool)
    /// Reads the clipboard (only on tap) and inserts it; `.code` keeps just the code digits.
    case paste(PasteKind)
    /// Switches to the next keyboard (Apple's, which can show AutoFill).
    case switchKeyboard
    /// “✨ Fix”: Apple Intelligence proofreads the sentence just finished (BarTools.swift).
    case proofread
}

enum PasteKind: Equatable {
    case code
    case link
    /// Any other text (“📋 Paste”, or the start of the text when Aere copied it itself).
    case text
    /// Just the phone number / email / link / address inside the copy, found when tapped.
    case part(ClipPart)
}

/// What the clipboard holds, detected without reading it (`UIPasteboard.detectPatterns`, no paste banner).
struct ClipboardOffer: Equatable {
    var kind: PasteKind
    var changeCount: Int
    var detectedAt: Date
    /// Parts `detectPatterns` found inside a `.text` copy (each can get its own chip).
    var parts: Set<ClipPart> = []
    /// The copied text, only when Aere knows it without reading the pasteboard (its own Copy / Cut).
    var preview: String? = nil
    /// A chip for a fresh copy expires after this long (outside code / link fields), or at the first input
    /// (`KeyboardViewModel.spendClipboardOffer`): it's for pasting right after copying (owner, 2026-11-29).
    static let freshness: TimeInterval = 60
}

/// Builds the context chips in the suggestion bar: calculator / unit conversion, My Info, email domains,
/// clipboard, emoji and the 🔑 keyboard switch. Pure and deterministic (unit tested); nothing here reads the
/// clipboard or touches the host.
enum SmartChips {
    struct Input {
        var contextBefore: String
        var role: FieldRole
        var keyboardIsEmail: Bool = false
        var myInfo: MyInfo = MyInfo()
        var clipboard: ClipboardOffer?
        var now: Date = Date()
        var calculatorEnabled = true
        var emojiEnabled = true
        var autoFillChipEnabled = true
        var emojiLookup: ((String) -> String?)? = nil
        /// Emoji by meaning (EmojiMeaning.swift), asked only while the word is being typed (the chip replaces it),
        /// never after its space, where the slot belongs to the next word's prediction.
        var emojiMeaningLookup: ((String) -> String?)? = nil
    }

    /// Puts chips in front of the word predictions (dropping the quoted literal first, keeping an autocorrect
    /// candidate), capped at 3 slots. Emoji goes in the right slot.
    static func decorate(_ predictions: [TextSuggestion], _ input: Input) -> [TextSuggestion] {
        let word = currentToken(input.contextBefore)

        // Email domain completion replaces the predictions entirely ("sam@g" -> gmail.com).
        if let domains = domainCompletions(for: word, ownDomains: input.myInfo.ownDomains), !domains.isEmpty {
            return Array(domains.prefix(3))
        }

        var chips: [TextSuggestion] = []
        if input.role.offersAutoFillSwitch && !input.role.isSensitive && input.autoFillChipEnabled {
            chips.append(TextSuggestion(chip: .switchKeyboard, label: input.role.autoFillChipTitle, systemImage: "key.fill"))
        }
        chips += pasteChips(input)
        chips += myInfoChips(input, word: word)
        if input.calculatorEnabled, let calc = calculatorChip(input.contextBefore) ?? unitChip(input.contextBefore) {
            chips.insert(calc, at: 0)
        }

        var result = chips
        if !chips.isEmpty {
            var preds = predictions
            while result.count + preds.count > 3, let literal = preds.firstIndex(where: { $0.kind == .literal }) {
                preds.remove(at: literal)
            }
            result += preds
            if result.count > 3 {
                // Keep an autocorrect candidate visible (it is applied on space).
                if let auto = result.firstIndex(where: { $0.kind == .autocorrect }), auto >= 3 {
                    result[2] = result[auto]
                }
                result = Array(result.prefix(3))
            }
        } else {
            result = predictions
        }

        if input.emojiEnabled, chips.isEmpty, result.count >= 2, let emoji = emojiChip(input, word: word) {
            if result.count >= 3 {
                if result[2].kind != .autocorrect { result[2] = emoji }
            } else {
                result.append(emoji)
            }
        }
        return result
    }

    // MARK: Token helpers

    /// The run of non-space characters right before the cursor ("sam@gm", "12*7").
    static func currentToken(_ context: String) -> String {
        String(context.reversed().prefix(while: { !$0.isWhitespace }).reversed())
    }

    /// The last word of the context, whether or not it is followed by a space.
    static func lastWord(_ context: String) -> String {
        let trimmed = context.reversed().drop(while: { $0 == " " })
        return String(trimmed.prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" }).reversed())
    }

    // MARK: Email domains

    static let commonDomains = ["gmail.com", "icloud.com", "outlook.com", "yahoo.com", "hotmail.com", "me.com",
                                "proton.me", "aol.com"]

    /// After "name@" (and a partial domain), the matching domains: the user's own first, then common ones.
    static func domainCompletions(for token: String, ownDomains: [String]) -> [TextSuggestion]? {
        guard let at = token.lastIndex(of: "@"), token.first != "@" else { return nil }
        let partial = String(token[token.index(after: at)...]).lowercased()
        var seen = Set<String>()
        let matches = (ownDomains + commonDomains).filter { domain in
            domain.hasPrefix(partial) && domain != partial && seen.insert(domain).inserted
        }
        return matches.map {
            TextSuggestion(chip: .insert($0, replacing: partial.count, trailingSpace: false), label: "@" + $0)
        }
    }

    // MARK: My Info

    static func myInfoChips(_ input: Input, word: String) -> [TextSuggestion] {
        let info = input.myInfo
        guard !info.isEmpty, !input.role.isSensitive else { return [] }
        let lower = input.contextBefore.lowercased()
        func ends(_ phrases: [String]) -> Bool {
            let trimmed = lower.trimmingCharacters(in: .whitespaces)
            return phrases.contains { trimmed.hasSuffix($0) }
        }
        let typedPrefix = word.lowercased()
        func insertChip(_ value: String) -> TextSuggestion? {
            // While typing, only values that start with what's typed; the chip replaces the partial word.
            guard typedPrefix.isEmpty || value.lowercased().hasPrefix(typedPrefix) else { return nil }
            guard value.lowercased() != typedPrefix else { return nil }
            return TextSuggestion(chip: .insert(value, replacing: word.count, trailingSpace: false), label: value)
        }

        // After a trigger phrase ("my email is"), the value follows it, with a space if needed.
        let phraseSeparator = input.contextBefore.hasSuffix(" ") ? "" : " "
        func phraseChip(_ value: String) -> TextSuggestion {
            TextSuggestion(chip: .insert(phraseSeparator + value, replacing: 0, trailingSpace: false), label: value)
        }
        if ends(["my email is", "my email address is", "email me at", "my email:", "email:"]) {
            return info.cleanEmails.prefix(2).map(phraseChip)
        }
        if ends(["my number is", "my phone number is", "my phone is", "call me at", "text me at"]) {
            return info.cleanPhones.prefix(1).map(phraseChip)
        }
        if ends(["my address is", "i live at", "my address:", "ship it to", "send it to"]), !info.address.isEmpty {
            return [phraseChip(info.address)]
        }
        if ends(["my name is"]), !info.name.isEmpty {
            return [phraseChip(info.name)]
        }
        if input.role == .email || input.role == .username || input.keyboardIsEmail {
            return info.cleanEmails.prefix(2).compactMap(insertChip)
        }
        if input.role == .phone {
            return info.cleanPhones.prefix(1).compactMap(insertChip)
        }
        return []
    }

    // MARK: Clipboard

    static func pasteChip(_ input: Input) -> TextSuggestion? {
        guard let offer = input.clipboard, !input.role.isSensitive || input.role == .oneTimeCode else { return nil }
        let fresh = input.now.timeIntervalSince(offer.detectedAt) < ClipboardOffer.freshness
        switch offer.kind {
        case .code:
            // Codes are offered in code fields (any age) or right after copying, at the start of a word.
            guard input.role == .oneTimeCode || (fresh && currentToken(input.contextBefore).isEmpty) else { return nil }
            return TextSuggestion(chip: .paste(.code), label: "Paste Code", systemImage: "doc.on.clipboard")
        case .link:
            guard input.role == .url || (fresh && currentToken(input.contextBefore).isEmpty) else { return nil }
            return TextSuggestion(chip: .paste(.link), label: "Paste Link", systemImage: "link")
        case .text, .part:
            // Any fresh copy, at the start of a word, in ordinary fields (never in password / code fields).
            guard fresh, !input.role.isSensitive, currentToken(input.contextBefore).isEmpty else { return nil }
            return TextSuggestion(chip: .paste(.text), label: ClipboardChipLabel.pasteTitle(preview: offer.preview),
                                  systemImage: "doc.on.clipboard")
        }
    }

    /// The paste chip, plus one for the phone number / email / link / address inside a fresh text copy.
    static func pasteChips(_ input: Input) -> [TextSuggestion] {
        guard let paste = pasteChip(input) else { return [] }
        guard let offer = input.clipboard, offer.kind == .text, let part = ClipPart.preferred(offer.parts) else { return [paste] }
        return [paste, TextSuggestion(chip: .paste(.part(part)), label: part.title, systemImage: part.systemImage)]
    }

    /// The verification code inside copied text: the first run of 4–8 digits (allowing one space or dash in
    /// the middle, "123 456"), else the trimmed text if it's short.
    static func extractCode(_ text: String) -> String? {
        let pattern = #"(?<!\d)(\d{3,4}[ -]?\d{3,4}|\d{4,8})(?!\d)"#
        if let range = text.range(of: pattern, options: .regularExpression) {
            return text[range].filter(\.isNumber)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count <= 12 && !trimmed.isEmpty ? trimmed : nil
    }

    // MARK: Calculator

    /// "12*7.5" / "(3+4)×2=" / "15% of 80"-free arithmetic at the end of the text -> "= 90".
    static func calculatorChip(_ context: String) -> TextSuggestion? {
        guard let (expression, endsWithEquals, trailingSpace) = trailingExpression(context),
              let value = Calculator.evaluate(expression), value.isFinite else { return nil }
        let formatted = Calculator.format(value)
        let insert: String
        if endsWithEquals {
            insert = (trailingSpace ? "" : " ") + formatted
        } else {
            insert = (trailingSpace ? "" : " ") + "= " + formatted
        }
        return TextSuggestion(chip: .insert(insert, replacing: 0, trailingSpace: false), label: "= " + formatted)
    }

    /// The arithmetic run at the end of `context`: digits, operators, parentheses, spaces, at least two
    /// numbers and one operator.
    static func trailingExpression(_ context: String) -> (String, Bool, Bool)? {
        let allowed = Set("0123456789.+-*/×÷x()^% =")
        let run = String(context.reversed().prefix(while: { allowed.contains($0) }).reversed())
        var expr = run.trimmingCharacters(in: .whitespaces)
        let trailingSpace = run.hasSuffix(" ")
        var endsWithEquals = false
        if expr.hasSuffix("=") {
            endsWithEquals = true
            expr = String(expr.dropLast()).trimmingCharacters(in: .whitespaces)
        }
        guard !expr.contains("=") else { return nil }
        // Leading operator chars belong to the text before, not this expression.
        while let first = expr.first, "+*/×÷x^%)".contains(first) { expr.removeFirst() }
        expr = expr.trimmingCharacters(in: .whitespaces)
        let numbers = expr.split(whereSeparator: { !($0.isNumber || $0 == ".") }).filter { !$0.isEmpty }
        let hasOperator = expr.dropFirst().contains(where: { "+-*/×÷x^%".contains($0) })
        guard numbers.count >= 2, hasOperator, expr.last.map({ $0.isNumber || $0 == ")" || $0 == "%" }) == true else {
            return nil
        }
        // Dates and phone numbers ("2024-11-21", "555-1234", "11/21") aren't sums: with only - or /, ask for
        // spaces around the operator or a trailing "=".
        let operators = Set(expr.dropFirst().filter { "+-*/×÷x^%".contains($0) })
        if operators.isSubset(of: ["-", "/"]) && !endsWithEquals && !expr.contains(" ") { return nil }
        // "x" only counts as multiply between two numbers ("3x4"), never inside words.
        if expr.contains("x") && expr.range(of: #"\dx\d|\d x \d"#, options: .regularExpression) == nil { return nil }
        return (expr, endsWithEquals, trailingSpace)
    }

    // MARK: Unit conversion

    private struct UnitRule {
        let names: [String]
        let to: String
        let convert: (Double) -> Double
    }

    private static let unitRules: [UnitRule] = [
        UnitRule(names: ["km", "kilometer", "kilometers", "kilometre", "kilometres"], to: "mi", convert: { $0 / 1.609344 }),
        UnitRule(names: ["mi", "mile", "miles"], to: "km", convert: { $0 * 1.609344 }),
        UnitRule(names: ["kg", "kgs", "kilogram", "kilograms", "kilos"], to: "lb", convert: { $0 * 2.2046226 }),
        UnitRule(names: ["lb", "lbs", "pound", "pounds"], to: "kg", convert: { $0 / 2.2046226 }),
        UnitRule(names: ["°c", "c", "celsius"], to: "°F", convert: { $0 * 9 / 5 + 32 }),
        UnitRule(names: ["°f", "f", "fahrenheit"], to: "°C", convert: { ($0 - 32) * 5 / 9 }),
        UnitRule(names: ["cm", "centimeter", "centimeters", "centimetre", "centimetres"], to: "in", convert: { $0 / 2.54 }),
        UnitRule(names: ["inch", "inches"], to: "cm", convert: { $0 * 2.54 }),
        UnitRule(names: ["ft", "foot", "feet"], to: "m", convert: { $0 * 0.3048 }),
        UnitRule(names: ["meter", "meters", "metre", "metres"], to: "ft", convert: { $0 / 0.3048 }),
        UnitRule(names: ["l", "liter", "liters", "litre", "litres"], to: "gal", convert: { $0 / 3.785411784 }),
        UnitRule(names: ["gal", "gallon", "gallons"], to: "L", convert: { $0 * 3.785411784 }),
        UnitRule(names: ["g", "gram", "grams"], to: "oz", convert: { $0 / 28.349523125 }),
        UnitRule(names: ["oz", "ounce", "ounces"], to: "g", convert: { $0 * 28.349523125 }),
        UnitRule(names: ["mph"], to: "km/h", convert: { $0 * 1.609344 }),
        UnitRule(names: ["km/h", "kph", "kmh"], to: "mph", convert: { $0 / 1.609344 }),
    ]

    /// "5 km" / "72°F" / "180 lbs" at the end of the text -> "≈ 3.1 mi". Bare "in" and "m" are skipped
    /// (too often words: "5 in the morning", "I'm 5 m…").
    static func unitChip(_ context: String) -> TextSuggestion? {
        let pattern = #"(-?\d+(?:[.,]\d+)?)\s?(°\s?[cfCF]|[a-zA-Z/]+)\s?$"#
        guard let range = context.range(of: pattern, options: .regularExpression) else { return nil }
        let match = String(context[range])
        guard let numberRange = match.range(of: #"-?\d+(?:[.,]\d+)?"#, options: .regularExpression),
              let value = Double(match[numberRange].replacingOccurrences(of: ",", with: ".")) else { return nil }
        let unit = match[numberRange.upperBound...].trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "° ", with: "°")
        // Single-letter c/f only right after the number or with a degree sign ("20C", "72°F").
        if (unit == "c" || unit == "f"), match.contains(" ") { return nil }
        guard let rule = unitRules.first(where: { $0.names.contains(unit) }) else { return nil }
        let converted = rule.convert(value)
        let formatted = Calculator.format((converted * 10).rounded() / 10)
        let text = "\(formatted) \(rule.to)".replacingOccurrences(of: " °", with: "°")
        let separator = context.hasSuffix(" ") ? "" : " "
        return TextSuggestion(chip: .insert(separator + "(\(text))", replacing: 0, trailingSpace: false), label: "≈ " + text)
    }

    // MARK: Emoji

    static func emojiChip(_ input: Input, word: String) -> TextSuggestion? {
        let target = word.isEmpty ? lastWord(input.contextBefore) : word
        guard target.count >= 2, !input.role.isSensitive, let lookup = input.emojiLookup,
              let emoji = lookup(target.lowercased())
                ?? (word.isEmpty ? nil : input.emojiMeaningLookup?(target.lowercased())) else { return nil }
        // Typing the word: the emoji replaces it (as Apple's). After a space: it's added after it.
        let replacing = word.isEmpty ? 0 : word.count
        return TextSuggestion(chip: .insert(emoji, replacing: replacing, trailingSpace: true), label: emoji)
    }
}

// MARK: - Calculator

/// Tiny recursive-descent arithmetic: + - * / × ÷ x ^ %, parentheses, decimals. No NSExpression (it raises
/// Objective-C exceptions on malformed input that Swift can't catch).
enum Calculator {
    static func evaluate(_ expression: String) -> Double? {
        // Nobody types a longer sum, and every "(" or "-" goes a call deeper: a long pasted run would overflow the stack.
        guard expression.utf8.count <= 200 else { return nil }
        var parser = Parser(Array(expression.replacingOccurrences(of: " ", with: "")))
        guard let value = parser.parseExpression(), parser.isAtEnd else { return nil }
        return value
    }

    /// "90", "3.14", "1,234.5" stays plain: "1234.5"; at most 6 decimals, trailing zeros trimmed.
    static func format(_ value: Double) -> String {
        if abs(value - value.rounded()) < 1e-9, abs(value) < 1e15 {
            return String(Int64(value.rounded()))
        }
        var s = String(format: "%.6f", value)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    private struct Parser {
        let chars: [Character]
        var i = 0
        init(_ chars: [Character]) { self.chars = chars }
        var isAtEnd: Bool { i >= chars.count }

        mutating func parseExpression() -> Double? {
            guard var value = parseTerm() else { return nil }
            while i < chars.count, chars[i] == "+" || chars[i] == "-" {
                let op = chars[i]; i += 1
                guard let rhs = parseTerm() else { return nil }
                value = op == "+" ? value + rhs : value - rhs
            }
            return value
        }

        mutating func parseTerm() -> Double? {
            guard var value = parsePower() else { return nil }
            while i < chars.count, "*/×÷x".contains(chars[i]) {
                let op = chars[i]; i += 1
                guard let rhs = parsePower() else { return nil }
                if op == "/" || op == "÷" {
                    guard rhs != 0 else { return nil }
                    value /= rhs
                } else {
                    value *= rhs
                }
            }
            return value
        }

        mutating func parsePower() -> Double? {
            guard let base = parseUnary() else { return nil }
            if i < chars.count, chars[i] == "^" {
                i += 1
                guard let exp = parsePower() else { return nil }
                return pow(base, exp)
            }
            return base
        }

        mutating func parseUnary() -> Double? {
            if i < chars.count, chars[i] == "-" {
                i += 1
                return parseUnary().map { -$0 }
            }
            return parsePostfix()
        }

        mutating func parsePostfix() -> Double? {
            guard var value = parsePrimary() else { return nil }
            while i < chars.count, chars[i] == "%" { i += 1; value /= 100 }
            return value
        }

        mutating func parsePrimary() -> Double? {
            guard i < chars.count else { return nil }
            if chars[i] == "(" {
                i += 1
                guard let value = parseExpression(), i < chars.count, chars[i] == ")" else { return nil }
                i += 1
                return value
            }
            let start = i
            while i < chars.count, chars[i].isNumber || chars[i] == "." { i += 1 }
            guard i > start else { return nil }
            return Double(String(chars[start..<i]))
        }
    }
}

// MARK: - Emoji suggestions

/// Word -> emoji for the suggestion bar, built once from the bundled CLDR emoji catalog plus a few curated
/// favourites. Only whole single-word labels ("pizza", "rocket") and curated words map, so common words
/// ("the", "face") never get an emoji.
final class EmojiSuggester {
    static let curated: [String: String] = [
        "love": "❤️", "lol": "😂", "haha": "😂", "lmao": "😂", "happy": "😊", "sad": "😢", "cry": "😭",
        "ok": "👌", "okay": "👌", "yes": "👍", "thanks": "🙏", "thank": "🙏", "please": "🙏", "congrats": "🎉",
        "congratulations": "🎉", "party": "🎉", "birthday": "🎂", "fire": "🔥", "cool": "😎", "wow": "😮",
        "omg": "😱", "kiss": "😘", "hug": "🤗", "think": "🤔", "sleep": "😴", "tired": "😴", "angry": "😠",
        "mad": "😠", "sick": "🤒", "money": "💰", "coffee": "☕️", "beer": "🍺", "wine": "🍷", "pizza": "🍕",
        "cake": "🎂", "dog": "🐶", "cat": "🐱", "sun": "☀️", "rain": "🌧️", "snow": "❄️", "heart": "❤️",
        "home": "🏠", "car": "🚗", "music": "🎵", "phone": "📱", "work": "💼", "gym": "💪", "strong": "💪",
        "win": "🏆", "smile": "😄", "laugh": "😂", "wink": "😉", "hot": "🥵", "cold": "🥶", "eyes": "👀",
        "100": "💯", "perfect": "💯", "clap": "👏", "pray": "🙏", "star": "⭐️", "sorry": "😔", "nice": "👍",
        "great": "👍", "awesome": "🤩", "yay": "🥳", "hello": "👋", "hi": "👋", "bye": "👋", "goodnight": "🌙",
    ]

    private var table: [String: String] = [:]
    private let catalog: EmojiCatalog?
    private let meaning: EmojiMeaning?

    /// `meaning`: the emoji-by-meaning table (EmojiMeaning.swift), used only with a catalog (which says which emoji
    /// this iOS can draw).
    init(catalog: EmojiCatalog?, meaning: EmojiMeaning? = nil) {
        self.catalog = catalog
        self.meaning = catalog == nil ? nil : meaning
        table = Self.curated
        guard let catalog else { return }
        for item in catalog.allItems where item.labelWords.count == 1 {
            let word = item.labelWords[0]
            if word.count >= 3, table[word] == nil { table[word] = item.glyph }
        }
    }

    /// The emoji for a word: the curated and one-word CLDR names first (exact matches win), then, with `byMeaning`,
    /// the meaning table's first emoji where the table offers it to the bar.
    func emoji(for word: String) -> String? { emoji(for: word, byMeaning: true) }

    func emoji(for word: String, byMeaning: Bool) -> String? {
        let lower = word.lowercased()
        if let exact = table[lower] { return exact }
        return byMeaning ? meaningEmoji(for: lower) : nil
    }

    /// The meaning table's first emoji for a word, where the table offers it to the bar and this iOS draws it.
    func meaningEmoji(for word: String) -> String? {
        let lower = word.lowercased()
        guard table[lower] == nil, let catalog, let entry = meaning?.entry(for: lower), entry.offersChip,
              let first = entry.emoji.first, catalog.contains(first) else { return nil }
        return first
    }

    var count: Int { table.count }
}

extension TextSuggestion {
    init(chip action: ChipAction, label: String, systemImage: String? = nil) {
        self.init(text: label, kind: .chip(action), systemImage: systemImage)
    }
}
