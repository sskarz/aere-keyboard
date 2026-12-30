import SwiftUI
import UIKit
import os

/// Tiny subview conforming to `UIInputViewAudioFeedback` so
/// `UIDevice.current.playInputClick()` produces native system keyboard clicks
/// without replacing `UIInputViewController`'s native `UIInputView`.
private final class AudioFeedbackHelperView: UIView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

/// Tells the controller when the input view enters a window. The host can show a keyboard's view again without
/// `viewWillAppear` (seen in split view on the unfolded iPhone Duo, where both apps share one extension process and
/// lifecycle callbacks arrive late, twice or not at all); this is the hook that redraws it then.
final class KeyboardWindowSentinelView: UIView {
    var onEnterWindow: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { onEnterWindow?() }
    }
}

final class KeyboardViewController: UIInputViewController {
    private let viewModel = KeyboardViewModel()
    private var accessoryHostingController: UIHostingController<KeyboardView>?
    private var suggestionTapLayer: SuggestionTapLayer?
    private let gridView = NativeKeyboardGridView()
    private var heightConstraint: NSLayoutConstraint?
    private var barHeightConstraint: NSLayoutConstraint?
    private var telemetry: TouchTelemetry { TouchTelemetry.shared }
    private var arrivalObserver: TouchArrivalObserver?
    private var lastGateSignature: String = ""
    /// Original UIKit delay flags of every system recognizer we touched, so the A/B switch can restore them.
    private var originalDelayFlags: [ObjectIdentifier: (began: Bool, ended: Bool)] = [:]

    // MARK: Emoji keyboard state
    private enum EmojiPanel { case hidden, browse, search }
    private var emojiPanel: EmojiPanel = .hidden
    private var emojiView: EmojiKeyboardView?
    private lazy var emojiStore = EmojiStore()
    private var gridTopToAccessory: NSLayoutConstraint?
    private var gridTopToEmoji: NSLayoutConstraint?
    private var emojiBrowseConstraints: [NSLayoutConstraint] = []
    private var emojiSearchConstraints: [NSLayoutConstraint] = []
    private var emojiSearchDeleteTimer: Timer?
    /// While emoji search is open: tells the host's own text changes from echoes of the emoji picked.
    private var emojiSearchWatch: EmojiSearchHostWatch?

    // MARK: Bar tools (the ••• menu and its panels in place of the keys; BarTools.swift)
    private var barPanelHost: UIHostingController<BarPanelView>?
    private var photoScanner: PhotoTextScanner?
    /// The photo picker is up: the keyboard is raised to `PhotoTextScanner.pickerHeight`.
    private var photoPickerRaised = false
    /// Notices copies made while the keyboard is up (the host's Copy sends the keyboard nothing).
    private var clipboardPollTimer: Timer?

    private var launchToken: KeyboardSignpost.Token?
    private var deferredWarmupScheduled = false
    /// The app finished downloading Parakeet while this keyboard is up (onboarding's Try It, say): start getting it
    /// ready now rather than on the next appearance.
    private var parakeetReadyObserver: DarwinNotificationObserver?
    /// The app saved a new bottom row / key height while this keyboard is up (its Try It field): redraw now.
    private var layoutChangedObserver: DarwinNotificationObserver?
    #if DEBUG
    /// Tests: a memory warning. The simulator's own (Debug › Simulate Memory Warning) doesn't reach a keyboard.
    static let debugMemoryWarningNotification = "com.sanskarthapa.aere.debug.memoryWarning"
    private var debugMemoryWarningObserver: DarwinNotificationObserver?
    #endif

    override func viewDidLoad() {
        launchToken = KeyboardSignpost.begin(.launch)
        super.viewDidLoad()
        KeyboardRunRecord.shared.beginOffMain { AppGroupConfig.appendLog("KeyboardExt", $0.ending(now: Date())) }
        parakeetReadyObserver = DarwinNotificationObserver(names: [ParakeetModelStore.readyNotification]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.view.window != nil, self.hasFullAccess || KeyboardParakeet.allowsCPU else { return }
                AppGroupConfig.appendLog("Parakeet", "the app finished the download")
                KeyboardParakeet.shared.warmUp(isDictating: self.viewModel.state != .idle)
            }
        }
        layoutChangedObserver = DarwinNotificationObserver(names: [BottomRowLayoutNotification.name]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.view.window != nil else { return }
                self.viewModel.reloadBottomRowLayout()
            }
        }
        #if DEBUG
        debugMemoryWarningObserver = DarwinNotificationObserver(names: [Self.debugMemoryWarningNotification]) { [weak self] _ in
            MainActor.assumeIsolated { self?.didReceiveMemoryWarning() }
        }
        #endif
        // onboarding: hear the app's "a lesson is listening" notices (Shared/KeyboardEvents.swift).
        KeyboardEventChannel.startListening()

        // Hide Apple's redundant bottom-right system microphone button by default
        // (toggleable via AppGroupConfig.showSystemDictationKey).
        hasDictationKey = !AppGroupConfig.showSystemDictationKey
        // Never fully transparent: iOS drops keyboard touches on fully transparent pixels (see KeyboardTouchSurface).
        view.backgroundColor = KeyboardTouchSurface.color
        view.clipsToBounds = false
        // Before the content is built, so that its first frame is already in the look.
        // (Light or dark waits for viewWillAppear: that asks the field.)
        applyKeyboardLook()

        let audioHelper = AudioFeedbackHelperView(frame: .zero)
        audioHelper.isUserInteractionEnabled = false
        audioHelper.isAccessibilityElement = false
        audioHelper.accessibilityElementsHidden = true
        view.addSubview(audioHelper)
        #if DEBUG
        let hapticsProbe = HapticStatsProbeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        hapticsProbe.engine = viewModel.feedback
        view.addSubview(hapticsProbe)
        #endif

        let sentinel = KeyboardWindowSentinelView(frame: .zero)
        sentinel.isUserInteractionEnabled = false
        sentinel.isAccessibilityElement = false
        sentinel.accessibilityElementsHidden = true
        // One run-loop turn later: on a normal appearance the view enters the window just before viewWillAppear,
        // which rebuilds the content itself.
        sentinel.onEnterWindow = { [weak self] in
            DispatchQueue.main.async { self?.restoreContentIfShownWithoutIt(reason: "shown without viewWillAppear") }
        }
        view.addSubview(sentinel)

        wireViewModelCallbacks()
        wireGridCallbacks()
        wireVoiceCallbacks() // voice: marked text, the selection, the field's identity

        // A new controller (iOS makes one for almost every presentation) starts from the width the keyboard last
        // really had, not from the placeholder frame it first gets (see `layoutWidthForCurrentFrame`).
        if let width = Self.lastRealLayoutWidth {
            viewModel.updateLayoutWidth(width, orientation: Self.lastWideOrientation, phoneLandscape: Self.lastPhoneLandscape)
        }
        // And from the platter strip the host was last drawing, so the first height it sees from us is the one it had
        // (the first frame decides again, see `probePlatterShortfallIfNeeded`).
        viewModel.setHostPresentation(Self.presentationTracker.lastPresentation)
        let height = view.heightAnchor.constraint(equalToConstant: viewModel.preferredKeyboardHeight)
        // Pin the height explicitly (just below required so the system's own constraints still win
        // during rotation / fold transitions without log spam).
        height.priority = UILayoutPriority(999)
        self.heightConstraint = height
        height.isActive = true

        // The suggestion bar, the key grid and the bar's tap layer (rebuilt on every appearance after a
        // disappearance tore them down, see `tearDownKeyboardContent`).
        installKeyboardContent()

        // Load user's contacts & Text Replacement shortcuts for predictive text
        requestSupplementaryLexicon { [weak self] lexicon in
            Task { @MainActor [weak self] in
                self?.viewModel.updateLexicon(lexicon)
            }
        }

        // The hidden 1x1 WKWebView for out-of-process getUserMedia() mic capture is created after the keyboard
        // is on screen (see `scheduleDeferredWarmup`), keeping it off the launch path.
        viewModel.attachWebView(to: view)
    }

    // MARK: - Keyboard content (bar + grid): built on appearance, torn down on disappearance

    #if DEBUG
    /// Tests: the view model behind this keyboard.
    var viewModelForTesting: KeyboardViewModel { viewModel }
    /// Tests: the key grid.
    var gridViewForTesting: NativeKeyboardGridView { gridView }
    /// App Group key (Simulator visual testing): live caption text shown with the fake session that
    /// `KeyboardViewModel.debugSyntheticDictationKey` starts.
    static let debugSyntheticCaptionKey = "debug.syntheticCaption"
    #endif

    /// Builds the SwiftUI suggestion bar (3 native-style slots; "•••" Split/Full menu when unfolded), the UIKit
    /// key grid directly underneath and the bar's UIKit tap layer. Does nothing when they are already up.
    private func installKeyboardContent() {
        guard accessoryHostingController == nil else { return }
        // 1. Top SwiftUI suggestion bar
        let hosting = UIHostingController(rootView: KeyboardView(viewModel: viewModel))
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        hosting.view.backgroundColor = KeyboardTouchSurface.color
        hosting.safeAreaRegions = []
        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.didMove(toParent: self)
        accessoryHostingController = hosting

        // 2. Pure UIKit Multi-Touch Rollover Keyboard Grid directly underneath
        gridView.translatesAutoresizingMaskIntoConstraints = false
        gridView.isHidden = false
        gridView.alpha = 1
        view.addSubview(gridView)

        let barHeight = hosting.view.heightAnchor.constraint(equalToConstant: viewModel.layoutMetrics.suggestionBarHeight)
        barHeightConstraint = barHeight
        let gridTop = gridView.topAnchor.constraint(equalTo: hosting.view.bottomAnchor)
        gridTopToAccessory = gridTop
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            barHeight,

            gridView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            gridView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            gridTop,
            gridView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // 3. UIKit tap layer over the SwiftUI suggestion bar (see `SuggestionTapLayer`).
        let tapLayer = SuggestionTapLayer(viewModel: viewModel)
        tapLayer.inputModeListHandler = { [weak self] view, event in
            self?.viewModel.flushPendingEdits()
            self?.handleInputModeList(from: view, with: event)
        }
        tapLayer.barView = hosting.view
        tapLayer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tapLayer)
        NSLayoutConstraint.activate([
            tapLayer.leadingAnchor.constraint(equalTo: hosting.view.leadingAnchor),
            tapLayer.trailingAnchor.constraint(equalTo: hosting.view.trailingAnchor),
            tapLayer.topAnchor.constraint(equalTo: hosting.view.topAnchor),
            tapLayer.bottomAnchor.constraint(equalTo: hosting.view.bottomAnchor),
        ])
        suggestionTapLayer = tapLayer

        syncGridFromViewModel()
        applyTouchSurface()
        applyLayoutMetrics()
    }

    /// Takes the bar, grid and tap layer out of the input view once the keyboard is gone.
    ///
    /// The extension process outlives each keyboard session and iOS makes a new `KeyboardViewController` for
    /// (almost) every presentation. On a plain dismiss the old controller gets `viewWillDisappear` but usually no
    /// `viewDidDisappear`, and is then freed, but its input view is not: SwiftUI keeps the hosting view's graph
    /// registered (and the graph holds the input view's layout engine). Without this teardown (here and in
    /// `deinit`) every presentation leaked a whole keyboard: bar, grid, view model, emoji panel and, with Full
    /// Access, the capture WKWebView. Measured in the Simulator: n presentations left n live `KeyboardViewModel` /
    /// `NativeKeyboardGridView` / hosting views; with the teardown it stays at 1.
    private func tearDownKeyboardContent() {
        guard let hosting = accessoryHostingController else { return }
        gridView.cancelAllTouches()
        // The emoji panel is constrained to the grid: drop it first (it is rebuilt on the next open).
        if emojiView != nil {
            showLettersKeyboard(resync: false)
            releaseHiddenEmojiView()
        }
        hosting.willMove(toParent: nil)
        hosting.view.removeFromSuperview()
        hosting.removeFromParent()
        accessoryHostingController = nil
        barHeightConstraint = nil
        gridTopToAccessory = nil
        suggestionTapLayer?.removeFromSuperview()
        suggestionTapLayer = nil
        removeBarPanelHost()
        gridView.removeFromSuperview()
    }

    /// Defensive: whatever happened while the keyboard was away (a disappearance mid emoji panel, a memory
    /// warning, an interrupted cross-fade), it comes back as the letters keyboard with a visible bar and grid.
    private func ensureKeyboardContentVisible() {
        if view.isHidden { view.isHidden = false }
        if view.alpha < 1 { view.alpha = 1 }
        let health = viewHealth()
        if !health.barInHierarchy || !health.gridInHierarchy || !health.tapLayerInHierarchy {
            if accessoryHostingController != nil {
                KeyboardLifecycleLog.logger.error("Keyboard content missing on appear (\(health.summary, privacy: .public)): rebuilding")
                AppGroupConfig.appendLog("KeyboardExt", "Keyboard content missing on appear (\(health.summary)): rebuilt")
            }
            tearDownKeyboardContent()
            installKeyboardContent()
        }
        guard emojiPanel == .hidden else { return }
        if let barView = accessoryHostingController?.view {
            barView.isHidden = false
            if barView.alpha < 1 { barView.alpha = 1 }
        }
        gridView.isHidden = false
        if gridView.alpha < 1 { gridView.alpha = 1 }
        if let tapLayer = suggestionTapLayer {
            tapLayer.isHidden = false
            if tapLayer.alpha < 1 { tapLayer.alpha = 1 }
        }
        if let gridTopToAccessory, !gridTopToAccessory.isActive {
            NSLayoutConstraint.deactivate([gridTopToEmoji].compactMap { $0 })
            gridTopToAccessory.isActive = true
        }
        if let heightConstraint, !heightConstraint.isActive { heightConstraint.isActive = true }
        applyLayoutMetrics()
    }

    /// Between `viewWillAppear` and `viewWillDisappear`: the keyboard is (being) shown.
    private var isShownOrAppearing = false
    /// The field, for every read and edit (FieldProxy.swift).
    lazy var field = FieldProxy(proxy: { [unowned self] in textDocumentProxy },
                                needsInputModeSwitchKey: { [unowned self] in needsInputModeSwitchKey })

    /// Work that ends late (Clear All, a held delete, a dictation) must not reach for a host that is gone. iOS can take the keyboard
    /// away without `viewWillDisappear`, so once it was in a window it has to be in one. Before that (`viewWillAppear`), and during
    /// `viewWillDisappear`, where the last edits go in, the host is there too.
    var canWriteToHost: Bool {
        if view.window != nil { hadWindow = true }
        return view.window != nil || isLeaving || (isShownOrAppearing && !hadWindow)
    }
    /// Whether the view was in a window since it began to appear.
    private var hadWindow = false
    /// During `viewWillDisappear`.
    private var isLeaving = false
    /// The keyboard's view is in a window but its content was taken out (`viewDidDisappear` ran) and no
    /// `viewWillAppear` followed: put the bar and grid back, so the platter is never left empty.
    private func restoreContentIfShownWithoutIt(reason: String) {
        guard view.window != nil else { return }
        if !isShownOrAppearing { // else `viewWillAppear` sees to it
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self, self.view.window != nil, self.accessoryHostingController != nil else { return }
                self.viewModel.loadLanguagesAfterAppearing()
            }
        }
        guard accessoryHostingController == nil else { return }
        trace("restoring content (\(reason))")
        KeyboardLifecycleLog.logger.error("Keyboard shown without content (\(reason, privacy: .public)): rebuilding")
        AppGroupConfig.appendLog("KeyboardExt", "Keyboard shown without content (\(reason)): rebuilt")
        installKeyboardContent()
        ensureKeyboardContentVisible()
        syncGridFromViewModel()
    }

    /// Whether the bar and grid are in the input view, visible and sized (logged on every appearance, so a
    /// blank keyboard on a device can be told apart from a hang: a hang never logs).
    func viewHealth() -> KeyboardViewHealth {
        let barView = accessoryHostingController?.view
        func visible(_ v: UIView?) -> Bool { v.map { !$0.isHidden && $0.alpha > 0.01 } ?? false }
        return KeyboardViewHealth(
            viewVisible: visible(view),
            hasWindow: view.window != nil,
            barInHierarchy: barView?.superview === view && accessoryHostingController?.parent === self,
            gridInHierarchy: gridView.superview === view,
            tapLayerInHierarchy: suggestionTapLayer?.superview === view,
            barVisible: visible(barView),
            gridVisible: visible(gridView),
            emojiPanelShown: emojiPanel != .hidden,
            viewSize: view.bounds.size,
            barSize: barView?.bounds.size ?? .zero,
            gridSize: gridView.bounds.size,
            gridKeyCount: gridView.renderedKeyFrames.count,
            dictationState: viewModel.state.logName
        )
    }

    /// iOS frees this controller after the keyboard is dismissed (often without `viewDidDisappear`), but not its
    /// input view: take the content out of it here too (see `tearDownKeyboardContent`).
    deinit {
        let hosting = accessoryHostingController
        let tapLayer = suggestionTapLayer
        let grid = gridView
        let emoji = emojiView
        let engine = viewModel.webViewEngine
        // iOS may free it without `viewWillDisappear`: then what every keyboard shares is given back here.
        let wasLastShown = KeyboardRunRecord.shared.disappeared(ObjectIdentifier(self))
        let model = viewModel
        let clipboard = clipboardSource
        let teardown: @MainActor () -> Void = {
            hosting?.view.removeFromSuperview()
            tapLayer?.removeFromSuperview()
            grid.removeFromSuperview()
            emoji?.removeFromSuperview()
            engine.releaseCapture()
            model.releaseLanguagesAfterHiding()
            if wasLastShown, !KeyboardRunRecord.shared.isAnyShown { // off the main thread another may have come since
                KeyboardLookCaches.keyboardHid()
                clipboard.capture.keyboardDisappears()
                model.stopAskingProvider()
            }
            KeyboardLifecycleLog.logger.info("Keyboard controller freed; content torn down")
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { teardown() }
        } else {
            Task { @MainActor in teardown() }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        let appearStart = CACurrentMediaTime()
        super.viewWillAppear(animated)
        trace("willAppear")
        isShownOrAppearing = true
        hadWindow = false
        field.enter()
        KeyboardRunRecord.shared.appeared(self)
        PersonalLanguage.forgetIfResetInTheApp()
        installKeyboardContent()
        ensureKeyboardContentVisible()
        gridView.swipeTrailMayBeGlassAgain()
        hasDictationKey = !AppGroupConfig.showSystemDictationKey
        applyKeyboardAppearance()
        updateLayoutWidthForCurrentFrame()
        viewModel.refreshState(
            hasFullAccess: hasFullAccess,
            needsInputModeSwitchKey: field.needsInputModeSwitchKey,
            traits: field.traits
        )
        refreshBarToolTraits()
        syncGridFromViewModel()
        applyTouchSurface()
        if viewModel.isPrivacyMode || viewModel.isIncognito { // keys: nor while Incognito is on
            telemetry.suspend() // never log touches typed into a password / code / card field
        } else {
            telemetry.refreshEnabled(sessionInfo: self.telemetrySessionInfo())
        }
        lastGateSignature = "" // re-log the recognizer inventory and re-apply the A/B setting each appearance
        #if DEBUG
        KeyboardBenchStamp.refresh()
        #endif
        platterProbeDone = false
        // Warm the speech model up only where the mic can be used (Full Access, not a password field).
        viewModel.webViewEngine.prepareRecognizer(warmUp: hasFullAccess && !viewModel.isPrivacyMode)
        viewModel.voiceUnmarkLeftWords(isAppearing: true) // voice: here too, because viewDidAppear can be late or missing
        viewModel.offerInterruptedDictationIfAny()
        heldDictationKeyboardWillAppear(viewModel) // KeyboardViewController+HeldDictation.swift
        // The clipboard check is a synchronous round trip to the pasteboard service: keep it off the first frame.
        startClipboardCapture()
        DispatchQueue.main.async { [weak self] in self?.refreshClipboardOffer() }
        // Here, not in viewDidAppear: on the iPhone Duo that can arrive late or not at all.
        startClipboardPolling()
        // Nor there: nothing is corrected until Telugu is in. A key pressed before this starts it too (`handleCharacterTap`).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.isShownOrAppearing else { return }
            self.viewModel.loadLanguagesAfterAppearing()
        }
        AppGroupConfig.appendLog("KeyboardExt", "Keyboard appeared (fullAccess=\(hasFullAccess), needsSwitch=\(field.needsInputModeSwitchKey), field=\(viewModel.fieldRole), contentType=\(field.traits.textContentType?.rawValue ?? "nil"), \(viewModel.fieldTraits.logSummary))")
        // Setup detection for the app: the heartbeat only lands with Full Access (shared container); the
        // Darwin notification reaches the app either way and says which.
        AppGroupConfig.recordKeyboardHeartbeat(hasFullAccess: hasFullAccess)
        KeyboardDarwinEvent(hasFullAccess: hasFullAccess).post()
        willAppearDuration = CACurrentMediaTime() - appearStart
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        trace("didAppear")
        if view.window != nil { hadWindow = true }
        if let launchToken {
            KeyboardSignpost.end(.launch, launchToken)
            self.launchToken = nil
        }
        configureTouchDeliveryChain(reason: "viewDidAppear")
        viewModel.voiceUnmarkLeftWords(isAppearing: true)
        viewModel.shareDictationState() // before the warm-up, which loads nothing while dictating
        scheduleDeferredWarmup()
        prepareSwipeTrailSoon()
        checkViewHealthAfterAppearance()
        #if DEBUG
        // Simulator visual testing: fake a recording session when the debug App Group key is set.
        if viewModel.state == .idle, viewModel.startSyntheticDictationIfRequested(),
           let caption = AppGroupConfig.defaults.string(forKey: Self.debugSyntheticCaptionKey) {
            // Optional live caption for the fake session (the synthetic engine produces no words).
            viewModel.partialText = caption
        }
        #endif
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if view.window != nil { hadWindow = true }
        if view.bounds.size != lastTracedSize {
            lastTracedSize = view.bounds.size
            trace("layout")
        }
        // Fold / unfold / rotation: pick the native metrics for the new width class (height + bar), and on the
        // unfolded display the split setting of the orientation it is now in.
        updateLayoutWidthForCurrentFrame()
        probePlatterShortfallIfNeeded()
        notePresentationWhileShown()
        applyLayoutMetrics()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        trace("willTransition to \(Int(size.width))x\(size.height)")
        // A rotation keeps the host's platter strip, and a fold or unfold with the keyboard up is noticed from the
        // screen at the next layout (`notePresentationWhileShown`). It does re-present the keyboard in the same text
        // session, which is otherwise the sign of a switch to another keyboard and back.
        Self.sizeChangedSinceAppearance = true
    }

    // MARK: - Clipboard chip

    private var checkedPasteboardChange = -1
    /// "Save What You Copy" reads nothing during the keyboard's first frames.
    private var captureAllowedFrom: CFTimeInterval = 0
    private static let captureDelay: TimeInterval = 0.5

    /// What this section asks iOS. Tests put their own in.
    @MainActor struct ClipboardSource {
        /// nil: what iOS says.
        var hasFullAccess: Bool?
        var capture = ClipboardCapture.shared
        var look: @MainActor () -> PasteboardLook = { PasteboardLook(.general) }
        /// Reads it: iOS may ask.
        var text: () -> String? = { UIPasteboard.general.string }
    }
    var clipboardSource = ClipboardSource()
    private var canUseClipboard: Bool { clipboardSource.hasFullAccess ?? hasFullAccess }

    /// One look at the clipboard's change count, for the Paste chip and for "Save What You Copy".
    func refreshClipboardOffer() {
        let capture = clipboardSource.capture
        let offersChip = AppGroupConfig.clipboardChipEnabled && !viewModel.isIncognito // keys: Incognito
        let captures = canUseClipboard && capture.isOn
        if !captures { capture.releaseMemory() }
        guard canUseClipboard, offersChip || captures else {
            viewModel.setClipboardOffer(nil)
            return
        }
        let look = clipboardSource.look()
        if offersChip { refreshClipboardChip(look) } else { viewModel.setClipboardOffer(nil) }
        if captures {
            capture.handle(look, isOwnCopy: viewModel.barTools.ownCopy?.changeCount == look.changeCount,
                           mayRead: CACurrentMediaTime() >= captureAllowedFrom)
        }
    }

    /// The keyboard appears: clips older than an hour go, and what is on the clipboard now is saved if the user turned
    /// that on. Both after the first frames.
    private func startClipboardCapture() {
        captureAllowedFrom = CACurrentMediaTime() + Self.captureDelay
        let capture = clipboardSource.capture
        capture.keyboardAppears()
        capture.conditions = { [weak self] in
            guard let self else { return nil }
            // The view model's own values: the text field isn't asked (it may be gone).
            return ClipboardCapture.Conditions(
                isOn: AppGroupConfig.clipboardCaptureEnabled && self.viewModel.hasFullAccess,
                isShown: self.isShownOrAppearing, isPrivate: self.viewModel.isPrivacyMode,
                isIncognito: self.viewModel.isIncognito, isBlank: self.viewModel.fieldTraits.isBlank,
                isDictating: self.viewModel.state != .idle)
        }
        capture.onChange = { [weak self] in self?.viewModel.barTools.reloadOpenClipboard() }
        capture.lookAgain = { [weak self] delay in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let self, self.isShownOrAppearing else { return }
                self.refreshClipboardOffer()
            }
        }
        guard canUseClipboard else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.captureDelay) { [weak self] in
            guard let self, self.isShownOrAppearing else { return }
            ClipFiles.shared.deleteExpired() // with Clipboard off: whatever is left
            SystemClipboardReader.deleteLeftovers()
            if capture.isOn { self.refreshClipboardOffer() }
        }
    }

    /// Notices a new copy without reading it: `detectPatterns` (no paste banner) says whether it's a number
    /// (verification code), a link, or other text, and which parts (phone, email, link, address) are inside. Its
    /// types (also no banner) say whether it is a secret. The text itself is read only when a chip is tapped.
    private func refreshClipboardChip(_ look: PasteboardLook) {
        let change = look.changeCount
        guard change != checkedPasteboardChange else { return }
        checkedPasteboardChange = change
        guard change != AppGroupConfig.lastSeenPasteboardChange || viewModel.clipboardOffer == nil else { return }
        // A copy made before this keyboard ever looked isn't "fresh" (no chip in normal fields), but stays
        // offered in code / link fields. The first look is noted even when the clipboard holds no text: an empty
        // clipboard's look left it unnoted, and the first copy after it (the first after installing Aere) got no chip.
        let seenBefore = AppGroupConfig.lastSeenPasteboardChange
        if seenBefore < 0 { AppGroupConfig.lastSeenPasteboardChange = change }
        guard look.hasText else {
            viewModel.setClipboardOffer(nil)
            return
        }
        let concealed = look.isConcealed
        viewModel.barTools.clipboardConcealed = concealed
        let isFresh = seenBefore >= 0 && change != seenBefore
        let own = viewModel.barTools.ownCopy.flatMap { $0.changeCount == change ? $0.text : nil }
        typealias Values = UIPasteboard.DetectedValues
        let patterns: Set<PartialKeyPath<Values>> = [\Values.number, \Values.probableWebURL, \Values.links,
                                                     \Values.phoneNumbers, \Values.emailAddresses, \Values.postalAddresses]
        UIPasteboard.general.detectPatterns(for: patterns) { [weak self] result in
            let found = (try? result.get()) ?? []
            DispatchQueue.main.async {
                guard let self else { return }
                let kind: PasteKind
                if found.contains(\Values.probableWebURL) {
                    kind = .link
                } else if found.contains(\Values.number) {
                    kind = .code
                } else if !concealed {
                    kind = .text
                } else {
                    // A secret that isn't a code (a password): no chip.
                    self.viewModel.setClipboardOffer(nil)
                    return
                }
                var parts = Set<ClipPart>()
                if found.contains(\Values.links) { parts.insert(.link) }
                if found.contains(\Values.phoneNumbers) { parts.insert(.phone) }
                if found.contains(\Values.emailAddresses) { parts.insert(.email) }
                if found.contains(\Values.postalAddresses) { parts.insert(.address) }
                let detectedAt = isFresh ? Date() : .distantPast
                self.viewModel.setClipboardOffer(ClipboardOffer(kind: kind, changeCount: change, detectedAt: detectedAt,
                                                                parts: parts, preview: concealed ? nil : own))
            }
        }
    }

    private func startClipboardPolling() {
        clipboardPollTimer?.invalidate()
        guard hasFullAccess, AppGroupConfig.clipboardChipEnabled || AppGroupConfig.clipboardCaptureEnabled else { return }
        // `changeCount` is one small IPC; every 2 s while the keyboard is up, only while typing (not dictating).
        clipboardPollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isShownOrAppearing, self.viewModel.state == .idle else { return }
                self.refreshClipboardOffer()
            }
        }
    }

    // MARK: - Bar tools (••• menu panels, ✨ Fix traits, Scan Text)

    private func wireBarTools() {
        let tools = viewModel.barTools
        tools.onPanelChange = { [weak self] panel in self?.showBarPanel(panel) }
        tools.selectedTextProvider = { [weak self] in
            guard let self, self.isShownOrAppearing else { return nil }
            return self.field.selectedText
        }
        tools.presentPhotoScanHandler = { [weak self] in self?.presentPhotoScan() }
    }

    /// Reads the field's grammar-checking preference (iOS 27): "no" turns ✨ Fix off there.
    private func refreshBarToolTraits() {
        viewModel.barTools.grammarCheckingDeclined = field.declinesGrammarChecking
        if viewModel.isPrivacyMode, viewModel.barTools.panel != nil, viewModel.barTools.panel != .menu {
            viewModel.closeBarPanel() // never a clipboard or writing tools panel over a password field
        }
    }

    /// Shows `panel` in place of the keys (nil: the keys again).
    private func showBarPanel(_ panel: BarPanel?) {
        guard let barView = accessoryHostingController?.view else { return }
        if panel != nil { checkMemory(.panel) }
        if let panel {
            let host: UIHostingController<BarPanelView>
            if let existing = barPanelHost {
                host = existing
            } else {
                host = UIHostingController(rootView: BarPanelView(viewModel: viewModel, tools: viewModel.barTools))
                host.view.translatesAutoresizingMaskIntoConstraints = false
                host.view.backgroundColor = KeyboardTouchSurface.color
                host.safeAreaRegions = []
                addChild(host)
                view.addSubview(host.view)
                host.didMove(toParent: self)
                NSLayoutConstraint.activate([
                    host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    host.view.topAnchor.constraint(equalTo: barView.bottomAnchor),
                    host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                ])
                barPanelHost = host
            }
            gridView.cancelAllTouches()
            host.view.isHidden = false
            gridView.isHidden = true
            AppGroupConfig.appendLog("KeyboardExt", "Bar panel opened: \(panel.title)")
        } else {
            barPanelHost?.view.isHidden = true
            if emojiPanel != .browse { gridView.isHidden = false }
        }
        if let tapLayer = suggestionTapLayer { view.bringSubviewToFront(tapLayer) }
        applyLayoutMetrics()
        syncGridFromViewModel()
    }

    private func removeBarPanelHost() {
        guard let host = barPanelHost else { return }
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        barPanelHost = nil
    }

    private func barToolsWillDisappear() {
        clipboardPollTimer?.invalidate()
        clipboardPollTimer = nil
        clipboardSource.capture.keyboardDisappears()
        photoScanner?.dismissPicker()
        viewModel.closeBarPanel()
        viewModel.barTools.fixTask?.cancel()
        viewModel.barTools.proofreadCheckTask?.cancel()
    }

    /// ••• › Scan Text: raise the keyboard, present the photo picker, then show the lines found.
    private func presentPhotoScan() {
        guard presentedViewController == nil else { return }
        let scanner = photoScanner ?? PhotoTextScanner()
        photoScanner = scanner
        scanner.onPickerVisible = { [weak self] visible in
            guard let self else { return }
            self.photoPickerRaised = visible
            self.applyLayoutMetrics()
        }
        scanner.onReading = { [weak self] in self?.viewModel.photoScanReading() }
        scanner.onResult = { [weak self] result in self?.viewModel.photoScanFinished(result) }
        #if DEBUG
        // Simulator testing: read this image file instead of picking one (the picker runs in its own process).
        if let path = AppGroupConfig.defaults.string(forKey: Self.debugScanImageKey) {
            viewModel.photoScanReading()
            Task { @MainActor [weak self] in
                let url = URL(fileURLWithPath: path)
                let result: Result<ScannedText, PhotoTextScanError>
                if let image = PhotoTextScanner.downsampledImage(at: url, maxPixelSize: PhotoTextScanner.maxPixelSize) {
                    result = await PhotoTextScanner.analyze(image)
                } else {
                    result = .failure(.unreadable)
                }
                self?.viewModel.photoScanFinished(result)
            }
            return
        }
        #endif
        scanner.present(from: self)
    }

    #if DEBUG
    /// App Group key (Simulator testing): an image path Scan Text reads instead of showing the photo picker.
    static let debugScanImageKey = "debug.scanTextImagePath"
    #endif

    // MARK: - Host platter strip compensation

    // MARK: - Placeholder frames

    /// The last width the keyboard view really had (not a placeholder), for the whole extension process.
    private static var lastRealLayoutWidth: CGFloat?
    /// The same, per display: the unfolded iPhone Duo (wide), and anything narrower.
    private static var lastRealWideLayoutWidth: CGFloat?
    private static var lastRealNarrowLayoutWidth: CGFloat?

    /// Each appearance first lays the view out in a placeholder the size of the closed iPhone Duo's screen (466x678),
    /// unfolded too, before the host gives it its real frame. No keyboard is that tall.
    static func isPlaceholderFrame(_ size: CGSize) -> Bool { size.height > 500 }

    /// The width to lay the keyboard out for: the view's own width once it has a real frame. For a placeholder frame,
    /// the width it last really had, so the unfolded keyboard never asks the host for the closed display's height
    /// (260-267pt instead of 236-241) while it is being presented; `nil` to keep the current metrics.
    private func layoutWidthForCurrentFrame() -> CGFloat? {
        let size = view.bounds.size
        guard size.width > 10 else { return nil }
        guard Self.isPlaceholderFrame(size) else {
            Self.lastRealLayoutWidth = size.width
            if size.width >= KeyboardLayoutMetrics.wideThreshold {
                Self.lastRealWideLayoutWidth = size.width
            } else {
                Self.lastRealNarrowLayoutWidth = size.width
            }
            return size.width
        }
        // The window's screen is the real one from viewWillAppear on (the inner display when unfolded; before that
        // it reads as the closed screen either way). The unfolded keyboard view is the inner screen less 150pt.
        if let screenWidth = view.window?.screen.bounds.width, screenWidth >= 700 {
            return Self.lastRealWideLayoutWidth ?? screenWidth - 150
        }
        return Self.lastRealNarrowLayoutWidth ?? size.width
    }

    /// Which way the unfolded display was last turned, for the whole extension process (a new controller starts
    /// from it in viewDidLoad, before it has a window to measure).
    private static var lastWideOrientation: WideKeyboardOrientation?
    /// Whether the keyboard was last laid out as a regular iPhone's in landscape, for the whole extension process
    /// (a new controller has no window to measure until it is shown).
    private static var lastPhoneLandscape = false

    /// Tells the view model the width to lay out for and, for the unfolded display, which way it is turned (its
    /// split setting is per orientation). See `WideKeyboardOrientation.classify`.
    private func updateLayoutWidthForCurrentFrame() {
        guard let width = layoutWidthForCurrentFrame() else { return }
        let isPlaceholder = Self.isPlaceholderFrame(view.bounds.size)
        let screen = view.window?.screen.bounds.size
        let screenIsWide = screen.map { min($0.width, $0.height) >= KeyboardLayoutMetrics.wideThreshold } ?? false
        let orientation: WideKeyboardOrientation
        if isPlaceholder, !screenIsWide, let last = Self.lastWideOrientation {
            // A placeholder frame on a window that still reports the cover display: nothing to measure yet.
            orientation = last
        } else {
            orientation = WideKeyboardOrientation.classify(keyboardWidth: isPlaceholder ? nil : width, screenSize: screen)
        }
        if width >= KeyboardLayoutMetrics.wideThreshold, !isPlaceholder, orientation != Self.lastWideOrientation {
            trace("wide orientation \(orientation.rawValue)")
            Self.lastWideOrientation = orientation
        }
        // A regular iPhone in landscape: Apple's landscape keys (the grid decides the same way from its window).
        let phoneLandscape = view.window.map {
            KeyboardLayoutMetrics.isPhoneLandscape(keyboardWidth: width, screen: $0.screen)
        } ?? Self.lastPhoneLandscape
        Self.lastPhoneLandscape = phoneLandscape
        viewModel.updateLayoutWidth(width, orientation: orientation, phoneLandscape: phoneLandscape)
    }

    /// How the host presented the keyboard, for the whole extension process (iOS makes a new controller for almost
    /// every presentation; the host's platter strip outlives them). See `KeyboardPresentationTracker`.
    private static var presentationTracker = KeyboardPresentationTracker()
    /// The text session the globe key switched away from: coming back to it means another keyboard was in between,
    /// which the host re-lays out with its short strip.
    private static var switchedAwayFromDocument: UUID?
    /// The text session of the last appearance. The next appearance in the same one, with no rotation or fold in
    /// between, means the keyboard was switched away and back (the globe below a Face ID iPhone's keyboard, which
    /// tells the keyboard nothing): a dismiss + re-show starts a new text session.
    private static var lastAppearanceDocument: UUID?
    private static var sizeChangedSinceAppearance = false

    private func switchKeyboard() {
        noteGlobeSwitch()
        field.afterEdits { [weak self] in self?.advanceToNextInputMode() }
    }

    /// Any globe interaction (tap = next keyboard, touch and hold = the list) may switch to another keyboard.
    private func noteGlobeSwitch() {
        Self.switchedAwayFromDocument = field.document
    }

    private var platterProbeDone = false

    /// Decides once per appearance whether the iPhone Duo host drew its full 12pt platter strip above
    /// the view (`KeyboardLayoutMetrics.classifyPresentation`). When it drew a shorter one (the view arrived at
    /// another keyboard's or the other display's height), the bar grows by the missing strip.
    private func probePlatterShortfallIfNeeded() {
        guard !platterProbeDone, let window = view.window else { return }
        let size = view.bounds.size
        // Skip the full-screen placeholder frame the extension gets before the host sizes it.
        guard size.width > 10, size.height > 10, !Self.isPlaceholderFrame(size),
              size.height < window.screen.bounds.height - 1 else { return }
        platterProbeDone = true
        let firstInProcess = !Self.presentationTracker.hasPresented
        // Our own heights include the user's key height, which `refreshState` read in viewWillAppear, before this
        // first frame.
        let document = field.document
        let sameSession = document != nil && document == Self.lastAppearanceDocument && !Self.sizeChangedSinceAppearance
        let presentation = Self.presentationTracker.classifyAppearance(
            viewSize: size,
            screenSize: window.screen.bounds.size,
            showNumberRow: viewModel.showNumberRow,
            splitEnabled: viewModel.splitKeyboardEnabled,
            keyHeightOffset: viewModel.keyHeightOffset,
            returningToSameDocument: sameSession || (document.map { $0 == Self.switchedAwayFromDocument } ?? false)
        )
        Self.switchedAwayFromDocument = nil
        Self.lastAppearanceDocument = document
        Self.sizeChangedSinceAppearance = false
        AppGroupConfig.appendLog("KeyboardExt", "Platter probe: first frame \(Int(size.width))x\(size.height) firstInProcess=\(firstInProcess) -> \(presentation)")
        trace("probe first=\(Int(size.width))x\(String(format: "%.2f", size.height)) firstInProcess=\(firstInProcess) " +
              "document=\(document?.uuidString.prefix(8) ?? "nil") sameSession=\(sameSession) -> \(presentation)")
        viewModel.setHostPresentation(presentation)
    }

    /// While the keyboard is up: tells the tracker the height the host gave the view (the next appearance starts
    /// from it), and switches to the re-laid-out platter after a fold or unfold with the keyboard up.
    private func notePresentationWhileShown() {
        guard platterProbeDone, isShownOrAppearing, let window = view.window else { return }
        let size = view.bounds.size
        guard size.width > 10, size.height > 10, !Self.isPlaceholderFrame(size) else { return }
        if let changed = Self.presentationTracker.noteShown(viewHeight: size.height, screenSize: window.screen.bounds.size,
                                                            presentation: viewModel.hostPresentation) {
            trace("display changed while shown -> \(changed)")
            viewModel.setHostPresentation(changed)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // System recognizers can be (re)installed after appearance (rotation, unfold, platter changes).
        configureTouchDeliveryChain(reason: "layout")
    }

    /// Work that isn't needed for the first frame: the dictation capture WebView and the emoji catalog.
    /// Runs shortly after the keyboard appears, once per appearance.
    private func scheduleDeferredWarmup() {
        guard !deferredWarmupScheduled else { return }
        deferredWarmupScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.view.window != nil else { return }
            self.checkMemory(.appeared)
            // Short of memory: the first dictation makes the page instead.
            if self.hasFullAccess, KeyboardMemoryGuard.makesCaptureAhead(available: ProcessMemory.now().available) {
                self.viewModel.webViewEngine.prepareCapture()
            }
            if AppGroupConfig.showEmojiKey || AppGroupConfig.emojiSuggestionsEnabled { EmojiCatalog.prewarm() }
            // Settings › Dictation › Speech Model › Parakeet: last, and it loads off the main thread. It only loads
            // when chosen, downloaded and within the keyboard's memory budget (`KeyboardParakeet.warmUp`). The
            // simulator test switch (Debug only) also loads it without Full Access, to measure the keyboard there.
            if self.hasFullAccess || KeyboardParakeet.allowsCPU { KeyboardParakeet.shared.warmUp(isDictating: self.viewModel.state != .idle) }
            // Neural next-word predictions (A/B flag `diagnostics.neuralPredictor`): after Parakeet, off main,
            // and only with the headroom `NeuralPredictor.loadHeadroom` leaves for Parakeet's transcription.
            if NeuralPredictor.isEnabled {
                NeuralPredictor.shared.resetBackOff()
                NeuralPredictor.shared.prewarm()
            } else if NeuralPredictor.shared.loadState == .loaded {
                NeuralPredictor.shared.unload()
            }
            // The swipe network last: small, and without it swipes are still read by geometry.
            self.viewModel.keys.prepareSwipeNetwork()
        }
    }

    /// Makes a glass swipe trail before the first swipe, on every appearance: not while a model is loading, when the free
    /// memory it would be judged by is about to go.
    private func prepareSwipeTrailSoon() {
        swipeTrailWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isShownOrAppearing else { return }
            if KeyboardParakeet.shared.isLoading || NeuralPredictor.shared.loadState == .loading {
                self.prepareSwipeTrailSoon()
            } else {
                self.gridView.prepareSwipeTrail()
            }
        }
        swipeTrailWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
    private var swipeTrailWork: DispatchWorkItem?

    override func viewWillDisappear(_ animated: Bool) {
        isLeaving = true
        defer { isLeaving = false }
        viewModel.flushPendingEdits() // while the host is still connected
        noteLeftField()
        super.viewWillDisappear(animated)
        trace("willDisappear")
        isShownOrAppearing = false
        KeyboardRunRecord.shared.disappeared(self)
        viewModel.keys.keyboardWillDisappear() // keys: Incognito's idle clock, editing panel
        viewModel.heldDictationKeyboardWillDisappear() // a held dictation's chip is shown once; then the ••• menu has it
        viewModel.cancelPendingSuggestionRefresh()
        TouchModelStore.shared.save()
        PersonalLanguage.shared.save()
        viewModel.saveTypingLanguageModels()
        gridView.discardPendingTaps()
        // On a plain dismiss this is the last call the controller gets (`viewDidDisappear` often never comes).
        swipeTrailWork?.cancel()
        gridView.releaseSwipeTrail()
        KeyboardLookCaches.keyboardHid()
        let perf = KeyboardPerfStats.shared.report()
        AppGroupConfig.appendLog("Perf", (perf.isEmpty ? "" : perf + "; ") + EmojiMemoryProbe.summary() + "; " +
                                 NeuralPredictor.shared.summary() + "; " + SwipeNetwork.shared.summary())
        // Host lag at word commits (multi-word autocorrect, Stage 1); counts since the last hide.
        let lag = AutocorrectLagStats.shared.report()
        if !lag.isEmpty {
            AppGroupConfig.appendLog("Autocorrect", lag)
            AutocorrectLagStats.shared.reset()
        }
        telemetry.suspend()
        #if DEBUG
        KeyboardBenchStamp.flush()
        #endif
        gridView.cancelAllTouches()
        // Always come back on the letters keyboard (the extension process outlives host sessions).
        showLettersKeyboard(resync: false)
        barToolsWillDisappear()
        viewModel.endDeletePress()
        viewModel.endTrackpadMode()
        viewModel.cancelPendingSuggestionRefresh() // again: those two may have asked for one
        // The field is going away: don't insert a late result into whatever comes next. What was heard so far
        // is offered back as "Paste Dictation" next time.
        viewModel.interruptDictationForDisappearance()
        viewModel.stopAskingProvider()
        viewModel.wordsKeyboardWillHide() // words: settles the dictation followed for fixes
        field.leave()
        KeyboardLifecycleLog.logger.info("Keyboard will disappear")
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        trace("didDisappear")
        // A late disappearance for a keyboard that is already back on screen (split view delivers them out of
        // order): tearing down now would leave the platter empty until the next appearance.
        guard !isShownOrAppearing else {
            trace("didDisappear ignored: shown again")
            return
        }
        // Haptics: the keyboard's Core Haptics engine stops until the next appearance (Debug: logs its counters).
        viewModel.feedback.keyboardDidDisappear()
        // The extension process outlives the host field: don't keep the emoji panel (~4 MB) around unused.
        releaseHiddenEmojiView()
        // Nor a warmed-up speech analyzer: the next appearance warms one again.
        viewModel.webViewEngine.releaseRecognizer()
        // Nor the capture web view (and its WebContent process), nor the bar and grid: iOS keeps this input view
        // alive after the controller is gone (see `tearDownKeyboardContent`). If this controller is shown again
        // (e.g. back from the background with the field still focused), `viewWillAppear` rebuilds them.
        viewModel.webViewEngine.releaseCapture()
        viewModel.releaseLanguagesAfterHiding()
        deferredWarmupScheduled = false
        tearDownKeyboardContent()
        KeyboardLifecycleLog.logger.info("Keyboard disappeared; content torn down")
    }

    // MARK: - Appearance diagnostics

    private var lastTracedSize: CGSize = .zero

    /// One os_log line per lifecycle event (subsystem `com.sanskarthapa.aere.keyboard`, category `lifecycle`):
    /// which controller, the view's size and window, the height we ask for and how the host presented us.
    private func trace(_ event: String) {
        let id = String(UInt(bitPattern: ObjectIdentifier(self).hashValue) & 0xFFFF, radix: 16)
        let size = view.bounds.size
        let window = view.window.map {
            "\(Int($0.bounds.width))x\(Int($0.bounds.height)) screen=\(Int($0.screen.bounds.width))x\(Int($0.screen.bounds.height)) " +
            "sizeClass=\($0.traitCollection.horizontalSizeClass.rawValue)"
        } ?? "none"
        let frameInWindow = view.window.map { view.convert(view.bounds, to: $0) }
        let y = frameInWindow.map { String(format: "%.2f", $0.minY) } ?? "-"
        let summary = "\(event) ctl=\(id) view=\(Int(size.width))x\(String(format: "%.2f", size.height)) y=\(y) window=\(window) " +
            "want=\(String(format: "%.2f", heightConstraint?.constant ?? 0)) bar=\(String(format: "%.2f", barHeightConstraint?.constant ?? 0)) " +
            "host=\(viewModel.hostPresentation) content=\(accessoryHostingController != nil)"
        KeyboardLifecycleLog.logger.notice("\(summary, privacy: .public)")
        #if DEBUG
        // The device's unified log can't be read from the Mac without root: Debug builds also keep the trace in the
        // App Group (`AppGroupConfig.appendLifecycleTrace`). The view's window and scene say nothing about the host's
        // strip (measured 2026-11-25: the hosted window is the view's own size, the safe area only the home bar).
        AppGroupConfig.appendLifecycleTrace(summary)
        #endif
    }

    /// How long the last `viewWillAppear` took (a slow one delays the keyboard's first frame).
    private var willAppearDuration: CFTimeInterval = 0
    static let slowAppearanceThreshold: CFTimeInterval = 0.25

    /// One log line per appearance with the view hierarchy's health (os_log, subsystem
    /// `com.sanskarthapa.aere.keyboard`, category `lifecycle`), mirrored to the app's debug log when something
    /// is wrong. Waits one run-loop turn so the first layout pass has sized the bar and grid; repairs once.
    private func checkViewHealthAfterAppearance() {
        let willAppearMs = Int(willAppearDuration * 1000)
        if willAppearDuration > Self.slowAppearanceThreshold {
            KeyboardLifecycleLog.logger.error("Slow viewWillAppear: \(willAppearMs) ms")
            AppGroupConfig.appendLog("KeyboardExt", "Slow appearance: viewWillAppear took \(willAppearMs) ms")
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.view.window != nil else { return }
            self.view.layoutIfNeeded()
            let health = self.viewHealth()
            if health.isHealthy {
                KeyboardLifecycleLog.logger.info("Keyboard appeared OK (willAppear \(willAppearMs) ms): \(health.summary, privacy: .public)")
                return
            }
            KeyboardLifecycleLog.logger.error("Keyboard appeared UNHEALTHY: \(health.summary, privacy: .public)")
            AppGroupConfig.appendLog("KeyboardExt", "Keyboard appeared unhealthy: \(health.summary)")
            self.ensureKeyboardContentVisible()
            self.view.layoutIfNeeded()
            let repaired = self.viewHealth()
            KeyboardLifecycleLog.logger.error("After repair: \(repaired.summary, privacy: .public)")
            AppGroupConfig.appendLog("KeyboardExt", "After repair: \(repaired.summary)")
        }
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        // A selection change we did not cause means a touch landed in the HOST's text view (cursor moved).
        telemetry.record("TX selectionDidChange")
        viewModel.voiceCursorMayHaveMoved() // voice: a tap in the text leaves the words being dictated where they are
        endEmojiSearchIfHostChanged(resync: true)
        // The host's Copy sends the keyboard nothing, but the tap that follows it moves the cursor: look then (at most
        // once a second, since trackpad moves change the selection many times).
        let now = CACurrentMediaTime()
        if now - lastSelectionClipboardCheck > 1 {
            lastSelectionClipboardCheck = now
            refreshClipboardOffer()
        }
    }
    private var lastSelectionClipboardCheck: CFTimeInterval = 0

    override func textWillChange(_ textInput: UITextInput?) {
        super.textWillChange(textInput)
        field.willChange()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        field.didChange()
        super.textDidChange(textInput)
        telemetry.record("TX textDidChange")
        // The view model resyncs just below.
        endEmojiSearchIfHostChanged(resync: false)
        viewModel.voiceFieldMayHaveChanged() // voice: leaving the field ends a dictation
        viewModel.voiceUnmarkLeftWords()
        viewModel.voiceCursorMayHaveMoved()
        passTextChangeOn()
        refreshClipboardOffer()
        refreshBarToolTraits()
    }

    private func passTextChangeOn(editsWereDropped: Bool = false) {
        let wasPrivate = viewModel.isPrivacyMode, traits = field.traits
        if isShownOrAppearing { applyLightOrDark(traits) } // the person may have gone to another field
        viewModel.handleTextDidChange(traits: traits, editsWereDropped: editsWereDropped)
        if viewModel.isPrivacyMode != wasPrivate {
            // Moved between a normal and a password / code field without the keyboard reappearing.
            if viewModel.isPrivacyMode { telemetry.suspend() } else { telemetry.refreshEnabled(sessionInfo: self.telemetrySessionInfo()) }
            syncGridFromViewModel()
        }
    }

    // MARK: - Wiring

    private func wireViewModelCallbacks() {
        viewModel.onWordCommitted = { [weak self] word, stood in
            self?.gridView.labelPendingTaps(word: word, stood: stood)
        }
        viewModel.onEarlierWordRevised = { [weak self] in
            self?.gridView.discardHeldWord()
        }
        viewModel.readClipboardHandler = { [weak self] in
            guard let self, self.canUseClipboard else { return nil }
            let source = self.clipboardSource, capture = source.capture
            guard capture.isOn else { return source.text() }
            // A copy that was just saved has been read: iOS doesn't ask again.
            let look = source.look(), isConcealed = look.isConcealed
            let text = capture.rememberedText(for: look.changeCount) ?? source.text()
            capture.notePasted(text, change: look.changeCount, isConcealed: isConcealed)
            return text
        }
        viewModel.copyToPasteboardHandler = { [weak self] text in
            guard let self, self.hasFullAccess, !text.isEmpty else { return }
            UIPasteboard.general.string = text
            // Aere's own copy: the fresh-copy chip can show its start without reading the pasteboard.
            self.viewModel.barTools.ownCopy = (UIPasteboard.general.changeCount, text)
            self.refreshClipboardOffer()
        }
        wireBarTools()
        viewModel.advanceToNextInputModeHandler = { [weak self] in self?.switchKeyboard() }
        field.canEdit = { [weak self] in self?.canWriteToHost ?? false }
        field.onDrop = { [weak self] in
            guard let self, self.isShownOrAppearing else { return }
            self.passTextChangeOn(editsWereDropped: true)
        }
        field.timed = { [weak self] label, edit in
            guard let self else { return edit() }
            self.telemetry.timed(label(), edit)
        }
        viewModel.insertTextHandler = { [weak self] text in
            guard let self, self.canWriteToHost else { return }
            self.field.insert(text)
            if text.last == " " || text.count > 1 { self.checkMemory(.word) } // a space, a swiped or picked word
        }
        viewModel.deleteBackwardHandler = { [weak self] in
            guard let self, self.canWriteToHost else { return }
            self.field.deleteBackward()
        }
        viewModel.nextKeyboardHandler = { [weak self] in
            self?.switchKeyboard()
        }
        viewModel.adjustTextPositionHandler = { [weak self] offset in
            guard let self, self.canWriteToHost else { return }
            self.field.move(by: offset)
        }
        // Only while the keyboard is (being) shown: after that there is no field of ours. (The crash in `documentContextAfterInput`
        // that this was first for has another cause: FieldProxy.swift.)
        viewModel.canReadHost = { [weak self] in self.map { $0.isShownOrAppearing && $0.canWriteToHost } ?? false }
        viewModel.canWriteHost = { [weak self] in self?.canWriteToHost ?? false }
        viewModel.hostIsBusy = { [weak self] in self?.field.isBusy ?? false }
        viewModel.documentContextBeforeInputProvider = { [weak self] in
            guard let self, self.isShownOrAppearing else { return nil }
            return self.field.contextBefore
        }
        viewModel.documentContextAfterInputProvider = { [weak self] in
            guard let self, self.isShownOrAppearing else { return nil }
            return self.field.contextAfter
        }
        viewModel.hasTextProvider = { [weak self] in
            guard let self, self.isShownOrAppearing else { return false }
            return self.field.hasText
        }
        viewModel.onHeightChange = { [weak self] _ in
            self?.applyLayoutMetrics()
        }
        viewModel.onGridStateChanged = { [weak self] in
            self?.syncGridFromViewModel()
        }
        // keys: the editing panel's line start / end and up / down use the same wrap estimate as the trackpad.
        viewModel.keys.wrapColumnsProvider = { [weak self] in
            guard let self else { return nil }
            return TrackpadLineNavigator.estimatedWrapColumns(
                keyboardWidth: self.view.bounds.width, category: self.traitCollection.preferredContentSizeCategory)
        }
    }

    private func wireGridCallbacks() {
        gridView.keysActions = viewModel.keys // keys: delete-swipe, editing panel, one-handed rail
        gridView.onWideLayoutChanged = { [weak self] isWide in
            self?.viewModel.setWideLayout(isWide)
        }
        gridView.onKeyTouchDownHaptic = { [weak self] isModifier in
            if isModifier {
                self?.viewModel.feedback.playModifierTap()
            } else {
                self?.viewModel.feedback.playKeyTap()
            }
        }
        gridView.onSelectionTickHaptic = { [weak self] in
            self?.viewModel.feedback.playSelectionTick()
        }
        gridView.onLongPressHaptic = { [weak self] in
            self?.viewModel.feedback.playLongPressActivate()
        }
        gridView.onCharacterCommit = { [weak self] text, fromLongPress in
            guard let self else { return }
            if self.emojiPanel == .search {
                self.appendToEmojiSearch(text)
                return
            }
            self.telemetry.timed("H char \(text.debugDescription)") {
                self.viewModel.handleCharacterTap(text, fromLongPress: fromLongPress)
            }
        }
        gridView.onFlushPendingSwipe = { [weak self] in self?.viewModel.flushPendingSwipe() }
        gridView.onTimedSwipeCompleted = { [weak self] path, times, keyPositions, keyWidth in
            // The whole swipe as it arrived (Debug builds, trace switched on): x,y in points and ms since the finger came down.
            if TouchTelemetry.shared.isEnabled, let first = times.first, let last = times.last {
                let points = zip(path, times).map { String(format: "%.1f,%.1f,%.1f", $0.x, $0.y, ($1 - first) * 1000) }
                TouchTelemetry.shared.record("SW path key=\(String(format: "%.2f", keyWidth)) late=\(TouchTelemetry.ms(CACurrentMediaTime() - last)) \(points.joined(separator: ";"))")
            }
            // Emoji search has its own field, and no swiping: a word here would go into the message.
            guard let self, self.emojiPanel != .search else { return }
            self.viewModel.handleSwipe(path: path, times: times.isEmpty ? nil : times,
                                       keyPositions: keyPositions, keyWidth: keyWidth)
        }
        gridView.letterPriorProvider = { [weak self] prefix in
            // Passwords aren't words: no language bias on taps in privacy mode (taps land exactly where hit).
            guard let self, self.emojiPanel != .search, !self.viewModel.isPrivacyMode else { return [:] }
            return self.viewModel.nextLetterPrior(forPrefix: prefix)
        }
        gridView.wordEndProbabilityProvider = { [weak self] prefix in
            guard let self, self.emojiPanel != .search, !self.viewModel.isPrivacyMode else { return 0 }
            return self.viewModel.wordEndProbability(forPrefix: prefix)
        }
        gridView.periodEndProbabilityProvider = { [weak self] prefix in
            guard let self, self.emojiPanel != .search, !self.viewModel.isPrivacyMode else { return 0 }
            return self.viewModel.periodEndProbability(forPrefix: prefix)
        }
        gridView.onLetterTapGeometry = { [weak self] geometry in
            guard let self, !self.viewModel.isPrivacyMode else { return }
            self.viewModel.recordLetterTapGeometry(geometry)
        }
        gridView.onSpaceTapGeometry = { [weak self] geometry in
            guard let self, self.emojiPanel != .search, !self.viewModel.isPrivacyMode else { return }
            self.viewModel.recordSpaceTapGeometry(geometry)
        }
        gridView.onCommaBesideSpace = { [weak self] in
            guard let self, self.emojiPanel != .search else { return }
            self.viewModel.recordCommaBesideSpace()
        }
        gridView.onShiftTap = { [weak self] in
            guard let self, self.emojiPanel != .search else { return }
            self.viewModel.handleShiftTap()
        }
        gridView.onRestoreShiftState = { [weak self] state in
            self?.viewModel.restoreShiftState(state)
        }
        gridView.onDeletePressBegan = { [weak self] in
            guard let self else { return }
            if self.emojiPanel == .search {
                self.beginEmojiSearchDelete()
            } else {
                self.viewModel.beginDeletePress()
            }
        }
        gridView.onDeletePressEnded = { [weak self] in
            guard let self else { return }
            if self.emojiPanel == .search {
                self.endEmojiSearchDelete()
            } else {
                self.viewModel.endDeletePress()
            }
        }
        gridView.onToggleNumberPage = { [weak self] in
            self?.viewModel.toggleNumberPage()
        }
        gridView.onToggleSymbolPage = { [weak self] in
            self?.viewModel.toggleSymbolPage()
        }
        gridView.onGlobeTap = { [weak self] in
            self?.viewModel.handleGlobeTap()
        }
        // Tap = next keyboard, touch-and-hold = the system input-mode list (like Apple's globe key). With several
        // typing languages the globe goes through them first (`syncGridFromViewModel` hands its taps to the view model).
        gridView.onGlobeTouchEvent = systemGlobeHandler
        gridView.onMicTap = { [weak self] in
            self?.viewModel.toggleDictation()
        }
        gridView.onEmojiKeyTap = { [weak self] in
            self?.showEmojiKeyboard()
        }
        gridView.onSpaceTap = { [weak self] in
            guard let self else { return }
            if self.emojiPanel == .search {
                self.appendToEmojiSearch(" ")
                return
            }
            self.telemetry.timed("H space") {
                self.viewModel.handleSpaceTap()
            }
        }
        gridView.onReturnTap = { [weak self] in
            guard let self else { return }
            if self.emojiPanel == .search {
                self.showEmojiKeyboard()
                return
            }
            self.telemetry.timed("H return") {
                self.viewModel.handleReturnTap()
            }
        }
        gridView.onTrackpadBegan = { [weak self] in
            guard let self, self.emojiPanel != .search else { return }
            // Vertical steps inside a long paragraph assume the host's text spans about the keyboard's width.
            self.viewModel.trackpadWrapColumns = TrackpadLineNavigator.estimatedWrapColumns(
                keyboardWidth: self.view.bounds.width, category: self.traitCollection.preferredContentSizeCategory)
            self.viewModel.beginTrackpadMode()
        }
        gridView.onTrackpadMove = { [weak self] offset in
            guard let self, self.emojiPanel != .search else { return }
            self.viewModel.moveCursor(by: offset)
        }
        gridView.onTrackpadMoveVertical = { [weak self] lines in
            guard let self, self.emojiPanel != .search else { return }
            self.viewModel.moveCursorVertically(byLines: lines)
        }
        gridView.onTrackpadSelectionBegan = { [weak self] in
            guard let self, self.emojiPanel != .search else { return }
            self.viewModel.beginTextSelection()
        }
        gridView.onTrackpadEnded = { [weak self] in
            guard let self, self.emojiPanel != .search else { return }
            self.viewModel.endTrackpadMode()
        }
    }

    /// The globe key handed to iOS (tap = next keyboard, hold = the input-mode list).
    private lazy var systemGlobeHandler: (UIView, UIEvent) -> Void = { [weak self] view, event in
        self?.noteGlobeSwitch()
        self?.viewModel.flushPendingEdits()
        self?.handleInputModeList(from: view, with: event)
    }

    private func syncGridFromViewModel() {
        gridView.letterLayout = viewModel.typingLayout
        gridView.spaceBarLabel = viewModel.spaceBarLabel
        gridView.onGlobeTouchEvent = viewModel.cyclesTypingLanguages ? nil : systemGlobeHandler
        // Several languages: tap = next language, hold = the system's list of keyboards (Apple's globe does both).
        gridView.onGlobeHoldEvent = viewModel.cyclesTypingLanguages ? systemGlobeHandler : nil
        gridView.showsLanguageKey = viewModel.cyclesTypingLanguages
        gridView.page = viewModel.page
        gridView.shiftState = viewModel.shiftState
        gridView.showNumberRow = viewModel.showNumberRow
        gridView.showGlobeKey = viewModel.showGlobeKey
        gridView.showTopRowDigitHints = viewModel.showTopRowDigitHints
        gridView.micKeyState = viewModel.micKeyState
        gridView.splitKeyboardEnabled = viewModel.splitKeyboardEnabled
        gridView.keyPopupsEnabled = viewModel.keyPopupsEnabled
        gridView.returnKeyAppearance = viewModel.returnKeyAppearance
        gridView.activeWordPrefix = viewModel.activeWordPrefix
        gridView.showEmojiKey = AppGroupConfig.showEmojiKey
        gridView.needsInputModeSwitchKey = field.needsInputModeSwitchKey
        gridView.bottomRowLayout = viewModel.bottomRowLayout // cached by the view model; Equatable, rebuilds on change
        gridView.keysConfig = viewModel.keys.gridConfiguration(emojiSearch: emojiPanel == .search) // keys
        // The Slide to Type setting; never in password / code / card fields.
        gridView.swipeTypingEnabled = viewModel.keys.swipeTypingEnabled
        gridView.fieldTakesWords = viewModel.fieldTakesWords
        if emojiPanel == .search {
            // The letters type into the emoji search field: lowercase, blue checkmark return key (as iOS).
            gridView.shiftState = .lowercase
            gridView.activeWordPrefix = ""
            gridView.returnKeyAppearance = ReturnKeyAppearance(label: nil, systemImage: "checkmark", isHighlighted: true, isDisabledAppearance: false)
            gridView.swipeTypingEnabled = false
        }
    }

    // MARK: - Emoji Keyboard

    private func ensureEmojiView() -> EmojiKeyboardView? {
        if let emojiView { return emojiView }
        checkMemory(.panel)
        guard let catalog = EmojiCatalog.shared() else {
            AppGroupConfig.appendLog("KeyboardExt", "Emoji data failed to load")
            return nil
        }
        let emoji = EmojiKeyboardView(catalog: catalog, store: emojiStore)
        emoji.translatesAutoresizingMaskIntoConstraints = false
        emoji.isHidden = true
        view.addSubview(emoji)

        emojiBrowseConstraints = [
            emoji.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emoji.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emoji.topAnchor.constraint(equalTo: view.topAnchor),
            emoji.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ]
        emojiSearchConstraints = [
            emoji.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emoji.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emoji.topAnchor.constraint(equalTo: view.topAnchor),
            emoji.heightAnchor.constraint(equalToConstant: EmojiKeyboardView.searchModeHeight),
        ]
        gridTopToEmoji = gridView.topAnchor.constraint(equalTo: emoji.bottomAnchor)

        emoji.onInsert = { [weak self] text in
            guard let self else { return }
            self.viewModel.flushPendingEdits()
            if self.emojiPanel == .search {
                self.emojiSearchWatch?.noteInsert(text, at: CACurrentMediaTime())
            }
            if self.viewModel.isDictationActive {
                self.viewModel.barInsert(text) // voice: after the words being dictated, not over them
                return
            }
            self.field.insert(text, label: "I emoji")
        }
        emoji.onABC = { [weak self] in
            self?.showLettersKeyboard(resync: true)
        }
        emoji.onDeleteBegan = { [weak self] in
            self?.viewModel.beginDeletePress()
        }
        emoji.onDeleteEnded = { [weak self] in
            self?.viewModel.endDeletePress()
        }
        emoji.onSearchTap = { [weak self] in
            self?.enterEmojiSearch()
        }
        emoji.onKeyFeedback = { [weak self] isModifier in
            if isModifier {
                self?.viewModel.feedback.playModifierTap()
            } else {
                self?.viewModel.feedback.playKeyTap()
            }
        }
        emoji.onLongPressFeedback = { [weak self] in
            self?.viewModel.feedback.playLongPressActivate()
        }
        emoji.onSelectionTick = { [weak self] in
            self?.viewModel.feedback.playSelectionTick()
        }
        emojiView = emoji
        return emoji
    }

    /// Shows the emoji keyboard in place of the accessory bar + letters (same total height).
    private func showEmojiKeyboard() {
        let token = KeyboardSignpost.begin(.emojiOpen)
        defer { KeyboardSignpost.end(.emojiOpen, token) }
        guard let emoji = ensureEmojiView() else { return }
        viewModel.flushPendingEdits()
        viewModel.closeBarPanel()
        let wasHidden = emojiPanel == .hidden
        endEmojiSearchDelete()
        gridView.cancelAllTouches()
        if wasHidden { emoji.reloadRecents() }
        emojiPanel = .browse
        emojiSearchWatch = nil
        emoji.setMode(.browse)

        NSLayoutConstraint.deactivate(emojiSearchConstraints + [gridTopToEmoji].compactMap { $0 })
        NSLayoutConstraint.activate(emojiBrowseConstraints + [gridTopToAccessory].compactMap { $0 })
        emoji.isHidden = false
        view.bringSubviewToFront(emoji)
        accessoryHostingController?.view.isHidden = true
        gridView.isHidden = true
        applyKeyboardHeight()
        syncGridFromViewModel()
        AppGroupConfig.appendLog("KeyboardExt", "Emoji keyboard opened (\(EmojiMemoryProbe.summary()))")
    }

    /// iOS emoji search: the field + one results row on top, the letter keyboard typing into it below.
    private func enterEmojiSearch() {
        guard let emoji = emojiView, emojiPanel == .browse else { return }
        emojiPanel = .search
        emojiSearchWatch = EmojiSearchHostWatch(before: field.contextBefore,
                                                after: field.contextAfter)
        emoji.setMode(.search)
        NSLayoutConstraint.deactivate(emojiBrowseConstraints + [gridTopToAccessory].compactMap { $0 })
        NSLayoutConstraint.activate(emojiSearchConstraints + [gridTopToEmoji].compactMap { $0 })
        accessoryHostingController?.view.isHidden = true
        gridView.isHidden = false
        applyKeyboardHeight()
        syncGridFromViewModel()
    }

    /// Returns to the letters keyboard (ABC).
    private func showLettersKeyboard(resync: Bool) {
        guard emojiPanel != .hidden, let emoji = emojiView else { return }
        endEmojiSearchDelete()
        emoji.cancelInteractions()
        emoji.setMode(.browse)
        emoji.isHidden = true
        emoji.purgeCaches()
        emojiPanel = .hidden
        emojiSearchWatch = nil
        NSLayoutConstraint.deactivate(emojiBrowseConstraints + emojiSearchConstraints + [gridTopToEmoji].compactMap { $0 })
        NSLayoutConstraint.activate([gridTopToAccessory].compactMap { $0 })
        accessoryHostingController?.view.isHidden = false
        gridView.isHidden = false
        applyKeyboardHeight()
        emoji.samplePeakFootprint()
        AppGroupConfig.appendLog("KeyboardExt", String(format: "Emoji keyboard closed (%@, peak while open=%.1fMB, glyphs rendered=%d)", EmojiMemoryProbe.summary(), Double(emoji.peakFootprintBytes) / 1_048_576, EmojiGlyphRenderer.shared.renderCount))
        if resync {
            // Emoji were inserted behind the view model's back: resync its word shadow / auto-cap / suggestions.
            viewModel.handleTextDidChange(traits: field.traits)
        }
        syncGridFromViewModel()
    }

    /// Ends emoji search for the letters keyboard when the host's text changed without the keyboard: Messages' send
    /// button cleared the field, or a tap moved the cursor. Search would otherwise keep taking every key while the
    /// host's caret blinks (device report, 2026-11-26). A tap that leaves the cursor where it was tells the keyboard
    /// nothing, so it can't end search.
    private func endEmojiSearchIfHostChanged(resync: Bool) {
        guard emojiPanel == .search, isShownOrAppearing else { return }
        let before = field.contextBefore
        let after = field.contextAfter
        let changed = emojiSearchWatch?.isHostChange(before: before, after: after, now: CACurrentMediaTime()) ?? true
        guard changed else { return }
        AppGroupConfig.appendLog("KeyboardExt", "Emoji search ended: the host's text changed")
        showLettersKeyboard(resync: resync)
    }

    private func appendToEmojiSearch(_ text: String) {
        guard let emoji = emojiView else { return }
        emoji.setSearchQuery(emoji.searchQuery + text.lowercased())
        syncGridFromViewModel()
    }

    private func deleteEmojiSearchCharacter() {
        guard let emoji = emojiView, !emoji.searchQuery.isEmpty else { return }
        emoji.setSearchQuery(String(emoji.searchQuery.dropLast()))
        syncGridFromViewModel()
    }

    private func beginEmojiSearchDelete() {
        viewModel.feedback.playModifierTap()
        deleteEmojiSearchCharacter()
        emojiSearchDeleteTimer?.invalidate()
        emojiSearchDeleteTimer = Timer.scheduledTimer(withTimeInterval: 0.36, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.emojiSearchDeleteTimer = Timer.scheduledTimer(withTimeInterval: 0.075, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.viewModel.feedback.playSelectionTick()
                        self?.deleteEmojiSearchCharacter()
                    }
                }
            }
        }
    }

    private func endEmojiSearchDelete() {
        emojiSearchDeleteTimer?.invalidate()
        emojiSearchDeleteTimer = nil
    }

    private func applyKeyboardHeight() {
        applyLayoutMetrics()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        OwnKeyConnection.cancelAll() // this iPhone finishes the cleanup
        viewModel.dictationMemoryWarning() // mid-dictation: hold what was heard, then finish now
        EmojiGlyphRenderer.shared.purge()
        viewModel.releaseCaches()
        clipboardSource.capture.releaseMemory()
        gridView.releaseSwipeTrail(backOff: true)
        KeyboardLookCaches.removeAll()
        releaseHiddenPanels()
        if viewModel.webViewEngine.hasIdleCapture { viewModel.webViewEngine.releaseCapture() }
        viewModel.webViewEngine.releaseRecognizer()
        KeyboardParakeet.shared.handleMemoryWarning()
        SwipeDecoder.queue.async { SwipeNetwork.shared.unload(backOff: true) } // back when the keyboard next appears
        AppGroupConfig.appendLog("KeyboardExt", "Memory warning: purged caches")
    }

    private func releaseHiddenPanels() {
        releaseHiddenEmojiView()
        if viewModel.barTools.panel == nil { removeBarPanelHost() }
    }

    /// Lets go of what typing doesn't need when little memory is left, before iOS ends the keyboard (`KeyboardMemoryGuard`).
    private func checkMemory(_ moment: KeyboardMemoryGuard.Moment) {
        KeyboardRunRecord.shared.noteUse()
        let memory = ProcessMemory.now()
        guard memory.available > 0, memory.available < KeyboardMemoryGuard.low else { return }
        var held: Set<KeyboardMemoryGuard.Item> = []
        if gridView.hasGlassTrail { held.insert(.glassTrail) }
        if (emojiView != nil && emojiPanel == .hidden) || (barPanelHost != nil && viewModel.barTools.panel == nil) { held.insert(.panels) }
        if viewModel.webViewEngine.hasIdleCapture { held.insert(.capture) }
        if SwipeNetwork.shared.loadState == .loaded { held.insert(.swipeNetwork) }
        if NeuralPredictor.shared.loadState == .loaded { held.insert(.neural) }
        if KeyboardParakeet.shared.isLoaded || KeyboardParakeet.shared.isLoading { held.insert(.speechModel) }
        let isDictating = viewModel.state != .idle || viewModel.webViewEngine.isInUse || KeyboardParakeet.shared.isTranscribing
            || viewModel.heldChip?.phase == .transcribing
        let items = KeyboardMemoryGuard.toShed(available: memory.available, held: held, isDictating: isDictating)
        guard !items.isEmpty else { return }
        for item in items {
            switch item {
            case .glassTrail:
                gridView.releaseSwipeTrail(backOff: true)
                KeyboardLookCaches.removeAll()
            case .panels:
                releaseHiddenPanels()
                EmojiGlyphRenderer.shared.purge()
            case .capture: viewModel.webViewEngine.releaseCapture()
            case .swipeNetwork: SwipeDecoder.queue.async { SwipeNetwork.shared.unload(backOff: true) }
            case .neural: NeuralPredictor.shared.unload(backOff: true)
            case .speechModel: KeyboardParakeet.shared.handleMemoryWarning()
            }
        }
        AppGroupConfig.appendLog("KeyboardExt", "Short of memory (\(moment.rawValue)) \(memory): let go of the "
                                 + items.map(\.rawValue).joined(separator: ", "))
    }

    /// Drops the emoji keyboard's view hierarchy while it isn't shown (it is rebuilt on the next open).
    private func releaseHiddenEmojiView() {
        guard emojiPanel == .hidden, let emoji = emojiView else { return }
        NSLayoutConstraint.deactivate(emojiBrowseConstraints + emojiSearchConstraints + [gridTopToEmoji].compactMap { $0 })
        emojiBrowseConstraints = []
        emojiSearchConstraints = []
        gridTopToEmoji = nil
        emoji.removeFromSuperview()
        emojiView = nil
    }

    // MARK: - Touch Delivery Chain (System Gesture Gates + Telemetry Observer)

    /// Keyboard extensions live in a window whose ancestors carry system gesture recognizers
    /// (e.g. `_UISystemGestureGateGestureRecognizer`, screen-edge / platter gestures). With the UIKit
    /// default `delaysTouchesBegan` / `delaysTouchesEnded`, a touch is withheld from the grid until those
    /// recognizers FAIL — and if one RECOGNIZES, the withheld touch is never delivered at all (no
    /// `touchesBegan`, no `touchesCancelled`: the key never lights up and nothing is typed). Apple's own
    /// keyboard is not hosted behind these gates. Turn the delays off so every touch reaches the grid
    /// immediately; cancellations that still happen are salvaged in `touchesCancelled`.
    private func configureTouchDeliveryChain(reason: String) {
        guard let window = view.window else { return }

        if telemetry.isEnabled {
            if arrivalObserver?.view !== window {
                if let old = arrivalObserver {
                    old.view?.removeGestureRecognizer(old)
                }
                let observer = TouchArrivalObserver(gridView: gridView)
                window.addGestureRecognizer(observer)
                arrivalObserver = observer
            }
        } else if let observer = arrivalObserver {
            observer.view?.removeGestureRecognizer(observer)
            arrivalObserver = nil
        }

        let chain = TouchTelemetry.ancestorRecognizers(from: gridView)
        guard gateSignature(window: window, chain: chain) != lastGateSignature else { return }

        if telemetry.isEnabled {
            telemetry.recordRecognizerInventory(from: gridView, reason: "before(\(reason)) relax=\(AppGroupConfig.relaxSystemTouchGates)")
            for (owner, gr) in chain {
                if let orig = originalDelayFlags[ObjectIdentifier(gr)] {
                    telemetry.record("GR   orig on=\(owner) \(type(of: gr)) delayB=\(orig.began ? 1 : 0) delayE=\(orig.ended ? 1 : 0)")
                }
            }
        }

        var changed = 0
        let relax = AppGroupConfig.relaxSystemTouchGates
        for (_, gr) in chain {
            let id = ObjectIdentifier(gr)
            if originalDelayFlags[id] == nil {
                originalDelayFlags[id] = (gr.delaysTouchesBegan, gr.delaysTouchesEnded)
            }
            let orig = originalDelayFlags[id] ?? (gr.delaysTouchesBegan, gr.delaysTouchesEnded)
            let wantBegan = relax ? false : orig.began
            let wantEnded = relax ? false : orig.ended
            if gr.delaysTouchesBegan != wantBegan {
                gr.delaysTouchesBegan = wantBegan
                changed += 1
            }
            if gr.delaysTouchesEnded != wantEnded {
                gr.delaysTouchesEnded = wantEnded
                changed += 1
            }
        }

        if changed > 0 {
            AppGroupConfig.appendLog("KeyboardExt", "\(relax ? "Relaxed" : "Restored") \(changed) touch delay flag(s) on \(chain.count) ancestor recognizer(s) (\(reason))")
            telemetry.record("GR \(relax ? "relaxed" : "restored") \(changed) delay flag(s)")
        }

        lastGateSignature = gateSignature(window: window, chain: TouchTelemetry.ancestorRecognizers(from: gridView))
    }

    private func gateSignature(window: UIWindow, chain: [(owner: String, recognizer: UIGestureRecognizer)]) -> String {
        "\(ObjectIdentifier(window).hashValue)|" + chain.map {
            "\($0.owner):\(ObjectIdentifier($0.recognizer).hashValue):\($0.recognizer.delaysTouchesBegan):\($0.recognizer.delaysTouchesEnded)"
        }.joined(separator: ",")
    }

    /// Fills every keyboard surface with the 1% touchable color (see `KeyboardTouchSurface`).
    /// Build with `OTHER_SWIFT_FLAGS='$(inherited) -DTRANSPARENT_TOUCH_SURFACE'` to reproduce the pre-fix
    /// fully-clear surfaces (Simulator A/B: gap taps between keys are then silently dropped by iOS).
    private func applyTouchSurface() {
        var color = KeyboardTouchSurface.color
        #if TRANSPARENT_TOUCH_SURFACE
        color = .clear
        #endif
        view.backgroundColor = color
        accessoryHostingController?.view.backgroundColor = color
        gridView.backgroundColor = color
    }

    private func telemetrySessionInfo() -> String {
        let screen = view.window?.windowScene?.screen
        let fps = screen?.maximumFramesPerSecond ?? 0
        let size = view.bounds.size
        return "ios=\(UIDevice.current.systemVersion) model=\(UIDevice.current.model) view=\(Int(size.width))x\(Int(size.height)) fps=\(fps) relaxGates=\(AppGroupConfig.relaxSystemTouchGates) fullAccess=\(hasFullAccess) autocorrect=\(AppGroupConfig.autocorrectEnabled) popups=\(AppGroupConfig.keyPopupsEnabled) haptics=\(AppGroupConfig.hapticStrength) sound=\(AppGroupConfig.keyClickSound)"
    }

    // MARK: - Helpers

    private func applyLayoutMetrics() {
        let metrics = viewModel.layoutMetrics
        var changed = false
        var totalHeight = metrics.totalHeight
        if emojiPanel == .browse {
            // Apple's emoji keyboard is taller than the letters keyboard; match it for bigger tap targets.
            totalHeight += EmojiKeyboardView.browseExtraHeight
        } else if emojiPanel == .search {
            // Emoji search: the search field + results row replace the suggestion bar above the letters.
            totalHeight += EmojiKeyboardView.searchModeHeight - metrics.suggestionBarHeight
        } else if let panel = viewModel.barTools.panel, barPanelHost?.view.isHidden == false {
            totalHeight += panel.extraHeight
        }
        if photoPickerRaised { totalHeight = max(totalHeight, PhotoTextScanner.pickerHeight) }
        if let heightConstraint, abs(heightConstraint.constant - totalHeight) > 0.25 {
            heightConstraint.constant = totalHeight
            changed = true
        }
        if let barHeightConstraint, abs(barHeightConstraint.constant - metrics.suggestionBarHeight) > 0.25 {
            barHeightConstraint.constant = metrics.suggestionBarHeight
            changed = true
        }
        if changed {
            view.setNeedsLayout()
        }
    }

    /// The look every view below reads (Shared/KeyboardLook.swift).
    private func applyKeyboardLook() {
        let look = KeyboardLook(AppGroupConfig.keyColorTheme)
        guard shownLook != look else { return }
        view.traitOverrides.keyboardLook = look
        shownLook = look
    }

    /// The look, and light or dark: a host that asks for a dark keyboard (`keyboardAppearance = .dark`) gets the dark
    /// palette even in light mode, like Apple's keyboard.
    private func applyKeyboardAppearance() {
        applyKeyboardLook()
        applyLightOrDark(field.traits)
    }

    /// A field's first answer counts for as long as it has the focus. As the person leaves an app, iOS shows it for a moment in the
    /// opposite of the phone's light or dark, and the field goes on saying that after they come back with the keyboard up (seen in
    /// the simulator, iOS 27.3): white letters on the light keyboard. So the field that comes back keeps the answer from before.
    private func applyLightOrDark(_ traits: FieldTraits) {
        let document = field.document
        if document == nil || document != answeredDocument {
            let now = CACurrentMediaTime()
            if let leftField, let hostLeftAt, abs(hostLeftAt - leftField.at) < 3, now < backUntil,
               leftField.isSame(traits: traits, before: textToKnowAField(by: traits)) {
                asksForDark = leftField.asksForDark
                // Another field with the same settings and text says for itself.
                if backUntil == .infinity { backUntil = now + 1 }
            } else {
                // While the phone is dark every field says so, and the keyboard is dark by itself.
                asksForDark = traits.keyboardAppearance == .dark && traitCollection.userInterfaceStyle != .dark
            }
            if !traits.isBlank { answeredDocument = document } // a blank field says nothing yet
        }
        let style: UIUserInterfaceStyle = asksForDark ? .dark : .unspecified
        if view.overrideUserInterfaceStyle != style {
            view.overrideUserInterfaceStyle = style
        }
    }

    /// The host went to the background, before `viewWillDisappear`, after it or without it.
    func hostWentToTheBackground() {
        hostLeftAt = CACurrentMediaTime()
        if isShownOrAppearing { noteLeftField() }
    }

    private func noteLeftField() {
        let traits = field.traits
        leftField = LeftField(traits: traits, before: textToKnowAField(by: traits), asksForDark: asksForDark, at: CACurrentMediaTime())
        backUntil = .infinity
    }

    /// Nil, and not read, in a private field, in one that hasn't said what it is, and in Incognito.
    private func textToKnowAField(by traits: FieldTraits) -> String? {
        traits.role.isSensitive || traits.isBlank || viewModel.isIncognito ? nil : field.contextBefore
    }

    private var asksForDark = false
    private var answeredDocument: UUID?
    private(set) var leftField: LeftField?
    private var hostLeftAt: CFTimeInterval?
    private var backUntil = CFTimeInterval.infinity

    private var shownLook = KeyboardLook.iPhone
}

/// Handles taps on the suggestion bar in UIKit. Taps on the SwiftUI bar never reached the extension (its layers
/// are fully transparent between the labels), so this 1%-tinted layer receives them and the bar's interactive areas (three suggestion slots or "Undo Cleanup", dictation mic, "•••", recording ✕ / ✓) are hit
/// here by position, using the same geometry the SwiftUI bar draws with (`KeyboardView.slotsRange`).
final class SuggestionTapLayer: UIView {
    /// Weak: UIKit may still end a touch here after the keyboard, and its view model, are gone.
    private weak var viewModel: KeyboardViewModel?
    weak var barView: UIView?
    private var downZone: Zone?
    private var downPoint: CGPoint = .zero
    private var downTime: CFTimeInterval = 0
    /// Mic press in progress: when it began and whether it started a recording (push-to-talk).
    private var micPress: (began: CFTimeInterval, startedRecording: Bool)?
    private var holdTimer: Timer?
    /// `UIInputViewController.handleInputModeList(from:with:)`, for the 🔑 chip.
    var inputModeListHandler: ((UIView, UIEvent) -> Void)?

    enum Zone: Equatable {
        case slot(Int), mic, more, cancel, confirm, dismissError, undoCleanup, pasteDictation, dismissHeldDictation
        case autoFill, autoFillCompanion
        case notice, selectionAction(Int), styleChip, languageChip, trayClose, trayItem(Int), trayNext
        case keys // keys: Restore / Undo notices (KeysBarContent)
    }
    /// Touch and hold on a suggestion adds it to the dictionary (after Hex); the tap is then not applied.
    private var slotHoldTimer: Timer?
    private var slotHoldFired = false
    static let slotHoldDuration: TimeInterval = 0.5

    init(viewModel: KeyboardViewModel) {
        self.viewModel = viewModel
        super.init(frame: .zero)
        // Must not be fully transparent: iOS drops keyboard-extension touches on fully transparent pixels before
        // any process sees them (the same rule as the key grid's gaps). This is why taps on the SwiftUI bar,
        // whose layers are clear, never arrived.
        backgroundColor = KeyboardTouchSurface.color
        isMultipleTouchEnabled = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let barView, !barView.isHidden, !isHidden, bounds.contains(point), zone(at: point) != nil else { return nil }
        return self
    }

    func zone(at point: CGPoint) -> Zone? {
        guard let viewModel else { return nil }
        let width = bounds.width
        let m = viewModel.layoutMetrics
        switch viewModel.state {
        case .idle:
            if let selection = viewModel.textSelection {
                guard selection.phase == .actions else { return nil }
                let ranges = KeyboardView.selectionActionRanges(width: width, metrics: m,
                                                                count: viewModel.textSelectionActions.count)
                return ranges.firstIndex { $0.contains(point.x) }.map { .selectionAction($0) }
            }
            let slots = KeyboardView.slotsRange(width: width, metrics: m)
            if point.x >= slots.upperBound && point.x <= slots.upperBound + KeyboardView.micButtonWidth {
                return viewModel.isPrivacyMode ? nil : .mic
            }
            if m.isWide && point.x < slots.lowerBound { return point.x < m.sideMargin + 50 ? .more : nil }
            if !m.isWide && point.x < slots.lowerBound { return .more } // the phone bar's ••• (bar tools)
            guard slots.contains(point.x) else { return nil }
            if let keysContent = viewModel.keysBarContent { return keysContent.isTappable ? .keys : nil } // keys
            if viewModel.barNotice != nil { return .notice }
            if viewModel.showsAutoFillChip {
                // [🔑 Passwords | 📋 Paste Code] in verification-code fields.
                if viewModel.autoFillCompanionChip != nil, point.x > (slots.lowerBound + slots.upperBound) / 2 {
                    return .autoFillCompanion
                }
                return .autoFill
            }
            if viewModel.cleanupUndo != nil { return .undoCleanup }
            if let chip = viewModel.heldChip { // the held dictation's chip: Paste, and ✕ at its end
                if point.x >= slots.upperBound - HeldDictationChipView.dismissWidth { return .dismissHeldDictation }
                return chip.phase == .ready ? .pasteDictation : nil
            }
            let slotWidth = (slots.upperBound - slots.lowerBound) / 3
            let index = min(2, max(0, Int((point.x - slots.lowerBound) / max(1, slotWidth))))
            return KeyboardView.slotSuggestions(viewModel.suggestions)[index] == nil ? nil : .slot(index)
        case .recording:
            let pad = max(6, m.sideMargin)
            if viewModel.dictationTray != .none {
                let tray = KeyboardView.trayRanges(width: width, metrics: m)
                if tray.close.contains(point.x) || point.x < tray.close.lowerBound { return .trayClose }
                if tray.next.contains(point.x) || point.x > tray.next.upperBound {
                    return viewModel.trayPageCount > 1 ? .trayNext : nil
                }
                guard let i = tray.items.firstIndex(where: { $0.contains(point.x) }),
                      i < viewModel.trayPageItems.count else { return nil }
                return .trayItem(i)
            }
            let chips = KeyboardView.recordingChipRanges(width: width, metrics: m)
            if chips.style.contains(point.x) { return .styleChip }
            if chips.language.contains(point.x) { return .languageChip }
            if point.x < chips.style.lowerBound - 2 { return .cancel }
            if point.x > chips.language.upperBound + 2 { return .confirm }
            return nil
        case .transcribing, .cleaningUp:
            let pad = max(6, m.sideMargin)
            if point.x < pad + 50 { return .cancel }
            return nil
        case .error:
            return point.x > width - max(6, m.sideMargin) - 50 ? .dismissError : nil
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        downZone = touches.first.flatMap { zone(at: $0.location(in: self)) }
        downPoint = touches.first?.location(in: self) ?? .zero
        downTime = CACurrentMediaTime()
        showPressed(downZone)
        if downZone == .autoFill, let event {
            // Same behaviour as 🌐: tap = next keyboard, hold = the keyboard list.
            viewModel?.feedback.playModifierTap()
            inputModeListHandler?(self, event)
            return
        }
        slotHoldFired = false
        slotHoldTimer?.invalidate()
        if case .slot(let index) = downZone {
            slotHoldTimer = Timer.scheduledTimer(withTimeInterval: Self.slotHoldDuration, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.downZone == .slot(index), let viewModel = self.viewModel,
                          let suggestion = KeyboardView.slotSuggestions(viewModel.suggestions)[index] else { return }
                    self.slotHoldFired = true
                    // Touch and hold the 📋 chip: the clipboard panel (bar tools).
                    if case .chip(.paste) = suggestion.kind, viewModel.hasFullAccess {
                        viewModel.feedback.playLongPressActivate()
                        viewModel.openClipboardPanel()
                        return
                    }
                    viewModel.addSuggestionToDictionary(suggestion)
                }
            }
        }
        if downZone == .mic, let viewModel {
            // Start on touch-down; holding turns it into push-to-talk (release inserts).
            let started = viewModel.micPressBegan()
            micPress = (CACurrentMediaTime(), started)
            holdTimer?.invalidate()
            holdTimer = Timer.scheduledTimer(withTimeInterval: KeyboardViewModel.pushToTalkThreshold, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.viewModel?.micPressReachedHoldThreshold() }
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if downZone == .autoFill, let event { inputModeListHandler?(self, event) }
    }

    private func endMicPress() {
        holdTimer?.invalidate()
        holdTimer = nil
        guard let press = micPress else { return }
        micPress = nil
        viewModel?.micPressEnded(heldFor: CACurrentMediaTime() - press.began, startedRecording: press.startedRecording)
    }

    /// The dictation bar draws ✕ / ✓ pressed while a finger is on them.
    private func showPressed(_ zone: Zone?) {
        let control: BarControl?
        switch zone {
        case .cancel: control = .cancel
        case .confirm: control = .confirm
        default: control = nil
        }
        if let viewModel, viewModel.pressedBarControl != control { viewModel.pressedBarControl = control }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { downZone = nil }
        showPressed(nil)
        slotHoldTimer?.invalidate()
        slotHoldTimer = nil
        if slotHoldFired { slotHoldFired = false; return }
        if downZone == .mic {
            endMicPress()
            return
        }
        if downZone == .autoFill {
            if let event { inputModeListHandler?(self, event) }
            return
        }
        guard let touch = touches.first, let down = downZone, zone(at: touch.location(in: self)) == down else { return }
        perform(down)
    }

    private func perform(_ down: Zone) {
        guard let viewModel else { return }
        // A swiped word still on its way goes in first. `applySuggestion` does it itself, after noting which suggestion was tapped.
        if case .slot = down {} else { viewModel.flushPendingEdits() }
        switch down {
        case .slot(let index):
            if let suggestion = KeyboardView.slotSuggestions(viewModel.suggestions)[index] {
                viewModel.applySuggestion(suggestion)
            }
        case .mic: viewModel.toggleDictation()
        case .more: viewModel.toggleMoreMenu()
        case .cancel: viewModel.cancelDictation()
        case .confirm: viewModel.confirmDictationFromTap() // voice: a double tap turns on open mic
        case .dismissError: viewModel.dismissError()
        case .undoCleanup: viewModel.undoCleanup()
        case .pasteDictation: viewModel.pasteRecoverableDictation()
        case .dismissHeldDictation: viewModel.dismissHeldDictation()
        case .autoFill: viewModel.useAutoFillKeyboard()
        case .autoFillCompanion:
            if let chip = viewModel.autoFillCompanionChip { viewModel.applySuggestion(chip) }
        case .notice: viewModel.performBarNoticeAction()
        case .selectionAction(let index):
            let actions = viewModel.textSelectionActions
            if actions.indices.contains(index) { viewModel.performTextSelectionAction(actions[index]) }
        case .styleChip: viewModel.toggleDictationTray(.style)
        case .languageChip: viewModel.toggleDictationTray(.language)
        case .trayClose: viewModel.closeDictationTray()
        case .trayItem(let index): viewModel.selectTrayItem(atPageIndex: index)
        case .trayNext: viewModel.nextTrayPage()
        case .keys: viewModel.keys.performBarAction()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { downZone = nil }
        showPressed(nil)
        slotHoldTimer?.invalidate()
        slotHoldTimer = nil
        if slotHoldFired { slotHoldFired = false; return }
        if downZone == .mic {
            endMicPress()
            return
        }
        // SALVAGE (as in the key grid): a system / ancestor gesture recognizer near the keyboard's top edge can
        // claim the touch and cancel it. A short, stationary tap on a bar zone is still a real tap.
        guard let down = downZone, let touch = touches.first else { return }
        let point = touch.location(in: self)
        let held = CACurrentMediaTime() - downTime
        let travel = hypot(point.x - downPoint.x, point.y - downPoint.y)
        if held < 0.6, travel <= 18, zone(at: point) == down {
            AppGroupConfig.appendLog("KeyboardExt", "Suggestion bar tap salvaged from a cancel (\(down))")
            perform(down)
        }
    }
}

/// os_log for the controller's lifecycle (appear / disappear / view-hierarchy health).
enum KeyboardLifecycleLog {
    static let logger = Logger(subsystem: "com.sanskarthapa.aere.keyboard", category: "lifecycle")
}

/// A snapshot of whether the keyboard is drawable: the bar and grid are in the input view, visible and sized.
struct KeyboardViewHealth: Equatable {
    var viewVisible: Bool
    var hasWindow: Bool
    var barInHierarchy: Bool
    var gridInHierarchy: Bool
    var tapLayerInHierarchy: Bool
    var barVisible: Bool
    var gridVisible: Bool
    var emojiPanelShown: Bool
    var viewSize: CGSize
    var barSize: CGSize
    var gridSize: CGSize
    var gridKeyCount: Int
    var dictationState: String

    /// On the letters keyboard the bar and the grid must both show; the emoji panel replaces them (browse) or
    /// the bar (search). Sizes count only once the view is laid out in a window.
    var isHealthy: Bool {
        guard viewVisible, barInHierarchy, gridInHierarchy, tapLayerInHierarchy else { return false }
        if emojiPanelShown { return true }
        guard barVisible, gridVisible else { return false }
        guard hasWindow, viewSize.width > 1 else { return true }
        return barSize.height > 1 && barSize.width > 1 && gridSize.height > 1 && gridSize.width > 1 && gridKeyCount > 0
    }

    var summary: String {
        func size(_ s: CGSize) -> String { "\(Int(s.width))x\(Int(s.height))" }
        return "view=\(size(viewSize))\(viewVisible ? "" : " HIDDEN")\(hasWindow ? "" : " noWindow")"
            + " bar=\(barInHierarchy ? size(barSize) : "MISSING")\(barVisible ? "" : " hidden")"
            + " grid=\(gridInHierarchy ? size(gridSize) : "MISSING")\(gridVisible ? "" : " hidden") keys=\(gridKeyCount)"
            + "\(tapLayerInHierarchy ? "" : " tapLayer=MISSING")\(emojiPanelShown ? " emoji" : "") state=\(dictationState)"
    }
}

extension KeyboardDictationState {
    /// The case name only (an error's message stays out of logs).
    var logName: String {
        switch self {
        case .idle: return "idle"
        case .recording: return "recording"
        case .transcribing: return "transcribing"
        case .cleaningUp: return "cleaningUp"
        case .error: return "error"
        }
    }
}

// MARK: - voice: host calls for live words in the field and edits by voice (VoiceDictation.swift)

extension KeyboardViewController {
    func wireVoiceCallbacks() {
        let voice = viewModel.voice
        voice.setMarkedText = { [weak self] text in
            guard let self, self.canWriteToHost else { return }
            self.field.setMarked(text)
        }
        voice.unmarkText = { [weak self] in
            guard let self, self.canWriteToHost else { return }
            self.field.unmark()
        }
        // Only while shown (see the context providers).
        voice.selectedText = { [weak self] in
            guard let self, self.isShownOrAppearing else { return nil }
            return self.field.selectedText
        }
        voice.documentIdentifier = { [weak self] in
            guard let self, self.isShownOrAppearing else { return nil }
            return self.field.document // nil without a host connection, where the Swift getter traps
        }
    }
}
