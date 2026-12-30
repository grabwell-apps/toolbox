import XCTest
import Darwin
@testable import ToolboxCore

/// File Search memory with a big index (BUG 35). Off unless `TOOLBOX_MEMORY_BENCH=<items>` is set, because it builds
/// an index of that many synthetic entries (1.6 M ≈ a few hundred MB at the peak). Run it through the load gate, alone:
///
///     TOOLBOX_MEMORY_BENCH=1600000 scripts/gated.sh swift test -j 2 --filter SearchMemoryBench
///
/// The first run builds the index file under /tmp/toolbox-membench; run the same command again to measure (that run
/// deletes the file unless TOOLBOX_MEMORY_BENCH_KEEP is set). It prints the process's physical footprint (what Activity Monitor and `top` call memory) after each step: the
/// index built and saved, loaded again from the file (as the app does), an empty search, the sort by name, two
/// refreshes (the same search and sort again, as a window does when files change), and the results dropped.
final class SearchMemoryBench: XCTestCase {
    static func footprint() -> (now: Double, peak: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.phys_footprint) / 1_048_576, Double(info.ledger_phys_footprint_peak) / 1_048_576)
    }

    /// A deterministic tree that looks like a disk: folders 2–12 levels deep, names of 6–40 bytes, numbers in names,
    /// one name in twenty not plain ASCII.
    static func makeIndex(items: Int) -> FileIndex {
        var rng = SplitMix(seed: 35)
        let words = ["Library", "Application Support", "Caches", "Contents", "Resources", "Frameworks", "com.example.helper",
                     "en.lproj", "Versions", "Current", "Documents", "Photos", "Projects", "node_modules", "src", "build",
                     "IMG", "Screenshot", "Invoice", "Report", "lib", "index", "main", "Localizable", "Assets", "data",
                     "Café", "Résumé", "Übersicht", "写真", "notes", "backup", "cache", "Info", "icon", "thumbnail"]
        let exts = ["txt", "jpg", "png", "plist", "dylib", "js", "json", "md", "swift", "strings", "nib", "car", "pdf", "mov", "h"]
        func name(file: Bool) -> String {
            var s = words[rng.next(words.count)]
            switch rng.next(4) {
            case 0: s += " \(rng.next(3000))"
            case 1: s += "_" + words[rng.next(words.count)].lowercased()
            case 2: s += "-\(rng.next(100))-" + words[rng.next(words.count)]
            default: break
            }
            return file ? s + "." + exts[rng.next(exts.count)] : s
        }
        let idx = FileIndex()
        idx.write {
            let root = idx.addRoot(path: "/", kind: .volume)
            var stack: [(UInt32, Int)] = [(root, 0)]
            var made = 1
            while made < items {
                if stack.isEmpty { stack.append((root, 0)) }
                let (f, depth) = stack.removeLast()
                for _ in 0..<(3 + rng.next(12)) where made < items {
                    idx.add(.init(name: name(file: true), isFolder: false, size: Int64(rng.next(1 << 20)),
                                  modified: Int32(rng.next(800_000_000)), created: Int32(rng.next(800_000_000))), to: f, sizes: false)
                    made += 1
                }
                let subs = depth < 12 ? rng.next(depth < 2 ? 8 : 4) : 0
                for _ in 0..<subs where made < items {
                    let c = idx.add(.init(name: name(file: false), isFolder: true, modified: Int32(rng.next(800_000_000))), to: f, sizes: false)
                    made += 1
                    stack.append((c, depth + 1))
                }
            }
            idx.recomputeFolderSizes()
        }
        return idx
    }

    struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next(_ n: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(max(1, n)))
        }
    }

    func testFootprintOfAnEmptySearchAndSort() throws {
        guard let raw = ProcessInfo.processInfo.environment["TOOLBOX_MEMORY_BENCH"], let items = Int(raw), items > 0 else {
            throw XCTSkip("set TOOLBOX_MEMORY_BENCH=<items> to run (through scripts/gated.sh)")
        }
        // Two runs: the first builds the index file (building it leaves the allocator holding pages, which would
        // hide what the search costs), the second measures in a fresh process and deletes the file.
        let dir = URL(fileURLWithPath: "/tmp/toolbox-membench")
        let file = dir.appendingPathComponent("index-\(items).gwidx")
        func line(_ step: String, _ t0: Date? = nil) {
            let f = Self.footprint()
            let time = t0.map { String(format: " (%.1f s)", Date().timeIntervalSince($0)) } ?? ""
            print(String(format: "membench %-34@ footprint %7.1f MB  peak %7.1f MB%@", step as NSString, f.now, f.peak, time as NSString))
        }
        line("start")
        let t = Date()
        if !FileManager.default.fileExists(atPath: file.path) {
            let built = Self.makeIndex(items: items)
            try built.save(to: file, keepBackup: false)
            line("built \(built.count) items and saved: run again to measure", t)
            return
        }
        defer { if ProcessInfo.processInfo.environment["TOOLBOX_MEMORY_BENCH_KEEP"] == nil { try? FileManager.default.removeItem(at: dir) } }
        weak var held: FileIndex?
        try autoreleasepool { try measure(file: file, line: line) { held = $0 } }
        // Fix round 7: what stays once the index is let go (the app releases it after the last window closes).
        line("index released (freed: \(held == nil))")
        if let hold = Double(ProcessInfo.processInfo.environment["TOOLBOX_MEMORY_BENCH_HOLD"] ?? "") {
            print("membench holding \(Int(hold)) s: pid \(getpid())"); fflush(stdout)
            for k in 1...max(1, Int(hold / 10)) { Thread.sleep(forTimeInterval: 10); line("index released, \(k * 10) s later") }
            let given = malloc_zone_pressure_relief(nil, 0)
            line("pressure relief gave back \(given / 1_048_576) MB")
        }
    }

    func measure(file: URL, line log: (String, Date?) -> Void, loaded: (FileIndex) -> Void) throws {
        func line(_ step: String, _ t0: Date? = nil) { log(step, t0) }
        var t = Date()
        let (index, _) = try FileIndex.load(from: file)
        loaded(index)
        let names = index.read { index.withNames { n, _ in n.count } }
        line("loaded (\(names / 1_048_576) MB of names)", t)
        let parsed = QueryParser.parse("", options: MatchOptions(), syntax: SyntaxOptions())
        var results: [UInt32] = []
        // TOOLBOX_MEMORY_BENCH_QUICK=1: one search and sort only (to measure the release quickly).
        let quick = ProcessInfo.processInfo.environment["TOOLBOX_MEMORY_BENCH_QUICK"] != nil
        for pass in 0..<(quick ? 1 : 3) {
            t = Date()
            guard var r = QueryRun(parsed, index: index, env: SearchEnvironment()).run() else { return XCTFail("cancelled") }
            line(pass == 0 ? "empty search (\(r.count) results)" : "refresh \(pass): search", t)
            t = Date()
            XCTAssertTrue(ResultSorter.sort(&r, index: index, spec: SortSpec(column: "name"), foldersFirst: true))
            results = r
            line(pass == 0 ? "sorted by name" : "refresh \(pass): sorted", t)
        }
        // The order is right: folders first, then names in natural order.
        index.read {
            let firstFile = results.firstIndex { !index.isFolder($0) } ?? results.count
            XCTAssertTrue(results[firstFile...].allSatisfy { !index.isFolder($0) })
        }
        if quick { results = []; return line("results dropped, index kept") }
        t = Date()
        var bySize = results
        XCTAssertTrue(ResultSorter.sort(&bySize, index: index, spec: SortSpec(column: "size", ascending: false), foldersFirst: true))
        line("sorted by size", t)
        t = Date()
        var byPath = results
        XCTAssertTrue(ResultSorter.sort(&byPath, index: index, spec: SortSpec(column: "path"), foldersFirst: true))
        line("sorted by path", t)
        t = Date()
        var byFullPath = results
        XCTAssertTrue(ResultSorter.sort(&byFullPath, index: index, spec: SortSpec(column: "fullpath"), foldersFirst: false))
        line("sorted by full path", t)
        index.read {
            let sample = stride(from: 0, to: byFullPath.count - 1, by: max(1, byFullPath.count / 2000)).map { k in (index.path(byFullPath[k]), index.path(byFullPath[k + 1])) }
            for (a, b) in sample { XCTAssertFalse(ResultSorter.TextKey(b) < ResultSorter.TextKey(a), "\(a) before \(b)") }
        }
        bySize = []; byPath = []; byFullPath = []
        results = []
        line("results dropped, index kept")
    }
}
