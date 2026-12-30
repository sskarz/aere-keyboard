import Foundation
import Security

// Dictation cleanup with the person's own API key (docs/research/own-key-cleanup.md): who can do it, what the person
// agreed to, where the key is, and how the last requests went. The app sets it up; the keyboard and the app's own
// dictation only read it. The requests are in AereKeyboard/OwnKeyCleaner.swift.
//
// Off unless the person turns a provider on. Nothing here opens the Keychain or the network by itself.

// MARK: - Providers

/// Who may tidy a dictation instead of this iPhone. The addresses are fixed here, https only.
public enum CleanupProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case groq, cerebras, openRouter

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .groq: return "Groq"
        case .cerebras: return "Cerebras"
        case .openRouter: return "OpenRouter"
        }
    }

    private var base: String {
        switch self {
        case .groq: return "https://api.groq.com/openai/v1/"
        case .cerebras: return "https://api.cerebras.ai/v1/"
        case .openRouter: return "https://openrouter.ai/api/v1/"
        }
    }

    public var chatURL: URL { URL(string: base + "chat/completions")! }
    public var modelsURL: URL { URL(string: base + "models")! }
    /// Answers 200 only for a key that works. OpenRouter's list of models is public, so it has its own address.
    public var keyCheckURL: URL { self == .openRouter ? URL(string: base + "key")! : modelsURL }

    /// Used until the person picks another. Checked against the providers' docs on 2026-12-29.
    public var defaultModel: String {
        switch self {
        case .groq, .openRouter: return "openai/gpt-oss-120b"
        case .cerebras: return "qwen-3.8-27b"
        }
    }

    /// Where the person makes a key, and what the provider says it does with text.
    public var keyPageURL: URL {
        switch self {
        case .groq: return URL(string: "https://console.groq.com/keys")!
        case .cerebras: return URL(string: "https://cloud.cerebras.ai")!
        case .openRouter: return URL(string: "https://openrouter.ai/keys")!
        }
    }

    public var privacyURL: URL {
        switch self {
        case .groq: return URL(string: "https://groq.com/privacy-policy")!
        case .cerebras: return URL(string: "https://www.cerebras.ai/privacy-policy")!
        case .openRouter: return URL(string: "https://openrouter.ai/privacy")!
        }
    }
}

// MARK: - What the person set up

/// The provider in use, read again for every request: turning it off counts from the next one.
public struct OwnKeyConfiguration: Equatable, Sendable {
    public var provider: CleanupProvider
    public var model: String
    /// Grows with every change in the app (key, model, provider), so an old failure stops counting.
    public var revision: Int
}

public struct OwnKeySettings {
    /// What the person agreed to on the provider's page. Raise it when the page says something new about what is sent:
    /// nothing goes out until they turn it on again.
    public static let consentVersion = 1

    private enum Name {
        static let provider = "ownKey.provider"
        static let consent = "ownKey.consentVersion"
        static let revision = "ownKey.revision"
        static let model = "ownKey.model."
        static let health = "ownKey.health"
        static let plainModels = "ownKey.modelsWithoutReasoningOptions"
        static let installed = "ownKey.installSeen"
    }

    public let defaults: UserDefaults

    public init(defaults: UserDefaults = AppGroupConfig.defaults) { self.defaults = defaults }

    /// Nil: cleanup stays on this iPhone (never set up, turned off, or agreed to an older text).
    public var active: OwnKeyConfiguration? {
        guard let provider = defaults.string(forKey: Name.provider).flatMap(CleanupProvider.init(rawValue:)),
              defaults.integer(forKey: Name.consent) == Self.consentVersion else { return nil }
        return OwnKeyConfiguration(provider: provider, model: model(for: provider), revision: revision)
    }

    public var revision: Int { defaults.integer(forKey: Name.revision) }

    private func changed() {
        defaults.set(revision &+ 1, forKey: Name.revision)
        defaults.removeObject(forKey: Name.health)
    }

    /// The person tapped Turn On and the key works: this is the consent.
    public func turnOn(_ provider: CleanupProvider) {
        defaults.set(provider.rawValue, forKey: Name.provider)
        defaults.set(Self.consentVersion, forKey: Name.consent)
        changed()
    }

    public func turnOff() {
        defaults.removeObject(forKey: Name.provider)
        defaults.removeObject(forKey: Name.consent)
        changed()
    }

    /// The key was replaced or removed. Without a key the provider is off.
    public func keyChanged(for provider: CleanupProvider, removed: Bool) {
        if removed, defaults.string(forKey: Name.provider) == provider.rawValue { turnOff() } else { changed() }
    }

    // MARK: Model

    public func model(for provider: CleanupProvider) -> String {
        defaults.string(forKey: Name.model + provider.rawValue) ?? provider.defaultModel
    }

    /// Nil goes back to the default, also when a later version of the app has another one.
    public func setModel(_ model: String?, for provider: CleanupProvider) {
        let name = Name.model + provider.rawValue
        if let model, model != provider.defaultModel { defaults.set(model, forKey: name) } else { defaults.removeObject(forKey: name) }
        changed()
    }

    /// Models that turned down the reasoning options (a 400) and answered without them.
    public func skipsReasoningOptions(_ configuration: OwnKeyConfiguration) -> Bool {
        (defaults.stringArray(forKey: Name.plainModels) ?? []).contains(Self.plainName(configuration))
    }

    public func rememberSkipsReasoningOptions(_ configuration: OwnKeyConfiguration) {
        var models = defaults.stringArray(forKey: Name.plainModels) ?? []
        guard !models.contains(Self.plainName(configuration)) else { return }
        models.append(Self.plainName(configuration))
        defaults.set(Array(models.suffix(20)), forKey: Name.plainModels)
    }

    private static func plainName(_ configuration: OwnKeyConfiguration) -> String {
        configuration.provider.rawValue + "|" + configuration.model
    }

    // MARK: How it went

    /// How the last requests went, for the settings as they are now.
    public var health: OwnKeyHealth {
        guard let data = defaults.data(forKey: Name.health),
              let health = try? JSONDecoder().decode(OwnKeyHealth.self, from: data),
              health.revision == revision else { return OwnKeyHealth(revision: revision) }
        return health
    }

    public func note(_ outcome: OwnKeyOutcome, for configuration: OwnKeyConfiguration, now: Date = Date()) {
        // The person changed something while the request was out: it says nothing about the new settings.
        guard configuration.revision == revision else { return }
        let before = health
        let after = before.after(outcome, now: now)
        guard after != before, let data = try? JSONEncoder().encode(after) else { return }
        defaults.set(data, forKey: Name.health)
    }

    // MARK: Keys left by an earlier install

    /// iOS keeps Keychain items when an app is deleted, but not its App Group. No mark there means a new install, so a
    /// key still in the Keychain is from an earlier one and goes. The app calls this when it comes to the front:
    /// `isUnlocked` is false before the first unlock, when the App Group reads as empty although it isn't.
    public func removeKeysOfAnEarlierInstall(from store: OwnKeyStoring, isUnlocked: Bool) {
        guard isUnlocked, !defaults.bool(forKey: Name.installed) else { return }
        for provider in CleanupProvider.allCases {
            guard (try? store.removeKey(for: provider)) != nil else { return } // again next time
        }
        markInstalled()
    }

    /// Also before a key is saved, so that it can't be taken for an old one.
    public func markInstalled() { defaults.set(true, forKey: Name.installed) }
}

// MARK: - Outcomes and pauses

public enum OwnKeyOutcome: Equatable, Sendable {
    case answered
    /// No key on this iPhone (a restored backup has the settings without it).
    case noKey
    /// The Keychain turned the keyboard away: an Aere signed with another account may share no group with it.
    case keyUnreadable
    case keyRefused
    case noCredit
    case limitReached(retryAfter: TimeInterval?)
    case modelGone
    /// The provider doesn't take the request, or not this text (OpenRouter's 403).
    case requestRefused
    /// Offline, no DNS, TLS, a dropped connection, a timeout, or the provider's own error (5xx).
    case unreachable
    /// An answer that can't be used: cut off, empty, too big, not what a provider sends, or not the person's words tidied.
    case unusable
}

/// How the last requests went: whether to ask at all, so that a dictation doesn't wait for nothing, and what the app says.
public struct OwnKeyHealth: Codable, Equatable, Sendable {
    public enum Problem: String, Codable, Sendable {
        case noKey, keyUnreadable, keyRefused, noCredit, limitReached, modelGone, requestRefused, unreachable, unusable
    }

    public var revision: Int
    public var problem: Problem?
    /// Until the person changes something in the app.
    public var isStopped = false
    public var pausedUntil: Date?
    /// Dictations in a row that waited for an answer nobody could use, or for none.
    public var failedInARow = 0

    public init(revision: Int) { self.revision = revision }

    public static let shortPause: TimeInterval = 60
    public static let creditPause: TimeInterval = 10 * 60
    public static let longestPause: TimeInterval = 60 * 60

    public func mayAsk(now: Date = Date()) -> Bool {
        guard !isStopped else { return false }
        guard let pausedUntil else { return true }
        // Further off than any pause: the clock was moved.
        return now >= pausedUntil || pausedUntil.timeIntervalSince(now) > Self.longestPause
    }

    public func after(_ outcome: OwnKeyOutcome, now: Date) -> OwnKeyHealth {
        var next = OwnKeyHealth(revision: revision)
        func pause(_ seconds: TimeInterval) { next.pausedUntil = now.addingTimeInterval(min(seconds, Self.longestPause)) }
        /// Once can happen to any provider.
        func pauseAfterTwoInARow() {
            next.failedInARow = failedInARow + 1
            if next.failedInARow >= 2 { pause(Self.shortPause) }
        }
        switch outcome {
        case .answered:
            break
        case .noKey:
            next.problem = .noKey
            next.isStopped = true
        case .keyUnreadable:
            next.problem = .keyUnreadable
            pause(Self.creditPause)
        case .keyRefused:
            next.problem = .keyRefused
            next.isStopped = true
        case .noCredit:
            next.problem = .noCredit
            pause(Self.creditPause)
        case .limitReached(let retryAfter):
            next.problem = .limitReached
            pause(max(1, retryAfter ?? Self.shortPause))
        case .modelGone:
            next.problem = .modelGone
            pause(Self.longestPause)
        case .requestRefused:
            next.problem = .requestRefused
            pause(Self.shortPause)
        case .unreachable:
            next.problem = .unreachable
            pauseAfterTwoInARow()
        case .unusable:
            next.problem = .unusable
            pauseAfterTwoInARow()
        }
        return next
    }
}

extension OwnKeyHealth.Problem {
    /// The app's cleanup page, in plain words. Never the provider's own text: it may repeat what was sent.
    public func message(for provider: CleanupProvider) -> String {
        switch self {
        case .noKey: return "There's no \(provider.title) key on this iPhone. Add it again."
        case .keyUnreadable: return "The keyboard can't read your \(provider.title) key, so your iPhone does the cleanup."
        case .keyRefused: return "\(provider.title) refused your key. Replace it to go on."
        case .noCredit: return "Your \(provider.title) account has no credit left."
        case .limitReached: return "You reached \(provider.title)'s limit. Aere asks again later."
        case .modelGone: return "\(provider.title) doesn't offer this model to you. Pick another one."
        case .requestRefused: return "\(provider.title) turned down the last request. If this goes on, pick another model."
        case .unreachable: return "\(provider.title) couldn't be reached last time."
        case .unusable: return "\(provider.title)'s last answer couldn't be used. If this goes on, pick another model."
        }
    }
}

// MARK: - The key

public enum OwnKeyStoreError: Error, Equatable {
    /// The iPhone is locked: the key can't be read now.
    case locked
    case failed(OSStatus)
}

/// One key per provider. Behind a protocol so that tests never touch the Keychain.
public protocol OwnKeyStoring: Sendable {
    func key(for provider: CleanupProvider) throws -> String?
    func save(_ key: String, for provider: CleanupProvider) throws
    /// No key there is fine.
    func removeKey(for provider: CleanupProvider) throws
}

/// The iOS Keychain, shared by the app and the keyboard through the App Group (an app group is also a keychain access group,
/// without another entitlement). Only while the iPhone is unlocked, only on this iPhone, never in iCloud Keychain.
/// Every call names the group: without it a key would land in the app's own group, where the keyboard can't see it. When the
/// group can't be used the call fails, and there is no other place for a key.
public struct KeychainOwnKeyStore: OwnKeyStoring {
    private static let service = "com.sanskarthapa.aere.cleanup-key"

    public init() {}

    private func item(_ provider: CleanupProvider) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: Self.service,
         kSecAttrAccount: provider.rawValue,
         kSecAttrAccessGroup: AppGroupConfig.suiteName,
         kSecAttrSynchronizable: false]
    }

    public func key(for provider: CleanupProvider) throws -> String? {
        var query = item(provider)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        switch status {
        case errSecSuccess: return (found as? Data).flatMap { String(data: $0, encoding: .utf8) }
        case errSecItemNotFound: return nil
        case errSecInteractionNotAllowed: throw OwnKeyStoreError.locked
        default: throw OwnKeyStoreError.failed(status)
        }
    }

    public func save(_ key: String, for provider: CleanupProvider) throws {
        let values: [CFString: Any] = [kSecValueData: Data(key.utf8),
                                       kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(item(provider) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item(provider).merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw OwnKeyStoreError.failed(status) }
    }

    public func removeKey(for provider: CleanupProvider) throws {
        let status = SecItemDelete(item(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw OwnKeyStoreError.failed(status) }
    }
}

public enum OwnKeyText {
    /// The pasted key without the spaces and line breaks around it, or nil when it can't be a key. It goes into a
    /// request header, so only visible ASCII is taken: a line break in the middle would start another header.
    public static func cleaned(_ pasted: String) -> String? {
        let key = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...512).contains(key.utf8.count), key.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
        return key
    }
}
