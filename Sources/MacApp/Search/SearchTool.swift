import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// File Search: an index of every file name on the chosen disks and folders, kept current from change events, and
/// search windows that find names as you type.
final class SearchTool: ObservableObject, ToolModule {
    let id = "search"
    let model: AppModel
    weak var controller: AppController?
    var reregister: (() -> Void)?

    @Published private(set) var settings: SearchSettings
    @Published private(set) var library = SearchLibrary()
    @Published private(set) var status = IndexStatus()
    @Published var message = ""
    @Published private(set) var history = SearchHistory()
    @Published private(set) var runHistory = RunHistory()
    @Published private(set) var omissions = Omissions()
    @Published private(set) var journal = ChangeJournal()
    @Published private(set) var undoLog = UndoLog()
    /// Omissions that last until the app quits.
    @Published private(set) var temporaryOmissions: Set<String> = []
    private(set) var session = SearchSession()
    /// The running index (file events of every indexed disk, a minute's check for scheduled rescans).
    private(set) var engine: IndexEngine? {
        didSet {
            if oldValue == nil && engine != nil { IdleWork.shared.begin("search.index", every: 60) }
            if oldValue != nil && engine == nil { IdleWork.shared.end("search.index") }
        }
    }
    /// Set by the self-test's idle check: the index then starts as on a first launch (not at once for the checks).
    static var idleAudit = false
    /// Saves of released indexes run here, one at a time; a new start waits for the last one.
    static let releaseQueue = DispatchQueue(label: "app.grabwell.toolbox.search.release", qos: .utility)
    /// The pending release of an index no window uses (`SearchSettings.keepIndexLoaded` off).
    private var releaseTask: DispatchWorkItem?
    /// Self-test: seconds before a release instead of `releaseMinutes` (0 = at once, synchronously).
    static var releaseDelayForTest: TimeInterval?
    private(set) var active = false
    let properties = PropertyReader()
    /// Remembered properties and file text (Settings › File Search › Index properties).
    lazy var gatherer = PropertyGatherer(tool: self)
    var windows: [SearchWindowController] = []
    /// Controllers without a window (the self-test, the command line inside the app).
    var headless: [SearchController] = []
    var cutPaths: [String] = []
    private var observers: [NSObjectProtocol] = []
    private var libraryWatch: DispatchSourceFileSystemObject?
    private var libraryWritten: Data?
    private var volumeTask: DispatchWorkItem?
    private var lastLibraryCheck: Date?

    static let listExtensions: Set<String> = ["efu", "gwsindex"]

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("search", default: SearchSettings())
    }

    // MARK: Folders and files

    var folder: URL { model.dataFolder.appendingPathComponent("Search") }
    var libraryURL: URL { folder.appendingPathComponent("library.json") }
    var historyURL: URL { folder.appendingPathComponent("history.json") }
    var runHistoryURL: URL { folder.appendingPathComponent("run history.json") }
    var omissionsURL: URL { folder.appendingPathComponent("omissions.json") }
    var sessionURL: URL { folder.appendingPathComponent("session.json") }
    var undoURL: URL { folder.appendingPathComponent("undo.json") }
    var indexFolder: URL {
        settings.index.indexFolder.isEmpty ? model.dataFolder.appendingPathComponent(AppModel.searchIndexFolder)
            : URL(fileURLWithPath: (settings.index.indexFolder as NSString).expandingTildeInPath)
    }
    var indexURL: URL {
        indexFolder.appendingPathComponent(settings.index.indexFileName(host: Host.current().localizedName ?? "Mac", user: NSUserName()))
    }
    var index: FileIndex { engine?.index ?? emptyIndex }
    private let emptyIndex = FileIndex()

    func readJSON<T: Decodable>(_ url: URL, _ t: T.Type) -> T? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }
    func writeJSON<T: Encodable>(_ v: T, _ url: URL) {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(v) { System.writeOwn(d, to: url) }
    }

    // MARK: Settings

    func save(_ s: SearchSettings) {
        let old = settings
        settings = s
        model.saveToolSettings(id, s)
        if old.index != s.index { indexSettingsChanged(from: old.index) }
        if old.historyOn && !s.historyOn { history = SearchHistory(); try? FileManager.default.removeItem(at: historyURL) }
        if old.journalMax != s.journalMax { journal.max = s.journalMax }
        if old.propertyIndex != s.propertyIndex { gatherer.settingsChanged(from: old.propertyIndex, to: s.propertyIndex) }
        if old.omissionsOn != s.omissionsOn || old.syntax != s.syntax || old.hideWhenEmpty != s.hideWhenEmpty || old.foldersFirst != s.foldersFirst {
            refreshAll()
        }
        if old.sizeStyle != s.sizeStyle || old.sizeUnit != s.sizeUnit || old.textScale != s.textScale || old.alternateRows != s.alternateRows || old.highlight != s.highlight {
            windows.forEach { $0.reload() }
        }
        if old.engineKnobs != s.engineKnobs { engine?.pauseWhenBusy = s.index.pauseWhenBusy; engine?.dailySave = s.index.dailySave; engine?.dropOffline = s.index.dropOffline }
    }

    func update(_ f: (inout SearchSettings) -> Void) { var s = settings; f(&s); if s != settings { save(s) } }
    func updateIndex(_ f: (inout IndexSettings) -> Void) { update { f(&$0.index) } }

    func reloadFromStore() {
        let fresh = model.toolSettings(id, default: SearchSettings())
        if fresh != settings { save(fresh) }
    }

    private func indexSettingsChanged(from old: IndexSettings) {
        guard let e = engine else { return }
        let new = settings.index
        if old.indexFolder != new.indexFolder || old.perComputerName != new.perComputerName {
            // A new place for the index file: save it there and carry on.
            restartEngine(); return
        }
        if old.rules != new.rules || old.dateAccessed != new.dateAccessed { e.reindex(rules: new.rules, keepAccessed: new.dateAccessed) }
        e.recordChanges = new.recentChanges
        e.setSources(sources())
    }

    func sources() -> [IndexSource] {
        IndexPlan.sources(settings.index, volumes: System.searchVolumes())
    }

    // MARK: Starting and stopping

    func partOn(_ p: String) -> Bool { true }

    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on {
            settings = model.toolSettings(id, default: SearchSettings())
            loadFiles()
            // Off = the index starts with the first search window instead of with the app.
            // (The self-test starts it for its checks, except in the idle check, which sees the first-launch state.)
            if settings.startsIndexAtLaunch(indexExists: FileManager.default.fileExists(atPath: indexURL.path))
                || (System.selfTest && !SearchTool.idleAudit) { startEngine() }
            else {
                // The index loads lazily: say so instead of "Starting…" (BUG 33).
                var st = IndexStatus()
                st.phase = FileManager.default.fileExists(atPath: indexURL.path) ? .unloaded : .notBuilt
                status = st; lastPhase = st.phase
            }
            watchLibrary()
            let ws = NSWorkspace.shared.notificationCenter
            for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
                observers.append(ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.volumesChanged() })
            }
            observers.append(NotificationCenter.default.addObserver(forName: AppModel.toolSettingsReloaded, object: model, queue: .main) { [weak self] _ in self?.reloadFromStore() })
            if settings.restoreSession && !System.selfTest { restoreSession() }
        } else {
            releaseTask?.cancel(); releaseTask = nil
            saveSession()
            for o in observers { NotificationCenter.default.removeObserver(o); NSWorkspace.shared.notificationCenter.removeObserver(o) }
            observers = []
            libraryWatch?.cancel(); libraryWatch = nil
            for w in windows { w.closeQuietly() }
            windows = []
            headless = []
            gatherer.stop()
            engine?.stop(save: true)
            engine = nil
            // The stopped engine's last word may never arrive: don't keep showing "ready".
            var st = IndexStatus(); st.phase = .stopped; status = st; lastPhase = .stopped
            saveFiles()
        }
        reregister?()
    }

    func loadFiles() {
        library = (try? SearchLibrary.decode(Data(contentsOf: libraryURL))) ?? SearchLibrary()
        libraryWritten = try? Data(contentsOf: libraryURL)
        history = settings.historyOn ? (readJSON(historyURL, SearchHistory.self) ?? SearchHistory()) : SearchHistory()
        history.prune(days: settings.historyDays)
        runHistory = readJSON(runHistoryURL, RunHistory.self) ?? RunHistory()
        runHistory.prune(days: settings.runHistoryDays)
        omissions = readJSON(omissionsURL, Omissions.self) ?? Omissions()
        session = readJSON(sessionURL, SearchSession.self) ?? SearchSession()
        undoLog = readJSON(undoURL, UndoLog.self) ?? UndoLog()
        journal = ChangeJournal(max: settings.journalMax)
        gatherer.load()
    }

    func removeJournalEntries(_ ids: Set<Int>) { journal.remove(ids) }

    func saveFiles() {
        if settings.historyOn { writeJSON(history, historyURL) }
        if settings.runHistoryOn { writeJSON(runHistory, runHistoryURL) }
        writeJSON(omissions, omissionsURL)
        writeJSON(undoLog, undoURL)
        gatherer.save()
    }

    func startEngine() {
        releaseTask?.cancel(); releaseTask = nil
        // A released index may still be being saved: load the file only once that is done.
        SearchTool.releaseQueue.sync {}
        status = IndexStatus(); lastPhase = .starting
        let e = IndexEngine(fileURL: indexURL, rules: settings.index.rules, keepAccessed: settings.index.dateAccessed)
        // Tests never index outside the scratch folder.
        e.allowRoot = { path in !System.selfTest || System.isScratch(URL(fileURLWithPath: path).appendingPathComponent("x")) }
        e.recordChanges = settings.index.recentChanges
        e.pauseWhenBusy = settings.index.pauseWhenBusy
        e.dailySave = settings.index.dailySave
        e.dropOffline = settings.index.dropOffline
        if System.selfTest { e.latency = 0.2; e.busyCheck = { false } }
        e.onStatus = { [weak self] s in self?.statusChanged(s) }
        e.onDelta = { [weak self] d in self?.deltaArrived(d) }
        e.onChanges = { [weak self] c in self?.changesNoticed(c) }
        engine = e
        try? FileManager.default.createDirectory(at: indexFolder, withIntermediateDirectories: true)
        e.start(sources: sources())
        // Loaded for Settings or the command line: released again later unless a window opens (the self-test
        // releases only where a check asks for it).
        if windows.isEmpty && headless.isEmpty && !System.selfTest { scheduleRelease() }
    }

    /// The running index, loading it first when it was released (Settings buttons, the command line).
    @discardableResult
    func loadedEngine() -> IndexEngine {
        if engine == nil { startEngine() }
        return engine!
    }

    // MARK: Releasing the index (memory at rest, BUG 12)

    /// With `keepIndexLoaded` off, an index no search window uses is saved and released after `releaseMinutes`.
    func scheduleRelease() {
        releaseTask?.cancel(); releaseTask = nil
        guard active, engine != nil, !settings.keepIndexLoaded else { return }
        // The self-test releases only when a check asks for it.
        if System.selfTest && SearchTool.releaseDelayForTest == nil { return }
        let t = DispatchWorkItem { [weak self] in self?.releaseIfUnused() }
        releaseTask = t
        let delay = SearchTool.releaseDelayForTest ?? TimeInterval(max(1, settings.releaseMinutes) * 60)
        if System.selfTest && delay == 0 { t.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: t) }
    }

    /// Releases the index unless a window uses it or it is still being built, caught up or read for properties
    /// (then it tries again after the same wait).
    func releaseIfUnused() {
        releaseTask = nil
        guard let e = engine else { return }
        let busy = [.starting, .loading, .indexing, .catchingUp].contains(status.phase) || gatherer.running || !e.isIdle
        guard settings.releasesIndex(windowsOpen: windows.count + headless.count, busy: busy) else {
            // Still building or catching up: try again after the same wait (never at once, which would spin).
            if windows.isEmpty && headless.isEmpty && !settings.keepIndexLoaded && !System.selfTest { scheduleRelease() }
            return
        }
        releaseEngine()
    }

    /// Saves the index (when it changed) and lets it go; the status says it is on disk.
    func releaseEngine() {
        guard let e = engine else { return }
        let items = status.items
        e.onStatus = nil; e.onDelta = nil; e.onChanges = nil
        engine = nil
        var st = IndexStatus(); st.phase = .unloaded; st.items = items; st.lastSaved = status.lastSaved
        status = st; lastPhase = .unloaded
        if System.selfTest { e.stop(save: true) } else { SearchTool.releaseQueue.async { e.stop(save: true) } }
    }

    /// The index for a one-off read when it isn't loaded (in-app find, Disk Space's instant sizes): read from the
    /// saved file and dropped after use.
    func indexForReading() -> FileIndex? {
        if let e = engine { return e.index }
        SearchTool.releaseQueue.sync {}
        return (try? FileIndex.load(from: indexURL))?.0
    }

    /// Whether an index exists to read (without loading it).
    var hasIndex: Bool { engine != nil || FileManager.default.fileExists(atPath: indexURL.path) }

    func restartEngine() {
        engine?.stop(save: true)
        engine = nil
        startEngine()
    }

    private var lastPhase: IndexStatus.Phase = .starting
    private func statusChanged(_ s: IndexStatus) {
        let phaseChanged = s.phase != lastPhase
        if phaseChanged { MemoryWatch.note("File Search \(lastPhase.rawValue) → \(s.phase.rawValue)") }
        lastPhase = s.phase
        status = s
        if phaseChanged && (s.phase == .ready || s.phase == .catchingUp) {
            for w in windows { w.controller.indexReplaced() }
            for h in headless { h.indexReplaced() }
            // The first time the index is ready, remembered properties are brought up to date.
            if s.phase == .ready && settings.propertyIndex.on && !gatherer.running && gatherer.lastFinished == nil { gatherer.start() }
        }
        windows.forEach { $0.statusChanged() }
    }

    private func deltaArrived(_ d: IndexDelta) {
        if d.layoutChanged {
            for w in windows { w.controller.indexReplaced() }
            for h in headless { h.indexReplaced() }
            return
        }
        for w in windows { w.controller.applyDelta(d) }
        for h in headless { h.applyDelta(d) }
    }

    private func changesNoticed(_ changes: [IndexWalker.Change]) {
        guard settings.journalOn else { return }
        var created: [(String, Bool, Int64)] = [], deleted: [(String, Bool, Int64)] = []
        // One copy of the journal per batch: changing the published value per entry copied the whole list each time
        // (seen in the real-Mac sample while catching up).
        var j = journal
        for c in changes {
            switch c {
            case .created(let p, let f, let s): created.append((p, f, s))
            case .deleted(let p, let f, let s): deleted.append((p, f, s))
            case .modified(let p, let s): j.add(.modified, path: p, size: s)
            }
        }
        j.addPaired(created: created, deleted: deleted)
        journal = j
    }

    /// A disk was mounted or unmounted: its root joins or leaves without rebuilding the rest (after 3 s, so the
    /// volume is ready).
    func volumesChanged() {
        volumeTask?.cancel()
        let t = DispatchWorkItem { [weak self] in
            guard let self, let e = self.engine else { return }
            e.setSources(self.sources())
        }
        volumeTask = t
        DispatchQueue.main.asyncAfter(deadline: .now() + (System.selfTest ? 0 : 3), execute: t)
    }

    var busyDescription: String? { status.phase == .indexing ? L("The file index is being built.") : nil }

    func refreshAll() {
        windows.forEach { $0.controller.runNow() }
        headless.forEach { $0.runNow() }
    }

    // MARK: Environment for searches

    func environment() -> SearchEnvironment {
        var env = SearchEnvironment()
        env.syntax = settings.syntax
        env.macros = library.allMacros
        env.runHistory = runHistory.records
        env.omittedPaths = Set(omissions.paths).union(temporaryOmissions)
        env.omittedPatterns = omissions.patterns
        env.omissionsOn = settings.omissionsOn
        env.volumes = System.searchVolumes().map { ($0.name, $0.path) }
        env.properties = properties
        env.spotlight = { q in System.spotlightPaths(q) }
        properties.runningApps = { Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path }) }
        return env
    }

    // MARK: History, run counts, omissions

    func remember(_ text: String) {
        guard settings.historyOn else { return }
        history.add(text)
        writeJSON(history, historyURL)
    }

    func clearHistory() { history = SearchHistory(); try? FileManager.default.removeItem(at: historyURL) }

    func opened(_ path: String) {
        guard settings.runHistoryOn else { return }
        runHistory.opened(path)
        writeJSON(runHistory, runHistoryURL)
    }

    func setRunCount(_ path: String, _ n: Int) {
        runHistory.set(path, count: n)
        writeJSON(runHistory, runHistoryURL)
        refreshAll()
    }

    func clearRunHistory() { runHistory = RunHistory(); try? FileManager.default.removeItem(at: runHistoryURL); refreshAll() }

    func omit(_ paths: [String], temporarily: Bool) {
        if temporarily { temporaryOmissions.formUnion(paths) } else { for p in paths { omissions.add(p) }; writeJSON(omissions, omissionsURL) }
        refreshAll()
    }

    func setOmissions(_ o: Omissions) { omissions = o; writeJSON(omissions, omissionsURL); refreshAll() }
    func clearTemporaryOmissions() { temporaryOmissions = []; refreshAll() }

    // MARK: Filters and bookmarks (their own file, watched for outside changes)

    func saveLibrary(_ lib: SearchLibrary) {
        library = lib
        let d = lib.encoded()
        libraryWritten = d
        System.writeOwn(d, to: libraryURL)
        refreshAll()
        reregister?()
        windows.forEach { $0.libraryChanged() }
    }

    private func watchLibrary() {
        libraryWatch?.cancel(); libraryWatch = nil
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if System.selfTest { return }
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.checkLibraryFile() }
        }
        s.setCancelHandler { close(fd) }
        s.resume()
        libraryWatch = s
    }

    /// The filters and bookmarks file changed and we didn't write it: ask whether to load it or keep ours.
    func checkLibraryFile() {
        guard let d = try? Data(contentsOf: libraryURL), d != libraryWritten else { return }
        guard let fresh = try? SearchLibrary.decode(d) else {
            let a = System.ask("search.library.damaged", title: L("The filters and bookmarks file can't be read"),
                               text: L("It was changed outside the app and is no longer a valid file. Keep Mine writes the filters and bookmarks in use back to it."),
                               buttons: [L("Keep Mine"), L("Leave It")])
            if a == 0 { saveLibrary(library) } else { libraryWritten = d }
            return
        }
        guard fresh != library else { libraryWritten = d; return }
        let a = System.ask("search.library.reload", title: L("Filters and bookmarks changed outside the app"),
                           text: L("Reload uses the changed file. Keep Mine writes the filters and bookmarks in use back to it."),
                           buttons: [L("Reload"), L("Keep Mine")])
        if a == 0 {
            library = fresh; libraryWritten = d
            refreshAll(); reregister?(); windows.forEach { $0.libraryChanged() }
        } else {
            saveLibrary(library)
        }
    }

    // MARK: Windows

    var visibleWindowCount: Int { System.selfTest ? windows.count : windows.filter { $0.window?.isVisible == true }.count }

    /// A new search window (or a tab of the front one) starting with the home search.
    @discardableResult
    func newWindow(_ state: SearchTabState? = nil, asTab: Bool = false, list: (URL, FileIndex)? = nil) -> SearchWindowController {
        let last = windows.last?.controller.state ?? SearchTabState(columns: settings.columns, sort: settings.sort, view: settings.view)
        var s = state ?? SearchTabState.home(settings.home, last: last)
        if state == nil && settings.home.columns == nil { s.columns = settings.columns }
        if state == nil && settings.home.sort == nil { s.sort = settings.sort }
        let w = SearchWindowController(tool: self, state: s, list: list)
        let host = asTab || settings.newSearchesInTabs ? (NSApp.keyWindow?.windowController as? SearchWindowController) ?? windows.last : nil
        windows.append(w)
        w.show(tabbingWith: host)
        controller?.windows.externalChanged()
        releaseTask?.cancel(); releaseTask = nil
        if engine == nil && active { startEngine() }
        return w
    }

    func windowClosed(_ w: SearchWindowController) {
        session.closedTab(w.controller.state)
        windows.removeAll { $0 === w }
        controller?.windows.externalChanged()
        saveSession()
        if windows.isEmpty && headless.isEmpty { scheduleRelease() }
    }

    func showWindow() {
        if let w = windows.last { w.show(tabbingWith: nil) } else { newWindow() }
    }

    func toggleWindow() {
        if let w = windows.last, w.window?.isKeyWindow == true || (System.selfTest && !windows.isEmpty) { w.closeQuietly(); windowClosed(w) } else { showWindow() }
    }

    func reopenClosedTab() {
        guard let t = session.reopen() else { return tell(L("There is no closed tab to reopen.")) }
        newWindow(t, asTab: true)
    }

    /// Finder's Search Here, `open --folder`: a window limited to that folder and below.
    func searchIn(folder path: String) {
        guard !path.isEmpty else { return }
        let w = newWindow(SearchTabState(text: "", filter: "everything", match: settings.match, columns: settings.columns, sort: settings.sort, view: settings.view))
        w.controller.folderScope = (path, true)
        w.reload()
    }

    /// A file list (EFU, CSV, TXT, or an old index) in its own window.
    func openFileList(_ url: URL) {
        do {
            let entries = try FileList.read(url)
            let idx = FileList.index(entries, label: url.lastPathComponent, listPath: url.path)
            newWindow(SearchTabState(text: "", filter: "everything", match: settings.match, columns: settings.columns, sort: settings.sort,
                                     view: .details, fileList: url.path), list: (url, idx))
        } catch { tell(error.localizedDescription) }
    }

    func saveSession() {
        session.windows = settings.restoreSession ? [windows.map(\.controller.state).filter { $0.fileList == nil }] : []
        writeJSON(session, sessionURL)
    }

    private func restoreSession() {
        for tab in session.windows.flatMap({ $0 }) { newWindow(tab, asTab: true) }
    }

    func tell(_ text: String) {
        message = text
        if let w = windows.last { w.showNote(text) } else { controller?.tell(text) }
    }

    // MARK: File operations (undoable, through the gateway)

    private func record(_ op: FileOperation) {
        undoLog.record(op)
        writeJSON(undoLog, undoURL)
        windows.forEach { $0.reload() }
    }

    /// Reads the folders of changed items again at once (no waiting for change events).
    func refreshFolders(_ urls: [URL]) {
        engine?.refresh(urls.map { $0.deletingLastPathComponent().path } + urls.filter { $0.hasDirectoryPath }.map(\.path))
    }

    /// Read from Disk Again: each item's folder, and each chosen folder with everything inside it (BUG 25).
    func readAgain(_ urls: [URL]) {
        let folders = urls.filter { u in var d: ObjCBool = false; return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue }
        engine?.refresh(urls.map { $0.deletingLastPathComponent().path })
        if !folders.isEmpty { engine?.refresh(folders.map(\.path), deep: true) }
    }

    func trash(_ urls: [URL]) {
        var op = FileOperation(kind: .trash)
        var failed: [String] = []
        for u in urls {
            do { if let to = try System.trashReturning(u) { op.pairs.append(.init(from: u.path, to: to.path)) } }
            catch { failed.append(u.lastPathComponent + ": " + error.localizedDescription) }
        }
        if !op.pairs.isEmpty { record(op) }
        refreshFolders(urls)
        if !failed.isEmpty { tell(Lf(L("Some items couldn't go to the Trash: %@"), failed.joined(separator: "; "))) }
    }

    /// Deletes outright after the question for that case (one file, one folder, several items); a setting skips it.
    func deleteNow(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let q = ResultAction.deleteQuestion(urls.map { u in (u.lastPathComponent, (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true) })
        if settings.confirmPermanentDelete {
            let a = System.ask(q.id, title: q.title, text: q.text, buttons: [L("Delete"), L("Cancel")], style: .critical,
                               suppression: (isHidden: false, hide: { [weak self] in self?.update { $0.confirmPermanentDelete = false } }))
            if a != 0 { return }
        }
        var failed: [String] = []
        for u in urls {
            do { try System.deleteNow(u) } catch { failed.append(u.lastPathComponent + ": " + error.localizedDescription) }
        }
        refreshFolders(urls)
        if !failed.isEmpty { tell(Lf(L("Some items couldn't be deleted: %@"), failed.joined(separator: "; "))) }
    }

    /// Renames in place. Returns the problem when it can't.
    @discardableResult
    func rename(_ url: URL, to name: String) -> String? {
        if let p = ResultAction.renameProblem(name) { tell(p); return p }
        guard name != url.lastPathComponent else { return nil }
        let dst = url.deletingLastPathComponent().appendingPathComponent(name)
        let sameItem = name.lowercased() == url.lastPathComponent.lowercased()
        if !sameItem && FileManager.default.fileExists(atPath: dst.path) {
            let p = Lf(L("“%@” already exists in this folder."), name); tell(p); return p
        }
        do {
            try System.moveItem(url, to: dst)
            record(FileOperation(kind: .rename, pairs: [.init(from: url.path, to: dst.path)]))
            runHistory.renamed(url.path, to: dst.path)
            refreshFolders([url])
            return nil
        } catch { tell(error.localizedDescription); return error.localizedDescription }
    }

    /// Copies or moves items into a folder, asking about each clash (Keep Both, Replace, Skip; for the rest too).
    func transfer(_ urls: [URL], to folder: URL, move: Bool) {
        var op = FileOperation(kind: move ? .move : .copy)
        var remembered: Int?
        var failed: [String] = []
        let clashes = urls.filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.lastPathComponent).path) }.count
        var clashesLeft = clashes
        for u in urls {
            if u.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL && move { continue }
            var dst = folder.appendingPathComponent(u.lastPathComponent)
            if FileManager.default.fileExists(atPath: dst.path) {
                clashesLeft -= 1
                let choice: Int
                if let r = remembered { choice = r } else {
                    let a = System.askConflict(name: u.lastPathComponent, folder: folder.lastPathComponent, remaining: clashesLeft)
                    choice = a.choice
                    if a.all { remembered = a.choice }
                }
                switch choice {
                case 1:
                    do { if let t = try System.trashReturning(dst) { var tr = FileOperation(kind: .trash); tr.pairs = [.init(from: dst.path, to: t.path)]; undoLog.record(tr) } }
                    catch { failed.append(dst.lastPathComponent + ": " + error.localizedDescription); continue }
                case 2: continue
                default:
                    dst = folder.appendingPathComponent(ResultAction.keepBothName(u.lastPathComponent) { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) })
                }
            }
            do {
                if move { try System.moveItem(u, to: dst) } else { try System.copyNew(u, to: dst) }
                op.pairs.append(.init(from: u.path, to: dst.path))
            } catch { failed.append(u.lastPathComponent + ": " + error.localizedDescription) }
        }
        if !op.pairs.isEmpty { record(op) }
        refreshFolders(urls + [folder.appendingPathComponent("x")])
        if !failed.isEmpty { tell(Lf(L("Some items couldn't be copied or moved: %@"), failed.joined(separator: "; "))) }
    }

    func makeAliases(_ urls: [URL]) {
        var op = FileOperation(kind: .alias)
        for u in urls {
            let folder = u.deletingLastPathComponent()
            let name = ResultAction.keepBothName(u.lastPathComponent + " " + L("alias")) { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
            let base = u.lastPathComponent + " " + L("alias")
            let dst = folder.appendingPathComponent(FileManager.default.fileExists(atPath: folder.appendingPathComponent(base).path) ? name : base)
            do { try System.makeAlias(of: u, at: dst); op.pairs.append(.init(from: u.path, to: dst.path)) } catch { tell(error.localizedDescription) }
        }
        if !op.pairs.isEmpty { record(op) }
        refreshFolders(urls)
    }

    func setDates(_ urls: [URL], created: Date?, modified: Date?, accessed: Date?) {
        var op = FileOperation(kind: .setDates)
        for u in urls {
            let v = try? u.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .contentAccessDateKey])
            do {
                try System.setDates(u, created: created, modified: modified, accessed: accessed)
                op.before.append(.init(path: u.path, created: v?.creationDate, modified: v?.contentModificationDate, accessed: v?.contentAccessDate))
                op.after.append(.init(path: u.path, created: created, modified: modified, accessed: accessed))
            } catch { tell(error.localizedDescription) }
        }
        if !op.before.isEmpty { record(op) }
        refreshFolders(urls)
    }

    /// Undoes the newest step (moves things back; what the step created goes to the Trash).
    func undo() { if let op = undoLog.done.last { undo(op) } else { tell(L("There is nothing to undo.")) } }

    func undo(_ op: FileOperation) {
        var failed: [String] = []
        for m in op.undoMoves {
            do { try System.moveItem(URL(fileURLWithPath: m.from), to: URL(fileURLWithPath: m.to)) } catch { failed.append(error.localizedDescription) }
        }
        for p in op.undoTrash { do { _ = try System.trashReturning(URL(fileURLWithPath: p)) } catch { failed.append(error.localizedDescription) } }
        for d in op.before { do { try System.setDates(URL(fileURLWithPath: d.path), created: d.created, modified: d.modified, accessed: d.accessed) } catch { failed.append(error.localizedDescription) } }
        undoLog.markUndone(op)
        writeJSON(undoLog, undoURL)
        refreshFolders(op.pairs.flatMap { [URL(fileURLWithPath: $0.from), URL(fileURLWithPath: $0.to)] } + op.before.map { URL(fileURLWithPath: $0.path) })
        tell(failed.isEmpty ? Lf(L("Undid: %@"), op.title) : Lf(L("Undo was only partly done: %@"), failed.joined(separator: "; ")))
        windows.forEach { $0.reload() }
    }

    /// Undoes steps back to and including the chosen one (newest first).
    func undo(through id: String) { for op in undoLog.stepsToUndo(through: id) { undo(op) } }

    func redo() {
        guard let op = undoLog.undone.last else { return tell(L("There is nothing to redo.")) }
        var failed: [String] = []
        switch op.kind {
        case .rename, .move, .trash:
            for p in op.pairs { do { try System.moveItem(URL(fileURLWithPath: p.from), to: URL(fileURLWithPath: p.to)) } catch { failed.append(error.localizedDescription) } }
        case .copy:
            for p in op.pairs { do { try System.copyNew(URL(fileURLWithPath: p.from), to: URL(fileURLWithPath: p.to)) } catch { failed.append(error.localizedDescription) } }
        case .alias:
            for p in op.pairs { do { try System.makeAlias(of: URL(fileURLWithPath: p.from), at: URL(fileURLWithPath: p.to)) } catch { failed.append(error.localizedDescription) } }
        case .newFolder:
            for p in op.pairs { do { try System.makeFolder(URL(fileURLWithPath: p.to)) } catch { failed.append(error.localizedDescription) } }
        case .setDates:
            for d in op.after { do { try System.setDates(URL(fileURLWithPath: d.path), created: d.created, modified: d.modified, accessed: d.accessed) } catch { failed.append(error.localizedDescription) } }
        }
        undoLog.markRedone(op)
        writeJSON(undoLog, undoURL)
        refreshFolders(op.pairs.flatMap { [URL(fileURLWithPath: $0.from), URL(fileURLWithPath: $0.to)] })
        tell(failed.isEmpty ? Lf(L("Redid: %@"), op.title) : Lf(L("Redo was only partly done: %@"), failed.joined(separator: "; ")))
    }

    // MARK: Menu, commands, settings page

    func menuItems() -> [NSMenuItem] {
        var out: [NSMenuItem] = [ClosureMenuItem(title: L("Search Files…")) { [weak self] in self?.showWindow() }]
        let s = NSMenuItem(title: status.line, action: nil, keyEquivalent: "")
        s.isEnabled = false
        out.append(s)
        if status.updatesPaused {
            out.append(ClosureMenuItem(title: L("Resume Index Updates")) { [weak self] in self?.engine?.setUpdatesPaused(false) })
        }
        return out
    }

    func settingsContent() -> AnyView { AnyView(SearchSettingsPage(tool: self, model: model)) }

    var commands: [ShortcutCommand] {
        var out = [
            ShortcutCommand(id: "search.new", title: L("New search window"), owner: id),
            ShortcutCommand(id: "search.show", title: L("Show the search window"), owner: id),
            ShortcutCommand(id: "search.toggle", title: L("Show or hide the search window"), owner: id),
        ]
        for f in library.filters where !f.separator && f.id != "everything" {
            out.append(ShortcutCommand(id: "search.filter.\(f.id)", title: Lf(L("Search with the filter “%@”"), f.name), owner: id))
        }
        for b in library.bookmarks where b.isCommand && !b.separator {
            out.append(ShortcutCommand(id: "search.bookmark.\(b.id)", title: Lf(L("Open the bookmark “%@”"), b.name), owner: id))
        }
        return out
    }

    func perform(_ commandID: String) {
        switch commandID {
        case "search.new": newWindow()
        case "search.show": showWindow()
        case "search.toggle": toggleWindow()
        default:
            if commandID.hasPrefix("search.filter.") {
                let fid = String(commandID.dropFirst(14))
                if let w = windows.last { w.setFilter(fid); w.show(tabbingWith: nil) }
                else { var s = SearchTabState.home(settings.home, last: SearchTabState()); s.filter = fid; newWindow(s) }
            } else if commandID.hasPrefix("search.bookmark."), let b = library.bookmarks.first(where: { $0.id == String(commandID.dropFirst(16)) }) {
                openBookmark(b)
            }
        }
    }

    func openBookmark(_ b: SearchBookmark, in w: SearchWindowController? = nil) {
        var s = w?.controller.state ?? SearchTabState(columns: settings.columns, sort: settings.sort, view: settings.view)
        s.text = b.search
        if let f = b.filter { s.filter = f }
        if let m = b.match { s.match = m }
        if let c = b.columns { s.columns = c }
        if let so = b.sort { s.sort = so }
        if let v = b.view { s.view = v }
        if let list = b.fileList { return openFileList(URL(fileURLWithPath: list)) }
        if let w { w.apply(s); if !b.folder.isEmpty { w.controller.folderScope = (b.folder, true) } }
        else { let nw = newWindow(s); if !b.folder.isEmpty { nw.controller.folderScope = (b.folder, true) } }
    }

    var openWindow: (() -> Void)? { { [weak self] in self?.showWindow() } }
    var menuBarText: String? { nil }

    /// Command-line and link actions.
    func run(_ action: String, arguments: [String]) throws -> String {
        let parsed = RunArguments(arguments)
        let positional = parsed.positional, named = parsed.named
        switch action {
        case "open":
            var r = SearchCLI.parseOpen(positional)
            if let f = named["filter"] { r.filter = f }
            if let q = named["search"] { r.query = q }
            var s = windows.last?.controller.state ?? SearchTabState.home(settings.home, last: SearchTabState(columns: settings.columns, sort: settings.sort))
            s.text = r.query
            if let f = r.filter { s.filter = f }
            if let m = r.match { s.match = m }
            if let so = r.sort { s.sort = so }
            let w: SearchWindowController
            if r.newWindow || windows.isEmpty { w = newWindow(s) } else { w = windows.last!; w.apply(s); w.show(tabbingWith: nil) }
            if let folder = named["folder"] { w.controller.folderScope = (folder, true) }
            if let sel = r.select { w.select(path: sel) }
            return ""
        case "rescan":
            // A whole indexed place, or any folder inside one (read deeply, unread folders tried again: BUG 25).
            guard let raw = positional.first(where: { !$0.hasPrefix("-") }) else { loadedEngine().rescan(); return L("Rescanning.") }
            let path = URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL.path
            let engine = loadedEngine()
            // Checked before anything is scheduled (BUG 38): a missing path, a file, a folder this account can't open,
            // another disk's mount point under "/" or a left-out folder is refused with exit 1.
            let target = RescanTarget.check(path, sources: engine.sources, rules: engine.rules)
            if let refusal = target.refusal(for: path) { throw ToolError(message: refusal) }
            if case .place = target { engine.rescan(path); return L("Rescanning.") }
            engine.refresh([path], deep: true)
            return Lf(L("Reading “%@” and everything in it again."), path)
        case "rebuild": loadedEngine().rebuild(reason: L("Asked from the command line")); return L("Rebuilding the index.")
        case "pause": loadedEngine().setUpdatesPaused(true); return L("Index updates paused.")
        case "resume": loadedEngine().setUpdatesPaused(false); return L("Index updates resumed.")
        case "status": return status.line
        case "list":
            guard let p = positional.first else { throw ToolError(message: L("Give the file list to open.")) }
            openFileList(URL(fileURLWithPath: (p as NSString).expandingTildeInPath)); return ""
        case "find":
            let r = try SearchCLI.parseFind(positional, saved: settings)
            guard let idx = indexForReading() else { throw ToolError(message: L("There is no index yet. Open a search window to build it.")) }
            return try SearchCLI.find(r, index: idx, settings: settings, library: library, runHistory: runHistory, omissions: omissions)
        default:
            throw ToolError(message: Lf(L("File Search has no action “%@”."), action))
        }
    }

    /// Messages from the command line: `save <request>` saves the index now and answers when done.
    func handleMessage(_ msg: String) {
        let parts = msg.split(separator: " ").map(String.init)
        guard parts.first == "save" else { return }
        let request = parts.count > 1 ? parts[1] : ""
        let answer = {
            DistributedNotificationCenter.default().postNotificationName(Notification.Name(AppInfo.bundleID + ".search-saved"), object: request, userInfo: nil, deliverImmediately: true)
        }
        // A released index is already on disk (once its save has finished).
        guard let e = engine else { SearchTool.releaseQueue.sync {}; answer(); return }
        e.save(answer)
    }

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "search.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("index", L("Index status: rescan, rebuild, pause"), ["index", "rebuild", "rescan", "pause", "progress"]),
            e("volumes", L("Disks and folders to index"), ["volume", "disk", "drive", "folder", "network", "usb", "external"]),
            e("lists", L("File lists in the index"), ["efu", "file list", "offline", "backup", "disc"]),
            e("contents", L("What the index holds and memory"), ["memory", "folder size", "date accessed", "recent changes"]),
            e("exclusions", L("Left out of the index"), ["exclude", "hidden", "system", "skip", "ignore"]),
            e("searching", L("Searching: match options, syntax, delay"), ["case", "diacritics", "regex", "wildcard", "delay", "operator"]),
            e("results", L("Results: sizes, highlight, opening, deleting"), ["size", "highlight", "open", "delete", "rename", "quotes"]),
            e("history", L("Search history and run counts"), ["history", "run count", "recent"]),
            e("home", L("New windows start with"), ["home", "default", "start"]),
            e("library", L("Filters, bookmarks and macros"), ["filter", "bookmark", "macro"]),
            e("omissions", L("Hidden results"), ["omit", "hide", "omissions"]),
            e("journal", L("Change journal"), ["journal", "changes", "log"]),
            e("properties", L("Index properties and file text"), ["property", "properties", "content", "text", "pdf", "sort", "index"]),
            e("windows", L("Search windows: tabs, title, file manager"), ["window", "tab", "title", "status bar", "file manager"]),
            e("location", L("Where the index is kept"), ["index file", "location", "portable"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(SearchSettings()) ?? [:] }
    func resetSettings() { save(SearchSettings()) }
}

private extension SearchSettings {
    var engineKnobs: [Bool] { [index.pauseWhenBusy, index.dailySave, index.dropOffline] }
}
