import Foundation
import QuartzCore
import UIKit
#if canImport(FoundationModels)
import FoundationModels
#endif

// Voice features of the dictation pipeline (docs/research/voice-commands-and-live-text.md):
// - A1 live words in the field: the live caption streamed into the host as marked text, swapped for the final
//   Parakeet + cleanup text at the end (`LiveFieldText`, `voiceUpdateLiveText`, `voiceCommitLiveText`).
// - A2 voice commands: "delete that", "delete", "clear", "clear all", "undo", "stop", "send", each said on its own
//   (`VoiceCommandParser`, `LiveCommandSpotter`), with an exact undo (`VoiceEditLedger`).
// - A3 edit by voice: "change Saturday to Sunday", "make it shorter" on the selection or the last dictation
//   (`VoiceEditInstruction`, `VoiceEditRewriter`).
// - Open mic: double-tap the mic; no silence stop, "stop" or leaving the field ends it.
// The pure parts are unit tested in `VoiceDictationTests`; the view model wiring is the extension at the end.

// MARK: - Voice commands (A2)

enum VoiceCommand: String, Equatable, CaseIterable {
    /// "delete that": the last thing Aere dictated (or the host's selection).
    case deleteThat
    /// "delete": the last word.
    case deleteWord
    /// "clear": the last sentence.
    case clear
    /// "clear all": the whole field.
    case clearAll
    /// "undo": reverses the last voice edit or dictation.
    case undo
    /// "stop": ends dictation (open mic included).
    case stop
    /// "send": a return, only where the return key is Send.
    case send

    /// Every phrase, normalized (`VoiceCommandParser.normalized`).
    static let phrases: [String: VoiceCommand] = [
        "delete that": .deleteThat, "delete this": .deleteThat, "delete it": .deleteThat, "scratch that": .deleteThat,
        "delete": .deleteWord, "delete word": .deleteWord, "delete last word": .deleteWord,
        "delete the last word": .deleteWord, "backspace": .deleteWord,
        "clear": .clear, "clear that": .clear, "clear sentence": .clear, "clear last sentence": .clear,
        "clear the last sentence": .clear,
        "clear all": .clearAll, "clear everything": .clearAll, "delete everything": .clearAll, "delete all": .clearAll,
        "undo": .undo, "undo that": .undo,
        "stop": .stop, "stop dictation": .stop, "stop dictating": .stop, "stop listening": .stop,
        "send": .send, "send it": .send, "send that": .send, "send message": .send, "send the message": .send,
    ]

    /// The longest phrase in words, for the live spotter's window.
    static let longestPhrase = phrases.keys.map { $0.split(separator: " ").count }.max() ?? 1
}

/// What one dictation does once commands are taken out: run `before` (on the text already in the field), insert
/// `text`, then run `after` ("send", "stop"). A "send" in the middle of a dictation starts a new batch.
struct VoiceBatch: Equatable {
    var before: [VoiceCommand] = []
    var text = ""
    var after: [VoiceCommand] = []

    var isEmpty: Bool { before.isEmpty && after.isEmpty && text.isEmpty }
}

/// Finds spoken commands in a finished dictation. A command counts only as a whole sentence of its own ("Hi Sam.
/// Delete that."), the engines' sentence ends standing for pauses (the same rule `SpokenSymbols` uses), or, when
/// the live spotter heard it at a real pause (`liveCommand`), as the last words of the dictation. "I'll send it
/// tomorrow", "delete the photo" and "clear skies" are words.
enum VoiceCommandParser {
    /// Lower case, letters, digits and apostrophes only, single spaces.
    static func normalized(_ text: String) -> String {
        let folded = text.lowercased().replacingOccurrences(of: "’", with: "'")
        let kept = folded.map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    static func command(for utterance: String) -> VoiceCommand? {
        VoiceCommand.activePhrases[normalized(utterance)]
    }

    /// The text's sentences, each with its end mark and the spaces / line breaks after it.
    static func sentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            current.append(c)
            let ends: Bool
            if c == "\n" {
                ends = true
            } else if ".!?…".contains(c) {
                let next = i + 1 < chars.count ? chars[i + 1] : " "
                ends = next.isWhitespace || "\"”)".contains(next)
            } else {
                ends = false
            }
            if ends {
                // Keep the closing quote and spaces (not line breaks: each is its own boundary) with this sentence.
                while i + 1 < chars.count, chars[i + 1] == " " || "\"”)".contains(chars[i + 1]) {
                    i += 1
                    current.append(chars[i])
                }
                result.append(current)
                current = ""
            }
            i += 1
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// `sentence` without a trailing `command` phrase ("Hi Sam send" → "Hi Sam"), nil when it doesn't end with one.
    static func removingTrailing(_ command: VoiceCommand, from sentence: String) -> String? {
        let words = normalized(sentence).split(separator: " ").map(String.init)
        for (phrase, value) in VoiceCommand.activePhrases where value == command {
            let phraseWords = phrase.split(separator: " ").map(String.init)
            guard words.count > phraseWords.count, Array(words.suffix(phraseWords.count)) == phraseWords else { continue }
            // Cut the original text before the phrase's first word, counting words from the end.
            var remaining = phraseWords.count
            var index = sentence.endIndex
            var inWord = false
            while index > sentence.startIndex {
                let previous = sentence.index(before: index)
                let isWordChar = sentence[previous].isLetter || sentence[previous].isNumber || sentence[previous] == "'"
                    || sentence[previous] == "’"
                if isWordChar { inWord = true } else if inWord {
                    remaining -= 1
                    inWord = false
                    if remaining == 0 { break }
                }
                index = previous
            }
            var rest = String(sentence[..<index])
            while let last = rest.last, last.isWhitespace || ",;:–-".contains(last) { rest.removeLast() }
            return rest
        }
        return nil
    }

    private enum Item: Equatable {
        case text(String)
        case command(VoiceCommand)
    }

    static func batches(_ text: String, liveCommand: VoiceCommand? = nil) -> [VoiceBatch] {
        var items: [Item] = sentences(text).map { sentence in
            command(for: sentence).map(Item.command) ?? .text(sentence)
        }
        // The spotter heard the command at a pause, so it ends the dictation even without the engine's period.
        if let live = liveCommand, case .text(let last)? = items.last, let rest = removingTrailing(live, from: last) {
            items.removeLast()
            if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { items.append(.text(rest)) }
            items.append(.command(live))
        }
        var batches = [VoiceBatch()]
        var parts: [String] = []
        func close() { batches[batches.count - 1].text = parts.joined().trimmingCharacters(in: .whitespacesAndNewlines) }
        for item in items {
            switch item {
            case .text(let sentence):
                parts.append(sentence)
            case .command(let command):
                switch command {
                case .send, .stop:
                    close()
                    batches[batches.count - 1].after.append(command)
                    parts = []
                    batches.append(VoiceBatch())
                case .clearAll:
                    parts = []
                    batches[batches.count - 1].before.append(.clearAll)
                case .deleteThat, .clear, .undo:
                    // Inside the dictation: drops what was just said. Before any words: acts on the field.
                    if parts.isEmpty {
                        batches[batches.count - 1].before.append(command)
                    } else {
                        parts.removeLast()
                    }
                case .deleteWord:
                    if let last = parts.popLast() {
                        let kept = VoiceTextEdits.droppingLastWord(last)
                        if !kept.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(kept + " ") }
                    } else {
                        batches[batches.count - 1].before.append(command)
                    }
                }
            }
        }
        close()
        if batches.count > 1, batches.last?.isEmpty == true { batches.removeLast() }
        return batches
    }
}

// MARK: - Text edits (pure)

enum VoiceTextEdits {
    /// The text without its last word (and the spaces and marks stuck to it): "see you there." → "see you ".
    static func droppingLastWord(_ text: String) -> String {
        String(text.dropLast(lastWordLength(text)))
    }

    /// How many characters "delete" removes from the end of `text`: trailing spaces, the last word and the
    /// punctuation stuck to it ("there." in "see you there. "). A space before the word stays.
    static func lastWordLength(_ text: String) -> Int {
        var chars = Array(text)
        var count = 0
        while let last = chars.last, last == " " || last == "\t" {
            chars.removeLast()
            count += 1
        }
        if let last = chars.last, last == "\n" { return count + 1 }
        while let last = chars.last, !last.isLetter, !last.isNumber, !last.isWhitespace {
            chars.removeLast()
            count += 1
        }
        while let last = chars.last, !last.isWhitespace {
            chars.removeLast()
            count += 1
        }
        return count
    }

    /// How many characters "clear" removes: the last sentence, back to the end of the one before it (which stays,
    /// with no space after it). "Hi there. How are you?" → " How are you?" (13).
    static func lastSentenceLength(_ text: String) -> Int {
        let chars = Array(text)
        var end = chars.count
        while end > 0, chars[end - 1].isWhitespace, chars[end - 1] != "\n" { end -= 1 }
        // Skip the sentence's own end marks.
        var i = end
        while i > 0, ".!?…\"”)".contains(chars[i - 1]) { i -= 1 }
        while i > 0 {
            let c = chars[i - 1]
            if c == "\n" { break }
            if ".!?…".contains(c) { break }
            i -= 1
        }
        // Keep the line break or end mark; drop the spaces after it.
        return chars.count - i
    }

    /// The edited text with `old` turned into `new` at its last whole-word match, ignoring case (a capitalized match
    /// gets a capitalized replacement). Nil when `old` isn't in `text`.
    static func replacing(_ old: String, with new: String, in text: String) -> String? {
        let needle = old.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !needle.isEmpty else { return nil }
        let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: needle) + "(?![\\p{L}\\p{N}])"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let match = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).last else { return nil }
        let found = ns.substring(with: match.range)
        var replacement = new.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = replacement.last, ".,!?;:".contains(last), !needle.contains(last) { replacement.removeLast() }
        if let first = found.first, first.isUppercase, let r = replacement.first, r.isLowercase {
            replacement = r.uppercased() + replacement.dropFirst()
        }
        return ns.replacingCharacters(in: match.range, with: replacement)
    }

    /// Whether the text before the cursor (maybe cut short by the host) still ends with `tail`.
    static func contextEnds(_ context: String, with tail: String) -> Bool {
        if tail.isEmpty { return true }
        if context.hasSuffix(tail) { return true }
        return !context.isEmpty && context.count < tail.count && tail.hasSuffix(context)
    }
}

// MARK: - Edit ledger (exact undo)

/// What Aere did to the end of the text before the cursor, newest last: each record took `removed` out and put `added`
/// in. Undo takes `added` out and puts `removed` back, but only while the field still ends the way Aere left it
/// (`tail`), so it never deletes what the user typed since. In memory only; reset for each new field.
struct VoiceEditLedger: Equatable {
    struct Record: Equatable {
        enum Kind: Equatable { case dictation, command(VoiceCommand), edit }
        var kind: Kind
        var removed: String
        var added: String
        /// The end of the text before the cursor right after the edit.
        var tail: String
    }

    static let tailLength = 48
    static let capacity = 24
    private(set) var records: [Record] = []

    mutating func record(_ kind: Record.Kind, removed: String, added: String, contextAfter: String) {
        guard !removed.isEmpty || !added.isEmpty else { return }
        records.append(Record(kind: kind, removed: removed, added: added, tail: String(contextAfter.suffix(Self.tailLength))))
        if records.count > Self.capacity { records.removeFirst(records.count - Self.capacity) }
    }

    /// The last record, if the field still ends the way it left it.
    func undoable(context: String) -> Record? {
        guard let last = records.last, VoiceTextEdits.contextEnds(context, with: last.tail) else { return nil }
        return last
    }

    mutating func popUndoable(context: String) -> Record? {
        guard let last = undoable(context: context) else { return nil }
        records.removeLast()
        return last
    }

    /// The last dictation (or edit of one) still at the end of the field: what "delete that" and edits act on.
    func lastDictation(context: String) -> Record? {
        guard let last = records.last, last.kind == .dictation || last.kind == .edit, !last.added.isEmpty,
              VoiceTextEdits.contextEnds(context, with: last.tail) else { return nil }
        return last
    }

    /// A dictated piece got its final text after more was typed or said (`DictationTyping`).
    mutating func replaceDictation(_ old: String, with new: String, contextAfter: String) {
        guard let index = records.lastIndex(where: { $0.kind == .dictation && $0.added == old }) else { return }
        records[index].added = new
        records[index].tail = String(contextAfter.suffix(Self.tailLength))
    }

    /// "Undo Cleanup" swapped the last dictation's text for what was said.
    mutating func replaceLastAdded(_ old: String, with new: String, contextAfter: String) {
        guard let index = records.indices.last, records[index].added == old else { return }
        records[index].added = new
        records[index].tail = String(contextAfter.suffix(Self.tailLength))
    }

    mutating func reset() { records.removeAll() }
}

// MARK: - Live command spotter

/// Hears a command in the live caption at a real pause: the caption's words stop changing for `pause` seconds, and
/// the words since the previous pause (or the start) are exactly a command. So the command needs a pause on both sides,
/// like Pixel's "send" said as its own utterance.
struct LiveCommandSpotter {
    var pause: TimeInterval = 1.0
    private var words: [String] = []
    private var changedAt: TimeInterval = 0
    /// Words before the last pause.
    private var boundary = 0
    private var handledChangeAt: TimeInterval = -1

    init(pause: TimeInterval = 1.0, startedAt: TimeInterval) {
        self.pause = pause
        changedAt = startedAt
    }

    mutating func update(_ caption: String, at now: TimeInterval) {
        let next = VoiceCommandParser.normalized(caption).split(separator: " ").map(String.init)
        guard next != words else { return }
        words = next
        changedAt = now
        boundary = min(boundary, words.count)
    }

    /// Call often (every 0.25 s); returns a command once per pause.
    mutating func tick(at now: TimeInterval) -> VoiceCommand? {
        guard now - changedAt >= pause, handledChangeAt != changedAt else { return nil }
        handledChangeAt = changedAt
        let utterance = words[boundary...]
        boundary = words.count
        guard !utterance.isEmpty, utterance.count <= VoiceCommand.activeLongestPhrase else { return nil }
        return VoiceCommand.activePhrases[utterance.joined(separator: " ")]
    }
}

// MARK: - Live words in the field (A1)

/// The marked text Aere shows in the host while recording, and the check that the host really shows it.
struct LiveFieldText: Equatable {
    /// The text before the cursor when recording started (the marked text goes after it).
    let startContext: String
    /// The start of the text after the cursor then (nil: the host didn't say).
    private let startAfter: String?
    /// The text before the cursor as the host showed it then, where the keyboard knows better (a host that shows none).
    private let hostStart: String
    /// What is marked in the host now ("" before the first words).
    private(set) var marked = ""
    /// The caption those words came from.
    private(set) var markedCaption = ""
    /// Recent marked strings, for a host whose context lags behind.
    private(set) var recent: [String] = [""]
    private var mismatches = 0
    private(set) var failed = false

    // What the host has shown while words were marked, for telling a moved cursor from a host that shows nothing useful.
    /// It showed the text from before the dictation, with or without the marked words.
    private var everAgreed = false
    /// Before the first words it showed the text they go after.
    private var showedStart = false
    private var afterAgreed = false
    private var hadText = false
    /// Since when it has left the marked words out, and for how long it had when last looked at.
    private var omittedSince: CFTimeInterval?
    private var omittedFor: CFTimeInterval = 0

    private static let recentLimit = 6
    private static let afterLength = 16
    /// Leaving the words out for longer than this is how the host is, not a lag.
    private static let omitsFor = HostTextShadow.maxLagSeconds

    init(startContext: String, startAfter: String? = nil, hostStart: String? = nil) {
        self.startContext = startContext
        self.hostStart = Self.normalized(String((hostStart ?? startContext).suffix(VoiceEditLedger.tailLength)))
        self.startAfter = startAfter.map { String($0.prefix(Self.afterLength)) }
    }

    /// The marked text for a caption: spaced and cased for where it lands (as the final insert will be), numbers and
    /// emails formatted, lists left for the end.
    func display(for caption: String, formats: Bool, commands: Bool = true) -> String {
        let spoken = commands ? Self.withoutTrailingCommand(caption) : caption
        let body = formats ? SpokenFormatting.apply(spoken, lists: false) : spoken
        let (framing, text) = DictationFraming.split(body)
        return KeyboardViewModel.composeDictationInsertion(text, framing: framing, context: startContext)
    }

    /// The caption without its last sentences that are (or are becoming) voice commands ("Delete", "Delete that",
    /// "Send", "Send. Stop"): commands are never shown as words in the field, so nothing has to be taken out of it
    /// before they run.
    static func withoutTrailingCommand(_ caption: String) -> String {
        var sentences = VoiceCommandParser.sentences(caption)
        var stripped = false
        while let last = sentences.last {
            let words = VoiceCommandParser.normalized(last)
            guard !words.isEmpty,
                  VoiceCommand.activePhrases.keys.contains(where: { $0 == words || $0.hasPrefix(words + " ") }) else { break }
            sentences.removeLast()
            stripped = true
        }
        return stripped ? sentences.joined().trimmingCharacters(in: .whitespaces) : caption
    }

    /// Whether the host's text before the cursor agrees with what was marked (nil context: can't tell): it ends with a
    /// recent marked string, or, in hosts that leave marked text out of `documentContextBeforeInput` (measured: a UIKit
    /// text view in the iOS 27.3 simulator), it is still the text from before the dictation. Anything else (the cursor
    /// moved, the host committed the words somewhere) is `.unsure` once, when nothing more is marked, and twice in a row
    /// `.failed` for a host that never agreed: the bar caption takes over. One that did has moved its cursor
    /// (`cursorLeft`).
    enum HostCheck { case agrees, unsure, failed }

    mutating func check(host: String?, after: String? = nil, hasText: Bool = false, now: CFTimeInterval = 0) -> HostCheck {
        guard !failed else { return .failed }
        guard let host else { return .agrees }
        guard !marked.isEmpty else {
            showedStart = !hostStart.isEmpty && showsStart(host)
            return .agrees
        }
        let showsWords = showsMarkedWords(host)
        if showsWords || showsStart(host) {
            mismatches = 0
            everAgreed = true
            if showsWords {
                omittedSince = nil
                omittedFor = 0
            } else {
                let since = omittedSince ?? now
                omittedSince = since
                omittedFor = now - since
            }
            if hasText { hadText = true }
            if let after, let startAfter, String(after.prefix(Self.afterLength)) == startAfter { afterAgreed = true }
            return .agrees
        }
        mismatches += 1
        if mismatches >= 2, !everAgreed || (hasSameTextAfter(after) && rewritesWords(host)) { failed = true }
        return failed ? .failed : .unsure
    }

    /// Whether the cursor is no longer right after the marked words, for a host that has shown it there: the text before
    /// it is another, the text after it is another (a tap before the words, where a host that leaves them out shows the
    /// same text before the cursor), such a host shows them after all (it has committed them), or the field is empty.
    func cursorLeft(host: String?, after: String?, hasText: Bool) -> Bool {
        guard !failed, !marked.isEmpty, let host else { return false }
        let showsWords = showsMarkedWords(host)
        guard showsWords || showsStart(host) else {
            let sameAfter = hasSameTextAfter(after)
            if sameAfter, rewritesWords(host) || (after != nil && startAfter != nil && isBehind(host)) { return false }
            // Never seen with these words up: only when the text around them is another.
            return everAgreed || (showedStart && (!sameAfter || !Self.normalized(host).contains(hostStart.suffix(24))))
        }
        guard everAgreed else { return false }
        if afterAgreed, let after, let startAfter, String(after.prefix(Self.afterLength)) != startAfter { return true }
        if hadText, !hasText { return true }
        // It left the words out all along and now shows the newest ones: it has committed them, right where the cursor is.
        // A slow app that catches up has been behind for less, and may show older ones.
        return omittedFor > Self.omitsFor
            && VoiceTextEdits.contextEnds(Self.normalized(host), with: hostStart + Self.normalized(marked))
    }

    /// The text after the cursor is still the one from before the dictation (none and nil are the same: hosts say either).
    private func hasSameTextAfter(_ after: String?) -> Bool {
        Self.normalized(String((after ?? "").prefix(Self.afterLength))) == Self.normalized(startAfter ?? "")
    }

    /// The text from before the dictation, then marked words.
    private func showsMarkedWords(_ host: String) -> Bool {
        let host = Self.normalized(host)
        return recent.contains { !$0.isEmpty && VoiceTextEdits.contextEnds(host, with: hostStart + Self.normalized($0)) }
    }

    /// The text from before the dictation alone.
    private func showsStart(_ host: String) -> Bool {
        hostStart.isEmpty ? host.isEmpty : VoiceTextEdits.contextEnds(Self.normalized(host), with: hostStart)
    }

    /// What the host shows after the text from before the dictation; nil when that isn't there.
    private func textAfterStart(_ host: String) -> String? {
        let host = Self.normalized(host)
        guard !hostStart.isEmpty else { return host }
        guard let start = host.range(of: hostStart.suffix(24), options: .backwards) else { return nil }
        return String(host[start.upperBound...])
    }

    /// The marked words, but spelled a little otherwise: the host rewrites them (its own substitutions). Words that only stop
    /// early are no respelling: that is a cursor inside them. Ask only when the text after the cursor hasn't changed.
    private func rewritesWords(_ host: String) -> Bool {
        guard let text = textAfterStart(host) else { return false }
        func letters(_ text: String) -> [Character] { Array(text.lowercased()).filter { $0.isLetter || $0.isNumber } }
        let shown = letters(text), words = letters(marked)
        guard !shown.isEmpty else { return false }
        if shown == words { return true }
        guard !words.starts(with: shown) else { return false }
        let start = zip(shown, words).prefix { $0 == $1 }.count
        let end = zip(shown.dropFirst(start).reversed(), words.dropFirst(start).reversed()).prefix { $0 == $1 }.count
        let longest = max(shown.count, words.count), different = longest - start - end
        return different <= 3 && different * 2 <= longest
    }

    /// Only the start of the marked words: a host still catching up, when the text after the cursor is the same.
    private func isBehind(_ host: String) -> Bool {
        guard let text = textAfterStart(host), !text.isEmpty else { return false }
        return Self.normalized(marked).hasPrefix(text)
    }

    /// Hosts may show a no-break space for a space and a curly apostrophe for a straight one.
    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "’", with: "'")
    }

    mutating func didMark(_ text: String, caption: String = "") {
        marked = text
        markedCaption = caption
        recent.append(text)
        if recent.count > Self.recentLimit { recent.removeFirst() }
    }

    /// The marked words stand for this longer caption too (a command at its end isn't shown).
    mutating func didShow(_ caption: String) { markedCaption = caption }

    /// The words of `caption` said after the ones marked last.
    func wordsNotMarked(in caption: String) -> String {
        let shown = markedCaption.split(whereSeparator: \.isWhitespace).count
        return caption.split(whereSeparator: \.isWhitespace).dropFirst(shown).joined(separator: " ")
    }

    mutating func fail() { failed = true }
}

// MARK: - Edit by voice (A3)

enum VoiceEditInstruction: Equatable {
    /// "change Saturday to Sunday", "replace the cat with the dog": done without a model.
    case replace(String, String)
    /// "add a pizza emoji".
    case addEmoji(String)
    /// Anything for the model: "make it shorter", "make it more professional".
    case rewrite(String)

    var needsModel: Bool {
        if case .rewrite = self { return true }
        return false
    }

    /// Phrases that start an instruction even without the explicit Edit mode, said as a whole dictation right after
    /// one (or over a selection). Kept narrow so a dictated sentence is rarely taken for one.
    static let rewriteStarts: [String] = [
        "make it ", "make this ", "make that ", "make the message ", "make the text ", "make my message ",
        "rewrite it", "rewrite this", "rewrite that", "rephrase it", "rephrase this", "rephrase that",
        "turn it into ", "turn this into ", "turn that into ", "shorten it", "shorten this", "shorten that",
        "translate it ", "translate this ", "translate that ", "fix the spelling", "fix the grammar",
        "fix spelling", "fix grammar", "say it more ", "say that more ", "say it in a more ",
    ]

    /// The instruction in a dictation, or nil. `explicit` (the Edit mode): anything is an instruction.
    static func parse(_ text: String, explicit: Bool) -> VoiceEditInstruction? {
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { return nil }
        let lower = plain.lowercased().replacingOccurrences(of: "’", with: "'")
        let stripped = lower.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        // change / replace X to / with Y
        if let match = stripped.firstMatch(of: #/^(?:please )?(?:change|replace|swap|switch) (.+?) (?:to|with|into|for) (.+)$/#) {
            let old = String(match.1).trimmingCharacters(in: .whitespaces)
            let new = String(match.2).trimmingCharacters(in: .whitespaces)
            // Keep the case the speaker's engine wrote for the new words ("Sunday").
            let newOriginal = originalCase(of: new, in: plain) ?? new
            let oldOriginal = originalCase(of: old, in: plain) ?? old
            // "change it to the past tense" is for the model.
            if ["it", "this", "that", "everything", "all of it"].contains(old) { return .rewrite(plain) }
            if !old.isEmpty, !new.isEmpty, old.split(separator: " ").count <= 6 {
                return .replace(stripQuotes(oldOriginal), stripQuotes(newOriginal))
            }
        }
        // add a(n) / some X emoji(s)
        if let match = stripped.firstMatch(of: #/^(?:please )?add (?:a |an |the |some )?(.+?) emojis?$/#) {
            let name = VoiceCommandParser.normalized(String(match.1)).split(separator: " ").map(String.init)
            if let glyph = SpokenSymbols.emoji(named: name) { return .addEmoji(glyph) }
            return .rewrite(plain)
        }
        // "add a pizza emoji" after `SpokenSymbols`: "add a 🍕".
        if let match = stripped.firstMatch(of: #/^(?:please )?add (?:a |an |the |some )?(\S+)$/#),
           String(match.1).allSatisfy(DictationCleanupOutputCheck.isEmoji) {
            return .addEmoji(String(match.1))
        }
        if stripped == "add an emoji" || stripped == "add emoji" || stripped == "add some emoji" || stripped == "add emojis" {
            return .rewrite(plain)
        }
        if rewriteStarts.contains(where: { stripped.hasPrefix($0) || stripped == $0.trimmingCharacters(in: .whitespaces) }) {
            return .rewrite(plain)
        }
        return explicit ? .rewrite(plain) : nil
    }

    /// Whether a caption still being said could become an instruction: one sentence starting like one.
    static func mayBegin(_ caption: String) -> Bool {
        guard VoiceCommandParser.sentences(caption).count <= 1 else { return false }
        let first = VoiceCommandParser.normalized(caption).split(separator: " ").first.map(String.init) ?? ""
        return ["change", "replace", "swap", "switch", "make", "rewrite", "rephrase", "turn", "shorten", "translate",
                "fix", "add", "say", "please"].contains(first)
    }

    /// Whether a live caption may be (or become) an instruction, judged the way the final text will be: without the
    /// commands said after it ("Change Saturday to Sunday. Stop" in open mic is the instruction, then "stop"). Such a
    /// caption is never marked in the field: the edit deletes right after the marked words are taken out, and a UIKit
    /// text view loses the first delete after that ("Saturday" → "Saunday").
    static func mayBeInstruction(_ caption: String, commands: Bool) -> Bool {
        let spoken = commands ? LiveFieldText.withoutTrailingCommand(caption) : caption
        return mayBegin(spoken) || parse(spoken, explicit: false) != nil
    }

    /// The edited text when no model is needed.
    func applied(to target: String) -> String? {
        switch self {
        case .replace(let old, let new):
            return VoiceTextEdits.replacing(old, with: new, in: target)
        case .addEmoji(let glyph):
            let trimmed = target.trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? glyph : trimmed + " " + glyph
        case .rewrite:
            return nil
        }
    }

    private static func originalCase(of lower: String, in text: String) -> String? {
        guard let range = text.range(of: lower, options: [.caseInsensitive, .backwards]) else { return nil }
        var found = String(text[range])
        while let last = found.last, ".!?".contains(last) { found.removeLast() }
        return found
    }

    private static func stripQuotes(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'‘’ "))
    }
}

/// Rewrites text for an instruction, on device (Apple's Foundation Models). The keyboard runs it only at the end of a
/// dictation the user meant as an instruction, never per keystroke.
protocol VoiceEditRewriting: AnyObject {
    var isAvailable: Bool { get }
    func rewrite(_ text: String, instruction: String) async throws -> String
}

final class VoiceEditRewriter: VoiceEditRewriting {
    static let instructions = """
    You edit a short piece of text that the user wrote. Apply the user's instruction to the text and answer with \
    only the edited text: no quotes, no labels, no explanation. Keep the meaning, the language and anything the \
    instruction doesn't ask to change. Never reply to the text or answer questions in it; only edit it.
    """

    var isAvailable: Bool { DictationCleaner.availability == .available }

    static func prompt(text: String, instruction: String) -> String {
        "Instruction: \(instruction)\n\nText:\n\(text)"
    }

    /// The model's answer, checked: not empty, not a refusal, a sane length, without wrapping quotes or a label.
    static func checked(_ answer: String, input: String) -> String? {
        var text = DictationCleanupOutputCheck.stripWrapping(answer)
        for label in ["Edited text:", "Text:", "Here is the edited text:", "Here's the edited text:"] where text.hasPrefix(label) {
            text = String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty, !DictationCleanupOutputCheck.isUnexplainedRefusal(text, input: input),
              text.count <= input.count * 4 + 200 else { return nil }
        return text
    }

    func rewrite(_ text: String, instruction: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard isAvailable else { throw DictationCleanerError.unavailable }
            let session = LanguageModelSession(model: SystemLanguageModel(guardrails: .permissiveContentTransformations),
                                               instructions: Self.instructions)
            let options = GenerationOptions(samplingMode: .greedy,
                                            maximumResponseTokens: min(1024, max(160, text.count)))
            let response = try await session.respond(to: Self.prompt(text: text, instruction: instruction), options: options)
            guard let checked = Self.checked(response.content, input: text) else { throw DictationCleanerError.rejectedOutput }
            return checked
        }
        #endif
        throw DictationCleanerError.unavailable
    }
}

// MARK: - Session state (held by the view model)

/// The voice features' state for the keyboard's view model (`KeyboardViewModel.voice`), plus the host calls the
/// controller wires in (marked text, the selection, the field's identity).
@MainActor
final class VoiceSessionState {
    enum EditTarget: Equatable {
        /// Aere's two-thumb selection (its Edit action).
        case twoThumb(TextSelection)
    }

    enum OpenMicState { case off, on(continues: Bool) }
    enum EditMode { case off, edit(EditTarget?); var isExplicit: Bool { if case .edit = self { true } else { false } } }

    var ledger = VoiceEditLedger()
    var spotter: LiveCommandSpotter?
    var spotTimer: Timer?
    var live: LiveFieldText?
    /// The command the spotter heard at a pause; the final text drops it and runs it.
    var liveCommand: VoiceCommand?
    /// Commands to run once the dictation's text is in ("send").
    var pendingAfter: [VoiceCommand] = []
    /// What Aere knows the text before the cursor to be while it finishes a dictation (the host's may lag behind).
    var knownContext: String?
    /// Open mic: no silence stop; after a command at a pause, listening goes on.
    var openMicState = OpenMicState.off
    var openMic: Bool { if case .on = openMicState { true } else { false } }
    /// Set when a dictation in open mic ends on a command other than "stop": start listening again.
    var openMicContinues: Bool { if case .on(true) = openMicState { true } else { false } }
    /// Stop listening again after this dictation, keeping open mic on.
    func endOpenMicContinue() { if case .on = openMicState { openMicState = .on(continues: false) } }
    /// The Edit mode: what is said is an instruction (the Edit action on a selection).
    var editMode = EditMode.off
    var editGeneration: UInt64 = 0
    var startedAt: CFTimeInterval = 0
    /// The field the dictation started in (leaving it ends the dictation).
    var documentID: UUID?
    /// Fields where marked text misbehaved this session: the bar caption only.
    var liveTextDisabledDocuments: Set<UUID> = []
    /// Typing while dictating (DictationTyping.swift).
    var typing = VoiceTypingState()

    // Host calls (set by the controller).
    var setMarkedText: ((String) -> Void)?
    var unmarkText: (() -> Void)?
    /// A `setMarkedText` of this main-loop turn, which iOS gives the app only after the turn's other edits
    /// (`voiceInsertOverMarkedWords`).
    var markIsOnItsWay = false
    private(set) var marksSent: UInt64 = 0
    func didSendMark() -> UInt64 {
        marksSent &+= 1
        markIsOnItsWay = true
        return marksSent
    }
    /// The field `voiceUnmarkLeftWords` last looked at.
    var lookedForLeftWordsIn: UUID?
    /// Text went in or out during this main-loop turn: a "send" after it has to wait for the next one.
    private(set) var editedThisTurn = false
    private var editsMade: UInt64 = 0
    /// Returns what to call on the next turn.
    func didEdit() -> () -> Void {
        editsMade &+= 1
        editedThisTurn = true
        return { [weak self, made = editsMade] in
            if self?.editsMade == made { self?.editedThisTurn = false }
        }
    }
    /// "Clear all" goes on in the background while the app shows more text (`voiceContinueClearAll`).
    enum ClearAll { case idle, running, cutShort }
    var clearAll = ClearAll.idle
    /// New text went in or is on its way: what the app shows from here on isn't old text to clear.
    func newTextComes() { if clearAll == .running { clearAll = .cutShort } }
    var selectedText: (() -> String?)?
    var documentIdentifier: (() -> UUID?)?

    /// The model for edits by voice (tests put a fake one in).
    var rewriterProvider: () -> VoiceEditRewriting = { VoiceEditRewriter() }
    /// The clock for pauses and the double tap (tests move it by hand).
    var now: () -> CFTimeInterval = { CACurrentMediaTime() }

    /// How long after the start a second tap on the mic counts as the double tap that turns on open mic.
    static let doubleTapWindow: CFTimeInterval = 0.45
    static let spotInterval: TimeInterval = 0.25
    static let editTimeout: TimeInterval = 10
}

/// Words left marked in a field: an app gets nothing more from a keyboard that is going away, and keeps them marked (measured,
/// docs/research/voice-commands-and-live-text.md), so the first key typed on coming back would replace them. Noted in the App
/// Group, because iOS makes a new controller for almost every appearance, and sometimes a new process. For an hour and not for
/// one field, because `documentIdentifier` is another one each time the same field is opened.
enum VoiceLeftWords {
    static let lifetime: TimeInterval = 60 * 60
    private static let key = "voice.leftWordsMarkedAt"

    static func note(now: Date = Date()) { AppGroupConfig.defaults.set(now, forKey: key) }

    static func mayBeThere(now: Date = Date()) -> Bool {
        guard let at = AppGroupConfig.defaults.object(forKey: key) as? Date else { return false }
        return abs(now.timeIntervalSince(at)) < lifetime
    }

    static func forget() { AppGroupConfig.defaults.removeObject(forKey: key) }
}

// MARK: - View model wiring

extension KeyboardViewModel {
    /// The bar's hint while recording with no words yet ("Release to insert" is the view's own).
    var voiceRecordingHint: String? {
        voice.editMode.isExplicit ? "Say how to change it" : voice.openMic ? "Open mic · say “stop” to end" : nil
    }

    // MARK: Start / stop

    /// A dictation is starting (`startDictation`): fresh per-dictation state; the live words and the command spotter.
    func voiceWillStartDictation() {
        let now = voice.now()
        voice.openMicState = voice.openMicContinues ? .on(continues: false) : .off
        voice.liveCommand = nil
        voice.pendingAfter = []
        voice.knownContext = nil
        voice.startedAt = now
        voice.documentID = voice.documentIdentifier?()
        webViewEngine.keepsCaptureOpen = false
        applyOpenMicTimeouts()
        voiceBeginLiveText()
        voiceTypingWillStartDictation()
        voice.spotTimer?.invalidate()
        voice.spotter = nil
        if AppGroupConfig.voiceCommandsEnabled, !voice.editMode.isExplicit {
            voice.spotter = LiveCommandSpotter(startedAt: now)
            let timer = Timer(timeInterval: VoiceSessionState.spotInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.voiceTick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            voice.spotTimer = timer
        }
    }

    private func applyOpenMicTimeouts() {
        webViewEngine.silenceTimeout = voice.openMic ? .greatestFiniteMagnitude : 8
        webViewEngine.noSpeechTimeout = voice.openMic ? .greatestFiniteMagnitude : 20
    }

    /// ✓ or the mic tapped while recording: right after the start that's the double tap that turns on open mic,
    /// otherwise it finishes the dictation. (The silence stop, a stalled capture and the spotter call
    /// `confirmDictation` directly: only a tap can be a double tap.)
    func confirmDictationFromTap() {
        if voiceHandleDoubleTap() { return }
        confirmDictation()
    }

    /// The double tap that turns on open mic. Returns whether it did.
    func voiceHandleDoubleTap() -> Bool {
        guard AppGroupConfig.voiceOpenMicEnabled, state == .recording, !voice.openMic, !voice.editMode.isExplicit,
              !isPushToTalkHeld, voice.now() - voice.startedAt < VoiceSessionState.doubleTapWindow else {
            return false
        }
        voice.openMicState = .on(continues: false)
        applyOpenMicTimeouts()
        KeyboardEventChannel.post(.openMicOn) // lesson event
        feedback.playLongPressActivate()
        objectWillChange.send()
        AppGroupConfig.appendLog("Voice", "Open mic on")
        return true
    }

    func voiceStopSpotting() {
        voice.spotTimer?.invalidate()
        voice.spotTimer = nil
        voice.spotter = nil
    }

    /// The live caption changed.
    func voiceDidReceivePartial(_ text: String) {
        voice.spotter?.update(text, at: voice.now())
        #if DEBUG
        voiceDebugLog("partial \(text.debugDescription)")
        #endif
        voiceUpdateLiveText(text)
    }

    func voiceTick() {
        voiceShowHeldWords()
        guard state == .recording, var spotter = voice.spotter else {
            voiceStopSpotting()
            return
        }
        let heard = spotter.tick(at: voice.now())
        voice.spotter = spotter
        guard let command = heard else { return }
        AppGroupConfig.appendLog("Voice", "Heard “\(command.rawValue)” at a pause")
        voice.liveCommand = command
        if voice.openMic, command != .stop {
            voice.openMicState = .on(continues: true)
            webViewEngine.keepsCaptureOpen = true
        }
        voiceStopSpotting()
        confirmDictation()
    }

    /// ✕, an error, or the keyboard going away: nothing more is inserted; the marked words go.
    func voiceDidCancel() {
        voiceStopSpotting()
        voiceCancelsTypedDictation()
        voice.editGeneration &+= 1
        voice.openMicState = .off
        voice.editMode = .off
        voice.knownContext = nil
        voice.pendingAfter = []
        if voice.clearAll == .cutShort { voice.clearAll = .idle }
        webViewEngine.keepsCaptureOpen = false
        applyOpenMicTimeouts()
        voiceClearLiveText()
    }

    /// The keyboard is going away mid-dictation. With words in the field, they stay there (committed as typed text);
    /// returns true so nothing is saved for "Paste Dictation".
    func voiceKeepLiveTextOnDisappearance() -> Bool {
        guard let live = voice.live, !live.failed, !live.marked.isEmpty else { return voiceEverythingIsInTheField }
        voice.unmarkText?()
        voiceNoteLeftWords()
        voice.ledger.record(.dictation, removed: "", added: live.marked, contextAfter: live.startContext + live.marked)
        voice.live = nil
        return true
    }

    /// Words may stay marked in a field from now on.
    func voiceNoteLeftWords() {
        VoiceLeftWords.note()
        voice.lookedForLeftWordsIn = nil
    }

    /// Commits the words a keyboard may have left marked in this field (`VoiceLeftWords`), before a key can replace them. Called
    /// as the keyboard appears, and when the field changes. In a field with nothing marked it changes nothing (measured).
    func voiceUnmarkLeftWords(isAppearing: Bool = false) {
        guard !isDictationActive, VoiceLeftWords.mayBeThere() else { return }
        let document = voice.documentIdentifier?()
        guard isAppearing || document != voice.lookedForLeftWordsIn else { return }
        voice.lookedForLeftWordsIn = document
        voice.unmarkText?()
    }

    /// The host's text changed while recording: another field (open mic, or any dictation, ends there).
    func voiceFieldMayHaveChanged() {
        guard state == .recording, let started = voice.documentID, let now = voice.documentIdentifier?(), now != started else { return }
        AppGroupConfig.appendLog("Voice", "The field changed while dictating: stopping")
        // Leave the marked words in the old field, and don't type into the new one.
        if voiceWordsAreMarked { voiceNoteLeftWords() }
        voice.live = nil
        interruptDictationForDisappearance()
    }

    // MARK: Live words in the field (A1)

    private func voiceBeginLiveText() {
        voice.live = nil
        guard AppGroupConfig.voiceLiveTextEnabled, hasFullAccess, !isPrivacyMode, !voice.editMode.isExplicit,
              voice.setMarkedText != nil, voice.unmarkText != nil else { return }
        if let id = voice.documentID, voice.liveTextDisabledDocuments.contains(id) { return }
        // Marked text would replace a selection, which an edit by voice may want to work on.
        if let selected = voice.selectedText?(), !selected.isEmpty { return }
        voice.live = LiveFieldText(startContext: documentContextBeforeInputProvider?() ?? "",
                                   startAfter: documentContextAfterInputProvider?())
    }

    func voiceUpdateLiveText(_ heard: String) {
        guard state == .recording, voice.live?.failed == false, voiceRefreshLiveStart(), var live = voice.live else { return }
        let caption = voiceWithCarry(heard)
        // The cursor was moved away from the words: marking them again would write them a second time, there.
        guard !voiceCursorLeftWords else {
            voiceCursorMayHaveMoved()
            return
        }
        var host = documentContextBeforeInputProvider?()
        #if DEBUG
        // Diagnostics: skip the host check, to see what a host does with marked text.
        if AppGroupConfig.defaults.bool(forKey: "diagnostics.liveTextSkipHostCheck") { host = nil }
        #endif
        switch live.check(host: host, after: documentContextAfterInputProvider?(), hasText: hasTextProvider?() ?? false,
                          now: voice.now()) {
        case .agrees:
            break
        case .unsure:
            voice.live = live
            return
        case .failed:
            #if DEBUG
            AppGroupConfig.appendLog("Voice", "Debug: host context ends \((host ?? "nil").suffix(30).debugDescription), marked \(live.marked.debugDescription)")
            #endif
            voiceAbandonLiveText(live, why: "the field didn't show the words")
            return
        }
        // What may be an edit instruction ("change Saturday to Sunday" right after a dictation) isn't shown either,
        // nor is it once a command follows it ("… to Sunday. Stop").
        if AppGroupConfig.voiceEditEnabled,
           VoiceEditInstruction.mayBeInstruction(caption, commands: AppGroupConfig.voiceCommandsEnabled),
           voice.ledger.lastDictation(context: live.startContext) != nil {
            voice.live = live
            return
        }
        let display = live.display(for: caption, formats: AppGroupConfig.voiceFormattingEnabled,
                                   commands: AppGroupConfig.voiceCommandsEnabled)
        // Never back to empty marked text (see `voiceClearLiveText`): the words stay until the final text.
        guard display != live.marked, !display.isEmpty else {
            if !display.isEmpty { live.didShow(caption) }
            voice.live = live
            return
        }
        let first = live.marked.isEmpty
        live.didMark(display, caption: caption)
        voice.live = live
        voice.typing.lastMarkAt = voice.now()
        lastInternalMutationTime = CACurrentMediaTime()
        if first { voiceNoteLeftWords() } // already now: the keyboard can be stopped at any time
        voiceMarkWords(display)
        voiceUpdateShift(contextBefore: live.startContext + display) // a letter typed next goes on after these words
        if first {
            KeyboardEventChannel.post(.liveWordsShown) // lesson event
        }
    }

    private func voiceMarkWords(_ text: String) {
        voice.newTextComes()
        voice.setMarkedText?(text)
        let mark = voice.didSendMark()
        nextTurn { [weak self] in
            guard let voice = self?.voice, voice.marksSent == mark else { return }
            voice.markIsOnItsWay = false
        }
    }

    /// Commits `text` in place of the marked words. The one way that holds when another edit follows in the same turn of
    /// the main loop (measured, docs/research/voice-commands-and-live-text.md): iOS sends the app the turn's inserts and
    /// deletes first and marked text after them, so words left to `unmarkText` are still marked when the next insert
    /// comes, and it replaces them. The app's context doesn't show that.
    func voiceInsertOverMarkedWords(_ text: String) {
        if voice.markIsOnItsWay {
            // The newest words would be marked again after this insert.
            voice.markIsOnItsWay = false
            voice.setMarkedText?("")
            voice.unmarkText?()
        }
        insertTextHandler?(text)
    }

    private func voiceAbandonLiveText(_ live: LiveFieldText, why: String) {
        AppGroupConfig.appendLog("Voice", "Live words off for this field: \(why)")
        var failed = live
        failed.fail()
        voice.live = failed
        if let id = voice.documentID { voice.liveTextDisabledDocuments.insert(id) }
        lastInternalMutationTime = CACurrentMediaTime()
        voice.setMarkedText?("")
        voice.unmarkText?()
    }

    /// Takes the marked words out of the field (nothing is inserted). Returns the context before them, if they were.
    /// `editsFollow`: deletes or inserts may come in this same turn.
    @discardableResult
    func voiceClearLiveText(editsFollow: Bool = false) -> String? {
        guard let live = voice.live else { return nil }
        voice.live = nil
        guard !live.failed, !live.marked.isEmpty else {
            return live.failed || voice.typing.liveNeedsContext ? nil : live.startContext
        }
        lastInternalMutationTime = CACurrentMediaTime()
        voiceOwnEdits {
            if editsFollow {
                // Emptied marked text reaches the app after this turn's deletes, and the first of those would only take
                // the marked words. A letter over the words, and its delete, go in order (see `voiceInsertOverMarkedWords`).
                voiceInsertOverMarkedWords("x")
                deleteBackwardHandler?()
                nextTurn(voice.didEdit())
            } else {
                voice.setMarkedText?("")
                voice.unmarkText?()
            }
        }
        voiceUpdateShift(contextBefore: live.startContext)
        return live.startContext
    }

    /// The text a dictation is inserted after: the context from before the marked words, while they are up.
    func voiceInsertionContext() -> String? {
        if let known = voice.knownContext { return known }
        if let live = voice.live, !live.failed, !live.marked.isEmpty { return live.startContext }
        return nil
    }

    /// Puts `text` in over the marked words, or returns false to insert it the usual way.
    func voiceCommitLiveText(_ text: String) -> Bool {
        guard let live = voice.live else { return false }
        voice.live = nil
        guard !live.failed, !live.marked.isEmpty else { return false }
        lastInternalMutationTime = CACurrentMediaTime()
        voiceInsertOverMarkedWords(text)
        return true
    }

    /// A dictation's text went into the field.
    func voiceDidInsertDictation(_ inserted: String, context: String) {
        voice.knownContext = nil
        voice.ledger.record(.dictation, removed: "", added: inserted, contextAfter: context + inserted)
        nextTurn(voice.didEdit())
    }

    // MARK: The final text

    enum VoiceRoute {
        /// Insert this (after any commands already run).
        case insert(String)
        /// Nothing to insert: the dictation was commands only. Complete it.
        case done
        /// An edit by voice is running (the state is `.cleaningUp`); it completes the dictation itself.
        case editing
    }

    /// The finished dictation (after `SpokenSymbols`): commands run, an edit by voice, numbers / lists / emails.
    func voiceRouteFinalText(_ text: String) -> VoiceRoute {
        voiceStopSpotting()
        #if DEBUG
        voiceDebugLog("final \(text.debugDescription)")
        #endif
        let live = voice.liveCommand
        voice.liveCommand = nil
        var body = text

        // A2: commands.
        if AppGroupConfig.voiceCommandsEnabled, !voice.editMode.isExplicit {
            let batches = VoiceCommandParser.batches(text, liveCommand: live)
            let hasCommands = batches != [VoiceBatch(text: text.trimmingCharacters(in: .whitespacesAndNewlines))]
            if hasCommands {
                // The marked words go first: the commands work on what was in the field before them.
                // Text that comes first replaces them by itself, unless it is an instruction to edit.
                let textIsFirst = batches.first.map {
                    $0.before.isEmpty && !$0.text.isEmpty && VoiceEditInstruction.parse($0.text, explicit: false) == nil
                } ?? false
                let before = voiceClearLiveText(editsFollow: !textIsFirst) ?? voiceFieldContext()
                voice.knownContext = before
                var notices: [String] = []
                for (index, batch) in batches.enumerated() {
                    for command in batch.before { notices.append(voiceRun(command)) }
                    if index == batches.count - 1 {
                        voice.pendingAfter = batch.after
                        body = batch.text
                    } else {
                        if !batch.text.isEmpty { voiceInsertImmediately(batch.text) }
                        for command in batch.after { notices.append(voiceRun(command)) }
                    }
                }
                if let notice = notices.last(where: { !$0.isEmpty }) { voiceShowNotice(notice) }
                if body.isEmpty {
                    voiceRunPendingAfter()
                    return .done
                }
            }
        }

        // A3: an instruction for the selection or the last dictation.
        if AppGroupConfig.voiceEditEnabled || voice.editMode.isExplicit, let route = voiceRouteEdit(body) {
            return route
        }

        // A11: numbers, lists, emails.
        if AppGroupConfig.voiceFormattingEnabled {
            let formatted = SpokenFormatting.apply(body, language: SpokenFormatting.dictationLanguage)
            if formatted != body {
                KeyboardEventChannel.post(.spokenFormattingApplied) // lesson event
            }
            body = formatted
        }
        return .insert(body)
    }

    /// The cleanup's answer gets the same deterministic formatting (it is idempotent).
    func voiceFormatCleaned(_ text: String) -> String {
        AppGroupConfig.voiceFormattingEnabled ? SpokenFormatting.apply(text, language: SpokenFormatting.dictationLanguage) : text
    }

    /// The dictation finished (inserted or not): commands after the text, then open mic listens again.
    #if DEBUG
    /// Debug builds, `diagnostics.voiceTrace` on: what the host shows at each step (host behavior with marked text).
    func voiceDebugLog(_ what: String) {
        guard AppGroupConfig.defaults.bool(forKey: "diagnostics.voiceTrace") else { return }
        let before = (documentContextBeforeInputProvider?() ?? "nil").suffix(40)
        AppGroupConfig.appendLog("Voice", "Trace \(what); host \(before.debugDescription); marked \((voice.live?.marked ?? "-").debugDescription)")
    }
    #endif

    func voiceDidCompleteDictation() {
        #if DEBUG
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.voiceDebugLog("0.3 s after the end") }
        #endif
        if !canWriteHost() { // the keyboard went without a word
            voice.pendingAfter = []
            voice.endOpenMicContinue()
            if voiceWordsAreMarked { voiceNoteLeftWords() }
            voice.live = nil
        }
        voiceRunPendingAfter()
        if voice.clearAll == .cutShort { voice.clearAll = .idle }
        voice.knownContext = nil
        voice.editMode = .off
        voiceClearLiveText()
        voiceTypingDidEndDictation()
        if voice.openMicContinues, hasFullAccess, !isPrivacyMode {
            AppGroupConfig.appendLog("Voice", "Open mic: listening again")
            guard returnIsPending else { return startDictation() }
            // It would send the return at once, in one piece with the text before it.
            nextTurn { [weak self] in
                guard let self, self.voice.openMicContinues, !self.isDictationActive else { return }
                self.startDictation()
            }
        } else {
            voice.openMicState = .off
            webViewEngine.keepsCaptureOpen = false
            webViewEngine.releaseHeldCapture()
            applyOpenMicTimeouts()
            if voice.typing.heldLate != nil { offerInterruptedDictationIfAny() } // kept while it was recording
        }
    }

    private func voiceRunPendingAfter() {
        let after = voice.pendingAfter
        voice.pendingAfter = []
        for command in after {
            if command == .stop {
                voice.endOpenMicContinue()
                continue
            }
            let notice = voiceRun(command)
            if !notice.isEmpty { voiceShowNotice(notice) }
        }
    }

    private func voiceShowNotice(_ message: String) {
        let undoable = message.hasSuffix(Self.undoSuffix)
        let text = undoable ? String(message.dropLast(Self.undoSuffix.count)) : message
        showBarNotice(BarNotice(message: text, actionTitle: undoable ? "Undo" : nil, action: undoable ? .undoVoiceEdit : .none))
    }

    private static let undoSuffix = "\u{1}undo"

    // MARK: Running commands

    /// The text before the cursor for a command: what Aere knows it to be, else the host's.
    private func voiceContext() -> String {
        voice.knownContext ?? voiceFieldContext()
    }

    /// The host's text before the cursor; after typing during the dictation, with the edits it hasn't shown yet.
    private func voiceFieldContext() -> String {
        voice.typing.endedPiece ? voiceKnownContext() : documentContextBeforeInputProvider?() ?? ""
    }

    private func voiceDelete(_ count: Int, kind: VoiceEditLedger.Record.Kind) -> String {
        let context = voiceContext()
        let n = min(count, context.count)
        guard n > 0 else { return "" }
        let removed = String(context.suffix(n))
        lastInternalMutationTime = CACurrentMediaTime()
        for _ in 0..<n { proxyDeleteBackward() }
        let after = String(context.dropLast(n))
        voice.knownContext = after
        voice.ledger.record(kind, removed: removed, added: "", contextAfter: after)
        voiceDidEditField()
        return removed
    }

    private func voiceInsert(_ text: String, kind: VoiceEditLedger.Record.Kind) {
        let context = voiceContext()
        lastInternalMutationTime = CACurrentMediaTime()
        proxyInsert(text)
        voice.knownContext = context + text
        voice.ledger.record(kind, removed: "", added: text, contextAfter: context + text)
        voiceDidEditField()
    }

    /// A batch's text before a mid-dictation "send": inserted as said (rules only, no model), spaced for where it lands.
    private func voiceInsertImmediately(_ text: String) {
        let formatted = AppGroupConfig.voiceFormattingEnabled ? SpokenFormatting.apply(text) : text
        let (framing, body) = DictationFraming.split(formatted)
        let fillerLanguage = DictationLanguageRouter.current().rulesLanguage
        let insertion = Self.composeDictationInsertion(FillerWordCleaner.clean(body, language: fillerLanguage).isEmpty
                                                           ? body : FillerWordCleaner.clean(body, language: fillerLanguage),
                                                       framing: framing, context: voiceContext())
        guard !insertion.isEmpty else { return }
        voiceInsert(insertion, kind: .dictation)
    }

    /// Runs one command and returns the bar's message for it ("" for none; ending in `undoSuffix` offers Undo).
    @discardableResult
    func voiceRun(_ command: VoiceCommand) -> String {
        let message = voiceRunCommand(command)
        let didNothing = message.hasPrefix("Nothing") || message.hasPrefix("Tap Send")
        if !didNothing {
            AppGroupConfig.appendLog("Voice", "Ran “\(command.rawValue)”")
            KeyboardEventChannel.post(.voiceCommandRan, detail: command.rawValue) // lesson event
        }
        return message
    }

    private func voiceRunCommand(_ command: VoiceCommand) -> String {
        let undo = Self.undoSuffix
        switch command {
        case .deleteThat:
            if let selected = voice.selectedText?(), !selected.isEmpty {
                let context = voiceContext()
                lastInternalMutationTime = CACurrentMediaTime()
                proxyDeleteBackward()
                voice.knownContext = context
                voice.ledger.record(.command(.deleteThat), removed: selected, added: "", contextAfter: context)
                voiceDidEditField()
                return "Deleted the selection" + undo
            }
            if let last = voice.ledger.lastDictation(context: voiceContext()) {
                let removed = voiceDelete(last.added.count, kind: .command(.deleteThat))
                return removed.isEmpty ? "Nothing to delete" : "Deleted “\(Self.preview(removed))”" + undo
            }
            return voiceRunCommand(.deleteWord)
        case .deleteWord:
            if let selected = voice.selectedText?(), !selected.isEmpty { return voiceRunCommand(.deleteThat) }
            let count = VoiceTextEdits.lastWordLength(voiceContext())
            let removed = voiceDelete(count, kind: .command(.deleteWord))
            return removed.isEmpty ? "Nothing to delete" : "Deleted “\(Self.preview(removed))”" + undo
        case .clear:
            let count = VoiceTextEdits.lastSentenceLength(voiceContext())
            let removed = voiceDelete(count, kind: .command(.clear))
            return removed.isEmpty ? "Nothing to clear" : "Cleared last sentence" + undo
        case .clearAll:
            return voiceClearAll()
        case .undo:
            return voiceUndo(announce: false)
        case .stop:
            voice.endOpenMicContinue()
            return ""
        case .send:
            guard fieldTraits.returnKeyType == .send else { return "Tap Send to send. “Send” works where return is Send." }
            switch voice.clearAll {
            case .idle: break
            case .running: return "Nothing to send"
            case .cutShort: return "Tap Send to send. Some of the old text may still be there."
            }
            flushPendingReturn() // of a "send" before this one
            if voice.editedThisTurn, !fieldTraits.mayBeWebField {
                // Together with the edit it would only be a new line: apps send on a change that is just a return.
                let context = voiceContext()
                sendReturnNextTurn(after: String(context.suffix(20)))
                voice.knownContext = context + "\n"
                voice.ledger.record(.command(.send), removed: "", added: "\n", contextAfter: context + "\n")
                voiceDidEditField()
            } else {
                voiceInsert("\n", kind: .command(.send))
            }
            return "Sent"
        }
    }

    private static func preview(_ text: String) -> String {
        let flat = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return flat.count > 32 ? String(flat.prefix(30)) + "…" : flat
    }

    /// "clear all": to the end of the field, then everything before the cursor. Hosts give only part of the text at a
    /// time (a paragraph or so), so it keeps going while the host shows more, for up to 2 seconds.
    private func voiceClearAll() -> String {
        let after = documentContextAfterInputProvider?() ?? ""
        if !after.isEmpty { proxyAdjustPosition(after.utf16.count) }
        let before = (voice.knownContext ?? documentContextBeforeInputProvider?() ?? "") + after
        guard !before.isEmpty else { return "Nothing to clear" }
        lastInternalMutationTime = CACurrentMediaTime()
        for _ in 0..<before.count { proxyDeleteBackward() }
        voice.knownContext = ""
        voice.ledger.record(.command(.clearAll), removed: before, added: "", contextAfter: "")
        voiceDidEditField()
        voice.clearAll = .running
        voiceContinueClearAll(lastSeen: before, rounds: 0)
        return "Cleared all" + Self.undoSuffix
    }

    private func voiceContinueClearAll(lastSeen: String, rounds: Int) {
        guard rounds < 25 else {
            voice.clearAll = .idle
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, self.voice.clearAll == .running else { return }
            guard self.hasTextProvider?() == true,
                  let more = self.documentContextBeforeInputProvider?(), !more.isEmpty else {
                self.voice.clearAll = .idle
                return
            }
            // The same text again is a host that hasn't caught up yet, not more text.
            guard !lastSeen.hasSuffix(more) else {
                self.voiceContinueClearAll(lastSeen: lastSeen, rounds: rounds + 1)
                return
            }
            self.lastInternalMutationTime = CACurrentMediaTime()
            self.voiceOwnEdits { for _ in 0..<more.count { self.proxyDeleteBackward() } }
            self.voice.ledger.prependToLastRemoved(more)
            self.voiceDidEditField()
            self.voiceContinueClearAll(lastSeen: more, rounds: rounds + 1)
        }
    }

    /// "undo" (spoken) or the notice's Undo: reverses the last thing Aere did, if the field still ends that way.
    @discardableResult
    func voiceUndo(announce: Bool = true) -> String {
        let context = voiceContext()
        guard let record = voice.ledger.popUndoable(context: context) else {
            if announce { voiceShowNotice("Nothing to undo") }
            return "Nothing to undo"
        }
        lastInternalMutationTime = CACurrentMediaTime()
        let n = min(record.added.count, context.count)
        for _ in 0..<n { proxyDeleteBackward() }
        if !record.removed.isEmpty { proxyInsert(record.removed) }
        voice.knownContext = voice.knownContext.map { String($0.dropLast(n)) + record.removed }
        voiceDidEditField()
        if record.kind == .dictation, cleanupUndo != nil { dismissCleanupUndo() }
        feedback.playKeyTap()
        let message: String
        switch record.kind {
        case .dictation: message = "Removed the dictation"
        case .edit: message = "Undid the edit"
        case .command(let command):
            switch command {
            case .send: message = "Took out the return"
            case .clearAll: message = "Put the text back"
            default: message = "Put back “\(Self.preview(record.removed))”"
            }
        }
        if announce { voiceShowNotice(message) }
        return message
    }

    // MARK: Edit by voice (A3)

    /// The Edit action on a two-thumb selection: record an instruction for it.
    func voiceStartEdit(_ selection: TextSelection) {
        voice.editMode = .edit(.twoThumb(selection))
        startDictation()
        if state != .recording {
            voice.editMode = .off
        }
    }

    private enum EditTargetResolved {
        case lastDictation(String)
        case hostSelection(String)
        case twoThumb(TextSelection)

        var text: String {
            switch self {
            case .lastDictation(let text), .hostSelection(let text): return text
            case .twoThumb(let selection): return selection.selectedText
            }
        }
    }

    private func voiceEditTarget() -> EditTargetResolved? {
        if case .edit(let requested?) = voice.editMode, case .twoThumb(let selection) = requested,
           !selection.selectedText.isEmpty { return .twoThumb(selection) }
        if let selected = voice.selectedText?(), !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .hostSelection(selected)
        }
        // With words marked: the text before them.
        if let last = voice.ledger.lastDictation(context: voiceInsertionContext() ?? voiceContext()) { return .lastDictation(last.added) }
        return nil
    }

    private func voiceRouteEdit(_ text: String) -> VoiceRoute? {
        let explicit = voice.editMode.isExplicit
        guard let instruction = VoiceEditInstruction.parse(text, explicit: explicit) else { return nil }
        guard let target = voiceEditTarget() else {
            guard explicit else { return nil }
            voiceShowNotice("Select text or dictate first, then edit it")
            return .done
        }
        let original = target.text
        if let edited = instruction.applied(to: original) {
            voiceClearLiveText(editsFollow: true)
            voiceApplyEdit(edited, to: target)
            return .done
        }
        // "change X to Y" where X isn't in the text: a dictated sentence after all (unless asked to edit).
        if case .replace(let old, _) = instruction {
            guard explicit else { return nil }
            voiceShowNotice("Couldn't find “\(old)”")
            return .done
        }
        let rewriter = voice.rewriterProvider()
        guard rewriter.isAvailable else {
            guard explicit else { return nil }
            voiceShowNotice("Editing needs Apple Intelligence. “Change X to Y” still works.")
            return .done
        }
        guard case .rewrite(let request) = instruction else { return nil }
        voiceClearLiveText()
        voice.editGeneration &+= 1
        let generation = voice.editGeneration
        voiceSetPostProcessLabel("Editing…")
        voice.typing.piece = .rewriting(endedPiece: voice.typing.endedPiece)
        state = .cleaningUp
        let work = Task { [weak self] in
            let edited = try? await rewriter.rewrite(original, instruction: request)
            self?.voiceFinishEdit(generation: generation, edited: edited, target: target)
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(VoiceSessionState.editTimeout * 1_000_000_000))
            guard let self, self.voice.editGeneration == generation else { return }
            work.cancel()
            self.voiceFinishEdit(generation: generation, edited: nil, target: target)
        }
        return .editing
    }

    private func voiceFinishEdit(generation: UInt64, edited: String?, target: EditTargetResolved) {
        guard voice.editGeneration == generation, state == .cleaningUp else { return }
        guard canWriteHost() else { return cancelDictation(offeringUndo: false) } // the text to edit is gone
        voice.editGeneration &+= 1
        if let edited, edited != target.text {
            voiceOwnEdits { voiceApplyEdit(edited, to: target) }
        } else {
            if edited == nil { voice.pendingAfter.removeAll { $0 != .stop } } // "send" was for the edited text
            voiceShowNotice(edited == nil ? "Couldn't edit that. Try again." : "Nothing to change")
        }
        completeDictation()
    }

    private func voiceApplyEdit(_ edited: String, to target: EditTargetResolved) {
        // An edit by voice is a change of mind, not a word the speech model got wrong: stop following the dictation
        // for "Learn from my fixes". (The edit's dictation never reaches `words.prepare`, which settles the one
        // followed, so it was still followed and "Saturday → Sunday" was learned, then applied to every dictation.)
        words.tracker.reset()
        lastInternalMutationTime = CACurrentMediaTime()
        switch target {
        case .lastDictation(let old):
            let context = voiceContext()
            // Only the changed end goes: less flicker in the field.
            let common = zip(old, edited).prefix { $0 == $1 }.count
            let removeCount = old.count - common
            for _ in 0..<removeCount { proxyDeleteBackward() }
            proxyInsert(String(edited.dropFirst(common)))
            let after = String(context.dropLast(old.count)) + edited
            voice.knownContext = after
            voice.ledger.record(.edit, removed: old, added: edited, contextAfter: after)
        case .hostSelection(let old):
            let context = voiceContext()
            proxyInsert(edited)
            voice.ledger.record(.edit, removed: old, added: edited, contextAfter: context + edited)
        case .twoThumb(let selection):
            let count = abs(selection.offset)
            if selection.offset < 0 { proxyAdjustPosition(count) }
            for _ in 0..<count { proxyDeleteBackward() }
            proxyInsert(edited)
            let context = selection.offset < 0 ? String(selection.before.dropLast(count)) : selection.before
            voice.ledger.record(.edit, removed: selection.selectedText, added: edited, contextAfter: context + edited)
        }
        voiceDidEditField()
        feedback.playDictationSuccess()
        KeyboardEventChannel.post(.voiceEditApplied) // lesson event
        voiceShowNotice("Edited" + Self.undoSuffix)
    }
}

extension VoiceEditLedger {
    /// "clear all" found more text the host hadn't shown yet: it was removed too.
    mutating func prependToLastRemoved(_ text: String) {
        guard var last = records.popLast() else { return }
        last.removed = text + last.removed
        records.append(last)
    }
}
