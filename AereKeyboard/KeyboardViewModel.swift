import Combine
import Foundation
import QuartzCore
import UIKit

enum KeyboardDictationState: Equatable {
    case idle
    case recording
    case transcribing
    /// Apple Intelligence (or the rule-based fallback) is rewriting the transcript; ✕ aborts and inserts nothing.
    case cleaningUp
    case error(String)
}

/// The last cleaned dictation, while the suggestion bar offers "Undo Cleanup".
/// Line breaks spoken at the very start / end of a dictation ("new line …"), kept outside the cleaned body.
struct DictationFraming: Equatable {
    var leading = ""
    var trailing = ""

    /// Splits off leading / trailing line breaks: ("\nHello\n") -> ("\n", "Hello", "\n").
    static func split(_ text: String) -> (DictationFraming, String) {
        let leading = String(text.prefix(while: { $0 == "\n" }))
        let rest = text.dropFirst(leading.count)
        let trailing = String(rest.reversed().prefix(while: { $0 == "\n" }))
        let body = rest.dropLast(trailing.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return (DictationFraming(leading: leading, trailing: trailing), body)
    }
}

struct DictationCleanupUndo: Equatable {
    /// Exactly what was inserted (including a leading separator space, if one was added).
    var inserted: String
    /// What replaces it on undo: the same separator plus the raw transcript.
    var original: String
}

struct FieldTraits: Equatable {
    var returnKeyType: UIReturnKeyType = .default
    var keyboardType: UIKeyboardType = .default
    var autocorrectionType: UITextAutocorrectionType = .default
    var autocapitalizationType: UITextAutocapitalizationType = .sentences
    var isSecureTextEntry: Bool = false
    var enablesReturnKeyAutomatically: Bool = false
    var hasText: Bool = false
    var textContentType: UITextContentType?
    /// An app's own field says light or dark; `.default` is a web page's.
    var keyboardAppearance: UIKeyboardAppearance = .light

    var role: FieldRole {
        FieldRole.classify(contentType: isMessageBoxLabelledAsCode ? nil : textContentType,
                           isSecureTextEntry: isSecureTextEntry, keyboardType: keyboardType)
    }

    /// WebKit sets autocorrection to yes or no on every field, where other apps leave the default. In a page, a return
    /// sent on its own overtakes the word sent just before it: the page sends "good " and "morning" lands in the next
    /// message. Nothing tells the keyboard when the word has arrived, so there the two stay in one piece.
    var mayBeWebField: Bool { autocorrectionType == .yes }
}

@MainActor
final class KeyboardViewModel: ObservableObject {
    // MARK: - Dictation State (observed by SwiftUI Top Accessory Bar)
    @Published var state: KeyboardDictationState = .idle {
        didSet {
            // The bottom-row mic key shows the recording state.
            if oldValue != state { onGridStateChanged?() }
            // The style / language trays belong to a recording; any other state closes them.
            if state != .recording, dictationTray != .none { dictationTray = .none }
            if state != .recording, isWaitingForSound { isWaitingForSound = false }
            // The neural next-word model neither loads nor runs while dictating (memory and the Neural Engine
            // go to speech).
            if oldValue != state { shareDictationState() }
            // The mic starting or stopping can stop iOS's haptic engine: start from fresh generators.
            if (oldValue == .recording) != (state == .recording) { feedback.rearm(.dictation) }
        }
    }
    /// The models' flag lives as long as the process, this keyboard may not: one closed while it showed an error left the flag
    /// on, and no model came back. So an appearing keyboard says it again.
    func shareDictationState() { NeuralPredictor.shared.isDictating = state != .idle }
    /// Dictation was started before the capture page had loaded, and no audio has arrived yet: what is said now is lost, so
    /// the dictation line is pale and still (`WaitingForSound`). False all along when the page was ready.
    @Published private(set) var isWaitingForSound = false
    @Published var waveformBars: [CGFloat] = Array(repeating: 0.14, count: 28)
    @Published var partialText: String = ""
    @Published var hasFullAccess: Bool = false
    /// How live dictation is visualised (scribble / bars / dither / glow); chosen in the app, re-read on every appearance.
    @Published var dictationVisualStyle: DictationVisualStyle = AppGroupConfig.dictationVisualStyle
    /// The dictation bar control (✕ / ✓) under a finger right now, for its pressed look (the bar's taps are handled
    /// by `SuggestionTapLayer`, so SwiftUI never sees the press).
    @Published var pressedBarControl: BarControl?
    /// Bumped by every ✕ (`cancelDictation`), so the Scribble effect can tell "cancelled" (scribble-out) from
    /// "inserted" when the bar returns to idle. Set before `state` changes, read with it.
    private(set) var dictationCancelSerial = 0
    /// Set after a cleaned dictation is inserted; the bar shows "Undo Cleanup" until the user types or moves on.
    @Published private(set) var cleanupUndo: DictationCleanupUndo?
    /// A held dictation the bar offers to paste (HeldDictationRecovery.swift): one the keyboard was stopped in the
    /// middle of, or one made in the app (`HeldDictation`).
    @Published var heldChip: HeldDictationChip?
    /// The held dictation the ••• menu's Paste Dictation offers: the same one, also after the bar's chip stepped aside.
    @Published var heldMenuChip: HeldDictationChip?
    /// Held-dictation and cancel-Undo bookkeeping (HeldDictationRecovery.swift).
    var heldRecovery = HeldDictationRecoveryState()
    /// When the current dictation started (its length decides whether ✕ offers Undo).
    var dictationStartedAt: Date?
    /// The clock for dictation lengths and held items (tests move it).
    var dictationNow: () -> Date = { Date() }
    /// Transcribes a held recording (tests put a fake one in).
    var transcribeHeldRecording: (URL, [String]) async -> String = { url, strings in
        await HeldDictationTranscriber.transcribe(url, contextualStrings: strings)
    }
    /// The field's role (password, one-time code, username…), from its traits. See `FieldRole`.
    @Published private(set) var fieldRole: FieldRole = .standard

    /// Privacy mode (password / code / card fields): no predictions, autocorrect, learning, swipe, dictation,
    /// Apple Intelligence or logging of what is typed.
    var isPrivacyMode: Bool { fieldRole.isSensitive }

    /// Show the 🔑 chip that switches to the next keyboard so iOS AutoFill can appear.
    var showsAutoFillChip: Bool {
        fieldRole.offersAutoFillSwitch && AppGroupConfig.showPasswordsChip && state == .idle
    }

    /// A word was finished with space: (typed word, stood = left as typed and known). Drives the touch model.
    var onWordCommitted: ((String, Bool) -> Void)?
    /// The previous word was changed by a joint fix after it had been reported as standing: its taps weren't what
    /// was meant, so the touch model must not learn them.
    var onEarlierWordRevised: (() -> Void)?

    /// Switches to the next keyboard (Apple's, for AutoFill). Set by the controller.
    var advanceToNextInputModeHandler: (() -> Void)?

    private var settingsCheck = FieldSettingsCheck()
    /// Time source for `settingsCheck` (tests drive it by hand).
    var settingsClock: () -> CFTimeInterval = { CACurrentMediaTime() }
    private var isWaitingForFieldSettings: Bool { settingsCheck.isWaiting(now: settingsClock()) }
    /// Nothing typed or dictated here is learned, recorded or put in a history. A field that never said what it is may be for
    /// a password or a code, so it counts too, also after autocorrect stopped waiting for iOS's answer.
    var keepsNothing: Bool { isPrivacyMode || isIncognito || fieldTraits.isBlank }
    private var settingsRetry: Task<Void, Never>?

    /// Live dictation's marked words, a cursor being dragged and a selection are left alone, and so is a dictation's own edit
    /// (`ownEdits`: the cursor is on its way back to the text, `voiceReplaceBehindCursor`).
    /// The question goes straight to the app, not through `proxyAdjustPosition`: the cursor doesn't move, so it is no edit by
    /// hand and what is known about the text stays known.
    private var canAskForFieldSettings: Bool {
        state != .recording && voice.typing.ownEdits == 0 && voice.live?.marked.isEmpty != false && !isTrackpadActive && textSelection == nil && canReadHost()
    }

    private func askForFieldSettings() {
        if canAskForFieldSettings { adjustTextPositionHandler?(0) }
        settingsRetry?.cancel()
        settingsRetry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: FieldSettingsCheck.retryAfter)
            guard !Task.isCancelled, let self, self.isWaitingForFieldSettings else { return }
            self.askForFieldSettings()
        }
    }

    private func applyFieldRole(_ traits: FieldTraits) {
        let role = traits.role
        if role != fieldRole { fieldRole = role }
        predictionEngine.isPrivate = role.isSensitive
        predictionEngine.learnsNothing = isIncognito || traits.isBlank
        noteDictationPrivacy()
        if role.isSensitive {
            if heldChip != nil { heldChip = nil }
            if heldMenuChip != nil { heldMenuChip = nil }
            if cleanupUndo != nil { cleanupUndo = nil }
        }
    }

    func useAutoFillKeyboard() {
        flushPendingEdits()
        feedback.playModifierTap()
        advanceToNextInputModeHandler?()
    }

    // MARK: - Toolbar State (observed by SwiftUI Top Accessory Bar)
    @Published var showNumberRow: Bool = AppGroupConfig.showNumberRow
    @Published var isWideLayout: Bool = false
    /// Whether the wide (unfolded) keyboard is split right now: the user's choice for the orientation the inner
    /// display is in (`splitPreferences`, `wideOrientation`). Narrow keyboards ignore it.
    @Published private(set) var splitKeyboardEnabled: Bool = AppGroupConfig.splitKeyboardPreferences.isSplit(for: .landscape)
    /// Split or full keys, per orientation of the unfolded display (the app's "When Unfolded" settings and the ••• menu).
    private(set) var splitPreferences: SplitKeyboardPreferences = AppGroupConfig.splitKeyboardPreferences
    /// Which way the unfolded display is turned, as the controller last measured it (see
    /// `WideKeyboardOrientation.classify`). Only matters while the keyboard is wide.
    private(set) var wideOrientation: WideKeyboardOrientation = .landscape
    /// A regular iPhone in landscape (Apple's landscape keys, never split), as the controller last measured it
    /// (`KeyboardLayoutMetrics.isPhoneLandscape`).
    private(set) var isPhoneLandscape = false
    @Published var suggestions: [TextSuggestion] = []
    /// "•••" menu (Split / Full keyboard, number row, the bar tools), shown in place of the keys (`BarPanelView`).
    @Published var isShowingMoreMenu: Bool = false {
        didSet {
            guard oldValue != isShowingMoreMenu else { return }
            if isShowingMoreMenu { barTools.panel = .menu } else if barTools.panel == .menu { barTools.panel = nil }
        }
    }
    /// The bar tools' state: the open panel, clipboard, ✨ Fix, writing tools, Scan Text (BarTools.swift).
    let barTools = BarToolsState()
    /// Geometry of the keyboard for the current extension width (native-measured, see KeyboardLayoutMetrics).
    @Published private(set) var layoutMetrics: KeyboardLayoutMetrics = KeyboardLayoutMetrics.resolve(
        width: 402,
        showNumberRow: AppGroupConfig.showNumberRow,
        splitEnabled: AppGroupConfig.splitKeyboardPreferences.isSplit(for: .landscape)
    )

    // MARK: - keys: delete-swipe, editing panel, one-handed, shortcodes, incognito (logic in KeysFeatures.swift)
    /// The features' state and behaviour.
    private(set) lazy var keys = KeysController(viewModel: self)
    /// What those features show in the suggestion bar in place of the suggestions (nil: the normal bar).
    @Published var keysBarContent: KeysBarContent?
    /// The character the delete key removed on touch-down (a slide from delete puts it back and deletes words).
    private var keysDeletedOnPress: String?

    func keysInsert(_ text: String) {
        voiceHandEditBegins(.insert)
        lastInternalMutationTime = CACurrentMediaTime()
        lastInsertionAppendedAutoSpace = false
        proxyInsert(text)
    }

    func keysDeleteBackward(_ count: Int) {
        lastInternalMutationTime = CACurrentMediaTime()
        lastInsertionAppendedAutoSpace = false
        for _ in 0..<max(0, count) { proxyDeleteBackward() }
    }

    /// Moves the host's cursor by `hostOffset` UTF-16 units.
    func keysAdjust(_ hostOffset: Int) {
        guard hostOffset != 0 else { return }
        lastInternalMutationTime = CACurrentMediaTime()
        proxyAdjustPosition(hostOffset)
    }

    var keysLastAdjustTime: CFTimeInterval { lastAdjustTime }
    /// The text before the cursor, with edits the host hasn't shown yet (`readContextBefore`).
    func keysContextBefore() -> String { readContextBefore() }
    /// The host's own text before the cursor.
    func keysHostContextBefore() -> String? { documentContextBeforeInputProvider?() }
    func keysContextAfter() -> String { documentContextAfterInputProvider?() ?? "" }

    /// A slide from the delete key takes over the press, if hold-to-repeat hasn't started and the press didn't undo an
    /// autocorrect or a swiped word: the repeat stops and the character deleted on touch-down comes back.
    func keysTakeOverDeletePress() -> Bool {
        guard !deleteDidRepeat, !deleteRevertedAutocorrect, deleteRepeatTask != nil else { return false }
        deleteRepeatTask?.cancel()
        deleteRepeatTask = nil
        if let restored = keysDeletedOnPress {
            keysDeletedOnPress = nil
            keysInsert(restored)
        }
        return true
    }

    /// After an edit made by these features: the word being typed, shift, return key and suggestions follow the text.
    func keysResyncAfterEdit() {
        predictionEngine.clearLastAutocorrect()
        predictionEngine.clearCommittedWords()
        resetTapGeometry()
        let contextBefore = readContextBefore()
        activeWordPrefix = predictionEngine.currentWord(before: contextBefore)
        updateAutoCapitalization(contextBefore: contextBefore)
        updateReturnKeyAppearance(hasText: hasTextProvider?() ?? !contextBefore.isEmpty)
        onGridStateChanged?()
        refreshSuggestionsImmediate(contextBefore: contextBefore)
    }

    /// Incognito: nothing typed is learned (the bar still predicts and autocorrect still works).
    func keysApplyIncognito(_ on: Bool) {
        predictionEngine.learnsNothing = on || fieldTraits.isBlank
        noteDictationPrivacy()
    }

    // MARK: - Grid State (pushed directly to UIKit NativeKeyboardGridView — zero SwiftUI grid overhead!)
    private(set) var page: KeyboardPage = .letters
    private(set) var shiftState: ShiftState = .lowercase
    private(set) var keyPopupsEnabled: Bool = AppGroupConfig.keyPopupsEnabled
    private(set) var autocorrectEnabled: Bool = AppGroupConfig.autocorrectEnabled
    private(set) var autoCapitalizationEnabled: Bool = AppGroupConfig.autoCapitalizationEnabled
    private(set) var doubleSpacePeriodEnabled: Bool = AppGroupConfig.doubleSpacePeriodEnabled
    private(set) var showGlobeKey: Bool = AppGroupConfig.showGlobeKey
    /// The user's bottom row and key height (Layout › Bottom Row in the app), validated for this presentation;
    /// nil = the built-in row. Decoded once per appearance (`refreshState`) or when the app says it changed
    /// (`reloadBottomRowLayout`), never per keystroke.
    private(set) var bottomRowLayout: BottomRowLayout?
    /// Points the user's key height adds to every key row (0 = native).
    var keyHeightOffset: CGFloat { CGFloat(bottomRowLayout?.heightPreset.keyHeightOffset ?? 0) }
    private var needsInputModeSwitchKey = true
    private(set) var showTopRowDigitHints: Bool = AppGroupConfig.showTopRowDigitHints
    /// Last known extension view width (drives `layoutMetrics`).
    private(set) var layoutWidth: CGFloat = 0
    private(set) var returnKeyAppearance: ReturnKeyAppearance = .from(.default)
    private(set) var isTrackpadActive: Bool = false

    /// Local shadow of the active word currently being typed so hit-target biasing needs zero
    /// proxy IPC and boundary autocorrect never deletes against a stale `documentContextBeforeInput`.
    private(set) var activeWordPrefix: String = "" {
        didSet {
            // Keep per-tap geometry aligned with the shadow word (cleared on word boundaries, trimmed on delete).
            if activeWordPrefix.isEmpty {
                activeWordTaps.removeAll()
            } else if activeWordTaps.count > activeWordPrefix.count {
                activeWordTaps.removeLast(activeWordTaps.count - activeWordPrefix.count)
            }
            syncTapGeometryToEngine()
        }
    }

    /// Spatial log-likelihoods of each tap in `activeWordPrefix` (letter -> log P(tap | letter)).
    private var activeWordTaps: [[Character: Double]] = []
    /// Geometry reported by the grid for the letter about to be committed via `handleCharacterTap`.
    private var pendingTapGeometry: [Character: Double]?
    /// Geometry reported by the grid for the space about to be committed via `handleSpaceTap` (a space tap near the
    /// bottom letter row may have been one of them: the next word's merge check, `noteSpaceTapAfterLastWord`).
    private var pendingSpaceGeometry: [Character: Double]?

    let webViewEngine = WebViewDictationEngine()
    /// words: Learn from my fixes, dictation history and Paste Last (`DictationEditLearning.swift`).
    let words = DictationWordsSession.forKeyboard()
    /// voice: live words in the field, voice commands, edit by voice, open mic (VoiceDictation.swift).
    let voice = VoiceSessionState()
    let feedback = KeyboardFeedbackEngine()

    /// One prediction engine per typing language (`TypingLanguageEngine`); English alone is the English engine.
    private let predictionEngine = TypingLanguageEngine()

    // MARK: - Typing languages (TypingLanguageLayout.swift, TypingLanguageEngine.swift)

    /// The user's languages (Settings › Languages in the app), re-read on every appearance.
    private(set) var languageSettings = KeyboardLanguageSettings()
    /// The language being typed: its layout, accents and autocorrect. The globe key switches it.
    var typingLanguage: KeyboardLanguage { predictionEngine.active }
    /// The letter keys the grid draws (the primary language's layout, holding the bilingual partner's letters too).
    private(set) var typingLayout: TypingLanguageLayout = .english
    /// Shown on the space bar for a moment after the language changes or the keyboard appears (Apple shows the
    /// language's name); nil otherwise.
    private(set) var spaceBarLabel: String?
    private var spaceBarLabelTask: Task<Void, Never>?
    /// More than one typing language: the globe key switches between them (and then to the next keyboard).
    var cyclesTypingLanguages: Bool { languageSettings.enabled.filter(TypingLanguageSupport.hasLayout).count >= 2 }

    /// Applies the user's languages and the one last typed in (kept across appearances while it is enabled).
    func reloadTypingLanguages() {
        let settings = AppGroupConfig.keyboardLanguages
        let changed = settings != languageSettings
        languageSettings = settings
        predictionEngine.apply(settings, active: AppGroupConfig.activeTypingLanguage)
        applyTypingLanguage(announce: changed && cyclesTypingLanguages)
    }

    /// The next enabled language (the globe key). Returns false after the last one, where the globe goes on to the
    /// next keyboard (the language list starts over next time).
    @discardableResult
    func switchToNextTypingLanguage() -> Bool {
        let enabled = languageSettings.enabled.filter(TypingLanguageSupport.hasLayout)
        guard enabled.count >= 2, let i = enabled.firstIndex(of: typingLanguage) else { return false }
        let next = i + 1 < enabled.count ? enabled[i + 1] : nil
        guard let next else { return false }
        setTypingLanguage(next)
        return true
    }

    func setTypingLanguage(_ language: KeyboardLanguage) {
        guard language != typingLanguage else { return }
        predictionEngine.apply(languageSettings, active: language)
        AppGroupConfig.activeTypingLanguage = language
        predictionEngine.clearCommittedWords()
        predictionEngine.clearLastAutocorrect()
        applyTypingLanguage(announce: true)
        if loadsLanguages { loadLanguagesAfterAppearing() }
        prepareSwipeWords()
        updateReturnKeyAppearance()
        refreshSuggestionsImmediate()
    }

    /// Telugu's word model is read once the keyboard is up, on a queue; the bar and swipes take it up when it is in.
    private var loadsLanguages = false
    var isWaitingForLanguages: Bool { predictionEngine.isWaitingForTelugu }
    func loadLanguagesAfterAppearing() {
        loadsLanguages = true
        predictionEngine.loadInBackground { [weak self] in
            guard let self else { return }
            if let load = TypingLanguageEngine.lastLoad {
                AppGroupConfig.appendLog("Keyboard", String(format: "Telugu ready after %.0f ms (%.0f ms reading)", load.total, load.reading))
            }
            self.prepareSwipeWords()
            self.scheduleSuggestionRefresh()
        }
    }

    /// The keyboard hid: what was read above goes.
    func releaseLanguagesAfterHiding() {
        loadsLanguages = false
        predictionEngine.releaseBackgroundLanguages()
    }

    private func applyTypingLanguage(announce: Bool) {
        let partner = predictionEngine.partnerLanguage
        typingLayout = TypingLanguageLayout.resolve(primary: typingLanguage, partner: partner)
        // Dictation follows the language on the keys (W6's router; the globe or the Languages page changed it).
        DictationLanguageRouter.activeTypingLanguage = typingLanguage
        if announce {
            let name = TypingLanguageSupport.spaceBarName(typingLanguage)
            spaceBarLabel = partner.map { "\(name) · \(TypingLanguageSupport.spaceBarName($0))" } ?? name
            spaceBarLabelTask?.cancel()
            spaceBarLabelTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                guard let self, !Task.isCancelled else { return }
                self.spaceBarLabel = nil
                self.onGridStateChanged?()
            }
        }
        onGridStateChanged?()
    }

    /// The grid's next-letter prior keyed by the layout's own keys: a folding language's model predicts plain
    /// letters, so an accented key (ñ, ü, é on a hold) is as likely as its base letter.
    private func layoutPrior(_ prior: [Character: Double]) -> [Character: Double] {
        guard !typingLayout.isEnglish, !prior.isEmpty else { return prior }
        var out = prior
        for key in typingLayout.letterRows.joined() {
            guard let base = FoldedText.baseLetter(of: key), let ch = key.first, let p = prior[Character(base)] else { continue }
            out[ch] = p
        }
        return out
    }

    /// Tests / benchmarks: use an in-memory personal model so runs don't learn from each other.
    /// The other typing languages' personal models, written when the keyboard hides.
    func saveTypingLanguageModels() { predictionEngine.savePersonalModels() }

    func usePersonalLanguage(_ personal: PersonalLanguage) {
        predictionEngine.personal = personal
    }

    private(set) var fieldTraits = FieldTraits()
    private var lastShiftTapTime: CFTimeInterval = 0
    /// `lastInternalMutationTime` when shift was last tapped: any typing since then ends the double-tap window.
    private var shiftTapMutationMark: CFTimeInterval = 0
    private var lastSpaceTapTime: CFTimeInterval = 0
    var lastInternalMutationTime: CFTimeInterval = 0
    private var lastInsertionAppendedAutoSpace: Bool = false
    private var shiftWasManuallyTapped: Bool = false
    /// The caps lock on now came from a field that asks for all capitals, not from a double tap.
    private var capsLockIsTheFields = false
    private var deleteDidRepeat: Bool = false
    private var deleteRevertedAutocorrect: Bool = false
    private var suggestionRequestGeneration: UInt64 = 0
    private var deleteRepeatTask: Task<Void, Never>?
    private var suggestionDebounceTask: Task<Void, Never>?
    // MARK: - Dictation cleanup (see `finishDictation(with:)`)
    /// Builds the post-processor for a dictation (nil: insert the raw transcript). Tests inject a fake.
    var postProcessorProvider: () -> DictationPostProcessor? = { DictationPostProcessing.fromSettings() }
    /// Longest the cleanup may take before the fallback text is inserted instead, unless the post-processor asks for
    /// its own limit (`DictationPostProcessor.timeLimit(for:)`: the rewriting styles take longer).
    var cleanupTimeout: TimeInterval = 4.0
    /// Longest cleanup + translation may take.
    var translationTimeout: TimeInterval = 8.0
    /// The post-processor for the dictation in progress (created when recording starts, so it can warm up).
    private var activePostProcessor: DictationPostProcessor?
    private var cleanupTask: Task<Void, Never>?
    private var cleanupTimeoutTask: Task<Void, Never>?
    private var cleanupGeneration: UInt64 = 0
    /// Casual writes all lower case: its text keeps a lower-case first letter even where a sentence starts.
    private var cleanupKeepsLowerCase = false
    /// Something of this dictation was said in Incognito, a private field or one iOS says nothing about: the person's own
    /// provider (OwnKeyCleaner.swift) never gets it, also when that has changed by the time it is cleaned up.
    private(set) var dictationIsPrivate = false
    /// The cleaners that may ask that provider, while they are in use.
    private let providerCleaners = NSHashTable<OwnKeyCleaner>.weakObjects()
    /// Picked in the tray while Incognito is on in an app with a style of its own: for this dictation only.
    private var styleForThisDictation: DictationStyleChoice?
    /// "Casual in Messages" in the recording bar, for a moment after a pick that is kept for the app.
    @Published private(set) var styleNotice: String?
    static let styleNoticeTime: TimeInterval = 2.5

    #if DEBUG
    /// Drives the DEBUG-only synthetic dictation session (see `startSyntheticDictation`).
    fileprivate var syntheticDictationTimer: Timer?
    /// Fake transcribing → cleanup phases after ✓ / the auto "tour" (see `startSyntheticDictation`).
    fileprivate var syntheticPhaseTask: Task<Void, Never>?
    fileprivate var syntheticRunsPhases = false
    #endif

    private static let wordBoundaryPunctuation: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}", "\"", "”"]
    private static let autoSpaceAbsorbPunctuation: Set<Character> = [".", ",", "!", "?", ";", ":"]

    // MARK: - UIInputViewController Callbacks
    var insertTextHandler: ((String) -> Void)?
    var deleteBackwardHandler: (() -> Void)?
    var nextKeyboardHandler: (() -> Void)?
    var adjustTextPositionHandler: ((Int) -> Void)?
    var documentContextBeforeInputProvider: (() -> String?)?
    var documentContextAfterInputProvider: (() -> String?)?
    var hasTextProvider: (() -> Bool)?
    var onHeightChange: ((CGFloat) -> Void)?
    var onGridStateChanged: (() -> Void)?

    // MARK: - Host text shadow (docs/research/multi-word-autocorrect.md, Stage 1)

    /// What the text before the cursor will be once the host has applied every edit the keyboard sent. Lets a
    /// commit go ahead (and edit correctly) while a slow host's `documentContextBeforeInput` is still behind.
    private var hostShadow = HostTextShadow()
    /// Whether the host's text can be read: only while the keyboard is shown (set by the controller).
    var canReadHost: () -> Bool = { true }
    /// Whether edits still reach the host (set by the controller).
    var canWriteHost: () -> Bool = { true }
    /// Whether an edit would wait now, and might not be made then (`FieldProxy.isBusy`).
    var hostIsBusy: () -> Bool = { false }
    /// Whether this field has shown any text (some apps never do).
    private(set) var hostHasShownText = false
    /// The field the shadow is about, as far as iOS has said.
    private var fieldDocument: UUID?

    /// Restarts the shadow from the host's text. Apps say nil, not "", for an empty field; from a keyboard that isn't shown, nil
    /// says nothing.
    private func resetHostShadow(before host: String?, after: String?) {
        hostShadow.reset(before: host ?? (canReadHost() ? "" : nil), after: after)
    }

    /// Every edit goes through these, so the shadow sees them in the order the host will apply them.
    /// Live dictated words in the field are committed first: the host would replace them with the edit.
    func proxyInsert(_ text: String) {
        flushPendingReturn()
        voice.newTextComes()
        voiceHandEditBegins(.insert)
        if voice.typing.ownEdits == 0 {
            voice.typing.trail.didInsert(text)
            if text.contains("\n") { voice.typing.didTypeReturn() }
        }
        hostShadow.didInsert(text, at: CACurrentMediaTime())
        insertTextHandler?(text)
    }

    func proxyDeleteBackward() {
        flushPendingReturn()
        if voiceHandEditBegins(.delete) { return } // it took the last character off the dictated words
        if voice.typing.ownEdits == 0 { voice.typing.trail.didDelete() }
        hostShadow.didDeleteBackward(at: CACurrentMediaTime())
        deleteBackwardHandler?()
    }

    func proxyAdjustPosition(_ offset: Int) {
        flushPendingReturn()
        voiceHandEditBegins(.move)
        voice.typing.trail.invalidate()
        hostShadow.invalidate()
        lastAdjustTime = CACurrentMediaTime()
        adjustTextPositionHandler?(offset)
    }

    /// A return on its way to the host, after a word that went in with it.
    private struct PendingReturn {
        /// The word it goes in after.
        let word: String
        let document: UUID?
        /// Whether the host showed any text when return was pressed (some never do).
        let hostShowedText: Bool
    }
    private var pendingReturn: PendingReturn?
    var returnIsPending: Bool { pendingReturn != nil }
    /// Counts pending returns, so a scheduled one never sends a later one early.
    private var pendingReturnID: UInt64 = 0
    /// Runs the block on the next main-loop turn (tests hold it back).
    var nextTurn: (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }

    /// Sends a return one main-loop turn after the word it follows, which went in just now. iOS gives the host all of
    /// a keyboard's edits from one turn as a single change, and hosts that send or submit on return look for a change
    /// that is exactly a line break: "morning\n" put a new line in the message instead of sending it.
    /// The shadow has the return at once, so everything the keyboard decides from the text already counts it.
    /// Nothing before it can be undone afterwards (`insertCorrection`).
    func sendReturnNextTurn(after word: String) {
        pendingReturn = PendingReturn(word: word, document: voice.documentIdentifier?(),
                                      hostShowedText: !(documentContextBeforeInputProvider?() ?? "").isEmpty)
        hostShadow.didInsert("\n", at: CACurrentMediaTime())
        voice.typing.trail.didInsert("\n")
        voice.typing.didTypeReturn()
        pendingReturnID &+= 1
        let id = pendingReturnID
        nextTurn { [weak self] in
            guard let self, self.pendingReturnID == id else { return }
            self.flushPendingReturn()
        }
        predictionEngine.clearAllAutocorrectHistory()
    }

    /// Sends the pending return now, ahead of whatever comes next: every edit, and anything that leaves the text
    /// (another keyboard, dictation, the keyboard going away), calls this first. Drops it when the field is no longer
    /// the one return was pressed in.
    func flushPendingReturn() {
        guard let pending = pendingReturn else { return }
        pendingReturn = nil
        let host = documentContextBeforeInputProvider?()
        let shown = host ?? ""
        let document = voice.documentIdentifier?()
        let otherField = pending.document != nil && document != nil && pending.document != document
        let emptied = pending.hostShowedText && shown.isEmpty
        let changed = hostShadow.locate(host: shown, after: nil, now: CACurrentMediaTime()) == .diverged
            && !shown.hasSuffix(pending.word)
        guard !otherField, !emptied, !changed else {
            resetHostShadow(before: host, after: documentContextAfterInputProvider?())
            return
        }
        insertTextHandler?("\n")
    }

    /// When the keyboard last moved the cursor (the host's context trails it for a moment).
    private var lastAdjustTime: CFTimeInterval = 0
    /// After this long without a move, the host's context is taken to show where the cursor is.
    static let hostSettleSeconds: CFTimeInterval = 0.15

    /// The text before the cursor to base a decision on. When the host is only behind (its text is an earlier state
    /// of what the keyboard sent — `UITextDocumentProxy` applies edits in order), this is what the text will be once
    /// those edits land, so a commit neither skips its correction nor deletes against stale text. Otherwise it is the
    /// host's text, and the shadow restarts from it.
    private func resolveContextBefore(_ host: String?, after: String?) -> (text: String, match: HostTextShadow.Match) {
        if host?.isEmpty == false { hostHasShownText = true }
        let match = hostShadow.locate(host: host ?? "", after: after, now: CACurrentMediaTime())
        switch match {
        case .caughtUp:
            hostShadow.hostCaughtUp()
            return (host ?? "", match)
        case .behind:
            return (hostShadow.expectedText, match)
        case .unknown, .diverged:
            resetHostShadow(before: host, after: after)
            // An app that never shows its text hasn't shown that it changed either.
            return (host ?? "", host == nil && !hostHasShownText ? .unknown : match)
        }
    }

    /// Reads and resolves the text before the cursor (see `resolveContextBefore`).
    private func readContextBefore(after: String? = nil) -> String {
        resolveContextBefore(documentContextBeforeInputProvider?(), after: after).text
    }

    /// Total extension height (suggestion bar + key grid) for the current width class.
    var preferredKeyboardHeight: CGFloat {
        layoutMetrics.totalHeight
    }

    var micKeyState: MicKeyState {
        switch state {
        case .recording: return .recording
        case .transcribing, .cleaningUp: return .transcribing
        case .idle, .error: return .idle
        }
    }

    /// Called by the controller whenever the extension view's width changes (fold / unfold / rotation).
    /// - Parameter orientation: which way the unfolded display is turned; nil works it out from the width alone
    ///   (`WideKeyboardOrientation.classify` without a screen). A rotation switches split <-> full by itself when the
    ///   two orientations' settings differ.
    /// - Parameter phoneLandscape: the keyboard is a regular iPhone's in landscape (no split setting applies).
    func updateLayoutWidth(_ width: CGFloat, orientation: WideKeyboardOrientation? = nil, phoneLandscape: Bool = false) {
        guard width > 10 else { return }
        layoutWidth = width
        isPhoneLandscape = phoneLandscape && width >= KeyboardLayoutMetrics.wideThreshold
        // Only the unfolded keyboard has an orientation setting: narrower ones (every other iPhone, the closed Duo)
        // and a phone in landscape leave the split flag alone, so they never rebuild their grid for it.
        if KeyboardLayoutMetrics.isUnfoldedWidth(width, phoneLandscape: isPhoneLandscape) {
            wideOrientation = orientation ?? WideKeyboardOrientation.classify(keyboardWidth: width, screenSize: nil)
            applyEffectiveSplit()
        }
        recomputeLayoutMetrics()
    }

    /// Sets `splitKeyboardEnabled` from the preference for the current orientation. When that changes the key grid
    /// is told to rebuild (its own split flag is pushed by `onGridStateChanged`).
    private func applyEffectiveSplit() {
        let split = splitPreferences.isSplit(for: wideOrientation)
        guard split != splitKeyboardEnabled else { return }
        splitKeyboardEnabled = split
        onGridStateChanged?()
    }

    /// How the host presented the view this time (drives the platter-strip compensation, see
    /// `KeyboardLayoutMetrics.HostPresentation`); set by the controller on each appearance.
    private(set) var hostPresentation: KeyboardLayoutMetrics.HostPresentation = .fresh

    func setHostPresentation(_ value: KeyboardLayoutMetrics.HostPresentation) {
        guard value != hostPresentation else { return }
        hostPresentation = value
        recomputeLayoutMetrics()
    }

    private func recomputeLayoutMetrics() {
        let next = KeyboardLayoutMetrics.resolve(
            width: layoutWidth > 10 ? layoutWidth : layoutMetrics.width,
            showNumberRow: showNumberRow,
            splitEnabled: splitKeyboardEnabled,
            hostPresentation: hostPresentation,
            keyHeightOffset: keyHeightOffset,
            phoneLandscape: isPhoneLandscape
        )
        if next != layoutMetrics {
            let heightChanged = abs(next.totalHeight - layoutMetrics.totalHeight) > 0.25
            layoutMetrics = next
            if heightChanged { onHeightChange?(next.totalHeight) }
        }
        if isWideLayout != next.isWide {
            isWideLayout = next.isWide
            closeBarPanel() // fold / unfold: the menu's tiles differ (bar)
        }
    }

    init() {
        refreshSuggestionsImmediate()
    }

    deinit {
        deleteRepeatTask?.cancel()
        suggestionDebounceTask?.cancel()
        cleanupTask?.cancel()
        cleanupTimeoutTask?.cancel()
        #if DEBUG
        syntheticDictationTimer?.invalidate()
        syntheticPhaseTask?.cancel()
        #endif
    }

    func attachWebView(to containerView: UIView) {
        webViewEngine.attach(to: containerView)
    }

    func updateLexicon(_ lexicon: UILexicon) {
        let entries = lexicon.entries.map { (input: $0.userInput, text: $0.documentText) }
        updateLexicon(entries)
        // Contact names and text-replacement phrases bias dictation toward the user's own words. words: contact
        // names only with Include Contact Names on; My Words go first (`OnDeviceSpeechRuntime.makeBackend`).
        webViewEngine.contextualStrings = DictationVocabulary.lexiconHints(
            entries,
            includeContacts: AppGroupConfig.includeContactNamesInDictation)
        scheduleSuggestionRefresh()
    }

    /// The names and shortcuts of the supplementary lexicon, for tapping and swiping. They stay in memory.
    func updateLexicon(_ entries: [(input: String, text: String)]) {
        predictionEngine.updateLexicon(entries)
        prepareSwipeWords()
    }

    /// Builds the table of the person's own words ahead of the first swipe, or drops it with Slide to Type off.
    func prepareSwipeWords() {
        let words = predictionEngine.swipeWords
        guard keys.slideToTypeEnabled else { return words.unload() }
        guard keys.swipeTypingEnabled else { return }
        words.prepare(for: predictionEngine.swipeDecoders(contextBefore: nil).map(\.decoder.model))
    }

    // MARK: - Probabilistic Key Resolution Support

    /// Next-letter distribution for the grid's probabilistic hit-testing.
    func nextLetterPrior(forPrefix prefix: String) -> [Character: Double] {
        layoutPrior(predictionEngine.nextLetterPrior(forPrefix: prefix, contextBefore: readContextBefore()))
    }

    /// Probability the current word ends here (the grid's space-vs-bottom-row gap decision).
    func wordEndProbability(forPrefix prefix: String) -> Double {
        predictionEngine.wordEndProbability(forPrefix: prefix, contextBefore: readContextBefore())
    }

    /// The same for the "." key's top edge, where a broken word is not repaired the way a space repairs it.
    func periodEndProbability(forPrefix prefix: String) -> Double {
        let misspelled = TextPredictionEngine.periodEndMisspelled
        return predictionEngine.wordEndProbability(forPrefix: prefix, contextBefore: readContextBefore(),
                                                   misspelledEnd: misspelled < 0 ? nil : misspelled)
    }

    /// Called by the grid right before it commits a letter, with that tap's spatial likelihoods.
    func recordLetterTapGeometry(_ geometry: [Character: Double]) {
        pendingTapGeometry = geometry
    }

    /// Called by the grid right before it commits a space, with that tap's letter likelihoods (" " = the space bar).
    func recordSpaceTapGeometry(_ geometry: [Character: Double]) {
        pendingSpaceGeometry = geometry
    }

    /// Called by the grid right before it commits a "," that may have been aimed at the space bar beside it.
    func recordCommaBesideSpace() {
        commaBesideSpace = isAutocorrectActive ? .next : nil
    }

    private enum CommaBesideSpace: Equatable {
        /// The tap about to be handled.
        case next
        /// Typed at `at`; `mutation` is `lastInternalMutationTime` then: anything the keyboard did since makes it a comma for good.
        case typed(at: CFTimeInterval, mutation: CFTimeInterval)
    }
    private var commaBesideSpace: CommaBesideSpace?

    /// "great,how": a letter straight (within a second) after a comma typed on the space bar's side of its key. Nobody writes that on
    /// purpose nearly as often as they miss the space bar, so the comma becomes the space it was meant to be.
    /// Returns the letter to type: a capital where the field starts every word with one.
    private func turnStrayCommaIntoSpace(before text: String) -> String {
        guard case .typed(let time, let mutation)? = commaBesideSpace else { return text }
        commaBesideSpace = nil
        guard mutation == lastInternalMutationTime, CACurrentMediaTime() - time < 1, text.count == 1, text.first?.isLetter == true,
              readContextBefore().hasSuffix(",") else { return text }
        proxyDeleteBackward()
        proxyInsert(" ")
        updateAutoCapitalization()
        return shiftState == .shifted ? text.uppercased() : text
    }

    private func syncTapGeometryToEngine() {
        let aligned = !activeWordTaps.isEmpty &&
            activeWordTaps.count == activeWordPrefix.count &&
            !activeWordTaps.contains(where: { $0.isEmpty })
        predictionEngine.setActiveTapGeometry(word: activeWordPrefix, taps: aligned ? activeWordTaps : nil)
    }

    /// Drops geometry whenever the shadow word is re-derived from the host (it may no longer match the taps).
    private func resetTapGeometry() {
        activeWordTaps.removeAll()
        pendingTapGeometry = nil
        syncTapGeometryToEngine()
    }

    func setWideLayout(_ wide: Bool) {
        guard isWideLayout != wide else { return }
        isWideLayout = wide
    }

    func refreshState(hasFullAccess: Bool, needsInputModeSwitchKey: Bool, traits: FieldTraits) {
        flushPendingReturn() // before the shadow restarts from this field's text
        // A swipe belongs to the field it was made in (`viewWillDisappear` put in a word still on its way).
        dropPendingSwipe()
        lastSwipedWord = nil
        self.hasFullAccess = hasFullAccess
        // Like Apple's keyboard, draw a globe exactly when the system is not already showing one (Face ID
        // iPhones put the system globe in the chin below the keyboard). Never hidden when iOS needs it
        // (App Review guideline 4.4.1), so the old Globe Key setting no longer applies.
        reloadTypingLanguages()
        // Several typing languages: a language key even where iOS draws its own globe.
        self.showGlobeKey = needsInputModeSwitchKey || cyclesTypingLanguages
        self.needsInputModeSwitchKey = needsInputModeSwitchKey
        if AppGroupConfig.lastNeedsInputModeSwitchKey != needsInputModeSwitchKey {
            // Tells the app's Bottom Row editor whether this iPhone needs the keyboard's own globe.
            AppGroupConfig.lastNeedsInputModeSwitchKey = needsInputModeSwitchKey
        }
        self.bottomRowLayout = AppGroupConfig.bottomRowLayout?.validated(needsGlobe: needsInputModeSwitchKey || cyclesTypingLanguages)
        self.showTopRowDigitHints = AppGroupConfig.showTopRowDigitHints
        self.showNumberRow = AppGroupConfig.showNumberRow
        self.splitPreferences = AppGroupConfig.splitKeyboardPreferences
        self.splitKeyboardEnabled = splitPreferences.isSplit(for: wideOrientation)
        let visualStyle = AppGroupConfig.dictationVisualStyle
        if dictationVisualStyle != visualStyle { dictationVisualStyle = visualStyle }
        reloadDictationTraySettings()
        self.isShowingMoreMenu = false
        recomputeLayoutMetrics()
        self.keyPopupsEnabled = AppGroupConfig.keyPopupsEnabled
        self.autocorrectEnabled = AppGroupConfig.autocorrectEnabled
        self.autoCapitalizationEnabled = AppGroupConfig.autoCapitalizationEnabled
        self.doubleSpacePeriodEnabled = AppGroupConfig.doubleSpacePeriodEnabled
        self.fieldTraits = traits
        applyFieldRole(traits)
        reloadSmartChipSettings()
        keys.refreshOnAppear() // keys
        self.lastInsertionAppendedAutoSpace = false
        self.shiftWasManuallyTapped = false
        // New field / appearance: drop Undo Cleanup; the "Paste Dictation" offer is re-read from the
        // App Group by `offerInterruptedDictationIfAny()` (so it isn't lost by just re-showing the keyboard).
        if cleanupUndo != nil { cleanupUndo = nil }
        if heldChip != nil { heldChip = nil }
        if heldMenuChip != nil { heldMenuChip = nil }
        voice.ledger.reset() // voice: undo never reaches into another field
        voice.typing.trail.invalidate()
        lastShiftTapTime = 0 // a shift tapped in the last field
        fieldDocument = voice.documentIdentifier?()
        settingsCheck = FieldSettingsCheck()
        let initialContext = documentContextBeforeInputProvider?()
        hostHasShownText = initialContext?.isEmpty == false
        resetHostShadow(before: initialContext, after: documentContextAfterInputProvider?())
        resetTapGeometry()
        self.activeWordPrefix = predictionEngine.currentWord(before: initialContext)
        predictionEngine.reloadLearnedWords()
        wordsDidAppear() // words
        updateReturnKeyAppearance(hasText: traits.hasText)

        feedback.refreshSettings()
        onHeightChange?(preferredKeyboardHeight)
        updateAutoCapitalization(contextBefore: initialContext)
        onGridStateChanged?()
        refreshSuggestionsImmediate(contextBefore: initialContext)
    }

    /// `editsWereDropped`: some of the keyboard's own edits never reached the field (FieldProxy.swift), so nothing it knows of the
    /// text holds.
    func handleTextDidChange(traits: FieldTraits, editsWereDropped: Bool = false) {
        if editsWereDropped { pendingReturn = nil }
        flushPendingReturn()
        // Another field is never an echo of our edits, however alike the texts are: two empty fields, or an empty one right after
        // a word was typed. Without identifiers a change of capitals gives it away.
        let capitalsChanged = traits.autocapitalizationType != fieldTraits.autocapitalizationType
        let document = voice.documentIdentifier?()
        var isOtherField = capitalsChanged
        if let document, let fieldDocument { isOtherField = document != fieldDocument }
        if isOtherField || document != nil { fieldDocument = document }
        if isOtherField { settingsCheck = FieldSettingsCheck() }
        let roleChanged = traits.role != fieldRole
        self.fieldTraits = traits
        applyFieldRole(traits)
        if !traits.isBlank || canAskForFieldSettings, settingsCheck.asks(about: traits, now: settingsClock()) { askForFieldSettings() }
        wordsObserveTextChange(traits: traits) // words: follows a dictation for the user's fixes
        // Skip duplicate synchronous work right after our own keystroke already updated state
        // (host-app XPC echoes commonly arrive 30–120ms after insertText/deleteBackward).
        let now = CACurrentMediaTime()
        if now - lastInternalMutationTime < 0.120, !isOtherField, !capitalsChanged, !roleChanged, !editsWereDropped {
            updateReturnKeyAppearance(hasText: traits.hasText)
            onGridStateChanged?()
            return
        }
        let contextBefore = documentContextBeforeInputProvider?()
        if isOtherField { hostHasShownText = false }
        if contextBefore?.isEmpty == false { hostHasShownText = true }
        // A late echo of the keyboard's own edits (the host's text is what we sent, or an earlier state of it while
        // the rest is in flight) is not an external edit: keep the look-back window, the revert record and the taps.
        let after = documentContextAfterInputProvider?()
        let match = isOtherField || editsWereDropped ? .diverged : hostShadow.locate(host: contextBefore ?? "", after: after, now: now)
        switch match {
        case .caughtUp, .behind:
            if match == .caughtUp { hostShadow.hostCaughtUp() }
            AutocorrectLagStats.shared.update { $0.lateEchoesKept += 1 }
            if capitalsChanged { updateAutoCapitalization(contextBefore: hostShadow.expectedText) }
            updateReturnKeyAppearance(hasText: traits.hasText)
            onGridStateChanged?()
            scheduleSuggestionRefresh()
            return
        case .unknown, .diverged:
            resetHostShadow(before: contextBefore, after: after)
        }
        // External text edit or cursor jump: resync shadow prefix & clear transient state
        AutocorrectLagStats.shared.update { $0.lateResets += 1 }
        if !isTrackpadActive || editsWereDropped { clearTextSelection() }
        if isTrackpadActive, editsWereDropped {
            // The cursor isn't where the steps so far would have put it.
            trackpadContinuation?.cancel()
            trackpadMap = TrackpadTextMap(before: contextBefore ?? "", after: after ?? "")
        }
        if editsWereDropped { keys.editsWereDropped() }
        // The cursor moved or the text changed from outside: the swiped word belonged to the old position.
        lastSwipedWord = nil
        voice.typing.trail.invalidate() // dictated words waiting for their final text keep what they show
        // So does one still being worked out, unless the host says this is the same field.
        if let pending = pendingSwipe, pending.document == nil || pending.document != voice.documentIdentifier?() { dropPendingSwipe() }
        lastInsertionAppendedAutoSpace = false
        shiftWasManuallyTapped = false
        if isOtherField || editsWereDropped {
            voice.ledger.reset()
            // The last key and shift were for the other field, and this field's next notice is no echo of them.
            lastShiftTapTime = 0
            lastInternalMutationTime = 0
        }
        predictionEngine.clearLastAutocorrect()
        predictionEngine.clearCommittedWords()
        // A late echo of the cleaned insertion keeps "Undo Cleanup"; a real edit or cursor move ends it.
        if let undo = cleanupUndo, isOtherField || !Self.contextStillEnds(contextBefore ?? "", with: undo.inserted) {
            dismissCleanupUndo()
        }
        resetTapGeometry()
        activeWordPrefix = predictionEngine.currentWord(before: contextBefore)
        updateReturnKeyAppearance(hasText: traits.hasText)
        updateAutoCapitalization(contextBefore: contextBefore)
        onGridStateChanged?()
        scheduleSuggestionRefresh()
    }

    /// The app saved a new bottom row or key height while this keyboard is on screen (its own Try It field):
    /// re-read it and redraw now. Returns whether anything changed.
    @discardableResult
    func reloadBottomRowLayout() -> Bool {
        let next = AppGroupConfig.bottomRowLayout?.validated(needsGlobe: needsInputModeSwitchKey || cyclesTypingLanguages)
        guard next != bottomRowLayout else { return false }
        bottomRowLayout = next
        recomputeLayoutMetrics()
        onHeightChange?(preferredKeyboardHeight)
        onGridStateChanged?()
        return true
    }

    // MARK: - Toolbar Toggles

    func toggleNumberRow() {
        feedback.playModifierTap()
        showNumberRow.toggle()
        AppGroupConfig.showNumberRow = showNumberRow
        recomputeLayoutMetrics()
        onHeightChange?(preferredKeyboardHeight)
        onGridStateChanged?()
    }

    /// The ••• menu's Split / Full: sets the choice for the orientation the unfolded display is in now (the other
    /// orientation keeps its own).
    func setSplitKeyboard(_ enabled: Bool) {
        isShowingMoreMenu = false
        guard splitKeyboardEnabled != enabled else { return }
        toggleSplitKeyboard()
    }

    func toggleMoreMenu() {
        toggleBarMenu()
    }

    func toggleSplitKeyboard() {
        feedback.playModifierTap()
        let enabled = !splitKeyboardEnabled
        splitPreferences.setSplit(enabled, for: wideOrientation)
        AppGroupConfig.setSplitKeyboard(enabled, for: wideOrientation)
        splitKeyboardEnabled = enabled
        recomputeLayoutMetrics()
        onGridStateChanged?()
    }

    // MARK: - Shift & Page Navigation (Touch-down haptic fired by NativeKeyboardGridView)

    /// Two shift taps this close together are a double tap: caps lock on, whatever state the first tap found
    /// (off, or already on from auto-capitalization at a sentence start).
    static let shiftDoubleTapWindow: CFTimeInterval = 0.5
    /// Time source for shift double-tap detection (tests drive it by hand).
    var shiftClock: () -> CFTimeInterval = { CACurrentMediaTime() }

    func handleShiftTap() {
        flushPendingSwipe() // shift is for what comes next, not for the swiped word
        let now = shiftClock()
        let isDoubleTap = lastShiftTapTime > 0
            && now - lastShiftTapTime < Self.shiftDoubleTapWindow
            && lastInternalMutationTime == shiftTapMutationMark
        switch shiftState {
        case .capsLock:
            shiftState = .lowercase
            shiftWasManuallyTapped = false
            lastShiftTapTime = 0
        case .lowercase, .shifted:
            if isDoubleTap {
                shiftState = .capsLock
                capsLockIsTheFields = false
                shiftWasManuallyTapped = false
                lastShiftTapTime = 0
            } else {
                // Auto-capitalized (.shifted) or off: the first tap toggles, and starts the double-tap window.
                shiftState = shiftState == .shifted ? .lowercase : .shifted
                shiftWasManuallyTapped = shiftState == .shifted
                lastShiftTapTime = now
                shiftTapMutationMark = lastInternalMutationTime
            }
        }
        onGridStateChanged?()
    }

    func toggleNumberPage() {
        if page == .letters {
            page = .numbers
        } else {
            page = .letters
            updateAutoCapitalization()
        }
        onGridStateChanged?()
    }

    /// Restores the shift state captured when a shift press-and-slide began (native: shift reverts after
    /// the one slid-onto letter is typed).
    func restoreShiftState(_ state: ShiftState) {
        guard shiftState != state else { return }
        shiftState = state
        shiftWasManuallyTapped = false
        lastShiftTapTime = 0
        onGridStateChanged?()
    }

    func toggleSymbolPage() {
        page = (page == .symbols) ? .numbers : .symbols
        onGridStateChanged?()
    }

    func handleGlobeTap() {
        flushPendingEdits()
        // Several typing languages: the globe goes through them first, like Apple's list of keyboards. Where iOS
        // draws its own globe (Face ID iPhones) ours is only the language key, so it starts the list over.
        if cyclesTypingLanguages {
            if switchToNextTypingLanguage() { return }
            let first = languageSettings.enabled.first(where: TypingLanguageSupport.hasLayout) ?? .english
            if needsInputModeSwitchKey {
                AppGroupConfig.activeTypingLanguage = first
                predictionEngine.apply(languageSettings, active: first)
                applyTypingLanguage(announce: false)
                nextKeyboardHandler?()
            } else {
                setTypingLanguage(first)
            }
            return
        }
        nextKeyboardHandler?()
    }

    // MARK: - Ultra-Fast Character Input & Apple-Exact Autocorrect Triggers

    func handleCharacterTap(_ rawText: String, fromLongPress: Bool = false) {
        flushPendingSwipe()
        if isWaitingForLanguages { loadLanguagesAfterAppearing() }
        voiceHandEditBegins(.insert, typing: rawText)
        // French AZERTY's apostrophe key: ’ right after a letter, ´ elsewhere (`FrenchApostropheKey`).
        let text = rawText == FrenchApostropheKey.key && typingLayout.language == .french && !fromLongPress
            ? FrenchApostropheKey.typed(after: activeWordPrefix.isEmpty ? nil : activeWordPrefix)
            : fromLongPress ? rawText : turnStrayCommaIntoSpace(before: rawText)
        let perfToken = KeyboardSignpost.begin(.keystroke)
        defer { KeyboardSignpost.end(.keystroke, perfToken) }
        dismissCleanupUndo()
        lastInternalMutationTime = CACurrentMediaTime()
        defer { commaBesideSpace = commaBesideSpace == .next ? .typed(at: CACurrentMediaTime(), mutation: lastInternalMutationTime) : nil }
        let swipedBefore = lastSwipedWord
        lastSwipedWord = nil
        lastSpaceTapTime = 0
        // Typing on right after a swiped word starts a new word: "good morning" swiped, then "mom" -> "good morning mom"
        // (Apple's QuickPath and Hex keep a space pending after the word the same way). A letter, digit or opening mark
        // goes in after a space; `, . ! ? ; : ) ] } ' - /` stay against the word. Only when the host still ends with
        // the swiped word (the cursor didn't move).
        if let swiped = swipedBefore, let first = text.first, first.isLetter || first.isNumber || "([{«“‘¿¡".contains(first),
           readContextBefore().hasSuffix(swiped), Self.endsAtWordStart(readContextBefore(), word: swiped) {
            proxyInsert(" ")
            activeWordPrefix = ""
            activeWordTaps.removeAll()
        }

        let singleChar: Character? = (text.count == 1) ? text.first : nil
        let mayAbsorbAutoSpace = lastInsertionAppendedAutoSpace && !fromLongPress &&
            singleChar.map { Self.autoSpaceAbsorbPunctuation.contains($0) } == true
        let isWordBoundaryPunct = !fromLongPress &&
            singleChar.map { Self.wordBoundaryPunctuation.contains($0) } == true

        // Only pay for synchronous textDocumentProxy XPC reads when punctuation or auto-space absorption
        // actually needs document context; normal letter taps insert immediately with zero proxy stalls!
        if mayAbsorbAutoSpace || isWordBoundaryPunct {
            let contextAfterRead = isWordBoundaryPunct ? documentContextAfterInputProvider?() : nil
            let (contextBefore, hostMatch) = resolveContextBefore(documentContextBeforeInputProvider?(), after: contextAfterRead)

            // 1. Auto-space absorption: if a QuickType pill just appended a trailing space
            //    and the user immediately taps punctuation (.,!?;:), remove that auto-space first!
            if mayAbsorbAutoSpace && contextBefore.hasSuffix(" ") {
                proxyDeleteBackward()
                proxyInsert(text)
                activeWordPrefix = ""
                lastInsertionAppendedAutoSpace = false
                shiftWasManuallyTapped = false
                predictionEngine.clearLastAutocorrect()
                updateAutoCapitalization()
                updateReturnKeyAppearance(hasText: true)
                onGridStateChanged?()
                refreshSuggestionsImmediate()
                return
            }

            lastInsertionAppendedAutoSpace = false

            // 2. Punctuation-triggered autocorrect (e.g. "helo." -> "hello.", "dont," -> "don't,", "i!" -> "I!"),
            //    including retroactive fixes of the previous word ("tye cat." -> "the cat.").
            if isWordBoundaryPunct {
                if commitActiveWord(trigger: text, contextBefore: contextBefore, hostMatch: hostMatch, contextAfter: contextAfterRead).insertedTrigger {
                    activeWordPrefix = ""
                    shiftWasManuallyTapped = false
                    updateAutoCapitalization()
                    updateReturnKeyAppearance(hasText: true)
                    onGridStateChanged?()
                    refreshSuggestionsImmediate()
                    return
                }

                predictionEngine.clearLastAutocorrect()
                proxyInsert(text)
                activeWordPrefix = ""
                shiftWasManuallyTapped = false
                updateAutoCapitalization()
                updateReturnKeyAppearance(hasText: true)
                onGridStateChanged?()
                refreshSuggestionsImmediate()
                return
            }
        }

        // 3. Fast-path standard character insertion (ZERO synchronous XPC proxy reads!)
        lastInsertionAppendedAutoSpace = false
        predictionEngine.clearLastAutocorrect()
        proxyInsert(text)

        // Update local shadow word prefix for dynamic hit-target biasing & stale-proxy protection
        let tapGeometry = pendingTapGeometry
        pendingTapGeometry = nil
        if text.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "’" }) {
            let wasAligned = activeWordTaps.count == activeWordPrefix.count
            activeWordPrefix.append(text)
            if activeWordPrefix.count > 32 {
                activeWordTaps.removeAll()
                activeWordPrefix.removeFirst(activeWordPrefix.count - 32)
            } else if wasAligned {
                activeWordTaps.append(fromLongPress ? [:] : (tapGeometry ?? [:]))
                syncTapGeometryToEngine()
            }
            // French elision ("l'", "qu’"): the letters after it are a word of their own.
            if predictionEngine.isElisionBoundary(activeWordPrefix) {
                activeWordPrefix = ""
                activeWordTaps.removeAll()
                syncTapGeometryToEngine()
            }
            // Warm the next-letter prior so the grid can resolve the NEXT tap probabilistically.
            predictionEngine.prefetchNextLetterPrior(forPrefix: activeWordPrefix)
        } else {
            activeWordPrefix = ""
        }

        if shiftState == .shifted && text.rangeOfCharacter(from: .letters) != nil {
            shiftState = .lowercase
            shiftWasManuallyTapped = false
        }

        // Native: an apostrophe typed on the numbers/symbols page returns to letters ("don't", "it's").
        if page != .letters && (text == "'" || text == "’") {
            page = .letters
        }

        // Fast-path: we know text was just inserted, so field now has text!
        updateReturnKeyAppearance(hasText: true)
        onGridStateChanged?()

        // Coalesced off-main-thread spell-check so rapid burst typing NEVER blocks the main thread!
        scheduleSuggestionRefresh()
    }

    /// True when `word` at the end of `context` is a whole word (nothing letter-like right before it), so a swipe of
    /// "the" doesn't count as the end of "breathe".
    static func endsAtWordStart(_ context: String, word: String) -> Bool {
        guard context.hasSuffix(word) else { return false }
        let head = context.dropLast(word.count)
        guard let prev = head.last else { return true }
        return !(prev.isLetter || prev.isNumber || prev == "'" || prev == "’")
    }

    func handleSpaceTap() {
        flushPendingSwipe()
        voiceHandEditBegins(.insert)
        dismissCleanupUndo()
        let spaceGeometry = pendingSpaceGeometry
        pendingSpaceGeometry = nil
        lastSwipedWord = nil
        let now = CACurrentMediaTime()
        lastInternalMutationTime = now
        let contextAfter = documentContextAfterInputProvider?()
        let (contextBefore, hostMatch) = resolveContextBefore(documentContextBeforeInputProvider?(), after: contextAfter)

        // 0. If a QuickType suggestion pill just inserted a trailing auto-space,
        //    absorb the redundant first Space tap so we don't produce double spaces ("hello  "),
        //    while still arming double-space period on a rapid second Space tap.
        if lastInsertionAppendedAutoSpace && contextBefore.hasSuffix(" ") {
            lastInsertionAppendedAutoSpace = false
            activeWordPrefix = ""
            lastSpaceTapTime = now
            shiftWasManuallyTapped = false
            if page != .letters { page = .letters }
            updateAutoCapitalization()
            updateReturnKeyAppearance(hasText: true)
            onGridStateChanged?()
            refreshSuggestionsImmediate()
            return
        }

        lastInsertionAppendedAutoSpace = false

        // 1. Double-space period shortcut
        if doubleSpacePeriodEnabled,
           now - lastSpaceTapTime < 0.38,
           contextBefore.hasSuffix(" "),
           contextBefore.count >= 2 {
            let beforeSpace = contextBefore[contextBefore.index(contextBefore.endIndex, offsetBy: -2)]
            if beforeSpace.isLetter || beforeSpace.isNumber || beforeSpace == ")" || beforeSpace == "\"" || beforeSpace == "”" {
                proxyDeleteBackward()
                proxyInsert(". ")
                activeWordPrefix = ""
                lastSpaceTapTime = 0
                shiftWasManuallyTapped = false
                predictionEngine.clearLastAutocorrect()
                if page != .letters { page = .letters }
                updateAutoCapitalization()
                updateReturnKeyAppearance(hasText: true)
                onGridStateChanged?()
                refreshSuggestionsImmediate()
                return
            }
        }

        // 2. Autocorrect on Space (current word, or a joint fix with the previous word) — only applied when the
        //    host's text is what the keyboard typed, or an earlier state of it (a slow host), so asynchronous XPC lag
        //    can never delete the wrong characters from a fast burst.
        let (corrected, committedWord) = commitTypedWord(contextBefore: contextBefore, hostMatch: hostMatch, contextAfter: contextAfter)
        if !committedWord.isEmpty, !isPrivacyMode, !isWaitingForFieldSettings { predictionEngine.noteSpaceTapAfterLastWord(spaceGeometry) }
        if corrected {
            activeWordPrefix = ""
            lastSpaceTapTime = now
            shiftWasManuallyTapped = false
            if page != .letters { page = .letters }
            updateAutoCapitalization()
            updateReturnKeyAppearance(hasText: true)
            onGridStateChanged?()
            refreshSuggestionsAfterCommit()
            return
        }

        // 3. Normal space
        proxyInsert(" ")
        activeWordPrefix = ""
        lastSpaceTapTime = now
        shiftWasManuallyTapped = false
        predictionEngine.clearLastAutocorrect()
        if page != .letters { page = .letters }
        updateAutoCapitalization()
        updateReturnKeyAppearance(hasText: true)
        onGridStateChanged?()
        refreshSuggestionsAfterCommit()
    }

    /// Commits the word before the cursor ahead of a space (the space bar, or a swiped word), and learns from it.
    private func commitTypedWord(contextBefore: String, hostMatch: HostTextShadow.Match,
                                 contextAfter: String?) -> (insertedTrigger: Bool, typed: String) {
        let commit = commitActiveWord(trigger: " ", contextBefore: contextBefore, hostMatch: hostMatch, contextAfter: contextAfter)
        if !commit.typed.isEmpty, !isPrivacyMode, !fieldTraits.isBlank {
            onWordCommitted?(commit.typed, !commit.insertedTrigger && predictionEngine.isKnownWord(commit.typed))
            predictionEngine.notePersonalPair(contextBefore: commit.insertedTrigger ? readContextBefore() : contextBefore)
        }
        return commit
    }

    /// After a space committed a word: next-word suggestions, and the off-main search the next space's
    /// retroactive check needs (one context read for both).
    private func refreshSuggestionsAfterCommit() {
        let contextBefore: String? = readContextBefore()
        if isAutocorrectActive { predictionEngine.prefetchRetroactiveCandidates(contextBefore: contextBefore) }
        refreshSuggestionsImmediate(contextBefore: contextBefore)
    }

    func handleReturnTap() {
        flushPendingReturn()
        let swiped = flushPendingSwipe() ? lastSwipedWord : nil
        voice.typing.wordsBeforeReturn = nil
        voiceHandEditBegins(.insert, typing: "\n")
        let justIn = voice.typing.wordsBeforeReturn ?? swiped
        lastSwipedWord = nil
        dismissCleanupUndo()
        lastInternalMutationTime = CACurrentMediaTime()
        lastSpaceTapTime = 0
        lastInsertionAppendedAutoSpace = false
        shiftWasManuallyTapped = false

        let contextAfter = documentContextAfterInputProvider?()
        let (contextBefore, hostMatch) = resolveContextBefore(documentContextBeforeInputProvider?(), after: contextAfter)
        if !commitActiveWord(trigger: "\n", contextBefore: contextBefore, hostMatch: hostMatch, contextAfter: contextAfter).insertedTrigger {
            predictionEngine.clearLastAutocorrect()
            if let justIn, !fieldTraits.mayBeWebField {
                sendReturnNextTurn(after: justIn) // the word, or dictated words, went in just now
            } else {
                proxyInsert("\n")
            }
        }
        activeWordPrefix = ""
        if page != .letters { page = .letters }
        // A return still on its way isn't in the host's text yet, but the new line starts now.
        updateAutoCapitalization(contextBefore: pendingReturn == nil ? nil : "\n")
        updateReturnKeyAppearance()
        onGridStateChanged?()
        refreshSuggestionsImmediate()
    }

    /// Commits the word before the cursor ahead of `trigger` (space, punctuation or return): applies a joint fix of
    /// the previous word and this one when the pair makes it clear ("tye cat" -> "the cat", "wnet ot" -> "went to",
    /// "th e" -> "the"), otherwise this word's pending autocorrection. `contextBefore` is already resolved against the
    /// host shadow (`resolveContextBefore`). Returns whether it inserted `trigger` itself, and the word as typed.
    private func commitActiveWord(trigger: String, contextBefore resolved: String, hostMatch: HostTextShadow.Match,
                                  contextAfter: String?) -> (insertedTrigger: Bool, typed: String) {
        var contextBefore = resolved
        let hostWord = predictionEngine.currentWord(before: contextBefore)
        var lagging: Bool
        if case .behind = hostMatch { lagging = true } else { lagging = false }
        // In step with the keyboard's own record of the word being typed?
        var synced = activeWordPrefix.isEmpty || hostWord == activeWordPrefix
        if !synced, hostMatch != .diverged, activeWordPrefix.hasPrefix(hostWord) {
            // The host is only behind inside this word (its word is a prefix of what we typed, and nothing says the
            // text changed): edits are applied in order, so the word will end with `activeWordPrefix`.
            contextBefore = String(contextBefore.dropLast(hostWord.count)) + activeWordPrefix
            // The shadow restarted from the host's text: log the letters still in flight.
            hostShadow.didInsert(String(activeWordPrefix.dropFirst(hostWord.count)), at: CACurrentMediaTime())
            synced = true
            lagging = true
        }
        let typed = activeWordPrefix.isEmpty ? hostWord : activeWordPrefix
        guard !typed.isEmpty else { return (false, "") }
        // Words dictated just before the typing are never corrected or learned ("Meet me at" + space).
        if voice.typing.trail.reachesDictation(wordLength: max(hostWord.count, typed.count)) { return (false, "") }
        let taps: [[Character: Double]]? = (activeWordTaps.count == typed.count &&
            !activeWordTaps.contains(where: { $0.isEmpty })) ? activeWordTaps : nil

        guard isAutocorrectActive else {
            predictionEngine.noteCommittedWord(typed: typed, inserted: typed, taps: taps, locked: true, trigger: trigger)
            return (false, typed)
        }
        AutocorrectLagStats.shared.update {
            $0.commits += 1
            if hostWord != typed { $0.guardMisses += 1 }
            if lagging && synced { $0.laggingCommits += 1 }
            if !synced { $0.divergedSkips += 1 }
        }
        guard synced else {
            // The host's text really differs from what we typed: never edit blind. The word stays unlocked, so the
            // next commit can still fix it once the text is known again (it checks the text ends with it first).
            predictionEngine.noteCommittedWord(typed: typed, inserted: typed, taps: taps, locked: false, trigger: trigger)
            return (false, typed)
        }

        let isCapsLock = shiftState == .capsLock
        let pending = predictionEngine.pendingAutocorrect(
            forContextBeforeInput: contextBefore,
            contextAfterInput: contextAfter,
            enabled: true,
            isCapsLock: isCapsLock
        )
        let final = pending?.replacement ?? typed

        if !predictionEngine.isCursorMidWord(after: contextAfter),
           let fix = predictionEngine.retroactiveCorrection(contextBefore: contextBefore, currentTyped: typed, currentFinal: final,
                                                            currentTaps: taps, contextAfter: contextAfter, isCapsLock: isCapsLock) {
            for _ in 0..<fix.deleteCount {
                proxyDeleteBackward()
            }
            insertCorrection(of: fix.original, fix.replacement, trigger: trigger)
            predictionEngine.didApplyRetroactiveCorrection(fix, currentTyped: typed, taps: taps, trigger: trigger)
            onEarlierWordRevised?()
            AutocorrectLagStats.shared.update {
                $0.wordsFixed += fix.changedWords
                $0.earlierWordsFixed += 1
            }
            return (true, typed)
        }

        if let pending {
            for _ in 0..<pending.original.count {
                proxyDeleteBackward()
            }
            insertCorrection(of: pending.original, pending.replacement, trigger: trigger)
            predictionEngine.noteCommittedWord(typed: typed, inserted: pending.replacement, taps: taps, locked: false, trigger: trigger)
            AutocorrectLagStats.shared.update { $0.wordsFixed += 1 }
            return (true, typed)
        }

        predictionEngine.noteCommittedWord(typed: typed, inserted: typed, taps: taps, locked: false, trigger: trigger)
        return (false, typed)
    }

    /// Puts in a corrected word and the key that committed it, and records the correction for undo: in one piece, except
    /// return where it can go on its own. That one can't be undone: a field that acts on return can keep its text and
    /// add no line break ("good morning"), and the keyboard isn't told, so its idea of the text may be one character
    /// off. Any undo there, by backspace or from the bar, could delete too much ("goodmorfing"), also one of an earlier
    /// word, so none is kept.
    private func insertCorrection(of original: String, _ replacement: String, trigger: String) {
        if trigger == "\n", !fieldTraits.mayBeWebField {
            proxyInsert(replacement)
            sendReturnNextTurn(after: replacement)
        } else {
            proxyInsert(replacement + trigger)
            predictionEngine.recordAutocorrect(original: original, corrected: replacement, triggerText: trigger)
        }
    }

    // MARK: - Suggestion Bar Tap

    func applySuggestion(_ suggestion: TextSuggestion) {
        flushPendingReturn()
        // Tapped before the swiped word was in: it belonged to the text before that word, and would now replace it.
        if flushPendingSwipe(), !suggestions.contains(suggestion) { return }
        voiceHandEditBegins(.insert)
        dismissCleanupUndo()
        feedback.playKeyTap()
        let swipedWord = lastSwipedWord
        lastSwipedWord = nil
        lastInternalMutationTime = CACurrentMediaTime()
        lastSpaceTapTime = 0
        shiftWasManuallyTapped = false

        let contextAfter = documentContextAfterInputProvider?()
        let contextBefore = resolveContextBefore(documentContextBeforeInputProvider?(), after: contextAfter).text

        switch suggestion.kind {
        case .chip(let action):
            keys.suggestionApplied(suggestion) // keys: a ":name" emoji pick
            predictionEngine.clearLastAutocorrect()
            predictionEngine.clearCommittedWords()
            applyChip(action, contextAfter: contextAfter)
            if case .switchKeyboard = action { return }

        case .revert:
            lastInsertionAppendedAutoSpace = false
            if let match = predictionEngine.matchingRevertRecord(forContextBeforeInput: contextBefore) {
                let deleteCount = match.includesTrigger
                    ? (match.record.correctedWord.count + match.record.triggerText.count)
                    : match.record.correctedWord.count
                for _ in 0..<deleteCount {
                    proxyDeleteBackward()
                }
                let restored = match.includesTrigger
                    ? (match.record.originalWord + match.record.triggerText)
                    : match.record.originalWord
                proxyInsert(restored)
                for literal in match.record.revertedLiterals where !isWaitingForFieldSettings {
                    predictionEngine.learnAndIgnoreWord(literal)
                }
                predictionEngine.consumeRevertRecord(match.record)
            } else {
                predictionEngine.clearLastAutocorrect()
            }
            predictionEngine.clearCommittedWords()

        case .literal:
            predictionEngine.clearLastAutocorrect()
            let currentWord = predictionEngine.currentWord(before: contextBefore)
            // voice: "at" dictated and "th" typed is no word to learn
            if !isWaitingForFieldSettings, !voice.typing.trail.reachesDictation(wordLength: currentWord.count) {
                predictionEngine.learnAndIgnoreWord(suggestion.text)
            }
            if !currentWord.isEmpty {
                predictionEngine.noteCommittedWord(typed: currentWord, inserted: currentWord, taps: nil, locked: true, trigger: " ")
                let needsSpace = !(contextAfter?.hasPrefix(" ") ?? false)
                if needsSpace {
                    proxyInsert(" ")
                    lastInsertionAppendedAutoSpace = true
                } else {
                    lastInsertionAppendedAutoSpace = false
                }
            } else {
                lastInsertionAppendedAutoSpace = false
            }

        case .autocorrect, .prediction:
            predictionEngine.clearLastAutocorrect()
            let word = predictionEngine.currentWord(before: contextBefore)
            var currentWord = voiceTypedPart(of: word) // voice: never the words being dictated
            // Another reading of the swipe takes the place of the whole swiped word: "Anne-Marie", not its "Marie".
            let swiped = swipedWord.flatMap { swiped -> String? in
                swipeAlternatives.contains(suggestion.text) && contextBefore.hasSuffix(swiped)
                    && !voice.typing.trail.reachesDictation(wordLength: swiped.count) ? swiped : nil
            }
            if let swiped {
                currentWord = swiped
                predictionEngine.noteSwipedWord(suggestion.text)
            } else if !currentWord.isEmpty, !isWaitingForFieldSettings, suggestion.text.lowercased() != currentWord.lowercased() {
                predictionEngine.notePersonalFix(typed: currentWord, picked: suggestion.text)
            }
            if !currentWord.isEmpty {
                for _ in 0..<currentWord.count {
                    proxyDeleteBackward()
                }
            }
            // A word picked from the bar is the user's explicit choice: never changed retroactively.
            predictionEngine.noteCommittedWord(
                typed: currentWord.isEmpty ? suggestion.text : currentWord,
                inserted: suggestion.text,
                taps: nil,
                locked: true,
                trigger: " "
            )
            let needsSpace = !(contextAfter?.hasPrefix(" ") ?? false)
            let leadingSpace = currentWord.isEmpty && !word.isEmpty ? " " : "" // voice: after a dictated word
            proxyInsert(leadingSpace + (needsSpace ? (suggestion.text + " ") : suggestion.text))
            lastInsertionAppendedAutoSpace = needsSpace
        }

        activeWordPrefix = ""
        if shiftState == .shifted {
            shiftState = .lowercase
        }
        updateAutoCapitalization()
        updateReturnKeyAppearance(hasText: true)
        onGridStateChanged?()
        refreshSuggestionsImmediate()
    }

    // MARK: - Swipe Typing (Slide to Type)

    /// The word most recently inserted by a swipe (as typed, no separators), cleared by any other input.
    private(set) var lastSwipedWord: String?
    /// The other readings of that swipe, as the bar shows them.
    private var swipeAlternatives: [String] = []

    /// Filled in on `SwipeDecoder.queue`, read on the main thread once the work is done.
    private final class SwipeResult { var words: [String] = [] }
    /// A finished swipe whose word is still being worked out.
    private struct PendingSwipe {
        let result: SwipeResult
        let work: DispatchWorkItem
        /// The field it was made in.
        let document: UUID?
        let perfToken: KeyboardSignpost.Token
    }
    private var pendingSwipe: PendingSwipe?
    /// The longest a key waits for the swipe before it. A word takes a few ms; one that takes longer than this is dropped, not
    /// put in behind the key.
    static let swipeWaitSeconds: TimeInterval = 0.5

    /// Decodes a finished swipe off the main thread and commits the best word. `keyPositions`: every centre of each
    /// letter key (the split keyboard draws two of them twice).
    func handleSwipe(path rawPath: [CGPoint], times rawTimes: [TimeInterval]? = nil, keyPositions: [Character: [CGPoint]],
                     keyWidth: CGFloat) {
        flushPendingReturn()
        flushPendingSwipe()
        if isWaitingForLanguages { loadLanguagesAfterAppearing() }
        voiceHandEditBegins(.insert) // the word is read against the text it goes in after
        let contextAfter = documentContextAfterInputProvider?()
        let resolved = resolveContextBefore(documentContextBeforeInputProvider?(), after: contextAfter)
        var (contextBefore, endsTypedWord) = textBeforeSwipe(resolved.text, hostMatch: resolved.match, contextAfter: contextAfter)
        // The word being typed goes in corrected ahead of the swiped one (`commitSwipe`): read the swipe after that word, not the typo.
        if endsTypedWord,
           let fix = predictionEngine.pendingAutocorrect(forContextBeforeInput: contextBefore, contextAfterInput: contextAfter,
                                                         enabled: isAutocorrectActive, isCapsLock: shiftState == .capsLock),
           contextBefore.hasSuffix(fix.original) {
            contextBefore = String(contextBefore.dropLast(fix.original.count)) + fix.replacement
        }
        // English alone: the English decoder, as before. Other languages: theirs (bilingual: both, the sentence's
        // language weighted up), over the layout's plain letters (an accented key counts for its base letter).
        let decoders = predictionEngine.swipeDecoders(contextBefore: contextBefore)
        guard !decoders.isEmpty else { return }
        // A split keyboard's swipe is read as the same swipe over a one-piece one.
        let swipe = SwipePlane.flatten(path: rawPath, times: rawTimes, positions: keyPositions)
        let path = swipe.path, times = swipe.times
        var centers = swipe.centers
        if !typingLayout.isEnglish {
            for (key, point) in swipe.centers {
                guard let base = FoldedText.baseLetter(of: String(key)).flatMap(\.first), centers[base] == nil else { continue }
                centers[base] = point
            }
        }
        let context = Self.swipeContext(before: contextBefore)
        let perfToken = KeyboardSignpost.begin(.swipeDecode)
        let keyCentersForDecode = centers
        let result = SwipeResult()
        let ownWords = predictionEngine.swipeWords
        let limit = predictionEngine.swipeCandidateLimit
        let work = DispatchWorkItem { [weak self] in
            // The person's own words count once, with the sentence's likelier language.
            let decoders = decoders.sorted { $0.weight > $1.weight }
            let extras = ownWords.extras(for: decoders.map(\.decoder))
            if decoders.count == 1 {
                result.words = decoders[0].decoder.decode(path: path, times: times, keyCenters: keyCentersForDecode, keyWidth: keyWidth,
                                                          prev2: context.prev2, prev1: context.prev1,
                                                          atSentenceStart: context.atSentenceStart, limit: limit, extra: extras[0]).map(\.word)
            } else {
                // Both vocabularies: each candidate's score plus its language's weight (ln), best first.
                // The network reads the swipe once, for both: scores with and without it can't be compared.
                let reading = decoders[0].decoder.read(path: path, times: times, keyCenters: keyCentersForDecode, keyWidth: keyWidth)
                var pool: [(word: String, score: Float)] = []
                for ((decoder, weight), extra) in zip(decoders, extras) {
                    for c in decoder.decode(path: path, times: times, keyCenters: keyCentersForDecode, keyWidth: keyWidth,
                                            prev2: context.prev2, prev1: context.prev1,
                                            atSentenceStart: context.atSentenceStart, limit: limit, reading: .given(reading), extra: extra) {
                        pool.append((c.word, c.score + Float(log(max(weight, 1e-3)))))
                    }
                }
                var seen = Set<String>()
                result.words = pool.sorted { $0.score > $1.score }.map(\.word).filter { seen.insert($0.lowercased()).inserted }
            }
            DispatchQueue.main.async {
                guard let self, self.pendingSwipe?.result === result else { return } // a key was faster, or the field is gone
                self.flushPendingSwipe()
            }
        }
        pendingSwipe = PendingSwipe(result: result, work: work, document: voice.documentIdentifier?(), perfToken: perfToken)
        SwipeDecoder.queue.async(execute: work)
    }

    /// Puts in the word of a swipe still being worked out, ahead of whatever comes next: every key, suggestion and cursor move,
    /// and anything that leaves the text (`flushPendingEdits`), calls this before it reads the text. It waits for the decoder,
    /// which never waits for the main thread. Drops the word when the field is no longer the one it was swiped in.
    /// Returns whether a word went in.
    @discardableResult
    func flushPendingSwipe() -> Bool {
        guard let pending = pendingSwipe else { return false }
        pendingSwipe = nil
        let isDone = pending.work.wait(timeout: .now() + Self.swipeWaitSeconds) == .success
        if !isDone { AppGroupConfig.appendLog("Keyboard", "[Swipe] word dropped: not ready after \(Self.swipeWaitSeconds) s") }
        defer { KeyboardSignpost.end(.swipeDecode, pending.perfToken) }
        let document = voice.documentIdentifier?()
        let otherField = pending.document != nil && document != nil && pending.document != document
        guard isDone, !otherField, !pending.result.words.isEmpty else { return false }
        commitSwipe(words: predictionEngine.distinctSwipedWords(pending.result.words))
        return true
    }

    /// The field the swipe was made in is gone.
    private func dropPendingSwipe() {
        guard let pending = pendingSwipe else { return }
        pendingSwipe = nil
        KeyboardSignpost.end(.swipeDecode, pending.perfToken)
    }

    /// Everything the keyboard still owes the host. A key handles one before it starts the other, so they are never both waiting.
    func flushPendingEdits() {
        flushPendingReturn()
        flushPendingSwipe()
    }

    /// Inserts the best swiped word (leading space when needed, no trailing space so the next swipe adds
    /// one), applies shift/caps, and shows the next two alternatives in the suggestion bar. A word being typed is committed
    /// first, as a space would.
    func commitSwipe(words: [String]) {
        flushPendingReturn()
        guard !words.isEmpty else { return }
        voiceHandEditBegins(.insert)
        dismissCleanupUndo()
        let tappedShift = lastShiftTapTime > 0 && shiftTapMutationMark == lastInternalMutationTime // since the last edit
        lastInternalMutationTime = CACurrentMediaTime()
        lastSpaceTapTime = 0
        let contextAfter = documentContextAfterInputProvider?()
        let (contextBefore, hostMatch) = resolveContextBefore(documentContextBeforeInputProvider?(), after: contextAfter)
        var (before, endsTypedWord) = textBeforeSwipe(contextBefore, hostMatch: hostMatch, contextAfter: contextAfter)
        let startsNewWord = swipeNeedsSpace(after: before)
        var space = startsNewWord ? " " : ""
        if endsTypedWord {
            if commitTypedWord(contextBefore: contextBefore, hostMatch: hostMatch, contextAfter: contextAfter).insertedTrigger {
                space = "" // it came with the correction
            }
            before = readContextBefore()
        }
        // The space can start a sentence ("hello." + "there"), or a word where each has a capital. A shift the person tapped stays.
        if startsNewWord, !tappedShift { updateAutoCapitalization(contextBefore: before + space) }
        let caseApplied = words.map { applySwipeCase($0) }
        let word = caseApplied[0]
        proxyInsert(space + word)
        predictionEngine.noteSwipedWord(word)
        // Backspace now takes back the swiped word, not a correction before it.
        predictionEngine.clearLastAutocorrect()
        predictionEngine.clearCommittedWords()
        KeyboardEventChannel.post(.swipeTyped) // onboarding: lesson event
        lastSwipedWord = word
        lastInsertionAppendedAutoSpace = false
        shiftWasManuallyTapped = false
        activeWordPrefix = ""
        if shiftState == .shifted { shiftState = .lowercase }
        updateAutoCapitalization(contextBefore: readContextBefore())
        updateReturnKeyAppearance(hasText: true)
        onGridStateChanged?()
        suggestionDebounceTask?.cancel()
        suggestionRequestGeneration &+= 1
        let alternatives = caseApplied.dropFirst().prefix(2).map { TextSuggestion(text: $0, kind: .prediction) }
        swipeAlternatives = alternatives.map(\.text)
        if suggestions != alternatives { suggestions = Array(alternatives) }
    }

    /// Whether a swiped word after `context` needs a space before it.
    private func swipeNeedsSpace(after context: String) -> Bool {
        func opens(_ ch: Character) -> Bool { ch.isWhitespace || "([{“‘".contains(ch) }
        guard let last = context.last, !opens(last), last != "/" else { return false }
        // A straight quote opens only where a word can start.
        if last == "\"" || last == "'", context.dropLast().last.map(opens) ?? true { return false }
        // French "l'" stays against the next word.
        let typed = String(context.reversed().prefix { $0.isLetter || $0 == "'" || $0 == "’" }.reversed())
        return !predictionEngine.isElisionBoundary(typed)
    }

    /// The text a swipe goes in after, with the tapped letters the app doesn't show yet, and whether the swipe ends a word being
    /// typed. Only a word whose every letter was tapped: one read back from the host may be the last swipe's, which is never corrected.
    private func textBeforeSwipe(_ context: String, hostMatch: HostTextShadow.Match, contextAfter: String?) -> (text: String, endsTypedWord: Bool) {
        guard !activeWordPrefix.isEmpty, activeWordTaps.count == activeWordPrefix.count,
              !predictionEngine.isCursorMidWord(after: contextAfter) else { return (context, false) }
        var text = context
        let shown = predictionEngine.currentWord(before: context)
        if hostMatch != .diverged, activeWordPrefix.hasPrefix(shown) { text = String(context.dropLast(shown.count)) + activeWordPrefix }
        return (text, swipeNeedsSpace(after: text))
    }

    private func applySwipeCase(_ word: String) -> String {
        switch shiftState {
        case .capsLock: return word.uppercased()
        case .shifted: return word.prefix(1).uppercased() + word.dropFirst()
        case .lowercase: return word
        }
    }

    /// Previous two words and sentence-start flag for the swipe decoder's language-model prior.
    static func swipeContext(before context: String) -> (prev2: String?, prev1: String?, atSentenceStart: Bool) {
        var words: [String] = []
        var current = ""
        for ch in context.suffix(80) {
            if ch.isLetter || ch == "'" || ch == "’" {
                current.append(ch)
            } else {
                if !current.isEmpty { words.append(current); current = "" }
                if ".!?\n".contains(ch) { words.removeAll() }
            }
        }
        if !current.isEmpty { words.append(current) }
        let prev1 = words.last
        let prev2 = words.count >= 2 ? words[words.count - 2] : nil
        return (prev2, prev1, prev1 == nil)
    }

    // MARK: - Backspace & Accelerated Hold-to-Delete

    func beginDeletePress() {
        flushPendingEdits()
        let dictatedWords = voiceWordsAreMarked ? voice.live?.marked : nil
        let tookDictated = voiceHandEditBegins(.delete) // voice: the last character of the words being dictated
        dismissCleanupUndo()
        feedback.playModifierTap()
        lastInternalMutationTime = CACurrentMediaTime()
        lastSpaceTapTime = 0
        deleteDidRepeat = false
        deleteRevertedAutocorrect = false

        if !tookDictated, tryRevertLastAutocorrect() {
            deleteRevertedAutocorrect = true
            return
        }

        // Delete Slide-to-Type by Word: one backspace right after a swipe removes the whole swiped word.
        if !tookDictated, let swiped = lastSwipedWord {
            lastSwipedWord = nil
            if readContextBefore().hasSuffix(swiped) {
                for _ in 0..<swiped.count { proxyDeleteBackward() }
                deleteRevertedAutocorrect = true
                activeWordPrefix = ""
                updateAutoCapitalization(contextBefore: readContextBefore())
                onGridStateChanged?()
                refreshSuggestionsImmediate()
                return
            }
        }

        let deleted = tookDictated ? dictatedWords?.last : readContextBefore().last
        keysDeletedOnPress = AppGroupConfig.deleteSwipeEnabled ? deleted.map(String.init) : nil // keys
        deleteSingleCharacter(isRepeat: false, alreadyDeleted: tookDictated)

        deleteRepeatTask?.cancel()
        deleteRepeatTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 360_000_000)
            guard !Task.isCancelled else { return }

            var repeatCount = 0
            while !Task.isCancelled {
                guard let self else { return }
                // Nothing left before the cursor: stay silent (no haptic ticks) until the key is released.
                if (self.documentContextBeforeInputProvider?() ?? "").isEmpty {
                    try? await Task.sleep(nanoseconds: 75_000_000)
                    continue
                }
                self.deleteDidRepeat = true
                self.suggestionDebounceTask?.cancel()
                if repeatCount < 10 {
                    self.feedback.playSelectionTick()
                    self.deleteSingleCharacter(isRepeat: true)
                    repeatCount += 1
                    try? await Task.sleep(nanoseconds: 75_000_000)
                } else {
                    self.feedback.playSelectionTick()
                    self.deleteWordBackward()
                    try? await Task.sleep(nanoseconds: 135_000_000)
                }
            }
        }
    }

    func endDeletePress() {
        deleteRepeatTask?.cancel()
        deleteRepeatTask = nil

        if deleteRevertedAutocorrect {
            deleteRevertedAutocorrect = false
            return
        }

        let contextBefore: String? = readContextBefore()
        activeWordPrefix = predictionEngine.currentWord(before: contextBefore)
        if deleteDidRepeat {
            deleteDidRepeat = false
            updateAutoCapitalization(contextBefore: contextBefore)
            updateReturnKeyAppearance(hasText: hasTextProvider?() ?? !(contextBefore?.isEmpty ?? true))
            onGridStateChanged?()
        } else {
            onGridStateChanged?()
        }
        refreshSuggestionsImmediate(contextBefore: contextBefore)
    }

    private func deleteSingleCharacter(isRepeat: Bool, alreadyDeleted: Bool = false) {
        lastInternalMutationTime = CACurrentMediaTime()
        lastInsertionAppendedAutoSpace = false
        shiftWasManuallyTapped = false
        predictionEngine.clearLastAutocorrect()
        if !alreadyDeleted { proxyDeleteBackward() }
        if !activeWordPrefix.isEmpty {
            activeWordPrefix.removeLast()
        }

        // During hold-to-delete repeats, defer auto-cap/return/prediction XPC refreshes until lift
        // so Backspace repeats stay silky-smooth at 60/120fps without main-thread stalls.
        guard !isRepeat else { return }

        let contextBefore: String? = readContextBefore()
        activeWordPrefix = predictionEngine.currentWord(before: contextBefore)
        updateAutoCapitalization(contextBefore: contextBefore)
        updateReturnKeyAppearance(hasText: hasTextProvider?() ?? !(contextBefore?.isEmpty ?? true))
        onGridStateChanged?()
    }

    private func deleteWordBackward() {
        lastInternalMutationTime = CACurrentMediaTime()
        lastInsertionAppendedAutoSpace = false
        shiftWasManuallyTapped = false
        predictionEngine.clearLastAutocorrect()
        let context = documentContextBeforeInputProvider?() ?? ""
        guard !context.isEmpty else {
            proxyDeleteBackward()
            return
        }

        var count = 0
        var seenNonWhitespace = false
        for ch in context.reversed() {
            if ch.isWhitespace {
                if seenNonWhitespace { break }
                count += 1
            } else {
                seenNonWhitespace = true
                count += 1
            }
            if count >= 28 { break }
        }

        let toDelete = max(1, count)
        for _ in 0..<toDelete {
            proxyDeleteBackward()
        }
    }

    private func tryRevertLastAutocorrect() -> Bool {
        guard let record = predictionEngine.lastAutocorrect else { return false }
        let context = readContextBefore()
        let expectedSuffix = record.correctedWord + record.triggerText
        guard context.hasSuffix(expectedSuffix) else {
            predictionEngine.clearLastAutocorrect()
            return false
        }

        for _ in 0..<expectedSuffix.count {
            proxyDeleteBackward()
        }
        proxyInsert(record.originalWord)
        // A retroactive fix restores several words ("the cat " -> "tye cat"); the cursor ends on the last one.
        activeWordPrefix = predictionEngine.currentWord(before: record.originalWord)
        for literal in record.revertedLiterals {
            predictionEngine.ignoreLiteralWord(literal)
        }
        predictionEngine.consumeRevertRecord(record)
        predictionEngine.clearCommittedWords()
        lastInsertionAppendedAutoSpace = false
        shiftWasManuallyTapped = false
        updateAutoCapitalization()
        updateReturnKeyAppearance(hasText: true)
        onGridStateChanged?()
        refreshSuggestionsImmediate()
        return true
    }

    // MARK: - Spacebar Trackpad

    func beginTrackpadMode() {
        guard !isTrackpadActive else { return }
        flushPendingSwipe()
        voiceHandEditBegins(.move)
        dismissCleanupUndo()
        isTrackpadActive = true
        lastInsertionAppendedAutoSpace = false
        predictionEngine.clearLastAutocorrect()
        // What vertical steps are computed from (the shadow covers a host still behind the last keystroke).
        trackpadMap = TrackpadTextMap(before: readContextBefore(), after: documentContextAfterInputProvider?() ?? "")
        feedback.playLongPressActivate()
    }

    /// The text around the cursor during a trackpad drag (see `TrackpadTextMap`); nil outside trackpad mode.
    private(set) var trackpadMap: TrackpadTextMap?
    /// Estimated characters per visual line in the host (set by the controller from the keyboard's width and the
    /// body font); nil: vertical steps move by hard lines only.
    var trackpadWrapColumns: Int?

    func moveCursor(by offset: Int) {
        guard offset != 0 else { return }
        flushPendingSwipe()
        if var selection = textSelection, selection.phase == .selecting {
            // Extend the selection, but only as far as the text the host showed us (we must know what's selected).
            let target = min(max(selection.offset + offset, -selection.before.count), selection.after.count)
            let delta = target - selection.offset
            guard delta != 0 else { return }
            selection.offset = target
            selection.goalColumn = nil
            textSelection = selection
            lastInternalMutationTime = CACurrentMediaTime()
            trackpadMap?.didMoveHorizontally(by: delta)
            proxyAdjustPosition(delta)
            feedback.playSelectionTick()
            return
        }
        if isTrackpadActive { KeyboardEventChannel.noteTrackpadStep(vertical: false) } // onboarding: lesson event
        trackpadMap?.didMoveHorizontally(by: offset)
        trackpadContinuation?.cancel()
        proxyAdjustPosition(offset)
        feedback.playSelectionTick()
    }

    /// A vertical trackpad step of `lines` lines (negative: up), computed from the known text (`TrackpadTextMap`) and
    /// sent as a UTF-16 offset. It moves within the text the keyboard knows; past its edge it waits for the host to
    /// show more (the one exception: a single step over the line break that ends a paragraph, see
    /// `TrackpadTextMap.continuePendingStep`). In two-thumb selection it extends the selection, within the text the
    /// host showed when the selection began.
    func moveCursorVertically(byLines lines: Int) {
        guard lines != 0, isTrackpadActive else { return }
        KeyboardEventChannel.noteTrackpadStep(vertical: true) // onboarding: lesson event
        if var selection = textSelection, selection.phase == .selecting {
            let target = selection.verticalOffset(lines: lines, wrapColumns: trackpadWrapColumns)
            let delta = target - selection.offset
            let hostOffset = selection.hostOffset(from: selection.offset, to: target)
            selection.offset = target
            if selection != textSelection { textSelection = selection } // the goal column sticks even if no move
            guard delta != 0 else { return }
            lastInternalMutationTime = CACurrentMediaTime()
            trackpadMap?.didMoveVertically(byCharacters: delta)
            proxyAdjustPosition(hostOffset)
            feedback.playSelectionTick()
            return
        }
        guard var map = trackpadMap else { return }
        if map.pendingLines != 0, (map.pendingLines > 0) == (lines > 0) {
            // The last step is still waiting at the edge of the known text: this one goes on from where it ends.
            map.queuePendingLines(lines)
            trackpadMap = map
            continueTrackpadStep(attempt: 0)
            return
        }
        map.reconcile(hostBefore: documentContextBeforeInputProvider?(), hostAfter: documentContextAfterInputProvider?(),
                      hostSettled: CACurrentMediaTime() - lastAdjustTime >= Self.hostSettleSeconds)
        let delta = map.moveVertically(lines: lines, wrapColumns: trackpadWrapColumns)
        trackpadMap = map
        scheduleTrackpadContinuation()
        guard delta != 0 else { return }
        proxyAdjustPosition(delta)
        feedback.playSelectionTick()
    }

    /// A vertical step stopped at the edge of the text the host showed (it shows about the paragraphs around the
    /// cursor). With the cursor now at that edge the host soon shows the next paragraph: check a few times, then
    /// finish the step there, so one step still moves one line. At the start / end of the document nothing more
    /// comes and the cursor stays at the edge.
    private var trackpadContinuation: DispatchWorkItem?
    static let trackpadContinuationDelay: TimeInterval = 0.04
    static let trackpadContinuationAttempts = 8

    private func scheduleTrackpadContinuation(attempt: Int = 0) {
        trackpadContinuation?.cancel()
        trackpadContinuation = nil
        guard attempt < Self.trackpadContinuationAttempts, trackpadMap?.hasPendingStep == true else {
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.continueTrackpadStep(attempt: attempt) }
        trackpadContinuation = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.trackpadContinuationDelay, execute: work)
    }

    private func continueTrackpadStep(attempt: Int) {
        guard isTrackpadActive, textSelection == nil, var map = trackpadMap, map.hasPendingStep else { return }
        let next = map.continuePendingStep(hostBefore: documentContextBeforeInputProvider?(),
                                           hostAfter: documentContextAfterInputProvider?(),
                                           hostSettled: CACurrentMediaTime() - lastAdjustTime >= Self.hostSettleSeconds,
                                           wrapColumns: trackpadWrapColumns)
        trackpadMap = map
        switch next {
        case .move(let offset):
            if offset != 0 { proxyAdjustPosition(offset) }
            scheduleTrackpadContinuation() // more lines to go, if any
        case .probe:
            proxyAdjustPosition(1)
            scheduleTrackpadContinuation()
        case .wait:
            scheduleTrackpadContinuation(attempt: attempt + 1)
        case .done:
            break
        }
    }

    // MARK: Two-thumb text selection (after Hex)

    /// A keyboard can't select text in the host (it can only move the cursor), so the selection is kept here and
    /// shown in the suggestion bar: hold space (trackpad), touch the keyboard with the other thumb, then slide.
    @Published private(set) var textSelection: TextSelection?

    /// The second thumb touched down while the space-bar trackpad is active: the cursor becomes the anchor.
    func beginTextSelection() {
        guard isTrackpadActive, textSelection == nil else { return }
        // The trackpad's own record of the text follows every move it sent, so it is right even while the host's
        // context still lags behind the last adjust; the host's is the fallback.
        if let known = trackpadMap?.contextAroundCursor {
            textSelection = TextSelection(before: known.before, after: known.after)
        } else {
            textSelection = TextSelection(before: documentContextBeforeInputProvider?() ?? "",
                                          after: documentContextAfterInputProvider?() ?? "")
        }
        feedback.playLongPressActivate()
    }

    /// The actions the strip offers once both thumbs lift. Copy / Cut need Full Access (the pasteboard);
    /// Dictate needs it too (the microphone). Nothing that copies is offered in password / code fields.
    var textSelectionActions: [TextSelection.Action] {
        var actions: [TextSelection.Action] = [.delete]
        if hasFullAccess && !isPrivacyMode { actions += [.cut, .copy, .dictate] }
        if hasFullAccess && !isPrivacyMode && AppGroupConfig.voiceEditEnabled { actions.append(.edit) } // voice
        return actions + [.cancel]
    }

    /// Writes the general pasteboard (set by the controller; needs Full Access).
    var copyToPasteboardHandler: ((String) -> Void)?

    func performTextSelectionAction(_ action: TextSelection.Action) {
        guard let selection = textSelection, selection.phase == .actions else { return }
        textSelection = nil
        feedback.playKeyTap()
        let text = selection.selectedText
        switch action {
        case .cancel:
            return
        case .copy:
            copyToPasteboardHandler?(text)
            barNoteOwnCopy(text)
            return
        case .cut:
            copyToPasteboardHandler?(text)
            barNoteOwnCopy(text)
            deleteSelection(selection)
        case .delete:
            deleteSelection(selection)
        case .dictate:
            deleteSelection(selection)
            startDictation()
        case .edit:
            voiceStartEdit(selection) // voice: what is said next is an instruction for the selection
        }
    }

    private func deleteSelection(_ selection: TextSelection) {
        let count = abs(selection.offset)
        guard count > 0 else { return }
        lastInternalMutationTime = CACurrentMediaTime()
        // Selected leftwards: the cursor is at the selection's start, so step to its end first.
        if selection.offset < 0 { proxyAdjustPosition(count) }
        for _ in 0..<count { proxyDeleteBackward() }
        predictionEngine.clearCommittedWords()
        let contextBefore = documentContextBeforeInputProvider?()
        activeWordPrefix = predictionEngine.currentWord(before: contextBefore)
        updateAutoCapitalization(contextBefore: contextBefore)
        updateReturnKeyAppearance(hasText: hasTextProvider?() ?? true)
        onGridStateChanged?()
        refreshSuggestionsImmediate(contextBefore: contextBefore)
    }

    // MARK: Dictation trays, Translate What I Say, bar notices (after Hex)

    /// The style or language row shown in place of the waveform while recording.
    @Published private(set) var dictationTray: DictationTray = .none
    /// The cleanup choice for dictation (same setting as the app's Dictation Cleanup).
    @Published private(set) var styleChoice: DictationStyleChoice = .current
    /// The language dictation is translated into (nil: as spoken), and the languages the app has installed.
    @Published private(set) var translateTarget: String? = AppGroupConfig.dictationTranslateTarget
    @Published private(set) var translateLanguages: [String] = AppGroupConfig.dictationTranslateLanguages
    /// "Cleaning up…" / "Translating…" while the finished dictation is post-processed.
    @Published private(set) var postProcessLabel = "Cleaning up…"
    /// "Undo Cleanup" or "Undo Translation" for the chip after a processed dictation.
    @Published private(set) var cleanupUndoTitle = "Undo Cleanup"
    /// A one-line message in the bar (a translation that couldn't run, a word added to the dictionary).
    @Published private(set) var barNotice: BarNotice?

    /// Re-reads the tray settings (the app may have changed them while the keyboard was away).
    func reloadDictationTraySettings() {
        let style = DictationStyleChoice.current
        if styleChoice != style { styleChoice = style }
        let target = AppGroupConfig.dictationTranslateTarget
        if translateTarget != target { translateTarget = target }
        let languages = AppGroupConfig.dictationTranslateLanguages
        if translateLanguages != languages { translateLanguages = languages }
    }

    func toggleDictationTray(_ tray: DictationTray) {
        guard state == .recording else { return }
        feedback.playModifierTap()
        trayPage = 0
        dictationTray = dictationTray == tray ? .none : tray
    }

    struct TrayItem: Equatable {
        let title: String
        let isSelected: Bool
    }

    /// The open tray's page (four choices per page; › pages through them).
    @Published private(set) var trayPage = 0

    /// Every choice in the open tray: the cleanup styles, or "As Spoken" and the installed languages.
    var trayItems: [TrayItem] {
        switch dictationTray {
        case .none:
            return []
        case .style:
            return DictationStyleChoice.all.map { TrayItem(title: $0.title, isSelected: $0 == styleChoice) }
        case .language:
            return [TrayItem(title: "As Spoken", isSelected: translateTarget == nil)]
                + translateLanguages.map { TrayItem(title: DictationTranslation.displayName($0), isSelected: $0 == translateTarget) }
        }
    }

    var trayPageCount: Int {
        max(1, (trayItems.count + KeyboardView.trayItemsPerPage - 1) / KeyboardView.trayItemsPerPage)
    }

    var trayPageItems: [TrayItem] {
        let items = trayItems
        let start = min(trayPage * KeyboardView.trayItemsPerPage, items.count)
        return Array(items[start..<min(items.count, start + KeyboardView.trayItemsPerPage)])
    }

    func nextTrayPage() {
        guard trayPageCount > 1 else { return }
        feedback.playModifierTap()
        trayPage = (trayPage + 1) % trayPageCount
    }

    func closeDictationTray() {
        guard dictationTray != .none else { return }
        feedback.playModifierTap()
        dictationTray = .none
    }

    /// A tap on the `index`-th choice of the current tray page.
    func selectTrayItem(atPageIndex index: Int) {
        let absolute = trayPage * KeyboardView.trayItemsPerPage + index
        switch dictationTray {
        case .none:
            return
        case .style:
            let all = DictationStyleChoice.all
            guard all.indices.contains(absolute) else { return }
            selectDictationStyle(all[absolute])
        case .language:
            if absolute == 0 { selectTranslateTarget(nil); return }
            guard translateLanguages.indices.contains(absolute - 1) else { return }
            selectTranslateTarget(translateLanguages[absolute - 1])
        }
    }

    /// Picks the cleanup for this dictation and the next ones: in this app when the person's automation says which one it is
    /// (Shared/AppStyles.swift), else everywhere, as in the app. Takes effect when it finishes.
    func selectDictationStyle(_ choice: DictationStyleChoice) {
        feedback.playKeyTap()
        let apps = AppStyleStore()
        if let app = apps.currentApp() {
            if isIncognito {
                styleForThisDictation = choice // nothing is kept
            } else {
                apps.setStyle(choice.stored, for: app)
                showStyleNotice("\(choice.title) in \(app)")
            }
        } else {
            choice.apply()
        }
        styleChoice = choice
        dictationTray = .none
        rebuildPostProcessorForRecording()
    }

    private func showStyleNotice(_ text: String) {
        styleNotice = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.styleNoticeTime))
            if self?.styleNotice == text { self?.styleNotice = nil }
        }
    }

    /// Picks the language this dictation (and the next ones) is translated into; nil inserts it as spoken.
    func selectTranslateTarget(_ code: String?) {
        feedback.playKeyTap()
        AppGroupConfig.dictationTranslateTarget = code
        translateTarget = code
        dictationTray = .none
        rebuildPostProcessorForRecording()
    }

    private func rebuildPostProcessorForRecording() {
        guard state == .recording else { return }
        activePostProcessor = makePostProcessor()
        activePostProcessor?.prepare()
    }

    /// `postProcessorProvider`'s, told what it may send and where to say that it does.
    private func makePostProcessor() -> DictationPostProcessor? {
        let processor: DictationPostProcessor?
        if let styleForThisDictation {
            processor = DictationPostProcessing.fromSettings(style: styleForThisDictation)
        } else {
            processor = postProcessorProvider()
        }
        if let cleaner = DictationPostProcessing.ownKeyCleaner(of: processor) {
            cleaner.staysOnPhone = dictationIsPrivate || keepsNothing
            cleaner.mayLeavePhone = { [weak self] in self.map { !$0.dictationIsPrivate && !$0.keepsNothing } ?? false }
            cleaner.onRequest = { [weak self] in self?.showCleanupRequest(to: $0) }
            // A line break may send the message there.
            cleaner.addsNoLineBreaks = { [weak self] in self.map { $0.fieldTraits.returnKeyType != .default } ?? true }
            providerCleaners.add(cleaner)
        }
        return processor
    }

    private func noteDictationPrivacy() {
        guard keepsNothing else { return }
        if state != .idle, !dictationIsPrivate { keepDictationOnPhone() } else { keepCleanersOnPhone() }
    }

    /// From here on nothing of this dictation goes to the person's provider: not by the cleaner made for it already, nor when
    /// it is held and pasted later.
    func keepDictationOnPhone() {
        dictationIsPrivate = true
        keepCleanersOnPhone()
        if let id = heldRecovery.checkpointID { InProgressRecording.keepOnPhone(id: id) }
    }

    /// The cleaners made so far, also those of pieces still being finished.
    private func keepCleanersOnPhone() {
        for cleaner in providerCleaners.allObjects { cleaner.staysOnPhone = true }
    }

    /// ✕, or the keyboard goes: the requests that are out end, and no cleanup under way sends another. The words said before
    /// typing still get their final text after ✕, from this iPhone.
    func stopAskingProvider() {
        keepCleanersOnPhone()
        OwnKeyConnection.cancelAll()
    }

    /// "Cleaning up with Groq…" while a request is out. "Translating…" and "Editing…" stay.
    private func showCleanupRequest(to provider: CleanupProvider?) {
        guard state == .cleaningUp, postProcessLabel.hasPrefix("Cleaning up") else { return }
        postProcessLabel = provider.map { "Cleaning up with \($0.title)…" } ?? "Cleaning up…"
    }

    /// A held dictation is pasted, with what is known about it instead of the last dictation's.
    func pastesHeldDictation(staysOnPhone: Bool) {
        dictationIsPrivate = staysOnPhone
        styleForThisDictation = nil
        activePostProcessor = nil
    }

    func showBarNotice(_ notice: BarNotice) {
        barNotice = notice
    }

    func dismissBarNotice() {
        if barNotice != nil { barNotice = nil }
    }

    /// Tap on the notice: runs its action (e.g. undo adding a word), then hides it.
    func performBarNoticeAction() {
        guard let notice = barNotice else { return }
        barNotice = nil
        switch notice.action {
        case .none:
            break
        case .undoAddWord(let word):
            feedback.playKeyTap()
            predictionEngine.forgetWord(word)
            refreshSuggestionsImmediate()
        case .undoReplacement:
            undoBarReplacement()
        case .undoVoiceEdit:
            voiceUndo()
        case .restoreCancelledDictation:
            restoreCancelledDictation()
        }
    }

    /// Touch and hold a suggestion: add that word to the dictionary (Hex's "Add to vocabulary").
    func addSuggestionToDictionary(_ suggestion: TextSuggestion) {
        guard !isPrivacyMode, !suggestion.isChip else { return }
        let word = suggestion.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !predictionEngine.isLearnedWord(word) else {
            showBarNotice(BarNotice(message: "“\(word)” is already in your dictionary"))
            return
        }
        guard predictionEngine.learnWordNow(word) else { return }
        feedback.playLongPressActivate()
        showBarNotice(BarNotice(message: "Added “\(word)” to your dictionary", actionTitle: "Undo",
                                action: .undoAddWord(word)))
        refreshSuggestionsImmediate()
    }

    /// Typing, a suggestion, dictation or an edit in the host ends a selection that is waiting for an action.
    func clearTextSelection() {
        if textSelection != nil { textSelection = nil }
    }

    func endTrackpadMode() {
        guard isTrackpadActive else { return }
        if var selection = textSelection {
            if selection.offset == 0 {
                textSelection = nil
            } else {
                selection.phase = .actions
                textSelection = selection
            }
        }
        isTrackpadActive = false
        KeyboardEventChannel.endTrackpadGesture() // onboarding: lesson event
        trackpadMap = nil
        trackpadContinuation?.cancel()
        trackpadContinuation = nil
        shiftWasManuallyTapped = false
        predictionEngine.clearCommittedWords()
        let contextBefore = documentContextBeforeInputProvider?()
        activeWordPrefix = predictionEngine.currentWord(before: contextBefore)
        updateAutoCapitalization(contextBefore: contextBefore)
        onGridStateChanged?()
        refreshSuggestionsImmediate(contextBefore: contextBefore)
    }

    // MARK: - Context Helpers (Debounced Predictions & Auto-Capitalization)

    /// A field for words with spaces between them: not a password, a code, an address or a number.
    var fieldTakesWords: Bool {
        if fieldTraits.isSecureTextEntry || isPrivacyMode { return false }
        switch fieldTraits.keyboardType {
        case .URL, .emailAddress, .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad: return false
        default: return true
        }
    }

    private var isAutocorrectActive: Bool {
        guard autocorrectEnabled, !isWaitingForFieldSettings else { return false }
        return fieldTraits.autocorrectionType != .no && fieldTakesWords
    }

    /// Predictions / completions stay visible in fields that only turn autocorrection off (browser address bars,
    /// search fields), like Apple's keyboard; they are hidden only for secure and numeric-pad fields.
    private var areSuggestionsVisible: Bool {
        if fieldTraits.isSecureTextEntry || isPrivacyMode { return false }
        switch fieldTraits.keyboardType {
        case .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad:
            return false
        default:
            return true
        }
    }

    // MARK: - Smart chips (calculator, units, My Info, email domains, clipboard, emoji, 🔑)

    /// What the clipboard holds (detected without reading it); set by the controller.
    private(set) var clipboardOffer: ClipboardOffer?
    /// Reads `UIPasteboard.general.string`; called only when a Paste chip is tapped.
    var readClipboardHandler: (() -> String?)?
    private(set) var myInfo: MyInfo = AppGroupConfig.myInfo
    private var emojiSuggester: EmojiSuggester?

    func setClipboardOffer(_ offer: ClipboardOffer?) {
        guard offer != clipboardOffer else { return }
        clipboardOffer = offer
        refreshSuggestionsImmediate()
    }

    /// The first input after a copy: its Paste chip isn't offered again in ordinary fields, now or by a later
    /// keyboard (a code / link field still offers it, like Apple's AutoFill codes). The ••• menu's Clipboard has it.
    func spendClipboardOffer() {
        guard var offer = clipboardOffer, offer.detectedAt != .distantPast else { return }
        AppGroupConfig.lastSeenPasteboardChange = offer.changeCount
        offer.detectedAt = .distantPast
        clipboardOffer = offer
    }

    func reloadSmartChipSettings() {
        myInfo = AppGroupConfig.myInfo
    }

    private func emojiLookup() -> ((String) -> String?)? {
        guard AppGroupConfig.emojiSuggestionsEnabled else { return nil }
        if emojiSuggester == nil, let catalog = EmojiCatalog.loadedCatalog {
            emojiSuggester = EmojiSuggester(catalog: catalog, meaning: EmojiMeaning.shared) // emoji by meaning
        }
        let suggester = emojiSuggester ?? EmojiSuggester(catalog: nil)
        return { suggester.emoji(for: $0, byMeaning: false) }
    }

    /// Emoji by meaning for the word being typed (`SmartChips.Input.emojiMeaningLookup`; EmojiMeaning.swift).
    private func emojiMeaningLookup() -> ((String) -> String?)? {
        guard AppGroupConfig.emojiSuggestionsEnabled, AppGroupConfig.emojiMeaningEnabled,
              let suggester = emojiSuggester else { return nil }
        // The meaning table is English words: offer it only while English is typed (alone or bilingual with it).
        guard typingLanguage == .english || predictionEngine.partnerLanguage == .english else { return nil }
        return { suggester.meaningEmoji(for: $0) }
    }

    /// Adds the context chips to the word predictions (see `SmartChips.decorate`). In password / card fields
    /// only a Paste Code chip (verification-code fields) is ever added.
    func withSmartChips(_ predictions: [TextSuggestion], contextBefore: String?) -> [TextSuggestion] {
        if let shortcode = keys.shortcodeChips(contextBefore: contextBefore) { return shortcode } // keys: ":pizza"
        let input = SmartChips.Input(
            contextBefore: contextBefore ?? "",
            role: fieldRole,
            keyboardIsEmail: fieldTraits.keyboardType == .emailAddress,
            myInfo: myInfo,
            clipboard: AppGroupConfig.clipboardChipEnabled ? clipboardOffer : nil,
            now: Date(),
            calculatorEnabled: AppGroupConfig.calculatorChipEnabled,
            emojiEnabled: AppGroupConfig.emojiSuggestionsEnabled,
            autoFillChipEnabled: AppGroupConfig.showPasswordsChip,
            emojiLookup: fieldRole == .standard ? emojiLookup() : nil,
            emojiMeaningLookup: fieldRole == .standard ? emojiMeaningLookup() : nil
        )
        if fieldRole.isSensitive {
            return SmartChips.pasteChip(input).map { [$0] } ?? []
        }
        let decorated = SmartChips.decorate(predictions, input)
        let withLastDictation = wordsBarRefreshed(contextBefore: contextBefore).map { [$0] + decorated } ?? decorated // words
        return barDecorate(withLastDictation, contextBefore: contextBefore ?? "") // bar
    }

    /// The Paste Code chip shown beside the full-width 🔑 chip in verification-code fields.
    var autoFillCompanionChip: TextSuggestion? {
        guard showsAutoFillChip else { return nil }
        return suggestions.first(where: { if case .chip(.paste) = $0.kind { return true } else { return false } })
    }

    private func applyChip(_ action: ChipAction, contextAfter: String?) {
        switch action {
        case .switchKeyboard:
            useAutoFillKeyboard()
            return
        case .proofread:
            runProofreadFix()
            return
        case .insert(let text, let replacing, let trailingSpace):
            for _ in 0..<replacing { proxyDeleteBackward() }
            let needsSpace = trailingSpace && !(contextAfter?.hasPrefix(" ") ?? false)
            proxyInsert(needsSpace ? text + " " : text)
            lastInsertionAppendedAutoSpace = needsSpace
        case .paste(let kind):
            guard let raw = readClipboardHandler?(), !raw.isEmpty else {
                // iOS refused (Don't Allow at its prompt, or set so in Settings): say where to change it.
                showBarNotice(BarNotice(message: "iOS didn't allow the paste. Settings › Apps › Aere › Paste from Other Apps"))
                return
            }
            let text: String
            switch kind {
            case .code: text = SmartChips.extractCode(raw) ?? raw
            case .link: text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            case .text: text = raw
            case .part(let part): text = ClipPart.extract(part, from: raw) ?? raw
            }
            barNotePasted(raw)
            proxyInsert(text)
            KeyboardEventChannel.post(.clipboardChipUsed) // lesson event
            lastInsertionAppendedAutoSpace = false
            // Offered once per copy.
            if let offer = clipboardOffer { AppGroupConfig.lastSeenPasteboardChange = offer.changeCount }
            clipboardOffer = nil
        }
    }

    /// Without autocorrect the bar still shows words, but nothing is marked to be applied on space.
    private func displayable(_ items: [TextSuggestion]) -> [TextSuggestion] {
        guard !isAutocorrectActive else { return items }
        return items.map { $0.kind == .autocorrect ? TextSuggestion(text: $0.text, kind: .prediction) : $0 }
    }

    static let suggestionCoalesceNanoseconds: UInt64 = 16_000_000

    /// Memory warning: drop rebuildable caches (suggestion analysis, spell-check verdicts).
    func releaseCaches() {
        predictionEngine.releaseCaches()
    }

    private func scheduleSuggestionRefresh() {
        suggestionDebounceTask?.cancel()
        suggestionRequestGeneration &+= 1
        let expectedGen = suggestionRequestGeneration
        suggestionDebounceTask = Task { [weak self] in
            // One frame: coalesces bursts (fast typing, key repeat) without visibly lagging the bar. A refresh
            // is ~0.03 ms when cached (≈2 ms worst case, and the expensive part runs off the main thread).
            try? await Task.sleep(nanoseconds: Self.suggestionCoalesceNanoseconds)
            guard !Task.isCancelled, let self, self.suggestionRequestGeneration == expectedGen else { return }
            let perfToken = KeyboardSignpost.begin(.suggestions)
            let contextAfter = self.documentContextAfterInputProvider?()
            let contextBefore: String? = self.resolveContextBefore(self.documentContextBeforeInputProvider?(), after: contextAfter).text
            if self.isAutocorrectActive { self.predictionEngine.prefetchSpaceMerge(contextBefore: contextBefore) }
            self.predictionEngine.computeSuggestionsAsync(
                forContextBeforeInput: contextBefore,
                contextAfterInput: contextAfter,
                enabled: self.areSuggestionsVisible,
                isCapsLock: self.shiftState == .capsLock
            ) { [weak self] raw in
                KeyboardSignpost.end(.suggestions, perfToken)
                guard let self, self.suggestionRequestGeneration == expectedGen else { return }
                let next = self.withSmartChips(self.displayable(raw), contextBefore: contextBefore)
                if self.suggestions != next {
                    self.suggestions = next
                }
            }
        }
    }

    /// The keyboard is going away: drop a refresh that would read the host's text after it is gone.
    func cancelPendingSuggestionRefresh() {
        suggestionDebounceTask?.cancel()
        suggestionDebounceTask = nil
        suggestionRequestGeneration &+= 1
    }

    /// Tests (the live-timing prediction replay): blocks until the engine's off-main work queued so far is done.
    func waitForBackgroundWork() { predictionEngine.waitForBackgroundWork() }

    func refreshSuggestionsImmediate(contextBefore preFetchedBefore: String? = nil) {
        let contextAfter = documentContextAfterInputProvider?()
        let contextBefore: String? = preFetchedBefore ?? resolveContextBefore(documentContextBeforeInputProvider?(), after: contextAfter).text
        refreshSuggestions(contextBefore: contextBefore, contextAfter: contextAfter)
    }

    /// Never asks the host: background work ends here too, maybe after the host app has gone.
    private func refreshSuggestions(contextBefore: String?, contextAfter: String?) {
        suggestionDebounceTask?.cancel()
        suggestionRequestGeneration &+= 1
        let next = withSmartChips(displayable(predictionEngine.suggestions(
            forContextBeforeInput: contextBefore,
            contextAfterInput: contextAfter,
            enabled: areSuggestionsVisible,
            isCapsLock: shiftState == .capsLock
        )), contextBefore: contextBefore)
        if suggestions != next {
            suggestions = next
        }
        // At a word boundary the neural model's pass runs off main; when it lands (a few ms later), redraw the bar
        // with it, unless something newer has refreshed the bar since.
        let generation = suggestionRequestGeneration
        predictionEngine.prefetchNeuralBoundary(contextBefore: contextBefore) { [weak self] in
            // The same text as when the pass was asked for: anything typed since has refreshed the bar itself.
            guard let self, self.suggestionRequestGeneration == generation else { return }
            self.refreshSuggestions(contextBefore: contextBefore, contextAfter: contextAfter)
        }
    }

    private func updateReturnKeyAppearance(hasText: Bool? = nil) {
        let fieldHasText = hasText ?? hasTextProvider?() ?? !(documentContextBeforeInputProvider?()?.isEmpty ?? true)
        returnKeyAppearance = ReturnKeyAppearance.from(
            fieldTraits.returnKeyType,
            hasText: fieldHasText,
            enablesReturnKeyAutomatically: fieldTraits.enablesReturnKeyAutomatically
        ).localized(for: typingLanguage)
    }

    private func updateAutoCapitalization(contextBefore preFetchedBefore: String? = nil) {
        // A field's own caps lock ends with the field; the rule below puts it back where it is still asked for.
        if capsLockIsTheFields, shiftState == .capsLock { shiftState = .lowercase }
        guard autoCapitalizationEnabled else { return }
        guard shiftState != .capsLock else { return }

        if fieldTraits.isSecureTextEntry {
            shiftState = .lowercase
            shiftWasManuallyTapped = false
            return
        }

        switch fieldTraits.autocapitalizationType {
        case .none:
            if !shiftWasManuallyTapped {
                shiftState = .lowercase
            }
            return
        case .allCharacters:
            shiftState = .capsLock
            capsLockIsTheFields = true
            return
        case .words:
            let context = preFetchedBefore ?? documentContextBeforeInputProvider?() ?? ""
            let shouldCap = context.isEmpty || context.last?.isWhitespace == true || context.last == "\n"
            if shouldCap {
                shiftState = .shifted
                shiftWasManuallyTapped = false
            } else if !shiftWasManuallyTapped && shiftState == .shifted {
                shiftState = .lowercase
            }
        case .sentences:
            let context = preFetchedBefore ?? documentContextBeforeInputProvider?() ?? ""
            var shouldCap = false
            if context.isEmpty || context.hasSuffix("\n") {
                shouldCap = true
            } else if context.hasSuffix(" ") {
                let trimmed = context.trimmingCharacters(in: .whitespaces)
                if let last = trimmed.last, ".!?".contains(last) {
                    shouldCap = true
                }
            }
            if shouldCap {
                shiftState = .shifted
                shiftWasManuallyTapped = false
            } else if !shiftWasManuallyTapped && shiftState == .shifted {
                shiftState = .lowercase
            }
        @unknown default:
            break
        }
    }

    // MARK: - Dictation Actions (Hidden WKWebView microphone)

    func toggleDictation() {
        switch state {
        case .idle, .error:
            startDictation()
        case .recording:
            confirmDictationFromTap() // voice: a double tap turns on open mic
        case .transcribing, .cleaningUp:
            break
        }
    }

    // MARK: Push-to-talk

    /// Holding the mic at least this long makes it push-to-talk: releasing finishes the dictation.
    /// A shorter press is a tap: recording keeps going until ✓ (or the silence timeout).
    static let pushToTalkThreshold: TimeInterval = 0.35
    /// True while the mic is held past `pushToTalkThreshold` (the bar says "Release to insert").
    @Published private(set) var isPushToTalkHeld = false

    /// Mic touch-down: starts recording right away, so no words are lost to tap latency.
    /// Returns whether this press started a recording.
    @discardableResult
    func micPressBegan() -> Bool {
        switch state {
        case .idle, .error:
            startDictation()
            return state == .recording
        case .recording, .transcribing, .cleaningUp:
            return false
        }
    }

    /// How long the mic was held: the shorter of what the finger did (the touch's own time stamps) and what this process saw.
    /// A busy main thread sees a quick tap's lift late, which made it push-to-talk: the dictation ended as it began.
    static func micHeldFor(finger: TimeInterval, seen: TimeInterval) -> TimeInterval { min(finger, seen) }

    /// The mic is still held at `pushToTalkThreshold`: switch to push-to-talk (a light haptic says so).
    func micPressReachedHoldThreshold() {
        guard state == .recording, !isPushToTalkHeld else { return }
        isPushToTalkHeld = true
        feedback.playModifierTap()
    }

    /// Mic released (or the touch was cancelled) after `heldFor` seconds.
    func micPressEnded(heldFor: TimeInterval, startedRecording: Bool) {
        // `heldFor` alone decides: while the main thread is busy, the threshold's timer can fire before a lift that came earlier.
        let wasHeld = heldFor >= Self.pushToTalkThreshold
        isPushToTalkHeld = false
        guard startedRecording, wasHeld, state == .recording else { return }
        confirmDictation()
    }

    func startDictation() {
        // Never dictate into a password / code / card field (the mic is hidden there too).
        guard !isPrivacyMode else { return }
        flushPendingEdits()
        // The microphone first: WebKit opens it while the rest of the start runs on the main thread (the field's words,
        // the recognizer, the recording bar), so the first words are kept sooner (docs/performance.md, "Dictation start").
        #if DEBUG
        let debugCaption = AppGroupConfig.defaults.bool(forKey: Self.wordsInsertCaptionKey) // words' fake session below
        #else
        let debugCaption = false
        #endif
        if hasFullAccess, !debugCaption {
            webViewEngine.captureRequest = dictationCaptureRequest
            webViewEngine.requestMicrophone()
        }
        fieldWordsWillStartDictation() // the text field's words as vocabulary (FieldVocabulary.swift)
        #if DEBUG
        if wordsStartSyntheticDictationIfAsked() { return } // words: Debug only, see `wordsInsertCaptionKey`
        #endif
        partialText = ""
        captureStalled = false
        waveformBars = Array(repeating: 0.14, count: 28)
        if cleanupUndo != nil { cleanupUndo = nil }

        guard hasFullAccess else {
            feedback.playDictationError()
            state = .error("Enable 'Allow Full Access' in Settings → Keyboards")
            return
        }
        // A new dictation moves the "Paste" chips off the bar (a failed start above keeps them); the ••• menu still
        // has the held dictation and the last one.
        moveHeldDictationToMenu()
        words.dropBarOffer()
        spendClipboardOffer()
        dropCancelRestore()

        feedback.playDictationStart()
        dictationIsPrivate = keepsNothing
        styleForThisDictation = nil
        styleNotice = nil
        reloadDictationTraySettings()
        dismissBarNotice()

        // Read the cleanup settings now and let the model warm up while the user speaks.
        activePostProcessor = makePostProcessor()
        activePostProcessor?.prepare()

        prepareDictationCapture() // Microphone, Voice Isolation, the recording kept if the keyboard is stopped
        startWebViewRecording()
        if state == .recording { voiceWillStartDictation() } // voice: live words, command spotter, open mic
    }

    func confirmDictation() {
        guard state == .recording else { return }
        #if DEBUG
        if finishSyntheticDictation() {
            wordsInsertSyntheticCaption() // words: Debug only, see `wordsInsertCaptionKey`
            return
        }
        #endif
        feedback.playModifierTap()
        state = .transcribing
        let stalled = captureStalled
        captureStalled = false

        let serial = heldRecovery.dictationSerial
        Task {
            do {
                let transcript = try await webViewEngine.stopAndTranscribe()
                // The keyboard was stopped meanwhile (the text is held for later), or ✕ kept it for Undo.
                if heldDictationReceivedTranscript(transcript, serial: serial) { return }
                // voice: the words said before typing get their final text first.
                await voiceWaitForPieces()
                if heldDictationReceivedTranscript(transcript, serial: serial) { return }
                // ✕ while transcribing already reset the bar; don't insert behind the user's back.
                guard state == .transcribing else { return }
                finishDictation(with: transcript)
                // Shown once the bar is back (after any cleanup); typing or the next dictation dismisses it.
                if stalled { barNotice = BarNotice(message: Self.microphoneStoppedNotice) }
            } catch {
                if heldDictationReceivedTranscript(nil, serial: serial) { return }
                if voice.typing.endedPiece || !voice.typing.carry.isEmpty {
                    // voice: nothing more was said after typing. What was said before is in the field: no error.
                    await voiceWaitForPieces()
                    if heldDictationReceivedTranscript(nil, serial: serial) { return }
                    guard state == .transcribing else { return }
                    finishDictation(with: "")
                    if stalled { barNotice = BarNotice(message: Self.microphoneStoppedNotice) }
                    return
                }
                guard state == .transcribing else { return }
                dictationDidEnd()
                activePostProcessor = nil
                voiceDidCancel() // voice: the marked words go
                feedback.playDictationError()
                state = .error(stalled ? Self.microphoneStoppedError : error.localizedDescription)
            }
        }
    }

    /// The capture stopped mid-dictation (`WebViewDictationEngine.onCaptureStalled`); set until ✓ reads it.
    private var captureStalled = false
    static let microphoneStoppedNotice = "Mic stopped. Inserted what was heard."
    static let microphoneStoppedError = "The microphone stopped. Try again."

    /// Where every finished dictation lands, whichever speech engine produced `transcript`: runs the
    /// `DictationPostProcessor` (Apple Intelligence cleanup) under `cleanupTimeout`, then inserts the result. A
    /// failure or timeout inserts the processor's fallback instead; ✕ during cleanup (`cancelDictation`) inserts nothing.
    func finishDictation(with transcript: String) {
        if holdsUnwritableDictation(transcript) { return }
        flushPendingSwipe()
        let whole = voiceTakeCarry(before: transcript)
        if voiceWordsLeftBehind(whole) { // voice: the cursor was moved away from the words, which stay there
            activePostProcessor = nil
            completeDictation()
            return
        }
        let heard = whole
        heldRecovery.transcriptInFlight = heard // kept if the keyboard is stopped during cleanup
        if voiceFinishesTypedDictation(heard) { return } // voice: typed after ✓
        // "comma", "new line", … become symbols before cleanup, so the model and Undo both see them.
        let spoken = DictationTextFormatter.applySpokenCommands(heard.trimmingCharacters(in: .whitespacesAndNewlines))
        // voice: spoken commands run, an edit by voice, numbers / lists / emails (VoiceDictation.swift).
        let formatted: String
        switch voiceOwnEdits({ voiceRouteFinalText(spoken) }) {
        case .insert(let text): formatted = text
        case .done:
            activePostProcessor = nil
            completeDictation()
            return
        case .editing:
            activePostProcessor = nil
            return
        }
        // words: My Words, replacements and learned fixes, before cleanup so the model sees the right names.
        let (framing, raw) = DictationFraming.split(words.prepare(formatted))
        let processor = activePostProcessor ?? makePostProcessor()
        activePostProcessor = nil
        guard !raw.isEmpty, let processor else {
            insertDictatedTranscript(raw, framing: framing)
            completeDictation()
            return
        }

        cleanupGeneration &+= 1
        let generation = cleanupGeneration
        let translator = processor as? TranslatingPostProcessor
        cleanupKeepsLowerCase = processor.writesLowerCase
        postProcessLabel = translator == nil ? "Cleaning up…" : "Translating…"
        state = .cleaningUp
        // Nothing for the model to fix (e.g. Remove Fillers on a clean transcript): insert now, same as a finished cleanup.
        if let instant = processor.immediateResult(for: raw) {
            finishCleanup(generation: generation, raw: raw, framing: framing, cleaned: instant, translator: translator)
            return
        }
        cleanupTask = Task { [weak self] in
            let perfToken = KeyboardSignpost.begin(.cleanup)
            let cleaned = try? await processor.process(raw)
            KeyboardSignpost.end(.cleanup, perfToken)
            self?.finishCleanup(generation: generation, raw: raw, framing: framing, cleaned: cleaned ?? processor.fallback(for: raw),
                                translator: translator)
        }
        // A rewriting style may ask for longer than Remove Fillers' cap. Translation loads its model on first use:
        // give it longer than a cleanup alone.
        let cleanupLimit = processor.timeLimit(for: raw) ?? cleanupTimeout
        let timeout = translator == nil ? cleanupLimit : max(cleanupLimit, translationTimeout)
        cleanupTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, timeout) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.finishCleanup(generation: generation, raw: raw, framing: framing, cleaned: processor.fallback(for: raw),
                                translator: translator, timedOut: true)
        }
    }

    /// First of (cleanup finished, timeout fired) wins; a stale or cancelled generation does nothing.
    private func finishCleanup(generation: UInt64, raw: String, framing: DictationFraming, cleaned: String,
                               translator: TranslatingPostProcessor? = nil, timedOut: Bool = false) {
        guard generation == cleanupGeneration, state == .cleaningUp else { return }
        guard canWriteHost() else { return interruptDictationForDisappearance() }
        cleanupGeneration &+= 1
        cleanupTask?.cancel()
        cleanupTimeoutTask?.cancel()
        cleanupTask = nil
        cleanupTimeoutTask = nil

        let text = voiceFormatCleaned(cleaned.trimmingCharacters(in: .whitespacesAndNewlines)) // voice: numbers, lists
        let final = text.isEmpty ? raw : text
        let lowerCase = cleanupKeepsLowerCase && translator == nil && final != raw
        if let result = insertDictatedTranscript(final, framing: framing, capitalizes: !lowerCase), final != raw {
            let (inserted, context) = result
            let original = Self.composeDictationInsertion(raw, framing: framing, context: context)
            if original != inserted {
                cleanupUndoTitle = translator != nil && translator?.failure == nil && !timedOut ? "Undo Translation" : "Undo Cleanup"
                cleanupUndo = DictationCleanupUndo(inserted: inserted, original: original)
            }
        }
        if let translator {
            if let failure = translator.failure {
                barNotice = BarNotice(message: failure.note)
            } else if timedOut {
                barNotice = BarNotice(message: DictationTranslation.Failure.failed.note)
            }
        }
        completeDictation()
    }

    func completeDictation() {
        dictationDidEnd() // the recording and any checkpoint hold go: the text is in
        feedback.playDictationSuccess()
        state = .idle
        partialText = ""
        voiceDidCompleteDictation() // voice: "send" after the text; open mic listens again
    }

    /// Aborts any cleanup in flight (its result is dropped).
    private func cancelCleanup() {
        cleanupGeneration &+= 1
        cleanupTask?.cancel()
        cleanupTimeoutTask?.cancel()
        cleanupTask = nil
        cleanupTimeoutTask = nil
        activePostProcessor = nil
    }

    /// ✕. A dictation longer than `DictationCancelRestore.longDictation` is kept a few seconds for Undo
    /// (HeldDictationRecovery.swift) unless `offeringUndo` is false. `keepsEngine`: the engine is left finishing
    /// (its text goes to a held dictation).
    func cancelDictation(offeringUndo: Bool = true, keepsEngine: Bool = false) {
        dictationCancelSerial &+= 1
        #if DEBUG
        if stopSyntheticDictation() { return }
        #endif
        let earlier = offeringUndo ? voiceCarriedAtCancel() : [] // voice: said before the last edit
        let keptForUndo = offeringUndo && keepCancelledDictationForUndo()
        feedback.playModifierTap()
        cancelCleanup()
        stopAskingProvider() // also for the pieces said before typing
        voiceDidCancel() // voice: marked words go, open mic ends
        captureStalled = false
        if !keepsEngine && !heldRecovery.restoreAwaitsConfirm { webViewEngine.cancel() }
        if !keepsEngine && !keptForUndo { dictationDidEnd() }
        state = .idle
        partialText = ""
        waveformBars = Array(repeating: 0.14, count: 28)
        if keptForUndo {
            heldRecovery.cancelCarried = earlier // Undo puts them in with the rest
            showCancelRestoreNotice()
        } else {
            voiceAddCarriedLate(earlier)
        }
        if offeringUndo, voice.typing.heldLate != nil { offerInterruptedDictationIfAny() } // voice: kept while it was recording
    }

    func dismissError() {
        feedback.playKeyTap()
        state = .idle
    }

    /// "Undo Cleanup": swaps the cleaned text for the raw transcript, if the field still ends with what was inserted.
    func undoCleanup() {
        guard let undo = cleanupUndo else { return }
        cleanupUndo = nil
        let context = documentContextBeforeInputProvider?() ?? ""
        guard Self.contextStillEnds(context, with: undo.inserted) else { return }
        feedback.playKeyTap()
        lastInternalMutationTime = CACurrentMediaTime()
        for _ in 0..<undo.inserted.count { proxyDeleteBackward() }
        proxyInsert(undo.original)
        KeyboardEventChannel.post(.cleanupUndone) // onboarding: lesson event
        voice.ledger.replaceLastAdded(undo.inserted, with: undo.original,
                                      contextAfter: String(context.dropLast(undo.inserted.count)) + undo.original) // voice
        updateAutoCapitalization()
        updateReturnKeyAppearance(hasText: true)
        onGridStateChanged?()
        refreshSuggestionsImmediate()
    }

    func dismissCleanupUndo() {
        if cleanupUndo != nil { cleanupUndo = nil }
        // Any input (typing, space, delete, a suggestion, a swipe, a new trackpad drag) also ends a text selection
        // and any bar notice.
        clearTextSelection()
        dismissBarNotice()
        keys.inputHappened() // keys: Restore / Undo notices
        // Typing or picking a suggestion also moves the paste chips off the bar for good (owner, 2026-11-29: they stayed
        // in the way of the suggestions): the held dictation's, Last Dictation's and the clipboard's. The ••• menu
        // still offers them (Paste Dictation, Paste Last Dictation, Clipboard).
        moveHeldDictationToMenu()
        words.dropBarOffer()
        spendClipboardOffer()
        dropCancelRestore()
    }

    // MARK: Interrupted dictation recovery: HeldDictationRecovery.swift

    /// Whether the text before the cursor still ends with `inserted`. Hosts often cut `documentContextBeforeInput`
    /// short (e.g. at a line break, which bullet lists contain), so a non-empty context that is itself the tail of
    /// `inserted` counts too.
    static func contextStillEnds(_ context: String, with inserted: String) -> Bool {
        guard !inserted.isEmpty else { return false }
        if context.hasSuffix(inserted) { return true }
        return !context.isEmpty && context.count < inserted.count && inserted.hasSuffix(context)
    }

    /// Inserts a dictation (with a separating space when needed). Returns exactly what was inserted, nil if nothing.
    @discardableResult
    func insertDictatedTranscript(_ transcript: String, framing: DictationFraming = .init(),
                                          capitalizes: Bool = true) -> (inserted: String, context: String)? {
        flushPendingSwipe() // a cleanup ends long after `finishDictation`
        // voice: typed since ✓, so the text doesn't belong at the cursor.
        if voicePlacesFinalText(transcript, framing: framing, capitalizes: capitalizes) { return nil }
        // voice: while words are marked in the field, they go after the text that was there before them.
        let context = voiceInsertionContext()
            ?? (voice.typing.endedPiece ? voiceKnownContext() : documentContextBeforeInputProvider?()) ?? ""
        // words: your spellings again, after any cleanup.
        let text = Self.composeDictationInsertion(words.finalSpelling(transcript), framing: framing, context: context,
                                                  capitalizes: capitalizes)
        guard !text.isEmpty else {
            voiceClearLiveText(editsFollow: !voice.pendingAfter.isEmpty)
            return nil
        }

        lastInternalMutationTime = CACurrentMediaTime()
        lastSwipedWord = nil // these words stand before the cursor now
        if voiceCommitLiveText(text) {
            hostShadow.reset(before: context + text, after: documentContextAfterInputProvider?())
        } else {
            voiceOwnEdits { proxyInsert(text) }
        }
        voice.typing.trail.invalidate()
        voiceDidInsertDictation(text, context: context)
        KeyboardEventChannel.post(.dictationInserted) // onboarding: lesson event
        wordsDidInsert(text, before: context) // words: history, learning, landing check
        updateAutoCapitalization()
        updateReturnKeyAppearance(hasText: true)
        onGridStateChanged?()
        refreshSuggestionsImmediate()
        return (text, context)
    }

    /// Exactly what a dictation inserts after `context`: a separating space when the cursor sits right after a
    /// word, the spoken leading / trailing line breaks, and the first word cased for where it lands
    /// (lowercase mid-sentence, capitalized at a sentence start).
    /// `capitalizes: false` (Casual): the first letter stays lower case at a sentence start too.
    nonisolated static func composeDictationInsertion(_ body: String, framing: DictationFraming, context: String,
                                                      capitalizes: Bool = true) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !framing.leading.isEmpty || !framing.trailing.isEmpty else { return "" }
        let contextForCase = context + framing.leading
        let cased = trimmed.isEmpty ? "" : DictationTextFormatter.adaptToContext(trimmed, before: contextForCase,
                                                                                 capitalizesSentenceStart: capitalizes)
        var text = framing.leading + cased + framing.trailing
        let startsWithPunctuation = cased.first.map { ",.;:!?".contains($0) } ?? false
        if framing.leading.isEmpty, !startsWithPunctuation, let last = context.last, !last.isWhitespace, last != "\n" {
            text = " " + text
        }
        return text
    }

    // MARK: - WebView Mic Mode (Hidden WKWebView + getUserMedia)

    private func startWebViewRecording() {
        webViewEngine.onFirstAudio = { [weak self] in
            guard let self, self.isWaitingForSound else { return }
            self.isWaitingForSound = false
        }
        webViewEngine.onLevel = { [weak self] level in
            guard let self, !self.isWaitingForSound else { return }
            self.pushWaveformSample(CGFloat(level))
        }
        webViewEngine.onPartialText = { [weak self] text in
            self?.partialText = text
            self?.voiceDidReceivePartial(text) // voice: live words in the field, commands at a pause
        }
        webViewEngine.onError = { [weak self] message in
            guard let self else { return }
            let earlier = self.voiceCarriedAtCancel() // voice: said before the last edit, as with ✕
            self.voiceDidCancel()
            self.feedback.playDictationError()
            self.state = .error(message)
            self.voiceAddCarriedLate(earlier)
        }
        // Long silence ends the dictation as if ✓ was tapped (like Apple's dictation).
        webViewEngine.onSilenceTimeout = { [weak self] in
            guard let self, self.state == .recording else { return }
            AppGroupConfig.appendLog("KeyboardExt", "Dictation auto-finished after silence")
            self.confirmDictation()
        }
        // The microphone stopped delivering audio and didn't come back: insert what was heard, and say so (the bar
        // used to stay in "recording", frozen, with the microphone on).
        webViewEngine.onCaptureStalled = { [weak self] in
            guard let self, self.state == .recording else { return }
            AppGroupConfig.appendLog("KeyboardExt", "Dictation finished early: the microphone stopped")
            self.captureStalled = true
            self.confirmDictation()
        }

        state = .recording
        webViewEngine.start()
        if state == .recording, webViewEngine.isWaitingForPage { isWaitingForSound = true }
    }

    fileprivate func pushWaveformSample(_ value: CGFloat) {
        let clamped = min(max(value, 0.12), 1.0)
        var next = waveformBars
        next.removeFirst()
        next.append(clamped)
        waveformBars = next
    }
}

// MARK: - voice: view model internals for VoiceDictation.swift

extension KeyboardViewModel {
    /// After a voice command or edit changed the field: the same resync as after a selection's delete.
    func voiceDidEditField() {
        nextTurn(voice.didEdit())
        hostShadow.invalidate()
        voice.typing.trail.invalidate()
        predictionEngine.clearCommittedWords()
        let contextBefore = voice.knownContext ?? documentContextBeforeInputProvider?()
        activeWordPrefix = predictionEngine.currentWord(before: contextBefore)
        updateAutoCapitalization(contextBefore: contextBefore)
        updateReturnKeyAppearance(hasText: hasTextProvider?() ?? true)
        onGridStateChanged?()
        refreshSuggestionsImmediate(contextBefore: contextBefore)
    }

    // Typing while dictating (DictationTyping.swift).

    var isDeleteKeyDown: Bool { deleteRepeatTask != nil }

    /// The text before the cursor once the host shows every edit the keyboard sent; nil while it is behind.
    func voiceSettledContext() -> String? {
        let host = documentContextBeforeInputProvider?()
        if !hostHasShownText, (host ?? "").isEmpty, let known = voice.typing.trail.knownText { return known }
        let resolved = resolveContextBefore(host, after: documentContextAfterInputProvider?())
        if case .behind = resolved.match { return nil }
        return resolved.text
    }

    /// The text before the cursor with every edit the keyboard sent, also in an app that never shows its text.
    func voiceKnownContext() -> String {
        voiceSettledContext() ?? readContextBefore()
    }

    /// The marked words were committed after `start`. `marks`: the marked texts the host may still show, the last one
    /// being the words; `deletesLast`: without their last character.
    func voiceWordsWereCommitted(start: String, marks: [String], deletesLast: Bool) {
        let now = CACurrentMediaTime(), after = documentContextAfterInputProvider?()
        var shown = marks.first ?? ""
        hostShadow.reset(before: start + shown, after: after)
        for mark in marks.dropFirst() where mark != shown {
            // Only what changed from one to the next: the shadow remembers a few hundred characters.
            let same = zip(shown, mark).prefix { $0 == $1 }.count
            let removed = shown.count - same, added = String(mark.dropFirst(same))
            if max(removed, added.count) <= HostTextShadow.keepCharacters / 2 {
                hostShadow.didReplace(last: removed, with: added, at: now)
            } else {
                hostShadow.reset(before: start + mark, after: after)
            }
            shown = mark
        }
        if deletesLast { hostShadow.didDeleteBackward(at: now) }
    }

    /// Dictated words stand before the cursor now: no correction, swiped word or auto-space from before them applies.
    func voiceForgetTypedWord() {
        activeWordPrefix = ""
        resetTapGeometry()
        lastSwipedWord = nil
        lastInsertionAppendedAutoSpace = false
        lastSpaceTapTime = 0
        predictionEngine.clearLastAutocorrect()
        predictionEngine.clearCommittedWords()
    }

    /// The cursor is somewhere else than the keyboard's own edits left it.
    func voiceForgetTextBeforeCursor() {
        hostShadow.invalidate()
        voiceForgetTypedWord()
    }

    /// Shift follows the words being dictated, so a letter typed after "Meet me at" isn't a capital.
    func voiceUpdateShift(contextBefore: String) {
        let before = shiftState
        updateAutoCapitalization(contextBefore: contextBefore)
        if shiftState != before { onGridStateChanged?() }
    }

    /// This piece's post-processor; `preparingNext`: the words said from here on get one of their own.
    func voiceTakePostProcessor(preparingNext: Bool) -> DictationPostProcessor? {
        let processor = activePostProcessor ?? makePostProcessor()
        activePostProcessor = preparingNext ? makePostProcessor() : nil
        activePostProcessor?.prepare()
        return processor
    }

    /// Puts `new` in place of `old`, which stands before `typed`, which ends at the cursor: back, the characters that
    /// differ, and forward again, in one turn. Only when the host shows exactly that text. The cursor moves in UTF-16
    /// units, `deleteBackward` in characters.
    func voiceReplaceBehindCursor(_ old: String, with new: String, before typed: String) -> VoicePlacement {
        let tail = old + typed
        guard let host = documentContextBeforeInputProvider?(), !(host.isEmpty && tail.isEmpty) else { return .never }
        guard !host.isEmpty else { return hostHasShownText ? .later : .never }
        switch resolveContextBefore(host, after: documentContextAfterInputProvider?()).match {
        case .caughtUp: break
        case .behind: return .later
        case .unknown, .diverged: return .never
        }
        let known = hostShadow.expectedText
        guard known.count >= min(tail.count, HostTextShadow.keepCharacters), VoiceTextEdits.contextEnds(known, with: tail) else {
            return .never
        }
        let before = Array(old), after = Array(new)
        let prefix = zip(before, after).prefix { $0 == $1 }.count
        let suffix = zip(before.dropFirst(prefix).reversed(), after.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
        let removed = before.count - prefix - suffix
        let inserted = String(after[prefix..<(after.count - suffix)])
        let kept = String(before.suffix(suffix)) + typed
        // The shadow alone isn't enough: an app that sent the message on return shows the next one, which looks like a text cut
        // short at the line break. The app itself must show everything that changes and what follows it.
        guard HostTextShadow.host(host, endsWith: tail, showing: removed + kept.count + (prefix > 0 ? 1 : 0)) else { return .never }
        let distance = kept.utf16.count
        lastInternalMutationTime = CACurrentMediaTime()
        voiceOwnEdits {
            if distance > 0 { adjustTextPositionHandler?(-distance) }
            for _ in 0..<removed { deleteBackwardHandler?() }
            if !inserted.isEmpty { insertTextHandler?(inserted) }
            if distance > 0 { adjustTextPositionHandler?(distance) }
        }
        hostShadow.didReplace(last: removed + kept.count, with: inserted + kept, at: CACurrentMediaTime())
        // The end of the text changed only if nothing but spaces was typed after it.
        if typed.allSatisfy(\.isWhitespace) { voiceUpdateShift(contextBefore: hostShadow.expectedText) }
        return .placed
    }

    /// "Editing…" in the bar while an edit by voice runs.
    func voiceSetPostProcessLabel(_ label: String) {
        postProcessLabel = label
    }
}

#if DEBUG
// MARK: - DEBUG-only synthetic dictation (visual testing on the Simulator, where Full Access / the mic are unavailable)

extension KeyboardViewModel {
    /// App Group key: set to a `DictationVisualStyle` raw value ("scribble" / "bars" / "dither" / "glow") and the
    /// keyboard fakes a recording session with an animated synthetic voice level each time it appears. Compiled out
    /// of Release. Suffixes: "+phases" makes ✓ run fake Transcribing… → Cleaning up… phases before returning to idle
    /// (instead of stopping at once); "+tour" loops record → ✓ → transcribe → clean up (every 3rd: translate) →
    /// idle, then record → ✕ → idle, with no taps needed (screen recordings of the effect).
    static let debugSyntheticDictationKey = "debug.syntheticDictationStyle"

    /// Starts the fake session if the debug key is set. Returns whether it started.
    @discardableResult
    func startSyntheticDictationIfRequested() -> Bool {
        guard let raw = AppGroupConfig.defaults.string(forKey: Self.debugSyntheticDictationKey) else { return false }
        let parts = raw.split(separator: "+").map(String.init)
        guard let style = parts.first.flatMap(DictationVisualStyle.init(rawValue:)) else { return false }
        if parts.contains("tour") {
            startSyntheticTour(style: style)
        } else {
            startSyntheticDictation(style: style, phases: parts.contains("phases"))
        }
        return true
    }

    func startSyntheticDictation(style: DictationVisualStyle, phases: Bool = false) {
        _ = stopSyntheticDictation()
        syntheticRunsPhases = phases
        beginSyntheticRecording(style: style)
    }

    private func beginSyntheticRecording(style: DictationVisualStyle) {
        dictationVisualStyle = style
        partialText = ""
        waveformBars = Array(repeating: 0.14, count: 28)
        state = .recording
        let start = CACurrentMediaTime()
        syntheticDictationTimer?.invalidate()
        syntheticDictationTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pushWaveformSample(Self.syntheticLevel(at: CACurrentMediaTime() - start))
            }
        }
    }

    private func endSyntheticRecording() {
        syntheticDictationTimer?.invalidate()
        syntheticDictationTimer = nil
    }

    /// ✓ while faking: with phases, Transcribing… (1.2 s) → Cleaning up… (2 s) → idle; otherwise stop at once.
    /// Returns whether a fake session handled it.
    func finishSyntheticDictation() -> Bool {
        guard syntheticDictationTimer != nil else { return false }
        guard syntheticRunsPhases else { return stopSyntheticDictation() }
        endSyntheticRecording()
        syntheticPhaseTask?.cancel()
        state = .transcribing
        syntheticPhaseTask = Task { [weak self] in
            await self?.runSyntheticFinish(translating: false)
            self?.syntheticPhaseTask = nil
        }
        return true
    }

    private func runSyntheticFinish(translating: Bool) async {
        state = .transcribing
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard !Task.isCancelled, state == .transcribing else { return }
        postProcessLabel = translating ? "Translating…" : "Cleaning up…"
        state = .cleaningUp
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        guard !Task.isCancelled, state == .cleaningUp else { return }
        state = .idle
        partialText = ""
    }

    /// Loops the whole effect without taps: two finished dictations (the second translating, with a live
    /// caption), then one cancelled.
    func startSyntheticTour(style: DictationVisualStyle) {
        _ = stopSyntheticDictation()
        syntheticRunsPhases = true
        syntheticPhaseTask = Task { [weak self] in
            var cycle = 0
            while !Task.isCancelled {
                guard let self else { return }
                self.beginSyntheticRecording(style: style)
                let kind = cycle % 3
                if kind == 1 {
                    for word in ["Remind", "me", "to", "call", "mum", "at", "five"] {
                        try? await Task.sleep(nanoseconds: 520_000_000)
                        if Task.isCancelled { return }
                        self.partialText += (self.partialText.isEmpty ? "" : " ") + word
                    }
                    try? await Task.sleep(nanoseconds: 400_000_000)
                } else {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                }
                if Task.isCancelled { return }
                self.endSyntheticRecording()
                if kind == 2 {
                    self.dictationCancelSerial &+= 1
                    self.state = .idle
                    self.partialText = ""
                    self.waveformBars = Array(repeating: 0.14, count: 28)
                } else {
                    await self.runSyntheticFinish(translating: kind == 1)
                }
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                cycle += 1
            }
        }
    }

    /// Stops a running fake session (cancel / confirm while faking). Returns whether one was running.
    @discardableResult
    func stopSyntheticDictation() -> Bool {
        let phaseTask = syntheticPhaseTask
        guard syntheticDictationTimer != nil || phaseTask != nil else { return false }
        syntheticPhaseTask = nil
        phaseTask?.cancel()
        endSyntheticRecording()
        syntheticRunsPhases = false
        state = .idle
        partialText = ""
        waveformBars = Array(repeating: 0.14, count: 28)
        return true
    }

    /// Deterministic speech-like level: syllables (~4.5 Hz) inside words (~0.8 Hz) with short pauses.
    static func syntheticLevel(at t: TimeInterval) -> CGFloat {
        let word = max(0, sin(t * 2 * .pi * 0.8))
        let syllable = 0.55 + 0.45 * abs(sin(t * 2 * .pi * 2.25))
        let wobble = 0.85 + 0.15 * sin(t * 2 * .pi * 7.3)
        return 0.12 + 0.85 * CGFloat(pow(word, 0.7) * syllable * wobble)
    }

    /// Test hook: the cleanup bar's label ("Cleaning up…" / "Translating…").
    func setPostProcessLabelForTesting(_ label: String) {
        postProcessLabel = label
    }

    /// Test hook for pushing levels like the engine does.
    func pushSyntheticSample(_ value: CGFloat) {
        pushWaveformSample(value)
    }
}
#endif

/// The keyboard's own record of the text before the cursor: the host's text at the last sync plus every edit sent
/// since, with a log of those edits so an older host snapshot can be recognised as "behind" rather than "changed".
///
/// `UITextDocumentProxy` applies `insertText` / `deleteBackward` in order, but a slow host updates
/// `documentContextBeforeInput` late (tens of ms, more under load). When the host's text equals what the shadow was
/// a few edits ago, the edits still in flight will land, so decisions and deletes are made against `expectedText`.
/// Anything else (an external edit, a cursor move, a host that rewrote the text) is `.diverged`, and the caller falls
/// back to the host's text. About 10 KB at most (512 characters, 96 logged edits).
struct HostTextShadow {
    enum Match: Equatable {
        /// The host shows everything the keyboard sent.
        case caughtUp
        /// The host's text is the state from this many edits ago.
        case behind(Int)
        /// Nothing known since a reset point (keyboard just appeared, cursor moved by the keyboard).
        case unknown
        /// The host's text is not any recent state of the keyboard's: a real edit happened.
        case diverged
    }

    static let keepCharacters = 256
    static let compareCharacters = 64
    static let maxEdits = 96
    /// A host that is still behind after this long is treated as changed, not slow.
    static let maxLagSeconds: CFTimeInterval = 1.5

    private enum Edit {
        case insert(Int)
        case delete(Character)
        /// The last characters were swapped for this many others.
        case replace([Character], Int)
    }

    private var expected: [Character]?
    /// Whether `expected` lost its start (it holds only the last `keepCharacters` of a longer text).
    private var truncated = false
    private var after: [Character]?
    private var edits: [Edit] = []
    private var lastEditTime: CFTimeInterval = 0

    var isKnown: Bool { expected != nil }
    var pendingEdits: Int { edits.count }
    var expectedText: String { expected.map { String($0) } ?? "" }

    mutating func reset(before: String?, after: String?) {
        guard let before else { return invalidate() }
        let kept = before.suffix(Self.keepCharacters)
        expected = Array(kept)
        truncated = kept.count < before.count
        self.after = after.map { Array($0.prefix(16)) }
        edits.removeAll(keepingCapacity: true)
    }

    mutating func invalidate() {
        expected = nil
        after = nil
        truncated = false
        edits.removeAll(keepingCapacity: true)
    }

    /// The host showed the latest state: nothing is in flight.
    mutating func hostCaughtUp() {
        edits.removeAll(keepingCapacity: true)
    }

    mutating func didInsert(_ text: String, at now: CFTimeInterval) {
        guard expected != nil, !text.isEmpty else { return }
        expected!.append(contentsOf: text)
        edits.append(.insert(text.count))
        lastEditTime = now
        trim()
    }

    mutating func didDeleteBackward(at now: CFTimeInterval) {
        guard expected != nil else { return }
        guard let removed = expected!.popLast() else {
            // Deleting before the start of what we know: the character is unknown.
            if truncated { invalidate() }
            return
        }
        edits.append(.delete(removed))
        lastEditTime = now
        trim()
    }

    /// The last `count` characters became `text`, in one step (marked words that grew, a dictation's final text).
    mutating func didReplace(last count: Int, with text: String, at now: CFTimeInterval) {
        guard let known = expected else { return }
        guard known.count >= count else { return invalidate() }
        expected = known.dropLast(count) + Array(text)
        edits.append(.replace(Array(known.suffix(count)), text.count))
        lastEditTime = now
        trim()
    }

    private mutating func trim() {
        if edits.count > Self.maxEdits { edits.removeFirst(edits.count - Self.maxEdits) }
        if expected!.count > 2 * Self.keepCharacters {
            expected!.removeFirst(expected!.count - Self.keepCharacters)
            truncated = true
        }
    }

    /// Where the host's `documentContextBeforeInput` (and the start of `documentContextAfterInput`, when given) sits
    /// in the keyboard's recent edits.
    func locate(host: String, after hostAfter: String?, now: CFTimeInterval) -> Match {
        guard var state = expected else { return .unknown }
        // Edits at the cursor never change the text after it: a different one means the cursor moved.
        if let known = after, let hostAfter, !Self.sameStart(Array(hostAfter.prefix(16)), known) {
            return .diverged
        }
        let hostTail = Array(host.suffix(Self.compareCharacters + 1))
        var index = edits.count
        while true {
            if Self.sameTail(hostTail, state) {
                if index == edits.count { return .caughtUp }
                return now - lastEditTime <= Self.maxLagSeconds ? .behind(edits.count - index) : .diverged
            }
            guard index > 0 else { return .diverged }
            index -= 1
            switch edits[index] {
            case .insert(let n):
                guard state.count >= n else { return .diverged }
                state.removeLast(n)
            case .delete(let c):
                state.append(c)
            case .replace(let old, let n):
                guard state.count >= n else { return .diverged }
                state.removeLast(n)
                state.append(contentsOf: old)
            }
        }
    }

    /// Hosts may show a no-break space for a typed space (web views) or a curly apostrophe for a straight one.
    private static func normalized(_ c: Character) -> Character {
        switch c {
        case "\u{00A0}": return " "
        case "’": return "'"
        default: return c
        }
    }

    /// Whether the host's own text ends with `text`, or with at least its last `count` characters when it shows less.
    static func host(_ host: String, endsWith text: String, showing count: Int) -> Bool {
        let expected = Array(text), shown = Array(host.suffix(expected.count))
        guard shown.count >= count else { return false }
        return zip(shown.reversed(), expected.reversed()).allSatisfy { normalized($0) == normalized($1) }
    }

    /// Whether the host's text has `text` anywhere.
    static func host(_ host: String, contains text: String) -> Bool {
        String(host.map { normalized($0) }).contains(String(text.map { normalized($0) }))
    }

    private static func sameStart(_ a: [Character], _ b: [Character]) -> Bool {
        let n = min(a.count, b.count)
        guard a.count == b.count || n == 16 else { return false }
        for i in 0..<n where normalized(a[i]) != normalized(b[i]) { return false }
        return true
    }

    /// Whether the host's tail (at most `compareCharacters + 1` characters) agrees with `state`: the last 64
    /// characters match, or both are shorter and equal, or the shorter one was cut at a line break (hosts often stop
    /// `documentContextBeforeInput` there).
    private static func sameTail(_ host: [Character], _ state: [Character]) -> Bool {
        let n = min(compareCharacters, host.count, state.count)
        var i = 1
        while i <= n {
            if normalized(host[host.count - i]) != normalized(state[state.count - i]) { return false }
            i += 1
        }
        if n == compareCharacters || host.count == state.count { return true }
        let longer = host.count > state.count ? host : state
        return longer[longer.count - n - 1] == "\n"
    }
}

// MARK: - bar (suggestion-bar tools: ••• menu, clipboard, ✨ Fix, writing tools, Scan Text; see BarTools.swift)

extension KeyboardViewModel {
    /// The text before the cursor, as it will be once the host has applied the keyboard's edits.
    var barContextBefore: String { readContextBefore(after: documentContextAfterInputProvider?()) }

    /// The keyboard's dictionary, the user's contacts / learned words (no spell-checker IPC).
    func barIsKnownWord(_ word: String) -> Bool { predictionEngine.isKnownWord(word) }

    /// Telugu in English letters, which no checker of iOS's knows.
    func barTeluguShare(of sentence: String) -> TypingLanguageEngine.TeluguShare { predictionEngine.teluguShare(of: sentence) }
    func barIsTeluguWord(_ word: String) -> Bool { predictionEngine.isTeluguWord(word) }

    /// Inserts text from a bar tool (a clip, scanned lines).
    func barInsert(_ text: String) {
        flushPendingSwipe()
        barReplace(deleting: 0, with: text)
    }

    /// Deletes `count` characters before the cursor (counted after `flushPendingSwipe`, or they would be the wrong ones), then
    /// inserts `text`, and brings the keyboard's state (word
    /// shadow, shift, return key, suggestions) up to date, like a chip tap.
    func barReplace(deleting count: Int, with text: String) {
        let wordsWereUp = voiceWordsAreMarked
        voiceHandEditBegins(.insert)
        // voice: `count` was for the text before the words being dictated; they stand in between now.
        if wordsWereUp, count > 0 { return }
        dismissCleanupUndo()
        lastInternalMutationTime = CACurrentMediaTime()
        lastInsertionAppendedAutoSpace = false
        predictionEngine.clearLastAutocorrect()
        predictionEngine.clearCommittedWords()
        for _ in 0..<count { proxyDeleteBackward() }
        if !text.isEmpty { proxyInsert(text) }
        let contextBefore = readContextBefore()
        activeWordPrefix = predictionEngine.currentWord(before: contextBefore)
        updateAutoCapitalization(contextBefore: contextBefore)
        updateReturnKeyAppearance(hasText: true)
        onGridStateChanged?()
        refreshSuggestionsImmediate(contextBefore: contextBefore)
    }
}

// MARK: - words: My Words, Learn from my fixes, dictation history, Paste Last

extension KeyboardViewModel {
    /// Each appearance: re-read My Words and the learned fixes (the app may have changed them), and let autocorrect
    /// know the words.
    func wordsDidAppear() {
        DictationVocabulary.reload(learnedRecords: words.loadRecords())
        predictionEngine.setVocabularyWords(DictationVocabulary.current.knownWords, written: DictationVocabulary.current.swipeWords)
        words.didAppear()
        words.contextProvider = { [weak self] in
            (self?.documentContextBeforeInputProvider?(), self?.documentContextAfterInputProvider?())
        }
        words.onOfferChanged = { [weak self] in
            guard let self, self.state == .idle else { return }
            self.refreshSuggestionsImmediate()
        }
        words.onLearned = { [weak self] in
            guard let self else { return }
            DictationVocabulary.reload(learnedRecords: self.words.loadRecords())
            self.predictionEngine.setVocabularyWords(DictationVocabulary.current.knownWords, written: DictationVocabulary.current.swipeWords)
        }
    }

    /// The field changed: follow the last dictation for the user's fixes (only while one is followed, never in a
    /// password, code or card field).
    func wordsObserveTextChange(traits: FieldTraits) {
        if keepsNothing {
            words.tracker.reset()
            return
        }
        guard words.tracker.isTracking else { return }
        let before = documentContextBeforeInputProvider?()
        let after = documentContextAfterInputProvider?()
        guard before != nil || after != nil else { return }
        let fromKeys = CACurrentMediaTime() - lastInternalMutationTime < 0.5
        words.observe(before: before, after: after, hasText: hasTextProvider?() ?? traits.hasText, fromKeys: fromKeys,
                      isPrivate: false)
    }

    /// A dictation was inserted (`insertDictatedTranscript`): history, learning, and the check that it landed.
    func wordsDidInsert(_ inserted: String, before: String) {
        words.didInsert(inserted, body: inserted, before: before, after: documentContextAfterInputProvider?(),
                        isPrivate: keepsNothing)
    }

    func wordsKeyboardWillHide() {
        words.keyboardWillHide()
    }

    #if DEBUG
    /// App Group key, Debug builds only: with the fake dictation session (`debugSyntheticDictationKey`) and its
    /// caption (`debug.syntheticCaption`), ✓ inserts the caption the way a finished dictation is inserted (My Words,
    /// history, learning; no cleanup, so the text is known). The simulator can't run Apple's speech models.
    static let wordsInsertCaptionKey = "debug.syntheticInsertCaption"
    /// With this too, the caption takes the whole way of a real dictation, with the cleanup in use (e.g. a provider played by
    /// `diagnostics.ownKeyServer`).
    static let wordsCleanCaptionKey = "debug.syntheticCleanup"

    /// With `wordsInsertCaptionKey` set, the mic starts the fake session again (instead of the microphone, which
    /// the simulator lacks), so dictation after dictation can be tested in one field.
    func wordsStartSyntheticDictationIfAsked() -> Bool {
        guard AppGroupConfig.defaults.bool(forKey: Self.wordsInsertCaptionKey), startSyntheticDictationIfRequested() else {
            return false
        }
        partialText = AppGroupConfig.defaults.string(forKey: "debug.syntheticCaption") ?? ""
        return true
    }

    func wordsInsertSyntheticCaption() {
        guard AppGroupConfig.defaults.bool(forKey: Self.wordsInsertCaptionKey),
              let caption = AppGroupConfig.defaults.string(forKey: "debug.syntheticCaption"), !caption.isEmpty else { return }
        if AppGroupConfig.defaults.bool(forKey: Self.wordsCleanCaptionKey) {
            dictationIsPrivate = keepsNothing
            activePostProcessor = makePostProcessor()
            activePostProcessor?.prepare()
            state = .transcribing
            finishDictation(with: caption)
            return
        }
        let formatted = DictationTextFormatter.applySpokenCommands(caption)
        insertDictatedTranscript(words.prepare(formatted))
    }
    #endif

    /// Called on every bar refresh (from `withSmartChips`, outside password fields): follows the last dictation for
    /// edits made with Aere's keys (the text the refresh just read, so no extra round trip unless one is followed),
    /// and returns the "Last Dictation" chip, if any.
    func wordsBarRefreshed(contextBefore: String?) -> TextSuggestion? {
        // No context at all is a keyboard going away (or a host that shows nothing), not an emptied field: the
        // refresh reads a missing context as "", so ask again only then.
        if words.tracker.isTracking, !keepsNothing, let contextBefore,
           !contextBefore.isEmpty || documentContextBeforeInputProvider?() != nil {
            let after = documentContextAfterInputProvider?()
            words.observe(before: contextBefore, after: after,
                          hasText: !(contextBefore ?? "").isEmpty || !(after ?? "").isEmpty, fromKeys: true, isPrivate: false)
        }
        return wordsPasteLastChip(contextBefore: contextBefore)
    }

    /// Source for the bar's chips: "Last Dictation" when the last dictation didn't reach the field, or in an empty
    /// field within 2 minutes of a dictation made elsewhere.
    func wordsPasteLastChip(contextBefore: String?) -> TextSuggestion? {
        guard state == .idle, !isPrivacyMode, hasFullAccess, cleanupUndo == nil, heldChip == nil else { return nil }
        let before = contextBefore ?? ""
        let after = before.isEmpty ? documentContextAfterInputProvider?() : nil
        guard let text = words.pasteOffer(before: before, after: after) else { return nil }
        let insertion = Self.composeDictationInsertion(text, framing: .init(), context: before)
        return TextSuggestion(text: "Last Dictation", kind: .chip(.insert(insertion, replacing: 0, trailingSpace: false)),
                              systemImage: "clock.arrow.circlepath")
    }

    /// Entries for the ••• menu: "Paste Last Dictation" whenever there is one (history, or this session's).
    func wordsMoreMenuEntries() -> [WordsMoreMenuEntry] {
        guard state == .idle, !isPrivacyMode, hasFullAccess, words.lastDictationText != nil else { return [] }
        return [WordsMoreMenuEntry(id: "words.pasteLastDictation", title: "Paste Last Dictation",
                                   systemImage: "clock.arrow.circlepath", isOn: nil,
                                   perform: { [weak self] in self?.wordsPasteLastDictation() })]
    }

    /// Inserts the last dictation again, spaced and cased for where the cursor is.
    func wordsPasteLastDictation() {
        guard state == .idle, !isPrivacyMode, let text = words.lastDictationText else { return }
        feedback.playKeyTap()
        dismissCleanupUndo()
        let context = documentContextBeforeInputProvider?() ?? ""
        let insertion = Self.composeDictationInsertion(text, framing: .init(), context: context)
        guard !insertion.isEmpty else { return }
        lastInternalMutationTime = CACurrentMediaTime()
        proxyInsert(insertion)
        words.markPasted()
        KeyboardEventChannel.post(.pastedLastDictation) // lesson event: the ••• menu's Paste Last Dictation
        updateAutoCapitalization()
        updateReturnKeyAppearance(hasText: true)
        onGridStateChanged?()
        refreshSuggestionsImmediate()
    }
}
