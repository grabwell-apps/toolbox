import AppKit
import SwiftUI
import ToolboxCore

/// Round B checks for System Diagnostics: NVMe health logs, drive paging and alarm options, process icons and window
/// commands, the crosshair, spindump, monitor styles and flashing, per-sensor polling, layouts, tags, the disabled
/// list, the change watcher between runs, dropped tasks, the script editor and VirusTotal uploads. All on stubs.
extension SelfTest {
    static func diagRoundBChecks(_ model: AppModel, _ c: AppController, _ tool: DiagTool, _ root: URL) {
        driveRoundBChecks(tool, root)
        processRoundBChecks(tool, c)
        monitorRoundBChecks(tool, c)
        launchRoundBChecks(tool, c, root)
    }

    static func driveRoundBChecks(_ tool: DiagTool, _ root: URL) {
        let s = tool.drives
        System.resetRecorded()
        s.refresh()
        check(System.didRecord("read nvme disk0"), "drives: NVMe drives are asked for their health log (stub)")
        guard let ssd = s.drives.first(where: { $0.id == "disk0" }) else { return check(false, "drives: the NVMe stub drive is listed") }
        let t = s.settings.thresholds(for: ssd)
        let attrs = DriveAttributes.list(ssd, thresholds: t, fahrenheit: false)
        check(ssd.healthLog?.powerOnHours == 2_315 && ssd.lifeLeft == 97 && attrs.contains { $0.id == "bytesWritten" } && attrs.allSatisfy { $0.level == .ok },
              "drives: the health log gives power-on hours, life left and data written, all within limits")
        check(s.health(ssd) == .good && DriveIssues.lines(ssd, thresholds: t) == [L("No problems found.")], "drives: a healthy NVMe drive is Good with a plain-words summary")

        // Media errors appear: caution, an alarm naming old and new counts, history with the attribute.
        let before = tool.state.driveHistory["disk0"]?.points.count ?? 0
        tool.state.driveHistory["disk0"]?.points = (tool.state.driveHistory["disk0"]?.points ?? []).map { var p = $0; p.date = p.date.addingTimeInterval(-400); return p }
        System.stubNVMe["disk0"] = (FakeNVMe.log(tempC: 41, mediaErrors: 3), nil)
        System.resetRecorded()
        s.refresh()
        let d2 = s.drives.first { $0.id == "disk0" }!
        check(s.health(d2) == .caution && tool.state.alarmLog.last?.contains("media errors went up") == true && System.didRecord("alarm sound"),
              "drives: new media errors give Caution and a Degradation alarm with a sound")
        check((tool.state.driveHistory["disk0"]?.points.count ?? 0) == before + 1 && tool.state.driveHistory["disk0"]?.points.last?.value("mediaErrors") == 3,
              "drives: history keeps each attribute, so any of them can be graphed")
        // Threshold per drive.
        s.update { var x = s.settings.thresholds(for: d2); x.mediaErrors = 10; $0.thresholds["disk0"] = x }
        check(s.health(d2) == .good, "drives: the media-error threshold is set per drive")
        s.update { $0.thresholds["disk0"] = nil }
        // Spare below the drive's limit: Bad.
        var bad = d2; bad.apply(log: FakeNVMe.log(spare: 5, threshold: 10, warnings: 1), identify: nil)
        check(DriveRules.health(bad, thresholds: s.settings.thresholds(for: bad)) == .bad && DriveIssues.lines(bad, thresholds: s.settings.thresholds(for: bad)).first?.contains("5%") == true,
              "drives: spare blocks below the drive's limit are Bad, explained in plain words")

        // Report with raw data; serial-bearing identify data stays out while serials are hidden.
        s.update { $0.rawDumps = true }
        check(s.reportText.contains(L("Health log data")) && s.reportText.contains("00000000  "),
              "drives: the report can include the raw health-log dump (identify data only with serials shown)")
        s.update { $0.rawDumps = false }

        // Alarm options: sound file and volume, mail.
        System.resetRecorded()
        s.update { $0.alarmSoundFile = root.appendingPathComponent("beep.aiff").path; $0.alarmVolume = 40; $0.mailOnAlarm = true; $0.mailTo = "me@example.test" }
        System.stubNVMe["disk0"] = (FakeNVMe.log(tempC: 41, mediaErrors: 5), nil)
        tool.state.driveHistory["disk0"]?.points = (tool.state.driveHistory["disk0"]?.points ?? []).map { var p = $0; p.date = p.date.addingTimeInterval(-400); return p }
        s.refresh()
        check(System.didRecord("alarm sound beep.aiff 40") && System.didRecord("email me@example.test"), "drives: alarms can play a chosen sound at a set volume and open a mail message")
        s.update { $0.alarmSoundFile = ""; $0.alarmVolume = 80; $0.mailOnAlarm = false; $0.mailTo = "" }
        System.stubNVMe["disk0"] = (FakeNVMe.log(tempC: 41), nil)

        // Paging: more drives than buttons.
        let saved = System.stubDrives
        for k in 5..<16 { var d = DriveInfo(id: "disk\(k)", model: "Stick \(k)"); d.smartStatus = "Verified"; d.isInternal = false; System.stubDrives.append(d) }
        s.refresh()
        s.update { $0.shownCount = 8 }
        check(s.buttons.count == 8 && s.canStep.forward && !s.canStep.back, "drives: at most the chosen number of drive buttons show, with arrows")
        for _ in 0..<9 { s.step(1) }
        check(s.buttons.count == 5 && s.buttons.contains { $0.id == s.current?.id } && s.canStep.back, "drives: the arrows page through the drives")
        System.stubDrives = saved
        s.selected = nil
        s.refresh()
        check(s.shown.count == 2, "drives: back to the two stub drives")
    }

    static func processRoundBChecks(_ tool: DiagTool, _ c: AppController) {
        let s = tool.processes
        tool.openProcesses()
        System.resetRecorded()
        check(System.processIcon(path: "/Applications/Notes.app/Contents/MacOS/Notes", isApp: true) != nil && tool.settings.processes.icons, "processes: icons show beside names (on by default)")
        s.windowCommand(500, "minimise")
        s.windowCommand(500, "close")
        check(System.didRecord("window minimise 500") && System.didRecord("window close 500"), "processes: minimise and close the app's window (recorded)")
        System.stubWindowActionOK = false
        System.stubPermissions[.accessibility] = .notGranted
        s.windowCommand(500, "zoom")
        check(s.message.contains("Accessibility") && System.didRecord("open pane"), "processes: without Accessibility the window commands say how to allow it")
        System.stubWindowActionOK = true; System.stubPermissions[.accessibility] = nil; s.message = ""
        System.stubPickedWindow = (500, "Notes", "Shopping")
        s.pickOnScreen()
        check(System.didRecord("overlay diag-pick") && s.selectedPIDs == [500] && s.message.contains("Notes"), "processes: clicking a window with the crosshair selects its process")
        System.stubPickedWindow = nil
        s.pickOnScreen()
        check(s.message == L("No window there."), "processes: clicking where no window is says so")
        System.stubChosenFolder = System.scratchRoot
        System.stubAdminResult = .success("")
        s.adminDiagnostic("spindump", pid: 500)
        check(System.recorded.contains { $0.hasPrefix("admin /usr/sbin/spindump 500 10 10 -file") } && s.message == L("Spindump saved."), "processes: Spindump runs with the administrator password (recorded)")
        s.adminDiagnostic("sysdiagnose")
        check(System.recorded.contains { $0.hasPrefix("admin /usr/bin/sysdiagnose -u -f") }, "processes: a system diagnostics report can be made (recorded)")
        s.adminDiagnostic("spotlight")
        check(System.recorded.contains { $0.hasPrefix("admin /usr/bin/mddiagnose -f") } && s.message == L("Spotlight diagnostics saved."), "processes: a Spotlight diagnostics report can be made (recorded)")
        s.update { $0.highlightNew = false }; s.applyHighlight()
        check(s.table.highlightSeconds == 0, "processes: highlighting new and ended processes can be switched off")
        s.update { $0.highlightNew = true }; s.applyHighlight()
        check(s.table.highlightSeconds == s.settings.highlightSeconds, "processes: and on again")
        s.message = ""
    }

    static func monitorRoundBChecks(_ tool: DiagTool, _ c: AppController) {
        let pie = MonitorBar.pieImage(0.4), stack = MonitorBar.stackImage([0.3, 0.2, 0.1])
        check(pie.size == NSSize(width: 16, height: 16) && stack.size.height == 16 && pie.isTemplate, "monitor: pie and stacked-bar styles draw menu bar images")
        check(tool.monitor.stackParts(.memory).count == 3 && tool.monitor.stackParts(.cpu).count == 2, "monitor: the stacked bar splits memory and CPU into their parts")

        // Alert with own text and a flash.
        System.resetRecorded()
        var r = AlertRule(metric: .cpu, comparison: .above, value: 5); r.flash = true; r.customText = "Busy: $value%"; r.sound = false
        tool.update { $0.alerts = [r] }
        tool.readings.setWanted("alerts", true)
        tool.readings.sample(); tool.readings.sample()
        check(System.didRecord("notify \(L("System Diagnostics"))") && tool.state.alarmLog.last?.contains("Busy: ") == true && System.didRecord("flash menu bar"),
              "alerts: a rule can have its own message and flash the menu bar")
        tool.withdrawAlerts()

        // Web browsers' memory together (their helpers and the WebKit page processes).
        let savedProcs = System.stubProcesses
        var chrome = ProcEntry(pid: 700, ppid: 1, name: "Google Chrome Helper (Renderer)", path: "/Applications/Google Chrome.app/Contents/Frameworks/Helper", uid: getuid(), user: NSUserName())
        chrome.footprint = 3_000_000_000
        var page = ProcEntry(pid: 701, ppid: 1, name: "com.apple.WebKit.WebContent", path: "/System/Library/Frameworks/WebKit.framework/XPCServices/WebContent", uid: getuid(), user: NSUserName())
        page.footprint = 2_500_000_000
        System.stubProcesses += [chrome, page]
        System.resetRecorded()
        var br = AlertRule(metric: .browserMemory, comparison: .above, value: 5); br.sound = false
        tool.update { $0.alerts = [br] }
        tool.readings.setWanted("alerts", true)
        tool.readings.sample(); tool.readings.sample()
        check(System.didRecord("read processes") && abs((tool.readings.browserMemory ?? 0) - 5.5) < 0.01 && tool.state.alarmLog.last?.contains("5.5") == true,
              "alerts: a rule watches the memory all web browsers use together (5.5 GB from a helper and a page process)")
        tool.withdrawAlerts()
        System.stubProcesses = savedProcs
        tool.update { $0.alerts = AlertRule.defaults }
        System.resetRecorded()
        tool.readings.sample()
        check(!System.didRecord("read processes"), "alerts: without a browser rule the process list isn't read for alerts")
        tool.readings.setWanted("alerts", false)

        // A sensor with its own, slower polling period keeps its value until the period passes.
        var last: [String: Date] = [:]
        let t0 = Date()
        let a = [SensorReading(id: "x", name: "X", kind: .temperature, value: 40), SensorReading(id: "y", name: "Y", kind: .temperature, value: 50)]
        let b = [SensorReading(id: "x", name: "X", kind: .temperature, value: 45), SensorReading(id: "y", name: "Y", kind: .temperature, value: 55)]
        let first = SensorPolling.merge(old: [], new: a, periods: ["x": 10], last: &last, now: t0)
        let second = SensorPolling.merge(old: first, new: b, periods: ["x": 10], last: &last, now: t0.addingTimeInterval(2))
        let third = SensorPolling.merge(old: second, new: b, periods: ["x": 10], last: &last, now: t0.addingTimeInterval(11))
        check(second[0].value == 40 && second[1].value == 55 && third[0].value == 45, "sensors: a sensor can be read at its own interval")

        // System Information opens at the chosen start.
        c.windows.close("diag-info"); c.windows.forget("diag-info")
        tool.info.tab = .cpu
        tool.update { $0.infoStart = .sensors }
        tool.openInfo()
        check(tool.info.tab == .sensors, "info: System Information can open at the sensors")
        tool.info.stop(); c.windows.close("diag-info"); c.windows.forget("diag-info")
        tool.update { $0.infoStart = .last }
        check(System.volumeSpaces().contains { $0.name == "Macintosh HD" && $0.purgeable > 0 }, "info: volumes list used, free and purgeable space (stub)")
    }

    static func launchRoundBChecks(_ tool: DiagTool, _ c: AppController, _ root: URL) {
        let s = tool.launch
        s.scan()
        wait(10) { !s.scanning }
        guard let agent = s.items.first(where: { $0.label == "com.example.agent" }), let daemon = s.items.first(where: { $0.label == "com.vendor.daemon" }) else {
            return check(false, "launch items: fixtures present")
        }
        // Timeline of scheduled runs.
        let runs = LaunchTimeline.runs(s.items, from: Date())
        check(runs.contains { $0.item.label == "com.vendor.daemon" && Calendar.current.component(.hour, from: $0.date) == 3 && Calendar.current.component(.minute, from: $0.date) == 15 }
              && runs.contains { $0.item.label == "com.example.broken" }, "launch items: the timeline lists calendar and interval runs of the next week")
        s.update { $0.layout = .timeline }
        check(s.settings.layout == .timeline, "launch items: list, icon and timeline views")
        s.update { $0.layout = .list }

        // Tags and a smart folder by tag.
        System.stubTextAnswers["diag.launch-tags"] = "work, sync"
        s.editTags(agent)
        let folder = TaskSmartFolder(name: "Work", rules: [TaskSmartFolder.Rule(kind: .hasTag, value: "WORK")])
        check(s.settings.tags[agent.id] == ["work", "sync"] && s.items.filter { folder.matches($0, tags: s.settings.tags[$0.id] ?? []) }.map(\.id) == [agent.id],
              "launch items: tags, and smart folders that match a tag")
        System.stubTextAnswers["diag.launch-tags"] = ""
        s.editTags(agent)
        check(s.settings.tags[agent.id] == nil, "launch items: clearing the tags removes them")
        System.stubTextAnswers["diag.launch-tags"] = nil

        // Disabled list (the stub marks com.vendor.helper disabled) across categories.
        s.disabledOnly = true
        let hideApple = s.settings.view.hideApple
        check(!s.shown.isEmpty && s.shown.allSatisfy(\.disabled) && s.shown.contains { $0.label == "com.vendor.helper" } && s.shown.count == s.items.filter { $0.disabled && s.settings.view.shows($0) }.count,
              "launch items: the Disabled list gathers every switched-off item (hide Apple: \(hideApple))")
        s.disabledOnly = false

        // Share and go to.
        System.resetRecorded()
        System.share([URL(fileURLWithPath: agent.path)])
        s.goTo(agent)
        check(System.didRecord("share com.example.agent.plist") && System.didRecord("open"), "launch items: share the file and go to its folder")

        // The change watcher remembers what it saw: changes made while the app was off are told at the next start.
        tool.update { $0.launch.changeWatcher = true }
        s.stopWatcher()
        let file = URL(fileURLWithPath: agent.path).deletingLastPathComponent().appendingPathComponent("com.example.new.plist")
        try? Data("<plist/>".utf8).write(to: file)
        System.resetRecorded()
        tool.syncBackground()
        check(System.didRecord("notify " + Lf(L("Changed while %@ wasn't running"), AppInfo.name)), "launch items: changes made while the app wasn't running are told at the next start")
        s.setWatched(agent, false)
        check(!s.folderSnapshot().keys.contains(agent.path), "launch items: one item can be left out of the change watcher")
        s.setWatched(agent, true)
        try? FileManager.default.removeItem(at: file)
        tool.update { $0.launch.changeWatcher = false }

        // A dropped task file opens the task editor; the script editor runs and saves the script as an app.
        let dropped = root.appendingPathComponent("dropped.plist")
        if let d = try? PropertyListSerialization.data(fromPropertyList: ["Label": "com.example.dropped", "ProgramArguments": ["/bin/echo", "hi"]], format: .xml, options: 0) { try? d.write(to: dropped) }
        check(tool.importDropped(dropped) && tool.taskSession?.task.label == "com.example.dropped" && c.windows.isVisible("diag-task"), "launch items: a task file dropped on the app opens as a new task")
        let notTask = root.appendingPathComponent("other.plist")
        try? PropertyListSerialization.data(fromPropertyList: ["Hello": 1], format: .xml, options: 0).write(to: notTask)
        check(!tool.importDropped(notTask), "launch items: other property lists are left to the other tools")
        if let ts = tool.taskSession {
            ts.task.what = .script
            ts.script = "#!/bin/sh\necho hello\n"
            tool.openScriptEditor()
            check(c.windows.isVisible("diag-script"), "launch items: the script editor opens in its own window")
            let app = root.appendingPathComponent("Hello.app")
            let files = ScriptApp.files(name: "Hello", script: ts.script, bundleID: "test.hello")
            try? System.writeScriptApp(files, to: app)
            let exe = app.appendingPathComponent("Contents/MacOS/Hello").path
            check(FileManager.default.isExecutableFile(atPath: exe) && FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Info.plist").path),
                  "launch items: a script can be saved as a small app")
            c.windows.close("diag-script"); c.windows.forget("diag-script")
        }
        c.windows.close("diag-task"); c.windows.forget("diag-task")

        // VirusTotal: with a key, Submit uploads after asking and marks the result.
        tool.update { $0.launch.virusTotal = true }
        System.stubKeychain["virustotal"] = "test-key"
        System.stubAnswers["diag.vt-upload"] = 0
        System.resetRecorded()
        s.submit(agent)
        wait(15) { s.submitResults[agent.id] == L("Submitted") }
        check(System.didRecord("ask diag.vt-upload") && System.didRecord("virustotal upload") && s.submitResults[agent.id] == L("Submitted"), "launch items: Submit uploads to VirusTotal after asking (stub)")
        System.stubAnswers["diag.vt-upload"] = 1
        System.resetRecorded()
        s.submit(daemon)
        check(!System.didRecord("virustotal upload"), "launch items: cancelling uploads nothing")
        System.stubAnswers["diag.vt-upload"] = nil
        System.stubKeychain["virustotal"] = nil
        tool.update { $0.launch.virusTotal = false }
    }
}
