import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// Disk Space: a space map of disks and folders, a duplicate and similar-photo finder, a junk cleaner, and an
/// uninstaller that finds an app's leftovers (also when the app was dragged to the Trash in Finder).
final class DiskTool: ObservableObject, ToolModule {
    let id = "disk"
    let model: AppModel
    weak var controller: AppController?
    var reregister: (() -> Void)?

    @Published private(set) var settings: DiskSettings
    @Published var state = DiskState()
    @Published private(set) var documents: [SpaceDocument] = []
    @Published var status = ""
    private(set) var active = false
    let jobs = DiskJobs()
    lazy var dupes = DupSession(tool: self)
    lazy var cleaner = CleanerSession(tool: self)
    lazy var uninstaller = UninstallSession(tool: self)
    /// Items this app moved to the Trash (the Trash watcher ignores them).
    var ownTrashing: Set<String> = []
    /// Items cut in a space window: Paste moves them.
    var cutPaths: [String] = []
    lazy var watcher = DupWatcher(tool: self)
    lazy var check = OverallCheckSession(tool: self)
    lazy var filterEditor = FilterEditorModel(tool: self)
    private var undoStack: [[(URL, URL)]] = []
    private var trashWatch: DispatchSourceFileSystemObject?
    private var trashSeen: Set<String> = []
    private var observers: [NSObjectProtocol] = []
    private var subscriptions: Set<AnyCancellable> = []
    private var lastParts: [Bool] = []
    private var rootScan: (doc: SpaceDocument, file: URL, timer: Timer?)?

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("disk", default: DiskSettings())
        model.$settings.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.partsChanged() } }.store(in: &subscriptions)
    }

    // MARK: Files

    var folder: URL { model.dataFolder.appendingPathComponent("Disk Space") }
    var stateURL: URL { folder.appendingPathComponent("state.json") }
    var hashCacheURL: URL { model.dataFolder.appendingPathComponent(AppModel.diskCacheFolder).appendingPathComponent("fingerprints.json") }
    var resultsFolder: URL { folder.appendingPathComponent("Results") }

    func saveState() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        if let d = try? e.encode(state) { System.writeOwn(d, to: stateURL) }
    }

    func partOn(_ p: String) -> Bool {
        guard let part = descriptor.parts.first(where: { $0.id == p }) else { return true }
        return ToolStates.isPartEnabled(part, of: descriptor, in: model.settings)
    }

    func menuChanged() { objectWillChange.send() }

    func partsChanged() {
        guard active else { return }
        watcher.sync()
        let now = descriptor.parts.map { partOn($0.id) }
        guard now != lastParts else { return }
        lastParts = now
        syncTrashWatch()
        reregister?()
    }

    // MARK: Settings

    func save(_ s: DiskSettings) {
        let old = settings
        settings = s
        model.saveToolSettings(id, s)
        if old.space != s.space { documents.forEach { $0.objectWillChange.send() } }
        if old.duplicates != s.duplicates { dupes.objectWillChange.send() }
        if old.duplicates.watcherOn != s.duplicates.watcherOn || old.duplicates.watcherFolders != s.duplicates.watcherFolders { watcher.stop(); watcher.sync() }
    }
    func update(_ f: (inout DiskSettings) -> Void) { var s = settings; f(&s); if s != settings { save(s) } }

    func reloadFromStore() {
        let fresh = model.toolSettings(id, default: DiskSettings())
        if fresh != settings { save(fresh) }
    }

    // MARK: Starting and stopping

    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on {
            settings = model.toolSettings(id, default: DiskSettings())
            state = DiskState.decode(try? Data(contentsOf: stateURL))
            lastParts = descriptor.parts.map { partOn($0.id) }
            syncTrashWatch()
            watcher.sync()
            observers.append(NotificationCenter.default.addObserver(forName: AppModel.toolSettingsReloaded, object: model, queue: .main) { [weak self] _ in self?.reloadFromStore() })
            checkReminder()
        } else {
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers = []
            documents.forEach { $0.stop() }
            dupes.stop(); cleaner.stop(); uninstaller.stop(); watcher.stop(); check.stop()
            for d in documents { controller?.windows.forget(windowName(d)) }
            documents = []
            for n in ["disk-dupes", "disk-cleaner", "disk-uninstaller"] { controller?.windows.forget(n) }
            trashWatch?.cancel(); trashWatch = nil
            saveState()
        }
        reregister?()
    }

    var busyDescription: String? {
        if documents.contains(where: \.isScanning) { return L("A disk scan is running.") }
        if dupes.isBusy { return L("A duplicate search or removal is running.") }
        if cleaner.isBusy { return L("The cleaner is working.") }
        if documents.contains(where: { !$0.collector.isEmpty }) { return L("Items are gathered in the collector but not deleted yet.") }
        return nil
    }

    // MARK: Scanning

    /// A scanner set up from the settings; the self-test refuses every place outside its scratch folder.
    func makeScanner() -> SpaceScanner {
        var o = SpaceScanner.Options()
        o.pauseWhenBusy = settings.pauseWhenBusy
        let s = SpaceScanner(options: o)
        s.allowRoot = { System.allowedScanRoot($0) }
        if System.selfTest { s.busyCheck = { false }; s.reportInterval = 0.05 }
        else if !settings.pauseWhenBusy { s.busyCheck = { false } }
        return s
    }

    func addDocument(_ d: SpaceDocument) { documents.append(d) }

    func windowName(_ d: SpaceDocument) -> String { "disk-space-" + d.id }

    /// Opens a space window: the start screen, or a scan of the given places.
    @discardableResult
    func openSpace(_ places: [String] = [], newWindow: Bool = false) -> SpaceDocument {
        let doc: SpaceDocument
        if !newWindow, let d = documents.first(where: { $0.phase == .start }) ?? (places.isEmpty ? documents.last : nil) { doc = d }
        else { doc = SpaceDocument(tool: self); documents.append(doc) }
        show(doc)
        if !places.isEmpty { doc.scan(places) }
        return doc
    }

    func show(_ doc: SpaceDocument) {
        guard let c = controller else { return }
        let name = windowName(doc)
        _ = c.windows.show(name, title: L("Disk Space"), size: CGSize(width: 1180, height: 760), min: CGSize(width: 720, height: 480)) {
            SpaceWindowView(doc: doc, tool: self)
        }
        c.windows.shouldClose[name] = { [weak self, weak doc] in
            guard let self, let doc else { return true }
            if doc.isScanning {
                let a = System.ask("disk.close-scanning", title: L("Stop the scan and close?"), text: L("The scan so far is lost."), buttons: [L("Close"), L("Cancel")])
                if a != 0 { return false }
            }
            doc.stop()
            DispatchQueue.main.async { self.closed(doc) }
            return true
        }
    }

    func closed(_ doc: SpaceDocument) {
        controller?.windows.forget(windowName(doc))
        documents.removeAll { $0 === doc }
    }

    /// After a rescan, older windows of the same places close (when chosen in the settings).
    func closeOtherDocuments(showing roots: [String], except doc: SpaceDocument) {
        for d in documents where d !== doc && d.roots == roots && !d.isScanning { closed(d) }
    }

    func openSaved(_ url: URL) {
        let doc = SpaceDocument(tool: self)
        documents.append(doc)
        show(doc)
        doc.load(url)
    }

    /// Scans again as administrator (WizTreeMac's way: the scanner itself relaunched with rights after macOS's
    /// password prompt). Only when the user asks; never in the self-test beyond recording the command.
    func scanAsAdmin(_ doc: SpaceDocument) {
        guard !doc.roots.isEmpty, !doc.isScanning else { return }
        if !state.adminBannerShown {
            let a = System.ask("disk.admin-scan", title: L("Scan as administrator?"),
                               text: L("macOS asks for your password. The scan then also counts folders your account can't open (other users, system data). It reads names and sizes only and changes nothing."),
                               buttons: [L("Continue"), L("Cancel")], style: .informational)
            if a != 0 { return }
            state.adminBannerShown = true; saveState()
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("gw-rootscan-\(UUID().uuidString).\(SpaceArchive.fileExtension)")
        let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let cmd = ([exe, "--scan-as-root"] + doc.roots + ["--out", out.path, "--owner", String(getuid())]).map(q).joined(separator: " ") + " >/dev/null 2>&1 &"
        switch System.runAsAdmin(cmd, reason: L("Grabwell Toolbox wants to scan the whole disk.")) {
        case .failure(let e):
            doc.message = e.cancelled ? L("Not scanned as administrator.") : e.message
        case .success:
            doc.message = L("Scanning as administrator… the results open here when done.")
            let timer = System.selfTest ? nil : Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.checkRootScan() }
            rootScan = (doc, out, timer)
        }
    }

    func checkRootScan() {
        guard let r = rootScan, FileManager.default.fileExists(atPath: r.file.path) else { return }
        r.timer?.invalidate()
        rootScan = nil
        r.doc.load(r.file)
        r.doc.tree?.comment = "admin"
        r.doc.computeHidden()
        try? FileManager.default.removeItem(at: r.file)
    }

    // MARK: Undo of trashing

    func pushUndo(_ moves: [(URL, URL)]) { undoStack.append(moves); if undoStack.count > 20 { undoStack.removeFirst() } }
    var canUndo: Bool { !undoStack.isEmpty }
    /// Puts the last batch back from the Trash where it came from.
    @discardableResult
    func popUndo() -> [(URL, URL)] {
        guard let last = undoStack.popLast() else { return [] }
        var back: [(URL, URL)] = []
        for (orig, trashed) in last {
            do { try System.moveItem(trashed, to: orig); back.append((orig, trashed)); ownTrashing.remove(orig.path) } catch { status = error.localizedDescription }
        }
        return back
    }

    // MARK: The Trash watcher (leftovers of apps trashed in Finder)

    var trashFolder: URL {
        if System.selfTest, let r = System.scratchRoot { return r.appendingPathComponent(".Trash-test") }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash")
    }

    func syncTrashWatch() {
        let on = active && partOn("trashwatch")
        if !on { trashWatch?.cancel(); trashWatch = nil; return }
        guard trashWatch == nil else { return }
        // Only items trashed from now on can be told apart.
        ownTrashing = []
        trashSeen = Set((try? FileManager.default.contentsOfDirectory(atPath: trashFolder.path)) ?? [])
        if System.selfTest { System.record("watch trash"); return }
        let fd = open(trashFolder.path, O_EVTONLY)
        guard fd >= 0 else { status = L("The Trash can't be watched without Full Disk Access."); return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in self?.trashChanged() }
        src.setCancelHandler { close(fd) }
        src.resume()
        trashWatch = src
    }

    /// New items in the Trash: apps trashed by hand get their leftovers offered (updates and our own trashing don't).
    func trashChanged() {
        let now = Set((try? FileManager.default.contentsOfDirectory(atPath: trashFolder.path)) ?? [])
        let added = now.subtracting(trashSeen)
        trashSeen = now
        for name in added.sorted() where name.lowercased().hasSuffix(".app") {
            let path = trashFolder.appendingPathComponent(name).path
            guard case .success(let item) = RemovableItem.read(path) else { continue }
            let elsewhere = System.selfTest ? System.stubInstalledApps.contains { $0.bundleID == item.bundleID }
                : NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID).map { !$0.path.hasPrefix(trashFolder.path) } ?? false
            let own = Set(ownTrashing.map { ($0 as NSString).lastPathComponent })
            // Each of our own trashings is recognised once.
            if let mine = ownTrashing.first(where: { ($0 as NSString).lastPathComponent == name }) { ownTrashing.remove(mine) }
            let d = TrashWatch.decide(path: path, bundleID: item.bundleID, uninstallerOpen: controller?.windows.isVisible("disk-uninstaller") == true,
                                      ownTrashing: own, installedElsewhere: elsewhere, watcherOn: partOn("trashwatch"))
            guard d == .offer else { continue }
            let found = uninstaller.leftovers(for: item).filter { $0.group != .bundle }
            guard !found.isEmpty else { continue }
            uninstaller.offerTrashed(item, leftovers: found)
            System.notify(Lf(L("%@ left files behind"), item.name),
                          body: Lf(L("%d related items (%@). Open the uninstaller to review them."), found.count, SizeText.format(found.reduce(0) { $0 + $1.size })))
        }
    }

    // MARK: Windows

    func openDuplicates() {
        guard let c = controller else { return }
        dupes.restoreIfWanted()
        _ = c.windows.show("disk-dupes", title: L("Duplicates"), size: CGSize(width: 1040, height: 700), min: CGSize(width: 680, height: 460)) { DuplicatesView(session: self.dupes) }
        c.windows.shouldClose["disk-dupes"] = { [weak self] in
            guard let self else { return true }
            if self.dupes.isBusy {
                let a = System.ask("disk.dupes-close", title: L("Stop and close?"), text: L("The search or removal in progress stops."), buttons: [L("Close"), L("Cancel")])
                if a != 0 { return false }
                self.dupes.cancel(asked: true)
            }
            self.dupes.saveSession()
            return true
        }
    }

    /// The filter library and rule editor.
    func openFilterEditor(selecting id: String? = nil) {
        guard let c = controller else { return }
        if let id, filterEditor.draft == nil || !filterEditor.isDirty { filterEditor.selectedID = id; filterEditor.draft = settings.space.filters.filter(id) }
        _ = c.windows.show("disk-filters", title: L("Filters"), size: CGSize(width: 820, height: 480), min: CGSize(width: 660, height: 360)) { SpaceFilterEditor(model: self.filterEditor) }
    }

    func openCleaner() {
        guard let c = controller else { return }
        _ = c.windows.show("disk-cleaner", title: L("Cleaner"), size: CGSize(width: 980, height: 680), min: CGSize(width: 640, height: 460)) { CleanerView(session: self.cleaner) }
    }

    func openUninstaller(_ paths: [String] = []) {
        guard let c = controller else { return }
        let firstOpen = !c.windows.isVisible("disk-uninstaller")
        if firstOpen && paths.isEmpty && uninstaller.view == .list && uninstaller.items.isEmpty { uninstaller.view = settings.uninstaller.startView == .dropZone ? .drop : .list }
        _ = c.windows.show("disk-uninstaller", title: L("Uninstaller"), size: CGSize(width: 900, height: 640), min: CGSize(width: 600, height: 440)) { UninstallerView(session: self.uninstaller) }
        if !paths.isEmpty { uninstaller.add(paths) }
    }

    /// Files and folders opened with the app or from Finder: folders are scanned, apps go to the uninstaller,
    /// saved scans open.
    func openFiles(_ urls: [URL]) {
        let saved = urls.filter { [SpaceArchive.fileExtension, "csv"].contains($0.pathExtension.lowercased()) }
        saved.forEach { openSaved($0) }
        let apps = urls.filter { if case .success = RemovableItem.kind(ofPath: $0.path) { return true }; return false }
        if !apps.isEmpty { openUninstaller(apps.map(\.path)) }
        let folders = urls.filter { u in !saved.contains(u) && !apps.contains(u) && (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        if !folders.isEmpty { openSpace(folders.map(\.path), newWindow: true) }
    }

    /// Cleanup reminders (asked for in the settings; off by default).
    func checkReminder() {
        let r = settings.cleaner.reminder
        guard r != .never, r.isDue(last: state.lastReminder ?? state.lastCleanup) else { return }
        state.lastReminder = Date(); saveState()
        System.notify(L("Time for a clean-up"), body: L("Open the Cleaner to see what can go."))
    }

    // MARK: Menu, commands, settings page

    func menuItems() -> [NSMenuItem] {
        var out: [NSMenuItem] = [ClosureMenuItem(title: L("Disk Space Map…")) { [weak self] in self?.openSpace() }]
        if partOn("duplicates") { out.append(ClosureMenuItem(title: L("Find Duplicates…")) { [weak self] in self?.openDuplicates() }) }
        if partOn("cleaner") {
            out.append(ClosureMenuItem(title: L("Cleaner…")) { [weak self] in self?.openCleaner() })
            out.append(ClosureMenuItem(title: L("Overall Check…")) { [weak self] in self?.openCleaner(); self?.cleaner.page = .check; self?.check.run() })
        }
        if partOn("duplicates"), let w = watcher.menuItem() { out.append(w) }
        if partOn("uninstaller") { out.append(ClosureMenuItem(title: L("Uninstall Apps…")) { [weak self] in self?.openUninstaller() }) }
        if let s = documents.first(where: \.isScanning) {
            let i = NSMenuItem(title: Lf(L("Scanning %@: %d files"), s.title, s.progress.files), action: nil, keyEquivalent: "")
            i.isEnabled = false
            out.append(i)
        }
        return out
    }

    func settingsContent() -> AnyView { AnyView(DiskSettingsPage(tool: self)) }

    var commands: [ShortcutCommand] {
        var out = [ShortcutCommand(id: "disk.map", title: L("Open the disk space map"), owner: id),
                   ShortcutCommand(id: "disk.scanhome", title: L("Scan the home folder"), owner: id),
                   ShortcutCommand(id: "disk.scanstartup", title: L("Scan the startup disk"), owner: id)]
        if partOn("duplicates") { out.append(ShortcutCommand(id: "disk.dupes", title: L("Find duplicates"), owner: id)) }
        if partOn("cleaner") {
            out.append(ShortcutCommand(id: "disk.cleaner", title: L("Open the cleaner"), owner: id))
            out.append(ShortcutCommand(id: "disk.check", title: L("Run the overall check"), owner: id))
        }
        if partOn("uninstaller") { out.append(ShortcutCommand(id: "disk.uninstall", title: L("Open the uninstaller"), owner: id)) }
        return out
    }

    func perform(_ commandID: String) {
        switch commandID {
        case "disk.map": openSpace()
        case "disk.scanhome": openSpace([NSHomeDirectory()], newWindow: true)
        case "disk.scanstartup": openSpace(["/"], newWindow: true)
        case "disk.dupes": openDuplicates()
        case "disk.cleaner": openCleaner()
        case "disk.check": openCleaner(); cleaner.page = .check; check.run()
        case "disk.uninstall": openUninstaller()
        default: break
        }
    }

    /// Finder's right-click items.
    func perform(finder command: String, paths: [String]) {
        switch command {
        case "diskmap": openSpace(paths, newWindow: true)
        case "dupes":
            openDuplicates()
            for p in paths { dupes.addFolder(p) }
        case "uninstall": openUninstaller(paths)
        default: break
        }
    }

    var openWindow: (() -> Void)? { { [weak self] in self?.openSpace() } }
    var menuBarText: String? { nil }

    /// Command-line and link actions inside the app (scans that need a window).
    func run(_ action: String, arguments: [String]) throws -> String {
        // Positional arguments arrive as arg00=… from the command line (BUG 29: the prefix was taken as the path).
        let positional = RunArguments(arguments).words.map { ($0 as NSString).expandingTildeInPath }
        switch action {
        case "open":
            guard let p = positional.first else { openSpace(); return "" }
            openSpace([p], newWindow: true); return ""
        case "uninstall":
            openUninstaller(positional); return ""
        case "dupes":
            openDuplicates()
            for p in positional { dupes.addFolder(p) }
            return ""
        case "status":
            let running = documents.filter(\.isScanning).map { Lf(L("Scanning %@: %d files, %d folders"), $0.title, $0.progress.files, $0.progress.folders) }
            let last = documents.last(where: { $0.tree != nil }).flatMap { $0.tree.map { DiskCLI.summary($0, style: settings.space.sizeStyle) } }
            return (running + [last ?? L("No scan open.")]).joined(separator: "\n")
        default:
            throw ToolError(message: Lf(L("Disk Space has no action “%@” in the app."), action))
        }
    }

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "disk.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("map", L("Space map: treemap or sunburst, colours"), ["treemap", "sunburst", "colour", "cushion", "palette", "map"]),
            e("sizes", L("Sizes: units and space on disk"), ["size", "unit", "allocated", "logical", "decimal", "binary"]),
            e("tree", L("Folder tree: loose files, bars, tooltips"), ["tree", "bar", "tooltip", "loose files", "packages"]),
            e("deleting", L("Deleting from the space map"), ["delete", "trash", "confirm", "freed"]),
            e("filters", L("Space map filters"), ["filter", "exclude", "cloud", "hard link"]),
            e("scanning", L("Scanning: admin, changes, busy Mac"), ["admin", "root", "watch", "rescan", "busy", "pause"]),
            e("duplicates", L("Duplicates: match type, kept copy, removal"), ["duplicate", "similar", "photo", "music", "hash", "kept copy", "reference"]),
            e("exclusions", L("Duplicates: exclusion rules"), ["exclude", "rule", "wildcard"]),
            e("cleaner", L("Cleaner: junk categories and reminders"), ["junk", "cache", "logs", "clean", "reminder"]),
            e("uninstaller", L("Uninstaller: protected apps, Trash watcher"), ["uninstall", "leftovers", "protect", "trash", "app"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(DiskSettings()) ?? [:] }
    func resetSettings() { save(DiskSettings()) }
}

/// At most two scans at once, and one at a time per disk (two scans of the same disk only slow each other).
final class DiskJobs {
    private var running: [String] = []
    private var waiting: [(String, (@escaping () -> Void) -> Void)] = []
    var maxRunning = 2
    var runningCount: Int { running.count }
    var waitingCount: Int { waiting.count }

    func run(device: String, _ job: @escaping (@escaping () -> Void) -> Void) {
        waiting.append((device, job))
        next()
    }

    private func next() {
        while running.count < maxRunning, let i = waiting.firstIndex(where: { !running.contains($0.0) }) {
            let (device, job) = waiting.remove(at: i)
            running.append(device)
            job { [weak self] in
                guard let self else { return }
                if let k = self.running.firstIndex(of: device) { self.running.remove(at: k) }
                self.next()
            }
        }
    }
}

extension System {
    /// Scanners, collectors and cleaners may only start in the scratch folder during the self-test (never `/` or the
    /// home folder); in the app anywhere.
    static func allowedScanRoot(_ path: String) -> Bool {
        guard selfTest else { return true }
        return isScratch(URL(fileURLWithPath: path).appendingPathComponent("x")) && path != "/" && path != NSHomeDirectory()
    }
}
