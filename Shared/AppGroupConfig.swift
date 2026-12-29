import Foundation

/// Orientation of the unfolded iPhone Duo's inner display, as far as the wide keyboard is concerned (see
/// `WideKeyboardOrientation.classify` in KeyboardLayoutData.swift for how the keyboard tells).
public enum WideKeyboardOrientation: String, CaseIterable, Equatable {
    case landscape
    case portrait
}

/// Split keys or one full keyboard on the unfolded (wide) keyboard, chosen per orientation.
public struct SplitKeyboardPreferences: Equatable {
    public var landscape: Bool
    public var portrait: Bool

    public init(landscape: Bool, portrait: Bool) {
        self.landscape = landscape
        self.portrait = portrait
    }

    public func isSplit(for orientation: WideKeyboardOrientation) -> Bool {
        orientation == .landscape ? landscape : portrait
    }

    public mutating func setSplit(_ enabled: Bool, for orientation: WideKeyboardOrientation) {
        if orientation == .landscape { landscape = enabled } else { portrait = enabled }
    }
}

public enum HapticIntensity: String, CaseIterable, Identifiable {
    case off = "off"
    case light = "light"
    case medium = "medium"
    case strong = "strong"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: return "Off"
        case .light: return "Light"
        case .medium: return "Medium"
        case .strong: return "Strong"
        }
    }
}

public enum DictationEngineChoice: String, CaseIterable, Identifiable {
    case automatic
    case classic

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Apple Speech (newest)"
        case .classic: return "Classic"
        }
    }
}

public enum AppGroupConfig {
    /// The App Group in our own builds: App Store, TestFlight, Xcode, the simulator.
    static let usualSuiteName = "group.com.sanskarthapa.aere"

    /// The App Group the app and the keyboard share. A sideloading tool renames it when it signs Aere again
    /// (AltStore: "<group>.<team id>"), and iOS then opens only the new name, which is in the profile the tool puts in
    /// each bundle. The App Store copy has no profile, so a keyboard launch there costs one failed file open.
    public static let suiteName: String = appGroup(
        inProfile: FileManager.default.contents(atPath: Bundle.main.bundlePath + "/embedded.mobileprovision")
    )

    static func appGroup(inProfile profile: Data?) -> String {
        guard let profile else { return usualSuiteName }
        return appGroup(among: appGroups(inProfile: profile))
    }

    /// Which of a profile's groups is ours. One group under another name is taken as ours, renamed: without it the
    /// keyboard would get no settings at all. Of several strange ones none is taken, so nothing is shared: other apps
    /// signed with the same certificate may use them, and dictations are kept there.
    static func appGroup(among groups: [String]) -> String {
        if groups.contains(usualSuiteName) { return usualSuiteName }
        // min: the app and the keyboard have a profile each and must agree, whatever order the groups are in.
        if let renamed = groups.filter({ $0.hasPrefix(usualSuiteName + ".") }).min() { return renamed }
        return groups.count == 1 ? groups[0] : usualSuiteName
    }

    /// The App Groups a provisioning profile allows. The file is a signed envelope with a plain XML plist inside.
    static func appGroups(inProfile profile: Data) -> [String] {
        guard let start = profile.range(of: Data("<?xml".utf8))?.lowerBound,
              let end = profile.range(of: Data("</plist>".utf8), in: start..<profile.endIndex)?.upperBound,
              let plist = try? PropertyListSerialization.propertyList(from: Data(profile[start..<end]), format: nil),
              let entitlements = (plist as? [String: Any])?["Entitlements"] as? [String: Any]
        else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    /// One instance for the process: settings are read several times per keystroke and per touch, and
    /// `UserDefaults(suiteName:)` costs more than the read itself. Instances of a suite share the same
    /// (cross-process synced) store, so caching it changes nothing about what is read.
    public static let defaults: UserDefaults = UserDefaults(suiteName: suiteName) ?? .standard

    private enum Keys {
        static let logs = "dictation.logs"

        // Keyboard heartbeat (written by the keyboard each time it appears; lands only with Full Access)
        static let keyboardLastAppearedAt = "keyboard.lastAppearedAt"
        static let keyboardLastAppearedFullAccess = "keyboard.lastAppearedFullAccess"
        static let developerMenuUnlocked = "diagnostics.developerMenuUnlocked"

        // Keyboard appearance & typing preferences
        static let showNumberRow = "keyboard.showNumberRow"
        static let showGlobeKey = "keyboard.showGlobeKey"
        static let showEmojiKey = "keyboard.showEmojiKey"
        static let bottomRowLayout = "keyboard.bottomRowLayout"
        static let lastNeedsInputModeSwitchKey = "keyboard.lastNeedsInputModeSwitchKey"
        static let showPasswordsChip = "keyboard.showPasswordsChip"
        static let dictationEngine = "dictation.engine"
        static let interruptedDictationText = "dictation.interruptedText"
        static let interruptedDictationAt = "dictation.interruptedAt"
        static let showSystemDictationKey = "keyboard.showSystemDictationKey"
        /// Before per-orientation split: one setting for the unfolded keyboard. Only read now, to seed the two below.
        static let splitKeyboardEnabled = "keyboard.splitKeyboardEnabled"
        static let splitKeyboardLandscape = "keyboard.splitKeyboardLandscape"
        static let splitKeyboardPortrait = "keyboard.splitKeyboardPortrait"
        static let showTopRowDigitHints = "keyboard.showTopRowDigitHints"
        static let hapticIntensity = "keyboard.hapticIntensity"
        static let hapticStrength = "keyboard.hapticStrength"
        static let keyClickSound = "keyboard.keyClickSound"
        static let autocorrectEnabled = "keyboard.autocorrectEnabled"
        static let autoCapitalizationEnabled = "keyboard.autoCapitalizationEnabled"
        static let doubleSpacePeriodEnabled = "keyboard.doubleSpacePeriodEnabled"
        static let keyPopupsEnabled = "keyboard.keyPopupsEnabled"
        static let learnedWords = "keyboard.learnedWords"
        static let touchTelemetryEnabled = "diagnostics.touchTelemetryEnabled"
        static let relaxSystemTouchGates = "diagnostics.relaxSystemTouchGates"
        static let touchTrace = "diagnostics.touchTrace"
        static let hostTouchTrace = "diagnostics.hostTouchTrace"
        static let neuralPredictor = "diagnostics.neuralPredictor"
    }

    // MARK: - Keyboard heartbeat (setup detection)

    /// The last time the keyboard reported in from `viewWillAppear`, and whether it had Full Access then.
    /// Without Full Access the keyboard can't write to the shared container, so this only lands with it;
    /// the app also learns about limited appearances through a Darwin notification (`KeyboardDarwinEvent`).
    public static var keyboardHeartbeat: KeyboardHeartbeat? {
        let time = defaults.double(forKey: Keys.keyboardLastAppearedAt)
        guard time > 0 else { return nil }
        return KeyboardHeartbeat(
            date: Date(timeIntervalSince1970: time),
            hasFullAccess: defaults.bool(forKey: Keys.keyboardLastAppearedFullAccess)
        )
    }

    public static func recordKeyboardHeartbeat(hasFullAccess: Bool, at date: Date = Date()) {
        defaults.set(date.timeIntervalSince1970, forKey: Keys.keyboardLastAppearedAt)
        defaults.set(hasFullAccess, forKey: Keys.keyboardLastAppearedFullAccess)
    }

    public static func clearKeyboardHeartbeat() {
        defaults.removeObject(forKey: Keys.keyboardLastAppearedAt)
        defaults.removeObject(forKey: Keys.keyboardLastAppearedFullAccess)
    }

    /// Whether this build has the Developer menu and the touch trace at all. Debug builds only: App Store
    /// guideline 2.5.19 (Oct 2026) bans hidden or undocumented features, and the trace records keystrokes.
    /// In Release, `developerMenuUnlocked` and `touchTelemetryEnabled` always read false, so neither the app
    /// nor the keyboard can show the menu or record a trace, whatever an older build left in the App Group.
    #if DEBUG
    public static let developerToolsCompiledIn = true
    #else
    public static let developerToolsCompiledIn = false
    #endif

    /// Release builds: forget the Developer menu and delete any touch trace an older build saved.
    public static func removeDeveloperToolsDataIfCompiledOut() {
        guard !developerToolsCompiledIn else { return }
        defaults.removeObject(forKey: Keys.developerMenuUnlocked)
        defaults.removeObject(forKey: Keys.touchTelemetryEnabled)
        clearTouchTrace()
    }

    /// Shows the Developer menu (touch trace, diagnostic log) in the app. Toggled by long-pressing the
    /// Version row in About. Debug builds only (`developerToolsCompiledIn`).
    public static var developerMenuUnlocked: Bool {
        get { developerToolsCompiledIn && defaults.bool(forKey: Keys.developerMenuUnlocked) }
        set { defaults.set(newValue, forKey: Keys.developerMenuUnlocked) }
    }

    /// The log as written so far (lines still being written by `appendLog` are waited for).
    public static var logs: [String] {
        logQueue.sync {}
        return defaults.stringArray(forKey: Keys.logs) ?? []
    }

    /// Writes the log lines in order, off the caller's thread: rewriting the 50-line App Group array (and, in Debug,
    /// NSLog) took about 0.4 ms a line on the main thread (simulator), and a mic press logs several.
    private static let logQueue = DispatchQueue(label: "com.sanskarthapa.aere.app-group-log", qos: .utility)

    /// One formatter for every line (DateFormatter is thread-safe for formatting).
    private static let logTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    /// Adds a line to the App Group log, stamped now. The write itself happens on `logQueue`, in call order.
    public static func appendLog(_ source: String, _ message: String) {
        let line = "[\(logTimeFormatter.string(from: Date()))] [\(source)] \(message)"
        logQueue.async {
            #if DEBUG
            // The App Group log keeps 50 lines; Debug builds also send each line to the unified log (simulator runs).
            NSLog("AereLog %@", line)
            #endif
            var current = defaults.stringArray(forKey: Keys.logs) ?? []
            current.append(line)
            if current.count > 50 {
                current.removeFirst(current.count - 50)
            }
            defaults.set(current, forKey: Keys.logs)
        }
    }

    #if DEBUG
    /// The keyboard's lifecycle trace (Debug builds), the last 300 lines under `diagnostics.lifecycleTrace`: read off
    /// a device with `xcrun devicectl device copy from --domain-type appGroupDataContainer` (the unified log needs root).
    public static func appendLifecycleTrace(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        var current = defaults.stringArray(forKey: "diagnostics.lifecycleTrace") ?? []
        current.append("[\(formatter.string(from: Date()))] \(message)")
        if current.count > 300 { current.removeFirst(current.count - 300) }
        defaults.set(current, forKey: "diagnostics.lifecycleTrace")
    }
    #endif

    public static func clearLogs() {
        logQueue.sync { defaults.removeObject(forKey: Keys.logs) }
    }

    /// Removes settings from features that no longer exist (cloud transcription API key / endpoint / model,
    /// the old dictation mode picker and bridge state), so no stale credential lingers in the shared container.
    public static func removeLegacySettings() {
        let legacyKeys = [
            "dictation.whisperAPIKey", "dictation.whisperEndpoint", "dictation.whisperModel",
            "dictation.mode", "dictation.bridgeActive", "dictation.latestError", "dictation.latestPartial",
            "dictation.latestRMS", "dictation.latestTranscript",
            // The app had several looks before Scribble became its only one.
            "app.visualStyle",
        ]
        for key in legacyKeys {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: - Touch Telemetry (on-device keystroke trace)

    /// When on, the keyboard records a per-touch trace (window-level arrival, grid delivery latency,
    /// hit result, commit / cancel / reject, insertText calls, handler durations) into `touchTrace`.
    /// Neural next-word predictions in the suggestion bar (`NeuralPredictor`), an A/B switch. Unset means on.
    public static var neuralPredictorEnabled: Bool {
        get { defaults.object(forKey: Keys.neuralPredictor) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.neuralPredictor) }
    }

    /// Debug builds only (`developerToolsCompiledIn`): Release never records a touch trace.
    public static var touchTelemetryEnabled: Bool {
        get { developerToolsCompiledIn && defaults.bool(forKey: Keys.touchTelemetryEnabled) }
        set { defaults.set(newValue, forKey: Keys.touchTelemetryEnabled) }
    }

    /// A/B switch: when on (default), the keyboard turns off `delaysTouchesBegan` / `delaysTouchesEnded`
    /// on the system gesture recognizers installed on its ancestor views and window.
    public static var relaxSystemTouchGates: Bool {
        get { defaults.object(forKey: Keys.relaxSystemTouchGates) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.relaxSystemTouchGates) }
    }

    public static let touchTraceLineLimit = 1500

    public static var touchTrace: [String] {
        defaults.stringArray(forKey: Keys.touchTrace) ?? []
    }

    public static func appendTouchTrace(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        var current = defaults.stringArray(forKey: Keys.touchTrace) ?? []
        current.append(contentsOf: lines)
        if current.count > touchTraceLineLimit {
            current.removeFirst(current.count - touchTraceLineLimit)
        }
        defaults.set(current, forKey: Keys.touchTrace)
    }

    public static func clearTouchTrace() {
        defaults.removeObject(forKey: Keys.touchTrace)
        defaults.removeObject(forKey: Keys.hostTouchTrace)
    }

    /// Host-side trace written by the containing app while its own Live Test Field hosts the keyboard.
    public static var hostTouchTrace: [String] {
        defaults.stringArray(forKey: Keys.hostTouchTrace) ?? []
    }

    public static func appendHostTouchTrace(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        var current = defaults.stringArray(forKey: Keys.hostTouchTrace) ?? []
        current.append(contentsOf: lines)
        if current.count > touchTraceLineLimit {
            current.removeFirst(current.count - touchTraceLineLimit)
        }
        defaults.set(current, forKey: Keys.hostTouchTrace)
    }

    // MARK: - Keyboard Preferences

    public static var showNumberRow: Bool {
        get { defaults.bool(forKey: Keys.showNumberRow) }
        set { defaults.set(newValue, forKey: Keys.showNumberRow) }
    }

    public static var showGlobeKey: Bool {
        get { defaults.object(forKey: Keys.showGlobeKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.showGlobeKey) }
    }

    /// Emoji key in the bottom row (opens the built-in emoji keyboard). On by default.
    /// Which on-device recognizer dictation uses. `.automatic` = Apple's SpeechAnalyzer model when it is
    /// installed (iOS 26+), else the classic `SFSpeechRecognizer` on-device model.
    public static var dictationEngine: DictationEngineChoice {
        get { (defaults.string(forKey: Keys.dictationEngine)).flatMap(DictationEngineChoice.init(rawValue:)) ?? .automatic }
        set { defaults.set(newValue.rawValue, forKey: Keys.dictationEngine) }
    }

    /// A dictation cut short because the keyboard went away mid-recording (app switch, field closed), offered
    /// back as "Paste Dictation" the next time the keyboard appears. Expires after `interruptedDictationLifetime`.
    public static let interruptedDictationLifetime: TimeInterval = 10 * 60

    public static var interruptedDictation: String? {
        get {
            guard let text = defaults.string(forKey: Keys.interruptedDictationText), !text.isEmpty else { return nil }
            let at = defaults.double(forKey: Keys.interruptedDictationAt)
            guard Date().timeIntervalSince1970 - at < interruptedDictationLifetime else { return nil }
            return text
        }
        set {
            if let newValue, !newValue.isEmpty {
                defaults.set(newValue, forKey: Keys.interruptedDictationText)
                defaults.set(Date().timeIntervalSince1970, forKey: Keys.interruptedDictationAt)
            } else {
                defaults.removeObject(forKey: Keys.interruptedDictationText)
                defaults.removeObject(forKey: Keys.interruptedDictationAt)
            }
        }
    }

    /// "🔑 Passwords" chip in username / email / password / code fields: switches to the next keyboard
    /// (Apple's), which is the only one iOS lets show AutoFill.
    public static var showPasswordsChip: Bool {
        get { defaults.object(forKey: Keys.showPasswordsChip) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.showPasswordsChip) }
    }

    public static var showEmojiKey: Bool {
        get { defaults.object(forKey: Keys.showEmojiKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.showEmojiKey) }
    }

    /// The user's bottom row and key height (`BottomRowLayout`, JSON), nil until they edit it in Layout ›
    /// Bottom Row (or after Reset): the keyboard then draws its built-in row. Decoded once per appearance.
    public static var bottomRowLayoutData: Data? {
        get { defaults.data(forKey: Keys.bottomRowLayout) }
        set {
            if let newValue { defaults.set(newValue, forKey: Keys.bottomRowLayout) } else { defaults.removeObject(forKey: Keys.bottomRowLayout) }
        }
    }

    static var bottomRowLayout: BottomRowLayout? {
        get { bottomRowLayoutData.flatMap(BottomRowLayout.decode) }
        set { bottomRowLayoutData = newValue?.encoded() }
    }

    /// `UIInputViewController.needsInputModeSwitchKey` the last time the keyboard appeared (nil before it ever
    /// did), so the app's Bottom Row editor knows whether this iPhone needs the keyboard's own globe key.
    public static var lastNeedsInputModeSwitchKey: Bool? {
        get { defaults.object(forKey: Keys.lastNeedsInputModeSwitchKey) as? Bool }
        set { defaults.set(newValue, forKey: Keys.lastNeedsInputModeSwitchKey) }
    }

    /// Controls Apple's bottom-right system dictation mic button via `UIInputViewController.hasDictationKey`.
    /// Off (`false`) by default because this keyboard provides its own inline dictation button.
    public static var showSystemDictationKey: Bool {
        get { defaults.bool(forKey: Keys.showSystemDictationKey) }
        set { defaults.set(newValue, forKey: Keys.showSystemDictationKey) }
    }

    /// The single "Split Keyboard" setting of earlier builds (nil if it was never changed). Kept readable so the
    /// per-orientation settings start from it; nothing writes it any more.
    public static var legacySplitKeyboardEnabled: Bool? {
        defaults.object(forKey: Keys.splitKeyboardEnabled) as? Bool
    }

    /// What a per-orientation split setting reads as: its own stored value, else the old single setting (so an update
    /// keeps what the person chose), else full, as Apple's keyboard opens in both orientations (iOS 27.3 simulator). Split
    /// was the default in both until December 2026.
    public static func resolvedSplitPreference(stored: Bool?, legacy: Bool?) -> Bool {
        stored ?? legacy ?? false
    }

    /// Thumb-friendly split keys on the unfolded iPhone Duo's inner display while it's in landscape.
    public static var splitKeyboardLandscape: Bool {
        get { splitKeyboard(for: .landscape) }
        set { setSplitKeyboard(newValue, for: .landscape) }
    }

    /// Split keys on the unfolded iPhone Duo's inner display while it's in portrait.
    public static var splitKeyboardPortrait: Bool {
        get { splitKeyboard(for: .portrait) }
        set { setSplitKeyboard(newValue, for: .portrait) }
    }

    /// The split setting for one orientation of the unfolded (wide) keyboard.
    public static func splitKeyboard(for orientation: WideKeyboardOrientation) -> Bool {
        resolvedSplitPreference(stored: defaults.object(forKey: splitKey(orientation)) as? Bool, legacy: legacySplitKeyboardEnabled)
    }

    public static func setSplitKeyboard(_ enabled: Bool, for orientation: WideKeyboardOrientation) {
        defaults.set(enabled, forKey: splitKey(orientation))
    }

    /// Both orientations' split settings.
    public static var splitKeyboardPreferences: SplitKeyboardPreferences {
        SplitKeyboardPreferences(landscape: splitKeyboardLandscape, portrait: splitKeyboardPortrait)
    }

    private static func splitKey(_ orientation: WideKeyboardOrientation) -> String {
        orientation == .landscape ? Keys.splitKeyboardLandscape : Keys.splitKeyboardPortrait
    }

    /// Small 1–0 hints on q–p, with the digit offered first in their long-press alternates.
    /// Off by default: Apple's keyboard shows neither.
    public static var showTopRowDigitHints: Bool {
        get { defaults.bool(forKey: Keys.showTopRowDigitHints) }
        set { defaults.set(newValue, forKey: Keys.showTopRowDigitHints) }
    }

    /// How strong the haptics are, 0 (off) to 1 (`HapticStrength`). Until it has been set, the old four-step setting
    /// counts; setting it also writes the nearest old value, so an older version of Aere keeps working.
    public static var hapticStrength: Double {
        get {
            HapticStrength.resolved(
                strength: (defaults.object(forKey: Keys.hapticStrength) as? NSNumber)?.doubleValue,
                legacy: defaults.string(forKey: Keys.hapticIntensity).flatMap(HapticIntensity.init(rawValue:))
            )
        }
        set {
            let value = HapticStrength.clamped(newValue)
            defaults.set(value, forKey: Keys.hapticStrength)
            defaults.set(HapticIntensity(nearest: value).rawValue, forKey: Keys.hapticIntensity)
        }
    }

    /// The old setting nearest to `hapticStrength`; setting it puts the strength at that setting's mark.
    public static var hapticIntensity: HapticIntensity {
        get { HapticIntensity(nearest: hapticStrength) }
        set { hapticStrength = newValue.strength }
    }

    public static var keyClickSound: Bool {
        get { defaults.bool(forKey: Keys.keyClickSound) }
        set { defaults.set(newValue, forKey: Keys.keyClickSound) }
    }

    public static var autocorrectEnabled: Bool {
        get {
            defaults.object(forKey: Keys.autocorrectEnabled) as? Bool ?? true
        }
        set {
            defaults.set(newValue, forKey: Keys.autocorrectEnabled)
        }
    }

    public static var autoCapitalizationEnabled: Bool {
        get {
            defaults.object(forKey: Keys.autoCapitalizationEnabled) as? Bool ?? true
        }
        set {
            defaults.set(newValue, forKey: Keys.autoCapitalizationEnabled)
        }
    }

    public static var doubleSpacePeriodEnabled: Bool {
        get {
            defaults.object(forKey: Keys.doubleSpacePeriodEnabled) as? Bool ?? true
        }
        set {
            defaults.set(newValue, forKey: Keys.doubleSpacePeriodEnabled)
        }
    }

    public static var keyPopupsEnabled: Bool {
        get {
            defaults.object(forKey: Keys.keyPopupsEnabled) as? Bool ?? true
        }
        set {
            defaults.set(newValue, forKey: Keys.keyPopupsEnabled)
        }
    }

    public static var learnedWords: [String] {
        get {
            defaults.stringArray(forKey: Keys.learnedWords) ?? []
        }
        set {
            defaults.set(newValue, forKey: Keys.learnedWords)
        }
    }

    public static func addLearnedWord(_ word: String) {
        let normalized = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.count >= 2 else { return }
        var list = learnedWords
        if !list.contains(normalized) {
            list.append(normalized)
            if list.count > 500 {
                list.removeFirst(list.count - 500)
            }
            learnedWords = list
        }
    }

    /// Counts the app's "Reset learned words": a keyboard process that is still running keeps what it learned in
    /// memory (`PersonalLanguage`) and would write it back on its next save, so it forgets it when this changes.
    public static var learnedWordsResetCount: Int { defaults.integer(forKey: "personal.resetCount") }

    /// Where the words learned while typing `language` are kept.
    static func learnedWordsKey(for language: KeyboardLanguage) -> String {
        language == .english ? Keys.learnedWords : "\(Keys.learnedWords).\(language.rawValue)"
    }

    private static var everyLanguagesLearnedWords: [String] {
        KeyboardLanguage.allCases.flatMap { defaults.stringArray(forKey: learnedWordsKey(for: $0)) ?? [] }
    }

    /// Learned words in every typing language.
    static var learnedWordCount: Int { everyLanguagesLearnedWords.count }

    /// Words a reset cleared that iOS's spell checker still knows. Only the keyboard can take them out there
    /// (`PersonalLanguage.forgetIfResetInTheApp`): it was the one that added them.
    static var wordsToUnlearn: [String] {
        get { defaults.stringArray(forKey: "personal.wordsToUnlearn") ?? [] }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: "personal.wordsToUnlearn") }
            else { defaults.set(newValue, forKey: "personal.wordsToUnlearn") }
        }
    }

    public static func clearLearnedWords() {
        defaults.set(learnedWordsResetCount + 1, forKey: "personal.resetCount")
        wordsToUnlearn += everyLanguagesLearnedWords
        // Everything else learned from typing (personal fixes, word pairs, touch offsets).
        defaults.removeObject(forKey: "personal.language.v1")
        // Each other typing language learns in its own store (`PersonalLanguage.forLanguage`).
        for language in KeyboardLanguage.allCases {
            defaults.removeObject(forKey: learnedWordsKey(for: language))
            if language != .english { defaults.removeObject(forKey: "personal.language.v1.\(language.rawValue)") }
        }
        defaults.removeObject(forKey: "touch.model.v1")
    }
}
