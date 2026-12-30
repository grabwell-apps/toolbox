import AppKit
import ToolboxCore

/// Checks for the fix-up extras of System Diagnostics and Network Tools: floating monitors, overlay, readings file,
/// Bluetooth batteries, network meter, power schedule, email report, desktop shortcut, other users' and offline launch
/// items, VirusTotal for network apps. Everything runs on stubs; the real-read counters stay unchanged.
extension SelfTest {
    static let stubBluetoothJSON = """
    {"SPBluetoothDataType":[{"controller_properties":{"controller_state":"attrib_on"},
      "device_connected":[{"Test AirPods":{"device_address":"AA:BB:CC:DD:EE:01","device_batteryLevelLeft":"80%","device_batteryLevelRight":"15%","device_batteryLevelCase":"60%","device_minorType":"Headphones"}},
                          {"Speaker":{"device_address":"AA:BB:CC:DD:EE:02","device_minorType":"Speaker"}}],
      "device_not_connected":[{"Old Mouse":{"device_address":"AA:BB:CC:DD:EE:03","device_batteryLevelMain":"40%","device_minorType":"Mouse"}}]}]}
    """

    static func diagFixupChecks(_ model: AppModel, _ c: AppController, _ tool: DiagTool, _ root: URL) {
        let ex = tool.extras
        System.resetRecorded()

        // Floating windows.
        ex.toggleFloating(.cpuUsage)
        ex.toggleFloating(.cpuHistory)
        check(c.windows.isVisible(FloatingMonitor.cpuUsage.windowName) && c.windows.windows[FloatingMonitor.cpuUsage.windowName]?.level == .floating
              && tool.readings.wants.contains("floating"), "diagnostics: floating CPU windows open above other windows and start readings")
        ex.toggleFloating(.cpuUsage); ex.toggleFloating(.cpuHistory)
        check(ex.floating.isEmpty && !tool.readings.wants.contains("floating"), "diagnostics: closing the floating windows stops their readings")
        check(tool.menuItems().contains { $0.title == L("Floating Monitors") }, "diagnostics: the menu offers floating monitors and the overlay")

        // Overlay.
        tool.update { $0.extras.overlayOn = true; $0.extras.overlayItems = ["cpu", "memory", "temp", "netin"] }
        check(System.didRecord("panel diag-overlay") && ex.overlayPanel?.ignoresMouseEvents == true && tool.readings.wants.contains("overlay"),
              "diagnostics: the overlay shows as a click-through panel (recorded)")
        let lines = ex.overlayLines(tool.readings)
        check(lines.count == 4 && lines[0].0 == L("CPU") && lines[0].1.hasSuffix("%"), "diagnostics: the overlay lists the chosen readings")
        tool.update { $0.extras.overlayOn = false }
        check(ex.overlayPanel == nil && !tool.readings.wants.contains("overlay"), "diagnostics: turning the overlay off removes it")

        // Readings file.
        tool.update { $0.extras.shareFile = true }
        tool.readings.sample()
        let shared = (try? Data(contentsOf: ex.shareURL)).flatMap(ReadingsSnapshot.decode)
        check(shared != nil && shared?.cpuPercent == System.stubCPU.total && shared?.memoryTotalBytes == System.stubMemory.total,
              "diagnostics: readings are shared in a file other tools can read")
        tool.update { $0.extras.shareFile = false }

        // Bluetooth batteries.
        System.stubBluetoothJSON = Data(stubBluetoothJSON.utf8)
        System.stubBluetoothRegistry = [["Product": "Magic Keyboard", "BatteryPercent": 55, "DeviceAddress": "aa-bb-cc-dd-ee-09"]]
        System.resetRecorded()
        ex.refreshBluetooth()
        check(ex.bluetooth.count == 3 && ex.bluetooth.contains { $0.name == "Magic Keyboard" && $0.levels[""] == 55 }, "diagnostics: Bluetooth devices with battery levels")
        check(System.didRecord("notify Test AirPods") && !System.didRecord("notify Old Mouse"), "diagnostics: a low Bluetooth battery notifies once (connected devices only)")
        System.resetRecorded()
        ex.refreshBluetooth()
        check(!System.didRecord("notify"), "diagnostics: and not again until it's charged")

        // Network meter.
        System.stubInterfaces = [NetInterface(name: "en0", kind: "Wi-Fi", address: "192.168.1.20", prefix: 24), NetInterface(name: "utun3", address: "10.8.0.2", prefix: 32)]
        System.stubRouter = "192.168.1.1"
        System.stubResolvers = ["1.1.1.1", "9.9.9.9"]
        System.stubWiFi = WiFiDetails(network: "Home", channel: 36, band: "5 GHz", signal: -52, noise: -90, rate: 866, interface: "en0")
        ex.loadMeter()
        let rows = Dictionary(ex.meterRows, uniquingKeysWith: { a, _ in a })
        check(rows[L("Router")] == "192.168.1.1" && rows[L("DNS servers")] == "1.1.1.1, 9.9.9.9" && rows[L("VPN")] == L("Connected") && ex.wifi?.network == "Home",
              "diagnostics: the network meter lists addresses, router, DNS, VPN and Wi-Fi")
        System.resetRecorded()
        ex.loadMeter()
        check(!System.didRecord("fetch"), "diagnostics: the public address isn't looked up unless turned on")
        System.stubFetch = { _ in Data(#"{"ip":"203.0.113.7","country":"NL"}"#.utf8) }
        tool.update { $0.extras.publicAddress = .hourly }
        ex.lookUpPublicAddress()
        wait(5) { ex.publicAddress != nil }
        check(ex.publicAddress?.address == "203.0.113.7" && ex.publicAddress?.country == "NL", "diagnostics: the public address and country when turned on (stub)")
        tool.update { $0.extras.publicAddress = .off }
        System.stubFetch = nil
        ex.checkConnectivity()
        check(ex.connectivity?.tries == 5 && ex.connectivity?.lost == 1 && System.didRecord("connect 1.1.1.1"), "diagnostics: the connection check gives time, jitter and losses (stub)")
        ex.resetTotals()
        check(ex.totals.bytesIn == 0, "diagnostics: meter totals reset")
        System.stubAdminResult = .success("")
        ex.renewLease()
        check(System.didRecord("admin /usr/sbin/ipconfig set en0 DHCP"), "diagnostics: renewing the address asks for the admin password (recorded)")
        System.stubAnswers["diag.wifi-off"] = 0
        ex.turnWiFiOff()
        check(System.didRecord("wifi off en0"), "diagnostics: Wi-Fi can be turned off (recorded)")
        tool.update { $0.extras.meterNotices = true; $0.monitor.modules[MonitorSettings.Module.network.rawValue] = { var m = MonitorSettings.ModuleSettings(); m.on = true; return m }() }
        ex.checkChanges()
        System.stubWiFi?.network = "Cafe"
        System.resetRecorded()
        ex.checkChanges()
        check(System.didRecord("notify Network"), "diagnostics: a Wi-Fi change gives a notice when notices are on")
        tool.update { $0.extras.meterNotices = false; $0.monitor.modules = [:] }

        // Power schedule.
        System.stubPMSched = "Repeating power events:\n  wakepoweron at 8:00AM weekdays only\n  sleep at 11:30PM every day\n"
        ex.loadSchedule()
        check(ex.schedule.start?.kind == "wakeorpoweron" && ex.schedule.start?.minutes == 480 && ex.schedule.stop?.minutes == 1410, "diagnostics: the power schedule is read")
        System.resetRecorded()
        ex.applySchedule(PowerSchedule(start: .init(kind: "wake", minutes: 420, days: "MTWRF"), stop: nil))
        check(System.didRecord("admin /usr/bin/pmset repeat wake MTWRF 07:00:00"), "diagnostics: saving the power schedule runs pmset as admin (recorded)")

        // Email report and desktop shortcut.
        System.resetRecorded()
        tool.drives.emailReport()
        check(System.didRecord("email "), "diagnostics: Email Report opens a Mail message (recorded)")
        ex.makeEjectShortcut("/Volumes/Backup")
        let shortcut = System.desktopFolder.appendingPathComponent(DeviceShortcut.fileName(volume: "/Volumes/Backup"))
        let plist = (try? Data(contentsOf: shortcut)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        check((plist?["URL"] as? String)?.contains("/system/eject") == true, "diagnostics: a desktop shortcut that ejects a volume")
        System.resetRecorded()
        _ = try? tool.run("eject", arguments: ["arg00=/Volumes/Backup"])
        check(System.didRecord("eject /Volumes/Backup") || System.recorded.contains { $0.contains("Backup") }, "diagnostics: the shortcut's link ejects the volume")

        // Other users' launch items (admin copy, read only) and an offline system on another disk.
        let session = tool.launch
        System.stubAdminResult = .success("done")
        System.resetRecorded()
        session.scanOtherUsers()
        check(System.recorded.contains { $0.hasPrefix("admin mkdir -p") }, "diagnostics: other users' launch agents are read with one admin command (recorded)")
        let vol = (System.scratchRoot ?? root).appendingPathComponent("Volumes/Old Mac")
        let agents = vol.appendingPathComponent("Library/LaunchAgents")
        let userAgents = vol.appendingPathComponent("Users/sam/Library/LaunchAgents")
        for d in [agents, userAgents] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let job: [String: Any] = ["Label": "com.example.updater", "ProgramArguments": ["/Applications/Example.app/Contents/MacOS/updater"], "RunAtLoad": true]
        let data = (try? PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)) ?? Data()
        try? data.write(to: agents.appendingPathComponent("com.example.updater.plist"))
        try? data.write(to: userAgents.appendingPathComponent("com.example.user.plist"))
        check(StartupSession.systemVolumes().contains(vol.path), "diagnostics: mounted system disks are offered for an offline scan")
        session.scanVolume(vol.path)
        check(session.items.count >= 2 && session.items.allSatisfy { $0.source != nil }, "diagnostics: an offline system's launch items are listed, marked as from that disk")
        if let first = session.items.first {
            System.resetRecorded()
            session.setEnabled(first, false)
            check(!System.recorded.contains { $0.contains("launchctl") } && session.message.contains(L("never changed").split(separator: " ").first.map(String.init) ?? ""),
                  "diagnostics: offline items are never changed")
        }
        System.stubAdminResult = .success("")
    }

    static func trafficFixupChecks(_ tool: NetworkTool, _ c: AppController) {
        let t = tool.traffic
        System.stubKeychain["virustotal"] = "test-key"
        t.checkVirusTotal(["Safari"])
        check(t.vtState.contains(L("Network Tools")), "traffic: VirusTotal is off by default")
        tool.update { $0.traffic.virusTotal = true }
        let safariHash = System.fileHashes(System.executable(of: t.history.apps["Safari"]?.path ?? ""))["SHA-256"] ?? ""
        System.stubVirusTotal[safariHash] = "0/70"
        System.resetRecorded()
        t.checkVirusTotal(["Safari", "Mail"])
        wait(5) { t.vtResults["Safari"] != nil }
        check(t.vtResults["Safari"]?.text == "0/70" && t.vtResults["Safari"]?.flagged == false && System.didRecord("virustotal"),
              "traffic: apps that use the network are checked with VirusTotal by fingerprint (stub)")
        tool.update { $0.traffic.virusTotal = false }
        System.stubKeychain["virustotal"] = nil
        System.stubVirusTotal[safariHash] = nil
    }
}
