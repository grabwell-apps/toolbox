import AppKit
import CoreWLAN
import SwiftUI
import ToolboxCore

/// The fix-up extras of System Diagnostics: floating CPU and GPU windows, a click-through overlay, a readings file
/// for other tools, Bluetooth batteries, the network meter in the monitor's popup, the power schedule, desktop
/// shortcuts that eject a volume.
final class DiagExtras: ObservableObject {
    unowned let tool: DiagTool
    @Published var showPowerSchedule = false
    @Published private(set) var floating: Set<FloatingMonitor> = []
    @Published private(set) var bluetooth: [BluetoothBattery] = []
    @Published private(set) var totals = MeterTotals(since: Date())
    @Published private(set) var connectivity: Connectivity.Result?
    @Published private(set) var checking = false
    @Published private(set) var publicAddress: (address: String, country: String)?
    @Published private(set) var wifi: WiFiDetails?
    @Published private(set) var meterRows: [(String, String)] = []
    @Published var meterMessage = ""
    @Published var schedule = PowerSchedule()
    @Published var scheduleMessage = ""
    private var btReadAt: Date?
    private var warned: Set<String> = []
    private var lastStore: Date?
    private var publicAt: Date?
    private var lastState: MeterState?
    private var stateAt: Date?
    private(set) var overlayPanel: NSPanel?

    init(tool: DiagTool) { self.tool = tool }
    var settings: DiagExtraSettings { tool.settings.extras }
    var shareURL: URL { tool.folder.appendingPathComponent("readings.json") }

    // MARK: Starting and stopping

    /// Readings run for the overlay, the readings file and floating windows only while they're on.
    func sync() {
        let r = tool.readings
        r.setWanted("overlay", settings.overlayOn)
        r.setWanted("share", settings.shareFile)
        r.setWanted("floating", !floating.isEmpty)
        if settings.overlayOn { showOverlay() } else { hideOverlay() }
    }

    func stop() {
        hideOverlay()
        for f in floating { tool.controller?.windows.close(f.windowName) }
        floating = []
        for k in ["overlay", "share", "floating"] { tool.readings.setWanted(k, false) }
    }

    /// Each new reading: totals for the meter, the readings file, Bluetooth levels now and then, change notices.
    func readingsChanged(_ r: Readings) {
        let now = Date()
        if let l = lastStore { totals.add(inRate: r.netIn, outRate: r.netOut, seconds: now.timeIntervalSince(l)) }
        lastStore = now
        if settings.shareFile { System.writeOwn(snapshot(r, at: now).encoded(), to: shareURL) }
        let wantsBT = tool.settings.monitor.activeModules.contains(.battery) || settings.shareFile || settings.overlayItems.contains("bluetooth")
        if wantsBT, btReadAt.map({ now.timeIntervalSince($0) > 120 }) ?? true { refreshBluetooth() }
        if settings.meterNotices, tool.settings.monitor.activeModules.contains(.network), stateAt.map({ now.timeIntervalSince($0) >= 10 }) ?? true { checkChanges() }
        overlayPanel?.contentView?.needsDisplay = true
    }

    func snapshot(_ r: Readings, at date: Date) -> ReadingsSnapshot {
        let f = tool.settings.fahrenheit
        return ReadingsSnapshot(date: date, cpuPercent: r.cpu.total, corePercents: r.cores.map(\.total), memoryUsedBytes: r.memory.used, memoryTotalBytes: r.memory.total,
                                memoryPressurePercent: r.memory.pressurePercent, gpuPercent: r.gpu, networkInBytesPerSecond: r.netIn, networkOutBytesPerSecond: r.netOut,
                                diskReadBytesPerSecond: r.diskRead, diskWriteBytesPerSecond: r.diskWrite, batteryPercent: r.battery.present ? r.battery.level : nil,
                                sensors: r.sensors.map { .init(id: $0.id, name: $0.name, kind: "\($0.kind)", value: $0.value, text: $0.text(fahrenheit: f)) },
                                bluetooth: bluetooth)
    }

    // MARK: Floating windows

    func toggleFloating(_ f: FloatingMonitor) {
        guard let c = tool.controller else { return }
        if floating.contains(f) { c.windows.close(f.windowName); floating.remove(f); sync(); return }
        let size: CGSize = f == .cpuHistory ? CGSize(width: 320, height: 220) : CGSize(width: 240, height: 130)
        let w = c.windows.show(f.windowName, title: f.title, size: size, min: CGSize(width: 180, height: 100)) { [unowned self] in FloatingMonitorView(kind: f, readings: self.tool.readings) }
        w.level = .floating
        w.collectionBehavior.insert(.canJoinAllSpaces)
        c.windows.shouldClose[f.windowName] = { [weak self] in self?.floating.remove(f); self?.sync(); return true }
        floating.insert(f)
        sync()
    }

    // MARK: Overlay

    func showOverlay() {
        let size = CGSize(width: 190 * CGFloat(settings.overlaySize) / 13, height: CGFloat(max(1, settings.overlayItems.count)) * (settings.overlaySize + 8) + 16)
        let panel = overlayPanel ?? {
            let p = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isFloatingPanel = true
            p.level = .statusBar
            p.ignoresMouseEvents = true
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: OverlayView(extras: self, readings: tool.readings))
            return p
        }()
        overlayPanel = panel
        panel.alphaValue = CGFloat(max(0.2, min(1, settings.overlayOpacity)))
        panel.setContentSize(size)
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let m: CGFloat = 12
        let x = [.topLeft, .bottomLeft].contains(settings.overlayCorner) ? screen.minX + m : screen.maxX - size.width - m
        let y = [.topLeft, .topRight].contains(settings.overlayCorner) ? screen.maxY - size.height - m : screen.minY + m
        panel.setFrameOrigin(CGPoint(x: x, y: y))
        System.showPanel(panel, name: "diag-overlay")
    }

    func hideOverlay() {
        guard let p = overlayPanel else { return }
        System.hidePanel(p, name: "diag-overlay")
        overlayPanel = nil
    }

    /// The overlay's lines: title and value for each chosen item.
    func overlayLines(_ r: Readings) -> [(String, String)] {
        let f = tool.settings.fahrenheit
        return settings.overlayItems.compactMap { id in
            let title = OverlayItem.title(id) { sid in r.sensors.first { $0.id == sid }?.name }
            switch id {
            case "cpu": return (title, DiagFormat.percent(r.cpu.total, digits: 0))
            case "memory": return (title, DiagFormat.percent(r.memory.pressurePercent, digits: 0))
            case "gpu": return (title, r.gpu.map { DiagFormat.percent($0, digits: 0) } ?? "—")
            case "temp": return (title, r.sensors.filter { $0.kind == .temperature }.max { $0.value < $1.value }.map { $0.text(fahrenheit: f) } ?? "—")
            case "netin": return (title, DiagFormat.rate(r.netIn))
            case "netout": return (title, DiagFormat.rate(r.netOut))
            case "diskread": return (title, DiagFormat.rate(r.diskRead))
            case "diskwrite": return (title, DiagFormat.rate(r.diskWrite))
            case "battery": return (title, r.battery.present ? "\(r.battery.level)%" : "—")
            default:
                guard let s = r.sensors.first(where: { $0.id == id }) else { return nil }
                return (s.name, s.text(fahrenheit: f))
            }
        }
    }

    // MARK: Bluetooth batteries

    func refreshBluetooth() {
        btReadAt = Date()
        let work = { [weak self] in
            let list = System.bluetoothBatteries()
            let done: () -> Void = { self?.storeBluetooth(list) }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    private func storeBluetooth(_ list: [BluetoothBattery]) {
        bluetooth = list
        for d in BluetoothBatteries.lowOnes(list, threshold: settings.bluetoothLow, warned: &warned) {
            System.notify(Lf(L("%@ battery is low"), d.name), body: d.text, id: "bt-low-" + d.id)
        }
    }

    // MARK: Network meter

    /// Interfaces, router, DNS servers and VPN, read when the popup opens (and on Refresh).
    func loadMeter() {
        let ifs = System.interfaces().filter { $0.isUp && !$0.name.hasPrefix("lo") }
        var rows: [(String, String)] = ifs.map { ($0.kind.isEmpty ? $0.name : "\($0.kind) (\($0.name))", "\($0.address)/\($0.prefix)") }
        if ifs.isEmpty { rows.append((L("Connection"), L("Not connected"))) }
        rows.append((L("Router"), System.router() ?? "—"))
        let dns = System.currentDNSServers()
        rows.append((L("DNS servers"), dns.isEmpty ? "—" : dns.joined(separator: ", ")))
        rows.append((L("VPN"), Self.vpnOn(ifs) ? L("Connected") : L("Off")))
        meterRows = rows
        wifi = System.wifiDetails()
        if let refresh = settings.publicAddress.seconds, publicAt.map({ Date().timeIntervalSince($0) > refresh }) ?? true { lookUpPublicAddress() }
    }

    static func vpnOn(_ ifs: [NetInterface]) -> Bool { ifs.contains { i in ["utun", "ipsec", "ppp"].contains { i.name.hasPrefix($0) } && !i.address.isEmpty } }

    func resetTotals() { totals = MeterTotals(since: Date()) }

    /// Asks an outside service for this Mac's public address (only when the setting is on).
    func lookUpPublicAddress() {
        guard settings.publicAddress != .off, let url = URL(string: "https://ipinfo.io/json") else { return }
        publicAt = Date()
        Task { @MainActor in
            if let d = try? await System.fetch(url, timeout: 10), let p = PublicAddress.parse(d) { self.publicAddress = p }
            else { self.meterMessage = L("The public address couldn't be looked up.") }
        }
    }

    /// Five connection attempts to the check host: average time, jitter and losses.
    func checkConnectivity() {
        checking = true
        let host = settings.connectivityHost
        let work = { [weak self] in
            let samples = (0..<5).map { _ in System.connectTime(host: host, port: 443) }
            let done: () -> Void = { self?.connectivity = Connectivity.summary(samples); self?.checking = false }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    func renewLease() {
        guard let i = System.interfaces().first(where: { $0.isUp && ($0.name.hasPrefix("en")) }) else { meterMessage = L("No Ethernet or Wi-Fi connection to renew."); return }
        switch System.runAsAdmin("/usr/sbin/ipconfig set \(i.name) DHCP", reason: L("Grabwell Toolbox wants to renew this Mac's network address.")) {
        case .success: meterMessage = Lf(L("Asked %@ for a new address."), i.name); loadMeter()
        case .failure(let e): if !e.cancelled { meterMessage = e.message }
        }
    }

    func turnWiFiOff() {
        guard let w = wifi ?? System.wifiDetails() else { meterMessage = L("There is no Wi-Fi to turn off."); return }
        guard System.ask("diag.wifi-off", title: L("Turn Wi-Fi off?"), text: L("The Mac disconnects from the Wi-Fi network. Turn it on again from the menu bar or System Settings."),
                         buttons: [L("Turn Off"), L("Cancel")]) == 0 else { return }
        System.setWiFiPower(w.interface, on: false)
        meterMessage = L("Wi-Fi is off.")
    }

    func checkChanges() {
        stateAt = Date()
        let ifs = System.interfaces().filter { $0.isUp && !$0.name.hasPrefix("lo") }
        let st = MeterState(addresses: ifs.map(\.address).sorted(), connected: !ifs.isEmpty, wifi: System.wifiDetails()?.network, vpn: Self.vpnOn(ifs))
        if let old = lastState { for n in MeterState.notices(old, st) { System.notify(L("Network"), body: n) } }
        lastState = st
    }

    // MARK: Power schedule

    func loadSchedule() { schedule = PowerSchedule.parse(System.pmsetSchedule()); scheduleMessage = "" }

    func applySchedule(_ s: PowerSchedule) {
        let cmd = "/usr/bin/pmset " + s.arguments.joined(separator: " ")
        switch System.runAsAdmin(cmd, reason: L("Grabwell Toolbox wants to change when this Mac starts up or sleeps.")) {
        case .success: schedule = s; scheduleMessage = s.start == nil && s.stop == nil ? L("The schedule is cleared.") : L("The schedule is saved.")
        case .failure(let e): if !e.cancelled { scheduleMessage = e.message }
        }
    }

    // MARK: Desktop shortcut

    /// A file on the desktop whose link asks the app to eject the volume (links from other apps must be allowed).
    func makeEjectShortcut(_ volume: String) {
        guard let url = DeviceShortcut.ejectURL(scheme: AppInfo.scheme, volume: volume) else { return }
        let file = System.desktopFolder.appendingPathComponent(DeviceShortcut.fileName(volume: volume))
        do {
            try System.write(DeviceShortcut.webloc(url: url), to: file)
            var text = Lf(L("“%@” is on your desktop. Double-click it to eject the volume."), file.lastPathComponent)
            if !tool.model.settings.allowURLActions { text += " " + L("It works once links from other apps may run actions (General › Command line and links).") }
            tool.controller?.tell(text)
        } catch { tool.controller?.tell(error.localizedDescription) }
    }
}

// MARK: - Views

struct FloatingMonitorView: View {
    let kind: FloatingMonitor
    @ObservedObject var readings: Readings

    var body: some View {
        Group {
            switch kind {
            case .cpuUsage:
                VStack(alignment: .leading, spacing: 6) {
                    HStack { Text(L("CPU")).font(.caption.bold()); Spacer(); Text(DiagFormat.percent(readings.cpu.total, digits: 0)).font(.caption.monospacedDigit()) }
                    GeometryReader { g in
                        let cores = readings.cores.isEmpty ? [readings.cpu] : readings.cores
                        HStack(alignment: .bottom, spacing: 2) {
                            ForEach(Array(cores.enumerated()), id: \.offset) { _, c in
                                VStack(spacing: 0) {
                                    Spacer(minLength: 0)
                                    Rectangle().fill(Color.red.opacity(0.8)).frame(height: max(1, g.size.height * c.system / 100))
                                    Rectangle().fill(Color.green.opacity(0.8)).frame(height: max(0, g.size.height * c.user / 100))
                                }
                            }
                        }
                    }
                    .accessibilityLabel(L("Load of each core"))
                }
            case .cpuHistory:
                let hs = readings.coreHistories.isEmpty ? [readings.cpuHistory] : readings.coreHistories
                let cols = max(1, Int(Double(hs.count).squareRoot().rounded(.up)))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: cols), spacing: 4) {
                    ForEach(Array(hs.enumerated()), id: \.offset) { i, h in
                        HistoryGraph(history: h, maximum: 100, format: { DiagFormat.plain(($0 * 10).rounded() / 10) }).frame(minHeight: 30)
                            .overlay(alignment: .topLeading) { Text("\(i + 1)").font(.system(size: 9)).foregroundStyle(.secondary).padding(2) }
                    }
                }
            case .gpuHistory:
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(readings.gpuModel.isEmpty ? L("GPU") : readings.gpuModel).font(.caption.bold()).lineLimit(1); Spacer(); Text(readings.gpu.map { DiagFormat.percent($0, digits: 0) } ?? "—").font(.caption.monospacedDigit()) }
                    HistoryGraph(history: readings.gpuHistory, maximum: 100, format: { DiagFormat.plain(($0 * 10).rounded() / 10) })
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct OverlayView: View {
    @ObservedObject var extras: DiagExtras
    @ObservedObject var readings: Readings
    var body: some View {
        let size = extras.settings.overlaySize
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(extras.overlayLines(readings).enumerated()), id: \.offset) { _, l in
                HStack {
                    Text(l.0).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(l.1).monospacedDigit().bold()
                }
            }
        }
        .font(.system(size: size))
        .foregroundStyle(.white)
        .shadow(color: .black, radius: 1)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.55)))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The network meter part of the monitor's Network popup.
struct NetworkMeterSection: View {
    @ObservedObject var extras: DiagExtras

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Lf(L("Since %@: ↓ %@ ↑ %@"), extras.totals.since.formatted(date: .omitted, time: .shortened),
                            DiagFormat.bytes(Int64(extras.totals.bytesIn)), DiagFormat.bytes(Int64(extras.totals.bytesOut)))).font(.caption.monospacedDigit())
                Spacer()
                Button(L("Reset")) { extras.resetTotals() }.controlSize(.small)
            }
            InfoRows(rows: extras.meterRows)
            if let p = extras.publicAddress {
                InfoRows(rows: [(L("Public address"), p.country.isEmpty ? p.address : "\(p.address) (\(PublicAddress.countryName(p.country)))")])
            } else if extras.settings.publicAddress == .off {
                Text(L("Public address: off (Settings › System Diagnostics)")).font(.caption).foregroundStyle(.secondary)
            }
            if let w = extras.wifi {
                // Collapsed by default so the popup stays short on laptop screens.
                DisclosureGroup {
                    InfoRows(rows: w.rows)
                } label: {
                    Text(Lf(L("Wi-Fi: %@, %d dBm"), w.network ?? L("hidden name"), w.signal)).font(.caption)
                }
            }
            if let c = extras.connectivity {
                Text(Lf(L("Connection check: %.0f ms, jitter %.0f ms, %d of %d lost"), c.average, c.jitter, c.lost, c.tries)).font(.caption.monospacedDigit())
            }
            HStack {
                Button(extras.checking ? L("Checking…") : L("Check Connection")) { extras.checkConnectivity() }.disabled(extras.checking)
                Menu {
                    Button(L("Refresh")) { extras.loadMeter() }
                    if extras.settings.publicAddress != .off { Button(L("Look Up Public Address")) { extras.lookUpPublicAddress() } }
                    Button(L("Renew Address (DHCP)…")) { extras.renewLease() }
                    Button(L("Turn Wi-Fi Off…")) { extras.turnWiFiOff() }.disabled(extras.wifi == nil)
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }.controlSize(.small)
            if !extras.meterMessage.isEmpty { Text(extras.meterMessage).font(.caption).foregroundStyle(.secondary) }
        }
        .onAppear { extras.loadMeter() }
    }
}

/// Bluetooth devices with their battery levels (Battery popup).
struct BluetoothSection: View {
    @ObservedObject var extras: DiagExtras
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Bluetooth devices")).font(.subheadline)
            if extras.bluetooth.isEmpty { Text(L("No Bluetooth device reports a battery level.")).font(.caption).foregroundStyle(.secondary) }
            ForEach(extras.bluetooth) { d in
                HStack {
                    Image(systemName: d.symbol).frame(width: 18)
                    Text(d.name).lineLimit(1)
                    Spacer()
                    Text(d.text).font(.caption.monospacedDigit()).foregroundStyle((d.lowest ?? 100) <= extras.settings.bluetoothLow ? .red : .secondary)
                }.opacity(d.connected ? 1 : 0.5)
            }
        }
        .onAppear { extras.refreshBluetooth() }
    }
}

struct PowerScheduleView: View {
    @ObservedObject var extras: DiagExtras
    @Environment(\.dismiss) private var dismiss
    @State private var startOn = false
    @State private var stopOn = false
    @State private var startKind = PowerSchedule.StartKind.wakeorpoweron
    @State private var stopKind = PowerSchedule.StopKind.sleep
    @State private var startTime = Calendar.current.date(from: DateComponents(hour: 8)) ?? Date()
    @State private var stopTime = Calendar.current.date(from: DateComponents(hour: 23)) ?? Date()
    @State private var startDays = PowerSchedule.everyDay
    @State private var stopDays = PowerSchedule.everyDay

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Power Schedule")).font(.title3.bold())
            Text(L("Start up or wake, and sleep, restart or shut down, at set times. One of each at a time; scheduled start-ups happen only while the Mac is connected to power. Changing it asks for an administrator password."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            row(on: $startOn, picker: Picker("", selection: $startKind) { ForEach(PowerSchedule.StartKind.allCases, id: \.self) { Text($0.title).tag($0) } }, time: $startTime, days: $startDays)
            row(on: $stopOn, picker: Picker("", selection: $stopKind) { ForEach(PowerSchedule.StopKind.allCases, id: \.self) { Text($0.title).tag($0) } }, time: $stopTime, days: $stopDays)
            if !extras.scheduleMessage.isEmpty { Text(extras.scheduleMessage).font(.callout) }
            HStack {
                Button(L("Clear Schedule")) { extras.applySchedule(PowerSchedule()); load() }
                Spacer()
                Button(L("Close")) { dismiss() }
                Button(L("Save")) { extras.applySchedule(current) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18).frame(minWidth: 440)
        .onAppear { extras.loadSchedule(); load() }
    }

    func row<P: View>(on: Binding<Bool>, picker: P, time: Binding<Date>, days: Binding<String>) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { Toggle("", isOn: on).labelsHidden(); picker.labelsHidden().frame(width: 150); DatePicker("", selection: time, displayedComponents: .hourAndMinute).labelsHidden(); daysPicker(days) }
            VStack(alignment: .leading) { HStack { Toggle("", isOn: on).labelsHidden(); picker.labelsHidden() }; HStack { DatePicker("", selection: time, displayedComponents: .hourAndMinute).labelsHidden(); daysPicker(days) } }
        }.disabled(false)
    }

    func daysPicker(_ d: Binding<String>) -> some View {
        Picker("", selection: d) {
            Text(L("Every day")).tag(PowerSchedule.everyDay); Text(L("Weekdays")).tag(PowerSchedule.weekdays); Text(L("Weekends")).tag(PowerSchedule.weekends)
            if ![PowerSchedule.everyDay, PowerSchedule.weekdays, PowerSchedule.weekends].contains(d.wrappedValue) { Text(PowerSchedule.daysTitle(d.wrappedValue)).tag(d.wrappedValue) }
        }.labelsHidden().fixedSize()
    }

    func minutes(_ d: Date) -> Int { let c = Calendar.current.dateComponents([.hour, .minute], from: d); return (c.hour ?? 0) * 60 + (c.minute ?? 0) }
    func date(_ m: Int) -> Date { Calendar.current.date(from: DateComponents(hour: m / 60, minute: m % 60)) ?? Date() }

    var current: PowerSchedule {
        PowerSchedule(start: startOn ? .init(kind: startKind.rawValue, minutes: minutes(startTime), days: startDays) : nil,
                      stop: stopOn ? .init(kind: stopKind.rawValue, minutes: minutes(stopTime), days: stopDays) : nil)
    }

    func load() {
        let s = extras.schedule
        startOn = s.start != nil; stopOn = s.stop != nil
        if let e = s.start { startKind = PowerSchedule.StartKind(rawValue: e.kind) ?? .wakeorpoweron; startTime = date(e.minutes); startDays = e.days }
        if let e = s.stop { stopKind = PowerSchedule.StopKind(rawValue: e.kind) ?? .sleep; stopTime = date(e.minutes); stopDays = e.days }
    }
}

// MARK: - Gateway calls

extension System {
    static var stubBluetoothJSON = Data()
    static var stubBluetoothRegistry: [[String: Any]] = []
    static var stubWiFi: WiFiDetails?
    static var stubConnectTimes: [Double?] = [12, 15, 11, 30, nil]
    private static var stubConnectIndex = 0
    static var stubPMSched = ""
    static var stubResolvers: [String] = []

    /// Bluetooth devices with battery levels: the system profiler's report plus Apple input devices in the registry.
    static func bluetoothBatteries() -> [BluetoothBattery] {
        if selfTest { return BluetoothBatteries.merge(BluetoothBatteries.parse(profiler: stubBluetoothJSON), BluetoothBatteries.fromRegistry(stubBluetoothRegistry)) }
        noteRealDiagRead()
        let json = Data(diagOutput("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"]).utf8)
        return BluetoothBatteries.merge(BluetoothBatteries.parse(profiler: json), BluetoothBatteries.fromRegistry(registryValues("AppleDeviceManagementHIDEventService")))
    }

    /// Wi-Fi details (the network name needs Location permission; nil without Wi-Fi).
    static func wifiDetails() -> WiFiDetails? {
        if selfTest { return stubWiFi }
        noteRealNetRead()
        guard let i = CWWiFiClient.shared().interface(), i.powerOn() else { return nil }
        let ch = i.wlanChannel()
        let band: String
        switch ch?.channelBand { case .band2GHz: band = "2.4 GHz"; case .band5GHz: band = "5 GHz"; case .band6GHz: band = "6 GHz"; default: band = "" }
        return WiFiDetails(network: i.ssid(), channel: ch?.channelNumber, band: band, signal: i.rssiValue(), noise: i.noiseMeasurement(), rate: i.transmitRate(), interface: i.interfaceName ?? "en0")
    }

    static func setWiFiPower(_ interface: String, on: Bool) {
        if selfTest { return record("wifi \(on ? "on" : "off") \(interface)") }
        try? CWWiFiClient.shared().interface(withName: interface)?.setPower(on)
    }

    /// DNS servers in use now (the system's resolver file).
    static func currentDNSServers() -> [String] {
        if selfTest { return stubResolvers }
        noteRealNetRead()
        let text = (try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { l in
            let p = l.split(separator: " ")
            return p.count >= 2 && p[0] == "nameserver" ? String(p[1]) : nil
        }
    }

    /// Milliseconds to open a TCP connection (nil = no answer within 2 s).
    static func connectTime(host: String, port: UInt16) -> Double? {
        if selfTest {
            record("connect \(host)")
            defer { stubConnectIndex += 1 }
            return stubConnectTimes.isEmpty ? nil : stubConnectTimes[stubConnectIndex % stubConnectTimes.count]
        }
        noteRealNetRead()
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET); addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { return nil }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let start = Date()
        let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r != 0 && errno != EINPROGRESS { return nil }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pfd, 1, 2000) == 1 else { return nil }
        var err: Int32 = 0; var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        return err == 0 ? Date().timeIntervalSince(start) * 1000 : nil
    }

    static func pmsetSchedule() -> String {
        if selfTest { return stubPMSched }
        noteRealDiagRead()
        return diagOutput("/usr/bin/pmset", ["-g", "sched"])
    }

    /// A new Mail message (nothing is sent without the user). Recorded only in tests.
    static func composeEmail(subject: String, body: String) {
        if selfTest { return record("email \(subject)") }
        guard let s = NSSharingService(named: .composeEmail) else { return }
        s.subject = subject
        s.perform(withItems: [body])
    }

    /// The desktop (a scratch folder in the self-test).
    static var desktopFolder: URL {
        if selfTest, let r = scratchRoot {
            let d = r.appendingPathComponent("Desktop")
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            return d
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    }

    static func showPanel(_ p: NSPanel, name: String) {
        if selfTest { return record("panel \(name)") }
        p.orderFrontRegardless()
    }

    static func hidePanel(_ p: NSPanel, name: String) {
        if selfTest { return record("panel closed \(name)") }
        p.orderOut(nil)
    }
}
