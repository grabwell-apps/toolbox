import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// General: permissions, launch at login, icon, quick access, language, theme, updates, backups, privacy, logs,
/// command line, settings files, warnings, about. Plus Pause all tools.
struct GeneralPage: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @ObservedObject var backups: Backups
    let wide: Bool
    @State private var cliMessage = ""
    @State private var includeHistory = true
    @State private var loginStatus = System.loginItemStatus
    @State private var loginError = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("General")).font(.title.bold())
            pause
            PermissionsCard(model: model, controller: controller).anchor("general.permissions")
            login.anchor("general.login")
            icon.anchor("general.icon")
            quickAccess.anchor("general.quick")
            language.anchor("general.language")
            theme.anchor("general.theme")
            UpdatesCard(model: model, controller: controller).anchor("general.updates")
            backup.anchor("general.backup")
            privacy.anchor("general.privacy")
            logs.anchor("general.logs")
            cli.anchor("general.cli")
            files.anchor("general.files")
            warnings.anchor("general.warnings")
            about.anchor("general.about")
        }
        .onAppear {
            backups.refresh(); loginStatus = System.loginItemStatus; model.refreshPermissions()
            // The extensions' state is asked from macOS (pluginkit) when it is shown, not at every launch.
            (model.module("filetools") as? FileToolsTool)?.refreshExtensionStatus()
            (model.module("previews") as? PreviewsTool)?.refreshStatus()
        }
        // Coming back from System Settings (Login Items, Privacy) re-reads what may have changed there. (Once per return
        // to the app, not each time any window becomes key.)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = System.loginItemStatus; model.refreshPermissions()
        }
    }

    var pause: some View {
        Card {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading) {
                    Text(L("Pause all tools")).font(.headline)
                    Text(L("Stops every tool without changing which ones are switched on.")).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                // At the right edge, like every other switch.
                Toggle(L("Pause all tools"), isOn: $model.settings.paused).toggleStyle(.switch).labelsHidden()
            }
        }.anchor("general.pause")
    }

    var login: some View {
        Card(L("Launch at login"), symbol: "power") {
            Toggle(L("Open at login"), isOn: Binding(get: { loginStatus == .on }, set: { on in
                do { try System.setLoginItem(on); loginError = "" } catch { loginError = error.localizedDescription }
                loginStatus = System.loginItemStatus
            }))
            if loginStatus == .needsApproval {
                HStack {
                    Label(L("macOS has switched this off in Login Items."), systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Button(L("Open Login Items")) { System.open(.loginItems) }.buttonStyle(.link)
                }
            }
            if loginStatus == .unavailable {
                Text(L("Launch at login works once the app is in the Applications folder.")).font(.caption).foregroundStyle(.secondary)
            }
            if !loginError.isEmpty { Text(loginError).font(.caption).foregroundStyle(.red) }
            Toggle(L("Show Settings when the app opens"), isOn: $model.settings.showSettingsAtLaunch)
            Text(L("When it opens at login it stays in the menu bar.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    var icon: some View {
        Card(L("Menu bar and Dock icon"), symbol: "menubar.rectangle") {
            Picker(L("Show the icon in"), selection: $model.settings.iconPlacement) {
                ForEach(IconPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(L("Show a Dock icon while a window is open"), isOn: $model.settings.dockWhileSettingsOpen)
                .disabled(model.settings.iconPlacement.showsDockIcon)
            Toggle(L("Show short text next to the menu bar icon (e.g. time left)"), isOn: $model.settings.showMenuBarText)
                .disabled(!model.settings.iconPlacement.showsMenuBarIcon)
            // Each choice has its own note.
            Label(model.settings.iconPlacement.note(appName: AppInfo.name), systemImage: "info.circle").font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(AppCommands.menuAtPointer.title)
                Spacer()
                ShortcutField(model: model, command: AppCommands.menuAtPointer)
            }
        }
    }

    var quickAccess: some View {
        let items = ToolStates.quickAccessItems(AppSettings(), managed: model.managed)
        let active = ToolCatalog.all.filter { model.isActive($0) }
        let ordered = ToolStates.quickAccessItems({ var s = model.settings; s.quickAccessHidden = []; return s }(), managed: model.managed)
        return Card(L("Quick access"), symbol: "square.grid.3x3") {
            Toggle(L("Clicking the menu bar icon opens quick access (⌥-click opens the menu)"), isOn: $model.settings.quickAccessOn)
                .disabled(!model.settings.iconPlacement.showsMenuBarIcon)
            HStack {
                Text(AppCommands.quickAccess.title)
                Spacer()
                ShortcutField(model: model, command: AppCommands.quickAccess)
            }
            if active.isEmpty && items.isEmpty {
                Text(L("Tools you switch on appear here; choose which ones quick access shows and in what order.")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(ordered.enumerated()), id: \.element.id) { i, t in
                HStack {
                    Toggle(t.name, isOn: Binding(get: { !model.settings.quickAccessHidden.contains(t.id) }, set: { on in
                        model.settings.quickAccessHidden.removeAll { $0 == t.id }
                        if !on { model.settings.quickAccessHidden.append(t.id) }
                    }))
                    Spacer()
                    Button { move(ordered, i, -1) } label: { Image(systemName: "chevron.up") }.disabled(i == 0)
                    Button { move(ordered, i, 1) } label: { Image(systemName: "chevron.down") }.disabled(i == ordered.count - 1)
                }
            }
        }
    }

    private func move(_ list: [ToolDescriptor], _ i: Int, _ d: Int) {
        var ids = list.map(\.id)
        ids.swapAt(i, i + d)
        model.settings.quickAccessOrder = ids
    }

    var language: some View {
        let available = Bundle.main.localizations.filter { $0 != "Base" }
        let langs = available.isEmpty ? ["en"] : available
        return Card(L("Language"), symbol: "globe") {
            Picker(L("Language"), selection: Binding(get: { model.settings.language }, set: { new in
                model.settings.language = new
                if new.isEmpty { model.defaults.removeObject(forKey: "AppleLanguages") } else { model.defaults.set([new], forKey: "AppleLanguages") }
            })) {
                Text(L("Same as macOS")).tag("")
                ForEach(langs, id: \.self) { Text(Locale.current.localizedString(forIdentifier: $0) ?? $0).tag($0) }
            }
            Text(L("The app is in English for now; other languages come as translations arrive. A change applies after a relaunch."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(L("Relaunch")) { System.relaunch() }
                Button(L("Language & Region settings")) { System.open(.language) }.buttonStyle(.link)
            }
        }
    }

    var theme: some View {
        Card(L("Theme and text size"), symbol: "circle.lefthalf.filled") {
            Picker(L("Theme"), selection: $model.settings.theme) {
                ForEach(Theme.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                Text(L("Text size in lists and tool windows"))
                Spacer()
                Button(L("Smaller")) { model.settings.textScale = max(0.8, model.settings.textScale - 0.1) }
                Text("\(Int((model.settings.textScale * 100).rounded())) %").monospacedDigit().frame(width: 50)
                Button(L("Bigger")) { model.settings.textScale = min(1.6, model.settings.textScale + 0.1) }
                Button(L("Default")) { model.settings.textScale = 1 }.disabled(model.settings.textScale == 1)
            }
            Text(L("Also View › Bigger (⌘+), Smaller (⌘−) and Actual Size (⌘0). The accent colour follows System Settings."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    var backup: some View {
        Card(L("Back up & restore"), symbol: "externaldrive.badge.timemachine") {
            Text(L("One file with every setting, layout, workspace, template and preset. Choose a folder in iCloud Drive to have it on every Mac."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(L("Location:"))
                Text(backups.folder.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~"))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Button(L("Choose…")) { chooseBackupFolder() }
                Button(L("Show")) { System.reveal(backups.folder) }
            }
            HStack {
                Button(L("Back Up")) { backups.backUp() }
                Button(L("Restore…")) { backups.restoreLatest() }.disabled(backups.latest == nil)
                Button(L("Refresh")) { backups.refresh() }
            }
            if let i = backups.latest {
                VStack(alignment: .leading, spacing: 2) {
                    Text(i.matches ? L("Current settings match the latest backup.") : L("Current settings differ from the latest backup."))
                    Text(Lf(L("%@ · made on %@ · %@"), i.file, i.sourceMac.isEmpty ? L("unknown Mac") : i.sourceMac, Formatting.relative(i.createdAt)))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(L("No backup found in this folder.")).font(.caption).foregroundStyle(.secondary)
            }
            if let r = backups.result {
                Label(r.text, systemImage: r.isError ? "xmark.octagon" : "checkmark.circle").foregroundStyle(r.isError ? .red : .green)
            }
            Divider()
            HStack {
                Button(L("Export…")) { exportSettings() }
                Button(L("Import…")) { importSettings() }
                Toggle(L("Include history, bookmarks and filters"), isOn: $includeHistory)
            }
            Text(L("The newest 10 backups are kept, plus any younger than 60 days; older ones go to the Trash.")).font(.caption).foregroundStyle(.secondary)
        }
    }

    var privacy: some View {
        Card(L("Privacy"), symbol: "hand.raised") {
            Text(L("Nothing leaves your Mac. No analytics, no error reports sent. The update check only asks GitHub for the list of releases."))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var logs: some View {
        Card(L("Logs and bug report"), symbol: "ladybug") {
            Toggle(L("Detailed logging"), isOn: $model.settings.detailedLogging)
            Text(L("The log stays on your Mac, small and rotated. Detailed logging records more while you reproduce a problem."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(L("Show Log…")) { controller.openLogs() }
                Button(L("Open Logs Folder")) { System.reveal(model.log.current) }
                Button(L("Create Bug Report…")) { controller.openBugReport() }
                Button(L("Notification settings…")) { System.open(.notifications) }
            }
        }
    }

    var cli: some View {
        Card(L("Command line and links"), symbol: "terminal") {
            HStack {
                Button(controller.commandLineToolInstalled ? L("Reinstall Command Line Tool") : L("Install Command Line Tool")) {
                    cliMessage = controller.installCommandLineTool()
                }
                Button(L("Reveal the command line tool")) {
                    System.reveal(controller.commandLineToolInstalled ? controller.cliFolder.appendingPathComponent(AppInfo.cliName) : Bundle.main.executableURL ?? Bundle.main.bundleURL)
                }
            }
            Text(Lf(L("Installs %@ in %@ (asks for an administrator password when that folder isn't writable). Then run `%@ help` in Terminal."),
                        AppInfo.cliName, controller.cliFolder.path, AppInfo.cliName))
                .font(.caption).foregroundStyle(.secondary)
            if !cliMessage.isEmpty { Text(cliMessage).font(.caption).textSelection(.enabled) }
            Divider()
            Toggle(L("Let other apps, scripts and Shortcuts switch tools and run their actions"), isOn: $model.settings.allowURLActions)
            ForEach(URLCommand.reference(scheme: AppInfo.scheme), id: \.0) { link, what in
                HStack(alignment: .firstTextBaseline) {
                    Text(link).font(.caption.monospaced()).textSelection(.enabled)
                    Spacer()
                    Text(what).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
            }
        }
    }

    var files: some View {
        Card(L("Settings files and reset"), symbol: "folder") {
            HStack {
                Button(L("Reveal Settings Folder")) { System.reveal(model.dataFolder) }
                Toggle(L("Show advanced settings (All settings page)"), isOn: $model.settings.showAdvanced)
            }
            HStack {
                Button(L("Reset All Settings…")) { resetAll() }
                Button(L("Remove All My Data…")) { removeAllData() }
            }
            Text(L("To uninstall, drag the app to the Trash; Remove All My Data also deletes its settings and saved layouts."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    var warnings: some View {
        Card(L("Warnings"), symbol: "exclamationmark.bubble") {
            HStack {
                Text(model.settings.hiddenWarnings.isEmpty ? L("No warnings are hidden.")
                     : Lf(L("%d warnings hidden with “Don't show again”."), model.settings.hiddenWarnings.count))
                Spacer()
                Button(L("Reset Warnings")) { model.settings.hiddenWarnings = [] }.disabled(model.settings.hiddenWarnings.isEmpty)
            }
        }
    }

    var about: some View {
        Card(L("About"), symbol: "info.circle") {
            Text(Lf(L("%@ %@"), AppInfo.name, AppInfo.version))
            Text(AppInfo.copyright).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(Lf(L("About %@"), AppInfo.name)) { controller.openAbout() }
                Button(L("Help")) { controller.openHelp() }
            }
        }
    }

    // MARK: Actions

    func chooseBackupFolder() {
        if System.selfTest { return System.record("panel backup folder") }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = L("Use This Folder")
        if p.runModal() == .OK, let u = p.url { model.settings.backupFolder = u.path; backups.refresh() }
    }

    func exportSettings() {
        if System.selfTest { return System.record("panel export") }
        let p = NSSavePanel()
        p.nameFieldStringValue = BackupFiles.name(appName: AppInfo.name, date: Date(), ext: AppInfo.backupExtension)
        if let t = UTType(filenameExtension: AppInfo.backupExtension) { p.allowedContentTypes = [t] }
        if p.runModal() == .OK, let u = p.url { backups.export(to: u, includeHistory: includeHistory) }
    }

    func importSettings() {
        if System.selfTest { return System.record("panel import") }
        let p = NSOpenPanel()
        p.canChooseFiles = true
        if let t = UTType(filenameExtension: AppInfo.backupExtension) { p.allowedContentTypes = [t] }
        if p.runModal() == .OK, let u = p.url { backups.importFile(u) }
    }

    func resetAll() {
        let a = System.ask("reset-all", title: L("Reset all settings?"),
                           text: L("Every tool's settings, shortcuts, window sizes, columns, filters and views go back to their defaults. Saved layouts, workspaces, templates and presets are deleted (to the Trash) unless you keep them."),
                           buttons: [L("Reset but Keep Layouts and Workspaces"), L("Reset Everything"), L("Cancel")])
        if a == 0 { backups.resetAll(keepData: true) } else if a == 1 { backups.resetAll(keepData: false) }
    }

    func removeAllData() {
        let a = System.ask("remove-data", title: L("Remove all your data and quit?"),
                           text: Lf(L("Deletes every setting and moves the folder with layouts, workspaces, templates, presets and logs to the Trash. %@ then quits; drag it to the Trash to finish uninstalling."), AppInfo.name),
                           buttons: [L("Remove and Quit"), L("Cancel")], style: .critical)
        guard a == 0 else { return }
        controller.stopAllTools()
        model.store.removeAll()
        try? System.trash(model.dataFolder)
        if !System.selfTest { exit(0) }
    }
}

extension PermissionStatus {
    var tint: Color {
        switch self {
        case .granted: return .green
        case .notGranted, .notAsked: return .orange
        case .unknown: return .secondary
        }
    }
}

/// One permission, shown the same way wherever it appears (Set up step 4 and General › Permissions): the state's
/// symbol and colour, the name, the state in words, and Grant… while it isn't granted. One status source:
/// `AppModel.status`.
struct PermissionRow: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    let permission: Permission
    var detail: String?

    var body: some View {
        let st = model.status(permission)
        HStack(alignment: .top) {
            Image(systemName: st.symbol).foregroundStyle(st.tint).frame(width: 18).accessibilityLabel(st.title)
            VStack(alignment: .leading, spacing: 1) {
                Text(permission == .accessibility ? Permissions.windowControlName : permission.title).bold()
                Text(st.title + (detail.map { " · " + $0 } ?? ""))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let hint = PermissionRow.addByHandHint(permission, status: st, pressed: model.grantPressed) {
                    Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if st != .granted { Button(L("Grant…")) { controller.grant(permission) } }
        }
    }
}

extension PermissionRow {
    /// After Grant…, while still not granted: macOS doesn't always list the app (BUG 41, Input Monitoring), so the row
    /// says how to add it with +, for the lists that have one.
    static func addByHandHint(_ p: Permission, status: PermissionStatus, pressed: Set<Permission>) -> String? {
        guard status != .granted, pressed.contains(p), [.accessibility, .inputMonitoring, .screenRecording].contains(p) else { return nil }
        return Lf(L("Not in the list? Press + under the list in System Settings and choose %@ from the folder it runs from, then switch it on."), AppInfo.name)
    }
}

struct PermissionsCard: View {
    @ObservedObject var model: AppModel
    @ObservedObject var watches = WatchStatus.shared
    let controller: AppController

    var body: some View {
        Card(L("Permissions"), symbol: "lock.shield") {
            Text(L("Asked only when a tool you switch on needs them.")).font(.caption).foregroundStyle(.secondary)
            ForEach(Permission.allCases, id: \.self) { p in
                let needers = model.tools(needing: p)
                PermissionRow(model: model, controller: controller, permission: p,
                              detail: needers.isEmpty ? nil : Lf(L("for %@"), needers.map(\.name).joined(separator: ", ")))
            }
            if !watches.sorted.isEmpty {
                Divider()
                Text(L("Mouse and key watchers")).bold()
                ForEach(watches.sorted, id: \.tool) { w in
                    HStack(alignment: .top) {
                        Image(systemName: w.phase == .running ? "eye" : w.phase == .refused ? "eye.slash" : "eye.trianglebadge.exclamationmark")
                            .foregroundStyle(w.phase == .running ? .green : w.phase == .off ? .secondary : .orange).frame(width: 18)
                        Text(w.tool + ": " + w.text).font(.caption).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if w.needsGrant {
                            Button(L("Grant…")) { controller.grant(w.permission) }
                        }
                    }
                }
            }
            Divider()
            // The lines observe the tools (fix round 6): the state is read in the page's onAppear, after this card was
            // drawn, and only a view observing the tool redraws with it (run 4 showed the defaults "Off", "0 of 5 on").
            if let files = model.module("filetools") as? FileToolsTool { FinderExtensionLine(tool: files) }
            else { ExtensionLine(name: L("Finder extension"), status: L("Comes with File Tools.")) }
            if let previews = model.module("previews") as? PreviewsTool { QuickLookExtensionLine(tool: previews) }
            else { ExtensionLine(name: L("Quick Look previews"), status: L("Comes with Previews.")) }
            HStack {
                Text(L("Some permissions take effect only after a relaunch.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Check Again")) { PermissionsCard.checkAgain(model) }
                Button(L("Relaunch")) { System.relaunch() }
            }
        }
    }

    /// Check Again under the Permissions card: the permissions (Full Disk Access read again, as the user asked) and the
    /// Finder and Quick Look lines just above the button, the same read as the Previews page's Check Again (BUG 39).
    static func checkAgain(_ model: AppModel) {
        model.refreshPermissions(userAsked: true)
        (model.module("filetools") as? FileToolsTool)?.refreshExtensionStatus()
        (model.module("previews") as? PreviewsTool)?.refreshStatus()
    }
}

/// One extension's line on the Permissions card.
struct ExtensionLine: View {
    let name: String
    let status: String
    var body: some View {
        HStack {
            Image(systemName: "puzzlepiece.extension").frame(width: 18).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).bold()
                Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button(L("Login Items & Extensions…")) { System.open(.loginItems) }
        }
    }
}

struct FinderExtensionLine: View {
    @ObservedObject var tool: FileToolsTool
    var body: some View { ExtensionLine(name: L("Finder extension"), status: Self.text(tool)) }
    static func text(_ tool: FileToolsTool) -> String { tool.extensionStatus.title + " " + L("(File Tools › Finder right-click menu)") }
}

struct QuickLookExtensionLine: View {
    @ObservedObject var tool: PreviewsTool
    var body: some View { ExtensionLine(name: L("Quick Look previews"), status: Self.text(tool)) }
    static func text(_ tool: PreviewsTool) -> String { tool.extensionsSummary + " " + L("(Previews › Quick Look extensions)") }
}

struct UpdatesCard: View {
    @ObservedObject var model: AppModel
    let controller: AppController

    var body: some View {
        let u = controller.updater
        let locked = model.managed.forcedUpdateChecks != nil
        Card(L("Updates"), symbol: "arrow.down.circle") {
            HStack {
                Text(Lf(L("Version %@"), AppInfo.version))
                if AppInfo.currentVersion.isPrerelease { Badge(text: L("Pre-release"), color: .orange) }
                Spacer()
                Button(L("Release notes")) { controller.openWhatsNew() }.buttonStyle(.link)
            }
            HStack {
                if model.update.phase == .checking { ProgressView().controlSize(.small) }
                Text(u.statusText)
                Spacer()
                Button(L("Check Now")) { Task { await u.check(manual: true) } }.disabled(u.isOff || model.update.phase == .checking)
            }
            if let r = model.update.available {
                HStack {
                    Button(L("Download & Install")) { u.download(r) }
                    Button(L("Release Notes")) { if let p = r.pageURL { System.open(p) } else { controller.openWhatsNew() } }
                    Button(L("Skip This Version")) { u.skip(r) }
                }
            }
            if let last = model.state.lastUpdateCheck {
                Text(Lf(L("Last checked: %@"), Formatting.relative(last))).font(.caption).foregroundStyle(.secondary)
            }
            Picker(L("Check automatically"), selection: $model.settings.updateSchedule) {
                ForEach(UpdateSchedule.allCases, id: \.self) { Text($0.title).tag($0) }
            }.disabled(u.isOff || locked)
            Picker(L("Channel"), selection: $model.settings.updateChannel) {
                ForEach(UpdateChannel.allCases, id: \.self) { Text($0.title).tag($0) }
            }.disabled(u.isOff)
            Toggle(L("Show notifications for new updates"), isOn: $model.settings.notifyUpdates)
            Toggle(L("Show release notes after an update"), isOn: $model.settings.showReleaseNotesAfterUpdate)
            if locked { Label(L("Managed by your organisation"), systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary) }
            Text(L("Updates are never installed without asking. Switching channel never installs an older version.")).font(.caption).foregroundStyle(.secondary)
        }
    }
}
