import Foundation

// Setting up a style per app: what the person does in Shortcuts, for each iOS (docs/research/style-per-app.md). Only words and
// rules here, so that tests reach them; the pictures are in AppStylesGuideArt.swift, the floating window in
// AppStylesGuideWindow.swift and AppStylesGuidePlayer.swift.

enum AppStylesGuide {
    /// The iCloud link to our ready-made shortcut (iOS 27 and later): the trigger "App", opened or closed, with Aere already
    /// chosen, then Get Current App and Use Style for App. Nil until it exists: then everyone gets the steps by hand.
    /// Once it is set, only a copy with our own bundle ID may offer it: the shortcut names our app, not a renamed (sideloaded) one.
    static let readyMadeLink: URL? = nil
    /// The ready-made shortcut's name, exactly: "Change Apps" opens it by that name.
    static let readyMadeName = "Aere Styles"
    /// False turns the floating window off, in case App Review refuses it: the steps then only play on the page, and the button
    /// opens Shortcuts at once.
    static let usesFloatingWindow = true

    // MARK: Which way

    enum Way: CaseIterable {
        /// iOS 27: adding our shortcut brings its trigger along, switched off.
        case readyMade
        /// iOS 27 without the link: a trigger is part of a shortcut.
        case shortcutByHand
        /// iOS 18.2 to 26: the Automation tab.
        case automationTab
        /// Before iOS 18.2 there is no Get Current App.
        case tooOld
    }

    static func way(on version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                    link: URL? = readyMadeLink) -> Way {
        switch (version.majorVersion, version.minorVersion) {
        case (27..., _): return link == nil ? .shortcutByHand : .readyMade
        case (19..., _), (18, 2...): return .automationTab
        default: return .tooOld
        }
    }

    /// What the button opens; nil: there is nothing to set up.
    static func destination(for way: Way, link: URL? = readyMadeLink) -> URL? {
        switch way {
        case .readyMade: return link
        case .shortcutByHand, .automationTab: return shortcutsApp
        case .tooOld: return nil
        }
    }

    /// "Change Apps". What the person made by hand has a name we don't know, so then only the Shortcuts app opens.
    static func changeAppsDestination(readyMade: Bool) -> URL {
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = "open-shortcut"
        parts.queryItems = [URLQueryItem(name: "name", value: readyMadeName)]
        return readyMade ? parts.url ?? shortcutsApp : shortcutsApp
    }

    private static let shortcutsApp = URL(string: "shortcuts://")!

    // MARK: The steps

    struct Step: Equatable {
        /// The line below the picture, and what VoiceOver reads.
        var text: String
        var picture: Picture
    }

    /// What a step shows. The words are the ones on the person's screen.
    enum Picture: Equatable {
        /// A shortcut with its button at the bottom.
        case button(String)
        /// A shortcut's >, then the switch behind it.
        case openAndSwitch(String)
        /// The + of a page: at the top with what to choose then, or at the bottom.
        case plus(page: String, choose: String?)
        /// A list with the one to tap.
        case choose([String], tap: Int)
        /// Apps to tick in a list.
        case apps
        /// The trigger as Shortcuts writes it, "When Aere + is Opened or Closed": the + is ringed, the last words too or not.
        case when(String, ringsLast: Bool)
        case ticks([String])
        /// The shortcut's actions so far; the last one is new, with this in its field.
        case actions([String], field: String?)
    }

    /// The one place for every word of the setup. Labels in Shortcuts differ between iOS versions: correct them here.
    static func steps(for way: Way) -> [Step] {
        switch way {
        case .readyMade:
            return [
                Step(text: "Tap Add Shortcut", picture: .button("Add Shortcut")),
                Step(text: "Tap > and turn on Enabled", picture: .openAndSwitch("Enabled")),
                Step(text: "Tap + and pick your apps", picture: .when("Opened or Closed", ringsLast: false)),
            ]
        case .shortcutByHand:
            return [
                Step(text: "Tap + to make a new shortcut", picture: .plus(page: "Shortcuts", choose: nil)),
                Step(text: "Tap Edit, then Automation, then App", picture: .choose(["Edit", "Automation", "App"], tap: 2)),
                Step(text: "Add Aere and your apps with +, Opened or Closed",
                     picture: .when("Opened or Closed", ringsLast: true)),
                Step(text: "Add Get Current App", picture: .actions(["Get Current App"], field: nil)),
                Step(text: "Add Use Style for App", picture: .actions(["Get Current App", "Use Style for App"], field: nil)),
            ]
        case .automationTab:
            return [
                Step(text: "In Automation, tap + and choose App", picture: .plus(page: "Automation", choose: "App")),
                Step(text: "Pick your apps, and Aere too", picture: .apps),
                Step(text: "Tick Is Opened, Is Closed and Run Immediately",
                     picture: .ticks(["Is Opened", "Is Closed", "Run Immediately"])),
                Step(text: "Make a new blank automation and add Get Current App",
                     picture: .actions(["Get Current App"], field: nil)),
                Step(text: "Add Use Style for App, with Current App in it",
                     picture: .actions(["Get Current App", "Use Style for App"], field: "Current App")),
            ]
        case .tooOld:
            return []
        }
    }
}

// MARK: - Going through the steps

/// Where the pictures are: they go on by themselves and start again after the last. We can't see what the person has done, so
/// this is only a film with a pause and two skip buttons.
struct AppStylesGuideFilm: Equatable {
    static let stepSeconds: Double = 4

    let count: Int
    /// Seconds from the start of the first step; always less than `length`.
    private(set) var position: Double = 0
    var isPaused = false

    init(count: Int) { self.count = max(1, count) }

    var length: Double { Double(count) * Self.stepSeconds }
    /// The length iOS is told. The window's clock must stay inside it, and runs on until we notice the end.
    var reportedLength: Double { length + 1 }
    var step: Int { min(count - 1, Int(position / Self.stepSeconds)) }
    var secondsInStep: Double { position - Double(step) * Self.stepSeconds }

    /// Time went by. True when it started again from the first step.
    @discardableResult
    mutating func advance(by seconds: Double) -> Bool {
        guard !isPaused, seconds > 0 else { return false }
        let next = position + seconds
        position = next.truncatingRemainder(dividingBy: length)
        return next >= length
    }

    /// To the start of the next or the previous step, round the ends. iOS's buttons say 10 or 15 seconds; we always go one step.
    mutating func skip(forward: Bool) {
        position = Double((step + (forward ? 1 : count - 1)) % count) * Self.stepSeconds
    }
}
