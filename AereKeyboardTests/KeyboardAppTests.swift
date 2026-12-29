import XCTest

/// Container-app logic: settings write-through, launch options, setup detection.
final class KeyboardAppTests: XCTestCase {
    // MARK: - KeyboardSettings write-through

    func testSettingsWriteThroughToSharedContainer() {
        let originalNumberRow = AppGroupConfig.showNumberRow
        let originalHaptics = AppGroupConfig.hapticStrength
        let originalEffect = AppGroupConfig.chosenDictationVisualStyle
        defer {
            AppGroupConfig.showNumberRow = originalNumberRow
            AppGroupConfig.hapticStrength = originalHaptics
            AppGroupConfig.chosenDictationVisualStyle = originalEffect
        }

        let settings = KeyboardSettings()
        XCTAssertEqual(settings.showNumberRow, originalNumberRow)

        settings.showNumberRow = !originalNumberRow
        XCTAssertEqual(AppGroupConfig.showNumberRow, !originalNumberRow)

        settings.hapticStrength = 0.8
        XCTAssertEqual(AppGroupConfig.hapticStrength, 0.8)
        XCTAssertEqual(AppGroupConfig.hapticIntensity, .strong)

        settings.dictationVisualStyle = .glow
        XCTAssertEqual(AppGroupConfig.dictationVisualStyle, .glow)
    }

    func testSettingsReloadPicksUpKeyboardChanges() {
        let originalLandscape = AppGroupConfig.splitKeyboardLandscape
        let originalPortrait = AppGroupConfig.splitKeyboardPortrait
        defer {
            AppGroupConfig.splitKeyboardLandscape = originalLandscape
            AppGroupConfig.splitKeyboardPortrait = originalPortrait
        }

        let settings = KeyboardSettings()
        // e.g. the keyboard's ••• menu, used with the unfolded display in portrait: only that orientation changes.
        AppGroupConfig.splitKeyboardPortrait = !originalPortrait
        XCTAssertEqual(settings.splitKeyboardPortrait, originalPortrait)
        settings.reload()
        XCTAssertEqual(settings.splitKeyboardPortrait, !originalPortrait)
        XCTAssertEqual(settings.splitKeyboardLandscape, originalLandscape)

        AppGroupConfig.splitKeyboardLandscape = !originalLandscape
        settings.reload()
        XCTAssertEqual(settings.splitKeyboardLandscape, !originalLandscape)
    }

    func testSplitTogglesWriteThroughPerOrientation() {
        let originalLandscape = AppGroupConfig.splitKeyboardLandscape
        let originalPortrait = AppGroupConfig.splitKeyboardPortrait
        defer {
            AppGroupConfig.splitKeyboardLandscape = originalLandscape
            AppGroupConfig.splitKeyboardPortrait = originalPortrait
        }
        let settings = KeyboardSettings()
        settings.splitKeyboardLandscape = true
        settings.splitKeyboardPortrait = false
        XCTAssertEqual(AppGroupConfig.splitKeyboardPreferences, SplitKeyboardPreferences(landscape: true, portrait: false))
        settings.splitKeyboardLandscape = false
        settings.splitKeyboardPortrait = true
        XCTAssertEqual(AppGroupConfig.splitKeyboardPreferences, SplitKeyboardPreferences(landscape: false, portrait: true))
    }

    // MARK: - LaunchOptions

    func testFocusTestFieldImpliesSkipOnboarding() {
        let options = LaunchOptions(arguments: ["app", "--focus-test-field", "--prefill-text", "I think whst"])
        XCTAssertTrue(options.focusTestField)
        XCTAssertTrue(options.skipOnboarding)
        XCTAssertEqual(options.prefillText, "I think whst")
    }

    func testShowOnboardingWinsOverSkip() {
        let options = LaunchOptions(arguments: ["app", "--skip-onboarding", "--show-onboarding"])
        XCTAssertTrue(options.showOnboarding)
        XCTAssertFalse(options.skipOnboarding)
    }

    func testNoArgumentsMeansDefaults() {
        let options = LaunchOptions(arguments: ["app"])
        XCTAssertFalse(options.focusTestField)
        XCTAssertFalse(options.skipOnboarding)
        XCTAssertFalse(options.developer)
        XCTAssertNil(options.prefillText)
    }

    func testOnboardingStepLaunchOption() {
        let options = LaunchOptions(arguments: ["app", "--onboarding-step", "2"])
        XCTAssertEqual(options.onboardingStep, 2)
        XCTAssertTrue(options.showOnboarding, "--onboarding-step implies --show-onboarding")
        XCTAssertNil(LaunchOptions(arguments: ["app"]).onboardingStep)
    }

    /// Scribble is the only look: the old style flags are ignored rather than half-applied.
    func testRemovedStyleLaunchArgumentsAreIgnored() {
        let options = LaunchOptions(arguments: ["app", "--app-style", "glass", "--glass-fallback",
                                                "--reduce-motion", "--reduce-transparency"])
        XCTAssertEqual(options, LaunchOptions(arguments: ["app"]))
    }

    // MARK: - App look

    /// The App Style setting from before Scribble became the only look is deleted on launch.
    func testLegacyAppStyleSettingIsRemoved() {
        AppGroupConfig.defaults.set("glass", forKey: "app.visualStyle")
        AppGroupConfig.removeLegacySettings()
        XCTAssertNil(AppGroupConfig.defaults.object(forKey: "app.visualStyle"))
    }

    // MARK: - Setup detection

    func testSetupStatusStates() {
        let now = Date()
        XCTAssertEqual(KeyboardSetupStatus.resolve(heartbeat: nil, microphone: .granted, speechRecognition: .granted), .notDetected)
        XCTAssertEqual(
            KeyboardSetupStatus.resolve(heartbeat: KeyboardHeartbeat(date: now, hasFullAccess: false), microphone: .granted, speechRecognition: .granted),
            .addedNoFullAccess
        )
        XCTAssertEqual(
            KeyboardSetupStatus.resolve(heartbeat: KeyboardHeartbeat(date: now, hasFullAccess: true), microphone: .denied, speechRecognition: .granted),
            .permissionsMissing
        )
        XCTAssertEqual(
            KeyboardSetupStatus.resolve(heartbeat: KeyboardHeartbeat(date: now, hasFullAccess: true), microphone: .granted, speechRecognition: .notDetermined),
            .permissionsMissing
        )
        XCTAssertEqual(
            KeyboardSetupStatus.resolve(heartbeat: KeyboardHeartbeat(date: now, hasFullAccess: true), microphone: .granted, speechRecognition: .granted),
            .ready(lastUsed: now)
        )
    }

    /// Full Access revoked later: the newer limited Darwin report must win over the older shared heartbeat.
    func testLatestHeartbeatWins() {
        let older = KeyboardHeartbeat(date: Date(timeIntervalSince1970: 100), hasFullAccess: true)
        let newer = KeyboardHeartbeat(date: Date(timeIntervalSince1970: 200), hasFullAccess: false)
        XCTAssertEqual(KeyboardHeartbeat.latest(older, newer), newer)
        XCTAssertEqual(KeyboardHeartbeat.latest(newer, older), newer)
        XCTAssertEqual(KeyboardHeartbeat.latest(nil, older), older)
        XCTAssertNil(KeyboardHeartbeat.latest(nil, nil))
    }

    func testHeartbeatRoundTripsThroughSharedContainer() {
        let original = AppGroupConfig.keyboardHeartbeat
        defer {
            if let original {
                AppGroupConfig.recordKeyboardHeartbeat(hasFullAccess: original.hasFullAccess, at: original.date)
            } else {
                AppGroupConfig.clearKeyboardHeartbeat()
            }
        }
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        AppGroupConfig.recordKeyboardHeartbeat(hasFullAccess: true, at: date)
        XCTAssertEqual(AppGroupConfig.keyboardHeartbeat, KeyboardHeartbeat(date: date, hasFullAccess: true))
        AppGroupConfig.clearKeyboardHeartbeat()
        XCTAssertNil(AppGroupConfig.keyboardHeartbeat)
    }

    func testDarwinEventNamesMapToFullAccess() {
        XCTAssertTrue(KeyboardDarwinEvent(hasFullAccess: true).hasFullAccess)
        XCTAssertFalse(KeyboardDarwinEvent(hasFullAccess: false).hasFullAccess)
        XCTAssertNotEqual(KeyboardDarwinEvent.appearedWithFullAccess.rawValue, KeyboardDarwinEvent.appearedLimited.rawValue)
    }

    func testDarwinNotificationIsDeliveredToObserver() {
        let delivered = expectation(description: "Darwin notification delivered")
        let name = "com.sanskarthapa.aere.tests.\(UUID().uuidString)"
        let observer = DarwinNotificationObserver(names: [name]) { received in
            if received == name { delivered.fulfill() }
        }
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
        wait(for: [delivered], timeout: 2)
        withExtendedLifetime(observer) {}
    }

    // MARK: - App Group of a copy signed again (sideloaded)

    func testAppGroupIsTheUsualOneWithoutAProfile() {
        XCTAssertEqual(AppGroupConfig.appGroup(inProfile: nil), "group.com.sanskarthapa.aere")
    }

    func testAppGroupPickedFromAProfilesGroups() {
        let usual = "group.com.sanskarthapa.aere"
        let renamed = usual + ".ABCDE12345"
        XCTAssertEqual(AppGroupConfig.appGroup(among: ["group.other", renamed, usual]), usual)
        XCTAssertEqual(AppGroupConfig.appGroup(among: ["group.other", renamed]), renamed)
        XCTAssertEqual(AppGroupConfig.appGroup(among: [usual + ".B", usual + ".A"]),
                       AppGroupConfig.appGroup(among: [usual + ".A", usual + ".B"]))
        XCTAssertEqual(AppGroupConfig.appGroup(among: ["group.only"]), "group.only")
        XCTAssertEqual(AppGroupConfig.appGroup(among: ["group.one", "group.two"]), usual)
        XCTAssertEqual(AppGroupConfig.appGroup(among: [usual + "other", "group.two"]), usual, "Only a \".\" after the name makes it ours")
        XCTAssertEqual(AppGroupConfig.appGroup(among: []), usual)
    }

    func testAppGroupsReadFromAProfile() throws {
        let renamed = "group.com.sanskarthapa.aere.ABCDE12345"
        // As in a real profile: the plist sits between the bytes of its signature.
        func profile(_ content: [String: Any]) throws -> Data {
            let plist = try PropertyListSerialization.data(fromPropertyList: content, format: .xml, options: 0)
            return Data([0x30, 0x82, 0x00, 0xFF, 0x3C, 0x3F]) + plist + Data([0xA0, 0x82, 0x0D, 0x3C, 0x2F, 0x00])
        }
        let signed = try profile(["Name": "Test", "Entitlements": ["com.apple.security.application-groups": [renamed]]])
        XCTAssertEqual(AppGroupConfig.appGroups(inProfile: signed), [renamed])
        XCTAssertEqual(AppGroupConfig.appGroup(inProfile: signed), renamed)

        XCTAssertEqual(AppGroupConfig.appGroups(inProfile: try profile(["Entitlements": ["get-task-allow": true]])), [])
        XCTAssertEqual(AppGroupConfig.appGroups(inProfile: signed.prefix(80)), [], "Cut off before the plist ends")
        XCTAssertEqual(AppGroupConfig.appGroup(inProfile: Data([0x30, 0x82])), "group.com.sanskarthapa.aere")
    }

    // MARK: - Brand

    func testAboutLinksToTheOpenSourceRepo() {
        XCTAssertEqual(AppBrand.sourceCodeURL.absoluteString, "https://github.com/sskarz/aere-keyboard")
        XCTAssertEqual(AppBrand.sourceCodeURL.scheme, "https")
    }

    func testBrandNamesLiveInOnePlace() {
        XCTAssertFalse(AppBrand.appName.isEmpty)
        XCTAssertTrue(AppBrand.keyboardName.hasPrefix(AppBrand.appName))
    }
}
