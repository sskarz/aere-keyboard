import UIKit

// MARK: - Touchable Transparent Surface

/// iOS drops a touch to a keyboard extension before it ever reaches the process if it lands on a FULLY
/// transparent pixel (undocumented; see Tasty Imitation Keyboard's ForwardingView, KeyboardKit's
/// `Color.clearInteractable`, LIME IME's IOS_MISS_KEY.md, Apple Developer Forums thread 702798).
/// With a `.clear` grid, every fast thumb tap that landed in the gaps between keycaps vanished with no
/// touch event at all, while slow taps on key centers always worked. A 1% alpha fill is invisible but
/// makes every point of the keyboard hit-testable. The tint follows the appearance (white over the light
/// platter, black over the dark one) so the extension's rectangle never shows as a lighter band in dark mode.
enum KeyboardTouchSurface {
    static let color = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.0, alpha: 0.01) : UIColor(white: 1.0, alpha: 0.01)
    }
}


private struct KeyLayoutItem {
    let kind: NativeKeyKind
    let visualFrame: CGRect
    let hitFrame: CGRect
    /// Invisible key (the split layout's space halves are drawn as bare platter, like Apple's).
    var isGhost: Bool = false
}


// MARK: - Ultra-Fast Multi-Touch Rollover UIKit Keyboard Grid

@MainActor
final class NativeKeyboardGridView: UIView {
    // MARK: - Configuration State
    var page: KeyboardPage = .letters { didSet { if oldValue != page { rebuildKeys() } } }
    var shiftState: ShiftState = .lowercase { didSet { if oldValue != shiftState { refreshShiftAppearance() } } }
    var showNumberRow: Bool = false { didSet { if oldValue != showNumberRow { rebuildKeys() } } }
    var showGlobeKey: Bool = true { didSet { if oldValue != showGlobeKey { rebuildKeys() } } }
    // EMOJI: emoji key in the bottom row. With `needsInputModeSwitchKey == false` (emoji is the only other
    // keyboard) it replaces the globe like iOS; otherwise it sits right after the globe and space shrinks.
    var showEmojiKey: Bool = false { didSet { if oldValue != showEmojiKey { rebuildKeys() } } }
    var needsInputModeSwitchKey: Bool = true { didSet { if oldValue != needsInputModeSwitchKey { rebuildKeys() } } }
    /// Several typing languages: the globe is drawn as the language key even where iOS draws its own globe (the
    /// emoji key then sits beside it, as when iOS needs ours).
    var showsLanguageKey: Bool = false { didSet { if oldValue != showsLanguageKey { rebuildKeys() } } }
    private var needsGlobeSlot: Bool { needsInputModeSwitchKey || showsLanguageKey }
    var splitKeyboardEnabled: Bool = true { didSet { if oldValue != splitKeyboardEnabled { rebuildKeys() } } }
    /// The user's bottom row and key height (Layout › Bottom Row in the app). nil draws the built-in row from
    /// `showGlobeKey` / `showEmojiKey` exactly as before. The globe is put back at layout time whenever
    /// `needsInputModeSwitchKey` is true, whatever the layout says.
    var bottomRowLayout: BottomRowLayout? { didSet { if oldValue != bottomRowLayout { rebuildKeys() } } }

    /// Points the user's key height adds to every key row.
    private var keyHeightOffset: CGFloat { CGFloat(bottomRowLayout?.heightPreset.keyHeightOffset ?? 0) }
    /// Digit hints in the corner of q–p (and digits in their long-press alternates). Off by default:
    /// Apple's keyboard has neither.
    var showTopRowDigitHints: Bool = false { didSet { if oldValue != showTopRowDigitHints { refreshKeyAppearance() } } }
    /// Which letter layout's flick rows the keys carry (`KeyFlicks.rows`). Set by whoever sets the letter layout.
    var flickLayout: KeyFlickLayout = .qwerty { didSet { if oldValue != flickLayout { refreshKeyAppearance() } } }
    var micKeyState: MicKeyState = .idle { didSet { if oldValue != micKeyState { refreshMicKey() } } }
    var keyPopupsEnabled: Bool = true { didSet { if oldValue != keyPopupsEnabled { updatePressedLooks() } } }
    /// Current word prefix typed so far, used for subtle Apple-style seam hit-target biasing.
    var activeWordPrefix: String = "" {
        didSet {
            guard !isAskingAsAWordStart else { return }
            // The word is over without a key (a bar suggestion, a cleared field): so is waiting to see how it goes on.
            if waitingEmoji != nil, activeWordPrefix.isEmpty { forgetWaitingEmoji() }
            // French AZERTY's apostrophe key shows ’ right after a letter and ´ elsewhere (`FrenchApostropheKey`).
            guard letterLayout.language == .french, (oldValue.last?.isLetter == true) != (activeWordPrefix.last?.isLetter == true)
            else { return }
            refreshFrenchApostropheKey()
        }
    }
    /// The typing language's letter keys and long presses (`TypingLanguageLayout`); English is `KeyboardLayoutData`.
    var letterLayout: TypingLanguageLayout = .english {
        didSet {
            guard oldValue != letterLayout else { return }
            // Key flicks follow the letter rows (QWERTZ for German, AZERTY for French).
            flickLayout = KeyFlickLayout(rawValue: letterLayout.flickLayoutName) ?? .qwerty
            rebuildKeys()
        }
    }
    /// Shown on the space bar for a moment after the typing language changes (Apple shows the language's name).
    var spaceBarLabel: String? { didSet { if oldValue != spaceBarLabel { refreshSpaceKey() } } }
    var returnKeyAppearance: ReturnKeyAppearance = .from(.default) {
        didSet {
            if oldValue != returnKeyAppearance {
                refreshReturnKey()
            }
        }
    }

    /// Delete-swipe, symbols on letters, one-handed mode, Incognito and the editing panel (KeysFeatures.swift).
    var keysConfig = KeysGridConfiguration() {
        didSet {
            guard oldValue != keysConfig else { return }
            if !keysConfig.learnsTouches { discardPendingTaps() }
            if oldValue.oneHandedSide != keysConfig.oneHandedSide || oldValue.keyColors != keysConfig.keyColors {
                rebuildKeys()
            } else if oldValue.showSymbolHints != keysConfig.showSymbolHints || oldValue.showsIncognito != keysConfig.showsIncognito
                        || oldValue.keyFlicks != keysConfig.keyFlicks {
                refreshKeyAppearance()
            }
            if oldValue.swipeTrail != keysConfig.swipeTrail { releaseSwipeTrail() }
            if oldValue.editingPanel != keysConfig.editingPanel { updateEditingPanel() }
        }
    }
    /// Receives the delete-swipe, editing panel and one-handed rail events.
    weak var keysActions: KeysGridActions?
    /// The strip beside the one-handed keys, and the editing panel over the keys (nil while not shown).
    var oneHandedRail: OneHandedRailView?
    var editingPanelView: KeyboardEditingPanelView?

    /// True whenever the keyboard width is wide enough for unfolded / split layout (e.g. iPhone Duo open).
    private(set) var isWideLayout: Bool = false

    /// Tests: lay out as a regular iPhone in landscape (true) or as the unfolded iPhone Duo (false) whatever the
    /// window says. nil (the keyboard): decided from the window's screen and its size class
    /// (`KeyboardLayoutMetrics.isPhoneLandscape`) on each layout pass; the keys are rebuilt only when it changes.
    var phoneLandscapeOverride: Bool? { didSet { if oldValue != phoneLandscapeOverride { rebuildKeys() } } }

    /// Whether a keyboard `width` wide in this window is a regular iPhone's in landscape.
    private func isPhoneLandscape(width: CGFloat) -> Bool {
        phoneLandscapeOverride ?? KeyboardLayoutMetrics.isPhoneLandscape(keyboardWidth: width, screen: window?.screen)
    }

    /// Geometry of the current layout (key sizes, gutters, insets), chosen by width class.
    private(set) var metrics = KeyboardLayoutMetrics.resolve(width: 402, showNumberRow: false, splitEnabled: true)

    /// Read-only layout snapshot for verifying key geometry in unit tests.
    var renderedKeyFrames: [(kind: NativeKeyKind, visualFrame: CGRect)] {
        keyItems.map { ($0.kind, $0.visualFrame) }
    }

    /// Read-only hit-frame snapshot for verifying zero-dead-zone coverage in unit tests.
    var renderedHitFrames: [(kind: NativeKeyKind, hitFrame: CGRect)] {
        keyItems.map { ($0.kind, $0.hitFrame) }
    }

    /// Read-only hit-target lookup for verifying touch routing in unit tests.
    func keyKind(at point: CGPoint) -> NativeKeyKind? {
        guard let idx = hitTestKeyIndex(at: point), idx < keyItems.count else { return nil }
        return keyItems[idx].kind
    }

    // MARK: - Swipe typing

    /// Slide to Type: a touch that starts on a letter key and travels ≥ 1 key width quickly becomes a swipe.
    var swipeTypingEnabled: Bool = true
    /// Whether spaces are typed here. In a password or an address a tap beside or under the space bar is never a missed one.
    var fieldTakesWords = true
    /// Called on lift with the swipe path, every centre of each letter key (`letterKeyPositions`) and the letter key
    /// width (all in view points).
    var onSwipeCompleted: (([CGPoint], [Character: [CGPoint]], CGFloat) -> Void)?
    /// Like `onSwipeCompleted`, with each point's `UITouch.timestamp` (pauses on keys help the decoder).
    /// Used instead of `onSwipeCompleted` when set.
    var onTimedSwipeCompleted: (([CGPoint], [TimeInterval], [Character: [CGPoint]], CGFloat) -> Void)?
    /// Puts in the word of a swipe still being worked out, which can change shift: before a touch is read, and before a letter gets
    /// its case (its touch may have begun during the swipe). Normally a few ms, and nothing without a pending swipe.
    var onFlushPendingSwipe: (() -> Void)?
    private var lastTapCommitTime: TimeInterval = 0
    /// The trail behind a swipe, made by the first one that shows it, or before it if it is glass (`prepareSwipeTrail`)
    /// (SwipeTrail.swift, GlassSwipeTrail.swift).
    private(set) var swipeTrail: (any SwipeTrailing)?
    /// After a memory warning: no glass trail until the keyboard next appears.
    private var glassTrailBackedOff = false

    /// Every centre of each rendered letter key (lowercase), left to right: the split keyboard draws G and V in both
    /// halves. What a swipe reports; `SwipePlane` makes one keyboard of them for the decoder.
    var letterKeyPositions: [Character: [CGPoint]] {
        var positions: [Character: [CGPoint]] = [:]
        for item in keyItems {
            guard let letter = item.kind.letter else { continue }
            positions[letter, default: []].append(CGPoint(x: item.visualFrame.midX, y: item.visualFrame.midY))
        }
        return positions
    }

    /// One centre per letter key (lowercase; of a letter drawn twice, the right half's).
    var letterKeyCenters: [Character: CGPoint] {
        var centers: [Character: CGPoint] = [:]
        for item in keyItems {
            if let letter = item.kind.letter { centers[letter] = CGPoint(x: item.visualFrame.midX, y: item.visualFrame.midY) }
        }
        return centers
    }

    /// Letter key pitch (centre distance of the first two neighbours in a letter row, else median width plus gap) used
    /// as the swipe distance unit. Not q→w: on AZERTY those are in different rows, one and a half keys apart.
    var letterKeyWidth: CGFloat {
        for (left, right) in zip(keyItems, keyItems.dropFirst()) where left.kind.letter != nil && right.kind.letter != nil {
            let a = left.visualFrame, b = right.visualFrame
            if abs(a.midY - b.midY) < 1, b.midX > a.midX, b.minX - a.maxX < a.width { return b.midX - a.midX }
        }
        let widths = keyItems.compactMap { $0.kind.letter != nil ? $0.visualFrame.width : nil }.sorted()
        guard !widths.isEmpty else { return 0 }
        return widths[widths.count / 2] + 6
    }

    /// The keyboard is up: makes a glass trail's views, hidden, so that the first swipe doesn't wait for them. The drawn trails
    /// cost next to nothing and wait for the swipe.
    func prepareSwipeTrail() {
        guard swipeTrail == nil, swipeTypingEnabled,
              case .glass = keysConfig.swipeTrail.drawingNow(backedOff: glassTrailBackedOff) else { return }
        makeSwipeTrail()
    }

    private func makeSwipeTrail() {
        guard swipeTrail == nil, keysConfig.swipeTrail != .off,
              let trail = keysConfig.swipeTrail.makeTrail(backedOff: glassTrailBackedOff) else { return }
        trail.attach(to: self)
        trail.lies(over: { [weak self] in self?.keyViews ?? [] }, dark: isDarkMode)
        swipeTrail = trail
    }

    /// (Not private for the tests.)
    func updateSwipeTrail(_ points: [CGPoint], times: [TimeInterval]) {
        makeSwipeTrail()
        swipeTrail?.show(points, times: times, theme: keysConfig.keyColors, dark: isDarkMode)
    }

    private func fadeSwipeTrail() {
        swipeTrail?.fade(animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// Another trail was picked, the keyboard goes away or memory is short: the next swipe makes it again. `backOff`: not as
    /// glass until `swipeTrailMayBeGlassAgain`, or the next move of a swipe under way would build it all again.
    func releaseSwipeTrail(backOff: Bool = false) {
        swipeTrail?.detach()
        swipeTrail = nil
        if backOff { glassTrailBackedOff = true }
    }

    /// Whether the trail's views are the system's glass, shown or waiting for a swipe.
    var hasGlassTrail: Bool {
        guard #available(iOS 26.0, *) else { return false }
        return swipeTrail is GlassSwipeTrailView
    }

    /// The keyboard appears.
    func swipeTrailMayBeGlassAgain() {
        guard glassTrailBackedOff else { return }
        glassTrailBackedOff = false
        releaseSwipeTrail()
    }

    private func beginSwipe(_ state: inout ActiveTouch, touchID: ObjectIdentifier, travel: CGFloat, sinceLastTap: TimeInterval) {
        state.isSwiping = true
        state.longPressWork?.cancel()
        state.longPressWork = nil
        if state.keyIndex < keyViews.count { keyViews[state.keyIndex].setPressed(false) }
        if popupOwnerTouch == touchID {
            popupOwnerTouch = nil
            popupView.hide()
        }
        if telemetry.isEnabled, let touch = state.touch {
            let held = touch.timestamp - state.beganTimestamp
            telemetry.record("SW #\(telemetry.number(for: touch)) swipe began on \(TouchTelemetry.describe(state.keyKind)) pts=\(state.swipePoints.count) travel=\(String(format: "%.1f", travel)) after=\(TouchTelemetry.ms(held)) key=\(String(format: "%.1f", letterKeyWidth)) sinceTap=\(TouchTelemetry.ms(min(sinceLastTap, 99)))")
        }
    }

    // MARK: - Callbacks
    var onWideLayoutChanged: ((Bool) -> Void)?
    var onKeyTouchDownHaptic: ((Bool) -> Void)? // isModifier
    var onSelectionTickHaptic: (() -> Void)?
    var onLongPressHaptic: (() -> Void)?
    var onCharacterCommit: ((String, Bool) -> Void)?
    /// Spatial log-likelihoods (letter -> log P(tap | letter)) of a letter tap, sent right before its commit.
    var onLetterTapGeometry: (([Character: Double]) -> Void)?
    /// The letter likelihoods of a space tap (with " " for the space bar itself), sent right before its commit: a
    /// space tap close to c/v/b/n/m may have been one of them (the next word boundary can merge the two pieces).
    var onSpaceTapGeometry: (([Character: Double]) -> Void)?
    /// The next commit is a "," mid-word that landed on the space bar's side of its key: if a letter follows it straight
    /// away it was a space (`KeyboardViewModel.recordCommaBesideSpace`).
    var onCommaBesideSpace: (() -> Void)?
    /// Next-letter probability distribution for the current word prefix (probabilistic key resolution).
    var letterPriorProvider: ((String) -> [Character: Double])?
    /// Probability that the current word ends after the given prefix (space is the next key).
    var wordEndProbabilityProvider: ((String) -> Double)?
    /// …the same for the "." key's top edge (no misspelled-word floors); nil falls back to `wordEndProbabilityProvider`.
    var periodEndProbabilityProvider: ((String) -> Double)?
    var onShiftTap: (() -> Void)?
    /// Restores the shift state captured at a shift press-and-slide's touch-down once the slid-onto key is typed.
    var onRestoreShiftState: ((ShiftState) -> Void)?
    var onDeletePressBegan: (() -> Void)?
    var onDeletePressEnded: (() -> Void)?
    var onToggleNumberPage: (() -> Void)?
    var onToggleSymbolPage: (() -> Void)?
    var onGlobeTap: (() -> Void)?
    /// Forwards every touch event of a globe press to `UIInputViewController.handleInputModeList(from:with:)`
    /// (tap = next keyboard, long-press = system input-mode list). When nil, a tap calls `onGlobeTap`.
    var onGlobeTouchEvent: ((UIView, UIEvent) -> Void)?
    /// With several typing languages (`onGlobeTouchEvent` nil): every globe touch is handed to this from touch-down
    /// (iOS's list of keyboards starts on the real touch-down), except the lift of a tap shorter than
    /// `globeHoldDelay`, which calls `onGlobeTap` (the next language) instead.
    var onGlobeHoldEvent: ((UIView, UIEvent) -> Void)?
    static let globeHoldDelay: TimeInterval = 0.45
    /// A 1 pt view far outside the keyboard: a globe tap's lift is handed to iOS from here, so it reads as a press
    /// released outside the key.
    private lazy var globeCancelView: UIView = {
        let view = UIView(frame: CGRect(x: -10_000, y: -10_000, width: 1, height: 1))
        view.isUserInteractionEnabled = false
        addSubview(view)
        return view
    }()
    var onMicTap: (() -> Void)?
    var onEmojiKeyTap: (() -> Void)? // EMOJI
    var onSpaceTap: (() -> Void)?
    var onReturnTap: (() -> Void)?
    var onTrackpadBegan: (() -> Void)?
    var onTrackpadMove: ((Int) -> Void)?
    /// Vertical trackpad steps, in lines (negative: up).
    var onTrackpadMoveVertical: ((Int) -> Void)?
    var onTrackpadEnded: (() -> Void)?
    /// Another thumb touched the keyboard while the space bar is a trackpad: start selecting (after Hex).
    var onTrackpadSelectionBegan: (() -> Void)?

    // MARK: - Internal State
    private var keyItems: [KeyLayoutItem] = []
    private var keyViews: [KeycapView] = []
    private let popupView = KeyPopupView()
    /// The callout and the editing panel, over a swipe's trail (50) that is still going.
    private static let aboveTheTrail: CGFloat = 60
    /// The hatched shadow under coloured keys (nil for the iPhone look).
    private(set) var keyShadowLayer: KeyInkShadowLayer?
    private var lastLaidOutBounds: CGRect = .zero
    /// The grid's size when its keys were made (a deferred rebuild leaves it behind `lastLaidOutBounds`).
    private var keysSize: CGSize = .zero
    private var layoutGeneration: Int = 0
    private var pendingRebuild: Bool = false
    /// The per-key accessibility elements, built lazily (see `accessibilityElements`); nil after a rebuild.
    fileprivate var keyAccessibilityElementsIfBuilt: [Any]?

    private struct ActiveTouch {
        weak var touch: UITouch?
        let beganTimestamp: TimeInterval
        /// Local `CACurrentMediaTime()` when the grid registered the touch (independent of UITouch clocks).
        var registeredAt: CFTimeInterval = CACurrentMediaTime()
        var keyIndex: Int
        var keyKind: NativeKeyKind
        var startPoint: CGPoint
        /// The finger and the grid in the window at touch-down, to tell a finger that moved from a grid that did.
        var startInWindow: CGPoint = .zero
        var gridAtStart: CGRect = .zero
        /// The grid moved or changed size since touch-down (a fold, a rotation, the keyboard sliding in). For good: such
        /// a touch is a tap, never a swipe.
        var gridMoved: Bool = false
        var longPressWork: DispatchWorkItem?
        var isAlternatesActive: Bool = false
        var alternates: [String] = []
        var selectedAltIndex: Int = 0
        var isTrackpadActive: Bool = false
        /// Sliding left from delete (word deletion with a preview; see `DeleteWordSwipe`).
        var isDeleteSwiping: Bool = false
        var deleteSwipeWords: Int = 0
        /// The space-bar trackpad drag (set when the trackpad begins).
        var trackpadDrag: TrackpadDragTracker?
        var hasCommitted: Bool = false
        /// The globe press is being handled by the system input-mode list.
        var isSystemGlobe: Bool = false
        /// The globe with several languages: a quick tap goes to the next language, a hold stays with iOS.
        var isLanguageGlobe: Bool = false
        /// Press-and-slide (123 / #+= / shift): the modifier that began this touch. Its action fires on
        /// touch-down, then `keyIndex`/`keyKind` follow the finger and lifting types the key under it.
        var slideOrigin: NativeKeyKind?
        /// Where the finger of a press-and-slide was in the window when the grid moved or changed size under it. It slides
        /// on from there only once it really travels.
        var slideRest: CGPoint?
        var didSlide: Bool = false
        var pageBeforePress: KeyboardPage = .letters
        var shiftBeforePress: ShiftState = .lowercase
        var commitCountAtDown: Int = 0
        /// Swipe typing: points sampled since touch-down, and whether the touch became a swipe.
        var swipePoints: [CGPoint] = []
        /// `UITouch.timestamp` of each swipe point.
        var swipeTimes: [TimeInterval] = []
        var isSwiping: Bool = false
        /// Key flicks: the pull of a touch on a key that flicks (nil on every other touch).
        var flick: KeyFlickGesture?
    }

    private var activeTouches: [ObjectIdentifier: ActiveTouch] = [:]

    /// The grid's place in its window.
    private var gridInWindow: CGRect { convert(bounds, to: nil) }

    /// Where the finger of `state` is, in the grid's coordinates. If the grid moved under it, where it would be had the
    /// grid stayed: a finger resting on m while the keyboard folds, turns or slides hasn't travelled.
    private func location(of touch: UITouch, _ state: inout ActiveTouch) -> CGPoint {
        if !state.gridMoved {
            let grid = gridInWindow, start = state.gridAtStart
            state.gridMoved = abs(grid.minX - start.minX) > 0.5 || abs(grid.minY - start.minY) > 0.5
                || abs(grid.width - start.width) > 0.5 || abs(grid.height - start.height) > 0.5
        }
        guard state.gridMoved else { return touch.location(in: self) }
        let finger = touch.location(in: nil)
        return CGPoint(x: state.startPoint.x + finger.x - state.startInWindow.x,
                       y: state.startPoint.y + finger.y - state.startInWindow.y)
    }

    /// Whether a press-and-slide finger is on its way to another key. When the grid moves or changes size under it, other
    /// keys are there without the finger having gone anywhere, so from then on it first has to travel.
    private func fingerSlides(_ touch: UITouch, _ state: inout ActiveTouch) -> Bool {
        let grid = gridInWindow, finger = touch.location(in: nil)
        let old = state.gridAtStart
        if abs(grid.minX - old.minX) > 0.5 || abs(grid.minY - old.minY) > 0.5
            || abs(grid.width - old.width) > 0.5 || abs(grid.height - old.height) > 0.5 {
            state.gridAtStart = grid
            state.slideRest = finger
        }
        guard let rest = state.slideRest else { return true }
        guard hypot(finger.x - rest.x, finger.y - rest.y) > 18 else { return false }
        state.slideRest = nil
        return true
    }
    private var telemetry: TouchTelemetry { TouchTelemetry.shared }
    /// Set by `applyPrefixSeamBiasIfApplicable` when it changes the hit key (read once by telemetry).
    private var lastBiasNote: String?
    private var popupOwnerTouch: ObjectIdentifier?
    private var isCurrentlyInTrackpadMode: Bool = false
    /// Characters committed so far; lets a held 123/shift know another finger typed while it was down.
    private var characterCommitCount: Int = 0

    private var isDarkMode: Bool {
        traitCollection.userInterfaceStyle == .dark
    }

    private var isSplitActive: Bool {
        metrics.isSplit
    }

    var preferredGridHeight: CGFloat {
        metrics.gridHeight
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTouchSurface.color
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        clipsToBounds = false
        popupView.layer.zPosition = Self.aboveTheTrail
        addSubview(popupView)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: NativeKeyboardGridView, _) in
            self.refreshKeyAppearance()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(reduceTransparencyChanged),
                                               name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
    }

    /// Glass keys, and the glass faces of the editing panel and the one-handed rail, turn solid (SwiftUI's follow by themselves).
    @objc private func reduceTransparencyChanged() {
        releaseSwipeTrail()
        guard keysConfig.keyColors == .glass else { return }
        refreshKeyAppearance()
        func layOutAgain(_ view: UIView) {
            view.setNeedsLayout()
            view.subviews.forEach(layOutAgain)
        }
        layOutAgain(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Accessibility container (elements: see the extension at the end of the file)

    /// The grid is a container, never an element itself.
    override var isAccessibilityElement: Bool {
        get { false }
        set {}
    }

    /// One `UIAccessibilityElement` per key, built the first time anything asks (VoiceOver, Voice Control, an
    /// XCUITest snapshot) and kept until the layout changes (`rebuildKeys` drops them). Labels, values and traits
    /// are read live from the grid, so shift, page and return-key changes don't rebuild anything. The keycaps
    /// (two labels and an icon each) and the key popup stay out of the tree: overriding `accessibilityElements`
    /// stops UIKit from walking the subviews.
    override var accessibilityElements: [Any]? {
        get { keyAccessibilityElementsIfBuilt ?? buildKeyAccessibilityElements() }
        set {}
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 10, bounds.height > 10 else { return }

        // Closed iPhone Duo hosts the extension ~452pt wide; unfolded ~800pt wide (system-inset platter). A regular
        // iPhone in landscape is as wide but keeps the phone's behaviour (its own landscape keys, flicks, bar).
        let phoneLandscape = isPhoneLandscape(width: bounds.width)
        let wide = KeyboardLayoutMetrics.isUnfoldedWidth(bounds.width, phoneLandscape: phoneLandscape)
        if wide != isWideLayout {
            isWideLayout = wide
            lastLaidOutBounds = bounds
            onWideLayoutChanged?(wide)
            rebuildKeys()
            return
        }

        // A screen that turned after the bounds did (a rotation's traits can land a pass later) rebuilds too.
        if abs(bounds.width - lastLaidOutBounds.width) > 0.5 ||
            abs(bounds.height - lastLaidOutBounds.height) > 0.5 ||
            keyViews.isEmpty || phoneLandscape != (metrics.widthClass == .phoneLandscape) {
            lastLaidOutBounds = bounds
            rebuildKeys()
        }
    }

    /// A quick tap on the split keyboard's emoji key, mid-word, that hasn't opened emoji yet.
    private struct WaitingEmoji {
        let startPoint: CGPoint
        let keyIndex: Int
        let open: DispatchWorkItem
    }
    private var waitingEmoji: WaitingEmoji?
    private var isAskingAsAWordStart = false
    /// The key the last finger came down on was delete.
    private var lastTouchWasDelete = false
    /// How long it waits for typing to go on (seconds from the lift). docs/research/split-typing.md.
    nonisolated(unsafe) static var emojiWait: TimeInterval = 0.3

    func cancelAllTouches() {
        forgetWaitingEmoji()
        let existing = activeTouches
        activeTouches.removeAll()
        popupOwnerTouch = nil
        popupView.hide()

        for (_, info) in existing {
            info.longPressWork?.cancel()
            if info.keyIndex < keyViews.count {
                keyViews[info.keyIndex].setPressed(false)
            }
            if info.isSwiping {
                fadeSwipeTrail()
            }
            if info.isTrackpadActive {
                endTrackpadVisuals()
                onTrackpadEnded?()
            }
            if info.isDeleteSwiping {
                keysActions?.deleteSwipeEnded(commit: false)
            } else if case .delete = info.keyKind {
                onDeletePressEnded?()
            }
        }
    }

    // MARK: - Key Construction & Fast In-Place Refresh

    func rebuildKeys() {
        guard bounds.width > 10 else { return }
        let perfToken = KeyboardSignpost.begin(.pageSwitch)
        defer { KeyboardSignpost.end(.pageSwitch, perfToken) }

        // Never drop in-flight thumb touches during a live typing burst: defer non-initial
        // rebuilds until activeTouches drains (touchesEnded / touchesCancelled).
        // Exception: a held press-and-slide modifier (123 / #+= / shift) survives the page swap it caused,
        // so the finger can travel onto the new page's keys.
        // Another size (a fold, a rotation) or a switch between split and full can't wait: the next tap would be read
        // against keys that are elsewhere on screen. Taps in flight then carry on, on the same key of the new layout.
        let newMetrics = KeyboardLayoutMetrics.resolve(
            width: bounds.width,
            showNumberRow: showNumberRow,
            splitEnabled: splitKeyboardEnabled,
            keyHeightOffset: keyHeightOffset,
            phoneLandscape: isPhoneLandscape(width: bounds.width)
        )
        let resized = abs(bounds.width - keysSize.width) > 0.5 || abs(bounds.height - keysSize.height) > 0.5
            || newMetrics.widthClass != metrics.widthClass
        let survivors = activeTouches.filter {
            $0.value.slideOrigin != nil || $0.value.hasCommitted
                || (resized && !$0.value.isSwiping && !$0.value.isAlternatesActive && !$0.value.isTrackpadActive)
        }
        if !keyViews.isEmpty && !activeTouches.isEmpty && survivors.count != activeTouches.count {
            pendingRebuild = true
            telemetry.record("RB deferred active=\(activeTouches.count)")
            return
        }

        pendingRebuild = false
        layoutGeneration &+= 1
        metrics = newMetrics
        let keyArea = oneHandedKeyArea
        if keyArea.width < bounds.width - 0.5 { metrics = metrics.narrowed(to: keyArea.width) }
        telemetry.record("RB run gen=\(layoutGeneration) bounds=\(TouchTelemetry.fmt(CGPoint(x: bounds.width, y: bounds.height))) page=\(page) split=\(isSplitActive)")
        for id in survivors.keys { activeTouches.removeValue(forKey: id) }
        cancelAllTouches()
        let oldFrames = keyItems.map(\.visualFrame)
        defer { restoreSurvivors(survivors, oldFrames: oldFrames) }
        keysSize = bounds.size

        swipeTrail?.putKeysBack()
        keyViews.forEach { $0.removeFromSuperview() }
        keyViews.removeAll()
        // New keys, new accessibility elements (built again only when something asks).
        keyAccessibilityElementsIfBuilt = nil
        if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .layoutChanged, argument: nil) }

        keyItems = computeLayout(for: CGRect(x: 0, y: 0, width: keyArea.width, height: bounds.height))
        if keyArea.minX > 0 { keyItems = keyItems.map { $0.offsetBy(dx: keyArea.minX) } }
        layoutOneHandedRail(keyArea: keyArea)
        let palette = keyColorPalette
        popupView.keyColors = palette
        popupView.showsLetterAsTile = metrics.isWide
        for item in keyItems {
            let cap = KeycapView(kind: item.kind, cornerRadius: metrics.keyCornerRadius, isGhost: item.isGhost,
                                 keyColors: palette)
            cap.frame = item.visualFrame
            cap.isHidden = editingPanelView != nil // keys: the editing panel covers the keys
            insertSubview(cap, belowSubview: popupView)
            keyViews.append(cap)
        }
        updateKeyShadow()
        updatePressedLooks()

        refreshKeyAppearance()
        layoutKeysOverlays()
    }

    /// Unfolded, pressed keys take Apple's greys there; the key under a letter's tile hardly darkens, unless Character
    /// Preview is off and the key is all that shows the press.
    private func updatePressedLooks() {
        for (item, cap) in zip(keyItems, keyViews) {
            guard metrics.isWide else { cap.pressedLook = .phone; continue }
            if case .character = item.kind, keyPopupsEnabled { cap.pressedLook = .underTile } else { cap.pressedLook = .unfolded }
        }
    }

    /// Re-attaches touches kept alive across a rebuild (a page swap, another size) to the matching key of the new layout.
    /// A tap whose key the new layout doesn't have ("." on the split keyboard) stays without one and types on lift.
    private func restoreSurvivors(_ survivors: [ObjectIdentifier: ActiveTouch], oldFrames: [CGRect]) {
        for (id, var state) in survivors {
            let oldFrame = oldFrames.indices.contains(state.keyIndex) ? oldFrames[state.keyIndex] : nil
            state.keyIndex = Int.max
            if !state.hasCommitted {
                let best = matchingKeyIndex(for: state.keyKind, near: state.touch?.location(in: self))
                if let best, best < keyViews.count {
                    state.keyIndex = best
                    keyViews[best].setPressed(true)
                }
                if state.slideOrigin == nil {
                    // From here on only the finger's travel counts, and what was a pull or a swipe in the making is a tap.
                    state.gridMoved = true
                    state.flick = nil
                    if let best {
                        // The tap keeps its place on the key, whose size changed too: on its face, so that a tap from the
                        // gap beside a small key isn't far from a large one. One that had no key in the old layout is
                        // taken to be on the middle of this one.
                        let frame = keyItems[best].visualFrame
                        var place = CGPoint.zero
                        if let oldFrame, oldFrame.width > 0, oldFrame.height > 0 {
                            place = CGPoint(x: min(0.5, max(-0.5, (state.startPoint.x - oldFrame.midX) / oldFrame.width)),
                                            y: min(0.5, max(-0.5, (state.startPoint.y - oldFrame.midY) / oldFrame.height)))
                        }
                        state.startPoint = CGPoint(x: frame.midX + place.x * frame.width, y: frame.midY + place.y * frame.height)
                    }
                }
            }
            activeTouches[id] = state
        }
    }

    /// The key of this layout that a finger on a `kind` key now holds: the same key, or for a space bar any space bar when
    /// there is none of the same half. Of several, the one under the finger, else the nearest.
    private func matchingKeyIndex(for kind: NativeKeyKind, near point: CGPoint?) -> Int? {
        var matches = keyItems.indices.filter { keyItems[$0].kind == kind }
        if matches.isEmpty, case .space = kind {
            matches = keyItems.indices.filter { if case .space = keyItems[$0].kind { return true } else { return false } }
        }
        guard let point else { return matches.first }
        func distance(_ index: Int) -> CGFloat {
            let area = keyItems[index].hitFrame
            return hypot(max(area.minX - point.x, 0, point.x - area.maxX), max(area.minY - point.y, 0, point.y - area.maxY))
        }
        return matches.min { distance($0) < distance($1) }
    }

    /// Whether a finger lifted at `point` still types its key: up to 48 pt past the key's face, so fast thumbs never lose
    /// a letter while dragging well away still cancels a tap. A finger that stayed where it went down always does: unfolded
    /// the touch areas of a and of the bottom row reach further than that. With no such key in the layout any more, up to
    /// 48 pt from where the finger went down.
    private func liftTypesKey(_ state: ActiveTouch, at point: CGPoint) -> Bool {
        let travel = hypot(point.x - state.startPoint.x, point.y - state.startPoint.y)
        if state.keyIndex < keyItems.count {
            return travel <= 18 || keyItems[state.keyIndex].visualFrame.insetBy(dx: -48, dy: -48).contains(point)
        }
        return state.gridMoved && travel <= 48
    }

    private func flushPendingRebuildIfNeeded() {
        if pendingRebuild && activeTouches.isEmpty {
            rebuildKeys()
        }
    }

    private var shiftSymbolName: String {
        switch shiftState {
        case .lowercase: return "shift"
        case .shifted: return "shift.fill"
        case .capsLock: return "capslock.fill"
        }
    }

    private func isSingleLetter(_ raw: String) -> Bool {
        raw.count == 1 && raw.first?.isLetter == true
    }

    private func configureCharacterCap(_ cap: KeycapView, raw: String, isTopRowLetter: Bool, isNumberRow: Bool, dark: Bool) {
        let display = displayText(for: raw)
        let topRowDigit = (showTopRowDigitHints && isTopRowLetter && page == .letters && !showNumberRow)
            ? letterLayout.topRowDigit(for: raw.lowercased())
            : nil
        let letterSymbol = (keysConfig.showSymbolHints && page == .letters && !isNumberRow)
            ? letterLayout.letterSymbol(for: raw.lowercased())
            : nil
        let flick = isNumberRow ? nil : flickCharacter(for: raw)
        let digitHint = flick == nil ? (topRowDigit ?? letterSymbol) : nil
        let isLowercaseLetter = page == .letters && !shiftState.isUppercased && isSingleLetter(raw)
        let fontSize: CGFloat
        if isNumberRow {
            fontSize = (metrics.letterFontSize * 0.82).rounded()
        } else if isLowercaseLetter {
            fontSize = metrics.lowercaseFontSize
        } else {
            fontSize = metrics.letterFontSize
        }
        cap.configure(
            text: display,
            symbolName: nil,
            fontSize: fontSize,
            opticalYOffset: isLowercaseLetter ? -0.5 : metrics.letterYOffset,
            digitHint: digitHint,
            flick: flick,
            isDimmed: isCurrentlyInTrackpadMode,
            isDarkMode: dark
        )
    }

    private func refreshShiftAppearance() {
        let dark = isDarkMode
        for (idx, item) in keyItems.enumerated() where idx < keyViews.count {
            let cap = keyViews[idx]
            switch item.kind {
            case .character(let raw, let isTopRowLetter):
                guard page == .letters, isSingleLetter(raw) else { continue }
                configureCharacterCap(cap, raw: raw, isTopRowLetter: isTopRowLetter, isNumberRow: false, dark: dark)

            case .shift:
                cap.configure(
                    text: nil,
                    symbolName: shiftSymbolName,
                    symbolPointSize: metrics.symbolPointSize,
                    isDimmed: isCurrentlyInTrackpadMode,
                    isDarkMode: dark
                )

            default:
                continue
            }
        }
    }

    private func refreshKeyAppearance() {
        let dark = isDarkMode
        refreshKeyShadowColor()
        let numberRowMaxY = showNumberRow ? (keyItems.first?.visualFrame.maxY ?? 0) : -1
        for (idx, item) in keyItems.enumerated() where idx < keyViews.count {
            let cap = keyViews[idx]
            switch item.kind {
            case .character(let raw, let isTopRowLetter):
                let isNumberRow = showNumberRow && item.visualFrame.maxY <= numberRowMaxY + 0.5 && item.visualFrame.height < metrics.keyHeight
                configureCharacterCap(cap, raw: raw, isTopRowLetter: isTopRowLetter, isNumberRow: isNumberRow, dark: dark)

            case .shift:
                cap.configure(
                    text: nil,
                    symbolName: shiftSymbolName,
                    symbolPointSize: metrics.symbolPointSize,
                    isDimmed: isCurrentlyInTrackpadMode,
                    isDarkMode: dark
                )

            case .delete:
                cap.configure(
                    text: nil,
                    symbolName: "delete.left",
                    pressedSymbolName: "delete.left.fill",
                    symbolPointSize: metrics.symbolPointSize,
                    isDimmed: isCurrentlyInTrackpadMode,
                    isDarkMode: dark
                )

            case .pageToggle:
                cap.configure(
                    text: page == .letters ? "123" : "ABC",
                    symbolName: nil,
                    fontSize: page == .letters ? metrics.labelFontSize : metrics.labelFontSize - 1,
                    isDimmed: isCurrentlyInTrackpadMode,
                    isDarkMode: dark
                )

            case .symbolToggle:
                cap.configure(
                    text: page == .numbers ? "#+=" : "123",
                    symbolName: nil,
                    fontSize: page == .numbers ? metrics.labelFontSize - 2 : metrics.labelFontSize,
                    isDimmed: isCurrentlyInTrackpadMode,
                    isDarkMode: dark
                )

            case .globe:
                cap.configure(
                    text: nil,
                    symbolName: "globe",
                    symbolPointSize: metrics.symbolPointSize,
                    isDimmed: isCurrentlyInTrackpadMode,
                    isDarkMode: dark
                )

            case .mic:
                configureMicCap(cap, dark: dark)
            case .emoji: // EMOJI
                cap.configure(
                    text: nil,
                    symbolName: "face.smiling",
                    symbolPointSize: 19,
                    isDimmed: isCurrentlyInTrackpadMode,
                    isDarkMode: dark
                )

            case .space(let right):
                configureSpaceCap(cap, dark: dark, isRightHalf: right)

            case .returnKey:
                configureReturnCap(cap, dark: dark)
            }
        }
    }

    private func configureMicCap(_ cap: KeycapView, dark: Bool) {
        let active = micKeyState != .idle
        cap.configure(
            text: nil,
            symbolName: active ? "mic.fill" : "mic",
            symbolPointSize: metrics.symbolPointSize,
            isPrimaryHighlighted: active,
            isDimmed: isCurrentlyInTrackpadMode || micKeyState == .transcribing,
            isDarkMode: dark
        )
    }

    private func configureReturnCap(_ cap: KeycapView, dark: Bool) {
        let look = returnKeyAppearance
        cap.configure(
            text: look.label,
            symbolName: look.systemImage,
            symbolWeight: look.isHighlighted ? .medium : .regular,
            symbolPointSize: metrics.returnSymbolPointSize,
            fontSize: metrics.labelFontSize,
            isPrimaryHighlighted: look.isHighlighted,
            isGrayKey: look.isDisabledAppearance,
            isDimmed: isCurrentlyInTrackpadMode,
            isDarkMode: dark
        )
    }

    private func refreshReturnKey() {
        let dark = isDarkMode
        for (idx, item) in keyItems.enumerated() where idx < keyViews.count {
            if case .returnKey = item.kind {
                configureReturnCap(keyViews[idx], dark: dark)
            }
        }
    }

    private func refreshMicKey() {
        let dark = isDarkMode
        for (idx, item) in keyItems.enumerated() where idx < keyViews.count {
            if case .mic = item.kind {
                configureMicCap(keyViews[idx], dark: dark)
            }
        }
    }

    private func displayText(for raw: String) -> String {
        if page == .letters && shiftState.isUppercased && raw.count == 1 && raw.first?.isLetter == true {
            return raw.uppercased()
        }
        if raw == FrenchApostropheKey.key, letterLayout.language == .french {
            return activeWordPrefix.last?.isLetter == true ? "’" : raw
        }
        return raw
    }

    private func refreshFrenchApostropheKey() {
        let dark = isDarkMode
        for (idx, item) in keyItems.enumerated() where idx < keyViews.count {
            if case .character(let raw, let top) = item.kind, raw == FrenchApostropheKey.key {
                configureCharacterCap(keyViews[idx], raw: raw, isTopRowLetter: top, isNumberRow: false, dark: dark)
            }
        }
    }

    private func refreshSpaceKey() {
        let dark = isDarkMode
        for (idx, item) in keyItems.enumerated() where idx < keyViews.count {
            if case .space(let right) = item.kind { configureSpaceCap(keyViews[idx], dark: dark, isRightHalf: right) }
        }
    }

    private func configureSpaceCap(_ cap: KeycapView, dark: Bool, isRightHalf: Bool = false) {
        // Incognito: the space bar says so, like the language name on Apple's. The split keyboard names the language
        // on its left half only.
        cap.configure(
            text: keysConfig.showsIncognito ? "incognito" : (isRightHalf ? nil : spaceBarLabel),
            symbolName: nil,
            fontSize: 14,
            fontWeight: .medium,
            isDimmed: false,
            isDarkMode: dark
        )
    }

    // MARK: - Layout Engine (Standard + Unfolded iPhone Duo Split Mode)

    private func computeLayout(for bounds: CGRect) -> [KeyLayoutItem] {
        if isSplitActive {
            return computeSplitLayout(for: bounds)
        } else {
            return computeStandardLayout(for: bounds)
        }
    }

    /// Top of the first key row: rows are anchored to the bottom (native distance to the view bottom)
    /// so a taller-than-requested view never pushes the keys away from the thumbs.
    private func firstRowTop(in bounds: CGRect) -> CGFloat {
        let m = metrics
        return max(0, bounds.height - m.gridBottomInset - m.keyStackHeight)
    }

    /// Builds one key. `visual` is the drawn key face; the hit frame is the face grown into the gaps around it so that
    /// neighbours meet with no dead zone: in the middle of each gap, except unfolded, where nearly the whole gap belongs
    /// to the key above and to the key on the left, as on Apple's keyboard there. Optionally overridden per edge (outer
    /// keys reach the view edges).
    private func makeItem(
        _ kind: NativeKeyKind,
        _ visual: CGRect,
        hitMinX: CGFloat? = nil,
        hitMaxX: CGFloat? = nil,
        hitMinY: CGFloat? = nil,
        hitMaxY: CGFloat? = nil,
        isGhost: Bool = false
    ) -> KeyLayoutItem {
        let minX = hitMinX ?? (visual.minX - metrics.keyGapToKeyRight)
        let maxX = hitMaxX ?? (visual.maxX + metrics.keyGapToKeyLeft)
        let minY = hitMinY ?? (visual.minY - metrics.rowGapToKeyBelow)
        let maxY = hitMaxY ?? (visual.maxY + metrics.rowGapToKeyAbove)
        return KeyLayoutItem(
            kind: kind,
            visualFrame: visual,
            hitFrame: CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY)),
            isGhost: isGhost
        )
    }

    private func computeStandardLayout(for bounds: CGRect) -> [KeyLayoutItem] {
        var items: [KeyLayoutItem] = []
        let m = metrics
        let width = bounds.width
        let margin = m.sideMargin
        let pitch = m.keyPitch
        let keyW = m.keyWidth
        let kH = m.keyHeight
        let gap = m.keyGap
        var y = firstRowTop(in: bounds)

        /// Left edge of column `i` of the 10-key top row.
        func row1X(_ i: Int) -> CGFloat { margin + CGFloat(i) * pitch }
        /// Left edge of column `i` of the 9-key home row (half a pitch in), which also positions
        /// z–m and the bottom row (Apple aligns them all to the home-row columns).
        func row2X(_ i: Int) -> CGFloat { margin + pitch / 2 + CGFloat(i) * pitch }

        // Optional slim number row
        if showNumberRow {
            let h = m.numberRowKeyHeight
            let count = KeyboardLayoutData.numberStrip.count
            for (i, digit) in KeyboardLayoutData.numberStrip.enumerated() {
                items.append(makeItem(
                    .character(raw: digit, isTopRowLetter: false),
                    CGRect(x: row1X(i), y: y, width: keyW, height: h),
                    hitMinX: i == 0 ? 0 : nil,
                    hitMaxX: i == count - 1 ? width : nil,
                    hitMinY: 0
                ))
            }
            y += h + m.rowGap
        }

        let rows = currentRows
        let isLetters = (page == .letters)

        // Another language's letter rows (11-key QWERTZ, ñ / AZERTY's 10-key home row): their own columns. English's
        // 10 / 9 / 7 rows (and Portuguese's, the same) keep the original code below unchanged.
        if isLetters && !letterLayout.hasEnglishShape {
            y = appendLanguageLetterRows(to: &items, rows: rows, top: y, width: width)
        } else {
        // Row 1 (10 keys)
        let r1TopHit: CGFloat? = showNumberRow ? nil : 0
        for (i, raw) in rows[0].enumerated() {
            items.append(makeItem(
                .character(raw: raw, isTopRowLetter: isLetters),
                CGRect(x: row1X(i), y: y, width: keyW, height: kH),
                hitMinX: i == 0 ? 0 : nil,
                hitMaxX: i == rows[0].count - 1 ? width : nil,
                hitMinY: r1TopHit
            ))
        }
        y += m.rowPitch

        // Row 2 (9 letter keys centred half a pitch in, or 10 symbol keys)
        let row2 = rows[1]
        for (i, raw) in row2.enumerated() {
            let x = isLetters ? row2X(i) : row1X(i)
            items.append(makeItem(
                .character(raw: raw, isTopRowLetter: false),
                CGRect(x: x, y: y, width: keyW, height: kH),
                hitMinX: i == 0 ? 0 : nil,
                hitMaxX: i == row2.count - 1 ? width : nil
            ))
        }
        y += m.rowPitch

        // Row 3 (Shift/#+=  |  middle keys  |  Delete), shift & delete flush with the side margins.
        // Shift and Delete absorb the wider inner gaps so edge taps never miss and Backspace taps
        // never fall onto the adjacent 'm' key.
        let modW = m.shiftWidth
        let middleKeys = rows[2]
        let shiftFrame = CGRect(x: margin, y: y, width: modW, height: kH)
        let deleteFrame = CGRect(x: width - margin - modW, y: y, width: modW, height: kH)

        if isLetters {
            // z..m sit on home-row columns 1...7 (z under s, m under k).
            let firstX = row2X(1)
            let lastMaxX = row2X(middleKeys.count) + keyW
            items.append(makeItem(.shift, shiftFrame, hitMinX: 0, hitMaxX: firstX - metrics.keyGapToKeyRight))
            for (i, raw) in middleKeys.enumerated() {
                items.append(makeItem(
                    .character(raw: raw, isTopRowLetter: false),
                    CGRect(x: row2X(i + 1), y: y, width: keyW, height: kH)
                ))
            }
            items.append(makeItem(.delete, deleteFrame, hitMinX: lastMaxX + metrics.keyGapToKeyLeft, hitMaxX: width))
        } else {
            // Five wider punctuation keys between #+= and delete, with the same inner gap as shift–z.
            let innerGap = row2X(1) - (margin + modW)
            let startX = margin + modW + innerGap
            let endX = width - margin - modW - innerGap
            let slot = (endX - startX + gap) / CGFloat(middleKeys.count)
            items.append(makeItem(.symbolToggle, shiftFrame, hitMinX: 0, hitMaxX: startX - metrics.keyGapToKeyRight))
            for (i, raw) in middleKeys.enumerated() {
                items.append(makeItem(
                    .character(raw: raw, isTopRowLetter: false),
                    CGRect(x: startX + CGFloat(i) * slot, y: y, width: slot - gap, height: kH)
                ))
            }
            items.append(makeItem(.delete, deleteFrame, hitMinX: endX + metrics.keyGapToKeyLeft, hitMaxX: width))
        }
        y += m.rowPitch
        }

        // Row 4 matches Apple's native keyboard for the device:
        //  • Globe in the row (folded Duo, measured from the native keyboard): 123 · 🌐 · 😊 one key wide each on the
        //    top-row grid (under q, w, e), space […home-row col5] · "." [col6] · return [col7…margin]. Apple puts
        //    its mic where our return grows into; dictation lives in the suggestion bar, so there's no mic key.
        //  • No globe (Face ID iPhones, where the system draws globe/mic in the chin), Apple's iPhone 17 row:
        //    123 [margin…col0] | emoji [col1] | space [col2…col6] | return [col7…margin]; with no emoji either,
        //    123 spans [margin…col1].
        // Every hit frame extends down to the view bottom (zero bottom dead strip).
        let bottomHit = max(bounds.height, y + kH + m.rowGapToKeyAbove)
        // The user's own bottom row (same footprint rules, see `BottomRowSolver`).
        if let layout = resolvedBottomRow {
            items += BottomRowSolver.standard(layout, metrics: m, width: width, y: y, bottomHit: bottomHit).map(Self.layoutItem)
            return items
        }
        // EMOJI: the globe slot shows the emoji key when no input-mode switch key is needed (like iOS).
        let showGlobeSlot = showGlobeKey || showEmojiKey
        let globeSlotKind: NativeKeyKind = (showGlobeKey && (needsGlobeSlot || !showEmojiKey)) ? .globe : .emoji
        let showExtraEmoji = showGlobeKey && showEmojiKey && needsGlobeSlot
        // The keys left of the space bar: 123, then the globe and / or the emoji key.
        var leftKeys: [NativeKeyKind] = [.pageToggle]
        if showGlobeSlot && globeSlotKind == .globe {
            leftKeys.append(.globe)
            if showExtraEmoji { leftKeys.append(.emoji) }
        } else if showGlobeSlot {
            leftKeys.append(globeSlotKind)
        }
        switch m.widthClass {
        case .wideMerged:
            // Apple's full-size unfolded row: 123 | globe | (emoji) | space | mic | return, 123 and return
            // `splitPageKeyWidth` wide (123 only as wide as the globe when the emoji key is there too), the others
            // `splitUtilityKeyWidth`. Aere's "." takes the mic's place (dictation is in the bar).
            var x = margin
            for (i, kind) in leftKeys.enumerated() {
                let w = kind == .pageToggle && leftKeys.count < 3 ? m.splitPageKeyWidth : m.splitUtilityKeyWidth
                items.append(makeItem(kind, CGRect(x: x, y: y, width: w, height: kH),
                                      hitMinX: i == 0 ? 0 : nil, hitMaxY: bottomHit))
                x += w + gap
            }
            let returnX = width - margin - m.splitPageKeyWidth
            let periodX = returnX - gap - m.splitUtilityKeyWidth
            items.append(makeItem(.space(isRightHalf: false),
                                  CGRect(x: x, y: y, width: max(1, periodX - gap - x), height: kH), hitMaxY: bottomHit))
            items.append(makeItem(.character(raw: ".", isTopRowLetter: false),
                                  CGRect(x: periodX, y: y, width: m.splitUtilityKeyWidth, height: kH), hitMaxY: bottomHit))
            items.append(makeItem(.returnKey, CGRect(x: returnX, y: y, width: m.splitPageKeyWidth, height: kH),
                                  hitMaxX: width, hitMaxY: bottomHit))
            return items
        case .foldClosedLandscape:
            // Apple's closed-Duo landscape row on the home-row columns: 123 [margin…a] | globe [s] | space [d…j] |
            // mic [k] | return [l…margin]. Dictation is in the bar, so the emoji key takes the mic's place (or the
            // space bar does); with no globe the space bar starts at s.
            let hasGlobe = leftKeys.contains(.globe)
            let hasEmoji = leftKeys.contains(.emoji)
            items.append(makeItem(.pageToggle, CGRect(x: margin, y: y, width: row2X(0) + keyW - margin, height: kH),
                                  hitMinX: 0, hitMaxY: bottomHit))
            if hasGlobe {
                items.append(makeItem(.globe, CGRect(x: row2X(1), y: y, width: keyW, height: kH), hitMaxY: bottomHit))
            }
            let spaceMinX = row2X(hasGlobe ? 2 : 1)
            let spaceMaxX = row2X(hasEmoji ? 6 : 7) + keyW
            items.append(makeItem(.space(isRightHalf: false),
                                  CGRect(x: spaceMinX, y: y, width: spaceMaxX - spaceMinX, height: kH), hitMaxY: bottomHit))
            if hasEmoji {
                items.append(makeItem(.emoji, CGRect(x: row2X(7), y: y, width: keyW, height: kH), hitMaxY: bottomHit))
            }
            items.append(makeItem(.returnKey, CGRect(x: row2X(8), y: y, width: width - margin - row2X(8), height: kH),
                                  hitMaxX: width, hitMaxY: bottomHit))
            return items
        case .phoneLandscape:
            // Apple's iPhone landscape row, on the top row's columns: 123 [q] | emoji [w] | space [e…i] | return
            // [o…p] (the system draws the globe and mic beside the keyboard). A globe we must draw goes after 123
            // and narrows the space bar; with nothing beside it, 123 spans q and w.
            let spaceStart = leftKeys.count == 1 ? 2 : leftKeys.count
            for (i, kind) in leftKeys.enumerated() {
                let w = leftKeys.count == 1 ? 2 * pitch - gap : keyW
                items.append(makeItem(kind, CGRect(x: row1X(i), y: y, width: w, height: kH),
                                      hitMinX: i == 0 ? 0 : nil, hitMaxY: bottomHit))
            }
            items.append(makeItem(.space(isRightHalf: false),
                                  CGRect(x: row1X(spaceStart), y: y, width: row1X(7) + keyW - row1X(spaceStart), height: kH),
                                  hitMaxY: bottomHit))
            items.append(makeItem(.returnKey, CGRect(x: row1X(8), y: y, width: width - margin - row1X(8), height: kH),
                                  hitMaxX: width, hitMaxY: bottomHit))
            return items
        default:
            break
        }
        let returnMinX = row2X(7)
        let spaceMinX: CGFloat
        let spaceMaxX: CGFloat
        if showGlobeSlot && globeSlotKind == .globe {
            for (i, kind) in leftKeys.enumerated() {
                items.append(makeItem(kind, CGRect(x: row1X(i), y: y, width: keyW, height: kH),
                                      hitMinX: i == 0 ? 0 : nil, hitMaxY: bottomHit))
            }
            spaceMinX = row1X(leftKeys.count)
            spaceMaxX = row2X(5) + keyW
            items.append(makeItem(.character(raw: ".", isTopRowLetter: false),
                                  CGRect(x: row2X(6), y: y, width: keyW, height: kH),
                                  hitMaxY: bottomHit))
        } else {
            let pageMaxX = showGlobeSlot ? row2X(0) + keyW : row2X(1) + keyW
            items.append(makeItem(.pageToggle, CGRect(x: margin, y: y, width: pageMaxX - margin, height: kH),
                                  hitMinX: 0, hitMaxY: bottomHit))
            if showGlobeSlot {
                items.append(makeItem(globeSlotKind, CGRect(x: row2X(1), y: y, width: keyW, height: kH),
                                      hitMaxY: bottomHit))
            }
            spaceMinX = row2X(2)
            spaceMaxX = row2X(6) + keyW
        }
        items.append(makeItem(.space(isRightHalf: false),
                              CGRect(x: spaceMinX, y: y, width: spaceMaxX - spaceMinX, height: kH),
                              hitMaxY: bottomHit))
        items.append(makeItem(.returnKey,
                              CGRect(x: returnMinX, y: y, width: width - margin - returnMinX, height: kH),
                              hitMaxX: width, hitMaxY: bottomHit))

        return items
    }

    /// Letter rows 1–3 of a layout whose rows aren't English's 10 / 9 / 7 (Apple's German QWERTZ: 11 / 11 / 7; Spanish
    /// with ñ and French AZERTY: 10 / 10 / 7). Row 1 spans the keyboard edge to edge; a row with as many keys as row 1
    /// does too, a shorter one is centred; row 3's letters are centred between shift and delete, which keep their
    /// English size (the gaps beside them hit them). Returns the next row's top.
    private func appendLanguageLetterRows(to items: inout [KeyLayoutItem], rows: [[String]], top: CGFloat,
                                          width: CGFloat) -> CGFloat {
        let m = metrics
        let margin = m.sideMargin
        let gap = m.keyGap
        let columns = CGFloat(max(rows[0].count, 1))
        let pitch = columns == 10 ? m.keyPitch : (width - 2 * margin + gap) / columns
        let keyW = pitch - gap
        let kH = m.keyHeight
        var y = top
        for r in 0..<2 {
            let row = rows[r]
            let start = margin + (columns - CGFloat(row.count)) / 2 * pitch
            for (i, raw) in row.enumerated() {
                items.append(makeItem(
                    .character(raw: raw, isTopRowLetter: r == 0),
                    CGRect(x: start + CGFloat(i) * pitch, y: y, width: keyW, height: kH),
                    hitMinX: i == 0 ? 0 : nil,
                    hitMaxX: i == row.count - 1 ? width : nil,
                    hitMinY: r == 0 && !showNumberRow ? 0 : nil
                ))
            }
            y += m.rowPitch
        }
        let middle = rows[2]
        let modW = m.shiftWidth
        let firstX = margin + (columns - CGFloat(middle.count)) / 2 * pitch
        let lastMaxX = firstX + CGFloat(middle.count - 1) * pitch + keyW
        items.append(makeItem(.shift, CGRect(x: margin, y: y, width: modW, height: kH), hitMinX: 0, hitMaxX: firstX - metrics.keyGapToKeyRight))
        for (i, raw) in middle.enumerated() {
            items.append(makeItem(.character(raw: raw, isTopRowLetter: false),
                                  CGRect(x: firstX + CGFloat(i) * pitch, y: y, width: keyW, height: kH)))
        }
        items.append(makeItem(.delete, CGRect(x: width - margin - modW, y: y, width: modW, height: kH),
                              hitMinX: lastMaxX + metrics.keyGapToKeyLeft, hitMaxX: width))
        return y + m.rowPitch
    }

    /// Split letter rows 1–3 for a layout whose rows aren't English's: each row is cut in two (the left half gets
    /// the extra key of an odd row), the halves hug the outer edges, home and bottom rows stagger in by half a key
    /// like English's, and the key pitch shrinks when a half holds more than English's five keys (QWERTZ's six).
    private func appendLanguageSplitLetterRows(to items: inout [KeyLayoutItem], rows: [[String]], top: CGFloat,
                                               width: CGFloat) -> CGFloat {
        let m = metrics
        let gap = m.keyGap
        let leftEdge = m.sideMargin
        let rightEdge = width - m.sideMargin
        let halves = rows.prefix(2).map { ($0.count + 1) / 2 }
        let widest = CGFloat(halves.max() ?? 5)
        let pitch = widest > 5 ? m.keyPitch * 5.5 / (widest + 0.5) : m.keyPitch
        let keyW = pitch - gap
        let kH = m.keyHeight
        var y = top
        for r in 0..<2 {
            let row = rows[r]
            let leftCount = (row.count + 1) / 2
            let left = Array(row.prefix(leftCount)), right = Array(row.dropFirst(leftCount))
            let inset = r == 1 ? 0.5 * pitch : 0
            for (i, raw) in left.enumerated() {
                items.append(makeItem(.character(raw: raw, isTopRowLetter: r == 0),
                                      CGRect(x: leftEdge + inset + CGFloat(i) * pitch, y: y, width: keyW, height: kH),
                                      hitMinX: i == 0 ? 0 : nil, hitMinY: r == 0 && !showNumberRow ? 0 : nil))
            }
            let rightStart = rightEdge - CGFloat(right.count) * pitch + gap
            for (i, raw) in right.enumerated() {
                items.append(makeItem(.character(raw: raw, isTopRowLetter: r == 0),
                                      CGRect(x: rightStart + CGFloat(i) * pitch, y: y, width: keyW, height: kH),
                                      hitMaxX: i == right.count - 1 ? width : nil,
                                      hitMinY: r == 0 && !showNumberRow ? 0 : nil))
            }
            y += m.rowPitch
        }
        let row3 = rows[2]
        let leftCount = (row3.count + 1) / 2
        let modW = m.shiftWidth
        let leftStart = leftEdge + 1.5 * pitch
        let shiftFrame = CGRect(x: leftEdge, y: y, width: max(modW, leftStart - gap - leftEdge), height: kH)
        items.append(makeItem(.shift, shiftFrame, hitMinX: 0, hitMaxX: leftStart - metrics.keyGapToKeyRight))
        for (i, raw) in row3.prefix(leftCount).enumerated() {
            items.append(makeItem(.character(raw: raw, isTopRowLetter: false),
                                  CGRect(x: leftStart + CGFloat(i) * pitch, y: y, width: keyW, height: kH)))
        }
        let right = Array(row3.dropFirst(leftCount))
        let rightEnd = rightEdge - modW - gap
        let rightStart = rightEnd - CGFloat(right.count) * pitch + gap
        for (i, raw) in right.enumerated() {
            items.append(makeItem(.character(raw: raw, isTopRowLetter: false),
                                  CGRect(x: rightStart + CGFloat(i) * pitch, y: y, width: keyW, height: kH)))
        }
        items.append(makeItem(.delete, CGRect(x: rightEdge - modW, y: y, width: modW, height: kH),
                              hitMinX: rightEnd + metrics.keyGapToKeyLeft, hitMaxX: width))
        return y + m.rowPitch
    }

    /// Apple's iPhone Duo unfolded split keyboard: two thumb clusters with uniform 47x38.7 keys,
    /// QWERTY row staggering (+0.5 pitch left home row, -0.5 pitch right home row), duplicated inner
    /// reach keys (G & V), a wide empty centre channel and invisible space-bar halves.
    private func computeSplitLayout(for bounds: CGRect) -> [KeyLayoutItem] {
        var items: [KeyLayoutItem] = []
        let m = metrics
        let width = bounds.width
        let margin = m.sideMargin
        let pitch = m.keyPitch
        let keyW = m.keyWidth
        let kH = m.keyHeight
        let gap = m.keyGap
        let leftEdge = margin
        let rightEdge = width - margin
        var y = firstRowTop(in: bounds)

        let r1RightStart = m.splitRightRow1MinX
        let r2RightStart = m.splitRightRow2MinX
        let leftClusterMaxX = m.splitLeftRow2MaxX

        // Optional slim number row: 1–5 aligned over Q–T | 6–0 aligned over Y–P
        if showNumberRow {
            let h = m.numberRowKeyHeight
            let leftNums = Array(KeyboardLayoutData.numberStrip.prefix(5))
            let rightNums = Array(KeyboardLayoutData.numberStrip.suffix(5))
            for (i, d) in leftNums.enumerated() {
                items.append(makeItem(
                    .character(raw: d, isTopRowLetter: false),
                    CGRect(x: leftEdge + CGFloat(i) * pitch, y: y, width: keyW, height: h),
                    hitMinX: i == 0 ? 0 : nil,
                    hitMinY: 0
                ))
            }
            for (i, d) in rightNums.enumerated() {
                items.append(makeItem(
                    .character(raw: d, isTopRowLetter: false),
                    CGRect(x: r1RightStart + CGFloat(i) * pitch, y: y, width: keyW, height: h),
                    hitMaxX: i == rightNums.count - 1 ? width : nil,
                    hitMinY: 0
                ))
            }
            y += h + m.rowGap
        }

        let rows = currentRows
        let isLetters = (page == .letters)

        if isLetters && !letterLayout.hasEnglishShape {
            y = appendLanguageSplitLetterRows(to: &items, rows: rows, top: y, width: width)
        } else {
        // Row 1: Q W E R T | Y U I O P
        let r1Left = Array(rows[0].prefix(5))
        let r1Right = Array(rows[0].suffix(5))
        let r1TopHit: CGFloat? = showNumberRow ? nil : 0
        for (i, raw) in r1Left.enumerated() {
            items.append(makeItem(
                .character(raw: raw, isTopRowLetter: isLetters),
                CGRect(x: leftEdge + CGFloat(i) * pitch, y: y, width: keyW, height: kH),
                hitMinX: i == 0 ? 0 : nil,
                hitMinY: r1TopHit
            ))
        }
        for (i, raw) in r1Right.enumerated() {
            items.append(makeItem(
                .character(raw: raw, isTopRowLetter: isLetters),
                CGRect(x: r1RightStart + CGFloat(i) * pitch, y: y, width: keyW, height: kH),
                hitMaxX: i == r1Right.count - 1 ? width : nil,
                hitMinY: r1TopHit
            ))
        }
        y += m.rowPitch

        // Row 2: A S D F G (+0.5 pitch) | G H J K L (-0.5 pitch, duplicated G) or 5 + 5 symbols
        let r2Left = Array(rows[1].prefix(5))
        let r2Right: [String] = isLetters ? ["g", "h", "j", "k", "l"] : Array(rows[1].suffix(5))
        let r2LeftStart = leftEdge + 0.5 * pitch
        for (i, raw) in r2Left.enumerated() {
            items.append(makeItem(
                .character(raw: raw, isTopRowLetter: false),
                CGRect(x: r2LeftStart + CGFloat(i) * pitch, y: y, width: keyW, height: kH),
                hitMinX: i == 0 ? 0 : nil
            ))
        }
        for (i, raw) in r2Right.enumerated() {
            items.append(makeItem(
                .character(raw: raw, isTopRowLetter: false),
                CGRect(x: r2RightStart + CGFloat(i) * pitch, y: y, width: keyW, height: kH),
                hitMaxX: i == r2Right.count - 1 ? width : nil
            ))
        }
        y += m.rowPitch

        // Row 3: [Shift 64] Z X C V (home-row cols 1–4) | V B N M (duplicated V, cols 0–3) [Delete 64]
        let modW = m.shiftWidth
        let shiftFrame = CGRect(x: leftEdge, y: y, width: modW, height: kH)
        let deleteFrame = CGRect(x: rightEdge - modW, y: y, width: modW, height: kH)

        if isLetters {
            let leftChars = ["z", "x", "c", "v"]
            let leftStart = r2LeftStart + pitch
            items.append(makeItem(.shift, shiftFrame, hitMinX: 0, hitMaxX: leftStart - metrics.keyGapToKeyRight))
            for (i, raw) in leftChars.enumerated() {
                items.append(makeItem(
                    .character(raw: raw, isTopRowLetter: false),
                    CGRect(x: leftStart + CGFloat(i) * pitch, y: y, width: keyW, height: kH)
                ))
            }
            let rightChars = ["v", "b", "n", "m"]
            for (i, raw) in rightChars.enumerated() {
                items.append(makeItem(
                    .character(raw: raw, isTopRowLetter: false),
                    CGRect(x: r2RightStart + CGFloat(i) * pitch, y: y, width: keyW, height: kH)
                ))
            }
            let mMaxX = r2RightStart + CGFloat(rightChars.count - 1) * pitch + keyW
            items.append(makeItem(.delete, deleteFrame, hitMinX: mMaxX + metrics.keyGapToKeyLeft, hitMaxX: width))
        } else {
            // Numbers & Symbols: 3-key punctuation clusters filling each half's inner span.
            let leftPunct = Array(rows[2].prefix(3))  // . , ?
            let rightPunct = ["?", "!", "'"]
            let innerGap = (r2LeftStart + pitch) - (leftEdge + modW)
            let lpStart = leftEdge + modW + innerGap
            let lpSlot = (leftClusterMaxX - lpStart + gap) / CGFloat(leftPunct.count)
            items.append(makeItem(.symbolToggle, shiftFrame, hitMinX: 0, hitMaxX: lpStart - metrics.keyGapToKeyRight))
            for (i, raw) in leftPunct.enumerated() {
                items.append(makeItem(
                    .character(raw: raw, isTopRowLetter: false),
                    CGRect(x: lpStart + CGFloat(i) * lpSlot, y: y, width: lpSlot - gap, height: kH)
                ))
            }
            let rpEnd = rightEdge - modW - innerGap
            let rpSlot = (rpEnd - r2RightStart + gap) / CGFloat(rightPunct.count)
            for (i, raw) in rightPunct.enumerated() {
                items.append(makeItem(
                    .character(raw: raw, isTopRowLetter: false),
                    CGRect(x: r2RightStart + CGFloat(i) * rpSlot, y: y, width: rpSlot - gap, height: kH)
                ))
            }
            items.append(makeItem(.delete, deleteFrame, hitMinX: rpEnd + metrics.keyGapToKeyLeft, hitMaxX: width))
        }
        y += m.rowPitch
        }

        // Row 4: [123 67.7][globe/emoji 41.7][space (invisible)…] | […space (invisible)][mic 41.7][return 67.7]
        let bottomHit = max(bounds.height, y + kH + m.rowGapToKeyAbove)
        // The user's own bottom row: their order, Apple's split widths (sizes are ignored here).
        if let layout = resolvedBottomRow {
            items += BottomRowSolver.split(layout, metrics: m, width: width, y: y, bottomHit: bottomHit).map(Self.layoutItem)
            return items
        }
        let pageW = m.splitPageKeyWidth
        let utilW = m.splitUtilityKeyWidth
        // EMOJI: same globe/emoji slot rules as the standard layout.
        let showGlobeSlot = showGlobeKey || showEmojiKey
        let globeSlotKind: NativeKeyKind = (showGlobeKey && (needsGlobeSlot || !showEmojiKey)) ? .globe : .emoji
        let showExtraEmoji = showGlobeKey && showEmojiKey && needsGlobeSlot

        // As on Apple's split keyboard: 123 is only as wide as the globe when the emoji key is there too, and the two
        // halves of the space bar end where the top row's do (t, y). Their touch areas still reach under g and v.
        let toggleW = showExtraEmoji ? utilW : pageW
        var lx = leftEdge
        items.append(makeItem(.pageToggle, CGRect(x: lx, y: y, width: toggleW, height: kH),
                              hitMinX: 0, hitMaxY: bottomHit))
        lx += toggleW + gap
        if showGlobeSlot {
            items.append(makeItem(globeSlotKind, CGRect(x: lx, y: y, width: utilW, height: kH), hitMaxY: bottomHit))
            lx += utilW + gap
        }
        if showExtraEmoji {
            items.append(makeItem(.emoji, CGRect(x: lx, y: y, width: utilW, height: kH), hitMaxY: bottomHit))
            lx += utilW + gap
        }
        items.append(makeItem(.space(isRightHalf: false),
                              CGRect(x: lx, y: y, width: max(keyW, m.splitLeftRow1MaxX - lx), height: kH),
                              hitMaxX: max(leftClusterMaxX, lx + keyW) + metrics.keyGapToKeyLeft, hitMaxY: bottomHit))

        let returnFrame = CGRect(x: rightEdge - pageW, y: y, width: pageW, height: kH)
        let rightSpaceMaxX = returnFrame.minX - gap
        items.append(makeItem(.space(isRightHalf: true),
                              CGRect(x: r1RightStart, y: y, width: max(keyW, rightSpaceMaxX - r1RightStart), height: kH),
                              hitMinX: r2RightStart - metrics.keyGapToKeyRight, hitMaxY: bottomHit))
        items.append(makeItem(.returnKey, returnFrame, hitMaxX: width, hitMaxY: bottomHit))

        return items
    }

    /// The user's bottom row as drawn on this page: validated against `needsInputModeSwitchKey` (the globe always
    /// comes back when iOS needs it), with the comma, a letters-page key, folded into the space bar elsewhere.
    private var resolvedBottomRow: BottomRowLayout? {
        guard let layout = bottomRowLayout?.validated(needsGlobe: needsGlobeSlot) else { return nil }
        return page == .letters ? layout : layout.forNonLetterPages()
    }

    private static func layoutItem(_ frame: BottomRowFrame) -> KeyLayoutItem {
        let kind: NativeKeyKind
        switch frame.key {
        case .pageToggle: kind = .pageToggle
        case .globe: kind = .globe
        case .emoji: kind = .emoji
        case .space: kind = .space(isRightHalf: frame.isRightHalf)
        case .period: kind = .character(raw: ".", isTopRowLetter: false)
        case .comma: kind = .character(raw: ",", isTopRowLetter: false)
        case .returnKey: kind = .returnKey
        }
        return KeyLayoutItem(kind: kind, visualFrame: frame.visualFrame, hitFrame: frame.hitFrame)
    }

    private var currentRows: [[String]] {
        switch page {
        case .letters: return letterLayout.letterRows
        case .numbers: return KeyboardLayoutData.numberRows
        case .symbols: return KeyboardLayoutData.symbolRows
        }
    }

    // MARK: - Spatial Hit Testing (Apple-Style Prefix-Biased Seam Targeting, Zero Dead Zones)

    /// `sliding`: the finger came down on 123, ABC or shift and is picking a key. It is where it is, so the split
    /// keyboard's rules for taps that missed stay out of it (ABC's own edge must not turn into a space).
    private func hitTestKeyIndex(at rawPoint: CGPoint, sliding: Bool = false) -> Int? {
        guard bounds.insetBy(dx: -4, dy: -4).contains(rawPoint) else { return nil }
        let point = learnedHitPoint(rawPoint)
        // `point` has the learned offset taken off, to find the key. The scores below measure from each letter's learned
        // centre, so unfolded they weigh the tap where it landed and the offset counts once (replay: the same wrong words
        // either way, 4.13% and 4.11%). The other keyboards weigh `point`, as they always have: scoring `rawPoint` there
        // typed no better (7.61%, 7.58% with `point`).
        let scored = metrics.isWide ? rawPoint : point

        var directIdx: Int?
        for (idx, item) in keyItems.enumerated() {
            if item.hitFrame.contains(point) {
                directIdx = idx
                break
            }
        }

        if let idx = directIdx {
            // Function keys (return, ".", ",", globe, emoji, 123) don't own the gap under the letters: a tap there
            // was a letter undershot (or a space, decided by the letter's own space competition), as on Apple's
            // keyboard. Taps on the keycap itself still type the function key.
            if page == .letters, let above = letterIndexAboveFunctionKeyGap(idx, at: point) {
                return applyPrefixSeamBiasIfApplicable(directIndex: above, at: point, scored: scored)
            }
            if page == .letters, case .space = keyItems[idx].kind {
                return resolveSpaceEdgeTap(spaceIndex: idx, at: scored)
            }
            if page == .letters, metrics.isWide, fieldTakesWords, !sliding, !activeWordPrefix.isEmpty,
               let space = spaceUnderKey(idx, at: point) ?? (isSplitActive ? splitSpaceBesideKey(idx, at: scored) : nil) {
                return space
            }
            if page == .letters, case .character(let raw, _) = keyItems[idx].kind, raw == "." || raw == "," {
                // Apple's "." sits right under n: a thumb landing on its top edge mid-word usually meant n/m.
                // A comma key in the user's bottom row sits under the letters the same way.
                if raw == ".", Self.periodEdgeWordEndScale > 0 {
                    return resolveBottomRightEdgeTap(keyIndex: idx, at: scored, band: Self.periodEdgeBand,
                                                     endScale: Self.periodEdgeWordEndScale, emptyPrefixEnd: 0.05,
                                                     endProvider: periodEndProbabilityProvider)
                }
                return resolveSpaceEdgeTap(spaceIndex: idx, at: scored, endScale: Self.periodEdgeEndScale)
            }
            if page == .letters, case .returnKey = keyItems[idx].kind {
                return resolveBottomRightEdgeTap(keyIndex: idx, at: scored, band: Self.returnEdgeBand,
                                                 endScale: Self.returnEdgeEndScale, emptyPrefixEnd: Self.returnEdgeEmptyPrefixEnd)
            }
            if page == .letters, isSplitActive, fieldTakesWords, !sliding, !activeWordPrefix.isEmpty, case .shift = keyItems[idx].kind {
                return resolveBottomRightEdgeTap(keyIndex: idx, at: scored, band: Self.shiftEdgeBand, endScale: 1,
                                                 emptyPrefixEnd: 0, endProvider: { _ in Self.shiftMidWordProbability })
            }
            return applyPrefixSeamBiasIfApplicable(directIndex: idx, at: point, scored: scored)
        }

        // In standard mode, every tap inside the keyboard grid resolves to its nearest key (zero dead zones).
        // In split mode a thumb that reaches past the inner letters or a space half still types them; the rest of the empty centre channel
        // stays dead, so a resting thumb types nothing.
        var bestIdx: Int?
        var bestDistSq: CGFloat = isSplitActive ? Self.splitChannelReach * Self.splitChannelReach : .greatestFiniteMagnitude
        for (idx, item) in keyItems.enumerated() {
            // The channel's margin is the same on both sides, though a key's area reaches further right than left.
            // The space halves' areas reach on under g and v, so theirs is where a space aimed too far in is measured from.
            var area = isSplitActive ? item.visualFrame.insetBy(dx: -metrics.keyGap / 2, dy: -metrics.rowGap / 2) : item.hitFrame
            if isSplitActive, case .space = item.kind { area = item.hitFrame.insetBy(dx: -metrics.keyGap / 2, dy: 0) }
            let clampedX = min(max(point.x, area.minX), area.maxX)
            let clampedY = min(max(point.y, area.minY), area.maxY)
            let dx = point.x - clampedX
            let dy = point.y - clampedY
            let distSq = dx * dx + dy * dy
            if distSq < bestDistSq {
                bestDistSq = distSq
                bestIdx = idx
            }
        }
        if let idx = bestIdx {
            return applyPrefixSeamBiasIfApplicable(directIndex: idx, at: point, scored: scored)
        }
        return nil
    }

    /// Apple-style probabilistic key resolution. For a letter tap mid-word, every nearby letter key is scored
    /// by a 2D Gaussian on the distance from its center times the probability of that letter coming next
    /// (from `letterPriorProvider`), and the best one wins. A thumb landing 5–12pt into `f` after "testin"
    /// therefore types `g`, while a tap in the central zone of a key always types that key.
    ///
    /// - A tap vertically inside a key row only competes with keys of that row; it never jumps rows.
    /// - A tap in the gap below the bottom letter row also competes with the space bar, weighted by how likely
    ///   the word is to end here (thumbs aimed at space undershoot into that gap: "this" + gap -> space).
    /// - With no language signal (empty prior, e.g. an already-broken word) letters are left as hit.
    private func applyPrefixSeamBiasIfApplicable(directIndex: Int, at point: CGPoint, scored: CGPoint) -> Int {
        guard page == .letters, !activeWordPrefix.isEmpty, directIndex < keyItems.count else {
            return directIndex
        }
        let direct = keyItems[directIndex]
        guard case .character(let directRaw, _) = direct.kind,
              directRaw.count == 1,
              let directCh = directRaw.lowercased().first,
              directCh.isLetter else {
            return directIndex
        }

        // Central zone of the hit key is never overridden (deliberate taps on unlikely letters must work).
        let pitch = letterPitch(for: direct)
        let center = CGPoint(x: direct.visualFrame.midX, y: direct.visualFrame.midY)
        if abs(point.x - center.x) < pitch.width * 0.22 && abs(point.y - center.y) < pitch.height * 0.25 {
            return directIndex
        }

        // The space bar competes with the lower part of the letter keys right above it and with the gap between
        // (after AOSP LatinIME, Apache-2.0, where the space key is part of every nearby tap's proximity set): thumbs
        // aimed at space land low on c–m once the word is done ("photos" + low v -> space).
        if point.y > direct.visualFrame.midY + pitch.height * CGFloat(Self.spaceCompeteMinDy),
           let spaceIdx = spaceKeyIndex(below: direct, near: point) {
            if spaceBeatsLetters(at: scored, hit: point, spaceIndex: spaceIdx, row: direct) {
                if telemetry.isEnabled { lastBiasNote = "\(directRaw)->space prefix=\(activeWordPrefix)" }
                return spaceIdx
            }
        }

        var prior = letterPriorProvider?(activeWordPrefix) ?? [:]
        if prior.isEmpty && letterPriorProvider == nil {
            let likely = TextPredictionEngine.likelyNextLetters(forPrefix: activeWordPrefix)
            for ch in likely { prior[ch] = 1.0 / Double(likely.count) }
        }
        // Only re-target taps whose directly-hit letter is genuinely unlikely here (like "testin" + f),
        // so plausible letters are never swapped for a merely MORE likely neighbor.
        if let p = prior[directCh], p >= 0.03 { return directIndex }

        // No language signal at all: leave the tap exactly where it landed.
        if prior.isEmpty { return directIndex }

        // Taps inside a row's vertical band compete only with that row (no "e" -> "s" jumps).
        let insideRowBand = point.y >= direct.visualFrame.minY && point.y <= direct.visualFrame.maxY

        let lambda = 0.2
        var bestIdx = directIndex
        var bestScore = -Double.greatestFiniteMagnitude
        for (idx, item) in keyItems.enumerated() {
            guard let spatial = spatialLogLikelihood(of: item, at: scored),
                  case .character(let raw, _) = item.kind,
                  let ch = raw.lowercased().first else { continue }
            if insideRowBand && abs(item.visualFrame.midY - direct.visualFrame.midY) > 1 { continue }
            let letterPrior = (1 - lambda) * (prior[ch] ?? 0) + lambda / 26.0
            let score = spatial + log(letterPrior)
            if score > bestScore {
                bestScore = score
                bestIdx = idx
            }
        }

        if bestIdx != directIndex, telemetry.isEnabled {
            let newP = (keyItems[bestIdx].kind.letter.flatMap { prior[$0] }) ?? 0
            lastBiasNote = "\(directRaw)->\(TouchTelemetry.describe(keyItems[bestIdx].kind)) prefix=\(activeWordPrefix) p(\(directRaw))=\(String(format: "%.3f", prior[directCh] ?? 0)) p(new)=\(String(format: "%.3f", newP))"
        }
        return bestIdx
    }

    // MARK: Space vs the letters above it

    /// When `index` is a bottom-row function key and `point` is in the gap above its keycap, the letter key right
    /// above (from the laid-out frames, so any user bottom row works), else nil.
    private func letterIndexAboveFunctionKeyGap(_ index: Int, at point: CGPoint) -> Int? {
        let item = keyItems[index]
        switch item.kind {
        case .returnKey, .globe, .emoji, .pageToggle: break
        case .character(let raw, _) where raw == "." || raw == ",": break
        default: return nil
        }
        guard point.y < item.visualFrame.minY else { return nil }
        var best: (idx: Int, dx: CGFloat)?
        for (idx, other) in keyItems.enumerated() {
            guard other.kind.letter != nil, other.visualFrame.maxY <= item.visualFrame.minY,
                  item.visualFrame.minY - other.visualFrame.maxY <= metrics.rowGap + 1,
                  point.x >= other.hitFrame.minX - 0.5, point.x <= other.hitFrame.maxX + 0.5 else { continue }
            let dx = abs(other.visualFrame.midX - point.x)
            if best == nil || dx < best!.dx { best = (idx, dx) }
        }
        return best?.idx
    }

    /// The space bar (or space half) right below `letterKey`'s row near `point`: its top edge one row gap under the
    /// letter, and `point` within about a key of it horizontally. Uses the laid-out frames, so it follows the user's
    /// own bottom row (`BottomRowSolver`) and the split layout.
    private func spaceKeyIndex(below letterKey: KeyLayoutItem, near point: CGPoint) -> Int? {
        var best: (idx: Int, dx: CGFloat)?
        for (idx, item) in keyItems.enumerated() {
            guard case .space = item.kind,
                  item.visualFrame.minY > letterKey.visualFrame.maxY,
                  item.visualFrame.minY - letterKey.visualFrame.maxY <= metrics.rowGap + 1 else { continue }
            let dx = max(0, max(item.visualFrame.minX - point.x, point.x - item.visualFrame.maxX))
            guard dx < CGFloat(metrics.keyPitch) * 0.5 else { continue }
            if best == nil || dx < best!.dx { best = (idx, dx) }
        }
        return best?.idx
    }

    /// log P(tap | space) for the space bar at `spaceIndex`, with the letters' spread (`spaceSigmaY` row pitches
    /// vertically, `tapSigmaX` key pitches horizontally outside the bar). The bar is wide: only its vertical
    /// distance counts inside it.
    private func spaceLogLikelihood(_ space: KeyLayoutItem, at point: CGPoint, sigmaY: Double) -> Double {
        let sx = Double(metrics.keyPitch) * Self.tapSigmaX
        let sy = Double(metrics.rowPitch) * sigmaY
        let dx = Double(max(0, max(space.visualFrame.minX - point.x, point.x - space.visualFrame.maxX))) / sx
        let dy = Double(point.y - space.visualFrame.midY) / sy
        return -0.5 * (dx * dx + dy * dy)
    }

    /// Bayes decision for a tap low on a letter key (or in the gap under it) with a space bar below:
    /// P(word ends) · P(tap | space) against P(word goes on) · Σ w(letter) · P(tap | nearby letter of that row).
    /// The letter weights are the next-letter prior, tempered (`spaceLetterPriorPower`; 0 = geometry only) because
    /// the prior is unreliable after a mis-hit: "to" + a tap under b is a space, "the" + a tap low on m is still
    /// "them". Leaning to the letter is cheap: a letter the user didn't mean is still repaired at the next space (a
    /// two-word reading of the glued token, priced with this tap's space likelihood), a space they didn't mean isn't.
    /// `hit`: where the tap counts as being when it is asked which key it is on (see `hitTestKeyIndex`).
    private func spaceBeatsLetters(at point: CGPoint, hit: CGPoint, spaceIndex: Int, row: KeyLayoutItem) -> Bool {
        guard !activeWordPrefix.isEmpty, let provider = wordEndProbabilityProvider else { return false }
        let endProb = min(0.95, max(0, provider(activeWordPrefix)))
        guard endProb > 0 else { return false }
        let sigmaY = Self.spaceSigmaY
        let sx = Double(metrics.keyPitch) * Self.tapSigmaX
        let sy = Double(metrics.rowPitch) * sigmaY
        // In the gap (on no keycap) under a letter that can't come next, the language decides fully, as it always has
        // here: each letter weighs its own next-letter probability (1/26 each for a word no prior knows). Otherwise
        // the prior is tempered and relative to the likeliest letter, so a letter with no prior keeps its full
        // geometric weight.
        let power = Self.spaceLetterPriorPower
        let prior = letterPriorProvider?(activeWordPrefix) ?? [:]
        let topPrior = prior.values.max() ?? 0
        let inGap = hit.y > row.visualFrame.maxY && (row.kind.letter.flatMap { prior[$0] } ?? 0) < 0.03 &&
            (endProb >= Self.gapFullPriorMinEnd || prior.isEmpty)
        var letterMass = 0.0
        for item in keyItems {
            guard let ch = item.kind.letter, abs(item.visualFrame.midY - row.visualFrame.midY) <= 1,
                  abs(item.visualFrame.midX - point.x) < CGFloat(metrics.keyPitch) * 1.5 else { continue }
            let c = learnedCenter(for: item)
            let dx = Double(point.x - c.x) / sx
            let dy = (Double(point.y - c.y) - Self.letterTapDrop * Double(metrics.rowPitch)) / sy
            // 1 for the likeliest next letter (and for every letter when there is no prior), less for unlikely ones.
            let p = 0.8 * (prior[ch] ?? 0) + 0.2 / 26
            let weight = inGap ? (topPrior > 0 ? p : 1.0 / 26) : (topPrior > 0 ? pow(p / (0.8 * topPrior + 0.2 / 26), power) : 1)
            letterMass += weight * exp(-0.5 * (dx * dx + dy * dy))
        }
        guard letterMass > 0 else { return false }
        let spaceScore = spaceLogLikelihood(keyItems[spaceIndex], at: point, sigmaY: sigmaY) + log(endProb)
        return spaceScore - Self.spaceLetterBiasNats > log(letterMass) + log(1 - endProb)
    }

    /// Space competes only below this offset from the letter's centre (row pitches; the central zone is kept).
    nonisolated(unsafe) static var spaceCompeteMinDy = 0.25
    /// Vertical tap spread for the space-vs-letter decision (row pitches).
    nonisolated(unsafe) static var spaceSigmaY = 0.30
    /// How far below a letter's centre taps aimed at it land on average (row pitches).
    nonisolated(unsafe) static var letterTapDrop = 0.0
    /// Extra evidence space needs over the letters (nats): a wrong letter is repaired later, a wrong space isn't.
    nonisolated(unsafe) static var spaceLetterBiasNats = 0.0
    /// The full-prior gap rule applies only to words at least this likely to end (or with no prior at all).
    nonisolated(unsafe) static var gapFullPriorMinEnd = 0.7
    /// How much the next-letter prior weighs the letters against space (0 = geometry only, 1 = full Bayes).
    nonisolated(unsafe) static var spaceLetterPriorPower = 0.0

    /// Horizontal key pitch and row pitch around a letter key.
    private func letterPitch(for item: KeyLayoutItem) -> CGSize {
        CGSize(width: item.visualFrame.width + metrics.keyGap,
               height: item.visualFrame.height + metrics.rowGap)
    }

    /// Mirror of the bottom-row → space logic: a tap on the TOP edge of the space bar (thumbs land low on
    /// c/v/b/n/m) is weighed against the letters above it. Letter vs space is decided by geometry (distance from
    /// each key's centre) and by how likely the word is to end here — not by which letter comes next, which is
    /// unreliable after an earlier mis-hit. At the start of a word a space is rarely meant.
    /// Resolves a tap on the top edge of a bottom-row key (space, or the "." key) against the letters above.
    /// `endScale` scales how likely the word is to end with this key (a period ends fewer words than a space).
    private func resolveSpaceEdgeTap(spaceIndex: Int, at point: CGPoint, endScale: Double = 1) -> Int {
        let space = keyItems[spaceIndex]
        let rowPitch = Double(metrics.rowPitch)
        // Mid-word on the space bar a wrong space is repaired at the next word boundary (the space merge), so the
        // band is narrower there; a double space at a word start is not repaired.
        let band = endScale != 1 ? Self.periodEdgeBand
            : activeWordPrefix.isEmpty ? Self.spaceEdgeBandUnrepaired : Self.spaceEdgeBand
        guard Double(point.y - space.visualFrame.minY) < rowPitch * band else { return spaceIndex }
        // A finished-looking (even misspelled) word is often meant to end: floor the end probability by length.
        let floor = activeWordPrefix.count >= 3 ? Self.spaceEdgeFloorLong : Self.spaceEdgeFloorShort
        let endProb = endScale * (activeWordPrefix.isEmpty
            ? 0.05
            : min(0.9, max(floor, wordEndProbabilityProvider?(activeWordPrefix) ?? 0.5)))
        let sigmaY = rowPitch * tapSpreadY
        let dySpace = Double(point.y - space.visualFrame.midY) / sigmaY
        let spaceScore = -0.5 * dySpace * dySpace + log(endProb)

        let prior = activeWordPrefix.isEmpty ? [:] : (letterPriorProvider?(activeWordPrefix) ?? [:])
        var letterMass = 0.0
        var bestIdx: Int?
        var bestLetterScore = -Double.greatestFiniteMagnitude
        for (idx, item) in keyItems.enumerated() {
            guard let ch = item.kind.letter, item.visualFrame.maxY <= space.visualFrame.minY + 1,
                  abs(item.visualFrame.midX - point.x) < CGFloat(metrics.keyPitch) * 1.5,
                  let spatial = spatialLogLikelihood(of: item, at: point) else { continue }
            letterMass += exp(spatial)
            let letterPrior = prior.isEmpty ? 1.0 / 26.0 : 0.8 * (prior[ch] ?? 0) + 0.2 / 26.0
            let score = spatial + log(letterPrior)
            if score > bestLetterScore {
                bestLetterScore = score
                bestIdx = idx
            }
        }
        guard let bestIdx, letterMass > 0 else { return spaceIndex }
        return log(letterMass) + log(1 - endProb) > spaceScore ? bestIdx : spaceIndex
    }

    /// A tap on the top edge of the return key (under m and delete) or of the "." key (under n), weighed against the
    /// letters above it by how finished the word looks, as `resolveSpaceEdgeTap` does for space: a thumb landing low
    /// on m mid-sentence types m, not a line break ("pick ⏎E up" for "pick me up"), and a sentence's last "." landing
    /// on the key's top edge is a period, not "n" ("forgotn"). Unlike space, the word-end probability has no floor:
    /// a misspelled word still being typed ("remin") goes on with the letter. The middle of either key always types
    /// it. docs/research/short-word-correction.md.
    private func resolveBottomRightEdgeTap(keyIndex: Int, at point: CGPoint, band: Double, endScale: Double,
                                           emptyPrefixEnd: Double, endProvider: ((String) -> Double)? = nil) -> Int {
        let key = keyItems[keyIndex]
        let rowPitch = Double(metrics.rowPitch)
        guard band > 0, Double(point.y - key.visualFrame.minY) < rowPitch * band else { return keyIndex }
        let endProb = endScale * (activeWordPrefix.isEmpty
            ? emptyPrefixEnd
            : min(0.9, (endProvider ?? wordEndProbabilityProvider)?(activeWordPrefix) ?? 0.5))
        guard endProb > 0, endProb < 1 else { return keyIndex }
        let sigmaY = rowPitch * tapSpreadY
        let dyKey = Double(point.y - key.visualFrame.midY) / sigmaY
        let keyScore = -0.5 * dyKey * dyKey + log(endProb)
        let prior = activeWordPrefix.isEmpty ? [:] : (letterPriorProvider?(activeWordPrefix) ?? [:])
        var letterMass = 0.0
        var best: (idx: Int, score: Double)?
        for (idx, item) in keyItems.enumerated() {
            guard let ch = item.kind.letter, item.visualFrame.maxY <= key.visualFrame.minY + 1,
                  abs(item.visualFrame.midX - point.x) < CGFloat(metrics.keyPitch) * 1.5,
                  let spatial = spatialLogLikelihood(of: item, at: point) else { continue }
            letterMass += exp(spatial)
            let letterPrior = prior.isEmpty ? 1.0 / 26.0 : 0.8 * (prior[ch] ?? 0) + 0.2 / 26.0
            let score = spatial + log(letterPrior)
            if best == nil || score > best!.score { best = (idx, score) }
        }
        guard let best, letterMass > 0 else { return keyIndex }
        return log(letterMass) + log(1 - endProb) > keyScore ? best.idx : keyIndex
    }

    /// Split keyboard, a word in progress: the space half that a tap on the inner end of the emoji, globe or 123 key
    /// beside it meant (or "." or return, beside a narrow half), or nil. Each half of the space bar is a third of a whole one, so thumbs miss it onto these keys,
    /// and one of them opening mid-sentence costs the rest of it, where a space nobody meant costs one tap. The likelier
    /// the word is over, the further in the space reaches. The rest of the key is always itself, and with no word in
    /// progress (after a space, in an empty field) all of it is. docs/research/split-typing.md.
    private func splitSpaceBesideKey(_ index: Int, at point: CGPoint) -> Int? {
        let key = keyItems[index].visualFrame
        var narrowOnly = false
        switch keyItems[index].kind {
        case .emoji, .globe, .pageToggle: break
        case .returnKey: narrowOnly = true
        case .character(let raw, _) where raw == ".": narrowOnly = true
        default: return nil
        }
        let floor = activeWordPrefix.count >= 3 ? Self.spaceEdgeFloorLong : Self.spaceEdgeFloorShort
        let endProb = min(0.95, max(floor, wordEndProbabilityProvider?(activeWordPrefix) ?? 0.5))
        let reach = key.width * Self.splitSpaceReach * CGFloat(endProb)
        return keyItems.firstIndex { item in
            guard case .space = item.kind, !narrowOnly || item.visualFrame.width < Self.splitNarrowSpace else { return false }
            switch gapEdge(from: key, to: item.visualFrame) {
            case .maxXEdge: return point.x > key.maxX - reach
            case .minXEdge: return point.x < key.minX + reach
            default: return false
            }
        }
    }

    /// Unfolded the gap under a key is nearly all that key's. Where the user put space under shift or delete, a tap in the
    /// lower half of that gap, a word in progress, is a space that landed high. Not right after a delete: people delete
    /// several letters in a row.
    private func spaceUnderKey(_ index: Int, at point: CGPoint) -> Int? {
        let key = keyItems[index]
        guard key.kind == .shift || key.kind == .delete, !lastTouchWasDelete,
              point.y > key.visualFrame.maxY + metrics.rowGap / 2 else { return nil }
        return keyItems.firstIndex { item in
            guard case .space = item.kind else { return false }
            return point.x >= item.visualFrame.minX && point.x <= item.visualFrame.maxX
        }
    }

    /// The side of `key` that `space` stands right beside, if it does.
    private func gapEdge(from key: CGRect, to space: CGRect) -> CGRectEdge? {
        if abs(space.minX - key.maxX - metrics.keyGap) < 1 { return .maxXEdge }
        if abs(key.minX - space.maxX - metrics.keyGap) < 1 { return .minXEdge }
        return nil
    }

    /// How far into the key beside it a split space half reaches when the word is surely over (share of that key's width).
    /// Kept short of the middle: a tap on the emoji itself is always an emoji.
    nonisolated(unsafe) static var splitSpaceReach: CGFloat = 0.2
    /// A half narrower than this reaches into "." and return too: the wider ones aren't missed that far. "," is left whole,
    /// since what follows it tells (`commaMayBeSpace`).
    nonisolated(unsafe) static var splitNarrowSpace: CGFloat = 110
    /// The part of the comma key where a comma may have been a space, on any layout.
    nonisolated(unsafe) static var commaSpaceReach: CGFloat = 0.4
    /// How far into the empty channel between the halves a tap still types the nearest key (points).
    nonisolated(unsafe) static var splitChannelReach: CGFloat = 16
    /// Top band of the split keyboard's shift key (row pitches) that competes with "a" above it mid-word; 0 turns it off.
    nonisolated(unsafe) static var shiftEdgeBand = 0.12
    /// How often a tap there really is for shift: hardly anyone changes case inside a word.
    nonisolated(unsafe) static var shiftMidWordProbability = 0.05

    /// How likely a "." is where a word ends (scales the word-end probability); 0 = the older space-style rule
    /// (`periodEdgeEndScale`, with its word-end floor).
    nonisolated(unsafe) static var periodEdgeWordEndScale = 0.8
    /// Top band of the return key (row pitches) that competes with the letters above; 0 turns it off.
    nonisolated(unsafe) static var returnEdgeBand = 0.25
    /// How likely a return is where a space would end the word (a return ends fewer words than a space).
    nonisolated(unsafe) static var returnEdgeEndScale = 0.3
    /// …and with no word in progress (after a space, or in an empty field), where a line break is rare.
    nonisolated(unsafe) static var returnEdgeEmptyPrefixEnd = 0.05

    /// How far into the space bar, mid-word, a tap still competes with the letters above it (row pitches).
    /// 0.15 before the space merge (`TextPredictionEngine.spaceMerge`); with a wrong space now repairable at the next
    /// word boundary, 0.10 is better on dev400 (docs/research/space-merge-decoding.md §3).
    nonisolated(unsafe) static var spaceEdgeBand = 0.10
    /// The same band at a word start, where a wrong space (a double space) is not repaired later: 0.10 there was
    /// worse on dev400 (WER +0.08 points).
    nonisolated(unsafe) static var spaceEdgeBandUnrepaired = 0.15
    /// The band on the "." (or ",") key's top edge, for both the word-end rule above (`periodEdgeWordEndScale`) and
    /// the older space-style rule. 0.10 (was 0.15, shared with the space bar) on dev400: a period
    /// aimed at the key's top edge at a sentence end stops coming out as "n" ("laten" → "late."), at the price of a
    /// few mid-word n taps read as "." (WER 8.93 → 8.78, false corrections 3.10 → 2.96 per 100 clean words).
    nonisolated(unsafe) static var periodEdgeBand = 0.10
    nonisolated(unsafe) static var periodEdgeEndScale = 0.3
    nonisolated(unsafe) static var spaceEdgeFloorLong = 0.5
    nonisolated(unsafe) static var spaceEdgeFloorShort = 0.17

    /// Spread of a tap around its key centre, in key pitch / row pitch (tuned on the replay benchmark).
    nonisolated(unsafe) static var tapSigmaX = 0.40
    nonisolated(unsafe) static var tapSigmaY = 0.38
    /// The split keyboard's vertical spread, in points: a thumb is no more exact because the rows are shorter
    /// (docs/research/split-typing.md).
    nonisolated(unsafe) static var splitTapSpreadY = 26.0
    /// Vertical spread in row pitches on the keyboard showing now.
    private var tapSpreadY: Double { isSplitActive ? Self.splitTapSpreadY / Double(metrics.rowPitch) : Self.tapSigmaY }

    /// Learned per-key tap offsets ("Learn How I Type"); tests inject an in-memory store.
    var touchModel: TouchModelStore = .shared
    /// A letter tap waiting to be learned: how far from its key's centre it landed, in pitch units, and the layout it was
    /// made on (the keyboard may have turned or folded by the time it is learned).
    private struct WordTap {
        let letter: Character, layout: String
        let dx: Double, dy: Double
    }

    /// Taps of the word being typed, labelled once the word stands.
    private var pendingWordTaps: [WordTap] = []
    /// The last word that stood, learned once the next word is committed (see `labelPendingTaps`).
    private var heldWordTaps: [WordTap] = []

    /// Touch offsets are learned per layout. The unfolded Duo's two orientations are two layouts: its keys are a quarter
    /// wider in landscape and the thumbs come from elsewhere.
    private var touchLayoutKey: String {
        let turned = isWideLayout ? "-\(WideKeyboardOrientation.classify(keyboardWidth: bounds.width, screenSize: nil).rawValue)" : ""
        return "\(metrics.widthClass)\(turned)\(isSplitActive ? "-split" : "")\(oneHandedSideInUse == .off ? "" : "-onehanded")"
    }

    /// Where taps aimed at `item` really land: the visual centre, shifted by the user's learned offset.
    fileprivate func learnedCenter(for item: KeyLayoutItem) -> CGPoint {
        let center = CGPoint(x: item.visualFrame.midX, y: item.visualFrame.midY)
        guard let letter = item.kind.letter else { return center }
        let offset = touchModel.offset(letter: letter, layout: touchLayoutKey)
        guard offset.dx != 0 || offset.dy != 0 else { return center }
        let pitch = letterPitch(for: item)
        return CGPoint(x: center.x + CGFloat(offset.dx) * pitch.width, y: center.y + CGFloat(offset.dy) * pitch.height)
    }

    /// Undoes this user's learned bias before hit-testing: a tap on a letter key or near one is moved by the learned
    /// offset of the nearest letter (only on the letters page, only once that key has enough taps). Unfolded, a tap on
    /// any other key stays where it is: nothing was learned about space, delete, shift or return. On the narrower
    /// keyboards such a tap moves too, as it always has: there it's as often a letter that landed low (typing replay:
    /// 7.46% wrong words with it, 7.58% without).
    private func learnedHitPoint(_ point: CGPoint) -> CGPoint {
        guard page == .letters, touchModel.hasLearnedKeys, touchModel.isEnabled else { return point }
        var nearest: KeyLayoutItem?
        var best = CGFloat.greatestFiniteMagnitude
        for item in keyItems where item.kind.letter != nil {
            let d = hypot(item.visualFrame.midX - point.x, item.visualFrame.midY - point.y)
            if d < best { best = d; nearest = item }
        }
        guard let item = nearest, let letter = item.kind.letter else { return point }
        let pitch = letterPitch(for: item)
        if metrics.isWide {
            let reach = max(metrics.keyGap, metrics.rowGap)
            guard item.visualFrame.insetBy(dx: -reach, dy: -reach).contains(point),
                  !keyItems.contains(where: { $0.kind.letter == nil && $0.visualFrame.contains(point) }) else { return point }
        } else {
            guard best < max(pitch.width, pitch.height) * 1.2 else { return point } // the space bar, edges
        }
        let offset = touchModel.offset(letter: letter, layout: touchLayoutKey)
        return CGPoint(x: point.x - CGFloat(offset.dx) * pitch.width, y: point.y - CGFloat(offset.dy) * pitch.height)
    }

    /// Remembers where a letter tap landed relative to its key (labelled later, if the word stands).
    func noteLetterTap(_ letter: Character, at point: CGPoint) {
        // The split keyboard has g and v on both halves: the copy that was tapped.
        let copies = keyItems.filter { $0.kind.letter == letter }
        guard let item = copies.min(by: { abs($0.visualFrame.midX - point.x) < abs($1.visualFrame.midX - point.x) }) else { return }
        let pitch = letterPitch(for: item)
        pendingWordTaps.append(WordTap(letter: letter, layout: touchLayoutKey,
                                       dx: Double(point.x - item.visualFrame.midX) / Double(pitch.width),
                                       dy: Double(point.y - item.visualFrame.midY) / Double(pitch.height)))
        if pendingWordTaps.count > 40 { pendingWordTaps.removeFirst(pendingWordTaps.count - 40) }
    }

    /// A word was committed. If it stood (not autocorrected, a known word) and its letters are exactly the
    /// letters tapped, each tap teaches the touch model where this user hits that key — one word later: the next
    /// word's commit may still revise this one (multi-word autocorrect), and then its taps were not what was meant
    /// (`discardHeldWord`).
    func labelPendingTaps(word: String, stood: Bool) {
        defer { pendingWordTaps.removeAll() }
        guard keysConfig.learnsTouches else { discardPendingTaps(); return } // Incognito
        flushHeldWord()
        guard stood, touchModel.isEnabled else { return }
        let letters = word.lowercased().filter { $0.isLetter }
        guard letters.count == pendingWordTaps.count,
              zip(letters, pendingWordTaps).allSatisfy({ $0 == $1.letter }) else { return }
        heldWordTaps = pendingWordTaps
    }

    /// The word whose taps are waiting to be learned was changed after all: forget them.
    func discardHeldWord() {
        heldWordTaps = []
    }

    private func flushHeldWord() {
        for tap in heldWordTaps {
            touchModel.add(letter: tap.letter, layout: tap.layout, dx: tap.dx, dy: tap.dy)
        }
        heldWordTaps = []
    }

    func discardPendingTaps() {
        pendingWordTaps.removeAll()
        heldWordTaps = []
    }

    /// Gaussian log-likelihood that a tap at `point` was aimed at single-letter key `item`
    /// (nil for non-letter keys or keys too far away to matter).
    private func spatialLogLikelihood(of item: KeyLayoutItem, at point: CGPoint) -> Double? {
        guard case .character(let raw, _) = item.kind, raw.count == 1, raw.first?.isLetter == true else { return nil }
        let pitch = letterPitch(for: item)
        let sigmaX = Double(pitch.width) * Self.tapSigmaX
        let sigmaY = Double(pitch.height) * tapSpreadY
        let center = learnedCenter(for: item)
        let dx = Double(point.x - center.x) / sigmaX
        let dy = Double(point.y - center.y) / sigmaY
        guard abs(dx) < 3.6 * 0.40 / Self.tapSigmaX, abs(dy) < 3.0 * 0.38 / tapSpreadY else { return nil }
        return -0.5 * (dx * dx + dy * dy)
    }

    /// The key a tap at `point` resolves to, exactly as a real touch would (probabilistic seam bias included).
    /// Used by the typing replay benchmark to drive the real hit-testing path.
    func resolvedKeyKind(at point: CGPoint) -> NativeKeyKind? {
        hitTestKeyIndex(at: point).map { keyItems[$0].kind }
    }

    /// Visual frames of the letter keys and the space bar (benchmarks place synthetic taps on them).
    var letterAndSpaceFrames: (letters: [Character: CGRect], space: CGRect?) {
        var letters: [Character: CGRect] = [:]
        var space: CGRect?
        for item in keyItems {
            if let ch = item.kind.letter { letters[ch] = item.visualFrame }
            if case .space = item.kind, space == nil { space = item.visualFrame }
        }
        return (letters, space)
    }

    /// Normalized spatial log-likelihoods for every letter near `point` (used by position-aware autocorrect).
    func letterLogLikelihoods(at point: CGPoint) -> [Character: Double] {
        guard page == .letters else { return [:] }
        var raw: [Character: Double] = [:]
        for item in keyItems {
            guard let ll = spatialLogLikelihood(of: item, at: point), let ch = item.kind.letter else { continue }
            raw[ch] = max(raw[ch] ?? -.greatestFiniteMagnitude, ll)
        }
        guard let maxLL = raw.values.max() else { return [:] }
        let logSum = maxLL + log(raw.values.reduce(0) { $0 + exp($1 - maxLL) })
        var out = raw.mapValues { $0 - logSum }
        // " ": how well the space bar explains this tap, on the same scale as the letters (they sum to 1; this one
        // is the space bar's likelihood relative to them). The decoder reads it as this tap's cost of having been a
        // space (AOSP LatinIME's space substitution, priced per tap). Only for a space bar right below the row.
        var space = -Double.greatestFiniteMagnitude
        for item in keyItems {
            guard case .space = item.kind else { continue }
            space = max(space, spaceLogLikelihood(item, at: point, sigmaY: tapSpreadY))
        }
        if space > -18 { out[" "] = space - logSum }
        return out
    }

    /// Commits a letter, first reporting where the tap landed so autocorrect can use the real touch position. A tap the
    /// keyboard moved under teaches nothing (`learns` false): where it lies on its key now is a guess.
    private func commitLetter(raw: String, startPoint: CGPoint, learns: Bool = true) {
        onFlushPendingSwipe?()
        characterCommitCount &+= 1
        if let report = onLetterTapGeometry, raw.count == 1, raw.first?.isLetter == true {
            report(letterLogLikelihoods(at: startPoint))
        }
        if learns, raw.count == 1, let letter = raw.lowercased().first, letter.isLetter {
            noteLetterTap(letter, at: startPoint)
        }
        lastTapCommitTime = CACurrentMediaTime()
        if raw == ",", commaMayBeSpace(at: startPoint) { onCommaBesideSpace?() }
        onCharacterCommit?(displayText(for: raw), false)
    }

    /// Whether a "," tapped at `point`, a word in progress, is near the space bar (or a half of it) beside its key.
    /// Only the user's own bottom row has a comma key. The typing replay asks too.
    func commaMayBeSpace(at point: CGPoint) -> Bool {
        guard page == .letters, !activeWordPrefix.isEmpty,
              let comma = keyItems.first(where: { $0.kind == .character(raw: ",", isTopRowLetter: false) })?.visualFrame
        else { return false }
        let reach = comma.width * Self.commaSpaceReach
        return keyItems.contains { item in
            guard case .space = item.kind else { return false }
            switch gapEdge(from: comma, to: item.visualFrame) {
            case .maxXEdge: return point.x > comma.maxX - reach
            case .minXEdge: return point.x < comma.minX + reach
            default: return false
            }
        }
    }

    /// Commits a space, first reporting where the tap landed relative to the letters above it (letters page only).
    private func commitSpace(startPoint: CGPoint) {
        if let report = onSpaceTapGeometry, page == .letters {
            report(letterLogLikelihoods(at: startPoint))
        }
        onSpaceTap?()
    }

    private func pruneCancelledOrDeadTouches() {
        // NEVER prune `.ended` touches here: at 120Hz, Thumb 1 often transitions to `.ended`
        // in the exact same UIEvent frame that Thumb 2 arrives in `touchesBegan`.
        let deadIDs = activeTouches.compactMap { id, state -> ObjectIdentifier? in
            guard let liveTouch = state.touch else { return id }
            return liveTouch.phase == .cancelled ? id : nil
        }
        for id in deadIDs {
            guard let state = activeTouches.removeValue(forKey: id) else { continue }
            state.longPressWork?.cancel()
            if state.keyIndex < keyViews.count {
                keyViews[state.keyIndex].setPressed(false)
            }
            if popupOwnerTouch == id {
                popupOwnerTouch = nil
                popupView.hide()
            }
            if state.isTrackpadActive {
                endTrackpadVisuals()
                onTrackpadEnded?()
            }
            if state.isSwiping {
                fadeSwipeTrail()
            }
            if state.isDeleteSwiping {
                keysActions?.deleteSwipeEnded(commit: false)
            } else if case .delete = state.keyKind {
                onDeletePressEnded?()
            } else if state.touch == nil && !state.hasCommitted {
                // If UIKit ever released a touch object without delivering touchesEnded/Cancelled,
                // commit pending character/space instead of silently dropping it.
                switch state.keyKind {
                case .character(let raw, _):
                    commitLetter(raw: raw, startPoint: state.startPoint, learns: !state.gridMoved)
                case .space:
                    commitSpace(startPoint: state.startPoint)
                default:
                    break
                }
            }
        }
        // These touches never reach touchesEnded, which runs a rebuild that waited for them.
        if !deadIDs.isEmpty { flushPendingRebuildIfNeeded() }
    }

    // MARK: - Key colours

    /// The colours of `keysConfig.keyColors`, or nil for the iPhone look.
    var keyColorPalette: KeyColorPalette? { keysConfig.keyColors.palette }

    /// Rebuilds the hatched shadow under the hand-drawn keys (once per layout; nothing for the iPhone and glass looks).
    private func updateKeyShadow() {
        guard keyColorPalette?.finish == .ink else {
            keyShadowLayer?.removeFromSuperlayer()
            keyShadowLayer = nil
            return
        }
        let shadow = keyShadowLayer ?? {
            let l = KeyInkShadowLayer()
            layer.insertSublayer(l, at: 0)
            keyShadowLayer = l
            return l
        }()
        let shapes = keyItems.filter { !$0.isGhost }.map {
            KeyInkShadowLayer.KeyShape(frame: $0.visualFrame, seed: KeyInkPaths.seed(for: $0.kind), radius: metrics.keyCornerRadius)
        }
        let c = keyColorPalette!.colors(dark: isDarkMode)
        shadow.update(bounds: bounds, keys: shapes, color: c.shadowColor, dark: isDarkMode, scale: traitCollection.displayScale)
        shadow.isHidden = editingPanelView != nil
    }

    private func refreshKeyShadowColor() {
        guard let shadow = keyShadowLayer, let palette = keyColorPalette else { return }
        shadow.setColor(palette.colors(dark: isDarkMode).shadowColor, dark: isDarkMode, scale: traitCollection.displayScale)
    }

    // MARK: - Key flicks

    /// The closed iPhone Duo's outer display (short side 466pt): in landscape its keyboard is as wide as the unfolded
    /// one's, but it follows the phone's key-flick setting ("unfolded" means the inner display). No window (unit
    /// tests): false.
    private var isOnClosedDuoDisplay: Bool { KeyboardLayoutMetrics.isClosedDuoScreen(window?.screen.bounds.size) }

    /// The character a letter key types when pulled down, when key flicks are on for this width (letters page only).
    func flickCharacter(for raw: String) -> String? {
        guard page == .letters, raw.count == 1, raw.first?.isLetter == true,
              keysConfig.keyFlicks.isOn(wide: isWideLayout && !isOnClosedDuoDisplay) else { return nil }
        // With the number row showing, the digits over the top row would only repeat it.
        return KeyFlicks.character(for: raw, layout: flickLayout, includeDigits: !showNumberRow)
    }

    /// A straight pull deeper than this reaches the key below and is left to swipe typing.
    var flickOverPull: CGFloat { metrics.rowPitch * KeyFlicks.overPullRowShare }

    /// Shows the pull on the key and in its callout; stops the long-press timer once the pull has begun.
    private func followFlick(_ state: inout ActiveTouch, from before: KeyFlickGesture?, touchID: ObjectIdentifier) {
        guard let flick = state.flick else { return }
        if flick.stopsLongPress, let work = state.longPressWork {
            work.cancel()
            state.longPressWork = nil
        }
        if state.keyIndex < keyViews.count {
            keyViews[state.keyIndex].setFlickProgress(flick.progress)
        }
        let wasCommitting = before?.commits == true
        if flick.commits != wasCommitting, keyPopupsEnabled, popupOwnerTouch == touchID,
           state.keyIndex < keyItems.count, case .character(let raw, _) = state.keyKind {
            popupView.showSingle(
                text: flick.commits ? flick.character : displayText(for: raw),
                above: keyItems[state.keyIndex].visualFrame,
                containerWidth: bounds.width,
                minY: popupMinY,
                fontSize: (metrics.letterFontSize * 1.7).rounded(),
                keyRadius: metrics.keyCornerRadius,
                isDarkMode: isDarkMode
            )
        }
        if telemetry.isEnabled, before?.isEngaged != true, flick.isEngaged, let touch = state.touch {
            telemetry.record("FL #\(telemetry.number(for: touch)) pull began \(flick.character)")
        }
    }

    /// Types a flick character as a typed one (punctuation after a word still corrects it, a digit is just a digit).
    private func commitFlick(_ character: String) {
        characterCommitCount &+= 1
        lastTapCommitTime = CACurrentMediaTime()
        onCharacterCommit?(character, false)
        KeyboardEventChannel.post(.keyFlickTyped) // lesson event
    }

    // MARK: - True Multi-Touch Rollover Handling

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onFlushPendingSwipe?()
        pruneCancelledOrDeadTouches()

        let ordered = touches.sorted { $0.timestamp < $1.timestamp }
        for touch in ordered {
            let point = touch.location(in: self)
            let touchID = ObjectIdentifier(touch)

            if waitingEmoji != nil, settleWaitingEmoji(before: point) { return }

            // 1. ROLLOVER: commit every earlier uncommitted touch (strict chronological order) BEFORE
            //    hit-testing this one. Otherwise the seam bias below runs against a word prefix that is
            //    missing the still-held previous letter, i.e. it biases against the wrong prefix.
            commitRolloverTouchesIfNeeded(newTouch: touch, at: touch.timestamp)

            // Two-thumb selection: while one thumb drives the space-bar trackpad, a touch anywhere else on the
            // keyboard types nothing; it turns the drag into a selection (like Apple's two-finger trackpad).
            if isCurrentlyInTrackpadMode, activeTouches.values.contains(where: { $0.isTrackpadActive }) {
                var modifier = ActiveTouch(touch: touch, beganTimestamp: touch.timestamp, keyIndex: keyViews.count,
                                           keyKind: .space(isRightHalf: false), startPoint: point)
                modifier.hasCommitted = true
                activeTouches[touchID] = modifier
                showTrackpadSelectionLabel()
                onTrackpadSelectionBegan?()
                continue
            }

            guard let idx = hitTestKeyIndex(at: point), idx < keyItems.count else {
                if telemetry.isEnabled {
                    telemetry.record("B-MISS #\(telemetry.number(for: touch)) p=\(TouchTelemetry.fmt(point)) bounds=\(TouchTelemetry.fmt(CGPoint(x: bounds.width, y: bounds.height)))")
                }
                continue
            }
            let item = keyItems[idx]
            lastTouchWasDelete = item.kind == .delete

            if telemetry.isEnabled {
                let lat = CACurrentMediaTime() - touch.timestamp
                telemetry.record("B #\(telemetry.number(for: touch)) k=\(TouchTelemetry.describe(item.kind)) p=\(TouchTelemetry.fmt(point)) lat=\(TouchTelemetry.ms(lat)) inKey=\(item.visualFrame.contains(point) ? 1 : 0) r=\(String(format: "%.1f", touch.majorRadius)) set=\(touches.count) all=\(event?.allTouches?.count ?? -1) act=\(activeTouches.count)")
                if let note = lastBiasNote {
                    telemetry.record("BIAS #\(telemetry.number(for: touch)) \(note)")
                }
            }
            lastBiasNote = nil

            // 2. Provide immediate frame-0 visual & haptic response and register the touch.
            keyViews[idx].setPressed(true)

            var state = ActiveTouch(
                touch: touch,
                beganTimestamp: touch.timestamp,
                keyIndex: idx,
                keyKind: item.kind,
                startPoint: point,
                startInWindow: touch.location(in: nil),
                gridAtStart: gridInWindow
            )
            switch item.kind {
            case .pageToggle, .symbolToggle, .shift:
                state.slideOrigin = item.kind
                state.pageBeforePress = page
                state.shiftBeforePress = shiftState
                state.commitCountAtDown = characterCommitCount
            default:
                break
            }
            activeTouches[touchID] = state
            var activeState = state

            switch item.kind {
            case .character(let raw, let isTopRowLetter):
                onKeyTouchDownHaptic?(false)
                configureCharacterTouch(
                    &activeState,
                    touchID: touchID,
                    raw: raw,
                    isTopRowLetter: isTopRowLetter,
                    visualFrame: item.visualFrame
                )
                if swipeTypingEnabled, page == .letters, item.kind.letter != nil {
                    activeState.swipePoints = [point]
                    activeState.swipeTimes = [touch.timestamp]
                }
                if let flick = flickCharacter(for: raw) {
                    activeState.flick = KeyFlickGesture(character: flick, start: point)
                }
                activeTouches[touchID] = activeState

            case .delete:
                onDeletePressBegan?()

            case .space:
                onKeyTouchDownHaptic?(true)
                let work = DispatchWorkItem { [weak self] in
                    guard let self,
                          var current = self.activeTouches[touchID],
                          !current.hasCommitted,
                          let liveTouch = current.touch,
                          liveTouch.phase != .ended,
                          liveTouch.phase != .cancelled,
                          current.keyIndex < self.keyViews.count,
                          case .space = current.keyKind else { return }
                    current.isTrackpadActive = true
                    current.trackpadDrag = TrackpadDragTracker(at: self.location(of: liveTouch, &current))
                    self.activeTouches[touchID] = current
                    if self.telemetry.isEnabled {
                        self.telemetry.record("TP #\(self.telemetry.number(for: liveTouch)) trackpad began")
                    }
                    self.beginTrackpadVisuals(activeSpaceIndex: current.keyIndex)
                    self.onTrackpadBegan?()
                }
                activeState.longPressWork = work
                activeTouches[touchID] = activeState
                // Apple-calibrated 0.46s dwell so normal/heavy Space taps never accidentally enter trackpad mode.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.46, execute: work)

            case .globe:
                onKeyTouchDownHaptic?(true)
                if let event, let forward = onGlobeTouchEvent {
                    activeState.isSystemGlobe = true
                    activeTouches[touchID] = activeState
                    forward(self, event)
                } else if let event, let hold = onGlobeHoldEvent {
                    // Several languages: iOS gets the whole press from touch-down (its list of keyboards needs the
                    // real touch-down to start its own hold timer); a quick lift is kept for the next language.
                    activeState.isSystemGlobe = true
                    activeState.isLanguageGlobe = true
                    activeTouches[touchID] = activeState
                    hold(self, event)
                }

            case .shift:
                // Native: shift and the page keys act on touch-down so the finger can slide onto a key.
                onKeyTouchDownHaptic?(true)
                onShiftTap?()

            case .pageToggle:
                onKeyTouchDownHaptic?(true)
                onToggleNumberPage?()

            case .symbolToggle:
                onKeyTouchDownHaptic?(true)
                onToggleSymbolPage?()

            case .mic, .emoji, .returnKey:
                onKeyTouchDownHaptic?(true)
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let touchID = ObjectIdentifier(touch)
            guard var state = activeTouches[touchID], !state.hasCommitted else { continue }
            // Press-and-slide types the key under the finger, wherever the keys are now; everything else is travel.
            let point = state.slideOrigin == nil ? location(of: touch, &state) : touch.location(in: self)

            if state.slideOrigin == nil && !state.isSystemGlobe {
                if state.isSwiping {
                    let coalesced = event?.coalescedTouches(for: touch) ?? [touch]
                    for t in coalesced {
                        state.swipePoints.append(t.location(in: self))
                        state.swipeTimes.append(t.timestamp)
                    }
                    activeTouches[touchID] = state
                    updateSwipeTrail(state.swipePoints, times: state.swipeTimes)
                    continue
                }
                // Key flicks: follow the pull first, so the swipe check below knows whether to wait.
                let flickBefore = state.flick
                if state.flick != nil {
                    if state.isAlternatesActive {
                        state.flick?.cancel()
                    } else {
                        state.flick?.move(to: point)
                    }
                }
                if !state.swipePoints.isEmpty, !state.isAlternatesActive, !state.gridMoved, activeTouches.count == 1 {
                    state.swipePoints.append(point)
                    state.swipeTimes.append(touch.timestamp)
                    let displacement = hypot(point.x - state.startPoint.x, point.y - state.startPoint.y)
                    // Two thumbs overlap: the earlier tap is often committed after this finger landed.
                    let sinceLastTap = max(0, state.beganTimestamp - lastTapCommitTime)
                    // A straight pull short of the key below is a flick, not a swipe (yet).
                    let flickHolds = state.flick?.holdsOffSwipe(at: point, overPull: flickOverPull) == true
                    if !flickHolds, SwipeDecoder.isSwipe(displacement: displacement,
                                            elapsed: touch.timestamp - state.beganTimestamp,
                                            keyWidth: letterKeyWidth,
                                            sinceLastTap: sinceLastTap) {
                        state.flick?.cancel()
                        beginSwipe(&state, touchID: touchID, travel: displacement, sinceLastTap: sinceLastTap)
                        activeTouches[touchID] = state
                        updateSwipeTrail(state.swipePoints, times: state.swipeTimes)
                        continue
                    }
                }
                if !state.isAlternatesActive, let flick = state.flick, flick.isEngaged || flickBefore?.isEngaged == true {
                    followFlick(&state, from: flickBefore, touchID: touchID)
                    activeTouches[touchID] = state
                    continue
                }
            }

            if case .delete = state.keyKind, keysConfig.deleteSwipeEnabled, state.slideOrigin == nil {
                trackDeleteSwipe(&state, at: point)
                activeTouches[touchID] = state
                continue
            }

            if state.isSystemGlobe {
                if let event, let forward = onGlobeTouchEvent ?? onGlobeHoldEvent {
                    forward(self, event)
                }
            } else if state.slideOrigin != nil {
                guard fingerSlides(touch, &state) else {
                    activeTouches[touchID] = state
                    continue
                }
                if let idx = hitTestKeyIndex(at: point, sliding: true), idx < keyItems.count, idx != state.keyIndex {
                    retargetSlide(&state, touchID: touchID, to: idx)
                }
                continue
            } else if state.isAlternatesActive && !state.alternates.isEmpty {
                let dragX = point.x - state.startPoint.x
                let step = Int(round(dragX / 36.0))
                let clamped = min(max(0, step), state.alternates.count - 1)
                if clamped != state.selectedAltIndex {
                    state.selectedAltIndex = clamped
                    activeTouches[touchID] = state
                    popupView.updateSelectedAlternate(clamped, isDarkMode: isDarkMode)
                    onSelectionTickHaptic?()
                }
            } else if state.isTrackpadActive, var drag = state.trackpadDrag {
                let steps = drag.move(to: point)
                state.trackpadDrag = drag
                activeTouches[touchID] = state
                if steps.columns != 0 { onTrackpadMove?(steps.columns) }
                if steps.lines != 0 { onTrackpadMoveVertical?(steps.lines) }
            } else {
                // Cancel pending long-press / trackpad timers if the finger moves substantially (> 18pt)
                // so fast drags never unexpectedly pop up alternates or steal Space into trackpad mode.
                let dx = point.x - state.startPoint.x
                let dy = point.y - state.startPoint.y
                if dx * dx + dy * dy > 18 * 18, let work = state.longPressWork {
                    work.cancel()
                    state.longPressWork = nil
                }
                activeTouches[touchID] = state
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let ordered = touches.sorted { $0.timestamp < $1.timestamp }
        for touch in ordered {
            let touchID = ObjectIdentifier(touch)
            guard var state = activeTouches.removeValue(forKey: touchID) else {
                if telemetry.isEnabled {
                    telemetry.record("E #\(telemetry.number(for: touch)) ORPHAN (no matching touchesBegan) p=\(TouchTelemetry.fmt(touch.location(in: self)))")
                }
                continue
            }
            state.longPressWork?.cancel()

            if state.keyIndex < keyViews.count {
                keyViews[state.keyIndex].setPressed(false)
            }
            if popupOwnerTouch == touchID {
                popupOwnerTouch = nil
                popupView.hide()
            }

            let point = state.slideOrigin == nil && !state.isSwiping ? location(of: touch, &state) : touch.location(in: self)
            if telemetry.isEnabled {
                let held = touch.timestamp - state.beganTimestamp
                let lat = CACurrentMediaTime() - touch.timestamp
                let outcome: String
                if state.hasCommitted {
                    outcome = "already-committed(rollover)"
                } else if !liftTypesKey(state, at: point), !state.isSwiping, state.slideOrigin == nil,
                          !state.isAlternatesActive, !state.isTrackpadActive {
                    outcome = "REJECT-far"
                } else {
                    outcome = state.isAlternatesActive ? "commit-alt" : (state.isTrackpadActive ? "trackpad-end" : "commit")
                }
                telemetry.record("E #\(telemetry.number(for: touch)) k=\(TouchTelemetry.describe(state.keyKind)) p=\(TouchTelemetry.fmt(point)) held=\(TouchTelemetry.ms(held)) lat=\(TouchTelemetry.ms(lat)) -> \(outcome)")
            }

            guard !state.hasCommitted else { continue }

            if state.slideOrigin != nil {
                finishSlide(state, at: point)
                continue
            }
            if state.isSwiping {
                // Swipe typing: no key commit; hand the path to the decoder. Gestures shorter than AOSP's
                // 100 ms recognition minimum are micro-rolls, so they fall through and commit as a tap.
                fadeSwipeTrail()
                var points = state.swipePoints
                points.append(point)
                var times = state.swipeTimes
                times.append(touch.timestamp)
                let duration = touch.timestamp - state.beganTimestamp
                let width = letterKeyWidth
                if telemetry.isEnabled {
                    telemetry.record("SW #\(telemetry.number(for: touch)) swipe ended pts=\(points.count) dur=\(TouchTelemetry.ms(duration))")
                }
                if duration >= 0.1, width > 0 {
                    if let timed = onTimedSwipeCompleted {
                        timed(points, times.count == points.count ? times : [], letterKeyPositions, width)
                    } else {
                        onSwipeCompleted?(points, letterKeyPositions, width)
                    }
                    continue
                }
            }

            switch state.keyKind {
            case .character(let raw, _):
                if state.isAlternatesActive, state.alternates.indices.contains(state.selectedAltIndex) {
                    characterCommitCount &+= 1
                    onCharacterCommit?(state.alternates[state.selectedAltIndex], true)
                } else if let flick = state.flick, flick.commits {
                    commitFlick(flick.character)
                } else if liftTypesKey(state, at: point) {
                    commitLetter(raw: raw, startPoint: state.startPoint, learns: !state.gridMoved)
                }

            case .shift, .pageToggle, .symbolToggle:
                break // Fired on touch-down (press-and-slide); lift is handled by `finishSlide`.

            case .delete:
                if state.isDeleteSwiping {
                    keysActions?.deleteSwipeEnded(commit: true)
                } else {
                    onDeletePressEnded?()
                }

            case .globe:
                if state.isLanguageGlobe, touch.timestamp - state.beganTimestamp < Self.globeHoldDelay {
                    // A tap: the next language. iOS gets the lift as one outside its view (a cancelled press: no
                    // switch, and its hold timer stops, so the list doesn't open late).
                    if let event, let hold = onGlobeHoldEvent { hold(globeCancelView, event) }
                    onGlobeTap?()
                } else if state.isSystemGlobe, let event, let forward = onGlobeTouchEvent ?? onGlobeHoldEvent {
                    forward(self, event)
                } else {
                    onGlobeTap?()
                }

            case .mic:
                if liftTypesKey(state, at: point) { onMicTap?() }

            case .emoji: // EMOJI
                if touch.timestamp - state.beganTimestamp < Self.emojiWait, emojiMayBeSpace(state.keyIndex) {
                    waitToOpenEmoji(state)
                } else {
                    onEmojiKeyTap?()
                }

            case .space:
                if state.isTrackpadActive {
                    endTrackpadVisuals()
                    onTrackpadEnded?()
                } else if liftTypesKey(state, at: point) {
                    commitSpace(startPoint: state.startPoint)
                }

            case .returnKey:
                if liftTypesKey(state, at: point) { onReturnTap?() }
            }
        }

        #if DEBUG
        // Benchmarks only (`diagnostics.benchStampTouchUp`): touch-up time and handled time, after the commit.
        if KeyboardBenchStamp.isEnabled {
            for touch in ordered { KeyboardBenchStamp.recordTouchUp(touch.timestamp) }
        }
        #endif
        flushPendingRebuildIfNeeded()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let culprit = telemetry.isEnabled ? telemetry.activeRecognizerSummary(from: self) : ""
        // A cancel caused by an ancestor / system recognizer claiming the touch (state began/changed/ended)
        // is distinguishable from a bare UIKit cancel (palm rejection, keyboard dismissal): only the
        // former is salvaged below.
        let stolenByRecognizer = TouchTelemetry.ancestorRecognizers(from: self).contains {
            $0.recognizer.state == .began || $0.recognizer.state == .changed || $0.recognizer.state == .ended
        }
        let ordered = touches.sorted {
            (activeTouches[ObjectIdentifier($0)]?.beganTimestamp ?? $0.timestamp) <
                (activeTouches[ObjectIdentifier($1)]?.beganTimestamp ?? $1.timestamp)
        }
        for touch in ordered {
            let touchID = ObjectIdentifier(touch)
            guard var state = activeTouches.removeValue(forKey: touchID) else {
                if telemetry.isEnabled {
                    telemetry.record("C #\(telemetry.number(for: touch)) ORPHAN culprit=\(culprit)")
                }
                continue
            }
            state.longPressWork?.cancel()

            if state.keyIndex < keyViews.count {
                keyViews[state.keyIndex].setPressed(false)
            }
            if popupOwnerTouch == touchID {
                popupOwnerTouch = nil
                popupView.hide()
            }
            if state.isTrackpadActive {
                endTrackpadVisuals()
                onTrackpadEnded?()
            }
            if state.isSwiping {
                fadeSwipeTrail()
            }
            if state.isDeleteSwiping {
                keysActions?.deleteSwipeEnded(commit: false)
            } else if case .delete = state.keyKind {
                onDeletePressEnded?()
            }

            // SALVAGE: UIKit sends touchesCancelled when an ancestor / system gesture recognizer claims
            // the touch. Previously that silently dropped the keystroke (the key lit up, nothing typed).
            // A short, stationary tap stolen by a recognizer is a real keystroke, so commit it.
            // Swipes (> 18pt travel, e.g. the home gesture) and bare UIKit cancels are still dropped.
            let point = location(of: touch, &state)
            let held = CACurrentMediaTime() - state.registeredAt
            let travel = hypot(point.x - state.startPoint.x, point.y - state.startPoint.y)
            var salvaged = false
            if stolenByRecognizer, !state.hasCommitted, !state.isAlternatesActive, !state.isTrackpadActive,
               held < 0.6, travel <= 18, state.keyIndex < keyItems.count || state.gridMoved {
                switch state.keyKind {
                case .character(let raw, _):
                    if let flick = state.flick, flick.commits {
                        commitFlick(flick.character)
                    } else {
                        commitLetter(raw: raw, startPoint: state.startPoint, learns: !state.gridMoved)
                    }
                    salvaged = true
                case .space:
                    commitSpace(startPoint: state.startPoint)
                    salvaged = true
                default:
                    break
                }
            }
            if telemetry.isEnabled {
                telemetry.record("C #\(telemetry.number(for: touch)) k=\(TouchTelemetry.describe(state.keyKind)) p=\(TouchTelemetry.fmt(point)) held=\(TouchTelemetry.ms(held)) travel=\(String(format: "%.0f", travel)) stolen=\(stolenByRecognizer ? 1 : 0) committed=\(state.hasCommitted ? 1 : 0) salvaged=\(salvaged ? 1 : 0) culprit=\(culprit)")
            }
        }

        flushPendingRebuildIfNeeded()
    }

    // MARK: - Press-and-Slide (123 / #+= / Shift)

    private func retargetSlide(_ state: inout ActiveTouch, touchID: ObjectIdentifier, to idx: Int) {
        if state.keyIndex < keyViews.count {
            keyViews[state.keyIndex].setPressed(false)
        }
        if popupOwnerTouch == touchID {
            popupOwnerTouch = nil
            popupView.hide()
        }
        let item = keyItems[idx]
        state.keyIndex = idx
        state.keyKind = item.kind
        state.didSlide = true
        if idx < keyViews.count {
            keyViews[idx].setPressed(true)
        }
        if case .character(let raw, _) = item.kind, keyPopupsEnabled {
            popupOwnerTouch = touchID
            popupView.showSingle(
                text: displayText(for: raw),
                above: item.visualFrame,
                containerWidth: bounds.width,
                minY: popupMinY,
                fontSize: (metrics.letterFontSize * 1.7).rounded(),
                keyRadius: metrics.keyCornerRadius,
                isDarkMode: isDarkMode
            )
        }
        activeTouches[touchID] = state
        if telemetry.isEnabled, let liveTouch = state.touch {
            telemetry.record("SL #\(telemetry.number(for: liveTouch)) -> \(TouchTelemetry.describe(item.kind))")
        }
        // Sliding from 123 onto #+= flips to the symbols page (the rebuild keeps this touch alive).
        if case .symbolToggle = item.kind, state.slideOrigin != .shift {
            onToggleSymbolPage?()
        }
    }

    private func finishSlide(_ state: ActiveTouch, at point: CGPoint) {
        guard let origin = state.slideOrigin else { return }
        let isShift = origin == .shift

        guard state.didSlide else {
            // Plain tap: the action already fired on touch-down. If another finger typed while this key was
            // held (e.g. 123 held + "5" tapped), lifting returns to where the press started, like native.
            if characterCommitCount != state.commitCountAtDown {
                if isShift {
                    onRestoreShiftState?(state.shiftBeforePress)
                } else {
                    restorePage(state.pageBeforePress)
                }
            }
            return
        }

        let liftedOnKey = state.keyIndex < keyItems.count &&
            keyItems[state.keyIndex].visualFrame.insetBy(dx: -48, dy: -48).contains(point)
        if liftedOnKey {
            switch state.keyKind {
            case .character(let raw, _):
                commitLetter(raw: raw, startPoint: point)
            case .space:
                commitSpace(startPoint: state.startPoint)
            case .returnKey:
                onReturnTap?()
            case .delete:
                onDeletePressBegan?()
                onDeletePressEnded?()
            case .symbolToggle where !isShift:
                return // Released on #+= / 123: stay on the page it switched to.
            case .shift where isShift:
                return // Slid back onto shift: an ordinary shift tap.
            default:
                break // Back on 123/ABC, or globe: nothing typed.
            }
        }

        if isShift {
            onRestoreShiftState?(state.shiftBeforePress)
        } else {
            restorePage(state.pageBeforePress)
        }
    }

    private func restorePage(_ target: KeyboardPage) {
        switch target {
        case .letters:
            if page != .letters { onToggleNumberPage?() }
        case .numbers:
            if page == .symbols { onToggleSymbolPage?() } else if page == .letters { onToggleNumberPage?() }
        case .symbols:
            if page == .letters { onToggleNumberPage?() }
            if page == .numbers { onToggleSymbolPage?() }
        }
    }

    // MARK: - Character Popup / Long-Press Helper

    /// Highest point (grid coordinates) a callout may reach: the top of the extension view, i.e. over
    /// the suggestion bar but never clipped by the extension's bounds.
    var popupMinY: CGFloat {
        -metrics.suggestionBarHeight + 1
    }

    private func configureCharacterTouch(
        _ state: inout ActiveTouch,
        touchID: ObjectIdentifier,
        raw: String,
        isTopRowLetter: Bool,
        visualFrame: CGRect
    ) {
        let displayed = displayText(for: raw)
        if keyPopupsEnabled {
            popupOwnerTouch = touchID
            popupView.showSingle(
                text: displayed,
                above: visualFrame,
                containerWidth: bounds.width,
                minY: popupMinY,
                fontSize: (metrics.letterFontSize * 1.7).rounded(),
                keyRadius: metrics.keyCornerRadius,
                isDarkMode: isDarkMode
            )
        }

        let includeTopNumbers = showTopRowDigitHints && isTopRowLetter && page == .letters && !showNumberRow
        // Key flicks leave the accents as they were. A key that flicks offers its flick character on touch and hold
        // only where touch and hold offered nothing (q, w, r…: VoiceOver and slow fingers can still reach it), or in
        // place of the "Symbols on Letters" symbol, so what the key shows is what it types.
        let flick = flickCharacter(for: raw)
        var alternates = letterLayout.alternates(
            for: raw,
            isUppercased: page == .letters && shiftState.isUppercased,
            includeTopRowNumbers: includeTopNumbers,
            includeLetterSymbols: keysConfig.showSymbolHints && page == .letters && flick == nil
        )
        if let flick, !alternates.contains(flick), alternates.isEmpty || keysConfig.showSymbolHints {
            if alternates.isEmpty { alternates = [flick, displayed] } else { alternates.insert(flick, at: 0) }
        }
        state.alternates = alternates
        state.selectedAltIndex = 0
        state.isAlternatesActive = false

        if !alternates.isEmpty {
            let expectedKind = state.keyKind
            let work = DispatchWorkItem { [weak self] in
                guard let self,
                      var current = self.activeTouches[touchID],
                      !current.hasCommitted,
                      current.keyKind == expectedKind,
                      let liveTouch = current.touch,
                      liveTouch.phase != .ended,
                      liveTouch.phase != .cancelled,
                      current.keyIndex < self.keyItems.count else { return }
                current.isAlternatesActive = true
                current.selectedAltIndex = 0
                self.activeTouches[touchID] = current
                if self.telemetry.isEnabled {
                    self.telemetry.record("LP #\(self.telemetry.number(for: liveTouch)) alternates=\(current.alternates.joined(separator: ","))")
                }
                self.popupOwnerTouch = touchID
                self.onLongPressHaptic?()
                self.popupView.showAlternates(
                    current.alternates,
                    selectedIndex: 0,
                    above: self.keyItems[current.keyIndex].visualFrame,
                    containerWidth: self.bounds.width,
                    minY: self.popupMinY,
                    keyRadius: self.metrics.keyCornerRadius,
                    isDarkMode: self.isDarkMode
                )
            }
            state.longPressWork = work
            // 0.42s dwell prevents heavy taps on vowels/top-row letters from accidentally committing alternates.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42, execute: work)
        }
    }

    // MARK: - Rollover Commit & Trackpad Visuals

    private func commitRolloverTouchesIfNeeded(
        newTouch: UITouch,
        at currentTimestamp: TimeInterval
    ) {
        // Process older active touches in exact chronological order.
        let newID = ObjectIdentifier(newTouch)
        let orderedIDs = activeTouches
            .filter { $0.key != newID }
            .sorted { $0.value.beganTimestamp < $1.value.beganTimestamp }
            .map(\.key)

        for otherID in orderedIDs {
            guard var otherState = activeTouches[otherID],
                  !otherState.hasCommitted,
                  !otherState.isAlternatesActive,
                  !otherState.isTrackpadActive,
                  !otherState.isSwiping else { continue }

            // Skip only cancelled touches (never `.ended`: an `.ended` touch in the same 120Hz frame
            // MUST still commit in order before the newly arriving touch!).
            if let liveTouch = otherState.touch {
                if liveTouch.phase == .cancelled {
                    continue
                }
                if liveTouch.phase != .ended && currentTimestamp - otherState.beganTimestamp > 0.40 {
                    continue
                }
            }

            if telemetry.isEnabled, let older = otherState.touch {
                switch otherState.keyKind {
                case .character, .space:
                    telemetry.record("R #\(telemetry.number(for: older)) k=\(TouchTelemetry.describe(otherState.keyKind)) phase=\(TouchTelemetry.phaseName(older.phase)) by #\(telemetry.number(for: newTouch))")
                default:
                    break
                }
            }

            switch otherState.keyKind {
            case .character(let raw, _):
                // Commit the earlier character immediately so two-thumb rollover preserves exact order!
                otherState.longPressWork?.cancel()
                otherState.hasCommitted = true
                activeTouches[otherID] = otherState
                if otherState.keyIndex < keyViews.count {
                    keyViews[otherState.keyIndex].setPressed(false)
                }
                if popupOwnerTouch == otherID {
                    popupOwnerTouch = nil
                    popupView.hide()
                }
                if let flick = otherState.flick, flick.commits {
                    commitFlick(flick.character) // a held pull rolled over types its character
                } else {
                    commitLetter(raw: raw, startPoint: otherState.startPoint, learns: !otherState.gridMoved)
                }

            case .space:
                // Commit Space before any subsequent key (letter, shift, delete, return, or double-space)
                // so fast two-thumb word transitions never lose a Space.
                otherState.longPressWork?.cancel()
                otherState.hasCommitted = true
                activeTouches[otherID] = otherState
                if otherState.keyIndex < keyViews.count {
                    keyViews[otherState.keyIndex].setPressed(false)
                }
                commitSpace(startPoint: otherState.startPoint)

            case .emoji where emojiMayBeSpace(otherState.keyIndex):
                // Still down as the next key is hit: nobody opens emoji that way (see `waitingEmoji`).
                guard let next = keyAfterMissedSpace(at: newTouch.location(in: self)) else { continue }
                if case .emoji = next { continue }
                otherState.hasCommitted = true
                activeTouches[otherID] = otherState
                if otherState.keyIndex < keyViews.count {
                    keyViews[otherState.keyIndex].setPressed(false)
                }
                if Self.goesOnTyping(next) { commitSpace(startPoint: otherState.startPoint) }

            default:
                break
            }
        }
    }

    // MARK: Split: an emoji tap that was a space

    /// Whether a quick tap on the emoji key at `index` waits a moment before it opens: split, a word in progress, and the
    /// key right beside a space half.
    private func emojiMayBeSpace(_ index: Int) -> Bool {
        guard isSplitActive, fieldTakesWords, page == .letters, !activeWordPrefix.isEmpty, index < keyItems.count,
              case .emoji = keyItems[index].kind else { return false }
        return keyItems.contains { item in
            guard case .space = item.kind else { return false }
            return gapEdge(from: keyItems[index].visualFrame, to: item.visualFrame) != nil
        }
    }

    /// The same for a tap at `point` (the typing replay asks).
    func emojiMayBeSpace(at point: CGPoint) -> Bool {
        hitTestKeyIndex(at: point).map { emojiMayBeSpace($0) } ?? false
    }

    /// Holds a quick emoji tap back for `emojiWait`: a thumb that missed the space bar goes straight on typing.
    private func waitToOpenEmoji(_ state: ActiveTouch) {
        let index = state.keyIndex
        let open = DispatchWorkItem { [weak self] in
            guard let self, self.forgetWaitingEmoji() != nil else { return }
            self.onEmojiKeyTap?()
        }
        waitingEmoji = WaitingEmoji(startPoint: state.startPoint, keyIndex: index, open: open)
        if index < keyViews.count { keyViews[index].setPressed(true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.emojiWait, execute: open)
    }

    /// The next finger came down at `point` while an emoji tap waits. Going on with a letter (or shift or 123 before
    /// one) makes it the space it was meant to be; space, delete or return, a correction, drops it; the emoji key again
    /// opens emoji, and then that touch is used up (true).
    private func settleWaitingEmoji(before point: CGPoint) -> Bool {
        guard let next = keyAfterMissedSpace(at: point), let waiting = forgetWaitingEmoji() else { return false }
        if case .emoji = next {
            onKeyTouchDownHaptic?(true)
            onEmojiKeyTap?()
            return true
        }
        if Self.goesOnTyping(next) { commitSpace(startPoint: waiting.startPoint) }
        return false
    }

    /// Whether `key`, right after an emoji tap mid-word, says that tap was a space.
    private static func goesOnTyping(_ key: NativeKeyKind) -> Bool {
        switch key {
        case .shift, .pageToggle: return true
        default: return key.letter != nil
        }
    }

    /// The key at `point` if the space was typed, so for the first letter of a new word: a tap low on "c" after "great"
    /// would otherwise be read as the space itself, and the letter lost.
    private func keyAfterMissedSpace(at point: CGPoint) -> NativeKeyKind? {
        let word = activeWordPrefix
        isAskingAsAWordStart = true
        activeWordPrefix = ""
        defer {
            activeWordPrefix = word
            isAskingAsAWordStart = false
        }
        return hitTestKeyIndex(at: point).map { keyItems[$0].kind }
    }

    @discardableResult
    private func forgetWaitingEmoji() -> WaitingEmoji? {
        guard let waiting = waitingEmoji else { return nil }
        waitingEmoji = nil
        waiting.open.cancel()
        if waiting.keyIndex < keyViews.count { keyViews[waiting.keyIndex].setPressed(false) }
        return waiting
    }

    private func beginTrackpadVisuals(activeSpaceIndex: Int) {
        isCurrentlyInTrackpadMode = true
        for (idx, cap) in keyViews.enumerated() {
            if idx == activeSpaceIndex {
                cap.setTrackpadDimmed(false, showTrackpadLabel: true)
            } else {
                cap.setTrackpadDimmed(true, showTrackpadLabel: false)
            }
        }
    }

    private func showTrackpadSelectionLabel() {
        for cap in keyViews where cap.isShowingTrackpadLabel {
            cap.setTrackpadLabel("‹  Select  ›")
        }
    }

    private func endTrackpadVisuals() {
        isCurrentlyInTrackpadMode = false
        for cap in keyViews {
            cap.setTrackpadDimmed(false, showTrackpadLabel: false)
        }
        if keysConfig.showsIncognito { refreshKeyAppearance() } // keys: the space bar's "incognito" comes back
    }
}

// MARK: - Accessibility: one container, one element per key

extension NativeKeyboardGridView {
    /// What the key elements read their labels, values and traits from (current page, shift, return key, mic).
    var keyAccessibilityState: KeyAccessibility.State {
        KeyAccessibility.State(page: page, shift: shiftState, returnKey: returnKeyAppearance, mic: micKeyState)
    }

    fileprivate func buildKeyAccessibilityElements() -> [Any] {
        // keys: the editing panel replaces the keys; the one-handed rail sits beside them.
        if editingPanelView != nil, let overlays = keysAccessibilityOverlays {
            keyAccessibilityElementsIfBuilt = overlays
            return overlays
        }
        var seen: [String: Int] = [:]
        let built = keyItems.map { item -> KeyAccessibilityElement in
            let base = KeyAccessibility.identifier(for: item.kind)
            let n = seen[base, default: 0]
            seen[base] = n + 1
            return KeyAccessibilityElement(grid: self, kind: item.kind, hitFrame: item.hitFrame,
                                           visualFrame: item.visualFrame, identifier: n == 0 ? base : "\(base).\(n + 1)")
        }
        let all: [Any] = built + (keysAccessibilityOverlays ?? [])
        keyAccessibilityElementsIfBuilt = all
        return all
    }

    /// Read-only, for tests: the elements exactly as VoiceOver sees them.
    var keyAccessibilityElementsForTesting: [UIAccessibilityElement] {
        (accessibilityElements ?? []).compactMap { $0 as? UIAccessibilityElement }
    }
}

/// A key as VoiceOver and Voice Control see it. Typing follows Apple's guidance for custom keyboards: the
/// `.keyboardKey` trait (so the user's VoiceOver typing style applies) and no `accessibilityActivate` override, so
/// VoiceOver activates a key by tapping its centre and the tap takes the same path as a finger.
@MainActor
final class KeyAccessibilityElement: UIAccessibilityElement {
    let kind: NativeKeyKind
    private let visualCenter: CGPoint
    private weak var grid: NativeKeyboardGridView?

    init(grid: NativeKeyboardGridView, kind: NativeKeyKind, hitFrame: CGRect, visualFrame: CGRect, identifier: String) {
        self.grid = grid
        self.kind = kind
        self.visualCenter = CGPoint(x: visualFrame.midX, y: visualFrame.midY)
        super.init(accessibilityContainer: grid)
        // The hit frame (the key face and its share of each gap) so exploring by touch never falls between keys.
        accessibilityFrameInContainerSpace = hitFrame.intersection(grid.bounds).isNull ? hitFrame : hitFrame.intersection(grid.bounds)
        accessibilityIdentifier = identifier
    }

    private var state: KeyAccessibility.State { grid?.keyAccessibilityState ?? KeyAccessibility.State() }

    override var accessibilityLabel: String? {
        get { KeyAccessibility.label(for: kind, in: state) }
        set {}
    }

    override var accessibilityValue: String? {
        get { KeyAccessibility.value(for: kind, in: state) }
        set {}
    }

    override var accessibilityTraits: UIAccessibilityTraits {
        get { KeyAccessibility.traits(for: kind, in: state) }
        set {}
    }

    /// The centre of the drawn key (edge keys' hit frames reach the view edge).
    override var accessibilityActivationPoint: CGPoint {
        get {
            guard let grid else { return .zero }
            return UIAccessibility.convertToScreenCoordinates(CGRect(origin: visualCenter, size: .zero), in: grid).origin
        }
        set {}
    }
}

// MARK: - keys: delete-swipe, one-handed mode, editing panel (state and logic in KeysFeatures.swift)

private extension KeyLayoutItem {
    func offsetBy(dx: CGFloat) -> KeyLayoutItem {
        KeyLayoutItem(kind: kind, visualFrame: visualFrame.offsetBy(dx: dx, dy: 0),
                      hitFrame: hitFrame.offsetBy(dx: dx, dy: 0), isGhost: isGhost)
    }
}

extension NativeKeyboardGridView {
    /// One-handed mode as drawn now: never on the wide (unfolded) keyboard, which can be split for the thumbs instead.
    var oneHandedSideInUse: OneHandedSide {
        bounds.width >= KeyboardLayoutMetrics.wideThreshold ? .off : keysConfig.oneHandedSide
    }

    /// Where the keys go: the whole width, or the narrower part beside the one-handed rail.
    fileprivate var oneHandedKeyArea: CGRect {
        let full = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        let side = oneHandedSideInUse
        guard side != .off, bounds.width > 200 else { return full }
        let rail = KeyboardLayoutMetrics.oneHandedRailWidth(forKeyboardWidth: bounds.width)
        return CGRect(x: side == .right ? rail : 0, y: 0, width: bounds.width - rail, height: bounds.height)
    }

    fileprivate func layoutOneHandedRail(keyArea: CGRect) {
        let side = oneHandedSideInUse
        guard side != .off, keyArea.width < bounds.width - 0.5 else {
            oneHandedRail?.removeFromSuperview()
            oneHandedRail = nil
            return
        }
        let rail = oneHandedRail ?? OneHandedRailView()
        if oneHandedRail == nil {
            rail.onSwap = { [weak self] in self?.keysActions?.oneHandedSwapSide() }
            rail.onFullWidth = { [weak self] in self?.keysActions?.oneHandedFullWidth() }
            insertSubview(rail, belowSubview: popupView)
            oneHandedRail = rail
        }
        let x = side == .right ? 0 : keyArea.maxX
        let top = firstRowTop(in: bounds)
        rail.frame = CGRect(x: x, y: 0, width: bounds.width - keyArea.width, height: bounds.height)
        rail.configure(keysOn: side, contentTop: top, contentHeight: metrics.keyStackHeight, dark: isDarkMode)
    }

    /// Sliding left from the delete key: half a key starts it (if hold-to-repeat hasn't), then one word per key width.
    private func trackDeleteSwipe(_ state: inout ActiveTouch, at point: CGPoint) {
        guard state.deleteSwipeWords >= 0 else { return } // refused once: hold-to-repeat owns this press
        let pitch = max(1, metrics.keyPitch)
        let travel = state.startPoint.x - point.x
        let words = DeleteWordSwipe.wordCount(travel: travel, pitch: pitch)
        if !state.isDeleteSwiping {
            guard travel >= DeleteWordSwipe.activationFraction * pitch else { return }
            guard keysActions?.deleteSwipeShouldBegin() == true else {
                state.deleteSwipeWords = -1
                return
            }
            state.isDeleteSwiping = true
            if telemetry.isEnabled, let touch = state.touch {
                telemetry.record("DS #\(telemetry.number(for: touch)) delete-swipe began")
            }
        }
        guard words != state.deleteSwipeWords else { return }
        state.deleteSwipeWords = words
        keysActions?.deleteSwipeMoved(words: words)
    }

    /// Shows, updates or removes the editing panel over the keys.
    fileprivate func updateEditingPanel() {
        guard let panelState = keysConfig.editingPanel else {
            if editingPanelView != nil {
                editingPanelView?.stopRepeating()
                editingPanelView?.removeFromSuperview()
                editingPanelView = nil
                keyAccessibilityElementsIfBuilt = nil
                keyViews.forEach { $0.isHidden = false }
                keyShadowLayer?.isHidden = false
                oneHandedRail?.isHidden = false
                if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .screenChanged, argument: nil) }
            }
            return
        }
        let panel = editingPanelView ?? KeyboardEditingPanelView()
        if editingPanelView == nil {
            cancelAllTouches()
            panel.onAction = { [weak self] action in self?.keysActions?.performEditingAction(action) }
            panel.layer.zPosition = Self.aboveTheTrail
            addSubview(panel)
            editingPanelView = panel
            keyAccessibilityElementsIfBuilt = nil
            keyViews.forEach { $0.isHidden = true }
            keyShadowLayer?.isHidden = true
            oneHandedRail?.isHidden = true
            if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .screenChanged, argument: panel) }
        }
        bringSubviewToFront(panel)
        panel.frame = bounds
        panel.apply(panelState, metrics: metrics, top: firstRowTop(in: bounds), dark: isDarkMode)
    }

    /// The editing panel and one-handed rail, for accessibility (the panel replaces the keys while it shows).
    fileprivate var keysAccessibilityOverlays: [Any]? {
        if let editingPanelView { return [editingPanelView] }
        return oneHandedRail.map { [$0] }
    }

    /// The panel follows a resize (fold / rotation) and the appearance.
    func layoutKeysOverlays() {
        guard let panel = editingPanelView, let state = keysConfig.editingPanel else { return }
        panel.frame = bounds
        panel.apply(state, metrics: metrics, top: firstRowTop(in: bounds), dark: isDarkMode)
    }
}
