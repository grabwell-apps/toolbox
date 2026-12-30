import Foundation

// What the network scanner scans: typed ranges, this Mac's subnets, random addresses, text files, and port lists.

/// One network interface of this Mac (IPv4).
public struct NetInterface: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var name: String
    public var kind: String
    public var address: String
    public var prefix: Int
    public var isUp: Bool
    public var mac: String
    public init(name: String, kind: String = "", address: String, prefix: Int, isUp: Bool = true, mac: String = "") {
        self.name = name; self.kind = kind; self.address = address; self.prefix = prefix; self.isUp = isUp; self.mac = mac
    }
    public var id: String { name + "/" + address }
    public var block: ClosedRange<UInt32>? { IPText.v4(address).map { AddressRanges.block($0, prefix: prefix) } }
    public var title: String { "\(kind.isEmpty ? name : "\(kind) (\(name))")  \(address)/\(prefix)" }
    /// The first active, non-loopback interface with a private address is the one to pre-fill.
    public static func preferred(_ list: [NetInterface]) -> NetInterface? {
        let usable = list.filter { $0.isUp && !$0.address.hasPrefix("127.") && !$0.address.hasPrefix("169.254.") && $0.prefix >= 8 && $0.prefix <= 30 }
        return usable.first { $0.name == "en0" } ?? usable.first
    }
}

public enum RangeError: Error, LocalizedError, Equatable {
    case empty, invalidAddress(String), invalidRange(String), invalidMask(String), unknownHost(String), mixed, tooMany(Int)
    public var errorDescription: String? {
        switch self {
        case .empty: return L("Type the addresses to scan.")
        case .invalidAddress(let s): return Lf(L("“%@” isn't a valid address."), s)
        case .invalidRange(let s): return Lf(L("“%@” isn't a valid range (the start must come before the end)."), s)
        case .invalidMask(let s): return Lf(L("“%@” isn't a valid netmask (use /24 or 255.255.255.0)."), s)
        case .unknownHost(let s): return Lf(L("Can't find the host “%@”."), s)
        case .mixed: return L("IPv4 and IPv6 addresses can't be mixed in one scan.")
        case .tooMany(let n): return Lf(L("That's %@ addresses; scan at most %@ at once."), Self.number(n), Self.number(AddressRanges.maxAddresses))
        }
    }
    static func number(_ n: Int) -> String { NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal) }
}

/// The addresses of one scan.
public struct ScanTargets: Equatable, Sendable {
    public var v4: [ClosedRange<UInt32>] = []
    public var v6: [[UInt8]] = []
    /// Extra ports for some addresses (from "address:port" lines of a file).
    public var extraPorts: [String: [Int]] = [:]
    public init() {}

    public var count: Int { v4.reduce(0) { $0 + Int($1.upperBound - $1.lowerBound) + 1 } + v6.count }
    public var isEmpty: Bool { count == 0 }

    /// Every address in order, without repeats.
    public func addresses(skip: (UInt32) -> Bool = { _ in false }) -> [String] {
        var seen = Set<UInt32>()
        var out: [String] = []
        for r in v4 {
            var a = r.lowerBound
            while true {
                if !skip(a), seen.insert(a).inserted { out.append(IPText.v4String(a)) }
                if a == r.upperBound { break }
                a += 1
            }
        }
        var seen6 = Set<[UInt8]>()
        for b in v6 where seen6.insert(b).inserted { out.append(IPText.v6String(b)) }
        return out
    }

    /// For the window title, the summary and saved results.
    public var description: String {
        let parts = v4.map { AddressRanges.text($0) } + v6.map { IPText.v6String($0) }
        return parts.joined(separator: ", ")
    }

    public var lastV4: UInt32? { v4.map(\.upperBound).max() }
}

public enum AddressRanges {
    public static let maxAddresses = 1 << 20

    public static func block(_ a: UInt32, prefix: Int) -> ClosedRange<UInt32> {
        let p = max(0, min(32, prefix))
        let mask: UInt32 = p == 0 ? 0 : ~UInt32(0) << UInt32(32 - p)
        return (a & mask)...(a | ~mask)
    }

    /// x.x.x.0 – x.x.x.255.
    public static func widen(_ a: UInt32) -> ClosedRange<UInt32> { (a & 0xFFFF_FF00)...(a | 0xFF) }

    /// "24", "/24" or "255.255.255.0" → 24 (contiguous masks only).
    public static func prefix(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let n = Int(t) { return (0...32).contains(n) ? n : nil }
        guard let m = IPText.v4(t) else { return nil }
        let ones = m.nonzeroBitCount
        let expected: UInt32 = ones == 0 ? 0 : ~UInt32(0) << UInt32(32 - ones)
        return m == expected ? ones : nil
    }

    public static func maskText(_ prefix: Int) -> String { IPText.v4String(prefix == 0 ? 0 : ~UInt32(0) << UInt32(32 - prefix)) }

    /// "192.168.1.0-255" when only the last part differs, else "a - b".
    public static func text(_ r: ClosedRange<UInt32>) -> String {
        if r.lowerBound == r.upperBound { return IPText.v4String(r.lowerBound) }
        if r.lowerBound >> 8 == r.upperBound >> 8 { return "\(IPText.v4String(r.lowerBound))-\(r.upperBound & 255)" }
        return "\(IPText.v4String(r.lowerBound))-\(IPText.v4String(r.upperBound))"
    }

    /// Parses what the user typed: items separated by commas (or new lines), each a single address, a range
    /// ("192.168.0.1-100", "10.0.0.1-10.0.1.255"), a block ("192.168.0.0/24", "/255.255.255.0"), a host name
    /// (looked up), or an IPv6 address or a range within the last 16 bits.
    public static func parse(_ text: String, resolve: (String) -> String?) throws -> ScanTargets {
        var t = ScanTargets()
        let items = text.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !items.isEmpty else { throw RangeError.empty }
        for item in items {
            if let slash = item.firstIndex(of: "/") {
                let left = String(item[..<slash]).trimmingCharacters(in: .whitespaces)
                let maskText = String(item[item.index(after: slash)...])
                guard let p = prefix(maskText) else { throw RangeError.invalidMask(maskText) }
                let a = try v4Address(left, resolve: resolve)
                t.v4.append(block(a, prefix: p))
                continue
            }
            if item.contains(":") {
                let parts = item.components(separatedBy: "-").map { $0.trimmingCharacters(in: .whitespaces) }
                guard let a = IPText.v6(parts[0]) else { throw RangeError.invalidAddress(parts[0]) }
                if parts.count == 1 { t.v6.append(a); continue }
                guard parts.count == 2, let b = IPText.v6(parts[1]), a.prefix(14) == b.prefix(14) else { throw RangeError.invalidRange(item) }
                let lo = Int(a[14]) << 8 | Int(a[15]), hi = Int(b[14]) << 8 | Int(b[15])
                guard lo <= hi else { throw RangeError.invalidRange(item) }
                for v in lo...hi { var c = a; c[14] = UInt8(v >> 8); c[15] = UInt8(v & 255); t.v6.append(c) }
                continue
            }
            if let dash = item.firstIndex(of: "-"), IPText.v4(String(item[..<dash]).trimmingCharacters(in: .whitespaces)) != nil {
                let left = String(item[..<dash]).trimmingCharacters(in: .whitespaces)
                let right = String(item[item.index(after: dash)...]).trimmingCharacters(in: .whitespaces)
                let a = IPText.v4(left)!
                let b: UInt32
                if let n = UInt32(right), n <= 255 { b = (a & 0xFFFF_FF00) | n }
                else if let full = IPText.v4(right) { b = full }
                else { throw RangeError.invalidRange(item) }
                guard a <= b else { throw RangeError.invalidRange(item) }
                t.v4.append(a...b)
                continue
            }
            let single = try v4Address(item, resolve: resolve)
            t.v4.append(single...single)
        }
        if !t.v4.isEmpty && !t.v6.isEmpty { throw RangeError.mixed }
        let n = t.count
        if n > maxAddresses { throw RangeError.tooMany(n) }
        return t
    }

    static func v4Address(_ s: String, resolve: (String) -> String?) throws -> UInt32 {
        if let a = IPText.v4(s) { return a }
        if s.first?.isNumber == true && s.allSatisfy({ $0.isNumber || $0 == "." }) { throw RangeError.invalidAddress(s) }
        guard HostName.isValid(s) else { throw RangeError.invalidAddress(s) }
        guard let r = resolve(s), let a = IPText.v4(r) else { throw RangeError.unknownHost(s) }
        return a
    }

    /// Network and broadcast addresses: of this Mac's subnets on the local network, else every .0 and .255.
    public static func isNetworkOrBroadcast(_ a: UInt32, local: [ClosedRange<UInt32>]) -> Bool {
        if let r = local.first(where: { $0.contains(a) }) { return r.count > 2 && (a == r.lowerBound || a == r.upperBound) }
        let last = a & 255
        return last == 0 || last == 255
    }

    /// The whole range lies on this Mac's subnets (then an ARP answer counts as alive).
    public static func isLocal(_ t: ScanTargets, local: [ClosedRange<UInt32>]) -> Bool {
        !t.v4.isEmpty && t.v4.allSatisfy { r in local.contains { $0.contains(r.lowerBound) && $0.contains(r.upperBound) } }
    }
}

/// Random addresses within a block, for sampling a large network.
public enum RandomAddresses {
    public static func make(base: UInt32, prefix: Int, count: Int, seed: UInt64) -> [UInt32] {
        let r = AddressRanges.block(base, prefix: prefix)
        let size = r.count
        let n = max(0, min(count, size, AddressRanges.maxAddresses))
        var gen = SeededRandom(seed: seed)
        if n * 2 > size {
            var all = Array(0..<size).map { r.lowerBound + UInt32($0) }
            for i in stride(from: all.count - 1, to: 0, by: -1) { all.swapAt(i, Int(gen.next() % UInt64(i + 1))) }
            return Array(all.prefix(n))
        }
        var seen = Set<UInt32>(), out: [UInt32] = []
        while out.count < n {
            let a = r.lowerBound + UInt32(gen.next() % UInt64(size))
            if seen.insert(a).inserted { out.append(a) }
        }
        return out
    }
}

/// A small reproducible generator (tests pass a seed; the app passes the time).
public struct SeededRandom {
    var state: UInt64
    public init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    public mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

/// Addresses and host names taken from any text file: addresses anywhere in a line ("address:port" adds that
/// port), and lines that are just a host name (looked up). Repeats are merged.
public enum ScanFileSource {
    public struct Result: Equatable, Sendable {
        public var targets = ScanTargets()
        public var warnings: [String] = []
    }

    public enum FileError: Error, LocalizedError, Equatable {
        case empty, noAddresses
        public var errorDescription: String? {
            switch self {
            case .empty: return L("The file is empty.")
            case .noAddresses: return L("No addresses were found in the file.")
            }
        }
    }

    public static func extract(_ text: String, resolve: (String) -> String?) throws -> Result {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FileError.empty }
        var r = Result()
        var seen = Set<UInt32>()
        let ipPattern = try! NSRegularExpression(pattern: #"(?<![\d.])(\d{1,3}(?:\.\d{1,3}){3})(?::(\d{1,5}))?(?![\d.])"#)
        for (n, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let ns = line as NSString
            var found = false
            for m in ipPattern.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                guard let a = IPText.v4(ns.substring(with: m.range(at: 1))) else { continue }
                found = true
                if seen.insert(a).inserted { r.targets.v4.append(a...a) }
                if m.range(at: 2).location != NSNotFound, let p = Int(ns.substring(with: m.range(at: 2))), (1...65535).contains(p) {
                    let key = IPText.v4String(a)
                    if !(r.targets.extraPorts[key] ?? []).contains(p) { r.targets.extraPorts[key, default: []].append(p) }
                }
            }
            if found { continue }
            let word = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
            let hostPart = word.split(separator: ":").first.map(String.init) ?? word
            guard hostPart.contains("."), HostName.isValid(hostPart) else { continue }
            if let ip = resolve(hostPart), let a = IPText.v4(ip) {
                if seen.insert(a).inserted { r.targets.v4.append(a...a) }
            } else {
                r.warnings.append(Lf(L("Line %d: can't find the host “%@” (skipped)."), n + 1, hostPart))
            }
        }
        if r.targets.isEmpty { throw FileError.noAddresses }
        return r
    }
}

/// Port lists: "1-3,5,10-15".
public enum PortList {
    public struct PortError: Error, LocalizedError, Equatable {
        public var item: String
        public var errorDescription: String? { Lf(L("“%@” isn't a valid port or port range (1–65535)."), item) }
    }

    public static func parse(_ s: String) throws -> [Int] {
        var out = Set<Int>()
        for raw in s.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }) {
            let item = String(raw)
            let parts = item.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            guard (1...2).contains(parts.count), let a = Int(parts[0]), (1...65535).contains(a) else { throw PortError(item: item) }
            let b = parts.count == 2 ? Int(parts[1]) ?? -1 : a
            guard (1...65535).contains(b), a <= b else { throw PortError(item: item) }
            out.formUnion(a...b)
        }
        return out.sorted()
    }

    public static func text(_ ports: [Int]) -> String {
        var parts: [String] = []
        var i = 0
        let s = Array(Set(ports)).sorted()
        while i < s.count {
            var j = i
            while j + 1 < s.count && s[j + 1] == s[j] + 1 { j += 1 }
            parts.append(j > i ? "\(s[i])-\(s[j])" : "\(s[i])")
            i = j + 1
        }
        return parts.joined(separator: ",")
    }

    /// Ports most devices on a home or office network answer on.
    /// Ready-made port lists for the settings' "Common" menu.
    public static let presets: [(String, String)] = [
        (L("Web"), "80,443,8080"),
        (L("Web and file sharing"), "80,443,445,548,8080"),
        (L("Common services"), "21,22,23,25,53,80,110,139,143,443,445,548,631,993,995,3389,5900,8080"),
        (L("Well-known ports"), "1-1024"),
    ]

    public static let wellKnown = [21, 22, 23, 25, 53, 80, 110, 139, 143, 443, 445, 515, 548, 554, 631, 993, 995, 1883, 3000, 3306, 3389, 5000, 5900, 7000, 8000, 8080, 8443, 9100, 32400, 62078]
}
