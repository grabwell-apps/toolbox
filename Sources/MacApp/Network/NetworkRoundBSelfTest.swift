import AppKit
import ToolboxCore

/// Round B checks for Network Tools: NetBIOS, OS guess and HTTP probe columns, printer install, the maker list
/// download, the hosts log, device / ARP / app-change / away alerts, the timeline zoom, DNS groups, reordering and
/// test marks, and the Location request. Stubs only: nothing is sent, downloaded, installed or asked.
extension SelfTest {
    static func networkRoundBChecks(_ tool: NetworkTool, _ c: AppController, _ root: URL) {
        scannerRoundBChecks(tool, c)
        hostsRoundBChecks(tool)
        trafficRoundBChecks(tool, c)
        dnsRoundBChecks(tool, c)
        System.resetRecorded()
        System.requestLocation()
        check(System.didRecord("location request") && System.locationText(.denied).contains(L("System Settings")), "meter: Location is asked for only on request (recorded)")
    }

    static func scannerRoundBChecks(_ tool: NetworkTool, _ c: AppController) {
        guard let s = tool.openScanner() else { return check(false, "scanner B: opens") }
        let p = System.stubProber
        p.netbios["192.168.1.25"] = NetBIOS.answer(id: 1, names: [("DESK-PC", 0x00, false), ("OFFICE", 0x00, true), ("DESK-PC", 0x20, false), ("ANNA", 0x03, false)], mac: [0x3C, 0x22, 0xFB, 1, 2, 3])
        p.pages["192.168.1.1"] = "HTTP/1.0 200 OK\r\nServer: lighttpd\r\n\r\n<html><head><title>Router admin</title></head></html>"
        tool.update { $0.scanner.options.httpProbe = true; $0.scanner.columns += [.netbios, .workgroup, .user, .os, .http] }
        System.stubAnswers["network.scan.discard"] = 0
        s.target = "192.168.1.1-30"
        s.start()
        let labels = tool.settings.scanner.labels
        if let pc = s.results.first(where: { $0.address == "192.168.1.25" }), let router = s.results.first(where: { $0.address == "192.168.1.1" }) {
            check(ScanText.cell(pc, .netbios, labels: labels, comment: "") == "DESK-PC" && ScanText.cell(pc, .workgroup, labels: labels, comment: "") == "OFFICE"
                  && ScanText.cell(pc, .user, labels: labels, comment: "") == "ANNA", "scanner: NetBIOS name, workgroup and signed-in user columns")
            check(ScanText.cell(pc, .os, labels: labels, comment: "") == L("Windows") && ScanText.cell(router, .os, labels: labels, comment: "") != labels.notAvailable,
                  "scanner: the system column guesses from the TTL (128 = Windows)")
            check(ScanText.cell(router, .http, labels: labels, comment: "") == "Router admin", "scanner: the HTTP probe shows the page title")
            check(ScanText.details(pc, comment: "", labels: labels).contains { $0.0 == L("Workgroup") && $0.1 == "OFFICE" }, "scanner: the details pane lists NetBIOS and the system guess")
        } else { check(false, "scanner B: results present") }
        tool.update { $0.scanner.options.httpPattern = "Server: (\\S+)" }
        s.start()
        check(s.results.first { $0.address == "192.168.1.1" }?.http == "lighttpd", "scanner: the HTTP probe pattern's first group is shown")
        System.stubAnswers["network.scan.discard"] = nil
        tool.update { $0.scanner.options.httpProbe = nil; $0.scanner.options.httpPattern = nil; $0.scanner.columns = ScanColumn.defaults }

        // Add a printer: a device with IPP asks, then installs with the password (recorded).
        System.resetRecorded()
        var printer = HostResult(address: "192.168.1.40"); printer.status = .alive; printer.openPorts = [631]; printer.name = "office-printer.home"
        System.stubAnswers["network.add-printer"] = 0
        s.installPrinter(printer)
        check(System.recorded.contains { $0.hasPrefix("admin /usr/sbin/lpadmin -p 'office-printer' -E -v 'ipp://192.168.1.40/ipp/print' -m everywhere") }
              && s.status == Lf(L("Printer installed: “%@”."), "office-printer"), "scanner: a network printer is added with lpadmin after asking (recorded)")
        System.stubAdminResult = .failure(System.AdminError(message: "lpadmin: unable", cancelled: false))
        s.installPrinter(printer)
        check(s.statusIsError && s.status.contains("lpadmin: unable"), "scanner: a failed install says “installation failed” with the reason")
        System.stubAdminResult = .success("")
        System.stubAnswers["network.add-printer"] = 1
        System.resetRecorded()
        s.installPrinter(printer)
        check(!System.didRecord("admin"), "scanner: Cancel adds no printer")
        System.stubAnswers["network.add-printer"] = nil

        // The IEEE maker list download (stub data; nothing is fetched).
        var text = ""
        for i in 0..<150 { text += String(format: "%02X-%02X-%02X   (hex)\t\tMaker %d\n", 0x10, i / 256, i % 256, i) }
        text += "AC-DE-48   (hex)\t\tPrivate Maker\n"
        System.stubDownloads[NetworkTool.ieeeURL.absoluteString] = Data(text.utf8)
        var outcome = ("", false)
        tool.downloadVendorList { t, e in outcome = (t, e) }
        check(System.didRecord("download https://standards-oui.ieee.org/oui/oui.txt") && !outcome.1 && tool.settings.scanner.vendorFile.hasSuffix("oui.txt")
              && MACVendor.vendor("AC:DE:48:00:11:22") == "Private Maker", "scanner: the full IEEE maker list downloads into the app's folder and is used")
        System.stubDownloads = [:]
        tool.downloadVendorList { t, e in outcome = (t, e) }
        check(outcome.1, "scanner: a failed download keeps the current list and says so")
        tool.update { $0.scanner.vendorFile = "" }
        p.netbios = [:]; p.pages = [:]
    }

    static func hostsRoundBChecks(_ tool: NetworkTool) {
        let h = tool.hosts
        try? FileManager.default.removeItem(at: h.logURL)
        h.note("Saved “Test”.")
        h.note("Couldn't write", error: true)
        let log = (try? String(contentsOf: h.logURL, encoding: .utf8)) ?? ""
        check(log.components(separatedBy: "\n").filter { !$0.isEmpty }.count == 2 && log.contains("Saved “Test”.") && log.contains(L("Problem: ") + "Couldn't write"),
              "hosts: saves and problems go to a log file in the app's folder")
        System.resetRecorded()
        h.showLog()
        check(System.didRecord("open hosts.log"), "hosts: Show Log opens the log file")
        h.note("")
    }

    static func trafficRoundBChecks(_ tool: NetworkTool, _ c: AppController) {
        let t = tool.traffic
        t.ensureLoaded()
        // Devices joining and ARP spoofing, from the ARP cache only.
        tool.update { $0.traffic.monitors[TrafficAlertKind.deviceListChanged.rawValue] = true; $0.traffic.notifications = true }
        tool.state.knownDevices = [:]; tool.state.routerMAC = ""
        System.stubARP = ["192.168.1.1": "00:11:32:AA:BB:CC", "192.168.1.30": "F0:18:98:12:34:56"]
        let before = t.alerts.alerts.count
        t.watchDevices()
        check(t.alerts.alerts.count == before && tool.state.knownDevices.count == 2 && tool.state.routerMAC == "00:11:32:AA:BB:CC", "traffic: the first look at the network only learns the devices")
        System.stubARP["192.168.1.44"] = "00:17:88:01:02:03"
        t.watchDevices()
        check(t.alerts.alerts.last?.kind == .deviceListChanged && t.alerts.alerts.last?.text.contains("192.168.1.44") == true && t.alerts.alerts.last?.text.contains("Philips") == true,
              "traffic: a new device on the network raises “devices changed” with its maker")
        System.stubARP["192.168.1.1"] = "00:17:88:01:02:03"
        t.watchDevices()
        check(t.alerts.alerts.filter { $0.kind == .arpSpoofing }.count == 2, "traffic: the router answering from another device's address raises ARP spoofing alerts")
        System.stubARP = [:]
        tool.update { $0.traffic.monitors[TrafficAlertKind.deviceListChanged.rawValue] = false }

        // An app's program changed since it last used the network.
        if let path = t.history.apps["Safari"]?.path, !path.isEmpty {
            tool.state.appStamps = [:]
            System.stubProgramStamps[path] = "18.1 (100)|1000"
            t.watchApps(["Safari"])
            let n = t.alerts.alerts.count
            System.stubProgramStamps[path] = "18.2 (101)|2000"
            t.watchApps(["Safari"])
            check(t.alerts.alerts.count == n + 1 && t.alerts.alerts.last?.kind == .appChanged && t.alerts.alerts.last?.text.contains("18.2 (101)") == true,
                  "traffic: an app that changed version since it last used the network is reported")
            System.stubProgramStamps = [:]
        } else { check(false, "traffic B: Safari's path known") }

        // While you were away: one summary when the user comes back (on by choice).
        tool.update { $0.traffic.monitors[TrafficAlertKind.whileAway.rawValue] = true }
        t.awayStarted(at: Date().addingTimeInterval(-1))
        t.alert(.dnsChanged, "away 1")
        t.alert(.internetLost, "away 2")
        System.resetRecorded()
        t.awayEnded()
        check(t.alerts.alerts.last?.kind == .whileAway && t.alerts.alerts.last?.text.contains("2") == true && System.didRecord("notify \(TrafficAlertKind.whileAway.title)"),
              "traffic: coming back shows one summary of the alerts while away")
        t.awayEnded()
        check(t.alerts.alerts.filter { $0.kind == .whileAway }.count == 1, "traffic: the summary is shown once")
        tool.update { $0.traffic.monitors[TrafficAlertKind.whileAway.rawValue] = nil }

        // Timeline zoom.
        tool.openTraffic()
        let all = t.series().count
        t.zoom = 5; t.position = 1
        let zoomed = t.series()
        check(zoomed.count < all && zoomed.count >= all / 5 - 2 && zoomed.count <= all / 5 + 2, "traffic: zooming shows a fifth of the range")
        t.position = 0
        check(t.series().first.map { $0.t < (zoomed.first?.t ?? .distantPast) } == true, "traffic: the position slider moves to older points")
        t.zoom = 1; t.position = 1
        check(t.series().count == all, "traffic: zoom 1× shows the whole range again")
        _ = c.windows.shouldClose["net-traffic"]?()
        c.windows.close("net-traffic")
    }

    static func dnsRoundBChecks(_ tool: NetworkTool, _ c: AppController) {
        let d = tool.dns
        tool.openDNS()
        // Groups: add (checked), put a server in it, delete (servers move to My servers).
        System.stubTextAnswers["network.dns-group"] = "Office"
        d.addGroup()
        d.addGroup()
        check(tool.settings.dns.groups == ["Office"] && d.statusIsError, "dns: a group is added once")
        check(DNSList.sections(d.list, userGroups: tool.settings.dns.groups).contains("g:Office"), "dns: an empty group shows in the list")
        d.newServer(group: "Office")
        d.editDraft?.name = "Office resolver"
        d.editDraft?.v4 = ["10.0.0.53", ""]
        check(d.commitEdit() && tool.settings.dns.servers.first { $0.name == "Office resolver" }?.sectionKey == "g:Office", "dns: a server can be added to a group of your own")
        check(DNSList.export(tool.settings.dns.servers).contains("Office resolver\tOffice\t10.0.0.53"), "dns: export writes the group's name")
        System.stubAnswers["network.dns.delete-group"] = 0
        d.deleteGroup("Office")
        System.stubAnswers["network.dns.delete-group"] = nil
        check(tool.settings.dns.groups.isEmpty && tool.settings.dns.servers.first { $0.name == "Office resolver" }?.sectionKey == DNSGroup.custom.rawValue,
              "dns: deleting a group moves its servers to My servers")
        System.stubTextAnswers["network.dns-group"] = nil

        // Drag to reorder inside a group (turns Keep Sorted off).
        let general = d.list.filter { $0.sectionKey == DNSGroup.general.rawValue }.map(\.id)
        if general.count >= 2 {
            d.move(section: DNSGroup.general.rawValue, from: IndexSet(integer: general.count - 1), to: 0)
            let after = d.list.filter { $0.sectionKey == DNSGroup.general.rawValue }.map(\.id)
            check(!tool.settings.dns.keepSorted && after.first == general.last && after.count == general.count, "dns: dragging a server reorders its group and turns Keep Sorted off")
            tool.update { $0.dns.keepSorted = true }
        } else { check(false, "dns B: general servers") }

        // Speed test marks: Mark None refuses to test, one marked server is the only one asked.
        d.markAll(false)
        d.startTest()
        check(d.statusIsError && d.status == L("Mark at least one server to test.") && !d.testing, "dns: with nothing marked the test asks you to mark a server")
        d.setMarked("quad9", true)
        d.startTest()
        check(d.timings.count == 1 && d.timings.first?.server.id == "quad9" && d.fastestRows.count > 1 && d.fastestRows.dropFirst().allSatisfy { $0.timing == nil },
              "dns: only marked servers are tested; the rest show as not tested")
        d.markAll(true)
        check(tool.settings.dns.skipTest.isEmpty, "dns: Mark All marks every server again")
        d.showFastest = false
        tool.update { $0.dns.servers.removeAll { $0.name == "Office resolver" } }
        _ = c.windows.shouldClose["net-dns"]?()
        c.windows.forget("net-dns")
    }
}
