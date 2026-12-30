import AppKit
import SwiftUI
import ToolboxCore

/// Off-screen checks of the app layer: a scratch settings domain, a private pasteboard and temporary folders;
/// shows nothing, plays nothing, opens nothing, asks for nothing (System records and answers from stubs).
enum SelfTest {
    private static var passed = 0, failed = 0

    static func check(_ ok: Bool, _ what: String) {
        if ok { passed += 1 } else { failed += 1; print("FAIL:", what) }
    }

    static func wait(_ seconds: Double = 10, until: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !until() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    struct Scratch {
        let suite: String
        let defaults: UserDefaults
        let root: URL
        var data: URL { root.appendingPathComponent("Support") }
        var logs: URL { root.appendingPathComponent("Logs") }
        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            removePreferencesFile(suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// cfprefsd leaves an empty file behind after removePersistentDomain; delete it too.
    static func removePreferencesFile(_ suite: String) {
        CFPreferencesAppSynchronize(suite as CFString)
        let f = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(suite).plist")
        try? FileManager.default.removeItem(at: f)
    }

    static func scratch(_ name: String) -> Scratch {
        let suite = "\(AppInfo.bundleID).\(name).\(getpid())"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("toolbox-\(name)-\(getpid())")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return Scratch(suite: suite, defaults: UserDefaults(suiteName: suite)!, root: root)
    }

    /// Empty preference files earlier runs left (cfprefsd writes them after the domain is removed).
    static func sweepOldScratchFiles() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            for kind in ["selftest", "cli", "snapshot", "unittests", "membench"] where name.hasPrefix("\(AppInfo.bundleID).\(kind).") && name.hasSuffix(".plist") {
                let url = dir.appendingPathComponent(name)
                if (NSDictionary(contentsOf: url)?.count ?? 0) == 0 { try? FileManager.default.removeItem(at: url) }
            }
        }
    }

    /// Every planned tool is built now; the shell's "not built yet" checks use this stand-in entry (self-test only).
    static let standIn = "standin"
    static func addStandIn() {
        guard ToolCatalog.tool(standIn) == nil else { return }
        ToolCatalog.all.append(ToolDescriptor(id: standIn, group: .everyday, name: "Stand-in Tool", symbol: "star", summary: "Not built (self-test).",
                                              intro: "Self-test only.", milestone: 11))
    }
    static func removeStandIn() { ToolCatalog.all.removeAll { $0.id == standIn } }

    static func run() -> Bool {
        sweepOldScratchFiles()
        addStandIn()
        defer { removeStandIn() }
        let pb = NSPasteboard(name: NSPasteboard.Name("\(AppInfo.bundleID).selftest.\(getpid())"))
        System.pasteboard = pb
        defer { pb.releaseGlobally() }
        let sc = scratch("selftest")
        defer { sc.cleanUp() }
        System.scratchRoot = sc.root

        idleChecks()
        settingsChecks(sc)
        let model = AppModel(defaults: sc.defaults, dataFolder: sc.data, logFolder: sc.logs)
        let controller = AppController(model: model)
        let tools = Tools.registerAll(model, controller)
        controller.cliFolder = sc.root.appendingPathComponent("bin")
        controller.diagnosticReports = sc.root.appendingPathComponent("DiagnosticReports")
        controller.reports.destination = sc.root.appendingPathComponent("Desktop")
        controller.updater.feedURL = nil

        startChecks(model, controller)
        toolChecks(model, controller)
        menuChecks(model, controller)
        permissionChecks(model, controller)
        shortcutChecks(model, controller)
        updateChecks(model, controller)
        backupChecks(model, controller, sc)
        cliChecks(sc)
        urlChecks(model, controller)
        searchChecks(model)
        supportChecks(model, controller, sc)
        windowChecks(model, controller)
        zonesChecks(model, controller, tools.zones, sc)
        workspacesChecks(model, controller, tools.workspaces, tools.zones, sc)
        awakeChecks(model, controller, tools.awake, sc)
        pointerChecks(model, controller, tools.pointer, sc)
        fileToolsChecks(model, controller, tools.filetools, sc)
        fileToolsRoundChecks(model, controller, tools.filetools, sc)
        previewsChecks(model, controller, tools.previews, sc)
        searchToolChecks(model, controller, tools.search, sc)
        diskChecks(model, controller, tools.disk, sc)
        diagChecks(model, controller, tools.system, sc)
        networkChecks(model, controller, tools.network, sc)
        presenterChecks(model, controller, tools.presenter, sc)
        fixChecks(model, controller, tools)
        fixRound4Checks(model, controller, tools, sc)
        fixRound5Checks(model, controller, tools)
        fixRound6Checks(model, controller, tools, sc)
        fixRound7Checks(model, controller, tools, sc)
        fixRound8Checks(model, controller, tools, sc)
        fixRound9Checks(model, controller, tools, sc)
        fixRound10Checks(model, controller, tools, sc)
        fixRound11Checks(model, controller, tools, sc)
        fixRound12Checks(model, controller, tools, sc)
        fixRound13Checks(model, controller, tools, sc)
        fixRound14Checks(model, controller, tools, sc)
        fixRound15Checks(model, controller, tools, sc)
        fixRound17Checks(model, tools)

        print("Self-test: \(passed) passed, \(failed) failed")
        return failed == 0
    }

    // MARK: Settings storage

    static func settingsChecks(_ sc: Scratch) {
        // Damaged settings: reported, copy kept, defaults used.
        sc.defaults.set("{broken", forKey: AppSettings.key)
        let m = AppModel(defaults: sc.defaults, dataFolder: sc.data, logFolder: sc.logs)
        check(m.store.problems.count == 1, "damaged settings are noticed")
        let c = AppController(model: m)
        System.resetRecorded()
        System.stubAnswers["damaged-settings"] = 0
        c.handleDamagedSettings()
        check(System.didRecord("ask damaged-settings"), "damaged settings: the user is asked")
        let copies = (try? FileManager.default.contentsOfDirectory(atPath: sc.data.appendingPathComponent("Damaged settings").path)) ?? []
        check(copies.count == 1, "a copy of the damaged settings is kept")
        check(m.store.problems.isEmpty && m.settings == AppSettings(), "defaults are used after Use Defaults")
        sc.defaults.removePersistentDomain(forName: sc.suite)
        try? FileManager.default.removeItem(at: sc.data)

        // Saved at once and read back.
        let a = AppModel(defaults: sc.defaults, dataFolder: sc.data, logFolder: sc.logs)
        a.settings.theme = .dark
        a.settings.updateSchedule = .weekly
        let b = AppModel(defaults: sc.defaults, dataFolder: sc.data, logFolder: sc.logs)
        check(b.settings.theme == .dark && b.settings.updateSchedule == .weekly, "settings are saved at once and read back")
        sc.defaults.removePersistentDomain(forName: sc.suite)
    }

    // MARK: Start

    static func startChecks(_ model: AppModel, _ c: AppController) {
        System.resetRecorded()
        c.start(launchedAtLogin: false)
        check(System.didRecord("status item"), "menu bar item is made (recorded only)")
        check(System.didRecord("window welcome"), "first run opens Welcome")
        check(model.state.welcomeDone && model.state.lastSeenVersion == AppInfo.version, "first run is remembered")
        check(FileManager.default.fileExists(atPath: model.log.current.path), "a log session is started")
        c.windows.close("welcome")

        // Next start after an update: What's new.
        model.state.lastSeenVersion = "0.0.1"
        System.resetRecorded()
        let c2 = AppController(model: model)
        c2.diagnosticReports = c.diagnosticReports
        c2.updater.feedURL = nil
        c2.start(launchedAtLogin: false)
        check(System.didRecord("window whats-new"), "after an update What's new opens once")
        System.resetRecorded()
        let c3 = AppController(model: model)
        c3.diagnosticReports = c.diagnosticReports
        c3.updater.feedURL = nil
        c3.start(launchedAtLogin: true)
        check(!System.didRecord("window"), "started at login: no window")
        model.settings.iconPlacement = .none
        System.resetRecorded()
        let c4 = AppController(model: model)
        c4.diagnosticReports = c.diagnosticReports
        c4.updater.feedURL = nil
        c4.start(launchedAtLogin: false)
        check(System.didRecord("window settings"), "with the icon hidden, opening the app opens Settings")
        model.settings.iconPlacement = .menuBar

        // Theme and Dock icon apply at once.
        model.settings.theme = .dark
        check(NSApp.appearance?.name == .darkAqua, "theme applies at once")
        model.settings.theme = .system
        check(NSApp.appearance == nil, "theme follows the system again")
        System.resetRecorded()
        c.windows.show("probe", title: "t", size: CGSize(width: 300, height: 300), min: CGSize(width: 200, height: 200)) { Text("x") }
        check(System.didRecord("dock icon on"), "Dock icon shows while a window is open")
        c.windows.close("probe")
        check(System.didRecord("dock icon off"), "Dock icon goes when the windows close")
        c.attach()
    }

    // MARK: Tools

    /// A built tool for the checks: counts starts and stops, has a command and a menu section.
    final class FakeTool: ToolModule {
        let id: String
        var starts = 0, stops = 0, busy: String?, ran: [String] = []
        init(id: String) { self.id = id }
        func setActive(_ active: Bool) { if active { starts += 1 } else { stops += 1 } }
        var busyDescription: String? { busy }
        func menuItems() -> [NSMenuItem] { [ClosureMenuItem(title: "Fake action") {}] }
        func settingsContent() -> AnyView { AnyView(Text("Fake settings")) }
        var commands: [ShortcutCommand] {
            [ShortcutCommand(id: "\(id).go", title: "Fake go", owner: id, defaultShortcut: Shortcut(keyCode: 5, modifiers: Shortcut.control | Shortcut.option | Shortcut.command, keyLabel: "G"))]
        }
        func perform(_ commandID: String) { ran.append(commandID) }
        var openWindow: (() -> Void)? { { [weak self] in self?.ran.append("window") } }
        var menuBarText: String? { "12m" }
        func run(_ action: String, arguments: [String]) throws -> String {
            guard action == "go" else { throw ToolError(message: "no") }
            ran.append("run \(arguments.joined(separator: ","))"); return "ok"
        }
        var settingEntries: [SettingEntry] { [SettingEntry(id: "\(id).fake", title: "Fake setting", page: id, pageTitle: "Fake", symbol: "star")] }
        var defaultSettings: [String: Any] { ["level": 1] }
        func resetSettings() { ran.append("reset") }
    }

    static func toolChecks(_ model: AppModel, _ c: AppController) {
        check(model.setEnabled(standIn, true) != nil, "a tool that isn't built can't be switched on")
        check(ToolCatalog.all.allSatisfy { model.module($0.id) != nil }, "every planned tool has a module (placeholder)")
        // Stand in a built tool, as a later milestone will register one.
        let fake = FakeTool(id: standIn)
        model.register(fake)
        ToolCatalog.setBuilt(standIn, true)
        check(model.module(standIn) === fake, "a milestone can register its tool")
        check(model.setEnabled(standIn, true) == nil && fake.starts == 1 && c.activeToolIDs.contains(standIn), "switching a tool on starts it at once")
        check(c.hotKeys.keys["standin.go"] != nil, "a tool's shortcuts register when it starts")
        c.hotKeys.keys["standin.go"]?.fire()
        check(fake.ran.contains("standin.go"), "a tool's shortcut runs its command")
        model.settings.paused = true
        check(fake.stops == 1 && c.activeToolIDs.isEmpty, "Pause stops every tool without changing the switches")
        check(model.isEnabled(ToolCatalog.tool(standIn)!), "the switch stays on while paused")
        model.settings.paused = false
        check(fake.starts == 2, "Resume starts it again")
        check(model.setEnabled("nonsense", true) != nil, "unknown tools are refused with a reason")
        model.managed = ManagedPolicy(forcedTools: [standIn: true])
        check(model.setEnabled(standIn, false)?.contains("organisation") == true, "managed tools can't be changed")
        model.managed = ManagedPolicy()
        // Menu section and the text next to the icon.
        let menu = MenuBuilder.build(c)
        check(menu.items.contains { $0.title == "Fake action" } && menu.items.contains { $0.title == ToolGroup.everyday.title },
              "a tool that is on gets its section in the menu bar menu")
        check(ToolStates.quickAccessItems(model.settings).map(\.id).filter { $0 == standIn } == [standIn], "a tool that is on appears in quick access")
        // A tool row in quick access opens the tool's window (BUG 13); the popover's view takes the first click.
        fake.ran = []
        c.openFromQuickAccess(standIn)
        check(fake.ran == ["window"], "quick access: a tool row opens the tool's window")
        // Quitting while it works.
        fake.busy = "Keeping awake until 18:00"
        System.stubAnswers["quit-busy"] = 0
        check(!c.shouldQuit(), "busy work: Quit anyway? → Continue keeps the app running")
        System.stubAnswers["quit-busy"] = 1
        check(c.shouldQuit(), "busy work: Quit anyway? → Quit")
        fake.busy = nil
        // Links and command-line actions reach it.
        c.handleURL(URL(string: "\(AppInfo.scheme)://run/standin/go?minutes=30")!)
        check(fake.ran.contains("run minutes=30"), "a link runs a tool action")
        c.handleURL(URL(string: "\(AppInfo.scheme)://tool/standin")!)
        check(fake.ran.contains("window"), "a link opens a tool's window")
        check(model.setEnabled(standIn, false) == nil && fake.stops == 2, "switching off stops it")
        ToolCatalog.setBuilt(standIn, false)
        model.register(PlaceholderTool(id: standIn))
        model.settings.enabled = [:]
        c.syncTools()
        check(c.shouldQuit(), "nothing running: quit without asking")
    }

    // MARK: Menu bar menu and popover

    static func menuChecks(_ model: AppModel, _ c: AppController) {
        let menu = MenuBuilder.build(c)
        let titles = menu.items.map(\.title)
        check(titles.contains(L("Settings…")) && titles.contains(L("Check for Updates…")) && titles.contains(Lf(L("Quit %@"), AppInfo.name)),
              "menu has Settings, Check for Updates and Quit")
        check(menu.items.contains { $0.isAlternate && $0.title == L("Show Log…") }, "holding ⌥ shows extra items")
        check(!titles.contains { $0.hasPrefix(L("Update available")) }, "no update item without an update")
        model.update.phase = .available(Release(version: AppVersion("9.0.0")!, name: "9", notes: "", publishedAt: nil, pageURL: nil, downloadURL: nil, isPrerelease: false))
        check(MenuBuilder.build(c).items.first?.title.hasPrefix(L("Update available")) == true, "Update available is on top")
        model.update.phase = .idle
        model.settings.paused = true
        check(MenuBuilder.build(c).items.contains { $0.title == L("Resume All Tools") }, "paused: menu offers Resume")
        model.settings.paused = false
        System.resetRecorded()
        c.perform(AppCommands.menuAtPointer.id)
        check(System.didRecord("menu at pointer"), "shortcut shows the menu at the pointer")
        c.perform(AppCommands.quickAccess.id)
        check(System.didRecord("quick access"), "shortcut shows quick access")
        c.perform(AppCommands.pause.id)
        check(model.settings.paused, "shortcut pauses all tools")
        c.perform(AppCommands.pause.id)
        check(StatusIcon.image(updateDot: false).isTemplate && !StatusIcon.image(updateDot: true).isTemplate, "menu bar icon: template, with an update dot variant")
    }

    // MARK: Permissions

    static func permissionChecks(_ model: AppModel, _ c: AppController) {
        System.stubPermissions = [.accessibility: .granted, .screenRecording: .notGranted, .fullDiskAccess: .notGranted]
        model.refreshPermissions()
        check(model.status(.accessibility) == .granted && model.status(.screenRecording) == .notGranted, "permission statuses are read")
        check(model.missingPermissions(ToolCatalog.tool("zones")!) == [.screenRecording], "a tool's missing permissions are listed")
        check(model.tools(needing: .fullDiskAccess).map(\.id).contains("search"), "which tools need a permission")
        System.resetRecorded()
        c.grant(.screenRecording)
        check(System.didRecord("open pane screenRecording"), "Grant… opens the exact System Settings page")
        check(System.didRecord("request screenRecording"), "Grant… asks macOS first, so the app is listed (bug 41)")
        System.resetRecorded()
        c.grant(.inputMonitoring)
        check(System.didRecord("request inputMonitoring") && System.didRecord("open pane inputMonitoring"),
              "Grant… for Input Monitoring asks macOS, then opens its page (bug 41)")
        System.resetRecorded()
        c.grant(.fullDiskAccess)
        check(System.didRecord("window fda"), "Full Disk Access opens the guide")
        c.windows.close("fda")
        // Admin prompt: installing the command-line link where the folder isn't writable.
        let ro = c.cliFolder
        c.cliFolder = URL(fileURLWithPath: "/System/Library/NotWritable")
        System.resetRecorded()
        System.stubAdminResult = .failure(.init(message: "cancelled", cancelled: true))
        let msg = c.installCommandLineTool()
        check(System.didRecord("admin mkdir -p"), "installing in a protected folder asks for an admin password (recorded)")
        check(msg.contains("sudo ln -sf"), "cancelled admin prompt explains how to install by hand")
        System.stubAdminResult = .success("")
        c.cliFolder = ro
        try? FileManager.default.createDirectory(at: ro, withIntermediateDirectories: true)
        let ok = c.installCommandLineTool()
        let link = ro.appendingPathComponent(AppInfo.cliName)
        check(ok.contains("installed") && (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil, "command-line link installed in a writable folder")
        // Login item.
        System.resetRecorded()
        try? System.setLoginItem(true)
        check(System.didRecord("login item on") && System.loginItemStatus == .on, "launch at login (recorded)")
        try? System.setLoginItem(false)
    }

    // MARK: Shortcuts

    static func shortcutChecks(_ model: AppModel, _ c: AppController) {
        let go = Shortcut(keyCode: 5, modifiers: Shortcut.control | Shortcut.option | Shortcut.command, keyLabel: "G")
        model.setShortcut(go, for: AppCommands.quickAccess)
        check(AppCommands.quickAccess.current(in: model.settings) == go, "a shortcut is saved")
        check(c.hotKeys.keys[AppCommands.quickAccess.id] != nil, "changing a shortcut registers it at once")
        System.resetRecorded()
        c.hotKeys.keys[AppCommands.quickAccess.id]?.fire()
        check(System.didRecord("quick access"), "pressing the shortcut runs its command")
        model.setShortcut(go, for: AppCommands.settings)
        check(model.conflicts.count == 1, "two commands on one shortcut is a conflict")
        check(model.clash(for: go, command: AppCommands.settings)?.contains(AppCommands.quickAccess.title) == true, "the field says which tool uses it")
        model.settings.ignoredConflicts.append("\(go.keysID)|\(AppCommands.settings.id)")
        check(model.conflicts.isEmpty, "ignoring a conflict hides it")
        model.settings.ignoredConflicts = []
        model.setShortcut(nil, for: AppCommands.settings)
        let spotlight = Shortcut(keyCode: 49, modifiers: Shortcut.command, keyLabel: "Space")
        check(model.clash(for: spotlight, command: AppCommands.settings)?.contains("macOS") == true, "macOS shortcuts are flagged")
        model.resetShortcut(AppCommands.quickAccess)
        check(AppCommands.quickAccess.current(in: model.settings) == nil, "reset to default")
    }

    // MARK: Updates

    static func updateChecks(_ model: AppModel, _ c: AppController) {
        let u = c.updater
        u.feedURL = nil
        var done = false
        Task { await u.check(manual: true); done = true }
        wait { done }
        check(model.update.phase == .off && u.statusText == L("Update checks are off in this build."), "empty update URL turns checks off")

        u.feedURL = URL(string: "https://example.invalid/releases")
        let feed = #"[{"tag_name":"v99.0.0","name":"Big","body":"notes","html_url":"https://example.invalid/r","assets":[{"name":"T.dmg","browser_download_url":"https://example.invalid/t.dmg"}]}]"#
        System.stubFetch = { _ in Data(feed.utf8) }
        System.resetRecorded()
        done = false
        Task { await u.check(manual: false); done = true }
        wait { done }
        check(model.update.available?.version.description == "99.0.0", "a newer release is found")
        check(System.didRecord("notify An update is available"), "an automatic check announces it with a notification")
        check(model.state.lastUpdateCheck != nil && !model.state.lastCheckFailed, "last check is remembered")
        System.resetRecorded()
        u.download(model.update.available!)
        check(System.didRecord("open https://example.invalid/t.dmg"), "Download opens the disk image")
        u.skip(model.update.available!)
        System.resetRecorded()
        done = false
        Task { await u.check(manual: false); done = true }
        wait { done }
        check(!System.didRecord("notify"), "a skipped version isn't announced again")

        System.stubFetch = { _ in throw URLError(.timedOut) }
        done = false
        Task { await u.check(manual: true); done = true }
        wait { done }
        check(model.state.lastCheckFailed && u.statusText.contains("Try again"), "a failed check says so")

        var tries = 0
        System.stubFetch = { _ in tries += 1; if tries < 3 { throw URLError(.timedOut) }; return Data(feed.utf8) }
        var notes: [Release] = []
        done = false
        Task { notes = (try? await u.releaseNotes(waits: [0, 0])) ?? []; done = true }
        wait { done }
        check(tries == 3 && notes.count == 1, "release notes: three tries")
        System.stubFetch = nil
        u.feedURL = nil
        done = false
        Task { notes = (try? await u.releaseNotes()) ?? []; done = true }
        wait { done }
        check(notes == BundledReleaseNotes.all, "with checks off, the bundled notes are shown")
        model.update.phase = .idle
        model.state.skippedVersion = ""
    }

    // MARK: Backups

    static func backupChecks(_ model: AppModel, _ c: AppController, _ sc: Scratch) {
        let b = c.backups
        model.settings.backupFolder = sc.root.appendingPathComponent("Backups").path
        try? FileManager.default.createDirectory(at: model.dataFolder.appendingPathComponent("Layouts"), withIntermediateDirectories: true)
        try? Data("layout".utf8).write(to: model.dataFolder.appendingPathComponent("Layouts/main.json"))
        try? FileManager.default.createDirectory(at: model.dataFolder.appendingPathComponent("History"), withIntermediateDirectories: true)
        try? Data("h".utf8).write(to: model.dataFolder.appendingPathComponent("History/recent.json"))
        model.settings.theme = .light
        b.backUp()
        check(b.result?.text == L("Backup done.") && b.backupFiles().count == 1, "Back Up writes a file")
        check(b.latest?.matches == true, "current settings match the backup")
        b.backUp()
        check(b.result?.text == L("Nothing changed since the last backup."), "no new file when nothing changed")
        model.settings.theme = .dark
        try? Data("changed".utf8).write(to: model.dataFolder.appendingPathComponent("Layouts/main.json"))
        b.refresh()
        check(b.latest?.matches == false, "a change shows the settings differ")
        System.stubAnswers["restore"] = 0
        b.restoreLatest()
        check(model.settings.theme == .light, "restore puts settings back and applies them")
        check((try? String(contentsOf: model.dataFolder.appendingPathComponent("Layouts/main.json"), encoding: .utf8)) == "layout", "restore puts layouts back")

        let export = sc.root.appendingPathComponent("out.\(AppInfo.backupExtension)")
        b.export(to: export, includeHistory: false)
        let doc = try? BackupDocument.decode(Data(contentsOf: export))
        check(doc?.files["Layouts/main.json"] != nil && doc?.files["History/recent.json"] == nil, "export can leave history out")
        model.settings.theme = .dark
        System.stubAnswers["import"] = 1
        b.importFile(export)
        check(model.settings.theme == .dark, "Import asks first (Cancel keeps settings)")
        System.stubAnswers["import"] = 0
        b.importFile(export)
        check(model.settings.theme == .light, "Import replaces settings")
        let junk = sc.root.appendingPathComponent("junk.\(AppInfo.backupExtension)")
        try? Data("nope".utf8).write(to: junk)
        b.importFile(junk)
        check(b.result?.isError == true && b.result?.text.contains("damaged") == true, "a damaged file is reported")

        b.resetAll(keepData: true)
        check(model.settings == AppSettings() && FileManager.default.fileExists(atPath: model.dataFolder.appendingPathComponent("Layouts/main.json").path),
              "reset all, keeping layouts")
        b.resetAll(keepData: false)
        check(!FileManager.default.fileExists(atPath: model.dataFolder.appendingPathComponent("Layouts").path), "reset everything removes layouts")
        model.settings.backupFolder = ""
    }

    // MARK: Command line

    static func cliChecks(_ sc: Scratch) {
        let cli = scratch("cli")
        defer { cli.cleanUp() }
        func run(_ a: [String]) -> CLIRunner.Outcome {
            guard let inv = try? CLIParser.parse(a + ["--domain", cli.suite]) else { return .init(output: "parse error", code: 2) }
            return CLIRunner.run(inv, managed: ManagedPolicy(forcedTools: ["disk": true]))
        }
        System.resetRecorded()
        check(run(["list"]).output.contains("awake"), "cli list")
        check(run(["--list", "--json"]).output.hasPrefix("["), "cli list --json")
        check(run(["status", "search"]).output.contains("Full Disk Access"), "cli status")
        let en = run(["enable", "standin"])
        check(en.code == 1 && en.output.contains("later version"), "cli enable of a tool not built yet fails with a reason")
        check(run(["disable", "disk"]).code == 1, "cli refuses managed tools")
        check(run(["disable", "zones"]).code == 0, "cli disable")
        check(System.didRecord("post reload"), "the running app is told to reload")
        check(run(["set", "app.updateSchedule", "weekly"]).code == 0 && run(["get", "app.updateSchedule"]).output == "\"weekly\"", "cli set and get")
        let bad = run(["set", "app.updateSchedule", "sometimes"])
        check(bad.code == 1 && run(["get", "app.updateSchedule"]).output == "\"weekly\"", "an invalid value is refused and undone")
        check(run(["get", "app.theme"]).output == "\"system\"", "get falls back to the default")
        check(run(["run", "standin", "start"]).code == 1, "cli run on a tool not built yet fails")
        check(run(["version"]).output.contains(AppInfo.version), "cli version")
        // apply a settings file
        let file = cli.root.appendingPathComponent("s.\(AppInfo.backupExtension)")
        let doc = BackupDocument(appVersion: AppInfo.version, createdAt: Date(), sourceMac: "", settings: [AppSettings.key: #"{"theme":"dark"}"#], files: [:])
        try? doc.encoded().write(to: file)
        check(run(["apply", file.path]).code == 0 && run(["get", "app.theme"]).output == "\"dark\"", "cli apply")
        System.resetRecorded()
        _ = run(["open", "general"])
        check(System.didRecord("open \(AppInfo.scheme)://settings/general"), "cli open goes through the URL scheme")
    }

    // MARK: URL scheme

    static func urlChecks(_ model: AppModel, _ c: AppController) {
        System.resetRecorded()
        c.handleURL(URL(string: "\(AppInfo.scheme)://settings/keyboard")!)
        check(c.nav.page == "keyboard" && System.didRecord("window settings"), "link opens a Settings page")
        c.handleURL(URL(string: "\(AppInfo.scheme)://tool/standin")!)
        check(c.nav.page == "standin", "link opens a tool's page (a tool not built yet, or one without a window)")
        c.handleURL(URL(string: "\(AppInfo.scheme)://enable/standin")!)
        check(c.lastMessage.contains("later version"), "link to switch on a tool not built yet explains why")
        model.settings.allowURLActions = false
        c.handleURL(URL(string: "\(AppInfo.scheme)://disable/zones")!)
        check(c.lastMessage.contains("may not"), "links can be barred from changing tools")
        model.settings.allowURLActions = true
        c.handleURL(URL(string: "\(AppInfo.scheme)://bogus")!)
        check(c.lastMessage.contains("doesn't understand"), "an unknown link is reported")
        System.resetRecorded()
        c.handleURL(URL(string: "\(AppInfo.scheme)://help/permissions")!)
        check(System.didRecord("window help"), "link opens help")
        for n in ["settings", "help"] { c.windows.close(n) }
    }

    // MARK: Search

    static func searchChecks(_ model: AppModel) {
        let entries = SettingsIndex.entries(model: model)
        check(SettingsSearch.search("updates", in: entries).first?.id == "general.updates", "search finds Updates")
        check(SettingsSearch.search("full disk", in: entries).first?.id == "general.permissions", "search finds permissions by keyword")
        check(SettingsSearch.search("treemap", in: entries).first?.page == "disk", "search finds a tool by keyword")
        let nav = SettingsNavigation()
        nav.query = "theme"
        nav.queryChanged { entries }
        check(nav.suggestions.isEmpty, "suggestions wait for typing to stop")
        wait(2) { !nav.suggestions.isEmpty }
        check(nav.suggestions.first?.id == "general.theme" && nav.suggestions.count <= 5, "suggestions appear after 0.5 s (up to 5)")
        nav.open("general", highlight: "general.theme")
        check(nav.page == "general" && nav.highlight == "general.theme", "picking a result opens the page and highlights the setting")
    }

    // MARK: Logs, bug report, crash, warnings, quitting

    static func supportChecks(_ model: AppModel, _ c: AppController, _ sc: Scratch) {
        model.log.log("self-test line")
        check(model.log.sessions().first?.text.contains("self-test line") == true, "log keeps sessions")

        var finished = false
        c.reports.create { finished = true }
        wait(30) { finished }
        if case .done(let url) = c.reports.phase {
            check(FileManager.default.fileExists(atPath: url.path) && url.pathExtension == "zip", "bug report zip is made")
            let list = Process()
            list.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            list.arguments = ["-l", url.path]
            let pipe = Pipe()
            list.standardOutput = pipe
            try? list.run()
            list.waitUntilExit()
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            check(out.contains("settings.json") && out.contains("Logs/"), "bug report holds logs and settings")
        } else { check(false, "bug report: \(c.reports.phase)") }

        // Crash from the last run.
        let reports = c.diagnosticReports
        try? FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
        model.state.lastCrashCheck = Date().addingTimeInterval(-60)
        try? Data("Crashed thread 0".utf8).write(to: reports.appendingPathComponent("\(AppInfo.executable)-2027-01-01-120000.ips"))
        System.resetRecorded()
        c.reports.checkForCrash(in: reports, controller: c)
        check(System.didRecord("window crash") && c.reports.crashLog?.text.contains("Crashed") == true, "a crash from last time is offered for reporting")
        c.reports.reportCrash(comment: "it broke")
        check(System.pasteboard.string(forType: .string)?.contains("Crashed") == true, "the crash log goes on the (private) clipboard")
        c.windows.close("crash")
        System.resetRecorded()
        c.reports.checkForCrash(in: reports, controller: c)
        check(!System.didRecord("window crash"), "the same crash isn't offered twice")

        // Don't show again, and Reset warnings.
        System.resetRecorded()
        let r1 = System.ask("x", title: "t", text: "", buttons: ["A", "B"], suppression: model.suppression("demo"))
        check(r1 == 0 && System.didRecord("ask x"), "a warning is asked")
        model.hide("demo")
        System.resetRecorded()
        _ = System.ask("x", title: "t", text: "", buttons: ["A", "B"], suppression: model.suppression("demo"))
        check(!System.didRecord("ask x"), "a hidden warning isn't shown")
        model.settings.hiddenWarnings = []
        check(!model.isHidden("demo"), "Reset warnings brings it back")

        System.resetRecorded()
        c.quitAsking()
        check(System.didRecord("ask quit"), "the Settings footer's Quit asks first")

        // Move to Applications: classification only (no offer in the self-test).
        check(InstallLocation.classify("/Volumes/X/A.app", home: NSHomeDirectory()).offersMove, "starting from a disk image offers the move")
        check(Permissions.windowControlName.contains(L("Accessibility")), "window control permission is named")
    }

    // MARK: Windows (built off screen)

    static func windowChecks(_ model: AppModel, _ c: AppController) {
        System.resetRecorded()
        for (name, open) in [("settings", { c.openSettings() }), ("welcome", { c.openWelcome() }), ("whats-new", { c.openWhatsNew() }),
                             ("conflicts", { c.openConflicts() }), ("bug-report", { c.openBugReport() }), ("logs", { c.openLogs() }),
                             ("help", { c.openHelp() }), ("about", { c.openAbout() }), ("fda", { c.openFullDiskAccessGuide() })] as [(String, () -> Void)] {
            open()
            let w = c.windows.windows[name]
            check(w != nil && System.didRecord("window \(name)"), "\(name) window is made (not shown)")
            if let w {
                check(w.contentMinSize.width >= 420 && w.contentMinSize.height >= 270, "\(name) window has a minimum size")
                check(!w.isVisible, "\(name) window stays off screen")
            }
        }
        check(c.windows.windows["bug-report"]?.styleMask.contains(.resizable) == false, "bug report window is fixed size")
        check(c.windows.windows["settings"]?.contentMinSize == CGSize(width: 480, height: 480), "Settings minimum 480×480")
        for v in [AnyView(SettingsRoot(model: model, controller: c, nav: c.nav)), AnyView(QuickAccessView(model: model, controller: c, close: {}))] {
            let host = NSHostingView(rootView: v.frame(width: 600, height: 500))
            host.frame = CGRect(x: 0, y: 0, width: 600, height: 500)
            host.layoutSubtreeIfNeeded()
            check(host.fittingSize.width > 0, "view lays out off screen")
        }
    }
}

/// Draws the windows into PNG files off screen, at their minimum and at a laptop size.
enum Snapshot {
    static func run(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        SelfTest.sweepOldScratchFiles()
        let sc = SelfTest.scratch("snapshot")
        defer { sc.cleanUp() }
        System.scratchRoot = sc.root
        System.stubPermissions = [.accessibility: .granted, .screenRecording: .notGranted, .fullDiskAccess: .notGranted, .notifications: .granted]
        let model = AppModel(defaults: sc.defaults, dataFolder: sc.data, logFolder: sc.logs)
        model.refreshPermissions()
        model.log.startSession(version: AppInfo.version)
        model.log.log("Snapshot run")
        let c = AppController(model: model)
        let tools = Tools.registerAll(model, c)
        let zones = tools.zones
        c.updater.feedURL = nil
        model.update.phase = .upToDate
        model.state.lastUpdateCheck = Date()

        let only = ProcessInfo.processInfo.environment["TOOLBOX_SNAPSHOT_ONLY"].map { $0.split(separator: ",").map(String.init) }
        func save<V: View>(_ view: V, _ name: String, _ w: CGFloat, _ h: CGFloat?) {
            // TOOLBOX_SNAPSHOT_ONLY=prefix,prefix renders only those pictures (quicker layout checks).
            if let only, !only.contains(where: { name.hasPrefix($0) }) { return }
            // Full-length pages are measured at their width (unconstrained, some text measures oddly narrow and tall).
            let content = view.frame(width: h == nil ? w : nil).environmentObject(c.nav).background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: AnyView(content))
            host.frame.size = CGSize(width: w, height: h ?? 100)
            if h == nil { host.frame.size = CGSize(width: w, height: max(100, host.fittingSize.height)) }
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        func settings(_ page: String, _ name: String, _ w: CGFloat, _ h: CGFloat) {
            c.nav.open(page)
            save(SettingsRoot(model: model, controller: c, nav: c.nav), name, w, h)
        }
        settings("home", "settings-home-laptop", 1100, 720)
        settings("home", "settings-home-min", 480, 480)
        // Short but wide: the sidebar's full list and the Welcome / Quit links must all be reachable (they scroll).
        settings("presenter", "settings-sidebar-short", 800, 480)
        settings("general", "settings-general-min", 480, 480)
        settings("general", "settings-general-laptop", 1100, 720)
        settings("system", "settings-tool-laptop", 1100, 720)
        settings("system", "settings-tool-min", 480, 480)
        settings("zones", "settings-zones-laptop", 1100, 720)
        settings("zones", "settings-zones-min", 480, 480)
        settings("workspaces", "settings-workspaces-laptop", 1100, 720)
        settings("workspaces", "settings-workspaces-min", 480, 480)
        settings("keyboard", "settings-keyboard", 1000, 600)
        model.settings.showAdvanced = true
        settings("all-settings", "settings-all", 1000, 600)
        c.nav.query = "update"
        settings("settings-search", "settings-search", 1000, 600)
        // Full pages without scrolling (to check every part is reachable and laid out).
        save(GeneralPage(model: model, controller: c, backups: c.backups, wide: true).padding(24), "page-general-full", 800, nil)
        save(HomePage(model: model, controller: c, wide: false).padding(24), "page-home-narrow-full", 480, nil)
        save(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("zones")!, wide: false).padding(24), "page-tool-narrow-full", 480, nil)
        save(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("zones")!, wide: true).padding(24), "page-zones-wide-full", 900, nil)
        save(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("workspaces")!, wide: false).padding(24), "page-workspaces-narrow-full", 480, nil)
        save(QuickAccessView(model: model, controller: c, close: {}), "quick-access", 400, 516)
        save(ShortcutRecorderSheet(model: model, command: AppCommands.quickAccess, close: {},
                                   captured: Shortcut(keyCode: 0, modifiers: Shortcut.option, keyLabel: "A")), "shortcut-sheet", 498, 220)
        save(WelcomeView(model: model, controller: c, page: "start"), "welcome-laptop", 1100, 700)
        save(WelcomeView(model: model, controller: c, page: "start"), "welcome-min", 480, 480)
        save(WelcomeView(model: model, controller: c, page: "setup"), "welcome-setup", 1100, 700)
        save(WelcomeView(model: model, controller: c, page: "zones"), "welcome-intro", 1100, 700)
        save(WhatsNewView(controller: c), "whats-new", 1100, 700)
        let go = Shortcut(keyCode: 49, modifiers: Shortcut.command, keyLabel: "Space")
        model.setShortcut(go, for: AppCommands.quickAccess)
        model.setShortcut(go, for: AppCommands.settings)
        save(ConflictsView(model: model, controller: c), "conflicts", 900, 700)
        save(ConflictsView(model: model, controller: c), "conflicts-min", 480, 600)
        save(BugReportView(reports: c.reports, controller: c), "bug-report", 480, 270)
        c.reports.crashLog = (URL(fileURLWithPath: "/tmp/\(AppInfo.executable)-2027-01-01.ips"), "Process: GrabwellToolbox\nCrashed Thread: 0\n…")
        save(CrashReportView(reports: c.reports, model: model, controller: c), "crash-report", 640, 520)
        save(LogsView(model: model), "logs", 820, 560)
        save(HelpView(model: model, controller: c, initial: "permissions"), "help", 860, 600)
        save(HelpView(model: model, controller: c, initial: "permissions"), "help-min", 480, 400)
        save(AboutView(controller: c), "about", 420, 400)
        save(FullDiskAccessGuide(model: model, controller: c), "fda-guide", 540, 560)
        zoneSnapshots(zones, save: save, nsview: { v, name in
            let window = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = v
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        })
        workspaceSnapshots(tools.workspaces, save: save)
        settings("awake", "settings-awake-laptop", 1100, 720)
        settings("awake", "settings-awake-min", 480, 480)
        settings("pointer", "settings-pointer-laptop", 1100, 720)
        settings("pointer", "settings-pointer-min", 480, 480)
        everydaySnapshots(tools.awake, tools.pointer, model: model, c: c, save: save, write: { rep, name in
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        })
        fileToolsSnapshots(tools.filetools, model: model, c: c, root: sc.root, save: save, settings: settings)
        previewsSnapshots(tools.previews, model: model, c: c, root: sc.root, dir: dir, save: save, settings: settings)
        searchSnapshots(tools.search, model: model, c: c, root: sc.root, dir: dir, save: save, settings: settings)
        diskSnapshots(tools.disk, model: model, c: c, root: sc.root, save: save, settings: settings)
        diagSnapshots(tools.system, model: model, c: c, root: sc.root, save: save, settings: settings)
        networkSnapshots(tools.network, model: model, c: c, root: sc.root, save: save, settings: settings)
        presenterSnapshots(tools.presenter, model: model, c: c, save: save, settings: settings, write: { rep, name in
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        })
        print("Snapshots in \(dir.path)")
    }
}
