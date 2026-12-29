import UIKit

// Key kinds and key drawing, split out of NativeKeyboardGridView.swift so the layout (where keys go)
// and the look of a key (how it is drawn) can change independently.

// MARK: - Key Specification

enum NativeKeyKind: Equatable {
    case character(raw: String, isTopRowLetter: Bool)
    case shift
    case delete
    case pageToggle
    case symbolToggle
    case globe
    case mic
    case emoji // EMOJI: opens the emoji keyboard (takes the globe slot when no other keyboards)
    case space(isRightHalf: Bool)
    case returnKey

    /// Lowercase letter for single-letter character keys, else nil.
    var letter: Character? {
        guard case .character(let raw, _) = self, raw.count == 1,
              let ch = raw.lowercased().first, ch.isLetter else { return nil }
        return ch
    }
}

/// Recording state shown on the bottom-row microphone key.
enum MicKeyState: Equatable {
    case idle
    case recording
    case transcribing
}

// MARK: - Accessibility (VoiceOver, Voice Control, XCUITest)

/// What VoiceOver says for each key, following Apple's keyboard: "q" / "capital Q", "shift", "delete",
/// "more, numbers", "next keyboard", the return key's current title. The grid exposes one element per key
/// (`NativeKeyboardGridView.accessibilityElements`); the keycaps' own labels stay out of the tree.
enum KeyAccessibility {
    struct State: Equatable {
        var page: KeyboardPage = .letters
        var shift: ShiftState = .lowercase
        var returnKey: ReturnKeyAppearance = .from(.default)
        var mic: MicKeyState = .idle
    }

    /// Spoken names for punctuation VoiceOver would otherwise read inconsistently.
    private static let symbolNames: [String: String] = [
        ",": "comma", ".": "period", "'": "apostrophe", "\"": "quote", "?": "question mark",
        "!": "exclamation mark", "-": "hyphen", "/": "slash", "@": "at sign", "&": "ampersand",
    ]

    static func label(for kind: NativeKeyKind, in state: State) -> String {
        switch kind {
        case .character(let raw, _):
            if state.page == .letters, raw.count == 1, let ch = raw.first, ch.isLetter {
                return state.shift.isUppercased ? "capital \(raw.uppercased())" : raw.lowercased()
            }
            return symbolNames[raw] ?? raw
        case .shift: return "shift"
        case .delete: return "delete"
        case .pageToggle: return state.page == .letters ? "more, numbers" : "more, letters"
        case .symbolToggle: return state.page == .numbers ? "more, symbols" : "more, numbers"
        case .globe: return "next keyboard"
        case .mic: return "dictate"
        case .emoji: return "emoji"
        case .space: return "space"
        case .returnKey: return returnTitle(state.returnKey)
        }
    }

    /// "return", or the action the host named ("go", "search", "send", "done", ...).
    static func returnTitle(_ look: ReturnKeyAppearance) -> String {
        if let label = look.label { return label }
        switch look.systemImage {
        case "arrow.right": return "go"
        case "magnifyingglass": return "search"
        case "paperplane.fill": return "send"
        default: return "return"
        }
    }

    /// Stable XCUITest identifier: "keyboard.key.q", "keyboard.key.shift", "keyboard.key.,".
    static func identifier(for kind: NativeKeyKind) -> String {
        let name: String
        switch kind {
        case .character(let raw, _): name = raw.lowercased()
        case .shift: name = "shift"
        case .delete: name = "delete"
        case .pageToggle: name = "pageToggle"
        case .symbolToggle: name = "symbolToggle"
        case .globe: name = "globe"
        case .mic: name = "mic"
        case .emoji: name = "emoji"
        case .space: name = "space"
        case .returnKey: name = "return"
        }
        return "keyboard.key.\(name)"
    }

    static func value(for kind: NativeKeyKind, in state: State) -> String? {
        switch kind {
        case .shift: return state.shift == .capsLock ? "caps lock" : nil
        case .mic:
            switch state.mic {
            case .idle: return nil
            case .recording: return "recording"
            case .transcribing: return "transcribing"
            }
        default: return nil
        }
    }

    static func traits(for kind: NativeKeyKind, in state: State) -> UIAccessibilityTraits {
        var traits: UIAccessibilityTraits = .keyboardKey
        switch kind {
        case .shift where state.shift.isUppercased: traits.insert(.selected)
        case .returnKey where state.returnKey.isDisabledAppearance: traits.insert(.notEnabled)
        case .mic where state.mic != .idle: traits.insert(.selected)
        default: break
        }
        return traits
    }
}

// MARK: - Native Palette (sampled from iOS 27.3 simulator screenshots)

enum NativeKeyboardPalette {
    /// Character / modifier key face. Light: flat white. Dark: translucent white that composites to
    /// rgb(70,70,70) over the system's rgb(34,34,35) dark platter.
    static func keyFill(dark: Bool) -> UIColor {
        dark ? UIColor(white: 1.0, alpha: 0.163) : UIColor(white: 1.0, alpha: 0.97)
    }

    /// Gray key (disabled action return key; pressed character key). Light: composites to
    /// rgb(191,192,197) over the rgb(226,227,232) platter.
    static func grayKeyFill(dark: Bool) -> UIColor {
        dark ? UIColor(white: 1.0, alpha: 0.075) : UIColor(white: 0.0, alpha: 0.155)
    }

    static func pressedFill(dark: Bool) -> UIColor {
        dark ? UIColor(white: 1.0, alpha: 0.36) : UIColor(white: 0.0, alpha: 0.155)
    }

    /// Any pressed key of the unfolded iPhone Duo: a little lighter than on the iPhone. Composites to rgb(197,197,200)
    /// light and rgb(131,131,130) dark, as on Apple's keyboard there.
    static func unfoldedPressedFill(dark: Bool) -> UIColor {
        dark ? UIColor(white: 1.0, alpha: 0.44) : UIColor(white: 0.0, alpha: 0.128)
    }

    /// The key under a letter's tile, unfolded: hardly darker than the keyboard, since the tile shows the press.
    static func keyUnderTileFill(dark: Bool) -> UIColor {
        dark ? UIColor(white: 0.42, alpha: 1) : UIColor(white: 0.902, alpha: 1)
    }

    /// The tile of a pressed letter, unfolded.
    static func tileFill(dark: Bool) -> UIColor {
        dark ? UIColor(white: 0.314, alpha: 1) : .white
    }

    static func label(dark: Bool) -> UIColor {
        dark ? .white : .black
    }

    /// Key flick characters on the iPhone keys: lighter than the letters, at least 4.5:1 on the key face.
    static func flickHint(dark: Bool) -> UIColor {
        dark ? UIColor.white.withAlphaComponent(0.7) : UIColor.black.withAlphaComponent(0.56)
    }

    static func calloutFill(dark: Bool) -> UIColor {
        dark ? UIColor(red: 0.42, green: 0.42, blue: 0.43, alpha: 1) : .white
    }
}

// MARK: - Lightweight Reusable Keycap UIView

final class KeycapView: UIView {
    private static var symbolImageCache: [String: UIImage] = [:]

    static func cachedSymbolImage(named name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight) -> UIImage? {
        let key = "\(name)-\(pointSize)-\(weight.rawValue)"
        if let cached = symbolImageCache[key] {
            return cached
        }
        let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let image = UIImage(systemName: name, withConfiguration: config) else { return nil }
        symbolImageCache[key] = image
        return image
    }

    let kind: NativeKeyKind
    private let titleLabel = UILabel()
    private let iconView = UIImageView()
    private let hintLabel = UILabel()

    private var opticalYOffset: CGFloat = 0
    private var isPressedState: Bool = false

    /// What a press looks like (`keyColors` have their own).
    enum PressedLook {
        case phone
        /// The unfolded iPhone Duo.
        case unfolded
        /// The same, for a letter whose tile shows above it.
        case underTile
    }

    var pressedLook = PressedLook.phone {
        didSet { if isPressedState, pressedLook != oldValue { applyColors(animated: false) } }
    }

    private func pressedFill(dark: Bool) -> UIColor {
        switch pressedLook {
        case .phone: return NativeKeyboardPalette.pressedFill(dark: dark)
        case .unfolded: return NativeKeyboardPalette.unfoldedPressedFill(dark: dark)
        case .underTile: return NativeKeyboardPalette.keyUnderTileFill(dark: dark)
        }
    }

    private var isPrimaryHighlighted: Bool = false
    private var isGrayKey: Bool = false
    private var isDimmedState: Bool = false
    private var isDarkMode: Bool = false
    private var isGhost: Bool = false
    private var symbolPointSize: CGFloat = 17
    private var pressedSymbolName: String?
    private var symbolName: String?

    /// The look's key colours (`KeyColorTheme`): nil draws the iPhone key exactly as before (no extra layers at all).
    let keyColors: KeyColorPalette?
    /// `KeyFinish.ink` only.
    private let ink: KeyInkLayers?
    /// `KeyFinish.glass` only.
    private let glass: GlassLayer?
    private let cornerRadius: CGFloat
    /// Key flicks (`KeyFlicks`): the character drawn small above the letter, created only for keys that flick.
    private var flickLabel: UILabel?
    private(set) var flickText: String?
    private(set) var flickProgress: CGFloat = 0
    private var letterFontSize: CGFloat = 22

    init(kind: NativeKeyKind, cornerRadius: CGFloat, isGhost: Bool, keyColors: KeyColorPalette? = nil) {
        self.kind = kind
        self.isGhost = isGhost
        self.keyColors = keyColors
        self.cornerRadius = cornerRadius
        self.ink = keyColors?.finish == .ink ? KeyInkLayers(seed: KeyInkPaths.seed(for: kind), cornerRadius: cornerRadius) : nil
        self.glass = keyColors?.finish == .glass ? GlassLayer() : nil
        super.init(frame: .zero)

        isUserInteractionEnabled = false
        // The grid exposes one accessibility element per key; the cap's labels and icon are decoration.
        accessibilityElementsHidden = true
        if let ink {
            // Hand-drawn face: the shape layers draw it, the view itself stays clear.
            ink.install(in: layer)
        } else if let glass {
            layer.insertSublayer(glass, at: 0)
        } else {
            // Apple's iOS 26+ keys are flat (no drop shadow) with continuous ~9.5pt corners.
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
        }

        titleLabel.textAlignment = .center
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.7
        addSubview(titleLabel)

        iconView.contentMode = .center
        addSubview(iconView)

        hintLabel.font = .systemFont(ofSize: 8.5, weight: .medium)
        hintLabel.textAlignment = .right
        addSubview(hintLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = bounds
        titleLabel.frame = b.offsetBy(dx: 0, dy: opticalYOffset + flickLetterDrop)
        iconView.frame = b
        hintLabel.frame = CGRect(x: b.width - 15, y: 2.5, width: 11, height: 11)
        ink?.layout(in: b)
        glass?.layout(over: b)
        layoutFlickLabel()
        measuredContent = nil
    }

    /// Above the glass of a swipe: what is drawn on the key sits in `holder`, which lies exactly over it; nil puts it back.
    /// It stays the key's own, so shift and colours reach it there too.
    func liftContent(into holder: UIView?) {
        let host = holder ?? self
        contentHolder = holder
        holder?.layer.sublayerTransform = layer.sublayerTransform
        for view in [titleLabel, iconView, hintLabel, flickLabel] {
            if let view, view.superview !== host { host.addSubview(view) }
        }
    }

    private weak var contentHolder: UIView?

    /// Where something is drawn on the key, in its superview: round its label, icon and hints, without the room beside them.
    var contentFrame: CGRect {
        let content = measuredContent ?? measureContent()
        measuredContent = content
        return content.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    /// Kept, because a swipe asks for every key's on every move.
    private var measuredContent: CGRect?

    private func measureContent() -> CGRect {
        func middle(of rect: CGRect, _ size: CGSize) -> CGRect {
            let width = min(size.width, rect.width), height = min(size.height, rect.height)
            return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
        }
        var content = CGRect.null
        if !titleLabel.isHidden { content = content.union(middle(of: titleLabel.frame, titleLabel.intrinsicContentSize)) }
        if !iconView.isHidden, let image = iconView.image { content = content.union(middle(of: iconView.frame, image.size)) }
        if !hintLabel.isHidden { content = content.union(hintLabel.frame) }
        if let flickLabel, !flickLabel.isHidden { content = content.union(middle(of: flickLabel.frame, flickLabel.intrinsicContentSize)) }
        return content.isNull ? CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0) : content
    }

    func configure(
        text: String?,
        symbolName: String?,
        pressedSymbolName: String? = nil,
        symbolWeight: UIImage.SymbolWeight = .regular,
        symbolPointSize: CGFloat = 17,
        fontSize: CGFloat = 22,
        fontWeight: UIFont.Weight = .regular,
        opticalYOffset: CGFloat = 0,
        digitHint: String? = nil,
        flick: String? = nil,
        isPrimaryHighlighted: Bool = false,
        isGrayKey: Bool = false,
        isDimmed: Bool = false,
        isDarkMode: Bool
    ) {
        self.isPrimaryHighlighted = isPrimaryHighlighted
        self.isGrayKey = isGrayKey
        self.isDimmedState = isDimmed
        self.isDarkMode = isDarkMode
        self.opticalYOffset = opticalYOffset
        self.symbolPointSize = symbolPointSize
        self.symbolName = symbolName
        self.pressedSymbolName = pressedSymbolName
        self.letterFontSize = fontSize
        if flick != nil || flickText != nil { setFlick(flick) }

        if let symbolName {
            titleLabel.isHidden = true
            iconView.isHidden = false
            let effective = (isPressedState ? pressedSymbolName : nil) ?? symbolName
            iconView.image = Self.cachedSymbolImage(named: effective, pointSize: symbolPointSize, weight: symbolWeight)
        } else if let text {
            iconView.isHidden = true
            titleLabel.isHidden = false
            titleLabel.text = text
            titleLabel.font = .systemFont(ofSize: fontSize, weight: fontWeight)
            if bounds != .zero {
                titleLabel.frame = bounds.offsetBy(dx: 0, dy: opticalYOffset + flickLetterDrop)
            }
        } else {
            titleLabel.isHidden = true
            iconView.isHidden = true
        }

        if let digitHint, flickText == nil {
            hintLabel.isHidden = isDimmed
            hintLabel.text = digitHint
        } else {
            hintLabel.isHidden = true
        }
        measuredContent = nil

        applyColors(animated: false)
    }

    func setPressed(_ pressed: Bool) {
        guard isPressedState != pressed else { return }
        isPressedState = pressed
        if !pressed, flickProgress != 0 { setFlickProgress(0) }

        if let symbolName, let pressedSymbolName {
            iconView.image = Self.cachedSymbolImage(
                named: pressed ? pressedSymbolName : symbolName,
                pointSize: symbolPointSize,
                weight: .regular
            )
        }
        applyColors(animated: false)
    }

    /// The space bar shows "‹ Trackpad ›" / "‹ Select ›".
    private(set) var isShowingTrackpadLabel = false

    func setTrackpadLabel(_ text: String) {
        guard isShowingTrackpadLabel else { return }
        titleLabel.text = text
        measuredContent = nil
    }

    func setTrackpadDimmed(_ dimmed: Bool, showTrackpadLabel: Bool = false) {
        isDimmedState = dimmed
        isShowingTrackpadLabel = showTrackpadLabel
        measuredContent = nil
        if showTrackpadLabel {
            iconView.isHidden = true
            titleLabel.isHidden = false
            titleLabel.text = "‹  Trackpad  ›"
            titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            titleLabel.frame = bounds
            if let colors = keyColors?.colors(dark: isDarkMode) {
                titleLabel.textColor = colors.labelColor.withAlphaComponent(0.72)
            } else {
                titleLabel.textColor = isDarkMode ? UIColor.white.withAlphaComponent(0.65) : UIColor.black.withAlphaComponent(0.55)
            }
            titleLabel.alpha = 1.0
        } else {
            if case .space = kind {
                titleLabel.isHidden = true
            }
            let alpha: CGFloat = dimmed ? 0.18 : 1.0
            titleLabel.alpha = alpha
            iconView.alpha = alpha
            hintLabel.alpha = dimmed ? 0.0 : 1.0
            flickLabel?.alpha = dimmed ? 0.0 : 1.0
        }
    }

    // MARK: Key flicks

    /// How far the letter sits below the middle while a flick character is drawn above it.
    private var flickLetterDrop: CGFloat {
        flickText == nil ? 0 : (bounds.height * 0.1).rounded()
    }

    /// The flick character's resting size and centre (Apple's iPad: about 12.5 pt over a 55.5 pt key, centred
    /// 14.5 pt below its top; Aere's keys are shorter, so both scale with the key).
    private var flickFontSize: CGFloat { max(10, (bounds.height * 0.24).rounded()) }
    private var flickRestingCenterY: CGFloat { (bounds.height * 0.22).rounded() + 0.5 }

    private func setFlick(_ text: String?) {
        guard text != flickText || (text != nil && flickLabel == nil) else { return }
        flickText = text
        if let text {
            let label = flickLabel ?? {
                let l = UILabel()
                l.textAlignment = .center
                addSubview(l)
                flickLabel = l
                return l
            }()
            label.isHidden = false
            label.text = text
            hintLabel.isHidden = true
        } else {
            flickLabel?.isHidden = true
        }
        flickProgress = 0
        setNeedsLayout()
    }

    private func layoutFlickLabel() {
        guard let label = flickLabel, flickText != nil else { return }
        let b = bounds
        label.transform = .identity
        label.font = .systemFont(ofSize: flickFontSize, weight: .regular)
        label.frame = CGRect(x: 0, y: flickRestingCenterY - b.height / 4, width: b.width, height: b.height / 2)
        applyFlickProgress()
    }

    /// The pull on this key, 0 to 1 (`KeyFlickGesture.progress`): the character slides down to the middle and grows
    /// to the letter's size while the letter fades (all of it by half way, when lifting would type it). It follows
    /// the finger; nothing is animated.
    func setFlickProgress(_ progress: CGFloat) {
        let p = min(1, max(0, progress))
        guard p != flickProgress else { return }
        flickProgress = p
        applyFlickProgress()
    }

    private func applyFlickProgress() {
        guard let label = flickLabel, flickText != nil else { return }
        let p = UIAccessibility.isReduceMotionEnabled ? (flickProgress >= KeyFlicks.commitProgress ? 1 : 0) : flickProgress
        let grow = 1 + (max(letterFontSize, flickFontSize) / flickFontSize - 1) * p
        let dy = (bounds.midY - flickRestingCenterY) * p
        label.transform = CGAffineTransform(translationX: 0, y: dy).scaledBy(x: grow, y: grow)
        let base = isDimmedState ? 0.22 : 1.0
        titleLabel.alpha = p == 0 ? base : base * max(0, 1 - 2 * p)
        label.textColor = p >= KeyFlicks.commitProgress ? currentLabelColor : currentHintColor
    }

    private var currentLabelColor: UIColor {
        if let colors = keyColors?.colors(dark: isDarkMode) { return colors.labelColor }
        return NativeKeyboardPalette.label(dark: isDarkMode)
    }

    /// Flick characters: a little lighter than the letters, but at least 4.5:1 on the key (WCAG AA), unlike the
    /// faint corner digit hints.
    private var currentHintColor: UIColor {
        if let colors = keyColors?.colors(dark: isDarkMode) { return colors.hintColor }
        return NativeKeyboardPalette.flickHint(dark: isDarkMode)
    }

    private func applyColors(animated: Bool) {
        if let keyColors {
            let colors = keyColors.colors(dark: isDarkMode)
            if keyColors.finish == .ink { applyInkColors(colors) } else { applyGlassColors(colors) }
            return
        }
        let dark = isDarkMode
        let bg: UIColor
        let fg: UIColor
        var contentAlpha: CGFloat = isDimmedState ? 0.22 : 1.0

        if isPrimaryHighlighted {
            bg = isPressedState ? NativeKeyboardPalette.keyFill(dark: dark) : .systemBlue
            fg = isPressedState ? NativeKeyboardPalette.label(dark: dark) : .white
        } else if isPressedState {
            bg = isGhost ? NativeKeyboardPalette.grayKeyFill(dark: dark) : pressedFill(dark: dark)
            fg = NativeKeyboardPalette.label(dark: dark)
        } else if isGhost {
            bg = .clear
            fg = NativeKeyboardPalette.label(dark: dark)
        } else if isGrayKey {
            bg = NativeKeyboardPalette.grayKeyFill(dark: dark)
            fg = NativeKeyboardPalette.label(dark: dark)
            contentAlpha = min(contentAlpha, dark ? 0.35 : 0.3)
        } else {
            bg = NativeKeyboardPalette.keyFill(dark: dark)
            fg = NativeKeyboardPalette.label(dark: dark)
        }

        let hintColor = dark
            ? UIColor.white.withAlphaComponent(0.38)
            : UIColor.black.withAlphaComponent(0.32)

        let apply = {
            self.backgroundColor = bg
            self.titleLabel.textColor = fg
            self.iconView.tintColor = fg
            self.hintLabel.textColor = hintColor
            self.titleLabel.alpha = contentAlpha
            self.iconView.alpha = contentAlpha
        }

        if animated {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: apply)
        } else {
            apply()
        }
        if flickText != nil {
            flickLabel?.textColor = currentHintColor
            applyFlickProgress()
        }
    }

    /// Liquid Glass: one glass face per key, the labels in the look's colours; a press swaps the face.
    private func applyGlassColors(_ c: KeyColorSet) {
        var tone = GlassTone.clear
        var fg = c.labelColor
        var contentAlpha: CGFloat = isDimmedState ? 0.22 : 1.0
        if isPrimaryHighlighted {
            tone = isPressedState ? .pressed : .action
            fg = isPressedState ? c.labelColor : c.actionLabelColor
        } else if isPressedState {
            tone = .pressed
        } else if isGrayKey {
            contentAlpha = min(contentAlpha, 0.4)
        }
        let hidden = isGhost && !isPressedState
        if let glass {
            glass.isHidden = hidden
            if !hidden {
                glass.show(GlassSpec(tone: tone, dark: isDarkMode, radius: cornerRadius, scale: max(1, traitCollection.displayScale),
                                     solid: UIAccessibility.isReduceTransparencyEnabled,
                                     highContrast: traitCollection.accessibilityContrast == .high))
            }
        }
        titleLabel.textColor = fg
        iconView.tintColor = fg
        hintLabel.textColor = c.hintColor
        titleLabel.alpha = contentAlpha
        iconView.alpha = contentAlpha
        if flickText != nil {
            flickLabel?.textColor = c.hintColor
            applyFlickProgress()
        }
    }

    /// Coloured keys: the face and edge on the ink layers, the labels in the theme's colours. A press shifts the whole
    /// key (face and labels) onto its hatched shadow and swaps the fill; nothing animates.
    private func applyInkColors(_ c: KeyColorSet) {
        var face = c.faceColor
        var fg = c.labelColor
        var contentAlpha: CGFloat = isDimmedState ? 0.22 : 1.0
        var hidden = false
        if isPrimaryHighlighted {
            face = isPressedState ? c.pressedColor : c.actionFillColor
            fg = isPressedState ? c.labelColor : c.actionLabelColor
        } else if isPressedState {
            face = c.pressedColor
        } else if isGhost {
            hidden = true
        } else if isGrayKey {
            contentAlpha = min(contentAlpha, 0.4)
        }
        backgroundColor = .clear
        ink?.apply(face: face, outline: c.outlineColor.withAlphaComponent(KeyInkStyle.outlineAlpha(dark: isDarkMode)), hidden: hidden)
        titleLabel.textColor = fg
        iconView.tintColor = fg
        hintLabel.textColor = c.hintColor
        titleLabel.alpha = contentAlpha
        iconView.alpha = contentAlpha
        let sink = isPressedState && !isGhost
        layer.sublayerTransform = sink
            ? CATransform3DMakeTranslation(KeyInkStyle.shadowOffset, KeyInkStyle.shadowOffset, 0)
            : CATransform3DIdentity
        contentHolder?.layer.sublayerTransform = layer.sublayerTransform
        if flickText != nil {
            flickLabel?.textColor = c.hintColor
            applyFlickProgress()
        }
    }
}

// MARK: - Native Key Callout (balloon) & Alternates Popup

/// Apple-style key preview: a wider rounded bubble above the key joined to a key-sized base by
/// concave "shoulders", drawn as one continuous shape with a soft shadow and a hairline edge.
final class KeyPopupView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let singleLabel = UILabel()
    private let altStack = UIStackView()
    private var altLabels: [UILabel] = []

    /// Key colours: the callout takes the look's fill, and a hand-drawn ink edge when the keys have one. nil: the iPhone
    /// callout as before.
    var keyColors: KeyColorPalette? {
        didSet {
            guard keyColors != oldValue else { return }
            shapeLayer.shadowOpacity = isInked ? 0.12 : 0.18
            shapeLayer.lineWidth = isInked ? KeyInkStyle.penWidth() : 0.5
            shapeLayer.lineJoin = isInked ? .round : .miter
        }
    }

    private var isInked: Bool { keyColors?.finish == .ink }

    /// The unfolded iPhone Duo: a pressed letter shows as a tile of its own above the key, as on Apple's keyboard there
    /// (measured, docs/research/apple-keyboard-geometry.md), not as the iPhone's callout grown out of the key.
    var showsLetterAsTile = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        backgroundColor = .clear
        // Visual echo of the pressed key only; VoiceOver already speaks the key itself.
        accessibilityElementsHidden = true

        shapeLayer.shadowColor = UIColor.black.cgColor
        shapeLayer.shadowOffset = CGSize(width: 0, height: 1.5)
        shapeLayer.shadowRadius = 5
        shapeLayer.shadowOpacity = 0.18
        shapeLayer.lineWidth = 0.5
        layer.addSublayer(shapeLayer)

        singleLabel.textAlignment = .center
        addSubview(singleLabel)

        altStack.axis = .horizontal
        altStack.distribution = .fillEqually
        altStack.alignment = .fill
        altStack.spacing = 2
        altStack.isHidden = true
        addSubview(altStack)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func applyShapeColors(isDarkMode: Bool, asTile: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true) // the first pop-up faded in from black
        defer { CATransaction.commit() }
        if let c = keyColors?.colors(dark: isDarkMode) {
            shapeLayer.fillColor = c.calloutColor.cgColor
            shapeLayer.strokeColor = c.outlineColor.cgColor
            return
        }
        let fill = asTile ? NativeKeyboardPalette.tileFill(dark: isDarkMode) : NativeKeyboardPalette.calloutFill(dark: isDarkMode)
        shapeLayer.fillColor = fill.cgColor
        shapeLayer.strokeColor = UIColor.black.withAlphaComponent(isDarkMode ? 0.4 : 0.12).cgColor
    }

    /// Callout path in this view's coordinates. `bubble` sits above `key`; both are rounded and the
    /// sides are joined with smooth S-curves.
    private static func calloutPath(bubble: CGRect, key: CGRect, bubbleRadius: CGFloat, keyRadius: CGFloat) -> UIBezierPath {
        let p = UIBezierPath()
        let neckTop = bubble.maxY
        // The shoulders finish a little below the key's top edge so the base reads as the key itself.
        let neckBottom = min(key.maxY - keyRadius, key.minY + 10)
        let kr = min(keyRadius, key.width / 2, (key.maxY - neckBottom))
        let br = min(bubbleRadius, bubble.width / 2, bubble.height / 2)

        p.move(to: CGPoint(x: bubble.minX + br, y: bubble.minY))
        p.addLine(to: CGPoint(x: bubble.maxX - br, y: bubble.minY))
        p.addArc(withCenter: CGPoint(x: bubble.maxX - br, y: bubble.minY + br), radius: br,
                 startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        p.addLine(to: CGPoint(x: bubble.maxX, y: neckTop - br * 0.6))
        // Right shoulder: bubble edge -> key edge.
        p.addCurve(to: CGPoint(x: key.maxX, y: neckBottom),
                   controlPoint1: CGPoint(x: bubble.maxX, y: neckTop + (neckBottom - neckTop) * 0.45),
                   controlPoint2: CGPoint(x: key.maxX, y: neckTop + (neckBottom - neckTop) * 0.35))
        p.addLine(to: CGPoint(x: key.maxX, y: key.maxY - kr))
        p.addArc(withCenter: CGPoint(x: key.maxX - kr, y: key.maxY - kr), radius: kr,
                 startAngle: 0, endAngle: .pi / 2, clockwise: true)
        p.addLine(to: CGPoint(x: key.minX + kr, y: key.maxY))
        p.addArc(withCenter: CGPoint(x: key.minX + kr, y: key.maxY - kr), radius: kr,
                 startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        p.addLine(to: CGPoint(x: key.minX, y: neckBottom))
        // Left shoulder: key edge -> bubble edge.
        p.addCurve(to: CGPoint(x: bubble.minX, y: neckTop - br * 0.6),
                   controlPoint1: CGPoint(x: key.minX, y: neckTop + (neckBottom - neckTop) * 0.35),
                   controlPoint2: CGPoint(x: bubble.minX, y: neckTop + (neckBottom - neckTop) * 0.45))
        p.addLine(to: CGPoint(x: bubble.minX, y: bubble.minY + br))
        p.addArc(withCenter: CGPoint(x: bubble.minX + br, y: bubble.minY + br), radius: br,
                 startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
        p.close()
        return p
    }

    /// Lays out the callout around `keyFrame` (grid coordinates) and returns the bubble rect in
    /// this view's coordinates.
    private func layoutCallout(
        keyFrame: CGRect,
        bubbleWidth: CGFloat,
        bubbleHeight: CGFloat,
        containerWidth: CGFloat,
        minY: CGFloat,
        keyRadius: CGFloat,
        asTile: Bool = false
    ) -> CGRect {
        let bubbleW = min(bubbleWidth, containerWidth - 4)
        var bubbleX = keyFrame.midX - bubbleW / 2
        // Edge keys (q, p, ...) shift the bubble inward so it stays on screen.
        bubbleX = min(max(2, bubbleX), containerWidth - bubbleW - 2)
        let bubbleMaxY = keyFrame.minY - 3
        let bubbleY = max(minY, bubbleMaxY - bubbleHeight)
        let bubbleGrid = CGRect(x: bubbleX, y: bubbleY, width: bubbleW, height: max(30, bubbleMaxY - bubbleY))

        let union = bubbleGrid.union(keyFrame)
        frame = union.insetBy(dx: -8, dy: -8)
        let bubble = bubbleGrid.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let key = keyFrame.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let path: CGPath
        if asTile {
            path = UIBezierPath(roundedRect: bubble, cornerRadius: 12).cgPath
        } else if isInked {
            // Hand-drawn edge, cached per callout geometry (a key's callout is built on its first press only).
            let r = { (v: CGFloat) in Int((v * 2).rounded()) }
            let cacheKey = "\(r(bubble.minX)),\(r(bubble.minY)),\(r(bubble.width)),\(r(bubble.height))|\(r(key.minX)),\(r(key.minY)),\(r(key.width)),\(r(key.height))|\(r(keyRadius))"
            path = KeyInkPaths.roughCallout(key: cacheKey, seed: 211) {
                Self.calloutPath(bubble: bubble, key: key, bubbleRadius: 10, keyRadius: keyRadius).cgPath
            }
        } else {
            path = Self.calloutPath(bubble: bubble, key: key, bubbleRadius: 10, keyRadius: keyRadius).cgPath
        }
        shapeLayer.frame = bounds
        shapeLayer.path = path
        shapeLayer.shadowPath = path
        return bubble
    }

    func showSingle(
        text: String,
        above keyFrame: CGRect,
        containerWidth: CGFloat,
        minY: CGFloat,
        fontSize: CGFloat,
        keyRadius: CGFloat,
        isDarkMode: Bool
    ) {
        isHidden = false
        altStack.isHidden = true
        singleLabel.isHidden = false
        let asTile = showsLetterAsTile && !isInked
        applyShapeColors(isDarkMode: isDarkMode, asTile: asTile)

        singleLabel.textColor = keyColors?.colors(dark: isDarkMode).labelColor ?? NativeKeyboardPalette.label(dark: isDarkMode)
        singleLabel.text = text

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bubble = layoutCallout(
            keyFrame: keyFrame,
            bubbleWidth: keyFrame.width + 2 * (asTile ? 12 : 11),
            bubbleHeight: asTile ? 70 : max(48, keyFrame.height * 1.12),
            containerWidth: containerWidth,
            minY: minY,
            keyRadius: keyRadius,
            asTile: asTile
        )
        CATransaction.commit()
        singleLabel.frame = bubble.insetBy(dx: 2, dy: 2).offsetBy(dx: 0, dy: 1)
        if asTile {
            // Over the top row the keyboard's edge leaves a lower tile: the letter shrinks with it (a line of San
            // Francisco is about 1.2 times its size).
            let size = min((fontSize * 1.24).rounded(), (singleLabel.frame.height / 1.2).rounded(.down))
            singleLabel.font = .systemFont(ofSize: size, weight: .regular)
        } else {
            singleLabel.font = .systemFont(ofSize: fontSize, weight: .light)
        }
    }

    func showAlternates(
        _ alternates: [String],
        selectedIndex: Int,
        above keyFrame: CGRect,
        containerWidth: CGFloat,
        minY: CGFloat,
        keyRadius: CGFloat,
        isDarkMode: Bool
    ) {
        isHidden = false
        singleLabel.isHidden = true
        altStack.isHidden = false
        applyShapeColors(isDarkMode: isDarkMode)

        if altLabels.count != alternates.count {
            altLabels.forEach { $0.removeFromSuperview() }
            altLabels.removeAll()
            for alt in alternates {
                let lbl = UILabel()
                lbl.text = alt
                lbl.textAlignment = .center
                lbl.font = .systemFont(ofSize: alt.count > 2 ? 13.5 : 21, weight: .regular)
                lbl.layer.cornerRadius = 7
                lbl.layer.cornerCurve = .continuous
                lbl.clipsToBounds = true
                altStack.addArrangedSubview(lbl)
                altLabels.append(lbl)
            }
        } else {
            for (idx, alt) in alternates.enumerated() {
                altLabels[idx].text = alt
                altLabels[idx].font = .systemFont(ofSize: alt.count > 2 ? 13.5 : 21, weight: .regular)
            }
        }

        updateSelectedAlternate(selectedIndex, isDarkMode: isDarkMode)

        let itemWidth: CGFloat = 38
        let pad: CGFloat = 6
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bubble = layoutCallout(
            keyFrame: keyFrame,
            bubbleWidth: max(keyFrame.width + 22, CGFloat(alternates.count) * itemWidth + pad * 2),
            bubbleHeight: 48,
            containerWidth: containerWidth,
            minY: minY,
            keyRadius: keyRadius
        )
        CATransaction.commit()
        altStack.frame = bubble.insetBy(dx: pad, dy: 5)
    }

    func updateSelectedAlternate(_ selectedIndex: Int, isDarkMode: Bool) {
        for (idx, lbl) in altLabels.enumerated() {
            let selected = (idx == selectedIndex)
            if let c = keyColors?.colors(dark: isDarkMode) {
                lbl.backgroundColor = selected ? c.selectedFillColor : .clear
                lbl.textColor = selected ? c.selectedLabelColor : c.labelColor
                continue
            }
            lbl.backgroundColor = selected ? .systemBlue : .clear
            lbl.textColor = selected ? .white : NativeKeyboardPalette.label(dark: isDarkMode)
        }
    }

    func hide() {
        isHidden = true
    }
}
