// Runs the keyboard's own swipe decoder, optimised, on recorded swipes: no simulator, no app. Built by ../bench.sh from the
// same source files the keyboard uses.
//
//   bench <en_US.kbdict> <swipes.json> [--network Swipe.kbswipe] [--count N] [--threads N] [--recall]
//         [--names names.kbnames] [--own words.txt] [--set name=value]... [--try name=v1,v2,...]... [--out results.json]
//
// --count takes N swipes evenly across the file. --try goes through the named weights one after another and keeps the best
// value of each (tune on dev only). --names adds a list of common names, --own a person's own words (one a line): the swipes are
// then also read without them, and it says what they won and which of the dictionary's words they lost. --recall also says how often the word is among the candidates at all.
import Foundation

struct Swipe: Decodable {
    var id: Int?
    var word: String
    var previous: String?
    var previous2: String?
    var startsSentence: Bool
    var x: [Double]
    var y: [Double]
    var t: [Double]
}
struct SwipeFile: Decodable { var swipes: [Swipe] }

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

typealias Parameters = SwipeDecoder.Parameters
let knobs: [String: WritableKeyPath<Parameters, Float>] = [
    "lmWeight": \.lmWeight, "geometryShare": \.geometryShare, "networkWeight": \.networkWeight, "rareCasedCost": \.rareCasedCost,
    "letterCost": \.letterCost, "ownWordCost": \.ownWordCost, "nameCost": \.nameCost, "nameRarityWeight": \.nameRarityWeight,
    "knownNameBonus": \.knownNameBonus, "startRadius": \.startRadius, "endRadius": \.endRadius, "nearRadius": \.nearRadius,
    "minLengthRatio": \.minLengthRatio, "maxLengthRatio": \.maxLengthRatio, "locationWeight": \.locationWeight,
    "shapeWeight": \.shapeWeight, "roughMargin": \.roughMargin, "networkMargin": \.networkMargin,
]
let counts: [String: WritableKeyPath<Parameters, Int>] = [
    "prefilter": \.prefilter, "networkPrefilter": \.networkPrefilter, "shortlist": \.shortlist, "maxStartKeys": \.maxStartKeys, "maxEndKeys": \.maxEndKeys,
]
func set(_ name: String, _ value: String, in p: inout Parameters) {
    if let knob = knobs[name], let v = Float(value) { p[keyPath: knob] = v }
    else if let knob = counts[name], let v = Int(value) { p[keyPath: knob] = v }
    else { fail("no weight \(name)=\(value); there are \((Array(knobs.keys) + counts.keys).sorted().joined(separator: ", "))") }
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else { fail("bench <en_US.kbdict> <swipes.json> [options]") }
let dictionaryURL = URL(fileURLWithPath: arguments.removeFirst()), swipesURL = URL(fileURLWithPath: arguments.removeFirst())
var networkURL: URL?, count = 0, threads = 4, recall = false, outURL: URL?
var namesURL: URL?, ownURL: URL?
var fixed: [(String, String)] = [], trials: [(String, [String])] = []
while !arguments.isEmpty {
    let option = arguments.removeFirst()
    if option == "--recall" { recall = true; continue }
    guard !arguments.isEmpty else { fail("\(option) needs a value") }
    let value = arguments.removeFirst()
    let pair = value.split(separator: "=").map(String.init)
    switch option {
    case "--network": networkURL = URL(fileURLWithPath: value)
    case "--count": count = Int(value) ?? 0
    case "--threads": threads = max(1, Int(value) ?? 4)
    case "--names": namesURL = URL(fileURLWithPath: value)
    case "--own": ownURL = URL(fileURLWithPath: value)
    case "--out": outURL = URL(fileURLWithPath: value)
    case "--set" where pair.count == 2: fixed.append((pair[0], pair[1]))
    case "--try" where pair.count == 2: trials.append((pair[0], pair[1].split(separator: ",").map(String.init)))
    default: fail("what is \(option) \(value)?")
    }
}

guard let model = LanguageModel(url: dictionaryURL) else { fail("can't read \(dictionaryURL.path)") }
guard let data = try? Data(contentsOf: swipesURL), var swipes = try? JSONDecoder().decode(SwipeFile.self, from: data).swipes else {
    fail("can't read \(swipesURL.path)")
}
swipes = swipes.filter { min($0.x.count, $0.y.count, $0.t.count) >= 3 }
if count > 0, count < swipes.count { swipes = (0..<count).map { swipes[$0 * swipes.count / count] } }

// The recording's own keyboard: ten keys across about 402 points, rows 56.8 points down.
let pitch = 40.2, row = 56.8
var centers: [Character: CGPoint] = [:]
for (r, (letters, offset)) in [("qwertyuiop", 0.0), ("asdfghjkl", 0.5), ("zxcvbnm", 1.5)].enumerated() {
    for (c, letter) in letters.enumerated() {
        centers[letter] = CGPoint(x: (0.5 + offset + Double(c)) * pitch, y: (0.5 + Double(r)) * row)
    }
}
func letters(_ word: String) -> String { String(word.lowercased().filter { $0 >= "a" && $0 <= "z" }) }

struct Score {
    var top1 = 0, top3 = 0, found = 0, empty = 0, inDictionary = 0
    var top1InDictionary = 0, top3InDictionary = 0, foundInDictionary = 0
    var milliseconds: [Double] = []
    /// 1 where the first candidate was right, in file order.
    var right: [Int] = []
    /// The first candidate, in file order.
    var read: [String] = []
}

var names: SwipeWordTable?, own: [String] = []
if let namesURL {
    guard let table = SwipeWordTable(url: namesURL) else { fail("can't read \(namesURL.path)") }
    names = table
}
if let ownURL {
    guard let text = try? String(contentsOf: ownURL, encoding: .utf8) else { fail("can't read \(ownURL.path)") }
    own = text.split(separator: "\n").map(String.init)
}
let extra = SwipeVocabulary.build(own, learned: [], models: [model], names: names)[0]
let known = swipes.map { model.contains(letters($0.word)) || model.contains($0.word.lowercased()) }

// One network a thread: a network reads one swipe at a time.
let networks: [SwipeNetwork?] = (0..<threads).map { _ in networkURL.map { SwipeNetwork(url: $0) } }
if let network = networks[0] {
    network.prewarm()
    guard network.loadState == .loaded else { fail("the network can't be read") }
}

func run(_ parameters: Parameters, recall: Bool = false, extra: SwipeExtraWords? = extra) -> Score {
    var parts = [Score](repeating: Score(), count: threads)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: threads) { thread in
        let decoder = networkURL == nil ? SwipeDecoder(model: model, parameters: parameters)
            : SwipeDecoder(model: model, network: networks[thread], networkParameters: parameters)
        var score = Score()
        for i in (swipes.count * thread / threads)..<(swipes.count * (thread + 1) / threads) {
            let swipe = swipes[i]
            let n = min(swipe.x.count, swipe.y.count, swipe.t.count)
            let path = (0..<n).map { CGPoint(x: swipe.x[$0] * 10 * pitch, y: swipe.y[$0] * 3 * row) }
            let times = swipe.t.prefix(n).map { $0 / 1000 }
            func decode(_ limit: Int) -> [String] {
                decoder.decode(path: path, times: times, keyCenters: centers, keyWidth: pitch, prev2: swipe.previous2, prev1: swipe.previous,
                               atSentenceStart: swipe.startsSentence, limit: limit, extra: extra).map { letters($0.word) }
            }
            let start = DispatchTime.now().uptimeNanoseconds
            let read = decode(3)
            score.milliseconds.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            let target = letters(swipe.word)
            let isRight = read.first == target
            score.right.append(isRight ? 1 : 0)
            score.read.append(read.first ?? "")
            if isRight { score.top1 += 1 }
            if read.contains(target) { score.top3 += 1 }
            if read.isEmpty { score.empty += 1 }
            if known[i] {
                score.inDictionary += 1
                if isRight { score.top1InDictionary += 1 }
                if read.contains(target) { score.top3InDictionary += 1 }
            }
            if recall, decode(parameters.prefilter).contains(target) {
                score.found += 1
                if known[i] { score.foundInDictionary += 1 }
            }
        }
        lock.withLock { parts[thread] = score }
    }
    return parts.reduce(into: Score()) { all, part in
        all.top1 += part.top1; all.top3 += part.top3; all.found += part.found; all.empty += part.empty
        all.inDictionary += part.inDictionary; all.top1InDictionary += part.top1InDictionary
        all.top3InDictionary += part.top3InDictionary; all.foundInDictionary += part.foundInDictionary
        all.milliseconds += part.milliseconds; all.right += part.right
        all.read += part.read
    }
}

func percent(_ part: Int, _ whole: Int) -> String { String(format: "%.2f%%", 100 * Double(part) / Double(max(1, whole))) }
func describe(_ s: Score) -> String {
    let sorted = s.milliseconds.sorted()
    func at(_ share: Double) -> String { String(format: "%.2f", sorted[Int(Double(sorted.count - 1) * share)]) }
    return "swipes=\(swipes.count) top1=\(percent(s.top1, swipes.count)) top3=\(percent(s.top3, swipes.count)) empty=\(s.empty) "
        + "in-dictionary=\(s.inDictionary) top1-of-those=\(percent(s.top1InDictionary, s.inDictionary)) "
        + "top3-of-those=\(percent(s.top3InDictionary, s.inDictionary)) "
        + "p50=\(at(0.5))ms p95=\(at(0.95))ms p99=\(at(0.99))ms (this Mac, not an iPhone)"
}

var best = networkURL == nil ? Parameters() : Parameters.withNetwork
for (name, value) in fixed { set(name, value, in: &best) }
var score = run(best, recall: recall)
print("BENCH \(networkURL == nil ? "geometry" : "network") \(describe(score))")
if recall { print("RECALL all=\(percent(score.found, swipes.count)) in-dictionary=\(percent(score.foundInDictionary, score.inDictionary))") }
for (name, values) in trials {
    var kept = "as it was"
    for value in values {
        var p = best
        set(name, value, in: &p)
        let tried = run(p)
        print("TRY \(name)=\(value) \(describe(tried))")
        if tried.top1 > score.top1 { score = tried; best = p; kept = value }
    }
    print("KEEP \(name) \(kept)")
}
if !extra.isEmpty {
    let without = run(best, extra: nil)
    var won = 0, lost = 0, missingWon = 0, missing = 0, examples: [String] = []
    for i in swipes.indices {
        if !known[i] { missing += 1 }
        guard score.right[i] != without.right[i] else { continue }
        if known[i] {
            if score.right[i] == 1 { won += 1 } else {
                lost += 1
                examples.append("\(letters(swipes[i].word))>\(score.read[i])")
            }
        } else { missingWon += score.right[i] - without.right[i] }
    }
    print("WITHOUT \(describe(without))")
    print("EXTRA own=\(extra.own?.count ?? 0) (\(extra.own?.byteCount ?? 0) bytes) names=\(extra.names?.count ?? 0) (\(extra.names?.byteCount ?? 0) bytes)"
        + " missing-words-won=\(missingWon)/\(missing) dictionary-words-lost=\(lost) won=\(won) of \(score.inDictionary)")
    print("LOST \(examples.prefix(60).joined(separator: " "))")
}
if let outURL {
    let result: [String: Any] = ["ids": swipes.map { $0.id ?? 0 }, "right": score.right, "known": known.map { $0 ? 1 : 0 }]
    try JSONSerialization.data(withJSONObject: result).write(to: outURL)
}
