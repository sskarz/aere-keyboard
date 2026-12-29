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
                       ["Tap Add Shortcut", "Tap > and turn on Automation", "Tap + and pick your apps"])
    }

    /// By hand, both actions are needed, in this order, and Aere has to be picked too: coming back to it shows that it works.
    func testTheStepsByHandHaveEverything() {
        for way in [AppStylesGuide.Way.shortcutByHand, .automationTab] {
            let steps = AppStylesGuide.steps(for: way)
            XCTAssertEqual(steps.last?.picture, .actions(["Get Current App", "Use Style for App"], field: "Current App"), "\(way)")
            XCTAssertTrue(steps.contains { $0.text.contains("Aere") }, "\(way)")
        }
    }
}

final class AppStylesGuideFilmTests: XCTestCase {
    func testGoesOnByItselfAndStartsAgain() {
        var film = AppStylesGuideFilm(count: 3)
        XCTAssertEqual(film.length, 12)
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
