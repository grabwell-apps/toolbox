import AppKit
import SwiftUI
import ToolboxCore

/// Launch items: categories (and smart folders) on the left, the items on the right, details below.
struct LaunchItemsView: View {
    @ObservedObject var session: StartupSession
    @ObservedObject var tool: DiagTool
    init(session: StartupSession) { self.session = session; tool = session.tool }

    var view: LaunchView { session.settings.view }

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(8)
            Divider()
            if session.partial && !session.scanning { fdaBanner }
            if !session.message.isEmpty {
                HStack { Text(session.message).font(.callout).textSelection(.enabled); Spacer(); Button(L("Dismiss")) { session.message = "" } }.padding(.horizontal, 10).padding(.vertical, 5).background(Color.orange.opacity(0.12))
            }
            HSplitView {
                sidebar.frame(minWidth: 180, idealWidth: 230, maxWidth: 280)
                VSplitView {
                    list.frame(minHeight: 160)
                    details.frame(minHeight: 120, idealHeight: 180)
                }.frame(minWidth: 380)
            }
            Divider()
            HStack {
                if session.scanning { ProgressView().controlSize(.small) }
                Text(session.progress).lineLimit(1)
                Spacer()
                if !session.vtState.isEmpty { Text(session.vtState).lineLimit(1) }
                if let d = session.scannedAt { Text(Lf(L("Scanned %@"), DiagFormat.dateTime(d))) }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 4)
        }
        .sheet(isPresented: Binding(get: { session.differences != nil }, set: { if !$0 { session.differences = nil } })) { CompareSheet(session: session) }
        .sheet(isPresented: Binding(get: { tool.extras.showPowerSchedule }, set: { tool.extras.showPowerSchedule = $0 })) { PowerScheduleView(extras: tool.extras) }
        .sheet(item: $session.detail) { i in LaunchDetailSheet(session: session, item: i) }
        .sheet(isPresented: Binding(get: { session.plistText != nil }, set: { if !$0 { session.plistText = nil } })) {
            if let p = session.plistText { PathsSheet(title: p.0, paths: p.1.components(separatedBy: "\n")) }
        }
        .sheet(isPresented: $session.showUnknown) { UnknownItemsSheet(session: session) }
    }

    var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { scanButtons; layoutPicker; filterField; toggles; Spacer(minLength: 4); fileButtons }
            VStack(alignment: .leading, spacing: 6) { HStack { scanButtons; layoutPicker; Spacer(); fileButtons }; HStack { filterField; toggles } }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var scanButtons: some View {
        HStack(spacing: 4) {
            if session.scanning { Button(L("Stop")) { session.stopPressed() }.help(L("Stop the scan")) } else {
                Button { session.scan() } label: { Label(L("Scan"), systemImage: "arrow.clockwise") }.keyboardShortcut("r")
                Button { session.scanWithBackgroundItems() } label: { Image(systemName: "lock.shield") }.help(L("Scan including login and background items (administrator)"))
            }
            Button { tool.openTaskEditor(nil) } label: { Label(L("New Task"), systemImage: "plus") }.disabled(session.scanning)
        }
    }

    var layoutPicker: some View {
        Picker(L("View"), selection: Binding(get: { session.settings.layout }, set: { v in session.update { $0.layout = v } })) {
            ForEach(LaunchLayout.allCases, id: \.self) { l in Image(systemName: l.symbol).help(l.title).tag(l) }
        }.pickerStyle(.segmented).labelsHidden().fixedSize().help(L("List, icons or a timeline of scheduled runs"))
    }

    var filterField: some View {
        TextField(L("Filter"), text: Binding(get: { view.text }, set: { v in session.update { $0.view.text = v } })).textFieldStyle(.roundedBorder).frame(minWidth: 140, maxWidth: 220)
    }

    var toggles: some View {
        HStack(spacing: 8) {
            Toggle(L("Hide Apple"), isOn: Binding(get: { view.hideApple }, set: { v in session.update { $0.view.hideApple = v } })).toggleStyle(.checkbox)
            Toggle(L("Hide empty"), isOn: Binding(get: { view.hideEmpty }, set: { v in session.update { $0.view.hideEmpty = v } })).toggleStyle(.checkbox)
            if session.settings.virusTotal { Toggle(L("Hide clean"), isOn: Binding(get: { view.hideClean }, set: { v in session.update { $0.view.hideClean = v } })).toggleStyle(.checkbox) }
        }.disabled(session.scanning)
    }

    var fileButtons: some View {
        HStack(spacing: 4) {
            Button(L("Save…")) { session.saveScan() }.disabled(session.items.isEmpty || session.scanning).help(L("Save this scan to compare with later"))
            Button(L("Compare…")) { session.compare() }.disabled(session.items.isEmpty || session.scanning).help(L("Compare a saved scan with the list on screen"))
            Menu {
                Button(L("Export…")) { session.export() }
                Button(L("Copy All")) { session.copy(session.items.filter(view.shows)) }
                if !session.unknown.isEmpty { Button(L("Unknown to VirusTotal…")) { session.showUnknown = true } }
                if session.undo != nil { Button(L("Undo Move to Trash")) { session.undoDelete() } }
                Divider()
                Button(L("Add Other Users' Launch Agents…")) { session.scanOtherUsers() }.help(L("Asks for an administrator password; the items are shown, never changed"))
                Menu(L("Scan a System on Another Disk")) {
                    let vols = StartupSession.systemVolumes()
                    if vols.isEmpty { Text(L("No other Mac system disk is mounted")) }
                    ForEach(vols, id: \.self) { v in Button((v as NSString).lastPathComponent) { session.scanVolume(v) } }
                    Divider()
                    Button(L("Choose a Disk…")) { if let u = System.chooseFiles(title: L("Choose a mounted system disk"), folders: true).first { session.scanVolume(u.path) } }
                }
                Button(L("Power Schedule…")) { tool.extras.showPowerSchedule = true }
                Divider()
                Button(L("Import Task…")) { tool.importTask() }
                Button(L("Describe a Task…")) { tool.openTaskEditor(nil, describe: true) }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().disabled(session.scanning)
        }
    }

    var fdaBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.trianglebadge.exclamationmark").foregroundStyle(.orange)
            Text(L("Without Full Disk Access some places can't be read, so this list may be incomplete.")).font(.callout)
            Spacer()
            Button(L("Open System Settings")) { System.open(.fullDiskAccess) }
        }.padding(.horizontal, 10).padding(.vertical, 6).background(Color.orange.opacity(0.1))
    }

    var sidebar: some View {
        List {
            Section(L("Categories")) {
                let disabledCount = session.items.filter { $0.disabled && view.shows($0) }.count
                Button { session.smartFolder = nil; session.disabledOnly = true } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) { Text(L("Disabled")); Text(L("Items switched off, by you or the system")).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                        Spacer()
                        Text("\(disabledCount)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).listRowBackground(session.disabledOnly ? Color.accentColor.opacity(0.2) : Color.clear)
                ForEach(view.categories(session.items), id: \.0) { c, n in
                    Button { session.smartFolder = nil; session.disabledOnly = false; session.category = c } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) { Text(c.title); Text(c.summary).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                            Spacer()
                            Text("\(n)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).listRowBackground(session.smartFolder == nil && !session.disabledOnly && session.category == c ? Color.accentColor.opacity(0.2) : Color.clear)
                }
            }
            Section(L("Smart folders")) {
                ForEach(session.settings.smartFolders) { f in
                    Button { session.disabledOnly = false; session.smartFolder = f } label: { HStack { Image(systemName: "folder.badge.gearshape"); Text(f.name); Spacer(); Text("\(session.items.filter { f.matches($0, tags: session.settings.tags[$0.id] ?? []) }.count)").font(.caption).foregroundStyle(.secondary) } }
                        .buttonStyle(.plain).listRowBackground(session.smartFolder?.id == f.id ? Color.accentColor.opacity(0.2) : Color.clear)
                        .contextMenu { Button(L("Delete")) { session.update { $0.smartFolders.removeAll { $0.id == f.id } }; if session.smartFolder?.id == f.id { session.smartFolder = nil } } }
                }
                Button(L("New Smart Folder…")) { tool.newSmartFolder() }.buttonStyle(.link)
            }
        }.listStyle(.sidebar)
    }

    @ViewBuilder var list: some View {
        switch session.settings.layout {
        case .list: table
        case .grid: LaunchGrid(session: session, rows: session.shown, menu: { menu($0) })
        case .timeline: LaunchTimelineView(session: session, rows: session.shown)
        }
    }

    var table: some View {
        let rows = session.shown
        let cols = [DiagColumn(id: "on", title: L("On"), width: 34), DiagColumn(id: "name", title: L("Name"), width: 220), DiagColumn(id: "publisher", title: L("Publisher"), width: 150),
                    DiagColumn(id: "runs", title: L("Runs"), width: 150), DiagColumn(id: "program", title: L("Program"), width: 260), DiagColumn(id: "path", title: L("File"), width: 260),
                    DiagColumn(id: "vt", title: L("VirusTotal"), width: 80)]
        return DiagTable(data: DiagTableData(columns: session.settings.virusTotal ? cols : cols.dropLast(), count: rows.count, version: rows.hashValue, rowID: { rows[$0].id },
                                             text: { i, c in
                                                 let it = rows[i]
                                                 switch c {
                                                 case "on": return it.disabled ? L("Off") : "✓"
                                                 case "name": return it.name; case "publisher": return it.publisher; case "runs": return it.schedule
                                                 case "program": return it.program.isEmpty ? it.command : ([it.program] + it.arguments).joined(separator: " ")
                                                 case "path": return it.path; default: return it.virusTotal ?? ""
                                                 }
                                             },
                                             tooltip: { i, _ in rows[i].details },
                                             background: { i in
                                                 let it = rows[i]
                                                 if it.flagged { return NSColor.systemRed.withAlphaComponent(0.3) }
                                                 if it.programMissing { return NSColor.systemYellow.withAlphaComponent(0.3) }
                                                 if it.signature?.kind.isWarning == true { return NSColor.systemPink.withAlphaComponent(0.2) }
                                                 return nil
                                             },
                                             textColor: { i in rows[i].disabled ? .secondaryLabelColor : nil }),
                         selection: $session.selection,
                         onDoubleClick: { i in session.detail = rows[i] },
                         menu: { i in menu(rows[i]) })
        .overlay {
            if session.scanning && session.items.isEmpty { VStack(spacing: 8) { ProgressView(); Text(session.progress).foregroundStyle(.secondary) } }
            else if rows.isEmpty && !session.scanning { EmptyState(symbol: session.items.isEmpty ? "arrow.clockwise" : "checkmark.circle", title: session.items.isEmpty ? L("Not scanned yet") : L("Nothing here"), detail: session.items.isEmpty ? "" : (view.hideApple ? L("Apple's own items are hidden.") : ""), action: session.items.isEmpty ? { session.scan() } : nil) }
        }
    }

    func menu(_ i: LaunchItem) -> NSMenu {
        var items: [(String, () -> Void)?] = [(L("Details…"), { session.detail = i })]
        if [.userAgents, .globalAgents, .daemons].contains(i.category) {
            items.append((i.disabled ? L("Enable") : L("Disable"), { session.setEnabled(i, i.disabled) }))
            items.append((L("Edit Task…"), { tool.openTaskEditor(i) }))
            items.append((L("Show Property List"), { session.showPlist(i) }))
        }
        if [.userAgents, .globalAgents, .daemons].contains(i.category) && session.settings.changeWatcher {
            let watched = !session.settings.unwatched.contains(i.path)
            items.append((watched ? L("Don't Watch for Changes") : L("Watch for Changes"), { session.setWatched(i, !watched) }))
        }
        items.append((L("Tags…"), { session.editTags(i) }))
        if !i.path.isEmpty {
            items.append((L("Reveal File in Finder"), { System.reveal(URL(fileURLWithPath: i.path)) }))
            items.append((L("Go to Enclosing Folder"), { session.goTo(i) }))
            items.append((L("Share…"), { System.share([URL(fileURLWithPath: i.path)]) }))
        }
        if i.program.hasPrefix("/") { items.append((L("Reveal Program in Finder"), { System.reveal(URL(fileURLWithPath: i.program)) })) }
        items += [(L("Search Online"), { System.open(URL(string: "https://duckduckgo.com/?q=" + (i.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""))!) }),
                  (L("Copy"), { session.copy([i]) })]
        if let pid = tool.processes.table.entries.values.first(where: { !i.program.isEmpty && $0.path == i.program })?.pid { items.append((L("Show Process"), { tool.openProcesses(select: pid) })) }
        if !i.path.isEmpty && i.category != .browserExtensions { items += [nil, (L("Move to Trash…"), { session.delete(i) })] }
        return menuOf(items)
    }

    @ViewBuilder var details: some View {
        if let id = session.selection.first, let i = session.items.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(i.name).font(.headline)
                        if i.disabled {
                            Text(L("Disabled")).font(.caption).foregroundStyle(.secondary)
                            if [.userAgents, .globalAgents, .daemons].contains(i.category) && i.source == nil { Button(L("Enable")) { session.setEnabled(i, true) }.controlSize(.small).help(L("Turn this item back on")) }
                        }
                        if i.quarantined { Text(L("Quarantined")).font(.caption).foregroundStyle(.orange) }
                        ForEach(session.settings.tags[i.id] ?? [], id: \.self) { t in Text(t).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(Color.accentColor.opacity(0.2))) }
                    }
                    InfoRows(rows: [(L("Kind"), i.kindText), (L("Runs"), i.schedule), (L("Publisher"), i.publisher), (L("File"), i.path), (L("Program"), i.program)] + (i.programMissing ? [(L("Problem"), L("The program is missing."))] : []))
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            EmptyState(symbol: "list.bullet.rectangle", title: L("Select an item"))
        }
    }
}


/// Item information: name, path, hashes, size, dates, signing, VirusTotal.
struct LaunchDetailSheet: View {
    @ObservedObject var session: StartupSession
    let item: LaunchItem
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.name).font(.title3)
            ScrollView {
                InfoRows(rows: [(L("Category"), item.category.title), (L("Label"), item.label), (L("File"), item.path), (L("Program"), item.program),
                                (L("Arguments"), item.arguments.joined(separator: " ")), (L("Runs"), item.schedule), (L("Signed by"), item.signature?.summary ?? "—"),
                                (L("MD5"), item.hashes["MD5"] ?? "—"), (L("SHA-1"), item.hashes["SHA-1"] ?? "—"), (L("SHA-256"), item.hashes["SHA-256"] ?? "—"),
                                (L("Size"), item.size.map(DiagFormat.bytes) ?? "—"), (L("Modified"), item.modified.map { DiagFormat.dateTime($0) } ?? "—"),
                                (L("VirusTotal"), item.virusTotal ?? "—"), (L("Status"), item.label.isEmpty ? "—" : System.launchStatus(item.label))])
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                if !item.path.isEmpty { Button(L("Reveal in Finder")) { System.reveal(URL(fileURLWithPath: item.path)) } }
                Button(L("Copy")) { session.copy([item]) }
                Spacer()
                Button(L("Close")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 520, minHeight: 380)
    }
}

/// Differences between a saved scan and the list on screen.
struct CompareSheet: View {
    @ObservedObject var session: StartupSession
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let diffs = session.differences ?? []
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Differences")).font(.headline)
            Text(session.comparedWith).font(.callout).foregroundStyle(.secondary)
            if diffs.isEmpty { EmptyState(symbol: "checkmark.seal", title: L("No differences")) } else {
                List(diffs, id: \.self) { d in
                    HStack(alignment: .top) {
                        Text(d.change.symbol).font(.headline.monospaced()).foregroundStyle(d.change == .added ? .green : d.change == .removed ? .red : .orange).frame(width: 18)
                        VStack(alignment: .leading) {
                            Text(d.item.name).bold()
                            Text("\(d.item.category.title) · \(d.item.path)").font(.caption).foregroundStyle(.secondary)
                            if !d.reasons.isEmpty { Text(Lf(L("Changed: %@"), d.reasons.joined(separator: ", "))).font(.caption) }
                        }
                    }
                }
            }
            HStack {
                Text(Lf(L("%d added, %d removed, %d changed"), diffs.filter { $0.change == .added }.count, diffs.filter { $0.change == .removed }.count, diffs.filter { $0.change == .changed }.count)).font(.caption)
                Spacer()
                Button(L("Copy")) { System.copy(diffs.map { "\($0.change.symbol) \($0.item.category.title): \($0.item.name) \($0.reasons.joined(separator: ", "))" }.joined(separator: "\n")) }
                Button(L("Close")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 560, minHeight: 400)
    }
}
