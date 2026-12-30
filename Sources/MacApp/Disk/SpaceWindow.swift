import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// A space window: the start screen (disks, a folder, a saved scan), then the scan with its folder tree, the map,
/// an info panel explaining hidden space, and the collector for deleting several items together.
struct SpaceWindowView: View {
    @ObservedObject var doc: SpaceDocument
    @ObservedObject var tool: DiskTool

    var body: some View {
        VStack(spacing: 0) {
            if doc.phase == .start || (doc.tree == nil && !doc.isScanning) {
                SpaceStartView(doc: doc, tool: tool)
            } else {
                SpaceToolbar(doc: doc, tool: tool)
                Divider()
                if doc.isScanning { SpaceProgressStrip(doc: doc); Divider() }
                SpaceMessageStrip(doc: doc)
                if let p = doc.scopeProblem {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(p).font(.callout).lineLimit(2)
                        Spacer()
                        Button(L("Rescan")) { doc.scan(doc.roots) }.disabled(doc.roots.contains { !FileManager.default.fileExists(atPath: $0) })
                    }.padding(.horizontal, 10).padding(.vertical, 6).background(Color.orange.opacity(0.12))
                    Divider()
                }
                GeometryReader { g in
                    HStack(spacing: 0) {
                        // In a narrow window the info panel takes the map's place, so nothing is squeezed out of reach.
                        if doc.showInfo && g.size.width < 960 { SpaceTreeList(doc: doc) } else { SpaceMainArea(doc: doc) }
                        if doc.showInfo { Divider(); SpaceInfoPanel(doc: doc).frame(width: g.size.width < 960 ? min(300, g.size.width * 0.45) : 300).background(Color(nsColor: .windowBackgroundColor)) }
                    }
                }
                if !doc.collector.isEmpty { Divider(); SpaceCollector(doc: doc) }
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .sheet(item: $doc.lists) { p in SpaceListsView(doc: doc, page: p) }
        .background { SpaceKeyCommands(doc: doc) }
    }
}

/// Lists over the scan: the largest files, space by file type, and finding a folder by name.
struct SpaceListsView: View {
    enum Page: String, Identifiable, CaseIterable { case largest, types, find
        var id: String { rawValue }
        var title: String { switch self { case .largest: return L("Largest Files"); case .types: return L("File Types"); case .find: return L("Find Folder") } }
    }
    @ObservedObject var doc: SpaceDocument
    @State var page: Page
    @State private var text = ""
    @State private var picked: Int32?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $page) { ForEach(Page.allCases) { Text($0.title).tag($0) } }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                if page == .find { TextField(L("Folder name"), text: $text).textFieldStyle(.roundedBorder).frame(maxWidth: 220) }
            }.padding(10)
            Divider()
            if let t = doc.shown { list(t) } else { Spacer() }
            Divider()
            HStack {
                Text(footer).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if page == .types { Button(L("Export CSV…")) { if let u = System.chooseSaveURL(name: L("File Types") + ".csv", type: .commaSeparatedText) { doc.exportTypes(to: u) } } }
                else {
                    Button(L("Show in Finder")) { if let n = picked { doc.reveal(n) } }.disabled(picked == nil)
                    Button(L("Show in Tree")) { if let n = picked { doc.reveal(inTree: n); doc.lists = nil } }.disabled(picked == nil)
                    if page == .largest { Button(L("Add to Collector")) { if let n = picked { doc.addToCollector([n]) } }.disabled(picked == nil || picked.map { doc.refusal($0) != nil } ?? true) }
                }
                Button(L("Done")) { doc.lists = nil }.keyboardShortcut(.defaultAction)
            }.padding(10)
        }
        .frame(minWidth: 560, idealWidth: 720, minHeight: 360, idealHeight: 520)
        .onChange(of: page) { _, _ in picked = nil }
    }

    var footer: String {
        guard let t = doc.shown else { return "" }
        let scope = doc.focus == 0 ? doc.title : t.name(doc.focus)
        switch page {
        case .largest:
            let limit = doc.settings.largestLimit
            let total = Int(t.files[Int(doc.focus)])
            let shown = limit > 0 ? min(limit, total) : total
            return (limit > 0 ? Lf(L("Up to %d files in %@, largest first."), limit, scope) : Lf(L("Every file in %@, largest first."), scope))
                + " " + Lf(L("%d of %d files shown."), shown, total)
        case .types: return Lf(L("Space by file type in %@."), scope)
        case .find: return L("Folders whose name contains the text, not case sensitive.")
        }
    }

    @ViewBuilder func list(_ t: SpaceTree) -> some View {
        switch page {
        case .largest:
            let items = SpaceStats.largest(t, root: doc.focus, measure: doc.measure, limit: doc.settings.largestLimit)
            nodeList(t, items, showPath: true, largest: true)
        case .types:
            let rows = SpaceStats.types(t, root: doc.focus)
            let total = max(1, t.allocated[Int(doc.focus)])
            List(Array(rows.enumerated()), id: \.offset) { _, r in
                HStack {
                    Text(r.ext.isEmpty ? L("(no extension)") : "." + r.ext).frame(minWidth: 90, alignment: .leading)
                    Text(r.kind.title).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Text(r.files == 1 ? L("1 file") : Lf(L("%d files"), r.files)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                    Text(String(format: "%.1f %%", Double(r.allocated) * 100 / Double(total))).monospacedDigit().frame(width: 64, alignment: .trailing)
                    Text(doc.size(r.allocated)).monospacedDigit().frame(width: 90, alignment: .trailing)
                }
            }
        case .find:
            let items = text.trimmingCharacters(in: .whitespaces).isEmpty ? [] : SpaceOutline.findFolders(t, root: doc.focus, named: text)
            nodeList(t, items, showPath: true)
                .overlay { if items.isEmpty { Text(text.isEmpty ? L("Type part of a folder name.") : L("No folder has that name.")).foregroundStyle(.secondary) } }
        }
    }

    func nodeList(_ t: SpaceTree, _ items: [Int32], showPath: Bool, largest: Bool = false) -> some View {
        // Largest files also show flags, the share of the disk, the date and copies with the same name and size.
        let dups = largest ? doc.quickDups(mode: doc.settings.quickDuplicates == .off ? .nameSize : doc.settings.quickDuplicates) : QuickDupIndex()
        let whole = max(1, t.volume?.total ?? t.allocated[0])
        return List(selection: $picked) {
            ForEach(items, id: \.self) { n in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(t.name(n)).lineLimit(1)
                        if showPath { Text(t.path(t.parent[Int(n)] >= 0 ? t.parent[Int(n)] : n)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    }.layoutPriority(1)
                    Spacer(minLength: 8)
                    if largest {
                        let flags = SpaceExport.flagText(t.flags(n))
                        if !flags.isEmpty { Text(flags).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 110) }
                        let c = dups.copies(n)
                        Text(c > 1 ? Lf(L("%d copies · %@"), c, doc.size(dups.wasted(t, n))) : "").font(.caption).foregroundStyle(.orange).frame(width: 110, alignment: .trailing)
                        Text(t.date(t.modified[Int(n)]).map { $0.formatted(date: .numeric, time: .omitted) } ?? "").font(.caption).foregroundStyle(.secondary).frame(width: 76, alignment: .trailing)
                        Text(String(format: "%.2f %%", Double(t.allocated[Int(n)]) * 100 / Double(whole))).font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 56, alignment: .trailing)
                    }
                    Text(doc.size(t.value(n, doc.measure))).monospacedDigit().fixedSize()
                }.tag(n)
            }
        }
    }
}

// MARK: Start screen

struct SpaceStartView: View {
    @ObservedObject var doc: SpaceDocument
    @ObservedObject var tool: DiskTool
    @StateObject private var feed = VolumeFeed()
    @StateObject private var option = OptionKeyWatch()
    @State private var typed = ""
    var body: some View {
        let volumes = feed.volumes
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(L("What takes up space?")).font(.title2.bold())
                    Spacer()
                    Button(L("Choose Folder…")) { if let u = System.chooseFolder(title: L("Choose a folder to scan")) { doc.scan([u.path]) } }
                    Button(L("Open Saved Scan…")) {
                        if let u = System.chooseFiles(title: L("Open a saved scan or CSV export"), types: [UTType(filenameExtension: SpaceArchive.fileExtension) ?? .data, .commaSeparatedText], folders: false).first { doc.load(u) }
                    }
                }
                HStack(spacing: 8) {
                    TextField(L("Type a path, such as ~/Downloads"), text: $typed).textFieldStyle(.roundedBorder).onSubmit { scanTyped() }
                    Picker(L("Filter"), selection: Binding(get: { doc.filterID ?? "" }, set: { doc.filterID = $0.isEmpty ? nil : $0 })) {
                        Text(L("No filter")).tag("")
                        ForEach(tool.settings.space.filters.all, id: \.id) { f in Text(f.name).tag(f.id) }
                    }.frame(width: 260).help(L("Filter for this scan: folders it leaves out by name or path aren't even read"))
                    Button(L("Scan")) { scanTyped() }.disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if case .failed(let m) = doc.phase { Text(m).foregroundStyle(.red) }
                Card(L("Disks"), symbol: "internaldrive") {
                    VStack(spacing: 10) {
                        ForEach(volumes) { v in VolumeRow(volume: v, style: tool.settings.space.sizeStyle, purgeableAsUsed: option.down, doc: doc, tool: tool) { doc.scan([v.path]) } }
                        if volumes.isEmpty { Text(L("No disks found.")).foregroundStyle(.secondary) }
                    }
                }
                Card(L("Shortcuts"), symbol: "folder") {
                    WrapRow {
                        Button(L("Home Folder")) { doc.scan([NSHomeDirectory()]) }
                        Button(L("Applications")) { doc.scan(["/Applications"]) }
                        Button(L("Downloads")) { doc.scan([NSHomeDirectory() + "/Downloads"]) }
                        Button(L("Library")) { doc.scan([NSHomeDirectory() + "/Library"]) }
                        if tool.searchTool != nil {
                            Button(L("Instant Sizes from File Search…")) {
                                if let u = System.chooseFolder(title: L("Choose an indexed folder")), let index = tool.searchIndex {
                                    if let why = doc.loadFromIndex(u.path, index: index) { doc.message = why; doc.setFailed(why) }
                                }
                            }.help(L("Folder sizes at once from File Search's index, without scanning"))
                        }
                    }
                }
                if !tool.state.recentScans.isEmpty {
                    Card(L("Recent"), symbol: "clock") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(tool.state.recentScans.prefix(8), id: \.self) { r in
                                HStack {
                                    Button { tool.state.toggleStar(r); tool.saveState() } label: { Image(systemName: tool.state.starred.contains(r) ? "star.fill" : "star") }.buttonStyle(.borderless)
                                        .accessibilityLabel(L("Star"))
                                    Text(r.replacingOccurrences(of: "\n", with: " + ")).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Button(L("Scan")) {
                                        if r.hasSuffix("." + SpaceArchive.fileExtension) { doc.load(URL(fileURLWithPath: r)) } else { doc.scan(r.components(separatedBy: "\n")) }
                                    }
                                }
                            }
                        }
                    }
                }
                Text(L("Scans read names and sizes only. Nothing is changed until you choose to move something to the Trash.")).font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
        // Disks and folders dropped on the start screen are scanned together as one result.
        .dropDestination(for: URL.self) { urls, _ in
            let paths = urls.filter(\.isFileURL).map(\.path)
            if !paths.isEmpty { doc.scan(paths) }
            return !paths.isEmpty
        }
        .onAppear { feed.start() }
        .onDisappear { feed.stop() }
    }

    func scanTyped() {
        guard let p = SpaceTyped.path(typed, home: NSHomeDirectory()) else { doc.message = L("Type a full path, starting with / or ~."); doc.setFailed(doc.message); return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { doc.setFailed(Lf(L("No folder at %@."), p)); return }
        doc.scan([p])
    }
}

struct VolumeRow: View {
    let volume: SpaceVolume
    let style: SizeStyle
    var purgeableAsUsed = false
    var doc: SpaceDocument?
    var tool: DiskTool?
    let scan: () -> Void
    var body: some View {
        let f = volume.figures
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { info(f); Spacer(minLength: 8); bar(f).frame(width: 220); Button(L("Scan"), action: scan); diskMenu }
            VStack(alignment: .leading, spacing: 6) { info(f); HStack { bar(f); Button(L("Scan"), action: scan); diskMenu } }
        }
        .contextMenu { diskMenuItems }
    }

    var diskMenu: some View {
        Menu { diskMenuItems } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L("Disk actions"))
    }

    @ViewBuilder var diskMenuItems: some View {
        let u = URL(fileURLWithPath: volume.path)
        Button(L("Scan")) { scan() }
        if let doc, let tool {
            Button(L("Scan as Administrator…")) { doc.prepareRoots([volume.path]); tool.scanAsAdmin(doc) }.disabled(doc.isScanning)
            Button(L("Scan in a New Window")) { tool.openSpace([volume.path], newWindow: true) }
        }
        Divider()
        Button(L("Show in Finder")) { System.reveal(u) }
        Button(L("Get Info")) { System.getInfo(u) }
        Button(L("Open in Terminal")) { System.openTerminal(at: u) }
        Button(L("Open Disk Utility")) { System.openDiskUtility() }
        Button(L("Copy Path")) { System.copy(volume.path) }
        if !volume.kinds.contains(.startup) {
            Divider()
            Button(L("Eject")) { System.eject(volume.path) }
        }
    }
    func info(_ f: VolumeFigures) -> some View {
        HStack(spacing: 10) {
            Image(systemName: volume.isNetwork ? "network" : volume.kinds.contains(.usb) ? "externaldrive" : "internaldrive").font(.title2).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(volume.name).font(.headline)
                Text(volume.kinds.map(\.title).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    func bar(_ f: VolumeFigures) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // Like Finder, purgeable space counts as free; holding ⌥ shows it as used.
            ProgressView(value: f.total > 0 ? Double(purgeableAsUsed ? f.used : f.usedFinder) / Double(f.total) : 0).tint(f.isNearlyFull() ? .red : .accentColor)
            // One line when it fits, else the purgeable part on a line of its own (run 2: "purgeabl…" was cut).
            let (main, extra) = freeSpaceText(f)
            ViewThatFits(in: .horizontal) {
                Text(main + " " + extra).lineLimit(1)
                VStack(alignment: .leading, spacing: 0) {
                    Text(main).fixedSize(horizontal: false, vertical: true)
                    Text(extra).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            .help(L("Hold ⌥ to count purgeable space as used"))
        }
    }

    /// The free-space line in two parts: what is free, then the purgeable space.
    func freeSpaceText(_ f: VolumeFigures) -> (String, String) {
        let total = SizeText.format(f.total, style: style), purgeable = SizeText.format(f.purgeable, style: style)
        return purgeableAsUsed
            ? (Lf(L("%@ truly free of %@"), SizeText.format(f.free, style: style), total), Lf(L("(%@ purgeable counted as used)"), purgeable))
            : (Lf(L("%@ available of %@"), SizeText.format(f.availableImportant, style: style), total), Lf(L("(%@ purgeable)"), purgeable))
    }
}

// MARK: Toolbar, progress and messages

struct SpaceToolbar: View {
    @ObservedObject var doc: SpaceDocument
    @ObservedObject var tool: DiskTool
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { leading; Spacer(minLength: 4); trailing(wide: true) }
            HStack(spacing: 8) { leading; Spacer(minLength: 4); trailing(wide: false) }
            HStack(spacing: 8) { leading; Spacer(minLength: 4); trailing(wide: false, compact: true) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    var leading: some View {
        HStack(spacing: 6) {
            if doc.isToolbarShown(SpaceToolbarItem.history.rawValue) {
                Button { doc.goBack() } label: { Image(systemName: "chevron.left") }.disabled(!doc.history.canGoBack).help(L("Back (⌘[)")).accessibilityLabel(L("Back"))
                Button { doc.goForward() } label: { Image(systemName: "chevron.right") }.disabled(!doc.history.canGoForward).help(L("Forward (⌘])")).accessibilityLabel(L("Forward"))
            }
            Button { doc.phase == .done || doc.tree != nil ? doc.zoomOut() : () } label: { Image(systemName: "chevron.up") }
                .disabled(doc.focus == 0).help(L("Up one level")).accessibilityLabel(L("Up one level"))
            Text(focusTitle).font(.headline).lineLimit(1).truncationMode(.middle).frame(minWidth: 80, maxWidth: 260, alignment: .leading)
            if let t = doc.shown { Text(doc.size(t.value(doc.focus, doc.measure))).monospacedDigit().foregroundStyle(.secondary) }
            if let m = doc.maskName { Label(m, systemImage: "theatermasks").font(.caption).foregroundStyle(.secondary).lineLimit(1).help(L("Mask: these items keep their space on the map but aren't drawn")) }
            if doc.twin != nil { Image(systemName: "link").foregroundStyle(.secondary).help(L("Twin view: moves together with its other window")) }
        }
    }

    var focusTitle: String {
        guard let t = doc.shown else { return doc.title }
        return doc.focus == 0 ? doc.title : t.name(doc.focus)
    }

    @ViewBuilder func trailing(wide: Bool, compact: Bool = false) -> some View {
        let s = tool.settings.space
        Picker("", selection: Binding(get: { doc.filterID ?? "" }, set: { doc.filterID = $0.isEmpty ? nil : $0 })) {
            Text(L("No filter")).tag("")
            ForEach(s.filters.all, id: \.id) { f in Text(f.name).tag(f.id) }
        }.labelsHidden().frame(width: wide ? 170 : compact ? 110 : 120).help(L("Filter"))
        let style = Binding(get: { s.map.style }, set: { v in tool.update { $0.space.map.style = v } })
        if !doc.isToolbarShown(SpaceToolbarItem.styles.rawValue) {
            EmptyView()
        } else if compact {
            // Narrow windows: the map style becomes a pop-up menu instead of three segments.
            Picker("", selection: style) {
                ForEach(MapOptions.Style.allCases, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden().frame(width: 110).help(L("Map style"))
        } else {
            Picker("", selection: style) {
                ForEach(MapOptions.Style.allCases, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
        }
        if wide && doc.isToolbarShown(SpaceToolbarItem.highlight.rawValue) {
            TextField(L("Highlight"), text: $doc.mapSearch).textFieldStyle(.roundedBorder).frame(width: 120)
        }
        if doc.isToolbarShown(SpaceToolbarItem.quickLook.rawValue) {
            Button { if let n = doc.selection { doc.quickLook([n]) } } label: { Image(systemName: "eye") }.disabled(doc.selection == nil)
                .help(L("Quick Look (Space)")).accessibilityLabel(L("Quick Look"))
        }
        Menu {
            Button(L("Rescan")) { doc.scan(doc.roots) }.disabled(doc.roots.isEmpty || doc.isScanning)
            Button(L("Scan as Administrator…")) { tool.scanAsAdmin(doc) }.disabled(doc.roots.isEmpty || doc.isScanning)
            Divider()
            Button(L("Largest Files…")) { doc.lists = .largest }
            Button(L("File Types…")) { doc.lists = .types }
            Button(L("Find Folder…")) { doc.lists = .find }
            Menu(L("Expand")) {
                ForEach(1...6, id: \.self) { n in Button(Lf(L("To Level %d"), n)) { doc.expandAll(level: n) } }
                Button(L("Collapse All")) { doc.expanded = [0]; doc.expandedGroups = [] }
            }
            Menu(L("Go")) {
                Button(L("Back")) { doc.goBack() }.disabled(!doc.history.canGoBack)
                Button(L("Forward")) { doc.goForward() }.disabled(!doc.history.canGoForward)
                Button(L("Enclosing Folder")) { doc.zoomOut() }.disabled(doc.focus == 0)
                Divider()
                Button(L("Select Enclosing Folder")) { doc.selectParent() }.disabled(doc.selection == nil || doc.selection == 0)
                Button(L("Select Previous Child")) { doc.selectChild() }.disabled(doc.selection == nil)
            }
            Menu(L("This Folder")) {
                Button(L("Collect All Items Here")) { doc.collectAll() }
                Button(L("Clear Collector")) { doc.collector = [] }.disabled(doc.collector.isEmpty)
                Divider()
                Button(L("Show in Finder")) { if let t = doc.shown { System.reveal(URL(fileURLWithPath: t.path(doc.focus))) } }
                Button(L("Open in Terminal")) { if let t = doc.shown { System.openTerminal(at: URL(fileURLWithPath: t.path(doc.focus))) } }
                Button(L("Open Disk Utility")) { System.openDiskUtility() }
                Button(L("Enter Full Screen")) { System.toggleFullScreen(NSApp.keyWindow) }
            }
            if s.quickDuplicates != .off {
                Toggle(L("Only Files with Copies"), isOn: Binding(get: { s.quickDupesOnly }, set: { v in tool.update { $0.space.quickDupesOnly = v } }))
            }
            Picker(L("Sort"), selection: $doc.sort) { ForEach(SpaceSort.allCases, id: \.self) { Text($0.title).tag($0) } }
            Divider()
            Button(L("Export CSV…")) { if let u = System.chooseSaveURL(name: doc.title + ".csv", type: .commaSeparatedText) { doc.exportText(to: u, options: s.export) } }
            Button(L("Export Picture…")) { if let u = System.chooseSaveURL(name: doc.title + ".png", type: .png) { doc.exportPicture(to: u, width: s.imageWidth, height: s.imageHeight) } }
            Button(L("Save Scan…")) { if let u = System.chooseSaveURL(name: doc.title + "." + SpaceArchive.fileExtension, type: UTType(filenameExtension: SpaceArchive.fileExtension)) { doc.save(to: u) } }
            Button(L("Save PDF Report…")) { if let u = System.chooseSaveURL(name: doc.title + ".pdf", type: .pdf) { doc.saveReport(to: u) } }
            Button(L("Print…")) { doc.printReport() }
            Divider()
            Menu(L("Mask")) {
                Button((doc.maskID == nil ? "✓ " : "") + L("No Mask")) { doc.maskID = nil }
                ForEach(s.filters.all, id: \.id) { f in Button((doc.maskID == f.id ? "✓ " : "") + f.name) { doc.maskID = f.id } }
            }
            Button(L("Use Mask as Filter")) { doc.useMaskAsFilter() }.disabled(doc.maskID == nil)
            Button(L("Edit Filters…")) { tool.openFilterEditor(selecting: doc.filterID) }
            Menu(L("Toolbar")) {
                ForEach(SpaceToolbarItem.allCases, id: \.self) { item in
                    Toggle(item.title, isOn: Binding(get: { doc.isToolbarShown(item.rawValue) }, set: { on in
                        tool.update { st in st.space.toolbarHidden.removeAll { $0 == item.rawValue }; if !on { st.space.toolbarHidden.append(item.rawValue) } }
                    }))
                }
                Button(L("Show All")) { tool.update { $0.space.toolbarHidden = [] } }
            }
            Divider()
            Button(L("New Scan Window")) { tool.openSpace(newWindow: true) }
            Button(L("New View of This Scan")) { tool.openView(of: doc, twin: false) }.disabled(doc.tree == nil)
            Button(L("New Twin View (Moves Together)")) { tool.openView(of: doc, twin: true) }.disabled(doc.tree == nil)
        } label: { Image(systemName: "ellipsis.circle") }.frame(width: 44).accessibilityLabel(L("More"))
        Toggle(isOn: $doc.showInfo) { Image(systemName: "info.circle") }.toggleStyle(.button).help(L("Info and hidden space")).accessibilityLabel(L("Info"))
    }
}

struct SpaceProgressStrip: View {
    @ObservedObject var doc: SpaceDocument
    var body: some View {
        let p = doc.progress
        HStack(spacing: 10) {
            if let f = p.fraction { ProgressView(value: f).frame(width: 140) } else { ProgressView().controlSize(.small) }
            Text(Lf(L("%d files · %d folders · %@"), p.files, p.folders, doc.size(p.bytes))).monospacedDigit()
            if p.paused { Label(L("Paused while the Mac is busy"), systemImage: "pause.circle").foregroundStyle(.orange) }
            if let left = ScanTimeText.left(p.secondsLeft()) { Text(left).font(.caption).monospacedDigit().foregroundStyle(.secondary).fixedSize() }
            Text(p.current).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button(L("Stop")) { doc.cancel() }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}

struct SpaceMessageStrip: View {
    @ObservedObject var doc: SpaceDocument
    var body: some View {
        if !doc.message.isEmpty || !doc.changedFolders.isEmpty {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text(doc.message.isEmpty ? Lf(L("%d folders changed since the scan."), doc.changedFolders.count) : doc.message)
                        .font(.callout).lineLimit(3).textSelection(.enabled)
                    Spacer()
                    if doc.canUndo { Button(L("Undo")) { doc.undoLast() } }
                    if !doc.changedFolders.isEmpty { Button(L("Refresh")) { doc.refreshChanged() } }
                    Button { doc.message = "" } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel(L("Dismiss"))
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                Divider()
            }
        }
    }
}

// MARK: Tree and map

struct SpaceMainArea: View {
    @ObservedObject var doc: SpaceDocument
    var body: some View {
        let panes = doc.settings.panes
        if panes == .tree { SpaceTreeList(doc: doc) }
        else if panes == .treeAndDetails {
            HSplitView { SpaceTreeList(doc: doc).frame(minWidth: 300, idealWidth: 440); SpaceContentsList(doc: doc).frame(minWidth: 240) }
        }
        else if doc.settings.mapPlace == .below {
            VSplitView { SpaceTreeList(doc: doc).frame(minHeight: 140); MapView(doc: doc, revision: doc.revision).frame(minHeight: 160) }
        } else {
            HSplitView { SpaceTreeList(doc: doc).frame(minWidth: 300, idealWidth: 440); MapView(doc: doc, revision: doc.revision).frame(minWidth: 240) }
        }
    }
}

/// The contents of the selected folder (or the folder in view), sortable by name or size.
struct SpaceContentsList: View {
    @ObservedObject var doc: SpaceDocument
    @State private var byName = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(folderTitle).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Picker("", selection: $byName) { Text(L("By Size")).tag(false); Text(L("By Name")).tag(true) }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }.padding(8)
            Divider()
            if let t = doc.shown {
                let items = SpaceOutline.ordered(t, t.children(folder), measure: doc.measure, sort: byName ? .name : .size, ascending: byName)
                List(items, id: \.self) { n in
                    HStack {
                        Image(systemName: t.isFolder(n) ? "folder" : "doc").foregroundStyle(.secondary)
                        Text(t.name(n)).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                        Spacer(minLength: 8)
                        Text(doc.size(t.value(n, doc.measure))).monospacedDigit().fixedSize()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { if t.isFolder(n) { doc.reveal(inTree: n) } else if doc.settings.openOnDoubleClick { doc.open(n) } }
                    .contextMenu { Button(L("Show in Finder")) { doc.reveal(n) }; Button(L("Show in Tree")) { doc.reveal(inTree: n) } }
                }
            }
        }
    }
    var folder: Int32 {
        guard let t = doc.shown else { return 0 }
        if let s = doc.selection, s < t.count { return t.isFolder(s) ? s : max(0, t.parent[Int(s)]) }
        return doc.focus
    }
    var folderTitle: String { guard let t = doc.shown else { return "" }; return folder == 0 ? doc.title : t.name(folder) }
}

struct SpaceTreeList: View {
    @ObservedObject var doc: SpaceDocument
    @State private var selection: Set<String> = []
    var body: some View {
        let rows = doc.rows()
        let t = doc.shown
        GeometryReader { geo in
            let mode = Self.columnMode(width: geo.size.width, columns: doc.settings.columns)
            VStack(spacing: 0) {
                SpaceColumnHeader(doc: doc, mode: mode)
                Divider()
                list(rows, t, mode: mode)
            }
        }
    }

    /// One choice for the header and every row, so columns line up: 0 = extra columns, share and size; 1 = share
    /// and size; 2 = size only. Names keep at least about 180 points.
    static func columnMode(width: CGFloat, columns: [SpaceColumn]) -> Int {
        let room = width - 90
        let extra = columns.reduce(0) { $0 + CGFloat($1.width) + 6 }
        if !columns.isEmpty && room >= 180 + extra + 210 { return 0 }
        return room >= 150 + 210 ? 1 : 2
    }

    @ViewBuilder func list(_ rows: [SpaceRow], _ t: SpaceTree?, mode: Int) -> some View {
        List(selection: Binding(get: { doc.selection.map { ["n\($0)"] } ?? [] }, set: { s in
            if let k = s.first, k.hasPrefix("n"), let n = Int32(k.dropFirst()) { doc.select(n) }
        })) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                if let t {
                    SpaceTreeRow(doc: doc, tree: t, row: row, mode: mode).tag(row.kind == .item ? "n\(row.node)" : "g\(row.node)-\(row.kind)")
                        .onDrag { row.kind == .item ? (doc.dragURL(row.node).flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider()) : NSItemProvider() }
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .onKeyPress(.space) { if let n = doc.selection { doc.quickLook([n]); return .handled }; return .ignored }
        .contextMenu(forSelectionType: String.self) { keys in
            let nodes = keys.compactMap { $0.hasPrefix("n") ? Int32($0.dropFirst()) : nil }
            if let t, !nodes.isEmpty {
                Button(L("Open")) { nodes.forEach { doc.open($0) } }
                Button(L("Quick Look")) { doc.quickLook(nodes) }
                Button(L("Show in Finder")) { nodes.forEach { doc.reveal($0) } }
                Button(L("Get Info")) { System.getInfo(URL(fileURLWithPath: t.path(nodes[0]))) }
                Button(L("Make Alias")) { doc.makeAlias(nodes[0]) }.disabled(nodes.count != 1)
                Button(L("Tags…")) { doc.editTags(nodes[0]) }.disabled(nodes.count != 1)
                Button(L("Compress")) { doc.compress(nodes) }
                Divider()
                Button(L("Zoom In")) { doc.zoom(into: nodes[0]) }.disabled(!t.isFolder(nodes[0]))
                Button(L("Rescan This Folder")) { doc.rescan(nodes[0]) }.disabled(!t.isFolder(nodes[0]) || doc.isScanning)
                Button(L("Copy Path")) { doc.copyPaths(nodes) }
                Button(L("Copy Sizes")) { doc.copySizes(nodes) }
                Divider()
                Button(L("Copy")) { doc.copyItems(nodes) }
                Button(L("Cut")) { doc.cutItems(nodes) }
                Button(L("Paste")) { doc.paste(into: nodes[0]) }.disabled(!doc.canPaste)
                Button(L("Rename…")) { doc.renameItem(nodes[0]) }.disabled(nodes.count != 1)
                Button(L("New Folder…")) { doc.newFolder(in: nodes[0]) }
                Divider()
                Button(L("Add to Collector")) { doc.addToCollector(nodes) }.disabled(nodes.contains { doc.refusal($0) != nil })
                Button(L("Move to Trash")) { doc.remove(nodes, permanently: false) }.disabled(nodes.contains { doc.refusal($0) != nil })
            }
        } primaryAction: { keys in
            if let k = keys.first, k.hasPrefix("n"), let n = Int32(k.dropFirst()), let t {
                if t.isFolder(n) { if doc.expanded.contains(n) { doc.expanded.remove(n) } else { doc.expanded.insert(n) } }
                else if doc.settings.openOnDoubleClick { doc.open(n) }
            }
        }
        .overlay { if rows.isEmpty && !doc.isScanning { Text(L("Nothing to show with this filter.")).foregroundStyle(.secondary) } }
    }
}

struct SpaceTreeRow: View {
    @ObservedObject var doc: SpaceDocument
    let tree: SpaceTree
    let row: SpaceRow
    var mode = 1
    var body: some View {
        let parentValue = row.kind == .item ? (tree.parent[Int(row.node)] >= 0 ? tree.value(tree.parent[Int(row.node)], doc.measure) : row.value) : tree.value(row.node, doc.measure)
        let fraction = parentValue > 0 ? Double(row.value) / Double(parentValue) : 0
        let f = row.kind == .item ? tree.flags(row.node) : []
        HStack(spacing: 6) {
            Color.clear.frame(width: CGFloat(row.depth) * 14, height: 1)
            if row.kind == .item && tree.isFolder(row.node) && !(doc.settings.packagesAsFiles && f.contains(.package)) {
                Button { if doc.expanded.contains(row.node) { doc.expanded.remove(row.node) } else { doc.expanded.insert(row.node) } } label: {
                    Image(systemName: doc.expanded.contains(row.node) ? "chevron.down" : "chevron.right").font(.caption).frame(width: 12)
                }.buttonStyle(.borderless).accessibilityLabel(doc.expanded.contains(row.node) ? L("Collapse") : L("Expand"))
            } else if row.kind != .item {
                Button { if doc.expandedGroups.contains(groupKey) { doc.expandedGroups.remove(groupKey) } else { doc.expandedGroups.insert(groupKey) } } label: {
                    Image(systemName: "ellipsis").font(.caption).frame(width: 12)
                }.buttonStyle(.borderless).accessibilityLabel(L("Show the items"))
            } else { Color.clear.frame(width: 12, height: 1) }
            Image(systemName: icon(f)).foregroundStyle(f.contains(.unreadable) ? .orange : .secondary).frame(width: 16)
            Text(title).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                .fontWeight(doc.settings.boldLarge && fraction > 0.25 ? .semibold : .regular)
                .foregroundStyle(f.contains(.missing) || f.contains(.unscanned) ? .secondary : .primary)
                .strikethrough(f.contains(.missing) || f.contains(.deleted))
            if f.contains(.missing) { Text(L("missing, rescan recommended")).font(.caption).foregroundStyle(.orange).lineLimit(1) }
            if f.contains(.changed) { Image(systemName: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.orange).help(L("Changed since the scan")) }
            if f.contains(.hardlinkSecondary) || f.contains(.cloneSecondary) { Image(systemName: "link").font(.caption).foregroundStyle(.secondary).help(L("Shares its space with another item: counted once")) }
            else if f.contains(.hardlink) || f.contains(.clone) { Image(systemName: "link.circle").font(.caption).foregroundStyle(.tertiary).help(L("Has other names or clones: its space is counted here")) }
            if row.kind == .item && doc.settings.quickDuplicates != .off, !tree.isFolder(row.node) {
                let others = doc.quickDups.others(row.node)
                if !others.isEmpty {
                    Menu {
                        ForEach(others, id: \.self) { o in Button(tree.path(o)) { doc.reveal(inTree: o) } }
                    } label: { Text("+\(others.count)").font(.caption.bold()) }
                    .menuStyle(.borderlessButton).fixedSize().foregroundStyle(.orange)
                    .help(Lf(L("%d other files with the same name and size (contents not compared)"), others.count))
                }
            }
            Spacer(minLength: 6)
            // Narrow trees drop the extra columns, then the bar and share, before names are cut short (the list
            // picks one choice for all rows and the header so the columns line up).
            HStack(spacing: 6) {
                if mode == 0 { extraColumns }
                if mode <= 1 {
                    if doc.settings.sizeBars { ProgressView(value: min(1, max(0, fraction))).frame(width: 60) }
                    Text(String(format: "%.1f %%", fraction * 100)).font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 50, alignment: .trailing)
                }
                Text(doc.size(row.value)).monospacedDigit().frame(width: 80, alignment: .trailing)
            }
            .fixedSize()
        }
        .help(tooltip)
    }

    /// The row's tooltip by the setting (only for cut-off names, details, or a preview of a folder's contents).
    var tooltip: String {
        guard row.kind == .item else { return title }
        return SpaceTooltip.text(tree, row.node, mode: doc.settings.tooltips, measure: doc.measure, style: doc.settings.sizeStyle, withTime: doc.settings.datesWithTime) ?? ""
    }

    /// The chosen extra columns (only for real items; group rows leave them blank).
    @ViewBuilder var extraColumns: some View {
        let cols = doc.settings.columns
        let st = row.kind == .item && cols.contains(where: \.needsStat) ? FileStat.read(tree.path(row.node)) : nil
        ForEach(cols, id: \.self) { c in
            Text(row.kind == .item ? SpaceColumns.value(c, tree: tree, node: row.node, measure: doc.measure, style: doc.settings.sizeStyle, unit: doc.settings.unit,
                                                        withTime: doc.settings.datesWithTime, stat: st) : "")
                .font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .frame(width: CGFloat(c.width), alignment: c == .path || c == .kind || c == .owner || c == .flags ? .leading : .trailing)
        }
    }

    var groupKey: Int32 { row.kind == .smallItems ? -row.node - 1 : row.node }
    var title: String {
        switch row.kind {
        case .item: return tree.name(row.node).isEmpty ? doc.title : tree.name(row.node)
        case .looseFiles: return Lf(L("[%d files]"), row.members.count)
        case .smallItems: return Lf(L("[%d smaller items]"), row.members.count)
        }
    }
    func icon(_ f: SpaceFlags) -> String {
        if row.kind != .item { return "square.stack" }
        if f.contains(.unreadable) { return "lock" }
        if f.contains(.symlink) { return "arrowshape.turn.up.right" }
        if f.contains(.cloud) { return "icloud" }
        if f.contains(.package) { return "shippingbox" }
        return f.contains(.folder) ? "folder" : "doc"
    }
}

// MARK: Info and hidden space

struct SpaceInfoPanel: View {
    @ObservedObject var doc: SpaceDocument
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let t = doc.shown {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("This scan")).font(.headline)
                        Text(DiskCLI.summary(t, style: doc.settings.sizeStyle)).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if t.cancelled { Text(L("Incomplete: the scan was stopped.")).font(.callout).foregroundStyle(.orange) }
                        if t.freedSince > 0 { Text(Lf(L("Freed since the scan: %@"), doc.size(t.freedSince))).font(.callout) }
                        if doc.isDiskImage { Text(SpaceScope.diskImageNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                    if let s = doc.selection, s < t.count {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("Selected")).font(.headline)
                            Text(t.path(s)).font(.callout).textSelection(.enabled).lineLimit(4)
                            Text(Lf(L("%@ on disk · %@ in files"), doc.size(t.allocated[Int(s)]), doc.size(t.logical[Int(s)]))).font(.callout)
                            Text(Lf(L("%@ bytes exactly"), t.logical[Int(s)].formatted())).font(.caption).monospacedDigit()
                                .foregroundStyle(t.flags(s).contains(.hardlinkSecondary) ? .tertiary : .secondary)
                            if !t.isFolder(s) { Text(FileKind.of(name: t.name(s)).title).font(.caption).foregroundStyle(.secondary) }
                            ForEach(doc.dates(s), id: \.0) { d in
                                HStack { Text(d.0).font(.caption).foregroundStyle(.secondary); Spacer(); Text(d.1).font(.caption) }
                            }
                            if t.isFolder(s) { Text(Lf(L("%d files · %d folders"), Int(t.files[Int(s)]), Int(t.folders[Int(s)]))).font(.callout) }
                            let flags = SpaceExport.flagText(t.flags(s))
                            if !flags.isEmpty { Text(flags).font(.caption).foregroundStyle(.secondary) }
                            if let r = doc.refusal(s) { Text(r).font(.caption).foregroundStyle(.orange) }
                        }
                    }
                }
                if let h = doc.hidden, !h.parts.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Space the scan can't see")).font(.headline)
                        Text(L("What makes up the difference between the disk's used space and what the scan counted.")).font(.caption).foregroundStyle(.secondary)
                        ForEach(h.parts) { p in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack { Text(p.kind.title).font(.callout.bold()); Spacer(); Text(doc.size(p.bytes)).monospacedDigit() }
                                Text(p.reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                fixButton(p)
                            }
                        }
                    }
                }
                if let t = doc.shown, !t.unreadable.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Lf(L("Couldn't read (%d)"), t.unreadable.count)).font(.headline)
                        ForEach(t.unreadable.prefix(200), id: \.path) { p in
                            VStack(alignment: .leading, spacing: 0) { Text(p.path).font(.caption).lineLimit(2).textSelection(.enabled); Text(p.reason).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
                if let t = doc.shown {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L("By kind")).font(.headline)
                        ForEach(Array(SpaceStats.types(t, root: doc.focus).prefix(10).enumerated()), id: \.offset) { _, r in
                            HStack { Text(r.ext.isEmpty ? L("(no extension)") : "." + r.ext).font(.callout); Spacer(); Text(doc.size(r.allocated)).font(.callout).monospacedDigit() }
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder func fixButton(_ p: HiddenSpace.Part) -> some View {
        switch p.fix {
        case .rescanAsAdmin: Button(L("Scan as Administrator…")) { doc.tool.scanAsAdmin(doc) }.controlSize(.small)
        case .fullDiskAccess: Button(L("Open Full Disk Access Settings")) { System.open(.fullDiskAccess) }.controlSize(.small)
        case .deleteSnapshots: Button(L("Open Disk Utility")) { System.openDiskUtility() }.controlSize(.small)
        case .purge: Button(L("Upkeep Tasks…")) { doc.tool.openCleaner(); doc.tool.cleaner.page = .maintenance }.controlSize(.small)
        case .howToReveal, .none: EmptyView()
        }
    }
}

extension HiddenSpace.Part.Kind {
    var title: String {
        switch self {
        case .purgeable: return L("Purgeable")
        case .otherVolumes: return L("Other volumes on this disk")
        case .snapshots: return L("Local snapshots")
        case .restricted: return L("Folders the scan couldn't read")
        case .otherUsers: return L("Other users")
        case .stillHidden: return L("Still unexplained")
        }
    }
}

// MARK: The collector

struct SpaceCollector: View {
    @ObservedObject var doc: SpaceDocument
    @State private var countdown = 0
    @State private var timer: Timer?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Lf(L("Collector: %d items"), doc.collector.count)).font(.headline)
                Text(doc.freedText(doc.collector)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button(L("Clear")) { doc.collector = [] }
            }
            ScrollView(.horizontal) {
                HStack {
                    ForEach(doc.collector, id: \.self) { n in
                        HStack(spacing: 4) {
                            Text(doc.shown?.name(n) ?? "").lineLimit(1)
                            Button { doc.collector.removeAll { $0 == n } } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).accessibilityLabel(L("Remove"))
                        }.padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Color.secondary.opacity(0.15)))
                    }
                }
            }
            HStack {
                Spacer()
                Button(countdown > 0 ? Lf(L("Delete Immediately (%d)"), countdown) : L("Delete Immediately…")) { deleteNow() }
                    .disabled(countdown > 0)
                Button(L("Move All to Trash")) { doc.remove(doc.collector, permanently: false) }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(10)
        .onAppear { startCountdown() }
        .onDisappear { timer?.invalidate() }
    }

    /// Deleting outright is held back for five seconds after items are gathered, so it is never a reflex.
    func startCountdown() {
        countdown = System.selfTest ? 0 : 5
        timer?.invalidate()
        guard countdown > 0 else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            countdown -= 1
            if countdown <= 0 { t.invalidate() }
        }
    }
    func deleteNow() { doc.remove(doc.collector, permanently: true) }
}


/// Column heads over the folder tree; right-click chooses extra columns (Reset puts the default set back).
struct SpaceColumnHeader: View {
    @ObservedObject var doc: SpaceDocument
    var mode = 1
    var body: some View {
        let cols = doc.settings.columns
        HStack(spacing: 6) {
            Text(L("Name")).padding(.leading, 34)
            Spacer(minLength: 6)
            HStack(spacing: 6) {
                if mode == 0 {
                    ForEach(cols, id: \.self) { c in Text(c.title).lineLimit(1).frame(width: CGFloat(c.width), alignment: c == .path || c == .kind || c == .owner || c == .flags ? .leading : .trailing) }
                }
                if mode <= 1 { tail } else { Text(L("Size")).frame(width: 80, alignment: .trailing) }
            }
            .fixedSize()
        }
        .font(.caption.bold()).foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 4)
        .contentShape(Rectangle())
        .contextMenu {
            ForEach(SpaceColumn.allCases, id: \.self) { c in
                Button((cols.contains(c) ? "✓ " : "") + c.title) { doc.tool.update { s in if let i = s.space.columns.firstIndex(of: c) { s.space.columns.remove(at: i) } else { s.space.columns.append(c) } } }
            }
            Divider()
            Button((doc.settings.datesWithTime ? "✓ " : "") + L("Dates with Time")) { doc.tool.update { $0.space.datesWithTime.toggle() } }
            Button(L("Reset Columns")) { doc.tool.update { $0.space.columns = SpaceColumns.defaults } }
        }
        .help(L("Right-click to choose columns"))
    }

    var tail: some View {
        HStack(spacing: 6) {
            if doc.settings.sizeBars { Color.clear.frame(width: 60, height: 1) }
            Text(L("Share")).frame(width: 50, alignment: .trailing)
            Text(L("Size")).frame(width: 80, alignment: .trailing)
        }
    }
}
