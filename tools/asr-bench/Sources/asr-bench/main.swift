import AVFoundation
import FluidAudio
import Foundation
import Speech

// asr-bench --engine <name> --manifest <m.jsonl> --out <out.jsonl> [--limit N] [--skip N]
// Engines: parakeet-v2, parakeet-v3, apple-speech, apple-dictation
// Manifest line: {"id": "...", "wav": "/path/16k-mono.wav", "text": "reference", "dur": 12.3}
// Output line:   {"id", "hyp", "dur", "sec"}   (sec = wall time of the transcribe call only, file decoding excluded)

struct Item: Decodable { let id: String; let wav: String; let dur: Double }
struct Row: Encodable { let id: String; let hyp: String; let dur: Double; let sec: Double; let err: String? }

var args = Array(CommandLine.arguments.dropFirst())
func opt(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
guard let engine = opt("--engine"), let manifest = opt("--manifest"), let outPath = opt("--out") else {
    FileHandle.standardError.write(Data("usage: asr-bench --engine E --manifest M --out O [--limit N] [--skip N]\n".utf8))
    exit(2)
}
let limit = opt("--limit").flatMap(Int.init)
let skip = opt("--skip").flatMap(Int.init) ?? 0

protocol Engine { func transcribe(wav: URL) async throws -> String }

func samples16k(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1 else {
        throw NSError(domain: "asr-bench", code: 1, userInfo: [NSLocalizedDescriptionKey: "not 16 kHz mono: \(url.lastPathComponent)"])
    }
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
}

// Parakeet, loaded like the keyboard does: Core ML, Neural Engine, one chunk at a time, fresh decoder state per clip.
final class Parakeet: Engine {
    let manager: AsrManager
    init(version: AsrModelVersion) async throws {
        let models = try await AsrModels.downloadAndLoad(version: version)
        manager = AsrManager(config: ASRConfig(parallelChunkConcurrency: 1))
        try await manager.loadModels(models)
    }
    func transcribe(wav: URL) async throws -> String {
        let samples = try samples16k(wav)
        let layers = await manager.decoderLayerCount
        var state = TdtDecoderState.make(decoderLayers: layers)
        return try await manager.transcribe(samples, decoderState: &state).text
    }
}

// Apple SpeechAnalyzer with the module and preset Aere uses (OnDeviceSpeechModel.makeModule). Final results only.
final class AppleAnalyzer: Engine {
    let dictation: Bool
    let locale = Locale(identifier: "en-US")
    init(dictation: Bool) async throws {
        self.dictation = dictation
        // Make sure the model is installed (the harness never silently downloads mid-run).
        let module = makeModule()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            FileHandle.standardError.write(Data("installing Apple speech model...\n".utf8))
            try await request.downloadAndInstall()
        }
    }
    func makeModule() -> any SpeechModule {
        dictation ? DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
                  : SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
    }
    func transcribe(wav: URL) async throws -> String {
        let file = try AVAudioFile(forReading: wav)
        if let t = makeModule() as? SpeechTranscriber {
            let analyzer = SpeechAnalyzer(modules: [t])
            let results = Task { () -> String in
                var text = ""
                for try await r in t.results where r.isFinal { text += String(r.text.characters) }
                return text
            }
            try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
            return try await results.value
        } else if let t = makeModule() as? DictationTranscriber {
            let analyzer = SpeechAnalyzer(modules: [t])
            let results = Task { () -> String in
                var text = ""
                for try await r in t.results where r.isFinal { text += String(r.text.characters) }
                return text
            }
            try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
            return try await results.value
        }
        throw NSError(domain: "asr-bench", code: 2)
    }
}

let impl: Engine
switch engine {
case "parakeet-v2": impl = try await Parakeet(version: .v2)
case "parakeet-v3": impl = try await Parakeet(version: .v3)
case "apple-speech": impl = try await AppleAnalyzer(dictation: false)
case "apple-dictation": impl = try await AppleAnalyzer(dictation: true)
default:
    FileHandle.standardError.write(Data("unknown engine \(engine)\n".utf8)); exit(2)
}

var items = try String(contentsOfFile: manifest, encoding: .utf8).split(separator: "\n").map {
    try JSONDecoder().decode(Item.self, from: Data($0.utf8))
}
items = Array(items.dropFirst(skip))
if let limit { items = Array(items.prefix(limit)) }

// Warm-up: one clip, not scored (Core ML compiles and ANE loads on first use).
if let first = items.first { _ = try? await impl.transcribe(wav: URL(fileURLWithPath: first.wav)) }

FileManager.default.createFile(atPath: outPath, contents: nil)
let out = try FileHandle(forWritingTo: URL(fileURLWithPath: outPath))
let encoder = JSONEncoder()
var done = 0
let start = Date()
for item in items {
    let t0 = Date()
    var hyp = "", err: String? = nil
    do { hyp = try await impl.transcribe(wav: URL(fileURLWithPath: item.wav)) } catch { err = "\(error)" }
    let row = Row(id: item.id, hyp: hyp, dur: item.dur, sec: Date().timeIntervalSince(t0), err: err)
    out.write(try encoder.encode(row)); out.write(Data("\n".utf8))
    done += 1
    if done % 200 == 0 {
        FileHandle.standardError.write(Data("\(engine): \(done)/\(items.count) in \(Int(Date().timeIntervalSince(start))) s\n".utf8))
    }
}
try out.close()
FileHandle.standardError.write(Data("\(engine): done \(done) in \(Int(Date().timeIntervalSince(start))) s\n".utf8))
