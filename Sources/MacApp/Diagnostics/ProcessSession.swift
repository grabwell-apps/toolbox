import AppKit
import SwiftUI
import ToolboxCore

/// The process window's state: readings every few seconds while the window is open (never while closed), the rows as
/// shown, the lower pane, and every action on a process (each asks first, and ending tries a normal quit first).
final class ProcSession: ObservableObject {
    unowned let tool: DiagTool
    let table = ProcessTable()
    @Published private(set) var rows: [ProcRow] = []
    @Published var selection: Set<String> = [] { didSet { if selection != oldValue { loadLower() } } }
    @Published var text = "" { didSet { rebuild() } }
    @Published var collapsed: Set<Int32> = [] { didSet { rebuild() } }
    @Published var paused = false { didSet { restartTimer() } }
    @Published var message = ""
    @Published private(set) var lower: LowerData = .none
    @Published private(set) var lowerNew: Set<String> = []
    @Published private(set) var lowerRemoved: [String] = []
    @Published private(set) var version = 0
    @Published var showColumns = false
    @Published var showColours = false
    @Published var showSignal = false
    @Published var showWindowPicker = false
    @Published var showHistory = false
    @Published var showSearch = false
    @Published var inspected: Int32?
    private(set) var running = false
    private var timer: Timer?
    private var busy = false
    private let queue = DispatchQueue(label: "diag.processes", qos: .utility)
    private var lowerPrevious: Set<String> = []
    private var lowerPID: Int32?
    private(set) var maxima: [ProcColumn: Double] = [:]
    /// CPU and memory history of the process open in the inspector (kept only for that one).
    private(set) var inspectedCPU = History(), inspectedMemory = History(), inspectedRead = History(), inspectedWrite = History()
    private var adminFigures: [Int32: (resident: Int64, cpuSeconds: Double)] = [:]
    var labels: [String: String] = [:]

    enum LowerData: Equatable {
        case none, loading
        case files([OpenFD]), libraries([MappedFile]), threads([ThreadRow])
        case refused(String)
    }

    init(tool: DiagTool) { self.tool = tool }

    var settings: ProcessSettings { tool.settings.processes }
    func update(_ f: (inout ProcessSettings) -> Void) { tool.update { f(&$0.processes) } }

    var tab: ProcTab { settings.tab }
    var columns: [ProcColumn] { settings.columns(for: tab) }
    var query: ProcQuery {
        let sortKey = settings.sort[tab.rawValue] ?? tab.defaultSort
        let asc = settings.ascending[tab.rawValue] ?? !sortKey.isNumeric
        var q = ProcQuery(filter: settings.filter, text: text, sort: sortKey, ascending: asc, tree: settings.tree)
        q.collapsed = collapsed
        return q
    }

    // MARK: Running

    func start() {
        guard !running else { rebuild(); return }
        running = true
        table.highlightSeconds = settings.highlightNew ? settings.highlightSeconds : 0
        tool.readings.setWanted("processes", true)
        if labels.isEmpty { labels = tool.launch.programLabels() }
        refresh()
        restartTimer()
    }

    func stop() {
        running = false
        timer?.invalidate(); timer = nil
        tool.readings.setWanted("processes", false)
        inspected = nil
        lower = .none
    }

    func restartTimer() {
        timer?.invalidate(); timer = nil
        guard running, !paused, !System.selfTest else { return }
        let t = Timer(timeInterval: settings.interval, repeats: true) { [weak self] _ in self?.refresh() }
        t.tolerance = settings.interval * 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// One reading of every process (off the main thread in the app, at once in the self-test).
    /// The note about other users' and system processes (nil when there is nothing hidden).
    var accessNote: String? {
        ProcessAccess.note(filter: settings.filter, restricted: ProcessAccess.restrictedCount(Array(table.entries.values), myUID: getuid()),
                           runningAsAdmin: getuid() == 0, haveSnapshot: !adminFigures.isEmpty)
    }

    func refresh() {
        guard !busy else { return }
        busy = true
        let apps = System.runningApps()
        let wantNet = tab == .network
        let verify = settings.verifySignatures
        let admin = adminFigures
        let labels = self.labels
        let work = { [weak self] in
            guard let self else { return }
            var list = System.processList(apps: apps)
            if wantNet {
                let net = System.networkPerProcess()
                for i in list.indices { if let n = net[list[i].pid] { list[i].netIn = n.bytesIn; list[i].netOut = n.bytesOut } }
            }
            for i in list.indices {
                if let a = admin[list[i].pid] { if list[i].resident == nil { list[i].resident = a.resident }; if list[i].cpuSeconds == nil { list[i].cpuSeconds = a.cpuSeconds } }
                if let l = labels[list[i].path] { list[i].launchdLabel = l }
                if verify, !list[i].path.isEmpty { list[i].signer = System.signature(list[i].path).info.summary }
            }
            let done: () -> Void = { self.busy = false; self.table.update(list, at: Date()); self.rebuild(); self.recordInspected(); self.reloadLowerIfShown() }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { queue.async(execute: work) }
    }

    func rebuild() {
        var r = table.rows(query, myUID: getuid())
        if settings.groupHelpers && !settings.tree {
            let groups = ProcessTable.groupedByApp(r)
            let keep = Set(groups.map(\.pid))
            r = r.filter { keep.contains($0.id) }
        }
        rows = r
        var m: [ProcColumn: Double] = [:]
        for c in columns where c.isShaded { m[c] = ProcHeat.maximum(r, c) }
        maxima = m
        version += 1
        if settings.scrollToNew, let n = r.first(where: { $0.mark == .new }) { selection = [String(n.id)] }
    }

    func select(_ pid: Int32) {
        if !rows.contains(where: { $0.id == pid }) { text = ""; update { $0.filter = .all } }
        selection = [String(pid)]
    }

    var selectedPIDs: [Int32] { selection.compactMap { Int32($0) } }
    var selectedRows: [ProcRow] { rows.filter { selection.contains(String($0.id)) } }
    func entry(_ pid: Int32) -> ProcEntry? { table.entries[pid] ?? table.exited[pid] }

    func sort(by key: String) {
        guard let c = ProcColumn(rawValue: key) else { return }
        let q = query
        let asc = q.sort == c ? !q.ascending : !c.isNumeric
        update {
            $0.sort[tab.rawValue] = c
            $0.ascending[tab.rawValue] = asc
        }
        rebuild()
    }

    func setTab(_ t: ProcTab) {
        update { $0.tab = t }
        rebuild()
        if t == .network { refresh() }
    }

    func columnsChanged(_ ids: [String], _ widths: [String: Double]) {
        let cols = ids.compactMap(ProcColumn.init(rawValue:))
        update {
            if cols != $0.columns(for: tab) { $0.columns[tab.rawValue] = cols }
            for (k, w) in widths { $0.widths[k] = w }
        }
    }

    func toggle(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        let pid = rows[row].id
        if collapsed.contains(pid) { collapsed.remove(pid) } else { collapsed.insert(pid) }
    }

    private func recordInspected() {
        guard let pid = inspected, let e = table.entries[pid] else { return }
        let r = table.rates[pid] ?? ProcRates()
        inspectedCPU.add(r.cpu ?? 0)
        inspectedMemory.add(Double(e.footprint ?? 0))
        inspectedRead.add(r.readRate ?? 0); inspectedWrite.add(r.writeRate ?? 0)
    }

    func inspect(_ pid: Int32) {
        if inspected != pid { inspectedCPU = History(); inspectedMemory = History(); inspectedRead = History(); inspectedWrite = History() }
        inspected = pid
        tool.openInspector(pid)
    }

    // MARK: Lower pane (libraries, open files, threads); new rows green, removed rows listed in red

    func setLower(_ p: ProcessSettings.LowerPane) {
        update { $0.lowerPane = p }
        lowerPrevious = []; lowerPID = nil
        loadLower()
    }

    private func reloadLowerIfShown() { if settings.lowerPane != .none { loadLower(keepMarks: true) } }

    func loadLower(keepMarks: Bool = false) {
        guard settings.lowerPane != .none, let pid = selectedPIDs.first, selectedPIDs.count == 1 else { lower = .none; return }
        if pid != lowerPID { lowerPrevious = []; lowerNew = []; lowerRemoved = []; lowerPID = pid; if !keepMarks { lower = .loading } }
        let mode = settings.lowerPane
        let work = { [weak self] in
            let data: LowerData
            switch mode {
            case .none: data = .none
            case .files: switch System.openFiles(pid) { case .success(let l): data = .files(l); case .failure(let r): data = .refused(r.reason) }
            case .libraries: switch System.libraries(pid) { case .success(let l): data = .libraries(l); case .failure(let r): data = .refused(r.reason) }
            case .threads: switch System.threads(pid) { case .success(let l): data = .threads(l); case .failure(let r): data = .refused(r.reason) }
            }
            let done: () -> Void = { self?.setLowerData(data, pid: pid) }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { queue.async(execute: work) }
    }

    private func setLowerData(_ d: LowerData, pid: Int32) {
        guard pid == lowerPID else { return }
        let ids: Set<String>
        switch d {
        case .files(let l): ids = Set(l.map { "\($0.fd)|\($0.name)" })
        case .libraries(let l): ids = Set(l.map(\.path))
        case .threads(let l): ids = Set(l.map { String($0.id) })
        default: ids = []
        }
        if !lowerPrevious.isEmpty {
            lowerNew = ids.subtracting(lowerPrevious)
            lowerRemoved = lowerPrevious.subtracting(ids).sorted()
        }
        lowerPrevious = ids
        lower = d
    }

    // MARK: Ending, suspending, priority, signals

    /// Why macOS refused, in words.
    static func reason(_ err: Int32) -> String {
        switch err {
        case EPERM: return L("macOS doesn't let your account do this: the process belongs to another user or to the system.")
        case ESRCH: return L("The process had already ended.")
        case EINVAL: return L("macOS didn't accept that value.")
        default: return String(cString: strerror(err))
        }
    }

    /// Ends processes: asks first (when set), asks apps to quit the normal way, and only then offers Force Quit.
    func end(_ pids: [Int32], force: Bool = false, ask: Bool = true) {
        let list = pids.compactMap(entry)
        guard !list.isEmpty else { return }
        if list.contains(where: { $0.pid == getpid() }) { message = L("This is Grabwell Toolbox itself; quit it from its menu."); return }
        if list.contains(where: { $0.pid <= 1 }) { message = L("The kernel and launchd can't be ended."); return }
        if ask && (settings.confirmQuit || force) {
            let names = list.prefix(3).map(\.name).joined(separator: ", ") + (list.count > 3 ? " +\(list.count - 3)" : "")
            let system = list.contains { DiagAccounts.isSystem(uid: $0.uid, user: $0.user) }
            let text = (force ? L("Force quitting loses unsaved changes.") : L("Apps are asked to quit; they may ask to save first.")) + (system ? "\n\n" + FileLocks.systemTooltip : "")
            let a = System.ask("diag.end", title: String(format: force ? L("Force quit %@?") : L("Quit %@?"), names), text: text, buttons: [force ? L("Force Quit") : L("Quit"), L("Cancel")])
            if a != 0 { return }
        }
        var failures: [String] = []
        for e in list {
            if force { let r = System.sendSignal(e.pid, SIGKILL); if r != 0 { failures.append("\(e.name): \(ProcSession.reason(r))") }; continue }
            if e.isApp && System.quitApp(pid: e.pid) { continue }
            let r = System.sendSignal(e.pid, SIGTERM)
            if r != 0 { failures.append("\(e.name): \(ProcSession.reason(r))") }
        }
        message = failures.isEmpty ? "" : failures.joined(separator: "\n")
        if force || !failures.isEmpty { refresh(); return }
        // Still running a moment later: offer Force Quit (never on its own).
        let check = { [weak self] in
            guard let self else { return }
            let left = list.filter { System.isAlive($0.pid) }
            guard !left.isEmpty else { self.refresh(); return }
            let a = System.ask("diag.force", title: Lf(L("%@ didn't quit"), left.map(\.name).joined(separator: ", ")),
                               text: L("It may be busy or waiting for you. Force quit it? Unsaved changes are lost."), buttons: [L("Force Quit"), L("Wait")])
            if a == 0 { self.end(left.map(\.pid), force: true, ask: false) } else { self.refresh() }
        }
        if System.selfTest { check() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: check) }
    }

    /// The process and every process below it, deepest first.
    func endTree(_ pid: Int32) {
        guard let e = entry(pid) else { return }
        let all = ProcessTable.tree(of: pid, in: table.entries)
        let a = System.ask("diag.endtree", title: Lf(L("End %@ and its %d child processes?"), e.name, all.count - 1),
                           text: L("Unsaved changes in them may be lost."), buttons: [L("End All"), L("Cancel")])
        guard a == 0 else { return }
        end(all, force: false, ask: false)
    }

    func suspend(_ pids: [Int32], _ on: Bool) {
        if on {
            let names = pids.compactMap(entry).map(\.name).joined(separator: ", ")
            let a = System.ask("diag.suspend", title: Lf(L("Suspend %@?"), names), text: L("It stops until you resume it. Apps look frozen meanwhile."), buttons: [L("Suspend"), L("Cancel")])
            if a != 0 { return }
        }
        let errs = pids.map { System.sendSignal($0, on ? SIGSTOP : SIGCONT) }.filter { $0 != 0 }
        message = errs.first.map(ProcSession.reason) ?? ""
        refresh()
    }

    /// Ends the process and starts it again with the same program and arguments.
    func restart(_ pid: Int32) {
        guard let e = entry(pid), !e.path.isEmpty else { message = L("The program of this process can't be read."); return }
        let args = System.arguments(pid)?.args.dropFirst().map { $0 } ?? []
        let a = System.ask("diag.restart", title: Lf(L("Restart %@?"), e.name), text: L("It's ended and started again with the same command line. Unsaved changes are lost."), buttons: [L("Restart"), L("Cancel")])
        guard a == 0 else { return }
        let r = System.sendSignal(pid, SIGTERM)
        if r != 0 { message = ProcSession.reason(r); return }
        let startIt = { [weak self] in
            do { try System.startProgram(e.path, args) } catch { self?.message = error.localizedDescription }
            self?.refresh()
        }
        if System.selfTest { startIt() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: startIt) }
    }

    /// Priority: lowering is allowed; raising asks for the administrator password.
    func setPriority(_ pid: Int32, _ p: ProcPriority) {
        guard let e = entry(pid) else { return }
        if ProcPriority.needsAdmin(from: e.nice, to: p.nice) || e.uid != getuid() {
            let a = System.ask("diag.priority-admin", title: Lf(L("Set %@ to %@?"), e.name, p.title), text: L("Raising a priority needs your administrator password."), buttons: [L("Continue"), L("Cancel")], style: .informational)
            guard a == 0 else { return }
            if case .failure(let err) = System.runAsAdmin("/usr/bin/renice \(p.nice) -p \(pid)", reason: L("Grabwell Toolbox wants to change a process's priority.")) { message = err.cancelled ? "" : err.message }
        } else {
            let r = System.setNice(pid, p.nice)
            message = r == 0 ? "" : ProcSession.reason(r)
        }
        refresh()
    }

    func setBackground(_ pid: Int32, _ on: Bool) {
        let r = System.setBackground(pid, on)
        message = r == 0 ? "" : ProcSession.reason(r)
        refresh()
    }

    func send(_ sig: ProcSignal, to pids: [Int32]) {
        if sig.isDisruptive {
            let a = System.ask("diag.signal", title: Lf(L("Send %@ to %@?"), sig.name, pids.compactMap(entry).map(\.name).joined(separator: ", ")), text: sig.meaning, buttons: [L("Send"), L("Cancel")])
            if a != 0 { return }
        }
        let errs = pids.map { System.sendSignal($0, sig.number) }.filter { $0 != 0 }
        message = errs.first.map(ProcSession.reason) ?? Lf(L("Sent %@."), sig.name)
        refresh()
    }

    func sample(_ pid: Int32) {
        guard let e = entry(pid), let url = System.chooseSaveURL(name: "\(e.name) sample.txt", type: .plainText) else { return }
        message = Lf(L("Sampling %@ for 5 seconds…"), e.name)
        let work = { [weak self] in
            let ok = System.sampleProcess(pid, seconds: 5, to: url)
            let done: () -> Void = {
                self?.message = ok ? Lf(L("Sample saved: %@"), url.lastPathComponent) : L("The sample couldn't be made (macOS refused or the process ended).")
                if ok { System.reveal(url) }
            }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { queue.async(execute: work) }
    }

    func session(_ e: System.SessionEvent) {
        if e != .lock {
            let titles: [System.SessionEvent: String] = [.logOut: L("Log out now?"), .restart: L("Restart now?"), .sleep: L("Sleep now?"), .shutDown: L("Shut down now?")]
            let a = System.ask("diag.session", title: titles[e] ?? "", text: L("Apps are asked to quit first and may ask to save."), buttons: [L("Continue"), L("Cancel")])
            if a != 0 { return }
        }
        System.sessionEvent(e)
    }

    /// One snapshot of other users' figures, read with the administrator password (asked only on request).
    func adminSnapshot() {
        let a = System.ask("diag.admin-snapshot", title: L("Read every process's figures?"), text: L("macOS asks for your password once. Memory and CPU time of other users' and system processes are filled in from that one reading."), buttons: [L("Continue"), L("Cancel")], style: .informational)
        guard a == 0 else { return }
        switch System.runAsAdmin("/bin/ps -axo pid=,rss=,time=", reason: L("Grabwell Toolbox wants to read every process's figures.")) {
        case .success(let out):
            adminFigures = PsParse.snapshot(out)
            message = Lf(L("Figures of %d processes read as administrator (one snapshot)."), adminFigures.count)
            refresh()
        case .failure(let e): message = e.cancelled ? "" : e.message
        }
    }

    // MARK: Saving

    func save(selectedOnly: Bool = false) {
        let list = selectedOnly ? selectedRows : rows
        guard let url = System.chooseSaveURL(name: L("Processes") + ".csv", type: .commaSeparatedText) else { return }
        var text = url.pathExtension.lowercased() == "txt" ? ProcExport.text(list, columns: columns) : ProcExport.csv(list, columns: columns)
        if case .files(let l) = lower, let pid = selectedPIDs.first { text += "\n\n" + Lf(L("Open files of %d"), pid) + "\n" + l.map { "\($0.fd)\t\($0.type)\t\($0.name)" }.joined(separator: "\n") }
        if case .libraries(let l) = lower, let pid = selectedPIDs.first { text += "\n\n" + Lf(L("Libraries of %d"), pid) + "\n" + l.map(\.path).joined(separator: "\n") }
        do { try System.write(Data(text.utf8), to: url); message = Lf(L("Saved %@"), url.lastPathComponent) } catch { message = error.localizedDescription }
    }

    func copySelected() { System.copy(ProcExport.text(selectedRows, columns: columns)) }

    // MARK: Summary figures

    var totalThreads: Int { table.entries.values.compactMap(\.threads).reduce(0) { $0 + Int($1) } }
    var totalRead: Int64 { table.entries.values.compactMap(\.diskRead).reduce(0, +) }
    var totalWritten: Int64 { table.entries.values.compactMap(\.diskWrite).reduce(0, +) }
    var totalPower: Double { table.rates.values.compactMap(\.power).reduce(0, +) }
}

extension DiagTool {
    func openInspector(_ pid: Int32) {
        guard let c = controller else { return }
        c.windows.forget("diag-inspector")
        let name = processes.entry(pid)?.name ?? String(pid)
        _ = c.windows.show("diag-inspector", title: Lf(L("%@ (PID %d)"), name, pid), size: CGSize(width: 760, height: 560), min: CGSize(width: 520, height: 380)) {
            InspectorView(session: self.processes, pid: pid)
        }
        c.windows.shouldClose["diag-inspector"] = { [weak self] in self?.processes.inspected = nil; return true }
    }
}
