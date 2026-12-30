import AVFAudio
import XCTest

// Dictation cleanup with the person's own API key (docs/research/own-key-cleanup.md): what is sent and to whom, when nothing
// is sent, every failure and who tidies the text then, the pauses, the connection's limits, and the key.
// Nothing here reaches the network or the Keychain: a `URLProtocol` answers, and `FakeKeyStore` keeps the keys.

// MARK: - Fakes

private let testKey = "test-key-0123456789"

private final class FakeKeyStore: OwnKeyStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CleanupProvider: String]
    private var readThreads: [Bool] = []
    var readError: OwnKeyStoreError?
    var saveError: OwnKeyStoreError?
    var removeError: OwnKeyStoreError?

    init(_ stored: [CleanupProvider: String] = [:]) { self.stored = stored }

    var keys: [CleanupProvider: String] { lock.withLock { stored } }
    /// For every read: was it on the main thread?
    var readsOnMain: [Bool] { lock.withLock { readThreads } }

    func key(for provider: CleanupProvider) throws -> String? {
        lock.withLock { readThreads.append(Thread.isMainThread) }
        if let readError { throw readError }
        return lock.withLock { stored[provider] }
    }

    func save(_ key: String, for provider: CleanupProvider) throws {
        if let saveError { throw saveError }
        lock.withLock { stored[provider] = key }
    }

    func removeKey(for provider: CleanupProvider) throws {
        if let removeError { throw removeError }
        lock.withLock { stored[provider] = nil }
    }
}

/// Answers for a provider, one after the other, and keeps the requests.
private final class FakeProvider: @unchecked Sendable {
    enum Answer {
        case text(String)
        case reply(Int, String, retryAfter: String? = nil)
        case error(Error)
        /// Answers after a while, unless it is cancelled.
        case slow(TimeInterval, String)
    }

    private let lock = NSLock()
    private var answers: [Answer]
    private var seen: [URLRequest] = []
    /// Runs when a request arrives, before its answer.
    var onArrival: (@Sendable () async -> Void)?

    init(_ answers: [Answer]) { self.answers = answers }

    var requests: [URLRequest] { lock.withLock { seen } }
    var bodies: [[String: Any]] {
        requests.map { ((try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data())) as? [String: Any]) ?? [:] }
    }

    static func chat(_ text: String, finish: String = "stop") -> String {
        let object: [String: Any] = ["choices": [["message": ["role": "assistant", "content": text], "finish_reason": finish] as [String: Any]]]
        return String(decoding: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), as: UTF8.self)
    }

    func send(_ request: URLRequest, _ limit: TimeInterval) async throws -> OwnKeyReply {
        let answer = lock.withLock { () -> Answer in
            seen.append(request)
            return answers.count > 1 ? answers.removeFirst() : answers[0]
        }
        await onArrival?()
        switch answer {
        case .text(let text): return OwnKeyReply(status: 200, retryAfter: nil, data: Data(Self.chat(text).utf8))
        case .reply(let status, let body, let retryAfter): return OwnKeyReply(status: status, retryAfter: retryAfter, data: Data(body.utf8))
        case .error(let error): throw error
        case .slow(let seconds, let text):
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return OwnKeyReply(status: 200, retryAfter: nil, data: Data(Self.chat(text).utf8))
        }
    }
}

private func ownKeyDefaults(_ suite: String) -> UserDefaults {
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

// MARK: - The settings, the consent and the pauses

final class OwnKeySettingsTests: XCTestCase {
    private let suite = "aere.tests.ownKey.settings"
    private var defaults: UserDefaults!
    private var settings: OwnKeySettings!
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    override func setUp() {
        super.setUp()
        defaults = ownKeyDefaults(suite)
        settings = OwnKeySettings(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testOffUntilTurnedOnAndOffAgain() {
        XCTAssertNil(settings.active, "never set up: this iPhone")
        settings.turnOn(.groq)
        XCTAssertEqual(settings.active?.provider, .groq)
        XCTAssertEqual(settings.active?.model, "openai/gpt-oss-120b")
        settings.turnOn(.cerebras)
        XCTAssertEqual(settings.active?.provider, .cerebras, "one at a time")
        settings.turnOff()
        XCTAssertNil(settings.active)
    }

    func testAnOlderConsentDoesNotCount() {
        settings.turnOn(.openRouter)
        defaults.set(OwnKeySettings.consentVersion - 1, forKey: "ownKey.consentVersion")
        XCTAssertNil(settings.active, "the page says something new since: ask again")
        defaults.removeObject(forKey: "ownKey.consentVersion")
        XCTAssertNil(settings.active)
    }

    func testAnUnknownProviderIsOff() {
        settings.turnOn(.groq)
        defaults.set("someoneElse", forKey: "ownKey.provider")
        XCTAssertNil(settings.active)
    }

    func testRemovingTheKeyTurnsOnlyItsProviderOff() {
        settings.turnOn(.groq)
        settings.keyChanged(for: .cerebras, removed: true)
        XCTAssertEqual(settings.active?.provider, .groq)
        settings.keyChanged(for: .groq, removed: true)
        XCTAssertNil(settings.active)
    }

    func testTheDefaultModelIsNotWrittenDown() {
        settings.setModel("some/model", for: .groq)
        XCTAssertEqual(settings.model(for: .groq), "some/model")
        XCTAssertEqual(settings.model(for: .openRouter), CleanupProvider.openRouter.defaultModel)
        settings.setModel(CleanupProvider.groq.defaultModel, for: .groq)
        XCTAssertNil(defaults.string(forKey: "ownKey.model.groq"), "a later default reaches people who never picked one")
    }

    func testEveryAddressIsHTTPS() {
        for provider in CleanupProvider.allCases {
            for url in [provider.chatURL, provider.modelsURL, provider.keyCheckURL, provider.keyPageURL, provider.privacyURL] {
                XCTAssertEqual(url.scheme, "https", "\(url)")
            }
        }
    }

    // MARK: Pauses

    private func health(after outcomes: OwnKeyOutcome...) -> OwnKeyHealth {
        outcomes.reduce(OwnKeyHealth(revision: 0)) { $0.after($1, now: now) }
    }

    private func assertPause(_ health: OwnKeyHealth, _ seconds: TimeInterval, line: UInt = #line) {
        XCTAssertFalse(health.mayAsk(now: now.addingTimeInterval(seconds - 0.5)), line: line)
        XCTAssertTrue(health.mayAsk(now: now.addingTimeInterval(seconds)), line: line)
    }

    func testARefusedOrMissingKeyStopsUntilSomethingChanges() {
        for outcome in [OwnKeyOutcome.keyRefused, .noKey] {
            XCTAssertFalse(health(after: outcome).mayAsk(now: now.addingTimeInterval(30 * 24 * 60 * 60)), "\(outcome)")
        }
        settings.turnOn(.groq)
        settings.note(.keyRefused, for: settings.active!, now: now)
        XCTAssertFalse(settings.health.mayAsk(now: now))
        XCTAssertEqual(settings.health.problem, .keyRefused)
        settings.keyChanged(for: .groq, removed: false)
        XCTAssertTrue(settings.health.mayAsk(now: now))
        XCTAssertNil(settings.health.problem)
    }

    func testTheLimitPausesAsLongAsTheProviderSaysWithinReason() {
        assertPause(health(after: .limitReached(retryAfter: 12)), 12)
        assertPause(health(after: .limitReached(retryAfter: nil)), 60)
        assertPause(health(after: .limitReached(retryAfter: 0)), 1)
        assertPause(health(after: .limitReached(retryAfter: 1_000_000)), 60 * 60)
    }

    func testTwoFailedConnectionsInARowPause() {
        XCTAssertTrue(health(after: .unreachable).mayAsk(now: now))
        assertPause(health(after: .unreachable, .unreachable), 60)
        XCTAssertTrue(health(after: .unreachable, .answered, .unreachable).mayAsk(now: now), "not in a row")
        assertPause(health(after: .unreachable, .unreachable, .unreachable), 60)
    }

    func testTheOtherPauses() {
        assertPause(health(after: .noCredit), 10 * 60)
        assertPause(health(after: .keyUnreadable), 10 * 60)
        assertPause(health(after: .modelGone), 60 * 60)
        assertPause(health(after: .requestRefused), 60)
        XCTAssertTrue(health(after: .unusable).mayAsk(now: now), "once can happen")
        XCTAssertNil(health(after: .unusable, .answered).problem, "it works again: nothing to say")
    }

    func testTwoAnswersInARowNobodyCouldUsePause() {
        assertPause(health(after: .unusable, .unusable), 60)
        assertPause(health(after: .unusable, .unreachable), 60)
        assertPause(health(after: .unreachable, .unusable), 60)
        XCTAssertTrue(health(after: .unusable, .answered, .unusable).mayAsk(now: now), "not in a row")
        XCTAssertEqual(health(after: .unusable, .unusable, .answered), OwnKeyHealth(revision: 0), "a good answer starts afresh")
    }

    func testAClockSetBackDoesNotPauseForDays() {
        let paused = health(after: .noCredit)
        XCTAssertTrue(paused.mayAsk(now: now.addingTimeInterval(-3 * 24 * 60 * 60)))
    }

    func testAFailureFromBeforeAChangeSaysNothingAboutTheNewSettings() {
        settings.turnOn(.groq)
        let old = settings.active!
        settings.setModel("some/model", for: .groq)
        settings.note(.keyRefused, for: old, now: now)
        XCTAssertNil(settings.health.problem)
        XCTAssertTrue(settings.health.mayAsk(now: now))
    }

    func testNoProblemTextRepeatsAProvidersWords() {
        let all: [OwnKeyHealth.Problem] = [.noKey, .keyUnreadable, .keyRefused, .noCredit, .limitReached, .modelGone,
                                           .requestRefused, .unreachable, .unusable]
        for problem in all { XCTAssertTrue(problem.message(for: .groq).contains("Groq"), "\(problem)") }
    }
}

// MARK: - The key

final class OwnKeyStoreTests: XCTestCase {
    private let suite = "aere.tests.ownKey.store"
    private var defaults: UserDefaults!
    private var settings: OwnKeySettings!

    override func setUp() {
        super.setUp()
        defaults = ownKeyDefaults(suite)
        settings = OwnKeySettings(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testAPastedKeyIsTrimmedAndCheckedForWhatCannotGoIntoAHeader() {
        XCTAssertEqual(OwnKeyText.cleaned("  \(testKey)\n"), testKey)
        for bad in ["", "   ", "short", "has a space inside", "line\nbreak-in-the-middle", "line\r\nX-Other: 1", "tab\tinside-it",
                    "null\0inside-it", "nöt-only-ascii", String(repeating: "k", count: 513)] {
            XCTAssertNil(OwnKeyText.cleaned(bad), bad.debugDescription)
        }
    }

    func testANewInstallRemovesTheKeysOfAnEarlierOneOnce() {
        let store = FakeKeyStore([.groq: testKey, .openRouter: testKey])
        settings.removeKeysOfAnEarlierInstall(from: store, isUnlocked: false)
        XCTAssertEqual(store.keys.count, 2, "before the first unlock the App Group only looks empty")
        settings.removeKeysOfAnEarlierInstall(from: store, isUnlocked: true)
        XCTAssertTrue(store.keys.isEmpty)
        try? store.save(testKey, for: .groq)
        settings.removeKeysOfAnEarlierInstall(from: store, isUnlocked: true)
        XCTAssertEqual(store.keys, [.groq: testKey], "this install's own key stays")
    }

    func testAFailedRemovalIsTriedAgain() {
        let store = FakeKeyStore([.groq: testKey])
        store.removeError = .failed(errSecNotAvailable)
        settings.removeKeysOfAnEarlierInstall(from: store, isUnlocked: true)
        store.removeError = nil
        settings.removeKeysOfAnEarlierInstall(from: store, isUnlocked: true)
        XCTAssertTrue(store.keys.isEmpty)
    }

    // MARK: Turn On

    private func setup(_ store: FakeKeyStore, _ result: OwnKeyCheck.Result = .works) -> OwnKeySetup {
        OwnKeySetup(settings: settings, store: store, check: { _, _ in result })
    }

    private func problem(_ setup: OwnKeySetup, pasted: String?) async -> OwnKeySetup.Problem? {
        do {
            try await setup.turnOn(.groq, pasted: pasted)
            return nil
        } catch { return error as? OwnKeySetup.Problem }
    }

    func testTurnOnSavesTheKeyAndTurnsTheProviderOn() async {
        let store = FakeKeyStore()
        let found = await problem(setup(store), pasted: " \(testKey) ")
        XCTAssertNil(found)
        XCTAssertEqual(store.keys, [.groq: testKey])
        XCTAssertEqual(settings.active?.provider, .groq)
        settings.removeKeysOfAnEarlierInstall(from: store, isUnlocked: true)
        XCTAssertEqual(store.keys, [.groq: testKey], "not taken for an old install's key")
    }

    func testAKeyThatDoesNotWorkIsNotKept() async {
        let cases: [(OwnKeyCheck.Result, OwnKeySetup.Problem)] = [(.refused, .refused), (.limited, .limited), (.unreachable, .unreachable)]
        for (result, expected) in cases {
            let store = FakeKeyStore()
            let found = await problem(setup(store, result), pasted: testKey)
            XCTAssertEqual(found, expected)
            XCTAssertTrue(store.keys.isEmpty)
            XCTAssertNil(settings.active)
        }
        let notAKey = await problem(setup(FakeKeyStore()), pasted: "two words")
        XCTAssertEqual(notAKey, .notAKey)
    }

    /// An Aere signed with another account may share no Keychain group: Turn On says so, and the key is nowhere.
    func testWhenTheKeyCannotBeSavedTheProviderStaysOffAndNothingIsStored() async {
        for error in [OwnKeyStoreError.failed(errSecMissingEntitlement), .failed(errSecNotAvailable), .locked] {
            let store = FakeKeyStore()
            store.saveError = error
            let found = await problem(setup(store), pasted: testKey)
            XCTAssertEqual(found, .notSaved)
            XCTAssertNil(settings.active)
            XCTAssertTrue(store.keys.isEmpty)
            let kept = defaults.dictionaryRepresentation().values.map { "\($0)" }.joined(separator: "\n")
            XCTAssertFalse(kept.contains(testKey), "no other place for a key")
        }
        XCTAssertEqual(OwnKeySetup.Problem.notSaved.message(for: .groq), "The key couldn't be saved on this iPhone, so Groq stays off.")
    }

    func testTurningOnAgainUsesTheSavedKey() async {
        let works = await problem(setup(FakeKeyStore([.groq: testKey])), pasted: nil)
        XCTAssertNil(works)
        XCTAssertNotNil(settings.active)
        settings.turnOff()
        let gone = await problem(setup(FakeKeyStore()), pasted: nil)
        XCTAssertEqual(gone, .keyGone)
        XCTAssertNil(settings.active)
    }

    func testLeavingThePageWhileTheKeyIsCheckedTurnsNothingOn() async {
        let store = FakeKeyStore()
        let slow = OwnKeySetup(settings: settings, store: store, check: { _, _ in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return .works
        })
        let task = Task { await self.problem(slow, pasted: testKey) }
        task.cancel()
        let found = await task.value
        XCTAssertEqual(found, .cancelled)
        XCTAssertTrue(store.keys.isEmpty)
        XCTAssertNil(settings.active)
    }
}

// MARK: - The request and the answer

final class OwnKeyRequestTests: XCTestCase {
    private func body(_ provider: CleanupProvider, model: String? = nil, reasoningOptions: Bool = true) -> [String: Any] {
        OwnKeyRequest.body(for: OwnKeyConfiguration(provider: provider, model: model ?? provider.defaultModel, revision: 0),
                           instructions: "Rules", prompt: "<dictation>hello</dictation>", answerTokens: 256, reasoningOptions: reasoningOptions)
    }

    func testEachProvidersBody() throws {
        let groq = body(.groq)
        XCTAssertEqual(groq["model"] as? String, "openai/gpt-oss-120b")
        XCTAssertEqual(groq["reasoning_effort"] as? String, "low")
        XCTAssertEqual(groq["include_reasoning"] as? Bool, false)
        XCTAssertEqual(groq["max_completion_tokens"] as? Int, 256 + OwnKeyRequest.reasoningRoom)
        XCTAssertNil(groq["provider"])

        let cerebras = body(.cerebras)
        XCTAssertEqual(cerebras["model"] as? String, "qwen-3.8-27b")
        XCTAssertEqual(cerebras["reasoning_effort"] as? String, "none")
        XCTAssertNil(cerebras["include_reasoning"], "Cerebras doesn't know it")

        let openRouter = body(.openRouter)
        XCTAssertEqual(openRouter["max_tokens"] as? Int, 256 + OwnKeyRequest.reasoningRoom)
        let reasoning = try XCTUnwrap(openRouter["reasoning"] as? [String: Any])
        XCTAssertEqual(reasoning["effort"] as? String, "low")
        XCTAssertEqual(reasoning["exclude"] as? Bool, true)

        for body in [groq, cerebras, openRouter] {
            XCTAssertEqual(body["messages"] as? [[String: String]], [["role": "system", "content": "Rules"],
                                                                     ["role": "user", "content": "<dictation>hello</dictation>"]])
            XCTAssertNil(body["user"], "nothing about the person")
            XCTAssertNil(body["metadata"])
        }
    }

    func testOpenRouterIsAlwaysToldToKeepNothing() throws {
        for model in [nil, "someone/any-model"] {
            for options in [true, false] {
                let provider = try XCTUnwrap(body(.openRouter, model: model, reasoningOptions: options)["provider"] as? [String: Any])
                XCTAssertEqual(provider["data_collection"] as? String, "deny")
                XCTAssertEqual(provider["zdr"] as? Bool, true)
            }
        }
    }

    func testAModelWeDoNotKnowIsAskedWithoutReasoningOptions() {
        XCTAssertNil(body(.groq, model: "llama-3.3-70b-versatile")["reasoning_effort"])
        XCTAssertNil(body(.groq, model: "openai/gpt-oss-safeguard-20b")["reasoning_effort"])
        XCTAssertNil(body(.cerebras, model: "something-new")["reasoning_effort"])
        XCTAssertNil(body(.groq, reasoningOptions: false)["reasoning_effort"])
        XCTAssertNil(body(.openRouter, reasoningOptions: false)["reasoning"])
    }

    func testTheRequestCarriesTheKeyInOneHeaderAndNothingAboutTheApp() throws {
        let request = try OwnKeyRequest.make(CleanupProvider.groq.chatURL, key: testKey, body: body(.groq))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://api.groq.com/openai/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(testKey)")
        XCTAssertEqual(Set((request.allHTTPHeaderFields ?? [:]).keys), ["Authorization", "Content-Type"])
        XCTAssertFalse(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains(testKey))

        let check = try OwnKeyRequest.make(CleanupProvider.openRouter.keyCheckURL, key: testKey)
        XCTAssertEqual(check.httpMethod, "GET")
        XCTAssertNil(check.httpBody, "checking a key sends no text")
    }

    func testTheTestServerOnlyOnThisMachineAndNeverWithARealKey() throws {
        let name = OwnKeyDebugServer.defaultsKey
        defer { AppGroupConfig.defaults.removeObject(forKey: name) }
        for elsewhere in ["https://example.com", "http://example.com", "http://localhost.example.com", "https://localhost:8766",
                          "http://127.0.0.1:8766", "file:///tmp/x", ""] {
            AppGroupConfig.defaults.set(elsewhere, forKey: name)
            let request = try OwnKeyRequest.make(CleanupProvider.groq.chatURL, key: testKey)
            XCTAssertEqual(request.url, CleanupProvider.groq.chatURL, elsewhere)
        }
        AppGroupConfig.defaults.set("http://localhost:8766", forKey: name)
        let request = try OwnKeyRequest.make(CleanupProvider.groq.chatURL, key: testKey)
        XCTAssertEqual(request.url?.absoluteString, "http://localhost:8766/api.groq.com/openai/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer debug-key")
    }

    // MARK: Answers

    private func read(_ status: Int = 200, _ body: String, retryAfter: String? = nil,
                      from provider: CleanupProvider = .groq) -> Result<String, OwnKeyFailure> {
        OwnKeyAnswer.read(OwnKeyReply(status: status, retryAfter: retryAfter, data: Data(body.utf8)), from: provider)
    }

    private func outcome(_ result: Result<String, OwnKeyFailure>) -> OwnKeyOutcome? {
        if case .failure(let failure) = result { return failure.outcome }
        return nil
    }

    func testAnswers() {
        XCTAssertEqual(try? read(200, FakeProvider.chat(" Hello there. ")).get(), "Hello there.")
        XCTAssertEqual(try? read(200, FakeProvider.chat("<think>Let me see.</think>\nHello.")).get(), "Hello.")
    }

    func testAnswersThatCannotBeUsed() {
        for body in ["", "not json", "{}", #"{"choices":[]}"#, #"{"choices":[{"message":{"content":null}}]}"#,
                     FakeProvider.chat(""), FakeProvider.chat("  \n"), FakeProvider.chat("Hello th", finish: "length"),
                     FakeProvider.chat("Hello", finish: "content_filter"), FakeProvider.chat("<think>never ended")] {
            XCTAssertEqual(outcome(read(200, body)), .unusable, body)
        }
    }

    func testEveryStatus() {
        let cases: [(Int, OwnKeyOutcome)] = [(400, .requestRefused), (401, .keyRefused), (402, .noCredit), (403, .keyRefused),
                                             (404, .modelGone), (408, .unreachable), (413, .requestRefused), (422, .requestRefused),
                                             (429, .limitReached(retryAfter: nil)), (498, .unreachable), (500, .unreachable),
                                             (502, .unreachable), (503, .unreachable), (302, .unusable), (204, .unusable)]
        for (status, expected) in cases { XCTAssertEqual(outcome(read(status, "")), expected, "\(status)") }
        XCTAssertEqual(outcome(read(403, "", from: .openRouter)), .requestRefused, "there it can be about one text")
    }

    func testOpenRoutersErrorsWithStatus200() {
        XCTAssertEqual(outcome(read(200, #"{"error":{"code":402,"message":"x"}}"#, from: .openRouter)), .noCredit)
        XCTAssertEqual(outcome(read(200, #"{"choices":[{"error":{"code":502,"message":"x"},"finish_reason":"error"}]}"#, from: .openRouter)), .unreachable)
        XCTAssertEqual(outcome(read(200, #"{"error":{"code":"rate_limit","message":"x"}}"#)), .unreachable, "a word for a code")
    }

    // MARK: The answer as text

    func testEveryLineBreakBecomesTheSameOne() {
        let answer = "a\r\nb\rc\u{2028}d\u{2029}e\u{85}f\u{0B}g\u{0C}h\ni"
        XCTAssertEqual(OwnKeyAnswer.plainText(answer, input: answer), "a\nb\nc\nd\ne\nf\ng\nh\ni")
    }

    func testWhatCannotBeSeenIsDropped() {
        let hidden = ["\u{0}", "\u{7}", "\u{1B}", "\u{7F}", "\u{9B}", "\u{202A}", "\u{202E}", "\u{2066}", "\u{2069}", "\u{200E}", "\u{200F}", "\u{61C}",
                      "\u{200B}", "\u{2060}", "\u{FEFF}", "\u{AD}", "\u{180E}", "\u{E0041}", "\u{E007F}", "\u{200C}", "\u{200D}", "\u{FE0F}", "\u{3164}"]
        for scalar in hidden {
            XCTAssertEqual(OwnKeyAnswer.plainText("pay\(scalar)pal", input: "pay pal"), "paypal", scalar.unicodeScalars.map { String($0.value, radix: 16) }.joined())
        }
        XCTAssertEqual(OwnKeyAnswer.plainText("a\tb", input: "a b"), "a b")
    }

    func testScriptsAndEmojiKeepTheirJoiners() {
        for text in ["می‌خواهم", "क्‍ष", "ශ්‍රී", "👨‍👩‍👧", "👩🏽‍💻", "❤️‍🔥", "❤️", "☎︎", "1️⃣ #️⃣", "🏴‍☠️", "🏳️‍🌈", "🏴󠁧󠁢󠁥󠁮󠁧󠁿", "🇳🇵", "葛󠄀", "é 日本語 שלום العربية"] {
            XCTAssertEqual(OwnKeyAnswer.plainText(text, input: text), text)
        }
    }

    func testAnAnswerFarLongerThanTheWordsIsRefused() {
        let input = String(repeating: "a", count: 50)
        XCTAssertNotNil(OwnKeyAnswer.plainText(String(repeating: "b", count: 400), input: input))
        XCTAssertNil(OwnKeyAnswer.plainText(String(repeating: "b", count: 401), input: input))
        XCTAssertNil(OwnKeyAnswer.plainText("e" + String(repeating: "\u{301}", count: 5_000), input: input), "one character, but no short one")
    }

    func testOnlySaidLineBreaksStay() {
        XCTAssertEqual(OwnKeyAnswer.withoutAddedLineBreaks("One.\n\nTwo.\nThree.", input: "one two three"), "One. Two. Three.")
        XCTAssertEqual(OwnKeyAnswer.withoutAddedLineBreaks("One.\nTwo.\nThree.", input: "one\ntwo three"), "One.\nTwo. Three.")
        XCTAssertEqual(OwnKeyAnswer.withoutAddedLineBreaks("One.\nTwo.", input: "one\ntwo"), "One.\nTwo.")
    }

    func testRetryAfter() {
        let now = Date(timeIntervalSince1970: 1_445_412_420) // Wed, 21 Oct 2015 07:27:00 GMT
        XCTAssertEqual(OwnKeyAnswer.retryAfter("7", now: now), 7)
        XCTAssertEqual(OwnKeyAnswer.retryAfter(" 1.5 ", now: now), 1.5)
        XCTAssertEqual(OwnKeyAnswer.retryAfter("Wed, 21 Oct 2015 07:28:00 GMT", now: now), 60)
        for bad in [nil, "", "soon", "-5", "nan", "inf"] { XCTAssertNil(OwnKeyAnswer.retryAfter(bad, now: now), bad ?? "nil") }
    }

    func testTheModelListLeavesOutWhatCannotRewriteText() {
        let list = """
        {"data":[{"id":"openai/gpt-oss-120b","active":true},{"id":"whisper-large-v3"},{"id":"old-model","active":false},
        {"id":"a/draws","architecture":{"output_modalities":["image","text"]}},{"id":"a/writes","architecture":{"output_modalities":["text"]}},
        {"id":"meta/llama-guard-4"}]}
        """
        XCTAssertEqual(OwnKeyCheck.modelNames(in: Data(list.utf8)), ["a/writes", "openai/gpt-oss-120b"])
        XCTAssertNil(OwnKeyCheck.modelNames(in: Data("nope".utf8)))
    }
}

// MARK: - The connection

/// Plays the server for `OwnKeyConnection`.
private final class StubServer: URLProtocol {
    enum Script {
        case reply(status: Int, headers: [String: String], chunks: [Data])
        case redirect(to: String)
        case fail(URLError.Code)
        case silence
    }

    private static let lock = NSLock()
    private static var _script: Script = .silence
    private static var _requests: [URLRequest] = []
    private static var _stopped = 0

    static var script: Script {
        get { lock.withLock { _script } }
        set { lock.withLock { _script = newValue; _requests = []; _stopped = 0 } }
    }
    static var requests: [URLRequest] { lock.withLock { _requests } }
    static var stopped: Int { lock.withLock { _stopped } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.withLock { Self._requests.append(request) }
        guard let url = request.url else { return }
        switch Self.script {
        case .reply(let status, let headers, let chunks):
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!,
                                cacheStoragePolicy: .allowed)
            for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
            var next = request
            next.url = URL(string: target)
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        case .fail(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .silence:
            break
        }
    }

    override func stopLoading() { Self.lock.withLock { Self._stopped += 1 } }
}

final class OwnKeyConnectionTests: XCTestCase {
    private let request = URLRequest(url: CleanupProvider.groq.chatURL)

    override func setUp() {
        super.setUp()
        OwnKeyConnection.protocolClasses = [StubServer.self]
    }

    override func tearDown() {
        OwnKeyConnection.protocolClasses = nil
        super.tearDown()
    }

    private func result(limit: TimeInterval = 5) async -> Result<OwnKeyReply, Error> {
        do { return .success(try await OwnKeyConnection.send(request, limit: limit)) } catch { return .failure(error) }
    }

    private func error(limit: TimeInterval = 5) async -> OwnKeyConnectionError? {
        if case .failure(let error) = await result(limit: limit) { return error as? OwnKeyConnectionError }
        return nil
    }

    func testAnAnswerInPieces() async throws {
        StubServer.script = .reply(status: 429, headers: ["Retry-After": "9"], chunks: [Data("ab".utf8), Data("cd".utf8)])
        let reply = try await OwnKeyConnection.send(request, limit: 5)
        XCTAssertEqual(reply.status, 429)
        XCTAssertEqual(reply.retryAfter, "9")
        XCTAssertEqual(String(decoding: reply.data, as: UTF8.self), "abcd")
    }

    func testNothingIsKeptAndNothingNamesThePerson() {
        let configuration = OwnKeyConnection.configuration(limit: 3)
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertFalse(configuration.waitsForConnectivity)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 3)
        XCTAssertEqual(configuration.httpAdditionalHeaders as? [String: String],
                       ["User-Agent": "CFNetwork", "Accept-Language": "en", "Accept": "application/json"])
    }

    func testARedirectIsNotFollowed() async {
        StubServer.script = .redirect(to: "https://example.com/elsewhere")
        if case .success(let reply) = await result(limit: 2) { XCTAssertNotEqual(reply.status, 200) }
        XCTAssertEqual(StubServer.requests.map { $0.url?.host() }, ["api.groq.com"], "the key goes nowhere else")
    }

    func testAnAnswerOverTheLimitIsCutOff() async {
        let half = Data(count: OwnKeyConnection.largestAnswer / 2 + 1)
        StubServer.script = .reply(status: 200, headers: [:], chunks: [half, half, half])
        let arriving = await error()
        XCTAssertEqual(arriving, .tooBig, "while it arrives")
        StubServer.script = .reply(status: 200, headers: ["Content-Length": "\(OwnKeyConnection.largestAnswer + 1)"], chunks: [Data("a".utf8)])
        let announced = await error()
        XCTAssertEqual(announced, .tooBig, "or by its own word")
    }

    func testFailures() async {
        for code in [URLError.Code.notConnectedToInternet, .cannotFindHost, .networkConnectionLost, .secureConnectionFailed] {
            StubServer.script = .fail(code)
            let found = await error()
            XCTAssertEqual(found, .unreachable, "\(code)")
        }
        StubServer.script = .fail(.timedOut)
        let timedOut = await error()
        XCTAssertEqual(timedOut, .timedOut)
    }

    func testItNeverTakesLongerThanItsLimit() async {
        StubServer.script = .silence
        let start = Date()
        let found = await error(limit: 0.3)
        XCTAssertEqual(found, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testCancellingTheTaskCancelsTheRequest() async {
        StubServer.script = .silence
        let task = Task { await self.result(limit: 20) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        let start = Date()
        task.cancel()
        guard case .failure(let error) = await task.value else { return XCTFail("cancelled") }
        XCTAssertTrue(error is CancellationError)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        let early = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            if case .failure(let error) = await self.result(limit: 20) { return error is CancellationError }
            return false
        }
        let endedAtOnce = await early.value
        XCTAssertTrue(endedAtOnce, "cancelled before it began")
    }

    /// Ended from another thread at any moment of its start: no crash (a session that was given back makes no tasks), and it ends.
    func testEndingWhileARequestStarts() async {
        StubServer.script = .silence
        await withTaskGroup(of: Bool.self) { group in
            for index in 0..<300 {
                group.addTask {
                    let task = Task { await self.result(limit: 20) }
                    if index % 3 == 0 { await Task.yield() }
                    if index % 2 == 0 { task.cancel() } else { DispatchQueue.global().async { OwnKeyConnection.cancelAll() } }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                    task.cancel()
                    if case .failure = await task.value { return true }
                    return false
                }
            }
            for await ended in group { XCTAssertTrue(ended) }
        }
    }

    /// The keyboard hides between the last check and the request: it doesn't go out.
    func testARequestAllowedBeforeTheKeyboardLeftIsNotSent() async {
        StubServer.script = .reply(status: 200, headers: [:], chunks: [Data("{}".utf8)])
        let permit = OwnKeyConnection.permit
        OwnKeyConnection.cancelAll()
        do {
            _ = try await OwnKeyConnection.send(request, limit: 5, permit: permit)
            XCTFail("sent")
        } catch { XCTAssertEqual(error as? OwnKeyConnectionError, .dropped) }
        XCTAssertTrue(StubServer.requests.isEmpty)
        let reply = try? await OwnKeyConnection.send(request, limit: 5, permit: OwnKeyConnection.permit)
        XCTAssertEqual(reply?.status, 200, "the next one is")
    }

    /// `viewWillDisappear` and the memory warning.
    func testTheKeyboardLeavingEndsEveryRequest() async {
        StubServer.script = .silence
        let first = Task { await self.error(limit: 20) }
        let second = Task { await self.error(limit: 20) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        OwnKeyConnection.cancelAll()
        let ends = [await first.value, await second.value]
        XCTAssertEqual(ends, [.dropped, .dropped])
        OwnKeyConnection.cancelAll() // nothing open: nothing happens
    }

    func testARequestOutOfTimeIsStopped() async {
        StubServer.script = .silence
        _ = await error(limit: 0.2)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertGreaterThanOrEqual(StubServer.stopped, 1, "a request that ran out of time is stopped, not left open")
    }

    func testCheckingAKey() async {
        let cases: [(Int, OwnKeyCheck.Result)] = [(200, .works), (401, .refused), (403, .refused), (429, .limited), (500, .unreachable)]
        for (status, expected) in cases {
            StubServer.script = .reply(status: status, headers: [:], chunks: [Data("{}".utf8)])
            let found = await OwnKeyCheck.check(testKey, for: .openRouter)
            XCTAssertEqual(found, expected, "\(status)")
            XCTAssertEqual(StubServer.requests.map { $0.url?.absoluteString }, ["https://openrouter.ai/api/v1/key"])
            XCTAssertNil(StubServer.requests.first?.httpBodyStream, "no text goes along")
        }
        StubServer.script = .fail(.notConnectedToInternet)
        let offline = await OwnKeyCheck.check(testKey, for: .groq)
        XCTAssertEqual(offline, .unreachable)
    }
}

// MARK: - Provider, then this iPhone, then the rules

final class OwnKeyCleanerTests: XCTestCase {
    private let suite = "aere.tests.ownKey.cleaner"
    private var defaults: UserDefaults!
    private var settings: OwnKeySettings!
    private var store: FakeKeyStore!
    private var warmUps = 0
    private let spoken = "um can you send the slides before the meeting"
    private let tidy = "Could you send the slides before the meeting?"
    private let onPhone = "Can you send the slides before the meeting?"

    override func setUp() {
        super.setUp()
        defaults = ownKeyDefaults(suite)
        settings = OwnKeySettings(defaults: defaults)
        settings.turnOn(.groq)
        store = FakeKeyStore([.groq: testKey])
        warmUps = 0
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// `onDevice` false: no Apple Intelligence on this iPhone.
    private func cleaner(_ provider: FakeProvider, style: DictationCleanupStyle = .polished, onDevice: Bool = true) -> OwnKeyCleaner {
        let answer = onPhone
        let cleaner = OwnKeyCleaner(local: DictationCleaner(style: style, languageCode: "en", cleanupLanguage: nil), settings: settings, store: store,
                                    send: { request, limit, _ in try await provider.send(request, limit) }, warmUp: { [unowned self] in self.warmUps += 1 },
                                    onDevice: { _ in
                                        guard onDevice else { throw DictationCleanerError.unavailable }
                                        return answer
                                    })
        cleaner.mayLeavePhone = { true }
        return cleaner
    }

    func testTheProviderTidiesTheText() async throws {
        let provider = FakeProvider([.text(tidy)])
        let result = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertEqual(result.text, tidy)
        XCTAssertEqual(result.source, .provider(.groq))
        XCTAssertNil(settings.health.problem)
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertEqual(store.readsOnMain, [false], "the key is read off the main thread")

        let body = try XCTUnwrap(provider.bodies.first)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 2, "the instructions and the words, nothing about the field")
        XCTAssertTrue(messages[1]["content"]?.lowercased().contains("can you send the slides before the meeting") ?? false,
                      messages[1]["content"] ?? "no text")
        XCTAssertTrue(messages[0]["content"]?.contains("Polished") ?? false)
    }

    /// Whatever goes wrong at the provider, Apple's model answers, and without it the rules.
    func testEveryFailureFallsBackToThisIPhone() async {
        let failures: [(FakeProvider.Answer, OwnKeyHealth.Problem)] = [
            (.reply(401, ""), .keyRefused), (.reply(403, ""), .keyRefused), (.reply(402, ""), .noCredit), (.reply(404, ""), .modelGone),
            (.reply(400, ""), .requestRefused), (.reply(413, ""), .requestRefused), (.reply(429, "", retryAfter: "5"), .limitReached),
            (.reply(500, ""), .unreachable), (.reply(503, "<html>"), .unreachable), (.reply(200, "not json"), .unusable),
            (.reply(200, FakeProvider.chat("")), .unusable), (.reply(200, FakeProvider.chat("Could you", finish: "length")), .unusable),
            (.error(OwnKeyConnectionError.timedOut), .unreachable), (.error(OwnKeyConnectionError.unreachable), .unreachable),
            (.error(OwnKeyConnectionError.tooBig), .unusable),
        ]
        for (answer, problem) in failures {
            for hasAppleIntelligence in [true, false] {
                settings.turnOn(.groq) // a fresh start
                let result = await cleaner(FakeProvider([answer]), onDevice: hasAppleIntelligence).cleanOrFallback(spoken)
                XCTAssertEqual(result.source, hasAppleIntelligence ? .appleIntelligence : .rules, "\(answer)")
                XCTAssertEqual(result.text, hasAppleIntelligence ? onPhone : FillerWordCleaner.clean(spoken), "\(answer)")
                XCTAssertEqual(settings.health.problem, problem, "\(answer)")
            }
        }
    }

    func testAnAnswerThatIsNotARewriteIsNotUsed() async {
        let result = await cleaner(FakeProvider([.text("I'm sorry, but I can't help with that request.")])).cleanOrFallback(spoken)
        XCTAssertEqual(result.text, onPhone)
        XCTAssertEqual(result.source, .appleIntelligence)
        XCTAssertEqual(settings.health.problem, .unusable)
    }

    /// Two in a row pause the provider: the third dictation doesn't wait for it. A good answer in between starts afresh.
    func testAnswersNobodyCanUsePauseTheProvider() async {
        let refusal = FakeProvider.Answer.text("I'm sorry, but I can't help with that request.")
        let provider = FakeProvider([refusal, .text(tidy), refusal, refusal, .text(tidy)])
        var sources: [CleanupSource] = []
        for _ in 0..<5 { sources.append(await cleaner(provider).cleanOrFallback(spoken).source) }
        XCTAssertEqual(sources, [.appleIntelligence, .provider(.groq), .appleIntelligence, .appleIntelligence, .appleIntelligence])
        XCTAssertEqual(provider.requests.count, 4, "the fifth isn't sent")
        XCTAssertFalse(settings.health.mayAsk())
    }

    // MARK: The key

    /// The keyboard of an Aere signed with another account: no key, no waiting, and the app says why.
    func testWhenTheKeyboardCannotReadTheKeyThePhoneCleansUpAtOnce() async {
        store.readError = .failed(errSecMissingEntitlement)
        let provider = FakeProvider([.text(tidy)])
        let start = Date()
        let result = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        XCTAssertEqual(result.text, onPhone)
        XCTAssertTrue(provider.requests.isEmpty)
        XCTAssertEqual(settings.health.problem, .keyUnreadable)
        XCTAssertNotNil(settings.active, "still on: it may be readable later")
        _ = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertEqual(store.readsOnMain.count, 1, "not tried for every dictation")
    }

    func testAMissingKeyStopsAndALockedPhoneDoesNot() async {
        store.readError = .locked
        let provider = FakeProvider([.text(tidy)])
        var result = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertEqual(result.text, onPhone)
        XCTAssertNil(settings.health.problem)
        store.readError = nil
        result = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertEqual(result.source, .provider(.groq))

        store = FakeKeyStore()
        result = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertEqual(result.text, onPhone)
        XCTAssertEqual(settings.health.problem, .noKey)
        XCTAssertEqual(provider.requests.count, 1)
    }

    // MARK: Nothing is sent

    func testNothingIsSentWhenTurnedOffPausedOrPrivate() async {
        let provider = FakeProvider([.text(tidy)])
        let made = cleaner(provider)
        settings.turnOff()
        var result = await made.cleanOrFallback(spoken)
        XCTAssertEqual(result.text, onPhone, "turned off since the recording began")

        settings.turnOn(.groq)
        settings.note(.keyRefused, for: settings.active!)
        result = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertEqual(result.text, onPhone, "paused")

        settings.turnOn(.groq)
        let latched = cleaner(provider)
        latched.staysOnPhone = true
        result = await latched.cleanOrFallback(spoken)
        XCTAssertEqual(result.text, onPhone)

        let asked = cleaner(provider)
        asked.mayLeavePhone = { false }
        result = await asked.cleanOrFallback(spoken)
        XCTAssertEqual(result.text, onPhone)

        XCTAssertTrue(provider.requests.isEmpty)
    }

    /// The app's own path (Dictate Anywhere, Try It) has no field, only the switch.
    func testIncognitoIsTheDefaultGate() async {
        let made = OwnKeyCleaner(local: DictationCleaner(style: .polished, languageCode: "en", cleanupLanguage: nil))
        AppGroupConfig.setIncognito(true)
        defer { AppGroupConfig.setIncognito(false) }
        let whileOn = await made.mayLeavePhone()
        XCTAssertFalse(whileOn)
        AppGroupConfig.setIncognito(false)
        let whenOff = await made.mayLeavePhone()
        XCTAssertTrue(whenOff)
    }

    func testACleanDictationIsNotSentToFixNothing() async {
        let provider = FakeProvider([.text(tidy)])
        let made = cleaner(provider, style: .removeFillers)
        let clean = "Can you send the slides before the meeting?"
        XCTAssertEqual(made.immediateResult(for: clean), clean)
        let result = await made.cleanOrFallback(clean)
        XCTAssertEqual(result.text, clean)
        XCTAssertEqual(result.source, .rules)
        XCTAssertTrue(provider.requests.isEmpty)
    }

    func testAVeryLongDictationStaysHere() async {
        let provider = FakeProvider([.text(tidy)])
        let long = (0..<3_000).map { "word\($0)" }.joined(separator: " ") // the same words again would be taken for a stutter
        let made = cleaner(provider)
        XCTAssertGreaterThan(made.local.modelInput(for: long).count, OwnKeyRequest.longestInput)
        _ = await made.cleanOrFallback(long)
        XCTAssertTrue(provider.requests.isEmpty)
    }

    /// Incognito turned on, or the provider turned off or changed, while the first answer was on its way: no second request.
    @MainActor
    func testTheRetryAsksAgainWhetherItMay() async {
        for change in 0..<3 {
            settings.turnOn(.groq)
            let provider = FakeProvider([.reply(400, ""), .text(tidy)])
            let made = cleaner(provider)
            let settings = settings!
            provider.onArrival = {
                await MainActor.run {
                    switch change {
                    case 0: made.staysOnPhone = true
                    case 1: made.mayLeavePhone = { false }
                    default: settings.turnOff()
                    }
                }
            }
            let result = await made.cleanOrFallback(spoken)
            XCTAssertEqual(result.text, onPhone, "\(change)")
            XCTAssertEqual(provider.requests.count, 1, "\(change)")
        }
    }

    /// The bar is told first, then the check, and nothing between the check and the request.
    @MainActor
    func testTheCheckComesAfterTheBarIsTold() async {
        let provider = FakeProvider([.text(tidy)])
        let made = cleaner(provider)
        made.onRequest = { [unowned made] in if $0 != nil { made.staysOnPhone = true } }
        let result = await made.cleanOrFallback(spoken)
        XCTAssertEqual(result.text, onPhone)
        XCTAssertTrue(provider.requests.isEmpty)
        XCTAssertNil(settings.health.problem)
    }

    // MARK: The answer

    func testAnAnswerIsCleanedBeforeItIsUsed() async {
        let result = await cleaner(FakeProvider([.text("Could you send\u{202E} the sli\u{200B}des before the meeting?")])).cleanOrFallback(spoken)
        XCTAssertEqual(result.text, tidy)
        XCTAssertEqual(result.source, .provider(.groq))
        let long = await cleaner(FakeProvider([.text(tidy + String(repeating: " Could you send the slides?", count: 40))])).cleanOrFallback(spoken)
        XCTAssertEqual(long.text, onPhone, "far too long")
    }

    @MainActor
    func testLineBreaksNobodySaid() async {
        let broken = "Can you send the slides\nbefore the meeting?"
        for style in [DictationCleanupStyle.removeFillers, .casual] {
            let result = await cleaner(FakeProvider([.text(broken)]), style: style).cleanOrFallback(spoken)
            XCTAssertEqual(result.source, .provider(.groq), style.title)
            XCTAssertFalse(result.text.contains("\n"), style.title)
        }
        let words = "um we need milk and we need eggs and we need bread"
        let list = "• Milk\n• Eggs\n• Bread"
        let made = cleaner(FakeProvider([.text(list)]), style: .bulletList)
        var result = await made.cleanOrFallback(words)
        XCTAssertEqual(result.text, list)
        made.addsNoLineBreaks = { true }
        result = await made.cleanOrFallback(words)
        XCTAssertEqual(result.text, "• Milk • Eggs • Bread", "where return sends")
    }

    // MARK: Apple's model warms up

    func testAppleModelWarmsUpWhenARequestGoesOut() async {
        let made = cleaner(FakeProvider([.error(OwnKeyConnectionError.timedOut)]))
        made.prepare()
        XCTAssertEqual(warmUps, 0, "the provider will be asked")
        _ = await made.cleanOrFallback(spoken)
        XCTAssertEqual(warmUps, 1)
    }

    // MARK: The reasoning options

    func testAModelThatTurnsDownTheOptionsIsAskedOnceMoreAndRemembered() async {
        let provider = FakeProvider([.reply(400, ""), .text(tidy)])
        var result = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertEqual(result.text, tidy)
        XCTAssertEqual(provider.bodies.map { $0["reasoning_effort"] != nil }, [true, false])
        result = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertEqual(result.text, tidy)
        XCTAssertEqual(provider.bodies.map { $0["reasoning_effort"] != nil }, [true, false, false], "not tried again")

        settings.setModel("qwen/qwen3.8-27b", for: .groq)
        _ = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertNotNil(provider.bodies.last?["reasoning_effort"], "another model may take them")
    }

    func testTwoRefusalsAreNotRemembered() async {
        let provider = FakeProvider([.reply(400, "")])
        _ = await cleaner(provider).cleanOrFallback(spoken)
        XCTAssertEqual(provider.requests.count, 2, "once more, not for ever")
        XCTAssertFalse(settings.skipsReasoningOptions(settings.active!))
        XCTAssertEqual(settings.health.problem, .requestRefused)
    }

    // MARK: Time

    func testTimeLimits() {
        func words(_ count: Int) -> String { Array(repeating: "word", count: count).joined(separator: " ") }
        XCTAssertEqual(OwnKeyCleaner.providerLimit(for: words(5)), 3)
        XCTAssertEqual(OwnKeyCleaner.providerLimit(for: words(60)), 3)
        XCTAssertEqual(OwnKeyCleaner.providerLimit(for: words(100)), 4)
        XCTAssertEqual(OwnKeyCleaner.providerLimit(for: words(1_000)), 6)

        let short = cleaner(FakeProvider([.text(tidy)]), style: .removeFillers)
        XCTAssertEqual(short.timeLimit(for: words(5)), 7, "3 s for the provider, then the keyboard's 4 s")
        let polished = cleaner(FakeProvider([.text(tidy)]))
        XCTAssertEqual(polished.timeLimit(for: words(5)), 3 + DictationCleaner.rewriteTimeLimit)
        polished.staysOnPhone = true
        XCTAssertEqual(polished.timeLimit(for: words(5)), DictationCleaner.rewriteTimeLimit, "nobody to wait for")
        short.staysOnPhone = true
        XCTAssertNil(short.timeLimit(for: words(5)))
    }

    /// The provider failed at once: this iPhone's model gets its own time, not the provider's as well.
    func testAfterAFailureTheModelGetsOnlyItsUsualTime() async {
        for ignoresCancelling in [false, true] {
            settings.turnOn(.groq)
            let provider = FakeProvider([.reply(401, "")]), answer = onPhone
            let made = OwnKeyCleaner(local: DictationCleaner(style: .polished, languageCode: "en", cleanupLanguage: nil), settings: settings,
                                     store: store, send: { request, limit, _ in try await provider.send(request, limit) }, warmUp: {},
                                     onDevice: { _ in
                                         if ignoresCancelling {
                                             await withCheckedContinuation { done in
                                                 DispatchQueue.global().asyncAfter(deadline: .now() + 2) { done.resume() }
                                             }
                                         } else {
                                             try await Task.sleep(nanoseconds: 2_000_000_000)
                                         }
                                         return answer
                                     })
            made.mayLeavePhone = { true }
            XCTAssertEqual(made.onDeviceLimit(spoken), DictationCleaner.rewriteTimeLimit)
            made.onDeviceLimit = { _ in 0.3 }
            let start = Date()
            let result = await made.cleanOrFallback(spoken)
            XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "ignores cancelling: \(ignoresCancelling)")
            XCTAssertEqual(result.text, FillerWordCleaner.clean(spoken))
            XCTAssertEqual(result.source, .rules)
        }
    }

    func testCancelledMeansNoTextAtAllAndNoPause() async {
        let provider = FakeProvider([.slow(5, tidy)])
        let made = cleaner(provider)
        let words = spoken
        let task = Task { try await made.process(words) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("a cancelled dictation has no result")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertNil(settings.health.problem)
    }

    /// The keyboard went away: no pause for that, and this iPhone could still answer.
    func testADroppedRequestIsNobodysFault() async {
        let result = await cleaner(FakeProvider([.error(OwnKeyConnectionError.dropped)])).cleanOrFallback(spoken)
        XCTAssertEqual(result.text, onPhone)
        XCTAssertNil(settings.health.problem)
    }

    @MainActor
    func testTheBarHearsWhenARequestGoesOutAndEnds() async {
        for answer in [FakeProvider.Answer.text(tidy), .reply(500, "")] {
            settings.turnOn(.groq)
            var heard: [CleanupProvider?] = []
            let made = cleaner(FakeProvider([answer]))
            made.onRequest = { heard.append($0) }
            _ = await made.cleanOrFallback(spoken)
            XCTAssertEqual(heard, [.groq, nil])
        }
    }

    // MARK: The log

    func testTheLogHasNeitherTheKeyNorTheWords() async {
        AppGroupConfig.defaults.removeObject(forKey: "dictation.logs")
        let secret = "um the marmalade password is under the flowerpot"
        for answer in [FakeProvider.Answer.text("The marmalade password is under the flowerpot."), .reply(400, "marmalade \(testKey)"),
                       .reply(401, "bad key \(testKey)"), .error(OwnKeyConnectionError.timedOut)] {
            settings.turnOn(.groq)
            _ = await cleaner(FakeProvider([answer])).cleanOrFallback(secret)
        }
        settings.turnOn(.groq)
        store.readError = .failed(errSecMissingEntitlement)
        _ = await cleaner(FakeProvider([.text(tidy)])).cleanOrFallback(secret)
        let log = AppGroupConfig.logs.joined(separator: "\n").lowercased()
        XCTAssertTrue(log.contains("groq: 200") && log.contains("groq: 401"), log)
        for word in ["marmalade", "flowerpot", testKey] { XCTAssertFalse(log.contains(word), word) }
        let kept = defaults.dictionaryRepresentation().values.map { value in
            (value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
        }.joined(separator: "\n")
        for word in ["marmalade", testKey] { XCTAssertFalse(kept.contains(word), "settings: \(word)") }
    }
}

// MARK: - Never set up

/// People who never turn this on (and everyone who dictates in English as before) get what they had.
final class OwnKeyNotSetUpTests: XCTestCase {
    private var enabled = true
    private var style = DictationCleanupStyle.removeFillers
    private var target: String?
    private let names = ["ownKey.provider", "ownKey.consentVersion"]
    private var saved: [String: Any] = [:]

    override func setUp() {
        super.setUp()
        enabled = AppGroupConfig.dictationCleanupEnabled
        style = AppGroupConfig.dictationCleanupStyle
        target = AppGroupConfig.dictationTranslateTarget
        saved = names.reduce(into: [:]) { $0[$1] = AppGroupConfig.defaults.object(forKey: $1) }
        names.forEach { AppGroupConfig.defaults.removeObject(forKey: $0) }
        AppStyleStore().forgetCurrentApp()
        AppGroupConfig.dictationTranslateTarget = nil
        AppGroupConfig.dictationCleanupEnabled = true
        AppGroupConfig.dictationCleanupStyle = .polished
    }

    override func tearDown() {
        names.forEach { AppGroupConfig.defaults.set(saved[$0], forKey: $0) }
        AppGroupConfig.dictationCleanupEnabled = enabled
        AppGroupConfig.dictationCleanupStyle = style
        AppGroupConfig.dictationTranslateTarget = target
        super.tearDown()
    }

    func testTheSettingsGiveTheSameCleanerAsBefore() throws {
        let cleaner = try XCTUnwrap(DictationPostProcessing.fromSettings() as? DictationCleaner, "Apple's, with nothing around it")
        XCTAssertEqual(cleaner.style, .polished)
        AppGroupConfig.dictationTranslateTarget = "es"
        let translating = try XCTUnwrap(DictationPostProcessing.fromSettings() as? TranslatingPostProcessor)
        XCTAssertTrue(translating.inner is DictationCleaner)
        XCTAssertNil(DictationPostProcessing.ownKeyCleaner(of: translating))
        AppGroupConfig.dictationTranslateTarget = nil
        AppGroupConfig.dictationCleanupEnabled = false
        XCTAssertNil(DictationPostProcessing.fromSettings(), "As Said")
    }

    func testTurnedOnItComesFirstAndAsSaidStillMeansAsSaid() throws {
        AppGroupConfig.defaults.set("groq", forKey: names[0])
        AppGroupConfig.defaults.set(OwnKeySettings.consentVersion, forKey: names[1])
        let cleaner = try XCTUnwrap(DictationPostProcessing.fromSettings() as? OwnKeyCleaner)
        XCTAssertEqual(cleaner.local.style, .polished)
        XCTAssertFalse(cleaner.writesLowerCase)
        AppGroupConfig.dictationTranslateTarget = "es"
        XCTAssertNotNil(DictationPostProcessing.ownKeyCleaner(of: DictationPostProcessing.fromSettings()), "also before a translation")
        AppGroupConfig.dictationTranslateTarget = nil
        AppGroupConfig.dictationCleanupEnabled = false
        XCTAssertNil(DictationPostProcessing.fromSettings(), "no cleanup, so nothing to send")
    }
}

// MARK: - In the keyboard

private final class QuietSpeech: SpeechRecognitionBackend {
    let name = "Quiet"
    var onPartial: ((String) -> Void)?
    var heard = ""
    func append(_ buffer: AVAudioPCMBuffer) {}
    func finish(timeout: TimeInterval) async -> String { heard }
    func cancel() {}
}

@MainActor
final class OwnKeyKeyboardTests: XCTestCase {
    private let suite = "aere.tests.ownKey.keyboard"
    private var defaults: UserDefaults!
    private var settings: OwnKeySettings!
    private var provider: FakeProvider!
    private var store: FakeKeyStore!
    private var speech: QuietSpeech!
    private var vm: KeyboardViewModel!
    private var text = ""
    private let spoken = "um can you send the slides before the meeting"
    private let tidy = "Could you send the slides before the meeting?"
    private let onPhone = "Can you send the slides before the meeting, please?"

    override func setUp() async throws {
        try await super.setUp()
        text = ""
        defaults = ownKeyDefaults(suite)
        settings = OwnKeySettings(defaults: defaults)
        settings.turnOn(.groq)
        provider = FakeProvider([.text(tidy)])
        store = FakeKeyStore([.groq: testKey])
        vm = KeyboardViewModel()
        vm.insertTextHandler = { [unowned self] in self.text.append($0) }
        vm.deleteBackwardHandler = { [unowned self] in if !self.text.isEmpty { self.text.removeLast() } }
        vm.documentContextBeforeInputProvider = { [unowned self] in self.text }
        vm.documentContextAfterInputProvider = { "" }
        vm.hasTextProvider = { [unowned self] in !self.text.isEmpty }
        vm.hasFullAccess = true
        vm.postProcessorProvider = { [unowned self] in
            let provider = self.provider!, answer = self.onPhone
            return OwnKeyCleaner(local: DictationCleaner(style: .polished, languageCode: "en", cleanupLanguage: nil), settings: self.settings,
                                 store: self.store, send: { request, limit, _ in try await provider.send(request, limit) }, warmUp: {},
                                 onDevice: { _ in answer })
        }
        speech = QuietSpeech()
        let speech = speech!
        vm.webViewEngine.makeBackend = { _ in speech }
    }

    override func tearDown() async throws {
        if vm.state == .recording { vm.cancelDictation(offeringUndo: false) }
        vm.dropCancelRestore()
        if vm.isIncognito { vm.keys.toggleIncognito() }
        defaults.removePersistentDomain(forName: suite)
        HeldDictationStore.removeAll()
        InProgressRecording.removeAll()
        try await super.tearDown()
    }

    private func waitFor(_ timeout: TimeInterval = 5, _ check: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !check() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testTheProvidersTextGoesInAndTheBarNamesIt() async {
        provider = FakeProvider([.slow(0.5, tidy)])
        vm.finishDictation(with: spoken)
        XCTAssertEqual(vm.postProcessLabel, "Cleaning up…")
        await waitFor { vm.postProcessLabel == "Cleaning up with Groq…" }
        XCTAssertEqual(vm.postProcessLabel, "Cleaning up with Groq…")
        await waitFor { vm.state == .idle }
        XCTAssertEqual(text, tidy)
        XCTAssertEqual(vm.postProcessLabel, "Cleaning up…", "not while this iPhone does it")
    }

    func testOfflineTheWordsStillArriveTidied() async {
        provider = FakeProvider([.error(OwnKeyConnectionError.unreachable)])
        vm.finishDictation(with: spoken)
        await waitFor { vm.state == .idle }
        XCTAssertEqual(text, onPhone)
        XCTAssertNil(vm.barNotice, "no error in the keyboard")
    }

    /// Out of time: the rules' text goes in, once, and the model's late answer nowhere.
    func testALateModelAddsNothingAfterTheRules() async {
        let provider = FakeProvider([.reply(401, "")]), answer = onPhone
        final class Late: @unchecked Sendable { var isThere = false } // main thread only
        let late = Late()
        vm.postProcessorProvider = { [unowned self] in
            let made = OwnKeyCleaner(local: DictationCleaner(style: .polished, languageCode: "en", cleanupLanguage: nil), settings: self.settings,
                                     store: self.store, send: { request, limit, _ in try await provider.send(request, limit) }, warmUp: {},
                                     onDevice: { _ in
                                         await withCheckedContinuation { done in
                                             DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                                                 late.isThere = true
                                                 done.resume()
                                             }
                                         }
                                         return answer
                                     })
            made.onDeviceLimit = { _ in 0.3 }
            return made
        }
        vm.finishDictation(with: spoken)
        await waitFor { vm.state == .idle }
        XCTAssertFalse(late.isThere)
        XCTAssertEqual(text, FillerWordCleaner.clean(spoken))
        await waitFor { late.isThere }
        XCTAssertTrue(late.isThere)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(text, FillerWordCleaner.clean(spoken), "one text per dictation")
        XCTAssertEqual(vm.state, .idle)
    }

    func testNothingFromIncognitoOrABlankFieldIsSent() async {
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        vm.keys.toggleIncognito()
        vm.finishDictation(with: spoken)
        await waitFor { vm.state == .idle }
        XCTAssertEqual(text, onPhone)
        vm.keys.toggleIncognito()

        text = ""
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(keyboardAppearance: .default))
        XCTAssertTrue(vm.keepsNothing)
        vm.finishDictation(with: spoken)
        await waitFor { vm.state == .idle }
        XCTAssertEqual(text, onPhone)
        XCTAssertTrue(provider.requests.isEmpty)
    }

    /// Said partly in Incognito: turning it off before ✓ doesn't make the words public.
    func testADictationThatWasPrivateOnceStaysHere() async {
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        vm.startDictation()
        XCTAssertEqual(vm.state, .recording)
        XCTAssertFalse(vm.dictationIsPrivate)
        vm.keys.toggleIncognito()
        XCTAssertTrue(vm.dictationIsPrivate)
        vm.keys.toggleIncognito()
        XCTAssertFalse(vm.isIncognito)
        vm.finishDictation(with: spoken)
        await waitFor { vm.state == .idle }
        XCTAssertTrue(provider.requests.isEmpty)

        vm.startDictation()
        XCTAssertFalse(vm.dictationIsPrivate, "the next one starts fresh")
    }

    func testCancellingWhileTheProviderWorksInsertsNothing() async {
        provider = FakeProvider([.slow(0.6, tidy)])
        vm.finishDictation(with: spoken)
        await waitFor { !provider.requests.isEmpty }
        vm.cancelDictation(offeringUndo: false)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(text, "", "a late answer is not inserted")
        XCTAssertEqual(vm.state, .idle)
    }

    /// Not before a dictation's text is there: a keyboard that is made, shown and starts to record does nothing for this feature.
    func testMakingAKeyboardReadsNoKeyAndSendsNothing() async {
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        vm.offerInterruptedDictationIfAny()
        vm.startDictation()
        XCTAssertEqual(vm.state, .recording)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(store.readsOnMain.isEmpty)
        XCTAssertTrue(provider.requests.isEmpty)
        vm.finishDictation(with: spoken)
        await waitFor { vm.state == .idle }
        XCTAssertEqual(store.readsOnMain, [false], "now, off the main thread")
        XCTAssertEqual(provider.requests.count, 1)
    }

    // MARK: Private words

    private func paste(_ item: HeldDictation) async {
        text = ""
        HeldDictationStore.hold(item)
        vm.offerInterruptedDictationIfAny()
        XCTAssertNotNil(vm.heldChip)
        vm.pasteRecoverableDictation()
        await waitFor { vm.state == .idle && !text.isEmpty }
    }

    /// Items written before the flag, and private ones, stay here, whatever the dictation before them was.
    func testAPastedDictationIsSentOnlyWhenItWasNeverPrivate() async {
        for flag in [nil, false] as [Bool?] {
            await paste(HeldDictation(source: .interruptedKeyboard, text: spoken, mayLeavePhone: flag))
            XCTAssertEqual(text, onPhone)
            XCTAssertTrue(vm.dictationIsPrivate)
            XCTAssertTrue(provider.requests.isEmpty)
        }
        await paste(HeldDictation(source: .interruptedKeyboard, text: spoken, mayLeavePhone: true))
        XCTAssertEqual(text, tidy)
        XCTAssertEqual(provider.requests.count, 1)
    }

    func testAnOlderHeldDictationSaysNothingAboutLeaving() throws {
        let encoded = try JSONEncoder().encode(HeldDictation(source: .interruptedKeyboard, text: "x", mayLeavePhone: true))
        XCTAssertEqual(try JSONDecoder().decode(HeldDictation.self, from: encoded).mayLeavePhone, true)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["mayLeavePhone"] = nil
        let older = try JSONDecoder().decode(HeldDictation.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(older.mayLeavePhone)
        XCTAssertFalse(HeldDictationChip(older, phase: .ready).mayLeavePhone)
    }

    /// Words of a private piece that couldn't go in are said again with the next ones.
    func testCarriedPrivateWordsKeepTheWholeDictationHere() async {
        for (mayHold, staysOnPhone) in [(false, false), (true, true)] {
            text = ""
            vm.startDictation()
            XCTAssertFalse(vm.dictationIsPrivate)
            vm.voice.typing.carried.add("um a secret", from: VoiceEndedPiece(number: 1, mayHold: mayHold, staysOnPhone: staysOnPhone))
            vm.finishDictation(with: spoken)
            XCTAssertTrue(vm.dictationIsPrivate)
            await waitFor { vm.state == .idle }
            XCTAssertTrue(provider.requests.isEmpty)
        }
    }

    /// The cleaner is made when recording starts, so what happens later must reach it.
    func testIncognitoReachesTheCleanerThatIsAlreadyMade() async {
        var made: [OwnKeyCleaner] = []
        let make = vm.postProcessorProvider
        vm.postProcessorProvider = {
            let processor = make()
            if let cleaner = processor as? OwnKeyCleaner { made.append(cleaner) }
            return processor
        }
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits())
        vm.startDictation()
        XCTAssertEqual(made.last?.staysOnPhone, false)
        vm.keys.toggleIncognito()
        XCTAssertEqual(made.map(\.staysOnPhone).contains(false), false)
        vm.keys.toggleIncognito()
        XCTAssertEqual(made.last?.staysOnPhone, true, "and it stays so")

        vm.cancelDictation(offeringUndo: false)
        vm.startDictation()
        XCTAssertEqual(made.last?.staysOnPhone, false)
        let last = made.last
        vm.cancelDictation(offeringUndo: false)
        XCTAssertEqual(last?.staysOnPhone, true, "after ✕ nothing more is sent")
    }

    /// A style picked in Incognito was for that dictation, not for the one pasted after it.
    func testAPastedDictationDoesNotGetTheLastDictationsStyle() async {
        let names = ["appStyles.currentApp", "appStyles.currentAppSince", "ownKey.provider"]
        let saved = names.map { AppGroupConfig.defaults.object(forKey: $0) }
        let target = AppGroupConfig.dictationTranslateTarget
        AppGroupConfig.dictationTranslateTarget = nil
        names.forEach { AppGroupConfig.defaults.removeObject(forKey: $0) }
        AppStyleStore().setStyle("professional", for: "Aere Test Mail")
        AppStyleStore().noteCurrentApp("Aere Test Mail", isIncognito: false)
        defer {
            AppStyleStore().remove("Aere Test Mail")
            for (name, value) in zip(names, saved) { AppGroupConfig.defaults.set(value, forKey: name) }
            AppGroupConfig.dictationTranslateTarget = target
        }
        vm.keys.toggleIncognito()
        vm.startDictation()
        vm.selectDictationStyle(.asSaid)
        vm.finishDictation(with: spoken)
        await waitFor { vm.state == .idle }
        XCTAssertEqual(text.lowercased(), spoken, "as said")
        vm.keys.toggleIncognito()
        await paste(HeldDictation(source: .interruptedKeyboard, text: spoken, mayLeavePhone: true))
        XCTAssertEqual(text, tidy, "the usual cleanup again")
    }

    /// Return sends there, so a line break nobody said could too.
    func testNoAddedLineBreaksWhereReturnSends() async {
        provider = FakeProvider([.text("Could you send the slides\nbefore the meeting?")])
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(returnKeyType: .send))
        vm.finishDictation(with: spoken)
        await waitFor { vm.state == .idle }
        XCTAssertEqual(text, tidy)
    }

    /// A list needs its lines to pass as one, and loses them only at the end.
    func testAListStaysOnOneLineWhereReturnSends() async {
        let heard = "buy milk and call the dentist and send the slides"
        provider = FakeProvider([.text("• Buy milk\n• Call the dentist\n• Send the slides")])
        vm.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(returnKeyType: .send))
        vm.startDictation()
        vm.selectDictationStyle(.style(.bulletList))
        vm.finishDictation(with: heard)
        await waitFor { vm.state == .idle }
        XCTAssertEqual(provider.requests.count, 1)
        XCTAssertEqual(text, "• Buy milk • Call the dentist • Send the slides")
    }
}
