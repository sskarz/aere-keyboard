import Foundation

// How strong the keyboard's haptics are, as one value from 0 (off) to 1 (the most the Taptic Engine can do), and what
// each haptic plays at a strength. Shared: the keyboard plays these patterns, and the app's Haptics slider plays the
// same key pattern while it moves. No Core Haptics or UIKit here.

/// The strength value (`keyboard.hapticStrength`). The four settings it replaced are points on the same scale, where
/// every haptic is exactly what it was.
public enum HapticStrength {
    public static let off = 0.0
    public static let light = 0.25
    public static let medium = 0.5
    public static let strong = 0.75
    public static let strongest = 1.0

    /// The marks on the slider.
    public static let anchors = [off, light, medium, strong, strongest]
    public static let defaultValue = medium

    /// 0...1 in whole percents (a slider's fingers never land on 0.4987).
    public static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return defaultValue }
        return (min(1, max(0, value)) * 100).rounded() / 100
    }

    /// The strength in force for what is stored. `strength` is nil until it has been set once: then the old setting
    /// counts. The app and keyboard write both, so when they disagree, an older version changed `legacy` afterwards.
    public static func resolved(strength: Double?, legacy: HapticIntensity?) -> Double {
        guard let strength, strength.isFinite else { return (legacy ?? .medium).strength }
        let value = clamped(strength)
        if let legacy, legacy != HapticIntensity(nearest: value) { return legacy.strength }
        return value
    }

    /// Lightly holds the slider at a mark within `reach` of it.
    public static func snapped(_ value: Double, reach: Double = 0.02) -> Double {
        let value = clamped(value)
        return anchors.first { abs($0 - value) <= reach + 1e-9 } ?? value
    }
}

extension HapticIntensity {
    /// Where the old setting sits on the strength scale.
    public var strength: Double {
        switch self {
        case .off: return HapticStrength.off
        case .light: return HapticStrength.light
        case .medium: return HapticStrength.medium
        case .strong: return HapticStrength.strong
        }
    }

    /// The old setting nearest to `strength`; only 0 is off.
    public init(nearest strength: Double) {
        switch strength {
        case ...0: self = .off
        case ..<0.375: self = .light
        case ..<0.625: self = .medium
        default: self = .strong
        }
    }
}

// MARK: - Patterns

/// One haptic of the keyboard.
enum HapticKind: Int, CaseIterable {
    case key, modifier, tick, longPress, dictationStart, success, error

    /// Played often and fast (typing, rollover, trackpad steps): a few players take turns.
    var isFrequent: Bool { self == .key || self == .modifier || self == .tick }

    static let frequent: [HapticKind] = [.key, .modifier, .tick]
}

/// One transient of a haptic pattern.
struct HapticTap: Equatable {
    var time: TimeInterval
    var intensity: Float
    var sharpness: Float
}

extension HapticKind {
    /// The pattern of this haptic at one of the old settings (empty when off): transients only, no audio. The
    /// strengths are the ones the keyboard gave UIKit's generators (`impactOccurred(intensity:)`); the sharpness stands
    /// for the setting's impact style (soft, light, rigid).
    func taps(_ tier: HapticIntensity) -> [HapticTap] {
        let scale: Float, sharpness: Float
        let power: (key: Float, modifier: Float, tick: Float)
        switch tier {
        case .off: return []
        case .light: scale = 0.62; sharpness = 0.2; power = (0.62, 0.78, 0.42)
        case .medium: scale = 0.66; sharpness = 0.5; power = (0.84, 0.96, 0)
        case .strong: scale = 0.8; sharpness = 0.85; power = (0.90, 1.0, 0.68)
        }
        func one(_ p: Float) -> [HapticTap] { [HapticTap(time: 0, intensity: min(1, p * scale), sharpness: sharpness)] }
        switch self {
        case .key: return one(power.key)
        case .modifier: return one(power.modifier)
        case .tick:
            // Medium ticks like UIKit's selection generator: lighter and crisper than a key.
            return tier == .medium ? [HapticTap(time: 0, intensity: 0.42, sharpness: 0.7)] : one(power.tick)
        case .longPress: return one(1.0)
        case .dictationStart: return one(0.95)
        case .success: return Self.pulses([(0.55, 0.5), (0.85, 0.6)], every: 0.1)
        case .error: return Self.pulses([(0.8, 0.8), (0.8, 0.8), (0.9, 0.9)], every: 0.08)
        }
    }

    /// Just above nothing: a tap that can be felt on a phone held still. The order of the kinds is kept.
    private var faintest: [HapticTap] {
        switch self {
        case .key: return Self.pulses([(0.12, 0.2)])
        case .modifier: return Self.pulses([(0.15, 0.2)])
        case .tick: return Self.pulses([(0.10, 0.2)])
        case .longPress: return Self.pulses([(0.20, 0.2)])
        case .dictationStart: return Self.pulses([(0.19, 0.2)])
        case .success: return Self.pulses([(0.18, 0.5), (0.28, 0.6)], every: 0.1)
        case .error: return Self.pulses([(0.28, 0.8), (0.28, 0.8), (0.32, 0.9)], every: 0.08)
        }
    }

    /// The most a transient can do; ticks and the first pulse of a result stay below a key.
    private var strongest: [HapticTap] {
        switch self {
        case .key, .modifier, .longPress, .dictationStart: return Self.pulses([(1, 1)])
        case .tick: return Self.pulses([(0.75, 1)])
        case .success: return Self.pulses([(0.75, 0.7), (1, 0.8)], every: 0.1)
        case .error: return Self.pulses([(1, 1), (1, 1), (1, 1)], every: 0.08)
        }
    }

    private static func pulses(_ values: [(intensity: Float, sharpness: Float)], every gap: TimeInterval = 0) -> [HapticTap] {
        values.enumerated().map {
            HapticTap(time: Double($0.offset) * gap, intensity: $0.element.intensity, sharpness: $0.element.sharpness)
        }
    }

    /// The pattern at any strength (empty at 0): exactly the old settings' at their marks, in between a straight line
    /// from one mark to the next for each tap's intensity and sharpness.
    func taps(strength: Double) -> [HapticTap] {
        let s = HapticStrength.clamped(strength)
        guard s > 0 else { return [] }
        let from: [HapticTap], to: [HapticTap], start: Double
        switch s {
        case ..<HapticStrength.light: (from, to, start) = (faintest, taps(.light), HapticStrength.off)
        case ..<HapticStrength.medium: (from, to, start) = (taps(.light), taps(.medium), HapticStrength.light)
        case ..<HapticStrength.strong: (from, to, start) = (taps(.medium), taps(.strong), HapticStrength.medium)
        case ..<HapticStrength.strongest: (from, to, start) = (taps(.strong), strongest, HapticStrength.strong)
        default: return strongest
        }
        let t = Float((s - start) / 0.25)
        guard t > 0 else { return from }
        return zip(from, to).map { a, b in
            HapticTap(time: a.time, intensity: a.intensity + (b.intensity - a.intensity) * t,
                      sharpness: a.sharpness + (b.sharpness - a.sharpness) * t)
        }
    }

    /// How much firmer or fainter than the nearest old setting this haptic is (UIKit's generators have only the old
    /// settings' styles, so the fallback scales their intensity by it).
    func scale(strength: Double) -> Float {
        let nearest = HapticIntensity(nearest: strength)
        if strength == nearest.strength { return 1 }
        guard let now = taps(strength: strength).first, let anchor = taps(nearest).first else { return 0 }
        return now.intensity / anchor.intensity
    }
}
