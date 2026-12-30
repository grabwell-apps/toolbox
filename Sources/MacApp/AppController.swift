import AppKit
import SwiftUI
import ToolboxCore
import UserNotifications

/// Runs the app: menu bar item, windows, tools starting and stopping, links, the command line's messages.
final class AppController: NSObject, ObservableObject {
    let model: AppModel
    let windows = WindowKeeper()
    let nav = SettingsNavigation()
    let hotKeys = HotKeyCenter()
    lazy var updater = Updater(model: model)
    lazy var backups = Backups(model: model, controller: self)
    lazy var reports = Reports(model: model)
    private(set) var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var active: Set<String> = []
    /// Folder for the command-line link (the self-test points it at a scratch folder).
    var cliFolder = URL(fileURLWithPath: "/usr/local/bin")
    var diagnosticReports = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
    /// Last thing the app told the user outside a window (for the self-test and the status line).
    @Published var lastMessage = ""

    init(model: AppModel) {
        self.model = model
        super.init()
        windows.nav = nav
        model.reserved = SystemShortcuts.reserved()
        attach()
        windows.onVisibleCountChange = { [weak self] _ in self?.updateDockIcon() }
    }

    /// Makes this controller the one that applies setting changes.
    func attach() {
        model.onApply = { [weak self] old, new in self?.apply(old: old, new: new) }
    }

    // MARK: Start

    func start(launchedAtLogin: Bool) {
        model.log.startSession(version: AppInfo.version)
        handleDamagedSettings()
        model.refreshPermissions()
        installStatusItem()
        applyTheme()
        updateDockIcon()
        registerShortcuts()
        // Started at login: tools start after 3 s so the Mac finishes logging in first.
        if launchedAtLogin && !System.selfTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.syncTools() }
        } else {
            syncTools()
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(command(_:)),
                                                            name: Notification.Name(AppInfo.bundleID + ".command"), object: nil)
        // Back from System Settings after Grant… for Full Disk Access: read its answer again, once (fix round 7).
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.appBecameActive()
            }
        }
        updater.start()
        if !System.selfTest { offerMoveToApplications() }
        reports.checkForCrash(in: diagnosticReports, controller: self)

        if !model.state.welcomeDone {
            model.state.welcomeDone = true
            model.state.lastSeenVersion = AppInfo.version
            openWelcome()
        } else if model.state.lastSeenVersion != AppInfo.version {
            model.state.lastSeenVersion = AppInfo.version
            if model.settings.showReleaseNotesAfterUpdate { openWhatsNew() }
        } else if model.settings.showSettingsAtLaunch && !launchedAtLogin {
            openSettings()
        } else if !model.settings.iconPlacement.showsMenuBarIcon && !launchedAtLogin {
            openSettings()
        }
    }

    private var activeObserver: NSObjectProtocol?

    func appBecameActive() {
        if Permissions.fullDiskAccess.appBecameActive() { model.refreshPermissions() }
    }

    @objc private func command(_ n: Notification) {
        guard let msg = n.object as? String else { return }
        if msg == "reload" { model.reloadFromDisk() }
        else if msg == "show" { openSettings() }
        else if msg.hasPrefix("open:") { openSettings(String(msg.dropFirst(5))) }
        else if msg.hasPrefix("tool:workspaces:") { (model.module("workspaces") as? WorkspacesTool)?.handleMessage(String(msg.dropFirst(16))) }
        else if msg.hasPrefix("tool:search:") { (model.module("search") as? SearchTool)?.handleMessage(String(msg.dropFirst(12))) }
    }

    /// Settings that can't be read: say which, offer Use Defaults (a copy is kept) or Quit.
    func handleDamagedSettings() {
        for p in model.store.problems {
            let folder = model.dataFolder.appendingPathComponent("Damaged settings")
            let answer = System.ask("damaged-settings", title: L("Some settings couldn't be read"),
                                    text: Lf(L("The saved settings “%@” are damaged. Use Defaults keeps a copy of them in %@ and starts with the default settings."), p.key, folder.path),
                                    buttons: [L("Use Defaults"), L("Quit")])
            if answer == 1 {
                if !System.selfTest { exit(0) }
                return
            }
            let stamp = BackupFiles.name(appName: p.key, date: Date(), ext: "json")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(p.raw.utf8).write(to: folder.appendingPathComponent(stamp))
            model.store.resolve(p.key)
            model.log.log("Damaged settings \(p.key): copy kept, defaults used")
            if p.key == AppSettings.key { model.settings = AppSettings() }
            if p.key == AppState.key { model.state = AppState() }
        }
    }

    // MARK: Applying settings at once

    func apply(old: AppSettings, new: AppSettings) {
        if old.theme != new.theme { applyTheme() }
        if old.iconPlacement != new.iconPlacement || old.dockWhileSettingsOpen != new.dockWhileSettingsOpen {
            installStatusItem(); updateDockIcon()
        }
        if old.enabled != new.enabled || old.paused != new.paused { syncTools() }
        if old.shortcuts != new.shortcuts || old.clearedShortcuts != new.clearedShortcuts || old.enabled != new.enabled || old.paused != new.paused {
            registerShortcuts()
        }
        if old.updateSchedule != new.updateSchedule { updater.reschedule() }
        refreshStatusItem()
    }

    /// Starts tools that are on and stops the rest.
    func syncTools() {
        for t in ToolCatalog.all {
            let on = model.isActive(t)
            guard let m = model.module(t.id) else { continue }
            if on && !active.contains(t.id) { active.insert(t.id); m.setActive(true); model.log.log("\(t.id) started") }
            if !on && active.contains(t.id) { active.remove(t.id); m.setActive(false); model.log.log("\(t.id) stopped") }
        }
        refreshStatusItem()
    }

    var activeToolIDs: Set<String> { active }

    func stopAllTools() {
        for id in active { model.module(id)?.setActive(false) }
        active = []
    }

    func registerShortcuts() {
        hotKeys.apply(model.allCommands, settings: model.settings, perform: { [weak self] id in self?.perform(id) },
                      release: { [weak self] id in self?.released(id) })
        model.setHotKeyFailures(hotKeys.failures)
    }

    func perform(_ commandID: String) {
        switch commandID {
        case AppCommands.quickAccess.id: showQuickAccess()
        case AppCommands.menuAtPointer.id: showMenuAtPointer()
        case AppCommands.settings.id: openSettings()
        case AppCommands.pause.id: model.settings.paused.toggle()
        default:
            for m in model.activeModules where m.commands.contains(where: { $0.id == commandID }) { m.perform(commandID) }
        }
    }

    /// A shortcut's key was let go (only tools that care, such as drawing while a key is held, do anything).
    func released(_ commandID: String) {
        for m in model.activeModules where m.commands.contains(where: { $0.id == commandID }) { m.released(commandID) }
    }

    func applyTheme() {
        switch model.settings.theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// Dock icon: always, never, or while a window is open (the default).
    func updateDockIcon() {
        let s = model.settings
        let visible = s.iconPlacement.showsDockIcon || (s.dockWhileSettingsOpen && windows.visibleCount > 0)
            || (!s.iconPlacement.showsMenuBarIcon && !s.iconPlacement.showsDockIcon && windows.visibleCount > 0)
        System.setDockIcon(visible)
    }

    // MARK: Menu bar item

    /// The menu bar item's autosave name: macOS keeps its place (where the user ⌘-dragged it) under this name.
    static let statusItemName = "Toolbox.main"
    private var statusItemMadeInTest = false
    /// Whether the menu bar icon shows (the self-test has no real item).
    private(set) var statusItemShown = false

    /// The item is made once and only hidden afterwards (isVisible): removing it would make macOS forget its place, so
    /// it would come back somewhere else after Dock → Menu bar.
    func installStatusItem() {
        let wanted = model.settings.iconPlacement.showsMenuBarIcon
        if System.selfTest {
            if wanted && !statusItemMadeInTest { _ = System.makeStatusItem(autosave: AppController.statusItemName); statusItemMadeInTest = true }
            if wanted != statusItemShown { System.record(wanted ? "status item shown" : "status item hidden") }
        } else if wanted {
            if statusItem == nil {
                statusItem = System.makeStatusItem(autosave: AppController.statusItemName)
                statusItem?.button?.target = self
                statusItem?.button?.action = #selector(statusItemClicked)
                statusItem?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
                statusItem?.button?.setAccessibilityLabel(AppInfo.name)
            }
            statusItem?.isVisible = true
        } else {
            if popover?.isShown == true { closeQuickAccess() }
            statusItem?.isVisible = false
        }
        statusItemShown = wanted
        refreshStatusItem()
    }

    /// The menu bar item while it shows.
    var visibleStatusItem: NSStatusItem? { statusItem?.isVisible == true ? statusItem : nil }

    func refreshStatusItem() {
        guard let button = visibleStatusItem?.button else { return }
        button.image = StatusIcon.image(updateDot: model.update.available != nil)
        button.alphaValue = model.settings.paused || active.isEmpty ? 0.55 : 1
        let text = model.settings.showMenuBarText ? model.activeModules.compactMap(\.menuBarText).first : nil
        button.title = text.map { " " + $0 } ?? ""
        button.imagePosition = text == nil ? .imageOnly : .imageLeading
        // Set only when it changes: setting a tooltip again while it is on screen left it stuck at an old place
        // (BUG 30).
        let tip = model.settings.paused ? Lf(L("%@: all tools paused"), AppInfo.name) : AppInfo.name
        if button.toolTip != tip { button.toolTip = tip }
    }

    @objc private func statusItemClicked() {
        let e = NSApp.currentEvent
        let classic = e?.type == .rightMouseUp || e?.modifierFlags.contains(.option) == true || e?.modifierFlags.contains(.control) == true
        // While quick access is open, a click on the icon closes it; a right-click (⌥/⌃-click) then shows the menu.
        if popover?.isShown == true {
            closeQuickAccess()
            if classic { DispatchQueue.main.async { [weak self] in self?.showMenu() } }
            return
        }
        if model.settings.quickAccessOn && !classic { showQuickAccess() } else { showMenu() }
    }

    func showMenu() {
        guard let item = visibleStatusItem else { return }
        let menu = MenuBuilder.build(self)
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    func showMenuAtPointer() {
        let menu = MenuBuilder.build(self)
        if System.selfTest { return System.record("menu at pointer") }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func showQuickAccess() {
        if System.selfTest { return System.record("quick access") }
        guard let button = visibleStatusItem?.button else { openSettings(); return }
        if let p = popover, p.isShown { closeQuickAccess(); return }
        let p = NSPopover()
        p.behavior = .transient
        p.delegate = self
        p.contentSize = NSSize(width: 400, height: 516)
        p.contentViewController = NSHostingController(rootView: QuickAccessView(model: model, controller: self, close: { [weak self] in self?.closeQuickAccess() })
            .environment(\.textScale, model.settings.textScale))
        popover = p
        NSApp.activate()
        p.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Esc closes it; a click or right-click on the icon (which the open popover would otherwise swallow) closes it,
        // the right-click then showing the menu.
        popoverMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self else { return e }
            // A click on a row or button of quick access: run it here, whether or not the popover is key.
            if e.type == .leftMouseDown, let w = e.window, w === self.popover?.contentViewController?.view.window,
               let target = FirstClickArea.target(in: w.contentView, at: e.locationInWindow) {
                target.action?()
                return nil
            }
            let onIcon = e.window != nil && e.window === self.statusItem?.button?.window
            let kind: QuickAccessEvents.Kind = e.type == .keyDown ? .key : e.type == .rightMouseDown ? .rightClick : .leftClick
            switch QuickAccessEvents.action(kind, keyCode: e.keyCode, onIcon: onIcon, control: e.modifierFlags.contains(.control), option: e.modifierFlags.contains(.option)) {
            case .pass: return e
            case .close: self.closeQuickAccess(); return nil
            case .closeAndMenu: self.closeQuickAccess(); DispatchQueue.main.async { self.showMenu() }; return nil
            }
        }
    }

    private var popoverMonitor: Any?

    /// A tool row in quick access: the tool's own window when it has one, else its Settings page; quick access closes.
    func openFromQuickAccess(_ toolID: String) {
        closeQuickAccess()
        if let open = model.module(toolID)?.openWindow { open() } else { openSettings(toolID) }
    }

    func closeQuickAccess() {
        popover?.performClose(nil)
        if let m = popoverMonitor { NSEvent.removeMonitor(m) }
        popoverMonitor = nil
    }

    // MARK: Windows

    func openSettings(_ page: String = "home") {
        (model.module("filetools") as? FileToolsTool)?.cancelPendingQuit()
        nav.open(page)
        if let t = ToolCatalog.find(page) { model.markSeen(t.id) }
        windows.show("settings", title: Lf(L("%@ Settings"), AppInfo.name), size: CGSize(width: 1000, height: 720),
                     min: CGSize(width: 480, height: 480)) {
            SettingsRoot(model: model, controller: self, nav: nav)
        }
    }

    func openWelcome(page: String = "start") {
        windows.show("welcome", title: Lf(L("Welcome to %@"), AppInfo.name), size: CGSize(width: 1100, height: 700),
                     min: CGSize(width: 480, height: 480)) {
            WelcomeView(model: model, controller: self, page: page)
        }
    }

    func openWhatsNew() {
        windows.show("whats-new", title: L("What's New"), size: CGSize(width: 1100, height: 700), min: CGSize(width: 480, height: 480)) {
            WhatsNewView(controller: self)
        }
    }

    func openConflicts() {
        windows.show("conflicts", title: L("Shortcut Conflicts"), size: CGSize(width: 900, height: 1000), min: CGSize(width: 480, height: 600)) {
            ConflictsView(model: model, controller: self)
        }
    }

    func openBugReport() {
        windows.show("bug-report", title: L("Bug Report"), size: CGSize(width: 480, height: 270), min: CGSize(width: 480, height: 270),
                     resizable: false) {
            BugReportView(reports: reports, controller: self)
        }
    }

    func openLogs() {
        (model.module("filetools") as? FileToolsTool)?.cancelPendingQuit()
        windows.show("logs", title: L("Log"), size: CGSize(width: 820, height: 560), min: CGSize(width: 520, height: 360)) {
            LogsView(model: model)
        }
    }

    func openHelp(_ topic: String? = nil) {
        windows.show("help", title: Lf(L("%@ Help"), AppInfo.name), size: CGSize(width: 860, height: 600),
                     min: CGSize(width: 480, height: 400)) {
            HelpView(model: model, controller: self, initial: topic ?? "start")
        }
    }

    func openAbout() {
        windows.show("about", title: Lf(L("About %@"), AppInfo.name), size: CGSize(width: 420, height: 400),
                     min: CGSize(width: 420, height: 400), resizable: false) {
            AboutView(controller: self)
        }
    }

    func openFullDiskAccessGuide() {
        windows.show("fda", title: L("Full Disk Access"), size: CGSize(width: 540, height: 560), min: CGSize(width: 480, height: 480)) {
            FullDiskAccessGuide(model: model, controller: self)
        }
    }

    /// Grant… for a permission: Full Disk Access gets the guide; the rest first ask macOS for the permission, which
    /// puts the app in that permission's list (bug 41: before, Input Monitoring and Screen Recording had no row to turn
    /// on), then open their System Settings page.
    func grant(_ p: Permission) {
        if p == .fullDiskAccess { Permissions.fullDiskAccessMayChange(); return openFullDiskAccessGuide() }
        System.requestPermission(p)
        model.grantPressed.insert(p)
        System.open(.forPermission(p))
    }

    func reportBug() {
        if let url = IssueLink.make(repo: AppInfo.repoURL, title: "", body: Reports.issueFooter) { System.open(url) } else { openBugReport() }
    }

    func requestFeature() {
        if let url = IssueLink.make(repo: AppInfo.repoURL, title: L("Feature request: "), body: "") { System.open(url) }
    }

    // MARK: Links and the command line

    func handleURL(_ url: URL) {
        guard let cmd = URLCommand.parse(url, scheme: AppInfo.scheme) else {
            return tell(Lf(L("%@ doesn't understand the link %@."), AppInfo.name, url.absoluteString))
        }
        model.log.log("Link: \(url.absoluteString)")
        switch cmd {
        case .settings(let page): openSettings(page)
        case .tool(let id):
            guard let t = ToolCatalog.find(id) else { return tell(Lf(L("There is no tool called “%@”."), id)) }
            if model.isActive(t), let open = model.module(t.id)?.openWindow { open() } else { openSettings(t.id) }
        case .enable(let id), .disable(let id):
            guard model.settings.allowURLActions else { return tell(L("Links from other apps may not change tools (General › Command line and links).")) }
            let on: Bool = { if case .enable = cmd { return true } else { return false } }()
            if let problem = model.setEnabled(id, on) { tell(problem) }
        case .run(let tool, let action, let linkParams):
            // From the command line the link carries a reply token: the outcome goes back to the Terminal (BUG 36).
            // Without one, errors show as notifications.
            let (params, token) = RunReply.split(linkParams)
            func fail(_ text: String) {
                if let token { System.postRunReply(token, code: 1, message: text) } else { tell(text) }
            }
            // The Finder extension's own link carries only a hand-off list in our data folder, so it works even when
            // links from other apps are refused.
            let fromFinder = tool == "filetools" && action == "finder"
            guard model.settings.allowURLActions || fromFinder else { return fail(L("Links from other apps may not run tool actions (General › Command line and links).")) }
            guard let t = ToolCatalog.find(tool), let m = model.module(t.id) else { return fail(Lf(L("There is no tool called “%@”."), tool)) }
            guard model.isActive(t) || !t.isBuilt else { return fail(Lf(L("%@ is switched off."), t.name)) }
            do {
                let out = try m.run(action, arguments: RunArguments.fromLink(params))
                if let token { System.postRunReply(token, code: 0, message: out) }
            } catch { fail(error.localizedDescription) }
        case .quickAccess: showQuickAccess()
        case .whatsNew: openWhatsNew()
        case .welcome: openWelcome()
        case .checkUpdates: Task { await updater.check(manual: true) }; openSettings("general")
        case .about: openAbout()
        case .bugReport: openBugReport()
        case .help(let topic): openHelp(topic)
        }
    }

    /// A message for something that happened without a window (links, background work): a notification, logged.
    func tell(_ text: String) {
        lastMessage = text
        model.log.log("Told the user: \(text)")
        System.notify(AppInfo.name, body: text)
    }

    /// Installs the command-line link (admin prompt when the folder isn't writable).
    @discardableResult
    func installCommandLineTool() -> String {
        guard let exe = Bundle.main.executableURL else { return L("The app's program file wasn't found.") }
        let link = cliFolder.appendingPathComponent(AppInfo.cliName)
        let fm = FileManager.default
        let writable = fm.isWritableFile(atPath: cliFolder.path)
        if writable || System.isScratch(link) {
            do {
                try System.symlink(link, to: exe)
                return finishCLI(Lf(L("Command line tool installed: %@"), link.path))
            } catch { return finishCLI(error.localizedDescription) }
        }
        let cmd = "mkdir -p '\(cliFolder.path)' && ln -sf '\(exe.path)' '\(link.path)'"
        switch System.runAsAdmin(cmd, reason: Lf(L("%@ wants to install its command line tool in %@."), AppInfo.name, cliFolder.path)) {
        case .success: return finishCLI(Lf(L("Command line tool installed: %@"), link.path))
        case .failure(let e) where e.cancelled:
            return finishCLI(Lf(L("Not installed. To install it yourself, run in Terminal: sudo ln -sf '%@' '%@'"), exe.path, link.path))
        case .failure(let e):
            return finishCLI(Lf(L("%@ is not writable (%@). To install it yourself, run in Terminal: sudo ln -sf '%@' '%@'"),
                                    cliFolder.path, e.message, exe.path, link.path))
        }
    }

    private func finishCLI(_ s: String) -> String { lastMessage = s; model.log.log(s); return s }

    var commandLineToolInstalled: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: cliFolder.appendingPathComponent(AppInfo.cliName).path)) == Bundle.main.executablePath
    }

    // MARK: Moving to Applications

    func offerMoveToApplications() {
        let loc = InstallLocation.classify(Bundle.main.bundlePath, home: FileManager.default.homeDirectoryForCurrentUser.path)
        guard AppInfo.isBundled, loc.offersMove, !model.isHidden("move-to-applications") else { return }
        let a = System.ask("move-to-applications", title: L("Move to the Applications folder?"),
                           text: Lf(L("%@ is running from %@. Finder items and previews only work when it is in Applications. Moving may ask for an administrator password."),
                                        AppInfo.name, loc == .diskImage ? L("a disk image") : L("the Downloads folder")),
                           buttons: [L("Move to Applications"), L("Don't Move"), L("Don't Ask Again")], style: .informational)
        if a == 2 { model.hide("move-to-applications") }
        guard a == 0 else { return }
        moveToApplications(from: loc)
    }

    func moveToApplications(from loc: InstallLocation) {
        let src = Bundle.main.bundleURL
        let dst = URL(fileURLWithPath: "/Applications").appendingPathComponent(src.lastPathComponent)
        do {
            try System.copyItem(src, to: dst)
        } catch {
            let r = System.runAsAdmin("rm -rf '\(dst.path)' && /usr/bin/ditto '\(src.path)' '\(dst.path)'",
                                      reason: Lf(L("%@ wants to move itself to Applications."), AppInfo.name))
            if case .failure(let e) = r {
                if !e.cancelled { tell(Lf(L("Couldn't move to Applications: %@"), e.message)) }
                return
            }
        }
        if loc == .downloads { try? System.trash(src) }
        System.launch(appAt: dst)
        if !System.selfTest { NSApp.terminate(nil) }
    }

    // MARK: Quitting

    /// The Settings footer's Quit: asks first, since quitting stops every tool.
    func quitAsking() {
        let a = System.ask("quit", title: Lf(L("Quit %@?"), AppInfo.name), text: L("Quitting stops all tools until you open the app again."),
                           buttons: [L("Quit"), L("Cancel")], suppression: model.suppression("quit-confirm"))
        if a == 0 && !System.selfTest { NSApp.terminate(nil) }
    }

    /// Work that would be interrupted: ask "Quit anyway?".
    func shouldQuit() -> Bool {
        let busy = model.activeModules.compactMap(\.busyDescription)
        guard !busy.isEmpty else { return true }
        let a = System.ask("quit-busy", title: L("Quit anyway?"), text: busy.joined(separator: "\n") + "\n\n" + L("Quitting stops this work."),
                           buttons: [L("Continue Working"), L("Quit")])
        return a == 1
    }
}

/// The menu bar menu: Update available, a section per tool group that is on, then the app's items.
enum MenuBuilder {
    static func build(_ c: AppController) -> NSMenu {
        let menu = NSMenu()
        // Tools grey out items themselves (e.g. Keep Screen On while not keeping awake).
        menu.autoenablesItems = false
        let model = c.model
        if let r = model.update.available {
            menu.addItem(item(Lf(L("Update available: version %@…"), r.version.description)) { c.openSettings("general") })
            menu.addItem(.separator())
        }
        for g in ToolGroup.allCases {
            let mods = ToolCatalog.tools(in: g).filter(model.isActive).compactMap { model.module($0.id) }
            let items = mods.flatMap { $0.menuItems() }
            guard !items.isEmpty else { continue }
            menu.addItem(NSMenuItem.sectionHeader(title: g.title))
            for i in items { menu.addItem(i) }
            menu.addItem(.separator())
        }
        if model.settings.paused {
            menu.addItem(item(L("Resume All Tools")) { model.settings.paused = false })
        } else {
            menu.addItem(item(L("Pause All Tools")) { model.settings.paused = true })
        }
        menu.addItem(.separator())
        let settings = item(L("Settings…"), key: ",") { c.openSettings() }
        menu.addItem(settings)
        menu.addItem(alternate(L("Show Log…"), for: settings) { c.openLogs() })
        let updates = item(L("Check for Updates…")) { Task { await c.updater.check(manual: true) }; c.openSettings("general") }
        menu.addItem(updates)
        menu.addItem(alternate(L("What's New…"), for: updates) { c.openWhatsNew() })
        let help = item(Lf(L("%@ Help"), AppInfo.name)) { c.openHelp() }
        menu.addItem(help)
        menu.addItem(alternate(L("Welcome…"), for: help) { c.openWelcome() })
        let bug = item(L("Report a Bug…")) { c.reportBug() }
        menu.addItem(bug)
        menu.addItem(alternate(L("Create Bug Report…"), for: bug) { c.openBugReport() })
        menu.addItem(.separator())
        menu.addItem(item(Lf(L("Quit %@"), AppInfo.name), key: "q") { NSApp.terminate(nil) })
        return menu
    }

    static func item(_ title: String, key: String = "", _ action: @escaping () -> Void) -> NSMenuItem {
        let i = ClosureMenuItem(title: title, keyEquivalent: key, action: action)
        return i
    }

    /// Shown instead of `base` while ⌥ is held.
    static func alternate(_ title: String, for base: NSMenuItem, _ action: @escaping () -> Void) -> NSMenuItem {
        let i = ClosureMenuItem(title: title, keyEquivalent: base.keyEquivalent, action: action)
        i.keyEquivalentModifierMask = base.keyEquivalentModifierMask.union(.option)
        i.isAlternate = true
        return i
    }
}

/// A menu item that runs a closure (tools build their menu sections with it too).
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void
    init(title: String, keyEquivalent: String = "", action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        target = self
    }
    required init(coder: NSCoder) { fatalError("not used") }
    @objc func fire() { run() }
}

/// The menu bar icon: our toolbox symbol as a template, with an accent dot when an update is waiting.
enum StatusIcon {
    static func image(updateDot: Bool) -> NSImage {
        let base = NSImage(systemSymbolName: "wrench.and.screwdriver", accessibilityDescription: AppInfo.name)!
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))!
        guard updateDot else { base.isTemplate = true; return base }
        let size = NSSize(width: base.size.width + 4, height: max(base.size.height, 16))
        let img = NSImage(size: size, flipped: false) { rect in
            let tinted = base.copy() as! NSImage
            tinted.isTemplate = true
            NSColor.labelColor.set()
            tinted.draw(in: NSRect(x: 0, y: (rect.height - base.size.height) / 2, width: base.size.width, height: base.size.height))
            rect.fill(using: .sourceAtop)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.width - 6, y: rect.height - 6, width: 6, height: 6)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }
}

/// Keeps the app's windows: one per name, remembered size and place, never smaller than their content, opened at
/// most at screen size, and a count for the Dock icon.
extension AppController: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        if let m = popoverMonitor { NSEvent.removeMonitor(m) }
        popoverMonitor = nil
    }
}

/// What a key or click does while quick access is open (kept apart from AppKit so the self-test can check it).
enum QuickAccessEvents {
    enum Kind { case key, leftClick, rightClick }
    enum Action: Equatable { case pass, close, closeAndMenu }
    static let escape: UInt16 = 53

    static func action(_ kind: Kind, keyCode: UInt16 = 0, onIcon: Bool, control: Bool = false, option: Bool = false) -> Action {
        switch kind {
        case .key: return keyCode == escape ? .close : .pass
        case .rightClick: return onIcon ? .closeAndMenu : .pass
        case .leftClick: return onIcon ? ((control || option) ? .closeAndMenu : .close) : .pass
        }
    }
}

final class WindowKeeper: NSObject, NSWindowDelegate {
    private(set) var windows: [String: NSWindow] = [:]
    var onVisibleCountChange: ((Int) -> Void)?
    /// Settings links inside tool windows (a setting's anchor) need the settings navigation.
    var nav = SettingsNavigation()
    var visibleCount: Int { windows.values.filter(\.isVisible).count + (System.selfTest ? shownInTest.count : 0) + externalCount() }
    /// Windows built elsewhere (File Search's windows) count too: the Dock icon shows while any is open.
    var externalCount: () -> Int = { 0 }
    func externalChanged() { onVisibleCountChange?(visibleCount) }
    private var shownInTest: Set<String> = []

    @discardableResult
    /// `fitsContent: false`: the window's smallest size is `min` alone, whatever its content asks for (for content
    /// that can ask for more than the screen, such as a web view and an editor holding a file).
    func show<V: View>(_ name: String, title: String, size: CGSize, min: CGSize, resizable: Bool = true, fitsContent: Bool = true,
                       @ViewBuilder view: () -> V) -> NSWindow {
        if let w = windows[name] {
            if System.selfTest { shownInTest.insert(name) }
            System.showWindow(w, name: name)
            return w
        }
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { style.insert(.resizable) }
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let initial = CGSize(width: Swift.max(min.width, Swift.min(size.width, screen.width - 40)),
                             height: Swift.max(min.height, Swift.min(size.height, screen.height - 40)))
        let w = NSWindow(contentRect: CGRect(origin: .zero, size: initial), styleMask: style, backing: .buffered, defer: true)
        w.title = title
        w.isReleasedWhenClosed = false
        w.contentMinSize = min
        if !resizable { w.contentMaxSize = initial }
        w.collectionBehavior.insert(resizable ? .fullScreenPrimary : .fullScreenNone)
        let host = NSHostingView(rootView: view().environmentObject(nav))
        // A resizable window keeps the size it has: the content's own size only sets the minimum (BUG 59 in run 14:
        // a CSV in Preview Sample grew the window past the Dock, hiding its bottom bar).
        if resizable { host.sizingOptions = fitsContent ? [.minSize] : [] }
        w.contentView = host
        w.center()
        w.setFrameAutosaveName("Toolbox.\(name)")
        // A size saved while a window was taller than the screen (BUG 59) comes back inside the visible screen.
        if let vis = (w.screen ?? NSScreen.main)?.visibleFrame, !vis.contains(w.frame) {
            var f = w.frame
            f.size.height = Swift.min(f.height, vis.height); f.size.width = Swift.min(f.width, vis.width)
            f.origin.y = Swift.max(vis.minY, Swift.min(f.origin.y, vis.maxY - f.height))
            f.origin.x = Swift.max(vis.minX, Swift.min(f.origin.x, vis.maxX - f.width))
            w.setFrame(f, display: false)
        }
        w.delegate = self
        windows[name] = w
        if System.selfTest { shownInTest.insert(name) }
        System.showWindow(w, name: name)
        onVisibleCountChange?(visibleCount)
        return w
    }

    func close(_ name: String) {
        windows[name]?.close()
        shownInTest.remove(name)
        onVisibleCountChange?(visibleCount)
    }

    /// Closes a window and drops it, so the next `show` builds fresh content (one-off panels).
    func forget(_ name: String) {
        close(name)
        windows[name] = nil
    }

    func isVisible(_ name: String) -> Bool { System.selfTest ? shownInTest.contains(name) : windows[name]?.isVisible == true }

    /// File › Export… per window name (tool windows with a list or report register what it does).
    var exporters: [String: () -> Void] = [:]

    func name(of w: NSWindow?) -> String? {
        guard let w else { return nil }
        return windows.first { $0.value === w }?.key
    }

    func exporter(for w: NSWindow?) -> (() -> Void)? { name(of: w).flatMap { exporters[$0] } }

    /// File › Export… on the window in front; says so when that window has nothing to export.
    func exportFront() {
        if let f = exporter(for: NSApp.keyWindow) { f() } else { NSSound.beep() }
    }

    /// Asked before a window closes from its close button (unsaved changes); false keeps it open.
    var shouldClose: [String: () -> Bool] = [:]

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let name = windows.first(where: { $0.value === sender })?.key, let ask = shouldClose[name] else { return true }
        return ask()
    }

    func windowWillClose(_ n: Notification) {
        let closing = n.object as? NSWindow
        if let w = closing, let name = windows.first(where: { $0.value === w })?.key { shownInTest.remove(name) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let w = closing { self.drop(w) }
            self.onVisibleCountChange?(self.visibleCount)
        }
    }

    /// A closed window is let go with its content (fix round 7): kept, the Settings window alone held 100 MB or more
    /// of SwiftUI state after closing (run 5 rested at 164 MB with every window closed, run 4 at 59 MB before Settings
    /// was opened). Reopening builds it again (about as quick as the first time); its frame comes back from the
    /// autosave name, and what a window shows lives in its tool, not in the view.
    func drop(_ w: NSWindow) {
        guard let name = windows.first(where: { $0.value === w })?.key, !w.isVisible, !shownInTest.contains(name) else { return }
        windows[name] = nil
        w.delegate = nil
        w.contentView = nil
        droppedCount += 1
    }
    /// Closed windows let go so far (the self-test checks it).
    private(set) var droppedCount = 0

    func windowDidBecomeKey(_ n: Notification) { onVisibleCountChange?(visibleCount) }
}
