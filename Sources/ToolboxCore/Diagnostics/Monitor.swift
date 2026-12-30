import Foundation

// Readings of the whole Mac (CPU, memory, disk, network, battery, GPU, sensors), the history the graphs draw, the
// menu bar text, and alert rules. The app's samplers fill these values; everything here is plain arithmetic.

/// CPU tick counters of one core or the whole processor.
public struct CPUTicks: Codable, Equatable, Sendable {
    public var user: UInt64, system: UInt64, idle: UInt64, nice: UInt64
    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64 = 0) { self.user = user; self.system = system; self.idle = idle; self.nice = nice }
    /// Percent user, system and idle between two readings (counters may wrap: a smaller value counts as zero).
    public static func load(_ a: CPUTicks, _ b: CPUTicks) -> CPULoad {
        func d(_ x: UInt64, _ y: UInt64) -> Double { y >= x ? Double(y - x) : 0 }
        let u = d(a.user, b.user) + d(a.nice, b.nice), s = d(a.system, b.system), i = d(a.idle, b.idle)
        let total = u + s + i
        guard total > 0 else { return CPULoad(user: 0, system: 0, idle: 100) }
        return CPULoad(user: u * 100 / total, system: s * 100 / total, idle: i * 100 / total)
    }
}

public struct CPULoad: Codable, Equatable, Sendable {
    public var user: Double, system: Double, idle: Double
    public init(user: Double, system: Double, idle: Double) { self.user = user; self.system = system; self.idle = idle }
    public var total: Double { user + system }
}

public struct MemoryReading: Codable, Equatable, Sendable {
    public var total: Int64 = 0
    public var app: Int64 = 0
    public var wired: Int64 = 0
    public var compressed: Int64 = 0
    public var cached: Int64 = 0
    public var free: Int64 = 0
    public var swapUsed: Int64 = 0
    public var swapTotal: Int64 = 0
    public var pageIns: Int64 = 0
    public var pageOuts: Int64 = 0
    /// 1 normal, 2 warning, 4 critical (macOS's levels).
    public var pressureLevel = 1
    public init() {}
    public var used: Int64 { app + wired + compressed }
    /// Our pressure figure: how much of memory is in use without counting cached files, raised when macOS warns.
    public var pressurePercent: Double {
        guard total > 0 else { return 0 }
        let base = Double(used) / Double(total) * 100
        switch pressureLevel { case 4: return max(base, 90); case 2: return max(base, 70); default: return min(base, 69) }
    }
    public var pressureTitle: String { switch pressureLevel { case 4: return L("Critical"); case 2: return L("Warning"); default: return L("Normal") } }
}

public struct BatteryReading: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case charged, charging, draining, notCharging, paused
        public var title: String {
            switch self { case .charged: return L("Charged"); case .charging: return L("Charging"); case .draining: return L("On battery"); case .notCharging: return L("Not charging"); case .paused: return L("Charging paused") }
        }
    }
    public var present = false
    public var level = 0
    public var onAC = false
    public var state: State = .draining
    public var minutesToEmpty: Int?
    public var minutesToFull: Int?
    public var cycles: Int?
    public var condition = ""
    public var maxCapacityPercent: Int?
    public var temperature: Double?
    public var voltage: Double?
    public var amperage: Double?
    public init() {}
    public var isCharging: Bool { state == .charging }
    public var isDischarging: Bool { !onAC }
    public var watts: Double? { guard let v = voltage, let a = amperage else { return nil }; return v * a }
    public var timeText: String {
        if isCharging, let m = minutesToFull { return Lf(L("%d:%02d until full"), m / 60, m % 60) }
        if isDischarging, let m = minutesToEmpty { return Lf(L("%d:%02d left"), m / 60, m % 60) }
        return ""
    }
}

/// A rate from two counter readings; 32-bit counters that wrapped are unwrapped.
public enum CounterRate {
    public static func perSecond(_ old: UInt64, _ new: UInt64, seconds: Double, bits: Int = 64) -> Double {
        guard seconds > 0 else { return 0 }
        let delta: UInt64
        if new >= old { delta = new - old } else if bits == 32 { delta = (UInt64(UInt32.max) - old) + new + 1 } else { delta = 0 }
        return Double(delta) / seconds
    }
}

/// A fixed-size history for graphs, with the top process at each point (shown when hovering).
public struct History: Codable, Equatable, Sendable {
    public var capacity: Int
    public private(set) var values: [Double] = []
    public private(set) var notes: [String] = []
    public init(capacity: Int = 120) { self.capacity = capacity }
    public mutating func add(_ v: Double, note: String = "") {
        values.append(v); notes.append(note)
        if values.count > capacity { values.removeFirst(values.count - capacity); notes.removeFirst(notes.count - capacity) }
    }
    public var last: Double? { values.last }
    public var peak: Double { values.max() ?? 0 }
    /// The point under a horizontal position 0…1 of the graph.
    public func point(at fraction: Double) -> (value: Double, note: String)? {
        guard !values.isEmpty else { return nil }
        let i = min(values.count - 1, max(0, Int((fraction * Double(capacity)).rounded()) - (capacity - values.count)))
        guard i >= 0 && i < values.count else { return nil }
        return (values[i], notes[i])
    }
}

/// One sensor value.
public struct SensorReading: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case temperature, fan, voltage, current, power
        public var title: String { switch self { case .temperature: return L("Temperatures"); case .fan: return L("Fans"); case .voltage: return L("Voltages"); case .current: return L("Currents"); case .power: return L("Power") } }
        public var unit: String { switch self { case .temperature: return "°C"; case .fan: return "rpm"; case .voltage: return "V"; case .current: return "A"; case .power: return "W" } }
    }
    public var id: String
    public var name: String
    public var kind: Kind
    public var value: Double
    public var group: String
    public init(id: String, name: String, kind: Kind, value: Double, group: String = "") { self.id = id; self.name = name; self.kind = kind; self.value = value; self.group = group.isEmpty ? SensorReading.group(for: name) : group }

    /// CPU, GPU, Memory, Storage, Battery, Other — from the sensor's name.
    public static func group(for name: String) -> String {
        let n = name.lowercased()
        if n.contains("pmu tdie") || n.contains("cpu") || n.contains("pacc") || n.contains("eacc") || n.contains("soc") || n.contains("tdie") { return L("CPU") }
        if n.contains("gpu") { return L("GPU") }
        if n.contains("nand") || n.contains("ssd") { return L("Storage") }
        if n.contains("batt") || n.contains("gas gauge") { return L("Battery") }
        if n.contains("mem") || n.contains("dram") { return L("Memory") }
        if n.contains("fan") { return L("Fans") }
        return L("Other")
    }
    public func text(fahrenheit: Bool) -> String {
        switch kind {
        case .temperature: return DiagFormat.temperature(value, fahrenheit: fahrenheit)
        case .fan: return String(format: "%.0f rpm", value)
        case .voltage: return String(format: "%.3f V", value)
        case .current: return String(format: "%.3f A", value)
        case .power: return String(format: "%.2f W", value)
        }
    }
}

/// Plain names for the raw temperature sensor names macOS reports on Apple silicon ("PMU tdie10" → "CPU die 10"),
/// worked out from the names alone. Unknown names stay as they are; a second sensor with the same raw name gets
/// "#2" (run 2 showed "PMU tdie10 2"). Ids keep the raw name, so renamed, hidden and ordered sensors stay put.
public enum SensorNames {
    public static func friendly(_ raw: String, duplicate n: Int = 0) -> String {
        let base = plain(raw)
        return n == 0 ? base : "\(base) #\(n + 1)"
    }

    static func plain(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        let l = t.lowercased()
        func tail(after prefix: String) -> String? {
            guard l.hasPrefix(prefix) else { return nil }
            let rest = t.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return rest
        }
        func number(_ s: String) -> String { let d = s.filter(\.isNumber); return d.isEmpty ? "" : " " + d }
        if let r = tail(after: "pmu2 tdie") { return Lf(L("CPU die%@ (second sensor set)"), number(r)) }
        if let r = tail(after: "pmu tdie") { return Lf(L("CPU die%@"), number(r)) }
        if let r = tail(after: "pmu2 tdev") { return Lf(L("Chip sensor%@ (second sensor set)"), number(r)) }
        if let r = tail(after: "pmu tdev") { return Lf(L("Chip sensor%@"), number(r)) }
        if l.hasPrefix("pmu tcal") || l.hasPrefix("pmu2 tcal") { return L("Calibration sensor") }
        if let r = tail(after: "pmu tp") { return Lf(L("Board sensor %@"), r) }
        if l == "gas gauge battery" { return L("Battery") }
        if let r = tail(after: "nand ch") { return Lf(L("SSD channel%@"), number(r.replacingOccurrences(of: "temp", with: ""))) }
        if l.contains("mtr temp sensor") || l.contains("die temp sensor") {
            let n = number(String(t.split(separator: " ").last ?? ""))
            if l.hasPrefix("gpu") { return Lf(L("GPU%@"), n) }
            if l.hasPrefix("ane") { return Lf(L("Neural Engine%@"), n) }
            if l.hasPrefix("isp") { return Lf(L("Image processor%@"), n) }
            if l.hasPrefix("pmgr soc") || l.hasPrefix("soc") { return Lf(L("SoC%@"), n) }
        }
        return t
    }
}

/// The user's sensor layout: hidden, renamed, ordered.
public struct SensorLayout: Codable, Equatable, Sendable {
    public var hidden: Set<String> = []
    public var names: [String: String] = [:]
    public var order: [String] = []
    public init() {}
    public func apply(_ list: [SensorReading], showHidden: Bool = false) -> [SensorReading] {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return list.filter { showHidden || !hidden.contains($0.id) }.map { r in
            var r = r
            if let n = names[r.id], !n.isEmpty { r.name = n }
            return r
        }.sorted { a, b in
            switch (rank[a.id], rank[b.id]) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                if (a.kind.rawValue, a.group) != (b.kind.rawValue, b.group) { return (a.kind.rawValue, a.group) < (b.kind.rawValue, b.group) }
                // Names in natural order: "CPU die 2" before "CPU die 10" (BUG 37).
                let x = ResultSorter.TextKey(a.name), y = ResultSorter.TextKey(b.name)
                if x != y { return x < y }
                return (a.name, a.id) < (b.name, b.id)
            }
        }
    }
    public mutating func move(_ id: String, by step: Int, in list: [SensorReading]) {
        var ids = apply(list, showHidden: true).map(\.id)
        guard let i = ids.firstIndex(of: id) else { return }
        let j = max(0, min(ids.count - 1, i + step))
        ids.remove(at: i); ids.insert(id, at: j)
        order = ids
    }
}

/// CSV log of chosen readings.
public enum SensorLog {
    public static func header(_ list: [SensorReading]) -> String { (["Time"] + list.map { "\($0.name) (\($0.kind.unit))" }).map(csv).joined(separator: ",") + "\n" }
    public static func line(_ list: [SensorReading], at date: Date) -> String {
        let f = ISO8601DateFormatter()
        return ([f.string(from: date)] + list.map { DiagFormat.plain(($0.value * 1000).rounded() / 1000) }).joined(separator: ",") + "\n"
    }
    static func csv(_ s: String) -> String { s.contains(",") ? "\"\(s)\"" : s }
}

/// What alert rules watch.
public enum AlertMetric: String, Codable, CaseIterable, Sendable {
    case cpu, loadAverage, memoryPressure, freeMemory, diskFree, diskUsed, temperature, battery, gpu, browserMemory
    public var title: String {
        switch self {
        case .cpu: return L("CPU usage (%)"); case .loadAverage: return L("Load average"); case .memoryPressure: return L("Memory pressure (%)")
        case .freeMemory: return L("Free memory (GB)"); case .diskFree: return L("Free space on the startup disk (GB)"); case .diskUsed: return L("Used space on the startup disk (%)")
        case .temperature: return L("Sensor temperature (°C)"); case .battery: return L("Battery level (%)"); case .gpu: return L("GPU usage (%)")
        case .browserMemory: return L("Memory used by web browsers (GB)")
        }
    }
}

/// Memory of every web browser together: each browser's own processes (helpers inside its app bundle)
/// plus the web page processes macOS runs for Safari and other WebKit apps.
public enum BrowserMemory {
    public static let bundles = ["Safari.app", "Safari Technology Preview.app", "Google Chrome.app", "Google Chrome Canary.app", "Chromium.app",
                                 "Firefox.app", "Firefox Developer Edition.app", "Microsoft Edge.app", "Brave Browser.app", "Arc.app", "Opera.app",
                                 "Vivaldi.app", "Orion.app", "Zen.app", "DuckDuckGo.app", "Waterfox.app", "LibreWolf.app", "Thorium.app"]
    public static let pageProcesses: Set<String> = ["com.apple.WebKit.WebContent", "com.apple.WebKit.Networking", "com.apple.WebKit.GPU"]
    public static func isBrowser(_ e: ProcEntry) -> Bool {
        if pageProcesses.contains(e.name) { return true }
        return bundles.contains { e.path.contains("/" + $0 + "/") }
    }
    /// Gigabytes, or nil when macOS let us read none of them.
    public static func total(_ list: [ProcEntry]) -> Double? {
        let mine = list.filter(isBrowser)
        let bytes = mine.compactMap { $0.footprint ?? $0.resident }
        return bytes.isEmpty ? nil : Double(bytes.reduce(0, +)) / 1e9
    }
}

public struct AlertRule: Codable, Equatable, Sendable, Identifiable {
    public enum Comparison: String, Codable, CaseIterable, Sendable { case above, below
        public var title: String { self == .above ? L("above") : L("below") }
    }
    public enum Charging: String, Codable, CaseIterable, Sendable { case any, whileCharging, whileDraining
        public var title: String { switch self { case .any: return L("either way"); case .whileCharging: return L("while charging"); case .whileDraining: return L("while on battery") } }
    }
    public var id = UUID().uuidString
    public var enabled = true
    public var metric: AlertMetric
    public var comparison: Comparison
    public var value: Double
    /// The value must stay past the limit this long (and for at least two readings in a row).
    public var seconds = 0
    /// For a sensor rule: the sensor's id (empty = the hottest).
    public var sensor = ""
    public var charging: Charging = .any
    public var keepAfterRecovery = false
    public var sound = true
    public var command = ""
    /// Blink the menu bar items while the alert shows (optional: rules saved before it was added still load).
    public var flash: Bool?
    /// Own notification text instead of the standard one ("$value" is replaced by the reading).
    public var customText: String?
    public init(metric: AlertMetric, comparison: Comparison, value: Double, seconds: Int = 0) { self.metric = metric; self.comparison = comparison; self.value = value; self.seconds = seconds }

    /// The notification text: the user's own when given.
    public func text(_ v: Double) -> String {
        guard let t = customText?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return message(v) }
        return t.replacingOccurrences(of: "$value", with: DiagFormat.plain((v * 10).rounded() / 10))
    }

    public var summary: String {
        var s = Lf(L("Notify when %@ is %@ %@"), metric.title, comparison.title, DiagFormat.plain(value))
        if seconds > 0 { s += " " + Lf(L("for %d seconds"), seconds) }
        if metric == .battery && charging != .any { s += " " + charging.title }
        return s
    }
    public func message(_ v: Double) -> String {
        switch metric {
        case .battery: return Lf(L("Battery now at %d%%"), Int(v))
        case .freeMemory: return Lf(L("Free memory below %@ GB"), DiagFormat.plain(value))
        case .diskFree: return Lf(L("Less than %@ GB left on the startup disk"), DiagFormat.plain(value))
        case .diskUsed: return Lf(L("More than %@%% used on the startup disk"), DiagFormat.plain(value))
        case .browserMemory: return Lf(L("Web browsers are using %@ GB of memory"), String(format: "%.1f", v))
        default:
            let base = Lf(L("%@ %@ %@"), metric.title, comparison.title, DiagFormat.plain(value))
            return seconds > 0 ? base + " " + Lf(L("for %d seconds"), seconds) : base
        }
    }
    public static let defaults: [AlertRule] = {
        var low = AlertRule(metric: .battery, comparison: .below, value: 10); low.charging = .whileDraining; low.enabled = false
        var high = AlertRule(metric: .battery, comparison: .above, value: 95); high.charging = .whileCharging; high.enabled = false
        var disk = AlertRule(metric: .diskFree, comparison: .below, value: 10); disk.enabled = false
        var cpu = AlertRule(metric: .cpu, comparison: .above, value: 90, seconds: 30); cpu.enabled = false
        var mem = AlertRule(metric: .memoryPressure, comparison: .above, value: 80, seconds: 30); mem.enabled = false
        return [low, high, disk, cpu, mem]
    }()
}

/// Alerts: fire after two readings in a row past the limit (and the chosen seconds), once per episode; withdrawn when
/// the value comes back (unless kept) or the charging state flips for battery rules.
public final class AlertEngine {
    public enum Event: Equatable, Sendable { case post(id: String, text: String, sound: Bool, command: String), withdraw(id: String) }
    private var streak: [String: (count: Int, since: Date)] = [:]
    public private(set) var standing: Set<String> = []
    /// Alerts left in Notification Centre after recovery ("keep"), withdrawn at quit.
    public private(set) var kept: Set<String> = []
    public init() {}

    public func feed(_ rule: AlertRule, value: Double?, charging: Bool? = nil, at now: Date) -> [Event] {
        guard rule.enabled, let value else { return [] }
        var applies = true
        if rule.metric == .battery, let c = charging {
            if rule.charging == .whileCharging && !c { applies = false }
            if rule.charging == .whileDraining && c { applies = false }
        }
        let past = applies && (rule.comparison == .above ? value > rule.value : value < rule.value)
        if past {
            let s = streak[rule.id].map { ($0.count + 1, $0.since) } ?? (1, now)
            streak[rule.id] = s
            if !standing.contains(rule.id) && s.0 >= 2 && now.timeIntervalSince(s.1) >= Double(rule.seconds) {
                standing.insert(rule.id)
                kept.remove(rule.id)
                return [.post(id: rule.id, text: rule.text(value), sound: rule.sound, command: rule.command)]
            }
            return []
        }
        streak[rule.id] = nil
        if standing.contains(rule.id) {
            standing.remove(rule.id)
            // A battery rule whose charging state flipped is always withdrawn.
            if !rule.keepAfterRecovery || !applies { return [.withdraw(id: rule.id)] }
            kept.insert(rule.id)
        }
        return []
    }

    /// At quit: every standing alert is withdrawn.
    public func withdrawAll() -> [Event] {
        defer { standing = []; kept = []; streak = [:] }
        return standing.union(kept).sorted().map { .withdraw(id: $0) }
    }
}

/// Power source changes ("Charger connected" / "Charger disconnected", "Battery is now charged"); the first reading only
/// sets the baseline.
public struct PowerWatch: Sendable {
    private var last: BatteryReading?
    public init() {}
    public mutating func feed(_ b: BatteryReading) -> [String] {
        defer { last = b }
        guard let l = last, b.present else { return [] }
        var out: [String] = []
        if l.onAC != b.onAC { out.append(b.onAC ? L("Charger connected") : L("Charger disconnected")) }
        if l.state != .charged && b.state == .charged { out.append(L("Battery is now charged")) }
        return out
    }
}

/// Text in the menu bar from a template of tokens ("$cpu.total", "$mem.used/$mem.total ($pressure.value)" …).
public enum MenuTemplate {
    public static let memoryDefault = "$mem.used/$mem.total ($pressure.value)"
    public static let tokens: [(String, String)] = [
        ("$cpu.total", L("CPU use")), ("$cpu.user", L("CPU user")), ("$cpu.system", L("CPU system")), ("$load.1", L("Load average (1 minute)")),
        ("$mem.used", L("Memory used")), ("$mem.total", L("Memory installed")), ("$mem.free", L("Memory free")), ("$mem.app", L("App memory")),
        ("$mem.wired", L("Wired memory")), ("$mem.compressed", L("Compressed")), ("$swap.used", L("Swap used")), ("$pressure.value", L("Memory pressure level")),
        ("$pressure.percentage", L("Memory pressure (%)")), ("$disk.read", L("Disk read/s")), ("$disk.write", L("Disk write/s")), ("$disk.free", L("Free space")),
        ("$net.in", L("Download/s")), ("$net.out", L("Upload/s")), ("$battery.level", L("Battery level")), ("$battery.time", L("Battery time")),
        ("$temp.max", L("Hottest sensor")), ("$gpu.total", L("GPU use")),
    ]
    /// Replaces every known token (longest first, so `$mem.used` isn't eaten by `$mem`); unknown tokens stay as typed.
    public static func render(_ template: String, values: [String: String]) -> String {
        var s = template
        for k in values.keys.sorted(by: { $0.count > $1.count }) { s = s.replacingOccurrences(of: k, with: values[k] ?? "") }
        return s
    }
}

/// Overall health from battery and drives.
public enum HealthScore {
    public enum Level: String, Sendable { case excellent, fair, critical
        public var title: String { switch self { case .excellent: return L("Excellent"); case .fair: return L("Fair"); case .critical: return L("Critical") } }
    }
    public static func level(batteryCondition: String?, batteryCapacity: Int?, drives: [DriveHealth]) -> Level {
        if drives.contains(.bad) { return .critical }
        if let c = batteryCondition?.lowercased(), c.contains("service") || c.contains("poor") || c.contains("check") { return .critical }
        if drives.contains(.caution) { return .fair }
        if let cap = batteryCapacity, cap < 80 { return .fair }
        return .excellent
    }
}

/// Network interface totals from the system.
public struct NetCounters: Codable, Equatable, Sendable {
    public var bytesIn: UInt64 = 0, bytesOut: UInt64 = 0, packetsIn: UInt64 = 0, packetsOut: UInt64 = 0
    public init() {}
}

/// Disk totals from the system (all drives).
public struct DiskCounters: Codable, Equatable, Sendable {
    public var bytesRead: UInt64 = 0, bytesWritten: UInt64 = 0, reads: UInt64 = 0, writes: UInt64 = 0
    public init() {}
}

/// Sensors with their own polling period: a sensor keeps its last value until its own period has passed.
public enum SensorPolling {
    public static let choices: [Double] = [0, 5, 10, 30, 60, 300]
    public static func merge(old: [SensorReading], new: [SensorReading], periods: [String: Double], last: inout [String: Date], now: Date) -> [SensorReading] {
        new.map { r in
            guard let p = periods[r.id], p > 0 else { last[r.id] = now; return r }
            if let t = last[r.id], now.timeIntervalSince(t) < p - 0.25, let o = old.first(where: { $0.id == r.id }) { return o }
            last[r.id] = now
            return r
        }
    }
}
