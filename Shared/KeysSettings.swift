import Foundation

// MARK: - keys: settings for the keyboard-side touches (slide to type, delete-swipe, symbols on letters, :emoji shortcodes,
// one-handed mode, incognito). Kept in their own extension so other agents' AppGroupConfig edits don't collide.

/// One-handed mode: the keys narrow towards one side (iPhone and the closed iPhone Duo; not when unfolded, where the
/// split keyboard already brings the keys to the thumbs).
public enum OneHandedSide: String, CaseIterable, Equatable {
    case off
    case left
    case right

    public var title: String {
        switch self {
        case .off: return "Off"
        case .left: return "Left"
        case .right: return "Right"
        }
    }
}

extension AppGroupConfig {
    private enum KeysKeys {
        static let slideToTypeEnabled = "keyboard.slideToTypeEnabled"
        static let deleteSwipeEnabled = "keyboard.deleteSwipeEnabled"
        static let symbolHintsEnabled = "keyboard.symbolHintsEnabled"
        static let emojiShortcodesEnabled = "keyboard.emojiShortcodesEnabled"
        static let oneHandedSide = "keyboard.oneHandedSide"
        static let incognitoOn = "keyboard.incognito.on"
        static let incognitoLastSeenAt = "keyboard.incognito.lastSeenAt"
    }

    /// Slide from letter to letter without lifting to type a word (swipe typing). On by default. Off: a slide is a tap
    /// that moved, as in a password field. The keyboard re-reads it each time it appears (`KeysController`).
    public static var slideToTypeEnabled: Bool {
        get { defaults.object(forKey: KeysKeys.slideToTypeEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: KeysKeys.slideToTypeEnabled) }
    }

    /// Hold delete and slide left to delete whole words (with a preview and Restore). On by default.
    public static var deleteSwipeEnabled: Bool {
        get { defaults.object(forKey: KeysKeys.deleteSwipeEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: KeysKeys.deleteSwipeEnabled) }
    }

    /// Small symbols on the letter keys (a → @, s → #, d → $ …); touch and hold a letter to type its symbol. Off by
    /// default: the hints make the keys busier than Apple's.
    public static var symbolHintsEnabled: Bool {
        get { defaults.object(forKey: KeysKeys.symbolHintsEnabled) as? Bool ?? false }
        set { defaults.set(newValue, forKey: KeysKeys.symbolHintsEnabled) }
    }

    /// Typing ":pizza" offers 🍕 in the suggestion bar. On by default.
    public static var emojiShortcodesEnabled: Bool {
        get { defaults.object(forKey: KeysKeys.emojiShortcodesEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: KeysKeys.emojiShortcodesEnabled) }
    }

    /// Which side the one-handed keyboard is docked to (`.off`: full width). Set from the keyboard's ••• menu and its
    /// side arrows, and from the app's Layout page.
    public static var oneHandedSide: OneHandedSide {
        get { defaults.string(forKey: KeysKeys.oneHandedSide).flatMap(OneHandedSide.init(rawValue:)) ?? .off }
        set { defaults.set(newValue.rawValue, forKey: KeysKeys.oneHandedSide) }
    }

    // MARK: Incognito

    /// Incognito turns itself off once the keyboard has been away this long.
    public static let incognitoIdleLimit: TimeInterval = 10 * 60

    /// The keyboard process's own copy. Without Full Access the keyboard can't write the shared container, so the
    /// switch must still hold for as long as the extension process lives.
    private static var incognitoInProcess: Bool?

    /// **The one flag every feature reads before it learns or stores anything typed:** true while the user's
    /// Incognito switch (keyboard ••• menu) is on. While it is on: no learning (words, fixes, word pairs, touch
    /// offsets, emoji recents), no dictation or clipboard history, no clipboard capture. It turns off when the user
    /// turns it off, or when the keyboard has been away for `incognitoIdleLimit` (see `refreshIncognitoOnAppear`).
    /// Password, code and card fields are private anyway (`FieldRole.isSensitive`); this is the manual switch.
    public static var isIncognitoActive: Bool {
        incognitoInProcess ?? defaults.bool(forKey: KeysKeys.incognitoOn)
    }

    public static func setIncognito(_ on: Bool, at date: Date = Date()) {
        incognitoInProcess = on
        defaults.set(on, forKey: KeysKeys.incognitoOn)
        defaults.set(date.timeIntervalSince1970, forKey: KeysKeys.incognitoLastSeenAt)
    }

    /// The keyboard went away (or is still up): remember when it was last seen with Incognito on.
    public static func noteIncognitoSeen(at date: Date = Date()) {
        guard isIncognitoActive else { return }
        defaults.set(date.timeIntervalSince1970, forKey: KeysKeys.incognitoLastSeenAt)
        lastIncognitoSeenInProcess = date
    }

    private static var lastIncognitoSeenInProcess: Date?

    /// How often a keyboard that stays up says so (`noteIncognitoStillUp`), well under `incognitoIdleLimit`.
    public static let incognitoUpInterval: TimeInterval = 4 * 60

    /// The keyboard is still up with Incognito on. Not after a longer gap: then iOS had it frozen, and its next appearance
    /// decides whether Incognito has ended.
    public static func noteIncognitoStillUp(at date: Date = Date()) {
        guard isIncognitoStillOn(now: date) else { return }
        noteIncognitoSeen(at: date)
    }

    /// For the app, which never sees the keyboard appear: Incognito is on and the keyboard hasn't been away longer than the
    /// limit. Only reads; the keyboard turns it off when it next appears.
    public static func isIncognitoStillOn(now: Date = Date()) -> Bool {
        guard isIncognitoActive else { return false }
        let lastSeen = max(defaults.double(forKey: KeysKeys.incognitoLastSeenAt), lastIncognitoSeenInProcess?.timeIntervalSince1970 ?? 0)
        return lastSeen == 0 || now.timeIntervalSince1970 - lastSeen <= incognitoIdleLimit
    }

    /// Called when the keyboard appears: Incognito ends if the keyboard has been away longer than the limit.
    /// Returns whether it is (still) on.
    @discardableResult
    public static func refreshIncognitoOnAppear(now: Date = Date()) -> Bool {
        guard isIncognitoActive else { return false }
        guard isIncognitoStillOn(now: now) else {
            setIncognito(false, at: now)
            return false
        }
        noteIncognitoSeen(at: now)
        return true
    }

    /// Tests: forget the in-process copy so the stored value is read again.
    static func resetIncognitoProcessStateForTesting() {
        incognitoInProcess = nil
        lastIncognitoSeenInProcess = nil
    }
}
