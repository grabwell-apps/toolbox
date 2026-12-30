import XCTest
@testable import ToolboxCore

/// System Diagnostics core: every value here is made up (no process, file, drive or device is read or touched).
final class DiagnosticsTests: XCTestCase {
    func entry(_ pid: Int32, _ ppid: Int32, _ name: String, uid: UInt32 = 501, cpu: Double? = 0, mem: Int64? = 1000, app: Bool = false, user: String = "me") -> ProcEntry {
        var e = ProcEntry(pid: pid, ppid: ppid, name: name, path: "/bin/\(name)", uid: uid, user: user)
        e.cpuSeconds = cpu; e.footprint = mem; e.isApp = app; e.start = Date(timeIntervalSince1970: 1000)
        return e
    }

    func testRatesNewAndExitedMarks() {
        let t = ProcessTable()
        t.highlightSeconds = 2
        let t0 = Date(timeIntervalSince1970: 0)
        t.update([entry(1, 0, "launchd", uid: 0, user: "root"), entry(10, 1, "Editor", cpu: 1)], at: t0)
        XCTAssertTrue(t.marks.isEmpty, "the first reading only sets the baseline")
        t.update([entry(1, 0, "launchd", uid: 0, user: "root"), entry(10, 1, "Editor", cpu: 2), entry(11, 10, "Helper")], at: t0.addingTimeInterval(1))
        XCTAssertEqual(t.rates[10]?.cpu ?? 0, 100, accuracy: 0.01)
        XCTAssertEqual(t.mark(11), .new)
        t.update([entry(1, 0, "launchd", uid: 0, user: "root"), entry(11, 10, "Helper")], at: t0.addingTimeInterval(2))
        XCTAssertEqual(t.mark(10), .exited)
        XCTAssertTrue(t.rows(ProcQuery(), myUID: 501).contains { $0.id == 10 && $0.mark == .exited }, "exited processes stay listed while marked")
        t.update([entry(1, 0, "launchd", uid: 0, user: "root"), entry(11, 10, "Helper")], at: t0.addingTimeInterval(5))
        XCTAssertFalse(t.rows(ProcQuery(), myUID: 501).contains { $0.id == 10 }, "and leave when the mark runs out")
        XCTAssertEqual(t.history.map(\.kind), [.cpuPeak, .started, .exited], "100 % CPU is a peak")
    }

    func testTreeFilterAndSort() {
        let t = ProcessTable()
        let now = Date()
        t.update([entry(1, 0, "launchd", uid: 0, user: "root"), entry(10, 1, "Editor", app: true), entry(11, 10, "Editor Helper"), entry(12, 1, "zsh"), entry(13, 12, "python")], at: now)
        let tree = t.rows(ProcQuery(sort: .name, ascending: true, tree: true), myUID: 501)
        XCTAssertEqual(tree.map(\.id), [1, 10, 11, 12, 13])
        XCTAssertEqual(tree.first { $0.id == 13 }?.depth, 2)
        var q = ProcQuery(text: "python", sort: .name, ascending: true, tree: true)
        XCTAssertEqual(t.rows(q, myUID: 501).map(\.id), [1, 12, 13], "a match keeps its parents")
        q.collapsed = [12]; q.text = ""
        XCTAssertFalse(t.rows(q, myUID: 501).contains { $0.id == 13 }, "collapsed children are hidden")
        XCTAssertEqual(t.rows(ProcQuery(filter: .system), myUID: 501).map(\.id), [1])
        XCTAssertEqual(t.rows(ProcQuery(filter: .apps), myUID: 501).map(\.id), [10])
        XCTAssertEqual(ProcessTable.kind(t.entries[1]!, mark: .none, myUID: 501), .system)
        XCTAssertEqual(ProcessTable.tree(of: 1, in: t.entries), [11, 10, 13, 12, 1], "deepest first")
    }

    func testBlanksSortLastAndExport() {
        var a = ProcRow(entry: entry(1, 0, "a", mem: nil), rates: ProcRates())
        var b = ProcRow(entry: entry(2, 0, "b", mem: 5), rates: ProcRates())
        a.rates.cpu = nil; b.rates.cpu = 3
        for asc in [true, false] { XCTAssertEqual([a, b].sorted(by: ProcSorter(column: .memory, ascending: asc).less).map(\.id), [2, 1]) }
        let csv = ProcExport.csv([b, a], columns: [.name, .memory])
        XCTAssertEqual(csv, "Process,Memory\nb,5\na,\n")
        XCTAssertEqual(ProcHeat.level(nil, max: 10), 0)
        XCTAssertEqual(ProcHeat.level(10, max: 10), 1, accuracy: 0.001)
    }

    func testProcArgsAndPriority() {
        var d = Data([2, 0, 0, 0])
        d.append(contentsOf: Array("/bin/tool".utf8) + [0, 0, 0])
        d.append(contentsOf: Array("tool".utf8) + [0] + Array("-v".utf8) + [0] + Array("HOME=/x".utf8) + [0] + Array("A=1".utf8) + [0, 0])
        let p = ProcArgs.parse(d)
        XCTAssertEqual(p?.exec, "/bin/tool")
        XCTAssertEqual(p?.args, ["tool", "-v"])
        XCTAssertEqual(p?.env, ["HOME=/x", "A=1"])
        XCTAssertTrue(ProcPriority.needsAdmin(from: 0, to: -5))
        XCTAssertFalse(ProcPriority.needsAdmin(from: 0, to: 10))
        XCTAssertEqual(ProcPriority.nearest(4), .belowNormal)
        XCTAssertTrue(ProcSignal.all.contains { $0.name == "KILL" && $0.isDisruptive })
    }

    func testLockHolders() {
        let list = [
            ProcessHoldings(pid: 30, name: "zeta", uid: 501, user: "me", program: "/Applications/Zeta.app/Contents/MacOS/Zeta", held: [HeldFile(.program, "/Applications/Zeta.app/Contents/MacOS/Zeta")]),
            ProcessHoldings(pid: 20, name: "Alpha", uid: 501, user: "me", program: "/bin/alpha", held: [HeldFile(.open, "/Users/me/Docs/a.txt"), HeldFile(.folder, "/Users/me/Docs")]),
            ProcessHoldings(pid: 40, name: "mds", uid: 0, user: "root", program: "/usr/bin/mds", held: [HeldFile(.open, "/private/var/tmp/x")]),
            ProcessHoldings(pid: 50, name: "other", uid: 501, user: "me", program: "/bin/other", held: [HeldFile(.open, "/Users/me/Docsfile")]),
        ]
        let h = FileLocks.holders(list, selection: ["/Users/me/Docs", "/Applications/Zeta.app", "/var/tmp"])
        XCTAssertEqual(h.map(\.name), ["Alpha", "mds", "zeta"], "sorted by name; a sibling with the same prefix doesn't count")
        XCTAssertEqual(h.first?.files, ["/Users/me/Docs", "/Users/me/Docs/a.txt"])
        XCTAssertTrue(h[1].isSystem)
        XCTAssertEqual(FileLocks.header([]), "No files selected")
        XCTAssertEqual(FileLocks.header(["/a/b.txt", "/c", "/d"]), "b.txt; +2")
        XCTAssertTrue(FileLocks.asksBeforeEnding(owner: 501, me: 501, skipOwn: false))
        XCTAssertFalse(FileLocks.asksBeforeEnding(owner: 501, me: 501, skipOwn: true))
        XCTAssertTrue(FileLocks.asksBeforeEnding(owner: 0, me: 501, skipOwn: true), "other owners always ask")
        XCTAssertTrue(FileLocks.asksBeforeEnding(owner: nil, me: 501, skipOwn: true), "unknown owners always ask")
        XCTAssertTrue(FileLocks.confirmation(h[1], me: 501).systemWarning)
        XCTAssertEqual(FileLocks.confirmation(h[0], me: 501).text, "Unsaved data in this process may be lost.")
    }

    func testLocksCLI() throws {
        XCTAssertTrue(try LocksCLI.parse(["a", "--help", "--bogus"]).help, "help anywhere wins")
        XCTAssertThrowsError(try LocksCLI.parse(["--bogus", "--timeout", "x"])) { XCTAssertTrue(($0 as! LocksCLI.Failure).message.contains("--bogus")) }
        XCTAssertThrowsError(try LocksCLI.parse(["--version", "a"]))
        XCTAssertTrue(try LocksCLI.parse(["--version"]).version)
        XCTAssertThrowsError(try LocksCLI.parse(["a", "--timeout"]))
        XCTAssertThrowsError(try LocksCLI.parse(["--json"]), "no paths")
        let r = try LocksCLI.parse(["--kill", "--wait", "--timeout", "-1", "--", "--odd-name"])
        XCTAssertFalse(r.kill, "--wait overrides --kill")
        XCTAssertNil(r.timeout, "a negative timeout waits forever")
        XCTAssertEqual(r.paths, ["--odd-name"])
        XCTAssertEqual(LocksCLI.table([]), "No processes found locking the file(s).")
        let json = LocksCLI.json([LockHolder(pid: 5, name: "x", user: "me", uid: 501, program: "/x", files: ["/f"])])
        XCTAssertTrue(json.contains("\"processes\"") && json.contains("\"pid\" : 5"))
    }

    func testEndpoints() throws {
        let t = EndpointTable()
        var a = Endpoint(proto: .tcp4, localAddress: "10.0.0.2", localPort: 50000, remoteAddress: "1.2.3.4", remotePort: 443, state: "Established", pid: 9, process: "Browser")
        let l = Endpoint(proto: .tcp6, localAddress: "::", localPort: 22, remoteAddress: "", remotePort: 0, state: "Listen", pid: 1, process: "sshd")
        t.update([a, l])
        XCTAssertTrue(t.changes.isEmpty)
        a.state = "Close Wait"
        let u = Endpoint(proto: .udp4, localAddress: "0.0.0.0", localPort: 5353, remoteAddress: "", remotePort: 0, state: "", pid: 2, process: "mDNSResponder")
        t.update([a, u])
        XCTAssertEqual(t.changes[a.id], .changed)
        XCTAssertEqual(t.changes[u.id], .new)
        XCTAssertEqual(t.changes[l.id], .removed)
        var f = EndpointFilter(); f.showUnconnected = false
        XCTAssertEqual(t.rows(f).map(\.0.process), ["Browser"])
        f = EndpointFilter(); f.protocols = [.udp4]
        XCTAssertEqual(t.rows(f).map(\.0.process), ["mDNSResponder"])
        XCTAssertEqual(Endpoint.tcpState(4), "Established")
        let r = try ConnectionsCLI.parse(["--established", "-n", "--process", "Browser"])
        XCTAssertEqual(ConnectionsCLI.select([a, l], r).count, 0, "Close Wait isn't established")
        XCTAssertEqual(NettopParse.perProcess("time,,bytes_in,bytes_out,\nSafari.123,10,20,\nSafari.123,5,5,\nbad line\n")[123]?.bytesIn, 15)
    }

    func testLaunchPlistAndCompare() throws {
        let plist: [String: Any] = ["Label": "com.example.sync", "ProgramArguments": ["/opt/sync/bin/sync", "--quiet"], "RunAtLoad": true, "StartCalendarInterval": ["Hour": 9, "Minute": 30, "Weekday": 1]]
        let d = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let item = LaunchParse.plist(d, path: "/Users/me/Library/LaunchAgents/com.example.sync.plist", category: .userAgents, disabledLabels: ["com.example.sync"], programExists: { _ in false })
        XCTAssertEqual(item.label, "com.example.sync")
        XCTAssertEqual(item.program, "/opt/sync/bin/sync")
        XCTAssertEqual(item.arguments, ["--quiet"])
        XCTAssertTrue(item.programMissing && item.disabled)
        XCTAssertEqual(item.schedule, "At load, Mondays at 9:30")
        var changed = item; changed.program = "/opt/sync/bin/sync2"
        var added = LaunchItem(id: "x", category: .daemons, name: "x", path: "/x")
        added.label = "x"
        let diffs = LaunchCompare.compare(saved: [item], current: [changed, added])
        XCTAssertEqual(Set(diffs.map(\.change)), [.added, .changed])
        XCTAssertEqual(diffs.first { $0.change == .changed }?.reasons, ["command"])
        XCTAssertTrue(LaunchCompare.compare(saved: [item], current: [item]).isEmpty)
        let saved = try LaunchCompare.decode(LaunchCompare.encode([item], date: Date(timeIntervalSince1970: 0)))
        XCTAssertEqual(saved.items, [item])
        XCTAssertTrue(LaunchCompare.fileName(Date(timeIntervalSince1970: 864_000)).hasPrefix("Launch Items 1970-01-"))
        XCTAssertEqual(LaunchParse.disabledLabels("disabled services = {\n\t\"com.a\" => disabled\n\t\"com.b\" => enabled\n}"), ["com.a"])
    }

    func testCronBackgroundItemsAndView() {
        let cron = LaunchParse.crontab("# comment\nMAILTO=me\n*/5 * * * * /usr/local/bin/tick --fast\n@reboot /bin/start\n", owner: "me")
        XCTAssertEqual(cron.map(\.program), ["/usr/local/bin/tick", "/bin/start"])
        XCTAssertEqual(cron.first?.command, "*/5 * * * *")
        let btm = LaunchParse.backgroundItems(" #1:\n Name: Helper\n Developer Name: Example Ltd\n Team Identifier: ABCDE12345\n URL: file:///Applications/Helper.app/\n Identifier: com.example.helper\n Disposition: [enabled, allowed, visible, notified] (0xb)\n #2:\n Name: (null)\n")
        XCTAssertEqual(btm.count, 1)
        XCTAssertEqual(btm.first?.path, "/Applications/Helper.app/")
        XCTAssertEqual(btm.first?.disabled, false)
        var apple = LaunchItem(id: "a", category: .daemons, name: "com.apple.x", path: "/System/Library/LaunchDaemons/com.apple.x.plist")
        apple.label = "com.apple.x"
        let v = LaunchView()
        XCTAssertFalse(v.shows(apple), "Apple's items are hidden by default")
        XCTAssertEqual(v.foundLine([apple] + cron), "Found 2 items (1 hidden by the view settings)")
        let csv = LaunchItemsReport.render(cron, format: .csv)
        XCTAssertTrue(csv.hasPrefix("Category,Name,") && csv.contains("tick"))
        XCTAssertTrue(LaunchItemsReport.render(cron, format: .xml).contains("<launchItems>"))
        XCTAssertEqual(LaunchCategory.from(letters: "ud"), [.userAgents, .daemons])
    }

    func testTaskEditorAndPhrases() throws {
        var t = LaunchTask()
        XCTAssertEqual(Set(t.problems()), [.noLabel, .nothingToRun, .neverRuns])
        t.label = "local.backup"; t.target = "/usr/bin/rsync -a \"/Users/me/My Docs\" /Volumes/B"; t.interval = 3600
        XCTAssertTrue(t.problems().isEmpty)
        let back = LaunchTask.read(t.plistData())
        XCTAssertEqual(back?.interval, 3600)
        XCTAssertEqual(LaunchTask.words(t.target), ["/usr/bin/rsync", "-a", "/Users/me/My Docs", "/Volumes/B"])
        XCTAssertTrue(LaunchTask.looksTooComplex("ls | grep x > out.txt"))
        XCTAssertFalse(LaunchTask.looksTooComplex("/usr/bin/say hello"))
        var r = t; r.relaunchOnCrash = true; r.extra["Nice"] = .int(5)
        let p = r.plist()
        XCTAssertEqual((p["KeepAlive"] as? [String: Bool])?["SuccessfulExit"], false)
        XCTAssertEqual(LaunchTask.read(r.plistData())?.extra["Nice"], .int(5), "unknown keys survive a round trip")
        let name = LaunchTask.revisionName("local.backup", date: Date(timeIntervalSince1970: 0))
        XCTAssertNotNil(LaunchTask.revisionDate(name, label: "local.backup"))

        let a = try XCTUnwrap(TaskPhrase.parse("Run ~/bin/backup.sh every day at 9:30"))
        XCTAssertEqual(a.calendar, [["Hour": 9, "Minute": 30]])
        XCTAssertEqual(a.target, "~/bin/backup.sh")
        XCTAssertEqual(a.label, "local.task.backup")
        let b = try XCTUnwrap(TaskPhrase.parse("open Notes at login"))
        XCTAssertTrue(b.runAtLoad && b.what == .app && b.target == "/Applications/Notes.app")
        XCTAssertEqual(TaskPhrase.parse("say hi every 15 minutes")?.interval, 900)
        XCTAssertEqual(TaskPhrase.parse("say hi every monday at 2pm")?.calendar, [["Weekday": 1, "Hour": 14, "Minute": 0]])
        XCTAssertNil(TaskPhrase.parse("just some words"), "no time, no task")
        let sf = TaskSmartFolder(name: "Off", match: .all, rules: [.init(kind: .disabled)])
        var off = LaunchItem(id: "1", category: .userAgents, name: "a", path: "/a"); off.disabled = true
        XCTAssertTrue(sf.matches(off))
        XCTAssertFalse(TaskSmartFolder(name: "x", match: .none, rules: [.init(kind: .disabled)]).matches(off))
    }

    func testDriveAlarmsHistoryAndReport() {
        var d = DriveInfo(id: "disk0", model: "APPLE SSD"); d.serial = "ABC123"; d.smartStatus = "Verified"; d.isSSD = true
        let t = DriveThresholds.defaults(for: d)
        XCTAssertEqual(t.alarmTemperature, 60)
        var hdd = d; hdd.isSSD = false
        XCTAssertEqual(DriveThresholds.defaults(for: hdd).alarmTemperature, 50)
        XCTAssertNil(t.lifeCaution, "life control is off when the drive reports no life")
        XCTAssertEqual(DriveRules.health(d, thresholds: t), .good)
        let t0 = Date(timeIntervalSince1970: 0)
        let good = DriveReading(date: t0, health: .good, temperature: 40)
        let bad = DriveReading(date: t0.addingTimeInterval(60), health: .bad, temperature: 65)
        let alarms = DriveAlarms.check(d, now: bad, last: good, thresholds: t, lastTemperatureAlarm: nil, fahrenheit: false)
        XCTAssertEqual(alarms.map(\.kind), [.healthWorse, .temperature])
        XCTAssertTrue(alarms[0].text.contains("[Good] -> [Bad]"))
        XCTAssertTrue(DriveAlarms.check(d, now: bad, last: bad, thresholds: t, lastTemperatureAlarm: t0.addingTimeInterval(30), fahrenheit: false).isEmpty, "temperature at most once an hour")
        XCTAssertEqual(DriveAlarms.check(d, now: good, last: bad, thresholds: t, lastTemperatureAlarm: nil, fahrenheit: false).map(\.kind), [.healthBetter])
        var h = DriveHistory()
        XCTAssertTrue(h.add(good))
        XCTAssertFalse(h.add(DriveReading(date: t0.addingTimeInterval(100), health: .good, temperature: 41)), "too soon")
        XCTAssertFalse(h.add(DriveReading(date: t0.addingTimeInterval(200), health: .good, temperature: 40)), "unchanged")
        XCTAssertTrue(h.add(DriveReading(date: t0.addingTimeInterval(300), health: .good, temperature: 45)))
        let report = DriveReport.text([d], thresholds: { DriveThresholds.defaults(for: $0) }, hideSerial: true, fahrenheit: false, app: "T", version: "1", os: "macOS", date: t0)
        XCTAssertTrue(report.contains("******") && !report.contains("ABC123"), "the serial is masked")
        let info: [String: Any] = ["DeviceIdentifier": "disk4", "MediaName": "USB Stick", "SolidState": false, "Internal": false, "BusProtocol": "USB", "TotalSize": 32_000_000_000, "SMARTStatus": "Not Supported"]
        let p = DriveParse.diskutilInfo(try! PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0))
        XCTAssertEqual(p?.interface, "USB")
        XCTAssertEqual(p?.hasSMART, false)
        var list = [d]
        let json = #"{"SPNVMeDataType":[{"_items":[{"bsd_name":"disk0","device_serial":"S1","device_revision":"F1","spnvme_trim_support":"Yes","spnvme_linkspeed":"8.0 GT/s"}]}]}"#
        DriveParse.profiler(Data(json.utf8), into: &list)
        XCTAssertEqual(list[0].firmware, "F1")
        XCTAssertEqual(list[0].trim, true)
        XCTAssertEqual(DriveParse.temperature(for: d, sensors: [SensorReading(id: "n", name: "NAND CH0 temp", kind: .temperature, value: 38)]), 38)
    }

    func testAlertEngine() {
        let e = AlertEngine()
        let rule = AlertRule(metric: .cpu, comparison: .above, value: 80, seconds: 0)
        let t0 = Date(timeIntervalSince1970: 0)
        XCTAssertTrue(e.feed(rule, value: 90, at: t0).isEmpty, "one reading is not enough")
        XCTAssertEqual(e.feed(rule, value: 95, at: t0.addingTimeInterval(1)).count, 1)
        XCTAssertTrue(e.feed(rule, value: 99, at: t0.addingTimeInterval(2)).isEmpty, "once per episode")
        XCTAssertEqual(e.feed(rule, value: 10, at: t0.addingTimeInterval(3)), [.withdraw(id: rule.id)])
        var slow = AlertRule(metric: .memoryPressure, comparison: .above, value: 50, seconds: 10)
        slow.keepAfterRecovery = true
        XCTAssertTrue(e.feed(slow, value: 60, at: t0).isEmpty)
        XCTAssertTrue(e.feed(slow, value: 60, at: t0.addingTimeInterval(5)).isEmpty, "must hold for the chosen seconds")
        XCTAssertEqual(e.feed(slow, value: 60, at: t0.addingTimeInterval(11)).count, 1)
        XCTAssertTrue(e.feed(slow, value: 10, at: t0.addingTimeInterval(12)).isEmpty, "kept after recovery")
        var low = AlertRule(metric: .battery, comparison: .below, value: 20); low.charging = .whileDraining
        XCTAssertTrue(e.feed(low, value: 10, charging: true, at: t0).isEmpty && e.feed(low, value: 10, charging: true, at: t0.addingTimeInterval(1)).isEmpty, "low battery never while charging")
        _ = e.feed(low, value: 10, charging: false, at: t0.addingTimeInterval(2))
        XCTAssertEqual(e.feed(low, value: 10, charging: false, at: t0.addingTimeInterval(3)).count, 1)
        XCTAssertEqual(e.feed(low, value: 10, charging: true, at: t0.addingTimeInterval(4)), [.withdraw(id: low.id)], "withdrawn when charging starts")
        XCTAssertEqual(e.withdrawAll().count, 1, "the kept memory alert is withdrawn at quit")
        var pw = PowerWatch()
        var b = BatteryReading(); b.present = true; b.onAC = false
        XCTAssertTrue(pw.feed(b).isEmpty, "the first reading is the baseline")
        b.onAC = true
        XCTAssertEqual(pw.feed(b), ["Charger connected"])
    }

    func testReadingsTemplateAndHistory() {
        let l = CPUTicks.load(CPUTicks(user: 100, system: 50, idle: 850), CPUTicks(user: 130, system: 60, idle: 910))
        XCTAssertEqual(l.user, 30, accuracy: 0.01); XCTAssertEqual(l.total, 40, accuracy: 0.01)
        XCTAssertEqual(CounterRate.perSecond(UInt64(UInt32.max) - 9, 10, seconds: 1, bits: 32), 20)
        XCTAssertEqual(MenuTemplate.render("$mem.used/$mem.total ($pressure.value)", values: ["$mem.used": "8 GB", "$mem.total": "16 GB", "$pressure.value": "Normal", "$mem": "X"]), "8 GB/16 GB (Normal)")
        var h = History(capacity: 4)
        for i in 1...6 { h.add(Double(i), note: "p\(i)") }
        XCTAssertEqual(h.values, [3, 4, 5, 6])
        XCTAssertEqual(h.point(at: 1)?.note, "p6")
        var m = MemoryReading(); m.total = 100; m.app = 30; m.wired = 10; m.compressed = 10; m.pressureLevel = 4
        XCTAssertEqual(m.pressurePercent, 90)
        XCTAssertEqual(HealthScore.level(batteryCondition: "Normal", batteryCapacity: 75, drives: [.good]), .fair)
        XCTAssertEqual(HealthScore.level(batteryCondition: nil, batteryCapacity: nil, drives: [.bad]), .critical)
        var layout = SensorLayout()
        let s = [SensorReading(id: "a", name: "CPU die", kind: .temperature, value: 50), SensorReading(id: "b", name: "GPU", kind: .temperature, value: 40)]
        layout.names["a"] = "Processor"; layout.hidden = ["b"]
        XCTAssertEqual(layout.apply(s).map(\.name), ["Processor"])
        layout.hidden = []; layout.move("b", by: -1, in: s)
        XCTAssertEqual(layout.apply(s).map(\.id), ["b", "a"])
        XCTAssertTrue(SensorLog.header(s).hasPrefix("Time,"))
    }

    func testUSB() throws {
        var d = USBDevice(key: USBDevice.makeKey(vendor: 0x05ac, product: 0x12a8, serial: "", location: 0x1420_0000), name: "Stick")
        d.vendorID = 0x05ac; d.productID = 0x12a8; d.deviceClass = 0; d.interfaceClasses = [8]; d.locationID = 0x1420_0000; d.volumes = ["/Volumes/STICK"]
        XCTAssertEqual(d.typeTitle, "Mass storage")
        XCTAssertEqual(d.locationText, "Bus 20, port 2")
        XCTAssertEqual(d.driveColumn, "STICK")
        let t0 = Date(timeIntervalSince1970: 0)
        let first = USBHistory.merge(current: [d], known: [], now: t0, firstRun: true)
        XCTAssertTrue(first.change.connected.isEmpty, "the first run reports no changes")
        let gone = USBHistory.merge(current: [], known: first.list, now: t0.addingTimeInterval(5), firstRun: false)
        XCTAssertEqual(gone.change.disconnected.count, 1)
        XCTAssertEqual(gone.list.first?.connected, false)
        XCTAssertEqual(gone.list.first?.firstSeen, t0, "devices seen before stay listed")
        let back = USBHistory.merge(current: [d], known: gone.list, now: t0.addingTimeInterval(9), firstRun: false)
        XCTAssertEqual(back.change.connected.count, 1)
        let ids = USBIDs.parse("# list\n05ac  Apple, Inc.\n\t12a8  iPhone\n\t\t01  iface\nC 00  class\n")
        XCTAssertEqual(ids.vendor(0x05ac), "Apple, Inc.")
        XCTAssertEqual(ids.product(0x05ac, 0x12a8), "iPhone")
        XCTAssertEqual(USBSerial.decode("3132333435"), "12345")
        XCTAssertEqual(USBSerial.decode("ZZ12"), "ZZ12")
        XCTAssertEqual(USBCommand.expand("echo %name% %vid%", d), "echo Stick 05ac")
        XCTAssertTrue(USBExport.render([d], columns: [.name, .vendorID], format: .csv).hasPrefix("Device,Vendor ID\nStick,05ac"))
        XCTAssertTrue(USBExport.render([d], columns: [.name], format: .htmlVertical).contains("<th align=\"left\">Device</th><td>Stick</td>"))
        var f = USBFilter(); f.showDisconnected = false
        XCTAssertFalse(f.passes(gone.list[0]))
        var sort = USBSort()
        sort.click(.name, adding: false)
        XCTAssertEqual(sort.keys, [.name])
        sort.click(.vendor, adding: true)
        XCTAssertEqual(sort.keys, [.name, .vendor])
        XCTAssertTrue(USBCLI.isConnected("05ac:12a8", in: back.list))
        XCTAssertEqual(try USBCLI.parse(["--csv", "--connected"]).format, .csv)
        XCTAssertEqual(SpeedResult(writeMBps: 30, readMBps: 90, writeSamples: [30, 10, 40]).warnings.count, 1)
    }

    func testHardwareTreeAndReports() {
        let json = #"{"SPHardwareDataType":[{"_name":"hardware_overview","machine_model":"Mac15,3","serial_number":"XYZ","chip_type":"Apple M3"}],"SPPowerDataType":[]}"#
        let tree = HardwareNode.tree(Data(json.utf8))
        XCTAssertEqual(tree.map(\.title), ["Computer"])
        // "hardware_overview" is no name people know: its rows are the section's rows (BUG 56, run 14).
        XCTAssertEqual(tree[0].children.first { $0.title == "Machine model" }?.value, "Mac15,3")
        let masked = HardwareNode.masked(tree)
        XCTAssertEqual(masked[0].children.first { $0.title == "Serial number" }?.value, "••••••••")
        var s = HardwareSummary(); s.serial = "XYZ"; s.modelName = "MacBook"; s.logicalCores = 8
        XCTAssertFalse(s.rows(hideSerial: true).contains { $0.1 == "XYZ" })
        let csv = HardwareReport.render(summary: s.rows(hideSerial: true), tree: masked, sensors: [], format: .csv, fahrenheit: false)
        XCTAssertTrue(csv.hasPrefix("Section,Item,Value") && csv.contains("\"Mac15,3\""))
        XCTAssertTrue(HardwareReport.render(summary: [], tree: tree, sensors: [], format: .html, fahrenheit: true).contains("<h2>Computer</h2>"))
    }

    func testSettingsDefaults() {
        let s = DiagSettings()
        XCTAssertFalse(s.locks.skipConfirmOwn, "ending your own processes asks by default")
        XCTAssertFalse(s.launch.virusTotal, "VirusTotal is off until the user adds a key")
        XCTAssertFalse(s.launch.changeWatcher)
        XCTAssertTrue(s.monitor.activeModules.isEmpty)
        XCTAssertEqual(s.processes.columns(for: .memory).first, .name)
        XCTAssertEqual(MonitorSettings.topCounts, [0, 3, 5, 8, 10, 15])
        XCTAssertTrue(s.alerts.allSatisfy { !$0.enabled }, "no alert is on until chosen")
        XCTAssertEqual(ToolCatalog.tool("system")?.isBuilt, true)
        XCTAssertEqual(ToolCatalog.tool("system")?.parts.first { $0.id == "monitor" }?.defaultOn, false)
        var st = DiagState(); st.logAlarm("x", at: Date())
        XCTAssertEqual(DiagState.decode(st.encoded()).alarmLog.count, 1)
    }

    func testAdminParsers() {
        let lsof = LsofParse.holdings("p777\ncsecretd\nu0\nLroot\nn/Volumes/Backup/a.txt\nnTCP 1.2.3.4:5\np12\ncFinder\nu501\nLtest\nn/Users/test/b.txt\n")
        XCTAssertEqual(lsof.map(\.pid), [777, 12])
        XCTAssertEqual(lsof.first?.name, "secretd")
        XCTAssertEqual(lsof.first?.uid, 0)
        XCTAssertEqual(lsof.first?.held.map(\.path), ["/Volumes/Backup/a.txt"], "sockets are not files")
        let ps = PsParse.snapshot("  300  2048  0:01.50\n  400  4096  1-00:00:01\nbad line\n")
        XCTAssertEqual(ps[300]?.resident, 2048 * 1024)
        XCTAssertEqual(ps[300]?.cpuSeconds ?? 0, 1.5, accuracy: 0.001)
        XCTAssertEqual(ps[400]?.cpuSeconds, 86401)
        XCTAssertEqual(PsParse.seconds("01:02:03"), 3723)
        XCTAssertEqual(ps.count, 2)
    }

    func testStringsExtract() {
        var d = Data([0, 1]); d.append(Data("hello world".utf8)); d.append(0); d.append(Data("short".utf8)); d.append(0xFF); d.append(Data("another\trun".utf8))
        XCTAssertEqual(StringsExtract.run(d), ["hello world", "another\trun"])
        XCTAssertEqual(StringsExtract.run(d, minimum: 5).count, 3)
        XCTAssertEqual(StringsExtract.run(d, minimum: 5, limit: 1), ["hello world"])
    }
}
