import XCTest

/// The haptic strength (Shared/HapticStrength.swift): one value in place of Off, Light, Medium and Strong.
@MainActor
final class HapticStrengthTests: XCTestCase {
    private let keys = ["keyboard.hapticStrength", "keyboard.hapticIntensity"]
    private var saved: [String: Any] = [:]

    override func setUp() async throws {
        try await super.setUp()
        for key in keys {
            saved[key] = AppGroupConfig.defaults.object(forKey: key)
            AppGroupConfig.defaults.removeObject(forKey: key)
        }
    }

    override func tearDown() async throws {
        for key in keys {
            if let value = saved[key] { AppGroupConfig.defaults.set(value, forKey: key) } else { AppGroupConfig.defaults.removeObject(forKey: key) }
        }
        saved = [:]
        try await super.tearDown()
    }

    /// What every haptic played at Light, Medium and Strong before the slider (intensity, sharpness), written out.
    private typealias Table = [HapticKind: [(Float, Float)]]
    private static let light: Table = [
        .key: [(0.3844, 0.2)], .modifier: [(0.4836, 0.2)], .tick: [(0.2604, 0.2)], .longPress: [(0.62, 0.2)],
        .dictationStart: [(0.589, 0.2)],
    ]
    private static let medium: Table = [
        .key: [(0.5544, 0.5)], .modifier: [(0.6336, 0.5)], .tick: [(0.42, 0.7)], .longPress: [(0.66, 0.5)],
        .dictationStart: [(0.627, 0.5)],
    ]
    private static let strong: Table = [
        .key: [(0.72, 0.85)], .modifier: [(0.8, 0.85)], .tick: [(0.544, 0.85)], .longPress: [(0.8, 0.85)],
        .dictationStart: [(0.76, 0.85)],
    ]
    private static let before: [HapticIntensity: Table] = [.light: light, .medium: medium, .strong: strong]

    func testTheOldSettingsPlayExactlyWhatTheyDid() {
        for (tier, kinds) in Self.before {
            for (kind, expected) in kinds {
                let taps = kind.taps(strength: tier.strength)
                XCTAssertEqual(taps, kind.taps(tier), "\(tier) \(kind)")
                XCTAssertEqual(taps.count, expected.count)
                for (tap, value) in zip(taps, expected) {
                    XCTAssertEqual(tap.intensity, value.0, accuracy: 1e-6, "\(tier) \(kind)")
                    XCTAssertEqual(tap.sharpness, value.1, accuracy: 1e-6, "\(tier) \(kind)")
                }
            }
            XCTAssertEqual(HapticKind.success.taps(strength: tier.strength),
                           [HapticTap(time: 0, intensity: 0.55, sharpness: 0.5), HapticTap(time: 0.1, intensity: 0.85, sharpness: 0.6)])
            XCTAssertEqual(HapticKind.error.taps(strength: tier.strength),
                           [HapticTap(time: 0, intensity: 0.8, sharpness: 0.8), HapticTap(time: 0.08, intensity: 0.8, sharpness: 0.8),
                            HapticTap(time: 0.16, intensity: 0.9, sharpness: 0.9)])
        }
    }

    func testEveryHapticGrowsWithTheStrengthAndStaysInRange() {
        for kind in HapticKind.allCases {
            XCTAssertTrue(kind.taps(strength: 0).isEmpty)
            var last = kind.taps(strength: 0.01)
            XCTAssertGreaterThanOrEqual(last[0].intensity, 0.1, "\(kind): a tap that is on can be felt")
            for percent in 2...100 {
                let taps = kind.taps(strength: Double(percent) / 100)
                XCTAssertEqual(taps.map(\.time), last.map(\.time))
                for (tap, before) in zip(taps, last) {
                    XCTAssertGreaterThanOrEqual(tap.intensity, before.intensity - 1e-6, "\(kind) \(percent)%")
                    XCTAssertGreaterThanOrEqual(tap.sharpness, before.sharpness - 1e-6, "\(kind) \(percent)%")
                    XCTAssertLessThan(tap.intensity - before.intensity, 0.05, "\(kind) \(percent)%: no jump")
                    XCTAssertTrue((0...1).contains(tap.intensity) && (0...1).contains(tap.sharpness))
                }
                last = taps
            }
        }
        XCTAssertEqual(HapticKind.key.taps(strength: 1), [HapticTap(time: 0, intensity: 1, sharpness: 1)])
        for percent in 1...100 {
            let s = Double(percent) / 100
            XCTAssertLessThan(HapticKind.tick.taps(strength: s)[0].intensity, HapticKind.key.taps(strength: s)[0].intensity)
            XCTAssertLessThanOrEqual(HapticKind.key.taps(strength: s)[0].intensity, HapticKind.modifier.taps(strength: s)[0].intensity)
        }
    }

    // MARK: Storage

    func testTheOldSettingIsKeptUntilTheSliderMovesAndReadingWritesNothing() {
        XCTAssertEqual(AppGroupConfig.hapticStrength, HapticStrength.medium, "nothing stored")
        for tier in HapticIntensity.allCases {
            AppGroupConfig.defaults.set(tier.rawValue, forKey: "keyboard.hapticIntensity")
            XCTAssertEqual(AppGroupConfig.hapticStrength, tier.strength)
            XCTAssertEqual(AppGroupConfig.hapticIntensity, tier)
        }
        XCTAssertNil(AppGroupConfig.defaults.object(forKey: "keyboard.hapticStrength"))
    }

    func testAnOlderVersionGetsTheNearestOldSettingAndItsChangeWins() {
        let expected: [(Double, String)] = [(0, "off"), (0.01, "light"), (0.3, "light"), (0.4, "medium"), (0.6, "medium"),
                                            (0.7, "strong"), (1, "strong")]
        for (strength, old) in expected {
            AppGroupConfig.hapticStrength = strength
            XCTAssertEqual(AppGroupConfig.defaults.string(forKey: "keyboard.hapticIntensity"), old)
            XCTAssertEqual(AppGroupConfig.hapticStrength, strength, "and the exact value stays")
        }
        AppGroupConfig.defaults.set("light", forKey: "keyboard.hapticIntensity") // set there after a downgrade
        XCTAssertEqual(AppGroupConfig.hapticStrength, HapticStrength.light)
    }

    func testOddValuesAreBroughtIntoRange() {
        XCTAssertEqual(HapticStrength.clamped(-1), 0)
        XCTAssertEqual(HapticStrength.clamped(7), 1)
        XCTAssertEqual(HapticStrength.clamped(.nan), HapticStrength.defaultValue)
        XCTAssertEqual(HapticStrength.clamped(0.4987), 0.5)
        XCTAssertEqual(HapticStrength.resolved(strength: .infinity, legacy: .strong), HapticStrength.strong)
    }

    func testTheSliderHoldsLightlyAtTheMarks() {
        XCTAssertEqual(HapticStrength.snapped(0.02), 0)
        XCTAssertEqual(HapticStrength.snapped(0.03), 0.03)
        XCTAssertEqual(HapticStrength.snapped(0.27), 0.25)
        XCTAssertEqual(HapticStrength.snapped(0.48), 0.5)
        XCTAssertEqual(HapticStrength.snapped(0.6), 0.6)
        XCTAssertEqual(HapticStrength.snapped(0.99), 1)
    }

    // MARK: Engine

    /// UIKit's generators have three styles: between them the nearest one's intensity follows the strength.
    func testTheFallbackScalesTheNearestStyle() {
        XCTAssertEqual(HapticKind.key.scale(strength: 0.5), 1)
        XCTAssertGreaterThan(HapticKind.key.scale(strength: 0.6), 1)
        XCTAssertLessThan(HapticKind.key.scale(strength: 0.4), 1)
        XCTAssertLessThan(HapticKind.key.scale(strength: 0.05), 0.5)
        XCTAssertGreaterThan(HapticKind.key.scale(strength: 0.05), 0)
    }

    /// UIKit's selection and notification generators can't be scaled: off the marks the impact one plays in their place.
    func testTheFallbackScalesTicksAndResultsToo() {
        final class Impact: ImpactHapticGenerator {
            var played: [CGFloat] = []
            func prepare() {}
            func impactOccurred(intensity: CGFloat) { played.append(intensity) }
        }
        final class Selection: SelectionHapticGenerator {
            var played = 0
            func prepare() {}
            func selectionChanged() { played += 1 }
        }
        final class Notification: NotificationHapticGenerator {
            var played = 0
            func prepare() {}
            func notificationOccurred(_ type: UINotificationFeedbackGenerator.FeedbackType) { played += 1 }
        }
        func play(_ strength: Double, _ body: (KeyboardFeedbackEngine) -> Void) -> (impacts: [CGFloat], selections: Int, notifications: Int) {
            let impact = Impact(), selection = Selection(), notification = Notification()
            AppGroupConfig.hapticStrength = strength
            let engine = KeyboardFeedbackEngine(factory: HapticGeneratorFactory(impact: { _ in impact }, selection: { selection },
                                                                                notification: { notification }))
            engine.soundEnabled = false
            body(engine)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3)) // a result's later pulses
            return (impact.played, selection.played, notification.played)
        }
        let atMark = play(0.5) { $0.playSelectionTick(); $0.playDictationSuccess() }
        XCTAssertEqual(atMark.selections, 1)
        XCTAssertEqual(atMark.notifications, 1)
        XCTAssertEqual(atMark.impacts, [])

        let ticks = [0.4, 0.45, 0.55, 0.6].map { play($0) { $0.playSelectionTick() } }
        XCTAssertEqual(ticks.map(\.selections), [0, 0, 0, 0])
        XCTAssertEqual(ticks.flatMap(\.impacts).count, 4)
        XCTAssertEqual(ticks.flatMap(\.impacts), ticks.flatMap(\.impacts).sorted(), "firmer with the strength")

        XCTAssertEqual(play(0.6) { $0.playDictationError() }.notifications, 1, "the same from Light to Strong")
        let faint = play(0.1) { $0.playDictationSuccess() }, firm = play(1) { $0.playDictationSuccess() }
        XCTAssertEqual([faint.notifications, firm.notifications], [0, 0])
        XCTAssertEqual([faint.impacts.count, firm.impacts.count], [2, 2])
        XCTAssertLessThan(faint.impacts[0], firm.impacts[0])
        XCTAssertEqual(play(1) { $0.playDictationError() }.impacts, [1, 1, 1])
    }

    private final class Driver: HapticEngineDriver {
        final class Player: HapticPatternPlaying { func play() throws {} }
        var stoppedHandler: ((Int) -> Void)?
        var resetHandler: (() -> Void)?
        var made: [[HapticTap]] = []
        func start(_ completion: @escaping (Error?) -> Void) { completion(nil) }
        func stop(_ completion: @escaping () -> Void) { completion() }
        func makePlayer(_ taps: [HapticTap]) throws -> HapticPatternPlaying { made.append(taps); return Player() }
    }

    /// New players only for a new strength, and made when the keyboard appears, not by the first key.
    func testPlayersAreMadeOncePerStrengthAndOffTheTouchPath() {
        let driver = Driver()
        let output = CoreHapticsOutput(makeDriver: { driver }, perform: { $0() })
        AppGroupConfig.hapticStrength = 0.6
        let feedback = KeyboardFeedbackEngine(coreHaptics: output)
        feedback.soundEnabled = false
        let frequent = HapticKind.frequent.count * CoreHapticsOutput.ringSize
        XCTAssertEqual(driver.made.count, frequent)
        XCTAssertEqual(driver.made.first, HapticKind.key.taps(strength: 0.6))
        feedback.refreshSettings()
        feedback.playSelectionTick()
        XCTAssertEqual(driver.made.count, frequent, "the same strength: the same players")

        AppGroupConfig.hapticStrength = 0.62
        feedback.refreshSettings()
        XCTAssertEqual(driver.made.count, frequent * 2, "ready before the next key")
        XCTAssertEqual(driver.made[frequent], HapticKind.key.taps(strength: 0.62))
        feedback.playKeyTap()
        feedback.playSelectionTick()
        XCTAssertEqual(driver.made.count, frequent * 2)

        AppGroupConfig.hapticStrength = 0
        feedback.refreshSettings()
        let played = output.stats.played
        feedback.playSelectionTick()
        XCTAssertEqual(output.stats.played, played)
    }
}
