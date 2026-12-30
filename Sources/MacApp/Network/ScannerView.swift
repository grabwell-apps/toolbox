import AppKit
import SwiftUI
import ToolboxCore

/// The network scanner window: what to scan on top, results (or saved devices) in the middle, progress below.
struct ScannerView: View {
    @ObservedObject var session: ScanSession
    @ObservedObject var tool: NetworkTool
    @FocusState private var searchFocused: Bool
    @State private var showLegend = false

    init(session: ScanSession) { self.session = session; tool = session.tool }

    var body: some View {
        VStack(spacing: 0) {
            targetBar.padding(8)
            Divider()
            actionBar.padding(.horizontal, 8).padding(.vertical, 6)
            Divider()
            if session.tab == .results {
                HStack(spacing: 0) {
                    ScanResultsTable(session: session)
                    if tool.settings.scanner.detailsPane, let r = session.single {
                        Divider()
                        ScanDetails(session: session, result: r).frame(width: 250)
                    }
                }
            } else {
                SavedDevicesView(session: session)
            }
            Divider()
            statusBar
        }
        .background(shortcuts)
        .sheet(isPresented: Binding(get: { session.favouriteDraft != nil }, set: { if !$0 { session.favouriteDraft = nil } })) {
            NameSheet(title: L("Save This Target"), prompt: L("Name"), text: session.favouriteDraft ?? "", action: L("Save")) { session.addFavourite($0) } cancel: { session.favouriteDraft = nil }
        }
        .sheet(isPresented: Binding(get: { session.commentDraft != nil }, set: { if !$0 { session.commentDraft = nil } })) {
            NameSheet(title: L("Comment"), prompt: L("Comment"), text: session.commentDraft?.text ?? "", action: L("Save")) { session.setComment(session.commentDraft?.address ?? "", $0) } cancel: { session.commentDraft = nil }
        }
        .sheet(item: $session.deviceDraft) { d in DeviceSheet(session: session, draft: d) }
        .sheet(isPresented: $session.showColumns) { ColumnChooser(session: session) }
        .sheet(isPresented: Binding(get: { session.summary != nil }, set: { if !$0 { session.summary = nil } })) { SummarySheet(session: session) }
    }

    // MARK: What to scan

    var targetBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { sourcePicker; sourceFields; favouritesMenu; startButtons }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) { sourcePicker; Spacer(); favouritesMenu; startButtons }
                HStack(spacing: 8) { sourceFields }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    var sourcePicker: some View {
        Picker("", selection: $session.source) { ForEach(ScanSession.Source.allCases, id: \.self) { Text($0.title).tag($0) } }
            .labelsHidden().fixedSize().accessibilityLabel(L("What to scan")).disabled(session.isScanning)
    }

    @ViewBuilder var sourceFields: some View {
        switch session.source {
        case .range:
            TextField(L("Addresses"), text: $session.target, prompt: Text("192.168.1.1-254, 10.0.0.0/24, server.local"))
                .textFieldStyle(.roundedBorder).frame(minWidth: 180)
                .onSubmit { if !session.isScanning { session.start() } }
                .help(L("Ranges (1.2.3.1-254 or 1.2.3.1-1.2.4.10), blocks (1.2.3.0/24 or 1.2.3.0/255.255.255.0), names and IPv6 addresses, separated by commas. Add :port to scan an extra port on that address."))
                .disabled(session.isScanning)
            Menu {
                ForEach(session.interfaces, id: \.name) { i in Button(i.title) { session.use(i) } }
                if session.interfaces.isEmpty { Text(L("No active network interface")) }
                Divider()
                Button(L("Widen to Its x.x.x.0–255 Block")) { session.widen() }
                Menu(L("Netmask")) {
                    ForEach([30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 16], id: \.self) { p in Button("/\(p)  " + AddressRanges.maskText(p)) { session.applyMask(p) } }
                }
                Divider()
                Button(L("Refresh Interfaces")) { session.prefill() }
            } label: { Image(systemName: "network") }
            .menuStyle(.borderlessButton).fixedSize().help(L("This Mac's networks")).accessibilityLabel(L("This Mac's networks")).disabled(session.isScanning)
        case .random:
            TextField(L("Base address"), text: $session.randomBase).textFieldStyle(.roundedBorder).frame(minWidth: 110).disabled(session.isScanning)
            Picker(L("Mask"), selection: $session.randomPrefix) { ForEach([30, 28, 26, 24, 22, 20, 16, 12, 8], id: \.self) { Text("/\($0)").tag($0) } }.fixedSize().disabled(session.isScanning)
            Stepper(value: $session.randomCount, in: 1...10_000, step: 10) { Text(Lf(L("%d addresses"), session.randomCount)).monospacedDigit() }.fixedSize().disabled(session.isScanning)
        case .file:
            Text(session.filePath.isEmpty ? L("No file chosen") : (session.filePath as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle).foregroundStyle(session.filePath.isEmpty ? .secondary : .primary)
                .frame(minWidth: 120, alignment: .leading).help(session.filePath)
            Button(L("Choose…")) { session.chooseFile() }.disabled(session.isScanning)
        }
    }

    var favouritesMenu: some View {
        Menu {
            Button(L("Save This Target…")) { session.favouriteDraft = session.target }.disabled(session.target.isEmpty).keyboardShortcut("d", modifiers: .command)
            if !tool.settings.scanner.favourites.isEmpty {
                Divider()
                ForEach(tool.settings.scanner.favourites) { f in Button(f.name) { session.useFavourite(f) }.help(f.target) }
                Divider()
                Menu(L("Remove")) { ForEach(tool.settings.scanner.favourites) { f in Button(f.name) { tool.update { $0.scanner.favourites.removeAll { $0.name == f.name } } } } }
            }
        } label: { Image(systemName: "star") }
        .menuStyle(.borderlessButton).fixedSize().help(L("Saved targets")).accessibilityLabel(L("Saved targets")).disabled(session.isScanning)
    }

    var startButtons: some View {
        HStack(spacing: 6) {
            if session.phase == .scanning { Button(L("Pause")) { session.pause() } }
            if session.phase == .paused { Button(L("Resume")) { session.resume() } }
            Button(session.phase == .stopping ? L("Stop Now") : session.isScanning ? L("Stop") : L("Start")) { session.startOrStop() }
                .keyboardShortcut("r", modifiers: .command)
                .buttonStyle(.borderedProminent)
        }.fixedSize()
    }

    // MARK: Actions

    var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { tabPicker; displayPicker; searchField; Spacer(minLength: 4); openWith; moreMenu }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) { tabPicker; displayPicker; Spacer(minLength: 4); openWith; moreMenu }
                searchField
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    var tabPicker: some View {
        Picker("", selection: $session.tab) {
            Text(L("Results")).tag(ScanSession.Tab.results)
            Text(Lf(L("Saved Devices (%d)"), tool.book.devices.count)).tag(ScanSession.Tab.saved)
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
    }

    var displayPicker: some View {
        Picker(L("Show"), selection: Binding(get: { tool.settings.scanner.display }, set: { session.setDisplay($0) })) {
            ForEach(DisplayFilter.allCases, id: \.self) { Text($0.title).tag($0) }
        }.fixedSize().disabled(session.tab != .results)
    }

    var searchField: some View {
        TextField(L("Search"), text: $session.search, prompt: Text(L("Search results")))
            .textFieldStyle(.roundedBorder).frame(minWidth: 120, maxWidth: 220)
            .focused($searchFocused)
            .onSubmit { session.find(session.search) }
    }

    var openWith: some View {
        Menu {
            ForEach(Array(tool.settings.scanner.openers.enumerated()), id: \.element.id) { i, o in
                // The shortcut goes in the menu's own column (never typed into the title).
                if i < 9 {
                    Button(o.name) { session.runOpener(o) }.keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
                } else {
                    Button(o.name) { session.runOpener(o) }
                }
            }
            Divider()
            Button(L("Edit Commands…")) { session.tool.controller?.openSettings("network") }
        } label: { Label(L("Open With"), systemImage: "terminal") }
        .fixedSize().disabled(session.selected.isEmpty)
    }

    var moreMenu: some View {
        Menu {
            Button(L("Rescan Selected")) { session.rescanSelected() }.disabled(session.selected.isEmpty || session.isScanning)
            Button(L("Save as Devices")) { session.saveSelectedDevices() }.disabled(session.selected.isEmpty)
            Button(L("Comment…")) { if let r = session.single { session.commentDraft = (r.address, session.comment(r)) } }.disabled(session.single == nil)
            Button(L("Wake Up (Wake-on-LAN)")) { session.wake() }.disabled(session.selected.isEmpty)
            Button(L("Add a Printer…")) { session.addPrinter() }
            Divider()
            Menu(L("Copy")) {
                Button(L("Addresses")) { session.copyAddresses() }
                Button(L("MAC Addresses")) { session.copyMACs() }
                Button(L("All Columns")) { session.copyDetails() }
            }.disabled(session.selected.isEmpty)
            Menu(L("Select")) {
                ForEach(ScanPicking.Kind.allCases, id: \.self) { k in Button(k.title) { session.select(k) } }
                Divider()
                Button(L("Invert Selection")) { session.invertSelection() }
            }
            Menu(L("Go To")) {
                Button(L("Next Alive")) { session.go(.alive, forward: true) }
                Button(L("Previous Alive")) { session.go(.alive, forward: false) }
                Button(L("Next With Open Ports")) { session.go(.withPorts, forward: true) }
                Button(L("Previous With Open Ports")) { session.go(.withPorts, forward: false) }
                Button(L("Next Without Answer")) { session.go(.dead, forward: true) }
                Button(L("Previous Without Answer")) { session.go(.dead, forward: false) }
            }
            Button(L("Expand All Services")) { session.expandAll() }
            Button(L("Collapse All")) { session.collapseAll() }
            Divider()
            Button(L("Delete Rows")) { session.deleteSelected() }.disabled(session.selection.isEmpty || session.isScanning)
            Button(L("Undo Delete")) { session.undoDelete() }.disabled(!session.canUndoDelete)
            Divider()
            Button(L("Export…")) { session.export(selectedOnly: false) }
            Button(L("Export Selected…")) { session.export(selectedOnly: true) }.disabled(session.selected.isEmpty)
            Button(L("Load Results…")) { session.load() }.disabled(session.isScanning)
            Button(L("Carry On With Loaded Scan")) { session.resumeLoaded() }.disabled(!session.canResume)
            Button(L("Print…")) { session.printResults() }.disabled(session.results.isEmpty)
            Divider()
            Button(L("Columns…")) { session.showColumns = true }
            Toggle(L("Details Pane"), isOn: Binding(get: { tool.settings.scanner.detailsPane }, set: { v in tool.update { $0.scanner.detailsPane = v } }))
            Button(L("Test Thread Count")) { session.testThreads() }.disabled(session.isScanning)
            Button(L("New Scanner Window")) { tool.openScanner(newWindow: true) }
            Button(L("Scanner Settings…")) { tool.controller?.openSettings("network") }
        } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L("More actions"))
    }

    /// Keyboard shortcuts that work anywhere in the window (hidden buttons).
    var shortcuts: some View {
        ZStack {
            ForEach(Array(tool.settings.scanner.openers.prefix(9).enumerated()), id: \.element.id) { i, o in
                Button("") { session.runOpener(o) }.keyboardShortcut(KeyEquivalent(Character(String(i + 1))), modifiers: .command)
            }
            Button("") { session.go(.alive, forward: true) }.keyboardShortcut("j", modifiers: .command)
            Button("") { session.go(.alive, forward: false) }.keyboardShortcut("j", modifiers: [.command, .shift])
            Button("") { session.go(.withPorts, forward: true) }.keyboardShortcut("k", modifiers: .command)
            Button("") { session.go(.withPorts, forward: false) }.keyboardShortcut("k", modifiers: [.command, .shift])
            Button("") { session.go(.dead, forward: true) }.keyboardShortcut("l", modifiers: .command)
            Button("") { session.go(.dead, forward: false) }.keyboardShortcut("l", modifiers: [.command, .shift])
            Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: .command)
            Button("") { session.find(session.search) }.keyboardShortcut("g", modifiers: .command)
            Button("") { session.export(selectedOnly: false) }.keyboardShortcut("s", modifiers: .command)
            Button("") { session.load() }.keyboardShortcut("o", modifiers: .command)
            Button("") { session.printResults() }.keyboardShortcut("p", modifiers: .command)
            Button("") { tool.openScanner(newWindow: true) }.keyboardShortcut("n", modifiers: .command)
            Button("") { session.undoDelete() }.keyboardShortcut("z", modifiers: .command)
            Button("") { tool.update { $0.scanner.detailsPane.toggle() } }.keyboardShortcut("i", modifiers: .command)
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    // MARK: Status

    var statusBar: some View {
        HStack(spacing: 8) {
            if session.isScanning {
                ProgressView(value: Double(session.progress.done), total: Double(max(1, session.progress.total))).frame(width: 140)
                Text(session.progress.text).monospacedDigit()
                if !session.progress.current.isEmpty { Text(session.progress.current).foregroundStyle(.secondary).lineLimit(1) }
            } else if !session.status.isEmpty {
                if session.statusIsError { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                Text(session.status).lineLimit(2)
            }
            Spacer(minLength: 4)
            if session.hiddenCount > 0, session.tab == .results {
                Button(Lf(L("%d hidden by Show"), session.hiddenCount)) { session.setDisplay(.all) }.buttonStyle(.link).help(L("Rows are only hidden, never removed. Click to show all."))
            }
            Text(Lf(L("%d results"), session.results.count)).monospacedDigit().foregroundStyle(.secondary)
            Button { showLegend.toggle() } label: { Image(systemName: "questionmark.circle") }.buttonStyle(.borderless).accessibilityLabel(L("Legend"))
                .popover(isPresented: $showLegend) { legend }
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 5)
    }

    var legend: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("What the status means")).font(.headline)
            ForEach(HostStatus.allCases, id: \.self) { s in
                HStack(alignment: .top) {
                    Circle().fill(ScanStyle.color(s)).frame(width: 10, height: 10).padding(.top, 4)
                    VStack(alignment: .leading) { Text(s.title).bold(); Text(s.explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
            Text(L("Shortcuts: ⌘J alive, ⌘K open ports, ⌘L no answer (add ⇧ to go back); ⌘1–⌘9 run Open With commands.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(14).frame(width: 340)
    }
}

enum ScanStyle {
    static func color(_ s: HostStatus) -> Color { s == .alive ? .green : s == .dead ? .red : .gray }
    static func nsColor(_ s: HostStatus) -> NSColor { s == .alive ? .systemGreen : s == .dead ? .systemRed : .systemGray }
}

// MARK: Results table

struct ScanResultsTable: View {
    @ObservedObject var session: ScanSession

    var body: some View {
        let rows = session.rows
        let cols = session.columns
        let widths = session.tool.settings.scanner.widths
        // Service rows show in the widest text column at hand (name, then address).
        let serviceColumn = [ScanColumn.name, .address].first(where: cols.contains) ?? cols.first
        let data = DiagTableData(
            columns: cols.map { DiagColumn(id: $0.rawValue, title: $0.title, width: widths[$0.rawValue] ?? $0.width, numeric: [.ping, .ttl, .loss].contains($0)) },
            count: rows.count,
            version: session.version &+ rows.count,
            rowID: { rows[$0].id },
            text: { i, c in
                guard let col = ScanColumn(rawValue: c) else { return "" }
                switch rows[i] {
                case .host(let r): return session.cell(r, col)
                case .service(_, let s): return col == serviceColumn ? "↳ \(s.kind.title) (\(s.port))" : ""
                }
            },
            tooltip: { i, c in
                if case .host(let r) = rows[i], c == ScanColumn.status.rawValue { return r.status.explanation }
                if case .service = rows[i] { return L("Double-click to open") }
                return nil
            },
            textColor: { i in
                if case .host(let r) = rows[i] { return r.status == .alive ? nil : r.status == .dead ? .secondaryLabelColor : .tertiaryLabelColor }
                return .linkColor
            },
            indent: { i in
                switch rows[i] {
                case .host(let r): return (0, !r.services.isEmpty, session.expanded.contains(r.address))
                case .service: return (1, false, false)
                }
            })
        return DiagTable(data: data, selection: $session.selection,
                         onDoubleClick: { i in
                             guard rows.indices.contains(i) else { return }
                             switch rows[i] {
                             case .host(let r):
                                 if let o = session.tool.settings.scanner.openers.first { session.runOpener(o, rows: [r]) }
                             case .service(let r, let s): session.openService(r, s)
                             }
                         },
                         onToggle: { i in if rows.indices.contains(i), case .host(let r) = rows[i] { session.toggleExpanded(r.address) } },
                         menu: { i in menu(i, rows) },
                         onColumnsChanged: { order, w in
                             session.tool.update { s in
                                 let list = order.compactMap(ScanColumn.init(rawValue:))
                                 if !list.isEmpty { s.scanner.columns = list }
                                 s.scanner.widths.merge(w) { _, n in n }
                             }
                         })
            .overlay {
                if session.results.isEmpty, !session.isScanning {
                    EmptyState(symbol: "dot.radiowaves.left.and.right", title: L("No results yet"), detail: L("Check the addresses above (this Mac's network is filled in) and press Start. Nothing is scanned until you do."))
                } else if rows.isEmpty, !session.results.isEmpty {
                    EmptyState(symbol: "line.3.horizontal.decrease.circle", title: L("All results are hidden"), detail: L("Change Show, or clear the search."))
                }
            }
    }

    func menu(_ i: Int, _ rows: [ScanSession.Row]) -> NSMenu? {
        guard rows.indices.contains(i) else { return nil }
        var items: [(String, () -> Void)?] = []
        if case .service(let r, let s) = rows[i] { items.append((Lf(L("Open %@"), s.kind.title), { session.openService(r, s) })); items.append(nil) }
        for o in session.tool.settings.scanner.openers.prefix(12) { items.append((o.name, { session.runOpener(o) })) }
        items.append(nil)
        items.append((L("Comment…"), { if let r = session.single { session.commentDraft = (r.address, session.comment(r)) } }))
        items.append((L("Save as Devices"), { session.saveSelectedDevices() }))
        items.append((L("Rescan Selected"), { session.rescanSelected() }))
        items.append((L("Copy Addresses"), { session.copyAddresses() }))
        items.append(nil)
        items.append((L("Delete Rows"), { session.deleteSelected() }))
        return menuOf(items)
    }
}

/// The selected device, in full.
struct ScanDetails: View {
    @ObservedObject var session: ScanSession
    let result: HostResult
    @State private var name = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Circle().fill(ScanStyle.color(result.status)).frame(width: 10, height: 10); Text(result.address).font(.headline).textSelection(.enabled) }
                InfoRows(rows: ScanColumn.allCases.filter { $0 != .address }.map { ($0.title, session.cell(result, $0)) })
                if !result.services.isEmpty {
                    Text(L("Services")).font(.subheadline.bold())
                    ForEach(result.services, id: \.self) { s in Button("\(s.kind.title) (\(s.port))") { session.openService(result, s) }.buttonStyle(.link) }
                }
                Divider()
                Text(L("Name")).font(.subheadline.bold())
                TextField(L("Name"), text: $name, onCommit: { session.rename(result.address, name) }).textFieldStyle(.roundedBorder)
                Button(L("Comment…")) { session.commentDraft = (result.address, session.comment(result)) }
            }.padding(10)
        }
        .onAppear { name = session.named(result).name }
        .onChange(of: result.address) { _, _ in name = session.named(result).name }
    }
}

// MARK: Saved devices

struct SavedDevicesView: View {
    @ObservedObject var session: ScanSession
    @ObservedObject var tool: NetworkTool
    init(session: ScanSession) { self.session = session; tool = session.tool }

    var body: some View {
        VStack(spacing: 0) {
            Table(tool.book.devices, selection: $session.savedSelection) {
                TableColumn(L("Name"), value: \.name)
                TableColumn(L("Address"), value: \.address)
                TableColumn(L("MAC address"), value: \.mac)
                TableColumn(L("Comment")) { d in Text(tool.book.comment(for: { var x = HostResult(address: d.address); x.mac = d.mac; return x }())).foregroundStyle(.secondary) }
            }
            .contextMenu(forSelectionType: String.self) { ids in
                Button(L("Edit…")) { if let d = tool.book.devices.first(where: { ids.contains($0.id) }) { session.deviceDraft = d } }.disabled(ids.count != 1)
                Button(L("Delete…")) { session.deleteSavedDevices(ids) }
            } primaryAction: { ids in
                if let d = tool.book.devices.first(where: { ids.contains($0.id) }) { session.deviceDraft = d }
            }
            .overlay { if tool.book.devices.isEmpty { EmptyState(symbol: "externaldrive.connected.to.line.below", title: L("No saved devices"), detail: L("Select results and choose Save as Devices, or add one by hand.")) } }
            Divider()
            HStack {
                Button(L("Add…")) { session.deviceDraft = SavedDevice(name: "", address: "", mac: "") }
                Button(L("Delete…")) { session.deleteSavedDevices(session.savedSelection) }.disabled(session.savedSelection.isEmpty)
                Spacer()
                Button(L("Forget All…")) { session.forgetAll() }
                Button(L("Scan Saved Devices")) { session.scanSaved() }.disabled(tool.book.devices.isEmpty || session.isScanning)
            }.padding(8)
        }
    }
}

struct DeviceSheet: View {
    @ObservedObject var session: ScanSession
    @State var draft: SavedDevice
    let isNew: Bool
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    init(session: ScanSession, draft: SavedDevice) {
        self.session = session
        _draft = State(initialValue: draft)
        isNew = !session.tool.book.devices.contains { $0.id == draft.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(isNew ? L("Add Device") : L("Edit Device")).font(.headline)
            TextField(L("Name"), text: $draft.name).textFieldStyle(.roundedBorder)
            TextField(L("Address"), text: $draft.address, prompt: Text("192.168.1.20")).textFieldStyle(.roundedBorder)
            TextField(L("MAC address"), text: $draft.mac, prompt: Text(L("Optional, for Wake-on-LAN"))).textFieldStyle(.roundedBorder)
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button(L("Cancel")) { session.deviceDraft = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) { if let e = session.commitDevice(draft, isNew: isNew) { error = e } else { dismiss() } }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 360)
    }
}

/// A one-field sheet (target names, comments).
struct NameSheet: View {
    let title: String
    let prompt: String
    @State var text: String
    let action: String
    let commit: (String) -> Void
    let cancel: () -> Void
    @Environment(\.dismiss) private var dismiss

    init(title: String, prompt: String, text: String, action: String, commit: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.title = title; self.prompt = prompt; _text = State(initialValue: text); self.action = action; self.commit = commit; self.cancel = cancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            TextField(prompt, text: $text).textFieldStyle(.roundedBorder).frame(minWidth: 300)
            HStack {
                Spacer()
                Button(L("Cancel")) { cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button(action) { commit(text) }.keyboardShortcut(.defaultAction).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty && title != L("Comment"))
            }
        }.padding(16)
    }
}

struct ColumnChooser: View {
    @ObservedObject var session: ScanSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Columns")).font(.headline)
            Text(L("Drag column headers in the table to change their order.")).font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(ScanColumn.allCases, id: \.self) { c in
                        VStack(alignment: .leading, spacing: 1) {
                            Toggle(c.title, isOn: Binding(get: { session.columns.contains(c) }, set: { on in
                                session.tool.update { s in
                                    if on { s.scanner.columns.append(c) } else if s.scanner.columns.count > 1 { s.scanner.columns.removeAll { $0 == c } }
                                }
                            })).toggleStyle(.checkbox).disabled(c == .address)
                            Text(c.about).font(.caption).foregroundStyle(.secondary).padding(.leading, 20).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }.frame(minHeight: 200, maxHeight: 420)
            HStack {
                Button(L("Default Columns")) { session.tool.update { $0.scanner.columns = ScanColumn.defaults; $0.scanner.widths = [:] } }
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 380, idealWidth: 420)
    }
}

struct SummarySheet: View {
    @ObservedObject var session: ScanSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Scan Finished")).font(.headline)
            if let s = session.summary { InfoRows(rows: s.lines) }
            Toggle(L("Show this after every scan"), isOn: Binding(get: { session.tool.settings.scanner.showSummary }, set: { v in session.tool.update { $0.scanner.showSummary = v } })).toggleStyle(.checkbox)
            HStack { Spacer(); Button(L("OK")) { session.summary = nil; dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(16).frame(minWidth: 320)
    }
}
