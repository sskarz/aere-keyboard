import Foundation

// Dictation cleanup with the person's own API key (docs/research/own-key-cleanup.md): the request, the one connection it uses,
// reading the answer, and the post-processor that asks the provider first and this iPhone when that doesn't work out.
// The settings, the pauses and the key are in Shared/OwnKeyCleanup.swift. Used by the keyboard and by the app
// (Dictate Anywhere, Try It).
//
// Nothing here runs until a dictation needs it: no session is kept between requests and the key is read for each one, off
// the main thread. Logs say who, the status and the time, never the text.

// MARK: - The request

enum OwnKeyRequest {
    /// The model thinks first, also at the lowest effort, and those tokens come out of the same limit.
    static let reasoningRoom = 1024
    static let longestInput = 16_000

    static func answerTokens(for text: String) -> Int {
        min(4096, max(256, text.count / 2))
    }

    /// The least thinking a model we know takes; nil for one we don't, which is then asked without the option.
    /// (Groq: qwen and gpt-oss; Cerebras: its table of supported values. Docs read 2026-12-29.)
    static func reasoningEffort(for model: String, provider: CleanupProvider) -> String? {
        let name = model.lowercased()
        switch provider {
        case .groq:
            if name.hasPrefix("openai/gpt-oss") && !name.contains("safeguard") { return "low" }
            return name.hasPrefix("qwen/") ? "none" : nil
        case .cerebras:
            if name.hasPrefix("gpt-oss") || name.hasPrefix("kimi-k3") || name.hasPrefix("zai-glm-5") { return "low" }
            return name.hasPrefix("qwen-3") || name.hasPrefix("gemma-4") || name.hasPrefix("inkling-2") ? "none" : nil
        case .openRouter:
            return "low"
        }
    }

    static func body(for configuration: OwnKeyConfiguration, instructions: String, prompt: String, answerTokens: Int,
                     reasoningOptions: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "model": configuration.model,
            "messages": [["role": "system", "content": instructions], ["role": "user", "content": prompt]],
            "temperature": 0, // the same dictation comes back the same way, as with Apple's model
        ]
        let limit = answerTokens + reasoningRoom
        let effort = reasoningOptions ? reasoningEffort(for: configuration.model, provider: configuration.provider) : nil
        switch configuration.provider {
        case .groq:
            body["max_completion_tokens"] = limit
            if let effort {
                body["reasoning_effort"] = effort
                body["include_reasoning"] = false
            }
        case .cerebras:
            body["max_completion_tokens"] = limit
            if let effort { body["reasoning_effort"] = effort }
        case .openRouter:
            body["max_tokens"] = limit
            if let effort { body["reasoning"] = ["effort": effort, "exclude": true] as [String: Any] }
            // Always: only companies that don't collect the text or train on it.
            body["provider"] = ["data_collection": "deny", "zdr": true] as [String: Any]
        }
        return body
    }

    /// The only place that puts a key into a request.
    static func make(_ url: URL, key: String, body: [String: Any]? = nil) throws -> URLRequest {
        var url = url
        var key = key
        #if DEBUG
        if let local = OwnKeyDebugServer.replacement(for: url) {
            url = local
            key = OwnKeyDebugServer.key // a real key never goes to the test server
        }
        #endif
        var request = URLRequest(url: url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }
}

#if DEBUG
/// Debug builds only: a server on this Mac standing in for the providers, so the simulator can play a refused key, a limit,
/// a slow or a broken answer (App Group `diagnostics.ownKeyServer`, e.g. "http://localhost:8766").
/// By name only: since iOS 17 App Transport Security turns plain http to an IP address down, but not to a name without a dot,
/// so no Info.plist needs an exception.
enum OwnKeyDebugServer {
    static let defaultsKey = "diagnostics.ownKeyServer"
    static let key = "debug-key"

    static var base: URL? {
        guard let url = AppGroupConfig.defaults.string(forKey: defaultsKey).flatMap(URL.init(string:)),
              url.scheme == "http", url.host() == "localhost" else { return nil }
        return url
    }

    /// "/api.groq.com/openai/v1/chat/completions" on the test server.
    static func replacement(for url: URL) -> URL? {
        base?.appending(path: (url.host() ?? "") + url.path())
    }
}
#endif

// MARK: - The connection

enum OwnKeyConnectionError: Error, Equatable {
    case timedOut, unreachable, tooBig
    /// The keyboard went away or is short of memory (`OwnKeyConnection.cancelAll`).
    case dropped
}

struct OwnKeyReply {
    var status: Int
    var retryAfter: String?
    var data: Data
}

/// One request on a session of its own, which is gone when it ends: no cache, no cookies, no waiting for a connection, no
/// redirects (the key must not follow one), and an answer that gets too big is cut off while it arrives.
final class OwnKeyConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let largestAnswer = 64 * 1024

    /// Tests answer through a `URLProtocol`.
    static var protocolClasses: [AnyClass]?

    private let request: URLRequest
    private let limit: TimeInterval
    private let largest: Int
    private let lock = NSLock()
    private var continuation: CheckedContinuation<OwnKeyReply, Error>?
    private var session: URLSession?
    private var response: HTTPURLResponse?
    private var received = Data()
    private var endedWith: Error?

    private init(_ request: URLRequest, limit: TimeInterval, largest: Int) {
        self.request = request
        self.limit = limit
        self.largest = largest
    }

    /// The whole answer within `limit` seconds. Cancelling the task cancels the request.
    /// `permit`: from when the request was allowed (`permit`); a `cancelAll` since then stops it.
    static func send(_ request: URLRequest, limit: TimeInterval, largest: Int = largestAnswer, permit: Int? = nil) async throws -> OwnKeyReply {
        let connection = OwnKeyConnection(request, limit: limit, largest: largest)
        guard running.add(connection, permit: permit) else { throw OwnKeyConnectionError.dropped }
        defer { running.remove(connection) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { connection.start($0) }
        } onCancel: {
            connection.end(.failure(CancellationError()))
        }
    }

    static func configuration(limit: TimeInterval) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = limit
        configuration.timeoutIntervalForResource = limit
        // iOS would name the app, its version and the person's languages here.
        configuration.httpAdditionalHeaders = ["User-Agent": "CFNetwork", "Accept-Language": "en", "Accept": "application/json"]
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        return configuration
    }

    private func start(_ continuation: CheckedContinuation<OwnKeyReply, Error>) {
        lock.lock()
        if let endedWith { // cancelled before it began
            lock.unlock()
            continuation.resume(throwing: endedWith)
            return
        }
        self.continuation = continuation
        let session = URLSession(configuration: Self.configuration(limit: limit), delegate: self, delegateQueue: nil)
        self.session = session
        // Still in the lock: `end` may invalidate the session from another thread, and asking an invalidated session for a
        // task raises an exception. Resuming a cancelled task is fine.
        let task = session.dataTask(with: request)
        lock.unlock()
        task.resume()
        // The session's own timeouts start again with every byte or are coarse: this one is the promise.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + limit) { [weak self] in
            self?.end(.failure(OwnKeyConnectionError.timedOut))
        }
    }

    /// The first end counts.
    private func end(_ result: Result<OwnKeyReply, Error>) {
        lock.lock()
        guard endedWith == nil else { return lock.unlock() }
        if case .failure(let error) = result { endedWith = error } else { endedWith = CancellationError() }
        let continuation = continuation
        let session = session
        self.continuation = nil
        self.session = nil
        received = Data()
        lock.unlock()
        session?.invalidateAndCancel() // also lets go of this object, its delegate
        continuation?.resume(with: result)
    }

    // MARK: Every request that is out

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var connections: [OwnKeyConnection] = []
        private var generation = 0

        func add(_ connection: OwnKeyConnection, permit: Int?) -> Bool {
            lock.withLock {
                guard permit == nil || permit == generation else { return false }
                connections.append(connection)
                return true
            }
        }
        func remove(_ connection: OwnKeyConnection) { lock.withLock { connections.removeAll { $0 === connection } } }
        var permit: Int { lock.withLock { generation } }
        /// Everything that is out, and no permit given so far counts any more.
        func takeAll() -> [OwnKeyConnection] {
            lock.withLock {
                generation &+= 1
                return connections
            }
        }
    }

    private static let running = Running()

    static var permit: Int { running.permit }

    /// The keyboard goes, or iOS wants memory back: nothing stays open. Never waits.
    static func cancelAll() {
        for connection in running.takeAll() { connection.end(.failure(OwnKeyConnectionError.dropped)) }
    }

    // MARK: URLSession

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard response.expectedContentLength <= Int64(largest) else {
            completionHandler(.cancel)
            return end(.failure(OwnKeyConnectionError.tooBig))
        }
        lock.withLock { self.response = response as? HTTPURLResponse }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let isTooBig = lock.withLock { () -> Bool in
            guard endedWith == nil else { return false }
            guard received.count + data.count <= largest else { return true }
            received.append(data)
            return false
        }
        if isTooBig { end(.failure(OwnKeyConnectionError.tooBig)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            end(.failure((error as? URLError)?.code == .timedOut ? OwnKeyConnectionError.timedOut : OwnKeyConnectionError.unreachable))
            return
        }
        let (response, data) = lock.withLock { (self.response ?? task.response as? HTTPURLResponse, received) }
        guard let response else { return end(.failure(OwnKeyConnectionError.unreachable)) }
        end(.success(OwnKeyReply(status: response.statusCode, retryAfter: response.value(forHTTPHeaderField: "Retry-After"), data: data)))
    }
}

// MARK: - The answer

enum OwnKeyAnswer {
    private struct Body: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { var content: String? }
            var message: Message?
            var finishReason: String?
            var error: Failure?

            enum CodingKeys: String, CodingKey { case message, error, finishReason = "finish_reason" }
        }

        /// OpenRouter sends errors with status 200 too, with the real status as the code. Others have words there.
        struct Failure: Decodable {
            var code: Int?

            enum CodingKeys: String, CodingKey { case code }

            init(from decoder: Decoder) throws {
                code = try? decoder.container(keyedBy: CodingKeys.self).decode(Int.self, forKey: .code)
            }
        }

        var choices: [Choice]?
        var error: Failure?
    }

    /// What the reply means: the text, or what went wrong.
    static func read(_ reply: OwnKeyReply, from provider: CleanupProvider, now: Date = Date()) -> Result<String, OwnKeyFailure> {
        guard reply.status == 200 else { return .failure(OwnKeyFailure(status: reply.status, reply: reply, provider: provider, now: now)) }
        guard let body = try? JSONDecoder().decode(Body.self, from: reply.data) else { return .failure(OwnKeyFailure(.unusable, status: 200)) }
        if let error = body.error ?? body.choices?.first?.error {
            return .failure(OwnKeyFailure(status: error.code ?? 502, reply: reply, provider: provider, now: now))
        }
        guard let choice = body.choices?.first, choice.finishReason == nil || choice.finishReason == "stop",
              let content = choice.message?.content else { return .failure(OwnKeyFailure(.unusable, status: 200)) }
        let text = withoutThinking(content).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .failure(OwnKeyFailure(.unusable, status: 200)) : .success(text)
    }

    /// Some models write their thinking in front of the answer.
    static func withoutThinking(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<think>") else { return text }
        guard let end = trimmed.range(of: "</think>") else { return "" }
        return String(trimmed[end.upperBound...])
    }

    /// The answer as plain text, or nil when it is far too long for a rewrite of `input`. A server's text goes into the
    /// person's message, so what can't be seen there goes: control characters, text direction overrides, tags, zero-width
    /// characters. Joiners and variation selectors stay where a script or an emoji needs them. Every kind of line break
    /// becomes "\n".
    static func plainText(_ answer: String, input: String) -> String? {
        let scalars = Array(answer.unicodeScalars)
        guard scalars.count <= 4 * input.unicodeScalars.count + 200 else { return nil }
        var kept = String.UnicodeScalarView()
        var last: Unicode.Scalar?
        func keep(_ scalar: Unicode.Scalar) {
            kept.append(scalar)
            last = scalar
        }
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            let next = index + 1 < scalars.count ? scalars[index + 1] : nil
            index += 1
            switch scalar.value {
            case 0x0D:
                if next?.value != 0x0A { keep("\n") }
            case 0x0A, 0x0B, 0x0C, 0x85, 0x2028, 0x2029:
                keep("\n")
            case 0x09:
                keep(" ")
            case 0x200C, 0x200D:
                let joinsLetters = last.map(usesJoiners) ?? false
                let joinsEmoji = scalar.value == 0x200D && last.map(endsEmoji) ?? false && next?.properties.isEmoji ?? false
                if joinsLetters || joinsEmoji { keep(scalar) }
            case 0xFE0E, 0xFE0F: // drawn as text or as an emoji; "1" and "#" only as keycaps
                if let last, last.properties.isEmoji, !last.isASCII || next?.value == 0x20E3 { keep(scalar) }
            case 0x180B...0x180D, 0x180F: // Mongolian's own variation selectors
                if last.map(usesJoiners) ?? false { keep(scalar) }
            case 0xFE00...0xFE0D, 0xE0100...0xE01EF:
                if last?.properties.isIdeographic == true { keep(scalar) }
            case 0x1F3F4: // England, Scotland and Wales are a black flag and tags
                keep(scalar)
                if let tags = flagTags.first(where: { scalars[index...].starts(with: $0) }) {
                    tags.forEach(keep)
                    index += tags.count
                }
            case 0x0600...0x0605, 0x06DD, 0x070F, 0x08E2: // signs of Arabic and Syriac that count as format characters
                keep(scalar)
            default:
                let isHidden = scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format
                    || scalar.properties.isDefaultIgnorableCodePoint
                if !isHidden { keep(scalar) }
            }
        }
        return String(kept)
    }

    private static let flagTags: [[Unicode.Scalar]] = ["gbeng", "gbsct", "gbwls"].map { name in
        name.unicodeScalars.compactMap { Unicode.Scalar(0xE0000 + $0.value) } + ["\u{E007F}"]
    }

    /// Letters of scripts that are written with joiners: Arabic, Syriac, the scripts of India and South East Asia, Mongolian.
    private static func usesJoiners(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0600...0x109F, 0x1780...0x18AF, 0xA800...0xABFF, 0xFB50...0xFDFF, 0xFE70...0xFEFC:
            return scalar.properties.isAlphabetic || scalar.properties.canonicalCombiningClass != .notReordered
        default:
            return false
        }
    }

    private static func endsEmoji(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0xFE0F || (scalar.properties.isEmoji && !scalar.isASCII)
    }

    /// `text` with no more line breaks than `input`, which has the ones the person said ("new line"): the rest are spaces.
    static func withoutAddedLineBreaks(_ text: String, input: String) -> String {
        var allowed = input.filter { $0 == "\n" }.count
        guard text.filter({ $0 == "\n" }).count > allowed else { return text }
        var result = ""
        for character in text {
            if character != "\n" {
                if character != " " || result.last != " " { result.append(character) }
            } else if allowed > 0 {
                allowed -= 1
                result.append(character)
            } else if result.last?.isWhitespace == false {
                result.append(" ")
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Seconds, or a date.
    static func retryAfter(_ value: String?, now: Date) -> TimeInterval? {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value) { return seconds.isFinite && seconds >= 0 ? seconds : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
    }
}

struct OwnKeyFailure: Error, Equatable {
    var outcome: OwnKeyOutcome
    var status: Int

    init(_ outcome: OwnKeyOutcome, status: Int = 0) {
        self.outcome = outcome
        self.status = status
    }

    init(status: Int, reply: OwnKeyReply, provider: CleanupProvider, now: Date) {
        self.status = status
        switch status {
        case 401: outcome = .keyRefused
        case 402: outcome = .noCredit
        // OpenRouter also sends 403 for one text its filters stopped, or a region: not a reason to stop for good.
        case 403: outcome = provider == .openRouter ? .requestRefused : .keyRefused
        case 404: outcome = .modelGone
        case 429: outcome = .limitReached(retryAfter: OwnKeyAnswer.retryAfter(reply.retryAfter, now: now))
        case 408, 498, 500...599: outcome = .unreachable
        case 400...499: outcome = .requestRefused
        default: outcome = .unusable // a redirect, or a success without an answer
        }
    }
}

// MARK: - The post-processor

/// Who tidied a text, for the app's Try It.
enum CleanupSource: Equatable {
    case provider(CleanupProvider), appleIntelligence, rules
}

/// Asks the person's provider, then Apple's model on this iPhone (`local`), and leaves the rules to whoever runs it
/// (`fallback(for:)`). Made for one dictation. Instructions, the output check and the finish are the local cleaner's.
final class OwnKeyCleaner: DictationPostProcessor {
    let local: DictationCleaner
    /// Nothing of this dictation may leave the iPhone (said in Incognito or a private field). Can be set at any time, on the
    /// main thread; every request asks right before it goes out.
    var staysOnPhone = false
    /// Asked right before every request. The keyboard has its own, stricter one.
    var mayLeavePhone: @MainActor () -> Bool = { !AppGroupConfig.isIncognitoActive }
    /// Line breaks only where the person said one, whatever the style: in this field one may send the message.
    var addsNoLineBreaks: @MainActor () -> Bool = { false }
    /// The provider's name while a request is out, nil once it ended.
    var onRequest: (@MainActor (CleanupProvider?) -> Void)?
    /// Whose text `process` gave back.
    private(set) var source: CleanupSource = .rules

    private let settings: OwnKeySettings
    private let store: OwnKeyStoring
    private let send: (URLRequest, TimeInterval, Int) async throws -> OwnKeyReply
    private let warmUp: () -> Void
    private let onDevice: (String) async throws -> String
    /// Seconds for this iPhone's own model. The tests have less time.
    var onDeviceLimit: (String) -> TimeInterval

    static let shortestLimit: TimeInterval = 3
    static let longestLimit: TimeInterval = 6

    init(local: DictationCleaner, settings: OwnKeySettings = OwnKeySettings(), store: OwnKeyStoring = KeychainOwnKeyStore(),
         send: @escaping (URLRequest, TimeInterval, Int) async throws -> OwnKeyReply = {
             try await OwnKeyConnection.send($0, limit: $1, permit: $2)
         },
         warmUp: (() -> Void)? = nil,
         onDevice: ((String) async throws -> String)? = nil) {
        self.local = local
        self.settings = settings
        self.store = store
        self.send = send
        self.warmUp = warmUp ?? { local.prepare() }
        self.onDevice = onDevice ?? { try await local.process($0) }
        onDeviceLimit = { local.timeLimit(for: $0) ?? Self.usualOnDeviceLimit }
    }

    var writesLowerCase: Bool { local.writesLowerCase }

    private var willAsk: Bool { !staysOnPhone && settings.active != nil && settings.health.mayAsk() }

    /// Apple's model warms up now only when it is the one to answer; else when a request goes out (`askProvider`).
    func prepare() {
        if !willAsk { local.prepare() }
    }

    func immediateResult(for transcript: String) -> String? { local.immediateResult(for: transcript) }

    func fallback(for transcript: String) -> String { local.fallback(for: transcript) }

    /// The longest it can take: the provider's time and then the on-device model's, so that a slow provider doesn't use up both.
    /// After a quick failure `process` itself ends sooner (`answerOnThisPhone`).
    func timeLimit(for transcript: String) -> TimeInterval? {
        guard willAsk else { return local.timeLimit(for: transcript) }
        return Self.providerLimit(for: transcript) + onDeviceLimit(transcript)
    }

    /// The view model's `cleanupTimeout`, which `DictationCleaner` means by nil.
    private static let usualOnDeviceLimit: TimeInterval = 4

    /// 3 s, and a second more per 40 words beyond 60.
    static func providerLimit(for transcript: String) -> TimeInterval {
        let words = transcript.split(whereSeparator: \.isWhitespace).count
        return min(longestLimit, shortestLimit + Double(max(0, words - 60)) / 40)
    }

    func process(_ transcript: String) async throws -> String {
        if let instant = local.immediateResult(for: transcript) {
            source = .rules
            return instant
        }
        if let text = try await askProvider(transcript) { return text }
        try Task.checkCancellation()
        let text = try await answerOnThisPhone(transcript)
        source = .appleIntelligence
        return text
    }

    /// Apple's model gets its usual time from now on, not also what the provider left of its own. Out of time throws, and
    /// whoever runs this uses the rules' text: an answer that comes later has nobody waiting for it.
    private func answerOnThisPhone(_ transcript: String) async throws -> String {
        let onDevice = onDevice
        let work = Task { try await onDevice(transcript) }
        let done = Task { _ = try? await work.value }
        let isInTime = await withTaskCancellationHandler {
            await OneShotSignal.wait(for: done, timeout: onDeviceLimit(transcript))
        } onCancel: {
            work.cancel()
        }
        guard isInTime else {
            work.cancel()
            throw DictationCleanerError.timedOut
        }
        return try await work.value
    }

    /// The provider's checked and finished text, or nil when this iPhone has to do it. Throws only when cancelled.
    private func askProvider(_ transcript: String) async throws -> String? {
        guard let configuration = settings.active, settings.health.mayAsk(), await permit(for: configuration) != nil else { return nil }
        let input = local.modelInput(for: transcript)
        guard input.count <= OwnKeyRequest.longestInput else { return nil }
        let start = Date()
        do {
            guard let key = try readKey(for: configuration.provider) else { throw OwnKeyFailure(.noKey) }
            // In case the provider doesn't answer. The model runs in a process of iOS's, and this is what every dictation did
            // before: a session with the instructions in this one.
            warmUp()
            let answer: String?
            do {
                answer = try await ask(configuration, key: key, input: input,
                                       until: start.addingTimeInterval(Self.providerLimit(for: transcript)))
            } catch {
                await onRequest?(nil)
                throw error
            }
            await onRequest?(nil)
            try Task.checkCancellation()
            guard let answer else { // private, turned off or changed since: nothing (more) was sent
                log(configuration, "not sent", since: start)
                return nil
            }
            let staysOnOneLine = await addsNoLineBreaks()
            guard let text = checked(answer, input: input, staysOnOneLine: staysOnOneLine) else {
                settings.note(.unusable, for: configuration)
                log(configuration, "answer not used", since: start)
                return nil
            }
            settings.note(.answered, for: configuration)
            log(configuration, "200", since: start)
            source = .provider(configuration.provider)
            // Again: finishing a bullet list puts every bullet on its own line.
            return staysOnOneLine ? OwnKeyAnswer.withoutAddedLineBreaks(text, input: input) : text
        } catch let failure as OwnKeyFailure {
            settings.note(failure.outcome, for: configuration)
            log(configuration, failure.status == 0 ? "no key" : "\(failure.status)", since: start)
        } catch let error as OwnKeyConnectionError {
            switch error {
            case .timedOut, .unreachable: settings.note(.unreachable, for: configuration)
            case .tooBig: settings.note(.unusable, for: configuration)
            case .dropped: break
            }
            log(configuration, "\(error)", since: start)
        } catch let error as OwnKeyStoreError {
            if case .failed = error { settings.note(.keyUnreadable, for: configuration) }
            log(configuration, "key \(error)", since: start) // `locked`, or the Keychain's status
        }
        return nil
    }

    /// May the words go out now? The one check, right before every request: this dictation, the field and Incognito as they are
    /// at this moment, and the settings unchanged since the key was read (consent, provider, model, key).
    @MainActor private func permit(for configuration: OwnKeyConfiguration) -> Int? {
        guard !staysOnPhone, mayLeavePhone(), settings.active == configuration else { return nil }
        return OwnKeyConnection.permit
    }

    /// The provider's answer as text that may replace the words. Only the styles that rewrite add line breaks, and not in a
    /// field where one may send. They go before the text is finished, which starts every line with a capital.
    private func checked(_ answer: String, input: String, staysOnOneLine: Bool) -> String? {
        guard var text = OwnKeyAnswer.plainText(answer, input: input) else { return nil }
        let isList = local.style == .bulletList // needs its lines to be checked as one
        if !DictationCleanupInstructions.restructures(local.style) || (staysOnOneLine && !isList) {
            text = OwnKeyAnswer.withoutAddedLineBreaks(text, input: input)
        }
        return local.accepted(text, input: input)
    }

    private func readKey(for provider: CleanupProvider) throws -> String? {
        #if DEBUG
        if OwnKeyDebugServer.base != nil {
            // The test server never gets the saved key, but whether this process can read it is worth knowing.
            let found = Result { try store.key(for: provider) != nil }
            AppGroupConfig.appendLog("Cleanup", "test server; a saved key can be read here: \((try? found.get()) == true ? "yes" : "no")")
            return OwnKeyDebugServer.key
        }
        #endif
        return try store.key(for: provider)
    }

    /// Once more without the reasoning options when a model picked from the list turns them down. Nil: it may not be sent.
    private func ask(_ configuration: OwnKeyConfiguration, key: String, input: String, until deadline: Date) async throws -> String? {
        func attempt(reasoningOptions: Bool) async throws -> String? {
            let left = deadline.timeIntervalSinceNow
            guard left > 0.2 else { throw OwnKeyConnectionError.timedOut }
            let body = OwnKeyRequest.body(for: configuration, instructions: local.instructions, prompt: local.prompt(for: input),
                                          answerTokens: OwnKeyRequest.answerTokens(for: input), reasoningOptions: reasoningOptions)
            let request = try OwnKeyRequest.make(configuration.provider.chatURL, key: key, body: body)
            await onRequest?(configuration.provider)
            guard let permit = await permit(for: configuration) else { return nil }
            let reply = try await send(request, left, permit)
            return try OwnKeyAnswer.read(reply, from: configuration.provider).get()
        }
        let hasOptions = OwnKeyRequest.reasoningEffort(for: configuration.model, provider: configuration.provider) != nil
            && !settings.skipsReasoningOptions(configuration)
        do {
            return try await attempt(reasoningOptions: hasOptions)
        } catch let failure as OwnKeyFailure where hasOptions && (failure.status == 400 || failure.status == 422) {
            guard let answer = try await attempt(reasoningOptions: false) else { return nil }
            settings.rememberSkipsReasoningOptions(configuration)
            return answer
        }
    }

    private func log(_ configuration: OwnKeyConfiguration, _ what: String, since start: Date) {
        AppGroupConfig.appendLog("Cleanup", "\(configuration.provider.title): \(what), \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    }

    /// The app's Try It: the same path, and who did it.
    func cleanOrFallback(_ transcript: String) async -> (text: String, source: CleanupSource) {
        do {
            let text = try await process(transcript)
            return (text, source)
        } catch {
            return (fallback(for: transcript), .rules)
        }
    }
}

// MARK: - The app's page

/// Turn On: checks the key, keeps it, and only then turns the provider on. When any step fails nothing has changed.
struct OwnKeySetup {
    enum Problem: Error, Equatable {
        case notAKey, keyGone, refused, limited, unreachable, notSaved, cancelled

        func message(for provider: CleanupProvider) -> String {
            switch self {
            case .notAKey: return "That doesn't look like a key. Copy it again, without spaces or line breaks inside."
            case .keyGone: return "The key is gone. Paste it again."
            case .refused: return "\(provider.title) refused this key."
            case .limited: return "\(provider.title) is limiting this key right now. Try again in a minute."
            case .unreachable: return "\(provider.title) couldn't be reached. Try again."
            case .notSaved: return "The key couldn't be saved on this iPhone, so \(provider.title) stays off."
            case .cancelled: return ""
            }
        }
    }

    var settings = OwnKeySettings()
    var store: OwnKeyStoring = KeychainOwnKeyStore()
    var check: (String, CleanupProvider) async -> OwnKeyCheck.Result = { await OwnKeyCheck.check($0, for: $1) }

    /// `pasted` nil: with the key saved before.
    func turnOn(_ provider: CleanupProvider, pasted: String?) async throws {
        let key: String
        if let pasted {
            guard let cleaned = OwnKeyText.cleaned(pasted) else { throw Problem.notAKey }
            key = cleaned
        } else {
            guard let saved = (try? store.key(for: provider)) ?? nil else { throw Problem.keyGone }
            key = saved
        }
        let result = await check(key, provider)
        // Left the page meanwhile: nothing was agreed to.
        guard !Task.isCancelled else { throw Problem.cancelled }
        switch result {
        case .works: break
        case .refused: throw Problem.refused
        case .limited: throw Problem.limited
        case .unreachable: throw Problem.unreachable
        }
        if pasted != nil {
            settings.markInstalled()
            guard (try? store.save(key, for: provider)) != nil else { throw Problem.notSaved }
        }
        settings.turnOn(provider)
    }
}

/// What the provider's page asks before anything is dictated. No text goes along.
enum OwnKeyCheck {
    enum Result: Equatable {
        case works, refused, limited, unreachable
    }

    static func check(_ key: String, for provider: CleanupProvider) async -> Result {
        guard let request = try? OwnKeyRequest.make(provider.keyCheckURL, key: key),
              let reply = try? await OwnKeyConnection.send(request, limit: 15, largest: largestList) else { return .unreachable }
        switch reply.status {
        case 200: return .works
        case 401, 403: return .refused
        case 429: return .limited
        default: return .unreachable
        }
    }

    /// OpenRouter's list is about 1 MB. Only the app reads it.
    static let largestList = 8 * 1024 * 1024

    /// The models the person can pick, by id. Nil: the list couldn't be read.
    static func models(for provider: CleanupProvider, key: String) async -> [String]? {
        guard let request = try? OwnKeyRequest.make(provider.modelsURL, key: key),
              let reply = try? await OwnKeyConnection.send(request, limit: 20, largest: largestList), reply.status == 200 else { return nil }
        return modelNames(in: reply.data)
    }

    static func modelNames(in data: Data) -> [String]? {
        struct List: Decodable {
            struct Model: Decodable {
                struct Architecture: Decodable {
                    var output: [String]?
                    enum CodingKeys: String, CodingKey { case output = "output_modalities" }
                }
                var id: String
                var active: Bool?
                var architecture: Architecture?
            }
            var data: [Model]
        }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else { return nil }
        // Speech, safety and search models can't rewrite text.
        let others = ["whisper", "guard", "orpheus", "tts", "embed", "rerank"]
        return list.data.filter { model in
            model.active != false && (model.architecture?.output.map { $0 == ["text"] } ?? true)
                && !others.contains { model.id.lowercased().contains($0) }
        }.map(\.id).sorted()
    }
}
