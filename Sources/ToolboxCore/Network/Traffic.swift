import Foundation

// Traffic per app: per-process byte counters turned into per-app rates, a history at several resolutions for the
// graph's time ranges, usage totals by app, host and kind of traffic, the data plan, and the alerts log.

/// Bytes in and out.
public struct InOut: Codable, Equatable, Sendable {
    public var i: Int64
    public var o: Int64
    public init(_ i: Int64 = 0, _ o: Int64 = 0) { self.i = i; self.o = o }
    public var total: Int64 { i + o }
    public static func + (a: InOut, b: InOut) -> InOut { InOut(a.i + b.i, a.o + b.o) }
    public static func += (a: inout InOut, b: InOut) { a = a + b }
}

/// One connection's totals from `nettop` (per-connection mode).
public struct ConnectionTraffic: Equatable, Sendable {
    public var pid: Int32
    public var process: String
    public var remote: String
    public var remotePort: Int
    public var bytes: InOut
}

public enum TrafficParse {
    /// `nettop -L 1 -x -J bytes_in,bytes_out` lists each process ("name.pid,in,out,") followed by its connections
    /// ("tcp4 10.0.0.2:5000<->17.1.1.1:443,in,out,").
    public static func connections(_ text: String) -> (processes: [Int32: (name: String, bytes: InOut)], connections: [ConnectionTraffic]) {
        var procs: [Int32: (String, InOut)] = [:]
        var conns: [ConnectionTraffic] = []
        var current: (Int32, String)?
        for line in text.split(separator: "\n") {
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, let i = Int64(f[1]), let o = Int64(f[2]) else { continue }
            let head = f[0]
            if head.contains("<->") {
                guard let cur = current else { continue }
                let sides = head.components(separatedBy: "<->")
                guard sides.count == 2 else { continue }
                let (addr, port) = splitEndpoint(sides[1])
                conns.append(ConnectionTraffic(pid: cur.0, process: cur.1, remote: addr, remotePort: port, bytes: InOut(i, o)))
            } else if let dot = head.lastIndex(of: "."), let pid = Int32(head[head.index(after: dot)...]) {
                let name = String(head[..<dot])
                current = (pid, name)
                let old = procs[pid]?.1 ?? InOut()
                procs[pid] = (name, old + InOut(i, o))
            }
        }
        return (procs.mapValues { (name: $0.0, bytes: $0.1) }, conns)
    }

    /// "17.1.1.1:443", "2001:db8::1.443" (nettop writes IPv6 ports after a dot) or "*:*".
    static func splitEndpoint(_ s: String) -> (String, Int) {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.contains("::") || t.filter({ $0 == ":" }).count > 1 {
            if let dot = t.lastIndex(of: "."), let p = Int(t[t.index(after: dot)...]) { return (String(t[..<dot]), p) }
            return (t, 0)
        }
        if let c = t.lastIndex(of: ":") { return (String(t[..<c]), Int(t[t.index(after: c)...]) ?? 0) }
        return (t, 0)
    }
}

/// Kinds of traffic, by the remote port.
public enum TrafficKind: String, Codable, CaseIterable, Sendable {
    case web, secureWeb, dns, mail, fileSharing, remote, streaming, other
    public var title: String {
        switch self {
        case .web: return L("Web")
        case .secureWeb: return L("Secure web")
        case .dns: return L("Name lookups (DNS)")
        case .mail: return L("Mail")
        case .fileSharing: return L("File sharing")
        case .remote: return L("Remote access")
        case .streaming: return L("Streaming and calls")
        case .other: return L("Other")
        }
    }
    public static func of(port: Int) -> TrafficKind {
        switch port {
        case 80, 8080, 8000: return .web
        case 443, 8443: return .secureWeb
        case 53, 853, 5353: return .dns
        case 25, 110, 143, 465, 587, 993, 995: return .mail
        case 445, 548, 139, 2049, 21: return .fileSharing
        case 22, 3389, 5900: return .remote
        case 554, 1935, 3478...3497, 5004, 19302...19309: return .streaming
        default: return .other
        }
    }
}

/// Turns cumulative per-process counters into per-app amounts since the last reading. The first reading only sets
/// the baseline; a process that restarted (counter went down) counts from zero.
public final class TrafficCounter {
    private var last: [Int32: InOut] = [:]
    private var lastConn: [String: InOut] = [:]
    private var primed = false
    private var connPrimed = false
    public init() {}
    public func reset() { last = [:]; lastConn = [:]; primed = false; connPrimed = false }

    public func feed(_ procs: [Int32: (name: String, bytes: InOut)], appName: (Int32, String) -> String) -> [String: InOut] {
        var out: [String: InOut] = [:]
        var next: [Int32: InOut] = [:]
        for (pid, p) in procs {
            next[pid] = p.bytes
            guard primed else { continue }
            let prev = last[pid] ?? InOut()
            let d = InOut(max(0, p.bytes.i >= prev.i ? p.bytes.i - prev.i : p.bytes.i), max(0, p.bytes.o >= prev.o ? p.bytes.o - prev.o : p.bytes.o))
            if d.total > 0 { out[appName(pid, p.name), default: InOut()] += d }
        }
        last = next
        let wasPrimed = primed
        primed = true
        return wasPrimed ? out : [:]
    }

    /// Per-host and per-kind amounts from connection counters (the first reading only sets the baseline).
    public func feed(connections: [ConnectionTraffic]) -> (hosts: [String: InOut], kinds: [TrafficKind: InOut], appHosts: [String: Set<String>]) {
        var hosts: [String: InOut] = [:], kinds: [TrafficKind: InOut] = [:], appHosts: [String: Set<String>] = [:]
        var now: [String: (ConnectionTraffic, InOut)] = [:]
        for c in connections where !c.remote.isEmpty && c.remote != "*" {
            let key = "\(c.pid)|\(c.remote)|\(c.remotePort)"
            if let e = now[key] { now[key] = (e.0, e.1 + c.bytes) } else { now[key] = (c, c.bytes) }
        }
        for (key, entry) in now {
            let (c, b) = entry
            let prev = lastConn[key] ?? (connPrimed ? InOut() : b)
            let d = InOut(max(0, b.i - prev.i), max(0, b.o - prev.o))
            guard d.total > 0 else { continue }
            hosts[c.remote, default: InOut()] += d
            kinds[TrafficKind.of(port: c.remotePort), default: InOut()] += d
            appHosts[c.process, default: []].insert(c.remote)
        }
        lastConn = now.mapValues { $0.1 }
        connPrimed = true
        return (hosts, kinds, appHosts)
    }
}

/// One point of the graph: total bytes in the period, the busiest apps, and whether the Mac was idle.
public struct TrafficPoint: Codable, Equatable, Sendable {
    public var t: Date
    public var total: InOut
    public var apps: [String: InOut]
    public var idle: Bool
    public init(t: Date, total: InOut = InOut(), apps: [String: InOut] = [:], idle: Bool = false) { self.t = t; self.total = total; self.apps = apps; self.idle = idle }
}

public enum TrafficRange: String, Codable, CaseIterable, Sendable {
    case fiveMinutes, threeHours, day, week, month
    public var title: String {
        switch self {
        case .fiveMinutes: return L("5 minutes")
        case .threeHours: return L("3 hours")
        case .day: return L("24 hours")
        case .week: return L("Week")
        case .month: return L("Month")
        }
    }
    public var seconds: Double {
        switch self {
        case .fiveMinutes: return 300
        case .threeHours: return 10_800
        case .day: return 86_400
        case .week: return 604_800
        case .month: return 2_678_400
        }
    }
    /// Length of one point.
    public var step: Double {
        switch self {
        case .fiveMinutes: return 1
        case .threeHours: return 60
        case .day: return 300
        case .week, .month: return 3600
        }
    }
}

/// History at four resolutions (1 s for 5 minutes, 1 min for 3 hours, 5 min for a day, 1 h for a month) plus daily
/// totals by app, host and kind for the usage table. Each point keeps its 12 busiest apps.
public struct TrafficHistory: Codable, Equatable, Sendable {
    public var seconds: [TrafficPoint] = []
    public var minutes: [TrafficPoint] = []
    public var fiveMinutes: [TrafficPoint] = []
    public var hours: [TrafficPoint] = []
    /// "2026-12-25" → totals.
    public var dailyApps: [String: [String: InOut]] = [:]
    public var dailyHosts: [String: [String: InOut]] = [:]
    public var dailyKinds: [String: [String: InOut]] = [:]
    /// App → first and last time seen, and its program path.
    public var apps: [String: AppSeen] = [:]
    public init() {}

    public static let appsPerPoint = 12
    public static let hostsPerDay = 300

    public struct AppSeen: Codable, Equatable, Sendable {
        public var first: Date
        public var last: Date
        public var path: String
        public init(first: Date, last: Date, path: String) { self.first = first; self.last = last; self.path = path }
    }

    public static func day(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.current, from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func trim(_ apps: [String: InOut]) -> [String: InOut] {
        guard apps.count > appsPerPoint else { return apps }
        return Dictionary(uniqueKeysWithValues: apps.sorted { $0.value.total > $1.value.total }.prefix(appsPerPoint).map { ($0.key, $0.value) })
    }

    static func add(_ list: inout [TrafficPoint], at t: Date, step: Double, keep: Int, total: InOut, apps: [String: InOut], idle: Bool) {
        let slot = Date(timeIntervalSince1970: (t.timeIntervalSince1970 / step).rounded(.down) * step)
        if let last = list.last, last.t == slot {
            list[list.count - 1].total += total
            var merged = last.apps
            for (k, v) in apps { merged[k, default: InOut()] += v }
            list[list.count - 1].apps = trim(merged)
            list[list.count - 1].idle = last.idle && idle
        } else {
            list.append(TrafficPoint(t: slot, total: total, apps: trim(apps), idle: idle))
        }
        if list.count > keep { list.removeFirst(list.count - keep) }
    }

    /// Adds one reading (amounts since the last one).
    public mutating func add(at t: Date, apps: [String: InOut], hosts: [String: InOut] = [:], kinds: [TrafficKind: InOut] = [:], idle: Bool = false, paths: [String: String] = [:]) {
        let total = apps.values.reduce(InOut(), +)
        TrafficHistory.add(&seconds, at: t, step: 1, keep: 300, total: total, apps: apps, idle: idle)
        TrafficHistory.add(&minutes, at: t, step: 60, keep: 180, total: total, apps: apps, idle: idle)
        TrafficHistory.add(&fiveMinutes, at: t, step: 300, keep: 288, total: total, apps: apps, idle: idle)
        TrafficHistory.add(&hours, at: t, step: 3600, keep: 744, total: total, apps: apps, idle: idle)
        let d = TrafficHistory.day(t)
        for (k, v) in apps where v.total > 0 {
            dailyApps[d, default: [:]][k, default: InOut()] += v
            if var seen = self.apps[k] { seen.last = t; if let p = paths[k] { seen.path = p }; self.apps[k] = seen } else { self.apps[k] = AppSeen(first: t, last: t, path: paths[k] ?? "") }
        }
        for (k, v) in hosts { dailyHosts[d, default: [:]][k, default: InOut()] += v }
        if (dailyHosts[d]?.count ?? 0) > TrafficHistory.hostsPerDay {
            dailyHosts[d] = Dictionary(uniqueKeysWithValues: (dailyHosts[d] ?? [:]).sorted { $0.value.total > $1.value.total }.prefix(TrafficHistory.hostsPerDay).map { ($0.key, $0.value) })
        }
        for (k, v) in kinds { dailyKinds[d, default: [:]][k.rawValue, default: InOut()] += v }
        // Keep 35 days of daily totals.
        let days = Set(dailyApps.keys).union(dailyHosts.keys).union(dailyKinds.keys).sorted()
        if days.count > 35 { for k in days.prefix(days.count - 35) { dailyApps[k] = nil; dailyHosts[k] = nil; dailyKinds[k] = nil } }
    }

    /// The points of a time range, oldest first, with empty points filled in so the graph scrolls evenly.
    public func series(_ r: TrafficRange, now: Date) -> [TrafficPoint] {
        let list: [TrafficPoint]
        switch r {
        case .fiveMinutes: list = seconds
        case .threeHours: list = minutes
        case .day: list = fiveMinutes
        case .week, .month: list = hours
        }
        let step = r.step
        let end = (now.timeIntervalSince1970 / step).rounded(.down) * step
        let count = Int(r.seconds / step)
        let byT = Dictionary(list.map { ($0.t.timeIntervalSince1970, $0) }, uniquingKeysWith: { a, _ in a })
        return (0..<count).map { k in
            let t = end - Double(count - 1 - k) * step
            return byT[t] ?? TrafficPoint(t: Date(timeIntervalSince1970: t))
        }
    }

    /// The apps behind one point, busiest first.
    public static func ranked(_ p: TrafficPoint) -> [(String, InOut)] { p.apps.sorted { $0.value.total != $1.value.total ? $0.value.total > $1.value.total : $0.key < $1.key } }

    public enum UsagePeriod: String, CaseIterable, Sendable {
        case day, week, month
        public var title: String { self == .day ? L("Today") : self == .week ? L("Last 7 days") : L("Last 30 days") }
        public var days: Int { self == .day ? 1 : self == .week ? 7 : 30 }
    }
    public enum Locality: String, CaseIterable, Sendable {
        case both, local, external
        public var title: String { self == .both ? L("Local and Internet") : self == .local ? L("Local network") : L("Internet") }
        public func includes(_ address: String) -> Bool { self == .both || (self == .local) == IPText.isLocal(address) }
    }

    func days(_ p: UsagePeriod, now: Date) -> [String] {
        (0..<p.days).map { TrafficHistory.day(now.addingTimeInterval(-Double($0) * 86400)) }
    }

    public func usageByApp(_ p: UsagePeriod, now: Date) -> [(String, InOut)] { sum(dailyApps, days(p, now: now), include: { _ in true }) }
    public func usageByHost(_ p: UsagePeriod, now: Date, locality: Locality) -> [(String, InOut)] { sum(dailyHosts, days(p, now: now), include: locality.includes) }
    public func usageByKind(_ p: UsagePeriod, now: Date) -> [(String, InOut)] {
        sum(dailyKinds, days(p, now: now), include: { _ in true }).map { (TrafficKind(rawValue: $0.0)?.title ?? $0.0, $0.1) }
    }
    public func total(_ p: UsagePeriod, now: Date) -> InOut { usageByApp(p, now: now).reduce(InOut()) { $0 + $1.1 } }

    private func sum(_ table: [String: [String: InOut]], _ days: [String], include: (String) -> Bool) -> [(String, InOut)] {
        var out: [String: InOut] = [:]
        for d in days { for (k, v) in table[d] ?? [:] where include(k) { out[k, default: InOut()] += v } }
        return out.sorted { $0.value.total != $1.value.total ? $0.value.total > $1.value.total : $0.key < $1.key }
    }

    /// Total since a date, from the hourly points (for the data plan).
    public func total(since: Date) -> InOut { hours.filter { $0.t >= since.addingTimeInterval(-3599) }.reduce(InOut()) { $0 + $1.total } }

    public mutating func clear() { self = TrafficHistory() }

    public mutating func forget(_ app: String) {
        apps[app] = nil
        for k in dailyApps.keys { dailyApps[k]?[app] = nil }
    }

    public static func decode(_ d: Data?) -> TrafficHistory {
        guard let d else { return TrafficHistory() }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return (try? dec.decode(TrafficHistory.self, from: d)) ?? TrafficHistory()
    }
    public func encoded() -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970
        return (try? e.encode(self)) ?? Data()
    }
}

/// Removing apps from the list: uninstalled ones (on by default) and ones not seen for 30 days (off by default).
public enum AppCleanup {
    public static func toRemove(_ apps: [String: TrafficHistory.AppSeen], now: Date, uninstalled: Bool, inactive: Bool, exists: (String) -> Bool) -> [(String, String)] {
        var out: [(String, String)] = []
        for (name, seen) in apps.sorted(by: { $0.key < $1.key }) {
            if uninstalled, !seen.path.isEmpty, !exists(seen.path) { out.append((name, L("uninstalled"))); continue }
            if inactive, now.timeIntervalSince(seen.last) > 30 * 86400 { out.append((name, L("not seen for 30 days"))) }
        }
        return out
    }
}

/// A limit on how much the Mac downloads and uploads in a period; warns once per period.
public struct DataPlan: Codable, Equatable, Sendable {
    public enum Period: String, Codable, CaseIterable, Sendable {
        case day, week, month
        public var title: String { self == .day ? L("Day") : self == .week ? L("Week") : L("Month") }
    }
    public var on = false
    public var limitGB = 50.0
    public var period: Period = .month
    /// Day of the month the plan starts again (month plans).
    public var resetDay = 1
    public init() {}

    public func periodStart(_ now: Date, calendar: Calendar = .current) -> Date {
        switch period {
        case .day: return calendar.startOfDay(for: now)
        case .week: return calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? calendar.startOfDay(for: now)
        case .month:
            var c = calendar.dateComponents([.year, .month], from: now)
            c.day = max(1, min(28, resetDay))
            let start = calendar.date(from: c) ?? now
            return start <= now ? start : calendar.date(byAdding: .month, value: -1, to: start) ?? start
        }
    }

    public var limitBytes: Int64 { Int64(limitGB * 1_000_000_000) }

    /// True once per period when the total passes the limit (`warned` = the period start already warned about).
    public func shouldWarn(used: Int64, now: Date, warned: Date?) -> Bool {
        guard on, limitGB > 0, used >= limitBytes else { return false }
        let start = periodStart(now)
        return warned.map { $0 < start } ?? true
    }
}

public enum TrafficAlertKind: String, Codable, CaseIterable, Sendable {
    case firstActivity, deviceListChanged, dnsChanged, proxyChanged, internetLost, bandwidthHigh, hostsChanged, dataPlan, arpSpoofing, appChanged, whileAway
    public var title: String {
        switch self {
        case .firstActivity: return L("An app used the network for the first time")
        case .deviceListChanged: return L("Devices on the network changed")
        case .dnsChanged: return L("DNS settings changed")
        case .proxyChanged: return L("Proxy settings changed")
        case .internetLost: return L("Internet connection lost or back")
        case .bandwidthHigh: return L("Traffic well above average")
        case .hostsChanged: return L("The hosts file changed")
        case .dataPlan: return L("Data plan limit reached")
        case .arpSpoofing: return L("A device may be pretending to be the router")
        case .appChanged: return L("An app that uses the network changed")
        case .whileAway: return L("Summary of alerts while you were away")
        }
    }
    public var defaultOn: Bool { self != .deviceListChanged && self != .whileAway }
}

public struct TrafficAlert: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var date: Date
    public var kind: TrafficAlertKind
    public var text: String
    public var app: String
    public var read: Bool
    public init(id: String = UUID().uuidString, date: Date, kind: TrafficAlertKind, text: String, app: String = "", read: Bool = false) {
        self.id = id; self.date = date; self.kind = kind; self.text = text; self.app = app; self.read = read
    }
}

public struct AlertsLog: Codable, Equatable, Sendable {
    public var alerts: [TrafficAlert] = []
    public init() {}
    public var unread: Int { alerts.filter { !$0.read }.count }
    public mutating func add(_ a: TrafficAlert) {
        alerts.append(a)
        if alerts.count > 1000 { alerts.removeFirst(alerts.count - 1000) }
    }
    public mutating func markAllRead() { for i in alerts.indices { alerts[i].read = true } }
    public enum Sort: String, CaseIterable, Sendable {
        case date, app, kind
        public var title: String { self == .date ? L("Date") : self == .app ? L("App") : L("Type") }
    }
    public func sorted(_ s: Sort) -> [TrafficAlert] {
        switch s {
        case .date: return alerts.sorted { $0.date > $1.date }
        case .app: return alerts.sorted { ($0.app.lowercased(), $1.date) < ($1.app.lowercased(), $0.date) }
        case .kind: return alerts.sorted { ($0.kind.rawValue, $1.date) < ($1.kind.rawValue, $0.date) }
        }
    }
}

/// "New app" notices: the first ten minutes of recording learn quietly (everything is new then), later names are
/// gathered and shown together at most once a minute.
public struct FirstActivityBatcher: Equatable, Sendable {
    public var quietUntil: Date?
    public var pending: [String] = []
    public var lastFlush: Date?
    public init() {}
    public mutating func start(_ now: Date, firstEver: Bool) { quietUntil = firstEver ? now.addingTimeInterval(600) : now }
    /// Whether the app counts as new (logged); notifications come from `flush`.
    public mutating func add(_ app: String, now: Date) -> Bool {
        if let q = quietUntil, now < q { return false }
        if !pending.contains(app) { pending.append(app) }
        return true
    }
    public mutating func flush(_ now: Date) -> [String]? {
        guard !pending.isEmpty else { return nil }
        if let l = lastFlush, now.timeIntervalSince(l) < 60 { return nil }
        lastFlush = now
        defer { pending = [] }
        return pending
    }
}

/// "Traffic well above average": the last minute is over four times the average of the last hour (and over 1 MB/s).
public enum BandwidthWatch {
    public static func isHigh(_ minutes: [TrafficPoint]) -> Bool {
        guard minutes.count >= 30, let last = minutes.last else { return false }
        let earlier = minutes.dropLast().suffix(60)
        let avg = Double(earlier.reduce(Int64(0)) { $0 + $1.total.total }) / Double(earlier.count)
        let now = Double(last.total.total)
        return now > 60_000_000 && now > avg * 4
    }
}

public enum TrafficFormat {
    public enum Units: String, Codable, CaseIterable, Sendable {
        case bytes, bits
        public var title: String { self == .bytes ? L("Bytes (MB/s)") : L("Bits (Mbit/s)") }
    }
    public static func rate(_ bytesPerSecond: Double, _ u: Units) -> String {
        if u == .bits {
            let b = bytesPerSecond * 8
            if b >= 1e9 { return Lf(L("%.1f Gbit/s"), b / 1e9) }
            if b >= 1e6 { return Lf(L("%.1f Mbit/s"), b / 1e6) }
            if b >= 1e3 { return Lf(L("%.0f kbit/s"), b / 1e3) }
            return Lf(L("%.0f bit/s"), b)
        }
        return amount(Int64(bytesPerSecond)) + L("/s")
    }
    public static func amount(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .decimal) }
}
