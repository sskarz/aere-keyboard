import CoreGraphics
import XCTest

/// The keyboard's height per appearance (`KeyboardPresentationTracker` + `KeyboardLayoutMetrics`): replays the frames
/// the iOS 27.3 simulator gave the keyboard (lifecycle traces from `KeyboardHeightConsistencyTests`) and checks the
/// height it asks for is the same every time on one display and orientation, unless the host really changed the
/// platter strip it draws.
final class KeyboardPresentationTrackerTests: XCTestCase {
    private typealias Presentation = KeyboardLayoutMetrics.HostPresentation

    private let iPhonePortrait = CGSize(width: 402, height: 874)
    private let iPhoneLandscape = CGSize(width: 874, height: 402)
    private let closedPortrait = CGSize(width: 466, height: 678)
    private let closedLandscape = CGSize(width: 678, height: 466)
    private let unfolded = CGSize(width: 951, height: 802)

    /// Drives the tracker like the controller: classify the first frame, then report the height the host settled on.
    private struct Session {
        var tracker = KeyboardPresentationTracker()
        var keyHeightOffset: CGFloat = 0

        func height(width: CGFloat, _ presentation: Presentation) -> CGFloat {
            KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: true,
                                          hostPresentation: presentation, keyHeightOffset: keyHeightOffset).totalHeight
        }

        /// One appearance: the view arrives at `arrival` (the host's default frame, or whatever height it last had)
        /// and is then laid out at the height asked for. Returns that height.
        @discardableResult
        mutating func appear(width: CGFloat, arrival: CGFloat, screen: CGSize, globeBack: Bool = false) -> (CGFloat, Presentation) {
            let presentation = tracker.classifyAppearance(
                viewSize: CGSize(width: width, height: arrival), screenSize: screen, showNumberRow: false,
                splitEnabled: true, keyHeightOffset: keyHeightOffset, returningToSameDocument: globeBack)
            let settled = height(width: width, presentation)
            _ = tracker.noteShown(viewHeight: settled, screenSize: screen, presentation: presentation)
            return (settled, presentation)
        }
    }

    /// The bug: on the closed Duo, a rotation was taken for a re-presentation (the keyboard arrives at the other
    /// orientation's height), so portrait came back 4.33pt taller and stayed that way (measured 275.67pt visible
    /// instead of 271.33). The host keeps its full strip on a rotation: the height must not change.
    func testRotationKeepsTheHeightOnTheClosedDuo() {
        var session = Session()
        let (portrait, first) = session.appear(width: 452, arrival: 224, screen: closedPortrait)
        XCTAssertEqual(first, .fresh)
        XCTAssertEqual(portrait, session.height(width: 452, .fresh), accuracy: 0.01)
        var landscapeHeight: CGFloat?
        for round in 1...3 {
            // Turned: the keyboard comes back at the portrait height, 528pt wide.
            let (landscape, p1) = session.appear(width: 528, arrival: portrait, screen: closedLandscape)
            XCTAssertEqual(p1, .fresh, "round \(round): landscape after a rotation")
            if let landscapeHeight { XCTAssertEqual(landscape, landscapeHeight, accuracy: 0.01) }
            landscapeHeight = landscape
            // And back: at the landscape height.
            let (back, p2) = session.appear(width: 452, arrival: landscape, screen: closedPortrait)
            XCTAssertEqual(p2, .fresh, "round \(round): portrait after a rotation")
            XCTAssertEqual(back, portrait, accuracy: 0.01, "round \(round): portrait height after rotating back")
        }
    }

    /// Regular iPhones: one height per orientation through rotations, re-shows and a globe round trip. A real
    /// iPhone 17 Pro in a chat app squeezed the suggestion bar to 26pt after a globe switch because the bar gave back
    /// 17pt of platter the host never drew; no iPhone presentation changes the layout any more.
    func testRegularIPhoneKeepsOneHeightThroughEverything() {
        var session = Session()
        let (portrait, _) = session.appear(width: 402, arrival: 216, screen: iPhonePortrait)
        let (landscape, _) = session.appear(width: 724, arrival: portrait, screen: iPhoneLandscape)
        XCTAssertEqual(landscape, session.height(width: 724, .fresh), accuracy: 0.01)
        XCTAssertEqual(session.appear(width: 402, arrival: landscape, screen: iPhonePortrait).0, portrait, accuracy: 0.01)
        for _ in 1...3 {
            XCTAssertEqual(session.appear(width: 402, arrival: portrait, screen: iPhonePortrait).0, portrait, accuracy: 0.01)
        }
        // Back from Apple's keyboard in the same text session, at the host's default frame, at our own height, or
        // at another keyboard's height: the same height and presentation every time.
        for arrival in [portrait, 216, 336, portrait - 17] {
            let (back, p) = session.appear(width: 402, arrival: arrival, screen: iPhonePortrait, globeBack: true)
            XCTAssertEqual(p, .fresh, "arrival \(arrival)")
            XCTAssertEqual(back, portrait, accuracy: 0.01, "arrival \(arrival)")
        }
        XCTAssertEqual(session.appear(width: 724, arrival: portrait, screen: iPhoneLandscape, globeBack: true).1, .fresh)
    }

    /// The suggestion bar of every regular iPhone width is the same height under every presentation, and tall enough
    /// for its words and chips: the squeeze in the owner's screenshot was a 26pt bar.
    func testRegularIPhoneSuggestionBarIsNeverSqueezed() {
        for width in [CGFloat(375), 390, 393, 402, 414, 420, 430, 440] {
            let fresh = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: false, splitEnabled: false)
            XCTAssertGreaterThanOrEqual(fresh.suggestionBarHeight, 40, "width \(width)")
            for presentation in [Presentation.fresh, .cachedHeight, .resized] {
                for numberRow in [false, true] {
                    let m = KeyboardLayoutMetrics.resolve(width: width, showNumberRow: numberRow, splitEnabled: false,
                                                          hostPresentation: presentation)
                    XCTAssertEqual(m.suggestionBarHeight, fresh.suggestionBarHeight, accuracy: 0.01, "\(width) \(presentation)")
                    XCTAssertEqual(m.platterTopPadding, 0, accuracy: 0.01)
                    XCTAssertEqual(m.topToFirstRow, fresh.topToFirstRow, accuracy: 0.01)
                    // Words sit at Apple's 25pt below the keyboard's top, with room for the chip capsule.
                    XCTAssertEqual(m.suggestionCenterY, 25, accuracy: 0.01)
                    XCTAssertGreaterThanOrEqual(m.barChip(height: 30).height, 30)
                }
            }
        }
    }

    /// Ten dismiss + re-shows on every display and orientation: the same height every time.
    func testDismissAndReshowKeepsTheHeight() {
        for (width, screen, defaultFrame) in [(CGFloat(402), iPhonePortrait, CGFloat(216)), (724, iPhoneLandscape, 216),
                                              (452, closedPortrait, 224), (528, closedLandscape, 224),
                                              (801, unfolded, 207), (655, CGSize(width: 802, height: 951), 239)] {
            for offset in [CGFloat(0), 10, -4] {
                var session = Session(keyHeightOffset: offset)
                var (height, _) = session.appear(width: width, arrival: defaultFrame, screen: screen)
                let first = height
                for round in 1...10 {
                    (height, _) = session.appear(width: width, arrival: height, screen: screen)
                    XCTAssertEqual(height, first, accuracy: 0.01, "\(width) offset \(offset) round \(round)")
                }
            }
        }
    }

    /// The globe to another keyboard and back makes the Duo host draw the short strip for the rest of that host
    /// session (measured: 7pt less platter, after every later re-show too). The bar makes up for it, and keeps
    /// doing so on re-shows and rotations; a new host session (the default frame) starts full again.
    /// E2E on 76e5347 (unfolded Duo, portrait): switching split <-> full from ••• with the keyboard up, then dismiss
    /// + re-show. The host first lays the view out at the OTHER layout's height, which isn't one of ours for the new
    /// setting; that was taken for a fold, and every later re-show was 5pt taller. Split and full are equally tall there
    /// since 2026-12-24, so the number row stands in for the switch.
    func testALayoutSwitchDoesNotMakeTheNextReshowTaller() {
        let screen = CGSize(width: 669, height: 951)
        func height(numberRow: Bool, _ presentation: Presentation) -> CGFloat {
            KeyboardLayoutMetrics.resolve(width: 655, showNumberRow: numberRow, splitEnabled: true,
                                          hostPresentation: presentation).totalHeight
        }
        var tracker = KeyboardPresentationTracker()
        func appear(arrival: CGFloat, numberRow: Bool, globeBack: Bool = false) -> Presentation {
            let presentation = tracker.classifyAppearance(
                viewSize: CGSize(width: 655, height: arrival), screenSize: screen, showNumberRow: numberRow,
                splitEnabled: true, keyHeightOffset: 0, returningToSameDocument: globeBack)
            _ = tracker.noteShown(viewHeight: height(numberRow: numberRow, presentation), screenSize: screen, presentation: presentation)
            return presentation
        }
        XCTAssertGreaterThan(abs(height(numberRow: true, .fresh) - height(numberRow: false, .fresh)), 1, "or nothing is tested")
        XCTAssertEqual(appear(arrival: 239, numberRow: false), .fresh)
        // The number row turned on while shown: the view grows in place.
        _ = tracker.noteShown(viewHeight: height(numberRow: true, .fresh), screenSize: screen, presentation: .fresh)
        XCTAssertEqual(appear(arrival: height(numberRow: false, .fresh), numberRow: true), .fresh, "arrives at the height without it")
        XCTAssertEqual(appear(arrival: height(numberRow: true, .fresh), numberRow: true), .fresh)
        // And off again.
        XCTAssertEqual(appear(arrival: height(numberRow: true, .fresh), numberRow: false), .fresh, "arrives at the height with it")
        // Back from another keyboard at an unfamiliar height: the short strip.
        XCTAssertEqual(appear(arrival: height(numberRow: true, .fresh), numberRow: false, globeBack: true), .cachedHeight)
    }

    /// Unfolded portrait leaves 7pt of strip out after another keyboard, landscape 5 (E2E on 76e5347).
    func testUnfoldedShortStripPerOrientation() {
        XCTAssertEqual(KeyboardLayoutMetrics.platterShortfall(for: .wideSplit, presentation: .cachedHeight, width: 655), 7)
        XCTAssertEqual(KeyboardLayoutMetrics.platterShortfall(for: .wideMerged, presentation: .cachedHeight, width: 655), 7)
        XCTAssertEqual(KeyboardLayoutMetrics.platterShortfall(for: .wideSplit, presentation: .cachedHeight, width: 801), 5)
        XCTAssertEqual(KeyboardLayoutMetrics.platterShortfall(for: .wideSplit, presentation: .fresh, width: 655), 0)
    }

    func testTheShortStripIsKeptUntilANewHostSession() {
        var session = Session()
        let (fresh, _) = session.appear(width: 452, arrival: 224, screen: closedPortrait)
        let (back, p) = session.appear(width: 452, arrival: fresh, screen: closedPortrait, globeBack: true)
        XCTAssertEqual(p, .cachedHeight)
        XCTAssertEqual(back - fresh, 7, accuracy: 0.01, "the bar grows by the strip the host left out")
        for round in 1...5 {
            XCTAssertEqual(session.appear(width: 452, arrival: back, screen: closedPortrait).0, back, accuracy: 0.01,
                           "re-show \(round)")
        }
        // Rotated and back: still the host's short strip.
        let (landscape, lp) = session.appear(width: 528, arrival: back, screen: closedLandscape)
        XCTAssertEqual(lp, .cachedHeight)
        XCTAssertEqual(session.appear(width: 452, arrival: landscape, screen: closedPortrait).0, back, accuracy: 0.01)
        // Another app (a new host session) lays the keyboard out from its default frame: the full strip again.
        XCTAssertEqual(session.appear(width: 452, arrival: 224, screen: closedPortrait).0, fresh, accuracy: 0.01)
        // Another keyboard's height (globe from Apple's keyboard in another field): the short strip.
        XCTAssertEqual(session.appear(width: 452, arrival: 272, screen: closedPortrait).0, back, accuracy: 0.01)
    }

    /// Folding or unfolding (keyboard hidden or up) re-lays out the platter: the short strip on the new display,
    /// the same height there after every later fold.
    func testFoldAndUnfoldGiveOneHeightPerDisplay() {
        var session = Session()
        let (closedFresh, _) = session.appear(width: 452, arrival: 224, screen: closedPortrait)
        var closedHeights: [CGFloat] = [], openHeights: [CGFloat] = []
        var last = closedFresh
        for _ in 1...3 {
            let (open, op) = session.appear(width: 801, arrival: last, screen: unfolded)
            XCTAssertEqual(op, .resized)
            openHeights.append(open)
            openHeights.append(session.appear(width: 801, arrival: open, screen: unfolded).0) // dismiss + re-show
            let (closed, cp) = session.appear(width: 452, arrival: 224, screen: closedPortrait)
            XCTAssertEqual(cp, .resized, "folded: even at the host's default frame")
            closedHeights.append(closed)
            closedHeights.append(session.appear(width: 452, arrival: closed, screen: closedPortrait).0)
            last = closed
        }
        XCTAssertEqual(Set(openHeights).count, 1, "\(openHeights)")
        XCTAssertEqual(Set(closedHeights).count, 1, "\(closedHeights)")
        XCTAssertEqual(closedHeights[0] - closedFresh, 7, accuracy: 0.01)

        // Unfolded with the keyboard up (no new appearance): the next layout switches, and it carries over.
        var shown = Session()
        let (start, _) = shown.appear(width: 452, arrival: 224, screen: closedPortrait)
        XCTAssertEqual(shown.tracker.noteShown(viewHeight: start, screenSize: unfolded, presentation: .fresh), .resized)
        XCTAssertNil(shown.tracker.noteShown(viewHeight: start, screenSize: unfolded, presentation: .resized))
        XCTAssertEqual(shown.appear(width: 801, arrival: 207, screen: unfolded).1, .resized)
    }
}
