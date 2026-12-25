import SwiftUI
import UIKit
import XCTest

/// The keyboard must draw on every appearance ("the keyboard was just blank" after a dictation, a dismiss and a
/// re-show). Drives a real `KeyboardViewController` through appear → dictation → disappear → memory warning →
/// appear, and the extension's usual dismiss (the controller freed without `viewDidDisappear` while iOS keeps its
/// input view), checking the bar and grid each time: in the input view, visible, sized, with keys.
@MainActor
final class KeyboardLifecycleTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        try await super.tearDown()
    }

    // MARK: - Helpers

    /// Puts a fresh keyboard controller in a window sized like the closed iPhone Duo's keyboard and lets it appear.
    private func presentKeyboard(width: CGFloat = 452) throws -> KeyboardViewController {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 300, width: width, height: 300)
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

    private func disappear(_ controller: KeyboardViewController) {
        controller.beginAppearanceTransition(false, animated: false)
        controller.endAppearanceTransition()
        settle()
    }

    private func appear(_ controller: KeyboardViewController) {
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        settle()
    }

    private func assertDrawable(_ controller: KeyboardViewController, _ context: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        controller.view.layoutIfNeeded()
        let health = controller.viewHealth()
        XCTAssertTrue(health.isHealthy, "\(context): keyboard must be drawable, got \(health.summary)", file: file, line: line)
        XCTAssertTrue(health.barInHierarchy && health.gridInHierarchy && health.tapLayerInHierarchy,
                      "\(context): bar, grid and tap layer must be in the input view (\(health.summary))", file: file, line: line)
        XCTAssertTrue(health.barVisible && health.gridVisible && health.viewVisible,
                      "\(context): nothing hidden or faded out (\(health.summary))", file: file, line: line)
        XCTAssertGreaterThan(health.barSize.height, 1, "\(context): bar height", file: file, line: line)
        XCTAssertGreaterThan(health.gridSize.height, 1, "\(context): grid height", file: file, line: line)
        XCTAssertGreaterThan(health.gridSize.width, 1, "\(context): grid width", file: file, line: line)
        XCTAssertGreaterThan(health.gridKeyCount, 0, "\(context): the grid has keys", file: file, line: line)
        for subview in controller.view.subviews where subview is NativeKeyboardGridView || subview is SuggestionTapLayer {
            XCTAssertEqual(subview.alpha, 1, "\(context): \(type(of: subview)) alpha", file: file, line: line)
            XCTAssertFalse(subview.isHidden, "\(context): \(type(of: subview)) hidden", file: file, line: line)
        }
    }

    private func contentViews(in view: UIView) -> [UIView] {
        view.subviews.filter {
            $0 is NativeKeyboardGridView || $0 is SuggestionTapLayer || $0 is EmojiKeyboardView
                || String(describing: type(of: $0)).contains("HostingView")
        }
    }

    // MARK: - Appearance lifecycle

    func testKeyboardIsDrawableOnFirstAppearance() throws {
        let controller = try presentKeyboard()
        assertDrawable(controller, "first appearance")
        XCTAssertEqual(controller.viewModelForTesting.state, .idle)
    }

    func testKeyboardRedrawsAfterDictationDisappearMemoryWarningAndReappear() throws {
        let controller = try presentKeyboard()
        assertDrawable(controller, "before dictation")
        let viewModel = controller.viewModelForTesting

        // A (synthetic) dictation, ✓ → Transcribing… → Cleaning up…, and the keyboard closed meanwhile.
        viewModel.startSyntheticDictation(style: .scribble, phases: true)
        settle(0.4)
        XCTAssertEqual(viewModel.state, .recording)
        XCTAssertTrue(viewModel.finishSyntheticDictation())
        settle(0.1)
        XCTAssertEqual(viewModel.state, .transcribing)

        disappear(controller)
        XCTAssertTrue(contentViews(in: controller.view).isEmpty,
                      "Disappearing must take the bar / grid / tap layer out of the input view")
        controller.didReceiveMemoryWarning()
        settle()

        appear(controller)
        assertDrawable(controller, "re-shown after dictation + memory warning")
        XCTAssertEqual(viewModel.state, .idle, "The keyboard must come back idle, not stuck in a dictation phase")

        // And again (globe away and back, background / foreground).
        for round in 1...3 {
            disappear(controller)
            controller.didReceiveMemoryWarning()
            appear(controller)
            assertDrawable(controller, "re-shown, round \(round)")
        }
        XCTAssertEqual(contentViews(in: controller.view).filter { $0 is NativeKeyboardGridView }.count, 1,
                       "Rebuilding must not stack grids")
        XCTAssertEqual(contentViews(in: controller.view).filter { $0 is SuggestionTapLayer }.count, 1,
                       "Rebuilding must not stack tap layers")
        XCTAssertEqual(controller.children.count, 1, "Exactly one hosting controller after rebuilds")
    }

    func testDisappearingFromTheEmojiPanelComesBackOnLetters() throws {
        let controller = try presentKeyboard()
        let grid = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NativeKeyboardGridView }.first)
        grid.onEmojiKeyTap?()
        settle()
        guard controller.viewHealth().emojiPanelShown else {
            throw XCTSkip("Emoji catalog unavailable in this environment")
        }
        XCTAssertTrue(grid.isHidden, "The emoji panel covers the grid")

        disappear(controller)
        appear(controller)
        assertDrawable(controller, "re-shown after leaving from the emoji panel")
        XCTAssertFalse(controller.viewHealth().emojiPanelShown)
    }

    /// Emoji search has its own field: a swipe there used to type into the message.
    func testThereIsNoSwipingInEmojiSearch() throws {
        let controller = try presentKeyboard()
        let grid = controller.gridViewForTesting
        var typed = ""
        controller.viewModelForTesting.insertTextHandler = { typed += $0 }
        XCTAssertTrue(grid.swipeTypingEnabled)
        grid.onEmojiKeyTap?()
        guard let emoji = controller.view.subviews.compactMap({ $0 as? EmojiKeyboardView }).first else {
            throw XCTSkip("Emoji catalog unavailable in this environment")
        }
        func swipe() {
            let path = syntheticPath("people", centers: grid.letterKeyCenters)
            grid.onTimedSwipeCompleted?(path, path.indices.map { Double($0) * 0.012 }, grid.letterKeyPositions, grid.letterKeyWidth)
            settle()
        }
        emoji.onSearchTap?()
        XCTAssertFalse(grid.swipeTypingEnabled)
        swipe()
        XCTAssertEqual(typed, "", "nor one already under way")

        emoji.onABC?()
        XCTAssertTrue(grid.swipeTypingEnabled)
        swipe()
        XCTAssertEqual(typed.lowercased(), "people")
    }

    /// The swiped word uses up the sentence's capital, also for a letter whose key goes down (or went down) before the word is in.
    func testALetterRightAfterASwipeAtASentenceStartIsLowercase() throws {
        for startsBeforeTheSwipeEnds in [false, true] {
            let controller = try presentKeyboard()
            let grid = controller.gridViewForTesting, vm = controller.viewModelForTesting
            let doc = MockDocument()
            vm.insertTextHandler = { doc.insert($0) }
            vm.deleteBackwardHandler = { doc.deleteBackward() }
            vm.documentContextBeforeInputProvider = { doc.before }
            vm.documentContextAfterInputProvider = { doc.after }
            vm.hasTextProvider = { !doc.fullText.isEmpty }
            vm.refreshState(hasFullAccess: false, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .sentences))
            XCTAssertTrue(grid.shiftState.isUppercased)

            let key = HapticTestTouch(try XCTUnwrap(grid.letterKeyCenters["a"]), at: 10)
            if startsBeforeTheSwipeEnds { grid.touchesBegan([key], with: nil) }
            let path = syntheticPath("people", centers: grid.letterKeyCenters)
            grid.onTimedSwipeCompleted?(path, path.indices.map { Double($0) * 0.012 }, grid.letterKeyPositions, grid.letterKeyWidth)
            if !startsBeforeTheSwipeEnds {
                grid.touchesBegan([key], with: nil)
                XCTAssertFalse(grid.shiftState.isUppercased, "the key already shows the small letter")
            }
            key.fakePhase = .ended
            key.time = 10.06
            grid.touchesEnded([key], with: nil)
            XCTAssertEqual(doc.before, "People a", "finger down before the swipe ended: \(startsBeforeTheSwipeEnds)")
        }
    }

    func testStaleHiddenOrFadedContentIsRestoredOnAppear() throws {
        let controller = try presentKeyboard()
        // Simulate an interrupted cross-fade / outro that left the content invisible while the keyboard was away.
        for subview in contentViews(in: controller.view) {
            subview.alpha = 0
            subview.isHidden = true
        }
        controller.view.alpha = 0
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        settle()
        assertDrawable(controller, "appearance after content was left hidden")
        XCTAssertEqual(controller.view.alpha, 1)
    }

    // MARK: - Leak: the controller is freed (no viewDidDisappear) while iOS keeps its input view

    func testFreedControllerLeavesNoKeyboardInItsInputView() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        weak var weakController: KeyboardViewController?
        weak var weakViewModel: KeyboardViewModel?
        weak var weakGrid: UIView?
        weak var weakBar: UIView?
        var retainedInputView: UIView?
        autoreleasepool {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 300, width: 452, height: 300)
            var controller: KeyboardViewController? = KeyboardViewController()
            window.rootViewController = controller
            window.isHidden = false
            settle()
            weakController = controller
            weakViewModel = controller?.viewModelForTesting
            weakGrid = controller?.view.subviews.first { $0 is NativeKeyboardGridView }
            weakBar = controller?.view.subviews.first { String(describing: type(of: $0)).contains("HostingView") }
            XCTAssertNotNil(weakGrid)
            XCTAssertNotNil(weakBar)
            // As in the extension: viewWillDisappear only, then the controller goes while its input view stays.
            controller?.beginAppearanceTransition(false, animated: false)
            retainedInputView = controller?.view
            window.rootViewController = nil
            window.isHidden = true
            controller = nil
            settle()
        }
        settle(0.5)
        XCTAssertNil(weakController, "The controller itself is freed")
        let inputView = try XCTUnwrap(retainedInputView)
        XCTAssertTrue(contentViews(in: inputView).isEmpty,
                      "A freed keyboard's input view must not keep its bar / grid / tap layer: \(inputView.subviews.map { type(of: $0) })")
        XCTAssertNil(weakGrid, "The key grid must be freed with its controller")
        XCTAssertNil(weakBar, "The SwiftUI bar must be freed with its controller")
        XCTAssertNil(weakViewModel, "The view model (prediction engine, capture engine) must be freed with its controller")
    }

    // MARK: - Health snapshot

    func testViewHealthFlagsEveryWayTheKeyboardCanBeBlank() {
        let ok = KeyboardViewHealth(viewVisible: true, hasWindow: true, barInHierarchy: true, gridInHierarchy: true,
                                    tapLayerInHierarchy: true, barVisible: true, gridVisible: true, emojiPanelShown: false,
                                    viewSize: CGSize(width: 402, height: 260), barSize: CGSize(width: 402, height: 44),
                                    gridSize: CGSize(width: 402, height: 216), gridKeyCount: 31, dictationState: "idle")
        XCTAssertTrue(ok.isHealthy, ok.summary)

        var broken = ok; broken.gridInHierarchy = false
        XCTAssertFalse(broken.isHealthy); XCTAssertTrue(broken.summary.contains("grid=MISSING"), broken.summary)
        broken = ok; broken.barInHierarchy = false
        XCTAssertFalse(broken.isHealthy); XCTAssertTrue(broken.summary.contains("bar=MISSING"), broken.summary)
        broken = ok; broken.gridVisible = false
        XCTAssertFalse(broken.isHealthy)
        broken = ok; broken.barVisible = false
        XCTAssertFalse(broken.isHealthy)
        broken = ok; broken.viewVisible = false
        XCTAssertFalse(broken.isHealthy); XCTAssertTrue(broken.summary.contains("HIDDEN"), broken.summary)
        broken = ok; broken.gridSize = CGSize(width: 402, height: 0)
        XCTAssertFalse(broken.isHealthy)
        broken = ok; broken.barSize = .zero
        XCTAssertFalse(broken.isHealthy)
        broken = ok; broken.gridKeyCount = 0
        XCTAssertFalse(broken.isHealthy)
        broken = ok; broken.tapLayerInHierarchy = false
        XCTAssertFalse(broken.isHealthy)

        // The emoji panel legitimately hides the bar and grid.
        var emoji = ok; emoji.emojiPanelShown = true; emoji.gridVisible = false; emoji.barVisible = false
        XCTAssertTrue(emoji.isHealthy)
        // Not laid out yet (no window): presence and visibility only.
        var unlaid = ok; unlaid.hasWindow = false; unlaid.gridSize = .zero; unlaid.barSize = .zero
        XCTAssertTrue(unlaid.isHealthy)
        XCTAssertEqual(KeyboardDictationState.error("secret text").logName, "error", "No message text in logs")
    }
}
