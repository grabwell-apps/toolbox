import Foundation

// An NVMe drive's health log, read through the NVMe SMART interface macOS publishes in IOKit (the app side reads the
// 512 bytes; this file only interprets them). Byte offsets follow the public NVM Express specification ("SMART /
// Health Information" log page); the meaning of each value is written in our own words below.

public struct NVMeHealthLog: Codable, Hashable, Sendable {
    /// Bits of the critical warning byte.
    public struct Warnings: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let spareLow = Warnings(rawValue: 1 << 0)
        public static let temperature = Warnings(rawValue: 1 << 1)
        public static let reliability = Warnings(rawValue: 1 << 2)
        public static let readOnly = Warnings(rawValue: 1 << 3)
        public static let backupFailed = Warnings(rawValue: 1 << 4)
        public static let persistentReadOnly = Warnings(rawValue: 1 << 5)
    }
    public var warnings: Warnings = []
    /// Composite temperature in °C.
    public var temperature: Double?
    public var availableSpare = 0
    public var spareThreshold = 0
    public var percentageUsed = 0
    /// Bytes read and written by the computer (the log counts units of 512,000 bytes).
    public var bytesRead: Double = 0
    public var bytesWritten: Double = 0
    public var hostReads: UInt64 = 0
    public var hostWrites: UInt64 = 0
    public var busyMinutes: UInt64 = 0
    public var powerCycles: UInt64 = 0
    public var powerOnHours: UInt64 = 0
    public var unsafeShutdowns: UInt64 = 0
    public var mediaErrors: UInt64 = 0
    public var errorLogEntries: UInt64 = 0
    public var warningTempMinutes: UInt32 = 0
    public var criticalTempMinutes: UInt32 = 0
    /// Other temperature sensors the drive reports, °C.
    public var sensorTemperatures: [Double] = []
    public init() {}

    /// Life left in percent (the drive's own wear estimate; it may pass 100 % used).
    public var lifeLeft: Int { max(0, 100 - percentageUsed) }

    /// Interprets the 512-byte log page; nil when it is too short or all zero (no answer).
    public static func parse(_ data: Data) -> NVMeHealthLog? {
        let b = [UInt8](data)
        guard b.count >= 200, b.contains(where: { $0 != 0 }) else { return nil }
        func u16(_ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o + 1]) << 8 }
        func u32(_ o: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[o + $1]) << (8 * $1) } }
        /// The low 64 bits of a 128-bit counter, saturated when the high half is used.
        func u128(_ o: Int) -> UInt64 {
            let lo = (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[o + $1]) << (8 * UInt64($1)) }
            let hi = b[(o + 8)..<(o + 16)].contains { $0 != 0 }
            return hi ? .max : lo
        }
        func kelvin(_ k: UInt16) -> Double? { k == 0 || k == 0xFFFF ? nil : Double(k) - 273.15 }
        var h = NVMeHealthLog()
        h.warnings = Warnings(rawValue: b[0] & 0x3F)
        h.temperature = kelvin(u16(1)).map { ($0 * 10).rounded() / 10 }
        h.availableSpare = Int(b[3])
        h.spareThreshold = Int(b[4])
        h.percentageUsed = Int(b[5])
        h.bytesRead = Double(u128(32)) * 512_000
        h.bytesWritten = Double(u128(48)) * 512_000
        h.hostReads = u128(64)
        h.hostWrites = u128(80)
        h.busyMinutes = u128(96)
        h.powerCycles = u128(112)
        h.powerOnHours = u128(128)
        h.unsafeShutdowns = u128(144)
        h.mediaErrors = u128(160)
        h.errorLogEntries = u128(176)
        h.warningTempMinutes = u32(192)
        h.criticalTempMinutes = u32(196)
        if b.count >= 216 { h.sensorTemperatures = (0..<8).compactMap { kelvin(u16(200 + 2 * $0)).map { ($0 * 10).rounded() / 10 } } }
        return h
    }

    /// The model, serial and firmware text from the controller identify data (ASCII, space padded).
    public static func identify(_ data: Data) -> (model: String, serial: String, firmware: String)? {
        let b = [UInt8](data)
        guard b.count >= 72, b.contains(where: { $0 != 0 }) else { return nil }
        func text(_ r: Range<Int>) -> String { String(decoding: b[r].filter { $0 >= 32 && $0 < 127 }, as: UTF8.self).trimmingCharacters(in: .whitespaces) }
        return (text(24..<64), text(4..<24), text(64..<72))
    }
}

/// One value shown in the attribute list, graphed in history and compared for alarms.
public struct DriveAttribute: Equatable, Sendable, Identifiable {
    public enum Level: Int, Comparable, Sendable { case ok, near, over
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }
    public var id: String
    public var title: String
    public var value: Double
    public var text: String
    public var limit: String
    public var level: Level
    /// Graphable over time (counters that only grow are listed but not compared for alarms).
    public var graphable: Bool
}

public enum DriveAttributes {
    /// Keys of the attributes that may be graphed (temperature first).
    public static let graphKeys = ["temperature", "lifeLeft", "availableSpare", "mediaErrors", "bytesWritten", "bytesRead", "powerOnHours", "unsafeShutdowns", "powerCycles"]

    public static func title(_ key: String) -> String {
        switch key {
        case "temperature": return L("Temperature")
        case "lifeLeft": return L("Life left")
        case "availableSpare": return L("Available spare")
        case "mediaErrors": return L("Media errors")
        case "bytesWritten": return L("Data written")
        case "bytesRead": return L("Data read")
        case "powerOnHours": return L("Power-on hours")
        case "unsafeShutdowns": return L("Unsafe shutdowns")
        case "powerCycles": return L("Power-on count")
        default: return key
        }
    }

    public static func format(_ key: String, _ v: Double, fahrenheit: Bool) -> String {
        switch key {
        case "temperature": return DiagFormat.temperature(v, fahrenheit: fahrenheit)
        case "lifeLeft", "availableSpare": return "\(Int(v))%"
        case "bytesWritten", "bytesRead": return SizeText.format(Int64(min(v, 9.2e18)))
        case "powerOnHours": return Lf(L("%@ h"), NumberFormatter.localizedString(from: NSNumber(value: v), number: .decimal))
        default: return NumberFormatter.localizedString(from: NSNumber(value: v), number: .decimal)
        }
    }

    /// Every attribute of a drive with its limit and level; empty when the drive gave no health log.
    public static func list(_ d: DriveInfo, thresholds t: DriveThresholds, fahrenheit: Bool) -> [DriveAttribute] {
        guard let h = d.healthLog else { return [] }
        var out: [DriveAttribute] = []
        func add(_ key: String, _ v: Double, limit: String = "", level: DriveAttribute.Level = .ok, graph: Bool = true) {
            out.append(DriveAttribute(id: key, title: title(key), value: v, text: format(key, v, fahrenheit: fahrenheit), limit: limit, level: level, graphable: graph))
        }
        let crit = h.warnings.subtracting(.temperature)
        out.append(DriveAttribute(id: "warnings", title: L("Critical warnings"), value: Double(h.warnings.rawValue), text: h.warnings.isEmpty ? L("None") : DriveIssues.warningNames(h.warnings).joined(separator: ", "), limit: "", level: crit.isEmpty ? (h.warnings.isEmpty ? .ok : .near) : .over, graphable: false))
        if let temp = h.temperature {
            add("temperature", temp, limit: DiagFormat.temperature(Double(t.alarmTemperature), fahrenheit: fahrenheit), level: temp >= Double(t.alarmTemperature) ? .over : (temp >= Double(t.alarmTemperature) - 5 ? .near : .ok))
        }
        let spare = Double(h.availableSpare)
        add("availableSpare", spare, limit: Lf(L("%d%% (drive's limit)"), h.spareThreshold),
            level: h.availableSpare < h.spareThreshold ? .over : (t.spareIsNear(spare: h.availableSpare, threshold: h.spareThreshold) ? .near : .ok))
        let life = Double(h.lifeLeft)
        let caution = t.lifeCaution ?? 10
        add("lifeLeft", life, limit: "\(caution)%", level: h.lifeLeft == 0 ? .over : (h.lifeLeft <= caution ? .near : .ok))
        add("mediaErrors", Double(h.mediaErrors), limit: "\(t.effectiveMediaErrors)", level: h.mediaErrors >= UInt64(t.effectiveMediaErrors) ? .near : .ok)
        add("bytesWritten", h.bytesWritten)
        add("bytesRead", h.bytesRead)
        add("powerOnHours", Double(h.powerOnHours))
        add("powerCycles", Double(h.powerCycles))
        add("unsafeShutdowns", Double(h.unsafeShutdowns))
        out.append(DriveAttribute(id: "errorLogEntries", title: L("Error log entries"), value: Double(h.errorLogEntries), text: NumberFormatter.localizedString(from: NSNumber(value: h.errorLogEntries), number: .decimal), limit: "", level: .ok, graphable: false))
        out.append(DriveAttribute(id: "busyMinutes", title: L("Busy time"), value: Double(h.busyMinutes), text: Lf(L("%@ min"), NumberFormatter.localizedString(from: NSNumber(value: h.busyMinutes), number: .decimal)), limit: "", level: .ok, graphable: false))
        if h.warningTempMinutes > 0 || h.criticalTempMinutes > 0 {
            out.append(DriveAttribute(id: "hotMinutes", title: L("Time too hot"), value: Double(h.warningTempMinutes + h.criticalTempMinutes), text: Lf(L("%d min warm, %d min critical"), h.warningTempMinutes, h.criticalTempMinutes), limit: "", level: h.criticalTempMinutes > 0 ? .near : .ok, graphable: false))
        }
        for (i, s) in h.sensorTemperatures.enumerated() {
            out.append(DriveAttribute(id: "sensor\(i + 1)", title: Lf(L("Temperature sensor %d"), i + 1), value: s, text: DiagFormat.temperature(s, fahrenheit: fahrenheit), limit: "", level: .ok, graphable: false))
        }
        return out
    }

    /// The values kept in history (only what can change and be graphed).
    public static func values(_ d: DriveInfo) -> [String: Double] {
        var out: [String: Double] = [:]
        if let t = d.temperature { out["temperature"] = t }
        guard let h = d.healthLog else { return out }
        out["lifeLeft"] = Double(h.lifeLeft)
        out["availableSpare"] = Double(h.availableSpare)
        out["mediaErrors"] = Double(h.mediaErrors)
        out["bytesWritten"] = h.bytesWritten
        out["bytesRead"] = h.bytesRead
        out["powerOnHours"] = Double(h.powerOnHours)
        out["unsafeShutdowns"] = Double(h.unsafeShutdowns)
        out["powerCycles"] = Double(h.powerCycles)
        return out
    }
}

/// The issue summary in plain words, worst first.
public enum DriveIssues {
    public static func warningNames(_ w: NVMeHealthLog.Warnings) -> [String] {
        var out: [String] = []
        if w.contains(.spareLow) { out.append(L("spare blocks below the limit")) }
        if w.contains(.temperature) { out.append(L("temperature out of range")) }
        if w.contains(.reliability) { out.append(L("reliability reduced")) }
        if w.contains(.readOnly) { out.append(L("read-only")) }
        if w.contains(.backupFailed) { out.append(L("cache backup failed")) }
        if w.contains(.persistentReadOnly) { out.append(L("memory region read-only")) }
        return out
    }

    public static func lines(_ d: DriveInfo, thresholds t: DriveThresholds) -> [String] {
        var out: [String] = []
        if d.smartStatus.lowercased() == "failing" { out.append(L("macOS reports that this drive is failing. Back it up now and replace it.")) }
        if let h = d.healthLog {
            if h.warnings.contains(.readOnly) || h.warnings.contains(.persistentReadOnly) { out.append(L("The drive has switched to read-only to protect your data. Copy everything off it.")) }
            if h.warnings.contains(.reliability) { out.append(L("The drive reports that its reliability is reduced by errors. Back it up.")) }
            if h.availableSpare < h.spareThreshold { out.append(Lf(L("Spare blocks are at %d%%, below the drive's own limit of %d%%."), h.availableSpare, h.spareThreshold)) }
            else if t.spareIsNear(spare: h.availableSpare, threshold: h.spareThreshold) { out.append(Lf(L("Spare blocks are at %d%%, close to the drive's limit of %d%%."), h.availableSpare, h.spareThreshold)) }
            if h.lifeLeft <= (t.lifeCaution ?? 10) { out.append(Lf(L("The drive has used %d%% of its rated write endurance."), h.percentageUsed)) }
            if h.mediaErrors >= UInt64(t.effectiveMediaErrors) { out.append(Lf(L("The drive recorded %@ media errors (data it couldn't read back correctly)."), NumberFormatter.localizedString(from: NSNumber(value: h.mediaErrors), number: .decimal))) }
            if h.warnings.contains(.temperature) { out.append(L("The drive's temperature is outside its safe range.")) }
            if h.warnings.contains(.backupFailed) { out.append(L("The drive's power-loss protection failed.")) }
        }
        if let temp = d.temperature, temp >= Double(t.alarmTemperature) { out.append(Lf(L("Temperature is at or above the alarm (%d °C)."), t.alarmTemperature)) }
        if out.isEmpty { out.append(d.healthLog == nil && !d.hasSMART ? L("This drive doesn't report its health to macOS.") : L("No problems found.")) }
        return out
    }
}
