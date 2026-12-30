import AppKit
import SwiftUI
import ToolboxCore

// File Search, round A: the Bookmarks menu with folders, the journal's Put Back, delete and statistics, and the
// property index gathered in the background.

// MARK: - Bookmarks menu

/// Search › Bookmarks: top-level bookmarks, then a submenu per bookmark folder (each with Open All), rebuilt each
/// time the menu opens.
final class BookmarksMenu: NSObject, NSMenuDelegate {
    weak var controller: AppController?
    init(_ c: AppController) { controller = c }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let c = controller, let tool = SearchMenus.tool(c) else { menu.removeAllItems(); return }
        BookmarksMenu.fill(menu, tool: tool, front: { SearchMenus.front(c) })
    }

    static func fill(_ menu: NSMenu, tool: SearchTool, front: @escaping () -> SearchWindowController?) {
        menu.removeAllItems()
        let tree = tool.library.bookmarkTree
        func item(_ b: SearchBookmark) -> NSMenuItem {
            if b.separator { return .separator() }
            return ClosureMenuItem(title: b.name, keyEquivalent: "") { [weak tool] in tool?.openBookmark(b, in: front()) }
        }
        for b in tree.top { menu.addItem(item(b)) }
        if !tree.top.isEmpty && !tree.folders.isEmpty { menu.addItem(.separator()) }
        for f in tree.folders {
            let holder = NSMenuItem(title: f.name, action: nil, keyEquivalent: "")
            holder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
            let sub = NSMenu(title: f.name)
            for b in f.items { sub.addItem(item(b)) }
            sub.addItem(.separator())
            let items = f.items
            sub.addItem(ClosureMenuItem(title: L("Open All in Tabs"), keyEquivalent: "") { [weak tool] in tool?.openAllBookmarks(items) })
            holder.submenu = sub
            menu.addItem(holder)
        }
        if tree.top.isEmpty && tree.folders.isEmpty {
            let none = NSMenuItem(title: L("No Bookmarks"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        } else {
            menu.addItem(.separator())
            let all = tool.library.bookmarks
            menu.addItem(ClosureMenuItem(title: L("Open All Bookmarks"), keyEquivalent: "") { [weak tool] in tool?.openAllBookmarks(all) })
        }
    }
}

extension SearchTool {
    /// Opens each bookmark in its own tab (asks first above the "open many" setting).
    func openAllBookmarks(_ list: [SearchBookmark]) {
        let items = list.filter { !$0.separator }
        guard !items.isEmpty else { return }
        let limit = settings.openManyThreshold
        if limit > 0 && items.count > limit {
            let a = System.ask("search.bookmarks.open-all", title: Lf(L("Open %d bookmarks?"), items.count),
                               text: L("Each opens in its own tab."), buttons: [L("Open"), L("Cancel")])
            if a != 0 { return }
        }
        System.record("open bookmarks \(items.count)")
        if System.selfTest { return }
        for b in items {
            let w = newWindow(SearchTabState(columns: settings.columns, sort: settings.sort, view: settings.view), asTab: true)
            openBookmark(b, in: w)
        }
    }

    /// Takes the journal entries' renames and moves back (asks first). Returns how many were put back.
    @discardableResult
    func putBack(_ entries: [ChangeJournal.Entry]) -> Int {
        let plans = entries.map { ($0, ChangeJournal.reversal($0, exists: { FileManager.default.fileExists(atPath: $0) })) }
        let ready = plans.compactMap { p -> (String, String)? in if case .ready(let a, let b) = p.1 { return (a, b) }; return nil }
        let skipped = plans.count - ready.count
        guard !ready.isEmpty else {
            tell(skipped == 1 ? Self.reversalProblem(plans.first!.1) : L("None of these changes can be put back."))
            return 0
        }
        let text = ready.count == 1
            ? Lf(L("“%@” goes back to “%@”."), (ready[0].0 as NSString).lastPathComponent, ready[0].1)
            : Lf(L("%d items go back to where they were."), ready.count)
        let a = System.ask("search.journal.put-back", title: ready.count == 1 ? L("Put this item back?") : L("Put these items back?"),
                           text: text + (skipped > 0 ? " " + Lf(L("%d other changes can't be put back."), skipped) : ""),
                           buttons: [L("Put Back"), L("Cancel")], style: .informational)
        guard a == 0 else { return 0 }
        var done = 0, failed: [String] = []
        for (from, to) in ready {
            do { try System.moveItem(URL(fileURLWithPath: from), to: URL(fileURLWithPath: to)); done += 1 } catch { failed.append(error.localizedDescription) }
        }
        if !failed.isEmpty { tell(failed.joined(separator: "\n")) }
        return done
    }

    static func reversalProblem(_ r: ChangeJournal.Reversal) -> String {
        switch r {
        case .notAMove: return L("Only renames and moves can be put back.")
        case .gone: return L("The item is no longer where the change put it.")
        case .occupied: return L("Something else now has the old name.")
        case .ready: return ""
        }
    }

    func deleteJournalEntries(_ ids: Set<Int>) {
        guard !ids.isEmpty else { return }
        let a = System.ask("search.journal.delete", title: ids.count == 1 ? L("Delete this entry from the journal?") : Lf(L("Delete %d entries from the journal?"), ids.count),
                           text: L("Only the journal changes; the files are not touched."), buttons: [L("Delete"), L("Cancel")])
        guard a == 0 else { return }
        removeJournalEntries(ids)
    }
}

// MARK: - Journal window

struct JournalView: View {
    @ObservedObject var tool: SearchTool
    @State private var filter = ""
    @State private var selection = Set<Int>()
    @State private var showStats: Bool

    init(tool: SearchTool, showStats: Bool = false) {
        self.tool = tool
        _showStats = State(initialValue: showStats)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(L("Filter by name or path"), text: $filter)
                Button(showStats ? L("Hide Statistics") : L("Statistics")) { showStats.toggle() }
                Button(L("Export…")) {
                    if let u = System.chooseSaveURL(name: L("Change Journal") + ".csv", type: .commaSeparatedText) { try? System.write(tool.journal.csv(), to: u) }
                }
            }
            if !tool.settings.journalOn { Text(L("The journal is off (Settings › File Search › Change journal).")).foregroundStyle(.secondary) }
            if showStats { JournalStatsView(stats: tool.journal.statistics()) }
            Table(tool.journal.filtered(filter).reversed(), selection: $selection) {
                TableColumn(L("Date")) { e in Text(e.date.formatted(date: .abbreviated, time: .standard)) }.width(min: 120, ideal: 150)
                TableColumn(L("Action")) { e in Text(e.action.title) }.width(min: 60, ideal: 80)
                TableColumn(L("Name")) { e in Text(e.name) }
                TableColumn(L("Path")) { e in Text((e.path as NSString).deletingLastPathComponent).foregroundStyle(.secondary) }
                TableColumn(L("New path")) { e in Text(e.newPath ?? "") }
            }
            .frame(minHeight: 100, idealHeight: 200, maxHeight: .infinity)
            .contextMenu(forSelectionType: Int.self) { ids in
                Button(L("Put Back")) { tool.putBack(entries(ids)) }.disabled(!canPutBack(ids))
                Button(L("Delete from Journal")) { tool.deleteJournalEntries(ids) }
            }
            HStack {
                Button(L("Put Back")) { tool.putBack(entries(selection)) }.disabled(!canPutBack(selection))
                    .help(L("Moves renamed or moved items back to their old name and place, also when another app made the change."))
                Button(L("Delete from Journal")) { tool.deleteJournalEntries(selection); selection = [] }.disabled(selection.isEmpty)
                Spacer()
                Text(Lf(L("%d changes"), tool.journal.entries.count)).font(.caption).foregroundStyle(.secondary)
            }
            Text(L("Changes noticed while the app runs. Renames and moves can be put back; created, changed and deleted items can't.")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(12)
    }

    func entries(_ ids: Set<Int>) -> [ChangeJournal.Entry] { tool.journal.entries.filter { ids.contains($0.id) } }
    func canPutBack(_ ids: Set<Int>) -> Bool { entries(ids).contains { $0.action == .renamed || $0.action == .moved } }
}

struct JournalStatsView: View {
    let stats: ChangeJournal.Statistics

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                ForEach([ChangeJournal.Action.created, .modified, .renamed, .moved, .deleted], id: \.self) { a in
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(stats.byAction[a] ?? 0)").font(.title3.monospacedDigit().bold())
                        Text(a.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if let first = stats.first, let last = stats.last {
                Text(Lf(L("%d changes from %@ to %@; %@ created."), stats.total, first.formatted(date: .abbreviated, time: .shortened),
                            last.formatted(date: .abbreviated, time: .shortened), ByteCountFormatter.string(fromByteCount: stats.bytesCreated, countStyle: .file)))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !stats.folders.isEmpty {
                Text(L("Busiest folders")).font(.caption.bold())
                ForEach(stats.folders, id: \.path) { f in
                    HStack { Text(f.path).lineLimit(1).truncationMode(.middle); Spacer(); Text("\(f.count)").monospacedDigit() }.font(.caption)
                }
            }
            if stats.days.count > 1 {
                let peak = max(1, stats.days.map(\.count).max() ?? 1)
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(stats.days.suffix(30), id: \.day) { d in
                        RoundedRectangle(cornerRadius: 1).fill(Color.accentColor.opacity(0.7))
                            .frame(width: 8, height: max(2, 30 * CGFloat(d.count) / CGFloat(peak)))
                            .help(Lf(L("%@: %d changes"), d.day.formatted(date: .abbreviated, time: .omitted), d.count))
                    }
                }.frame(height: 32, alignment: .bottom)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }
}

// MARK: - Property index

/// Reads the chosen properties (and text) of indexed files in the background, a few at a time at low priority,
/// and remembers them so searches and sorts on them are quick. Progress shows in the search windows' status bar.
final class PropertyGatherer: ObservableObject {
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var running = false
    @Published private(set) var paused = false
    @Published private(set) var lastFinished: Date?
    let store = PropertyStore()
    private weak var tool: SearchTool?
    private var generation = 0
    private var pending: [(String, Bool, Int64)] = []
    private var position = 0
    private let queue = DispatchQueue(label: "search.property-index", qos: .utility)
    private let lock = NSLock()

    init(tool: SearchTool) { self.tool = tool }

    var valuesURL: URL? { tool.map { $0.folder.appendingPathComponent("properties.json") } }
    var textURL: URL? { tool.map { $0.folder.appendingPathComponent("content.json") } }

    func load() {
        guard let tool, let v = valuesURL else { return }
        let s = tool.settings.propertyIndex
        store.contentLimit = s.contentLimitMB * 1_000_000
        if s.on { store.load(values: v, text: s.content ? textURL : nil) }
        tool.properties.store = s.on ? store : nil
    }

    func save() {
        guard let tool, tool.settings.propertyIndex.on, store.changed, let v = valuesURL, let t = textURL else { return }
        try? FileManager.default.createDirectory(at: tool.folder, withIntermediateDirectories: true)
        try? store.save(values: v, text: t)
    }

    func settingsChanged(from old: PropertyIndexSettings, to new: PropertyIndexSettings) {
        guard let tool else { return }
        store.contentLimit = new.contentLimitMB * 1_000_000
        if !new.on {
            stop()
            tool.properties.store = nil
            store.clear()
            if let v = valuesURL { try? FileManager.default.removeItem(at: v) }
            if let t = textURL { try? FileManager.default.removeItem(at: t) }
            return
        }
        tool.properties.store = store
        if old.on != new.on || old.properties != new.properties || old.includeFolders != new.includeFolders || old.excludeFolders != new.excludeFolders
            || old.content != new.content || old.maxFileSize != new.maxFileSize || old.contentMaxFileSize != new.contentMaxFileSize {
            start()
        }
    }

    /// One pass over the index: files (and apps) the settings want whose remembered values are missing or old.
    func start() {
        guard let tool, tool.settings.propertyIndex.on else { return }
        let s = tool.settings.propertyIndex
        let idx = tool.index
        var list: [(String, Bool, Int64)] = []
        idx.read {
            var i: UInt32 = 0
            while Int(i) < idx.count {
                defer { i += 1 }
                guard idx.isLive(i), !idx.flagSet(i).contains(.root) else { continue }
                let folder = idx.isFolder(i)
                let p = idx.path(i)
                let size = Int64(idx.sizeOf(i))
                if s.wants(p, isFolder: folder, size: size) || s.wantsContent(p, isFolder: folder, size: size) { list.append((p, folder, size)) }
            }
        }
        generation += 1
        let gen = generation
        lock.lock(); pending = list; position = 0; lock.unlock()
        done = 0; total = list.count; running = true; paused = false
        tool.windows.forEach { $0.statusChanged() }
        let keep = Set(list.map(\.0))
        store.prune(keep: { keep.contains($0) }, properties: Set(s.properties), content: s.content)
        queue.async { [weak self] in self?.work(gen, s) }
    }

    func stop() { generation += 1; running = false; paused = false; tool?.windows.forEach { $0.statusChanged() } }

    func setPaused(_ p: Bool) {
        guard running, p != paused, let tool else { return }
        paused = p
        if !p { let gen = generation; let s = tool.settings.propertyIndex; queue.async { [weak self] in self?.work(gen, s) } }
        tool.windows.forEach { $0.statusChanged() }
    }


    private func work(_ gen: Int, _ s: PropertyIndexSettings) {
        let reader = PropertyReader()
        var count = 0
        while true {
            lock.lock()
            guard position < pending.count else { lock.unlock(); break }
            let (path, folder, size) = pending[position]
            position += 1
            lock.unlock()
            if count % 25 == 0 {
                var stopNow = false
                DispatchQueue.main.sync { stopNow = gen != self.generation || self.paused }
                if stopNow { return }
                let n = position
                DispatchQueue.main.async { [weak self] in
                    guard let self, gen == self.generation else { return }
                    self.done = n; self.tool?.windows.forEach { $0.statusChanged() }
                }
            }
            count += 1
            guard let e = DirectoryReader.entry(path) else { continue }
            let mod = Double(e.modified)
            let props = s.wants(path, isFolder: folder, size: size) ? s.properties : []
            let content = s.wantsContent(path, isFolder: folder, size: e.size) && !store.isContentFull
            if store.isCurrent(path, size: e.size, modified: mod, properties: props, content: content) { continue }
            if s.skipCloud && !folder && CloudPlaceholder.isDataless(path) { continue }
            let r = reader.gather(path, isFolder: folder, properties: props, content: content)
            if !props.isEmpty { store.remember(path, size: e.size, modified: mod, values: r.values) }
            if content { store.rememberText(path, size: e.size, modified: mod, text: r.text ?? "") }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, gen == self.generation else { return }
            self.done = self.total; self.running = false; self.lastFinished = Date()
            self.save()
            self.tool?.windows.forEach { $0.statusChanged() }
        }
    }

    /// The status bar's words while gathering.
    var line: String? {
        guard running else { return nil }
        return paused ? Lf(L("Property index paused (%d of %d)"), done, total)
            : Lf(L("Indexing properties %d of %d"), done, total)
    }
}

struct PropertyIndexCard: View {
    @ObservedObject var tool: SearchTool
    @ObservedObject var gatherer: PropertyGatherer

    func p<T>(_ kp: WritableKeyPath<PropertyIndexSettings, T>) -> Binding<T> {
        Binding(get: { tool.settings.propertyIndex[keyPath: kp] }, set: { v in tool.update { $0.propertyIndex[keyPath: kp] = v } })
    }
    func note(_ t: String) -> some View { Text(t).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    var s: PropertyIndexSettings { tool.settings.propertyIndex }

    var body: some View {
        Card(L("Index properties and file text"), symbol: "tablecells") {
            Toggle(L("Remember slow properties so searching and sorting by them is quick"), isOn: p(\.on))
            note(L("Chosen properties are read once in the background, a few files at a time, and read again only when a file changes. Everything else is still read when a search asks for it."))
            if s.on {
                propertyList
                folderList(L("Only in these folders (none = everything indexed)"), \.includeFolders)
                folderList(L("Never in these folders"), \.excludeFolders)
                Stepper(Lf(L("Skip files larger than %@"), ByteCountFormatter.string(fromByteCount: s.maxFileSize, countStyle: .file)),
                        value: Binding(get: { Int(s.maxFileSize / 1_000_000) }, set: { v in tool.update { $0.propertyIndex.maxFileSize = Int64(v) * 1_000_000 } }),
                        in: 1...100_000, step: 50)
                Toggle(L("Skip cloud files that aren't downloaded (reading them would download them)"), isOn: p(\.skipCloud))
                Divider()
                Toggle(L("Remember file text too, so content: searches are instant"), isOn: p(\.content))
                if s.content {
                    Stepper(Lf(L("Read text of files up to %@"), ByteCountFormatter.string(fromByteCount: s.contentMaxFileSize, countStyle: .file)),
                            value: Binding(get: { Int(s.contentMaxFileSize / 1000) }, set: { v in tool.update { $0.propertyIndex.contentMaxFileSize = Int64(v) * 1000 } }),
                            in: 50...64_000, step: 250)
                    Stepper(Lf(L("Keep at most %d MB of text"), s.contentLimitMB), value: p(\.contentLimitMB), in: 10...4000, step: 50)
                    note(Lf(L("%d files' text kept (%@). PDF and Office documents are read too; other files are read as plain text. Exclude folders you never search to save space."),
                                gatherer.store.contentCount, ByteCountFormatter.string(fromByteCount: Int64(gatherer.store.contentSize), countStyle: .file)))
                }
                Divider()
                if let line = gatherer.line {
                    Text(line).font(.callout)
                    ProgressView(value: Double(gatherer.done), total: Double(max(1, gatherer.total)))
                } else {
                    note(Lf(L("%d files remembered."), gatherer.store.count) + (gatherer.lastFinished.map { " " + Lf(L("Last updated %@."), $0.formatted(date: .omitted, time: .shortened)) } ?? ""))
                }
                WrapRow {
                    Button(L("Update Now")) { gatherer.start() }
                    if gatherer.running { Button(gatherer.paused ? L("Resume") : L("Pause")) { gatherer.setPaused(!gatherer.paused) } }
                    Button(L("Forget Remembered Values")) { gatherer.store.clear(); gatherer.save() }
                }
            }
        }
    }

    var propertyList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Properties")).font(.callout)
            if s.properties.isEmpty { note(L("None chosen yet.")) }
            WrapRow {
                ForEach(s.properties, id: \.self) { name in
                    HStack(spacing: 2) {
                        Text(name + ":").font(.system(.caption, design: .monospaced))
                        Button { tool.update { $0.propertyIndex.properties.removeAll { $0 == name } } } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(Lf(L("Remove %@"), name))
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
                Menu(L("Add Property")) {
                    ForEach(Dictionary(grouping: PropertyIndexSettings.candidates, by: \.group).keys.sorted(), id: \.self) { g in
                        Menu(SearchFunctions.groupTitle(g)) {
                            ForEach(PropertyIndexSettings.candidates.filter { $0.group == g && !s.properties.contains($0.canonical) }, id: \.canonical) { f in
                                Button(f.canonical) { tool.update { $0.propertyIndex.properties.append(f.canonical) } }
                            }
                        }
                    }
                }.fixedSize()
            }
        }
    }

    func folderList(_ title: String, _ kp: WritableKeyPath<PropertyIndexSettings, [String]>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout)
            ForEach(s[keyPath: kp], id: \.self) { f in
                HStack {
                    Text(f).font(.caption).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L("Remove")) { tool.update { $0.propertyIndex[keyPath: kp].removeAll { $0 == f } } }.buttonStyle(.link).font(.caption)
                }
            }
            Button(L("Add Folder…")) {
                if let u = System.chooseFolder(title: title) { tool.update { if !$0.propertyIndex[keyPath: kp].contains(u.path) { $0.propertyIndex[keyPath: kp].append(u.path) } } }
            }.controlSize(.small)
        }
    }
}
