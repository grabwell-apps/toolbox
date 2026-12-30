import AppKit
import CoreLocation
import SwiftUI
import ToolboxCore

// Network Tools round B (app side): NetBIOS and HTTP probes on the real network, ARP and app watching for the
// traffic alerts, the away summary, the hosts log, printer installing, the IEEE maker list download, Location
// permission for the Wi-Fi name, DNS groups, reordering and test marks, and the traffic zoom bar.
// Every outside effect has a stub: nothing is sent, downloaded, installed or asked in the self-test.

extension System {
    static var stubARP: [String: String] = [:]
    static var stubProgramStamps: [String: String] = [:]
    static var stubDownloads: [String: Data] = [:]
    static var stubLocation: CLAuthorizationStatus = .notDetermined

    /// This Mac's ARP cache (address → MAC). No packets are sent.
    static func arpCache() -> [String: String] {
        if selfTest { record("read arp"); return stubARP }
        noteRealNetRead()
        return NetProber().arpTable()
    }

    /// "version (build)|modification time" of a program (its app bundle when it has one), or "" when unreadable.
    static func programStamp(_ path: String) -> String {
        if selfTest { return stubProgramStamps[path] ?? "" }
        guard !path.isEmpty else { return "" }
        var url = URL(fileURLWithPath: path)
        var bundleURL: URL?
        while url.path != "/" {
            if url.pathExtension == "app" { bundleURL = url; break }
            url.deleteLastPathComponent()
        }
        var version = ""
        if let b = bundleURL.flatMap(Bundle.init(url:)) {
            let short = b.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            let build = b.infoDictionary?["CFBundleVersion"] as? String ?? ""
            version = build.isEmpty || build == short ? short : "\(short) (\(build))"
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path), let m = attrs[.modificationDate] as? Date else { return "" }
        return version + "|" + String(Int(m.timeIntervalSince1970))
    }

    /// Downloads a file the user asked for (off the main thread outside the self-test).
    static func download(_ url: URL) -> Data? {
        if selfTest { record("download \(url.absoluteString)"); return stubDownloads[url.absoluteString] }
        noteRealNetRead()
        var out: Data?
        let done = DispatchSemaphore(value: 0)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        req.setValue(AppInfo.name, forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { d, r, _ in
            if let h = r as? HTTPURLResponse, h.statusCode == 200 { out = d }
            done.signal()
        }.resume()
        done.wait()
        return out
    }

    // MARK: Location (only to read the Wi-Fi network's name)

    private static var locationManager: CLLocationManager?
    static func locationStatus() -> CLAuthorizationStatus {
        if selfTest { return stubLocation }
        return (locationManager ?? CLLocationManager()).authorizationStatus
    }
    static func requestLocation() {
        if selfTest { record("location request"); return }
        let m = locationManager ?? CLLocationManager()
        locationManager = m
        m.requestWhenInUseAuthorization()
    }
    static func locationText(_ s: CLAuthorizationStatus) -> String {
        switch s {
        case .authorizedAlways: return L("Allowed: the Wi-Fi network name shows.")
        case .denied, .restricted: return L("Not allowed: the network name stays hidden. Change it in System Settings › Privacy & Security › Location Services.")
        default: return L("Not asked yet: the network name stays hidden until you allow it.")
        }
    }
}

// MARK: The real probes

extension NetProber {
    /// NetBIOS node status over UDP 137 (one request, one answer).
    func nodeStatus(_ address: String, timeoutMs: Int) -> Data? {
        guard let (addr, family) = NetProber.sockaddrFor(address, port: NetBIOS.port), family == AF_INET else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let id = UInt16.random(in: 1...0xFFFE)
        let q = NetBIOS.request(id: id)
        let sent = q.withUnsafeBytes { qb in addr.withUnsafeBytes { ab in sendto(fd, qb.baseAddress, qb.count, 0, ab.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(addr.count)) } }
        guard sent == q.count else { return nil }
        var buf = [UInt8](repeating: 0, count: 1500)
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&pfd, 1, Int32(max(1, deadline.timeIntervalSinceNow * 1000))) > 0 else { break }
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { break }
            let d = Data(buf[0..<n])
            if NetBIOS.parse(d, id: id) != nil { return d }
        }
        return nil
    }

    /// GET of one page over plain HTTP: the status line, headers and up to 16 KB of the page.
    func httpText(_ address: String, port: Int, path: String, timeoutMs: Int) -> String? {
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
        let p = path.hasPrefix("/") ? path : "/" + path
        let req = Array("GET \(p) HTTP/1.0\r\nHost: \(address)\r\nUser-Agent: Mozilla/5.0\r\nConnection: close\r\n\r\n".utf8)
        guard send(fd, req, req.count, 0) == req.count else { return nil }
        var all: [UInt8] = []
        var buf = [UInt8](repeating: 0, count: 4096)
        while all.count < 16_384 {
            let n = recv(fd, &buf, buf.count, 0)
            guard n > 0 else { break }
            all += buf[0..<n]
        }
        return all.isEmpty ? nil : String(decoding: all, as: UTF8.self)
    }
}

// MARK: Hosts log

extension HostsSession {
    var logURL: URL { tool.folder.appendingPathComponent("hosts.log") }

    /// One line per save, activation, download and problem, kept under 512 KB.
    func appendLog(_ text: String) {
        let old = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        System.writeOwn(Data(HostsLog.trimmed(old + HostsLog.line(text, at: Date())).utf8), to: logURL)
    }

    func showLog() {
        if !FileManager.default.fileExists(atPath: logURL.path) { System.writeOwn(Data(), to: logURL) }
        System.open(logURL)
    }
}

// MARK: Scanner: printers

extension ScanSession {
    /// A printer queue name: letters, digits, "-" and "_" only.
    static func queueName(_ r: HostResult) -> String {
        let base = r.name.isEmpty ? "Printer_" + r.address : r.name.components(separatedBy: ".").first ?? r.name
        let cleaned = String(base.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        return String(cleaned.prefix(60))
    }

    /// Adds an IPP printer with a driverless (IPP Everywhere) queue: asks first, then once for the password.
    func installPrinter(_ r: HostResult) {
        let name = Self.queueName(r)
        guard System.ask("network.add-printer", title: Lf(L("Add the printer at %@?"), r.address),
                         text: Lf(L("It's added as “%@” using its own driver-free printing (IPP Everywhere). macOS asks for your password."), name),
                         buttons: [L("Add Printer"), L("Cancel")], style: .informational) == 0 else { return }
        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let host = r.address.contains(":") ? "[\(r.address)]" : r.address
        let cmd = "/usr/sbin/lpadmin -p \(q(name)) -E -v \(q("ipp://\(host)/ipp/print")) -m everywhere"
        note(L("Installing the printer…"))
        let work = { [weak self] in
            let res = System.runAsAdmin(cmd, reason: L("Adding a printer changes the Mac's printer list."))
            let done: () -> Void = {
                guard let self else { return }
                switch res {
                case .success: self.note(Lf(L("Printer installed: “%@”."), name))
                case .failure(let e): if e.cancelled { self.note("") } else { self.note(Lf(L("Installation failed: %@"), e.message), error: true) }
                }
            }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .userInitiated).async(execute: work) }
    }

}

extension NetworkTool {
    static let ieeeURL = URL(string: "https://standards-oui.ieee.org/oui/oui.txt")!

    /// Downloads the IEEE maker list into the app's folder and uses it; `report` gets the outcome line.
    func downloadVendorList(_ report: @escaping (String, Bool) -> Void) {
        let dest = folder.appendingPathComponent("oui.txt")
        report(L("Downloading the IEEE maker list…"), false)
        let work = { [weak self] in
            let data = System.download(Self.ieeeURL)
            let done: () -> Void = {
                guard let self else { return }
                let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let count = MACVendor.parseIEEE(text).count
                guard let data, count > 100 else {
                    report(L("Couldn't download the maker list. Try again later, or download oui.txt yourself and choose it."), true); return
                }
                System.writeOwn(data, to: dest)
                self.update { $0.scanner.vendorFile = dest.path }
                report(Lf(L("Maker list updated: %d makers."), count), false)
            }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }
}

// MARK: Traffic: devices, ARP, app changes, away summary

extension TrafficSession {
    /// Reads the ARP cache (no packets) for the "devices changed" and "ARP spoofing" alerts, when either is on.
    func watchDevices() {
        guard settings.monitor(.deviceListChanged) || settings.monitor(.arpSpoofing) else { return }
        let table = System.arpCache()
        var known = tool.state.knownDevices, routerMAC = tool.state.routerMAC
        let change = DeviceWatch.check(table, known: &known, router: System.router(), routerMAC: &routerMAC)
        for d in change.joined {
            let v = MACVendor.vendor(d.mac)
            alert(.deviceListChanged, Lf(L("A new device joined the network: %@ (%@)."), d.ip, v.isEmpty ? d.mac : "\(v), \(d.mac)"))
        }
        for s in change.spoofing { alert(.arpSpoofing, s) }
        if known != tool.state.knownDevices || routerMAC != tool.state.routerMAC {
            tool.state.knownDevices = known; tool.state.routerMAC = routerMAC; tool.saveState()
        }
    }

    /// Notices when a program that uses the network was replaced (new version or rebuilt) since it was last seen.
    func watchApps(_ apps: [String]) {
        guard settings.monitor(.appChanged) else { return }
        var stamps = tool.state.appStamps
        for a in apps.sorted() {
            guard let path = history.apps[a]?.path, !path.isEmpty else { continue }
            if let c = AppStamp.changed(a, stamp: System.programStamp(path), known: &stamps) {
                let o = AppStamp.version(c.old), n = AppStamp.version(c.new)
                alert(.appChanged, o != n && !n.isEmpty ? Lf(L("%@ changed from version %@ to %@ since it last used the network."), a, o.isEmpty ? "?" : o, n)
                                                       : Lf(L("%@'s program file changed since it last used the network."), a), app: a)
            }
        }
        if stamps != tool.state.appStamps { tool.state.appStamps = stamps; tool.saveState() }
    }

    func awayStarted(at now: Date = Date()) { if awaySince == nil { awaySince = now } }

    /// Back at the Mac: one notification summing up the alerts that came in meanwhile.
    func awayEnded() {
        guard let since = awaySince else { return }
        awaySince = nil
        guard settings.monitor(.whileAway), let text = AwaySummary.text(alerts.alerts, since: since) else { return }
        alert(.whileAway, text)
    }

    func startAwayWatch() {
        guard awayObservers.isEmpty else { return }
        let dn = DistributedNotificationCenter.default()
        let ws = NSWorkspace.shared.notificationCenter
        awayObservers = [
            (dn, dn.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.awayStarted() }),
            (dn, dn.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.awayEnded() }),
            (ws, ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.awayStarted() }),
            (ws, ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                if !AwakeTool.screenIsLocked() { self?.awayEnded() }
            }),
        ]
    }

    func stopAwayWatch() {
        for (c, o) in awayObservers { c.removeObserver(o) }
        awayObservers = []
    }
}

/// Zoom and position sliders under the traffic graph.
struct TrafficZoomBar: View {
    @ObservedObject var session: TrafficSession
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { zoomSlider; positionSlider }
            VStack(alignment: .leading, spacing: 4) { zoomSlider; positionSlider }
        }
        .font(.caption).padding(.horizontal, 10).padding(.vertical, 4)
    }
    var zoomSlider: some View {
        HStack(spacing: 6) {
            Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: $session.zoom, in: TrafficZoom.range).frame(minWidth: 100, maxWidth: 220).accessibilityLabel(L("Zoom"))
            Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(String(format: "%.0f×", session.zoom)).monospacedDigit().frame(width: 30, alignment: .leading)
        }
    }
    var positionSlider: some View {
        HStack(spacing: 6) {
            Text(L("Older")).foregroundStyle(.secondary)
            Slider(value: $session.position, in: 0...1).frame(minWidth: 100, maxWidth: 260).accessibilityLabel(L("Position"))
            Text(L("Newer")).foregroundStyle(.secondary)
            Button(L("Reset")) { session.zoom = 1; session.position = 1 }.controlSize(.small).disabled(session.zoom <= 1 && session.position >= 1)
        }.disabled(session.zoom <= 1)
    }
}

// MARK: DNS: groups, reordering and which servers the speed test asks

extension DNSSession {
    func addGroup() {
        guard let name = System.askText("network.dns-group", title: L("New Group"), text: L("Name of the group:"), value: "") else { return }
        let t = name.trimmingCharacters(in: .whitespaces)
        if let p = DNSList.groupProblem(t, existing: settings.groups) { status = p; statusIsError = true; return }
        tool.update { $0.dns.groups.append(t) }
        status = Lf(L("Group “%@” added. Add servers to it with Add Server or Edit."), t); statusIsError = false
    }

    func deleteGroup(_ name: String) {
        let count = settings.servers.filter { $0.groupName == name }.count
        if count > 0, System.ask("network.dns.delete-group", title: Lf(L("Delete the group “%@”?"), name),
                                 text: Lf(L("Its %d servers move to My servers."), count), buttons: [L("Delete Group"), L("Cancel")]) != 0 { return }
        tool.update { s in DNSList.deleteGroup(name, servers: &s.dns.servers, groups: &s.dns.groups) }
        status = Lf(L("Group “%@” deleted."), name); statusIsError = false
    }

    /// Dragging rows inside one group turns Keep Sorted off, so the order sticks.
    func move(section: String, from: IndexSet, to: Int) {
        let ids = list.filter { $0.sectionKey == section }.map(\.id)
        let base = list
        tool.update { s in
            s.dns.keepSorted = false
            s.dns.servers = DNSList.move(base, section: ids, from: from, to: to)
        }
    }

    func isMarked(_ id: String) -> Bool { !settings.skipTest.contains(id) }
    func setMarked(_ id: String, _ on: Bool) {
        tool.update { s in
            s.dns.skipTest.removeAll { $0 == id }
            if !on { s.dns.skipTest.append(id) }
        }
    }
    func markAll(_ on: Bool) { tool.update { $0.dns.skipTest = on ? [] : $0.dns.servers.map(\.id) } }
}

/// Location permission for the Wi-Fi network's name (asked only when the user clicks).
struct LocationPermissionRow: View {
    @State private var status = System.locationStatus()
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(System.locationText(status)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if status == .notDetermined {
                Button(L("Allow Location…")) { System.requestLocation(); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { status = System.locationStatus() } }
            } else if status != .authorizedAlways {
                Button(L("Open Privacy Settings")) { System.openSettingsPane("com.apple.settings.PrivacySecurity.extension?Privacy_LocationServices") }
            }
        }
    }
}
