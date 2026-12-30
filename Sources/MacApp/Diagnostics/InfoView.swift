import AppKit
import SwiftUI
import ToolboxCore

/// System information: summary, CPU, memory, disk, network, GPU, battery, sensors and the hardware tree. Readings run
/// only while this window is open; the CPU graph remembers the busiest process at each moment (for its hover).
final class InfoSession: ObservableObject {
    unowned let tool: DiagTool
    enum Tab: String, CaseIterable {
        case summary, cpu, memory, disk, network, gpu, battery, sensors, hardware
        var title: String {
            switch self {
            case .summary: return L("Summary"); case .cpu: return L("CPU"); case .memory: return L("Memory"); case .disk: return L("Disk"); case .network: return L("Network")
            case .gpu: return L("GPU"); case .battery: return L("Battery"); case .sensors: return L("Sensors"); case .hardware: return L("Hardware")
            }
        }
    }
    @Published var tab: Tab = .summary { didSet { syncTop() } }
    @Published private(set) var summary = HardwareSummary()
    @Published private(set) var tree: [HardwareNode] = []
    @Published private(set) var loadingTree = false
    @Published var showHidden = false
    @Published var graphSensor: String?
    private var running = false

    init(tool: DiagTool) { self.tool = tool }

    func start() {
        guard !running else { return }
        running = true
        if summary.modelIdentifier.isEmpty { summary = System.hardwareSummary() }
        tool.readings.setWanted("info", true)
        syncTop()
    }

    func stop() {
        running = false
        tool.readings.setWanted("info", false)
        tool.readings.topProcessNote = false
    }

    private func syncTop() { tool.readings.topProcessNote = running && tab == .cpu }

    func loadTree() {
        guard tree.isEmpty, !loadingTree else { return }
        loadingTree = true
        let work = { [weak self] in
            let t = HardwareNode.tree(System.hardwareTreeJSON())
            let done: () -> Void = { self?.tree = t; self?.loadingTree = false }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    var shownTree: [HardwareNode] { tool.settings.hideSerials ? HardwareNode.masked(tree) : tree }

    func saveReport() {
        guard let url = System.chooseSaveURL(name: L("System Report") + ".txt", type: nil) else { return }
        let format = HardwareReport.Format(rawValue: url.pathExtension.lowercased() == "txt" ? "text" : url.pathExtension.lowercased()) ?? .text
        let text = HardwareReport.render(summary: summary.rows(hideSerial: tool.settings.hideSerials), tree: shownTree, sensors: tool.settings.sensors.layout.apply(tool.readings.sensors), format: format, fahrenheit: tool.settings.fahrenheit)
        try? System.write(Data(text.utf8), to: url)
    }

    func chooseLogFile() {
        guard let url = System.chooseSaveURL(name: L("Sensors") + ".csv", type: .commaSeparatedText) else { return }
        tool.update { $0.sensors.logFile = url.path; $0.sensors.logOn = true }
        tool.readings.setWanted("sensorlog", true)
    }
}

struct SystemInfoView: View {
    @ObservedObject var session: InfoSession
    @ObservedObject var readings: Readings
    @ObservedObject var tool: DiagTool
    init(session: InfoSession) { self.session = session; readings = session.tool.readings; tool = session.tool }

    var f: Bool { tool.settings.fahrenheit }

    var body: some View {
        NavigationSplitView {
            List(InfoSession.Tab.allCases, id: \.self, selection: Binding(get: { session.tab }, set: { if let t = $0 { session.tab = t } })) { t in Text(t.title).tag(t) }
                .navigationSplitViewColumnWidth(min: 140, ideal: 160, max: 200)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) { page }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            .toolbar {
                ToolbarItem { Button { session.saveReport() } label: { Image(systemName: "square.and.arrow.down") }.help(L("Save a report (text, CSV, HTML or XML)")) }
            }
        }
    }

    @ViewBuilder var page: some View {
        let r = readings
        switch session.tab {
        case .summary:
            Text(session.summary.modelName.isEmpty ? L("This Mac") : session.summary.modelName).font(.title2)
            InfoRows(rows: session.summary.rows(hideSerial: tool.settings.hideSerials) + [(L("Load average"), r.load.map { String(format: "%.2f", $0) }.joined(separator: "  "))])
            let level = HealthScore.level(batteryCondition: r.battery.present ? r.battery.condition : nil, batteryCapacity: r.battery.maxCapacityPercent, drives: tool.drives.drives.map(tool.drives.health))
            HStack { Text(L("Overall health")).foregroundStyle(.secondary); Text(level.title).bold() }
            HStack { Button(L("Copy")) { System.copy(session.summary.rows(hideSerial: tool.settings.hideSerials).map { "\($0.0): \($0.1)" }.joined(separator: "\n")) }; Button(L("Processes…")) { tool.openProcesses() } }
        case .cpu:
            InfoRows(rows: [(L("User"), DiagFormat.percent(r.cpu.user)), (L("System"), DiagFormat.percent(r.cpu.system)), (L("Idle"), DiagFormat.percent(r.cpu.idle)),
                            (L("Load average"), r.load.map { String(format: "%.2f", $0) }.joined(separator: " / ")), (L("Uptime"), DiagFormat.uptime(session.summary.uptime)),
                            (L("Cores"), "\(session.summary.performanceCores) P + \(session.summary.efficiencyCores) E")])
            Text(L("Hover the graph to see the busiest process at that moment.")).font(.caption).foregroundStyle(.secondary)
            HistoryGraph(history: r.cpuHistory, maximum: 100, format: { DiagFormat.percent($0) }).frame(height: 120)
            Text(L("Per core")).font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                ForEach(r.coreHistories.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(coreName(i)).font(.caption2).foregroundStyle(.secondary)
                        HistoryGraph(history: r.coreHistories[i], maximum: 100, color: i < session.summary.performanceCores || session.summary.performanceCores == 0 ? .accentColor : .teal, format: { DiagFormat.percent($0) }).frame(height: 40)
                    }
                }
            }
        case .memory:
            InfoRows(rows: [(L("Pressure"), "\(r.memory.pressureTitle) (\(DiagFormat.percent(r.memory.pressurePercent, digits: 0)))"), (L("Installed"), DiagFormat.bytes(r.memory.total)),
                            (L("Used"), DiagFormat.bytes(r.memory.used)), (L("App memory"), DiagFormat.bytes(r.memory.app)), (L("Wired"), DiagFormat.bytes(r.memory.wired)),
                            (L("Compressed"), DiagFormat.bytes(r.memory.compressed)), (L("Cached files"), DiagFormat.bytes(r.memory.cached)), (L("Free"), DiagFormat.bytes(r.memory.free)),
                            (L("Swap used"), "\(DiagFormat.bytes(r.memory.swapUsed)) / \(DiagFormat.bytes(r.memory.swapTotal))"), (L("Page ins / outs"), "\(r.memory.pageIns) / \(r.memory.pageOuts)")])
            HistoryGraph(history: r.memoryHistory, maximum: 100, color: .green, format: { DiagFormat.percent($0, digits: 0) }).frame(height: 120)
        case .disk:
            InfoRows(rows: [(L("Read/s"), DiagFormat.rate(r.diskRead)), (L("Written/s"), DiagFormat.rate(r.diskWrite))] +
                     (r.startupDisk.map { [(L("Startup disk"), Lf(L("%@ free of %@"), DiagFormat.bytes($0.free), DiagFormat.bytes($0.total)))] } ?? []))
            PairGraph(first: r.diskReadHistory, second: r.diskWriteHistory, style: tool.settings.pairGraph, firstName: L("Read"), secondName: L("Written"))
            Picker(L("Graph"), selection: Binding(get: { tool.settings.pairGraph }, set: { v in tool.update { $0.pairGraph = v } })) { ForEach(DiagSettings.PairGraph.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            VolumeList()
        case .network:
            InfoRows(rows: [(L("Interface"), r.interface), (L("Received/s"), DiagFormat.rate(r.netIn)), (L("Sent/s"), DiagFormat.rate(r.netOut)),
                            (L("Packets in/s"), DiagFormat.plain(r.packetsIn.rounded())), (L("Packets out/s"), DiagFormat.plain(r.packetsOut.rounded()))])
            PairGraph(first: r.netInHistory, second: r.netOutHistory, style: tool.settings.pairGraph, firstName: L("Received"), secondName: L("Sent"))
            Button(L("Connections…")) { tool.openConnections() }
        case .gpu:
            InfoRows(rows: [(L("Model"), r.gpuModel), (L("Use"), r.gpu.map { DiagFormat.percent($0) } ?? L("Not reported"))])
            if r.gpu != nil { HistoryGraph(history: r.gpuHistory, maximum: 100, color: .purple, format: { DiagFormat.percent($0) }).frame(height: 120) }
        case .battery:
            if r.battery.present {
                InfoRows(rows: [(L("Level"), "\(r.battery.level)%"), (L("Source"), r.battery.onAC ? L("Power adapter") : L("Battery")), (L("State"), r.battery.state.title),
                                (L("Time"), r.battery.timeText), (L("Cycles"), r.battery.cycles.map(String.init) ?? "—"), (L("Condition"), r.battery.condition),
                                (L("Maximum capacity"), r.battery.maxCapacityPercent.map { "\($0)%" } ?? "—"), (L("Temperature"), r.battery.temperature.map { DiagFormat.temperature($0, fahrenheit: f) } ?? "—"),
                                (L("Power"), r.battery.watts.map(DiagFormat.watts) ?? "—")])
                HistoryGraph(history: r.batteryHistory, maximum: 100, color: .green, format: { "\(Int($0))%" }).frame(height: 100)
                Button(L("Battery Settings…")) { System.open(.battery) }
            } else { EmptyState(symbol: "battery.0", title: L("No battery")) }
        case .sensors: sensors
        case .hardware: hardware
        }
    }

    func coreName(_ i: Int) -> String {
        let p = session.summary.performanceCores
        guard p > 0 else { return Lf(L("Core %d"), i + 1) }
        return i < p ? Lf(L("P-core %d"), i + 1) : Lf(L("E-core %d"), i - p + 1)
    }

    var sensors: some View {
        let layout = tool.settings.sensors.layout
        let list = layout.apply(readings.sensors, showHidden: session.showHidden)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker(L("Every"), selection: Binding(get: { tool.settings.sensors.interval }, set: { v in tool.update { $0.sensors.interval = v } })) {
                    ForEach(SensorSettings.intervals, id: \.self) { Text(Lf(L("%@ s"), DiagFormat.plain($0))).tag($0) }
                }.fixedSize()
                Toggle(L("Show hidden"), isOn: $session.showHidden).toggleStyle(.checkbox)
                Toggle("°F", isOn: Binding(get: { tool.settings.fahrenheit }, set: { v in tool.update { $0.fahrenheit = v } })).toggleStyle(.checkbox)
                Spacer()
                if tool.settings.sensors.logOn { Button(L("Stop Logging")) { tool.update { $0.sensors.logOn = false }; tool.readings.setWanted("sensorlog", false) } }
                else { Button(L("Log to CSV…")) { session.chooseLogFile() } }
            }
            if list.isEmpty { EmptyState(symbol: "thermometer.medium.slash", title: L("No sensors"), detail: L("This Mac reports no readable sensors.")) }
            ForEach(SensorReading.Kind.allCases, id: \.self) { kind in
                let group = list.filter { $0.kind == kind }
                if !group.isEmpty {
                    Text(kind.title).font(.headline)
                    ForEach(group) { s in sensorRow(s, hidden: layout.hidden.contains(s.id), all: list) }
                }
            }
            if let id = session.graphSensor, let h = readings.sensorHistories[id], let s = readings.sensors.first(where: { $0.id == id }) {
                Text(layout.names[id] ?? s.name).font(.headline)
                HistoryGraph(history: h, color: .orange, format: { SensorReading(id: id, name: "", kind: s.kind, value: $0).text(fahrenheit: f) }).frame(height: 100)
            }
        }
    }

    func sensorRow(_ s: SensorReading, hidden: Bool, all: [SensorReading]) -> some View {
        HStack {
            TextField("", text: Binding(get: { tool.settings.sensors.layout.names[s.id] ?? s.name }, set: { v in tool.update { $0.sensors.layout.names[s.id] = v == s.name || v.isEmpty ? nil : v } }))
                .textFieldStyle(.plain).frame(minWidth: 160).foregroundStyle(hidden ? .secondary : .primary)
            Text(s.group).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(s.text(fahrenheit: f)).monospacedDigit()
            Menu {
                ForEach(SensorPolling.choices, id: \.self) { p in
                    Button { tool.update { $0.sensors.periods[s.id] = p == 0 ? nil : p } } label: {
                        let on = (tool.settings.sensors.periods[s.id] ?? 0) == p
                        Text((on ? "✓ " : "") + (p == 0 ? L("Common interval") : Lf(L("Every %@ s"), DiagFormat.plain(p))))
                    }
                }
            } label: { Image(systemName: tool.settings.sensors.periods[s.id] == nil ? "timer" : "timer.circle.fill") }
                .menuStyle(.borderlessButton).fixedSize().help(L("Polling period for this sensor"))
            Button { session.graphSensor = s.id } label: { Image(systemName: "chart.xyaxis.line") }.buttonStyle(.plain).help(L("Graph"))
            Button { tool.update { $0.sensors.layout.move(s.id, by: -1, in: all) } } label: { Image(systemName: "chevron.up") }.buttonStyle(.plain).help(L("Move up"))
            Button { tool.update { $0.sensors.layout.move(s.id, by: 1, in: all) } } label: { Image(systemName: "chevron.down") }.buttonStyle(.plain).help(L("Move down"))
            Button { tool.update { if hidden { $0.sensors.layout.hidden.remove(s.id) } else { $0.sensors.layout.hidden.insert(s.id) } } } label: { Image(systemName: hidden ? "eye.slash" : "eye") }.buttonStyle(.plain).help(hidden ? L("Show") : L("Hide"))
        }
    }

    var hardware: some View {
        VStack(alignment: .leading, spacing: 8) {
            if session.loadingTree { ProgressView(L("Reading hardware…")) }
            else if session.tree.isEmpty { EmptyState(symbol: "cpu", title: L("Hardware tree"), detail: L("Reads every hardware category once (takes a few seconds)."), action: { session.loadTree() }) }
            else {
                VStack(alignment: .leading, spacing: 4) { ForEach(session.shownTree) { HardwareNodeView(node: $0) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { session.loadTree() }
    }
}

extension HardwareNode {
    var optionalChildren: [HardwareNode]? { children.isEmpty ? nil : children }
}

/// One row of the hardware tree: children indented under their parent, and the title opens the group too (BUG 56 in
/// run 14: an outline outside a list showed child rows flush with their parents; run 13: only the arrow opened it).
struct HardwareNodeView: View {
    let node: HardwareNode
    @State private var open = false

    var body: some View {
        if node.children.isEmpty {
            HStack(alignment: .firstTextBaseline) {
                Text(node.title)
                if !node.value.isEmpty { Text(node.value).foregroundStyle(.secondary).textSelection(.enabled) }
            }
        } else {
            DisclosureGroup(isExpanded: $open) {
                // Full width and leading, or rows with no sub-groups centre in the pane (BUG 61 in run 15).
                VStack(alignment: .leading, spacing: 4) { ForEach(node.children) { HardwareNodeView(node: $0) } }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 18).padding(.top, 2)
            } label: {
                Text(node.title).bold().contentShape(Rectangle()).onTapGesture { open.toggle() }
            }
        }
    }
}
