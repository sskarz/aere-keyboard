import UIKit

/// The letter keys of one typing language: its rows, its touch-and-hold accents and the 123-page holds that differ
/// from English's, as Apple's own keyboard for that language has them (iOS 27.2 simulator observations, ported from
/// Hex's `KeyboardLanguage.swift`, MIT; see THIRD_PARTY_NOTICES.md).
///
/// English is `KeyboardLayoutData` itself (`TypingLanguageLayout.english` reads its rows and its alternates function
/// unchanged), so an English-only keyboard draws and behaves exactly as before.
///
/// - Spanish: Apple's "QWERTY – Español", ñ ending row 2 (ten keys edge to edge, like row 1).
/// - French: Apple's "AZERTY – French": row 2 ends in M, row 3 is W–N plus the apostrophe key (`FrenchApostropheKey`).
/// - German: Apple's "QWERTZ – Deutsch": ü ending row 1, ö ä ending row 2 (eleven keys a row), Y–M on row 3.
/// - Portuguese: QWERTY, English's rows, with Portuguese holds (ç on a held c, ã õ on a and o).
/// - Telugu (in English letters): English's keys and holds, all of them.
/// The 123 and #+= pages are English's in all of them (Hex's observation); only some held symbols differ.
struct TypingLanguageLayout: Equatable {
    let language: KeyboardLanguage
    /// Three letter rows, lowercase.
    let letterRows: [[String]]
    /// Letter holds, base first (lowercase). Empty for English, which uses `KeyboardLayoutData.alternates`.
    let letterHolds: [String: [String]]
    /// Held 123 / #+= keys whose options differ from English's.
    let symbolHolds: [String: [String]]

    /// English's rows and holds (`KeyboardLayoutData`), byte for byte.
    var isEnglish: Bool { language == .english }
    /// Typed on English's own keys, holds included (Telugu in English letters).
    private var hasEnglishKeys: Bool { language == .english || language == .telugu }

    /// The key-flick table this layout uses (`KeyFlickLayout` raw values in `KeyFlicks.swift`: "qwerty", "qwertz",
    /// "azerty"); the grid sets its `flickLayout` from it. ü ö ä ñ and French's apostrophe key have no flick in Apple's
    /// tables.
    var flickLayoutName: String {
        switch letterRows.first?.first {
        case "a": return "azerty"
        default: return letterRows.first?.contains("z") == true && letterRows.first?.firstIndex(of: "z") == 5 ? "qwertz" : "qwerty"
        }
    }

    /// Rows with English's 10 / 9 / 7 shape: the grid draws them with its original (English) geometry.
    var hasEnglishShape: Bool { letterRows.map(\.count) == [10, 9, 7] }

    static let english = TypingLanguageLayout(language: .english, letterRows: KeyboardLayoutData.letterRows,
                                              letterHolds: [:], symbolHolds: [:])

    /// The layout a language types on by itself. Languages without one of their own (Italian, Dutch, ...: not
    /// offered for typing yet, `TypingLanguageSupport`) get English's.
    static func forLanguage(_ language: KeyboardLanguage) -> TypingLanguageLayout {
        switch language {
        case .spanish:
            return TypingLanguageLayout(language: .spanish, letterRows: rows("qwertyuiop", "asdfghjklñ", "zxcvbnm"),
                                        letterHolds: spanishHolds, symbolHolds: ordinalHolds)
        case .french:
            return TypingLanguageLayout(language: .french,
                                        letterRows: rows("azertyuiop", "qsdfghjklm", "wxcvbn" + FrenchApostropheKey.key),
                                        letterHolds: frenchHolds, symbolHolds: frenchSymbolHolds)
        case .german:
            return TypingLanguageLayout(language: .german, letterRows: rows("qwertzuiopü", "asdfghjklöä", "yxcvbnm"),
                                        letterHolds: germanHolds, symbolHolds: germanSymbolHolds)
        case .portuguese:
            return TypingLanguageLayout(language: .portuguese, letterRows: KeyboardLayoutData.letterRows,
                                        letterHolds: portugueseHolds, symbolHolds: ordinalHolds.filter { $0.key != "0" })
        case .telugu:
            return TypingLanguageLayout(language: .telugu, letterRows: KeyboardLayoutData.letterRows, letterHolds: [:],
                                        symbolHolds: [:])
        default:
            return .english
        }
    }

    /// The layout typed on while `active` is the language being written in and `enabled` are the user's languages.
    /// Bilingual typing uses the primary language's layout for both (Apple and Gboard do: Spanish added to the
    /// English keyboard is QWERTY with ñ on a held n), with the other language's own letters held on their base
    /// letter (German's ä ö ü on a, o, u; Spanish's ñ on n).
    static func resolve(primary: KeyboardLanguage, partner: KeyboardLanguage?) -> TypingLanguageLayout {
        let base = forLanguage(primary)
        guard let partner, partner != primary else { return base }
        let other = forLanguage(partner)
        let shown = Set(base.letterRows.joined())
        // Each of the partner's own keys that isn't on this layout is held on its base letter, right after it.
        var extra: [String: [String]] = [:]
        for letter in other.letterRows.joined() where !shown.contains(letter) {
            guard let baseLetter = FoldedText.baseLetter(of: letter), shown.contains(baseLetter) else { continue }
            extra[baseLetter, default: []].append(letter)
        }
        // The partner's other accents, after the layout's own.
        for (key, list) in other.letterHolds where shown.contains(key) {
            for alt in list.dropFirst() where !(extra[key]?.contains(alt) ?? false) { extra[key, default: []].append(alt) }
        }
        guard !extra.isEmpty || !other.symbolHolds.isEmpty else { return base }
        var holds = base.letterHolds
        if base.hasEnglishKeys {
            // English holds come from `KeyboardLayoutData`; spell them out so the extras can be merged in.
            for letter in Set(base.letterRows.joined()).union(extra.keys) {
                let list = KeyboardLayoutData.alternates(for: letter, isUppercased: false, includeTopRowNumbers: false)
                if !list.isEmpty { holds[letter] = list }
            }
        }
        for (key, list) in extra {
            var merged = holds[key] ?? [key]
            var own = 1
            for alt in list {
                // The partner's own letter goes right after the base (ñ on a held n, ü on u); its other accents at
                // the end.
                if other.letterRows.joined().contains(alt) {
                    merged.removeAll { $0 == alt }
                    merged.insert(alt, at: min(own, merged.count))
                    own += 1
                } else if !merged.contains(alt) {
                    merged.append(alt)
                }
            }
            holds[key] = merged
        }
        var symbols = base.symbolHolds
        for (key, list) in other.symbolHolds where symbols[key] == nil { symbols[key] = list }
        return TypingLanguageLayout(language: base.language, letterRows: base.letterRows, letterHolds: holds,
                                    symbolHolds: symbols)
    }

    /// Long-press alternates for a key on this layout (`KeyboardLayoutData.alternates` for English).
    func alternates(for rawKey: String, isUppercased: Bool, includeTopRowNumbers: Bool,
                    includeLetterSymbols: Bool = false) -> [String] {
        if hasEnglishKeys && letterHolds.isEmpty && symbolHolds.isEmpty {
            return KeyboardLayoutData.alternates(for: rawKey, isUppercased: isUppercased,
                                                 includeTopRowNumbers: includeTopRowNumbers,
                                                 includeLetterSymbols: includeLetterSymbols)
        }
        let lower = rawKey.lowercased()
        var list: [String] = []
        if includeTopRowNumbers, let digit = topRowDigit(for: lower) { list.append(digit) }
        if includeLetterSymbols, let symbol = letterSymbol(for: lower) { list.append(symbol) }
        let own = letterHolds[lower] ?? symbolHolds[rawKey]
            ?? KeyboardLayoutData.alternates(for: rawKey, isUppercased: false, includeTopRowNumbers: false)
        if !own.isEmpty {
            for item in own {
                let formatted = isUppercased && item.count == 1 ? Self.uppercase(item) : item
                if !list.contains(formatted) { list.append(formatted) }
            }
        } else if !list.isEmpty {
            let formatted = isUppercased ? Self.uppercase(rawKey) : rawKey
            if !list.contains(formatted) { list.append(formatted) }
        }
        return list
    }

    /// "ß" in capitals is "ẞ" (Apple's uppercase S leaves it out; Hex keeps it); every other letter its own capital.
    static func uppercase(_ s: String) -> String { s == "ß" ? "ẞ" : s.uppercased() }

    /// The digit hint of a top-row key: by its position in row 1 (q–p on QWERTY, a–p on AZERTY; German's ü none).
    func topRowDigit(for lowerKey: String) -> String? {
        if hasEnglishKeys { return KeyboardLayoutData.topRowDigitMap[lowerKey] }
        guard let i = letterRows[0].firstIndex(of: lowerKey), i < 10 else { return nil }
        return KeyboardLayoutData.numberStrip[i]
    }

    /// Symbols on letters (Gboard's), by the key's position on English's rows.
    func letterSymbol(for lowerKey: String) -> String? {
        if hasEnglishKeys { return KeyboardLayoutData.letterSymbolMap[lowerKey] }
        for (r, row) in letterRows.enumerated() where r > 0 {
            guard let i = row.firstIndex(of: lowerKey), i < KeyboardLayoutData.letterRows[r].count else { continue }
            return KeyboardLayoutData.letterSymbolMap[KeyboardLayoutData.letterRows[r][i]]
        }
        return nil
    }

    private static func rows(_ a: String, _ b: String, _ c: String) -> [[String]] {
        [a, b, c].map { $0.map(String.init) }
    }

    // MARK: Holds (Apple's, as Hex observed them on the iOS 27.2 simulator)

    private static let spanishHolds: [String: [String]] = [
        "e": ["e", "é", "è", "ë", "ê", "ę", "ė", "ē"],
        "u": ["u", "ú", "ü", "ù", "û", "ū"],
        "i": ["i", "í", "ï", "ì", "î", "į", "ī"],
        "o": ["o", "ó", "ö", "ò", "ô", "õ", "ø", "œ", "ō", "º"],
        "a": ["a", "á", "à", "ä", "â", "ã", "å", "ą", "æ", "ā", "ª"],
        "s": ["s", "š"],
        "d": ["d", "đ"],
        "l": ["l", "l·l"],
        "c": ["c", "ç", "ć", "č"],
        "n": ["n", "ń"],
    ]

    private static let germanHolds: [String: [String]] = [
        "e": ["e", "é", "è", "ê", "ë", "ė"],
        "u": ["u", "û", "ù", "ú", "ū"],
        "i": ["i", "î", "ï", "í", "ī", "ì"],
        "o": ["o", "ô", "ò", "ó", "õ", "œ", "ø", "ō"],
        "a": ["a", "à", "á", "â", "æ", "ã", "å", "ā"],
        "s": ["s", "ß", "ś", "š"],
        "y": ["y", "ÿ"],
        "c": ["c", "ç", "ć", "č"],
        "n": ["n", "ñ", "ń"],
    ]

    private static let frenchHolds: [String: [String]] = [
        "a": ["a", "à", "â", "æ", "á", "ä", "ã", "å", "ā", "ª"],
        "e": ["e", "é", "è", "ê", "ë", "ę", "ė", "ē"],
        "y": ["y", "ÿ"],
        "u": ["u", "û", "ù", "ü", "ú", "ū"],
        "i": ["i", "î", "ï", "ì", "í", "į", "ī"],
        "o": ["o", "ö", "ô", "œ", "ò", "ó", "õ", "ø", "ō", "º"],
        "c": ["c", "ç", "ć", "č"],
        "n": ["n", "ñ", "ń"],
        FrenchApostropheKey.key: [FrenchApostropheKey.key, "\u{02CB}", "\u{02C6}", "\u{00A8}"],
    ]

    private static let portugueseHolds: [String: [String]] = [
        "e": ["e", "é", "ê", "è", "ę", "ė", "ē", "ë"],
        "u": ["u", "ú", "ü", "ù", "û", "ū"],
        "i": ["i", "í", "î", "ì", "ï", "į", "ī"],
        "o": ["o", "ô", "ó", "õ", "ò", "ö", "œ", "ø", "ō", "º"],
        "a": ["a", "á", "ã", "à", "â", "ä", "å", "æ", "ª"],
        "c": ["c", "ç"],
        "n": ["n", "ñ"],
    ]

    private static let ordinalHolds: [String: [String]] = [
        "1": ["1", "1º", "1ª"], "2": ["2", "2º", "2ª"], "3": ["3", "3º", "3ª"], "4": ["4", "4º", "4ª"],
        "5": ["5", "5º", "5ª"], "6": ["6", "6ª", "6º"], "7": ["7", "7ª", "7º"], "8": ["8", "8ª", "8º"],
        "9": ["9", "9º", "9ª"], "0": ["0", "0º", "°", "0ª"],
    ]

    private static let germanSymbolHolds: [String: [String]] = [
        "\"": ["\"", "„", "“", "”", "«", "»"],
        "'": ["'", "’", "‚", "‹", "›", "‘", "`"],
    ]

    private static let frenchSymbolHolds: [String: [String]] = [
        "\"": ["\"", "»", "«", "”", "“", "„"],
        ".": [".", "…", "·"],
    ]
}

/// The apostrophe key ending row 3 of Apple's French AZERTY (Hex's `FrenchTyping`, MIT). Right after a letter it
/// types the apostrophe (’ where the field curls quotes, ' otherwise) and shows ’; anywhere else it types the
/// acute accent ´ itself, never as a dead key. It is no letter: the decoder, the touch model and swipe never see it.
enum FrenchApostropheKey {
    static let key = "\u{00B4}"

    /// What the key types after `before` (the text before the cursor).
    static func typed(after before: String?, smartQuotes: Bool = true) -> String {
        guard before?.last?.isLetter == true else { return key }
        return smartQuotes ? "’" : "'"
    }

    /// Its keycap after `before`.
    static func keycap(after before: String?) -> String {
        before?.last?.isLetter == true ? "’" : key
    }
}

/// What Aere can do in each language when typing. A language is only offered for typing when it has a layout; its
/// autocorrect and predictions need its language model (`<code>.kbdict`, W5a's data), and stay off without one
/// rather than "correcting" it into English.
enum TypingLanguageSupport {
    /// The languages the Languages page offers for typing (the owner's ES, FR, DE and PT, then Telugu in
    /// English letters).
    static let typingLanguages: [KeyboardLanguage] = [.english, .spanish, .french, .german, .portuguese, .telugu]

    static func hasLayout(_ language: KeyboardLanguage) -> Bool { typingLanguages.contains(language) }

    /// The name the space bar shows for a moment after switching (Apple's: the language's own name).
    static func spaceBarName(_ language: KeyboardLanguage) -> String {
        switch language {
        case .english: return "English"
        case .spanish: return "Español"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .portuguese: return "Português"
        default: return language.endonym
        }
    }

    /// Two-letter tag for the language key and the bilingual space bar ("EN · ES").
    static func shortTag(_ language: KeyboardLanguage) -> String { String(language.rawValue.prefix(2)).uppercased() }

    /// The return key's word labels in the keyboard's language (Apple localises them with the keyboard: [est], to
    /// confirm on a device). The default return key is a glyph in every language.
    static func returnLabel(_ english: String, for language: KeyboardLanguage) -> String {
        let table: [String: [KeyboardLanguage: String]] = [
            "done": [.spanish: "OK", .french: "OK", .german: "Fertig", .portuguese: "OK"],
            "next": [.spanish: "siguiente", .french: "suivant", .german: "weiter", .portuguese: "seguinte"],
            "join": [.spanish: "unirse", .french: "rejoindre", .german: "beitreten", .portuguese: "entrar"],
            "route": [.spanish: "ruta", .french: "itinéraire", .german: "Route", .portuguese: "rota"],
            "call": [.spanish: "llamar", .french: "appeler", .german: "anrufen", .portuguese: "ligar"],
        ]
        return table[english]?[language] ?? english
    }
}

extension ReturnKeyAppearance {
    /// The same key with its word label in `language` (English unchanged).
    func localized(for language: KeyboardLanguage) -> ReturnKeyAppearance {
        guard language != .english, let label else { return self }
        return ReturnKeyAppearance(label: TypingLanguageSupport.returnLabel(label, for: language), systemImage: systemImage,
                                   isHighlighted: isHighlighted, isDisabledAppearance: isDisabledAppearance)
    }
}
