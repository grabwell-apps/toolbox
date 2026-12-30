import Foundation

// Network Tools round B: NetBIOS node status (our own reading of RFC 1002), an operating-system guess from the
// ping TTL, the HTTP probe column, device and ARP watching for the traffic alerts, app changes, DNS server groups
// and reordering, the traffic timeline zoom, and the hosts log.

/// What a Windows-style file sharing name service says about a device (NetBIOS node status, RFC 1002 4.2.17–18).
public struct NetBIOSInfo: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var group: String
    public var user: String
    public var mac: String
    public init(name: String = "", group: String = "", user: String = "", mac: String = "") {
        self.name = name; self.group = group; self.user = user; self.mac = mac
    }
}

public enum NetBIOS {
    public static let port = 137

    /// A node status request for the wildcard name "*" (50 bytes).
    public static func request(id: UInt16) -> Data {
        var b: [UInt8] = [UInt8(id >> 8), UInt8(id & 255), 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        var raw = [UInt8](repeating: 0, count: 16)
        raw[0] = UInt8(ascii: "*")
        b.append(0x20)
        for c in raw { b.append(0x41 + (c >> 4)); b.append(0x41 + (c & 0x0F)) }
        b.append(0x00)
        b += [0x00, 0x21, 0x00, 0x01]
        return Data(b)
    }

    /// Reads a node status answer: the computer name, its workgroup or domain, a signed-in user when the device
    /// announces one, and the hardware address it reports. Nil for anything else.
    public static func parse(_ data: Data, id: UInt16? = nil) -> NetBIOSInfo? {
        let b = [UInt8](data)
        guard b.count >= 12 + 2 + 10 + 1 else { return nil }
        if let id, (UInt16(b[0]) << 8 | UInt16(b[1])) != id { return nil }
        guard b[2] & 0x80 != 0 else { return nil }          // must be a response
        var i = 12
        // The answer's name: labels or a pointer.
        if b[i] & 0xC0 == 0xC0 { i += 2 } else {
            while i < b.count, b[i] != 0 { i += Int(b[i]) + 1 }
            i += 1
        }
        guard i + 10 < b.count else { return nil }
        let type = UInt16(b[i]) << 8 | UInt16(b[i + 1])
        guard type == 0x21 else { return nil }
        i += 10
        let count = Int(b[i]); i += 1
        guard count > 0, i + count * 18 <= b.count else { return nil }
        var info = NetBIOSInfo()
        var uniques: [(String, UInt8)] = []
        for n in 0..<count {
            let o = i + n * 18
            let text = String(decoding: b[o..<o + 15].map { $0 < 0x20 || $0 > 0x7E ? 0x20 : $0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            let suffix = b[o + 15]
            let isGroup = b[o + 16] & 0x80 != 0
            if isGroup {
                if suffix == 0x00, info.group.isEmpty { info.group = text }
            } else {
                uniques.append((text, suffix))
                if suffix == 0x00, info.name.isEmpty { info.name = text }
            }
        }
        if info.name.isEmpty, let f = uniques.first(where: { $0.1 == 0x20 }) { info.name = f.0 }
        if let u = uniques.first(where: { $0.1 == 0x03 && $0.0.caseInsensitiveCompare(info.name) != .orderedSame && !$0.0.isEmpty && !$0.0.hasSuffix("$") }) { info.user = u.0 }
        let s = i + count * 18
        if s + 6 <= b.count {
            let mac = b[s..<s + 6].map { String(format: "%02X", $0) }.joined(separator: ":")
            info.mac = MACText.normalized(mac) ?? ""
        }
        return info.name.isEmpty && info.group.isEmpty ? nil : info
    }

    /// The answer a device would send (for tests and the self-test's stand-in network).
    public static func answer(id: UInt16, names: [(String, UInt8, Bool)], mac: [UInt8] = [0, 0, 0, 0, 0, 0]) -> Data {
        var b: [UInt8] = [UInt8(id >> 8), UInt8(id & 255), 0x84, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]
        b.append(0x20)
        var raw = [UInt8](repeating: 0, count: 16); raw[0] = UInt8(ascii: "*")
        for c in raw { b.append(0x41 + (c >> 4)); b.append(0x41 + (c & 0x0F)) }
        b.append(0)
        b += [0x00, 0x21, 0x00, 0x01, 0, 0, 0, 0]
        let rdlen = 1 + names.count * 18 + 46
        b += [UInt8(rdlen >> 8), UInt8(rdlen & 255), UInt8(names.count)]
        for (name, suffix, group) in names {
            var n = Array(name.uppercased().utf8.prefix(15))
            while n.count < 15 { n.append(0x20) }
            b += n + [suffix, group ? 0x84 : 0x04, 0x00]
        }
        b += mac + [UInt8](repeating: 0, count: 40)
        return Data(b)
    }
}

/// A rough operating-system guess from the ping reply's time to live (systems start at 64, 128 or 255).
public enum OSGuess {
    public static func text(ttl: Int?, vendor: String = "", netbios: NetBIOSInfo? = nil, ports: [Int] = []) -> String {
        guard let t = ttl, t > 0 else { return "" }
        if t <= 64 {
            if vendor.hasPrefix("Apple") { return L("macOS or iOS") }
            return L("macOS, Linux, iOS or Android")
        }
        if t <= 128 { return L("Windows") }
        return L("Network device (router, printer…)")
    }
}

/// The HTTP probe column: a request path and a pattern looked for in the answer.
public enum HTTPProbe {
    public static let defaultPath = "/"
    /// The pattern's first group (or the whole match); with no pattern, the page title or the status line.
    public static func match(_ text: String, pattern: String) -> String {
        let p = pattern.trimmingCharacters(in: .whitespaces)
        if p.isEmpty {
            if let r = text.range(of: "<title[^>]*>([^<]*)</title>", options: [.regularExpression, .caseInsensitive]) {
                let inner = text[r].replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                let t = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            }
            return text.components(separatedBy: "\r\n").first?.trimmingCharacters(in: .whitespaces) ?? ""
        }
        guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { return "" }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return "" }
        let r = m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range
        return ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public static func problem(_ pattern: String) -> String? {
        let p = pattern.trimmingCharacters(in: .whitespaces)
        if p.isEmpty { return nil }
        return (try? NSRegularExpression(pattern: p)) == nil ? L("This pattern isn't a valid regular expression.") : nil
    }
}

/// Devices seen in this Mac's ARP cache (no packets are sent): new devices joining and a router whose hardware
/// address changed or is shared with another device (a sign of ARP spoofing).
public enum DeviceWatch {
    public struct Change: Equatable, Sendable {
        public var joined: [(ip: String, mac: String)]
        public var spoofing: [String]
        public static func == (a: Change, b: Change) -> Bool {
            a.joined.map { $0.ip + $0.mac } == b.joined.map { $0.ip + $0.mac } && a.spoofing == b.spoofing
        }
    }

    /// `known`: MAC → last address, updated in place. The first reading (empty `known`) only learns.
    public static func check(_ table: [String: String], known: inout [String: String], router: String?, routerMAC: inout String) -> Change {
        var joined: [(String, String)] = []
        let first = known.isEmpty
        for (ip, mac) in table.sorted(by: { $0.key < $1.key }) {
            if known[mac] == nil, !first { joined.append((ip, mac)) }
            known[mac] = ip
        }
        var spoof: [String] = []
        if let r = router, let mac = table[r] {
            if !routerMAC.isEmpty, routerMAC != mac {
                spoof.append(Lf(L("The router %@ now answers from %@ instead of %@: another device may be pretending to be the router."), r, mac, routerMAC))
            }
            let others = table.filter { $0.key != r && $0.value == mac }.keys.sorted()
            if !others.isEmpty {
                spoof.append(Lf(L("%@ uses the router's hardware address %@: it may be intercepting traffic."), others.joined(separator: ", "), mac))
            }
            if spoof.isEmpty { routerMAC = mac }
        }
        return Change(joined: joined.map { (ip: $0.0, mac: $0.1) }, spoofing: spoof)
    }
}

/// What identifies a program's version on disk: its bundle version and the file's modification time.
public enum AppStamp {
    /// A changed stamp for an app seen before (nil the first time or when unchanged).
    public static func changed(_ app: String, stamp: String, known: inout [String: String]) -> (old: String, new: String)? {
        guard !stamp.isEmpty else { return nil }
        defer { known[app] = stamp }
        guard let old = known[app], old != stamp else { return nil }
        return (old, stamp)
    }
    /// "1.2 (34)|1700000000" → "1.2 (34)".
    public static func version(_ stamp: String) -> String { stamp.components(separatedBy: "|").first ?? "" }
}

/// Alerts that happened while the user was away (screen locked or the Mac asleep).
public enum AwaySummary {
    public static func text(_ alerts: [TrafficAlert], since: Date) -> String? {
        let list = alerts.filter { $0.date >= since && $0.kind != .whileAway }
        guard !list.isEmpty else { return nil }
        var counts: [TrafficAlertKind: Int] = [:]
        for a in list { counts[a.kind, default: 0] += 1 }
        let parts = counts.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key.rawValue < $1.key.rawValue) }.map { "\($0.value) × \($0.key.title.lowercased())" }
        return String(format: list.count == 1 ? L("While you were away: %d alert (%@).") : L("While you were away: %d alerts (%@)."), list.count, parts.joined(separator: "; "))
    }
}

/// The traffic graph's zoom: a part of the chosen range (1× to 20×) and where it sits (0 = oldest, 1 = newest).
public enum TrafficZoom {
    public static let range = 1.0...20.0
    public static func window(_ r: TrafficRange, zoom: Double, position: Double, now: Date) -> ClosedRange<Date> {
        let z = min(max(zoom, range.lowerBound), range.upperBound)
        let span = r.seconds / z
        let start = now.addingTimeInterval(-r.seconds)
        let slack = r.seconds - span
        let from = start.addingTimeInterval(slack * min(max(position, 0), 1))
        return from...from.addingTimeInterval(span)
    }
    public static func filter(_ points: [TrafficPoint], _ w: ClosedRange<Date>) -> [TrafficPoint] {
        points.filter { w.contains($0.t) }
    }
}

/// DNS server groups and moving servers by hand.
public extension DNSServer {
    /// The section a server is listed under: a built-in group, or a group the user added.
    var sectionKey: String { group == .custom ? (groupName.map { "g:" + $0 } ?? DNSGroup.custom.rawValue) : group.rawValue }
}

public extension DNSList {
    static func sectionTitle(_ key: String) -> String {
        if key.hasPrefix("g:") { return String(key.dropFirst(2)) }
        return DNSGroup(rawValue: key)?.title ?? key
    }
    /// Sections in order: the built-in groups, the user's groups, then My servers. Empty user groups show too.
    static func sections(_ list: [DNSServer], userGroups: [String]) -> [String] {
        var keys = [DNSGroup.general, .family, .secure].map(\.rawValue).filter { k in list.contains { $0.sectionKey == k } }
        for g in userGroups { keys.append("g:" + g) }
        for s in list where s.sectionKey.hasPrefix("g:") && !keys.contains(s.sectionKey) { keys.append(s.sectionKey) }
        if list.contains(where: { $0.sectionKey == DNSGroup.custom.rawValue }) { keys.append(DNSGroup.custom.rawValue) }
        return keys
    }
    /// Moves rows within one section (as shown) and keeps every other server where it was.
    static func move(_ all: [DNSServer], section: [String], from: IndexSet, to: Int) -> [DNSServer] {
        var order = section
        let moving = from.sorted().map { order[$0] }
        let before = order.prefix(to).filter { !moving.contains($0) }.count
        order.removeAll { moving.contains($0) }
        order.insert(contentsOf: moving, at: min(before, order.count))
        let slots = all.indices.filter { section.contains(all[$0].id) }
        var out = all
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        for (slot, id) in zip(slots, order) { if let s = byID[id] { out[slot] = s } }
        return out
    }
    /// Removes a user group; its servers move to My servers.
    static func deleteGroup(_ name: String, servers: inout [DNSServer], groups: inout [String]) {
        groups.removeAll { $0 == name }
        for i in servers.indices where servers[i].groupName == name { servers[i].groupName = nil; servers[i].group = .custom }
    }
    static func groupProblem(_ name: String, existing: [String]) -> String? {
        let t = name.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return L("Type a name for the group.") }
        if existing.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) || DNSGroup.allCases.contains(where: { $0.title.caseInsensitiveCompare(t) == .orderedSame }) {
            return Lf(L("There's already a group called “%@”."), t)
        }
        return nil
    }
}

/// One line of the hosts log: "2026-12-26 10:00:00  Activated “Work”".
public enum HostsLog {
    public static let maxBytes = 512 * 1024
    public static func line(_ text: String, at date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date) + "  " + text.replacingOccurrences(of: "\n", with: " ") + "\n"
    }
    /// Keeps the newest half when the log grows past its limit.
    public static func trimmed(_ text: String) -> String {
        guard text.utf8.count > maxBytes else { return text }
        let lines = text.components(separatedBy: "\n")
        return lines.suffix(lines.count / 2).joined(separator: "\n")
    }
}
