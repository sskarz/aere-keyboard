import CoreGraphics
import Foundation
import UIKit

// Pure logic behind the `.scribble` dictation effect (see ScribbleDictationView.swift): palette, deterministic
// noise, the pen model that turns the voice level into a looping ink line, the untangle / words / working
// geometry, phase mapping and the bar layout. No UIKit views here, so all of it is unit-tested.
//
// The visual vocabulary mirrors the app's Scribble kit (Aere/Scribble/, app target only): the
// same swatches, the same seeded value noise (so lines never shimmer between frames), the same rough
// rounded-rect pen loop and the same "untangle" rule (loops nearest the cursor straighten first, like tugging a
// thread). It is re-implemented here because the keyboard extension cannot link the app's files.

// MARK: - Palette

/// Scribble colours, resolved for the keyboard's appearance (light = black marker on warm paper, dark = chalk
/// on slate). Same hex values as `ScribbleKit.Swatch` in the app.
struct ScribbleInkPalette: Equatable {
    var paper: UIColor
    var ink: UIColor
    var inkFaint: UIColor
    var accent: UIColor
    var dots: UIColor

    static func resolve(dark: Bool) -> ScribbleInkPalette {
        dark
            ? ScribbleInkPalette(paper: hex(0x1D1D1B), ink: hex(0xF2F0E8), inkFaint: hex(0x4D4B46),
                                 accent: hex(0xFF6B6B), dots: hex(0x34332F))
            : ScribbleInkPalette(paper: hex(0xFFFDF8), ink: hex(0x151515), inkFaint: hex(0xBDB9AF),
                                 accent: hex(0xC92A2A), dots: hex(0xDDD9CF))
    }

    static func hex(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

enum InkEase {
    static func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
    static func smooth(_ x: Double) -> Double { let x = clamp01(x); return x * x * (3 - 2 * x) }
    static func easeOut(_ x: Double) -> Double { let x = clamp01(x); return 1 - (1 - x) * (1 - x) }
    static func easeIn(_ x: Double) -> Double { let x = clamp01(x); return x * x }
    /// Eased 0…1 progress of a segment starting at `start` lasting `duration`.
    static func segment(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        smooth((t - start) / max(duration, 0.0001))
    }
}

// MARK: - Phases

/// What the dictation session is doing, as far as the ink is concerned.
enum ScribbleInkPhase: Equatable {
    /// No dictation (or another bar is showing): hidden, no frames (after any outro finishes).
    case off
    /// The style / language tray covers the bar mid-recording: hidden but the scribble is kept.
    case paused
    /// Live: the pen scribbles with the voice.
    case recording
    /// ✓ tapped: the scribble untangles into one line that breaks into words at the cursor.
    case transcribing
    /// Cleanup / translation is rewriting the words.
    case processing(translating: Bool)

    var isSession: Bool {
        switch self {
        case .off, .paused: return false
        case .recording, .transcribing, .processing: return true
        }
    }

    /// Maps the keyboard's dictation state to an ink phase.
    static func resolve(state: KeyboardDictationState, trayOpen: Bool, postProcessLabel: String) -> ScribbleInkPhase {
        switch state {
        case .idle, .error: return .off
        case .recording: return trayOpen ? .paused : .recording
        case .transcribing: return .transcribing
        case .cleaningUp: return .processing(translating: postProcessLabel.hasPrefix("Translat"))
        }
    }
}

/// How a finished session leaves the bar.
enum ScribbleInkOutro: Equatable {
    /// The text went in: the words are pulled into the cursor, which blinks once and the note fades.
    case inserted
    /// ✕: a quick zig-zag scribbles the line out, then the note fades.
    case scratched
    /// Anything else (an error, the keyboard going away): a plain fade.
    case vanish

    static let duration: Double = 0.5

    /// `from` is the phase the session was in; `cancelled` says ✕ ended it.
    static func choose(from phase: ScribbleInkPhase, cancelled: Bool) -> ScribbleInkOutro {
        if cancelled { return .scratched }
        switch phase {
        case .transcribing, .processing: return .inserted
        case .recording, .paused, .off: return .vanish
        }
    }
}

// MARK: - Level

/// Voice level → how hard the pen scribbles. Reuses the light streak's gate and lift (`StreakLevel`), then a
/// per-frame follow so loops swell with a syllable and relax gently.
struct ScribbleInkLevel: Equatable {
    private var smoother = StreakLevelSmoother(value: 0, attack: 0.6, release: 0.14)
    /// Smoothed per level sample (~24 Hz).
    private(set) var target: CGFloat = 0
    /// Followed per frame (what the pen uses).
    private(set) var displayed: CGFloat = 0

    /// Feed the engine's level history (`waveformBars`, newest last).
    mutating func update(levels: [CGFloat]) {
        target = smoother.step(toward: StreakLevel.intensity(from: levels))
    }

    /// Follows `target` with time constant `tau` (seconds).
    mutating func follow(dt: Double, tau: Double = 0.06) {
        let k = CGFloat(1 - exp(-max(0, dt) / max(tau, 0.001)))
        displayed += (target - displayed) * k
    }

    mutating func reset() {
        smoother.reset()
        target = 0
        displayed = 0
    }
}

// MARK: - Pen model

/// The pen: a fixed-rate (60 Hz) history of how big a loop it was drawing and where on the loop it was. Old
/// samples scroll left at `speed`, the pen stays just before the cursor. Deterministic for a given sequence of
/// `advance` calls, whatever the frame rate.
///
/// The history is a ring that keeps the newest `capacity` samples. Ink older than that is gone, so the ring must
/// span the whole note: the view sizes it from the widest bar it can be laid out in (`capacity(toCover:)`,
/// `reserveCapacity`), rather than from a fixed width.
struct ScribblePenModel: Equatable {
    static let sampleRate: Double = 60
    /// Starting history (10 s, ≈ 340 pt at the default scroll speed). The view grows it to fit its bar.
    static let defaultCapacity = 600

    /// Samples needed for the ink to reach `span` points behind the pen at `speed` points / s.
    static func capacity(toCover span: CGFloat, speed: CGFloat = ScribbleInkStroke.defaultSpeed) -> Int {
        guard span > 0, speed > 0 else { return 2 }
        return Int((Double(span) / Double(speed) * sampleRate).rounded(.up)) + 2
    }

    struct Sample: Equatable {
        /// Seconds since the session started.
        var time: Double
        /// Loop size 0…1 (scaled by the bar's maximum radius when drawn).
        var amplitude: CGFloat
        /// Angle around the loop (radians).
        var angle: CGFloat
        /// Absolute sample number (noise index: the wobble stays glued to the paper as it scrolls).
        var index: Int
    }

    var seed: Int
    private(set) var time: Double = 0
    private(set) var angle: CGFloat = 0
    private(set) var count = 0
    /// How many samples the history keeps.
    private(set) var capacity: Int
    private var ring: [Sample]
    private var head = 0
    private var stored = 0
    private var accumulator: Double = 0

    private static let blank = Sample(time: 0, amplitude: 0, angle: 0, index: 0)

    init(seed: Int = 7, capacity: Int = defaultCapacity) {
        self.seed = seed
        self.capacity = max(2, capacity)
        ring = Array(repeating: Self.blank, count: self.capacity)
    }

    var sampleCount: Int { stored }

    /// Oldest → newest.
    func sample(_ i: Int) -> Sample {
        ring[(head - stored + i + capacity * 2) % capacity]
    }

    /// Grows the history to keep at least `minimum` samples, keeping every sample already stored (oldest →
    /// newest, same values). Never shrinks: a narrower bar just draws less of it. A no-op when big enough, so it is
    /// cheap to call every frame.
    mutating func reserveCapacity(_ minimum: Int) {
        guard minimum > capacity else { return }
        var grown: [Sample] = []
        grown.reserveCapacity(minimum)
        for i in 0..<stored { grown.append(sample(i)) }
        grown.append(contentsOf: repeatElement(Self.blank, count: minimum - stored))
        ring = grown
        head = stored % minimum
        capacity = minimum
    }

    /// Loop size for a level (0…1): grows with the voice, varies organically from loop to loop, never quite 0
    /// (a resting pen still trembles).
    static func amplitude(level: CGFloat, time: Double, seed: Int) -> CGFloat {
        let l = min(1, max(0, level))
        let variation = 0.7 + 0.6 * (0.5 + 0.5 * InkNoise.value(time * 1.7, seed: seed &+ 3))
        return min(1, 0.035 + CGFloat(pow(Double(l), 0.85) * variation))
    }

    /// Angular speed of the pen (radians / s): loud speech scribbles faster.
    static func angularSpeed(level: CGFloat) -> CGFloat {
        2 * .pi * (1.35 + 1.65 * min(1, max(0, level)))
    }

    mutating func advance(by dt: Double, level: CGFloat) {
        accumulator += max(0, min(dt, 0.25))
        let step = 1 / Self.sampleRate
        while accumulator >= step {
            accumulator -= step
            time += step
            angle = (angle + Self.angularSpeed(level: level) * CGFloat(step)).truncatingRemainder(dividingBy: 2 * .pi * 64)
            ring[head] = Sample(time: time, amplitude: Self.amplitude(level: level, time: time, seed: seed),
                                angle: angle, index: count)
            head = (head + 1) % capacity
            stored = min(capacity, stored + 1)
            count += 1
        }
    }

    mutating func reset() {
        time = 0
        angle = 0
        count = 0
        head = 0
        stored = 0
        accumulator = 0
    }
}

// MARK: - Line geometry

/// Everything one frame of ink needs, as plain numbers.
struct ScribbleInkStroke: Equatable {
    /// Where the line ends (just before the cursor) and its centre line.
    var cursorX: CGFloat
    var midY: CGFloat
    /// Leftmost x worth drawing (the note's inner edge; older ink is faded out there anyway).
    var leftLimit: CGFloat
    /// Largest loop radius (points).
    var maxRadius: CGFloat
    /// Scroll speed of the paper (points / s).
    var speed: CGFloat = defaultSpeed
    static let defaultSpeed: CGFloat = 34
    /// 0 = scribble, 1 = one straight line (untangle).
    var straighten: Double = 0
    /// Extra turn of the loops while untangling (the tug).
    var spin: CGFloat = 0
    /// Boil variant (nil = no boil: Reduce Motion / static frames).
    var boil: Int?
    /// Gap between the pen and the cursor.
    var gap: CGFloat = 4
}

enum ScribbleInkGeometry {
    /// Horizontal squash of a loop (1 = round). Loops still form at speech level because the pen's tangential
    /// speed (radius · ω · squash) exceeds the scroll speed.
    static let loopSquash: CGFloat = 0.95

    /// Older ink relaxes a little (the thought settles behind the pen): amplitude multiplier by age (s).
    static func ageRelax(_ age: Double) -> CGFloat {
        CGFloat(1 - 0.42 * InkEase.smooth((age - 1.2) / 2.6))
    }

    /// Per-point untangle (0 = loop, 1 = straight) for a point at `s` (0 = oldest visible, 1 = at the pen):
    /// loops nearest the cursor pull straight first, like tugging a thread (the app's untangle rule).
    static func pulled(straighten u: Double, at s: Double) -> CGFloat {
        CGFloat(InkEase.smooth(u * 1.8 - (1 - s) * 0.8))
    }

    /// How far left of the note's edge a loop can still reach back into it (points).
    static func loopReach(maxRadius: CGFloat) -> CGFloat { maxRadius * 2.2 + 6 }

    /// Pen history (samples) `line` needs for the ink to run from the pen all the way to the note's left edge.
    static func historyNeeded(for stroke: ScribbleInkStroke) -> Int {
        let span = stroke.cursorX - stroke.gap - stroke.leftLimit + loopReach(maxRadius: stroke.maxRadius)
        return ScribblePenModel.capacity(toCover: span, speed: stroke.speed)
    }

    /// The live / untangling ink line, oldest → newest, appended to `points` (cleared first, capacity kept).
    static func line(_ pen: ScribblePenModel, stroke: ScribbleInkStroke, into points: inout [CGPoint]) {
        points.removeAll(keepingCapacity: true)
        let n = pen.sampleCount
        guard n > 1 else { return }
        let now = pen.time
        // Skip what scrolled past the left edge (with room for a loop reaching back in). Sample times only grow,
        // so the first sample still on the paper is found by bisection: the history can be much longer than
        // what a narrow note shows.
        let reach = Double(loopReach(maxRadius: stroke.maxRadius))
        func onPaper(_ i: Int) -> Bool {
            let age = now - pen.sample(i).time
            return Double(stroke.cursorX - stroke.gap) - age * Double(stroke.speed) >= Double(stroke.leftLimit) - reach
        }
        var first = 0, last = n - 2
        while first < last {
            let mid = (first + last) / 2
            if onPaper(mid) { last = mid } else { first = mid + 1 }
        }
        let span = max(1, n - 1 - first)
        let u = stroke.straighten
        for i in first..<n {
            let sample = pen.sample(i)
            let age = now - sample.time
            let s = Double(i - first) / Double(span)
            let pull = pulled(straighten: u, at: s)
            let r = stroke.maxRadius * sample.amplitude * ageRelax(age) * (1 - pull)
            let a = sample.angle + stroke.spin
            let baseX = stroke.cursorX - stroke.gap - CGFloat(age) * stroke.speed
            let k = Double(sample.index)
            // Loops sit entirely behind the pen ((1 + sin) ≥ 0), so the ink never crosses the cursor.
            var x = baseX - r * loopSquash * (1 + sin(a))
            var y = stroke.midY - r * cos(a)
            // Hand tremor glued to the paper, damped as the line pulls straight (but never perfectly ruled).
            let calm = 1 - 0.6 * pull
            y += CGFloat(InkNoise.wobble(k * 0.045, seed: pen.seed)) * 0.55 * calm
            x += CGFloat(InkNoise.value(k * 0.11, seed: pen.seed &+ 5)) * r * 0.12
            if let boil = stroke.boil {
                x += CGFloat(InkNoise.value(k * 0.19, seed: boil &* 31 &+ 5)) * 0.5 * calm
                y += CGFloat(InkNoise.value(k * 0.23, seed: boil &* 37 &+ 9)) * 0.5 * calm
            }
            points.append(CGPoint(x: x, y: y))
        }
    }

    /// Reduce Motion: a fixed scribble across the ink area whose loops only swell and relax with the voice
    /// (no scrolling, no boil).
    static func calmLine(level: CGFloat, stroke: ScribbleInkStroke, seed: Int, into points: inout [CGPoint]) {
        points.removeAll(keepingCapacity: true)
        let right = stroke.cursorX - stroke.gap, left = stroke.leftLimit + 4
        guard right - left > 4 else { return }
        let n = max(8, Int((right - left) / 1.4))
        let loops = max(1, Double(right - left) / 15)
        for i in 0...n {
            let s = Double(i) / Double(n)
            let a = CGFloat(s * loops * 2 * .pi)
            let amp = ScribblePenModel.amplitude(level: level, time: s * 6, seed: seed)
            let r = stroke.maxRadius * amp * CGFloat(0.55 + 0.45 * s) * (1 - CGFloat(stroke.straighten))
            let x = left + (right - left) * CGFloat(s) - r * loopSquash * (1 + sin(a))
            let y = stroke.midY - r * cos(a) + CGFloat(InkNoise.wobble(Double(i) * 0.05, seed: seed)) * 0.5
            points.append(CGPoint(x: x, y: y))
        }
    }

    /// Word lengths (points) from the cursor backwards, deterministic per seed.
    static func wordLength(_ k: Int, seed: Int) -> CGFloat {
        11 + 19 * CGFloat(abs(InkNoise.hash(k, seed &+ 77)))
    }

    /// Splits a (straight) line into words: each point is shifted left by the gaps opened to its right, and the
    /// path breaks between words. `opening` 0 = one line, 1 = full gaps. `morph` (translation) slides the word
    /// boundaries back and forth; `pullIn` 1 squeezes everything into the cursor (inserted). A sliver of a word
    /// left at the faded tail is dropped (it would read as a stray dot).
    static func words(from points: [CGPoint], cursorX: CGFloat, opening: Double, gap: CGFloat, seed: Int,
                      morph: Double? = nil, pullIn: Double = 0) -> CGPath {
        let path = CGMutablePath()
        guard points.count > 1 else { return path }
        let g = gap * CGFloat(InkEase.clamp01(opening))
        let squeeze = CGFloat(InkEase.easeIn(pullIn))
        func length(_ k: Int) -> CGFloat {
            var len = wordLength(k, seed: seed)
            if let morph { len *= CGFloat(1 + 0.35 * sin(morph * 2.2 + Double(k) * 1.7)) }
            return len
        }
        // Word boundaries run from the cursor leftwards: word k spans [b(k+1), b(k)].
        var minX = CGFloat.greatestFiniteMagnitude
        for p in points where p.x < minX { minX = p.x }
        var cutoff = -CGFloat.greatestFiniteMagnitude
        var b = cursorX, k = 0
        while true {
            let next = b - length(k)
            if minX >= next {
                if k > 0, b - minX < 6 { cutoff = b }
                break
            }
            b = next
            k += 1
        }
        var word = 0
        var nextBoundary = cursorX - length(0)
        var started = false
        // Walk from the pen backwards so word 0 always ends at the cursor.
        for p in points.reversed() {
            if p.x < cutoff { break }
            while p.x < nextBoundary {
                word += 1
                nextBoundary -= length(word)
                if g > 0.01 { started = false }
            }
            var x = p.x - CGFloat(word) * g
            x = cursorX - (cursorX - x) * (1 - squeeze)
            let q = CGPoint(x: x, y: p.y)
            if started { path.addLine(to: q) } else { path.move(to: q); started = true }
        }
        return path
    }

    /// A quick, slanted back-and-forth scribble across a rect (the cancel scribble-out), left → right.
    static func scratch(in rect: CGRect, seed: Int) -> CGPath {
        let path = CGMutablePath()
        guard rect.width > 2 else { return path }
        let spacing: CGFloat = 15
        let lean = rect.height * 0.3
        var x = rect.minX
        var top = true
        var i = 0
        path.move(to: CGPoint(x: x, y: rect.maxY))
        while x < rect.maxX {
            x += spacing / 2
            i += 1
            let j = CGFloat(InkNoise.hash(i, seed))
            let y = top ? rect.minY - abs(j) * 1.5 : rect.maxY + abs(j) * 1.5
            path.addLine(to: CGPoint(x: x + (top ? lean : 0) + j * 1.5, y: y))
            top.toggle()
        }
        return path
    }

    /// A gently wobbly, slightly rising marker stroke from `a` to `b` (the working underline).
    static func underline(from a: CGPoint, to b: CGPoint, seed: Int) -> CGPath {
        let path = CGMutablePath()
        let length = max(1, b.x - a.x)
        let n = max(2, Int(length / 6))
        for i in 0...n {
            let t = CGFloat(i) / CGFloat(n)
            let x = a.x + (b.x - a.x) * t
            let y = a.y + (b.y - a.y) * t + CGFloat(InkNoise.wobble(Double(x / 40), seed: seed)) * 0.8 - sin(.pi * t) * 1.2
            if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }

    // MARK: Rough rounded rect (the note's pen outline)

    /// See `InkPen.perimeterPoint` (shared with the keyboard themes).
    static func perimeterPoint(_ rect: CGRect, radius: CGFloat, at s: CGFloat) -> (CGPoint, CGVector) {
        InkPen.perimeterPoint(rect, radius: radius, at: s)
    }

    /// See `InkPen.roughRect` (shared with the keyboard themes).
    static func roughRect(_ rect: CGRect, radius: CGFloat, seed: Int, wobble: CGFloat = 0.7, outline: Bool) -> CGPath {
        InkPen.roughRect(rect, radius: radius, seed: seed, wobble: wobble, outline: outline)
    }
}

// MARK: - Layout

/// Where the note sits in the suggestion bar in each phase (bar coordinates), matching `KeyboardView`'s
/// recording and progress bars (the same constants the tap layer uses).
enum ScribbleInkLayout {
    /// Room kept at the trailing end for "Transcribing…" / "Cleaning up…" / "Translating…".
    static let progressLabelWidth: CGFloat = 104
    static let progressSpacing: CGFloat = 10

    /// Caption mode (live transcript under the line): the ink line's centre sits this far above the bar's middle.
    static let captionLineOffset: CGFloat = 7

    /// `caption`: the live transcript is written under the line, so the note takes (almost) the bar's full height.
    static func noteRect(for phase: ScribbleInkPhase, barSize: CGSize, sideMargin: CGFloat, caption: Bool = false) -> CGRect {
        let pad = max(6, sideMargin)
        let height = caption ? max(18, min(40, barSize.height - 2)) : max(18, min(38, barSize.height - 8))
        let y = (barSize.height - height) / 2
        switch phase {
        case .processing, .transcribing:
            let x0 = pad + KeyboardView.recordingButtonWidth + progressSpacing
            let x1 = barSize.width - pad - progressLabelWidth - progressSpacing
            return CGRect(x: x0, y: y, width: max(20, x1 - x0), height: height)
        case .recording, .paused, .off:
            let s = KeyboardView.recordingSpacing
            let x0 = pad + KeyboardView.recordingButtonWidth + s + KeyboardView.styleChipWidth + s
            let x1 = barSize.width - pad - KeyboardView.recordingButtonWidth - s - KeyboardView.languageChipWidth - s
            return CGRect(x: x0, y: y, width: max(20, x1 - x0), height: height)
        }
    }
}

// MARK: - Live caption

/// The live transcript as the Scribble note writes it. The recognizer delivers words in bursts (SpeechTranscriber:
/// several words at once, about once a second), which used to pop onto the note all at once. Instead, new
/// characters are inked in from the pen, left to right with a soft leading edge. Writing starts on the very next
/// frame and always catches up within `catchUp` of the latest update, so the text flows onto the note without
/// falling behind the recognizer. Characters already written stay written: when the recognizer revises them they
/// swap in place, and only text beyond them is written on. Pure and time-driven (`t` in seconds, any clock): the
/// view only asks what is visible at a frame's time.
struct LiveCaptionReveal: Equatable {
    /// Any backlog is fully written within this long of the update that brought it.
    static let catchUp: Double = 0.16
    /// Slowest writing speed, characters per second (a short word still writes on in about 0.1 s).
    static let minimumRate: Double = 55
    /// Width of the soft leading edge, in characters.
    static let edge: Double = 2.5

    /// Characters in the current text.
    private(set) var count = 0
    /// Characters before this index are fully written.
    private(set) var settled = 0
    /// The leading edge's position at `anchorTime`, in characters.
    private(set) var anchor: Double = 0
    private(set) var anchorTime: Double = 0
    /// Characters per second the edge moves at after `anchorTime`.
    private(set) var rate: Double = minimumRate

    /// Text that shows at once (Reduce Motion).
    static func written(count: Int) -> LiveCaptionReveal {
        var reveal = LiveCaptionReveal()
        reveal.count = max(0, count)
        reveal.settled = reveal.count
        reveal.anchor = Double(reveal.count) + edge
        return reveal
    }

    /// The leading edge at `t`, in characters (`count + edge` once everything is written).
    func edgePosition(at t: Double) -> Double {
        min(Double(count) + Self.edge, anchor + rate * max(0, t - anchorTime))
    }

    func isComplete(at t: Double) -> Bool { edgePosition(at: t) >= Double(count) + Self.edge }

    /// How many leading characters have started to appear at `t`.
    func visibleCount(at t: Double) -> Int {
        max(settled, min(count, Int(edgePosition(at: t).rounded(.up))))
    }

    /// 0…1 opacity of character `index` at `t`.
    func opacity(ofCharacter index: Int, at t: Double) -> Double {
        if index < settled { return 1 }
        guard index >= 0, index < count else { return 0 }
        return InkEase.clamp01((edgePosition(at: t) - Double(index)) / Self.edge)
    }

    /// The text now has `newCount` characters (at `t`).
    mutating func retarget(count newCount: Int, at t: Double) {
        let newCount = max(0, newCount)
        guard newCount != count else { return }
        var position = edgePosition(at: t)
        var settledNow = max(settled, min(count, Int((position - Self.edge).rounded(.down)) + 1))
        if position > Double(count) {
            // The old text was finishing its fade: it counts as written, and the new text starts from its end
            // (not from the edge's overshoot, which would pop the first new characters in).
            settledNow = count
            position = Double(count)
        }
        count = newCount
        settled = min(settledNow, count)
        anchor = min(position, Double(count))
        anchorTime = t
        rate = max(Self.minimumRate, (Double(count) + Self.edge - anchor) / Self.catchUp)
    }

    /// Enough of a transcript's end to fill an iPhone-width caption (~630 pt of typical text). Wider bars pass more
    /// (`ScribbleLiveCaption.maxCharacters(forWidth:)`).
    static let defaultTailCharacters = 160

    /// The end of a long transcript, which is all the one-line caption shows (it truncates at the head anyway),
    /// cut at a word boundary. `offset` is where the tail starts in `text`, to shift reveal indices by.
    static func displayTail(of text: String, maxCharacters: Int = defaultTailCharacters) -> (tail: Substring, offset: Int) {
        let total = text.count
        guard total > maxCharacters else { return (text[...], 0) }
        var start = text.index(text.endIndex, offsetBy: -maxCharacters)
        if let space = text[start...].firstIndex(of: " "), text.distance(from: space, to: text.endIndex) > maxCharacters / 2 {
            start = text.index(after: space)
        }
        return (text[start...], total - text.distance(from: start, to: text.endIndex))
    }
}
