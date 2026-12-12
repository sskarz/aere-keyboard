import Foundation

// Emoji by meaning: "congrats" -> 🎉, "delicious" -> 😋, "exhausted" -> 😫, for words with no emoji of their own.
// The table is precomputed on a Mac from Apple's NaturalLanguage word embedding (tools/build_emoji_meaning.swift);
// the keyboard never loads the embedding, it only looks words up in the bundled `emoji_meaning.txt`, memory-mapped
// (clean, file-backed pages; nothing is parsed into memory). The idea is Hex's `EmojiSemanticIndex` (MIT,
// Copyright (c) 2026 Christopher Langton, github.com/anomalyco/hex); see THIRD_PARTY_NOTICES.md.

/// The bundled word -> emoji-by-meaning table. Lines are `word<TAB>flag<TAB>emoji emoji emoji`, sorted by the word's
/// bytes; `flag` is "b" when the suggestion bar may offer the first emoji, "s" when only emoji search uses the line.
final class EmojiMeaning {
    struct Entry: Equatable {
        /// The bar may offer `emoji[0]` (the word is one of that emoji's own CLDR words, or a very near neighbour).
        let offersChip: Bool
        /// Best first, at most three.
        let emoji: [String]
    }

    static let resourceName = "emoji_meaning"

    private let data: Data

    init(data: Data) {
        self.data = data
    }

    convenience init?(contentsOf url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data)
    }

    var byteCount: Int { data.count }

    private static var sharedTable: EmojiMeaning?
    private static var sharedLoaded = false

    /// The bundled table, mapped on first use (an mmap, no read). Nil when the resource is missing.
    static var shared: EmojiMeaning? {
        if !sharedLoaded {
            sharedLoaded = true
            sharedTable = Bundle(for: EmojiMeaning.self).url(forResource: resourceName, withExtension: "txt")
                .flatMap(EmojiMeaning.init(contentsOf:))
        }
        return sharedTable
    }

    /// The entry for a lower-case word (letters a-z only; anything else has none). A binary search over the mapped
    /// lines: about 14 comparisons, no allocation until a match.
    func entry(for word: String) -> Entry? {
        let key = Array(word.utf8)
        guard key.count >= 3, key.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }) else { return nil }
        return data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Entry? in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            var lo = 0, hi = count // search over byte positions; each probe snaps to its line's start
            while lo < hi {
                let mid = (lo + hi) / 2
                var start = mid
                while start > 0, bytes[start - 1] != 0x0A { start -= 1 }
                // Compare the line's word with the key.
                var i = start, k = 0, order = 0
                while true {
                    let c: UInt8 = i < count ? bytes[i] : 0x0A
                    let atEnd = c == 0x09 || c == 0x0A
                    if k == key.count {
                        order = atEnd ? 0 : 1 // line word longer -> line > key
                        break
                    }
                    if atEnd { order = -1; break }
                    if c != key[k] { order = c < key[k] ? -1 : 1; break }
                    i += 1
                    k += 1
                }
                if order == 0 { return Self.parse(bytes, from: i, count: count) }
                if order < 0 {
                    // The line is before the key: continue after it.
                    var end = start
                    while end < count, bytes[end] != 0x0A { end += 1 }
                    lo = end + 1
                } else {
                    hi = start
                }
            }
            return nil
        }
    }

    private static func parse(_ bytes: UnsafeBufferPointer<UInt8>, from tab: Int, count: Int) -> Entry? {
        // tab, flag, tab, emoji separated by spaces, newline.
        guard tab + 3 < count, bytes[tab] == 0x09, bytes[tab + 2] == 0x09 else { return nil }
        let offersChip = bytes[tab + 1] == UInt8(ascii: "b")
        var end = tab + 3
        while end < count, bytes[end] != 0x0A { end += 1 }
        let field = String(decoding: UnsafeBufferPointer(rebasing: bytes[(tab + 3)..<end]), as: UTF8.self)
        let emoji = field.split(separator: " ").map(String.init)
        return emoji.isEmpty ? nil : Entry(offersChip: offersChip, emoji: emoji)
    }
}

extension EmojiCatalog {
    /// Emoji search in the panel: the keyword search's hits first (exact words still win), then, for a one-word
    /// query, the emoji its meaning points to ("starving" finds 🍔 and 🍗, which no keyword names so).
    func searchIncludingMeaning(_ rawQuery: String, meaning: EmojiMeaning? = EmojiMeaning.shared, limit: Int = 80) -> [EmojiItem] {
        let items = search(rawQuery, limit: limit)
        let query = Self.normalize(rawQuery)
        guard let meaning, !query.contains(" "), let entry = meaning.entry(for: query) else { return items }
        var seen = Set(items.map(\.glyph))
        var extra: [EmojiItem] = []
        for glyph in entry.emoji {
            guard let item = baseItem(for: glyph), seen.insert(item.glyph).inserted else { continue }
            extra.append(item)
        }
        guard !extra.isEmpty else { return items }
        // Meaning matches go right after the hits that name the word itself, ahead of prefix-only hits.
        let names = { (item: EmojiItem) in item.labelWords.contains(query) || item.keywords.contains(query) }
        return Array((items.filter(names) + extra + items.filter { !names($0) }).prefix(limit))
    }
}
