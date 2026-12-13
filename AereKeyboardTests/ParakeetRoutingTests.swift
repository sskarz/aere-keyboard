import AVFAudio
import FluidAudio
import XCTest

/// Parakeet in the keyboard (Settings › Dictation › Speech Model): the default and the stored choice, the plan, the
/// memory budget, the load gate, the final-text routing and its fallbacks to Apple, the audio kept for Parakeet, and
/// the pinned model files.
@MainActor
final class ParakeetRoutingTests: XCTestCase {
    private let mb = KeyboardParakeetBudget.megabyte
    private var suite: UserDefaults!
    private var suiteName = ""
    /// The simulator's real App Group choice, put back after each test (tests that use the shared keyboard object
    /// write it, and the app on the same simulator reads it).
    private var savedChoice: KeyboardSpeechEngine?

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "ParakeetRoutingTests.\(UUID().uuidString)"
        suite = UserDefaults(suiteName: suiteName)
        savedChoice = KeyboardParakeetSettings().choice
    }

    override func tearDown() async throws {
        suite.removePersistentDomain(forName: suiteName)
        KeyboardParakeetSettings().choice = savedChoice
        try await super.tearDown()
    }

    // MARK: Settings

    func testNeverChosenIsStoredApartFromChoseApple() {
        let settings = KeyboardParakeetSettings(defaults: suite)
        XCTAssertNil(settings.choice, "nothing stored: never chosen")
        XCTAssertNil(suite.object(forKey: KeyboardParakeetSettings.engineKey))
        XCTAssertEqual(settings.engine, .parakeet, "never chosen wants the default, Parakeet")

        settings.choice = .apple
        XCTAssertEqual(suite.string(forKey: KeyboardParakeetSettings.engineKey), "apple", "chose Apple is stored")
        XCTAssertEqual(KeyboardParakeetSettings(defaults: suite).choice, .apple)
        XCTAssertEqual(settings.engine, .apple)

        settings.choice = .parakeet
        XCTAssertEqual(KeyboardParakeetSettings(defaults: suite).choice, .parakeet)

        settings.choice = nil
        XCTAssertNil(suite.object(forKey: KeyboardParakeetSettings.engineKey), "back to never chosen removes the key")

        suite.set("whisper", forKey: KeyboardParakeetSettings.engineKey)
        XCTAssertNil(settings.choice, "an unknown value counts as never chosen")
    }

    func testThePickerShowsParakeetForNeverChosenOnlyWhereTheIPhoneQualifies() {
        let ios27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        let ios26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0)
        XCTAssertEqual(KeyboardParakeetSettings.defaultEngine(physicalMemory: 8 << 30, os: ios27), .parakeet)
        XCTAssertEqual(KeyboardParakeetSettings.defaultEngine(physicalMemory: 3_900_000_000, os: ios27), .apple)
        XCTAssertEqual(KeyboardParakeetSettings.defaultEngine(physicalMemory: 8 << 30, os: ios26), .apple)
        XCTAssertTrue(KeyboardParakeetSettings.supportsOS(ios27))
        XCTAssertFalse(KeyboardParakeetSettings.supportsOS(ios26))
    }

    /// The bug: a stored Parakeet pick made the picker say Parakeet on an iPhone where Apple writes the text.
    func testPickerNeverShowsParakeetWhereTheIPhoneCannotRunIt() {
        let ios27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        let ios26 = OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0)
        let sixGB: UInt64 = 5_900_000_000, fourGB: UInt64 = 3_900_000_000
        for choice in [nil, .parakeet, .apple] as [KeyboardSpeechEngine?] {
            XCTAssertEqual(KeyboardParakeetSettings.pickerEngine(choice: choice, physicalMemory: sixGB, os: ios26, keyboardLimit: nil), .apple, "iOS 26, choice \(String(describing: choice))")
            XCTAssertEqual(KeyboardParakeetSettings.pickerEngine(choice: choice, physicalMemory: fourGB, os: ios27, keyboardLimit: nil), .apple, "4 GB, choice \(String(describing: choice))")
        }
        XCTAssertEqual(KeyboardParakeetSettings.pickerOptions(physicalMemory: sixGB, os: ios26, keyboardLimit: nil), [.apple])
        XCTAssertEqual(KeyboardParakeetSettings.pickerOptions(physicalMemory: fourGB, os: ios27, keyboardLimit: nil), [.apple])
    }

    func testPickerStillFollowsTheChoiceWhereTheIPhoneQualifies() {
        let ios27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)
        let sixGB: UInt64 = 5_900_000_000
        XCTAssertEqual(KeyboardParakeetSettings.pickerEngine(choice: nil, physicalMemory: sixGB, os: ios27, keyboardLimit: nil), .parakeet)
        XCTAssertEqual(KeyboardParakeetSettings.pickerEngine(choice: .parakeet, physicalMemory: sixGB, os: ios27, keyboardLimit: nil), .parakeet)
        XCTAssertEqual(KeyboardParakeetSettings.pickerEngine(choice: .apple, physicalMemory: sixGB, os: ios27, keyboardLimit: nil), .apple, "a chosen Apple is kept")
        XCTAssertEqual(KeyboardParakeetSettings.pickerOptions(physicalMemory: sixGB, os: ios27, keyboardLimit: nil), [.apple, .parakeet])
    }

    /// The 12 Pro Max report: 6 GB, iOS 27.2.1, but iOS gives the keyboard 77 MB against the 131 MB Parakeet needs.
    /// The status row said "Using Apple" while the picker still said Parakeet.
    func testPickerShowsAppleWhereTheKeyboardsMemoryLimitIsTooSmall() {
        let ios27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)
        let sixGB: UInt64 = 5_900_000_000
        let limit = 77 * mb
        for choice in [nil, .parakeet, .apple] as [KeyboardSpeechEngine?] {
            XCTAssertEqual(KeyboardParakeetSettings.pickerEngine(choice: choice, physicalMemory: sixGB, os: ios27, keyboardLimit: limit), .apple)
        }
        XCTAssertEqual(KeyboardParakeetSettings.pickerOptions(physicalMemory: sixGB, os: ios27, keyboardLimit: limit), [.apple])
        // The gates themselves are untouched: this phone is still allowed, and a big enough limit (or none measured yet) shows Parakeet.
        XCTAssertTrue(KeyboardParakeetSettings.fits(physicalMemory: sixGB))
        XCTAssertEqual(KeyboardParakeetSettings.pickerEngine(choice: .parakeet, physicalMemory: sixGB, os: ios27, keyboardLimit: nil), .parakeet)
        XCTAssertEqual(KeyboardParakeetSettings.pickerEngine(choice: .parakeet, physicalMemory: sixGB, os: ios27,
                                                             keyboardLimit: KeyboardParakeetBudget.requiredLimit), .parakeet)
        XCTAssertEqual(KeyboardParakeetSettings.pickerEngine(choice: .parakeet, physicalMemory: sixGB, os: ios27,
                                                             keyboardLimit: KeyboardParakeetBudget.requiredLimit - 1), .apple)
    }

    /// Parakeet isn't selectable on these phones, so the status explains why even for someone who chose Apple, instead of
    /// "You chose Apple: pick Parakeet in Dictation".
    func testStatusExplainsWhyParakeetIsUnavailableEvenWhenAppleIsChosen() {
        let small = KeyboardParakeetPlan.resolve(choice: .apple, fitsDevice: true, supportedOS: true, english: true,
                                                 keyboardLimit: 77 * mb, downloaded: false)
        XCTAssertEqual(small, .keyboardTooSmall(limit: 77 * mb))
        XCTAssertEqual(KeyboardParakeetPlan.resolve(choice: .apple, fitsDevice: false, supportedOS: true, english: true,
                                                    keyboardLimit: nil, downloaded: false), .deviceTooSmall)
        XCTAssertEqual(KeyboardParakeetPlan.resolve(choice: .apple, fitsDevice: true, supportedOS: false, english: true,
                                                    keyboardLimit: nil, downloaded: false), .osTooOld)
        let status = ParakeetStatus.resolve(plan: small, download: .idle, consent: nil, keyboard: nil, detail: "")
        XCTAssertEqual(status.title, "Apple")
        XCTAssertTrue(status.detail.contains("77 MB") && status.detail.contains("131 MB"), status.detail)
        // Where Parakeet can run, a chosen Apple is still "Your choice".
        XCTAssertEqual(KeyboardParakeetPlan.resolve(choice: .apple, fitsDevice: true, supportedOS: true, english: true,
                                                    keyboardLimit: 177 * mb, downloaded: true), .off)
    }

    /// First run, before the keyboard has measured anything: a model measured on a real iPhone is already known, so
    /// the app (onboarding included) treats Parakeet as unavailable there; any other iPhone is assumed able.
    func testKnownIPhoneModelIsUnavailableBeforeTheKeyboardMeasuresItsLimit() {
        let ios27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)
        let settings = KeyboardParakeetSettings(defaults: suite)
        XCTAssertNil(settings.keyboardLimit, "the keyboard hasn't run")
        func plan(_ machine: String, limit: Int? = nil) -> KeyboardParakeetPlan {
            if let limit { settings.recordKeyboardLimit(limit) }
            return KeyboardParakeetPlan.current(settings: settings, locale: Locale(identifier: "en_US"), physicalMemory: 5_900_000_000,
                                                os: ios27, downloaded: false, languages: KeyboardLanguageSettings(), complete: [], machine: machine)
        }
        let pro = plan("iPhone13,4")
        XCTAssertEqual(pro, .keyboardTooSmall(limit: 77 * mb))
        XCTAssertTrue(pro.isUnavailableOnThisIPhone)
        XCTAssertFalse(pro.wantsDownload, "onboarding offers no download there")
        XCTAssertEqual(plan("iPhone18,1"), .awaitingDownload, "an iPhone nobody measured is assumed able")
        // The keyboard's own measurement beats the table, both ways.
        XCTAssertEqual(plan("iPhone13,4", limit: 177 * mb), .awaitingDownload)
        XCTAssertEqual(plan("iPhone18,1", limit: 77 * mb), .keyboardTooSmall(limit: 77 * mb))
    }

    func testEveryPlanThatCannotRunParakeetIsHiddenFromTheUser() {
        for plan: KeyboardParakeetPlan in [.deviceTooSmall, .osTooOld, .keyboardTooSmall(limit: 77 * mb)] {
            XCTAssertTrue(plan.isUnavailableOnThisIPhone, "\(plan)")
            XCTAssertFalse(plan.keyboardLoads); XCTAssertFalse(plan.wantsDownload)
        }
        for plan: KeyboardParakeetPlan in [.off, .notEnglish, .awaitingDownload, .unmeasured, .ready] {
            XCTAssertFalse(plan.isUnavailableOnThisIPhone, "\(plan)")
        }
    }

    /// The picker and the plan (what actually runs) must agree on every device, for every stored choice.
    func testPickerAgreesWithThePlanForEveryDeviceAndChoice() {
        let oses = [26, 27].map { OperatingSystemVersion(majorVersion: $0, minorVersion: 0, patchVersion: 0) }
        for memory in [3_900_000_000, 5_900_000_000, 8 << 30] as [UInt64] {
            for os in oses {
                for choice in [nil, .parakeet, .apple] as [KeyboardSpeechEngine?] {
                  for limit in [nil, 77 * mb, 177 * mb] as [Int?] {
                    let plan = KeyboardParakeetPlan.resolve(choice: choice, fitsDevice: KeyboardParakeetSettings.fits(physicalMemory: memory),
                                                            supportedOS: KeyboardParakeetSettings.supportsOS(os), english: true,
                                                            keyboardLimit: limit, downloaded: false)
                    let shown = KeyboardParakeetSettings.pickerEngine(choice: choice, physicalMemory: memory, os: os, keyboardLimit: limit)
                    if shown == .parakeet {
                        var blocked = plan.isUnavailableOnThisIPhone || plan == .off
                        if case .keyboardTooSmall = plan { blocked = true }
                        XCTAssertFalse(blocked, "\(memory) iOS \(os.majorVersion) \(String(describing: choice)) limit \(String(describing: limit))")
                    }
                    if plan.isUnavailableOnThisIPhone { XCTAssertEqual(shown, .apple) }
                    if case .keyboardTooSmall = plan { XCTAssertEqual(shown, .apple) }
                  }
                }
            }
        }
    }

    func testKeyboardSettingsKeepsTheChoiceExplicit() {
        let saved = KeyboardParakeetSettings().choice
        defer { KeyboardParakeetSettings().choice = saved }
        KeyboardParakeetSettings().choice = nil
        let settings = KeyboardSettings()
        XCTAssertNil(settings.speechEngineChoice)
        XCTAssertEqual(settings.speechEngine, KeyboardParakeetSettings.defaultEngine())
        settings.reload()
        XCTAssertNil(KeyboardParakeetSettings().choice, "reloading never turns the default into a stored choice")
        settings.speechEngineChoice = .apple
        XCTAssertEqual(KeyboardParakeetSettings().choice, .apple)
        XCTAssertEqual(settings.speechEngine, .apple)
    }

    func testKeyboardLimitIsRecordedOnlyWhenItMovesByAMegabyte() {
        let settings = KeyboardParakeetSettings(defaults: suite)
        XCTAssertNil(settings.keyboardLimit)
        settings.recordKeyboardLimit(0)
        XCTAssertNil(settings.keyboardLimit, "the simulator's 0 (no limit) is never recorded")
        settings.recordKeyboardLimit(177 * mb)
        settings.recordKeyboardLimit(177 * mb + 1000)
        XCTAssertEqual(settings.keyboardLimit, 177 * mb)
        settings.recordKeyboardLimit(150 * mb)
        XCTAssertEqual(settings.keyboardLimit, 150 * mb)
    }

    func testKeyboardStateRoundTripsAndClears() {
        let settings = KeyboardParakeetSettings(defaults: suite)
        settings.setKeyboardState(.unavailable, detail: "short of memory")
        XCTAssertEqual(settings.keyboardState?.state, .unavailable)
        XCTAssertEqual(settings.keyboardState?.detail, "short of memory")
        settings.setKeyboardState(nil)
        XCTAssertNil(settings.keyboardState)
    }

    func testDeviceAndLanguageGates() {
        XCTAssertTrue(KeyboardParakeetSettings.fits(physicalMemory: 5_900_000_000)) // 6 GB iPhones report ~5.5 GiB
        XCTAssertFalse(KeyboardParakeetSettings.fits(physicalMemory: 3_900_000_000)) // 4 GB iPhones
        XCTAssertTrue(KeyboardParakeetSettings.isEnglish(Locale(identifier: "en_GB")))
        XCTAssertFalse(KeyboardParakeetSettings.isEnglish(Locale(identifier: "fr_FR")))
    }

    // MARK: Plan

    private func plan(engine: KeyboardSpeechEngine? = .parakeet, fits: Bool = true, os: Bool = true,
                      english: Bool = true, limit: Int? = 177 * 1_048_576, downloaded: Bool = true) -> KeyboardParakeetPlan {
        KeyboardParakeetPlan.resolve(choice: engine, fitsDevice: fits, supportedOS: os, english: english,
                                     keyboardLimit: limit, downloaded: downloaded)
    }

    func testPlanResolvesEveryCase() {
        XCTAssertEqual(plan(engine: .apple), .off)
        XCTAssertEqual(plan(fits: false), .deviceTooSmall)
        XCTAssertEqual(plan(os: false), .osTooOld)
        XCTAssertEqual(plan(english: false), .notEnglish)
        XCTAssertEqual(plan(limit: 90 * mb), .keyboardTooSmall(limit: 90 * mb))
        XCTAssertEqual(plan(downloaded: false), .awaitingDownload)
        XCTAssertEqual(plan(limit: nil), .unmeasured)
        XCTAssertEqual(plan(), .ready)
        // Exactly the required limit is enough.
        XCTAssertEqual(plan(limit: KeyboardParakeetBudget.requiredLimit), .ready)
        XCTAssertEqual(plan(limit: KeyboardParakeetBudget.requiredLimit - 1),
                       .keyboardTooSmall(limit: KeyboardParakeetBudget.requiredLimit - 1))
    }

    func testNeverChosenResolvesAsParakeetBehindEveryGate() {
        XCTAssertEqual(plan(engine: nil), .ready)
        XCTAssertEqual(plan(engine: nil, downloaded: false), .awaitingDownload)
        XCTAssertEqual(plan(engine: nil, limit: nil), .unmeasured)
        XCTAssertEqual(plan(engine: nil, fits: false, downloaded: false), .deviceTooSmall)
        XCTAssertEqual(plan(engine: nil, os: false, downloaded: false), .osTooOld)
        XCTAssertEqual(plan(engine: nil, english: false, downloaded: false), .notEnglish)
        XCTAssertEqual(plan(engine: nil, limit: 90 * mb, downloaded: false), .keyboardTooSmall(limit: 90 * mb))
        XCTAssertTrue(plan(engine: nil, fits: false).isUnavailableOnThisIPhone)
        XCTAssertTrue(plan(engine: nil, os: false).isUnavailableOnThisIPhone)
        XCTAssertFalse(plan(engine: nil, english: false).isUnavailableOnThisIPhone)
        // An iPhone that can't run it never downloads it.
        XCTAssertFalse(plan(engine: nil, fits: false, downloaded: false).wantsDownload)
        XCTAssertFalse(plan(engine: nil, os: false, downloaded: false).wantsDownload)
        XCTAssertFalse(plan(engine: nil, english: false, downloaded: false).wantsDownload)
    }

    /// Existing users: the old implicit default (nothing stored) moves to Parakeet once the model is in, and Apple
    /// writes every dictation's text until then; an explicit Apple stays Apple even with the files on the iPhone.
    func testMigrationFromTheOldImplicitDefault() {
        let settings = KeyboardParakeetSettings(defaults: suite)
        settings.recordKeyboardLimit(177 * mb)
        let english = Locale(identifier: "en_US")
        func current(downloaded: Bool) -> KeyboardParakeetPlan {
            KeyboardParakeetPlan.current(settings: settings, locale: english, physicalMemory: 8 << 30,
                                         os: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0),
                                         downloaded: downloaded)
        }
        // Before the download: the app wants it, the keyboard doesn't load, dictation stays on Apple.
        XCTAssertEqual(current(downloaded: false), .awaitingDownload)
        XCTAssertTrue(current(downloaded: false).wantsDownload)
        XCTAssertFalse(current(downloaded: false).keyboardLoads)
        XCTAssertEqual(route(plan: current(downloaded: false), loaded: false), .apple(.planDisallows))
        // Once it's in: Parakeet.
        XCTAssertEqual(current(downloaded: true), .ready)
        XCTAssertEqual(route(plan: current(downloaded: true)), .parakeet)
        // Someone who picked Apple keeps it.
        settings.choice = .apple
        XCTAssertEqual(current(downloaded: true), .off)
        XCTAssertFalse(current(downloaded: false).wantsDownload)
        XCTAssertEqual(route(plan: current(downloaded: true)), .apple(.engineIsApple))
    }

    func testOnlyReadyOrUnmeasuredPlansLoadAndOnlyAwaitingDownloads() {
        let all: [KeyboardParakeetPlan] = [.off, .deviceTooSmall, .osTooOld, .notEnglish, .keyboardTooSmall(limit: 1),
                                           .awaitingDownload, .unmeasured, .ready]
        XCTAssertEqual(all.filter(\.keyboardLoads), [.unmeasured, .ready])
        XCTAssertEqual(all.filter(\.wantsDownload), [.awaitingDownload])
        // A keyboard known to be too small never downloads 464 MB it can't use.
        XCTAssertFalse(plan(limit: 60 * mb, downloaded: false).wantsDownload)
    }

    func testCurrentPlanReadsTheAppGroupSettings() {
        let settings = KeyboardParakeetSettings(defaults: suite)
        let english = Locale(identifier: "en_US")
        let ios27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        func current() -> KeyboardParakeetPlan {
            KeyboardParakeetPlan.current(settings: settings, locale: english, physicalMemory: 8 << 30, os: ios27,
                                         downloaded: true)
        }
        XCTAssertEqual(current(), .unmeasured, "never chosen: the default, Parakeet")
        settings.choice = .apple
        XCTAssertEqual(current(), .off)
        settings.choice = .parakeet
        XCTAssertEqual(current(), .unmeasured)
        settings.recordKeyboardLimit(177 * mb)
        XCTAssertEqual(current(), .ready)
        XCTAssertEqual(KeyboardParakeetPlan.current(settings: settings, locale: english, physicalMemory: 8 << 30,
                                                    os: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
                                                    downloaded: true), .osTooOld)
    }

    /// The app's own dictation (outside the keyboard) isn't bound by the keyboard's memory limit.
    func testTheAppIgnoresTheKeyboardsMemoryLimit() {
        let settings = KeyboardParakeetSettings(defaults: suite)
        settings.recordKeyboardLimit(60 * mb)
        let english = Locale(identifier: "en_US")
        let ios27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
        func current(app: Bool) -> KeyboardParakeetPlan {
            KeyboardParakeetPlan.current(settings: settings, locale: english, physicalMemory: 8 << 30, os: ios27,
                                         downloaded: true, languages: KeyboardLanguageSettings(),
                                         ignoringKeyboardLimit: app)
        }
        XCTAssertEqual(current(app: false), .keyboardTooSmall(limit: 60 * mb))
        XCTAssertTrue(current(app: true).keyboardLoads)
    }

    // MARK: Budget

    func testBudgetMatchesHexsMeasuredNumbers() {
        XCTAssertEqual(KeyboardParakeetBudget.requiredLimit, 131 * mb)
        XCTAssertEqual(KeyboardParakeetBudget.loadHeadroom, 58 * mb)
        XCTAssertEqual(KeyboardParakeetBudget.transcribeHeadroom(audioSeconds: 10), 29 * mb)
    }

    func testLoadNeedsTheLimitAndTheHeadroom() {
        XCTAssertTrue(KeyboardParakeetBudget.allowsLoad(footprint: 40 * mb, available: 0), "no limit (simulator)")
        XCTAssertTrue(KeyboardParakeetBudget.allowsLoad(footprint: 25 * mb, available: 152 * mb)) // iPhone 17 Pro, iOS 27
        XCTAssertFalse(KeyboardParakeetBudget.allowsLoad(footprint: 25 * mb, available: 50 * mb), "limit 75 MB")
        XCTAssertFalse(KeyboardParakeetBudget.allowsLoad(footprint: 130 * mb, available: 40 * mb), "too little left")
    }

    func testTranscriptionNeedsRoomForItsAudioAndAtMost90Seconds() {
        XCTAssertTrue(KeyboardParakeetBudget.allowsTranscription(footprint: 60 * mb, available: 117 * mb, audioSeconds: 30))
        XCTAssertFalse(KeyboardParakeetBudget.allowsTranscription(footprint: 60 * mb, available: 117 * mb, audioSeconds: 91))
        XCTAssertFalse(KeyboardParakeetBudget.allowsTranscription(footprint: 60 * mb, available: 0, audioSeconds: 91))
        // 20 MB left: not enough for the 24 MB headroom.
        XCTAssertFalse(KeyboardParakeetBudget.allowsTranscription(footprint: 157 * mb, available: 20 * mb, audioSeconds: 5))
    }

    // MARK: Load gate

    private func load(plan: KeyboardParakeetPlan = .ready, loaded: Bool = false, loading: Bool = false,
                      setAside: Bool = false, warnedAgo: TimeInterval? = nil, footprint: Int = 25 * 1_048_576,
                      available: Int = 152 * 1_048_576, neural: Bool = true, cpu: Bool = false) -> KeyboardParakeetLoadDecision {
        KeyboardParakeetLoadDecision.decide(plan: plan, alreadyLoaded: loaded, loading: loading, setAside: setAside,
                                            secondsSinceMemoryWarning: warnedAgo, footprint: footprint,
                                            available: available, hasNeuralEngine: neural, allowsCPU: cpu)
    }

    func testLoadGate() {
        XCTAssertEqual(load(), .load)
        XCTAssertEqual(load(plan: .unmeasured), .load)
        XCTAssertNotEqual(load(plan: .off), .load)
        XCTAssertNotEqual(load(plan: .awaitingDownload), .load)
        XCTAssertNotEqual(load(loaded: true), .load)
        XCTAssertNotEqual(load(loading: true), .load)
        XCTAssertNotEqual(load(setAside: true), .load)
        XCTAssertNotEqual(load(warnedAgo: 60), .load, "no reload within 5 minutes of a memory warning")
        XCTAssertEqual(load(warnedAgo: 301), .load)
        XCTAssertEqual(load(available: 40 * mb), .skip("short of memory"))
        XCTAssertEqual(load(neural: false), .skip("no Neural Engine"), "a CPU copy of the weights never fits a keyboard")
        XCTAssertEqual(load(neural: false, cpu: true), .load, "simulator test switch")
    }

    // MARK: Final-text routing

    private func route(plan: KeyboardParakeetPlan = .ready, loaded: Bool = true, loading: Bool = false,
                       transcribing: Bool = false, seconds: Double = 8, footprint: Int = 60 * 1_048_576,
                       available: Int = 117 * 1_048_576) -> KeyboardFinalTextRoute {
        KeyboardFinalTextRoute.decide(.init(plan: plan, loaded: loaded, loading: loading, transcribing: transcribing,
                                            audioSeconds: seconds, footprint: footprint, available: available))
    }

    func testRoutesToParakeetOnlyWhenEverythingAllows() {
        XCTAssertEqual(route(), .parakeet)
        XCTAssertEqual(route(plan: .unmeasured, available: 0), .parakeet)
    }

    func testEveryFallbackGoesToApple() {
        XCTAssertEqual(route(plan: .off), .apple(.engineIsApple))
        XCTAssertEqual(route(plan: .notEnglish), .apple(.planDisallows))
        XCTAssertEqual(route(plan: .keyboardTooSmall(limit: 80 * mb)), .apple(.planDisallows))
        XCTAssertEqual(route(plan: .awaitingDownload), .apple(.planDisallows))
        XCTAssertEqual(route(loaded: false, loading: true), .apple(.stillLoading))
        XCTAssertEqual(route(loaded: false), .apple(.notLoaded))
        XCTAssertEqual(route(transcribing: true), .apple(.busy))
        XCTAssertEqual(route(seconds: 0), .apple(.noAudio))
        XCTAssertEqual(route(seconds: 90.5), .apple(.tooLong))
        XCTAssertEqual(route(footprint: 150 * mb, available: 20 * mb), .apple(.shortOfMemory))
    }

    func testFinalTextIsParakeetsOnlyWhenItHeardSomething() {
        XCTAssertEqual(KeyboardFinalTextRoute.finalText(parakeet: " Test 1, 2, 3. ", apple: "Test one, two, three.").text,
                       "Test 1, 2, 3.")
        XCTAssertTrue(KeyboardFinalTextRoute.finalText(parakeet: "Hi.", apple: "Hi").usedParakeet)
        let empty = KeyboardFinalTextRoute.finalText(parakeet: "  ", apple: "Hello there.")
        XCTAssertEqual(empty.text, "Hello there.")
        XCTAssertFalse(empty.usedParakeet)
        XCTAssertEqual(KeyboardFinalTextRoute.finalText(parakeet: nil, apple: "Hello").text, "Hello")
    }

    func testTheKeyboardKeepsAppleWhenAppleIsChosen() async {
        KeyboardParakeetSettings().choice = .apple
        XCTAssertFalse(KeyboardParakeet.shared.wantsAudio, "no audio copy is kept for Apple-only dictation")
        XCTAssertEqual(KeyboardParakeet.shared.route(audioSeconds: 5), .apple(.engineIsApple))
        let text = await KeyboardParakeet.shared.transcribe([Float](repeating: 0, count: 16_000), heardSeconds: 1)
        XCTAssertNil(text)
    }

    /// The new default before its download: nothing stored, the model not in. Dictation must keep working on Apple.
    func testNeverChosenBeforeTheDownloadKeepsApple() async throws {
        try XCTSkipIf(ParakeetModelStore.isComplete(), "the simulator has the model")
        KeyboardParakeetSettings().choice = nil
        XCTAssertFalse(KeyboardParakeet.shared.wantsAudio, "no audio copy is kept before the model is in")
        if case .parakeet = KeyboardParakeet.shared.route(audioSeconds: 5) { XCTFail("not downloaded: must be Apple") }
        let text = await KeyboardParakeet.shared.transcribe([Float](repeating: 0, count: 16_000), heardSeconds: 1)
        XCTAssertNil(text)
    }

    func testParakeetChosenButNotLoadedFallsBackToApple() async {
        KeyboardParakeetSettings().choice = .parakeet
        XCTAssertFalse(KeyboardParakeet.shared.isLoaded)
        if case .parakeet = KeyboardParakeet.shared.route(audioSeconds: 5) { XCTFail("not loaded: must be Apple") }
        let text = await KeyboardParakeet.shared.transcribe([Float](repeating: 0, count: 16_000), heardSeconds: 1)
        XCTAssertNil(text)
    }

    // MARK: Audio kept for Parakeet

    private func int16Buffer(seconds: Double, sampleRate: Double) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)!
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let data = buffer.int16ChannelData![0]
        for i in 0..<Int(frames) { data[i] = Int16(8000 * sin(Double(i) * 2 * .pi * 440 / sampleRate)) }
        return buffer
    }

    func testAudioBufferResamplesThePagesChunksTo16kHz() {
        let audio = ParakeetAudioBuffer()
        // The capture page posts 2,048-sample chunks at 48 kHz.
        for _ in 0..<(48_000 / 2048) { audio.append(int16Buffer(seconds: 2048.0 / 48_000, sampleRate: 48_000)) }
        let expected = Double(48_000 / 2048 * 2048) / 3
        XCTAssertEqual(Double(audio.samples.count), expected, accuracy: 200)
        XCTAssertEqual(audio.heardSeconds, Double(48_000 / 2048 * 2048) / 48_000, accuracy: 0.001)
        XCTAssertGreaterThan(audio.samples.map(abs).max() ?? 0, 0.1, "the signal survives conversion")
        let taken = audio.take()
        XCTAssertFalse(taken.isEmpty)
        XCTAssertTrue(audio.samples.isEmpty)
    }

    func testAudioBufferStopsKeepingPastTheLongestRecording() {
        let audio = ParakeetAudioBuffer()
        let chunk = int16Buffer(seconds: 1, sampleRate: 16_000)
        for _ in 0..<95 { audio.append(chunk) }
        XCTAssertEqual(audio.samples.count, ParakeetAudioBuffer.capacitySamples)
        XCTAssertEqual(audio.heardSeconds, 95, accuracy: 0.01)
        XCTAssertTrue(audio.isOverCapacity)
        // About 5.8 MB at most.
        XCTAssertLessThan(audio.samples.count * MemoryLayout<Float>.size, 6 * mb)
    }

    // MARK: Model files

    func testPinnedFilesAreTheFourModelsAndTheVocabulary() {
        XCTAssertEqual(ParakeetModelFiles.totalBytes, 464_413_247)
        let folders = Set(ParakeetModelFiles.files.compactMap { $0.path.split(separator: "/").first.map(String.init) })
        XCTAssertEqual(folders, ModelNames.ASR.requiredModels.union([ModelNames.ASR.vocabularyFile]))
        XCTAssertEqual(ParakeetModelFiles.revision.count, 40, "a full commit, never a moving branch")
        for file in ParakeetModelFiles.files where file.path.hasSuffix(".bin") {
            XCTAssertNotNil(file.sha256, "\(file.path): every weight file is hash-checked")
        }
        // A simulator driven with the Debug-only local server keeps its address in the App Group: set it aside here.
        let key = ParakeetModelFiles.baseURLOverrideKey
        let override = AppGroupConfig.defaults.string(forKey: key)
        AppGroupConfig.defaults.removeObject(forKey: key)
        defer { if let override { AppGroupConfig.defaults.set(override, forKey: key) } }
        XCTAssertEqual(ParakeetModelFiles.url(for: ParakeetModelFiles.files[0]).host, "huggingface.co")
        AppGroupConfig.defaults.set("http://127.0.0.1:8765/", forKey: key)
        XCTAssertEqual(ParakeetModelFiles.url(for: ParakeetModelFiles.files[0]).absoluteString,
                       "http://127.0.0.1:8765/Preprocessor.mlmodelc/analytics/coremldata.bin", "Debug builds only")
        AppGroupConfig.defaults.removeObject(forKey: key)
    }

    func testStoreIsInTheAppGroupAndCompleteOnlyOnceMarked() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertFalse(ParakeetModelStore.isComplete(directory))
        ParakeetModelStore.markComplete(directory)
        XCTAssertTrue(ParakeetModelStore.isComplete(directory))
        XCTAssertTrue(ParakeetModelStore.directory.path.hasSuffix("Library/Application Support/SpeechModels/parakeet-tdt-0.6b-v2"))
    }

    // MARK: Real model (optional)

    /// Loads the real model and transcribes a clip, when `PARAKEET_MODEL_DIR` and `PARAKEET_CLIP` are set (pass them
    /// as `TEST_RUNNER_PARAKEET_MODEL_DIR` / `TEST_RUNNER_PARAKEET_CLIP` to xcodebuild). The simulator has no Neural
    /// Engine, so this runs on the CPU: it checks the loading and transcription code, not a device's memory.
    func testRealModelTranscribesAClipWhenProvided() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["PARAKEET_MODEL_DIR"], let clip = env["PARAKEET_CLIP"] else {
            throw XCTSkip("set PARAKEET_MODEL_DIR and PARAKEET_CLIP to run the model")
        }
        let before = KeyboardParakeet.memory()
        let started = Date()
        let manager = try await KeyboardParakeet.load(onCPU: !KeyboardParakeet.hasNeuralEngine,
                                                      directory: URL(fileURLWithPath: dir))
        let loadSeconds = Date().timeIntervalSince(started)
        let afterLoad = KeyboardParakeet.memory()
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: clip))
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        // Through the same path as a dictation: Int16 chunks at the page's rate into the 16 kHz buffer.
        let audio = ParakeetAudioBuffer()
        audio.append(buffer)
        let samples = audio.take()
        let transcribeStarted = Date()
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(samples, decoderState: &state)
        let transcribeSeconds = Date().timeIntervalSince(transcribeStarted)
        let afterTranscribe = KeyboardParakeet.memory()
        print(String(format: "PARAKEET load=%.1f s transcribe=%.2f s audio=%.1f s neuralEngine=%@ footprint before=%.1f MB after load=%.1f MB after transcribe=%.1f MB neural=%.0f MB text=%@",
                     loadSeconds, transcribeSeconds, Double(samples.count) / 16_000,
                     KeyboardParakeet.hasNeuralEngine ? "yes" : "no", KeyboardParakeet.mb(before.footprint),
                     KeyboardParakeet.mb(afterLoad.footprint), KeyboardParakeet.mb(afterTranscribe.footprint),
                     KeyboardParakeet.mb(afterTranscribe.neural), result.text))
        await manager.cleanup()
        XCTAssertFalse(result.text.isEmpty)
    }
}
