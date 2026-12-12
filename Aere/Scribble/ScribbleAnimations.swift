import SwiftUI

// Scribble motion: the signature "untangle" (hero + working indicator), boil, and page transitions.

// MARK: - Untangle geometry (the app icon, parametrised)

/// The icon's scribble in its native 1024 canvas (y down): three shrinking loops pulled into one straight
/// line that stops at a red cursor. `straighten` 0 → 1 pulls the loops out, starting nearest the cursor, like
/// tugging a thread; `mess` adds the rambling wobble; `spin` turns the coil (working indicator).
enum ScribbleUntangle {
    /// Region of the 1024 canvas that holds the art incl. shadow and the messiest loops.
    static let canvas = CGRect(x: 100, y: 215, width: 750, height: 590)
    static let cursor = CGRect(x: 744, y: 342, width: 56, height: 340)
    static let lineWidth: CGFloat = 50
    static let shadowOffset: CGFloat = 28
    static let midY = 512.0

    static func points(straighten u: Double, mess: Double, seed: Int, spin: Double = 0, boil: Int? = nil) -> [CGPoint] {
        let x0 = 236.0, adv = 21.0, d0 = 214.0, tEnd = 5 * Double.pi
        var points: [CGPoint] = []
        points.reserveCapacity(330)
        var t = 0.0
        while t <= tEnd + 1e-4 {
            let s = t / tEnd
            let local = min(1, max(0, u * 1.8 - (1 - s) * 0.8))
            let pulled = ScribbleEase.smooth(local)
            let m = mess * (1 - pulled)
            var d = d0 * pow(1 - s, 0.55) * (1 - pulled)
            d *= 1 + m * 0.22 * ScribbleNoise.value(t * 0.55, seed: seed)
            let a = t + spin
            var x = x0 + adv * t - d * sin(a) * 0.42 + m * 18 * ScribbleNoise.value(t * 0.8, seed: seed &+ 7)
            var y = midY - d * cos(a) + m * 12 * ScribbleNoise.value(t * 0.9, seed: seed &+ 13)
            if let boil {
                x += 4 * (1 - pulled) * ScribbleNoise.value(t * 1.9, seed: boil &* 31 &+ 5)
                y += 4 * (1 - pulled) * ScribbleNoise.value(t * 2.3, seed: boil &* 37 &+ 9)
            }
            points.append(CGPoint(x: x, y: y))
            t += 0.05
        }
        points.append(CGPoint(x: 724, y: midY))
        return points
    }

    /// Aspect-fit transform from `canvas` into a view of `size`.
    static func fit(_ size: CGSize) -> CGAffineTransform {
        let s = min(size.width / canvas.width, size.height / canvas.height)
        let tx = (size.width - canvas.width * s) / 2 - canvas.minX * s
        let ty = (size.height - canvas.height * s) / 2 - canvas.minY * s
        return CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: tx, ty: ty)
    }
}

/// One frame of the untangle drawing.
struct UntangleFrame: Equatable {
    var straighten = 0.0
    var mess = 0.0
    var seed = 3
    var spin = 0.0
    var boil: Int?
    /// How much of the line the pen has drawn (0…1).
    var drawn = 1.0
    /// 0…1: the straight line splitting into "words".
    var words = 0.0
    var opacity = 1.0
    var cursorOn = true

    /// The app icon itself: the composed static frame (Reduce Motion, previews).
    static let iconPose = UntangleFrame()

    /// Hero loop (8.4 s): the cursor waits; a messy scribble is drawn toward it, boils for a beat, is pulled
    /// straight into the cursor, breaks into words, then fades and a new thought starts.
    static func hero(at time: Double) -> UntangleFrame {
        let cycle = 8.4
        let n = Int(time / cycle)
        let t = time - Double(n) * cycle
        var f = UntangleFrame()
        f.seed = 3 + n * 7
        f.mess = 1
        f.drawn = ScribbleEase.easeOut(ScribbleEase.linear(t, 0.3, 1.5))
        if t > 1.8 && t < 2.5 { f.boil = Int(t * 8) % 3 }
        f.straighten = ScribbleEase.segment(t, 2.5, 1.3)
        f.spin = -0.5 * f.straighten
        f.words = ScribbleEase.easeOut(ScribbleEase.linear(t, 3.95, 0.45))
        f.opacity = 1 - ScribbleEase.segment(t, 7.1, 0.6)
        let typing = t > 0.3 && t < 4.4
        f.cursorOn = typing || Int(time / 0.53) % 2 == 0
        return f
    }

    /// Working indicator: the coil keeps turning and half-untangling, the cursor blinks.
    static func working(at time: Double) -> UntangleFrame {
        var f = UntangleFrame()
        f.spin = time * 2.8
        f.straighten = 0.3 + 0.28 * sin(time * 1.4)
        f.cursorOn = Int(time / 0.53) % 2 == 0
        return f
    }
}

/// The signature animation. `.hero` for onboarding / About; `.working` as a loading indicator.
struct ScribbleUntangleView: View {
    enum Mode { case hero, working }
    var mode: Mode = .hero
    var showsShadow = true

    var body: some View {
        ScribbleTimeline(fps: mode == .hero ? 30 : 24) { clock in
            UntangleCanvas(frame: clock.isStatic ? .iconPose
                           : (mode == .hero ? .hero(at: clock.time) : .working(at: clock.time)),
                           showsShadow: showsShadow, cell: mode == .hero ? 2 : 1)
        }
        .aspectRatio(ScribbleUntangle.canvas.width / ScribbleUntangle.canvas.height, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(mode == .hero ? "A tangled scribble pulled straight into a line of text" : "Working")
        .accessibilityAddTraits(mode == .working ? .updatesFrequently : [])
    }
}

/// Draws one `UntangleFrame` (also usable on its own with a fixed frame).
struct UntangleCanvas: View {
    var frame: UntangleFrame
    var showsShadow = true
    var cell: CGFloat = 2
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let checker = Image(uiImage: ScribbleTexture.checker(ScribbleKit.Swatch.ink.resolved(scheme), cell: cell, scale: displayScale))
        let frame = frame
        let showsShadow = showsShadow
        Canvas { ctx, size in
            let tf = ScribbleUntangle.fit(size)
            let s = tf.a
            var line = Path()
            line.addLines(ScribbleUntangle.points(straighten: frame.straighten, mess: frame.mess, seed: frame.seed,
                                                  spin: frame.spin, boil: frame.boil))
            line = line.applying(tf)
            let drawn = frame.drawn >= 1 ? line : line.trimmedPath(from: 0, to: frame.drawn)
            var style = StrokeStyle(lineWidth: ScribbleUntangle.lineWidth * s, lineCap: .round, lineJoin: .round)
            if frame.words > 0 {
                // Round caps add one line width per dash, so a gap of exactly lineWidth still looks joined.
                let gap = (ScribbleUntangle.lineWidth + 34 * frame.words) * s
                style.dash = [96 * s, gap, 150 * s, gap, 1000 * s]
            }
            let off = ScribbleUntangle.shadowOffset * s
            let shading = GraphicsContext.Shading.tiledImage(checker)
            if frame.drawn > 0 {
                ctx.drawLayer { layer in
                    layer.opacity = frame.opacity
                    if showsShadow { layer.stroke(drawn.offsetBy(dx: off, dy: off), with: shading, style: style) }
                    layer.stroke(drawn, with: .color(ScribbleKit.ink), style: style)
                }
            }
            if frame.cursorOn {
                let cursor = ScribbleUntangle.cursor.applying(tf)
                if showsShadow { ctx.fill(Path(cursor.offsetBy(dx: off, dy: off)), with: shading) }
                ctx.fill(Path(cursor), with: .color(ScribbleKit.accent))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Boil

/// Re-seeds its content a few times a second, like hand-drawn animation "boil". Use sparingly (hero moments).
/// Static (seed offset 0) under Reduce Motion.
struct ScribbleBoil<Content: View>: View {
    var fps: Double = 8
    var variants: Int = 3
    private let content: (Int) -> Content

    init(fps: Double = 8, variants: Int = 3, @ViewBuilder content: @escaping (Int) -> Content) {
        self.fps = fps
        self.variants = variants
        self.content = content
    }

    var body: some View {
        ScribbleTimeline(fps: fps) { clock in
            content(clock.isStatic ? 0 : Int(clock.time * fps) % max(variants, 1))
        }
    }
}

// MARK: - Page transitions

/// "Redraw": the incoming page is painted in with broad marker strokes, row by row, and the same strokes erase
/// the outgoing page underneath — the new page is drawn over the old one. Pair with
/// `withAnimation(.easeInOut(duration: 0.6))`.
struct ScribbleRedrawTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            // Visible = painted-in strokes − the same strokes erasing it on the way out (one view structure for
            // every phase, so SwiftUI can interpolate the progress values).
            .mask {
                ZStack {
                    ScribbleWipeShape(progress: phase == .willAppear ? 0 : 1)
                    ScribbleWipeShape(progress: phase == .didDisappear ? 1 : 0).blendMode(.destinationOut)
                }
                .compositingGroup()
            }
    }
}

/// "Page turn": pages swing on their spine (forward = from the trailing edge).
struct ScribblePageTurnTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .rotation3DEffect(.degrees(phase == .willAppear ? 60 : (phase == .didDisappear ? -60 : 0)),
                              axis: (x: 0, y: 1, z: 0),
                              anchor: phase == .willAppear ? .trailing : .leading, perspective: 0.45)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}

extension Transition where Self == ScribbleRedrawTransition {
    static var scribbleRedraw: ScribbleRedrawTransition { ScribbleRedrawTransition() }
}

extension Transition where Self == ScribblePageTurnTransition {
    static var scribblePageTurn: ScribblePageTurnTransition { ScribblePageTurnTransition() }
}

/// Mask that paints a rect in with zig-zag marker strokes; `progress` 0 = nothing, 1 = everything.
struct ScribbleWipeShape: Shape {
    var progress: Double
    var rows = 5
    var seed = 3

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        if progress >= 0.999 { return Path(rect.insetBy(dx: -60, dy: -60)) }
        if progress <= 0.001 { return Path() }
        let rowHeight = rect.height / CGFloat(rows)
        let lineWidth = rowHeight * 1.45
        var points: [CGPoint] = []
        for i in 0..<rows {
            let y = rect.minY + (CGFloat(i) + 0.5) * rowHeight
            let j1 = ScribblePen.jitter(seed, i * 2) * rowHeight * 0.12
            let j2 = ScribblePen.jitter(seed, i * 2 + 1) * rowHeight * 0.12
            let left = CGPoint(x: rect.minX - lineWidth * 0.2, y: y - rowHeight * 0.18 + j1)
            let right = CGPoint(x: rect.maxX + lineWidth * 0.2, y: y + rowHeight * 0.18 + j2)
            points += i.isMultiple(of: 2) ? [left, right] : [right, left]
        }
        var path = Path()
        path.addLines(points)
        return path.trimmedPath(from: 0, to: progress)
            .strokedPath(StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
    }
}
