import Foundation

/// One "the keyboard appeared" report: when, and whether it had Full Access at the time.
public struct KeyboardHeartbeat: Equatable {
    public var date: Date
    public var hasFullAccess: Bool

    public init(date: Date, hasFullAccess: Bool) {
        self.date = date
        self.hasFullAccess = hasFullAccess
    }

    /// The more recent of two reports. The app merges the shared-container heartbeat (only written with
    /// Full Access) with the reports it heard over Darwin notifications (which also arrive without it).
    public static func latest(_ a: KeyboardHeartbeat?, _ b: KeyboardHeartbeat?) -> KeyboardHeartbeat? {
        switch (a, b) {
        case let (a?, b?): return a.date >= b.date ? a : b
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }
}

/// Microphone / speech-recognition authorization, reduced to what the UI needs.
public enum PermissionState: Equatable {
    case notDetermined
    case denied
    case granted
}

/// What the app tells the user about setup. Uses public APIs only: the keyboard can't be detected
/// until it has appeared at least once, so "added but never opened" reads as `notDetected`.
public enum KeyboardSetupStatus: Equatable {
    case notDetected
    case addedNoFullAccess
    case permissionsMissing
    case ready(lastUsed: Date)

    public static func resolve(
        heartbeat: KeyboardHeartbeat?,
        microphone: PermissionState,
        speechRecognition: PermissionState
    ) -> KeyboardSetupStatus {
        guard let heartbeat else { return .notDetected }
        guard heartbeat.hasFullAccess else { return .addedNoFullAccess }
        guard microphone == .granted, speechRecognition == .granted else { return .permissionsMissing }
        return .ready(lastUsed: heartbeat.date)
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// Darwin notifications the keyboard posts from `viewWillAppear`. They carry no payload and cross the
/// process boundary without the shared container, so the app hears them even without Full Access.
public enum KeyboardDarwinEvent: String, CaseIterable {
    case appearedWithFullAccess = "com.sanskarthapa.aere.keyboard.appeared.full"
    case appearedLimited = "com.sanskarthapa.aere.keyboard.appeared.limited"

    public init(hasFullAccess: Bool) {
        self = hasFullAccess ? .appearedWithFullAccess : .appearedLimited
    }

    public var hasFullAccess: Bool { self == .appearedWithFullAccess }

    public func post() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(rawValue as CFString),
            nil,
            nil,
            true
        )
    }
}

/// Observes Darwin notifications by name until deallocated. The handler runs on the main queue.
public final class DarwinNotificationObserver {
    private let names: [String]
    private let handler: (String) -> Void

    public init(names: [String], handler: @escaping (String) -> Void) {
        self.names = names
        self.handler = handler
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        for name in names {
            CFNotificationCenterAddObserver(
                center,
                observer,
                { _, observer, name, _, _ in
                    guard let observer, let name else { return }
                    // Registered and removed on the main thread, so the observer is alive here; the
                    // closure below holds a strong reference until it runs.
                    let target = Unmanaged<DarwinNotificationObserver>.fromOpaque(observer).takeUnretainedValue()
                    let value = name.rawValue as String
                    if Thread.isMainThread {
                        target.handler(value)
                    } else {
                        DispatchQueue.main.async { target.handler(value) }
                    }
                },
                name as CFString,
                nil,
                .deliverImmediately
            )
        }
    }

    deinit {
        CFNotificationCenterRemoveEveryObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque()
        )
    }
}
