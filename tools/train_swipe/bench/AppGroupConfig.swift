import Foundation

/// What the keyboard's sources ask of the app's shared settings here (Shared/KeyboardLanguages.swift, SwipeNetwork).
enum AppGroupConfig {
    static let defaults = UserDefaults.standard
    static func appendLog(_ source: String, _ message: String) { print(source, message) }
}
