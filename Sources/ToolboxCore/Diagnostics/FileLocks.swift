import Foundation

// "What is using this file": which processes hold the chosen files or folders. A process counts when it has a file
// open inside the selection, its current folder is inside it, its program file is, or a loaded library is.

/// One thing a process holds.
public struct HeldFile: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case open, folder, program, library
        public var title: String {
            switch self { case .open: return L("Open file"); case .folder: return L("Current folder"); case .program: return L("Program"); case .library: return L("Library") }
        }
    }
    public var kind: Kind
    public var path: String
    public init(_ kind: Kind, _ path: String) { self.kind = kind; self.path = path }
}

/// What one process holds (as read by the app).
public struct ProcessHoldings: Sendable {
    public var pid: Int32
    public var name: String
    public var uid: UInt32?
    public var user: String
    public var program: String
    public var held: [HeldFile]
    /// macOS refused to list this process's files.
    public var refused = false
    public init(pid: Int32, name: String, uid: UInt32?, user: String, program: String, held: [HeldFile], refused: Bool = false) {
        self.pid = pid; self.name = name; self.uid = uid; self.user = user; self.program = program; self.held = held; self.refused = refused
    }
}

/// A process found holding part of the selection (one card).
public struct LockHolder: Codable, Hashable, Sendable, Identifiable {
    public var id: Int32 { pid }
    public var pid: Int32
    public var name: String
    public var user: String
    public var uid: UInt32?
    public var program: String
    /// Paths it holds inside the selection (for a folder: the files inside it).
    public var files: [String]
    public init(pid: Int32, name: String, user: String, uid: UInt32?, program: String, files: [String]) {
        self.pid = pid; self.name = name; self.user = user; self.uid = uid; self.program = program; self.files = files
    }
    public var isSystem: Bool { uid.map { DiagAccounts.isSystem(uid: $0, user: user) } ?? false }
}

public enum FileLocks {
    /// True when `path` is one of the selected items or lies inside a selected folder (folders count recursively).
    public static func isInside(_ path: String, _ selection: [String]) -> Bool {
        let p = normalise(path)
        return selection.contains { s in
            let s = normalise(s)
            return p == s || s == "/" || p.hasPrefix(s.hasSuffix("/") ? s : s + "/")
        }
    }

    static func normalise(_ p: String) -> String {
        var s = (p as NSString).standardizingPath
        // /private/var and /var name the same folder.
        for (a, b) in [("/private/var/", "/var/"), ("/private/tmp/", "/tmp/"), ("/private/etc/", "/etc/")] where s.hasPrefix(a) { s = b + s.dropFirst(a.count) }
        return s
    }

    /// Every process holding something inside the selection, sorted by name (then PID).
    public static func holders(_ list: [ProcessHoldings], selection: [String]) -> [LockHolder] {
        guard !selection.isEmpty else { return [] }
        var out: [LockHolder] = []
        for p in list {
            var files: [String] = []
            for h in p.held where isInside(h.path, selection) && !files.contains(h.path) { files.append(h.path) }
            if !files.isEmpty { out.append(LockHolder(pid: p.pid, name: p.name, user: p.user, uid: p.uid, program: p.program, files: files.sorted())) }
        }
        return out.sorted { a, b in
            let c = a.name.localizedStandardCompare(b.name)
            return c == .orderedSame ? a.pid < b.pid : c == .orderedAscending
        }
    }

    /// The header line: the first item's name, "; +N" for more, or "No files selected".
    public static func header(_ selection: [String]) -> String {
        guard let first = selection.first else { return L("No files selected") }
        let name = (first as NSString).lastPathComponent.isEmpty ? first : (first as NSString).lastPathComponent
        return selection.count > 1 ? "\(name); +\(selection.count - 1)" : name
    }

    /// Whether End task asks first. Other users', system and unknown-owner processes always ask; the user's own
    /// processes skip the question only when that setting is on (read when End task is pressed).
    public static func asksBeforeEnding(owner: UInt32?, me: UInt32?, skipOwn: Bool) -> Bool {
        guard let owner, let me else { return true }
        return !(owner == me && skipOwn)
    }

    /// The End task question: title, text and whether to warn that it belongs to the system.
    public static func confirmation(_ h: LockHolder, me: UInt32?) -> (title: String, text: String, systemWarning: Bool) {
        let title = Lf(L("End task “%@”?"), h.name)
        guard let owner = h.uid, let me else { return (title, L("Unsaved data in this process may be lost."), false) }
        if owner == me { return (title, L("Unsaved data in this process may be lost."), false) }
        if h.isSystem {
            return (title, Lf(L("This process belongs to the system account “%@”. Ending it may make macOS misbehave until you restart."), h.user), true)
        }
        return (title, Lf(L("This process belongs to %@. Their unsaved data may be lost."), h.user), false)
    }

    public static let systemTooltip = L("The process belongs to a system account. Ending it may make macOS misbehave.")
}

/// `locks` on the command line: list (or end) processes using the given paths.
public enum LocksCLI {
    public struct Request: Equatable, Sendable {
        public var paths: [String] = []
        public var kill = false
        public var json = false
        public var wait = false
        /// Milliseconds; nil = wait forever.
        public var timeout: Int?
        public var help = false
        public var version = false
        public init() {}
    }
    public struct Failure: Error, Equatable, LocalizedError {
        public var message: String
        /// Errors about options go to the error stream (the rest to normal output); all exit 1.
        public var toErrorStream: Bool
        public var errorDescription: String? { message }
    }

    public static let recheckMilliseconds = 200

    public static var usage: String {
        [L("Usage: locks <path>... [--kill] [--json] [--wait [--timeout <ms>]]"),
         L("Lists the processes using the given files or folders (folders count with everything inside)."),
         "  --kill        " + L("End every process found, then list what is still using them"),
         "  --json        " + L("Print JSON (pid, name, user, files)"),
         "  --wait        " + L("Wait until nothing uses the files (overrides --kill)"),
         "  --timeout ms  " + L("With --wait: give up after this long (exit 1)"),
         "  --version     " + L("Print the version"),
         "  --            " + L("Everything after this is a path"),
         "  -h, --help    " + L("Show this help")].joined(separator: "\n")
    }

    /// Parses the arguments. A help switch anywhere wins; an unknown option is reported first.
    public static func parse(_ args: [String]) throws -> Request {
        var r = Request()
        var endOfOptions = false
        if args.prefix(while: { $0 != "--" }).contains(where: { $0 == "-h" || $0 == "--help" }) { r.help = true; return r }
        var i = 0
        var timeoutText: String?
        var sawTimeout = false
        while i < args.count {
            let a = args[i]
            if endOfOptions || !a.hasPrefix("-") || a == "-" { r.paths.append(a); i += 1; continue }
            switch a {
            case "--": endOfOptions = true
            case "--kill": r.kill = true
            case "--json": r.json = true
            case "--wait": r.wait = true
            case "--version": r.version = true
            case "--timeout":
                sawTimeout = true
                i += 1
                timeoutText = i < args.count ? args[i] : nil
            default:
                throw Failure(message: Lf(L("Unknown option: %@"), a), toErrorStream: true)
            }
            i += 1
        }
        if r.version {
            guard args.count == 1 else { throw Failure(message: L("--version can't be combined with other arguments."), toErrorStream: true) }
            return r
        }
        if sawTimeout {
            guard let t = timeoutText, let ms = Int(t) else { throw Failure(message: L("--timeout needs a number of milliseconds."), toErrorStream: false) }
            r.timeout = ms < 0 ? nil : ms
        }
        if args.isEmpty { r.help = true; throw Failure(message: usage, toErrorStream: false) }
        guard !r.paths.isEmpty else { throw Failure(message: L("Give at least one file or folder."), toErrorStream: false) }
        if r.wait { r.kill = false }
        return r
    }

    public static func table(_ holders: [LockHolder]) -> String {
        guard !holders.isEmpty else { return L("No processes found locking the file(s).") }
        return ([["PID", L("User"), L("Process")].joined(separator: "\t")] + holders.map { "\($0.pid)\t\($0.user)\t\($0.name)" }).joined(separator: "\n")
    }

    public static func json(_ holders: [LockHolder]) -> String {
        let list: [[String: Any]] = holders.map { ["pid": Int($0.pid), "name": $0.name, "user": $0.user, "files": $0.files] }
        let d = (try? JSONSerialization.data(withJSONObject: ["processes": list], options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(decoding: d, as: UTF8.self)
    }

    public static func output(_ holders: [LockHolder], json asJSON: Bool) -> String { asJSON ? json(holders) : table(holders) }

    public static func terminated(_ h: LockHolder) -> String { Lf(L("Terminated process %d (%@)"), h.pid, h.name) }
    public static func failed(_ h: LockHolder, reason: String) -> String { Lf(L("Failed to terminate process %d (%@): %@"), h.pid, h.name, reason) }
}

/// One TCP or UDP endpoint.
public struct Endpoint: Codable, Hashable, Sendable, Identifiable {
    public enum Proto: String, Codable, CaseIterable, Sendable { case tcp4, tcp6, udp4, udp6
        public var title: String { switch self { case .tcp4: return "TCP"; case .tcp6: return "TCPv6"; case .udp4: return "UDP"; case .udp6: return "UDPv6" } }
        public var isTCP: Bool { self == .tcp4 || self == .tcp6 }
    }
    public var proto: Proto
    public var localAddress: String
    public var localPort: Int
    public var remoteAddress: String
    public var remotePort: Int
    /// TCP state ("Established", "Listen" …); empty for UDP.
    public var state: String
    public var pid: Int32
    public var process: String
    public var label: String = ""
    public var opened: Date?
    public var bytesIn: Int64?
    public var bytesOut: Int64?
    public var id: String { "\(proto.rawValue)|\(localAddress)|\(localPort)|\(remoteAddress)|\(remotePort)|\(pid)" }
    public init(proto: Proto, localAddress: String, localPort: Int, remoteAddress: String, remotePort: Int, state: String, pid: Int32, process: String) {
        self.proto = proto; self.localAddress = localAddress; self.localPort = localPort; self.remoteAddress = remoteAddress
        self.remotePort = remotePort; self.state = state; self.pid = pid; self.process = process
    }
    /// Listening or idle: no remote end.
    public var isUnconnected: Bool { remotePort == 0 || remoteAddress.isEmpty || remoteAddress == "*" || state == "Listen" }
    public var isEstablished: Bool { state == "Established" }

    /// TCP state names from the kernel's numbers.
    public static func tcpState(_ n: Int32) -> String {
        let names = ["Closed", "Listen", "Syn Sent", "Syn Received", "Established", "Close Wait", "Fin Wait 1", "Closing", "Last Ack", "Fin Wait 2", "Time Wait"]
        return n >= 0 && Int(n) < names.count ? names[Int(n)] : "?"
    }
}

public struct EndpointFilter: Codable, Equatable, Sendable {
    public var protocols: Set<Endpoint.Proto> = Set(Endpoint.Proto.allCases)
    public var showUnconnected = true
    public var text = ""
    public init() {}
    public func passes(_ e: Endpoint, names: [String: String] = [:]) -> Bool {
        guard protocols.contains(e.proto) else { return false }
        if !showUnconnected && e.isUnconnected { return false }
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return true }
        if let n = Int32(t), n == e.pid { return true }
        return e.process.localizedCaseInsensitiveContains(t) || e.label.localizedCaseInsensitiveContains(t)
            || e.remoteAddress.contains(t) || (names[e.remoteAddress] ?? "").localizedCaseInsensitiveContains(t)
    }
}

public enum EndpointChange: String, Sendable { case none, new, changed, removed }

/// Endpoints across refreshes: new ones green, changed state yellow, removed red, each for one refresh.
public final class EndpointTable {
    public private(set) var current: [String: Endpoint] = [:]
    public private(set) var changes: [String: EndpointChange] = [:]
    public private(set) var removed: [String: Endpoint] = [:]
    private var started = false
    public init() {}

    public func update(_ list: [Endpoint], at now: Date = Date()) {
        var next: [String: Endpoint] = [:]
        var ch: [String: EndpointChange] = [:]
        for var e in list {
            if let old = current[e.id] {
                e.opened = old.opened
                if old.state != e.state { ch[e.id] = .changed }
            } else {
                if e.opened == nil { e.opened = started ? now : nil }
                if started { ch[e.id] = .new }
            }
            next[e.id] = e
        }
        var gone: [String: Endpoint] = [:]
        if started { for (k, e) in current where next[k] == nil { gone[k] = e; ch[k] = .removed } }
        current = next; changes = ch; removed = gone; started = true
    }

    public func rows(_ f: EndpointFilter, names: [String: String] = [:]) -> [(Endpoint, EndpointChange)] {
        let all = Array(current.values) + Array(removed.values)
        return all.filter { f.passes($0, names: names) }
            .sorted { a, b in a.process.localizedStandardCompare(b.process) == .orderedSame ? (a.localPort, a.id) < (b.localPort, b.id) : a.process.localizedStandardCompare(b.process) == .orderedAscending }
            .map { ($0, changes[$0.id] ?? .none) }
    }
}

public enum EndpointExport {
    public static func csv(_ list: [Endpoint], names: [String: String] = [:]) -> String {
        var lines = ["Process,PID,Protocol,Local Address,Local Port,Remote Address,Remote Port,Remote Name,State,Sent,Received"]
        for e in list {
            lines.append([e.process, String(e.pid), e.proto.title, e.localAddress, String(e.localPort), e.remoteAddress, String(e.remotePort),
                          names[e.remoteAddress] ?? "", e.state, e.bytesOut.map(String.init) ?? "", e.bytesIn.map(String.init) ?? ""]
                .map { $0.contains(",") ? "\"\($0)\"" : $0 }.joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
    public static func text(_ list: [Endpoint], names: [String: String] = [:]) -> String {
        list.map { e in
            let remote = e.isUnconnected ? "*" : "\(names[e.remoteAddress] ?? e.remoteAddress):\(e.remotePort)"
            return "\(e.process)\t\(e.pid)\t\(e.proto.title)\t\(e.localAddress):\(e.localPort)\t\(remote)\t\(e.state)"
        }.joined(separator: "\n")
    }
}

/// `connections` on the command line.
public enum ConnectionsCLI {
    public struct Request: Equatable, Sendable {
        public var establishedOnly = false
        public var csv = false
        public var resolve = true
        public var process: String?
        public init() {}
    }
    public static func parse(_ args: [String]) throws -> Request {
        var r = Request()
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--all", "-a": r.establishedOnly = false
            case "--established", "-e": r.establishedOnly = true
            case "--csv", "-c": r.csv = true
            case "-n", "--numeric": r.resolve = false
            case "--process", "-p":
                i += 1
                guard i < args.count else { throw LocksCLI.Failure(message: L("--process needs a name or PID."), toErrorStream: false) }
                r.process = args[i]
            default: throw LocksCLI.Failure(message: Lf(L("Unknown option: %@"), args[i]), toErrorStream: true)
            }
            i += 1
        }
        return r
    }
    public static func select(_ list: [Endpoint], _ r: Request) -> [Endpoint] {
        list.filter { e in
            (!r.establishedOnly || (e.proto.isTCP && e.isEstablished))
                && (r.process.map { p in Int32(p) == e.pid || e.process.localizedCaseInsensitiveContains(p) } ?? true)
        }.sorted { ($0.process, $0.localPort) < ($1.process, $1.localPort) }
    }
}

/// Per-process network totals from `nettop`'s CSV output ("name.pid,bytes_in,bytes_out,").
public enum NettopParse {
    public static func perProcess(_ text: String) -> [Int32: (bytesIn: Int64, bytesOut: Int64)] {
        var out: [Int32: (Int64, Int64)] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, let dot = f[0].lastIndex(of: "."), let pid = Int32(f[0][f[0].index(after: dot)...]),
                  let i = Int64(f[1]), let o = Int64(f[2]) else { continue }
            let old = out[pid] ?? (0, 0)
            out[pid] = (old.0 + i, old.1 + o)
        }
        return out.mapValues { (bytesIn: $0.0, bytesOut: $0.1) }
    }
}

/// `lsof -F pcuLn` output read as administrator (Rescan as administrator): processes and the files they hold.
public enum LsofParse {
    public static func holdings(_ text: String) -> [ProcessHoldings] {
        var out: [ProcessHoldings] = []
        var cur: ProcessHoldings?
        for raw in text.split(separator: "\n") {
            guard let tag = raw.first else { continue }
            let value = String(raw.dropFirst())
            switch tag {
            case "p":
                if let c = cur { out.append(c) }
                cur = ProcessHoldings(pid: Int32(value) ?? 0, name: "", uid: nil, user: "", program: "", held: [])
            case "c": cur?.name = value
            case "u": cur?.uid = UInt32(value)
            case "L": cur?.user = value
            case "n":
                guard value.hasPrefix("/") else { continue }
                cur?.held.append(HeldFile(.open, value))
            default: break
            }
        }
        if let c = cur { out.append(c) }
        return out.filter { $0.pid > 0 }
    }
}
