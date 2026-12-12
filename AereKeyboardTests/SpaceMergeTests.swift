import UIKit
import XCTest

/// A space tap that was a bottom-row letter ("about" → "a out", "five" → "fi e"): the next word boundary reads the
/// two pieces as one word when the tap was close to the letters and the one-word reading clearly wins
/// (docs/research/space-merge-decoding.md). Taps go through the realistic closed-Duo grid's own geometry.
@MainActor
final class SpaceMergeTests: XCTestCase {
    private var doc: MockDocument!
    private var vm: KeyboardViewModel!
    private var grid: NativeKeyboardGridView!

    override func setUp() async throws {
        try await super.setUp()
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autocorrectEnabled = true
        AppGroupConfig.autoCapitalizationEnabled = false
        doc = MockDocument()
        grid = TypingReplayTests.makeLiveGrid()
        grid.touchModel = TouchModelStore(defaults: nil)
        let fresh = KeyboardViewModel()
        fresh.insertTextHandler = { [weak doc] text in doc?.insert(text) }
        fresh.deleteBackwardHandler = { [weak doc] in doc?.deleteBackward() }
        fresh.documentContextBeforeInputProvider = { [weak doc] in doc?.before }
        fresh.documentContextAfterInputProvider = { [weak doc] in doc?.after }
        fresh.hasTextProvider = { [weak doc] in !(doc?.fullText.isEmpty ?? true) }
        fresh.postProcessorProvider = { nil }
        fresh.usePersonalLanguage(PersonalLanguage(defaults: nil))
        fresh.refreshState(hasFullAccess: true, needsInputModeSwitchKey: false, traits: FieldTraits(autocapitalizationType: .none))
        vm = fresh
    }

    override func tearDown() async throws {
        AppGroupConfig.clearLearnedWords()
        AppGroupConfig.autoCapitalizationEnabled = true
        vm = nil
        doc = nil
        grid = nil
        try await super.tearDown()
    }

    private var frames: (letters: [Character: CGRect], space: CGRect?) { grid.letterAndSpaceFrames }

    /// A tap on the space bar right under `letter`: `depth` row pitches below the bar's top edge.
    private func spacePoint(under letter: Character, depth: Double) throws -> CGPoint {
        let f = frames
        let space = try XCTUnwrap(f.space)
        let key = try XCTUnwrap(f.letters[letter])
        let pitchY = f.letters["a"]!.midY - f.letters["q"]!.midY
        return CGPoint(x: key.midX, y: space.minY + CGFloat(depth) * pitchY)
    }

    /// Types `text`: letters at their key centres (with their geometry), " " a space at the bar's centre, and "_" a
    /// space tapped at `edge` (the grid must still read it as a space).
    private func type(_ text: String, edge: CGPoint? = nil) throws {
        for ch in text {
            grid.activeWordPrefix = vm.activeWordPrefix
            switch ch {
            case " ", "_":
                let space = try XCTUnwrap(frames.space)
                let p = ch == "_" ? try XCTUnwrap(edge) : CGPoint(x: space.midX, y: space.midY)
                XCTAssertEqual(grid.resolvedKeyKind(at: p), .space(isRightHalf: false), "the tap is a space")
                vm.recordSpaceTapGeometry(grid.letterLogLikelihoods(at: p))
                vm.handleSpaceTap()
            default:
                let key = try XCTUnwrap(frames.letters[ch])
                vm.recordLetterTapGeometry(grid.letterLogLikelihoods(at: CGPoint(x: key.midX, y: key.midY)))
                vm.handleCharacterTap(String(ch))
            }
        }
    }

    override func invokeTest() {
        if ProcessInfo.processInfo.environment["REPLAY_MERGE_DEBUG"] != nil {
            TextPredictionEngine.jointDebug = { print($0) }
        }
        super.invokeTest()
        TextPredictionEngine.jointDebug = nil
    }

    func testSpaceUnderBIsMergedIntoAbout() throws {
        try type("we will think a_out it ", edge: try spacePoint(under: "b", depth: 0.2))
        XCTAssertEqual(doc.before, "we will think about it ")
    }

    func testSpaceUnderVIsMergedIntoFive() throws {
        try type("just fi_e more minutes ", edge: try spacePoint(under: "v", depth: 0.2))
        XCTAssertEqual(doc.before, "just five more minutes ")
    }

    func testSpaceUnderCMergesAcrossATypo() throws {
        // "because" with c on the space bar: the second piece alone would be split into "a use".
        try type("the road is closed be_ause of the snow ", edge: try spacePoint(under: "c", depth: 0.2))
        XCTAssertEqual(doc.before, "the road is closed because of the snow ")
    }

    func testCentredSpaceNeverMerges() throws {
        // The same pieces with the space tapped at the bar's centre: that space was meant (and nothing else is
        // there to fix it from), so the pieces are left to the ordinary corrections.
        XCTAssertNil(TextPredictionEngine.spaceAsLetter(grid.letterLogLikelihoods(at: try spacePoint(under: "b", depth: 0.55))))
    }

    func testRealPairsTypedOnTheSpaceBarsTopEdgeStay() throws {
        for sentence in ["we can be a team on the bus ", "we are in a cab now ", "so me and you can go ", "a man came in "] {
            doc = MockDocument()
            vm.insertTextHandler = { [weak doc] text in doc?.insert(text) }
            vm.deleteBackwardHandler = { [weak doc] in doc?.deleteBackward() }
            vm.documentContextBeforeInputProvider = { [weak doc] in doc?.before }
            vm.documentContextAfterInputProvider = { [weak doc] in doc?.after }
            vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
            for letter: Character in ["c", "v", "b", "n", "m"] {
                // Only where the space bar sits under the letter (on the closed Duo, "." is under m).
                guard grid.resolvedKeyKind(at: try spacePoint(under: letter, depth: 0.2)) == .space(isRightHalf: false) else { continue }
                doc.reset()
                vm.handleTextDidChange(traits: FieldTraits(autocapitalizationType: .none))
                try type(sentence.replacingOccurrences(of: " ", with: "_"), edge: try spacePoint(under: letter, depth: 0.2))
                XCTAssertEqual(doc.before, sentence, "space taps under \(letter)")
            }
        }
    }

    func testMergedWordRevertsToWhatWasTyped() throws {
        try type("we will think a_out", edge: try spacePoint(under: "b", depth: 0.2))
        vm.handleSpaceTap()
        XCTAssertEqual(doc.before, "we will think about ")
        vm.beginDeletePress()
        vm.endDeletePress()
        XCTAssertEqual(doc.before, "we will think a out")
    }
}
