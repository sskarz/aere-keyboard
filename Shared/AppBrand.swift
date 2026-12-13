import Foundation

/// User-facing names, in one place. Renaming the product is a change here plus the two
/// `CFBundleDisplayName` values (Aere/Info.plist and AereKeyboard/Info.plist).
public enum AppBrand {
    /// The app's name: Home screen, onboarding, About.
    public static let appName = "Aere"
    /// The keyboard's name as it appears in Settings › Keyboards and in the 🌐 menu.
    public static let keyboardName = "Aere Keyboard"
    /// One-line description used in About and onboarding.
    public static let tagline = "A keyboard built for iPhone Duo"
    /// The privacy policy (App Store guideline 5.1.1(i)): About › Privacy Policy and onboarding's Full Access step.
    public static let privacyPolicyURL = URL(string: "https://aere.sanskar.dev/privacy")!
    /// The app's source code, public under the GPL-3.0: About › Open Source.
    public static let sourceCodeURL = URL(string: "https://github.com/sskarz/aere-keyboard")!
}
