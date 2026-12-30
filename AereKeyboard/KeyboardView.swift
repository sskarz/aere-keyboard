import SwiftUI

/// Lightweight SwiftUI suggestion bar hosted directly above the native UIKit `NativeKeyboardGridView`.
/// Keeping only this strip in SwiftUI guarantees typing never triggers SwiftUI grid re-renders.
///
/// Native iOS 27 look: three equal suggestion slots separated by thin vertical hairlines, no buttons.
/// Unfolded (iPhone Duo open), Apple shows a "•••" button at the top-left (Split / Full keyboard) and
/// puts the three slots over the right-hand key cluster; this bar does the same. Dictation lives on the
/// mic button at the trailing end of this bar; while it runs, this bar shows its live waveform and controls.
struct KeyboardView: View {
    @ObservedObject var viewModel: KeyboardViewModel
    /// The bar tools (the ••• button shows pressed while one of their panels is open).
    @ObservedObject private var barTools: BarToolsState

    init(viewModel: KeyboardViewModel) {
        _viewModel = ObservedObject(wrappedValue: viewModel)
        _barTools = ObservedObject(wrappedValue: viewModel.barTools)
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.keyboardLook) private var look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isDark: Bool { colorScheme == .dark }

    private var keyText: Color {
        isDark ? .white : .black
    }

    private var secondaryText: Color {
        InkBarColors(dark: isDark, look: viewModel.state == .idle ? look : dictationBarLook).secondary
    }

    private var subtleButtonFill: Color {
        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
    }

    private var keyFill: Color {
        isDark ? Color.white.opacity(0.163) : Color.white
    }

    private var activePillFill: Color {
        isDark ? Color.white : Color.black
    }

    private var activePillText: Color {
        isDark ? Color.black : Color.white
    }

    private var autocorrectHighlight: Color {
        isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.75)
    }

    private var revertAccent: Color {
        InkBarColors.revert(dark: isDark, look: look)
    }

    /// Hairline between the three slots (native: ~1pt, ~25pt tall, faint).
    private var dividerColor: Color {
        isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.13)
    }

    /// The dictation bar's hand-drawn controls (InkBarControls.swift), on the system platter.
    private var ink: InkBarColors { InkBarColors(dark: isDark, look: dictationBarLook) }

    /// The look of the dictation bar's controls: they match the effect between them (`KeyboardLook.dictationBar`).
    private var dictationBarLook: KeyboardLook { look.dictationBar(effect: viewModel.dictationVisualStyle) }

    /// ✕ (cancel dictation) in the recording and progress bars.
    private var cancelButtonLabel: some View {
        InkRoundButton(kind: .cancel, isPressed: viewModel.pressedBarControl == .cancel, colors: ink)
            .barControlFrame("cancel")
    }

    var body: some View {
        accessoryBar
            // Scribble: the bars cross-fade between recording / transcribing / cleaning up (the ink behind them
            // carries the motion); the other effects keep their instant swaps.
            .animation(isScribble ? .easeInOut(duration: 0.22) : nil, value: viewModel.state)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { scribbleInk }
            .background(Color.clear)
            .tint(keyText)
    }

    private var isScribble: Bool { viewModel.dictationVisualStyle == .scribble }

    private static let scribbleIdleTransition = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.24).delay(0.26)),
        removal: .opacity.animation(.easeOut(duration: 0.15)))

    /// `.scribble`: the paper note + ink behind the dictation bars. Mounted for as long as the style is chosen
    /// (so one view carries a session from recording through untangle and cleanup to its outro); it draws
    /// nothing and runs no frames while idle.
    @ViewBuilder
    private var scribbleInk: some View {
        if isScribble {
            ScribbleInk(phase: ScribbleInkPhase.resolve(state: viewModel.state, trayOpen: viewModel.dictationTray != .none,
                                                        postProcessLabel: viewModel.postProcessLabel),
                        levels: viewModel.waveformBars,
                        hasCaption: !recordingCaption.isEmpty,
                        isWaiting: viewModel.isWaitingForSound,
                        sideMargin: viewModel.layoutMetrics.sideMargin,
                        cancelSerial: viewModel.dictationCancelSerial,
                        reduceMotion: reduceMotion)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Bar States

    @ViewBuilder
    private var accessoryBar: some View {
        switch viewModel.state {
        case .idle:
            Group {
                if let selection = viewModel.textSelection {
                    selectionStrip(selection)
                        .padding(.horizontal, barHorizontalPadding)
                } else {
                    idleBar
                }
            }
            .systemGlassGroup() // not the dictation bar, which is never glass
            // Scribble: the suggestions come back once the ink's outro (words pulled into the cursor, or the
            // scribble-out) has mostly played, instead of on top of it.
            .transition(isScribble ? Self.scribbleIdleTransition : .opacity)
        case .recording:
            Group {
                if viewModel.dictationTray == .none {
                    recordingAccessoryBar
                } else {
                    dictationTrayBar
                }
            }
            .padding(.horizontal, barHorizontalPadding)
            .environment(\.keyboardLook, dictationBarLook)
        case .transcribing:
            progressAccessoryBar(label: "Transcribing…")
                .padding(.horizontal, barHorizontalPadding)
                .environment(\.keyboardLook, dictationBarLook)
        case .cleaningUp:
            progressAccessoryBar(label: viewModel.postProcessLabel, identifier: "keyboard.dictation.cleaningUp")
                .padding(.horizontal, barHorizontalPadding)
                .environment(\.keyboardLook, dictationBarLook)
        case .error(let message):
            errorAccessoryBar(message: message)
                .padding(.horizontal, barHorizontalPadding)
                .padding(.vertical, 4)
                .environment(\.keyboardLook, dictationBarLook)
        }
    }

    private var barHorizontalPadding: CGFloat {
        max(6, viewModel.layoutMetrics.sideMargin)
    }

    @ViewBuilder
    private var idleBar: some View {
        let m = viewModel.layoutMetrics
        if m.isWide {
            GeometryReader { geo in
                let width = geo.size.width
                let slots = Self.slotsRange(width: width, metrics: m)
                ZStack(alignment: .topLeading) {
                    // The ••• menu opens in place of the keys (`BarPanelView`); the suggestions stay up here.
                    slotsContent
                        .frame(width: max(0, slots.upperBound - slots.lowerBound), height: geo.size.height)
                        .offset(x: slots.lowerBound)
                    moreButton
                        .offset(x: max(0, m.sideMargin - 6), y: contentCenterY - 18)
                    if !viewModel.isPrivacyMode {
                        micIcon
                            .offset(x: slots.upperBound, y: contentCenterY - 18)
                    }
                }
            }
        } else {
            // Closed / phone widths: •••, the three slots, then the dictation toggle at the trailing edge
            // (dictation moved off the bottom row so the space bar can be longer).
            GeometryReader { geo in
                let slots = Self.slotsRange(width: geo.size.width, metrics: m)
                ZStack(alignment: .topLeading) {
                    slotsContent
                        .frame(width: max(0, slots.upperBound - slots.lowerBound), height: geo.size.height)
                        .offset(x: slots.lowerBound)
                    moreButton
                        .frame(width: Self.narrowMoreButtonWidth)
                        .offset(x: max(0, slots.lowerBound - Self.narrowMoreButtonWidth), y: contentCenterY - 18)
                    if !viewModel.isPrivacyMode {
                        micIcon
                            .offset(x: slots.upperBound, y: contentCenterY - 18)
                    }
                }
            }
        }
    }

    /// Horizontal span of the three suggestion slots for any width (the dictation mic sits right after it).
    /// Shared with the UIKit tap layer in `KeyboardViewController`, which handles the actual taps.
    static func slotsRange(width: CGFloat, metrics m: KeyboardLayoutMetrics) -> ClosedRange<CGFloat> {
        let full: ClosedRange<CGFloat>
        if m.isWide {
            full = wideSlotsRange(width: width, metrics: m)
        } else {
            // The ••• button sits before the slots (`narrowMoreButtonWidth`).
            let pad = max(0, m.sideMargin - 5.5)
            let start = pad + narrowMoreButtonWidth
            full = start...max(start, width - pad)
        }
        return full.lowerBound...max(full.lowerBound, full.upperBound - micButtonWidth)
    }

    /// Horizontal span of the three suggestion slots when unfolded. Split: over the right-hand cluster
    /// (native: 108pt slots from ~11pt left of the duplicated G to the platter edge). Full: centred.
    private static func wideSlotsRange(width: CGFloat, metrics m: KeyboardLayoutMetrics) -> ClosedRange<CGFloat> {
        if m.isSplit {
            let minX = max(width / 2, m.splitRightRow2MinX - 11 * m.keyPitch / 57)
            return minX...max(minX, width)
        }
        // Full (merged) keyboard: over the keys, leaving room for the "•••" button on the left.
        let minX = m.sideMargin + 40
        return minX...max(minX, width - m.sideMargin)
    }

    static let micButtonWidth: CGFloat = 44
    /// The ••• button before the slots on phone widths (the unfolded bar has its own room on the left).
    static let narrowMoreButtonWidth: CGFloat = 34

    /// Dictation toggle icon in the suggestion bar (the tap is handled by the UIKit tap layer, see
    /// `KeyboardViewController.SuggestionTapLayer`): starts the WebView microphone; while recording the bar
    /// becomes the live waveform with ✕ / ✓.
    private var micIcon: some View {
        // scribble: a thin hand-drawn mic, no ring (quieter than the words beside it).
        KeyboardBarGlyph(kind: .mic)
            .foregroundStyle(keyText.opacity(isDark ? 0.88 : 0.82))
            .frame(width: Self.micButtonWidth, height: 36)
            .accessibilityLabel("Dictate")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("keyboard.dictation")
    }

    private var moreButton: some View {
        Button {
            viewModel.toggleMoreMenu()
        } label: {
            // scribble: three ink blots; a hand-drawn capsule while a panel is open.
            KeyboardBarGlyph(kind: .more)
                .foregroundStyle(barTools.panel != nil ? keyText : secondaryText)
                .frame(maxWidth: 44)
                .frame(height: 36)
                .background {
                    if barTools.panel != nil {
                        InkChipFace(seed: 91, cornerRadius: nil).padding(.vertical, 4).padding(.horizontal, 2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
        .accessibilityIdentifier("keyboard.more")
    }

    // MARK: - Native 3-Slot QuickType Strip

    /// The three suggestion slots, or "Undo Cleanup" right after a cleaned dictation was inserted.
    @ViewBuilder
    private var slotsContent: some View {
        if let keysContent = viewModel.keysBarContent { // keys: delete-swipe preview, Restore, editing selection
            KeysBarView(content: keysContent, centerY: contentCenterY, isDark: isDark, chipFrame: chip)
        } else if let notice = viewModel.barNotice {
            noticeChip(notice)
        } else if viewModel.showsAutoFillChip, let companion = viewModel.autoFillCompanionChip {
            HStack(spacing: 0) {
                autoFillChip
                slotView(companion)
            }
        } else if viewModel.showsAutoFillChip {
            autoFillChip
        } else if viewModel.cleanupUndo != nil {
            undoCleanupChip
        } else if let chip = viewModel.heldChip {
            // A held dictation: "Dictation stopped at 0:44 · Paste" (HeldDictationChipView.swift).
            HeldDictationChipView(chip: chip, keyText: keyText, secondaryText: secondaryText,
                                  chipFrame: viewModel.layoutMetrics.barChip(height: 30))
        } else {
            predictionStrip
        }
    }

    /// "🔑 Passwords" in login / password / code fields. Tap: next keyboard (Apple's, which can show
    /// AutoFill); hold: the keyboard list, like 🌐. Handled by `SuggestionTapLayer` (zone `.autoFill`).
    private var autoFillChip: some View {
        HStack(spacing: 6) {
            InkIconView(systemName: "key.fill", size: 14, lineWidth: 1.4)
            Text(viewModel.fieldRole.autoFillChipTitle)
                .font(.system(size: 15, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(keyText)
        .padding(.horizontal, 14)
        .frame(height: chip.height)
        .background(InkChipFace(seed: 61, cornerRadius: nil))
        .offset(y: chip.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(viewModel.fieldRole.autoFillChipTitle)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Switches to the next keyboard to use AutoFill")
        .accessibilityIdentifier("keyboard.autoFill")
    }

    /// Tapped through `SuggestionTapLayer` (zone `.undoCleanup`, the whole slots span).
    private var undoCleanupChip: some View {
        HStack(spacing: 5) {
            InkIconView(systemName: "arrow.uturn.backward", size: 12, lineWidth: 1.4)
            Text(viewModel.cleanupUndoTitle)
                .font(.system(size: 15, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(keyText)
        .padding(.horizontal, 14)
        .frame(height: chip.height)
        .background(InkChipFace(seed: 63, cornerRadius: nil))
        .offset(y: chip.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(viewModel.cleanupUndoTitle), restore what you said")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("keyboard.dictation.undoCleanup")
    }

    /// Three fixed slots (left / middle / right). A lone suggestion sits in the middle like QuickType;
    /// a literal + correction pair keeps the correction in the middle slot.
    private var slotSuggestions: [TextSuggestion?] {
        Self.slotSuggestions(viewModel.suggestions)
    }

    /// Suggestions laid out in the three slots (best one in the middle when there is only one).
    static func slotSuggestions(_ suggestions: [TextSuggestion]) -> [TextSuggestion?] {
        let s = Array(suggestions.prefix(3))
        switch s.count {
        case 0: return [nil, nil, nil]
        case 1: return [nil, s[0], nil]
        case 2: return [s[0], s[1], nil]
        default: return [s[0], s[1], s[2]]
        }
    }

    /// Native: 24pt hairlines and the suggestion text centred 25pt below the keyboard's top edge.
    private var contentCenterY: CGFloat {
        viewModel.layoutMetrics.suggestionCenterY
    }

    /// The bar's chips: 30pt capsules centred on the words, shrunk to fit where the words sit near the top
    /// (`KeyboardLayoutMetrics.barChip`).
    private var chip: (height: CGFloat, top: CGFloat) { viewModel.layoutMetrics.barChip(height: 30) }

    private var predictionStrip: some View {
        let slots = slotSuggestions
        let centerY = contentCenterY
        return HStack(alignment: .top, spacing: 0) {
            ForEach(0..<3, id: \.self) { index in
                if index > 0 {
                    Rectangle()
                        .fill(dividerColor)
                        .frame(width: 1, height: 24)
                        .offset(y: centerY - 12)
                        .accessibilityHidden(true)
                }
                slotView(slots[index], slot: index)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func slotView(_ suggestion: TextSuggestion?, slot: Int? = nil) -> some View {
        if let suggestion {
            Button {
                viewModel.applySuggestion(suggestion)
            } label: {
                HStack(spacing: 3.5) {
                    if suggestion.kind == .revert {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(revertAccent)
                    }
                    if Self.isFixChip(suggestion) {
                        // scribble: Aere's hand-drawn Fix mark (ink, like the other chips) instead of "sparkles".
                        KeyboardStroke(drawn: AereFixMark(), clean: AereFixMarkClean(), lineWidth: 1.45)
                            .foregroundStyle(keyText)
                            .frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                    } else if let symbol = suggestion.systemImage {
                        InkIconView(systemName: symbol, size: 14, lineWidth: 1.4)
                            .foregroundStyle(keyText)
                    }
                    Text(suggestion.displayLabel)
                        .font(.system(size: 17, weight: Self.isFixChip(suggestion) ? .semibold : .regular))
                        .foregroundStyle(suggestion.kind == .revert ? revertAccent : keyText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity)
                .frame(height: chip.height)
                .background {
                    if suggestion.isChip {
                        // scribble: Aere's own chips get the subtle hand-drawn capsule; words stay as they were.
                        InkChipFace(seed: Self.isFixChip(suggestion) ? 73 : Self.inkSeed(suggestion.text), cornerRadius: nil)
                            .padding(.horizontal, 3)
                    } else {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(suggestion.kind == .autocorrect ? autocorrectHighlight : Color.clear)
                            .padding(.horizontal, 3)
                    }
                }
                .offset(y: chip.top)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                suggestion.kind == .revert
                    ? "Undo autocorrect, restore \(suggestion.text)"
                    : suggestion.displayLabel
            )
            .accessibilityHint(suggestion.kind == .autocorrect ? "Autocorrection, typed with the next space" : "")
            .accessibilityIdentifier(slot.map { "keyboard.suggestion.\($0)" } ?? "keyboard.suggestion.companion")
        } else {
            // An empty slot is bare platter: nothing to read.
            Color.clear
                .accessibilityHidden(true)
        }
    }

    /// "Fix" stands out a little (Aere's hand-drawn Fix mark, a semibold label, in ink like the other chips), since it
    /// only shows when something looks wrong.
    static func isFixChip(_ suggestion: TextSuggestion) -> Bool {
        if case .chip(.proofread) = suggestion.kind { return true }
        return false
    }

    // MARK: - Bar notice

    /// "Added “Aere” to your dictionary · Undo", "Couldn't translate · inserted as spoken". Tapped through
    /// `SuggestionTapLayer` (zone `.notice`, the whole slots span).
    private func noticeChip(_ notice: BarNotice) -> some View {
        HStack(spacing: 6) {
            Text(notice.message)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(keyText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .truncationMode(.middle)
            if let action = notice.actionTitle {
                Text(action)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(keyText)
                    .inkUnderlined(keyText)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: chip.height)
        .background(InkChipFace(seed: Self.inkSeed(notice.message), cornerRadius: nil))
        .padding(.horizontal, 6)
        .offset(y: chip.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(notice.actionTitle != nil ? .isButton : [])
        .accessibilityIdentifier("keyboard.notice")
    }

    // MARK: - Two-thumb selection strip

    /// While selecting: the text around the selection with the selected part highlighted (a keyboard can't
    /// draw in the host, so this is where the selection shows). Once the thumbs lift: the actions.
    @ViewBuilder
    private func selectionStrip(_ selection: TextSelection) -> some View {
        switch selection.phase {
        case .selecting:
            let parts = selection.surrounding()
            (Text(parts.leading).foregroundColor(secondaryText)
                + Text(selection.selectedText.isEmpty ? " " : selection.selectedText)
                    .foregroundColor(keyText)
                    .underline(true, color: .blue)
                + Text(parts.trailing).foregroundColor(secondaryText))
                .font(.system(size: 15))
                .lineLimit(1)
                .truncationMode(.head)
                .padding(.horizontal, 8)
                .offset(y: contentCenterY - 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .accessibilityLabel("Selecting: \(selection.selectedText)")
                .accessibilityIdentifier("keyboard.selection.text")
        case .actions:
            let actions = viewModel.textSelectionActions
            HStack(spacing: Self.selectionSpacing) {
                ForEach(actions, id: \.self) { action in
                    Text(action.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(action == .delete ? InkBarColors(dark: isDark, look: look).danger ?? .red : keyText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .frame(height: viewModel.layoutMetrics.barChip(height: 32).height)
                        .background(InkChipFace(seed: Self.inkSeed(action.rawValue), cornerRadius: 9))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("keyboard.selection.\(action.rawValue)")
                }
            }
            .offset(y: viewModel.layoutMetrics.barChip(height: 32).top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    static let selectionSpacing: CGFloat = 6

    /// Where each selection action sits (shared with `SuggestionTapLayer`).
    static func selectionActionRanges(width: CGFloat, metrics m: KeyboardLayoutMetrics, count: Int) -> [ClosedRange<CGFloat>] {
        guard count > 0 else { return [] }
        let pad = max(6, m.sideMargin)
        let inner = max(0, width - 2 * pad)
        let w = (inner - selectionSpacing * CGFloat(count - 1)) / CGFloat(count)
        return (0..<count).map { i in
            let x = pad + CGFloat(i) * (w + selectionSpacing)
            return x...(x + w)
        }
    }

    // MARK: - Dictation style / language trays (after Hex)

    static let recordingButtonWidth: CGFloat = 34
    static let recordingSpacing: CGFloat = 8
    /// "Remove Fillers", the longest style, just fits.
    static let styleChipWidth: CGFloat = 100
    static let languageChipWidth: CGFloat = 58
    static let trayButtonWidth: CGFloat = 34
    static let traySpacing: CGFloat = 6
    static let trayItemsPerPage = 4

    /// A stable per-label seed for a chip's hand-drawn outline (FNV-1a; `hashValue` changes per launch).
    static func inkSeed(_ text: String) -> Int { InkIcon.seed(text) }

    /// Where the style and language chips sit on the recording bar (shared with `SuggestionTapLayer`).
    static func recordingChipRanges(width: CGFloat, metrics m: KeyboardLayoutMetrics)
        -> (style: ClosedRange<CGFloat>, language: ClosedRange<CGFloat>) {
        let pad = max(6, m.sideMargin)
        let styleStart = pad + recordingButtonWidth + recordingSpacing
        let languageEnd = width - pad - recordingButtonWidth - recordingSpacing
        return (styleStart...(styleStart + styleChipWidth), (languageEnd - languageChipWidth)...languageEnd)
    }

    /// The open tray: × (close), four choices, › (next page). Shared with `SuggestionTapLayer`.
    static func trayRanges(width: CGFloat, metrics m: KeyboardLayoutMetrics)
        -> (close: ClosedRange<CGFloat>, items: [ClosedRange<CGFloat>], next: ClosedRange<CGFloat>) {
        let pad = max(6, m.sideMargin)
        let close = pad...(pad + trayButtonWidth)
        let next = (width - pad - trayButtonWidth)...(width - pad)
        let start = close.upperBound + traySpacing
        let end = next.lowerBound - traySpacing
        let w = max(0, (end - start - traySpacing * CGFloat(trayItemsPerPage - 1)) / CGFloat(trayItemsPerPage))
        let items = (0..<trayItemsPerPage).map { i -> ClosedRange<CGFloat> in
            let x = start + CGFloat(i) * (w + traySpacing)
            return x...(x + w)
        }
        return (close, items, next)
    }

    /// `seed`: for a chip whose title is the current choice, so that its box stays when the choice changes.
    private func trayChipLabel(_ title: String, systemImage: String?, isActive: Bool, width: CGFloat, seed: String? = nil) -> some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
            }
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(isActive ? keyText : secondaryText)
        .padding(.horizontal, 6)
        .frame(width: width, height: 28)
        .background(InkChipBackground(active: isActive, seed: Self.inkSeed(seed ?? title), colors: ink))
    }

    /// The cleanup style for this dictation; tap opens the style tray.
    private var styleTrayChip: some View {
        trayChipLabel(viewModel.styleChoice.title, systemImage: "wand.and.stars",
                      isActive: viewModel.styleChoice != .asSaid, width: Self.styleChipWidth, seed: "style")
            .barControlFrame("style")
            .accessibilityLabel("Cleanup style: \(viewModel.styleChoice.title)")
            .accessibilityIdentifier("keyboard.dictation.styleChip")
    }

    /// "→ ES" when translating, a globe when not; tap opens the language tray.
    private var languageTrayChip: some View {
        let target = viewModel.translateTarget
        return trayChipLabel(target.map { "→ " + DictationTranslation.shortLabel($0) } ?? "As is",
                             systemImage: target == nil ? "globe" : nil,
                             isActive: target != nil, width: Self.languageChipWidth, seed: "language")
            .barControlFrame("language")
            .accessibilityLabel(target.map { "Translating into \(DictationTranslation.displayName($0))" } ?? "Not translating")
            .accessibilityIdentifier("keyboard.dictation.languageChip")
    }

    /// The open style / language tray (recording continues underneath).
    private var dictationTrayBar: some View {
        GeometryReader { geo in
            let inner = geo.size.width
            let w = max(0, (inner - 2 * Self.trayButtonWidth - 2 * Self.traySpacing
                            - Self.traySpacing * CGFloat(Self.trayItemsPerPage - 1)) / CGFloat(Self.trayItemsPerPage))
            let items = viewModel.trayPageItems
            HStack(spacing: Self.traySpacing) {
                InkRoundButton(kind: .close, size: Self.trayButtonWidth, colors: ink)
                    .barControlFrame("close")
                    .accessibilityLabel("Close")
                    .accessibilityAddTraits(.isButton)
                if items.count == 1 && viewModel.dictationTray == .language {
                    trayChipLabel(items[0].title, systemImage: nil, isActive: items[0].isSelected, width: w)
                    Text("Add languages in Aere › Dictation")
                        .font(.system(size: 12))
                        .foregroundStyle(secondaryText)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(0..<Self.trayItemsPerPage, id: \.self) { i in
                        if i < items.count {
                            trayChipLabel(items[i].title, systemImage: nil, isActive: items[i].isSelected, width: w)
                                .barControlFrame("item \(i)")
                                .accessibilityAddTraits(items[i].isSelected ? [.isButton, .isSelected] : .isButton)
                        } else {
                            Color.clear.frame(width: w, height: 28)
                                .accessibilityHidden(true)
                        }
                    }
                }
                InkRoundButton(kind: .next, isEnabled: viewModel.trayPageCount > 1, size: Self.trayButtonWidth, colors: ink)
                    .barControlFrame("next")
                    .accessibilityLabel("More")
                    .accessibilityAddTraits(.isButton)
            }
            .frame(maxHeight: .infinity)
        }
        .accessibilityIdentifier("keyboard.dictation.tray")
    }

    // MARK: - Dictation (driven by the bottom-row mic key)

    /// The live transcript, or "Release to insert" while the mic is held (push-to-talk) before any words.
    private var recordingCaption: String {
        if let notice = viewModel.styleNotice { return notice }
        if viewModel.partialText.isEmpty && viewModel.isPushToTalkHeld { return "Release to insert" }
        if viewModel.partialText.isEmpty, let hint = viewModel.voiceRecordingHint { return hint } // voice: open mic / edit
        return viewModel.partialText
    }

    /// Live dictation: × | waveform + partial text | ✓
    private var recordingAccessoryBar: some View {
        HStack(spacing: Self.recordingSpacing) {
            Button {
                viewModel.cancelDictation()
            } label: {
                cancelButtonLabel
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel Dictation")

            styleTrayChip

            if viewModel.dictationVisualStyle == .glow {
                streakView
            } else {
                VStack(spacing: 2) {
                    waveformView
                    if !recordingCaption.isEmpty {
                        if isScribble {
                            // Scribble: the transcript is handwritten on the note, written on from the pen (it ends
                            // under the cursor) as the words arrive. Fixed height so the line sits
                            // `ScribbleInkLayout.captionLineOffset` above the middle.
                            ScribbleLiveCaption(text: recordingCaption, ink: keyText.opacity(0.78), reduceMotion: reduceMotion,
                                                maxCharacters: ScribbleLiveCaption.maxCharacters(forWidth: viewModel.layoutWidth))
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .frame(height: 12)
                        } else {
                            Text(recordingCaption)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(secondaryText)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }

            languageTrayChip

            Button {
                viewModel.confirmDictationFromTap()
            } label: {
                InkRoundButton(kind: .confirm, isPressed: viewModel.pressedBarControl == .confirm, colors: ink)
                    .barControlFrame("confirm")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Finish Dictation")
            .accessibilityValue(viewModel.isWaitingForSound ? WaitingForSound.accessibilityValue : "")
            .accessibilityIdentifier("keyboard.dictation.confirm") // onboarding: lesson UI tests find ✓ by it
        }
    }

    /// ✕ | spinner + label (transcribing, then cleaning up). Scribble: ✕ | the ink note (drawn behind) | label.
    @ViewBuilder
    private func progressAccessoryBar(label: String, identifier: String = "keyboard.dictation.transcribing") -> some View {
        if isScribble {
            scribbleProgressBar(label: label, identifier: identifier)
        } else {
            standardProgressBar(label: label, identifier: identifier)
        }
    }

    private func scribbleProgressBar(label: String, identifier: String) -> some View {
        HStack(spacing: ScribbleInkLayout.progressSpacing) {
            Button {
                viewModel.cancelDictation()
            } label: {
                cancelButtonLabel
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel Dictation")

            Spacer(minLength: 0)

            Text(label)
                .font(.system(size: 14, weight: .semibold, design: .serif).italic())
                .foregroundStyle(secondaryText)
                .lineLimit(2) // "Cleaning up with OpenRouter…"
                .minimumScaleFactor(0.75)
                .frame(width: ScribbleInkLayout.progressLabelWidth, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(identifier)
        }
    }

    private func standardProgressBar(label: String, identifier: String) -> some View {
        HStack(spacing: 10) {
            Button {
                viewModel.cancelDictation()
            } label: {
                cancelButtonLabel
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel Dictation")

            Spacer()

            HStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.85)
                Text(label)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(secondaryText)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(identifier)

            Spacer()

            Color.clear.frame(width: 34, height: 34)
                .accessibilityHidden(true)
        }
    }

    private func errorAccessoryBar(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(ink.danger ?? .red)
                .font(.system(size: 13))
                .accessibilityHidden(true)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.danger ?? .red)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                viewModel.dismissError()
            } label: {
                KeyboardStroke(drawn: InkCross(seed: 41), clean: SmoothLines.cross, lineWidth: 1.6)
                    .foregroundStyle(secondaryText)
                    .frame(width: 9, height: 9)
                    .frame(width: 22, height: 22)
                    .barControlFrame("dismiss")
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background {
            // scribble: a hand-drawn red note.
            let fill = Color.red.opacity(isDark ? 0.22 : 0.12)
            if dictationBarLook.isDrawn {
                ZStack {
                    InkCachedRoughShape(seed: 43, cornerRadius: 12, outline: false).fill(fill)
                    InkCachedRoughShape(seed: 43, cornerRadius: 12, outline: true)
                        .stroke(Color.red.opacity(0.55), style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                }
            } else {
                SmoothShape(cornerRadius: 12).fill(fill)
            }
        }
    }

    /// The live level visual for the bars / dither styles (`.glow` uses `streakView`).
    @ViewBuilder
    private var waveformView: some View {
        let compact = !recordingCaption.isEmpty
        Group {
            switch viewModel.dictationVisualStyle {
            case .bars:
                LevelBarsWaveform(levels: viewModel.waveformBars, ink: keyText, maxBarHeight: compact ? 15 : 24)
            case .dither, .glow:
                DitherWaveform(levels: viewModel.waveformBars, ink: keyText)
            case .scribble:
                Color.clear // drawn by `scribbleInk` behind the bar
            }
        }
        // Scribble caption mode: 12 + 2 + 12 → the line's centre is 7pt above the bar's middle.
        .frame(height: compact ? (isScribble ? 12 : 16) : 26)
        .pale(whileWaitingForSound: viewModel.isWaitingForSound, reduceMotion: reduceMotion)
        .accessibilityHidden(true)
    }

    /// `.glow` ("Light"): Siri's horizontal light streak centred between ✕ and ✓, lengthening, thickening and
    /// rippling with the voice. With a partial transcript it shrinks to the leading edge and the text sits beside it.
    private var streakView: some View {
        let hasText = !recordingCaption.isEmpty
        return ZStack(alignment: .leading) {
            LightStreak(levels: viewModel.waveformBars, compact: hasText, isWaiting: viewModel.isWaitingForSound,
                        reduceMotion: reduceMotion, reduceTransparency: reduceTransparency)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if hasText {
                Text(recordingCaption)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.leading, DictationStreakView.compactWidth + 10)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 34)
    }
}

/// Scribble's live transcript: one handwritten line whose new characters are inked in from the pen as they arrive
/// (`LiveCaptionReveal`: starts on the next frame, catches up within 0.16 s), instead of each burst of words
/// popping in. Frames run only while something is being written (an explicit ~60 Hz schedule that ends when the
/// text is complete); Reduce Motion shows the text at once.
struct ScribbleLiveCaption: View {
    let text: String
    let ink: Color
    let reduceMotion: Bool
    /// How much of a long transcript's end is laid out (`maxCharacters(forWidth:)` of the bar).
    var maxCharacters: Int = LiveCaptionReveal.defaultTailCharacters

    @State private var reveal = LiveCaptionReveal()

    static let frameInterval: Double = 1.0 / 60
    static let fontName = "Noteworthy-Bold"

    static func now() -> Double { Date().timeIntervalSinceReferenceDate }

    /// Characters of a long transcript's end to lay out so the one-line caption still fills a line `width` points
    /// wide (it truncates at the head): about 2 pt per character, the narrowest this hand gets ("i i i").
    static func maxCharacters(forWidth width: CGFloat) -> Int {
        max(LiveCaptionReveal.defaultTailCharacters, Int((max(0, width) / 2).rounded(.up)))
    }

    var body: some View {
        TimelineView(Self.schedule(for: reveal, reduceMotion: reduceMotion)) { _ in
            Self.caption(text, reveal: reduceMotion ? .written(count: text.count) : reveal, at: Self.now(), ink: ink,
                         maxCharacters: maxCharacters)
                .font(.custom(Self.fontName, fixedSize: 10))
                .foregroundStyle(ink)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .onAppear { reveal.retarget(count: text.count, at: Self.now()) }
        .onChange(of: text) { _, new in reveal.retarget(count: new.count, at: Self.now()) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }

    /// Frame times from the latest update until the text is fully written (none once it is).
    static func schedule(for reveal: LiveCaptionReveal, reduceMotion: Bool) -> ExplicitTimelineSchedule<[Date]> {
        guard !reduceMotion, reveal.rate > 0 else { return .explicit([]) }
        let end = reveal.anchorTime + max(0, Double(reveal.count) + LiveCaptionReveal.edge - reveal.anchor) / reveal.rate
        guard end > reveal.anchorTime else { return .explicit([]) }
        var dates: [Date] = []
        var t = reveal.anchorTime + frameInterval
        while t < end {
            dates.append(Date(timeIntervalSinceReferenceDate: t))
            t += frameInterval
        }
        dates.append(Date(timeIntervalSinceReferenceDate: end + 0.001))
        return .explicit(dates)
    }

    /// The visible part of `text` at `t`: the written characters, then the leading edge's characters with their
    /// opacities. Only the end of a long transcript is laid out (the line truncates at the head).
    static func segments(_ text: String, reveal: LiveCaptionReveal, at t: Double,
                         maxCharacters: Int = LiveCaptionReveal.defaultTailCharacters) -> (written: String, fading: [(Character, Double)]) {
        let (tail, offset) = LiveCaptionReveal.displayTail(of: text, maxCharacters: maxCharacters)
        let visible = reveal.visibleCount(at: t)
        var written = ""
        var fading: [(Character, Double)] = []
        guard visible > offset else { return (written, fading) }
        for (j, character) in tail.enumerated() {
            let index = offset + j
            guard index < visible else { break }
            let opacity = reveal.opacity(ofCharacter: index, at: t)
            if opacity >= 0.999, fading.isEmpty {
                written.append(character)
            } else {
                fading.append((character, opacity))
            }
        }
        return (written, fading)
    }

    /// The caption as one `Text` built from plain runs (no `AttributedString`: its first use cost ~14 ms on the main
    /// thread, on the very frame the first words appear).
    static func caption(_ text: String, reveal: LiveCaptionReveal, at t: Double, ink: Color,
                        maxCharacters: Int = LiveCaptionReveal.defaultTailCharacters) -> Text {
        let (written, fading) = segments(text, reveal: reveal, at: t, maxCharacters: maxCharacters)
        var result = Text(verbatim: written)
        for (character, opacity) in fading {
            let piece = Text(verbatim: String(character)).foregroundStyle(ink.opacity(opacity))
            result = Text("\(result)\(piece)")
        }
        return result
    }
}

/// Classic dictation level meter: one capsule per level sample (oldest left, newest right). It takes the width it is given and
/// leaves out the oldest that don't fit: wider, it would push the controls beside it away from where they are tapped.
struct LevelBarsWaveform: View {
    let levels: [CGFloat]
    let ink: Color
    let maxBarHeight: CGFloat

    static let barWidth: CGFloat = 2.5
    static let spacing: CGFloat = 2.5

    static func barsThatFit(_ width: CGFloat) -> Int { max(0, Int((width + spacing) / (barWidth + spacing))) }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: Self.spacing) {
                ForEach(Array(levels.suffix(Self.barsThatFit(geo.size.width)).enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(ink)
                        .frame(width: Self.barWidth, height: max(4, level * maxBarHeight))
                        .animation(.easeOut(duration: 0.08), value: level)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

/// Dictation level meter drawn as a 1-bit dithered pixel field (Aere's dither look): each column's loudness
/// becomes a solid core around the centre line that dissolves into a 4x4 ordered (Bayer) dither towards its
/// edges, with a faint dotted baseline while quiet. One Canvas, one path fill per frame.
struct DitherWaveform: View {
    let levels: [CGFloat]
    let ink: Color

    /// Classic 4x4 Bayer matrix, thresholds in (0, 1).
    private static let bayer: [[CGFloat]] = [
        [0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]
    ].map { $0.map { (CGFloat($0) + 0.5) / 16 } }

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            guard !levels.isEmpty, size.width > 0, size.height > 0 else { return }
            let cell: CGFloat = 2
            let cols = Int(size.width / cell)
            let rows = max(2, Int(size.height / cell))
            let originX = (size.width - CGFloat(cols) * cell) / 2
            let originY = (size.height - CGFloat(rows) * cell) / 2
            let centre = CGFloat(rows - 1) / 2
            var solid = Path()
            var faint = Path()
            for x in 0..<cols {
                // Sample the level history across the width (oldest left, newest right), smoothly interpolated.
                let t = CGFloat(x) / CGFloat(max(1, cols - 1)) * CGFloat(levels.count - 1)
                let i = Int(t)
                let f = t - CGFloat(i)
                let a = levels[i]
                let b = levels[min(levels.count - 1, i + 1)]
                let raw = a + (b - a) * f
                // 0.12 is the engine's silence floor; map the rest to the column's half-height in cells.
                let level = max(0, min(1, (raw - 0.12) / 0.88))
                let half = 0.5 + level * (centre + 0.5)
                for y in 0..<rows {
                    let d = abs(CGFloat(y) - centre) / half
                    let rect = CGRect(x: originX + CGFloat(x) * cell, y: originY + CGFloat(y) * cell, width: cell, height: cell)
                    if level > 0.04 && d < 1 {
                        let intensity = 1 - d * d
                        if intensity > Self.bayer[y & 3][x & 3] { solid.addRect(rect) }
                    } else if abs(CGFloat(y) - centre) < 0.6 && x % 3 == 0 {
                        faint.addRect(rect) // dotted baseline in silence
                    }
                }
            }
            context.fill(faint, with: .color(ink.opacity(0.35)))
            context.fill(solid, with: .color(ink))
        }
        .drawingGroup()
    }
}

// MARK: - Control frames (tests)

#if DEBUG
/// Where the bar's controls are really drawn: a test compares it, in every look, with what `SuggestionTapLayer` hit-tests.
enum BarControlFrames {
    static let space = "keyboard.bar"
    /// Nil outside that test: nothing is measured then.
    nonisolated(unsafe) static var seen: [String: CGRect]?
}
#endif

private extension View {
    @ViewBuilder
    func barControlFrame(_ name: String) -> some View {
        #if DEBUG
        if BarControlFrames.seen != nil {
            onGeometryChange(for: CGRect.self) { $0.frame(in: .named(BarControlFrames.space)) } action: { BarControlFrames.seen?[name] = $0 }
        } else {
            self
        }
        #else
        self
        #endif
    }
}
