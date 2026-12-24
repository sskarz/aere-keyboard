import UIKit
import XCTest

/// `SwipeNetwork` against the numbers the Python side computed (tools/train_swipe/export.py), and `SwipeDecoder` with and
/// without it. `swipe-tiny` is a small network of random weights: it reads nothing, but every step of the pass runs.
@MainActor
final class SwipeNetworkTests: XCTestCase {
    private struct Parity: Decodable {
        struct Case: Decodable {
            var word: String
            var x: [Double]
            var y: [Double]
            var t: [Double]?
            var features: [[Float]]
            var logProbs: [[Double]]
            var cost: Float
        }
        var cases: [Case]
    }

    private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    private func fixture(_ name: String, _ ext: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext), "\(name).\(ext) is not in the test bundle")
    }

    private func keys(of word: String) -> [Int] {
        word.utf8.map { Int($0) - 97 }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
    }

    /// QWERTY in pitches, q at (0, 0).
    private let qwerty: (x: [Float], y: [Float]) = {
        var x = [Float](repeating: .nan, count: 26), y = x
        for (row, (letters, offset)) in [("qwertyuiop", Float(0)), ("asdfghjkl", 0.5), ("zxcvbnm", 1.5)].enumerated() {
            for (column, letter) in letters.utf8.enumerated() {
                x[Int(letter) - 97] = offset + Float(column)
                y[Int(letter) - 97] = Float(row)
            }
        }
        return (x, y)
    }()

    /// The path as `SwipeDecoder.decode` hands it over: points that didn't move dropped.
    private func read(_ c: Parity.Case, with network: SwipeNetwork) -> SwipeNetwork.Reading? {
        var x: [Float] = [], y: [Float] = [], t: [Double] = []
        for i in c.x.indices {
            if let lastX = x.last, let lastY = y.last, hypot(Float(c.x[i]) - lastX, Float(c.y[i]) - lastY) <= 1e-4 { continue }
            x.append(Float(c.x[i])); y.append(Float(c.y[i]))
            if let times = c.t { t.append(times[i]) }
        }
        return network.read(x: x, y: y, times: c.t == nil ? nil : t, keyX: qwerty.x, keyY: qwerty.y)
    }

    private func assertParity(network url: URL, cases: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let network = SwipeNetwork(url: url)
        let parity = try JSONDecoder().decode(Parity.self, from: Data(contentsOf: cases))
        XCTAssertFalse(parity.cases.isEmpty, file: file, line: line)
        for c in parity.cases {
            let reading = try XCTUnwrap(read(c, with: network), c.word, file: file, line: line)
            for (point, expected) in c.features.enumerated() {
                for (i, value) in expected.enumerated() {
                    XCTAssertEqual(reading.features[point * SwipeNetwork.features + i], value, accuracy: 2e-3,
                                   "\(c.word) feature \(i) at \(point)", file: file, line: line)
                }
            }
            for (step, expected) in c.logProbs.enumerated() {
                for (k, value) in expected.enumerated() {
                    XCTAssertEqual(reading.probabilities[step * SwipeNetwork.classes + k], exp(value), accuracy: 2e-3,
                                   "\(c.word) class \(k) at \(step)", file: file, line: line)
                }
            }
            XCTAssertEqual(cost(reading.probabilities, keys(of: c.word)), c.cost, accuracy: 0.05, c.word, file: file, line: line)
        }
    }

    private func cost(_ probabilities: [Double], _ keys: [Int]) -> Float {
        var scratch = [Double](repeating: 0, count: 2 * keys.count + 1)
        return SwipeNetwork.Reading.cost(probabilities, keys: keys, count: keys.count, scratch: &scratch)
    }

    func testReadsLikeThePythonNetwork() throws {
        try assertParity(network: fixture("swipe-tiny", "kbswipe"), cases: fixture("swipe-tiny", "json"))
    }

    /// The trained one, once it is bundled.
    func testBundledNetworkReadsLikeThePythonNetwork() throws {
        guard let url = Bundle(for: SwipeNetwork.self).url(forResource: "Swipe", withExtension: "kbswipe") else {
            let source = Self.repository.appendingPathComponent("AereKeyboard/Resources/Swipe.kbswipe")
            guard !FileManager.default.fileExists(atPath: source.path) else {
                return XCTFail("Swipe.kbswipe is in the repository but not in this target")
            }
            throw XCTSkip("no trained network yet")
        }
        let project = try String(contentsOf: Self.repository.appendingPathComponent("Aere.xcodeproj/project.pbxproj"), encoding: .utf8)
        XCTAssertGreaterThanOrEqual(project.components(separatedBy: "/* Swipe.kbswipe in Resources */ = {").count - 1, 2,
                                    "the keyboard and this target both need the file")
        try assertParity(network: url, cases: fixture("swipe-parity", "json"))
        let size = try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertLessThan(size, 1_500_000, "the file's budget")
    }

    /// The forward pass adds up every way to spread a word over the steps, and nothing else: over all words of up to
    /// `steps` letters the probabilities can't exceed 1, and a certain path costs nothing.
    func testCostOfACertainWordIsZeroAndOfAnotherHopeless() {
        var p = [Double](repeating: 0, count: SwipeNetwork.steps * SwipeNetwork.classes)
        for step in 0..<SwipeNetwork.steps {
            let c = step < 10 ? 19 : step < 12 ? 26 : step < 20 ? 7 : 4 // t, nothing, h, e
            p[step * SwipeNetwork.classes + c] = 1
        }
        XCTAssertEqual(cost(p, keys(of: "the")), 0, accuracy: 1e-5)
        XCTAssertEqual(cost(p, keys(of: "to")), SwipeNetwork.Reading.hopeless)
        XCTAssertEqual(cost(p, []), SwipeNetwork.Reading.hopeless)
    }

    func testDamagedFilesAreRefused() throws {
        let whole = try Data(contentsOf: fixture("swipe-tiny", "kbswipe"))
        let folder = FileManager.default.temporaryDirectory
        for (name, data) in [("short", whole.dropLast(2)), ("long", whole + [0, 0]), ("magic", Data("XXXX".utf8) + whole.dropFirst(4)),
                             ("empty", Data())] {
            let url = folder.appendingPathComponent("swipe-\(name)-\(UUID().uuidString).kbswipe")
            try Data(data).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let network = SwipeNetwork(url: url)
            network.prewarm()
            XCTAssertEqual(network.loadState, .failed, name)
            XCTAssertNil(network.read(x: [0, 1], y: [0, 0], times: nil, keyX: qwerty.x, keyY: qwerty.y), name)
        }
    }

    func testGoesAtAMemoryWarningAndComesBackWithTheKeyboard() throws {
        let network = SwipeNetwork(url: try fixture("swipe-tiny", "kbswipe"))
        func reads() -> Bool { network.read(x: [0, 3], y: [0, 1], times: nil, keyX: qwerty.x, keyY: qwerty.y) != nil }
        XCTAssertTrue(reads(), "loads at the first swipe")
        network.unload(backOff: true)
        XCTAssertFalse(reads(), "stays away after a memory warning")
        network.prewarm()
        XCTAssertTrue(reads(), "back when the keyboard next appears")
        network.unload()
        network.setDictating(true)
        XCTAssertFalse(reads(), "nothing loads while dictating")
        network.setDictating(false)
        XCTAssertTrue(reads())
    }

    /// Without the network a swipe is decoded exactly as by a decoder that never had one.
    func testFallsBackToGeometry() throws {
        let model = try XCTUnwrap(LanguageModel.shared)
        let missing = SwipeNetwork(url: nil)
        let backedOff = SwipeNetwork(url: try fixture("swipe-tiny", "kbswipe"))
        backedOff.unload(backOff: true)
        var centers: [Character: CGPoint] = [:]
        for k in 0..<26 { centers[Character(UnicodeScalar(UInt8(97 + k)))] = CGPoint(x: 20 + 40 * CGFloat(qwerty.x[k]), y: 28 + 56 * CGFloat(qwerty.y[k])) }
        for word in ["the", "hello", "keyboard", "good", "world"] {
            let corners = keys(of: word).map { centers[Character(UnicodeScalar(UInt8(97 + $0)))]! }
            let path = zip(corners, corners.dropFirst()).flatMap { a, b in
                (0..<8).map { CGPoint(x: a.x + (b.x - a.x) * CGFloat($0) / 8, y: a.y + (b.y - a.y) * CGFloat($0) / 8) }
            } + [corners.last!]
            let plain = SwipeDecoder(model: model).decode(path: path, keyCenters: centers, keyWidth: 40)
            XCTAssertEqual(plain.first?.word.lowercased(), word)
            for network in [missing, backedOff] {
                XCTAssertEqual(SwipeDecoder(model: model, network: network).decode(path: path, keyCenters: centers, keyWidth: 40), plain, word)
            }
        }
    }

    /// Words and scores recorded from the decoder as it was before the network (main at bac2737), on made-up swipes: today's
    /// must give the same without a network. The file holds the swipes too.
    func testWithoutANetworkSwipesAreDecodedAsBefore() throws {
        struct Golden: Decodable {
            struct Board: Decodable { var keys: [String: [Double]]; var keyWidth: Double }
            struct Swipe: Decodable {
                var board: Int, x: [Double], y: [Double], t: [Double]?, prev1: String?, prev2: String?, start: Bool
                var words: [String], scores: [Float]
            }
            var boards: [Board], swipes: [Swipe]
        }
        // From the source tree: no English string literal of the test sources may reach the language model's build.
        let url = Self.repository.appendingPathComponent("AereKeyboardTests/Fixtures/swipe-golden.json")
        let golden = try JSONDecoder().decode(Golden.self, from: Data(contentsOf: url))
        XCTAssertGreaterThan(golden.swipes.count, 100)
        let model = try XCTUnwrap(LanguageModel.shared)
        for decoder in [SwipeDecoder(model: model), SwipeDecoder(model: model, network: SwipeNetwork(url: nil))] {
            for (i, s) in golden.swipes.enumerated() {
                let board = golden.boards[s.board]
                let centers = Dictionary(uniqueKeysWithValues: board.keys.map { (Character($0.key), CGPoint(x: $0.value[0], y: $0.value[1])) })
                let found = decoder.decode(path: zip(s.x, s.y).map { CGPoint(x: $0, y: $1) }, times: s.t, keyCenters: centers,
                                           keyWidth: board.keyWidth, prev2: s.prev2, prev1: s.prev1, atSentenceStart: s.start, limit: 5)
                XCTAssertEqual(found.map(\.word), s.words, "swipe \(i)")
                for (c, score) in zip(found, s.scores) { XCTAssertEqual(c.score, score, accuracy: 1e-3, "swipe \(i) \(c.word)") }
            }
        }
    }

    /// Two decoders compared with each other get one reading, or none: `ReadingSource.given`.
    func testAGivenReadingIsUsedAsItIs() throws {
        let model = try XCTUnwrap(LanguageModel.shared)
        let network = SwipeNetwork(url: try fixture("swipe-tiny", "kbswipe"))
        let decoder = SwipeDecoder(model: model, network: network)
        var centers: [Character: CGPoint] = [:]
        for k in 0..<26 { centers[Character(UnicodeScalar(UInt8(97 + k)))] = CGPoint(x: 20 + 40 * CGFloat(qwerty.x[k]), y: 28 + 56 * CGFloat(qwerty.y[k])) }
        let path = [centers["t"]!, centers["h"]!, centers["e"]!]
        let reading = try XCTUnwrap(decoder.read(path: path, keyCenters: centers, keyWidth: 40))
        let own = decoder.decode(path: path, keyCenters: centers, keyWidth: 40)
        network.unload(backOff: true) // the memory warning between two decoders of one swipe
        XCTAssertEqual(decoder.decode(path: path, keyCenters: centers, keyWidth: 40, reading: .given(reading)), own)
        XCTAssertNil(decoder.read(path: path, keyCenters: centers, keyWidth: 40))
        network.prewarm()
        XCTAssertEqual(decoder.decode(path: path, keyCenters: centers, keyWidth: 40, reading: .given(nil)),
                       SwipeDecoder(model: model).decode(path: path, keyCenters: centers, keyWidth: 40))
    }

    /// The network answers only where the letters are English's, on every size of keyboard.
    func testReadsOnlyLayoutsItKnows() throws {
        let network = SwipeNetwork(url: try fixture("swipe-tiny", "kbswipe"))
        let decoder = SwipeDecoder(model: try XCTUnwrap(LanguageModel.shared), network: network)
        for language in [KeyboardLanguage.english, .portuguese, .spanish, .french, .german] {
            for (width, split) in [(CGFloat(402), false), (452, false), (655, false), (801, false), (655, true), (801, true)] {
                let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: KeyboardLayoutMetrics.resolve(
                    width: width, showNumberRow: false, splitEnabled: split).gridHeight))
                grid.showNumberRow = false
                grid.splitKeyboardEnabled = split
                grid.letterLayout = .forLanguage(language)
                grid.page = .letters
                grid.layoutIfNeeded()
                let drawn = grid.letterKeyPositions
                let swipe = SwipePlane.flatten(path: [drawn["t"]![0], drawn["r"]![0], drawn["e"]![0]], times: nil, positions: drawn)
                let reading = decoder.read(path: swipe.path, keyCenters: swipe.centers, keyWidth: grid.letterKeyWidth)
                XCTAssertEqual(reading != nil, [.english, .portuguese].contains(language), "\(language) \(width) split=\(split)")
            }
        }
    }

    /// The decoder's units come from the keys themselves, on every language's layout.
    func testPitchesAreReadFromTheKeys() throws {
        for language in [KeyboardLanguage.english, .spanish, .french, .german, .portuguese] {
            for width: CGFloat in [402, 452, 655, 801] {
                let grid = NativeKeyboardGridView(frame: CGRect(x: 0, y: 0, width: width, height: KeyboardLayoutMetrics.resolve(
                    width: width, showNumberRow: false, splitEnabled: false).gridHeight))
                grid.showNumberRow = false
                grid.splitKeyboardEnabled = false
                grid.letterLayout = .forLanguage(language)
                grid.page = .letters
                grid.layoutIfNeeded()
                let centers = grid.letterKeyCenters
                let rows = TypingLanguageLayout.forLanguage(language).letterRows
                let first = rows[0].map { Character($0) }, last = rows[2].map { Character($0) }.filter { $0 >= "a" && $0 <= "z" }
                let pitches = try XCTUnwrap(SwipePlane.pitches(of: centers))
                XCTAssertEqual(pitches.width, centers[first[1]]!.x - centers[first[0]]!.x, accuracy: 0.6, "\(language) \(width)")
                XCTAssertEqual(pitches.height, (centers[last[0]]!.y - centers[first[0]]!.y) / 2, accuracy: 0.6, "\(language) \(width)")
            }
        }
    }
}
