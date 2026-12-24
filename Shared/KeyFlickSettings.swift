import Foundation

// MARK: - Key flicks setting (Settings › Layout › Key Flicks)

/// Where key flicks are on: pull a letter key down to type the character drawn small above its letter
/// (`KeyFlicks`). Off by default everywhere: Apple's keyboard has neither the hints nor the pull on any iPhone,
/// the unfolded iPhone Duo included (iOS 27.3), and there a tap that slid 17pt down typed a symbol instead of its letter.
/// Until December 2026 it was on by default unfolded; what someone chose in Settings is kept.
struct KeyFlickPreference: Equatable, Sendable {
    /// The unfolded iPhone Duo (the wide layouts, split or not).
    var unfolded = false
    /// iPhone and the closed iPhone Duo.
    var phone = false

    func isOn(wide: Bool) -> Bool { wide ? unfolded : phone }
}

extension AppGroupConfig {
    private static let keyFlicksUnfoldedKey = "keyboard.keyFlicks.unfolded"
    private static let keyFlicksPhoneKey = "keyboard.keyFlicks.phone"

    /// The keyboard re-reads it each time it appears.
    static var keyFlickPreference: KeyFlickPreference {
        get {
            KeyFlickPreference(unfolded: defaults.object(forKey: keyFlicksUnfoldedKey) as? Bool ?? false,
                               phone: defaults.object(forKey: keyFlicksPhoneKey) as? Bool ?? false)
        }
        set {
            defaults.set(newValue.unfolded, forKey: keyFlicksUnfoldedKey)
            defaults.set(newValue.phone, forKey: keyFlicksPhoneKey)
        }
    }
}
