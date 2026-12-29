import os
import QuartzCore
import UIKit

// The Glass Drop and Glass Ribbon swipe trails: a few of the system's clear glass capsules in one glass container, which
// melts them into one piece. `GlassTrailPath` says where the capsules lie at a moment; `GlassSwipeTrailView` moves them there.

// MARK: - Geometry

/// The recent part of a swipe, and the capsules that cover it. Everything is worked out from the clock, so a late frame
/// shows what an early one would have.
struct GlassTrailPath {
    enum Shape { case drop, ribbon }

    struct Capsule: Equatable {
        var center: CGPoint
        /// From round end to round end; a circle's is its width.
        var length: CGFloat
        var width: CGFloat
        var angle: CGFloat
    }

    // The drop: a round head at the finger, and a tail over the last moment of the path.
    static let headWidth: CGFloat = 42, tailReach: CGFloat = 112, tailMemory: TimeInterval = 0.23
    private static let tailWidths: (thin: CGFloat, full: CGFloat) = (8, 36)
    // The ribbon: one width, thin only where it starts.
    static let ribbonWidth: CGFloat = 16, ribbonMemory: TimeInterval = 0.52
    private static let ribbonStep: CGFloat = 18, ribbonTaper: CGFloat = 108, ribbonThin: CGFloat = 0.5
    /// The ribbon goes round a corner this far before it and after it.
    private static let ribbonBend: CGFloat = 14
    /// Coming out under the finger, and going when it lifts.
    static let growing: TimeInterval = 0.1, shrinking: TimeInterval = 0.26

    private struct Sample {
        var point: CGPoint
        var time: TimeInterval
        /// Along the swipe, from its first point.
        var distance: CGFloat
    }

    let shape: Shape
    /// Settings' small picture is drawn smaller.
    let scale: CGFloat
    /// Reduce Motion: the drop is its head alone, and nothing grows or shrinks.
    let isStill: Bool
    private var samples: [Sample] = []

    init(_ shape: Shape, scale: CGFloat = 1, isStill: Bool = false) {
        self.shape = shape
        self.scale = scale
        self.isStill = isStill
    }

    /// How many capsules there can be.
    var count: Int { shape == .drop ? 8 : 18 }
    var isEmpty: Bool { samples.isEmpty }
    var sampleCount: Int { samples.count }
    private var memory: TimeInterval { shape == .drop ? Self.tailMemory : Self.ribbonMemory }

    mutating func add(_ point: CGPoint, at time: TimeInterval) {
        guard let last = samples.last else { samples.append(Sample(point: point, time: time, distance: 0)); return }
        let step = hypot(point.x - last.point.x, point.y - last.point.y)
        guard step >= 0.5 else { return }
        samples.append(Sample(point: point, time: max(time, last.time), distance: last.distance + step))
        // What the trail has forgotten, but for the point it is just leaving and the bend before it.
        guard var first = samples.firstIndex(where: { $0.time > time - memory }), first > 32 else { return }
        first -= 1
        let start = samples[first].distance - Self.ribbonBend * scale
        while first > 0, samples[first].distance > start { first -= 1 }
        samples.removeFirst(first)
    }

    /// How much of the glass there is: 0...1, growing after `began`, going after `lifted`.
    func presence(at now: TimeInterval, began: TimeInterval, lifted: TimeInterval?) -> CGFloat {
        if isStill { return lifted == nil ? 1 : 0 }
        func eased(_ x: Double) -> Double { let x = max(0, min(1, x)); return x * x * (3 - 2 * x) }
        let grown = 0.5 + 0.5 * eased((now - began) / Self.growing)
        guard let lifted else { return CGFloat(grown) }
        return CGFloat(grown * (1 - eased((now - lifted) / Self.shrinking)))
    }

    /// The capsules at `now`, one place per view: a place keeps its capsule while the finger moves on. nil: not shown.
    func capsules(at now: TimeInterval, presence: CGFloat = 1) -> [Capsule?] {
        var places = [Capsule?](repeating: nil, count: count)
        guard let last = samples.last, presence > 0.02 else { return places }
        let end = last.distance
        let started = distance(at: now - memory)
        switch shape {
        case .drop:
            let head = Self.headWidth * scale * presence
            places[0] = Capsule(center: last.point, length: head, width: head, angle: 0)
            let reach = min(Self.tailReach * scale, end - started) * presence
            guard !isStill, reach > 1 else { return places }
            let parts = CGFloat(count - 1)
            for i in 1..<count {
                let near: CGFloat = reach * CGFloat(i - 1) / parts
                let far: CGFloat = reach * CGFloat(i) / parts
                let left: CGFloat = 1 - (near + far) / 2 / reach
                let full: CGFloat = Self.tailWidths.thin + (Self.tailWidths.full - Self.tailWidths.thin) * pow(left, 1.2)
                let width: CGFloat = full * scale * presence
                // Inside the head there is nothing to see of it: a resting finger's tail has flowed back.
                guard far + width / 2 > head / 2 else { continue }
                places[i] = capsule(from: point(at: end - far), to: point(at: end - near), width: width)
            }
        case .ribbon:
            // The joints lie at fixed distances along the swipe, so the ribbon stays where it is while its ends move.
            let step = Self.ribbonStep * scale, full = Self.ribbonWidth * scale * presence
            let start = max(started, end - step * CGFloat(count - 1))
            let taper = min(Self.ribbonTaper * scale, (end - start) * 0.6)
            var k = Int((start / step).rounded(.down)), used = 0
            var from = roundedPoint(at: start)
            repeat {
                let a = max(start, CGFloat(k) * step), b = max(a, min(end, CGFloat(k + 1) * step))
                let along = taper > 1 ? min(1, max(0, ((a + b) / 2 - start) / taper)) : 1
                let to = roundedPoint(at: b)
                places[k % count] = capsule(from: from, to: to, width: full * (Self.ribbonThin + (1 - Self.ribbonThin) * along))
                from = to
                k += 1
                used += 1
            } while CGFloat(k) * step < end && used < count
        }
        return places
    }

    /// Round the capsules, as one shape.
    static func outline(_ capsules: [Capsule?]) -> CGPath {
        let path = CGMutablePath()
        for case let c? in capsules {
            let rect = CGRect(x: -c.length / 2, y: -c.width / 2, width: c.length, height: c.width)
            path.addPath(CGPath(roundedRect: rect, cornerWidth: c.width / 2, cornerHeight: c.width / 2, transform: nil),
                         transform: CGAffineTransform(translationX: c.center.x, y: c.center.y).rotated(by: c.angle))
        }
        return path.normalized()
    }

    /// Whether the glass comes within `reach` of `rect`.
    static func covers(_ rect: CGRect, reach: CGFloat, _ capsules: [Capsule?]) -> Bool {
        for case let c? in capsules {
            let half = (c.length - c.width) / 2, near = c.width / 2 + reach, far = half + near
            guard c.center.x > rect.minX - far, c.center.x < rect.maxX + far,
                  c.center.y > rect.minY - far, c.center.y < rect.maxY + far else { continue }
            // Back and forth between the capsule's middle line and the rectangle: the nearest points of the two.
            let ux = cos(c.angle), uy = sin(c.angle)
            var x = rect.midX, y = rect.midY
            for _ in 0..<4 {
                let along = max(-half, min(half, (x - c.center.x) * ux + (y - c.center.y) * uy))
                let px = c.center.x + along * ux, py = c.center.y + along * uy
                x = max(rect.minX, min(rect.maxX, px))
                y = max(rect.minY, min(rect.maxY, py))
                if (x - px) * (x - px) + (y - py) * (y - py) < near * near { return true }
            }
        }
        return false
    }

    /// Nothing changes any more until the finger moves: the tail is in the head, the ribbon a dot.
    func isSettled(at now: TimeInterval, began: TimeInterval) -> Bool {
        guard let last = samples.last else { return true }
        return now - began >= Self.growing && now - last.time >= memory
    }

    private func capsule(from a: CGPoint, to b: CGPoint, width: CGFloat) -> Capsule {
        let dx = b.x - a.x, dy = b.y - a.y
        return Capsule(center: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), length: hypot(dx, dy) + width, width: width,
                       angle: dx == 0 && dy == 0 ? 0 : atan2(dy, dx))
    }

    /// How far along the swipe the finger was at `time`.
    private func distance(at time: TimeInterval) -> CGFloat {
        guard let next = samples.firstIndex(where: { $0.time > time }) else { return samples.last?.distance ?? 0 }
        guard next > 0 else { return samples[0].distance }
        let a = samples[next - 1], b = samples[next]
        return a.distance + (b.distance - a.distance) * CGFloat((time - a.time) / max(b.time - a.time, 0.0001))
    }

    /// The path with its corners rounded; its ends stay where they are.
    private func roundedPoint(at distance: CGFloat) -> CGPoint {
        let bend = min(Self.ribbonBend * scale, distance - samples[0].distance, samples[samples.count - 1].distance - distance)
        guard bend > 0.5 else { return point(at: distance) }
        var x: CGFloat = 0, y: CGFloat = 0
        for (offset, weight) in [(-1, 1), (-0.5, 2), (0, 3), (0.5, 2), (1, 1)] as [(CGFloat, CGFloat)] {
            let p = point(at: distance + offset * bend)
            x += p.x * weight
            y += p.y * weight
        }
        return CGPoint(x: x / 9, y: y / 9)
    }

    private func point(at distance: CGFloat) -> CGPoint {
        // The first sample further along.
        var next = 0, after = samples.count
        while next < after {
            let middle = (next + after) / 2
            if samples[middle].distance <= distance { next = middle + 1 } else { after = middle }
        }
        guard next > 0 else { return samples[0].point }
        guard next < samples.count else { return samples[samples.count - 1].point }
        let a = samples[next - 1], b = samples[next]
        let t = (distance - a.distance) / max(b.distance - a.distance, 0.0001)
        return CGPoint(x: a.point.x + (b.point.x - a.point.x) * t, y: a.point.y + (b.point.y - a.point.y) * t)
    }
}

// MARK: - Which trail

/// A swipe's trail on the key grid: a drawn layer or the system's glass.
@MainActor
protocol SwipeTrailing: AnyObject {
    func attach(to view: UIView)
    /// The keys it lies over, in the same view, and whether they are dark now.
    func lies(over keys: @escaping () -> [KeycapView], dark: Bool)
    /// Those keys are about to go.
    func putKeysBack()
    /// The swipe so far; `times` are the points' `UITouch.timestamp`s.
    func show(_ points: [CGPoint], times: [TimeInterval], theme: KeyColorTheme, dark: Bool)
    /// The whole of `points` as one picture that doesn't move, for Settings.
    func showStill(_ points: [CGPoint], theme: KeyColorTheme, dark: Bool)
    /// The finger lifted.
    func fade(animated: Bool)
    func detach()
}

extension SwipeTrailing {
    func lies(over keys: @escaping () -> [KeycapView], dark: Bool) {}
    func putKeysBack() {}
}

extension SwipeTrailStyle {
    enum Drawing: Equatable {
        /// The system's glass.
        case glass(GlassTrailPath.Shape)
        case drawn(SwipeTrailStyle)
        case nothing
    }

    var glassShape: GlassTrailPath.Shape? {
        switch self {
        case .glassDrop: return .drop
        case .glassRibbon: return .ribbon
        case .ink, .line, .fine, .off: return nil
        }
    }

    /// Real glass needs iOS 26 and some memory to spare. Below iOS 26 the glass trails are drawn; with little memory, after a
    /// memory warning (`backedOff`) or with Reduce Transparency on, they are the fine line.
    func drawing(systemHasGlass: Bool, reduceTransparency: Bool, freeBytes: Int, backedOff: Bool = false) -> Drawing {
        if self == .off { return .nothing }
        guard let glassShape else { return .drawn(self) }
        if backedOff || reduceTransparency || !KeyboardGlass.hasRoomForSystemGlass(freeBytes: freeBytes) { return .drawn(.fine) }
        return systemHasGlass ? .glass(glassShape) : .drawn(self)
    }

    /// `drawing` as things stand now.
    @MainActor func drawingNow(backedOff: Bool = false) -> Drawing {
        var systemHasGlass = false
        if #available(iOS 26.0, *) { systemHasGlass = true }
        return drawing(systemHasGlass: systemHasGlass, reduceTransparency: UIAccessibility.isReduceTransparencyEnabled,
                       freeBytes: Int(os_proc_available_memory()), backedOff: backedOff)
    }

    /// This style's trail as things stand; nil for none. `scale`: for Settings' small picture.
    @MainActor func makeTrail(scale: CGFloat = 1, backedOff: Bool = false) -> (any SwipeTrailing)? {
        switch drawingNow(backedOff: backedOff) {
        case .nothing: return nil
        case .drawn(let style): return SwipeTrail.make(style)
        case .glass(let shape):
            guard #available(iOS 26.0, *) else { return nil }
            return GlassSwipeTrailView(GlassTrailPath(shape, scale: scale, isStill: UIAccessibility.isReduceMotionEnabled))
        }
    }
}

// MARK: - The glass

/// The capsules, made once and moved. It never takes a touch, and it steps only while something changes.
///
/// Clear glass turns white over white keys, so it has a trace of grey in it and a soft shadow round it, never under it, where
/// the glass would show it as dirt.
@available(iOS 26.0, *)
final class GlassSwipeTrailView: UIView, SwipeTrailing {
    private(set) var pieces: [UIVisualEffectView] = []
    private let glass: UIVisualEffectView
    private let shadow = CALayer()
    /// Everything but the glass.
    private let around = CAShapeLayer()
    /// The keys under the glass, with what is drawn on them above it: sharp, as on the system's own glass buttons.
    private(set) var liftedKeys: [(key: KeycapView, holder: UIView)] = []
    private var spareHolders: [UIView] = []
    private var keys: () -> [KeycapView] = { [] }
    private(set) var path: GlassTrailPath
    private let fresh: GlassTrailPath
    /// Points of the swipe already in `path`.
    private var seen = 0
    private var began: TimeInterval = 0
    private(set) var lifted: TimeInterval?
    private var lastStep: TimeInterval = 0
    private(set) lazy var clock = SwipeTrailClock { [weak self] in self?.tick() }
    /// Tests set the time.
    var now: () -> TimeInterval = CACurrentMediaTime

    init(_ path: GlassTrailPath) {
        self.path = path
        fresh = path
        let container = UIGlassContainerEffect()
        // Enough that the capsules' steps and joints melt away. The ribbon's are small, and more would fill the inside of a bend.
        container.spacing = (path.shape == .drop ? 28 : 8) * path.scale
        glass = UIVisualEffectView(effect: container)
        super.init(frame: .zero)
        shadow.shadowRadius = 3
        shadow.shadowOffset = CGSize(width: 0, height: 1)
        around.fillRule = .evenOdd
        shadow.mask = around
        layer.addSublayer(shadow)
        glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(glass)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.zPosition = 50
        isHidden = true
        pieces = (0..<path.count).map { _ in
            let piece = UIVisualEffectView()
            piece.cornerConfiguration = .capsule()
            piece.isHidden = true
            glass.contentView.addSubview(piece)
            return piece
        }
        adopt(dark: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func attach(to view: UIView) {
        frame = view.bounds
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(self)
    }

    func lies(over keys: @escaping () -> [KeycapView], dark: Bool) {
        self.keys = keys
        adopt(dark: dark)
    }

    func putKeysBack() {
        for (key, holder) in liftedKeys { putBack(key, from: holder) }
        liftedKeys.removeAll()
    }

    private func putBack(_ key: KeycapView, from holder: UIView) {
        key.liftContent(into: nil)
        holder.removeFromSuperview()
        spareHolders.append(holder)
    }

    /// How near what is drawn on a key the glass comes when it could touch it: the glass is wider than its capsules in a bend.
    private static let letterReach: CGFloat = 8

    private func liftKeys(under capsules: [GlassTrailPath.Capsule?]) {
        let reach = Self.letterReach * path.scale
        func isCovered(_ key: KeycapView) -> Bool {
            !key.isHidden && GlassTrailPath.covers(key.contentFrame, reach: reach, capsules)
        }
        liftedKeys.removeAll { key, holder in
            guard !isCovered(key) else { return false }
            putBack(key, from: holder)
            return true
        }
        guard capsules.contains(where: { $0 != nil }) else { return }
        for key in keys() where isCovered(key) && !liftedKeys.contains(where: { $0.key === key }) {
            let holder = spareHolders.popLast() ?? UIView()
            holder.frame = key.frame
            addSubview(holder)
            key.liftContent(into: holder)
            liftedKeys.append((key, holder))
        }
    }

    func show(_ points: [CGPoint], times: [TimeInterval], theme: KeyColorTheme, dark: Bool) {
        let time = now()
        if lifted != nil || path.isEmpty || points.count < seen {
            path = fresh
            seen = 0
            lifted = nil
            began = time
        }
        for i in seen..<max(seen, min(points.count, times.count)) { path.add(points[i], at: times[i]) }
        seen = points.count
        adopt(dark: dark)
        step(at: time)
        if !path.isSettled(at: time, began: began) { clock.start(for: self) }
    }

    func showStill(_ points: [CGPoint], theme: KeyColorTheme, dark: Bool) {
        clock.stop()
        path = fresh
        let step: TimeInterval = 0.2 / Double(max(1, points.count - 1))
        for (i, point) in points.enumerated() { path.add(point, at: Double(i) * step) }
        adopt(dark: dark)
        place(path.capsules(at: 0.2))
    }

    func fade(animated: Bool) {
        guard lifted == nil, !path.isEmpty else { return }
        if animated {
            lifted = now()
            clock.start(for: self)
        } else {
            clear()
        }
    }

    func detach() {
        clear()
        removeFromSuperview()
    }

    private func clear() {
        clock.stop()
        path = fresh
        seen = 0
        lifted = nil
        place([])
    }

    /// The keys can be dark where the app isn't. White keys need a little more grey and shadow to set the glass off.
    private func adopt(dark: Bool) {
        let style: UIUserInterfaceStyle = dark ? .dark : .light
        guard overrideUserInterfaceStyle != style else { return }
        overrideUserInterfaceStyle = style
        shadow.shadowOpacity = dark ? 0.32 : 0.42
        for piece in pieces {
            let effect = UIGlassEffect(style: .clear)
            effect.tintColor = UIColor(white: 0, alpha: dark ? 0.05 : 0.1)
            piece.effect = effect
        }
    }

    private func tick() {
        let time = now()
        // The finger's last move has just drawn this frame.
        guard time - lastStep > 0.005 else { return }
        step(at: time)
    }

    private func step(at time: TimeInterval) {
        lastStep = time
        let presence = path.presence(at: time, began: began, lifted: lifted)
        if lifted != nil, presence <= 0.02 { clear(); return }
        place(path.capsules(at: time, presence: presence))
        if lifted == nil, path.isSettled(at: time, began: began) { clock.stop() }
    }

    private func place(_ all: [GlassTrailPath.Capsule?]) {
        // Thinner is a line through the letters, not glass, and it would stand there while the word is worked out.
        let hairline = 3 * path.scale
        let capsules = all.map { $0.flatMap { $0.width >= hairline ? $0 : nil } }
        UIView.performWithoutAnimation {
            for (i, piece) in pieces.enumerated() {
                guard i < capsules.count, let capsule = capsules[i] else {
                    if !piece.isHidden { piece.isHidden = true }
                    continue
                }
                piece.bounds = CGRect(x: 0, y: 0, width: capsule.length, height: capsule.width)
                piece.center = capsule.center
                piece.transform = CGAffineTransform(rotationAngle: capsule.angle)
                if piece.isHidden { piece.isHidden = false }
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let outline = GlassTrailPath.outline(capsules)
            // Round the glass itself: Settings places it before this view has a size.
            let outside = CGMutablePath()
            if !outline.isEmpty { outside.addRect(outline.boundingBox.insetBy(dx: -20, dy: -20)) }
            outside.addPath(outline)
            shadow.shadowPath = outline
            around.path = outside
            CATransaction.commit()
            let isEmpty = pieces.allSatisfy(\.isHidden)
            liftKeys(under: capsules) // none in a hidden view
            if isHidden != isEmpty { isHidden = isEmpty }
        }
    }
}

/// Frames for the trail: a display link, and a timer that fills in when iOS stops delivering its frames, as it does in the
/// extension on a real iPhone (see `EmojiMomentumScroller`).
@MainActor
final class SwipeTrailClock {
    /// Tests: the display link delivers no frames, as on the device.
    static var linksStallForTesting = false

    private let step: () -> Void
    private var link: CADisplayLink?
    private var backstop: Timer?
    private var lastFrame: TimeInterval = 0
    var isRunning: Bool { backstop != nil }

    init(step: @escaping () -> Void) { self.step = step }

    func start(for view: UIView) {
        guard !isRunning else { return }
        lastFrame = CACurrentMediaTime()
        let proxy = LinkProxy(self), selector = #selector(LinkProxy.tick(_:))
        let link: CADisplayLink
        if #available(iOS 27.0, *), let own = view.window?.windowScene?.displayLink(target: proxy, selector: selector) {
            link = own
        } else {
            link = CADisplayLink(target: proxy, selector: selector)
        }
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 60)
        if Self.linksStallForTesting { link.isPaused = true }
        link.add(to: .main, forMode: .common)
        self.link = link
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                if CACurrentMediaTime() - self.lastFrame >= 1.0 / 40 { self.step() }
            }
        }
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        backstop = timer
    }

    func stop() {
        link?.invalidate()
        link = nil
        backstop?.invalidate()
        backstop = nil
    }

    private func linkTick(_ link: CADisplayLink) {
        guard link === self.link else { link.invalidate(); return }
        lastFrame = CACurrentMediaTime()
        step()
    }

    private final class LinkProxy: NSObject {
        weak var owner: SwipeTrailClock?
        init(_ owner: SwipeTrailClock) { self.owner = owner }

        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated {
                guard let owner else { link.invalidate(); return }
                owner.linkTick(link)
            }
        }
    }
}
