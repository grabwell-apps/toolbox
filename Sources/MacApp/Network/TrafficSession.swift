import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// Traffic per app: one reading a second while the Traffic window or the mini graph is open (or always, when the
/// user turns on background counting). Readings turn into the graph's history, usage totals and alerts. Nothing is
/// read while no one is looking unless asked; the self-test feeds readings by hand.
final class TrafficSession: ObservableObject {
    unowned let tool: NetworkTool

    enum Tab: String, CaseIterable {
        case graph, usage, alerts
        var title: String { self == .graph ? L("Graph") : self == .usage ? L("Usage") : L("Alerts") }
    }
    enum UsageView: String, CaseIterable {
        case apps, hosts, kinds
        var title: String { self == .apps ? L("Apps") : self == .hosts ? L("Hosts") : L("Traffic types") }
    }

    @Published var tab: Tab = .graph
    /// VirusTotal answers by app name ("0/72", "unknown", …) and the line under the list.
    @Published var vtResults: [String: (text: String, flagged: Bool)] = [:]
    @Published var vtState = ""
    @Published var range: TrafficRange = .fiveMinutes
    /// Timeline zoom (1× = the whole range) and where the zoomed part sits (1 = newest).
    @Published var zoom = 1.0
    @Published var position = 1.0
    /// When the screen locked or the Mac went to sleep (nil while the user is here).
    var awaySince: Date?
    var awayObservers: [(NotificationCenter, NSObjectProtocol)] = []
    @Published var usageView: UsageView = .apps
    @Published var period: TrafficHistory.UsagePeriod = .day
    @Published var locality: TrafficHistory.Locality = .both
    @Published var alertSort: AlertsLog.Sort = .date
    @Published private(set) var history = TrafficHistory()
    @Published private(set) var alerts = AlertsLog()
    /// The point the user clicked on the graph (nil: live).
    @Published var inspected: Date?
    /// Apps shown on the graph (empty: all, as a total).
    @Published var graphApps: Set<String> = []
    @Published private(set) var rateIn: Double = 0
    @Published private(set) var rateOut: Double = 0
    @Published private(set) var running = false
    @Published var status = ""
    @Published var statusIsError = false
    @Published var windowOpen = false
    @Published private(set) var miniShown = false
    @Published private(set) var names: [String: String] = [:]

    private let counter = TrafficCounter()
    private var timer: Repeater?
    private var batcher = FirstActivityBatcher()
    private var lastSummary: String?
    private var ticks = 0
    private var pathToken: AnyObject?
    private var online = true
    private var lastBandwidthAlert = Date.distantPast
    private var loaded = false
    private let queue = DispatchQueue(label: "network.traffic", qos: .utility)
    private var reading = false

    init(tool: NetworkTool) { self.tool = tool }

    var settings: TrafficSettings { tool.settings.traffic }
    var historyURL: URL { tool.folder.appendingPathComponent("traffic.json") }
    var alertsURL: URL { tool.folder.appendingPathComponent("alerts.json") }

    func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        history = TrafficHistory.decode(try? Data(contentsOf: historyURL))
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        alerts = (try? Data(contentsOf: alertsURL)).flatMap { try? dec.decode(AlertsLog.self, from: $0) } ?? AlertsLog()
        cleanupApps()
    }

    func saveHistory() { System.writeOwn(history.encoded(), to: historyURL) }
    func saveAlerts() {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970
        System.writeOwn((try? e.encode(alerts)) ?? Data(), to: alertsURL)
    }

    // MARK: Counting on and off

    /// Whether readings should run now.
    var wanted: Bool {
        tool.active && tool.partOn("traffic") && !settings.incognito && (windowOpen || miniShown || settings.recordInBackground)
    }

    func syncSampling() {
        if wanted { start() } else { stop() }
    }

    private func start() {
        guard !running else { return }
        ensureLoaded()
        running = true
        counter.reset()
        batcher.start(Date(), firstEver: tool.state.trafficFirstRun)
        if tool.state.trafficFirstRun { tool.state.trafficFirstRun = false; tool.saveState() }
        lastSummary = nil
        if pathToken == nil { pathToken = System.watchPath { [weak self] up in self?.pathChanged(up) } }
        guard !System.selfTest else { return }
        startAwayWatch()
        timer = Repeater("network.traffic", every: 1, tolerance: 0.2) { [weak self] in self?.tick() }
    }

    private func stop() {
        timer?.invalidate(); timer = nil
        if running { saveHistory(); saveAlerts() }
        running = false
        rateIn = 0; rateOut = 0
        System.stopWatching(pathToken); pathToken = nil
        System.pathHandlers = []
        stopAwayWatch()
    }

    func stopAll() {
        if miniShown { hideMini() }
        windowOpen = false
        stop()
    }

    // MARK: Readings

    /// One reading: per-app amounts since the last one. Off the main thread outside tests.
    func tick(now: Date = Date()) {
        guard running, !reading else { return }
        reading = true
        let work = { [weak self] in
            guard let self else { return }
            let text = System.nettopReading()
            let idle = System.trafficIdleSeconds()
            let summary = self.ticks % 10 == 0 ? System.networkSummary() : nil
            let parsed = TrafficParse.connections(text)
            var paths: [String: String] = [:]
            let skip = Set(self.settings.incognitoApps)
            var procs = parsed.processes
            for (pid, p) in procs {
                let app = TrafficSession.appName(p.name)
                if skip.contains(app) { procs[pid] = nil; continue }
                if self.history.apps[app] == nil || self.history.apps[app]?.path.isEmpty == true { paths[app] = System.trafficProgramPath(pid) }
            }
            let apps = self.counter.feed(procs, appName: { _, n in TrafficSession.appName(n) })
            let conns = self.counter.feed(connections: parsed.connections.filter { !skip.contains(TrafficSession.appName($0.process)) })
            let onMain = {
                self.reading = false
                self.ticks += 1
                self.apply(now: now, apps: apps, hosts: conns.hosts, kinds: conns.kinds, idle: self.settings.markIdle && idle > 300, paths: paths, summary: summary)
            }
            if System.selfTest { onMain() } else { DispatchQueue.main.async(execute: onMain) }
        }
        if System.selfTest { work() } else { queue.async(execute: work) }
    }

    /// nettop names helper processes "Safari Networking.123" or "com.apple.WebKit.Networking": the first word or the
    /// last part of a reverse-domain name.
    static func appName(_ process: String) -> String {
        let t = process.trimmingCharacters(in: .whitespaces)
        if t.contains("."), !t.contains(" "), t.split(separator: ".").count >= 3 { return t.split(separator: ".").dropLast().last.map(String.init) ?? t }
        return t.isEmpty ? L("Unknown") : t
    }

    private func apply(now: Date, apps: [String: InOut], hosts: [String: InOut], kinds: [TrafficKind: InOut], idle: Bool, paths: [String: String], summary: String?) {
        let total = apps.values.reduce(InOut(), +)
        rateIn = Double(total.i); rateOut = Double(total.o)
        let newApps = apps.keys.filter { history.apps[$0] == nil }.sorted()
        history.add(at: now, apps: apps, hosts: hosts, kinds: kinds, idle: idle, paths: paths)
        if settings.reverseDNS { lookUpNames(Array(hosts.keys)) }
        if settings.virusTotal && settings.virusTotalAuto && !newApps.isEmpty { checkVirusTotal(newApps) }
        for a in newApps where batcher.add(a, now: now) {
            alert(.firstActivity, Lf(L("%@ used the network for the first time."), a), app: a, notify: false)
        }
        if let list = batcher.flush(now), settings.monitor(.firstActivity), settings.notifications {
            System.notify(L("New network activity"), body: list.count == 1 ? Lf(L("%@ used the network for the first time."), list[0]) : Lf(L("%d apps used the network for the first time: %@"), list.count, list.joined(separator: ", ")))
        }
        if let s = summary {
            if let old = lastSummary, old != s {
                let dnsPart = { (x: String) in x.components(separatedBy: "|").first ?? "" }
                if dnsPart(old) != dnsPart(s) { alert(.dnsChanged, L("The Mac's DNS servers changed.")) } else { alert(.proxyChanged, L("The Mac's proxy settings changed.")) }
            }
            lastSummary = s
        }
        if now.timeIntervalSince(lastBandwidthAlert) > 600, BandwidthWatch.isHigh(history.minutes) {
            lastBandwidthAlert = now
            alert(.bandwidthHigh, L("Traffic in the last minute is well above the hour's average."))
        }
        checkDataPlan(now: now)
        if ticks % 60 == 1 { watchDevices(); watchApps(Array(apps.keys)) }
        if ticks % 60 == 0 { saveHistory() }
    }

    private func lookUpNames(_ hosts: [String]) {
        let todo = hosts.filter { names[$0] == nil }
        guard !todo.isEmpty else { return }
        for h in todo { names[h] = "" }
        let work = { [weak self] in
            let found = todo.compactMap { h in System.reverseDNS(h).map { (h, $0) } }
            let onMain = { for (h, n) in found { self?.names[h] = n } }
            if System.selfTest { onMain() } else { DispatchQueue.main.async(execute: onMain) }
        }
        if System.selfTest { work() } else { queue.async(execute: work) }
    }

    func checkDataPlan(now: Date = Date()) {
        let plan = settings.dataPlan
        guard plan.on, settings.monitor(.dataPlan) else { return }
        let used = history.total(since: plan.periodStart(now)).total
        if plan.shouldWarn(used: used, now: now, warned: tool.state.dataPlanWarned) {
            tool.state.dataPlanWarned = plan.periodStart(now); tool.saveState()
            alert(.dataPlan, Lf(L("You've used %@ of your %@ data plan."), TrafficFormat.amount(used), TrafficFormat.amount(plan.limitBytes)))
        }
    }

    private func pathChanged(_ up: Bool) {
        guard up != online else { return }
        online = up
        alert(.internetLost, up ? L("The internet connection is back.") : L("The internet connection was lost."))
    }

    // MARK: Alerts

    /// Logs an alert when its monitor is on, and shows a notification when notifications are on.
    func alert(_ kind: TrafficAlertKind, _ text: String, app: String = "", notify: Bool = true) {
        guard settings.monitor(kind) else { return }
        ensureLoaded()
        alerts.add(TrafficAlert(date: Date(), kind: kind, text: text, app: app))
        saveAlerts()
        tool.menuChanged()
        if notify, settings.notifications, !settings.snoozed(at: Date()) { System.notify(kind.title, body: text) }
    }

    var snoozed: Bool { settings.snoozed(at: Date()) }
    /// Holds back notifications for 24 hours (alerts still go to the list); calling again while snoozed ends it.
    func toggleSnooze() {
        let until = snoozed ? 0 : Date().timeIntervalSince1970 + TrafficSettings.snoozeLength
        tool.update { $0.traffic.snoozeUntil = until }
    }

    func markAllRead() { alerts.markAllRead(); saveAlerts() }

    func clearAlerts() {
        guard !alerts.alerts.isEmpty else { return }
        if System.ask("network.traffic.clear-alerts", title: L("Clear all alerts?"), text: L("The alerts list is emptied. This can't be undone."), buttons: [L("Clear"), L("Cancel")]) != 0 { return }
        alerts = AlertsLog(); saveAlerts()
    }

    // MARK: Graph and usage

    func series(now: Date = Date()) -> [TrafficPoint] {
        let all = history.series(range, now: now)
        return zoom > 1 ? TrafficZoom.filter(all, TrafficZoom.window(range, zoom: zoom, position: position, now: now)) : all
    }

    /// The value of one point for the graph: everything, or only the chosen apps.
    func value(_ p: TrafficPoint) -> InOut {
        graphApps.isEmpty ? p.total : p.apps.filter { graphApps.contains($0.key) }.values.reduce(InOut(), +)
    }

    var inspectedPoint: TrafficPoint? {
        guard let t = inspected else { return nil }
        return series().first { abs($0.t.timeIntervalSince(t)) < range.step / 2 }
    }

    func usageRows(now: Date = Date()) -> [(String, InOut)] {
        switch usageView {
        case .apps: return history.usageByApp(period, now: now)
        case .hosts: return history.usageByHost(period, now: now, locality: locality)
        case .kinds: return history.usageByKind(period, now: now)
        }
    }

    func hostTitle(_ h: String) -> String { (names[h] ?? "").isEmpty ? h : "\(names[h]!) (\(h))" }

    func toggleGraphApp(_ a: String) { if graphApps.contains(a) { graphApps.remove(a) } else { graphApps.insert(a) } }

    func forget(_ app: String) {
        if System.ask("network.traffic.forget", title: Lf(L("Forget “%@”?"), app), text: L("Its totals are removed from the usage list. This can't be undone."), buttons: [L("Forget"), L("Cancel")]) != 0 { return }
        history.forget(app); saveHistory()
    }

    func clearHistory() {
        if System.ask("network.traffic.clear", title: L("Clear the traffic history?"), text: L("The graph and every total are emptied. This can't be undone."), buttons: [L("Clear"), L("Cancel")]) != 0 { return }
        history.clear(); saveHistory()
        status = L("Traffic history cleared."); statusIsError = false
    }

    func toggleIncognito(_ app: String) {
        tool.update { s in
            if let i = s.traffic.incognitoApps.firstIndex(of: app) { s.traffic.incognitoApps.remove(at: i) } else { s.traffic.incognitoApps.append(app) }
        }
    }

    /// Removes uninstalled apps (and long-unseen ones when asked) from the list.
    func cleanupApps(now: Date = Date()) {
        let gone = AppCleanup.toRemove(history.apps, now: now, uninstalled: settings.removeUninstalled, inactive: settings.removeInactive) { path in
            System.selfTest ? !path.hasPrefix("/gone") : FileManager.default.fileExists(atPath: path)
        }
        guard !gone.isEmpty else { return }
        for (app, _) in gone { history.forget(app) }
        saveHistory()
    }

    /// Saves the graph as a PNG the user names.
    func saveImage(_ image: NSImage?) {
        guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else {
            status = L("The graph couldn't be drawn."); statusIsError = true; return
        }
        guard let url = System.chooseSaveURL(name: L("Traffic") + ".png", type: .png) else { return }
        do { try System.write(png, to: url); status = Lf(L("Saved %@."), url.lastPathComponent); statusIsError = false } catch {
            status = Lf(L("Couldn't save the image: %@"), error.localizedDescription); statusIsError = true
        }
    }

    /// Saves the usage table as CSV.
    func exportUsage() {
        var csv = usageView.title + ",In,Out,Total\n"
        for (k, v) in usageRows() { csv += "\"\(k.replacingOccurrences(of: "\"", with: "\"\""))\",\(v.i),\(v.o),\(v.total)\n" }
        guard let url = System.chooseSaveURL(name: L("Traffic usage") + ".csv", type: .commaSeparatedText) else { return }
        do { try System.write(Data(csv.utf8), to: url); status = Lf(L("Saved %@."), url.lastPathComponent); statusIsError = false } catch {
            status = Lf(L("Couldn't save: %@"), error.localizedDescription); statusIsError = true
        }
    }

    // MARK: Mini graph

    func toggleMini() { if miniShown { hideMini() } else { showMini() } }

    func showMini() {
        guard let c = tool.controller else { return }
        miniShown = true
        let w = c.windows.show("net-mini", title: L("Traffic"), size: CGSize(width: 260, height: 120), min: CGSize(width: 200, height: 96)) { MiniTrafficView(session: self) }
        w.level = .floating
        w.alphaValue = CGFloat(max(0.3, min(1, settings.miniOpacity)))
        w.collectionBehavior.insert(.canJoinAllSpaces)
        c.windows.shouldClose["net-mini"] = { [weak self] in self?.miniShown = false; self?.syncSampling(); self?.tool.menuChanged(); return true }
        syncSampling()
        tool.menuChanged()
    }

    func hideMini() {
        miniShown = false
        tool.controller?.windows.close("net-mini")
        syncSampling()
        tool.menuChanged()
    }

    func setMiniOpacity(_ v: Double) {
        tool.update { $0.traffic.miniOpacity = v }
        tool.controller?.windows.windows["net-mini"]?.alphaValue = CGFloat(max(0.3, min(1, v)))
    }

    func rateText(_ bytes: Double) -> String { TrafficFormat.rate(bytes, settings.units) }

    // MARK: VirusTotal (off by default; the key saved in System Diagnostics; hashes only)

    func checkVirusTotal(_ apps: [String]) {
        guard settings.virusTotal, let key = System.keychainKey("virustotal"), !key.isEmpty else {
            vtState = L("Turn on VirusTotal in Network Tools settings and save your key in System Diagnostics first."); return
        }
        let todo = apps.compactMap { a -> (String, String)? in
            guard let p = history.apps[a]?.path, !p.isEmpty, vtResults[a] == nil else { return nil }
            return (a, p)
        }
        guard !todo.isEmpty else { vtState = L("Nothing new to check (apps without a known program file are skipped)."); return }
        vtState = Lf(L("Checking %d apps with VirusTotal…"), todo.count)
        Task { @MainActor in
            for (app, path) in todo {
                guard let h = System.fileHashes(System.executable(of: path))["SHA-256"] else { continue }
                switch await System.virusTotal(sha256: h, key: key) {
                case .found(let ratio, let flagged): vtResults[app] = (ratio, flagged)
                case .unknown: vtResults[app] = (L("unknown"), false)
                case .rateLimited: vtState = L("VirusTotal's limit is reached; try the rest later."); return
                case .failed(let why): vtState = Lf(L("VirusTotal failed: %@"), why); return
                }
            }
            let flagged = vtResults.values.filter(\.flagged).count
            vtState = flagged == 0 ? L("VirusTotal checked the apps: none is flagged.") : Lf(L("%d apps are flagged by VirusTotal."), flagged)
        }
    }
}
