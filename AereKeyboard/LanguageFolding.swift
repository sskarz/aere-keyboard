import Foundation

/// Accent folding for the Spanish, French, German and Portuguese models.
///
/// Their kbdicts (W5a's `tools/build_language_model_intl.py`) keep diacritics in the keys (UTF-8, NFC, lower case:
/// "está" and "esta", "año" and "ano" are different words), with the written form (German nouns' capitals) in the
/// display forms. The decoder matches what was typed against those keys letter by letter: an accented letter in the
/// trie (two UTF-8 bytes) is read as its plain letter (`decoderLetter`) plus a small accent cost, so a word typed
/// without its accents ("cafe", "manana") finds its accented spelling, and taps on an accented key (ñ, ü) count for
/// the plain letter's column of the typed key (`foldTaps`).
enum FoldedText {
    /// The plain letter the decoder reads a character as, one for one (ß → s, æ → a, œ → o; `’` → `'`).
    static func decoderLetter(_ ch: Character) -> Character {
        if ch.isASCII { return ch }
        switch ch {
        case "’", "‘": return "'"
        case "ß", "ẞ": return ch == "ß" ? "s" : "S"
        case "æ": return "a"
        case "Æ": return "A"
        case "œ": return "o"
        case "Œ": return "O"
        case "ø": return "o"
        case "Ø": return "O"
        case "ł": return "l"
        case "Ł": return "L"
        case "đ": return "d"
        case "ı": return "i"
        default: break
        }
        guard ch.isLetter, let first = String(ch).decomposedStringWithCanonicalMapping.unicodeScalars.first,
              first.isASCII else { return ch }
        return Character(first)
    }

    /// The decoder's view of a typed word: its letters one for one as `[a-z']` bytes (nil with anything else).
    static func decoderKey(_ word: String) -> [UInt8]? {
        var out: [UInt8] = []
        out.reserveCapacity(word.count)
        for ch in word {
            let f = decoderLetter(ch)
            guard let v = f.asciiValue else { return nil }
            switch v {
            case 0x61...0x7A, 0x27: out.append(v)
            case 0x41...0x5A: out.append(v + 32)
            default: return nil
            }
        }
        return out.isEmpty ? nil : out
    }

    /// The plain letter (a-z byte) of the two-byte UTF-8 letter `lead cont` in a trie, or nil (not a Latin letter
    /// the decoder reads: a-z then stays the only alphabet).
    @inline(__always)
    static func trieLetter(lead: UInt8, cont: UInt8) -> UInt8? {
        guard lead >= 0xC2, lead <= 0xDF, cont & 0xC0 == 0x80 else { return nil }
        let scalar = (UInt32(lead & 0x1F) << 6) | UInt32(cont & 0x3F)
        guard let u = Unicode.Scalar(scalar) else { return nil }
        return decoderLetter(Character(u)).asciiValue.flatMap { (0x61...0x7A).contains($0) ? $0 : nil }
    }

    /// A word folded the way a person types it without accents ("Mañana" → "Manana", "Straße" → "Strasse").
    static func fold(word: String) -> String {
        guard !word.allSatisfy({ $0.isASCII }) else { return word }
        return word.map { ch -> String in
            switch ch {
            case "ß": return "ss"
            case "ẞ": return "SS"
            case "æ": return "ae"
            case "Æ": return "AE"
            case "œ": return "oe"
            case "Œ": return "OE"
            default: return String(decoderLetter(ch))
            }
        }.joined()
    }

    /// True when the word carries an accent or a letter of its own.
    static func hasAccent(_ word: String) -> Bool {
        word.contains { !$0.isASCII && $0.isLetter }
    }

    /// The plain letter an accented key folds to, when it is one letter ("ñ" → "n", "ü" → "u"; "ß" → nil).
    static func baseLetter(of key: String) -> String? {
        guard key.count == 1, let ch = key.first, ch.isLetter, ch != "ß" else { return nil }
        let f = String(decoderLetter(ch))
        guard f != key, f.first?.isASCII == true else { return nil }
        return f.lowercased()
    }

    /// French elisions: the clitics that drop their vowel before a vowel (W5a's tokeniser splits them off as
    /// their own tokens, "l'" + "homme").
    static let frenchElisions: Set<String> = ["l", "d", "j", "m", "n", "s", "t", "c", "ç", "qu", "jusqu", "lorsqu",
                                              "puisqu", "quoiqu"]
    /// Words with an apostrophe that are one word ("aujourd'hui", "d'accord"), never split.
    static let frenchLexical: Set<String> = ["aujourd'hui", "quelqu'un", "quelqu'une", "quelqu'uns", "presqu'île",
                                             "prud'homme", "entr'acte", "c'est-à-dire", "d'accord", "grand'mère",
                                             "grand'père", "main-d'œuvre", "hors-d'œuvre", "chef-d'œuvre"]

    /// Tap geometry (letter → log-likelihood) on the plain letters, one for one: a tap on the ñ key counts for n
    /// (keeping the n key's own reading where that is likelier).
    static func foldTaps(_ taps: [Character: Double]) -> [Character: Double] {
        var out: [Character: Double] = [:]
        out.reserveCapacity(taps.count)
        for (letter, value) in taps {
            let f = Character(String(decoderLetter(letter)).lowercased())
            out[f] = max(out[f] ?? -.infinity, value)
        }
        return out
    }
}

/// Keys with more than one accented spelling, most frequent first: W5a's `<locale>.accents.tsv` ("fold<TAB>key<TAB>key…",
/// every key whose plain-letter fold is `fold`). The keyboard doesn't load it (the decoder finds a word's accented
/// spellings itself, `AutocorrectDecoder.unicodeCorrections`, at no memory cost); tests and tools read it.
struct AccentVariants: Sendable {
    private let table: [String: [String]]

    init(table: [String: [String]]) { self.table = table }

    init(parsing text: String) {
        var table: [String: [String]] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let parts = line.split(separator: "\t").map(String.init)
            if parts.count >= 2 { table[parts[0]] = Array(parts.dropFirst()) }
        }
        self.table = table
    }

    static let empty = AccentVariants(table: [:])

    /// The keys whose fold is `fold`, most frequent first.
    func keys(folding fold: String) -> [String]? { table[fold] }

    var count: Int { table.count }
}

/// Words spelled the same in English and another language ("son", "die", "come", "pan"), from W5a's
/// `en_<code>.homographs.tsv` ("key<TAB>lnP_en<TAB>lnP_other"): a valid word of either is never corrected, and in the
/// sentence-language estimate a homograph counts only by half its odds (it says little about the language).
struct CrossLanguageHomographs: Sendable {
    /// "en_es" → key → (ln P in English, ln P in the other language).
    private let tables: [String: [String: (Double, Double)]]

    init(tables: [String: [String: (Double, Double)]]) { self.tables = tables }

    static func parse(_ text: String) -> [String: (Double, Double)] {
        var table: [String: (Double, Double)] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let parts = line.split(separator: "\t")
            guard parts.count >= 3, let a = Double(parts[1]), let b = Double(parts[2]) else { continue }
            table[String(parts[0])] = (a, b)
        }
        return table
    }

    static let empty = CrossLanguageHomographs(tables: [:])

    static func pairName(_ a: KeyboardLanguage, _ b: KeyboardLanguage) -> String? {
        // Telugu in English letters shares hundreds of words with English and has no list: both models' odds decide.
        if a == .telugu || b == .telugu { return nil }
        if a == .english { return "en_\(b.rawValue)" }
        if b == .english { return "en_\(a.rawValue)" }
        return nil
    }

    /// ln P of the key in each of `a` and `b` when it is a listed homograph of the pair.
    func odds(_ key: String, _ a: KeyboardLanguage, _ b: KeyboardLanguage) -> (Double, Double)? {
        guard let name = Self.pairName(a, b), let entry = tables[name]?[key] else { return nil }
        return a == .english ? entry : (entry.1, entry.0)
    }

    func isHomograph(_ key: String, _ a: KeyboardLanguage, _ b: KeyboardLanguage) -> Bool { odds(key, a, b) != nil }

    var isEmpty: Bool { tables.isEmpty }
}
