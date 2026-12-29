import Foundation

/// What the keyboard lets go of before iOS ends it. iOS warns a keyboard late, sometimes not at all, so it also looks for
/// itself: when it has appeared, after a word, before something big, and when a panel opens. A reading takes a microsecond.
///
/// Typing itself needs none of these. The order is by what is missed least; everything comes back by itself, most of it with
/// the next appearance.
enum KeyboardMemoryGuard {
    /// Below this much free, one thing goes at a time; the last two only when it is critical.
    static let low = 16 * ProcessMemory.megabyte
    /// Below this, everything at once.
    static let critical = 8 * ProcessMemory.megabyte
    enum Item: String, CaseIterable {
        /// The emoji keyboard and the ••• panels while they are closed, and drawn emoji.
        case panels
        /// 2.2 MB in the simulator, the most of these.
        case swipeNetwork = "swipe network"
        case neural = "next-word model"
        /// The page that records, while nobody dictates. Closing it gave back next to nothing in the simulator (WebKit keeps what
        /// it loaded), and the next dictation starts later.
        case capture = "microphone page"
        /// The slowest to come back.
        case speechModel = "speech model"
    }

    enum Moment: String {
        case appeared, word, panel, warning
    }

    /// What goes now, of what there is. `available` 0 is a process without a limit (the simulator). `isDictating`: from the mic
    /// press until the text is in, the page and the speech model stay, whatever is left.
    static func toShed(available: Int, held: Set<Item>, isDictating: Bool) -> [Item] {
        guard available > 0, available < low else { return [] }
        let inOrder = Item.allCases.filter { held.contains($0) && !(isDictating && ($0 == .capture || $0 == .speechModel)) }
        if available < critical { return inOrder }
        return inOrder.first { $0 != .capture && $0 != .speechModel }.map { [$0] } ?? []
    }
}
