import AppKit
import SwiftUI
import ToolboxCore

/// The process window: toolbar (tabs, filter, search, actions), the list (flat or tree), an optional lower pane, the
/// summary strip with a graph, and the status bar.
struct ProcessesView: View {
    @ObservedObject var session: ProcSession
    @ObservedObject var readings: Readings
    @ObservedObject var tool: DiagTool

    init(session: ProcSession) {
        self.session = session
        readings = session.tool.readings
        tool = session.tool
    }

    var s: ProcessSettings { tool.settings.processes }

    var body: some View {
        GeometryReader { geo in content(compact: geo.size.height < 520) }
    }

    /// In a short window the summary strip gives way to the list (its figures stay in the status bar and in System
    /// Information).
    func content(compact: Bool) -> some View {
        VStack(spacing: 0) {
            toolbar.fixedSize(horizontal: false, vertical: true)
            Divider()
            VSplitView {
                table.frame(minHeight: 100)
                if s.lowerPane != .none { LowerPane(session: session).frame(minHeight: 90, idealHeight: 200) }
            }
            if let note = session.accessNote {
                HStack {
                    Image(systemName: "lock.shield").foregroundStyle(.secondary)
                    Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("Read as Administrator…")) { session.adminSnapshot() }
                }
                .padding(.horizontal, 10).padding(.vertical, 5).background(Color.accentColor.opacity(0.08))
            }
            if !session.message.isEmpty {
                HStack { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange); Text(session.message).font(.callout).textSelection(.enabled); Spacer(); Button(L("Dismiss")) { session.message = "" } }
                    .padding(.horizontal, 10).padding(.vertical, 5).background(Color.orange.opacity(0.1))
            }
            Divider()
            if !compact {
                SummaryStrip(session: session, readings: readings).frame(height: 92)
                Divider()
            }
            statusBar.fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $session.showColumns) { ColumnPicker(session: session) }
        .sheet(isPresented: $session.showColours) { ColourPicker(session: session) }
        .sheet(isPresented: $session.showSignal) { SignalSheet(session: session) }
        .sheet(isPresented: $session.showWindowPicker) { WindowPicker(session: session) }
        .sheet(isPresented: $session.showHistory) { HistorySheet(session: session) }
        .sheet(isPresented: $session.showSearch) { HandleSearch(session: session) }
        .onKeyPress(.space) { session.paused.toggle(); return .handled }
    }

    var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { tabPicker; filterPicker; searchField; Spacer(minLength: 4); actions }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) { tabPicker; Spacer(minLength: 0); actions }
                HStack(spacing: 8) { filterPicker; searchField }
            }
            VStack(alignment: .leading, spacing: 6) {
                tabPicker
                HStack(spacing: 8) { filterPicker; searchField; Spacer(minLength: 0); actions }
            }
        }
        .padding(8)
    }

    var tabPicker: some View {
        Picker(L("Tab"), selection: Binding(get: { s.tab }, set: { session.setTab($0) })) {
            ForEach(ProcTab.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
    }

    var filterPicker: some View {
        HStack(spacing: 6) {
            Picker(L("Show"), selection: Binding(get: { s.filter }, set: { v in session.update { $0.filter = v }; session.rebuild() })) {
                ForEach(ProcFilter.allCases, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden().fixedSize()
            Toggle(L("Tree"), isOn: Binding(get: { s.tree }, set: { v in session.update { $0.tree = v }; session.rebuild() })).toggleStyle(.button).help(L("Show parent and child processes"))
        }
    }

    var searchField: some View {
        TextField(L("Filter by name, path, bundle ID or PID"), text: $session.text).textFieldStyle(.roundedBorder).frame(minWidth: 120, maxWidth: 280)
    }

    var actions: some View {
        HStack(spacing: 4) {
            if s.toolbarGraphs { ToolbarGraphs(readings: readings, tool: tool) }
            Button { session.paused.toggle() } label: { Image(systemName: session.paused ? "play.fill" : "pause.fill") }.help(session.paused ? L("Resume (Space)") : L("Pause (Space)"))
            Button { session.refresh() } label: { Image(systemName: "arrow.clockwise") }.keyboardShortcut("r").help(L("Refresh now (⌘R)"))
            Button { if let p = session.selectedPIDs.first { session.inspect(p) } } label: { Image(systemName: "info.circle") }.disabled(session.selectedPIDs.count != 1).keyboardShortcut("i").help(L("Process details (⌘I)"))
            Button { session.end(session.selectedPIDs) } label: { Image(systemName: "xmark.octagon") }.disabled(session.selection.isEmpty).help(L("Quit the selected processes"))
            Menu {
                processMenuItems
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().help(L("More"))
        }
    }

    @ViewBuilder var processMenuItems: some View {
        let pids = session.selectedPIDs
        let one = pids.count == 1 ? pids.first : nil
        Section(L("Process")) {
            Button(L("Quit")) { session.end(pids) }.disabled(pids.isEmpty)
            Button(L("Force Quit")) { session.end(pids, force: true) }.disabled(pids.isEmpty)
            Button(L("End Process Tree")) { if let p = one { session.endTree(p) } }.disabled(one == nil)
            Button(L("Restart")) { if let p = one { session.restart(p) } }.disabled(one == nil)
            Button(L("Suspend")) { session.suspend(pids, true) }.disabled(pids.isEmpty)
            Button(L("Resume")) { session.suspend(pids, false) }.disabled(pids.isEmpty)
            Menu(L("Priority")) {
                ForEach(ProcPriority.allCases, id: \.self) { p in Button(p.title) { if let o = one { session.setPriority(o, p) } } }
                Divider()
                Button(L("Efficiency mode on")) { if let o = one { session.setBackground(o, true) } }
                Button(L("Efficiency mode off")) { if let o = one { session.setBackground(o, false) } }
            }.disabled(one == nil)
            Button(L("Send Signal…")) { session.showSignal = true }.disabled(pids.isEmpty)
            Menu(L("Window")) {
                Button(L("Bring to Front")) { if let o = one { System.appAction(o, "front") } }
                Button(L("Hide")) { if let o = one { System.appAction(o, "hide") } }
                Button(L("Show")) { if let o = one { System.appAction(o, "show") } }
                Divider()
                Button(L("Minimise")) { if let o = one { session.windowCommand(o, "minimise") } }
                Button(L("Restore")) { if let o = one { session.windowCommand(o, "restore") } }
                Button(L("Zoom")) { if let o = one { session.windowCommand(o, "zoom") } }
                Button(L("Close Window")) { if let o = one { session.windowCommand(o, "close") } }
            }.disabled(one.flatMap { session.entry($0) }?.isApp != true)
            Menu(L("Diagnostics")) {
                Button(L("Sample Process…")) { if let o = one { session.sample(o) } }.disabled(one == nil)
                Button(L("Spindump of This Process…")) { if let o = one { session.adminDiagnostic("spindump", pid: o) } }.disabled(one == nil)
                Button(L("Spindump of Every Process…")) { session.adminDiagnostic("spindump") }
                Button(L("System Diagnostics Report…")) { session.adminDiagnostic("sysdiagnose") }
                Button(L("Spotlight Diagnostics Report…")) { session.adminDiagnostic("spotlight") }
            }
        }
        Section(L("Find")) {
            Button(L("Click a Window to Find Its Process")) { session.pickOnScreen() }
            Button(L("Pick a Window's Process…")) { session.showWindowPicker = true }
            Button(L("Search Open Files and Libraries…")) { session.showSearch = true }
            Button(L("Search Online")) { if let o = one, let e = session.entry(o) { System.open(URL(string: "https://duckduckgo.com/?q=" + (e.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))!) } }.disabled(one == nil)
            Button(L("Show Connections")) { if let o = one, let e = session.entry(o) { tool.openConnections(process: e.name) } }.disabled(one == nil)
            Button(L("Reveal Program in Finder")) { if let o = one, let e = session.entry(o), !e.path.isEmpty { System.reveal(URL(fileURLWithPath: e.path)) } }.disabled(one == nil)
        }
        Section(L("View")) {
            Picker(L("Lower Pane"), selection: Binding(get: { s.lowerPane }, set: { session.setLower($0) })) {
                ForEach(ProcessSettings.LowerPane.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker(L("Refresh"), selection: Binding(get: { s.interval }, set: { v in session.update { $0.interval = v } })) {
                ForEach(ProcessSettings.intervals, id: \.self) { Text(Lf(L("Every %@ s"), DiagFormat.plain($0))).tag($0) }
            }
            Button(L("Choose Columns…")) { session.showColumns = true }
            Button(L("Row Colours…")) { session.showColours = true }
            Button(L("Activity History…")) { session.showHistory = true }
            Toggle(L("Heatmap"), isOn: Binding(get: { s.heatmap }, set: { v in session.update { $0.heatmap = v } }))
            Toggle(L("Fractional CPU"), isOn: Binding(get: { s.fractionalCPU }, set: { v in session.update { $0.fractionalCPU = v }; session.rebuild() }))
            Toggle(L("Scroll to New Processes"), isOn: Binding(get: { s.scrollToNew }, set: { v in session.update { $0.scrollToNew = v } }))
            Toggle(L("Highlight New and Ended Processes"), isOn: Binding(get: { s.highlightNew }, set: { v in session.update { $0.highlightNew = v }; session.applyHighlight() }))
            Toggle(L("Icons"), isOn: Binding(get: { s.icons }, set: { v in session.update { $0.icons = v }; session.rebuild() }))
            Toggle(L("Tree Lines"), isOn: Binding(get: { s.treeLines }, set: { v in session.update { $0.treeLines = v }; session.rebuild() }))
            Toggle(L("Toolbar Graphs"), isOn: Binding(get: { s.toolbarGraphs }, set: { v in session.update { $0.toolbarGraphs = v } }))
            Toggle(L("Group Helpers Under Their App"), isOn: Binding(get: { s.groupHelpers }, set: { v in session.update { $0.groupHelpers = v }; session.rebuild() }))
            Toggle(L("Verify Signatures"), isOn: Binding(get: { s.verifySignatures }, set: { v in session.update { $0.verifySignatures = v }; session.refresh() }))
        }
        Section(L("File")) {
            Button(L("Save List…")) { session.save() }
            Button(L("Copy Selected")) { session.copySelected() }.disabled(pids.isEmpty)
            Button(L("Read Every Process as Administrator…")) { session.adminSnapshot() }
            Button(L("System Information")) { tool.openInfo() }
        }
        Menu(L("Shut Down")) {
            Button(L("Lock Screen")) { session.session(.lock) }
            Button(L("Sleep")) { session.session(.sleep) }
            Button(L("Log Out…")) { session.session(.logOut) }
            Button(L("Restart…")) { session.session(.restart) }
            Button(L("Shut Down…")) { session.session(.shutDown) }
        }
    }

    var tableData: DiagTableData {
        let rows = session.rows
        let cols = session.columns
        let q = session.query
        let dark = appIsDark
        let st = s
        return DiagTableData(
            columns: cols.map { DiagColumn(id: $0.rawValue, title: $0.title, width: st.widths[$0.rawValue] ?? $0.defaultWidth, numeric: $0.isNumeric) },
            count: rows.count, version: session.version,
            rowID: { String(rows[$0].id) },
            text: { i, c in ProcColumn(rawValue: c)?.text(rows[i], fractional: st.fractionalCPU) ?? "" },
            tooltip: { i, c in
                let e = rows[i].entry
                var t = [e.name, e.path].filter { !$0.isEmpty }
                if !e.launchdLabel.isEmpty { t.append(Lf(L("Started by %@"), e.launchdLabel)) }
                if !e.signer.isEmpty { t.append(e.signer) }
                if ProcColumn(rawValue: c)?.needsTaskAccess == true && ProcColumn(rawValue: c)?.number(rows[i]) == nil { t.append(L("Blank: macOS doesn't show this for another user's process.")) }
                return t.joined(separator: "\n")
            },
            background: { i in
                guard st.colours, let hex = st.colour(rows[i].kind, dark: dark), rows[i].kind != .own else { return nil }
                return NSColor(hex: hex).withAlphaComponent(dark ? 0.55 : 0.8)
            },
            textColor: { i in rows[i].entry.state == .zombie ? .secondaryLabelColor : nil },
            heat: st.heatmap ? { i, c in
                guard let col = ProcColumn(rawValue: c), let m = session.maxima[col], m > 0 else { return 0 }
                return ProcHeat.level(col.number(rows[i]), max: m)
            } : nil,
            indent: q.tree ? { i in (rows[i].depth, rows[i].hasChildren, !q.collapsed.contains(rows[i].id)) } : nil,
            icon: st.icons && cols.first == .name ? { i in System.processIcon(path: rows[i].entry.path, isApp: rows[i].entry.isApp) } : nil,
            treeLines: st.treeLines,
            sortColumn: q.sort.rawValue, ascending: q.ascending)
    }

    var table: some View {
        DiagTable(data: tableData, selection: $session.selection,
                  onSort: { session.sort(by: $0) },
                  onDoubleClick: { i in if session.rows.indices.contains(i) { session.inspect(session.rows[i].id) } },
                  onToggle: { session.toggle($0) },
                  menu: { _ in contextMenu() },
                  onColumnsChanged: { session.columnsChanged($0, $1) },
                  onSpace: { session.paused.toggle() })
        .overlay {
            if session.rows.isEmpty { EmptyState(title: session.text.isEmpty ? L("Reading processes…") : L("No matching processes"), action: { session.refresh() }) }
        }
    }

    func contextMenu() -> NSMenu {
        let pids = session.selectedPIDs
        let one = pids.count == 1 ? pids.first : nil
        var items: [(String, () -> Void)?] = []
        if let o = one { items.append((L("Details…"), { session.inspect(o) })) }
        items += [(L("Quit"), { session.end(pids) }), (L("Force Quit"), { session.end(pids, force: true) })]
        if let o = one { items += [(L("End Process Tree"), { session.endTree(o) }), (L("Restart"), { session.restart(o) })] }
        items += [nil, (L("Suspend"), { session.suspend(pids, true) }), (L("Resume"), { session.suspend(pids, false) }), (L("Send Signal…"), { session.showSignal = true })]
        if let o = one {
            items.append(nil)
            for p in ProcPriority.allCases { items.append((Lf(L("Priority: %@"), p.title), { session.setPriority(o, p) })) }
            items += [nil, (L("Sample Process…"), { session.sample(o) }), (L("Show Connections"), { if let e = session.entry(o) { tool.openConnections(process: e.name) } })]
            if let e = session.entry(o), !e.path.isEmpty { items.append((L("Reveal Program in Finder"), { System.reveal(URL(fileURLWithPath: e.path)) })) }
        }
        items += [nil, (L("Copy"), { session.copySelected() })]
        return menuOf(items)
    }

    var statusBar: some View {
        HStack(spacing: 14) {
            ForEach(s.statusItems, id: \.self) { item in
                switch item {
                case .cpu: Text(Lf(L("CPU: %@"), DiagFormat.percent(readings.cpu.total)))
                case .memory: Text(Lf(L("Memory: %@ of %@"), DiagFormat.bytes(readings.memory.used), DiagFormat.bytes(readings.memory.total)))
                case .count: Text(Lf(L("Processes: %d"), session.table.entries.count))
                case .threads: Text(Lf(L("Threads: %d"), session.totalThreads))
                case .refreshed: Text(session.table.lastUpdate.map { Lf(L("Updated %@"), DiagFormat.dateTime($0)) } ?? "")
                }
            }
            Spacer()
            if session.paused { Text(L("Paused")).foregroundStyle(.orange) }
            Text(Lf(L("%d shown, %d selected"), session.rows.count, session.selection.count))
        }
        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 4)
    }
}

/// The figures and graph at the bottom, for the tab shown.
struct SummaryStrip: View {
    @ObservedObject var session: ProcSession
    @ObservedObject var readings: Readings
    var body: some View {
        HStack(spacing: 14) {
            InfoRows(rows: rows).frame(minWidth: 200, alignment: .leading)
            graph.frame(minWidth: 120, maxWidth: .infinity).padding(.vertical, 8)
                .onTapGesture { session.tool.openInfo(infoTab) }
                .help(L("Click for System Information"))
        }.padding(.horizontal, 10)
    }

    var infoTab: InfoSession.Tab {
        switch session.tab { case .cpu: return .cpu; case .memory: return .memory; case .energy: return .battery; case .disk: return .disk; case .network: return .network }
    }

    var rows: [(String, String)] {
        let r = readings
        switch session.tab {
        case .cpu: return [(L("System"), DiagFormat.percent(r.cpu.system)), (L("User"), DiagFormat.percent(r.cpu.user)), (L("Idle"), DiagFormat.percent(r.cpu.idle)),
                           (L("Threads / processes"), "\(session.totalThreads) / \(session.table.entries.count)")]
        case .memory: return [(L("Pressure"), "\(r.memory.pressureTitle) (\(DiagFormat.percent(r.memory.pressurePercent, digits: 0)))"), (L("Used"), DiagFormat.bytes(r.memory.used) + " / " + DiagFormat.bytes(r.memory.total)),
                              (L("Cached files"), DiagFormat.bytes(r.memory.cached)), (L("Swap used"), DiagFormat.bytes(r.memory.swapUsed))]
        case .energy:
            var out = [(L("Power of all processes"), DiagFormat.watts(session.totalPower))]
            if r.battery.present { out += [(L("Battery"), "\(r.battery.level)% · \(r.battery.state.title)"), (L("Time"), r.battery.timeText)] }
            return out
        case .disk: return [(L("Read/s"), DiagFormat.rate(r.diskRead)), (L("Written/s"), DiagFormat.rate(r.diskWrite)), (L("Read (all processes)"), DiagFormat.bytes(session.totalRead)), (L("Written (all processes)"), DiagFormat.bytes(session.totalWritten))]
        case .network: return [(L("Received/s"), DiagFormat.rate(r.netIn)), (L("Sent/s"), DiagFormat.rate(r.netOut)), (L("Packets in/s"), DiagFormat.plain(r.packetsIn.rounded())), (L("Packets out/s"), DiagFormat.plain(r.packetsOut.rounded()))]
        }
    }

    @ViewBuilder var graph: some View {
        let r = readings
        switch session.tab {
        case .cpu: HistoryGraph(history: r.cpuHistory, maximum: 100, format: { DiagFormat.percent($0) })
        case .memory: HistoryGraph(history: r.memoryHistory, maximum: 100, color: .green, format: { DiagFormat.percent($0, digits: 0) })
        case .energy: HistoryGraph(history: r.batteryHistory, maximum: 100, color: .green, format: { "\(Int($0))%" })
        case .disk: HistoryGraph(history: r.diskReadHistory, second: r.diskWriteHistory, format: { DiagFormat.rate($0) })
        case .network: HistoryGraph(history: r.netInHistory, second: r.netOutHistory, format: { DiagFormat.rate($0) })
        }
    }
}

/// Libraries, open files or threads of the selected process; new rows green, removed ones listed in red.
struct LowerPane: View {
    @ObservedObject var session: ProcSession
    @State private var showUnnamed = false
    @State private var sel: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(session.tool.settings.processes.lowerPane.title).font(.headline)
                if case .files = session.lower { Toggle(L("Show unnamed"), isOn: $showUnnamed).toggleStyle(.checkbox).font(.caption) }
                Spacer()
                if !session.lowerRemoved.isEmpty { Text(Lf(L("Gone since last refresh: %d"), session.lowerRemoved.count)).font(.caption).foregroundStyle(.red).help(session.lowerRemoved.prefix(20).joined(separator: "\n")) }
            }.padding(.horizontal, 8).padding(.vertical, 4)
            content
        }
    }

    @ViewBuilder var content: some View {
        switch session.lower {
        case .none: EmptyState(symbol: "cursorarrow.click", title: L("Select one process"))
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .refused(let why): EmptyState(symbol: "lock", title: L("macOS refused"), detail: why)
        case .files(let all):
            let l = showUnnamed ? all : all.filter { !$0.name.isEmpty }
            if l.isEmpty { EmptyState(symbol: "doc", title: L("No open files")) } else {
                DiagTable(data: DiagTableData(columns: [DiagColumn(id: "fd", title: L("FD"), width: 50, numeric: true), DiagColumn(id: "type", title: L("Type"), width: 80), DiagColumn(id: "name", title: L("Name"), width: 520)],
                                              count: l.count, version: l.hashValue, rowID: { "\(l[$0].fd)|\(l[$0].name)" },
                                              text: { i, c in c == "fd" ? String(l[i].fd) : c == "type" ? l[i].type : l[i].name },
                                              background: { i in session.lowerNew.contains("\(l[i].fd)|\(l[i].name)") ? NSColor.systemGreen.withAlphaComponent(0.25) : nil }),
                          selection: $sel, onDoubleClick: { i in if l[i].name.hasPrefix("/") { session.tool.openFileDetails(l[i].name) } })
            }
        case .libraries(let l):
            if l.isEmpty { EmptyState(symbol: "shippingbox", title: L("No libraries")) } else {
                DiagTable(data: DiagTableData(columns: [DiagColumn(id: "name", title: L("Name"), width: 200), DiagColumn(id: "size", title: L("Size"), width: 80, numeric: true), DiagColumn(id: "address", title: L("Address"), width: 130), DiagColumn(id: "path", title: L("Path"), width: 460)],
                                              count: l.count, version: l.hashValue, rowID: { l[$0].path },
                                              text: { i, c in
                                                  switch c { case "name": return (l[i].path as NSString).lastPathComponent; case "size": return DiagFormat.bytes(Int64(l[i].size)); case "address": return String(format: "0x%llx", l[i].address); default: return l[i].path }
                                              },
                                              background: { i in session.lowerNew.contains(l[i].path) ? NSColor.systemGreen.withAlphaComponent(0.25) : nil }),
                          selection: $sel, onDoubleClick: { i in session.tool.openFileDetails(l[i].path) })
            }
        case .threads(let l):
            DiagTable(data: DiagTableData(columns: [DiagColumn(id: "id", title: L("Thread ID"), width: 100, numeric: true), DiagColumn(id: "cpu", title: L("% CPU"), width: 70, numeric: true), DiagColumn(id: "time", title: L("CPU Time"), width: 90, numeric: true), DiagColumn(id: "state", title: L("State"), width: 100), DiagColumn(id: "prio", title: L("Priority"), width: 70, numeric: true), DiagColumn(id: "name", title: L("Name"), width: 300)],
                                          count: l.count, version: l.hashValue, rowID: { String(l[$0].id) },
                                          text: { i, c in
                                              switch c { case "id": return String(l[i].id); case "cpu": return DiagFormat.percent(l[i].cpu); case "time": return DiagFormat.duration(l[i].cpuSeconds); case "state": return l[i].state; case "prio": return String(l[i].priority); default: return l[i].name }
                                          },
                                          background: { i in session.lowerNew.contains(String(l[i].id)) ? NSColor.systemGreen.withAlphaComponent(0.25) : nil }),
                      selection: $sel)
        }
    }
}

/// Select Columns: grouped toggles, order kept; named column sets.
struct ColumnPicker: View {
    @ObservedObject var session: ProcSession
    @State private var setName = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Lf(L("Columns of the %@ tab"), session.tab.title)).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(ProcColumn.Group.allCases, id: \.self) { g in
                        Text(g.title).font(.subheadline).foregroundStyle(.secondary)
                        WrapRow(spacing: 10) {
                            ForEach(ProcColumn.allCases.filter { $0.group == g }, id: \.self) { c in
                                Toggle(c.title, isOn: Binding(get: { session.columns.contains(c) }, set: { on in
                                    var cols = session.columns
                                    if on { cols.append(c) } else if c != .name { cols.removeAll { $0 == c } }
                                    session.update { $0.columns[session.tab.rawValue] = cols }
                                    session.rebuild()
                                })).toggleStyle(.checkbox).disabled(c == .name)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(minHeight: 200)
            Divider()
            Text(L("Column sets")).font(.subheadline)
            HStack {
                TextField(L("Name"), text: $setName).textFieldStyle(.roundedBorder)
                Button(L("Save Set")) {
                    let set = ProcColumnSet(name: setName, columns: session.columns, widths: session.settings.widths)
                    session.update { $0.columnSets.removeAll { $0.name == set.name }; $0.columnSets.append(set) }
                    setName = ""
                }.disabled(setName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            ForEach(session.settings.columnSets) { set in
                HStack {
                    Text(set.name)
                    Spacer()
                    Button(L("Load")) { session.update { $0.columns[session.tab.rawValue] = set.columns; for (k, v) in set.widths { $0.widths[k] = v } }; session.rebuild() }
                    Button(L("Delete")) { session.update { $0.columnSets.removeAll { $0.name == set.name } } }
                }
            }
            HStack {
                Button(L("Use Defaults")) { session.update { $0.columns[session.tab.rawValue] = nil }; session.rebuild() }
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 460, idealWidth: 560, minHeight: 420)
    }
}

/// Row colours per kind: on/off, light and dark colour, Use Defaults.
struct ColourPicker: View {
    @ObservedObject var session: ProcSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Row colours")).font(.headline)
            Toggle(L("Colour rows by kind"), isOn: Binding(get: { session.settings.colours }, set: { v in session.update { $0.colours = v } }))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow { Text(""); Text(L("Light")).font(.caption); Text(L("Dark")).font(.caption) }
                ForEach(ProcKind.allCases, id: \.self) { k in
                    GridRow {
                        Toggle(k.title, isOn: Binding(get: { !session.settings.colourOff.contains(k) }, set: { on in session.update { if on { $0.colourOff.remove(k) } else { $0.colourOff.insert(k) } } })).toggleStyle(.checkbox)
                        ColorPicker("", selection: colour(k, dark: false)).labelsHidden()
                        ColorPicker("", selection: colour(k, dark: true)).labelsHidden()
                    }
                }
            }.disabled(!session.settings.colours)
            HStack {
                Text(L("Highlight new and exited processes for"))
                Picker("", selection: Binding(get: { session.settings.highlightSeconds }, set: { v in session.update { $0.highlightSeconds = v }; session.table.highlightSeconds = v })) {
                    ForEach([1.0, 2, 3, 5, 10], id: \.self) { Text(Lf(L("%@ s"), DiagFormat.plain($0))).tag($0) }
                }.labelsHidden().fixedSize()
            }
            HStack {
                Button(L("Use Defaults")) { session.update { $0.colourLight = [:]; $0.colourDark = [:]; $0.colourOff = [] } }
                Spacer()
                Button(L("Done")) { session.rebuild(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 420)
    }

    func colour(_ k: ProcKind, dark: Bool) -> Binding<Color> {
        Binding(get: {
            let hex = (dark ? session.settings.colourDark[k.rawValue] : session.settings.colourLight[k.rawValue]) ?? (dark ? k.defaults.dark : k.defaults.light)
            return Color(nsColor: NSColor(hex: hex))
        }, set: { c in
            let hex = NSColor(c).hexString
            session.update { if dark { $0.colourDark[k.rawValue] = hex } else { $0.colourLight[k.rawValue] = hex } }
        })
    }
}

/// Send any signal.
struct SignalSheet: View {
    @ObservedObject var session: ProcSession
    @State private var sig = SIGTERM
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Lf(L("Send a signal to %@"), session.selectedPIDs.compactMap { session.entry($0)?.name }.joined(separator: ", "))).font(.headline)
            Picker(L("Signal"), selection: $sig) {
                ForEach(ProcSignal.all, id: \.number) { Text("\($0.number) \($0.name) — \($0.meaning)").tag($0.number) }
            }
            HStack {
                Spacer()
                Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Send")) { if let s = ProcSignal.all.first(where: { $0.number == sig }) { session.send(s, to: session.selectedPIDs) }; dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 420)
    }
}

/// Pick a window to select the process that owns it.
struct WindowPicker: View {
    @ObservedObject var session: ProcSession
    @State private var list: [(pid: Int32, app: String, title: String)] = []
    @State private var filter = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Choose a window")).font(.headline)
            Text(L("Its process is selected in the list.")).font(.callout).foregroundStyle(.secondary)
            TextField(L("Filter"), text: $filter).textFieldStyle(.roundedBorder)
            List {
                ForEach(Array(list.filter { filter.isEmpty || $0.app.localizedCaseInsensitiveContains(filter) || $0.title.localizedCaseInsensitiveContains(filter) }.enumerated()), id: \.offset) { _, w in
                    Button { session.select(w.pid); dismiss() } label: {
                        HStack { Text(w.app).bold(); Text(w.title.isEmpty ? L("(no title)") : w.title).foregroundStyle(.secondary).lineLimit(1); Spacer(); Text("PID \(w.pid)").font(.caption).foregroundStyle(.secondary) }
                    }.buttonStyle(.plain)
                }
            }.frame(minHeight: 220)
            HStack { Text(L("Window titles need Screen Recording permission; without it only app names show.")).font(.caption).foregroundStyle(.secondary); Spacer(); Button(L("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(16).frame(minWidth: 480, minHeight: 360)
        .onAppear { list = System.screenWindows() }
    }
}

/// Starts, exits and peaks kept across refreshes.
struct HistorySheet: View {
    @ObservedObject var session: ProcSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let h = Array(session.table.history.reversed())
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Activity since the window opened")).font(.headline)
            if h.isEmpty { EmptyState(symbol: "clock", title: L("Nothing yet")) } else {
                List(Array(h.enumerated()), id: \.offset) { _, e in
                    HStack { Text(DiagFormat.dateTime(e.date)).font(.caption.monospacedDigit()).foregroundStyle(.secondary); Text(e.kind.title); Text("\(e.name) (\(e.pid))").bold(); if let v = e.value { Text(DiagFormat.percent(v)) } }
                }
            }
            HStack { Spacer(); Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(16).frame(minWidth: 480, minHeight: 360)
    }
}

/// Search open files and libraries of every process by part of a name.
struct HandleSearch: View {
    @ObservedObject var session: ProcSession
    @State private var query = ""
    @State private var results: [(pid: Int32, process: String, kind: String, path: String)] = []
    @State private var searching = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Search open files and libraries")).font(.headline)
            HStack {
                TextField(L("Part of a file name or path"), text: $query).textFieldStyle(.roundedBorder).onSubmit(search)
                Button(L("Search"), action: search).disabled(query.count < 2 || searching)
            }
            if searching { ProgressView().frame(maxWidth: .infinity) }
            List(Array(results.enumerated()), id: \.offset) { _, r in
                Button { session.select(r.pid); dismiss() } label: {
                    HStack { Text("\(r.process) (\(r.pid))").bold(); Text(r.kind).foregroundStyle(.secondary); Text(r.path).lineLimit(1).truncationMode(.middle) }
                }.buttonStyle(.plain)
            }.frame(minHeight: 220)
            HStack {
                Text(Lf(L("%d found"), results.count)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Copy All")) { System.copy(results.map { "\($0.pid)\t\($0.process)\t\($0.kind)\t\($0.path)" }.joined(separator: "\n")) }.disabled(results.isEmpty)
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 560, minHeight: 380)
    }

    func search() {
        let q = query
        searching = true
        let list = Array(session.table.entries.values)
        let work = {
            let found = System.holdings(list, libraries: true).flatMap { h in h.held.filter { $0.path.localizedCaseInsensitiveContains(q) }.map { (pid: h.pid, process: h.name, kind: $0.kind.title, path: $0.path) } }
            let done: () -> Void = { results = Array(found.prefix(5000)); searching = false }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }
}

/// Small CPU, memory and disk graphs for the toolbar; a click opens System Information at that reading.
struct ToolbarGraphs: View {
    @ObservedObject var readings: Readings
    let tool: DiagTool
    var body: some View {
        HStack(spacing: 4) {
            mini(L("CPU"), readings.cpuHistory, nil, .green, max: 100, tab: .cpu, value: DiagFormat.percent(readings.cpu.total, digits: 0))
            mini(L("Memory"), readings.memoryHistory, nil, .blue, max: 100, tab: .memory, value: DiagFormat.percent(readings.memory.pressurePercent, digits: 0))
            mini(L("Disk"), readings.diskReadHistory, readings.diskWriteHistory, .teal, max: nil, tab: .disk, value: DiagFormat.rate(readings.diskRead + readings.diskWrite))
        }
    }
    func mini(_ title: String, _ h: History, _ second: History?, _ c: Color, max: Double?, tab: InfoSession.Tab, value: String) -> some View {
        HistoryGraph(history: h, second: second, maximum: max, color: c, secondColor: .orange)
            .frame(width: 46, height: 22)
            .overlay(alignment: .topLeading) { Text(title).font(.system(size: 7, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 2) }
            .onTapGesture { tool.openInfo(tab) }
            .help(Lf(L("%@: %@. Click for System Information."), title, value))
            .accessibilityElement().accessibilityLabel(title).accessibilityValue(value).accessibilityAddTraits(.isButton)
    }
}
