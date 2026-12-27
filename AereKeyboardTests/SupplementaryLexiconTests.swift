import UIKit
import XCTest

/// What `requestSupplementaryLexicon` returns, entry by entry: how many of the contacts, their capitals, first and last names
/// apart or together. Only runs from `scripts/check-contact-names.sh`, on a simulator with made-up contacts: it prints what it
/// finds, which the keyboard itself never does.
@MainActor
final class SupplementaryLexiconTests: XCTestCase {
    func testReportsTheSupplementaryLexicon() async throws {
        guard ProcessInfo.processInfo.environment["CONTACT_NAMES_REPORT"] == "1" else {
            throw XCTSkip("needs scripts/check-contact-names.sh")
        }
        let controller = UIInputViewController()
        let start = CACurrentMediaTime()
        let answered = expectation(description: "lexicon")
        controller.requestSupplementaryLexicon { lexicon in
            let entries = lexicon.entries.map { "\($0.userInput)=\($0.documentText)" }
            print("LEXICON \(entries.count) entries in \(Int((CACurrentMediaTime() - start) * 1000)) ms")
            for entry in entries.sorted().prefix(400) { print("LEXICON ENTRY \(entry)") }
            answered.fulfill()
        }
        await fulfillment(of: [answered], timeout: 20)
    }
}
