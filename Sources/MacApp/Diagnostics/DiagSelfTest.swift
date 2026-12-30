import AppKit
import ToolboxCore

/// System Diagnostics checks. Every process list, open file, connection, launch item root, drive, sensor and USB
/// device is a stub; signals, renices, launchctl, ejects, admin prompts and sounds are only recorded; launch items
/// live in scratch folders. `System.realDiagReads` proves nothing real was read.
extension SelfTest {
    static let diagStubPIDs: Set<Int32> = [1, 100, 200, 300, 400, 500, 600, 777]

    /// Stub processes, files, endpoints, drives, sensors and devices (shared with the snapshots).
    static func installDiagStubs(_ root: URL) {
        let me = getuid()
        let user = NSUserName()
        func p(_ pid: Int32, _ ppid: Int32, _ name: String, uid: UInt32, user: String, app: Bool = false, cpu: Double? = 10, mem: Int64? = 200_000_000, path: String = "") -> ProcEntry {
            var e = ProcEntry(pid: pid, ppid: ppid, name: name, path: path.isEmpty ? "/Applications/\(name).app/Contents/MacOS/\(name)" : path, uid: uid, user: user)
            e.isApp = app; e.cpuSeconds = cpu; e.footprint = mem; e.resident = mem; e.threads = cpu == nil ? nil : 8
            e.diskRead = cpu == nil ? nil : 1_000_000; e.diskWrite = cpu == nil ? nil : 500_000; e.energyNJ = cpu == nil ? nil : 1e9; e.wakeups = cpu == nil ? nil : 10
            e.start = Date(timeIntervalSince1970: 1_800_000_000); e.state = .sleeping; e.arch = "Apple"
            return e
        }
        System.stubProcesses = [
            p(1, 0, "launchd", uid: 0, user: "root", cpu: nil, mem: nil, path: "/sbin/launchd"),
            p(100, 1, "Finder", uid: me, user: user, app: true),
            p(200, 100, "Finder Helper", uid: me, user: user, cpu: 2, mem: 30_000_000, path: "/Applications/Finder.app/Contents/Helpers/Finder Helper"),
            p(300, 1, "backupd", uid: 0, user: "root", cpu: nil, mem: nil, path: "/usr/libexec/backupd"),
            p(400, 1, "GuestApp", uid: 502, user: "guest", cpu: nil, mem: nil),
            p(500, 1, "Notes", uid: me, user: user, app: true, cpu: 4, mem: 120_000_000),
        ]
        let docs = root.appendingPathComponent("Docs")
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: docs.appendingPathComponent("report.txt").path, contents: Data("x".utf8))
        System.stubHoldings = [100: [HeldFile(.open, docs.appendingPathComponent("report.txt").path), HeldFile(.open, "/elsewhere/other.txt")],
                               300: [HeldFile(.folder, docs.path)], 500: [HeldFile(.library, "/usr/lib/libz.dylib")]]
        System.stubRefusedPIDs = [400]
        System.stubOpenFDs = [100: [OpenFD(fd: 3, type: L("File"), name: docs.appendingPathComponent("report.txt").path), OpenFD(fd: 4, type: L("Socket"), name: "TCP 192.168.1.5:50000 → 17.1.1.1:443"), OpenFD(fd: 5, type: L("Pipe"), name: "")]]
        System.stubLibraries = [100: [MappedFile(path: "/usr/lib/libSystem.B.dylib", address: 0x1000, size: 4096), MappedFile(path: "/System/Library/Frameworks/AppKit.framework/AppKit", address: 0x2000, size: 8192)]]
        System.stubThreads = [100: [ThreadRow(id: 11, cpu: 3, state: L("Running"), priority: 31, name: "main", cpuSeconds: 12), ThreadRow(id: 12, cpu: 0, state: L("Waiting"), priority: 31, name: "com.apple.io", cpuSeconds: 1)]]
        System.stubEnvironment = [100: (["/Applications/Finder.app/Contents/MacOS/Finder", "-psn"], ["HOME=/Users/test", "LANG=en_GB.UTF-8"])]
        System.stubEndpoints = [
            Endpoint(proto: .tcp4, localAddress: "192.168.1.5", localPort: 50000, remoteAddress: "17.1.1.1", remotePort: 443, state: "Established", pid: 100, process: "Finder"),
            Endpoint(proto: .tcp6, localAddress: "*", localPort: 7000, remoteAddress: "*", remotePort: 0, state: "Listen", pid: 500, process: "Notes"),
            Endpoint(proto: .udp4, localAddress: "0.0.0.0", localPort: 5353, remoteAddress: "", remotePort: 0, state: "", pid: 300, process: "backupd"),
        ]
        System.stubDNS = ["17.1.1.1": "example.apple.test"]
        var ssd = DriveInfo(id: "disk0", model: "APPLE SSD AP1024Z")
        ssd.serial = "0BA1234567890"; ssd.firmware = "1001.1"; ssd.interface = "Apple Fabric"; ssd.capacity = 1_000_555_581_440; ssd.smartStatus = "Verified"; ssd.trim = true
        ssd.volumes = [DriveVolume(name: "Macintosh HD", mountPoint: "/", device: "disk3s1", total: 994_000_000_000, free: 400_000_000_000)]; ssd.temperature = 41
        var hdd = DriveInfo(id: "disk4", model: "WD Elements 2TB")
        hdd.serial = "WX12A3456789"; hdd.isSSD = false; hdd.isInternal = false; hdd.isRemovable = true; hdd.interface = "USB"; hdd.capacity = 2_000_398_934_016; hdd.smartStatus = "Verified"
        hdd.volumes = [DriveVolume(name: "Backup", mountPoint: "/Volumes/Backup", device: "disk4s2", total: 2_000_000_000_000, free: 900_000_000_000)]; hdd.temperature = 38
        System.stubDrives = [ssd, hdd]
        System.stubNVMe = ["disk0": (FakeNVMe.log(tempC: 41), FakeNVMe.identify(model: "APPLE SSD AP1024Z", serial: "0BA1234567890", firmware: "1001.1"))]
        System.stubSensors = [
            SensorReading(id: "t.cpu1", name: "CPU performance core 1", kind: .temperature, value: 52, group: "CPU"),
            SensorReading(id: "t.gpu", name: "GPU", kind: .temperature, value: 47, group: "GPU"),
            SensorReading(id: "t.ssd", name: "NAND CH0 temp", kind: .temperature, value: 41, group: "SSD"),
            SensorReading(id: "smc.fan0", name: "Fan 1", kind: .fan, value: 1300, group: "Fans"),
            SensorReading(id: "b.v", name: "Battery voltage", kind: .voltage, value: 12.6, group: "Battery"),
        ]
        var bat = BatteryReading(); bat.present = true; bat.level = 76; bat.onAC = false; bat.state = .draining; bat.minutesToEmpty = 312; bat.cycles = 123; bat.condition = "Normal"; bat.maxCapacityPercent = 92; bat.voltage = 12.6; bat.amperage = -0.8
        System.stubBattery = bat
        var stick = USBDevice(key: USBDevice.makeKey(vendor: 0x0781, product: 0x5583, serial: "4C530001", location: 0x01100000), name: "Ultra Fit")
        stick.vendorName = "SanDisk"; stick.vendorID = 0x0781; stick.productID = 0x5583; stick.serial = "4C530001"; stick.deviceClass = 0; stick.interfaceClasses = [8]; stick.speed = "5 Gb/s"; stick.volumes = ["/Volumes/STICK"]; stick.locationID = 0x01100000
        var kb = USBDevice(key: USBDevice.makeKey(vendor: 0x05AC, product: 0x024F, serial: "", location: 0x01200000), name: "Magic Keyboard")
        kb.vendorName = "Apple Inc."; kb.vendorID = 0x05AC; kb.productID = 0x024F; kb.interfaceClasses = [3]; kb.speed = "12 Mb/s"; kb.locationID = 0x01200000; kb.busPowerMA = 500
        System.stubUSB = [stick, kb]
        var hw = HardwareSummary()
        hw.modelName = "MacBook Pro"; hw.modelIdentifier = "Mac15,3"; hw.chip = "Apple M3"; hw.performanceCores = 4; hw.efficiencyCores = 4; hw.logicalCores = 8; hw.gpuCores = 10
        hw.memory = 16_000_000_000; hw.memoryType = "LPDDR5"; hw.serial = "C02ABC123XYZ"; hw.osVersion = "macOS 15.2"; hw.uptime = 93_784; hw.displays = ["Built-in Liquid Retina XDR"]; hw.storage = ["APPLE SSD AP1024Z (1 TB)"]
        System.stubHardware = hw
        System.stubHardwareJSON = Data(#"{"SPHardwareDataType":[{"_name":"Hardware Overview","machine_model":"Mac15,3","chip_type":"Apple M3","serial_number":"C02ABC123XYZ"}],"SPUSBDataType":[{"_name":"USB 3.1 Bus","_items":[{"_name":"Ultra Fit","manufacturer":"SanDisk"}]}]}"#.utf8)
        System.stubCores = (0..<8).map { (i: Int) -> CPULoad in let u = Double(10 + i * 3); return CPULoad(user: u, system: 5, idle: 85 - u + 10) }
        System.stubSigner = SignInfo(kind: .developerID, teamID: "TEST123456", signer: "Example Developer", notarized: true)
        System.stubCron = "# my jobs\nMAILTO=\"\"\n0 9 * * * /usr/bin/true --daily\n@reboot /usr/local/bin/start-thing\n"
        System.stubDisabledLabels = "disabled services = {\n\t\"com.vendor.helper\" => disabled\n}\n"
        System.stubProcessWindows = [(100, "Finder", "Documents"), (500, "Notes", "Shopping")]
        System.stubLaunchStatus = ["com.example.agent": "Running (PID 900)"]
        System.stubVolumeSpace = (500_000_000_000, 120_000_000_000)
        makeLaunchFixtures(System.scratchRoot ?? root)
    }

    /// Launch agents and daemons in the scratch roots (LaunchHome = ~, LaunchSystem = /).
    static func makeLaunchFixtures(_ root: URL) {
        let fm = FileManager.default
        func plist(_ folder: String, _ name: String, _ d: [String: Any]) {
            let u = root.appendingPathComponent(folder).appendingPathComponent(name)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? PropertyListSerialization.data(fromPropertyList: d, format: .xml, options: 0) { fm.createFile(atPath: u.path, contents: data) }
        }
        plist("LaunchHome/Library/LaunchAgents", "com.example.agent.plist", ["Label": "com.example.agent", "ProgramArguments": ["/Applications/Finder.app/Contents/MacOS/Finder", "--sync"], "RunAtLoad": true])
        plist("LaunchHome/Library/LaunchAgents", "com.example.broken.plist", ["Label": "com.example.broken", "Program": "/usr/local/bin/missing-tool", "StartInterval": 3600])
        plist("LaunchSystem/Library/LaunchAgents", "com.vendor.helper.plist", ["Label": "com.vendor.helper", "ProgramArguments": ["/Library/Vendor/helper"], "KeepAlive": true,
                                                                               "EnvironmentVariables": ["DYLD_INSERT_LIBRARIES": "/Library/Vendor/hook.dylib"]])
        plist("LaunchSystem/Library/LaunchDaemons", "com.vendor.daemon.plist", ["Label": "com.vendor.daemon", "ProgramArguments": ["/Library/Vendor/daemon"], "StartCalendarInterval": ["Hour": 3, "Minute": 15]])
        plist("LaunchSystem/System/Library/LaunchDaemons", "com.apple.example.plist", ["Label": "com.apple.example", "ProgramArguments": ["/usr/libexec/example"], "RunAtLoad": true])
        let li = root.appendingPathComponent("LaunchSystem/Applications/Sync.app/Contents/Library/LoginItems/SyncHelper.app")
        try? fm.createDirectory(at: li, withIntermediateDirectories: true)
    }

    static func diagChecks(_ model: AppModel, _ c: AppController, _ tool: DiagTool, _ sc: Scratch) {
        System.resetRecorded()
        let root = sc.root.appendingPathComponent("Diag")
        installDiagStubs(root)
        let readsBefore = System.realDiagReads

        // The tool and its background parts: nothing runs until asked.
        check(ToolCatalog.tool("system")?.isBuilt == true, "diagnostics: built")
        let wasActive = tool.active
        if !tool.active { check(model.setEnabled("system", true) == nil, "diagnostics: switches on") }
        check(tool.active, "diagnostics: active")
        check(tool.partOn("processes") && tool.partOn("locks") && tool.partOn("launchitems") && tool.partOn("drives") && tool.partOn("usb") && !tool.partOn("monitor"),
              "diagnostics: the menu bar monitor is off by default, the other parts on")
        check(tool.readings.wants.isEmpty && !tool.readings.isRunning, "diagnostics: no readings run after switching on")
        check(!System.didRecord("status item") && !System.didRecord("usb watch") && !System.didRecord("watch launch folders"), "diagnostics: no menu bar item, USB watcher or launch watcher by default")
        check(tool.settings.alerts.allSatisfy { !$0.enabled }, "diagnostics: every alert is off by default")

        processChecks(tool, c, root)
        lockChecks(model, c, tool, root)
        connectionChecks(tool, c)
        launchChecks(tool, c, root)
        taskChecks(tool, c, root)
        driveChecks(tool, root)
        infoChecks(tool, c, root)
        usbChecks(tool, c, root)
        monitorChecks(model, tool)
        alertChecks(tool)
        diagCLIChecks(tool, root)
        diagFixupChecks(model, c, tool, root)
        diagRoundBChecks(model, c, tool, root)

        // Closing every window stops every reading; nothing real was read, no real process was signalled.
        tool.processes.stop(); tool.connections.stop(); tool.info.stop(); tool.locks.stop()
        tool.update { $0.monitor.modules = [:] }
        check(tool.readings.wants.subtracting(["alerts"]).isEmpty, "diagnostics: readings stop when the windows close")
        let signalled = System.recorded.filter { $0.hasPrefix("signal ") }.compactMap { Int32($0.split(separator: " ").last ?? "") }
        check(signalled.allSatisfy { diagStubPIDs.contains($0) }, "diagnostics: signals only ever went to stub processes")
        check(System.realDiagReads == readsBefore, "diagnostics: no real process, file, drive, sensor or USB list was read")
        System.stubAnswers = [:]
        System.stubSignalResult = 0
        System.stubAdminResult = .success("")
        System.stubEjectError = nil
        System.stubLivePIDs = nil
        if !wasActive { _ = model.setEnabled("system", false) }
    }

    static func processChecks(_ tool: DiagTool, _ c: AppController, _ root: URL) {
        let s = tool.processes
        System.resetRecorded()
        c.handleURL(URL(string: "\(AppInfo.scheme)://tool/system")!)
        check(c.windows.isVisible("diag-processes") && s.running, "processes: a link to the tool opens the process window and readings start")
        check(tool.readings.wants.contains("processes") && System.didRecord("read processes"), "processes: the process list and summary readings run while the window is open")
        check(s.rows.count == 6 && s.rows.allSatisfy { $0.mark == .none }, "processes: the first reading marks nothing new")
        // Second reading: CPU rates, a new process, an ended one.
        System.stubProcesses[1].cpuSeconds = 12
        System.stubProcesses.removeAll { $0.pid == 500 }
        var newer = ProcEntry(pid: 600, ppid: 100, name: "Finder Sync", path: "/Applications/Finder.app/Contents/PlugIns/Sync", uid: getuid(), user: NSUserName())
        newer.cpuSeconds = 0; newer.footprint = 1_000_000
        System.stubProcesses.append(newer)
        s.refresh()
        let finder = s.rows.first { $0.id == 100 }
        check((finder?.rates.cpu ?? 0) > 0, "processes: CPU use is worked out between readings")
        check(s.rows.first { $0.id == 600 }?.mark == .new && s.rows.first { $0.id == 500 }?.mark == .exited, "processes: new processes are marked new, ended ones stay listed as exited")
        check(s.rows.first { $0.id == 300 }?.entry.footprint == nil, "processes: figures macOS refused stay blank")
        s.text = "find"
        check(!s.rows.isEmpty && s.rows.allSatisfy { $0.entry.name.lowercased().contains("find") || $0.entry.path.lowercased().contains("find") }, "processes: the filter box narrows by name and path")
        s.text = ""
        s.update { $0.filter = .mine }; s.rebuild()
        check(!s.rows.contains { $0.entry.uid == 0 || $0.entry.uid == 502 }, "processes: My processes leaves out root and other users")
        s.update { $0.filter = .all; $0.tree = true }; s.rebuild()
        check(s.rows.first { $0.id == 200 }?.depth == 2 && s.rows.first { $0.id == 100 }?.hasChildren == true, "processes: tree view nests children under parents")
        s.toggle(s.rows.firstIndex { $0.id == 100 } ?? 0)
        check(!s.rows.contains { $0.id == 200 }, "processes: collapsing a branch hides its children")
        s.collapsed = []
        s.update { $0.tree = false }
        s.sort(by: "name")
        check(s.query.sort == .name && s.query.ascending && s.rows.first?.entry.name == "backupd", "processes: a column click sorts by it (names A to Z)")
        s.sort(by: "name")
        check(!s.query.ascending, "processes: a second click reverses")
        s.setTab(.memory)
        check(s.columns == ProcTab.memory.defaultColumns && s.query.sort == .memory, "processes: each tab has its own columns and sort")
        s.setTab(.network)
        check(System.didRecord("read processes"), "processes: the Network tab reads traffic per process")
        s.setTab(.cpu)

        // Lower pane: files, refused, libraries, threads, new rows marked.
        s.selection = ["100"]
        s.setLower(.files)
        if case .files(let l) = s.lower { check(l.count == 3, "processes: the lower pane lists open files") } else { check(false, "processes: the lower pane lists open files") }
        System.stubOpenFDs[100]?.append(OpenFD(fd: 6, type: L("File"), name: "/tmp/new.txt"))
        s.loadLower(keepMarks: true)
        check(s.lowerNew.contains("6|/tmp/new.txt"), "processes: new lower-pane rows are marked")
        s.selection = ["400"]
        if case .refused = s.lower { check(true, "processes: macOS refusing is shown apart from empty") } else { check(false, "processes: macOS refusing is shown apart from empty") }
        s.selection = ["100"]
        s.setLower(.libraries)
        if case .libraries(let l) = s.lower { check(l.count == 2, "processes: the lower pane lists libraries") } else { check(false, "processes: the lower pane lists libraries") }
        s.setLower(.threads)
        if case .threads(let l) = s.lower { check(l.count == 2, "processes: the lower pane lists threads") } else { check(false, "processes: the lower pane lists threads") }
        s.setLower(.none)

        // Ending: asks, normal quit first, Force Quit offered only when it doesn't quit.
        System.resetRecorded()
        System.stubAnswers["diag.force"] = 1
        s.end([100])
        check(System.didRecord("ask diag.end") && System.didRecord("quit app 100") && !System.didRecord("signal 9"), "processes: Quit asks, then asks the app to quit the normal way")
        check(System.didRecord("ask diag.force"), "processes: still running a moment later, Force Quit is offered (not done)")
        System.resetRecorded()
        System.stubAnswers["diag.force"] = 0
        s.end([200])
        check(System.didRecord("signal 15 200") && System.didRecord("signal 9 200"), "processes: a helper gets the normal end signal first, then Force Quit when chosen")
        System.resetRecorded()
        s.update { $0.confirmQuit = false }
        System.stubLivePIDs = []
        s.end([200])
        check(!System.didRecord("ask diag.end") && System.didRecord("signal 15 200") && !System.didRecord("ask diag.force"), "processes: with asking off, Quit goes straight to the normal end signal")
        s.update { $0.confirmQuit = true }
        System.resetRecorded()
        s.end([200], force: true)
        check(System.didRecord("ask diag.end") && System.didRecord("signal 9 200"), "processes: Force Quit always asks")
        System.resetRecorded()
        s.end([getpid()]); s.end([1])
        check(!System.didRecord("signal"), "processes: the app itself, the kernel and launchd can't be ended")
        System.stubLivePIDs = nil
        System.resetRecorded()
        s.endTree(100)
        let childAt = System.recorded.firstIndex(of: "signal 15 200"), parentAt = System.recorded.firstIndex(of: "quit app 100")
        check(System.didRecord("ask diag.endtree") && childAt != nil && parentAt != nil && childAt! < parentAt!, "processes: End Process Tree asks and ends the children first")
        System.resetRecorded()
        s.suspend([100], true); s.suspend([100], false)
        check(System.didRecord("ask diag.suspend") && System.didRecord("signal \(SIGSTOP) 100") && System.didRecord("signal \(SIGCONT) 100"), "processes: suspend asks; resume doesn't")
        System.resetRecorded()
        s.setPriority(100, .belowNormal)
        check(System.didRecord("renice 5 100") && !System.didRecord("admin"), "processes: lowering a priority needs no password")
        s.setPriority(100, .high)
        check(System.didRecord("ask diag.priority-admin") && System.didRecord("admin /usr/bin/renice -10 -p 100"), "processes: raising a priority asks for the administrator password")
        System.resetRecorded()
        System.stubSignalResult = EPERM
        s.end([300], ask: false)
        check(s.message.contains("macOS doesn't let"), "processes: a refused end says why")
        System.stubSignalResult = 0
        System.resetRecorded()
        s.restart(100)
        check(System.didRecord("ask diag.restart") && System.didRecord("signal 15 100") && System.didRecord("start Finder"), "processes: Restart ends and starts it with the same command line")
        System.resetRecorded()
        if let hup = ProcSignal.all.first(where: { $0.number == SIGHUP }), let usr = ProcSignal.all.first(where: { $0.number == SIGUSR1 }) {
            s.send(hup, to: [100]); s.send(usr, to: [100])
            check(System.recorded.filter { $0.hasPrefix("ask diag.signal") }.count == 1 && System.didRecord("signal \(SIGUSR1) 100"), "processes: disruptive signals ask; others are sent")
        }
        System.stubAnswers["diag.session"] = 1
        s.session(.restart)
        check(System.didRecord("ask diag.session") && !System.didRecord("session restart"), "processes: Restart the Mac asks and Cancel keeps it running")
        System.stubAnswers["diag.session"] = 0
        System.stubChosenFiles = []
        System.stubSaveURL = root.appendingPathComponent("sample.txt")
        s.sample(100)
        check(FileManager.default.fileExists(atPath: root.appendingPathComponent("sample.txt").path), "processes: Sample Process saves a report where chosen")
        System.stubAdminResult = .success("  300  2048  0:01.50\n  400  4096  1-00:00:01\n")
        s.adminSnapshot()
        check(s.entry(300)?.resident == 2048 * 1024 && s.entry(400)?.cpuSeconds == 86401, "processes: one admin snapshot fills in figures macOS hid")
        System.stubAdminResult = .success("")
        System.stubSaveURL = root.appendingPathComponent("processes.csv")
        s.save()
        check((try? String(contentsOf: root.appendingPathComponent("processes.csv"), encoding: .utf8))?.contains("Finder") == true, "processes: the list saves as CSV")
        s.inspect(100)
        check(c.windows.isVisible("diag-inspector") && s.inspected == 100, "processes: double-click opens the process details")
        s.select(500)
        check(s.selection == ["500"], "processes: another window can select a process (connections, locks, window picker)")
        tool.openFileDetails("/usr/lib/libSystem.B.dylib")
        check(c.windows.isVisible("diag-file"), "processes: a library or open file opens its details")
        check(System.screenWindows().count == 2, "processes: Pick a Window's Process lists windows (stub)")
    }

    static func lockChecks(_ model: AppModel, _ c: AppController, _ tool: DiagTool, _ root: URL) {
        let s = tool.locks
        let docs = root.appendingPathComponent("Docs").path
        System.resetRecorded()
        tool.openLocks([])
        check(c.windows.isVisible("diag-locks") && s.holders.isEmpty && FileLocks.header(s.paths) == L("No files selected"), "locks: opened without a selection it says No files selected")
        tool.openLocks([docs])
        check(s.holders.map(\.pid) == [300, 100], "locks: a folder counts with everything inside; cards sorted by name")
        check(s.holders.first { $0.pid == 100 }?.files == [docs + "/report.txt"], "locks: Show files lists only the files inside the selection")
        check(s.refusedCount == 1, "locks: processes that couldn't be read are counted for the admin rescan hint")
        check(s.holders.first { $0.pid == 300 }?.isSystem == true, "locks: system accounts are flagged with a warning")
        System.resetRecorded()
        tool.update { $0.locks.skipConfirmOwn = false }
        if let own = s.holders.first(where: { $0.pid == 100 }) { s.end(own) }
        check(System.didRecord("ask diag.lock-end") && System.didRecord("signal 15 100"), "locks: End task asks for your own process by default")
        System.resetRecorded()
        tool.update { $0.locks.skipConfirmOwn = true }
        tool.openLocks([docs])
        if let own = s.holders.first(where: { $0.pid == 100 }) { s.end(own) }
        check(!System.didRecord("ask diag.lock-end") && System.didRecord("signal 15 100"), "locks: the skip setting is read at the press")
        System.resetRecorded()
        System.stubSignalResult = EPERM
        System.stubAdminResult = .failure(.init(message: "No", cancelled: true))
        if let sys = s.holders.first(where: { $0.pid == 300 }) { s.end(sys) }
        check(System.didRecord("ask diag.lock-end") && System.didRecord("admin /bin/kill -TERM 300"), "locks: other owners always ask, and need the administrator password")
        System.stubSignalResult = 0
        System.stubAdminResult = .success("p777\ncsecretd\nu0\nLroot\nn\(docs)/report.txt\n")
        s.rescanAsAdmin()
        check(s.asAdmin && s.holders.contains { $0.pid == 777 && $0.name == "secretd" }, "locks: Rescan as administrator adds every user's processes")
        System.stubAdminResult = .success("")
        System.stubLivePIDs = [100]
        s.dropExited()
        check(s.holders.map(\.pid) == [100], "locks: processes that end drop off the list")
        System.stubLivePIDs = nil
        tool.update { $0.locks.skipConfirmOwn = false }
        // A failed eject offers the window.
        System.resetRecorded()
        System.stubEjectError = "It's in use by another app."
        tool.eject("/Volumes/Backup")
        check(System.didRecord("ask diag.eject-failed") && s.paths == ["/Volumes/Backup"], "locks: a refused eject offers What's Using This for the disk")
        System.stubEjectError = nil
        // Finder's item.
        if let ft = model.module("filetools") as? FileToolsTool {
            check(ft.finderSpec().commands.contains { $0.id == "whosusing" && $0.placement != .hidden }, "locks: Finder's menu has What's Using This?")
            ft.perform(finder: FinderHandoff(action: "whosusing", target: "", paths: [docs]))
            check(s.paths == [docs], "locks: Finder's What's Using This? opens the window for that selection")
        }
    }

    static func connectionChecks(_ tool: DiagTool, _ c: AppController) {
        let s = tool.connections
        System.resetRecorded()
        tool.openConnections()
        check(c.windows.isVisible("diag-connections") && s.rows.count == 3, "connections: every endpoint is listed with its process")
        check(s.name("17.1.1.1") == "example.apple.test", "connections: remote addresses show host names")
        s.update { $0.resolveNames = false }
        check(s.name("17.1.1.1") == "17.1.1.1", "connections: or plain numbers")
        s.update { $0.resolveNames = true; $0.filter.protocols.remove(.udp4) }; s.rebuild()
        check(s.rows.count == 2, "connections: protocol switches hide UDP v4")
        s.update { $0.filter.showUnconnected = false }; s.rebuild()
        check(s.rows.count == 1 && s.rows.first?.0.isEstablished == true, "connections: listening and idle endpoints can be hidden")
        s.update { $0.filter = EndpointFilter() }
        System.stubEndpoints[0].state = "Close Wait"
        s.refresh()
        check(s.rows.first { $0.0.pid == 100 }?.1 == .changed, "connections: a changed state is marked")
        s.filterText = "notes"
        check(s.rows.count == 1, "connections: quick search by process")
        s.filterText = ""
        s.runWhois("17.1.1.1")
        check(System.didRecord("whois 17.1.1.1") && s.whois?.text == "stub whois", "connections: Whois for the remote address")
        s.whois = nil
        s.stop()
    }

    static func launchChecks(_ tool: DiagTool, _ c: AppController, _ root: URL) {
        let s = tool.launch
        System.scratchRoot = System.scratchRoot ?? root
        System.resetRecorded()
        System.stubAnswers["diag.watcher-optin"] = 1
        tool.openLaunchItems()
        check(System.didRecord("ask diag.watcher-optin") && tool.settings.launch.changeWatcherAsked && !tool.settings.launch.changeWatcher, "launch items: the change watcher is offered once (declined here)")
        check(!s.items.isEmpty && s.scannedAt != nil, "launch items: opening scans")
        let names = Set(s.items.map(\.label))
        check(names.isSuperset(of: ["com.example.agent", "com.example.broken", "com.vendor.helper", "com.vendor.daemon", "com.apple.example"]), "launch items: agents and daemons of every folder are found")
        check(s.items.first { $0.label == "com.example.broken" }?.programMissing == true, "launch items: a missing program is flagged")
        check(s.items.first { $0.label == "com.vendor.helper" }?.disabled == true, "launch items: launchd's disabled list is read")
        check(s.items.contains { $0.category == .libraryInserts }, "launch items: forced libraries are listed")
        check(s.items.filter { $0.category == .cronJobs }.count == 2, "launch items: cron jobs are read (comments and variables skipped)")
        check(s.items.contains { $0.category == .loginItems && $0.name == "SyncHelper" }, "launch items: login item helpers inside apps are found")
        check(s.items.first { $0.label == "com.example.agent" }?.hashes["SHA-256"] != nil && s.items.first { $0.label == "com.example.agent" }?.signature != nil, "launch items: signatures and hashes are read")
        check(!s.settings.view.items(s.items, in: .daemons).contains { $0.label == "com.apple.example" }, "launch items: Apple's items are hidden by default")
        check(s.settings.view.foundLine(s.items).contains("hidden"), "launch items: the found line says how many are hidden")
        check(s.programLabels()["/Applications/Finder.app/Contents/MacOS/Finder"] == "com.example.agent", "launch items: processes learn which agent started them")
        // Save and compare (no new scan).
        System.stubSaveURL = root.appendingPathComponent(LaunchCompare.fileName(Date()))
        s.saveScan()
        check(FileManager.default.fileExists(atPath: root.appendingPathComponent(LaunchCompare.fileName(Date())).path), "launch items: Save writes a dated scan")
        guard let broken = s.items.first(where: { $0.label == "com.example.broken" }) else { return }
        System.resetRecorded()
        s.delete(broken)
        check(System.didRecord("ask diag.launch-delete") && System.didRecord("launchctl bootout") && !FileManager.default.fileExists(atPath: broken.path), "launch items: delete asks, stops it and moves the file away")
        s.compare(with: root.appendingPathComponent(LaunchCompare.fileName(Date())))
        check(s.differences?.contains { $0.change == .removed && $0.item.label == "com.example.broken" } == true, "launch items: Compare shows what was removed since the saved scan")
        s.differences = nil
        s.undoDelete()
        check(FileManager.default.fileExists(atPath: broken.path), "launch items: Undo puts the file back")
        System.resetRecorded()
        if let agent = s.items.first(where: { $0.label == "com.example.agent" }) {
            s.setEnabled(agent, false)
            check(System.didRecord("launchctl disable gui/\(getuid())/com.example.agent") && s.items.first { $0.id == agent.id }?.disabled == true, "launch items: unticking disables without deleting")
            s.setEnabled(agent, true)
            check(System.didRecord("launchctl enable gui/\(getuid())/com.example.agent"), "launch items: ticking enables again")
        }
        if let daemon = s.items.first(where: { $0.label == "com.vendor.daemon" }) {
            System.resetRecorded()
            s.setEnabled(daemon, false)
            check(System.didRecord("admin /bin/launchctl") || System.didRecord("launchctl disable system/com.vendor.daemon"), "launch items: daemons change with the administrator password")
        }
        // Background items need the password and are asked for; only Yes with Remember is remembered.
        System.resetRecorded()
        System.stubAdminResult = .success("#1:\n Name: Dropbox\n Identifier: com.dropbox.helper\n URL: file:///Applications/Dropbox.app/\n Disposition: [enabled, allowed]\n Developer Name: Dropbox, Inc.\n Team Identifier: G7HH3F8CAK\n")
        s.scanWithBackgroundItems()
        check(System.didRecord("ask diag.elevated") && System.didRecord("admin /usr/bin/sfltool dumpbtm") && s.items.contains { $0.category == .backgroundItems && $0.name == "Dropbox" }, "launch items: background items come from one admin reading on request")
        check(tool.state.elevatedChoice == nil, "launch items: the choice isn't remembered without Remember")
        System.stubAdminResult = .success("")
        // VirusTotal: off by default; on, only with a key; never Apple items; stops at the rate limit.
        System.resetRecorded()
        s.checkVirusTotal()
        check(!System.didRecord("virustotal"), "launch items: VirusTotal is off by default")
        tool.update { $0.launch.virusTotal = true }
        System.stubKeychain["virustotal"] = "test-key"
        let firstHash = s.items.first { !$0.isApple && $0.hashes["SHA-256"] != nil }?.hashes["SHA-256"] ?? ""
        System.stubVirusTotal = [firstHash: "3/70"]
        s.checkVirusTotal()
        SelfTest.wait(10) { s.items.contains { $0.virusTotal != nil } && !s.vtState.contains("…") }
        check(s.items.contains { $0.flagged }, "launch items: a VirusTotal detection flags the item")
        check(!s.items.contains { $0.isApple && $0.virusTotal != nil }, "launch items: Apple's items are never sent")
        tool.update { $0.launch.virusTotal = false }
        System.stubKeychain = [:]
        s.update { $0.view.text = "vendor" }
        check(s.items.filter(s.settings.view.shows).allSatisfy { $0.name.contains("vendor") || $0.path.contains("vendor") || $0.label.contains("vendor") || $0.program.lowercased().contains("vendor") }, "launch items: the filter box narrows the list")
        s.update { $0.view.text = "" }
        tool.update { $0.launch.changeWatcher = true }
        check(System.didRecord("watch launch folders"), "launch items: the change watcher starts when switched on")
        tool.update { $0.launch.changeWatcher = false }
        let added = URL(fileURLWithPath: System.launchRoots.home).appendingPathComponent("Library/LaunchAgents/com.new.thing.plist")
        s.startWatcher()
        FileManager.default.createFile(atPath: added.path, contents: Data("<plist/>".utf8))
        System.resetRecorded()
        s.foldersChanged()
        check(System.didRecord("notify \(Lf(L("%@ noticed a change"), AppInfo.name))"), "launch items: an added agent is noticed")
        s.stopWatcher()
        try? FileManager.default.removeItem(at: added)
    }

    static func taskChecks(_ tool: DiagTool, _ c: AppController, _ root: URL) {
        System.resetRecorded()
        tool.openTaskEditor(nil)
        guard let t = tool.taskSession else { check(false, "tasks: the editor opens"); return }
        check(c.windows.isVisible("diag-task") && t.isNew, "tasks: New Task opens the editor")
        t.task.label = ""
        check(!t.save() && t.message == LaunchTask.Problem.noLabel.message, "tasks: saving without a name says what's missing")
        t.describe = "run /usr/bin/true every day at 9:00"
        t.applyDescription()
        check(t.task.calendar.first?["Hour"] == 9 && t.task.target.contains("/usr/bin/true"), "tasks: a plain sentence fills in the task")
        t.task.label = "com.test.job"
        check(t.save(), "tasks: the task saves")
        let file = URL(fileURLWithPath: System.launchRoots.home).appendingPathComponent("Library/LaunchAgents/com.test.job.plist")
        check(FileManager.default.fileExists(atPath: file.path) && System.didRecord("launchctl bootstrap gui/\(getuid())"), "tasks: Save writes the file and loads it")
        check(LaunchTask.read((try? Data(contentsOf: file)) ?? Data())?.label == "com.test.job", "tasks: the saved file reads back")
        t.task.runAtLoad = true
        check(t.dirty, "tasks: changes are tracked")
        System.resetRecorded()
        check(t.save(reload: false) && !System.didRecord("launchctl bootstrap"), "tasks: Save Only doesn't reload")
        check(!t.revisions.isEmpty, "tasks: earlier versions are kept as revisions")
        if let r = t.revisions.first { t.revert(to: r.name); check(!t.task.runAtLoad, "tasks: Revert To loads an earlier revision") }
        t.discard()
        check(!t.dirty, "tasks: Discard drops the changes")
        System.stubAnswers["diag.task-complex"] = 0
        t.task.target = "echo hello | wc -c"
        t.task.what = .command
        _ = t.save()
        check(System.didRecord("ask diag.task-complex") && t.task.what == .script && FileManager.default.fileExists(atPath: t.scriptURL.path), "tasks: a complex command is offered as a shell script")
        System.resetRecorded()
        t.test()
        check(System.didRecord("run now") && t.testOutput.contains("ok"), "tasks: Test runs it now and shows the output")
        t.loadLog()
        check(System.didRecord("log show"), "tasks: the task's log is read")
        t.refreshStatus()
        check(!t.status.isEmpty, "tasks: the status shows")
        t.newKey = "ThrottleInterval"; t.newValue = "30"
        t.addKey()
        check(t.task.extra["ThrottleInterval"] == .int(30), "tasks: any launchd key can be added")
        System.stubAnswers["diag.task-close"] = 2
        check(c.windows.shouldClose["diag-task"]?() == false, "tasks: closing with unsaved changes asks (Cancel keeps it open)")
        System.stubAnswers["diag.task-close"] = 1
        check(c.windows.shouldClose["diag-task"]?() == true, "tasks: Don't Save closes")
        System.stubAnswers = [:]
        try? FileManager.default.removeItem(at: file)
    }

    static func driveChecks(_ tool: DiagTool, _ root: URL) {
        let s = tool.drives
        System.resetRecorded()
        s.refresh()
        check(s.drives.count == 2 && s.health(s.drives[0]) == .good, "drives: drives are read with a health verdict")
        check(!System.didRecord("notify"), "drives: the first reading raises no alarm")
        System.stubDrives[0].temperature = 65
        s.refresh()
        check(System.didRecord("notify \(L("Drive health"))") && System.didRecord("alarm sound alert 80"), "drives: a temperature over the alarm (60 °C for SSDs) notifies with a sound")
        System.resetRecorded()
        s.refresh()
        check(!System.didRecord("notify"), "drives: the temperature alarm repeats at most hourly")
        System.stubDrives[1].smartStatus = "Failing"
        s.refresh()
        check(System.didRecord("notify") && tool.state.alarmLog.contains { $0.contains("got worse") }, "drives: health getting worse notifies and is logged")
        check((tool.state.driveHistory["disk0"]?.points.count ?? 0) == 1, "drives: history is written at most every 150 s")
        check(s.reportText.contains("*************") && !s.reportText.contains("0BA1234567890"), "drives: serial numbers are hidden by default")
        System.stubSaveURL = root.appendingPathComponent("drives.txt")
        MainActor.assumeIsolated { s.saveReport() }
        check(FileManager.default.fileExists(atPath: root.appendingPathComponent("drives.txt").path), "drives: the report saves")
        System.resetRecorded()
        s.deviceChanged()
        check(System.didRecord("drive rescan scheduled"), "drives: attaching or removing a disk schedules a rescan")
        s.update { $0.menuIcons = .first }
        check(System.didRecord("status item"), "drives: the startup drive can show in the menu bar")
        s.update { $0.menuIcons = .none }
        s.update { $0.sort = .volume }
        check(s.shown.first?.id == "disk0", "drives: internal drives come first in either sort")
        System.stubDrives[0].temperature = 41; System.stubDrives[1].smartStatus = "Verified"
    }

    static func infoChecks(_ tool: DiagTool, _ c: AppController, _ root: URL) {
        let s = tool.info
        System.resetRecorded()
        tool.openInfo()
        check(c.windows.isVisible("diag-info") && tool.readings.wants.contains("info"), "info: readings run while the window is open")
        check(s.summary.modelIdentifier == "Mac15,3", "info: the hardware summary is read")
        s.tab = .cpu
        tool.readings.sample()
        if let i = System.stubProcesses.firstIndex(where: { $0.pid == 100 }) { System.stubProcesses[i].cpuSeconds = (System.stubProcesses[i].cpuSeconds ?? 0) + 5 }
        tool.readings.sample()
        check(tool.readings.cpuHistory.values.count >= 1 && tool.readings.cores.count == 8, "info: CPU readings per core")
        check(tool.readings.cpuHistory.point(at: 1)?.note.contains("Finder") == true, "info: the CPU graph remembers the busiest process at each moment")
        s.tab = .summary
        check(!tool.readings.topProcessNote, "info: the busiest process is only read while the CPU graph shows")
        check(tool.readings.sensors.count == 5, "info: sensors are read")
        tool.update { $0.sensors.layout.hidden.insert("b.v"); $0.sensors.layout.names["t.gpu"] = "Graphics" }
        let shown = tool.settings.sensors.layout.apply(tool.readings.sensors)
        check(shown.count == 4 && shown.contains { $0.name == "Graphics" }, "info: sensors can be hidden and renamed")
        s.loadTree()
        check(!s.tree.isEmpty && !HardwareReport.render(summary: [], tree: s.shownTree, sensors: [], format: .text, fahrenheit: false).contains("C02ABC123XYZ"), "info: the hardware tree is read with the serial hidden")
        System.stubSaveURL = root.appendingPathComponent("report.html")
        MainActor.assumeIsolated { s.saveReport() }
        check((try? String(contentsOf: root.appendingPathComponent("report.html"), encoding: .utf8))?.contains("<") == true, "info: reports save as HTML (also text, CSV, XML)")
        tool.update { $0.sensors.logFile = root.appendingPathComponent("sensors.csv").path; $0.sensors.logOn = true }
        tool.readings.setWanted("sensorlog", true)
        let log = (try? String(contentsOf: root.appendingPathComponent("sensors.csv"), encoding: .utf8)) ?? ""
        check(log.hasPrefix("\"Time\"") || log.hasPrefix("Time"), "info: sensor values log to a CSV file")
        tool.readings.setWanted("sensorlog", false)
        tool.update { $0.sensors.logOn = false }
        s.stop()
        check(!tool.readings.wants.contains("info"), "info: closing the window stops its readings")
    }

    static func usbChecks(_ tool: DiagTool, _ c: AppController, _ root: URL) {
        let s = tool.usb
        System.resetRecorded()
        tool.openUSB()
        check(c.windows.isVisible("diag-usb") && tool.state.usbDevices.count == 2, "usb: devices connected now are listed")
        check(s.rows.first { $0.name == "Ultra Fit" }?.typeTitle == USBClass.title(8), "usb: the type comes from the USB class")
        tool.update { $0.usb.notifyConnect = true; $0.usb.notifyDisconnect = true; $0.usb.onDisconnect = "say %name%" }
        check(System.didRecord("usb watch"), "usb: plug actions start the attach/detach watcher")
        System.resetRecorded()
        let kb = System.stubUSB.removeLast()
        s.devicesChanged()
        check(System.didRecord("notify \(L("USB device disconnected"))") && System.didRecord("user command say Magic Keyboard"), "usb: unplugging notifies and runs the command with variables")
        check(tool.state.usbDevices.first { $0.name == "Magic Keyboard" }?.connected == false, "usb: devices seen before stay listed")
        System.stubUSB.append(kb)
        s.devicesChanged()
        check(System.didRecord("notify \(L("USB device connected"))"), "usb: plugging in notifies")
        tool.update { $0.usb.notifyConnect = false; $0.usb.notifyDisconnect = false; $0.usb.onDisconnect = "" }
        System.resetRecorded()
        s.disconnect(s.rows.filter { $0.name == "Ultra Fit" })
        check(System.didRecord("eject /Volumes/STICK"), "usb: Disconnect ejects the drive's volumes")
        s.disconnect(s.rows.filter { $0.name == "Magic Keyboard" })
        check(s.message.contains("Only drives"), "usb: other devices explain they're safe to unplug")
        System.stubAnswers["diag.usb-all"] = 1
        System.resetRecorded()
        s.disconnectAll()
        check(System.didRecord("ask diag.usb-all") && !System.didRecord("eject"), "usb: Disconnect All asks first")
        System.stubAnswers = [:]
        tool.update { $0.usb.filter.storageOnly = true }
        check(s.rows.count == 1, "usb: Storage only filter")
        tool.update { $0.usb.filter.storageOnly = false }
        System.stubSaveURL = root.appendingPathComponent("usb.html")
        s.save(selectedOnly: false)
        check((try? String(contentsOf: root.appendingPathComponent("usb.html"), encoding: .utf8))?.contains("Ultra Fit") == true, "usb: the list saves as HTML (and other formats)")
        s.speedVolume = root.path
        s.startSpeed()
        check(s.speedResult != nil && !FileManager.default.contentsOfDirectory(atPathOrEmpty: root.path).contains { $0.hasPrefix(".grabwell-speed") }, "usb: the speed test measures and removes its file")
        System.stubVolumeSpace = (1_000_000_000, 10_000_000)
        s.startSpeed()
        check(s.message.contains("100 MB"), "usb: the speed test needs 100 MB free")
        System.stubVolumeSpace = (500_000_000_000, 120_000_000_000)
        s.message = ""
        tool.update { $0.usb.menuCount = true }
        check(System.didRecord("status item"), "usb: the device count can show in the menu bar")
        tool.update { $0.usb.menuCount = false }
    }

    static func monitorChecks(_ model: AppModel, _ tool: DiagTool) {
        let m = tool.monitor
        System.resetRecorded()
        model.settings.enabled["system/monitor"] = true
        tool.partsChanged()
        tool.update { var x = MonitorSettings.ModuleSettings(); x.on = true; $0.monitor.modules["cpu"] = x; var y = MonitorSettings.ModuleSettings(); y.on = true; y.style = .graph; $0.monitor.modules["memory"] = y }
        check(System.didRecord("status item") && tool.readings.wants.contains("monitor"), "monitor: switched-on modules get menu bar items and readings")
        check(m.titles["cpu"]?.contains("%") == true, "monitor: the CPU item shows text from its template")
        check(m.titles["memory"] != nil, "monitor: a graph item is drawn")
        tool.update { $0.monitor.combined = true }
        check(m.titles["combined"]?.contains("%") == true && m.titles["cpu"] == nil, "monitor: one combined item")
        tool.update { $0.monitor.combined = false; $0.monitor.paused = true }
        check(m.titles.keys.sorted() == ["paused"] && !tool.readings.wants.contains("monitor"), "monitor: Pause leaves one icon and stops the readings")
        tool.update { $0.monitor.paused = false }
        m.openPopup(.cpu, from: nil)
        check(m.top.count == 5 && m.top.first.map { r in m.top.allSatisfy { ($0.rates.cpu ?? 0) <= (r.rates.cpu ?? 0) } } == true, "monitor: the popup lists the top processes (5 by default)")
        System.resetRecorded()
        if let pid = m.top.first?.id { m.endTop(pid) }
        check(System.didRecord("ask diag.end"), "monitor: ending a top process asks first")
        m.closePopup()
        check(m.top.isEmpty, "monitor: the top processes are read only while the popup is open")
        tool.update { $0.monitor.dockGraph = .cpu }
        check(System.didRecord("dock graph"), "monitor: the Dock icon can show a live graph")
        tool.update { $0.monitor.dockGraph = .off; $0.monitor.modules = [:] }
        check(m.titles.isEmpty && !tool.readings.wants.contains("monitor"), "monitor: no modules, no items, no readings")
        model.settings.enabled["system/monitor"] = nil
        tool.partsChanged()
    }

    static func alertChecks(_ tool: DiagTool) {
        System.resetRecorded()
        var r = AlertRule(metric: .cpu, comparison: .above, value: 30); r.enabled = true; r.keepAfterRecovery = false
        tool.update { $0.alerts = [r] }
        check(tool.readings.wants.contains("alerts"), "alerts: a switched-on rule starts background readings")
        System.stubCPU = CPULoad(user: 40, system: 10, idle: 50)
        tool.readings.sample()
        check(!System.didRecord("notify"), "alerts: one reading past the limit isn't enough")
        tool.readings.sample()
        check(System.recorded.filter { $0.hasPrefix("notify") }.count == 1, "alerts: two readings in a row notify")
        tool.readings.sample()
        check(System.recorded.filter { $0.hasPrefix("notify") }.count == 1, "alerts: once per episode")
        System.stubCPU = CPULoad(user: 5, system: 5, idle: 90)
        tool.readings.sample()
        check(System.didRecord("withdraw diag.alert."), "alerts: withdrawn when the value comes back")
        System.resetRecorded()
        var low = AlertRule(metric: .battery, comparison: .below, value: 80); low.enabled = true; low.charging = .whileDraining
        tool.update { $0.alerts = [low] }
        System.stubBattery.onAC = true; System.stubBattery.state = .charging
        tool.readings.sample(); tool.readings.sample()
        check(!System.recorded.contains { $0.hasPrefix("notify \(L("System Diagnostics"))") }, "alerts: low battery only while on battery")
        System.stubBattery.onAC = false; System.stubBattery.state = .draining
        tool.readings.sample(); tool.readings.sample()
        check(System.recorded.contains { $0.hasPrefix("notify \(L("System Diagnostics"))") }, "alerts: low battery notifies on battery")
        System.resetRecorded()
        tool.withdrawAlerts()
        check(System.didRecord("withdraw diag.alert."), "alerts: standing alerts are withdrawn at quit")
        tool.update { $0.alerts = AlertRule.defaults }
        System.stubCPU = CPULoad(user: 12, system: 6, idle: 82)
        check(!tool.readings.wants.contains("alerts"), "alerts: with every rule off, no background readings")
    }

    static func diagCLIChecks(_ tool: DiagTool, _ root: URL) {
        let docs = root.appendingPathComponent("Docs").path
        func run(_ a: String, _ args: [String]) -> CLIRunner.Outcome { DiagLocalCLI.run(a, args, domain: nil) ?? CLIRunner.Outcome(output: "unhandled", code: 99) }
        let list = run("locks", [docs])
        check(list.code == 0 && list.output.hasPrefix("PID\t") && list.output.contains("Finder"), "cli: locks prints a PID / User / Process table")
        check(run("locks", ["/nothing/here"]).output == L("No processes found locking the file(s)."), "cli: locks says when nothing holds the files")
        check(run("locks", [docs, "--json"]).output.contains("\"processes\""), "cli: locks --json")
        System.resetRecorded()
        let kill = run("locks", [docs, "--kill"])
        check(kill.output.contains(LocksCLI.terminated(LockHolder(pid: 100, name: "Finder", user: "", uid: nil, program: "", files: []))) && kill.code == 1, "cli: --kill ends each, rescans and exits 1 while some remain")
        let wait = run("locks", [docs, "--wait", "--timeout", "0", "--kill"])
        check(wait.code == 1 && wait.output.contains(L("Waiting for files to be unlocked...")) && !System.recorded.filter({ $0.hasPrefix("signal") }).isEmpty, "cli: --wait overrides --kill and times out")
        check(run("locks", ["--bogus"]).code == 1 && run("locks", []).code == 1 && run("locks", ["--help"]).output.contains("--wait"), "cli: locks errors and help")
        check(run("processes", ["--csv"]).output.contains("Finder"), "cli: processes --csv")
        System.stubEndpoints[0].state = "Established"
        let est = run("connections", ["-e"]).output
        check(est.contains("Finder") && !est.contains("Notes"), "cli: connections --established")
        check(run("connections", ["--csv", "-n"]).output.hasPrefix("Process,"), "cli: connections --csv")
        check(run("launchitems", ["--csv", "--categories", "ug"]).output.contains("com.example.agent"), "cli: launchitems with category letters")
        check(run("drives", []).output.contains("APPLE SSD"), "cli: drives prints the report")
        check(run("usb", ["--is-connected", "4C530001"]).code == 0 && run("usb", ["--is-connected", "nothing"]).code == 1, "cli: usb --is-connected exit codes")
        check(run("usb", ["--csv"]).output.contains("Ultra Fit"), "cli: usb --csv")
        check(run("hardware", []).output.contains("Mac15,3"), "cli: hardware")
        check(DiagLocalCLI.run("open", ["sensors"], domain: nil) == nil, "cli: open goes to the running app")
        _ = try? tool.run("open", arguments: ["sensors"])
        check(tool.info.tab == .sensors, "cli: open sensors shows the sensors")
        tool.info.stop()
    }
}

extension FileManager {
    func contentsOfDirectory(atPathOrEmpty p: String) -> [String] { (try? contentsOfDirectory(atPath: p)) ?? [] }
}
