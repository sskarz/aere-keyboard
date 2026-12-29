import Foundation

// A cleanup style per app (docs/research/style-per-app.md). iOS doesn't tell a keyboard which app it is in, so the person's own
// Shortcuts automation does: it runs the app's "Use Style for App" action (Aere/UseStyleForAppIntent.swift) when an app
// opens or closes. Names and styles stay in the App Group, and are never logged or sent anywhere.

/// An app the automation named, or the person added.
public struct AppStyleEntry: Codable, Equatable, Identifiable {
    public var name: String
    /// "asSaid", a `DictationCleanupStyle`, or nil for the usual style (`DictationStyleChoice.stored`).
    public var style: String?
    /// When the automation last named it: with too many apps, the ones without a style that weren't used longest go.
    public var lastSeen: Date

    public var id: String { name.lowercased() }
}

public struct AppStyleStore {
    public static let mostApps = 60
    public static let longestName = 60
    /// A missed automation (iOS skips one now and then) must not leave an app's style on for good.
    public static let currentAppLifetime: TimeInterval = 2 * 60 * 60

    private enum Name {
        static let apps = "appStyles.apps"
        static let current = "appStyles.currentApp"
        static let currentSince = "appStyles.currentAppSince"
    }

    public let defaults: UserDefaults

    public init(defaults: UserDefaults = AppGroupConfig.defaults) { self.defaults = defaults }

    /// By name, for the app's page.
    public var apps: [AppStyleEntry] {
        guard let data = defaults.data(forKey: Name.apps) else { return [] }
        return (try? JSONDecoder().decode([AppStyleEntry].self, from: data)) ?? []
    }

    private func save(_ apps: [AppStyleEntry]) {
        var kept = apps
        if kept.count > Self.mostApps {
            // Those with a style last, then the newest: the front goes.
            let order = kept.sorted { ($0.style != nil ? 1 : 0, $0.lastSeen) < ($1.style != nil ? 1 : 0, $1.lastSeen) }
            let dropped = Set(order.prefix(kept.count - Self.mostApps).map(\.id))
            kept.removeAll { dropped.contains($0.id) }
        }
        kept.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        defaults.set(try? JSONEncoder().encode(kept), forKey: Name.apps)
    }

    /// One line, without the spaces around it, not too long; nil when nothing is left.
    public static func cleanedName(_ name: String?) -> String? {
        let line = (name ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        guard let line else { return nil }
        return String(line.prefix(longestName)).trimmingCharacters(in: .whitespaces)
    }

    public func entry(for name: String) -> AppStyleEntry? {
        apps.first { $0.id == name.lowercased() }
    }

    // MARK: The current app

    /// The automation says which app is open now; nil or nothing: none (the Home Screen). In Incognito the list stays as it is,
    /// and an app that isn't on it counts as none.
    public func noteCurrentApp(_ name: String?, isIncognito: Bool, now: Date = Date()) {
        guard let name = Self.cleanedName(name), !isIncognito || entry(for: name) != nil else { return forgetCurrentApp() }
        if !isIncognito {
            var apps = apps
            if let index = apps.firstIndex(where: { $0.id == name.lowercased() }) {
                apps[index].lastSeen = now
            } else {
                apps.append(AppStyleEntry(name: name, style: nil, lastSeen: now))
            }
            save(apps)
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
        guard let name = Self.cleanedName(name) else { return }
        var apps = apps
        if let index = apps.firstIndex(where: { $0.id == name.lowercased() }) {
            apps[index].style = style
        } else {
            apps.append(AppStyleEntry(name: name, style: style, lastSeen: now))
        }
        save(apps)
    }

    public func remove(_ name: String) {
        save(apps.filter { $0.id != name.lowercased() })
        if defaults.string(forKey: Name.current)?.lowercased() == name.lowercased() { forgetCurrentApp() }
    }
}
