import CoreGraphics

// MARK: - Key flicks: the table

/// Apple's key flicks from the docked iPad keyboard (Settings › General › Keyboard › Enable Key Flicks): every letter
/// key carries a small character above its letter, and pulling the key down types it. Ported from Hex
/// (`KeyboardFlicks.swift` and `FullKeyboardEngine+Flicks.swift`, MIT; see THIRD_PARTY_NOTICES.md), which read the
/// rows off Apple's iPad mini keyboard (iPadOS 27.2 simulator, 2026-11-23):
///
/// - English and German: 1 to 0 over row 1, @ # $ & * ( ) ' " over row 2, % - + = / ; : over row 3.
/// - French (AZERTY): 1 to 0, @ # & " $ ( ! ) - *, and % _ + = / ;.
///
/// A keyboard extension can't read Apple's switch, so Aere has its own (`KeyFlickPreference`, Settings › Layout ›
/// Key Flicks). Only the letters page flicks: Aere's 123 page is the iPhone's, not the iPad's, so Apple's 123-page
/// flicks (€ over @ …) don't map onto it.
///
/// **Adding a layout:** add a case to `KeyFlickLayout` and its rows to `KeyFlicks.rows`: the letters of each row,
/// left to right as the keys are drawn, and the characters over them. Nothing else changes: the grid looks flicks up
/// by letter (`KeyFlicks.character(for:layout:)`), so the split layout's twice-drawn G and V get theirs too.
enum KeyFlickLayout: String, CaseIterable, Sendable {
    case qwerty
    case qwertz
    case azerty
}

enum KeyFlicks {
    /// One row: its letters (left to right) and the flick over each (same count, or fewer: the rest flick nothing).
    struct Row: Equatable, Sendable {
        let letters: [String]
        let flicks: [String]

        init(_ letters: String, _ flicks: [String]) {
            self.letters = letters.map(String.init)
            self.flicks = flicks
        }
    }

    private static let digits = "1234567890".map(String.init)
    private static let englishMiddle = ["@", "#", "$", "&", "*", "(", ")", "'", "\""]
    private static let englishBottom = ["%", "-", "+", "=", "/", ";", ":"]

    /// The letter rows of each layout with their flicks (Apple's iPad, as Hex measured it).
    static let rows: [KeyFlickLayout: [Row]] = [
        .qwerty: [Row("qwertyuiop", digits), Row("asdfghjkl", englishMiddle), Row("zxcvbnm", englishBottom)],
        .qwertz: [Row("qwertzuiop", digits), Row("asdfghjkl", englishMiddle), Row("yxcvbnm", englishBottom)],
        .azerty: [Row("azertyuiop", digits), Row("qsdfghjklm", ["@", "#", "&", "\"", "$", "(", "!", ")", "-", "*"]),
                  Row("wxcvbn", ["%", "_", "+", "=", "/", ";"])],
    ]

    private static let maps: [KeyFlickLayout: [String: String]] = rows.mapValues { rows in
        var map: [String: String] = [:]
        for row in rows {
            for (letter, flick) in zip(row.letters, row.flicks) { map[letter] = flick }
        }
        return map
    }

    /// The character over a letter key (any case), or nil.
    static func character(for letter: String, layout: KeyFlickLayout = .qwerty, includeDigits: Bool = true) -> String? {
        guard let flick = maps[layout]?[letter.lowercased()] else { return nil }
        if !includeDigits, flick.first?.isNumber == true { return nil }
        return flick
    }

    // MARK: Thresholds (Hex's, from Apple's iPad)

    /// A touch whose finger has gone more than this far down, and further down than across, is a pull (pt).
    static let engageSlop: CGFloat = 4
    /// No change below this pull (pt).
    static let start: CGFloat = 8
    /// Pull (pt) from `start` to the character in place.
    static let travel: CGFloat = 18
    /// Let go at or past this share of the way and the character goes in; short of it (or pulled back up), the letter.
    static let commitProgress: CGFloat = 0.5
    /// How far the path may lean sideways (|dx| / dy) and still be a pull rather than the start of a swipe.
    static let coneSlope: CGFloat = 0.6
    /// A straight pull deeper than this share of the row pitch reaches the key below: with swipe typing on, it is
    /// handed to the swipe decoder ("ok", "ed" are swiped straight down); short of it, it stays a flick.
    static let overPullRowShare: CGFloat = 0.85

    /// How far a pull of `dy` points down has brought the character, 0 to 1.
    static func progress(pull dy: CGFloat) -> CGFloat {
        min(1, max(0, (dy - start) / travel))
    }
}

// MARK: - Key flicks: one touch

/// The pull of one touch on a key that flicks. Pure geometry (no UIKit), so the grid's disambiguation against swipe
/// typing, long-press alternates, the key callout and rollover can be tested without touches.
///
/// - Engages once the finger has gone down more than `engageSlop` and further down than across.
/// - Once engaged, the touch keeps its key (Aere's keys never slide to a neighbour anyway) and its progress follows
///   the pull; pulled back up, progress returns to 0 and lifting types the letter.
/// - Long-press alternates are cancelled once the pull has begun (`progress > 0`), not at the first 4 pt, so a held
///   finger's jitter still opens the accents.
/// - `holdsOffSwipe`: while the path is a straight pull short of the key below, swipe typing waits; past it, or once
///   the path turns sideways, the grid's normal swipe check runs on the whole path (its points were kept).
struct KeyFlickGesture: Equatable {
    let character: String
    let start: CGPoint
    private(set) var isEngaged = false
    private(set) var progress: CGFloat = 0
    /// Set when the touch became something else (a swipe, the alternates): it never flicks again.
    private(set) var isCancelled = false

    init(character: String, start: CGPoint) {
        self.character = character
        self.start = start
    }

    /// Follows the finger. Returns true when the visible state changed (engaged, or progress moved).
    @discardableResult
    mutating func move(to point: CGPoint) -> Bool {
        guard !isCancelled else { return false }
        let dy = point.y - start.y
        let dx = abs(point.x - start.x)
        if !isEngaged {
            guard dy > KeyFlicks.engageSlop, dy > dx else { return false }
            isEngaged = true
        }
        let p = KeyFlicks.progress(pull: dy)
        guard p != progress else { return false }
        progress = p
        return true
    }

    /// The pull has begun: the long-press timer should stop.
    var stopsLongPress: Bool { isEngaged && progress > 0 }

    /// Lifting now types the flick character.
    var commits: Bool { isEngaged && !isCancelled && progress >= KeyFlicks.commitProgress }

    /// Whether the swipe check should wait at `point`: the path is still a straight pull above `overPull` points.
    func holdsOffSwipe(at point: CGPoint, overPull: CGFloat) -> Bool {
        guard isEngaged, !isCancelled else { return false }
        let dy = point.y - start.y
        let dx = abs(point.x - start.x)
        return dy > 0 && dx <= max(KeyFlicks.coneSlope * dy, KeyFlicks.engageSlop) && dy < overPull
    }

    mutating func cancel() {
        isCancelled = true
        isEngaged = false
        progress = 0
    }
}
