// Builds AereKeyboard/Resources/emoji_meaning.txt, the keyboard's "emoji by meaning" table: for everyday words
// that have no emoji of their own ("congrats", "delicious", "flight"), the emoji whose words are nearest in
// meaning, ranked. The keyboard only looks words up in it (EmojiMeaning.swift); the embedding never loads on
// the phone.
//
// Runs on a Mac: Apple's NaturalLanguage word embedding (NLEmbedding.wordEmbedding(for: .english)) ships with
// macOS as with iOS. The idea (embedding neighbours of a context word among the emoji's own words) is Hex's
// EmojiSemanticIndex (MIT, Copyright (c) 2026 Christopher Langton, github.com/anomalyco/hex); see
// THIRD_PARTY_NOTICES.md. Hex builds its index on the device; this precomputes it.
//
//   swift tools/build_emoji_meaning.swift            # writes the resource and prints the eval
//   swift tools/build_emoji_meaning.swift --eval     # the eval only, nothing written
//   swift tools/build_emoji_meaning.swift --show w1 w2 ...   # what the table would say for these words
//
// Inputs (all in this repo): AereKeyboard/Resources/emoji.json (the emoji's CLDR names and keywords),
// AereKeyboard/Resources/en_US.kbdict (the word list and frequencies: which words get an entry), and the
// curated word -> emoji pairs in AereKeyboard/SmartChips.swift (`EmojiSuggester.curated`).
//
// Output, UTF-8 text, one line per word, sorted by word:
//     word<TAB>flag<TAB>emoji emoji emoji
// The flag is "b" when the bar may offer the first emoji (the word is one of that emoji's own CLDR words, or a very
// near neighbour of one), "s" when only emoji search in the panel uses the entry. Words the keyboard already maps exactly
// (the curated words and one-word CLDR names) are left out: exact matches win there anyway.

import Accelerate
import Foundation
import NaturalLanguage

// MARK: - Tuning

/// Most frequent words (by the kbdict's unigram) that may get an entry.
let queryWordLimit = 20_000
/// An anchor nearer than this (cosine similarity) counts.
let searchThreshold: Float = 0.42
/// Entries whose best match is at least this go in the file at all (search) / are offered on the bar (chip).
let chipThreshold: Float = 0.70
/// A neighbour (not the word itself) must be this near for the bar.
let neighborChipThreshold: Float = 0.62
/// Words among the kbdict's this many most frequent never get the chip (see `offersChip`).
let chipRankFloor = 1_500
let emojiPerWord = 3
/// A keyword anchor counts a little less than a word of the emoji's name.
let keywordPenalty: Float = 0.04

let stopwords: Set<String> = [
    "the", "and", "for", "are", "but", "not", "you", "all", "any", "can", "had", "her", "was", "one", "our", "out",
    "day", "get", "has", "him", "his", "how", "man", "new", "now", "old", "see", "two", "way", "who", "boy", "did",
    "its", "let", "put", "say", "she", "too", "use", "that", "with", "have", "this", "will", "your", "from", "they",
    "know", "want", "been", "good", "much", "some", "time", "very", "when", "come", "here", "just", "like", "long",
    "make", "many", "more", "only", "over", "such", "take", "than", "them", "well", "were", "what", "about", "after",
    "again", "also", "back", "being", "both", "could", "each", "even", "every", "first", "into", "most", "other",
    "should", "their", "there", "these", "thing", "things", "those", "through", "under", "until", "upon", "where",
    "which", "while", "would", "yeah", "yes", "okay", "really", "something", "anything", "nothing", "everything",
    "someone", "anyone", "everyone", "maybe", "still", "then", "though", "because", "going", "doing", "done",
    "does", "dont", "didnt", "cant", "wont", "isnt", "im", "ive", "youre", "thats", "whats", "lets", "gonna",
    "wanna", "gotta", "kind", "sort", "lot", "lots", "bit", "way", "ways", "part", "face", "with", "without",
    "person", "people", "sign", "symbol", "button", "mark", "light", "medium", "dark", "skin", "tone", "type",
]

/// Negations whose meaning is the opposite of their stem's emoji ("unhappy" is not 😀).
func isNegation(_ word: String) -> Bool {
    for prefix in ["un", "dis", "non", "in", "im", "ir", "il", "mis", "anti"] where word.hasPrefix(prefix) {
        if word.count - prefix.count >= 4 { return true }
    }
    return word.hasSuffix("less") || word.hasSuffix("lessly") || word.hasSuffix("lessness")
}

// MARK: - Inputs

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let resources = root.appendingPathComponent("AereKeyboard/Resources")

struct Emoji {
    let glyph: String
    let order: Int
    let labelWords: [String]
    let keywords: [String]
    let category: String
}

func loadEmoji() throws -> [Emoji] {
    let data = try Data(contentsOf: resources.appendingPathComponent("emoji.json"))
    let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    var out: [Emoji] = []
    for category in json["categories"] as! [[String: Any]] {
        let id = category["id"] as! String
        for row in category["emoji"] as! [[Any]] {
            let glyph = row[0] as! String
            let field = row[2] as! String
            let parts = field.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            let label = parts.first.map(String.init) ?? ""
            let keywords = parts.count > 1 ? parts[1].split(separator: " ").map(String.init) : []
            out.append(Emoji(glyph: glyph, order: out.count, labelWords: label.split(separator: " ").map(String.init),
                             keywords: keywords, category: id))
        }
    }
    return out
}

func loadCurated() throws -> [String: String] {
    let source = try String(contentsOf: root.appendingPathComponent("AereKeyboard/SmartChips.swift"), encoding: .utf8)
    guard let start = source.range(of: "static let curated"),
          let end = source.range(of: "]\n", range: start.upperBound..<source.endIndex) else { return [:] }
    let block = String(source[start.upperBound..<end.lowerBound])
    let regex = try NSRegularExpression(pattern: #""([^"]+)": "([^"]+)""#)
    var out: [String: String] = [:]
    for match in regex.matches(in: block, range: NSRange(block.startIndex..., in: block)) {
        let word = String(block[Range(match.range(at: 1), in: block)!])
        let emoji = String(block[Range(match.range(at: 2), in: block)!])
        out[word] = emoji
    }
    return out
}

/// The kbdict's words, most frequent first, without offensive words.
func loadWords() throws -> [String] {
    let data = try Data(contentsOf: resources.appendingPathComponent("en_US.kbdict"))
    return data.withUnsafeBytes { raw -> [String] in
        func u32(_ offset: Int) -> Int { Int(raw.load(fromByteOffset: offset, as: UInt32.self)) }
        precondition(String(bytes: raw[0..<4], encoding: .ascii) == "KBLM", "not a kbdict")
        let vocab = u32(8)
        func section(_ i: Int) -> (Int, Int) { (u32(48 + 8 * i), u32(48 + 8 * i + 4)) }
        let (keyOffsets, _) = section(0), (keyBlob, _) = section(1), (unigram, _) = section(2), (flags, _) = section(3)
        var words: [(String, UInt8)] = []
        words.reserveCapacity(vocab)
        for id in 0..<vocab {
            if raw[flags + id] & 1 != 0 { continue } // offensive
            let a = u32(keyOffsets + 4 * id), b = u32(keyOffsets + 4 * id + 4)
            let key = String(decoding: raw[(keyBlob + a)..<(keyBlob + b)], as: UTF8.self)
            words.append((key, raw[unigram + id]))
        }
        return words.sorted { $0.1 < $1.1 }.map(\.0)
    }
}

// MARK: - Vectors

let embedding = NLEmbedding.wordEmbedding(for: .english)!
let dimension = embedding.dimension

func unitVector(_ word: String) -> [Float]? {
    // The embedding keeps names capitalised ("Christmas").
    guard let v = embedding.vector(for: word) ?? embedding.vector(for: word.capitalized), v.count == dimension else {
        return nil
    }
    var norm = 0.0
    vDSP_svesqD(v, 1, &norm, vDSP_Length(v.count))
    guard norm > 0 else { return nil }
    let scale = 1 / norm.squareRoot()
    return v.map { Float($0 * scale) }
}

// MARK: - Emoji meanings: each emoji's own words, and its name as one vector

/// One emoji the table can suggest: the words that name it (curated words, its CLDR name's words, its keywords),
/// each as a row of `wordVectors`, and the mean of its name's words.
struct Candidate {
    let glyph: String
    let order: Int
    /// (row in the word matrix, penalty: 0 for a curated word or a word of its name, `keywordPenalty` for a keyword)
    var words: [(row: Int, penalty: Float)]
    var label: [Float]
    /// Only the word itself suggests it, never a neighbour: the zodiac signs ("ovarian" isn't ♋) and the Japanese
    /// "button" ideographs (🈷️ for "amounts").
    var ownOnly: Bool
}

let zodiac: Set<String> = ["aries", "taurus", "gemini", "cancer", "leo", "virgo", "libra", "scorpio", "sagittarius",
                           "capricorn", "aquarius", "pisces", "ophiuchus"]

var wordRows: [String: Int] = [:]
var wordVectors: [Float] = []
func row(for word: String) -> Int? {
    if let r = wordRows[word] { return r }
    guard let v = unitVector(word) else { return nil }
    wordRows[word] = wordRows.count
    wordVectors += v
    return wordRows[word]
}

/// Every emoji word, with or without a vector: word -> (emoji, penalty, catalog order). Words the embedding lacks
/// ("christmas") still name their emoji.
var ownWords: [String: [(glyph: String, penalty: Float, order: Int)]] = [:]

func buildCandidates(_ emoji: [Emoji], curated: [String: String]) -> [Candidate] {
    var curatedFor: [String: [String]] = [:]
    for (word, glyph) in curated { curatedFor[glyph, default: []].append(word) }
    var out: [Candidate] = []
    for item in emoji where item.category != "flags" || item.labelWords.first == "flag" {
        func usable(_ w: String) -> Bool { w.count >= 3 && !stopwords.contains(w) && w.allSatisfy(\.isLetter) }
        var words: [(Int, Float)] = []
        var seen = Set<String>()
        let own = (curatedFor[item.glyph] ?? []) + (curatedFor[item.glyph + "\u{FE0F}"] ?? [])
        for w in own + item.labelWords where usable(w) && seen.insert(w).inserted {
            ownWords[w, default: []].append((item.glyph, 0, item.order))
            if let r = row(for: w) { words.append((r, 0)) }
        }
        for w in item.keywords where usable(w) && seen.insert(w).inserted {
            ownWords[w, default: []].append((item.glyph, keywordPenalty, item.order))
            if let r = row(for: w) { words.append((r, keywordPenalty)) }
        }
        guard !words.isEmpty else { continue }
        var label = [Float](repeating: 0, count: dimension)
        var n = 0
        for w in item.labelWords where usable(w) {
            guard let v = unitVector(w) else { continue }
            vDSP_vadd(label, 1, v, 1, &label, 1, vDSP_Length(dimension))
            n += 1
        }
        if n > 0 {
            var norm: Float = 0
            vDSP_svesq(label, 1, &norm, vDSP_Length(dimension))
            var scale = 1 / norm.squareRoot()
            vDSP_vsmul(label, 1, &scale, &label, 1, vDSP_Length(dimension))
        }
        let ownOnly = (item.labelWords.count == 1 && zodiac.contains(item.labelWords[0]))
            || (item.labelWords.first == "japanese" && item.labelWords.last == "button")
        out.append(Candidate(glyph: item.glyph, order: item.order, words: words, label: label, ownOnly: ownOnly))
    }
    return out
}

// MARK: - The table

struct Entry {
    let word: String
    let strength: Float
    /// The word is itself one of the best emoji's words (a CLDR keyword or a word of its name).
    let isOwnWord: Bool
    let emoji: [String]
}

/// Score of emoji e for word q: 0.6 x the nearest of e's words (less its penalty) + 0.4 x cos(q, e's name). The
/// name term orders the emoji that share a word: "flight" is a keyword of ✈️ and 🪶, and nearer "airplane".
func buildTable(queries: [String], candidates: [Candidate]) -> [Entry] {
    let rows = wordRows.count
    var labelMatrix: [Float] = []
    labelMatrix.reserveCapacity(candidates.count * dimension)
    for c in candidates { labelMatrix += c.label }
    var wordScores = [Float](repeating: 0, count: rows)
    var labelScores = [Float](repeating: 0, count: candidates.count)
    var entries: [Entry] = []
    for word in queries {
        guard let q = unitVector(word) else {
            // No vector: only the emoji this word names, names before keywords, in catalog order.
            if let named = ownWords[word] {
                let ranked = named.sorted { ($0.penalty, $0.order) < ($1.penalty, $1.order) }
                entries.append(Entry(word: word, strength: 1 - ranked[0].penalty, isOwnWord: true,
                                     emoji: ranked.prefix(emojiPerWord).map(\.glyph)))
            }
            continue
        }
        let own = wordRows[word]
        q.withUnsafeBufferPointer { v in
            wordVectors.withUnsafeBufferPointer { m in
                wordScores.withUnsafeMutableBufferPointer { out in
                    vDSP_mmul(m.baseAddress!, 1, v.baseAddress!, 1, out.baseAddress!, 1, vDSP_Length(rows), 1,
                              vDSP_Length(dimension))
                }
            }
            labelMatrix.withUnsafeBufferPointer { m in
                labelScores.withUnsafeMutableBufferPointer { out in
                    vDSP_mmul(m.baseAddress!, 1, v.baseAddress!, 1, out.baseAddress!, 1, vDSP_Length(candidates.count), 1,
                              vDSP_Length(dimension))
                }
            }
        }
        var scored: [(glyph: String, score: Float, own: Bool, order: Int)] = []
        for (index, c) in candidates.enumerated() {
            var nearest: Float = -1
            var isOwn = false
            for (r, penalty) in c.words {
                let s = (r == own ? 1 : wordScores[r]) - penalty
                if s > nearest { nearest = s; isOwn = r == own }
            }
            guard nearest + (isOwn ? keywordPenalty : 0) >= searchThreshold, isOwn || !c.ownOnly else { continue }
            scored.append((c.glyph, 0.6 * nearest + 0.4 * labelScores[index], isOwn, c.order))
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
        guard let top = scored.first else { continue }
        entries.append(Entry(word: word, strength: top.score, isOwnWord: top.own,
                             emoji: scored.prefix(emojiPerWord).map(\.glyph)))
    }
    return entries
}

/// Whether the bar may offer the entry's first emoji: the word is one of that emoji's own words, or a very near
/// neighbour of one.
/// The most frequent words never get the chip: there the third word prediction is worth more than an emoji
/// ("call", "next", "check"), and -ly adverbs ("actually", "definitely") read as fillers.
func offersChip(_ e: Entry) -> Bool {
    guard (frequencyRank[e.word] ?? Int.max) >= chipRankFloor, !e.word.hasSuffix("ly") else { return false }
    return e.isOwnWord ? e.strength >= chipThreshold : e.strength >= neighborChipThreshold
}

// MARK: - Eval

/// Words with no emoji of their own, and emoji a person would accept for them. Written by hand before the
/// thresholds were tuned; the chip column is what the bar offers, the search column the panel's search.
let evalSet: [(String, Set<String>)] = [
    ("congrats", ["🎉", "🥳", "🎊", "👏", "🍾"]), ("celebrate", ["🎉", "🥳", "🎊", "🍾", "🥂"]),
    ("delicious", ["😋", "🤤", "🍽️", "🍴", "😍"]), ("hungry", ["😋", "🤤", "🍔", "🍕", "🍽️", "🍴"]),
    ("flight", ["✈️", "🛫", "🛬", "🛩️"]), ("airport", ["✈️", "🛫", "🛬"]), ("vacation", ["🏖️", "🌴", "✈️", "🏝️", "⛱️"]),
    ("beach", ["🏖️", "🌊", "⛱️", "🏝️", "🌴"]), ("workout", ["💪", "🏋️", "🏃", "🤸"]), ("exhausted", ["😩", "😫", "😴", "🥱"]),
    ("sleepy", ["😴", "🥱", "😪", "💤"]), ("furious", ["😠", "😡", "🤬", "💢"]), ("hilarious", ["😂", "🤣", "😆"]),
    ("delighted", ["😊", "😄", "😁", "🥰", "😀"]), ("thrilled", ["🤩", "🥳", "😄", "😁", "🎉"]),
    ("terrified", ["😱", "😨", "😰"]), ("scared", ["😱", "😨", "😰", "😧"]), ("nervous", ["😬", "😰", "😅", "😟"]),
    ("crying", ["😭", "😢"]), ("graduation", ["🎓", "🎉"]), ("wedding", ["💒", "💍", "👰", "🤵", "💐"]),
    ("christmas", ["🎄", "🎅", "🎁"]), ("halloween", ["🎃", "👻"]), ("thanksgiving", ["🦃", "🍂"]),
    ("soccer", ["⚽", "⚽️"]), ("basketball", ["🏀"]), ("football", ["🏈", "⚽", "⚽️"]), ("swimming", ["🏊", "🌊"]),
    ("concert", ["🎵", "🎶", "🎤", "🎸", "🎟️"]), ("guitar", ["🎸"]), ("song", ["🎵", "🎶", "🎤"]),
    ("movie", ["🎬", "🍿", "🎥"]), ("photo", ["📷", "📸"]), ("email", ["📧", "✉️", "📩", "📨"]),
    ("meeting", ["📅", "🗓️", "👥", "💼", "🤝"]), ("deadline", ["⏰", "📅", "⌛", "⏳"]), ("hurry", ["🏃", "⏰", "💨"]),
    ("breakfast", ["🍳", "🥞", "☕", "☕️", "🥓"]), ("dinner", ["🍽️", "🍝", "🍴", "🥘"]), ("lunch", ["🥪", "🍔", "🍽️", "🍱"]),
    ("dessert", ["🍰", "🍨", "🍦", "🍩", "🧁"]), ("sushi", ["🍣"]), ("burger", ["🍔"]), ("tea", ["🍵", "☕", "☕️", "🫖"]),
    ("puppy", ["🐶", "🐕", "🐩"]), ("kitten", ["🐱", "🐈"]), ("rainy", ["🌧️", "☔", "☂️", "🌦️"]), ("sunny", ["☀️", "🌞", "😎"]),
    ("storm", ["⛈️", "🌩️", "🌪️", "⚡"]), ("winter", ["❄️", "☃️", "⛄"]), ("summer", ["☀️", "🏖️", "🌞"]),
    ("travel", ["✈️", "🧳", "🌍", "🗺️"]), ("train", ["🚆", "🚂", "🚄", "🚅", "🚇"]), ("bike", ["🚲", "🚴"]),
    ("doctor", ["🧑‍⚕️", "👨‍⚕️", "👩‍⚕️", "🩺", "🏥"]), ("hospital", ["🏥", "🚑"]), ("medicine", ["💊", "🩺"]),
    ("study", ["📚", "📖", "✏️", "📝"]), ("exam", ["📝", "📚", "✏️"]), ("homework", ["📚", "📝", "✏️"]),
    ("shopping", ["🛍️", "🛒"]), ("money", ["💰", "💵", "💸"]), ("rich", ["💰", "🤑", "💸"]),
    ("kisses", ["😘", "💋"]), ("hugs", ["🤗", "🫂"]), ("miss", ["🥺", "😢", "💔"]), ("heartbroken", ["💔", "😢", "😭"]),
    ("genius", ["🧠", "🤓", "💡"]), ("idea", ["💡"]), ("victory", ["🏆", "✌️", "🥇", "🎉"]), ("champion", ["🏆", "🥇"]),
]

/// Everyday words that must not get a chip: a chip there takes the third word's slot for nothing (or a wrong
/// emoji). Measured as false chips.
let noChipSet: [String] = [
    "tomorrow", "yesterday", "today", "tonight", "later", "soon", "probably", "actually", "basically", "honestly",
    "definitely", "seriously", "literally", "anyway", "though", "already", "almost", "always", "never", "sometimes",
    "around", "before", "between", "during", "except", "might", "must", "shall", "whether", "either", "neither",
    "question", "answer", "problem", "reason", "number", "issue", "point", "place", "group", "system", "program",
    "information", "company", "important", "different", "following", "possible", "available", "general", "public",
    "local", "social", "certain", "special", "similar", "recent", "early", "late", "next", "last", "previous", "meant",
    "unhappy", "unlucky", "dislike", "careless", "hopeless", "harmless", "useless", "pointless", "homeless",
    "remember", "forget", "understand", "explain", "consider", "decide", "suppose", "believe", "expect", "mention",
    "send", "sent", "call", "called", "told", "tell", "asked", "said", "says", "talk", "check", "checked",
    "address", "account", "report", "detail", "details", "update", "message", "reply", "list", "form", "file",
]

// MARK: - Main

let args = Array(CommandLine.arguments.dropFirst())
let evalOnly = args.first == "--eval"
let show = args.first == "--show" ? Array(args.dropFirst()) : nil

let emoji = try loadEmoji()
let curated = try loadCurated()
let candidates = buildCandidates(emoji, curated: curated)

// The runtime's exact table: curated words and one-word names of three letters or more (EmojiSuggester).
var exact = Set(curated.keys)
for item in emoji where item.labelWords.count == 1 && item.labelWords[0].count >= 3 { exact.insert(item.labelWords[0]) }

let allWords = try loadWords()
var frequencyRank: [String: Int] = [:]
for (rank, word) in allWords.enumerated() where frequencyRank[word] == nil { frequencyRank[word] = rank }
var queries: [String] = []
var seen = Set<String>()
for word in allWords where queries.count < queryWordLimit {
    guard word.count >= 3, word.allSatisfy({ $0.isLetter && $0.isASCII }), !stopwords.contains(word), !isNegation(word),
          seen.insert(word).inserted else { continue }
    queries.append(word)
}
let querySet = Set(queries)
let extraEval = (evalSet.map(\.0) + noChipSet + (show ?? [])).filter { seen.insert($0).inserted }

let started = Date()
let table = buildTable(queries: queries + extraEval, candidates: candidates)
let byWord = Dictionary(table.map { ($0.word, $0) }, uniquingKeysWith: { a, _ in a })
let elapsed = Date().timeIntervalSince(started)

if let show {
    for word in show {
        if let e = byWord[word] {
            print(word, String(format: "%.2f", e.strength), e.isOwnWord ? "own" : "near", offersChip(e) ? "BAR" : "search",
                  e.emoji.joined(separator: " "), exact.contains(word) ? "(exact wins)" : "")
        } else {
            print(word, "-", exact.contains(word) ? "(exact)" : "")
        }
    }
    exit(0)
}

// Eval. Negations never get an entry (the keyboard checks the same rule's output: they are absent from the file).
var chipHits = 0, chipOffers = 0, searchHits = 0
var misses: [String] = []
for (word, accept) in evalSet {
    guard let e = byWord[word], !isNegation(word) else { misses.append(word); continue }
    if e.emoji.contains(where: accept.contains) { searchHits += 1 } else { misses.append("\(word) \(e.emoji.joined())") }
    if offersChip(e) {
        chipOffers += 1
        if accept.contains(e.emoji[0]) { chipHits += 1 }
    }
}
var falseChips: [String] = []
for word in noChipSet where !isNegation(word) {
    if let e = byWord[word], offersChip(e) { falseChips.append("\(word) \(e.emoji[0])") }
}
print("EMOJI_MEANING eval: \(evalSet.count) words; search top-\(emojiPerWord) hit \(searchHits); chip offered \(chipOffers), right \(chipHits)")
print("EMOJI_MEANING search misses: \(misses)")
print("EMOJI_MEANING chips on \(noChipSet.count) everyday words: \(falseChips.count) \(falseChips)")

// The file: the most frequent words only (eval-only words are not written), and not the exact table's words.
let lines = table.filter { !exact.contains($0.word) && querySet.contains($0.word) }
    .sorted { $0.word < $1.word }
    .map { "\($0.word)\t\(offersChip($0) ? "b" : "s")\t\($0.emoji.joined(separator: " "))" }
let text = lines.joined(separator: "\n") + "\n"
let chipCount = lines.filter { $0.contains("\tb\t") }.count
print("EMOJI_MEANING \(lines.count) entries (\(chipCount) offered on the bar), \(text.utf8.count) bytes, \(candidates.count) emoji, \(wordRows.count) emoji words, \(String(format: "%.1f", elapsed)) s")
if !evalOnly {
    try text.write(to: resources.appendingPathComponent("emoji_meaning.txt"), atomically: true, encoding: .utf8)
    print("wrote AereKeyboard/Resources/emoji_meaning.txt")
}
