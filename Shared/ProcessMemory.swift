import Darwin
import Foundation
import os

/// This process's memory as iOS counts it, in one reading: the one memory probe of the keyboard, the app and the tests.
/// A reading takes about a microsecond and may be made on any thread.
struct ProcessMemory: Equatable, Sendable, CustomStringConvertible {
    static let megabyte = 1_048_576

    /// `phys_footprint`: what iOS holds against the process's limit.
    var footprint = 0
    /// The highest `footprint` since the process started, spikes between two readings included.
    var peak = 0
    /// `os_proc_available_memory()`: what may still be added before iOS ends the process. 0 where there is no limit (the
    /// simulator).
    var available = 0
    /// The Neural Engine's memory for this process where iOS counts it outside the footprint (seen on iOS 27.2).
    var neural = 0

    static func now() -> ProcessMemory {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        var memory = ProcessMemory(available: Int(os_proc_available_memory()))
        guard result == KERN_SUCCESS else { return memory }
        memory.footprint = Int(info.phys_footprint)
        memory.peak = Int(info.ledger_phys_footprint_peak)
        memory.neural = Int(info.ledger_tag_neural_nofootprint + info.ledger_tag_neural_nofootprint_compressed)
        return memory
    }

    /// The process's limit, nil where there is none.
    var limit: Int? { available > 0 ? footprint + available : nil }

    /// Whether `bytes` more fit. No limit counts as enough.
    func hasFree(_ bytes: Int) -> Bool { available == 0 || available >= bytes }

    var description: String {
        String(format: "[limit %.0f MB, footprint %.1f MB, available %.1f MB, neural %.0f MB]",
               Self.mb(footprint + available), Self.mb(footprint), Self.mb(available), Self.mb(neural))
    }

    static func mb(_ bytes: Int) -> Double { Double(bytes) / Double(megabyte) }
}

/// The highest footprint between `start` and `stop`, read off the main thread every few milliseconds.
final class FootprintPeak: @unchecked Sendable {
    private let interval: DispatchTimeInterval
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var peak = 0
    private var timer: DispatchSourceTimer?

    init(every interval: DispatchTimeInterval = .milliseconds(20), qos: DispatchQoS = .utility) {
        self.interval = interval
        queue = DispatchQueue(label: "com.sanskarthapa.aere.footprint-peak", qos: qos)
    }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.record() }
        timer.resume()
        self.timer = timer
    }

    private func record() {
        let footprint = ProcessMemory.now().footprint
        lock.lock()
        peak = max(peak, footprint)
        lock.unlock()
    }

    /// The highest footprint seen. Calling it again returns the same or a higher one.
    @discardableResult
    func stop() -> Int {
        timer?.cancel()
        timer = nil
        record()
        lock.lock()
        defer { lock.unlock() }
        return peak
    }
}

/// How much memory the keyboard may use, and how much one change may add ("Memory limit for a change" in
/// docs/performance.md). Over its limit, iOS ends the keyboard at once and shows Apple's in its place.
enum KeyboardMemoryBudget {
    /// The smallest keyboard limit measured on an iPhone (`KeyboardLimitHints`: iPhone 12 Pro Max, iOS 27.2.1). Other
    /// iPhones allow more (about 177 MB on an iPhone 16 or 17 Pro), but the keyboard has to live on this one.
    static let smallestKnownLimit = 77 * ProcessMemory.megabyte

    // The whole keyboard without the speech model, which only loads where the limit is at least 131 MB.
    // Measured in the simulator with scripts/keyboard-memory.sh: up to 55 MB at rest, 58 MB at the highest. These leave
    // 12 MB below the smallest limit at the peak, because an iPhone doesn't count exactly as the simulator does.
    static let keyboardAtRest = 60 * ProcessMemory.megabyte
    static let keyboardPeak = 65 * ProcessMemory.megabyte

    // What one change may add.
    static let changeAtRest = 1 * ProcessMemory.megabyte
    static let changePeak = 4 * ProcessMemory.megabyte
}
