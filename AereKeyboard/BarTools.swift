import SwiftUI
import UIKit

// The suggestion bar's tools: the ••• menu (on every iPhone now, not only unfolded), the clipboard panel, ✨ Fix and
// the writing tools, and Scan Text. The panels replace the keys (like the emoji keyboard); the bar stays above them.

// MARK: - ••• menu entries

/// One tile in the ••• menu. Features add tiles by appending entries in `KeyboardViewModel.moreMenuEntries()`.
struct MoreMenuEntry: Identifiable {
    /// Also the accessibility identifier suffix: `keyboard.more.<id>`.
    let id: String
    let title: String
    let systemImage: String
    /// On / off for a toggle tile (drawn highlighted when on); nil for an action.
    var isOn: Bool?
    /// Dimmed with `note` ("Needs Full Access") when it can't be used here.
    var isEnabled = true
    var note: String?
    let perform: () -> Void
}

// MARK: - Panels

enum BarPanel: Equatable {
    case menu, clipboard, writingTools, scanText

    /// How much taller than the letters keyboard the panel makes the keyboard.
    var extraHeight: CGFloat {
        switch self {
        case .menu, .clipboard: return 0
        case .writingTools: return 72
        case .scanText: return 44
        }
    }

    var title: String {
        switch self {
        case .menu: return "More"
        case .clipboard: return "Clipboard"
        case .writingTools: return "Writing Tools"
        case .scanText: return "Scan Text"
        }
    }
}

enum ScanPhase: Equatable {
    case idle, picking, reading
    case results(ScannedText)
    case message(String)
}

/// How the Clipboard panel shares its height (`KeyboardLayoutMetrics.gridHeight`): the header, the clips and, when they
/// don't fit on one page, the page arrows.
struct ClipPanelLayout: Equatable {
    static let topPadding: CGFloat = 2
    static let bottomPadding: CGFloat = 8
    static let spacing: CGFloat = 6
    static let headerHeight: CGFloat = 30
    static let pagerHeight: CGFloat = 28
    static let maxPerPage = 3
    static let fullRowHeight: CGFloat = 44
    /// Two lines of a clip fit, and a finger still hits it.
    static let minRowHeight: CGFloat = 36

    let perPage: Int
    let rowHeight: CGFloat
    let pages: Int
    var hasPager: Bool { pages > 1 }

    /// Up to three clips are one page of full rows, where those fit. Otherwise the arrows show: the rows get lower to make
    /// room for them, and where they would get too low (landscape) a page has fewer.
    init(count: Int, panelHeight: CGFloat) {
        let onePage = Self.topPadding + Self.headerHeight + Self.bottomPadding + CGFloat(count) * (Self.spacing + Self.fullRowHeight)
        guard count > Self.maxPerPage || onePage > panelHeight else {
            (perPage, rowHeight, pages) = (Self.maxPerPage, Self.fullRowHeight, 1)
            return
        }
        let room = panelHeight - Self.topPadding - Self.headerHeight - Self.pagerHeight - Self.bottomPadding - 2 * Self.spacing
        func height(_ rows: Int) -> CGFloat {
            let share = (room - CGFloat(rows - 1) * Self.spacing) / CGFloat(rows)
            return min(Self.fullRowHeight, (share * 2).rounded(.down) / 2)
        }
        let rows = (1...Self.maxPerPage).last { height($0) >= Self.minRowHeight } ?? 1
        perPage = rows
        rowHeight = max(Self.minRowHeight, height(rows))
        pages = (count + rows - 1) / rows
    }
}

/// State of the bar tools, owned by the view model (`KeyboardViewModel.barTools`). The controller shows and hides
/// the panel view from `onPanelChange`.
@MainActor
final class BarToolsState: ObservableObject {
    @Published var panel: BarPanel? {
        didSet {
            guard oldValue != panel else { return }
            if oldValue == .writingTools { cancelWritingTool() }
            if oldValue == .clipboard { clips = []; clipsLoad = .waiting } // not kept in memory behind the keys
            onPanelChange?(panel)
        }
    }
    var onPanelChange: ((BarPanel?) -> Void)?

    // Host hooks (set by the controller).
    /// The host's selected text (`UITextDocumentProxy.selectedText`).
    var selectedTextProvider: (() -> String?)?
    /// Presents the photo picker (the controller owns the presentation and the keyboard height).
    var presentPhotoScanHandler: (() -> Void)?
    /// The field doesn't want grammar checking (`grammarCheckingType == .no`, iOS 27).
    var grammarCheckingDeclined = false

    // MARK: Clipboard
    /// The clips, read and changed off the main thread. Tests use their own.
    var clipFiles = ClipFiles.shared
    /// What the open panel shows (empty while it is closed).
    @Published private(set) var clips: [ClipItem] = []
    enum ClipsLoad {
        /// The files haven't been read yet for the open panel.
        case waiting
        case loaded
        /// They can't be read: the iPhone is locked.
        case locked
    }
    @Published private(set) var clipsLoad = ClipsLoad.waiting
    @Published var clipPage = 0
    /// The height the panel has (it changes when the iPhone is turned).
    var panelHeight: () -> CGFloat = { .greatestFiniteMagnitude }
    /// What the user last pasted through Aere, this session only (in memory), so the panel can offer to pin it.
    @Published var recentPaste: String?
    /// The pasteboard's current item is marked secret (concealed / transient): never kept, never previewed.
    var clipboardConcealed = false
    /// The last copy Aere itself made (Copy / Cut), so the fresh-copy chip can show its start.
    var ownCopy: (changeCount: Int, text: String)?

    /// Makes a change to the clips (or none) and shows the result in the panel, if it is still open. `then` learns whether
    /// the change was kept.
    func updateClips(_ change: @escaping (ClipboardHistoryStore) -> Bool = { _ in true }, then: ((Bool) -> Void)? = nil) {
        clipFiles.run({ store in
            let isKept = change(store)
            return (isKept, store.isReadable, store.sortedItems)
        }, then: { [weak self] isKept, isReadable, items in
            guard let self else { return }
            then?(isKept)
            guard self.panel == .clipboard else { return }
            self.clips = items
            self.clipsLoad = isReadable ? .loaded : .locked
            self.clipPage = min(self.clipPage, ClipPanelLayout(count: items.count, panelHeight: self.panelHeight()).pages - 1)
        })
    }

    /// A copy was saved while the keyboard is up.
    func reloadOpenClipboard() {
        if panel == .clipboard { updateClips() }
    }

    static let scanLinesPerPage = 4

    func pageCount(_ count: Int, perPage: Int) -> Int { max(1, (count + perPage - 1) / perPage) }

    // MARK: ✨ Fix
    var proofreadOffer: ProofreadOffer?
    /// The last finished sentence the cheap check looked at (it runs once per sentence).
    var checkedSentence: String?
    #if DEBUG
    /// The last sentence the diagnostic log said ✨ Fix wasn't allowed for (one line per sentence).
    var lastBlockedLogSentence: String?
    #endif
    var proofreadCheckTask: Task<Void, Never>?
    var fixTask: Task<Void, Never>?
    lazy var checker = UITextChecker()
    lazy var checkerLanguage: String = {
        let available = UITextChecker.availableLanguages
        let preferred = Locale.preferredLanguages.first ?? "en_US"
        if available.contains(preferred) { return preferred }
        let prefix = String(preferred.split(separator: "-").first ?? "en")
        return available.first { $0.hasPrefix(prefix) } ?? available.first ?? "en_US"
    }()
    /// Apple Intelligence's availability, asked at most every 30 s (the bar checks on every refresh).
    private var modelAvailability: (value: Bool, at: CFTimeInterval)?
    func modelAvailable(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        if let cached = modelAvailability, now - cached.at < 30 { return cached.value }
        let value = WritingToolsEngine.isAvailable
        modelAvailability = (value, now)
        return value
    }

    /// What the last Fix / writing tool replaced (Undo in the bar notice).
    var lastReplacement: TextReplacementRecord?

    // MARK: Writing tools
    @Published var writingTarget: RewriteTarget?
    @Published var writingTool: WritingTool?
    @Published var writingResult: String?
    @Published var writingMessage: String?
    @Published var writingBusy = false
    private var writingTask: Task<Void, Never>?
    private var writingGeneration = 0

    func startWritingTask(_ tool: WritingTool, run: @escaping (Int) async -> Void) {
        writingTask?.cancel()
        writingGeneration += 1
        let generation = writingGeneration
        writingTool = tool
        writingResult = nil
        writingMessage = nil
        writingBusy = true
        writingTask = Task { await run(generation) }
    }

    func isCurrentWriting(_ generation: Int) -> Bool { generation == writingGeneration && !Task.isCancelled }

    func cancelWritingTool() {
        writingTask?.cancel()
        writingTask = nil
        writingGeneration += 1
        writingBusy = false
    }

    // MARK: Scan Text
    @Published var scanPhase: ScanPhase = .idle
    @Published var scanSelected: Set<Int> = []
    @Published var scanPage = 0
}

// MARK: - Actions (view model)

extension KeyboardViewModel {
    /// The tiles of the ••• menu, in order. **Other features add their entries here** (e.g. the keys agent's
    /// Editing panel, One-handed and Incognito), each as a `MoreMenuEntry`.
    func moreMenuEntries() -> [MoreMenuEntry] {
        var entries: [MoreMenuEntry] = []
        if layoutMetrics.isWide {
            // Split / Full set the choice for the way the unfolded display is turned now (`setSplitKeyboard`).
            entries.append(MoreMenuEntry(id: "split", title: "Split", systemImage: "rectangle.split.2x1",
                                         isOn: splitKeyboardEnabled) { [weak self] in self?.setSplitKeyboard(true) })
            entries.append(MoreMenuEntry(id: "full", title: "Full", systemImage: "rectangle",
                                         isOn: !splitKeyboardEnabled) { [weak self] in self?.setSplitKeyboard(false) })
        }
        entries.append(MoreMenuEntry(id: "numberRow", title: "1–0 Row", systemImage: "textformat.123",
                                     isOn: showNumberRow) { [weak self] in
            self?.closeBarPanel()
            self?.toggleNumberRow()
        })
        if !isPrivacyMode {
            if AppGroupConfig.clipboardChipEnabled || AppGroupConfig.clipboardHistoryEnabled {
                entries.append(MoreMenuEntry(id: "clipboard", title: "Clipboard", systemImage: "doc.on.clipboard",
                                             isEnabled: hasFullAccess, note: hasFullAccess ? nil : "Needs Full Access") { [weak self] in
                    self?.openClipboardPanel()
                })
            }
            if AppGroupConfig.proofreadEnabled {
                let available = WritingToolsEngine.isAvailable && hasFullAccess
                let note = !hasFullAccess ? "Needs Full Access" : (available ? nil : "Needs Apple Intelligence")
                entries.append(MoreMenuEntry(id: "writingTools", title: "Writing Tools", systemImage: "wand.and.stars",
                                             isEnabled: available, note: note) { [weak self] in
                    self?.openWritingTools()
                })
            }
            if AppGroupConfig.scanTextEnabled, PhotoTextScanner.isSupported {
                entries.append(MoreMenuEntry(id: "scanText", title: "Scan Text", systemImage: "text.viewfinder") { [weak self] in
                    self?.startPhotoScan()
                })
            }
        }
        // A held dictation (stopped mid-way, or from the Aere app): Paste Dictation, also after the bar's chip went.
        if let held = heldMenuChip, state == .idle, !isPrivacyMode {
            let ready = held.phase == .ready
            entries.append(MoreMenuEntry(id: "held.pasteDictation", title: "Paste Dictation", systemImage: "waveform",
                                         isEnabled: ready, note: ready ? nil : "Transcribing…") { [weak self] in
                self?.closeBarPanel()
                self?.pasteRecoverableDictation()
            })
        }
        // words: Paste Last Dictation (an action), when there is one.
        for entry in wordsMoreMenuEntries() {
            entries.append(MoreMenuEntry(id: entry.id, title: entry.title, systemImage: entry.systemImage, isOn: entry.isOn) { [weak self] in
                self?.closeBarPanel()
                entry.perform()
            })
        }
        // keys: Edit, One-Handed (narrow layouts only) and Incognito. Each `perform` closes the menu itself.
        for entry in keysMoreMenuEntries() where !(isPrivacyMode && entry.id == "keys.incognito") { // private fields already learn nothing
            entries.append(MoreMenuEntry(id: entry.id, title: entry.title, systemImage: entry.systemImage,
                                         isOn: entry.isOn, perform: entry.perform))
        }
        return entries
    }

    func openBarPanel(_ panel: BarPanel) {
        feedback.playModifierTap()
        if isShowingMoreMenu { isShowingMoreMenu = false }
        barTools.panel = panel
    }

    func closeBarPanel() {
        if isShowingMoreMenu { isShowingMoreMenu = false }
        if barTools.panel != nil { barTools.panel = nil }
    }

    /// The ••• button: opens the menu, or closes whatever panel is open.
    func toggleBarMenu() {
        feedback.playModifierTap()
        if barTools.panel != nil {
            closeBarPanel()
        } else {
            syncHeldDictationChips()
            isShowingMoreMenu = true
        }
    }

    // MARK: Clipboard

    func openClipboardPanel() {
        barTools.clipPage = 0
        barTools.panelHeight = { [weak self] in self?.layoutMetrics.gridHeight ?? 0 }
        openBarPanel(.clipboard)
        barTools.updateClips()
    }

    func insertClip(_ id: UUID) {
        guard let item = barTools.clips.first(where: { $0.id == id }) else { return }
        feedback.playKeyTap()
        closeBarPanel()
        barInsert(item.text)
    }

    func insertRecentPaste() {
        guard let text = barTools.recentPaste else { return }
        feedback.playKeyTap()
        closeBarPanel()
        barInsert(text)
    }

    func setClipPinned(_ id: UUID, _ pinned: Bool) {
        feedback.playModifierTap()
        guard let clip = barTools.clips.first(where: { $0.id == id }) else { return }
        barTools.updateClips { $0.setPinned(clip, pinned) }
    }

    func pinRecentPaste() {
        guard let text = barTools.recentPaste, hasFullAccess, AppGroupConfig.clipboardHistoryEnabled else { return }
        feedback.playModifierTap()
        // It stays the "just pasted" row until it really is a pinned clip.
        barTools.updateClips({ $0.record(text, pinned: true) }, then: { [weak self] isKept in
            guard let tools = self?.barTools, isKept, tools.recentPaste == text else { return }
            tools.recentPaste = nil
        })
    }

    func deleteClip(_ id: UUID) {
        feedback.playModifierTap()
        // Pasted a moment ago too: it doesn't stay as the "just pasted" row.
        if let recent = barTools.recentPaste, barTools.clips.contains(where: { $0.id == id && $0.text == recent }) {
            barTools.recentPaste = nil
        }
        barTools.updateClips { $0.remove(id) }
    }

    /// "Clear": the unpinned clips (pinned ones stay until unpinned).
    func clearUnpinnedClips() {
        feedback.playModifierTap()
        barTools.recentPaste = nil
        barTools.updateClips { $0.removeUnpinned() }
    }

    /// Aere copied `text` itself (Copy / Cut): it goes in the clipboard panel (unpinned, an hour) unless the field
    /// is a password / code field (or may be: `FieldTraits.isBlank`) or the panel is off.
    func barNoteOwnCopy(_ text: String) {
        guard hasFullAccess, !isPrivacyMode, !fieldTraits.isBlank, AppGroupConfig.clipboardHistoryEnabled else { return }
        let isIncognito = self.isIncognito
        barTools.clipFiles.run { $0.record(text, isIncognito: isIncognito) }
    }

    /// The user pasted `text` through a 📋 chip: kept in memory so the clipboard panel can offer to pin it. A copy
    /// marked secret (a password manager's) is never kept.
    func barNotePasted(_ text: String) {
        guard !barTools.clipboardConcealed, !isPrivacyMode, !fieldTraits.isBlank, text.count <= ClipboardHistoryStore.maxLength else { return }
        barTools.recentPaste = text
    }

    // MARK: Scan Text

    func startPhotoScan() {
        closeBarPanel()
        barTools.scanPhase = .picking
        barTools.scanSelected = []
        barTools.scanPage = 0
        barTools.presentPhotoScanHandler?()
    }

    /// The scanner's answer (nil: cancelled).
    func photoScanFinished(_ result: Result<ScannedText, PhotoTextScanError>?) {
        guard let result else {
            barTools.scanPhase = .idle
            if barTools.panel == .scanText { closeBarPanel() }
            return
        }
        switch result {
        case .success(let scanned):
            barTools.scanPhase = .results(scanned)
            barTools.scanSelected = []
            barTools.scanPage = 0
        case .failure(.nothingFound):
            barTools.scanPhase = .message("No text found in this photo.")
        case .failure(.unsupported):
            barTools.scanPhase = .message("This iPhone can't read text from photos.")
        case .failure(.unreadable):
            barTools.scanPhase = .message("Couldn't open that photo.")
        }
        if barTools.panel != .scanText { openBarPanel(.scanText) }
    }

    func photoScanReading() {
        barTools.scanPhase = .reading
        if barTools.panel != .scanText { barTools.panel = .scanText }
    }

    func toggleScanLine(_ index: Int) {
        feedback.playKeyTap()
        if barTools.scanSelected.contains(index) {
            barTools.scanSelected.remove(index)
        } else {
            barTools.scanSelected.insert(index)
        }
    }

    /// Inserts the chosen lines (all of them with `all`), in the photo's order.
    func insertScannedLines(all: Bool) {
        guard case .results(let scanned) = barTools.scanPhase else { return }
        let lines = scanned.all
        let chosen = all ? lines : lines.indices.filter { barTools.scanSelected.contains($0) }.map { lines[$0] }
        let text = ScannedText.insertion(chosen)
        guard !text.isEmpty else { return }
        feedback.playKeyTap()
        closeBarPanel()
        barTools.scanPhase = .idle
        let before = barContextBefore
        let needsSpace = !(before.isEmpty || before.hasSuffix(" ") || before.hasSuffix("\n"))
        barInsert((needsSpace ? " " : "") + text)
        KeyboardEventChannel.post(.photoTextInserted) // lesson event
    }

    // MARK: ✨ Fix

    /// Called on every bar refresh (from `withSmartChips`): starts the cheap check when a sentence was just finished,
    /// and puts "✨ Fix" in the first slot while the sentence it found problems in is still the last thing typed.
    func barDecorate(_ suggestions: [TextSuggestion], contextBefore: String) -> [TextSuggestion] {
        guard proofreadAllowed else {
            barTools.proofreadOffer = nil
            #if DEBUG
            logProofreadNotAllowed(contextBefore: contextBefore)
            #endif
            return suggestions
        }
        if let offer = barTools.proofreadOffer {
            // A space or return typed after the sentence keeps the chip (with the new trailing for the replacement).
            barTools.proofreadOffer = offer.updated(contextBefore: contextBefore)
        }
        if barTools.proofreadOffer == nil, let ended = SentenceFinder.endedSentence(in: contextBefore),
           ended.text != barTools.checkedSentence {
            scheduleProofreadCheck(ended)
        }
        guard let offer = barTools.proofreadOffer else { return suggestions }
        let chip = TextSuggestion(chip: .proofread, label: offer.isFixing ? "Fixing…" : "Fix", systemImage: "sparkles")
        var result = suggestions.filter { if case .chip(.proofread) = $0.kind { return false } else { return true } }
        result.insert(chip, at: 0)
        if result.count > 3 {
            if let auto = result.firstIndex(where: { $0.kind == .autocorrect }), auto >= 3 { result[2] = result[auto] }
            result = Array(result.prefix(3))
        }
        return result
    }

    /// ✨ Fix shows only with the setting on, Apple Intelligence ready, outside password fields and where the field
    /// didn't turn grammar checking off. Like the dictation cleanup it needs Full Access (whether a keyboard without
    /// it may reach the model's daemon isn't documented).
    var proofreadAllowed: Bool {
        AppGroupConfig.proofreadEnabled && hasFullAccess && !isPrivacyMode && !barTools.grammarCheckingDeclined
            && state == .idle && barTools.modelAvailable()
    }

    private func scheduleProofreadCheck(_ target: RewriteTarget) {
        barTools.checkedSentence = target.text
        barTools.proofreadCheckTask?.cancel()
        barTools.proofreadCheckTask = Task { [weak self] in
            // A short pause: a fast typist's next word cancels it, and the check never sits on a keystroke.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled else { return }
            let tools = self.barTools
            // Every check below knows English only: a Telugu sentence is never offered, and a mixed one only for its English.
            let telugu = self.barTeluguShare(of: target.text)
            guard telugu != .most else { return }
            let known: (String) -> Bool = { [weak self] in self?.barIsKnownWord($0) ?? false }
            let precheck = ProofreadPrecheck.issueCount(in: target.text, spellCheck: {
                ProofreadPrecheck.misspelledWords($0, checker: tools.checker, language: tools.checkerLanguage)
            }, isKnownWord: known, isForeign: { [weak self] in telugu == .part && self?.barIsTeluguWord($0) == true })
            // iOS's grammar checker is asked too, but ✨ Fix never depends on it (it may not answer at all).
            let grammar = telugu == .part ? 0 : await Self.grammarIssueCount(target.text, checker: tools.checker)
            let issues = precheck + grammar
            guard !Task.isCancelled else { return }
            // Spaces typed after the period during the check are fine: the offer takes the trailing typed by now.
            let offer = ProofreadOffer(target: target, issues: issues).updated(contextBefore: self.barContextBefore)
            #if DEBUG
            let words = SentenceFinder.wordCount(target.text)
            if issues == 0 {
                AppGroupConfig.appendLog("Keyboard", "[Fix] not offered: 0 issues in a \(words)-word sentence (precheck 0, grammar checker 0)")
            } else if !self.proofreadAllowed {
                AppGroupConfig.appendLog("Keyboard", "[Fix] not offered: \(self.proofreadBlockers.joined(separator: ", ")) (after the check)")
            } else if offer == nil {
                AppGroupConfig.appendLog("Keyboard", "[Fix] not offered: the sentence changed during the check")
            } else {
                AppGroupConfig.appendLog("Keyboard", "[Fix] offered: \(issues) issues in a \(words)-word sentence (precheck \(precheck), grammar checker \(grammar))")
            }
            #endif
            guard issues > 0, self.proofreadAllowed, let offer else { return }
            tools.proofreadOffer = offer
            self.refreshSuggestionsImmediate()
        }
    }

    #if DEBUG
    /// Why ✨ Fix can't show right now (Debug diagnostics; empty when it can).
    var proofreadBlockers: [String] {
        var reasons: [String] = []
        if !AppGroupConfig.proofreadEnabled { reasons.append("setting off") }
        if !hasFullAccess { reasons.append("no Full Access") }
        if isPrivacyMode { reasons.append("password / private field") }
        if barTools.grammarCheckingDeclined { reasons.append("field set grammarCheckingType = .no") }
        if state != .idle { reasons.append("dictation state \(state)") }
        if !barTools.modelAvailable() { reasons.append("Apple Intelligence \(DictationCleaner.availability)") }
        return reasons
    }

    /// Debug diagnostic log: one line per newly finished sentence saying which gate kept ✨ Fix away (no text logged).
    private func logProofreadNotAllowed(contextBefore: String) {
        guard let ended = SentenceFinder.endedSentence(in: contextBefore), ended.text != barTools.checkedSentence else { return }
        guard ended.text != barTools.lastBlockedLogSentence else { return }
        barTools.lastBlockedLogSentence = ended.text // once per sentence
        AppGroupConfig.appendLog("Keyboard", "[Fix] not offered: \(proofreadBlockers.joined(separator: ", "))")
    }
    #endif

    /// iOS 27's grammar checker (it returned nothing in the simulator; a device may answer). At most a second.
    private static func grammarIssueCount(_ sentence: String, checker: UITextChecker) async -> Int {
        guard #available(iOS 27.0, *) else { return 0 }
        return await withCheckedContinuation { continuation in
            let once = OnceFlag()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                if once.take() { continuation.resume(returning: 0) }
            }
            checker.requestGrammarChecking(of: sentence, range: NSRange(location: 0, length: (sentence as NSString).length),
                                           waitForAllResults: false) { results in
                if once.take() { continuation.resume(returning: results.count) }
            }
        }
    }

    /// Tap on "✨ Fix": Apple Intelligence proofreads the sentence, which is replaced in the field (Undo in the bar).
    func runProofreadFix() {
        guard var offer = barTools.proofreadOffer, !offer.isFixing else { return }
        offer.isFixing = true
        barTools.proofreadOffer = offer
        refreshSuggestionsImmediate()
        barTools.fixTask?.cancel()
        let target = offer.target
        barTools.fixTask = Task { [weak self] in
            let fixed = try? await withBarTimeout(seconds: 8) {
                try await WritingToolsEngine.run(.proofread, on: target.text)
            }
            guard let self, !Task.isCancelled else { return }
            self.barTools.proofreadOffer = nil
            guard let fixed else {
                self.showBarNotice(BarNotice(message: "Couldn't check that sentence right now"))
                self.refreshSuggestionsImmediate()
                return
            }
            if fixed == target.text {
                self.showBarNotice(BarNotice(message: "No changes needed"))
                self.refreshSuggestionsImmediate()
                return
            }
            if self.applyRewrite(target, with: fixed, notice: "Fixed") {
                KeyboardEventChannel.post(.proofreadApplied) // lesson event
            }
        }
    }

    /// Replaces `target` (the sentence before the cursor, or the selection) with `text`, if the field still has it.
    @discardableResult
    func applyRewrite(_ target: RewriteTarget, with text: String, notice: String) -> Bool {
        flushPendingSwipe() // the model's answer can come at any time
        voiceHandEditBegins(.insert) // voice: words being dictated count as text now, so a target before them has changed
        switch target.source {
        case .sentence:
            guard barContextBefore.hasSuffix(target.text + target.trailing) else {
                showBarNotice(BarNotice(message: "The text changed, so nothing was replaced"))
                return false
            }
            barReplace(deleting: (target.text + target.trailing).count, with: text + target.trailing)
        case .selection:
            guard barTools.selectedTextProvider?() == target.text else {
                showBarNotice(BarNotice(message: "The selection changed, so nothing was replaced"))
                return false
            }
            barReplace(deleting: 0, with: text) // inserting replaces the host's selection
        }
        barTools.lastReplacement = TextReplacementRecord(original: target.text, replacement: text,
                                                         trailing: target.source == .sentence ? target.trailing : "",
                                                         source: target.source)
        barTools.checkedSentence = SentenceFinder.endedSentence(in: barContextBefore)?.text
        showBarNotice(BarNotice(message: notice, actionTitle: "Undo", action: .undoReplacement))
        return true
    }

    /// Undo in the "Fixed · Undo" notice: puts the original text back.
    func undoBarReplacement() {
        guard let record = barTools.lastReplacement else { return }
        barTools.lastReplacement = nil
        voiceHandEditBegins(.insert)
        guard record.canUndo(contextBefore: barContextBefore) else { return }
        feedback.playKeyTap()
        barTools.checkedSentence = record.original // don't offer Fix again for the sentence just restored
        barReplace(deleting: (record.replacement + record.trailing).count, with: record.original + record.trailing)
    }

    // MARK: Writing tools

    func openWritingTools() {
        let selected = barTools.selectedTextProvider?() ?? ""
        if !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            barTools.writingTarget = RewriteTarget(text: selected, source: .selection)
        } else {
            barTools.writingTarget = SentenceFinder.currentSentence(in: barContextBefore)
        }
        barTools.writingTool = nil
        barTools.writingResult = nil
        barTools.writingMessage = nil
        barTools.writingBusy = false
        openBarPanel(.writingTools)
    }

    /// Runs `tool` on the panel's text; tapping another tool cancels this one.
    func runWritingTool(_ tool: WritingTool) {
        guard let target = barTools.writingTarget else { return }
        feedback.playKeyTap()
        let tools = barTools
        tools.startWritingTask(tool) { generation in
            do {
                let result = try await withBarTimeout(seconds: 12) { try await WritingToolsEngine.run(tool, on: target.text) }
                guard tools.isCurrentWriting(generation) else { return }
                tools.writingResult = result
                tools.writingMessage = result == target.text ? "No changes needed." : nil
            } catch {
                guard tools.isCurrentWriting(generation) else { return }
                tools.writingMessage = (error as? WritingToolsError) == .unavailable
                    ? "Apple Intelligence isn't available right now."
                    : "Couldn't do that one. Try another."
            }
            tools.writingBusy = false
        }
    }

    /// "Use this": replaces the text in the field and closes the panel (Undo in the bar).
    func useWritingResult() {
        guard let target = barTools.writingTarget, let result = barTools.writingResult, result != target.text else { return }
        feedback.playKeyTap()
        closeBarPanel()
        if applyRewrite(target, with: result, notice: "Replaced"), let tool = barTools.writingTool {
            KeyboardEventChannel.post(.proofreadApplied, detail: tool.rawValue) // lesson event (A8 writing tools)
        }
    }
}

/// Resumes a continuation once, whichever of two callbacks comes first.
private final class OnceFlag: @unchecked Sendable {
    private var taken = false
    private let lock = NSLock()
    func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if taken { return false }
        taken = true
        return true
    }
}

/// `operation`, or `WritingToolsError.timedOut` after `seconds`.
func withBarTimeout<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw WritingToolsError.timedOut
        }
        guard let first = try await group.next() else { throw WritingToolsError.timedOut }
        group.cancelAll()
        return first
    }
}

// MARK: - Panel view

/// The panel that replaces the keys: the ••• menu, the clipboard, writing tools or scanned lines. Hand-drawn like the
/// dictation bar (InkPanelControls.swift): rough key-face cards with ink outlines, a hatched shadow under the ••• tiles
/// and the main action, red scribble for what's on. SwiftUI buttons on filled faces (touches reach filled pixels; see
/// `KeyboardTouchSurface`), and pages instead of scrolling (UIKit's deceleration stalls in keyboards on a device, see
/// `EmojiMomentumScroller`).
struct BarPanelView: View {
    @ObservedObject var viewModel: KeyboardViewModel
    @ObservedObject var tools: BarToolsState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.keyboardLook) private var look

    private var isDark: Bool { colorScheme == .dark }
    private var ink: InkBarColors { InkBarColors(dark: isDark, look: look) }
    private var keyText: Color { ink.ink }
    private var secondaryText: Color { ink.secondary }

    private var sidePad: CGFloat { max(8, viewModel.layoutMetrics.sideMargin) }

    /// Panel type: the app's rounded face (`ScribbleKit.bodyFont`).
    private static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    var body: some View {
        VStack(spacing: ClipPanelLayout.spacing) {
            switch tools.panel {
            case .menu: menu
            case .clipboard: clipboard
            case .writingTools: writingTools
            case .scanText: scanText
            case nil: Color.clear
            }
        }
        .systemGlassGroup()
        .padding(.horizontal, sidePad)
        .padding(.top, ClipPanelLayout.topPadding)
        .padding(.bottom, ClipPanelLayout.bottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(keyText)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("keyboard.panel")
        // Dictation (the bar's mic) takes the bar: the keys come back under it.
        .onChange(of: viewModel.state == .idle) { _, idle in
            if !idle { viewModel.closeBarPanel() }
        }
    }

    // MARK: Header

    private func header(_ title: String, trailing: AnyView? = nil) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(Self.font(15, .semibold))
            Spacer(minLength: 4)
            if let trailing { trailing }
            Button { viewModel.closeBarPanel() } label: {
                Color.clear.frame(width: 32, height: 28)
            }
            .buttonStyle(InkCloseButtonStyle(colors: ink))
            .accessibilityLabel("Close")
            .accessibilityIdentifier("keyboard.panel.close")
        }
        .frame(height: ClipPanelLayout.headerHeight)
    }

    private func pill(_ title: String, systemImage: String? = nil, prominent: Bool = false, enabled: Bool = true,
                      identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage { InkIconView(systemName: systemImage, size: 13, lineWidth: 1.5) }
                Text(title).font(Self.font(14, .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
        }
        .buttonStyle(InkButtonStyle(kind: prominent ? .prominent : .card, seed: KeyboardView.inkSeed(identifier),
                                    cornerRadius: 11, shadow: prominent))
        .disabled(!enabled)
        .accessibilityIdentifier(identifier)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(Self.font(14))
            .foregroundStyle(secondaryText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("keyboard.panel.message")
    }

    private func pager(page: Int, count: Int, set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 6) {
            Button { set(max(0, page - 1)) } label: { pagerArrow(left: true) }
                .buttonStyle(InkButtonStyle(kind: .quiet, seed: 111, cornerRadius: nil))
                .disabled(page == 0)
                .accessibilityLabel("Previous page").accessibilityIdentifier("keyboard.panel.previous")
            Text("\(page + 1)/\(count)").font(Self.font(12, .medium)).foregroundStyle(secondaryText)
            Button { set(min(count - 1, page + 1)) } label: { pagerArrow(left: false) }
                .buttonStyle(InkButtonStyle(kind: .quiet, seed: 113, cornerRadius: nil))
                .disabled(page >= count - 1)
                .accessibilityLabel("Next page").accessibilityIdentifier("keyboard.panel.next")
        }
    }

    private func pagerArrow(left: Bool) -> some View {
        KeyboardStroke(drawn: InkChevron(seed: left ? 115 : 117), clean: SmoothLines.chevron, lineWidth: 1.6)
            .frame(width: 5.5, height: 11)
            .scaleEffect(x: left ? -1 : 1, y: 1)
            .frame(width: 30, height: ClipPanelLayout.pagerHeight)
    }

    // MARK: ••• menu

    private var menu: some View {
        let entries = viewModel.moreMenuEntries()
        let columns = viewModel.layoutMetrics.isWide ? 6 : 4
        let rows = stride(from: 0, to: entries.count, by: columns).map { Array(entries[$0..<min(entries.count, $0 + columns)]) }
        return VStack(spacing: 8) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: 8) {
                    ForEach(rows[r]) { entry in tile(entry) }
                    ForEach(0..<(columns - rows[r].count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                }
            }
        }
        .padding(.top, 6)
    }

    private func tile(_ entry: MoreMenuEntry) -> some View {
        let on = entry.isOn == true
        return Button { if entry.isEnabled { entry.perform() } } label: {
            VStack(spacing: 4) {
                InkIconView(systemName: entry.systemImage, size: 22, lineWidth: 1.5)
                Text(entry.title)
                    .font(Self.font(12, .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let note = entry.note {
                    Text(note).font(Self.font(9)).foregroundStyle(secondaryText)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 58)
            .opacity(entry.isEnabled ? 1 : 0.5)
        }
        .buttonStyle(InkButtonStyle(kind: on ? .selected : .card, seed: KeyboardView.inkSeed(entry.id), cornerRadius: 11,
                                    shadow: true))
        .accessibilityLabel(entry.note.map { "\(entry.title), \($0)" } ?? entry.title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("keyboard.more.\(entry.id)")
    }

    // MARK: Clipboard

    private struct ClipRow: Identifiable {
        let id: String
        let text: String
        let pinned: Bool
        let clip: UUID?
    }

    @ViewBuilder
    private var clipboard: some View {
        header("Clipboard", trailing: tools.clips.contains(where: { !$0.pinned }) || tools.recentPaste != nil
               ? AnyView(pill("Clear", identifier: "keyboard.clipboard.clear") { viewModel.clearUnpinnedClips() }) : nil)
        if !viewModel.hasFullAccess {
            message("Turn on Allow Full Access for Aere in Settings to use the clipboard.")
        } else {
            let rows = clipRows
            if rows.isEmpty, tools.clipsLoad == .waiting {
                Spacer(minLength: 0) // a moment, while the files are read
            } else if rows.isEmpty, tools.clipsLoad == .locked {
                message("Unlock your iPhone to see your clips.")
            } else if rows.isEmpty {
                message(AppGroupConfig.clipboardCaptureEnabled
                        ? "What you copy shows here for an hour. Pin a clip to keep it."
                        : AppGroupConfig.clipboardHistoryEnabled
                        ? "Text you copy with Aere's Copy or Cut shows here for an hour. Pin a clip to keep it."
                        : "Clipboard history is off. Turn it on in the Aere app, in Smart Suggestions.")
            } else {
                let layout = ClipPanelLayout(count: rows.count, panelHeight: viewModel.layoutMetrics.gridHeight)
                let page = min(tools.clipPage, layout.pages - 1)
                VStack(spacing: ClipPanelLayout.spacing) {
                    ForEach(rows.dropFirst(page * layout.perPage).prefix(layout.perPage)) { row in
                        clipRow(row, height: layout.rowHeight)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                if layout.hasPager { pager(page: page, count: layout.pages) { tools.clipPage = $0 } }
            }
        }
    }

    private var clipRows: [ClipRow] {
        var rows: [ClipRow] = []
        if let recent = tools.recentPaste, !tools.clips.contains(where: { $0.text == recent }) {
            rows.append(ClipRow(id: "recent", text: recent, pinned: false, clip: nil))
        }
        rows += tools.clips.map { ClipRow(id: $0.id.uuidString, text: $0.text, pinned: $0.pinned, clip: $0.id) }
        return rows
    }

    private func clipRow(_ row: ClipRow, height: CGFloat) -> some View {
        HStack(spacing: 6) {
            Button {
                if let id = row.clip { viewModel.insertClip(id) } else { viewModel.insertRecentPaste() }
            } label: {
                Text(row.text.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 14))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .frame(height: height)
            }
            .buttonStyle(InkButtonStyle(kind: .card, seed: KeyboardView.inkSeed(row.id), cornerRadius: 10))
            .accessibilityLabel("Paste \(row.text)")
            .accessibilityIdentifier("keyboard.clipboard.item")
            if AppGroupConfig.clipboardHistoryEnabled {
                Button {
                    if let id = row.clip { viewModel.setClipPinned(id, !row.pinned) } else { viewModel.pinRecentPaste() }
                } label: {
                    InkIconView(systemName: "pin", size: 16, lineWidth: row.pinned ? 1.7 : 1.4)
                        .foregroundStyle(row.pinned ? ink.accent : keyText)
                        .frame(width: 38, height: height)
                }
                .buttonStyle(InkButtonStyle(kind: row.pinned ? .selected : .quiet, seed: KeyboardView.inkSeed(row.id) &+ 1,
                                            cornerRadius: 10))
                .accessibilityLabel(row.pinned ? "Unpin" : "Pin")
                .accessibilityIdentifier(row.pinned ? "keyboard.clipboard.unpin" : "keyboard.clipboard.pin")
            }
            if let id = row.clip {
                Button { viewModel.deleteClip(id) } label: {
                    InkIconView(systemName: "trash", size: 16, lineWidth: 1.4)
                        .frame(width: 38, height: height)
                }
                .buttonStyle(InkButtonStyle(kind: .quiet, seed: KeyboardView.inkSeed(row.id) &+ 2, cornerRadius: 10))
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("keyboard.clipboard.delete")
            }
        }
    }

    // MARK: Writing tools

    @ViewBuilder
    private var writingTools: some View {
        header("Writing Tools")
        if !WritingToolsEngine.isAvailable {
            message("Writing tools need Apple Intelligence. Turn it on in Settings › Apple Intelligence & Siri.")
        } else if let target = tools.writingTarget {
            Text(target.text)
                .font(.system(size: 13))
                .foregroundStyle(secondaryText)
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("keyboard.writing.target")
            HStack(spacing: 6) {
                ForEach(WritingTool.allCases) { tool in
                    let selected = tools.writingTool == tool
                    Button { viewModel.runWritingTool(tool) } label: {
                        VStack(spacing: 2) {
                            InkIconView(systemName: tool.systemImage, size: 16, lineWidth: 1.35)
                            Text(tool.title).font(Self.font(11, .medium)).lineLimit(1).minimumScaleFactor(0.6)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                    }
                    .buttonStyle(InkButtonStyle(kind: selected ? .selected : .card, seed: KeyboardView.inkSeed(tool.rawValue),
                                                cornerRadius: 10))
                    .accessibilityLabel(tool.title)
                    .accessibilityIdentifier("keyboard.writing.\(tool.rawValue)")
                }
            }
            resultBox(target)
            HStack(spacing: 8) {
                Spacer()
                pill("Use this", systemImage: "checkmark", prominent: true,
                     enabled: tools.writingResult != nil && tools.writingResult != target.text && !tools.writingBusy,
                     identifier: "keyboard.writing.use") { viewModel.useWritingResult() }
            }
        } else {
            message("Type a sentence or select some text, then open Writing Tools.")
        }
    }

    private func resultBox(_ target: RewriteTarget) -> some View {
        Group {
            if tools.writingBusy {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Writing…").font(Self.font(14)).foregroundStyle(secondaryText)
                }
            } else if let note = tools.writingMessage {
                Text(note).font(Self.font(14)).foregroundStyle(secondaryText)
            } else if let result = tools.writingResult {
                Text(result)
                    .font(.system(size: 15))
                    .lineLimit(4)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("keyboard.writing.result")
            } else {
                Text("Pick a style. Nothing changes in your text until you tap Use this.")
                    .font(Self.font(13)).foregroundStyle(secondaryText)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(InkFace(kind: .card, seed: 121, cornerRadius: 10))
    }

    // MARK: Scan Text

    @ViewBuilder
    private var scanText: some View {
        header("Scan Text", trailing: AnyView(pill("Pick Photo", systemImage: "photo", identifier: "keyboard.scan.pick") {
            viewModel.startPhotoScan()
        }))
        switch tools.scanPhase {
        case .idle, .picking:
            message("Choose a photo or screenshot with text in it.")
        case .reading:
            VStack(spacing: 8) {
                ProgressView()
                Text("Reading the photo…").font(Self.font(14)).foregroundStyle(secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .message(let text):
            message(text)
        case .results(let scanned):
            let lines = scanned.all
            let pages = tools.pageCount(lines.count, perPage: BarToolsState.scanLinesPerPage)
            let page = min(tools.scanPage, pages - 1)
            VStack(spacing: 5) {
                ForEach(Array(lines.indices.dropFirst(page * BarToolsState.scanLinesPerPage).prefix(BarToolsState.scanLinesPerPage)), id: \.self) { index in
                    let on = tools.scanSelected.contains(index)
                    Button { viewModel.toggleScanLine(index) } label: {
                        HStack(spacing: 8) {
                            InkTickBox(isOn: on, seed: 131 &+ index, colors: ink)
                            Text(lines[index]).font(.system(size: 14)).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                    }
                    .buttonStyle(InkButtonStyle(kind: on ? .selected : .card, seed: 141 &+ index, cornerRadius: 9))
                    .accessibilityLabel(lines[index])
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("keyboard.scan.line.\(index)")
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if pages > 1 { pager(page: page, count: pages) { tools.scanPage = $0 } }
                Spacer()
                pill("Insert All", identifier: "keyboard.scan.insertAll") { viewModel.insertScannedLines(all: true) }
                pill(tools.scanSelected.isEmpty ? "Insert" : "Insert \(tools.scanSelected.count)", systemImage: "text.insert",
                     prominent: true, enabled: !tools.scanSelected.isEmpty,
                     identifier: "keyboard.scan.insert") { viewModel.insertScannedLines(all: false) }
            }
        }
    }
}
