import UIKit
import XCTest

/// The unfolded iPhone Duo's split keyboard, chosen per orientation of the inner display: the stored preferences and
/// their migration from the old single setting, how the keyboard tells which way the display is turned, and the
/// layout it then picks (split in one orientation, full in the other, switching by itself on rotation).
@MainActor
final class SplitKeyboardOrientationTests: XCTestCase {
    private typealias Metrics = KeyboardLayoutMetrics
    private static let storageKeys = ["keyboard.splitKeyboardEnabled", "keyboard.splitKeyboardLandscape",
                                      "keyboard.splitKeyboardPortrait"]
    /// The App Group is shared with the keyboard on this simulator: every test puts the split settings back.
    private var savedValues: [String: Any] = [:]
    private var window: UIWindow?

    override func setUp() async throws {
        try await super.setUp()
        savedValues = [:]
        for key in Self.storageKeys {
            if let value = AppGroupConfig.defaults.object(forKey: key) { savedValues[key] = value }
        }
        AppGroupConfig.showNumberRow = false
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        for key in Self.storageKeys {
            AppGroupConfig.defaults.removeObject(forKey: key)
            if let value = savedValues[key] { AppGroupConfig.defaults.set(value, forKey: key) }
        }
        try await super.tearDown()
    }

    private func clearSplitStorage() {
        Self.storageKeys.forEach { AppGroupConfig.defaults.removeObject(forKey: $0) }
    }

    // MARK: - Stored preferences and migration

    func testResolvedPreferenceUsesStoredThenLegacyThenFull() {
        func resolved(_ stored: Bool?, _ legacy: Bool?, _ orientation: WideKeyboardOrientation) -> Bool {
            AppGroupConfig.resolvedSplitPreference(stored: stored, legacy: legacy, orientation: orientation)
        }
        for orientation in WideKeyboardOrientation.allCases {
            XCTAssertFalse(resolved(nil, nil, orientation), "new install: full, as Apple's keyboard opens")
            XCTAssertFalse(resolved(nil, false, orientation), "turned off before: stays off")
            XCTAssertTrue(resolved(nil, true, orientation), "turned on before: stays on")
            XCTAssertFalse(resolved(false, true, orientation), "its own value wins")
            XCTAssertTrue(resolved(true, false, orientation))
        }
    }

    func testNeverSetDefaultsToFullInBothOrientations() {
        clearSplitStorage()
        XCTAssertNil(AppGroupConfig.legacySplitKeyboardEnabled)
        XCTAssertFalse(AppGroupConfig.splitKeyboardLandscape)
        XCTAssertFalse(AppGroupConfig.splitKeyboardPortrait)
        XCTAssertEqual(AppGroupConfig.splitKeyboardPreferences, SplitKeyboardPreferences(landscape: false, portrait: false))
    }

    func testOldSingleSettingThatWasOnKeepsBothOrientationsSplit() {
        clearSplitStorage()
        AppGroupConfig.defaults.set(true, forKey: "keyboard.splitKeyboardEnabled")
        XCTAssertEqual(AppGroupConfig.splitKeyboardPreferences, SplitKeyboardPreferences(landscape: true, portrait: true))
    }

    func testOldSingleSettingSeedsBothOrientations() {
        clearSplitStorage()
        AppGroupConfig.defaults.set(false, forKey: "keyboard.splitKeyboardEnabled") // an earlier build's "Split Keyboard" off
        XCTAssertEqual(AppGroupConfig.legacySplitKeyboardEnabled, false)
        XCTAssertFalse(AppGroupConfig.splitKeyboardLandscape)
        XCTAssertFalse(AppGroupConfig.splitKeyboardPortrait)

        // Changing one orientation leaves the other on the old setting.
        AppGroupConfig.splitKeyboardLandscape = true
        XCTAssertTrue(AppGroupConfig.splitKeyboardLandscape)
        XCTAssertFalse(AppGroupConfig.splitKeyboardPortrait)
        XCTAssertEqual(AppGroupConfig.legacySplitKeyboardEnabled, false, "the old key is only read, never rewritten")

        AppGroupConfig.setSplitKeyboard(true, for: .portrait)
        XCTAssertEqual(AppGroupConfig.splitKeyboardPreferences, SplitKeyboardPreferences(landscape: true, portrait: true))
    }

    func testPreferencesPickTheOrientation() {
        var preferences = SplitKeyboardPreferences(landscape: true, portrait: false)
        XCTAssertTrue(preferences.isSplit(for: .landscape))
        XCTAssertFalse(preferences.isSplit(for: .portrait))
        preferences.setSplit(true, for: .portrait)
        preferences.setSplit(false, for: .landscape)
        XCTAssertEqual(preferences, SplitKeyboardPreferences(landscape: false, portrait: true))
    }

    // MARK: - Which way the unfolded display is turned

    /// iOS 27.3 iPhone Duo simulator, unfolded: the keyboard view is 801pt wide on the 951x669 landscape screen and
    /// 655pt on the 669x951 portrait one; each appearance starts in a 466x678 placeholder whose window can still report
    /// the 466x678 cover display.
    func testOrientationFromKeyboardWidthAndScreen() {
        typealias O = WideKeyboardOrientation
        let landscape = CGSize(width: 951, height: 669), portrait = CGSize(width: 669, height: 951)
        XCTAssertEqual(O.classify(keyboardWidth: 801, screenSize: landscape), .landscape)
        XCTAssertEqual(O.classify(keyboardWidth: 655, screenSize: portrait), .portrait)
        XCTAssertEqual(O.classify(keyboardWidth: 669, screenSize: portrait), .portrait, "a keyboard as wide as the display")
        // Mid-rotation the screen bounds may not have turned yet: the short side decides, not the aspect.
        XCTAssertEqual(O.classify(keyboardWidth: 801, screenSize: portrait), .landscape)
        XCTAssertEqual(O.classify(keyboardWidth: 655, screenSize: landscape), .portrait)
        // A placeholder frame: the screen's aspect.
        XCTAssertEqual(O.classify(keyboardWidth: nil, screenSize: landscape), .landscape)
        XCTAssertEqual(O.classify(keyboardWidth: nil, screenSize: portrait), .portrait)
        // The cover display (or no window): the width alone.
        let cover = CGSize(width: 466, height: 678)
        XCTAssertEqual(O.classify(keyboardWidth: 655, screenSize: cover), .portrait)
        XCTAssertEqual(O.classify(keyboardWidth: 801, screenSize: cover), .landscape)
        XCTAssertEqual(O.classify(keyboardWidth: 801, screenSize: nil), .landscape)
        XCTAssertEqual(O.classify(keyboardWidth: 655, screenSize: nil), .portrait)
        XCTAssertEqual(O.classify(keyboardWidth: nil, screenSize: nil), .landscape, "nothing to go on: the inner display's default")
    }

    // MARK: - Layout per orientation

    func testWidthClassFollowsTheOrientationsPreference() {
        let landscapeSplit = SplitKeyboardPreferences(landscape: true, portrait: false)
        XCTAssertEqual(Metrics.widthClass(for: 801, preferences: landscapeSplit, orientation: .landscape), .wideSplit)
        XCTAssertEqual(Metrics.widthClass(for: 655, preferences: landscapeSplit, orientation: .portrait), .wideMerged)
        let portraitSplit = SplitKeyboardPreferences(landscape: false, portrait: true)
        XCTAssertEqual(Metrics.widthClass(for: 801, preferences: portraitSplit, orientation: .landscape), .wideMerged)
        XCTAssertEqual(Metrics.widthClass(for: 655, preferences: portraitSplit, orientation: .portrait), .wideSplit)
        // Every keyboard narrower than the unfolded Duo's ignores both settings.
        for preferences in [landscapeSplit, portraitSplit, .init(landscape: false, portrait: false)] {
            for orientation in WideKeyboardOrientation.allCases {
                XCTAssertEqual(Metrics.widthClass(for: 402, preferences: preferences, orientation: orientation), .compactPhone)
                XCTAssertEqual(Metrics.widthClass(for: 440, preferences: preferences, orientation: orientation), .largePhone)
                XCTAssertEqual(Metrics.widthClass(for: 452, preferences: preferences, orientation: orientation), .foldClosed)
            }
        }
    }

    /// Rotating the unfolded display switches split <-> full with nothing tapped, at the same keyboard height, and the
    /// ••• menu's Split / Full only changes the orientation it is in.
    func testViewModelSwitchesOnRotationAndMenuSetsTheCurrentOrientation() {
        AppGroupConfig.splitKeyboardLandscape = true
        AppGroupConfig.splitKeyboardPortrait = false
        let vm = KeyboardViewModel()
        var gridSyncs = 0
        vm.onGridStateChanged = { gridSyncs += 1 }
        var heights: [CGFloat] = []
        vm.onHeightChange = { heights.append($0) }

        vm.updateLayoutWidth(801, orientation: .landscape)
        XCTAssertTrue(vm.splitKeyboardEnabled)
        XCTAssertEqual(vm.layoutMetrics.widthClass, .wideSplit)
        let landscapeHeight = vm.layoutMetrics.totalHeight

        gridSyncs = 0
        heights = []
        vm.updateLayoutWidth(655, orientation: .portrait) // rotated to portrait
        XCTAssertFalse(vm.splitKeyboardEnabled)
        XCTAssertEqual(vm.layoutMetrics.widthClass, .wideMerged)
        XCTAssertEqual(vm.wideOrientation, .portrait)
        XCTAssertGreaterThan(gridSyncs, 0, "the key grid is told to rebuild with the new split setting")
        // Apple's full-size portrait keyboard is taller than the split one (45.67pt keys on a 59.78 row pitch).
        XCTAssertEqual(vm.layoutMetrics.totalHeight - landscapeHeight, 32, accuracy: 0.01, "full portrait is Apple's height")
        XCTAssertEqual(heights.count, 1, "the new height is asked for once")

        vm.updateLayoutWidth(801, orientation: .landscape) // and back
        XCTAssertEqual(vm.layoutMetrics.widthClass, .wideSplit)

        // ••• menu in landscape: Full. Portrait keeps its own (full).
        vm.setSplitKeyboard(false)
        XCTAssertEqual(vm.layoutMetrics.widthClass, .wideMerged)
        XCTAssertFalse(AppGroupConfig.splitKeyboardLandscape)
        XCTAssertFalse(AppGroupConfig.splitKeyboardPortrait)

        // ••• menu in portrait: Split. Landscape stays full.
        vm.updateLayoutWidth(655, orientation: .portrait)
        vm.setSplitKeyboard(true)
        XCTAssertEqual(vm.layoutMetrics.widthClass, .wideSplit)
        XCTAssertTrue(AppGroupConfig.splitKeyboardPortrait)
        XCTAssertFalse(AppGroupConfig.splitKeyboardLandscape)
        vm.updateLayoutWidth(801, orientation: .landscape)
        XCTAssertEqual(vm.layoutMetrics.widthClass, .wideMerged, "landscape kept its own choice")
    }

    /// Without a measured orientation the view model goes by the width (a new controller before it has a window).
    func testViewModelWithoutOrientationUsesTheWidth() {
        AppGroupConfig.splitKeyboardLandscape = false
        AppGroupConfig.splitKeyboardPortrait = true
        let vm = KeyboardViewModel()
        vm.updateLayoutWidth(801)
        XCTAssertEqual(vm.wideOrientation, .landscape)
        XCTAssertEqual(vm.layoutMetrics.widthClass, .wideMerged)
        vm.updateLayoutWidth(655)
        XCTAssertEqual(vm.wideOrientation, .portrait)
        XCTAssertEqual(vm.layoutMetrics.widthClass, .wideSplit)
        vm.updateLayoutWidth(402)
        XCTAssertEqual(vm.layoutMetrics.widthClass, .compactPhone, "a regular iPhone is unaffected")
    }

    /// The live controller: its key grid follows the view's width through a rotation (801 -> 655 -> 801), split in
    /// landscape and one full keyboard in portrait, with no tap in between.
    func testControllerGridFollowsRotation() throws {
        AppGroupConfig.splitKeyboardLandscape = true
        AppGroupConfig.splitKeyboardPortrait = false
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 300, width: 801, height: 241)
        let controller = KeyboardViewController()
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        settle()

        func assertLayout(split: Bool, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
            controller.view.layoutIfNeeded()
            let grid = controller.gridViewForTesting
            grid.layoutIfNeeded()
            XCTAssertEqual(controller.viewModelForTesting.layoutMetrics.isSplit, split, "\(context): view model", file: file, line: line)
            XCTAssertEqual(grid.metrics.isSplit, split, "\(context): key grid", file: file, line: line)
            let rightSpace = grid.renderedKeyFrames.filter { $0.kind == .space(isRightHalf: true) }.count
            XCTAssertEqual(rightSpace, split ? 1 : 0, "\(context): split keyboards have a right-half space bar", file: file, line: line)
            let gKeys = grid.renderedKeyFrames.filter { if case .character("g", _) = $0.kind { return true }; return false }.count
            XCTAssertEqual(gKeys, split ? 2 : 1, "\(context): G is on both halves only when split", file: file, line: line)
        }

        assertLayout(split: true, "landscape")
        window.frame = CGRect(x: 0, y: 300, width: 655, height: 241) // rotated to portrait
        settle()
        assertLayout(split: false, "portrait")
        window.frame = CGRect(x: 0, y: 300, width: 801, height: 241) // and back
        settle()
        assertLayout(split: true, "back in landscape")
    }

    private func settle(_ seconds: TimeInterval = 0.25) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}
