import AppKit
import SwiftUI
import ToolboxCore

/// Traffic per app: a live graph with time ranges, usage totals by app, host and type, and the alerts list.
struct TrafficView: View {
    @ObservedObject var session: TrafficSession
    @ObservedObject var tool: NetworkTool
    init(session: TrafficSession) { self.session = session; tool = session.tool }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { tabs; Spacer(minLength: 4); live; controls }
                VStack(alignment: .leading, spacing: 6) { HStack { tabs; Spacer(); controls }; live }
            }
            .padding(8)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            if tool.settings.traffic.incognito {
                Banner(symbol: "eye.slash", text: L("Incognito is on: nothing is being recorded."), tint: .orange) {
                    Button(L("Turn Off")) { tool.update { $0.traffic.incognito = false } }
                }
            }
            switch session.tab {
            case .graph: TrafficGraphPage(session: session)
            case .usage: TrafficUsagePage(session: session)
            case .alerts: TrafficAlertsPage(session: session)
            }
            if !session.status.isEmpty {
                Divider()
                HStack { if session.statusIsError { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }; Text(session.status).lineLimit(2); Spacer() }
                    .font(.callout).padding(.horizontal, 10).padding(.vertical, 5)
            }
        }
        .onAppear { session.ensureLoaded() }
    }

    var tabs: some View {
        Picker("", selection: $session.tab) {
            ForEach(TrafficSession.Tab.allCases, id: \.self) { t in
                Text(t == .alerts && session.alerts.unread > 0 ? "\(t.title) (\(session.alerts.unread))" : t.title).tag(t)
            }
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
    }

    var live: some View {
        HStack(spacing: 10) {
            Label(session.rateText(session.rateIn), systemImage: "arrow.down").foregroundStyle(TrafficColors.incoming(tool.settings.traffic.theme))
            Label(session.rateText(session.rateOut), systemImage: "arrow.up").foregroundStyle(TrafficColors.outgoing(tool.settings.traffic.theme))
        }
        .font(.callout.monospacedDigit())
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    var controls: some View {
        HStack(spacing: 6) {
            Toggle(isOn: Binding(get: { tool.settings.traffic.incognito }, set: { v in tool.update { $0.traffic.incognito = v } })) { Image(systemName: "eye.slash") }
                .toggleStyle(.button).help(L("Incognito: stop recording")).accessibilityLabel(L("Incognito"))
            Button { session.toggleMini() } label: { Image(systemName: "rectangle.inset.topright.filled") }.help(L("Mini traffic graph")).accessibilityLabel(L("Mini traffic graph"))
            Menu {
                Button(session.snoozed ? L("End Snooze") : L("Snooze Notifications for 24 Hours")) { session.toggleSnooze() }
                Divider()
                Button(L("Clear History…")) { session.clearHistory() }
                Button(L("Traffic Settings…")) { tool.controller?.openSettings("network") }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L("More"))
        }.fixedSize()
    }
}

enum TrafficColors {
    static func incoming(_ t: TrafficSettings.GraphTheme) -> Color { t == .mono ? .primary : t == .contrast ? Color(red: 0, green: 0.35, blue: 1) : .blue }
    static func outgoing(_ t: TrafficSettings.GraphTheme) -> Color { t == .mono ? .secondary : t == .contrast ? Color(red: 1, green: 0.45, blue: 0) : .orange }
}

// MARK: Graph

struct TrafficGraphPage: View {
    @ObservedObject var session: TrafficSession
    @State private var graphSize = CGSize(width: 600, height: 300)

    var body: some View {
        let series = session.series()
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { rangePicker; appFilter; Spacer(minLength: 4); inspectInfo; saveButton }
                VStack(alignment: .leading, spacing: 6) { HStack { rangePicker; appFilter; Spacer(); saveButton }; inspectInfo }
            }
            .padding(8).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 0) {
                TrafficGraph(points: series, value: session.value, theme: session.settings.theme, units: session.settings.units, markIdle: session.settings.markIdle,
                             alerts: session.alerts.alerts.map(\.date), selected: session.inspected) { t in session.inspected = t }
                    .contextMenu {
                        Button(L("Back to Live")) { session.inspected = nil }.disabled(session.inspected == nil)
                        Button(L("Save Graph as Image…")) { session.saveImage(snapshot(series)) }
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: 160)
                    .background(GeometryReader { g in Color.clear.onAppear { graphSize = g.size }.onChange(of: g.size) { _, s in graphSize = s } })
                Divider()
                appsList(series).frame(width: 230)
            }
            TrafficZoomBar(session: session)
            if !session.running && !session.settings.incognito {
                Text(L("Traffic is counted while this window or the mini graph is open. Turn on background counting in Settings to keep a full history.")).font(.caption).foregroundStyle(.secondary).padding(6)
            }
        }
    }

    var rangePicker: some View {
        Picker("", selection: $session.range) { ForEach(TrafficRange.allCases, id: \.self) { Text($0.title).tag($0) } }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .onChange(of: session.range) { _, _ in session.inspected = nil; session.zoom = 1; session.position = 1 }
    }

    var appFilter: some View {
        Menu {
            Button(L("All Apps")) { session.graphApps = [] }
            Divider()
            ForEach(session.history.apps.keys.sorted(), id: \.self) { a in
                Toggle(a, isOn: Binding(get: { session.graphApps.contains(a) }, set: { _ in session.toggleGraphApp(a) }))
            }
        } label: { Text(session.graphApps.isEmpty ? L("All Apps") : Lf(L("%d apps"), session.graphApps.count)) }
        .fixedSize()
    }

    @ViewBuilder var inspectInfo: some View {
        if let t = session.inspected {
            HStack(spacing: 6) {
                Text(DateFormatter.localizedString(from: t, dateStyle: .short, timeStyle: .medium)).monospacedDigit()
                Button(L("Live")) { session.inspected = nil }
            }.font(.callout).fixedSize()
        }
    }

    var saveButton: some View {
        Button { session.saveImage(snapshot(session.series())) } label: { Image(systemName: "square.and.arrow.down") }.help(L("Save Graph as Image…")).accessibilityLabel(L("Save Graph as Image…"))
    }

    @MainActor func snapshot(_ series: [TrafficPoint]) -> NSImage? {
        let r = ImageRenderer(content: TrafficGraph(points: series, value: session.value, theme: session.settings.theme, units: session.settings.units, markIdle: session.settings.markIdle, alerts: [], selected: nil, onPick: { _ in })
            .frame(width: max(400, graphSize.width), height: max(200, graphSize.height)).background(Color(nsColor: .windowBackgroundColor)))
        r.scale = 2
        return r.nsImage
    }

    /// The apps behind the clicked point, or over the whole range.
    func appsList(_ series: [TrafficPoint]) -> some View {
        let list: [(String, InOut)]
        if let p = session.inspectedPoint { list = TrafficHistory.ranked(p) } else {
            var sum: [String: InOut] = [:]
            for p in series { for (k, v) in p.apps { sum[k, default: InOut()] += v } }
            list = sum.sorted { $0.value.total > $1.value.total }
        }
        return VStack(alignment: .leading, spacing: 0) {
            Text(session.inspected != nil ? L("Apps at this point") : session.zoom > 1 ? L("Apps in the zoomed part") : Lf(L("Apps in the last %@"), session.range.title)).font(.subheadline.bold()).padding(8)
            List(list, id: \.0) { a in
                HStack {
                    Text(a.0).lineLimit(1)
                    Spacer()
                    Text(TrafficFormat.amount(a.1.total)).monospacedDigit().foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { session.toggleGraphApp(a.0) }
                .contextMenu {
                    Button(session.graphApps.contains(a.0) ? L("Remove From Graph") : L("Show on Graph")) { session.toggleGraphApp(a.0) }
                    Button(session.settings.incognitoApps.contains(a.0) ? L("Record This App Again") : L("Don't Record This App")) { session.toggleIncognito(a.0) }
                }
            }
            .overlay { if list.isEmpty { Text(L("No traffic yet")).foregroundStyle(.secondary) } }
        }
    }
}

/// The graph: incoming above the line, outgoing below, idle periods shaded, alerts as dots; click to inspect.
struct TrafficGraph: View {
    let points: [TrafficPoint]
    let value: (TrafficPoint) -> InOut
    let theme: TrafficSettings.GraphTheme
    let units: TrafficFormat.Units
    let markIdle: Bool
    let alerts: [Date]
    let selected: Date?
    var showScale = true
    let onPick: (Date) -> Void

    var body: some View {
        GeometryReader { g in
            let vals = points.map(value)
            let step = points.count > 1 ? points[1].t.timeIntervalSince(points[0].t) : 1
            let peak = max(1, vals.map { max($0.i, $0.o) }.max() ?? 1)
            let mid = g.size.height / 2
            let w = g.size.width / CGFloat(max(1, points.count))
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    if markIdle {
                        for (k, p) in points.enumerated() where p.idle {
                            ctx.fill(Path(CGRect(x: CGFloat(k) * w, y: 0, width: w + 0.5, height: size.height)), with: .color(Color.primary.opacity(0.06)))
                        }
                    }
                    var inPath = Path(), outPath = Path()
                    inPath.move(to: CGPoint(x: 0, y: mid)); outPath.move(to: CGPoint(x: 0, y: mid))
                    for (k, v) in vals.enumerated() {
                        let x = CGFloat(k) * w + w / 2
                        inPath.addLine(to: CGPoint(x: x, y: mid - CGFloat(Double(v.i) / Double(peak)) * (mid - 4)))
                        outPath.addLine(to: CGPoint(x: x, y: mid + CGFloat(Double(v.o) / Double(peak)) * (mid - 4)))
                    }
                    inPath.addLine(to: CGPoint(x: size.width, y: mid)); outPath.addLine(to: CGPoint(x: size.width, y: mid))
                    ctx.fill(inPath, with: .color(TrafficColors.incoming(theme).opacity(0.35)))
                    ctx.stroke(inPath, with: .color(TrafficColors.incoming(theme)), lineWidth: 1.2)
                    ctx.fill(outPath, with: .color(TrafficColors.outgoing(theme).opacity(0.35)))
                    ctx.stroke(outPath, with: .color(TrafficColors.outgoing(theme)), lineWidth: 1.2)
                    ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: mid)); $0.addLine(to: CGPoint(x: size.width, y: mid)) }, with: .color(.secondary.opacity(0.5)), lineWidth: 0.5)
                    if let first = points.first?.t {
                        for a in alerts {
                            let k = a.timeIntervalSince(first) / step
                            guard k >= 0, k < Double(points.count) else { continue }
                            ctx.fill(Path(ellipseIn: CGRect(x: CGFloat(k) * w + w / 2 - 3, y: 2, width: 6, height: 6)), with: .color(.red))
                        }
                        if let s = selected {
                            let k = s.timeIntervalSince(first) / step
                            if k >= 0, k < Double(points.count) {
                                let x = CGFloat(k) * w + w / 2
                                ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(.accentColor), lineWidth: 1.5)
                            }
                        }
                    }
                }
                if showScale { VStack(alignment: .leading) {
                    Text(L("In") + " " + TrafficFormat.rate(Double(peak) / step, units)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                    Text(L("Out") + " " + TrafficFormat.rate(Double(peak) / step, units)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }.padding(2) }
            }
            .contentShape(Rectangle())
            .onTapGesture { loc in
                let k = Int(loc.x / w)
                if points.indices.contains(k) { onPick(points[k].t) }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(L("Traffic graph"))
    }
}

// MARK: Usage

struct TrafficUsagePage: View {
    @ObservedObject var session: TrafficSession

    var body: some View {
        let rows = session.usageRows()
        let total = rows.reduce(Int64(0)) { $0 + $1.1.total }
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { viewPicker; periodPicker; localityPicker; Spacer(minLength: 4); exportButton }
                VStack(alignment: .leading, spacing: 6) { HStack { viewPicker; Spacer(); exportButton }; HStack { periodPicker; localityPicker } }
            }.padding(8).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text(session.usageView.title).frame(maxWidth: .infinity, alignment: .leading)
                Text(L("In")).frame(width: 90, alignment: .trailing)
                Text(L("Out")).frame(width: 90, alignment: .trailing)
                Text(L("Total")).frame(width: 90, alignment: .trailing)
                Text("").frame(width: 120)
            }.font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 4)
            List(rows, id: \.0) { r in
                HStack {
                    Text(session.usageView == .hosts ? session.hostTitle(r.0) : r.0).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).help(r.0)
                    Text(TrafficFormat.amount(r.1.i)).frame(width: 90, alignment: .trailing)
                    Text(TrafficFormat.amount(r.1.o)).frame(width: 90, alignment: .trailing)
                    Text(TrafficFormat.amount(r.1.total)).frame(width: 90, alignment: .trailing)
                    ProgressView(value: Double(r.1.total), total: Double(max(1, total))).frame(width: 120)
                        .overlay(alignment: .leading) {
                            if session.usageView == .apps, let v = session.vtResults[r.0] {
                                Text(v.text).font(.caption2.bold()).foregroundStyle(v.flagged ? .red : .secondary).padding(.horizontal, 3)
                                    .background(Capsule().fill(Color(nsColor: .windowBackgroundColor))).help(L("VirusTotal: engines that flag the program / engines that checked it"))
                            }
                        }
                }
                .monospacedDigit()
                .contextMenu {
                    if session.usageView == .apps {
                        Button(L("Show on Graph")) { session.graphApps = [r.0]; session.tab = .graph }
                        Button(session.settings.incognitoApps.contains(r.0) ? L("Record This App Again") : L("Don't Record This App")) { session.toggleIncognito(r.0) }
                        Button(L("Forget This App…")) { session.forget(r.0) }
                        if session.settings.virusTotal { Button(L("Check with VirusTotal")) { session.checkVirusTotal([r.0]) } }
                    } else if session.usageView == .hosts {
                        Button(L("Copy Address")) { System.copy(r.0) }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .overlay { if rows.isEmpty { EmptyState(symbol: "chart.bar", title: L("No traffic recorded in this period")) } }
            Divider()
            HStack {
                Text(Lf(L("Total: %@"), TrafficFormat.amount(total))).monospacedDigit()
                if session.settings.virusTotal && session.usageView == .apps {
                    Button(L("Check All with VirusTotal")) { session.checkVirusTotal(rows.map(\.0)) }.controlSize(.small)
                    if !session.vtState.isEmpty { Text(session.vtState).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                if session.settings.dataPlan.on {
                    let plan = session.settings.dataPlan
                    let used = session.history.total(since: plan.periodStart(Date())).total
                    Text(Lf(L("Data plan: %@ of %@"), TrafficFormat.amount(used), TrafficFormat.amount(plan.limitBytes))).monospacedDigit()
                    ProgressView(value: min(1, Double(used) / Double(max(1, plan.limitBytes)))).frame(width: 120).tint(used >= plan.limitBytes ? .red : .accentColor)
                }
            }.font(.callout).padding(8)
        }
    }

    var viewPicker: some View {
        Picker("", selection: $session.usageView) { ForEach(TrafficSession.UsageView.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
    }
    var periodPicker: some View {
        Picker(L("Period"), selection: $session.period) { ForEach(TrafficHistory.UsagePeriod.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
    }
    var localityPicker: some View {
        Picker(L("Hosts"), selection: $session.locality) { ForEach(TrafficHistory.Locality.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize().disabled(session.usageView != .hosts)
    }
    var exportButton: some View { Button(L("Export…")) { session.exportUsage() } }
}

// MARK: Alerts

struct TrafficAlertsPage: View {
    @ObservedObject var session: TrafficSession

    var body: some View {
        let list = session.alerts.sorted(session.alertSort)
        VStack(spacing: 0) {
            HStack {
                Picker(L("Sort by"), selection: $session.alertSort) { ForEach(AlertsLog.Sort.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
                Spacer()
                Button(L("Mark All as Read")) { session.markAllRead() }.disabled(session.alerts.unread == 0)
                Button(L("Clear…")) { session.clearAlerts() }.disabled(list.isEmpty)
            }.padding(8)
            Divider()
            List(list) { a in
                HStack(alignment: .top, spacing: 8) {
                    Circle().fill(a.read ? Color.clear : Color.accentColor).frame(width: 7, height: 7).padding(.top, 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(a.kind.title).font(.callout.bold())
                        Text(a.text).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Text(DateFormatter.localizedString(from: a.date, dateStyle: .short, timeStyle: .short)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .contextMenu {
                    Button(L("Show on Graph")) { session.range = .day; session.inspected = a.date; session.tab = .graph }
                    Button(L("Copy")) { System.copy("\(a.kind.title): \(a.text)") }
                }
            }
            .overlay { if list.isEmpty { EmptyState(symbol: "bell", title: L("No alerts"), detail: L("Choose what to watch in Settings › Network Tools › Traffic.")) } }
        }
    }
}

// MARK: Mini graph

/// A small floating graph of the last five minutes.
struct MiniTrafficView: View {
    @ObservedObject var session: TrafficSession
    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Label(session.rateText(session.rateIn), systemImage: "arrow.down").foregroundStyle(TrafficColors.incoming(session.settings.theme))
                Spacer()
                Label(session.rateText(session.rateOut), systemImage: "arrow.up").foregroundStyle(TrafficColors.outgoing(session.settings.theme))
            }.font(.caption.monospacedDigit())
            TrafficGraph(points: session.history.series(.fiveMinutes, now: Date()), value: session.value, theme: session.settings.theme, units: session.settings.units,
                         markIdle: false, alerts: [], selected: nil, showScale: false) { _ in session.tool.openTraffic(tab: .graph) }
        }
        .padding(6)
        .contextMenu {
            Button(L("Open Traffic")) { session.tool.openTraffic() }
            Menu(L("Opacity")) { ForEach([1.0, 0.9, 0.75, 0.6, 0.45], id: \.self) { v in Button("\(Int(v * 100)) %") { session.setMiniOpacity(v) } } }
            Button(L("Hide")) { session.hideMini() }
        }
    }
}
