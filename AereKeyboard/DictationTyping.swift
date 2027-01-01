import AVFoundation
import Foundation
import QuartzCore

// Typing while dictating (docs/research/voice-commands-and-live-text.md, "Typing while dictating").
//
// The live words are marked text in the app, and the next `insertText` or `deleteBackward` replaces marked text. So the
// first edit by hand ends the words said so far as a piece of their own, before the edit reaches the app: they are
// committed where they are (`voiceInsertOverMarkedWords`), the recognizer starts over while the microphone stays open, and
// the piece's final text later takes the place of exactly those words (or, when they can't be found again, the words stay
// as they are).
//
// - `DictationTrail`: what lies between a piece and the cursor, so its place is known without asking the app.
// - `FollowOnSpeechBackend`: the next piece's recognizer, which keeps the audio until the one before has finished.
// - The view model extension: the hook every edit by hand goes through (`voiceHandEditBegins`) and a piece's final text.

/// An edit made by hand (keys, swipes, suggestions, the trackpad, emoji, paste), as the dictation sees it.
enum VoiceHandEdit {
    case insert, delete
    /// The cursor moves, or is about to.
    case move
}

// MARK: - The trail

/// The text from the first dictated piece of interest up to the cursor: dictated pieces, and what was typed after each.
struct DictationTrail: Equatable {
    struct Piece: Equatable {
        let id: Int
        /// The piece's words as the field shows them.
        var text: String
        /// The text before it when it went in.
        let context: String
        /// Its final text is still to come, and may take its place.
        var isPending: Bool
    }

    private enum Part: Equatable {
        case piece(Piece)
        case typed(String)
    }

    /// Past this much typing a piece still waiting for its final text keeps its live words.
    static let typedLimit = 400

    private var parts: [Part] = []
    private var lastID = 0

    var isEmpty: Bool { parts.isEmpty }

    var hasPending: Bool {
        parts.contains { if case .piece(let piece) = $0 { return piece.isPending } else { return false } }
    }

    @discardableResult
    mutating func add(_ text: String, context: String, isPending: Bool = true) -> Int {
        lastID += 1
        parts.append(.piece(Piece(id: lastID, text: text, context: context, isPending: isPending)))
        return lastID
    }

    mutating func didInsert(_ text: String) {
        guard !parts.isEmpty, !text.isEmpty else { return }
        if case .typed(let typed)? = parts.last {
            parts[parts.count - 1] = .typed(typed + text)
        } else {
            parts.append(.typed(text))
        }
        if typedSinceDictation > Self.typedLimit { invalidate() }
    }

    /// One `deleteBackward`. A piece it reaches into keeps what is left of its words.
    mutating func didDelete() {
        while let last = parts.popLast() {
            switch last {
            case .typed(var typed):
                typed.removeLast()
                if !typed.isEmpty { parts.append(.typed(typed)) }
                return
            case .piece(var piece):
                if piece.text.isEmpty { continue } // nothing of it is in the field: the delete goes past it
                piece.text.removeLast()
                piece.isPending = false
                if !piece.text.isEmpty { parts.append(.piece(piece)) }
                return
            }
        }
    }

    /// The cursor moved, or the text changed from outside: nothing is known any more.
    mutating func invalidate() { parts.removeAll() }

    func piece(_ id: Int) -> Piece? {
        for case .piece(let piece) in parts where piece.id == id { return piece }
        return nil
    }

    /// Everything between the piece and the cursor.
    func textAfter(_ id: Int) -> String {
        guard let index = index(of: id) else { return "" }
        return parts[(index + 1)...].map { part -> String in
            switch part {
            case .piece(let piece): return piece.text
            case .typed(let typed): return typed
            }
        }.joined()
    }

    /// The piece has its final text (nil: it keeps its live words).
    mutating func settle(_ id: Int, as text: String? = nil) {
        guard let index = index(of: id), case .piece(var piece) = parts[index] else { return }
        if let text { piece.text = text }
        piece.isPending = false
        parts[index] = .piece(piece)
    }

    /// Every piece keeps the words it has.
    mutating func settleAll() {
        for case .piece(let piece) in parts { settle(piece.id) }
    }

    /// The text before the cursor as the keyboard knows it, for an app that never shows any.
    var knownText: String? {
        guard case .piece(let first)? = parts.first else { return nil }
        return first.context + first.text + textAfter(first.id)
    }

    /// How many characters were typed since the last dictated words.
    var typedSinceDictation: Int {
        var count = 0
        for part in parts.reversed() {
            switch part {
            case .typed(let typed): count += typed.count
            case .piece(let piece): if !piece.text.isEmpty { return count }
            }
        }
        return count
    }

    /// Whether the `length` characters before the cursor reach into dictated words.
    func reachesDictation(wordLength length: Int) -> Bool {
        guard length > 0, parts.contains(where: { if case .piece(let p) = $0 { return !p.text.isEmpty } else { return false } })
        else { return false }
        return length > typedSinceDictation
    }

    private func index(of id: Int) -> Int? {
        parts.firstIndex { if case .piece(let piece) = $0 { return piece.id == id } else { return false } }
    }

    /// The words of `heard` said after the ones in `caption`: a recognizer's caption is always a little behind. The end of
    /// the caption is looked up near its place in `heard` (its last word can still have changed); "" when it isn't there.
    /// A word that comes twice in the caption can be found at the wrong one ("go to" of "I want to go to" in "I want to go."):
    /// not where what would follow it was in the caption already.
    static func wordsAfter(_ caption: String, in heard: String) -> String {
        let said = heard.split(whereSeparator: \.isWhitespace), shown = caption.split(whereSeparator: \.isWhitespace)
        guard !shown.isEmpty else { return said.joined(separator: " ") }
        func plain(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
        let known = shown.map(plain)
        let reach = 3 + shown.count / 10
        for back in 0..<min(4, shown.count) {
            let index = shown.count - 1 - back
            let word = known[index]
            guard !word.isEmpty else { continue }
            let places = said.indices.filter { abs($0 - index) <= reach && plain(said[$0]) == word }
            if let place = places.min(by: { abs($0 - index) < abs($1 - index) }) {
                let rest = said.dropFirst(place + 1 + back)
                if place != index, let next = rest.first.map(plain),
                   zip(known, known.dropFirst()).contains(where: { $0 == word && $1 == next }) { continue }
                return rest.joined(separator: " ")
            }
        }
        return ""
    }

    /// A piece's final text as it fits between the text around it. An engine ends every recording with a period; when
    /// typing cut the sentence short ("Meet me at" + " Vercel"), an end mark the live words didn't show goes, unless a
    /// line break was typed next. `endsDictation`: ✓ ended it, so with nothing typed after it the mark stays.
    static func fitting(_ final: String, live: String, before typed: String, endsDictation: Bool = false) -> String {
        if typed.first == "\n" || (typed.isEmpty && endsDictation) { return final }
        let marks = ".!?…,;:"
        if let shown = live.last, marks.contains(shown) { return final }
        var text = final
        while let last = text.last, marks.contains(last) { text.removeLast() }
        return text.isEmpty ? live : text
    }
}

// MARK: - The next piece's recognizer

/// Goes on listening while the recognizer before it finishes: keeps the audio until then, makes the next recognizer and
/// hands it over. One after the other, so two speech models never load side by side in the keyboard's memory.
@MainActor
final class FollowOnSpeechBackend: SpeechRecognitionBackend {
    let name: String
    var onPartial: ((String) -> Void)?
    /// The next recognizer couldn't be made.
    var onFailure: ((Error) -> Void)?
    /// The recognizer behind it, once there is one.
    private(set) var current: (any SpeechRecognitionBackend)?
    private var waiting: [AVAudioPCMBuffer] = []
    private var isOver = false
    private var ready: Task<Void, Never>?

    init(name: String, after earlier: Task<String, Never>, make: @escaping @MainActor () throws -> any SpeechRecognitionBackend) {
        self.name = name
        ready = Task { @MainActor [weak self] in
            _ = await earlier.value
            self?.begin(make)
        }
    }

    private func begin(_ make: @MainActor () throws -> any SpeechRecognitionBackend) {
        guard !isOver else { return }
        let audio = waiting
        waiting = []
        do {
            let next = try make()
            next.onPartial = { [weak self] text in self?.onPartial?(text) }
            current = next
            for buffer in audio { next.append(buffer) }
        } catch {
            isOver = true
            onFailure?(error)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        if let current {
            current.append(buffer)
        } else if !isOver {
            waiting.append(buffer)
        }
    }

    func finish(timeout: TimeInterval) async -> String {
        await ready?.value
        return await current?.finish(timeout: timeout) ?? ""
    }

    func cancel() {
        isOver = true
        waiting = []
        current?.cancel()
    }
}

// MARK: - State (`VoiceSessionState.typing`)

enum DictationPieceState {
    case live(endedPiece: Bool, needsContext: Bool), finishing(piece: Int, ended: VoiceEndedPiece, wasShown: Bool, caption: String), rewriting(endedPiece: Bool)
}

struct VoiceTypingState {
    var trail = DictationTrail()
    /// Above 0 while the dictation itself edits the field: those edits aren't edits by hand.
    var ownEdits = 0
    var piece = DictationPieceState.live(endedPiece: false, needsContext: false)
    /// A piece of this dictation was ended by hand, so an empty rest is no error.
    var endedPiece: Bool { switch piece { case .live(let ended, _), .rewriting(let ended): ended; case .finishing: true } }
    var lastHandEditAt: CFTimeInterval = -.greatestFiniteMagnitude
    /// The live words' start is read again before the next ones are shown: the text before the cursor changed.
    var liveNeedsContext: Bool {
        get { if case .live(_, let needs) = piece { needs } else { false } } set { if case .live(let ended, _) = piece { piece = .live(endedPiece: ended, needsContext: newValue) } }
    }
    /// The words of a dictation that is finishing, once typing committed them: its final text goes there.
    var finalPiece: Int? { if case .finishing(let id, _, _, _) = piece { id } else { nil } }
    /// Whether `finalPiece` had words in the field (else the text must still go in somewhere).
    var finalPieceWasShown: Bool { if case .finishing(_, _, let wasShown, _) = piece { wasShown } else { false } }
    /// Words of ended pieces that aren't in the field and go on with the next piece, in the order they were said.
    var carried: [VoiceCarriedWords] = []
    var carry: String { carried.text }
    /// The carried words that are in the finished transcript now (✓).
    var taken: [VoiceCarriedWords] = []
    /// Words that aren't in the field and have no dictation to go on with: they wait until they may go in (`voiceLateStep`).
    var late: [VoiceLateWords] = []
    var lateRetry: Task<Void, Never>?
    /// The last late words kept for Paste Dictation, and the session they are from: the next ones join them.
    var heldLate: (session: Int, id: UUID)?
    /// Whether what is being said now may be held: it was said outside private fields and Incognito.
    var mayHold = true
    /// Ended pieces whose final text is still to come. One that is taken out here changes nothing any more.
    var pending: [VoicePendingPiece] = []
    var lastNumber = 0
    /// The last piece a line break was typed after: it, and those before it, may have been sent (`voiceWasSent`).
    private(set) var returnAfter = 0
    private var lastReturnAt: CFTimeInterval = -.greatestFiniteMagnitude
    mutating func didTypeReturn() {
        returnAfter = lastNumber
        lastReturnAt = CACurrentMediaTime()
    }
    /// An app that sends on return empties its field a moment later. Until that would show, the words before the return look as
    /// if they were still there, and an edit meant for them would land in the next message.
    var mayBeSending: Bool { CACurrentMediaTime() - lastReturnAt < Self.sendingTime }
    static let sendingTime: CFTimeInterval = 0.3
    /// The caption's words that went in just before the return being typed: it follows on its own (`sendReturnNextTurn`).
    var wordsBeforeReturn: String?
    /// Bumped by ✕, an error, the keyboard going away and a new dictation (open mic goes on with the same one): a "stop" said
    /// before that ends no later dictation, and late words don't simply go on with it.
    var session = 0
    /// The last piece's finish, which waits for the ones before it.
    var work: Task<Void, Never>?
    /// The cleanups under way, by piece number.
    var cleanups: [Int: Task<String?, Never>] = [:]
    var resumeTimer: Timer?
    var lastMarkAt: CFTimeInterval = -.greatestFiniteMagnitude
    var isCheckingCursor = false
    /// A model is rewriting text for an edit by voice.
    var isRewriting: Bool { if case .rewriting = piece { true } else { false } }

    /// New words wait until typing has paused this long, so they never land inside a word being typed.
    static let typingPause: CFTimeInterval = 1.0
    static let retryDelay: TimeInterval = 0.05
    /// How often a final text tries to find its words again (a slow app, a key held down) before the live ones stay.
    static let placeAttempts = 40
    /// How often, and how many times, late words try to go in before they are kept for Paste Dictation: 5 seconds.
    static let lateDelay: TimeInterval = 0.2
    static let lateAttempts = 25
    /// After words were marked, an app's text may still be behind for this long.
    static let markSettles: CFTimeInterval = 0.2
}

/// Words said in `piece` that go on with the next one.
struct VoiceCarriedWords {
    let piece: VoiceEndedPiece
    let text: String
}

/// Words of `piece` waiting to go in at the cursor.
struct VoiceLateWords {
    let piece: VoiceEndedPiece
    let final: VoiceFinalPiece
    var tries = 0
}

extension Array where Element == VoiceCarriedWords {
    var text: String { map(\.text).joined(separator: " ") }

    /// Pieces can finish after later words were carried: the order stays the one they were said in.
    mutating func add(_ text: String, from piece: VoiceEndedPiece) {
        guard !text.isEmpty else { return }
        insert(VoiceCarriedWords(piece: piece, text: text), at: firstIndex { $0.piece.number > piece.number } ?? endIndex)
    }
}

/// A piece of a dictation that has ended, on its way to its final text.
struct VoiceEndedPiece {
    /// Counts up, so pieces can be told apart and put in order.
    var number = 0
    var session = 0
    /// Its place in the trail. Nil: its words stay as they are, whatever comes.
    var id: Int?
    /// Its words in the field ("": none, so its final text must still go in somewhere).
    var shown = ""
    /// What had been heard by then. Words said after it are never dropped (`voiceAddLateWords`).
    var caption = ""
    /// Words carried over into it, which its own recognizer never heard.
    var carry = ""
    var liveCommand: VoiceCommand?
    /// ✓ ended it, rather than typing.
    var endsDictation = false
    var document: UUID?
    /// Said in a password, code or card field.
    var isPrivate = false
    /// Whether its words may be held for Paste Dictation, decided when they were said: not from Incognito.
    var mayHold = true
    /// Something of the dictation up to its end was private, if only for a moment: the person's own cleanup provider doesn't
    /// get it.
    var staysOnPhone = false
}

struct VoicePendingPiece {
    let piece: VoiceEndedPiece
    let transcript: Task<String, Never>
}

/// A piece's finished text, before it is spaced and cased for its place.
struct VoiceFinalPiece {
    var text: String
    var framing = DictationFraming()
    var capitalizes = true
    /// ✓ ended it, rather than typing.
    var endsDictation = false
}

enum VoicePlacement {
    case placed
    /// Not now: the app is behind, or a finger is on the trackpad or the delete key.
    case later
    /// The words can't be found again.
    case never
}

// MARK: - View model wiring

extension KeyboardViewModel {
    var isDictationActive: Bool { state == .recording || state == .transcribing || state == .cleaningUp }

    /// Words of the dictation are marked in the field right now. Nothing but the dictation may touch the text then.
    var voiceWordsAreMarked: Bool {
        guard let live = voice.live else { return false }
        return !live.failed && !live.marked.isEmpty
    }

    /// Runs the dictation's own edits: they neither end a piece nor count as typed.
    func voiceOwnEdits<T>(_ body: () -> T) -> T {
        voice.typing.ownEdits += 1
        defer { voice.typing.ownEdits -= 1 }
        return body()
    }

    // MARK: An edit by hand

    /// Every edit by hand calls this before it reads the text or changes it (the proxy calls do too, as a safety net).
    /// Live words in the field are committed first. Returns true when that already did the edit: a delete commits them
    /// without their last character.
    /// `typing`: the character about to be typed, where it is known.
    @discardableResult
    func voiceHandEditBegins(_ edit: VoiceHandEdit, typing text: String? = nil) -> Bool {
        guard voice.typing.ownEdits == 0 else { return false }
        guard isDictationActive else {
            voice.typing.lastHandEditAt = voice.now() // a piece ✕ left to finish may still have words to add
            return false
        }
        if voice.typing.isRewriting {
            // The model's answer was for the text as it was: it would now delete what is being typed.
            voice.editGeneration &+= 1
            voice.pendingAfter.removeAll { $0 != .stop } // "make it shorter, send": the text to send isn't there
            AppGroupConfig.appendLog("Voice", "Typed during an edit by voice: the edit is dropped")
            completeDictation()
            return false
        }
        if voice.editMode.isExplicit {
            voice.editMode = .edit(nil) // the selection it was about is no longer where it was
            return false
        }
        let sinceLast = voice.now() - voice.typing.lastHandEditAt
        voice.typing.lastHandEditAt = voice.now()
        defer { if state == .recording { voiceScheduleHeldWords(after: VoiceTypingState.typingPause + 0.05) } }
        return state == .recording ? voiceHandEditWhileRecording(edit, typing: text, sinceLast: sinceLast)
            : voiceHandEditWhileFinishing(edit, typing: text)
    }

    private func voiceHandEditWhileRecording(_ edit: VoiceHandEdit, typing text: String?, sinceLast: CFTimeInterval) -> Bool {
        if voiceWordsAreMarked, let live = voice.live {
            if voiceCursorLeftWords {
                voiceGoOnAfterLeaving(live)
                return false
            }
            let id = voiceCommitMarkedWords(live, takingLastCharacter: edit == .delete)
            if text == "\n" { voice.typing.wordsBeforeReturn = live.marked }
            voiceStartNextPiece(after: id, shown: live.marked)
            return edit == .delete
        }
        // Nothing of the dictation is in the field: it goes on, after this edit.
        voice.typing.liveNeedsContext = true
        // Words only the bar shows (live words off, a piece still finishing) go in before typed text. A delete or a move
        // is about the text that is there, and the words follow the cursor as they always did.
        guard edit == .insert, webViewEngine.isListening else { return false }
        voiceHoldSentCarry()
        let caption = voiceWithCarry(partialText)
        guard !caption.isEmpty else { return false }
        let context = voiceKnownContext()
        let words = LiveFieldText(startContext: context).display(for: caption, formats: AppGroupConfig.voiceFormattingEnabled,
                                                                 commands: AppGroupConfig.voiceCommandsEnabled)
        // Typing on: they wait for a pause instead, but not past a return, which can send the message they belong to.
        // A command alone ends here, so it never acts on what is typed next.
        guard words.isEmpty || text == "\n" || sinceLast >= VoiceTypingState.typingPause else { return false }
        if !words.isEmpty {
            lastInternalMutationTime = CACurrentMediaTime()
            voiceForgetTypedWord()
            voiceOwnEdits { proxyInsert(words) }
            if text == "\n" { voice.typing.wordsBeforeReturn = words }
            voice.ledger.record(.dictation, removed: "", added: words, contextAfter: context + words)
        }
        let id = voice.typing.trail.add(words, context: context)
        if Self.voiceNeedsSpace(between: words, and: text) {
            // Nobody saw these words in the field, so nobody chose to type right against them.
            voiceOwnEdits { proxyInsert(" ") }
            voice.typing.trail.didInsert(" ")
        }
        voiceStartNextPiece(after: id, shown: words)
        return false
    }

    private static func voiceNeedsSpace(between words: String, and typed: String?) -> Bool {
        guard let last = words.last, !last.isWhitespace, let next = typed?.first else { return false }
        return next.isLetter || next.isNumber
    }

    /// After ✓, while the final text is on its way.
    private func voiceHandEditWhileFinishing(_ edit: VoiceHandEdit, typing text: String?) -> Bool {
        guard voice.typing.finalPiece == nil else { return false }
        if voiceWordsAreMarked, let live = voice.live {
            guard !voiceCursorLeftWords else { return false } // the final text sees to it (`voicePlacesFinalText`)
            voiceFinalPieceBegins(voiceCommitMarkedWords(live, takingLastCharacter: edit == .delete), wasShown: true)
            if text == "\n" { voice.typing.wordsBeforeReturn = live.marked }
            return edit == .delete
        }
        guard edit == .insert else { return false }
        voiceFinalPieceBegins(voice.typing.trail.add("", context: voiceKnownContext()), wasShown: false)
        return false
    }

    private func voiceFinalPieceBegins(_ id: Int, wasShown: Bool) {
        voice.live = nil
        voice.typing.piece = .finishing(piece: id, ended: voiceNewEndedPiece(id), wasShown: wasShown, caption: voiceWithCarry(partialText))
        // ✕ from here on leaves the words where they are, so its Undo must not offer them again.
        if wasShown { dictationPieceDidEnd() }
        voice.knownContext = nil
        voice.pendingAfter.removeAll { $0 != .stop } // "send" was for the text without what is typed now
    }

    /// Commits the marked words where they are and adds them to the trail.
    private func voiceCommitMarkedWords(_ live: LiveFieldText, takingLastCharacter: Bool) -> Int {
        words.settleBeforeTyping()
        let kept = takingLastCharacter ? String(live.marked.dropLast()) : live.marked
        lastInternalMutationTime = CACurrentMediaTime()
        voiceInsertOverMarkedWords(kept.isEmpty ? live.marked : kept) // inserting nothing would leave them marked
        if kept.isEmpty { deleteBackwardHandler?() }
        voiceWordsWereCommitted(start: live.startContext, marks: live.recent, deletesLast: takingLastCharacter)
        voiceForgetTypedWord()
        voice.ledger.record(.dictation, removed: "", added: kept, contextAfter: live.startContext + kept)
        // Words the person is deleting into stay as they see them.
        return voice.typing.trail.add(kept, context: live.startContext, isPending: !takingLastCharacter)
    }

    /// The words so far are a piece of their own: the recognizer starts over, and everything that belongs to one piece
    /// (caption, command spotter, recording, ✕'s Undo) with it. `id` nil: the piece keeps its words whatever comes.
    /// Returns that piece.
    @discardableResult
    private func voiceStartNextPiece(after id: Int?, shown: String) -> VoiceEndedPiece {
        var piece = voiceNewEndedPiece(id)
        piece.shown = shown
        piece.caption = voiceWithCarry(partialText)
        piece.carry = voice.typing.carry
        voice.typing.piece = .live(endedPiece: true, needsContext: true)
        voice.typing.carried = []
        voice.typing.mayHold = mayHoldDictation
        if voice.live?.failed == false { voice.live = LiveFieldText(startContext: "") }
        voice.liveCommand = nil
        if voice.spotter != nil { voice.spotter = LiveCommandSpotter(startedAt: voice.now()) }
        partialText = ""
        dictationPieceDidEnd()
        guard let transcript = webViewEngine.splitDictation() else {
            if let id { voice.typing.trail.settle(id) }
            return piece
        }
        voiceFinishPiece(piece, transcript: transcript, processor: voiceTakePostProcessor(preparingNext: true))
        return piece
    }

    private func voiceNewEndedPiece(_ id: Int?) -> VoiceEndedPiece {
        voice.typing.lastNumber += 1
        return VoiceEndedPiece(number: voice.typing.lastNumber, session: voice.typing.session, id: id,
                               document: voice.documentIdentifier?(), isPrivate: isPrivacyMode,
                               mayHold: voice.typing.mayHold && mayHoldDictation && voice.typing.carried.allSatisfy(\.piece.mayHold),
                               staysOnPhone: dictationIsPrivate || keepsNothing || voice.typing.carried.contains { $0.piece.staysOnPhone })
    }

    // MARK: Showing the next words

    /// The next piece's words may go into the field: typing has paused, no earlier piece still waits for its final text
    /// (putting that in moves the cursor, which marked text wouldn't survive), and nothing else holds the cursor.
    private var voiceMayShowWords: Bool {
        !voice.typing.trail.hasPending && voiceFieldIsAtRest
    }

    /// Nobody is typing, deleting, moving the cursor or selecting.
    private var voiceFieldIsAtRest: Bool {
        voice.now() - voice.typing.lastHandEditAt >= VoiceTypingState.typingPause
            && !isTrackpadActive && !isDeleteKeyDown && textSelection == nil && (voice.selectedText?() ?? "").isEmpty
    }

    /// Before the first words after an edit by hand: reads the text they go after. False: not yet.
    func voiceRefreshLiveStart() -> Bool {
        guard voice.typing.liveNeedsContext else { return true }
        guard voiceMayShowWords else { return false }
        flushPendingEdits() // a swiped word still being read goes in before them
        guard voiceMayShowWords, let context = voiceSettledContext() else { return false }
        voice.live = LiveFieldText(startContext: context, startAfter: documentContextAfterInputProvider?(),
                                   hostStart: documentContextBeforeInputProvider?() ?? "")
        voice.typing.liveNeedsContext = false
        voiceHoldSentCarry() // the app has had time to send the message
        return true
    }

    /// Shows words that were held back, once they may go in.
    func voiceShowHeldWords() {
        guard state == .recording, voice.typing.liveNeedsContext, voice.live?.failed == false else { return }
        let caption = voiceWithCarry(partialText)
        guard !caption.isEmpty else { return }
        voiceUpdateLiveText(partialText)
        if voice.typing.liveNeedsContext { voiceScheduleHeldWords(after: 0.3) }
    }

    private func voiceScheduleHeldWords(after delay: TimeInterval) {
        voice.typing.resumeTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.voiceShowHeldWords() }
        }
        RunLoop.main.add(timer, forMode: .common)
        voice.typing.resumeTimer = timer
    }

    func voiceWithCarry(_ caption: String) -> String {
        let heard = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !voice.typing.carry.isEmpty else { return heard }
        return heard.isEmpty ? voice.typing.carry : voice.typing.carry + " " + heard
    }

    /// The finished transcript with the words carried over in front.
    func voiceTakeCarry(before transcript: String) -> String {
        voiceHoldSentCarry()
        guard !voice.typing.carry.isEmpty else { return transcript }
        voice.typing.taken = voice.typing.carried
        if !voice.typing.carried.allSatisfy(\.piece.mayHold) { voice.typing.mayHold = false }
        voiceNoteCarriedPrivacy()
        defer { voice.typing.carried = [] }
        return voiceWithCarry(transcript)
    }

    /// Private words that go on with this dictation make all of it private.
    private func voiceNoteCarriedPrivacy() {
        if voice.typing.carried.contains(where: { $0.piece.staysOnPhone || !$0.piece.mayHold }) { keepDictationOnPhone() }
    }

    // MARK: A tap in the app's text

    /// The app says its text or selection changed. If the cursor is no longer right after the live words (a tap
    /// elsewhere; the app has committed them where they were), they stay there and the dictation goes on at the cursor.
    /// Looks twice, `retryDelay` apart: an app's text can be behind for a moment.
    func voiceCursorMayHaveMoved() {
        guard state == .recording, !voice.typing.isCheckingCursor, voiceCursorLeftWords else { return }
        voice.typing.isCheckingCursor = true
        DispatchQueue.main.asyncAfter(deadline: .now() + VoiceTypingState.retryDelay) { [weak self] in
            guard let self else { return }
            self.voice.typing.isCheckingCursor = false
            guard self.state == .recording, self.voiceCursorLeftWords, let live = self.voice.live else { return }
            self.voiceGoOnAfterLeaving(live)
        }
    }

    /// Only for an app that has shown the words where they belong before: one that never did is no evidence
    /// (`voiceAbandonLiveText` deals with it).
    var voiceCursorLeftWords: Bool {
        guard voiceWordsAreMarked, let live = voice.live,
              voice.now() - voice.typing.lastMarkAt >= VoiceTypingState.markSettles else { return false }
        return live.cursorLeft(host: documentContextBeforeInputProvider?(), after: documentContextAfterInputProvider?(),
                               hasText: hasTextProvider?() ?? true)
    }

    private func voiceGoOnAfterLeaving(_ live: LiveFieldText) {
        let rest = live.wordsNotMarked(in: voiceWithCarry(partialText))
        voiceLeaveWords(live)
        let piece = voiceStartNextPiece(after: nil, shown: live.marked)
        voice.typing.carried.add(rest, from: piece)
        voice.typing.lastHandEditAt = voice.now()
        voiceScheduleHeldWords(after: VoiceTypingState.typingPause + 0.05)
    }

    /// The words stay where the app put them.
    private func voiceLeaveWords(_ live: LiveFieldText) {
        AppGroupConfig.appendLog("Voice", "The cursor left the live words: they stay where they are")
        voice.unmarkText?() // the app has done so already, or does it now, in place
        voiceNoteLeftWords() // unless they are in another field, which this didn't reach
        voiceForgetTextBeforeCursor()
        voice.live = LiveFieldText(startContext: "")
        voice.typing.liveNeedsContext = true
        voice.typing.trail.invalidate()
        voiceNotePiece(live.marked)
    }

    // MARK: A piece's final text

    private func voiceFinishPiece(_ piece: VoiceEndedPiece, transcript: Task<String, Never>, processor: DictationPostProcessor?,
                                  then done: (@MainActor () -> Void)? = nil) {
        let earlier = voice.typing.work
        voice.typing.pending.append(VoicePendingPiece(piece: piece, transcript: transcript))
        voice.typing.work = Task { @MainActor [weak self] in
            let heard = await transcript.value
            await earlier?.value
            guard let self, self.voiceIsPending(piece) else { return }
            await self.voiceSettlePiece(piece, heard: heard, processor: processor)
            guard self.voiceIsPending(piece) else { return }
            self.voice.typing.pending.removeAll { $0.piece.number == piece.number }
            done?()
            self.voiceShowHeldWords()
        }
    }

    private func voiceIsPending(_ piece: VoiceEndedPiece) -> Bool {
        voice.typing.pending.contains { $0.piece.number == piece.number }
    }

    /// ✓ waits for the pieces before the last one, so the final texts go in one after the other.
    func voiceWaitForPieces() async {
        await voice.typing.work?.value
    }

    private func voiceSettlePiece(_ piece: VoiceEndedPiece, heard: String, processor: DictationPostProcessor?) async {
        let (body, stops) = Self.voiceWords(of: piece, heard: heard)
        // Words that can't be replaced any more need no cleanup; ones that never got into the field still do.
        if let id = piece.id {
            if !body.isEmpty, voice.typing.trail.piece(id)?.isPending == true || piece.shown.isEmpty {
                var finished = await voiceFinalPiece(body, processor: processor, of: piece)
                guard voiceIsPending(piece) else { return }
                finished.endsDictation = piece.endsDictation
                await voicePlace(piece, id: id, finished, heard: body)
                guard voiceIsPending(piece) else { return }
            } else {
                voiceKeepLiveWords(piece, heard: body)
            }
        } else {
            voiceAddLateWords(DictationTrail.wordsAfter(piece.caption, in: body), of: piece)
        }
        guard stops, piece.session == voice.typing.session else { return }
        voice.endOpenMicContinue()
        if state == .recording { confirmDictation() }
    }

    /// What was said in a piece, without its commands: they never act on the field, because what they were about is no longer
    /// before the cursor. `stops`: the last one was "stop".
    private static func voiceWords(of piece: VoiceEndedPiece, heard: String) -> (text: String, stops: Bool) {
        var body = DictationTextFormatter.applySpokenCommands(heard.trimmingCharacters(in: .whitespacesAndNewlines))
        if !piece.carry.isEmpty { body = body.isEmpty ? piece.carry : piece.carry + " " + body }
        guard AppGroupConfig.voiceCommandsEnabled else { return (body, false) }
        let batches = VoiceCommandParser.batches(body, liveCommand: piece.liveCommand)
        return (batches.map(\.text).filter { !$0.isEmpty }.joined(separator: " "), batches.last?.after.last == .stop)
    }

    /// Formatting, My Words and the cleanup for one piece: the same steps as `finishDictation`, without its states.
    /// Private words aren't sent to the person's own provider either.
    private func voiceFinalPiece(_ body: String, processor: DictationPostProcessor?, of piece: VoiceEndedPiece) async -> VoiceFinalPiece {
        let (framing, raw) = DictationFraming.split(words.spelled(voiceFormatCleaned(body)))
        guard !raw.isEmpty, let processor else { return VoiceFinalPiece(text: raw, framing: framing) }
        if piece.staysOnPhone || piece.isPrivate || !piece.mayHold { DictationPostProcessing.ownKeyCleaner(of: processor)?.staysOnPhone = true }
        let cleaned = await voiceCleanUp(raw, with: processor, of: piece)
        let text = voiceFormatCleaned(cleaned.trimmingCharacters(in: .whitespacesAndNewlines))
        let final = text.isEmpty ? raw : text
        let isCasual = processor.writesLowerCase
        return VoiceFinalPiece(text: final, framing: framing, capitalizes: !(isCasual && final != raw))
    }

    private func voiceCleanUp(_ raw: String, with processor: DictationPostProcessor, of piece: VoiceEndedPiece) async -> String {
        if let instant = processor.immediateResult(for: raw) { return instant }
        let work = Task { @MainActor () -> String? in try? await processor.process(raw) }
        voice.typing.cleanups[piece.number] = work // ended with the piece (`voiceStopCleanups`)
        defer { voice.typing.cleanups[piece.number] = nil }
        let done = Task { @MainActor in _ = await work.value }
        let limit = processor.timeLimit(for: raw) ?? cleanupTimeout
        let isTranslating = processor is TranslatingPostProcessor
        guard await OneShotSignal.wait(for: done, timeout: isTranslating ? max(limit, translationTimeout) : limit) else {
            work.cancel()
            return processor.fallback(for: raw)
        }
        return await work.value ?? processor.fallback(for: raw)
    }

    /// The cleanups of `pieces`, or all of them (nil), end now: their text goes nowhere any more.
    private func voiceStopCleanups(of pieces: [VoiceEndedPiece]? = nil) {
        for (number, work) in voice.typing.cleanups where pieces?.contains(where: { $0.number == number }) ?? true { work.cancel() }
    }

    /// Puts a piece's final text in its place, trying again while the app or a finger is in the way.
    /// `heard`: the piece as it was said, for the words it has more than the live ones.
    private func voicePlace(_ piece: VoiceEndedPiece, id: Int, _ final: VoiceFinalPiece, heard: String) async {
        for _ in 0..<VoiceTypingState.placeAttempts {
            let placement = voiceTryPlace(id, final)
            if placement == .placed { return }
            if placement == .never { break }
            try? await Task.sleep(nanoseconds: UInt64(VoiceTypingState.retryDelay * 1_000_000_000))
            guard voiceIsPending(piece) else { return }
        }
        voiceCouldNotPlace(piece, id: id, final, heard: heard)
    }

    /// One try, all in this turn of the main loop: nothing can come between the moves and the edit.
    private func voiceTryPlace(_ id: Int, _ final: VoiceFinalPiece) -> VoicePlacement {
        guard !voice.typing.mayBeSending else { return .later } // also while the return waits for its turn
        flushPendingEdits()
        guard let piece = voice.typing.trail.piece(id), piece.isPending else { return .never }
        guard !voiceWordsAreMarked, !isTrackpadActive, textSelection == nil, !isDeleteKeyDown, canReadHost(),
              (voice.selectedText?() ?? "").isEmpty, !hostIsBusy() else { return .later } // if it were not made, its words would be lost
        let after = voice.typing.trail.textAfter(id)
        let composed = Self.composeDictationInsertion(words.finalSpelling(final.text), framing: final.framing,
                                                      context: piece.context, capitalizes: final.capitalizes)
        var text = DictationTrail.fitting(composed, live: piece.text, before: after, endsDictation: final.endsDictation)
        guard !text.isEmpty else { return .never }
        // Typed before these words were in the field: "Hello there" and "ok" are two words.
        if piece.text.isEmpty, Self.voiceNeedsSpace(between: text, and: after) { text += " " }
        if text != piece.text {
            let placement = voiceReplaceBehindCursor(piece.text, with: text, before: after)
            guard placement == .placed else { return placement }
            if piece.text.isEmpty {
                voice.ledger.record(.dictation, removed: "", added: text, contextAfter: piece.context + text)
            } else {
                voice.ledger.replaceDictation(piece.text, with: text, contextAfter: piece.context + text)
            }
        }
        voice.typing.trail.settle(id, as: text)
        voiceNotePiece(text)
        return .placed
    }

    /// The live words stay as they are; a text that was never in the field goes in at the cursor instead.
    private func voiceCouldNotPlace(_ piece: VoiceEndedPiece, id: Int, _ final: VoiceFinalPiece, heard: String) {
        guard piece.shown.isEmpty else {
            AppGroupConfig.appendLog("Voice", "A dictated piece keeps its live words: its place changed")
            voiceKeepLiveWords(piece, heard: heard)
            return
        }
        voice.typing.trail.settle(id)
        voiceAddLate(final, of: piece)
    }

    /// The piece keeps the words the field shows. The ones said just before it ended, which weren't up yet, go on.
    private func voiceKeepLiveWords(_ piece: VoiceEndedPiece, heard: String) {
        if let id = piece.id {
            voiceNotePiece(voice.typing.trail.piece(id)?.text ?? piece.shown)
            voice.typing.trail.settle(id)
        }
        voiceAddLateWords(DictationTrail.wordsAfter(piece.caption, in: heard), of: piece)
    }

    private func voiceAddLateWords(_ words: String, of piece: VoiceEndedPiece) {
        guard words.contains(where: { $0.isLetter || $0.isNumber }) else { return }
        voiceAddLate(VoiceFinalPiece(text: words, endsDictation: piece.endsDictation), of: piece)
    }

    // MARK: Late words

    private enum VoiceLateStep {
        case insert
        /// With the next words of the dictation that is going on.
        case carry
        case wait
        /// Kept for Paste Dictation.
        case hold
    }

    /// Words of a piece that aren't in the field. Whatever they are, they get there through `voicePlaceLateWords`.
    /// `delay` nil: now, unless ✓ ended the piece (its dictation is finished first).
    private func voiceAddLate(_ late: VoiceFinalPiece, of piece: VoiceEndedPiece, after delay: TimeInterval? = nil) {
        voice.typing.late.append(VoiceLateWords(piece: piece, final: late))
        if let delay = delay ?? (piece.endsDictation ? 0 : nil) {
            voiceScheduleLateWords(after: delay)
        } else {
            voicePlaceLateWords()
        }
    }

    private func voiceScheduleLateWords(after delay: TimeInterval) {
        voice.typing.lateRetry?.cancel()
        voice.typing.lateRetry = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            self?.voicePlaceLateWords()
        }
    }

    private func voicePlaceLateWords() {
        let waiting = voice.typing.late
        voice.typing.late = []
        for var late in waiting {
            switch voiceLateStep(late.piece) {
            case .insert:
                voiceInsertAtCursor(late.final)
            case .carry:
                let isNew = late.piece.session != voice.typing.session
                voice.typing.carried.add(late.final.text, from: late.piece)
                voiceNoteCarriedPrivacy()
                voiceHoldSentCarry()
                if state == .recording, voiceWordsAreMarked || isNew { voiceUpdateLiveText(partialText) }
            case .wait where late.tries < VoiceTypingState.lateAttempts:
                late.tries += 1
                voice.typing.late.append(late)
            case .wait, .hold:
                voiceHoldLate(late)
            }
        }
        if !voice.typing.late.isEmpty { voiceScheduleLateWords(after: VoiceTypingState.lateDelay) }
    }

    /// The one place that decides where late words go. Into the field only where the app itself still shows the text they
    /// belong after, and nobody is typing there. Not sure: Paste Dictation.
    private func voiceLateStep(_ piece: VoiceEndedPiece) -> VoiceLateStep {
        guard voice.documentIdentifier?() == piece.document, !isPrivacyMode || piece.isPrivate else { return .hold }
        let isListening = state == .recording || state == .transcribing
        if isListening, piece.session == voice.typing.session {
            // Its transcript has these words already.
            return piece.endsDictation && state == .transcribing ? .wait : .carry
        }
        guard canReadHost() else { return .hold }
        if isListening {
            // Another dictation goes on: with its words, if they follow on this one's.
            return !voiceWordsAreMarked && voiceShowsPlace(of: piece) == .insert ? .carry : .hold
        }
        guard !voiceWordsAreMarked, voiceFieldIsAtRest else { return .wait }
        flushPendingEdits()
        guard !hostIsBusy() else { return .wait }
        return voiceShowsPlace(of: piece)
    }

    /// Whether the app shows the end of the piece's words and everything typed after them right before the cursor. An app that
    /// sent the message shows neither. A piece that has no words in the field goes by the text around it.
    private func voiceShowsPlace(of piece: VoiceEndedPiece) -> VoiceLateStep {
        guard let id = piece.id, let place = voice.typing.trail.piece(id),
              let host = documentContextBeforeInputProvider?(), !host.isEmpty else { return .hold }
        guard voiceSettledContext() != nil else { return .wait } // the app is behind
        let known = place.text.isEmpty ? place.context : place.text, after = voice.typing.trail.textAfter(id)
        let needed = min(known.count, 12) + after.count
        return needed > 0 && HostTextShadow.host(host, endsWith: known + after, showing: needed) ? .insert : .hold
    }

    /// Return was typed after the piece and the app shows it no more: it was the message that Return sent.
    private func voiceWasSent(_ piece: VoiceEndedPiece) -> Bool {
        guard piece.number <= voice.typing.returnAfter, hostHasShownText, voiceShowsPlace(of: piece) == .hold else { return false }
        // The cursor may be further on by now, and the end of the words deleted.
        let text = (documentContextBeforeInputProvider?() ?? "") + (documentContextAfterInputProvider?() ?? "")
        let words = piece.shown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 8 else { return true } // a few letters are found by chance ("hi" in "this")
        return !HostTextShadow.host(text, contains: String(words.prefix(min(12, (words.count + 1) / 2))))
            && !HostTextShadow.host(text, contains: String(words.suffix(12)))
    }

    /// Carried words of a message that was sent don't go on into the next one.
    private func voiceHoldSentCarry() {
        guard !voice.typing.carried.isEmpty else { return }
        let sent = voice.typing.carried.filter { voiceWasSent($0.piece) }
        guard !sent.isEmpty else { return }
        voice.typing.carried.removeAll { words in sent.contains { $0.piece.number == words.piece.number } }
        for words in sent { voiceHoldLate(VoiceLateWords(piece: words.piece, final: VoiceFinalPiece(text: words.text))) }
    }

    /// Never what was said in a private field or Incognito, nor while one of them is on.
    private func voiceHoldLate(_ late: VoiceLateWords) {
        guard late.piece.mayHold, mayHoldDictation else { return }
        let last = voice.typing.heldLate, session = late.piece.session
        guard let id = Self.voiceHold(late.final.text, at: dictationNow(), joining: last?.session == session ? last?.id : nil,
                                      mayLeavePhone: !late.piece.staysOnPhone, history: words) else { return }
        voice.typing.heldLate = (session, id)
        AppGroupConfig.appendLog("Voice", "Late words kept for Paste Dictation (\(late.final.text.count) chars)")
        if canReadHost() { offerInterruptedDictationIfAny() }
    }

    /// Keeps `text` for Paste Dictation, after the late words kept before it (`last`), and returns what it is kept as.
    /// A few words never replace another dictation that is waiting there: they go to Dictation History, if that is on.
    private static func voiceHold(_ text: String, at date: Date, joining last: UUID?, mayLeavePhone: Bool,
                                  history: DictationWordsSession) -> UUID? {
        var item = HeldDictation(source: .interruptedKeyboard, text: text, createdAt: date, mayLeavePhone: mayLeavePhone)
        if let kept = HeldDictationStore.current() {
            guard kept.id == last, !kept.needsTranscription else {
                let keepsHistory = history.historyEnabled()
                if keepsHistory { history.appendHistory(text, date) }
                let place = keepsHistory ? "put in Dictation History" : "dropped"
                AppGroupConfig.appendLog("Voice", "Another dictation is held: late words \(place) (\(text.count) chars)")
                return nil
            }
            item.id = kept.id
            item.text = kept.text + " " + text
            item.mayLeavePhone = mayLeavePhone && kept.mayLeavePhone == true
        }
        HeldDictationStore.hold(item)
        return item.id
    }

    /// ✕: what was said before the last edit is no part of what it drops, also when it was waiting to go on with the words
    /// that are. Read before the dictation is reset.
    func voiceCarriedAtCancel() -> [VoiceCarriedWords] {
        // Words the field shows already, or an edit by voice.
        if voice.typing.isRewriting || (voice.typing.finalPiece != nil && voice.typing.finalPieceWasShown) { return [] }
        return voice.typing.taken + voice.typing.carried
    }

    /// Those words, once ✕ is done (or its Undo is over): the app needs a moment to take the marked ones out.
    func voiceAddCarriedLate(_ carried: [VoiceCarriedWords]) {
        guard var piece = carried.last?.piece else { return }
        piece.mayHold = carried.allSatisfy(\.piece.mayHold)
        piece.staysOnPhone = carried.contains { $0.piece.staysOnPhone }
        voiceAddLate(VoiceFinalPiece(text: carried.text), of: piece, after: VoiceTypingState.lateDelay)
    }

    private func voiceInsertAtCursor(_ final: VoiceFinalPiece) {
        let context = voiceKnownContext()
        let text = Self.composeDictationInsertion(words.finalSpelling(final.text), framing: final.framing, context: context,
                                                  capitalizes: final.capitalizes)
        guard !text.isEmpty else { return }
        lastInternalMutationTime = CACurrentMediaTime()
        voiceForgetTypedWord() // a swiped word before them, or its other readings
        voiceOwnEdits { proxyInsert(text) }
        voice.typing.trail.add(text, context: context, isPending: false)
        voice.ledger.record(.dictation, removed: "", added: text, contextAfter: context + text)
        let trail = voice.typing.trail
        voiceDidEditField()
        voice.typing.trail = trail // the pieces before these words keep their place
        voiceNotePiece(text)
    }

    private func voiceNotePiece(_ text: String) {
        words.didPlacePiece(text, isPrivate: keepsNothing)
    }

    // MARK: ✓ after typing

    /// `finishDictation` for a dictation whose words typing committed while it was being transcribed: its text goes in
    /// their place and its commands don't run. Returns whether it was one.
    func voiceFinishesTypedDictation(_ transcript: String) -> Bool {
        guard let id = voice.typing.finalPiece else { return false }
        let liveCommand = voice.liveCommand
        voice.liveCommand = nil
        voiceStopSpotting()
        voiceSetPostProcessLabel("Cleaning up…")
        state = .cleaningUp
        var piece = voiceFinalEndedPiece(id)
        piece.liveCommand = liveCommand
        voiceFinishPiece(piece, transcript: Task { transcript }, processor: voiceTakePostProcessor(preparingNext: false)) { [weak self] in
            guard let self, self.state == .cleaningUp else { return }
            self.completeDictation()
        }
        return true
    }

    private func voiceFinalEndedPiece(_ id: Int) -> VoiceEndedPiece {
        let text = voice.typing.trail.piece(id)?.text ?? ""
        guard case .finishing(_, var piece, let wasShown, let caption) = voice.typing.piece else { return voiceNewEndedPiece(id) }
        piece.mayHold = piece.mayHold && voice.typing.mayHold
        piece.staysOnPhone = piece.staysOnPhone || dictationIsPrivate
        if wasShown { piece.shown = text.isEmpty ? caption : text }
        piece.caption = caption
        piece.endsDictation = true
        return piece
    }

    /// The final text's turn, when the cursor was moved away from the live words and nothing had noticed yet (a tap, or the
    /// app's Send): they stay where they are, and what was said after them is late. Its commands don't run. Returns whether it
    /// was so.
    func voiceWordsLeftBehind(_ transcript: String) -> Bool {
        guard voiceCursorLeftWords, let live = voice.live else { return false }
        voiceLeaveWords(live)
        voice.live = nil
        // An app may only have committed the words itself: they still end the text before the cursor.
        let stand = HostTextShadow.host(documentContextBeforeInputProvider?() ?? "", endsWith: live.marked,
                                        showing: min(live.marked.count, 40))
        var piece = voiceNewEndedPiece(stand ? voice.typing.trail.add(live.marked, context: live.startContext, isPending: false) : nil)
        piece.shown = live.marked
        piece.endsDictation = true
        piece.liveCommand = voice.liveCommand
        voice.liveCommand = nil
        let (rest, stops) = Self.voiceWords(of: piece, heard: DictationTrail.wordsAfter(live.markedCaption, in: transcript))
        if stops { voice.endOpenMicContinue() }
        voiceAddLateWords(rest, of: piece)
        return true
    }

    /// `insertDictatedTranscript`, when the text's place isn't the cursor: typing (or a tap in the app's text) during the
    /// cleanup committed the live words. Returns whether that is seen to.
    func voicePlacesFinalText(_ text: String, framing: DictationFraming, capitalizes: Bool) -> Bool {
        if voiceWordsLeftBehind(heldRecovery.transcriptInFlight ?? text) { return true }
        guard let id = voice.typing.finalPiece else { return false }
        let piece = voiceFinalEndedPiece(id)
        let heard = heldRecovery.transcriptInFlight ?? text
        voice.typing.piece = .live(endedPiece: true, needsContext: false)
        let final = VoiceFinalPiece(text: text, framing: framing, capitalizes: capitalizes, endsDictation: true)
        switch voiceTryPlace(id, final) {
        case .placed:
            return true
        case .never:
            voiceCouldNotPlace(piece, id: id, final, heard: heard)
            return true
        case .later:
            let earlier = voice.typing.work
            voice.typing.pending.append(VoicePendingPiece(piece: piece, transcript: Task { heard }))
            voice.typing.work = Task { @MainActor [weak self] in
                await earlier?.value
                guard let self, self.voiceIsPending(piece) else { return }
                await self.voicePlace(piece, id: id, final, heard: heard)
                self.voice.typing.pending.removeAll { $0.piece.number == piece.number }
                self.voiceShowHeldWords()
            }
            return true
        }
    }

    // MARK: Start, end, leaving

    func voiceTypingWillStartDictation() {
        if voice.clearAll == .cutShort { voice.clearAll = .idle } // typing did, before this dictation
        if !voice.openMic { voice.typing.session += 1 }
        voice.typing.mayHold = mayHoldDictation
        voice.typing.taken = []
        // A piece of the last dictation can still wait for its place (open mic, or ✕ and the microphone again).
        voice.typing.piece = .live(endedPiece: false, needsContext: voice.typing.trail.hasPending)
        voice.typing.carried = []
        if !voice.typing.trail.hasPending { voice.typing.lastHandEditAt = -.greatestFiniteMagnitude }
    }

    func voiceTypingDidEndDictation() {
        voice.typing.resumeTimer?.invalidate()
        voice.typing.resumeTimer = nil
        // No text comes for it any more, and a piece left waiting would keep the next dictation's words out of the field.
        if let id = voice.typing.finalPiece { voice.typing.trail.settle(id) }
        voice.typing.piece = .live(endedPiece: false, needsContext: false)
        voice.typing.carried = []
        voice.typing.taken = []
    }

    /// ✕ or an error: what was said since the last edit goes. After ✓ and typing, the words in the field stay as they are.
    /// The pieces typing ended before are no part of it: they still get their final text.
    func voiceCancelsTypedDictation() {
        voice.typing.session += 1
        if let id = voice.typing.finalPiece {
            voiceStopCleanups(of: voice.typing.pending.map(\.piece).filter { $0.id == id })
            voice.typing.pending.removeAll { $0.piece.id == id }
        }
        voiceTypingDidEndDictation()
    }

    // MARK: The keyboard goes away

    /// Takes the pieces typing ended off their way into the field: their live words stay. The one after ✓ (`finalPiece`) is
    /// left to the caller. Late words still waiting come first, as pieces that were never shown.
    func voiceTakePendingPieces() -> [VoicePendingPiece] {
        let final = voice.typing.finalPiece
        let late = voice.typing.late.map { late -> VoicePendingPiece in
            var piece = late.piece
            piece.shown = ""
            piece.caption = ""
            piece.carry = ""
            piece.liveCommand = nil
            let text = late.final.text
            return VoicePendingPiece(piece: piece, transcript: Task { text })
        }
        voice.typing.lateRetry?.cancel()
        voice.typing.late = []
        let pieces = late + voice.typing.pending.filter { final == nil || $0.piece.id != final }
        voice.typing.pending = []
        voice.typing.work = nil
        voiceStopCleanups()
        voice.typing.trail.settleAll()
        return pieces
    }

    /// The piece after ✓, when typing left its words in the field and only what it has more than them is wanted.
    /// `transcriptIsComing`: it will come without the carried words.
    func voiceShownFinalPiece(transcriptIsComing: Bool) -> VoiceEndedPiece? {
        guard let id = voice.typing.finalPiece, voice.typing.finalPieceWasShown else { return nil }
        var piece = voiceFinalEndedPiece(id)
        if transcriptIsComing { piece.carry = voice.typing.carry }
        return piece
    }

    /// The words of `pieces` that never got into the field, once their recognizers have finished, in the order they were
    /// said and with the `carried` ones among them. Without what may not be held.
    static func voiceLateWords(of pieces: [VoicePendingPiece], with carried: [VoiceCarriedWords] = []) async -> String {
        var carried = carried.filter(\.piece.mayHold)
        for pending in pieces where pending.piece.mayHold {
            let heard = await pending.transcript.value
            let piece = pending.piece
            let body = voiceWords(of: piece, heard: heard).text
            let late = piece.id != nil && piece.shown.isEmpty ? body : DictationTrail.wordsAfter(piece.caption, in: body)
            if late.contains(where: { $0.isLetter || $0.isNumber }) { carried.add(late, from: piece) }
        }
        return carried.text
    }

    /// Keeps those words for Paste Dictation (`voiceHold`). The caller checks `mayHoldDictation`.
    func voiceHoldLateWords(of pieces: [VoicePendingPiece], stoppedAt: Date) {
        guard let session = pieces.first?.piece.session else { return }
        let last = voice.typing.heldLate?.session == session ? voice.typing.heldLate?.id : nil
        let history = words
        let mayLeavePhone = !pieces.contains { $0.piece.staysOnPhone }
        Task { @MainActor in
            let text = await Self.voiceLateWords(of: pieces)
            guard !text.isEmpty, Self.voiceHold(text, at: stoppedAt, joining: last, mayLeavePhone: mayLeavePhone, history: history) != nil else { return }
            AppGroupConfig.appendLog("HeldDictation", "Held the last words of a piece typing ended (\(text.count) chars)")
        }
    }

    /// Whether everything the caption showed is in the field already, so the dictation itself isn't held for Paste.
    var voiceEverythingIsInTheField: Bool {
        guard voice.typing.endedPiece else { return false }
        if voice.typing.finalPiece != nil { return voice.typing.finalPieceWasShown }
        return state != .cleaningUp && voiceWithCarry(partialText).isEmpty && !webViewEngine.hasUnheardSpeech
    }

    // MARK: Words the keyboard may change

    /// The part of the word before the cursor that was typed. While dictating, a suggestion never replaces dictated words.
    func voiceTypedPart(of word: String) -> String {
        guard isDictationActive, voice.typing.trail.reachesDictation(wordLength: word.count) else { return word }
        return String(word.suffix(voice.typing.trail.typedSinceDictation))
    }
}
