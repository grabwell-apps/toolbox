import AppKit
import SwiftUI
import ToolboxCore

/// Fix round 7 (Sidedesk run 5: BUG 39 and the noted items): the app-side checks. Fake pluginkit text, stub
/// permissions and scratch folders only; the real plug-in registry and privacy database are never read.
extension SelfTest {
    static func fixRound7Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        generalCheckAgainChecks(model, c, tools)
        closedWindowChecks(model, c)
        fullDiskAccessReadChecks(model, c)
        pointerWaitingChecks(model, c, tools.pointer)
        searchOpeningChecks(model, c, tools.search, sc)
        System.resetRecorded()
    }

    // BUG 39: General's Check Again re-reads the Finder and Quick Look lines, not only the permissions.
    static func generalCheckAgainChecks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered) {
        let files = tools.filetools, previews = tools.previews
        let reads = System.realPluginkitReads
        let installed = "/Users/Shared/GrabwellToolboxTest/PowerToys for Mac.app"
        let id = AppInfo.bundleID
        func listing(markdown: String) -> String {
            var lines = PreviewFamily.allCases.map { f in
                "\(f == .markdown ? markdown : "+")    \(id).\(f.extensionSuffix)(0.1.0)\tUUID\t2026-12-28 15:56:42 +0000\t\(installed)/Contents/PlugIns/X\(f.extensionSuffix).appex"
            }
            lines.append("     \(id).thumbnails(0.1.0)\tUUID\t2026-12-28 15:56:42 +0000\t\(installed)/Contents/PlugIns/Xthumbnails.appex")
            lines.append("+    \(id).finder(0.1.0)\tUUID\t2026-12-28 15:56:42 +0000\t\(installed)/Contents/PlugIns/\(AppInfo.executable)Finder.appex")
            return lines.joined(separator: "\n")
        }
        System.stubRunningAppPath = installed
        System.stubFinderDefaultOn = true
        System.stubPluginkitOutput = listing(markdown: "-")
        files.refreshExtensionStatus(); previews.refreshStatus()
        check(previews.extensionsSummary == Lf(L("%d of %d on"), 4, 5), "BUG 39: one Quick Look extension off reads “4 of 5 on” (\(previews.extensionsSummary))")
        // Switched back on in System Settings while General stays open; then Check Again.
        System.stubPluginkitOutput = listing(markdown: "+")
        System.resetRecorded()
        PermissionsCard.checkAgain(model)
        check(previews.extensionsSummary == L("All on") && QuickLookExtensionLine.text(previews).hasPrefix(L("All on")),
              "BUG 39: General's Check Again re-reads the Quick Look line (\(previews.extensionsSummary))")
        check(files.extensionStatus == .on, "BUG 39: and the Finder line")
        check(System.didRecord("full disk access: read again"), "Check Again also reads Full Disk Access again (the user asked)")
        check(System.realPluginkitReads == reads, "BUG 39: the self-test never reads the real plug-in registry")
        System.stubPluginkitOutput = nil
        System.stubFinderDefaultOn = false
        System.stubRunningAppPath = "/Applications/PowerToys for Mac.app"
        files.refreshExtensionStatus(); previews.refreshStatus()
    }

    // Memory after closing: a closed window is let go with its content (run 5: 164 MB at rest, Settings kept).
    static func closedWindowChecks(_ model: AppModel, _ c: AppController) {
        weak var host: NSView?
        weak var window: NSWindow?
        let dropped = c.windows.droppedCount
        autoreleasepool {
            c.openSettings("general")
            window = c.windows.windows["settings"]
            host = window?.contentView
            check(host != nil, "windows: Settings opens with its content")
            window?.close()   // as the close button does (windowWillClose)
        }
        wait(2) { c.windows.windows["settings"] == nil && host == nil }
        check(c.windows.windows["settings"] == nil && c.windows.droppedCount == dropped + 1, "windows: a closed window is let go")
        check(host == nil, "windows: its content is freed (\(host.map { String(describing: type(of: $0)) } ?? "freed"))")
        check(window == nil, "windows: the window itself is freed")
        c.openSettings("home")
        check(c.windows.windows["settings"]?.contentView != nil && c.windows.isVisible("settings"), "windows: opening it again builds it again")
        // Closed and shown again before the drop runs: the shown window stays.
        c.windows.close("settings")
        c.openSettings("general")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        check(c.windows.windows["settings"] != nil && c.windows.isVisible("settings"), "windows: a window shown again at once is kept")
        c.windows.close("settings")
        wait(2) { c.windows.windows["settings"] == nil }
        check(c.windows.windows["settings"] == nil, "windows: closed through the keeper, it is let go too")
    }

    // The Full Disk Access check reads macOS's privacy database once per launch, on Check Again and after Grant….
    static func fullDiskAccessReadChecks(_ model: AppModel, _ c: AppController) {
        let saved = Permissions.fullDiskAccess
        defer { Permissions.fullDiskAccess = saved }
        Permissions.fullDiskAccess = FullDiskAccessCheck()
        System.resetRecorded()
        for _ in 0..<5 { _ = Permissions.fullDiskAccessGranted() }
        model.refreshPermissions(); model.refreshPermissions()
        check(Permissions.fullDiskAccess.reads == 1 && System.recorded.filter { $0 == "full disk access: read" }.count == 1,
              "full disk access: read once, then the kept answer (\(Permissions.fullDiskAccess.reads) reads)")
        PermissionsCard.checkAgain(model)
        _ = Permissions.fullDiskAccessGranted()
        check(Permissions.fullDiskAccess.reads == 2, "full disk access: Check Again reads it again")
        c.grant(.fullDiskAccess)
        check(System.didRecord("full disk access: read on return") && Permissions.fullDiskAccess.readOnReturn, "full disk access: Grant… reads it again on return")
        _ = Permissions.fullDiskAccessGranted()
        check(Permissions.fullDiskAccess.reads == 2, "full disk access: not before the user comes back")
        c.appBecameActive()
        _ = Permissions.fullDiskAccessGranted()
        check(Permissions.fullDiskAccess.reads == 3 && !Permissions.fullDiskAccess.readOnReturn, "full disk access: read once on return")
        c.appBecameActive()
        _ = Permissions.fullDiskAccessGranted()
        check(Permissions.fullDiskAccess.reads == 3, "full disk access: later returns use the kept answer")
        System.open(.fullDiskAccess)
        check(Permissions.fullDiskAccess.readOnReturn, "full disk access: Open Full Disk Access also reads it again on return")
        c.windows.close("fda")
    }

    // Pointer Tools: "waiting for Input Monitoring" (with Grant…) instead of "watching" while keys can't come.
    static func pointerWaitingChecks(_ model: AppModel, _ c: AppController, _ tool: PointerTool) {
        let wasOn = model.isActive(ToolCatalog.find("pointer")!)
        let savedIM = System.stubPermissions[.inputMonitoring]
        defer {
            System.stubPermissions[.inputMonitoring] = savedIM
            if !wasOn { _ = model.setEnabled("pointer", false) }
        }
        System.stubPermissions[.inputMonitoring] = .notGranted
        _ = model.setEnabled("pointer", false)
        _ = model.setEnabled("pointer", true)
        guard tool.active else { return check(false, "pointer: switches on for the waiting checks") }
        tool.settings.find.activation = .leftControlTwice
        tool.updateWatch()
        let st = WatchStatus.shared.states["pointer"]
        check(st?.phase == .waiting && st?.needsGrant == true, "pointer: without Input Monitoring the watcher waits for it (\(st?.text ?? "none"))")
        check(st?.text.contains(Permission.inputMonitoring.title) == true && st?.text.contains(L("Grant…")) == true && st?.text.hasPrefix(L("watching")) == false,
              "pointer: the line names the permission and what to do (\(st?.text ?? ""))")
        System.stubPermissions[.inputMonitoring] = .granted
        tool.inputMonitoringMayHaveChanged()
        check(WatchStatus.shared.states["pointer"]?.phase == .running && WatchStatus.shared.states["pointer"]?.text == L("watching"),
              "pointer: once granted it watches (\(WatchStatus.shared.states["pointer"]?.text ?? "none"))")
        check(EventWatchState.watcherPhase(running: true, keysAllowed: false, needsKeys: false) == .limited,
              "pointer: mouse-only parts without the permission say “mouse only”")
    }

    // File Search on opening: "Loading the index…" until the loaded index's results are in, never "0 items".
    static func searchOpeningChecks(_ model: AppModel, _ c: AppController, _ tool: SearchTool, _ sc: Scratch) {
        check(SearchController.countParts(resultsShown: false, busy: .querying, count: 0, phase: .catchingUp) == [L("Loading the index…")],
              "search: while the index loads the footer says so, not “Querying… · 0 items”")
        check(SearchController.countParts(resultsShown: false, busy: .idle, count: 0, phase: .loading).isEmpty,
              "search: no second “Loading the index…” while the index status says it")
        check(SearchController.countParts(resultsShown: true, busy: .idle, count: 0, phase: .ready) == [Lf(L("%@ items"), "0")],
              "search: a real empty result still says 0 items")

        let wasOn = model.isActive(ToolCatalog.find("search")!)
        if !wasOn { _ = model.setEnabled("search", true) }
        let savedDelay = SearchTool.releaseDelayForTest
        defer {
            SearchTool.releaseDelayForTest = savedDelay
            tool.headless = []
            tool.updateIndex { $0.folders = [] }
            if !wasOn { _ = model.setEnabled("search", false) }
        }
        let fm = FileManager.default
        let tree = sc.root.appendingPathComponent("FixRound7/Indexed")
        try? fm.createDirectory(at: tree, withIntermediateDirectories: true)
        for k in 0..<3 { fm.createFile(atPath: tree.appendingPathComponent("round7-note-\(k).txt").path, contents: Data("x".utf8)) }
        tool.updateIndex { $0.folders = [FolderSource(path: tree.path)] }
        wait(30) { tool.status.phase == .ready && tool.engine?.sources.contains { $0.path == tree.path } == true && (tool.engine?.isIdle ?? false) }
        for w in tool.windows { w.closeQuietly() }
        tool.windows = []
        tool.headless = []
        SearchTool.releaseDelayForTest = 0
        tool.scheduleRelease()
        check(tool.engine == nil && tool.status.phase == .unloaded, "search: the index is released before the window opens (\(tool.status.phase))")

        let h = SearchController(tool: tool, state: SearchTabState(text: "round7-note", columns: ["name", "path"], sort: SortSpec(column: "name", ascending: true)))
        tool.headless = [h]
        h.runNow()
        wait(5) { !h.running }
        check(!h.resultsShown && h.results.isEmpty, "search: a search on the index that isn't loaded yet doesn't count as results")
        tool.loadedEngine()
        wait(30) { h.resultsShown && !h.running }
        check(h.resultsShown && h.results.count == 3, "search: the loaded index's results come in (\(h.results.count))")
        check(SearchController.countParts(resultsShown: h.resultsShown, busy: h.busy, count: h.results.count, phase: tool.status.phase).last == Lf(L("%@ items"), "3"),
              "search: then the footer counts them")
    }
}
