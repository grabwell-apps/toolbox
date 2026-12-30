import Foundation

/// What the index is doing, for the status bar and the settings page.
public struct IndexStatus: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable { case starting, loading, indexing, catchingUp, ready, stopped, unloaded, notBuilt }
    public var phase: Phase = .starting
    public var progress = IndexWalker.Progress()
    /// The root being indexed, and what kind ("Indexing the volume Macintosh HD…").
    public var current = ""
    public var currentKind: FileIndex.Root.Kind = .volume
    public var items = 0
    public var lastSaved: Date?
    public var lastBuilt: Date?
    /// Why the index was last built from scratch (kept and shown on the settings page).
    public var rebuildReason = ""
    /// A passing message ("Added Backup to the index without rebuilding.").
    public var message = ""
    public var unreadable: [String] = []
    /// Roots without change events: results may miss changes made elsewhere.
    public var unwatched: [String] = []
    public var offline: [String] = []
    public var updatesPaused = false
    public var pendingUpdates = 0
    public var indexingPaused = false
    public var busyPaused = false
    public var memoryBytes = 0
    public var problem = ""
    public init() {}

    public var line: String {
        switch phase {
        case .starting: return L("Starting…")
        case .loading: return L("Loading the index…")
        case .indexing:
            var what: String
            switch currentKind {
            case .volume: what = Lf(L("Indexing the volume %@"), current)
            case .folder: what = Lf(L("Indexing the folder %@"), current)
            case .fileList: what = Lf(L("Reading the file list %@"), current)
            }
            let n = NumberFormatter.localizedString(from: NSNumber(value: progress.items), number: .decimal)
            what += " · " + Lf(L("%@ items"), n)
            if let f = progress.fraction { what += " · " + Lf(L("about %d%% (estimated)"), Int(f * 100)) }
            if indexingPaused { what += " · " + L("paused") } else if busyPaused || progress.paused { what += " · " + L("waiting while the Mac is busy") }
            return what
        case .catchingUp: return L("Catching up on changes made while the app was closed…")
        case .ready:
            if updatesPaused { return Lf(L("Updates paused (%d changes waiting)"), pendingUpdates) }
            return Lf(L("%@ items indexed"), NumberFormatter.localizedString(from: NSNumber(value: items), number: .decimal))
        case .stopped: return L("Index stopped")
        case .unloaded:
            if items > 0 {
                return Lf(L("%@ items, saved on disk: loaded again when you search"), NumberFormatter.localizedString(from: NSNumber(value: items), number: .decimal))
            }
            return L("Saved on disk: loaded again when you search")
        case .notBuilt: return L("No index yet: it is built the first time you search")
        }
    }
}

/// Changes since the last notice: entries that may now match (or not), and whether anything was removed or the
/// numbering changed (compaction: result lists must be redone).
public struct IndexDelta: Equatable, Sendable {
    public var touched: Set<UInt32> = []
    public var removed = false
    public var layoutChanged = false
    public init() {}
    public var isEmpty: Bool { touched.isEmpty && !removed && !layoutChanged }
}

/// Builds and keeps the index: loads the saved file (or rebuilds a damaged one by itself), indexes new roots without
/// touching the others, follows FSEvents, catches up after a restart, rescans roots without events on schedule, and
/// saves daily and on quit. All work runs on one background queue at low priority; callbacks come on the main queue.
public final class IndexEngine {
    public private(set) var index = FileIndex()
    public let fileURL: URL
    public var rules: IndexRules
    public var keepAccessed: Bool
    public var recordChanges = true
    public var latency: Double = 1.0
    public var refreshInterval: Double = 1.0
    /// Guard used by the self-test: roots it refuses are never walked.
    public var allowRoot: (String) -> Bool = { _ in true }
    public var busyCheck: () -> Bool = { SystemLoad.isBusy() }
    public var pauseWhenBusy = true
    public var onStatus: ((IndexStatus) -> Void)?
    public var onDelta: ((IndexDelta) -> Void)?
    public var onChanges: (([IndexWalker.Change]) -> Void)?
    public var onBuilt: (() -> Void)?
    public private(set) var status = IndexStatus()
    public private(set) var sources: [IndexSource] = []

    private let work = DispatchQueue(label: "app.grabwell.toolbox.search.index", qos: .utility)
    private let events = DispatchQueue(label: "app.grabwell.toolbox.search.events", qos: .utility)
    private let lock = NSLock()
    private var pendingWork = 0
    private var pendingEvents: [IndexWatcher.Event] = []
    private var drainScheduled = false
    private var watchers: [String: IndexWatcher] = [:]
    private var delta = IndexDelta()
    private var deltaTimer: DispatchSourceTimer?
    /// A delivery is scheduled (the delta timer is one-shot: nothing wakes the app while nothing changes).
    private var deltaArmed = false
    private var scheduleTimer: DispatchSourceTimer?
    private var stopFlag = false
    private var updatesPaused = false
    private var indexingPaused = false
    private var started = false
    private var statusQueued = false

    public init(fileURL: URL, rules: IndexRules = IndexRules(), keepAccessed: Bool = false) {
        self.fileURL = fileURL; self.rules = rules; self.keepAccessed = keepAccessed
        index = FileIndex(keepAccessed: keepAccessed)
    }

    /// Nothing queued or running (used by tests and by quitting).
    public var isIdle: Bool { lock.lock(); defer { lock.unlock() }; return pendingWork == 0 && pendingEvents.isEmpty }

    private func schedule(_ block: @escaping () -> Void) {
        lock.lock(); pendingWork += 1; lock.unlock()
        work.async { [weak self] in
            SystemLoad.lowerCurrentThread()
            block()
            guard let self else { return }
            self.lock.lock(); self.pendingWork -= 1; self.lock.unlock()
        }
    }

    private func updateStatus(_ f: (inout IndexStatus) -> Void) {
        lock.lock()
        f(&status)
        let queued = statusQueued
        statusQueued = true
        lock.unlock()
        if queued { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); self.statusQueued = false; let s = self.status; self.lock.unlock()
            self.onStatus?(s)
        }
    }

    // MARK: Start, sources

    public func start(sources: [IndexSource]) {
        guard !started else { return setSources(sources) }
        started = true
        stopFlag = false
        self.sources = sources.filter { allowRoot($0.path) }
        startTimers()
        schedule { [weak self] in self?.loadOrBuild() }
    }

    private func loadOrBuild() {
        updateStatus { $0.phase = .loading }
        do {
            let (loaded, saved) = try FileIndex.load(from: fileURL)
            useLoaded(loaded, saved: saved)
        } catch let e as FileIndex.LoadError {
            switch e {
            case .missing:
                buildAll(reason: L("First index"))
            case .damaged, .newerVersion:
                // Lesson: never stop at a damaged index. Try the backup copy, else build again; say so.
                let bad = fileURL.appendingPathExtension("damaged")
                try? FileManager.default.removeItem(at: bad)
                try? FileManager.default.moveItem(at: fileURL, to: bad)
                if let (b, saved) = try? FileIndex.load(from: FileIndex.backupURL(for: fileURL)) {
                    updateStatus { $0.message = L("The saved index was damaged, so its backup copy was used and brought up to date.") }
                    useLoaded(b, saved: saved)
                } else {
                    buildAll(reason: e == .newerVersion ? L("The index was written by a newer version") : L("The saved index was damaged"))
                    updateStatus { $0.message = L("The saved index was damaged, so it is being built again.") }
                }
            }
        } catch {
            buildAll(reason: error.localizedDescription)
        }
    }

    private func useLoaded(_ loaded: FileIndex, saved: Date) {
        if loaded.keepsAccessed != keepAccessed { loaded.write { loaded.setKeepsAccessed(keepAccessed) } }
        // Entries the rules now leave out (saved by an older version or under older rules) go before anything is
        // read again, so catching up never walks into them.
        let pruned = loaded.write { IndexWalker.prune(loaded, rules: rules) }
        if pruned > 0 && loaded.needsCompaction { loaded.write { loaded.compact() } }
        index = loaded
        savedGeneration = pruned > 0 ? -1 : loaded.generation
        markLayoutChanged()
        updateStatus { $0.lastSaved = saved; $0.items = loaded.liveCount; $0.phase = .catchingUp }
        reconcile(catchUp: true)
        updateStatus { $0.phase = .ready; $0.items = self.index.liveCount; $0.memoryBytes = self.index.memoryBytes }
    }

    private func buildAll(reason: String) {
        index.write { index.clear() }
        markLayoutChanged()
        updateStatus { $0.rebuildReason = reason; $0.lastBuilt = Date() }
        reconcile(catchUp: false)
        updateStatus { $0.phase = .ready; $0.items = self.index.liveCount; $0.memoryBytes = self.index.memoryBytes }
        saveNow()
        DispatchQueue.main.async { [weak self] in self?.onBuilt?() }
    }

    /// New settings or volumes: roots that are no longer wanted leave, new ones are indexed. The others are not
    /// touched (lesson: a new drive doesn't rebuild everything).
    public func setSources(_ s: [IndexSource]) {
        let wanted = s.filter { allowRoot($0.path) }
        schedule { [weak self] in
            guard let self else { return }
            let added = wanted.filter { w in !self.sources.contains { $0.path == w.path && $0.kind == w.kind } }
            self.sources = wanted
            self.reconcile(catchUp: false)
            if !added.isEmpty {
                let names = added.map { $0.label.isEmpty ? ($0.path as NSString).lastPathComponent : $0.label }.joined(separator: ", ")
                self.updateStatus { $0.message = Lf(L("Added %@ to the index without rebuilding the rest."), names) }
            }
            self.updateStatus { $0.phase = .ready; $0.items = self.index.liveCount; $0.memoryBytes = self.index.memoryBytes }
        }
    }

    /// Whether an index root is the one for a source. A file list's root is the folder its items share, so it is
    /// matched by the list file it came from.
    static func same(_ src: IndexSource, _ r: FileIndex.Root) -> Bool {
        guard src.kind == r.kind else { return false }
        return src.kind == .fileList ? r.volumeUUID == src.path : r.path == src.path
    }

    private func reconcile(catchUp: Bool) {
        let roots = index.read { index.roots }
        // Roots no longer wanted.
        for r in roots where !sources.contains(where: { IndexEngine.same($0, r) }) {
            stopWatching(r.path)
            if r.kind == .volume && !r.offline && !dropOffline {
                index.write { index.updateRoot(r.index) { $0.offline = true } }
                continue
            }
            if r.offline && r.kind == .volume && !dropOffline { continue }
            index.write { _ = index.remove(r.index) }
            noteRemoved()
        }
        for src in sources {
            if stopFlag { return }
            if let r = index.read({ index.roots.first { IndexEngine.same(src, $0) } }) {
                if src.kind == .fileList {
                    // A list is read again when its file changed since (or when loaded from a saved index).
                    lock.lock(); let stamp = listStamps[src.path]; lock.unlock()
                    if catchUp && IndexEngine.modified(src.path) != stamp {
                        index.write { _ = index.remove(r.index) }
                        noteRemoved()
                        loadFileList(src)
                    }
                    continue
                }
                if r.offline { index.write { index.updateRoot(r.index) { $0.offline = false } } }
                index.write { index.updateRoot(r.index) { $0.display = src.display; $0.label = src.label } }
                if catchUp || r.offline { catchUpRoot(r, src) }
                else if src.watch && !watchedRootPaths.contains(src.path) { watch(src, since: nil) }
                continue
            }
            addRoot(src)
        }
        updateStatus { s in
            s.unwatched = sources.filter { !$0.watch && $0.kind != .fileList }.map(\.display)
            s.offline = index.read { index.roots.filter(\.offline).map(\.display) }
        }
    }

    public var dropOffline = true

    private func addRoot(_ src: IndexSource) {
        if src.kind == .fileList { return loadFileList(src) }
        guard let top = DirectoryReader.entry(src.path), top.isFolder else {
            updateStatus { $0.message = Lf(L("“%@” isn't available, so it wasn't indexed."), src.display) }
            return
        }
        let startID = IndexWatcher.currentEventID
        let uuid = IndexWatcher.volumeUUID(for: src.path)
        let r = index.write { () -> UInt32 in
            let i = index.addRoot(path: src.path, display: src.display, kind: src.kind, label: src.label, subfolders: src.subfolders, modified: top.modified)
            index.updateRoot(i) { $0.volumeUUID = uuid; $0.lastEventID = startID; $0.lastScan = Date() }
            return i
        }
        if src.watch { watch(src, since: nil) }
        walk(r, src)
        noteTouched(r)
    }

    private func walk(_ root: UInt32, _ src: IndexSource) {
        let walker = makeWalker(for: src)
        let before = index.read { index.count }
        updateStatus { $0.phase = .indexing; $0.current = src.label.isEmpty ? src.display : src.label; $0.currentKind = src.kind; $0.progress = IndexWalker.Progress(); $0.progress.estimatedTotal = src.kind == .volume ? DirectoryReader.itemEstimate(src.path) : nil }
        let estimate = status.progress.estimatedTotal
        walker.onProgress = { [weak self] p in
            var q = p; q.estimatedTotal = estimate
            self?.updateStatus { $0.progress = q; $0.items = (self?.index.liveCount ?? 0) }
        }
        walker.walk(root, subfolders: src.subfolders)
        let unread = walker.unreadableFolders
        updateStatus { s in s.unreadable = Array((s.unreadable + unread).suffix(200)) }
        let after = index.read { index.count }
        changeDelta { d in for i in before..<after { d.touched.insert(UInt32(i)) } }
    }

    private func makeWalker(for src: IndexSource) -> IndexWalker {
        let w = IndexWalker(index: index, rules: rules)
        var devs: Set<Int32> = []
        if let e = DirectoryReader.entry(src.path) { devs.insert(e.device) }
        if src.path == "/", let d = DirectoryReader.entry("/System/Volumes/Data") { devs.insert(d.device) }
        w.devices = devs
        w.shouldStop = { [weak self] in self?.stopFlag ?? true }
        w.isBusy = { [weak self] in
            guard let self else { return false }
            if self.indexingPaused { return true }
            let busy = self.pauseWhenBusy && self.busyCheck()
            if busy != self.status.busyPaused { self.updateStatus { $0.busyPaused = busy } }
            return busy
        }
        w.noticed = status.phase == .ready || status.phase == .catchingUp ? FileIndex.stamp(Date()) : 0
        return w
    }

    private func catchUpRoot(_ r: FileIndex.Root, _ src: IndexSource) {
        let uuid = IndexWatcher.volumeUUID(for: src.path)
        if src.watch, r.lastEventID > 0, !uuid.isEmpty, uuid == r.volumeUUID {
            // FSEvents replays what changed since the saved id, then says "history done".
            watch(src, since: r.lastEventID)
        } else {
            if src.watch { watch(src, since: nil) }
            rescanRoot(r.index, src, fast: false)
        }
    }

    private func rescanRoot(_ root: UInt32, _ src: IndexSource, fast: Bool, retryUnread: Bool = false) {
        let w = makeWalker(for: src)
        w.retryUnread = retryUnread
        w.noticed = FileIndex.stamp(Date())
        updateStatus { $0.phase = .catchingUp; $0.current = src.display; $0.currentKind = src.kind }
        let r = w.rescan(root, deep: true, fast: fast)
        index.write { index.updateRoot(root) { $0.lastScan = Date() } }
        record(r.changes, r.touched)
        updateStatus { $0.phase = .ready; $0.items = self.index.liveCount }
    }

    // MARK: File lists

    /// When each file list in the index was last read (its modification date then): a changed list is read again.
    private var listStamps: [String: Date] = [:]
    private static func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    private func loadFileList(_ src: IndexSource) {
        lock.lock(); listStamps[src.path] = IndexEngine.modified(src.path); lock.unlock()
        updateStatus { $0.phase = .indexing; $0.current = src.label; $0.currentKind = .fileList }
        do {
            let entries = try FileList.read(URL(fileURLWithPath: src.path))
            let before = index.read { index.count }
            index.write { _ = FileList.add(entries, to: index, label: src.label, listPath: src.path, rootFrom: src.rootFrom, rootTo: src.rootTo) }
            let after = index.read { index.count }
            changeDelta { d in for i in before..<after { d.touched.insert(UInt32(i)) } }
        } catch {
            updateStatus { $0.message = Lf(L("The file list “%@” couldn't be read: %@"), src.label, error.localizedDescription) }
        }
    }

    // MARK: Watching

    private let watchLock = NSLock()

    private func watch(_ src: IndexSource, since: UInt64?) {
        stopWatching(src.path)
        let w = IndexWatcher(paths: [src.path], since: since, latency: latency, queue: events) { [weak self] evs in self?.received(evs, root: src.path) }
        watchLock.lock(); defer { watchLock.unlock() }
        if w.start() { watchers[src.path] = w }
    }

    private func stopWatching(_ path: String) {
        watchLock.lock()
        let w = watchers[path]
        watchers[path] = nil
        watchLock.unlock()
        w?.stop()
    }

    private var watchedRootPaths: [String] { watchLock.lock(); defer { watchLock.unlock() }; return Array(watchers.keys) }

    private func received(_ evs: [IndexWatcher.Event], root: String) {
        lock.lock()
        pendingEvents.append(contentsOf: evs.map { e in var x = e; x.path = root + "\u{0}" + e.path; return x })
        let need = !drainScheduled && !updatesPaused
        if need { drainScheduled = true }
        let pending = pendingEvents.count
        lock.unlock()
        if updatesPaused { updateStatus { $0.pendingUpdates = pending } }
        if need { schedule { [weak self] in self?.drain() } }
    }

    /// Applies gathered FSEvents: each changed folder is read again and compared with the index.
    private func drain() {
        lock.lock()
        let evs = pendingEvents
        pendingEvents = []
        drainScheduled = false
        lock.unlock()
        guard !evs.isEmpty else { return }
        var shallow: [String: Set<String>] = [:]
        var deep: [String: Set<String>] = [:]
        var maxID: [String: UInt64] = [:]
        var reals: [String: String] = [:]
        for e in evs {
            let parts = e.path.split(separator: "\u{0}", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let root = parts[0]
            var p = parts[1]
            if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            if root == "/" && p.hasPrefix("/System/Volumes/Data/") { p = String(p.dropFirst("/System/Volumes/Data".count)) }
            // Events name real paths (`/private/var/…`); the root may be indexed under a linked path (`/var/…`).
            let real = reals[root] ?? IndexEngine.realPath(root)
            reals[root] = real
            if real != root, p == real || p.hasPrefix(real + "/") { p = root + p.dropFirst(real.count) }
            if e.historyDone { continue }
            maxID[root] = max(maxID[root] ?? 0, e.id)
            // Changes in places the rules leave out (other apps' and macOS's private data, other people's homes, the
            // user's exclusions) are never read: they aren't indexed, and reading private data brings up a notice.
            if rules.excludes(path: p, below: root) { continue }
            if e.rootChanged { deep[root, default: []].insert(root); continue }
            if e.mustScanSubfolders || e.idsWrapped { deep[root, default: []].insert(p) } else { shallow[root, default: []].insert(p) }
        }
        var changes: [IndexWalker.Change] = []
        var touched: [UInt32] = []
        for root in Set(shallow.keys).union(deep.keys) {
            guard let src = sources.first(where: { $0.path == root }) else { continue }
            let w = makeWalker(for: src)
            w.noticed = FileIndex.stamp(Date())
            let isDeep = deep[root] != nil
            let all = (shallow[root] ?? []).union(deep[root] ?? [])
            for p in all.sorted() {
                guard let folder = nearestIndexedFolder(p, root: root) else { continue }
                // A folder macOS refused before isn't asked again by a change event (only by a rescan the user asks for),
                // unless it is in a place macOS doesn't protect and we may read it now (BUG 25: /Users/Shared).
                if index.read({ index.flagSet(folder).contains(.unread) && !index.flagSet(folder).contains(.root) })
                    && !PrivateData.mayRetryUnread(index.read { index.path(folder) }) { continue }
                let r = w.rescan(folder, deep: isDeep && (deep[root]?.contains(p) ?? false))
                changes += r.changes; touched += r.touched
            }
        }
        for (root, id) in maxID {
            if let r = index.read({ index.roots.first { $0.path == root } }) { index.write { index.updateRoot(r.index) { $0.lastEventID = max($0.lastEventID, id) } } }
        }
        record(changes, touched)
        if index.needsCompaction { index.write { index.compact() }; markLayoutChanged() }
        updateStatus { $0.items = self.index.liveCount; $0.memoryBytes = self.index.memoryBytes; if $0.phase == .catchingUp { $0.phase = .ready } }
    }

    static func realPath(_ p: String) -> String {
        guard let r = realpath(p, nil) else { return p }
        defer { free(r) }
        return String(cString: r)
    }

    private func nearestIndexedFolder(_ path: String, root: String) -> UInt32? {
        var p = path
        while true {
            if let i = index.read({ index.find(p) }), index.read({ index.isFolder(i) && index.isLive(i) }) { return i }
            if p == root || p == "/" || p.isEmpty { return index.read { index.find(root) } }
            p = (p as NSString).deletingLastPathComponent
        }
    }

    private func record(_ changes: [IndexWalker.Change], _ touched: [UInt32]) {
        let removed = changes.contains(where: { if case .deleted = $0 { return true }; return false })
        if !touched.isEmpty || removed { changeDelta { d in for t in touched { d.touched.insert(t) }; if removed { d.removed = true } } }
        if recordChanges && !changes.isEmpty { DispatchQueue.main.async { [weak self] in self?.onChanges?(changes) } }
    }

    private func noteTouched(_ i: UInt32) { changeDelta { $0.touched.insert(i) } }
    private func noteRemoved() { changeDelta { $0.removed = true } }
    private func markLayoutChanged() { changeDelta { $0.layoutChanged = true; $0.touched = [] } }

    /// Changes the gathered delta and schedules its delivery `refreshInterval` from now (once per batch).
    private func changeDelta(_ f: (inout IndexDelta) -> Void) {
        lock.lock()
        f(&delta)
        let arm = !deltaArmed
        deltaArmed = true
        let t = deltaTimer
        lock.unlock()
        if arm { t?.schedule(deadline: .now() + refreshInterval, repeating: .never, leeway: .milliseconds(100)) }
    }

    // MARK: Pausing, rescans, rebuilds

    /// Pause updates: changes are still watched and gathered, and applied when resumed.
    public func setUpdatesPaused(_ on: Bool) {
        lock.lock()
        updatesPaused = on
        let need = !on && !pendingEvents.isEmpty && !drainScheduled
        if need { drainScheduled = true }
        let pending = pendingEvents.count
        lock.unlock()
        updateStatus { $0.updatesPaused = on; $0.pendingUpdates = on ? pending : 0 }
        if need { schedule { [weak self] in self?.drain() } }
    }

    /// Pauses a running first index or rescan (it waits until resumed).
    public func setIndexingPaused(_ on: Bool) {
        indexingPaused = on
        updateStatus { $0.indexingPaused = on }
    }

    public func rebuild(reason: String) {
        schedule { [weak self] in
            guard let self else { return }
            for p in self.watchedRootPaths { self.stopWatching(p) }
            self.updateStatus { $0.message = L("Rebuilding the index…") }
            self.buildAll(reason: reason)
        }
    }

    /// Reads roots again (all, or the one at `path`); `fast` skips folders whose date didn't change. Asked by the
    /// user, so folders macOS refused before are tried again (after Full Disk Access was granted, say).
    public func rescan(_ path: String? = nil, fast: Bool = false) {
        schedule { [weak self] in
            guard let self else { return }
            for src in self.sources where path == nil || src.path == path {
                guard let r = self.index.read({ self.index.roots.first { IndexEngine.same(src, $0) } }) else { continue }
                if src.kind == .fileList {
                    self.index.write { _ = self.index.remove(r.index) }
                    self.noteRemoved()
                    self.loadFileList(src)
                } else {
                    self.rescanRoot(r.index, src, fast: fast, retryUnread: true)
                }
            }
            self.updateStatus { $0.phase = .ready; $0.message = L("Rescan finished.") }
        }
    }

    /// Reads these folders again at once (after the app changed files in them, or Refresh): no waiting for change
    /// events. Paths outside every indexed place are ignored.
    /// `deep` reads everything below each folder too, and tries folders left unread again (the user asked: Read
    /// from Disk Again on a folder, `run search rescan <folder>`).
    public func refresh(_ folders: [String], deep: Bool = false, done: (() -> Void)? = nil) {
        schedule { [weak self] in
            guard let self else { return }
            var changes: [IndexWalker.Change] = []
            var touched: [UInt32] = []
            for p in Set(folders).sorted() {
                guard let src = self.source(holding: p),
                      !self.rules.excludes(path: p, below: src.path),
                      let f = self.nearestIndexedFolder(p, root: src.path) else { continue }
                let w = self.makeWalker(for: src)
                w.noticed = FileIndex.stamp(Date())
                w.retryUnread = deep
                let r = w.rescan(f, deep: deep)
                changes += r.changes; touched += r.touched
            }
            self.record(changes, touched)
            self.updateStatus { $0.items = self.index.liveCount }
            if let done { DispatchQueue.main.async(execute: done) }
        }
    }

    /// The indexed place (not a file list) holding `path`, if any.
    /// The deepest one wins, so a disk indexed as its own place is used over "/" (fix round 6).
    public func source(holding path: String) -> IndexSource? {
        RescanTarget.holder(of: path, in: sources)
    }

    /// New exclusion rules or contents: the affected roots are read again and compared (a fast re-index instead of a
    /// rebuild; items now excluded leave, newly allowed ones arrive).
    public func reindex(rules newRules: IndexRules, keepAccessed newAccessed: Bool) {
        schedule { [weak self] in
            guard let self else { return }
            if newAccessed != self.keepAccessed {
                self.keepAccessed = newAccessed
                self.index.write { self.index.setKeepsAccessed(newAccessed) }
            }
            guard newRules != self.rules else { return }
            self.rules = newRules
            for src in self.sources where src.kind != .fileList {
                if let r = self.index.read({ self.index.roots.first { $0.path == src.path } }) { self.rescanRoot(r.index, src, fast: false) }
            }
            self.updateStatus { $0.message = L("The index follows the new settings.") }
        }
    }

    private func startTimers() {
        // One-shot, armed by the first change of a batch (changeDelta): an idle disk wakes nothing.
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .distantFuture, repeating: .never)
        t.setEventHandler { [weak self] in self?.deliverDelta() }
        t.resume()
        lock.lock(); deltaTimer = t; let pending = !delta.isEmpty; deltaArmed = pending; lock.unlock()
        if pending { t.schedule(deadline: .now() + refreshInterval, repeating: .never, leeway: .milliseconds(100)) }
        let s = DispatchSource.makeTimerSource(queue: .main)
        s.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(10))
        s.setEventHandler { [weak self] in self?.scheduledWork() }
        s.resume()
        scheduleTimer = s
    }

    /// Delivers gathered changes now (the timer does this every second).
    public func deliverDelta() {
        lock.lock()
        let d = delta
        delta = IndexDelta()
        deltaArmed = false
        lock.unlock()
        if !d.isEmpty { onDelta?(d) }
    }

    public var dailySave = true

    /// Runs the minute's scheduled work now (rescans that are due, changed file lists, the daily save).
    public func checkNow() { scheduledWork() }

    private func scheduledWork() {
        let roots = index.read { index.roots }
        for src in sources where src.schedule.kind != .never {
            guard let r = roots.first(where: { $0.path == src.path }), src.schedule.isDue(lastScan: r.lastScan) else { continue }
            schedule { [weak self] in self?.rescanRoot(r.index, src, fast: true) }
        }
        // File lists in the index are watched: a list saved again (or replaced) is read again.
        for src in sources where src.kind == .fileList {
            lock.lock(); let stamp = listStamps[src.path]; lock.unlock()
            if let now = IndexEngine.modified(src.path), now != stamp { rescan(src.path) }
        }
        if dailySave, let saved = status.lastSaved, Date().timeIntervalSince(saved) > 86400 { save() }
    }

    // MARK: Saving, stopping

    public func save(_ done: (() -> Void)? = nil) {
        schedule { [weak self] in
            self?.saveNow()
            if let done { DispatchQueue.main.async(execute: done) }
        }
    }

    /// The index generation last saved (or loaded unchanged): an unchanged index isn't written again.
    private var savedGeneration = -1

    private func saveNow() {
        if index.needsCompaction { index.write { index.compact() }; markLayoutChanged() }
        let generation = index.read { index.generation }
        if generation == savedGeneration && FileManager.default.fileExists(atPath: fileURL.path) { return }
        do {
            try index.save(to: fileURL)
            savedGeneration = generation
            updateStatus { $0.lastSaved = Date(); $0.problem = "" }
        } catch {
            updateStatus { $0.problem = Lf(L("The index couldn't be saved in %@: %@"), self.fileURL.deletingLastPathComponent().path, error.localizedDescription) }
        }
    }

    /// Stops watching and indexing; saves when asked (quitting). Blocks until the queue is done.
    public func stop(save: Bool) {
        stopFlag = true
        for p in watchedRootPaths { stopWatching(p) }
        lock.lock(); let dt = deltaTimer; deltaTimer = nil; deltaArmed = false; lock.unlock()
        dt?.cancel()
        scheduleTimer?.cancel(); scheduleTimer = nil
        work.sync {}
        if save && started { stopFlag = false; work.sync { self.saveNow() }; stopFlag = true }
        started = false
        updateStatus { $0.phase = .stopped }
    }

    /// Waits for FSEvents gathered so far to arrive (tests).
    public func flushEvents() {
        watchLock.lock(); let ws = Array(watchers.values); watchLock.unlock()
        for w in ws { w.flush() }
    }
    public var watchedPaths: [String] { watchedRootPaths.sorted() }
}
