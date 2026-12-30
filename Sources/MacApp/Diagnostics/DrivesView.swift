import AppKit
import SwiftUI
import ToolboxCore

/// Drive health: each drive's verdict, temperature and details; alarms on change; history written only on change.
final class DriveSession: ObservableObject {
    unowned let tool: DiagTool
    @Published private(set) var drives: [DriveInfo] = []
    @Published var selected: String?
    @Published private(set) var status = ""
    @Published private(set) var loading = false
    @Published var showAlarms = false
    private var refreshTimer: Repeater?
    private var detectWork: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    private(set) var menuItems: [String: NSStatusItem] = [:]

    init(tool: DiagTool) { self.tool = tool }
    var settings: DriveSettings { tool.settings.drives }
    func update(_ f: (inout DriveSettings) -> Void) { tool.update { f(&$0.drives) } }

    var shown: [DriveInfo] {
        settings.sort.sorted(drives.filter { !settings.hideNoSMART || $0.hasSMART })
    }
    var current: DriveInfo? { shown.first { $0.id == selected } ?? shown.first }

    /// The drive buttons on screen: at most `shownCount`, the page that holds the selected drive.
    var buttons: [DriveInfo] {
        let all = shown, n = max(1, settings.shownCount)
        guard all.count > n else { return all }
        let i = all.firstIndex { $0.id == current?.id } ?? 0
        let start = (i / n) * n
        return Array(all[start..<min(all.count, start + n)])
    }
    var canStep: (back: Bool, forward: Bool) {
        let all = shown
        guard let i = all.firstIndex(where: { $0.id == current?.id }) else { return (false, false) }
        return (i > 0, i < all.count - 1)
    }
    /// Previous or next drive (the arrows and ⌘[ / ⌘]).
    func step(_ by: Int) {
        let all = shown
        guard let i = all.firstIndex(where: { $0.id == current?.id }), all.indices.contains(i + by) else { return }
        selected = all[i + by].id
    }

    func health(_ d: DriveInfo) -> DriveHealth { DriveRules.health(d, thresholds: settings.thresholds(for: d)) }

    func opened() { if drives.isEmpty { refresh() } }

    /// Reads every drive (off the main thread), then checks alarms and writes history.
    func refresh() {
        guard !loading else { return }
        loading = true
        status = L("Detecting disks…")
        let work = { [weak self] in
            var list = System.drives()
            let sensors = System.sensors()
            for i in list.indices where list[i].temperature == nil { list[i].temperature = DriveParse.temperature(for: list[i], sensors: sensors) }
            let done: () -> Void = { self?.store(list) }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    private func store(_ list: [DriveInfo]) {
        loading = false
        drives = list
        status = list.isEmpty ? L("Disk not found") : (list.count == 1 ? L("1 drive") : Lf(L("%d drives"), list.count))
        if selected == nil || !list.contains(where: { $0.id == selected }) { selected = shown.first?.id }
        checkAlarms()
        syncMenuIcons()
    }

    /// Change alarms (worse, recovered, life), temperature at most hourly per drive; one notification per check.
    func checkAlarms() {
        let now = Date()
        var lines: [String] = []
        var warn = false
        for d in drives {
            let t = settings.thresholds(for: d)
            let r = DriveReading(date: now, health: health(d), temperature: d.temperature, lifeLeft: d.lifeLeft, attributes: d.healthLog == nil ? nil : DriveAttributes.values(d))
            let alarms = DriveAlarms.check(d, now: r, last: tool.state.driveReadings[d.id], thresholds: t, lastTemperatureAlarm: tool.state.temperatureAlarms[d.id], fahrenheit: tool.settings.fahrenheit)
            for a in alarms {
                lines.append(a.text)
                if a.isWarning { warn = true }
                if a.kind == .temperature { tool.state.temperatureAlarms[d.id] = now }
                tool.state.logAlarm(a.text, at: now)
            }
            tool.state.driveReadings[d.id] = r
            tool.state.driveHistory[d.id, default: DriveHistory()].add(r)
        }
        tool.saveState()
        guard !lines.isEmpty else { return }
        if settings.notify { System.notify(L("Drive health"), body: lines.joined(separator: "\n"), id: "diag.drives") }
        if settings.alarmSound && warn { System.playAlarmSound(file: settings.alarmSoundFile, volume: settings.alarmVolume) }
        if settings.mailOnAlarm {
            System.composeEmail(to: settings.mailTo, subject: Lf(L("Drive alarm on %@"), Host.current().localizedName ?? L("this Mac")), body: lines.joined(separator: "\n"))
        }
    }

    // MARK: Background: auto refresh, drive detection (on attach/remove, then a delay), menu bar icons

    func syncBackground() {
        refreshTimer?.invalidate(); refreshTimer = nil
        if settings.autoRefresh > 0 && !System.selfTest {
            refreshTimer = Repeater("diagnostics.drives", every: Double(settings.autoRefresh) * 60, tolerance: 0.1) { [weak self] in self?.refresh() }
        }
        if observers.isEmpty && !System.selfTest {
            let nc = NSWorkspace.shared.notificationCenter
            for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
                observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.deviceChanged() })
            }
        }
        if settings.autoRefresh > 0 || settings.menuIcons != .none, drives.isEmpty { refresh() }
        syncMenuIcons()
    }

    func stopBackground() {
        refreshTimer?.invalidate(); refreshTimer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        detectWork?.cancel()
        for (_, i) in menuItems { NSStatusBar.system.removeStatusItem(i) }
        menuItems = [:]
    }

    /// A disk came or went: rescan after the chosen delay (no polling).
    func deviceChanged() {
        detectWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.refresh() }
        detectWork = w
        if System.selfTest { System.record("drive rescan scheduled"); w.perform(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(settings.detectDelay), execute: w)
    }

    func syncMenuIcons() {
        let want: [DriveInfo]
        switch settings.menuIcons { case .none: want = []; case .first: want = Array(shown.prefix(1)); case .all: want = shown }
        for (id, item) in menuItems where !want.contains(where: { $0.id == id }) { NSStatusBar.system.removeStatusItem(item); menuItems[id] = nil }
        for d in want {
            if menuItems[d.id] == nil { guard let i = System.makeStatusItem(autosave: "Toolbox.drive.\(d.id)") else { continue }; menuItems[d.id] = i }
            guard let item = menuItems[d.id] else { continue }
            let h = health(d)
            item.button?.title = d.temperature.map { DiagFormat.temperature($0, fahrenheit: tool.settings.fahrenheit) } ?? h.title
            item.button?.image = NSImage(systemSymbolName: h == .good ? "internaldrive" : "exclamationmark.triangle", accessibilityDescription: h.title)
            item.button?.imagePosition = .imageLeading
            item.button?.toolTip = "\(d.model): \(h.title)"
            item.menu = menuOf([(L("Drive Health…"), { [weak self] in self?.tool.openDrives() }), (L("Refresh"), { [weak self] in self?.refresh() }), nil,
                                (L("Open Disk Utility"), { System.openSystemApp("com.apple.DiskUtility") })])
        }
    }

    // MARK: Reports

    var reportText: String {
        DriveReport.text(shown, thresholds: { self.settings.thresholds(for: $0) }, hideSerial: tool.settings.hideSerials, fahrenheit: tool.settings.fahrenheit,
                         app: AppInfo.name, version: AppInfo.version, os: ProcessInfo.processInfo.operatingSystemVersionString, date: Date(), rawDumps: settings.rawDumps)
    }

    func copyReport() { System.copy(reportText) }
    /// A new Mail message with the report (Mail's compose window; nothing is sent without the user).
    func emailReport() { System.composeEmail(subject: Lf(L("Drive report %@"), DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .short)), body: reportText) }

    @MainActor func saveReport(asImage: Bool = false) {
        guard let url = System.chooseSaveURL(name: asImage ? DriveReport.fileName(Date()).replacingOccurrences(of: ".txt", with: ".png") : DriveReport.fileName(Date()), type: asImage ? .png : .plainText) else { return }
        if asImage {
            let r = ImageRenderer(content: Text(reportText).font(.system(size: 11, design: .monospaced)).padding(16).background(Color.white).foregroundStyle(.black))
            r.scale = 2
            guard let img = r.nsImage, let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
            try? System.write(png, to: url)
        } else {
            try? System.write(Data(reportText.utf8), to: url)
        }
    }
}

struct DrivesView: View {
    @ObservedObject var session: DriveSession
    @ObservedObject var tool: DiagTool
    init(session: DriveSession) { self.session = session; tool = session.tool }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { session.step(-1) } label: { Image(systemName: "chevron.left") }.disabled(!session.canStep.back)
                    .keyboardShortcut("[", modifiers: .command).help(L("Previous drive")).accessibilityLabel(L("Previous drive"))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { ForEach(session.buttons) { d in driveButton(d) } }
                }
                Button { session.step(1) } label: { Image(systemName: "chevron.right") }.disabled(!session.canStep.forward)
                    .keyboardShortcut("]", modifiers: .command).help(L("Next drive")).accessibilityLabel(L("Next drive"))
                if session.shown.count > session.buttons.count {
                    Text(Lf(L("%d of %d"), (session.shown.firstIndex { $0.id == session.current?.id } ?? 0) + 1, session.shown.count)).font(.caption).foregroundStyle(.secondary).fixedSize()
                }
                Spacer(minLength: 4)
                if session.loading { ProgressView().controlSize(.small) }
                Button { session.refresh() } label: { Image(systemName: "arrow.clockwise") }.keyboardShortcut("r").help(L("Refresh"))
                Menu {
                    Button(L("Copy Report")) { session.copyReport() }
                    Button(L("Save Report…")) { session.saveReport() }
                    Button(L("Save Report as Image…")) { session.saveReport(asImage: true) }
                    Button(L("Email Report…")) { session.emailReport() }
                    Divider()
                    Picker(L("Sort"), selection: Binding(get: { session.settings.sort }, set: { v in session.update { $0.sort = v } })) { ForEach(DriveSort.allCases, id: \.self) { Text($0.title).tag($0) } }
                    Toggle(L("Hide Serial Numbers"), isOn: Binding(get: { tool.settings.hideSerials }, set: { v in tool.update { $0.hideSerials = v } }))
                    Toggle(L("Hide Drives Without SMART"), isOn: Binding(get: { session.settings.hideNoSMART }, set: { v in session.update { $0.hideNoSMART = v } }))
                    Toggle(L("Include Raw Data in Reports"), isOn: Binding(get: { session.settings.rawDumps }, set: { v in session.update { $0.rawDumps = v } }))
                    Picker(L("Drives Shown"), selection: Binding(get: { session.settings.shownCount }, set: { v in session.update { $0.shownCount = v } })) { ForEach(DriveSettings.countChoices, id: \.self) { Text("\($0)").tag($0) } }
                    Button(L("Alarm History…")) { session.showAlarms = true }
                    Divider()
                    Button(L("Open Disk Utility")) { System.openSystemApp("com.apple.DiskUtility") }
                    Button(L("Open System Information")) { System.openSystemApp("com.apple.SystemProfiler") }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }.padding(8)
            Divider()
            if let d = session.current { ScrollView { detail(d).padding(14).frame(maxWidth: .infinity, alignment: .leading) } }
            else if session.loading { VStack { ProgressView(); Text(L("Detecting disks…")).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { EmptyState(title: L("Disk not found"), action: { session.refresh() }) }
            Divider()
            HStack { Text(session.status); Spacer(); Text(L("Health from macOS's SMART verdict and NVMe drives' own health log.")).lineLimit(1) }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 4)
        }
        .sheet(isPresented: $session.showAlarms) { PathsSheet(title: L("Alarm history"), paths: tool.state.alarmLog.isEmpty ? [L("No alarms yet.")] : tool.state.alarmLog.reversed()) }
    }

    func colour(_ h: DriveHealth) -> Color { switch h { case .good: return .green; case .caution: return .yellow; case .bad: return .red; case .unknown: return .gray } }

    func driveButton(_ d: DriveInfo) -> some View {
        let h = session.health(d)
        let on = session.current?.id == d.id
        return Button { session.selected = d.id } label: {
            VStack(spacing: 2) {
                HStack(spacing: 4) { Circle().fill(colour(h)).frame(width: 8, height: 8); Text(h.title).font(.caption.bold()) }
                Text(d.temperature.map { DiagFormat.temperature($0, fahrenheit: tool.settings.fahrenheit) } ?? "—").font(.caption2)
                Text(d.volumeNames.isEmpty ? d.id : d.volumeNames).font(.caption2).lineLimit(1).frame(maxWidth: 110)
            }.padding(.horizontal, 8).padding(.vertical, 4).background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.05)))
        }.buttonStyle(.plain).help(d.model)
    }

    func detail(_ d: DriveInfo) -> some View {
        let h = session.health(d)
        let t = session.settings.thresholds(for: d)
        let hist = tool.state.driveHistory[d.id]?.points ?? []
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 4) {
                    Text(L("Health")).font(.caption).foregroundStyle(.secondary)
                    Text(h.title + (d.lifeLeft.map { " \($0)%" } ?? "")).font(.title2.bold()).padding(.horizontal, 14).padding(.vertical, 8).background(RoundedRectangle(cornerRadius: 8).fill(colour(h).opacity(0.3)))
                    Text(L("Temperature")).font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                    Text(d.temperature.map { DiagFormat.temperature($0, fahrenheit: tool.settings.fahrenheit) } ?? "—").font(.title3)
                }.frame(minWidth: 130)
                InfoRows(rows: [(L("Model"), d.model), (L("Firmware"), d.firmware), (L("Serial number"), DriveReport.serial(d.serial, hidden: tool.settings.hideSerials)),
                                (L("Interface"), d.interface), (L("Link"), [d.linkSpeed, d.linkWidth].filter { !$0.isEmpty }.joined(separator: " ")), (L("Medium"), d.mediumTitle),
                                (L("Capacity"), DiagFormat.bytes(d.capacity)), (L("Device"), d.id), (L("Partitions"), d.partitionScheme),
                                (L("TRIM"), d.trim.map { $0 ? L("Supported") : L("Not supported") } ?? "—"), (L("SMART status"), d.smartStatus.isEmpty ? L("Not reported") : d.smartStatus),
                                (L("Features"), d.features.joined(separator: ", "))])
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Overview")).font(.headline)
                ForEach(DriveIssues.lines(d, thresholds: t), id: \.self) { line in
                    Label(line, systemImage: h == .good ? "checkmark.circle" : "exclamationmark.circle").foregroundStyle(h == .good ? Color.secondary : colour(h)).fixedSize(horizontal: false, vertical: true)
                }
            }
            let attrs = DriveAttributes.list(d, thresholds: t, fahrenheit: tool.settings.fahrenheit)
            if !attrs.isEmpty { DriveAttributeTable(attributes: attrs).anchor("system.drives.attributes") }
            if !d.volumes.isEmpty {
                Text(L("Volumes")).font(.headline)
                ForEach(d.volumes, id: \.mountPoint) { v in
                    HStack {
                        Text(v.name).frame(minWidth: 120, alignment: .leading)
                        ShareBar(value: v.total > 0 ? Double(v.total - v.free) / Double(v.total) : 0).frame(maxWidth: 220)
                        Text(Lf(L("%@ free of %@"), DiagFormat.bytes(v.free), DiagFormat.bytes(v.total))).font(.caption)
                        Spacer()
                        Button(L("Show")) { System.open(URL(fileURLWithPath: v.mountPoint)) }
                        if !d.isInternal {
                            Button(L("Eject")) { tool.eject(v.mountPoint) }
                            Button { tool.extras.makeEjectShortcut(v.mountPoint) } label: { Image(systemName: "rectangle.portrait.and.arrow.forward") }
                                .help(L("Make a desktop shortcut that ejects this volume")).accessibilityLabel(L("Desktop Shortcut to Eject"))
                        }
                    }
                }
            }
            Text(L("Temperature alarm")).font(.headline)
            HStack {
                Slider(value: Binding(get: { Double(t.alarmTemperature) }, set: { v in session.update { var x = t; x.alarmTemperature = Int(v.rounded()); $0.thresholds[d.id] = x } }), in: Double(DriveThresholds.temperatureRange.lowerBound)...Double(DriveThresholds.temperatureRange.upperBound)).frame(maxWidth: 260)
                Text(DiagFormat.temperature(Double(t.alarmTemperature), fahrenheit: tool.settings.fahrenheit)).monospacedDigit()
                Button(L("Default")) { session.update { $0.thresholds[d.id] = nil } }
            }
            if d.lifeLeft != nil {
                HStack {
                    Text(L("Caution when life left is below"))
                    Stepper(value: Binding(get: { t.lifeCaution ?? 10 }, set: { v in session.update { var x = t; x.lifeCaution = v; $0.thresholds[d.id] = x } }), in: 1...50) { Text("\(t.lifeCaution ?? 10)%") }
                }
            }
            if let log = d.healthLog {
                HStack {
                    Text(L("Caution when spare is within"))
                    Stepper(value: Binding(get: { t.effectiveSpareMargin }, set: { v in session.update { var x = t; x.spareMargin = v; $0.thresholds[d.id] = x } }), in: 0...50) {
                        Text(Lf(L("%d points of the drive's %d%%"), t.effectiveSpareMargin, log.spareThreshold)).monospacedDigit()
                    }
                }
                HStack {
                    Text(L("Caution at media errors"))
                    Stepper(value: Binding(get: { t.effectiveMediaErrors }, set: { v in session.update { var x = t; x.mediaErrors = v; $0.thresholds[d.id] = x } }), in: 1...1000) { Text("\(t.effectiveMediaErrors)").monospacedDigit() }
                }
            }
            if hist.count > 1 || (session.settings.graphAllDrives && tool.state.driveHistory.values.contains { $0.points.count > 1 }) {
                DriveHistoryChart(session: session, drive: d)
            }
        }
    }
}

/// The health log as a list: value, limit and a dot that turns yellow near the limit and red past it.
struct DriveAttributeTable: View {
    let attributes: [DriveAttribute]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Health log")).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow {
                    Text("").gridColumnAlignment(.center)
                    Text(L("Attribute")).font(.caption.bold())
                    Text(L("Value")).font(.caption.bold()).gridColumnAlignment(.trailing)
                    Text(L("Limit")).font(.caption.bold())
                }
                ForEach(attributes) { a in
                    GridRow {
                        Circle().fill(a.level == .ok ? Color.green : a.level == .near ? Color.yellow : Color.red).frame(width: 7, height: 7)
                        Text(a.title).lineLimit(1)
                        Text(a.text).monospacedDigit().lineLimit(1).textSelection(.enabled)
                        Text(a.limit).foregroundStyle(.secondary).lineLimit(1)
                    }.font(.callout)
                }
            }
            .padding(8).background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
        }
    }
}

/// History of any health value for the selected drive or every drive, one line each, with a legend.
struct DriveHistoryChart: View {
    @ObservedObject var session: DriveSession
    @ObservedObject var tool: DiagTool
    let drive: DriveInfo
    init(session: DriveSession, drive: DriveInfo) { self.session = session; tool = session.tool; self.drive = drive }
    static let palette: [Color] = [.orange, .blue, .green, .purple, .pink, .teal, .brown, .indigo]

    var series: [(name: String, points: [(Date, Double)])] {
        let key = session.settings.graphKey
        let ids = session.settings.graphAllDrives ? session.shown.map(\.id) : [drive.id]
        return ids.compactMap { id in
            let pts = (tool.state.driveHistory[id]?.points ?? []).suffix(session.settings.graphPoints).compactMap { p in p.value(key).map { (p.date, $0) } }
            guard !pts.isEmpty else { return nil }
            let d = session.shown.first { $0.id == id }
            return ((d?.volumeNames.isEmpty == false ? d!.volumeNames : id), Array(pts))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack { Text(L("History")).font(.headline); Spacer(); controls }
                VStack(alignment: .leading) { Text(L("History")).font(.headline); controls }
            }
            let s = series
            if s.isEmpty || s.allSatisfy({ $0.points.count < 2 }) {
                Text(L("Not enough readings of this value yet (written when it changes, at most every 150 s).")).font(.caption).foregroundStyle(.secondary)
            } else {
                chart(s).frame(height: 110)
                WrapRow {
                    ForEach(Array(s.enumerated()), id: \.offset) { i, x in
                        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 1).fill(Self.palette[i % Self.palette.count]).frame(width: 12, height: 3); Text(x.name).font(.caption) }
                    }
                }
            }
        }
    }

    var controls: some View {
        HStack {
            Picker(L("Value"), selection: Binding(get: { session.settings.graphKey }, set: { v in session.update { $0.graphKey = v } })) {
                ForEach(DriveAttributes.graphKeys, id: \.self) { Text(DriveAttributes.title($0)).tag($0) }
            }.fixedSize()
            Toggle(L("All drives"), isOn: Binding(get: { session.settings.graphAllDrives }, set: { v in session.update { $0.graphAllDrives = v } })).fixedSize()
            Picker(L("Points"), selection: Binding(get: { session.settings.graphPoints }, set: { v in session.update { $0.graphPoints = v } })) {
                ForEach(DriveSettings.pointChoices, id: \.self) { Text("\($0)").tag($0) }
            }.fixedSize()
        }.labelsHidden()
    }

    func chart(_ s: [(name: String, points: [(Date, Double)])]) -> some View {
        let all = s.flatMap(\.points)
        let t0 = all.map(\.0).min() ?? Date(), t1 = all.map(\.0).max() ?? Date()
        let lo = all.map(\.1).min() ?? 0, hi = all.map(\.1).max() ?? 1
        let span = max(t1.timeIntervalSince(t0), 1), range = max(hi - lo, 1e-9)
        let key = session.settings.graphKey, f = tool.settings.fahrenheit
        return GeometryReader { g in
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.04))
                ForEach(Array(s.enumerated()), id: \.offset) { i, x in
                    Path { p in
                        for (k, pt) in x.points.enumerated() {
                            let px = CGFloat(pt.0.timeIntervalSince(t0) / span) * g.size.width
                            let py = g.size.height - 14 - CGFloat((pt.1 - lo) / range) * (g.size.height - 28)
                            if k == 0 { p.move(to: CGPoint(x: px, y: py)) } else { p.addLine(to: CGPoint(x: px, y: py)) }
                        }
                    }.stroke(Self.palette[i % Self.palette.count], lineWidth: 1.4)
                }
                Text(DriveAttributes.format(key, hi, fahrenheit: f)).font(.caption2).foregroundStyle(.secondary).padding(2)
                Text(DriveAttributes.format(key, lo, fahrenheit: f)).font(.caption2).foregroundStyle(.secondary).padding(2).offset(y: g.size.height - 16)
                Text(DiagFormat.dateTime(t1)).font(.caption2).foregroundStyle(.secondary).padding(2).frame(width: g.size.width, alignment: .trailing).offset(y: g.size.height - 16)
            }
        }
    }
}
