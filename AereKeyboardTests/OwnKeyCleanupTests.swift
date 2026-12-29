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
        XCTAssertTrue(health(after: .unusable).mayAsk(now: now))
        XCTAssertNil(health(after: .unusable, .answered).problem, "it works again: nothing to say")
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
        for elsewhere in ["https://example.com", "http://example.com", "http://127.0.0.1.example.com", "file:///tmp/x", ""] {
            AppGroupConfig.defaults.set(elsewhere, forKey: name)
            let request = try OwnKeyRequest.make(CleanupProvider.groq.chatURL, key: testKey)
            XCTAssertEqual(request.url, CleanupProvider.groq.chatURL, elsewhere)
        }
        AppGroupConfig.defaults.set("http://127.0.0.1:8766", forKey: name)
        let request = try OwnKeyRequest.make(CleanupProvider.groq.chatURL, key: testKey)
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:8766/api.groq.com/openai/v1/chat/completions")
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
    private let spoken = "um can you send the slides before the meeting"
    private let tidy = "Could you send the slides before the meeting?"
    private let onPhone = "Can you send the slides before the meeting?"

    override func setUp() {
        super.setUp()
        defaults = ownKeyDefaults(suite)
        settings = OwnKeySettings(defaults: defaults)
        settings.turnOn(.groq)
        store = FakeKeyStore([.groq: testKey])
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    /// `onDevice` false: no Apple Intelligence on this iPhone.
    private func cleaner(_ provider: FakeProvider, style: DictationCleanupStyle = .polished, onDevice: Bool = true) -> OwnKeyCleaner {
        let answer = onPhone
        let cleaner = OwnKeyCleaner(local: DictationCleaner(style: style, languageCode: "en", cleanupLanguage: nil), settings: settings, store: store,
                                    send: { try await provider.send($0, $1) },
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
        XCTAssertTrue(messages[1]["content"]?.contains("can you send the slides before the meeting") ?? false)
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
        XCTAssertNil(settings.health.problem, "the provider works")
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
        _ = await cleaner(provider).cleanOrFallback(String(repeating: "another word ", count: 2_000))
        XCTAssertTrue(provider.requests.isEmpty)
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
                                 store: FakeKeyStore([.groq: testKey]), send: { try await provider.send($0, $1) }, onDevice: { _ in answer })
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

    func testMakingAKeyboardReadsNoKeyAndSendsNothing() async {
        let store = FakeKeyStore([.groq: testKey])
        let cleaner = OwnKeyCleaner(local: DictationCleaner(style: .polished, languageCode: "en", cleanupLanguage: nil), settings: settings,
                                    store: store, send: { [provider = provider!] in try await provider.send($0, $1) }, onDevice: { $0 })
        cleaner.prepare() // recording starts
        _ = cleaner.timeLimit(for: spoken)
        _ = cleaner.immediateResult(for: spoken)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(store.readsOnMain.isEmpty)
        XCTAssertTrue(provider.requests.isEmpty)
    }
}
