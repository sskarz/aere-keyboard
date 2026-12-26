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
            guard bucketWords[b] <= bucketWords[b + 1], bucketLetters[b] <= bucketLetters[b + 1] else { return nil }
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
        for part in [[magic, version, UInt32(entries.count), UInt32(spelled.count)], bucketWords, bucketLetters, spelled, offsets] {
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
/// The words are set on the main thread. The tables are built and used on `SwipeDecoder.queue`, once per change.
final class SwipeVocabulary: @unchecked Sendable {
    private struct Sources: Equatable {
        /// As the person writes them.
        var lexicon: [String] = []
        var added: [String] = []
        /// Lower case: how they were typed isn't kept.
        var learned: [Set<String>] = []
    }
    private let lock = NSLock()
    private var sources = Sources()
    private var revision = 0

    private struct Built {
        var revision: Int
        var models: [ObjectIdentifier]
        var extras: [SwipeExtraWords]
    }
    /// `SwipeDecoder.queue` only.
    private var built: Built?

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

    /// Each decoder's extra words, in the same order. The person's own words go to the first decoder alone, so typing in two
    /// languages doesn't count them twice, and one that either language's dictionary has is left to it.
    func extras(for decoders: [SwipeDecoder]) -> [SwipeExtraWords] {
        dispatchPrecondition(condition: .onQueue(SwipeDecoder.queue))
        let (sources, revision) = lock.withLock { (self.sources, self.revision) }
        let models = decoders.map { ObjectIdentifier($0.model) }
        if let built, built.revision == revision, built.models == models { return built.extras }
        let extras = Self.build(sources.lexicon + sources.added, learned: sources.learned, models: decoders.map(\.model),
                                names: decoders.contains { !$0.model.keysAreUnicode } ? SwipeWordTable.names : nil)
        built = Built(revision: revision, models: models, extras: extras)
        return extras
    }

    /// Slide to Type is off, or memory is short. The next swipe builds them again.
    func unload() {
        dispatchPrecondition(condition: .onQueue(SwipeDecoder.queue))
        built = nil
    }

    /// - Parameters:
    ///   - phrases: names and words as the person writes them, one or more words each.
    ///   - names: the bundled names; they go to the English dictionary's decoder and give learned words their capitals.
    static func build(_ phrases: [String], learned: [Set<String>], models: [LanguageModel], names: SwipeWordTable?) -> [SwipeExtraWords] {
        var extras = models.map { SwipeExtraWords(names: $0.keysAreUnicode ? nil : names) }
        guard !extras.isEmpty else { return [] }
        var seen = Set<String>()
        var own: [(written: String, rarity: Float)] = []
        func add(_ word: String, isWritten: Bool) {
            guard let letters = SwipeWordTable.letters(of: word), seen.insert(word.lowercased()).inserted else { return }
            var isInADictionary = false
            for (i, model) in models.enumerated() {
                let id: LanguageModel.WordID
                if let same = model.wordID(word) {
                    id = same
                } else if let plain = model.wordID(FoldedText.fold(word: word)), model.hasCasedDisplayForm(id: plain) {
                    id = plain // "Zoë" is the dictionary's "Zoe"; "Thé" isn't its "the"
                } else { continue }
                if model.isOffensive(id: id) { continue } // the dictionary never offers it, but it is this person's word
                isInADictionary = true
                // "Will" is mostly the word: only what the dictionary itself writes with a capital counts as a name.
                if isWritten, model.hasCasedDisplayForm(id: id) {
                    extras[i].known[id] = isNameCase(word) ? word : model.displayForm(of: id)
                }
            }
            if !isInADictionary { own.append((isWritten ? word : names?.written(letters: letters) ?? word, 0)) }
        }
        for phrase in phrases {
            for word in words(in: phrase) { add(word, isWritten: true) }
        }
        for word in learned.flatMap({ $0 }) { add(word, isWritten: false) }
        extras[0].own = SwipeWordTable.build(own)
        return extras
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
