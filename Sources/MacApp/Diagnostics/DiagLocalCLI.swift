import AppKit
import ToolboxCore

/// System Diagnostics from the command line: everything but `open` runs in the command-line process itself.
/// `locks --kill` is the only command that changes anything (it ends the processes found, as asked).
enum DiagLocalCLI {
    static func out(_ s: String, _ code: Int32 = 0) -> CLIRunner.Outcome { CLIRunner.Outcome(output: s, code: code) }

    static func run(_ action: String, _ args: [String], domain: String?) -> CLIRunner.Outcome? {
        let settings = SettingsStore(defaults: CLIRunner.defaults(for: domain)).load("settings.tool.system", default: DiagSettings())
        do {
            switch action {
            case "locks": return locks(args)
            case "processes":
                let r = try DiagCLI.parseProcesses(args)
                let t = ProcessTable()
                t.update(System.processList(apps: System.runningApps()), at: Date())
                if !System.selfTest { Thread.sleep(forTimeInterval: 1) }
                t.update(System.processList(apps: System.runningApps()), at: Date().addingTimeInterval(System.selfTest ? 1 : 0))
                let rows = t.rows(ProcQuery(filter: r.mine ? .mine : .all, sort: r.sort, ascending: !r.sort.isNumeric), myUID: getuid())
                let cols: [ProcColumn] = [.pid, .name, .user, .cpu, .memory, .threads, .readBytes, .writeBytes]
                return out(r.csv ? ProcExport.csv(rows, columns: cols) : ProcExport.text(rows, columns: cols))
            case "connections":
                let r = try ConnectionsCLI.parse(args)
                let list = ConnectionsCLI.select(System.endpoints(), r)
                var names: [String: String] = [:]
                if r.resolve { for a in Set(list.map(\.remoteAddress)) where !a.isEmpty && a != "*" { names[a] = System.reverseDNS(a) } }
                return out(r.csv ? EndpointExport.csv(list, names: names) : EndpointExport.text(list, names: names))
            case "launchitems":
                let r = try LaunchCLI.parse(args)
                var st = LaunchSettings()
                st.verifySignatures = r.verify
                var items = LaunchScanner.scan(settings: st, progress: { _ in }, stop: { false }).filter { r.categories.contains($0.category) }
                for i in items.indices {
                    let target = LaunchScanner.target(items[i])
                    guard !target.isEmpty else { continue }
                    if r.verify || r.hideApple { items[i].signature = System.signature(target).info }
                    if r.hashes { items[i].hashes = System.fileHashes(target) }
                }
                if r.hideApple { items = items.filter { !$0.isApple } }
                if r.onlyUnsigned { items = items.filter { $0.signature?.kind.isWarning ?? true } }
                return out(LaunchItemsReport.render(items, format: r.format, utc: r.utc))
            case "drives":
                var save: String?
                var i = 0
                while i < args.count {
                    if args[i] == "--save" { i += 1; guard i < args.count else { return out(L("--save needs a file."), 1) }; save = args[i] }
                    else { return out(Lf(L("Unknown option: %@"), args[i]), 1) }
                    i += 1
                }
                var list = System.drives()
                let sensors = System.sensors()
                for k in list.indices where list[k].temperature == nil { list[k].temperature = DriveParse.temperature(for: list[k], sensors: sensors) }
                let text = DriveReport.text(settings.drives.sort.sorted(list), thresholds: { settings.drives.thresholds(for: $0) }, hideSerial: settings.hideSerials, fahrenheit: settings.fahrenheit,
                                            app: AppInfo.name, version: AppInfo.version, os: ProcessInfo.processInfo.operatingSystemVersionString, date: Date())
                if let save {
                    try System.write(Data(text.utf8), to: URL(fileURLWithPath: (save as NSString).expandingTildeInPath))
                    return out(Lf(L("Written to %@."), save))
                }
                return out(text)
            case "usb":
                let r = try USBCLI.parse(args)
                let state = DiagState.decode(try? Data(contentsOf: dataFolder(domain).appendingPathComponent("System Diagnostics/state.json")))
                let list = USBHistory.merge(current: System.usbDevices(), known: state.usbDevices, now: Date(), firstRun: true).list
                if let q = r.isConnected { return out(USBCLI.isConnected(q, in: list) ? L("Connected.") : L("Not connected."), USBCLI.isConnected(q, in: list) ? 0 : 1) }
                if let serial = r.ejectSerial {
                    guard let d = list.first(where: { $0.connected && $0.serial.caseInsensitiveCompare(serial) == .orderedSame }) else { return out(Lf(L("No connected device has the serial number %@."), serial), 1) }
                    guard !d.volumes.isEmpty else { return out(Lf(L("%@ has no volumes to eject."), d.name), 1) }
                    var failed: [String] = []
                    for v in d.volumes { if case .failure(let e) = System.ejectChecked(v) { failed.append("\(v): \(e.reason)") } }
                    return failed.isEmpty ? out(Lf(L("Ejected %@."), d.name)) : out(failed.joined(separator: "\n"), 1)
                }
                var shown = r.connectedOnly ? list.filter(\.connected) : list
                var sort = USBSort()
                if let c = r.sortBy { sort.keys = [c]; sort.ascending = [true] }
                shown = sort.sorted(shown)
                return out(USBExport.render(shown, columns: settings.usb.columns, format: r.format))
            case "hardware":
                var format = HardwareReport.Format.text
                for a in args {
                    switch a { case "--csv": format = .csv; case "--html": format = .html; case "--xml": format = .xml; default: return out(Lf(L("Unknown option: %@"), a), 1) }
                }
                let summary = System.hardwareSummary().rows(hideSerial: settings.hideSerials)
                return out(HardwareReport.render(summary: summary, tree: [], sensors: settings.sensors.layout.apply(System.sensors()), format: format, fahrenheit: settings.fahrenheit))
            default:
                return nil
            }
        } catch {
            return out(error.localizedDescription, 1)
        }
    }

    static func dataFolder(_ domain: String?) -> URL { ZonesLocalCLI.dataFolder(domain: domain) }

    static func holders(_ paths: [String]) -> [LockHolder] {
        let list = System.processList(apps: System.runningApps())
        return FileLocks.holders(System.holdings(list, libraries: true), selection: paths)
    }

    /// `locks`: list, `--kill` (then rescan and print the survivors; exit 1 if any are left), `--wait` (recheck
    /// every 200 ms until free or the timeout; no timeout waits for ever).
    static func locks(_ args: [String]) -> CLIRunner.Outcome {
        let r: LocksCLI.Request
        do { r = try LocksCLI.parse(args) } catch { return out(error.localizedDescription, 1) }
        if r.help { return out(LocksCLI.usage) }
        if r.version { return out(AppInfo.version) }
        let paths = r.paths.map { ($0 as NSString).expandingTildeInPath }
        if r.wait {
            var lines = [L("Waiting for files to be unlocked...")]
            let start = Date()
            var rounds = 0
            while true {
                let h = holders(paths)
                if h.isEmpty { lines.append(L("Files unlocked.")); return out(lines.joined(separator: "\n")) }
                if let t = r.timeout, Date().timeIntervalSince(start) * 1000 >= Double(t) {
                    lines.append(L("Timed out waiting for files to be unlocked."))
                    return out(lines.joined(separator: "\n"), 1)
                }
                rounds += 1
                if System.selfTest {
                    // The self-test can't wait: it stops after a few rounds as if the time ran out.
                    if rounds > 3 { lines.append(L("Timed out waiting for files to be unlocked.")); return out(lines.joined(separator: "\n"), 1) }
                    continue
                }
                Thread.sleep(forTimeInterval: Double(LocksCLI.recheckMilliseconds) / 1000)
            }
        }
        let found = holders(paths)
        guard r.kill else { return out(LocksCLI.output(found, json: r.json)) }
        var lines: [String] = []
        for h in found {
            let e = System.sendSignal(h.pid, SIGTERM)
            lines.append(e == 0 ? LocksCLI.terminated(h) : LocksCLI.failed(h, reason: ProcSession.reason(e)))
        }
        if !System.selfTest && !found.isEmpty { Thread.sleep(forTimeInterval: 0.5) }
        let left = holders(paths)
        if !left.isEmpty { lines.append(LocksCLI.output(left, json: r.json)) }
        return out(lines.joined(separator: "\n"), left.isEmpty ? 0 : 1)
    }
}
