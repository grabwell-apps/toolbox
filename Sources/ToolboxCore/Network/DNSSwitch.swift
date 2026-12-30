import Foundation

// The DNS switcher: our own list of public DNS services, the commands that set them (run once per change with an
// administrator prompt), speed tests built from plain DNS queries, ranking, and the list's text format.

public enum DNSGroup: String, Codable, CaseIterable, Sendable {
    case general, family, secure, custom
    public var title: String {
        switch self {
        case .general: return L("General")
        case .family: return L("Family safe")
        case .secure: return L("Secure (blocks known threats)")
        case .custom: return L("My servers")
        }
    }
}

public struct DNSServer: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var group: DNSGroup
    public var v4: [String]
    public var v6: [String]
    /// The service no longer answers (kept so people see why it's gone).
    public var retired = false
    /// A group the user added (only with `group == .custom`).
    public var groupName: String?
    public init(id: String = UUID().uuidString, name: String, group: DNSGroup, v4: [String], v6: [String] = [], retired: Bool = false) {
        self.id = id; self.name = name; self.group = group; self.v4 = v4; self.v6 = v6; self.retired = retired
    }
    public func addresses(ipv6: Bool) -> [String] { ipv6 ? v6 : v4 }
}

public enum DNSList {
    /// Public services that answer anyone, with their published addresses.
    public static let builtIn: [DNSServer] = [
        DNSServer(id: "cloudflare", name: "Cloudflare", group: .general, v4: ["1.1.1.1", "1.0.0.1"], v6: ["2606:4700:4700::1111", "2606:4700:4700::1001"]),
        DNSServer(id: "google", name: "Google Public DNS", group: .general, v4: ["8.8.8.8", "8.8.4.4"], v6: ["2001:4860:4860::8888", "2001:4860:4860::8844"]),
        DNSServer(id: "quad9", name: "Quad9", group: .secure, v4: ["9.9.9.9", "149.112.112.112"], v6: ["2620:fe::fe", "2620:fe::9"]),
        DNSServer(id: "opendns", name: "OpenDNS", group: .general, v4: ["208.67.222.222", "208.67.220.220"], v6: ["2620:119:35::35", "2620:119:53::53"]),
        DNSServer(id: "cloudflare-security", name: "Cloudflare (malware blocking)", group: .secure, v4: ["1.1.1.2", "1.0.0.2"], v6: ["2606:4700:4700::1112", "2606:4700:4700::1002"]),
        DNSServer(id: "adguard", name: "AdGuard DNS", group: .secure, v4: ["94.140.14.14", "94.140.15.15"], v6: ["2a10:50c0::ad1:ff", "2a10:50c0::ad2:ff"]),
        DNSServer(id: "cloudflare-family", name: "Cloudflare for Families", group: .family, v4: ["1.1.1.3", "1.0.0.3"], v6: ["2606:4700:4700::1113", "2606:4700:4700::1003"]),
        DNSServer(id: "opendns-family", name: "OpenDNS FamilyShield", group: .family, v4: ["208.67.222.123", "208.67.220.123"]),
        DNSServer(id: "adguard-family", name: "AdGuard DNS Family", group: .family, v4: ["94.140.14.15", "94.140.15.16"], v6: ["2a10:50c0::bad1:ff", "2a10:50c0::bad2:ff"]),
        DNSServer(id: "cleanbrowsing-family", name: "CleanBrowsing Family", group: .family, v4: ["185.228.168.168", "185.228.169.168"]),
        DNSServer(id: "norton", name: "Norton ConnectSafe (closed in 2018)", group: .secure, v4: ["199.85.126.10", "199.85.127.10"], retired: true),
    ]

    public static func problem(_ address: String, ipv6: Bool) -> String? {
        let t = address.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return L("Type a server address.") }
        let f = IPText.family(t)
        if ipv6 { return f == .v6 ? nil : Lf(L("“%@” isn't a valid IPv6 address."), t) }
        return f == .v4 ? nil : Lf(L("“%@” isn't a valid IPv4 address."), t)
    }

    /// Text export: one server per line, "name<TAB>group<TAB>IPv4 servers<TAB>IPv6 servers" (servers comma-separated).
    public static func export(_ list: [DNSServer]) -> String {
        list.map { "\($0.name)\t\($0.groupName ?? $0.group.rawValue)\t\($0.v4.joined(separator: ","))\t\($0.v6.joined(separator: ","))" }.joined(separator: "\n") + "\n"
    }

    public struct ImportError: Error, LocalizedError, Equatable {
        public var line: Int
        public var reason: String
        public var errorDescription: String? { Lf(L("Line %d: %@"), line, reason) }
    }

    public static func parse(_ text: String) throws -> [DNSServer] {
        var out: [DNSServer] = []
        for (n, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let f = line.components(separatedBy: "\t")
            guard f.count >= 3, !f[0].isEmpty else { throw ImportError(line: n + 1, reason: L("expected a name, a group and servers separated by tabs.")) }
            let v4 = f[2].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let v6 = f.count > 3 ? f[3].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } : []
            for a in v4 where IPText.family(a) != .v4 { throw ImportError(line: n + 1, reason: Lf(L("“%@” isn't a valid IPv4 address."), a)) }
            for a in v6 where IPText.family(a) != .v6 { throw ImportError(line: n + 1, reason: Lf(L("“%@” isn't a valid IPv6 address."), a)) }
            guard !v4.isEmpty || !v6.isEmpty else { throw ImportError(line: n + 1, reason: L("no servers.")) }
            var s = DNSServer(name: f[0], group: DNSGroup(rawValue: f[1]) ?? .custom, v4: Array(v4.prefix(2)), v6: Array(v6.prefix(2)))
            let g = f[1].trimmingCharacters(in: .whitespaces)
            if DNSGroup(rawValue: g) == nil, !g.isEmpty { s.groupName = g }
            out.append(s)
        }
        return out
    }

    public static func sorted(_ list: [DNSServer]) -> [DNSServer] {
        list.sorted { ($0.group == .custom ? 1 : 0, $0.name.lowercased()) < ($1.group == .custom ? 1 : 0, $1.name.lowercased()) }
    }
}

/// What to set: the router's servers (automatic), a saved backup, a server from the list, or typed servers.
public enum DNSChoice: Equatable, Sendable {
    case automatic
    case servers([String])
}

public enum DNSCommands {
    static func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    public static let flush = "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder"

    /// One shell command for one change (so one password prompt): set the servers of each chosen network service,
    /// add the router as a last fallback when asked, and flush the cache when asked.
    public static func set(_ choice: DNSChoice, services: [String], router: String?, flush doFlush: Bool) -> String {
        var parts: [String] = []
        for s in services {
            switch choice {
            case .automatic: parts.append("/usr/sbin/networksetup -setdnsservers \(q(s)) Empty")
            case .servers(let list):
                var l = list
                if let r = router, IPText.family(r) == .v4, !l.contains(r), l.allSatisfy({ IPText.family($0) == .v4 }) { l.append(r) }
                parts.append("/usr/sbin/networksetup -setdnsservers \(q(s)) " + l.map(q).joined(separator: " "))
            }
        }
        let main = parts.joined(separator: " && ")
        guard doFlush else { return main }
        return main.isEmpty ? flush : main + " && { " + flush + "; }"
    }

    /// `networksetup -listallnetworkservices`: skips the header; "*" marks a switched-off service.
    public static func parseServices(_ text: String) -> [(name: String, enabled: Bool)] {
        text.split(separator: "\n").compactMap { l in
            let s = String(l)
            if s.hasPrefix("An asterisk") { return nil }
            if s.hasPrefix("*") { return (String(s.dropFirst()).trimmingCharacters(in: .whitespaces), false) }
            return s.trimmingCharacters(in: .whitespaces).isEmpty ? nil : (s.trimmingCharacters(in: .whitespaces), true)
        }
    }

    /// `networksetup -getdnsservers`: the servers, or empty when none are set ("There aren't any DNS Servers…").
    public static func parseServers(_ text: String) -> [String] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { IPText.isValid($0) }
    }

    /// `route -n get default`: the "gateway:" line.
    public static func parseRouter(_ text: String) -> String? {
        for l in text.split(separator: "\n") {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("gateway:") { let v = t.dropFirst(8).trimmingCharacters(in: .whitespaces); return IPText.isValid(v) ? v : nil }
        }
        return nil
    }
}

/// A plain DNS query (one question, recursion wanted) and the check of its answer.
public enum DNSQuery {
    public static func make(id: UInt16, name: String, ipv6: Bool) -> Data {
        var d = Data([UInt8(id >> 8), UInt8(id & 255), 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0])
        for label in name.split(separator: ".") where !label.isEmpty {
            let b = Array(label.utf8.prefix(63))
            d.append(UInt8(b.count)); d.append(contentsOf: b)
        }
        d.append(0)
        d.append(contentsOf: [0, ipv6 ? 28 : 1, 0, 1])
        return d
    }

    public enum Answer: Equatable, Sendable { case ok, refused, failed, notAnAnswer }

    public static func check(_ reply: Data, id: UInt16) -> Answer {
        let b = [UInt8](reply)
        guard b.count >= 12, UInt16(b[0]) << 8 | UInt16(b[1]) == id, b[2] & 0x80 != 0 else { return .notAnAnswer }
        switch b[3] & 0x0F {
        case 0, 3: return .ok        // an answer, or "no such name": either way the server answered
        case 5: return .refused
        default: return .failed
        }
    }
}

/// One server's test result.
public struct DNSTiming: Equatable, Sendable, Identifiable {
    public enum Outcome: Equatable, Sendable { case waiting, ms(Double), unreachable, refused }
    public var server: DNSServer
    public var first: Outcome = .waiting
    public var second: Outcome = .waiting
    public init(server: DNSServer) { self.server = server }
    public var id: String { server.id }

    public static func text(_ o: Outcome) -> String {
        switch o {
        case .waiting: return L("Please wait…")
        case .ms(let v): return Lf(L("%.0f ms"), v)
        case .unreachable: return L("No answer")
        case .refused: return L("Refused (access error)")
        }
    }
    static func value(_ o: Outcome) -> Double? { if case .ms(let v) = o { return v }; return nil }

    /// The ranking value: the first server's time, or both servers together when asked.
    public func score(pairs: Bool) -> Double? {
        let a = DNSTiming.value(first), b = DNSTiming.value(second)
        if pairs { if let a, let b { return (a + b) / 2 }; return a ?? b }
        return a ?? (server.v4.count < 2 && server.v6.count < 2 ? nil : b)
    }

    /// Fastest first; servers that didn't answer go last.
    public static func ranked(_ list: [DNSTiming], pairs: Bool) -> [DNSTiming] {
        list.sorted { a, b in
            switch (a.score(pairs: pairs), b.score(pairs: pairs)) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.server.name < b.server.name
            }
        }
    }
}

/// Lookup links ("{address}" is replaced).
public enum DNSLinks {
    public static let defaults = ["https://duckduckgo.com/?q={address}"]
    public static func url(_ template: String, address: String) -> URL? {
        URL(string: template.replacingOccurrences(of: "{address}", with: address.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? address))
    }
}
