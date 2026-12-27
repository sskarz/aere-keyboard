import Foundation

// Learn from my fixes (A5): from what Aere inserted and what the field holds a little later, infer whether a
// dictation was kept, edited or taken back, and which words were wrong. A substitution seen twice and never
// contradicted becomes a learned fix (`DictationLearningRule`), applied by `DictationVocabulary`.
//
// `DictationSpanLocator`, `DictationWordDiff`, `DictationEditClassifier` and `DictationEditTracker` are ported from
// Hex (MIT, Copyright (c) 2026 Christopher Langton, github.com/anomalyco/hex, commit bfa2520, files
// `DictationEditInference.swift`, `DictationEditTracker.swift` and `TypingJournalLearning.swift`); see
// THIRD_PARTY_NOTICES.md. `DictationText` / `DictationWord` live in Shared/DictationWords.swift.

// MARK: - Where the dictation is now

/// A dictation Aere inserted, remembered by the text right around it rather than by
/// position, because the host only shows the text near the cursor and it moves.
struct DictationInsertion: Equatable, Sendable {
    static let anchorLength = 32

    let inserted: String
    let anchorBefore: String
    let anchorAfter: String

    init(inserted: String, before: String?, after: String?) {
        self.inserted = inserted
        anchorBefore = String((before ?? "").suffix(Self.anchorLength))
        anchorAfter = String((after ?? "").prefix(Self.anchorLength))
    }
}

/// The text that now sits where the dictation went.
struct DictationSpan: Equatable, Sendable {
    var text: String
    /// False when the start can't be told from the host cutting its context short
    /// (the dictation began the field and text now sits before the cursor).
    var startIsCertain: Bool
    /// False when the end can't be told from the host cutting its context short.
    var endIsCertain: Bool

    var hasWords: Bool { !DictationText.words(in: text).isEmpty }
}

enum DictationSpanLocator {
    /// Finds the dictation between its anchors in the text around the cursor, or nil
    /// when the context is missing or the anchors are gone (another field, or edited).
    static func locate(_ insertion: DictationInsertion, before: String?, after: String?) -> DictationSpan? {
        guard before != nil || after != nil else { return nil }
        let currentBefore = before ?? ""
        let currentAfter = after ?? ""
        let text = currentBefore + currentAfter
        let starts: [String.Index] = insertion.anchorBefore.isEmpty
            ? [text.startIndex]
            : text.ranges(of: insertion.anchorBefore).map(\.upperBound)
        let ends: [String.Index] = insertion.anchorAfter.isEmpty
            ? [text.endIndex]
            : text.ranges(of: insertion.anchorAfter).map(\.lowerBound)
        guard !starts.isEmpty, !ends.isEmpty else { return nil }

        // With repeated anchors, take the pair whose gap is closest to the dictation's length.
        let expected = insertion.inserted.count
        var best: (range: Range<String.Index>, miss: Int)?
        for start in starts.prefix(16) {
            for end in ends.prefix(16) where start <= end {
                let miss = abs(text.distance(from: start, to: end) - expected)
                if best == nil || miss < best!.miss {
                    best = (start..<end, miss)
                }
            }
        }
        guard let range = best?.range,
              text.distance(from: range.lowerBound, to: range.upperBound) <= expected * 4 + 200
        else { return nil }
        return DictationSpan(
            text: String(text[range]),
            startIsCertain: !insertion.anchorBefore.isEmpty || currentBefore.isEmpty,
            endIsCertain: !insertion.anchorAfter.isEmpty || currentAfter.isEmpty
        )
    }
}

// MARK: - Word diff

enum DictationWordDiff {
    /// A run of old words replaced by a run of new words; either side may be empty.
    struct Hunk: Equatable, Sendable {
        var old: Range<Int>
        var new: Range<Int>
    }

    static let maxCells = 250_000

    /// The changes from `old` to `new`, by longest common subsequence of whole words.
    static func hunks(_ old: [String], _ new: [String]) -> [Hunk] {
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix,
              old[old.count - 1 - suffix] == new[new.count - 1 - suffix] {
            suffix += 1
        }
        let a = Array(old[prefix..<(old.count - suffix)])
        let b = Array(new[prefix..<(new.count - suffix)])
        if a.isEmpty && b.isEmpty { return [] }
        if a.isEmpty || b.isEmpty || a.count * b.count > maxCells {
            return [Hunk(old: prefix..<(prefix + a.count), new: prefix..<(prefix + b.count))]
        }

        let n = a.count, m = b.count
        var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }

        var hunks: [Hunk] = []
        var i = 0, j = 0
        var open: (i: Int, j: Int)?
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] {
                if let start = open {
                    hunks.append(Hunk(old: (prefix + start.i)..<(prefix + i), new: (prefix + start.j)..<(prefix + j)))
                    open = nil
                }
                i += 1
                j += 1
            } else {
                if open == nil { open = (i, j) }
                if j >= m || (i < n && table[i + 1][j] >= table[i][j + 1]) {
                    i += 1
                } else {
                    j += 1
                }
            }
        }
        if let start = open {
            hunks.append(Hunk(old: (prefix + start.i)..<(prefix + n), new: (prefix + start.j)..<(prefix + m)))
        }
        return hunks
    }
}

// MARK: - What happened to a dictation

enum DictationOutcome: String, Codable, CaseIterable, Sendable {
    /// Sent or left as Aere inserted it.
    case kept
    /// Some words fixed.
    case edited
    /// More than half of it changed: not word fixes.
    case rewritten
    /// Taken back with Undo dictation.
    case undone
    /// Deleted soon after.
    case deleted
    /// Deleted and dictated again soon after.
    case redictated
}

/// One word-level change: never more than three words on a side, plus a word of context.
struct DictationEditPair: Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// You replaced words Aere inserted.
        case substituted
        /// You added words inside the dictation.
        case inserted
        /// You removed words from it.
        case deleted
        /// You added back words the speech model heard but cleanup or formatting dropped.
        case restored
        /// You removed a filler Aere left in.
        case fillerRemoved
        /// You dictated it again and these words came out differently.
        case redictated
    }

    var kind: Kind
    /// The words as the speech model heard them (raw transcript), or as inserted when unknown.
    var heard: String
    /// The words as Aere inserted them, after cleanup, formatting, and spelling.
    var inserted: String
    /// The words you ended up with.
    var meant: String
    var before: String?
    var after: String?
}

struct DictationEditResult: Equatable, Sendable {
    var outcome: DictationOutcome
    var pairs: [DictationEditPair] = []
    var wordCount: Int
    var changedWordCount: Int = 0
    /// Runs of heard word keys left exactly as heard in a dictation you corrected
    /// elsewhere, so you saw them and kept them. Never stored; used to contradict fixes.
    var keptHeard: [[String]] = []
}

enum DictationEditClassifier {
    static let maxPairWords = 3
    static let maxWords = 400

    static let fillers: Set<String> = [
        "um", "umm", "uh", "uhh", "uhm", "er", "erm", "ah", "hmm", "mm", "like", "so",
        "basically", "actually", "literally", "you know", "i mean", "kind of", "sort of",
    ]

    /// Classifies a dictation against the text now in its place. Nil when there is
    /// nothing to judge (no words, or far too long).
    static func classify(heard: String?, inserted: String, final span: DictationSpan, undone: Bool = false) -> DictationEditResult? {
        let insertedWords = DictationText.words(in: inserted)
        guard !insertedWords.isEmpty, insertedWords.count <= maxWords else { return nil }
        let finalWords = DictationText.words(in: span.text)
        if finalWords.isEmpty {
            return DictationEditResult(
                outcome: undone ? .undone : .deleted,
                wordCount: insertedWords.count,
                changedWordCount: insertedWords.count
            )
        }
        guard finalWords.count <= maxWords * 2 else { return nil }

        let ins = insertedWords.map(\.text)
        let fin = finalWords.map(\.text)
        let allHunks = DictationWordDiff.hunks(ins, fin)
        let hunks = trimEdges(allHunks, old: ins, new: fin, span: span)
        guard !hunks.isEmpty else {
            return DictationEditResult(outcome: .kept, wordCount: ins.count)
        }

        let changed = hunks.reduce(0) { $0 + max($1.old.count, $1.new.count) }
        guard Double(changed) <= max(1, Double(ins.count) / 2) else {
            return DictationEditResult(outcome: .rewritten, wordCount: ins.count, changedWordCount: changed)
        }

        let heardWords = heard.map { DictationText.words(in: $0).map(\.text) } ?? ins
        let alignment = HeardAlignment(heard: heardWords.isEmpty ? ins : heardWords, inserted: ins)
        let startsSentence = ins.first?.first?.isUppercase ?? false
        var pairs: [DictationEditPair] = []
        for hunk in hunks where hunk.old.count <= maxPairWords && hunk.new.count <= maxPairWords {
            let insertedText = ins[hunk.old].joined(separator: " ")
            var meantText = fin[hunk.new].joined(separator: " ")
            let before = hunk.old.lowerBound > 0 ? ins[hunk.old.lowerBound - 1] : nil
            let after = hunk.old.upperBound < ins.count ? ins[hunk.old.upperBound] : nil

            if !hunk.old.isEmpty && !hunk.new.isEmpty {
                let heardText = alignment.heard(for: hunk.old) ?? insertedText
                guard isPlausibleFix(insertedText, meantText) || isPlausibleFix(heardText, meantText) else { continue }
                let sentenceStart = hunk.new.lowerBound == 0
                    ? startsSentence
                    : isSentenceStart(finalWords[hunk.new.lowerBound], in: span.text)
                meantText = normalizedMeant(meantText, sentenceStart: sentenceStart)
                guard meantText != insertedText else { continue }
                pairs.append(DictationEditPair(
                    kind: .substituted, heard: heardText, inserted: insertedText, meant: meantText,
                    before: before, after: after
                ))
            } else if hunk.old.isEmpty {
                let removed = alignment.removed[hunk.old.lowerBound] ?? []
                let added = fin[hunk.new].map(DictationText.key)
                let wasHeard = removed.map(DictationText.key).containsRun(added)
                pairs.append(DictationEditPair(
                    kind: wasHeard ? .restored : .inserted,
                    heard: wasHeard ? meantText : "", inserted: "", meant: meantText,
                    before: before, after: after
                ))
            } else {
                let heardText = alignment.heard(for: hunk.old) ?? insertedText
                let isFiller = fillers.contains(DictationText.phraseKey(insertedText))
                pairs.append(DictationEditPair(
                    kind: isFiller ? .fillerRemoved : .deleted,
                    heard: heardText, inserted: insertedText, meant: "",
                    before: before, after: after
                ))
            }
        }

        return DictationEditResult(
            outcome: .edited,
            pairs: pairs,
            wordCount: ins.count,
            changedWordCount: changed,
            keptHeard: alignment.keptRuns(excluding: allHunks, insertedCount: ins.count)
        )
    }

    /// A dictation you removed and dictated again within the redictation window: the
    /// words that came out differently the second time, when most of it is the same.
    static func redictation(previousHeard: String?, previousInserted: String, nextInserted: String) -> DictationEditResult? {
        let oldWords = DictationText.words(in: previousInserted)
        guard !oldWords.isEmpty, oldWords.count <= maxWords else { return nil }
        let newWords = DictationText.words(in: nextInserted)
        let old = oldWords.map(\.text)
        let new = newWords.map(\.text)
        var result = DictationEditResult(outcome: .redictated, wordCount: old.count, changedWordCount: old.count)
        guard !new.isEmpty, new.count <= maxWords * 2 else { return result }

        let hunks = DictationWordDiff.hunks(old.map(DictationText.key), new.map(DictationText.key))
        let changed = hunks.reduce(0) { $0 + max($1.old.count, $1.new.count) }
        result.changedWordCount = changed
        guard Double(changed) <= max(1, Double(old.count) / 2) else { return result }

        let heardWords = previousHeard.map { DictationText.words(in: $0).map(\.text) } ?? old
        let alignment = HeardAlignment(heard: heardWords.isEmpty ? old : heardWords, inserted: old)
        let startsSentence = new.first?.first?.isUppercase ?? false
        for hunk in hunks where !hunk.old.isEmpty && !hunk.new.isEmpty
            && hunk.old.count <= maxPairWords && hunk.new.count <= maxPairWords {
            let insertedText = old[hunk.old].joined(separator: " ")
            let heardText = alignment.heard(for: hunk.old) ?? insertedText
            var meantText = new[hunk.new].joined(separator: " ")
            guard isPlausibleFix(insertedText, meantText) || isPlausibleFix(heardText, meantText) else { continue }
            let sentenceStart = hunk.new.lowerBound == 0
                ? startsSentence
                : isSentenceStart(newWords[hunk.new.lowerBound], in: nextInserted)
            meantText = normalizedMeant(meantText, sentenceStart: sentenceStart)
            guard meantText != insertedText else { continue }
            result.pairs.append(DictationEditPair(
                kind: .redictated, heard: heardText, inserted: insertedText, meant: meantText,
                before: hunk.old.lowerBound > 0 ? old[hunk.old.lowerBound - 1] : nil,
                after: hunk.old.upperBound < old.count ? old[hunk.old.upperBound] : nil
            ))
        }
        return result
    }

    /// Whether `meant` could be a fix of `heard` rather than different words altogether.
    static func isPlausibleFix(_ heard: String, _ meant: String) -> Bool {
        let a = DictationText.letters(heard)
        let b = DictationText.letters(meant)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        return DictationText.distance(a, b) <= max(2, max(a.count, b.count) / 2)
    }

    /// Edits at the very edges of the span are the least certain: words typed before or
    /// after it are new writing, and when the host cut the context short a missing edge
    /// is truncation, not a deletion.
    private static func trimEdges(
        _ hunks: [DictationWordDiff.Hunk],
        old: [String],
        new: [String],
        span: DictationSpan
    ) -> [DictationWordDiff.Hunk] {
        var result = hunks
        if let first = result.first, first.old.lowerBound == 0, first.new.lowerBound == 0 {
            let truncated = !span.startIsCertain
                && (first.new.isEmpty || isPartialWord(new[first.new.lowerBound], of: old[first.old], suffix: true))
            if first.old.isEmpty || truncated {
                result.removeFirst()
            } else if first.new.count > first.old.count {
                let keep = bestLength(old: old[first.old], new: new[first.new], fromEnd: true)
                result[0].new = (first.new.upperBound - keep)..<first.new.upperBound
            }
        }
        if let last = result.last, last.old.upperBound == old.count, last.new.upperBound == new.count {
            let truncated = !span.endIsCertain
                && (last.new.isEmpty || isPartialWord(new[last.new.upperBound - 1], of: old[last.old], suffix: false))
            if last.old.isEmpty || truncated {
                result.removeLast()
            } else if last.new.count > last.old.count {
                let keep = bestLength(old: old[last.old], new: new[last.new], fromEnd: false)
                result[result.count - 1].new = last.new.lowerBound..<(last.new.lowerBound + keep)
            }
        }
        return result
    }

    /// A word the host cut in half: a proper suffix (at the start) or prefix (at the end) of an old word.
    private static func isPartialWord(_ word: String, of old: ArraySlice<String>, suffix: Bool) -> Bool {
        let key = DictationText.key(word)
        return old.contains { candidate in
            let full = DictationText.key(candidate)
            return full.count > key.count && (suffix ? full.hasSuffix(key) : full.hasPrefix(key))
        }
    }

    /// How many of the new words replace the old ones; the rest is new writing.
    private static func bestLength(old: ArraySlice<String>, new: ArraySlice<String>, fromEnd: Bool) -> Int {
        let target = DictationText.letters(old.joined())
        var best = 1
        var bestScore = Int.max
        for length in 1...min(new.count, maxPairWords + 1) {
            let slice = fromEnd ? new.suffix(length) : new.prefix(length)
            let score = DictationText.distance(target, DictationText.letters(slice.joined()))
            if score < bestScore {
                best = length
                bestScore = score
            }
        }
        return best
    }

    /// Whether a word begins a sentence: after a period, question or exclamation mark, or a line break.
    private static func isSentenceStart(_ word: DictationWord, in text: String) -> Bool {
        var index = word.range.lowerBound
        while index > text.startIndex {
            index = text.index(before: index)
            let character = text[index]
            if character.isNewline { return true }
            if character.isWhitespace || "\"“”'‘’([".contains(character) { continue }
            return ".!?…".contains(character)
        }
        return true
    }

    /// A capital that only marks a sentence start isn't part of how you spell the word.
    private static func normalizedMeant(_ meant: String, sentenceStart: Bool) -> String {
        guard sentenceStart, let first = meant.first, first.isUppercase,
              !meant.dropFirst().contains(where: \.isUppercase) else { return meant }
        let firstWord = DictationText.words(in: meant).first.map { DictationText.key($0.text) } ?? ""
        guard !["i", "i'm", "i'll", "i've", "i'd"].contains(firstWord) else { return meant }
        return first.lowercased() + meant.dropFirst()
    }
}

/// Which raw (heard) words each inserted word came from, by a case-insensitive diff.
private struct HeardAlignment {
    let heard: [String]
    /// The heard words behind each inserted word; nil where processing added the word.
    private(set) var source: [Range<Int>?]
    /// Whether each inserted word is exactly a heard word (ignoring case).
    private(set) var same: [Bool]
    /// Heard words processing dropped just before each inserted position.
    private(set) var removed: [Int: [String]] = [:]

    init(heard: [String], inserted: [String]) {
        self.heard = heard
        source = Array(repeating: nil, count: inserted.count)
        same = Array(repeating: false, count: inserted.count)
        let hunks = DictationWordDiff.hunks(heard.map(DictationText.key), inserted.map(DictationText.key))
        var h = 0
        var i = 0
        for hunk in hunks {
            while i < hunk.new.lowerBound, h < hunk.old.lowerBound {
                source[i] = h..<(h + 1)
                same[i] = true
                h += 1
                i += 1
            }
            if hunk.new.isEmpty {
                removed[hunk.new.lowerBound] = Array(heard[hunk.old])
            } else if !hunk.old.isEmpty {
                for k in hunk.new { source[k] = hunk.old }
            }
            h = hunk.old.upperBound
            i = hunk.new.upperBound
        }
        while i < inserted.count, h < heard.count {
            source[i] = h..<(h + 1)
            same[i] = true
            h += 1
            i += 1
        }
    }

    func heard(for range: Range<Int>) -> String? {
        guard !range.isEmpty else { return nil }
        var lower = Int.max
        var upper = Int.min
        for index in range {
            guard let heardRange = source[index] else { return nil }
            lower = min(lower, heardRange.lowerBound)
            upper = max(upper, heardRange.upperBound)
        }
        return heard[lower..<upper].joined(separator: " ")
    }

    /// Runs of heard keys for inserted words that are exactly as heard and untouched by the edit.
    func keptRuns(excluding hunks: [DictationWordDiff.Hunk], insertedCount: Int) -> [[String]] {
        var touched = Array(repeating: false, count: insertedCount)
        for hunk in hunks {
            for index in hunk.old { touched[index] = true }
        }
        var runs: [[String]] = []
        var run: [String] = []
        for index in 0..<insertedCount {
            if !touched[index], same[index], let heardRange = source[index] {
                run.append(DictationText.key(heard[heardRange.lowerBound]))
            } else if !run.isEmpty {
                runs.append(run)
                run = []
            }
        }
        if !run.isEmpty { runs.append(run) }
        return runs
    }
}

extension Array where Element == String {
    /// Whether `run` appears in order, without gaps, inside this array.
    func containsRun(_ run: [String]) -> Bool {
        guard !run.isEmpty, run.count <= count else { return false }
        for start in 0...(count - run.count) where Array(self[start..<(start + run.count)]) == run {
            return true
        }
        return false
    }
}

// MARK: - Following a dictation

/// Follows each dictation Aere inserts for up to a minute and reports what became of it:
/// kept, edited (with word pairs), rewritten, undone, deleted, or dictated again. It
/// holds the dictation's text only in memory while it follows it.
@MainActor
final class DictationEditTracker {
    static let editWindow: TimeInterval = 60
    static let redictationWindow: TimeInterval = 20

    /// The text around the cursor, as the host shows it.
    struct Context: Equatable {
        var before: String?
        var after: String?
        var hasText: Bool
    }

    private struct Tracked {
        let insertion: DictationInsertion
        let heard: String?
        let insertedAt: TimeInterval
        var latest: DictationSpan
        /// True once the dictation was seen in place; nothing is reported before that.
        var located = false
        var emptiedAt: TimeInterval?
        var undone = false
    }

    private var tracked: Tracked?
    /// A dictation you removed, held for the redictation window in case you dictate again.
    private var removed: (tracked: Tracked, at: TimeInterval)?
    private let now: () -> TimeInterval
    var onResult: ((DictationEditResult) -> Void)?

    init(now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        self.now = now
    }

    var isTracking: Bool { tracked != nil || removed != nil }

    /// Drops everything without reporting (a password field, learning switched off).
    func reset() {
        tracked = nil
        removed = nil
    }

    /// Aere is about to insert `inserted` at the cursor; `context` is the text around it
    /// now. Settles the dictation before, pairing it with this one if you just removed it.
    /// `heard` is the raw transcript, or nil when its words can't be learned from.
    func willInsert(heard: String?, inserted: String, context: Context) {
        let time = now()
        if var previous = tracked {
            tracked = nil
            _ = update(&previous, with: context, fromKeys: false)
            settle(previous, next: inserted, at: time)
        } else if let pending = removed {
            removed = nil
            if time - pending.at <= Self.redictationWindow {
                emit(DictationEditClassifier.redictation(
                    previousHeard: pending.tracked.heard,
                    previousInserted: pending.tracked.insertion.inserted,
                    nextInserted: inserted
                ))
            } else {
                emitRemoval(pending.tracked)
            }
        }
        tracked = Tracked(
            insertion: DictationInsertion(inserted: inserted, before: context.before, after: context.after),
            heard: heard,
            insertedAt: time,
            latest: DictationSpan(text: inserted, startIsCertain: true, endIsCertain: true)
        )
    }

    /// The text changed: by Aere's own keys (`fromKeys`) or by the host (cursor moves,
    /// a send that clears the field, another field).
    func observe(_ context: Context, fromKeys: Bool) {
        // Aere has no poll: the windows end on the next change instead (or when the keyboard goes away).
        tick { context }
        guard var current = tracked else { return }
        if update(&current, with: context, fromKeys: fromKeys) {
            tracked = current
        } else {
            tracked = nil
            settle(current, next: nil, at: now())
        }
    }

    /// A new dictation is about to be transcribed: settle the one followed now, if it is still in place, so a fix
    /// made just before dictating again counts for this dictation. One the user emptied stays followed, so the
    /// next insertion can pair it as dictated again.
    func settleBeforeNextDictation(_ context: Context?) {
        guard var current = tracked, current.emptiedAt == nil else { return }
        tracked = nil
        if let context {
            _ = update(&current, with: context, fromKeys: false)
        }
        if current.located, current.latest.hasWords {
            settle(current, next: nil, at: now())
        } else {
            tracked = current
        }
    }

    /// Undo dictation took the dictation back.
    func didUndo() {
        guard var current = tracked else { return }
        current.latest.text = ""
        current.located = true
        current.undone = true
        current.emptiedAt = now()
        tracked = current
    }

    /// The keyboard is going away, the field changed, or you sent: report everything now.
    func finish(_ context: Context?) {
        if var current = tracked {
            tracked = nil
            if let context {
                _ = update(&current, with: context, fromKeys: false)
            }
            settle(current, next: nil, at: now())
        }
        if let pending = removed {
            removed = nil
            emitRemoval(pending.tracked)
        }
    }

    /// Called on the keyboard's poll: ends the edit and redictation windows.
    func tick(_ context: () -> Context) {
        let time = now()
        if let pending = removed, time - pending.at > Self.redictationWindow {
            removed = nil
            emitRemoval(pending.tracked)
        }
        guard var current = tracked else { return }
        if let emptiedAt = current.emptiedAt {
            if time - emptiedAt > Self.redictationWindow {
                tracked = nil
                emitRemoval(current)
            }
        } else if time - current.insertedAt >= Self.editWindow {
            tracked = nil
            _ = update(&current, with: context(), fromKeys: false)
            settle(current, next: nil, at: time)
        }
    }

    /// Updates the dictation's place from the context; false when it can no longer be
    /// followed (the host cleared the field, or the anchors are gone), so it settles on the
    /// last place it was seen. Until it was first seen in place, the host may simply be
    /// behind, so it keeps waiting (the edit window or the keyboard going away ends that).
    private func update(_ current: inout Tracked, with context: Context, fromKeys: Bool) -> Bool {
        guard context.hasText else {
            guard current.located else { return true }
            // Aere's delete key emptied the field: a deletion. The host emptying it is a send.
            guard fromKeys || !current.latest.hasWords else { return false }
            current.latest.text = ""
            current.emptiedAt = current.emptiedAt ?? now()
            return true
        }
        guard let span = DictationSpanLocator.locate(current.insertion, before: context.before, after: context.after) else {
            return !current.located
        }
        if span.hasWords {
            current.latest = span
            current.located = true
            current.emptiedAt = nil
            current.undone = false
        } else if current.located {
            // Before it was ever seen in place an empty gap means the host is behind, not a deletion.
            current.latest = span
            current.emptiedAt = current.emptiedAt ?? now()
        }
        return true
    }

    private func settle(_ current: Tracked, next inserted: String?, at time: TimeInterval) {
        guard current.located else { return }
        guard !current.latest.hasWords else {
            emit(DictationEditClassifier.classify(
                heard: current.heard,
                inserted: current.insertion.inserted,
                final: current.latest
            ))
            return
        }
        let emptiedAt = current.emptiedAt ?? time
        if time - emptiedAt > Self.redictationWindow {
            emitRemoval(current)
        } else if let inserted {
            emit(DictationEditClassifier.redictation(
                previousHeard: current.heard,
                previousInserted: current.insertion.inserted,
                nextInserted: inserted
            ))
        } else {
            removed = (current, emptiedAt)
        }
    }

    private func emitRemoval(_ current: Tracked) {
        emit(DictationEditClassifier.classify(
            heard: current.heard,
            inserted: current.insertion.inserted,
            final: DictationSpan(text: "", startIsCertain: true, endIsCertain: true),
            undone: current.undone
        ))
    }

    private func emit(_ result: DictationEditResult?) {
        guard let result else { return }
        onResult?(result)
    }
}

// MARK: - Folding edits into learned fixes

enum DictationLearning {
    /// Folds one dictation's outcome into the records: a count for each word substitution, then a contradiction
    /// for every record the outcome argues against. Only substitutions are kept (no inserted or deleted words).
    static func merging(_ result: DictationEditResult, into records: [LearnedDictationFix],
                        at now: TimeInterval) -> [LearnedDictationFix] {
        var records = records
        for pair in result.pairs where pair.kind == .substituted || pair.kind == .redictated {
            let heardKey = DictationText.phraseKey(pair.heard)
            let meantKey = DictationText.phraseKey(pair.meant)
            // Putting back what was heard, or a case change that isn't a capital, teaches nothing.
            guard !heardKey.isEmpty, !meantKey.isEmpty, pair.meant != pair.heard,
                  heardKey != meantKey || pair.meant.contains(where: \.isUppercase) else { continue }
            if let index = records.firstIndex(where: { $0.heard == heardKey && DictationText.phraseKey($0.meant) == meantKey }) {
                records[index].count += 1
                records[index].lastAt = now
                if pair.meant.contains(where: \.isUppercase) { records[index].meant = pair.meant }
            } else {
                records.append(LearnedDictationFix(heard: heardKey, meant: pair.meant, count: 1, lastAt: now))
            }
        }
        for index in records.indices where contradicts(result, records[index]) {
            records[index].contradictions += 1
        }
        if records.count > DictationLearningRule.maxRecords {
            let drop = records.indices
                .sorted { (records[$0].count, records[$0].lastAt) < (records[$1].count, records[$1].lastAt) }
                .prefix(records.count - DictationLearningRule.maxRecords)
            for index in drop.sorted(by: >) { records.remove(at: index) }
        }
        return records
    }

    /// The outcome shows `fix` is wrong: its heard words were kept as heard in a dictation the user corrected
    /// elsewhere, the applied fix was changed to something else, or it was fixed the other way round.
    static func contradicts(_ result: DictationEditResult, _ fix: LearnedDictationFix) -> Bool {
        let heardKey = fix.heard
        let meantKey = DictationText.phraseKey(fix.meant)
        let heardRun = heardKey.split(separator: " ").map(String.init)
        if heardKey != meantKey, result.keptHeard.contains(where: { $0.containsRun(heardRun) }) {
            return true
        }
        for pair in result.pairs where pair.kind == .substituted || pair.kind == .redictated {
            let pairHeard = DictationText.phraseKey(pair.heard)
            let pairInserted = DictationText.phraseKey(pair.inserted)
            let pairMeant = DictationText.phraseKey(pair.meant)
            let pairLetters = DictationText.letters(pair.meant)
            let fixLetters = DictationText.letters(fix.meant)
            // Extending it ("Aere" → "Aere's") isn't changing it.
            let extended = pairLetters.count > fixLetters.count && pairLetters.hasPrefix(fixLetters)
            let changedFix = pairHeard == heardKey && pairInserted == meantKey && pair.meant != fix.meant && !extended
            let reversed = pairMeant == heardKey && pairMeant != meantKey
                && (pairInserted == meantKey || pairHeard == meantKey)
            if changedFix || reversed { return true }
        }
        return false
    }
}

// MARK: - The keyboard's side: learning, history, Paste Last

/// One per keyboard view model. Remembers what the last dictation heard, follows the inserted text for edits
/// (`DictationEditTracker`), writes the history, and decides when to offer "Last Dictation" again. Never active in
/// password, code or card fields.
@MainActor
final class DictationWordsSession {
    /// A "Last Dictation" chip is offered for this long after a dictation.
    static let offerWindow: TimeInterval = 120
    /// How long after inserting a dictation the keyboard checks that it reached the field.
    static let landingCheckDelay: TimeInterval = 0.6

    let tracker: DictationEditTracker
    private let now: () -> Date

    // Storage, swappable for tests.
    var historyEnabled: () -> Bool = { AppGroupConfig.dictationHistoryEnabled }
    var appendHistory: (String, Date) -> Void = { AppGroupConfig.appendDictationHistory($0, at: $1) }
    var newestHistoryItem: () -> DictationHistoryItem? = { AppGroupConfig.dictationHistory.first }
    var learningEnabled: () -> Bool = { AppGroupConfig.learnFromDictationEdits }
    var loadRecords: () -> [LearnedDictationFix] = { AppGroupConfig.learnedDictationFixes }
    var saveRecords: ([LearnedDictationFix]) -> Void = { AppGroupConfig.learnedDictationFixes = $0 }

    /// The text around the cursor now (set by the view model).
    var contextProvider: (() -> (before: String?, after: String?))?
    /// The offer changed outside a suggestion refresh (a failed landing): redraw the bar.
    var onOfferChanged: (() -> Void)?
    /// A learned fix started or stopped applying: re-read the vocabulary.
    var onLearned: (() -> Void)?

    private var pendingHeard: String?
    /// Bumped on every keyboard appearance. A dictation from an earlier one is offered in an empty field.
    private(set) var appearanceSerial = 0
    private struct Dictation: Equatable {
        var text: String
        var at: Date
        var serial: Int
        var key: String { "\(at.timeIntervalSince1970)|\(text)" }
    }
    private var last: Dictation?
    /// The newest history item when the keyboard appeared (a dictation made in an earlier keyboard process).
    private var storedNewest: Dictation?
    private var failedLanding: Dictation?
    /// Offers already pasted (so a field emptied by Send doesn't offer the same text again).
    private var consumed: Set<String> = []
    private var landingWork: DispatchWorkItem?

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
        tracker = DictationEditTracker(now: { now().timeIntervalSince1970 })
        tracker.onResult = { [weak self] result in self?.learn(from: result) }
        if Self.isUnitTesting { useMemoryStorage() }
    }

    /// The keyboard's session. iOS makes a new keyboard view controller (and view model) for almost every
    /// presentation in one extension process, so the last dictation and the one being followed live here, once
    /// per process. Unit tests get a fresh one per view model.
    static func forKeyboard() -> DictationWordsSession {
        if isUnitTesting { return DictationWordsSession() }
        return shared
    }

    private static let shared = DictationWordsSession()

    /// Unit tests run many view models against one simulator-wide App Group: keep their history and fixes in
    /// memory so no test sees another's dictations (a stray "Last Dictation" chip would change the bar).
    /// (The keyboard extension of a UI test run may see the same variable: it is the real keyboard, `.appex`.)
    static let isUnitTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        && !Bundle.main.bundlePath.hasSuffix(".appex")

    func useMemoryStorage(history: Bool = true) {
        var items: [DictationHistoryItem] = []
        var records: [LearnedDictationFix] = []
        appendHistory = { text, date in items = DictationHistory.adding(text, at: date, to: items) }
        newestHistoryItem = { items.first }
        historyEnabled = { history }
        loadRecords = { records }
        saveRecords = { records = $0 }
        learningEnabled = { true }
    }

    // MARK: Pipeline

    func didAppear() {
        appearanceSerial += 1
        failedLanding = nil
        // Read once per appearance: the bar asks for the offer on every refresh (every keystroke).
        storedNewest = historyEnabled() ? newestHistoryItem().map { Dictation(text: $0.text, at: $0.at, serial: -1) } : nil
    }

    /// The finished transcript, before cleanup: remembers what was heard and applies My Words and learned fixes.
    func prepare(_ transcript: String) -> String {
        pendingHeard = transcript
        settleTracked()
        return spelled(transcript)
    }

    private func settleTracked() {
        if tracker.isTracking, let context = contextProvider?(), context.before != nil || context.after != nil {
            let hasText = !(context.before ?? "").isEmpty || !(context.after ?? "").isEmpty
            tracker.settleBeforeNextDictation(.init(before: context.before, after: context.after, hasText: hasText))
        }
    }

    /// My Words, learned fixes and the field's words, for a transcript that isn't followed for fixes.
    func spelled(_ transcript: String) -> String {
        let result = DictationVocabulary.current.applyReporting(to: transcript)
        if result.usedMyWords {
            KeyboardEventChannel.post(.vocabularyWordUsed) // lesson event
        }
        if result.usedLearned {
            KeyboardEventChannel.post(.learnedFixApplied) // lesson event
        }
        return DictationVocabulary.current.applyFieldWords(result.text) // the text field's words (FieldVocabulary)
    }

    /// After cleanup: your spellings again (cleanup may have changed their case).
    func finalSpelling(_ text: String) -> String {
        DictationVocabulary.current.finalSpelling(text)
    }

    /// A dictation went in: `inserted` exactly as sent (with any separating space), `body` the dictated text,
    /// `before` / `after` the text around the cursor just before it.
    func didInsert(_ inserted: String, body: String, before: String?, after: String?, isPrivate: Bool) {
        let heard = pendingHeard
        pendingHeard = nil
        guard !isPrivate else {
            tracker.reset()
            return
        }
        if learningEnabled() {
            let hasText = !(before ?? "").isEmpty || !(after ?? "").isEmpty
            tracker.willInsert(heard: heard, inserted: inserted,
                               context: .init(before: before, after: after, hasText: hasText))
        } else {
            tracker.reset()
        }
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let date = now()
        last = Dictation(text: text, at: date, serial: appearanceSerial)
        failedLanding = nil
        if historyEnabled() { appendHistory(text, date) }
        scheduleLandingCheck(inserted: inserted, before: before)
    }

    /// Typing is about to go in during a dictation: the dictation before it is settled, and nothing is followed until the
    /// next whole one, so what is typed between dictated words is never taken for a fix.
    func settleBeforeTyping() {
        settleTracked()
        tracker.reset()
        pendingHeard = nil
    }

    /// A piece of a dictation that typing ended has its text: history and Paste Last, one entry each. Nothing is learned
    /// from it, and there is no landing check (its words were in the field all along).
    func didPlacePiece(_ text: String, isPrivate: Bool) {
        pendingHeard = nil
        tracker.reset()
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isPrivate, !text.isEmpty else { return }
        let date = now()
        last = Dictation(text: text, at: date, serial: appearanceSerial)
        failedLanding = nil
        if historyEnabled() { appendHistory(text, date) }
    }

    /// The field changed (typing, the host, a cursor move).
    func observe(before: String?, after: String?, hasText: Bool, fromKeys: Bool, isPrivate: Bool) {
        guard !isPrivate else {
            tracker.reset()
            return
        }
        guard tracker.isTracking else { return }
        tracker.observe(.init(before: before, after: after, hasText: hasText), fromKeys: fromKeys)
    }

    /// The keyboard is going away: settle the dictation being followed with what was last seen.
    func keyboardWillHide() {
        landingWork?.cancel()
        landingWork = nil
        pendingHeard = nil
        tracker.finish(nil)
    }

    private func learn(from result: DictationEditResult) {
        guard learningEnabled() else { return }
        let records = loadRecords()
        let next = DictationLearning.merging(result, into: records, at: now().timeIntervalSince1970)
        guard next != records else { return }
        saveRecords(next)
        if DictationLearningRule.active(next).map(\.id) != DictationLearningRule.active(records).map(\.id) {
            AppGroupConfig.appendLog("Words", "Learned fixes changed: \(DictationLearningRule.active(next).count) active")
            onLearned?()
        }
    }

    // MARK: Landing check

    private func scheduleLandingCheck(inserted: String, before: String?) {
        landingWork?.cancel()
        // A host that shows no text around the cursor can't be checked.
        guard let before, let dictation = last else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.last == dictation, let now = self.contextProvider?().before else { return }
                guard !Self.didLand(inserted: inserted, before: before, now: now) else { return }
                AppGroupConfig.appendLog("Words", "A dictation didn't reach the field: offering Last Dictation")
                self.failedLanding = dictation
                self.onOfferChanged?()
            }
        }
        landingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.landingCheckDelay, execute: work)
    }

    /// Whether a dictation reached the field: the text before the cursor ends with it, or changed at all (the user
    /// or the host moved on). Only an unchanged field counts as a dictation that didn't go in.
    static func didLand(inserted: String, before: String, now: String) -> Bool {
        if KeyboardViewModel.contextStillEnds(now, with: inserted) { return true }
        return now != before
    }

    // MARK: Paste Last

    /// The dictation to offer as a "Last Dictation" chip, or nil: only one that didn't reach the field, until the
    /// next input (`dropBarOffer`). An earlier dictation is no longer offered in an empty field: the bar's chips
    /// stayed in the way of the suggestions (owner, 2026-11-29); it's in the ••• menu (Paste Last Dictation).
    func pasteOffer(before: String, after: String?) -> String? {
        guard let failed = failedLanding else { return nil }
        if now().timeIntervalSince(failed.at) > Self.offerWindow || Self.ends(before, with: failed.text) {
            if Self.ends(before, with: failed.text) {
                KeyboardEventChannel.post(.pastedLastDictation) // lesson event: the Last Dictation chip, after a dictation that didn't land
            }
            failedLanding = nil
            return nil
        }
        return failed.text
    }

    /// Typing, a suggestion or a new dictation: the bar's "Last Dictation" chip goes (the menu still has it).
    func dropBarOffer() {
        guard failedLanding != nil else { return }
        failedLanding = nil
        onOfferChanged?()
    }

    /// The last dictation at any age (history, or this session's when history is off), for the ••• menu.
    var lastDictationText: String? { newestDictation()?.text }

    /// Paste Last was used: don't offer the same text again.
    func markPasted() {
        if let candidate = newestDictation() { consumed.insert(candidate.key) }
        failedLanding = nil
    }

    private func newestDictation() -> Dictation? {
        switch (last, storedNewest) {
        case let (last?, stored?): return stored.at > last.at.addingTimeInterval(0.5) ? stored : last
        case let (last?, nil): return last
        case let (nil, stored): return stored
        }
    }

    private static func ends(_ context: String, with text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return context.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasSuffix(trimmed.lowercased())
    }
}

/// An entry for the suggestion bar's ••• menu (wired in by the bar's menu; see `wordsMoreMenuEntries()`).
struct WordsMoreMenuEntry: Identifiable {
    var id: String
    var title: String
    var systemImage: String
    /// nil: an action, not a switch.
    var isOn: Bool?
    var perform: () -> Void
}
