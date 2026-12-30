import Foundation

// What the scanner does with its results: the view filter (never deletes rows), search, go-to, selection,
// columns, export and loading, saved devices with comments that follow the MAC address, saved targets, "Open with"
// commands, MAC vendors and Wake-on-LAN packets.

/// Which rows the table shows. A view only: switching it never removes rows from the results.
public enum DisplayFilter: String, Codable, CaseIterable, Sendable {
    case all, alive, openPorts
    public var title: String {
        switch self {
        case .all: return L("All addresses")
        case .alive: return L("Alive only")
        case .openPorts: return L("With open ports")
        }
    }
    public func shows(_ r: HostResult) -> Bool {
        switch self {
        case .all: return true
        case .alive: return r.status == .alive
        case .openPorts: return r.hasOpenPorts
        }
    }
}

public enum ScanColumn: String, Codable, CaseIterable, Sendable {
    case status, address, name, ping, ports, mac, vendor, comment, detection, ttl, loss, filtered, web, services, date, netbios, workgroup, user, os, http
    public var title: String {
        switch self {
        case .status: return L("Status")
        case .address: return L("Address")
        case .name: return L("Name")
        case .ping: return L("Ping")
        case .ports: return L("Open ports")
        case .mac: return L("MAC address")
        case .vendor: return L("Manufacturer")
        case .comment: return L("Comment")
        case .detection: return L("Found by")
        case .ttl: return L("TTL")
        case .loss: return L("Packet loss")
        case .filtered: return L("Filtered ports")
        case .web: return L("Web server")
        case .services: return L("Services")
        case .date: return L("Scanned")
        case .netbios: return L("NetBIOS name")
        case .workgroup: return L("Workgroup")
        case .user: return L("Signed-in user")
        case .os: return L("System (guess)")
        case .http: return L("HTTP probe")
        }
    }
    /// What the column shows, for the column chooser's "About".
    public var about: String {
        switch self {
        case .status: return L("Alive, no answer or unknown (see the legend).")
        case .address: return L("The device's IP address.")
        case .name: return L("The name its address resolves to (reverse DNS), or the name you gave it.")
        case .ping: return L("Average ping time in milliseconds.")
        case .ports: return L("TCP ports that accepted a connection.")
        case .mac: return L("The hardware address from this Mac's ARP cache (devices on your own network only).")
        case .vendor: return L("The maker of the network card, from the MAC address. Private (random) addresses have none.")
        case .comment: return L("Your note. It follows the device by its MAC address when known.")
        case .detection: return L("How the device was found: ping, a port, or ARP.")
        case .ttl: return L("Time to live of the ping reply (hints at the operating system).")
        case .loss: return L("Share of pings that got no answer.")
        case .filtered: return L("Ports that neither accepted nor refused (a firewall drops them).")
        case .web: return L("What the web server says it is.")
        case .services: return L("Shared folders, printers, web, FTP, SSH, remote desktop or screen sharing found.")
        case .date: return L("When the address was scanned.")
        case .netbios: return L("The name the device gives for Windows file sharing (NetBIOS).")
        case .workgroup: return L("The Windows workgroup or domain the device belongs to (NetBIOS).")
        case .user: return L("A user the device says is signed in (older Windows versions announce it over NetBIOS).")
        case .os: return L("A guess from the ping reply's time to live: about 64 for macOS, Linux, iOS and Android, 128 for Windows, 255 for routers and printers.")
        case .http: return L("What the HTTP probe found: the page title, or the text your pattern matches (Settings › Scanner).")
        }
    }
    public var numeric: Bool { [.ping, .ttl, .loss].contains(self) }
    public var width: Double {
        switch self {
        case .status: return 80
        case .address: return 120
        case .name: return 170
        case .ping, .ttl, .loss: return 64
        case .ports, .filtered: return 120
        case .mac: return 130
        case .vendor: return 140
        case .comment: return 160
        case .detection: return 120
        case .web, .services: return 150
        case .date: return 130
        case .netbios, .workgroup, .user: return 120
        case .os: return 150
        case .http: return 160
        }
    }
    public static let defaults: [ScanColumn] = [.status, .address, .ping, .name, .ports, .mac, .vendor, .comment]
}

/// Labels for values that don't apply ("not available") and checks that didn't run ("not scanned").
public struct ScanLabels: Codable, Equatable, Sendable {
    public var notAvailable = "–"
    public var notScanned = "[not scanned]"
    public init() {}
}

public enum ScanText {
    public static func cell(_ r: HostResult, _ c: ScanColumn, labels: ScanLabels, comment: String, macSeparator: String = ":", date: (Date) -> String = { ISO8601DateFormatter().string(from: $0) }) -> String {
        switch c {
        case .status: return r.status.title
        case .address: return r.address
        case .name: return r.name.isEmpty ? (r.status == .alive ? L("Unnamed device") : labels.notAvailable) : r.name
        case .ping: return r.pingMs.map { Lf(L("%.0f ms"), $0) } ?? labels.notAvailable
        case .ports: return r.portsScanned || !r.openPorts.isEmpty ? (r.openPorts.isEmpty ? labels.notAvailable : PortList.text(r.openPorts)) : labels.notScanned
        case .mac: return r.mac.isEmpty ? labels.notAvailable : MACText.formatted(r.mac, separator: macSeparator)
        case .vendor: return r.vendor.isEmpty ? labels.notAvailable : r.vendor
        case .comment: return comment
        case .detection: return r.detection.title
        case .ttl: return r.ttl.map(String.init) ?? labels.notAvailable
        case .loss: return r.loss.map { String(format: "%.0f %%", $0) } ?? labels.notAvailable
        case .filtered: return r.portsScanned ? (r.filteredPorts.isEmpty ? labels.notAvailable : PortList.text(r.filteredPorts)) : labels.notScanned
        case .web: return r.webServer.isEmpty ? labels.notAvailable : r.webServer
        case .services: return r.services.isEmpty ? labels.notAvailable : r.services.map(\.kind.title).joined(separator: ", ")
        case .date: return r.date.map(date) ?? labels.notAvailable
        case .netbios: return r.netbios.map { $0.name.isEmpty ? labels.notAvailable : $0.name } ?? labels.notAvailable
        case .workgroup: return r.netbios.map { $0.group.isEmpty ? labels.notAvailable : $0.group } ?? labels.notAvailable
        case .user: return r.netbios.map { $0.user.isEmpty ? labels.notAvailable : $0.user } ?? labels.notAvailable
        case .os: let t = OSGuess.text(ttl: r.ttl, vendor: r.vendor, netbios: r.netbios, ports: r.openPorts); return t.isEmpty ? labels.notAvailable : t
        case .http: return r.http.map { $0.isEmpty ? labels.notAvailable : $0 } ?? labels.notScanned
        }
    }

    /// Every detail of a device, for the details pane and Copy details.
    public static func details(_ r: HostResult, comment: String, labels: ScanLabels) -> [(String, String)] {
        var out: [(String, String)] = [(L("Name"), cell(r, .name, labels: labels, comment: comment)), (L("Status"), r.status.title), (L("Found by"), r.detection.title),
                                       (L("Address"), r.address), (L("MAC address"), r.mac), (L("Manufacturer"), r.vendor)]
        if let p = r.pingMs { out.append((L("Ping"), Lf(L("%.1f ms"), p))) }
        if let t = r.ttl { out.append((L("TTL"), String(t))) }
        if let l = r.loss { out.append((L("Packet loss"), String(format: "%.0f %%", l))) }
        if r.portsScanned { out.append((L("Open ports"), r.openPorts.isEmpty ? L("None") : PortList.text(r.openPorts))) }
        if !r.filteredPorts.isEmpty { out.append((L("Filtered ports"), PortList.text(r.filteredPorts))) }
        if !r.webServer.isEmpty { out.append((L("Web server"), r.webServer)) }
        if let h = r.http, !h.isEmpty { out.append((L("HTTP probe"), h)) }
        let os = OSGuess.text(ttl: r.ttl, vendor: r.vendor, netbios: r.netbios, ports: r.openPorts)
        if !os.isEmpty { out.append((L("System (guess)"), os)) }
        if let n = r.netbios {
            out.append((L("NetBIOS name"), n.name)); out.append((L("Workgroup"), n.group)); out.append((L("Signed-in user"), n.user))
        }
        for s in r.services { out.append((s.kind.title, s.kind.url(host: r.address, port: s.port))) }
        if let d = r.date { out.append((L("Scanned"), DateFormatter.localizedString(from: d, dateStyle: .medium, timeStyle: .medium))) }
        out.append((L("Comment"), comment))
        return out.filter { !$0.1.isEmpty }
    }
}

/// Moving through and picking results.
public enum ScanPicking {
    public enum Kind: String, CaseIterable, Sendable {
        case alive, dead, withPorts, withoutPorts
        public var title: String {
            switch self {
            case .alive: return L("Alive")
            case .dead: return L("No answer")
            case .withPorts: return L("With open ports")
            case .withoutPorts: return L("Without open ports")
            }
        }
        public func matches(_ r: HostResult) -> Bool {
            switch self {
            case .alive: return r.status == .alive
            case .dead: return r.status == .dead
            case .withPorts: return r.hasOpenPorts
            case .withoutPorts: return r.status == .alive && !r.hasOpenPorts
            }
        }
    }

    /// The visible rows: the view filter, then the search text in any shown column.
    public static func visible(_ results: [HostResult], filter: DisplayFilter, search: String, text: (HostResult) -> String) -> [HostResult] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return results.filter { filter.shows($0) && (q.isEmpty || text($0).localizedCaseInsensitiveContains(q)) }
    }

    /// The next (or previous) row of a kind after `index`, wrapping round.
    public static func next(_ rows: [HostResult], after index: Int?, kind: Kind, forward: Bool) -> Int? {
        guard !rows.isEmpty else { return nil }
        let n = rows.count
        let start = index ?? (forward ? -1 : n)
        for step in 1...n {
            let i = ((start + (forward ? step : -step)) % n + n) % n
            if kind.matches(rows[i]) { return i }
        }
        return nil
    }

    /// Find text with wrap-around (any column).
    public static func find(_ rows: [HostResult], text q: String, after index: Int?, cell: (HostResult) -> String) -> Int? {
        guard !rows.isEmpty, !q.isEmpty else { return nil }
        let n = rows.count
        let start = index ?? -1
        for step in 1...n {
            let i = (start + step) % n
            if cell(rows[i]).localizedCaseInsensitiveContains(q) { return i }
        }
        return nil
    }

    public static func select(_ rows: [HostResult], _ kind: Kind) -> Set<String> { Set(rows.filter(kind.matches).map(\.id)) }
    public static func invert(_ rows: [HostResult], _ selection: Set<String>) -> Set<String> { Set(rows.map(\.id)).subtracting(selection) }
}

/// The end of a scan.
public struct ScanSummary: Equatable, Sendable {
    public var completed: Bool
    public var seconds: Double
    public var scanned: Int
    public var alive: Int
    public var withPorts: Int
    public init(completed: Bool, seconds: Double, scanned: Int, alive: Int, withPorts: Int) {
        self.completed = completed; self.seconds = seconds; self.scanned = scanned; self.alive = alive; self.withPorts = withPorts
    }
    public var perHost: Double { scanned == 0 ? 0 : seconds / Double(scanned) }
    public var lines: [(String, String)] {
        [(L("Scan"), completed ? L("Completed") : L("Stopped before the end")),
         (L("Total time"), Lf(L("%.1f s"), seconds)),
         (L("Average per address"), Lf(L("%.3f s"), perHost)),
         (L("Addresses scanned"), String(scanned)),
         (L("Alive"), String(alive)),
         (L("With open ports"), String(withPorts))]
    }
}

// MARK: Export and loading

public enum ScanExport {
    public enum Format: String, CaseIterable, Sendable {
        case csv, txt, html, xml, sql, lst
        public var title: String {
            switch self {
            case .csv: return L("CSV (spreadsheet)")
            case .txt: return L("Text (can be loaded again)")
            case .html: return L("Web page")
            case .xml: return L("XML")
            case .sql: return L("SQL")
            case .lst: return L("Address:port list")
            }
        }
    }

    public enum ExportError: Error, LocalizedError, Equatable {
        case noResults, unknownType, notEnoughData
        public var errorDescription: String? {
            switch self {
            case .noResults: return L("There are no scan results yet. Run a scan first.")
            case .unknownType: return L("Unknown file type. End the file name with .csv, .txt, .html, .xml, .sql or .lst.")
            case .notEnoughData: return L("An address:port list needs open ports: scan with ports first.")
            }
        }
    }

    public static func format(forFileName n: String) -> Format? { Format(rawValue: (n as NSString).pathExtension.lowercased()) ?? ((n as NSString).pathExtension.lowercased() == "htm" ? .html : nil) }

    public static let textHeader = "# Network scan results"

    public static func render(_ rows: [HostResult], format: Format, columns: [ScanColumn], target: String, date: Date, separator: String = ",", labels: ScanLabels = ScanLabels(), comment: (HostResult) -> String) throws -> String {
        guard !rows.isEmpty else { throw ExportError.noResults }
        let df = ISO8601DateFormatter()
        func cell(_ r: HostResult, _ c: ScanColumn) -> String { ScanText.cell(r, c, labels: labels, comment: comment(r), date: { df.string(from: $0) }) }
        switch format {
        case .csv:
            let sep = separator.isEmpty ? "," : separator
            func q(_ s: String) -> String { s.contains(sep) || s.contains("\"") || s.contains("\n") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
            return ([columns.map { q($0.title) }.joined(separator: sep)] + rows.map { r in columns.map { q(cell(r, $0)) }.joined(separator: sep) }).joined(separator: "\n") + "\n"
        case .txt:
            var out = [textHeader, "# Scanned: \(target)", "# Date: \(df.string(from: date))", textColumns.joined(separator: "\t")]
            for r in rows {
                let ping: String = r.pingMs.map { String(format: "%.1f", $0) } ?? ""
                let ttl: String = r.ttl.map { String($0) } ?? ""
                let loss: String = r.loss.map { String(format: "%.0f", $0) } ?? ""
                let ports: String = r.portsScanned ? PortList.text(r.openPorts) : "-"
                let services: String = r.services.map { "\($0.kind.rawValue):\($0.port)" }.joined(separator: " ")
                var f: [String] = [r.address, r.status.rawValue, r.detection.rawValue, r.name, r.mac, r.vendor]
                f += [ping, ttl, loss, ports, PortList.text(r.filteredPorts), r.webServer, services, comment(r)]
                out.append(f.map { $0.replacingOccurrences(of: "\t", with: " ") }.joined(separator: "\t"))
            }
            return out.joined(separator: "\n") + "\n"
        case .html:
            func e(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
            var h = "<!doctype html>\n<html><head><meta charset=\"utf-8\"><title>\(e(target))</title><style>body{font:13px -apple-system,sans-serif}table{border-collapse:collapse}td,th{border:1px solid #ccc;padding:3px 6px;text-align:left}</style></head><body>\n"
            h += "<h1>\(e(target))</h1><p>\(e(df.string(from: date)))</p>\n<table><tr>" + columns.map { "<th>\(e($0.title))</th>" }.joined() + "</tr>\n"
            for r in rows { h += "<tr>" + columns.map { "<td>\(e(cell(r, $0)))</td>" }.joined() + "</tr>\n" }
            return h + "</table></body></html>\n"
        case .xml:
            func e(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
            var x = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<scan target=\"\(e(target))\" date=\"\(df.string(from: date))\">\n"
            for r in rows {
                x += "  <host address=\"\(e(r.address))\" status=\"\(r.status.rawValue)\">\n"
                for c in columns where c != .address && c != .status { x += "    <\(c.rawValue)>\(e(cell(r, c)))</\(c.rawValue)>\n" }
                x += "  </host>\n"
            }
            return x + "</scan>\n"
        case .sql:
            func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
            var s = "CREATE TABLE IF NOT EXISTS scan (" + columns.map { "\($0.rawValue) TEXT" }.joined(separator: ", ") + ");\n"
            for r in rows { s += "INSERT INTO scan (" + columns.map(\.rawValue).joined(separator: ", ") + ") VALUES (" + columns.map { q(cell(r, $0)) }.joined(separator: ", ") + ");\n" }
            return s
        case .lst:
            let lines = rows.flatMap { r in r.openPorts.map { "\(r.address):\($0)" } }
            guard rows.contains(where: \.portsScanned), !lines.isEmpty else { throw ExportError.notEnoughData }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    static let textColumns = ["Address", "Status", "Found by", "Name", "MAC", "Manufacturer", "Ping", "TTL", "Loss", "Ports", "Filtered", "Web server", "Services", "Comment"]

    public struct LoadError: Error, LocalizedError, Equatable {
        public var line: Int
        public var reason: String
        public var errorDescription: String? { line == 0 ? reason : Lf(L("Line %d: %@"), line, reason) }
    }

    /// Reads this app's own text export back (results and the scanned range, so a scan can resume after it).
    public static func load(_ text: String) throws -> (target: String, results: [HostResult]) {
        let lines = text.components(separatedBy: .newlines)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == textHeader else {
            throw LoadError(line: 0, reason: L("These aren't scan results saved by this app (save them as Text first)."))
        }
        var target = ""
        var out: [HostResult] = []
        let df = ISO8601DateFormatter()
        var date: Date?
        for (i, raw) in lines.enumerated().dropFirst() {
            if raw.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            if raw.hasPrefix("# Scanned: ") { target = String(raw.dropFirst(11)); continue }
            if raw.hasPrefix("# Date: ") { date = df.date(from: String(raw.dropFirst(8))); continue }
            if raw.hasPrefix("#") || raw == textColumns.joined(separator: "\t") { continue }
            let f = raw.components(separatedBy: "\t")
            guard f.count >= 13 else { throw LoadError(line: i + 1, reason: L("too few fields.")) }
            guard IPText.isValid(f[0]) else { throw LoadError(line: i + 1, reason: Lf(L("“%@” isn't an address."), f[0])) }
            var r = HostResult(address: f[0])
            r.status = HostStatus(rawValue: f[1]) ?? .unknown
            r.detection = Detection(rawValue: f[2]) ?? .none
            r.name = f[3]; r.mac = f[4]; r.vendor = f[5]
            r.pingMs = Double(f[6]); r.ttl = Int(f[7]); r.loss = Double(f[8])
            r.portsScanned = f[9] != "-"
            r.openPorts = r.portsScanned ? ((try? PortList.parse(f[9])) ?? []) : []
            r.filteredPorts = (try? PortList.parse(f[10])) ?? []
            r.webServer = f[11]
            r.services = f[12].split(separator: " ").compactMap { s in
                let p = s.split(separator: ":"); guard p.count == 2, let k = ServiceKind(rawValue: String(p[0])), let n = Int(p[1]) else { return nil }
                return ServiceFound(k, n)
            }
            r.date = date
            out.append(r)
        }
        return (target, out)
    }

    /// Where a loaded scan carries on: the address after the last one in it, up to the end of the saved range.
    public static func resumeTarget(_ target: String, results: [HostResult]) -> String? {
        guard let t = try? AddressRanges.parse(target, resolve: { _ in nil }), let end = t.lastV4 else { return nil }
        guard let last = results.compactMap({ IPText.v4($0.address) }).max(), last < end else { return nil }
        return "\(IPText.v4String(last + 1))-\(IPText.v4String(end))"
    }
}

// MARK: Devices, comments, targets

public enum MACText {
    /// "aa-bb-cc-dd-ee-ff", "a:b:c:d:e:f" or "aabbccddeeff" → "AA:BB:CC:DD:EE:FF".
    public static func normalized(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        var parts = t.split(whereSeparator: { $0 == ":" || $0 == "-" || $0 == "." }).map(String.init)
        if parts.count == 1, t.count == 12 { parts = stride(from: 0, to: 12, by: 2).map { String(Array(t)[$0..<$0 + 2]) } }
        guard parts.count == 6 else { return nil }
        var out: [String] = []
        for p in parts {
            guard (1...2).contains(p.count), let v = UInt8(p, radix: 16) else { return nil }
            out.append(String(format: "%02X", v))
        }
        let joined = out.joined(separator: ":")
        return joined == "FF:FF:FF:FF:FF:FF" || joined == "00:00:00:00:00:00" ? nil : joined
    }
    public static func formatted(_ mac: String, separator: String) -> String { separator == ":" ? mac : mac.replacingOccurrences(of: ":", with: separator) }
    /// Randomised ("private") addresses set the locally administered bit and have no maker.
    public static func isPrivate(_ mac: String) -> Bool {
        guard let first = mac.split(separator: ":").first, let v = UInt8(first, radix: 16) else { return false }
        return v & 0x02 != 0
    }
    public static func bytes(_ mac: String) -> [UInt8]? {
        guard let n = normalized(mac) else { return nil }
        return n.split(separator: ":").compactMap { UInt8($0, radix: 16) }
    }
}

/// Makers of network cards by the first half of the MAC address: a short list built in, or the IEEE list when the
/// user chooses a copy of it (the "oui.txt" file the IEEE publishes).
public enum MACVendor {
    public static let builtIn: [String: String] = [
        "000393": "Apple", "000A95": "Apple", "0017F2": "Apple", "001EC2": "Apple", "002500": "Apple", "3C0754": "Apple",
        "B827EB": "Raspberry Pi", "DCA632": "Raspberry Pi", "E45F01": "Raspberry Pi", "D83ADD": "Raspberry Pi", "2CCF67": "Raspberry Pi",
        "005056": "VMware", "000C29": "VMware", "000569": "VMware", "001C42": "Parallels", "080027": "VirtualBox", "00163E": "Xen", "00155D": "Microsoft Hyper-V",
        "00000C": "Cisco", "001788": "Philips Lighting", "001132": "Synology", "00089B": "QNAP", "245EBE": "QNAP",
        "000E58": "Sonos", "5CAAFD": "Sonos", "949F3E": "Sonos", "B8E937": "Sonos",
        "00156D": "Ubiquiti", "002722": "Ubiquiti", "24A43C": "Ubiquiti", "44D9E7": "Ubiquiti", "788A20": "Ubiquiti", "F09FC2": "Ubiquiti", "FCECDA": "Ubiquiti",
        "240AC4": "Espressif", "30AEA4": "Espressif", "18B430": "Nest Labs", "B0A737": "Roku", "DC3A5E": "Roku", "00040E": "AVM",
        "008077": "Brother", "000085": "Canon", "000048": "Seiko Epson", "00095B": "Netgear", "00146C": "Netgear", "0009BF": "Nintendo",
        "F4F5D8": "Google", "00E0FC": "Huawei", "0002B3": "Intel",
    ]
    public static var loaded: [String: String] = [:]

    public static func vendor(_ mac: String) -> String {
        guard let n = MACText.normalized(mac) else { return "" }
        if MACText.isPrivate(n) { return L("Private address (no maker)") }
        let key = n.replacingOccurrences(of: ":", with: "").prefix(6).uppercased()
        return loaded[key] ?? builtIn[key] ?? ""
    }

    /// Reads the IEEE list ("XX-XX-XX   (hex)\t\tMaker" lines).
    public static func parseIEEE(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") where line.contains("(hex)") {
            let parts = line.components(separatedBy: "(hex)")
            let key = parts[0].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "-", with: "").uppercased()
            let name = parts.dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if key.count == 6, !name.isEmpty { out[key] = name }
        }
        return out
    }
}

public struct SavedDevice: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var address: String
    public var mac: String
    public init(id: String = UUID().uuidString, name: String, address: String, mac: String) { self.id = id; self.name = name; self.address = address; self.mac = mac }
}

/// Saved devices, comments and names. Comments are kept by MAC address when it's known (else by address), so a
/// device that gets a new address keeps its comment; an empty comment deletes it.
public struct DeviceBook: Codable, Equatable, Sendable {
    public var devices: [SavedDevice] = []
    public var comments: [String: String] = [:]
    public var names: [String: String] = [:]
    public init() {}

    public static func key(mac: String, address: String) -> String { MACText.normalized(mac) ?? address }

    public func comment(for r: HostResult) -> String {
        if let m = MACText.normalized(r.mac), let c = comments[m] { return c }
        return comments[r.address] ?? ""
    }
    public mutating func setComment(_ text: String, for r: HostResult) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = DeviceBook.key(mac: r.mac, address: r.address)
        if k != r.address { comments[r.address] = nil }
        comments[k] = t.isEmpty ? nil : t
    }
    public func customName(for r: HostResult) -> String? { names[DeviceBook.key(mac: r.mac, address: r.address)] ?? names[r.address] }
    public mutating func setName(_ text: String, for r: HostResult) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        names[DeviceBook.key(mac: r.mac, address: r.address)] = t.isEmpty ? nil : t
    }

    public enum DeviceError: Error, LocalizedError, Equatable {
        case badAddress, badMAC, exists
        public var errorDescription: String? {
            switch self {
            case .badAddress: return L("Type a valid IPv4 or IPv6 address.")
            case .badMAC: return L("Type a MAC address like 00:11:22:33:44:55, or leave it empty.")
            case .exists: return L("That device is already saved.")
            }
        }
    }

    @discardableResult
    public mutating func add(name: String, address: String, mac: String) throws -> SavedDevice {
        let a = address.trimmingCharacters(in: .whitespaces)
        guard IPText.isValid(a) else { throw DeviceError.badAddress }
        let m = mac.trimmingCharacters(in: .whitespaces)
        let nm = m.isEmpty ? "" : (MACText.normalized(m) ?? "")
        if !m.isEmpty && nm.isEmpty { throw DeviceError.badMAC }
        if devices.contains(where: { $0.address == a || (!nm.isEmpty && $0.mac == nm) }) { throw DeviceError.exists }
        let d = SavedDevice(name: name.trimmingCharacters(in: .whitespaces), address: a, mac: nm)
        devices.append(d)
        return d
    }

    public mutating func update(_ d: SavedDevice) throws {
        guard IPText.isValid(d.address) else { throw DeviceError.badAddress }
        var n = d
        if !d.mac.isEmpty { guard let m = MACText.normalized(d.mac) else { throw DeviceError.badMAC }; n.mac = m }
        if devices.contains(where: { $0.id != d.id && ($0.address == n.address || (!n.mac.isEmpty && $0.mac == n.mac)) }) { throw DeviceError.exists }
        if let i = devices.firstIndex(where: { $0.id == d.id }) { devices[i] = n }
    }

    /// Forget every stored name, comment and MAC address (the saved devices keep their addresses).
    public mutating func forgetAll() {
        comments = [:]; names = [:]
        for i in devices.indices { devices[i].mac = "" }
    }

    public static func decode(_ d: Data?) -> DeviceBook { d.flatMap { try? JSONDecoder().decode(DeviceBook.self, from: $0) } ?? DeviceBook() }
    public func encoded() -> Data { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; return (try? e.encode(self)) ?? Data() }
}

public struct ScanFavourite: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var target: String
    public init(name: String, target: String) { self.name = name; self.target = target }
    public var id: String { name }
}

public enum Favourites {
    public struct DuplicateName: Error, LocalizedError, Equatable {
        public var errorDescription: String? { L("A saved target with that name already exists.") }
    }
    public static func add(_ list: inout [ScanFavourite], name: String, target: String) throws {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !target.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if list.contains(where: { $0.name.lowercased() == n.lowercased() }) { throw DuplicateName() }
        list.append(ScanFavourite(name: n, target: target))
    }
}

/// A command run for a selected device, with its values filled in.
public struct Opener: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var command: String
    public var folder: String
    public var inTerminal: Bool
    public init(id: String = UUID().uuidString, name: String, command: String, folder: String = "", inTerminal: Bool) {
        self.id = id; self.name = name; self.command = command; self.folder = folder; self.inTerminal = inTerminal
    }
}

public enum Openers {
    public static let defaults: [Opener] = [
        Opener(id: "web", name: L("Web browser"), command: "open http://{address}/", inTerminal: false),
        Opener(id: "secureweb", name: L("Secure web"), command: "open https://{address}/", inTerminal: false),
        Opener(id: "shares", name: L("Shared folders in Finder"), command: "open smb://{address}/", inTerminal: false),
        Opener(id: "screen", name: L("Screen Sharing"), command: "open vnc://{address}", inTerminal: false),
        Opener(id: "ftp", name: L("FTP"), command: "open ftp://{address}/", inTerminal: false),
        Opener(id: "ssh", name: L("SSH"), command: "ssh {address}", inTerminal: true),
        Opener(id: "ping", name: L("Ping"), command: "ping -c 10 {address}", inTerminal: true),
        Opener(id: "trace", name: L("Trace route"), command: "traceroute {address}", inTerminal: true),
        Opener(id: "whois", name: L("Whois"), command: "whois {address}", inTerminal: true),
        Opener(id: "telnet", name: L("Telnet (port 23)"), command: "nc -v {address} 23", inTerminal: true),
        Opener(id: "mail", name: L("E-mail sample"), command: "open mailto:?subject=Device%20{name}", inTerminal: false),
    ]

    public static let tokens = ["address", "name", "mac", "ports", "port", "vendor", "comment"]

    public struct ExpandError: Error, LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// Fills `{address}`, `{name}` (the address when there is none), `{mac}`, `{ports}`, `{port}` (the first open port),
    /// `{vendor}` and `{comment}`, each as one single-quoted shell word.
    public static func expand(_ command: String, _ r: HostResult, comment: String = "") throws -> String {
        var out = ""
        var rest = Substring(command)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else { out += rest[open...]; rest = ""; break }
            let token = String(rest[rest.index(after: open)..<close])
            let value: String
            switch token {
            case "address": value = r.address
            case "name": value = r.name.isEmpty ? r.address : r.name
            case "mac": value = r.mac
            case "ports": value = r.openPorts.map(String.init).joined(separator: ",")
            case "port": value = r.openPorts.first.map(String.init) ?? ""
            case "vendor": value = r.vendor
            case "comment": value = comment
            default: throw ExpandError(message: Lf(L("“{%@}” isn't a value a command can use. Use one of: %@."), token, tokens.map { "{\($0)}" }.joined(separator: ", ")))
            }
            guard !value.isEmpty else { throw ExpandError(message: Lf(L("This device has no value for {%@}."), token)) }
            out += "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }
}

extension Openers {
    /// Why a command can't be saved (no name, no command, or a value it can't fill in).
    public static func problem(_ o: Opener) -> String? {
        if o.name.trimmingCharacters(in: .whitespaces).isEmpty { return L("Type a name.") }
        if o.command.trimmingCharacters(in: .whitespaces).isEmpty { return L("Type a command.") }
        var sample = HostResult(address: "192.0.2.1")
        sample.name = "n"; sample.mac = "00:00:5E:00:53:01"; sample.openPorts = [80]; sample.vendor = "v"
        do { _ = try expand(o.command, sample, comment: "c") } catch { return error.localizedDescription }
        return nil
    }
}

/// The Wake-on-LAN "magic packet": six 0xFF bytes, then the MAC address sixteen times.
public enum WakeOnLAN {
    public static func packet(mac: String) -> Data? {
        guard let b = MACText.bytes(mac), b.count == 6 else { return nil }
        var d = Data(repeating: 0xFF, count: 6)
        for _ in 0..<16 { d.append(contentsOf: b) }
        return d
    }
}

/// The thread-count test: many connections to one known device at once; failures mean too many threads.
public enum ThreadAdvice {
    public static func advise(threads: Int, attempts: Int, failures: Int) -> (ok: Bool, suggested: Int, text: String) {
        guard attempts > 0 else { return (false, threads, L("The test didn't run.")) }
        if failures == 0 { return (true, threads, Lf(L("All %d connections worked: %d threads is fine."), attempts, threads)) }
        let ratio = Double(attempts - failures) / Double(attempts)
        let s = max(1, Int(Double(threads) * ratio * 0.8))
        return (false, s, Lf(L("%d of %d connections failed. Lower the threads to about %d."), failures, attempts, s))
    }
}
