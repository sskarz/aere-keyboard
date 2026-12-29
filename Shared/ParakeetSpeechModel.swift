import Foundation

// Parakeet in the keyboard: the speech engine that runs NVIDIA's Parakeet TDT 0.6B v2 (English) inside the keyboard
// extension, with Core ML on the Neural Engine, recreated from Hex (anomalyco/hex,
// `ios/HEXKeyboard/KeyboardParakeet.swift`). It's the default final-text engine wherever the iPhone qualifies (6 GB,
// iOS 27, English, a big enough keyboard limit); Apple's SpeechAnalyzer is the fallback everywhere else, until the
// model is downloaded and ready, and whenever a dictation can't use Parakeet. Apple always runs during the dictation
// for the live caption; Parakeet only replaces the final text, and only when everything below says it's safe. See
// docs/research/parakeet-in-keyboard.md.
//
// This file is pure: settings, the model's files, the memory budget and the routing decisions. It is compiled into
// the app, the keyboard and the tests. The keyboard's Core ML code is in `AereKeyboard/KeyboardParakeet.swift`;
// the app's download is in `Aere/ParakeetModelDownload.swift`.

/// Settings › Dictation › Speech Model: which engine writes the keyboard's final text.
public enum KeyboardSpeechEngine: String, CaseIterable, Identifiable, Sendable {
    /// Apple's on-device speech (SpeechAnalyzer, or the classic recognizer). The fallback, and the engine for anyone
    /// who picks it.
    case apple
    /// Parakeet TDT 0.6B v2 in the keyboard, English only, downloaded by the app. The default where the iPhone
    /// qualifies. Apple's engine still shows the live caption and takes over whenever Parakeet can't run.
    case parakeet

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .apple: return "Apple"
        case .parakeet: return "Parakeet"
        }
    }
}

// MARK: - Settings (App Group)

/// The engine choice and what the keyboard last said about Parakeet, in the App Group so both processes read them.
struct KeyboardParakeetSettings {
    static let engineKey = "dictation.speechEngine"
    static let keyboardStateKey = "dictation.parakeet.keyboardState"
    static let keyboardStateAtKey = "dictation.parakeet.keyboardStateAt"
    static let keyboardStateDetailKey = "dictation.parakeet.keyboardStateDetail"
    /// The keyboard's memory limit on this iPhone (footprint + `os_proc_available_memory`), as the keyboard measured it.
    static let keyboardLimitKey = "dictation.parakeet.keyboardLimit"
    /// Simulator only (Debug): lets the keyboard load Parakeet on the CPU, which has no Neural Engine, to exercise the
    /// path. Never set on a device; a CPU load doesn't fit a keyboard's memory.
    static let allowCPUForTestingKey = "diagnostics.parakeetAllowCPU"

    /// What the keyboard did with the model, written by the keyboard for the app's Settings row.
    enum KeyboardState: String, Equatable {
        /// Loading it; the first time Core ML compiles it for the Neural Engine (Hex measured 15–17 s). Dictation uses
        /// Apple's engine meanwhile.
        case preparing
        case ready
        /// This keyboard can't use it now (memory limit, no Neural Engine, a load that failed or was too slow).
        case unavailable
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults = AppGroupConfig.defaults) {
        self.defaults = defaults
    }

    /// What the person picked in Settings › Dictation › Speech Model, or nil when they never picked. Only the picker
    /// writes it, so "never chosen" (no value stored) and "chose Apple" (`apple` stored) stay distinct: someone who
    /// never chose follows the default (Parakeet where the iPhone qualifies, once it's downloaded); someone who chose
    /// Apple keeps Apple. An unknown stored value counts as never chosen.
    var choice: KeyboardSpeechEngine? {
        get { defaults.string(forKey: Self.engineKey).flatMap(KeyboardSpeechEngine.init(rawValue:)) }
        nonmutating set {
            if let newValue { defaults.set(newValue.rawValue, forKey: Self.engineKey) } else { defaults.removeObject(forKey: Self.engineKey) }
        }
    }

    /// The engine the person wants, their pick or the default. The plan decides what actually runs.
    var engine: KeyboardSpeechEngine { choice ?? .parakeet }

    /// Whether Parakeet can run on this iPhone and its keyboard, whatever anyone picked: memory, iOS, and the keyboard's
    /// own memory limit once the keyboard has measured it (an iPhone 12 Pro Max's was 77 MB against the 131 MB needed).
    /// The same gates as `KeyboardParakeetPlan`, minus the ones that aren't about the iPhone (language, download).
    static func canRunParakeet(physicalMemory: UInt64 = KeyboardParakeetSettings.devicePhysicalMemory,
                               os: OperatingSystemVersion = KeyboardParakeetSettings.deviceOSVersion,
                               keyboardLimit: Int? = KeyboardParakeetSettings().keyboardLimit ?? KeyboardLimitHints.limit(forMachine: KeyboardLimitHints.machine)) -> Bool {
        guard fits(physicalMemory: physicalMemory), supportsOS(os) else { return false }
        if let keyboardLimit, keyboardLimit < KeyboardParakeetBudget.requiredLimit { return false }
        return true
    }

    /// What the Final Text picker shows: Apple where Parakeet can't run (a stored Parakeet pick doesn't count there:
    /// Apple writes the text), else the pick, else the default.
    static func pickerEngine(choice: KeyboardSpeechEngine?,
                             physicalMemory: UInt64 = KeyboardParakeetSettings.devicePhysicalMemory,
                             os: OperatingSystemVersion = KeyboardParakeetSettings.deviceOSVersion,
                             keyboardLimit: Int? = KeyboardParakeetSettings().keyboardLimit ?? KeyboardLimitHints.limit(forMachine: KeyboardLimitHints.machine)) -> KeyboardSpeechEngine {
        guard canRunParakeet(physicalMemory: physicalMemory, os: os, keyboardLimit: keyboardLimit) else { return .apple }
        return choice ?? .parakeet
    }

    /// The engines the Final Text picker offers: Parakeet only where it can run.
    static func pickerOptions(physicalMemory: UInt64 = KeyboardParakeetSettings.devicePhysicalMemory,
                              os: OperatingSystemVersion = KeyboardParakeetSettings.deviceOSVersion,
                              keyboardLimit: Int? = KeyboardParakeetSettings().keyboardLimit ?? KeyboardLimitHints.limit(forMachine: KeyboardLimitHints.machine)) -> [KeyboardSpeechEngine] {
        canRunParakeet(physicalMemory: physicalMemory, os: os, keyboardLimit: keyboardLimit) ? KeyboardSpeechEngine.allCases : [.apple]
    }

    /// What the Final Text picker shows for someone who never chose: Parakeet where this iPhone can run it, else Apple.
    static func defaultEngine(physicalMemory: UInt64 = KeyboardParakeetSettings.devicePhysicalMemory,
                              os: OperatingSystemVersion = KeyboardParakeetSettings.deviceOSVersion) -> KeyboardSpeechEngine {
        pickerEngine(choice: nil, physicalMemory: physicalMemory, os: os, keyboardLimit: nil)
    }

    var keyboardState: (state: KeyboardState, at: Date, detail: String)? {
        guard let raw = defaults.string(forKey: Self.keyboardStateKey), let state = KeyboardState(rawValue: raw) else {
            return nil
        }
        let at = Date(timeIntervalSince1970: defaults.double(forKey: Self.keyboardStateAtKey))
        return (state, at, defaults.string(forKey: Self.keyboardStateDetailKey) ?? "")
    }

    func setKeyboardState(_ state: KeyboardState?, detail: String = "", now: Date = Date()) {
        if let state {
            defaults.set(state.rawValue, forKey: Self.keyboardStateKey)
            defaults.set(now.timeIntervalSince1970, forKey: Self.keyboardStateAtKey)
            defaults.set(detail, forKey: Self.keyboardStateDetailKey)
        } else {
            defaults.removeObject(forKey: Self.keyboardStateKey)
            defaults.removeObject(forKey: Self.keyboardStateAtKey)
            defaults.removeObject(forKey: Self.keyboardStateDetailKey)
        }
    }

    /// Bytes, nil until the keyboard has run on this iPhone (with Full Access, so it can write here).
    var keyboardLimit: Int? {
        defaults.object(forKey: Self.keyboardLimitKey) as? Int
    }

    /// Written by the keyboard at each warm-up, only when it moved by a megabyte or more.
    func recordKeyboardLimit(_ limit: Int) {
        guard limit > 0 else { return }
        if let known = keyboardLimit, abs(known - limit) < KeyboardParakeetBudget.megabyte { return }
        defaults.set(limit, forKey: Self.keyboardLimitKey)
    }

    /// The model version the keyboard last had ready (`KeyboardState.ready`), so the app knows a migration's switch
    /// worked before it deletes the old model.
    static let keyboardVersionKey = "dictation.parakeet.keyboardVersion"

    var keyboardReadyVersion: ParakeetModelVersion? {
        get {
            guard keyboardState?.state == .ready else { return nil }
            return defaults.string(forKey: Self.keyboardVersionKey).flatMap(ParakeetModelVersion.init(rawValue:)) ?? .v2
        }
        nonmutating set {
            if let newValue { defaults.set(newValue.rawValue, forKey: Self.keyboardVersionKey) } else { defaults.removeObject(forKey: Self.keyboardVersionKey) }
        }
    }

    var allowsCPUForTesting: Bool {
        get { defaults.bool(forKey: Self.allowCPUForTestingKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.allowCPUForTestingKey) }
    }

    /// Debug builds only: stand-ins for this iPhone's memory (bytes) and iOS major version, so the simulator (which
    /// reports the Mac's memory and only has iOS 27 runtimes) can exercise the device gates in the app and keyboard.
    static let physicalMemoryOverrideKey = "diagnostics.parakeetPhysicalMemory"
    static let osMajorOverrideKey = "diagnostics.parakeetOSMajor"

    /// This iPhone's memory: `ProcessInfo`'s, or the Debug stand-in.
    static var devicePhysicalMemory: UInt64 {
        #if DEBUG
        if let value = AppGroupConfig.defaults.object(forKey: physicalMemoryOverrideKey) as? NSNumber {
            return value.uint64Value
        }
        #endif
        return ProcessInfo.processInfo.physicalMemory
    }

    /// This iPhone's iOS version: `ProcessInfo`'s, or the Debug stand-in's major version.
    static var deviceOSVersion: OperatingSystemVersion {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if DEBUG
        if let major = AppGroupConfig.defaults.object(forKey: osMajorOverrideKey) as? NSNumber {
            return OperatingSystemVersion(majorVersion: major.intValue, minorVersion: 0, patchVersion: 0)
        }
        #endif
        return version
    }

    /// Hex's device gate: Parakeet only on iPhones with 6 GB or more (they report about 5.5 GB; 4 GB ones under 4).
    static let minimumPhysicalMemory: UInt64 = 5 << 30

    static func fits(physicalMemory: UInt64 = KeyboardParakeetSettings.devicePhysicalMemory) -> Bool {
        physicalMemory >= minimumPhysicalMemory
    }

    /// iOS 27 is where the Neural Engine's copy of the weights is accounted outside the keyboard's footprint (Hex's
    /// measurements, iOS 27.2). Earlier, the keyboard's limit can't hold the model, so it never downloads there.
    static let minimumOSMajor = 27

    static func supportsOS(_ version: OperatingSystemVersion = KeyboardParakeetSettings.deviceOSVersion) -> Bool {
        version.majorVersion >= minimumOSMajor
    }

    /// Parakeet v2 is English only.
    static func isEnglish(_ locale: Locale) -> Bool {
        locale.language.languageCode?.identifier == "en"
    }
}

// MARK: - Model files

/// Parakeet TDT 0.6B v2 as Core ML (FluidInference's conversion, CC-BY-4.0), pinned to one revision. The app
/// downloads exactly these files and checks every size, and the SHA-256 of every file Hugging Face stores in LFS;
/// the keyboard loads only a folder marked complete.
enum ParakeetModelFiles {
    static let repository = "FluidInference/parakeet-tdt-0.6b-v2-coreml"
    static let revision = "ee09c569f73759e6d44c9bd16766f477b2b36d39"

    struct File: Hashable, Sendable {
        let path: String
        let size: Int64
        /// Hugging Face's LFS oid (SHA-256 of the content), nil for small files kept in git.
        let sha256: String?
    }

    static let files: [File] = [
        File(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "03ab3c1327a054c54c07a40325db967ec574f2c91dcc8192bfa44aa561bcf2d8"),
        File(path: "Preprocessor.mlmodelc/coremldata.bin", size: 494, sha256: "d88ea1fc349459c9e100d6a96688c5b29a1f0d865f544be103001724b986b6d6"),
        File(path: "Preprocessor.mlmodelc/metadata.json", size: 2974, sha256: nil),
        File(path: "Preprocessor.mlmodelc/model.mil", size: 27166, sha256: nil),
        File(path: "Preprocessor.mlmodelc/weights/weight.bin", size: 298_880, sha256: "a5f7df6c7f47147ae9486fe18cc7792f9a44d093ec3c6a11e91ef2dc363c48dc"),
        File(path: "Encoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105"),
        File(path: "Encoder.mlmodelc/coremldata.bin", size: 485, sha256: "4def7aa848599ad0e17a8b9a982edcdbf33cf92e1f4b798de32e2ca0bc74b030"),
        File(path: "Encoder.mlmodelc/metadata.json", size: 2926, sha256: nil),
        File(path: "Encoder.mlmodelc/model.mil", size: 959_769, sha256: nil),
        File(path: "Encoder.mlmodelc/weights/weight.bin", size: 445_187_200, sha256: "4adc7ad44f9d05e1bffeb2b06d3bb02861a5c7602dff63a6b494aed3bf8a6c3e"),
        File(path: "Decoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "46de1a6fe2e49d19a2125bc91acf020df7f2aea84ba821532aade8427a440b05"),
        File(path: "Decoder.mlmodelc/coremldata.bin", size: 554, sha256: "d200ca07694a347f6d02a3886a062ae839831e094e443222f2e48a14945966a8"),
        File(path: "Decoder.mlmodelc/metadata.json", size: 3427, sha256: nil),
        File(path: "Decoder.mlmodelc/model.mil", size: 13106, sha256: nil),
        File(path: "Decoder.mlmodelc/weights/weight.bin", size: 14_429_952, sha256: "27d26890221d82322c1092fd99d7b40578e435d5cf4b83c887c42603caf97aba"),
        File(path: "JointDecision.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "f1183ba213bb94a918c8d2cad19ab045320618f97f6ca662245b3936d7b090f7"),
        File(path: "JointDecision.mlmodelc/coremldata.bin", size: 534, sha256: "e2c6752f1c8cf2d3f6f26ec93195c9bfa759ad59edf9f806696a138154f96f11"),
        File(path: "JointDecision.mlmodelc/metadata.json", size: 2936, sha256: nil),
        File(path: "JointDecision.mlmodelc/model.mil", size: 9722, sha256: nil),
        File(path: "JointDecision.mlmodelc/weights/weight.bin", size: 3_453_388, sha256: "ca22a65903a05e64137677da608077578a8606090a598abf4875fa6199aaa19d"),
        File(path: "parakeet_vocab.json", size: 18762, sha256: nil),
    ]

    /// 464.4 MB.
    static var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Parakeet TDT 0.6B v3 (NVIDIA, 25 European languages, CC BY 4.0) as FluidInference's Core ML build, pinned to
    /// one revision: the files FluidAudio 0.15.5's v3 path loads (the int8 `Encoder`, `JointDecisionv3`). 483.1 MB.
    /// Benchmarked against v2 in docs/research/multilingual-dictation.md.
    static let v3Repository = "FluidInference/parakeet-tdt-0.6b-v3-coreml"
    static let v3Revision = "7dd20fe6b1797d35f5e3307e8b1732d9a178edfe"

    static let v3Files: [File] = [
        File(path: "Preprocessor.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d"),
        File(path: "Preprocessor.mlmodelc/coremldata.bin", size: 486, sha256: "dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d"),
        File(path: "Preprocessor.mlmodelc/metadata.json", size: 2841, sha256: nil),
        File(path: "Preprocessor.mlmodelc/model.mil", size: 28181, sha256: nil),
        File(path: "Preprocessor.mlmodelc/weights/weight.bin", size: 491_072, sha256: "129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea"),
        File(path: "Encoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105"),
        File(path: "Encoder.mlmodelc/coremldata.bin", size: 485, sha256: "d48034a167a82e88fc3df64f60af963ab3983538271175b8319e7d5720a0fb86"),
        File(path: "Encoder.mlmodelc/metadata.json", size: 2921, sha256: nil),
        File(path: "Encoder.mlmodelc/model.mil", size: 959_769, sha256: nil),
        File(path: "Encoder.mlmodelc/weights/weight.bin", size: 445_187_200, sha256: "e2020f323703477a5b21d7c2d282c403e371afb5962e79877e3033e73ba6f421"),
        File(path: "Decoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "4238c4e81ecd0dc94bd7dfbb60f7e2cc824107c1ffe0387b8607b72833dba350"),
        File(path: "Decoder.mlmodelc/coremldata.bin", size: 554, sha256: "18647af085d87bd8f3121c8a9b4d4564c1ede038dab63d295b4e745cf2d7fb99"),
        File(path: "Decoder.mlmodelc/metadata.json", size: 3427, sha256: nil),
        File(path: "Decoder.mlmodelc/model.mil", size: 13110, sha256: nil),
        File(path: "Decoder.mlmodelc/weights/weight.bin", size: 23_604_992, sha256: "48adf0f0d47c406c8253d4f7fef967436a39da14f5a65e66d5a4b407be355d41"),
        File(path: "JointDecisionv3.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "26def4bf73dd56d29dee21c8ef97cb8969e62f6120ed1adc91e46828e2737b6c"),
        File(path: "JointDecisionv3.mlmodelc/coremldata.bin", size: 521, sha256: "f5fc08b741400f0088492c9e839418b1e18522f19cba28d361dd030c5f398342"),
        File(path: "JointDecisionv3.mlmodelc/metadata.json", size: 3453, sha256: nil),
        File(path: "JointDecisionv3.mlmodelc/model.mil", size: 11775, sha256: nil),
        File(path: "JointDecisionv3.mlmodelc/weights/weight.bin", size: 12_642_764, sha256: "4e0e63d840032f7f07ddb1d64446051166281e5491bf22da8a945c41f6eedb3e"),
        File(path: "parakeet_vocab.json", size: 151_122, sha256: nil),
    ]

    static func files(for version: ParakeetModelVersion) -> [File] {
        version == .v2 ? files : v3Files
    }

    static func totalBytes(for version: ParakeetModelVersion) -> Int64 {
        files(for: version).reduce(0) { $0 + $1.size }
    }

    /// Core ML's compiled copy for the Neural Engine, in the keyboard's own Caches: 234 MB on an iPhone 17 Pro (Hex).
    static let compiledCopyBytes: Int64 = 234_000_000

    /// Free space the download waits for: the files, the keyboard's compiled copy and room to spare.
    static let freeSpaceNeeded: Int64 = 1_500_000_000

    static func url(for file: File, version: ParakeetModelVersion) -> URL {
        guard version == .v3 else { return url(for: file) }
        #if DEBUG
        if let base = AppGroupConfig.defaults.string(forKey: baseURLOverrideKey), let url = URL(string: base + "v3/" + file.path) {
            return url
        }
        #endif
        return URL(string: "https://huggingface.co/\(v3Repository)/resolve/\(v3Revision)/\(file.path)")!
    }

    static func url(for file: File) -> URL {
        #if DEBUG
        // Debug builds only: a local server standing in for Hugging Face, so the simulator can stall, cut or throttle
        // the download (App Group `diagnostics.parakeetModelBaseURL`, e.g. "http://127.0.0.1:8765/").
        if let base = AppGroupConfig.defaults.string(forKey: baseURLOverrideKey), let url = URL(string: base + file.path) {
            return url
        }
        #endif
        return URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.path)")!
    }

    static let baseURLOverrideKey = "diagnostics.parakeetModelBaseURL"
}

/// Where the model lives: `Library/Application Support/SpeechModels/parakeet-tdt-0.6b-v2` in the App Group, so the
/// keyboard can read what the app downloaded. Out of backups (it downloads again).
enum ParakeetModelStore {
    static let folderName = "parakeet-tdt-0.6b-v2"
    static let completeMarker = ".aere-complete"

    static var root: URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroupConfig.suiteName)?
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("SpeechModels", isDirectory: true)
    }

    static var directory: URL { root.appendingPathComponent(folderName, isDirectory: true) }

    /// Where the app puts pieces of files still downloading, next to the model's folder (out of backups with it).
    static var stagingDirectory: URL { root.appendingPathComponent(folderName + ".partial", isDirectory: true) }

    /// Each version's folder: `parakeet-tdt-0.6b-v2` (as before) and `parakeet-tdt-0.6b-v3`.
    static func directory(for version: ParakeetModelVersion) -> URL {
        root.appendingPathComponent(version.folderName, isDirectory: true)
    }

    static func stagingDirectory(for version: ParakeetModelVersion) -> URL {
        root.appendingPathComponent(version.folderName + ".partial", isDirectory: true)
    }

    static func isComplete(_ version: ParakeetModelVersion) -> Bool {
        isComplete(directory(for: version))
    }

    /// The versions downloaded and checked (marked complete).
    static var completeVersions: Set<ParakeetModelVersion> {
        Set(ParakeetModelVersion.allCases.filter { isComplete($0) })
    }

    /// Versions with anything on disk: complete, partly downloaded, or pieces in staging.
    static var versionsOnDisk: Set<ParakeetModelVersion> {
        Set(ParakeetModelVersion.allCases.filter { version in
            FileManager.default.fileExists(atPath: directory(for: version).path)
                || FileManager.default.fileExists(atPath: stagingDirectory(for: version).path)
        })
    }

    /// Deletes one version and its partial download, the marker first.
    static func remove(_ version: ParakeetModelVersion) {
        let folder = directory(for: version)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(completeMarker))
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: stagingDirectory(for: version))
    }

    /// Darwin notification the app posts once the model is complete, so a keyboard that's on screen loads it now
    /// instead of on its next appearance.
    static let readyNotification = "com.sanskarthapa.aere.parakeet.ready"

    static func postReady() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(readyNotification as CFString), nil, nil, true)
    }

    static func isComplete(_ directory: URL = directory) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(completeMarker).path)
    }

    static func markComplete(_ directory: URL = directory) {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        FileManager.default.createFile(atPath: directory.appendingPathComponent(completeMarker).path, contents: Data())
    }

    /// Creates `root` and keeps it out of iCloud and device backups.
    static func prepareRoot() {
        var folder = root
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    /// Deletes the downloaded model and any partial download (the keyboard's compiled copy goes with its Caches). The
    /// marker goes first, so a keyboard never sees a marked folder with files missing.
    static func remove() {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(completeMarker))
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.removeItem(at: stagingDirectory)
        for version in ParakeetModelVersion.allCases where version != .v2 { remove(version) }
    }
}

// MARK: - Memory budget

/// How much memory Parakeet needs in a keyboard, from Hex's measurements in its keyboard on an iPhone 17 Pro (iOS 27.2,
/// keyboard limit 177 MB). The Neural Engine's copy of the model (468 MB for v2) is accounted outside the footprint
/// iOS limits (`ledger_tag_neural_nofootprint`); what counts against the limit:
/// - the keyboard recording with the model loaded, up to 91 MB in Hex after many dictations in one process;
/// - the transcription's rise, 16 MB;
/// - the first load (compiling for the Neural Engine), 42 MB;
/// - the audio, which Aere hands over as 16 kHz floats (64 KB a second; Hex counts 0.5 MB a second for FluidAudio's
///   file read, kept here as the margin for FluidAudio's own copies).
/// Aere's keyboard sits higher at idle than Hex's (23 MB against 18 MB), so these are a floor for Aere, not a
/// measurement of it: they must be re-checked on a device (`[Parakeet]` lines in the App Group log).
enum KeyboardParakeetBudget {
    static let megabyte = 1_048_576
    static let recordingFootprint = 91 * megabyte
    static let margin = 24 * megabyte
    static let transcriptionRise = 16 * megabyte
    static let loadRise = 42 * megabyte

    /// 131 MB: below this keyboard limit Parakeet never loads.
    static var requiredLimit: Int { recordingFootprint + transcriptionRise + margin }
    static var loadHeadroom: Int { loadRise + 16 * megabyte }
    static var transcribeHeadroom: Int { transcriptionRise + 8 * megabyte }
    static let audioCostPerSecond = megabyte / 2
    /// The longest recording Parakeet transcribes in the keyboard; longer goes to Apple's engine, which streams.
    static let longestAudio: TimeInterval = 90

    static func transcribeHeadroom(audioSeconds: Double) -> Int {
        transcribeHeadroom + Int(max(0, audioSeconds) * Double(audioCostPerSecond))
    }

    /// `available` 0 is a process iOS sets no limit for (the simulator): it may.
    static func allowsLoad(footprint: Int, available: Int) -> Bool {
        guard available > 0 else { return true }
        return footprint + available >= requiredLimit && available >= loadHeadroom
    }

    static func allowsTranscription(footprint: Int, available: Int, audioSeconds: Double) -> Bool {
        guard audioSeconds <= longestAudio else { return false }
        guard available > 0 else { return true }
        return footprint + available >= requiredLimit && available >= transcribeHeadroom(audioSeconds: audioSeconds)
    }
}

/// What the app knows about the keyboard's memory limit before the keyboard has measured it (it can only measure
/// it from inside the keyboard, with Full Access, so the app's first-run screens can't wait for it). Keyed by the
/// iPhone's model identifier (`hw.machine`); only limits measured on a real iPhone belong here. An iPhone not listed
/// is assumed able until its keyboard reports (then the measured value rules).
enum KeyboardLimitHints {
    static let measured: [String: Int] = [
        "iPhone13,4": 77 * KeyboardParakeetBudget.megabyte, // iPhone 12 Pro Max (A14, 6 GB): iOS 27.2.1
    ]

    static func limit(forMachine machine: String) -> Int? { measured[machine] }

    /// This iPhone's model identifier ("iPhone13,4"; the simulator's is the Mac's).
    static var machine: String {
        // A simulator names the iPhone it stands in for here (its own `hw.machine` is the Mac's).
        if let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return model }
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var bytes = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &bytes, &size, nil, 0)
        return String(cString: bytes)
    }
}

// MARK: - Plan

/// The one derivation of whether the keyboard uses Parakeet, shared by the keyboard (load or not), the app (download
/// or not, and what its Settings row says) and the tests. Mirrors Hex's `KeyboardParakeetPlan`.
enum KeyboardParakeetPlan: Equatable {
    /// The person chose Apple.
    case off
    /// Under 6 GB of RAM.
    case deviceTooSmall
    /// Before iOS 27.
    case osTooOld
    /// Parakeet v2 is English only; the keyboard dictates another language.
    case notEnglish
    /// The keyboard measured a limit under `KeyboardParakeetBudget.requiredLimit`.
    case keyboardTooSmall(limit: Int)
    /// Parakeet chosen or the default, and the iPhone fits, but the files aren't all there yet (Apple meanwhile).
    case awaitingDownload
    /// Downloaded; the keyboard hasn't measured its limit on this iPhone yet (it loads and measures on its next
    /// appearance, and the memory checks before every load and transcription still apply).
    case unmeasured
    case ready

    /// `choice` nil (never chosen) resolves as Parakeet: it's the default, and each gate below falls back to Apple.
    static func resolve(choice: KeyboardSpeechEngine?, fitsDevice: Bool, supportedOS: Bool = true, english: Bool,
                        keyboardLimit: Int?, downloaded: Bool) -> KeyboardParakeetPlan {
        // What this iPhone and its keyboard can't run comes first, even for someone who chose Apple: the status says
        // why Parakeet isn't available, not "pick it in Dictation" for a Parakeet that can't be picked.
        guard fitsDevice else { return .deviceTooSmall }
        guard supportedOS else { return .osTooOld }
        if let keyboardLimit, keyboardLimit < KeyboardParakeetBudget.requiredLimit { return .keyboardTooSmall(limit: keyboardLimit) }
        guard choice != .apple else { return .off }
        guard english else { return .notEnglish }
        guard downloaded else { return .awaitingDownload }
        return keyboardLimit == nil ? .unmeasured : .ready
    }

    /// English alone (the default) decides as before, from `locale`. With other languages enabled, "english" reads
    /// "a model that's in (or, with none in, the one to download) writes one of the enabled languages", and
    /// "downloaded" any model in (v2 keeps writing English while v3 downloads: `ParakeetMigration`).
    /// `ignoringKeyboardLimit`: the app's own dictation, which the keyboard's memory limit doesn't bind.
    static func current(settings: KeyboardParakeetSettings = KeyboardParakeetSettings(),
                        locale: Locale = OnDeviceSpeechModel.preferredLocale,
                        physicalMemory: UInt64 = KeyboardParakeetSettings.devicePhysicalMemory,
                        os: OperatingSystemVersion = KeyboardParakeetSettings.deviceOSVersion,
                        downloaded: Bool? = nil,
                        languages: KeyboardLanguageSettings = AppGroupConfig.keyboardLanguages,
                        complete: Set<ParakeetModelVersion>? = nil,
                        machine: String = KeyboardLimitHints.machine,
                        ignoringKeyboardLimit: Bool = false) -> KeyboardParakeetPlan {
        let complete = complete ?? ParakeetModelStore.completeVersions
        let languages = languages.dictation
        let english: Bool
        if languages.isEnglishOnly {
            english = KeyboardParakeetSettings.isEnglish(locale)
        } else {
            let target = ParakeetModelLineup.target(languages: languages)
            let model = ParakeetModelLineup.loadOrder(target: target, complete: complete).first ?? target
            english = ParakeetModelLineup.serves(model, languages: languages)
        }
        return resolve(choice: settings.choice, fitsDevice: KeyboardParakeetSettings.fits(physicalMemory: physicalMemory),
                       supportedOS: KeyboardParakeetSettings.supportsOS(os), english: english,
                       keyboardLimit: ignoringKeyboardLimit ? nil : settings.keyboardLimit ?? KeyboardLimitHints.limit(forMachine: machine),
                       downloaded: downloaded ?? !complete.isEmpty)
    }

    /// This iPhone or its keyboard can't run Parakeet (memory, iOS, the keyboard's memory limit): it uses Apple, and the
    /// app never mentions Parakeet there: no download, no setting, no status.
    var isUnavailableOnThisIPhone: Bool {
        switch self {
        case .deviceTooSmall, .osTooOld, .keyboardTooSmall: return true
        default: return false
        }
    }

    /// Whether the keyboard should load the model.
    var keyboardLoads: Bool {
        switch self {
        case .ready, .unmeasured: return true
        default: return false
        }
    }

    /// Whether the app should download it (Parakeet chosen or the default, and the keyboard could use it).
    var wantsDownload: Bool {
        self == .awaitingDownload
    }
}

// MARK: - Routing

/// Which engine writes one dictation's final text. Apple always runs for the live caption; this decides whether
/// Parakeet's pass replaces Apple's final text. Pure, so every fallback is covered by tests.
enum KeyboardFinalTextRoute: Equatable {
    case parakeet
    case apple(AppleReason)

    enum AppleReason: String, Equatable {
        case engineIsApple = "Apple chosen"
        case planDisallows = "Parakeet not usable on this keyboard"
        case stillLoading = "Parakeet still loading"
        case notLoaded = "Parakeet not loaded"
        case busy = "another Parakeet transcription running"
        case tooLong = "recording longer than Parakeet's limit"
        case shortOfMemory = "short of memory"
        case noAudio = "no audio kept for Parakeet"
        case language = "the loaded Parakeet doesn't know the dictation language"
    }

    struct Inputs: Equatable {
        var plan: KeyboardParakeetPlan
        var loaded: Bool
        var loading: Bool
        var transcribing: Bool
        var audioSeconds: Double
        var footprint: Int
        var available: Int
        /// The loaded model knows the dictation language (v2 only English; `ParakeetLanguageRoute`).
        var languageSupported: Bool = true
    }

    static func decide(_ inputs: Inputs) -> KeyboardFinalTextRoute {
        if inputs.plan == .off { return .apple(.engineIsApple) }
        guard inputs.plan.keyboardLoads else { return .apple(.planDisallows) }
        guard inputs.loaded else { return .apple(inputs.loading ? .stillLoading : .notLoaded) }
        guard inputs.languageSupported else { return .apple(.language) }
        guard !inputs.transcribing else { return .apple(.busy) }
        guard inputs.audioSeconds > 0 else { return .apple(.noAudio) }
        guard inputs.audioSeconds <= KeyboardParakeetBudget.longestAudio else { return .apple(.tooLong) }
        guard KeyboardParakeetBudget.allowsTranscription(footprint: inputs.footprint, available: inputs.available,
                                                         audioSeconds: inputs.audioSeconds) else {
            return .apple(.shortOfMemory)
        }
        return .parakeet
    }

    /// The text the dictation inserts: Parakeet's when it ran and heard something, else Apple's.
    static func finalText(parakeet: String?, apple: String) -> (text: String, usedParakeet: Bool) {
        if let parakeet {
            let trimmed = parakeet.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return (trimmed, true) }
        }
        return (apple, false)
    }
}

/// What the keyboard may do about loading, decided before it touches Core ML. Pure, for tests.
enum KeyboardParakeetLoadDecision: Equatable {
    case load
    case skip(String)

    static func decide(plan: KeyboardParakeetPlan, alreadyLoaded: Bool, loading: Bool, setAside: Bool,
                       secondsSinceMemoryWarning: TimeInterval?, footprint: Int, available: Int,
                       hasNeuralEngine: Bool, allowsCPU: Bool, endedInLoad: Bool = false) -> KeyboardParakeetLoadDecision {
        guard plan.keyboardLoads else { return .skip("plan \(plan)") }
        if alreadyLoaded { return .skip("already loaded") }
        if loading { return .skip("already loading") }
        if setAside { return .skip("set aside in this process") }
        if let seconds = secondsSinceMemoryWarning, seconds < KeyboardParakeetLoadDecision.reloadAfterWarning {
            return .skip("memory warning \(Int(seconds)) s ago")
        }
        guard KeyboardParakeetBudget.allowsLoad(footprint: footprint, available: available) else {
            return .skip("short of memory")
        }
        guard hasNeuralEngine || allowsCPU else { return .skip("no Neural Engine") }
        if endedInLoad { return .skip(endedInLoadReason) }
        return .load
    }

    /// After a memory warning, no new load in this process for this long.
    static let reloadAfterWarning: TimeInterval = 300

    /// An earlier keyboard process ended in the middle of a load (`KeyboardRunRecord`).
    static let endedInLoadReason = "the keyboard ended while loading it"
}

/// Between two of the model's four parts, the keyboard looks whether to go on: once all are loaded it may be too late.
enum KeyboardParakeetLoadCheck {
    enum Stop: String, Error {
        case memoryWarning = "memory warning"
        case shortOfMemory = "short of memory"
    }

    /// Only the very last of the memory stops a load. How high one goes on an iPhone isn't measured
    /// (docs/research/parakeet-in-keyboard.md: 27-29 MB on a Mac), and one that gets through today must not be stopped.
    static let headroom = 8 * KeyboardParakeetBudget.megabyte

    /// Where the model landed is only judged at the end (`KeyboardParakeet.startLoad`).
    static func stop(warned: Bool, now: ProcessMemory) -> Stop? {
        if warned { return .memoryWarning }
        return now.hasFree(headroom) ? nil : .shortOfMemory
    }
}
