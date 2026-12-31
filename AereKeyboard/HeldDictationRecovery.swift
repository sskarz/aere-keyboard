import Foundation
import QuartzCore

// Dictation reliability (docs/research/dictation-reliability.md):
// 1. A dictation the keyboard is stopped in the middle of (dismissed, another app forward, the screen locked, a
//    memory warning) is kept: its text, or its recording for the next keyboard to transcribe (`HeldDictation`), and
//    offered back as a hand-drawn Paste chip, "Dictation stopped at 0:44 · Paste". The chip offers any held dictation,
//    the app's too (`HeldDictation.Source.app`). After Hex's KeyboardHeldDictation / KeyboardInterruptedRecording.
// 2. ✕ on a long dictation can be undone for a few seconds ("Discarded 0:42 · Undo"), after Hex's Labs › Confirm
//    long cancels, as an Undo instead of a second press.

/// The bar's Paste chip for a held dictation.
struct HeldDictationChip: Equatable {
    enum Phase: Equatable {
        /// Only the recording was kept: the keyboard is transcribing it.
        case transcribing
        /// Ready to paste.
        case ready
    }

    let id: UUID
    let source: HeldDictation.Source
    let phase: Phase
    /// What Paste inserts (empty while transcribing).
    let text: String
    /// Where the recording stopped, for "Dictation stopped at 0:44".
    let stoppedAfter: TimeInterval?
    /// Nothing of it was private, for certain (`HeldDictation.mayLeavePhone`).
    let mayLeavePhone: Bool

    init(_ item: HeldDictation, phase: Phase) {
        id = item.id
        source = item.source
        self.phase = phase
        text = phase == .ready ? item.text : ""
        stoppedAfter = item.duration
        mayLeavePhone = item.mayLeavePhone == true
    }

    /// "Dictation stopped at 0:44", or for the app's "Dictation from Aere".
    var title: String {
        switch source {
        case .interruptedKeyboard:
            guard let stoppedAfter, stoppedAfter >= 1 else { return "Dictation stopped" }
            return "Dictation stopped at \(Self.clock(stoppedAfter))"
        case .app:
            return "Dictation from Aere"
        }
    }

    var actionTitle: String { phase == .ready ? "Paste" : "Transcribing…" }

    var accessibilityLabel: String {
        switch phase {
        case .ready: return "\(title). Paste: \(text)"
        case .transcribing: return "\(title). Transcribing"
        }
    }

    /// "0:44", "12:05", "1:02:03".
    static func clock(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        if whole >= 3600 { return String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60) }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// What is offered for `item`: nothing in a password / code / card field or for an empty one; "Transcribing…"
    /// while only its recording is kept. `onBar`: the bar's chip, which an item that left the bar doesn't get (the
    /// ••• menu still offers it).
    static func offer(for item: HeldDictation?, isPrivate: Bool, onBar: Bool = true) -> HeldDictationChip? {
        guard let item, !isPrivate, !(onBar && item.leftTheBar == true) else { return nil }
        if item.needsTranscription { return HeldDictationChip(item, phase: .transcribing) }
        guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return HeldDictationChip(item, phase: .ready)
    }
}

/// ✕ on a long dictation: its text is kept for `window` seconds behind "Discarded 0:42 · Undo".
///
/// Why Undo rather than "Discard 0:42? Discard · Keep" (Hex asks for a second press): a confirmation is in the way of
/// every cancel the user meant, and a second press becomes a habit (tap ✕ twice) that stops protecting anything. An
/// Undo leaves ✕ exactly as it was (one tap, the mic off at once, the bar back), costs a tap only when the cancel was
/// a mistake, and fits the bar's other "· Undo" notices. The text is made from what was heard, kept only in memory
/// and only for `window`, and never inserted unless Undo is tapped.
struct DictationCancelRestore: Equatable {
    /// A dictation at least this long keeps its text behind Undo when ✕ cancels it; shorter ones cancel as before.
    static let longDictation: TimeInterval = 10
    /// How long Undo is offered.
    static let window: TimeInterval = 6

    let generation: Int
    /// How long the dictation ran.
    let seconds: TimeInterval
    /// The text to put back; nil while it is still being finished.
    var text: String?
    /// Undo was tapped before the text was ready: it goes in as soon as it is.
    var restoreRequested = false

    static func offersUndo(elapsed: TimeInterval?, isPrivate: Bool) -> Bool {
        guard let elapsed, !isPrivate else { return false }
        return elapsed >= longDictation
    }

    var message: String { "Discarded \(HeldDictationChip.clock(seconds))" }
}

/// The view model's bookkeeping for held dictations and cancel-Undo.
struct HeldDictationRecoveryState {
    /// When the bar's held-dictation chip came up in this appearance (see `heldDictationKeyboardWillDisappear`).
    var barChipShownAt: Date?
    /// The id of the dictation recording now, as its in-progress record (`InProgressRecording`) and any hold name it.
    var checkpointID: UUID?
    /// The freeze watch while recording (`heldWatchTick`): its timer, its last tick and the last checkpoint.
    var watchTimer: Timer?
    var lastTick: Date?
    var lastCheckpoint: Date?
    /// A dictation held while its text was still being transcribed: the transcript, when it comes, goes to it.
    var pendingID: UUID?
    var pendingFallback: String?
    /// Words said before that transcript's: the ones known, and (typing while dictating) all of them once earlier pieces
    /// have finished.
    var pendingLeading = ""
    var pendingEarlier: Task<String, Never>?
    /// The dictation's words are in the field, so only the last ones the transcript has more are held, after those of the
    /// earlier `pendingPieces`.
    var pendingFinalPiece: VoiceEndedPiece?
    var pendingPieces: [VoicePendingPiece] = []
    var pendingStoppedAt = Date.distantPast
    /// The transcript being finished (cleanup), kept if the keyboard is stopped meanwhile.
    var transcriptInFlight: String?
    var cancelRestore: DictationCancelRestore?
    /// Carried words that ✕ took along (DictationTyping.swift): Undo puts them in front of its text.
    var cancelLeading = ""
    /// The same words, for when Undo isn't used: they were said before the last edit, so ✕ doesn't drop them.
    var cancelCarried: [VoiceCarriedWords] = []
    var cancelGeneration = 0
    var cancelRestoreTimer: Timer?
    /// Bumped by every dictation start: a ✓ still finishing an earlier dictation never delivers into a later one.
    var dictationSerial = 0
    /// The last dictation began in a field that hadn't said what it is.
    var startedInBlankField = false
    /// The dictation whose ✓ delivers its transcript to `pendingID`.
    var pendingSerial: Int?
    /// The dictation whose ✓ delivers its transcript to `cancelRestore` (✕ while transcribing).
    var confirmDeliversSerial: Int?

    /// ✕ while transcribing kept the dictation for Undo: the engine is left to finish.
    var restoreAwaitsConfirm: Bool { cancelRestore != nil && cancelRestore?.text == nil && confirmDeliversSerial != nil }
}

extension KeyboardViewModel {
    /// Whether this dictation may be recorded and held for later: never from a password / code / card field, one that may be
    /// (`FieldTraits.isBlank`), or while Incognito is on. Blank counts at the start only: iOS can report a field without
    /// settings while the keyboard goes away, and that is when a dictation must be held.
    var mayHoldDictation: Bool { !isPrivacyMode && !isIncognito && !heldRecovery.startedInBlankField }

    /// "Paste" chip's text when it's ready (older callers and tests).
    var recoverableDictation: String? {
        guard let chip = heldChip, chip.phase == .ready else { return nil }
        return chip.text
    }

    private var elapsedDictationSeconds: TimeInterval? {
        dictationStartedAt.map { max(0, dictationNow().timeIntervalSince($0)) }
    }

    // MARK: Start and end

    /// What getUserMedia is asked for (Settings › Dictation › Microphone and Voice Isolation), from the settings alone:
    /// Automatic is WebKit's own input whatever is connected (`CaptureMicrophone.resolve`), so a mic press reads no
    /// audio route.
    var dictationCaptureRequest: CaptureRequest {
        CaptureRequest(voiceIsolation: AppGroupConfig.voiceIsolationEnabled,
                       microphone: CaptureMicrophone.resolve(AppGroupConfig.microphoneChoice, outputs: []))
    }

    /// Before a dictation starts: what to ask getUserMedia for, and whether to keep a recording.
    func prepareDictationCapture() {
        dictationStartedAt = dictationNow()
        heldRecovery.dictationSerial &+= 1
        heldRecovery.transcriptInFlight = nil
        heldRecovery.startedInBlankField = fieldTraits.isBlank
        webViewEngine.recordsForRecovery = mayHoldDictation
        webViewEngine.captureRequest = dictationCaptureRequest
        heldRecovery.checkpointID = nil
        startHeldWatch()
    }

    /// The dictation is over (inserted, or dropped): its recording and its in-progress record go.
    func dictationDidEnd() {
        stopHeldWatch()
        webViewEngine.discardRecording()
        if let id = heldRecovery.checkpointID {
            heldRecovery.checkpointID = nil
            InProgressRecording.clear(id: id)
        }
        heldRecovery.transcriptInFlight = nil
        dictationStartedAt = nil
    }

    /// The text came, but the keyboard is gone and nothing had said so, as in split view: what `interruptDictationForDisappearance`
    /// would have done then. Returns whether that is so. Nothing else of the dictation runs (its commands, open mic).
    func holdsUnwritableDictation(_ transcript: String) -> Bool {
        guard !canWriteHost() else { return false }
        AppGroupConfig.appendLog("HeldDictation", "The keyboard was gone when the text came")
        voice.typing.carried.removeAll { !$0.piece.mayHold } // before they become part of the text
        heldRecovery.transcriptInFlight = voiceTakeCarry(before: transcript)
        state = .cleaningUp // the text is known
        interruptDictationForDisappearance()
        return true
    }

    /// Typing ended a piece of the dictation: its words are in the field, so its recording's record goes and ✕'s Undo
    /// is about what is said from here on (DictationTyping.swift; the engine drops the recording itself).
    func dictationPieceDidEnd() {
        dictationStartedAt = dictationNow()
        guard let id = heldRecovery.checkpointID else { return }
        heldRecovery.checkpointID = nil
        InProgressRecording.clear(id: id)
    }

    // MARK: The freeze watch

    /// Every `watchInterval` while recording: a checkpoint every `checkpointInterval`, and a keyboard iOS froze
    /// mid-dictation noticed when it thaws.
    static let watchInterval: TimeInterval = 1
    static let checkpointInterval: TimeInterval = 5
    /// A gap this long between two ticks is a keyboard that was frozen (the screen locked, the host went to the
    /// background), not a busy main thread (`MainThreadStallWatch` logs those from 1 s; none this long was seen).
    static let frozenGap: TimeInterval = 5

    private func startHeldWatch() {
        stopHeldWatch()
        heldRecovery.lastTick = dictationNow()
        heldRecovery.lastCheckpoint = dictationNow()
        // A main-run-loop timer on the wall clock (not a display link: those stall on a device).
        let timer = Timer(timeInterval: Self.watchInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.heldWatchTick() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        heldRecovery.watchTimer = timer
    }

    private func stopHeldWatch() {
        heldRecovery.watchTimer?.invalidate()
        heldRecovery.watchTimer = nil
        heldRecovery.lastTick = nil
    }

    /// One tick of the freeze watch (its timer; tests call it with their own clock).
    func heldWatchTick() {
        guard state == .recording else {
            stopHeldWatch()
            return
        }
        let now = dictationNow()
        let gap = heldRecovery.lastTick.map { now.timeIntervalSince($0) } ?? 0
        heldRecovery.lastTick = now
        if gap >= Self.frozenGap {
            // iOS froze the keyboard and has now thawed it (back in its field): what was said up to the freeze is
            // offered as the Paste chip, not carried on into a capture that lost the time in between.
            AppGroupConfig.appendLog("HeldDictation", String(format: "The keyboard was frozen %.0f s mid-dictation: stopping", gap))
            interruptDictationForDisappearance()
            offerInterruptedDictationIfAny()
            return
        }
        if now.timeIntervalSince(heldRecovery.lastCheckpoint ?? .distantPast) >= Self.checkpointInterval {
            checkpointDictation()
        }
    }

    // MARK: The keyboard is stopped mid-dictation

    /// The keyboard is going away mid-dictation (dismissed, another app forward, the host in the background): stop
    /// the capture, hold the recording and what the caption showed, and finish the text while the keyboard can.
    func interruptDictationForDisappearance() {
        dropCancelRestore() // an Undo doesn't outlive the field
        guard state == .recording || state == .transcribing || state == .cleaningUp else {
            // voice: pieces left to finish after ✕, and last words waiting for typing to pause: they can't go in any more.
            let pieces = voiceTakePendingPieces()
            if mayHoldDictation { voiceHoldLateWords(of: pieces, stoppedAt: dictationNow()) }
            return
        }
        // voice: nor what was said in Incognito before it was turned off.
        let mayHold = mayHoldDictation && (voice.typing.mayHold || !voice.typing.endedPiece)
        voice.typing.carried.removeAll { !$0.piece.mayHold }
        // voice: words of pieces typing ended that aren't in the field: carried over already, or still to come.
        let carried = voice.typing.carried
        let pieces = voiceTakePendingPieces()
        // Decided now for all of it: the words still to come are from these pieces.
        let mayLeavePhone = !dictationIsPrivate && !carried.contains { $0.piece.staysOnPhone } && !pieces.contains { $0.piece.staysOnPhone }
        // voice: words already in the field stay there (as typed text); nothing to paste back later but their last ones.
        if voiceKeepLiveTextOnDisappearance() {
            if mayHold { holdLateWords(of: pieces) } else { cancelDictation(offeringUndo: false) }
            return
        }
        guard mayHold else {
            cancelDictation(offeringUndo: false)
            return
        }
        let leading = carried.text
        let earlier: Task<String, Never>? = pieces.isEmpty ? nil : Task { @MainActor in
            await Self.voiceLateWords(of: pieces, with: carried)
        }
        let caption = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        let heard = voiceWithCarry(partialText)
        let fallback = caption.isEmpty ? nil : caption
        let leadingText = leading.isEmpty ? nil : leading
        let id = heldRecovery.checkpointID ?? UUID()
        heldRecovery.checkpointID = nil
        InProgressRecording.clear(id: id) // held now, below
        stopHeldWatch()
        let duration = elapsedDictationSeconds
        let now = dictationNow()
        switch state {
        case .recording:
            let interrupted = webViewEngine.interrupt(keepRecording: true)
            let recording = interrupted?.recording
            var held = false
            if recording != nil || !heard.isEmpty {
                HeldDictationStore.hold(HeldDictation(id: id, source: .interruptedKeyboard, text: recording == nil ? heard : "",
                                                      audioFileName: recording?.fileName,
                                                      duration: recording?.duration ?? duration, createdAt: now,
                                                      fallbackText: fallback, leadingText: leadingText,
                                                      mayLeavePhone: mayLeavePhone))
                held = true
            }
            AppGroupConfig.appendLog("HeldDictation", "Keyboard stopped mid-dictation: held "
                                     + (recording.map { String(format: "%.1f s of audio", $0.duration) } ?? "the caption"))
            if let task = interrupted?.text {
                _ = HeldDictationWork.begin(id)
                let item = (id: id, duration: recording?.duration ?? duration, createdAt: now)
                Task { [weak self] in
                    let text = await task.value
                    let before = await earlier?.value ?? leading
                    Self.finishHold(id: item.id, text: text, fallback: fallback, leading: before, held: held,
                                    keepsRecordingIfEmpty: true, newItem: HeldDictation(id: item.id, source: .interruptedKeyboard, text: text,
                                                           duration: item.duration, createdAt: item.createdAt,
                                                           mayLeavePhone: mayLeavePhone))
                    // Only refresh a chip already up (the keyboard came back meanwhile); otherwise its next
                    // appearance offers it.
                    if let self, self.heldChip?.id == item.id { self.offerInterruptedDictationIfAny() }
                }
            }
            cancelDictation(offeringUndo: false, keepsEngine: true)
        case .transcribing:
            // ✓ was tapped: the engine is finishing. Hold the recording until its text comes (`heldDictationReceivedTranscript`).
            let recording = webViewEngine.takeRecording()
            if recording != nil || !heard.isEmpty {
                HeldDictationStore.hold(HeldDictation(id: id, source: .interruptedKeyboard, text: recording == nil ? heard : "",
                                                      audioFileName: recording?.fileName,
                                                      duration: recording?.duration ?? duration, createdAt: now,
                                                      fallbackText: fallback, leadingText: leadingText,
                                                      mayLeavePhone: mayLeavePhone))
            }
            heldRecovery.pendingID = id
            heldRecovery.pendingLeading = leading
            heldRecovery.pendingEarlier = earlier
            heldRecovery.pendingFinalPiece = nil
            heldRecovery.pendingSerial = heldRecovery.dictationSerial
            heldRecovery.pendingFallback = fallback
            _ = HeldDictationWork.begin(id)
            AppGroupConfig.appendLog("HeldDictation", "Keyboard stopped while transcribing: holding for the next keyboard")
            cancelDictation(offeringUndo: false, keepsEngine: true)
        case .cleaningUp:
            // The transcript is known: hold it; Paste runs the cleanup again.
            let text = heldRecovery.transcriptInFlight ?? heard
            if !text.isEmpty {
                HeldDictationStore.hold(HeldDictation(id: id, source: .interruptedKeyboard, text: text,
                                                      duration: duration, createdAt: now, mayLeavePhone: mayLeavePhone))
                if let earlier {
                    Task { @MainActor in
                        let before = await earlier.value
                        if !before.isEmpty { HeldDictationStore.resolve(id: id, text: before + " " + text) }
                    }
                }
            } else {
                voiceHoldLateWords(of: pieces, stoppedAt: now)
            }
            AppGroupConfig.appendLog("HeldDictation", "Keyboard stopped during cleanup: held the transcript")
            webViewEngine.discardRecording()
            cancelDictation(offeringUndo: false)
        case .idle, .error:
            break
        }
    }

    /// voice: the dictation's words are in the field. The recognizers may have heard more than was shown when typing ended a
    /// piece: those last words are held once they are known, and nothing else.
    private func holdLateWords(of pieces: [VoicePendingPiece]) {
        let now = dictationNow()
        if state == .transcribing, let last = voiceShownFinalPiece(transcriptIsComing: true) {
            // ✓, then typing: the engine is finishing (`heldDictationReceivedTranscript`).
            heldRecovery.pendingID = UUID()
            heldRecovery.pendingSerial = heldRecovery.dictationSerial
            heldRecovery.pendingFallback = nil
            heldRecovery.pendingFinalPiece = last
            heldRecovery.pendingPieces = pieces
            heldRecovery.pendingStoppedAt = now
            stopHeldWatch()
            cancelDictation(offeringUndo: false, keepsEngine: true)
            return
        }
        var pieces = pieces
        if state == .cleaningUp, let text = heldRecovery.transcriptInFlight,
           let last = voiceShownFinalPiece(transcriptIsComing: false) {
            pieces.append(VoicePendingPiece(piece: last, transcript: Task { text }))
        }
        voiceHoldLateWords(of: pieces, stoppedAt: now)
        cancelDictation(offeringUndo: false)
    }

    /// The text of a dictation held before it was ready arrived (`text` empty: nothing was heard).
    /// `leading`: words said before it, which go in front.
    /// `keepsRecordingIfEmpty`: a quick finish that heard nothing (the engines may have run out of time with the
    /// keyboard going away) leaves the recording for the next keyboard to transcribe with time to spare.
    private static func finishHold(id: UUID, text: String, fallback: String?, leading: String = "", held: Bool,
                                   keepsRecordingIfEmpty: Bool = false, newItem: HeldDictation) {
        HeldDictationWork.end(id)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let final = joined(leading, trimmed.isEmpty ? (fallback ?? "") : trimmed)
        guard held else {
            // Nothing was held (no audio, no caption yet): hold the text now, if any.
            if !final.isEmpty {
                var item = newItem
                item.text = final
                HeldDictationStore.hold(item)
            }
            return
        }
        guard let current = HeldDictationStore.current(), current.id == id else { return } // a newer one took its place
        // The recording transcribed with time to spare beats the live caption.
        if trimmed.isEmpty, keepsRecordingIfEmpty, current.needsTranscription {
            if !leading.isEmpty { HeldDictationStore.lead(id: id, with: leading) }
            AppGroupConfig.appendLog("HeldDictation", "Nothing finished yet: the recording waits for the next keyboard")
            return
        }
        if final.isEmpty {
            HeldDictationStore.clear(id: id)
        } else {
            HeldDictationStore.resolve(id: id, text: final)
        }
        AppGroupConfig.appendLog("HeldDictation", "Finished a held dictation's text (\(final.count) chars)")
    }

    private static func joined(_ leading: String, _ text: String) -> String {
        leading.isEmpty ? text : text.isEmpty ? leading : leading + " " + text
    }

    /// Writes the recording's header and the in-progress record (`InProgressRecording`), so a keyboard iOS freezes
    /// or ends from here on still leaves what was said. Recording goes on. Every `checkpointInterval` while
    /// recording, and when the host resigns active or memory runs short.
    func checkpointDictation() {
        guard state == .recording, mayHoldDictation else { return }
        heldRecovery.lastCheckpoint = dictationNow()
        guard let recording = webViewEngine.checkpointRecording() else { return }
        let id = heldRecovery.checkpointID ?? UUID()
        heldRecovery.checkpointID = id
        let heard = partialText.trimmingCharacters(in: .whitespacesAndNewlines)
        let leading = voice.typing.carried.filter(\.piece.mayHold).text
        InProgressRecording(id: id, fileName: recording.fileName, duration: recording.duration,
                            fallbackText: heard.isEmpty ? nil : heard, leadingText: leading.isEmpty ? nil : leading,
                            at: dictationNow(), mayLeavePhone: !dictationIsPrivate).save()
    }

    /// The host is active again: a held dictation is offered if the bar is idle.
    func hostDidBecomeActive() {
        feedback.rearm(.hostActive) // iOS may have stopped the haptic engine while the host was away
        offerInterruptedDictationIfAny()
    }

    /// A memory warning mid-dictation: hold what was heard (iOS may end the keyboard next), then finish now, while
    /// the keyboard is still up, with what was heard. The hold goes once the text is in.
    func dictationMemoryWarning() {
        guard state == .recording else { return }
        AppGroupConfig.appendLog("HeldDictation", "Memory warning mid-dictation: finishing now")
        checkpointDictation()
        confirmDictation()
    }

    /// The finished transcript of a dictation that was ✓'d before the keyboard was stopped or ✕ kept it for Undo.
    /// Returns true when it was taken here. `transcript` nil: nothing was heard.
    func heldDictationReceivedTranscript(_ transcript: String?, serial: Int) -> Bool {
        if let id = heldRecovery.pendingID, heldRecovery.pendingSerial == serial {
            heldRecovery.pendingID = nil
            heldRecovery.pendingSerial = nil
            let fallback = heldRecovery.pendingFallback
            heldRecovery.pendingFallback = nil
            if let last = heldRecovery.pendingFinalPiece {
                let text = transcript ?? ""
                let pieces = heldRecovery.pendingPieces + [VoicePendingPiece(piece: last, transcript: Task { text })]
                heldRecovery.pendingFinalPiece = nil
                heldRecovery.pendingPieces = []
                if state != .recording { webViewEngine.discardRecording() }
                voiceHoldLateWords(of: pieces, stoppedAt: heldRecovery.pendingStoppedAt)
                return true
            }
            let leading = heldRecovery.pendingLeading, earlier = heldRecovery.pendingEarlier
            heldRecovery.pendingLeading = ""
            heldRecovery.pendingEarlier = nil
            let item = HeldDictation(id: id, source: .interruptedKeyboard, text: transcript ?? "")
            if let earlier {
                Task { [weak self] in
                    let before = await earlier.value
                    Self.finishHold(id: id, text: item.text, fallback: fallback, leading: before, held: true,
                                    keepsRecordingIfEmpty: true, newItem: item)
                    if let self, self.heldChip?.id == id { self.offerInterruptedDictationIfAny() }
                }
            } else {
                Self.finishHold(id: id, text: item.text, fallback: fallback, leading: leading, held: true,
                                keepsRecordingIfEmpty: true, newItem: item)
            }
            if state != .recording { webViewEngine.discardRecording() }
            if heldChip?.id == id { offerInterruptedDictationIfAny() }
            return true
        }
        if heldRecovery.confirmDeliversSerial == serial {
            heldRecovery.confirmDeliversSerial = nil
            if state != .recording { webViewEngine.discardRecording() }
            cancelRestoreTextArrived(transcript ?? "", generation: heldRecovery.cancelRestore?.generation)
            return true
        }
        // A ✓ from an earlier dictation than the one on now: never inserted into it.
        return serial != heldRecovery.dictationSerial
    }

    // MARK: The Paste chip

    /// On appearance (and when the host is active again): offer a held dictation as the Paste chip. One that only
    /// has its recording is transcribed first.
    func offerInterruptedDictationIfAny() {
        guard state == .idle, !isPrivacyMode else {
            if isPrivacyMode, heldChip != nil { heldChip = nil }
            return
        }
        Self.migrateLegacyInterruptedDictation()
        // A recording an earlier keyboard was frozen or ended in the middle of becomes a held dictation.
        InProgressRecording.adoptOrphan(activeFileName: webViewEngine.activeRecordingFileName, now: dictationNow())
        let item = HeldDictationStore.current(now: dictationNow())
        let offered = HeldDictationChip.offer(for: item, isPrivate: isPrivacyMode, onBar: false)
        if let item, offered == nil, !item.needsTranscription {
            HeldDictationStore.clear(id: item.id) // nothing to paste
        }
        let chip = item?.leftTheBar == true ? nil : offered
        if chip == nil {
            heldRecovery.barChipShownAt = nil
        } else if heldChip?.id != chip?.id {
            heldRecovery.barChipShownAt = dictationNow()
        }
        let becameReady = chip?.phase == .ready && (heldChip?.id != chip?.id || heldChip?.phase != .ready)
        if heldChip != chip { heldChip = chip }
        if becameReady, let id = chip?.id { noteHeldChipSeenSoon(id) }
        if heldMenuChip != offered { heldMenuChip = offered }
        if let item, offered?.phase == .transcribing { transcribeHeld(item) }
    }

    /// The older "Paste Dictation" store (text only, `dictation.interruptedText`) becomes a held dictation once.
    private static func migrateLegacyInterruptedDictation() {
        guard let text = AppGroupConfig.interruptedDictation else { return }
        AppGroupConfig.interruptedDictation = nil
        HeldDictationStore.hold(HeldDictation(source: .interruptedKeyboard, text: text))
    }

    private func transcribeHeld(_ item: HeldDictation) {
        // Already being finished in this process (the quick finish after the keyboard was stopped, or another view).
        guard !HeldDictationWork.isRunning(item.id) else { return }
        guard let url = HeldDictationStore.audioURL(of: item), FileManager.default.fileExists(atPath: url.path) else {
            Self.finishHold(id: item.id, text: "", fallback: item.fallbackText, leading: item.leadingText ?? "", held: true,
                            newItem: item)
            offerInterruptedDictationIfAny()
            return
        }
        guard HeldDictationWork.begin(item.id) else { return }
        AppGroupConfig.appendLog("HeldDictation", String(format: "Transcribing a held recording (%.1f s)", item.duration ?? 0))
        let transcribe = transcribeHeldRecording
        let strings = webViewEngine.contextualStrings
        Task { [weak self] in
            let text = await transcribe(url, strings)
            Self.finishHold(id: item.id, text: text, fallback: item.fallbackText, leading: item.leadingText ?? "", held: true,
                            newItem: item)
            self?.offerInterruptedDictationIfAny()
        }
    }

    /// Refreshes the bar and menu chips only if the store now holds a different dictation (or none).
    func syncHeldDictationChips() {
        guard state == .idle, !isPrivacyMode else { return }
        let current = HeldDictationStore.current(now: dictationNow())
        let shownID = heldChip?.id ?? heldMenuChip?.id
        if current?.id != shownID { offerInterruptedDictationIfAny() }
    }

    /// Paste: inserts the held dictation. The keyboard's own goes through the finish (formatting, My Words, the
    /// cleanup style) like any dictation; the app's text is final and goes in as it is.
    func pasteRecoverableDictation() {
        guard state == .idle, let chip = heldChip ?? heldMenuChip, chip.phase == .ready else { return }
        // While the keyboard stayed open, a newer dictation (or a private one, or another keyboard) may have
        // replaced, cleared or expired what this chip shows: never paste the stale text.
        guard let current = HeldDictationStore.current(now: dictationNow()), current.id == chip.id else {
            offerInterruptedDictationIfAny()
            AppGroupConfig.appendLog("HeldDictation", "Skipped pasting a stale held dictation (\(chip.source.rawValue))")
            return
        }
        HeldDictationStore.clear(id: chip.id)
        heldChip = nil
        heldMenuChip = nil
        feedback.playKeyTap()
        AppGroupConfig.appendLog("HeldDictation", "Pasted a held dictation (\(chip.text.count) chars, \(chip.source.rawValue))")
        switch chip.source {
        case .interruptedKeyboard:
            KeyboardEventChannel.post(.heldDictationPasted) // lesson event
            pastesHeldDictation(staysOnPhone: !chip.mayLeavePhone)
            finishDictation(with: chip.text)
        case .app:
            KeyboardEventChannel.post(.appDictationPasted) // lesson event
            insertDictatedTranscript(chip.text)
        }
    }

    /// The chip's ✕: forgets the held dictation and deletes its recording.
    func dismissHeldDictation() {
        guard heldChip != nil else { return }
        feedback.playKeyTap()
        discardRecoverableDictation()
        AppGroupConfig.appendLog("HeldDictation", "Dismissed a held dictation")
    }

    func discardRecoverableDictation() {
        if let id = heldChip?.id ?? heldMenuChip?.id ?? HeldDictationStore.current()?.id { HeldDictationStore.clear(id: id) }
        heldChip = nil
        heldMenuChip = nil
    }

    /// Typing, a suggestion, a new dictation or the keyboard going: the bar's chip steps aside for good (it stayed in
    /// the way of the suggestions, owner 2026-11-29). The ••• menu's Paste Dictation still offers it.
    func moveHeldDictationToMenu() {
        guard let chip = heldChip else { return }
        HeldDictationStore.leaveTheBar(id: chip.id)
        heldChip = nil
        heldRecovery.barChipShownAt = nil
    }

    /// How long the bar's ready chip is up before it counts as seen.
    static let heldChipSeenAfter: TimeInterval = 2

    /// A ready chip up for `heldChipSeenAfter` has been seen: it stays in this appearance until the first input, and
    /// the next keyboard leaves it to the ••• menu. Marked now, not when the keyboard goes: iOS often ends a keyboard
    /// (its host quit or killed) without `viewWillDisappear`, and the chip then came back on every keyboard.
    private func noteHeldChipSeenSoon(_ id: UUID) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.heldChipSeenAfter * 1_000_000_000))
            guard let self, self.heldChip?.id == id, self.heldChip?.phase == .ready else { return }
            HeldDictationStore.leaveTheBar(id: id)
        }
    }

    /// The keyboard is going: a chip that was up for a moment has been seen, so the next keyboard leaves it to the
    /// ••• menu. A presentation that flickers (shown and gone at once) doesn't count.
    func heldDictationKeyboardWillDisappear() {
        guard heldChip != nil, let shown = heldRecovery.barChipShownAt,
              dictationNow().timeIntervalSince(shown) >= 2 else { return }
        moveHeldDictationToMenu()
    }

    // MARK: ✕ on a long dictation: Undo

    /// Called by ✕ before the bar resets. Returns true when the dictation is kept for Undo.
    func keepCancelledDictationForUndo() -> Bool {
        // ✕ on "Transcribing…" after Undo was tapped: the restore is called off.
        if heldRecovery.cancelRestore?.restoreRequested == true {
            dropCancelRestore()
            return false
        }
        // voice: typed after ✓. The words stay in the field, so Undo would write them twice.
        if voice.typing.finalPiece != nil, voice.typing.finalPieceWasShown { return false }
        heldRecovery.cancelLeading = state == .cleaningUp ? "" : voice.typing.carry // a known transcript has them already
        guard DictationCancelRestore.offersUndo(elapsed: elapsedDictationSeconds, isPrivate: !mayHoldDictation),
              let seconds = elapsedDictationSeconds else { return false }
        heldRecovery.cancelGeneration &+= 1
        let generation = heldRecovery.cancelGeneration
        switch state {
        case .recording:
            guard let interrupted = webViewEngine.interrupt(keepRecording: false) else { return false }
            heldRecovery.cancelRestore = DictationCancelRestore(generation: generation, seconds: seconds)
            heldRecovery.confirmDeliversSerial = nil
            Task { [weak self] in
                let text = await interrupted.text.value
                self?.cancelRestoreTextArrived(text, generation: generation)
            }
        case .transcribing:
            heldRecovery.cancelRestore = DictationCancelRestore(generation: generation, seconds: seconds)
            heldRecovery.confirmDeliversSerial = heldRecovery.dictationSerial
        case .cleaningUp:
            guard let text = heldRecovery.transcriptInFlight else { return false }
            heldRecovery.cancelRestore = DictationCancelRestore(generation: generation, seconds: seconds, text: text)
            heldRecovery.confirmDeliversSerial = nil
        case .idle, .error:
            return false
        }
        // Cancelled all the same: no keyboard takes its recording over later.
        stopHeldWatch()
        if let id = heldRecovery.checkpointID {
            heldRecovery.checkpointID = nil
            InProgressRecording.clear(id: id)
        }
        AppGroupConfig.appendLog("KeyboardExt", String(format: "Cancelled a %.0f s dictation: Undo offered", seconds))
        return true
    }

    func showCancelRestoreNotice() {
        guard let restore = heldRecovery.cancelRestore else { return }
        showBarNotice(BarNotice(message: restore.message, actionTitle: "Undo", action: .restoreCancelledDictation))
        heldRecovery.cancelRestoreTimer?.invalidate()
        let generation = restore.generation
        // A main-run-loop timer (not a display link), so it ends on time on a device too.
        let timer = Timer(timeInterval: DictationCancelRestore.window, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.heldRecovery.cancelRestore?.generation == generation,
                      self.heldRecovery.cancelRestore?.restoreRequested != true else { return }
                self.dropCancelRestore()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        heldRecovery.cancelRestoreTimer = timer
    }

    /// Undo on "Discarded 0:42": the dictation goes in as if ✓ had been tapped.
    func restoreCancelledDictation() {
        guard var restore = heldRecovery.cancelRestore, state == .idle else { return }
        feedback.playKeyTap()
        KeyboardEventChannel.post(.cancelledDictationRestored) // lesson event
        heldRecovery.cancelRestoreTimer?.invalidate()
        heldRecovery.cancelRestoreTimer = nil
        guard let text = restore.text else {
            // Still being finished: show Transcribing… until it is.
            restore.restoreRequested = true
            heldRecovery.cancelRestore = restore
            state = .transcribing
            return
        }
        heldRecovery.cancelRestore = nil
        insertRestored(text)
    }

    private func insertRestored(_ text: String) {
        heldRecovery.cancelCarried = [] // they are in `text`
        AppGroupConfig.appendLog("KeyboardExt", "Undo: restored a cancelled dictation (\(text.count) chars)")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if state == .transcribing { state = .idle }
            voiceTypingDidEndDictation() // typed meanwhile
            showBarNotice(BarNotice(message: "Nothing was heard"))
            return
        }
        if state == .transcribing { state = .idle }
        finishDictation(with: text)
    }

    func cancelRestoreTextArrived(_ text: String, generation: Int?) {
        guard var restore = heldRecovery.cancelRestore, restore.generation == generation else { return }
        let text = Self.joined(heldRecovery.cancelLeading, text)
        heldRecovery.cancelLeading = ""
        if restore.restoreRequested {
            heldRecovery.cancelRestore = nil
            insertRestored(text)
            return
        }
        restore.text = text
        heldRecovery.cancelRestore = restore
    }

    /// The Undo offer ends (its time is up, typing, a new dictation, the keyboard hid).
    func dropCancelRestore() {
        heldRecovery.cancelRestoreTimer?.invalidate()
        heldRecovery.cancelRestoreTimer = nil
        guard let restore = heldRecovery.cancelRestore else { return }
        heldRecovery.cancelRestore = nil
        if restore.restoreRequested, state == .transcribing {
            state = .idle
            voiceTypingDidEndDictation() // typed meanwhile: no later text belongs to those words
        }
        if barNotice?.action == .restoreCancelledDictation { dismissBarNotice() }
        let earlier = heldRecovery.cancelCarried
        heldRecovery.cancelCarried = []
        voiceAddCarriedLate(earlier) // voice
    }
}
