import Foundation

// A cleanup style per app (docs/research/style-per-app.md). iOS doesn't tell a keyboard which app it is in, so the person's own
// Shortcuts automation does: it runs the app's "Use Style for App" action (Aere/UseStyleForAppIntent.swift) when an app
// opens or closes. Names and styles stay in the App Group, and are never logged or sent anywhere.

/// An app the automation named.
public struct AppStyleEntry: Equatable, Identifiable {
    public var name: String
    /// "asSaid", a `DictationCleanupStyle`, or nil for the usual style (`DictationStyleChoice.stored`).
    public var style: String?
    /// When the automation last named it.
    public var lastSeen: Date

    public var id: String { name.lowercased() }
}

public struct AppStyleStore {
    public static let mostApps = 60
    public static let longestName = 60
    /// A missed automation (iOS skips one now and then) must not leave an app's style on for good.
    public static let currentAppLifetime: TimeInterval = 2 * 60 * 60
    /// Aere's own name on the Home Screen. It is one of the automation's apps, so that coming back from the setup runs the
    /// action, but nobody dictates into it: it is never on the list and counts as no app.
    public static let ownName = "Aere"

    /// Every app has two keys of its own, because two processes write: the automation's action (what it named, and when) and
    /// the keyboard's tray or the app's page (the style). Neither ever writes the other's key back, so no pick gets lost.
    private enum Name {
        static let seen = "appStyles.seen."
        static let style = "appStyles.style."
        static let current = "appStyles.currentApp"
        static let currentSince = "appStyles.currentAppSince"
        static let lastRun = "appStyles.lastRun"
        static let readyMade = "appStyles.readyMadeShortcut"
    }

    private enum Field {
        static let name = "name"
        static let date = "date"
        static let style = "style"
    }

    public let defaults: UserDefaults

    public init(defaults: UserDefaults = AppGroupConfig.defaults) { self.defaults = defaults }

    /// By name, for the app's page. Reads all the settings: the keyboard only asks for one app (`entry`).
    public var apps: [AppStyleEntry] {
        let ids = defaults.dictionaryRepresentation().keys.compactMap { key in
            [Name.seen, Name.style].first { key.hasPrefix($0) }.map { String(key.dropFirst($0.count)) }
        }
        return Set(ids).compactMap(entry).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func entry(for name: String) -> AppStyleEntry? {
        guard !Self.isOwn(name) else { return nil }
        let id = name.lowercased()
        let seen = defaults.dictionary(forKey: Name.seen + id)
        let picked = defaults.dictionary(forKey: Name.style + id)
        guard let name = (picked?[Field.name] ?? seen?[Field.name]) as? String else { return nil }
        return AppStyleEntry(name: name, style: picked?[Field.style] as? String, lastSeen: seen?[Field.date] as? Date ?? .distantPast)
    }

    private func noteSeen(_ name: String, at date: Date) {
        defaults.set([Field.name: name, Field.date: date], forKey: Name.seen + name.lowercased())
    }

    /// With too many apps, those without a style go, the ones not used longest first. A style is the person's: it stays.
    private func dropOldest() {
        let apps = apps
        guard apps.count > Self.mostApps else { return }
        for app in apps.filter({ $0.style == nil }).sorted(by: { $0.lastSeen < $1.lastSeen }).prefix(apps.count - Self.mostApps) {
            defaults.removeObject(forKey: Name.seen + app.id)
        }
    }

    /// One line, without the spaces around it, not too long; nil when nothing is left.
    public static func cleanedName(_ name: String?) -> String? {
        let line = (name ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        guard let line else { return nil }
        return String(line.prefix(longestName)).trimmingCharacters(in: .whitespaces)
    }

    static func isOwn(_ name: String) -> Bool { cleanedName(name)?.lowercased() == ownName.lowercased() }

    // MARK: The setup

    /// When the action last ran, whatever app it named. Nil: never, so the automation isn't set up.
    public var lastRun: Date? { defaults.object(forKey: Name.lastRun) as? Date }

    /// It ran once, by the automation or by hand. More can't be known: iOS doesn't say whether an automation still exists or is switched on.
    public var isOn: Bool { lastRun != nil }

    /// `app`: what the action was given. A run in the Shortcuts app itself is the person trying it out there, not the automation:
    /// it doesn't count, and this is false. Only by its English name, so elsewhere such a run still counts.
    @discardableResult
    public func noteRun(app: String?, now: Date = Date()) -> Bool {
        guard Self.cleanedName(app)?.lowercased() != "shortcuts" else { return false }
        defaults.set(now, forKey: Name.lastRun)
        return true
    }

    /// The person was sent to the ready-made shortcut, so it can be opened by its name later.
    public var usesReadyMadeShortcut: Bool { defaults.bool(forKey: Name.readyMade) }

    public func noteSetup(readyMade: Bool) { defaults.set(readyMade, forKey: Name.readyMade) }

    // MARK: The current app

    /// The automation says which app is open now; nil or nothing: none (the Home Screen), and so does Aere itself. In Incognito
    /// the list stays as it is, and an app that isn't on it counts as none.
    public func noteCurrentApp(_ name: String?, isIncognito: Bool, now: Date = Date()) {
        guard let name = Self.cleanedName(name), !Self.isOwn(name), !isIncognito || entry(for: name) != nil else {
            return forgetCurrentApp()
        }
        if !isIncognito {
            noteSeen(entry(for: name)?.name ?? name, at: now)
            dropOldest()
        }
        defaults.set(name, forKey: Name.current)
        defaults.set(now, forKey: Name.currentSince)
    }

    public func forgetCurrentApp() {
        defaults.removeObject(forKey: Name.current)
        defaults.removeObject(forKey: Name.currentSince)
    }

    /// Nil when the automation isn't set up, named none, or was too long ago.
    public func currentApp(now: Date = Date()) -> String? {
        guard let name = defaults.string(forKey: Name.current),
              let since = defaults.object(forKey: Name.currentSince) as? Date else { return nil }
        let age = now.timeIntervalSince(since)
        return (-60...Self.currentAppLifetime).contains(age) ? name : nil
    }

    // MARK: Changes by the person

    /// `style` nil: the usual style. Adds the app when it isn't on the list.
    public func setStyle(_ style: String?, for name: String, now: Date = Date()) {
        guard let name = Self.cleanedName(name), !Self.isOwn(name) else { return }
        let known = entry(for: name)
        if known == nil { noteSeen(name, at: now) }
        if let style {
            defaults.set([Field.name: known?.name ?? name, Field.style: style], forKey: Name.style + name.lowercased())
        } else {
            defaults.removeObject(forKey: Name.style + name.lowercased())
        }
    }

    public func remove(_ name: String) {
        defaults.removeObject(forKey: Name.seen + name.lowercased())
        defaults.removeObject(forKey: Name.style + name.lowercased())
        if defaults.string(forKey: Name.current)?.lowercased() == name.lowercased() { forgetCurrentApp() }
    }
}
