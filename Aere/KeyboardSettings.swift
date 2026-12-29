import Foundation
import Observation
import UIKit

/// Which iPhone the app runs on, as far as the keyboard layout cares.
enum DeviceModel {
    /// Model identifiers of iPhone Duo (cover screen closed, split keyboard unfolded).
    static let foldableIdentifiers: Set<String> = ["iPhone19,4"]

    /// "iPhone19,4"; on the simulator, the simulated model's.
    static let identifier: String = {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()

    /// iPhone Duo: by model, or, for a model this list doesn't know yet, by a screen no other iPhone has (the
    /// 466pt cover screen, or the 951pt inner screen).
    static var isFoldable: Bool {
        if foldableIdentifiers.contains(identifier) { return true }
        guard UIDevice.current.userInterfaceIdiom == .phone else { return false }
        return screenSizes.contains { min($0.width, $0.height) >= KeyboardLayoutMetrics.foldClosedMinWidth }
    }

    /// iPhone Duo with the inner screen in use.
    static var isUnfolded: Bool {
        isFoldable && screenSizes.contains { $0.width >= KeyboardLayoutMetrics.wideThreshold }
    }

    private static var screenSizes: [CGSize] {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen.bounds.size }
    }

    /// Width of the keyboard (extension view) on the closed iPhone Duo's cover screen: 466pt screen, 452pt view.
    static let closedDuoKeyboardWidth: CGFloat = 452
    /// Width of the keyboard on the unfolded iPhone Duo: 951pt screen, 800pt view.
    static let unfoldedKeyboardWidth: CGFloat = 800

    /// The portrait keyboard width the bottom row is sized for: the Duo's cover keyboard, else the screen width.
    static func closedKeyboardWidth(fallback: CGFloat) -> CGFloat {
        if isFoldable { return closedDuoKeyboardWidth }
        let portrait = screenSizes.map { min($0.width, $0.height) }.min() ?? fallback
        return min(portrait, KeyboardLayoutMetrics.foldClosedMinWidth - 1)
    }
}

/// Every user-facing keyboard setting, observable by SwiftUI and written straight through to the shared
/// container (`AppGroupConfig`). The keyboard re-reads them each time it appears.
@Observable
final class KeyboardSettings {
    // Typing
    var autoCapitalizationEnabled: Bool { didSet { AppGroupConfig.autoCapitalizationEnabled = autoCapitalizationEnabled } }
    var autocorrectEnabled: Bool { didSet { AppGroupConfig.autocorrectEnabled = autocorrectEnabled } }
    var doubleSpacePeriodEnabled: Bool { didSet { AppGroupConfig.doubleSpacePeriodEnabled = doubleSpacePeriodEnabled } }
    var keyPopupsEnabled: Bool { didSet { AppGroupConfig.keyPopupsEnabled = keyPopupsEnabled } }
    private(set) var learnedWordCount: Int

    // Layout
    var showNumberRow: Bool { didSet { AppGroupConfig.showNumberRow = showNumberRow } }
    var showTopRowDigitHints: Bool { didSet { AppGroupConfig.showTopRowDigitHints = showTopRowDigitHints } }
    /// Mirrors "the bottom row has an emoji key" once the row is customised (the toggle then edits the row).
    var showEmojiKey: Bool {
        didSet {
            AppGroupConfig.showEmojiKey = showEmojiKey
            guard var layout = bottomRowLayout, layout.contains(.emoji) != showEmojiKey else { return }
            let changed = showEmojiKey ? layout.add(.emoji) : layout.remove(.emoji)
            if changed { bottomRowLayout = layout } else { showEmojiKey = layout.contains(.emoji) }
        }
    }
    var showPasswordsChip: Bool { didSet { AppGroupConfig.showPasswordsChip = showPasswordsChip } }
    /// Unfolded iPhone Duo: split keys while the inner display is in landscape / in portrait (the keyboard switches
    /// by itself when the display turns; its ••• menu changes the one for the orientation it's in).
    var splitKeyboardLandscape: Bool { didSet { AppGroupConfig.splitKeyboardLandscape = splitKeyboardLandscape } }
    var splitKeyboardPortrait: Bool { didSet { AppGroupConfig.splitKeyboardPortrait = splitKeyboardPortrait } }
    /// The user's bottom row and key height (Layout › Bottom Row); nil = the keyboard's built-in row. Saving
    /// tells a keyboard that's on screen (the Try It field) to redraw.
    var bottomRowLayout: BottomRowLayout? {
        didSet {
            guard oldValue != bottomRowLayout else { return }
            AppGroupConfig.bottomRowLayout = bottomRowLayout
            BottomRowLayoutNotification.post()
            if let layout = bottomRowLayout, layout.contains(.emoji) != showEmojiKey { showEmojiKey = layout.contains(.emoji) }
        }
    }
    /// Whether this iPhone needs the keyboard's own globe key, as the keyboard last reported (it does on
    /// iPhones with a Home button and on iPhone Duo; iOS draws its own below the keyboard on Face ID iPhones).
    /// Before the keyboard has appeared with Full Access the app can't know: it assumes a globe on iPhone Duo
    /// and none elsewhere (Face ID iPhones).
    var keyboardNeedsGlobe: Bool { AppGroupConfig.lastNeedsInputModeSwitchKey ?? DeviceModel.isFoldable }

    /// The row the editor shows: the saved one, else what the keyboard draws today.
    var effectiveBottomRow: BottomRowLayout {
        (bottomRowLayout ?? .seeded(showEmojiKey: showEmojiKey, needsGlobe: keyboardNeedsGlobe))
            .validated(needsGlobe: keyboardNeedsGlobe)
    }

    // Dictation
    var showSystemDictationKey: Bool { didSet { AppGroupConfig.showSystemDictationKey = showSystemDictationKey } }
    /// What the person picked for the final text, nil until they pick (they then get the default). Only the Final
    /// Text picker sets it, so "never chosen" and "chose Apple" stay distinct (`KeyboardParakeetSettings.choice`).
    var speechEngineChoice: KeyboardSpeechEngine? { didSet { KeyboardParakeetSettings().choice = speechEngineChoice } }
    /// What the Final Text picker shows: Apple where this iPhone can't run Parakeet, else the pick, else Parakeet.
    var speechEngine: KeyboardSpeechEngine { KeyboardParakeetSettings.pickerEngine(choice: speechEngineChoice) }

    // Dictation cleanup
    var dictationCleanupEnabled: Bool { didSet { AppGroupConfig.dictationCleanupEnabled = dictationCleanupEnabled } }
    var dictationCleanupStyle: DictationCleanupStyle { didSet { AppGroupConfig.dictationCleanupStyle = dictationCleanupStyle } }
    var dictationCleanupCustomPrompt: String { didSet { AppGroupConfig.dictationCleanupCustomPrompt = dictationCleanupCustomPrompt } }

    // Sounds & Haptics
    var hapticStrength: Double { didSet { AppGroupConfig.hapticStrength = hapticStrength } }
    var keyClickSound: Bool { didSet { AppGroupConfig.keyClickSound = keyClickSound } }

    // Appearance
    /// The keyboard's look (`KeyColorTheme`).
    var keyboardLook: KeyColorTheme { didSet { AppGroupConfig.keyColorTheme = keyboardLook } }
    /// The swipe trail the person picked, nil until they pick: the default depends on the look.
    var swipeTrailChoice: SwipeTrailStyle? { didSet { AppGroupConfig.chosenSwipeTrailStyle = swipeTrailChoice } }
    var swipeTrailStyle: SwipeTrailStyle {
        get { swipeTrailChoice ?? keyboardLook.defaultSwipeTrail }
        set { swipeTrailChoice = newValue }
    }
    /// The dictation effect the person picked, nil until they pick: the default depends on the look.
    var dictationEffectChoice: DictationVisualStyle? { didSet { AppGroupConfig.chosenDictationVisualStyle = dictationEffectChoice } }
    /// What the Dictation Effect picker shows and the keyboard uses; setting it is a pick.
    var dictationVisualStyle: DictationVisualStyle {
        get { dictationEffectChoice ?? keyboardLook.defaultDictationEffect }
        set { dictationEffectChoice = newValue }
    }

    // Developer
    var touchTelemetryEnabled: Bool { didSet { AppGroupConfig.touchTelemetryEnabled = touchTelemetryEnabled } }
    var relaxSystemTouchGates: Bool { didSet { AppGroupConfig.relaxSystemTouchGates = relaxSystemTouchGates } }
    var developerMenuUnlocked: Bool { didSet { AppGroupConfig.developerMenuUnlocked = developerMenuUnlocked } }

    init() {
        autoCapitalizationEnabled = AppGroupConfig.autoCapitalizationEnabled
        autocorrectEnabled = AppGroupConfig.autocorrectEnabled
        doubleSpacePeriodEnabled = AppGroupConfig.doubleSpacePeriodEnabled
        keyPopupsEnabled = AppGroupConfig.keyPopupsEnabled
        learnedWordCount = AppGroupConfig.learnedWordCount
        showNumberRow = AppGroupConfig.showNumberRow
        showTopRowDigitHints = AppGroupConfig.showTopRowDigitHints
        showEmojiKey = AppGroupConfig.showEmojiKey
        showPasswordsChip = AppGroupConfig.showPasswordsChip
        bottomRowLayout = AppGroupConfig.bottomRowLayout
        splitKeyboardLandscape = AppGroupConfig.splitKeyboardLandscape
        splitKeyboardPortrait = AppGroupConfig.splitKeyboardPortrait
        showSystemDictationKey = AppGroupConfig.showSystemDictationKey
        speechEngineChoice = KeyboardParakeetSettings().choice
        dictationCleanupEnabled = AppGroupConfig.dictationCleanupEnabled
        dictationCleanupStyle = AppGroupConfig.dictationCleanupStyle
        dictationCleanupCustomPrompt = AppGroupConfig.dictationCleanupCustomPrompt
        hapticStrength = AppGroupConfig.hapticStrength
        keyClickSound = AppGroupConfig.keyClickSound
        keyboardLook = AppGroupConfig.keyColorTheme
        swipeTrailChoice = AppGroupConfig.chosenSwipeTrailStyle
        dictationEffectChoice = AppGroupConfig.chosenDictationVisualStyle
        touchTelemetryEnabled = AppGroupConfig.touchTelemetryEnabled
        relaxSystemTouchGates = AppGroupConfig.relaxSystemTouchGates
        developerMenuUnlocked = AppGroupConfig.developerMenuUnlocked
    }

    /// Picks up changes the keyboard made while the app was in the background (its ••• menu toggles the
    /// number row and split keyboard; it learns words). Only assigns values that changed.
    func reload() {
        func sync<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<KeyboardSettings, T>, _ value: T) {
            if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
        }
        sync(\.autoCapitalizationEnabled, AppGroupConfig.autoCapitalizationEnabled)
        sync(\.autocorrectEnabled, AppGroupConfig.autocorrectEnabled)
        sync(\.doubleSpacePeriodEnabled, AppGroupConfig.doubleSpacePeriodEnabled)
        sync(\.keyPopupsEnabled, AppGroupConfig.keyPopupsEnabled)
        refreshLearnedWordCount()
        sync(\.showNumberRow, AppGroupConfig.showNumberRow)
        sync(\.showTopRowDigitHints, AppGroupConfig.showTopRowDigitHints)
        sync(\.showEmojiKey, AppGroupConfig.showEmojiKey)
        sync(\.showPasswordsChip, AppGroupConfig.showPasswordsChip)
        sync(\.bottomRowLayout, AppGroupConfig.bottomRowLayout)
        sync(\.splitKeyboardLandscape, AppGroupConfig.splitKeyboardLandscape)
        sync(\.splitKeyboardPortrait, AppGroupConfig.splitKeyboardPortrait)
        sync(\.showSystemDictationKey, AppGroupConfig.showSystemDictationKey)
        sync(\.speechEngineChoice, KeyboardParakeetSettings().choice)
        sync(\.dictationCleanupEnabled, AppGroupConfig.dictationCleanupEnabled)
        sync(\.dictationCleanupStyle, AppGroupConfig.dictationCleanupStyle)
        sync(\.dictationCleanupCustomPrompt, AppGroupConfig.dictationCleanupCustomPrompt)
        sync(\.hapticStrength, AppGroupConfig.hapticStrength)
        sync(\.keyClickSound, AppGroupConfig.keyClickSound)
        sync(\.keyboardLook, AppGroupConfig.keyColorTheme)
        sync(\.swipeTrailChoice, AppGroupConfig.chosenSwipeTrailStyle)
        sync(\.dictationEffectChoice, AppGroupConfig.chosenDictationVisualStyle)
        sync(\.touchTelemetryEnabled, AppGroupConfig.touchTelemetryEnabled)
        sync(\.relaxSystemTouchGates, AppGroupConfig.relaxSystemTouchGates)
        sync(\.developerMenuUnlocked, AppGroupConfig.developerMenuUnlocked)
    }

    func refreshLearnedWordCount() {
        let count = AppGroupConfig.learnedWordCount
        if learnedWordCount != count { learnedWordCount = count }
    }

    func resetLearnedWords() {
        AppGroupConfig.clearLearnedWords()
        learnedWordCount = 0
    }
}
