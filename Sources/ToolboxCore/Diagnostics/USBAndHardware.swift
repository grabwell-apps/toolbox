import Foundation

// USB devices connected now and seen before (history kept from the first run), and the hardware summary and tree.

public struct USBDevice: Codable, Hashable, Sendable, Identifiable {
    public var id: String { key }
    /// Vendor, product and serial (or the location when there is no serial): the same device keeps its history.
    public var key: String
    public var name: String
    public var vendorName = ""
    public var vendorID: Int = 0
    public var productID: Int = 0
    public var serial = ""
    public var deviceClass: Int = 0
    public var subclass: Int = 0
    public var proto: Int = 0
    public var locationID: UInt32 = 0
    public var speed = ""
    public var busPowerMA: Int?
    public var connected = true
    public var firstSeen: Date?
    public var lastConnected: Date?
    public var lastDisconnected: Date?
    /// Mounted volumes (paths) of a storage device.
    public var volumes: [String] = []
    /// A serial adapter's device file ("/dev/cu.usbserial-…"), shown in the same column as a drive's volume.
    public var serialPort = ""
    public var isHub = false
    public var hasDriver = true
    /// Classes of its interfaces (a composite device's real kinds).
    public var interfaceClasses: [Int] = []
    public var removable = true

    public init(key: String, name: String) { self.key = key; self.name = name }

    public static func makeKey(vendor: Int, product: Int, serial: String, location: UInt32) -> String {
        serial.isEmpty ? String(format: "%04x:%04x@%08x", vendor, product, location) : String(format: "%04x:%04x:", vendor, product) + serial
    }
    public var typeTitle: String { USBClass.title(isHub ? 9 : (deviceClass == 0 ? interfaceClasses.first ?? 0 : deviceClass)) }
    public var isStorage: Bool { deviceClass == 8 || interfaceClasses.contains(8) || !volumes.isEmpty }
    /// "Port 2 on hub 1" from the location id (one nibble per hub level).
    public var locationText: String {
        guard locationID != 0 else { return "" }
        let bus = Int(locationID >> 24)
        var ports: [Int] = []
        var rest = locationID & 0x00FF_FFFF
        for _ in 0..<6 { let n = Int((rest >> 20) & 0xF); if n == 0 { break }; ports.append(n); rest <<= 4; rest &= 0x00FF_FFFF }
        guard let last = ports.last else { return Lf(L("Bus %d"), bus) }
        return ports.count > 1 ? Lf(L("Bus %d, hub %@, port %d"), bus, ports.dropLast().map(String.init).joined(separator: "."), last) : Lf(L("Bus %d, port %d"), bus, last)
    }
    public var driveColumn: String { !volumes.isEmpty ? volumes.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") : serialPort }
}

public enum USBClass {
    public static func title(_ c: Int) -> String {
        switch c {
        case 1: return L("Audio"); case 2: return L("Communication"); case 3: return L("Human interface (HID)"); case 5: return L("Physical")
        case 6: return L("Imaging"); case 7: return L("Printer"); case 8: return L("Mass storage"); case 9: return L("Hub"); case 10: return L("Communication data")
        case 11: return L("Smart card"); case 13: return L("Content security"); case 14: return L("Video"); case 15: return L("Health")
        case 16: return L("Audio/video"); case 17: return L("Billboard"); case 0xDC: return L("Diagnostic"); case 0xE0: return L("Wireless controller")
        case 0xEF: return L("Miscellaneous"); case 0xFE: return L("Application-specific"); case 0xFF: return L("Vendor-specific")
        default: return L("Other")
        }
    }
}

/// Vendor and product names from a `usb.ids` list the user adds (not bundled).
public struct USBIDs: Sendable {
    public var vendors: [Int: String] = [:]
    public var products: [Int: [Int: String]] = [:]
    public init() {}
    public var isLoaded: Bool { !vendors.isEmpty }
    public static func parse(_ text: String) -> USBIDs {
        var ids = USBIDs()
        var vendor: Int?
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if raw.hasPrefix("#") { continue }
            if raw.hasPrefix("C ") { break } // device classes start: the vendor list is done
            if raw.hasPrefix("\t\t") { continue }
            if raw.hasPrefix("\t") {
                let s = raw.dropFirst()
                guard let v = vendor, s.count > 5, let p = Int(s.prefix(4), radix: 16) else { continue }
                ids.products[v, default: [:]][p] = s.dropFirst(4).trimmingCharacters(in: .whitespaces)
            } else {
                guard raw.count > 5, let v = Int(raw.prefix(4), radix: 16) else { vendor = nil; continue }
                vendor = v
                ids.vendors[v] = raw.dropFirst(4).trimmingCharacters(in: .whitespaces)
            }
        }
        return ids
    }
    public func vendor(_ v: Int) -> String? { vendors[v] }
    public func product(_ v: Int, _ p: Int) -> String? { products[v]?[p] }
}

/// The list of devices across plug-ins: connected now plus every device seen before.
public enum USBHistory {
    public struct Change: Equatable, Sendable { public var connected: [USBDevice]; public var disconnected: [USBDevice]; public init(connected: [USBDevice], disconnected: [USBDevice]) { self.connected = connected; self.disconnected = disconnected } }

    /// Merges what is connected now into what was known. The first call (no known list) reports no changes.
    public static func merge(current: [USBDevice], known: [USBDevice], now: Date, firstRun: Bool) -> (list: [USBDevice], change: Change) {
        var byKey = Dictionary(known.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var connected: [USBDevice] = [], disconnected: [USBDevice] = []
        let nowKeys = Set(current.map(\.key))
        for var d in current {
            let old = byKey[d.key]
            d.firstSeen = old?.firstSeen ?? now
            if old?.connected != true {
                d.lastConnected = now
                if !firstRun { connected.append(d) }
            } else { d.lastConnected = old?.lastConnected }
            d.lastDisconnected = old?.lastDisconnected
            d.connected = true
            byKey[d.key] = d
        }
        for (k, var d) in byKey where !nowKeys.contains(k) && d.connected {
            d.connected = false; d.lastDisconnected = now; d.volumes = []; d.serialPort = ""
            byKey[k] = d
            if !firstRun { disconnected.append(d) }
        }
        return (Array(byKey.values), Change(connected: connected, disconnected: disconnected))
    }
}

public struct USBFilter: Codable, Equatable, Sendable {
    public var showDisconnected = true
    public var showWithoutPortOrSerial = true
    public var showWithoutDriver = true
    public var showHubs = false
    public var storageOnly = false
    public var text = ""
    public init() {}
    public func passes(_ d: USBDevice) -> Bool {
        if !showDisconnected && !d.connected { return false }
        if !showWithoutPortOrSerial && d.serial.isEmpty && d.locationID == 0 { return false }
        if !showWithoutDriver && !d.hasDriver { return false }
        if !showHubs && d.isHub { return false }
        if storageOnly && !d.isStorage { return false }
        let t = text.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || d.name.localizedCaseInsensitiveContains(t) || d.vendorName.localizedCaseInsensitiveContains(t) || d.serial.localizedCaseInsensitiveContains(t)
            || String(format: "%04x", d.vendorID).contains(t.lowercased()) || String(format: "%04x", d.productID).contains(t.lowercased())
    }
}

public enum USBColumn: String, Codable, CaseIterable, Sendable {
    case name, vendor, type, connected, drive, serial, vendorID, productID, classCodes, location, speed, power, firstSeen, lastConnected, lastDisconnected
    public var title: String {
        switch self {
        case .name: return L("Device"); case .vendor: return L("Maker"); case .type: return L("Type"); case .connected: return L("Connected")
        case .drive: return L("Drive or port"); case .serial: return L("Serial number"); case .vendorID: return L("Vendor ID"); case .productID: return L("Product ID")
        case .classCodes: return L("Class / subclass / protocol"); case .location: return L("Location"); case .speed: return L("Speed"); case .power: return L("Power")
        case .firstSeen: return L("First seen"); case .lastConnected: return L("Last connected"); case .lastDisconnected: return L("Last disconnected")
        }
    }
    public static let defaults: [USBColumn] = [.name, .vendor, .type, .connected, .drive, .serial, .vendorID, .productID, .lastConnected]

    public func text(_ d: USBDevice, gmt: Bool = false, milliseconds: Bool = false, decodeSerial: Bool = false) -> String {
        func date(_ x: Date?) -> String {
            guard let x else { return "" }
            let f = DateFormatter(); f.dateFormat = milliseconds ? "yyyy-MM-dd HH:mm:ss.SSS" : "yyyy-MM-dd HH:mm:ss"
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = gmt ? TimeZone(identifier: "GMT") : .current
            return f.string(from: x)
        }
        switch self {
        case .name: return d.name
        case .vendor: return d.vendorName
        case .type: return d.typeTitle
        case .connected: return d.connected ? L("Yes") : L("No")
        case .drive: return d.driveColumn
        case .serial: return decodeSerial ? USBSerial.decode(d.serial) : d.serial
        case .vendorID: return String(format: "%04x", d.vendorID)
        case .productID: return String(format: "%04x", d.productID)
        case .classCodes: return String(format: "%02x / %02x / %02x", d.deviceClass, d.subclass, d.proto)
        case .location: return d.locationText
        case .speed: return d.speed
        case .power: return d.busPowerMA.map { "\($0) mA" } ?? ""
        case .firstSeen: return date(d.firstSeen)
        case .lastConnected: return date(d.lastConnected)
        case .lastDisconnected: return date(d.lastDisconnected)
        }
    }
}

/// Sorting by one or more columns (Shift-click adds a second key).
public struct USBSort: Codable, Equatable, Sendable {
    public var keys: [USBColumn] = [.connected, .name]
    public var ascending: [Bool] = [false, true]
    public init() {}
    public mutating func click(_ c: USBColumn, adding: Bool) {
        if adding {
            if let i = keys.firstIndex(of: c) { ascending[i].toggle() } else { keys.append(c); ascending.append(true) }
        } else if keys.first == c { ascending[0].toggle() }
        else { keys = [c]; ascending = [true] }
    }
    public func sorted(_ list: [USBDevice]) -> [USBDevice] {
        list.sorted { a, b in
            for (i, k) in keys.enumerated() {
                let x = sortValue(k, a), y = sortValue(k, b)
                let c = x.localizedStandardCompare(y)
                if c != .orderedSame { return ascending[i] ? c == .orderedAscending : c == .orderedDescending }
            }
            return a.key < b.key
        }
    }
    func sortValue(_ k: USBColumn, _ d: USBDevice) -> String {
        switch k {
        case .connected: return d.connected ? "1" : "0"
        case .firstSeen: return d.firstSeen.map { String(format: "%015.3f", $0.timeIntervalSince1970) } ?? ""
        case .lastConnected: return d.lastConnected.map { String(format: "%015.3f", $0.timeIntervalSince1970) } ?? ""
        case .lastDisconnected: return d.lastDisconnected.map { String(format: "%015.3f", $0.timeIntervalSince1970) } ?? ""
        default: return k.text(d)
        }
    }
}

public enum USBSerial {
    /// Serial numbers stored as hex text ("3132333435") read as text ("12345") when every pair is printable.
    public static func decode(_ s: String) -> String {
        guard s.count >= 4, s.count % 2 == 0, s.allSatisfy(\.isHexDigit) else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16), b >= 32, b < 127 else { return s }
            out.append(Character(UnicodeScalar(b)))
            i = j
        }
        return out
    }
}

public enum USBExport {
    public enum Format: String, CaseIterable, Sendable { case text, tab, table, htmlHorizontal, htmlVertical, xml, csv
        public var title: String {
            switch self { case .text: return L("Text"); case .tab: return L("Tab-separated"); case .table: return L("Table text"); case .htmlHorizontal: return L("HTML (columns across)")
            case .htmlVertical: return L("HTML (one block per device)"); case .xml: return "XML"; case .csv: return "CSV" }
        }
        public var fileExtension: String { switch self { case .htmlHorizontal, .htmlVertical: return "html"; case .xml: return "xml"; case .csv: return "csv"; default: return "txt" } }
    }
    static func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
    public static func render(_ list: [USBDevice], columns: [USBColumn], format: Format, header: Bool = true) -> String {
        let rows = list.map { d in columns.map { $0.text(d) } }
        switch format {
        case .text:
            let w = columns.map(\.title).map(\.count).max() ?? 10
            return rows.map { r in zip(columns, r).map { $0.0.title.padding(toLength: w, withPad: " ", startingAt: 0) + ": " + $0.1 }.joined(separator: "\n") }.joined(separator: "\n" + String(repeating: "=", count: 50) + "\n") + "\n"
        case .tab:
            return ((header ? [columns.map(\.title).joined(separator: "\t")] : []) + rows.map { $0.joined(separator: "\t") }).joined(separator: "\n") + "\n"
        case .table:
            let widths = columns.indices.map { i in max(columns[i].title.count, rows.map { $0[i].count }.max() ?? 0) }
            func line(_ r: [String]) -> String { r.enumerated().map { $0.element.padding(toLength: widths[$0.offset], withPad: " ", startingAt: 0) }.joined(separator: "  ") }
            return ([line(columns.map(\.title)), widths.map { String(repeating: "-", count: $0) }.joined(separator: "  ")] + rows.map(line)).joined(separator: "\n") + "\n"
        case .csv:
            func q(_ s: String) -> String { s.contains(",") || s.contains("\"") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
            return ((header ? [columns.map { q($0.title) }.joined(separator: ",")] : []) + rows.map { $0.map(q).joined(separator: ",") }).joined(separator: "\n") + "\n"
        case .xml:
            var out = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<usb_devices>"]
            for r in rows { out.append("  <item>" + zip(columns, r).map { "<\($0.0.rawValue)>\(esc($0.1))</\($0.0.rawValue)>" }.joined() + "</item>") }
            out.append("</usb_devices>")
            return out.joined(separator: "\n") + "\n"
        case .htmlHorizontal:
            var out = ["<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>USB Devices</title></head><body><table border=\"1\" cellpadding=\"4\">",
                       "<tr>" + columns.map { "<th>\(esc($0.title))</th>" }.joined() + "</tr>"]
            out += rows.map { "<tr>" + $0.map { "<td>\(esc($0))</td>" }.joined() + "</tr>" }
            out.append("</table></body></html>")
            return out.joined(separator: "\n") + "\n"
        case .htmlVertical:
            var out = ["<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>USB Devices</title></head><body>"]
            for r in rows { out.append("<table border=\"1\" cellpadding=\"4\">" + zip(columns, r).map { "<tr><th align=\"left\">\(esc($0.0.title))</th><td>\(esc($0.1))</td></tr>" }.joined() + "</table><br>") }
            out.append("</body></html>")
            return out.joined(separator: "\n") + "\n"
        }
    }
}

/// A command run when a device is plugged in or unplugged, with its details as variables.
public enum USBCommand {
    public static let variables = ["%name%", "%description%", "%volume%", "%serial%", "%vid%", "%pid%", "%type%", "%class%", "%maker%"]
    public static func expand(_ template: String, _ d: USBDevice) -> String {
        let values: [String: String] = ["%name%": d.name, "%description%": d.name + (d.vendorName.isEmpty ? "" : " (\(d.vendorName))"), "%volume%": d.volumes.first ?? "",
                                        "%serial%": d.serial, "%vid%": String(format: "%04x", d.vendorID), "%pid%": String(format: "%04x", d.productID),
                                        "%type%": d.typeTitle, "%class%": String(format: "%02x", d.deviceClass), "%maker%": d.vendorName]
        var s = template
        for (k, v) in values { s = s.replacingOccurrences(of: k, with: v.replacingOccurrences(of: "'", with: "'\\''")) }
        return s
    }
}

/// Speed test of a drive: write then read a test file.
public struct SpeedResult: Equatable, Sendable {
    public var writeMBps: Double
    public var readMBps: Double
    public var writeSamples: [Double] = []
    public var readSamples: [Double] = []
    public init(writeMBps: Double, readMBps: Double, writeSamples: [Double] = [], readSamples: [Double] = []) { self.writeMBps = writeMBps; self.readMBps = readMBps; self.writeSamples = writeSamples; self.readSamples = readSamples }
    public static let requiredFree: Int64 = 100_000_000
    /// Warnings: unstable speeds (samples vary by more than half) or a speed USB can't reach.
    public var warnings: [String] {
        var w: [String] = []
        func unstable(_ s: [Double]) -> Bool { guard let lo = s.min(), let hi = s.max(), hi > 0, s.count >= 3 else { return false }; return lo < hi * 0.5 }
        if unstable(writeSamples) { w.append(L("The write speed was unstable; the result may not be accurate.")) }
        if unstable(readSamples) { w.append(L("The read speed was unstable; the result may not be accurate.")) }
        if readMBps > 4000 || writeMBps > 4000 { w.append(L("The speed is higher than USB allows; the system's cache was probably measured.")) }
        return w
    }
}

/// `usb` on the command line.
public enum USBCLI {
    public struct Request: Equatable, Sendable {
        public var format: USBExport.Format = .table
        public var connectedOnly = false
        public var isConnected: String?
        public var ejectSerial: String?
        public var sortBy: USBColumn?
        public init() {}
    }
    public static func parse(_ args: [String]) throws -> Request {
        var r = Request()
        var i = 0
        func next() throws -> String { i += 1; guard i < args.count else { throw LocksCLI.Failure(message: Lf(L("%@ needs a value."), args[i - 1]), toErrorStream: false) }; return args[i] }
        while i < args.count {
            switch args[i] {
            case "--text": r.format = .text
            case "--tab": r.format = .tab
            case "--csv": r.format = .csv
            case "--xml": r.format = .xml
            case "--html": r.format = .htmlHorizontal
            case "--connected": r.connectedOnly = true
            case "--is-connected": r.isConnected = try next()
            case "--eject": r.ejectSerial = try next()
            case "--sort":
                let v = try next()
                guard let c = USBColumn(rawValue: v) else { throw LocksCLI.Failure(message: Lf(L("Unknown column %@. Columns: %@"), v, USBColumn.allCases.map(\.rawValue).joined(separator: ", ")), toErrorStream: false) }
                r.sortBy = c
            default: throw LocksCLI.Failure(message: Lf(L("Unknown option: %@"), args[i]), toErrorStream: true)
            }
            i += 1
        }
        return r
    }
    /// Exit 0 when a connected device matches the name, serial or vendor:product, else 1.
    public static func isConnected(_ query: String, in list: [USBDevice]) -> Bool {
        let q = query.lowercased()
        return list.contains { d in
            d.connected && (d.name.lowercased() == q || d.serial.lowercased() == q || String(format: "%04x:%04x", d.vendorID, d.productID) == q || d.name.lowercased().contains(q))
        }
    }
}

/// The hardware summary.
public struct HardwareSummary: Codable, Equatable, Sendable {
    public var modelName = ""
    public var modelIdentifier = ""
    public var chip = ""
    public var performanceCores = 0
    public var efficiencyCores = 0
    public var logicalCores = 0
    public var gpuCores: Int?
    public var memory: Int64 = 0
    public var memoryType = ""
    public var serial = ""
    public var osVersion = ""
    public var uptime: Double = 0
    public var displays: [String] = []
    public var storage: [String] = []
    public var firmware = ""
    public init() {}
    public func rows(hideSerial: Bool) -> [(String, String)] {
        var r: [(String, String)] = [(L("Model"), modelName), (L("Model identifier"), modelIdentifier), (L("Chip"), chip)]
        var cores = "\(logicalCores)"
        if performanceCores > 0 || efficiencyCores > 0 { cores += " (" + Lf(L("%d performance and %d efficiency"), performanceCores, efficiencyCores) + ")" }
        r.append((L("Cores"), cores))
        if let g = gpuCores { r.append((L("Graphics cores"), "\(g)")) }
        r.append((L("Memory"), SizeText.format(memory, style: .binary).replacingOccurrences(of: "GiB", with: "GB") + (memoryType.isEmpty ? "" : " \(memoryType)")))
        r.append((L("Serial number"), hideSerial ? String(repeating: "•", count: max(4, serial.count)) : serial))
        r.append((L("macOS"), osVersion))
        if !firmware.isEmpty { r.append((L("System firmware"), firmware)) }
        r.append((L("Up for"), DiagFormat.uptime(uptime)))
        for d in displays { r.append((L("Display"), d)) }
        for s in storage { r.append((L("Storage"), s)) }
        return r.filter { !$0.1.isEmpty }
    }
}

/// A node of the hardware tree (from `system_profiler -json` sections).
public struct HardwareNode: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var value: String
    public var children: [HardwareNode]
    public init(id: String, title: String, value: String = "", children: [HardwareNode] = []) { self.id = id; self.title = title; self.value = value; self.children = children }

    public static let sections: [(String, String)] = [
        ("SPHardwareDataType", L("Computer")), ("SPMemoryDataType", L("Memory")), ("SPDisplaysDataType", L("Graphics and displays")),
        ("SPNVMeDataType", L("NVMe storage")), ("SPSerialATADataType", L("SATA storage")), ("SPUSBDataType", L("USB")), ("SPThunderboltDataType", L("Thunderbolt")),
        ("SPAudioDataType", L("Audio")), ("SPNetworkDataType", L("Network")), ("SPPowerDataType", L("Power")), ("SPBluetoothDataType", L("Bluetooth")),
        ("SPCameraDataType", L("Cameras")), ("SPPCIDataType", L("PCI cards")),
    ]

    /// Builds the tree from `system_profiler -json` output: one category per section, items by `_name`.
    public static func tree(_ data: Data) -> [HardwareNode] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var out: [HardwareNode] = []
        for (key, title) in sections {
            guard let v = root[key] else { continue }
            var kids = nodes(v, path: key)
            // A section with one item that has no real name (Computer's "hardware_overview", Memory's unnamed item,
            // Audio's "coreaudio_device"): its rows are the section's rows.
            if kids.count == 1, let a = v as? [Any], let only = a.first as? [String: Any], isInternalName(only["_name"] as? String) {
                kids = kids[0].children
            }
            if !kids.isEmpty { out.append(HardwareNode(id: key, title: title, children: kids)) }
        }
        return out
    }

    static let keyPrefixes = ["spdisplays_", "spnvme_", "spsata_", "sppower_", "spaudio_", "spusb_", "spbluetooth_", "spcamera_", "sppci_",
                              "coreaudio_", "device_", "_"]
    /// Words system_profiler runs together in its keys.
    static let keyWords: [String: String] = [
        "mtlgpufamilysupport": L("Metal support"), "ndrvs": L("Displays"), "vendor": L("Vendor"), "bus": L("Bus"),
        "device type": L("Type"), "model": L("Model"), "cores": L("Cores"), "vram": L("Video memory"),
        "pixelresolution": L("Pixels"), "pixels": L("Pixels"), "resolution": L("Resolution"), "srate": L("Sample rate"),
        "displayid": L("Display ID"), "number processors": L("Processors"), "transport": L("Transport"),
    ]
    /// Values that are system_profiler's own names rather than text (run 13, BUG 56: "spdisplays_metal4").
    static let valueWords: [String: String] = [
        "builtin": L("Built-in"), "gpu": L("GPU"), "display": L("Display"), "yes": L("Yes"), "no": L("No"),
        "supported": L("Supported"), "not supported": L("Not supported"), "internal": L("Internal"), "external": L("External"),
        "device": L("Audio device"), "on": L("On"), "off": L("Off"), "unknown": L("Unknown"),
    ]

    static func pretty(_ key: String) -> String {
        var k = key
        // Prefixes can stack ("_spdisplays_resolution"): strip until none is left.
        while let p = keyPrefixes.first(where: { k.hasPrefix($0) && k.count > $0.count }) { k = String(k.dropFirst(p.count)) }
        if let r = k.range(of: #"^sp[a-z]+_"#, options: .regularExpression), r.upperBound < k.endIndex { k.removeSubrange(r) }
        if k.hasSuffix("_key") { k = String(k.dropLast(4)) }   // Thunderbolt's "current_speed_key"
        if k.hasSuffix("_tag") { k = String(k.dropLast(4)) }   // Thunderbolt's "receptacle_1_tag" (BUG 64)
        if k.lowercased().hasSuffix("datatype") { return L("Size") }   // Memory's "SPMemoryDataType": its size
        let words = sentence(k)
        return keyWords[words.lowercased()] ?? words
    }

    /// "controller_firmwareVersion", "LowPowerMode", "display-product-id" → "Controller firmware version", "Low power
    /// mode", "Display product id"; words in capitals ("ID", "UUID") stay so.
    static func sentence(_ s: String) -> String {
        let spaced = s.replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: #"([A-Z]+)([A-Z][a-z])"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        let words = spaced.split(separator: " ").map { w -> String in
            if acronyms.contains(w.lowercased()) { return w.uppercased() }
            return w.count > 1 && w == w.uppercased() && w.rangeOfCharacter(from: .letters) != nil ? String(w) : w.lowercased()
        }
        let joined = words.joined(separator: " ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    /// Short words written in capitals (BUG 64 in run 16: "Os loader", "Bsd name", "Ac charger").
    static let acronyms: Set<String> = ["os", "bsd", "smart", "uuid", "uid", "id", "ups", "ac", "dc", "dimm", "usb", "pci", "pcie",
                                        "nvme", "gpu", "cpu", "ssd", "mac", "ip", "dns", "ipv4", "ipv6", "trim", "apfs", "guid", "led"]

    /// Item names system_profiler gives sections that people would call something else.
    static let itemNames: [String: String] = [
        "spbattery_information": L("Battery"), "sppower_information": L("Power settings"),
        "sppower_ac_charger_information": L("Charger"), "sppower_hwconfig_information": L("Hardware configuration"),
        "hardware_overview": L("Overview"),
    ]

    /// An item name that is system_profiler's own (or none at all), not a name people gave the device.
    static func isInternalName(_ name: String?) -> Bool {
        guard let name else { return true }
        return name.range(of: #"^[a-z0-9]+(_[a-z0-9]+)+$"#, options: .regularExpression) != nil || Int(name) != nil
    }

    /// A value or item name as people read it: system_profiler's internal names ("spdisplays_metal4",
    /// "sppci_vendor_Apple", "coreaudio_device") become words; anything else is left as it is.
    public static func readable(_ value: String) -> String {
        if let n = itemNames[value] { return n }
        if value == "TRUE" { return L("Yes") }
        if value == "FALSE" { return L("No") }
        if let m = value.wholeMatch(of: #/receptacle_(\d+)_tag/#) { return Lf(L("Receptacle %@"), String(m.1)) }
        if let m = value.wholeMatch(of: #/thunderboltusb4_bus_(\d+)/#) { return Lf(L("Thunderbolt/USB4 bus %@"), String(m.1)) }
        // "proc 11:0:5:6": processors in all, then performance and efficiency cores.
        if let m = value.wholeMatch(of: #/proc (\d+):(\d+):(\d+):(\d+)/#) {
            return Lf(L("%@ (%@ performance, %@ efficiency)"), String(m.1), String(m.3), String(m.4))
        }
        // Lower-case words joined by "_" ("guid_partition_map_type"): words.
        if value.range(of: #"^[a-z]+(_[a-z]+)+$"#, options: .regularExpression) != nil,
           value.range(of: #"^(sp[a-z]+|coreaudio)_"#, options: .regularExpression) == nil {
            var v = value
            for p in ["attrib_", "receptacle_"] where v.hasPrefix(p) && v.count > p.count { v = String(v.dropFirst(p.count)) }
            var words = v.replacingOccurrences(of: "_", with: " ")
            if let w = valueWords[words] { return w }
            if words.hasSuffix(" type") { words = String(words.dropLast(5)) }
            words = words.split(separator: " ").map { ["guid", "usb", "pci", "nvme", "gpu", "apfs", "mbr"].contains($0) ? $0.uppercased() : String($0) }.joined(separator: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
        guard value.range(of: #"^(sp[a-z]+|coreaudio)_[A-Za-z0-9_]+$"#, options: .regularExpression) != nil else { return value }
        var v = value
        if let r = v.range(of: #"^(sp[a-z]+|coreaudio)_"#, options: .regularExpression) { v.removeSubrange(r) }
        if v.hasPrefix("device_type_") { v = String(v.dropFirst("device_type_".count)) }
        if v.hasPrefix("vendor_") { return String(v.dropFirst("vendor_".count)).replacingOccurrences(of: "_", with: " ") }
        if v.hasPrefix("metal"), let n = Int(v.dropFirst(5)) { return "Metal \(n)" }
        let words = v.replacingOccurrences(of: "_", with: " ")
        if let w = valueWords[words.lowercased()] { return w }
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    static func nodes(_ v: Any, path: String) -> [HardwareNode] {
        if let a = v as? [Any] {
            return a.enumerated().map { i, x in
                let d = x as? [String: Any] ?? [:]
                // An entry keyed by its own name (Bluetooth's devices: [{"Name": {…}}]) is that item.
                if d["_name"] == nil, d.count == 1, let (k, inner) = d.first, inner is [String: Any] {
                    return HardwareNode(id: "\(path)/\(i)", title: k, children: nodes(inner, path: "\(path)/\(i)"))
                }
                let name = (d["_name"] as? String).map(readable) ?? "\(i + 1)"
                return HardwareNode(id: "\(path)/\(i)", title: name, children: nodes(d, path: "\(path)/\(i)"))
            }
        }
        if let d = v as? [String: Any] {
            // An item's "_items" are its children, not a group called "Items".
            let inner = (d["_items"] as? [Any]).map { nodes($0, path: "\(path)/_items") } ?? []
            var seen = Set<String>()
            let rows = d.keys.filter { $0 != "_name" && $0 != "_items" }.sorted().compactMap { k -> HardwareNode? in
                let x = d[k]!
                if x is [Any] || x is [String: Any] { return HardwareNode(id: "\(path)/\(k)", title: pretty(k), children: nodes(x, path: "\(path)/\(k)")) }
                let n = HardwareNode(id: "\(path)/\(k)", title: pretty(k), value: readable("\(x)"))
                // The same fact under two keys ("_spdisplays_pixels" and "spdisplays_pixelresolution"): once.
                return seen.insert(n.title + "\u{0}" + n.value).inserted ? n : nil
            }
            return inner + rows
        }
        return []
    }

    /// Hides values that identify the Mac (serial numbers, UUIDs) when asked.
    public static func masked(_ nodes: [HardwareNode]) -> [HardwareNode] {
        nodes.map { n in
            var n = n
            let t = n.title.lowercased()
            if t.contains("serial") || t.contains("uuid") || t.contains("udid") || t.contains("provisioning") { n.value = String(repeating: "•", count: 8) }
            n.children = masked(n.children)
            return n
        }
    }
}

/// Reports of the hardware tree and sensors.
public enum HardwareReport {
    public enum Format: String, CaseIterable, Sendable { case text, csv, html, xml
        public var fileExtension: String { switch self { case .text: return "txt"; case .csv: return "csv"; case .html: return "html"; case .xml: return "xml" } }
    }
    public static func render(summary: [(String, String)], tree: [HardwareNode], sensors: [SensorReading], format: Format, fahrenheit: Bool) -> String {
        var flat: [(String, String, String)] = summary.map { (L("Summary"), $0.0, $0.1) }
        func walk(_ n: HardwareNode, _ section: String, _ prefix: String) {
            if !n.value.isEmpty { flat.append((section, prefix + n.title, n.value)) }
            for c in n.children { walk(c, section, n.value.isEmpty && !n.children.isEmpty ? prefix + n.title + " › " : prefix) }
        }
        for s in tree { for c in s.children { walk(c, s.title, "") } }
        // Sensors get their own sections ("Sensors › Power"), apart from the hardware's Power (run 15: two "[Power]").
        for r in sensors { flat.append((L("Sensors") + " › " + r.kind.title, r.name, r.text(fahrenheit: fahrenheit))) }
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
        switch format {
        case .text:
            var out: [String] = [], last = ""
            for (s, k, v) in flat { if s != last { out.append(""); out.append("[\(s)]"); last = s }; out.append("\(k): \(v)") }
            return out.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
        case .csv:
            func q(_ s: String) -> String { s.contains(",") || s.contains("\"") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
            return (["Section,Item,Value"] + flat.map { "\(q($0.0)),\(q($0.1)),\(q($0.2))" }).joined(separator: "\n") + "\n"
        case .html:
            var out = ["<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>Hardware</title></head><body>"], last = ""
            for (s, k, v) in flat {
                if s != last { if !last.isEmpty { out.append("</table>") }; out.append("<h2>\(esc(s))</h2><table border=\"1\" cellpadding=\"3\">"); last = s }
                out.append("<tr><th align=\"left\">\(esc(k))</th><td>\(esc(v))</td></tr>")
            }
            if !last.isEmpty { out.append("</table>") }
            out.append("</body></html>")
            return out.joined(separator: "\n") + "\n"
        case .xml:
            return (["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<hardware>"] + flat.map { "  <item section=\"\(esc($0.0))\" name=\"\(esc($0.1))\">\(esc($0.2))</item>" } + ["</hardware>"]).joined(separator: "\n") + "\n"
        }
    }
}
