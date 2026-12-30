import AppKit
import IOKit
import IOKit.usb
import SwiftUI
import ToolboxCore

/// USB devices connected now and seen before. A watcher (only when a plug action is switched on) listens for macOS's
/// attach and detach events (no polling) to notify, open the window or run the user's commands.
final class USBSession: ObservableObject {
    unowned let tool: DiagTool
    @Published var selection: Set<String> = []
    @Published private(set) var version = 0
    @Published var message = ""
    @Published var properties: USBDevice?
    @Published var showColumns = false
    @Published var showSpeed = false
    @Published private(set) var speedRunning = false
    @Published private(set) var speedProgress = 0.0
    @Published private(set) var speedResult: SpeedResult?
    @Published var speedVolume = ""
    @Published var findText = ""
    private(set) var ids = USBIDs()
    private var notifyPort: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var pending: DispatchWorkItem?
    private var speedStop = false
    private var statusItem: NSStatusItem?

    init(tool: DiagTool) { self.tool = tool }
    var settings: USBSettings { tool.settings.usb }
    func update(_ f: (inout USBSettings) -> Void) { tool.update { f(&$0.usb) } }

    var rows: [USBDevice] {
        var f = settings.filter
        if !findText.isEmpty { f.text = findText }
        return settings.sort.sorted(tool.state.usbDevices.filter(f.passes)).map(named)
    }

    /// Vendor and product names from the usb.ids file the user chose, where macOS gave none.
    func named(_ d: USBDevice) -> USBDevice {
        guard ids.isLoaded else { return d }
        var d = d
        if d.vendorName.isEmpty, let v = ids.vendor(d.vendorID) { d.vendorName = v }
        if d.name.isEmpty || d.name.hasPrefix("USB"), let p = ids.product(d.vendorID, d.productID) { d.name = p }
        return d
    }

    func loadIDs() {
        guard !settings.idsFile.isEmpty, let t = try? String(contentsOfFile: (settings.idsFile as NSString).expandingTildeInPath, encoding: .utf8) else { ids = USBIDs(); return }
        ids = USBIDs.parse(t)
    }

    /// Reads the devices and merges them with what was seen before; returns what changed.
    @discardableResult
    func refresh() -> USBHistory.Change {
        if !ids.isLoaded { loadIDs() }
        let now = System.usbDevices()
        let merged = USBHistory.merge(current: now, known: tool.state.usbDevices, now: Date(), firstRun: tool.state.usbFirstRun)
        tool.state.usbDevices = merged.list
        tool.state.usbFirstRun = false
        tool.saveState()
        version += 1
        updateStatusItem()
        return merged.change
    }

    // MARK: Watching (attach and detach events)

    func startWatching() {
        if statusItem == nil && settings.menuCount { statusItem = System.makeStatusItem(autosave: "Toolbox.usb"); updateStatusItem() }
        if !settings.menuCount, let s = statusItem { NSStatusBar.system.removeStatusItem(s); statusItem = nil }
        guard notifyPort == nil else { return }
        if System.selfTest { System.record("usb watch"); return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        let cb: IOServiceMatchingCallback = { refcon, it in
            while case let o = IOIteratorNext(it), o != 0 { IOObjectRelease(o) }
            guard let refcon else { return }
            Unmanaged<USBSession>.fromOpaque(refcon).takeUnretainedValue().devicesChanged()
        }
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var it: io_iterator_t = 0
            if IOServiceAddMatchingNotification(port, kind, IOServiceMatching("IOUSBHostDevice"), cb, ctx, &it) == KERN_SUCCESS {
                while case let o = IOIteratorNext(it), o != 0 { IOObjectRelease(o) }
                iterators.append(it)
            }
        }
        refresh()
    }

    func stopWatching() {
        iterators.forEach { IOObjectRelease($0) }; iterators = []
        if let p = notifyPort { IONotificationPortDestroy(p); notifyPort = nil }
        if let s = statusItem { NSStatusBar.system.removeStatusItem(s); statusItem = nil }
    }

    /// Events come in bursts: wait a second, then read once.
    func devicesChanged() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.handle(self?.refresh() ?? .init(connected: [], disconnected: [])) }
        pending = w
        if System.selfTest { w.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w) }
    }

    func handle(_ c: USBHistory.Change) {
        for d in c.connected {
            if settings.notifyConnect { System.notify(L("USB device connected"), body: named(d).name) }
            if !settings.onConnect.isEmpty { System.runUserCommand(USBCommand.expand(settings.onConnect, d)) }
        }
        for d in c.disconnected {
            if settings.notifyDisconnect { System.notify(L("USB device disconnected"), body: named(d).name) }
            if !settings.onDisconnect.isEmpty { System.runUserCommand(USBCommand.expand(settings.onDisconnect, d)) }
        }
        if settings.openOnConnect && !c.connected.isEmpty { tool.openUSB() }
    }

    func updateStatusItem() {
        guard let s = statusItem else { return }
        let n = tool.state.usbDevices.filter(\.connected).count
        s.button?.image = NSImage(systemSymbolName: "cable.connector", accessibilityDescription: L("USB devices"))
        s.button?.toolTip = Lf(L("%d USB Devices Connected"), n)
        s.menu = menuOf([(L("USB Devices…"), { [weak self] in self?.tool.openUSB() }), (L("Disconnect All Devices…"), { [weak self] in self?.disconnectAll() })])
    }

    // MARK: Disconnecting (ejects the device's volumes; other devices can't be disconnected by software)

    var selectedDevices: [USBDevice] { rows.filter { selection.contains($0.key) } }

    func disconnect(_ list: [USBDevice]) {
        let storage = list.filter { $0.connected && !$0.volumes.isEmpty }
        if storage.isEmpty { message = L("Only drives can be disconnected by software: eject their volumes, then unplug. Other devices are safe to unplug."); return }
        for d in storage { for v in d.volumes { tool.eject(v) } }
        refresh()
    }

    func disconnectAll() {
        let a = System.ask("diag.usb-all", title: L("Do you want to disconnect all devices?"), text: L("Every USB drive's volumes are ejected."), buttons: [L("Disconnect"), L("Cancel")])
        guard a == 0 else { return }
        disconnect(tool.state.usbDevices.filter(\.connected))
    }

    func forget(_ list: [USBDevice]) {
        let keys = Set(list.filter { !$0.connected }.map(\.key))
        tool.state.usbDevices.removeAll { keys.contains($0.key) }
        tool.saveState()
        version += 1
    }

    // MARK: Copy and save

    func copy(_ list: [USBDevice]) { System.copy(USBExport.render(list, columns: settings.columns, format: .tab)) }
    func copyColumn(_ c: USBColumn) { System.copy(selectedDevices.map { c.text($0, gmt: settings.gmt, milliseconds: settings.milliseconds, decodeSerial: settings.decodeSerials) }.joined(separator: "\n")) }

    func save(selectedOnly: Bool) {
        guard let url = System.chooseSaveURL(name: L("USB Devices") + ".csv", type: nil) else { return }
        let fmt: USBExport.Format
        switch url.pathExtension.lowercased() { case "html", "htm": fmt = .htmlHorizontal; case "xml": fmt = .xml; case "txt": fmt = .text; case "tsv": fmt = .tab; default: fmt = .csv }
        try? System.write(Data(USBExport.render(selectedOnly ? selectedDevices : rows, columns: settings.columns, format: fmt).utf8), to: url)
    }

    // MARK: Speed test (needs 100 MB free; the test file is removed afterwards)

    func startSpeed() {
        guard !speedVolume.isEmpty else { return }
        let free = System.volumeSpace(speedVolume)?.free ?? 0
        if free < SpeedResult.requiredFree { message = L("The speed test needs at least 100 MB free on the drive."); return }
        speedRunning = true; speedStop = false; speedResult = nil; speedProgress = 0
        let folder = URL(fileURLWithPath: speedVolume)
        let work = { [weak self] in
            guard let self else { return }
            let r = Result { try System.speedTest(folder: folder, bytes: 64 * 1024 * 1024, progress: { p in DispatchQueue.main.async { self.speedProgress = p } }, stop: { self.speedStop }) }
            let done: () -> Void = {
                self.speedRunning = false
                switch r { case .success(let s): self.speedResult = s; case .failure(let e): self.message = e.localizedDescription }
            }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    func stopSpeed() { speedStop = true }
}

struct USBView: View {
    @ObservedObject var session: USBSession
    @ObservedObject var tool: DiagTool
    init(session: USBSession) { self.session = session; tool = session.tool }

    var s: USBSettings { tool.settings.usb }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { filters; Spacer(minLength: 4); buttons }
                VStack(alignment: .leading, spacing: 6) { buttons; filters }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(8)
            Divider()
            if !session.message.isEmpty {
                HStack { Text(session.message).font(.callout); Spacer(); Button(L("Dismiss")) { session.message = "" } }.padding(.horizontal, 10).padding(.vertical, 5).background(Color.orange.opacity(0.12))
            }
            table
            Divider()
            HStack {
                Text(Lf(L("%d item(s), %d selected"), session.rows.count, session.selection.count))
                Spacer()
                Text(session.ids.isLoaded ? L("usb.ids loaded") : L("usb.ids not loaded"))
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 4)
        }
        .sheet(item: $session.properties) { d in PathsSheet(title: d.name, paths: USBColumn.allCases.map { "\($0.title): \($0.text(d, gmt: s.gmt, milliseconds: s.milliseconds, decodeSerial: s.decodeSerials))" }) }
        .sheet(isPresented: $session.showColumns) { USBColumnsSheet(session: session) }
        .sheet(isPresented: $session.showSpeed) { SpeedSheet(session: session) }
        .onAppear { session.refresh() }
    }

    var filters: some View {
        HStack(spacing: 8) {
            TextField(L("Find"), text: $session.findText).textFieldStyle(.roundedBorder).frame(minWidth: 120, maxWidth: 200)
            Toggle(L("Disconnected"), isOn: Binding(get: { s.filter.showDisconnected }, set: { v in session.update { $0.filter.showDisconnected = v } })).toggleStyle(.checkbox)
            Toggle(L("Hubs"), isOn: Binding(get: { s.filter.showHubs }, set: { v in session.update { $0.filter.showHubs = v } })).toggleStyle(.checkbox)
            Toggle(L("Storage only"), isOn: Binding(get: { s.filter.storageOnly }, set: { v in session.update { $0.filter.storageOnly = v } })).toggleStyle(.checkbox)
            Menu(L("More Filters")) {
                Toggle(L("Devices without port or serial"), isOn: Binding(get: { s.filter.showWithoutPortOrSerial }, set: { v in session.update { $0.filter.showWithoutPortOrSerial = v } }))
                Toggle(L("Devices without a driver"), isOn: Binding(get: { s.filter.showWithoutDriver }, set: { v in session.update { $0.filter.showWithoutDriver = v } }))
            }.fixedSize()
        }
    }

    var buttons: some View {
        HStack(spacing: 4) {
            Button { session.refresh() } label: { Image(systemName: "arrow.clockwise") }.keyboardShortcut("r").help(L("Refresh"))
            Button(L("Disconnect")) { session.disconnect(session.selectedDevices) }.disabled(session.selection.isEmpty)
            Button(L("Speed Test…")) { session.speedVolume = session.selectedDevices.first?.volumes.first ?? ""; session.showSpeed = true }
            Menu {
                Button(L("Properties…")) { session.properties = session.selectedDevices.first }.disabled(session.selection.count != 1)
                Button(L("Open Volume in Finder")) { if let v = session.selectedDevices.first?.volumes.first { System.open(URL(fileURLWithPath: v)) } }.disabled(session.selectedDevices.first?.volumes.isEmpty ?? true)
                Button(L("Disconnect All Devices…")) { session.disconnectAll() }
                Button(L("Forget Disconnected Devices")) { session.forget(session.selectedDevices) }.disabled(session.selection.isEmpty)
                Divider()
                Button(L("Copy Selected")) { session.copy(session.selectedDevices) }.disabled(session.selection.isEmpty)
                Button(L("Save Selected…")) { session.save(selectedOnly: true) }.disabled(session.selection.isEmpty)
                Button(L("Save All…")) { session.save(selectedOnly: false) }
                Divider()
                Button(L("Choose Columns…")) { session.showColumns = true }
                Toggle(L("GMT Times"), isOn: Binding(get: { s.gmt }, set: { v in session.update { $0.gmt = v } }))
                Toggle(L("Milliseconds"), isOn: Binding(get: { s.milliseconds }, set: { v in session.update { $0.milliseconds = v } }))
                Toggle(L("Mark Connected Devices"), isOn: Binding(get: { s.markConnected }, set: { v in session.update { $0.markConnected = v } }))
                Toggle(L("Decode Serial Numbers"), isOn: Binding(get: { s.decodeSerials }, set: { v in session.update { $0.decodeSerials = v } }))
                Toggle(L("Alternate Row Shading"), isOn: Binding(get: { s.stripes }, set: { v in session.update { $0.stripes = v } }))
                Toggle(L("Grid Lines"), isOn: Binding(get: { s.gridLines }, set: { v in session.update { $0.gridLines = v } }))
                Button(L("Load usb.ids File…")) { if let u = System.chooseFiles(title: L("Choose a usb.ids file"), folders: false).first { session.update { $0.idsFile = u.path }; session.loadIDs(); session.refresh() } }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
        }
    }

    var table: some View {
        let rows = session.rows
        let st = s
        return DiagTable(data: DiagTableData(columns: st.columns.map { DiagColumn(id: $0.rawValue, title: $0.title, width: $0 == .name ? 200 : 110) },
                                             count: rows.count, version: session.version &+ rows.hashValue, rowID: { rows[$0].key },
                                             text: { i, c in
                                                 guard let col = USBColumn(rawValue: c) else { return "" }
                                                 let t = col.text(rows[i], gmt: st.gmt, milliseconds: st.milliseconds, decodeSerial: st.decodeSerials)
                                                 if col == .name && st.markConnected { return (rows[i].connected ? (rows[i].volumes.isEmpty ? "● " : "⏏ ") : "○ ") + t }
                                                 return t
                                             },
                                             textColor: { i in rows[i].connected ? nil : .secondaryLabelColor },
                                             sortColumn: st.sort.keys.first?.rawValue, ascending: st.sort.ascending.first ?? true,
                                             gridLines: st.gridLines, stripes: st.stripes),
                         selection: $session.selection,
                         onSort: { k in if let c = USBColumn(rawValue: k) { let shift = NSEvent.modifierFlags.contains(.shift); session.update { $0.sort.click(c, adding: shift) } } },
                         onDoubleClick: { i in session.properties = rows[i] },
                         menu: { _ in menuOf([(L("Properties…"), { session.properties = session.selectedDevices.first }), (L("Disconnect"), { session.disconnect(session.selectedDevices) }),
                                              (L("Open Volume in Finder"), { if let v = session.selectedDevices.first?.volumes.first { System.open(URL(fileURLWithPath: v)) } }), nil,
                                              (L("Copy"), { session.copy(session.selectedDevices) }), (L("Copy Names"), { session.copyColumn(.name) }), (L("Copy Serials"), { session.copyColumn(.serial) })]) })
        .overlay { if rows.isEmpty { EmptyState(symbol: "cable.connector", title: L("No USB devices"), action: { session.refresh() }) } }
    }
}


struct USBColumnsSheet: View {
    @ObservedObject var session: USBSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let cols = session.settings.columns
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Columns")).font(.headline)
            List {
                ForEach(USBColumn.allCases, id: \.self) { c in
                    HStack {
                        Toggle(c.title, isOn: Binding(get: { cols.contains(c) }, set: { on in session.update { if on { $0.columns.append(c) } else if c != .name { $0.columns.removeAll { $0 == c } } } })).toggleStyle(.checkbox)
                        Spacer()
                        if let i = cols.firstIndex(of: c) {
                            Button { session.update { if i > 0 { $0.columns.swapAt(i, i - 1) } } } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain)
                            Button { session.update { if i < $0.columns.count - 1 { $0.columns.swapAt(i, i + 1) } } } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain)
                        }
                    }
                }
            }.frame(minHeight: 260)
            HStack { Button(L("Use Defaults")) { session.update { $0.columns = USBColumn.defaults } }; Spacer(); Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(16).frame(minWidth: 380)
    }
}

struct SpeedSheet: View {
    @ObservedObject var session: USBSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let volumes = session.tool.state.usbDevices.filter(\.connected).flatMap(\.volumes)
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Drive speed test")).font(.headline)
            Picker(L("Drive"), selection: $session.speedVolume) {
                Text(L("Choose…")).tag("")
                ForEach(volumes, id: \.self) { Text(($0 as NSString).lastPathComponent).tag($0) }
            }
            Text(L("Writes a 64 MB test file, reads it back and removes it. Needs 100 MB free.")).font(.caption).foregroundStyle(.secondary)
            if session.speedRunning { ProgressView(value: session.speedProgress) }
            if let r = session.speedResult {
                InfoRows(rows: [(L("Write"), String(format: "%.1f MB/s", r.writeMBps)), (L("Read"), String(format: "%.1f MB/s", r.readMBps))])
                ForEach(r.warnings, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            }
            HStack {
                Spacer()
                if session.speedRunning { Button(L("Stop")) { session.stopSpeed() } } else { Button(L("Start")) { session.startSpeed() }.disabled(session.speedVolume.isEmpty) }
                Button(L("Close")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(session.speedRunning)
            }
        }.padding(16).frame(minWidth: 400)
    }
}
