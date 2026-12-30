import AppKit
import ToolboxCore
import UserNotifications

// PowerToys for Mac (APP_NAME in app.env): everyday tools for the Mac in one menu bar app.
//
//   --selftest            run the off-screen self-test (scratch settings and folders, nothing shown) and quit
//   --snapshot <dir>      draw every window into PNG files off screen and quit
//   list, enable <tool> … the command line (see `help`); also with two dashes: --list, --enable <tool>

let args = Array(CommandLine.arguments.dropFirst())
// The space scanner relaunched as administrator by the app (only after the user asked and typed the password).
if args.first == "--scan-as-root" { exit(RootScan.run(Array(args.dropFirst()))) }
// Read-only Accessibility probes in a second process, started by the running app (see AXProbe.inSeparateProcess).
if args.first == AXProbe.childFlag { exit(AXProbe.runChild(Array(args.dropFirst()))) }
// Development: memory after windows close, off screen in the self-test's scratch setup (see MemoryBench).
if args.first == "--memory-bench" {
    NSApplication.shared.setActivationPolicy(.accessory)
    System.selfTest = true
    MemoryBench.run()
    exit(0)
}
// No NSApplication for the command line (BUG 34): setting one up makes macOS check Input Monitoring for the
// process (a TCC preflight in the log, as for any app), which a one-shot command doesn't need. Measured with scratch
// tools: linking AppKit alone doesn't do it, `NSApplication.shared` does.

let invocation: CLIInvocation?
do {
    invocation = try CLIParser.parse(args)
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}

if let inv = invocation {
    switch inv.command {
    case .selftest:
        NSApplication.shared.setActivationPolicy(.accessory)
        System.selfTest = true
        exit(SelfTest.run() ? 0 : 1)
    case .snapshot(let dir):
        NSApplication.shared.setActivationPolicy(.accessory)
        System.selfTest = true
        Snapshot.run(to: URL(fileURLWithPath: dir))
        exit(0)
    default:
        let r = CLIRunner.run(inv)
        if r.code != 0 { FileHandle.standardError.write(Data((r.output + "\n").utf8)) } else if !r.output.isEmpty { print(r.output) }
        exit(r.code)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

/// Only one copy runs: a second start hands over to the running one (which opens Settings) and quits.
if let other = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID).first(where: { $0.processIdentifier != getpid() }) {
    System.postToRunningApp("show")
    let otherVersion = other.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String } ?? "?"
    if otherVersion != AppInfo.version {
        System.ask("second-copy", title: Lf(L("Another copy of %@ is already running"), AppInfo.name),
                   text: Lf(L("Version %@ is running from %@. Quit it first to use this copy (version %@)."),
                                otherVersion, other.bundleURL?.deletingLastPathComponent().path ?? "?", AppInfo.version),
                   buttons: [L("OK")], style: .informational)
    }
    exit(0)
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var controller: AppController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(AppInfo.bundleID)
        let logs = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs").appendingPathComponent(AppInfo.bundleID)
        let model = AppModel(defaults: .standard, dataFolder: support, logFolder: logs, managed: ManagedSettings.read())
        controller = AppController(model: model)
        Tools.registerAll(model, controller)
        UNUserNotificationCenter.current().delegate = self
        installMainMenu(controller)
        let launchedAtLogin = NSAppleEventManager.shared().currentAppleEvent.map {
            $0.eventID == kAEOpenApplication && $0.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        } ?? false
        controller.start(launchedAtLogin: launchedAtLogin)
        MemoryWatch.start(model.log)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        var files: [URL] = []
        for url in urls {
            if url.isFileURL && url.pathExtension == AppInfo.backupExtension {
                controller.openSettings("general")
                controller.backups.importFile(url)
            } else if url.isFileURL {
                files.append(url)
            } else {
                controller.handleURL(url)
            }
        }
        // Launchd property lists dropped on the app become new tasks in System Diagnostics' task editor.
        if let diag = controller.model.module("system") as? DiagTool, controller.model.isActive(ToolCatalog.find("system")!) {
            let tasks = files.filter { $0.pathExtension.lowercased() == "plist" && diag.importDropped($0) }
            files.removeAll { tasks.contains($0) }
        }
        // File lists open in File Search; other files dropped on the Dock icon or opened with the app go to File
        // Tools (pictures to resize, checksum files to check, anything else to rename).
        let lists = files.filter { SearchTool.listExtensions.contains($0.pathExtension.lowercased()) }
        if !lists.isEmpty, let search = controller.model.module("search") as? SearchTool, controller.model.isActive(ToolCatalog.find("search")!) {
            for l in lists { search.openFileList(l) }
            files.removeAll { lists.contains($0) }
        }
        // Saved scans, folders and apps go to Disk Space when it is on.
        if let disk = controller.model.module("disk") as? DiskTool, controller.model.isActive(ToolCatalog.find("disk")!) {
            let mine = files.filter { u in
                u.pathExtension.lowercased() == SpaceArchive.fileExtension || u.pathExtension.lowercased() == "app"
                    || ((try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && u.pathExtension.isEmpty)
            }
            if !mine.isEmpty { disk.openFiles(mine); files.removeAll { mine.contains($0) } }
        }
        guard !files.isEmpty else { return }
        if let ft = controller.model.module("filetools") as? FileToolsTool, controller.model.isActive(ToolCatalog.find("filetools")!) {
            ft.openFiles(files)
        } else {
            controller.tell(L("Switch on File Tools to open files with the app."))
        }
    }

    /// Opening the app again (Finder, Dock, Spotlight) opens Settings: the way back when the icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller.openSettings()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller.shouldQuit() else { return .terminateCancel }
        controller.stopAllTools()
        controller.model.log.log("Quit")
        return .terminateNow
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        DispatchQueue.main.async { [controller] in
            guard let controller else { return }
            switch response.actionIdentifier {
            case "update-now": if let r = controller.model.update.available { controller.updater.download(r) }
            case "more-info": controller.openWhatsNew()
            default: if response.notification.request.content.categoryIdentifier == Updater.category { controller.openSettings("general") }
            }
            done()
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
}

/// Values an organisation forces with a configuration profile.
enum ManagedSettings {
    static func read() -> ManagedPolicy {
        let domain = AppInfo.bundleID as CFString
        var p = ManagedPolicy()
        for t in ToolCatalog.all {
            let key = ManagedPolicy.key(forTool: t.id) as CFString
            if CFPreferencesAppValueIsForced(key, domain), let v = CFPreferencesCopyAppValue(key, domain) as? Bool { p.forcedTools[t.id] = v }
        }
        let uk = ManagedPolicy.updateChecksKey as CFString
        if CFPreferencesAppValueIsForced(uk, domain), let v = CFPreferencesCopyAppValue(uk, domain) as? Bool { p.forcedUpdateChecks = v }
        return p
    }
}

/// The menu bar while a window is open: app, Edit, View (text size, full screen), Window (Float on Top), Help
/// (macOS adds its search box, which finds any menu command).
func installMainMenu(_ c: AppController) {
    let main = NSMenu()
    func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let m = NSMenu(title: title)
        for i in items { m.addItem(i) }
        let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        holder.submenu = m
        main.addItem(holder)
        return m
    }
    let item = MenuBuilder.item
    _ = sub(AppInfo.name, [
        item(Lf(L("About %@"), AppInfo.name), "") { c.openAbout() },
        item(L("Check for Updates…"), "") { Task { await c.updater.check(manual: true) }; c.openSettings("general") },
        .separator(),
        item(L("Settings…"), ",") { c.openSettings() },
        .separator(),
        { let i = NSMenuItem(title: Lf(L("Hide %@"), AppInfo.name), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"); return i }(),
        .separator(),
        item(Lf(L("Quit %@"), AppInfo.name), "q") { NSApp.terminate(nil) },
    ])
    // File: Close (⌘W) and Export… for the tool window in front (the window says what Export does; a beep when the
    // window in front has nothing to export).
    let file = sub(L("File"), [])
    file.addItem(item(L("Export…"), "E") {
        if let w = NSApp.keyWindow?.windowController as? SearchWindowController { w.exportResults() } else { c.windows.exportFront() }
    })   // ⇧⌘E: ⌘E is taken by Search and the hosts editor
    file.addItem(.separator())
    file.addItem(NSMenuItem(title: L("Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
    let edit = sub(L("Edit"), [])
    edit.addItem(withTitle: L("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: L("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: L("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    edit.addItem(.separator())
    edit.addItem(item(L("Find"), "f") {
        // In a search window ⌘F goes to its search box; elsewhere it searches the settings.
        if let w = NSApp.keyWindow?.windowController as? SearchWindowController { return w.focusSearch() }
        c.openSettings(c.nav.page); NotificationCenter.default.post(name: .focusSettingsSearch, object: nil)
    })
    let view = sub(L("View"), [
        item(L("Bigger Text"), "+") { c.model.settings.textScale = min(1.6, c.model.settings.textScale + 0.1) },
        item(L("Smaller Text"), "-") { c.model.settings.textScale = max(0.8, c.model.settings.textScale - 0.1) },
        item(L("Actual Size"), "0") { c.model.settings.textScale = 1 },
        .separator(),
    ])
    let fs = NSMenuItem(title: L("Enter Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
    fs.keyEquivalentModifierMask = [.command, .control]
    view.addItem(fs)
    let window = sub(L("Window"), [
        item(L("Float on Top"), "") {
            guard let w = NSApp.keyWindow else { return }
            w.level = w.level == .floating ? .normal : .floating
        },
        NSMenuItem(title: L("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
    ])
    NSApp.windowsMenu = window
    SearchMenus.install(main, c)
    var helpItems: [NSMenuItem] = [item(Lf(L("%@ Help"), AppInfo.name), "?") { c.openHelp() }]
    let toolHelp = NSMenu(title: L("Tools"))
    for t in ToolCatalog.all { toolHelp.addItem(item(t.name, "") { c.openHelp(t.id) }) }
    let toolHelpItem = NSMenuItem(title: L("Help for Each Tool"), action: nil, keyEquivalent: "")
    toolHelpItem.submenu = toolHelp
    helpItems.append(toolHelpItem)
    helpItems.append(.separator())
    if let home = AppInfo.homeURL { helpItems.append(item(L("Website"), "") { System.open(home) }) }
    helpItems.append(item(L("Report a Bug…"), "") { c.reportBug() })
    if !AppInfo.repoURL.isEmpty { helpItems.append(item(L("Request a Feature…"), "") { c.requestFeature() }) }
    helpItems.append(item(L("Privacy"), "") { c.openHelp("privacy") })
    helpItems.append(item(L("Open-Source Notices"), "") { c.openAbout() })
    helpItems.append(item(L("Release Notes"), "") { c.openWhatsNew() })
    NSApp.helpMenu = sub(L("Help"), helpItems)
    NSApp.mainMenu = main
}

let delegate = AppDelegate()
app.delegate = delegate
app.run()
