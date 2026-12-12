import Foundation

// MARK: - Emoji Data Model
//
// Backed by the bundled `emoji.json`, generated offline by `tools/generate_emoji_data.py` from
// Unicode `emoji-test.txt` (order, groups, versions, tone variants) and emojibase-data (CLDR
// keywords, multi-person tone combinations). See THIRD_PARTY_NOTICES.md.

/// One base emoji (no skin tone) as shown in the emoji keyboard grid.
struct EmojiItem: Hashable {
    let glyph: String
    /// Emoji version x 10 (e.g. 15.1 -> 151).
    let version: Int
    /// CLDR short name, e.g. "thumbs up".
    let label: String
    /// Lowercased words of `label`, used for ranking search hits.
    let labelWords: [String]
    /// Lowercased CLDR keywords that are not already in `labelWords`.
    let keywords: [String]
    /// Fully-qualified sequences for Fitzpatrick tones 1...5 (light to dark), when supported.
    let tones: [String]?
    /// Multi-person emoji only: 25 sequences, index = (tonePerson1 - 1) * 5 + (tonePerson2 - 1).
    let pairs: [String]?

    var supportsSkinTones: Bool { tones != nil }
    var isMultiPerson: Bool { pairs != nil }

    /// The variant for a (person 1, person 2) tone pair; 1...5 each.
    func pairVariant(_ tone1: Int, _ tone2: Int) -> String? {
        guard let pairs, (1...5).contains(tone1), (1...5).contains(tone2) else { return nil }
        return pairs[(tone1 - 1) * 5 + (tone2 - 1)]
    }

    /// Tone pair (1...5, 1...5) of `variant` when it is one of this item's multi-person variants.
    func tonePair(of variant: String) -> (Int, Int)? {
        guard let pairs, let idx = pairs.firstIndex(of: variant) else { return nil }
        return (idx / 5 + 1, idx % 5 + 1)
    }

    /// Single tone 1...5 of `variant` when it is one of this item's tone variants.
    func tone(of variant: String) -> Int? {
        guard let tones, let idx = tones.firstIndex(of: variant) else { return nil }
        return idx + 1
    }

    static func == (lhs: EmojiItem, rhs: EmojiItem) -> Bool { lhs.glyph == rhs.glyph }
    func hash(into hasher: inout Hasher) { hasher.combine(glyph) }
}

struct EmojiCategory {
    let id: String
    let title: String
    let items: [EmojiItem]

    /// SF Symbol shown in the emoji keyboard's bottom category bar.
    var symbolName: String { EmojiCategory.symbolName(for: id) }

    static let recentsID = "recents"
    static let recentsTitle = "Frequently Used"

    static func symbolName(for id: String) -> String {
        switch id {
        case recentsID: return "clock"
        case "smileys": return "face.smiling"
        case "animals": return "teddybear"
        case "food": return "fork.knife"
        case "activity": return "basketball"
        case "travel": return "car"
        case "objects": return "lightbulb"
        case "symbols": return "heart"
        case "flags": return "flag"
        default: return "circle"
        }
    }
}

// MARK: - Which emoji can this iOS version render?

enum EmojiVersionSupport {
    /// Highest emoji version (x 10) the given iOS version renders (Emojipedia / Apple release notes).
    /// Anything newer would draw as tofu, so it is hidden.
    static func maxEmojiVersion(iOSMajor major: Int, minor: Int) -> Int {
        switch (major, minor) {
        case (27..., _): return 170
        case (26, 4...): return 170
        case (26, _): return 160
        case (19...25, _): return 160 // never shipped; iOS jumped from 18 to 26
        case (18, 4...): return 160
        case (18, _): return 151
        case (17, 4...): return 151
        case (17, _): return 150
        case (16, 4...): return 150
        case (16, _): return 140
        case (15, 4...): return 140
        default: return 131
        }
    }

    static var current: Int {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return maxEmojiVersion(iOSMajor: v.majorVersion, minor: v.minorVersion)
    }
}

// MARK: - Catalog

enum EmojiCatalogError: Error {
    case missingResource
    case malformed(String)
}

final class EmojiCatalog {
    static let resourceName = "emoji"

    /// Apple-ordered categories (without Frequently Used), filtered to `maxEmojiVersion`.
    let categories: [EmojiCategory]
    let maxEmojiVersion: Int
    /// Version cap the bundled data was generated with (x 10).
    let dataMaxEmojiVersion: Int

    /// Every displayable glyph (base, tone and pair variants) -> (category index, item index).
    private let indexByGlyph: [String: (Int, Int)]
    /// Flat list in catalog order, for search.
    private let flatItems: [EmojiItem]

    var allItems: [EmojiItem] { flatItems }

    private static var sharedCatalog: EmojiCatalog?

    private static var prewarming = false

    /// The catalog if it has already been parsed (never parses on the caller's thread).
    static var loadedCatalog: EmojiCatalog? { sharedCatalog }

    /// Parses the bundled catalog on a background queue (≈15 ms, ~1 MB) so opening the emoji keyboard
    /// never pays for it on the main thread. Main thread only; no-op once loaded.
    static func prewarm() {
        guard sharedCatalog == nil, !prewarming, let url = bundledResourceURL else { return }
        prewarming = true
        let version = EmojiVersionSupport.current
        DispatchQueue.global(qos: .utility).async {
            let catalog = try? EmojiCatalog(contentsOf: url, maxEmojiVersion: version)
            DispatchQueue.main.async {
                prewarming = false
                if sharedCatalog == nil { sharedCatalog = catalog }
            }
        }
    }

    /// Lazily loaded bundled catalog for the running iOS version. Main thread only.
    static func shared() -> EmojiCatalog? {
        if let sharedCatalog { return sharedCatalog }
        guard let url = Bundle(for: EmojiCatalog.self).url(forResource: resourceName, withExtension: "json") else {
            return nil
        }
        sharedCatalog = try? EmojiCatalog(contentsOf: url, maxEmojiVersion: EmojiVersionSupport.current)
        return sharedCatalog
    }

    static var bundledResourceURL: URL? {
        Bundle(for: EmojiCatalog.self).url(forResource: resourceName, withExtension: "json")
    }

    convenience init(contentsOf url: URL, maxEmojiVersion: Int) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try self.init(data: data, maxEmojiVersion: maxEmojiVersion)
    }

    init(data: Data, maxEmojiVersion: Int) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawCategories = root["categories"] as? [[String: Any]] else {
            throw EmojiCatalogError.malformed("root")
        }
        self.maxEmojiVersion = maxEmojiVersion
        self.dataMaxEmojiVersion = root["maxEmojiVersion"] as? Int ?? 0

        var categories: [EmojiCategory] = []
        var index: [String: (Int, Int)] = [:]
        var flat: [EmojiItem] = []
        categories.reserveCapacity(rawCategories.count)

        for rawCategory in rawCategories {
            guard let id = rawCategory["id"] as? String,
                  let title = rawCategory["title"] as? String,
                  let rows = rawCategory["emoji"] as? [[Any]] else {
                throw EmojiCatalogError.malformed("category")
            }
            var items: [EmojiItem] = []
            items.reserveCapacity(rows.count)
            for row in rows {
                guard row.count >= 3,
                      let glyph = row[0] as? String,
                      let version = row[1] as? Int,
                      let keywordField = row[2] as? String else {
                    throw EmojiCatalogError.malformed("emoji row")
                }
                guard version <= maxEmojiVersion else { continue }
                let parts = keywordField.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                let label = parts.first.map(String.init) ?? ""
                let keywords = parts.count > 1 ? parts[1].split(separator: " ").map(String.init) : []
                let tones = row.count > 3 ? (row[3] as? [String]).flatMap { $0.count == 5 ? $0 : nil } : nil
                let pairs = row.count > 4 ? (row[4] as? [String]).flatMap { $0.count == 25 ? $0 : nil } : nil
                let item = EmojiItem(
                    glyph: glyph,
                    version: version,
                    label: label,
                    labelWords: label.split(separator: " ").map(String.init),
                    keywords: keywords,
                    tones: tones,
                    pairs: pairs
                )
                let position = (categories.count, items.count)
                index[glyph] = position
                tones?.forEach { if index[$0] == nil { index[$0] = position } }
                pairs?.forEach { if index[$0] == nil { index[$0] = position } }
                items.append(item)
                flat.append(item)
            }
            categories.append(EmojiCategory(id: id, title: title, items: items))
        }
        guard !categories.isEmpty else { throw EmojiCatalogError.malformed("no categories") }
        self.categories = categories
        self.indexByGlyph = index
        self.flatItems = flat
    }

    var totalCount: Int { flatItems.count }

    /// The base item for a base glyph or any of its tone / pair variants.
    func baseItem(for glyph: String) -> EmojiItem? {
        guard let (c, i) = indexByGlyph[glyph] else { return nil }
        return categories[c].items[i]
    }

    func contains(_ glyph: String) -> Bool { indexByGlyph[glyph] != nil }

    // MARK: Search

    /// Keyword search over CLDR labels and keywords. Every query word must match a label word or
    /// keyword (exact or prefix). Ranked: whole label, label word, label prefix, keyword, keyword
    /// prefix; ties broken by shorter label, then catalog order.
    func search(_ rawQuery: String, limit: Int = 80) -> [EmojiItem] {
        let query = Self.normalize(rawQuery)
        let terms = query.split(separator: " ").map(String.init)
        guard !terms.isEmpty else { return [] }

        var hits: [(tier: Int, labelLength: Int, order: Int)] = []
        hits.reserveCapacity(64)
        for (order, item) in flatItems.enumerated() {
            if item.label == query {
                hits.append((0, item.label.count, order))
                continue
            }
            var worst = 0
            for term in terms {
                guard let tier = Self.tier(of: term, in: item) else {
                    worst = -1
                    break
                }
                worst = max(worst, tier)
            }
            if worst > 0 {
                hits.append((worst, item.label.count, order))
            }
        }
        hits.sort {
            if $0.tier != $1.tier { return $0.tier < $1.tier }
            if $0.labelLength != $1.labelLength { return $0.labelLength < $1.labelLength }
            return $0.order < $1.order
        }
        return hits.prefix(limit).map { flatItems[$0.order] }
    }

    private static func tier(of term: String, in item: EmojiItem) -> Int? {
        var best: Int?
        func consider(_ t: Int) { if best == nil || t < best! { best = t } }
        for word in item.labelWords {
            if word == term { return 1 }
            if word.hasPrefix(term) { consider(2) }
        }
        for word in item.keywords {
            if word == term { consider(3) }
            else if best == nil, word.hasPrefix(term) { consider(4) }
        }
        return best
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
