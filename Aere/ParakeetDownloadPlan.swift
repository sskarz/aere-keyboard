import CryptoKit
import Foundation

// The Parakeet download's pure parts, shared by the app (`ParakeetModelDownload`) and the unit tests: which requests
// are left, how a finished request lands on disk, how pieces become verified files, when to download at all, and what
// Home, Settings and onboarding say about it.
//
// How a download survives the app leaving the foreground or being killed:
// - Every file is fetched by a background `URLSession`, so it keeps going while Aere is suspended or closed by iOS.
// - Files over `pieceSize` (the 445 MB encoder) are fetched as 16 MiB HTTP Range pieces. Each piece is kept in the
//   staging folder as it lands, so a download stopped by a force quit, a reboot or a failed request loses at most the
//   pieces in flight, never the whole encoder.
// - A file's pieces are joined, then its size and (where Hugging Face publishes one) SHA-256 are checked before it
//   moves into the model's folder. The `.aere-complete` marker is written last, once every file is there.

/// One request of the model download: a whole small file, or one Range piece of a big one.
struct ParakeetDownloadPiece: Hashable, Sendable {
    let file: ParakeetModelFiles.File
    let index: Int
    let count: Int
    let offset: Int64
    let length: Int64
    var version: ParakeetModelVersion = .v2

    /// Stored as the task's `taskDescription`, so a relaunched app knows which tasks are already in flight. v2's ids
    /// are unchanged (a download in flight from an older build carries on); v3's are prefixed, since both models
    /// have files at the same paths.
    var id: String { (version == .v2 ? "" : "\(version.rawValue)/") + "\(file.path)#\(index)" }
    var url: URL { ParakeetModelFiles.url(for: file, version: version) }
    var isWholeFile: Bool { count == 1 }
    /// `Range` header value, nil for a whole file.
    var range: String? { isWholeFile ? nil : "bytes=\(offset)-\(offset + length - 1)" }
}

enum ParakeetDownloadError: LocalizedError, Equatable {
    case badResponse(String, Int)
    case wrongSize(String, Int64)
    case wrongHash(String)
    case unknownTask(String)

    var errorDescription: String? {
        switch self {
        case .badResponse(let path, let code): return "\(path): HTTP \(code)"
        case .wrongSize(let path, let size): return "\(path): \(size) bytes"
        case .wrongHash(let path): return "\(path): SHA-256 mismatch"
        case .unknownTask(let id): return "unknown task \(id)"
        }
    }

    /// The disk filled up: landing a piece, joining a file, or the system writing the download itself. Not a network
    /// failure and not a bad file, so it must not say "check your connection" or throw a good download away.
    static func isOutOfSpace(_ error: Error) -> Bool {
        let error = error as NSError
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)),
             (NSPOSIXErrorDomain, Int(EDQUOT)), (NSURLErrorDomain, NSURLErrorCannotWriteToFile):
            return true
        default:
            return (error.userInfo[NSUnderlyingErrorKey] as? Error).map(isOutOfSpace) ?? false
        }
    }
}

/// The model's files on disk: the final folder the keyboard reads, and the staging folder for pieces. Every method is
/// synchronous file work; the app calls them on one serial queue.
struct ParakeetDownloadLayout {
    var files: [ParakeetModelFiles.File]
    var directory: URL
    var staging: URL
    var pieceSize: Int64
    /// Writes one chunk while joining a file's pieces (tests stand in a full disk here).
    var write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }
    var version: ParakeetModelVersion = .v2

    static let defaultPieceSize: Int64 = 16 << 20

    static var standard: ParakeetDownloadLayout { standard(for: .v2) }

    static func standard(for version: ParakeetModelVersion) -> ParakeetDownloadLayout {
        ParakeetDownloadLayout(files: ParakeetModelFiles.files(for: version),
                               directory: ParakeetModelStore.directory(for: version),
                               staging: ParakeetModelStore.stagingDirectory(for: version), pieceSize: defaultPieceSize,
                               version: version)
    }

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    func pieces(of file: ParakeetModelFiles.File) -> [ParakeetDownloadPiece] {
        guard file.size > pieceSize else {
            return [ParakeetDownloadPiece(file: file, index: 0, count: 1, offset: 0, length: file.size, version: version)]
        }
        let count = Int((file.size + pieceSize - 1) / pieceSize)
        return (0..<count).map { index in
            let offset = Int64(index) * pieceSize
            return ParakeetDownloadPiece(file: file, index: index, count: count, offset: offset,
                                         length: min(pieceSize, file.size - offset), version: version)
        }
    }

    var allPieces: [ParakeetDownloadPiece] { files.flatMap(pieces(of:)) }

    func piece(id: String) -> ParakeetDownloadPiece? { allPieces.first { $0.id == id } }

    func finalURL(_ file: ParakeetModelFiles.File) -> URL { directory.appendingPathComponent(file.path) }
    /// A whole file in staging: joined from its pieces, or sent whole by a server that ignored the Range.
    func joinedURL(_ file: ParakeetModelFiles.File) -> URL { staging.appendingPathComponent(file.path) }
    func pieceURL(_ piece: ParakeetDownloadPiece) -> URL {
        piece.isWholeFile ? joinedURL(piece.file) : staging.appendingPathComponent("\(piece.file.path).part\(piece.index)")
    }

    static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? -1
    }

    /// In the model's folder at its full size (checked when it was moved there).
    func isFinal(_ file: ParakeetModelFiles.File) -> Bool { Self.size(of: finalURL(file)) == file.size }

    private func isStaged(_ piece: ParakeetDownloadPiece) -> Bool {
        if Self.size(of: joinedURL(piece.file)) == piece.file.size { return true }
        return !piece.isWholeFile && Self.size(of: pieceURL(piece)) == piece.length
    }

    /// The requests still to make: not in the model's folder, not staged, and not already running.
    func remainingPieces(inFlight: Set<String>) -> [ParakeetDownloadPiece] {
        files.filter { !isFinal($0) }.flatMap(pieces(of:)).filter { !inFlight.contains($0.id) && !isStaged($0) }
    }

    /// A joined file of the wrong size is what's left of a join that stopped (the disk filled up, or the app was
    /// killed mid-join). It's never used (the next join starts over) but holds space, which the free-space check then
    /// counts against the download. Only call it when no join can be running (at launch).
    func discardPartialJoins() {
        for file in files where !isFinal(file) {
            let size = Self.size(of: joinedURL(file))
            if size >= 0, size != file.size { try? FileManager.default.removeItem(at: joinedURL(file)) }
        }
    }

    /// Bytes already kept: finished files plus staged pieces.
    func bytesOnDisk() -> Int64 {
        files.reduce(0) { sum, file in
            if isFinal(file) || Self.size(of: joinedURL(file)) == file.size { return sum + file.size }
            return sum + pieces(of: file).filter(isStaged).reduce(0) { $0 + $1.length }
        }
    }

    /// Keeps a finished request's temporary file (it must move before the delegate callback returns). A 206 must be
    /// exactly the piece; a 200 must be the whole file (a server that ignored the Range sends it all, which is kept).
    func accept(downloaded temporary: URL, piece: ParakeetDownloadPiece, statusCode: Int) throws {
        defer { try? FileManager.default.removeItem(at: temporary) }
        let got = Self.size(of: temporary)
        let destination: URL
        switch statusCode {
        case 206 where !piece.isWholeFile:
            guard got == piece.length else { throw ParakeetDownloadError.wrongSize(piece.id, got) }
            destination = pieceURL(piece)
        case 200:
            guard got == piece.file.size else { throw ParakeetDownloadError.wrongSize(piece.id, got) }
            destination = joinedURL(piece.file)
        default:
            throw ParakeetDownloadError.badResponse(piece.id, statusCode)
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            // A move that copies (another volume) and runs out of space can leave part of the file behind.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// Joins every file whose pieces are all staged, checks its size and SHA-256, and moves it into the model's
    /// folder. A file that fails the check is thrown away with its pieces (it downloads again) and the error thrown
    /// after the other files are handled. `verifying` is called before hashing a big file.
    @discardableResult
    func assembleReady(verifying: (ParakeetModelFiles.File) -> Void = { _ in }) throws -> [String] {
        var moved: [String] = []
        var failure: Error?
        for file in files where !isFinal(file) {
            let joined = joinedURL(file)
            let parts = pieces(of: file)
            if Self.size(of: joined) != file.size {
                guard parts.count > 1, parts.allSatisfy(isStaged) else { continue }
                do {
                    try join(parts, into: joined)
                } catch {
                    // Out of space, say: the pieces stay for the next try; the half-joined copy goes, so it doesn't
                    // hold on to the space that ran out.
                    try? FileManager.default.removeItem(at: joined)
                    failure = failure ?? error
                    continue
                }
            }
            do {
                if file.size > 50_000_000 { verifying(file) }
                try verify(joined, file)
                let destination = finalURL(file)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: joined, to: destination)
                for part in parts where !part.isWholeFile { try? FileManager.default.removeItem(at: pieceURL(part)) }
                moved.append(file.path)
            } catch {
                try? FileManager.default.removeItem(at: joined)
                for part in parts where !part.isWholeFile { try? FileManager.default.removeItem(at: pieceURL(part)) }
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
        return moved
    }

    private func join(_ parts: [ParakeetDownloadPiece], into joined: URL) throws {
        try FileManager.default.createDirectory(at: joined.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: joined)
        FileManager.default.createFile(atPath: joined.path, contents: nil)
        let output = try FileHandle(forWritingTo: joined)
        defer { try? output.close() }
        for part in parts {
            let input = try FileHandle(forReadingFrom: pieceURL(part))
            defer { try? input.close() }
            while try Self.withChunk(of: input, { try write(output, $0) }) {}
        }
    }

    /// Reads the next 4 MB of `handle` and hands it to `body`; false at the end of the file. `read(upToCount:)`
    /// returns an autoreleased buffer, so without a pool per chunk a loop over the 445 MB encoder keeps every chunk
    /// until the file queue's block ends (the join and the hash together held about 850 MB).
    private static func withChunk(of handle: FileHandle, _ body: (Data) throws -> Void) throws -> Bool {
        try autoreleasepool {
            guard let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
            try body(chunk)
            return true
        }
    }

    private func verify(_ url: URL, _ file: ParakeetModelFiles.File) throws {
        let got = Self.size(of: url)
        guard got == file.size else { throw ParakeetDownloadError.wrongSize(file.path, got) }
        if let expected = file.sha256, try Self.sha256(of: url) != expected {
            throw ParakeetDownloadError.wrongHash(file.path)
        }
    }

    /// Streams the file through SHA-256, 4 MB at a time.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while try withChunk(of: handle, { hasher.update(data: $0) }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Once every file is in the model's folder: drops the staging folder and writes the marker, last. True when the
    /// model is complete.
    @discardableResult
    func markCompleteIfDone() -> Bool {
        if ParakeetModelStore.isComplete(directory) { return true }
        guard files.allSatisfy(isFinal) else { return false }
        try? FileManager.default.removeItem(at: staging)
        ParakeetModelStore.markComplete(directory)
        return ParakeetModelStore.isComplete(directory)
    }
}

// MARK: - When to download

/// What the person said about downloading, in the App Group (`KeyboardParakeetSettings.defaults`).
enum ParakeetDownloadConsent: String, Equatable {
    /// "Use Apple for Now": no download until they ask (Home and Settings offer it).
    case later
    /// Asked on Wi-Fi: downloads on Wi-Fi only, and waits if the iPhone moves to cellular.
    case wifi
    /// Asked on cellular, or "Download Now" while waiting for Wi-Fi.
    case anyNetwork

    static let key = "dictation.parakeet.downloadConsent"

    static func load(_ defaults: UserDefaults = AppGroupConfig.defaults) -> ParakeetDownloadConsent? {
        defaults.string(forKey: key).flatMap(ParakeetDownloadConsent.init(rawValue:))
    }

    static func store(_ consent: ParakeetDownloadConsent?, _ defaults: UserDefaults = AppGroupConfig.defaults) {
        if let consent { defaults.set(consent.rawValue, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}

enum ParakeetDownloadPolicy {
    enum Decision: Equatable {
        case start(allowsCellular: Bool)
        /// Apple chosen, the iPhone doesn't qualify, or it's downloaded.
        case notWanted
        /// "Use Apple for Now".
        case later
        /// First run: onboarding's speech step asks first.
        case waitingForOnboarding
        case lowSpace(needed: Int64, free: Int64)
    }

    /// Free space a download needs now: the files left, the keyboard's compiled copy and room to spare
    /// (`ParakeetModelFiles.freeSpaceNeeded` in all, less what's already on disk).
    static func spaceNeeded(bytesOnDisk: Int64) -> Int64 {
        max(ParakeetModelFiles.freeSpaceNeeded - bytesOnDisk, ParakeetModelFiles.compiledCopyBytes)
    }

    /// - Never chosen and never asked (existing users, and anyone who left onboarding before its speech step): starts
    ///   on its own, on Wi-Fi only, once onboarding is over.
    /// - Parakeet picked in Settings before this consent existed: as before, on any network.
    /// - A migration (one model in use, the other wanted: `ParakeetMigration`) downloads in the background as the
    ///   first download did: on Wi-Fi only unless the person allowed cellular, never while they said "later", and
    ///   only where the iPhone can run Parakeet at all.
    static func decide(plan: KeyboardParakeetPlan, choice: KeyboardSpeechEngine?, consent: ParakeetDownloadConsent?,
                       onboardingDone: Bool, freeBytes: Int64?, bytesOnDisk: Int64,
                       migration: ParakeetMigration? = nil) -> Decision {
        let migrating = migration.map { $0.isMigrating && $0.downloadsTarget } ?? false
        if migrating, migrationAllowed(plan) {
            if consent == .later { return .later }
            let needed = spaceNeeded(bytesOnDisk: bytesOnDisk)
            if let freeBytes, freeBytes < needed { return .lowSpace(needed: needed, free: freeBytes) }
            return .start(allowsCellular: consent == .anyNetwork)
        }
        guard plan.wantsDownload else { return .notWanted }
        let allowsCellular: Bool
        switch consent {
        case .later: return .later
        case .wifi: allowsCellular = false
        case .anyNetwork: allowsCellular = true
        case nil:
            if choice == .parakeet {
                allowsCellular = true
            } else {
                guard onboardingDone else { return .waitingForOnboarding }
                allowsCellular = false
            }
        }
        let needed = spaceNeeded(bytesOnDisk: bytesOnDisk)
        if let freeBytes, freeBytes < needed { return .lowSpace(needed: needed, free: freeBytes) }
        return .start(allowsCellular: allowsCellular)
    }

    /// The plans under which a migration may download: the person didn't choose Apple, and the iPhone and its
    /// keyboard can run Parakeet (a model is in use, or v2 is in but can't write the only languages enabled).
    static func migrationAllowed(_ plan: KeyboardParakeetPlan) -> Bool {
        switch plan {
        case .ready, .unmeasured, .notEnglish, .awaitingDownload: return true
        case .off, .deviceTooSmall, .osTooOld, .keyboardTooSmall: return false
        }
    }
}

// MARK: - What the app shows

/// The download's progress as the app shows it.
enum ParakeetDownloadPhase: Equatable {
    case idle
    /// Share of the bytes kept so far.
    case downloading(Double)
    /// Requests queued for Wi-Fi only while the iPhone is on cellular.
    case waitingForWiFi
    /// Requests queued with no connection.
    case waitingForConnection
    case verifying
    case failed(Failure)

    enum Failure: Equatable {
        case lowSpace(needed: Int64, free: Int64)
        case network
        case badFile
    }

    var isActive: Bool {
        switch self {
        case .downloading, .waitingForWiFi, .waitingForConnection, .verifying: return true
        case .idle, .failed: return false
        }
    }
}

/// The speech-model status on Home, in Settings › Dictation and in onboarding: one derivation, so they always agree.
struct ParakeetStatus: Equatable {
    enum Tone: Equatable { case ok, warning, neutral }
    enum Action: Equatable {
        /// Start (or restart) the download.
        case download
        /// Waiting for Wi-Fi: download on cellular now.
        case downloadNow
        /// Stop for now ("Use Apple for Now").
        case stop
    }

    var title: String
    var tag: String
    var tone: Tone
    var detail: String
    var actions: [Action] = []
    /// 0…1 while downloading.
    var progress: Double?

    static let size = ByteCountFormatter.string(fromByteCount: ParakeetModelFiles.totalBytes, countStyle: .file)

    /// The download's size for a version (464.4 MB for v2, 483.1 MB for v3).
    static func size(of version: ParakeetModelVersion) -> String {
        ByteCountFormatter.string(fromByteCount: ParakeetModelFiles.totalBytes(for: version), countStyle: .file)
    }

    static func gigabytes(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    /// `migration`: one model in use while the other downloads (`ParakeetMigration`). Nil, or no migration, says
    /// exactly what it said before multilingual dictation.
    static func resolve(plan: KeyboardParakeetPlan, download: ParakeetDownloadPhase, consent: ParakeetDownloadConsent?,
                        keyboard: KeyboardParakeetSettings.KeyboardState?, detail: String,
                        migration: ParakeetMigration? = nil) -> ParakeetStatus {
        if let migration, let status = migrating(migration, plan: plan, download: download) { return status }
        // A first download of the multilingual model says its own size.
        let size: String = { if case .fresh(let version)? = migration { return Self.size(of: version) }; return Self.size }()
        let mb = KeyboardParakeetBudget.megabyte
        let apple = "Apple writes your text."
        switch plan {
        case .off:
            return ParakeetStatus(title: "Apple", tag: "Your choice", tone: .neutral,
                                  detail: "You chose Apple's speech. Parakeet is faster: pick it in Dictation.")
        case .deviceTooSmall:
            return ParakeetStatus(title: "Apple", tag: "Not on this iPhone", tone: .neutral,
                                  detail: "Parakeet needs an iPhone with 6 GB of memory. \(apple)")
        case .osTooOld:
            return ParakeetStatus(title: "Apple", tag: "Not on this iPhone", tone: .neutral,
                                  detail: "Parakeet needs iOS \(KeyboardParakeetSettings.minimumOSMajor) or later. \(apple)")
        case .notEnglish:
            return ParakeetStatus(title: "Apple", tag: "English only", tone: .neutral,
                                  detail: "Parakeet only does English. \(apple)")
        case .keyboardTooSmall(let limit):
            return ParakeetStatus(title: "Apple", tag: "Using Apple", tone: .warning,
                                  detail: "iOS gives the keyboard \(limit / mb) MB; Parakeet needs \(KeyboardParakeetBudget.requiredLimit / mb) MB. \(apple)")
        case .awaitingDownload:
            switch download {
            case .downloading(let fraction):
                return ParakeetStatus(title: "Parakeet", tag: "\(Int(fraction * 100))%", tone: .neutral,
                                      detail: "Downloading \(size). It keeps going if you leave the app. Apple writes your text until it's ready.",
                                      actions: [.stop], progress: fraction)
            case .waitingForWiFi:
                return ParakeetStatus(title: "Parakeet", tag: "Waiting for Wi-Fi", tone: .neutral,
                                      detail: "Downloads \(size) on Wi-Fi. Apple writes your text until then.",
                                      actions: [.downloadNow, .stop])
            case .waitingForConnection:
                return ParakeetStatus(title: "Parakeet", tag: "No connection", tone: .neutral,
                                      detail: "The download picks up when you're online. Apple writes your text until then.",
                                      actions: [.stop])
            case .verifying:
                return ParakeetStatus(title: "Parakeet", tag: "Checking", tone: .neutral,
                                      detail: "Checking the download.", progress: 1)
            case .failed(.lowSpace(let needed, let free)) where free >= needed:
                // The disk filled up during the download although iOS reported room (space it counts as freeable).
                return ParakeetStatus(title: "Apple", tag: "Needs space", tone: .warning,
                                      detail: "This iPhone ran out of space while Parakeet downloaded. Free up \(gigabytes(needed)), then tap Download; it carries on from where it stopped. \(apple)",
                                      actions: [.download])
            case .failed(.lowSpace(let needed, let free)):
                return ParakeetStatus(title: "Apple", tag: "Needs space", tone: .warning,
                                      detail: "Parakeet needs \(gigabytes(needed)) free; this iPhone has \(gigabytes(free)). \(apple)",
                                      actions: [.download])
            case .failed(.network), .failed(.badFile):
                return ParakeetStatus(title: "Apple", tag: "Stopped", tone: .warning,
                                      detail: "Parakeet didn't finish downloading. Check your connection and try again. \(apple)",
                                      actions: [.download])
            case .idle:
                if consent == .later {
                    return ParakeetStatus(title: "Apple", tag: "Not downloaded", tone: .neutral,
                                          detail: "Parakeet is faster and runs on this iPhone. \(size) · Wi-Fi recommended.",
                                          actions: [.download])
                }
                return ParakeetStatus(title: "Apple", tag: "Not downloaded", tone: .neutral,
                                      detail: "Parakeet downloads \(size) on Wi-Fi. \(apple)", actions: [.download])
            }
        case .unmeasured, .ready:
            switch keyboard {
            case .preparing:
                return ParakeetStatus(title: "Parakeet", tag: "Getting ready", tone: .neutral,
                                      detail: "The keyboard is getting Parakeet ready. The first time takes about 15 seconds. Apple writes your text meanwhile.")
            case .ready:
                return ParakeetStatus(title: "Parakeet", tag: "Ready", tone: .ok,
                                      detail: "Parakeet writes your text. Recordings over 90 seconds use Apple.")
            case .unavailable:
                return ParakeetStatus(title: "Apple", tag: "Using Apple", tone: .warning,
                                      detail: "The keyboard can't use Parakeet right now\(detail.isEmpty ? "" : " (\(detail))"). \(apple)")
            case nil:
                return ParakeetStatus(title: "Parakeet", tag: "Downloaded", tone: .ok,
                                      detail: "The keyboard gets Parakeet ready the next time it opens. The first time takes about 15 seconds; Apple writes your text until then.")
            }
        }
    }

    /// What a migration says: the model in use keeps writing, the other one downloads beside it.
    static func migrating(_ migration: ParakeetMigration, plan: KeyboardParakeetPlan,
                          download: ParakeetDownloadPhase) -> ParakeetStatus? {
        guard ParakeetDownloadPolicy.migrationAllowed(plan) else { return nil }
        let inUse: String
        let next: String
        switch migration {
        case .downloading(let from, let to), .failed(let from, let to), .verified(let from, let to):
            inUse = from == .v2 ? "Parakeet writes your English" : "The multilingual Parakeet writes your text"
            next = to == .v3 ? "the multilingual model for your other languages" : "Parakeet's English model"
            if case .verified = migration {
                return ParakeetStatus(title: "Parakeet", tag: "Switching", tone: .ok,
                                      detail: "\(next.prefix(1).uppercased() + next.dropFirst()) is downloaded. The keyboard switches to it the next time it opens.")
            }
            let size = Self.size(of: to)
            switch download {
            case .downloading(let fraction):
                return ParakeetStatus(title: "Parakeet", tag: "\(Int(fraction * 100))%", tone: .neutral,
                                      detail: "\(inUse). Downloading \(next) (\(size)); Apple writes the rest until it's ready.",
                                      actions: [.stop], progress: fraction)
            case .waitingForWiFi:
                return ParakeetStatus(title: "Parakeet", tag: "Waiting for Wi-Fi", tone: .neutral,
                                      detail: "\(inUse). \(next.prefix(1).uppercased() + next.dropFirst()) (\(size)) downloads on Wi-Fi.",
                                      actions: [.downloadNow, .stop])
            case .verifying:
                return ParakeetStatus(title: "Parakeet", tag: "Checking", tone: .neutral,
                                      detail: "\(inUse). Checking the download.", progress: 1)
            case .failed(.lowSpace(let needed, _)):
                return ParakeetStatus(title: "Parakeet", tag: "Needs space", tone: .warning,
                                      detail: "\(inUse). \(next.prefix(1).uppercased() + next.dropFirst()) needs \(gigabytes(needed)) free.",
                                      actions: [.download])
            case .failed, .waitingForConnection, .idle:
                return ParakeetStatus(title: "Parakeet", tag: "Ready", tone: .ok,
                                      detail: "\(inUse). \(next.prefix(1).uppercased() + next.dropFirst()) (\(size)) downloads on Wi-Fi; it carries on where it stopped.",
                                      actions: [.download])
            }
        case .fresh, .current, .cleanup:
            return nil
        }
    }
}
