import Foundation

extension AppGroupConfig {
    private static let activeTypingLanguageKey = "languages.activeTyping"

    /// The typing language last switched to with the globe key (nil: the primary one). Kept across appearances
    /// while it stays enabled; the app's Languages page clears it when the list changes.
    static var activeTypingLanguage: KeyboardLanguage? {
        get { defaults.string(forKey: activeTypingLanguageKey).flatMap(KeyboardLanguage.init(rawValue:)) }
        set { defaults.set(newValue?.rawValue, forKey: activeTypingLanguageKey) }
    }
}
