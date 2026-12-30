import SwiftUI

/// Aere's mark for Fix ("fix my writing"), drawn with the pen, in place of the ✨ emoji / SF "sparkles". Compiled into
/// the app and the keyboard, so the keyboard's Fix chip, the "Fix it" lesson (its demo chip and its round header
/// icon) and the Privacy row draw the same mark. Stroke it with the label's ink (about 1.4 pt at chip size).
///
/// Three designs; `chosen` picks the one shown everywhere (swapping is that one line). The owner picked `loop`
/// (2026-11-26); the others are in build/demos/scribble/fix-icon-options-v2.png.
/// - `loop`: a proofreader's loop-de-loop squiggle, like an editor marking a fix on paper.
/// - `nib`: a pen nib with a small tick beside it.
/// - `neatened`: a scribbled squiggle above a clean underline (messy → neat).
struct AereFixMark: Shape {
    enum Design: String, CaseIterable {
        case loop, nib, neatened
    }

    static let chosen: Design = .loop

    /// Reviews only: draws another design everywhere without changing `chosen` (the comparison renders set it).
    nonisolated(unsafe) static var reviewOverride: Design?
    static var current: Design { reviewOverride ?? chosen }

    /// The name that stands for this mark where the app takes an SF Symbol name (`ScribbleIconTile`).
    static let symbolName = "aere.fix"

    var design: Design = AereFixMark.current
    var seed: Int = 29

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        return Path(Self.cached(design, side: side, seed: seed)).offsetBy(dx: origin.x, dy: origin.y)
    }

    // MARK: Cache

    nonisolated(unsafe) private static var paths: [String: CGPath] = [:]
    private static let lock = NSLock()

    /// Built once per design, size and seed (SwiftUI asks for the path on every render).
    static func cached(_ design: Design, side: CGFloat, seed: Int) -> CGPath {
        let key = "\(design.rawValue)-\(Int((side * 8).rounded()))-\(seed)"
        lock.lock()
        if let path = paths[key] { lock.unlock(); return path }
        lock.unlock()
        var pen = Pen(side: side, seed: seed)
        switch design {
        case .loop: pen.loop()
        case .nib: pen.nib()
        case .neatened: pen.neatened()
        }
        let path = pen.path.cgPath
        lock.lock()
        if paths.count > 64 { paths.removeAll() }
        paths[key] = path
        lock.unlock()
        return path
    }

    // MARK: Drawing

    /// Draws in a unit square scaled to `side`; lines bow and wobble a little, deterministically per seed.
    private struct Pen {
        let side: CGFloat
        let seed: Int
        var path = Path()
        private var n = 0

        init(side: CGFloat, seed: Int) {
            self.side = side
            self.seed = seed
        }

        private func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * side, y: y * side) }
        private func j(_ salt: Int) -> CGFloat { CGFloat(AereFixMark.hash(salt, seed)) * 0.018 }

        /// A hand line: a slight bow and a wobble at its middle.
        mutating func line(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat), bow: CGFloat = 0.03) {
            n += 1
            let dx = b.0 - a.0, dy = b.1 - a.1
            let len = max(0.001, hypot(dx, dy))
            let k = bow + j(n)
            let mid = (a.0 + dx / 2 - dy / len * k, a.1 + dy / 2 + dx / len * k)
            path.move(to: p(a.0 + j(n + 40), a.1 + j(n + 50)))
            path.addQuadCurve(to: p(b.0 + j(n + 60), b.1 + j(n + 70)), control: p(mid.0, mid.1))
        }

        mutating func move(_ x: CGFloat, _ y: CGFloat) { path.move(to: p(x, y)) }
        mutating func quad(_ x: CGFloat, _ y: CGFloat, ctrl cx: CGFloat, _ cy: CGFloat) {
            n += 1
            path.addQuadCurve(to: p(x + j(n), y + j(n + 9)), control: p(cx, cy))
        }

        /// A loop-de-loop squiggle across the box: the editor's mark for "fix this".
        mutating func loop() {
            move(0.06, 0.68)
            quad(0.42, 0.6, ctrl: 0.22, 0.8)
            quad(0.5, 0.2, ctrl: 0.66, 0.4)
            quad(0.38, 0.48, ctrl: 0.26, 0.2)
            quad(0.94, 0.56, ctrl: 0.54, 0.76)
        }

        /// A pen nib (point down-left) with a small tick beside it.
        mutating func nib() {
            // The nib: a shield from its shoulders to the point, a slit and its breather hole.
            move(0.14, 0.42)
            quad(0.3, 0.9, ctrl: 0.12, 0.7)
            quad(0.46, 0.42, ctrl: 0.48, 0.7)
            quad(0.14, 0.42, ctrl: 0.3, 0.3)
            line((0.3, 0.88), (0.3, 0.6), bow: 0)
            path.addEllipse(in: CGRect(origin: p(0.275, 0.53), size: CGSize(width: 0.05 * side, height: 0.05 * side)))
            // The tick.
            line((0.56, 0.56), (0.68, 0.72), bow: 0.01)
            line((0.68, 0.72), (0.92, 0.3), bow: 0.03)
        }

        /// A scribble above a clean line: messy → neat.
        mutating func neatened() {
            move(0.1, 0.4)
            quad(0.28, 0.4, ctrl: 0.18, 0.12)
            quad(0.44, 0.38, ctrl: 0.36, 0.66)
            quad(0.62, 0.36, ctrl: 0.54, 0.1)
            quad(0.78, 0.36, ctrl: 0.7, 0.64)
            quad(0.9, 0.26, ctrl: 0.86, 0.2)
            line((0.1, 0.78), (0.9, 0.76), bow: 0.005)
        }
    }

    /// Seeded hash in -1...1 (the pen's noise mixer, kept here so the app and the keyboard share it).
    static func hash(_ n: Int, _ seed: Int) -> Double {
        var x = UInt64(bitPattern: Int64(n)) &* 0x9E37_79B9_7F4A_7C15
        x ^= UInt64(bitPattern: Int64(seed)) &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 30; x = x &* 0xBF58_476D_1CE4_E5B9
        x ^= x >> 27; x = x &* 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / Double(UInt64(1) << 53) * 2 - 1
    }
}

/// The same loop-de-loop as a clean curve, for the keyboard's looks that aren't drawn by hand.
struct AereFixMarkClean: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let steps = 28
        let points = (0...steps).map { i -> CGPoint in
            let t = (Double(i) / Double(steps) * 2 - 1) * Double.pi
            return CGPoint(x: rect.midX + side * CGFloat(0.14 * t - 0.3 * sin(t)),
                           y: rect.midY + side * CGFloat(0.02 - 0.25 * cos(t)))
        }
        var path = Path()
        path.addLines(points)
        return path
    }
}
