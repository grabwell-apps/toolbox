import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// What a restore did, shown on the page (and in a notification when windows couldn't be placed).
struct RestoreReport: Equatable {
    struct Item: Equatable, Hashable { var app: String; var label: String; var reason: String }
    var date: Date
    var reason: String
    var placed: Int
    var adapted: Int
    /// Matched but wouldn't land in place.
    var unplaced: [Item]
    /// Saved windows with no open window (app closed, window on another Space).
    var notFound: [Item]
    /// Already where they belong: nothing moved (BUG 52: these were counted as "put back").
    var inPlace = 0
    var summary: String {
        if placed == 0 && inPlace == 0 && adapted == 0 && unplaced.isEmpty {
            // Run 12 read "Calculator opened: 0 windows put back." when no place was known at all.
            return Lf(L("%@: no remembered place, nothing to put back."), reason)
        }
        if placed == 0 && inPlace > 0 && adapted == 0 && unplaced.isEmpty {
            return Lf(L("%@: nothing to move (%d windows already in place)."), reason, inPlace)
        }
        var s = Lf(L("%@: %d windows put back"), reason, placed)
        if inPlace > 0 { s += ", " + Lf(L("%d already in place"), inPlace) }
        if adapted > 0 { s += ", " + Lf(L("%d moved from a display that isn't connected"), adapted) }
        if !unplaced.isEmpty { s += ", " + Lf(L("%d couldn't be placed"), unplaced.count) }
        return s + "."
    }
}

/// Workspaces and display restore: named sets of apps launched into their places, saved window positions per display
/// setup (with profiles), and windows put back after display changes, sleep and app launches. Every window move goes
/// through `System.setFrame`; apps are launched through `System.launchApp`.
final class WorkspacesTool: ObservableObject, ToolModule {
    let id = "workspaces"
    let model: AppModel
    weak var controller: AppController?
    var reregister: (() -> Void)?

    @Published var settings: WorkspacesSettings
    @Published private(set) var library = WorkspaceLibrary()
    @Published private(set) var displays: [DisplayInfo] = []
    /// Shown on the page and in the editor.
    @Published var status = ""
    /// Problem bars of the editor's overview.
    @Published var loadProblem: String?
    @Published var saveProblem: String?
    @Published var changedOnDisk = false
    @Published var lastRestore: RestoreReport?
    @Published var session: LaunchSession?

    lazy var editor = WorkspacesEditorController(tool: self)
    lazy var capture = CaptureController(tool: self)
    lazy var setups = DisplaySetupsController(tool: self)
    lazy var chooser = ProfileChooser(tool: self)
    private(set) var active = false
    let displayWatch = DisplayChangeWatch(settle: 1.5, stableCheck: true)
    let windowWatch = NewWindowWatch()
    /// While displays change, after sleep and during a restore, positions aren't remembered (they would record the
    /// places macOS pushed windows to).
    private(set) var frozen = false
    private var trackTimer: Repeater?
    /// Cheap looks at where the window server has windows (no Accessibility), between the half-minute remembers.
    private var layoutTimer: Repeater?
    private var layoutSignature: Int?
    private var layoutDirty = false
    private var sleepSnapshot: (displays: [DisplayInfo], windows: [SavedWindow])?
    /// Where windows were during normal use (refreshed on app switches and every 30 s, not while displays change or
    /// the Mac sleeps): what the wake puts back.
    private(set) var runningSnapshot: WindowSet?
    private var lastSnapshot = Date.distantPast
    /// One restore per real display change or wake (see `RestoreGate`).
    private(set) var gate = RestoreGate()
    private var wakeTimer: Repeater?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var watcher: DispatchSourceFileSystemObject?
    private var lastWritten: Data?
    private var subscriptions: Set<AnyCancellable> = []
    /// Apps launched in the last few seconds (their first windows are restored).
    private var justLaunched: [String: Date] = [:]
    private var appRestoreQueued: Set<String> = []
    /// Command-line requests waiting for a launch result: request id → session.
    private var waitingRequests: [String: String] = [:]

    /// Seconds between automatic remembers of window positions.
    static let rememberInterval: TimeInterval = 30
    static let launchMemory: TimeInterval = 10
    /// Seconds between looks at the window server's window places. A change that has held for one look is
    /// remembered, so an app quit soon after its window moved opens again where it was (BUG 52 in run 12: with only
    /// the half-minute remember, a move followed by a quick ⌘Q was never seen).
    static let layoutCheckInterval: TimeInterval = 3

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("workspaces", default: WorkspacesSettings())
        library = loadLibrary()
        model.$settings.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.partsChanged() } }.store(in: &subscriptions)
    }

    // MARK: Parts

    static var parts: [ToolPart] { ToolCatalog.tool("workspaces")?.parts ?? [] }

    func partOn(_ p: String) -> Bool {
        guard let part = WorkspacesTool.parts.first(where: { $0.id == p }) else { return false }
        return active && ToolStates.isPartEnabled(part, of: descriptor, in: model.settings)
    }

    private var lastParts: [Bool] = []
    private func partsChanged() {
        guard active else { return }
        let now = WorkspacesTool.parts.map { partOn($0.id) }
        guard now != lastParts else { return }
        lastParts = now
        updateWatches()
        reregister?()
    }

    // MARK: Settings and the workspaces file

    func save(_ s: WorkspacesSettings) {
        let watch = s.restoreOnAppLaunch != settings.restoreOnAppLaunch || s.rememberAutomatically != settings.rememberAutomatically
            || s.settleDelay != settings.settleDelay
        settings = s
        model.saveToolSettings(id, s)
        if watch { updateWatches() }
    }

    func update(_ change: (inout WorkspacesSettings) -> Void) {
        var s = settings
        change(&s)
        if s != settings { save(s) }
    }

    var libraryURL: URL { model.dataFolder.appendingPathComponent(WorkspaceLibrary.folder).appendingPathComponent(WorkspaceLibrary.fileName) }

    private func loadLibrary() -> WorkspaceLibrary {
        let data = try? Data(contentsOf: libraryURL)
        lastWritten = data
        do {
            let lib = try WorkspaceLibrary.read(data)
            loadProblem = nil
            return lib
        } catch {
            loadProblem = error.localizedDescription
            model.log.log("Workspaces: \(error.localizedDescription)")
            return WorkspaceLibrary()
        }
    }

    /// "Try again" on the overview's problem bar; the damaged file is kept as a copy when the user starts over.
    func retryLoad() { library = loadLibrary() }

    func startOver() {
        let copy = libraryURL.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: libraryURL, to: copy)
        library = WorkspaceLibrary()
        loadProblem = nil
        writeLibrary()
        model.log.log("Workspaces: damaged file kept as \(copy.lastPathComponent), started over")
    }

    /// Changes the library and saves it at once.
    func change(_ f: (inout WorkspaceLibrary) -> Void) {
        guard loadProblem == nil else { saveProblem = L("Couldn't save your workspace changes while the file can't be read. Try again first."); return }
        var l = library
        f(&l)
        guard l != library else { return }
        library = l
        writeLibrary()
    }

    func writeLibrary() {
        let data = library.encoded()
        do {
            try FileManager.default.createDirectory(at: libraryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: libraryURL, options: .atomic)
            lastWritten = data
            saveProblem = nil
            backUpAutomatically(data)
        } catch {
            saveProblem = L("Couldn't save your workspace changes. Try again.")
            model.log.log("Workspaces: save failed: \(error.localizedDescription)")
        }
    }

    private func watchLibrary() {
        let folder = libraryURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in self?.fileChanged() }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    /// The file changed outside the app (an import, the command line, a hand edit, another Mac's sync). While a
    /// workspace has unsaved edits, changes to other workspaces are taken in; a change to the one being edited raises
    /// the "changed on disk" bar.
    func fileChanged() {
        let data = try? Data(contentsOf: libraryURL)
        guard data != lastWritten else { return }
        if editor.hasUnsavedEdits {
            if let d = editor.draft, let disk = try? WorkspaceLibrary.read(data),
               editor.isNew || !WorkspaceLibrary.changedOnDisk(original: editor.original, disk: disk, id: d.id) {
                library = disk
                lastWritten = data
                return
            }
            changedOnDisk = true
            return
        }
        reloadFromDisk()
    }

    /// Before Save or Delete: compares the workspace with the file. True (and the bar shows) when it changed there;
    /// otherwise other workspaces' outside changes are taken in first, so saving keeps them.
    func checkChangedOnDisk(original: Workspace?, id: String) -> Bool {
        let data = try? Data(contentsOf: libraryURL)
        guard data != lastWritten, let disk = try? WorkspaceLibrary.read(data) else { return false }
        if WorkspaceLibrary.changedOnDisk(original: original, disk: disk, id: id) {
            changedOnDisk = true
            model.log.log("Workspaces: the workspace changed on disk while it was being edited; save waits")
            return true
        }
        library = disk
        lastWritten = data
        return false
    }

    /// Automatic copies of the saved positions and workspaces (at most one an hour, the newest 10 kept) in the data
    /// folder's "Automatic backups", besides the manual backup.
    private func backUpAutomatically(_ data: Data) {
        let folder = model.dataFolder.appendingPathComponent(AppModel.autoBackupFolder)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let plan = AutoBackups.plan(base: "workspaces", existing: names, now: Date())
        guard let name = plan.write else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            for old in plan.remove { try? FileManager.default.removeItem(at: folder.appendingPathComponent(old)) }
        } catch {
            model.log.log("Workspaces: automatic backup failed: \(error.localizedDescription)")
        }
    }

    func reloadFromDisk() {
        changedOnDisk = false
        let fresh = loadLibrary()
        if fresh != library { library = fresh; model.log.log("Workspaces: file changed outside the app, reloaded") }
    }

    // MARK: Starting and stopping

    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on {
            settings = model.toolSettings(id, default: WorkspacesSettings())
            library = loadLibrary()
            refreshDisplays()
            gate.started(key: DisplaySetup.key(displays), at: System.selfTest ? .distantPast : Date())
            watchLibrary()
            lastParts = WorkspacesTool.parts.map { partOn($0.id) }
            updateWatches()
            retryLauncherRemovals()
            if settings.restoreOnStart && partOn("restore") {
                after(2) { [weak self] in self?.restoreForCurrentDisplays(reason: L("App started")) }
            }
        } else {
            watcher?.cancel(); watcher = nil
            stopWatches()
            session?.cancel()
            capture.cancel()
            chooser.hide()
            // The editor closes with the tool; unsaved edits are offered for saving first, never dropped silently.
            if editor.hasUnsavedEdits, let d = editor.draft {
                let a = System.ask("workspaces-off-unsaved", title: Lf(L("Save your changes to “%@”?"), d.name),
                                   text: L("Workspaces is switching off, so its editor closes."), buttons: [L("Save"), L("Don't Save")])
                if a == 0 {
                    if editor.problems.isEmpty { editor.save() } else { report(L("The workspace couldn't be saved: ") + (editor.problems.first?.message ?? "")) }
                }
            }
            editor.draft = nil
            editor.close()
        }
    }

    private func updateWatches() {
        stopWatches()
        guard active else { return }
        let restoring = partOn("restore")
        displayWatch.settle = settings.settleDelay
        displayWatch.onBegin = { [weak self] in self?.frozen = true; self?.gate.changeBegan() }
        displayWatch.onSettled = { [weak self] in self?.displaysSettled() }
        displayWatch.start()
        // Windows can only be seen and remembered with Accessibility: without it nothing polls; the watches start
        // when the app comes back to the front with the permission granted.
        let canSeeWindows = System.permissionStatus(.accessibility) == .granted
        if restoring && settings.restoreOnAppLaunch && canSeeWindows {
            windowWatch.onLaunch = { [weak self] app in
                if let b = app.bundleIdentifier { self?.justLaunched[b] = Date() }
            }
            windowWatch.onWindow = { [weak self] w in self?.windowAppeared(w) }
            windowWatch.start()
        }
        if restoring && canSeeWindows {
            trackTimer = Repeater("workspaces.remember", every: WorkspacesTool.rememberInterval, tolerance: 0.2) { [weak self] in
                self?.refreshSnapshot(force: true)
                self?.rememberNow()
            }
            layoutSignature = nil; layoutDirty = false
            layoutTimer = Repeater("workspaces.layout", every: WorkspacesTool.layoutCheckInterval, tolerance: 0.3) { [weak self] in
                self?.layoutTick()
            }
        } else if restoring && !System.selfTest {
            let nc = NotificationCenter.default
            observers.append((nc, nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                if System.permissionStatus(.accessibility) == .granted { DispatchQueue.main.async { self?.updateWatches() } }
            }))
        }
        if !System.selfTest {
            let ws = NSWorkspace.shared.notificationCenter
            observers.append((ws, ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.willSleep() }))
            observers.append((ws, ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.didWake(reason: L("After wake")) }))
            observers.append((ws, ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.refreshSnapshot() }))
            let dn = DistributedNotificationCenter.default()
            observers.append((dn, dn.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in self?.screenLocked() }))
            observers.append((dn, dn.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in self?.screenUnlocked() }))
        }
    }

    private func stopWatches() {
        displayWatch.stop()
        windowWatch.stop()
        trackTimer?.invalidate(); trackTimer = nil
        layoutTimer?.invalidate(); layoutTimer = nil
        wakeTimer?.invalidate(); wakeTimer = nil
        for (c, o) in observers { c.removeObserver(o) }
        observers = []
    }

    func refreshDisplays() { displays = System.displays() }

    /// Runs later, or at once in the self-test (which has no time to wait).
    func after(_ seconds: Double, _ f: @escaping () -> Void) {
        if System.selfTest { f() } else { DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: f) }
    }

    // MARK: Windows now

    func isIgnored(_ bundleID: String) -> Bool { bundleID == AppInfo.bundleID || settings.isIgnored(bundleID) }

    /// Takes a snapshot of the windows on the current Space.
    func captureNow(includeMinimized: Bool, patient: Bool = false) -> (set: WindowSet, skipped: [Capture.Skipped]) {
        refreshDisplays()
        var r = Capture.windows(System.openWindows(patient: patient).map(\.info), displays: displays, includeMinimized: includeMinimized, ignored: isIgnored)
        // Apps that didn't answer are named, never silently left out (BUG 50).
        r.skipped += System.lastUnanswered.map { Capture.Skipped(appName: $0, reason: L("didn't answer in time")) }
        if patient {
            let apps = Set(r.set.windows.map(\.bundleID)).count
            var line = "Workspaces: capture read \(r.set.windows.count) window(s) from \(apps) app(s)"
            if !System.lastUnanswered.isEmpty { line += "; didn't answer in time: " + System.lastUnanswered.joined(separator: ", ") }
            let shown = System.frontToBackBounds().filter { $0.pid != getpid() }
            line += "; the window server shows \(shown.count) window(s) of \(Set(shown.map(\.pid)).count) app(s)"
            model.log.log(line)
        }
        return r
    }

    /// One look at the window server's window places: a change is remembered once it has held for a look.
    func layoutTick() {
        let sig = System.windowLayoutSignature()
        defer { layoutSignature = sig }
        guard let last = layoutSignature else { return }
        if sig != last { layoutDirty = true; return }
        if layoutDirty { layoutDirty = false; rememberNow() }
    }

    /// Remembers where windows are for the current display setup (automatic; skipped while frozen).
    func rememberNow() {
        guard active, partOn("restore"), settings.rememberAutomatically, !frozen, !displayWatch.pending else { return }
        let snap = captureNow(includeMinimized: false).set
        guard !snap.windows.isEmpty else { return }
        change { $0.remember(snap.windows, displays: snap.displays) }
    }

    // MARK: Restoring

    /// Puts windows back as a set says. Windows already in place are left alone; the rest are tried again (up to the
    /// retry setting, a second apart); then the report says which couldn't be placed.
    func restore(_ set: WindowSet, reason: String, onlyApp: String? = nil, mode: SlotMode = .byApp, bringToFront: Bool? = nil,
                 activeDisplay: DisplayInfo? = nil, quiet: Bool = false, done: ((RestoreReport) -> Void)? = nil) {
        refreshDisplays()
        let open = System.openWindows()
        let handles = Dictionary(open.map { ($0.info.key, $0.handle) }, uniquingKeysWith: { a, _ in a })
        let plan = WindowMatcher.plan(set, open: open.map(\.info), current: displays, mode: mode, onlyApp: onlyApp,
                                      activeDisplay: activeDisplay, ignored: isIgnored)
        let front = bringToFront ?? settings.bringToFront
        var pending = plan.targets
        var refused: [WindowTarget] = []
        var inPlace: Set<String> = []
        var firstAttempt = true
        // Hidden apps are shown while their windows are placed, then hidden again.
        var rehide: Set<String> = []
        func placed(_ t: WindowTarget) -> Bool {
            guard let h = handles[t.windowKey] else { return true }
            if t.state == .fullScreen { return h.isFullScreen }
            return WindowMatcher.isPlaced(h.frame, t.frame)
        }
        func attempt() {
            var still: [WindowTarget] = []
            for t in pending {
                guard let h = handles[t.windowKey], h.isAlive else { continue }
                if t.state == .minimized { if !h.isMinimized { System.setMinimized(h, true) }; continue }
                // Only an app with a window to move is shown (and hidden again afterwards).
                func show() {
                    if let b = h.bundleID, !rehide.contains(b), System.isAppHidden(b) {
                        System.setAppHidden(b, false)
                        rehide.insert(b)
                    }
                }
                if h.isMinimized { if front || t.state == .fullScreen { System.setMinimized(h, false) } else { continue } }
                // Size and place first (that puts it on the right display), then full screen.
                if t.state == .fullScreen {
                    if !h.isFullScreen { show(); _ = System.setFrame(h, t.frame); System.setFullScreen(h, true); still.append(t) }
                    continue
                }
                if WindowMatcher.isPlaced(h.frame, t.frame, tolerance: 2) { if firstAttempt { inPlace.insert(t.windowKey) }; continue }
                show()
                if !System.setFrame(h, t.frame) && !h.canMove { refused.append(t); continue }
                still.append(t)
            }
            pending = still
            firstAttempt = false
        }
        func check(tries: Int) {
            pending = pending.filter { !placed($0) }
            if !pending.isEmpty && tries < settings.retries {
                after(1) { attempt(); check(tries: tries + 1) }
                return
            }
            finish()
        }
        func finish() {
            // Apps that were hidden go back to hidden, unless the windows were to come to the front.
            if !front { for b in rehide { System.setAppHidden(b, true) } }
            if front {
                for t in plan.targets.reversed() where t.state != .minimized { if let h = handles[t.windowKey] { System.raise(h) } }
            }
            let failed = pending + refused
            func item(_ t: WindowTarget, _ why: String) -> RestoreReport.Item {
                let s = set.windows.first { $0.id == t.savedID }
                return RestoreReport.Item(app: s?.appName ?? "?", label: s?.displayLabel ?? "", reason: why)
            }
            let report = RestoreReport(
                date: Date(), reason: reason, placed: plan.targets.count - failed.count - inPlace.count, adapted: plan.targets.filter(\.adapted).count,
                unplaced: pending.map { item($0, L("it didn't stay in place (the app keeps its own size or place)")) } + refused.map { item($0, Unmatched.Reason.refused.title) },
                notFound: plan.unmatched.map { RestoreReport.Item(app: $0.appName, label: $0.label, reason: $0.reason.title) },
                inPlace: inPlace.count)
            lastRestore = report
            status = report.summary
            model.log.log("Workspaces: \(report.summary)" + (report.unplaced.isEmpty ? "" : " " + report.unplaced.map { "\($0.app) (\($0.label))" }.joined(separator: ", ")))
            if !report.unplaced.isEmpty && settings.notifyUnplaced && !quiet {
                System.notify(L("Some windows couldn't be put back"),
                              body: report.unplaced.prefix(4).map { "\($0.app): \($0.label)" }.joined(separator: "\n") + (report.unplaced.count > 4 ? "\n…" : ""))
            }
            done?(report)
        }
        if plan.targets.isEmpty { finish(); return }
        attempt()
        after(0.5) { check(tries: 0) }
    }

    /// The set the current displays restore from: their remembered positions or the active profile (whichever the
    /// setting prefers, else the other).
    func restoreSet(for current: [DisplayInfo], preferStored: Bool? = nil) -> WindowSet? {
        guard let c = library.configuration(for: current) else { return nil }
        let stored = preferStored ?? (settings.source == .storedProfile)
        let a = stored ? c.set() : c.lastKnownSet, b = stored ? c.lastKnownSet : c.set()
        return !a.windows.isEmpty ? a : (!b.windows.isEmpty ? b : nil)
    }

    func restoreForCurrentDisplays(reason: String, done: (() -> Void)? = nil) {
        refreshDisplays()
        guard let set = restoreSet(for: displays) else { done?(); return }
        restore(set, reason: reason) { _ in done?() }
    }

    /// Displays settled after a change: put windows back, run the setup's actions, apply workspaces set to do so.
    func displaysSettled() {
        refreshDisplays()
        guard active else { return }
        model.log.log("Workspaces: displays now " + DisplaySetup.summary(displays))
        let unfreeze = { [weak self] in self?.after(5) { self?.frozen = false } }
        let autoLayouts = library.workspaces.contains(where: { $0.autoApply.kind != .never })
        // One restore per real change: not while asleep (the wake restores), not during start-up, not when nothing
        // really changed, not when nothing is set to happen.
        let decision = gate.displaysSettled(key: DisplaySetup.key(displays), autoRestore: partOn("restore") && settings.restoreOnDisplayChange,
                                            hasAutoLayouts: autoLayouts, now: Date())
        if case .skip(let why) = decision {
            model.log.log("Workspaces: display change not acted on: \(why)")
            if !gate.asleep { frozen = false }
            return
        }
        runSetupActions(onChange: true)
        let autoApply = library.workspaces.filter { $0.autoApply.fires(for: displays, set: $0.bestSet(for: displays)) }
        if partOn("restore") && settings.restoreOnDisplayChange, let set = restoreSet(for: displays) {
            restore(set, reason: L("Displays changed")) { [weak self] _ in
                for w in autoApply { self?.applyLayout(w.id) }
                unfreeze()
            }
        } else {
            for w in autoApply { applyLayout(w.id) }
            unfreeze()
        }
    }

    // MARK: Sleep and wake

    /// Keeps the running snapshot of where windows are (on app switches at most every 5 s, and every 30 s); paused
    /// while displays change, during a restore and while asleep or locked.
    func refreshSnapshot(force: Bool = false) {
        guard active, partOn("restore"), !frozen, !gate.asleep, !displayWatch.pending else { return }
        guard force || Date().timeIntervalSince(lastSnapshot) >= 5 else { return }
        lastSnapshot = Date()
        let snap = captureNow(includeMinimized: false).set
        if !snap.windows.isEmpty { runningSnapshot = snap }
    }

    /// Going to sleep (or the screen locks): the snapshot from normal use is what the wake puts back (taking one now
    /// could record windows a dock already pushed away); it is only taken now if there is none yet.
    func willSleep() {
        guard active, partOn("restore") else { return }
        if !frozen && !gate.asleep {
            let snap = runningSnapshot ?? captureNow(includeMinimized: false).set
            sleepSnapshot = (snap.displays, snap.windows)
            if settings.rememberAutomatically && !snap.windows.isEmpty { change { $0.remember(snap.windows, displays: snap.displays) } }
        }
        gate.willSleep(key: sleepSnapshot.map { DisplaySetup.key($0.displays) } ?? DisplaySetup.key(displays))
        frozen = true
    }

    func screenLocked() {
        gate.locked = true
        willSleep()
    }

    func screenUnlocked() {
        gate.locked = false
        didWake(reason: L("After unlock"))
    }

    /// After wake or unlock: wait (up to the wake setting) for the displays from before sleep to come back; then, if
    /// the displays changed during sleep, put windows back as they were before. A wake while the screen is locked
    /// waits for the unlock.
    func didWake(reason: String) {
        guard active, partOn("restore") else { frozen = false; return }
        if gate.locked { return }
        guard gate.asleep else { return }
        frozen = true
        wakeTimer?.invalidate()
        let wanted = sleepSnapshot.map { DisplaySetup.key($0.displays) }
        var waited = 0.0
        func tick() {
            refreshDisplays()
            if wanted == nil || DisplaySetup.key(displays) == wanted || waited >= settings.wakeWait {
                wakeTimer?.invalidate(); wakeTimer = nil
                let snap = sleepSnapshot
                sleepSnapshot = nil
                let decision = gate.woke(key: DisplaySetup.key(displays), restoreOnWake: settings.restoreOnWake)
                if case .skip(let why) = decision { model.log.log("Workspaces: \(reason): not restoring: \(why)"); after(5) { [weak self] in self?.frozen = false }; return }
                let set = snap.flatMap { s in DisplaySetup.key(displays) == wanted ? WindowSet(displays: s.displays, windows: s.windows) : nil } ?? restoreSet(for: displays)
                guard let set else { frozen = false; return }
                restore(set, reason: reason) { [weak self] _ in self?.after(5) { self?.frozen = false } }
                return
            }
            waited += 1
        }
        if System.selfTest { tick(); return }
        wakeTimer = Repeater("workspaces.wake-wait", every: 1, tolerance: 0.2) { tick() }
        tick()
    }

    // MARK: App launches

    /// A new window: if its app was just launched, the app's saved windows come back.
    func windowAppeared(_ w: WindowHandle) {
        guard let b = w.bundleID, let t = justLaunched[b], Date().timeIntervalSince(t) < WorkspacesTool.launchMemory else { return }
        guard !appRestoreQueued.contains(b), !isIgnored(b) else { return }
        appRestoreQueued.insert(b)
        // A moment for the app's other windows to appear.
        after(0.5) { [weak self] in
            guard let self else { return }
            self.appRestoreQueued.remove(b)
            self.refreshDisplays()
            guard let set = self.restoreSet(for: self.displays) else { return }
            self.restore(set, reason: Lf(L("%@ opened"), w.appName), onlyApp: b, quiet: true)
        }
    }

    /// The self-test's stand-in for macOS telling us an app launched.
    func appLaunched(_ bundleID: String) { justLaunched[bundleID] = Date() }

    // MARK: Stored windows (save and restore by hand)

    var currentConfiguration: SavedConfiguration? { library.configuration(for: displays) }

    private func confirmReplace(_ id: String, _ title: String) -> Bool {
        guard settings.askBeforeReplacing else { return true }
        return System.ask(id, title: title, text: L("Stored windows for these displays will be replaced by where the windows are now."),
                          buttons: [L("Replace"), L("Cancel")]) == 0
    }

    /// Stores every window (or one app's) for the current displays in the active profile.
    @discardableResult
    func storeWindows(app: String? = nil) -> String {
        let snap = captureNow(includeMinimized: false).set
        var windows = snap.windows
        if let app { windows = windows.filter { $0.bundleID == app } }
        guard !windows.isEmpty else { return report(app == nil ? L("There are no windows here that can be stored.") : L("That app has no windows here that can be stored.")) }
        var outcome = SavedConfiguration.StoreOutcome.stored
        var i = 0
        change { lib in
            i = lib.ensureConfiguration(for: snap.displays)
            outcome = app.map { lib.configurations[i].storeApp($0, windows, replace: false) } ?? lib.configurations[i].storeAll(windows, replace: false)
        }
        if outcome == .alreadyStored {
            let name = windows.first?.appName ?? ""
            guard confirmReplace("workspaces-replace-stored", app == nil ? L("Stored windows already exist. Replace them?")
                                 : Lf(L("Windows of %@ are already stored. Replace them?"), name)) else { return "" }
            change { lib in _ = app.map { lib.configurations[i].storeApp($0, windows, replace: true) } ?? lib.configurations[i].storeAll(windows, replace: true) }
        }
        let c = library.configurations[i]
        return report(Lf(L("Stored %d windows for %@ (profile %@)."), windows.count, c.name, c.profile.name))
    }

    /// Stores only the front window.
    @discardableResult
    func storeActiveWindow() -> String {
        guard let f = System.focusedWindow(), let b = f.bundleID, !isIgnored(b) else { return report(L("There is no window in front that can be stored.")) }
        let snap = captureNow(includeMinimized: false).set
        guard let w = snap.windows.first(where: { $0.bundleID == b && $0.title == f.title }) else { return report(L("There is no window in front that can be stored.")) }
        var i = 0
        var outcome = SavedConfiguration.StoreOutcome.stored
        change { lib in
            i = lib.ensureConfiguration(for: snap.displays)
            outcome = lib.configurations[i].storeWindow(w, replace: false)
        }
        if outcome == .alreadyStored {
            guard !settings.askBeforeReplacing || System.ask("workspaces-replace-window", title: L("An identical stored window already exists. Replace it?"),
                                                             text: L("The app's other stored windows stay as they are."), buttons: [L("Replace"), L("Cancel")]) == 0 else { return "" }
            change { lib in _ = lib.configurations[i].storeWindow(w, replace: true) }
        }
        return report(Lf(L("Stored the window “%@”."), w.displayLabel))
    }

    /// Puts stored windows back (all, or one app's). Uses the active profile, else the remembered positions.
    func restoreStored(app: String? = nil, flipFront: Bool = false, done: ((RestoreReport) -> Void)? = nil) {
        refreshDisplays()
        guard let set = restoreSet(for: displays, preferStored: true) else {
            report(L("Nothing is stored for these displays yet."))
            return
        }
        runSetupActions(onChange: false)
        restore(set, reason: app == nil ? L("Restore") : Lf(L("Restore %@"), System.frontApp?.name ?? ""), onlyApp: app,
                bringToFront: flipFront ? !settings.bringToFront : nil, done: done)
    }

    var canRestore: Bool { restoreSet(for: displays, preferStored: true) != nil }

    func hasStored(app: String) -> Bool {
        restoreSet(for: displays, preferStored: true)?.windows.contains { $0.bundleID == app } ?? false
    }

    /// Switches the current setup's profile and restores it.
    func switchProfile(_ id: String) {
        guard let i = library.configurationIndex(for: displays) else { return }
        change { $0.configurations[i].activeProfile = id }
        let c = library.configurations[i]
        report(Lf(L("Profile %@."), c.profile.name))
        if c.hasStored { restore(c.set(), reason: Lf(L("Profile %@"), c.profile.name)) }
    }

    /// Runs the current setup's actions (all on a display change; only the "also on restore" ones otherwise).
    func runSetupActions(onChange: Bool) {
        guard let c = currentConfiguration else { return }
        for a in c.actions where a.enabled && (onChange || !a.onlyOnDisplayChange) {
            if let err = System.runSetupAction(a) { report(Lf(L("The action “%@” failed: %@"), a.name, err)) }
        }
    }

    // MARK: Workspaces

    var isLaunching: Bool { session.map { !$0.done } ?? false }

    /// Launches a workspace (or applies it to open windows when it doesn't launch apps). Refuses while another runs.
    @discardableResult
    func launch(_ id: String, draft: Workspace? = nil, recordLaunch: Bool = true, timeout: Double? = nil, showStatus: Bool = true,
                activeDisplay: DisplayInfo? = nil, done: ((LaunchReport) -> Void)? = nil) -> String? {
        if isLaunching { return L("Another workspace launch is in progress.") }
        guard let w = draft ?? library.workspace(id) else { return Lf(L("Workspace “%@” not found."), id) }
        refreshDisplays()
        guard let set = w.bestSet(for: displays) else { return L("The workspace has no saved windows.") }
        let s = LaunchSession(tool: self, workspace: w, set: set, timeout: timeout, activeDisplay: activeDisplay ?? System.focusedWindow().flatMap { f in f.frame.flatMap { Displays.holding($0, in: displays) } })
        session = s
        s.onFinish = { [weak self, unowned s] r in
            guard let self else { return }
            // Apps found at a new place: the workspace remembers where they are now.
            for (b, path) in s.movedApps where self.library.workspace(w.id) != nil {
                self.change { _ = $0.updateAppPath(workspace: w.id, bundleID: b, path: path) }
                self.model.log.log("Workspaces: \(b) found at a new place; \(w.name) updated")
            }
            if recordLaunch && !r.cancelled, self.library.workspace(w.id) != nil {
                self.change { lib in if var x = lib.workspace(w.id) { x.lastLaunched = Date(); lib.save(x) } }
            }
            self.model.log.log("Workspaces: launched \(w.name): \(WorkspacesCLI.word(r.overall))")
            if recordLaunch && !r.cancelled { self.model.recordActivity(.workspacesLaunched, 1) }
            done?(r)
        }
        if showStatus && w.launchApps && s.steps.contains(where: { $0.action == .launch }) { LaunchStatusWindow.show(s, tool: self) }
        s.start()
        return nil
    }

    /// Arranges open windows as a workspace says (palette, snap zones, menu, auto-apply): nothing is launched.
    func applyLayout(_ id: String, activeWindow: WindowHandle? = nil, flipFront: Bool = false) {
        guard var w = library.workspace(id) else { tellIfNoWindow(report(L("That workspace no longer exists."))); return }
        w.launchApps = false
        // ⇧ held when it was triggered: "bring the windows to the front" the other way round, this once.
        if flipFront { w.bringToFront.toggle() }
        refreshDisplays()
        let active = activeWindow.flatMap { a in a.frame.flatMap { Displays.holding($0, in: displays) } }
        if let err = launch(id, draft: w, recordLaunch: false, showStatus: false, activeDisplay: active, done: nil) { tellIfNoWindow(report(err)) }
    }

    /// ⇧ is held at trigger time (menus, palette, edges; a shortcut that itself uses ⇧ doesn't count).
    func shiftFlip(command: String? = nil) -> Bool {
        if let c = command, let sc = commands.first(where: { $0.id == c })?.current(in: model.settings), sc.modifiers & Shortcut.shift != 0 { return false }
        return System.shiftHeldNow
    }

    /// A Window Zones folder's Move and resize actions become one workspace (applies to the front windows, any app).
    @discardableResult
    func compile(_ folder: CustomAction) -> Workspace? {
        refreshDisplays()
        guard let d = DisplaySetup.main(displays),
              var w = LayoutActions.compile(folder.children, on: d, name: folder.displayName.isEmpty ? library.nextName() : folder.displayName) else {
            report(L("The folder has no Move and resize actions to make a workspace from.")); return nil
        }
        if library.workspaces.contains(where: { $0.name == w.name }) { w.name = library.nextName() }
        change { $0.save(w) }
        report(Lf(L("Made the workspace “%@” from the folder."), w.name))
        return w
    }

    /// Would a launch from the overview have to adapt windows to other displays? (Then the edit page opens with the
    /// missing-display warning instead.)
    func needsDisplayChoice(_ w: Workspace) -> Bool {
        refreshDisplays()
        guard let set = w.bestSet(for: displays) else { return false }
        return !LaunchPlanner.plan(w, set: set, open: [], current: displays).missingDisplays.isEmpty
    }

    func sessionEnded(_ s: LaunchSession) {
        if session === s && s.done { /* keep for the status window until it closes */ }
    }

    // MARK: Launchers (a file that opens the workspace, for the Desktop or the Dock)

    func link(for w: Workspace) -> URL? {
        var c = URLComponents()
        c.scheme = AppInfo.scheme; c.host = "run"; c.path = "/workspaces/launch"
        c.queryItems = [URLQueryItem(name: "id", value: w.id)]
        return c.url
    }

    static func launcherData(_ url: URL) -> Data {
        (try? PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0)) ?? Data()
    }

    /// Writes a launcher file where the user chose.
    func makeLauncher(_ w: Workspace, at url: URL) {
        guard let link = link(for: w) else { return }
        do {
            try System.write(WorkspacesTool.launcherData(link), to: url)
            change { lib in if var x = lib.workspace(w.id) { x.launcherPath = url.path; lib.save(x) } }
            report(Lf(L("Launcher saved as %@. Double-click it, or drag it to the Dock."), url.lastPathComponent))
        } catch { report(Lf(L("Couldn't save the launcher: %@"), error.localizedDescription)) }
    }

    /// Renamed workspace: its launcher follows. Says so when the new name is taken.
    enum LauncherState { case present, missing, unknown }

    /// Whether a launcher file is there; unknown when its folder can't be read (then it's left alone).
    func launcherState(_ path: String) -> LauncherState {
        let url = URL(fileURLWithPath: path)
        if System.fileExists(url) { return .present }
        let folder = url.deletingLastPathComponent().path
        return FileManager.default.isReadableFile(atPath: folder) ? .missing : .unknown
    }

    /// A launcher deleted by hand: the workspace forgets it.
    func forgetLauncher(of id: String) {
        change { lib in if var x = lib.workspace(id) { x.launcherPath = ""; lib.save(x) } }
    }

    func renameLauncher(of w: Workspace) {
        guard !w.launcherPath.isEmpty, launcherState(w.launcherPath) == .present else { return }
        let old = URL(fileURLWithPath: w.launcherPath)
        let new = old.deletingLastPathComponent().appendingPathComponent(w.name).appendingPathExtension(old.pathExtension)
        guard old != new else { return }
        if System.fileExists(new) { report(Lf(L("A file called “%@” is already there, so the launcher keeps its old name."), new.lastPathComponent)); return }
        do {
            try System.moveFile(old, to: new)
            change { lib in if var x = lib.workspace(w.id) { x.launcherPath = new.path; lib.save(x) } }
        } catch { report(L("Couldn't finish renaming the launcher; it keeps its old name.")) }
    }

    func removeLauncher(path: String) {
        guard !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        guard System.fileExists(url) || System.selfTest else { return }
        do { try System.trash(url) } catch {
            change { $0.pendingRemovals.append(path) }
            report(L("The workspace is deleted; its launcher couldn't be moved to the Trash yet and will be tried again later."))
        }
    }

    private func retryLauncherRemovals() {
        let paths = library.pendingRemovals
        guard !paths.isEmpty else { return }
        change { $0.pendingRemovals = [] }
        for p in paths { removeLauncher(path: p) }
    }

    // MARK: Reporting

    @discardableResult
    func report(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        status = text
        model.log.log("Workspaces: \(text)")
        return text
    }

    // MARK: Commands

    static let hyper = Shortcut.control | Shortcut.option | Shortcut.command
    static func cmd(_ id: String, _ title: String, _ key: UInt16? = nil, _ label: String = "") -> ShortcutCommand {
        ShortcutCommand(id: "workspaces.\(id)", title: title, owner: "workspaces",
                        defaultShortcut: key.map { Shortcut(keyCode: $0, modifiers: hyper, keyLabel: label) })
    }

    var commands: [ShortcutCommand] {
        var out: [ShortcutCommand] = []
        if partOn("launch") || !active {
            out.append(WorkspacesTool.cmd("editor", L("Open or close the Workspaces editor"), 13, "W"))
        }
        if partOn("restore") || !active {
            out += [WorkspacesTool.cmd("store", L("Store window positions (all apps)")),
                    WorkspacesTool.cmd("restore", L("Restore window positions (all apps)")),
                    WorkspacesTool.cmd("storeApp", L("Store window positions of the front app")),
                    WorkspacesTool.cmd("restoreApp", L("Restore window positions of the front app")),
                    WorkspacesTool.cmd("storeWindow", L("Store the active window")),
                    WorkspacesTool.cmd("link", L("Link the active window to a stored one")),
                    WorkspacesTool.cmd("profile", L("Choose the next profile (keep the keys held, press again to move on)"), 48, "⇥"),
                    WorkspacesTool.cmd("setups", L("Open Display Setups"))]
        }
        return out
    }

    func perform(_ commandID: String) {
        switch commandID.replacingOccurrences(of: "workspaces.", with: "") {
        case "editor": editor.toggle()
        case "store": tellIfNoWindow(storeWindows())
        case "restore": restoreStored(flipFront: shiftFlip(command: commandID))
        case "storeApp": if let a = System.frontApp { tellIfNoWindow(storeWindows(app: a.bundleID)) }
        case "restoreApp": if let a = System.frontApp { restoreStored(app: a.bundleID, flipFront: shiftFlip(command: commandID)) }
        case "storeWindow": tellIfNoWindow(storeActiveWindow())
        case "link": LinkChooser.show(tool: self)
        case "profile": chooser.advance()
        case "setups": setups.open()
        default: break
        }
    }

    /// Results of shortcuts and menu items (no window of ours is open): a notification.
    func tellIfNoWindow(_ text: String) {
        guard !text.isEmpty else { return }
        if editor.isOpen || setups.isOpen { return }
        controller?.tell(text)
    }

    // MARK: Menu

    var busyDescription: String? { isLaunching ? Lf(L("The workspace “%@” is launching."), session?.workspace.name ?? "") : nil }

    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if partOn("launch") {
            items.append(ClosureMenuItem(title: L("Workspaces Editor…")) { [weak self] in self?.editor.open() })
            let sub = NSMenu()
            for w in library.sorted(library.workspaces, by: settings.sort) {
                let i = ClosureMenuItem(title: w.name) { [weak self] in self?.launchFromMenu(w.id) }
                sub.addItem(i)
                sub.addItem(MenuBuilder.alternate(Lf(L("Edit “%@”…"), w.name), for: i) { [weak self] in self?.editor.open(edit: w.id) })
            }
            if library.workspaces.isEmpty { sub.addItem(withTitle: L("No workspaces yet"), action: nil, keyEquivalent: "").isEnabled = false }
            let holder = NSMenuItem(title: L("Launch Workspace"), action: nil, keyEquivalent: "")
            holder.submenu = sub
            items.append(holder)
        }
        if partOn("restore") {
            refreshDisplays()
            let front = System.frontApp
            if let f = front, isIgnored(f.bundleID), !f.bundleID.isEmpty {
                let i = NSMenuItem(title: Lf(L("✕ %@ is left alone (ignored or incompatible)"), f.name), action: nil, keyEquivalent: "")
                i.isEnabled = false
                items.append(i)
            }
            let store = ClosureMenuItem(title: L("Store Window Positions")) { [weak self] in self?.tellIfNoWindow(self?.storeWindows() ?? "") }
            items.append(store)
            if let f = front, !f.bundleID.isEmpty {
                items.append(MenuBuilder.alternate(Lf(L("Store Windows of %@"), f.name), for: store) { [weak self] in
                    self?.tellIfNoWindow(self?.storeWindows(app: f.bundleID) ?? "")
                })
            }
            let restore = ClosureMenuItem(title: L("Restore Window Positions")) { [weak self] in self?.restoreStored(flipFront: self?.shiftFlip() ?? false) }
            restore.isEnabled = canRestore
            items.append(restore)
            if let f = front, !f.bundleID.isEmpty {
                let r = MenuBuilder.alternate(Lf(L("Restore Windows of %@"), f.name), for: restore) { [weak self] in self?.restoreStored(app: f.bundleID) }
                r.isEnabled = hasStored(app: f.bundleID)
                items.append(r)
            }
            items.append(ClosureMenuItem(title: L("Store Active Window")) { [weak self] in self?.tellIfNoWindow(self?.storeActiveWindow() ?? "") })
            items.append(ClosureMenuItem(title: L("Link Active Window…")) { [weak self] in guard let self else { return }; LinkChooser.show(tool: self) })
            if let c = currentConfiguration {
                let sub = NSMenu()
                for p in c.profiles {
                    let i = ClosureMenuItem(title: p.name) { [weak self] in self?.switchProfile(p.id) }
                    i.state = p.id == c.activeProfile ? .on : .off
                    sub.addItem(i)
                }
                sub.addItem(.separator())
                sub.addItem(ClosureMenuItem(title: L("Edit Profiles…")) { [weak self] in self?.setups.open() })
                let holder = NSMenuItem(title: L("Profiles"), action: nil, keyEquivalent: "")
                holder.submenu = sub
                items.append(holder)
            }
            items.append(ClosureMenuItem(title: L("Display Setups…")) { [weak self] in self?.setups.open() })
        }
        return items
    }

    func launchFromMenu(_ id: String) {
        guard var w = library.workspace(id) else { return }
        if w.launchApps && needsDisplayChoice(w) { editor.open(edit: id, missingDisplay: true); return }
        // ⇧ held: "bring the windows to the front" the other way round, this once.
        let flip = shiftFlip()
        if flip { w.bringToFront.toggle() }
        if let err = launch(id, draft: flip ? w : nil) { controller?.tell(err) }
    }

    func settingsContent() -> AnyView { AnyView(WorkspacesSettingsPage(tool: self, model: model)) }
    var openWindow: (() -> Void)? { { [weak self] in self?.editor.open() } }
    var menuBarText: String? { nil }

    // MARK: Command line and links

    func run(_ action: String, arguments: [String]) throws -> String {
        func value(_ key: String) -> String? {
            arguments.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
        }
        switch action {
        case "editor": editor.toggle(); return ""
        case "settings": controller?.openSettings(id); return ""
        case "windows":
            guard !System.selfTest else { return "" }
            let r = AXProbe.windows(); model.log.log("AX probe, windows:\n" + r); return r
        case "setups":
            refreshDisplays()
            return WorkspacesCLI.setups(library, current: displays, json: arguments.contains("--json"))
        case "list":
            let target = arguments.first { !$0.hasPrefix("-") && !$0.hasPrefix("details") && !$0.hasPrefix("json") }
                .map { $0.contains("=") ? String($0.split(separator: "=", maxSplits: 1)[1]) : $0 }
            do { return try WorkspacesCLI.list(library, target: target, details: arguments.contains("--details") || value("details") != nil,
                                               json: arguments.contains("--json") || value("json") != nil, sort: settings.sort) }
            catch { throw ToolError(message: error.localizedDescription) }
        case "launch", "apply":
            let a: WorkspacesCLI.LaunchArguments
            do { a = try WorkspacesCLI.parseLaunch(arguments) } catch { throw linkProblem(error.localizedDescription) }
            let w: Workspace
            do { w = try WorkspacesCLI.find(a.target, in: library) } catch { throw linkProblem(error.localizedDescription) }
            if action == "apply" { applyLayout(w.id); return "" }
            if let err = launch(w.id, timeout: Double(a.timeout)) { throw linkProblem(err) }
            return ""
        case "save":
            let replace = value("replace") == "yes"
            if replace { let keep = settings.askBeforeReplacing; settings.askBeforeReplacing = false; defer { settings.askBeforeReplacing = keep }; return storeWindows(app: value("app")) }
            return storeWindows(app: value("app"))
        case "store-window": return storeActiveWindow()
        case "restore": restoreStored(app: value("app")); return ""
        case "profile":
            let name = value("name") ?? value("arg0") ?? arguments.first ?? ""
            guard let p = currentConfiguration?.profiles.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolError(message: Lf(L("There is no profile “%@” for these displays."), name))
            }
            switchProfile(p.id)
            return ""
        case "make-active":
            let name = value("name") ?? value("arg0") ?? arguments.first ?? ""
            guard let c = library.configurations.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolError(message: Lf(L("There is no display setup “%@”."), name))
            }
            return try makeActive(c.id)
        default: throw ToolError(message: Lf(L("%@ has no action “%@”. `status %@` lists them."), descriptor.name, action, id))
        }
    }

    /// Problems with a link or command line: said in a notification and the log, and thrown for the caller.
    private func linkProblem(_ text: String) -> ToolError {
        report(text)
        return ToolError(message: text)
    }

    /// Arranges the displays as a saved setup says (only with the same displays at the same resolutions).
    func makeActive(_ setupID: String) throws -> String {
        refreshDisplays()
        guard let c = library.configurations.first(where: { $0.id == setupID }) else { throw ToolError(message: L("That display setup no longer exists.")) }
        guard let origins = DisplaySetup.arrangement(toMatch: c.displays, current: displays) else {
            throw ToolError(message: L("Only possible with the same number of displays at the same resolutions."))
        }
        guard System.arrangeDisplays(origins) else { throw ToolError(message: L("macOS didn't accept the arrangement.")) }
        return report(Lf(L("Displays arranged as “%@”."), c.name))
    }

    /// Messages from a command line waiting for a launch: "launch <request> <timeout> <workspace id>", "cancel <request>".
    func handleMessage(_ text: String) {
        let parts = text.split(separator: " ", maxSplits: 3).map(String.init)
        guard let verb = parts.first else { return }
        if verb == "cancel", parts.count >= 2 {
            if waitingRequests[parts[1]] != nil { session?.cancel() }
            return
        }
        guard verb == "launch", parts.count == 4, let timeout = Double(parts[2]) else { return }
        let request = parts[1], target = parts[3]
        func answer(_ code: WorkspaceExit, _ message: String) {
            System.postResult(JSONObject.text(["request": request, "code": Int(code.rawValue), "output": message] as [String: Any]))
        }
        guard model.isActive(descriptor) else { return answer(.disabled, L("Workspaces is switched off.")) }
        guard let w = library.workspace(target) else { return answer(.notFound, Lf(L("Workspace “%@” not found."), target)) }
        waitingRequests[request] = w.id
        let json = timeout < 0
        if let err = launch(w.id, timeout: abs(timeout), done: { [weak self] r in
            self?.waitingRequests[request] = nil
            answer(r.overall, r.text(json: json))
        }) {
            waitingRequests[request] = nil
            answer(isLaunching ? .busy : .failed, err)
        }
    }

    // MARK: Settings search and defaults

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "workspaces.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("editor", L("Workspaces editor"), ["launch", "apps", "capture", "workspace"]),
            e("restore", L("Put windows back when displays change"), ["display", "monitor", "sleep", "wake", "unplug", "dock"]),
            e("stored", L("Stored window positions and profiles"), ["store", "save", "profile", "restore"]),
            e("ignore", L("Apps left alone"), ["ignore", "exclude", "incompatible"]),
            e("keys", L("Workspaces shortcuts"), ["shortcut", "hotkey"]),
            e("advanced", L("Workspaces advanced"), ["retry", "settle", "wait", "reset"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(WorkspacesSettings()) ?? [:] }

    func resetSettings() { save(WorkspacesSettings()) }
}
