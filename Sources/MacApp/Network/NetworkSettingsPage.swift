import AppKit
import SwiftUI
import ToolboxCore

/// Network Tools' page below the tool's switch. Settings apply at once.
struct NetworkSettingsPage: View {
    @ObservedObject var tool: NetworkTool
    @State private var editingOpener: Opener?
    @State private var vendorNote: (text: String, error: Bool) = ("", false)

    func b<T>(_ kp: WritableKeyPath<NetworkSettings, T>) -> Binding<T> { Binding(get: { tool.settings[keyPath: kp] }, set: { v in tool.update { $0[keyPath: kp] = v } }) }
    func note(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    func intField(_ title: String, _ kp: WritableKeyPath<NetworkSettings, Int>, range: ClosedRange<Int>, suffix: String = "") -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, value: Binding(get: { tool.settings[keyPath: kp] }, set: { v in tool.update { $0[keyPath: kp] = min(range.upperBound, max(range.lowerBound, v)) } }), format: .number)
                .textFieldStyle(.roundedBorder).frame(width: 80).multilineTextAlignment(.trailing).labelsHidden()
            if !suffix.isEmpty { Text(suffix).foregroundStyle(.secondary) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            WrapRow {
                Button(L("Hosts Editor")) { tool.openHosts() }.disabled(!tool.partOn("hosts"))
                Button(L("Network Scanner")) { tool.openScanner() }.disabled(!tool.partOn("scanner"))
                Button(L("Traffic")) { tool.openTraffic() }.disabled(!tool.partOn("traffic"))
                Button(L("DNS Switcher")) { tool.openDNS() }.disabled(!tool.partOn("dns"))
            }
            hostsCard.anchor("network.hosts").greyed(!tool.partOn("hosts"))
            profilesCard.anchor("network.profiles").greyed(!tool.partOn("hosts"))
            scannerCard.anchor("network.scanner").greyed(!tool.partOn("scanner"))
            openersCard.anchor("network.openers").greyed(!tool.partOn("scanner"))
            trafficCard.anchor("network.traffic").greyed(!tool.partOn("traffic"))
            dnsCard.anchor("network.dns").greyed(!tool.partOn("dns"))
        }
        .sheet(item: $editingOpener) { o in OpenerSheet(tool: tool, opener: o) }
    }

    // MARK: Hosts

    var hostsCard: some View {
        Card(L("Hosts editor"), symbol: "doc.text.magnifyingglass") {
            Toggle(L("Show the warning when the editor opens"), isOn: b(\.hosts.showWarning))
            Toggle(L("Open in table view (off: text view)"), isOn: b(\.hosts.startInTable))
            Toggle(L("Colour comments and addresses in text view"), isOn: b(\.hosts.syntaxColours))
            Picker(L("Save the file as"), selection: b(\.hosts.encoding)) { ForEach(HostsEncoding.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            Toggle(L("Indent active lines to line up with turned-off ones"), isOn: b(\.hosts.indentActive))
            note(L("Off: lines you don't touch keep their own spacing, and new lines copy the file's style."))
            Picker(L("New lines that aren't entries go"), selection: b(\.hosts.additionalAtTop)) { Text(L("At the top")).tag(true); Text(L("At the bottom")).tag(false) }
            Toggle(L("Count localhost and 0.0.0.0 lines as duplicates"), isOn: b(\.hosts.loopbackDuplicates))
            Divider()
            Toggle(L("Back up the hosts file before the first save of each session"), isOn: b(\.hosts.backups))
            HStack {
                Text(L("Backup folder"))
                Text(tool.settings.hosts.backupFolder.isEmpty ? L("The app's own folder") : (tool.settings.hosts.backupFolder as NSString).abbreviatingWithTildeInPath).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(L("Choose…")) { if let u = System.chooseFolder(title: L("Choose a Backup Folder")) { tool.update { $0.hosts.backupFolder = u.path } } }
                if !tool.settings.hosts.backupFolder.isEmpty { Button(L("Default")) { tool.update { $0.hosts.backupFolder = "" } } }
            }.disabled(!tool.settings.hosts.backups)
            Picker(L("Remove old backups"), selection: b(\.hosts.cleanup)) { ForEach(HostsBackups.Cleanup.allCases, id: \.self) { Text($0.title).tag($0) } }.disabled(!tool.settings.hosts.backups)
            if tool.settings.hosts.cleanup != .never {
                intField(L("Always keep the newest"), \.hosts.keepCount, range: 1...100, suffix: L("backups"))
                if tool.settings.hosts.cleanup == .ageAndCount { intField(L("Remove older than"), \.hosts.keepDays, range: 1...365, suffix: L("days")) }
            }
            note(L("Old backups go to the Trash."))
        }
    }

    var profilesCard: some View {
        Card(L("Hosts profiles"), symbol: "square.stack.3d.up") {
            Picker(L("Check remote files every"), selection: b(\.hosts.remoteInterval)) { ForEach(RemoteHosts.intervals, id: \.self) { Text(RemoteHosts.intervalTitle($0)).tag($0) } }
            note(L("Only while you have remote files. When the active file changes, the update waits until you click Apply (it asks for your password)."))
            Toggle(L("Notify when a profile is activated"), isOn: b(\.hosts.notifyActivated))
            Toggle(L("When another app changes the hosts file, offer to put the active profile back"), isOn: b(\.hosts.offerRestore))
            note(L("Shortcuts for the previous and next profile are in Settings › Shortcuts (⌃⌥⇧⌘[ and ⌃⌥⇧⌘] by default)."))
        }
    }

    // MARK: Scanner

    var scannerCard: some View {
        Card(L("Network scanner"), symbol: "dot.radiowaves.left.and.right") {
            Picker(L("Speed"), selection: Binding(get: { tool.settings.scanner.options.speedLevel }, set: { v in let s = ScanOptions.speed(v); tool.update { $0.scanner.options.threads = s.threads; $0.scanner.options.delayMs = s.delayMs } })) {
                Text(L("Gentle")).tag(0); Text(L("Slow")).tag(1); Text(L("Normal")).tag(2); Text(L("Fast")).tag(3); Text(L("Fastest")).tag(4)
            }
            intField(L("Threads (devices asked at once)"), \.scanner.options.threads, range: ScanOptions.threadRange)
            intField(L("Delay between new threads"), \.scanner.options.delayMs, range: 0...2000, suffix: L("ms"))
            note(L("Many threads can upset routers and other people's work on a shared network. Use Test Thread Count in the scanner to check."))
            Picker(L("Find devices by"), selection: b(\.scanner.options.method)) { ForEach(ProbeMethod.allCases, id: \.self) { Text($0.title).tag($0) } }
            intField(L("Pings per device"), \.scanner.options.probes, range: ScanOptions.probeRange)
            intField(L("Ping timeout"), \.scanner.options.pingTimeoutMs, range: 100...20000, suffix: L("ms"))
            Toggle(L("Look up MAC addresses on this Mac's own networks (ARP)"), isOn: b(\.scanner.options.arpOnLocal))
            Toggle(L("Scan ports on devices that didn't answer"), isOn: b(\.scanner.options.scanDeadHosts))
            Toggle(L("Skip network and broadcast addresses (.0 and .255)"), isOn: b(\.scanner.options.skipBroadcast))
            Toggle(L("Look up names (reverse DNS)"), isOn: b(\.scanner.options.lookUpNames))
            Toggle(L("Read web servers' names (Web server column)"), isOn: b(\.scanner.options.webServerColumn))
            Divider()
            HStack {
                Text(L("Ports"))
                TextField(L("Ports"), text: b(\.scanner.options.ports), prompt: Text("80,443,8080,1-1024")).textFieldStyle(.roundedBorder).labelsHidden()
                Menu(L("Common")) { ForEach(PortList.presets, id: \.1) { w in Button("\(w.0): \(w.1)") { tool.update { $0.scanner.options.ports = w.1 } } } }.fixedSize()
            }
            if let p = portProblem { Text(p).font(.caption).foregroundStyle(.red) }
            intField(L("Port timeout"), \.scanner.options.portTimeoutMs, range: 50...20000, suffix: L("ms"))
            Toggle(L("Shorten the port timeout from the ping time"), isOn: b(\.scanner.options.adaptPortTimeout))
            Text(L("Look for services")).font(.subheadline.bold())
            WrapRow {
                ForEach(ServiceKind.allCases, id: \.self) { k in
                    Toggle(k.title, isOn: Binding(get: { tool.settings.scanner.options.lookFor.contains(k) }, set: { on in tool.update { if on { $0.scanner.options.lookFor.append(k) } else { $0.scanner.options.lookFor.removeAll { $0 == k } } } }))
                        .toggleStyle(.checkbox).fixedSize()
                }
            }
            Toggle(L("Ask for NetBIOS name, workgroup and signed-in user (Windows file sharing)"), isOn: Binding(get: { tool.settings.scanner.options.netbiosLookup ?? true }, set: { v in tool.update { $0.scanner.options.netbiosLookup = v } }))
            note(L("Date and time zone aren't asked: Windows reports them only through its own remote calls."))
            Toggle(L("HTTP probe on web ports (the HTTP probe column)"), isOn: Binding(get: { tool.settings.scanner.options.httpProbe ?? false }, set: { v in tool.update { $0.scanner.options.httpProbe = v } }))
            if tool.settings.scanner.options.httpProbe == true {
                HStack {
                    Text(L("Page"))
                    TextField("", text: Binding(get: { tool.settings.scanner.options.httpPath ?? HTTPProbe.defaultPath }, set: { v in tool.update { $0.scanner.options.httpPath = v } }), prompt: Text("/")).textFieldStyle(.roundedBorder).frame(maxWidth: 160)
                    Text(L("Look for"))
                    TextField("", text: Binding(get: { tool.settings.scanner.options.httpPattern ?? "" }, set: { v in tool.update { $0.scanner.options.httpPattern = v } }), prompt: Text(L("page title"))).textFieldStyle(.roundedBorder)
                }
                if let p = HTTPProbe.problem(tool.settings.scanner.options.httpPattern ?? "") { Text(p).font(.caption).foregroundStyle(.red) }
                note(L("The column shows the first group of the pattern (a regular expression), the whole match, or the page title when the pattern is empty."))
            }
            Divider()
            Picker(L("Show"), selection: b(\.scanner.display)) { ForEach(DisplayFilter.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            note(L("Hidden rows stay in the results and in exports of all results."))
            Toggle(L("Ask before a new scan replaces results"), isOn: b(\.scanner.confirmNewScan))
            Toggle(L("Show a summary when a scan ends"), isOn: b(\.scanner.showSummary))
            WrapRow {
                HStack { Text(L("Not available")); TextField("", text: b(\.scanner.labels.notAvailable)).textFieldStyle(.roundedBorder).frame(width: 90).labelsHidden() }.fixedSize()
                HStack { Text(L("Not scanned")); TextField("", text: b(\.scanner.labels.notScanned)).textFieldStyle(.roundedBorder).frame(width: 120).labelsHidden() }.fixedSize()
            }
            WrapRow {
                Picker(L("CSV separator"), selection: b(\.scanner.csvSeparator)) { Text(L("Comma")).tag(","); Text(L("Semicolon")).tag(";"); Text(L("Tab")).tag("\t") }.fixedSize()
                Picker(L("MAC separator"), selection: b(\.scanner.macSeparator)) { Text("00:11").tag(":"); Text("00-11").tag("-"); Text("0011").tag("") }.fixedSize()
            }
            HStack {
                Text(L("Manufacturer list"))
                Text(tool.settings.scanner.vendorFile.isEmpty ? L("Short built-in list") : (tool.settings.scanner.vendorFile as NSString).lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button(L("Choose…")) { if let u = System.chooseFiles(title: L("Choose the IEEE list (oui.txt)"), types: [.plainText], folders: false).first { tool.update { $0.scanner.vendorFile = u.path } } }
                if !tool.settings.scanner.vendorFile.isEmpty { Button(L("Built-in")) { tool.update { $0.scanner.vendorFile = "" } } }
            }
            HStack {
                Button(L("Download the Full List")) { tool.downloadVendorList { t, e in vendorNote = (t, e) } }
                if !vendorNote.text.isEmpty { Text(vendorNote.text).font(.caption).foregroundStyle(vendorNote.error ? .red : .secondary).lineLimit(2) }
            }
            note(L("Downloads the IEEE's public list of makers (about 5 MB) into the app's folder. You can also choose a copy of oui.txt yourself."))
        }
    }

    var portProblem: String? {
        do { _ = try PortList.parse(tool.settings.scanner.options.ports); return nil } catch { return error.localizedDescription }
    }

    var openersCard: some View {
        Card(L("Open With commands"), symbol: "terminal") {
            note(L("Run on the selected devices from the scanner (⌘1–⌘9 for the first nine). {address}, {name}, {mac}, {ports}, {port}, {vendor} and {comment} are filled in, quoted."))
            ForEach(Array(tool.settings.scanner.openers.enumerated()), id: \.element.id) { i, o in
                HStack {
                    Text(i < 9 ? "⌘\(i + 1)" : "").font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 26, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(o.name)
                        Text(o.command).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    if o.inTerminal { Image(systemName: "terminal").foregroundStyle(.secondary).help(L("Runs in Terminal")) }
                    Button { tool.update { s in if i > 0 { s.scanner.openers.swapAt(i, i - 1) } } } label: { Image(systemName: "chevron.up") }.buttonStyle(.borderless).disabled(i == 0).accessibilityLabel(L("Move Up"))
                    Button { tool.update { s in if i + 1 < s.scanner.openers.count { s.scanner.openers.swapAt(i, i + 1) } } } label: { Image(systemName: "chevron.down") }.buttonStyle(.borderless).disabled(i + 1 == tool.settings.scanner.openers.count).accessibilityLabel(L("Move Down"))
                    Button(L("Edit…")) { editingOpener = o }
                    Button { tool.update { $0.scanner.openers.removeAll { $0.id == o.id } } } label: { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel(L("Remove"))
                }
            }
            HStack {
                Button(L("Add…")) { editingOpener = Opener(name: "", command: "", inTerminal: true) }
                Spacer()
                Button(L("Restore Defaults")) { tool.update { $0.scanner.openers = Openers.defaults } }
            }
        }
    }

    // MARK: Traffic

    var trafficCard: some View {
        Card(L("Traffic"), symbol: "chart.xyaxis.line") {
            Toggle(L("Keep counting when no traffic window is open"), isOn: b(\.traffic.recordInBackground))
            note(L("Off: traffic is counted only while the Traffic window or the mini graph is open."))
            Picker(L("Show speeds in"), selection: b(\.traffic.units)) { ForEach(TrafficFormat.Units.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            Picker(L("Graph colours"), selection: b(\.traffic.theme)) { ForEach(TrafficSettings.GraphTheme.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            Toggle(L("Shade times when the Mac was idle"), isOn: b(\.traffic.markIdle))
            Toggle(L("Show host names (reverse DNS)"), isOn: b(\.traffic.reverseDNS))
            Toggle(L("VirusTotal check of apps that use the network"), isOn: b(\.traffic.virusTotal))
            Toggle(L("Check new apps automatically"), isOn: b(\.traffic.virusTotalAuto)).disabled(!tool.settings.traffic.virusTotal).padding(.leading, 20)
            Text(L("Sends each program's SHA-256 fingerprint (never the file) to VirusTotal with the key saved in System Diagnostics › Launch items.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LabeledSlider(title: L("Mini graph opacity"), value: Binding(get: { tool.settings.traffic.miniOpacity * 100 }, set: { v in tool.traffic.setMiniOpacity(v / 100) }), range: 30...100, step: 5, format: "%.0f %%")
            Divider()
            Text(L("Alerts")).font(.subheadline.bold())
            ForEach(TrafficAlertKind.allCases, id: \.self) { k in
                Toggle(k.title, isOn: Binding(get: { tool.settings.traffic.monitor(k) }, set: { v in tool.update { $0.traffic.monitors[k.rawValue] = v } }))
            }
            Toggle(L("Show notifications for alerts"), isOn: b(\.traffic.notifications))
            note(L("Alerts are always kept in the Alerts list. New apps learned in the first ten minutes aren't announced."))
            Divider()
            Toggle(L("Data plan"), isOn: b(\.traffic.dataPlan.on))
            WrapRow {
                HStack {
                    TextField(L("Limit"), value: b(\.traffic.dataPlan.limitGB), format: .number).textFieldStyle(.roundedBorder).frame(width: 80).labelsHidden()
                    Text(L("GB per"))
                    Picker("", selection: b(\.traffic.dataPlan.period)) { ForEach(DataPlan.Period.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
                }.fixedSize()
                if tool.settings.traffic.dataPlan.period == .month {
                    Stepper(Lf(L("starts on day %d"), tool.settings.traffic.dataPlan.resetDay), value: b(\.traffic.dataPlan.resetDay), in: 1...28).fixedSize()
                }
            }.disabled(!tool.settings.traffic.dataPlan.on)
            Divider()
            Toggle(L("Remove apps that were uninstalled"), isOn: b(\.traffic.removeUninstalled))
            Toggle(L("Remove apps not seen for 30 days"), isOn: b(\.traffic.removeInactive))
            if !tool.settings.traffic.incognitoApps.isEmpty {
                Text(L("Not recorded")).font(.subheadline.bold())
                WrapRow {
                    ForEach(tool.settings.traffic.incognitoApps, id: \.self) { a in
                        Button { tool.traffic.toggleIncognito(a) } label: { Label(a, systemImage: "xmark.circle") }.help(L("Record this app again"))
                    }
                }
            }
        }
    }

    // MARK: DNS

    var dnsCard: some View {
        Card(L("DNS switcher"), symbol: "server.rack") {
            Toggle(L("Use IPv6 servers"), isOn: b(\.dns.useIPv6))
            Toggle(L("Clear the DNS cache after each change"), isOn: b(\.dns.flushOnChange))
            Toggle(L("Add the router as the last server (IPv4)"), isOn: b(\.dns.routerFallback))
            note(L("If the chosen servers stop answering, names still work through the router."))
            intField(L("Speed test timeout"), \.dns.timeoutMs, range: 1...5000, suffix: L("ms"))
            HStack { Text(L("Speed test looks up")); TextField("", text: b(\.dns.testName)).textFieldStyle(.roundedBorder).labelsHidden() }
            Toggle(L("Rank by both servers (average)"), isOn: b(\.dns.rankPairs))
            Toggle(L("Keep the list sorted by name"), isOn: b(\.dns.keepSorted))
            HStack { Text(L("Look-up link")); TextField("", text: Binding(get: { tool.settings.dns.lookupLinks.first ?? "" }, set: { v in tool.update { $0.dns.lookupLinks = v.isEmpty ? [] : [v] } })).textFieldStyle(.roundedBorder).labelsHidden() }
            note(L("{address} is replaced with the server's address."))
            Divider()
            Toggle(L("Set a server when the app starts at login"), isOn: b(\.dns.applyAtLogin))
            Picker(L("Server"), selection: b(\.dns.loginServer)) {
                Text(L("Automatic (from the router)")).tag("automatic")
                ForEach(DNSList.sorted(tool.settings.dns.servers)) { Text($0.name).tag($0.id) }
            }.disabled(!tool.settings.dns.applyAtLogin)
            note(L("This asks for your password at each login."))
        }
    }
}

struct OpenerSheet: View {
    @ObservedObject var tool: NetworkTool
    @State var opener: Opener
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    init(tool: NetworkTool, opener: Opener) { self.tool = tool; _opener = State(initialValue: opener) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tool.settings.scanner.openers.contains { $0.id == opener.id } ? L("Edit Command") : L("Add Command")).font(.headline)
            TextField(L("Name"), text: $opener.name).textFieldStyle(.roundedBorder)
            TextField(L("Command"), text: $opener.command, prompt: Text("ssh {address}")).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
            TextField(L("Working folder"), text: $opener.folder, prompt: Text(L("Optional"))).textFieldStyle(.roundedBorder)
            Toggle(L("Run in Terminal"), isOn: $opener.inTerminal).toggleStyle(.checkbox)
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) {
                    if let e = Openers.problem(opener) { error = e; return }
                    tool.update { s in if let i = s.scanner.openers.firstIndex(where: { $0.id == opener.id }) { s.scanner.openers[i] = opener } else { s.scanner.openers.append(opener) } }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 420)
    }
}
