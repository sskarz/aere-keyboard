import UIKit
import XCTest

/// Typing in Spanish, French, German and Portuguese, and bilingual mixed typing (docs/research/typing-languages-and-
/// bilingual.md): the layouts, the accent holds, the Unicode-keyed models, accent restoration, and typing replays
/// through the real path (grid hit-testing → view model → engine) against small fixture models
/// (`AereKeyboardTests/Fixtures/*_fixture.kbdict`, built by tools/make_kbdict_fixture.py from our own text). The
/// fixture numbers measure the mechanics; rerun the replays once W5a's real models are in the bundle.
@MainActor
final class TypingLanguagesTests: XCTestCase {
    static let languages: [KeyboardLanguage] = [.spanish, .french, .german, .portuguese]

    static func fixture(_ language: KeyboardLanguage) throws -> TypingLanguageResources {
        let bundle = Bundle(for: TypingLanguagesTests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "\(language.rawValue)_fixture", withExtension: "kbdict"),
                                "fixture for \(language.rawValue)")
        let model = try XCTUnwrap(LanguageModel(url: url))
        return TypingLanguageResources(language: language, model: model, accents: .empty)
    }

    override func setUp() async throws {
        try await super.setUp()
        for language in Self.languages { TypingLanguageResources.overrides[language] = try Self.fixture(language) }
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = true
        AppGroupConfig.showNumberRow = false
        AppGroupConfig.doubleSpacePeriodEnabled = false
        TextPredictionEngine.boundaryPrefetch = false
    }

    override func tearDown() async throws {
        // Every other test types English alone.
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings()
        AppGroupConfig.activeTypingLanguage = nil
        TypingLanguageResources.overrides = [:]
        TextPredictionEngine.boundaryPrefetch = true
        AppGroupConfig.doubleSpacePeriodEnabled = true
        try await super.tearDown()
    }

    // MARK: - Layouts

    func testEnglishLayoutIsKeyboardLayoutDataExactly() {
        let english = TypingLanguageLayout.english
        XCTAssertEqual(english.letterRows, KeyboardLayoutData.letterRows)
        XCTAssertTrue(english.hasEnglishShape)
        let keys: [String] = Array(KeyboardLayoutData.letterRows.joined()) + Array(KeyboardLayoutData.numberRows.joined())
            + Array(KeyboardLayoutData.symbolRows.joined())
        for key in keys {
            for upper in [false, true] {
                for digits in [false, true] {
                    for symbols in [false, true] {
                        XCTAssertEqual(english.alternates(for: key, isUppercased: upper, includeTopRowNumbers: digits,
                                                          includeLetterSymbols: symbols),
                                       KeyboardLayoutData.alternates(for: key, isUppercased: upper,
                                                                     includeTopRowNumbers: digits,
                                                                     includeLetterSymbols: symbols), key)
                    }
                }
            }
            XCTAssertEqual(english.topRowDigit(for: key), KeyboardLayoutData.topRowDigitMap[key])
            XCTAssertEqual(english.letterSymbol(for: key), KeyboardLayoutData.letterSymbolMap[key])
        }
        XCTAssertEqual(TypingLanguageLayout.resolve(primary: .english, partner: nil), .english)
    }

    func testAppleLayoutsPerLanguage() {
        let es = TypingLanguageLayout.forLanguage(.spanish)
        XCTAssertEqual(es.letterRows.map { $0.joined() }, ["qwertyuiop", "asdfghjklñ", "zxcvbnm"])
        let fr = TypingLanguageLayout.forLanguage(.french)
        XCTAssertEqual(fr.letterRows.map { $0.joined() }, ["azertyuiop", "qsdfghjklm", "wxcvbn´"])
        let de = TypingLanguageLayout.forLanguage(.german)
        XCTAssertEqual(de.letterRows.map { $0.joined() }, ["qwertzuiopü", "asdfghjklöä", "yxcvbnm"])
        let pt = TypingLanguageLayout.forLanguage(.portuguese)
        XCTAssertEqual(pt.letterRows, KeyboardLayoutData.letterRows)
        XCTAssertTrue(pt.hasEnglishShape)
        XCTAssertFalse(es.hasEnglishShape || fr.hasEnglishShape || de.hasEnglishShape)
        // AZERTY's digits follow row 1's positions; QWERTZ's ü has none.
        XCTAssertEqual(fr.topRowDigit(for: "a"), "1")
        XCTAssertEqual(fr.topRowDigit(for: "z"), "2")
        XCTAssertNil(de.topRowDigit(for: "ü"))
        XCTAssertEqual(de.topRowDigit(for: "z"), "6")
    }

    func testAccentHoldsPerLanguage() {
        XCTAssertEqual(TypingLanguageLayout.forLanguage(.spanish).alternates(for: "a", isUppercased: false, includeTopRowNumbers: false).prefix(2),
                       ["a", "á"])
        XCTAssertEqual(TypingLanguageLayout.forLanguage(.french).alternates(for: "e", isUppercased: false, includeTopRowNumbers: false).prefix(3),
                       ["e", "é", "è"])
        XCTAssertEqual(TypingLanguageLayout.forLanguage(.german).alternates(for: "s", isUppercased: true, includeTopRowNumbers: false).prefix(2),
                       ["S", "ẞ"])
        XCTAssertEqual(TypingLanguageLayout.forLanguage(.portuguese).alternates(for: "c", isUppercased: false, includeTopRowNumbers: false),
                       ["c", "ç"])
        // The 123 page: Spanish ordinals, German quotes.
        XCTAssertEqual(TypingLanguageLayout.forLanguage(.spanish).alternates(for: "1", isUppercased: false, includeTopRowNumbers: false),
                       ["1", "1º", "1ª"])
        XCTAssertEqual(TypingLanguageLayout.forLanguage(.german).alternates(for: "\"", isUppercased: false, includeTopRowNumbers: false).prefix(2),
                       ["\"", "„"])
        // A key with no holds of its own still gets English's (".com" on ".").
        XCTAssertTrue(TypingLanguageLayout.forLanguage(.german).alternates(for: ".", isUppercased: false, includeTopRowNumbers: false).contains(".com"))
    }

    func testBilingualLayoutIsThePrimarysWithThePartnersLetterHeld() {
        let enES = TypingLanguageLayout.resolve(primary: .english, partner: .spanish)
        XCTAssertEqual(enES.letterRows, KeyboardLayoutData.letterRows, "English first: QWERTY")
        XCTAssertEqual(enES.alternates(for: "n", isUppercased: false, includeTopRowNumbers: false).prefix(2), ["n", "ñ"])
        let enDE = TypingLanguageLayout.resolve(primary: .english, partner: .german)
        XCTAssertEqual(enDE.alternates(for: "u", isUppercased: false, includeTopRowNumbers: false)[1], "ü")
        let enFR = TypingLanguageLayout.resolve(primary: .english, partner: .french)
        XCTAssertTrue(enFR.alternates(for: "c", isUppercased: false, includeTopRowNumbers: false).contains("ç"))
        let deEN = TypingLanguageLayout.resolve(primary: .german, partner: .english)
        XCTAssertEqual(deEN.letterRows, TypingLanguageLayout.forLanguage(.german).letterRows, "German first: QWERTZ")
        let frEN = TypingLanguageLayout.resolve(primary: .french, partner: .english)
        XCTAssertEqual(frEN.letterRows[0].first, "a", "French first: AZERTY")
    }

    func testFrenchApostropheKey() {
        XCTAssertEqual(FrenchApostropheKey.typed(after: "l"), "’")
        XCTAssertEqual(FrenchApostropheKey.typed(after: "l", smartQuotes: false), "'")
        XCTAssertEqual(FrenchApostropheKey.typed(after: nil), "´")
        XCTAssertEqual(FrenchApostropheKey.typed(after: "a "), "´")
        XCTAssertEqual(FrenchApostropheKey.keycap(after: "qu"), "’")
    }

    func testReturnKeyLabelsAreLocalised() {
        let done = ReturnKeyAppearance.from(.done, hasText: true)
        XCTAssertEqual(done.localized(for: .english), done)
        XCTAssertEqual(done.localized(for: .german).label, "Fertig")
        XCTAssertEqual(ReturnKeyAppearance.from(.next).localized(for: .spanish).label, "siguiente")
        XCTAssertEqual(ReturnKeyAppearance.from(.default).localized(for: .french).systemImage, "return")
    }

    // MARK: - Grid geometry for the new layouts

    private func grid(width: CGFloat, layout: TypingLanguageLayout, split: Bool = true) -> NativeKeyboardGridView {
        // At least the height it always had here; the portrait split, as tall as the full portrait keyboard, needs more.
        let height = max(220, KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: split).gridHeight)
        let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        grid.splitKeyboardEnabled = split
        grid.letterLayout = layout
        grid.page = .letters
        grid.layoutIfNeeded()
        return grid
    }

    func testEveryLanguageLayoutFitsWithoutOverlapsAtEveryWidth() {
        for language in Self.languages {
            let layout = TypingLanguageLayout.forLanguage(language)
            for (width, split) in [(CGFloat(402), true), (452, true), (440, true), (800, true), (800, false), (655, true)] {
                let g = grid(width: width, layout: layout, split: split)
                let frames = g.renderedKeyFrames
                let letters = Set(layout.letterRows.joined())
                let drawn = Set(frames.compactMap { item -> String? in
                    if case .character(let raw, _) = item.kind { return raw }
                    return nil
                })
                XCTAssertTrue(letters.isSubset(of: drawn), "\(language) @\(width): every key is drawn (\(letters.subtracting(drawn)))")
                for item in frames {
                    XCTAssertTrue(g.bounds.insetBy(dx: -0.5, dy: -0.5).contains(item.visualFrame),
                                  "\(language) @\(width): \(item.kind) at \(item.visualFrame) inside")
                }
                for (i, a) in frames.enumerated() {
                    for b in frames[(i + 1)...] where a.visualFrame.insetBy(dx: 0.5, dy: 0.5).intersects(b.visualFrame.insetBy(dx: 0.5, dy: 0.5)) {
                        XCTFail("\(language) @\(width) split=\(split): \(a.kind) overlaps \(b.kind)")
                    }
                }
                // Each key's centre resolves to that key.
                for item in frames {
                    let centre = CGPoint(x: item.visualFrame.midX, y: item.visualFrame.midY)
                    XCTAssertEqual(g.keyKind(at: centre), item.kind, "\(language) @\(width): centre of \(item.kind)")
                }
            }
        }
    }

    /// Renders every layout at the iPhone 17 (402), Duo closed (452) and Duo unfolded (800 split and full) widths and
    /// writes PNGs to `TEST_RUNNER_LAYOUT_SHOTS=<folder>` (for reviewing the layouts without a live keyboard).
    func testRenderLanguageLayouts() throws {
        guard let dir = ProcessInfo.processInfo.environment["LAYOUT_SHOTS"] else {
            throw XCTSkip("set TEST_RUNNER_LAYOUT_SHOTS=<folder> to write the layout renders")
        }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let layouts: [(String, TypingLanguageLayout)] = Self.languages.map { ($0.rawValue, TypingLanguageLayout.forLanguage($0)) }
            + [("en", .english)]
        for (name, layout) in layouts {
            for (width, split, label) in [(CGFloat(402), true, "iphone"), (452, true, "duo-closed"), (800, true, "duo-open-split"),
                                          (800, false, "duo-open-full")] {
                let g = grid(width: width, layout: layout, split: split)
                g.spaceBarLabel = TypingLanguageSupport.spaceBarName(layout.language)
                let container = UIView(frame: g.bounds)
                container.backgroundColor = UIColor(white: 0.82, alpha: 1)
                container.addSubview(g)
                container.layoutIfNeeded()
                let image = UIGraphicsImageRenderer(bounds: container.bounds).image { _ in
                    container.drawHierarchy(in: container.bounds, afterScreenUpdates: true)
                }
                try image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("layout-\(name)-\(label).png"))
            }
        }
    }

    /// Face ID iPhones (iOS draws its own globe, so `needsInputModeSwitchKey` is false): with several typing languages
    /// the grid still draws a globe, the language key, beside the emoji key; English alone keeps its emoji-only row.
    func testLanguageKeyOnFaceIDiPhones() {
        func kinds(_ languageKey: Bool) -> [NativeKeyKind] {
            let g = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: 402, height: 220))
            g.needsInputModeSwitchKey = false
            g.showGlobeKey = languageKey
            g.showEmojiKey = true
            g.showsLanguageKey = languageKey
            g.page = .letters
            g.layoutIfNeeded()
            return g.renderedKeyFrames.map(\.kind)
        }
        XCTAssertFalse(kinds(false).contains(.globe))
        XCTAssertTrue(kinds(false).contains(.emoji))
        XCTAssertTrue(kinds(true).contains(.globe))
        XCTAssertTrue(kinds(true).contains(.emoji))
    }

    func testGermanRowOneHasElevenKeysEdgeToEdge() {
        let g = grid(width: 402, layout: TypingLanguageLayout.forLanguage(.german))
        let row1 = g.renderedKeyFrames.filter { if case .character(_, true) = $0.kind { return true }; return false }
        XCTAssertEqual(row1.count, 11)
        let margin = g.metrics.sideMargin
        XCTAssertEqual(row1.map(\.visualFrame.minX).min() ?? 0, margin, accuracy: 0.5)
        XCTAssertEqual(row1.map(\.visualFrame.maxX).max() ?? 0, 402 - margin, accuracy: 0.5)
    }

    // MARK: - Unicode-keyed models

    func testUnicodeKeyedModelLookups() throws {
        let es = try Self.fixture(.spanish).model
        XCTAssertTrue(es.keysAreUnicode)
        XCTAssertFalse(LanguageModel.shared?.keysAreUnicode ?? true, "en_US.kbdict keeps ASCII keys")
        XCTAssertTrue(es.contains("está"))
        XCTAssertTrue(es.contains("Está"))
        XCTAssertTrue(es.contains("esta"))
        XCTAssertTrue(es.contains("mañana"))
        XCTAssertFalse(es.contains("manana"))
        XCTAssertEqual(es.displayForm(of: try XCTUnwrap(es.wordID("madrid"))), "Madrid")
        let de = try Self.fixture(.german).model
        XCTAssertEqual(de.displayForm(of: try XCTUnwrap(de.wordID("kaffee"))), "Kaffee")
        XCTAssertTrue(de.contains("weiß"))
        let fr = try Self.fixture(.french).model
        XCTAssertTrue(fr.contains("l'"), "French elisions are their own tokens")
        XCTAssertTrue(fr.contains("aujourd’hui"))
        // Swipe buckets use the plain first and last letters.
        XCTAssertFalse(es.candidates(first: "m", last: "a", lengthRange: 6...6).isEmpty)
    }

    func testFoldingHelpers() {
        XCTAssertEqual(FoldedText.decoderKey("Mañana").map { String(decoding: $0, as: UTF8.self) }, "manana")
        XCTAssertEqual(FoldedText.decoderKey("straße").map { String(decoding: $0, as: UTF8.self) }, "strase")
        XCTAssertEqual(FoldedText.fold(word: "Straße"), "Strasse")
        XCTAssertEqual(FoldedText.baseLetter(of: "ñ"), "n")
        XCTAssertNil(FoldedText.baseLetter(of: "ß"))
        XCTAssertEqual(FoldedText.foldTaps(["ñ": -0.5, "n": -2, "l": -1]), ["n": -0.5, "l": -1])
        XCTAssertEqual(TypingLanguageProfile.afterElision("l'homme"), "homme")
        XCTAssertEqual(TypingLanguageProfile.afterElision("aujourd'hui"), "aujourd'hui")
        XCTAssertTrue(TypingLanguageProfile.endsInElision("qu’"))
        XCTAssertFalse(TypingLanguageProfile.endsInElision("don'"))
    }

    // MARK: - Per-language autocorrect (engine)

    private func engine(_ language: KeyboardLanguage) throws -> TextPredictionEngine {
        let res = try Self.fixture(language)
        let engine = TextPredictionEngine(languageModel: res.model,
                                          profile: TypingLanguageProfile(language: language, defaults: nil))
        engine.personal = PersonalLanguage(defaults: nil)
        return engine
    }

    private func fix(_ engine: TextPredictionEngine, _ context: String) -> String? {
        engine.pendingAutocorrect(forContextBeforeInput: context, enabled: true)?.replacement
    }

    func testAccentRestorationAndTypos() throws {
        let es = try engine(.spanish)
        XCTAssertEqual(fix(es, "Nos vemos manana"), "mañana", "accent restored (ñ typed as n)")
        XCTAssertEqual(fix(es, "Quiero un cafe"), "café")
        XCTAssertEqual(fix(es, "Muchas grscias"), "gracias", "adjacent-key typo")
        XCTAssertNil(fix(es, "Esta"), "a valid word stays")
        XCTAssertNil(fix(es, "No sé si"), "si and sí are both words: nothing forced")
        let esta = es.suggestions(forContextBeforeInput: "Ella esta", enabled: true).map(\.text)
        XCTAssertTrue(esta.contains("está"), "the accented spelling is offered: \(esta)")
        XCTAssertNil(fix(es, "Te llamo más"), "typed accents are kept")

        let fr = try engine(.french)
        XCTAssertEqual(fix(fr, "Tu es deja"), "déjà")
        XCTAssertEqual(fix(fr, "Il fait tres"), "très")
        XCTAssertNil(fix(fr, "Tu viens ou"), "ou is a word")
        XCTAssertTrue(fr.suggestions(forContextBeforeInput: "Tu viens ou", enabled: true).map(\.text).contains("où"))
        XCTAssertEqual(fr.currentWord(before: "Je t’appelle et j'arruve"), "arruve", "an elision's word is its own")
        XCTAssertEqual(fix(fr, "et j'arruve"), "arrive")

        let de = try engine(.german)
        XCTAssertEqual(fix(de, "Ich liebe kaffee"), "Kaffee", "a German noun gets its capital from the model")
        XCTAssertEqual(fix(de, "Vielen Dank fur"), "für")
        XCTAssertNil(fix(de, "Ich bin schon"), "schon is a word")
        XCTAssertTrue(de.suggestions(forContextBeforeInput: "Das ist schon", enabled: true).map(\.text).contains("schön"))
        XCTAssertNil(fix(de, "Ich muss Brot"), "a capitalised noun mid-sentence is no name to protect, and it's right")
        XCTAssertEqual(fix(de, "Ich muss Brpt"), "Brot", "and its typos are fixed")

        let pt = try engine(.portuguese)
        XCTAssertEqual(fix(pt, "E voce"), "você")
        XCTAssertEqual(fix(pt, "Eu nao"), "não")
        XCTAssertNil(fix(pt, "Ele e"), "e is a word (and é is offered)")
        XCTAssertEqual(fix(pt, "Muito obrigsdo"), "obrigado")
    }

    func testOtherLanguagesSkipEnglishRules() throws {
        let es = try engine(.spanish)
        XCTAssertNil(fix(es, "y"), "a lone letter isn't read as an English word")
        XCTAssertNil(fix(es, "Quiero i"), "no i → I outside English")
        XCTAssertFalse(es.suggestions(forContextBeforeInput: "dont", enabled: true).contains { $0.text == "don't" })
        XCTAssertNil(es.activeNeural, "the neural next-word model is English's")
        XCTAssertFalse(es.prefetchNeuralBoundary(contextBefore: "Hola ", completion: {}))
    }

    func testNextWordPredictionsPerLanguage() throws {
        let es = try engine(.spanish)
        let next = es.suggestions(forContextBeforeInput: "Muchas ", enabled: true).map(\.text)
        XCTAssertTrue(next.contains("gracias"), "\(next)")
        let de = try engine(.german)
        XCTAssertTrue(de.suggestions(forContextBeforeInput: "Vielen ", enabled: true).map(\.text).contains("Dank"))
    }

    func testLearnedWordsStayWithTheirLanguage() throws {
        let defaults = UserDefaults(suiteName: "TypingLanguagesTests.learned")!
        defaults.removePersistentDomain(forName: "TypingLanguagesTests.learned")
        let es = TypingLanguageProfile(language: .spanish, defaults: defaults)
        let fr = TypingLanguageProfile(language: .french, defaults: defaults)
        es.addLearnedWord("vale")
        XCTAssertEqual(es.learnedWords, ["vale"])
        XCTAssertEqual(fr.learnedWords, [])
        es.removeLearnedWord("vale")
        XCTAssertEqual(es.learnedWords, [])
    }

    // MARK: - Bilingual engine decisions

    private func bilingual(_ primary: KeyboardLanguage, _ partner: KeyboardLanguage) throws -> TypingLanguageEngine {
        let router = TypingLanguageEngine(english: TextPredictionEngine())
        router.personal = PersonalLanguage(defaults: nil)
        for language in [primary, partner] where language != .english {
            router.install(try engine(language), for: language)
        }
        router.apply(KeyboardLanguageSettings(enabled: [primary, partner], bilingualTyping: true), active: primary)
        XCTAssertTrue(router.isBilingual)
        return router
    }

    private func fix(_ router: TypingLanguageEngine, _ context: String) -> String? {
        router.pendingAutocorrect(forContextBeforeInput: context, enabled: true)?.replacement
    }

    func testBilingualKeepsEitherLanguagesWords() throws {
        let enES = try bilingual(.english, .spanish)
        XCTAssertNil(fix(enES, "I need to comprar"), "a Spanish word in an English sentence stays")
        XCTAssertNil(fix(enES, "Quiero un coffee"), "an English word in a Spanish sentence stays")
        XCTAssertNil(fix(enES, "y"), "Spanish y isn't read as an English lone letter")
        XCTAssertEqual(fix(enES, "en la plsya"), "playa")
        XCTAssertEqual(fix(enES, "at the stayion"), "station")
        XCTAssertEqual(fix(enES, "Nos vemos manana"), "mañana")
        let enDE = try bilingual(.english, .german)
        XCTAssertNil(fix(enDE, "Ich liebe the"), "English 'the' kept")
        XCTAssertNil(fix(enDE, "We need to kaufen"))
        let enFR = try bilingual(.english, .french)
        XCTAssertNil(fix(enFR, "Merci beaucoup my friend"))
        XCTAssertEqual(fix(enFR, "Je suis très fatugué"), "fatigué")
        let enPT = try bilingual(.english, .portuguese)
        XCTAssertNil(fix(enPT, "Obrigado for the help"))
    }

    func testSentenceLanguageFollowsTheLastWords() throws {
        let enES = try bilingual(.english, .spanish)
        XCTAssertGreaterThan(enES.sentenceLanguageWeight(contextBefore: "I think we "), 0.8)
        XCTAssertLessThan(enES.sentenceLanguageWeight(contextBefore: "Mañana tengo una reunión "), 0.2)
        XCTAssertEqual(enES.likelyLanguage(contextBefore: "Quiero comer "), .spanish)
        // Predictions lead with the sentence's language.
        let es = enES.suggestions(forContextBeforeInput: "Muchas ", enabled: true).map(\.text)
        XCTAssertEqual(es.count >= 2 ? es[1] : es.first, "gracias", "\(es)")
    }

    func testBilingualMergePureRules() {
        let lit = TextSuggestion(text: "son", kind: .literal)
        // A word either language knows is never auto-corrected.
        let out = BilingualMerge.merge(word: "son", primary: [lit, TextSuggestion(text: "soon", kind: .autocorrect)],
                                       partner: [lit], primaryWeight: 0.9, primaryKnows: false, partnerKnows: true,
                                       score: { _, _ in 0 })
        XCTAssertFalse(out.contains { $0.kind == .autocorrect }, "\(out)")
        XCTAssertTrue(out.contains { $0.text == "soon" }, "still offered")
    }

    func testCrossLanguageHomographs() {
        let h = CrossLanguageHomographs(tables: [
            "en_es": CrossLanguageHomographs.parse("# key lnP_en lnP_es\nson\t-9.5\t-6.0\n"),
            "en_de": CrossLanguageHomographs.parse("die\t-8.0\t-3.5\n"),
        ])
        XCTAssertTrue(h.isHomograph("son", .english, .spanish))
        XCTAssertFalse(h.isHomograph("son", .english, .german))
        XCTAssertTrue(h.isHomograph("die", .german, .english))
        XCTAssertEqual(h.odds("die", .german, .english)?.0, -3.5, "odds in the asked order")
        XCTAssertNil(CrossLanguageHomographs.pairName(.spanish, .french))
        let accents = AccentVariants(parsing: "# fold key key\nesta\testa\testá\n")
        XCTAssertEqual(accents.keys(folding: "esta"), ["esta", "está"])
    }

    // MARK: - Typing replays (fixture models): per language and bilingual

    struct ReplayResult: CustomStringConvertible {
        var words = 0, errors = 0, accentOnlyErrors = 0, rawErrors = 0, falseCorrections = 0, cleanWords = 0
        var crossLanguageCorrections = 0
        /// The words that came out wrong, by seed, sentence and place: "very (veey → verb)".
        var wrongWords: [String: String] = [:]
        var description: String {
            String(format: "words=%d wer=%.2f%% (accent-only %d) raw=%.2f%% falseCorrections=%d/%d crossLanguage=%d",
                   words, 100 * Double(errors) / Double(max(1, words)), accentOnlyErrors,
                   100 * Double(rawErrors) / Double(max(1, words)), falseCorrections, cleanWords, crossLanguageCorrections)
        }
    }

    /// Types `sentences` on `layout` through the grid and the view model, with the thumb noise of the English replay
    /// (key-centre Gaussian, σ 0.27 / 0.26 pitches, seeded). A letter that is a key is tapped on it; any other accented
    /// letter is typed as its plain letter (what people do; restoring it is the keyboard's job).
    func replay(_ sentences: [String], settings: KeyboardLanguageSettings, seed: UInt64,
                otherModels: [KeyboardLanguage: LanguageModel] = [:]) throws -> ReplayResult {
        AppGroupConfig.keyboardLanguages = settings
        AppGroupConfig.activeTypingLanguage = nil
        let layout = TypingLanguageLayout.resolve(primary: settings.primary,
                                                  partner: settings.bilingualPair.map { $0.1 })
        let grid = grid(width: 402, layout: layout)
        grid.touchModel = TouchModelStore(defaults: nil)
        let frames = grid.letterAndSpaceFrames
        let space = try XCTUnwrap(frames.space)
        let row1 = layout.letterRows[0]
        let pitchX = frames.letters[Character(row1[1])]!.midX - frames.letters[Character(row1[0])]!.midX
        let pitchY = frames.letters[Character(layout.letterRows[1][0])]!.midY - frames.letters[Character(row1[0])]!.midY
        var rng = SeededRandom(seed: seed)
        var result = ReplayResult()
        let english = LanguageModel.shared
        for (number, sentence) in sentences.enumerated() {
            var text = ""
            let vm = KeyboardViewModel()
            vm.insertTextHandler = { text.append($0) }
            vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
            vm.documentContextBeforeInputProvider = { text }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { !text.isEmpty }
            vm.postProcessorProvider = { nil }
            vm.usePersonalLanguage(PersonalLanguage(defaults: nil))
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
            XCTAssertEqual(vm.typingLayout, layout)
            grid.letterPriorProvider = { vm.nextLetterPrior(forPrefix: $0) }
            grid.wordEndProbabilityProvider = { vm.wordEndProbability(forPrefix: $0) }
            grid.periodEndProbabilityProvider = { vm.periodEndProbability(forPrefix: $0) }
            let ref = sentence.split(separator: " ").map(String.init)
            var raw: [String] = []
            for word in ref {
                var rawWord = ""
                for ch in word.lowercased() {
                    let key = frames.letters[ch] != nil ? ch : FoldedText.decoderLetter(ch)
                    guard let frame = frames.letters[key] else {
                        // An apostrophe: typed as itself.
                        vm.handleCharacterTap(String(ch)); rawWord.append(ch); continue
                    }
                    let p = CGPoint(x: frame.midX + CGFloat(rng.gaussian() * 0.27) * pitchX,
                                    y: frame.midY + CGFloat(0.10 + rng.gaussian() * 0.26) * pitchY)
                    grid.activeWordPrefix = vm.activeWordPrefix
                    switch grid.resolvedKeyKind(at: p) {
                    case .character(let r, _)?:
                        if let letter = r.lowercased().first, letter.isLetter {
                            vm.recordLetterTapGeometry(grid.letterLogLikelihoods(at: p))
                            rawWord.append(letter)
                        }
                        vm.handleCharacterTap(r.lowercased())
                    case .space?:
                        vm.handleSpaceTap()
                        rawWord.append(" ")
                    default: break
                    }
                }
                raw.append(rawWord)
                grid.activeWordPrefix = vm.activeWordPrefix
                vm.recordSpaceTapGeometry(grid.letterLogLikelihoods(at: CGPoint(x: space.midX, y: space.midY)))
                vm.handleSpaceTap()
            }
            let out = Self.words(text)
            let refKeys = ref.map { Self.normal($0) }
            if ProcessInfo.processInfo.environment["LANG_REPLAY_ERRORS"] != nil, out != refKeys {
                print("ERR ref=\(refKeys.joined(separator: " ")) | raw=\(raw.map { Self.normal($0) }.joined(separator: " ")) | out=\(out.joined(separator: " "))")
            }
            result.words += ref.count
            result.errors += TypingReplayTests.editDistance(out, refKeys)
            let folded = TypingReplayTests.editDistance(out.map { FoldedText.fold(word: $0) }, refKeys.map { FoldedText.fold(word: $0) })
            result.accentOnlyErrors += TypingReplayTests.editDistance(out, refKeys) - folded
            let rawKeys = raw.map { Self.normal($0) }
            result.rawErrors += TypingReplayTests.editDistance(rawKeys.map { FoldedText.fold(word: $0) }, refKeys.map { FoldedText.fold(word: $0) })
            if out.count == refKeys.count {
                for i in refKeys.indices where out[i] != refKeys[i] {
                    result.wrongWords["\(seed)/\(number)/\(i)"] = "\(refKeys[i]) (\(rawKeys[i]) → \(out[i]))"
                }
                for i in refKeys.indices where FoldedText.fold(word: rawKeys[i]) == FoldedText.fold(word: refKeys[i]) {
                    result.cleanWords += 1
                    if FoldedText.fold(word: out[i]) != FoldedText.fold(word: refKeys[i]) {
                        result.falseCorrections += 1
                        // Changed into a word of the OTHER language than the one it was written in?
                        if let english, let other = otherModels.values.first {
                            let refIsOther = other.contains(refKeys[i]) && !english.contains(refKeys[i])
                            let into = refIsOther ? english : other
                            let from = refIsOther ? other : english
                            if into.contains(out[i]) && !from.contains(out[i]) { result.crossLanguageCorrections += 1 }
                        }
                        if ProcessInfo.processInfo.environment["LANG_REPLAY_VERBOSE"] != nil {
                            print("FALSE \(refKeys[i]) -> \(out[i]) in: \(sentence)")
                        }
                    }
                }
            }
        }
        return result
    }

    static func normal(_ w: String) -> String {
        w.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: ".,!?;:¿¡"))
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map { normal(String($0)) }.filter { !$0.isEmpty }
    }

    func testTypingReplayPerLanguage() throws {
        var summary: [String] = []
        for language in Self.languages {
            var total = ReplayResult()
            for seed: UInt64 in [23, 24, 25] {
                let r = try replay(LanguageTypingSets.sentences(language), settings: KeyboardLanguageSettings(enabled: [language]),
                                   seed: seed)
                total.words += r.words; total.errors += r.errors; total.accentOnlyErrors += r.accentOnlyErrors
                total.rawErrors += r.rawErrors; total.falseCorrections += r.falseCorrections; total.cleanWords += r.cleanWords
            }
            let line = "LANGTYPING lang=\(language.rawValue) \(total)"
            print(line)
            summary.append(line)
            add(XCTAttachment(string: line))
            XCTAssertLessThan(Double(total.errors), Double(total.rawErrors) * 0.8 + 1,
                              "\(language): autocorrect must beat the raw keys clearly. \(total)")
            XCTAssertLessThanOrEqual(Double(total.falseCorrections), 0.05 * Double(max(1, total.cleanWords)),
                                     "\(language): few false corrections. \(total)")
        }
    }

    func testTypingReplayBilingual() throws {
        for partner in Self.languages {
            var total = ReplayResult()
            let other = try Self.fixture(partner).model
            for seed: UInt64 in [23, 24, 25] {
                let r = try replay(LanguageTypingSets.bilingual(partner),
                                   settings: KeyboardLanguageSettings(enabled: [.english, partner], bilingualTyping: true),
                                   seed: seed, otherModels: [partner: other])
                total.words += r.words; total.errors += r.errors; total.accentOnlyErrors += r.accentOnlyErrors
                total.rawErrors += r.rawErrors; total.falseCorrections += r.falseCorrections; total.cleanWords += r.cleanWords
                total.crossLanguageCorrections += r.crossLanguageCorrections
            }
            let line = "BILINGUAL pair=en+\(partner.rawValue) \(total)"
            print(line)
            add(XCTAttachment(string: line))
            XCTAssertLessThan(Double(total.errors), Double(total.rawErrors) * 0.85 + 1, "en+\(partner): \(total)")
            XCTAssertLessThanOrEqual(Double(total.falseCorrections), 0.05 * Double(max(1, total.cleanWords)),
                                     "en+\(partner): few false corrections. \(total)")
        }
    }

    /// The same mixed sentences with bilingual typing OFF (English alone): how many clean words English's autocorrect
    /// would have "corrected" into English. The bilingual number above should be far lower.
    func testMixedSentencesWithoutBilingualForComparison() throws {
        for partner in Self.languages {
            var total = ReplayResult()
            let other = try Self.fixture(partner).model
            for seed: UInt64 in [23, 24, 25] {
                let r = try replay(LanguageTypingSets.bilingual(partner), settings: KeyboardLanguageSettings(enabled: [.english]),
                                   seed: seed, otherModels: [partner: other])
                total.words += r.words; total.errors += r.errors; total.rawErrors += r.rawErrors
                total.falseCorrections += r.falseCorrections; total.cleanWords += r.cleanWords
                total.crossLanguageCorrections += r.crossLanguageCorrections
            }
            let line = "MONOLINGUAL-ON-MIXED pair=en+\(partner.rawValue) \(total)"
            print(line)
            add(XCTAttachment(string: line))
        }
    }

    // MARK: - W5a's real models (AereKeyboard/Resources/<locale>.kbdict)

    private func useRealModels() throws {
        TypingLanguageResources.overrides = [:]
        for language in Self.languages {
            try XCTSkipIf(TypingLanguageResources.load(language) == nil, "\(language.rawValue): W5a's model isn't bundled")
        }
    }

    private func realEngine(_ language: KeyboardLanguage) throws -> TextPredictionEngine {
        let res = try XCTUnwrap(TypingLanguageResources.load(language))
        let engine = TextPredictionEngine(languageModel: res.model,
                                          profile: TypingLanguageProfile(language: language, defaults: nil))
        engine.personal = PersonalLanguage(defaults: nil)
        return engine
    }

    func testRealModelsAccentRestorationAndTypos() throws {
        try useRealModels()
        let cases: [(KeyboardLanguage, String, String?)] = [
            (.spanish, "Nos vemos manana", "mañana"), (.spanish, "Un cafe", "café"), (.spanish, "Muchas grscias", "gracias"),
            // The context picks the accented spelling of an ambiguous fold ("ella está", "el año").
            (.spanish, "Ella esta", "está"), (.spanish, "El ano", "año"), (.spanish, "Esta", nil),
            (.french, "Il est deja", "déjà"), (.french, "Il fait tres", "très"), (.french, "Merci beaucuop", "beaucoup"),
            (.french, "Tu viens ou", nil), (.french, "et j'arruve", "arrive"),
            (.german, "Danke fur", "für"), (.german, "Ich habe Hunher", "Hunger"), (.german, "Das ist schon", nil),
            (.portuguese, "E voce", "você"), (.portuguese, "Eu nao", "não"), (.portuguese, "Muito obrigsdo", "obrigado"),
        ]
        var failures: [String] = []
        for (language, context, expected) in cases {
            let got = fix(try realEngine(language), context)
            if got != expected { failures.append("\(language.rawValue) \(context) → \(got ?? "nil") (want \(expected ?? "nil"))") }
        }
        print("REALMODEL-CASES \(cases.count - failures.count)/\(cases.count) " + failures.joined(separator: "; "))
        XCTAssertLessThanOrEqual(failures.count, 3, failures.joined(separator: "\n"))
    }

    func testRealModelsTypingReplayHeldOut() throws {
        try useRealModels()
        for language in Self.languages {
            var total = ReplayResult()
            let sentences = LanguageTypingSets.heldOut(language, limit: 60)
            XCTAssertFalse(sentences.isEmpty, "held-out set for \(language.rawValue)")
            for seed: UInt64 in [23, 24, 25] {
                let r = try replay(sentences, settings: KeyboardLanguageSettings(enabled: [language]), seed: seed)
                total.words += r.words; total.errors += r.errors; total.accentOnlyErrors += r.accentOnlyErrors
                total.rawErrors += r.rawErrors; total.falseCorrections += r.falseCorrections; total.cleanWords += r.cleanWords
            }
            let line = "REALMODEL-TYPING lang=\(language.rawValue) heldOut=\(sentences.count) \(total)"
            print(line)
            add(XCTAttachment(string: line))
            XCTAssertLessThan(total.errors, total.rawErrors, "\(language.rawValue): \(total)")
        }
    }

    func testRealModelsBilingual() throws {
        try useRealModels()
        for partner in Self.languages {
            let other = try XCTUnwrap(TypingLanguageResources.load(partner)).model
            let on = KeyboardLanguageSettings(enabled: [.english, partner], bilingualTyping: true)
            func run(_ sentences: [String], _ settings: KeyboardLanguageSettings) throws -> ReplayResult {
                if ProcessInfo.processInfo.environment["LANG_REPLAY_ERRORS"] != nil {
                    print("SET \(settings.enabled.map(\.rawValue).joined(separator: "+")) bilingual=\(settings.bilingualTyping) first=\(sentences.first ?? "")")
                }
                var total = ReplayResult()
                for seed: UInt64 in [23, 24, 25] {
                    let r = try replay(sentences, settings: settings, seed: seed, otherModels: [partner: other])
                    total.words += r.words; total.errors += r.errors; total.accentOnlyErrors += r.accentOnlyErrors
                    total.rawErrors += r.rawErrors; total.falseCorrections += r.falseCorrections
                    total.cleanWords += r.cleanWords; total.crossLanguageCorrections += r.crossLanguageCorrections
                }
                return total
            }
            let mixed = LanguageTypingSets.bilingual(partner)
            let mixedOn = try run(mixed, on)
            let mixedEnglishOnly = try run(mixed, KeyboardLanguageSettings(enabled: [.english]))
            let partnerSentences = LanguageTypingSets.heldOut(partner, limit: 40)
            let partnerOn = try run(partnerSentences, on)
            let partnerAlone = try run(partnerSentences, KeyboardLanguageSettings(enabled: [partner]))
            let englishSentences = Array(EvalCorpus.dev400.prefix(40))
            let englishOn = try run(englishSentences, on)
            let englishAlone = try run(englishSentences, KeyboardLanguageSettings(enabled: [.english]))
            for (name, r) in [("mixed bilingual", mixedOn), ("mixed english-only", mixedEnglishOnly),
                              ("\(partner.rawValue)-sentences bilingual", partnerOn), ("\(partner.rawValue)-sentences alone", partnerAlone),
                              ("en-dev400 bilingual", englishOn), ("en-dev400 english-only", englishAlone)] {
                let line = "REALMODEL-BILINGUAL pair=en+\(partner.rawValue) set=\(name) \(r)"
                print(line)
                add(XCTAttachment(string: line))
            }
            XCTAssertLessThan(mixedOn.falseCorrections, mixedEnglishOnly.falseCorrections, "en+\(partner.rawValue): bilingual keeps the mixed words")
        }
    }

    // MARK: - Personal models across presentations

    /// iOS makes a new keyboard controller (so a new view model and `TypingLanguageEngine`) for almost every
    /// presentation. The other languages' personal models are loaded once per process, like English's `shared`, not
    /// decoded again on every appearance; a language that is no longer enabled lets its store go.
    func testOtherLanguagesPersonalModelsAreLoadedOncePerProcess() throws {
        let bilingual = KeyboardLanguageSettings(enabled: [.english, .spanish], bilingualTyping: true)
        let first = TypingLanguageEngine()
        first.apply(bilingual)
        let second = TypingLanguageEngine()
        second.apply(bilingual)
        let a = try XCTUnwrap(first.engine(for: .spanish)), b = try XCTUnwrap(second.engine(for: .spanish))
        XCTAssertTrue(a.personal === b.personal, "the next presentation reuses the Spanish store")
        XCTAssertFalse(a.personal === first.engine(for: .english)?.personal, "Spanish learns apart from English")

        let englishOnly = TypingLanguageEngine()
        englishOnly.apply(KeyboardLanguageSettings())
        let third = TypingLanguageEngine()
        third.apply(bilingual)
        XCTAssertFalse(try XCTUnwrap(third.engine(for: .spanish)).personal === a.personal,
                       "removing Spanish released its store; adding it back loads it from the App Group")
    }

    // MARK: - Memory

    /// The footprint of typing with languages enabled, like `PerformanceBenchmarks.testMemoryFootprintProbe` (run it
    /// alone, `TEST_RUNNER_MEMORY_PROBE=1`): English alone, then English + Spanish bilingual, then all five enabled
    /// (each switched to once), with W5a's real models: they are mmapped, so they add clean file-backed pages (`file`)
    /// rather than footprint; the engines' own caches are the dirty part.
    func testMemoryFootprintLanguagesProbe() throws {
        guard ProcessInfo.processInfo.environment["MEMORY_PROBE"] == "1" else {
            throw XCTSkip("run alone in a fresh process: TEST_RUNNER_MEMORY_PROBE=1")
        }
        // W5a's real models (mmapped), not the fixtures.
        TypingLanguageResources.overrides = [:]
        func settled() -> (footprint: Double, dirty: Double, compressed: Double, file: Double) {
            var last = PerformanceBenchmarks.vmInfoMB()
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                let now = PerformanceBenchmarks.vmInfoMB()
                if abs(now.footprint - last.footprint) < 0.5 { return now }
                last = now
            }
            return last
        }
        func type(_ settings: KeyboardLanguageSettings, _ sentences: [String]) {
            AppGroupConfig.keyboardLanguages = settings
            AppGroupConfig.activeTypingLanguage = nil
            var text = ""
            let vm = KeyboardViewModel()
            vm.insertTextHandler = { text.append($0) }
            vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
            vm.documentContextBeforeInputProvider = { text }
            vm.documentContextAfterInputProvider = { "" }
            vm.hasTextProvider = { !text.isEmpty }
            vm.postProcessorProvider = { nil }
            vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
            for language in settings.enabled.dropFirst() where !settings.bilingualTyping {
                vm.setTypingLanguage(language)
            }
            for sentence in sentences {
                text = ""
                for ch in sentence {
                    if ch == " " { vm.handleSpaceTap() } else { vm.handleCharacterTap(String(ch)) }
                    vm.refreshSuggestionsImmediate()
                }
                vm.handleSpaceTap()
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let start = settled()
        type(KeyboardLanguageSettings(), Array(EvalCorpus.dev400.prefix(30)))
        let english = settled()
        type(KeyboardLanguageSettings(enabled: [.english, .spanish], bilingualTyping: true),
             LanguageTypingSets.bilingual(.spanish) + LanguageTypingSets.sentences(.spanish))
        let bilingual = settled()
        type(KeyboardLanguageSettings(enabled: [.english] + Self.languages, bilingualTyping: false),
             Self.languages.flatMap { LanguageTypingSets.sentences($0).prefix(5) })
        let all = settled()
        func fields(_ p: String, _ m: (footprint: Double, dirty: Double, compressed: Double, file: Double)) -> String {
            String(format: "%@_footprint=%.2f %@_dirty=%.2f %@_file=%.2f", p, m.footprint, p, m.dirty, p, m.file)
        }
        print("MEMPROBE-LANG " + [fields("start", start), fields("english", english), fields("bilingual", bilingual),
                                  fields("all", all)].joined(separator: " "))
    }

    // MARK: - Language switching in the view model

    func testGlobeCyclesTypingLanguagesThenTheNextKeyboard() {
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings(enabled: [.english, .german], bilingualTyping: false)
        AppGroupConfig.activeTypingLanguage = nil
        let vm = KeyboardViewModel()
        var nextKeyboard = 0
        vm.nextKeyboardHandler = { nextKeyboard += 1 }
        vm.documentContextBeforeInputProvider = { "" }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        XCTAssertEqual(vm.typingLanguage, .english)
        XCTAssertEqual(vm.typingLayout, .english)
        XCTAssertTrue(vm.cyclesTypingLanguages)
        vm.handleGlobeTap()
        XCTAssertEqual(vm.typingLanguage, .german)
        XCTAssertEqual(vm.typingLayout.letterRows[0].count, 11)
        XCTAssertEqual(vm.spaceBarLabel, "Deutsch")
        XCTAssertEqual(nextKeyboard, 0)
        vm.handleGlobeTap()
        XCTAssertEqual(nextKeyboard, 1, "after the last language, the next keyboard")
        XCTAssertEqual(vm.typingLanguage, .english)

        // Face ID iPhones: our globe is the language key only, and shows even though iOS draws its own.
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        XCTAssertTrue(vm.showGlobeKey)
        vm.handleGlobeTap()
        vm.handleGlobeTap()
        XCTAssertEqual(vm.typingLanguage, .english, "wraps round")
        XCTAssertEqual(nextKeyboard, 1)
    }

    func testEnglishOnlyKeepsTheSystemGlobe() {
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings()
        let vm = KeyboardViewModel()
        var nextKeyboard = 0
        vm.nextKeyboardHandler = { nextKeyboard += 1 }
        vm.documentContextBeforeInputProvider = { "" }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        XCTAssertFalse(vm.cyclesTypingLanguages)
        XCTAssertFalse(vm.showGlobeKey, "unchanged: no globe where iOS draws one")
        XCTAssertNil(vm.spaceBarLabel)
        vm.handleGlobeTap()
        XCTAssertEqual(nextKeyboard, 1)
    }

    func testBilingualAnnouncesBothLanguagesOnTheSpaceBar() {
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings(enabled: [.english, .spanish], bilingualTyping: true)
        AppGroupConfig.activeTypingLanguage = nil
        let vm = KeyboardViewModel()
        vm.documentContextBeforeInputProvider = { "" }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        XCTAssertEqual(vm.spaceBarLabel, "English · Español")
        XCTAssertEqual(vm.typingLayout.alternates(for: "n", isUppercased: false, includeTopRowNumbers: false)[1], "ñ")
    }

    /// Settings › Reset learned words forgets what was learned in every typing language, not only English.
    func testResettingLearnedWordsClearsEveryLanguagesPersonalModel() {
        let keys = ["personal.language.v1"] + KeyboardLanguage.allCases.filter { $0 != .english }
            .map { "personal.language.v1.\($0.rawValue)" }
        for key in keys { AppGroupConfig.defaults.set(Data([1]), forKey: key) }
        let words = KeyboardLanguage.allCases.map { "zqvreset\($0.rawValue)" }
        for (language, word) in zip(KeyboardLanguage.allCases, words) {
            AppGroupConfig.defaults.set([word], forKey: AppGroupConfig.learnedWordsKey(for: language))
        }
        XCTAssertEqual(TypingLanguageProfile(language: .spanish).learnedWords, ["zqvresetes"])
        XCTAssertEqual(AppGroupConfig.learnedWordCount, words.count)
        AppGroupConfig.clearLearnedWords()
        XCTAssertEqual(AppGroupConfig.learnedWordCount, 0)
        XCTAssertTrue(Set(words).isSubset(of: AppGroupConfig.wordsToUnlearn), "the keyboard takes them out of iOS's spell checker")
        for key in keys { XCTAssertNil(AppGroupConfig.defaults.object(forKey: key), key) }
    }

    /// "Reset learned words" in the app while the keyboard process runs: the stores it holds in memory (English's
    /// `shared` and the other languages', kept for the whole process) forget too, so a later save can't bring the
    /// words back.
    func testAResetInTheAppReachesTheRunningKeyboardsStores() {
        PersonalLanguage.forgetIfResetInTheApp() // note the current count
        let spanish = PersonalLanguage.forLanguage("es")
        for _ in 0..<PersonalLanguage.pairsToSuggest { spanish.notePair("una", "cerveza") }
        for _ in 0..<PersonalLanguage.pairsToSuggest { PersonalLanguage.shared.notePair("see", "youuu") }
        spanish.save()
        PersonalLanguage.shared.save()
        XCTAssertEqual(spanish.frequentNext(after: "una"), ["cerveza"])
        TouchModelStore.shared.add(letter: "q", layout: "resetTest", dx: 0.1, dy: 0.1)

        AppGroupConfig.clearLearnedWords() // the app
        PersonalLanguage.forgetIfResetInTheApp() // the keyboard's next appearance
        XCTAssertEqual(spanish.frequentNext(after: "una"), [])
        TouchModelStore.shared.save()
        XCTAssertNil(AppGroupConfig.defaults.object(forKey: "touch.model.v1"), "nor the taps")
        XCTAssertEqual(PersonalLanguage.shared.frequentNext(after: "see").contains("youuu"), false)
        spanish.notePair("hola", "amigo")
        spanish.save()
        let reloaded = PersonalLanguage(defaults: AppGroupConfig.defaults, storageKey: "personal.language.v1.es")
        XCTAssertEqual(reloaded.nextCounts(after: "una"), [:], "the reset words are not written back")
        XCTAssertEqual(PersonalLanguage.forLanguage("es") === spanish, true, "the same store, now empty")
    }

    func testFrenchApostropheKeyAndElisionInTheViewModel() {
        AppGroupConfig.keyboardLanguages = KeyboardLanguageSettings(enabled: [.french])
        AppGroupConfig.activeTypingLanguage = nil
        var text = ""
        let vm = KeyboardViewModel()
        vm.insertTextHandler = { text.append($0) }
        vm.deleteBackwardHandler = { if !text.isEmpty { text.removeLast() } }
        vm.documentContextBeforeInputProvider = { text }
        vm.documentContextAfterInputProvider = { "" }
        vm.postProcessorProvider = { nil }
        vm.usePersonalLanguage(PersonalLanguage(defaults: nil))
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: true, traits: FieldTraits())
        for ch in "j" { vm.handleCharacterTap(String(ch)) }
        vm.handleCharacterTap(FrenchApostropheKey.key)
        XCTAssertEqual(text.lowercased(), "j’")
        XCTAssertEqual(vm.activeWordPrefix, "", "the word after an elision starts fresh")
        for ch in "arruve" { vm.handleCharacterTap(String(ch)) }
        vm.handleSpaceTap()
        XCTAssertEqual(text.lowercased(), "j’arrive ")
        vm.handleCharacterTap(FrenchApostropheKey.key)
        XCTAssertTrue(text.hasSuffix("´"), "after a space the key types the acute accent")
    }
}

/// Test sentences (our own, written for these tests; `Fixtures/typing-sets.txt`, kept out of the Swift sources because
/// the English model's build excludes every string literal of AereKeyboardTests/*.swift).
enum LanguageTypingSets {
    private static let table: [String: [String]] = {
        guard let url = Bundle(for: TypingLanguagesTests.self).url(forResource: "typing-sets", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var out: [String: [String]] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2 { out[String(parts[0]), default: []].append(String(parts[1])) }
        }
        return out
    }()

    static func sentences(_ language: KeyboardLanguage) -> [String] { table[language.rawValue] ?? [] }

    /// Mixed sentences, the way bilingual people text (English plus the other language in one sentence).
    static func bilingual(_ partner: KeyboardLanguage) -> [String] { table["bi-" + partner.rawValue] ?? [] }

    /// W5a's held-out test sentences (tools/langeval/<code>.test.tsv, never trained on), read from the source tree.
    static func heldOut(_ language: KeyboardLanguage, limit: Int) -> [String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("tools/langeval/\(language.rawValue).test.tsv")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }
            .compactMap { $0.split(separator: "\t").last.map(String.init) }.prefix(limit).map { $0 }
    }
}
