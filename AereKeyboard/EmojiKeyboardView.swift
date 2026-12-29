import Darwin
import os
import UIKit

// MARK: - Glyph Rendering (off-main, capped cache)

/// Owns the Apple Color Emoji font used for rasterising, on the render queue only.
///
/// CoreText keeps every decoded sbix bitmap of a font for the life of that font object. Through
/// the shared system font (UILabel, `UIFont.systemFont`) that cache only grows: drawing all ~1,900
/// emoji once costs ~85 MB of dirty memory that is never returned, far past a keyboard extension's
/// jetsam limit. Instead we open the font file as our own (memory-mapped, clean) font instance and
/// recycle it every `recycleAfter` glyphs and whenever rendering goes idle, which drops its decoded
/// bitmaps; scrolling the whole strip then costs no retained memory beyond our own capped cache.
final class EmojiFontSource: @unchecked Sendable {
    static let recycleAfter = 120

    private var fontData: Data?
    private var triedLoadingData = false
    private var font: CTFont?
    private var fontSize: CGFloat = 0
    private var uses = 0
    private(set) var recycleCount = 0
    /// False when the font file could not be mapped and the shared system font is used instead.
    private(set) var usesPrivateFont = false

    func font(ofSize size: CGFloat) -> CTFont {
        if let font, fontSize == size, uses < Self.recycleAfter {
            uses += 1
            return font
        }
        if font != nil { recycleCount += 1 }
        font = nil
        uses = 1
        fontSize = size
        let made = makePrivateFont(size: size) ?? CTFontCreateWithName("AppleColorEmoji" as CFString, size, nil)
        font = made
        return made
    }

    /// Drops the font (and every bitmap CoreText decoded for it).
    func releaseFont() {
        if font != nil { recycleCount += 1 }
        font = nil
        uses = 0
    }

    private func makePrivateFont(size: CGFloat) -> CTFont? {
        if !triedLoadingData {
            triedLoadingData = true
            let system = CTFontCreateWithName("AppleColorEmoji" as CFString, size, nil)
            if let url = CTFontCopyAttribute(system, kCTFontURLAttribute) as? URL {
                fontData = try? Data(contentsOf: url, options: .alwaysMapped)
            }
        }
        guard let fontData,
              let descriptors = CTFontManagerCreateFontDescriptorsFromData(fontData as CFData) as? [CTFontDescriptor],
              let descriptor = descriptors.first else {
            usesPrivateFont = false
            return nil
        }
        usesPrivateFont = true
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }
}

/// Rasterises emoji glyphs to `CGImage`s on a background queue and keeps them in an `NSCache`
/// capped at ~12 MB, so scrolling the full strip never realises ~1,900 bitmaps (~70 MB) and
/// CoreText's first-draw cost never lands on the main thread at 120 Hz.
@MainActor
final class EmojiGlyphRenderer {
    static let shared = EmojiGlyphRenderer()

    /// ~2 screens of 3x glyphs (one ~40pt glyph ≈ 58 KB). Measured: 12 MB peaked the keyboard at 36 MB while
    /// scrolling; renders are off-main, so re-rendering a scrolled-away glyph costs no frames.
    static let totalCostLimit = 6 * 1024 * 1024
    static let countLimit = 200

    private final class ImageBox {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let cache = NSCache<NSString, ImageBox>()
    // `.workItem` drains the autorelease pool after every render, so temporaries never pile up.
    private let queue = DispatchQueue(
        label: "com.sanskarthapa.aere.emoji-render",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )
    private let fontSource = EmojiFontSource()
    private var waiters: [NSString: [(CGImage) -> Void]] = [:]
    /// Number of glyphs rasterised so far (diagnostics / tests).
    private(set) var renderCount = 0

    init() {
        cache.totalCostLimit = Self.totalCostLimit
        cache.countLimit = Self.countLimit
        cache.name = "EmojiGlyphCache"
    }

    private static func key(_ glyph: String, _ pointSize: CGFloat) -> NSString {
        "\(glyph)|\(Int(pointSize * 2))" as NSString
    }

    func cachedImage(for glyph: String, pointSize: CGFloat) -> CGImage? {
        cache.object(forKey: Self.key(glyph, pointSize))?.image
    }

    /// Delivers the image on the main queue (synchronously when cached).
    func requestImage(for glyph: String, pointSize: CGFloat, scale: CGFloat, completion: ((CGImage) -> Void)?) {
        let key = Self.key(glyph, pointSize)
        if let hit = cache.object(forKey: key) {
            completion?(hit.image)
            return
        }
        if waiters[key] != nil {
            if let completion { waiters[key]?.append(completion) }
            return
        }
        waiters[key] = completion.map { [$0] } ?? []
        let keyString = key as String
        let source = fontSource
        queue.async {
            let image = autoreleasepool {
                Self.render(glyph, font: source.font(ofSize: pointSize), pointSize: pointSize, scale: scale)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let key = keyString as NSString
                    let callbacks = self.waiters.removeValue(forKey: key) ?? []
                    if let image {
                        self.cache.setObject(ImageBox(image), forKey: key, cost: image.bytesPerRow * image.height)
                        self.renderCount += 1
                        callbacks.forEach { $0(image) }
                    }
                    if self.waiters.isEmpty {
                        // Idle: drop the font and the glyph bitmaps CoreText decoded for it.
                        self.queue.async { source.releaseFont() }
                    }
                }
            }
        }
    }

    func purge() {
        cache.removeAllObjects()
        let source = fontSource
        queue.async { source.releaseFont() }
    }

    /// Waits for queued renders (tests / diagnostics).
    func drainForTesting() {
        queue.sync {}
    }

    var usesPrivateFont: Bool { queue.sync { fontSource.usesPrivateFont } }

    /// Draws one glyph (any emoji sequence) centred in a square bitmap of `pointSize * 1.25`.
    nonisolated static func render(_ glyph: String, font: CTFont, pointSize: CGFloat, scale: CGFloat) -> CGImage? {
        let side = ceil(pointSize * 1.25)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        format.preferredRange = .standard // 8-bit sRGB: extended range would double memory
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: glyph, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        )
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            let cg = ctx.cgContext
            cg.textMatrix = .identity
            cg.translateBy(x: 0, y: side)
            cg.scaleBy(x: 1, y: -1)
            cg.textPosition = CGPoint(x: (side - width) / 2, y: (side - (ascent + descent)) / 2 + descent)
            CTLineDraw(line, cg)
        }
        return image.cgImage
    }
}

// MARK: - Memory probe

enum EmojiMemoryProbe {
    /// Physical footprint of this process (what jetsam counts), in bytes.
    static func footprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
    }

    /// Highest footprint this process has reached (what the jetsam limit was compared against).
    static func peakFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? UInt64(info.ledger_phys_footprint_peak) : 0
    }

    /// Remaining memory before the extension's jetsam limit (0 in the Simulator, which has no limit).
    static func availableBytes() -> UInt64 {
        UInt64(os_proc_available_memory())
    }

    static func summary() -> String {
        String(format: "footprint=%.1fMB peak=%.1fMB available=%.1fMB", Double(footprintBytes()) / 1_048_576,
               Double(peakFootprintBytes()) / 1_048_576, Double(availableBytes()) / 1_048_576)
    }
}

// MARK: - Horizontal strip layout (continuous columns across categories, sticky headers)

/// iOS-style emoji strip: items fill columns top-to-bottom (`rows` per column), sections sit side
/// by side in one continuous horizontal strip, and each section's header label sticks to the
/// leading edge while its section is visible. Fixed item sizes, no self-sizing.
final class EmojiStripLayout: UICollectionViewLayout {
    static let headerKind = "EmojiStripHeader"

    var rows: Int = 4 { didSet { if rows != oldValue { invalidateEverything() } } }
    var headerHeight: CGFloat = 22 { didSet { if headerHeight != oldValue { invalidateEverything() } } }
    var showsHeaders = true { didSet { if showsHeaders != oldValue { invalidateEverything() } } }
    var horizontalInset: CGFloat = 8
    var sectionSpacing: CGFloat = 10
    /// Column width as a multiple of the row height.
    var columnWidthRatio: CGFloat = 1.13
    var maxRowHeight: CGFloat = 48

    private(set) var rowHeight: CGFloat = 0
    private(set) var columnWidth: CGFloat = 0
    private var counts: [Int] = []
    private var sectionX: [CGFloat] = []
    private var sectionWidth: [CGFloat] = []
    private var contentWidth: CGFloat = 0
    private var preparedSize: CGSize = .zero
    private var needsFullPrepare = true

    private func invalidateEverything() {
        needsFullPrepare = true
        invalidateLayout()
    }

    override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
        if context.invalidateEverything || context.invalidateDataSourceCounts {
            needsFullPrepare = true
        }
        super.invalidateLayout(with: context)
    }

    override func prepare() {
        super.prepare()
        guard let cv = collectionView else { return }
        let size = cv.bounds.size
        guard needsFullPrepare || size != preparedSize else { return }
        needsFullPrepare = false
        preparedSize = size

        let sections = cv.numberOfSections
        counts = (0..<sections).map { cv.numberOfItems(inSection: $0) }
        let usableHeight = max(1, size.height - (showsHeaders ? headerHeight : 0))
        rowHeight = min(maxRowHeight, floor(usableHeight / CGFloat(max(1, rows)) * 2) / 2)
        columnWidth = floor(rowHeight * columnWidthRatio * 2) / 2

        sectionX.removeAll(keepingCapacity: true)
        sectionWidth.removeAll(keepingCapacity: true)
        var x = horizontalInset
        for (idx, count) in counts.enumerated() {
            let columns = (count + rows - 1) / max(1, rows)
            let width = CGFloat(columns) * columnWidth
            sectionX.append(x)
            sectionWidth.append(width)
            x += width
            if idx < sections - 1 && width > 0 { x += sectionSpacing }
        }
        contentWidth = x + horizontalInset
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: contentWidth, height: preparedSize.height)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        // Size changes rebuild geometry; origin changes only move the sticky headers. Both are cheap:
        // geometry is cached and only the visible columns are queried.
        showsHeaders || newBounds.size != preparedSize
    }

    private var gridTop: CGFloat { showsHeaders ? headerHeight : 0 }

    private func itemFrame(section: Int, item: Int) -> CGRect {
        let column = item / rows
        let row = item % rows
        return CGRect(
            x: sectionX[section] + CGFloat(column) * columnWidth,
            y: gridTop + CGFloat(row) * rowHeight,
            width: columnWidth,
            height: rowHeight
        )
    }

    private func headerFrame(section: Int) -> CGRect {
        let width = min(sectionWidth[section], 240)
        let pinnedX = (collectionView?.contentOffset.x ?? 0) + horizontalInset
        var x = max(sectionX[section], pinnedX)
        x = min(x, sectionX[section] + sectionWidth[section] - width)
        return CGRect(x: x, y: 0, width: width, height: headerHeight)
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard columnWidth > 0 else { return [] }
        var result: [UICollectionViewLayoutAttributes] = []
        for section in counts.indices where counts[section] > 0 {
            let minX = sectionX[section]
            let maxX = minX + sectionWidth[section]
            guard maxX > rect.minX, minX < rect.maxX else { continue }
            let columns = (counts[section] + rows - 1) / rows
            let firstColumn = max(0, Int(floor((rect.minX - minX) / columnWidth)))
            let lastColumn = min(columns - 1, Int(floor((rect.maxX - minX) / columnWidth)))
            if firstColumn <= lastColumn {
                for column in firstColumn...lastColumn {
                    for row in 0..<rows {
                        let item = column * rows + row
                        guard item < counts[section] else { break }
                        let attrs = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: item, section: section))
                        attrs.frame = itemFrame(section: section, item: item)
                        result.append(attrs)
                    }
                }
            }
            if showsHeaders {
                let attrs = UICollectionViewLayoutAttributes(
                    forSupplementaryViewOfKind: Self.headerKind,
                    with: IndexPath(item: 0, section: section)
                )
                attrs.frame = headerFrame(section: section)
                attrs.zIndex = 10
                result.append(attrs)
            }
        }
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section < counts.count, indexPath.item < counts[indexPath.section] else { return nil }
        let attrs = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attrs.frame = itemFrame(section: indexPath.section, item: indexPath.item)
        return attrs
    }

    override func layoutAttributesForSupplementaryView(ofKind elementKind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard showsHeaders, elementKind == Self.headerKind, indexPath.section < counts.count else { return nil }
        let attrs = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: elementKind, with: indexPath)
        attrs.frame = headerFrame(section: indexPath.section)
        attrs.zIndex = 10
        return attrs
    }

    // MARK: Category navigation helpers

    func startX(ofSection section: Int) -> CGFloat? {
        guard sectionX.indices.contains(section) else { return nil }
        return sectionX[section] - horizontalInset
    }

    /// Section whose columns are under the strip's leading edge at `offsetX`.
    func section(atOffsetX offsetX: CGFloat) -> Int {
        let x = offsetX + horizontalInset + 1
        var current = 0
        for section in sectionX.indices where counts[section] > 0 {
            if sectionX[section] <= x { current = section } else { break }
        }
        return current
    }
}

// MARK: - Momentum (frame-clock independent)

/// Flick momentum for the emoji strips, run by us instead of by `UIScrollView`.
///
/// On the device (iPhone Duo, closed and unfolded) display links in this extension stop delivering frames; the
/// dictation ink froze that way (see `ScribbleDictationView`). `UIScrollView` runs its deceleration and its
/// rubber-band spring on that frame clock, which matches both device reports for this panel: a flick stops dead as
/// the finger lifts (no momentum), and the strip is left "decelerating" with no frames to finish. While a scroll view
/// is decelerating, a touch only catches the scroll and never reaches a cell, so the emoji stop taking taps until
/// something forces a frame (a system screenshot does). The simulator's display links never stall, so this is the
/// most likely cause rather than one reproduced there.
///
/// So UIKit never decelerates the strip (`EmojiKeyboardView` zeroes the drag's target offset and turns bounces off)
/// and this class glides it with UIKit's own curve (`UIScrollView.DecelerationRate.normal`). Frames come from a
/// display link, and a main-run-loop timer keeps stepping whenever the link goes quiet, because a timer fires
/// whatever the display link does. Every step computes the offset from wall-clock time, so late or missing frames
/// never slow the glide down or leave it unfinished.
@MainActor
final class EmojiMomentumScroller: NSObject {
    /// UIKit's `.normal` rate: the velocity left after each millisecond.
    static let decelerationRate = Double(UIScrollView.DecelerationRate.normal.rawValue)
    /// Below this speed (points per millisecond) the glide ends, as UIKit's does.
    static let stopVelocity = 0.01
    /// Flicks slower than this (points per millisecond) don't glide at all.
    static let minimumVelocity = 0.05
    /// How long the display link may stay quiet before the timer takes over the steps.
    static let linkSilence: CFTimeInterval = 1.0 / 40.0
    /// Tests: the display link delivers no frames, as on the device.
    static var linksStallForTesting = false
    private static var loggedQuietLink = false

    private weak var scrollView: UIScrollView?
    private var link: CADisplayLink?
    private var backstop: Timer?
    private var startTime: CFTimeInterval = 0
    private var startOffset: Double = 0
    /// Points per millisecond, positive toward larger offsets.
    private var velocity: Double = 0
    private var duration: Double = 0
    private var lastLinkFrame: CFTimeInterval = 0
    private(set) var isRunning = false
    /// Frames stepped by the timer because the display link was quiet (diagnostics / tests).
    private(set) var timerSteps = 0
    /// Clock (tests can speed it up).
    var now: () -> CFTimeInterval = CACurrentMediaTime
    /// Called once when a glide ends on its own (not when `stop()` interrupts it).
    var onFinish: (() -> Void)?

    init(scrollView: UIScrollView) {
        self.scrollView = scrollView
        super.init()
    }

    /// Distance (points) a glide from `velocity` (points per millisecond) covers after `ms` milliseconds.
    nonisolated static func displacement(velocity: Double, afterMilliseconds ms: Double, rate: Double = decelerationRate) -> Double {
        velocity * (pow(rate, ms) - 1) / log(rate)
    }

    /// Total distance of a glide: the same projection UIKit uses for `targetContentOffset`.
    nonisolated static func totalDistance(velocity: Double, rate: Double = decelerationRate) -> Double {
        -velocity / log(rate)
    }

    /// Milliseconds until a glide from `velocity` slows below `stopVelocity`.
    nonisolated static func duration(velocity: Double, rate: Double = decelerationRate) -> Double {
        let speed = abs(velocity)
        guard speed > stopVelocity else { return 0 }
        return log(stopVelocity / speed) / log(rate)
    }

    /// Starts a horizontal glide from the current offset. `velocity` is in points per millisecond, as
    /// `scrollViewWillEndDragging(_:withVelocity:targetContentOffset:)` reports it.
    func start(velocity: Double) {
        stop()
        guard let scrollView, abs(velocity) >= Self.minimumVelocity else { return }
        startOffset = Double(scrollView.contentOffset.x)
        self.velocity = velocity
        duration = Self.duration(velocity: velocity)
        startTime = now()
        lastLinkFrame = startTime
        timerSteps = 0
        isRunning = true

        let link = makeDisplayLink(for: scrollView)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        if Self.linksStallForTesting { link.isPaused = true }
        link.add(to: .main, forMode: .common)
        self.link = link

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.backstopTick() }
        }
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        backstop = timer
    }

    /// Ends the glide where it is (a touch caught it, or the strip jumped elsewhere).
    @discardableResult
    func stop() -> Bool {
        let wasRunning = isRunning
        isRunning = false
        link?.invalidate()
        link = nil
        backstop?.invalidate()
        backstop = nil
        return wasRunning
    }

    private func makeDisplayLink(for view: UIView) -> CADisplayLink {
        let proxy = EmojiMomentumLinkProxy(self)
        let selector = #selector(EmojiMomentumLinkProxy.tick(_:))
        if #available(iOS 27.0, *), let scene = view.window?.windowScene, let link = scene.displayLink(target: proxy, selector: selector) {
            return link
        }
        return CADisplayLink(target: proxy, selector: selector)
    }

    fileprivate func linkTick(_ link: CADisplayLink) {
        guard link === self.link else { link.invalidate(); return }
        lastLinkFrame = now()
        step()
    }

    private func backstopTick() {
        guard isRunning else { return }
        // The display link drives the glide while it delivers frames; the timer only fills the gaps.
        guard now() - lastLinkFrame >= Self.linkSilence else { return }
        if !Self.loggedQuietLink {
            // Once per process: a device log then shows whether the frame clock stalled here.
            Self.loggedQuietLink = true
            AppGroupConfig.appendLog("Emoji", "Display link quiet during an emoji flick: the timer drives the glide")
        }
        timerSteps += 1
        step()
    }

    /// Moves the strip to where the glide is at this moment.
    func step() {
        guard isRunning, let scrollView else { stop(); return }
        guard !scrollView.isTracking else { stop(); return }
        let elapsed = max(0, (now() - startTime) * 1000)
        let t = min(elapsed, duration)
        let maxX = max(0, Double(scrollView.contentSize.width - scrollView.bounds.width))
        var x = startOffset + Self.displacement(velocity: velocity, afterMilliseconds: t)
        let hitEdge = x <= 0 || x >= maxX
        x = min(max(0, x), maxX)
        let scale = Double(scrollView.traitCollection.displayScale > 0 ? scrollView.traitCollection.displayScale : 3)
        x = (x * scale).rounded() / scale
        if abs(Double(scrollView.contentOffset.x) - x) > 0.001 {
            scrollView.contentOffset = CGPoint(x: x, y: scrollView.contentOffset.y)
        }
        if t >= duration || hitEdge {
            stop()
            onFinish?()
        }
    }
}

/// Breaks the display link's strong reference to the scroller.
private final class EmojiMomentumLinkProxy: NSObject {
    weak var owner: EmojiMomentumScroller?
    init(_ owner: EmojiMomentumScroller) { self.owner = owner }

    @objc func tick(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let owner else { link.invalidate(); return }
            owner.linkTick(link)
        }
    }
}

/// The emoji strip's collection view: reports each touch-down first, so a touch can catch a running glide.
final class EmojiStripCollectionView: UICollectionView {
    /// Returns true when the touch stopped a running glide (that touch then only catches the scroll, as on iOS).
    var onTouchDown: (() -> Bool)?
    /// True while the current touch is one that caught a glide: it selects nothing.
    private(set) var touchCaughtGlide = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchCaughtGlide = onTouchDown?() ?? false
        super.touchesBegan(touches, with: event)
    }

    /// Tests: the same as a finger landing on the strip.
    func simulateTouchDownForTesting() {
        touchCaughtGlide = onTouchDown?() ?? false
    }
}

// MARK: - Cells

final class EmojiCell: UICollectionViewCell {
    static let reuseID = "EmojiCell"

    private let glyphLayer = CALayer()
    private let highlightLayer = CALayer()
    private(set) var glyph: String = ""
    private var pointSize: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        let noAnimations: [String: CAAction] = [
            "contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(),
        ]
        highlightLayer.cornerRadius = 8
        highlightLayer.cornerCurve = .continuous
        highlightLayer.isHidden = true
        highlightLayer.actions = noAnimations
        glyphLayer.contentsGravity = .resizeAspect
        glyphLayer.actions = noAnimations
        contentView.layer.addSublayer(highlightLayer)
        contentView.layer.addSublayer(glyphLayer)
        isAccessibilityElement = true
        accessibilityTraits = [.keyboardKey]
        // Layer colors are not dynamic: re-resolve the pressed fill on light/dark changes.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: EmojiCell, _) in
            cell.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @MainActor
    func configure(glyph: String, label: String?, pointSize: CGFloat, renderer: EmojiGlyphRenderer) {
        self.glyph = glyph
        self.pointSize = pointSize
        accessibilityLabel = label ?? glyph
        accessibilityValue = glyph
        guard pointSize > 0 else {
            glyphLayer.contents = nil
            return
        }
        if let image = renderer.cachedImage(for: glyph, pointSize: pointSize) {
            glyphLayer.contents = image
        } else {
            glyphLayer.contents = nil
            let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
            renderer.requestImage(for: glyph, pointSize: pointSize, scale: scale) { [weak self] image in
                guard let self, self.glyph == glyph, self.pointSize == pointSize else { return }
                self.glyphLayer.contents = image
            }
        }
        setNeedsLayout()
    }

    override var isHighlighted: Bool {
        didSet { highlightLayer.isHidden = !isHighlighted }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        glyphLayer.contents = nil
        highlightLayer.isHidden = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = contentView.bounds
        let side = ceil(pointSize * 1.25)
        glyphLayer.frame = CGRect(x: (b.width - side) / 2, y: (b.height - side) / 2, width: side, height: side)
        glyphLayer.contentsScale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        let hl = min(b.width, b.height) - 2
        highlightLayer.frame = CGRect(x: (b.width - hl) / 2, y: (b.height - hl) / 2, width: hl, height: hl)
        highlightLayer.backgroundColor = EmojiKeyboardView.Palette.pressedFill.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }
}

final class EmojiSectionHeaderView: UICollectionReusableView {
    static let reuseID = "EmojiSectionHeader"
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = EmojiKeyboardView.Palette.secondaryText
        addSubview(label)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(x: 4, y: 0, width: bounds.width - 4, height: bounds.height)
    }
}

// MARK: - Search field

/// Non-editable "Search Emoji" field. The keyboard's own letter grid types into it (an extension
/// cannot summon a second keyboard for its own text field), so it only renders the query + caret.
final class EmojiSearchFieldView: UIControl {
    private let background = UIView()
    private let icon = UIImageView()
    private let textLabel = UILabel()
    private let caret = UIView()
    private let clearButton = UIButton(type: .custom)

    var onClear: (() -> Void)?

    var text: String = "" { didSet { if text != oldValue { refresh() } } }
    var isActive: Bool = false { didSet { if isActive != oldValue { refresh() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        background.isUserInteractionEnabled = false
        background.layer.cornerCurve = .continuous
        addSubview(background)

        icon.image = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        icon.contentMode = .center
        icon.tintColor = EmojiKeyboardView.Palette.secondaryText
        addSubview(icon)

        textLabel.font = .systemFont(ofSize: 17)
        textLabel.lineBreakMode = .byTruncatingHead
        addSubview(textLabel)

        caret.backgroundColor = .systemBlue
        caret.layer.cornerRadius = 1
        caret.isUserInteractionEnabled = false
        addSubview(caret)

        clearButton.setImage(
            UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)),
            for: .normal
        )
        clearButton.tintColor = EmojiKeyboardView.Palette.secondaryText
        clearButton.addAction(UIAction { [weak self] _ in self?.onClear?() }, for: .touchUpInside)
        clearButton.accessibilityLabel = "Clear search"
        addSubview(clearButton)

        isAccessibilityElement = true
        accessibilityIdentifier = "emoji.searchField"
        accessibilityTraits = [.searchField]
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refresh() {
        if text.isEmpty {
            textLabel.text = "Search Emoji"
            textLabel.textColor = EmojiKeyboardView.Palette.secondaryText
        } else {
            textLabel.text = text
            textLabel.textColor = .label
        }
        accessibilityLabel = "Search Emoji"
        accessibilityValue = text
        clearButton.isHidden = text.isEmpty || !isActive
        caret.isHidden = !isActive
        if isActive {
            if caret.layer.animation(forKey: "blink") == nil {
                let blink = CAKeyframeAnimation(keyPath: "opacity")
                blink.values = [1, 1, 0, 0]
                blink.keyTimes = [0, 0.5, 0.5, 1]
                blink.duration = 1.0
                blink.repeatCount = .infinity
                caret.layer.add(blink, forKey: "blink")
            }
        } else {
            caret.layer.removeAnimation(forKey: "blink")
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        background.frame = bounds
        background.layer.cornerRadius = bounds.height / 2
        background.backgroundColor = EmojiKeyboardView.Palette.fieldFill
        KeyboardGlass.edge(background.layer, traits: traitCollection)
        icon.frame = CGRect(x: 8, y: 0, width: 24, height: bounds.height)
        let textX: CGFloat = 34
        let clearW: CGFloat = clearButton.isHidden ? 0 : 32
        let maxTextW = bounds.width - textX - clearW - 10
        let measured = text.isEmpty ? 0 : min(maxTextW, ceil(textLabel.sizeThatFits(CGSize(width: .greatestFiniteMagnitude, height: bounds.height)).width))
        textLabel.frame = CGRect(x: textX, y: 0, width: maxTextW, height: bounds.height)
        let caretH = min(22, bounds.height - 12)
        caret.frame = CGRect(x: textX + measured + (text.isEmpty ? -1 : 1), y: (bounds.height - caretH) / 2, width: 2, height: caretH)
        clearButton.frame = CGRect(x: bounds.width - 34, y: 0, width: 32, height: bounds.height)
    }
}

// MARK: - Category bar (tap to jump, drag to scrub)

final class EmojiCategoryBar: UIControl {
    private var iconViews: [UIImageView] = []
    private let selectionView = UIView()
    private(set) var selectedIndex: Int = 0
    private var titles: [String] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        selectionView.isUserInteractionEnabled = false
        addSubview(selectionView)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(symbolNames: [String], titles: [String]) {
        iconViews.forEach { $0.removeFromSuperview() }
        self.titles = titles
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        iconViews = symbolNames.enumerated().map { idx, name in
            let iv = UIImageView(image: UIImage(systemName: name, withConfiguration: config) ?? UIImage(systemName: "circle", withConfiguration: config))
            iv.contentMode = .center
            iv.isAccessibilityElement = true
            iv.accessibilityTraits = [.button]
            iv.accessibilityLabel = idx < titles.count ? titles[idx] : name
            iv.accessibilityIdentifier = "emoji.category.\(idx)"
            addSubview(iv)
            return iv
        }
        accessibilityElements = iconViews
        setSelectedIndex(min(selectedIndex, max(0, iconViews.count - 1)))
        setNeedsLayout()
    }

    func setSelectedIndex(_ index: Int) {
        guard iconViews.indices.contains(index) else { return }
        selectedIndex = index
        for (i, iv) in iconViews.enumerated() {
            iv.tintColor = i == index ? EmojiKeyboardView.Palette.primaryText : EmojiKeyboardView.Palette.secondaryText
            iv.accessibilityTraits = i == index ? [.button, .selected] : [.button]
        }
        layoutSelection()
    }

    private var slotWidth: CGFloat {
        iconViews.isEmpty ? 0 : bounds.width / CGFloat(iconViews.count)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = slotWidth
        for (i, iv) in iconViews.enumerated() {
            iv.frame = CGRect(x: CGFloat(i) * w, y: 0, width: w, height: bounds.height)
        }
        selectionView.backgroundColor = EmojiKeyboardView.Palette.selectionFill
        layoutSelection()
    }

    private func layoutSelection() {
        guard iconViews.indices.contains(selectedIndex) else { return }
        let d = min(30, bounds.height - 4, slotWidth)
        let f = iconViews[selectedIndex].frame
        selectionView.frame = CGRect(x: f.midX - d / 2, y: f.midY - d / 2, width: d, height: d)
        selectionView.layer.cornerRadius = d / 2
    }

    private func index(at point: CGPoint) -> Int {
        guard slotWidth > 0 else { return 0 }
        return min(max(0, Int(point.x / slotWidth)), iconViews.count - 1)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        select(index(at: touch.location(in: self)))
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        select(index(at: touch.location(in: self)))
        return true
    }

    private func select(_ index: Int) {
        guard index != selectedIndex || !isTracking else { return }
        setSelectedIndex(index)
        sendActions(for: .valueChanged)
    }
}

// MARK: - Skin tone pickers

/// Single-person picker: default yellow + 5 tones in one row. Slide to choose, release to insert.
final class EmojiSkinTonePicker: UIView {
    private var labels: [UILabel] = []
    private(set) var options: [String] = []
    private(set) var selectedIndex: Int = 0
    private let stack = UIStackView()
    private let divider = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 2.5)
        layer.shadowRadius = 8
        layer.shadowOpacity = 0.25
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 2
        addSubview(stack)
        divider.isUserInteractionEnabled = false
        addSubview(divider)
        accessibilityIdentifier = "emoji.skinTonePicker"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static let itemWidth: CGFloat = 42
    static let height: CGFloat = 50

    func show(options: [String], selectedIndex: Int, anchor: CGRect, in container: CGRect) {
        self.options = options
        labels.forEach { $0.removeFromSuperview() }
        labels = options.map { glyph in
            let l = UILabel()
            l.text = glyph
            l.font = .systemFont(ofSize: 30)
            l.textAlignment = .center
            l.layer.cornerRadius = 8
            l.layer.cornerCurve = .continuous
            l.clipsToBounds = true
            stack.addArrangedSubview(l)
            return l
        }
        let width = CGFloat(options.count) * Self.itemWidth + CGFloat(options.count - 1) * 2 + 8
        let x = min(max(container.minX + 4, anchor.midX - width / 2), container.maxX - width - 4)
        let y = max(container.minY + 2, anchor.minY - Self.height - 4)
        frame = CGRect(x: x, y: y, width: width, height: Self.height)
        stack.frame = bounds.insetBy(dx: 4, dy: 4)
        backgroundColor = EmojiKeyboardView.Palette.popupFill
        divider.backgroundColor = EmojiKeyboardView.Palette.secondaryText.withAlphaComponent(0.35)
        // Thin separator between "default" and the five tones, as on iOS.
        divider.frame = CGRect(x: 4 + Self.itemWidth + 0.5, y: 10, width: 1, height: Self.height - 20)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 12).cgPath
        isHidden = false
        select(selectedIndex)
    }

    @discardableResult
    func select(_ index: Int) -> Bool {
        let clamped = min(max(0, index), options.count - 1)
        let changed = clamped != selectedIndex
        selectedIndex = clamped
        for (i, l) in labels.enumerated() {
            l.backgroundColor = i == clamped ? .systemBlue : .clear
        }
        return changed
    }

    /// Index under a point in this view's superview coordinates (x only, like key alternates).
    func index(atSuperviewPoint p: CGPoint) -> Int {
        let local = convert(p, from: superview)
        return Int((local.x - 4) / (Self.itemWidth + 2))
    }

    func hide() {
        isHidden = true
        labels.forEach { $0.removeFromSuperview() }
        labels.removeAll()
    }
}

/// Simplified two-person picker for multi-person emoji (🤝, 💏, 💑, 🧑‍🤝‍🧑 …): one row of tones per
/// person plus a live preview. Stays open after the long-press; tap the preview to insert.
final class EmojiPairTonePicker: UIView {
    private let item: EmojiItem
    private var tone1: Int?
    private var tone2: Int?
    private let preview = UIButton(type: .custom)
    private let defaultButton = UIButton(type: .custom)
    private var swatches: [[UIButton]] = [[], []]
    var onPick: ((String) -> Void)?

    static let swatchColors: [UIColor] = [
        UIColor(red: 0.97, green: 0.87, blue: 0.81, alpha: 1),
        UIColor(red: 0.95, green: 0.82, blue: 0.64, alpha: 1),
        UIColor(red: 0.84, green: 0.67, blue: 0.53, alpha: 1),
        UIColor(red: 0.69, green: 0.49, blue: 0.34, alpha: 1),
        UIColor(red: 0.49, green: 0.33, blue: 0.24, alpha: 1),
    ]

    static let size = CGSize(width: 268, height: 104)

    init(item: EmojiItem, current: String?) {
        self.item = item
        if let current, let pair = item.tonePair(of: current) {
            tone1 = pair.0
            tone2 = pair.1
        } else if let current, let t = item.tone(of: current) {
            tone1 = t
            tone2 = t
        }
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 2.5)
        layer.shadowRadius = 10
        layer.shadowOpacity = 0.28
        accessibilityIdentifier = "emoji.pairTonePicker"

        preview.titleLabel?.font = .systemFont(ofSize: 40)
        preview.layer.cornerRadius = 10
        preview.layer.cornerCurve = .continuous
        preview.addAction(UIAction { [weak self] _ in self?.commitPreview() }, for: .touchUpInside)
        preview.accessibilityLabel = "Insert \(item.label)"
        addSubview(preview)

        defaultButton.setTitle(item.glyph, for: .normal)
        defaultButton.titleLabel?.font = .systemFont(ofSize: 22)
        defaultButton.layer.cornerRadius = 8
        defaultButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onPick?(self.item.glyph)
        }, for: .touchUpInside)
        defaultButton.accessibilityLabel = "\(item.label), default"
        addSubview(defaultButton)

        for person in 0..<2 {
            for tone in 1...5 {
                let b = UIButton(type: .custom)
                b.layer.cornerRadius = 12
                b.backgroundColor = Self.swatchColors[tone - 1]
                b.accessibilityLabel = "Person \(person + 1) tone \(tone)"
                b.addAction(UIAction { [weak self] _ in self?.choose(person: person, tone: tone) }, for: .touchUpInside)
                addSubview(b)
                swatches[person].append(b)
            }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var currentVariant: String {
        guard tone1 != nil || tone2 != nil else { return item.glyph }
        let a = tone1 ?? tone2 ?? 1
        let b = tone2 ?? tone1 ?? 1
        return item.pairVariant(a, b) ?? item.glyph
    }

    func choose(person: Int, tone: Int) {
        if person == 0 { tone1 = tone } else { tone2 = tone }
        refresh()
    }

    func commitPreview() {
        onPick?(currentVariant)
    }

    private func refresh() {
        preview.setTitle(currentVariant, for: .normal)
        for person in 0..<2 {
            let selected = person == 0 ? tone1 : tone2
            for (i, b) in swatches[person].enumerated() {
                let isSel = selected == i + 1
                b.layer.borderWidth = isSel ? 3 : 0
                b.layer.borderColor = UIColor.systemBlue.cgColor
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backgroundColor = EmojiKeyboardView.Palette.popupFill
        preview.backgroundColor = EmojiKeyboardView.Palette.selectionFill
        preview.frame = CGRect(x: 8, y: 8, width: 64, height: 60)
        defaultButton.frame = CGRect(x: 8, y: 70, width: 64, height: 28)
        let startX: CGFloat = 82
        let d: CGFloat = 32
        let gap: CGFloat = (bounds.width - startX - 8 - 5 * d) / 4
        for person in 0..<2 {
            for (i, b) in swatches[person].enumerated() {
                b.frame = CGRect(x: startX + CGFloat(i) * (d + gap), y: 12 + CGFloat(person) * 48, width: d, height: d)
                b.layer.cornerRadius = d / 2
            }
        }
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 14).cgPath
    }
}

// MARK: - Emoji Keyboard View

/// Native-style emoji keyboard: "Search Emoji" field, a continuous horizontally scrolling strip of
/// all categories (Frequently Used first) with sticky headers, and a bottom bar with ABC,
/// category icons and delete. In `.search` mode only the field plus one row of results is shown;
/// the host controller places the letter grid underneath to type the query.
@MainActor
final class EmojiKeyboardView: UIView {
    enum Mode { case browse, search }

    enum Palette {
        static let primaryText = UIColor.label
        static let secondaryText = UIColor {
            let dark = $0.userInterfaceStyle == .dark, quiet = InkBarColors.smoothSecondaryAlpha
            guard $0.keyboardLook.isDrawn else { return UIColor(white: dark ? 1 : 0, alpha: dark ? quiet.dark : quiet.light) }
            return dark ? UIColor(white: 1, alpha: 0.55) : UIColor(white: 0, alpha: 0.45)
        }
        static let selectionFill = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.18) : UIColor(white: 0, alpha: 0.09) }
        static let pressedFill = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.2) : UIColor(white: 0, alpha: 0.1) }
        static let fieldFill = UIColor { $0.keyboardLook.theme == .black ? KeyColorPalette.black.dark.faceColor : $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : UIColor(white: 1, alpha: 0.92) }
        /// iOS 26-style glass pill behind ABC / delete.
        static let pillFill = UIColor { $0.keyboardLook.theme == .black ? KeyColorPalette.black.dark.faceColor : $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 1, alpha: 0.7) }
        static let popupFill = UIColor { $0.keyboardLook.theme == .black ? KeyColorPalette.black.dark.calloutColor : $0.userInterfaceStyle == .dark ? UIColor(red: 0.36, green: 0.36, blue: 0.38, alpha: 1) : UIColor.white }
    }

    // Metrics
    // Proportions measured from Apple's emoji keyboard on the closed iPhone Duo: the panel is ~46pt
    // taller than the letters keyboard, 4 rows of ~54pt cells with ~37pt glyphs and no section labels.
    static let searchFieldHeight: CGFloat = 38
    static let searchAreaHeight: CGFloat = 46
    static let resultsRowHeight: CGFloat = 50
    static let bottomBarHeight: CGFloat = 44
    /// Extra height the browse panel gets over the letters keyboard (Apple's emoji keyboard is taller).
    static let browseExtraHeight: CGFloat = 46
    /// Height of the view in `.search` mode (field + one row of results).
    static var searchModeHeight: CGFloat { searchAreaHeight + resultsRowHeight }

    // Callbacks
    var onInsert: ((String) -> Void)?
    var onABC: (() -> Void)?
    var onDeleteBegan: (() -> Void)?
    var onDeleteEnded: (() -> Void)?
    var onSearchTap: (() -> Void)?
    var onKeyFeedback: ((_ isModifier: Bool) -> Void)?
    var onLongPressFeedback: (() -> Void)?
    var onSelectionTick: (() -> Void)?

    let catalog: EmojiCatalog
    let store: EmojiStore
    private let renderer = EmojiGlyphRenderer.shared

    private(set) var mode: Mode = .browse
    private(set) var searchQuery: String = ""
    private var recentsSnapshot: [String] = []
    private var searchResults: [String] = []
    private var searchResultLabels: [String] = []

    private let searchField = EmojiSearchFieldView()
    private let stripLayout = EmojiStripLayout()
    private let resultsLayout = EmojiStripLayout()
    private(set) lazy var collectionView = EmojiStripCollectionView(frame: .zero, collectionViewLayout: stripLayout)
    private lazy var resultsView = EmojiStripCollectionView(frame: .zero, collectionViewLayout: resultsLayout)
    private lazy var stripMomentum = EmojiMomentumScroller(scrollView: collectionView)
    private lazy var resultsMomentum = EmojiMomentumScroller(scrollView: resultsView)
    private let noResultsLabel = UILabel()
    private let bottomBar = UIView()
    private let abcButton = UIButton(type: .custom)
    private let deleteButton = UIButton(type: .custom)
    private let categoryBar = EmojiCategoryBar()
    private let tonePicker = EmojiSkinTonePicker()
    private var pairPicker: EmojiPairTonePicker?
    private let dismissCatcher = UIControl()

    private var longPressItem: (item: EmojiItem, indexPath: IndexPath, collection: UICollectionView)?
    private var singlePickerItem: EmojiItem?
    private var isDeleteHeld = false
    private var suppressCategorySync = false

    init(catalog: EmojiCatalog, store: EmojiStore) {
        self.catalog = catalog
        self.store = store
        super.init(frame: .zero)
        backgroundColor = KeyboardTouchSurface.color
        clipsToBounds = true
        accessibilityIdentifier = "emoji.keyboard"
        setUp()
        reloadRecents()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Setup

    private func setUp() {
        searchField.addAction(UIAction { [weak self] _ in
            guard let self, self.mode == .browse else { return }
            self.onKeyFeedback?(true)
            self.onSearchTap?()
        }, for: .touchUpInside)
        searchField.onClear = { [weak self] in self?.setSearchQuery("") }
        addSubview(searchField)

        for cv in [collectionView, resultsView] {
            cv.backgroundColor = .clear
            cv.showsHorizontalScrollIndicator = false
            cv.showsVerticalScrollIndicator = false
            // No rubber band: its spring-back is a UIKit animation on the same frame clock as deceleration, and
            // a stalled one leaves the strip "decelerating" and deaf to taps (see `EmojiMomentumScroller`).
            cv.bounces = false
            cv.alwaysBounceHorizontal = false
            cv.alwaysBounceVertical = false
            cv.delaysContentTouches = false
            cv.contentInsetAdjustmentBehavior = .never
            cv.dataSource = self
            cv.delegate = self
            cv.prefetchDataSource = self
            cv.isPrefetchingEnabled = true
            cv.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.reuseID)
            cv.register(EmojiSectionHeaderView.self, forSupplementaryViewOfKind: EmojiStripLayout.headerKind, withReuseIdentifier: EmojiSectionHeaderView.reuseID)
            let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            lp.minimumPressDuration = 0.4
            lp.allowableMovement = 12
            cv.addGestureRecognizer(lp)
            addSubview(cv)
        }
        for (cv, momentum) in [(collectionView, stripMomentum), (resultsView, resultsMomentum)] {
            cv.onTouchDown = { [weak self, weak cv] in
                // A finger landing on a gliding strip stops it, and that touch selects nothing (as on iOS).
                var caught = momentum.stop()
                if let cv, cv.isDecelerating {
                    // UIKit should never be decelerating the strip now; if it is (and its frames stalled), stop it
                    // here rather than letting every later touch be swallowed as a scroll catch.
                    cv.setContentOffset(cv.contentOffset, animated: false)
                    caught = true
                }
                if caught { self?.samplePeakFootprint() }
                return caught
            }
            momentum.onFinish = { [weak self] in self?.samplePeakFootprint() }
        }
        collectionView.accessibilityIdentifier = "emoji.grid"
        resultsView.accessibilityIdentifier = "emoji.searchResults"
        resultsLayout.rows = 1
        resultsLayout.showsHeaders = false
        resultsLayout.columnWidthRatio = 1.04
        stripLayout.headerHeight = 18
        stripLayout.showsHeaders = false
        stripLayout.maxRowHeight = 54
        stripLayout.columnWidthRatio = 1.0
        resultsLayout.horizontalInset = 6
        resultsView.isHidden = true

        noResultsLabel.text = "No Emoji Found"
        noResultsLabel.font = .systemFont(ofSize: 15)
        noResultsLabel.textColor = Palette.secondaryText
        noResultsLabel.textAlignment = .center
        noResultsLabel.isHidden = true
        addSubview(noResultsLabel)

        addSubview(bottomBar)
        abcButton.setTitle("ABC", for: .normal)
        abcButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        abcButton.setTitleColor(Palette.primaryText, for: .normal)
        abcButton.setTitleColor(Palette.secondaryText, for: .highlighted)
        abcButton.accessibilityIdentifier = "emoji.abc"
        abcButton.accessibilityLabel = "ABC"
        abcButton.addAction(UIAction { [weak self] _ in self?.onKeyFeedback?(true) }, for: .touchDown)
        abcButton.addAction(UIAction { [weak self] _ in self?.onABC?() }, for: .touchUpInside)
        abcButton.backgroundColor = Palette.pillFill
        abcButton.layer.cornerCurve = .continuous
        bottomBar.addSubview(abcButton)

        let deleteConfig = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        deleteButton.setImage(UIImage(systemName: "delete.left", withConfiguration: deleteConfig), for: .normal)
        deleteButton.setImage(UIImage(systemName: "delete.left.fill", withConfiguration: deleteConfig), for: .highlighted)
        deleteButton.tintColor = Palette.primaryText
        deleteButton.accessibilityIdentifier = "emoji.delete"
        deleteButton.accessibilityLabel = "Delete"
        deleteButton.addAction(UIAction { [weak self] _ in self?.deleteDown() }, for: .touchDown)
        for event: UIControl.Event in [.touchUpInside, .touchUpOutside, .touchCancel] {
            deleteButton.addAction(UIAction { [weak self] _ in self?.deleteUp() }, for: event)
        }
        deleteButton.backgroundColor = Palette.pillFill
        deleteButton.layer.cornerCurve = .continuous
        bottomBar.addSubview(deleteButton)

        let ids = [EmojiCategory.recentsID] + catalog.categories.map(\.id)
        let titles = [EmojiCategory.recentsTitle] + catalog.categories.map(\.title)
        categoryBar.configure(symbolNames: ids.map(EmojiCategory.symbolName(for:)), titles: titles)
        categoryBar.addAction(UIAction { [weak self] _ in self?.categoryBarChanged() }, for: .valueChanged)
        bottomBar.addSubview(categoryBar)

        dismissCatcher.isHidden = true
        dismissCatcher.backgroundColor = UIColor(white: 0, alpha: 0.001)
        dismissCatcher.addAction(UIAction { [weak self] _ in self?.dismissPairPicker() }, for: .touchDown)
        addSubview(dismissCatcher)

        tonePicker.isHidden = true
        addSubview(tonePicker)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopGlides() }
    }

    // MARK: Public API

    func setMode(_ newMode: Mode) {
        guard newMode != mode else { return }
        mode = newMode
        stopGlides()
        dismissPairPicker()
        tonePicker.hide()
        searchField.isActive = newMode == .search
        collectionView.isHidden = newMode == .search
        bottomBar.isHidden = newMode == .search
        resultsView.isHidden = newMode == .browse
        if newMode == .browse {
            searchQuery = ""
            searchField.text = ""
            noResultsLabel.isHidden = true
        } else {
            updateSearchResults()
        }
        setNeedsLayout()
    }

    func setSearchQuery(_ query: String) {
        searchQuery = query
        searchField.text = query
        updateSearchResults()
    }

    /// Re-snapshots Frequently Used (it is not reordered while visible, like iOS).
    func reloadRecents() {
        recentsSnapshot = store.displayRecents
        stripMomentum.stop()
        collectionView.reloadData()
    }

    /// Releases rendered glyphs (call when the emoji keyboard closes or on memory warnings).
    func purgeCaches() {
        renderer.purge()
    }

    func cancelInteractions() {
        if isDeleteHeld { deleteUp() }
        stopGlides()
        tonePicker.hide()
        dismissPairPicker()
        longPressItem = nil
        singlePickerItem = nil
    }

    /// Jumps the strip to a section (0 = Frequently Used, 1... = catalog categories).
    func scrollToSection(_ section: Int, animated: Bool = false) {
        stripMomentum.stop()
        collectionView.layoutIfNeeded()
        guard let x = stripLayout.startX(ofSection: section) else { return }
        let maxX = max(0, collectionView.contentSize.width - collectionView.bounds.width)
        suppressCategorySync = true
        collectionView.setContentOffset(CGPoint(x: min(max(0, x), maxX), y: 0), animated: animated)
        suppressCategorySync = false
        categoryBar.setSelectedIndex(section)
    }

    var selectedCategoryIndex: Int { categoryBar.selectedIndex }

    /// Highest process footprint sampled when scrolling settled (memory diagnostics, logged on close).
    private(set) var peakFootprintBytes: UInt64 = 0

    func samplePeakFootprint() {
        peakFootprintBytes = max(peakFootprintBytes, EmojiMemoryProbe.footprintBytes())
    }
    var currentSearchResults: [String] { searchResults }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        let side: CGFloat = b.width >= 500 ? 14 : 8
        searchField.frame = CGRect(x: side, y: (Self.searchAreaHeight - Self.searchFieldHeight) / 2 + 2, width: b.width - side * 2, height: Self.searchFieldHeight)

        switch mode {
        case .browse:
            let gridTop = Self.searchAreaHeight
            let gridBottom = b.height - Self.bottomBarHeight
            collectionView.frame = CGRect(x: 0, y: gridTop, width: b.width, height: max(0, gridBottom - gridTop))
            stripLayout.horizontalInset = side
            bottomBar.frame = CGRect(x: 0, y: gridBottom, width: b.width, height: Self.bottomBarHeight)
            let buttonW: CGFloat = b.width >= 500 ? 64 : 54
            let pillH: CGFloat = 36
            let pillY = (Self.bottomBarHeight - pillH) / 2
            abcButton.frame = CGRect(x: side, y: pillY, width: buttonW, height: pillH)
            deleteButton.frame = CGRect(x: b.width - side - buttonW, y: pillY, width: buttonW, height: pillH)
            abcButton.layer.cornerRadius = pillH / 2
            deleteButton.layer.cornerRadius = pillH / 2
            for pill in [abcButton.layer, deleteButton.layer] { KeyboardGlass.edge(pill, traits: traitCollection) }
            let barX = abcButton.frame.maxX + 2
            let barMaxW = deleteButton.frame.minX - 2 - barX
            let barW = min(barMaxW, CGFloat(catalog.categories.count + 1) * 40)
            categoryBar.frame = CGRect(x: barX + (barMaxW - barW) / 2, y: 0, width: barW, height: Self.bottomBarHeight)
        case .search:
            resultsView.frame = CGRect(x: 0, y: Self.searchAreaHeight, width: b.width, height: Self.resultsRowHeight)
            noResultsLabel.frame = resultsView.frame
        }
        dismissCatcher.frame = b
        updateGlyphSizesIfNeeded()
    }

    private var stripPointSize: CGFloat = 0
    private var resultsPointSize: CGFloat = 0

    private func updateGlyphSizesIfNeeded() {
        collectionView.layoutIfNeeded()
        let strip = max(18, floor(stripLayout.rowHeight * 0.74))
        if strip != stripPointSize, stripLayout.rowHeight > 0 {
            stripPointSize = strip
            collectionView.reloadData()
        }
        let results = max(18, floor(Self.resultsRowHeight * 0.7))
        if results != resultsPointSize {
            resultsPointSize = results
            resultsView.reloadData()
        }
    }

    // MARK: Search

    private func updateSearchResults() {
        let items: [EmojiItem]
        if searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            searchResults = recentsSnapshot
            searchResultLabels = recentsSnapshot.map { catalog.baseItem(for: $0)?.label ?? $0 }
        } else {
            items = catalog.searchIncludingMeaning( // emoji by meaning (EmojiMeaning.swift)
                searchQuery, meaning: AppGroupConfig.emojiMeaningEnabled ? EmojiMeaning.shared : nil)
            searchResults = items.map { store.displayGlyph(for: $0) }
            searchResultLabels = items.map(\.label)
        }
        noResultsLabel.isHidden = !(mode == .search && searchResults.isEmpty)
        resultsMomentum.stop()
        resultsView.reloadData()
        resultsView.setContentOffset(.zero, animated: false)
    }

    // MARK: Insert

    private func insert(_ glyph: String) {
        onInsert?(glyph)
        store.recordUse(glyph)
    }

    private func glyph(at indexPath: IndexPath, in cv: UICollectionView) -> String? {
        if cv === resultsView {
            return searchResults.indices.contains(indexPath.item) ? searchResults[indexPath.item] : nil
        }
        if indexPath.section == 0 {
            return recentsSnapshot.indices.contains(indexPath.item) ? recentsSnapshot[indexPath.item] : nil
        }
        let category = catalog.categories[indexPath.section - 1]
        guard category.items.indices.contains(indexPath.item) else { return nil }
        return store.displayGlyph(for: category.items[indexPath.item])
    }

    private func baseItem(at indexPath: IndexPath, in cv: UICollectionView) -> EmojiItem? {
        if cv === collectionView, indexPath.section > 0 {
            let category = catalog.categories[indexPath.section - 1]
            return category.items.indices.contains(indexPath.item) ? category.items[indexPath.item] : nil
        }
        return glyph(at: indexPath, in: cv).flatMap { catalog.baseItem(for: $0) }
    }

    // MARK: Delete (hold to repeat is driven by the view model)

    private func deleteDown() {
        guard !isDeleteHeld else { return }
        isDeleteHeld = true
        onDeleteBegan?()
    }

    private func deleteUp() {
        guard isDeleteHeld else { return }
        isDeleteHeld = false
        onDeleteEnded?()
    }

    // MARK: Categories

    private func categoryBarChanged() {
        onSelectionTick?()
        scrollToSection(categoryBar.selectedIndex)
    }

    private func syncCategoryToScroll() {
        guard !suppressCategorySync, !categoryBar.isTracking else { return }
        let maxX = collectionView.contentSize.width - collectionView.bounds.width
        let section: Int
        if maxX > 0, collectionView.contentOffset.x >= maxX - 1 {
            section = collectionView.numberOfSections - 1
        } else {
            section = stripLayout.section(atOffsetX: collectionView.contentOffset.x)
        }
        if section != categoryBar.selectedIndex {
            categoryBar.setSelectedIndex(section)
        }
    }

    // MARK: Skin tones

    @objc private func handleLongPress(_ gr: UILongPressGestureRecognizer) {
        guard let cv = gr.view as? UICollectionView else { return }
        let point = gr.location(in: self)
        switch gr.state {
        case .began:
            guard let indexPath = cv.indexPathForItem(at: gr.location(in: cv)),
                  let item = baseItem(at: indexPath, in: cv) else { return }
            longPressItem = (item, indexPath, cv)
            guard item.supportsSkinTones else { return }
            // Stop the strip from scrolling under the finger while choosing.
            cv.panGestureRecognizer.isEnabled = false
            cv.panGestureRecognizer.isEnabled = true
            if beginSkinTonePicker(at: indexPath, in: cv) {
                onLongPressFeedback?()
            }
        case .changed:
            guard !tonePicker.isHidden else { return }
            selectSkinToneOption(tonePicker.index(atSuperviewPoint: point))
        case .ended:
            defer { longPressItem = nil }
            guard let pressed = longPressItem else { return }
            if !tonePicker.isHidden {
                // Slide-and-release: releasing far away from the callout cancels.
                commitSkinTonePicker(accept: tonePicker.frame.insetBy(dx: -24, dy: -60).contains(point))
            } else if !pressed.item.supportsSkinTones,
                      pressed.collection.indexPathForItem(at: gr.location(in: pressed.collection)) == pressed.indexPath,
                      let glyph = glyph(at: pressed.indexPath, in: pressed.collection) {
                // Long-press without tones inserts on release, like a slow tap.
                insert(glyph)
            }
        case .cancelled, .failed:
            tonePicker.hide()
            longPressItem = nil
        default:
            break
        }
    }

    /// Shows the tone callout for the emoji at `indexPath`: one row of 6 for single-person emoji, the
    /// two-person picker for multi-person emoji. Returns false when the emoji has no tones.
    @discardableResult
    private func beginSkinTonePicker(at indexPath: IndexPath, in cv: UICollectionView) -> Bool {
        guard let item = baseItem(at: indexPath, in: cv), item.supportsSkinTones,
              let cell = cv.cellForItem(at: indexPath) else { return false }
        cell.isHighlighted = false
        let anchor = cell.convert(cell.bounds, to: self)
        let current = glyph(at: indexPath, in: cv) ?? item.glyph
        if item.isMultiPerson {
            showPairPicker(for: item, current: current, anchor: anchor)
        } else if let tones = item.tones {
            let options = [item.glyph] + tones
            singlePickerItem = item
            tonePicker.show(options: options, selectedIndex: options.firstIndex(of: current) ?? 0, anchor: anchor, in: bounds)
            bringSubviewToFront(tonePicker)
        }
        return true
    }

    /// Opens the tone picker for a base emoji in the strip (the long-press path; also used by tests).
    @discardableResult
    func showSkinTonePicker(forBaseGlyph glyph: String) -> Bool {
        guard mode == .browse,
              let section = catalog.categories.firstIndex(where: { $0.items.contains { $0.glyph == glyph } }),
              let item = catalog.categories[section].items.firstIndex(where: { $0.glyph == glyph }) else { return false }
        let indexPath = IndexPath(item: item, section: section + 1)
        stripMomentum.stop()
        collectionView.scrollToItem(at: indexPath, at: .centeredHorizontally, animated: false)
        collectionView.layoutIfNeeded()
        return beginSkinTonePicker(at: indexPath, in: collectionView)
    }

    /// Options of the visible single-person tone callout (default first), nil when hidden.
    var skinTonePickerOptions: [String]? { tonePicker.isHidden ? nil : tonePicker.options }
    var activePairPicker: EmojiPairTonePicker? { pairPicker }

    func selectSkinToneOption(_ index: Int) {
        guard !tonePicker.isHidden else { return }
        if tonePicker.select(index) {
            onSelectionTick?()
        }
    }

    /// Inserts (and remembers) the highlighted tone of the single-person callout, or just closes it.
    func commitSkinTonePicker(accept: Bool = true) {
        guard !tonePicker.isHidden else { return }
        let options = tonePicker.options
        let idx = tonePicker.selectedIndex
        tonePicker.hide()
        guard accept, options.indices.contains(idx), let item = singlePickerItem else { return }
        singlePickerItem = nil
        let chosen = options[idx]
        onKeyFeedback?(false)
        applyToneChoice(chosen, for: item)
        insert(chosen)
    }


    private func applyToneChoice(_ chosen: String, for item: EmojiItem) {
        store.setPreferredVariant(chosen == item.glyph ? nil : chosen, forBase: item.glyph)
        // The grid now shows the remembered tone for this emoji (Frequently Used keeps exact sequences).
        reconfigureVisibleCells(showing: item)
    }

    private func reconfigureVisibleCells(showing item: EmojiItem) {
        for cv in [collectionView, resultsView] {
            for indexPath in cv.indexPathsForVisibleItems {
                guard let cell = cv.cellForItem(at: indexPath) as? EmojiCell,
                      baseItem(at: indexPath, in: cv) == item,
                      let glyph = glyph(at: indexPath, in: cv) else { continue }
                cell.configure(glyph: glyph, label: item.label, pointSize: pointSize(for: cv), renderer: renderer)
            }
        }
        if mode == .search { updateSearchResults() }
    }

    private func showPairPicker(for item: EmojiItem, current: String, anchor: CGRect) {
        dismissPairPicker()
        let picker = EmojiPairTonePicker(item: item, current: current)
        let size = EmojiPairTonePicker.size
        let x = min(max(4, anchor.midX - size.width / 2), bounds.width - size.width - 4)
        let y = min(max(2, anchor.minY - size.height - 4), bounds.height - size.height - 2)
        picker.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
        picker.onPick = { [weak self] chosen in
            guard let self else { return }
            self.onKeyFeedback?(false)
            self.applyToneChoice(chosen, for: item)
            self.insert(chosen)
            self.dismissPairPicker()
        }
        dismissCatcher.isHidden = false
        bringSubviewToFront(dismissCatcher)
        addSubview(picker)
        pairPicker = picker
    }

    private func dismissPairPicker() {
        pairPicker?.removeFromSuperview()
        pairPicker = nil
        dismissCatcher.isHidden = true
    }

    private func pointSize(for cv: UICollectionView) -> CGFloat {
        cv === resultsView ? resultsPointSize : stripPointSize
    }

    private func momentum(for scrollView: UIScrollView) -> EmojiMomentumScroller? {
        if scrollView === collectionView { return stripMomentum }
        if scrollView === resultsView { return resultsMomentum }
        return nil
    }

    /// Ends any glide in progress (the strip is about to jump, reload or go away).
    func stopGlides() {
        stripMomentum.stop()
        resultsMomentum.stop()
    }

    /// Whether the browse strip is gliding after a flick (tests / diagnostics).
    var isGliding: Bool { stripMomentum.isRunning }
    var stripMomentumForTesting: EmojiMomentumScroller { stripMomentum }
}

// MARK: - Data source / delegate

extension EmojiKeyboardView: UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
    func numberOfSections(in collectionView: UICollectionView) -> Int {
        collectionView === resultsView ? 1 : catalog.categories.count + 1
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        if collectionView === resultsView { return searchResults.count }
        return section == 0 ? recentsSnapshot.count : catalog.categories[section - 1].items.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: EmojiCell.reuseID, for: indexPath) as! EmojiCell
        let glyph = glyph(at: indexPath, in: collectionView) ?? ""
        let label: String?
        if collectionView === resultsView {
            label = searchResultLabels.indices.contains(indexPath.item) ? searchResultLabels[indexPath.item] : nil
        } else {
            label = baseItem(at: indexPath, in: collectionView)?.label
        }
        cell.configure(glyph: glyph, label: label, pointSize: pointSize(for: collectionView), renderer: renderer)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath) -> UICollectionReusableView {
        let header = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: EmojiSectionHeaderView.reuseID, for: indexPath) as! EmojiSectionHeaderView
        let title = indexPath.section == 0 ? EmojiCategory.recentsTitle : catalog.categories[indexPath.section - 1].title
        header.label.text = title.uppercased()
        return header
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let size = pointSize(for: collectionView)
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        for indexPath in indexPaths {
            if let glyph = glyph(at: indexPath, in: collectionView) {
                renderer.requestImage(for: glyph, pointSize: size, scale: scale, completion: nil)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        guard let glyph = glyph(at: indexPath, in: collectionView) else { return }
        onKeyFeedback?(false)
        insert(glyph)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === collectionView { syncCategoryToScroll() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        samplePeakFootprint()
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        // UIKit stops right where the finger lifts; our scroller glides on with UIKit's curve, frame clock or not.
        targetContentOffset.pointee = scrollView.contentOffset
        momentum(for: scrollView)?.start(velocity: Double(velocity.x))
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate, momentum(for: scrollView)?.isRunning != true { samplePeakFootprint() }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        momentum(for: scrollView)?.stop()
        tonePicker.hide()
        dismissPairPicker()
    }

    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        !((collectionView as? EmojiStripCollectionView)?.touchCaughtGlide ?? false)
    }

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        !((collectionView as? EmojiStripCollectionView)?.touchCaughtGlide ?? false)
    }
}

// MARK: - Search vs. the host's text

/// While emoji search is open the letter keys type into the search field, not the host. So when the host's text
/// changes without the keyboard (Messages' send button clearing the field, a tap that moves the cursor), search
/// must end, or every later key goes on into the search field (device report, 2026-11-26).
///
/// The host reports the keyboard's own edits too (echoes arrive 30–120 ms late), so a change only counts as the
/// host's own when its text is none of the states the keyboard put it in: the text when search opened, then that
/// text plus each emoji picked from the results. A late echo may still show an earlier one of those states, but
/// only shortly after a pick and never once the host has shown a later one.
struct EmojiSearchHostWatch {
    /// How long after a pick an echo may still show the text from before it.
    static let echoWindow: CFTimeInterval = 1.0

    /// The host's text before the cursor that the keyboard expects: at search start, then after each pick.
    private var states: [String]
    /// The host's text after the cursor at search start (picks insert at the cursor, so it stays the same).
    private let after: String
    /// The newest of `states` the host has shown: it doesn't go back to an earlier one on its own.
    private var newestSeen = 0
    private var lastInsertTime: CFTimeInterval = -.infinity

    init(before: String?, after: String?) {
        states = [before ?? ""]
        self.after = after ?? ""
    }

    /// The keyboard inserted `text` into the host (an emoji picked from the results).
    mutating func noteInsert(_ text: String, at time: CFTimeInterval) {
        states.append(states[states.count - 1] + text)
        lastInsertTime = time
    }

    /// Whether the host's text and cursor (`before` / `after` the cursor, as the text proxy reads them) show a change
    /// the keyboard didn't make. Records the state the host has caught up to otherwise.
    mutating func isHostChange(before: String?, after: String?, now: CFTimeInterval) -> Bool {
        let before = before ?? ""
        guard (after ?? "") == self.after else { return true }
        let latest = states.count - 1
        if Self.sameText(host: before, expected: states[latest]) {
            newestSeen = latest
            return false
        }
        guard now - lastInsertTime < Self.echoWindow else { return true }
        for index in stride(from: latest - 1, through: newestSeen, by: -1)
        where Self.sameText(host: before, expected: states[index]) {
            newestSeen = index
            return false
        }
        return true
    }

    /// Hosts may hand over only the text near the cursor, and the window can shift as text is added: a non-empty
    /// string matches when one ends with the other. An empty one (a cleared field) matches only an empty one.
    private static func sameText(host: String, expected: String) -> Bool {
        if host == expected { return true }
        guard !host.isEmpty, !expected.isEmpty else { return false }
        return expected.hasSuffix(host) || host.hasSuffix(expected)
    }
}
