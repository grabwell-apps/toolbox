import AppKit
import ToolboxCore

/// Network Tools from the command line. Reading the hosts file and profiles, scanning and listing DNS servers run in
/// the command-line process; activating a profile, switching DNS (both ask for the password) and opening windows go
/// to the running app.
enum NetworkLocalCLI {
    static func out(_ s: String, _ code: Int32 = 0) -> CLIRunner.Outcome { CLIRunner.Outcome(output: s, code: code) }

    static func folder(domain: String?) -> URL { ZonesLocalCLI.dataFolder(domain: domain).appendingPathComponent("Network Tools") }

    /// nil = send to the running app.
    static func run(_ action: String, _ args: [String], domain: String?) -> CLIRunner.Outcome? {
        let settings = SettingsStore(defaults: CLIRunner.defaults(for: domain)).load("settings.tool.network", default: NetworkSettings())
        switch action {
        case "hosts": return hosts(args, settings: settings)
        case "profiles": return profiles(domain: domain)
        case "scan": return scan(args, settings: settings, domain: domain)
        case "dns":
            switch args.first {
            case "list"?:
                let list = DNSList.sorted(settings.dns.servers)
                return out(list.map { s in
                    let addrs = s.addresses(ipv6: settings.dns.useIPv6).joined(separator: ", ")
                    return "\(s.name)\t\(s.group.title)\t\(addrs)" + (s.retired ? "\t" + L("(closed)") : "")
                }.joined(separator: "\n"))
            case "current"?:
                let services = System.networkServices().filter(\.enabled)
                if services.isEmpty { return out(L("No switched-on network service."), 1) }
                return out(services.map { s in
                    let list = System.dnsServers(s.name)
                    return "\(s.name): " + (list.isEmpty ? L("Automatic (from the router)") : list.joined(separator: ", "))
                }.joined(separator: "\n"))
            case "apply"?: return needsApp()
            default: return out(L("Use: dns list | current | apply <server name>|automatic [--service name]."), 1)
            }
        case "activate", "open": return needsApp()
        default: return nil
        }
    }

    static func needsApp() -> CLIRunner.Outcome? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID).contains { $0.processIdentifier != getpid() }
        if !running && !System.selfTest { return out(Lf(L("%@ isn't running. Open it first."), AppInfo.name), 1) }
        return nil
    }

    // MARK: Hosts

    static func hosts(_ args: [String], settings: NetworkSettings) -> CLIRunner.Outcome {
        var file: String?
        var onlyDuplicates = false, check = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--file", "-f":
                i += 1
                guard i < args.count else { return out(L("--file needs a path."), 1) }
                file = args[i]
            case "--duplicates": onlyDuplicates = true
            case "--check": check = true
            case let a: return out(Lf(L("Unknown option: %@"), a), 1)
            }
            i += 1
        }
        let url = file.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? System.hostsURL
        guard let data = try? Data(contentsOf: url) else { return out(Lf(L("“%@” couldn't be read."), url.path), 1) }
        let text = HostsEncoding.decode(data).text
        let doc = HostsDocument(text: text)
        if check {
            let problems = HostsSyntax.problemLines(text)
            let dups = doc.duplicates(loopbackCounts: settings.hosts.loopbackDuplicates)
            var lines: [String] = problems.map { Lf(L("Line %d: not a valid entry."), $0) }
            if !dups.isEmpty { lines.append(Lf(L("%d entries share a name or an address with another entry."), dups.count)) }
            let long = doc.orderedEntries.filter(\.isLong).count
            if long > 0 { lines.append(Lf(L("%d lines have more than %d names."), long, HostsEntry.namesPerLine)) }
            return lines.isEmpty ? out(L("No problems found.")) : out(lines.joined(separator: "\n"), 2)
        }
        let dups = doc.duplicates(loopbackCounts: settings.hosts.loopbackDuplicates)
        let rows = doc.orderedEntries.filter { !onlyDuplicates || dups.contains($0.id) }
        return out(rows.map { e in
            (e.active ? "on \t" : "off\t") + e.address + "\t" + e.namesText + (e.comment.isEmpty ? "" : "\t# " + e.comment)
        }.joined(separator: "\n"))
    }

    static func profiles(domain: String?) -> CLIRunner.Outcome {
        let url = folder(domain: domain).appendingPathComponent("Hosts").appendingPathComponent(HostsLibrary.fileName)
        let lib = HostsLibrary.decode(try? Data(contentsOf: url))
        if lib.profiles.isEmpty { return out(L("No hosts profiles yet. Open the hosts editor once to create the first one.")) }
        return out(lib.ordered.map { p in
            (lib.activeID == p.id ? "* " : "  ") + p.name + "\t" + p.kind.title + (p.kind == .remote ? "\t" + p.url : "") + (p.isAvailable ? "" : "\t" + L("(not downloaded)"))
        }.joined(separator: "\n"))
    }

    // MARK: Scan

    static func scan(_ args: [String], settings: NetworkSettings, domain: String?) -> CLIRunner.Outcome {
        let r: NetworkCLI.ScanRequest
        do { r = try NetworkCLI.parseScan(args) } catch { return out(error.localizedDescription, 1) }
        var options = settings.scanner.options
        if let p = r.ports { options.ports = p }
        let ports: [Int]
        do { ports = try options.portsToScan(extra: []) } catch { return out(error.localizedDescription, 1) }
        let targets: ScanTargets
        do {
            switch r.source {
            case .range(let t): targets = try AddressRanges.parse(t, resolve: System.resolve)
            case .file(let path):
                guard let text = try? String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8) else { return out(Lf(L("“%@” couldn't be read."), path), 1) }
                targets = try ScanFileSource.extract(text, resolve: System.resolve).targets
            case .random(let base, let prefix, let count):
                guard let b = IPText.v4(base) else { throw RangeError.invalidAddress(base) }
                var t = ScanTargets()
                t.v4 = RandomAddresses.make(base: b, prefix: prefix, count: count, seed: UInt64(Date().timeIntervalSince1970 * 1000)).map { $0...$0 }
                targets = t
            }
        } catch { return out(error.localizedDescription, 1) }
        let local = System.interfaces().compactMap(\.block)
        var addresses = targets.addresses(skip: { options.skipBroadcast && AddressRanges.isNetworkOrBroadcast($0, local: local) })
        if addresses.isEmpty { addresses = targets.addresses() }
        let engine = ScanEngine(prober: System.makeProber(), options: options, ports: ports, extraPorts: targets.extraPorts, local: local, synchronous: System.selfTest)
        var results: [HostResult] = []
        let done = DispatchSemaphore(value: 0)
        engine.onFinish = { list, _ in results = list; done.signal() }
        engine.start(addresses)
        done.wait()
        results.sort { $0.sortKey.lexicographicallyPrecedes($1.sortKey) }
        let book = DeviceBook.decode(try? Data(contentsOf: folder(domain: domain).appendingPathComponent("devices.json")))
        let columns = settings.scanner.columns
        let shown = results.filter { settings.scanner.display.shows($0) }
        if let o = r.output {
            let url = URL(fileURLWithPath: (o as NSString).expandingTildeInPath)
            let format = ScanExport.format(forFileName: url.lastPathComponent) ?? .txt
            do {
                var text = try ScanExport.render(results, format: format, columns: columns, target: targets.description, date: Date(), separator: settings.scanner.csvSeparator, labels: settings.scanner.labels, comment: book.comment(for:))
                if r.append, let old = try? String(contentsOf: url, encoding: .utf8), !old.isEmpty {
                    if format == .csv, let nl = text.firstIndex(of: "\n") { text = String(text[text.index(after: nl)...]) }
                    text = old + (old.hasSuffix("\n") ? "" : "\n") + text
                }
                if System.selfTest { try System.write(Data(text.utf8), to: url) } else { try Data(text.utf8).write(to: url, options: .atomic) }
            } catch { return out(Lf(L("Can't write the file: %@"), error.localizedDescription), 1) }
            if r.quiet { return out(Lf(L("Saved results to %@"), url.path)) }
        }
        let text = (try? ScanExport.render(shown, format: .txt, columns: columns, target: targets.description, date: Date(), labels: settings.scanner.labels, comment: book.comment(for:))) ?? ""
        let alive = results.filter { $0.status == .alive }.count
        return out(text + Lf(L("%d scanned, %d alive."), results.count, alive))
    }
}
