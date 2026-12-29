import CryptoKit
import XCTest

/// The non-English language data (es_ES, fr_FR, de_DE, pt_BR: kbdict, accent map, English homographs) loads with
/// the English loader's API and gives sane probabilities, and en_US.kbdict is unchanged. Built by
/// tools/fetch_language_data_intl.sh; see docs/research/language-data.md. String literals are kept to short labels
/// and non-English words, so the English build's eval exclusion (it drops training lines matching any literal of
/// AereKeyboardTests/*.swift) can't drop real English text.
final class LanguageDataTests: XCTestCase {
    private struct Case {
        let language: KeyboardLanguage
        let resource: String
        let code: String
        /// Words that must be in the vocabulary with this display form.
        let display: [String: String]
        /// (context, expected among the top 8 next words); "<s>" is the sentence start.
        let next: [([String], String)]
        /// (context, likelier word, less likely word).
        let ranked: [([String], String, String)]
        /// (ASCII fold, a word the accent map must list for it).
        let accents: [(String, String)]
        let homograph: String
    }

    private let cases: [Case] = [
        Case(language: .spanish, resource: "es_ES", code: "es",
             display: ["está": "está", "año": "año", "españa": "España", "whatsapp": "WhatsApp"],
             next: [(["muchas"], "veces"), (["buenos"], "días"), (["<s>", "cómo"], "puedo")],
             ranked: [(["me"], "gusta", "gustan"), (["<s>"], "no", "año")],
             accents: [("esta", "está"), ("ano", "año"), ("que", "qué")], homograph: "no"),
        Case(language: .french, resource: "fr_FR", code: "fr",
             display: ["café": "café", "l'": "l'", "aujourd'hui": "aujourd'hui", "peut-être": "peut-être"],
             next: [(["<s>", "j'"], "ai"), (["c'"], "est"), (["il", "y"], "a")],
             ranked: [(["c'"], "est", "sont"), (["<s>"], "je", "très")],
             accents: [("cafe", "café"), ("tres", "très"), ("ca", "ça")], homograph: "message"),
        Case(language: .german, resource: "de_DE", code: "de",
             display: ["haus": "Haus", "straße": "Straße", "für": "für", "e-mail": "E-Mail"],
             next: [(["vielen"], "Dank"), (["guten"], "Tag"), (["<s>", "ich"], "habe")],
             ranked: [(["wie", "geht"], "es", "Haus"), (["<s>"], "ich", "für")],
             accents: [("fur", "für"), ("fuer", "für"), ("strasse", "straße")], homograph: "hand"),
        Case(language: .portuguese, resource: "pt_BR", code: "pt",
             display: ["você": "você", "não": "não", "coração": "coração", "brasil": "Brasil"],
             next: [(["<s>", "eu"], "acho"), (["muito"], "bem"), (["tudo"], "isso")],
             ranked: [(["<s>", "eu"], "não", "nós"), (["muito"], "obrigado", "obrigados")],
             accents: [("voce", "você"), ("nao", "não"), ("e", "é")], homograph: "a"),
    ]

    private func resourceURL(_ name: String, _ ext: String) throws -> URL {
        let bundles = [Bundle(for: LanguageDataTests.self), Bundle(for: LanguageModel.self), Bundle.main]
        return try XCTUnwrap(bundles.lazy.compactMap { $0.url(forResource: name, withExtension: ext) }.first,
                             "\(name).\(ext) missing")
    }

    /// The accent map: ASCII fold → keys, most frequent first.
    private func accentMap(_ resource: String) throws -> [String: [String]] {
        let text = try String(contentsOf: resourceURL("\(resource).accents", "tsv"), encoding: .utf8)
        var map: [String: [String]] = [:]
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let cols = line.split(separator: "\t").map(String.init)
            map[cols[0]] = Array(cols.dropFirst())
        }
        return map
    }

    private func context(_ lm: LanguageModel, _ words: [String]) throws -> LanguageModel.NGramContext {
        var ctx = LanguageModel.NGramContext.none
        for w in words {
            let id = w == "<s>" ? lm.sentenceStartID : try XCTUnwrap(lm.wordID(w), "no \(w)")
            ctx = ctx.appending(id)
        }
        return ctx
    }

    func testEnglishModelIsUnchanged() throws {
        let url = try resourceURL("en_US", "kbdict")
        let digest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, "a58e748904ccd40c7f79ec7d90caa24aff2be9fe53b0ff475893023f739f0128")
        let en = try XCTUnwrap(LanguageModel.shared)
        XCTAssertFalse(en.keysAreUnicode)
        XCTAssertEqual(en.lookupKey(for: "Don’t"), LanguageModel.key(for: "Don’t"))
        XCTAssertNil(en.lookupKey(for: "café"), "ASCII keys")
        XCTAssertNotNil(en.wordID("don't"))
        XCTAssertEqual(LanguageModel.resourceName(for: .english), "en_US")
        XCTAssertEqual(LanguageModel.bundled(resourceName: "en_US")?.vocabularySize, en.vocabularySize)
    }

    func testEachLanguageModelLoadsWithSaneProbabilities() throws {
        var totalBytes = 0
        for c in cases {
            XCTAssertEqual(LanguageModel.resourceName(for: c.language), c.resource)
            let lm = try XCTUnwrap(LanguageModel.bundled(resourceName: c.resource), "no \(c.resource)")
            XCTAssertTrue(lm.keysAreUnicode, c.resource)
            XCTAssertGreaterThanOrEqual(lm.vocabularySize, 40_000, c.resource)
            // Size budget: kbdict + accent map + homographs <= 6 MB per language.
            var bytes = lm.byteCount
            for (name, ext) in [("\(c.resource).accents", "tsv"), ("en_\(c.code).homographs", "tsv")] {
                bytes += try XCTUnwrap(try resourceURL(name, ext).resourceValues(forKeys: [.fileSizeKey]).fileSize)
            }
            XCTAssertLessThanOrEqual(bytes, 6_000_000, c.resource)
            totalBytes += bytes

            for (key, display) in c.display {
                let id = try XCTUnwrap(lm.wordID(key), "\(c.resource) \(key)")
                XCTAssertEqual(lm.displayForm(of: id), display, c.resource)
                XCTAssertEqual(lm.wordID(display), id, "display \(display)")
                if !display.contains("ß") {  // "STRASSE" is the spelling, not the key, of "straße"
                    XCTAssertEqual(lm.wordID(display.uppercased()), id, "upper \(display)")
                }
            }
            // NFD input (decomposed accents) finds the same word.
            if let accented = c.display.keys.first(where: { $0.unicodeScalars.contains { $0.value > 0x7F } }) {
                XCTAssertEqual(lm.wordID(accented.decomposedStringWithCanonicalMapping), lm.wordID(accented), c.resource)
            }
            for (ctxWords, expected) in c.next {
                let ids = lm.nextWordIDs(context: try context(lm, ctxWords), limit: 8)
                XCTAssertTrue(ids.contains(try XCTUnwrap(lm.wordID(expected))),
                              "\(expected) \(ctxWords) \(ids)")
            }
            for (ctxWords, better, worse) in c.ranked {
                let rows = lm.rows(for: try context(lm, ctxWords))
                let a = lm.logProb(try XCTUnwrap(lm.wordID(better)), rows: rows)
                let b = lm.logProb(try XCTUnwrap(lm.wordID(worse)), rows: rows)
                XCTAssertGreaterThan(a, b, "\(better) \(worse)")
            }
            // Each context's distribution sums to about 1 (backoff weights normalise it).
            for ctxWords in c.next.map(\.0) {
                let rows = lm.rows(for: try context(lm, ctxWords))
                var sum: Double = 0
                for id in 0..<lm.vocabularySize { sum += exp(Double(lm.logProb(id, rows: rows))) }
                XCTAssertEqual(sum, 1, accuracy: 0.06, "sum \(ctxWords)")
            }
            // Completions and the trie walk UTF-8 prefixes.
            let (fold, word) = c.accents[0]
            let prefix = String(word.prefix(max(1, word.count - 1)))
            XCTAssertTrue(lm.completions(prefix: prefix, limit: 40).contains { $0.word == word },
                          "completions \(prefix)")
            // Swipe buckets fold the first and last letters ("für" is in the f…r bucket).
            let id = try XCTUnwrap(lm.wordID(word))
            let letters = Array(fold)
            let n = word.count
            XCTAssertTrue(lm.candidates(first: letters.first!, last: Character(String(word.last!)), lengthRange: n...n).contains(id)
                          || word.last == "ß", "swipe \(word)")
        }
        XCTAssertLessThanOrEqual(totalBytes, 24_000_000)
    }

    /// Telugu in English letters: plain a-z keys, several spellings of a word side by side, no accents or homographs.
    func testTeluguModelLoadsWithSaneProbabilities() throws {
        let lm = try XCTUnwrap(LanguageModel.bundled(resourceName: "te_Latn"))
        XCTAssertGreaterThanOrEqual(lm.vocabularySize, 30_000)
        XCTAssertLessThanOrEqual(lm.byteCount, 4_000_000)
        let letters = try XCTUnwrap(try resourceURL("te_Latn", "letters").resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertLessThanOrEqual(letters, 25_000)
        for word in ["nenu", "vastanu", "vasthanu", "chestunnav", "chesthunnav", "ledu", "ledhu", "baagundi", "bagundi"] {
            XCTAssertNotNil(lm.wordID(word), word)
        }
        let rows = lm.rows(for: try context(lm, ["nenu", "repu"]))
        XCTAssertGreaterThan(lm.logProb(try XCTUnwrap(lm.wordID("vastanu")), rows: rows),
                             lm.logProb(try XCTUnwrap(lm.wordID("vastadu")), rows: rows))
        for words in [["<s>"], ["nenu"], ["nenu", "repu"]] {
            let rows = lm.rows(for: try context(lm, words))
            var sum: Double = 0
            for id in 0..<lm.vocabularySize { sum += exp(Double(lm.logProb(id, rows: rows))) }
            XCTAssertEqual(sum, 1, accuracy: 0.06, "sum \(words)")
        }
    }

    func testAccentMapsAndHomographs() throws {
        for c in cases {
            let lm = try XCTUnwrap(LanguageModel.bundled(resourceName: c.resource))
            let map = try accentMap(c.resource)
            XCTAssertGreaterThan(map.count, 5_000, c.resource)
            for (fold, word) in c.accents {
                XCTAssertTrue(map[fold, default: []].contains(word), "\(fold) \(map[fold] ?? [])")
            }
            for keys in map.values.prefix(2_000) {
                for k in keys { XCTAssertNotNil(lm.wordID(k), "accent \(k)") }
            }
            let text = try String(contentsOf: resourceURL("en_\(c.code).homographs", "tsv"), encoding: .utf8)
            let rows = text.split(separator: "\n").filter { !$0.hasPrefix("#") }.map { $0.split(separator: "\t") }
            XCTAssertGreaterThan(rows.count, 1_000, c.resource)
            XCTAssertTrue(rows.allSatisfy { $0.count == 3 && Float($0[1]) != nil && Float($0[2]) != nil })
            XCTAssertTrue(rows.contains { $0[0] == Substring(c.homograph) }, "homograph \(c.homograph)")
        }
    }
}
