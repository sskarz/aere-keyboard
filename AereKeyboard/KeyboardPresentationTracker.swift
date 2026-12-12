import CoreGraphics

/// Decides, once per appearance, how the host presented the keyboard as far as the iPhone Duo's platter strip is
/// concerned (`KeyboardLayoutMetrics.HostPresentation`), and remembers it for the whole extension process.
///
/// The Duo host draws 12pt of platter above the extension view until something in that host session moves the
/// keyboard to another height (a globe switch to another keyboard and back, a fold or unfold). From then on it
/// draws a shorter strip, on every later presentation in that session, and Aere's bar grows to make up for it.
/// The extension can't see the strip, so the state is read from the first frame the host gives the view: the
/// host lays a re-presented keyboard out at the height it last had, so our own last height carries our last state.
///
/// Measured on the iOS 27.3 simulator (`KeyboardHeightConsistencyTests`):
/// - Rotation keeps the full strip: the keyboard comes back at the other orientation's height, which is not
///   another keyboard's. Treating it as a re-presentation made the closed Duo 4.3pt taller after a rotation, for
///   good (each later appearance arrived at that taller height and kept it).
/// - Dismiss + re-show and leaving the app and coming back keep whatever strip the host was drawing.
/// - Regular iPhones are not compensated at all (a simulator-only measurement of an extra 17pt platter squeezed the
///   bar on a real iPhone 17 Pro; see `KeyboardLayoutMetrics.platterShortfall`). Their landscape keyboard is as wide
///   as the unfolded Duo's, which is why the display, not the width, tells the two apart.
struct KeyboardPresentationTracker {
    /// The presentation in effect when the keyboard was last shown, and the height the view had then.
    private(set) var lastPresentation: KeyboardLayoutMetrics.HostPresentation = .fresh
    private(set) var lastShownHeight: CGFloat?
    /// Short side of the screen the keyboard was last presented on (the closed and unfolded Duo displays differ;
    /// a rotation doesn't change it).
    private(set) var lastDisplay: CGFloat?
    private(set) var hasPresented = false
    /// A fold or unfold happened while the keyboard was up: the next appearance is on a re-laid-out platter too.
    private var displayChangedWhileShown = false

    /// Whether the host draws a platter strip above the extension view on this screen: the iPhone Duo's displays
    /// (466pt and wider on their short side), never a regular iPhone (440pt at most).
    static func hostDrawsPlatterStrip(screenSize: CGSize) -> Bool {
        min(screenSize.width, screenSize.height) >= 460
    }

    /// The presentation for an appearance, from the view's first real frame (not the placeholder).
    /// - Parameter returningToSameDocument: back from another keyboard in the same text session (globe).
    mutating func classifyAppearance(viewSize: CGSize, screenSize: CGSize, showNumberRow: Bool, splitEnabled: Bool,
                                     keyHeightOffset: CGFloat,
                                     returningToSameDocument: Bool) -> KeyboardLayoutMetrics.HostPresentation {
        let display = min(screenSize.width, screenSize.height)
        let first = !hasPresented
        let displayChanged = displayChangedWhileShown || (lastDisplay.map { abs($0 - display) > 1 } ?? false)
        let lastHeight = lastShownHeight
        displayChangedWhileShown = false
        hasPresented = true
        lastDisplay = display
        lastShownHeight = nil // set again once this appearance is laid out (`noteShown`)
        if first { return remember(.fresh) }
        guard Self.hostDrawsPlatterStrip(screenSize: screenSize) else {
            return remember(Self.phonePresentation(viewSize: viewSize, lastHeight: lastHeight, last: lastPresentation,
                                                   showNumberRow: showNumberRow, keyHeightOffset: keyHeightOffset,
                                                   returningToSameDocument: returningToSameDocument))
        }
        // Folded or unfolded since the last presentation: the host re-lays out the platter for the other display.
        if displayChanged { return remember(.resized) }
        // The host laid the view out at the height it had when last shown (dismiss + re-show, back in the app, a
        // rotation): whatever strip it was drawing then, it still draws.
        if !returningToSameDocument, let lastHeight, abs(viewSize.height - lastHeight) < 0.5 {
            return remember(lastPresentation)
        }
        let classified = KeyboardLayoutMetrics.classifyPresentation(
            viewSize: viewSize, showNumberRow: showNumberRow, splitEnabled: splitEnabled,
            keyHeightOffset: keyHeightOffset, firstInProcess: false,
            returningToSameDocument: returningToSameDocument)
        // A first frame that isn't ours for the current settings (`.resized` is the classifier's catch-all) but is
        // ours for other ones: split <-> full or the number row changed since the host last laid us out. That isn't
        // another keyboard and doesn't change the strip: keep the last state (the short strip when we're back from
        // another keyboard). E2E on 76e5347: switching to Full from ••• made every later re-show on the unfolded Duo
        // 5pt taller. Any other height (Apple's keyboard's, say) still reads as a re-presentation.
        if classified == .resized,
           Self.isOwnHeightWithOtherSettings(viewSize, keyHeightOffset: keyHeightOffset) {
            return remember(returningToSameDocument ? .cachedHeight : lastPresentation)
        }
        return remember(classified)
    }

    /// Whether `size.height` is one Aere asks for at this width with some split / number-row setting.
    static func isOwnHeightWithOtherSettings(_ size: CGSize, keyHeightOffset: CGFloat) -> Bool {
        for split in [false, true] {
            for numberRow in [false, true] {
                for presentation in [KeyboardLayoutMetrics.HostPresentation.fresh, .cachedHeight] {
                    let height = KeyboardLayoutMetrics.resolve(width: size.width, showNumberRow: numberRow,
                                                               splitEnabled: split, hostPresentation: presentation,
                                                               keyHeightOffset: keyHeightOffset).totalHeight
                    if abs(size.height - height) < 0.5 { return true }
                }
            }
        }
        return false
    }

    /// A regular iPhone: always the one fixed height (`platterShortfall` is 0 there, so every presentation lays out
    /// the same). The host's platter on iPhones can't be read from the extension, and what the simulator showed
    /// after a globe switch did not happen on a real iPhone 17 Pro.
    private static func phonePresentation(viewSize: CGSize, lastHeight: CGFloat?, last: KeyboardLayoutMetrics.HostPresentation,
                                          showNumberRow: Bool, keyHeightOffset: CGFloat,
                                          returningToSameDocument: Bool) -> KeyboardLayoutMetrics.HostPresentation {
        .fresh
    }

    /// A layout while the keyboard is shown: records the height the host gave the view and, after a fold or unfold
    /// with the keyboard up, returns the new presentation (nil when nothing changed).
    mutating func noteShown(viewHeight: CGFloat, screenSize: CGSize,
                            presentation: KeyboardLayoutMetrics.HostPresentation) -> KeyboardLayoutMetrics.HostPresentation? {
        let display = min(screenSize.width, screenSize.height)
        if let lastDisplay, abs(lastDisplay - display) > 1 {
            self.lastDisplay = display
            lastShownHeight = nil
            displayChangedWhileShown = true
            return remember(Self.hostDrawsPlatterStrip(screenSize: screenSize) ? .resized : .fresh)
        }
        lastDisplay = display
        lastShownHeight = viewHeight
        lastPresentation = presentation
        return nil
    }

    private mutating func remember(_ presentation: KeyboardLayoutMetrics.HostPresentation) -> KeyboardLayoutMetrics.HostPresentation {
        lastPresentation = presentation
        return presentation
    }
}
