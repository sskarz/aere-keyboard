import Foundation

/// Persistent emoji keyboard state: Frequently Used (time-decayed counts) and the skin tone the
/// user last picked for each emoji. Stored as tiny JSON blobs in `UserDefaults`.
final class EmojiStore {
    struct RecentEntry: Codable, Equatable {
        /// Exact inserted sequence, including any chosen skin tone.
        var emoji: String
        /// Use count, decayed by `decayPerDay` per day since `lastUsed`.
        var score: Double
        var lastUsed: TimeInterval
    }

    static let maxRecents = 30
    static let decayPerDay = 0.9
    /// Shown before the user has inserted anything, so the first page is never empty.
    static let defaultRecents = [
        "😂", "❤️", "👍", "😭", "🙏", "😘", "🥰", "😍", "😊", "🎉",
        "😁", "💕", "🥺", "😅", "🔥", "✨", "😆", "🤣", "😉", "😎",
    ]

    static let recentsKey = "emoji.recents.v1"
    static let skinTonesKey = "emoji.skinTones.v1"

    private let defaults: UserDefaults
    private let now: () -> Date
    private(set) var entries: [RecentEntry]
    private var skinTones: [String: String]

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        if let data = defaults.data(forKey: Self.recentsKey),
           let decoded = try? JSONDecoder().decode([RecentEntry].self, from: data) {
            entries = decoded
        } else {
            entries = []
        }
        skinTones = (defaults.dictionary(forKey: Self.skinTonesKey) as? [String: String]) ?? [:]
    }

    // MARK: Frequently Used

    static func decayedScore(_ entry: RecentEntry, at time: TimeInterval) -> Double {
        let days = max(0, time - entry.lastUsed) / 86_400
        return entry.score * pow(decayPerDay, days)
    }

    /// Ranked Frequently Used emoji (most relevant first), or the defaults when nothing was used yet.
    var recentEmoji: [String] {
        entries.isEmpty ? Self.defaultRecents : entries.map(\.emoji)
    }

    var hasUserRecents: Bool { !entries.isEmpty }

    /// What the Frequently Used section shows: the ranked recents, topped up with the defaults so the
    /// section is never just one or two lonely columns (iOS seeds it the same way).
    var displayRecents: [String] {
        var result = entries.map(\.emoji)
        for glyph in Self.defaultRecents where result.count < Self.defaultRecents.count && !result.contains(glyph) {
            result.append(glyph)
        }
        return result
    }

    func recordUse(_ emoji: String) {
        // Incognito: Frequently Used doesn't change.
        guard !emoji.isEmpty, !AppGroupConfig.isIncognitoActive else { return }
        let t = now().timeIntervalSince1970
        if let idx = entries.firstIndex(where: { $0.emoji == emoji }) {
            entries[idx].score = Self.decayedScore(entries[idx], at: t) + 1
            entries[idx].lastUsed = t
        } else {
            entries.append(RecentEntry(emoji: emoji, score: 1, lastUsed: t))
        }
        entries.sort {
            let a = Self.decayedScore($0, at: t)
            let b = Self.decayedScore($1, at: t)
            if abs(a - b) > 1e-9 { return a > b }
            return $0.lastUsed > $1.lastUsed
        }
        if entries.count > Self.maxRecents {
            entries.removeLast(entries.count - Self.maxRecents)
        }
        persistRecents()
    }

    func clearRecents() {
        entries.removeAll()
        defaults.removeObject(forKey: Self.recentsKey)
    }

    private func persistRecents() {
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.recentsKey)
        }
    }

    // MARK: Skin tones

    /// The variant the user last chose for a base emoji (nil = default yellow).
    func preferredVariant(forBase base: String) -> String? {
        skinTones[base]
    }

    func setPreferredVariant(_ variant: String?, forBase base: String) {
        if let variant, variant != base {
            skinTones[base] = variant
        } else {
            skinTones.removeValue(forKey: base)
        }
        defaults.set(skinTones, forKey: Self.skinTonesKey)
    }

    /// The glyph to show / insert for an item: the remembered tone variant if any.
    func displayGlyph(for item: EmojiItem) -> String {
        guard item.supportsSkinTones, let variant = skinTones[item.glyph] else { return item.glyph }
        return variant
    }
}
