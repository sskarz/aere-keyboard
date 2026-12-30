import SwiftUI
import UIKit

// Views for the features in KeysFeatures.swift: the text-editing panel and the one-handed rail (UIKit, inside the key
// grid) and what they show in the suggestion bar (SwiftUI, inside `KeyboardView`).

// MARK: - A key-like button

/// A key-sized button drawn by hand (Aere's own panel, not a system key): a rough key face with an ink outline and a
/// hatched shadow; pressed, it is pushed onto the shadow and washed with ink; on (Select), scribbled in red. Its paths
/// are built once per size (`InkFaceLayers`). Repeating actions fire on touch-down and then repeat while held (a
/// main-run-loop `Timer`, so it keeps going while the extension's frame clock stalls); the others fire on lift.
final class PanelKeyButton: UIView {
    enum Style { case character, function, accent }

    let action: EditingAction
    var style: Style = .function { didSet { applyColors() } }
    var isEnabled = true { didSet { applyColors(); updateAccessibility() } }
    var isOn = false { didSet { applyColors(); updateAccessibility() } }
    var onFire: ((EditingAction) -> Void)?
    var onTouchDown: (() -> Void)?

    private let label = UILabel()
    private let icon = UIImageView()
    /// The look the icon was made for; nil until the first layout, when the button is in the keyboard and knows its look.
    private var iconLook: KeyboardLook?
    private var faceLook = KeyboardLook.iPhone
    /// The hand-drawn face (scribble), or the smooth one of the clean and glass looks.
    private(set) var inkLayers: InkFaceLayers?
    private var isPressed = false { didSet { applyColors() } }
    private var repeatTimer: Timer?
    private var touchDownTime: CFTimeInterval = 0

    static let repeatDelay: TimeInterval = 0.4
    static let repeatInterval: TimeInterval = 0.08

    init(action: EditingAction) {
        self.action = action
        super.init(frame: .zero)
        let ink = InkFaceLayers(seed: KeyboardView.inkSeed(action.rawValue), cornerRadius: 9)
        ink.install(in: layer)
        inkLayers = ink
        backgroundColor = KeyboardTouchSurface.color // never fully transparent: iOS drops touches there
        isMultipleTouchEnabled = false
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.font = .systemFont(ofSize: 15, weight: .regular)
        icon.contentMode = .center
        addSubview(label)
        addSubview(icon)
        if action.systemImage != nil {
            label.isHidden = true
        } else {
            label.text = action.title
            icon.isHidden = true
        }
        isAccessibilityElement = true
        accessibilityLabel = action.accessibilityLabel
        accessibilityIdentifier = "keyboard.editing.\(action.rawValue)"
        updateAccessibility()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self, UITraitDisplayScale.self,
                                 KeyboardLookTrait.self]) { (self: PanelKeyButton, _) in self.applyColors() }
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if faceLook != traitCollection.keyboardLook { applyColors() }
        showIcon()
        inkLayers?.layout(in: bounds)
        label.frame = bounds.insetBy(dx: 4, dy: 0)
        icon.frame = bounds
        applyPush()
    }

    /// scribble: the hand-drawn icon (`InkIcon`), else the symbol.
    private func showIcon() {
        let look = traitCollection.keyboardLook
        guard let symbol = action.systemImage, iconLook?.isDrawn != look.isDrawn else { return }
        icon.image = InkIcon.image(symbol, size: 18, lineWidth: 1.6, look: look)
        iconLook = look
    }

    private func applyPush() {
        let p: CGFloat = isPressed && isEnabled ? (inkLayers?.pressOffset ?? 0) : 0
        let t = CGAffineTransform(translationX: p, y: p)
        label.transform = t
        icon.transform = t
    }

    private func updateAccessibility() {
        var traits: UIAccessibilityTraits = .button
        if !isEnabled { traits.insert(.notEnabled) }
        if isOn { traits.insert(.selected) }
        accessibilityTraits = traits
    }

    private func applyColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let fg = NativeKeyboardPalette.label(dark: dark)
        let fill: UIColor
        switch style {
        case .character, .accent: fill = NativeKeyboardPalette.keyFill(dark: dark)
        case .function: fill = NativeKeyboardPalette.grayKeyFill(dark: dark)
        }
        let pressed = isPressed && isEnabled
        let look = traitCollection.keyboardLook
        faceLook = look
        if iconLook != nil { showIcon() }
        inkLayers?.apply(isOn ? .selected : .card, pressed: pressed, dark: dark,
                         highContrast: traitCollection.accessibilityContrast == .high, faceColor: fill,
                         scale: max(1, traitCollection.displayScale), look: look)
        inkLayers?.setEnabled(isEnabled)
        applyPush()
        label.textColor = fg
        icon.tintColor = fg
        let alpha: CGFloat = isEnabled ? 1 : 0.35
        label.alpha = alpha
        icon.alpha = alpha
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isEnabled else { return }
        isPressed = true
        touchDownTime = CACurrentMediaTime()
        onTouchDown?()
        guard action.repeats else { return }
        onFire?(action)
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: Self.repeatDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startRepeating() }
        }
    }

    private func startRepeating() {
        guard isPressed else { return }
        repeatTimer = Timer.scheduledTimer(withTimeInterval: Self.repeatInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPressed, self.isEnabled else { self?.stopRepeating(); return }
                self.onFire?(self.action)
            }
        }
    }

    func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let wasPressed = isPressed
        isPressed = false
        stopRepeating()
        guard wasPressed, !action.repeats, let touch = touches.first,
              bounds.insetBy(dx: -24, dy: -24).contains(touch.location(in: self)) else { return }
        onFire?(action)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let wasPressed = isPressed
        isPressed = false
        stopRepeating()
        // Salvage a short tap that a system gesture recognizer claimed (as the key grid does).
        if wasPressed, !action.repeats, CACurrentMediaTime() - touchDownTime < 0.6 { onFire?(action) }
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        onFire?(action)
        return true
    }
}

// MARK: - Text-editing panel

/// Replaces the keys (over the key grid) while it is open: arrows, word and line jumps, Select, Select All, Copy, Cut,
/// Paste, Clear All, delete and ABC. Laid out on the keys' own rows so it sits where the keys were.
final class KeyboardEditingPanelView: UIView {
    var onAction: ((EditingAction) -> Void)?
    var onHaptic: (() -> Void)?

    /// Rows top to bottom, as on the keys.
    static let rows: [[EditingAction]] = [
        [.lineStart, .up, .lineEnd, .copy],
        [.left, .select, .right, .cut],
        [.wordLeft, .down, .wordRight, .paste],
        [.close, .selectAll, .clearAll, .delete],
    ]

    private var buttons: [EditingAction: PanelKeyButton] = [:]
    private var lastLayout: (metrics: KeyboardLayoutMetrics, top: CGFloat, size: CGSize)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTouchSurface.color // never fully transparent: iOS drops touches there
        isMultipleTouchEnabled = true
        accessibilityIdentifier = "keyboard.editing"
        for row in Self.rows {
            for action in row {
                let button = PanelKeyButton(action: action)
                switch action {
                case .left, .right, .up, .down, .wordLeft, .wordRight: button.style = .character
                default: button.style = .function
                }
                button.onFire = { [weak self] in self?.onAction?($0) }
                button.onTouchDown = { [weak self] in self?.onHaptic?() }
                addSubview(button)
                buttons[action] = button
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func stopRepeating() {
        buttons.values.forEach { $0.stopRepeating() }
    }

    func button(for action: EditingAction) -> PanelKeyButton? { buttons[action] }

    func apply(_ state: EditingPanelState, metrics: KeyboardLayoutMetrics, top: CGFloat, dark: Bool) {
        buttons[.select]?.isOn = state.isSelecting
        buttons[.copy]?.isEnabled = state.canCopy && !state.isBusy
        buttons[.cut]?.isEnabled = state.canCopy && !state.isBusy
        buttons[.paste]?.isEnabled = state.canPaste && !state.isBusy
        for action in [EditingAction.selectAll, .clearAll, .left, .right, .up, .down, .wordLeft, .wordRight,
                       .lineStart, .lineEnd, .select, .delete] {
            buttons[action]?.isEnabled = !state.isBusy
        }
        lastLayout = (metrics, top, bounds.size)
        layoutButtons()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutButtons()
    }

    private func layoutButtons() {
        guard let (m, storedTop, _) = lastLayout, bounds.width > 10 else { return }
        // The bottom four key rows (above them, a number row's space stays empty).
        let rowCount = Self.rows.count
        let stack = CGFloat(rowCount) * m.keyHeight + CGFloat(rowCount - 1) * m.rowGap
        let top = max(storedTop, bounds.height - m.gridBottomInset - stack)
        let margin = m.sideMargin
        let gap = m.keyGap
        let columns = CGFloat(Self.rows[0].count)
        let width = (bounds.width - 2 * margin - (columns - 1) * gap) / columns
        for (r, row) in Self.rows.enumerated() {
            let y = top + CGFloat(r) * (m.keyHeight + m.rowGap)
            for (c, action) in row.enumerated() {
                buttons[action]?.frame = CGRect(x: margin + CGFloat(c) * (width + gap), y: y, width: width, height: m.keyHeight)
            }
        }
    }
}

// MARK: - One-handed rail

/// The strip beside the one-handed keys: an arrow that moves the keys to the other side, and a button that goes back
/// to the full-width keyboard. Drawn by hand: a faint rough ring around each, a hand-drawn arrow, an ink wash while
/// pressed (the rings' paths are built once per size).
final class OneHandedRailView: UIView {
    var onSwap: (() -> Void)?
    var onFullWidth: (() -> Void)?

    private let swapButton = UIButton(type: .custom)
    private let fullButton = UIButton(type: .custom)
    private let swapInk = InkFaceLayers(seed: 101, cornerRadius: nil)
    private let fullInk = InkFaceLayers(seed: 103, cornerRadius: nil)
    private let chevron = CAShapeLayer()
    private var keysOn: OneHandedSide = .right
    private var chevronSide: OneHandedSide?
    /// The look the glyphs were made for; nil until the first layout.
    private var shownLook: KeyboardLook?
    private var contentTop: CGFloat = 0
    private var contentHeight: CGFloat = 0
    static let ringSize: CGFloat = 40

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = KeyboardTouchSurface.color
        for (button, ink) in [(swapButton, swapInk), (fullButton, fullInk)] {
            ink.drawsShadow = false
            ink.install(in: button.layer)
            addSubview(button)
            button.addAction(UIAction { [weak self] _ in self?.applyColors() },
                             for: [.touchDown, .touchDragEnter, .touchDragExit, .touchUpInside, .touchUpOutside, .touchCancel])
        }
        chevron.fillColor = nil
        chevron.lineWidth = 1.8
        chevron.lineCap = .round
        chevron.lineJoin = .round
        swapButton.layer.addSublayer(chevron)
        swapButton.addAction(UIAction { [weak self] _ in self?.onSwap?() }, for: .touchUpInside)
        fullButton.addAction(UIAction { [weak self] _ in self?.onFullWidth?() }, for: .touchUpInside)
        fullButton.accessibilityLabel = "Full-width keyboard"
        fullButton.accessibilityIdentifier = "keyboard.oneHanded.full"
        swapButton.accessibilityIdentifier = "keyboard.oneHanded.swap"
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self, KeyboardLookTrait.self]) { (self: OneHandedRailView, _) in
            self.applyColors()
        }
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func fullImage(_ look: KeyboardLook) -> UIImage? {
        InkIcon.image("arrow.up.left.and.arrow.down.right", size: 15, lineWidth: 1.6, look: look)
    }

    func configure(keysOn side: OneHandedSide, contentTop: CGFloat, contentHeight: CGFloat, dark: Bool) {
        keysOn = side
        self.contentTop = contentTop
        self.contentHeight = contentHeight
        // The arrow points where the keys will go.
        swapButton.accessibilityLabel = side == .right ? "Move keyboard left" : "Move keyboard right"
        setNeedsLayout()
    }

    private func applyColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let high = traitCollection.accessibilityContrast == .high
        let look = traitCollection.keyboardLook
        if let shownLook, shownLook != look { setNeedsLayout() } // the glyphs are drawn at layout
        for (button, ink) in [(swapButton, swapInk), (fullButton, fullInk)] {
            // Smooth, a ring with no outline would be nothing: the bar's chip face instead.
            ink.apply(look.isDrawn ? .quiet : .chip, pressed: button.isHighlighted, dark: dark, highContrast: high,
                      scale: max(1, traitCollection.displayScale), look: look)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chevron.strokeColor = NativeKeyboardPalette.label(dark: dark).cgColor
        CATransaction.commit()
        fullButton.tintColor = NativeKeyboardPalette.label(dark: dark)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let look = traitCollection.keyboardLook
        if shownLook != look {
            shownLook = look
            applyColors()
            fullButton.setImage(Self.fullImage(look), for: .normal)
            if let icon = fullButton.imageView { fullButton.bringSubviewToFront(icon) } // a button puts it under the ring's face
            chevronSide = nil
        }
        let h = contentHeight > 0 ? contentHeight : bounds.height
        let mid = contentTop + h / 2
        let size = CGSize(width: bounds.width, height: 56)
        swapButton.frame = CGRect(origin: CGPoint(x: 0, y: mid - size.height - 6), size: size)
        fullButton.frame = CGRect(origin: CGPoint(x: 0, y: mid + 6), size: size)
        let d = min(Self.ringSize, max(0, bounds.width - 4))
        let ring = CGRect(x: (size.width - d) / 2, y: (size.height - d) / 2, width: d, height: d)
        swapInk.layout(in: ring)
        fullInk.layout(in: ring)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chevron.frame = CGRect(origin: .zero, size: size)
        if chevronSide != keysOn || chevron.path == nil || chevron.bounds.size != size {
            chevronSide = keysOn
            let glyph = CGRect(x: ring.midX - 3.5, y: ring.midY - 7, width: 7, height: 14)
            let box = CGRect(origin: .zero, size: glyph.size)
            let base = (look.isDrawn ? InkChevron(seed: 107).path(in: box) : SmoothLines.chevron.path(in: box)).cgPath
            // ‹ when the keys will go left: the › mirrored.
            var t = keysOn == .right
                ? CGAffineTransform(translationX: glyph.maxX, y: glyph.minY).scaledBy(x: -1, y: 1)
                : CGAffineTransform(translationX: glyph.minX, y: glyph.minY)
            chevron.path = base.copy(using: &t) ?? base
        }
        CATransaction.commit()
    }
}

// MARK: - The suggestion bar's content

/// What `KeysBarContent` looks like in the suggestion bar (taps arrive through `SuggestionTapLayer`, zone `.keys`).
struct KeysBarView: View {
    let content: KeysBarContent
    let centerY: CGFloat
    let isDark: Bool
    /// The notice capsule's height and top (`KeyboardLayoutMetrics.barChip`): it fits under the keyboard's top edge.
    var chipFrame: (height: CGFloat, top: CGFloat) = (30, 0)

    private var keyText: Color { isDark ? .white : .black }
    @Environment(\.keyboardLook) private var look

    private var colors: InkBarColors { InkBarColors(dark: isDark, look: look) }
    private var secondaryText: Color { colors.secondary }
    private var doomedColor: Color {
        colors.danger ?? (isDark ? Color(red: 1.0, green: 0.45, blue: 0.42) : Color(red: 0.85, green: 0.12, blue: 0.1))
    }

    var body: some View {
        switch content {
        case .deleteSwipe(let kept, let doomed):
            Group {
                if doomed.isEmpty {
                    (Text(kept).foregroundColor(secondaryText) + Text("  ‹ slide to delete words").foregroundColor(secondaryText))
                        .lineLimit(1)
                        .truncationMode(.head)
                } else {
                    // scribble: the words about to go are scribbled through by hand, in red.
                    HStack(spacing: 0) {
                        Text(kept).foregroundColor(secondaryText)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Text(doomed).foregroundColor(doomedColor)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .overlay {
                                KeyboardStroke(drawn: InkStrike(seed: doomed.count), clean: SmoothLines.middle, lineWidth: 1.4)
                                    .foregroundStyle(doomedColor)
                                    .padding(.horizontal, 1)
                            }
                            .layoutPriority(1)
                    }
                }
            }
            .font(.system(size: 16))
            .padding(.horizontal, 8)
            .offset(y: centerY - 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(doomed.isEmpty ? "Slide left to delete words" : "Will delete: \(doomed)")
            .accessibilityIdentifier("keyboard.deleteSwipe.preview")

        case .selection(let leading, let selected, let trailing):
            (Text(leading).foregroundColor(secondaryText)
                + Text(selected.isEmpty ? " " : selected).foregroundColor(keyText).underline(true, color: .blue)
                + Text(trailing).foregroundColor(secondaryText))
                .font(.system(size: 15))
                .lineLimit(1)
                .truncationMode(.head)
                .padding(.horizontal, 8)
                .offset(y: centerY - 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .accessibilityLabel("Selected: \(selected)")
                .accessibilityIdentifier("keyboard.editing.selection")

        case .notice(let message, let actionTitle):
            HStack(spacing: 6) {
                if actionTitle != nil {
                    InkIconView(systemName: "arrow.uturn.backward", size: 12, lineWidth: 1.4)
                        .foregroundStyle(keyText)
                }
                Text(message)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(keyText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .truncationMode(.middle)
                if let actionTitle {
                    Text(actionTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(keyText)
                        .inkUnderlined(keyText)
                        .layoutPriority(1)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: chipFrame.height)
            .background(InkChipFace(seed: KeyboardView.inkSeed(message), cornerRadius: nil))
            .padding(.horizontal, 6)
            .offset(y: chipFrame.top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(actionTitle != nil ? .isButton : [])
            .accessibilityIdentifier(actionTitle == "Restore" ? "keyboard.deleteSwipe.restore" : "keyboard.keys.notice")
        }
    }
}

/// One of this agent's ••• entries, drawn like the menu's other chips.
struct KeysMenuChip: View {
    let entry: KeysMoreMenuEntry
    let isDark: Bool
    /// Icon only (the unfolded menu, which already holds Split / Full / 1–0 Row).
    var compact = false

    var body: some View {
        Button(action: entry.perform) {
            HStack(spacing: 5) {
                InkIconView(systemName: entry.systemImage, size: compact ? 17 : 15, lineWidth: 1.4)
                if !compact {
                    Text(entry.title)
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, 4)
            .frame(minWidth: compact ? 40 : nil, maxWidth: compact ? 40 : .infinity, minHeight: 32, maxHeight: 32)
        }
        .buttonStyle(InkButtonStyle(kind: entry.isOn ? .selected : .card, seed: KeyboardView.inkSeed(entry.id), cornerRadius: 9))
        .accessibilityLabel(entry.title)
        .accessibilityAddTraits(entry.isOn ? .isSelected : [])
        .accessibilityIdentifier("keyboard.more.\(entry.id)")
    }
}
