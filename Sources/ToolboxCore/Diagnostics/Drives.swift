import Foundation

// Drive health from what macOS tells every app: the disk's own health verdict (SMART status: Verified, Failing, Not
// Supported), its model, firmware, serial, link and capacity, a temperature when a sensor names the drive, and for
// NVMe drives the health log read through IOKit's published NVMe SMART interface (`DriveHealthLog.swift`). The ATA
// attribute table of SATA and USB drives has no public interface, so those drives show the verdict only.

public enum DriveHealth: String, Codable, CaseIterable, Comparable, Sendable {
    case good, caution, bad, unknown
    public var title: String { switch self { case .good: return L("Good"); case .caution: return L("Caution"); case .bad: return L("Bad"); case .unknown: return L("Unknown") } }
    var rank: Int { switch self { case .good: return 0; case .unknown: return 1; case .caution: return 2; case .bad: return 3 } }
    public static func < (a: DriveHealth, b: DriveHealth) -> Bool { a.rank < b.rank }
}

public struct DriveInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var model: String
    public var serial = ""
    public var firmware = ""
    public var interface = ""
    public var linkSpeed = ""
    public var linkWidth = ""
    public var isSSD = true
    public var isInternal = true
    public var isRemovable = false
    public var capacity: Int64 = 0
    public var volumes: [DriveVolume] = []
    /// "Verified", "Failing", "Not Supported" or "".
    public var smartStatus = ""
    public var trim: Bool?
    public var temperature: Double?
    /// Percent of life left, when the drive reports it (NVMe health log).
    public var lifeLeft: Int?
    /// The NVMe health log, when the drive answered.
    public var healthLog: NVMeHealthLog?
    /// The raw bytes behind it, for the report's optional dumps.
    public var rawLog: Data?
    public var rawIdentify: Data?
    public var partitionScheme = ""
    public var features: [String] = []
    public init(id: String, model: String) { self.id = id; self.model = model }

    public var hasSMART: Bool { healthLog != nil || (!smartStatus.isEmpty && smartStatus.lowercased() != "not supported") }

    /// Takes in a health log: life left, temperature when no sensor named the drive.
    public mutating func apply(log: Data, identify: Data?) {
        guard let h = NVMeHealthLog.parse(log) else { return }
        healthLog = h
        rawLog = log
        rawIdentify = identify
        lifeLeft = h.lifeLeft
        if temperature == nil { temperature = h.temperature }
        if let id = identify.flatMap(NVMeHealthLog.identify) {
            if firmware.isEmpty { firmware = id.firmware }
            if serial.isEmpty { serial = id.serial }
        }
    }
    public var mediumTitle: String { isSSD ? L("Solid-state drive") : L("Hard disk") }
    public var volumeNames: String { volumes.map(\.name).filter { !$0.isEmpty }.joined(separator: ", ") }
}

public struct DriveVolume: Codable, Hashable, Sendable {
    public var name: String
    public var mountPoint: String
    public var device: String
    public var total: Int64 = 0
    public var free: Int64 = 0
    public init(name: String, mountPoint: String, device: String, total: Int64 = 0, free: Int64 = 0) { self.name = name; self.mountPoint = mountPoint; self.device = device; self.total = total; self.free = free }
}

/// Per-drive limits (temperature alarm, life caution).
public struct DriveThresholds: Codable, Equatable, Sendable {
    public var alarmTemperature: Int
    public var lifeCaution: Int?
    /// Early warning: caution when the available spare is this many points above the drive's own limit (NVMe).
    public var spareMargin: Int?
    /// Caution once the drive has recorded this many media errors (NVMe).
    public var mediaErrors: Int?
    public init(alarmTemperature: Int, lifeCaution: Int? = nil) { self.alarmTemperature = alarmTemperature; self.lifeCaution = lifeCaution }
    /// 50 °C for hard disks, 60 °C for SSDs; life caution at 10 % only when the drive reports its life.
    public static func defaults(for d: DriveInfo) -> DriveThresholds { DriveThresholds(alarmTemperature: d.isSSD ? 60 : 50, lifeCaution: d.lifeLeft == nil ? nil : 10) }
    public static let temperatureRange = 10...90
    public var effectiveSpareMargin: Int { spareMargin ?? 10 }
    public var effectiveMediaErrors: Int { max(1, mediaErrors ?? 1) }

    /// Early warning for the NVMe spare pool (BUG 32). A spare at or above the drive's limit is healthy; the warning
    /// comes only when the spare has started to drop (below 100 %), is within the margin of the limit, and the limit
    /// leaves room for a margin at all. Apple SSDs report a limit of 99 % with a full pool of 100 %: healthy.
    public func spareIsNear(spare: Int, threshold: Int) -> Bool {
        guard spare >= threshold, spare < 100, threshold + effectiveSpareMargin < 100 else { return false }
        return spare <= threshold + effectiveSpareMargin
    }
}

public enum DriveRules {
    public static func health(_ d: DriveInfo, thresholds t: DriveThresholds) -> DriveHealth {
        if d.smartStatus.lowercased() == "failing" { return .bad }
        if let h = d.healthLog {
            let serious: NVMeHealthLog.Warnings = [.spareLow, .reliability, .readOnly, .backupFailed, .persistentReadOnly]
            if !h.warnings.intersection(serious).isEmpty || h.availableSpare < h.spareThreshold || h.lifeLeft == 0 { return .bad }
            if h.warnings.contains(.temperature) || t.spareIsNear(spare: h.availableSpare, threshold: h.spareThreshold)
                || h.mediaErrors >= UInt64(t.effectiveMediaErrors) || h.lifeLeft <= (t.lifeCaution ?? 10) { return .caution }
            return .good
        }
        switch d.smartStatus.lowercased() {
        case "verified":
            if let life = d.lifeLeft, let c = t.lifeCaution, life <= c { return .caution }
            return .good
        default: return .unknown
        }
    }
    /// Overall: the worst drive.
    public static func overall(_ list: [DriveHealth]) -> DriveHealth { list.max() ?? .unknown }
}

/// A reading saved for a drive, compared with the next one for alarms and history.
public struct DriveReading: Codable, Equatable, Sendable {
    public var date: Date
    public var health: DriveHealth
    public var temperature: Double?
    public var lifeLeft: Int?
    /// Health-log values at this time (`DriveAttributes.values`), for attribute graphs and error alarms.
    public var attributes: [String: Double]?
    public init(date: Date, health: DriveHealth, temperature: Double? = nil, lifeLeft: Int? = nil, attributes: [String: Double]? = nil) { self.date = date; self.health = health; self.temperature = temperature; self.lifeLeft = lifeLeft; self.attributes = attributes }
    public func value(_ key: String) -> Double? {
        switch key {
        case "temperature": return temperature ?? attributes?[key]
        case "lifeLeft": return lifeLeft.map(Double.init) ?? attributes?[key]
        default: return attributes?[key]
        }
    }
}

public struct DriveAlarm: Equatable, Sendable {
    public enum Kind: String, Sendable { case healthWorse, healthBetter, lifeDown, lifeUp, temperature, errorsUp, errorsDown }
    public var kind: Kind
    public var drive: String
    public var text: String
    public var isWarning: Bool { kind == .healthWorse || kind == .lifeDown || kind == .temperature || kind == .errorsUp }
}

/// Alarms on change (health worse or better, life down or up) and a temperature line at most once an hour per drive,
/// all gathered into one notification per check.
public enum DriveAlarms {
    public static func check(_ d: DriveInfo, now: DriveReading, last: DriveReading?, thresholds t: DriveThresholds, lastTemperatureAlarm: Date?, fahrenheit: Bool) -> [DriveAlarm] {
        let who = d.serial.isEmpty ? d.model : "\(d.model) / \(d.serial)"
        var out: [DriveAlarm] = []
        if let last {
            if now.health > last.health && now.health != .good && now.health != .unknown {
                out.append(DriveAlarm(kind: .healthWorse, drive: d.id, text: Lf(L("%@: health got worse [%@] -> [%@]"), who, last.health.title, now.health.title)))
            } else if now.health < last.health && last.health != .unknown {
                out.append(DriveAlarm(kind: .healthBetter, drive: d.id, text: Lf(L("%@: health recovered [%@] -> [%@]"), who, last.health.title, now.health.title)))
            }
            if let a = last.lifeLeft, let b = now.lifeLeft, a != b {
                out.append(DriveAlarm(kind: b < a ? .lifeDown : .lifeUp, drive: d.id, text: Lf(L("%@: life left [%d%%] -> [%d%%]"), who, a, b)))
            }
            if let a = last.attributes?["mediaErrors"], let b = now.attributes?["mediaErrors"], a != b {
                out.append(DriveAlarm(kind: b > a ? .errorsUp : .errorsDown, drive: d.id, text: String(format: b > a ? L("%@: media errors went up [%@] -> [%@]") : L("%@: media errors went down [%@] -> [%@]"), who, String(Int(a)), String(Int(b)))))
            }
        }
        if let temp = now.temperature, temp >= Double(t.alarmTemperature), lastTemperatureAlarm.map({ now.date.timeIntervalSince($0) >= 3600 }) ?? true {
            out.append(DriveAlarm(kind: .temperature, drive: d.id, text: Lf(L("%@: temperature %@ (alarm at %@)"), who, DiagFormat.temperature(temp, fahrenheit: fahrenheit), DiagFormat.temperature(Double(t.alarmTemperature), fahrenheit: fahrenheit))))
        }
        return out
    }
}

/// History per drive: written only when values change, at most every 150 s; the first reading is always kept.
public struct DriveHistory: Codable, Equatable, Sendable {
    public var points: [DriveReading] = []
    public var limit = 2000
    public static let minimumGap: TimeInterval = 150
    public init() {}
    /// Returns true when the reading was written.
    @discardableResult
    public mutating func add(_ r: DriveReading) -> Bool {
        guard let last = points.last else { points.append(r); return true }
        guard r.date.timeIntervalSince(last.date) >= DriveHistory.minimumGap else { return false }
        guard r.health != last.health || r.temperature != last.temperature || r.lifeLeft != last.lifeLeft || (r.attributes ?? [:]) != (last.attributes ?? [:]) else { return false }
        points.append(r)
        if points.count > limit { points.removeFirst(points.count - limit) }
        return true
    }
}

public enum DriveSort: String, Codable, CaseIterable, Sendable { case device, volume
    public var title: String { self == .device ? L("By device") : L("By volume name") }
    public func sorted(_ list: [DriveInfo]) -> [DriveInfo] {
        list.sorted { a, b in
            if a.isInternal != b.isInternal { return a.isInternal }
            switch self {
            case .device: return a.id.localizedStandardCompare(b.id) == .orderedAscending
            case .volume: return (a.volumes.first?.name ?? "~").localizedStandardCompare(b.volumes.first?.name ?? "~") == .orderedAscending
            }
        }
    }
}

public enum DriveReport {
    /// The serial masked with "*" (same length) when hidden.
    public static func serial(_ s: String, hidden: Bool) -> String { hidden ? String(repeating: "*", count: s.count) : s }

    public static func fileName(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMddHHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        return "Drive Report \(f.string(from: date)).txt"
    }

    public static func text(_ drives: [DriveInfo], thresholds: (DriveInfo) -> DriveThresholds, hideSerial: Bool, fahrenheit: Bool, app: String, version: String, os: String, date: Date, rawDumps: Bool = false) -> String {
        var out = ["\(app) \(version) — " + L("Drive report"), "\(L("Date")): \(DiagFormat.dateTime(date))", "\(L("System")): \(os)", ""]
        for (i, d) in drives.enumerated() { out.append(" (\(i + 1)) \(d.model) : \(SizeText.format(d.capacity))") }
        for (i, d) in drives.enumerated() {
            let t = thresholds(d)
            out += ["", "----------------------------------------------------------------------------", " (\(i + 1)) \(d.model)", "----------------------------------------------------------------------------"]
            func line(_ k: String, _ v: String) { if !v.isEmpty { out.append(String(repeating: " ", count: max(0, 18 - k.count)) + k + " : " + v) } }
            line(L("Model"), d.model)
            line(L("Firmware"), d.firmware)
            line(L("Serial number"), serial(d.serial, hidden: hideSerial))
            line(L("Disk size"), SizeText.format(d.capacity))
            line(L("Interface"), d.interface)
            line(L("Link"), [d.linkSpeed, d.linkWidth].filter { !$0.isEmpty }.joined(separator: " "))
            line(L("Medium"), d.mediumTitle)
            line(L("Device"), d.id)
            line(L("Volumes"), d.volumes.map { "\($0.name) (\($0.mountPoint))" }.joined(separator: ", "))
            line(L("TRIM"), d.trim.map { $0 ? L("Supported") : L("Not supported") } ?? "")
            line(L("Features"), d.features.joined(separator: ", "))
            line(L("SMART status"), d.smartStatus.isEmpty ? L("Not reported") : d.smartStatus)
            line(L("Health"), DriveRules.health(d, thresholds: t).title + (d.lifeLeft.map { " (\($0)%)" } ?? ""))
            line(L("Temperature"), d.temperature.map { DiagFormat.temperature($0, fahrenheit: fahrenheit) } ?? "")
            line(L("Alarm at"), DiagFormat.temperature(Double(t.alarmTemperature), fahrenheit: fahrenheit))
            let attrs = DriveAttributes.list(d, thresholds: t, fahrenheit: fahrenheit)
            if !attrs.isEmpty {
                out += ["", "-- " + L("Health log") + " " + String(repeating: "-", count: 60)]
                for a in attrs { line(a.title, a.text + (a.limit.isEmpty ? "" : "  (" + L("limit") + " " + a.limit + ")") + (a.level == .ok ? "" : a.level == .near ? "  " + L("[near limit]") : "  " + L("[over limit]"))) }
            }
            out += ["", "-- " + L("Summary") + " " + String(repeating: "-", count: 60)]
            out += DriveIssues.lines(d, thresholds: t).map { "  " + $0 }
            if rawDumps {
                if let raw = d.rawIdentify, !hideSerial { out += ["", "-- " + L("Identify data") + " " + String(repeating: "-", count: 56), BinaryText.hexDump(raw)] }
                else if d.rawIdentify != nil { out += ["", "-- " + L("Identify data") + ": " + L("left out while serial numbers are hidden")] }
                if let raw = d.rawLog { out += ["", "-- " + L("Health log data") + " " + String(repeating: "-", count: 54), BinaryText.hexDump(raw)] }
            }
        }
        out += ["", L("Health comes from macOS's SMART verdict and, for NVMe drives, the drive's own health log. SATA and USB drives' attribute tables have no public interface.")]
        return out.joined(separator: "\n") + "\n"
    }
}

/// Reading `diskutil` and `system_profiler` output (pure, so tests feed it fixed text).
public enum DriveParse {
    /// `diskutil info -plist diskN` of a whole disk.
    public static func diskutilInfo(_ data: Data) -> DriveInfo? {
        guard let d = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let id = d["DeviceIdentifier"] as? String else { return nil }
        var info = DriveInfo(id: id, model: (d["MediaName"] as? String ?? d["IORegistryEntryName"] as? String ?? id).trimmingCharacters(in: .whitespaces))
        info.isSSD = d["SolidState"] as? Bool ?? true
        info.isInternal = d["Internal"] as? Bool ?? true
        info.isRemovable = (d["Removable"] as? Bool ?? false) || (d["RemovableMediaOrExternalDevice"] as? Bool ?? false)
        info.interface = d["BusProtocol"] as? String ?? ""
        info.capacity = (d["TotalSize"] as? Int64) ?? (d["Size"] as? Int64) ?? Int64(d["TotalSize"] as? Int ?? 0)
        info.smartStatus = d["SMARTStatus"] as? String ?? ""
        info.partitionScheme = d["Content"] as? String ?? ""
        return info
    }

    /// `diskutil list -plist`: whole physical disks (not synthesized APFS containers, not disk images).
    public static func wholeDisks(_ data: Data) -> [String] {
        guard let d = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return [] }
        if let all = d["AllDisksAndPartitions"] as? [[String: Any]] {
            return all.filter { ($0["APFSPhysicalStores"] == nil || $0["Partitions"] != nil) && ($0["APFSVolumes"] == nil) }.compactMap { $0["DeviceIdentifier"] as? String }
        }
        return d["WholeDisks"] as? [String] ?? []
    }

    /// Fills serial, firmware, link and TRIM from `system_profiler SPNVMeDataType SPSerialATADataType -json`, matched by
    /// BSD name.
    public static func profiler(_ data: Data, into drives: inout [DriveInfo]) {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        var flat: [[String: Any]] = []
        func walk(_ v: Any) {
            if let d = v as? [String: Any] {
                if d["bsd_name"] != nil { flat.append(d) }
                for (_, x) in d { walk(x) }
            } else if let a = v as? [Any] { a.forEach(walk) }
        }
        for key in ["SPNVMeDataType", "SPSerialATADataType", "SPUSBDataType", "SPThunderboltDataType"] { if let v = root[key] { walk(v) } }
        for i in drives.indices {
            guard let p = flat.first(where: { $0["bsd_name"] as? String == drives[i].id }) else { continue }
            func s(_ k: String) -> String { (p[k] as? String ?? "").trimmingCharacters(in: .whitespaces) }
            if !s("device_serial").isEmpty { drives[i].serial = s("device_serial") }
            if !s("serial_num").isEmpty && drives[i].serial.isEmpty { drives[i].serial = s("serial_num") }
            if !s("device_revision").isEmpty { drives[i].firmware = s("device_revision") }
            if !s("spsata_revision").isEmpty && drives[i].firmware.isEmpty { drives[i].firmware = s("spsata_revision") }
            if !s("device_model").isEmpty { drives[i].model = s("device_model") }
            if !s("spnvme_linkspeed").isEmpty { drives[i].linkSpeed = s("spnvme_linkspeed") }
            if !s("spnvme_linkwidth").isEmpty { drives[i].linkWidth = s("spnvme_linkwidth") }
            if !s("spsata_negotiated_link_speed").isEmpty { drives[i].linkSpeed = s("spsata_negotiated_link_speed") }
            let trim = s("spnvme_trim_support") + s("spsata_trim_support")
            if !trim.isEmpty { drives[i].trim = trim.lowercased().hasPrefix("yes") }
            let smart = s("smart_status")
            if !smart.isEmpty && drives[i].smartStatus.isEmpty { drives[i].smartStatus = smart }
            if s("spsata_ncq").lowercased().hasPrefix("yes") { drives[i].features.append("NCQ") }
            if !s("spsata_medium_type").isEmpty { drives[i].isSSD = s("spsata_medium_type").lowercased().contains("solid") }
        }
    }

    /// A temperature sensor that names a drive (NAND or SSD).
    public static func temperature(for d: DriveInfo, sensors: [SensorReading]) -> Double? {
        guard d.isInternal && d.isSSD else { return nil }
        let t = sensors.filter { $0.kind == .temperature && ($0.name.localizedCaseInsensitiveContains("nand") || $0.name.localizedCaseInsensitiveContains("ssd")) }.map(\.value)
        return t.max()
    }
}
