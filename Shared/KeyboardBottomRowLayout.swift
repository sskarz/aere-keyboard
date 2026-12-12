import CoreFoundation
import Foundation

// The user's bottom row (123, globe, emoji, space, ".", ",", return) and key height, edited in the app's
// Layout › Bottom Row page and drawn by the keyboard. Compiled into the app, the keyboard and the tests.
//
// Widths are in units of one letter-key pitch on Apple's 10-key top-row grid: a key of `units` wide is drawn
// `units × pitch − gap` wide, and the units of a row always add up to 10, so the row spans exactly the width
// of the letter rows. Stored as JSON under `AppGroupConfig.bottomRowLayout`; nil (never edited, or Reset)
// keeps the keyboard's built-in layout code path, which these defaults reproduce exactly.

/// A key the bottom row can hold.
enum BottomRowKey: String, Codable, CaseIterable, Hashable, Identifiable {
    case pageToggle = "123"
    case globe
    case emoji
    case space
    case period
    case comma
    case returnKey = "return"

    var id: String { rawValue }

    /// The row cannot work without it (the globe too, whenever iOS needs one: see `validated(needsGlobe:)`).
    var isAlwaysRequired: Bool {
        self == .pageToggle || self == .space || self == .returnKey
    }

    /// Narrowest width, in units.
    var minimumUnits: Double {
        switch self {
        case .space: return 3
        case .returnKey: return 1.5
        default: return 1
        }
    }

    /// The name the editor and VoiceOver use.
    var title: String {
        switch self {
        case .pageToggle: return "123"
        case .globe: return "Globe"
        case .emoji: return "Emoji"
        case .space: return "Space"
        case .period: return "Period"
        case .comma: return "Comma"
        case .returnKey: return "Return"
        }
    }

    /// Character typed by a punctuation key.
    var character: String? {
        switch self {
        case .period: return "."
        case .comma: return ","
        default: return nil
        }
    }
}

/// Key height presets. M is the native height of each width class; the others add or remove points from it.
enum KeyHeightPreset: String, Codable, CaseIterable, Identifiable {
    case small = "S"
    case medium = "M"
    case large = "L"
    case extraLarge = "XL"

    var id: String { rawValue }

    /// Points added to every key row's height (letters, numbers and symbols pages alike).
    var keyHeightOffset: Double {
        switch self {
        case .small: return -4
        case .medium: return 0
        case .large: return 5
        case .extraLarge: return 10
        }
    }

    var title: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .extraLarge: return "Extra Large"
        }
    }
}

struct BottomRowLayout: Equatable {
    struct Slot: Codable, Equatable {
        var kind: BottomRowKey
        var units: Double
    }

    static let currentVersion = 1
    /// Units in a full row.
    static let totalUnits: Double = 10
    /// Widths move in steps of this many units.
    static let step: Double = 0.5

    var version: Int = Self.currentVersion
    var keys: [Slot]
    var heightPreset: KeyHeightPreset = .medium

    init(keys: [Slot], heightPreset: KeyHeightPreset = .medium) {
        self.keys = keys
        self.heightPreset = heightPreset
    }

    var kinds: [BottomRowKey] { keys.map(\.kind) }

    func contains(_ kind: BottomRowKey) -> Bool { keys.contains { $0.kind == kind } }

    func units(of kind: BottomRowKey) -> Double? { keys.first { $0.kind == kind }?.units }

    // MARK: Defaults

    /// The keyboard's built-in row, exactly (see `NativeKeyboardGridView.computeStandardLayout`):
    /// - with a globe: 123 1 · 🌐 1 · 😊 1 · space 3.5 · "." 1 · return 2.5 (space 4.5 without the emoji key);
    /// - without (Face ID iPhones, where iOS draws its globe below the keyboard): 123 1.5 · 😊 1 · space 5 ·
    ///   return 2.5 (123 2.5 without the emoji key).
    static func defaults(hasGlobe: Bool, showEmojiKey: Bool = true) -> BottomRowLayout {
        if hasGlobe {
            var keys = [Slot(kind: .pageToggle, units: 1), Slot(kind: .globe, units: 1)]
            if showEmojiKey { keys.append(Slot(kind: .emoji, units: 1)) }
            keys += [Slot(kind: .space, units: showEmojiKey ? 3.5 : 4.5), Slot(kind: .period, units: 1),
                     Slot(kind: .returnKey, units: 2.5)]
            return BottomRowLayout(keys: keys)
        }
        if showEmojiKey {
            return BottomRowLayout(keys: [Slot(kind: .pageToggle, units: 1.5), Slot(kind: .emoji, units: 1),
                                          Slot(kind: .space, units: 5), Slot(kind: .returnKey, units: 2.5)])
        }
        return BottomRowLayout(keys: [Slot(kind: .pageToggle, units: 2.5), Slot(kind: .space, units: 5),
                                      Slot(kind: .returnKey, units: 2.5)])
    }

    /// The layout the editor starts from before anything was saved: what the keyboard shows today with the
    /// existing Emoji Key setting. The old Globe Key setting is not carried over: the globe now follows iOS
    /// (shown exactly when iOS asks for one), so `needsGlobe` decides.
    static func seeded(showEmojiKey: Bool, needsGlobe: Bool) -> BottomRowLayout {
        defaults(hasGlobe: needsGlobe, showEmojiKey: showEmojiKey)
    }

    // MARK: Validation

    /// A row the keyboard can draw: unknown keys and duplicates dropped, the required keys (and the globe when
    /// iOS needs one, App Review guideline 4.4.1) put back, widths snapped to 0.5 units and clamped to each
    /// key's minimum, and the total brought to 10 units (space takes any leftover, then gives first).
    func validated(needsGlobe: Bool) -> BottomRowLayout {
        var seen = Set<BottomRowKey>()
        var slots: [Slot] = []
        // The globe follows iOS: drawn exactly when iOS doesn't draw its own below the keyboard. A row saved where
        // it was needed keeps its position for when it is needed again, but doesn't show it otherwise.
        for slot in keys where (needsGlobe || slot.kind != .globe) && seen.insert(slot.kind).inserted {
            let units = slot.units.isFinite ? slot.units : slot.kind.minimumUnits
            let snapped = (units / Self.step).rounded() * Self.step
            slots.append(Slot(kind: slot.kind, units: max(slot.kind.minimumUnits, snapped)))
        }

        func insert(_ kind: BottomRowKey, at index: Int) {
            slots.insert(Slot(kind: kind, units: kind.minimumUnits), at: min(max(0, index), slots.count))
        }
        if !seen.contains(.pageToggle) { insert(.pageToggle, at: 0) }
        if !seen.contains(.returnKey) { insert(.returnKey, at: slots.count) }
        if needsGlobe && !seen.contains(.globe) {
            let after = slots.firstIndex { $0.kind == .pageToggle }.map { $0 + 1 } ?? 0
            insert(.globe, at: after)
        }
        if !seen.contains(.space) {
            let before = slots.firstIndex { $0.kind == .period || $0.kind == .returnKey } ?? slots.count
            insert(.space, at: before)
        }

        var layout = BottomRowLayout(keys: slots, heightPreset: heightPreset)
        layout.balance()
        return layout
    }

    /// Brings the total to exactly 10 units: the space bar absorbs the difference, and when it is already as
    /// narrow as it goes the widest other keys shrink, half a unit at a time.
    mutating func balance() {
        guard let spaceIndex = keys.firstIndex(where: { $0.kind == .space }) else { return }
        var excess = keys.reduce(0) { $0 + $1.units } - Self.totalUnits
        if excess < 0 {
            keys[spaceIndex].units -= excess
            return
        }
        let fromSpace = min(excess, keys[spaceIndex].units - BottomRowKey.space.minimumUnits)
        keys[spaceIndex].units -= fromSpace
        excess -= fromSpace
        while excess > 0.001 {
            let candidates = keys.indices.filter { keys[$0].units - Self.step >= keys[$0].kind.minimumUnits - 0.001 }
            guard let widest = candidates.max(by: { keys[$0].units < keys[$1].units }) else { break }
            keys[widest].units -= Self.step
            excess -= Self.step
        }
        // More keys than fit at their minimums cannot happen with seven kinds (their minimums add up to 9.5).
    }

    var isBalanced: Bool { abs(keys.reduce(0) { $0 + $1.units } - Self.totalUnits) < 0.001 }

    /// The keys shown on the numbers and symbols pages: the comma is a letters-page key, and its units go to
    /// the space bar there.
    func forNonLetterPages() -> BottomRowLayout {
        guard let comma = keys.firstIndex(where: { $0.kind == .comma }) else { return self }
        var copy = self
        let units = copy.keys.remove(at: comma).units
        if let space = copy.keys.firstIndex(where: { $0.kind == .space }) { copy.keys[space].units += units }
        return copy
    }

    // MARK: Editing (the app's Bottom Row page)

    /// Keys that may be added or removed. Not the globe: it follows iOS (see `validated(needsGlobe:)`).
    static let optionalKeys: [BottomRowKey] = [.emoji, .comma, .period]

    static func isRemovable(_ kind: BottomRowKey) -> Bool {
        optionalKeys.contains(kind)
    }

    /// Whether a new one-unit key fits (some key, the space bar first, can give a unit).
    var canAddKey: Bool {
        keys.reduce(0) { $0 + ($1.units - $1.kind.minimumUnits) } >= 1 - 0.001
    }

    /// Adds an optional key one unit wide where people expect it (emoji after the globe or 123, comma before the
    /// space bar, period after it), taking the unit from the space bar first.
    @discardableResult
    mutating func add(_ kind: BottomRowKey) -> Bool {
        guard Self.isRemovable(kind), !contains(kind), canAddKey else { return false }
        let index: Int
        switch kind {
        case .emoji:
            index = (keys.firstIndex { $0.kind == .globe } ?? keys.firstIndex { $0.kind == .pageToggle } ?? -1) + 1
        case .comma:
            index = keys.firstIndex { $0.kind == .space } ?? keys.count
        case .period:
            index = (keys.firstIndex { $0.kind == .space } ?? keys.count - 1) + 1
        default:
            index = keys.count
        }
        keys.insert(Slot(kind: kind, units: 1), at: min(index, keys.count))
        balance()
        return true
    }

    /// Removes an optional key; its width goes to the space bar.
    @discardableResult
    mutating func remove(_ kind: BottomRowKey) -> Bool {
        guard Self.isRemovable(kind), let index = keys.firstIndex(where: { $0.kind == kind }) else {
            return false
        }
        keys.remove(at: index)
        balance()
        return true
    }

    /// Moves the key at `from` to position `to` (in the row after the move).
    mutating func move(from: Int, to: Int) {
        guard keys.indices.contains(from) else { return }
        let target = min(max(0, to), keys.count - 1)
        guard target != from else { return }
        let slot = keys.remove(at: from)
        keys.insert(slot, at: target)
    }

    /// Moves the edge between key `index` and key `index + 1` by `delta` units (positive = right: the left key
    /// grows), in 0.5-unit steps, as far as both keys' minimums allow. Returns the delta applied.
    @discardableResult
    mutating func moveEdge(after index: Int, by delta: Double) -> Double {
        guard keys.indices.contains(index), keys.indices.contains(index + 1) else { return 0 }
        var d = (delta / Self.step).rounded() * Self.step
        let left = keys[index], right = keys[index + 1]
        d = min(d, right.units - right.kind.minimumUnits)
        d = max(d, -(left.units - left.kind.minimumUnits))
        guard abs(d) >= Self.step - 0.001 else { return 0 }
        keys[index].units += d
        keys[index + 1].units -= d
        return d
    }

    /// Makes `kind` half a unit wider (`steps` > 0) or narrower, trading with the space bar (or, for the space
    /// bar itself, with its widest neighbour). Returns whether anything changed.
    @discardableResult
    mutating func resize(_ kind: BottomRowKey, steps: Int) -> Bool {
        guard steps != 0, let index = keys.firstIndex(where: { $0.kind == kind }) else { return false }
        let delta = Double(steps) * Self.step
        let others = keys.indices.filter { $0 != index }
        let current = keys
        let canGive = { (i: Int) in current[i].units - abs(delta) >= current[i].kind.minimumUnits - 0.001 }
        let space = keys.firstIndex { $0.kind == .space }
        let partner: Int?
        if delta > 0 {
            // Growing: the space bar gives first, then the widest key that can.
            if kind != .space, let space, canGive(space) {
                partner = space
            } else {
                partner = others.filter(canGive).max { keys[$0].units < keys[$1].units }
            }
        } else {
            // Shrinking: the space bar takes the width (the space bar itself gives it to the narrowest key).
            partner = kind == .space ? others.min { keys[$0].units < keys[$1].units } : space
        }
        guard let partner else { return false }
        let grown = keys[index].units + delta
        let shrunk = keys[partner].units - delta
        guard grown >= keys[index].kind.minimumUnits - 0.001, shrunk >= keys[partner].kind.minimumUnits - 0.001 else {
            return false
        }
        keys[index].units = grown
        keys[partner].units = shrunk
        return true
    }
}

// MARK: - Codable (lossy: a key a newer version added is skipped, never fatal)

extension BottomRowLayout: Codable {
    private enum CodingKeys: String, CodingKey { case version, keys, heightPreset }

    private struct RawSlot: Decodable {
        var kind: String
        var units: Double
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decode(Int.self, forKey: .version)) ?? Self.currentVersion
        let raw = (try? container.decode([RawSlot].self, forKey: .keys)) ?? []
        keys = raw.compactMap { slot in BottomRowKey(rawValue: slot.kind).map { Slot(kind: $0, units: slot.units) } }
        heightPreset = (try? container.decode(String.self, forKey: .heightPreset)).flatMap(KeyHeightPreset.init(rawValue:)) ?? .medium
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(keys, forKey: .keys)
        try container.encode(heightPreset.rawValue, forKey: .heightPreset)
    }

    func encoded() -> Data? { try? JSONEncoder().encode(self) }

    static func decode(_ data: Data) -> BottomRowLayout? { try? JSONDecoder().decode(BottomRowLayout.self, from: data) }
}

// MARK: - Change notification

enum BottomRowLayoutNotification {
    /// Posted by the app after it saves a new layout, so a keyboard on screen (the app's own Try It field)
    /// redraws at once instead of on its next appearance.
    static let name = "com.sanskarthapa.aere.layoutChanged"

    static func post() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(name as CFString), nil, nil, true)
    }
}
