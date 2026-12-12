import UIKit
import XCTest

/// Vertical moves for the space-bar trackpad: the line math (`TrackpadLineNavigator`), what the trackpad knows of
/// the text (`TrackpadTextMap`), the drag's axis handling (`TrackpadDragTracker`) and the view model.
@MainActor
final class TrackpadVerticalTests: XCTestCase {
    private typealias Nav = TrackpadLineNavigator

    /// Index of `marker` ("|") in `s`, and `s` without it: "ab|c" -> ("abc", 2). In `Character`s.
    private func split(_ s: String) -> (text: [Character], cursor: Int) {
        let chars = Array(s)
        let i = chars.firstIndex(of: "|")!
        var text = chars
        text.remove(at: i)
        return (text, i)
    }

    /// Moves step by step (`steps` lines each, one call per element), keeping the goal column, like a drag does.
    private func walk(_ marked: String, _ steps: [Int], wrap: Int? = nil) -> [Int] {
        var (text, cursor) = split(marked)
        var goal: Int?
        var out: [Int] = []
        for step in steps {
            let r = Nav.move(in: text, cursor: cursor, lines: step, goalColumn: goal, wrapColumns: wrap)
            cursor = r.cursor
            goal = r.goalColumn
            out.append(cursor)
        }
        return out
    }

    // MARK: Hard lines

    func testSameColumnOnTheNextAndPreviousLine() {
        // "hello wo|rld" / "second line" / "third"
        let marked = "hello wo|rld\nsecond line\nthird"
        // down: "second l|ine" (12 + 8 = 20), down: "third" is 5 long -> its end (24 + 5 = 29)
        XCTAssertEqual(walk(marked, [1, 1]), [20, 29])
        // up from line 1 col 8 goes to the start of the text (first line)
        XCTAssertEqual(walk(marked, [-1]), [0])
    }

    func testColumnIsClampedToAShortLine() {
        let marked = "a long first line\nhi\nanother long line|"
        // up: "hi" is 2 long -> its end (18 + 2); up again: col 17 -> end of the first line (17)
        XCTAssertEqual(walk(marked, [-1, -1]), [20, 17])
    }

    func testGoalColumnSticksThroughAShortLine() {
        let marked = "0123456789\nab\n0123456|789"
        // up -> end of "ab" (13), up -> col 7 on line 1 (7), down -> "ab" end (13), down -> col 7 on line 3 (21)
        XCTAssertEqual(walk(marked, [-1, -1, 1, 1]), [13, 7, 13, 21])
    }

    func testFirstAndLastLineGoToTheStartAndEnd() {
        XCTAssertEqual(walk("ab|c\ndef", [-1]), [0])
        XCTAssertEqual(walk("abc\nd|ef", [1]), [7])
        // Already there: nothing moves.
        XCTAssertEqual(walk("|abc", [-1]), [0])
        XCTAssertEqual(walk("abc|", [1]), [3])
        // The goal column survives a stop at the start: down from there lands on column 2 of the next line.
        XCTAssertEqual(walk("ab|cdef\nxyz12345", [-1, 1]), [0, 9])
    }

    func testSeveralLinesInOneStep() {
        let marked = "aaaa\nbbbb\ncccc\ndd|dd"
        XCTAssertEqual(walk(marked, [-2]), [7])
        XCTAssertEqual(walk(marked, [-3]), [2])
        XCTAssertEqual(walk(marked, [-9]), [0])
    }

    func testEmptyLinesAndNewlineOnlyText() {
        // a b c \n \n \n d e f: lines [0,3) [4,4) [5,5) [6,9)
        XCTAssertEqual(walk("abc\n\n\ndef|", [-1, -1, -1, 1, 1, 1]), [5, 4, 3, 4, 5, 9])
        XCTAssertEqual(walk("\n\n|", [-1, -1, -1]), [1, 0, 0])
        XCTAssertEqual(walk("|\n", [1, 1]), [1, 1])
        XCTAssertEqual(walk("|", [-1, 1]), [0, 0])
        // A trailing newline: the cursor on the empty last line goes up to the line above.
        XCTAssertEqual(walk("abc\n|", [-1]), [0])
        XCTAssertEqual(walk("abc|\n", [1]), [4])
    }

    func testCRLFIsOneNewline() {
        // "\r\n" is one Character (and what a host counts as one).
        XCTAssertEqual(walk("ab\r\ncd|", [-1]), [2])
        XCTAssertEqual(walk("a|b\r\ncd", [1]), [4])
    }

    func testEmojiAndComposedCharactersCountAsOneCharacter() {
        // Same unit as the horizontal trackpad and the selection (`String.count`): a skin-toned thumbs up, a family,
        // a flag and an e with a combining accent are one step each.
        let marked = "👍🏽 ok\nab👨‍👩‍👧|c\ne\u{301}🇳🇵x"
        let (text, cursor) = split(marked)
        XCTAssertEqual(text.count, 13)
        XCTAssertEqual(cursor, 8)
        // up: col 3 on "👍🏽 ok" -> after "o" (index 3); down twice -> col 3 on "é🇳🇵x" (index 13)
        XCTAssertEqual(walk(marked, [-1, 1, 1]), [3, 8, 13])
    }

    func testHostOffsetIsInUTF16Units() {
        // UIKit counts `adjustTextPosition` in UTF-16 units: a skin-toned thumbs up is 4, the family 8, a flag 4,
        // e + combining accent 2.
        var map = TrackpadTextMap(before: "👍🏽 ok\nab👨‍👩‍👧", after: "c\ne\u{301}🇳🇵x")
        XCTAssertEqual(map.moveVertically(lines: -1, wrapColumns: nil), -12) // "k", "\n", "a", "b", the family
        XCTAssertEqual(map.contextAroundCursor?.before, "👍🏽 o")
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 12)
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 9) // "c", "\n", "é", the flag, "x"
        // Horizontal steps arrive in host units: one unit over "x" is one character; two units into the flag is
        // inside it, so the map waits for the host before the next vertical step.
        map.didMoveHorizontally(by: -1)
        XCTAssertEqual(map.contextAroundCursor?.after, "x")
        map.didMoveHorizontally(by: -2)
        XCTAssertTrue(map.needsResync)
        XCTAssertEqual(map.moveVertically(lines: -1, wrapColumns: nil), 0)
        XCTAssertEqual(Nav.hostOffset(in: Array("a😀b"), from: 3, to: 0), -4)
    }

    // MARK: Soft wrap

    func testGreedyWordWrapMatchesTextKitRules() {
        let text = Array("the quick brown fox jumps over the lazy dog")
        let lines = Nav.lines(of: text, wrapColumns: 10).map { [$0.start, $0.end] }
        // A space at the limit hangs off the line ("jumps over " is 11 long).
        XCTAssertEqual(lines, [[0, 10], [10, 20], [20, 31], [31, 40], [40, 43]])
        // One word longer than the line breaks mid-word.
        let word = Nav.lines(of: Array("abcdefghijklmnop"), wrapColumns: 5).map { [$0.start, $0.end] }
        XCTAssertEqual(word, [[0, 5], [5, 10], [10, 15], [15, 16]])
        // No estimate: hard lines only.
        XCTAssertEqual(Nav.lines(of: text, wrapColumns: nil).count, 1)
    }

    func testVerticalStepsInsideOneWrappedParagraph() {
        let marked = "the quick brown fox jumps over the lazy dog|"
        // end of "dog" (col 3) -> "the|" (34) -> "jum|ps" (23) -> "bro|wn" (13) -> back down to the end
        XCTAssertEqual(walk(marked, [-1, -1, -1, 1, 1, 1], wrap: 10), [34, 23, 13, 23, 34, 43])
        // A soft line's last position is the next line's first, so a long goal stops one before it.
        XCTAssertEqual(walk("the quick abcdefghij|", [-1], wrap: 10), [9])
        // Hard lines still split the text; each wraps on its own.
        XCTAssertEqual(walk("short\nthe quick brown fox|", [-1, -1], wrap: 10), [15, 5])
    }

    func testWrapEstimateFromTheKeyboardWidth() {
        XCTAssertNil(Nav.estimatedWrapColumns(lineWidth: 0, averageCharacterWidth: 8))
        XCTAssertNil(Nav.estimatedWrapColumns(lineWidth: 40, averageCharacterWidth: 8), "too narrow to wrap usefully")
        XCTAssertEqual(Nav.estimatedWrapColumns(lineWidth: 362, averageCharacterWidth: 8), 45)
        // iPhone 17 Pro (402 pt) at the default text size: about 45 to 50 characters a line of body text.
        let columns = Nav.estimatedWrapColumns(keyboardWidth: 402, category: .large) ?? 0
        XCTAssertTrue((40...52).contains(columns), "\(columns)")
        // A larger text size fits fewer.
        let large = Nav.estimatedWrapColumns(keyboardWidth: 402, category: .accessibilityLarge) ?? 0
        XCTAssertLessThan(large, columns)
    }

    /// Evidence for the soft-wrap choice: lay real paragraphs out with TextKit (body font, a text view the
    /// keyboard's width less the assumed margins) and compare each vertical step with where a real caret would go
    /// (the nearest character at the same x on the visual line above / below).
    func testWrapEstimateAgainstTextKit() {
        // The host's text spans the keyboard's width less the assumed margins (Notes, Mail, most text views).
        let matched = [(CGFloat(402), UIContentSizeCategory.large), (466, .large), (402, .extraLarge)].map {
            evaluateWrapEstimate(keyboardWidth: $0.0, hostTextWidth: $0.0 - 2 * Nav.assumedHostTextInset, category: $0.1)
        }
        let rightLine = matched.map(\.rightLine).reduce(0, +) / Double(matched.count)
        let meanError = matched.map(\.meanError).reduce(0, +) / Double(matched.count)
        // Not asserted, for the write-up: a narrow host (a Messages bubble is about 65% of the width), and moving by
        // hard lines only (no estimate: a step inside one paragraph goes to its start or end).
        let narrow = evaluateWrapEstimate(keyboardWidth: 402, hostTextWidth: 402 * 0.65, category: .large)
        let hardOnly = evaluateWrapEstimate(keyboardWidth: 402, hostTextWidth: 362, category: .large, useEstimate: false)
        func pct(_ x: Double) -> String { String(format: "%.1f%%", x * 100) }
        func chars(_ x: Double) -> String { String(format: "%.1f", x) }
        print("TrackpadVertical evidence: matched width: right visual line \(pct(rightLine)), "
              + "mean distance from the real caret \(chars(meanError)) chars; narrow host: \(pct(narrow.rightLine)), "
              + "\(chars(narrow.meanError)) chars; hard lines only: \(pct(hardOnly.rightLine)), \(chars(hardOnly.meanError)) chars; "
              + "estimate at 402 pt: \(Nav.estimatedWrapColumns(keyboardWidth: 402, category: .large) ?? 0) columns")
        XCTAssertGreaterThan(rightLine, 0.85)
        XCTAssertLessThan(meanError, 4)
    }

    /// Lays paragraphs out with TextKit (body font, `hostTextWidth` wide) and compares every vertical step of the
    /// estimate (from `keyboardWidth`) with where a real caret goes (the nearest character at the same x on the
    /// visual line above / below): how often it lands on the right visual line, and how far from the real caret.
    private func evaluateWrapEstimate(keyboardWidth: CGFloat, hostTextWidth: CGFloat, category: UIContentSizeCategory,
                                      useEstimate: Bool = true) -> (rightLine: Double, meanError: Double) {
        let paragraphs = [
            "I was thinking we could meet at the coffee place near the station around ten tomorrow morning, "
                + "unless you would rather do lunch instead. Let me know what works and I will book a table for us.",
            "The report is mostly done, but I still need the numbers from the last quarter before I can finish "
                + "the summary section. Could you send them over when you get a chance? Thanks so much for the help.",
            "Remember to pick up milk, eggs, bread and some apples on the way home. Also the dry cleaning is ready "
                + "after five, and the package at the post office needs a signature, so bring your ID along today.",
        ]
        let font = UIFont.preferredFont(forTextStyle: .body,
                                        compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        let columns = useEstimate ? Nav.estimatedWrapColumns(keyboardWidth: keyboardWidth, category: category) : nil
        var landedOnTheRightLine = 0, steps = 0, columnError = 0
        for paragraph in paragraphs {
            let real = Self.textKitLines(paragraph, font: font, width: hostTextWidth)
            let text = Array(paragraph)
            for cursor in stride(from: 0, through: text.count, by: 3) {
                for direction in [-1, 1] {
                    guard let here = real.lines.firstIndex(where: { $0.contains(cursor) }) else { continue }
                    let target = here + direction
                    guard real.lines.indices.contains(target) else { continue }
                    let estimated = Nav.move(in: text, cursor: cursor, lines: direction, goalColumn: nil,
                                             wrapColumns: columns).cursor
                    let truth = real.caret(nearestX: real.x(cursor), onLine: target)
                    steps += 1
                    if real.lines[target].contains(estimated)
                        || (target == real.lines.count - 1 && estimated == text.count) {
                        landedOnTheRightLine += 1
                    }
                    columnError += abs(estimated - truth)
                }
            }
        }
        return (Double(landedOnTheRightLine) / Double(steps), Double(columnError) / Double(steps))
    }

    /// Visual lines of `text` laid out by TextKit 1 at `width`, as character ranges, and caret x positions.
    private struct RealLayout {
        let lines: [Range<Int>]
        let carets: [CGFloat] // x of the caret before each character, and at the end
        func x(_ i: Int) -> CGFloat { carets[i] }
        func caret(nearestX x: CGFloat, onLine line: Int) -> Int {
            let r = lines[line]
            let candidates = Array(r.lowerBound...max(r.lowerBound, r.upperBound - 1))
            return candidates.min { abs(carets[$0] - x) < abs(carets[$1] - x) } ?? r.lowerBound
        }
    }

    private static func textKitLines(_ text: String, font: UIFont, width: CGFloat) -> RealLayout {
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 5
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var lines: [Range<Int>] = []
        manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, _, _, glyphs, _ in
            let chars = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            lines.append(chars.location..<(chars.location + chars.length))
        }
        var carets: [CGFloat] = []
        for i in 0..<text.utf16.count {
            carets.append(manager.location(forGlyphAt: manager.glyphIndexForCharacter(at: i)).x)
        }
        let last = manager.boundingRect(forGlyphRange: NSRange(location: max(0, manager.numberOfGlyphs - 1), length: 1),
                                        in: container)
        carets.append(last.maxX)
        return RealLayout(lines: lines, carets: carets)
    }

    // MARK: What the trackpad knows

    func testMapFollowsItsOwnMovesWhileTheHostLags() {
        var map = TrackpadTextMap(before: "first line\nsecond", after: "")
        XCTAssertEqual(map.moveVertically(lines: -1, wrapColumns: nil), -11) // "second|" -> "first |line"
        // The host still shows the old position: not merged, the map keeps its own place.
        map.reconcile(hostBefore: "first line\nsecond", hostAfter: "", hostSettled: false)
        XCTAssertEqual(map.contextAroundCursor?.before, "first ")
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 11)
    }

    func testTruncatedContextNeverJumpsPastTheKnownText() {
        // The host shows only the current paragraph: the step stops at the start of what is known.
        var map = TrackpadTextMap(before: "second line", after: " end")
        XCTAssertEqual(map.moveVertically(lines: -1, wrapColumns: nil), -11)
        // Caught up, the host shows the paragraph above too: it is merged, and the next step reaches it with
        // the original column (11, clamped to "first one".count).
        map.reconcile(hostBefore: "first one\n", hostAfter: "second line end", hostSettled: false)
        XCTAssertEqual(map.contextAroundCursor?.before, "first one\n")
        XCTAssertEqual(map.moveVertically(lines: -1, wrapColumns: nil), -1)
        XCTAssertEqual(map.contextAroundCursor?.before, "first one")
        // Down: back to the second line at the goal column (11), never past the known end.
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 12)
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 4)
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 0)
    }

    func testMapStepsOverAParagraphEndTheHostHides() {
        var map = TrackpadTextMap(before: "alpha 12", after: "345")
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 3, "to the end of what is known")
        XCTAssertEqual(map.pendingLines, 1)
        XCTAssertEqual(map.continuePendingStep(hostBefore: "alpha 12345", hostAfter: nil, hostSettled: false,
                                               wrapColumns: nil), .probe)
        // Still behind: wait.
        XCTAssertEqual(map.continuePendingStep(hostBefore: "alpha 12345", hostAfter: nil, hostSettled: false,
                                               wrapColumns: nil), .wait)
        // Over a line break: on to column 8 of the next line.
        XCTAssertEqual(map.continuePendingStep(hostBefore: "alpha 12345\n", hostAfter: "second line", hostSettled: false,
                                               wrapColumns: nil), .move(8))
        XCTAssertEqual(map.contextAroundCursor?.before, "alpha 12345\nsecond l")
        XCTAssertEqual(map.pendingLines, 0)
    }

    func testMapProbeAtTheEndOfTheDocumentStops() {
        var map = TrackpadTextMap(before: "last li", after: "ne")
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 2)
        XCTAssertEqual(map.continuePendingStep(hostBefore: "last line", hostAfter: nil, hostSettled: false,
                                               wrapColumns: nil), .probe)
        XCTAssertEqual(map.continuePendingStep(hostBefore: "last line", hostAfter: nil, hostSettled: true,
                                               wrapColumns: nil), .done)
        XCTAssertEqual(map.contextAroundCursor?.before, "last line")
        XCTAssertEqual(map.pendingLines, 0)
    }

    func testMapUpwardWaitsForTheParagraphAbove() {
        var map = TrackpadTextMap(before: "second li", after: "ne")
        XCTAssertEqual(map.moveVertically(lines: -1, wrapColumns: nil), -9)
        XCTAssertEqual(map.pendingLines, -1)
        XCTAssertEqual(map.continuePendingStep(hostBefore: "second li", hostAfter: "ne", hostSettled: false,
                                               wrapColumns: nil), .wait)
        XCTAssertEqual(map.continuePendingStep(hostBefore: "first\n", hostAfter: "second line", hostSettled: false,
                                               wrapColumns: nil), .move(-1), "column 9, clamped to \"first\"")
        // At the start of the document nothing comes: done once the host has settled.
        var top = TrackpadTextMap(before: "only li", after: "ne")
        _ = top.moveVertically(lines: -1, wrapColumns: nil)
        XCTAssertEqual(top.continuePendingStep(hostBefore: "", hostAfter: "only line", hostSettled: true,
                                               wrapColumns: nil), .done)
    }

    func testMapAlignsOnALineWhoseStartIsShownLater() {
        var map = TrackpadTextMap(before: "\nThe notes", after: "")
        XCTAssertEqual(map.moveVertically(lines: -1, wrapColumns: nil), -10) // the end of the line above, goal 9
        XCTAssertTrue(map.pendingAlign)
        // The host's text only touches the known text: wait until it has settled.
        XCTAssertEqual(map.continuePendingStep(hostBefore: "Dear Sam, thanks for", hostAfter: nil, hostSettled: false,
                                               wrapColumns: nil), .wait)
        XCTAssertEqual(map.continuePendingStep(hostBefore: "Dear Sam, thanks for", hostAfter: nil, hostSettled: true,
                                               wrapColumns: nil), .move(-11))
        XCTAssertEqual(map.contextAroundCursor?.before, "Dear Sam,")
        XCTAssertFalse(map.hasPendingStep)
    }

    func testMapMergesMoreTextAfterTheCursor() {
        var map = TrackpadTextMap(before: "ab", after: "c")
        map.reconcile(hostBefore: "ab", hostAfter: "cd\nefg", hostSettled: false)
        XCTAssertEqual(map.contextAroundCursor?.after, "cd\nefg")
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 5) // "ab|cd" -> "ef|g"
    }

    func testHorizontalMoveResetsTheGoalColumn() {
        var map = TrackpadTextMap(before: "0123456789\nab\n0123456", after: "789")
        XCTAssertEqual(map.moveVertically(lines: -1, wrapColumns: nil), -8) // to the end of "ab", goal 7
        map.didMoveHorizontally(by: -1) // "a|b": goal reset to column 1
        XCTAssertEqual(map.moveVertically(lines: -1, wrapColumns: nil), -11) // "0|123..."
    }

    func testAfterLeavingTheKnownTextVerticalWaitsForTheHost() {
        // A drag past the document's start: the host stops at 0, the map can't know that.
        var map = TrackpadTextMap(before: "ab\ncd", after: "")
        map.didMoveHorizontally(by: -9)
        map.didMoveHorizontally(by: 1)
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 0, "no guess while the cursor is unknown")
        map.reconcile(hostBefore: "x", hostAfter: "", hostSettled: false)
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 0, "a host still catching up is not trusted")
        map.reconcile(hostBefore: "a", hostAfter: "b\ncd", hostSettled: true)
        XCTAssertEqual(map.moveVertically(lines: 1, wrapColumns: nil), 3) // "a|b" -> "c|d"
    }

    // MARK: The drag

    func testHorizontalDragStepsExactlyAsBefore() {
        // The old trackpad: one step per 8.5 pt, remainder carried. Small vertical wobble must not change it.
        var tracker = TrackpadDragTracker(at: CGPoint(x: 100, y: 300))
        var legacyX: CGFloat = 100
        var columns: [Int] = [], legacy: [Int] = []
        let xs: [CGFloat] = [103, 109, 118, 131, 140, 133, 120, 99, 80, 79, 95, 150]
        for (i, x) in xs.enumerated() {
            let step = tracker.move(to: CGPoint(x: x, y: 300 + CGFloat(i % 3) * 1.5))
            XCTAssertEqual(step.lines, 0)
            columns.append(step.columns)
            let old = Int((x - legacyX) / 8.5)
            legacyX += CGFloat(old) * 8.5
            legacy.append(old)
        }
        XCTAssertEqual(columns, legacy)
    }

    func testVerticalDragStepsLinesWithoutDriftingSideways() {
        var tracker = TrackpadDragTracker(at: CGPoint(x: 200, y: 300))
        var columns = 0, lines = 0
        for i in 1...30 {
            // 3 pt up per event with 1 pt of sideways drift: 90 pt up, 30 pt sideways.
            let step = tracker.move(to: CGPoint(x: 200 + CGFloat(i), y: 300 - CGFloat(i) * 3))
            columns += step.columns
            lines += step.lines
        }
        XCTAssertEqual(tracker.axis, .vertical)
        XCTAssertEqual(lines, -5, "90 pt up at 18 pt a line")
        XCTAssertLessThanOrEqual(abs(columns), 1, "at most the drift before the drag read as vertical")
    }

    func testDragSwitchesBetweenAxes() {
        var tracker = TrackpadDragTracker(at: CGPoint(x: 200, y: 300))
        var lines = 0, columns = 0
        for i in 1...12 { lines += tracker.move(to: CGPoint(x: 200, y: 300 + CGFloat(i) * 3)).lines }
        XCTAssertEqual(lines, 2) // 36 pt down
        for i in 1...10 { columns += tracker.move(to: CGPoint(x: 200 - CGFloat(i) * 3.5, y: 336)).columns }
        XCTAssertEqual(tracker.axis, .horizontal)
        XCTAssertEqual(columns, -4) // 35 pt left
        // Back to vertical: 48 pt up, less the first 6 pt (an undecided stretch), is two lines.
        lines = 0
        for i in 1...8 { lines += tracker.move(to: CGPoint(x: 165, y: 336 - CGFloat(i) * 6)).lines }
        XCTAssertEqual(tracker.axis, .vertical)
        XCTAssertEqual(lines, -2)
    }

    // MARK: View model

    /// A UIKit text field the view model edits through `UITextDocumentProxy`-like callbacks: the cursor and
    /// `adjustTextPosition` offsets are in UTF-16 units, as in a real text view. With `lagging`, the context providers
    /// keep showing the text from before the moves until `catchUp()`.
    private final class Field {
        var text: NSString = ""
        var cursor = 0
        var offsets: [Int] = []
        var lagging = false
        /// Shows only the paragraphs around the cursor, as UIKit text views do (measured in the simulator): the text
        /// after the cursor stops at the end of its paragraph; the text before starts at its paragraph's start, or the
        /// previous paragraph's when the cursor starts a paragraph.
        var paragraphs = false
        /// With `paragraphs`: at a paragraph's start the text before is just "\n" (seen in the Try It field after
        /// moving the cursor; right after typing Return it was the whole previous paragraph).
        var newlineOnlyAtParagraphStart = false
        private var shown: (before: String, after: String)?
        var before: String {
            if let shown { return shown.before }
            guard paragraphs else { return text.substring(to: cursor) }
            var start = cursor
            if start > 0, text.character(at: start - 1) == 10 {
                if newlineOnlyAtParagraphStart { return "\n" }
                start -= 1
            }
            while start > 0, text.character(at: start - 1) != 10 { start -= 1 }
            return text.substring(with: NSRange(location: start, length: cursor - start))
        }
        var after: String {
            if let shown { return shown.after }
            guard paragraphs else { return text.substring(from: cursor) }
            var end = cursor
            while end < text.length, text.character(at: end) != 10 { end += 1 }
            return text.substring(with: NSRange(location: cursor, length: end - cursor))
        }
        var isEmpty: Bool { text.length == 0 }
        func place(_ marked: String) {
            let m = marked as NSString
            cursor = m.range(of: "|").location
            text = m.replacingCharacters(in: NSRange(location: cursor, length: 1), with: "") as NSString
        }
        func adjust(_ offset: Int) {
            if lagging, shown == nil { shown = (before, after) }
            offsets.append(offset)
            cursor = min(max(0, cursor + offset), text.length)
        }
        func insert(_ s: String) {
            text = text.replacingCharacters(in: NSRange(location: cursor, length: 0), with: s) as NSString
            cursor += (s as NSString).length
        }
        func catchUp() { shown = nil }
        var marked: String { text.substring(to: cursor) + "|" + text.substring(from: cursor) }
    }

    private func makeViewModel(_ field: Field) -> KeyboardViewModel {
        let vm = KeyboardViewModel()
        vm.adjustTextPositionHandler = { field.adjust($0) }
        vm.documentContextBeforeInputProvider = { field.before }
        vm.documentContextAfterInputProvider = { field.after }
        vm.hasTextProvider = { !field.isEmpty }
        vm.insertTextHandler = { field.insert($0) }
        vm.postProcessorProvider = { nil }
        vm.hasFullAccess = true
        return vm
    }

    func testViewModelVerticalMovesSendCharacterOffsets() {
        let field = Field()
        field.place("Dear Sam,\nthanks for the notes\nsee you| soon")
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        vm.moveCursorVertically(byLines: -1)
        XCTAssertEqual(field.marked, "Dear Sam,\nthanks |for the notes\nsee you soon")
        vm.moveCursorVertically(byLines: -1)
        XCTAssertEqual(field.marked, "Dear Sa|m,\nthanks for the notes\nsee you soon")
        vm.moveCursorVertically(byLines: -1)
        XCTAssertEqual(field.marked, "|Dear Sam,\nthanks for the notes\nsee you soon")
        vm.moveCursorVertically(byLines: -1) // nothing left: no adjust, no tick
        vm.moveCursorVertically(byLines: 2)
        XCTAssertEqual(field.marked, "Dear Sam,\nthanks for the notes\nsee you| soon")
        vm.endTrackpadMode()
        XCTAssertEqual(field.offsets, [-21, -10, -7, 38])
        // Outside trackpad mode a vertical step does nothing.
        vm.moveCursorVertically(byLines: -1)
        XCTAssertEqual(field.offsets.count, 4)
    }

    func testViewModelHorizontalMovesAreUnchanged() {
        let field = Field()
        field.place("abc\ndef|")
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        vm.moveCursor(by: -3)
        vm.moveCursor(by: 1)
        vm.moveCursor(by: -50) // past the start: the host stops it; horizontal moves aren't bounded by the keyboard
        vm.endTrackpadMode()
        XCTAssertEqual(field.offsets, [-3, 1, -50])
    }

    func testViewModelHorizontalThenVerticalUsesTheNewColumn() {
        let field = Field()
        field.place("0123456789\n0123456789|")
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        vm.moveCursor(by: -6)
        vm.moveCursorVertically(byLines: -1)
        vm.endTrackpadMode()
        XCTAssertEqual(field.marked, "0123|456789\n0123456789")
    }

    func testViewModelWithALaggingHost() {
        // The host's context still shows the cursor where the drag began: steps follow the keyboard's own moves.
        let field = Field()
        field.place("one\ntwo two\nthree three|")
        field.lagging = true
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        vm.moveCursorVertically(byLines: -1)
        vm.moveCursorVertically(byLines: -1)
        XCTAssertEqual(field.marked, "one|\ntwo two\nthree three")
        vm.moveCursorVertically(byLines: 1)
        field.catchUp()
        vm.moveCursorVertically(byLines: 1)
        vm.endTrackpadMode()
        XCTAssertEqual(field.marked, "one\ntwo two\nthree three|", "back down to the goal column (the end)")
    }

    func testViewModelSoftWrapUsesTheEstimate() {
        let field = Field()
        field.place("the quick brown fox jumps over the lazy dog|")
        let vm = makeViewModel(field)
        vm.trackpadWrapColumns = 10
        vm.beginTrackpadMode()
        vm.moveCursorVertically(byLines: -2)
        vm.endTrackpadMode()
        XCTAssertEqual(field.marked, "the quick brown fox jum|ps over the lazy dog")
    }

    func testSelectionExtendsVerticallyWithinTheKnownText() {
        let field = Field()
        field.place("one two\nthree| four\nfive")
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        vm.beginTextSelection()
        vm.moveCursorVertically(byLines: -1)
        XCTAssertEqual(vm.textSelection?.selectedText, "wo\nthree")
        vm.moveCursorVertically(byLines: -1)
        XCTAssertEqual(vm.textSelection?.selectedText, "one two\nthree")
        let sent = field.offsets.count
        vm.moveCursorVertically(byLines: -1) // already at the start of the known text
        XCTAssertEqual(field.offsets.count, sent)
        vm.moveCursorVertically(byLines: 3) // down past the anchor to the end, and no further
        XCTAssertEqual(vm.textSelection?.selectedText, " four\nfive")
        vm.moveCursorVertically(byLines: 1)
        XCTAssertEqual(vm.textSelection?.selectedText, " four\nfive")
        vm.endTrackpadMode()
        XCTAssertEqual(vm.textSelection?.phase, .actions)
        XCTAssertEqual(field.marked, "one two\nthree four\nfive|")
        vm.performTextSelectionAction(.cancel)
    }

    func testViewModelVerticalOverEmojiSendsUTF16Offsets() {
        // The live check in the simulator (KeyboardEndToEndTests): column 4 of "Abcd" goes after the fourth emoji.
        let field = Field()
        field.place("😀😁😂🤣😃😄😅😆\nAbcd|")
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        vm.moveCursorVertically(byLines: -1)
        vm.endTrackpadMode()
        XCTAssertEqual(field.marked, "😀😁😂🤣|😃😄😅😆\nAbcd")
        XCTAssertEqual(field.offsets, [-13])
    }

    func testSelectionOverEmojiSelectsWholeCharacters() {
        let field = Field()
        field.place("ab😀cd\nxy|z")
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        vm.beginTextSelection()
        vm.moveCursorVertically(byLines: -1)
        XCTAssertEqual(vm.textSelection?.selectedText, "😀cd\nxy")
        XCTAssertEqual(field.marked, "ab|😀cd\nxyz")
        vm.endTrackpadMode()
        vm.performTextSelectionAction(.cancel)
    }

    /// Lets the view model's follow-up checks (`continueTrackpadStep`) run.
    private func letTheHostCatchUp(_ seconds: TimeInterval = 0.5) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    func testViewModelCrossesParagraphsAHostShowsOneAtATime() {
        let field = Field()
        field.paragraphs = true
        field.place("alpha 12|345\nHi\nYesterday")
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        // Down: the host shows nothing past "45". The step goes to the end of the line, steps over the line break,
        // and finishes on the next line at the goal column (clamped to "Hi").
        vm.moveCursorVertically(byLines: 1)
        letTheHostCatchUp()
        XCTAssertEqual(field.marked, "alpha 12345\nHi|\nYesterday")
        vm.moveCursorVertically(byLines: 1)
        letTheHostCatchUp()
        XCTAssertEqual(field.marked, "alpha 12345\nHi\nYesterda|y", "the goal column (8) on the next line")
        // Past the last line: the end of the document, and no further.
        vm.moveCursorVertically(byLines: 1)
        letTheHostCatchUp()
        XCTAssertEqual(field.marked, "alpha 12345\nHi\nYesterday|")
        // Up: the host shows the paragraph above once the cursor starts its own.
        vm.moveCursorVertically(byLines: -1)
        letTheHostCatchUp()
        XCTAssertEqual(field.marked, "alpha 12345\nHi|\nYesterday")
        vm.moveCursorVertically(byLines: -1)
        letTheHostCatchUp()
        XCTAssertEqual(field.marked, "alpha 12|345\nHi\nYesterday", "the goal column survives the whole trip")
        vm.endTrackpadMode()
    }

    func testViewModelUpAcrossParagraphsWhenTheHostShowsOnlyTheLineBreak() {
        // The host shows "\n" before a paragraph's start: the step lands on the line above without knowing where it
        // starts, waits at its end until the host shows it, then goes to the goal column.
        let field = Field()
        field.paragraphs = true
        field.newlineOnlyAtParagraphStart = true
        field.place("Dear Sam, thanks for\nThe notes|\nSee you")
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        vm.moveCursorVertically(byLines: -1)
        letTheHostCatchUp()
        XCTAssertEqual(field.marked, "Dear Sam,| thanks for\nThe notes\nSee you")
        vm.moveCursorVertically(byLines: 1)
        letTheHostCatchUp()
        vm.moveCursorVertically(byLines: 1)
        letTheHostCatchUp()
        XCTAssertEqual(field.marked, "Dear Sam, thanks for\nThe notes\nSee you|", "column 9, clamped to \"See you\"")
        vm.endTrackpadMode()
    }

    func testViewModelQueuesStepsWhileWaitingAtTheEdge() {
        // Two quick steps down before the host has shown the next paragraph: both happen.
        let field = Field()
        field.paragraphs = true
        field.place("o|ne\ntwo\nthree")
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        vm.moveCursorVertically(byLines: 1)
        vm.moveCursorVertically(byLines: 1)
        letTheHostCatchUp(0.8)
        XCTAssertEqual(field.marked, "one\ntwo\nt|hree")
        vm.endTrackpadMode()
    }

    func testSelectionVerticalKeepsTheGoalColumn() {
        let field = Field()
        field.place("abcdefgh\nab\nabcde|fgh")
        let vm = makeViewModel(field)
        vm.beginTrackpadMode()
        vm.beginTextSelection()
        vm.moveCursorVertically(byLines: -1) // end of "ab"
        vm.moveCursorVertically(byLines: -1) // column 5 on the first line
        XCTAssertEqual(vm.textSelection?.selectedText, "fgh\nab\nabcde")
        vm.moveCursor(by: 1) // horizontal: new column 6
        vm.moveCursorVertically(byLines: 1)
        vm.moveCursorVertically(byLines: 1)
        XCTAssertEqual(vm.textSelection?.selectedText, "f", "column 6 on the last line")
        vm.endTrackpadMode()
    }
}
