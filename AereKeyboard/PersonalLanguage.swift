import Foundation
import UIKit

/// What Aere learns from how this user types (after Hex's "Learn how I type" and Gboard's personal LM):
///
/// - **Rejections:** a correction the user turns down (revert / tapping the literal) is ignored for the session
///   the first time, and only learned as a real word the SECOND time, so one accidental tap doesn't make a typo
///   permanent.
/// - **Personal fixes:** a non-word the user fixes the same way twice (picking the same suggestion) becomes a fix
///   applied on space ("teh" -> "the" style, but personal: "aer" -> "Aere").
/// - **Spellings** (Telugu in English letters): of the spellings of one word, the one this user types is offered.
/// - **Word pairs:** word pairs the user commits are counted; pairs seen at least twice are boosted in next-word
///   predictions ("see" -> "you", "on my" -> "way").
///
/// On device only (App Group), capped in size, never fed from privacy-mode fields.
final class PersonalLanguage {
    static let shared = PersonalLanguage(defaults: AppGroupConfig.defaults)

    static let rejectionsToLearn = 2
    static let fixesToApply = 2
    static let pairsToSuggest = 2
    static let maxPairs = 4000
    static let maxFixes = 500

    private struct State: Codable {
        var rejections: [String: Int] = [:]
        var fixCounts: [String: Int] = [:]   // "typed>fixed"
        var fixes: [String: String] = [:]    // typed -> fixed, once confirmed
        var pairs: [String: Int] = [:]       // "prev next"
        /// Sound -> spelling -> times typed (`noteSpelling`). Optional: models saved before it have none.
        var spellings: [String: [String: Int]]?
    }

    private let defaults: UserDefaults?
    private static let englishStorageKey = "personal.language.v1"
    /// English's store is the original key; each other typing language learns in its own (`forLanguage`).
    private let storageKey: String

    /// What the user teaches while typing `language`: fixes and word pairs stay with their language (Hex's "Learn each
    /// language separately"). English is `shared`.
    ///
    /// One store per language for the whole extension process, like `shared`: iOS makes a new keyboard controller
    /// for almost every presentation, and decoding a full model (~60 KB of JSON) on each one took about 1.7 ms of the
    /// appearance's main thread.
    static func forLanguage(_ code: String) -> PersonalLanguage {
        languageStoresLock.lock()
        defer { languageStoresLock.unlock() }
        if let store = languageStores[code] { return store }
        let store = PersonalLanguage(defaults: AppGroupConfig.defaults, storageKey: "personal.language.v1.\(code)")
        languageStores[code] = store
        return store
    }

    /// Lets go of the stores of languages no longer enabled (each saved first).
    static func keepLanguageStores(_ codes: Set<String>) {
        languageStoresLock.lock()
        defer { languageStoresLock.unlock() }
        for (code, store) in languageStores where !codes.contains(code) { store.save() }
        languageStores = languageStores.filter { codes.contains($0.key) }
    }

    private static let languageStoresLock = NSLock()
    nonisolated(unsafe) private static var languageStores: [String: PersonalLanguage] = [:]
    /// `AppGroupConfig.learnedWordsResetCount` as this process last saw it (nil: not looked yet).
    nonisolated(unsafe) private static var seenResetCount: Int?

    /// The app's "Reset learned words" while this keyboard process was running: every store this process holds
    /// (`shared` and the other languages') and the touch model forget what they learned in memory, so the next save can't
    /// write it back.
    /// Called on each keyboard appearance; one integer read when nothing changed. The first call only notes the count
    /// (stores loaded after a reset load the cleared defaults).
    static func forgetIfResetInTheApp(resetCount: Int = AppGroupConfig.learnedWordsResetCount) {
        languageStoresLock.lock()
        defer { languageStoresLock.unlock() }
        defer { seenResetCount = resetCount }
        unlearnResetWords()
        guard let seen = seenResetCount, seen != resetCount else { return }
        shared.forgetInMemory()
        TouchModelStore.shared.forgetInMemory()
        for store in languageStores.values { store.forgetInMemory() }
    }

    /// Reads a language's store ahead of time, off the main thread (which never waits for the reading).
    /// Whoever holds what this returns keeps the store in (`releaseLanguageStore`).
    static func preload(_ code: String) -> PersonalLanguage {
        languageStoresLock.lock()
        let loaded = languageStores[code]
        languageStoresLock.unlock()
        if let loaded { return loaded }
        let store = PersonalLanguage(defaults: AppGroupConfig.defaults, storageKey: "personal.language.v1.\(code)")
        languageStoresLock.lock()
        defer { languageStoresLock.unlock() }
        if let other = languageStores[code] { return other }
        languageStores[code] = store
        return store
    }

    /// Tests: whether a language's store is in memory.
    static func holdsLanguageStore(_ code: String) -> Bool {
        languageStoresLock.lock()
        defer { languageStoresLock.unlock() }
        return languageStores[code] != nil
    }

    /// Lets go of one language's store, saved first, unless another keyboard of this process still uses it.
    static func releaseLanguageStore(_ code: String) {
        languageStoresLock.lock()
        defer { languageStoresLock.unlock() }
        guard var store = languageStores.removeValue(forKey: code) else { return }
        if isKnownUniquelyReferenced(&store) { store.save() } else { languageStores[code] = store }
    }

    private static let unlearnQueue = DispatchQueue(label: "com.sanskarthapa.aere.personal.unlearn", qos: .utility)

    /// Takes the words of a reset out of iOS's spell checker too, off the main thread (each is a call to another process).
    /// The list goes last: a keyboard that iOS ends halfway starts over.
    private static func unlearnResetWords() {
        guard !AppGroupConfig.wordsToUnlearn.isEmpty else { return }
        unlearnQueue.async { // not `saveQueue`: the main thread waits for that one
            let words = AppGroupConfig.wordsToUnlearn
            for word in words { // kept in lower case, taught as they were typed
                for spelling in [word, word.capitalized, word.uppercased()] { UITextChecker.unlearnWord(spelling) }
            }
            AppGroupConfig.wordsToUnlearn.removeAll(where: Set(words).contains)
        }
    }

    private var state = State()
    private var unsaved = 0
    /// The suggestible `state.pairs` (seen at least `pairsToSuggest` times) indexed by the previous word
    /// (prev -> next -> count), so `frequentNext` doesn't scan all 4,000 pairs on every space. Derived, not
    /// stored; built on first use (not at launch).
    private var nextByPrev: [String: [String: Int]]?
    /// Periodic saves encode (~70 KB of JSON when full) off the main thread, in order.
    private static let saveQueue = DispatchQueue(label: "com.sanskarthapa.aere.personal.save", qos: .utility)

    init(defaults: UserDefaults?, storageKey: String = PersonalLanguage.englishStorageKey) {
        self.defaults = defaults
        self.storageKey = storageKey
        if defaults != nil { Self.saveQueue.sync {} } // a pending background save lands first
        if let data = defaults?.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(State.self, from: data) {
            state = decoded
        }
    }

    private func pairIndex() -> [String: [String: Int]] {
        if let nextByPrev { return nextByPrev }
        var index: [String: [String: Int]] = [:]
        for (key, count) in state.pairs where count >= Self.pairsToSuggest {
            guard let space = key.utf8.firstIndex(of: 0x20) else { continue }
            index[String(key[..<space]), default: [:]][String(key[key.utf8.index(after: space)...])] = count
        }
        nextByPrev = index
        return index
    }

    // MARK: Rejections

    /// Records that the user kept `word` over a correction. Returns true once it should be learned permanently.
    func noteRejection(of word: String) -> Bool {
        let lower = word.lowercased()
        let count = (state.rejections[lower] ?? 0) + 1
        state.rejections[lower] = count
        if state.rejections.count > 2000 { state.rejections.removeAll() }
        dirty()
        return count >= Self.rejectionsToLearn
    }

    func rejectionCount(of word: String) -> Int { state.rejections[word.lowercased()] ?? 0 }

    // MARK: Personal fixes

    /// The user replaced the non-word `typed` with `fixed` (by picking a suggestion).
    func noteFix(typed: String, fixed: String) {
        let t = typed.lowercased(), f = fixed.lowercased()
        guard t != f, t.count >= 2, !t.contains(" ") else { return }
        let key = "\(t)>\(f)"
        let count = (state.fixCounts[key] ?? 0) + 1
        state.fixCounts[key] = count
        if count >= Self.fixesToApply, state.fixes.count < Self.maxFixes { state.fixes[t] = fixed }
        if state.fixCounts.count > 4000 { state.fixCounts.removeAll() }
        dirty()
    }

    /// A confirmed personal fix for `typed`, if any.
    func fix(for typed: String) -> String? { state.fixes[typed.lowercased()] }

    /// Forget a personal fix (the user reverted it).
    func removeFix(for typed: String) {
        if state.fixes.removeValue(forKey: typed.lowercased()) != nil { dirty() }
    }

    // MARK: Spellings (Telugu in English letters)

    static let spellingsToPrefer = 2
    static let maxSpellings = 1500
    static let maxSpellingsPerSound = 4

    /// The user typed `word`, one of the spellings of the word that sounds like `sound` (`TeluguSpelling.offerKey`).
    func noteSpelling(_ word: String, sound: String) {
        var all = state.spellings ?? [:]
        let word = word.lowercased()
        all[sound, default: [:]][word, default: 0] += 1
        if let known = all[sound], known.count > Self.maxSpellingsPerSound,
           let least = known.filter({ $0.key != word }).min(by: { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }) {
            all[sound]?[least.key] = nil
        }
        if all.count > Self.maxSpellings {
            // Keep the most used half.
            let uses = all.mapValues { $0.values.reduce(0, +) }
            let keep = Set(uses.sorted { $0.value > $1.value }.prefix(Self.maxSpellings / 2).map(\.key)).union([sound])
            all = all.filter { keep.contains($0.key) }
        }
        state.spellings = all
        dirty()
    }

    /// How the user spells the word that sounds like `sound`, once typed that way twice.
    func spelling(forSound sound: String) -> String? {
        guard let best = state.spellings?[sound]?.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }),
              best.value >= Self.spellingsToPrefer else { return nil }
        return best.key
    }

    // MARK: Word pairs

    func notePair(_ prev: String, _ next: String) {
        let p = prev.lowercased(), n = next.lowercased()
        guard p.allSatisfy({ $0.isLetter || $0 == "'" }), n.allSatisfy({ $0.isLetter || $0 == "'" }),
              !p.isEmpty, !n.isEmpty else { return }
        let key = "\(p) \(n)"
        let count = (state.pairs[key] ?? 0) + 1
        state.pairs[key] = count
        if count >= Self.pairsToSuggest { nextByPrev?[p, default: [:]][n] = count }
        if state.pairs.count > Self.maxPairs {
            // Keep the most used half.
            let keep = state.pairs.sorted { $0.value > $1.value }.prefix(Self.maxPairs / 2)
            state.pairs = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
            nextByPrev = nil
        }
        dirty()
    }

    /// Counts of the words the user typed after `prev` (only pairs seen at least twice).
    func nextCounts(after prev: String) -> [String: Int] { pairIndex()[prev.lowercased()] ?? [:] }

    /// Words the user often types after `prev`, most used first (only pairs seen at least twice).
    func frequentNext(after prev: String, limit: Int = 3) -> [String] {
        guard let nexts = pairIndex()[prev.lowercased()] else { return [] }
        return nexts
            .filter { $0.value >= Self.pairsToSuggest }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit)
            .map(\.key)
    }

    // MARK: Storage

    private func dirty() {
        unsaved += 1
        if unsaved >= 20 { save(synchronously: false) }
    }

    /// Persists the model. While typing (every 20 changes) the JSON is encoded on a background queue; on hide
    /// (`synchronously`, the default) it is written before returning, since the process may be suspended next.
    func save(synchronously: Bool = true) {
        guard unsaved > 0, let defaults else { return }
        unsaved = 0
        let snapshot = state
        let key = storageKey
        let write = {
            if let data = try? JSONEncoder().encode(snapshot) { defaults.set(data, forKey: key) }
        }
        if synchronously { Self.saveQueue.sync(execute: write) } else { Self.saveQueue.async(execute: write) }
    }

    /// Drops what was learned without touching the saved copy (the app already cleared it).
    func forgetInMemory() {
        state = State()
        nextByPrev = nil
        unsaved = 0
    }

    func reset() {
        state = State()
        nextByPrev = nil
        unsaved = 0
        let key = storageKey
        if let defaults { Self.saveQueue.sync { defaults.removeObject(forKey: key) } }
    }
}
