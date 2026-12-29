import XCTest

// A cleanup style per app (docs/research/style-per-app.md): the list the person's automation fills, which style counts, and
// what a pick in the keyboard's tray changes.

final class AppStyleStoreTests: XCTestCase {
    private let suite = "aere.tests.appStyles"
    private var defaults: UserDefaults!
    private var store: AppStyleStore!
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        store = AppStyleStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testTheAutomationNamesTheAppAndRemembersIt() {
        store.noteCurrentApp("Messages", isIncognito: false, now: now)
        XCTAssertEqual(store.currentApp(now: now), "Messages")
        XCTAssertEqual(store.apps.map(\.name), ["Messages"])
        XCTAssertNil(store.entry(for: "Messages")?.style, "the usual style until one is picked")
        store.noteCurrentApp("messages ", isIncognito: false, now: now)
        XCTAssertEqual(store.apps.count, 1, "the same app")
    }

    func testNothingMeansNoApp() {
        for empty in [nil, "", "  ", "\n\n"] {
            store.noteCurrentApp("Mail", isIncognito: false, now: now)
            store.noteCurrentApp(empty, isIncognito: false, now: now)
            XCTAssertNil(store.currentApp(now: now), empty.debugDescription)
        }
        XCTAssertEqual(store.apps.map(\.name), ["Mail"], "the list stays")
    }

    /// The automation can miss a run (iOS 26.6 after a restart): the app it named last must not stay for good.
    func testTheCurrentAppExpires() {
        store.noteCurrentApp("Mail", isIncognito: false, now: now)
        XCTAssertEqual(store.currentApp(now: now.addingTimeInterval(AppStyleStore.currentAppLifetime - 1)), "Mail")
        XCTAssertNil(store.currentApp(now: now.addingTimeInterval(AppStyleStore.currentAppLifetime + 1)))
        XCTAssertNil(store.currentApp(now: now.addingTimeInterval(-3600)), "the clock was set back")
    }

    func testIncognitoAddsAndChangesNothing() {
        store.setStyle("casual", for: "Messages", now: now)
        let before = store.apps
        store.noteCurrentApp("Diary", isIncognito: true, now: now.addingTimeInterval(60))
        XCTAssertEqual(store.apps, before)
        XCTAssertNil(store.currentApp(now: now.addingTimeInterval(60)), "not on the list: no app, and its name is kept nowhere")
        store.noteCurrentApp("Messages", isIncognito: true, now: now.addingTimeInterval(60))
        XCTAssertEqual(store.currentApp(now: now.addingTimeInterval(60)), "Messages")
        XCTAssertEqual(store.apps, before, "not even when it was last used")
    }

    func testNamesAreOneShortLine() {
        XCTAssertEqual(AppStyleStore.cleanedName("\n  Mail  \nmore"), "Mail")
        XCTAssertEqual(AppStyleStore.cleanedName(String(repeating: "x", count: 500))?.count, AppStyleStore.longestName)
    }

    func testAFullListDropsTheOldestWithoutAStyle() {
        store.setStyle("casual", for: "Oldest With Style", now: now)
        for index in 0..<(AppStyleStore.mostApps + 5) {
            store.noteCurrentApp("App \(index)", isIncognito: false, now: now.addingTimeInterval(Double(index + 1)))
        }
        XCTAssertEqual(store.apps.count, AppStyleStore.mostApps)
        XCTAssertNotNil(store.entry(for: "Oldest With Style"))
        XCTAssertNil(store.entry(for: "App 0"))
        XCTAssertNotNil(store.entry(for: "App \(AppStyleStore.mostApps + 4)"))
    }

    func testRemovingAnApp() {
        store.noteCurrentApp("Mail", isIncognito: false, now: now)
        store.remove("mail")
        XCTAssertTrue(store.apps.isEmpty)
        XCTAssertNil(store.currentApp(now: now))
    }

    func testABrokenListIsAnEmptyOne() {
        defaults.set(Data("nope".utf8), forKey: "appStyles.apps")
        XCTAssertTrue(store.apps.isEmpty)
        store.setStyle("concise", for: "Mail", now: now)
        XCTAssertEqual(store.entry(for: "Mail")?.style, "concise")
    }

    // MARK: Which style counts

    private func current(after seconds: TimeInterval = 0) -> DictationStyleChoice {
        DictationStyleChoice.current(in: store, now: now.addingTimeInterval(seconds))
    }

    func testTheAppsStyleThenTheUsualOne() {
        let usual = DictationStyleChoice.usual
        XCTAssertEqual(current(), usual, "no automation")
        store.noteCurrentApp("Mail", isIncognito: false, now: now)
        XCTAssertEqual(current(), usual, "no style of its own")
        store.setStyle(DictationStyleChoice.style(.professional).stored, for: "Mail", now: now)
        XCTAssertEqual(current(), .style(.professional))
        store.setStyle(DictationStyleChoice.asSaid.stored, for: "Mail", now: now)
        XCTAssertEqual(current(), .asSaid)
        XCTAssertEqual(current(after: AppStyleStore.currentAppLifetime + 1), usual, "too long ago")
        store.setStyle("a style from the future", for: "Mail", now: now)
        XCTAssertEqual(current(), usual)
        store.setStyle(DictationStyleChoice.asSaid.stored, for: "Mail", now: now)
        store.noteCurrentApp(nil, isIncognito: false, now: now)
        XCTAssertEqual(current(), usual, "left the app")
    }

    func testEveryChoiceIsKeptAndReadBack() {
        for choice in DictationStyleChoice.all {
            XCTAssertEqual(DictationStyleChoice(stored: choice.stored), choice, choice.title)
        }
        XCTAssertEqual(Set(DictationStyleChoice.all.map(\.stored)).count, DictationStyleChoice.all.count)
        XCTAssertNil(DictationStyleChoice(stored: nil))
    }
}

// MARK: - The tray

@MainActor
final class AppStyleTrayTests: XCTestCase {
    private var vm: KeyboardViewModel!
    private var enabled = true
    private var style = DictationCleanupStyle.removeFillers
    private let names = ["appStyles.apps", "appStyles.currentApp", "appStyles.currentAppSince", "ownKey.provider"]
    private var saved: [String: Any] = [:]

    override func setUp() async throws {
        try await super.setUp()
        enabled = AppGroupConfig.dictationCleanupEnabled
        style = AppGroupConfig.dictationCleanupStyle
        saved = names.reduce(into: [:]) { $0[$1] = AppGroupConfig.defaults.object(forKey: $1) }
        names.forEach { AppGroupConfig.defaults.removeObject(forKey: $0) }
        DictationStyleChoice.style(.removeFillers).apply()
        vm = KeyboardViewModel()
        vm.hasFullAccess = true
    }

    override func tearDown() async throws {
        if vm.isIncognito { vm.keys.toggleIncognito() }
        names.forEach { AppGroupConfig.defaults.set(saved[$0], forKey: $0) }
        AppGroupConfig.dictationCleanupEnabled = enabled
        AppGroupConfig.dictationCleanupStyle = style
        try await super.tearDown()
    }

    func testWithoutAnAppAPickIsTheUsualStyleAsBefore() {
        vm.selectDictationStyle(.style(.casual))
        XCTAssertEqual(DictationStyleChoice.usual, .style(.casual))
        XCTAssertEqual(vm.styleChoice, .style(.casual))
        XCTAssertNil(vm.styleNotice)
        XCTAssertTrue(AppStyleStore().apps.isEmpty)
    }

    func testInAKnownAppAPickIsThatAppsOnly() {
        AppStyleStore().noteCurrentApp("Messages", isIncognito: false)
        vm.selectDictationStyle(.style(.casual))
        XCTAssertEqual(vm.styleNotice, "Casual in Messages")
        XCTAssertEqual(DictationStyleChoice.usual, .style(.removeFillers), "the usual style stays")
        XCTAssertEqual(DictationStyleChoice.current, .style(.casual))
        XCTAssertEqual(DictationCleaner.fromSettings()?.style, .casual)

        AppStyleStore().noteCurrentApp("Mail", isIncognito: false)
        XCTAssertEqual(DictationStyleChoice.current, .style(.removeFillers))
        vm.selectDictationStyle(.asSaid)
        XCTAssertNil(DictationPostProcessing.fromSettings())
        AppStyleStore().noteCurrentApp("Messages", isIncognito: false)
        XCTAssertEqual(DictationStyleChoice.current, .style(.casual), "remembered")
    }

    func testTheNoticeGoesByItself() async {
        AppStyleStore().noteCurrentApp("Messages", isIncognito: false)
        vm.selectDictationStyle(.style(.concise))
        XCTAssertNotNil(vm.styleNotice)
        try? await Task.sleep(for: .seconds(KeyboardViewModel.styleNoticeTime + 0.5))
        XCTAssertNil(vm.styleNotice)
    }

    func testInIncognitoAPickIsKeptNowhere() {
        AppStyleStore().setStyle("professional", for: "Mail")
        AppStyleStore().noteCurrentApp("Mail", isIncognito: false)
        vm.keys.toggleIncognito()
        let before = AppStyleStore().apps
        vm.selectDictationStyle(.style(.casual))
        XCTAssertEqual(vm.styleChoice, .style(.casual), "for this dictation")
        XCTAssertEqual(AppStyleStore().apps, before)
        XCTAssertEqual(DictationStyleChoice.usual, .style(.removeFillers))
        XCTAssertNil(vm.styleNotice)
    }
}
