import AppKit
import SwiftUI
import ToolboxCore

/// Memory after every window has closed (fix round 7: run 5 ended at 164 MB, run 4 at 59 MB). Off screen, in the
/// self-test's scratch setup (nothing shown, prompted, registered or saved outside the scratch folder): opens the
/// windows run 5 used (Settings on several pages, Disk Space, the Network Scanner, System Information, a File Search
/// window), draws each once into a bitmap, closes them the way the close button does, and prints the physical
/// footprint (what `top`'s MEM shows) after each step. Run it through the load gate:
///
///     scripts/gated.sh .build/debug/MacApp --memory-bench
///
/// Off screen there are no window-server surfaces, so the figures are the app's own part (views, models, caches);
/// a window kept after closing also keeps its layers' surfaces on a real screen.
enum MemoryBench {
    final class Weak { weak var value: AnyObject?; let name: String; init(_ v: AnyObject, _ n: String) { value = v; name = n } }

    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    static func line(_ step: String) {
        print(String(format: "windowbench %-44@ footprint %7.1f MB", step as NSString, footprint()))
    }

    static func pump(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// Lays a window's content out at its size and draws it once, as showing it would.
    static func draw(_ w: NSWindow?) { autoreleasepool { drawOnce(w) } }
    static func drawOnce(_ w: NSWindow?) {
        guard let v = w?.contentView else { return }
        if v.frame.size.width < 10 { v.frame.size = w?.contentRect(forFrameRect: w!.frame).size ?? CGSize(width: 1000, height: 700) }
        v.layoutSubtreeIfNeeded()
        pump(0.05)
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
    }

    static func run() {
        SelfTest.sweepOldScratchFiles()
        let sc = SelfTest.scratch("membench")
        defer { sc.cleanUp() }
        System.scratchRoot = sc.root
        let pb = NSPasteboard(name: NSPasteboard.Name("\(AppInfo.bundleID).membench.\(getpid())"))
        System.pasteboard = pb
        defer { pb.releaseGlobally() }
        System.stubPermissions = [.accessibility: .notGranted, .inputMonitoring: .notGranted, .screenRecording: .notGranted,
                                  .fullDiskAccess: .notGranted, .notifications: .granted]
        let model = AppModel(defaults: sc.defaults, dataFolder: sc.data, logFolder: sc.logs)
        let c = AppController(model: model)
        let tools = Tools.registerAll(model, c)
        c.cliFolder = sc.root.appendingPathComponent("bin")
        c.updater.feedURL = nil
        c.start(launchedAtLogin: true)
        for id in ["search", "disk", "system", "network", "presenter", "previews", "filetools"] { _ = model.setEnabled(id, true) }
        pump(0.5)
        line("started, tools on, no window")
        if let hold = Double(ProcessInfo.processInfo.environment["TOOLBOX_WINDOW_BENCH_HOLD_START"] ?? "") {
            print("windowbench holding \(Int(hold)) s before any window: pid \(getpid())"); fflush(stdout)
            pump(hold)
        }

        weak var weakSearch: SearchWindowController?
        var weakHosts: [Weak] = []
        let cycles = Int(ProcessInfo.processInfo.environment["TOOLBOX_WINDOW_BENCH_CYCLES"] ?? "") ?? 3
        for cycle in 1...max(1, cycles) {
            autoreleasepool {
            for page in ["home", "general", "previews", "presenter", "network", "search", "disk", "system"] {
                c.openSettings(page)
                draw(c.windows.windows["settings"])
                if cycle == 1 { line("cycle 1: Settings › \(page)") }
            }
            if cycle == 1 { line("cycle 1: Settings drawn on 8 pages") }
            _ = tools.disk.openSpace()
            for w in c.windows.windows.values { draw(w) }
            if cycle == 1 { line("cycle 1: + Disk Space") }
            _ = tools.network.openScanner()
            for w in c.windows.windows.values { draw(w) }
            if cycle == 1 { line("cycle 1: + Network Scanner") }
            tools.system.openInfo()
            for w in c.windows.windows.values { draw(w) }
            if cycle == 1 { line("cycle 1: + System Information") }
            let search = tools.search.newWindow()
            draw(search.window)
            weakSearch = search
            weakHosts = c.windows.windows.sorted { $0.key < $1.key }.compactMap { e in e.value.contentView.map { Weak($0, e.key) } }
            pump(0.5)
            line("cycle \(cycle): windows open (\(c.windows.windows.count) kept + \(tools.search.windows.count) search)")

            if cycle == 1, let hold = Double(ProcessInfo.processInfo.environment["TOOLBOX_WINDOW_BENCH_HOLD_OPEN"] ?? "") {
                print("windowbench holding \(Int(hold)) s with the windows open: pid \(getpid())"); fflush(stdout)
                pump(hold)
            }
            // Closed the way the close button does (windowWillClose runs).
            for w in c.windows.windows.values { w.close() }
            for s in tools.search.windows { s.window?.close() }
            pump(2)
            line("cycle \(cycle): all closed, 2 s later (\(c.windows.windows.count) kept)")
            }
            pump(0.5)
            line("cycle \(cycle): search window freed \(weakSearch == nil), window views freed \(weakHosts.filter { $0.value == nil }.count) of \(weakHosts.count) \(weakHosts.map { $0.name + ($0.value == nil ? "" : " (kept)") })")
        }
        pump(1)
        line("after the last cycle's pool")
        let given = malloc_zone_pressure_relief(nil, 0)
        line("pressure relief gave back \(given / 1_048_576) MB")
        SearchTool.releaseDelayForTest = 0
        tools.search.scheduleRelease()
        pump(1)
        line("index released (\(tools.search.status.phase))")
        if let hold = Double(ProcessInfo.processInfo.environment["TOOLBOX_WINDOW_BENCH_HOLD"] ?? "") {
            print("windowbench holding \(Int(hold)) s for vmmap: pid \(getpid())"); fflush(stdout)
            pump(hold)
        }
        for id in ["search", "disk", "system", "network", "presenter", "previews", "filetools"] { _ = model.setEnabled(id, false) }
        pump(1)
    }
}
