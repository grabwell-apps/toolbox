import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// Network Tools: the hosts editor with profiles, the network scanner, traffic per app and the DNS switcher.
/// Nothing touches the network on its own: scans, speed tests and DNS changes run when the user asks; traffic is
/// counted while its window or mini graph is open (or in the background when the user turns that on); downloaded
/// hosts lists refresh on their timer only when there are some.
final class NetworkTool: ObservableObject, ToolModule {
    let id = "network"
    let model: AppModel
    weak var controller: AppController?
    var reregister: (() -> Void)?

    @Published private(set) var settings: NetworkSettings
    @Published var state = NetworkState()
    private(set) var active = false
    lazy var hosts = HostsSession(tool: self)
    lazy var traffic = TrafficSession(tool: self)
    lazy var dns = DNSSession(tool: self)
    @Published var scanners: [ScanSession] = []
    var book = DeviceBook()
    private var observers: [NSObjectProtocol] = []
    private var subscriptions: Set<AnyCancellable> = []
    private var lastParts: [Bool] = []

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("network", default: NetworkSettings())
        model.$settings.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.partsChanged() } }.store(in: &subscriptions)
    }

    // MARK: Files

    var folder: URL { model.dataFolder.appendingPathComponent("Network Tools") }
    var stateURL: URL { folder.appendingPathComponent("state.json") }
    var bookURL: URL { folder.appendingPathComponent("devices.json") }
    func saveState() { System.writeOwn(state.encoded(), to: stateURL) }
    func saveBook() { System.writeOwn(book.encoded(), to: bookURL) }

    func partOn(_ p: String) -> Bool {
        guard let part = descriptor.parts.first(where: { $0.id == p }) else { return true }
        return ToolStates.isPartEnabled(part, of: descriptor, in: model.settings)
    }

    func partsChanged() {
        guard active else { return }
        let now = descriptor.parts.map { partOn($0.id) }
        guard now != lastParts else { return }
        lastParts = now
        syncBackground()
        reregister?()
    }

    func menuChanged() { objectWillChange.send() }

    // MARK: Settings

    func save(_ s: NetworkSettings) {
        let old = settings
        settings = s
        model.saveToolSettings(id, s)
        if old.hosts.remoteInterval != s.hosts.remoteInterval { hosts.syncRemoteTimer() }
        if old.hosts.loopbackDuplicates != s.hosts.loopbackDuplicates { hosts.rebuild() }
        if old.hosts.offerRestore != s.hosts.offerRestore { hosts.syncWatcher() }
        if old.traffic.recordInBackground != s.traffic.recordInBackground || old.traffic.incognito != s.traffic.incognito { traffic.syncSampling() }
        if old.scanner.vendorFile != s.scanner.vendorFile { loadVendorFile() }
    }
    func update(_ f: (inout NetworkSettings) -> Void) { var s = settings; f(&s); if s != settings { save(s) } }

    func reloadFromStore() {
        let fresh = model.toolSettings(id, default: NetworkSettings())
        if fresh != settings { save(fresh) }
    }

    func loadVendorFile() {
        let path = settings.scanner.vendorFile
        MACVendor.loaded = path.isEmpty ? [:] : MACVendor.parseIEEE((try? String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8)) ?? "")
    }

    // MARK: Starting and stopping

    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on {
            settings = model.toolSettings(id, default: NetworkSettings())
            state = NetworkState.decode(try? Data(contentsOf: stateURL))
            book = DeviceBook.decode(try? Data(contentsOf: bookURL))
            lastParts = descriptor.parts.map { partOn($0.id) }
            loadVendorFile()
            observers.append(NotificationCenter.default.addObserver(forName: AppModel.toolSettingsReloaded, object: model, queue: .main) { [weak self] _ in self?.reloadFromStore() })
            if partOn("hosts") {
                hosts.load()
                hosts.cleanBackups()
                if !hosts.remotes.isEmpty { hosts.updateRemotes() }
            }
            syncBackground()
            if partOn("dns") { dns.applyAtLoginIfDue() }
        } else {
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers = []
            hosts.stop()
            traffic.stopAll()
            for s in scanners { s.stopScan(force: true) }
            dns.stopTest()
            for n in NetworkTool.windowNames { controller?.windows.forget(n) }
            for s in scanners { controller?.windows.forget(s.windowName) }
            scanners = []
            saveState()
        }
        reregister?()
    }

    static let windowNames = ["net-hosts", "net-traffic", "net-dns", "net-mini"]

    /// The background parts: the remote hosts timer and network watch (only with remote files), the hosts watcher
    /// (while the editor is open or "offer to put it back" is on), and background traffic counting (opt-in).
    func syncBackground() {
        guard active else { return }
        if partOn("hosts") { hosts.syncRemoteTimer(); hosts.syncWatcher() } else { hosts.stop() }
        traffic.syncSampling()
    }

    var busyDescription: String? {
        if scanners.contains(where: \.isScanning) { return L("A network scan is running.") }
        if dns.testing { return L("A DNS speed test is running.") }
        if hosts.anyDirty { return L("The hosts editor has unsaved changes.") }
        return nil
    }

    // MARK: Windows

    func openHosts() {
        guard let c = controller else { return }
        hosts.ensureLoaded()
        hosts.windowOpen = true
        hosts.warningShown = settings.hosts.showWarning
        _ = c.windows.show("net-hosts", title: L("Hosts Editor"), size: CGSize(width: 900, height: 600), min: CGSize(width: 600, height: 480)) { HostsEditorView(session: self.hosts) }
        c.windows.shouldClose["net-hosts"] = { [weak self] in self?.hostsShouldClose() ?? true }
        hosts.syncWatcher()
        state.hostsEditorOpen = true; saveState()
    }

    /// Unsaved changes ask before the editor closes.
    func hostsShouldClose() -> Bool {
        if hosts.anyDirty {
            let a = System.ask("network.hosts.close", title: L("Save changes to the hosts files?"), text: L("Your changes are lost if you don't save them."), buttons: [L("Save"), L("Don't Save"), L("Cancel")])
            if a == 2 { return false }
            if a == 0 {
                for p in hosts.library.profiles where hosts.isDirty(p.id) { hosts.select(p.id); hosts.save() }
                if hosts.anyDirty { return false }
            } else {
                hosts.load()
            }
        }
        hosts.windowOpen = false
        hosts.syncWatcher()
        state.hostsEditorOpen = false; saveState()
        return true
    }

    /// A scanner window; "New Window" opens another one for a second scan.
    @discardableResult
    func openScanner(newWindow: Bool = false, target: String? = nil) -> ScanSession? {
        guard let c = controller else { return nil }
        let s: ScanSession
        if !newWindow, let first = scanners.first { s = first } else {
            s = ScanSession(tool: self, number: (scanners.map(\.number).max() ?? 0) + 1)
            scanners.append(s)
        }
        if let target { s.target = target }
        let w = c.windows.show(s.windowName, title: s.title, size: CGSize(width: 1100, height: 680), min: CGSize(width: 680, height: 420)) { ScannerView(session: s) }
        c.windows.exporters[s.windowName] = { [weak s] in s?.export(selectedOnly: false) }
        s.window = w
        c.windows.shouldClose[s.windowName] = { [weak self, weak s] in
            guard let self, let s else { return true }
            s.stopScan(force: true)
            if self.scanners.count > 1 { self.scanners.removeAll { $0 === s }; DispatchQueue.main.async { self.controller?.windows.forget(s.windowName) } }
            return true
        }
        return s
    }

    func openTraffic(tab: TrafficSession.Tab? = nil) {
        guard let c = controller else { return }
        if let tab { traffic.tab = tab }
        _ = c.windows.show("net-traffic", title: L("Traffic"), size: CGSize(width: 1000, height: 640), min: CGSize(width: 620, height: 420)) { TrafficView(session: self.traffic) }
        c.windows.exporters["net-traffic"] = { [weak self] in self?.traffic.exportUsage() }
        c.windows.shouldClose["net-traffic"] = { [weak self] in self?.traffic.windowOpen = false; self?.traffic.syncSampling(); return true }
        traffic.windowOpen = true
        traffic.syncSampling()
    }

    func openDNS() {
        guard let c = controller else { return }
        _ = c.windows.show("net-dns", title: L("DNS Switcher"), size: CGSize(width: 860, height: 600), min: CGSize(width: 560, height: 420)) { DNSView(session: self.dns) }
        c.windows.shouldClose["net-dns"] = { [weak self] in self?.dns.stopTest(); return true }
        dns.refresh()
    }

    // MARK: Menu, commands, settings page

    func menuItems() -> [NSMenuItem] {
        var out: [NSMenuItem] = []
        if partOn("hosts") {
            out.append(ClosureMenuItem(title: L("Hosts Editor…")) { [weak self] in self?.openHosts() })
            let profiles = hosts.profileMenuItems()
            if profiles.count > 1 || hosts.library.profiles.count > 1 {
                let sub = NSMenu()
                sub.autoenablesItems = false
                for i in profiles { sub.addItem(i) }
                let item = NSMenuItem(title: L("Hosts Profiles"), action: nil, keyEquivalent: "")
                item.submenu = sub
                out.append(item)
            } else if let u = hosts.updateReady {
                out.append(ClosureMenuItem(title: Lf(L("Apply Update to “%@”…"), u.name)) { [weak self] in self?.hosts.applyUpdate() })
            }
        }
        if partOn("scanner") { out.append(ClosureMenuItem(title: L("Network Scanner…")) { [weak self] in self?.openScanner() }) }
        if partOn("traffic") {
            out.append(ClosureMenuItem(title: L("Traffic…")) { [weak self] in self?.openTraffic() })
            let mini = ClosureMenuItem(title: L("Mini Traffic Graph")) { [weak self] in self?.traffic.toggleMini() }
            mini.state = traffic.miniShown ? .on : .off
            out.append(mini)
        }
        if partOn("dns") { out.append(ClosureMenuItem(title: L("DNS Switcher…")) { [weak self] in self?.openDNS() }) }
        return out
    }

    func settingsContent() -> AnyView { AnyView(NetworkSettingsPage(tool: self)) }

    /// ⌃⌥⇧⌘: Window Zones already uses ⌃⌥⌘[ and ⌃⌥⌘] for windows in a zone.
    static let cmdShiftCtrl = Shortcut.control | Shortcut.option | Shortcut.shift | Shortcut.command

    var commands: [ShortcutCommand] {
        var out: [ShortcutCommand] = []
        if partOn("hosts") {
            out.append(ShortcutCommand(id: "network.hosts", title: L("Open the hosts editor"), owner: id))
            out.append(ShortcutCommand(id: "network.hosts.previous", title: L("Activate the previous hosts profile"), owner: id, defaultShortcut: Shortcut(keyCode: 33, modifiers: NetworkTool.cmdShiftCtrl, keyLabel: "[")))
            out.append(ShortcutCommand(id: "network.hosts.next", title: L("Activate the next hosts profile"), owner: id, defaultShortcut: Shortcut(keyCode: 30, modifiers: NetworkTool.cmdShiftCtrl, keyLabel: "]")))
            out.append(ShortcutCommand(id: "network.hosts.update", title: L("Update remote hosts files"), owner: id))
        }
        if partOn("scanner") { out.append(ShortcutCommand(id: "network.scanner", title: L("Open the network scanner"), owner: id)) }
        if partOn("traffic") {
            out.append(ShortcutCommand(id: "network.traffic", title: L("Open traffic per app"), owner: id))
            out.append(ShortcutCommand(id: "network.mini", title: L("Show or hide the mini traffic graph"), owner: id))
        }
        if partOn("dns") { out.append(ShortcutCommand(id: "network.dns", title: L("Open the DNS switcher"), owner: id)) }
        return out
    }

    func perform(_ commandID: String) {
        switch commandID {
        case "network.hosts": openHosts()
        case "network.hosts.previous": hosts.step(-1)
        case "network.hosts.next": hosts.step(1)
        case "network.hosts.update": hosts.ensureLoaded(); hosts.updateRemotes(manual: true)
        case "network.scanner": openScanner()
        case "network.traffic": openTraffic()
        case "network.mini": traffic.toggleMini()
        case "network.dns": openDNS()
        default: break
        }
    }

    var openWindow: (() -> Void)? {
        { [weak self] in
            guard let self else { return }
            if self.partOn("hosts") { self.openHosts() } else if self.partOn("scanner") { self.openScanner() } else if self.partOn("traffic") { self.openTraffic() } else { self.openDNS() }
        }
    }
    var menuBarText: String? { nil }

    /// Command-line and link actions that need the app (windows, password prompts).
    func run(_ action: String, arguments: [String]) throws -> String {
        let positional = RunArguments(arguments).words
        switch action {
        case "open":
            switch positional.first ?? "hosts" {
            case "hosts": openHosts()
            case "scanner": openScanner()
            case "traffic": openTraffic()
            case "dns": openDNS()
            case let w: throw ToolError(message: Lf(L("Unknown window “%@”. Choose hosts, scanner, traffic or dns."), w))
            }
            return ""
        case "activate":
            hosts.ensureLoaded()
            let name = positional.joined(separator: " ")
            guard let p = hosts.library.profiles.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                throw ToolError(message: Lf(L("No hosts profile is called “%@”."), name))
            }
            guard hosts.activate(p.id) else { throw ToolError(message: hosts.status) }
            return Lf(L("“%@” is now the hosts file."), p.name)
        case "dns":
            guard positional.first == "apply", positional.count >= 2 else { throw ToolError(message: L("Use: dns apply <server name>|automatic [--service name].")) }
            var service: String?
            if let i = arguments.firstIndex(of: "--service"), i + 1 < arguments.count { service = arguments[i + 1] }
            let name = positional.dropFirst().filter { $0 != service }.joined(separator: " ")
            try dns.applyNamed(name, service: service)
            return dns.status
        default:
            throw ToolError(message: Lf(L("Network Tools has no action “%@” in the app."), action))
        }
    }

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "network.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("hosts", L("Hosts editor: warning, backups, file format, duplicates"), ["hosts", "etc", "backup", "encoding", "bom", "duplicate", "loopback", "leading spaces", "additional"]),
            e("profiles", L("Hosts profiles: remote update interval, put back after outside changes"), ["profile", "remote", "combined", "gas mask", "interval", "restore"]),
            e("scanner", L("Network scanner: threads, probes, ports, display, columns"), ["scan", "lan", "ip", "ping", "port", "threads", "arp", "mac", "angry ip"]),
            e("openers", L("Network scanner: Open with commands"), ["open with", "ssh", "telnet", "ping", "traceroute", "browser", "command"]),
            e("traffic", L("Traffic: background counting, units, alerts, data plan"), ["traffic", "bandwidth", "glasswire", "data plan", "alert", "incognito"]),
            e("dns", L("DNS switcher: servers, flush, router fallback, speed test, at login"), ["dns", "server", "flush", "cloudflare", "quad9", "ipv6", "speed", "jumper"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(NetworkSettings()) ?? [:] }
    func resetSettings() { save(NetworkSettings()) }
}
