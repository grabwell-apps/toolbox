import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// One scanner window: what to scan, the scan itself (only when the user presses Start), results kept in full
/// (the display filter only hides rows), saved devices, saved targets, "Open with" commands and exports.
final class ScanSession: ObservableObject {
    unowned let tool: NetworkTool
    let number: Int
    weak var window: NSWindow?

    enum Source: String, CaseIterable { case range, random, file
        var title: String { self == .range ? L("Range") : self == .random ? L("Random") : L("Text file") }
    }
    enum Tab: String { case results, saved }
    enum Phase: Equatable { case idle, scanning, paused, stopping }

    enum Row: Equatable {
        case host(HostResult)
        case service(HostResult, ServiceFound)
        var id: String {
            switch self {
            case .host(let r): return r.address
            case .service(let r, let s): return "\(r.address)|\(s.kind.rawValue)|\(s.port)"
            }
        }
        var result: HostResult { switch self { case .host(let r), .service(let r, _): return r } }
    }

    @Published var source: Source = .range
    @Published var target = ""
    @Published var randomBase = ""
    @Published var randomPrefix = 24
    @Published var randomCount = 50
    @Published var filePath = ""
    @Published var interfaces: [NetInterface] = []
    @Published private(set) var results: [HostResult] = []
    @Published var selection: Set<String> = []
    @Published var search = ""
    @Published var tab: Tab = .results
    @Published private(set) var progress = ScanProgress()
    @Published private(set) var phase: Phase = .idle
    @Published var status = ""
    @Published var statusIsError = false
    @Published var summary: ScanSummary?
    @Published var details: String?
    @Published var showColumns = false
    @Published var favouriteDraft: String?
    @Published var deviceDraft: SavedDevice?
    @Published var commentDraft: (address: String, text: String)?
    @Published var expanded: Set<String> = []
    @Published var favouriteName = ""
    @Published private(set) var version = 0
    @Published var savedSelection: Set<String> = []

    private var engine: ScanEngine?
    private var started = Date()
    private(set) var lastTarget = ""
    private var loadedTarget: String?
    private var lastDeleted: [HostResult] = []
    private var lastProgressPush = Date.distantPast
    private var appendResults = false

    init(tool: NetworkTool, number: Int) {
        self.tool = tool; self.number = number
        prefill()
    }

    var windowName: String { number == 1 ? "net-scanner" : "net-scanner-\(number)" }
    var options: ScanOptions { tool.settings.scanner.options }
    var isScanning: Bool { phase != .idle }
    var title: String {
        let base = favouriteName.isEmpty ? L("Network Scanner") : "\(favouriteName) – " + L("Network Scanner")
        return isScanning ? "\(progress.percent)% - " + base : base
    }

    // MARK: What to scan

    /// The range starts as this Mac's whole subnet on its active interface.
    func prefill() {
        interfaces = System.interfaces().filter { $0.isUp && !$0.address.hasPrefix("127.") }
        if target.isEmpty, let i = NetInterface.preferred(interfaces), let b = i.block { target = AddressRanges.text(b) }
        if randomBase.isEmpty, let i = NetInterface.preferred(interfaces) { randomBase = i.address; randomPrefix = i.prefix }
    }

    func use(_ i: NetInterface) { if let b = i.block { target = AddressRanges.text(b); favouriteName = "" } }

    /// Widens the first address to its x.x.x.0–255 block.
    func widen() {
        guard let first = target.split(whereSeparator: { $0 == "," || $0 == "-" || $0 == "/" }).first, let a = IPText.v4(first.trimmingCharacters(in: .whitespaces)) ?? System.resolve(String(first)).flatMap(IPText.v4) else {
            note(L("Type an address first."), error: true); return
        }
        target = AddressRanges.text(AddressRanges.widen(a))
    }

    func applyMask(_ prefix: Int) {
        guard let first = target.split(whereSeparator: { $0 == "," || $0 == "-" || $0 == "/" }).first, let a = IPText.v4(first.trimmingCharacters(in: .whitespaces)) else { return }
        target = AddressRanges.text(AddressRanges.block(a, prefix: prefix))
    }

    var localBlocks: [ClosedRange<UInt32>] { interfaces.compactMap(\.block) }

    func note(_ s: String, error: Bool = false) { status = s; statusIsError = error }

    /// The addresses of the chosen source (errors are shown, not thrown).
    func buildTargets() -> ScanTargets? {
        do {
            switch source {
            case .range:
                return try AddressRanges.parse(target, resolve: System.resolve)
            case .random:
                guard let base = IPText.v4(randomBase) ?? System.resolve(randomBase).flatMap(IPText.v4) else { throw RangeError.invalidAddress(randomBase) }
                var t = ScanTargets()
                t.v4 = RandomAddresses.make(base: base, prefix: randomPrefix, count: randomCount, seed: UInt64(Date().timeIntervalSince1970 * 1000)).map { $0...$0 }
                return t
            case .file:
                guard !filePath.isEmpty else { note(L("Choose a text file first."), error: true); return nil }
                guard let text = try? String(contentsOfFile: (filePath as NSString).expandingTildeInPath, encoding: .utf8) else {
                    note(Lf(L("“%@” couldn't be read."), (filePath as NSString).lastPathComponent), error: true); return nil
                }
                let r = try ScanFileSource.extract(text, resolve: System.resolve)
                if !r.warnings.isEmpty { note(r.warnings.prefix(3).joined(separator: " ") + (r.warnings.count > 3 ? " …" : "")) }
                return r.targets
            }
        } catch {
            note(error.localizedDescription, error: true)
            return nil
        }
    }

    // MARK: Scanning

    /// Start (or Stop while scanning). Asks before discarding earlier results (a setting).
    func startOrStop() { isScanning ? stopScan(force: phase == .stopping) : start() }

    func start(keepResults: Bool = false) {
        guard !isScanning else { return }
        guard let t = buildTargets() else { return }
        let ports: [Int]
        do { ports = try options.portsToScan(extra: []) } catch {
            note(error.localizedDescription, error: true)
            return
        }
        if !keepResults && !results.isEmpty && tool.settings.scanner.confirmNewScan {
            guard System.ask("network.scan.discard", title: L("Discard the previous results?"), text: L("A new scan starts with an empty list."), buttons: [L("Discard and Scan"), L("Cancel")]) == 0 else { return }
        }
        let local = localBlocks
        var addresses = t.addresses(skip: { a in self.options.skipBroadcast && AddressRanges.isNetworkOrBroadcast(a, local: local) })
        if addresses.isEmpty { addresses = t.addresses() }
        lastTarget = t.description
        run(addresses, ports: ports, extra: t.extraPorts, keep: keepResults)
    }

    private func run(_ addresses: [String], ports: [Int], extra: [String: [Int]], keep: Bool) {
        appendResults = keep
        if !keep { results = []; selection = []; expanded = [] }
        summary = nil
        let e = ScanEngine(prober: System.makeProber(), options: options, ports: ports, extraPorts: extra, local: localBlocks, synchronous: System.selfTest)
        e.onResult = { [weak self] r in Self.onMain { self?.upsert(r) } }
        e.onProgress = { [weak self] p in Self.onMain { self?.pushProgress(p) } }
        e.onFinish = { [weak self] list, aborted in Self.onMain { self?.finish(list, aborted: aborted) } }
        engine = e
        started = Date()
        phase = .scanning
        note(L("Scanning…"))
        e.start(addresses)
    }

    static func onMain(_ f: @escaping () -> Void) { if Thread.isMainThread { f() } else { DispatchQueue.main.async(execute: f) } }

    private func upsert(_ r: HostResult) {
        if let i = results.firstIndex(where: { $0.address == r.address }) { results[i] = r } else { results.append(r) }
        version += 1
    }

    /// The status line and the window title refresh about every 150 ms.
    private func pushProgress(_ p: ScanProgress) {
        let now = Date()
        guard System.selfTest || now.timeIntervalSince(lastProgressPush) > 0.15 || p.done == p.total else { return }
        lastProgressPush = now
        progress = p
        if phase == .scanning { status = p.current.isEmpty ? L("Scanning…") : Lf(L("Scanning %@…"), p.current) }
        window?.title = title
    }

    private func finish(_ list: [HostResult], aborted: Bool) {
        for r in list { if let i = results.firstIndex(where: { $0.address == r.address }) { results[i] = r } else { results.append(r) } }
        results.sort { $0.sortKey.lexicographicallyPrecedes($1.sortKey) }
        if let e = engine { progress = e.currentProgress }
        phase = .idle
        engine = nil
        version += 1
        let s = ScanSummary(completed: !aborted, seconds: Date().timeIntervalSince(started), scanned: list.count, alive: list.filter { $0.status == .alive }.count, withPorts: list.filter(\.hasOpenPorts).count)
        note(aborted ? L("Stopped.") : Lf(L("Done: %d alive of %d."), s.alive, s.scanned))
        if tool.settings.scanner.showSummary { summary = s }
        window?.title = title
    }

    func pause() { engine?.pause(); if phase == .scanning { phase = .paused; note(L("Paused")) } }
    func resume() { engine?.resume(); if phase == .paused { phase = .scanning; note(L("Scanning…")) } }

    /// Stop lets probes in flight finish ("waiting for threads to finish"); force stop doesn't wait.
    func stopScan(force: Bool) {
        guard let e = engine else { return }
        if force { e.forceStop() } else {
            phase = .stopping
            note(L("Stopping, waiting for probes to finish…"))
            e.stop()
        }
    }

    func rescanSelected() {
        let list = results.filter { selection.contains($0.address) }.map(\.address)
        guard !list.isEmpty, !isScanning, let ports = try? options.portsToScan(extra: []) else { return }
        run(list, ports: ports, extra: [:], keep: true)
    }

    func scanSaved() {
        let list = tool.book.devices.map(\.address)
        guard !list.isEmpty else { note(L("There are no saved devices yet."), error: true); return }
        guard let ports = try? options.portsToScan(extra: []) else { return }
        lastTarget = L("Saved devices")
        run(list, ports: ports, extra: [:], keep: false)
    }

    // MARK: Rows

    func comment(_ r: HostResult) -> String { tool.book.comment(for: r) }
    func named(_ r: HostResult) -> HostResult { var x = r; if let n = tool.book.customName(for: r) { x.name = n }; return x }
    func cell(_ r: HostResult, _ c: ScanColumn) -> String {
        ScanText.cell(named(r), c, labels: tool.settings.scanner.labels, comment: comment(r), macSeparator: tool.settings.scanner.macSeparator,
                      date: { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .medium) })
    }
    var columns: [ScanColumn] { tool.settings.scanner.columns.isEmpty ? [.address] : tool.settings.scanner.columns }

    /// Rows shown: the view filter and the search box; never fewer results kept.
    var visible: [HostResult] {
        ScanPicking.visible(results, filter: tool.settings.scanner.display, search: search, text: { r in self.columns.map { self.cell(r, $0) }.joined(separator: " ") })
    }
    var hiddenCount: Int { results.count - visible.count }

    var rows: [Row] {
        visible.flatMap { r -> [Row] in
            [.host(r)] + (expanded.contains(r.address) ? r.services.map { .service(r, $0) } : [])
        }
    }

    var selected: [HostResult] { results.filter { selection.contains($0.address) } }
    var single: HostResult? { selected.count == 1 ? selected.first : nil }

    func toggleExpanded(_ address: String) { if expanded.contains(address) { expanded.remove(address) } else { expanded.insert(address) }; version += 1 }
    func expandAll() { expanded = Set(results.filter { !$0.services.isEmpty }.map(\.address)); version += 1 }
    func collapseAll() { expanded = []; version += 1 }

    func setDisplay(_ f: DisplayFilter) { tool.update { $0.scanner.display = f }; version += 1 }

    /// Delete removes rows at once (only while no scan runs); Undo Delete brings them back.
    func deleteSelected() {
        guard !isScanning, !selection.isEmpty else { return }
        lastDeleted = results.filter { selection.contains($0.address) }
        results.removeAll { selection.contains($0.address) }
        selection = []
        version += 1
        note(Lf(L("%d removed from the list."), lastDeleted.count))
    }
    var canUndoDelete: Bool { !lastDeleted.isEmpty }
    func undoDelete() {
        results += lastDeleted
        results.sort { $0.sortKey.lexicographicallyPrecedes($1.sortKey) }
        lastDeleted = []
        version += 1
    }

    func go(_ kind: ScanPicking.Kind, forward: Bool) {
        let v = visible
        let current = selection.first.flatMap { s in v.firstIndex { $0.address == s } }
        if let i = ScanPicking.next(v, after: current, kind: kind, forward: forward) { selection = [v[i].address] } else { note(Lf(L("No “%@” rows."), kind.title)) }
    }

    func find(_ text: String) {
        let v = visible
        let current = selection.first.flatMap { s in v.firstIndex { $0.address == s } }
        if let i = ScanPicking.find(v, text: text, after: current, cell: { r in self.columns.map { self.cell(r, $0) }.joined(separator: " ") }) { selection = [v[i].address] }
        else { note(L("No items match."), error: true) }
    }

    func select(_ kind: ScanPicking.Kind) { selection = ScanPicking.select(visible, kind) }
    func invertSelection() { selection = ScanPicking.invert(visible, selection) }

    func copyAddresses() { if !selected.isEmpty { System.copy(selected.map(\.address).joined(separator: "\n")) } }
    func copyMACs() { let m = selected.map(\.mac).filter { !$0.isEmpty }; if !m.isEmpty { System.copy(m.joined(separator: "\n")) } }
    func copyDetails() {
        let t = selected.map { r in columns.map { cell(r, $0) }.joined(separator: "\t") }.joined(separator: "\n")
        if !t.isEmpty { System.copy(t) }
    }

    // MARK: Devices, comments, targets

    func setComment(_ address: String, _ text: String) {
        guard let r = results.first(where: { $0.address == address }) ?? tool.book.devices.first(where: { $0.address == address }).map({ d in var x = HostResult(address: d.address); x.mac = d.mac; return x }) else { return }
        tool.book.setComment(text, for: r)
        tool.saveBook()
        commentDraft = nil
        version += 1
    }

    func rename(_ address: String, _ name: String) {
        guard let r = results.first(where: { $0.address == address }) else { return }
        tool.book.setName(name, for: r)
        tool.saveBook()
        version += 1
    }

    func saveSelectedDevices() {
        var added = 0, skipped = 0
        for r in selected {
            do { try tool.book.add(name: named(r).name, address: r.address, mac: r.mac); added += 1 } catch { skipped += 1 }
        }
        tool.saveBook()
        note(skipped == 0 ? Lf(L("%d saved."), added) : Lf(L("%d saved, %d already saved."), added, skipped))
        version += 1
    }

    /// Adds or updates a device typed by hand (address and MAC are checked; duplicates refused).
    func commitDevice(_ d: SavedDevice, isNew: Bool) -> String? {
        do {
            if isNew { try tool.book.add(name: d.name, address: d.address, mac: d.mac) } else { try tool.book.update(d) }
            tool.saveBook()
            deviceDraft = nil
            version += 1
            return nil
        } catch { return error.localizedDescription }
    }

    func deleteSavedDevices(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        guard System.ask("network.scan.delete-devices", title: Lf(L("Delete %d saved devices?"), ids.count), text: L("Their comments stay until you forget them."), buttons: [L("Delete"), L("Cancel")]) == 0 else { return }
        tool.book.devices.removeAll { ids.contains($0.id) }
        tool.saveBook()
        version += 1
    }

    func forgetAll() {
        guard System.ask("network.scan.forget", title: L("Forget all names, comments and MAC addresses?"), text: L("This can't be undone. Saved devices keep their addresses."), buttons: [L("Forget"), L("Cancel")]) == 0 else { return }
        tool.book.forgetAll()
        tool.saveBook()
        version += 1
    }

    /// ⌘D: suggests the current range as the name; a name already used is refused.
    func addFavourite(_ name: String) {
        do {
            var list = tool.settings.scanner.favourites
            try Favourites.add(&list, name: name, target: target)
            tool.update { $0.scanner.favourites = list }
            favouriteName = name.trimmingCharacters(in: .whitespaces)
            favouriteDraft = nil
            window?.title = title
        } catch { note(error.localizedDescription, error: true) }
    }

    /// Choosing a saved target fills it in and starts scanning straight away.
    func useFavourite(_ f: ScanFavourite) {
        guard !isScanning else { return }
        source = .range
        target = f.target
        favouriteName = f.name
        start()
    }

    // MARK: Commands for devices

    /// Runs once per selected row, a tenth of a second apart; values go in single-quoted.
    func runOpener(_ o: Opener, rows: [HostResult]? = nil) {
        let list = rows ?? selected
        guard !list.isEmpty else { return }
        for (i, r) in list.enumerated() {
            let cmd: String
            do { cmd = try Openers.expand(o.command, named(r), comment: comment(r)) } catch { note(error.localizedDescription, error: true); return }
            let go = { o.inTerminal ? System.openInTerminal(cmd, folder: o.folder) : System.runOpener(cmd, folder: o.folder) }
            if System.selfTest || i == 0 { go() } else { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.1, execute: go) }
        }
    }

    func openService(_ r: HostResult, _ s: ServiceFound) {
        guard let u = URL(string: s.kind.url(host: r.address, port: s.port)) else { return }
        System.open(u)
    }

    /// Wake-on-LAN for the selected devices whose MAC is known.
    func wake() {
        let list = selected.filter { !$0.mac.isEmpty }
        guard !list.isEmpty else { note(L("Wake-on-LAN needs a MAC address: select devices found on your own network."), error: true); return }
        for r in list {
            guard let p = WakeOnLAN.packet(mac: r.mac) else { continue }
            let bcast = IPText.v4(r.address).flatMap { a in localBlocks.first { $0.contains(a) } }.map { IPText.v4String($0.upperBound) } ?? "255.255.255.255"
            System.sendWake(p, broadcast: bcast)
        }
        note(Lf(L("Wake-up sent to %d devices."), list.count))
    }

    func addPrinter() {
        if let r = single, r.openPorts.contains(631) { installPrinter(r); return }
        System.openSettingsPane("com.apple.Print-Scan-Settings.extension"); note(L("Add the printer in Printers & Scanners (it lists printers found on the network)."))
    }

    /// Finds a safe thread count: as many connections at once as the thread setting, to one device that answered.
    func testThreads() {
        guard let host = results.first(where: { $0.hasOpenPorts }) else { note(L("Scan first: the test needs a device with an open port."), error: true); return }
        let prober = System.makeProber()
        let n = options.threads, port = host.openPorts[0]
        note(L("Testing…"))
        let work = { [weak self] in
            var failures = 0
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: n) { _ in
                if prober.connect(host.address, port: port, timeoutMs: 2000) != .open { lock.lock(); failures += 1; lock.unlock() }
            }
            let a = ThreadAdvice.advise(threads: n, attempts: n, failures: failures)
            Self.onMain { self?.note(a.text, error: !a.ok) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    // MARK: Files

    /// Export: the format comes from the file name; warns when the scan isn't finished.
    func export(selectedOnly: Bool) {
        let rows = selectedOnly ? selected : results
        if isScanning, System.ask("network.scan.unfinished", title: L("The scan isn't finished"), text: L("Save the results found so far?"), buttons: [L("Save"), L("Cancel")]) != 0 { return }
        guard !rows.isEmpty else { note(ScanExport.ExportError.noResults.localizedDescription, error: true); return }
        guard let url = System.chooseSaveURL(name: L("Scan results") + ".csv", type: nil) else { return }
        guard let f = ScanExport.format(forFileName: url.lastPathComponent) else { note(ScanExport.ExportError.unknownType.localizedDescription, error: true); return }
        do {
            let s = tool.settings.scanner
            let text = try ScanExport.render(rows.map(named), format: f, columns: columns, target: lastTarget, date: Date(), separator: s.csvSeparator, labels: s.labels, comment: comment)
            try System.write(Data(text.utf8), to: url)
            note(Lf(L("Saved to %@."), url.lastPathComponent))
        } catch { note(Lf(L("Can't write the file: %@"), error.localizedDescription), error: true) }
    }

    /// Loads results saved as text; the range comes back so the scan can carry on from its last address.
    func load() {
        guard let url = System.chooseFiles(title: L("Choose saved scan results"), types: [.plainText], folders: false).first else { return }
        do {
            let r = try ScanExport.load((try? String(contentsOf: url, encoding: .utf8)) ?? "")
            results = r.results
            selection = []
            source = .range
            if !r.target.isEmpty { target = r.target; loadedTarget = r.target }
            lastTarget = r.target
            version += 1
            note(Lf(L("Loaded %d results."), r.results.count))
        } catch { note(error.localizedDescription, error: true) }
    }

    var canResume: Bool { loadedTarget.flatMap { ScanExport.resumeTarget($0, results: results) } != nil && !isScanning }
    func resumeLoaded() {
        guard let t = loadedTarget, let next = ScanExport.resumeTarget(t, results: results) else { return }
        target = next
        loadedTarget = nil
        start(keepResults: true)
    }

    func printResults() {
        guard let text = try? ScanExport.render(results.map(named), format: .txt, columns: columns, target: lastTarget, date: Date(), comment: comment) else { note(ScanExport.ExportError.noResults.localizedDescription, error: true); return }
        System.printText(text, title: L("Scan results"))
    }

    func chooseFile() {
        if let u = System.chooseFiles(title: L("Choose a text file with addresses"), types: [.plainText, .commaSeparatedText], folders: false).first { filePath = u.path; source = .file }
    }
}
