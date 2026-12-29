import Foundation

/// How the trail behind a finger that slides from letter to letter is drawn (Settings › Appearance › Swipe Trail;
/// AereKeyboard/SwipeTrail.swift, GlassSwipeTrail.swift).
enum SwipeTrailStyle: String, CaseIterable, Identifiable, Sendable {
    /// Aere's: a pen stroke that swells and tapers, with the cursor's red nib at the finger.
    case ink
    /// Clear glass: a drop at the finger whose tail flows after it. (Stored as the one glass trail there was at first.)
    case glassDrop = "glass"
    /// Clear glass: an even ribbon along the last half second.
    case glassRibbon
    /// One even line in the look's colour.
    case line
    /// The same, thin and quiet.
    case fine
    /// No trail. (Not "none", which an optional would read as nil.)
    case off = "none"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ink: return "Ink"
        case .glassDrop: return "Glass Drop"
        case .glassRibbon: return "Glass Ribbon"
        case .line: return "Line"
        case .fine: return "Fine"
        case .off: return "None"
        }
    }
}

extension KeyColorTheme {
    /// The trail until the person picks one.
    var defaultSwipeTrail: SwipeTrailStyle { self == .glass ? .glassDrop : .ink }
}

extension AppGroupConfig {
    private static let swipeTrailStyleKey = "keyboard.swipeTrailStyle"

    /// The trail the person picked, nil until they pick one.
    static var chosenSwipeTrailStyle: SwipeTrailStyle? {
        get { defaults.string(forKey: swipeTrailStyleKey).flatMap(SwipeTrailStyle.init(rawValue:)) }
        set { defaults.set(newValue?.rawValue, forKey: swipeTrailStyleKey) }
    }

    /// The trail in use: the picked one, else the look's. The keyboard re-reads it each time it appears.
    static var swipeTrailStyle: SwipeTrailStyle { chosenSwipeTrailStyle ?? keyColorTheme.defaultSwipeTrail }
}
