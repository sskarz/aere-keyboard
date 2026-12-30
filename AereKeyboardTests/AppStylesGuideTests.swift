import XCTest

// Setting up a style per app (docs/research/style-per-app.md): which steps an iPhone shows, what the buttons open, and how the
// pictures go on, stop and skip.

final class AppStylesGuideTests: XCTestCase {
    private let link = URL(string: "https://www.icloud.com/shortcuts/0")!

    private func way(_ major: Int, _ minor: Int = 0, link: URL? = nil) -> AppStylesGuide.Way {
        AppStylesGuide.way(on: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0), link: link)
    }

    func testTheWayForEachIOS() {
        XCTAssertEqual(way(18, 0), .tooOld)
        XCTAssertEqual(way(18, 1), .tooOld)
        XCTAssertEqual(way(18, 2), .automationTab)
        XCTAssertEqual(way(18, 6), .automationTab)
        XCTAssertEqual(way(26, 0), .automationTab)
        XCTAssertEqual(way(26, 6), .automationTab)
        XCTAssertEqual(way(27, 0), .shortcutByHand)
        XCTAssertEqual(way(27, 3), .shortcutByHand)
        XCTAssertEqual(way(28, 0), .shortcutByHand)
    }

    /// The link carries a trigger only from iOS 27 on.
    func testTheReadyMadeShortcutNeedsIOS27() {
        XCTAssertEqual(way(18, 1, link: link), .tooOld)
        XCTAssertEqual(way(26, 6, link: link), .automationTab)
        XCTAssertEqual(way(27, 0, link: link), .readyMade)
        XCTAssertEqual(way(28, 1, link: link), .readyMade)
    }

    func testWhatTheButtonsOpen() {
        XCTAssertEqual(AppStylesGuide.destination(for: .readyMade, link: link), link)
        XCTAssertEqual(AppStylesGuide.destination(for: .shortcutByHand, link: nil)?.absoluteString, "shortcuts://")
        XCTAssertEqual(AppStylesGuide.destination(for: .automationTab, link: link)?.absoluteString, "shortcuts://")
        XCTAssertNil(AppStylesGuide.destination(for: .tooOld, link: link))
        XCTAssertEqual(AppStylesGuide.changeAppsDestination(readyMade: true).absoluteString,
                       "shortcuts://open-shortcut?name=Aere%20Styles")
        XCTAssertEqual(AppStylesGuide.changeAppsDestination(readyMade: false).absoluteString, "shortcuts://",
                       "a shortcut made by hand has a name we don't know")
    }

    /// The button is never dead: a way with steps opens something.
    func testEveryWayIsWhole() {
        for way in AppStylesGuide.Way.allCases {
            let steps = AppStylesGuide.steps(for: way)
            XCTAssertEqual(steps.isEmpty, way == .tooOld, "\(way)")
            XCTAssertEqual(AppStylesGuide.destination(for: way, link: link) == nil, way == .tooOld, "\(way)")
            for step in steps {
                XCTAssertFalse(step.text.isEmpty)
                XCTAssertLessThanOrEqual(step.text.count, 60, "two lines at most: \(step.text)")
                if case .choose(let rows, let tap) = step.picture { XCTAssertTrue(rows.indices.contains(tap), step.text) }
            }
        }
        XCTAssertEqual(AppStylesGuide.steps(for: .readyMade).map(\.text),
                       ["Tap Add Shortcut", "Tap > and turn on Enabled", "Tap + and pick your apps"])
    }

    /// By hand, both actions are needed, in this order, and Aere has to be picked too: coming back to it shows that it works.
    func testTheStepsByHandHaveEverything() {
        for way in [AppStylesGuide.Way.shortcutByHand, .automationTab] {
            let steps = AppStylesGuide.steps(for: way)
            // On iOS 27 Shortcuts puts the current app in by itself.
            let field = way == .shortcutByHand ? nil : "Current App"
            XCTAssertEqual(steps.last?.picture, .actions(["Get Current App", "Use Style for App"], field: field), "\(way)")
            XCTAssertTrue(steps.contains { $0.text.contains("Aere") }, "\(way)")
        }
    }
}

final class AppStylesGuideFilmTests: XCTestCase {
    func testGoesOnByItselfAndStartsAgain() {
        var film = AppStylesGuideFilm(count: 3)
        XCTAssertEqual(film.length, 12)
        XCTAssertGreaterThan(film.reportedLength, film.length, "the window's clock runs on until we notice the end")
        XCTAssertEqual(film.step, 0)
        XCTAssertFalse(film.advance(by: 3.9))
        XCTAssertEqual(film.step, 0)
        XCTAssertFalse(film.advance(by: 0.2))
        XCTAssertEqual(film.step, 1)
        XCTAssertEqual(film.secondsInStep, 0.1, accuracy: 0.001)
        XCTAssertFalse(film.advance(by: 7.8))
        XCTAssertEqual(film.step, 2)
        XCTAssertTrue(film.advance(by: 0.2), "round the end")
        XCTAssertEqual(film.step, 0)
        XCTAssertEqual(film.position, 0.1, accuracy: 0.001)
    }

    func testPauseHoldsTheStep() {
        var film = AppStylesGuideFilm(count: 3)
        film.advance(by: 5)
        film.isPaused = true
        XCTAssertFalse(film.advance(by: 100))
        XCTAssertEqual(film.position, 5)
        film.isPaused = false
        film.advance(by: 4)
        XCTAssertEqual(film.step, 2)
    }

    func testSkipGoesOneStepWhereverItIs() {
        var film = AppStylesGuideFilm(count: 3)
        film.advance(by: 3)
        film.skip(forward: true)
        XCTAssertEqual(film.position, 4, "the start of the next step")
        film.advance(by: 1)
        film.skip(forward: false)
        XCTAssertEqual(film.position, 0)
        film.skip(forward: false)
        XCTAssertEqual(film.step, 2, "back from the first is the last")
        film.skip(forward: true)
        XCTAssertEqual(film.step, 0, "on from the last is the first")
        film.isPaused = true
        film.skip(forward: true)
        XCTAssertEqual(film.step, 1, "also while it is paused")
        XCTAssertTrue(film.isPaused)
    }

    /// iOS wants the window's clock inside the time range it was given.
    func testThePositionStaysInsideTheRange() {
        for count in [0, 1, 3, 5] {
            var film = AppStylesGuideFilm(count: count)
            for index in 0..<500 {
                film.advance(by: 0.37)
                if index % 7 == 0 { film.skip(forward: index % 2 == 0) }
                XCTAssertTrue((0..<film.length).contains(film.position))
                XCTAssertTrue((0..<film.count).contains(film.step))
            }
            film.advance(by: film.length * 10)
            XCTAssertTrue((0..<film.length).contains(film.position))
        }
    }
}

// MARK: - The window

@MainActor
private final class FakePlayer: AppStylesGuidePlaying {
    var onStarted: () -> Void = {}
    var onClosed: () -> Void = {}
    /// Closes as soon as it is told to, as iOS does.
    var closesWhenStopped = true
    private(set) var log: [String] = []

    func start() { log.append("start") }
    func showOn() { log.append("on") }
    func stop() {
        log.append("stop")
        if closesWhenStopped { onClosed() }
    }
    func tearDown() { log.append("tearDown") }
}

@MainActor
private final class FakeSound: AppStylesGuideSound {
    /// Nil: no answer yet.
    var answer: Bool? = true
    private(set) var log: [String] = []
    private var then: (@MainActor (Bool) -> Void)?

    func begin(then: @escaping @MainActor (Bool) -> Void) {
        log.append("begin")
        if let answer { then(answer) } else { self.then = then }
    }
    func end() { log.append("end") }
    func reply(_ isReady: Bool) { then?(isReady) }
}

@MainActor
final class AppStylesGuideWindowTests: XCTestCase {
    private var players: [FakePlayer] = []
    private var sound = FakeSound()
    private var isRecording = false
    private var canFloat = true
    private var opened = 0

    private func makeWindow(patience: Duration = .seconds(60), closingTime: Duration = .milliseconds(60)) -> AppStylesGuideWindow {
        players = []
        sound = FakeSound()
        isRecording = false
        canFloat = true
        opened = 0
        return AppStylesGuideWindow(makePlayer: { [unowned self] _, _ in
            guard canFloat else { return nil }
            players.append(FakePlayer())
            return players.last
        }, sound: sound, isRecording: { [unowned self] in isRecording }, patience: patience, onTime: .milliseconds(20),
           closingTime: closingTime)
    }

    private func tap(_ window: AppStylesGuideWindow) {
        window.start(AppStylesGuide.steps(for: .readyMade), stillPictures: false) { self.opened += 1 }
    }

    private func assertGone(_ window: AppStylesGuideWindow, line: UInt = #line) {
        XCTAssertFalse(window.isUp, line: line)
        XCTAssertFalse(window.showsOn, line: line)
        XCTAssertEqual(players.last?.log.last, "tearDown", line: line)
    }

    func testOpensOnceTheWindowIsThere() {
        let window = makeWindow()
        tap(window)
        XCTAssertTrue(window.isUp)
        XCTAssertEqual(players.first?.log, ["start"])
        XCTAssertEqual(opened, 0, "not before the window")
        players[0].onStarted()
        XCTAssertEqual(opened, 1)
        players[0].onClosed()
        assertGone(window)
        XCTAssertEqual(opened, 1, "closing opens nothing")
        XCTAssertEqual(sound.log, ["begin", "end"])
    }

    func testAFailureOpensWithoutTheWindow() {
        let window = makeWindow()
        tap(window)
        players[0].onClosed()
        XCTAssertEqual(opened, 1)
        assertGone(window)
        players[0].onStarted()
        players[0].onClosed()
        XCTAssertEqual(opened, 1, "a late answer changes nothing")
        XCTAssertFalse(window.isUp)
    }

    func testWithoutAWindowItOpensAtOnce() {
        let window = makeWindow()
        canFloat = false
        tap(window)
        XCTAssertEqual(opened, 1)
        XCTAssertFalse(window.isUp)
        XCTAssertTrue(sound.log.isEmpty, "and leaves the audio alone")
    }

    func testWithoutAnAudioSessionItOpensWithoutTheWindow() {
        let window = makeWindow()
        sound.answer = false
        tap(window)
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(players[0].log, ["tearDown"], "never started")
        assertGone(window)
        XCTAssertEqual(sound.log, ["begin", "end"])
    }

    func testTooSlowOpensWithoutTheWindow() async throws {
        let window = makeWindow(patience: .milliseconds(30))
        tap(window)
        XCTAssertEqual(opened, 0)
        try await waitUntil { !window.isUp }
        XCTAssertEqual(opened, 1)
        assertGone(window)
        players[0].onStarted()
        XCTAssertEqual(opened, 1)
    }

    func testAWindowThatCameIsNotTooSlow() async throws {
        let window = makeWindow(patience: .milliseconds(30))
        tap(window)
        players[0].onStarted()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(window.isUp)
        XCTAssertEqual(opened, 1)
    }

    func testASecondTap() {
        let window = makeWindow()
        tap(window)
        tap(window)
        XCTAssertEqual(opened, 0, "still starting: the first tap opens it")
        players[0].onStarted()
        XCTAssertEqual(opened, 1)
        tap(window)
        XCTAssertEqual(opened, 2, "the window is there: only opens")
        XCTAssertEqual(players.count, 1)
        players[0].onClosed()
        tap(window)
        XCTAssertEqual(players.count, 2, "a new window after the first has closed")
    }

    func testNeverStartsDuringARecording() {
        let window = makeWindow()
        isRecording = true
        tap(window)
        XCTAssertEqual(opened, 1)
        XCTAssertTrue(players.isEmpty)
        XCTAssertTrue(sound.log.isEmpty)
    }

    func testARecordingThatBeginsWhileItStarts() {
        let window = makeWindow()
        sound.answer = nil
        tap(window)
        isRecording = true
        sound.reply(true)
        XCTAssertEqual(players[0].log, ["tearDown"])
        XCTAssertEqual(opened, 1)
        assertGone(window)
    }

    func testARecordingClosesItAndKeepsTheSound() {
        let window = makeWindow()
        tap(window)
        players[0].onStarted()
        window.endForRecording()
        assertGone(window)
        XCTAssertEqual(sound.log, ["begin"], "the session is the recording's now")
        XCTAssertEqual(opened, 1)
        window.endForRecording()
        XCTAssertEqual(sound.log, ["begin"])
    }

    func testTheActionShowsOnAndWaitsForTheClose() async {
        let window = makeWindow()
        tap(window)
        players[0].onStarted()
        await window.actionRan()
        XCTAssertEqual(players[0].log, ["start", "on", "stop", "tearDown"])
        assertGone(window)
        XCTAssertEqual(window.runs, 1)
        XCTAssertEqual(opened, 1)
    }

    func testAWindowThatDoesNotCloseIsLetGo() async {
        let window = makeWindow()
        tap(window)
        players[0].closesWhenStopped = false
        players[0].onStarted()
        await window.actionRan()
        assertGone(window)
        XCTAssertEqual(sound.log, ["begin", "end"])
    }

    func testTheActionWithoutAWindow() async {
        let window = makeWindow()
        await window.actionRan()
        XCTAssertEqual(window.runs, 1)
        XCTAssertFalse(window.showsOn)
        tap(window)
        await window.actionRan()
        XCTAssertEqual(players[0].log, ["start"], "not there yet: nothing to show it in")
        XCTAssertTrue(window.isUp)
    }

    private func waitUntil(_ isTrue: () -> Bool) async throws {
        for _ in 0..<200 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isTrue())
    }
}
