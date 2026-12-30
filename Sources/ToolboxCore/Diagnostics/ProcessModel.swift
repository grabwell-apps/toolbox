import Foundation

// System Diagnostics: the process list. Everything here works on plain values read by the app (or made up by tests),
// so the rules (rates, tree, filters, sorting, highlights, history, export) are tested without touching a process.

/// What macOS said about a process at one moment. Optional values are nil when macOS refused to tell (another
/// user's process without administrator rights): shown blank, never guessed.
public struct ProcEntry: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case running, sleeping, stopped, zombie, unknown
        public var title: String {
            switch self {
            case .running: return L("Running"); case .sleeping: return L("Sleeping"); case .stopped: return L("Suspended")
            case .zombie: return L("Exited (zombie)"); case .unknown: return ""
            }
        }
    }
    public var pid: Int32
    public var ppid: Int32
    public var name: String
    public var path: String = ""
    public var uid: UInt32 = 0
    public var user: String = ""
    public var start: Date?
    /// User plus system CPU time in seconds.
    public var cpuSeconds: Double?
    public var resident: Int64?
    /// Memory as Activity Monitor counts it (physical footprint).
    public var footprint: Int64?
    public var threads: Int32?
    public var diskRead: Int64?
    public var diskWrite: Int64?
    /// Energy macOS billed to the process, in nanojoules.
    public var energyNJ: Double?
    public var wakeups: Int64?
    public var nice: Int32 = 0
    public var state: State = .unknown
    public var bundleID: String = ""
    public var isApp = false
    public var preventingSleep = false
    public var netIn: Int64?
    public var netOut: Int64?
    /// "Apple", "Intel" or "".
    public var arch: String = ""
    /// For daemons and agents: the launchd label that started it.
    public var launchdLabel: String = ""
    /// Verified signer (filled when "Verify signatures" is on).
    public var signer: String = ""
    public var background = false

    public init(pid: Int32, ppid: Int32, name: String, path: String = "", uid: UInt32 = 0, user: String = "") {
        self.pid = pid; self.ppid = ppid; self.name = name; self.path = path; self.uid = uid; self.user = user
    }
}

/// Per-second figures worked out between two readings.
public struct ProcRates: Hashable, Sendable {
    public var cpu: Double?
    public var readRate: Double?
    public var writeRate: Double?
    public var netInRate: Double?
    public var netOutRate: Double?
    /// Watts from billed energy.
    public var power: Double?
    public var wakeupsPerSecond: Double?
    public init() {}
}

public enum ProcMark: String, Sendable { case none, new, exited }

/// Which kind a row is, for its colour (first match wins, in this order).
public enum ProcKind: String, Codable, CaseIterable, Sendable {
    case new, exited, suspended, app, own, daemon, system, otherUser
    public var title: String {
        switch self {
        case .new: return L("New processes"); case .exited: return L("Exited processes"); case .suspended: return L("Suspended")
        case .app: return L("Apps"); case .own: return L("Your processes"); case .daemon: return L("Daemons and agents")
        case .system: return L("System processes"); case .otherUser: return L("Other users' processes")
        }
    }
    /// Light and dark default colours (hex).
    public var defaults: (light: String, dark: String) {
        switch self {
        case .new: return ("#C8F7C5", "#1E5C2B"); case .exited: return ("#F8C6C6", "#6B2222"); case .suspended: return ("#D9D9D9", "#4A4A4A")
        case .app: return ("#DCEBFF", "#1F3A5F"); case .own: return ("#FFFFFF", "#202020"); case .daemon: return ("#FFF1D6", "#5A4520")
        case .system: return ("#F0E6FF", "#3D2D5C"); case .otherUser: return ("#E8F6F3", "#21443D")
        }
    }
}

public struct ProcRow: Identifiable, Hashable, Sendable {
    public var id: Int32 { entry.pid }
    public var entry: ProcEntry
    public var rates: ProcRates
    public var depth = 0
    public var hasChildren = false
    public var mark: ProcMark = .none
    public var kind: ProcKind = .own
}

/// One line of the activity history kept across refreshes.
public struct ProcEvent: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case started, exited, cpuPeak, memoryPeak
        public var title: String {
            switch self { case .started: return L("Started"); case .exited: return L("Exited"); case .cpuPeak: return L("CPU peak"); case .memoryPeak: return L("Memory peak") }
        }
    }
    public var date: Date
    public var pid: Int32
    public var name: String
    public var kind: Kind
    public var value: Double?
    public init(date: Date, pid: Int32, name: String, kind: Kind, value: Double? = nil) { self.date = date; self.pid = pid; self.name = name; self.kind = kind; self.value = value }
}

public enum ProcFilter: String, Codable, CaseIterable, Sendable {
    case all, mine, system, otherUsers, apps, active, inactive, suspended, preventingSleep
    public var title: String {
        switch self {
        case .all: return L("All processes"); case .mine: return L("My processes"); case .system: return L("System processes")
        case .otherUsers: return L("Other users' processes"); case .apps: return L("Apps"); case .active: return L("Active processes")
        case .inactive: return L("Inactive processes"); case .suspended: return L("Suspended processes"); case .preventingSleep: return L("Preventing sleep")
        }
    }
}

/// What a standard user can read of other accounts' processes: macOS lists them (name, owner, parent, start) but keeps
/// their CPU time and memory for administrators. The process window says so and offers the administrator snapshot.
public enum ProcessAccess {
    /// Processes of other accounts (system ones included) whose figures macOS didn't give.
    public static func restrictedCount(_ entries: [ProcEntry], myUID: UInt32) -> Int {
        entries.filter { $0.uid != myUID && $0.cpuSeconds == nil && $0.resident == nil }.count
    }

    /// The note for the window, nil when nothing is hidden (running as administrator, after the snapshot, or a filter
    /// that shows only this account's processes).
    public static func note(filter: ProcFilter, restricted: Int, runningAsAdmin: Bool, haveSnapshot: Bool) -> String? {
        guard !runningAsAdmin, !haveSnapshot, restricted > 0, filter != .mine, filter != .apps else { return nil }
        return Lf(L("%d processes of other users and the system show names only: macOS gives their CPU time and memory only to an administrator. Read them once with your administrator password to fill them in."), restricted)
    }
}

public enum ProcTab: String, Codable, CaseIterable, Sendable {
    case cpu, memory, energy, disk, network
    public var title: String {
        switch self { case .cpu: return L("CPU"); case .memory: return L("Memory"); case .energy: return L("Energy"); case .disk: return L("Disk"); case .network: return L("Network") }
    }
    public var defaultColumns: [ProcColumn] {
        switch self {
        case .cpu: return [.name, .cpu, .cpuTime, .threads, .wakeups, .pid, .user]
        case .memory: return [.name, .memory, .resident, .threads, .pid, .user]
        case .energy: return [.name, .power, .wakeups, .preventingSleep, .arch, .user]
        case .disk: return [.name, .writeBytes, .readBytes, .writeRate, .readRate, .pid, .user]
        case .network: return [.name, .netOut, .netIn, .netOutRate, .netInRate, .pid, .user]
        }
    }
    /// The column a tab sorts by first.
    public var defaultSort: ProcColumn {
        switch self { case .cpu: return .cpu; case .memory: return .memory; case .energy: return .power; case .disk: return .writeBytes; case .network: return .netOut }
    }
}

/// Every column the process list can show, grouped as the Select Columns tabs.
public enum ProcColumn: String, Codable, CaseIterable, Sendable {
    case name, pid, ppid, user, path, bundleID, started, arch, state, launchdLabel, signer
    case cpu, cpuTime, threads, nice, wakeups
    case memory, resident
    case readBytes, writeBytes, readRate, writeRate
    case netIn, netOut, netInRate, netOutRate
    case power, preventingSleep

    public enum Group: String, CaseIterable, Sendable { case image, performance, memory, io, network, energy
        public var title: String {
            switch self { case .image: return L("Image"); case .performance: return L("Performance"); case .memory: return L("Memory"); case .io: return L("Disk"); case .network: return L("Network"); case .energy: return L("Energy") }
        }
    }
    public var group: Group {
        switch self {
        case .name, .pid, .ppid, .user, .path, .bundleID, .started, .arch, .state, .launchdLabel, .signer: return .image
        case .cpu, .cpuTime, .threads, .nice, .wakeups: return .performance
        case .memory, .resident: return .memory
        case .readBytes, .writeBytes, .readRate, .writeRate: return .io
        case .netIn, .netOut, .netInRate, .netOutRate: return .network
        case .power, .preventingSleep: return .energy
        }
    }
    public var title: String {
        switch self {
        case .name: return L("Process"); case .pid: return L("PID"); case .ppid: return L("Parent"); case .user: return L("User")
        case .path: return L("Path"); case .bundleID: return L("Bundle ID"); case .started: return L("Started"); case .arch: return L("Kind")
        case .state: return L("State"); case .launchdLabel: return L("Autostart location"); case .signer: return L("Verified Signer")
        case .cpu: return L("% CPU"); case .cpuTime: return L("CPU Time"); case .threads: return L("Threads"); case .nice: return L("Priority")
        case .wakeups: return L("Idle Wake Ups"); case .memory: return L("Memory"); case .resident: return L("Real Memory")
        case .readBytes: return L("Bytes Read"); case .writeBytes: return L("Bytes Written"); case .readRate: return L("Read/s"); case .writeRate: return L("Written/s")
        case .netIn: return L("Received"); case .netOut: return L("Sent"); case .netInRate: return L("Received/s"); case .netOutRate: return L("Sent/s")
        case .power: return L("Power"); case .preventingSleep: return L("Preventing Sleep")
        }
    }
    public var isNumeric: Bool { ![.name, .user, .path, .bundleID, .arch, .state, .launchdLabel, .signer, .preventingSleep].contains(self) }
    /// Measures shaded by the heatmap (not identifiers, dates or priorities).
    public var isShaded: Bool { isNumeric && ![.pid, .ppid, .started, .nice].contains(self) }
    public var defaultWidth: Double {
        switch self { case .name: return 220; case .path, .launchdLabel: return 260; case .signer: return 160; case .bundleID: return 180; case .started: return 130; case .user: return 90; default: return 82 }
    }
    /// Columns that read macOS's per-process rusage (blank for other users without administrator rights).
    public var needsTaskAccess: Bool { [.cpu, .cpuTime, .threads, .wakeups, .memory, .resident, .readBytes, .writeBytes, .readRate, .writeRate, .power].contains(self) }

    public func number(_ r: ProcRow) -> Double? {
        let e = r.entry
        switch self {
        case .pid: return Double(e.pid); case .ppid: return Double(e.ppid); case .started: return e.start?.timeIntervalSince1970
        case .cpu: return r.rates.cpu; case .cpuTime: return e.cpuSeconds; case .threads: return e.threads.map(Double.init)
        case .nice: return Double(e.nice); case .wakeups: return r.rates.wakeupsPerSecond ?? e.wakeups.map(Double.init)
        case .memory: return e.footprint.map(Double.init); case .resident: return e.resident.map(Double.init)
        case .readBytes: return e.diskRead.map(Double.init); case .writeBytes: return e.diskWrite.map(Double.init)
        case .readRate: return r.rates.readRate; case .writeRate: return r.rates.writeRate
        case .netIn: return e.netIn.map(Double.init); case .netOut: return e.netOut.map(Double.init)
        case .netInRate: return r.rates.netInRate; case .netOutRate: return r.rates.netOutRate
        case .power: return r.rates.power
        default: return nil
        }
    }

    public func text(_ r: ProcRow, fractional: Bool = true) -> String {
        let e = r.entry
        switch self {
        case .name: return e.name
        case .user: return e.user
        case .path: return e.path
        case .bundleID: return e.bundleID
        case .arch: return e.arch
        case .state: return e.state.title
        case .launchdLabel: return e.launchdLabel
        case .signer: return e.signer
        case .preventingSleep: return e.preventingSleep ? L("Yes") : L("No")
        case .started: return e.start.map { DiagFormat.dateTime($0) } ?? ""
        case .cpu: return r.rates.cpu.map { fractional ? String(format: "%.1f", $0) : String(format: "%.0f", $0) } ?? ""
        case .cpuTime: return e.cpuSeconds.map(DiagFormat.duration) ?? ""
        case .power: return r.rates.power.map { DiagFormat.watts($0) } ?? ""
        case .wakeups: return number(r).map { String(format: "%.0f", $0) } ?? ""
        case .memory, .resident, .readBytes, .writeBytes, .netIn, .netOut: return number(r).map { DiagFormat.bytes(Int64($0)) } ?? ""
        case .readRate, .writeRate, .netInRate, .netOutRate: return number(r).map { DiagFormat.rate($0) } ?? ""
        case .pid, .ppid, .threads, .nice: return number(r).map { String(Int($0)) } ?? ""
        }
    }
}

/// How the list is narrowed, sorted and shaped.
public struct ProcQuery: Equatable, Sendable {
    public var filter: ProcFilter = .all
    public var text = ""
    public var sort: ProcColumn = .cpu
    public var ascending = false
    public var tree = false
    public var collapsed: Set<Int32> = []
    public init(filter: ProcFilter = .all, text: String = "", sort: ProcColumn = .cpu, ascending: Bool = false, tree: Bool = false) {
        self.filter = filter; self.text = text; self.sort = sort; self.ascending = ascending; self.tree = tree
    }
}

/// The live table: readings in, rows out.
public final class ProcessTable {
    public private(set) var entries: [Int32: ProcEntry] = [:]
    public private(set) var rates: [Int32: ProcRates] = [:]
    /// New and exited processes keep their mark until this time.
    public private(set) var marks: [Int32: (mark: ProcMark, until: Date)] = [:]
    /// Exited processes stay listed (in red) while marked.
    public private(set) var exited: [Int32: ProcEntry] = [:]
    public private(set) var history: [ProcEvent] = []
    public private(set) var peakCPU: [Int32: Double] = [:]
    public private(set) var peakMemory: [Int32: Int64] = [:]
    public var highlightSeconds: Double = 2
    public var historyLimit = 1000
    /// A CPU peak is written to the history when a process goes above this (once per episode).
    public var cpuPeakThreshold: Double = 90
    /// No process can use more than every core (a reading taken moments after the last can't show more).
    public var cpuCap = Double(ProcessInfo.processInfo.activeProcessorCount) * 100
    public private(set) var lastUpdate: Date?
    private var hotCPU: Set<Int32> = []
    public init() {}

    /// Folds in a new reading. The first reading only sets the baseline: nothing is marked new.
    public func update(_ list: [ProcEntry], at now: Date) {
        let first = lastUpdate == nil
        let dt = lastUpdate.map { now.timeIntervalSince($0) } ?? 0
        var next: [Int32: ProcEntry] = [:]
        var newRates: [Int32: ProcRates] = [:]
        for e in list {
            next[e.pid] = e
            var r = ProcRates()
            if let old = entries[e.pid], dt > 0, old.start == e.start {
                func per(_ a: Double?, _ b: Double?) -> Double? { guard let a, let b else { return nil }; return max(0, b - a) / dt }
                r.cpu = per(old.cpuSeconds, e.cpuSeconds).map { min(cpuCap, $0 * 100) }
                r.readRate = per(old.diskRead.map(Double.init), e.diskRead.map(Double.init))
                r.writeRate = per(old.diskWrite.map(Double.init), e.diskWrite.map(Double.init))
                r.netInRate = per(old.netIn.map(Double.init), e.netIn.map(Double.init))
                r.netOutRate = per(old.netOut.map(Double.init), e.netOut.map(Double.init))
                r.power = per(old.energyNJ, e.energyNJ).map { $0 / 1e9 }
                r.wakeupsPerSecond = per(old.wakeups.map(Double.init), e.wakeups.map(Double.init))
            }
            newRates[e.pid] = r
            if !first && entries[e.pid] == nil {
                marks[e.pid] = (.new, now.addingTimeInterval(highlightSeconds))
                log(ProcEvent(date: now, pid: e.pid, name: e.name, kind: .started))
            }
            if let c = r.cpu {
                if c > (peakCPU[e.pid] ?? 0) { peakCPU[e.pid] = c }
                if c >= cpuPeakThreshold { if !hotCPU.contains(e.pid) { hotCPU.insert(e.pid); log(ProcEvent(date: now, pid: e.pid, name: e.name, kind: .cpuPeak, value: c)) } }
                else { hotCPU.remove(e.pid) }
            }
            if let m = e.footprint, m > (peakMemory[e.pid] ?? 0) { peakMemory[e.pid] = m }
        }
        if !first {
            for (pid, old) in entries where next[pid] == nil {
                exited[pid] = old
                marks[pid] = (.exited, now.addingTimeInterval(highlightSeconds))
                log(ProcEvent(date: now, pid: pid, name: old.name, kind: .exited))
                hotCPU.remove(pid)
            }
        }
        // Marks run out; exited processes leave the list when theirs does.
        for (pid, m) in marks where m.until <= now {
            marks[pid] = nil
            if m.mark == .exited { exited[pid] = nil; peakCPU[pid] = nil; peakMemory[pid] = nil }
        }
        for pid in exited.keys where next[pid] != nil { exited[pid] = nil }
        entries = next
        rates = newRates
        lastUpdate = now
    }

    private func log(_ e: ProcEvent) {
        history.append(e)
        if history.count > historyLimit { history.removeFirst(history.count - historyLimit) }
    }

    public func mark(_ pid: Int32) -> ProcMark { marks[pid]?.mark ?? .none }

    public static func kind(_ e: ProcEntry, mark: ProcMark, myUID: UInt32) -> ProcKind {
        if mark == .new { return .new }
        if mark == .exited { return .exited }
        if e.state == .stopped { return .suspended }
        if e.isApp { return .app }
        if e.uid == myUID { return .own }
        if DiagAccounts.isSystem(uid: e.uid, user: e.user) { return e.ppid == 1 ? .daemon : .system }
        return .otherUser
    }

    public static func passes(_ e: ProcEntry, _ r: ProcRates, filter: ProcFilter, myUID: UInt32) -> Bool {
        switch filter {
        case .all: return true
        case .mine: return e.uid == myUID
        case .system: return DiagAccounts.isSystem(uid: e.uid, user: e.user)
        case .otherUsers: return e.uid != myUID && !DiagAccounts.isSystem(uid: e.uid, user: e.user)
        case .apps: return e.isApp
        case .active: return (r.cpu ?? 0) > 0.05
        case .inactive: return (r.cpu ?? 0) <= 0.05
        case .suspended: return e.state == .stopped
        case .preventingSleep: return e.preventingSleep
        }
    }

    public static func matches(_ e: ProcEntry, text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return true }
        if let n = Int32(t), n == e.pid { return true }
        return e.name.localizedCaseInsensitiveContains(t) || e.path.localizedCaseInsensitiveContains(t)
            || e.bundleID.localizedCaseInsensitiveContains(t) || e.launchdLabel.localizedCaseInsensitiveContains(t)
    }

    /// Rows for the list: flat and sorted, or as a tree (siblings sorted; a match keeps its parents).
    public func rows(_ q: ProcQuery, myUID: UInt32) -> [ProcRow] {
        var all = entries
        for (pid, e) in exited where all[pid] == nil { all[pid] = e }
        func row(_ e: ProcEntry) -> ProcRow {
            let m = mark(e.pid)
            return ProcRow(entry: e, rates: rates[e.pid] ?? ProcRates(), mark: m, kind: ProcessTable.kind(e, mark: m, myUID: myUID))
        }
        let keep = all.values.filter { ProcessTable.passes($0, rates[$0.pid] ?? ProcRates(), filter: q.filter, myUID: myUID) && ProcessTable.matches($0, text: q.text) }
        let sorter = ProcSorter(column: q.sort, ascending: q.ascending)
        guard q.tree else { return keep.map(row).sorted(by: sorter.less) }
        var shown = Set(keep.map(\.pid))
        for e in keep {
            var p = e.ppid, guardCount = 0
            while let parent = all[p], !shown.contains(p), guardCount < 64 { shown.insert(p); p = parent.ppid; guardCount += 1 }
        }
        var children: [Int32: [ProcEntry]] = [:]
        var roots: [ProcEntry] = []
        for pid in shown {
            guard let e = all[pid] else { continue }
            if e.ppid != e.pid, shown.contains(e.ppid), all[e.ppid] != nil { children[e.ppid, default: []].append(e) } else { roots.append(e) }
        }
        var out: [ProcRow] = []
        func walk(_ list: [ProcEntry], depth: Int) {
            for r in list.map(row).sorted(by: sorter.less) {
                var r = r
                r.depth = depth
                r.hasChildren = !(children[r.id] ?? []).isEmpty
                out.append(r)
                if r.hasChildren && !q.collapsed.contains(r.id) && depth < 64 { walk(children[r.id] ?? [], depth: depth + 1) }
            }
        }
        walk(roots, depth: 0)
        return out
    }

    /// The process and everything started below it, deepest first (the order to end them in).
    public static func tree(of pid: Int32, in entries: [Int32: ProcEntry]) -> [Int32] {
        var kids: [Int32: [Int32]] = [:]
        for e in entries.values where e.ppid != e.pid { kids[e.ppid, default: []].append(e.pid) }
        var out: [Int32] = []
        func visit(_ p: Int32, _ depth: Int) {
            guard depth < 64 else { return }
            for c in (kids[p] ?? []).sorted() { visit(c, depth + 1) }
            out.append(p)
        }
        visit(pid, 0)
        return out
    }

    /// Helper processes grouped under the app they belong to (by path inside the app's bundle), memory added up.
    public static func groupedByApp(_ rows: [ProcRow]) -> [(name: String, pid: Int32, memory: Int64, cpu: Double, count: Int)] {
        let apps = rows.filter { $0.entry.isApp && $0.entry.path.contains(".app/") }
        var groups: [Int32: (name: String, pid: Int32, memory: Int64, cpu: Double, count: Int)] = [:]
        var loose: [(String, Int32, Int64, Double, Int)] = []
        for r in rows {
            let owner = apps.first { a in
                let bundle = a.entry.path.components(separatedBy: ".app/").first.map { $0 + ".app/" } ?? ""
                return !bundle.isEmpty && (r.entry.path.hasPrefix(bundle) || r.id == a.id)
            }
            if let o = owner {
                var g = groups[o.id] ?? (o.entry.name, o.id, 0, 0, 0)
                g.memory += r.entry.footprint ?? 0; g.cpu += r.rates.cpu ?? 0; g.count += 1
                groups[o.id] = g
            } else { loose.append((r.entry.name, r.id, r.entry.footprint ?? 0, r.rates.cpu ?? 0, 1)) }
        }
        return (Array(groups.values) + loose.map { (name: $0.0, pid: $0.1, memory: $0.2, cpu: $0.3, count: $0.4) }).sorted { $0.memory > $1.memory }
    }
}

public struct ProcSorter {
    public var column: ProcColumn
    public var ascending: Bool
    public init(column: ProcColumn, ascending: Bool) { self.column = column; self.ascending = ascending }
    /// Blanks (macOS refused) always go last, whichever way the column is sorted.
    public func less(_ a: ProcRow, _ b: ProcRow) -> Bool {
        if column.isNumeric {
            switch (column.number(a), column.number(b)) {
            case let (x?, y?): if x != y { return ascending ? x < y : x > y }
            case (nil, _?): return false
            case (_?, nil): return true
            default: break
            }
        } else {
            let x = column.text(a), y = column.text(b)
            if x.isEmpty != y.isEmpty { return !x.isEmpty }
            let c = x.localizedStandardCompare(y)
            if c != .orderedSame { return ascending ? c == .orderedAscending : c == .orderedDescending }
        }
        let n = a.entry.name.localizedStandardCompare(b.entry.name)
        if n != .orderedSame { return n == .orderedAscending }
        return a.id < b.id
    }
}

/// Shading of a numeric cell: 0 = none, 1 = strongest.
public enum ProcHeat {
    public static func level(_ value: Double?, max: Double) -> Double {
        guard let v = value, v > 0, max > 0 else { return 0 }
        return min(1, (log1p(v) / log1p(max)))
    }
    /// The largest value in a column (what full shading means).
    public static func maximum(_ rows: [ProcRow], _ c: ProcColumn) -> Double { rows.compactMap { c.number($0) }.max() ?? 0 }
}

/// System accounts: root, daemons' "_" accounts and other ids below 500.
public enum DiagAccounts {
    public static func isSystem(uid: UInt32, user: String) -> Bool { uid < 500 || user.hasPrefix("_") || user == "root" }
}

/// Saving the list.
public enum ProcExport {
    public static func csv(_ rows: [ProcRow], columns: [ProcColumn]) -> String {
        func q(_ s: String) -> String { s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        var lines = [columns.map { q($0.title) }.joined(separator: ",")]
        for r in rows { lines.append(columns.map { c in q(c.isNumeric ? (c.number(r).map { DiagFormat.plain($0) } ?? "") : c.text(r)) }.joined(separator: ",")) }
        return lines.joined(separator: "\n") + "\n"
    }
    public static func text(_ rows: [ProcRow], columns: [ProcColumn]) -> String {
        var lines = [columns.map(\.title).joined(separator: "\t")]
        for r in rows { lines.append(columns.map { c in (c == .name ? String(repeating: "  ", count: r.depth) : "") + c.text(r) }.joined(separator: "\t")) }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// A named set of columns with their widths and order (Save, Load, Organise).
public struct ProcColumnSet: Codable, Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var columns: [ProcColumn]
    public var widths: [String: Double] = [:]
    public init(name: String, columns: [ProcColumn], widths: [String: Double] = [:]) { self.name = name; self.columns = columns; self.widths = widths }
}

/// Signals that can be sent, with what each usually does.
public struct ProcSignal: Hashable, Sendable {
    public var number: Int32
    public var name: String
    public var meaning: String
    public static let all: [ProcSignal] = [
        ProcSignal(number: SIGTERM, name: "TERM", meaning: L("Ask to quit (programs may tidy up first)")),
        ProcSignal(number: SIGINT, name: "INT", meaning: L("Interrupt, as Control-C does")),
        ProcSignal(number: SIGHUP, name: "HUP", meaning: L("Hang up; many daemons read their settings again")),
        ProcSignal(number: SIGQUIT, name: "QUIT", meaning: L("Quit and leave a crash report")),
        ProcSignal(number: SIGKILL, name: "KILL", meaning: L("End at once (unsaved work is lost)")),
        ProcSignal(number: SIGSTOP, name: "STOP", meaning: L("Suspend")),
        ProcSignal(number: SIGCONT, name: "CONT", meaning: L("Resume after suspending")),
        ProcSignal(number: SIGTSTP, name: "TSTP", meaning: L("Stop as Control-Z does")),
        ProcSignal(number: SIGUSR1, name: "USR1", meaning: L("User signal 1 (meaning depends on the program)")),
        ProcSignal(number: SIGUSR2, name: "USR2", meaning: L("User signal 2 (meaning depends on the program)")),
        ProcSignal(number: SIGINFO, name: "INFO", meaning: L("Ask for a status line")),
        ProcSignal(number: SIGWINCH, name: "WINCH", meaning: L("Window size changed")),
        ProcSignal(number: SIGALRM, name: "ALRM", meaning: L("Timer alarm")),
    ]
    /// Signals that end or stop a process (asked about first).
    public var isDisruptive: Bool { [SIGTERM, SIGINT, SIGHUP, SIGQUIT, SIGKILL, SIGSTOP, SIGTSTP].contains(number) }
}

/// Priority levels as the Windows tools name them, mapped to macOS nice values. Raising a priority above the current
/// one needs administrator rights on macOS; real-time has no counterpart for ordinary processes.
public enum ProcPriority: String, CaseIterable, Sendable {
    case high, aboveNormal, normal, belowNormal, idle
    public var nice: Int32 { switch self { case .high: return -10; case .aboveNormal: return -5; case .normal: return 0; case .belowNormal: return 5; case .idle: return 19 } }
    public var title: String {
        switch self { case .high: return L("High"); case .aboveNormal: return L("Above normal"); case .normal: return L("Normal"); case .belowNormal: return L("Below normal"); case .idle: return L("Idle") }
    }
    public static func nearest(_ nice: Int32) -> ProcPriority { allCases.min { abs($0.nice - nice) < abs($1.nice - nice) } ?? .normal }
    public static func needsAdmin(from current: Int32, to target: Int32) -> Bool { target < current }
}

/// Program, arguments and environment from macOS's KERN_PROCARGS2 block.
public enum ProcArgs {
    public static func parse(_ d: Data) -> (exec: String, args: [String], env: [String])? {
        guard d.count > 4 else { return nil }
        let bytes = [UInt8](d)
        let argc = Int(Int32(bitPattern: UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24))
        var i = 4
        func cstring() -> String {
            let s = i
            while i < bytes.count && bytes[i] != 0 { i += 1 }
            let str = String(decoding: bytes[s..<i], as: UTF8.self)
            return str
        }
        let exec = cstring()
        while i < bytes.count && bytes[i] == 0 { i += 1 }
        var args: [String] = [], env: [String] = []
        while i < bytes.count && args.count < max(0, argc) { args.append(cstring()); i += 1 }
        while i < bytes.count {
            if bytes[i] == 0 { break }
            let s = cstring(); i += 1
            if s.contains("=") { env.append(s) }
        }
        return (exec, args, env)
    }
}

/// Numbers as the diagnostics windows show them.
public enum DiagFormat {
    public static func bytes(_ n: Int64) -> String { SizeText.format(n) }
    public static func rate(_ perSecond: Double) -> String { SizeText.format(Int64(perSecond.rounded())) + "/s" }
    public static func percent(_ v: Double, digits: Int = 1) -> String { String(format: "%.\(digits)f%%", v) }
    public static func watts(_ w: Double) -> String { w < 1 ? String(format: "%.0f mW", w * 1000) : String(format: "%.2f W", w) }
    public static func plain(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : String(format: "%.3f", v) }
    public static func duration(_ seconds: Double) -> String {
        let s = Int(seconds)
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60) }
        return String(format: "%d:%02d.%02d", s / 60, s % 60, Int((seconds - Double(s)) * 100))
    }
    public static func uptime(_ seconds: Double) -> String {
        let m = Int(seconds) / 60, h = m / 60, d = h / 24
        if d > 0 { return Lf(L("%d days, %d hours"), d, h % 24) }
        if h > 0 { return Lf(L("%d hours, %d minutes"), h, m % 60) }
        return Lf(L("%d minutes"), m)
    }
    static let dateFormatter: DateFormatter = { let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .medium; return f }()
    public static func dateTime(_ d: Date) -> String { dateFormatter.string(from: d) }
    public static func temperature(_ c: Double, fahrenheit: Bool) -> String {
        fahrenheit ? String(format: "%.0f °F", c * 9 / 5 + 32) : String(format: "%.0f °C", c)
    }
}

/// Printable text runs in a file (the inspector's Strings tab): ASCII runs of at least `minimum` characters.
public enum StringsExtract {
    public static func run(_ d: Data, minimum: Int = 6, limit: Int = 20000) -> [String] {
        var out: [String] = []
        var cur: [UInt8] = []
        func flush() {
            if cur.count >= minimum, let s = String(bytes: cur, encoding: .ascii) { out.append(s) }
            cur.removeAll(keepingCapacity: true)
        }
        for b in d {
            if (b >= 0x20 && b < 0x7F) || b == 0x09 { cur.append(b) } else { flush(); if out.count >= limit { return out } }
        }
        flush()
        return Array(out.prefix(limit))
    }
}

/// `ps -axo pid=,rss=,time=` read as administrator (one snapshot of the figures macOS hides from a normal account).
public enum PsParse {
    public static func snapshot(_ text: String) -> [Int32: (resident: Int64, cpuSeconds: Double)] {
        var out: [Int32: (Int64, Double)] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 3, let pid = Int32(f[0]), let rssKB = Int64(f[1]) else { continue }
            out[pid] = (rssKB * 1024, seconds(String(f[2])))
        }
        return out.mapValues { (resident: $0.0, cpuSeconds: $0.1) }
    }
    /// "[[dd-]hh:]mm:ss[.cc]" to seconds.
    public static func seconds(_ s: String) -> Double {
        var days = 0.0, rest = s
        if let dash = s.firstIndex(of: "-") { days = Double(s[..<dash]) ?? 0; rest = String(s[s.index(after: dash)...]) }
        let parts = rest.split(separator: ":").map { Double($0) ?? 0 }
        var total = 0.0
        for p in parts { total = total * 60 + p }
        return days * 86400 + total
    }
}
