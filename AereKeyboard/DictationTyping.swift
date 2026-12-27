import AVFoundation
import Foundation
import QuartzCore

// Typing while dictating (docs/research/voice-commands-and-live-text.md, "Typing while dictating").
//
// The live words are marked text in the app, and the next `insertText` or `deleteBackward` replaces marked text. So the
// first edit by hand ends the words said so far as a piece of their own, before the edit reaches the app: they are
// committed where they are, the recognizer starts over while the microphone stays open, and the piece's final text later
// takes the place of exactly those words (or, when they can't be found again, the words stay as they are).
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

struct VoiceTypingState {
    var trail = DictationTrail()
    /// Above 0 while the dictation itself edits the field: those edits aren't edits by hand.
    var ownEdits = 0
    /// A piece of this dictation was ended by hand, so an empty rest is no error.
    var endedPiece = false
    var lastHandEditAt: CFTimeInterval = -.greatestFiniteMagnitude
    /// The live words' start is read again before the next ones are shown: the text before the cursor changed.
    var liveNeedsContext = false
    /// The words of a dictation that is finishing, once typing committed them: its final text goes there.
    var finalPiece: Int?
    /// Whether `finalPiece` had words in the field (else the text must still go in somewhere).
    var finalPieceWasShown = false
    /// Words heard after the cursor was moved away from the live ones, for the next piece.
    var carry = ""
    /// Bumped by ✕ and by the keyboard going away: final texts still on their way are dropped, their words stay.
    var generation: UInt64 = 0
    /// The last piece's finish, which waits for the ones before it.
    var work: Task<Void, Never>?
    var resumeTimer: Timer?
    var lastMarkAt: CFTimeInterval = -.greatestFiniteMagnitude
    var isCheckingCursor = false
    /// A model is rewriting text for an edit by voice.
    var isRewriting = false

    /// New words wait until typing has paused this long, so they never land inside a word being typed.
    static let typingPause: CFTimeInterval = 1.0
    static let retryDelay: TimeInterval = 0.05
    /// How often a final text tries to find its words again (a slow app, a key held down) before the live ones stay.
    static let placeAttempts = 40
    /// After words were marked, an app's text may still be behind for this long.
    static let markSettles: CFTimeInterval = 0.2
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
    /// Live words in the field are committed first. Returns true when that already did the edit: a delete takes the last
    /// character off the marked words instead, because UIKit can lose the first `deleteBackward` after marked text goes.
    @discardableResult
    func voiceHandEditBegins(_ edit: VoiceHandEdit) -> Bool {
        guard voice.typing.ownEdits == 0, isDictationActive else { return false }
        if voice.typing.isRewriting {
            // The model's answer was for the text as it was: it would now delete what is being typed.
            voice.typing.isRewriting = false
            voice.editGeneration &+= 1
            AppGroupConfig.appendLog("Voice", "Typed during an edit by voice: the edit is dropped")
            completeDictation()
            return false
        }
        if voice.explicitEdit {
            voice.editRequest = nil // the selection it was about is no longer where it was
            return false
        }
        let sinceLast = voice.now() - voice.typing.lastHandEditAt
        voice.typing.lastHandEditAt = voice.now()
        defer { if state == .recording { voiceScheduleHeldWords(after: VoiceTypingState.typingPause + 0.05) } }
        return state == .recording ? voiceHandEditWhileRecording(edit, sinceLast: sinceLast) : voiceHandEditWhileFinishing(edit)
    }

    private func voiceHandEditWhileRecording(_ edit: VoiceHandEdit, sinceLast: CFTimeInterval) -> Bool {
        if voiceWordsAreMarked, let live = voice.live {
            if voiceCursorLeftWords {
                voiceGoOnAfterLeaving(live)
                return false
            }
            let id = voiceCommitMarkedWords(live, takingLastCharacter: edit == .delete)
            voiceStartNextPiece(after: id, wasShown: true)
            return edit == .delete
        }
        // Nothing of the dictation is in the field: it goes on, after this edit.
        voice.typing.liveNeedsContext = true
        // Words only the bar shows (live words off, a piece still finishing) go in before typed text. A delete or a move
        // is about the text that is there, and the words follow the cursor as they always did.
        guard edit == .insert, webViewEngine.isListening else { return false }
        let caption = voiceWithCarry(partialText)
        guard !caption.isEmpty else { return false }
        let context = keysContextBefore()
        let words = LiveFieldText(startContext: context).display(for: caption, formats: AppGroupConfig.voiceFormattingEnabled,
                                                                 commands: AppGroupConfig.voiceCommandsEnabled)
        // Typing on: they wait for a pause instead. A command alone ends here, so it never acts on what is typed next.
        guard words.isEmpty || sinceLast >= VoiceTypingState.typingPause else { return false }
        if !words.isEmpty {
            lastInternalMutationTime = CACurrentMediaTime()
            voiceForgetTypedWord()
            voiceOwnEdits { proxyInsert(words) }
            voice.ledger.record(.dictation, removed: "", added: words, contextAfter: context + words)
        }
        voiceStartNextPiece(after: voice.typing.trail.add(words, context: context), wasShown: !words.isEmpty)
        return false
    }

    /// After ✓, while the final text is on its way.
    private func voiceHandEditWhileFinishing(_ edit: VoiceHandEdit) -> Bool {
        guard voice.typing.finalPiece == nil else { return false }
        if voiceWordsAreMarked, let live = voice.live {
            guard !voiceCursorLeftWords else { return false } // the final text sees to it (`voicePlacesFinalText`)
            voiceFinalPieceBegins(voiceCommitMarkedWords(live, takingLastCharacter: edit == .delete), wasShown: true)
            return edit == .delete
        }
        guard edit == .insert else { return false }
        voiceFinalPieceBegins(voice.typing.trail.add("", context: keysContextBefore()), wasShown: false)
        return false
    }

    private func voiceFinalPieceBegins(_ id: Int, wasShown: Bool) {
        voice.live = nil
        voice.typing.finalPiece = id
        voice.typing.finalPieceWasShown = wasShown
        voice.typing.endedPiece = true
        voice.knownContext = nil
        voice.pendingAfter.removeAll { $0 != .stop } // "send" was for the text without what is typed now
    }

    /// Commits the marked words where they are and adds them to the trail.
    private func voiceCommitMarkedWords(_ live: LiveFieldText, takingLastCharacter: Bool) -> Int {
        words.settleBeforeTyping()
        let kept = takingLastCharacter ? String(live.marked.dropLast()) : live.marked
        lastInternalMutationTime = CACurrentMediaTime()
        if takingLastCharacter { voice.setMarkedText?(kept) }
        voice.unmarkText?()
        voiceWordsWereCommitted(start: live.startContext, marks: live.recent, deletesLast: takingLastCharacter)
        voiceForgetTypedWord()
        voice.ledger.record(.dictation, removed: "", added: kept, contextAfter: live.startContext + kept)
        // Words the person is deleting into stay as they see them.
        return voice.typing.trail.add(kept, context: live.startContext, isPending: !takingLastCharacter)
    }

    /// The words so far are a piece of their own: the recognizer starts over, and everything that belongs to one piece
    /// (caption, command spotter, recording, ✕'s Undo) with it. `id` nil: the piece keeps its words whatever comes.
    /// `wasShown`: it had words in the field, so nothing is lost when its final text finds no place.
    private func voiceStartNextPiece(after id: Int?, wasShown: Bool) {
        voice.typing.endedPiece = true
        voice.typing.liveNeedsContext = true
        voice.typing.carry = ""
        if voice.live?.failed == false { voice.live = LiveFieldText(startContext: "") }
        voice.liveCommand = nil
        if voice.spotter != nil { voice.spotter = LiveCommandSpotter(startedAt: voice.now()) }
        partialText = ""
        dictationPieceDidEnd()
        guard let transcript = webViewEngine.splitDictation() else {
            if let id { voice.typing.trail.settle(id) }
            return
        }
        guard let id else { return }
        voiceFinishPiece(id, transcript: transcript, processor: voiceTakePostProcessor(preparingNext: true), wasShown: wasShown)
    }

    // MARK: Showing the next words

    /// The next piece's words may go into the field: typing has paused, no earlier piece still waits for its final text
    /// (putting that in moves the cursor, which marked text wouldn't survive), and nothing else holds the cursor.
    private var voiceMayShowWords: Bool {
        !voice.typing.trail.hasPending && voice.now() - voice.typing.lastHandEditAt >= VoiceTypingState.typingPause
            && !isTrackpadActive && textSelection == nil && (voice.selectedText?() ?? "").isEmpty
    }

    /// Before the first words after an edit by hand: reads the text they go after. False: not yet.
    func voiceRefreshLiveStart() -> Bool {
        guard voice.typing.liveNeedsContext else { return true }
        guard voiceMayShowWords else { return false }
        flushPendingEdits() // a swiped word still being read goes in before them
        guard voiceMayShowWords, let context = voiceSettledContext() else { return false }
        voice.live = LiveFieldText(startContext: context, startAfter: documentContextAfterInputProvider?())
        voice.typing.liveNeedsContext = false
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
        guard !voice.typing.carry.isEmpty else { return transcript }
        defer { voice.typing.carry = "" }
        return voiceWithCarry(transcript)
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
        let rest = voiceLeaveWords(live)
        voiceStartNextPiece(after: nil, wasShown: true)
        voice.typing.carry = rest
        voice.typing.lastHandEditAt = voice.now()
        voiceScheduleHeldWords(after: VoiceTypingState.typingPause + 0.05)
    }

    /// The words stay where the app put them. Returns what was heard since and isn't among them.
    private func voiceLeaveWords(_ live: LiveFieldText) -> String {
        AppGroupConfig.appendLog("Voice", "The cursor left the live words: they stay where they are")
        let rest = live.wordsNotMarked(in: voiceWithCarry(partialText))
        voice.typing.carry = ""
        voice.unmarkText?() // the app has done so already, or does it now, in place
        voiceForgetTextBeforeCursor()
        voice.live = LiveFieldText(startContext: "")
        voice.typing.liveNeedsContext = true
        voice.typing.trail.invalidate()
        voiceNotePiece(live.marked)
        return rest
    }

    // MARK: A piece's final text

    private func voiceFinishPiece(_ id: Int, transcript: Task<String, Never>, processor: DictationPostProcessor?, wasShown: Bool,
                                  liveCommand: VoiceCommand? = nil, endsDictation: Bool = false,
                                  then done: (@MainActor () -> Void)? = nil) {
        let earlier = voice.typing.work
        let generation = voice.typing.generation
        voice.typing.work = Task { @MainActor [weak self] in
            let heard = await transcript.value
            await earlier?.value
            guard let self, self.voice.typing.generation == generation else { return }
            await self.voiceSettlePiece(id, heard: heard, processor: processor, wasShown: wasShown, liveCommand: liveCommand,
                                        endsDictation: endsDictation)
            guard self.voice.typing.generation == generation else { return }
            done?()
            self.voiceShowHeldWords()
        }
    }

    /// ✓ waits for the pieces before the last one, so the final texts go in one after the other.
    func voiceWaitForPieces() async {
        await voice.typing.work?.value
    }

    private func voiceSettlePiece(_ id: Int, heard: String, processor: DictationPostProcessor?, wasShown: Bool,
                                  liveCommand: VoiceCommand?, endsDictation: Bool) async {
        let generation = voice.typing.generation
        let shown = voice.typing.trail.piece(id)?.text
        var body = DictationTextFormatter.applySpokenCommands(heard.trimmingCharacters(in: .whitespacesAndNewlines))
        var stops = false
        if AppGroupConfig.voiceCommandsEnabled {
            // Commands are taken out, and never act on the field: what they were about is no longer before the cursor.
            let batches = VoiceCommandParser.batches(body, liveCommand: liveCommand)
            body = batches.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
            stops = batches.last?.after.last == .stop
        }
        // Words that can't be replaced any more need no cleanup; ones that never got into the field still do.
        if !body.isEmpty, voice.typing.trail.piece(id)?.isPending == true || !wasShown {
            var finished = await voiceFinalPiece(body, processor: processor)
            guard voice.typing.generation == generation else { return }
            finished.endsDictation = endsDictation
            await voicePlace(id, finished, wasShown: wasShown)
            guard voice.typing.generation == generation else { return }
        } else {
            voiceNotePiece(voice.typing.trail.piece(id)?.text ?? shown ?? "")
            voice.typing.trail.settle(id)
        }
        guard stops else { return }
        voice.openMicContinues = false
        if state == .recording { confirmDictation() }
    }

    /// Formatting, My Words and the cleanup for one piece: the same steps as `finishDictation`, without its states.
    private func voiceFinalPiece(_ body: String, processor: DictationPostProcessor?) async -> VoiceFinalPiece {
        let (framing, raw) = DictationFraming.split(words.spelled(voiceFormatCleaned(body)))
        guard !raw.isEmpty, let processor else { return VoiceFinalPiece(text: raw, framing: framing) }
        let cleaned = await voiceCleanUp(raw, with: processor)
        let text = voiceFormatCleaned(cleaned.trimmingCharacters(in: .whitespacesAndNewlines))
        let final = text.isEmpty ? raw : text
        let isCasual = (processor as? DictationCleaner)?.style == .casual
        return VoiceFinalPiece(text: final, framing: framing, capitalizes: !(isCasual && final != raw))
    }

    private func voiceCleanUp(_ raw: String, with processor: DictationPostProcessor) async -> String {
        if let instant = processor.immediateResult(for: raw) { return instant }
        let work = Task { @MainActor () -> String? in try? await processor.process(raw) }
        let done = Task { @MainActor in _ = await work.value }
        let limit = processor.timeLimit(for: raw) ?? cleanupTimeout
        let isTranslating = processor is TranslatingPostProcessor
        guard await OneShotSignal.wait(for: done, timeout: isTranslating ? max(limit, translationTimeout) : limit) else {
            work.cancel()
            return processor.fallback(for: raw)
        }
        return await work.value ?? processor.fallback(for: raw)
    }

    /// Puts a piece's final text in its place, trying again while the app or a finger is in the way.
    private func voicePlace(_ id: Int, _ final: VoiceFinalPiece, wasShown: Bool) async {
        let generation = voice.typing.generation
        for _ in 0..<VoiceTypingState.placeAttempts {
            let placement = voiceTryPlace(id, final)
            if placement == .placed { return }
            if placement == .never { break }
            try? await Task.sleep(nanoseconds: UInt64(VoiceTypingState.retryDelay * 1_000_000_000))
            guard voice.typing.generation == generation else { return }
        }
        voiceCouldNotPlace(id, final, wasShown: wasShown)
    }

    /// One try, all in this turn of the main loop: nothing can come between the moves and the edit.
    private func voiceTryPlace(_ id: Int, _ final: VoiceFinalPiece) -> VoicePlacement {
        flushPendingEdits()
        guard let piece = voice.typing.trail.piece(id), piece.isPending else { return .never }
        guard !voiceWordsAreMarked, !isTrackpadActive, textSelection == nil, !isDeleteKeyDown, canReadHost(),
              (voice.selectedText?() ?? "").isEmpty else { return .later }
        let after = voice.typing.trail.textAfter(id)
        let composed = Self.composeDictationInsertion(words.finalSpelling(final.text), framing: final.framing,
                                                      context: piece.context, capitalizes: final.capitalizes)
        let text = DictationTrail.fitting(composed, live: piece.text, before: after, endsDictation: final.endsDictation)
        guard !text.isEmpty else { return .never }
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
    private func voiceCouldNotPlace(_ id: Int, _ final: VoiceFinalPiece, wasShown: Bool) {
        let words = voice.typing.trail.piece(id)?.text ?? ""
        voice.typing.trail.settle(id)
        guard !wasShown else {
            AppGroupConfig.appendLog("Voice", "A dictated piece keeps its live words: its place changed")
            voiceNotePiece(words)
            return
        }
        if state == .recording || voiceWordsAreMarked {
            // With the next words, which may be marked right now.
            voice.typing.carry = voice.typing.carry.isEmpty ? final.text : final.text + " " + voice.typing.carry
            return
        }
        voiceInsertAtCursor(final)
    }

    private func voiceInsertAtCursor(_ final: VoiceFinalPiece) {
        let context = keysContextBefore()
        let text = Self.composeDictationInsertion(words.finalSpelling(final.text), framing: final.framing, context: context,
                                                  capitalizes: final.capitalizes)
        guard !text.isEmpty else { return }
        lastInternalMutationTime = CACurrentMediaTime()
        voiceOwnEdits { proxyInsert(text) }
        voice.typing.trail.invalidate()
        voice.ledger.record(.dictation, removed: "", added: text, contextAfter: context + text)
        voiceDidEditField()
        voiceNotePiece(text)
    }

    private func voiceNotePiece(_ text: String) {
        words.didPlacePiece(text, isPrivate: isPrivacyMode || isIncognito)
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
        voiceFinishPiece(id, transcript: Task { transcript }, processor: voiceTakePostProcessor(preparingNext: false),
                         wasShown: voice.typing.finalPieceWasShown, liveCommand: liveCommand, endsDictation: true) { [weak self] in
            guard let self, self.state == .cleaningUp else { return }
            self.completeDictation()
        }
        return true
    }

    /// `finishDictation`, when the cursor was moved away from the live words and nothing had noticed yet: they stay where
    /// they are. Returns what is left to insert at the cursor, nil when the words are where they belong.
    func voiceWordsLeftBehind() -> String? {
        guard voiceCursorLeftWords, let live = voice.live else { return nil }
        let rest = voiceLeaveWords(live)
        voice.live = nil
        return rest
    }

    /// `insertDictatedTranscript`, when the text's place isn't the cursor: typing (or a tap in the app's text) during the
    /// cleanup committed the live words. Returns whether that is seen to.
    func voicePlacesFinalText(_ text: String, framing: DictationFraming, capitalizes: Bool) -> Bool {
        if voiceCursorLeftWords, let live = voice.live {
            let rest = voiceLeaveWords(live)
            voice.live = nil
            // Said after the words that stayed: they go where the cursor is.
            if !rest.isEmpty { voiceInsertAtCursor(VoiceFinalPiece(text: rest)) }
            return true
        }
        guard let id = voice.typing.finalPiece else { return false }
        voice.typing.finalPiece = nil
        let wasShown = voice.typing.finalPieceWasShown
        let final = VoiceFinalPiece(text: text, framing: framing, capitalizes: capitalizes, endsDictation: true)
        switch voiceTryPlace(id, final) {
        case .placed:
            return true
        case .never:
            guard wasShown else { return false } // the usual way, at the cursor
            voiceCouldNotPlace(id, final, wasShown: true)
            return true
        case .later:
            let earlier = voice.typing.work
            let generation = voice.typing.generation
            voice.typing.work = Task { @MainActor [weak self] in
                await earlier?.value
                guard let self, self.voice.typing.generation == generation else { return }
                await self.voicePlace(id, final, wasShown: wasShown)
                self.voiceShowHeldWords()
            }
            return true
        }
    }

    // MARK: Start, end, leaving

    func voiceTypingWillStartDictation() {
        voice.typing.endedPiece = false
        voice.typing.finalPiece = nil
        voice.typing.carry = ""
        voice.typing.isRewriting = false
        // Open mic can start again while a piece of the last dictation still waits for its place.
        voice.typing.liveNeedsContext = voice.typing.trail.hasPending
        if !voice.typing.trail.hasPending { voice.typing.lastHandEditAt = -.greatestFiniteMagnitude }
    }

    func voiceTypingDidEndDictation() {
        voice.typing.resumeTimer?.invalidate()
        voice.typing.resumeTimer = nil
        voice.typing.endedPiece = false
        voice.typing.finalPiece = nil
        voice.typing.carry = ""
        voice.typing.isRewriting = false
        voice.typing.liveNeedsContext = false
    }

    /// ✕, an error or the keyboard going away: the words in the field stay as they are.
    func voiceDropPieces() {
        voice.typing.generation &+= 1
        voice.typing.trail.settleAll()
        voice.typing.work = nil
        voiceTypingDidEndDictation()
    }

    /// The keyboard is going away: whether everything heard is in the field already, so nothing is held for Paste.
    var voiceEverythingIsInTheField: Bool {
        guard voice.typing.endedPiece else { return false }
        if voice.typing.finalPiece != nil { return voice.typing.finalPieceWasShown }
        return state != .cleaningUp && voiceWithCarry(partialText).isEmpty
    }

    // MARK: Words the keyboard may change

    /// The part of the word before the cursor that was typed. While dictating, a suggestion never replaces dictated words.
    func voiceTypedPart(of word: String) -> String {
        guard isDictationActive, voice.typing.trail.reachesDictation(wordLength: word.count) else { return word }
        return String(word.suffix(voice.typing.trail.typedSinceDictation))
    }
}
