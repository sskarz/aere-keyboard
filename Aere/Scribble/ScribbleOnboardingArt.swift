import SwiftUI

// One illustration per onboarding step, drawn in ink that draws itself on. They tell one story:
// messy spoken thoughts → tidy text, done on this iPhone. No keyboard imagery.
//
//   welcome      the untangle hero: a rambling scribble pulled straight into a line of text at the cursor
//   addKeyboard  a hand-drawn settings card: the red loop points at a switch, both switches get scribbled on
//   fullAccess   a permission slip: microphone ✓, settings ✓, cloud ✗ (crossed out in red)
//   dictation    a phone with a microphone inside; sound waves stay inside the phone and turn into writing
//   tryIt        "um, so like, meet at six?" → fillers scribbled out → "Meet at six?" typed at the cursor
//
// Art is decorative (one accessibility label each); the step's title and text carry the meaning.

struct ScribbleOnboardingArt: View {
    enum Step: Int, CaseIterable, Identifiable {
        case welcome, addKeyboard, fullAccess, dictation, tryIt
        var id: Int { rawValue }

        var accessibilityLabel: String {
            switch self {
            case .welcome: "A tangled scribble pulled straight into a line of text"
            case .addKeyboard: "A settings list with two switches being turned on"
            case .fullAccess: "A checklist: microphone and settings ticked, cloud crossed out"
            case .dictation: "A microphone inside a phone, its sound turning into writing"
            case .tryIt: "Filler words crossed out, leaving a clean sentence"
            }
        }
    }

    var step: Step
    var height: CGFloat = 200

    var body: some View {
        Group {
            switch step {
            case .welcome:
                ScribbleUntangleView(mode: .hero)
            case .addKeyboard:
                ScribbleTimeline(fps: 30, duration: 2.7) { clock in
                    ScribbleArtCanvas(time: clock.time, draw: ScribbleArt.settings)
                }
            case .fullAccess:
                ScribbleTimeline(fps: 30, duration: 2.8) { clock in
                    ScribbleArtCanvas(time: clock.time, draw: ScribbleArt.permissionSlip)
                }
            case .dictation:
                ScribbleTimeline(fps: 30) { clock in
                    ScribbleArtCanvas(time: clock.isStatic ? 2.55 : clock.time, draw: ScribbleArt.dictation)
                }
            case .tryIt:
                ScribbleTimeline(fps: 30, duration: 3.3, holdFPS: 4) { clock in
                    ScribbleArtCanvas(time: clock.time, draw: ScribbleArt.tryIt)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(step.accessibilityLabel)
        .accessibilityAddTraits(.isImage)
    }
}

// MARK: - Canvas plumbing

/// Draws a 320×200 design-space sketch, aspect-fit and centred.
struct ScribbleArtCanvas: View {
    static let designSize = CGSize(width: 320, height: 200)
    var time: Double
    var draw: (ScribbleSketch, Double) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let checker = Image(uiImage: ScribbleTexture.checker(ScribbleKit.Swatch.ink.resolved(scheme), cell: 1.5, scale: displayScale))
        let time = time
        let draw = draw
        Canvas { ctx, size in
            let s = min(size.width / Self.designSize.width, size.height / Self.designSize.height)
            var c = ctx
            c.translateBy(x: (size.width - Self.designSize.width * s) / 2, y: (size.height - Self.designSize.height * s) / 2)
            c.scaleBy(x: s, y: s)
            draw(ScribbleSketch(ctx: c, checker: .tiledImage(checker, scale: 1 / s)), time)
        }
        // Text resolved inside the canvas must keep its own font (see ScribbleKit's fontDesign note).
        .fontDesign(nil)
        .accessibilityHidden(true)
    }
}

/// Thin drawing helper over GraphicsContext with the Scribble vocabulary.
struct ScribbleSketch {
    var ctx: GraphicsContext
    var checker: GraphicsContext.Shading

    func stroke(_ path: Path, _ width: CGFloat = 2.2, _ color: Color = ScribbleKit.ink, progress: Double = 1) {
        guard progress > 0.001 else { return }
        let p = progress >= 1 ? path : path.trimmedPath(from: 0, to: progress)
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    func fill(_ path: Path, _ color: Color) { ctx.fill(path, with: .color(color)) }

    func shadow(_ path: Path, offset: CGFloat = 5) { ctx.fill(path.offsetBy(dx: offset, dy: offset), with: checker) }

    func layer(opacity: Double, _ body: (ScribbleSketch) -> Void) {
        guard opacity > 0.001 else { return }
        ctx.drawLayer { layer in
            layer.opacity = opacity
            body(ScribbleSketch(ctx: layer, checker: checker))
        }
    }

    func clipped(to path: Path) -> ScribbleSketch {
        var c = ctx
        c.clip(to: path)
        return ScribbleSketch(ctx: c, checker: checker)
    }

    func rotated(_ degrees: Double, around center: CGPoint) -> ScribbleSketch {
        var c = ctx
        c.translateBy(x: center.x, y: center.y)
        c.rotate(by: .degrees(degrees))
        c.translateBy(x: -center.x, y: -center.y)
        return ScribbleSketch(ctx: c, checker: checker)
    }

    func symbol(_ name: String, at point: CGPoint, size: CGFloat, color: Color = ScribbleKit.ink, opacity: Double = 1) {
        guard opacity > 0.001 else { return }
        ctx.draw(Text(Image(systemName: name)).font(.system(size: size, weight: .semibold)).foregroundStyle(color.opacity(opacity)),
                 at: point, anchor: .center)
    }

    /// A rough card: checker shadow + fill fade in, then the outline draws on.
    func card(_ rect: CGRect, radius: CGFloat, seed: Int, appear: Double, draw: Double, shadowOffset: CGFloat = 5) {
        let fillPath = ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, outline: false)
        layer(opacity: appear) { k in
            k.shadow(fillPath, offset: shadowOffset)
            k.fill(fillPath, ScribbleKit.card)
        }
        stroke(ScribblePen.roughRoundedRect(rect, radius: radius, seed: seed, outline: true), 2, progress: draw)
    }

    /// A hand-drawn switch, `on` 0…1.
    func toggle(_ rect: CGRect, on: Double, appear: Double, seed: Int) {
        guard appear > 0.001 else { return }
        layer(opacity: appear) { k in
            let r = rect.height / 2
            let track = ScribblePen.roughRoundedRect(rect, radius: r, seed: seed, wobble: 0.6, outline: false)
            k.fill(track, ScribbleKit.card)
            k.clipped(to: track).stroke(ScribblePen.zigzag(in: rect, spacing: 5, seed: seed, slant: 0.5), 3,
                                        ScribbleKit.accent, progress: on)
            k.stroke(ScribblePen.roughRoundedRect(rect, radius: r, seed: seed, wobble: 0.6, outline: true), 1.7)
            let knob = rect.height - 8
            let x = rect.minX + 4 + (rect.width - 8 - knob) * on
            let blob = ScribbleBlob(seed: seed).path(in: CGRect(x: x, y: rect.midY - knob / 2, width: knob, height: knob))
            k.fill(blob, on > 0.5 ? ScribbleKit.card : ScribbleKit.ink)
            k.stroke(blob, 1.5)
        }
    }
}

// MARK: - The drawings (320×200 design space)

enum ScribbleArt {
    private static func seg(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        ScribbleEase.segment(t, start, duration)
    }

    private static func pen(_ t: Double, _ start: Double, _ duration: Double) -> Double {
        ScribbleEase.easeOut(ScribbleEase.linear(t, start, duration))
    }

    private static func line(_ a: CGPoint, _ b: CGPoint, seed: Int, wobble: CGFloat = 0.6, bow: CGFloat = 0) -> Path {
        ScribblePen.curve(through: ScribblePen.linePoints(from: a, to: b, seed: seed, wobble: wobble, wavelength: 50, bow: bow, step: 8))
    }

    // Step 2 — Add the keyboard: a settings card; the red loop marks the switch, then both switches go on.
    static func settings(_ k: ScribbleSketch, _ t: Double) {
        let card = CGRect(x: 46, y: 24, width: 228, height: 150)
        k.card(card, radius: 14, seed: 21, appear: min(1, t / 0.35), draw: pen(t, 0, 0.8))
        let rows: [CGFloat] = [49, 99, 149]
        for (i, y) in [74.0, 124.0].enumerated() {
            k.stroke(line(CGPoint(x: 62, y: y), CGPoint(x: 258, y: y), seed: 30 + i), 1.1, ScribbleKit.inkFaint,
                     progress: pen(t, 0.45 + 0.1 * Double(i), 0.4))
        }
        let symbols = ["gearshape.fill", "character.cursor.ibeam", "lock.open.fill"]
        let lengths: [CGFloat] = [84, 70, 96]
        for i in 0..<3 {
            let y = rows[i]
            let appear = seg(t, 0.3 + 0.15 * Double(i), 0.45)
            k.stroke(ScribblePen.loop(in: CGRect(x: 60, y: y - 12, width: 24, height: 24), seed: 50 + i, extraTurn: 0.1),
                     1.4, progress: appear)
            k.symbol(symbols[i], at: CGPoint(x: 72, y: y), size: 10.5, opacity: appear)
            let word = ScribblePen.cursive(from: 96, to: 96 + lengths[i], midY: y, height: 10, seed: 60 + i)
            k.stroke(ScribblePen.curve(through: word), 1.6, progress: ScribbleEase.linear(t, 0.45 + 0.15 * Double(i), 0.6))
        }
        k.stroke(ScribbleChevronShape(seed: 3).path(in: CGRect(x: 248, y: 44, width: 5, height: 10)), 1.8,
                 ScribbleKit.inkSecondary, progress: pen(t, 0.85, 0.2))
        k.toggle(CGRect(x: 212, y: 88, width: 42, height: 22), on: seg(t, 1.55, 0.35), appear: seg(t, 0.8, 0.3), seed: 71)
        k.toggle(CGRect(x: 212, y: 138, width: 42, height: 22), on: seg(t, 2.1, 0.35), appear: seg(t, 0.9, 0.3), seed: 72)
        k.stroke(ScribblePen.loop(in: CGRect(x: 199, y: 79, width: 68, height: 40), seed: 80), 2.3, ScribbleKit.accent,
                 progress: pen(t, 1.05, 0.45))
    }

    // Step 3 — Full Access: a permission slip. Microphone ✓, settings ✓, cloud ✗.
    static func permissionSlip(_ k: ScribbleSketch, _ t: Double) {
        let slip = k.rotated(-2.5, around: CGPoint(x: 160, y: 100))
        slip.card(CGRect(x: 66, y: 14, width: 188, height: 172), radius: 8, seed: 90, appear: min(1, t / 0.35), draw: pen(t, 0, 0.8))
        let header = ScribblePen.cursive(from: 86, to: 176, midY: 40, height: 11, seed: 91)
        slip.stroke(ScribblePen.curve(through: header), 2, progress: ScribbleEase.linear(t, 0.3, 0.55))
        slip.stroke(line(CGPoint(x: 86, y: 54), CGPoint(x: 234, y: 54), seed: 92), 1.1, ScribbleKit.inkFaint, progress: pen(t, 0.5, 0.35))
        let ys: [CGFloat] = [82, 118, 154]
        let symbols = ["mic.fill", "slider.horizontal.3", "icloud"]
        let lengths: [CGFloat] = [76, 60, 66]
        for i in 0..<3 {
            let y = ys[i]
            let box = CGRect(x: 86, y: y - 9, width: 18, height: 18)
            slip.stroke(ScribblePen.roughRoundedRect(box, radius: 3, seed: 93 + i, wobble: 0.5, outline: true), 1.6,
                        progress: pen(t, 0.5 + 0.12 * Double(i), 0.35))
            slip.symbol(symbols[i], at: CGPoint(x: 124, y: y), size: 13, opacity: seg(t, 0.6 + 0.12 * Double(i), 0.3))
            let word = ScribblePen.cursive(from: 142, to: 142 + lengths[i], midY: y, height: 9, seed: 96 + i)
            slip.stroke(ScribblePen.curve(through: word), 1.5, progress: ScribbleEase.linear(t, 0.65 + 0.12 * Double(i), 0.5))
        }
        slip.stroke(ScribblePen.checkmark(in: CGRect(x: 88, y: ys[0] - 15, width: 20, height: 20), seed: 4), 2.6,
                    progress: pen(t, 1.3, 0.3))
        slip.stroke(ScribblePen.checkmark(in: CGRect(x: 88, y: ys[1] - 15, width: 20, height: 20), seed: 5), 2.6,
                    progress: pen(t, 1.65, 0.3))
        slip.stroke(ScribblePen.cross(in: CGRect(x: 88, y: ys[2] - 7, width: 14, height: 14), seed: 6), 2.4, ScribbleKit.accent,
                    progress: pen(t, 2.0, 0.35))
        slip.stroke(line(CGPoint(x: 112, y: ys[2] + 1), CGPoint(x: 214, y: ys[2] - 2), seed: 7, wobble: 0.8, bow: 1.5), 2.2,
                    ScribbleKit.accent, progress: pen(t, 2.35, 0.35))
    }

    // Step 4 — Dictation: a microphone inside a phone; the sound stays inside and turns into writing.
    static func dictation(_ k: ScribbleSketch, _ t: Double) {
        let phone = CGRect(x: 114, y: 10, width: 92, height: 180)
        let inner = ScribblePen.roughRoundedRect(phone, radius: 20, seed: 110, outline: false)
        k.shadow(inner)
        k.fill(inner, ScribbleKit.card)
        k.stroke(ScribblePen.roughRoundedRect(phone, radius: 20, seed: 110, outline: true), 2.2)
        k.stroke(line(CGPoint(x: 150, y: 22), CGPoint(x: 170, y: 22), seed: 111), 2)

        // Recording dot.
        let pulse = 0.55 + 0.45 * (0.5 + 0.5 * cos(t * 4))
        k.fill(Path(ellipseIn: CGRect(x: 157, y: 31, width: 6, height: 6)), ScribbleKit.accent.opacity(pulse))

        // Sound waves, clipped to the phone.
        let clip = k.clipped(to: inner)
        let center = CGPoint(x: 160, y: 72)
        for i in 0..<2 {
            let p = (t / 1.7 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
            let radius = 24 + 26 * p
            let alpha = (1 - p) * min(1, p * 5)
            for side in [0.0, Double.pi] {
                var points: [CGPoint] = []
                for j in 0...14 {
                    let a = side - 0.62 + 1.24 * Double(j) / 14
                    let r = radius * (1 + ScribbleNoise.value(a * 2 + Double(i), seed: 120 + j % 3) * 0.02)
                    points.append(CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a)))
                }
                clip.stroke(ScribblePen.curve(through: points), 2, ScribbleKit.ink.opacity(alpha))
            }
        }

        // Microphone.
        k.fill(ScribblePen.roughRoundedRect(CGRect(x: 149, y: 50, width: 22, height: 40), radius: 11, seed: 112, outline: false),
               ScribbleKit.card)
        k.stroke(ScribblePen.roughRoundedRect(CGRect(x: 149, y: 50, width: 22, height: 40), radius: 11, seed: 112,
                                              wobble: 0.6, outline: true), 2.2)
        k.stroke(line(CGPoint(x: 154, y: 63), CGPoint(x: 166, y: 63), seed: 113), 1.3)
        k.stroke(line(CGPoint(x: 154, y: 70), CGPoint(x: 166, y: 70), seed: 114), 1.3)
        k.stroke(ScribblePen.curve(through: [CGPoint(x: 140, y: 74), CGPoint(x: 142, y: 89), CGPoint(x: 160, y: 99),
                                             CGPoint(x: 178, y: 89), CGPoint(x: 180, y: 74)]), 2.2)
        k.stroke(line(CGPoint(x: 160, y: 99), CGPoint(x: 160, y: 111), seed: 115), 2.2)
        k.stroke(line(CGPoint(x: 149, y: 112), CGPoint(x: 171, y: 112), seed: 116), 2.2)

        // Writing appears under it, cursor at the pen.
        let cycle = 4.2
        let c = t.truncatingRemainder(dividingBy: cycle)
        let fade = 1 - seg(c, 3.6, 0.5)
        let line1 = ScribblePen.cursive(from: 132, to: 188, midY: 140, height: 8, seed: 117)
        let line2 = ScribblePen.cursive(from: 132, to: 168, midY: 160, height: 8, seed: 118)
        let p1 = ScribbleEase.linear(c, 0.3, 1.3), p2 = ScribbleEase.linear(c, 1.65, 0.9)
        k.layer(opacity: fade) { k in
            k.stroke(ScribblePen.curve(through: line1), 1.5, progress: p1)
            k.stroke(ScribblePen.curve(through: line2), 1.5, progress: p2)
        }
        let cursor: CGPoint = p1 < 1 ? CGPoint(x: 132 + 58 * p1, y: 140) : CGPoint(x: 132 + 39 * p2, y: 160)
        let blinkOn = (c > 0.3 && c < 2.6) || Int(t / 0.53) % 2 == 0
        if blinkOn {
            k.fill(Path(roundedRect: CGRect(x: cursor.x + 2, y: cursor.y - 8, width: 2.6, height: 16), cornerRadius: 0.8),
                   ScribbleKit.accent)
        }
    }

    // Step 5 — Try it: spoken words with fillers → fillers scribbled out → clean text typed at the cursor.
    static func tryIt(_ k: ScribbleSketch, _ t: Double) {
        let bubble = CGRect(x: 18, y: 12, width: 284, height: 70)
        k.card(bubble, radius: 24, seed: 130, appear: min(1, t / 0.3), draw: pen(t, 0, 0.6), shadowOffset: 4)
        let tailCover = Path { p in
            p.move(to: CGPoint(x: 60, y: 77)); p.addLine(to: CGPoint(x: 50, y: 99)); p.addLine(to: CGPoint(x: 92, y: 77))
            p.closeSubpath()
        }
        if t > 0.45 {
            k.fill(tailCover, ScribbleKit.card)
            k.stroke(ScribblePen.curve(through: [CGPoint(x: 62, y: 82), CGPoint(x: 56, y: 92), CGPoint(x: 50, y: 99)]), 2,
                     progress: pen(t, 0.45, 0.12))
            k.stroke(ScribblePen.curve(through: [CGPoint(x: 50, y: 99), CGPoint(x: 70, y: 90), CGPoint(x: 88, y: 82)]), 2,
                     progress: pen(t, 0.55, 0.12))
        }

        let words = ["um,", "so", "like,", "meet", "at", "six?"]
        let font = ScribbleKit.handFont(fixed: 21)
        let resolved = words.map { k.ctx.resolve(Text($0).font(font).foregroundStyle(ScribbleKit.ink)) }
        let widths = resolved.map { $0.measure(in: CGSize(width: 400, height: 100)).width }
        let space: CGFloat = 7
        var x = 160 - (widths.reduce(0, +) + space * CGFloat(words.count - 1)) / 2
        let y: CGFloat = 46
        for i in words.indices {
            let appear = seg(t, 0.35 + 0.07 * Double(i), 0.25)
            let struck = i < 3 ? pen(t, 0.95 + 0.3 * Double(i), 0.28) : 0
            k.layer(opacity: appear * (1 - 0.6 * struck)) { k in
                k.ctx.draw(resolved[i], at: CGPoint(x: x, y: y), anchor: .leading)
            }
            if i < 3 {
                let r = CGRect(x: x - 3, y: y - 4, width: widths[i] + 6, height: 7)
                k.stroke(ScribblePen.zigzag(in: r, spacing: 11, seed: 140 + i, slant: 0.9), 1.7, ScribbleKit.accent, progress: struck)
            }
            x += widths[i] + space
        }

        k.stroke(ScribblePen.arrow(from: CGPoint(x: 160, y: 94), to: CGPoint(x: 160, y: 128), bend: 7, head: 8, seed: 150), 2,
                 progress: pen(t, 1.95, 0.35))

        let clean = "Meet at six?"
        let cleanFont = Font.system(size: 24, weight: .semibold, design: .rounded)
        let full = k.ctx.resolve(Text(clean).font(cleanFont)).measure(in: CGSize(width: 400, height: 100)).width
        let typed = Int((ScribbleEase.linear(t, 2.35, 0.8) * Double(clean.count)).rounded(.down))
        let prefix = String(clean.prefix(typed))
        let startX = 160 - full / 2
        let baseY: CGFloat = 154
        let shown = k.ctx.resolve(Text(prefix).font(cleanFont).foregroundStyle(ScribbleKit.ink))
        let shownWidth = prefix.isEmpty ? 0 : shown.measure(in: CGSize(width: 400, height: 100)).width
        if !prefix.isEmpty { k.ctx.draw(shown, at: CGPoint(x: startX, y: baseY), anchor: .leading) }
        k.stroke(line(CGPoint(x: 66, y: 176), CGPoint(x: 254, y: 176), seed: 151), 1.2, ScribbleKit.inkFaint, progress: pen(t, 2.2, 0.4))
        let blinkOn = t < 3.2 || Int(t / 0.53) % 2 == 0
        if t > 2.2 && blinkOn {
            k.fill(Path(roundedRect: CGRect(x: startX + shownWidth + 2, y: baseY - 14, width: 3, height: 28), cornerRadius: 1),
                   ScribbleKit.accent)
        }
    }
}
