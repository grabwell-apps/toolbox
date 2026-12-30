import AppKit
import Combine
import ToolboxCore

/// One scan shown in a space window: the places scanned, the tree, what is selected and shown, and the actions on it.
final class SpaceDocument: ObservableObject, Identifiable {
    enum Phase: Equatable { case start, waiting, scanning, done, failed(String) }

    let id = UUID().uuidString
    unowned let tool: DiskTool
    @Published private(set) var roots: [String] = []
    @Published private(set) var phase: Phase = .start
    @Published private(set) var progress = SpaceScanner.Progress()
    @Published private(set) var tree: SpaceTree?
    /// The folder the map and contents show (zoomed into).
    @Published var focus: Int32 = 0 { didSet { if focus != oldValue { if !navigating { history.visit(from: oldValue) }; syncTwin() } } }
    /// Back and forward through the folders shown; the trail for Select Enclosing Folder / Previous Child.
    @Published var history = SpaceHistory()
    var parentTrail = SpaceParentTrail()
    var navigating = false
    private var quickDupCache: (key: String, index: QuickDupIndex)?
    @Published var selection: Int32? { didSet { if selection != oldValue { syncTwin() } } }
    @Published var expanded: Set<Int32> = [0] { didSet { if expanded != oldValue { syncTwin() } } }
    /// A mask (a filter from the library): what it would leave out keeps its space on the map but isn't drawn.
    @Published var maskID: String?
    /// Another window showing the same scan whose navigation follows this one (a twin view).
    weak var twin: SpaceDocument?
    private var syncing = false
    /// Set when the tree came from File Search's index instead of a scan (kept current while open).
    private(set) var indexFolder: String?
    private var indexTimer: Timer?
    private var indexGeneration = -1
    @Published var expandedGroups: Set<Int32> = []
    @Published var sort: SpaceSort = .size
    /// Node numbers belong to the tree as shown, so a new filter starts the view afresh.
    @Published var filterID: String? { didSet { if filterID != oldValue { selection = nil; collector = []; focus = 0; expanded = [0]; expandedGroups = [] } } }
    @Published var mapSearch = ""
    /// Items gathered for deleting together (the collector), with what they would free.
    @Published var collector: [Int32] = []
    @Published var message = ""
    /// Shown after deleting: Undo puts these back.
    @Published private(set) var canUndo = false
    /// Folders changed on disk since the scan (from change events).
    @Published private(set) var changedFolders: Set<String> = []
    @Published var hidden: HiddenSpace?
    @Published var showInfo = false
    /// The lists sheet (largest files, file types, find a folder), nil when closed.
    @Published var lists: SpaceListsView.Page?
    /// Bumped when the tree changes in place (deletes, rescans), so views redraw.
    @Published private(set) var revision = 0
    private var scanner: SpaceScanner?
    private var watcher: IndexWatcher?
    private var volume: VolumeFigures?
    var fileURL: URL?

    init(tool: DiskTool) {
        self.tool = tool
        filterID = tool.settings.space.defaultFilterOn ? tool.settings.space.defaultFilter : nil
    }

    var settings: SpaceSettings { tool.settings.space }
    var measure: SizeMeasure { settings.map.measure }
    var title: String {
        if roots.isEmpty { return tree?.loadedFromFile == true ? (fileURL?.lastPathComponent ?? L("Saved scan")) : L("Disk Space") }
        return roots.count == 1 ? ((roots[0] as NSString).lastPathComponent.isEmpty ? roots[0] : (roots[0] as NSString).lastPathComponent)
            : Lf(L("%d places"), roots.count)
    }
    var isScanning: Bool { phase == .scanning || phase == .waiting }
    func size(_ n: Int64) -> String { SizeText.format(n, style: settings.sizeStyle, unit: settings.unit) }

    /// The tree as shown: with the chosen filter applied (no rescan needed to change it).
    var shown: SpaceTree? {
        guard let t = tree else { return nil }
        if let id = filterID, let f = settings.filters.filter(id), !f.rules.isEmpty {
            if cachedFilter?.0 == id && cachedFilter?.1 == revision, let c = cachedFilter?.2 { return c }
            let ft = t.filtered(f.keeper(t), hideEmptyFolders: f.hideEmptyFolders)
            ft.filterName = f.name
            cachedFilter = (id, revision, ft)
            return ft
        }
        return t
    }
    private var cachedFilter: (String, Int, SpaceTree)?

    // MARK: Scanning

    /// Scans one or more places (folders inside one another are refused; a scan of "/" covers the startup disk).
    func scan(_ places: [String]) {
        let problems = SpaceTargets.problems(places) { FileManager.default.fileExists(atPath: $0) }
        if let p = problems.first { phase = .failed(p); message = p; return }
        roots = places
        indexFolder = nil; indexTimer?.invalidate(); indexTimer = nil
        changedFolders = []
        collector = []
        selection = nil
        focus = 0
        expanded = [0]
        history.reset(); parentTrail.reset()
        tool.state.remember(scan: places.joined(separator: "\n"))
        tool.saveState()
        volume = places.count == 1 ? System.volumeFigures(places[0]) : nil
        phase = .waiting
        tool.jobs.run(device: deviceKey(places.first ?? "/")) { [weak self] done in self?.runScan(places, done: done) }
    }

    private func deviceKey(_ path: String) -> String {
        var st = stat()
        return lstat(path, &st) == 0 ? String(st.st_dev) : path
    }

    private func runScan(_ places: [String], done: @escaping () -> Void) {
        let s = tool.makeScanner()
        // The chosen filter's folder rules apply while scanning: those folders aren't read at all.
        if let id = filterID, let f = settings.filters.filter(id) {
            let skip = f.scanSkips()
            s.options.skipFolders = skip.paths; s.options.skipFolderNames = skip.names
        }
        scanner = s
        DispatchQueue.main.async { self.phase = .scanning }
        s.onProgress = { [weak self] p in DispatchQueue.main.async { self?.progress = p } }
        let v = volume
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result: Result<SpaceTree, Error> = Result { try s.scan(places, volume: v) }
            DispatchQueue.main.async {
                done()
                guard let self else { return }
                self.scanner = nil
                switch result {
                case .success(let t): self.finished(t)
                case .failure(let e): self.phase = .failed(e.localizedDescription); self.message = e.localizedDescription
                }
            }
        }
    }

    private func finished(_ t: SpaceTree) {
        tree = t
        revision += 1
        phase = .done
        expanded = [0]
        let took = ScanTimeText.finished(t.duration, cancelled: t.cancelled)
        if t.cancelled { message = took + " " + L("The sizes show what was counted before you stopped it.") }
        else if !t.unreadable.isEmpty { message = took + " " + Lf(L("Folders that couldn't be read: %d. They are listed under Info."), t.unreadable.count) }
        else { message = took }
        if settings.showUnreadableAfterScan && !t.unreadable.isEmpty { showInfo = true }
        computeHidden()
        watchChanges()
        if settings.closeOldAfterRescan { tool.closeOtherDocuments(showing: roots, except: self) }
        tool.objectWillChange.send()
    }

    func cancel() {
        guard isScanning else { return }
        let a = System.ask("disk.cancel-scan", title: L("Stop the scan?"), text: L("The sizes so far stay on screen, marked as incomplete."),
                           buttons: [L("Stop Scan"), L("Keep Scanning")])
        if a == 0 { scanner?.cancel() }
    }

    /// Scans one folder again and puts the fresh result in place.
    func rescan(_ node: Int32) {
        guard let t = tree, !isScanning else { return }
        let path = t.path(node)
        guard !path.isEmpty, t.isFolder(node) else { return scan(roots) }
        if node == 0 { return scan(roots) }
        let s = tool.makeScanner()
        scanner = s
        phase = .scanning
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let r = Result { try s.scan([path]) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanner = nil
                self.phase = .done
                switch r {
                case .success(let sub):
                    var linked = false
                    sub.walk(0) { k in if sub.flags(k).contains(.hardlink) { linked = true; return false }; return true }
                    t.graft(sub, at: node)
                    if linked { self.message = L("This folder holds hard-linked files: after rescanning only part of the disk their sizes may be counted in the wrong place. Rescan the whole disk for exact figures.") }
                    self.changedFolders = self.changedFolders.filter { !SpaceTargets.isInside($0, path) && $0 != path }
                    self.revision += 1
                case .failure(let e): self.message = e.localizedDescription
                }
            }
        }
    }

    /// Rescans the folders that changed since the scan.
    func refreshChanged() {
        guard let t = tree else { return }
        let nodes = Set(changedFolders.compactMap { p -> Int32? in
            var q = p
            while !q.isEmpty && q != "/" { if let n = t.find(q) { return n }; q = (q as NSString).deletingLastPathComponent }
            return nil
        })
        // Outermost first; rescanning a folder covers changes inside it.
        let outer = nodes.filter { n in !nodes.contains { $0 != n && t.isAncestor($0, of: n) } }
        for n in outer { rescan(n) }
    }

    private func watchChanges() {
        watcher?.stop(); watcher = nil
        guard settings.watchForChanges, !roots.isEmpty, !System.selfTest else { return }
        let w = IndexWatcher(paths: roots, since: nil, latency: 2, queue: .main) { [weak self] events in
            guard let self else { return }
            for e in events { self.changedFolders.insert((e.path as NSString).standardizingPath) }
            if let t = self.tree { for p in self.changedFolders { if let n = t.find(p) { t.markChanged(n) } } }
        }
        if w.start() { watcher = w }
    }

    func stop() { scanner?.cancel(); watcher?.stop(); watcher = nil; indexTimer?.invalidate(); indexTimer = nil }

    // MARK: Second views and twins

    /// Shows the same scan as `other` (no new scan): a duplicate view navigates on its own, a twin follows.
    func adopt(_ other: SpaceDocument, twin: Bool) {
        roots = other.roots
        volume = other.volume
        fileURL = other.fileURL
        filterID = other.filterID
        maskID = other.maskID
        tree = other.tree
        hidden = other.hidden
        phase = .done
        expanded = other.expanded
        focus = other.focus
        selection = other.selection
        revision = other.revision
        if twin { self.twin = other; other.twin = self }
    }

    private func syncTwin() {
        guard let t = twin, !syncing, !t.syncing, t.tree === tree, t.filterID == filterID else { return }
        t.syncing = true
        t.focus = focus; t.selection = selection; t.expanded = expanded
        t.syncing = false
    }

    /// The tree changed in place (delete, rescan): the other view of the same scan redraws too.
    func treeChangedElsewhere() { cachedFilter = nil; revision += 1 }

    /// Sets the places without scanning (for Scan as Administrator from the start screen).
    func prepareRoots(_ places: [String]) { if !isScanning { roots = places } }

    func setFailed(_ why: String) { if tree == nil { phase = .failed(why) } }

    // MARK: Sizes from File Search's index

    /// Folder sizes at once from File Search's index (no scan); refreshed while the window is open when the index
    /// changes. Returns a reason when the folder isn't indexed.
    @discardableResult
    func loadFromIndex(_ folder: String, index: FileIndex) -> String? {
        guard let t = SpaceTree.fromIndex(index, folder: folder) else {
            return Lf(L("%@ isn't in File Search's index. Scan it instead, or add it to File Search's folders."), (folder as NSString).lastPathComponent)
        }
        let keep = selection.flatMap { s in tree.map { $0.path(s) } }
        roots = [folder]
        indexFolder = folder
        indexGeneration = index.read { index.generation }
        volume = nil
        tree = t
        revision += 1
        phase = .done
        if expanded.isEmpty { expanded = [0] }
        if let keep, let n = t.find(keep) { selection = n } else { selection = nil; focus = 0 }
        message = L("Sizes from File Search's index: file sizes as indexed, kept current while this window is open.")
        tool.objectWillChange.send()
        if indexTimer == nil, !System.selfTest {
            indexTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self, weak index] _ in
                guard let self, let index, let f = self.indexFolder else { return }
                let g = index.read { index.generation }
                if g != self.indexGeneration { self.loadFromIndex(f, index: index) }
            }
        }
        return nil
    }

    /// What "missing" space is made of (whole-disk scans only).
    func computeHidden() {
        guard let t = tree, roots.count == 1, let v = volume, let disk = System.diskVolumes().first(where: { $0.path == roots[0] }) else { hidden = nil; return }
        let restricted = t.unreadable.count
        let users = System.selfTest ? 0 : ((try? FileManager.default.contentsOfDirectory(atPath: "/Users")) ?? []).filter { !$0.hasPrefix(".") && $0 != "Shared" && $0 != NSUserName() }.count
        hidden = HiddenSpace.compute(volume: v, scanned: t.allocated[0], otherVolumes: System.containerVolumes(of: disk.path),
                                     snapshots: System.localSnapshots(disk.path), restrictedFolders: restricted, otherUserHomes: disk.kinds.contains(.startup) ? users : 0,
                                     hasFullDiskAccess: System.hasFullDiskAccess, runningAsAdmin: getuid() == 0 || t.comment.contains("admin"))
    }

    // MARK: Opening and saving

    func load(_ url: URL) {
        do {
            let d = try Data(contentsOf: url)
            let t = url.pathExtension.lowercased() == SpaceArchive.fileExtension ? try SpaceArchive.decode(d) : try SpaceArchive.importCSV(String(decoding: d, as: UTF8.self))
            t.loadedFromFile = true
            fileURL = url
            roots = []
            finished(t)
            tool.state.remember(scan: url.path)
            tool.saveState()
        } catch {
            phase = .failed(error.localizedDescription)
            message = Lf(L("Couldn't open %@: %@"), url.lastPathComponent, error.localizedDescription)
        }
    }

    func save(to url: URL) {
        guard let t = tree else { return }
        do { try System.write(SpaceArchive.encode(t), to: url); fileURL = url; message = Lf(L("Saved as %@."), url.lastPathComponent) }
        catch { message = error.localizedDescription }
    }

    func exportText(to url: URL, options: SpaceExportOptions) {
        guard let t = shown else { return }
        let text = SpaceExport.text(t, root: focus, selection: selection.map { [$0] } ?? [], options: options, volume: volume)
        do { try System.write(Data(text.utf8), to: url); message = Lf(L("Exported %@."), url.lastPathComponent) }
        catch { message = error.localizedDescription }
    }

    func exportPicture(to url: URL, width: Int, height: Int) {
        guard let t = shown, let d = MapRenderer.image(t, root: focus, width: width, height: height, options: settings.map,
                                                         freeSpace: settings.map.showFreeSpace ? (volume?.free ?? 0) : 0,
                                                         tiff: url.pathExtension.lowercased().hasPrefix("tif")) else {
            message = L("The picture couldn't be made."); return
        }
        do { try System.write(d, to: url); message = Lf(L("Exported %@."), url.lastPathComponent) }
        catch { message = error.localizedDescription }
    }

    // MARK: Selection and navigation

    func select(_ n: Int32?) {
        selection = n
        guard let t = shown, let n else { return }
        for a in t.ancestors(n) { expanded.insert(a) }
    }

    func zoom(into n: Int32) {
        guard let t = shown else { return }
        focus = t.isFolder(n) ? n : t.parent[Int(n)]
        expanded.insert(focus)
    }

    func zoomOut() {
        guard let t = shown, focus != 0 else { return }
        focus = max(0, t.parent[Int(focus)])
    }

    /// Shows `n` in the tree: its parents are expanded and it is selected.
    func reveal(inTree n: Int32) {
        guard let t = shown else { return }
        for a in t.ancestors(n) { expanded.insert(a) }
        if !t.isAncestor(focus, of: n) && focus != n { focus = 0 }
        select(n)
    }

    func exportTypes(to url: URL) {
        guard let t = shown else { return }
        let text = SpaceStats.typesCSV(SpaceStats.types(t, root: focus), total: t.allocated[Int(focus)])
        do { try System.write(Data(text.utf8), to: url); message = Lf(L("Exported %@."), url.lastPathComponent) }
        catch { message = error.localizedDescription }
    }

    func expandAll(level: Int) {
        guard let t = shown else { return }
        expanded = SpaceOutline.expansion(t, root: 0, level: level)
    }

    func rows() -> [SpaceRow] {
        guard let t = shown else { return [] }
        var masked: ((Int32) -> Bool)?
        if settings.quickDuplicates != .off && settings.quickDupesOnly {
            let keep = quickDups.keepSet(t)
            masked = { !keep.contains($0) }
        }
        return SpaceOutline.rows(t, root: 0, expanded: expanded, measure: measure, sort: sort, ascending: sort == .name,
                                 looseFilesMinimum: settings.looseFilesMinimum, expandedGroups: expandedGroups,
                                 packagesAsFiles: settings.packagesAsFiles, hidden: masked)
    }

    // MARK: Deleting (to the Trash by default, with undo)

    /// Why a row can't be removed, or nil.
    /// Quick duplicates of the shown scan (name and size, by the setting); recomputed when the scan or filter changes.
    var quickDups: QuickDupIndex { quickDups(mode: settings.quickDuplicates) }
    func quickDups(mode: SpaceStats.QuickMode) -> QuickDupIndex {
        guard let t = shown, mode != .off else { return QuickDupIndex() }
        let key = "\(revision)|\(filterID ?? "")|\(mode.rawValue)"
        if let c = quickDupCache, c.key == key { return c.index }
        let i = QuickDupIndex(t, root: 0, mode: mode)
        quickDupCache = (key, i)
        return i
    }

    func refusal(_ n: Int32) -> String? {
        guard let t = shown else { return nil }
        if t.flags(n).contains(.virtualRoot) { return SpaceSafety.Refusal.volumeRoot.text }
        let p = t.path(n)
        let disk = System.diskVolumes().first { p == $0.path || p.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }
        if disk?.path == p { return SpaceSafety.Refusal.volumeRoot.text }
        if let r = SpaceSafety.refusal(path: p, home: NSHomeDirectory(), isTimeMachine: disk?.isTimeMachine ?? false,
                                       readOnly: disk?.kinds.contains(.readOnly) ?? false, exists: FileManager.default.fileExists(atPath: p)) {
            return r.text
        }
        if settings.deleteMode == .off { return L("Deleting is switched off in the settings.") }
        if settings.deleteMode == .files && t.isFolder(n) { return L("Only files can be deleted here (see the settings).") }
        return nil
    }

    func addToCollector(_ nodes: [Int32]) {
        for n in nodes where !collector.contains(n) && refusal(n) == nil {
            // A folder absorbs items already gathered inside it.
            if let t = shown { collector.removeAll { t.isAncestor(n, of: $0) }; if collector.contains(where: { t.isAncestor($0, of: n) }) { continue } }
            collector.append(n)
        }
    }

    /// What the chosen items would really free (clones and hard links counted honestly).
    func freedText(_ nodes: [Int32]) -> String {
        guard let t = shown else { return "" }
        let f = SpaceSafety.freed(t, nodes)
        var s = Lf(L("About %@ will be freed once the Trash is emptied."), size(f.bytes))
        if f.linked > 0 { s += " " + Lf(L("%d hard-linked files free nothing while another link remains."), f.linked) }
        if f.clones > 0 { s += " " + Lf(L("%d clones free only what they don't share."), f.clones) }
        return s
    }

    /// Moves the items to the Trash (or deletes them now when asked), then marks them gone in the tree.
    func remove(_ nodes: [Int32], permanently: Bool) {
        guard let t = tree, let st = shown else { return }
        var refused: [String] = []
        let ok = nodes.filter { n in if let r = refusal(n) { refused.append("\(st.name(n)): \(r)"); return false }; return true }
        if !refused.isEmpty && ok.isEmpty { message = refused.joined(separator: "\n"); return }
        let paths = ok.map { st.path($0) }
        let freed = freedText(ok)
        if permanently {
            let a = System.ask("disk.delete-now", title: Lf(L("Delete %d items immediately?"), ok.count),
                               text: L("They won't go to the Trash and can't be put back.") + " " + freed, buttons: [L("Delete"), L("Cancel")], style: .critical)
            if a != 0 { return }
        } else if settings.alwaysConfirm || ok.count > 10 {
            let a = System.ask("disk.trash", title: Lf(L("Move %d items to the Trash?"), ok.count), text: freed,
                               buttons: [L("Move to Trash"), L("Cancel")])
            if a != 0 { return }
        }
        var undo: [(URL, URL)] = []
        var failed: [String] = refused
        var bytes: Int64 = 0
        for (n, p) in zip(ok, paths) {
            let u = URL(fileURLWithPath: p)
            do {
                if permanently { try System.deleteNow(u) } else if let dst = try System.trashReturning(u) { undo.append((u, dst)) }
                tool.ownTrashing.insert(p)
                if let real = t.find(p) { bytes += t.markDeleted(real) } else { bytes += st.allocated[Int(n)] }
            } catch {
                failed.append("\(u.lastPathComponent): \(error.localizedDescription)")
            }
        }
        collector.removeAll { ok.contains($0) }
        t.freedSince += bytes
        tool.state.freedTotal += bytes
        tool.state.addLog(String(format: "%@ %d items, %@", permanently ? "deleted" : "trashed", ok.count - (failed.count - refused.count), size(bytes)))
        tool.saveState()
        if !undo.isEmpty { tool.pushUndo(undo); canUndo = true }
        revision += 1
        cachedFilter = nil
        for d in tool.documents where d !== self && d.tree === t { d.treeChangedElsewhere() }
        var m = permanently ? Lf(L("Deleted %d items (%@)."), ok.count - (failed.count - refused.count), size(bytes))
            : Lf(L("Moved %d items to the Trash (%@ when the Trash is emptied)."), undo.count, size(bytes))
        if settings.freedMessage && t.freedSince > 5_000_000_000 { m += " " + Lf(L("%@ freed since this scan."), size(t.freedSince)) }
        if !failed.isEmpty { m += "\n" + L("Not removed:") + " " + failed.joined(separator: "; ") }
        message = m
        if settings.freedMessage || !failed.isEmpty { System.play(failed.isEmpty ? "Glass" : "Basso") }
    }

    func undoLast() {
        let back = tool.popUndo()
        guard let t = tree else { return }
        canUndo = tool.canUndo
        message = back.isEmpty ? L("There is nothing to undo.") : Lf(L("Put back %d items. Rescan to update their sizes."), back.count)
        if let r = back.first.map({ ($0.0.path as NSString).deletingLastPathComponent }), let n = t.find(r) { rescan(n) }
    }

    // MARK: Opening items

    func open(_ n: Int32) { if let t = shown { System.open(URL(fileURLWithPath: t.path(n))) } }
    func reveal(_ n: Int32) { if let t = shown { System.reveal(URL(fileURLWithPath: t.path(n))) } }
    func copyPaths(_ nodes: [Int32]) { if let t = shown { System.copy(nodes.map { t.path($0) }.joined(separator: "\n")) } }
    func copySizes(_ nodes: [Int32]) { if let t = shown { System.copy(SpaceExport.sizeLines(t, nodes, measure: measure, style: settings.sizeStyle)) } }
}
