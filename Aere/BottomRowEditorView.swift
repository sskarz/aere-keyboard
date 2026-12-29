import SwiftUI
import UIKit

// Layout › Bottom Row: reorder, resize, add and remove the bottom-row keys and pick the key height, on a live
// preview drawn with the keyboard's own keycaps (`KeycapView`) at the keyboard's own frames (`BottomRowSolver`).
// The letter rows are drawn too, but locked.

struct BottomRowEditorView: View {
    @Environment(AppModel.self) private var model
    @State private var selected: BottomRowKey?
    /// iPhone Duo: which of its two keyboards the preview shows (starts on the one in use).
    @State private var posture: PreviewPosture = DeviceModel.isUnfolded ? .unfolded : .closed
    private let isFoldable = DeviceModel.isFoldable

    var body: some View {
        let settings = model.settings
        let layout = settings.effectiveBottomRow
        let needsGlobe = settings.keyboardNeedsGlobe
        StyledPage(title: Page.bottomRow.title) {
            // The unfolded preview is the 800pt landscape keyboard, so it follows the landscape split setting.
            StyledSection(title: "Preview", footer: previewFooter(split: settings.splitKeyboardLandscape)) {
                if isFoldable {
                    ChipPicker(options: PreviewPosture.allCases, selection: posture, title: \.title,
                               identifier: { "bottomRow.posture.\($0.rawValue)" }) { posture = $0 }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                }
                BottomRowPreviewEditor(layout: layout, needsGlobe: needsGlobe, posture: isFoldable ? posture : .closed,
                                       splitEnabled: settings.splitKeyboardLandscape, selected: $selected) { save($0) }
                    .padding(12)
                if let selected, layout.contains(selected) {
                    SelectedKeyControls(kind: selected, layout: layout, needsGlobe: needsGlobe,
                                        onChange: { save($0) }, onRemoved: { self.selected = nil })
                }
            }

            StyledSection(title: "Add Keys",
                          footer: layout.canAddKey ? nil : "Make a key narrower to make room for another.") {
                let missing = BottomRowLayout.optionalKeys.filter { !layout.contains($0) }
                if missing.isEmpty {
                    Text("Every key is in the row.")
                        .font(.subheadline).foregroundStyle(.inkSecondary)
                        .rowPadding()
                } else {
                    ForEach(missing) { kind in
                        Button {
                            var next = layout
                            if next.add(kind) {
                                save(next)
                                selected = kind
                            }
                        } label: {
                            HStack(spacing: 12) {
                                KeyGlyphTile(kind: kind)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Add \(kind.title)").font(.body).foregroundStyle(.ink)
                                    Text(kind.editorHint).font(.footnote).foregroundStyle(.inkSecondary)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "plus").font(.body.weight(.bold)).foregroundStyle(.brandAccent)
                            }
                            .rowPadding()
                            .contentShape(Rectangle())
                        }
                        .styledRowButton()
                        .disabled(!layout.canAddKey)
                        .accessibilityIdentifier("bottomRow.add.\(kind.rawValue)")
                    }
                }
            }

            StyledSection(title: "Key Height",
                          footer: "Makes every key row taller or shorter, on the letters, numbers and symbols pages. M is the iPhone's own height.") {
                ChipPicker(options: KeyHeightPreset.allCases, selection: layout.heightPreset, title: \.rawValue,
                           accessibilityTitle: \.title, identifier: { "bottomRow.height.\($0.rawValue)" }) { preset in
                    var next = layout
                    next.heightPreset = preset
                    save(next)
                }
                .rowPadding()
            }

            StyledSection(footer: "Changes show the next time the keyboard appears, and right away in Try It.") {
                Button {
                    selected = nil
                    settings.bottomRowLayout = nil
                } label: {
                    HStack {
                        Text("Reset to Default")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(settings.bottomRowLayout != nil ? AnyShapeStyle(.brandAccent) : AnyShapeStyle(.inkSecondary))
                        Spacer()
                    }
                    .rowPadding()
                    .contentShape(Rectangle())
                }
                .styledRowButton()
                .disabled(settings.bottomRowLayout == nil)
                .accessibilityIdentifier("bottomRow.reset")
            }
        }
        .onAppear { settings.reload() }
    }

    private func previewFooter(split: Bool) -> String {
        let editing = "Touch and hold a key, then slide it to move it. Drag the line between two keys to resize them, or tap a key for more. The letter rows stay as they are."
        guard isFoldable else { return editing }
        if posture == .unfolded && split {
            return "Unfolded, the split keyboard keeps your order with Apple's key sizes: keys before the space bar go on the left, keys after it on the right. Tap a key to move it; sizes are set on the Closed keyboard."
        }
        return editing + " Unfolded, the keyboard keeps this order with Apple's key sizes, full or split."
    }

    private func save(_ layout: BottomRowLayout) {
        model.settings.bottomRowLayout = layout.validated(needsGlobe: model.settings.keyboardNeedsGlobe)
    }
}

// MARK: - Preview + direct manipulation

/// Which keyboard the preview shows. iPhone Duo has two: the cover-screen keyboard (where the sizes apply) and
/// the unfolded one (full, or split when Split in Landscape is on: the user's order with Apple's widths for it).
enum PreviewPosture: String, CaseIterable, Identifiable {
    case closed
    case unfolded

    var id: String { rawValue }
    var title: String { self == .closed ? "Closed" : "Unfolded" }
}

/// The keyboard preview: letter rows (locked), and the bottom row you can rearrange. The keyboard is laid out at
/// its real width (the iPhone's keyboard, the Duo's 452pt cover keyboard or its 800pt unfolded one) and scaled
/// to fit the card. Gestures edit a live copy that snaps to whole positions and half units; it's saved when the
/// finger lifts. The split keyboard ignores sizes, so there only taps (select) work.
private struct BottomRowPreviewEditor: View {
    let layout: BottomRowLayout
    let needsGlobe: Bool
    let posture: PreviewPosture
    let splitEnabled: Bool
    @Binding var selected: BottomRowKey?
    let onCommit: (BottomRowLayout) -> Void

    /// The row while a finger is down (nil otherwise).
    @State private var live: BottomRowLayout?
    @State private var dragBase: BottomRowLayout?
    @State private var dragging: BottomRowKey?
    /// True while a reorder or resize gesture is alive; SwiftUI resets it when the gesture ends OR is cancelled
    /// (e.g. another recognizer took the touch), which `onEnded` alone never reports.
    @GestureState private var gestureAlive = false
    @State private var cardWidth: CGFloat = 360
    @Environment(\.colorScheme) private var colorScheme

    private var shown: BottomRowLayout { live ?? layout }

    /// How much the keyboard is scaled down to fit the card.
    private var scale: CGFloat { min(1, cardWidth / max(keyboardWidth, 200)) }

    /// Width of the keyboard being previewed, in keyboard points.
    private var keyboardWidth: CGFloat {
        switch posture {
        case .unfolded: return DeviceModel.unfoldedKeyboardWidth
        case .closed: return DeviceModel.closedKeyboardWidth(fallback: cardWidth)
        }
    }

    private func geometry(_ layout: BottomRowLayout) -> PreviewGeometry {
        PreviewGeometry(keyboardWidth: keyboardWidth, layout: layout.validated(needsGlobe: needsGlobe),
                        split: posture == .unfolded && splitEnabled)
    }

    var body: some View {
        let geometry = geometry(shown)
        let interactive = !geometry.metrics.isSplit
        ZStack(alignment: .topLeading) {
            KeycapPreview(keys: geometry.keys(lifted: dragging, selected: selected), dark: colorScheme == .dark,
                          cornerRadius: geometry.metrics.keyCornerRadius,
                          keyColors: AppGroupConfig.keyColorTheme.palette) // follows Keyboard Look
                .frame(width: geometry.width, height: geometry.height)
                .accessibilityHidden(true)

            ForEach(Array(geometry.bottom.enumerated()), id: \.offset) { index, frame in
                keyTarget(frame, geometry: geometry, interactive: interactive)
            }
            if interactive {
                ForEach(Array(geometry.bottom.indices.dropLast()), id: \.self) { index in
                    seamHandle(after: index, geometry: geometry)
                }
            }
            if let selected, BottomRowLayout.isRemovable(selected),
               let frame = geometry.bottom.first(where: { $0.key == selected }) {
                removeBadge(for: selected, at: frame.visualFrame, scale: scale)
            }
        }
        .frame(width: geometry.width, height: geometry.height, alignment: .topLeading)
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: geometry.width * scale, height: geometry.height * scale, alignment: .topLeading)
        // On-screen (scaled) points; gestures divide by `scale` to get keyboard points.
        .coordinateSpace(.named(Self.space))
        // Takes exactly the width the card offers (minWidth 0: the keys never push it wider).
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .center)
        .background(alignment: .top) {
            // Measures the width the card offers, independently of the preview's own size.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 1)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { new in
                    if abs(new - cardWidth) > 0.5 { cardWidth = new }
                }
        }
        .sensoryFeedback(.selection, trigger: live)
        .onChange(of: gestureAlive) { _, alive in
            guard !alive else { return }
            // A cancelled gesture leaves its live copy behind: drop it (onEnded, when it runs, has already
            // committed and cleared it by the time this runs).
            DispatchQueue.main.async {
                if live != nil || dragging != nil { cancelGesture() }
            }
        }
        // iOS 26's swipe-back-from-anywhere would take a sideways drag of a key (and cancel it) whenever it wins
        // the race against the long press, which under load it can. Back stays on the edge swipe and the button.
        .background(ContentSwipeBackBlocker())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bottomRow.preview")
    }

    private static let space = "bottomRowPreview"

    // MARK: Keys

    @ViewBuilder
    private func keyTarget(_ frame: BottomRowFrame, geometry: PreviewGeometry, interactive: Bool) -> some View {
        let kind = frame.key
        let target = Rectangle()
            .fill(Color.clear)
            .contentShape(Rectangle())
            .frame(width: frame.visualFrame.width, height: frame.visualFrame.height)
            .offset(x: frame.visualFrame.minX, y: frame.visualFrame.minY)
            .onTapGesture { selected = selected == kind ? nil : kind }
        if frame.isRightHalf {
            // The split space bar's second half: the same key, one VoiceOver element.
            target.accessibilityHidden(true)
        } else if interactive {
            accessible(target.gesture(reorderGesture(kind)), kind: kind)
        } else {
            accessible(target, kind: kind)
        }
    }

    private func reorderGesture(_ kind: BottomRowKey) -> some Gesture {
        LongPressGesture(minimumDuration: 0.25)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)))
            .updating($gestureAlive) { value, alive, _ in
                if case .second(true, _) = value { alive = true }
            }
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                if dragging == nil {
                    dragging = kind
                    selected = kind
                    dragBase = layout
                    live = layout
                }
                guard let drag, let base = dragBase else { return }
                live = reordered(base, moving: kind, previewX: drag.location.x)
            }
            .onEnded { value in
                // The drop decides, not the last move event that happened to be processed: under load SwiftUI can
                // coalesce or skip move events, so the live preview may lag the finger. Also covers a drop that
                // arrives with no move event at all.
                if case .second(true, let drag?) = value {
                    let base = dragBase ?? layout
                    live = reordered(base, moving: kind, previewX: drag.location.x)
                }
                finishGesture()
            }
    }

    private func accessible(_ view: some View, kind: BottomRowKey) -> some View {
        let units = shown.units(of: kind) ?? 0
        let index = shown.kinds.firstIndex(of: kind) ?? 0
        return view
            .accessibilityElement()
            .accessibilityLabel(kind.title)
            .accessibilityValue("\(Self.unitsText(units)) wide, \(index + 1) of \(shown.keys.count)")
            .accessibilityHint("Swipe up or down to make it wider or narrower.")
            .accessibilityAddTraits(selected == kind ? [.isButton, .isSelected] : .isButton)
            .accessibilityAdjustableAction { direction in
                var next = layout
                switch direction {
                case .increment: if next.resize(kind, steps: 1) { onCommit(next) }
                case .decrement: if next.resize(kind, steps: -1) { onCommit(next) }
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Move Left") { move(kind, by: -1) }
            .accessibilityAction(named: "Move Right") { move(kind, by: 1) }
            .accessibilityActions {
                if BottomRowLayout.isRemovable(kind) {
                    Button("Remove") { remove(kind) }
                }
            }
            .accessibilityIdentifier("bottomRow.key.\(kind.rawValue)")
    }

    /// Where the dragged key lands for a finger at `previewX` (on-screen points in the scaled preview): see
    /// `BottomRowSolver.reordered`, measured on the row as it was when the drag began.
    private func reordered(_ base: BottomRowLayout, moving kind: BottomRowKey, previewX: CGFloat) -> BottomRowLayout {
        BottomRowSolver.reordered(base, moving: kind,
                                  dropX: BottomRowSolver.keyboardX(previewX: previewX, scale: scale),
                                  frames: geometry(base).bottom)
    }

    private func move(_ kind: BottomRowKey, by offset: Int) {
        guard let index = layout.kinds.firstIndex(of: kind) else { return }
        var next = layout
        next.move(from: index, to: index + offset)
        if next != layout { onCommit(next) }
    }

    private func remove(_ kind: BottomRowKey) {
        var next = layout
        if next.remove(kind) {
            selected = nil
            onCommit(next)
        }
    }

    private func finishGesture() {
        if let live, live != layout { onCommit(live) }
        cancelGesture()
    }

    /// Drops the live copy without saving (the gesture was cancelled, or has been committed).
    private func cancelGesture() {
        live = nil
        dragBase = nil
        dragging = nil
    }

    // MARK: Seams (resize)

    private func seamHandle(after index: Int, geometry: PreviewGeometry) -> some View {
        let left = geometry.bottom[index].visualFrame
        let right = geometry.bottom[index + 1].visualFrame
        let x = (left.maxX + right.minX) / 2
        let hitWidth: CGFloat = 18
        func resized(_ base: BottomRowLayout, by translation: CGFloat) -> BottomRowLayout {
            BottomRowSolver.resized(base, edgeAfter: index, previewDistance: translation, scale: scale,
                                    pitch: geometry.metrics.keyPitch)
        }
        let resize = DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .updating($gestureAlive) { _, alive, _ in alive = true }
            .onChanged { value in
                if dragBase == nil {
                    dragBase = layout
                    live = layout
                }
                guard let base = dragBase else { return }
                live = resized(base, by: value.translation.width)
            }
            .onEnded { value in
                // As for reordering: the edge goes where the finger lifted.
                live = resized(dragBase ?? layout, by: value.translation.width)
                finishGesture()
            }
        return ZStack {
            Capsule()
                .fill(ScribbleKit.ink.opacity(dragBase != nil && dragging == nil ? 0.8 : 0.25))
                .frame(width: 2.5, height: left.height * 0.45)
        }
        .frame(width: hitWidth, height: left.height + 8)
        .contentShape(Rectangle())
        .offset(x: x - hitWidth / 2, y: left.minY - 4)
        .highPriorityGesture(resize)
        .accessibilityHidden(true)
    }

    /// The × on the selected key, kept at the same on-screen size however much the preview is scaled down.
    private func removeBadge(for kind: BottomRowKey, at frame: CGRect, scale: CGFloat) -> some View {
        let s = 1 / max(scale, 0.3)
        return Button { remove(kind) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10 * s, weight: .heavy))
                .foregroundStyle(ScribbleKit.paper)
                .frame(width: 22 * s, height: 22 * s)
                .background(Circle().fill(ScribbleKit.accent))
                .overlay(Circle().stroke(ScribbleKit.paper, lineWidth: 1.5 * s))
                .frame(width: 34 * s, height: 34 * s)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: frame.maxX - 20 * s, y: frame.minY - 14 * s)
        .accessibilityLabel("Remove \(kind.title)")
        .accessibilityIdentifier("bottomRow.removeBadge")
    }

    static func unitsText(_ units: Double) -> String {
        let number = units == units.rounded() ? String(Int(units)) : String(format: "%.1f", units)
        return units == 1 ? "1 key" : "\(number) keys"
    }
}

/// Key frames of the preview: the keyboard's own metrics and `BottomRowSolver`, at the keyboard's own width. The
/// letter rows follow `NativeKeyboardGridView` (standard, or the unfolded split clusters with G and V twice).
struct PreviewGeometry {
    let width: CGFloat
    let metrics: KeyboardLayoutMetrics
    let letterKeys: [(id: String, kind: NativeKeyKind, frame: CGRect)]
    let bottom: [BottomRowFrame]

    var height: CGFloat { metrics.gridHeight }

    init(keyboardWidth rawWidth: CGFloat, layout: BottomRowLayout, split: Bool) {
        let width = max(rawWidth, 200)
        self.width = width
        let m = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: split,
                                              keyHeightOffset: CGFloat(layout.heightPreset.keyHeightOffset))
        metrics = m
        let top = m.gridTopInset
        let y2 = top + m.rowPitch, y3 = top + 2 * m.rowPitch, y4 = top + 3 * m.rowPitch
        let rows = KeyboardLayoutData.letterRows
        var keys: [(String, NativeKeyKind, CGRect)] = []
        func key(_ id: String, _ kind: NativeKeyKind, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat? = nil) {
            keys.append((id, kind, CGRect(x: x, y: y, width: w ?? m.keyWidth, height: m.keyHeight)))
        }
        func letter(_ ch: String, top: Bool = false) -> NativeKeyKind { .character(raw: ch, isTopRowLetter: top) }

        if m.isSplit {
            let left = m.sideMargin, right = width - m.sideMargin, p = m.keyPitch
            let r2Left = left + 0.5 * p
            for (i, ch) in rows[0].prefix(5).enumerated() { key("l.\(ch)", letter(ch, top: true), left + CGFloat(i) * p, top) }
            for (i, ch) in rows[0].suffix(5).enumerated() { key("l.\(ch)", letter(ch, top: true), m.splitRightRow1MinX + CGFloat(i) * p, top) }
            for (i, ch) in rows[1].prefix(5).enumerated() { key("l.\(ch)", letter(ch), r2Left + CGFloat(i) * p, y2) }
            for (i, ch) in ["g", "h", "j", "k", "l"].enumerated() { key("r.\(ch)", letter(ch), m.splitRightRow2MinX + CGFloat(i) * p, y2) }
            key("l.shift", .shift, left, y3, m.shiftWidth)
            for (i, ch) in ["z", "x", "c", "v"].enumerated() { key("l.\(ch)", letter(ch), r2Left + p + CGFloat(i) * p, y3) }
            for (i, ch) in ["v", "b", "n", "m"].enumerated() { key("r.\(ch)", letter(ch), m.splitRightRow2MinX + CGFloat(i) * p, y3) }
            key("l.delete", .delete, right - m.shiftWidth, y3, m.shiftWidth)
            bottom = BottomRowSolver.split(layout, metrics: m, width: width, y: y4, bottomHit: m.gridHeight)
        } else {
            func row1X(_ i: Int) -> CGFloat { m.sideMargin + CGFloat(i) * m.keyPitch }
            func row2X(_ i: Int) -> CGFloat { m.sideMargin + m.keyPitch / 2 + CGFloat(i) * m.keyPitch }
            for (i, ch) in rows[0].enumerated() { key("l.\(ch)", letter(ch, top: true), row1X(i), top) }
            for (i, ch) in rows[1].enumerated() { key("l.\(ch)", letter(ch), row2X(i), y2) }
            key("l.shift", .shift, m.sideMargin, y3, m.shiftWidth)
            for (i, ch) in rows[2].enumerated() { key("l.\(ch)", letter(ch), row2X(i + 1), y3) }
            key("l.delete", .delete, width - m.sideMargin - m.shiftWidth, y3, m.shiftWidth)
            bottom = BottomRowSolver.standard(layout, metrics: m, width: width, y: y4, bottomHit: m.gridHeight)
        }
        letterKeys = keys.map { (id: $0.0, kind: $0.1, frame: $0.2) }
    }

    func keys(lifted: BottomRowKey?, selected: BottomRowKey?) -> [KeycapPreview.Key] {
        var out = letterKeys.map { KeycapPreview.Key(id: $0.id, kind: $0.kind, frame: $0.frame, locked: true) }
        for frame in bottom {
            out.append(KeycapPreview.Key(id: "b.\(frame.key.rawValue)\(frame.isRightHalf ? ".r" : "")",
                                         kind: frame.key.nativeKind, frame: frame.visualFrame,
                                         lifted: frame.key == lifted, selected: frame.key == selected))
        }
        return out
    }
}

extension BottomRowKey {
    var nativeKind: NativeKeyKind {
        switch self {
        case .pageToggle: return .pageToggle
        case .globe: return .globe
        case .emoji: return .emoji
        case .space: return .space(isRightHalf: false)
        case .period: return .character(raw: ".", isTopRowLetter: false)
        case .comma: return .character(raw: ",", isTopRowLetter: false)
        case .returnKey: return .returnKey
        }
    }

    var editorSymbol: String {
        switch self {
        case .globe: return "globe"
        case .emoji: return "face.smiling"
        case .comma: return "textformat"
        case .period: return "smallcircle.filled.circle"
        default: return "keyboard"
        }
    }

    var editorHint: String {
        switch self {
        case .globe: return "Switches keyboards. iPhone already shows one below the keyboard."
        case .emoji: return "Opens the emoji keyboard."
        case .comma: return "Types a comma. On the letters page only."
        case .period: return "Types a period. Touch and hold for more."
        default: return ""
        }
    }
}

// MARK: - Swipe back

/// Turns off iOS 26's swipe-back-from-anywhere (`interactiveContentPopGestureRecognizer`) of the navigation stack
/// this view is in while it's on screen, so dragging a key sideways is never taken for "go back". The edge swipe
/// and the back button still work.
private struct ContentSwipeBackBlocker: UIViewRepresentable {
    func makeUIView(context: Context) -> BlockerView { BlockerView() }
    func updateUIView(_ view: BlockerView, context: Context) {}
    static func dismantleUIView(_ view: BlockerView, coordinator: ()) { view.restore() }

    final class BlockerView: UIView {
        private weak var recognizer: UIGestureRecognizer?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard #available(iOS 26.0, *) else { return }
            if window == nil {
                restore()
            } else if recognizer == nil, let navigation = navigationController {
                recognizer = navigation.interactiveContentPopGestureRecognizer
                recognizer?.isEnabled = false
            }
        }

        func restore() {
            recognizer?.isEnabled = true
            recognizer = nil
        }

        private var navigationController: UINavigationController? {
            var responder: UIResponder? = self
            while let next = responder?.next {
                if let controller = next as? UIViewController, let navigation = controller.navigationController {
                    return navigation
                }
                responder = next
            }
            return nil
        }
    }
}

// MARK: - Keycaps (UIKit, the keyboard's own drawing)

/// Draws `KeycapView`s at the given frames over the keyboard platter colour.
struct KeycapPreview: UIViewRepresentable {
    struct Key: Equatable {
        var id: String
        var kind: NativeKeyKind
        var frame: CGRect
        var locked = false
        var lifted = false
        var selected = false
    }

    let keys: [Key]
    let dark: Bool
    let cornerRadius: CGFloat
    /// The look's key colours (Appearance › Keyboard Look); nil: the iPhone keys.
    var keyColors: KeyColorPalette? = nil
    var letterSize: CGFloat = 24.15

    func makeUIView(context: Context) -> KeycapPreviewView { KeycapPreviewView() }

    func updateUIView(_ view: KeycapPreviewView, context: Context) {
        view.update(keys: keys, dark: dark, cornerRadius: cornerRadius, keyColors: keyColors, letterSize: letterSize)
    }
}

final class KeycapPreviewView: UIView {
    private var caps: [String: KeycapView] = [:]
    private var lastKeys: [KeycapPreview.Key] = []
    private var lastDark: Bool?
    private var lastKeyColors: KeyColorPalette?
    /// The hatched shadow under coloured keys.
    private var shadowLayer: KeyInkShadowLayer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        clipsToBounds = true
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The system keyboard platter (sampled, see `NativeKeyboardPalette`).
    static func platter(dark: Bool) -> UIColor {
        dark ? UIColor(red: 34 / 255, green: 34 / 255, blue: 35 / 255, alpha: 1)
             : UIColor(red: 226 / 255, green: 227 / 255, blue: 232 / 255, alpha: 1)
    }

    /// What lies behind the keys in a look: the platter, or the Black look's black.
    static func background(_ keyColors: KeyColorPalette?, dark: Bool) -> UIColor {
        keyColors?.finish == .flat ? .black : platter(dark: dark)
    }

    func update(keys: [KeycapPreview.Key], dark: Bool, cornerRadius: CGFloat, keyColors: KeyColorPalette? = nil,
                letterSize: CGFloat = 24.15) {
        guard keys != lastKeys || dark != lastDark || keyColors != lastKeyColors else { return }
        if keyColors != lastKeyColors {
            // New colours: new keycaps (a keycap's colours are fixed when it is made, as in the keyboard).
            caps.values.forEach { $0.removeFromSuperview() }
            caps.removeAll()
            lastKeys = []
        }
        let animate = !lastKeys.isEmpty && dark == lastDark && !UIAccessibility.isReduceMotionEnabled
        lastKeys = keys
        lastDark = dark
        lastKeyColors = keyColors
        backgroundColor = Self.background(keyColors, dark: dark)
        updateShadow(keys: keys, dark: dark, cornerRadius: cornerRadius, keyColors: keyColors)

        let ids = Set(keys.map(\.id))
        for (id, cap) in caps where !ids.contains(id) {
            cap.removeFromSuperview()
            caps[id] = nil
        }
        let changes = {
            for key in keys {
                let cap: KeycapView
                if let existing = self.caps[key.id] {
                    cap = existing
                } else {
                    cap = KeycapView(kind: key.kind, cornerRadius: cornerRadius, isGhost: false, keyColors: keyColors)
                    cap.frame = key.frame
                    self.addSubview(cap)
                    self.caps[key.id] = cap
                }
                cap.transform = key.lifted ? CGAffineTransform(scaleX: 1.08, y: 1.08) : .identity
                cap.bounds = CGRect(origin: .zero, size: key.frame.size)
                cap.center = CGPoint(x: key.frame.midX, y: key.frame.midY)
                cap.alpha = key.locked ? 0.55 : 1
                cap.layer.zPosition = key.lifted ? 10 : 0
                Self.showRing(key.selected, on: cap, cornerRadius: cornerRadius, dark: dark)
                Self.configure(cap, kind: key.kind, dark: dark, letterSize: letterSize)
            }
        }
        if animate {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
        } else {
            changes()
        }
    }

    /// The ring round the selected key, a layer of its own: the key's border is Increase Contrast's in the Black look.
    private static func showRing(_ shown: Bool, on cap: KeycapView, cornerRadius: CGFloat, dark: Bool) {
        let name = "selection"
        let existing = cap.layer.sublayers?.first { $0.name == name }
        guard shown else { existing?.removeFromSuperlayer(); return }
        let ring = existing ?? {
            let l = CALayer()
            l.name = name
            l.zPosition = 1
            l.borderWidth = 2
            l.cornerCurve = .continuous
            cap.layer.addSublayer(l)
            return l
        }()
        ring.frame = cap.bounds
        ring.cornerRadius = cornerRadius
        ring.borderColor = ScribbleKit.Swatch.accent.resolved(dark ? .dark : .light).cgColor
    }

    /// The hatched shadow under hand-drawn keys, at their resting frames (none for the other looks).
    private func updateShadow(keys: [KeycapPreview.Key], dark: Bool, cornerRadius: CGFloat, keyColors: KeyColorPalette?) {
        guard let keyColors, keyColors.finish == .ink else {
            shadowLayer?.removeFromSuperlayer()
            shadowLayer = nil
            return
        }
        let shadow = shadowLayer ?? {
            let l = KeyInkShadowLayer()
            layer.insertSublayer(l, at: 0)
            shadowLayer = l
            return l
        }()
        let shapes = keys.filter { !$0.lifted }.map {
            KeyInkShadowLayer.KeyShape(frame: $0.frame, seed: KeyInkPaths.seed(for: $0.kind), radius: cornerRadius)
        }
        shadow.update(bounds: CGRect(x: 0, y: 0, width: 2000, height: 1000), keys: shapes, // clipped by the view
                      color: keyColors.colors(dark: dark).shadowColor, dark: dark, scale: traitCollection.displayScale)
        shadow.opacity = keys.contains { $0.locked } ? 0.55 : 1
    }

    /// The same glyphs the keyboard draws (see `NativeKeyboardGridView.refreshKeyAppearance`), at the
    /// keyboard's iPhone sizes.
    static func configure(_ cap: KeycapView, kind: NativeKeyKind, dark: Bool, letterSize: CGFloat = 24.15) {
        switch kind {
        case .character(let raw, _):
            let isLetter = raw.first?.isLetter == true
            cap.configure(text: raw, symbolName: nil, fontSize: isLetter ? letterSize : 21.75,
                          opticalYOffset: isLetter ? -0.5 : 0.33, isDarkMode: dark)
        case .shift:
            cap.configure(text: nil, symbolName: "shift", symbolPointSize: 19, isDarkMode: dark)
        case .delete:
            cap.configure(text: nil, symbolName: "delete.left", symbolPointSize: 19, isDarkMode: dark)
        case .pageToggle, .symbolToggle:
            cap.configure(text: "123", symbolName: nil, fontSize: 18.25, isDarkMode: dark)
        case .globe:
            cap.configure(text: nil, symbolName: "globe", symbolPointSize: 19, isDarkMode: dark)
        case .emoji:
            cap.configure(text: nil, symbolName: "face.smiling", symbolPointSize: 19, isDarkMode: dark)
        case .mic:
            cap.configure(text: nil, symbolName: "mic", symbolPointSize: 19, isDarkMode: dark)
        case .space:
            cap.configure(text: nil, symbolName: nil, isDarkMode: dark)
        case .returnKey:
            cap.configure(text: nil, symbolName: "return", symbolPointSize: 19, isDarkMode: dark)
        }
    }
}

// MARK: - Selected key

/// Buttons for the key tapped in the preview: move it, resize it, remove it.
private struct SelectedKeyControls: View {
    let kind: BottomRowKey
    let layout: BottomRowLayout
    let needsGlobe: Bool
    let onChange: (BottomRowLayout) -> Void
    let onRemoved: () -> Void

    var body: some View {
        let index = layout.kinds.firstIndex(of: kind) ?? 0
        let units = layout.units(of: kind) ?? 0
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(kind.title).font(.body.weight(.semibold)).foregroundStyle(.ink)
                Spacer()
                Text("\(BottomRowPreviewEditor.unitsText(units)) wide")
                    .font(.subheadline).foregroundStyle(.inkSecondary)
                    .accessibilityIdentifier("bottomRow.selectedWidth")
            }
            HStack(spacing: 8) {
                control("arrow.left", "Move Left", id: "bottomRow.moveLeft", enabled: index > 0) {
                    var next = layout
                    next.move(from: index, to: index - 1)
                    onChange(next)
                }
                control("arrow.right", "Move Right", id: "bottomRow.moveRight", enabled: index < layout.keys.count - 1) {
                    var next = layout
                    next.move(from: index, to: index + 1)
                    onChange(next)
                }
                control("minus", "Narrower", id: "bottomRow.narrower", enabled: canResize(-1)) {
                    var next = layout
                    if next.resize(kind, steps: -1) { onChange(next) }
                }
                control("plus", "Wider", id: "bottomRow.wider", enabled: canResize(1)) {
                    var next = layout
                    if next.resize(kind, steps: 1) { onChange(next) }
                }
                if BottomRowLayout.isRemovable(kind) {
                    control("trash", "Remove", id: "bottomRow.remove", enabled: true) {
                        var next = layout
                        if next.remove(kind) {
                            onRemoved()
                            onChange(next)
                        }
                    }
                }
            }
        }
        .rowPadding()
    }

    private func canResize(_ steps: Int) -> Bool {
        var copy = layout
        return copy.resize(kind, steps: steps)
    }

    private func control(_ symbol: String, _ title: String, id: String, enabled: Bool,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold))
                .frame(minWidth: 22)
        }
        .secondaryButtonStyle(compact: true)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

// MARK: - Key height

/// A row of rough ink chips, the chosen one outlined in red (S / M / L / XL; Closed / Unfolded).
private struct ChipPicker<Option: Hashable & Identifiable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    var accessibilityTitle: ((Option) -> String)? = nil
    let identifier: (Option) -> String
    let onSelect: (Option) -> Void

    var body: some View {
        HStack(spacing: 10) {
            ForEach(options) { option in
                let isOn = option == selection
                let text = title(option)
                Button { onSelect(option) } label: {
                    Text(text)
                        .font(ScribbleKit.bodyFont(.headline, weight: isOn ? .bold : .semibold))
                        .foregroundStyle(isOn ? ScribbleKit.accent : ScribbleKit.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background {
                            ScribbleRoughRect(seed: ScribbleKit.seed(for: text), cornerRadius: 9, wobble: 0.6, outline: true)
                                .stroke(isOn ? ScribbleKit.accent : ScribbleKit.inkFaint,
                                        style: StrokeStyle(lineWidth: isOn ? 2.2 : 1.4, lineCap: .round))
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityTitle?(option) ?? text)
                .accessibilityAddTraits(isOn ? [.isSelected] : [])
                .accessibilityIdentifier(identifier(option))
            }
        }
    }
}

/// The key's own glyph (",", ".") for punctuation keys, else its SF Symbol, in the app's hand-drawn loop.
private struct KeyGlyphTile: View {
    let kind: BottomRowKey
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 34

    var body: some View {
        if let character = kind.character {
            Text(character)
                .font(.system(size: size * 0.62, weight: .bold))
                .offset(y: -size * 0.1)
                .foregroundStyle(ScribbleKit.ink)
                .frame(width: size, height: size)
                .background {
                    ScribbleLoop(seed: ScribbleKit.seed(for: kind.rawValue), extraTurn: 0.12)
                        .stroke(ScribbleKit.ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                }
                .accessibilityHidden(true)
        } else {
            IconTile(systemName: kind.editorSymbol)
        }
    }
}
