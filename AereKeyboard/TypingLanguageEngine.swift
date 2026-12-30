import Foundation
import UIKit

// MARK: - Profile

/// What changes in the prediction engine from one typing language to another (`TextPredictionEngine.profile`).
/// English is `.english`: every English rule runs and nothing else changes, so an English-only keyboard is exactly
/// what it was. Every other language reads accent-folded keys (`FoldedText`), restores accents from its model's
/// display forms, learns its own words and fixes (Hex's "Learn each language separately"), and skips English's own
/// rules (contractions, "i" → "I", brand capitals, lone-letter words, the neural next-word model, which is English).
struct TypingLanguageProfile {
    let language: KeyboardLanguage
    /// Keys with several spellings (W5a's accent-variants list).
    var accents: AccentVariants = .empty
    /// Where learned words are kept (tests use their own defaults).
    var defaults: UserDefaults? = AppGroupConfig.defaults
    /// Telugu's letters (`hasFreeSpelling`).
    var letters: TeluguLetters?

    static let english = TypingLanguageProfile(language: .english)

    var isEnglish: Bool { language == .english }
    /// Its model's keys are UTF-8 with accents (every language but English).
    var usesUnicodeKeys: Bool { !isEnglish }
    /// German writes every noun with a capital (the model's display forms carry them).
    var capitalizesNouns: Bool { language == .german }
    /// French elides ("l'homme", "j'ai"): the word after the apostrophe is decoded on its own.
    var splitsElisions: Bool { language == .french }
    /// Telugu in English letters: a word has many right spellings, so one is never corrected into another
    /// (`TeluguSpelling`).
    var hasFreeSpelling: Bool { language == .telugu }
    /// iOS has a dictionary for every language here but Telugu in English letters.
    var usesSpellChecker: Bool { language != .telugu }
    /// What leaving a non-word as typed costs, nil where that is the same for all (`TextPredictionEngine.literalOOVCost`).
    func literalCost(of word: String) -> Double? {
        letters.flatMap { TeluguSpelling.literalCost(of: word, letters: $0) }
    }
    /// Generic next words when the model has too few (none: an empty bar beats English filler words).
    var fallbackNextWords: [String] { [] }

    /// The `UITextChecker` dictionary for this language (the fallback validity check for words outside the model).
    func checkerLanguage(available: [String]) -> String? {
        guard usesSpellChecker else { return nil }
        let candidates: [String]
        switch language {
        case .spanish: candidates = ["es_ES", "es", "es_MX"]
        case .french: candidates = ["fr_FR", "fr", "fr_CA"]
        case .german: candidates = ["de_DE", "de"]
        case .portuguese: candidates = ["pt_BR", "pt", "pt_PT"]
        default: candidates = [language.localeIdentifier.replacingOccurrences(of: "-", with: "_"), language.rawValue]
        }
        return candidates.first { available.contains($0) }
    }

    // MARK: Learned words (English: `AppGroupConfig.learnedWords`, unchanged)

    private var learnedKey: String { AppGroupConfig.learnedWordsKey(for: language) }

    var learnedWords: [String] {
        if isEnglish { return AppGroupConfig.learnedWords }
        return defaults?.stringArray(forKey: learnedKey) ?? []
    }

    func addLearnedWord(_ word: String) {
        if isEnglish { AppGroupConfig.addLearnedWord(word); return }
        var list = learnedWords
        guard !list.contains(where: { $0.lowercased() == word.lowercased() }) else { return }
        list.append(word)
        if list.count > 2000 { list.removeFirst(list.count - 2000) }
        defaults?.set(list, forKey: learnedKey)
    }

    func removeLearnedWord(_ lower: String) {
        if isEnglish {
            AppGroupConfig.learnedWords = AppGroupConfig.learnedWords.filter { $0.lowercased() != lower }
            return
        }
        defaults?.set(learnedWords.filter { $0.lowercased() != lower }, forKey: learnedKey)
    }

    /// "l'homme" → "homme" (French elisions only; anything else is returned whole).
    static func afterElision(_ word: String) -> String {
        guard let apostrophe = word.lastIndex(where: { $0 == "'" || $0 == "’" }), apostrophe != word.startIndex else {
            return word
        }
        let stem = word[..<apostrophe].lowercased()
        guard FoldedText.frenchElisions.contains(stem) else { return word }
        return String(word[word.index(after: apostrophe)...])
    }

    /// The word typed so far ends in an elision's apostrophe ("l'", "qu’"): the next letters start a new word.
    static func endsInElision(_ word: String) -> Bool {
        guard let last = word.last, last == "'" || last == "’" else { return false }
        return FoldedText.frenchElisions.contains(String(word.dropLast()).lowercased())
    }
}

// MARK: - Resources

/// One typing language's data, loaded only when the language is enabled: its memory-mapped model (clean,
/// file-backed pages, like English's), its accent variants and the swipe decoder over its words.
final class TypingLanguageResources: @unchecked Sendable {
    let language: KeyboardLanguage
    let model: LanguageModel
    let accents: AccentVariants
    /// Telugu only.
    let letters: TeluguLetters?
    private(set) lazy var swipeDecoder: SwipeDecoder = SwipeDecoder(model: model, network: .shared)

    init(language: KeyboardLanguage, model: LanguageModel, accents: AccentVariants, letters: TeluguLetters? = nil) {
        self.language = language
        self.model = model
        self.accents = accents
        self.letters = letters
    }

    /// Builds what the first word and swipe need, on the loading queue.
    func warmUp() {
        _ = swipeDecoder
        _ = AutocorrectDecoder(lm: model).completions(prefix: "va", context: .none, limit: 3)
    }

    /// Resource names tried for a language's model, best first (W5a's "es_ES.kbdict", …).
    static func resourceNames(_ language: KeyboardLanguage) -> [String] {
        [LanguageModel.resourceName(for: language), language.localeIdentifier.replacingOccurrences(of: "-", with: "_")]
            .compactMap { $0 }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [KeyboardLanguage: TypingLanguageResources] = [:]
    nonisolated(unsafe) private static var missing: Set<KeyboardLanguage> = []
    /// Tests: models to use instead of the bundle's (fixtures).
    nonisolated(unsafe) static var overrides: [KeyboardLanguage: TypingLanguageResources] = [:]
    /// Cross-language homographs (W5a's `homographs.txt`), loaded with the first bilingual pair.
    nonisolated(unsafe) static var homographsOverride: CrossLanguageHomographs?

    /// The language's data, or nil when the app has no model for it (then it types without autocorrect).
    /// English is `LanguageModel.shared` and never goes through here.
    static func load(_ language: KeyboardLanguage) -> TypingLanguageResources? {
        guard language != .english else { return nil }
        if let o = overrides[language] { return o }
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[language] { return hit }
        if missing.contains(language) { return nil }
        guard let resources = read(language) else {
            missing.insert(language)
            return nil
        }
        cache[language] = resources
        return resources
    }

    /// The language's files, mapped anew.
    static func read(_ language: KeyboardLanguage) -> TypingLanguageResources? {
        let bundles = [Bundle(for: TypingLanguageResources.self), Bundle.main] + Bundle.allBundles
        for name in resourceNames(language) {
            for bundle in bundles {
                guard let url = bundle.url(forResource: name, withExtension: "kbdict"),
                      let model = LanguageModel(url: url) else { continue }
                // W5a's accent map (`<locale>.accents.tsv`) isn't loaded: the decoder finds accented spellings in
                // the model itself, so the map's ~1 MB of dictionary never becomes dirty memory.
                return TypingLanguageResources(language: language, model: model, accents: .empty,
                                               letters: language == .telugu ? TeluguLetters.bundled() : nil)
            }
        }
        return nil
    }

    /// Releases the languages that are no longer enabled (their pages are clean and would be reclaimed anyway;
    /// dropping the mapping keeps the footprint to the enabled languages).
    static func keepOnly(_ languages: Set<KeyboardLanguage>) {
        lock.lock()
        cache = cache.filter { languages.contains($0.key) }
        missing = missing.filter { languages.contains($0) }
        lock.unlock()
    }

    /// The bilingual pair's homographs (W5a's `en_<code>.homographs.tsv`), loaded for that pair only.
    static func homographs(_ a: KeyboardLanguage, _ b: KeyboardLanguage) -> CrossLanguageHomographs {
        if let o = homographsOverride { return o }
        guard let name = CrossLanguageHomographs.pairName(a, b) else { return .empty }
        lock.lock()
        defer { lock.unlock() }
        if let loaded = loadedHomographs, loadedHomographsName == name { return loaded }
        let bundles = [Bundle(for: TypingLanguageResources.self), Bundle.main]
        let text = bundles.lazy.compactMap { $0.url(forResource: name + ".homographs", withExtension: "tsv") }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.first
        let value = text.map { CrossLanguageHomographs(tables: [name: CrossLanguageHomographs.parse($0)]) } ?? .empty
        loadedHomographs = value
        loadedHomographsName = name
        return value
    }
    nonisolated(unsafe) private static var loadedHomographsName: String?
    nonisolated(unsafe) private static var loadedHomographs: CrossLanguageHomographs?
}

// MARK: - The engine the keyboard talks to

/// The prediction engine for the user's typing languages (`KeyboardLanguageSettings`). The view model talks to this
/// one object; it forwards to one `TextPredictionEngine` per language.
///
/// - **English only** (the default): every call goes straight to the English engine, unchanged.
/// - **One language at a time** (bilingual typing off): the active language's engine; the globe key switches it.
/// - **Bilingual** (two languages, bilingual typing on): both engines see every word. Per word, the typed word is
///   kept when either language knows it (a valid word of one is never "corrected" into the other); a non-word takes
///   the better correction of the two, weighted by the language of the sentence so far (the last few words);
///   predictions mix both, the sentence's language first; cross-language homographs ("son", "die", "come") count
///   for neither side.
@MainActor
final class TypingLanguageEngine {
    /// The language whose engine decides (the active one; in bilingual typing, the sentence's current language is
    /// decided per word, see `sentenceLanguage`).
    private(set) var settings = KeyboardLanguageSettings()
    private(set) var active: KeyboardLanguage = .english
    private var engines: [KeyboardLanguage: TextPredictionEngine] = [:]
    private let english: TextPredictionEngine

    init(english: TextPredictionEngine) {
        self.english = english
        engines[.english] = english
    }

    convenience init() { self.init(english: TextPredictionEngine()) }

    /// Tests: an engine per language built from fixtures.
    func install(_ engine: TextPredictionEngine, for language: KeyboardLanguage) {
        engines[language] = engine
        engine.personal = personalStore(language)
    }

    /// The engine for `language`, built the first time (nil without a model for it: no autocorrect then).
    func engine(for language: KeyboardLanguage) -> TextPredictionEngine? {
        if let e = engines[language] { return e }
        guard !loadsInBackground(language), let res = TypingLanguageResources.load(language) else { return nil }
        return makeEngine(language, res)
    }

    private func makeEngine(_ language: KeyboardLanguage, _ res: TypingLanguageResources) -> TextPredictionEngine {
        let profile = TypingLanguageProfile(language: language, accents: res.accents, letters: res.letters)
        let engine = TextPredictionEngine(languageModel: res.model, profile: profile)
        engine.personal = personalStore(language)
        engine.isPrivate = english.isPrivate
        engine.learnsNothing = english.learnsNothing
        engines[language] = engine
        return engine
    }

    // MARK: Telugu loads after the keyboard is up

    /// Telugu's files are read on a queue once the keyboard shows (`loadInBackground`), and let go when it hides. Until
    /// they are in, its words can't be told from English slips, so nothing is corrected (`partnerUnavailable`).
    private var telugu: TypingLanguageResources?
    private var isLoadingTelugu = false
    /// A load that ends after the keyboard hid is dropped.
    private var loadGeneration = 0
    private static let loadQueue = DispatchQueue(label: "com.sanskarthapa.aere.languages.load", qos: .userInitiated)
    /// Tests: Telugu loads where it is first used, like the other languages.
    nonisolated(unsafe) static var loadsTeluguAtOnce = false
    /// Milliseconds the last load took from the request to its first use on the main thread, and on its queue.
    private(set) static var lastLoad: (total: Double, reading: Double)?

    private func loadsInBackground(_ language: KeyboardLanguage) -> Bool {
        language == .telugu && !Self.loadsTeluguAtOnce && TypingLanguageResources.overrides[language] == nil
    }

    /// Telugu is typed now (alone or beside another language) but not in yet.
    var isWaitingForTelugu: Bool {
        (active == .telugu || partnerLanguage == .telugu) && engines[.telugu] == nil && loadsInBackground(.telugu)
    }

    /// What the queue hands to the main thread. Holding the store keeps another keyboard's release from dropping it.
    private final class LoadedLanguage: @unchecked Sendable {
        let resources: TypingLanguageResources?
        var store: PersonalLanguage?
        var readingMilliseconds = 0.0
        init(resources: TypingLanguageResources?, store: PersonalLanguage?) { (self.resources, self.store) = (resources, store) }
    }

    /// Reads Telugu's files if they are needed and not in; `completion` runs when it can be typed.
    func loadInBackground(completion: @escaping @MainActor () -> Void) {
        guard isWaitingForTelugu, !isLoadingTelugu else { return }
        isLoadingTelugu = true
        let generation = loadGeneration
        let asked = CACurrentMediaTime()
        let readsStore = injectedPersonalFactory == nil
        Self.loadQueue.async { [weak self] in
            let started = CACurrentMediaTime()
            let resources = TypingLanguageResources.read(.telugu)
            // The store goes straight in: a reference left here would outlive a dropped load.
            let loaded = LoadedLanguage(resources: resources, store: readsStore && resources != nil
                ? PersonalLanguage.preload(KeyboardLanguage.telugu.rawValue) : nil)
            resources?.warmUp()
            loaded.readingMilliseconds = (CACurrentMediaTime() - started) * 1000
            Task { @MainActor [weak self] in
                let isCurrent = self?.loadGeneration == generation
                if isCurrent { self?.isLoadingTelugu = false }
                guard isCurrent, let self, let resources = loaded.resources, self.isWaitingForTelugu else {
                    // The keyboard hid, or Telugu was switched off, meanwhile: nothing read for it stays.
                    loaded.store = nil
                    PersonalLanguage.releaseLanguageStore(KeyboardLanguage.telugu.rawValue)
                    return
                }
                self.telugu = resources
                if let store = loaded.store { self.personalStores[.telugu] = store }
                loaded.store = nil
                self.makeEngine(.telugu, resources).adoptWords(from: self.english)
                Self.lastLoad = ((CACurrentMediaTime() - asked) * 1000, loaded.readingMilliseconds)
                completion()
            }
        }
    }

    /// The keyboard hid: everything of Telugu's goes, its learned words saved first.
    func releaseBackgroundLanguages() {
        loadGeneration += 1
        isLoadingTelugu = false
        guard telugu != nil else { return }
        personalStores[.telugu]?.save()
        engines[.telugu] = nil
        personalStores[.telugu] = nil
        telugu = nil
        swipeWords.unload() // its table holds the model; the next appearance builds it again
        if injectedPersonalFactory == nil { PersonalLanguage.releaseLanguageStore(KeyboardLanguage.telugu.rawValue) }
    }

    private var personalStores: [KeyboardLanguage: PersonalLanguage] = [:]
    private func personalStore(_ language: KeyboardLanguage) -> PersonalLanguage {
        if language == .english { return english.personal }
        if let p = personalStores[language] { return p }
        let p = injectedPersonalFactory?(language) ?? PersonalLanguage.forLanguage(language.rawValue)
        personalStores[language] = p
        return p
    }
    /// Writes the other languages' personal models (English's is `PersonalLanguage.shared`, saved by the controller).
    func savePersonalModels() { for p in personalStores.values { p.save() } }

    /// Tests / benchmarks: in-memory personal models.
    var injectedPersonalFactory: ((KeyboardLanguage) -> PersonalLanguage)?

    /// Applies the user's languages (read on every appearance). `active` is kept when still enabled.
    func apply(_ newSettings: KeyboardLanguageSettings, active requested: KeyboardLanguage? = nil) {
        settings = newSettings
        let enabled = newSettings.enabled.filter(TypingLanguageSupport.hasLayout)
        let wanted = requested ?? active
        active = enabled.contains(wanted) ? wanted : (enabled.first ?? .english)
        TypingLanguageResources.keepOnly(Set(enabled))
        engines = engines.filter { $0.key == .english || enabled.contains($0.key) }
        personalStores = personalStores.filter { enabled.contains($0.key) }
        if !enabled.contains(.telugu) { telugu = nil }
        if injectedPersonalFactory == nil { PersonalLanguage.keepLanguageStores(Set(enabled.map(\.rawValue))) }
        if newSettings.isEnglishOnly { active = .english }
    }

    /// The other language typed together with the active one (bilingual typing on, two languages enabled).
    var partnerLanguage: KeyboardLanguage? {
        guard settings.bilingualTyping else { return nil }
        let enabled = settings.enabled.filter(TypingLanguageSupport.hasLayout)
        guard enabled.count >= 2, enabled.contains(active) else { return nil }
        let pairs = Array(enabled.prefix(2))
        guard pairs.contains(active) else { return nil }
        return pairs.first { $0 != active }
    }

    var isBilingual: Bool { partnerLanguage != nil && partnerEngine != nil && activeEngine != nil }

    /// The active language's engine; English's when that language has no model yet (layout only).
    private var activeEngine: TextPredictionEngine? { engine(for: active) }
    private var partnerEngine: TextPredictionEngine? { partnerLanguage.flatMap(engine(for:)) }
    /// Engine used for calls with no language decision to make.
    private var primary: TextPredictionEngine { activeEngine ?? english }
    /// Whether the active language can autocorrect (has a model).
    var hasModelForActiveLanguage: Bool { activeEngine != nil }
    /// Autocorrect and predictions run only in a language with a model: without one (its data not installed) the
    /// keys type but nothing is corrected, rather than "correcting" it into English.
    private var decides: Bool { active == .english || activeEngine != nil }
    /// Bilingual typing asked for, but the other language has no model: its words must not be corrected into the
    /// active language, so nothing is applied on space (the bar still predicts).
    private var partnerUnavailable: Bool { partnerLanguage != nil && partnerEngine == nil }

    /// Every engine that sees committed words (both in bilingual typing).
    private var listeners: [TextPredictionEngine] {
        guard isBilingual, let p = partnerEngine else { return [primary] }
        return [primary, p]
    }

    // MARK: Sentence language (bilingual)

    /// P(the sentence so far is in the active language) from its last few words: a word only one language knows
    /// counts fully for it, a word both know counts by how much likelier it is in each, a listed homograph not at
    /// all. With nothing to go on, a slight lean to the active (primary) language.
    func sentenceLanguageWeight(contextBefore: String?) -> Double {
        guard isBilingual, let a = activeEngine, let b = partnerEngine, let other = partnerLanguage else { return 1 }
        let words = Self.sentenceWords(contextBefore, limit: 4)
        var score = 0.4  // the primary language's lean
        let homographs = TypingLanguageResources.homographs(active, other)
        for (i, word) in words.reversed().enumerated() {
            let recency = 1.0 / Double(i + 1)
            let key = word.lowercased().replacingOccurrences(of: "’", with: "'").precomposedStringWithCanonicalMapping
            if let (la, lb) = homographs.odds(key, active, other) {
                // Spelled the same in both ("son", "die"): half its odds, capped.
                score += 0.5 * max(-1, min(1, (la - lb) / 3)) * recency
                continue
            }
            let inA = a.modelContains(word) || a.isKnownWord(word)
            let inB = b.modelContains(word) || b.isKnownWord(word)
            switch (inA, inB) {
            case (true, false): score += 1.6 * recency
            case (false, true): score -= 1.6 * recency
            case (true, true):
                // Accents decide ("está" is Spanish, not English), else the unigram odds, capped.
                if FoldedText.hasAccent(word), active == .english || other == .english {
                    score += (active == .english ? -1.2 : 1.2) * recency
                } else if let la = a.unigramLogProb(of: word), let lb = b.unigramLogProb(of: word) {
                    // An English word used in Telugu too ("help") says nothing for Telugu, only a far likelier one ("em").
                    if let pair = teluguPair(a, b), case let lead = pair.teluguIsActive ? la - lb : lb - la,
                       lead > 0, lead < Self.loanWordLead { continue }
                    score += max(-1, min(1, (la - lb) / 3)) * recency
                }
            default:
                // Neither knows it, but it looks Telugu: some evidence for Telugu.
                if let pair = teluguPair(a, b), looksTelugu(word, pair.telugu, pair.other) {
                    score += (pair.teluguIsActive ? 0.8 : -0.8) * recency
                }
            }
        }
        return 1 / (1 + exp(-score))
    }

    /// The last `limit` words of the current sentence (most recent last).
    static func sentenceWords(_ context: String?, limit: Int) -> [String] {
        guard let context else { return [] }
        var words: [String] = []
        var current = ""
        for ch in context.suffix(120) {
            if ch.isLetter || ch == "'" || ch == "’" {
                current.append(ch)
            } else {
                if !current.isEmpty { words.append(current); current = "" }
                if ".!?\n¿¡".contains(ch) { words.removeAll() }
            }
        }
        // The word being typed isn't context.
        return Array(words.suffix(limit))
    }

    /// The language the next word most likely belongs to (bilingual), else the active one.
    func likelyLanguage(contextBefore: String?) -> KeyboardLanguage {
        guard isBilingual, let other = partnerLanguage else { return active }
        return sentenceLanguageWeight(contextBefore: contextBefore) >= 0.5 ? active : other
    }

    /// The engine whose language the word belongs to (for learning: words and fixes stay with their language).
    private func engineOwning(word: String, contextBefore: String?) -> TextPredictionEngine {
        guard isBilingual, let a = activeEngine, let b = partnerEngine else { return primary }
        let inA = a.modelContains(word), inB = b.modelContains(word)
        if inA != inB { return inA ? a : b }
        if !inA, let pair = teluguPair(a, b), looksTelugu(word, pair.telugu, pair.other) { return pair.telugu }
        return likelyLanguage(contextBefore: contextBefore) == active ? a : b
    }

    // MARK: Forwarded state

    var isPrivate: Bool {
        get { english.isPrivate }
        set { for e in engines.values { e.isPrivate = newValue } }
    }

    var learnsNothing: Bool {
        get { english.learnsNothing }
        set { for e in engines.values { e.learnsNothing = newValue } }
    }

    var personal: PersonalLanguage {
        get { english.personal }
        set { english.personal = newValue; personalStores = [:]; injectedPersonalFactory = { _ in PersonalLanguage(defaults: nil) } }
    }

    var lastAutocorrect: AutocorrectRecord? { primary.lastAutocorrect }

    func clearLastAutocorrect() { for e in listeners { e.clearLastAutocorrect() } }
    func clearCommittedWords() { for e in listeners { e.clearCommittedWords() } }
    func currentWord(before context: String?) -> String { primary.currentWord(before: context) }
    func isCursorMidWord(after contextAfter: String?) -> Bool { primary.isCursorMidWord(after: contextAfter) }
    func reloadLearnedWords() { for e in engines.values { e.reloadLearnedWords() } }
    func updateLexicon(_ entries: [(input: String, text: String)]) {
        english.updateLexicon(entries)
        for (lang, e) in engines where lang != .english { e.updateLexicon(entries) }
        swipeWords.setLexicon(entries)
    }
    /// `written`: the same words as the user writes them, for swiping.
    func setVocabularyWords(_ words: Set<String>, written: [String]) {
        for e in engines.values { e.setVocabularyWords(words) }
        swipeWords.setAdded(written)
    }
    func releaseCaches() {
        for e in engines.values { e.releaseCaches() }
        swipeWords.unload() // the next swipe builds its table again
    }
    func waitForBackgroundWork() { for e in listeners { e.waitForBackgroundWork() } }
    func prefetchNextLetterPrior(forPrefix prefix: String) { primary.prefetchNextLetterPrior(forPrefix: prefix) }
    func noteSpaceTapAfterLastWord(_ geometry: [Character: Double]?) { for e in listeners { e.noteSpaceTapAfterLastWord(geometry) } }
    func prefetchRetroactiveCandidates(contextBefore: String?) {
        for e in listeners { e.prefetchRetroactiveCandidates(contextBefore: contextBefore) }
    }
    func prefetchSpaceMerge(contextBefore: String?) { for e in listeners { e.prefetchSpaceMerge(contextBefore: contextBefore) } }
    func setActiveTapGeometry(word: String, taps: [[Character: Double]]?) {
        for e in listeners { e.setActiveTapGeometry(word: word, taps: taps) }
    }
    func noteCommittedWord(typed: String, inserted: String, taps: [[Character: Double]]?, locked: Bool, trigger: String) {
        for e in listeners { e.noteCommittedWord(typed: typed, inserted: inserted, taps: taps, locked: locked, trigger: trigger) }
    }
    func recordAutocorrect(original: String, corrected: String, triggerText: String) {
        for e in listeners { e.recordAutocorrect(original: original, corrected: corrected, triggerText: triggerText) }
    }
    func clearAllAutocorrectHistory() { for e in listeners { e.clearAllAutocorrectHistory() } }
    func consumeRevertRecord(_ record: AutocorrectRecord) { for e in listeners { e.consumeRevertRecord(record) } }
    func matchingRevertRecord(forContextBeforeInput context: String?) -> (record: AutocorrectRecord, includesTrigger: Bool)? {
        primary.matchingRevertRecord(forContextBeforeInput: context)
    }
    func ignoreLiteralWord(_ word: String) { for e in listeners { e.ignoreLiteralWord(word) } }
    func learnAndIgnoreWord(_ word: String) {
        // Until Telugu is in, whose word it is can't be told: it is kept as typed, and learned the next time.
        guard !isWaitingForTelugu else {
            if !isPrivate { ignoreLiteralWord(word) }
            return
        }
        guard isBilingual else { primary.learnAndIgnoreWord(word); return }
        // The word is kept in both (never corrected by either), learned in the language it was typed in.
        let owner = engineOwning(word: word, contextBefore: nil)
        for e in listeners where e !== owner { e.ignoreLiteralWord(word) }
        owner.learnAndIgnoreWord(word)
    }
    @discardableResult
    func learnWordNow(_ word: String) -> Bool {
        !isWaitingForTelugu && engineOwning(word: word, contextBefore: nil).learnWordNow(word)
    }
    func forgetWord(_ word: String) { for e in listeners { e.forgetWord(word) } }
    func isLearnedWord(_ word: String) -> Bool { listeners.contains { $0.isLearnedWord(word) } }
    func isKnownWord(_ word: String) -> Bool { listeners.contains { $0.isKnownWord(word) } }
    func notePersonalFix(typed: String, picked: String) {
        guard !isWaitingForTelugu else { return }
        engineOwning(word: picked, contextBefore: nil).notePersonalFix(typed: typed, picked: picked)
    }
    func notePersonalPair(contextBefore context: String) {
        guard !isWaitingForTelugu else { return } // a Telugu word mustn't be learned as English
        guard isBilingual else { primary.notePersonalPair(contextBefore: context); return }
        let words = Self.sentenceWords(context, limit: 2)
        engineOwning(word: words.last ?? "", contextBefore: context).notePersonalPair(contextBefore: context)
    }
    func didApplyRetroactiveCorrection(_ fix: RetroactiveCorrection, currentTyped: String, taps: [[Character: Double]]?,
                                       trigger: String) {
        for e in listeners { e.didApplyRetroactiveCorrection(fix, currentTyped: currentTyped, taps: taps, trigger: trigger) }
    }
    func prefetchNeuralBoundary(contextBefore context: String?, completion: @escaping @MainActor () -> Void) -> Bool {
        // The neural next-word model is English's alone.
        guard primary === english else { return false }
        return english.prefetchNeuralBoundary(contextBefore: context, completion: completion)
    }

    /// A French elision was just typed ("l'", "qu’"): the letters after it are a new word.
    func isElisionBoundary(_ typedSoFar: String) -> Bool {
        let french = active == .french || (isBilingual && partnerLanguage == .french)
        return french && TypingLanguageProfile.endsInElision(typedSoFar)
    }

    // MARK: Hit-testing priors

    func nextLetterPrior(forPrefix prefix: String, contextBefore: String? = nil) -> [Character: Double] {
        guard isBilingual, let a = activeEngine, let b = partnerEngine else {
            guard decides else { return [:] }
            return primary.nextLetterPrior(forPrefix: prefix, contextBefore: contextBefore)
        }
        let w = sentenceLanguageWeight(contextBefore: contextBefore)
        let pa = a.nextLetterPrior(forPrefix: prefix, contextBefore: contextBefore)
        let pb = b.nextLetterPrior(forPrefix: prefix, contextBefore: contextBefore)
        guard !pa.isEmpty || !pb.isEmpty else { return [:] }
        if pa.isEmpty { return pb }
        if pb.isEmpty { return pa }
        var out: [Character: Double] = [:]
        for (ch, v) in pa { out[ch, default: 0] += w * v }
        for (ch, v) in pb { out[ch, default: 0] += (1 - w) * v }
        return out
    }

    func wordEndProbability(forPrefix prefix: String, contextBefore: String? = nil, misspelledEnd: Double? = nil) -> Double {
        guard isBilingual, let a = activeEngine, let b = partnerEngine else {
            return primary.wordEndProbability(forPrefix: prefix, contextBefore: contextBefore, misspelledEnd: misspelledEnd)
        }
        return max(a.wordEndProbability(forPrefix: prefix, contextBefore: contextBefore, misspelledEnd: misspelledEnd),
                   b.wordEndProbability(forPrefix: prefix, contextBefore: contextBefore, misspelledEnd: misspelledEnd))
    }

    // MARK: Suggestions and autocorrect

    func computeSuggestionsAsync(forContextBeforeInput context: String?, contextAfterInput contextAfter: String? = nil,
                                 enabled: Bool, isCapsLock: Bool = false,
                                 completion: @escaping @MainActor ([TextSuggestion]) -> Void) {
        guard isBilingual, let a = activeEngine, let b = partnerEngine else {
            guard decides else { completion([]); return }
            guard partnerUnavailable else {
                primary.computeSuggestionsAsync(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: enabled,
                                                isCapsLock: isCapsLock, completion: completion)
                return
            }
            primary.computeSuggestionsAsync(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: enabled,
                                            isCapsLock: isCapsLock) { out in
                completion(out.map { $0.kind == .autocorrect ? TextSuggestion(text: $0.text, kind: .prediction) : $0 })
            }
            return
        }
        a.computeSuggestionsAsync(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: enabled,
                                  isCapsLock: isCapsLock) { [weak self] _ in
            b.computeSuggestionsAsync(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: enabled,
                                      isCapsLock: isCapsLock) { [weak self] _ in
                guard let self else { return }
                completion(self.suggestions(forContextBeforeInput: context, contextAfterInput: contextAfter,
                                            enabled: enabled, isCapsLock: isCapsLock))
            }
        }
    }

    func suggestions(forContextBeforeInput context: String?, contextAfterInput contextAfter: String? = nil,
                     enabled: Bool, isCapsLock: Bool = false) -> [TextSuggestion] {
        guard isBilingual, let a = activeEngine, let b = partnerEngine else {
            guard decides else { return [] }
            let out = primary.suggestions(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: enabled,
                                          isCapsLock: isCapsLock)
            return partnerUnavailable ? out.map { $0.kind == .autocorrect ? TextSuggestion(text: $0.text, kind: .prediction) : $0 } : out
        }
        guard enabled else { return [] }
        let sa = a.suggestions(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: true, isCapsLock: isCapsLock)
        let sb = b.suggestions(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: true, isCapsLock: isCapsLock)
        let word = a.currentWord(before: context)
        let w = sentenceLanguageWeight(contextBefore: word.isEmpty ? context : context.map { String($0.dropLast(word.count)) })
        if let pair = teluguPair(a, b) { return merge(pair, word: word, active: sa, partner: sb, activeWeight: w, context: context) }
        return BilingualMerge.merge(word: word, primary: sa, partner: sb, primaryWeight: w,
                                    primaryKnows: protects(a, word, languageWeight: w),
                                    partnerKnows: protects(b, word, languageWeight: 1 - w),
                                    score: { [weak a, weak b] candidate, fromPrimary in
                                        (fromPrimary ? a : b)?.readingScore(typed: word, candidate: candidate, contextBefore: context)
                                    })
    }

    func pendingAutocorrect(forContextBeforeInput context: String?, contextAfterInput contextAfter: String? = nil,
                            enabled: Bool, isCapsLock: Bool = false) -> (original: String, replacement: String)? {
        guard isBilingual, let a = activeEngine, let b = partnerEngine else {
            guard decides, !partnerUnavailable else { return nil }
            return primary.pendingAutocorrect(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: enabled,
                                              isCapsLock: isCapsLock)
        }
        guard enabled, !a.isCursorMidWord(after: contextAfter) else { return nil }
        let word = a.currentWord(before: context)
        guard !word.isEmpty else { return nil }
        if word.count == 1, let pair = teluguPair(a, b) {
            // "e" (this) and "o" are Telugu words; in a Telugu sentence every lone letter stays ("i" may be "e" there).
            let before = context.map { String($0.dropLast(word.count)) }
            guard !["e", "o"].contains(word.lowercased()), likelyLanguage(contextBefore: before) != .telugu else { return nil }
            return pair.other.pendingAutocorrect(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: true,
                                                 isCapsLock: isCapsLock)
        }
        if word.count == 1 {
            // A lone letter that is a common word of either language stays ("a", Spanish "y", "o", Portuguese "e");
            // any other is the sentence language's to read (English's "k" → "I").
            let common = { (e: TextPredictionEngine) in (e.unigramLogProb(of: word) ?? -99) >= Self.commonWordLogProb }
            if common(a) && !a.profile.isEnglish || common(b) && !b.profile.isEnglish { return nil }
            let lead = likelyLanguage(contextBefore: context) == active ? a : b
            return lead.pendingAutocorrect(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: true,
                                           isCapsLock: isCapsLock)
        }
        let merged = suggestions(forContextBeforeInput: context, contextAfterInput: contextAfter, enabled: true, isCapsLock: isCapsLock)
        if let auto = merged.first(where: { $0.kind == .autocorrect }), auto.text != word { return (word, auto.text) }
        return nil
    }

    func retroactiveCorrection(contextBefore: String, currentTyped: String, currentFinal: String,
                               currentTaps: [[Character: Double]]? = nil, contextAfter: String? = nil,
                               isCapsLock: Bool = false) -> RetroactiveCorrection? {
        guard isBilingual, let a = activeEngine, let b = partnerEngine else {
            guard decides, !partnerUnavailable else { return nil }
            let fix = primary.retroactiveCorrection(contextBefore: contextBefore, currentTyped: currentTyped, currentFinal: currentFinal,
                                                    currentTaps: currentTaps, contextAfter: contextAfter, isCapsLock: isCapsLock)
            // English's joint decision is tuned for English's one-letter words; elsewhere a one-letter word stays
            // ("o" → "do", "é" → "me" are wrong far more often than right).
            if let fix, active != .english, Self.changesOneLetterWord(fix) { return nil }
            if let fix, primary.profile.hasFreeSpelling,
               !allows(fix, telugu: primary, other: nil, lead: primary, contextBefore: contextBefore) { return nil }
            return fix
        }
        // The engine of the sentence's language decides the pair; a fix that changes a word either language knows
        // into something else is refused (never "correct" one language into the other).
        let wActive = sentenceLanguageWeight(contextBefore: contextBefore)
        let lead = wActive >= 0.5 ? a : b
        let other = lead === a ? b : a
        let otherWeight = lead === a ? 1 - wActive : wActive
        guard let fix = lead.retroactiveCorrection(contextBefore: contextBefore, currentTyped: currentTyped,
                                                   currentFinal: currentFinal, currentTaps: currentTaps,
                                                   contextAfter: contextAfter, isCapsLock: isCapsLock) else { return nil }
        if Self.changesOneLetterWord(fix) && (active != .english || likelyLanguage(contextBefore: contextBefore) != .english) {
            return nil
        }
        if let pair = teluguPair(a, b) {
            return allows(fix, telugu: pair.telugu, other: pair.other, lead: lead, contextBefore: contextBefore) ? fix : nil
        }
        let originals = fix.original.split(separator: " ").map(String.init)
        let finals = fix.replacement.split(separator: " ").map(String.init)
        if originals.count == finals.count {
            for (o, f) in zip(originals, finals) where o != f {
                if protects(other, o, languageWeight: otherWeight) { return nil }
            }
        } else if originals.contains(where: { protects(other, $0, languageWeight: otherWeight) }) {
            return nil
        }
        return fix
    }

    /// Whether `word` counts as a real word of `engine`'s language here, so it is never changed into the other
    /// language: the user's own words (learned, contacts, My Words) and accented words always; a model word when it
    /// is common in that language (`commonWordLogProb`) or the sentence isn't clearly in the other language
    /// (`languageWeight`, P(this language) ≥ `foreignWordMinWeight`). A rare word of the other language in a sentence
    /// clearly in this one is more often a typo of one of this language's words ("smai" isn't Portuguese for anything
    /// the English sentence wanted).
    func protects(_ engine: TextPredictionEngine, _ word: String, languageWeight: Double) -> Bool {
        let inModel = engine.modelContains(word)
        if engine.isKnownWord(word) && !inModel { return true }
        guard inModel else { return false }
        if FoldedText.hasAccent(word) || languageWeight >= Self.foreignWordMinWeight { return true }
        return (engine.unigramLogProb(of: word) ?? -99) >= Self.commonWordLogProb
    }

    /// See `protects`.
    nonisolated(unsafe) static var foreignWordMinWeight = 0.2

    /// A word this likely (ln unigram P) counts as a common word of its language.
    static let commonWordLogProb = -9.5

    // MARK: Telugu beside another language

    private struct TeluguPair {
        let telugu: TextPredictionEngine
        let other: TextPredictionEngine
        let teluguIsActive: Bool
    }

    /// The two engines when one of them is Telugu's, `a` being the active language's.
    private func teluguPair(_ a: TextPredictionEngine, _ b: TextPredictionEngine) -> TeluguPair? {
        if a.profile.hasFreeSpelling { return TeluguPair(telugu: a, other: b, teluguIsActive: true) }
        if b.profile.hasFreeSpelling { return TeluguPair(telugu: b, other: a, teluguIsActive: false) }
        return nil
    }

    /// Whether a word that neither list has is probably Telugu: by its letters, or a listed word with an ending.
    private func looksTelugu(_ word: String, _ telugu: TextPredictionEngine, _ other: TextPredictionEngine?) -> Bool {
        telugu.profile.letters?.looksTelugu(word) == true || telugu.knowsStem(of: word) || other?.knowsStem(of: word) == true
    }

    /// A word at least this likely in the other language is that language's, however common it is beside Telugu.
    private static let borrowedWordLogProb = -11.5
    /// How much likelier (ln P) a word of both lists must be in Telugu to say that a sentence is Telugu.
    private static let loanWordLead = 3.0

    enum TeluguShare { case nothing, part, most }

    /// How much of a finished sentence is Telugu, for the checks that only know another language (✨ Fix). All of it while
    /// Telugu is still loading.
    func teluguShare(of sentence: String) -> TeluguShare {
        guard active == .telugu || partnerLanguage == .telugu else { return .nothing }
        guard engine(for: .telugu) != nil else { return isWaitingForTelugu ? .most : .nothing }
        let words = sentence.split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" }).filter { $0.count > 1 }
        let telugu = words.filter { isTeluguWord(String($0)) }.count
        return telugu == 0 ? .nothing : telugu * 2 >= words.count ? .most : .part
    }

    /// Whether `word` is Telugu rather than the language typed with it (English when Telugu is typed alone).
    func isTeluguWord(_ word: String) -> Bool {
        guard active == .telugu || partnerLanguage == .telugu, let telugu = engine(for: .telugu), word.count > 1 else { return false }
        let other = (active == .telugu ? partnerEngine : activeEngine) ?? english
        switch (telugu.isKnownWord(word), other.isKnownWord(word)) {
        case (true, false): return true
        case (false, true): return false
        case (true, true):
            // Telugu's list is full of English words people mix in ("meeting", "call").
            let theirs = other.unigramLogProb(of: word) ?? -99
            return theirs < Self.borrowedWordLogProb && (telugu.unigramLogProb(of: word) ?? -99) > theirs
        case (false, false): return looksTelugu(word, telugu, other)
        }
    }

    /// The bar for Telugu mixed with another language. `BilingualMerge` decides as for every pair, but no list has all
    /// spellings of Telugu, so a word neither language has is only corrected when that clearly beats reading it as
    /// Telugu (`TeluguSpelling.literalCost`).
    private func merge(_ pair: TeluguPair, word: String, active sa: [TextSuggestion], partner sb: [TextSuggestion],
                       activeWeight w: Double, context: String?) -> [TextSuggestion] {
        var telugu = pair.teluguIsActive ? sa : sb
        var other = pair.teluguIsActive ? sb : sa
        let teluguWeight = pair.teluguIsActive ? w : 1 - w
        var knowsTelugu = false, knowsOther = false
        var literal: Double?
        var isEnglishSlip = false, isEnglishsOwn = false
        if !word.isEmpty {
            // The user's own text replacements and fixes come before either language.
            if pair.other.hasOwnReplacement(for: word) { return other }
            if pair.telugu.hasOwnReplacement(for: word) { return telugu }
            let isUsersOwn = pair.telugu.isLearnedWord(word) || isOwnSpelling(word, pair.telugu)
            knowsTelugu = isUsersOwn || protects(pair.telugu, word, languageWeight: teluguWeight)
            knowsOther = protects(pair.other, word, languageWeight: 1 - teluguWeight)
            if knowsTelugu, knowsOther, let auto = other.first(where: { $0.kind == .autocorrect }),
               auto.text.lowercased() == word.lowercased(), word.count > 1 || teluguWeight < 0.5 {
                knowsTelugu = false // an English word Telugu's list has too: its capital is English's ("monday", "i")
            }
            // One of English's own words that English would change here ("vet" → "get"): as with English alone, unless the
            // sentence is Telugu or the word is an everyday or the user's own Telugu word.
            if knowsOther, !isUsersOwn, pair.other.profile.isEnglish, teluguWeight < 0.5,
               let auto = other.first(where: { $0.kind == .autocorrect }), auto.text.lowercased() != word.lowercased(),
               pair.telugu.modelContains(word) || !knowsTelugu,
               (pair.telugu.unigramLogProb(of: word) ?? -99) < Self.commonWordLogProb {
                (knowsTelugu, knowsOther, isEnglishsOwn) = (false, false, true)
                telugu = telugu.map { $0.kind == .autocorrect ? TextSuggestion(text: $0.text, kind: .prediction) : $0 }
            }
            // Another word's ending on it ("officeki"): a Telugu word too, but not in an English sentence when it is one slip
            // away from a common word ("songa": "son" + "ga", or "song").
            let isSlipWithEnding = isSlipDespiteEnding(word, of: other.first { $0.kind == .autocorrect }?.text, pair.other,
                                                       teluguWeight: teluguWeight)
            var isKnownByEnding = false
            if !isSlipWithEnding, !knowsTelugu, !knowsOther, !isEnglishsOwn, !(teluguWeight < 0.5 && pair.other.hasWrittenRule(for: word)),
               pair.telugu.knowsStem(of: word) || pair.other.knowsStem(of: word) {
                (knowsTelugu, isKnownByEnding) = (true, true)
            }
            if pair.other.profile.isEnglish {
                other.removeAll { $0.kind != .literal && TeluguSpelling.cutsEnding($0.text, orTo: false) }
            }
            // English's guesses at a Telugu word ("chestunnav" → "chestnut") say nothing.
            if knowsTelugu, !pair.other.modelContains(word), !(isKnownByEnding && teluguWeight < Self.clearlyEnglishWeight) { other = [] }
            if !knowsTelugu, !knowsOther, !isEnglishsOwn, !(teluguWeight < 0.5 && pair.other.hasWrittenRule(for: word)),
               let cost = pair.telugu.profile.literalCost(of: word.lowercased()) {
                isEnglishSlip = isSlipOfCommonEnglish(word, pair, telugu: telugu, other: other, teluguWeight: teluguWeight)
                    || isSlipWithEnding && other.contains { $0.kind == .autocorrect && $0.text.contains(" ") }
                let bonus = isEnglishSlip && (isSlipWithEnding || pair.telugu.profile.letters?.looksTelugu(word) != true)
                    ? Self.commonEnglishBonus : 0
                literal = cost + bonus - (pair.teluguIsActive ? BilingualMerge.prior(activeWeight: w) : 0)
            }
            if isEnglishSlip { // no rare Telugu word, nor two, in its place: only offered
                telugu = telugu.map { item in
                    guard item.kind == .autocorrect, item.text.contains(" ")
                        || (pair.telugu.unigramLogProb(of: item.text) ?? -99) < Self.commonWordLogProb else { return item }
                    return TextSuggestion(text: item.text, kind: .prediction)
                }
            }
        }
        // One spelling of a word in the bar, the other language's when both have it ("Monday", "monday").
        telugu.removeAll { item in
            item.kind == .prediction && other.contains { $0.kind != .literal && $0.text != item.text && isOneWord($0.text, item.text, pair) }
        }
        let (a, b) = pair.teluguIsActive ? (pair.telugu, pair.other) : (pair.other, pair.telugu)
        let merged = BilingualMerge.merge(word: word, primary: pair.teluguIsActive ? telugu : other,
                                    partner: pair.teluguIsActive ? other : telugu, primaryWeight: w,
                                    primaryKnows: pair.teluguIsActive ? knowsTelugu : knowsOther,
                                    partnerKnows: pair.teluguIsActive ? knowsOther : knowsTelugu,
                                    literalCost: literal) { candidate, fromPrimary in
            let engine = fromPrimary ? a : b
            let score = candidate.contains(" ")
                ? engine.splitReadingScore(typed: word, candidate: candidate, contextBefore: context)
                : engine.readingScore(typed: word, candidate: candidate, contextBefore: context)
            return isEnglishSlip && fromPrimary == pair.teluguIsActive ? score.map { $0 + Self.teluguOverEnglishCost } : score
        }
        // In a Telugu sentence, letters that begin a Telugu word are more likely that than a slip of another language's
        // ("vas": "vastanu", not "has"): such a guess comes last.
        func continues(_ s: TextSuggestion) -> Bool { s.text.lowercased().hasPrefix(word.lowercased()) }
        let rest = telugu.filter { $0.kind == .prediction && continues($0) }
        guard !word.isEmpty, teluguWeight >= 0.5, !rest.isEmpty else { return merged }
        let guesses = merged.filter { $0.kind == .prediction && !continues($0) }
        var out = merged.filter { $0.kind != .prediction || continues($0) }
        for s in rest + guesses where out.count < 3 && !out.contains(where: { $0.text.lowercased() == s.text.lowercased() }) { out.append(s) }
        return out
    }

    /// Whether English corrects `word` to one of its commonest words in a sentence that isn't clearly Telugu so far
    /// ("veey", "thna"): losing those fixes is worse than losing a rare Telugu word. Not for a likely spelling of an
    /// everyday Telugu word ("nen", "nenu") or the user's own.
    private func isSlipOfCommonEnglish(_ word: String, _ pair: TeluguPair, telugu: [TextSuggestion], other: [TextSuggestion],
                                       teluguWeight: Double) -> Bool {
        guard pair.other.profile.isEnglish, teluguWeight < Self.clearlyTeluguWeight, word.count >= 2,
              let fix = other.first(where: { $0.kind == .autocorrect })?.text, fix.count >= 3, !fix.contains(" "),
              (pair.other.unigramLogProb(of: fix) ?? -99) >= Self.commonEnglishLogProb else { return false }
        if isOwnSpelling(word, pair.telugu) { return false }
        return !telugu.contains {
            $0.kind != .literal && (pair.telugu.unigramLogProb(of: $0.text) ?? -99) >= Self.commonWordLogProb
                && TeluguSpelling.mayBeSpelling(word, of: $0.text, letters: pair.telugu.profile.letters)
        }
    }

    /// Whether the user writes a Telugu word this way.
    private func isOwnSpelling(_ word: String, _ telugu: TextPredictionEngine) -> Bool {
        !telugu.isPrivate && telugu.personal.spelling(forSound: TeluguSpelling.offerKey(word)) == word.lowercased()
    }

    /// Whether a word that reads as another with a Telugu ending ("thinga": "thin" + "ga") is, in an English sentence, one
    /// slip away from the common English word `fix`, or lacks the space between two ("feela": "feel a"). Cutting the ending
    /// off ("movieki") is two slips.
    private func isSlipDespiteEnding(_ word: String, of fix: String?, _ other: TextPredictionEngine, teluguWeight: Double) -> Bool {
        guard let fix, teluguWeight < Self.clearlyEnglishWeight, other.profile.isEnglish else { return false }
        let words = fix.split(separator: " ").map(String.init)
        guard words.count == 1 ? TeluguSpelling.isOneSlip(word, of: fix)
            : words.joined().lowercased() == word.lowercased() && !TeluguSpelling.cutsEnding(fix) else { return false }
        return words.allSatisfy { (other.unigramLogProb(of: $0) ?? -99) >= Self.commonEnglishLogProb }
    }

    /// The share of Telugu from which a sentence is clearly Telugu; one just begun is at 0.4 or 0.6.
    private static let clearlyTeluguWeight = 0.65
    /// Under it there is something English before the word.
    private static let clearlyEnglishWeight = 0.4
    /// ln P of the 3,000th commonest English word.
    private static let commonEnglishLogProb = -9.92
    /// What leaving a slip of such a word costs more, and what a Telugu reading must win by (docs/research/telugu.md).
    private static let commonEnglishBonus = 0.8, teluguOverEnglishCost = 0.4

    /// Two spellings of one word: the same letters, or the same sound unless both are words of the other language
    /// ("see" and "si" in Spanish, "tin" and "thin" in English).
    private func isOneWord(_ x: String, _ y: String, _ pair: TeluguPair?) -> Bool {
        if x.lowercased() == y.lowercased() { return true }
        guard TeluguSpelling.offerKey(x) == TeluguSpelling.offerKey(y) else { return false }
        return !(pair?.other.modelContains(x) == true && pair?.other.modelContains(y) == true)
    }

    /// Whether a fix of the last two words may be made where Telugu is typed: never one spelling into another, never a
    /// word only Telugu has or that looks Telugu, unless what replaces it clearly reads better.
    func allows(_ fix: RetroactiveCorrection, telugu: TextPredictionEngine, other: TextPredictionEngine?,
                        lead: TextPredictionEngine, contextBefore: String) -> Bool {
        func bare(_ s: Substring) -> String { s.trimmingCharacters(in: .punctuationCharacters) }
        let originals = fix.original.split(separator: " ").map(bare), finals = fix.replacement.split(separator: " ").map(bare)
        let teluguWeight = other == nil ? 1 : (active == .telugu ? sentenceLanguageWeight(contextBefore: contextBefore)
            : 1 - sentenceLanguageWeight(contextBefore: contextBefore))
        /// Telugu's list has it, and the other language's doesn't or has it as a rarer word.
        func isTelugu(_ word: String) -> Bool {
            guard word.count > 1, telugu.isKnownWord(word) else { return false }
            guard let theirs = other?.unigramLogProb(of: word) else { return true }
            return (telugu.unigramLogProb(of: word) ?? -99) > theirs
        }
        guard originals.count == finals.count else {
            // Only a space put in ("repuvastanu" → "repu vastanu"), but not before an ending ("office ki").
            let addsSpace = finals.count > originals.count && originals.joined().lowercased() == finals.joined().lowercased()
                && !zip(finals, finals.dropFirst()).contains { a, b in originals.contains(a + b) && TeluguSpelling.cutsEnding(a + " " + b) }
            return !originals.contains { word in
                !finals.contains(word) && (isTelugu(word)
                    || !addsSpace && other?.modelContains(word) != true && looksTelugu(word, telugu, other))
            }
        }
        var before = String(contextBefore.dropLast(fix.deleteCount))
        for (typed, fixed) in zip(originals, finals) {
            defer { before += fixed + " " }
            if typed.lowercased() == fixed.lowercased() { continue } // unchanged, or a capital
            if isTelugu(typed) { return false }
            if other?.modelContains(typed) != true, telugu.knowsStem(of: typed) || other?.knowsStem(of: typed) == true,
               other.map({ isSlipDespiteEnding(typed, of: fixed, $0, teluguWeight: teluguWeight) }) != true { return false }
            if TeluguSpelling.mayBeSpelling(typed, of: fixed, letters: telugu.profile.letters), other?.modelContains(fixed) != true { return false }
            if protects(telugu, typed, languageWeight: teluguWeight), lead === telugu { return false }
            if let other, lead === telugu, protects(other, typed, languageWeight: 1 - teluguWeight) { return false }
            guard !lead.hasOwnReplacement(for: typed), !(teluguWeight < 0.5 && lead.hasWrittenRule(for: typed)),
                  !(other?.modelContains(typed) == true), let cost = telugu.profile.literalCost(of: typed.lowercased()) else { continue }
            guard let score = lead.readingScore(typed: typed, candidate: fixed, contextBefore: before + typed) else { return false }
            let prior = lead === telugu ? 0 : BilingualMerge.prior(activeWeight: 1 - teluguWeight)
            guard score - prior + TextPredictionEngine.correctionMargin < cost else { return false }
        }
        return true
    }

    /// How many readings of a swipe to ask for: several may be one Telugu word.
    var swipeCandidateLimit: Int { (active == .telugu || partnerLanguage == .telugu) && engine(for: .telugu) != nil ? 8 : 3 }

    /// The swiped word and its alternatives with each word once, the first in the user's own spelling when the swipe also
    /// reads as that.
    func distinctSwipedWords(_ words: [String]) -> [String] {
        guard swipeCandidateLimit > 3, let telugu = engine(for: .telugu) else { return words }
        let other = active == .telugu ? partnerEngine : activeEngine
        let pair = other.map { TeluguPair(telugu: telugu, other: $0, teluguIsActive: active == .telugu) }
        var out: [String] = []
        for word in words where !out.contains(where: { isOneWord($0, word, pair) }) { out.append(word) }
        if let first = out.first, !telugu.isPrivate, let own = telugu.personal.spelling(forSound: TeluguSpelling.offerKey(first)),
           words.contains(own), isOneWord(first, own, pair) { out[0] = own }
        return Array(out.prefix(3))
    }

    /// Whether a joint fix changes a one-letter word into something else.
    static func changesOneLetterWord(_ fix: RetroactiveCorrection) -> Bool {
        let o = fix.original.split(separator: " "), f = fix.replacement.split(separator: " ")
        guard o.count == f.count else { return o.contains { $0.count == 1 } }
        return zip(o, f).contains { $0.count == 1 && $0 != $1 }
    }

    // MARK: Swipe

    /// The person's own words, for swiping in every language. The learned ones are current after `swipeDecoders`.
    let swipeWords = SwipeVocabulary()

    /// A swiped word went in: one that no typed language's dictionary has is kept as it is by what is typed next.
    func noteSwipedWord(_ word: String) {
        guard !listeners.contains(where: { $0.modelContains(word) }) else { return }
        for e in listeners { e.noteSwipedName(word) }
    }

    /// The swipe decoders for the languages being typed, with each one's weight (bilingual: the sentence's).
    func swipeDecoders(contextBefore: String?) -> [(decoder: SwipeDecoder, weight: Double)] {
        swipeWords.setLearned(engines.sorted { $0.key.rawValue < $1.key.rawValue }.map(\.value.learnedWordSet))
        if active == .english && !isBilingual { return SwipeDecoder.shared.map { [($0, 1)] } ?? [] }
        func decoder(_ lang: KeyboardLanguage) -> SwipeDecoder? {
            if lang == .english { return SwipeDecoder.shared }
            return (loadsInBackground(lang) ? telugu : TypingLanguageResources.load(lang))?.swipeDecoder
        }
        guard isBilingual, let other = partnerLanguage else {
            // Until Telugu is in, English's words are better than none.
            let heard = active == .telugu && isWaitingForTelugu && settings.enabled.contains(.english) ? .english : active
            return decoder(heard).map { [($0, 1)] } ?? []
        }
        let w = sentenceLanguageWeight(contextBefore: contextBefore)
        return [decoder(active).map { ($0, w) }, decoder(other).map { ($0, 1 - w) }].compactMap { $0 }
    }
}

// MARK: - Bilingual merge

/// How the bilingual bar is put together from each language's own suggestions (pure, for tests).
enum BilingualMerge {
    /// Nats one language's reading must beat the other's by to win a non-word (channel units, 1 ≈ 8.3 nats).
    nonisolated(unsafe) static var languagePriorUnits = 0.12

    /// What the sentence so far is worth to a reading in the primary language, whose weight is `w`.
    static func prior(activeWeight w: Double) -> Double { languagePriorUnits * log(max(1e-6, w) / max(1e-6, 1 - w)) }

    /// `literalCost`: the cost of leaving a non-word as typed, on the scale the corrections are compared on; nil: each
    /// language already decided that (every pair without Telugu).
    static func merge(word: String, primary: [TextSuggestion], partner: [TextSuggestion], primaryWeight w: Double,
                      primaryKnows: Bool, partnerKnows: Bool, literalCost: Double? = nil,
                      score: (String, Bool) -> Double?) -> [TextSuggestion] {
        let primaryLeads = w >= 0.5
        let lead = primaryLeads ? primary : partner
        let follow = primaryLeads ? partner : primary
        // Between words: predictions interleaved, the sentence's language in the middle (Apple's best slot) and
        // left, the other's right. A revert chip stays where its engine put it.
        guard !word.isEmpty else {
            if let revert = primary.first(where: { $0.kind == .revert }) ?? partner.first(where: { $0.kind == .revert }) {
                var out = [revert]
                for s in interleave(lead.filter { $0.kind != .revert }, follow.filter { $0.kind != .revert })
                where !out.contains(where: { $0.text.lowercased() == s.text.lowercased() }) && out.count < 3 {
                    out.append(s)
                }
                return out
            }
            // Engine order is [2nd, best, 3rd]: unpack into rank order, interleave, and repack.
            func ranked(_ s: [TextSuggestion]) -> [TextSuggestion] {
                s.count >= 2 ? [s[1], s[0]] + s.dropFirst(2) : s
            }
            var ordered: [TextSuggestion] = []
            for s in interleave(ranked(lead), ranked(follow)) where !ordered.contains(where: { $0.text.lowercased() == s.text.lowercased() }) {
                ordered.append(s)
            }
            let top = Array(ordered.prefix(3))
            return top.count >= 2 ? [top[1], top[0]] + top.dropFirst(2) : top
        }
        let literal = TextSuggestion(text: word, kind: .literal)
        // Pool the predictions (no autocorrect) from both, the leading language's first.
        func predictions(_ s: [TextSuggestion]) -> [TextSuggestion] {
            s.filter { $0.kind == .prediction || $0.kind == .autocorrect }
                .map { TextSuggestion(text: $0.text, kind: .prediction) }
        }
        var pool: [TextSuggestion] = []
        for s in interleave(predictions(lead), predictions(follow))
        where s.text != word && !pool.contains(where: { $0.text == s.text }) {
            pool.append(s)
        }
        // A word either language knows: kept. Its own language's accent restoration (or noun capital) still applies.
        if primaryKnows || partnerKnows {
            let owner: [TextSuggestion]? = primaryKnows && !partnerKnows ? primary
                : partnerKnows && !primaryKnows ? partner : nil
            var out = [literal]
            if let owner, let auto = owner.first(where: { $0.kind == .autocorrect }),
               FoldedText.fold(word: auto.text).lowercased() == FoldedText.fold(word: word).lowercased() {
                out.append(auto)
            }
            for s in pool where out.count < 3 && !out.contains(where: { $0.text == s.text }) { out.append(s) }
            return out
        }
        // A non-word: each language's correction, scored in its own model, the sentence's language favoured.
        let pa = primary.first(where: { $0.kind == .autocorrect })
        let pb = partner.first(where: { $0.kind == .autocorrect })
        var best: TextSuggestion?
        var isPrimarys = true
        switch (pa, pb) {
        case let (x?, nil): best = x
        case let (nil, y?): (best, isPrimarys) = (y, false)
        case let (x?, y?):
            let sx = (score(x.text, true) ?? .infinity) - prior(activeWeight: w)
            let sy = score(y.text, false) ?? .infinity
            isPrimarys = sx <= sy
            best = isPrimarys ? x : y
        default: best = nil
        }
        if let literalCost, let chosen = best {
            let cost = (score(chosen.text, isPrimarys) ?? .infinity) - (isPrimarys ? prior(activeWeight: w) : 0)
            if cost + TextPredictionEngine.correctionMargin >= literalCost { best = nil }
        }
        var out = [literal]
        if let best { out.append(TextSuggestion(text: best.text, kind: .autocorrect)) }
        for s in pool where out.count < 3 && !out.contains(where: { $0.text == s.text }) { out.append(s) }
        return out
    }

    static func interleave(_ a: [TextSuggestion], _ b: [TextSuggestion]) -> [TextSuggestion] {
        var out: [TextSuggestion] = []
        let n = max(a.count, b.count)
        for i in 0..<n {
            if i < a.count { out.append(a[i]) }
            if i < b.count { out.append(b[i]) }
        }
        return out
    }
}
