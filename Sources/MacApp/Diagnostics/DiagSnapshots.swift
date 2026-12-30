import AppKit
import SwiftUI
import ToolboxCore

/// System Diagnostics windows drawn off screen from the self-test's stubs (no real process, drive, sensor or device
/// list is read; `System.realDiagReads` is printed if anything was).
extension Snapshot {
    static func diagSnapshots(_ tool: DiagTool, model: AppModel, c: AppController, root: URL,
                              save: (AnyView, String, CGFloat, CGFloat?) -> Void, settings: (String, String, CGFloat, CGFloat) -> Void) {
        let base = root.appendingPathComponent("DiagSnap")
        SelfTest.installDiagStubs(base)
        let reads = System.realDiagReads
        if !tool.active { _ = model.setEnabled("system", true) }

        settings("system", "settings-system-laptop", 1100, 720)
        settings("system", "settings-system-min", 480, 480)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("system")!, wide: false).padding(24)), "page-system-narrow-full", 480, nil)
        save(AnyView(DiagSettingsPage(tool: tool).padding(24)), "page-system-settings-wide-full", 900, nil)

        // Processes: two readings so rates, new and exited marks show.
        let p = tool.processes
        p.start()
        var newer = ProcEntry(pid: 600, ppid: 100, name: "Finder Sync", path: "/Applications/Finder.app/Contents/PlugIns/Sync", uid: getuid(), user: NSUserName())
        newer.cpuSeconds = 0; newer.footprint = 1_000_000
        System.stubProcesses.append(newer)
        p.refresh()
        p.selection = ["100"]
        save(AnyView(ProcessesView(session: p)), "diag-processes-laptop", 1100, 720)
        save(AnyView(ProcessesView(session: p)), "diag-processes-min", 640, 420)
        p.update { $0.tree = true }; p.rebuild()
        p.setLower(.files)
        save(AnyView(ProcessesView(session: p)), "diag-processes-tree-lower-laptop", 1100, 720)
        save(AnyView(ProcessesView(session: p)), "diag-processes-tree-lower-min", 640, 420)
        p.setTab(.network)
        save(AnyView(ProcessesView(session: p)), "diag-processes-network-min", 640, 420)
        p.setTab(.cpu); p.setLower(.none); p.update { $0.tree = false }
        save(AnyView(ColumnPicker(session: p)), "diag-columns", 520, 520)
        save(AnyView(SignalSheet(session: p)), "diag-signal", 420, 260)
        for tab in [InspectorView.Tab.image, .performance, .files, .security, .environment] {
            save(AnyView(InspectorView(session: p, pid: 100, tab: tab)), "diag-inspector-\(tab.rawValue)", 760, 560)
        }
        save(AnyView(InspectorView(session: p, pid: 100, tab: .libraries)), "diag-inspector-min", 520, 380)
        save(AnyView(FileDetailsView(path: "/usr/lib/libSystem.B.dylib", tool: tool)), "diag-file-min", 420, 300)

        // What's using this.
        let l = tool.locks
        l.open([])
        save(AnyView(LocksView(session: l)), "diag-locks-empty-min", 480, 320)
        l.open([base.appendingPathComponent("Docs").path])
        save(AnyView(LocksView(session: l)), "diag-locks-laptop", 680, 520)
        save(AnyView(LocksView(session: l)), "diag-locks-min", 480, 320)

        // Connections.
        let n = tool.connections
        n.start()
        save(AnyView(ConnectionsView(session: n)), "diag-connections-laptop", 1040, 620)
        save(AnyView(ConnectionsView(session: n)), "diag-connections-min", 600, 360)
        n.stop()

        // Launch items (scratch folders) and the task editor.
        tool.update { $0.launch.changeWatcherAsked = true }
        let s = tool.launch
        s.scan()
        SelfTest.wait(10) { !s.scanning }
        save(AnyView(LaunchItemsView(session: s)), "diag-launch-laptop", 1180, 680)
        save(AnyView(LaunchItemsView(session: s)), "diag-launch-min", 720, 440)
        if let item = s.items.first(where: { $0.label == "com.vendor.helper" }) {
            save(AnyView(LaunchDetailSheet(session: s, item: item)), "diag-launch-detail", 560, 480)
        }
        var task = LaunchTask(); task.label = "com.example.backup"
        let t = TaskSession(tool: tool, task: task, path: nil)
        t.describe = "run /usr/bin/true every day at 9:00"
        t.applyDescription()
        save(AnyView(TaskEditorView(session: t)), "diag-task-laptop", 728, 564)
        save(AnyView(TaskEditorView(session: t)), "diag-task-min", 600, 480)
        save(AnyView(SmartFolderEditor(tool: tool)), "diag-smart-min", 440, 300)
        // Round B: icon grid, timeline, the disabled list, the script editor, unknown items.
        if let a = s.items.first(where: { $0.label == "com.example.agent" }) { tool.update { $0.launch.tags[a.id] = ["work"] } }
        s.update { $0.layout = .grid }
        save(AnyView(LaunchItemsView(session: s)), "diag-launch-grid-min", 720, 440)
        s.update { $0.layout = .timeline }
        s.disabledOnly = false; s.category = .daemons
        save(AnyView(LaunchItemsView(session: s)), "diag-launch-timeline-laptop", 1180, 680)
        save(AnyView(LaunchItemsView(session: s)), "diag-launch-timeline-min", 720, 440)
        s.update { $0.layout = .list }
        s.disabledOnly = true
        if let h = s.items.first(where: { $0.label == "com.vendor.helper" }) { s.selection = [h.id] }
        save(AnyView(LaunchItemsView(session: s)), "diag-launch-disabled-min", 720, 440)
        s.disabledOnly = false; s.selection = []
        t.task.what = .script
        t.script = "#!/bin/sh\n# Back up the documents folder every day\nexport PATH=/usr/bin:/bin\nif [ -d \"$HOME/Documents\" ]; then\n  rsync -a \"$HOME/Documents\" /Volumes/Backup/ >> \"$HOME/Library/Logs/backup.log\" 2>&1\nfi\n"
        save(AnyView(ScriptEditorView(session: t)), "diag-script-laptop", 760, 560)
        save(AnyView(ScriptEditorView(session: t)), "diag-script-min", 520, 380)
        s.unknown = Array(s.items.prefix(3))
        save(AnyView(UnknownItemsSheet(session: s)), "diag-unknown-min", 520, 340)
        s.unknown = []

        // Drives.
        let d = tool.drives
        d.refresh()
        var hist = DriveHistory()
        for k in 0..<12 {
            hist.add(DriveReading(date: Date().addingTimeInterval(Double(k - 12) * 3600), health: .good, temperature: 36 + Double(k % 5), lifeLeft: 97,
                                  attributes: ["mediaErrors": 0, "bytesWritten": Double(20_000_000_000_000 + k * 40_000_000_000), "powerOnHours": Double(2300 + k)]))
        }
        tool.state.driveHistory["disk0"] = hist
        save(AnyView(DrivesView(session: d)), "diag-drives-laptop", 900, 640)
        save(AnyView(DrivesView(session: d)), "diag-drives-min", 600, 420)
        if let d0 = d.drives.first { save(AnyView(DriveHistoryChart(session: d, drive: d0).padding(12)), "diag-drives-history", 600, nil) }
        d.update { $0.graphKey = "bytesWritten" }
        if let d0 = d.drives.first { save(AnyView(DriveHistoryChart(session: d, drive: d0).padding(12)), "diag-drives-history-written-narrow", 420, nil) }
        d.update { $0.graphKey = "temperature" }
        let savedDrives = System.stubDrives
        for k in 5..<15 { var x = DriveInfo(id: "disk\(k)", model: "Stick \(k)"); x.smartStatus = "Verified"; x.isInternal = false; x.volumes = [DriveVolume(name: "Stick \(k)", mountPoint: "/Volumes/S\(k)", device: "disk\(k)s1")]; System.stubDrives.append(x) }
        d.refresh()
        save(AnyView(DrivesView(session: d)), "diag-drives-many-min", 600, 420)
        System.stubDrives = savedDrives
        d.selected = nil
        d.refresh()

        // System information.
        let i = tool.info
        i.start()
        tool.readings.sample(); tool.readings.sample()
        for tab in InfoSession.Tab.allCases {
            i.tab = tab
            if tab == .hardware { i.loadTree() }
            save(AnyView(SystemInfoView(session: i)), "diag-info-\(tab.rawValue)-laptop", 980, 680)
        }
        i.tab = .summary
        save(AnyView(SystemInfoView(session: i)), "diag-info-summary-min", 620, 420)
        i.tab = .sensors
        save(AnyView(SystemInfoView(session: i)), "diag-info-sensors-min", 620, 420)
        i.stop()

        // USB devices.
        let u = tool.usb
        u.refresh()
        save(AnyView(USBView(session: u)), "diag-usb-laptop", 1040, 600)
        save(AnyView(USBView(session: u)), "diag-usb-min", 600, 360)
        save(AnyView(USBColumnsSheet(session: u)), "diag-usb-columns", 420, 460)

        // Menu bar monitor popup.
        model.settings.enabled["system/monitor"] = true
        tool.partsChanged()
        tool.update { var x = MonitorSettings.ModuleSettings(); x.on = true; $0.monitor.modules["cpu"] = x }
        tool.monitor.openPopup(.cpu, from: nil)
        tool.readings.sample()
        save(AnyView(MonitorPopup(bar: tool.monitor, readings: tool.readings)), "diag-monitor-popup", 320, 420)
        tool.monitor.closePopup()
        // Network meter and Bluetooth batteries in the popups; floating windows, overlay, power schedule.
        System.stubInterfaces = [NetInterface(name: "en0", kind: "Wi-Fi", address: "192.168.1.20", prefix: 24)]
        System.stubRouter = "192.168.1.1"
        System.stubResolvers = ["1.1.1.1"]
        System.stubWiFi = WiFiDetails(network: "Home", channel: 36, band: "5 GHz", signal: -52, noise: -90, rate: 866, interface: "en0")
        System.stubBluetoothJSON = Data(SelfTest.stubBluetoothJSON.utf8)
        tool.extras.checkConnectivity()
        tool.monitor.openPopup(.network, from: nil)
        save(AnyView(MonitorPopup(bar: tool.monitor, readings: tool.readings)), "diag-monitor-network", 320, nil)
        tool.monitor.closePopup()
        tool.monitor.openPopup(.battery, from: nil)
        save(AnyView(MonitorPopup(bar: tool.monitor, readings: tool.readings)), "diag-monitor-battery", 320, nil)
        tool.monitor.closePopup()
        for f in FloatingMonitor.allCases { save(AnyView(FloatingMonitorView(kind: f, readings: tool.readings)), "diag-float-\(f.rawValue)", 240, 130) }
        save(AnyView(FloatingMonitorView(kind: .cpuHistory, readings: tool.readings)), "diag-float-cpuHistory-large", 320, 220)
        tool.update { $0.extras.overlayItems = ["cpu", "memory", "temp", "netin"] }
        save(AnyView(OverlayView(extras: tool.extras, readings: tool.readings).padding(10).background(Color.gray)), "diag-overlay", 210, 120)
        System.stubPMSched = "Repeating power events:\n  wakepoweron at 8:00AM weekdays only\n  sleep at 11:30PM every day\n"
        save(AnyView(PowerScheduleView(extras: tool.extras)), "diag-power-schedule", 520, 300)
        save(AnyView(PowerScheduleView(extras: tool.extras)), "diag-power-schedule-min", 440, 340)
        save(AnyView(DiagSettingsPage(tool: tool).padding(24)), "page-system-settings-narrow-full", 480, nil)
        tool.update { $0.monitor.modules = [:] }
        model.settings.enabled["system/monitor"] = nil

        p.stop()
        if System.realDiagReads != reads { print("Snapshot warning: \(System.realDiagReads - reads) real diagnostics reads") }
    }
}
