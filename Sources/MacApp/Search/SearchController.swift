import AppKit
import ToolboxCore

/// A flag read from the query thread while the main thread may change it.
final class Generation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
    func isCurrent(_ v: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return value == v }
}

/// One search tab: its search, results (index numbers, sorted), live updates and the actions on its items. The
/// window draws it; the self-test drives it directly.
final class SearchController {
    unowned let tool: SearchTool
    var state: SearchTabState
    /// The index searched: File Search's own, or a file list opened on its own.
    private(set) var index: FileIndex
    private(set) var listURL: URL?
    private(set) var results: [UInt32] = []
    private(set) var parsed = ParsedQuery(root: .all)
    private(set) var run: QueryRun?
    enum Busy: Equatable { case idle, querying, sorting }
    private(set) var busy: Busy = .idle
    private(set) var running = false
    /// Results of the loaded index have been shown. Until then (a window opened while the index loads) the window says
    /// it is loading instead of "0 items" (fix round 7).
    private(set) var resultsShown = false
    var note = ""
    var nav = SearchNavigation()
    /// Limit to a folder (Folders sidebar or Search Here).
    var folderScope: (path: String, subfolders: Bool)? { didSet { runNow() } }
    /// Search within the current results.
    var within: Set<UInt32>?
    var onChange: (() -> Void)?
    /// The items the window has selected (it keeps this current).
    var selected: [UInt32] = []
    /// Duplicates, unique or distinct results by a column (header menu); nil = all results.
    var grouping: ResultGrouping? { didSet { if grouping != oldValue { runNow() } } }
    /// Rows that start a new group while `grouping` shows duplicates.
    private(set) var groupStarts: Set<Int> = []
    private(set) var groupCount = 0
    private let gen = Generation()
    private var currentGen = 0
    private var delayTask: DispatchWorkItem?
    private var slowTask: DispatchWorkItem?
    private var pendingDelta = false
    private var pendingLayout = false
    /// Big lists are refreshed as a whole, at most every few times the last run took (never back to back).
    private var refreshTask: DispatchWorkItem?
    private var lastRunSeconds = 0.0
    static let deltaInPlaceLimit = 20_000
    private var settledText = ""
    private let queue = DispatchQueue(label: "app.grabwell.toolbox.search.query", qos: .userInitiated)

    init(tool: SearchTool, state: SearchTabState, list: (URL, FileIndex)? = nil) {
        self.tool = tool
        self.state = state
        if let (u, idx) = list { listURL = u; index = idx } else { index = tool.index }
        settledText = state.text
    }

    var settings: SearchSettings { tool.settings }
    var isFileList: Bool { listURL != nil }

    /// The engine replaced its index (loaded, rebuilt): search the new one.
    func indexReplaced() {
        guard listURL == nil else { return }
        index = tool.index
        runNow()
    }

    // MARK: Typing

    /// Text typed in the box: searches after the delay (0 = at once).
    func setText(_ t: String, composing: Bool = false) {
        state.text = t
        delayTask?.cancel()
        if composing { return }
        var delay = Double(settings.delay) / 1000
        if settings.delayOnlyForLargeIndex && index.liveCount < 1_000_000 { delay = 0 }
        if delay <= 0 || System.selfTest { return runNow() }
        let task = DispatchWorkItem { [weak self] in self?.runNow() }
        delayTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    /// The search settled (a pause, Return, or an action on a result): back/forward and history remember it.
    func settle(saveHistory: Bool) {
        if settledText != state.text { nav.moved(from: settledText, to: state.text); settledText = state.text }
        if saveHistory { tool.remember(state.text) }
    }

    func goBack() { if let t = nav.goBack(current: state.text) { state.text = t; settledText = t; runNow() } }
    func goForward() { if let t = nav.goForward(current: state.text) { state.text = t; settledText = t; runNow() } }

    // MARK: Running

    var combinedText: String { tool.library.combined(state.text, filter: state.filter) }

    func environment() -> SearchEnvironment {
        var env = tool.environment()
        env.folder = folderScope
        env.within = within
        return env
    }

    func effectiveSort() -> SortSpec {
        if let s = parsed.view.sort { return SortSpec(column: s, ascending: !(parsed.view.descending ?? false)) }
        return state.sort
    }

    func runNow() {
        delayTask?.cancel()
        refreshTask?.cancel(); refreshTask = nil
        let started = Date()
        let g = gen.next()
        currentGen = g
        let text = combinedText
        if settings.hideWhenEmpty && text.trimmingCharacters(in: .whitespaces).isEmpty && within == nil && folderScope == nil {
            results = []; run = nil; parsed = ParsedQuery(root: .all); busy = .idle; running = false; note = ""; resultsShown = true
            onChange?(); return
        }
        let p = QueryParser.parse(text, options: state.match, syntax: settings.syntax, macros: tool.library.allMacros)
        parsed = p
        note = p.warnings.first ?? (state.match.regex ? L("Regular expression mode: the whole search is one expression.") : "")
        if let cols = p.view.columns { state.columns = cols }
        if let v = p.view.view { state.view = ResultsView(rawValue: v) ?? (v.hasPrefix("thumb") ? .medium : .details) }
        let r = QueryRun(p, index: index, env: environment())
        let spec = effectiveSort()
        let foldersFirst = p.view.foldersFirst ?? settings.foldersFirst
        let runs = runRecords(for: spec)
        let idx = index
        let reader = tool.properties
        let s = settings, rh = tool.runHistory
        let grouping = self.grouping
        running = true
        slowTask?.cancel()
        let slow = DispatchWorkItem { [weak self] in
            guard let self, self.currentGen == g, self.running else { return }
            self.busy = .querying
            self.onChange?()
        }
        slowTask = slow
        if !System.selfTest { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: slow) }
        let gen = self.gen
        // A run on an index that isn't loaded yet (empty, or the engine still starting) doesn't count as results.
        let loaded = isFileList || idx.count > 0 || !SearchController.loadingPhases.contains(tool.status.phase)
        queue.async { [weak self] in
            guard var items = r.run(cancelled: { !gen.isCurrent(g) }) else { return }
            if !ResultColumns.isIndexed(spec.column) {
                DispatchQueue.main.async { [weak self] in if self?.currentGen == g { self?.busy = .sorting; self?.onChange?() } }
            }
            let ok = ResultSorter.sort(&items, index: idx, spec: spec, foldersFirst: foldersFirst, runHistory: runs,
                                       value: { c, i in ResultText.value(c, i, index: idx, settings: s, runHistory: rh, properties: reader) },
                                       cancelled: { !gen.isCurrent(g) })
            guard ok else { return }
            var starts = Set<Int>(), groups = 0
            if let grouping {
                let out = idx.read {
                    grouping.apply(items, key: { ResultText.value(grouping.column, $0, index: idx, settings: s, runHistory: rh, properties: reader) },
                                   size: { idx.sizeOf($0) }, date: { Double(idx.modifiedOf($0)) })
                }
                items = out.items; starts = out.groupStarts; groups = out.groups
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.currentGen == g else { return }
                self.groupStarts = starts
                self.groupCount = groups
                self.results = items
                self.run = r
                if loaded { self.resultsShown = true }
                self.busy = .idle
                self.running = false
                self.lastRunSeconds = Date().timeIntervalSince(started)
                if self.pendingLayout { self.pendingLayout = false; self.pendingDelta = false; self.runNow(); return }
                if self.pendingDelta { self.pendingDelta = false; self.scheduleRefresh(); return }
                self.onChange?()
            }
        }
    }

    func runRecords(for spec: SortSpec) -> [UInt32: RunRecord] {
        guard ["runcount", "dr"].contains(spec.column) || spec.then.contains(where: { ["runcount", "dr"].contains($0.column) }) else { return [:] }
        return index.read {
            var m: [UInt32: RunRecord] = [:]
            for (p, r) in tool.runHistory.records { if let i = index.find(p) { m[i] = r } }
            return m
        }
    }

    /// Changes the index noticed: new matches appear, deleted ones leave, changed ones move to their sorted place.
    func applyDelta(_ d: IndexDelta) {
        guard listURL == nil, let r = run else { return }
        if running { pendingDelta = true; pendingLayout = pendingLayout || d.layoutChanged; return }
        if d.layoutChanged { return runNow() } // item numbers changed: the list must be made again now
        if grouping != nil || results.count > Self.deltaInPlaceLimit || d.touched.count > Self.deltaInPlaceLimit { return scheduleRefresh() }
        var current = Set(results)
        var changed = false
        index.read {
            if d.removed {
                let before = current.count
                current = current.filter { index.isLive($0) }
                changed = changed || current.count != before
            }
            for t in d.touched {
                let m = r.matches(t)
                if m && !current.contains(t) { current.insert(t); changed = true }
                else if !m && current.contains(t) { current.remove(t); changed = true }
                else if m { changed = true }
            }
        }
        guard changed else { return }
        if parsed.noReorder {
            results = ResultOrder.keep(results, matching: current)
            onChange?()
            return
        }
        var items = Array(current)
        _ = ResultSorter.sort(&items, index: index, spec: effectiveSort(), foldersFirst: parsed.view.foldersFirst ?? settings.foldersFirst,
                              runHistory: runRecords(for: effectiveSort()),
                              value: { [tool] c, i in ResultText.value(c, i, index: self.index, settings: tool.settings, runHistory: tool.runHistory, properties: tool.properties) })
        results = items
        onChange?()
    }

    /// Runs the search again after a pause that grows with how long it takes, gathering the changes in between, so
    /// a window listing a million files doesn't search and sort without end while files keep changing.
    func scheduleRefresh() {
        if System.selfTest { return runNow() }
        guard refreshTask == nil else { return }
        let task = DispatchWorkItem { [weak self] in self?.refreshTask = nil; self?.runNow() }
        refreshTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.refreshDelay(lastRun: lastRunSeconds), execute: task)
    }

    static func refreshDelay(lastRun: Double) -> Double { min(120, max(1, lastRun * 10)) }

    /// Index phases in which a search window has nothing real to show yet.
    static let loadingPhases: [IndexStatus.Phase] = [.starting, .loading, .unloaded, .notBuilt, .stopped]

    /// The first parts of the window's status line: "Loading the index…" until the loaded index's results are in
    /// (never "0 items" for an index that isn't there yet), then the state and the count.
    static func countParts(resultsShown: Bool, busy: Busy, count: Int, phase: IndexStatus.Phase) -> [String] {
        if !resultsShown {
            // The index status that follows says "Loading the index…" itself while it loads.
            return phase == .loading ? [] : [L("Loading the index…")]
        }
        var parts: [String] = []
        switch busy {
        case .querying: parts.append(L("Querying…"))
        case .sorting: parts.append(L("Sorting…"))
        case .idle: break
        }
        parts.append(count == 1 ? L("1 item") : Lf(L("%@ items"), NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal)))
        return parts
    }

    // MARK: Sorting and columns

    /// A header click: sort by that column, again to reverse. Dates and sizes start newest/largest first (options).
    func sort(by column: String) {
        if state.sort.column == column { state.sort.ascending.toggle() }
        else {
            let descendingFirst = (ResultColumns.isDate(column) && settings.newestFirst) || (column == "size" && settings.largestFirst)
            state.sort = SortSpec(column: column, ascending: !descendingFirst)
        }
        if settings.keepSort { tool.update { $0.sort = self.state.sort } }
        runNow()
    }

    func setColumns(_ cols: [String]) {
        state.columns = cols.isEmpty ? ["name"] : cols
        tool.update { $0.columns = self.state.columns }
        onChange?()
    }

    func value(_ column: String, _ i: UInt32) -> String {
        if column.hasPrefix("regex"), let n = Int(column.dropFirst(5)), let rx = run?.captureRegex {
            let name = index.name(i)
            guard let m = rx.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)), n <= rx.numberOfCaptureGroups,
                  let range = Range(m.range(at: n), in: name) else { return "" }
            return String(name[range])
        }
        return index.read { ResultText.value(column, i, index: index, settings: settings, runHistory: tool.runHistory, properties: tool.properties) }
    }

    // MARK: Items

    func url(_ i: UInt32) -> URL { URL(fileURLWithPath: index.read { index.path(i) }) }
    func urls(_ items: [UInt32]) -> [URL] { items.map(url) }
    func isFolder(_ i: UInt32) -> Bool { index.read { index.isFolder(i) && !index.flagSet(i).contains(.package) } }
    func name(_ i: UInt32) -> String { index.read { index.name(i) } }

    /// The item Return picks: the one opened most, else the first.
    func mostRunRow() -> Int? {
        guard !results.isEmpty else { return nil }
        let paths = results.prefix(5000).map { i in index.read { index.path(i) } }
        return tool.runHistory.mostRun(Array(paths)) ?? 0
    }

    /// Opens items (asks first above the setting's count). Returns whether they were opened.
    @discardableResult
    func open(_ items: [UInt32], with app: URL? = nil) -> Bool {
        guard !items.isEmpty else { return false }
        if ResultAction.needsOpenConfirmation(count: items.count, threshold: settings.openManyThreshold) {
            let a = System.ask("search.open.many", title: Lf(L("Open %d items?"), items.count),
                               text: L("Each one opens in its app. Opening many at once can take a while."),
                               buttons: [L("Open"), L("Cancel")])
            if a != 0 { return false }
        }
        if isFileList && !tool.settings.thumbnailsInLists {
            // Items of a file list may be on a disc that isn't there: say so instead of failing quietly.
            let missing = items.filter { i in !FileManager.default.fileExists(atPath: index.read { index.path(i) }) }
            if !missing.isEmpty { tool.tell(Lf(L("%d of these items aren't on this Mac now (the list describes another disk)."), missing.count)) }
        }
        let list = urls(items)
        System.openFiles(list, with: app)
        for u in list { tool.opened(u.path) }
        settle(saveHistory: true)
        return true
    }

    func reveal(_ items: [UInt32]) {
        let list = urls(items)
        guard let first = list.first else { return }
        if !settings.externalFileManager.isEmpty {
            System.openFolder(first.deletingLastPathComponent(), selecting: first, manager: settings.externalFileManager)
        } else if list.count == 1 {
            System.reveal(first)
        } else {
            System.revealAll(list)
        }
        settle(saveHistory: true)
    }

    func copyFiles(_ items: [UInt32]) {
        System.copyFiles(urls(items))
        tool.cutPaths = []
    }

    func cutFiles(_ items: [UInt32]) {
        System.copyFiles(urls(items))
        tool.cutPaths = urls(items).map(\.path)
    }

    func copyPaths(_ items: [UInt32], full: Bool) {
        let paths = urls(items).map { full ? $0.path : $0.deletingLastPathComponent().path }
        System.copy(ResultAction.pathText(paths, quoted: settings.quotePaths))
    }

    func copyNames(_ items: [UInt32]) { System.copy(items.map(name).joined(separator: "\n")) }

    func copyTable(_ items: [UInt32], tsv: Bool) {
        let d = ResultsExport.export(items, index: index, columns: state.columns, format: tsv ? .tsv : .csv) { [unowned self] c, i in self.value(c, i) }
        System.copy(String(decoding: d, as: UTF8.self))
    }

    /// Pastes the copied (or cut) files into the selected folders. Several folders ask first.
    func paste(into folders: [UInt32]) {
        let targets = folders.filter(isFolder).map(url)
        guard !targets.isEmpty else { return tool.tell(L("Select a folder to paste into.")) }
        let files = (System.pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard !files.isEmpty else { return tool.tell(L("There are no copied files to paste.")) }
        if ResultAction.pasteNeedsConfirmation(folders: targets.count) {
            let a = System.ask("search.paste.many", title: Lf(L("Paste into %d folders?"), targets.count),
                               text: Lf(L("The %d copied items go into each selected folder."), files.count), buttons: [L("Paste"), L("Cancel")])
            if a != 0 { return }
        }
        let move = !tool.cutPaths.isEmpty && Set(tool.cutPaths) == Set(files.map(\.path)) && targets.count == 1
        for t in targets { tool.transfer(files, to: t, move: move) }
        if move { tool.cutPaths = [] }
    }
}
