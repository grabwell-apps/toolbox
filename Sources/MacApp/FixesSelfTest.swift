import AppKit
import SwiftUI
import ToolboxCore

/// Checks for the fixes after the first real-Mac run (testing/SIDEDESK-RUN-1.md): idle cost, closed-lid record, other
/// apps' data, quick access, the menu bar item's place, permissions, Home and General layout, File menu, processes.
extension SelfTest {
    /// Work allowed to run while the app idles with the first-launch defaults ("Everything", no permissions): the
    /// pointer watcher (Find My Pointer's double ⌃ is on by default; it wakes only on input events) and Window Zones'
    /// wait for Accessibility (a growing wait, at most once a minute). Anything else that runs is a bug.
    static let allowedIdleWork: Set<String> = ["pointer.watch", "zones.permission-retry"]

    /// BUG 5: a fresh model with the "Everything" preset, started as on a first launch, Settings open on Home and General.
    static func idleChecks() {
        IdleWork.shared.reset()
        let sc = scratch("selftest.idle")
        defer { sc.cleanUp() }
        let savedPermissions = System.stubPermissions
        System.stubPermissions = [:]
        SearchTool.idleAudit = true
        defer { SearchTool.idleAudit = false; System.stubPermissions = savedPermissions }

        let model = AppModel(defaults: sc.defaults, dataFolder: sc.data, logFolder: sc.logs)
        let c = AppController(model: model)
        let tools = Tools.registerAll(model, c)
        c.cliFolder = sc.root.appendingPathComponent("bin")
        c.diagnosticReports = sc.root.appendingPathComponent("DiagnosticReports")
        c.reports.destination = sc.root.appendingPathComponent("Desktop")
        c.updater.feedURL = nil
        SetupPreset.everything.apply(to: &model.settings)
        // An index from an earlier run exists: by default it still isn't loaded at launch (BUG 12).
        try? FileIndex().save(to: tools.search.indexURL)
        c.start(launchedAtLogin: false)
        c.openSettings("home")
        c.openSettings("general")
        check(ToolCatalog.all.filter { $0.id != standIn }.allSatisfy { model.isActive($0) }, "idle: every tool is on (Everything)")

        let running = IdleWork.shared.names
        let unexpected = running.subtracting(allowedIdleWork)
        check(unexpected.isEmpty, "idle: nothing unexpected runs with Settings open (found: \(unexpected.sorted().joined(separator: ", ")))")
        let fast = IdleWork.shared.periodic.filter { ($0.interval ?? 0) < 3 }
        check(fast.isEmpty, "idle: nothing wakes the app more often than every 3 s (found: \(fast.map(\.name).joined(separator: ", ")))")
        check(!running.contains("search.index") && tools.search.engine == nil, "idle: the file index isn't loaded at launch, even when one was saved before")
        check(!running.contains("diagnostics.readings") && !running.contains("network.traffic"), "idle: no diagnostics or traffic readings without a window")
        check(!running.contains("workspaces.remember"), "idle: Workspaces doesn't poll windows without Accessibility")

        // The wait for Accessibility grows (3 s, 6 s, 12 s … 60 s) instead of a check every 3 s.
        let retry = tools.zones.permissionRetry
        check(retry.pending && retry.currentWait == 3, "idle: Window Zones waits 3 s for Accessibility first")
        var waits: [TimeInterval] = []
        for _ in 0..<6 { retry.fireForTest(); waits.append(retry.currentWait) }
        check(waits == [6, 12, 24, 48, 60, 60] && retry.pending, "idle: and longer each time, at most a minute (\(waits))")
        System.stubPermissions[.accessibility] = .granted
        retry.fireForTest()
        check(!retry.pending && IdleWork.shared.names.contains("zones.tap"), "idle: once Accessibility is granted the wait ends and the mouse watch starts")
        System.stubPermissions[.accessibility] = nil
        _ = model.setEnabled("zones", false)
        check(!IdleWork.shared.names.contains("zones.tap") && !IdleWork.shared.names.contains("zones.permission-retry"), "idle: Window Zones off stops both")

        // Pointer: a click with nothing drawn needs no frames.
        var e = PointerEffects(pointer: .zero)
        e.lastClick = 100
        check(!PointerTool.needsFrames(e, PointerSettings(), now: 100.1), "idle: a click with no pointer effect on starts no frame timer")
        e.highlighterOn = true
        e.marks = [ClickMark(point: .zero, secondary: false, down: 100)]
        check(PointerTool.needsFrames(e, PointerSettings(), now: 100.1), "idle: a highlighted click does animate")

        // A user rule that has to be polled turns the 5 s check on; without it nothing polls.
        check(!IdleWork.shared.names.contains("awake.rule-checks"), "idle: Keep Awake polls nothing without a rule")
        tools.awake.update { $0.rules = [AwakeRule(kind: .cpuAbove)] }
        tools.awake.updateTimers()
        check(IdleWork.shared.items["awake.rule-checks"]?.interval == 5, "idle: a CPU rule checks every 5 s")
        tools.awake.update { $0.rules = [] }
        tools.awake.updateTimers()
        check(!IdleWork.shared.names.contains("awake.rule-checks"), "idle: removing the rule stops the checks")

        c.stopAllTools()
        check(IdleWork.shared.names.isEmpty, "idle: with every tool stopped nothing is left running (\(IdleWork.shared.names.sorted()))")
        IdleWork.shared.reset()
    }

    static func fixChecks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered) {
        // BUG 18: a window listing a huge result list refreshes after a pause that grows with the run time.
        check(SearchController.refreshDelay(lastRun: 0) == 1 && SearchController.refreshDelay(lastRun: 4) == 40 && SearchController.refreshDelay(lastRun: 300) == 120,
              "search: big lists refresh at most every 10 run-times (1-120 s)")
        check(SearchController.deltaInPlaceLimit <= 20_000, "search: only small lists are re-sorted in place on the main thread")
        // BUG 1: the closed-lid offer only with the app's own record.
        let awake = tools.awake
        _ = model.setEnabled("awake", false)
        var st = model.store.load(AwakeState.key, default: AwakeState())
        st.lidModeOn = false
        model.store.save(st, key: AwakeState.key)
        System.stubSleepDisabled = true
        System.resetRecorded()
        _ = model.setEnabled("awake", true)
        check(!System.didRecord("ask awake-lid-restore"), "lid: sleep turned off by another tool brings no offer at start")
        _ = model.setEnabled("awake", false)
        st.lidModeOn = true
        model.store.save(st, key: AwakeState.key)
        System.stubAnswers["awake-lid-restore"] = 0
        System.resetRecorded()
        _ = model.setEnabled("awake", true)
        check(System.didRecord("ask awake-lid-restore") && System.didRecord("admin /usr/bin/pmset -a disablesleep 0") && !awake.state.lidModeOn,
              "lid: our own record (left on) offers to turn sleep back on, and the record goes")
        _ = model.setEnabled("awake", false)
        st.lidModeOn = true
        model.store.save(st, key: AwakeState.key)
        System.stubSleepDisabled = false
        System.resetRecorded()
        _ = model.setEnabled("awake", true)
        check(!System.didRecord("ask awake-lid-restore") && !awake.state.lidModeOn, "lid: our record with sleep already back on is just forgotten")
        System.stubAnswers["awake-lid-restore"] = nil
        awake.update { $0.closedLid = true }
        awake.startIndefinitely()
        check(awake.state.lidModeOn, "lid: turning closed-lid mode on is recorded")
        awake.stop()
        check(!awake.state.lidModeOn, "lid: and turning it off clears the record")
        awake.update { $0.closedLid = false }

        // BUG 2: no read of other apps' data to tell Full Disk Access; the index leaves their folders out.
        let probes = FullDiskAccessProbe.paths(home: NSHomeDirectory())
        check(!probes.contains { FullDiskAccessProbe.isOtherAppsData($0) || $0.contains("/Safari") || $0.contains("/Mail") }, "data: the Full Disk Access check reads only macOS's privacy database")
        check(IndexRules().skipFolder(path: NSHomeDirectory() + "/Library/Containers", name: "Containers", hidden: false)
              && IndexRules().skipFolder(path: NSHomeDirectory() + "/Library/Group Containers", name: "Group Containers", hidden: false),
              "data: the file index leaves other apps' containers out by default")
        check(["Library/Biome", "Library/Weather", "Library/DuetExpertCenter", "Library/Mail", "Pictures/Photos Library.photoslibrary"].allSatisfy {
                  IndexRules().skipFolder(path: NSHomeDirectory() + "/" + $0, name: ($0 as NSString).lastPathComponent, hidden: false) },
              "data: and macOS's own private data folders (refused on the real Mac)")
        check(IndexRules().skipFolder(path: "/Users/someone-else", name: "someone-else", hidden: false) && !IndexRules().skipFolder(path: "/Users/Shared", name: "Shared", hidden: false),
              "data: and other people's home folders (Shared stays)")

        // BUG 3: Esc and clicks on the icon while quick access is open.
        check(QuickAccessEvents.action(.key, keyCode: 53, onIcon: false) == .close, "quick access: Esc closes it")
        check(QuickAccessEvents.action(.key, keyCode: 0, onIcon: false) == .pass, "quick access: other keys go to it")
        check(QuickAccessEvents.action(.rightClick, onIcon: true) == .closeAndMenu, "quick access: right-click on the icon closes it and shows the menu")
        // BUG 13: a click on a quick access row is found by position and acted on, whatever has focus.
        var clicked = 0
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let offscreen = NSWindow(contentRect: root.frame, styleMask: [.borderless], backing: .buffered, defer: true) // never shown
        offscreen.contentView = root
        let catcher = FirstClickArea.CatcherView(frame: NSRect(x: 10, y: 10, width: 100, height: 40))
        catcher.action = { clicked += 1 }
        root.addSubview(catcher)
        FirstClickArea.target(in: root, at: NSPoint(x: 50, y: 30))?.action?()
        let miss = FirstClickArea.target(in: root, at: NSPoint(x: 150, y: 30))
        catcher.isHidden = true
        let hidden = FirstClickArea.target(in: root, at: NSPoint(x: 50, y: 30))
        check(clicked == 1, "quick access: a click is matched to the row under it")
        check(miss == nil && hidden == nil, "quick access: a click is never matched to a hidden row or one it missed")
        check(QuickAccessEvents.action(.leftClick, onIcon: true, option: true) == .closeAndMenu, "quick access: ⌥-click on the icon shows the menu")
        check(QuickAccessEvents.action(.leftClick, onIcon: true) == .close, "quick access: a click on the icon closes it")
        check(QuickAccessEvents.action(.leftClick, onIcon: false) == .pass, "quick access: clicks inside it work as usual")

        // BUG 4: the menu bar item is made once with an autosave name and only hidden for Dock.
        System.resetRecorded()
        model.settings.iconPlacement = .dock
        check(System.didRecord("status item hidden") && !c.statusItemShown, "menu bar item: hidden (not removed) with Dock")
        model.settings.iconPlacement = .menuBar
        check(System.didRecord("status item shown") && c.statusItemShown && !System.didRecord("status item Toolbox"),
              "menu bar item: shown again, the same item (its place is kept)")
        check(AppController.statusItemName == "Toolbox.main", "menu bar item: has an autosave name")

        // BUG 6: one presentation for "not granted" and "not asked yet".
        check(PermissionStatus.notAsked.symbol == PermissionStatus.notGranted.symbol && PermissionStatus.notAsked.tint == PermissionStatus.notGranted.tint,
              "permissions: not asked and not granted look the same everywhere")

        // BUG 7: a line between every pair of Home rows, whatever the sort.
        for sort in ToolSort.allCases {
            model.settings.toolSort = sort
            let list = HomePage.toolList(model)
            let lines = list.filter { HomePage.dividerAfter($0.id, in: list) }.count
            check(lines == list.count - 1 && !HomePage.dividerAfter(list.last?.id ?? "", in: list), "home: \(list.count - 1) lines between \(list.count) rows (\(sort.rawValue))")
        }
        model.settings.toolSort = .alphabetical

        // BUG 9: each icon place has its own note.
        let notes = IconPlacement.allCases.map { $0.note(appName: AppInfo.name) }
        check(Set(notes).count == notes.count && !IconPlacement.dock.note(appName: AppInfo.name).contains("Launchpad"), "icon: every choice has its own note")

        // BUG 10: a File menu with Close and Export…, and the scanner exports from it.
        installMainMenu(c)
        let file = NSApp.mainMenu?.items.first { $0.title == L("File") }?.submenu
        check(file?.items.contains { $0.keyEquivalent == "w" && $0.action == #selector(NSWindow.performClose(_:)) } == true
              && file?.items.contains { $0.title == L("Export…") } == true, "menus: File has Close (⌘W) and Export…")
        let window = NSApp.mainMenu?.items.first { $0.title == L("Window") }?.submenu
        check(window?.items.contains { $0.keyEquivalent == "w" } == false, "menus: ⌘W only once (in File)")
        tools.network.openScanner()
        check(c.windows.exporters["net-scanner"] != nil, "menus: the scanner window gives File › Export… its list")
        c.windows.forget("net-scanner")
        NSApp.mainMenu = nil
    }
}
