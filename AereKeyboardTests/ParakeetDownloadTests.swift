import CryptoKit
import XCTest

/// The Parakeet download's pure parts (`Aere/ParakeetDownloadPlan.swift`): the Range pieces, landing a
/// finished request, resuming after an interruption, joining and checking files, the marker written last, when the
/// app downloads on its own, and what Home and Settings say.
final class ParakeetDownloadTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ParakeetDownloadTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: A small fake model

    private struct Fake {
        let layout: ParakeetDownloadLayout
        let contents: [String: Data]
    }

    private static func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// A 10-byte "encoder" in 4-byte pieces (4 + 4 + 2), a 3-byte hashed file and an unhashed vocabulary.
    private func fake() -> Fake {
        let encoder = Data("0123456789".utf8)
        let decoder = Data("abc".utf8)
        let vocab = Data("{}".utf8)
        let files = [
            ParakeetModelFiles.File(path: "Encoder.mlmodelc/weights/weight.bin", size: 10, sha256: Self.sha(encoder)),
            ParakeetModelFiles.File(path: "Decoder.mlmodelc/weights/weight.bin", size: 3, sha256: Self.sha(decoder)),
            ParakeetModelFiles.File(path: "parakeet_vocab.json", size: 2, sha256: nil),
        ]
        let layout = ParakeetDownloadLayout(files: files, directory: root.appendingPathComponent("model"),
                                            staging: root.appendingPathComponent("model.partial"), pieceSize: 4)
        return Fake(layout: layout, contents: [files[0].path: encoder, files[1].path: decoder, files[2].path: vocab])
    }

    /// What the server sends for a piece: its byte range (206), or the whole file (200).
    private func response(_ fake: Fake, _ piece: ParakeetDownloadPiece, whole: Bool = false) throws -> URL {
        let data = fake.contents[piece.file.path]!
        let body = whole ? data : data.subdata(in: Int(piece.offset)..<Int(piece.offset + piece.length))
        let url = root.appendingPathComponent("tmp-\(UUID().uuidString)")
        try body.write(to: url)
        return url
    }

    private func land(_ fake: Fake, _ piece: ParakeetDownloadPiece) throws {
        try fake.layout.accept(downloaded: try response(fake, piece), piece: piece,
                               statusCode: piece.isWholeFile ? 200 : 206)
    }

    // MARK: Pieces

    func testTheRealEncoderIsFetchedInRangePiecesAndSmallFilesWhole() {
        let layout = ParakeetDownloadLayout.standard
        let encoder = ParakeetModelFiles.files.first { $0.path == "Encoder.mlmodelc/weights/weight.bin" }!
        let pieces = layout.pieces(of: encoder)
        XCTAssertEqual(pieces.count, 27, "445 MB in 16 MiB pieces")
        XCTAssertEqual(pieces.reduce(0) { $0 + $1.length }, encoder.size)
        for (a, b) in zip(pieces, pieces.dropFirst()) { XCTAssertEqual(a.offset + a.length, b.offset, "contiguous") }
        XCTAssertEqual(pieces[0].range, "bytes=0-16777215")
        XCTAssertEqual(pieces.last?.range, "bytes=\(pieces.last!.offset)-\(encoder.size - 1)")
        XCTAssertEqual(layout.allPieces.reduce(0) { $0 + $1.length }, ParakeetModelFiles.totalBytes)
        let vocabulary = ParakeetModelFiles.files.first { $0.path == "parakeet_vocab.json" }!
        XCTAssertEqual(layout.pieces(of: vocabulary).count, 1)
        XCTAssertNil(layout.pieces(of: vocabulary)[0].range, "small files are one plain request")
        XCTAssertEqual(Set(layout.allPieces.map(\.id)).count, layout.allPieces.count, "task ids are unique")
        XCTAssertEqual(layout.piece(id: pieces[3].id), pieces[3])
    }

    // MARK: Landing a request

    func testAPieceMustBeExactlyItsRange() throws {
        let fake = fake()
        let piece = fake.layout.pieces(of: fake.layout.files[0])[1]
        let short = root.appendingPathComponent("short")
        try Data("45".utf8).write(to: short)
        XCTAssertThrowsError(try fake.layout.accept(downloaded: short, piece: piece, statusCode: 206))
        XCTAssertFalse(FileManager.default.fileExists(atPath: short.path), "a rejected download is deleted")
        XCTAssertThrowsError(try fake.layout.accept(downloaded: try response(fake, piece), piece: piece, statusCode: 404)) {
            XCTAssertEqual($0 as? ParakeetDownloadError, .badResponse(piece.id, 404))
        }
        try land(fake, piece)
        XCTAssertEqual(fake.layout.remainingPieces(inFlight: []).map(\.id).contains(piece.id), false)
    }

    func testAServerThatIgnoresTheRangeStillCounts() throws {
        let fake = fake()
        let piece = fake.layout.pieces(of: fake.layout.files[0])[2]
        try fake.layout.accept(downloaded: try response(fake, piece, whole: true), piece: piece, statusCode: 200)
        XCTAssertTrue(fake.layout.remainingPieces(inFlight: []).allSatisfy { $0.file != fake.layout.files[0] },
                      "the whole encoder arrived at once")
        try fake.layout.assembleReady()
        XCTAssertTrue(fake.layout.isFinal(fake.layout.files[0]))
    }

    // MARK: The disk fills up

    /// Seen in the simulator with the model folder on a 600 MB disk image: joining the encoder's pieces ran out of
    /// space, the half-joined copy (146 MB) stayed behind, and the app said the file "failed its check" and then
    /// "Check your connection". Now the pieces stay, the half-joined copy goes, the marker isn't written, and the error
    /// is recognized as out of space.
    func testAJoinThatRunsOutOfSpaceKeepsThePiecesAndLeavesNoPartialFile() throws {
        var layout = fake().layout
        let contents = fake().contents
        for piece in layout.allPieces {
            let data = contents[piece.file.path]!
            let url = root.appendingPathComponent("tmp-\(UUID().uuidString)")
            try (piece.isWholeFile ? data : data.subdata(in: Int(piece.offset)..<Int(piece.offset + piece.length))).write(to: url)
            try layout.accept(downloaded: url, piece: piece, statusCode: piece.isWholeFile ? 200 : 206)
        }
        var written = 0
        layout.write = { handle, chunk in
            written += 1
            guard written < 2 else { throw CocoaError(.fileWriteOutOfSpace) }
            try handle.write(contentsOf: chunk)
        }
        XCTAssertThrowsError(try layout.assembleReady()) {
            XCTAssertTrue(ParakeetDownloadError.isOutOfSpace($0), "\($0)")
        }
        let encoder = layout.files[0]
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.joinedURL(encoder).path), "no half-joined copy")
        XCTAssertFalse(layout.isFinal(encoder))
        XCTAssertTrue(layout.remainingPieces(inFlight: []).isEmpty, "every piece is still kept: nothing downloads again")
        XCTAssertFalse(layout.markCompleteIfDone(), "no marker")
        XCTAssertFalse(ParakeetModelStore.isComplete(layout.directory))

        // Space again: the same pieces join and the model completes.
        layout.write = { try $0.write(contentsOf: $1) }
        try layout.assembleReady()
        XCTAssertTrue(layout.markCompleteIfDone())
    }

    func testAJoinLeftHalfWayIsDiscardedAtLaunch() throws {
        let layout = fake().layout
        let encoder = layout.files[0]
        for folder in ["Encoder.mlmodelc/weights", "Decoder.mlmodelc/weights"] {
            try FileManager.default.createDirectory(at: layout.staging.appendingPathComponent(folder),
                                                    withIntermediateDirectories: true)
        }
        try Data("0123".utf8).write(to: layout.joinedURL(encoder))
        try Data("ab".utf8).write(to: layout.joinedURL(layout.files[1])) // a whole file that's short too
        layout.discardPartialJoins()
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.joinedURL(encoder).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.joinedURL(layout.files[1]).path))
    }

    func testOutOfSpaceErrorsAreToldApartFromNetworkAndBadFiles() {
        XCTAssertTrue(ParakeetDownloadError.isOutOfSpace(CocoaError(.fileWriteOutOfSpace)))
        XCTAssertTrue(ParakeetDownloadError.isOutOfSpace(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))))
        XCTAssertTrue(ParakeetDownloadError.isOutOfSpace(URLError(.cannotWriteToFile)))
        XCTAssertTrue(ParakeetDownloadError.isOutOfSpace(NSError(
            domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])))
        XCTAssertFalse(ParakeetDownloadError.isOutOfSpace(URLError(.networkConnectionLost)))
        XCTAssertFalse(ParakeetDownloadError.isOutOfSpace(URLError(.notConnectedToInternet)))
        XCTAssertFalse(ParakeetDownloadError.isOutOfSpace(ParakeetDownloadError.wrongHash("x")))
    }

    // MARK: Resume

    func testAnInterruptedDownloadResumesWithOnlyWhatsMissing() throws {
        let fake = fake()
        let encoderPieces = fake.layout.pieces(of: fake.layout.files[0])
        XCTAssertEqual(fake.layout.remainingPieces(inFlight: []).count, 5)
        try land(fake, encoderPieces[0])
        try land(fake, encoderPieces[2])
        // The app is killed here. A new launch reads only what's on disk, plus the tasks iOS still runs.
        let relaunched = ParakeetDownloadLayout(files: fake.layout.files, directory: fake.layout.directory,
                                                staging: fake.layout.staging, pieceSize: 4)
        XCTAssertEqual(relaunched.bytesOnDisk(), 6)
        XCTAssertEqual(relaunched.remainingPieces(inFlight: []).map(\.id),
                       [encoderPieces[1].id, "Decoder.mlmodelc/weights/weight.bin#0", "parakeet_vocab.json#0"])
        XCTAssertEqual(relaunched.remainingPieces(inFlight: [encoderPieces[1].id]).count, 2, "running tasks aren't asked twice")
        try relaunched.assembleReady()
        XCTAssertFalse(relaunched.isFinal(relaunched.files[0]), "not joined while a piece is missing")
    }

    // MARK: Joining, checking, the marker

    func testFilesAreJoinedCheckedAndMarkedCompleteLast() throws {
        let fake = fake()
        var verified: [String] = []
        for piece in fake.layout.allPieces where piece.file.path != "parakeet_vocab.json" { try land(fake, piece) }
        let moved = try fake.layout.assembleReady { verified.append($0.path) }
        XCTAssertEqual(Set(moved), ["Encoder.mlmodelc/weights/weight.bin", "Decoder.mlmodelc/weights/weight.bin"])
        XCTAssertTrue(verified.isEmpty, "only big files report the slow hash")
        XCTAssertEqual(try Data(contentsOf: fake.layout.finalURL(fake.layout.files[0])), fake.contents[fake.layout.files[0].path])
        XCTAssertFalse(fake.layout.markCompleteIfDone(), "a file is still missing: no marker")
        XCTAssertFalse(ParakeetModelStore.isComplete(fake.layout.directory))

        try land(fake, fake.layout.pieces(of: fake.layout.files[2])[0])
        try fake.layout.assembleReady()
        XCTAssertTrue(fake.layout.markCompleteIfDone())
        XCTAssertTrue(ParakeetModelStore.isComplete(fake.layout.directory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.layout.staging.path), "staging is cleared")
        XCTAssertEqual(fake.layout.remainingPieces(inFlight: []), [])
        XCTAssertEqual(fake.layout.bytesOnDisk(), fake.layout.totalBytes)
    }

    func testAFileThatFailsItsHashIsThrownAwayAndAskedForAgain() throws {
        let fake = fake()
        let decoder = fake.layout.pieces(of: fake.layout.files[1])[0]
        let bad = root.appendingPathComponent("bad")
        try Data("xyz".utf8).write(to: bad)
        try fake.layout.accept(downloaded: bad, piece: decoder, statusCode: 200)
        XCTAssertThrowsError(try fake.layout.assembleReady()) {
            XCTAssertEqual($0 as? ParakeetDownloadError, .wrongHash(decoder.file.path))
        }
        XCTAssertFalse(fake.layout.isFinal(decoder.file))
        XCTAssertTrue(fake.layout.remainingPieces(inFlight: []).contains(decoder), "downloads again")
        XCTAssertFalse(fake.layout.markCompleteIfDone())
    }

    /// Joining and hashing stream the file: memory stays flat however big it is. Before, every 4 MB chunk was kept
    /// until the file queue's block ended, so the 445 MB encoder held about 850 MB (join + hash) on the way in.
    func testJoiningAndHashingABigFileKeepsMemoryFlat() throws {
        let pieceSize: Int64 = 16 << 20
        let pieceCount = 4
        let size = pieceSize * Int64(pieceCount)
        var hasher = SHA256()
        var chunk = Data(count: Int(pieceSize))
        let pieceFiles: [URL] = try (0..<pieceCount).map { index in
            chunk.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: UInt8(index + 1)) }
            hasher.update(data: chunk)
            let url = root.appendingPathComponent("piece-\(index)")
            try chunk.write(to: url)
            return url
        }
        chunk = Data()
        let file = ParakeetModelFiles.File(path: "Encoder.mlmodelc/weights/weight.bin", size: size,
                                           sha256: hasher.finalize().map { String(format: "%02x", $0) }.joined())
        let layout = ParakeetDownloadLayout(files: [file], directory: root.appendingPathComponent("model"),
                                            staging: root.appendingPathComponent("model.partial"), pieceSize: pieceSize)
        let pieces = layout.pieces(of: file)
        XCTAssertEqual(pieces.count, pieceCount)
        for (piece, url) in zip(pieces, pieceFiles) { try layout.accept(downloaded: url, piece: piece, statusCode: 206) }

        let before = Self.footprint()
        // No autorelease pool around this call (the test's own drains only when the test ends), as on the file queue.
        let moved = try layout.assembleReady()
        let grew = Self.footprint() - before
        XCTAssertEqual(moved, [file.path])
        XCTAssertTrue(layout.isFinal(file))
        print(String(format: "PERF download.joinAndHash(64 MB) footprintGrowth=%.1fMB", Double(grew) / 1_048_576))
        XCTAssertLessThan(grew, 24 << 20, "joining and hashing must not keep the file in memory")
    }

    private static func footprint() -> Int64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : 0
    }

    // MARK: When the app downloads

    private func decide(plan: KeyboardParakeetPlan = .awaitingDownload, choice: KeyboardSpeechEngine? = nil,
                        consent: ParakeetDownloadConsent? = nil, onboardingDone: Bool = true,
                        free: Int64? = 20_000_000_000, onDisk: Int64 = 0) -> ParakeetDownloadPolicy.Decision {
        ParakeetDownloadPolicy.decide(plan: plan, choice: choice, consent: consent, onboardingDone: onboardingDone,
                                      freeBytes: free, bytesOnDisk: onDisk)
    }

    func testDownloadPolicy() {
        // Existing users on the old implicit default, and anyone who left onboarding early: on their own, Wi-Fi only.
        XCTAssertEqual(decide(), .start(allowsCellular: false))
        // First run: the onboarding step asks.
        XCTAssertEqual(decide(onboardingDone: false), .waitingForOnboarding)
        XCTAssertEqual(decide(consent: .wifi, onboardingDone: false), .start(allowsCellular: false))
        XCTAssertEqual(decide(consent: .anyNetwork, onboardingDone: false), .start(allowsCellular: true))
        XCTAssertEqual(decide(consent: .later), .later, "Use Apple for Now holds until asked")
        XCTAssertEqual(decide(choice: .parakeet), .start(allowsCellular: true), "picked in Settings before consent existed")
        // Nothing to do where the plan doesn't want it.
        for plan: KeyboardParakeetPlan in [.off, .deviceTooSmall, .osTooOld, .notEnglish, .keyboardTooSmall(limit: 1), .ready, .unmeasured] {
            XCTAssertEqual(decide(plan: plan, consent: .anyNetwork), .notWanted, "\(plan)")
        }
        // About 1.5 GB free, less what's already kept.
        XCTAssertEqual(decide(free: 800_000_000), .lowSpace(needed: ParakeetModelFiles.freeSpaceNeeded, free: 800_000_000))
        XCTAssertEqual(decide(free: 1_300_000_000, onDisk: 400_000_000), .start(allowsCellular: false))
        XCTAssertEqual(decide(free: nil), .start(allowsCellular: false), "unknown free space doesn't block")
    }

    func testConsentRoundTrips() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ParakeetDownloadTests.\(UUID().uuidString)"))
        XCTAssertNil(ParakeetDownloadConsent.load(defaults))
        ParakeetDownloadConsent.store(.later, defaults)
        XCTAssertEqual(ParakeetDownloadConsent.load(defaults), .later)
        ParakeetDownloadConsent.store(nil, defaults)
        XCTAssertNil(ParakeetDownloadConsent.load(defaults))
    }

    // MARK: What Home and Settings say

    private func status(_ plan: KeyboardParakeetPlan, _ download: ParakeetDownloadPhase = .idle,
                        consent: ParakeetDownloadConsent? = nil,
                        keyboard: KeyboardParakeetSettings.KeyboardState? = nil) -> ParakeetStatus {
        ParakeetStatus.resolve(plan: plan, download: download, consent: consent, keyboard: keyboard, detail: "")
    }

    func testStatusSaysDownloadingReadyUsingAppleOrNotOnThisIPhone() {
        XCTAssertEqual(status(.deviceTooSmall).tag, "Not on this iPhone")
        XCTAssertEqual(status(.osTooOld).tag, "Not on this iPhone")
        XCTAssertTrue(status(.osTooOld).detail.contains("iOS 27"))
        XCTAssertEqual(status(.deviceTooSmall).title, "Apple")
        XCTAssertTrue(status(.deviceTooSmall).actions.isEmpty, "nothing to download there")
        XCTAssertEqual(status(.off).tag, "Your choice")
        XCTAssertEqual(status(.notEnglish).tag, "English only")

        let downloading = status(.awaitingDownload, .downloading(0.42))
        XCTAssertEqual(downloading.tag, "42%")
        XCTAssertEqual(downloading.progress, 0.42)
        XCTAssertEqual(downloading.actions, [.stop])
        XCTAssertEqual(status(.awaitingDownload, .waitingForWiFi).actions, [.downloadNow, .stop])
        XCTAssertEqual(status(.awaitingDownload, consent: .later).actions, [.download])
        XCTAssertEqual(status(.awaitingDownload, .failed(.lowSpace(needed: 1, free: 0))).tag, "Needs space")
        // The disk filled up during the download although iOS reported room: never "check your connection", and
        // never "needs 1 GB; this iPhone has 5 GB".
        let ranOut = status(.awaitingDownload, .failed(.lowSpace(needed: 1_035_000_000, free: 5_000_000_000)))
        XCTAssertEqual(ranOut.tag, "Needs space")
        XCTAssertTrue(ranOut.detail.contains("ran out of space"), ranOut.detail)
        XCTAssertFalse(ranOut.detail.contains("connection"))
        XCTAssertEqual(ranOut.actions, [.download])
        XCTAssertEqual(status(.awaitingDownload, .failed(.network)).actions, [.download])
        XCTAssertEqual(status(.awaitingDownload).title, "Apple", "Apple writes the text until it's in")

        XCTAssertEqual(status(.ready, keyboard: .preparing).tag, "Getting ready")
        XCTAssertTrue(status(.ready, keyboard: .preparing).detail.contains("15 seconds"))
        XCTAssertEqual(status(.ready, keyboard: .ready).tag, "Ready")
        XCTAssertEqual(status(.ready, keyboard: .ready).title, "Parakeet")
        XCTAssertEqual(status(.ready, keyboard: .unavailable).tag, "Using Apple")
        XCTAssertEqual(status(.unmeasured).tag, "Downloaded")
    }

    // MARK: Launch options

    func testTestLaunchesNeverDownloadOnTheirOwn() {
        XCTAssertTrue(LaunchOptions(arguments: ["app", "--no-model-download"]).noModelDownload)
        XCTAssertTrue(LaunchOptions(arguments: ["app", "--skip-onboarding"]).noModelDownload)
        XCTAssertTrue(LaunchOptions(arguments: ["app", "--onboarding-step", "5"]).noModelDownload)
        XCTAssertFalse(LaunchOptions(arguments: ["app"]).noModelDownload)
        XCTAssertFalse(LaunchOptions(arguments: ["app"]).allowsAutomaticModelDownload, "the unit tests' host")
        // Seen in the simulator: the unit tests' host app, with a download consent stored by an earlier run on that
        // simulator, resumed a real 464 MB download while the tests ran. The host never downloads now.
        XCTAssertTrue(LaunchOptions(arguments: ["app"], environment: ["XCTestConfigurationFilePath": "/x"]).isUnitTestHost)
        XCTAssertTrue(LaunchOptions.current.isUnitTestHost, "this process is the host")
        XCTAssertFalse(LaunchOptions(arguments: ["app"], environment: [:]).isUnitTestHost)
        XCTAssertTrue(LaunchOptions(arguments: ["app"], environment: [:]).allowsAutomaticModelDownload)
    }
}
