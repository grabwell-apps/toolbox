import Foundation

// MARK: Settings for the fix-up extras

/// Floating monitor windows, the on-screen overlay, shared readings, Bluetooth batteries and the network meter.
public struct DiagExtraSettings: Codable, Equatable, Sendable {
    public enum Corner: String, Codable, CaseIterable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight
        public var title: String {
            switch self { case .topLeft: return L("Top left"); case .topRight: return L("Top right"); case .bottomLeft: return L("Bottom left"); case .bottomRight: return L("Bottom right") }
        }
    }
    public enum PublicRefresh: String, Codable, CaseIterable, Sendable {
        case off, hourly, twelveHours, daily
        public var title: String {
            switch self { case .off: return L("Off"); case .hourly: return L("Every hour"); case .twelveHours: return L("Every 12 hours"); case .daily: return L("Every day") }
        }
        public var seconds: TimeInterval? {
            switch self { case .off: return nil; case .hourly: return 3600; case .twelveHours: return 43_200; case .daily: return 86_400 }
        }
    }
    /// On-screen overlay (click-through) over other apps.
    public var overlayOn = false
    public var overlayItems: [String] = ["cpu", "memory", "temp"]
    public var overlayCorner: Corner = .topRight
    public var overlayOpacity = 0.85
    public var overlaySize = 13.0
    /// A readings file other tools can read (updated with the readings).
    public var shareFile = false
    /// Bluetooth batteries: warn once when a device drops to this level (0 = never).
    public var bluetoothLow = 20
    /// Network meter: public address lookups (off by default; asks an outside service), change notices.
    public var publicAddress: PublicRefresh = .off
    public var meterNotices = false
    public var connectivityHost = "1.1.1.1"
    public init() {}
}

/// Overlay entries: the built-in readings plus any sensor by its id.
public enum OverlayItem {
    public static let builtIn: [(id: String, title: String)] = [
        ("cpu", L("CPU")), ("memory", L("Memory pressure")), ("gpu", L("GPU")), ("temp", L("Hottest sensor")),
        ("netin", L("Download")), ("netout", L("Upload")), ("diskread", L("Disk read")), ("diskwrite", L("Disk write")), ("battery", L("Battery")),
    ]
    public static func title(_ id: String, sensorName: (String) -> String?) -> String {
        builtIn.first { $0.id == id }?.title ?? sensorName(id) ?? id
    }
}

// MARK: Floating windows

public enum FloatingMonitor: String, CaseIterable, Sendable {
    case cpuUsage, cpuHistory, gpuHistory
    public var title: String {
        switch self { case .cpuUsage: return L("CPU Usage"); case .cpuHistory: return L("CPU History"); case .gpuHistory: return L("GPU History") }
    }
    public var windowName: String { "diag-float-" + rawValue }
}

// MARK: Bluetooth batteries

public struct BluetoothBattery: Equatable, Codable, Sendable, Identifiable {
    public var name: String
    public var kind: String
    public var address: String
    /// Levels by part: "" for a single battery, or Left / Right / Case.
    public var levels: [String: Int]
    public var connected: Bool
    public var id: String { address.isEmpty ? name : address }
    public init(name: String, kind: String = "", address: String = "", levels: [String: Int], connected: Bool = true) {
        self.name = name; self.kind = kind; self.address = address; self.levels = levels; self.connected = connected
    }
    public var lowest: Int? { levels.values.min() }
    public var text: String {
        if let one = levels[""], levels.count == 1 { return "\(one)%" }
        return ["Left", "Right", "Case", ""].compactMap { k in levels[k].map { (k.isEmpty ? "" : BluetoothBatteries.partTitle(k) + " ") + "\($0)%" } }.joined(separator: " · ")
    }
    public var symbol: String {
        let k = (kind + " " + name).lowercased()
        if k.contains("airpods") || k.contains("headphone") || k.contains("headset") { return "airpodspro" }
        if k.contains("mouse") { return "magicmouse" }
        if k.contains("trackpad") { return "rectangle.and.hand.point.up.left" }
        if k.contains("keyboard") { return "keyboard" }
        return "dot.radiowaves.left.and.right"
    }
}

public enum BluetoothBatteries {
    static func partTitle(_ k: String) -> String {
        switch k { case "Left": return L("Left"); case "Right": return L("Right"); case "Case": return L("Case"); default: return "" }
    }

    /// Devices with battery levels from the system profiler's Bluetooth report (JSON form).
    public static func parse(profiler data: Data) -> [BluetoothBattery] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
        var out: [BluetoothBattery] = []
        for s in sections {
            for (key, connected) in [("device_connected", true), ("device_not_connected", false)] {
                for entry in (s[key] as? [[String: Any]]) ?? [] {
                    for (name, value) in entry {
                        guard let d = value as? [String: Any] else { continue }
                        var levels: [String: Int] = [:]
                        for (k, part) in [("device_batteryLevelMain", ""), ("device_batteryLevel", ""), ("device_batteryLevelLeft", "Left"),
                                          ("device_batteryLevelRight", "Right"), ("device_batteryLevelCase", "Case")] {
                            if let v = d[k] as? String, let n = Int(v.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) { levels[part] = n }
                            else if let n = d[k] as? Int { levels[part] = n }
                        }
                        guard !levels.isEmpty else { continue }
                        out.append(BluetoothBattery(name: name, kind: d["device_minorType"] as? String ?? "", address: d["device_address"] as? String ?? "",
                                                    levels: levels, connected: connected))
                    }
                }
            }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Apple's own keyboards, mice and trackpads report their level in the I/O registry (key names are a hypothesis).
    public static func fromRegistry(_ entries: [[String: Any]]) -> [BluetoothBattery] {
        entries.compactMap { e in
            guard let level = (e["BatteryPercent"] as? Int) ?? (e["BatteryPercent"] as? NSNumber)?.intValue else { return nil }
            let name = e["Product"] as? String ?? L("Bluetooth device")
            return BluetoothBattery(name: name, kind: name, address: (e["DeviceAddress"] as? String) ?? "", levels: ["": level])
        }
    }

    /// One list: the profiler's devices, plus registry devices it doesn't name (matched by address, then name).
    public static func merge(_ a: [BluetoothBattery], _ b: [BluetoothBattery]) -> [BluetoothBattery] {
        var out = a
        for x in b where !out.contains(where: { (!x.address.isEmpty && $0.address.lowercased().replacingOccurrences(of: "-", with: ":") == x.address.lowercased().replacingOccurrences(of: "-", with: ":")) || $0.name == x.name }) {
            out.append(x)
        }
        return out
    }

    /// Connected devices that dropped to the threshold and weren't warned about yet; `warned` keeps the ids warned
    /// (a device is warned again only after it was charged above the threshold).
    public static func lowOnes(_ list: [BluetoothBattery], threshold: Int, warned: inout Set<String>) -> [BluetoothBattery] {
        guard threshold > 0 else { return [] }
        var out: [BluetoothBattery] = []
        for d in list where d.connected {
            guard let l = d.lowest else { continue }
            if l <= threshold { if !warned.contains(d.id) { warned.insert(d.id); out.append(d) } }
            else { warned.remove(d.id) }
        }
        return out
    }
}

// MARK: Shared readings file

/// What the readings file holds (JSON, rewritten with each reading).
public struct ReadingsSnapshot: Codable, Equatable, Sendable {
    public struct Sensor: Codable, Equatable, Sendable {
        public var id, name, kind: String
        public var value: Double
        public var text: String
        public init(id: String, name: String, kind: String, value: Double, text: String) { self.id = id; self.name = name; self.kind = kind; self.value = value; self.text = text }
    }
    public var date: Date
    public var cpuPercent: Double
    public var corePercents: [Double]
    public var memoryUsedBytes: Int64
    public var memoryTotalBytes: Int64
    public var memoryPressurePercent: Double
    public var gpuPercent: Double?
    public var networkInBytesPerSecond: Double
    public var networkOutBytesPerSecond: Double
    public var diskReadBytesPerSecond: Double
    public var diskWriteBytesPerSecond: Double
    public var batteryPercent: Int?
    public var sensors: [Sensor]
    public var bluetooth: [BluetoothBattery]
    public init(date: Date, cpuPercent: Double, corePercents: [Double], memoryUsedBytes: Int64, memoryTotalBytes: Int64, memoryPressurePercent: Double,
                gpuPercent: Double?, networkInBytesPerSecond: Double, networkOutBytesPerSecond: Double, diskReadBytesPerSecond: Double,
                diskWriteBytesPerSecond: Double, batteryPercent: Int?, sensors: [Sensor], bluetooth: [BluetoothBattery]) {
        self.date = date; self.cpuPercent = cpuPercent; self.corePercents = corePercents; self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes; self.memoryPressurePercent = memoryPressurePercent; self.gpuPercent = gpuPercent
        self.networkInBytesPerSecond = networkInBytesPerSecond; self.networkOutBytesPerSecond = networkOutBytesPerSecond
        self.diskReadBytesPerSecond = diskReadBytesPerSecond; self.diskWriteBytesPerSecond = diskWriteBytesPerSecond
        self.batteryPercent = batteryPercent; self.sensors = sensors; self.bluetooth = bluetooth
    }
    public func encoded() -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        return (try? e.encode(self)) ?? Data()
    }
    public static func decode(_ d: Data) -> ReadingsSnapshot? {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ReadingsSnapshot.self, from: d)
    }
}

// MARK: Power schedule (pmset repeat)

public struct PowerSchedule: Equatable, Sendable {
    public enum StartKind: String, CaseIterable, Sendable {
        case wake, poweron, wakeorpoweron
        public var title: String { switch self { case .wake: return L("Wake"); case .poweron: return L("Start up"); case .wakeorpoweron: return L("Start up or wake") } }
    }
    public enum StopKind: String, CaseIterable, Sendable {
        case sleep, shutdown, restart
        public var title: String { switch self { case .sleep: return L("Sleep"); case .shutdown: return L("Shut down"); case .restart: return L("Restart") } }
    }
    public struct Event: Equatable, Sendable {
        public var kind: String
        /// Minutes after midnight.
        public var minutes: Int
        /// pmset's day letters: M T W R F S U.
        public var days: String
        public init(kind: String, minutes: Int, days: String) { self.kind = kind; self.minutes = minutes; self.days = days }
    }
    public var start: Event?
    public var stop: Event?
    public init(start: Event? = nil, stop: Event? = nil) { self.start = start; self.stop = stop }

    public static let everyDay = "MTWRFSU", weekdays = "MTWRF", weekends = "SU"

    /// The repeating events from `pmset -g sched` (one start kind and one stop kind at a time).
    public static func parse(_ text: String) -> PowerSchedule {
        var s = PowerSchedule()
        var inRepeating = false
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("repeating power events") { inRepeating = true; continue }
            if line.lowercased().hasPrefix("scheduled power events") { inRepeating = false; continue }
            guard inRepeating, let at = line.range(of: " at ") else { continue }
            let kind = String(line[..<at.lowerBound]).lowercased()
            let rest = line[at.upperBound...].split(separator: " ", maxSplits: 1).map(String.init)
            guard let time = rest.first, let m = minutes(time) else { continue }
            let tail = rest.count > 1 ? rest[1].lowercased() : "every day"
            let days: String
            if tail.contains("every day") { days = everyDay } else if tail.contains("weekdays") { days = weekdays } else if tail.contains("weekends") { days = weekends }
            else { days = tail.uppercased().filter { "MTWRFSU".contains($0) } }
            let e = Event(kind: kind, minutes: m, days: days.isEmpty ? everyDay : days)
            if StartKind(rawValue: kind) != nil || kind == "wakepoweron" { s.start = Event(kind: kind == "wakepoweron" ? "wakeorpoweron" : kind, minutes: m, days: e.days) }
            else if StopKind(rawValue: kind) != nil { s.stop = e }
        }
        return s
    }

    /// "8:00AM", "23:30", "11:00:00PM" → minutes after midnight.
    static func minutes(_ t: String) -> Int? {
        let up = t.uppercased()
        let pm = up.hasSuffix("PM"), am = up.hasSuffix("AM")
        let parts = up.replacingOccurrences(of: "AM", with: "").replacingOccurrences(of: "PM", with: "").split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2, var h = parts.first, (0..<60).contains(parts[1]) else { return nil }
        if pm && h < 12 { h += 12 }
        if am && h == 12 { h = 0 }
        guard (0..<24).contains(h) else { return nil }
        return h * 60 + parts[1]
    }

    /// The arguments for `pmset repeat …` (or `repeat cancel` when nothing is scheduled).
    public var arguments: [String] {
        guard start != nil || stop != nil else { return ["repeat", "cancel"] }
        var a = ["repeat"]
        for e in [start, stop].compactMap({ $0 }) {
            a += [e.kind, e.days.isEmpty ? Self.everyDay : e.days, String(format: "%02d:%02d:00", e.minutes / 60, e.minutes % 60)]
        }
        return a
    }

    public static func daysTitle(_ d: String) -> String {
        switch d {
        case everyDay: return L("Every day")
        case weekdays: return L("Weekdays")
        case weekends: return L("Weekends")
        default:
            let names = [("M", L("Mon")), ("T", L("Tue")), ("W", L("Wed")), ("R", L("Thu")), ("F", L("Fri")), ("S", L("Sat")), ("U", L("Sun"))]
            return names.filter { d.contains($0.0) }.map(\.1).joined(separator: " ")
        }
    }
}

// MARK: Network meter

public struct MeterTotals: Codable, Equatable, Sendable {
    public var bytesIn: Double = 0
    public var bytesOut: Double = 0
    public var since: Date
    public init(since: Date) { self.since = since }
    public mutating func add(inRate: Double, outRate: Double, seconds: Double) {
        guard seconds > 0, seconds < 600 else { return }
        bytesIn += max(0, inRate) * seconds; bytesOut += max(0, outRate) * seconds
    }
}

public enum Connectivity {
    public struct Result: Equatable, Sendable { public var average: Double; public var jitter: Double; public var lost: Int; public var tries: Int }
    /// Round-trip times in milliseconds (nil = no answer): average, jitter (mean change between tries), losses.
    public static func summary(_ samples: [Double?]) -> Result {
        let ok = samples.compactMap { $0 }
        let avg = ok.isEmpty ? 0 : ok.reduce(0, +) / Double(ok.count)
        var diffs: [Double] = []
        for i in ok.indices.dropFirst() { diffs.append(abs(ok[i] - ok[i - 1])) }
        let jitter = diffs.isEmpty ? 0 : diffs.reduce(0, +) / Double(diffs.count)
        return Result(average: avg, jitter: jitter, lost: samples.count - ok.count, tries: samples.count)
    }
}

public enum PublicAddress {
    /// `{"ip": "…", "country": "DE"}` (ipinfo-style answers) → address and country code.
    public static func parse(_ d: Data) -> (address: String, country: String)? {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let ip = o["ip"] as? String, !ip.isEmpty else { return nil }
        return (ip, (o["country"] as? String) ?? "")
    }
    public static func countryName(_ code: String) -> String {
        code.isEmpty ? "" : (Locale.current.localizedString(forRegionCode: code) ?? code)
    }
}

/// What the meter compares between readings to give notices.
public struct MeterState: Equatable, Sendable {
    public var addresses: [String]
    public var connected: Bool
    public var wifi: String?
    public var vpn: Bool
    public init(addresses: [String], connected: Bool, wifi: String?, vpn: Bool) { self.addresses = addresses; self.connected = connected; self.wifi = wifi; self.vpn = vpn }

    public static func notices(_ old: MeterState, _ new: MeterState) -> [String] {
        var out: [String] = []
        if old.connected != new.connected { out.append(new.connected ? L("The Mac is connected to the network again.") : L("The Mac lost its network connection.")) }
        if old.wifi != new.wifi, new.connected {
            if let w = new.wifi { out.append(Lf(L("Wi-Fi changed to “%@”."), w)) } else if old.wifi != nil { out.append(L("Wi-Fi disconnected.")) }
        }
        if old.vpn != new.vpn { out.append(new.vpn ? L("A VPN connected.") : L("The VPN disconnected.")) }
        if Set(old.addresses) != Set(new.addresses), new.connected, old.connected {
            out.append(Lf(L("The Mac's address changed: %@."), new.addresses.joined(separator: ", ")))
        }
        return out
    }
}

public struct WiFiDetails: Equatable, Sendable {
    public var network: String?
    public var channel: Int?
    public var band: String
    public var signal: Int
    public var noise: Int
    public var rate: Double
    public var interface: String
    public init(network: String?, channel: Int?, band: String = "", signal: Int, noise: Int, rate: Double, interface: String) {
        self.network = network; self.channel = channel; self.band = band; self.signal = signal; self.noise = noise; self.rate = rate; self.interface = interface
    }
    public var rows: [(String, String)] {
        [(L("Network"), network ?? L("Hidden: needs Location permission")), (L("Channel"), channel.map { band.isEmpty ? "\($0)" : "\($0) (\(band))" } ?? "—"),
         (L("Signal"), "\(signal) dBm"), (L("Noise"), "\(noise) dBm"), (L("Rate"), Lf(L("%.0f Mbit/s"), rate))]
    }
}

// MARK: Desktop shortcut for a device action

public enum DeviceShortcut {
    /// A Finder web-location file whose link asks the app to eject a volume.
    public static func webloc(url: URL) -> Data {
        let plist: [String: Any] = ["URL": url.absoluteString]
        return (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? Data()
    }
    public static func ejectURL(scheme: String, volume: String) -> URL? {
        var c = URLComponents()
        c.scheme = scheme; c.host = "run"; c.path = "/system/eject"
        c.queryItems = [URLQueryItem(name: "arg00", value: volume)]
        return c.url
    }
    public static func fileName(volume: String) -> String {
        Lf(L("Eject %@"), (volume as NSString).lastPathComponent.replacingOccurrences(of: "/", with: "-")) + ".webloc"
    }
}

// MARK: Offline system and other users' launch items

public enum OfflineSystem {
    /// Home folders on a mounted system disk (Shared and hidden folders left out).
    public static func homes(volume: String, list: (String) -> [String]) -> [String] {
        let users = (volume as NSString).appendingPathComponent("Users")
        return list(users).filter { !$0.hasPrefix(".") && $0 != "Shared" && $0 != "Guest" }.sorted().map { (users as NSString).appendingPathComponent($0) }
    }

    /// The admin command that copies other users' launch agents into `folder` (owned by `uid` afterwards).
    public static func copyCommand(into folder: String, me: String, uid: UInt32) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return "mkdir -p \(q(folder)); for u in /Users/*; do n=$(basename \"$u\"); if [ \"$n\" != \(q(me)) ] && [ -d \"$u/Library/LaunchAgents\" ]; then "
            + "mkdir -p \(q(folder))/\"$n\"; cp \"$u\"/Library/LaunchAgents/*.plist \(q(folder))/\"$n\"/ 2>/dev/null; fi; done; chown -R \(uid) \(q(folder)); echo done"
    }
}
