import QuartzCore
import SwiftUI
import UIKit

// The `.scribble` DictationVisualStyle ("Scribble"), Aere's own look in the suggestion bar: a little paper note
// (warm paper, faint dot grid, a hand-drawn pen outline that draws itself on, a checkerboard offset shadow)
// between ✕ and ✓, with one marker line on it and the red text cursor at its writing edge.
//
//  * Recording: the pen scribbles at the cursor and the paper scrolls left. Loud → big, tangled loops; quiet →
//    the line relaxes toward straight (a resting pen still trembles). Older ink settles a little behind the pen
//    and fades at the note's left edge. The line "boils" (re-seeded hand wobble, 8 variants / s), the cursor is
//    solid while you speak and blinks in pauses.
//  * ✓ (transcribing): the signature untangle — the loops pull straight (nearest the cursor first, like tugging
//    a thread) into one clean line ending at the cursor, which then breaks into words. The note widens into
//    the space the chips leave.
//  * Cleanup / translation: the working variant — a red marker underline sweeps under the words while they
//    boil (translation also reshuffles the word lengths).
//  * Done: the words are pulled into the cursor and the note fades. ✕: a quick zig-zag scribbles it out.
//  * Reduce Motion: no scrolling, no boil, no sweep — a fixed scribble whose loops only swell with the voice;
//    untangling and outros become instant / plain fades.
//
// Rendering: about a dozen CAShapeLayers / CALayers, all drawn by Core Animation. Per frame the main thread only
// rebuilds one polyline (about 1.8 points per point of note width: ~250 on an iPhone, ~1,000 on the unfolded
// Duo; the pen history is sized to the widest bar, `reservePenHistory`) into a reused buffer and sets a few
// layer properties inside one disabled-actions transaction: no bitmaps, no Core Graphics drawing, no offscreen
// images (the checkerboard is a dashed-stroke shape built once per size). A CADisplayLink runs at ≤ 30 Hz only
// while a session (or its outro) is on screen, drops to 15 Hz while it is just holding, and stops when idle,
// hidden or off-window.

final class ScribbleDictationView: UIView {
    enum Stage: Equatable {
        case hidden
        case live
        case outro(ScribbleInkOutro)
    }

    // MARK: Inputs

    private(set) var phase: ScribbleInkPhase = .off
    private(set) var reduceMotion = UIAccessibility.isReduceMotionEnabled
    private(set) var hasCaption = false
    /// No sound has come yet (`WaitingForSound`): a pale line already written across the note, standing still.
    private(set) var isWaiting = false
    /// Set while it waits, and kept when ✕ or ✓ ends the waiting: the ink is scribbled out or untangled as pale as it was.
    private(set) var isInkPale = false
    private var sideMargin: CGFloat = 6
    private var cancelSerial = 0

    // MARK: State (exposed for tests)

    private(set) var stage: Stage = .hidden
    private(set) var level = ScribbleInkLevel()
    private(set) var pen = ScribblePenModel()
    /// Seconds since the session appeared.
    private(set) var clock: Double = 0
    /// Seconds since recording ended (drives the untangle); nil while recording.
    private(set) var finishClock: Double?
    private(set) var processingClock: Double = 0
    private(set) var outroClock: Double = 0
    /// The ink path of the last frame (test hook).
    private(set) var lastInkPath: CGPath?
    private var lastSessionPhase: ScribbleInkPhase = .off
    private var silentFor: Double = 10
    private var levels: [CGFloat] = []
    private var points: [CGPoint] = []

    /// The note and line placement, glided toward the phase's target.
    private struct Placement: Equatable {
        var note: CGRect
        var midY: CGFloat
        var maxRadius: CGFloat
    }
    private var placement: Placement?
    private var noteKey: CGRect = .null
    private var checkerKey: CGRect = .null

    // MARK: Layers

    private let container = CALayer()
    private let noteChecker = CAShapeLayer()
    private let noteShadowMask = CAShapeLayer()
    private let paper = CAShapeLayer()
    private let dots = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let inkGroup = CALayer()
    private let fadeMask = CAGradientLayer()
    private let inkChecker = CAShapeLayer()
    private let inkShadowMaskGroup = CALayer()
    private let inkShadowMask = CAShapeLayer()
    private let cursorShadowMask = CAShapeLayer()
    private let ink = CAShapeLayer()
    /// A faint trace of the tangle, left behind for a moment while it is pulled straight.
    private let ghost = CAShapeLayer()
    private let underline = CAShapeLayer()
    private let scratch = CAShapeLayer()
    private let cursor = CALayer()

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var currentFPS: Float = 0
    /// Wall-clock time of the link's last frame (or of its creation), to notice a link that stopped firing.
    private var lastFrameAt: CFTimeInterval = 0
    private weak var linkScene: UIWindowScene?
    /// Ends the current outro by wall-clock time even if no frame arrives (see `scheduleOutroDeadline`).
    private var outroDeadline: DispatchWorkItem?
    /// The next wall-clock check of the display link while it should be running (see `scheduleLinkCheck`).
    private var linkCheck: DispatchWorkItem?
    /// Drives frames instead of a display link once links proved unreliable here (`linksUnreliable`).
    private var frameTimer: Timer?
    /// Wall-clock time of the previous frame, for `dt` when the link's own timestamps don't move.
    private var lastFrameWall: CFTimeInterval?
    /// Display links that stopped delivering frames in this session.
    private var stalledLinks = 0
    /// Set for the rest of the process once a replacement display link stopped too: frames then come from a timer on
    /// the main run loop, which fires whatever the display link does.
    static var linksUnreliable = false
    /// Tests: makes every new display link deliver no frames, as the links on the device did.
    static var newLinksStallForTesting = false

    /// An outro always ends within `ScribbleInkOutro.duration + outroGrace` seconds of wall-clock time.
    static let outroGrace: Double = 0.25
    /// A running display link that delivered no frame for this long is treated as dead and replaced.
    static let stalledLinkTimeout: CFTimeInterval = 0.4

    static let inkWidth: CGFloat = 2.3
    static let shadowOffset: CGFloat = 1.6
    static let noteShadowOffset: CGFloat = 2.5
    static let checkerCell: CGFloat = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        isOpaque = false
        buildLayers()
        applyPalette()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: ScribbleDictationView, _) in
            self.applyPalette()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        displayLink?.invalidate()
        outroDeadline?.cancel()
        linkCheck?.cancel()
        frameTimer?.invalidate()
    }

    private func buildLayers() {
        container.isHidden = true
        layer.addSublayer(container)
        for shape in [noteChecker, inkChecker] {
            shape.fillColor = nil
            shape.lineWidth = Self.checkerCell
            shape.lineDashPattern = [NSNumber(value: Double(Self.checkerCell)), NSNumber(value: Double(Self.checkerCell))]
            shape.lineCap = .butt
        }
        noteShadowMask.fillColor = UIColor.black.cgColor
        noteChecker.mask = noteShadowMask
        container.addSublayer(noteChecker)

        container.addSublayer(paper)
        dots.strokeColor = nil
        container.addSublayer(dots)
        outline.fillColor = nil
        outline.lineWidth = 1.15
        outline.lineCap = .round
        outline.lineJoin = .round
        container.addSublayer(outline)

        fadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        fadeMask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
        inkGroup.mask = fadeMask
        container.addSublayer(inkGroup)

        inkShadowMask.fillColor = nil
        inkShadowMask.strokeColor = UIColor.black.cgColor
        inkShadowMask.lineCap = .round
        inkShadowMask.lineJoin = .round
        cursorShadowMask.fillColor = UIColor.black.cgColor
        inkShadowMaskGroup.addSublayer(inkShadowMask)
        inkShadowMaskGroup.addSublayer(cursorShadowMask)
        inkChecker.mask = inkShadowMaskGroup
        ghost.fillColor = nil
        ghost.lineWidth = 1.5
        ghost.lineCap = .round
        ghost.lineJoin = .round
        ghost.opacity = 0
        inkGroup.addSublayer(ghost)
        inkGroup.addSublayer(inkChecker)

        ink.fillColor = nil
        ink.lineCap = .round
        ink.lineJoin = .round
        inkGroup.addSublayer(ink)

        underline.fillColor = nil
        underline.lineWidth = 2.2
        underline.lineCap = .round
        underline.lineJoin = .round
        underline.opacity = 0
        inkGroup.addSublayer(underline)

        scratch.fillColor = nil
        scratch.lineWidth = 1.7
        scratch.lineCap = .round
        scratch.lineJoin = .round
        scratch.strokeEnd = 0
        container.addSublayer(scratch)

        cursor.cornerRadius = 0.9
        container.addSublayer(cursor)

        // Nothing here animates implicitly: every frame sets its values directly.
        let none: [String: CAAction] = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "opacity": NSNull(),
                                        "strokeEnd": NSNull(), "strokeStart": NSNull(), "hidden": NSNull(),
                                        "frame": NSNull(), "lineWidth": NSNull(), "locations": NSNull(),
                                        "backgroundColor": NSNull(), "strokeColor": NSNull(), "fillColor": NSNull(),
                                        "transform": NSNull(), "colors": NSNull(), "contents": NSNull(),
                                        "sublayers": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull()]
        for l in [container, noteChecker, noteShadowMask, paper, dots, outline, inkGroup, fadeMask, inkChecker,
                  inkShadowMaskGroup, inkShadowMask, cursorShadowMask, ink, ghost, underline, scratch, cursor] {
            l.actions = none
        }
    }

    private var isDark: Bool { traitCollection.userInterfaceStyle == .dark }

    private func applyPalette() {
        let p = ScribbleInkPalette.resolve(dark: isDark)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paper.fillColor = p.paper.cgColor
        dots.fillColor = p.dots.cgColor
        outline.strokeColor = p.ink.cgColor
        noteChecker.strokeColor = p.ink.withAlphaComponent(isDark ? 0.55 : 0.85).cgColor
        inkChecker.strokeColor = p.ink.withAlphaComponent(isDark ? 0.5 : 0.7).cgColor
        ink.strokeColor = p.ink.cgColor
        ghost.strokeColor = p.inkFaint.cgColor
        scratch.strokeColor = p.ink.cgColor
        underline.strokeColor = p.accent.cgColor
        cursor.backgroundColor = p.accent.cgColor
        CATransaction.commit()
    }

    // MARK: Inputs

    /// Called by SwiftUI on every update (level samples arrive ~24 Hz while recording).
    func apply(phase newPhase: ScribbleInkPhase, levels newLevels: [CGFloat], hasCaption caption: Bool,
               isWaiting waiting: Bool = false, sideMargin margin: CGFloat, cancelSerial serial: Int, reduceMotion rm: Bool) {
        let cancelled = serial != cancelSerial
        cancelSerial = serial
        if rm != reduceMotion { reduceMotion = rm }
        if margin != sideMargin { sideMargin = margin; setNeedsLayout() }
        if caption != hasCaption { hasCaption = caption }
        let waitChanged = waiting != isWaiting
        isWaiting = waiting
        if waiting, waitChanged, stage == .live, phase == .recording { writeWaitingLine() }
        if waiting {
            isInkPale = true
            for layer in [inkGroup, cursor] { layer.removeAnimation(forKey: WaitingForSound.animationKey) }
        } else if waitChanged, newPhase == .recording || newPhase == .paused { // the first sound
            isInkPale = false
            if newPhase == .recording, !rm { for layer in [inkGroup, cursor] { WaitingForSound.ease(layer) } }
        }
        // A session phase with nothing on screen (e.g. the bar came back while recording goes on) starts afresh.
        if newPhase != phase || (newPhase.isSession && stage == .hidden) {
            transition(to: newPhase, cancelled: cancelled)
        }
        update(levels: newLevels)
        // No frames run while it waits: what changed is drawn here.
        if waiting { placement = targetPlacement() }
        if waiting || waitChanged { renderFrame() }
        enforceIdleInvariant()
        updateDisplayLink()
    }

    /// Idle (`.off`) never shows the note: only a running outro may, and only until its deadline.
    private func enforceIdleInvariant() {
        guard phase == .off else { return }
        switch stage {
        case .hidden:
            if !container.isHidden { container.isHidden = true }
        case .live:
            endSession()
        case .outro:
            if outroDeadline == nil { endSession() }
        }
    }

    /// Feed the live level history (`KeyboardViewModel.waveformBars`).
    func update(levels newLevels: [CGFloat]) {
        guard phase == .recording, newLevels != levels else { return }
        levels = newLevels
        level.update(levels: newLevels)
    }

    private func transition(to newPhase: ScribbleInkPhase, cancelled: Bool) {
        let old = phase
        phase = newPhase
        switch newPhase {
        case .off:
            guard stage == .live else { break }
            // Nobody would see an outro (off-window, hidden): end now rather than play it on the next appearance.
            guard canShow else { endSession(); return }
            let kind = ScribbleInkOutro.choose(from: old, cancelled: cancelled)
            stage = .outro(kind)
            outroClock = 0
            scheduleOutroDeadline()
        case .paused:
            container.isHidden = true
        case .recording, .transcribing, .processing:
            if stage != .live || (old == .off && newPhase == .recording) {
                startSession(with: newPhase)
            }
            container.isHidden = false
            if newPhase != .recording, finishClock == nil {
                finishClock = 0
                // Leave a faint trace of the tangle behind while it is pulled straight.
                ghost.path = reduceMotion ? nil : lastInkPath
            }
            if case .processing = newPhase, old != newPhase { processingClock = 0 }
            lastSessionPhase = newPhase
        }
        renderFrame()
    }

    private func startSession(with phase: ScribbleInkPhase) {
        cancelOutroDeadline()
        stage = .live
        isInkPale = isWaiting
        level.reset()
        pen.reset()
        pen.seed = Int.random(in: 1...9999)
        clock = 0
        finishClock = nil
        processingClock = 0
        outroClock = 0
        silentFor = 10
        stalledLinks = 0
        levels = []
        placement = nil
        if phase != .recording {
            // Straight to cleanup (e.g. "Paste Dictation"): an already written, straight line.
            pen.advance(by: 2.6, level: 0)
            finishClock = 0.8
        } else if isWaiting {
            writeWaitingLine()
        }
    }

    /// The line `isWaiting` shows, past the note's intro. The pen goes on from it when the sound comes.
    private func writeWaitingLine() {
        clock = max(clock, 0.5)
        reservePenHistory()
        let step = 0.25 // the most the pen takes at once
        for _ in 0...Int(Double(pen.capacity) / ScribblePenModel.sampleRate / step) { pen.advance(by: step, level: 0) }
    }

    private func endSession() {
        cancelOutroDeadline()
        stage = .hidden
        isInkPale = false
        container.isHidden = true
        ghost.path = nil
        pen.reset()
        level.reset()
        finishClock = nil
        lastInkPath = nil
        updateDisplayLink()
    }

    /// The outro is driven by display-link frames, but must never depend on them: a link that stops firing
    /// (bound to a display the keyboard left, paused by the system, …) would otherwise leave the last frame —
    /// the note and its ink — frozen over the suggestions. This ends it by wall-clock time regardless.
    private func scheduleOutroDeadline() {
        cancelOutroDeadline()
        let item = DispatchWorkItem { [weak self] in
            guard let self, case .outro = self.stage else { return }
            self.endSession()
        }
        outroDeadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + ScribbleInkOutro.duration + Self.outroGrace, execute: item)
    }

    private func cancelOutroDeadline() {
        outroDeadline?.cancel()
        outroDeadline = nil
    }

    /// Whether anything drawn now can be seen.
    private var canShow: Bool { window != nil && !isHidden && bounds.width > 40 }

    // MARK: Test hooks

    /// false: no display link (tests step frames by hand).
    var drivesItself = true { didSet { updateDisplayLink() } }
    var isAnimating: Bool { displayLink != nil || frameTimer != nil }
    var isShowingNote: Bool { !container.isHidden && stage != .hidden }
    var noteFrame: CGRect { placement?.note ?? .zero }
    var cursorFrame: CGRect { cursor.frame }
    var inkOpacity: Float { inkGroup.opacity }
    /// The ink is getting its full strength back (`WaitingForSound.ease`).
    var isInkEasing: Bool { inkGroup.animation(forKey: WaitingForSound.animationKey) != nil }

    /// Makes the current display link stop delivering frames without telling the view, as a link bound to a
    /// display the keyboard is no longer on does (e.g. an iPhone Duo unfolded mid-session).
    func stallDisplayLinkForTesting() { displayLink?.isPaused = true }

    /// Advances time by `dt` seconds and draws a frame (what the display link does each tick).
    func step(by dt: Double) {
        let dt = max(0, min(dt, 0.1))
        switch stage {
        case .hidden:
            return
        case .outro:
            outroClock += dt
            if let f = finishClock { finishClock = f + dt }
            if outroClock >= ScribbleInkOutro.duration {
                endSession()
                return
            }
        case .live:
            guard phase != .paused else { return }
            clock += dt
            if phase == .recording {
                level.follow(dt: dt, tau: reduceMotion ? 0.25 : 0.06)
                silentFor = level.displayed > 0.1 ? 0 : silentFor + dt
                if !reduceMotion {
                    reservePenHistory()
                    pen.advance(by: dt, level: level.displayed)
                }
            } else {
                finishClock = (finishClock ?? 0) + dt
                if case .processing = phase { processingClock += dt }
            }
        }
        glide(dt: dt)
        renderFrame()
    }

    // MARK: Layout / lifecycle

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = bounds
        inkGroup.frame = bounds
        rebuildChecker()
        CATransaction.commit()
        reservePenHistory()
        if placement == nil || window == nil || !isAnimating { placement = targetPlacement() }
        updateDisplayLink()
        renderFrame()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        lastTimestamp = nil
        lastFrameWall = nil
        // Leaving the window (keyboard dismissed, which also ends any dictation) mid-session or mid-outro: finish
        // now, so nothing stale is drawn when the bar comes back. A dictation still going on then restarts fresh.
        if window == nil, stage != .hidden { endSession() }
        // Another window scene (another display): the link follows the scene, so make a new one.
        if let link = displayLink, window?.windowScene !== linkScene {
            link.invalidate()
            displayLink = nil
        }
        updateDisplayLink()
        setNeedsLayout()
    }

    override var isHidden: Bool {
        didSet { if isHidden != oldValue { updateDisplayLink() } }
    }

    // MARK: Placement

    /// The widest the bar can get here: its own width, or the longest side of its screen (a rotation or an
    /// unfold widens the bar mid-session, and ink not kept by then can't be drawn later).
    var widestBarWidth: CGFloat {
        let screen = window?.windowScene?.screen.bounds.size ?? .zero
        return max(bounds.width, screen.width, screen.height)
    }

    /// Keeps enough pen history for the ink to run from the cursor to the note's left edge at the widest bar
    /// (`widestBarWidth`, plus a loop reaching back in), in every phase: while recording, and once ✓ widens the
    /// note between ✕ and the label. Only ever grows; a no-op once big enough.
    private func reservePenHistory() {
        let widest = widestBarWidth
        guard widest > 40 else { return }
        let reach = ScribbleInkGeometry.loopReach(maxRadius: bounds.height / 2)
        pen.reserveCapacity(ScribblePenModel.capacity(toCover: widest + reach))
    }

    private func targetPlacement() -> Placement? {
        guard bounds.width > 40, bounds.height > 10 else { return nil }
        let layoutPhase: ScribbleInkPhase = stage == .live ? phase : lastSessionPhase
        let caption = hasCaption && layoutPhase == .recording
        let note = ScribbleInkLayout.noteRect(for: layoutPhase, barSize: bounds.size, sideMargin: sideMargin, caption: caption)
        let midY = caption ? note.midY - ScribbleInkLayout.captionLineOffset : note.midY
        let maxRadius = caption ? 4.5 : max(3, note.height / 2 - 6)
        return Placement(note: note, midY: midY, maxRadius: maxRadius)
    }

    private func glide(dt: Double) {
        guard let target = targetPlacement() else { return }
        guard var p = placement, !reduceMotion else { placement = target; return }
        let k = CGFloat(1 - exp(-dt / 0.11))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * k }
        p.note = CGRect(x: mix(p.note.minX, target.note.minX), y: mix(p.note.minY, target.note.minY),
                        width: mix(p.note.width, target.note.width), height: mix(p.note.height, target.note.height))
        p.midY = mix(p.midY, target.midY)
        p.maxRadius = mix(p.maxRadius, target.maxRadius)
        if abs(p.note.minX - target.note.minX) < 0.05, abs(p.note.width - target.note.width) < 0.05 { p.note = target.note }
        placement = p
    }

    // MARK: Rendering

    /// The checkerboard covers every place the note can be (recording and progress rects), built once per size.
    private func rebuildChecker() {
        let size = bounds.size
        guard size.width > 40, size.height > 10 else { return }
        let a = ScribbleInkLayout.noteRect(for: .recording, barSize: size, sideMargin: sideMargin)
        let b = ScribbleInkLayout.noteRect(for: .transcribing, barSize: size, sideMargin: sideMargin)
        let region = a.union(b).insetBy(dx: -6, dy: -6).intersection(bounds)
        guard region != checkerKey else { return }
        checkerKey = region
        let cell = Self.checkerCell
        let path = CGMutablePath()
        var row = 0
        var y = region.minY + cell / 2
        while y < region.maxY {
            path.move(to: CGPoint(x: region.minX + (row.isMultiple(of: 2) ? 0 : cell), y: y))
            path.addLine(to: CGPoint(x: region.maxX, y: y))
            y += cell
            row += 1
        }
        for c in [noteChecker, inkChecker] {
            c.frame = bounds
            c.path = path
        }
        noteShadowMask.frame = bounds.offsetBy(dx: Self.noteShadowOffset, dy: Self.noteShadowOffset)
        inkShadowMaskGroup.frame = bounds
        inkShadowMask.frame = bounds.offsetBy(dx: Self.shadowOffset, dy: Self.shadowOffset)
        cursorShadowMask.frame = bounds.offsetBy(dx: Self.shadowOffset, dy: Self.shadowOffset)
    }

    private func rebuildNote(_ note: CGRect) {
        guard note != noteKey else { return }
        noteKey = note
        let seed = 11
        let radius: CGFloat = 8
        let fill = ScribbleInkGeometry.roughRect(note, radius: radius, seed: seed, outline: false)
        paper.path = fill
        noteShadowMask.path = fill
        outline.path = ScribbleInkGeometry.roughRect(note, radius: radius, seed: seed, outline: true)
        // Faint dot grid on the paper.
        let grid = CGMutablePath()
        let spacing: CGFloat = 7, dot: CGFloat = 1.05
        let inner = note.insetBy(dx: 4, dy: 3.5)
        var y = inner.minY + (inner.height.truncatingRemainder(dividingBy: spacing)) / 2
        while y <= inner.maxY {
            var x = inner.minX + (inner.width.truncatingRemainder(dividingBy: spacing)) / 2
            while x <= inner.maxX {
                grid.addEllipse(in: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot))
                x += spacing
            }
            y += spacing
        }
        dots.path = grid
        fadeMask.frame = note
        let fade = min(0.35, 20 / max(note.width, 1))
        fadeMask.locations = [0.02, NSNumber(value: Double(fade)), 1]
    }

    private func renderFrame() {
        guard stage != .hidden, let p = placement ?? targetPlacement() else { return }
        if placement == nil { placement = p }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        rebuildNote(p.note)
        let note = p.note
        let rm = reduceMotion

        // Intro: the note fades in and its outline draws itself on.
        let intro = clock
        var opacity = Float(rm ? InkEase.smooth(intro / 0.2) : InkEase.smooth(intro / 0.16))
        outline.strokeEnd = rm ? 1 : CGFloat(InkEase.easeOut(intro / 0.45))

        // Outro.
        var pullIn = 0.0
        var scratchProgress = 0.0
        if case .outro(let kind) = stage {
            let t = outroClock
            switch kind {
            case .inserted where !rm:
                pullIn = InkEase.segment(t, 0, 0.3)
                opacity *= Float(1 - InkEase.segment(t, 0.22, 0.28))
            case .scratched where !rm:
                scratchProgress = InkEase.easeOut(t / 0.22)
                opacity *= Float(1 - InkEase.segment(t, 0.2, 0.3))
            default:
                opacity *= Float(1 - InkEase.segment(t, 0, 0.3))
            }
        }
        container.opacity = opacity
        let inkOpacity = isInkPale ? Float(WaitingForSound.opacity) : 1
        inkGroup.opacity = inkOpacity

        // Ink.
        let cursorX = note.maxX - 8
        let finishing = finishClock
        let u = finishing.map { rm ? 1 : InkEase.clamp01($0 / 0.85) } ?? 0
        let opening = finishing.map { rm ? 1 : InkEase.segment($0, 0.8, 0.4) } ?? 0
        let holding = (finishing ?? 0) > 1.3
        var stroke = ScribbleInkStroke(cursorX: cursorX, midY: p.midY, leftLimit: note.minX + 3, maxRadius: p.maxRadius)
        stroke.straighten = u
        stroke.spin = CGFloat(-0.7 * u)
        stroke.gap = 4 - 1.5 * CGFloat(u)
        if !rm {
            let boilRate = holding ? 6.0 : 8.0
            stroke.boil = Int(clock * boilRate) % 3
        }
        if rm && finishing == nil {
            ScribbleInkGeometry.calmLine(level: level.displayed, stroke: stroke, seed: pen.seed, into: &points)
        } else if rm {
            ScribbleInkGeometry.calmLine(level: 0, stroke: stroke, seed: pen.seed, into: &points)
        } else {
            ScribbleInkGeometry.line(pen, stroke: stroke, into: &points)
        }

        let inkPath: CGPath
        if opening > 0 || pullIn > 0 {
            var morph: Double?
            if case .processing(true) = phase, !rm { morph = processingClock }
            inkPath = ScribbleInkGeometry.words(from: points, cursorX: cursorX - stroke.gap, opening: opening, gap: 7,
                                                seed: pen.seed, morph: morph, pullIn: pullIn)
        } else {
            let path = CGMutablePath()
            if points.count > 1 { path.addLines(between: points) }
            inkPath = path
        }
        lastInkPath = inkPath
        ghost.opacity = Float(finishing.map { rm ? 0 : 0.9 * (1 - InkEase.segment($0, 0.05, 0.8)) } ?? 0)
        let width = Self.inkWidth + (finishing == nil ? 0.35 * level.displayed : 0)
        ink.path = inkPath
        ink.lineWidth = width
        inkShadowMask.path = inkPath
        inkShadowMask.lineWidth = width

        // Working underline (cleanup / translation).
        if case .processing = phase, stage == .live || pullIn > 0 {
            let start = max(note.minX + 10, (points.first?.x ?? note.minX) - 8)
            underline.path = ScribbleInkGeometry.underline(from: CGPoint(x: start, y: p.midY + 6.5),
                                                           to: CGPoint(x: cursorX - 4, y: p.midY + 5.5), seed: pen.seed &+ 3)
            let fadeIn = InkEase.segment(processingClock, 0, 0.3)
            if rm {
                underline.strokeStart = 0
                underline.strokeEnd = 1
                underline.opacity = Float(fadeIn * (0.55 + 0.3 * sin(processingClock * 2.4)))
            } else {
                let cycle = (processingClock / 1.4).truncatingRemainder(dividingBy: 1)
                underline.strokeEnd = CGFloat(InkEase.easeOut(cycle * 1.45))
                underline.strokeStart = CGFloat(InkEase.easeIn(cycle * 1.45 - 0.45))
                underline.opacity = Float(fadeIn * (1 - pullIn))
            }
        } else {
            underline.opacity = 0
        }

        // Scribble-out (✕).
        if scratchProgress > 0 {
            if scratch.strokeEnd == 0 {
                let h = 1.6 * p.maxRadius + 4
                scratch.path = ScribbleInkGeometry.scratch(in: CGRect(x: note.minX + 10, y: p.midY - h / 2,
                                                                      width: cursorX - note.minX - 18, height: h),
                                                           seed: pen.seed)
            }
            scratch.strokeEnd = CGFloat(scratchProgress)
        } else if scratch.strokeEnd != 0 {
            scratch.strokeEnd = 0
        }

        // Cursor: solid while the pen is writing (speech, untangling), blinking in pauses.
        let height = min(note.height - 12, hasCaption && phase == .recording ? 11 : 19)
        let bump = finishing == nil && !rm ? 1 + 0.12 * level.displayed : 1
        let ch = height * bump
        let writing = (finishing == nil && silentFor < 0.6) || (finishing.map { $0 < 1.25 } ?? false) || pullIn > 0
        let blinkOn = rm || writing || Int(clock / 0.53) % 2 == 0
        let cursorRect = CGRect(x: cursorX, y: p.midY - ch / 2, width: 2.3, height: ch)
        cursor.frame = cursorRect
        cursor.opacity = blinkOn ? inkOpacity : 0
        cursorShadowMask.path = blinkOn ? CGPath(rect: cursorRect, transform: nil) : nil
    }

    // MARK: Display link

    private var desiredFPS: Float {
        if case .live = stage, phase == .transcribing, (finishClock ?? 0) > 1.3, !hasPendingGlide { return 15 }
        if reduceMotion, phase != .recording || stage != .live { return 15 }
        return 30
    }

    private var hasPendingGlide: Bool {
        guard let p = placement, let t = targetPlacement() else { return false }
        return p != t
    }

    private func updateDisplayLink() {
        let running = drivesItself && stage != .hidden && !(stage == .live && (phase == .paused || isWaiting)) && !isHidden
            && window != nil && bounds.width > 40
        if running {
            let fps = desiredFPS
            let now = CACurrentMediaTime()
            // A link that stopped delivering frames is replaced once; if the new one stops too, frames come from a
            // timer from then on (the ink froze mid-dictation on the device while everything else kept working).
            if let link = displayLink, now - lastFrameAt > Self.stalledLinkTimeout {
                stalledLinks += 1
                let giveUp = stalledLinks >= 2
                AppGroupConfig.appendLog("Scribble", String(
                    format: "Display link delivered no frame for %.1f s (%@ link, %.0f fps, session %.1f s, %@)%@",
                    now - lastFrameAt, linkKind, currentFPS, clock, "\(phase)",
                    giveUp ? ": frames come from a timer from now on" : ": replaced"))
                link.invalidate()
                displayLink = nil
                if giveUp { Self.linksUnreliable = true }
            }
            if Self.linksUnreliable {
                if let link = displayLink { link.invalidate(); displayLink = nil }
                if frameTimer == nil || fps != currentFPS { startFrameTimer(fps: fps) }
            } else {
                if displayLink == nil {
                    let link = makeDisplayLink()
                    link.add(to: .main, forMode: .common)
                    if Self.newLinksStallForTesting { link.isPaused = true }
                    displayLink = link
                    lastTimestamp = nil
                    lastFrameAt = now
                    currentFPS = 0
                }
                if fps != currentFPS {
                    currentFPS = fps
                    displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: min(fps, 15), maximum: fps, preferred: fps)
                }
                scheduleLinkCheck()
            }
        } else {
            cancelLinkCheck()
            frameTimer?.invalidate()
            frameTimer = nil
            if let link = displayLink {
                link.invalidate()
                displayLink = nil
            }
            lastTimestamp = nil
            lastFrameWall = nil
        }
    }

    private var linkKind: String {
        if #available(iOS 27.0, *), linkScene != nil { return "scene" }
        return "main-display"
    }

    private func startFrameTimer(fps: Float) {
        frameTimer?.invalidate()
        currentFPS = fps
        let timer = Timer(timeInterval: 1 / Double(max(fps, 1)), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.timerTick() }
        }
        timer.tolerance = 0.25 / Double(max(fps, 1))
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
        lastFrameAt = CACurrentMediaTime()
    }

    private func timerTick() {
        let now = CACurrentMediaTime()
        lastFrameAt = now
        let dt = lastFrameWall.map { now - $0 } ?? 1 / Double(max(currentFPS, 1))
        lastFrameWall = now
        step(by: dt)
        updateDisplayLink()
    }

    /// Checks the link by wall-clock time as well. A stalled link used to be replaced only on an update from SwiftUI (a
    /// level sample or a caption). A capture that stopped sends neither, so the ink froze with it.
    private func scheduleLinkCheck() {
        guard linkCheck == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.linkCheck = nil
            self.updateDisplayLink()
        }
        linkCheck = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.stalledLinkTimeout, execute: item)
    }

    private func cancelLinkCheck() {
        linkCheck?.cancel()
        linkCheck = nil
    }

    /// A link for the display this view's window scene is on (iOS 27: retargeted when the scene moves between
    /// displays, e.g. an iPhone Duo folding / unfolding); the main-display link before that or without a scene.
    private func makeDisplayLink() -> CADisplayLink {
        let proxy = ScribbleDisplayLinkProxy(self)
        let selector = #selector(ScribbleDisplayLinkProxy.tick(_:))
        linkScene = window?.windowScene
        if #available(iOS 27.0, *), let scene = linkScene, let link = scene.displayLink(target: proxy, selector: selector) {
            return link
        }
        return CADisplayLink(target: proxy, selector: selector)
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard link === displayLink else { link.invalidate(); return }
        let wall = CACurrentMediaTime()
        lastFrameAt = wall
        // The link's own timestamps give the smoothest motion, but only while they move forward at a sane step:
        // otherwise (a link retargeted to another display, a timebase that doesn't move) the ink would stand still
        // while frames keep arriving, so wall-clock time is used.
        let target = link.targetTimestamp
        let dt = Self.frameDelta(linkDT: lastTimestamp.map { target - $0 }, wallDT: lastFrameWall.map { wall - $0 },
                                 duration: link.duration)
        lastTimestamp = target
        lastFrameWall = wall
        step(by: dt)
        updateDisplayLink()
    }

    /// Seconds to advance for a frame: the link's own step while it is sane, else wall-clock time since the last frame.
    static func frameDelta(linkDT: Double?, wallDT: Double?, duration: Double) -> Double {
        if let linkDT, linkDT > 0, linkDT < 0.25 { return linkDT }
        return wallDT ?? (duration > 0 ? duration : 1.0 / 30)
    }
}

/// Breaks the display link → view retain cycle.
private final class ScribbleDisplayLinkProxy: NSObject {
    weak var view: ScribbleDictationView?
    init(_ view: ScribbleDictationView) { self.view = view }

    @objc func tick(_ link: CADisplayLink) {
        guard let view else { link.invalidate(); return }
        view.tick(link)
    }
}

/// SwiftUI wrapper: spans the whole suggestion bar, behind its controls (the note sits in the gap between the
/// chips while recording and widens between ✕ and the label afterwards).
struct ScribbleInk: UIViewRepresentable {
    let phase: ScribbleInkPhase
    let levels: [CGFloat]
    let hasCaption: Bool
    let isWaiting: Bool
    let sideMargin: CGFloat
    let cancelSerial: Int
    let reduceMotion: Bool

    func makeUIView(context: Context) -> ScribbleDictationView {
        ScribbleDictationView()
    }

    func updateUIView(_ view: ScribbleDictationView, context: Context) {
        view.apply(phase: phase, levels: levels, hasCaption: hasCaption, isWaiting: isWaiting, sideMargin: sideMargin,
                   cancelSerial: cancelSerial, reduceMotion: reduceMotion)
    }
}
