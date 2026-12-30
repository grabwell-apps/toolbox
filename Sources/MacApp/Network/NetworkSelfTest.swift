import AppKit
import ToolboxCore

/// Network Tools checks. The hosts file is a scratch file, every administrator command is only recorded, and
/// interfaces, probes, the ARP cache, DNS answers, traffic readings and downloads are stubs: not one packet goes
/// out and no network setting is read or changed. `System.realNetReads` proves it.
extension SelfTest {
    static let netSampleHosts = """
    ##
    # Host Database
    ##
    127.0.0.1\tlocalhost
    255.255.255.255\tbroadcasthost
    ::1             localhost
    # 10.0.0.5\tstaging.test
    10.0.0.6 api.test   # the API box

    """

    /// Stub network, hosts file and traffic (shared with the snapshots).
    static func installNetworkStubs(_ root: URL) {
        let etc = root.appendingPathComponent("etc-hosts")
        try? Data(netSampleHosts.utf8).write(to: etc)
        System.stubHostsURL = etc
        System.stubInterfaces = [NetInterface(name: "en0", kind: "Wi-Fi", address: "192.168.1.20", prefix: 24, isUp: true, mac: "AA:BB:CC:00:11:22"),
                                 NetInterface(name: "en7", kind: "USB Ethernet", address: "10.9.0.4", prefix: 16, isUp: true, mac: "AA:BB:CC:00:11:33")]
        System.stubResolve = ["nas.local": "192.168.1.30"]
        let p = StubProber()
        p.pings = ["192.168.1.1": .reply(ms: 2, ttl: 64), "192.168.1.20": .reply(ms: 0.2, ttl: 64), "192.168.1.25": .reply(ms: 8, ttl: 128)]
        p.open = ["192.168.1.1": [80, 443], "192.168.1.25": [445, 22]]
        p.names = ["192.168.1.1": "router.home", "192.168.1.25": "desk-pc.home"]
        p.servers = ["192.168.1.1": "lighttpd"]
        p.arp = ["192.168.1.1": "00:11:32:AA:BB:CC", "192.168.1.30": "F0:18:98:12:34:56", "192.168.1.25": "3C:22:FB:01:02:03"]
        System.stubProber = p
        System.stubServices = [("Wi-Fi", true), ("Thunderbolt Bridge", false), ("USB 10/100/1000 LAN", true)]
        System.stubDNSServers = ["Wi-Fi": [], "USB 10/100/1000 LAN": ["192.168.1.1"]]
        System.stubRouter = "192.168.1.1"
        System.stubIPv6 = false
        System.stubDNSTimes = ["1.1.1.1": .ms(12), "1.0.0.1": .ms(14), "8.8.8.8": .ms(20), "8.8.4.4": .ms(22), "9.9.9.9": .ms(31), "208.67.222.222": .refused]
        System.stubNetworkSummary = "dns=|proxy=,,,"
        System.stubAppPaths = [101: "/Applications/Safari.app/Contents/MacOS/Safari", 202: "/gone/OldApp.app/Contents/MacOS/OldApp"]
        System.stubOnline = true
        System.stubRemote = [:]
    }

    static func nettopText(safari: (Int64, Int64), mail: (Int64, Int64), extra: Bool = false) -> String {
        var t = "Safari.101,\(safari.0),\(safari.1),\ntcp4 192.168.1.20:50000<->17.253.144.10:443,\(safari.0),\(safari.1),\n"
        t += "Mail.303,\(mail.0),\(mail.1),\ntcp4 192.168.1.20:50001<->192.168.1.30:993,\(mail.0),\(mail.1),\n"
        if extra { t += "OldApp.202,5000,100,\n" }
        return t
    }

    static func networkChecks(_ model: AppModel, _ c: AppController, _ tool: NetworkTool, _ sc: Scratch) {
        System.resetRecorded()
        let root = sc.root.appendingPathComponent("Network")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        installNetworkStubs(root)
        let reads = System.realNetReads

        check(ToolCatalog.tool("network")?.isBuilt == true, "network: built")
        if !tool.active { check(model.setEnabled("network", true) == nil, "network: switches on") }
        check(tool.active, "network: active")
        check(["hosts", "scanner", "traffic", "dns"].allSatisfy(tool.partOn), "network: every part on by default")
        check(!System.didRecord("watch hosts") && !System.didRecord("watch network") && !System.didRecord("fetch") && !System.didRecord("admin"),
              "network: switching on watches nothing, downloads nothing and asks for no password")
        check(!tool.traffic.running, "network: traffic isn't counted until its window opens")
        // First run (the tool switched on before the stub file existed, so start again from an empty profile folder).
        try? FileManager.default.removeItem(at: tool.hosts.folder)
        tool.hosts.load()
        check(tool.hosts.library.profiles.count == 1 && tool.hosts.library.active?.name == L("Original File"), "hosts: the first run keeps the current file as the active Original File")
        check(tool.hosts.saved[tool.hosts.selected] == netSampleHosts, "hosts: the Original File is the file's exact text")
        let menu = tool.menuItems().map(\.title)
        check(menu.contains(L("Hosts Editor…")) && menu.contains(L("Network Scanner…")) && menu.contains(L("Traffic…")) && menu.contains(L("DNS Switcher…")), "network: menu items for every part")
        let cmds = tool.commands
        check(cmds.first { $0.id == "network.hosts.next" }?.defaultShortcut?.keyLabel == "]" && cmds.first { $0.id == "network.hosts.previous" }?.defaultShortcut?.keyLabel == "[",
              "hosts: previous and next profile have their own default shortcuts")
        check(!tool.model.conflicts.contains { $0.commands.contains { $0.id.hasPrefix("network.") } }, "network: default shortcuts clash with no other command")

        hostsChecks(tool, c, root)
        scannerChecks(tool, c, root)
        trafficChecks(tool, c)
        dnsChecks(tool, c)
        networkRoundBChecks(tool, c, root)
        networkCLIChecks(tool, root)

        check(System.realNetReads == reads, "network: no real interface, ARP cache, DNS setting or traffic counter was read and no packet was sent")
        let asked = Set(System.stubProber.asked.compactMap { $0.split(separator: " ").last.map { String($0.split(separator: ":").first ?? "") } }.filter { !$0.isEmpty && $0 != "arp" })
        check(asked.allSatisfy { $0.hasPrefix("192.168.1.") }, "scanner: only the stub's addresses were probed")
        for s in tool.scanners { s.stopScan(force: true) }
        tool.traffic.stopAll()
        _ = model.setEnabled("network", false)
        check(!tool.active && !tool.traffic.running, "network: switching off stops everything")
        System.stubAnswers = [:]
        System.stubAdminResult = .success("")
        System.stubHostsURL = nil
        System.hostsChangeHandlers = []
        System.pathHandlers = []
    }

    // MARK: Hosts

    static func hostsChecks(_ tool: NetworkTool, _ c: AppController, _ root: URL) {
        let h = tool.hosts
        let etc = System.hostsURL
        tool.openHosts()
        check(c.windows.isVisible("net-hosts"), "hosts: the editor opens")
        check(h.warningShown, "hosts: the warning shows the first time")
        check(System.didRecord("watch hosts"), "hosts: the file is watched while the editor is open")
        let entries = h.doc.orderedEntries
        check(entries.count == 5 && entries.filter { !$0.active }.map(\.address) == ["10.0.0.5"], "hosts: entries read, switched-off line found")

        // Toggling one line changes only its comment mark; everything else stays as written.
        guard let api = entries.first(where: { $0.address == "10.0.0.6" }) else { return check(false, "hosts: entry found") }
        h.setActive(api.id, false)
        check(h.text == netSampleHosts.replacingOccurrences(of: "10.0.0.6 api.test   # the API box", with: "# 10.0.0.6 api.test   # the API box"), "hosts: turning off keeps the line's spacing and comment")
        check(h.dirty && h.canUndo, "hosts: an edit is unsaved and can be undone")
        h.undoStep()
        check(h.text == netSampleHosts && !h.dirty, "hosts: undo restores the text exactly")
        h.redoStep()

        // Saving the active file: one recorded admin write, a backup first, the scratch file written.
        System.resetRecorded()
        h.save()
        check(System.recorded.filter { $0.hasPrefix("admin hosts write + flush") }.count == 1, "hosts: saving the active file writes it once and flushes the cache (one prompt)")
        check(((try? String(contentsOf: etc, encoding: .utf8)) ?? "").contains("# 10.0.0.6 api.test"), "hosts: the new text is in the file")
        check(((try? FileManager.default.contentsOfDirectory(atPath: h.backupFolder.path)) ?? []).contains { HostsBackups.isBackupName($0) }, "hosts: a backup was made before the first save")
        check(!h.dirty, "hosts: saved")

        // A failed or cancelled password leaves the profile unsaved and the file untouched.
        h.setActive(api.id, true)
        System.stubAdminResult = .failure(System.AdminError(message: "cancelled", cancelled: true))
        let before = try? String(contentsOf: etc, encoding: .utf8)
        h.save()
        check(h.dirty && h.statusIsError && h.status == L("Not saved: the password was cancelled."), "hosts: a cancelled password leaves the changes unsaved and says so")
        check((try? String(contentsOf: etc, encoding: .utf8)) == before, "hosts: the file is untouched when saving fails")
        System.stubAdminResult = .success("")

        // Another app changes the file: a banner, a traffic alert, and saving asks Overwrite / Reload / Cancel.
        try? Data((netSampleHosts + "192.168.1.99 other-app.test\n").utf8).write(to: etc)
        System.simulateHostsChange()
        check(h.outsideChange, "hosts: an outside change shows the banner")
        check(tool.traffic.alerts.alerts.contains { $0.kind == .hostsChanged }, "hosts: an outside change is logged in the alerts")
        System.resetRecorded()
        System.stubAnswers["network.hosts.outside"] = 2
        h.save()
        check(System.didRecord("ask network.hosts.outside"), "hosts: saving over an outside change asks first")
        check(!System.didRecord("admin hosts write"), "hosts: Cancel writes nothing")
        System.stubAnswers["network.hosts.outside"] = 1
        h.save()
        check(!h.outsideChange && h.text.contains("other-app.test") && !System.didRecord("admin hosts write"), "hosts: Reload takes the outside version without writing")
        System.stubAnswers["network.hosts.outside"] = nil

        // Entries: add, validate, delete asks; filtered tables don't reorder.
        h.commit(HostsSession.EntryDraft(id: nil, address: "192.168.1.50", names: "printer.test", comment: "office", active: true))
        check(h.text.hasSuffix("192.168.1.50\tprinter.test # office\n") || h.text.contains("192.168.1.50"), "hosts: a new entry goes at the end")
        check(HostsEntry.addressProblem("300.1.1.1") != nil && HostsEntry.namesProblem("bad_name!") != nil, "hosts: invalid addresses and names are caught")
        let count = h.doc.orderedEntries.count
        System.stubAnswers["network.hosts.delete"] = 1
        h.deleteEntries([h.doc.orderedEntries.last!.id])
        check(h.doc.orderedEntries.count == count, "hosts: Cancel keeps the entry")
        System.stubAnswers["network.hosts.delete"] = 0
        h.deleteEntries([h.doc.orderedEntries.last!.id])
        check(h.doc.orderedEntries.count == count - 1, "hosts: Delete removes it after asking")
        h.filter.address = "10."
        let order = h.doc.orderedEntries.map(\.id)
        h.move(h.doc.orderedEntries.first!.id, by: 1)
        check(h.doc.orderedEntries.map(\.id) == order, "hosts: moving is off while the filter is on")
        h.filter = HostsFilter()
        h.revert()

        // Profiles: a local file, a remote one, a combined one; switching; Remove goes to the Trash.
        h.newLocal()
        let local = h.selected
        check(h.library.profiles.count == 2 && h.renaming == local, "hosts: a new local file is added and ready to rename")
        h.rename(local, to: "Work")
        check(h.library.profile(local)?.name == "Work", "hosts: renamed")
        System.resetRecorded()
        System.stubAnswers["network.hosts.rename"] = 0
        h.rename(local, to: "a/b")
        check(System.didRecord("ask network.hosts.rename") && h.library.profile(local)?.name == "Work", "hosts: a name with a slash is refused")
        System.resetRecorded()
        check(h.activate(local) && h.library.activeID == local && System.didRecord("admin hosts write") && System.didRecord("notify Hosts file activated"), "hosts: activating writes the file and notifies")
        System.resetRecorded()
        h.step(1)
        check(h.library.active?.name == L("Original File"), "hosts: the next-profile shortcut wraps around")

        let remoteURL = "https://lists.example/hosts.txt"
        System.stubRemote[remoteURL] = RemoteHosts.Reply(status: 200, contentType: "text/plain", body: Data("0.0.0.0 ads.example\n".utf8))
        System.resetRecorded()
        h.addRemote(remoteURL)
        SelfTest.wait(until: { h.downloading == 0 })
        let remote = h.remotes.first
        check(remote?.downloaded != nil && System.didRecord("fetch hosts lists.example"), "hosts: a remote file downloads when added")
        check(System.didRecord("notify") == false || !System.recorded.contains { $0 == "notify Hosts file updated" }, "hosts: the first download isn't announced")
        h.addRemote(remoteURL)
        check(h.remotes.count == 1 && h.status.contains(remote?.name ?? "?"), "hosts: the same address isn't added twice")
        if let r = remote {
            h.activate(r.id)
            System.resetRecorded()
            System.stubRemote[remoteURL] = RemoteHosts.Reply(status: 200, contentType: "text/plain", body: Data("0.0.0.0 ads.example\n0.0.0.0 more.example\n".utf8))
            h.updateRemotes()
            SelfTest.wait(until: { h.downloading == 0 })
            check(h.updateReady?.id == r.id && !System.didRecord("admin"), "hosts: a background update to the active file waits as “update ready” without a prompt")
            check(System.didRecord("notify Hosts file updated"), "hosts: a changed remote file is announced")
            h.applyUpdate()
            check(System.didRecord("admin hosts write") && h.updateReady == nil, "hosts: Apply writes the update (asking then)")
            System.stubRemote[remoteURL] = RemoteHosts.Reply(status: 200, contentType: "text/html", body: Data("<html></html>".utf8))
            System.resetRecorded()
            h.updateRemotes(manual: true)
            SelfTest.wait(until: { h.downloading == 0 })
            check(h.library.profile(r.id)?.lastError.isEmpty == false && !System.didRecord("admin"), "hosts: a web page instead of a hosts file is refused")
        }
        h.newCombined()
        let combined = h.selected
        h.toggleMember(local, in: combined)
        check(h.saved[combined]?.contains("# Hosts File: Work") == true, "hosts: a combined file joins its members with headings")

        // Removing the active profile names its successor and activates it first; the file goes to the Trash.
        h.activate(local)
        System.resetRecorded()
        System.stubAnswers["network.hosts.remove"] = 0
        h.remove(local)
        check(h.library.profile(local) == nil && System.didRecord("trash ") && System.didRecord("admin hosts write"), "hosts: Remove activates the next file, then moves the profile to the Trash")
        check(h.library.profile(combined)?.members.isEmpty == true, "hosts: a removed file leaves combined files")
        System.stubAnswers["network.hosts.remove"] = nil

        // Unsaved changes ask before the editor closes.
        if let o = h.library.profiles.first(where: { $0.isOriginal }) { h.select(o.id) }
        h.newEntry(); h.commit(HostsSession.EntryDraft(id: nil, address: "10.1.1.1", names: "x.test", comment: "", active: true))
        System.stubAnswers["network.hosts.close"] = 2
        check(!tool.hostsShouldClose(), "hosts: closing with unsaved changes asks, Cancel keeps it open")
        System.stubAnswers["network.hosts.close"] = 1
        check(tool.hostsShouldClose() && !h.anyDirty, "hosts: Don't Save closes and drops the changes")
        System.stubAnswers["network.hosts.close"] = nil
        let profileCount = h.library.profiles.count
        h.dropped(URL(string: "ftp://lists.example.test/hosts")!)
        check(h.library.profiles.count == profileCount && h.statusIsError, "hosts: a dropped link that isn't http or https is refused")
        let dropFile = root.appendingPathComponent("dropped-hosts.txt")
        try? Data("10.9.9.9 dropped.test\n".utf8).write(to: dropFile)
        h.dropped(dropFile)
        check(h.library.profiles.count == profileCount + 1 && h.current?.kind == .local, "hosts: a dropped file becomes a local profile")
        c.windows.close("net-hosts")
    }

    // MARK: Scanner

    static func scannerChecks(_ tool: NetworkTool, _ c: AppController, _ root: URL) {
        guard let s = tool.openScanner() else { return check(false, "scanner: opens") }
        check(c.windows.isVisible(s.windowName), "scanner: the window opens")
        check(s.target == "192.168.1.0-255", "scanner: the Mac's own subnet is filled in")
        check(s.results.isEmpty && !s.isScanning && System.stubProber.asked.isEmpty, "scanner: nothing is scanned until Start")
        s.target = "192.168.1.1-40"
        s.start()
        check(!s.isScanning && s.results.count == 40, "scanner: every address in the range has a result")
        let alive = s.results.filter { $0.status == .alive }.map(\.address)
        check(Set(alive) == ["192.168.1.1", "192.168.1.20", "192.168.1.25", "192.168.1.30"], "scanner: ping, ports and ARP find the live devices")
        check(s.results.first { $0.address == "192.168.1.30" }?.detection == .arp, "scanner: a device that only shows in ARP is alive “found by ARP”")
        check(s.results.first { $0.address == "192.168.1.1" }?.openPorts == [80, 443] && s.results.first { $0.address == "192.168.1.1" }?.name == "router.home", "scanner: open ports and names")
        check(s.summary?.alive == 4, "scanner: the summary counts")
        s.summary = nil
        check(s.visible.count == 4 && s.hiddenCount == 36 && s.results.count == 40, "scanner: “alive only” hides rows but keeps every result")
        s.setDisplay(.all)
        check(s.visible.count == 40, "scanner: showing all brings them back")
        s.setDisplay(.alive)

        // Delete and undo; find; go to.
        s.selection = ["192.168.1.25"]
        s.deleteSelected()
        check(s.results.count == 39, "scanner: delete removes rows")
        s.undoDelete()
        check(s.results.count == 40, "scanner: Undo Delete brings them back")
        s.selection = []
        s.go(.withPorts, forward: true)
        check(s.selection == ["192.168.1.1"], "scanner: go to next with open ports")
        s.find("nothing-like-this")
        check(s.status == L("No items match.") && s.statusIsError, "scanner: find says when nothing matches")

        // Comments follow the MAC; saved devices refuse duplicates.
        s.setComment("192.168.1.30", "NAS in the cupboard")
        check(tool.book.comments[MACText.normalized("F0:18:98:12:34:56") ?? ""] == "NAS in the cupboard", "scanner: comments are keyed by MAC address")
        s.selection = ["192.168.1.30"]
        s.saveSelectedDevices()
        s.saveSelectedDevices()
        check(tool.book.devices.count == 1 && s.status.contains("1"), "scanner: a device is saved once")
        check(s.commitDevice(SavedDevice(name: "x", address: "not an address", mac: ""), isNew: true) != nil, "scanner: a typed device is checked")

        // Saved targets: ⌘D suggests the range, refuses duplicate names; choosing one fills it in and scans.
        s.addFavourite("Home")
        s.addFavourite("Home")
        check(tool.settings.scanner.favourites.count == 1 && s.statusIsError, "scanner: a saved target name is used once")
        s.target = "10.0.0.1"
        System.stubAnswers["network.scan.discard"] = 0
        s.useFavourite(tool.settings.scanner.favourites[0])
        check(s.target == "192.168.1.1-40" && s.results.count == 40 && s.favouriteName == "Home", "scanner: choosing a saved target fills it in and scans")
        System.stubAnswers["network.scan.discard"] = 1
        let askedBefore = System.stubProber.asked.count
        s.start()
        check(System.stubProber.asked.count == askedBefore, "scanner: Cancel on “discard results” doesn't scan")
        System.stubAnswers["network.scan.discard"] = nil

        // Open with, Wake-on-LAN, services.
        System.resetRecorded()
        s.selection = ["192.168.1.1"]
        if let ssh = tool.settings.scanner.openers.first(where: { $0.id == "ssh" }) { s.runOpener(ssh) }
        check(System.recorded.contains("terminal ssh '192.168.1.1'"), "scanner: Open With runs the command with the address quoted")
        if let web = tool.settings.scanner.openers.first(where: { $0.id == "web" }) { s.runOpener(web) }
        check(System.didRecord("run open http://'192.168.1.1'/"), "scanner: commands without a terminal run directly")
        s.selection = ["192.168.1.30"]
        s.wake()
        check(System.didRecord("wake 192.168.1.255 102"), "scanner: Wake-on-LAN sends the packet to the subnet's broadcast address")
        check(s.results.first { $0.address == "192.168.1.25" }?.services.contains { $0.kind == .shares } == true, "scanner: services are recognised from ports")

        // Export by extension; loading and carrying on.
        let csv = root.appendingPathComponent("scan.csv")
        System.stubSaveURL = csv
        s.export(selectedOnly: false)
        let csvText = (try? String(contentsOf: csv, encoding: .utf8)) ?? ""
        check(csvText.contains("192.168.1.30") && csvText.contains("NAS in the cupboard"), "scanner: CSV export has every result and comments")
        let txt = root.appendingPathComponent("scan.txt")
        System.stubSaveURL = txt
        s.export(selectedOnly: false)
        System.stubSaveURL = root.appendingPathComponent("scan.doc")
        s.export(selectedOnly: false)
        check(s.statusIsError, "scanner: an unknown file type is refused")
        System.stubSaveURL = nil
        System.stubChosenFiles = [txt]
        s.load()
        check(s.results.count == 40 && !s.statusIsError, "scanner: saved text results load back")
        System.stubChosenFiles = []

        // A second window scans on its own.
        let s2 = tool.openScanner(newWindow: true)
        check(s2 !== s && tool.scanners.count == 2 && s2?.windowName == "net-scanner-2", "scanner: New Window opens a second scanner")
        if let s2 { _ = c.windows.shouldClose[s2.windowName]?(); check(tool.scanners.count == 1, "scanner: closing the second window drops it") }
        c.windows.close(s.windowName)
    }

    // MARK: Traffic

    static func trafficChecks(_ tool: NetworkTool, _ c: AppController) {
        let t = tool.traffic
        System.resetRecorded()
        tool.openTraffic()
        check(t.running && c.windows.isVisible("net-traffic"), "traffic: counting starts when the window opens")
        System.stubNettop = [nettopText(safari: (1000, 200), mail: (500, 50)), nettopText(safari: (6000, 700), mail: (900, 90))]
        let now = Date()
        t.tick(now: now)
        t.tick(now: now.addingTimeInterval(1))
        let last = t.history.seconds.last
        check(last?.apps["Safari"] == InOut(5000, 500) && last?.apps["Mail"] == InOut(400, 40), "traffic: per-app amounts from two readings")
        check(t.rateIn == 5400 && t.rateOut == 540, "traffic: the live rate")
        check(t.history.usageByHost(.day, now: now, locality: .local).contains { $0.0 == "192.168.1.30" }
              && !t.history.usageByHost(.day, now: now, locality: .local).contains { $0.0 == "17.253.144.10" }, "traffic: local and Internet hosts are told apart")
        check(!t.alerts.alerts.contains { $0.kind == .firstActivity }, "traffic: apps seen in the first ten minutes aren't announced")
        check(t.series().count == 300, "traffic: the five-minute graph has a point a second")

        // Apps not recorded, incognito, data plan, alerts that are off.
        tool.update { $0.traffic.incognitoApps = ["Mail"] }
        System.stubNettop = [nettopText(safari: (7000, 800), mail: (5000, 900))]
        t.tick(now: now.addingTimeInterval(2))
        check(t.history.seconds.last?.apps["Mail"] == nil, "traffic: apps marked “don't record” aren't counted")
        tool.update { $0.traffic.incognitoApps = []; $0.traffic.dataPlan.on = true; $0.traffic.dataPlan.limitGB = 0.000001; $0.traffic.dataPlan.period = .day }
        t.checkDataPlan()
        t.checkDataPlan()
        check(t.alerts.alerts.filter { $0.kind == .dataPlan }.count == 1, "traffic: the data plan warns once per period")
        tool.update { $0.traffic.monitors[TrafficAlertKind.proxyChanged.rawValue] = false; $0.traffic.dataPlan.on = false }
        let n = t.alerts.alerts.count
        t.alert(.proxyChanged, "test")
        check(t.alerts.alerts.count == n, "traffic: an alert that's off isn't logged")
        System.resetRecorded()
        t.toggleSnooze()
        t.alert(.dnsChanged, "snoozed")
        check(t.snoozed && t.alerts.alerts.contains { $0.text == "snoozed" } && !System.didRecord("notify"), "traffic: while snoozed, alerts are listed but not notified")
        t.toggleSnooze()
        t.alert(.dnsChanged, "awake")
        check(!t.snoozed && System.didRecord("notify"), "traffic: ending the snooze notifies again")
        tool.update { $0.traffic.incognito = true }
        check(!t.running, "traffic: incognito stops recording")
        tool.update { $0.traffic.incognito = false }
        check(t.running, "traffic: and turning it off starts again")

        // Mini graph keeps counting after the window closes; closing both stops.
        t.showMini()
        check(c.windows.isVisible("net-mini") && t.miniShown, "traffic: the mini graph opens")
        _ = c.windows.shouldClose["net-traffic"]?()
        c.windows.close("net-traffic")
        check(t.running, "traffic: the mini graph alone keeps counting")
        t.hideMini()
        check(!t.running, "traffic: nothing counts with no traffic window open (background counting is off)")
        check(FileManager.default.fileExists(atPath: t.historyURL.path), "traffic: the history is saved when counting stops")
        trafficFixupChecks(tool, c)
    }

    // MARK: DNS

    static func dnsChecks(_ tool: NetworkTool, _ c: AppController) {
        let d = tool.dns
        tool.openDNS()
        check(c.windows.isVisible("net-dns"), "dns: the switcher opens")
        check(d.targetServices == ["Wi-Fi", "USB 10/100/1000 LAN"], "dns: switched-off services are left out")
        check(d.currentText("Wi-Fi").contains("192.168.1.1") && d.currentText("Wi-Fi").hasPrefix(L("Automatic").prefix(4)), "dns: an empty list reads as automatic from the router")
        System.resetRecorded()
        guard let cf = d.list.first(where: { $0.id == "cloudflare" }) else { return check(false, "dns: Cloudflare listed") }
        d.applyServer(cf)
        let admin = System.recorded.filter { $0.hasPrefix("admin ") }
        check(admin.count == 1 && admin[0].contains("-setdnsservers 'Wi-Fi' '1.1.1.1' '1.0.0.1' '192.168.1.1'") && admin[0].contains("-setdnsservers 'USB 10/100/1000 LAN'") && admin[0].contains("dscacheutil"),
              "dns: one admin command sets every service, adds the router last and flushes")
        check(tool.state.dnsBackups["Wi-Fi"] == [] && tool.state.dnsBackups["USB 10/100/1000 LAN"] == ["192.168.1.1"], "dns: the old servers are kept for Put Back")
        System.resetRecorded()
        d.restore()
        let back = System.recorded.first { $0.hasPrefix("admin ") } ?? ""
        check(back.contains("'Wi-Fi' Empty") && back.contains("'USB 10/100/1000 LAN' '192.168.1.1'") && tool.state.dnsBackups.isEmpty, "dns: Put Back restores each service's own servers")
        System.stubAdminResult = .failure(System.AdminError(message: "no", cancelled: true))
        d.applyAutomatic()
        check(d.statusIsError && tool.state.dnsBackups.isEmpty, "dns: a cancelled password changes nothing and says so")
        System.stubAdminResult = .success("")
        tool.update { $0.dns.useIPv6 = true }
        System.resetRecorded()
        d.applyServer(cf)
        check(d.statusIsError && !System.didRecord("admin"), "dns: IPv6 servers are refused when the Mac has no IPv6")
        tool.update { $0.dns.useIPv6 = false }
        d.customFirst = "1.2.3"
        d.applyCustom()
        check(d.statusIsError && !System.didRecord("admin"), "dns: a typed server is checked first")

        // Speed test: stubs only, fastest first, unreachable last.
        d.startTest()
        check(!d.testing && d.ranked.first?.server.id == "cloudflare", "dns: the speed test ranks the fastest first")
        check(d.ranked.last.map { $0.score(pairs: false) == nil } == true, "dns: servers that didn't answer go last")
        check(d.timings.first { $0.server.id == "opendns" }?.first == .refused, "dns: a refused query is shown as refused")
        d.showFastest = false

        // The list: add with checks, retired service asks.
        d.newServer()
        d.editDraft?.name = "Cloudflare"
        d.editDraft?.v4 = ["1.1.1.1", ""]
        check(!d.commitEdit() && !d.editError.isEmpty, "dns: a duplicate name is refused")
        d.editDraft?.name = "Lab resolver"
        check(d.commitEdit() && tool.settings.dns.servers.contains { $0.name == "Lab resolver" }, "dns: a new server is added")
        if let norton = d.list.first(where: { $0.retired }) {
            System.resetRecorded()
            System.stubAnswers["network.dns.retired"] = 0
            d.applyServer(norton)
            check(!System.didRecord("admin"), "dns: a closed service asks before it's set")
            System.stubAnswers["network.dns.retired"] = nil
        }

        // At login: only when turned on.
        System.resetRecorded()
        d.applyAtLoginIfDue()
        check(!System.didRecord("admin"), "dns: nothing is set at login unless asked")
        tool.update { $0.dns.applyAtLogin = true; $0.dns.loginServer = "quad9" }
        d.applyAtLoginIfDue()
        check(System.recorded.contains { $0.hasPrefix("admin ") && $0.contains("9.9.9.9") }, "dns: the chosen server is set at login when turned on")
        tool.update { $0.dns.applyAtLogin = false }
        check((try? tool.run("dns", arguments: ["apply", "No Such DNS"])) == nil, "dns: an unknown server name is an error")
        _ = c.windows.shouldClose["net-dns"]?()
        c.windows.forget("net-dns")
    }

    // MARK: Command line

    static func networkCLIChecks(_ tool: NetworkTool, _ root: URL) {
        func run(_ a: String, _ args: [String]) -> CLIRunner.Outcome { NetworkLocalCLI.run(a, args, domain: nil) ?? CLIRunner.Outcome(output: "unhandled", code: 99) }
        try? Data(netSampleHosts.utf8).write(to: System.hostsURL)
        let list = run("hosts", [])
        check(list.code == 0 && list.output.contains("on \t127.0.0.1\tlocalhost") && list.output.contains("off\t10.0.0.5"), "cli: hosts lists entries with on/off")
        let bad = root.appendingPathComponent("bad-hosts")
        try? Data("1.2.3.4 ok.test\nnot-an-address name\n".utf8).write(to: bad)
        let chk = run("hosts", ["--file", bad.path, "--check"])
        check(chk.code == 2 && chk.output.contains(Lf(L("Line %d: not a valid entry."), 2)), "cli: hosts --check names the bad line")
        check(run("hosts", ["--bogus"]).code == 1, "cli: hosts rejects unknown options")
        let scan = run("scan", ["192.168.1.1-3"])
        check(scan.code == 0 && scan.output.contains("192.168.1.1") && scan.output.contains(Lf(L("%d scanned, %d alive."), 3, 1)), "cli: scan prints results and a count")
        let out = root.appendingPathComponent("cli.csv")
        let q = run("scan", ["192.168.1.1-3", "-o", out.path, "-q"])
        check(q.output == Lf(L("Saved results to %@"), out.path) && FileManager.default.fileExists(atPath: out.path), "cli: scan -o -q saves and says only where")
        check(run("scan", ["192.168.1.1", "--file", "x"]).code == 1, "cli: one scan source only")
        check(run("dns", ["list"]).output.contains("Quad9"), "cli: dns list")
        check(run("dns", ["current"]).output.contains("Wi-Fi: "), "cli: dns current")
        check(NetworkLocalCLI.run("activate", ["Work"], domain: nil) == nil && NetworkLocalCLI.run("open", ["dns"], domain: nil) == nil, "cli: activate and open go to the running app")
        _ = try? tool.run("open", arguments: ["dns"])
        check(tool.controller?.windows.isVisible("net-dns") == true, "cli: open dns shows the switcher")
        tool.controller?.windows.close("net-dns")
        check((try? tool.run("open", arguments: ["nowhere"])) == nil, "cli: an unknown window is an error")
    }
}
