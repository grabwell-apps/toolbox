import Foundation

// The network scanner's engine: how each address is probed (through a prober the app supplies; tests use stubs, so
// no packet is ever sent from a test), how many run at once, pause and stop, and the ARP pass at the end.

public enum HostStatus: String, Codable, CaseIterable, Sendable {
    case alive, dead, unknown
    public var title: String {
        switch self {
        case .alive: return L("Alive")
        case .dead: return L("No answer")
        case .unknown: return L("Unknown")
        }
    }
    /// The legend (dead vs unknown confuses people, so it's spelled out).
    public var explanation: String {
        switch self {
        case .alive: return L("Answered a ping, a port or the local address lookup (ARP).")
        case .dead: return L("Was asked and didn't answer. It may be off, or ignore pings.")
        case .unknown: return L("Couldn't be asked (the scan stopped first, or this kind of probe isn't possible).")
        }
    }
}

/// How a device was found.
public enum Detection: String, Codable, Sendable {
    case ping, port, arp, none
    public var title: String {
        switch self {
        case .ping: return L("Answered ping")
        case .port: return L("Answered on a port")
        case .arp: return L("Found by ARP")
        case .none: return L("No answer")
        }
    }
}

public enum ProbeMethod: String, Codable, CaseIterable, Sendable {
    case combined, ping, tcp
    public var title: String {
        switch self {
        case .combined: return L("Ping, then common ports")
        case .ping: return L("Ping only")
        case .tcp: return L("Common ports only (no ping)")
        }
    }
}

public enum PortState: Equatable, Sendable { case open, closed, filtered }
public enum PingOutcome: Equatable, Sendable { case reply(ms: Double, ttl: Int), noReply, notPossible }

/// Services recognised from open ports.
public enum ServiceKind: String, Codable, CaseIterable, Sendable {
    case shares, printer, web, secureWeb, ftp, ssh, remoteDesktop, screenSharing
    public var title: String {
        switch self {
        case .shares: return L("Shared folders")
        case .printer: return L("Printer")
        case .web: return L("Web")
        case .secureWeb: return L("Secure web")
        case .ftp: return L("FTP")
        case .ssh: return L("SSH")
        case .remoteDesktop: return L("Remote desktop")
        case .screenSharing: return L("Screen sharing")
        }
    }
    public var ports: [Int] {
        switch self {
        case .shares: return [445, 548, 139]
        case .printer: return [631, 9100, 515]
        case .web: return [80, 8080, 8000]
        case .secureWeb: return [443, 8443]
        case .ftp: return [21]
        case .ssh: return [22]
        case .remoteDesktop: return [3389]
        case .screenSharing: return [5900]
        }
    }
    /// The link that opens it (Finder, the browser, Screen Sharing, a remote desktop client, Terminal).
    public func url(host: String, port: Int) -> String {
        let h = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        switch self {
        case .shares: return port == 548 ? "afp://\(h)" : "smb://\(h)"
        case .printer: return "http://\(h):631"
        case .web: return port == 80 ? "http://\(h)" : "http://\(h):\(port)"
        case .secureWeb: return port == 443 ? "https://\(h)" : "https://\(h):\(port)"
        case .ftp: return "ftp://\(h)"
        case .ssh: return "ssh://\(h)"
        case .remoteDesktop: return "rdp://full%20address=s:\(h)"
        case .screenSharing: return "vnc://\(h)"
        }
    }
    public static func of(port: Int) -> ServiceKind? { allCases.first { $0.ports.contains(port) } }
}

public struct ServiceFound: Codable, Hashable, Sendable {
    public var kind: ServiceKind
    public var port: Int
    public init(_ kind: ServiceKind, _ port: Int) { self.kind = kind; self.port = port }
}

/// One scanned address.
public struct HostResult: Codable, Equatable, Identifiable, Sendable {
    public var address: String
    public var status: HostStatus = .unknown
    public var detection: Detection = .none
    public var name = ""
    public var mac = ""
    public var vendor = ""
    public var pingMs: Double?
    public var ttl: Int?
    public var loss: Double?
    public var openPorts: [Int] = []
    public var filteredPorts: [Int] = []
    public var portsScanned = false
    public var webServer = ""
    public var services: [ServiceFound] = []
    public var date: Date?
    /// NetBIOS node status (Windows file sharing names), when the device answered.
    public var netbios: NetBIOSInfo?
    /// What the HTTP probe found.
    public var http: String?
    public init(address: String) { self.address = address }
    public var id: String { address }
    public var hasOpenPorts: Bool { !openPorts.isEmpty }
    /// For sorting addresses numerically.
    public var sortKey: [UInt8] {
        if let v = IPText.v4(address) { return [0, UInt8(v >> 24), UInt8((v >> 16) & 255), UInt8((v >> 8) & 255), UInt8(v & 255)] }
        return [1] + (IPText.v6(address) ?? [])
    }
}

/// Detection and port settings (defaults from the forward pass, threads lowered for a shared Mac).
public struct ScanOptions: Codable, Equatable, Sendable {
    public var threads = 32
    public var delayMs = 20
    public var method: ProbeMethod = .combined
    public var probes = 3
    public var pingTimeoutMs = 2000
    public var scanDeadHosts = false
    public var skipBroadcast = true
    public var arpOnLocal = true
    public var ports = "80,443,8080"
    public var portTimeoutMs = 2000
    public var adaptPortTimeout = true
    public var minPortTimeoutMs = 100
    public var lookFor: [ServiceKind] = ServiceKind.allCases
    /// Up to four ports of the user's own, always checked on alive devices.
    public var customPorts = ""
    public var lookUpNames = true
    public var webServerColumn = true
    /// Ask devices for their NetBIOS name, workgroup and user (nil = on; added later, so optional).
    public var netbiosLookup: Bool?
    /// Run the HTTP probe on web ports (nil = off).
    public var httpProbe: Bool?
    public var httpPath: String?
    public var httpPattern: String?
    public init() {}

    public static let threadRange = 1...200
    public static let probeRange = 1...10

    /// Ports used to tell an answering device without ping (the "combined" and "ports only" methods).
    public static let alivePorts = [80, 443, 22, 445, 62078, 7000]

    /// The ports one alive device gets: the list, the custom ports, the services looked for, the file's own ports.
    public func portsToScan(extra: [Int]) throws -> [Int] {
        var s = Set(try PortList.parse(ports))
        let custom = try PortList.parse(customPorts)
        s.formUnion(custom.prefix(4))
        for k in lookFor { s.formUnion(k.ports.prefix(1)) }
        s.formUnion(extra)
        return s.sorted()
    }

    /// The speed slider: 0 (gentle, few threads, long delay) … 4 (fast, many threads, short delay).
    public static func speed(_ level: Int) -> (threads: Int, delayMs: Int) {
        [(4, 200), (16, 50), (32, 20), (64, 10), (128, 5)][max(0, min(4, level))]
    }
    public var speedLevel: Int { [(4, 200), (16, 50), (32, 20), (64, 10), (128, 5)].firstIndex { $0.0 == threads && $0.1 == delayMs } ?? 2 }
}

/// Talks to the network. The app's prober sends real probes only when the user starts a scan; tests use stubs.
public protocol ScanProber: AnyObject {
    func ping(_ address: String, timeoutMs: Int) -> PingOutcome
    func connect(_ address: String, port: Int, timeoutMs: Int) -> PortState
    func reverseName(_ address: String) -> String?
    func webServer(_ address: String, port: Int, timeoutMs: Int) -> String?
    /// The system's ARP cache (address → MAC); read once, after the probes.
    func arpTable() -> [String: String]
    /// A NetBIOS node status answer (UDP 137), or nil.
    func nodeStatus(_ address: String, timeoutMs: Int) -> Data?
    /// The start of a web page's answer (status line, headers and up to 16 KB), or nil.
    func httpText(_ address: String, port: Int, path: String, timeoutMs: Int) -> String?
}

public extension ScanProber {
    func nodeStatus(_ address: String, timeoutMs: Int) -> Data? { nil }
    func httpText(_ address: String, port: Int, path: String, timeoutMs: Int) -> String? { nil }
}

public struct ScanProgress: Equatable, Sendable {
    public var total = 0
    public var done = 0
    public var alive = 0
    public var dead = 0
    public var unknown = 0
    public var running = 0
    public var current = ""
    public init() {}
    public var percent: Int { total == 0 ? 0 : Int(Double(done) / Double(total) * 100) }
    public var text: String { Lf(L("%d %%, %d alive, %d no answer, %d unknown"), percent, alive, dead, unknown) }
}

/// Runs one scan: at most `threads` probes at once, `delayMs` apart; pause, stop (lets running probes finish) and
/// force stop (doesn't wait). At the end the ARP cache adds MAC addresses and, on this Mac's own subnets, counts a
/// device that answered ARP as alive.
public final class ScanEngine: @unchecked Sendable {
    public enum State: Equatable, Sendable { case idle, scanning, paused, stopping, finished(aborted: Bool) }

    public let prober: ScanProber
    public let options: ScanOptions
    public let ports: [Int]
    public let extraPorts: [String: [Int]]
    public let local: [ClosedRange<UInt32>]
    /// Runs every probe one after another on the calling thread (self-test and unit tests).
    public let synchronous: Bool

    public var onResult: ((HostResult) -> Void)?
    public var onProgress: ((ScanProgress) -> Void)?
    public var onFinish: (([HostResult], Bool) -> Void)?

    private let lock = NSCondition()
    private var _state: State = .idle
    private var progress = ScanProgress()
    private var results: [String: HostResult] = [:]
    private var generation = 0

    public init(prober: ScanProber, options: ScanOptions, ports: [Int], extraPorts: [String: [Int]] = [:], local: [ClosedRange<UInt32>], synchronous: Bool = false) {
        self.prober = prober; self.options = options; self.ports = ports; self.extraPorts = extraPorts; self.local = local; self.synchronous = synchronous
    }

    public var state: State { lock.lock(); defer { lock.unlock() }; return _state }
    public var currentProgress: ScanProgress { lock.lock(); defer { lock.unlock() }; return progress }

    public func start(_ addresses: [String]) {
        lock.lock()
        generation += 1
        let gen = generation
        _state = .scanning
        progress = ScanProgress()
        progress.total = addresses.count
        results = [:]
        lock.unlock()
        if synchronous { run(addresses, gen) } else {
            let t = Thread { [weak self] in self?.run(addresses, gen) }
            t.qualityOfService = .utility
            t.name = "Network scan"
            t.start()
        }
    }

    public func pause() { lock.lock(); if _state == .scanning { _state = .paused }; lock.unlock() }
    public func resume() { lock.lock(); if _state == .paused { _state = .scanning; lock.broadcast() }; lock.unlock() }
    public func stop() { lock.lock(); if _state == .scanning || _state == .paused { _state = .stopping; lock.broadcast() }; lock.unlock() }

    /// Doesn't wait for probes in flight; their answers are dropped.
    public func forceStop() {
        lock.lock()
        guard _state == .scanning || _state == .paused || _state == .stopping else { lock.unlock(); return }
        generation += 1
        _state = .finished(aborted: true)
        let list = Array(results.values)
        lock.broadcast()
        lock.unlock()
        onFinish?(list, true)
    }

    private func run(_ addresses: [String], _ gen: Int) {
        let slots = DispatchSemaphore(value: max(1, options.threads))
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "network.scan.probes", qos: .utility, attributes: .concurrent)
        var aborted = false
        for a in addresses {
            lock.lock()
            while _state == .paused && generation == gen { lock.wait() }
            let go = _state == .scanning && generation == gen
            if _state == .stopping { aborted = true }
            progress.current = a
            lock.unlock()
            guard go else { break }
            if synchronous {
                finishOne(ScanEngine.probe(a, prober: prober, options: options, ports: ports + (extraPorts[a] ?? [])), gen)
                continue
            }
            slots.wait()
            lock.lock(); progress.running += 1; let p = progress; lock.unlock()
            onProgress?(p)
            group.enter()
            queue.async { [self] in
                let r = ScanEngine.probe(a, prober: prober, options: options, ports: ports + (extraPorts[a] ?? []))
                lock.lock(); progress.running -= 1; lock.unlock()
                finishOne(r, gen)
                slots.signal()
                group.leave()
            }
            if options.delayMs > 0 { Thread.sleep(forTimeInterval: Double(options.delayMs) / 1000) }
        }
        group.wait()
        lock.lock()
        let current = generation == gen
        if _state == .stopping { aborted = true }
        lock.unlock()
        guard current else { return }
        // Addresses never reached are left out; the ARP cache fills in MAC addresses.
        let table = prober.arpTable()
        lock.lock()
        var list = Array(results.values)
        lock.unlock()
        for i in list.indices {
            guard let mac = table[list[i].address], let m = MACText.normalized(mac) else { continue }
            list[i].mac = m
            list[i].vendor = MACVendor.vendor(m)
            if list[i].status != .alive, options.arpOnLocal, let v = IPText.v4(list[i].address), local.contains(where: { $0.contains(v) }) {
                list[i].status = .alive
                list[i].detection = .arp
                if options.lookUpNames, list[i].name.isEmpty { list[i].name = prober.reverseName(list[i].address) ?? "" }
            }
        }
        lock.lock()
        guard generation == gen else { lock.unlock(); return }
        for r in list { results[r.address] = r }
        progress.alive = list.filter { $0.status == .alive }.count
        progress.dead = list.filter { $0.status == .dead }.count
        progress.unknown = list.filter { $0.status == .unknown }.count
        progress.current = ""
        _state = .finished(aborted: aborted)
        let p = progress
        lock.unlock()
        onProgress?(p)
        onFinish?(list, aborted)
    }

    private func finishOne(_ r: HostResult, _ gen: Int) {
        lock.lock()
        guard generation == gen else { lock.unlock(); return }
        results[r.address] = r
        progress.done += 1
        switch r.status {
        case .alive: progress.alive += 1
        case .dead: progress.dead += 1
        case .unknown: progress.unknown += 1
        }
        let p = progress
        lock.unlock()
        onResult?(r)
        onProgress?(p)
    }

    /// Probes one address: ping (several times), then common ports when ping gets nothing, then the port list on
    /// devices that answered (or on every address when asked), the web server, services and the name.
    public static func probe(_ address: String, prober: ScanProber, options o: ScanOptions, ports: [Int], now: Date = Date()) -> HostResult {
        var r = HostResult(address: address)
        r.date = now
        var possible = false
        if o.method != .tcp {
            var times: [Double] = []
            var ttl: Int?
            var asked = 0
            for _ in 0..<max(1, o.probes) {
                switch prober.ping(address, timeoutMs: o.pingTimeoutMs) {
                case .reply(let ms, let t): times.append(ms); ttl = t; asked += 1
                case .noReply: asked += 1
                case .notPossible: break
                }
            }
            if asked > 0 {
                possible = true
                if !times.isEmpty {
                    r.status = .alive; r.detection = .ping
                    r.pingMs = times.reduce(0, +) / Double(times.count)
                    r.ttl = ttl
                    r.loss = Double(asked - times.count) / Double(asked) * 100
                }
            }
        }
        if r.status != .alive && o.method != .ping {
            possible = true
            for p in ScanOptions.alivePorts {
                let s = prober.connect(address, port: p, timeoutMs: min(o.portTimeoutMs, 1000))
                if s != .filtered {
                    r.status = .alive; r.detection = .port
                    if s == .open { r.openPorts.append(p) }
                    break
                }
            }
        }
        if r.status != .alive { r.status = possible ? .dead : .unknown }
        if r.status == .alive || o.scanDeadHosts {
            let timeout: Int
            if o.adaptPortTimeout, let ms = r.pingMs { timeout = max(o.minPortTimeoutMs, min(o.portTimeoutMs, Int(ms * 4) + 50)) } else { timeout = o.portTimeoutMs }
            for p in ports where !r.openPorts.contains(p) {
                switch prober.connect(address, port: p, timeoutMs: timeout) {
                case .open: r.openPorts.append(p)
                case .filtered: r.filteredPorts.append(p)
                case .closed: break
                }
            }
            r.openPorts.sort()
            r.portsScanned = true
            if !r.openPorts.isEmpty && r.status != .alive { r.status = .alive; r.detection = .port }
        }
        guard r.status == .alive else { return r }
        for p in r.openPorts {
            if let k = ServiceKind.of(port: p), o.lookFor.contains(k), !r.services.contains(where: { $0.kind == k }) { r.services.append(ServiceFound(k, p)) }
        }
        if o.webServerColumn, let p = r.openPorts.first(where: { [80, 8080, 8000, 443, 8443].contains($0) }) {
            r.webServer = prober.webServer(address, port: p, timeoutMs: o.portTimeoutMs) ?? ""
        }
        if o.httpProbe == true, let p = r.openPorts.first(where: { [80, 8080, 8000].contains($0) }),
           let text = prober.httpText(address, port: p, path: o.httpPath ?? HTTPProbe.defaultPath, timeoutMs: o.portTimeoutMs) {
            r.http = HTTPProbe.match(text, pattern: o.httpPattern ?? "")
        }
        if o.lookUpNames { r.name = prober.reverseName(address) ?? "" }
        if o.netbiosLookup ?? true, IPText.v4(address) != nil, let d = prober.nodeStatus(address, timeoutMs: min(o.pingTimeoutMs, 1000)), let info = NetBIOS.parse(d) {
            r.netbios = info
            if r.name.isEmpty { r.name = info.name }
        }
        return r
    }
}

/// A stand-in network for tests and the self-test: answers come from tables; nothing is sent.
public final class StubProber: ScanProber, @unchecked Sendable {
    public var pings: [String: PingOutcome] = [:]
    public var open: [String: Set<Int>] = [:]
    public var closedHosts: Set<String> = []
    public var names: [String: String] = [:]
    public var servers: [String: String] = [:]
    public var arp: [String: String] = [:]
    public var netbios: [String: Data] = [:]
    public var pages: [String: String] = [:]
    private let lock = NSLock()
    private var _asked: [String] = []
    public init() {}
    public var asked: [String] { lock.lock(); defer { lock.unlock() }; return _asked }
    private func note(_ s: String) { lock.lock(); _asked.append(s); lock.unlock() }

    public func ping(_ address: String, timeoutMs: Int) -> PingOutcome { note("ping \(address)"); return pings[address] ?? .noReply }
    public func connect(_ address: String, port: Int, timeoutMs: Int) -> PortState {
        note("connect \(address):\(port)")
        if open[address]?.contains(port) == true { return .open }
        return closedHosts.contains(address) ? .closed : .filtered
    }
    public func reverseName(_ address: String) -> String? { names[address] }
    public func webServer(_ address: String, port: Int, timeoutMs: Int) -> String? { servers[address] }
    public func arpTable() -> [String: String] { note("arp"); return arp }
    public func nodeStatus(_ address: String, timeoutMs: Int) -> Data? { netbios[address] }
    public func httpText(_ address: String, port: Int, path: String, timeoutMs: Int) -> String? { pages[address] }
}
