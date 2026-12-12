import UIKit
import XCTest

/// The unfolded iPhone Duo with two apps side by side (split view). Both apps share one keyboard extension process,
/// so every focus change between the panes is a new presentation in a process that has presented before, and the
/// lifecycle callbacks arrive out of order (measured on the iOS 27.3 simulator, see `DuoSplitViewTests`).
@MainActor
final class DuoSplitViewKeyboardTests: XCTestCase {
    private typealias Metrics = KeyboardLayoutMetrics
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        try await super.tearDown()
    }

    // MARK: - "Extended forehead": the platter strip compensation

    private func classify(width: CGFloat, height: CGFloat, firstInProcess: Bool = false) -> Metrics.HostPresentation {
        Metrics.classifyPresentation(viewSize: CGSize(width: width, height: height), showNumberRow: false,
                                     splitEnabled: true, keyHeightOffset: 0, firstInProcess: firstInProcess)
    }

    /// The first frames the keyboard saw in split view, on app launches in a reused extension process and on
    /// dismiss + re-show (simulator, unfolded and closed, with and without a fold earlier in the process): the host's
    /// default frame (801x207 / 452x224) or our nominal height. The host drew its full 12pt strip every time, so none may
    /// grow the bar: growing it made the keyboard 4.5-7pt taller than Apple's (platter top -> first row 54.5 instead
    /// of 50 unfolded, 55.8-59.2 instead of 52 closed).
    func testHostDefaultOrOwnHeightNeverGrowsTheBar() {
        let wide = Metrics.resolve(width: 801, showNumberRow: false, splitEnabled: true)
        let closed = Metrics.resolve(width: 452, showNumberRow: false, splitEnabled: true)
        for (index, (width, height)) in [(CGFloat(801), CGFloat(207)), (801, 207), (801, wide.totalHeight),
                                         (452, 224), (452, closed.totalHeight)].enumerated() {
            let presentation = classify(width: width, height: height, firstInProcess: index == 0)
            XCTAssertEqual(presentation, .fresh, "first frame \(width)x\(height)")
            let m = Metrics.resolve(width: width, showNumberRow: false, splitEnabled: true, hostPresentation: presentation)
            XCTAssertEqual(m.platterTopPadding, 12, accuracy: 0.01, "the host draws the full strip")
            XCTAssertEqual(m.topToFirstRow, width > 500 ? 50 : 52, accuracy: 0.01, "Apple's platter top -> first row")
        }
    }

    /// The view arrives at another height when the host re-lays out a platter it had sized for something else: the
    /// other display's keyboard (folded or unfolded while hidden) or another keyboard (globe from Apple's). Then the
    /// host draws the shorter strip and the 826f578 compensation applies.
    func testForeignFirstFrameGetsTheStripCompensation() {
        let closed = Metrics.resolve(width: 452, showNumberRow: false, splitEnabled: true).totalHeight
        let wide = Metrics.resolve(width: 801, showNumberRow: false, splitEnabled: true).totalHeight
        XCTAssertEqual(classify(width: 801, height: closed), .resized, "unfolded while hidden: the closed height")
        XCTAssertEqual(classify(width: 452, height: wide), .resized, "folded while hidden: the unfolded height")
        XCTAssertEqual(classify(width: 801, height: 253), .resized, "globe from another keyboard")
        XCTAssertEqual(Metrics.classifyPresentation(viewSize: CGSize(width: 801, height: 207), showNumberRow: false,
                                                    splitEnabled: true, keyHeightOffset: 0, firstInProcess: false,
                                                    returningToSameDocument: true), .cachedHeight,
                       "globe back to Aere in the same text session, at the host's default frame")
        XCTAssertEqual(Metrics.classifyPresentation(viewSize: CGSize(width: 801, height: wide), showNumberRow: false,
                                                    splitEnabled: true, keyHeightOffset: 0, firstInProcess: false,
                                                    returningToSameDocument: true), .cachedHeight,
                       "globe back to Aere in the same text session, at our own height (measured: 801x236)")
        XCTAssertEqual(Metrics.platterShortfall(for: .foldClosed, presentation: .cachedHeight), 7, accuracy: 0.01,
                       "closed: the same short strip after a globe switch and after a fold")
        XCTAssertEqual(Metrics.platterShortfall(for: .foldClosed, presentation: .resized), 7, accuracy: 0.01)
        // A host that is already drawing the short strip keeps doing so: our compensated height stays compensated.
        let wideCompensated = Metrics.resolve(width: 801, showNumberRow: false, splitEnabled: true,
                                              hostPresentation: .cachedHeight).totalHeight
        XCTAssertEqual(classify(width: 801, height: wideCompensated), .cachedHeight)
        XCTAssertEqual(classify(width: 452, height: 267), .cachedHeight, "closed, after a fold while shown")
        let compensated = Metrics.resolve(width: 801, showNumberRow: false, splitEnabled: true, hostPresentation: .resized)
        XCTAssertEqual(compensated.totalHeight - wide, 5, accuracy: 0.01, "the bar makes up the 5pt the host leaves out")
        XCTAssertEqual(compensated.topToFirstRow, 50, accuracy: 0.01)
        // Unfolded while hidden: the keyboard comes back at the host's default frame on the other display.
        XCTAssertEqual(Metrics.classifyPresentation(viewSize: CGSize(width: 801, height: 207), showNumberRow: false,
                                                    splitEnabled: true, keyHeightOffset: 0, firstInProcess: false,
                                                    displayChanged: true), .resized)
        // The first presentation in a process always gets the full strip.
        XCTAssertEqual(classify(width: 801, height: closed, firstInProcess: true), .fresh)
    }

    /// Regular iPhones are never compensated: no host presentation changes the bar, the keys or the keyboard height.
    func testRegularIPhoneIsNeverCompensated() {
        let fresh = Metrics.resolve(width: 402, showNumberRow: false, splitEnabled: true)
        let phone = Metrics.resolve(width: 402, showNumberRow: false, splitEnabled: true, hostPresentation: .cachedHeight)
        XCTAssertEqual(phone, fresh)
    }

    // MARK: - Empty platter after dismiss + re-show

    private func presentKeyboard(width: CGFloat = 801) throws -> KeyboardViewController {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 300, width: width, height: 241)
        let controller = KeyboardViewController()
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        settle()
        return controller
    }

    private func settle(_ seconds: TimeInterval = 0.25) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func assertDrawable(_ controller: KeyboardViewController, _ context: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        controller.view.layoutIfNeeded()
        let health = controller.viewHealth()
        XCTAssertTrue(health.barInHierarchy && health.gridInHierarchy && health.tapLayerInHierarchy,
                      "\(context): bar, grid and tap layer must be in the input view (\(health.summary))", file: file, line: line)
        XCTAssertTrue(health.isHealthy, "\(context): \(health.summary)", file: file, line: line)
        XCTAssertGreaterThan(health.gridKeyCount, 0, "\(context): the grid has keys", file: file, line: line)
    }

    /// Split view delivered `viewDidDisappear` after the keyboard had already been shown again (one controller per
    /// app, one process): the late disappearance must not take the bar and grid out of a keyboard on screen.
    func testLateDidDisappearAfterReshowKeepsTheKeys() throws {
        let controller = try presentKeyboard()
        assertDrawable(controller, "first appearance")
        controller.viewWillDisappear(false)
        controller.viewWillAppear(false)
        controller.viewDidAppear(false)
        settle() // the appearance health check has run
        controller.viewDidDisappear(false) // late, for the dismissal that was already undone
        settle()
        assertDrawable(controller, "after a late viewDidDisappear")
    }

    /// The host showed the keyboard's view again without `viewWillAppear` after a full disappearance (the platter
    /// came up empty on the user's iPhone Duo). Entering a window must bring the keys back.
    func testShownAgainWithoutWillAppearRedraws() throws {
        let controller = try presentKeyboard()
        let window = try XCTUnwrap(controller.view.window)
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        controller.view.removeFromSuperview() // the host takes the view away...
        settle()
        XCTAssertFalse(controller.viewHealth().gridInHierarchy, "disappearing takes the content out")
        window.addSubview(controller.view) // ...and puts it back, with no appearance callbacks
        controller.view.frame = window.bounds
        settle()
        assertDrawable(controller, "shown again without viewWillAppear")
    }

    /// A second `viewWillDisappear` for a keyboard that already disappeared (seen in split view) changes nothing,
    /// and the next appearance still draws.
    func testRepeatedDisappearanceThenAppearanceDraws() throws {
        let controller = try presentKeyboard()
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        controller.viewWillDisappear(false)
        settle()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        settle()
        assertDrawable(controller, "re-shown after a repeated disappearance")
    }

    // MARK: - Placeholder frames

    /// Each appearance first lays the view out in a 466x678 placeholder (the closed Duo's screen), unfolded too.
    /// Metrics from it asked the host for the closed keyboard's height (260-267pt) while the unfolded one (236-241pt)
    /// was being presented. A placeholder never counts as a real width, and a new controller starts from the last
    /// real one.
    func testPlaceholderFrameNeverSetsTheClosedHeightOnTheUnfoldedDisplay() throws {
        XCTAssertTrue(KeyboardViewController.isPlaceholderFrame(CGSize(width: 466, height: 678)))
        XCTAssertFalse(KeyboardViewController.isPlaceholderFrame(CGSize(width: 801, height: 241)))
        XCTAssertFalse(KeyboardViewController.isPlaceholderFrame(CGSize(width: 452, height: 306)), "closed + emoji panel")

        let unfolded = try presentKeyboard(width: 801)
        XCTAssertTrue(unfolded.viewModelForTesting.layoutMetrics.isWide)
        unfolded.beginAppearanceTransition(false, animated: false)
        unfolded.endAppearanceTransition()
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        settle()

        // The next presentation's controller, before the host has given it a real frame.
        let next = KeyboardViewController()
        next.loadViewIfNeeded()
        XCTAssertTrue(next.viewModelForTesting.layoutMetrics.isWide, "seeded from the last real (unfolded) width")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let placeholder = UIWindow(windowScene: scene)
        placeholder.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        placeholder.rootViewController = next
        placeholder.isHidden = false
        self.window = placeholder
        settle()
        if placeholder.screen.bounds.width >= 700 {
            XCTAssertTrue(next.viewModelForTesting.layoutMetrics.isWide,
                          "unfolded: the placeholder must not switch the keyboard to the closed display's metrics")
        }
    }
}
