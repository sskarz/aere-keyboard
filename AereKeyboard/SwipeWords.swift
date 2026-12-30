import Foundation

/// Words a swipe can type beside the dictionary's own: names, mostly. The dictionary (`en_US.kbdict`) can't grow, because the
/// neural model's vocabulary maps to it, so they sit in a small table of their own with the same (first letter, last letter)
/// index, and `SwipeDecoder` searches both the same way.
///
/// The bundled list of common names (`names.kbnames`, `tools/build_swipe_names.py`) is such a table, mapped from the file. The
/// person's own words are one too, built in memory (`SwipeVocabulary`) and never written anywhere.
///
/// Little-endian, after a header of four UInt32 (magic, version, words, spellings):
/// - per bucket (26 × 26, one more at the end) the index of its first word, then of its first letter: UInt32
/// - the words with a spelling of their own, ascending, and where each spelling starts (one more at the end): UInt32
/// - per word its number of letters, then its rarity: UInt8
/// - the letters of every word (a-z, no accents, apostrophes or hyphens), then the spellings (UTF-8)
///
/// A word without a spelling of its own is its letters with the first one a capital.
final class SwipeWordTable: @unchecked Sendable {
    static let magic: UInt32 = 0x4E53_4541 // "AESN"
    static let version: UInt32 = 1
    static let buckets = 26 * 26
    /// Nats per step of a stored rarity.
    static let rarityStep: Float = 0.05
    static let letterRange = 2...30

    let count: Int
    /// Bytes of the table, in the file or in memory.
    var byteCount: Int { storage.length }

    private let storage: NSData
    private let bucketWords: UnsafePointer<UInt32>
    private let bucketLetters: UnsafePointer<UInt32>
    private let spelledCount: Int
    private let spelled: UnsafePointer<UInt32>
    private let spellingOffsets: UnsafePointer<UInt32>
    private let lengths: UnsafePointer<UInt8>
    private let rarities: UnsafePointer<UInt8>
    private let letters: UnsafePointer<UInt8>
    private let spellings: UnsafePointer<UInt8>

    /// Nil for anything but a whole, consistent table.
    init?(_ data: NSData) {
        let size = data.length
        guard size >= 16, UInt(bitPattern: data.bytes) % 4 == 0 else { return nil }
        let words = data.bytes.assumingMemoryBound(to: UInt32.self)
        guard UInt32(littleEndian: words[0]) == Self.magic, UInt32(littleEndian: words[1]) == Self.version else { return nil }
        let n = Int(words[2]), m = Int(words[3])
        guard n <= 1_000_000, m <= n else { return nil }
        let integers = 4 + 2 * (Self.buckets + 1) + m + m + 1
        guard size >= integers * 4 + 2 * n else { return nil }
        bucketWords = words + 4
        bucketLetters = bucketWords + Self.buckets + 1
        spelled = bucketLetters + Self.buckets + 1
        spellingOffsets = spelled + m
        lengths = data.bytes.assumingMemoryBound(to: UInt8.self) + integers * 4
        rarities = lengths + n
        letters = rarities + n
        let letterCount = Int(bucketLetters[Self.buckets])
        spellings = letters + letterCount
        guard Int(bucketWords[Self.buckets]) == n, bucketWords[0] == 0, bucketLetters[0] == 0, spellingOffsets[0] == 0,
              size == integers * 4 + 2 * n + letterCount + Int(spellingOffsets[m]) else { return nil }
        for b in 0..<Self.buckets {
            // Before the lengths up to there are read: a later bucket can still be out of order.
            guard bucketWords[b] <= bucketWords[b + 1], bucketWords[b + 1] <= n, bucketLetters[b] <= bucketLetters[b + 1] else { return nil }
            var total = 0
            for i in Int(bucketWords[b])..<Int(bucketWords[b + 1]) { total += Int(lengths[i]) }
            guard total == Int(bucketLetters[b + 1] - bucketLetters[b]) else { return nil }
        }
        for i in 0..<letterCount where letters[i] < 97 || letters[i] > 122 { return nil }
        for i in 0..<m {
            guard spelled[i] < n, i == 0 || spelled[i - 1] < spelled[i], spellingOffsets[i] <= spellingOffsets[i + 1] else { return nil }
        }
        count = n
        spelledCount = m
        storage = data
    }

    convenience init?(url: URL) {
        guard let data = try? NSData(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data)
    }

    /// The common names that come with the keyboard, for English; nil when they aren't bundled. First asked for by a swipe.
    static let names: SwipeWordTable? = [Bundle(for: SwipeWordTable.self), Bundle.main].lazy
        .compactMap { $0.url(forResource: "names", withExtension: "kbnames") }.compactMap { SwipeWordTable(url: $0) }.first

    // MARK: Reading

    /// Every word with these first and last letters (0...25), with its letters.
    @inline(__always)
    func forEach(first: Int, last: Int, _ body: (_ index: Int, _ letters: UnsafePointer<UInt8>, _ count: Int) -> Void) {
        let bucket = first * 26 + last
        var at = letters + Int(bucketLetters[bucket])
        var i = Int(bucketWords[bucket])
        let end = Int(bucketWords[bucket + 1])
        while i < end {
            let n = Int(lengths[i])
            body(i, at, n)
            at += n
            i += 1
        }
    }

    /// Nats this word is rarer than the table's commonest.
    func rarity(_ index: Int) -> Float { Float(rarities[index]) * Self.rarityStep }

    /// The word as it is typed ("McKenna", "José").
    func written(_ index: Int) -> String {
        var lo = 0, hi = spelledCount
        while lo < hi {
            let mid = (lo + hi) / 2
            if Int(spelled[mid]) < index { lo = mid + 1 } else { hi = mid }
        }
        if lo < spelledCount, Int(spelled[lo]) == index {
            let from = Int(spellingOffsets[lo]), to = Int(spellingOffsets[lo + 1])
            return String(decoding: UnsafeBufferPointer(start: spellings + from, count: to - from), as: UTF8.self)
        }
        // The bucket it is in, then its letters.
        lo = 0; hi = Self.buckets
        while lo < hi {
            let mid = (lo + hi) / 2
            if Int(bucketWords[mid + 1]) <= index { lo = mid + 1 } else { hi = mid }
        }
        var at = Int(bucketLetters[lo])
        for i in Int(bucketWords[lo])..<index { at += Int(lengths[i]) }
        return Self.capitalised(Array(UnsafeBufferPointer(start: letters + at, count: Int(lengths[index]))))
    }

    /// How the table writes the word with these letters, its commonest spelling first.
    func written(letters key: [UInt8]) -> String? {
        guard let first = key.first, let last = key.last, key.allSatisfy({ (97...122).contains($0) }) else { return nil }
        var best: Int?
        forEach(first: Int(first) - 97, last: Int(last) - 97) { i, letters, n in
            guard n == key.count, best.map({ rarities[i] < rarities[$0] }) ?? true else { return }
            for j in 0..<n where letters[j] != key[j] { return }
            best = i
        }
        return best.map(written)
    }

    private static func capitalised(_ letters: [UInt8]) -> String {
        var bytes = letters
        if let first = bytes.first { bytes[0] = first - 32 }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Building

    /// The letters a finger swipes for `word`: a-z, accents folded as the dictionaries' are, apostrophes and hyphens left out.
    /// Nil for anything that isn't one word of letters.
    static func letters(of word: String) -> [UInt8]? {
        let plain = word.precomposedStringWithCanonicalMapping.filter { $0 != "'" && $0 != "’" && $0 != "-" }
        guard let key = FoldedText.decoderKey(plain), letterRange.contains(key.count), !key.contains(0x27) else { return nil }
        return key
    }

    /// A table of `words`; those a swipe can't spell are left out. Nil when none is left.
    static func build(_ words: [(written: String, rarity: Float)]) -> SwipeWordTable? {
        var entries: [(bucket: Int, key: [UInt8], written: String, rarity: UInt8)] = []
        entries.reserveCapacity(words.count)
        for word in words {
            guard let key = letters(of: word.written) else { continue }
            let rarity = UInt8(max(0, min(255, (word.rarity / rarityStep).rounded())))
            entries.append((Int(key[0] - 97) * 26 + Int(key[key.count - 1] - 97), key, word.written, rarity))
        }
        guard !entries.isEmpty else { return nil }
        // Same order for the same words, whatever order they came in.
        entries.sort {
            if $0.bucket != $1.bucket { return $0.bucket < $1.bucket }
            if $0.key.count != $1.key.count { return $0.key.count < $1.key.count }
            return $0.key == $1.key ? $0.written < $1.written : $0.key.lexicographicallyPrecedes($1.key)
        }
        var bucketWords = [UInt32](repeating: 0, count: buckets + 1), bucketLetters = bucketWords
        var spelled: [UInt32] = [], offsets: [UInt32] = [0]
        var letters: [UInt8] = [], spellings: [UInt8] = []
        for (i, entry) in entries.enumerated() {
            bucketWords[entry.bucket + 1] += 1
            bucketLetters[entry.bucket + 1] += UInt32(entry.key.count)
            letters += entry.key
            if capitalised(entry.key) != entry.written {
                spelled.append(UInt32(i))
                spellings += Array(entry.written.utf8)
                offsets.append(UInt32(spellings.count))
            }
        }
        for b in 0..<buckets {
            bucketWords[b + 1] += bucketWords[b]
            bucketLetters[b + 1] += bucketLetters[b]
        }
        let data = NSMutableData()
        for part in [[magic, version, UInt32(entries.count), UInt32(spelled.count)], bucketWords, bucketLetters, spelled, offsets] where !part.isEmpty {
            part.withUnsafeBytes { data.append($0.baseAddress!, length: $0.count) }
        }
        for part in [entries.map { UInt8($0.key.count) }, entries.map(\.rarity), letters, spellings] where !part.isEmpty {
            data.append(part, length: part.count)
        }
        return SwipeWordTable(data)
    }
}

/// What `SwipeDecoder.decode` may type beside its own dictionary's words.
struct SwipeExtraWords {
    /// The person's own words that no dictionary in use has.
    var own: SwipeWordTable?
    /// The bundled common names (English).
    var names: SwipeWordTable?
    /// The person's own names that this decoder's dictionary has, as the person writes them ("McKenna" for its "Mckenna").
    var known: [LanguageModel.WordID: String] = [:]

    var isEmpty: Bool { own == nil && names == nil && known.isEmpty }
}

/// The person's own words, for swiping: names from their contacts and words they added to iOS (the supplementary lexicon every
/// keyboard gets, without any permission), My Words, and words they taught the keyboard. Kept in memory only: never stored, never
/// logged.
///
/// The words are set on the main thread. The table is built on a queue of its own, ahead of the first swipe and after each change:
/// thousands of contacts can take longer than a key may wait for a swipe.
final class SwipeVocabulary: @unchecked Sendable {
    private struct Sources: Equatable {
        /// As the person writes them, or as they stand in the contacts.
        var added: [String] = []
        var lexicon: [String] = []
        /// Lower case: how they were typed isn't kept.
        var learned: [Set<String>] = []
    }
    /// The tables of some dictionaries, in whatever order they are asked for: `own` goes to the first decoder.
    private struct Built {
        var revision: Int
        var models: [LanguageModel]
        var own: SwipeWordTable?
        var extras: [SwipeExtraWords]
    }
    private struct Building {
        var id: Int
        var revision: Int
        var models: [LanguageModel]
        var work: DispatchWorkItem
    }

    static let buildQueue = DispatchQueue(label: "keyboard.swipe-words", qos: .userInitiated)
    /// The longest a swipe waits for a table being built. It then goes without the newest words: a key waits for the swipe itself
    /// no longer than `KeyboardViewModel.swipeWaitSeconds`.
    static let waitSeconds: TimeInterval = 0.1

    private let lock = NSLock()
    // All of these under `lock`.
    private var sources = Sources()
    private var revision = 0
    private var built: Built?
    private var building: Building?
    private var lastBuildID = 0

    private func change(_ edit: (inout Sources) -> Void) {
        lock.withLock {
            var new = sources
            edit(&new)
            guard new != sources else { return }
            sources = new
            revision += 1
        }
    }

    /// The supplementary lexicon. An entry that expands to something else is a Text Replacement: a shortcut, not a word to swipe.
    func setLexicon(_ entries: [(input: String, text: String)]) {
        let words = entries.filter { $0.input.lowercased() == $0.text.lowercased() }.map(\.text)
        change { $0.lexicon = words }
    }
    /// My Words and learned dictation fixes, as written.
    func setAdded(_ words: [String]) { change { $0.added = words } }
    /// Each typing language's learned words.
    func setLearned(_ words: [Set<String>]) { change { $0.learned = words } }

    private static func same(_ a: [LanguageModel], _ b: [LanguageModel]) -> Bool {
        a.count == b.count && a.allSatisfy { model in b.contains { $0 === model } }
    }

    /// Starts building the tables for these dictionaries, unless they are current or on their way. Returns the work to wait for.
    @discardableResult
    func prepare(for models: [LanguageModel]) -> DispatchWorkItem? {
        guard !models.isEmpty else { return nil }
        return lock.withLock {
            let current = self.revision, words = self.sources
            if let built = self.built, built.revision == current, Self.same(built.models, models) { return nil }
            if let building = self.building, building.revision == current, Self.same(building.models, models) { return building.work }
            self.lastBuildID += 1
            let id = self.lastBuildID
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.lock.withLock({ self.building?.id == id }) else { return } // something newer is on its way
                let (own, extras) = Self.tables(words.lexicon, added: words.added, learned: words.learned, models: models,
                                                names: SwipeWordTable.names)
                self.lock.withLock {
                    guard self.building?.id == id else { return }
                    self.built = Built(revision: current, models: models, own: own, extras: extras)
                    self.building = nil
                }
            }
            self.building = Building(id: id, revision: current, models: models, work: work)
            Self.buildQueue.async(execute: work)
            return work
        }
    }

    /// Each decoder's extra words, in the same order. The person's own words go to the first decoder alone, so typing in two
    /// languages doesn't count them twice, and one that either language's dictionary has is left to it. Until a long table is ready
    /// these are the last one's words, or the bundled names alone.
    func extras(for decoders: [SwipeDecoder]) -> [SwipeExtraWords] {
        dispatchPrecondition(condition: .onQueue(SwipeDecoder.queue))
        let models = decoders.map(\.model)
        if let work = prepare(for: models) { _ = work.wait(timeout: .now() + Self.waitSeconds) }
        guard let built = lock.withLock({ self.built }), Self.same(built.models, models) else {
            return models.map { SwipeExtraWords(names: $0.keysAreUnicode ? nil : SwipeWordTable.names) }
        }
        return models.enumerated().map { i, model in
            var extra = built.extras[built.models.firstIndex(where: { $0 === model })!]
            if i == 0 { extra.own = built.own }
            return extra
        }
    }

    /// Slide to Type is off, or memory is short. The next swipe builds them again.
    func unload() {
        lock.withLock { built = nil; building = nil }
    }

    /// Each dictionary's extra words at once, the person's own with the first (`tables`).
    static func build(_ lexicon: [String], added: [String] = [], learned: [Set<String>], models: [LanguageModel],
                      names: SwipeWordTable?) -> [SwipeExtraWords] {
        let tables = Self.tables(lexicon, added: added, learned: learned, models: models, names: names)
        var extras = tables.extras
        if !extras.isEmpty { extras[0].own = tables.own }
        return extras
    }

    private enum Source { case added, lexicon, learned }

    /// The table of the words no dictionary has, and for each dictionary the names it has, as the person writes them. A word that
    /// comes more than once is written as in My Words, else as in the contacts.
    ///
    /// - Parameters:
    ///   - lexicon: names and words from iOS, one or more words each.
    ///   - added: My Words and learned dictation fixes, as the person wants them written.
    ///   - names: the bundled names; they go to the English dictionary's decoder and give learned words their capitals.
    private static func tables(_ lexicon: [String], added: [String], learned: [Set<String>], models: [LanguageModel],
                               names: SwipeWordTable?) -> (own: SwipeWordTable?, extras: [SwipeExtraWords]) {
        var extras = models.map { SwipeExtraWords(names: $0.keysAreUnicode ? nil : names) }
        var spellings = Set<String>()
        var list: [(word: String, letters: [UInt8], source: Source)] = []
        func collect(_ word: String, _ source: Source) {
            guard let letters = SwipeWordTable.letters(of: word), spellings.insert(lowerKey(word)).inserted else { return }
            list.append((word, letters, source))
        }
        for phrase in added { for word in words(in: phrase) { collect(word, .added) } }
        for phrase in lexicon { for word in words(in: phrase) { collect(word, .lexicon) } }
        for word in learned.flatMap({ $0 }).sorted() { collect(word, .learned) }

        let keys = list.map { variantKey(of: Array(lowerKey($0.word).utf8)) }
        let sameLetters = models.map { casedWords(with: Set(keys.compactMap { $0 }), in: $0) }
        var own: [(written: String, rarity: Float)] = []
        var ownSpellings: [[UInt8]: Int] = [:]
        for (at, entry) in list.enumerated() {
            let word = entry.word
            // "MCKENDROW" and "mckendrow" say nothing about the capitals; My Words are written as the person wants them.
            let isSpelling = entry.source == .added || (entry.source == .lexicon && isNameCase(word))
            var isInADictionary = false
            for (i, model) in models.enumerated() {
                let exact = model.wordID(word)
                if let exact {
                    if model.isOffensive(id: exact) { continue } // the dictionary never offers it, but it is this person's word
                    isInADictionary = true
                    // "Will" is mostly the word: only what the dictionary itself writes with a capital counts as a name.
                    guard model.hasCasedDisplayForm(id: exact) else { continue }
                    if extras[i].known[exact] == nil { extras[i].known[exact] = isSpelling ? word : model.displayForm(of: exact) }
                    if !isSpelling { continue }
                }
                // The same letters otherwise written: "Zoë" is the dictionary's "Zoe", "García" its "Garcia" too. Not one the person
                // has as well.
                var variants = keys[at].flatMap { sameLetters[i][$0] } ?? []
                // "Strauß" is a dictionary's "Strauss".
                if let folded = model.wordID(FoldedText.fold(word: word)), model.hasCasedDisplayForm(id: folded),
                   !model.isOffensive(id: folded), !variants.contains(folded) { variants.append(folded) }
                for id in variants where id != exact && extras[i].known[id] == nil && !spellings.contains(model.key(of: id)) {
                    extras[i].known[id] = isSpelling ? word : model.displayForm(of: id)
                    isInADictionary = true
                }
            }
            guard !isInADictionary else { continue }
            // Of two spellings with the same letters the first one leads.
            let earlier = ownSpellings[entry.letters, default: 0]
            ownSpellings[entry.letters] = earlier + 1
            own.append((isSpelling ? word : names?.written(letters: entry.letters) ?? word, Float(earlier) * SwipeWordTable.rarityStep))
        }
        return (SwipeWordTable.build(own), extras)
    }

    /// As a dictionary keys it.
    private static func lowerKey(_ word: String) -> String {
        word.replacingOccurrences(of: "’", with: "'").lowercased().precomposedStringWithCanonicalMapping
    }

    /// What two spellings of one name share: the letters a finger swipes, and any apostrophe but the one of O'Neil and D'Angelo.
    /// So "I'm" is no spelling of the name Im, nor "William's" one of Williams. Nil when there is anything else in it.
    private static func variantKey<Bytes: Collection>(of word: Bytes) -> [UInt8]? where Bytes.Element == UInt8 {
        var key: [UInt8] = []
        key.reserveCapacity(word.count)
        var lead: UInt8?
        for byte in word {
            if let first = lead {
                guard let letter = FoldedText.trieLetter(lead: first, cont: byte) else { return nil }
                key.append(letter)
                lead = nil
            } else if byte >= 0xC2 {
                lead = byte
            } else if (97...122).contains(byte) {
                key.append(byte)
            } else if byte == 39 {
                if key.count != 1 || key[0] == 105 { key.append(byte) }
            } else if byte != 45 {
                return nil
            }
        }
        return key.isEmpty || lead != nil ? nil : key
    }

    /// The words the dictionary writes with a capital that have one of these keys.
    private static func casedWords(with keys: Set<[UInt8]>, in model: LanguageModel) -> [[UInt8]: [LanguageModel.WordID]] {
        var found: [[UInt8]: [LanguageModel.WordID]] = [:]
        var buckets = Set<[UInt8]>()
        for key in keys { if let last = key.last(where: { $0 != 39 }) { buckets.insert([key[0], last]) } }
        for bucket in buckets {
            model.forEachCandidate(first: Character(UnicodeScalar(bucket[0])), last: Character(UnicodeScalar(bucket[1])),
                                   lengthRange: 1...40) { id, _ in
                guard model.hasCasedDisplayForm(id: id), !model.isOffensive(id: id),
                      let key = model.withKeyBytes(of: id, { variantKey(of: $0) }), keys.contains(key) else { return }
                found[key, default: []].append(id)
            }
        }
        return found
    }

    /// The words of a name: "Anne-Marie O'Brien (work)" is Anne-Marie, Anne, Marie, O'Brien and work. An address or a number has none.
    static func words(in phrase: String) -> [String] {
        var found: [String] = []
        for part in phrase.split(whereSeparator: \.isWhitespace) {
            let word = part.trimmingCharacters(in: CharacterSet.letters.inverted)
            guard !word.isEmpty, word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" || $0 == "-" }) else { continue }
            found.append(word)
            if word.contains("-") { found += word.split(separator: "-").map(String.init).filter { $0.count > 1 } }
        }
        return found
    }

    /// "McKenna" and "José", not "JOHN" or "john".
    private static func isNameCase(_ word: String) -> Bool {
        word.first?.isUppercase == true && word != word.uppercased()
    }
}
