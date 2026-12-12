import UIKit

// Vertical moves for the space-bar trackpad.
//
// A keyboard can only move the host's cursor by a character offset (`adjustTextPosition(byCharacterOffset:)`). It has
// no line geometry and no "move up" call. So a vertical step is computed here, from the text around the cursor that
// the host showed, as a character offset.
//
// Units: lines and columns are counted in `Character`s (an emoji is one column), but the offset sent to the host is in
// UTF-16 code units, which is what UIKit text views count (`hostOffset`). Measured in the simulator (the Try It
// field): an offset of -8 from the end of eight emoji moved the cursor back four emoji, not eight.
//
// - Hard lines (`\n`) are exact: the same column on the line above / below, clamped to its length.
// - A hard line longer than `wrapColumns` is split into estimated visual lines by a greedy word wrap, so a vertical
//   drag inside one long paragraph moves about one line on screen instead of jumping to the paragraph's ends.
//   `wrapColumns` comes from the keyboard's width (about the host's on iPhone) and the body font
//   (`estimatedWrapColumns`). It is an estimate: checked against TextKit (TrackpadVerticalTests), a step lands on
//   the right visual line about 95% of the time when the host's text is about as wide as the keyboard, and about 60%
//   in a narrow host (a Messages bubble), where it can move a line and a half.
// - Past the first / last known line the cursor goes to the start / end of the known text. Hosts show only the
//   paragraphs around the cursor, so the step then waits for the host to show the next one and finishes there
//   (`TrackpadTextMap.continuePendingStep`); at the start / end of the document it stays put.
// - The column is kept as a sticky goal across consecutive vertical steps (like a text editor); a horizontal move
//   resets it.

enum TrackpadLineNavigator {
    /// One line of the known text: `[start, end)`, without its `\n`. `isHardLineEnd`: the last piece of a hard line
    /// (the cursor may sit at `end`); a soft-wrapped piece before it can't (that position is the next piece's start).
    struct Line: Equatable {
        let start: Int
        let end: Int
        let isHardLineEnd: Bool

        var maxColumn: Int { isHardLineEnd ? end - start : max(0, end - start - 1) }

        func contains(_ cursor: Int) -> Bool {
            cursor >= start && (cursor < end || (isHardLineEnd && cursor == end))
        }
    }

    /// The lines of `text`: hard lines split at `\n`, each wrapped at `wrapColumns` characters (nil: no wrap).
    static func lines(of text: [Character], wrapColumns: Int?) -> [Line] {
        var result: [Line] = []
        var lineStart = 0
        for i in 0...text.count where i == text.count || text[i].isNewline {
            appendWrapped(text, from: lineStart, to: i, wrapColumns: wrapColumns, into: &result)
            lineStart = i + 1
        }
        return result
    }

    /// Greedy word wrap of `text[start..<end]` (what TextKit does with `.byWordWrapping`): break after the last
    /// space that fits (a space at the limit hangs off the line's end), or mid-word when one word is too long.
    private static func appendWrapped(_ text: [Character], from start: Int, to end: Int, wrapColumns: Int?,
                                      into result: inout [Line]) {
        var s = start
        if let width = wrapColumns, width > 0 {
            while end - s > width {
                var brk = s + width
                var i = s + width
                while i > s {
                    if text[i].isWhitespace { brk = i + 1; break }
                    i -= 1
                }
                result.append(Line(start: s, end: brk, isHardLineEnd: false))
                s = brk
            }
        }
        result.append(Line(start: s, end: end, isHardLineEnd: true))
    }

    /// Moves `cursor` by `lines` lines in `text` (negative: up), keeping `goalColumn` (nil: the cursor's column).
    /// The result stays within `0...text.count`; `overflow` is how many lines past the first / last line the move
    /// wanted to go (negative: above), when it stopped at the start / end of the text instead.
    static func move(in text: [Character], cursor: Int, lines delta: Int, goalColumn: Int?,
                     wrapColumns: Int?) -> (cursor: Int, goalColumn: Int, overflow: Int) {
        let cursor = min(max(cursor, 0), text.count)
        let all = lines(of: text, wrapColumns: wrapColumns)
        let index = all.firstIndex { $0.contains(cursor) } ?? (all.count - 1)
        let goal = goalColumn ?? (cursor - all[index].start)
        guard delta != 0 else { return (cursor, goal, 0) }
        let target = index + delta
        if target < 0 { return (0, goal, target) }
        if target >= all.count { return (text.count, goal, target - (all.count - 1)) }
        let line = all[target]
        return (line.start + min(goal, line.maxColumn), goal, 0)
    }

    /// The position at `goalColumn` on the line that holds `cursor` (clamped to the line's length).
    static func goalPosition(in text: [Character], cursor: Int, goalColumn: Int, wrapColumns: Int?) -> Int {
        let all = lines(of: text, wrapColumns: wrapColumns)
        let line = all.first { $0.contains(cursor) } ?? all[all.count - 1]
        return line.start + min(goalColumn, line.maxColumn)
    }

    /// The offset that moves a UIKit host's cursor from character `from` to character `to` of `text`: the UTF-16
    /// length of the characters in between, negative going left.
    static func hostOffset(in text: [Character], from: Int, to: Int) -> Int {
        let lo = max(0, min(from, to)), hi = min(text.count, max(from, to))
        guard lo < hi else { return 0 }
        let units = text[lo..<hi].reduce(0) { $0 + $1.utf16.count }
        return to > from ? units : -units
    }

    // MARK: Soft-wrap estimate

    /// How many characters fit on one visual line of a host text view `lineWidth` points wide, for text whose
    /// average character is `averageCharacterWidth` points.
    static func estimatedWrapColumns(lineWidth: CGFloat, averageCharacterWidth: CGFloat) -> Int? {
        guard lineWidth > 0, averageCharacterWidth > 0 else { return nil }
        let columns = Int((lineWidth / averageCharacterWidth).rounded(.down))
        return columns >= 8 ? columns : nil
    }

    /// The host's text is assumed to span the keyboard's width less this inset on each side (system text views,
    /// Notes, Mail: 16 to 20 pt of margin; the text container adds 5 pt of line-fragment padding).
    static let assumedHostTextInset: CGFloat = 20

    /// Ordinary English prose, for the body font's average character width (letters, spaces and punctuation in
    /// their usual mix, so the estimate matches how real sentences wrap).
    static let averageWidthSample = "When you get a chance, could you send me the notes from this morning? "
        + "I think we agreed to move the launch to Thursday, but I want to check the time first."

    private static var cachedColumns: (width: CGFloat, category: UIContentSizeCategory, columns: Int?)?

    /// The wrap estimate for a keyboard `keyboardWidth` wide, with the body font at `category` (Dynamic Type).
    static func estimatedWrapColumns(keyboardWidth: CGFloat, category: UIContentSizeCategory) -> Int? {
        if let cached = cachedColumns, cached.width == keyboardWidth, cached.category == category {
            return cached.columns
        }
        let font = UIFont.preferredFont(forTextStyle: .body,
                                        compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        let sampleWidth = (averageWidthSample as NSString).size(withAttributes: [.font: font]).width
        let average = sampleWidth / CGFloat(averageWidthSample.count)
        let columns = estimatedWrapColumns(lineWidth: keyboardWidth - 2 * assumedHostTextInset,
                                           averageCharacterWidth: average)
        cachedColumns = (keyboardWidth, category, columns)
        return columns
    }
}

// MARK: - What the trackpad knows of the text

/// The text around the cursor that the keyboard knows during one trackpad drag, and where the cursor is in it.
///
/// It starts from the host's text when the drag begins and follows every move the keyboard sends, so it stays right
/// while the host's `documentContextBefore/AfterInput` lags behind an adjust. Before each vertical step it reads the
/// host again and, when the host's text lines up with it (the host caught up), adds what the host shows beyond it.
///
/// UIKit hosts show only the paragraphs around the cursor (measured in the simulator's Try It field: mid-paragraph,
/// the text before the cursor starts at the paragraph's start and the text after it stops at the paragraph's end;
/// at a paragraph's start the text before can be just "\n"). So a step often reaches the edge of what is known; it
/// stops there and finishes once the host shows more (`continuePendingStep`).
struct TrackpadTextMap: Equatable {
    /// Known text; `cursor` indexes into it (in `Character`s).
    private(set) var known: [Character]
    private(set) var cursor: Int
    private(set) var goalColumn: Int?
    /// Lines still to go after the last step stopped at the start / end of the known text.
    private(set) var pendingLines = 0
    /// The last step landed on the first known line (whose start, so its columns, may not be known yet) or past the
    /// known end of the last one: put the cursor at the goal column once the host shows that line.
    private(set) var pendingAlign = false
    /// A `.probe` step was sent and the host hasn't shown what it stepped over yet.
    private(set) var isProbing = false
    /// A horizontal move left the known text or landed inside a character (a host offset is in UTF-16 units), or a
    /// probe stepped past it: where the cursor is must come from the host again.
    private(set) var needsResync = false

    init(before: String, after: String) {
        known = Array(before) + Array(after)
        cursor = before.count
    }

    var isCursorInKnownText: Bool { cursor >= 0 && cursor <= known.count }

    /// The known text before / after the cursor (nil when the map can't place the cursor).
    var contextAroundCursor: (before: String, after: String)? {
        guard !needsResync, isCursorInKnownText else { return nil }
        return (String(known[..<cursor]), String(known[cursor...]))
    }

    /// Whether a follow-up check is due (`continuePendingStep`).
    var hasPendingStep: Bool { pendingLines != 0 || pendingAlign }

    /// The keyboard moved the cursor sideways by `hostOffset` (as sent to the host: UTF-16 units). The next vertical
    /// step starts a new column.
    mutating func didMoveHorizontally(by hostOffset: Int) {
        goalColumn = nil
        pendingLines = 0
        pendingAlign = false
        if isProbing { isProbing = false; needsResync = true }
        guard !needsResync, isCursorInKnownText else { needsResync = true; return }
        var remaining = hostOffset, c = cursor
        while remaining > 0 {
            guard c < known.count else { needsResync = true; return }
            remaining -= known[c].utf16.count
            c += 1
        }
        while remaining < 0 {
            guard c > 0 else { needsResync = true; return }
            c -= 1
            remaining += known[c].utf16.count
        }
        guard remaining == 0 else { needsResync = true; return } // inside an emoji or a composed character
        cursor = c
    }

    /// The keyboard moved the cursor by `characters` in a vertical step computed elsewhere (a two-thumb selection).
    mutating func didMoveVertically(byCharacters characters: Int) {
        cursor += characters
        if !isCursorInKnownText { needsResync = true }
    }

    /// Brings in what the host shows around its cursor, and returns whether it lines up with the known text.
    /// - Normally it is merged only where it agrees with the known text (a host still behind an adjust shows the old
    ///   position, which doesn't line up, so it is ignored until it catches up): the map keeps following its own moves.
    ///   When the host's text only touches the known text (nothing in common to compare), it is taken only once the
    ///   host has had time to catch up (`hostSettled`).
    /// - After a horizontal move past the known text the map can't place the cursor (the host may have stopped it at
    ///   the document's start or end), so it starts over from the host's text, once `hostSettled`.
    @discardableResult
    mutating func reconcile(hostBefore: String?, hostAfter: String?, hostSettled: Bool) -> Bool {
        let hostBefore = Array(hostBefore ?? ""), hostAfter = Array(hostAfter ?? "")
        if needsResync {
            guard hostSettled else { return false }
            known = hostBefore + hostAfter
            cursor = hostBefore.count
            needsResync = false
            isProbing = false
            return true
        }
        let host = hostBefore + hostAfter
        let hostStart = cursor - hostBefore.count
        let hostEnd = hostStart + host.count
        let overlap = max(0, hostStart)..<min(known.count, hostEnd)
        for i in overlap where known[i] != host[i - hostStart] {
            return false // The host hasn't caught up (or the text changed): keep what the keyboard knows.
        }
        guard !overlap.isEmpty || hostSettled else { return false }
        guard hostStart < 0 || hostEnd > known.count else { return true } // nothing new
        var merged: [Character] = []
        merged.reserveCapacity(max(hostEnd, known.count) - min(hostStart, 0))
        if hostStart < 0 { merged += host[0..<(-hostStart)] }
        merged += known
        if hostEnd > known.count { merged += host[(host.count - (hostEnd - known.count))...] }
        known = merged
        cursor -= min(hostStart, 0)
        return true
    }

    /// One vertical step of `lines` lines (negative: up). Returns the offset to send to the host, in UTF-16 units
    /// (0: no move).
    mutating func moveVertically(lines: Int, wrapColumns: Int?) -> Int {
        pendingLines = 0
        pendingAlign = false
        if isProbing { isProbing = false } // still `needsResync`: the next steps wait for the host
        guard lines != 0, !needsResync, isCursorInKnownText else { return 0 }
        return moveKeepingGoal(lines: lines, wrapColumns: wrapColumns)
    }

    private mutating func moveKeepingGoal(lines: Int, wrapColumns: Int?) -> Int {
        let result = TrackpadLineNavigator.move(in: known, cursor: cursor, lines: lines, goalColumn: goalColumn,
                                                wrapColumns: wrapColumns)
        goalColumn = result.goalColumn
        pendingLines = result.overflow
        if result.overflow == 0 { pendingAlign = needsAlign(at: result.cursor, wrapColumns: wrapColumns) }
        let offset = TrackpadLineNavigator.hostOffset(in: known, from: cursor, to: result.cursor)
        cursor = result.cursor
        return offset
    }

    /// Landed on the first known line (it may start before the known text), or at the known end of the last one
    /// short of the goal column (it may go on after it).
    private func needsAlign(at position: Int, wrapColumns: Int?) -> Bool {
        let all = TrackpadLineNavigator.lines(of: known, wrapColumns: wrapColumns)
        guard let index = all.firstIndex(where: { $0.contains(position) }) else { return false }
        if index == 0 { return true }
        return index == all.count - 1 && position == known.count && (goalColumn ?? 0) > all[index].maxColumn
    }

    /// What to do next about a step that stopped at the edge of the known text.
    enum Continuation: Equatable {
        /// Send this offset (the step goes on into text the host now shows).
        case move(Int)
        /// Send +1: step over what follows the known end (see `continuePendingStep`).
        case probe
        /// Ask again shortly: the host hasn't shown anything new yet.
        case wait
        /// Nothing more to do.
        case done
    }

    /// Finishes a step that stopped at the edge of the known text, from what the host shows now.
    ///
    /// - Up: at the start of a paragraph the host shows text before it, so the known text grows and the step goes on
    ///   to the line above. Landing on that line, whose start may not be known yet, the cursor waits at its end and
    ///   moves to the goal column once the host has shown the line (`pendingAlign`).
    /// - Down: the host's text after the cursor stops at the end of the paragraph (at the end of a line
    ///   `documentContextAfterInput` is nil even with lines below). So the only thing past the known end is a line
    ///   break or the end of the document: step over it (`.probe`, one character), and if the host then shows a line
    ///   break before the cursor, finish the step on that line at the goal column. If the host didn't move (the end of
    ///   the document) the cursor stays at the end.
    mutating func continuePendingStep(hostBefore: String?, hostAfter: String?, hostSettled: Bool,
                                      wrapColumns: Int?) -> Continuation {
        guard hasPendingStep else { return .done }
        let hb = Array(hostBefore ?? ""), ha = Array(hostAfter ?? "")
        if isProbing {
            let before = Array(known[..<min(max(cursor, 0), known.count)])
            if let last = hb.last, last.isNewline, Self.suffixCompatible(Array(hb.dropLast()), before) {
                // Stepped over a line break: the cursor starts the next line.
                let head = hb.count - 1 > before.count ? Array(hb.dropLast()) : before
                known = head + [last] + ha
                cursor = head.count + 1
                isProbing = false
                needsResync = false
                let remaining = pendingLines - 1
                pendingLines = 0
                if remaining != 0 { return .move(moveKeepingGoal(lines: remaining, wrapColumns: wrapColumns)) }
                return .move(align(wrapColumns: wrapColumns))
            }
            guard hostSettled else { return .wait }
            // No line break: the end of the document (the host didn't move), or more of a long paragraph.
            known = hb + ha
            cursor = hb.count
            isProbing = false
            needsResync = false
            guard !ha.isEmpty else {
                pendingLines = 0
                pendingAlign = false
                return .done
            }
            return .move(moveKeepingGoal(lines: pendingLines, wrapColumns: wrapColumns))
        }
        guard !needsResync else { return .done }
        let consistent = reconcile(hostBefore: hostBefore, hostAfter: hostAfter, hostSettled: hostSettled)
        if pendingLines == 0 {
            // `pendingAlign`: once the host's view of this line lines up, go to the goal column.
            guard consistent else { return hostSettled ? .done : .wait }
            pendingAlign = false
            return .move(align(wrapColumns: wrapColumns))
        }
        let grew = pendingLines < 0 ? cursor > 0 : cursor < known.count
        if grew { return .move(moveKeepingGoal(lines: pendingLines, wrapColumns: wrapColumns)) }
        if pendingLines > 0 {
            isProbing = true
            needsResync = true // the cursor is one character past what is known until the host shows it
            return .probe
        }
        guard hostSettled else { return .wait }
        pendingLines = 0 // the start of the document
        return .done
    }

    /// Moves to the goal column on the cursor's line. Returns the offset to send.
    private mutating func align(wrapColumns: Int?) -> Int {
        let target = TrackpadLineNavigator.goalPosition(in: known, cursor: cursor, goalColumn: goalColumn ?? 0,
                                                        wrapColumns: wrapColumns)
        pendingAlign = false
        let offset = TrackpadLineNavigator.hostOffset(in: known, from: cursor, to: target)
        cursor = target
        return offset
    }

    /// Another step the same way while one is still waiting at the edge: it goes on from where that one ends.
    mutating func queuePendingLines(_ lines: Int) {
        pendingLines += lines
    }

    /// One is the end of the other (two views of the same text, cut at different places).
    private static func suffixCompatible(_ a: [Character], _ b: [Character]) -> Bool {
        a.count <= b.count ? b.suffix(a.count).elementsEqual(a) : a.suffix(b.count).elementsEqual(b)
    }
}

extension TextSelection {
    /// The selection's moving end after a vertical step of `lines` lines, bounded by the text the host showed when
    /// the selection began. Updates `goalColumn`; returns the new `offset`.
    mutating func verticalOffset(lines: Int, wrapColumns: Int?) -> Int {
        let text = Array(before) + Array(after)
        let anchor = before.count
        let result = TrackpadLineNavigator.move(in: text, cursor: anchor + offset, lines: lines,
                                                goalColumn: goalColumn, wrapColumns: wrapColumns)
        goalColumn = result.goalColumn
        return result.cursor - anchor
    }

    /// The host offset (UTF-16 units) that moves the selection's end from `offset` to `newOffset` (in characters).
    func hostOffset(from offset: Int, to newOffset: Int) -> Int {
        TrackpadLineNavigator.hostOffset(in: Array(before) + Array(after), from: before.count + offset,
                                         to: before.count + newOffset)
    }
}

// MARK: - The drag

/// Turns a space-bar trackpad drag into horizontal (character) and vertical (line) steps.
///
/// One axis moves at a time, chosen by which way the finger mostly went over the last `axisWindow` points of travel
/// (it has to beat the other by `dominance`; a diagonal stretch keeps the current axis). Drift along the other axis
/// is dropped, so a sideways drag doesn't wander between lines and a vertical one doesn't creep along the line.
/// Until the drag is clearly vertical it moves horizontally exactly as before (one step per `stepWidth`).
struct TrackpadDragTracker {
    enum Axis: Equatable { case undecided, horizontal, vertical }

    static let stepWidth: CGFloat = 8.5
    /// Larger than a character: about one text line per step, with room for a few steps below the space bar.
    static let stepHeight: CGFloat = 18
    static let axisWindow: CGFloat = 12
    static let dominance: CGFloat = 1.5

    private(set) var axis: Axis = .undecided
    private var anchor: CGPoint
    private var last: CGPoint
    private var windowStart: CGPoint
    private var windowTravel: CGSize = .zero

    init(at point: CGPoint) {
        anchor = point
        last = point
        windowStart = point
    }

    /// The finger moved to `point`: the character steps (positive: right) and line steps (positive: down) to make.
    mutating func move(to point: CGPoint) -> (columns: Int, lines: Int) {
        windowTravel.width += abs(point.x - last.x)
        windowTravel.height += abs(point.y - last.y)
        last = point
        if windowTravel.width + windowTravel.height >= Self.axisWindow {
            if windowTravel.height > windowTravel.width * Self.dominance, axis != .vertical {
                axis = .vertical
                anchor.y = windowStart.y // this stretch's vertical travel counts
            } else if windowTravel.width > windowTravel.height * Self.dominance, axis != .horizontal {
                // Back from vertical: this stretch's sideways travel counts. (Undecided already moved sideways.)
                if axis == .vertical { anchor.x = windowStart.x }
                axis = .horizontal
            }
            windowStart = point
            windowTravel = .zero
        }
        if axis == .vertical {
            anchor.x = point.x
            let lines = Int((point.y - anchor.y) / Self.stepHeight)
            anchor.y += CGFloat(lines) * Self.stepHeight
            return (0, lines)
        }
        anchor.y = point.y
        let columns = Int((point.x - anchor.x) / Self.stepWidth)
        anchor.x += CGFloat(columns) * Self.stepWidth
        return (columns, 0)
    }
}
