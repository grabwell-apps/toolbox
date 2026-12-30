import AppKit
import SwiftUI
import ToolboxCore

/// Network Tools windows drawn off screen from the self-test's stubs (scratch hosts file, stub interfaces, probes,
/// DNS answers and traffic readings; `System.realNetReads` is printed if anything real was read).
extension Snapshot {
    static func networkSnapshots(_ tool: NetworkTool, model: AppModel, c: AppController, root: URL,
                                 save: (AnyView, String, CGFloat, CGFloat?) -> Void, settings: (String, String, CGFloat, CGFloat) -> Void) {
        let base = root.appendingPathComponent("NetSnap")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        SelfTest.installNetworkStubs(base)
        let reads = System.realNetReads
        if !tool.active { _ = model.setEnabled("network", true) }

        settings("network", "settings-network-laptop", 1100, 720)
        settings("network", "settings-network-min", 480, 480)
        save(AnyView(NetworkSettingsPage(tool: tool).padding(24)), "page-network-settings-wide-full", 900, nil)
        save(AnyView(NetworkSettingsPage(tool: tool).padding(24)), "page-network-settings-narrow-full", 480, nil)

        // Hosts editor: a local profile with a duplicate, a long line and a bad line; a remote and a combined one.
        let h = tool.hosts
        try? FileManager.default.removeItem(at: h.folder)
        h.load()
        h.warningShown = true
        h.setText(SelfTest.netSampleHosts + "10.0.0.7 api.test\n300.1.1.1 broken.test\n127.0.0.1 a.test b.test c.test d.test e.test f.test g.test h.test i.test j.test\n")
        save(AnyView(HostsEditorView(session: h)), "net-hosts-laptop", 1100, 700)
        save(AnyView(HostsEditorView(session: h)), "net-hosts-min", 600, 480)
        h.warningShown = false
        h.textMode = true
        save(AnyView(HostsEditorView(session: h)), "net-hosts-text-laptop", 1100, 700)
        save(AnyView(HostsEditorView(session: h)), "net-hosts-text-min", 600, 480)
        h.textMode = false
        h.showFilter = true
        h.filter.onlyDuplicates = true
        h.outsideChange = true
        save(AnyView(HostsEditorView(session: h)), "net-hosts-filter-outside-min", 600, 480)
        h.filter = HostsFilter(); h.showFilter = false; h.outsideChange = false
        let remote = "https://lists.example/hosts.txt"
        System.stubRemote[remote] = RemoteHosts.Reply(status: 200, contentType: "text/plain", body: Data("0.0.0.0 ads.example\n".utf8))
        h.addRemote(remote)
        SelfTest.wait(until: { h.downloading == 0 })
        h.newCombined()
        if let first = h.library.profiles.first { h.toggleMember(first.id, in: h.selected) }
        h.renaming = nil
        save(AnyView(HostsEditorView(session: h)), "net-hosts-combined-update-min", 600, 480)
        save(AnyView(EntrySheet(session: h, draft: HostsSession.EntryDraft(id: nil, address: "300.1.1.1", names: "bad_name!", comment: "", active: true))), "net-hosts-entry", 440, 300)
        save(AnyView(AdditionalSheet(session: h, text: "##\n# Host Database\n##\n")), "net-hosts-other-lines", 540, 360)
        save(AnyView(RemoteSheet(session: h, text: "")), "net-hosts-remote", 460, 180)

        // Scanner: a finished scan with services expanded, the details pane, saved devices, columns and summary.
        guard let s = tool.openScanner() else { return }
        save(AnyView(ScannerView(session: s)), "net-scanner-empty-min", 680, 420)
        s.target = "192.168.1.1-40"
        s.start()
        s.summary = nil
        s.expandAll()
        s.selection = ["192.168.1.1"]
        save(AnyView(ScannerView(session: s)), "net-scanner-laptop", 1100, 700)
        save(AnyView(ScannerView(session: s)), "net-scanner-min", 680, 420)
        // The columns of the first real-Mac run, with the details pane (a toolbar button was once cut off).
        let savedColumns = tool.settings.scanner.columns
        tool.update { $0.scanner.columns = [.status, .address, .ping, .name, .ports, .mac, .vendor, .comment]; $0.scanner.detailsPane = true }
        save(AnyView(ScannerView(session: s)), "net-scanner-eight-columns-laptop", 1100, 680)
        save(AnyView(ScannerView(session: s)), "net-scanner-eight-columns-min", 680, 420)
        tool.update { $0.scanner.columns = savedColumns }
        s.source = .random
        save(AnyView(ScannerView(session: s)), "net-scanner-random-min", 680, 420)
        s.source = .file
        save(AnyView(ScannerView(session: s)), "net-scanner-file-min", 680, 420)
        s.source = .range
        s.selection = ["192.168.1.30"]
        s.saveSelectedDevices()
        s.tab = .saved
        save(AnyView(ScannerView(session: s)), "net-scanner-saved-min", 680, 420)
        s.tab = .results
        save(AnyView(ColumnChooser(session: s)), "net-scanner-columns", 420, 520)
        s.summary = ScanSummary(completed: true, seconds: 3.2, scanned: 40, alive: 4, withPorts: 2)
        save(AnyView(SummarySheet(session: s)), "net-scanner-summary", 340, 280)
        s.summary = nil
        save(AnyView(DeviceSheet(session: s, draft: SavedDevice(name: "", address: "", mac: ""))), "net-scanner-device", 380, 240)
        save(AnyView(NameSheet(title: L("Save This Target"), prompt: L("Name"), text: "Home", action: L("Save"), commit: { _ in }, cancel: {})), "net-scanner-target", 340, 130)

        // Traffic: a few readings, the three tabs, the mini graph.
        let t = tool.traffic
        tool.openTraffic()
        let now = Date()
        var readings: [String] = []
        for k in 0..<30 {
            let n = Int64(k)
            let safari: (Int64, Int64) = (n * n * 40_000, n * 4_000)
            let mail: (Int64, Int64) = (n * 9_000, n * 900)
            readings.append(SelfTest.nettopText(safari: safari, mail: mail))
        }
        System.stubNettop = readings
        for k in 0..<30 { t.tick(now: now.addingTimeInterval(Double(k - 30))) }
        t.alert(.dnsChanged, L("The Mac's DNS servers changed."))
        save(AnyView(TrafficView(session: t)), "net-traffic-laptop", 1000, 640)
        t.zoom = 4; t.position = 0.6
        save(AnyView(TrafficView(session: t)), "net-traffic-min", 620, 420)
        t.zoom = 1; t.position = 1
        t.tab = .usage
        save(AnyView(TrafficView(session: t)), "net-traffic-usage-min", 620, 420)
        t.usageView = .hosts
        save(AnyView(TrafficView(session: t)), "net-traffic-hosts-laptop", 1000, 640)
        t.tab = .alerts
        save(AnyView(TrafficView(session: t)), "net-traffic-alerts-min", 620, 420)
        t.tab = .graph
        save(AnyView(MiniTrafficView(session: t)), "net-traffic-mini", 260, 120)
        save(AnyView(MiniTrafficView(session: t)), "net-traffic-mini-min", 200, 96)

        // DNS switcher and the speed test.
        let d = tool.dns
        d.refresh()
        tool.update { s in
            s.dns.groups = ["Office"]
            var o = DNSServer(name: "Office resolver", group: .custom, v4: ["10.0.0.53"]); o.groupName = "Office"
            s.dns.servers.append(o)
            s.dns.skipTest = ["opendns"]
        }
        save(AnyView(DNSView(session: d)), "net-dns-laptop", 1000, 640)
        save(AnyView(DNSView(session: d)), "net-dns-min", 560, 420)
        d.startTest()
        save(AnyView(FastestSheet(session: d)), "net-dns-fastest", 600, 420)
        save(AnyView(DNSServerSheet(session: d, draft: DNSServer(name: "", group: .custom, v4: ["", ""], v6: ["", ""]))), "net-dns-server", 440, 340)
        save(AnyView(OpenerSheet(tool: tool, opener: Opener(name: "SSH", command: "ssh {address}", inTerminal: true))), "net-opener", 440, 240)

        tool.traffic.stopAll()
        for x in tool.scanners { x.stopScan(force: true) }
        System.stubHostsURL = nil
        if System.realNetReads != reads { print("Snapshot warning: \(System.realNetReads - reads) real network reads") }
    }
}
