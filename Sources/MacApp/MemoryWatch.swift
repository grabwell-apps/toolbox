import AppKit
import ToolboxCore

/// Notes in the app log when the app's memory peak climbs by another 256 MB, with what was just going on, so a run on
/// a real Mac can tell which job needed the memory (Sidedesk run 9 found a 12.9 GB peak with no clue to its source).
/// One look a minute (and at File Search's phase changes); nothing is written while the peak stays put.
enum MemoryWatch {
    static let step: UInt64 = 256 << 20
    private static var logged: UInt64 = 0
    private static var timer: Timer?
    private static weak var log: RotatingLog?

    /// The app's physical footprint now and its peak since launch, in bytes.
    static func footprint() -> (now: UInt64, peak: UInt64)? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? (info.phys_footprint, UInt64(max(0, info.ledger_phys_footprint_peak))) : nil
    }

    static func start(_ log: RotatingLog) {
        guard !System.selfTest, timer == nil else { return }
        self.log = log
        logged = footprint()?.peak ?? 0
        let t = Timer(timeInterval: 60, repeats: true) { _ in note("a minute went by") }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Call after a job that may need much memory; logs only when the peak has grown by another step since last time.
    static func note(_ what: String) {
        guard !System.selfTest, let log, let f = footprint() else { return }
        guard let line = line(peak: f.peak, now: f.now, after: what) else { return }
        log.log(line)
    }

    /// The log line for a new peak, or nil while the peak hasn't grown by a step (also used by the self-test).
    static func line(peak: UInt64, now: UInt64, after what: String) -> String? {
        guard peak >= logged + step else { return nil }
        logged = peak
        return "Memory: peak \(peak >> 20) MB, now \(now >> 20) MB (after: \(what))"
    }
    static func resetForSelfTest(_ v: UInt64 = 0) { logged = v }
}
