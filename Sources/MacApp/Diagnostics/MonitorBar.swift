import AppKit
import SwiftUI
import ToolboxCore

/// The menu bar monitor: one item per module (or one combined item), as text from a template, a small graph, a bar or
/// an icon; clicking opens a popup with a chart, details and the top processes (read only while the popup is open).
final class MonitorBar: NSObject, ObservableObject, NSPopoverDelegate {
    unowned let tool: DiagTool
    private(set) var items: [String: NSStatusItem] = [:]
    private var popover: NSPopover?
    @Published private(set) var popupModule: MonitorSettings.Module?
    @Published private(set) var top: [ProcRow] = []
    private var topTimer: Timer?
    private let topTable = ProcessTable()
    /// What the items show now (also used by the self-test and snapshots).
    private(set) var titles: [String: String] = [:]

    init(tool: DiagTool) { self.tool = tool }
    var settings: MonitorSettings { tool.settings.monitor }

    var fastestInterval: Double { settings.activeModules.map { settings.module($0).interval }.min() ?? 2 }

    /// Items match the settings; readings run only while at least one item shows.
    func sync() {
        let mods = settings.activeModules
        let keys: [String] = mods.isEmpty ? (settings.paused ? ["paused"] : []) : (settings.combined ? ["combined"] : mods.map(\.rawValue))
        for (k, i) in items where !keys.contains(k) { NSStatusBar.system.removeStatusItem(i); items[k] = nil; titles[k] = nil }
        for k in Array(titles.keys) where !keys.contains(k) { titles[k] = nil }
        for k in keys where items[k] == nil {
            if let i = System.makeStatusItem(autosave: "Toolbox.monitor.\(k)") {
                i.button?.target = self
                i.button?.action = #selector(clicked(_:))
                i.button?.identifier = NSUserInterfaceItemIdentifier(k)
                items[k] = i
            }
            titles[k] = ""
        }
        tool.readings.setWanted("monitor", !mods.isEmpty)
        if settings.paused {
            // Paused leaves one icon to resume from.
            titles["paused"] = L("Paused")
            if let i = items["paused"] { i.button?.title = ""; i.button?.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: L("Monitor paused")); i.button?.toolTip = L("Menu bar monitor paused. Click to resume.") }
        }
        refresh()
    }

    func stop() {
        for (_, i) in items { NSStatusBar.system.removeStatusItem(i) }
        items = [:]; titles = [:]
        closePopup()
        tool.readings.setWanted("monitor", false)
        System.setDockGraph(nil)
    }

    /// Token values for the text templates.
    func values() -> [String: String] {
        let r = tool.readings
        let f = tool.settings.fahrenheit
        var v: [String: String] = [
            "$cpu.total": DiagFormat.percent(r.cpu.total, digits: 0), "$cpu.user": DiagFormat.percent(r.cpu.user, digits: 0), "$cpu.system": DiagFormat.percent(r.cpu.system, digits: 0),
            "$load.1": String(format: "%.2f", r.load.first ?? 0),
            "$mem.used": DiagFormat.bytes(r.memory.used), "$mem.total": DiagFormat.bytes(r.memory.total), "$mem.free": DiagFormat.bytes(r.memory.free), "$mem.app": DiagFormat.bytes(r.memory.app),
            "$mem.wired": DiagFormat.bytes(r.memory.wired), "$mem.compressed": DiagFormat.bytes(r.memory.compressed), "$swap.used": DiagFormat.bytes(r.memory.swapUsed),
            "$pressure.value": r.memory.pressureTitle, "$pressure.percentage": DiagFormat.percent(r.memory.pressurePercent, digits: 0),
            "$disk.read": DiagFormat.rate(r.diskRead), "$disk.write": DiagFormat.rate(r.diskWrite), "$disk.free": r.startupDisk.map { DiagFormat.bytes($0.free) } ?? "—",
            "$net.in": DiagFormat.rate(r.netIn), "$net.out": DiagFormat.rate(r.netOut),
            "$battery.level": r.battery.present ? "\(r.battery.level)%" : "—", "$battery.time": r.battery.timeText,
            "$gpu.total": r.gpu.map { DiagFormat.percent($0, digits: 0) } ?? "—",
        ]
        v["$temp.max"] = r.sensors.filter { $0.kind == .temperature }.map(\.value).max().map { DiagFormat.temperature($0, fahrenheit: f) } ?? "—"
        return v
    }

    func fraction(_ m: MonitorSettings.Module) -> Double {
        let r = tool.readings
        switch m {
        case .cpu: return r.cpu.total / 100
        case .memory: return r.memory.pressurePercent / 100
        case .disk: return r.startupDisk.map { $0.total > 0 ? Double($0.total - $0.free) / Double($0.total) : 0 } ?? 0
        case .network: return min(1, (r.netIn + r.netOut) / 10_000_000)
        case .battery: return Double(r.battery.level) / 100
        case .sensors: return min(1, (r.sensors.filter { $0.kind == .temperature }.map(\.value).max() ?? 0) / 100)
        case .gpu: return (r.gpu ?? 0) / 100
        }
    }

    func history(_ m: MonitorSettings.Module) -> History {
        let r = tool.readings
        switch m {
        case .cpu: return r.cpuHistory; case .memory: return r.memoryHistory; case .disk: return r.diskReadHistory; case .network: return r.netInHistory
        case .battery: return r.batteryHistory; case .gpu: return r.gpuHistory
        case .sensors: return r.sensors.filter { $0.kind == .temperature }.max { $0.value < $1.value }.flatMap { r.sensorHistories[$0.id] } ?? History()
        }
    }

    func text(_ m: MonitorSettings.Module) -> String { MenuTemplate.render(settings.module(m).template, values: values()) }

    /// New readings: every item redraws.
    func refresh() {
        let mods = settings.activeModules
        if settings.combined, !mods.isEmpty {
            let t = (flashing && flashOn ? "⚠︎ " : "") + mods.map { text($0) }.joined(separator: "  ")
            titles["combined"] = t
            if let b = items["combined"]?.button { b.title = t; b.image = nil; b.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular) }
        } else {
            for m in mods {
                let ms = settings.module(m)
                let t = text(m)
                titles[m.rawValue] = ms.style == .icon ? "" : t
                guard let b = items[m.rawValue]?.button else { continue }
                b.toolTip = "\(m.title): \(t)"
                b.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
                switch ms.style {
                case .text: b.title = t; b.image = NSImage(systemSymbolName: m.symbol, accessibilityDescription: m.title); b.imagePosition = .imageLeading
                case .icon: b.title = ""; b.image = NSImage(systemSymbolName: m.symbol, accessibilityDescription: m.title)
                case .graph: b.title = ""; b.image = MonitorBar.graphImage(history(m))
                case .bar: b.title = ""; b.image = MonitorBar.barImage(fraction(m))
                case .pie: b.title = ""; b.image = MonitorBar.pieImage(fraction(m))
                case .stack: b.title = ""; b.image = MonitorBar.stackImage(stackParts(m))
                }
                if flashing && flashOn { b.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: L("Alert")); b.title = "" }
            }
        }
        if settings.dockGraph != .off {
            let h: History
            switch settings.dockGraph { case .cpu: h = tool.readings.cpuHistory; case .memory: h = tool.readings.memoryHistory; case .network: h = tool.readings.netInHistory; case .disk: h = tool.readings.diskReadHistory; case .off: h = History() }
            System.setDockGraph(h)
        } else { System.setDockGraph(nil) }
        objectWillChange.send()
    }

    static func graphImage(_ h: History) -> NSImage {
        let img = NSImage(size: NSSize(width: 34, height: 16), flipped: false) { r in
            let top = max(h.peak, 1)
            let p = NSBezierPath()
            for (i, v) in h.values.suffix(34).enumerated() {
                let pt = NSPoint(x: CGFloat(i), y: 1 + CGFloat(v / top) * (r.height - 2))
                if i == 0 { p.move(to: pt) } else { p.line(to: pt) }
            }
            NSColor.black.setStroke(); p.lineWidth = 1.2; p.stroke()
            return true
        }
        img.isTemplate = true
        return img
    }

    static func barImage(_ f: Double) -> NSImage {
        let img = NSImage(size: NSSize(width: 8, height: 16), flipped: false) { r in
            NSColor.black.withAlphaComponent(0.3).setFill(); NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 2, yRadius: 2).fill()
            NSColor.black.setFill(); NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: r.width - 2, height: (r.height - 2) * CGFloat(min(1, max(0, f)))), xRadius: 2, yRadius: 2).fill()
            return true
        }
        img.isTemplate = true
        return img
    }

    static func pieImage(_ f: Double) -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY), rad = r.width / 2 - 1.5
            NSColor.black.withAlphaComponent(0.3).setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)).fill()
            let p = NSBezierPath(); p.move(to: c)
            p.appendArc(withCenter: c, radius: rad, startAngle: 90, endAngle: 90 - 360 * CGFloat(min(1, max(0, f))), clockwise: true)
            p.close(); NSColor.black.setFill(); p.fill()
            return true
        }
        img.isTemplate = true
        return img
    }

    /// Stacked bar: each part a shade, bottom up (CPU user / system; memory app / wired / compressed; others one part).
    static func stackImage(_ parts: [Double]) -> NSImage {
        let img = NSImage(size: NSSize(width: 8, height: 16), flipped: false) { r in
            NSColor.black.withAlphaComponent(0.2).setFill(); NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 2, yRadius: 2).fill()
            var y: CGFloat = 1
            for (i, f) in parts.enumerated() {
                let h = (r.height - 2) * CGFloat(min(1, max(0, f)))
                NSColor.black.withAlphaComponent([1, 0.7, 0.45][i % 3]).setFill()
                NSRect(x: 1, y: y, width: r.width - 2, height: min(h, r.height - 1 - y)).fill()
                y += h
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    func stackParts(_ m: MonitorSettings.Module) -> [Double] {
        let r = tool.readings
        switch m {
        case .cpu: return [r.cpu.user / 100, r.cpu.system / 100]
        case .memory:
            let t = Double(max(1, r.memory.total))
            return [Double(r.memory.app) / t, Double(r.memory.wired) / t, Double(r.memory.compressed) / t]
        case .network:
            let both = max(1, r.netIn + r.netOut)
            let f = fraction(.network)
            return [f * r.netIn / both, f * r.netOut / both]
        default: return [fraction(m)]
        }
    }

    // MARK: Flash (an alert rule can flash the menu bar items)

    private(set) var flashing = false
    private var flashOn = false
    private var flashTimer: Timer?

    /// Blinks every monitor item for a few seconds (the app's icon when no monitor item shows).
    func flash(seconds: Double = 6) {
        if System.selfTest { System.record("flash menu bar"); return }
        flashTimer?.invalidate()
        flashing = true
        var ticks = Int(seconds * 2)
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.flashOn.toggle(); ticks -= 1
            if self.items.isEmpty { self.tool.controller?.statusItem?.button?.alphaValue = self.flashOn ? 0.25 : 1 }
            if ticks <= 0 { timer.invalidate(); self.flashing = false; self.flashOn = false; self.tool.controller?.statusItem?.button?.alphaValue = 1 }
            self.refresh()
        }
        RunLoop.main.add(t, forMode: .common)
        flashTimer = t
    }

    // MARK: Popup

    @objc func clicked(_ sender: NSStatusBarButton) {
        let key = sender.identifier?.rawValue ?? ""
        if key == "paused" { tool.update { $0.monitor.paused = false }; return }
        let m = MonitorSettings.Module(rawValue: key) ?? settings.activeModules.first ?? .cpu
        openPopup(m, from: sender)
    }

    func openPopup(_ m: MonitorSettings.Module, from button: NSStatusBarButton?) {
        closePopup()
        popupModule = m
        startTop()
        guard let button, !System.selfTest else { return }
        let p = NSPopover()
        p.behavior = .transient
        p.delegate = self
        p.contentViewController = NSHostingController(rootView: MonitorPopup(bar: self, readings: tool.readings))
        p.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover = p
    }

    func closePopup() { popover?.close(); popover = nil; popupModule = nil; stopTop() }
    func popoverDidClose(_ notification: Notification) { popover = nil; popupModule = nil; stopTop() }

    /// Top processes: only while the popup is open, at the module's interval.
    private func startTop() {
        guard let m = popupModule, settings.module(m).topCount > 0 else { top = []; return }
        readTop()
        guard !System.selfTest else { return }
        let t = Timer(timeInterval: max(1, settings.module(m).interval), repeats: true) { [weak self] _ in self?.readTop() }
        RunLoop.main.add(t, forMode: .common)
        topTimer = t
    }
    private func stopTop() { topTimer?.invalidate(); topTimer = nil; top = [] }

    func readTop() {
        guard let m = popupModule else { return }
        let n = settings.module(m).topCount
        let sort: ProcColumn = m == .memory ? .memory : m == .disk ? .writeRate : m == .network ? .netInRate : m == .battery ? .power : .cpu
        let apps = System.runningApps()
        let work = { [weak self] in
            guard let self else { return }
            var list = System.processList(apps: apps)
            if m == .network { let net = System.networkPerProcess(); for i in list.indices { if let x = net[list[i].pid] { list[i].netIn = x.bytesIn; list[i].netOut = x.bytesOut } } }
            let done: () -> Void = { self.topTable.update(list, at: Date()); self.top = Array(self.topTable.rows(ProcQuery(sort: sort), myUID: getuid()).prefix(n)) }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    /// Ending a top process asks first (and tries a normal quit before anything else).
    func endTop(_ pid: Int32) {
        tool.processes.table.update(topTable.entries.values.map { $0 }, at: Date())
        tool.processes.end([pid], ask: true)
    }
}

struct MonitorPopup: View {
    @ObservedObject var bar: MonitorBar
    @ObservedObject var readings: Readings

    var body: some View {
        let m = bar.popupModule ?? .cpu
        VStack(alignment: .leading, spacing: 10) {
            HStack { Image(systemName: m.symbol); Text(m.title).font(.headline); Spacer(); Text(bar.text(m)).font(.callout.monospacedDigit()) }
            HistoryGraph(history: bar.history(m), maximum: [.cpu, .memory, .battery, .gpu].contains(m) ? 100 : nil, format: { DiagFormat.plain(($0 * 10).rounded() / 10) }).frame(height: 70)
            InfoRows(rows: details(m))
            if m == .network { Divider(); NetworkMeterSection(extras: bar.tool.extras) }
            if m == .battery { Divider(); BluetoothSection(extras: bar.tool.extras) }
            if !bar.top.isEmpty {
                Divider()
                Text(m == .network ? L("Top apps") : L("Top processes")).font(.subheadline)
                ForEach(bar.top) { r in
                    HStack {
                        Text(r.entry.name).lineLimit(1)
                        Spacer()
                        Text(value(r, m)).font(.caption.monospacedDigit())
                        Button { bar.endTop(r.id) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help(L("Quit process…"))
                    }
                }
            }
            Divider()
            HStack {
                Button(L("Processes")) { bar.tool.openProcesses(); bar.closePopup() }
                Button(L("System Information")) { bar.tool.openInfo(); bar.closePopup() }
                Spacer()
                Menu {
                    ForEach(MonitorBar.panes, id: \.0) { p in Button(p.0) { System.openSettingsPane(p.1) } }
                } label: { Image(systemName: "gearshape") }.menuStyle(.borderlessButton).fixedSize()
                Button { bar.tool.update { $0.monitor.paused = true } } label: { Image(systemName: "pause.circle") }.buttonStyle(.plain).help(L("Pause the monitor"))
            }
        }.padding(14).frame(width: 320)
    }

    func value(_ r: ProcRow, _ m: MonitorSettings.Module) -> String {
        switch m {
        case .memory: return r.entry.footprint.map(DiagFormat.bytes) ?? "—"
        case .disk: return r.rates.writeRate.map(DiagFormat.rate) ?? "—"
        case .network: return r.rates.netInRate.map(DiagFormat.rate) ?? "—"
        case .battery: return r.rates.power.map(DiagFormat.watts) ?? "—"
        default: return r.rates.cpu.map { DiagFormat.percent($0) } ?? "—"
        }
    }

    func details(_ m: MonitorSettings.Module) -> [(String, String)] {
        let r = readings
        switch m {
        case .cpu: return [(L("User"), DiagFormat.percent(r.cpu.user)), (L("System"), DiagFormat.percent(r.cpu.system)), (L("Load average"), r.load.map { String(format: "%.2f", $0) }.joined(separator: " "))]
        case .memory: return [(L("Used"), DiagFormat.bytes(r.memory.used)), (L("App memory"), DiagFormat.bytes(r.memory.app)), (L("Wired"), DiagFormat.bytes(r.memory.wired)), (L("Compressed"), DiagFormat.bytes(r.memory.compressed)), (L("Swap used"), DiagFormat.bytes(r.memory.swapUsed))]
        case .disk: return [(L("Read/s"), DiagFormat.rate(r.diskRead)), (L("Written/s"), DiagFormat.rate(r.diskWrite))] + (r.startupDisk.map { [(L("Free"), DiagFormat.bytes($0.free))] } ?? [])
        case .network: return [(L("Interface"), r.interface), (L("Received/s"), DiagFormat.rate(r.netIn)), (L("Sent/s"), DiagFormat.rate(r.netOut))]
        case .battery: return [(L("Level"), "\(r.battery.level)%"), (L("State"), r.battery.state.title), (L("Time"), r.battery.timeText), (L("Condition"), r.battery.condition)]
        case .sensors: return r.sensors.prefix(8).map { ($0.name, $0.text(fahrenheit: bar.tool.settings.fahrenheit)) }
        case .gpu: return [(L("Model"), r.gpuModel), (L("Use"), r.gpu.map { DiagFormat.percent($0) } ?? "—")]
        }
    }
}

extension MonitorBar {
    /// System Settings panes reachable from the popup.
    static let panes: [(String, String)] = [
        (L("Battery"), "com.apple.Battery-Settings.extension"), (L("Bluetooth"), "com.apple.BluetoothSettings"), (L("Displays"), "com.apple.Displays-Settings.extension"),
        (L("Network"), "com.apple.Network-Settings.extension"), (L("Sound"), "com.apple.Sound-Settings.extension"), (L("Storage"), "com.apple.settings.Storage"),
        (L("Wi-Fi"), "com.apple.wifi-settings-extension"),
    ]
}

extension System {
    /// A live graph in the Dock icon instead of the app icon (nil puts the icon back). Recorded only in tests.
    static func setDockGraph(_ h: History?) {
        if selfTest { if h != nil { record("dock graph") }; return }
        let tile = NSApp.dockTile
        guard let h else { if tile.contentView != nil { tile.contentView = nil; tile.display() }; return }
        let v = (tile.contentView as? NSImageView) ?? NSImageView()
        v.image = NSImage(size: NSSize(width: 128, height: 128), flipped: false) { r in
            NSColor.black.withAlphaComponent(0.75).setFill(); NSBezierPath(roundedRect: r.insetBy(dx: 8, dy: 8), xRadius: 22, yRadius: 22).fill()
            let top = max(h.peak, 1)
            let p = NSBezierPath()
            let vals = h.values.suffix(60)
            for (i, x) in vals.enumerated() {
                let pt = NSPoint(x: 16 + CGFloat(i) * (r.width - 32) / CGFloat(max(1, vals.count - 1)), y: 20 + CGFloat(x / top) * (r.height - 40))
                if i == 0 { p.move(to: pt) } else { p.line(to: pt) }
            }
            NSColor.systemGreen.setStroke(); p.lineWidth = 4; p.stroke()
            return true
        }
        tile.contentView = v
        tile.display()
    }
}
