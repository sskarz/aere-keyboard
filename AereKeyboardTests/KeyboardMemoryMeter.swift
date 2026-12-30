import Darwin
import XCTest

/// Measures what a piece of the keyboard costs in memory and fails when it is over the limit for a change
/// (`KeyboardMemoryBudget`, "Memory limit for a change" in docs/performance.md):
///
///     func testMemoryClipboardPanel() async throws {
///         let keyboard = ...                                    // whatever is there without the change
///         try await KeyboardMemoryMeter.measure("clipboard panel", warmUp: { keyboard.type("hello") },
///                                               giveBack: { keyboard.releaseCaches() }) {
///             keyboard.openClipboard()
///             keyboard.closeClipboard()
///         }
///     }
///
/// `warmUp` runs first and isn't counted: what the keyboard has anyway. Then the closure runs `repeats` times. What it left
/// behind after the last run is "kept" (so what it loads once counts), the highest footprint meanwhile is "peak", and what
/// is still there after `giveBack` (a memory warning, or the keyboard going) is "left".
@MainActor
enum KeyboardMemoryMeter {
    struct Cost: CustomStringConvertible {
        var name: String
        var repeats: Int
        // Bytes over the footprint after `warmUp`.
        var first = 0
        var kept = 0
        var peak = 0
        var left: Int?

        var description: String {
            func mb(_ bytes: Int) -> String { String(format: "%+.2f", ProcessMemory.mb(bytes)) }
            return "MEMORY \(name): kept \(mb(kept)) MB (\(mb(first)) after the first of \(repeats) runs), peak \(mb(peak)) MB"
                + (left.map { ", left \(mb($0)) MB" } ?? "")
        }

        /// What is over the limits, in words; empty when nothing is.
        func overLimit(atRest: Int, peak peakLimit: Int) -> [String] {
            var over: [String] = []
            func check(_ what: String, _ bytes: Int, _ limit: Int) {
                if bytes > limit { over.append(String(format: "%@ %.2f MB, the limit is %.2f", what, ProcessMemory.mb(bytes), ProcessMemory.mb(limit))) }
            }
            check("keeps", kept, atRest)
            check("peaks at", peak, peakLimit)
            if let left { check("doesn't give back", left, KeyboardMemoryMeter.noise) }
            return over
        }
    }

    /// Two readings of an idle test process differ by up to this much.
    nonisolated static let noise = ProcessMemory.megabyte / 2

    /// Measures, prints one `MEMORY` line, and fails the test over a limit.
    @discardableResult
    static func measure(_ name: String, repeats: Int = 10, atRest: Int = KeyboardMemoryBudget.changeAtRest,
                        peak: Int = KeyboardMemoryBudget.changePeak, warmUp: @MainActor () async throws -> Void = {},
                        giveBack: (@MainActor () async throws -> Void)? = nil, file: StaticString = #filePath, line: UInt = #line,
                        _ body: @MainActor () async throws -> Void) async throws -> Cost {
        let cost = try await cost(name, repeats: repeats, warmUp: warmUp, giveBack: giveBack, body)
        for over in cost.overLimit(atRest: atRest, peak: peak) { XCTFail("\(name) \(over)", file: file, line: line) }
        return cost
    }

    /// The same without the limits.
    static func cost(_ name: String, repeats: Int = 10, warmUp: @MainActor () async throws -> Void = {},
                     giveBack: (@MainActor () async throws -> Void)? = nil, _ body: @MainActor () async throws -> Void) async throws -> Cost {
        try await warmUp()
        let base = await settledFootprint()
        let lifetimePeak = ProcessMemory.now().peak
        let sampler = FootprintPeak(every: .milliseconds(1), qos: .userInteractive)
        sampler.start()
        defer { sampler.stop() }
        var cost = Cost(name: name, repeats: repeats)
        for run in 0..<repeats {
            try await body()
            if run == 0 { cost.first = await settledFootprint() - base }
        }
        // A new high for the process is the exact peak, however short it was; below that the samples have to do.
        let sampled = sampler.stop()
        let highest = ProcessMemory.now().peak
        cost.peak = max(sampled, highest > lifetimePeak ? highest : 0) - base
        cost.kept = await settledFootprint() - base
        if let giveBack {
            try await giveBack()
            cost.left = await settledFootprint() - base
        }
        print(cost)
        return cost
    }

    /// The footprint once it stops moving (two readings 0.25 s apart within 0.1 MB; 10 s at most), without the free
    /// pages malloc holds on to.
    static func settledFootprint() async -> Int {
        var last = Int.max
        for _ in 0..<40 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            malloc_zone_pressure_relief(nil, 0)
            let now = ProcessMemory.now().footprint
            if abs(now - last) < ProcessMemory.megabyte / 10 { return now }
            last = now
        }
        return last
    }
}

/// What single features cost, run by scripts/keyboard-memory.sh --changes. Add yours beside your other tests, as an extension:
/// `extension KeyboardMemoryTests { func testMemoryMyFeature() async throws { … } }`.
///
/// The tests here check the meter itself: it has to see what is kept, a spike that is gone again, and what is given back.
@MainActor
final class KeyboardMemoryTests: XCTestCase {
    private var held: [UnsafeMutableRawPointer] = []

    private func allocate(megabytes: Int) -> UnsafeMutableRawPointer {
        let bytes = megabytes * ProcessMemory.megabyte
        let block = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 16_384)
        memset(block, 1, bytes) // only written pages count
        return block
    }

    func testAProbeReadingHangsTogether() {
        let memory = ProcessMemory.now()
        XCTAssertGreaterThan(memory.footprint, ProcessMemory.megabyte)
        XCTAssertGreaterThanOrEqual(memory.peak, memory.footprint - ProcessMemory.megabyte)
        XCTAssertTrue(ProcessMemory(footprint: 1, available: 0).hasFree(1_000), "no limit is enough")
        XCTAssertNil(ProcessMemory(footprint: 1, available: 0).limit)
        XCTAssertFalse(ProcessMemory(footprint: 1, available: 999).hasFree(1_000))
        XCTAssertEqual(ProcessMemory(footprint: 1, available: 999).limit, 1_000)
    }

    func testSomethingLoadedOnceCountsAsKeptUntilItIsGivenBack() async throws {
        let cost = try await KeyboardMemoryMeter.cost("8 MB loaded once", repeats: 3, giveBack: {
            self.held.forEach { $0.deallocate() }
            self.held = []
        }) {
            if self.held.isEmpty { self.held.append(self.allocate(megabytes: 8)) }
        }
        XCTAssertEqual(ProcessMemory.mb(cost.first), 8, accuracy: 1)
        XCTAssertEqual(ProcessMemory.mb(cost.kept), 8, accuracy: 1)
        XCTAssertLessThan(try XCTUnwrap(cost.left), 2 * ProcessMemory.megabyte)
        XCTAssertEqual(cost.overLimit(atRest: 1, peak: 1).count, cost.left! > KeyboardMemoryMeter.noise ? 3 : 2)
    }

    /// Measured again (3 times at most) when the app around the tests took or gave back megabytes of its own meanwhile. Only here:
    /// in `measure` a second try would miss what a change loads once.
    func testASpikeIsSeenThoughNothingIsKept() async throws {
        var cost: KeyboardMemoryMeter.Cost
        var tries = 0
        repeat {
            tries += 1
            cost = try await KeyboardMemoryMeter.cost("16 MB for a moment", repeats: 3) {
                let block = self.allocate(megabytes: 16)
                // Below the process's highest so far only samples see a spike, and a busy Mac misses one of a millisecond or two.
                try await Task.sleep(nanoseconds: 50_000_000)
                block.deallocate()
            }
        } while tries < 3 && abs(cost.kept) >= 2 * ProcessMemory.megabyte
        XCTAssertGreaterThan(cost.peak, 14 * ProcessMemory.megabyte)
        XCTAssertLessThan(cost.kept, 2 * ProcessMemory.megabyte)
    }
}
