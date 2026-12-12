import Foundation

// MARK: - Key flicks setting (Settings › Layout › Key Flicks)

/// Where key flicks are on: pull a letter key down to type the character drawn small above its letter
/// (`KeyFlicks`). On by default on the unfolded iPhone Duo, whose keyboard is iPad-wide like the docked iPad keyboard
/// Apple's flicks come from; off by default on iPhone and the closed Duo, where the keys are smaller and the hints
/// make them busier.
struct KeyFlickPreference: Equatable, Sendable {
    /// The unfolded iPhone Duo (the wide layouts, split or not).
    var unfolded = true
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
            KeyFlickPreference(unfolded: defaults.object(forKey: keyFlicksUnfoldedKey) as? Bool ?? true,
                               phone: defaults.object(forKey: keyFlicksPhoneKey) as? Bool ?? false)
        }
        set {
            defaults.set(newValue.unfolded, forKey: keyFlicksUnfoldedKey)
            defaults.set(newValue.phone, forKey: keyFlicksPhoneKey)
        }
    }
}
