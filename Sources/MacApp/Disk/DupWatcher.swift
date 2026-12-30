import AppKit
import ToolboxCore

/// The duplicate watcher: while it's on (off by default), the watched folders are remembered by file size and every
/// new file is checked for an exact copy; finds are listed in the menu bar menu and, when chosen, notified in batches.
/// Its list lives in the data folder and starts afresh when damaged. Change events are off in tests: the self-test
/// calls `look(at:)` with scratch files.
final class DupWatcher: ObservableObject {
    unowned let tool: DiskTool
    @Published private(set) var index = DupWatchIndex()
    @Published private(set) var running = false
    @Published private(set) var status = ""
    private var events: IndexWatcher?
    private var pending: [DupWatchIndex.Finding] = []
    private var batchTimer: Timer?
    private let queue = DispatchQueue(label: "disk.dupwatch", qos: .utility)

    init(tool: DiskTool) { self.tool = tool }

    var settings: DupSettings { tool.settings.duplicates }
    var url: URL { tool.folder.appendingPathComponent("duplicate watcher.json") }
    var wanted: Bool { tool.active && tool.partOn("duplicates") && settings.watcherOn }

    /// The folders watched: the chosen ones, or Downloads and Desktop when none are chosen.
    var folders: [String] {
        let chosen = settings.watcherFolders.map { ($0 as NSString).expandingTildeInPath }
        let list = chosen.isEmpty ? [NSHomeDirectory() + "/Downloads", NSHomeDirectory() + "/Desktop"] : chosen
        return list.filter { System.allowedScanRoot($0) && FileManager.default.fileExists(atPath: $0) }
    }

    func sync() { if wanted { start() } else { stop() } }

    func start() {
        guard !running else { return }
        running = true
        let (i, damaged) = DupWatchIndex.decode(try? Data(contentsOf: url))
        index = i
        index.startSession()
        status = damaged ? L("The duplicate watcher's list was damaged and started afresh.") : ""
        if damaged { tool.state.addLog("duplicate watcher: list damaged, started afresh"); tool.saveState() }
        let roots = folders
        if roots.isEmpty { status = L("No watched folder can be read.") }
        // First look: remember what is there (nothing is reported for files already present).
        let work = { [weak self] in
            var seen: [(String, Int64)] = []
            for r in roots { DupWatcher.files(in: r, deep: true) { seen.append(($0, $1)) } }
            let apply = {
                guard let self, self.running else { return }
                for (p, n) in seen { self.index.seed(p, size: n) }
                self.save()
            }
            if System.selfTest { apply() } else { DispatchQueue.main.async(execute: apply) }
        }
        if System.selfTest { work() } else { queue.async(execute: work) }
        guard !System.selfTest, !roots.isEmpty else { return }
        let w = IndexWatcher(paths: roots, since: nil, latency: 3, queue: .main) { [weak self] evs in
            self?.look(at: evs.map { ($0.path, $0.mustScanSubfolders) })
        }
        if w.start() { events = w }
    }

    func stop() {
        guard running else { return }
        running = false
        events?.stop(); events = nil
        batchTimer?.invalidate(); batchTimer = nil
        flush()
        save()
        tool.menuChanged()
    }

    /// Folders reported changed: their files are checked (only files not seen before or changed in size).
    func look(at changed: [(String, Bool)]) {
        guard running else { return }
        var candidates: [(String, Int64)] = []
        for (folder, deep) in changed where System.allowedScanRoot(folder) {
            DupWatcher.files(in: folder, deep: deep) { candidates.append(($0, $1)) }
        }
        let known = Set(index.bySize.values.joined())
        let fresh = candidates.filter { !known.contains($0.0) }
        var found: [DupWatchIndex.Finding] = []
        for (p, n) in fresh {
            if let f = index.consider(p, size: n, exists: { FileManager.default.fileExists(atPath: $0) }, hash: { Fingerprint.hash($0, partial: false) }) { found.append(f) }
        }
        // Files gone from a changed folder are forgotten.
        let folderSet = Set(changed.map(\.0))
        for p in known where folderSet.contains((p as NSString).deletingLastPathComponent) && !FileManager.default.fileExists(atPath: p) { index.forget(p) }
        save()
        guard !found.isEmpty else { return }
        pending += found
        tool.menuChanged()
        if System.selfTest { flush(); return }
        if batchTimer == nil { batchTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in self?.flush() } }
    }

    /// One notification for the finds of the last few seconds.
    func flush() {
        batchTimer?.invalidate(); batchTimer = nil
        guard !pending.isEmpty else { return }
        let n = pending.count
        pending = []
        if settings.watcherNotify { System.notify(DupWatchIndex.notice(n), body: L("Open the menu bar menu to review them.")) }
    }

    func save() { System.writeOwn(index.encoded(), to: url) }

    // MARK: Acting on finds

    func reveal(_ f: DupWatchIndex.Finding) { System.revealAll([URL(fileURLWithPath: f.path), URL(fileURLWithPath: f.copyOf)]) }

    func trash(_ f: DupWatchIndex.Finding) {
        do {
            if let dst = try System.trashReturning(URL(fileURLWithPath: f.path)) { tool.pushUndo([(URL(fileURLWithPath: f.path), dst)]) }
            tool.ownTrashing.insert(f.path)
            index.forget(f.path); save()
            tool.menuChanged()
        } catch { status = error.localizedDescription }
    }

    /// Opens the duplicate finder with the finds as results.
    func review(_ list: [DupWatchIndex.Finding]? = nil) {
        let finds = (list ?? index.findings).filter { FileManager.default.fileExists(atPath: $0.path) && FileManager.default.fileExists(atPath: $0.copyOf) }
        var files: [DupFile] = []
        var raw: [DupMatcher.Raw] = []
        for f in finds {
            let a = files.count
            for p in [f.copyOf, f.path] {
                let at = (try? FileManager.default.attributesOfItem(atPath: p)) ?? [:]
                files.append(DupFile(path: p, size: f.size, allocated: f.size, modified: at[.modificationDate] as? Date ?? Date()))
            }
            raw.append(DupMatcher.Raw(members: [a, a + 1], percent: [a: 100, a + 1: 100]))
        }
        tool.openDuplicates()
        tool.dupes.results = DupResults.make(files: files, raw: raw, scanType: .contents, mode: .standard, ignore: tool.state.ignore)
        tool.dupes.tab = .results
        tool.dupes.message = finds.isEmpty ? L("Nothing to review: the files found are gone.") : Lf(L("%d duplicates found by the watcher."), finds.count)
    }

    /// Scans the watched folders now in the duplicate finder.
    func scanNow() {
        tool.openDuplicates()
        for f in folders { tool.dupes.addFolder(f) }
        tool.dupes.scan()
    }

    func addFolder() {
        guard let u = System.chooseFolder(title: L("Choose a folder to watch for duplicates")) else { return }
        tool.update { s in if !s.duplicates.watcherFolders.contains(u.path) { s.duplicates.watcherFolders.append(u.path) } }
        stop(); sync()
    }

    /// The menu bar submenu.
    func menuItem() -> NSMenuItem? {
        guard running, settings.watcherInMenu else { return nil }
        let n = index.findings.count
        let top = NSMenuItem(title: n == 0 ? L("Duplicate Watcher") : Lf(L("Duplicate Watcher (%d new)"), n), action: nil, keyEquivalent: "")
        let m = NSMenu()
        m.autoenablesItems = false
        if index.findings.isEmpty {
            let i = NSMenuItem(title: L("No new duplicates"), action: nil, keyEquivalent: ""); i.isEnabled = false; m.addItem(i)
        }
        for f in index.findings.prefix(8) {
            let item = NSMenuItem(title: (f.path as NSString).lastPathComponent, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.addItem(ClosureMenuItem(title: L("Show in Finder")) { [weak self] in self?.reveal(f) })
            sub.addItem(ClosureMenuItem(title: L("Move to Trash")) { [weak self] in self?.trash(f) })
            item.submenu = sub
            item.toolTip = Lf(L("Same as %@"), f.copyOf)
            m.addItem(item)
        }
        m.addItem(.separator())
        let rev = ClosureMenuItem(title: L("Review in Duplicates…")) { [weak self] in self?.review() }
        rev.isEnabled = !index.findings.isEmpty
        m.addItem(rev)
        if !index.lastSession.isEmpty { m.addItem(ClosureMenuItem(title: Lf(L("Last Session (%d)…"), index.lastSession.count)) { [weak self] in self?.review(self?.index.lastSession) }) }
        m.addItem(ClosureMenuItem(title: L("Scan Now")) { [weak self] in self?.scanNow() })
        m.addItem(ClosureMenuItem(title: L("Add Folder…")) { [weak self] in self?.addFolder() })
        top.submenu = m
        return top
    }

    /// Regular files in a folder (and its subfolders when asked), never through symbolic links or into packages.
    static func files(in folder: String, deep: Bool, _ body: (String, Int64) -> Void) {
        let u = URL(fileURLWithPath: folder)
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        if deep {
            guard let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants, .skipsHiddenFiles]) else { return }
            for case let f as URL in e {
                guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, v.isSymbolicLink != true else { continue }
                body(f.path, Int64(v.fileSize ?? 0))
            }
        } else {
            for f in (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [] {
                guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, v.isSymbolicLink != true else { continue }
                body(f.path, Int64(v.fileSize ?? 0))
            }
        }
    }
}
