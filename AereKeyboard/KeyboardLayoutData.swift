import UIKit

enum KeyboardPage: Equatable {
    case letters
    case numbers
    case symbols
}

enum ShiftState: Equatable {
    case lowercase
    case shifted
    case capsLock

    var isUppercased: Bool {
        self != .lowercase
    }
}

struct ReturnKeyAppearance: Equatable {
    let label: String?
    let systemImage: String?
    let isHighlighted: Bool
    let isDisabledAppearance: Bool

    static func from(
        _ type: UIReturnKeyType,
        hasText: Bool = false,
        enablesReturnKeyAutomatically: Bool = false
    ) -> ReturnKeyAppearance {
        // Native iOS 26/27 rules: the default return key is a plain white key with the ↵ glyph and is
        // never blue. Action types (go/search/send/done/...) are blue whenever they are enabled, and a
        // gray, dimmed key while the host's `enablesReturnKeyAutomatically` disables them (empty field).
        let isActionType = (type != .default)
        let disabledLook = !hasText && isActionType && enablesReturnKeyAutomatically
        let highlighted = isActionType && !disabledLook

        switch type {
        case .go:
            return ReturnKeyAppearance(label: nil, systemImage: "arrow.right", isHighlighted: highlighted, isDisabledAppearance: disabledLook)
        case .search, .google, .yahoo:
            return ReturnKeyAppearance(label: nil, systemImage: "magnifyingglass", isHighlighted: highlighted, isDisabledAppearance: disabledLook)
        case .send:
            return ReturnKeyAppearance(label: nil, systemImage: "paperplane.fill", isHighlighted: highlighted, isDisabledAppearance: disabledLook)
        case .done:
            return ReturnKeyAppearance(label: "done", systemImage: nil, isHighlighted: highlighted, isDisabledAppearance: disabledLook)
        case .next:
            return ReturnKeyAppearance(label: "next", systemImage: nil, isHighlighted: highlighted, isDisabledAppearance: disabledLook)
        case .join:
            return ReturnKeyAppearance(label: "join", systemImage: nil, isHighlighted: highlighted, isDisabledAppearance: disabledLook)
        case .route:
            return ReturnKeyAppearance(label: "route", systemImage: nil, isHighlighted: highlighted, isDisabledAppearance: disabledLook)
        case .continue:
            return ReturnKeyAppearance(label: nil, systemImage: "arrow.right", isHighlighted: highlighted, isDisabledAppearance: disabledLook)
        case .emergencyCall:
            return ReturnKeyAppearance(label: "call", systemImage: nil, isHighlighted: highlighted, isDisabledAppearance: disabledLook)
        case .default:
            return ReturnKeyAppearance(label: nil, systemImage: "return", isHighlighted: highlighted, isDisabledAppearance: false)
        @unknown default:
            return ReturnKeyAppearance(label: nil, systemImage: "return", isHighlighted: highlighted, isDisabledAppearance: false)
        }
    }
}

enum KeyboardLayoutData {
    static let numberStrip: [String] = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]

    static let letterRows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"]
    ]

    static let numberRows: [[String]] = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
        [".", ",", "?", "!", "'"]
    ]

    static let symbolRows: [[String]] = [
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
        ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"],
        [".", ",", "?", "!", "'"]
    ]

    /// Top-row digit hints shown when the dedicated number row is hidden.
    static let topRowDigitMap: [String: String] = [
        "q": "1", "w": "2", "e": "3", "r": "4", "t": "5",
        "y": "6", "u": "7", "i": "8", "o": "9", "p": "0"
    ]

    /// Standard iOS long-press accented / alternate characters.
    private static let baseAlternates: [String: [String]] = [
        "a": ["a", "à", "á", "â", "ä", "æ", "ã", "å", "ā"],
        "c": ["c", "ç", "ć", "č"],
        "e": ["e", "è", "é", "ê", "ë", "ē", "ė", "ę"],
        "i": ["i", "ì", "į", "ī", "í", "ï", "î"],
        "l": ["l", "ł"],
        "n": ["n", "ñ", "ń"],
        "o": ["o", "ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"],
        "s": ["s", "ß", "ś", "š"],
        "u": ["u", "û", "ü", "ù", "ú", "ū"],
        "y": ["y", "ÿ"],
        "z": ["z", "ž", "ź", "ż"],
        ".": [".", ".com", ".org", ".net", "…", "?", "!", ","],
        "-": ["-", "–", "—", "•"],
        "$": ["$", "€", "£", "¥", "¢"],
        "\"": ["\"", "“", "”", "«", "»"],
        "'": ["'", "‘", "’", "`"],
        "?": ["?", "¿"],
        "!": ["!", "¡"],
        "%": ["%", "‰"],
        "&": ["&", "§"],
        "0": ["0", "°"],
        "/": ["/", "\\"]
    ]

    /// Symbols on the home and bottom letter rows (Gboard's US layout): shown as small hints on the keys and offered
    /// first on touch and hold when "Symbols on Letters" is on. The top row keeps its digits (`topRowDigitMap`).
    static let letterSymbolMap: [String: String] = [
        "a": "@", "s": "#", "d": "$", "f": "_", "g": "&", "h": "-", "j": "+", "k": "(", "l": ")",
        "z": "*", "x": "\"", "c": "'", "v": ":", "b": ";", "n": "!", "m": "?"
    ]

    /// Returns long-press alternates for a key, prepending top-row number shortcuts
    /// when the dedicated number row is hidden, and the letter's symbol when symbol hints are on.
    static func alternates(for rawKey: String, isUppercased: Bool, includeTopRowNumbers: Bool,
                           includeLetterSymbols: Bool = false) -> [String] {
        let lower = rawKey.lowercased()
        var list: [String] = []

        if includeTopRowNumbers, let digit = topRowDigitMap[lower] {
            list.append(digit)
        }
        if includeLetterSymbols, let symbol = letterSymbolMap[lower] {
            list.append(symbol)
        }

        if let alts = baseAlternates[lower] {
            for item in alts {
                let formatted = isUppercased && item.count == 1 ? item.uppercased() : item
                if !list.contains(formatted) {
                    list.append(formatted)
                }
            }
        } else if !list.isEmpty {
            let formatted = isUppercased ? rawKey.uppercased() : rawKey
            if !list.contains(formatted) {
                list.append(formatted)
            }
        }

        return list
    }
}

// MARK: - Layout Metrics (measured from the native iOS 27.3 keyboard)

/// Width class of the keyboard extension view. On iPhone Duo the system insets the extension view
/// inside the full-width keyboard platter (closed: 466pt screen -> ~452pt view at x≈7; unfolded:
/// 951pt screen -> ~800pt view at x≈75.5), so every value below is in VIEW coordinates.
enum KeyboardWidthClass: Equatable {
    /// iPhone 17 / 17e class (< 420pt): 43pt keys on a 54pt row pitch.
    case compactPhone
    /// Plus / Pro Max class (420–446pt): 45pt keys on a 56pt row pitch.
    case largePhone
    /// iPhone Duo closed (446–500pt): 45pt keys, narrower keys with wider side margins.
    case foldClosed
    /// iPhone Duo closed, turned to landscape (500–600pt; the view is 528pt wide): Apple's one-piece landscape
    /// keyboard for that display (33.33pt keys on a 42.22pt row pitch), never split. Its globe is in the row.
    case foldClosedLandscape
    /// iPhone Duo unfolded (>= 500pt) with Split Keyboard on: two thumb clusters, 38.7pt keys.
    case wideSplit
    /// iPhone Duo unfolded with Split Keyboard off: one keyboard across the display, Apple's full-size keyboard
    /// (portrait and landscape measured separately, docs/research/apple-keyboard-geometry.md).
    case wideMerged
    /// A regular iPhone (no hinge) in landscape: Apple's landscape keyboard (32pt keys on a 40pt row pitch), never
    /// split. The system draws the globe and dictation keys in the strips beside it.
    case phoneLandscape
}

extension WideKeyboardOrientation {
    /// Keyboard views at least this wide are taken as landscape when the screen can't tell (no window yet, or the
    /// window still reports the cover display). iOS 27.3 iPhone Duo inner display: the keyboard view is 801pt wide in
    /// landscape (951x669 screen) and 655pt in portrait (669x951).
    static let landscapeFallbackMinWidth: CGFloat = 700

    /// Which way the unfolded display is turned, from the keyboard view's width and the screen it is on.
    ///
    /// A keyboard extension can't rely on `UIDevice.orientation` (extensions don't get orientation notifications, and
    /// it is the device's attitude, not the interface's). What it can see is its own width and its window's screen:
    /// - A real frame: the keyboard spans the display's current width, so a keyboard wider than the screen's SHORT side
    ///   means the long side is horizontal: landscape. The short side doesn't change with rotation, so this holds
    ///   whether or not the screen bounds have turned yet in the middle of a rotation.
    /// - A placeholder frame (`keyboardWidth` nil: each appearance first gets a 466x678 frame, see
    ///   `KeyboardViewController.isPlaceholderFrame`): the screen's own aspect (its bounds follow the interface
    ///   orientation: 951x669 landscape, 669x951 portrait).
    /// The screen is only trusted when it is a wide display itself (short side >= `KeyboardLayoutMetrics.wideThreshold`):
    /// early in an appearance an unfolded keyboard's window can still report the 466pt cover display. Without one, the
    /// width alone decides (`landscapeFallbackMinWidth`), and with neither, landscape (the inner display's default).
    static func classify(keyboardWidth: CGFloat?, screenSize: CGSize?) -> WideKeyboardOrientation {
        if let screen = screenSize, min(screen.width, screen.height) >= KeyboardLayoutMetrics.wideThreshold {
            let shortSide = min(screen.width, screen.height)
            let longSide = max(screen.width, screen.height)
            guard let width = keyboardWidth, width <= longSide + 1 else {
                return screen.width >= screen.height ? .landscape : .portrait
            }
            return width > shortSide + 1 ? .landscape : .portrait
        }
        guard let width = keyboardWidth else { return .landscape }
        return width >= landscapeFallbackMinWidth ? .landscape : .portrait
    }
}

/// Every geometric constant of the key grid and suggestion bar for one width class.
///
/// Values come from pixel measurements of Apple's own keyboard on the iOS 27.3 simulator
/// (docs/native-keyboard-measurements.md). Like the system keyboard, the height is set by the
/// width CLASS (fixed row pitch), never by a ratio of the width: wider screens only get wider keys.
struct KeyboardLayoutMetrics: Equatable {
    let widthClass: KeyboardWidthClass
    let width: CGFloat
    let showsNumberRow: Bool

    /// View edge -> first key face (left and right).
    let sideMargin: CGFloat
    /// Horizontal gutter between two key faces.
    let keyGap: CGFloat
    /// Letter key face width + gutter.
    let keyPitch: CGFloat
    /// Letter key face height.
    let keyHeight: CGFloat
    /// Vertical gutter between two key rows.
    let rowGap: CGFloat
    /// Optional 1–0 number row face height.
    let numberRowKeyHeight: CGFloat
    /// Shift / delete (and #+= / 123 on the symbol pages) face width.
    let shiftWidth: CGFloat
    /// Unfolded layouts (split and full): bottom-row 123 and return face width.
    let splitPageKeyWidth: CGFloat
    /// Unfolded layouts (split and full): bottom-row globe, emoji, mic and "." face width.
    let splitUtilityKeyWidth: CGFloat
    /// Height of the SwiftUI suggestion bar above the key grid.
    let suggestionBarHeight: CGFloat
    /// How far the system draws the keyboard platter ABOVE the extension view. Measured 12pt on
    /// iPhone Duo (both postures), 0 on regular iPhones. The extension cannot draw there, so the
    /// requested view height is the native keyboard height minus this padding.
    let platterTopPadding: CGFloat
    /// Grid top -> first key row (row 1 hit frames extend over it).
    let gridTopInset: CGFloat
    /// Last key row -> view bottom (bottom-row hit frames extend over it).
    let gridBottomInset: CGFloat
    let keyCornerRadius: CGFloat
    /// Uppercase letters, digits and symbols.
    let letterFontSize: CGFloat
    /// Lowercase letters (shift off).
    let lowercaseFontSize: CGFloat
    /// Vertical nudge of uppercase letters / digits so their cap height sits where Apple's does.
    let letterYOffset: CGFloat
    /// "123" / "ABC" / "#+=" and text return labels.
    let labelFontSize: CGFloat
    /// SF Symbol point size of shift / delete / globe / mic.
    let symbolPointSize: CGFloat
    /// SF Symbol point size of the return glyph (↵, magnifier, ...).
    let returnSymbolPointSize: CGFloat

    var keyWidth: CGFloat { keyPitch - keyGap }
    var rowPitch: CGFloat { keyHeight + rowGap }
    /// How the gap between two keys is shared. Unfolded, Apple's keyboard gives nearly all of it to the key above and to
    /// the key on the left: a key's touch area starts 1pt above its face and 1.65pt left of it (measured with taps and
    /// from its frames, docs/research/apple-keyboard-geometry.md). Elsewhere neighbours meet in the middle.
    var rowGapToKeyBelow: CGFloat { isWide ? 1 : rowGap / 2 }
    var rowGapToKeyAbove: CGFloat { rowGap - rowGapToKeyBelow }
    var keyGapToKeyRight: CGFloat { isWide ? 1.65 : keyGap / 2 }
    var keyGapToKeyLeft: CGFloat { keyGap - keyGapToKeyRight }
    var isWide: Bool { widthClass == .wideSplit || widthClass == .wideMerged }
    var isSplit: Bool { widthClass == .wideSplit }

    /// Height of the key rows (four letter rows plus the optional number row), without insets.
    var keyStackHeight: CGFloat {
        let base = 4 * keyHeight + 3 * rowGap
        return showsNumberRow ? base + numberRowKeyHeight + rowGap : base
    }

    /// Height of `NativeKeyboardGridView`.
    var gridHeight: CGFloat { gridTopInset + keyStackHeight + gridBottomInset }

    /// Height of the whole extension view (suggestion bar + key grid).
    var totalHeight: CGFloat { suggestionBarHeight + gridHeight }

    /// Visible keyboard (platter) top edge -> first key row top (native: 52 closed, 50 unfolded).
    var topToFirstRow: CGFloat { platterTopPadding + suggestionBarHeight + gridTopInset }

    /// Visible keyboard height from the platter top to the bottom of the extension view.
    var visibleKeyboardHeight: CGFloat { platterTopPadding + totalHeight }

    /// Vertical centre of the suggestion text and hairlines in bar coordinates. Native: 25pt below
    /// the platter top (24pt-tall dividers centred there).
    var suggestionCenterY: CGFloat { max(12, min(suggestionBarHeight - 12, 25 - platterTopPadding)) }

    /// A chip in the bar (a hand-drawn capsule `nominal` points tall, centred on the words). The host shows nothing
    /// above the keyboard's view, so where the words sit close to its top (the closed Duo with the host's strip:
    /// `suggestionCenterY` 13; an iPhone re-shown at its own height: 12) the capsule shrinks to fit, down to 24pt, and
    /// moves down only as much as it still needs (owner's report 2026-11-29: the chips' tops were cut off). `top` is in
    /// the bar's coordinates (its top is the view's).
    func barChip(height nominal: CGFloat) -> (height: CGFloat, top: CGFloat) {
        let gap: CGFloat = 1.5
        let height = min(nominal, max(24, 2 * (suggestionCenterY - gap)))
        let center = max(suggestionCenterY, height / 2 + gap)
        return (height, center - height / 2)
    }

    // MARK: Split-cluster helpers (view coordinates)

    /// The least width of one half of the space bar, unless the other half is in the way (docs/research/split-typing.md).
    var splitSpaceMinWidth: CGFloat { 100 }
    /// Left edge of the right-hand cluster's top row (Y).
    var splitRightRow1MinX: CGFloat { width - sideMargin - (5 * keyPitch - keyGap) }
    /// Left edge of the right-hand cluster's home row (duplicated G).
    var splitRightRow2MinX: CGFloat { width - sideMargin - (5.5 * keyPitch - keyGap) }
    /// Right edge of the left-hand cluster's top row (T).
    var splitLeftRow1MaxX: CGFloat { sideMargin + 5 * keyPitch - keyGap }
    /// Right edge of the left-hand cluster's home row (G).
    var splitLeftRow2MaxX: CGFloat { sideMargin + 5.5 * keyPitch - keyGap }

    // MARK: One-handed mode (keys)

    /// The same keys squeezed into `newWidth` points (one-handed mode): the width class, heights, fonts and insets
    /// stay those of the full keyboard, so the rows stay where the thumbs expect them; only the key pitch narrows.
    func narrowed(to newWidth: CGFloat) -> KeyboardLayoutMetrics {
        let w = max(1, newWidth)
        let pitch = (w - 2 * sideMargin + keyGap) / 10
        return KeyboardLayoutMetrics(
            widthClass: widthClass, width: w, showsNumberRow: showsNumberRow, sideMargin: sideMargin, keyGap: keyGap,
            keyPitch: pitch, keyHeight: keyHeight, rowGap: rowGap, numberRowKeyHeight: numberRowKeyHeight,
            shiftWidth: (pitch * 1.155 * 4).rounded() / 4, splitPageKeyWidth: splitPageKeyWidth,
            splitUtilityKeyWidth: splitUtilityKeyWidth, suggestionBarHeight: suggestionBarHeight,
            platterTopPadding: platterTopPadding, gridTopInset: gridTopInset, gridBottomInset: gridBottomInset,
            keyCornerRadius: keyCornerRadius, letterFontSize: letterFontSize, lowercaseFontSize: lowercaseFontSize,
            letterYOffset: letterYOffset, labelFontSize: labelFontSize, symbolPointSize: symbolPointSize,
            returnSymbolPointSize: returnSymbolPointSize)
    }

    /// Width of the strip beside the one-handed keys (side arrow and full-width button).
    static func oneHandedRailWidth(forKeyboardWidth width: CGFloat) -> CGFloat {
        max(48, (width * 0.13).rounded())
    }

    static let wideThreshold: CGFloat = 500
    /// Narrowest iPhone Duo closed view (wider than any other iPhone's keyboard).
    static let foldClosedMinWidth: CGFloat = 446
    /// Keyboards at least `wideThreshold` but narrower than this are the closed iPhone Duo's in landscape (528pt on
    /// iOS 27.3); the unfolded display's are 655 (portrait) and 801 (landscape), every iPhone's landscape one 690+.
    static let foldClosedLandscapeMaxWidth: CGFloat = 600

    /// Whether a keyboard this wide is the unfolded iPhone Duo's (split or full-size): wide, not the closed Duo's
    /// landscape one, and not a regular iPhone's in landscape.
    static func isUnfoldedWidth(_ width: CGFloat, phoneLandscape: Bool) -> Bool {
        width >= foldClosedLandscapeMaxWidth && !phoneLandscape
    }

    /// Whether a keyboard this wide is a regular iPhone's in landscape (Apple's landscape layout) rather than the
    /// unfolded iPhone Duo's (split or full-size). Only a screen whose short side is a phone's (< 446pt; the Duo's
    /// displays are 466 and 669, iPads wider) and whose own size class is vertically compact (an iPhone turned to
    /// landscape) is a phone in landscape. The SCREEN's size class, not the view's: a keyboard's window is only as
    /// tall as the keyboard, so its own traits read compact in portrait too. No screen, or a portrait one (unit
    /// tests lay out Duo widths on a portrait iPhone simulator), keeps the unfolded layouts.
    static func isPhoneLandscape(keyboardWidth: CGFloat, screenSize: CGSize?,
                                 verticalSizeClass: UIUserInterfaceSizeClass) -> Bool {
        guard keyboardWidth >= wideThreshold, let screen = screenSize,
              min(screen.width, screen.height) < foldClosedMinWidth else { return false }
        return verticalSizeClass == .compact
    }

    /// Whether a screen is the closed iPhone Duo's outer display (short side 466pt, between every other iPhone's and
    /// the unfolded display's 669). Nil (no screen yet): false.
    static func isClosedDuoScreen(_ size: CGSize?) -> Bool {
        guard let size else { return false }
        let shortSide = min(size.width, size.height)
        return shortSide >= foldClosedMinWidth && shortSide < wideThreshold
    }

    /// `isPhoneLandscape` for the screen a view is on (nil: not on one yet).
    static func isPhoneLandscape(keyboardWidth: CGFloat, screen: UIScreen?) -> Bool {
        guard let screen else { return false }
        return isPhoneLandscape(keyboardWidth: keyboardWidth, screenSize: screen.bounds.size,
                                verticalSizeClass: screen.traitCollection.verticalSizeClass)
    }

    /// The width class for a width, with the split setting of the orientation the wide keyboard is in. Narrow
    /// keyboards (every iPhone but the unfolded Duo) ignore the preferences.
    static func widthClass(for width: CGFloat, preferences: SplitKeyboardPreferences,
                           orientation: WideKeyboardOrientation, phoneLandscape: Bool = false) -> KeyboardWidthClass {
        widthClass(for: width, splitEnabled: preferences.isSplit(for: orientation), phoneLandscape: phoneLandscape)
    }

    /// - Parameter phoneLandscape: the keyboard is a regular iPhone's in landscape (`isPhoneLandscape`); wide
    ///   keyboards are the unfolded iPhone Duo's otherwise.
    static func widthClass(for width: CGFloat, splitEnabled: Bool, phoneLandscape: Bool = false) -> KeyboardWidthClass {
        if width >= wideThreshold {
            if width < foldClosedLandscapeMaxWidth { return .foldClosedLandscape }
            if phoneLandscape { return .phoneLandscape }
            return splitEnabled ? .wideSplit : .wideMerged
        }
        if width >= foldClosedMinWidth { return .foldClosed }
        if width >= 420 { return .largePhone }
        return .compactPhone
    }

    /// How a presentation of the keyboard reached the screen, as far as the iPhone Duo host's platter
    /// strip is concerned (see `classifyPresentation`; Apple's own keyboard always gets the full one).
    enum HostPresentation: Equatable {
        /// The host draws the full strip: it laid the platter out from its default frame or our own height.
        case fresh
        /// Re-presented straight at our own (cached) height: globe switch, dismiss + re-show.
        case cachedHeight
        /// Any other re-presentation, e.g. after a fold / unfold.
        case resized
    }

    /// Points of platter strip the host leaves out once it draws the short strip: the same after a globe switch and
    /// after a fold (measured on the iOS 27.3 simulator, `KeyboardHeightConsistencyTests`: the closed strip is
    /// 4-4.67pt either way, so a 7pt taller bar puts the visible keyboard within 0.7pt of the fresh one; 5pt left it
    /// 1.3-2pt short, and the old 4.33 after a fold 2.3pt short. Unfolded landscape: 5pt, within 0.3pt. Unfolded
    /// portrait (655pt wide): 7pt; 5 left it 2pt short after the globe and back, split and full alike, E2E on 76e5347).
    static func platterShortfall(for widthClass: KeyboardWidthClass, presentation: HostPresentation,
                                 width: CGFloat = 801) -> CGFloat {
        guard presentation != .fresh else { return 0 }
        switch widthClass {
        // Closed landscape: assumed like portrait (the same host strip), checked by
        // `KeyboardHeightConsistencyTests` in landscape.
        case .foldClosed, .foldClosedLandscape: return 7
        case .wideSplit, .wideMerged: return width < 700 ? 7 : 5
        // Regular iPhones: never compensated. The simulator drew 17pt MORE platter above the portrait view after a
        // globe round trip, and the bar gave it back; a real iPhone 17 Pro in a chat app did not draw it, so the
        // bar shrank to 26pt and the keys sat 16pt too close to the keyboard's top edge (owner's screenshot,
        // 2026-12-11). Hex keeps one fixed bar height per device and never reacts to the host's presentation; so do
        // we. The worst case is a keyboard a few points taller than Apple's, never a squeezed bar.
        case .compactPhone, .largePhone: return 0
        case .phoneLandscape: return 0
        }
    }

    /// The frame the host gives a third-party keyboard's view before it grows it to the keyboard's own height
    /// (iOS 27.3 iPhone Duo: 452x224 closed, 801x207 unfolded in landscape, 655x239 unfolded in portrait).
    /// - Parameter width: the view's width (tells the unfolded display's orientation apart).
    static func hostDefaultHeight(for widthClass: KeyboardWidthClass, width: CGFloat = 801) -> CGFloat? {
        switch widthClass {
        case .foldClosed, .foldClosedLandscape: return 224
        case .wideSplit, .wideMerged:
            return WideKeyboardOrientation.classify(keyboardWidth: width, screenSize: nil) == .portrait ? 239 : 207
        case .compactPhone, .largePhone, .phoneLandscape: return nil
        }
    }

    /// Classifies a presentation from the view's first real frame (see `HostPresentation`).
    ///
    /// Measured on the iOS 27.3 iPhone Duo simulator (platter top against Apple's):
    /// - The host draws its full 12pt strip when it lays the platter out from its default frame or from our nominal
    ///   height: the first presentation, an app launch in a reused extension process, a dismiss + re-show, the other
    ///   app in split view (both share one extension process), with or without a fold earlier in the process.
    ///   Growing the bar there made the keyboard 4.5-7pt taller than Apple's.
    /// - It draws the shorter strip when the view arrives at another height: another keyboard's, the other display's
    ///   (fold / unfold while hidden), or our own compensated height (a host that is already drawing the short strip
    ///   keeps doing so), and when we come back from another keyboard in the same text session (globe), even at
    ///   the default frame or our nominal height (`returningToSameDocument`), and on the other display than the last
    ///   presentation (`displayChanged`: the keyboard closed for a fold / unfold and came back at the default frame).
    /// `keyHeightOffset` must be the one in use, or a taller or shorter key height reads as foreign.
    static func classifyPresentation(viewSize size: CGSize, showNumberRow: Bool, splitEnabled: Bool,
                                     keyHeightOffset: CGFloat, firstInProcess: Bool,
                                     returningToSameDocument: Bool = false,
                                     displayChanged: Bool = false) -> HostPresentation {
        if firstInProcess { return .fresh }
        func height(_ presentation: HostPresentation) -> CGFloat {
            resolve(width: size.width, showNumberRow: showNumberRow, splitEnabled: splitEnabled,
                    hostPresentation: presentation, keyHeightOffset: keyHeightOffset).totalHeight
        }
        func matches(_ value: CGFloat) -> Bool { abs(size.height - value) < 0.5 }
        let widthClass = widthClass(for: size.width, splitEnabled: splitEnabled)
        // On the other display than the last presentation (folded / unfolded since), even at the default frame.
        if displayChanged { return .resized }
        // Back from another keyboard: the host re-presents us like a cached re-show (closed strip 5pt, unfolded 7.67).
        if let hostDefault = hostDefaultHeight(for: widthClass, width: size.width), matches(hostDefault) {
            return returningToSameDocument ? .cachedHeight : .fresh
        }
        if matches(height(.fresh)) { return returningToSameDocument ? .cachedHeight : .fresh }
        if matches(height(.cachedHeight)) || matches(height(.resized)) { return .cachedHeight }
        return .resized
    }

    /// - Parameter hostPresentation: how the host presented the view (see `HostPresentation`). The
    ///   suggestion bar grows by the platter the host left out so the visible keyboard top and the
    ///   suggestion row stay where Apple's are.
    /// - Parameter keyHeightOffset: points added to the native key height (the user's S / M / L / XL key
    ///   height, `KeyHeightPreset`). Every key row grows; gutters, insets and the bar stay native.
    /// - Parameter phoneLandscape: a regular iPhone in landscape (`isPhoneLandscape`): Apple's landscape keyboard
    ///   instead of the unfolded iPhone Duo's.
    static func resolve(width rawWidth: CGFloat, showNumberRow: Bool, splitEnabled: Bool,
                        hostPresentation: HostPresentation = .fresh,
                        keyHeightOffset: CGFloat = 0, phoneLandscape: Bool = false) -> KeyboardLayoutMetrics {
        let width = max(rawWidth, 1)
        let widthClass = widthClass(for: width, splitEnabled: splitEnabled, phoneLandscape: phoneLandscape)
        let platterShortfall = platterShortfall(for: widthClass, presentation: hostPresentation, width: width)
        switch widthClass {
        case .compactPhone, .largePhone, .foldClosed:
            // iPhone 17 (402): margin 6.5, keys 33.5x43, gap 6, row pitch 54. The extension frame on
            // Face ID phones ends ~4pt above where Apple's bottom row ends (the chin with the system
            // globe/mic sits below it), so the bar is trimmed to keep the keyboard's TOP edge native.
            // iPhone 18 Pro Max (440): margin 6.5, keys 37.3x45, row pitch 56, 52pt top->row 1.
            // iPhone Duo closed (466 screen / 452 view): margin 18.5 on screen (11.5 in the view),
            // keys 37.5x45, gap 6, pitch 43.5, row pitch 56, 52pt platter top->row 1 (12pt of it is
            // system platter above the view), last row 7pt above the view bottom.
            let compact = widthClass == .compactPhone
            let fold = widthClass == .foldClosed
            let platterPad: CGFloat = fold ? max(0, 12 - platterShortfall) : max(0, -platterShortfall)
            let margin: CGFloat = fold ? 11.5 : 6.5
            let gap: CGFloat = 6
            let pitch = (width - 2 * margin + gap) / 10
            let topInset: CGFloat = 4
            let topToRow: CGFloat = compact ? 47 : 52
            return KeyboardLayoutMetrics(
                widthClass: widthClass,
                width: width,
                showsNumberRow: showNumberRow,
                sideMargin: margin,
                keyGap: gap,
                keyPitch: pitch,
                keyHeight: (compact ? 43 : 45) + keyHeightOffset,
                rowGap: 11,
                numberRowKeyHeight: compact ? 33 : 34,
                shiftWidth: (pitch * 1.155 * 4).rounded() / 4,
                splitPageKeyWidth: 0,
                splitUtilityKeyWidth: 0,
                suggestionBarHeight: topToRow - platterPad - topInset,
                platterTopPadding: platterPad,
                gridTopInset: topInset,
                gridBottomInset: compact ? 1 : 7,
                keyCornerRadius: 9.5,
                letterFontSize: fold ? 19 : 21.75,
                lowercaseFontSize: fold ? 21.1 : 24.15,
                letterYOffset: fold ? 0.67 : 0.33,
                labelFontSize: fold ? 15.5 : 18.25,
                symbolPointSize: fold ? 20 : 19,
                returnSymbolPointSize: 19
            )

        case .foldClosedLandscape:
            // iPhone Duo closed in landscape (678x466 screen, 528pt view at x 75), Apple's keyboard measured on iOS
            // 27.3 (`AppleKeyboardGeometryProbe`, closed, landscape): one piece, keys 45.5 x 33.33 on a 7pt gap (pitch
            // 52.5), 5pt from the view edges, row pitch 42.22 (rows at 286 / 328.33 / 370.67 / 412.67 on screen),
            // shift / delete 61.33, bottom row 123 71.67 | globe | space | mic | return 71.67 on the home-row columns,
            // platter top -> row 1 49.33 (the host draws ~11.33pt of it above the view, like the closed portrait
            // strip), last row 4pt above the view bottom.
            let margin: CGFloat = 5
            let gap: CGFloat = 7
            let pitch = (width - 2 * margin + gap) / 10
            let topInset: CGFloat = 4
            let platterPad = max(0, 12 - platterShortfall)
            return KeyboardLayoutMetrics(
                widthClass: widthClass,
                width: width,
                showsNumberRow: showNumberRow,
                sideMargin: margin,
                keyGap: gap,
                keyPitch: pitch,
                keyHeight: 33.33 + keyHeightOffset,
                rowGap: 8.89,
                numberRowKeyHeight: 26,
                shiftWidth: pitch * 1.168,
                splitPageKeyWidth: 0,
                splitUtilityKeyWidth: 0,
                suggestionBarHeight: 50 - platterPad - topInset,
                platterTopPadding: platterPad,
                gridTopInset: topInset,
                gridBottomInset: 4,
                keyCornerRadius: 9.5,
                letterFontSize: 18.8,
                lowercaseFontSize: 20.9,
                letterYOffset: 0.33,
                labelFontSize: 15.25,
                symbolPointSize: 18,
                returnSymbolPointSize: 17
            )

        case .phoneLandscape:
            // iPhone 17 / 17 Pro (874x402 screen, 724pt view at x 75) and 17 Pro Max (956x440, 722pt view at x 117),
            // measured on iOS 27.3: keys 66.2 / 66.0 x 32 on a 6pt gap, 4pt from the view edges, row pitch 40,
            // shift / delete 88, platter top -> row 1 50.67 (50 in the view: the platter edge reads 0.67pt above it),
            // last row 2pt above the view bottom. No platter strip.
            let margin: CGFloat = 4
            let gap: CGFloat = 6
            let pitch = (width - 2 * margin + gap) / 10
            let topInset: CGFloat = 4
            return KeyboardLayoutMetrics(
                widthClass: widthClass,
                width: width,
                showsNumberRow: showNumberRow,
                sideMargin: margin,
                keyGap: gap,
                keyPitch: pitch,
                keyHeight: 32 + keyHeightOffset,
                rowGap: 8,
                numberRowKeyHeight: 26,
                shiftWidth: pitch * 1.219,
                splitPageKeyWidth: 0,
                splitUtilityKeyWidth: 0,
                suggestionBarHeight: 50 - topInset,
                platterTopPadding: 0,
                gridTopInset: topInset,
                gridBottomInset: 2,
                keyCornerRadius: 9.5,
                letterFontSize: 18.8,
                lowercaseFontSize: 20.9,
                letterYOffset: 0.33,
                labelFontSize: 15.25,
                symbolPointSize: 18,
                returnSymbolPointSize: 17
            )

        case .wideMerged:
            return resolveFullUnfolded(width: width, showNumberRow: showNumberRow, platterShortfall: platterShortfall,
                                       keyHeightOffset: keyHeightOffset)

        case .wideSplit:
            // Landscape, as Apple's (951 screen / 801 view): keys 47x38.67, gap 10, pitch 57, row pitch
            // 51.78, side margin 85 on screen (9.5 in the view), 50pt top->row 1, last row 4pt above
            // the view bottom. Shift/delete 64, 123/return 67.7, globe/mic 41.7 wide.
            // Portrait is ours (Apple never splits there): the rows of its full keyboard in that orientation, since
            // landscape's shorter ones gave twice the wrong words, and a narrower channel for wider keys
            // (docs/research/split-typing.md).
            let portrait = WideKeyboardOrientation.classify(keyboardWidth: width, screenSize: nil) == .portrait
            let margin: CGFloat = 9.5
            let nativePitch: CGFloat = 57
            let nativeGap: CGFloat = 10
            // Keep a centre channel between the thumbs; narrower unfolded widths shrink the keys instead.
            let minChannel = max(56, (width * (portrait ? 0.11 : 0.16)).rounded())
            let clusterSpan = (width - 2 * margin - minChannel) / 2
            let pitch = max(min(nativePitch, (clusterSpan + nativeGap) / 5.5), 30)
            let scale = pitch / nativePitch
            let gap = nativeGap * scale
            let topInset: CGFloat = 4
            let topToRow: CGFloat = portrait ? 52 : 50
            return KeyboardLayoutMetrics(
                widthClass: widthClass,
                width: width,
                showsNumberRow: showNumberRow,
                sideMargin: margin,
                keyGap: gap,
                keyPitch: pitch,
                keyHeight: (portrait ? 45.67 : 38.67) + keyHeightOffset,
                rowGap: portrait ? 14.11 : 13.11,
                numberRowKeyHeight: portrait ? 35 : 30,
                shiftWidth: 64 * scale,
                splitPageKeyWidth: 67.67 * scale,
                splitUtilityKeyWidth: 41.67 * scale,
                suggestionBarHeight: topToRow - max(0, 12 - platterShortfall) - topInset,
                platterTopPadding: max(0, 12 - platterShortfall),
                gridTopInset: topInset,
                gridBottomInset: portrait ? 3 : 4,
                keyCornerRadius: 9.5,
                letterFontSize: 20,
                lowercaseFontSize: 22.2,
                letterYOffset: 0,
                labelFontSize: 14.25,
                symbolPointSize: 20,
                returnSymbolPointSize: 19
            )
        }
    }

    /// Apple's full-size keyboard on the unfolded iPhone Duo (Split Keyboard off), measured on the iOS 27.3
    /// simulator (docs/research/apple-keyboard-geometry.md). One layout per orientation of the inner display,
    /// told apart by the keyboard view's width (`WideKeyboardOrientation.classify` without a screen):
    /// - Portrait (669-wide display, 655pt view at x 7): Q at 18 on screen (11 in the view), keys 55.2 x 45.67 on a
    ///   9pt gap (pitch 64.2), row pitch 59.78, shift / delete 74.33, bottom row 123 81 | globe 51 | ... | return 81,
    ///   platter top -> row 1 52.67, last row 3pt above the view bottom.
    /// - Landscape (951-wide display, 801pt view at x 75): Q at 84.67 on screen (10 in the view), keys 69.1 x 38.67
    ///   on a 10pt gap (pitch 79.1), row pitch 51.78, shift / delete 92.67, bottom row 123 101 | globe 63.8 | ... |
    ///   return 101, platter top -> row 1 50.67, last row 4pt above the view bottom.
    /// Other widths keep the orientation's margins, gaps and heights; the bottom-row keys scale with the pitch.
    private static func resolveFullUnfolded(width: CGFloat, showNumberRow: Bool, platterShortfall: CGFloat,
                                            keyHeightOffset: CGFloat) -> KeyboardLayoutMetrics {
        let portrait = WideKeyboardOrientation.classify(keyboardWidth: width, screenSize: nil) == .portrait
        let margin: CGFloat = portrait ? 11 : 10
        let gap: CGFloat = portrait ? 9 : 10
        let nativePitch: CGFloat = portrait ? 64.2 : 79.1
        let pitch = max((width - 2 * margin + gap) / 10, 30)
        let scale = pitch / nativePitch
        let platterPad = max(0, 12 - platterShortfall)
        let topInset: CGFloat = 4
        // Platter top -> row 1 (the screen measures 0.67pt more: the platter's soft top edge, as on the split layout).
        let topToRow: CGFloat = portrait ? 52 : 50
        return KeyboardLayoutMetrics(
            widthClass: .wideMerged,
            width: width,
            showsNumberRow: showNumberRow,
            sideMargin: margin,
            keyGap: gap,
            keyPitch: pitch,
            keyHeight: (portrait ? 45.67 : 38.67) + keyHeightOffset,
            rowGap: portrait ? 14.11 : 13.11,
            numberRowKeyHeight: portrait ? 35 : 30,
            shiftWidth: (portrait ? 74.33 : 92.67) * scale,
            splitPageKeyWidth: (portrait ? 81 : 101) * scale,
            splitUtilityKeyWidth: (portrait ? 51 : 63.83) * scale,
            suggestionBarHeight: topToRow - platterPad - topInset,
            platterTopPadding: platterPad,
            gridTopInset: topInset,
            gridBottomInset: portrait ? 3 : 4,
            keyCornerRadius: 9.5,
            letterFontSize: portrait ? 23.7 : 24.3,
            lowercaseFontSize: portrait ? 26.3 : 27,
            letterYOffset: 0,
            labelFontSize: portrait ? 17.75 : 16.5,
            symbolPointSize: 20,
            returnSymbolPointSize: 19
        )
    }
}
