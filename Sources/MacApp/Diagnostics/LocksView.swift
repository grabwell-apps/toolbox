import AppKit
import SwiftUI
import ToolboxCore

/// "What's using this": which processes hold the selected files or folders (folders count with everything inside).
final class LockSession: ObservableObject {
    unowned let tool: DiagTool
    @Published var paths: [String] = []
    @Published private(set) var holders: [LockHolder] = []
    @Published private(set) var scanning = false
    @Published private(set) var scanned = false
    @Published private(set) var refusedCount = 0
    @Published var message = ""
    @Published var expanded: Set<Int32> = []
    @Published var showPaths = false
    @Published var filesOf: LockHolder?
    @Published private(set) var asAdmin = false
    private var watch: Timer?
    private var generation = 0

    init(tool: DiagTool) { self.tool = tool }

    func open(_ p: [String]) {
        paths = p
        asAdmin = false
        scan()
    }

    func stop() { watch?.invalidate(); watch = nil; generation += 1; scanning = false }

    /// Reads every process it can and keeps those holding anything inside the selection.
    func scan() {
        generation += 1
        let gen = generation
        guard !paths.isEmpty else { holders = []; scanned = true; return }
        scanning = true
        message = ""
        let sel = paths
        let work = { [weak self] in
            let list = System.processList(apps: System.onMain { System.runningApps() })
            let held = System.holdings(list, libraries: true)
            let found = FileLocks.holders(held, selection: sel)
            let refused = held.filter(\.refused).count
            let done: () -> Void = {
                guard let self, gen == self.generation else { return }
                self.holders = found
                self.refusedCount = refused
                self.scanning = false
                self.scanned = true
                self.startWatch()
            }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    /// Processes that end (here or elsewhere) drop off on their own, checked every 2 s while the window is open.
    private func startWatch() {
        watch?.invalidate(); watch = nil
        guard !System.selfTest, !holders.isEmpty else { return }
        watch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.dropExited() }
    }

    func dropExited() {
        let before = holders.count
        holders.removeAll { !System.isAlive($0.pid) }
        if holders.isEmpty { watch?.invalidate(); watch = nil }
        if before != holders.count { objectWillChange.send() }
    }

    /// End task: asks unless it's your own process and the skip setting is on (read now, at the press).
    func end(_ h: LockHolder) {
        let me = getuid()
        if FileLocks.asksBeforeEnding(owner: h.uid, me: me, skipOwn: tool.settings.locks.skipConfirmOwn) {
            let c = FileLocks.confirmation(h, me: me)
            let a = System.ask("diag.lock-end", title: c.title, text: c.text, buttons: [L("End Task"), L("Cancel")], style: c.systemWarning ? .critical : .warning)
            guard a == 0 else { return }
        }
        var r = System.sendSignal(h.pid, SIGTERM)
        if r == EPERM && h.uid != me {
            // Another user's process: only with the administrator password.
            switch System.runAsAdmin("/bin/kill -TERM \(h.pid)", reason: Lf(L("Grabwell Toolbox wants to end %@."), h.name)) {
            case .success: r = 0
            case .failure(let e): message = e.cancelled ? "" : Lf(L("%@ couldn't be ended: %@"), h.name, e.message); return
            }
        }
        if r != 0 { message = Lf(L("%@ couldn't be ended: %@"), h.name, ProcSession.reason(r)); return }
        let recheck = { [weak self] in
            guard let self else { return }
            if System.isAlive(h.pid) { self.message = Lf(L("%@ is still running: it may be asking to save, or it ignores the request. Use Force Quit in the process list."), h.name) }
            self.holders.removeAll { $0.pid == h.pid && !System.isAlive(h.pid) }
        }
        if System.selfTest { recheck() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: recheck) }
    }

    /// Rescan as administrator: one reading with lsof after the password prompt (includes other users and root).
    func rescanAsAdmin() {
        guard !paths.isEmpty else { return }
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let args = paths.map { p -> String in
            var dir: ObjCBool = false
            return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue ? "+D \(q(p))" : q(p)
        }.joined(separator: " ")
        switch System.runAsAdmin("/usr/sbin/lsof -w -F pcuLn \(args) ; true", reason: L("Grabwell Toolbox wants to see which processes of every user hold these files.")) {
        case .success(let out):
            let mine = holders
            var merged = FileLocks.holders(LsofParse.holdings(out), selection: paths)
            for h in mine where !merged.contains(where: { $0.pid == h.pid }) { merged.append(h) }
            holders = merged.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            asAdmin = true
            refusedCount = 0
        case .failure(let e): message = e.cancelled ? "" : e.message
        }
    }
}

struct LocksView: View {
    @ObservedObject var session: LockSession

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { session.showPaths = true } label: {
                    Text(FileLocks.header(session.paths)).font(.headline).lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).help(L("Click to see the entire list of paths")).disabled(session.paths.isEmpty)
                if session.asAdmin { Text(L("Administrator")).font(.caption).padding(.horizontal, 6).background(Capsule().fill(Color.orange.opacity(0.2))) }
                Spacer()
                if session.scanning { ProgressView().controlSize(.small) }
                Button { add() } label: { Image(systemName: "plus") }.help(L("Choose files or folders"))
                Button { session.rescanAsAdmin() } label: { Image(systemName: "lock.shield") }.help(L("Rescan as administrator (includes other users and system processes)")).disabled(session.paths.isEmpty || session.scanning)
                Button { session.scan() } label: { Image(systemName: "arrow.clockwise") }.keyboardShortcut("r").help(L("Reload")).disabled(session.scanning)
            }.padding(10)
            Divider()
            if !session.message.isEmpty {
                Text(session.message).font(.callout).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 5).textSelection(.enabled)
            }
            content
            if session.refusedCount > 0 && !session.scanning {
                Divider()
                Text(Lf(L("%d processes of other users or the system couldn't be read. Rescan as administrator to include them."), session.refusedCount))
                    .font(.caption).foregroundStyle(.secondary).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .sheet(isPresented: $session.showPaths) { PathsSheet(title: L("Selected file paths"), paths: session.paths) }
        .sheet(item: $session.filesOf) { h in PathsSheet(title: Lf(L("Files held by %@"), h.name), paths: h.files) }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers { _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { session.open(session.paths + [u.path]) } } } }
            return true
        }
    }

    func add() {
        let picked = System.chooseFiles(title: L("Choose files or folders to check"))
        if !picked.isEmpty { session.open(session.paths + picked.map(\.path)) }
    }

    @ViewBuilder var content: some View {
        if session.paths.isEmpty {
            EmptyState(symbol: "doc.questionmark", title: L("No files selected"), detail: L("Drop files or folders here, choose them with +, or right-click them in Finder and choose What's Using This?"))
        } else if session.scanning && session.holders.isEmpty {
            VStack(spacing: 10) { ProgressView(); Text(L("Checking every process…")).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.holders.isEmpty {
            EmptyState(title: L("No results"), detail: L("No process you can see holds these items."), action: { session.scan() })
        } else {
            ScrollView {
                LazyVStack(spacing: 8) { ForEach(session.holders) { h in card(h) } }.padding(10)
            }
        }
    }

    func card(_ h: LockHolder) -> some View {
        let open = session.expanded.contains(h.pid)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { if open { session.expanded.remove(h.pid) } else { session.expanded.insert(h.pid) } } label: { Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 14) }.buttonStyle(.plain)
                Image(nsImage: System.icon(forProgram: h.program)).resizable().frame(width: 24, height: 24)
                Text(h.name).font(.headline).textSelection(.enabled)
                if h.isSystem { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(FileLocks.systemTooltip) }
                Spacer()
                Button(L("End Task")) { session.end(h) }
            }
            if open {
                InfoRows(rows: [(L("Process ID"), String(h.pid)), (L("User"), h.user.isEmpty ? L("Unknown") : h.user), (L("Program"), h.program)]).padding(.leading, 22)
                HStack { Text(Lf(L("Files (%d)"), h.files.count)).foregroundStyle(.secondary); Button(L("Show Files")) { session.filesOf = h }; Button(L("Show in Processes")) { session.tool.openProcesses(select: h.pid) } }.padding(.leading, 22)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }
}


/// A list of paths that scrolls both ways, with Copy.
struct PathsSheet: View {
    let title: String
    let paths: [String]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ScrollView([.vertical, .horizontal]) {
                Text(paths.joined(separator: "\n")).font(.system(.callout, design: .monospaced)).textSelection(.enabled).fixedSize().frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }.frame(minHeight: 160).background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
            HStack { Button(L("Copy")) { System.copy(paths.joined(separator: "\n")) }; Spacer(); Button(L("Close")) { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(16).frame(minWidth: 440, idealWidth: 560, minHeight: 280, idealHeight: 360)
    }
}

extension System {
    static func icon(forProgram path: String) -> NSImage {
        if selfTest || path.isEmpty { return NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil) ?? NSImage() }
        let app = path.components(separatedBy: ".app/").first.map { $0 + ".app" }
        return NSWorkspace.shared.icon(forFile: app.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil } ?? path)
    }
}

// MARK: Connections

/// Every TCP and UDP endpoint with its process, refreshed every second while the window is open.
final class ConnSession: ObservableObject {
    unowned let tool: DiagTool
    let table = EndpointTable()
    @Published private(set) var rows: [(Endpoint, EndpointChange)] = []
    @Published var selection: Set<String> = []
    @Published var filterText = "" { didSet { rebuild() } }
    @Published var paused = false { didSet { restartTimer() } }
    @Published private(set) var version = 0
    @Published var whois: (title: String, text: String)?
    private(set) var names: [String: String] = [:]
    private var pending: Set<String> = []
    private var timer: Timer?
    private var running = false
    private var busy = false
    private let queue = DispatchQueue(label: "diag.connections", qos: .utility)

    init(tool: DiagTool) { self.tool = tool }
    var settings: ConnectionSettings { tool.settings.connections }
    func update(_ f: (inout ConnectionSettings) -> Void) { tool.update { f(&$0.connections) } }

    func start() { guard !running else { return }; running = true; refresh(); restartTimer() }
    func stop() { running = false; timer?.invalidate(); timer = nil }

    func restartTimer() {
        timer?.invalidate(); timer = nil
        guard running, !paused, !System.selfTest else { return }
        let t = Timer(timeInterval: settings.interval, repeats: true) { [weak self] _ in self?.refresh() }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh() {
        guard !busy else { return }
        busy = true
        let labels = tool.launch.programLabels()
        let work = { [weak self] in
            guard let self else { return }
            var list = System.endpoints()
            let net = System.networkPerProcess()
            let paths = Dictionary(list.map { ($0.pid, System.programPath($0.pid)) }, uniquingKeysWith: { a, _ in a })
            for i in list.indices {
                if let l = paths[list[i].pid].flatMap({ labels[$0] }) { list[i].label = l }
                if let n = net[list[i].pid] { list[i].bytesIn = n.bytesIn; list[i].bytesOut = n.bytesOut }
            }
            let done: () -> Void = { self.busy = false; self.table.update(list); self.rebuild(); self.resolve() }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { queue.async(execute: work) }
    }

    func rebuild() {
        var f = settings.filter
        f.text = filterText
        rows = table.rows(f, names: names)
        version += 1
    }

    /// Reverse DNS off the main thread, one lookup per address, only while names are shown.
    private func resolve() {
        guard settings.resolveNames else { return }
        let want = Set(table.current.values.map(\.remoteAddress)).filter { !$0.isEmpty && $0 != "*" && names[$0] == nil && !pending.contains($0) }
        for a in want.prefix(40) {
            pending.insert(a)
            let work = { [weak self] in
                let n = System.reverseDNS(a)
                let done: () -> Void = { self?.names[a] = n ?? a; self?.pending.remove(a); self?.version += 1 }
                if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
            }
            if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
        }
    }

    func name(_ address: String) -> String { settings.resolveNames ? (names[address] ?? address) : address }

    var selected: [Endpoint] { rows.map(\.0).filter { selection.contains($0.id) } }

    func save() {
        guard let url = System.chooseSaveURL(name: L("Connections") + ".csv", type: .commaSeparatedText) else { return }
        let list = rows.map(\.0)
        let text = url.pathExtension.lowercased() == "txt" ? EndpointExport.text(list, names: settings.resolveNames ? names : [:]) : EndpointExport.csv(list, names: settings.resolveNames ? names : [:])
        try? System.write(Data(text.utf8), to: url)
    }

    func runWhois(_ address: String) {
        whois = (Lf(L("Whois %@"), address), L("Looking up…"))
        let work = { [weak self] in
            let out = System.whois(address)
            let done: () -> Void = { self?.whois = (Lf(L("Whois %@"), address), out.isEmpty ? L("No answer.") : out) }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }
}

struct ConnectionsView: View {
    @ObservedObject var session: ConnSession
    @ObservedObject var tool: DiagTool
    init(session: ConnSession) { self.session = session; tool = session.tool }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { protocols; toggles; search; Spacer(minLength: 4); buttons }
                VStack(alignment: .leading, spacing: 6) { HStack { protocols; Spacer(); buttons }; HStack { toggles; search } }
            }.padding(8)
            Divider()
            DiagTable(data: data, selection: $session.selection, onDoubleClick: { i in
                if session.rows.indices.contains(i) { tool.openProcesses(select: session.rows[i].0.pid) }
            }, menu: { _ in menu() }, onSpace: { session.paused.toggle() })
            .overlay { if session.rows.isEmpty { EmptyState(title: L("No connections"), action: { session.refresh() }) } }
            Divider()
            HStack {
                Text(Lf(L("Endpoints: %d"), session.rows.count))
                Text(Lf(L("Established: %d"), session.rows.filter { $0.0.isEstablished }.count))
                Spacer()
                if session.paused { Text(L("Paused")).foregroundStyle(.orange) }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 4)
        }
        .sheet(isPresented: Binding(get: { session.whois != nil }, set: { if !$0 { session.whois = nil } })) {
            if let w = session.whois { PathsSheet(title: w.title, paths: w.text.components(separatedBy: "\n")) }
        }
    }

    var protocols: some View {
        HStack(spacing: 2) {
            ForEach(Endpoint.Proto.allCases, id: \.self) { p in
                Toggle(p.title, isOn: Binding(get: { session.settings.filter.protocols.contains(p) }, set: { on in session.update { if on { $0.filter.protocols.insert(p) } else { $0.filter.protocols.remove(p) } }; session.rebuild() }))
                    .toggleStyle(.button)
            }
        }
    }
    var toggles: some View {
        HStack(spacing: 8) {
            Toggle(L("Listening and idle"), isOn: Binding(get: { session.settings.filter.showUnconnected }, set: { v in session.update { $0.filter.showUnconnected = v }; session.rebuild() })).toggleStyle(.checkbox)
            Toggle(L("Host names"), isOn: Binding(get: { session.settings.resolveNames }, set: { v in session.update { $0.resolveNames = v }; session.refresh() })).toggleStyle(.checkbox)
        }
    }
    var search: some View { TextField(L("Process, label or host"), text: $session.filterText).textFieldStyle(.roundedBorder).frame(minWidth: 140, maxWidth: 240) }
    var buttons: some View {
        HStack(spacing: 4) {
            Button { session.paused.toggle() } label: { Image(systemName: session.paused ? "play.fill" : "pause.fill") }.help(L("Pause (Space)"))
            Button { session.refresh() } label: { Image(systemName: "arrow.clockwise") }.keyboardShortcut("r").help(L("Refresh (⌘R)"))
            Button { session.save() } label: { Image(systemName: "square.and.arrow.down") }.keyboardShortcut("s").help(L("Save the list"))
        }
    }

    var data: DiagTableData {
        let rows = session.rows
        let s = session
        let cols: [DiagColumn] = [DiagColumn(id: "process", title: L("Process"), width: 170), DiagColumn(id: "pid", title: L("PID"), width: 60, numeric: true),
                                  DiagColumn(id: "proto", title: L("Protocol"), width: 70), DiagColumn(id: "local", title: L("Local Address"), width: 170), DiagColumn(id: "lport", title: L("Local Port"), width: 80, numeric: true),
                                  DiagColumn(id: "remote", title: L("Remote Address"), width: 200), DiagColumn(id: "rport", title: L("Remote Port"), width: 80, numeric: true),
                                  DiagColumn(id: "state", title: L("State"), width: 100), DiagColumn(id: "sent", title: L("Sent (process)"), width: 100, numeric: true),
                                  DiagColumn(id: "recv", title: L("Received (process)"), width: 110, numeric: true), DiagColumn(id: "opened", title: L("Opened"), width: 130), DiagColumn(id: "label", title: L("Label"), width: 200)]
        return DiagTableData(columns: cols, count: rows.count, version: session.version, rowID: { rows[$0].0.id },
                             text: { i, c in
                                 let e = rows[i].0
                                 switch c {
                                 case "process": return e.process; case "pid": return String(e.pid); case "proto": return e.proto.title
                                 case "local": return e.localAddress; case "lport": return String(e.localPort)
                                 case "remote": return e.remotePort == 0 ? "" : s.name(e.remoteAddress); case "rport": return e.remotePort == 0 ? "" : String(e.remotePort)
                                 case "state": return e.state; case "sent": return e.bytesOut.map(DiagFormat.bytes) ?? ""; case "recv": return e.bytesIn.map(DiagFormat.bytes) ?? ""
                                 case "opened": return e.opened.map { DiagFormat.dateTime($0) } ?? ""; default: return e.label
                                 }
                             },
                             background: { i in
                                 switch rows[i].1 { case .new: return NSColor.systemGreen.withAlphaComponent(0.3); case .changed: return NSColor.systemYellow.withAlphaComponent(0.35); case .removed: return NSColor.systemRed.withAlphaComponent(0.3); case .none: return nil }
                             })
    }

    func menu() -> NSMenu {
        guard let e = session.selected.first else { return NSMenu() }
        var items: [(String, () -> Void)?] = [(L("Show Process"), { tool.openProcesses(select: e.pid) }), (L("End Process…"), { tool.processes.start(); tool.processes.end([e.pid]) })]
        if e.remotePort != 0 { items += [nil, (L("Whois Remote Address"), { session.runWhois(e.remoteAddress) })] }
        items += [nil, (L("Copy"), { System.copy(EndpointExport.text(session.selected, names: session.settings.resolveNames ? session.names : [:])) })]
        return menuOf(items)
    }
}

extension System {
    static var stubDNS: [String: String] = [:]
    static func reverseDNS(_ address: String) -> String? {
        if selfTest { return stubDNS[address] }
        var hints = addrinfo(ai_flags: AI_NUMERICHOST, ai_family: AF_UNSPEC, ai_socktype: 0, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(address, nil, &hints, &res) == 0, let r = res else { return nil }
        defer { freeaddrinfo(res) }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(r.pointee.ai_addr, r.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD) == 0 else { return nil }
        return String(cString: host)
    }

    static func whois(_ address: String) -> String {
        if selfTest { record("whois \(address)"); return "stub whois" }
        return diagOutput("/usr/bin/whois", [address])
    }
}
