import AppKit
import ToolboxCore

/// Workspaces checks for `--selftest`. Windows are fakes (System.setFrame records every move), displays are
/// stand-ins, launching an app only records (and `stubLaunch` adds a fake window), and no panel, status window or
/// chooser is put on screen. Launch sessions run their poll steps at once in the self-test.
extension SelfTest {
    static func workspacesChecks(_ model: AppModel, _ c: AppController, _ tool: WorkspacesTool, _ zones: ZonesTool, _ sc: Scratch) {
        System.stubPermissions[.accessibility] = .granted
        for p in ["launch", "restore"] { model.settings.enabled["workspaces/\(p)"] = true }
        model.settings.paused = false
        _ = model.setEnabled("workspaces", false)
        System.resetRecorded()
        check(model.setEnabled("workspaces", true) == nil && tool.active, "Workspaces switches on")
        check(System.didRecord("display watch") && System.didRecord("window watch"), "workspaces: display and new-window watches start (recorded only)")
        tool.update { $0.ignoredApps = [AppRef(bundleID: "test.ignored", name: "Ignored")] }

        let mainDisplay = System.stubDisplays
        let notesHome = CGRect(x: 100, y: 100, width: 600, height: 500)
        let browserHome = CGRect(x: 720, y: 100, width: 700, height: 700)
        let notes = FakeWindow(key: "n1", app: "Notes", bundleID: "test.notes", title: "Ideas", frame: notesHome)
        let browser = FakeWindow(key: "b1", app: "Browser", bundleID: "test.browser", title: "Start", frame: browserHome)
        let ignored = FakeWindow(key: "i1", app: "Ignored", bundleID: "test.ignored", title: "Panel", frame: CGRect(x: 10, y: 40, width: 300, height: 300))
        System.stubWindows = [notes, browser, ignored]
        System.stubFocused = notes
        func moved(_ w: FakeWindow) { w.frame = CGRect(x: 300, y: 300, width: 400, height: 300) }

        // Capture → new workspace → save.
        tool.editor.create()
        check(tool.capture.isCapturing && System.didRecord("capture mode"), "workspaces: Create starts capture mode (recorded only)")
        tool.capture.finish()
        let draft = tool.editor.draft
        check(draft?.name == "Workspace 1" && draft?.sets.first?.windows.map(\.appName).sorted() == ["Browser", "Notes"],
              "workspaces: capture keeps the open app windows and leaves ignored apps out")
        check(tool.editor.isNew && tool.editor.isOpen, "workspaces: the new workspace opens on its edit page")
        tool.editor.update { $0.name = "Desk" }
        tool.editor.updateSet { s in
            if let i = s.windows.firstIndex(where: { $0.bundleID == "test.browser" }) { s.windows[i].arguments = "--new-window"; s.windows[i].openItem = "https://example.com" }
        }
        tool.editor.save()
        guard let ws = tool.library.workspaces.first, ws.name == "Desk" else { return check(false, "workspaces: Save keeps the workspace") }
        check(tool.editor.draft == nil && (try? String(contentsOf: tool.libraryURL, encoding: .utf8))?.contains("Desk") == true,
              "workspaces: Save writes the workspaces file")

        // Launch with everything open: windows move back, nothing is launched.
        moved(notes); moved(browser)
        System.resetRecorded()
        var report: LaunchReport?
        check(tool.launch(ws.id, done: { report = $0 }) == nil, "workspaces: a launch starts")
        check(report?.overall == .ok && notes.frame == notesHome && browser.frame == browserHome && !System.didRecord("launch app"),
              "workspaces: open apps have their windows moved into place (no launch)")
        check(tool.library.workspace(ws.id)?.lastLaunched != nil, "workspaces: Last launched is updated")
        check((model.state.activity.months[ActivityTotals.Kind.workspacesLaunched.rawValue]?.values.reduce(0, +) ?? 0) >= 1, "workspaces: launches count in the activity totals")

        // A closed app is launched with its arguments and item; its new window is placed.
        browser.isAlive = false
        let reopened = FakeWindow(key: "b2", app: "Browser", bundleID: "test.browser", title: "Start", frame: CGRect(x: 0, y: 30, width: 500, height: 400))
        System.stubLaunch = { id in
            if id == "test.browser" { System.stubWindows.append(reopened) }
            return nil
        }
        System.resetRecorded()
        report = nil
        tool.launch(ws.id) { report = $0 }
        check(System.didRecord("launch app test.browser --new-window open https://example.com"),
              "workspaces: a missing app is launched with its arguments and web address (recorded only)")
        check(report?.overall == .ok && reopened.frame == browserHome, "workspaces: the launched app's new window is put in place")
        check(System.didRecord("window workspaces-launch"), "workspaces: the launch status window shows while apps open")
        check(tool.session?.rows.allSatisfy { $0.state == .arranged } == true, "workspaces: the status rows say each app was placed")

        // Busy: a second launch is refused while one runs.
        reopened.isAlive = false
        var refusal: String?
        System.stubLaunch = { _ in refusal = tool.launch(ws.id); return nil }
        tool.launch(ws.id)
        check(refusal == "Another workspace launch is in progress.", "workspaces: a second launch is refused while one runs")

        // Cancel during a launch: the rest stops, Last launched stays.
        let before = tool.library.workspace(ws.id)?.lastLaunched
        System.stubLaunch = { _ in tool.session?.cancel(); return nil }
        report = nil
        tool.launch(ws.id) { report = $0 }
        check(report?.overall == .cancelled && tool.library.workspace(ws.id)?.lastLaunched == before, "workspaces: Cancel stops the launch")

        // An app that can't be found fails; the rest still goes.
        System.stubLaunch = nil
        System.stubMissingApps = ["test.browser"]
        moved(notes)
        report = nil
        tool.launch(ws.id) { report = $0 }
        check(report?.overall == .partial && report?.apps.contains { $0.result == .failed } == true && notes.frame == notesHome,
              "workspaces: a missing app is reported as failed and the other windows are still placed")
        System.stubMissingApps = []

        // An app that starts without a window.
        System.stubRunning = [("test.browser", "Browser")]
        report = nil
        tool.launch(ws.id) { report = $0 }
        check(report?.apps.first { $0.bundleID == "test.browser" }?.result == .launched, "workspaces: an app with no new window is reported as started, window not found")
        System.stubRunning = []

        // Minimise the other apps.
        let other = FakeWindow(key: "o1", app: "Other", bundleID: "test.other", title: "Elsewhere", frame: CGRect(x: 40, y: 60, width: 300, height: 200))
        browser.isAlive = true
        System.stubWindows = [notes, browser, ignored, other]
        tool.change { lib in if var w = lib.workspace(ws.id) { w.others = .minimize; lib.save(w) } }
        System.resetRecorded()
        tool.launch(ws.id)
        check(other.isMinimized && System.didRecord("minimize Elsewhere true") && !notes.isMinimized, "workspaces: other apps' windows can be minimised")
        other.isMinimized = false
        tool.change { lib in if var w = lib.workspace(ws.id) { w.others = .leave; lib.save(w) } }
        System.stubWindows = [notes, browser, ignored]

        // Command line and links.
        System.resetRecorded()
        moved(notes)
        tool.handleMessage("launch req-1 30 \(ws.id)")
        check(System.recorded.contains { $0.hasPrefix("result") && $0.contains("req-1") && $0.contains("\"code\":0") } && notes.frame == notesHome,
              "workspaces cli: a waiting command line is told the launch result")
        tool.handleMessage("launch req-2 30 no-such-id")
        check(System.recorded.contains { $0.hasPrefix("result") && $0.contains("req-2") && $0.contains("\"code\":3") }, "workspaces cli: an unknown workspace answers not found")
        check((try? tool.run("list", arguments: []))?.contains("Desk") == true, "workspaces cli: list")
        check((try? tool.run("launch", arguments: ["Nothing like this"])) == nil, "workspaces cli: an unknown workspace fails with a reason")
        check((try? tool.run("launch", arguments: ["Desk", "--timeout", "9999"])) == nil, "workspaces cli: a bad timeout is refused")
        let cli = scratch("workspacescli")
        let cliFile = ZonesLocalCLI.dataFolder(domain: cli.suite).appendingPathComponent(WorkspaceLibrary.folder).appendingPathComponent(WorkspaceLibrary.fileName)
        try? FileManager.default.createDirectory(at: cliFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? tool.library.encoded().write(to: cliFile)
        if let inv = try? CLIParser.parse(["run", "workspaces", "list", "--domain", cli.suite]) {
            let r = CLIRunner.run(inv)
            check(r.code == 0 && r.output.contains("Desk"), "workspaces cli: list is read without the app")
        }
        if let inv = try? CLIParser.parse(["run", "workspaces", "launch", "Nope", "--domain", cli.suite]) {
            check(CLIRunner.run(inv).code == WorkspaceExit.notFound.rawValue, "workspaces cli: launching an unknown workspace exits with code 3")
        }
        try? FileManager.default.removeItem(at: ZonesLocalCLI.dataFolder(domain: cli.suite))
        cli.cleanUp()
        moved(notes)
        let launchedBefore = tool.library.workspace(ws.id)?.lastLaunched
        c.handleURL(URL(string: "\(AppInfo.scheme)://run/workspaces/launch?id=\(ws.id)")!)
        check(notes.frame == notesHome && tool.library.workspace(ws.id)?.lastLaunched != launchedBefore, "workspaces: a link launches the workspace")

        // Launcher file: saved, renamed with the workspace, trashed with it.
        let desk = sc.root.appendingPathComponent("Launchers")
        try? FileManager.default.createDirectory(at: desk, withIntermediateDirectories: true)
        let launcher = desk.appendingPathComponent("Desk.webloc")
        tool.makeLauncher(ws, at: launcher)
        let plist = (try? Data(contentsOf: launcher)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: String] }
        check(plist?["URL"]?.contains("run/workspaces/launch?id=\(ws.id)") == true && tool.library.workspace(ws.id)?.launcherPath == launcher.path,
              "workspaces: a launcher file opens the workspace's link")

        // Layout custom action from Window Zones: arranges, never launches.
        var layout = CustomAction(name: "Desk layout", kind: .layout)
        layout.layoutID = ws.id
        moved(notes)
        System.resetRecorded()
        zones.run(layout, on: notes)
        check(notes.frame == notesHome && !System.didRecord("launch app"), "workspaces: a zones Layout action arranges open windows without launching")
        check(!System.didRecord("window workspaces-launch"), "workspaces: a layout shows no launch status window")

        // Editor: shortcut toggles; back asks before dropping edits; rename moves the launcher.
        tool.editor.close()
        tool.perform("workspaces.editor")
        check(tool.editor.isOpen && c.windows.windows[WorkspacesEditorController.windowName]?.contentMinSize == WorkspacesEditorController.minSize,
              "workspaces: ⌃⌥⌘W opens the editor (minimum 750×680)")
        tool.editor.edit(ws.id)
        tool.editor.update { $0.name = "Morning" }
        System.stubAnswers["workspaces-discard"] = 1
        tool.editor.back()
        check(System.didRecord("ask workspaces-discard") && tool.editor.draft != nil, "workspaces: Back asks before dropping edits (Keep Editing stays)")
        tool.editor.update { $0.name = "" }
        tool.editor.save()
        check(tool.editor.draft != nil && tool.library.workspace(ws.id)?.name == "Desk", "workspaces: an empty name can't be saved")
        tool.editor.update { $0.name = "Morning" }
        tool.editor.save()
        let renamed = desk.appendingPathComponent("Morning.webloc")
        check(FileManager.default.fileExists(atPath: renamed.path) && !FileManager.default.fileExists(atPath: launcher.path), "workspaces: renaming renames the launcher")
        tool.perform("workspaces.editor")
        check(!tool.editor.isOpen, "workspaces: the same shortcut closes the editor")

        // Recapture: replace or merge.
        let extra = FakeWindow(key: "x1", app: "Other", bundleID: "test.other", title: "Notes list", frame: CGRect(x: 200, y: 200, width: 400, height: 300))
        System.stubWindows = [notes, extra]
        tool.editor.edit(ws.id)
        System.stubAnswers["workspaces-recapture"] = 1
        System.resetRecorded()
        tool.editor.recapture(ask: true)
        tool.capture.finish()
        let merged = tool.editor.currentSet?.windows.map(\.appName).sorted() ?? []
        check(System.didRecord("ask workspaces-recapture") && merged == ["Browser", "Notes", "Other"], "workspaces: recapturing can merge the new windows in")
        System.stubAnswers["workspaces-recapture"] = 0
        tool.editor.recapture(ask: true)
        tool.capture.finish()
        check(tool.editor.currentSet?.windows.map(\.appName).sorted() == ["Notes", "Other"], "workspaces: or replace the saved layout")
        System.stubAnswers["workspaces-discard"] = 0
        tool.editor.back()
        check(tool.editor.draft == nil && tool.library.workspace(ws.id)?.sets.first?.windows.count == 2, "workspaces: Discard drops the unsaved recapture")
        System.stubWindows = [notes, browser, ignored]

        // A Window Zones folder becomes a workspace.
        if let thirds = zones.customAction("starter.thirds"), let made = tool.compile(thirds) {
            check(!made.launchApps && made.sets.first?.windows.count == 3 && tool.library.workspace(made.id) != nil,
                  "workspaces: a folder of Move and resize actions becomes a layout workspace")
            tool.change { _ = $0.delete(made.id) }
        } else { check(false, "workspaces: a folder of Move and resize actions becomes a layout workspace") }

        // Menu.
        let titles = tool.menuItems().map(\.title)
        let sub = tool.menuItems().first { $0.title == "Launch Workspace" }?.submenu?.items.map(\.title) ?? []
        check(titles.contains("Workspaces Editor…") && sub.contains("Morning") && titles.contains("Store Window Positions"),
              "workspaces: the menu lists workspaces and the store and restore commands")

        // Remembered positions and display changes.
        notes.frame = notesHome; browser.frame = browserHome
        tool.refreshDisplays()
        tool.rememberNow()
        guard let one = tool.library.configuration(for: tool.displays) else { return check(false, "workspaces: positions are remembered for the displays") }
        check(one.lastKnown.count == 2, "workspaces: window positions are remembered for the display setup")
        tool.change { lib in if let i = lib.configurationIndex(for: tool.displays) { lib.configurations[i].actions = [SetupAction(name: "Dim", kind: .shell, text: "true")] } }
        let side = DisplayInfo(key: "test-side", number: 2, name: "Side Display", frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                               visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), scale: 1)
        System.stubDisplays = mainDisplay + [side]
        tool.displayWatch.simulateSettled()
        notes.frame = CGRect(x: 1600, y: 100, width: 800, height: 600)
        tool.rememberNow()
        check(tool.library.configurations.count == 2, "workspaces: a second display setup gets its own positions")
        System.stubDisplays = mainDisplay
        System.resetRecorded()
        tool.displayWatch.simulateSettled()
        check(notes.frame == notesHome && tool.lastRestore?.reason == "Displays changed", "workspaces: when the displays change back, windows go back")
        check(System.didRecord("run action shell Dim"), "workspaces: the display setup's actions run on the change (recorded only)")
        check(!tool.frozen, "workspaces: remembering starts again after the restore")

        // Retries, then the report of what couldn't be placed.
        browser.canResize = false
        browser.frame = CGRect(x: 50, y: 50, width: 500, height: 500)
        System.resetRecorded()
        tool.restoreForCurrentDisplays(reason: "Test")
        let tries = System.recorded.filter { $0.hasPrefix("move Start") }.count
        check(tries == 1 + tool.settings.retries, "workspaces: a window that doesn't stay is tried again (retry setting)")
        check(tool.lastRestore?.unplaced.map(\.app) == ["Browser"] && System.didRecord("notify Some windows couldn't be put back"),
              "workspaces: windows that couldn't be placed are listed and a notification says so")
        browser.canResize = true
        browser.frame = browserHome

        // A hidden app: shown while its windows are placed, then hidden again.
        System.stubHiddenApps = ["test.notes"]
        moved(notes)
        System.resetRecorded()
        tool.restoreForCurrentDisplays(reason: "Test")
        check(notes.frame == notesHome && System.didRecord("unhide test.notes") && System.stubHiddenApps.contains("test.notes"),
              "workspaces: a hidden app's windows are put back and the app is hidden again")
        System.resetRecorded()
        tool.restoreForCurrentDisplays(reason: "Test")
        check(!System.didRecord("unhide test.notes"), "workspaces: a hidden app whose windows are in place isn't shown")
        System.stubHiddenApps = []
        // Automatic backups of the saved positions.
        let autoFolder = model.dataFolder.appendingPathComponent(AppModel.autoBackupFolder)
        let autoCopies = (try? FileManager.default.contentsOfDirectory(atPath: autoFolder.path)) ?? []
        check(autoCopies.contains { $0.hasPrefix("workspaces-") && $0.hasSuffix(".json") }, "workspaces: saved positions are backed up automatically")
        check(autoCopies.count <= AutoBackups.keep, "workspaces: at most one automatic copy an hour, the newest 10 kept")

        // Sleep and wake: windows go back only when the displays changed during sleep.
        tool.willSleep()
        check(tool.frozen, "workspaces: remembering pauses during sleep")
        tool.lastRestore = nil
        tool.didWake(reason: "After wake")
        check(tool.lastRestore == nil && !tool.frozen, "workspaces: a wake with the same displays and no change during sleep restores nothing")
        tool.willSleep()
        System.stubDisplays = mainDisplay + [side]
        tool.displayWatch.simulateSettled()
        check(tool.lastRestore == nil, "workspaces: a display change during sleep waits for the wake")
        moved(notes)
        System.stubDisplays = mainDisplay
        tool.displayWatch.simulateSettled()
        tool.didWake(reason: "After wake")
        check(notes.frame == notesHome && tool.lastRestore?.reason == "After wake" && !tool.frozen, "workspaces: after wake, windows go back where they were (a dock that dropped off)")
        tool.lastRestore = nil
        tool.screenLocked()
        System.stubDisplays = mainDisplay + [side]
        tool.displayWatch.simulateSettled()
        moved(notes)
        System.stubDisplays = mainDisplay
        tool.displayWatch.simulateSettled()
        tool.didWake(reason: "After wake")
        check(tool.lastRestore == nil, "workspaces: woken while locked, it waits for the unlock")
        tool.screenUnlocked()
        check(notes.frame == notesHome && tool.lastRestore?.reason == L("After unlock"), "workspaces: the unlock puts windows back")

        // An app opens: its windows go back.
        tool.rememberNow()
        moved(notes)
        tool.appLaunched("test.notes")
        tool.windowAppeared(notes)
        check(notes.frame == notesHome, "workspaces: a relaunched app's window goes back to its remembered place")
        moved(ignored)
        let ignoredFrame = ignored.frame
        tool.appLaunched("test.ignored")
        tool.windowAppeared(ignored)
        check(ignored.frame == ignoredFrame, "workspaces: ignored apps are left alone")

        // Store and restore by hand.
        check(tool.storeWindows().hasPrefix("Stored 2 windows"), "workspaces: Store Window Positions stores every window")
        System.stubAnswers["workspaces-replace-stored"] = 1
        System.resetRecorded()
        check(tool.storeWindows().isEmpty && System.didRecord("ask workspaces-replace-stored"), "workspaces: storing again asks before replacing (Cancel keeps them)")
        System.stubAnswers["workspaces-replace-stored"] = 0
        moved(notes); moved(browser)
        tool.restoreStored()
        check(notes.frame == notesHome && browser.frame == browserHome, "workspaces: Restore Window Positions puts every stored window back")
        moved(notes); moved(browser)
        tool.restoreStored(app: "test.notes")
        check(notes.frame == notesHome && browser.frame != browserHome, "workspaces: restoring one app leaves the others")
        browser.frame = browserHome
        check(tool.hasStored(app: "test.notes") && !tool.hasStored(app: "test.other"), "workspaces: stored apps are known (menu items enabled)")
        System.stubFocused = browser
        check(tool.storeActiveWindow().hasPrefix("Stored the window"), "workspaces: Store Active Window")
        System.stubAnswers["workspaces-replace-window"] = 1
        System.resetRecorded()
        browser.frame = CGRect(x: 800, y: 120, width: 600, height: 600)
        check(tool.storeActiveWindow().isEmpty && System.didRecord("ask workspaces-replace-window"), "workspaces: storing an identical window asks first")
        browser.frame = browserHome

        // Link the active window to a stored one.
        System.resetRecorded()
        tool.perform("workspaces.link")
        check(System.didRecord("window workspaces-link") && c.windows.windows[LinkChooser.name]?.contentMinSize == CGSize(width: 420, height: 320),
              "workspaces: Link Active Window opens the chooser (minimum 420×320)")
        c.windows.close(LinkChooser.name)
        if let conf = tool.currentConfiguration, let s1 = conf.profile.windows.first(where: { $0.bundleID == "test.browser" }),
           let s2 = conf.profile.windows.first(where: { $0.bundleID == "test.notes" }) {
            check(LinkChooser.link(tool: tool, title: "Renamed page", to: s1.id) && tool.currentConfiguration?.profile.windows.first { $0.id == s1.id }?.links == ["Renamed page"],
                  "workspaces: a window title is linked to a stored window")
            System.stubAnswers["workspaces-relink"] = 1
            check(!LinkChooser.link(tool: tool, title: "Renamed page", to: s2.id) && System.didRecord("ask workspaces-relink"), "workspaces: relinking asks first")
        } else { check(false, "workspaces: stored windows to link to") }

        // Profiles.
        let presenting = WindowProfile(name: "Presenting", windows: [SavedWindow(bundleID: "test.notes", appName: "Notes", title: "Ideas", displayKey: "test-main",
                                                                                 frame: CGRect(x: 0, y: 25, width: 720, height: 875))])
        tool.change { lib in if let i = lib.configurationIndex(for: tool.displays) { lib.configurations[i].profiles.append(presenting) } }
        tool.switchProfile(presenting.id)
        check(notes.frame == CGRect(x: 0, y: 25, width: 720, height: 875) && tool.currentConfiguration?.activeProfile == presenting.id,
              "workspaces: switching profile puts the profile's windows in place")
        System.resetRecorded()
        tool.perform("workspaces.profile")
        check(tool.chooser.isShowing && System.didRecord("profile chooser"), "workspaces: the profile shortcut shows the chooser (recorded only)")
        tool.chooser.choose()
        check(tool.currentConfiguration?.profile.name == "Default" && notes.frame == notesHome, "workspaces: letting go picks the next profile")
        check((try? tool.run("profile", arguments: ["name=presenting"])) != nil && tool.currentConfiguration?.profile.name == "Presenting",
              "workspaces cli: profile switches by name")
        _ = try? tool.run("profile", arguments: ["name=Default"])

        // Display Setups window and Make Active.
        tool.perform("workspaces.setups")
        check(tool.setups.isOpen && c.windows.windows[DisplaySetupsController.windowName]?.contentMinSize == DisplaySetupsController.minSize,
              "workspaces: Display Setups opens (minimum 600×420)")
        c.windows.close(DisplaySetupsController.windowName)
        if let id = tool.currentConfiguration?.id {
            StoredWindowsWindow.show(tool: tool, setupID: id)
            check(c.windows.windows[StoredWindowsWindow.name]?.contentMinSize == CGSize(width: 600, height: 360), "workspaces: the stored windows list opens (minimum 600×360)")
            c.windows.close(StoredWindowsWindow.name)
        }
        System.resetRecorded()
        let two = tool.library.configurations.first { $0.displays.count == 2 }?.name ?? "?"
        check((try? tool.run("make-active", arguments: ["name=\(two)"])) == nil && !System.didRecord("arrange displays"),
              "workspaces: Make Active needs the same displays")
        System.stubDisplays = mainDisplay + [DisplayInfo(key: "test-side", number: 2, name: "Side Display", frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                                                        visibleFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1080), scale: 1)]
        check((try? tool.run("make-active", arguments: ["name=\(two)"])) != nil && System.didRecord("arrange displays 2"),
              "workspaces: Make Active arranges the displays as saved (recorded only)")
        System.stubDisplays = mainDisplay
        tool.refreshDisplays()
        check(System.compileAppleScript("display dialog @@") != nil && System.compileAppleScript("beep") == nil, "workspaces: scripts are checked before saving")

        // The file changed outside the app; a damaged file.
        var outside = tool.library
        outside.save(Workspace(name: "From outside"))
        try? outside.encoded().write(to: tool.libraryURL, options: .atomic)
        tool.reloadFromDisk()
        check(tool.library.workspaces.contains { $0.name == "From outside" }, "workspaces: changes to the file apply at once")
        try? Data("{broken".utf8).write(to: tool.libraryURL)
        tool.retryLoad()
        check(tool.loadProblem != nil, "workspaces: a damaged file is reported")
        tool.change { $0.save(Workspace(name: "Lost")) }
        check(tool.saveProblem != nil, "workspaces: nothing is saved over a damaged file")
        tool.startOver()
        let copies = (try? FileManager.default.contentsOfDirectory(atPath: tool.libraryURL.deletingLastPathComponent().path))?.filter { $0.contains("damaged") } ?? []
        check(tool.loadProblem == nil && copies.count == 1, "workspaces: Start Over keeps a copy of the damaged file")
        try? outside.encoded().write(to: tool.libraryURL, options: .atomic)
        tool.reloadFromDisk()

        // Delete: the launcher goes to the Trash.
        tool.editor.edit(ws.id)
        System.stubAnswers["workspaces-delete"] = 0
        System.resetRecorded()
        tool.editor.delete()
        check(tool.library.workspace(ws.id) == nil && System.didRecord("trash Morning.webloc"), "workspaces: deleting removes the workspace and trashes its launcher")
        tool.editor.close()

        // Changed on disk while editing: Save waits instead of overwriting.
        let spare = Workspace(name: "Spare", sets: [WindowSet(displays: mainDisplay, windows: [
            SavedWindow(bundleID: "test.notes", appName: "Notes", displayKey: mainDisplay[0].key, frame: notesHome)])])
        tool.change { $0.save(spare) }
        if let w0 = tool.library.workspace(spare.id) {
            tool.editor.edit(w0.id)
            tool.editor.update { $0.name = "Edited here" }
            var disk = tool.library
            var other = w0; other.name = "Edited elsewhere"
            disk.save(other)
            try? disk.encoded().write(to: tool.libraryURL, options: .atomic)
            tool.editor.save()
            check(tool.editor.draft != nil && tool.changedOnDisk, "workspaces: a workspace changed elsewhere while being edited isn't overwritten by Save")
            tool.reloadFromDisk()
            tool.editor.close()
            tool.editor.draft = nil
        }

        // Settings search, switching off (unsaved edits are offered for saving first).
        check(SettingsIndex.entries(model: model).contains { $0.id == "workspaces.restore" }, "workspaces: settings are in the search")
        if let w0 = tool.library.workspace(spare.id) {
            tool.editor.edit(w0.id)
            tool.editor.update { $0.name = "Saved on the way out" }
            System.stubAnswers["workspaces-off-unsaved"] = 0
        }
        _ = model.setEnabled("workspaces", false)
        check(System.didRecord("ask workspaces-off-unsaved") && tool.library.workspaces.contains { $0.name == "Saved on the way out" } && tool.editor.draft == nil,
              "workspaces: switching off with unsaved edits asks to save them first")
        check(!tool.active && !tool.displayWatch.pending, "workspaces: switching off stops the watches")
        System.stubWindows = []; System.stubFocused = nil; System.stubLaunch = nil
        System.stubDisplays = mainDisplay
    }
}
