import AppKit
import SwiftUI
import ToolboxCore

/// Details of one process: image, performance graphs, files, libraries, threads, network, security, environment,
/// strings, launchd and memory map. Each tab reads only when shown; "macOS refused" is told apart from "empty".
struct InspectorView: View {
    @ObservedObject var session: ProcSession
    let pid: Int32
    @State private var tab = Tab.image
    @State private var args: (args: [String], env: [String])?
    @State private var files: Result<[OpenFD], Refused>?
    @State private var libs: Result<[MappedFile], Refused>?
    @State private var threads: Result<[ThreadRow], Refused>?
    @State private var regions: Result<[MemoryRegion], Refused>?
    @State private var signature: SignatureDetails?
    @State private var sha256 = ""
    @State private var strings: [String] = []
    @State private var stringFilter = ""
    @State private var launchStatus = ""
    @State private var vt = ""
    @State private var sel: Set<String> = []

    init(session: ProcSession, pid: Int32, tab: Tab = .image) { self.session = session; self.pid = pid; _tab = State(initialValue: tab) }

    enum Tab: String, CaseIterable { case image, performance, files, libraries, threads, network, security, environment, strings, launchd, memory
        var title: String {
            switch self {
            case .image: return L("Image"); case .performance: return L("Performance"); case .files: return L("Open Files"); case .libraries: return L("Libraries")
            case .threads: return L("Threads"); case .network: return L("Network"); case .security: return L("Security"); case .environment: return L("Environment")
            case .strings: return L("Strings"); case .launchd: return L("launchd"); case .memory: return L("Memory Map")
            }
        }
    }

    var entry: ProcEntry? { session.entry(pid) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker(L("Tab"), selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().frame(maxWidth: 220)
                Spacer()
                if session.table.entries[pid] == nil { Text(L("This process has ended.")).foregroundStyle(.red).font(.callout) }
                Button(L("Quit")) { session.end([pid]) }
                Button(L("Force Quit")) { session.end([pid], force: true) }
            }.padding(10)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear(perform: load)
        .onChange(of: tab) { load() }
    }

    func load() {
        switch tab {
        case .image, .environment: if args == nil { args = System.arguments(pid) }
        case .files: files = System.openFiles(pid)
        case .libraries: libs = System.libraries(pid)
        case .threads: threads = System.threads(pid)
        case .memory: regions = System.memoryRegions(pid)
        case .security:
            if let e = entry, !e.path.isEmpty, signature == nil { signature = System.signature(e.path); sha256 = System.fileHashes(e.path)["SHA-256"] ?? "" }
        case .strings:
            if strings.isEmpty, let e = entry, !e.path.isEmpty, let d = System.readHead(e.path, bytes: 16_000_000) { strings = StringsExtract.run(d) }
        case .launchd: if let e = entry, !e.launchdLabel.isEmpty { launchStatus = System.launchStatus(e.launchdLabel) }
        default: break
        }
    }

    @ViewBuilder var content: some View {
        switch tab {
        case .image: ScrollView { image.padding(14) }
        case .performance: performance.padding(14)
        case .files: list(files, empty: L("No open files")) { (l: [OpenFD]) in
            DiagTable(data: DiagTableData(columns: [DiagColumn(id: "fd", title: L("FD"), width: 50, numeric: true), DiagColumn(id: "type", title: L("Type"), width: 80), DiagColumn(id: "name", title: L("Name"), width: 480)],
                                          count: l.count, version: l.hashValue, rowID: { String(l[$0].fd) }, text: { i, c in c == "fd" ? String(l[i].fd) : c == "type" ? l[i].type : l[i].name }), selection: $sel,
                      onDoubleClick: { i in if l[i].name.hasPrefix("/") { session.tool.openFileDetails(l[i].name) } })
        }
        case .libraries: list(libs, empty: L("No libraries")) { (l: [MappedFile]) in
            DiagTable(data: DiagTableData(columns: [DiagColumn(id: "name", title: L("Name"), width: 200), DiagColumn(id: "size", title: L("Size"), width: 80, numeric: true), DiagColumn(id: "path", title: L("Path"), width: 420)],
                                          count: l.count, version: l.hashValue, rowID: { l[$0].path },
                                          text: { i, c in c == "name" ? (l[i].path as NSString).lastPathComponent : c == "size" ? DiagFormat.bytes(Int64(l[i].size)) : l[i].path }), selection: $sel,
                      onDoubleClick: { i in session.tool.openFileDetails(l[i].path) })
        }
        case .threads: list(threads, empty: L("No threads")) { (l: [ThreadRow]) in
            DiagTable(data: DiagTableData(columns: [DiagColumn(id: "id", title: L("Thread ID"), width: 100, numeric: true), DiagColumn(id: "cpu", title: L("% CPU"), width: 70, numeric: true), DiagColumn(id: "state", title: L("State"), width: 100), DiagColumn(id: "prio", title: L("Priority"), width: 70, numeric: true), DiagColumn(id: "name", title: L("Name"), width: 260)],
                                          count: l.count, version: l.hashValue, rowID: { String(l[$0].id) },
                                          text: { i, c in switch c { case "id": return String(l[i].id); case "cpu": return DiagFormat.percent(l[i].cpu); case "state": return l[i].state; case "prio": return String(l[i].priority); default: return l[i].name } }), selection: $sel)
        }
        case .network: network
        case .security: ScrollView { security.padding(14) }
        case .environment: environment
        case .strings: stringsView
        case .launchd: ScrollView { launchd.padding(14) }
        case .memory: list(regions, empty: L("No regions")) { (l: [MemoryRegion]) in
            DiagTable(data: DiagTableData(columns: [DiagColumn(id: "start", title: L("Start"), width: 140), DiagColumn(id: "size", title: L("Size"), width: 90, numeric: true), DiagColumn(id: "prot", title: L("Protection"), width: 90), DiagColumn(id: "path", title: L("Mapped file"), width: 380)],
                                          count: l.count, version: l.hashValue, rowID: { String(l[$0].start) },
                                          text: { i, c in switch c { case "start": return String(format: "0x%llx", l[i].start); case "size": return DiagFormat.bytes(Int64(l[i].size)); case "prot": return l[i].protection; default: return l[i].path } }), selection: $sel)
        }
        }
    }

    @ViewBuilder func list<T>(_ r: Result<[T], Refused>?, empty: String, @ViewBuilder _ make: ([T]) -> some View) -> some View {
        switch r {
        case .none: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failure(let why): EmptyState(symbol: "lock", title: L("macOS refused"), detail: why.reason)
        case .success(let l): if l.isEmpty { EmptyState(symbol: "tray", title: empty) } else { make(l) }
        }
    }

    var image: some View {
        let e = entry
        var rows: [(String, String)] = []
        if let e {
            rows = [(L("Name"), e.name), (L("PID"), String(e.pid)), (L("Path"), e.path.isEmpty ? L("(macOS refused)") : e.path),
                    (L("Command line"), args.map { $0.args.joined(separator: " ") } ?? L("(macOS refused)")),
                    (L("Parent"), session.entry(e.ppid).map { "\($0.name) (\(e.ppid))" } ?? String(e.ppid)), (L("User"), "\(e.user) (\(e.uid))"),
                    (L("Started"), e.start.map { DiagFormat.dateTime($0) } ?? ""), (L("Kind"), e.arch), (L("State"), e.state.title),
                    (L("Priority"), "\(ProcPriority.nearest(e.nice).title) (\(e.nice))\(e.background ? " · " + L("Efficiency mode") : "")")]
            if !e.bundleID.isEmpty { rows.append((L("Bundle ID"), e.bundleID)) }
            if !e.launchdLabel.isEmpty { rows.append((L("Autostart location"), e.launchdLabel)) }
            if e.preventingSleep { rows.append((L("Preventing sleep"), L("Yes"))) }
        }
        return VStack(alignment: .leading, spacing: 10) {
            InfoRows(rows: rows)
            HStack {
                if let e, !e.path.isEmpty {
                    Button(L("Reveal in Finder")) { System.reveal(URL(fileURLWithPath: e.path)) }
                    Button(L("File Details…")) { session.tool.openFileDetails(e.path) }
                }
                Button(L("Copy")) { System.copy(rows.map { "\($0.0): \($0.1)" }.joined(separator: "\n")) }
            }
        }
    }

    var performance: some View {
        let e = entry
        let r = session.table.rates[pid] ?? ProcRates()
        return VStack(alignment: .leading, spacing: 10) {
            InfoRows(rows: [(L("CPU"), r.cpu.map { DiagFormat.percent($0) } ?? "—"), (L("CPU time"), e?.cpuSeconds.map { DiagFormat.duration($0) } ?? "—"),
                            (L("Memory"), e?.footprint.map(DiagFormat.bytes) ?? "—"), (L("Peak memory"), session.table.peakMemory[pid].map(DiagFormat.bytes) ?? "—"),
                            (L("Peak CPU"), session.table.peakCPU[pid].map { DiagFormat.percent($0) } ?? "—"), (L("Threads"), e?.threads.map(String.init) ?? "—"),
                            (L("Read / written"), "\(e?.diskRead.map(DiagFormat.bytes) ?? "—") / \(e?.diskWrite.map(DiagFormat.bytes) ?? "—")"),
                            (L("Power"), r.power.map(DiagFormat.watts) ?? "—"), (L("Idle wake-ups/s"), r.wakeupsPerSecond.map { DiagFormat.plain($0.rounded()) } ?? "—")])
            Text(L("CPU")).font(.caption).foregroundStyle(.secondary)
            HistoryGraph(history: session.inspectedCPU, maximum: 100, format: { DiagFormat.percent($0) }).frame(height: 70)
            Text(L("Memory")).font(.caption).foregroundStyle(.secondary)
            HistoryGraph(history: session.inspectedMemory, color: .green, format: { DiagFormat.bytes(Int64($0)) }).frame(height: 70)
            Text(L("Disk read and write")).font(.caption).foregroundStyle(.secondary)
            HistoryGraph(history: session.inspectedRead, second: session.inspectedWrite, format: { DiagFormat.rate($0) }).frame(height: 70)
        }
    }

    var network: some View {
        let list = System.endpoints().filter { $0.pid == pid }
        return Group {
            if list.isEmpty { EmptyState(symbol: "network", title: L("No connections"), detail: L("Connections of another user's process need administrator rights.")) } else {
                DiagTable(data: DiagTableData(columns: [DiagColumn(id: "p", title: L("Protocol"), width: 70), DiagColumn(id: "l", title: L("Local"), width: 200), DiagColumn(id: "r", title: L("Remote"), width: 220), DiagColumn(id: "s", title: L("State"), width: 100)],
                                              count: list.count, version: list.hashValue, rowID: { list[$0].id },
                                              text: { i, c in let e = list[i]; switch c { case "p": return e.proto.title; case "l": return "\(e.localAddress):\(e.localPort)"; case "r": return e.remotePort == 0 ? "" : "\(session.tool.connections.name(e.remoteAddress)):\(e.remotePort)"; default: return e.state } }), selection: $sel)
            }
        }
    }

    var security: some View {
        let e = entry
        var rows: [(String, String)] = [(L("User"), e.map { "\($0.user) (\($0.uid))" } ?? "")]
        if let s = signature {
            rows += [(L("Signed by"), s.info.summary), (L("Identifier"), s.identifier), (L("Team ID"), s.info.teamID.isEmpty ? "—" : s.info.teamID),
                     (L("Notarised"), s.info.notarized ? L("Yes") : L("No")), (L("Platform binary"), s.platform ? L("Yes") : L("No")), (L("Hardened runtime"), s.hardened ? L("Yes") : L("No")),
                     (L("Validation"), s.validation), (L("SHA-256"), sha256)]
            if !s.certificates.isEmpty { rows.append((L("Certificates"), s.certificates.joined(separator: "\n"))) }
            if !s.entitlements.isEmpty { rows.append((L("Entitlements"), s.entitlements.joined(separator: "\n"))) }
        }
        return VStack(alignment: .leading, spacing: 10) {
            InfoRows(rows: rows)
            HStack {
                Button(L("Check VirusTotal")) { checkVT() }.disabled(sha256.isEmpty || signature?.info.kind == .apple)
                if !vt.isEmpty { Text(vt).font(.callout) }
            }
            if signature?.info.kind == .apple { Text(L("Apple's own programs aren't sent to VirusTotal.")).font(.caption).foregroundStyle(.secondary) }
        }
    }

    func checkVT() {
        let t = session.tool
        guard t.settings.launch.virusTotal, let key = System.keychainKey("virustotal"), !key.isEmpty else {
            vt = L("Turn on VirusTotal and add your key in the settings first."); return
        }
        vt = L("Checking…")
        let hash = sha256
        Task { @MainActor in
            switch await System.virusTotal(sha256: hash, key: key) {
            case .found(let ratio, let flagged): vt = flagged ? Lf(L("Flagged by %@ engines"), ratio) : Lf(L("Clean (%@)"), ratio)
            case .unknown: vt = L("VirusTotal doesn't know this file.")
            case .rateLimited: vt = L("VirusTotal's limit is reached; try again in a minute.")
            case .failed(let why): vt = Lf(L("The check failed: %@"), why)
            }
        }
    }

    var environment: some View {
        Group {
            if let a = args {
                if a.env.isEmpty { EmptyState(symbol: "list.bullet", title: L("No environment variables")) } else {
                    List(a.env, id: \.self) { Text($0).font(.system(.callout, design: .monospaced)).textSelection(.enabled) }
                }
            } else { EmptyState(symbol: "lock", title: L("macOS refused"), detail: L("The environment of another user's process can't be read.")) }
        }
    }

    var stringsView: some View {
        let shown = stringFilter.isEmpty ? strings : strings.filter { $0.localizedCaseInsensitiveContains(stringFilter) }
        return VStack(spacing: 6) {
            HStack {
                TextField(L("Find"), text: $stringFilter).textFieldStyle(.roundedBorder)
                Text(Lf(L("%d strings"), shown.count)).font(.caption).foregroundStyle(.secondary)
                Button(L("Save…")) {
                    guard let url = System.chooseSaveURL(name: "\(entry?.name ?? "process") strings.txt", type: .plainText) else { return }
                    try? System.write(Data(shown.joined(separator: "\n").utf8), to: url)
                }
            }.padding(.horizontal, 10).padding(.top, 8)
            if strings.isEmpty { EmptyState(symbol: "textformat", title: L("No strings"), detail: L("The program file couldn't be read.")) } else {
                List(Array(shown.prefix(5000).enumerated()), id: \.offset) { _, s in Text(s).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
            }
        }
    }

    var launchd: some View {
        let e = entry
        return VStack(alignment: .leading, spacing: 10) {
            if let e, !e.launchdLabel.isEmpty {
                InfoRows(rows: [(L("Label"), e.launchdLabel), (L("Property list"), session.tool.launch.item(label: e.launchdLabel)?.path ?? "—"),
                                (L("Domain"), e.uid == 0 ? L("System") : L("Your session")), (L("Status"), launchStatus)])
                Button(L("Show in Launch Items")) { session.tool.openLaunchItems(); session.tool.launch.select(label: e.launchdLabel) }
            } else {
                Text(L("No launch agent or daemon is known to start this process.")).foregroundStyle(.secondary)
                Text(L("Scan launch items once to match processes with what starts them.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Details of a file: size, dates, signature, hashes, VirusTotal, reveal, search online.
struct FileDetailsView: View {
    let path: String
    @ObservedObject var tool: DiagTool
    @State private var sig: SignatureDetails?
    @State private var hashes: [String: String] = [:]
    @State private var vt = ""

    var body: some View {
        let attrs = System.fileAttributes(path)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text((path as NSString).lastPathComponent).font(.title3)
                InfoRows(rows: [(L("Path"), path), (L("Size"), attrs.size.map(DiagFormat.bytes) ?? "—"), (L("Created"), attrs.created.map { DiagFormat.dateTime($0) } ?? "—"),
                                (L("Modified"), attrs.modified.map { DiagFormat.dateTime($0) } ?? "—"), (L("Signed by"), sig?.info.summary ?? "…"),
                                (L("MD5"), hashes["MD5"] ?? "…"), (L("SHA-1"), hashes["SHA-1"] ?? "…"), (L("SHA-256"), hashes["SHA-256"] ?? "…")])
                HStack {
                    Button(L("Reveal in Finder")) { System.reveal(URL(fileURLWithPath: path)) }
                    Button(L("Search Online")) { System.open(URL(string: "https://duckduckgo.com/?q=" + ((path as NSString).lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))!) }
                    Button(L("Check VirusTotal")) { check() }.disabled(sig?.info.kind == .apple || hashes["SHA-256"] == nil)
                    Button(L("Copy")) { System.copy(([path] + hashes.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }).joined(separator: "\n")) }
                }
                if !vt.isEmpty { Text(vt).font(.callout) }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { sig = System.signature(path); hashes = System.fileHashes(path) }
    }

    func check() {
        guard tool.settings.launch.virusTotal, let key = System.keychainKey("virustotal"), !key.isEmpty, let h = hashes["SHA-256"] else { vt = L("Turn on VirusTotal and add your key in the settings first."); return }
        vt = L("Checking…")
        Task { @MainActor in
            switch await System.virusTotal(sha256: h, key: key) {
            case .found(let ratio, let flagged): vt = flagged ? Lf(L("Flagged by %@ engines"), ratio) : Lf(L("Clean (%@)"), ratio)
            case .unknown: vt = L("VirusTotal doesn't know this file.")
            case .rateLimited: vt = L("VirusTotal's limit is reached; try again in a minute.")
            case .failed(let why): vt = Lf(L("The check failed: %@"), why)
            }
        }
    }
}

extension DiagTool {
    func openFileDetails(_ path: String) {
        guard let c = controller else { return }
        c.windows.forget("diag-file")
        _ = c.windows.show("diag-file", title: (path as NSString).lastPathComponent, size: CGSize(width: 620, height: 420), min: CGSize(width: 420, height: 300)) { FileDetailsView(path: path, tool: self) }
    }
}

extension System {
    static func readHead(_ path: String, bytes: Int) -> Data? {
        if selfTest && !isScratch(URL(fileURLWithPath: path)) { return Data("stub strings for tests\u{0}another readable line".utf8) }
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        return try? h.read(upToCount: bytes)
    }

    static func fileAttributes(_ path: String) -> (size: Int64?, created: Date?, modified: Date?) {
        if selfTest && !isScratch(URL(fileURLWithPath: path)) { return (1234, Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 0)) }
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return (nil, nil, nil) }
        return ((a[.size] as? NSNumber)?.int64Value, a[.creationDate] as? Date, a[.modificationDate] as? Date)
    }
}
