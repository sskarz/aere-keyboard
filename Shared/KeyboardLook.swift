import SwiftUI
import UIKit

// One look for the whole keyboard. The person picks a `KeyColorTheme` (Settings › Appearance › Keyboard Look); from it
// follows how everything that isn't a key is drawn, the `KeyboardChrome`. It isn't a setting of its own.
//
// It travels as a UIKit trait that is also a SwiftUI environment value: the keyboard sets it once, on its input view,
// and every UIKit control and hosted SwiftUI view below reads it. The shared primitives (InkBarControls.swift,
// InkPanelControls.swift) do the switching, so a new control built from them follows by itself.

/// How the bar, the chips, the panels and the callouts are drawn.
enum KeyboardChrome: String, CaseIterable, Sendable {
    /// Aere's pen: rough outlines, hatched shadows, ink icons (the iPhone look and the coloured keys).
    case drawn
    /// Smooth flat shapes and SF Symbols: the dictation bar around an effect that isn't Scribble.
    case clean
    /// The same shapes in glass.
    case glass
}

struct KeyboardLook: Equatable, Sendable {
    var theme: KeyColorTheme
    var chrome: KeyboardChrome

    static let iPhone = KeyboardLook(.standard)

    init(_ theme: KeyColorTheme) {
        self.theme = theme
        chrome = theme.chrome
    }

    /// The dictation bar's controls sit right beside the dictation effect: hand-drawn only around the hand-drawn one. Under
    /// Liquid Glass the bar isn't glass: it is Aere's own dictation bar, as it was before there were looks.
    func dictationBar(effect: DictationVisualStyle) -> KeyboardLook {
        guard isDrawn else { return .iPhone }
        var look = self
        if effect != .scribble { look.chrome = .clean }
        return look
    }

    var isDrawn: Bool { chrome == .drawn }
}

extension KeyColorTheme {
    var chrome: KeyboardChrome {
        switch self {
        case .standard, .card, .ink, .red, .blue, .green: return .drawn
        case .glass: return .glass
        }
    }

    /// What dictation shows until the person picks an effect: Light under Liquid Glass.
    var defaultDictationEffect: DictationVisualStyle { chrome == .drawn ? .scribble : .glow }
}

// MARK: - Trait and environment

struct KeyboardLookTrait: UITraitDefinition {
    static let defaultValue = KeyboardLook.iPhone
    static let affectsColorAppearance = true
    static let identifier = "com.sanskarthapa.aere.keyboardLook"
    static let name = "Keyboard Look"
}

extension UITraitCollection {
    var keyboardLook: KeyboardLook { self[KeyboardLookTrait.self] }
}

extension UIMutableTraits {
    var keyboardLook: KeyboardLook {
        get { self[KeyboardLookTrait.self] }
        set { self[KeyboardLookTrait.self] = newValue }
    }
}

struct KeyboardLookKey: EnvironmentKey, UITraitBridgedEnvironmentKey {
    static let defaultValue = KeyboardLook.iPhone
    static func read(from traits: UITraitCollection) -> KeyboardLook { traits.keyboardLook }
    static func write(to traits: inout UIMutableTraits, value: KeyboardLook) { traits.keyboardLook = value }
}

extension EnvironmentValues {
    var keyboardLook: KeyboardLook {
        get { self[KeyboardLookKey.self] }
        set { self[KeyboardLookKey.self] = newValue }
    }
}
