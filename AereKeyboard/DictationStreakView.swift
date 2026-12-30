import Accelerate
import QuartzCore
import SwiftUI
import UIKit

// The `.glow` DictationVisualStyle ("Light"): the bright horizontal light streak from Apple's 2026 Siri, on its
// own (no sphere, rim or halo), lying in the suggestion bar between ✕ and ✓ while dictating. A white-hot core
// that is slightly warm on its left and cool on its right, tapering to thin points at both ends, inside a soft
// bloom. Silence: a thin, dim, gently breathing line. Speech: the band lengthens, thickens, brightens and
// undulates with the voice.
//
// How it works
//  * Voice: `waveformBars` (0.12 floor ... 1.0) → `StreakLevel` (noise gate + perceptual lift, peak of the newest
//    samples) → `StreakLevelSmoother` (fast attack, slow release, per 24 Hz sample) → a per-frame follow so the
//    band moves smoothly at display rate → `StreakShape` (length, thickness, brightness, bloom, undulation gain).
//  * Undulation: `StreakWobble` is a port of the iOS 9 curve of kopiro/siriwave (MIT, see
//    THIRD_PARTY_NOTICES.md): a few attenuated sine "bumps" with random offset / width / speed / direction that
//    grow, live for 0.5 ... 2 s, decay and respawn. Their sum modulates the band's thickness and brightness along
//    its length, so it ripples organically instead of pulsing as a whole. Adapted for a soft light: times are in
//    seconds (siriwave counts frames), bumps respawn one at a time so the band never goes flat, bumps are 2.5x
//    wider, and |sin| / the hard clamp become sin² / tanh so the light has no kinks (they show as seams).
//  * Rendering: `StreakRenderer` evaluates the light analytically (white-hot line, body, glow and bloom across
//    the band, lens taper along it, warm/cool tint, a dark under-glow on the light keyboard) into one small bitmap
//    the size of the view (≈580×68 px at 2x), row by row with vDSP / vForce. No blurs, no offscreen passes, no GPU
//    shaders: a fraction of a millisecond of main-thread work per frame, one reusable canvas (≈210 KB). A
//    `CADisplayLink` (≤ 60 Hz) runs only while recording and on screen; Core Animation just shows the bitmap.
//  * Accessibility: Reduce Motion freezes the undulation and the centre-line wave (brightness, length and
//    thickness still follow the voice); Reduce Transparency drops the glow and bloom (a crisp core remains).

// MARK: - Level → intensity

enum StreakLevel {
    /// The dictation engine's silence floor (`KeyboardViewModel.pushWaveformSample`).
    static let floor: CGFloat = 0.12
    /// Normalised loudness below this is treated as silence (room noise / the 0.14 reset value).
    static let gate: CGFloat = 0.04

    /// Maps a raw level (0.12 ... 1.0) to 0 ... 1 with a noise gate and a perceptual lift so normal speech
    /// (raw ~0.3-0.6) already reads clearly.
    static func normalized(_ raw: CGFloat) -> CGFloat {
        let n = min(1, max(0, (raw - floor) / (1 - floor)))
        let gated = max(0, n - gate) / (1 - gate)
        return pow(gated, 0.6)
    }

    /// Intensity (0 ... 1) from the newest `window` samples of the level history (their peak).
    static func intensity(from levels: [CGFloat], window: Int = 3) -> CGFloat {
        guard let peak = levels.suffix(max(1, window)).max() else { return 0 }
        return normalized(peak)
    }
}

/// Fast attack, slower release: the light jumps with a syllable and settles gently. Stepped once per level
/// sample (~24 Hz).
struct StreakLevelSmoother: Equatable {
    var value: CGFloat = 0
    var attack: CGFloat = 0.55
    var release: CGFloat = 0.16

    mutating func step(toward target: CGFloat) -> CGFloat {
        let t = min(1, max(0, target))
        value += (t - value) * (t > value ? attack : release)
        return value
    }

    mutating func reset() { value = 0 }
}

// MARK: - Configuration (accessibility aware)

struct StreakConfiguration: Equatable {
    /// Undulation of the band and the gentle wave of its centre line. Off under Reduce Motion.
    var animatesWobble: Bool
    /// Slow brightness breathing (not motion, so it stays under Reduce Motion).
    var breathesBrightness: Bool
    /// Soft glow and bloom around the core. Off under Reduce Transparency.
    var showsBloom: Bool

    static func resolve(reduceMotion: Bool, reduceTransparency: Bool) -> StreakConfiguration {
        StreakConfiguration(animatesWobble: !reduceMotion, breathesBrightness: true, showsBloom: !reduceTransparency)
    }

    static var current: StreakConfiguration {
        resolve(reduceMotion: UIAccessibility.isReduceMotionEnabled,
                reduceTransparency: UIAccessibility.isReduceTransparencyEnabled)
    }
}

/// Everything the voice drives, as plain numbers (unit-tested).
struct StreakShape: Equatable {
    /// Band length as a fraction of the length it may use (0 ... 1).
    var lengthFraction: CGFloat
    /// Half-thickness of the core at the band's centre, in points (before undulation).
    var thickness: CGFloat
    /// Peak core opacity (0 ... 1).
    var brightness: CGFloat
    /// Bloom opacity (0 ... 1).
    var bloom: CGFloat
    /// How strongly the undulation shapes the band (0 ... 1).
    var wobbleGain: CGFloat
    /// Undulation speed multiplier.
    var speed: CGFloat

    static func at(intensity raw: CGFloat) -> StreakShape {
        let i = min(1, max(0, raw))
        return StreakShape(
            lengthFraction: 0.3 + 0.7 * pow(i, 0.8),
            thickness: 0.7 + 2.6 * i,
            brightness: 0.55 + 0.45 * i,
            bloom: 0.2 + 0.4 * i,
            wobbleGain: 0.12 + 0.88 * i,
            speed: 0.18 + 0.52 * i
        )
    }
}

// MARK: - Undulation (port of siriwave's iOS 9 curve)

/// Small deterministic PRNG (SplitMix64) so the undulation is reproducible in tests.
struct StreakRandom: Equatable {
    var state: UInt64

    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(UInt64(1) << 53)
    }

    mutating func range(_ lower: Double, _ upper: Double) -> CGFloat {
        CGFloat(lower + next() * (upper - lower))
    }
}

/// The band's organic ripple. Adapted from `iOS9Curve` in kopiro/siriwave (MIT, © 2020 Flavio Maria De Stefano):
/// the same attenuation function, bump placement, parameter ranges and spawn → grow → despawn life cycle,
/// expressed in seconds instead of frames and with each bump respawning on its own.
struct StreakWobble: Equatable {
    /// siriwave `GRAPH_X`: the band spans -25 ... 25 graph units.
    static let graphX: CGFloat = 25
    /// siriwave `ATT_FACTOR`.
    static let attFactor: CGFloat = 4
    static let curveCount = 4
    /// siriwave `DESPAWN_FACTOR` (0.02 per frame at 60 Hz), per second.
    static let amplitudeRate: CGFloat = 1.2
    /// siriwave phase step (`speed` 0.2 per frame at 60 Hz), radians per second.
    static let phaseRate: CGFloat = 12
    /// Bumps are this much wider than siriwave's: its wave spans a whole canvas, our band is short, and narrow
    /// bumps would read as spikes / seams in a soft light rather than a ripple.
    static let bumpSpread: CGFloat = 2.5

    struct Curve: Equatable {
        var phase: CGFloat = 0
        var amplitude: CGFloat = 0
        var finalAmplitude: CGFloat
        var offset: CGFloat
        var speed: CGFloat
        var width: CGFloat
        var verse: CGFloat
        var age: Double = 0
        var despawnAfter: Double
    }

    private(set) var curves: [Curve] = []
    private var random: StreakRandom

    init(seed: UInt64 = 0x5EED_1A57) {
        random = StreakRandom(state: seed)
        curves = (0..<Self.curveCount).map { index in
            var curve = spawn()
            // Start part-grown and staggered so the band is alive from the first frame.
            curve.amplitude = curve.finalAmplitude * 0.6
            curve.phase = CGFloat(index) * 1.7
            curve.age = Double(index) * 0.3
            return curve
        }
    }

    /// siriwave `globalAttFn`: (K / (K + x²))^K.
    static func attenuation(_ x: CGFloat) -> CGFloat {
        let a = attFactor / (attFactor + x * x)
        let a2 = a * a
        return a2 * a2 // K = 4
    }

    private mutating func spawn() -> Curve {
        Curve(finalAmplitude: random.range(0.3, 1),
              offset: random.range(-3, 3),
              speed: random.range(0.5, 1),
              width: random.range(1, 3),
              verse: random.range(-1, 1),
              despawnAfter: Double(random.range(0.5, 2)))
    }

    mutating func advance(by dt: Double, speed: CGFloat) {
        let dt = max(0, min(dt, 0.25))
        let step = Self.amplitudeRate * CGFloat(dt)
        for index in curves.indices {
            var curve = curves[index]
            curve.age += dt
            if curve.age < curve.despawnAfter {
                curve.amplitude = min(curve.finalAmplitude, curve.amplitude + step)
            } else {
                curve.amplitude = max(0, curve.amplitude - step)
            }
            curve.phase = (curve.phase + Self.phaseRate * speed * curve.speed * CGFloat(dt))
                .truncatingRemainder(dividingBy: 2 * .pi)
            if curve.age >= curve.despawnAfter, curve.amplitude <= 0 {
                curve = spawn()
            }
            curves[index] = curve
        }
    }

    /// Ripple at `u` (-1 ... 1 along the band), 0 ... 1.
    func value(at u: CGFloat) -> CGFloat {
        let i = u * Self.graphX
        let n = CGFloat(curves.count)
        var y: CGFloat = 0
        for (index, curve) in curves.enumerated() {
            // Spread the bumps along the band, plus their own offset (siriwave `yRelativePos`).
            let t = 4 * (-1 + CGFloat(index) / max(1, n - 1) * 2) + curve.offset
            let x = (i / curve.width - t) / Self.bumpSpread
            // siriwave takes |sin|, whose cusps read as hard notches in a soft light; sin² is the smooth
            // equivalent (same zeros and peaks).
            let s = sin(curve.verse * x - curve.phase)
            y += curve.amplitude * s * s * Self.attenuation(x)
        }
        // Smooth saturation (tanh) instead of a hard clamp, again to avoid kinks.
        return tanh(y / n * 3)
    }
}

// MARK: - Rendering

/// One frame of the streak, in view points.
struct StreakFrame: Equatable {
    var centre: CGPoint
    /// Full length of the core, tip to tip.
    var length: CGFloat
    var shape: StreakShape
    /// Brightness breathing multiplier.
    var breath: CGFloat = 1
    /// Thickness breathing multiplier.
    var thicknessBreath: CGFloat = 1
    /// Gentle vertical wave of the centre line (points, phase).
    var waveAmplitude: CGFloat = 0
    var wavePhase: CGFloat = 0
    var dark: Bool
    var showsBloom: Bool
    /// Scales thickness and bloom radius (1 in the bar; bigger for previews).
    var magnification: CGFloat = 1
}

/// Reusable scratch memory for `StreakRenderer`: per-column parameters, per-row temporaries and the RGBA pixels.
/// Allocated once per bitmap size (≈160 KB of pixels + ≈50 KB of floats for the bar at 2x).
final class StreakCanvas {
    private(set) var width = 0
    private(set) var height = 0
    fileprivate(set) var pixels: [UInt8] = []
    private var scratch: UnsafeMutablePointer<Float>?

    fileprivate enum Lane: Int, CaseIterable {
        // Per column.
        case centre, invHot, hotAmp, invCore, coreAmp, invGlow, glowAmp, invBloom, bloomAmp, invDark, darkAmp
        case tintAmount, tintR, tintG, tintB, edge
        // Per row.
        case distance, temp, white, core, shade, alpha, k, scaled, channel
    }

    init() {}
    deinit { scratch?.deallocate() }

    fileprivate func prepare(width w: Int, height h: Int) {
        if w != width {
            scratch?.deallocate()
            let count = w * Lane.allCases.count
            scratch = UnsafeMutablePointer<Float>.allocate(capacity: count)
            scratch?.initialize(repeating: 0, count: count)
        }
        if w != width || h != height { pixels = [UInt8](repeating: 0, count: w * h * 4) }
        width = w
        height = h
    }

    fileprivate subscript(_ lane: Lane) -> UnsafeMutablePointer<Float> {
        scratch! + lane.rawValue * width
    }
}

enum StreakRenderer {
    /// The bloom reaches this far past the core's tips (as a fraction of its half-length).
    static let bloomOverhang: CGFloat = 0.15
    static let warm: SIMD3<Float> = [1.0, 0.72, 0.46]
    static let cool: SIMD3<Float> = [0.56, 0.74, 1.0]
    /// Undulation samples along the band (Catmull-Rom interpolated per pixel column, so the band has no kinks).
    static let rippleSamples = 96

    /// Renders `frame` into an RGBA (premultiplied, sRGB) bitmap of `size` × `scale`.
    ///
    /// The light at a pixel is, across the band, a sum of gaussians of its distance to the centre line (white-hot
    /// line, body, glow, bloom, plus a dark under-glow on light backgrounds) whose radii and strengths vary along the band.
    /// Those per-column parameters are computed once per frame; each row is then evaluated for all columns at
    /// once with vDSP / vForce (fast in Debug builds too) and written straight into the RGBA rows.
    static func render(_ frame: StreakFrame, wobble: StreakWobble?, size: CGSize, scale: CGFloat,
                       canvas: StreakCanvas) -> CGImage? {
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0 else { return nil }
        canvas.prepare(width: width, height: height)
        computeColumns(frame, wobble: wobble, size: size, scale: scale, canvas: canvas)

        let n = vDSP_Length(width)
        var n32 = Int32(width)
        let invScale = 1 / Float(scale)
        let viewH = Float(size.height)
        let edgeFade = 3 * Float(frame.magnification)
        let bloom = frame.showsBloom, lightBackdrop = !frame.dark
        let c = canvas
        let d = c[.distance], tmp = c[.temp], white = c[.white], core = c[.core], shade = c[.shade]
        let alpha = c[.alpha], k = c[.k], scaled = c[.scaled], channel = c[.channel]
        let tints = [c[.tintR], c[.tintG], c[.tintB]]
        var zero: Float = 0, one: Float = 1, byte: Float = 255, minusOne: Float = -1
        var coreGain: Float = 1.4, minus07: Float = -0.7

        /// out = exp(-(d · inv)²) · amp
        func gaussian(_ inv: UnsafeMutablePointer<Float>, _ amp: UnsafeMutablePointer<Float>,
                      into out: UnsafeMutablePointer<Float>) {
            vDSP_vmul(d, 1, inv, 1, tmp, 1, n)
            vDSP_vsq(tmp, 1, tmp, 1, n)
            vDSP_vneg(tmp, 1, tmp, 1, n)
            vvexpf(tmp, tmp, &n32)
            vDSP_vmul(tmp, 1, amp, 1, out, 1, n)
        }

        canvas.pixels.withUnsafeMutableBufferPointer { pixels in
            guard let base = pixels.baseAddress else { return }
            for row in 0..<height {
                let y = (Float(row) + 0.5) * invScale
                var rowEdge = min(1, max(0, min(y, viewH - y) / edgeFade))
                let out = base + row * width * 4
                guard rowEdge > 0 else {
                    out.update(repeating: 0, count: width * 4)
                    continue
                }
                // Distance to the centre line.
                var minusY = -y
                vDSP_vsadd(c[.centre], 1, &minusY, d, 1, n)
                vDSP_vabs(d, 1, d, 1, n)
                // White light: hot line + body (+ glow + bloom), clipped to 1.
                gaussian(c[.invHot], c[.hotAmp], into: core)
                gaussian(c[.invCore], c[.coreAmp], into: shade)
                vDSP_vadd(core, 1, shade, 1, white, 1, n)
                if bloom {
                    gaussian(c[.invGlow], c[.glowAmp], into: shade)
                    vDSP_vadd(white, 1, shade, 1, white, 1, n)
                    gaussian(c[.invBloom], c[.bloomAmp], into: shade)
                    vDSP_vadd(white, 1, shade, 1, white, 1, n)
                }
                vDSP_vclip(white, 1, &zero, &one, white, 1, n)
                // Coverage: white over the dark under-glow (light keyboard), faded at the view's edges.
                vDSP_vsmul(c[.edge], 1, &rowEdge, scaled, 1, n)              // scaled = edge (for now)
                if lightBackdrop {
                    gaussian(c[.invDark], c[.darkAmp], into: shade)
                    vDSP_vsmsa(white, 1, &minusOne, &one, alpha, 1, n)       // 1 - white
                    vDSP_vma(shade, 1, alpha, 1, white, 1, alpha, 1, n)      // white + shade·(1 - white)
                    vDSP_vmul(alpha, 1, scaled, 1, alpha, 1, n)
                } else {
                    vDSP_vmul(white, 1, scaled, 1, alpha, 1, n)
                }
                vDSP_vsmul(alpha, 1, &byte, alpha, 1, n)
                vDSP_vclip(alpha, 1, &zero, &byte, alpha, 1, n)
                vDSP_vfixru8(alpha, 1, out + 3, 4, n)
                // Colour: white along the hot line, tinted warm / cool towards the tips and in the bloom.
                vDSP_vsmul(core, 1, &coreGain, k, 1, n)
                vDSP_vclip(k, 1, &zero, &one, k, 1, n)
                vDSP_vsmsa(k, 1, &minus07, &one, k, 1, n)                    // 1 - 0.7·min(1, 1.4·hot)
                vDSP_vmul(k, 1, c[.tintAmount], 1, k, 1, n)
                vDSP_vmul(white, 1, scaled, 1, scaled, 1, n)                  // premultiplied white
                vDSP_vsmul(scaled, 1, &byte, scaled, 1, n)
                for (offset, tint) in tints.enumerated() {
                    vDSP_vmul(k, 1, tint, 1, channel, 1, n)                   // (tint - 1)·k
                    vDSP_vma(channel, 1, scaled, 1, scaled, 1, channel, 1, n) // white·(1 + (tint - 1)·k)
                    vDSP_vclip(channel, 1, &zero, &byte, channel, 1, n)
                    vDSP_vfixru8(channel, 1, out + offset, 4, n)
                }
            }
        }

        guard let provider = CGDataProvider(data: Data(canvas.pixels) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Per-column band parameters: centre line, radii and strengths of each light term, tint, edge fade.
    private static func computeColumns(_ frame: StreakFrame, wobble: StreakWobble?, size: CGSize, scale: CGFloat,
                                       canvas c: StreakCanvas) {
        let width = c.width
        let half = Float(max(0.5, frame.length / 2))
        let cx = Float(frame.centre.x), cy = Float(frame.centre.y)
        let invScale = 1 / Float(scale)
        let viewW = Float(size.width)
        let mag = Float(frame.magnification)
        let shape = frame.shape
        let thick = Float(shape.thickness * frame.thicknessBreath) * mag
        let brightness = Float(shape.brightness * frame.breath)
        let bloomStrength = Float(shape.bloom * frame.breath)
        let gain = Float(shape.wobbleGain)
        let edgeFade = 3 * mag
        let tilt = half * 0.012
        let waveAmp = Float(frame.waveAmplitude) * mag, wavePhase = Float(frame.wavePhase)
        let overhang = 1 + Float(bloomOverhang)
        let lightBackdrop = !frame.dark

        // The ripple, sampled along the band and interpolated per column.
        var ripple = [Float](repeating: 0, count: rippleSamples + 1)
        if let wobble, gain > 0 {
            for s in 0...rippleSamples {
                ripple[s] = Float(wobble.value(at: CGFloat(s) / CGFloat(rippleSamples) * 2 - 1)) * gain
            }
        }

        let invHot = c[.invHot], hotAmp = c[.hotAmp]
        let centre = c[.centre], invCore = c[.invCore], coreAmp = c[.coreAmp], invGlow = c[.invGlow]
        let glowAmp = c[.glowAmp], invBloom = c[.invBloom], bloomAmp = c[.bloomAmp], invDark = c[.invDark]
        let darkAmp = c[.darkAmp], tintAmount = c[.tintAmount], tintR = c[.tintR], tintG = c[.tintG]
        let tintB = c[.tintB], edge = c[.edge]

        for col in 0..<width {
            let x = (Float(col) + 0.5) * invScale
            let u = (x - cx) / half
            let ub = u / overhang
            centre[col] = cy
            invHot[col] = 1
            hotAmp[col] = 0
            invCore[col] = 1
            invGlow[col] = 1
            invBloom[col] = 1
            invDark[col] = 1
            coreAmp[col] = 0
            glowAmp[col] = 0
            bloomAmp[col] = 0
            darkAmp[col] = 0
            tintAmount[col] = 0
            tintR[col] = 0
            tintG[col] = 0
            tintB[col] = 0
            edge[col] = min(1, max(0, min(x, viewW - x) / edgeFade))
            guard abs(ub) < 1, edge[col] > 0 else { continue }

            let u2 = u * u
            let inside = u2 < 1
            // Lens taper (thin points at both ends) and brightness falling off from the centre.
            let env: Float = inside ? pow(1 - u2, 1.2) : 0
            let lateral: Float = inside ? pow(1 - u2, 0.7) : 0
            var r: Float = 0
            if inside {
                let position = (u + 1) / 2 * Float(rippleSamples)
                let i1 = min(rippleSamples - 1, max(0, Int(position)))
                let t = position - Float(i1)
                let p0 = ripple[max(0, i1 - 1)], p1 = ripple[i1], p2 = ripple[i1 + 1]
                let p3 = ripple[min(rippleSamples, i1 + 2)]
                let cubic = 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t
                    + (3 * p1 - p0 - 3 * p2 + p3) * t * t * t)
                r = max(0, cubic)
            }
            let h = max(0.05, thick * env * (1 + 1.0 * r))
            let coreA = brightness * lateral * (1 + 0.35 * r)
            // The white-hot line inside the band, concentrated towards the centre of its length.
            let hotLateral: Float = inside ? pow(1 - u2, 1.6) : 0
            let bloomLateral = pow(1 - ub * ub, 1.6)
            // Centre line: a slight downward tilt to the right, plus the voice-driven wave.
            let wave = waveAmp * sin(u * 5.2 + wavePhase) * (inside ? sqrt(env) : 0)
            centre[col] = cy + tilt * u + wave
            invHot[col] = 1 / max(0.05, min(h * 0.32, 0.5 * mag + h * 0.18))
            hotAmp[col] = brightness * hotLateral * (1 + 0.2 * r)
            invCore[col] = 1 / h
            coreAmp[col] = coreA * 0.62
            if frame.showsBloom {
                invGlow[col] = 1 / (h * 2.4)
                glowAmp[col] = coreA * 0.35
                // Soft cap (tanh, no kink) so the bloom stays inside the bar.
                let bloomCap = 7.5 * mag
                invBloom[col] = 1 / (bloomCap * tanh((1.6 * mag + h * 2) / bloomCap))
                bloomAmp[col] = bloomStrength * bloomLateral
            }
            if lightBackdrop {
                // A soft dark under-glow (or a thin dark edge without bloom) so the white reads on a light bar.
                invDark[col] = 1 / (frame.showsBloom ? 2.2 * mag + h * 1.8 : 0.6 * mag + h * 1.25)
                darkAmp[col] = frame.showsBloom ? 0.34 * bloomLateral : 0.24 * lateral
            }
            // Warm on the left, cool on the right, white at the centre.
            let tint = u < 0 ? warm : cool
            tintAmount[col] = min(1, pow(min(1, abs(u)), 0.8)) * 0.85
            tintR[col] = tint.x - 1
            tintG[col] = tint.y - 1
            tintB[col] = tint.z - 1
        }
    }
}

// MARK: - Streak view

/// The light streak in the dictation bar. Never interactive; draws frames only while active and on screen.
final class DictationStreakView: UIView {
    /// Width the streak keeps at the leading edge while a partial transcript is shown beside it.
    static let compactWidth: CGFloat = 36
    /// Gap kept to the view's sides (the ✕ / ✓ buttons sit just outside it).
    static let edgeInset: CGFloat = 4

    /// Scales thickness and bloom (1 in the bar; previews / snapshots may go bigger).
    var magnification: CGFloat = 1 { didSet { renderFrame() } }
    /// Bitmap scale; defaults to the screen scale, capped at 2 (the light is soft).
    var renderScale: CGFloat?

    private(set) var isActive = true
    private(set) var configuration = StreakConfiguration.current
    /// Smoothed voice intensity (per level sample) and the value shown (followed per frame).
    private(set) var intensity: CGFloat = 0
    private(set) var displayedIntensity: CGFloat = 0
    private(set) var shape = StreakShape.at(intensity: 0)
    /// Streak at the leading edge (partial transcript shown beside it) instead of centred.
    private(set) var isCompact = false
    /// No sound has come yet (`WaitingForSound`): one frame, pale and standing still.
    private(set) var isWaiting = false
    private(set) var wobble = StreakWobble()
    private(set) var lastFrame: StreakFrame?
    /// Time (s) the streak has been animating; drives breathing and the wave.
    private(set) var clock: Double = 0

    private var smoother = StreakLevelSmoother()
    private var levels: [CGFloat] = []
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var placement: (centreX: CGFloat, maxLength: CGFloat)?
    private let canvas = StreakCanvas()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        isOpaque = false
        layer.contentsGravity = .resize
        layer.magnificationFilter = .linear

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: DictationStreakView, _) in
            self.renderFrame()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { displayLink?.invalidate() }

    private var isDark: Bool { traitCollection.userInterfaceStyle == .dark }

    // MARK: Inputs

    /// Called by SwiftUI on every level update.
    func apply(levels newLevels: [CGFloat], compact: Bool, isWaiting waiting: Bool = false,
               configuration config: StreakConfiguration) {
        if waiting != isWaiting {
            isWaiting = waiting
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = waiting ? Float(WaitingForSound.opacity) : 1
            CATransaction.commit()
            if waiting { layer.removeAnimation(forKey: WaitingForSound.animationKey) }
            if !waiting, config.animatesWobble { WaitingForSound.ease(layer) } // not with Reduce Motion
            updateDisplayLink()
            renderFrame()
        }
        if config != configuration {
            configuration = config
            renderFrame()
        }
        if compact != isCompact {
            isCompact = compact
            setNeedsLayout()
        }
        update(levels: newLevels)
    }

    /// Feed the live level history (`KeyboardViewModel.waveformBars`).
    func update(levels newLevels: [CGFloat]) {
        guard isActive, newLevels != levels else { return }
        levels = newLevels
        intensity = smoother.step(toward: StreakLevel.intensity(from: newLevels))
    }

    /// Starts / stops the session. Inactive: hidden, no frames, intensity reset.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        smoother.reset()
        intensity = 0
        displayedIntensity = 0
        shape = .at(intensity: 0)
        levels = []
        isHidden = !active
        updateDisplayLink()
        renderFrame()
    }

    // MARK: Test hooks

    /// A display link is driving frames.
    var isAnimating: Bool { displayLink != nil }

    /// Core of the current frame (tip to tip, centre-line thickness) in view coordinates.
    var bandFrame: CGRect {
        guard let f = lastFrame else { return .zero }
        let h = f.shape.thickness * f.thicknessBreath * f.magnification
        return CGRect(x: f.centre.x - f.length / 2, y: f.centre.y - h, width: f.length, height: 2 * h)
    }

    /// Advances time by `dt` seconds and draws a frame (what the display link does each tick).
    func step(by dt: Double) {
        let dt = max(0, min(dt, 0.1))
        clock += dt
        let follow = 1 - CGFloat(exp(-dt / 0.045))
        displayedIntensity += (intensity - displayedIntensity) * follow
        shape = .at(intensity: displayedIntensity)
        if configuration.animatesWobble {
            wobble.advance(by: dt, speed: shape.speed)
        }
        if let target = targetPlacement() {
            if var p = placement {
                let k = 1 - CGFloat(exp(-dt / 0.08))
                p.centreX += (target.centreX - p.centreX) * k
                p.maxLength += (target.maxLength - p.maxLength) * k
                placement = p
            } else {
                placement = target
            }
        }
        renderFrame()
    }

    // MARK: Layout / lifecycle

    override func layoutSubviews() {
        super.layoutSubviews()
        // Jump on the first layout or without a window; otherwise frames glide to the new placement.
        if placement == nil || window == nil || displayLink == nil { placement = targetPlacement() }
        updateDisplayLink()
        renderFrame()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        lastTimestamp = nil
        updateDisplayLink()
        setNeedsLayout()
    }

    override var isHidden: Bool {
        didSet { if isHidden != oldValue { updateDisplayLink() } }
    }

    // MARK: Private

    private func targetPlacement() -> (centreX: CGFloat, maxLength: CGFloat)? {
        let size = bounds.size
        guard size.width > 4, size.height > 4 else { return nil }
        let overhang = 1 + StreakRenderer.bloomOverhang
        if isCompact {
            let w = min(Self.compactWidth, size.width)
            return (w / 2 + 2, max(4, w - 2) / overhang)
        }
        return (size.width / 2, max(4, size.width - 2 * Self.edgeInset) / overhang)
    }

    private func makeFrame() -> StreakFrame? {
        guard let p = placement ?? targetPlacement() else { return nil }
        var frame = StreakFrame(centre: CGPoint(x: p.centreX, y: bounds.midY),
                                length: p.maxLength * shape.lengthFraction,
                                shape: shape, dark: isDark, showsBloom: configuration.showsBloom,
                                magnification: magnification)
        if isCompact { frame.shape.thickness *= 0.75 }
        let breath = sin(clock * 2 * .pi / 2.6)
        if configuration.breathesBrightness {
            // Most visible in silence; speech takes over.
            frame.breath = 1 + 0.12 * CGFloat(breath) * (1 - 0.6 * displayedIntensity)
        }
        if configuration.animatesWobble {
            frame.thicknessBreath = 1 + 0.12 * CGFloat(sin(clock * 2 * .pi / 2.6 + 0.8))
            frame.waveAmplitude = 0.25 + 1.1 * displayedIntensity
            frame.wavePhase = CGFloat(clock * 2.4)
        }
        return frame
    }

    private func renderFrame() {
        guard isActive, let frame = makeFrame() else { return }
        lastFrame = frame
        let screenScale = window?.screen.scale ?? traitCollection.displayScale
        let scale = renderScale ?? max(1, min(2, screenScale))
        layer.contents = StreakRenderer.render(frame, wobble: configuration.animatesWobble ? wobble : nil,
                                               size: bounds.size, scale: scale, canvas: canvas)
    }

    private func updateDisplayLink() {
        let running = isActive && !isWaiting && !isHidden && window != nil && bounds.width > 4
        if running, displayLink == nil {
            let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick(_:)))
            // Smooth enough for a soft light; never asks the display for more than 60 Hz.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
            lastTimestamp = nil
        } else if !running, let link = displayLink {
            link.invalidate()
            displayLink = nil
            lastTimestamp = nil
        }
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let dt = lastTimestamp.map { now - $0 } ?? link.duration
        lastTimestamp = now
        step(by: dt)
    }
}

/// Breaks the display link → view retain cycle.
private final class DisplayLinkProxy: NSObject {
    weak var view: DictationStreakView?
    init(_ view: DictationStreakView) { self.view = view }

    @objc func tick(_ link: CADisplayLink) {
        guard let view else { link.invalidate(); return }
        view.tick(link)
    }
}

/// SwiftUI wrapper for the streak.
struct LightStreak: UIViewRepresentable {
    let levels: [CGFloat]
    let compact: Bool
    let isWaiting: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool

    func makeUIView(context: Context) -> DictationStreakView {
        DictationStreakView()
    }

    func updateUIView(_ view: DictationStreakView, context: Context) {
        view.apply(levels: levels, compact: compact, isWaiting: isWaiting,
                   configuration: .resolve(reduceMotion: reduceMotion, reduceTransparency: reduceTransparency))
    }
}
