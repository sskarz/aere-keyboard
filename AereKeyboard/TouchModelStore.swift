import CoreGraphics
import Foundation

/// Learns where this user's taps actually land on each letter key ("adaptive spatial model"), after Hex's
/// "Learn how I type" (MIT). Per letter and keyboard width class it keeps a running mean of
/// (tap − key centre) in key-pitch units.
///
/// - Only taps from words that STOOD are learned: typed, not autocorrected, a known word (so the keys hit were
///   the keys meant). Never swipes, never privacy-mode fields.
/// - A key's offset is used after 20 taps, shrunk by n / (n + 20) and capped at 0.35 pitch, so a few odd taps
///   can't move a key. Old taps fade (n is capped at 400).
/// - Stored as a small JSON blob (< 10 KB) on this device only.
final class TouchModelStore {
    struct Stat: Codable, Equatable {
        var n: Double = 0
        var dx: Double = 0
        var dy: Double = 0
    }

    static let shared = TouchModelStore(defaults: AppGroupConfig.defaults)

    static let minimumTaps = 20.0
    static let maximumWeight = 400.0
    static let maxOffset = 0.35

    private let defaults: UserDefaults?
    private static let storageKey = "touch.model.v1"
    private(set) var stats: [String: Stat] = [:]
    private var unsavedChanges = 0

    /// `defaults == nil` keeps everything in memory (tests and benchmarks).
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String: Stat].self, from: data) {
            // Until December 2026 the unfolded iPhone Duo's landscape and portrait keyboards shared one entry. Which taps
            // came from which can't be told apart, so those are learned again (20 taps a key).
            stats = decoded.filter { key, _ in
                !key.hasPrefix("wide") || WideKeyboardOrientation.allCases.contains { key.contains("-\($0.rawValue)") }
            }
        }
    }

    var isEnabled: Bool { AppGroupConfig.learnTouchOffsetsEnabled }

    private static func key(_ letter: Character, _ layout: String) -> String { "\(layout)|\(letter)" }

    /// Adds one labelled tap: `dx`/`dy` in key pitch / row pitch units from the visual key centre.
    func add(letter: Character, layout: String, dx: Double, dy: Double) {
        guard abs(dx) < 1, abs(dy) < 1 else { return } // a tap that far off wasn't aimed at this key
        let k = Self.key(letter, layout)
        var s = stats[k] ?? Stat()
        let n = min(s.n + 1, Self.maximumWeight)
        s.dx += (dx - s.dx) / n
        s.dy += (dy - s.dy) / n
        s.n = n
        stats[k] = s
        unsavedChanges += 1
        if unsavedChanges >= 25 { save() }
    }

    /// The learned offset for `letter` (pitch units), or zero until it has enough taps.
    func offset(letter: Character, layout: String) -> (dx: Double, dy: Double) {
        guard let s = stats[Self.key(letter, layout)], s.n >= Self.minimumTaps, isEnabled else { return (0, 0) }
        let shrink = s.n / (s.n + Self.minimumTaps)
        func clamp(_ v: Double) -> Double { max(-Self.maxOffset, min(Self.maxOffset, v * shrink)) }
        return (clamp(s.dx), clamp(s.dy))
    }

    func save() {
        guard unsavedChanges > 0, let defaults else { return }
        unsavedChanges = 0
        if let data = try? JSONEncoder().encode(stats) { defaults.set(data, forKey: Self.storageKey) }
    }

    /// Forgets the taps, and doesn't touch what is stored (a reset in the app cleared that).
    func forgetInMemory() {
        stats = [:]
        unsavedChanges = 0
    }

    func reset() {
        forgetInMemory()
        defaults?.removeObject(forKey: Self.storageKey)
    }

    var learnedKeyCount: Int { stats.values.filter { $0.n >= Self.minimumTaps }.count }

    /// `learnedKeyCount > 0` without counting (checked on every touch).
    var hasLearnedKeys: Bool { stats.values.contains { $0.n >= Self.minimumTaps } }
}
