import XCTest

/// What iOS's supplementary lexicon really gives the keyboard, seen from outside: contacts are added to the simulator
/// (`scripts/check-contact-names.sh`), and the keyboard's bar shows whether it knows them. No dictionary has these names, so a
/// completion can only come from the lexicon. Only runs from that script, on a simulator with made-up contacts and nothing else.
final class ContactNamesLiveTests: XCTestCase {
    /// `<what is typed>=<the name>` for every name to look for, comma separated.
    private var wanted: [(typed: String, name: String)] {
        (ProcessInfo.processInfo.environment["CONTACT_NAMES"] ?? "").split(separator: ",").compactMap {
            let pair = $0.split(separator: "=").map(String.init)
            return pair.count == 2 ? (pair[0], pair[1]) : nil
        }
    }

    override func setUp() {
        continueAfterFailure = true
    }

    /// Prints one line a name: what the bar offers for its first letters, and with which capitals.
    func testReportsWhichContactsTheKeyboardKnows() throws {
        guard !wanted.isEmpty else { throw XCTSkip("needs scripts/check-contact-names.sh") }
        let keyboard = LiveKeyboard.launch(self, prefill: "")
        var known = 0
        for (typed, name) in wanted {
            keyboard.type("ask " + typed)
            Thread.sleep(forTimeInterval: 0.8)
            let bar = (0..<3).map { keyboard.element("keyboard.suggestion.\($0)") }.filter(\.exists).map(\.label)
            let found = bar.first { $0.lowercased().contains(name.lowercased()) }
            if found != nil { known += 1 }
            print("CONTACT NAME \(name): \(found.map { "known, offered as \($0)" } ?? "not known") bar=\(bar)")
            for _ in 0..<(typed.count + 4) { keyboard.tapKey("delete", wait: 0.05) }
        }
        print("CONTACT NAMES known \(known) of \(wanted.count)")
        if ProcessInfo.processInfo.environment["CONTACT_NAMES_EXPECTED"] == "all" { XCTAssertEqual(known, wanted.count) }
    }
}
