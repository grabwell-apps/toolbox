import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// System Diagnostics: processes, what's using a file, connections, launch items with a task editor, drive health,
/// system information with sensors, USB devices and a menu bar monitor. Readings run only while something visible
/// (or a switched-on alert) needs them, at low priority.
final class DiagTool: ObservableObject, ToolModule {
    let id = "system"
    let model: AppModel
    weak var controller: AppController?
    var reregister: (() -> Void)?

    @Published private(set) var settings: DiagSettings
    @Published var state = DiagState()
    private(set) var active = false
    let readings = Readings()
    lazy var processes = ProcSession(tool: self)
    lazy var locks = LockSession(tool: self)
    lazy var connections = ConnSession(tool: self)
    lazy var launch = StartupSession(tool: self)
    lazy var drives = DriveSession(tool: self)
    lazy var info = InfoSession(tool: self)
    lazy var usb = USBSession(tool: self)
    lazy var monitor = MonitorBar(tool: self)
    lazy var extras = DiagExtras(tool: self)
    var taskSession: TaskSession?
    let alerts = AlertEngine()
    private var power = PowerWatch()
    private var observers: [NSObjectProtocol] = []
    private var subscriptions: Set<AnyCancellable> = []
    private var lastParts: [Bool] = []

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("system", default: DiagSettings())
        model.$settings.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.partsChanged() } }.store(in: &subscriptions)
        readings.tool = self
    }

    // MARK: Files

    var folder: URL { model.dataFolder.appendingPathComponent("System Diagnostics") }
    var stateURL: URL { folder.appendingPathComponent("state.json") }
    var revisionsFolder: URL { folder.appendingPathComponent("Task Revisions") }

    func saveState() { System.writeOwn(state.encoded(), to: stateURL) }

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

    // MARK: Settings

    func save(_ s: DiagSettings) {
        let old = settings
        settings = s
        model.saveToolSettings(id, s)
        if old.monitor != s.monitor || old.extras != s.extras || old.alerts != s.alerts || old.drives != s.drives || old.usb != s.usb || old.launch.changeWatcher != s.launch.changeWatcher { syncBackground() }
        if old.processes.interval != s.processes.interval { processes.restartTimer() }
        if old.connections.interval != s.connections.interval { connections.restartTimer() }
        if old.sensors.interval != s.sensors.interval { readings.reschedule() }
    }
    func update(_ f: (inout DiagSettings) -> Void) { var s = settings; f(&s); if s != settings { save(s) } }

    func reloadFromStore() {
        let fresh = model.toolSettings(id, default: DiagSettings())
        if fresh != settings { save(fresh) }
    }

    // MARK: Starting and stopping

    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on {
            settings = model.toolSettings(id, default: DiagSettings())
            state = DiagState.decode(try? Data(contentsOf: stateURL))
            lastParts = descriptor.parts.map { partOn($0.id) }
            observers.append(NotificationCenter.default.addObserver(forName: AppModel.toolSettingsReloaded, object: model, queue: .main) { [weak self] _ in self?.reloadFromStore() })
            syncBackground()
        } else {
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers = []
            withdrawAlerts()
            monitor.stop()
            extras.stop()
            usb.stopWatching()
            drives.stopBackground()
            launch.stopWatcher()
            readings.stopAll()
            processes.stop(); connections.stop(); locks.stop(); launch.stop(); info.stop()
            for n in DiagTool.windowNames { controller?.windows.forget(n) }
            saveState()
        }
        reregister?()
    }

    static let windowNames = ["diag-processes", "diag-locks", "diag-connections", "diag-launch", "diag-task", "diag-drives", "diag-info", "diag-usb", "diag-inspector", "diag-file", "diag-smart"]

    /// Background parts: the menu bar monitor, alerts, the USB watcher, drive detection and the launch change watcher.
    func syncBackground() {
        guard active else { return }
        if partOn("monitor") { monitor.sync() } else { monitor.stop() }
        if partOn("usb") && (settings.usb.notifyConnect || settings.usb.notifyDisconnect || settings.usb.openOnConnect || !settings.usb.onConnect.isEmpty || !settings.usb.onDisconnect.isEmpty || settings.usb.menuCount) { usb.startWatching() } else { usb.stopWatching() }
        if partOn("drives") { drives.syncBackground() } else { drives.stopBackground() }
        if partOn("launchitems") && settings.launch.changeWatcher { launch.startWatcher() } else { launch.stopWatcher() }
        readings.setWanted("alerts", settings.alerts.contains(where: \.enabled))
        if partOn("monitor") || partOn("hardware") { extras.sync() } else { extras.stop() }
    }

    var busyDescription: String? {
        if launch.scanning { return L("A launch item scan is running.") }
        if usb.speedRunning { return L("A USB speed test is running.") }
        return nil
    }

    // MARK: Alerts (two readings in a row, once per episode, withdrawn on recovery and at quit)

    func feedAlerts(_ r: Readings) {
        let now = Date()
        let rules = settings.alerts
        var events: [AlertEngine.Event] = []
        for rule in rules where rule.enabled {
            let v: Double?
            switch rule.metric {
            case .cpu: v = r.cpu.total
            case .loadAverage: v = r.load.first
            case .memoryPressure: v = r.memory.pressurePercent
            case .freeMemory: v = Double(r.memory.free + r.memory.cached) / 1e9
            case .diskFree: v = r.startupDisk.map { Double($0.free) / 1e9 }
            case .diskUsed: v = r.startupDisk.flatMap { $0.total > 0 ? Double($0.total - $0.free) / Double($0.total) * 100 : nil }
            case .temperature: v = rule.sensor.isEmpty ? r.sensors.filter { $0.kind == .temperature }.map(\.value).max() : r.sensors.first { $0.id == rule.sensor }?.value
            case .battery: v = r.battery.present ? Double(r.battery.level) : nil
            case .gpu: v = r.gpu
            case .browserMemory: v = r.browserMemory
            }
            events += alerts.feed(rule, value: v, charging: r.battery.present ? !r.battery.isDischarging : nil, at: now)
        }
        for t in power.feed(r.battery) where settings.alerts.contains(where: { $0.enabled && $0.metric == .battery }) { System.notify(t, body: "") }
        apply(events)
    }

    func apply(_ events: [AlertEngine.Event]) {
        for e in events {
            switch e {
            case .post(let id, let text, let sound, let command):
                System.notify(L("System Diagnostics"), body: text, id: "diag.alert." + id)
                if sound { System.playAlertSound() }
                if settings.alerts.first(where: { $0.id == id })?.flash == true { monitor.flash() }
                if !command.isEmpty { System.runUserCommand(command) }
                state.logAlarm(text, at: Date())
            case .withdraw(let id):
                System.withdrawNotification("diag.alert." + id)
            }
        }
        if !events.isEmpty { saveState() }
    }

    func withdrawAlerts() { apply(alerts.withdrawAll()) }

    // MARK: Windows

    func openProcesses(select pid: Int32? = nil) {
        guard let c = controller else { return }
        _ = c.windows.show("diag-processes", title: L("Processes"), size: CGSize(width: 1100, height: 720), min: CGSize(width: 640, height: 420)) { ProcessesView(session: self.processes) }
        c.windows.exporters["diag-processes"] = { [weak self] in self?.processes.save() }
        c.windows.shouldClose["diag-processes"] = { [weak self] in self?.processes.stop(); return true }
        processes.start()
        if let pid { processes.select(pid) }
    }

    func openLocks(_ paths: [String] = []) {
        guard let c = controller else { return }
        _ = c.windows.show("diag-locks", title: L("What's Using This"), size: CGSize(width: 680, height: 520), min: CGSize(width: 480, height: 320)) { LocksView(session: self.locks) }
        c.windows.shouldClose["diag-locks"] = { [weak self] in self?.locks.stop(); return true }
        locks.open(paths)
    }

    func openConnections(process: String? = nil) {
        guard let c = controller else { return }
        _ = c.windows.show("diag-connections", title: L("Connections"), size: CGSize(width: 1040, height: 620), min: CGSize(width: 600, height: 360)) { ConnectionsView(session: self.connections) }
        c.windows.shouldClose["diag-connections"] = { [weak self] in self?.connections.stop(); return true }
        if let process { connections.filterText = process }
        connections.start()
    }

    func openLaunchItems() {
        guard let c = controller else { return }
        _ = c.windows.show("diag-launch", title: L("Launch Items"), size: CGSize(width: 1180, height: 680), min: CGSize(width: 720, height: 440)) { LaunchItemsView(session: self.launch) }
        c.windows.exporters["diag-launch"] = { [weak self] in self?.launch.export() }
        c.windows.shouldClose["diag-launch"] = { [weak self] in
            guard let self else { return true }
            if self.launch.scanning { self.launch.stopScan() }
            return true
        }
        launch.opened()
    }

    func openDrives() {
        guard let c = controller else { return }
        _ = c.windows.show("diag-drives", title: L("Drive Health"), size: CGSize(width: 900, height: 640), min: CGSize(width: 600, height: 420)) { DrivesView(session: self.drives) }
        drives.opened()
    }

    func openInfo(_ tab: InfoSession.Tab? = nil) {
        guard let c = controller else { return }
        if let tab { info.tab = tab }
        else if !c.windows.isVisible("diag-info") {
            switch settings.infoStart { case .last: break; case .summary: info.tab = .summary; case .sensors: info.tab = .sensors; case .hardware: info.tab = .hardware }
        }
        _ = c.windows.show("diag-info", title: L("System Information"), size: CGSize(width: 980, height: 680), min: CGSize(width: 620, height: 420)) { SystemInfoView(session: self.info) }
        c.windows.shouldClose["diag-info"] = { [weak self] in self?.info.stop(); return true }
        info.start()
    }

    func openUSB() {
        guard let c = controller else { return }
        _ = c.windows.show("diag-usb", title: L("USB Devices"), size: CGSize(width: 1040, height: 600), min: CGSize(width: 600, height: 360)) { USBView(session: self.usb) }
        usb.refresh()
    }

    /// Ejects a volume; when macOS refuses because something holds it, offers the "What's using this" window.
    func eject(_ volume: String) {
        switch System.ejectChecked(volume) {
        case .success: break
        case .failure(let e):
            let a = System.ask("diag.eject-failed", title: Lf(L("“%@” couldn't be ejected"), (volume as NSString).lastPathComponent),
                               text: e.reason + "\n\n" + L("See which apps are using it?"), buttons: [L("Show What's Using It"), L("Cancel")])
            if a == 0 { openLocks([volume]) }
        }
    }

    // MARK: Menu, commands, settings page

    func menuItems() -> [NSMenuItem] {
        var out: [NSMenuItem] = []
        if partOn("processes") { out.append(ClosureMenuItem(title: L("Processes…")) { [weak self] in self?.openProcesses() }) }
        if partOn("locks") { out.append(ClosureMenuItem(title: L("What's Using This…")) { [weak self] in self?.chooseAndOpenLocks() }) }
        if partOn("connections") { out.append(ClosureMenuItem(title: L("Connections…")) { [weak self] in self?.openConnections() }) }
        if partOn("launchitems") { out.append(ClosureMenuItem(title: L("Launch Items…")) { [weak self] in self?.openLaunchItems() }) }
        if partOn("drives") { out.append(ClosureMenuItem(title: L("Drive Health…")) { [weak self] in self?.openDrives() }) }
        if partOn("hardware") { out.append(ClosureMenuItem(title: L("System Information…")) { [weak self] in self?.openInfo() }) }
        if partOn("usb") { out.append(ClosureMenuItem(title: L("USB Devices…")) { [weak self] in self?.openUSB() }) }
        if partOn("monitor") || partOn("hardware") {
            let sub = NSMenu()
            for f in FloatingMonitor.allCases {
                let i = ClosureMenuItem(title: f.title) { [weak self] in self?.extras.toggleFloating(f) }
                i.state = extras.floating.contains(f) ? .on : .off
                sub.addItem(i)
            }
            sub.addItem(.separator())
            let o = ClosureMenuItem(title: L("On-Screen Overlay")) { [weak self] in self?.update { $0.extras.overlayOn.toggle() } }
            o.state = settings.extras.overlayOn ? .on : .off
            sub.addItem(o)
            let item = NSMenuItem(title: L("Floating Monitors"), action: nil, keyEquivalent: "")
            item.submenu = sub
            out.append(item)
        }
        return out
    }

    func chooseAndOpenLocks() {
        let picked = System.chooseFiles(title: L("Choose files or folders to check"))
        openLocks(picked.map(\.path))
    }

    func settingsContent() -> AnyView { AnyView(DiagSettingsPage(tool: self)) }

    var commands: [ShortcutCommand] {
        var out: [ShortcutCommand] = []
        if partOn("processes") { out.append(ShortcutCommand(id: "system.processes", title: L("Open the process list"), owner: id)) }
        if partOn("locks") { out.append(ShortcutCommand(id: "system.locks", title: L("Check what's using files"), owner: id)) }
        if partOn("connections") { out.append(ShortcutCommand(id: "system.connections", title: L("Open the connections list"), owner: id)) }
        if partOn("launchitems") { out.append(ShortcutCommand(id: "system.launchitems", title: L("Open launch items"), owner: id)) }
        if partOn("drives") { out.append(ShortcutCommand(id: "system.drives", title: L("Open drive health"), owner: id)) }
        if partOn("hardware") { out.append(ShortcutCommand(id: "system.info", title: L("Open system information"), owner: id)) }
        if partOn("usb") { out.append(ShortcutCommand(id: "system.usb", title: L("Open USB devices"), owner: id)) }
        if partOn("monitor") { out.append(ShortcutCommand(id: "system.pausemonitor", title: L("Pause or resume the menu bar monitor"), owner: id)) }
        return out
    }

    func perform(_ commandID: String) {
        switch commandID {
        case "system.processes": openProcesses()
        case "system.locks": chooseAndOpenLocks()
        case "system.connections": openConnections()
        case "system.launchitems": openLaunchItems()
        case "system.drives": openDrives()
        case "system.info": openInfo()
        case "system.usb": openUSB()
        case "system.pausemonitor": update { $0.monitor.paused.toggle() }
        default: break
        }
    }

    /// Finder's right-click item "What's Using This?".
    func perform(finder command: String, paths: [String]) {
        if command == "whosusing" { openLocks(paths) }
    }

    var openWindow: (() -> Void)? { { [weak self] in self?.openProcesses() } }
    var menuBarText: String? { nil }

    /// Command-line and link actions that need the app (windows).
    func run(_ action: String, arguments: [String]) throws -> String {
        let positional = RunArguments(arguments).words
        switch action {
        case "open":
            let what = positional.first ?? "processes"
            let rest = positional.dropFirst().map { ($0 as NSString).expandingTildeInPath }
            switch what {
            case "processes": openProcesses()
            case "locks": openLocks(Array(rest))
            case "connections": openConnections()
            case "launchitems": openLaunchItems()
            case "drives": openDrives()
            case "sensors": openInfo(.sensors)
            case "info", "hardware": openInfo()
            case "usb": openUSB()
            default: throw ToolError(message: Lf(L("Unknown window “%@”. Choose processes, locks, connections, launchitems, drives, sensors, usb or info."), what))
            }
            return ""
        case "eject":
            // Desktop shortcuts made by Drive Health call this with the volume's path.
            guard let v = positional.first.map({ $0.split(separator: "=", maxSplits: 1).last.map(String.init) ?? $0 }), v.hasPrefix("/Volumes/") || System.selfTest else {
                throw ToolError(message: L("Only volumes under /Volumes can be ejected this way."))
            }
            eject(v)
            return ""
        case "floating":
            guard let f = FloatingMonitor(rawValue: positional.first ?? "cpuUsage") else { throw ToolError(message: L("Choose cpuUsage, cpuHistory or gpuHistory.")) }
            extras.toggleFloating(f)
            return ""
        default:
            throw ToolError(message: Lf(L("System Diagnostics has no action “%@” in the app."), action))
        }
    }

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "system.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("processes", L("Processes: refresh speed, colours, highlight time"), ["process", "refresh", "interval", "colour", "highlight", "tree", "heatmap", "confirm"]),
            e("locks", L("What's using this: ask before ending my processes"), ["lock", "file", "end task", "confirm", "locksmith"]),
            e("connections", L("Connections: host names, refresh"), ["tcp", "udp", "endpoint", "dns", "resolve"]),
            e("launch", L("Launch items: Apple items, signatures, VirusTotal, change watcher"), ["launch agent", "daemon", "login item", "virustotal", "signature", "watcher", "editor"]),
            e("drives", L("Drive health: refresh, temperature alarms, sounds"), ["smart", "drive", "ssd", "temperature", "alarm", "auto refresh"]),
            e("sensors", L("Sensors: polling, log file, °C or °F"), ["sensor", "temperature", "fan", "log", "fahrenheit", "celsius"]),
            e("usb", L("USB devices: notifications, plug-in commands, view"), ["usb", "device", "notify", "command", "serial"]),
            e("monitor", L("Menu bar monitor: modules, styles, top processes"), ["menu bar", "monitor", "stats", "istat", "graph", "dock"]),
            e("extras", L("Floating monitors, on-screen overlay, shared readings, Bluetooth batteries, network meter"), ["overlay", "floating", "bluetooth", "airpods", "public address", "wi-fi", "widget"]),
            e("alerts", L("Alerts: CPU, memory, disk space, battery, temperature"), ["alert", "notify", "threshold", "battery", "low disk"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(DiagSettings()) ?? [:] }
    func resetSettings() { save(DiagSettings()) }
}

/// Whole-Mac readings shared by the monitor, the information window, the process summary and alerts. Sampling runs
/// only while one of them wants it, on a utility queue, at the slowest interval that still serves everyone.
final class Readings: ObservableObject {
    weak var tool: DiagTool?
    @Published private(set) var cpu = CPULoad(user: 0, system: 0, idle: 100)
    @Published private(set) var cores: [CPULoad] = []
    @Published private(set) var memory = MemoryReading()
    @Published private(set) var load: [Double] = []
    @Published private(set) var battery = BatteryReading()
    @Published private(set) var sensors: [SensorReading] = []
    @Published private(set) var gpu: Double?
    @Published private(set) var gpuModel = ""
    @Published private(set) var diskRead = 0.0
    @Published private(set) var diskWrite = 0.0
    @Published private(set) var netIn = 0.0
    @Published private(set) var netOut = 0.0
    @Published private(set) var packetsIn = 0.0
    @Published private(set) var packetsOut = 0.0
    @Published private(set) var interface = ""
    @Published private(set) var startupDisk: (total: Int64, free: Int64)?
    /// Read only while an enabled alert rule watches browser memory.
    @Published private(set) var browserMemory: Double?
    @Published private(set) var version = 0
    var cpuHistory = History(), memoryHistory = History(), diskReadHistory = History(), diskWriteHistory = History()
    var netInHistory = History(), netOutHistory = History(), gpuHistory = History(), batteryHistory = History(capacity: 720)
    var coreHistories: [History] = []
    var sensorHistories: [String: History] = [:]
    /// Name of the busiest process at each reading (only while someone asks for it: the CPU graph's hover).
    var topProcessNote = false
    private var wanted: Set<String> = []
    private var timer: Repeater?
    private var lastDisk: (DiskCounters, Date)?
    private var lastNet: (NetCounters, Date)?
    private var sensorStamps: [String: Date] = [:]
    private let queue = DispatchQueue(label: "diag.readings", qos: .utility)
    private var busy = false
    private let topTable = ProcessTable()
    private var sensorLogLast: Date?

    var isRunning: Bool { timer != nil || (System.selfTest && !wanted.isEmpty) }
    var wants: Set<String> { wanted }

    func setWanted(_ who: String, _ on: Bool) {
        let before = wanted
        if on { wanted.insert(who) } else { wanted.remove(who) }
        if before != wanted { reschedule() }
    }

    func stopAll() { wanted = []; reschedule() }

    var interval: Double {
        guard let t = tool else { return 2 }
        var list: [Double] = []
        if wanted.contains("info") || wanted.contains("processes") { list.append(t.settings.sensors.interval) }
        if wanted.contains("monitor") { list.append(t.monitor.fastestInterval) }
        if wanted.contains("alerts") { list.append(5) }
        if wanted.contains("sensorlog") { list.append(Double(t.settings.sensors.logInterval)) }
        if !wanted.isDisjoint(with: ["overlay", "share", "floating"]) { list.append(2) }
        return max(0.5, list.min() ?? 2)
    }

    func reschedule() {
        timer?.invalidate(); timer = nil
        guard !wanted.isEmpty else { return }
        sample()
        timer = Repeater("diagnostics.readings", every: interval, tolerance: 0.2) { [weak self] in self?.sample() }
    }

    /// One round of readings (synchronous in the self-test so checks see the result at once).
    func sample() {
        guard !busy else { return }
        busy = true
        let wantSensors = !wanted.isDisjoint(with: ["info", "monitor", "alerts", "sensorlog", "overlay", "share"])
        let wantTop = topProcessNote
        let wantBrowsers = wanted.contains("alerts") && (tool?.settings.alerts.contains { $0.enabled && $0.metric == .browserMemory } ?? false)
        let work = { [weak self] in
            guard let self else { return }
            let c = System.cpuLoad()
            let m = System.memory()
            let l = System.loadAverage()
            let b = System.battery()
            let s = wantSensors ? System.sensors() : []
            let g = System.gpuUsage()
            let dc = System.diskCounters()
            let (nc, iface) = System.netCounters()
            let sd = System.volumeSpace("/")
            var top = ""
            var browsers: Double?
            if wantTop || wantBrowsers {
                let list = System.processList(apps: [:])
                if wantBrowsers { browsers = BrowserMemory.total(list) }
                if wantTop {
                    self.topTable.update(list, at: Date())
                    if let r = self.topTable.rows(ProcQuery(sort: .cpu), myUID: getuid()).first, let cpu = r.rates.cpu { top = "\(r.entry.name) \(DiagFormat.percent(cpu))" }
                }
            }
            let done: () -> Void = { self.browserMemory = browsers; self.store(c, m, l, b, s, g, dc, nc, iface, sd, top) }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { queue.async(execute: work) }
    }

    private func store(_ c: (total: CPULoad, cores: [CPULoad]), _ m: MemoryReading, _ l: [Double], _ b: BatteryReading, _ s: [SensorReading],
                       _ g: (percent: Double?, model: String), _ dc: DiskCounters, _ nc: NetCounters, _ iface: String, _ sd: (total: Int64, free: Int64)?, _ top: String) {
        busy = false
        let now = Date()
        cpu = c.total; cores = c.cores; memory = m; load = l; battery = b; gpu = g.percent; gpuModel = g.model; interface = iface; startupDisk = sd
        if !s.isEmpty { sensors = SensorPolling.merge(old: sensors, new: s, periods: tool?.settings.sensors.periods ?? [:], last: &sensorStamps, now: now) }
        if let (old, t) = lastDisk {
            let dt = now.timeIntervalSince(t)
            diskRead = CounterRate.perSecond(old.bytesRead, dc.bytesRead, seconds: dt); diskWrite = CounterRate.perSecond(old.bytesWritten, dc.bytesWritten, seconds: dt)
        }
        lastDisk = (dc, now)
        if let (old, t) = lastNet {
            let dt = now.timeIntervalSince(t)
            netIn = CounterRate.perSecond(old.bytesIn, nc.bytesIn, seconds: dt); netOut = CounterRate.perSecond(old.bytesOut, nc.bytesOut, seconds: dt)
            packetsIn = CounterRate.perSecond(old.packetsIn, nc.packetsIn, seconds: dt); packetsOut = CounterRate.perSecond(old.packetsOut, nc.packetsOut, seconds: dt)
        }
        lastNet = (nc, now)
        cpuHistory.add(cpu.total, note: top)
        memoryHistory.add(m.pressurePercent)
        diskReadHistory.add(diskRead); diskWriteHistory.add(diskWrite)
        netInHistory.add(netIn); netOutHistory.add(netOut)
        if let p = g.percent { gpuHistory.add(p) }
        if b.present { batteryHistory.add(Double(b.level)) }
        if coreHistories.count != c.cores.count { coreHistories = c.cores.map { _ in History(capacity: 60) } }
        for (i, core) in c.cores.enumerated() { coreHistories[i].add(core.total) }
        for r in s { sensorHistories[r.id, default: History()].add(r.value) }
        version += 1
        guard let t = tool else { return }
        if wanted.contains("alerts") { t.feedAlerts(self) }
        if wanted.contains("monitor") { t.monitor.refresh() }
        if wanted.contains("sensorlog") { logSensors(t) }
        if !wanted.isDisjoint(with: ["monitor", "overlay", "share", "floating"]) { t.extras.readingsChanged(self) }
    }

    private func logSensors(_ t: DiagTool) {
        let st = t.settings.sensors
        guard st.logOn, !st.logFile.isEmpty, !sensors.isEmpty else { return }
        let now = Date()
        if let l = sensorLogLast, now.timeIntervalSince(l) < Double(st.logInterval) - 0.5 { return }
        sensorLogLast = now
        let list = st.layout.apply(sensors)
        System.appendLine(SensorLog.line(list, at: now), header: SensorLog.header(list), to: URL(fileURLWithPath: (st.logFile as NSString).expandingTildeInPath))
    }
}
