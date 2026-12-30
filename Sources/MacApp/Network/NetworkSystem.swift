import AppKit
import Darwin
import Network
import SystemConfiguration
import ToolboxCore

/// Network Tools' outside effects. In the self-test and snapshots the hosts file is a scratch file, every write is
/// recorded (no password prompt), and interfaces, the ARP cache, name lookups, probes, DNS answers, traffic counters
/// and downloads come from stubs: not one packet is sent and no network setting is read or changed. `realNetReads`
/// counts real reads so the self-test can prove there were none.
extension System {
    static private(set) var realNetReads = 0
    private static func realNet() { realNetReads += 1 }

    // MARK: Stubs
    static var stubHostsURL: URL?
    static var stubInterfaces: [NetInterface] = []
    static var stubResolve: [String: String] = [:]
    static var stubProber = StubProber()
    static var stubServices: [(String, Bool)] = []
    static var stubDNSServers: [String: [String]] = [:]
    static var stubRouter: String?
    static var stubIPv6 = false
    static var stubDNSTimes: [String: DNSTiming.Outcome] = [:]
    static var stubNettop: [String] = []
    static var stubIdle: Double = 0
    static var stubRemote: [String: RemoteHosts.Reply] = [:]
    static var stubOnline = true
    static var stubNetworkSummary = ""
    static var stubAppPaths: [Int32: String] = [:]
    static var hostsChangeHandlers: [() -> Void] = []
    static var pathHandlers: [(Bool) -> Void] = []

    // MARK: The hosts file

    static let realHostsURL = URL(fileURLWithPath: "/private/etc/hosts")
    static var hostsURL: URL { selfTest ? (stubHostsURL ?? (scratchRoot ?? FileManager.default.temporaryDirectory).appendingPathComponent("etc-hosts")) : realHostsURL }

    static func readHosts() -> Data? { try? Data(contentsOf: hostsURL) }

    /// Writes the system hosts file in one step (owner, permissions and the file's place kept: a copy next to it,
    /// then a rename) and flushes the DNS cache, with one administrator prompt. In tests only the scratch file is
    /// written and the command recorded.
    static func writeHosts(_ data: Data, flush: Bool, reason: String, temp: URL) -> Result<Void, AdminError> {
        if selfTest {
            record("admin hosts write" + (flush ? " + flush" : ""))
            if case .failure(let e) = stubAdminResult { return .failure(e) }
            do { try data.write(to: hostsURL, options: .atomic) } catch { return .failure(AdminError(message: error.localizedDescription)) }
            return .success(())
        }
        do {
            try FileManager.default.createDirectory(at: temp.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: temp, options: .atomic)
        } catch { return .failure(AdminError(message: error.localizedDescription)) }
        defer { try? FileManager.default.removeItem(at: temp) }
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let dest = realHostsURL.path, next = dest + ".grabwell-new"
        var cmd = "/bin/cp \(q(temp.path)) \(q(next)) && /usr/sbin/chown root:wheel \(q(next)) && /bin/chmod 644 \(q(next)) && /bin/mv -f \(q(next)) \(q(dest))"
        if flush { cmd += " && { " + DNSCommands.flush + "; }" }
        switch runAsAdmin(cmd, reason: reason) {
        case .success: return .success(())
        case .failure(let e): return .failure(e)
        }
    }

    /// Calls back when another program changes, replaces or deletes the hosts file (no polling).
    static func watchHosts(_ handler: @escaping () -> Void) -> AnyObject? {
        if selfTest { record("watch hosts"); hostsChangeHandlers.append(handler); return nil }
        return HostsWatcher(url: realHostsURL, handler: handler)
    }

    /// The self-test's stand-in for another app editing the file.
    static func simulateHostsChange() { for h in hostsChangeHandlers { h() } }

    // MARK: Interfaces, names, the ARP cache

    static func interfaces() -> [NetInterface] {
        if selfTest { return stubInterfaces }
        realNet()
        var names: [String: String] = [:]
        for i in (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? [] {
            if let bsd = SCNetworkInterfaceGetBSDName(i) as String?, let n = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? { names[bsd] = n }
        }
        var out: [NetInterface] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var macs: [String: String] = [:]
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            let name = String(cString: i.pointee.ifa_name)
            if let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_LINK) {
                a.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { dl in
                    let len = Int(dl.pointee.sdl_alen), off = Int(dl.pointee.sdl_nlen)
                    if len == 6 {
                        let bytes = withUnsafeBytes(of: dl.pointee.sdl_data) { Array($0) }
                        if bytes.count >= off + 6 { macs[name] = bytes[off..<off + 6].map { String(format: "%02X", $0) }.joined(separator: ":") }
                    }
                }
            }
            p = i.pointee.ifa_next
        }
        p = first
        while let i = p {
            defer { p = i.pointee.ifa_next }
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), let m = i.pointee.ifa_netmask else { continue }
            let name = String(cString: i.pointee.ifa_name)
            let addr = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = m.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let up = (Int32(i.pointee.ifa_flags) & IFF_UP) != 0 && (Int32(i.pointee.ifa_flags) & IFF_RUNNING) != 0
            out.append(NetInterface(name: name, kind: names[name] ?? (name.hasPrefix("lo") ? L("Loopback") : ""), address: IPText.v4String(addr), prefix: mask.nonzeroBitCount, isUp: up, mac: macs[name] ?? ""))
        }
        return out
    }

    /// A host name's IPv4 address (looked up fresh).
    static func resolve(_ name: String) -> String? {
        if selfTest { return stubResolve[name] }
        realNet()
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0, ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &res) == 0, let r = res else { return nil }
        defer { freeaddrinfo(res) }
        return r.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { IPText.v4String(UInt32(bigEndian: $0.pointee.sin_addr.s_addr)) }
    }

    /// The prober a scan uses: real probes only outside tests.
    static func makeProber() -> ScanProber { selfTest ? stubProber : NetProber() }

    static func noteRealNetRead() { realNet() }

    /// Wake-on-LAN: the packet to the broadcast address, port 9 (only when the user asks).
    @discardableResult
    static func sendWake(_ packet: Data, broadcast: String) -> Bool {
        if selfTest { record("wake \(broadcast) \(packet.count)"); return true }
        realNet()
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); sin.sin_family = sa_family_t(AF_INET); sin.sin_port = in_port_t(9).bigEndian
        guard let b = IPText.v4(broadcast) else { return false }
        sin.sin_addr.s_addr = b.bigEndian
        let sent = packet.withUnsafeBytes { buf in withUnsafePointer(to: &sin) { sendto(fd, buf.baseAddress, buf.count, 0, UnsafeRawPointer($0).assumingMemoryBound(to: sockaddr.self), socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        return sent == packet.count
    }

    /// Runs a command in Terminal (a .command file Terminal opens; no automation permission needed).
    static func openInTerminal(_ command: String, folder: String) {
        if selfTest { return record("terminal \(command.prefix(60))") }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("toolbox-\(UUID().uuidString.prefix(8)).command")
        let cd = folder.isEmpty ? "" : "cd '\((folder as NSString).expandingTildeInPath.replacingOccurrences(of: "'", with: "'\\''"))' || exit 1\n"
        let script = "#!/bin/sh\nrm -f \"$0\"\n" + cd + command + "\n"
        try? Data(script.utf8).write(to: f)
        chmod(f.path, 0o755)
        NSWorkspace.shared.open(f)
    }

    /// Runs an "Open with" command without a terminal.
    static func runOpener(_ command: String, folder: String) {
        if selfTest { return record("run \(command.prefix(60))") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        if !folder.isEmpty { p.currentDirectoryURL = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath) }
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    // MARK: DNS settings

    static func networkServices() -> [(name: String, enabled: Bool)] {
        if selfTest { return stubServices.map { (name: $0.0, enabled: $0.1) } }
        realNet()
        return DNSCommands.parseServices(diagOutput("/usr/sbin/networksetup", ["-listallnetworkservices"]))
    }

    static func dnsServers(_ service: String) -> [String] {
        if selfTest { return stubDNSServers[service] ?? [] }
        realNet()
        return DNSCommands.parseServers(diagOutput("/usr/sbin/networksetup", ["-getdnsservers", service]))
    }

    static func router() -> String? {
        if selfTest { return stubRouter }
        realNet()
        return DNSCommands.parseRouter(diagOutput("/sbin/route", ["-n", "get", "default"]))
    }

    /// Whether this Mac has a routable IPv6 address.
    static func hasIPv6() -> Bool {
        if selfTest { return stubIPv6 }
        realNet()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return false }
        defer { freeifaddrs(list) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let i = p {
            if let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET6) {
                let b = a.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) } }
                if b[0] & 0xE0 == 0x20 { return true }
            }
            p = i.pointee.ifa_next
        }
        return false
    }

    /// Times one DNS query to a server (UDP, port 53). Only on the user's request.
    static func dnsQuery(_ server: String, name: String, ipv6: Bool, timeoutMs: Int) -> DNSTiming.Outcome {
        if selfTest { return stubDNSTimes[server] ?? .unreachable }
        realNet()
        return NetProber.dnsQuery(server, name: name, ipv6: ipv6, timeoutMs: timeoutMs)
    }

    /// A short text of the DNS and proxy settings, to notice changes (alerts).
    static func networkSummary() -> String {
        if selfTest { return stubNetworkSummary }
        realNet()
        guard let store = SCDynamicStoreCreate(nil, "toolbox" as CFString, nil, nil) else { return "" }
        let dns = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any]
        let proxy = SCDynamicStoreCopyProxies(store) as? [String: Any]
        let servers = (dns?["ServerAddresses"] as? [String])?.joined(separator: ",") ?? ""
        let proxies = ["HTTPProxy", "HTTPSProxy", "SOCKSProxy", "ProxyAutoConfigURLString"].map { "\(proxy?[$0] ?? "")" }.joined(separator: ",")
        return "dns=\(servers)|proxy=\(proxies)"
    }

    // MARK: Traffic

    /// One `nettop` reading of every process and connection (only while traffic is being counted).
    static func nettopReading() -> String {
        if selfTest { return stubNettop.isEmpty ? "" : stubNettop.removeFirst() }
        realNet()
        return diagOutput("/usr/bin/nettop", ["-L", "1", "-x", "-n", "-J", "bytes_in,bytes_out"])
    }

    /// Seconds since the last key press or mouse move (for the graph's idle shading).
    static func trafficIdleSeconds() -> Double { selfTest ? stubIdle : idleSeconds }

    /// The program behind a traffic reading's process (the stub's paths in tests).
    static func trafficProgramPath(_ pid: Int32) -> String { selfTest ? (stubAppPaths[pid] ?? "") : programPath(pid) }

    // MARK: Remote hosts files and the network's state

    static func fetchRemote(_ url: URL, lastModified: String) async throws -> RemoteHosts.Reply {
        if selfTest {
            record("fetch hosts \(url.host ?? "")")
            guard stubOnline else { throw URLError(.notConnectedToInternet) }
            guard let r = stubRemote[url.absoluteString] else { throw URLError(.cannotFindHost) }
            return r
        }
        realNet()
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        if !lastModified.isEmpty { req.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let h = resp as? HTTPURLResponse
        return RemoteHosts.Reply(status: h?.statusCode ?? 200, contentType: h?.value(forHTTPHeaderField: "Content-Type") ?? "",
                                 lastModified: h?.value(forHTTPHeaderField: "Last-Modified") ?? "", body: data)
    }

    /// Calls back when the network goes away or comes back (no polling).
    static func watchPath(_ handler: @escaping (Bool) -> Void) -> AnyObject? {
        if selfTest { record("watch network"); pathHandlers.append(handler); return nil }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { p in DispatchQueue.main.async { handler(p.status == .satisfied) } }
        m.start(queue: DispatchQueue(label: "network.path", qos: .utility))
        return m
    }

    static func stopWatching(_ token: AnyObject?) {
        (token as? NWPathMonitor)?.cancel()
        (token as? HostsWatcher)?.cancel()
    }

    static var isOnline: Bool { selfTest ? stubOnline : true }

    /// Prints a text (scan results); recorded in tests.
    static func printText(_ text: String, title: String) {
        if selfTest { return record("print \(title)") }
        let v = NSTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 720))
        v.string = text
        v.font = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        let op = NSPrintOperation(view: v)
        op.jobTitle = title
        op.run()
    }
}

/// Watches one file with a kernel event source; re-opens it after it was replaced (editors save by renaming).
final class HostsWatcher {
    private var source: DispatchSourceFileSystemObject?
    private let url: URL
    private let handler: () -> Void
    init(url: URL, handler: @escaping () -> Void) {
        self.url = url; self.handler = handler
        arm()
    }
    private func arm() {
        source?.cancel()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.arm() }
            return
        }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend, .attrib], queue: .main)
        s.setEventHandler { [weak self] in
            guard let self else { return }
            let ev = s.data
            self.handler()
            if ev.contains(.delete) || ev.contains(.rename) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.arm() } }
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }
    func cancel() { source?.cancel(); source = nil }
    deinit { source?.cancel() }
}

/// The real network: unprivileged ICMP echo, TCP connects with a time limit, reverse names, a web server's name,
/// the ARP cache. Used only when the user starts a scan or a test.
final class NetProber: ScanProber {
    private var nextID = UInt16.random(in: 1...0xFFF0)
    private let lock = NSLock()

    func ping(_ address: String, timeoutMs: Int) -> PingOutcome {
        guard let a = IPText.v4(address) else { return .notPossible }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return .notPossible }
        defer { close(fd) }
        lock.lock(); nextID &+= 1; let id = nextID; lock.unlock()
        let seq: UInt16 = 1
        let token = UInt64.random(in: 1...UInt64.max)
        let packet = EchoPacket.request(id: id, sequence: seq, token: token)
        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); sin.sin_family = sa_family_t(AF_INET); sin.sin_addr.s_addr = a.bigEndian
        let start = DispatchTime.now()
        let sent = withUnsafePointer(to: &sin) { sendto(fd, packet, packet.count, 0, UnsafeRawPointer($0).assumingMemoryBound(to: sockaddr.self), socklen_t(MemoryLayout<sockaddr_in>.size)) }
        guard sent == packet.count else { return .notPossible }
        var buf = [UInt8](repeating: 0, count: 512)
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let left = Int32(max(1, deadline.timeIntervalSinceNow * 1000))
            guard poll(&pfd, 1, left) > 0 else { break }
            var from = sockaddr_in()
            var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { recvfrom(fd, &buf, buf.count, 0, UnsafeMutableRawPointer($0).assumingMemoryBound(to: sockaddr.self), &fromLen) }
            guard n > 0 else { break }
            let sender: UInt32? = fromLen >= socklen_t(MemoryLayout<sockaddr_in>.size) && from.sin_family == sa_family_t(AF_INET) ? UInt32(bigEndian: from.sin_addr.s_addr) : nil
            // Every ICMP socket sees every reply: only this probe's own reply counts.
            guard let ttl = EchoPacket.matchReply(Array(buf[0..<n]), from: sender, target: a, id: id, sequence: seq, token: token) else { continue }
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
            return .reply(ms: ms, ttl: ttl)
        }
        return .noReply
    }

    /// A socket address for an IPv4 or IPv6 literal.
    static func sockaddrFor(_ address: String, port: Int) -> (Data, Int32)? {
        if let a = IPText.v4(address) {
            var s = sockaddr_in()
            s.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); s.sin_family = sa_family_t(AF_INET); s.sin_port = in_port_t(port).bigEndian; s.sin_addr.s_addr = a.bigEndian
            return (Data(bytes: &s, count: MemoryLayout<sockaddr_in>.size), AF_INET)
        }
        if let b = IPText.v6(address) {
            var s = sockaddr_in6()
            s.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); s.sin6_family = sa_family_t(AF_INET6); s.sin6_port = in_port_t(port).bigEndian
            withUnsafeMutableBytes(of: &s.sin6_addr) { $0.copyBytes(from: b) }
            if let pct = address.firstIndex(of: "%") { s.sin6_scope_id = if_nametoindex(String(address[address.index(after: pct)...])) }
            return (Data(bytes: &s, count: MemoryLayout<sockaddr_in6>.size), AF_INET6)
        }
        return nil
    }

    func connect(_ address: String, port: Int, timeoutMs: Int) -> PortState {
        guard let (addr, family) = NetProber.sockaddrFor(address, port: port) else { return .filtered }
        let fd = socket(family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return .filtered }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let r = addr.withUnsafeBytes { Darwin.connect(fd, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(addr.count)) }
        if r == 0 { return .open }
        if errno == ECONNREFUSED { return .closed }
        guard errno == EINPROGRESS else { return .filtered }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, Int32(timeoutMs)) > 0 else { return .filtered }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        if err == 0 { return .open }
        return err == ECONNREFUSED ? .closed : .filtered
    }

    func reverseName(_ address: String) -> String? { System.reverseDNS(address) }

    /// The "Server:" header of a HEAD request (plain HTTP only; HTTPS ports report "secure web").
    func webServer(_ address: String, port: Int, timeoutMs: Int) -> String? {
        if port == 443 || port == 8443 { return nil }
        guard let (addr, family) = NetProber.sockaddrFor(address, port: port) else { return nil }
        let fd = socket(family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: timeoutMs / 1000, tv_usec: Int32((timeoutMs % 1000) * 1000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let r = addr.withUnsafeBytes { Darwin.connect(fd, $0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(addr.count)) }
        guard r == 0 else { return nil }
        let req = Array("HEAD / HTTP/1.0\r\nHost: \(address)\r\nUser-Agent: Mozilla/5.0\r\n\r\n".utf8)
        guard send(fd, req, req.count, 0) == req.count else { return nil }
        var buf = [UInt8](repeating: 0, count: 2048)
        let n = recv(fd, &buf, buf.count, 0)
        guard n > 0 else { return nil }
        let head = String(decoding: buf[0..<n], as: UTF8.self)
        for line in head.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("server:") {
            return line.dropFirst(7).trimmingCharacters(in: .whitespaces)
        }
        return head.hasPrefix("HTTP/") ? L("Web server") : nil
    }

    /// The ARP cache straight from the kernel (no helper program), with `arp -an` as a fallback, plus this Mac's own
    /// addresses with their interface's MAC.
    func arpTable() -> [String: String] {
        var table = NetProber.kernelARP() ?? [:]
        if table.isEmpty { table = ARPCache.parse(arpOutput: System.diagOutput("/usr/sbin/arp", ["-an"])) }
        return ARPCache.withOwnAddresses(table, interfaces: System.interfaces())
    }

    static func kernelARP() -> [String: String]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        var len = 0
        guard sysctl(&mib, 6, nil, &len, nil, 0) == 0 else { return nil }
        if len == 0 { return [:] }
        var buf = [UInt8](repeating: 0, count: len + 8192) // room for entries added in between
        len = buf.count
        guard sysctl(&mib, 6, &buf, &len, nil, 0) == 0 else { return nil }
        return ARPCache.parse(routeDump: Array(buf[0..<len]), headerSize: MemoryLayout<rt_msghdr>.size)
    }

    static func dnsQuery(_ server: String, name: String, ipv6: Bool, timeoutMs: Int) -> DNSTiming.Outcome {
        guard let (addr, family) = sockaddrFor(server, port: 53) else { return .unreachable }
        let fd = socket(family, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return .unreachable }
        defer { close(fd) }
        let id = UInt16.random(in: 1...0xFFFE)
        let q = DNSQuery.make(id: id, name: name, ipv6: ipv6)
        let start = DispatchTime.now()
        let sent = q.withUnsafeBytes { qb in addr.withUnsafeBytes { ab in sendto(fd, qb.baseAddress, qb.count, 0, ab.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(addr.count)) } }
        guard sent == q.count else { return .unreachable }
        var buf = [UInt8](repeating: 0, count: 1500)
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, Int32(max(1, deadline.timeIntervalSinceNow * 1000))) > 0 else { break }
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { break }
            switch DNSQuery.check(Data(buf[0..<n]), id: id) {
            case .ok: return .ms(Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6)
            case .refused: return .refused
            case .failed: return .unreachable
            case .notAnAnswer: continue
            }
        }
        return .unreachable
    }
}
