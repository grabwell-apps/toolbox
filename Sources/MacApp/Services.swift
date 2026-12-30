import AppKit
import SwiftUI
import ToolboxCore
import UserNotifications

// MARK: Updates

/// Checks GitHub releases (the URL in app.env; empty turns checks off). Never installs by itself.
final class Updater {
    let model: AppModel
    /// The feed; the self-test sets its own.
    var feedURL: URL? = AppInfo.updateURL
    private var timer: Timer?
    static let category = "update"

    init(model: AppModel) { self.model = model }

    /// Off in this build, by the organisation, or by the user.
    var isOff: Bool { feedURL == nil || model.managed.forcedUpdateChecks == false }
    var offReason: String? {
        if feedURL == nil { return L("Update checks are off in this build.") }
        if model.managed.forcedUpdateChecks == false { return L("Update checks are turned off by your organisation.") }
        return nil
    }

    func start() {
        if isOff { model.update.phase = .off; return }
        if !System.selfTest {
            let now = UNNotificationAction(identifier: "update-now", title: L("Update now"), options: [.foreground])
            let more = UNNotificationAction(identifier: "more-info", title: L("More info"), options: [.foreground])
            UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: Updater.category, actions: [now, more], intentIdentifiers: [])])
        }
        if UpdatePolicy.isDue(now: Date(), lastCheck: model.state.lastUpdateCheck, lastFailed: model.state.lastCheckFailed,
                              schedule: effectiveSchedule, atLaunch: true) {
            Task { await check(manual: false) }
        }
        reschedule()
    }

    var effectiveSchedule: UpdateSchedule {
        model.managed.forcedUpdateChecks == true && model.settings.updateSchedule == .never ? .daily : model.settings.updateSchedule
    }

    func reschedule() {
        timer?.invalidate()
        guard !isOff, !System.selfTest,
              let next = UpdatePolicy.nextCheck(lastCheck: model.state.lastUpdateCheck, lastFailed: model.state.lastCheckFailed,
                                                schedule: effectiveSchedule, now: Date()) else { return }
        // Checked again every hour so a Mac that slept past the time catches up.
        timer = Timer.scheduledTimer(withTimeInterval: max(60, min(3600, next.timeIntervalSinceNow)), repeats: false) { [weak self] _ in
            guard let self else { return }
            if UpdatePolicy.isDue(now: Date(), lastCheck: self.model.state.lastUpdateCheck, lastFailed: self.model.state.lastCheckFailed,
                                  schedule: self.effectiveSchedule, atLaunch: false) {
                Task { await self.check(manual: false) }
            }
            self.reschedule()
        }
        timer?.tolerance = 60
    }

    /// Checks now. A check by hand shows every outcome; an automatic one only announces a new version.
    @MainActor
    func check(manual: Bool) async {
        guard let url = feedURL, !isOff else { model.update.phase = .off; return }
        if !AppInfo.isBundled && !System.selfTest {
            model.update.phase = .failed(L("Development builds can't check for updates."))
            return
        }
        model.update.phase = .checking
        do {
            let data = try await System.fetch(url, timeout: manual ? UpdatePolicy.manualTimeout : 30)
            let releases = try ReleaseFeed.parse(data)
            model.state.lastUpdateCheck = Date()
            model.state.lastCheckFailed = false
            if let r = UpdatePolicy.newest(releases, current: AppInfo.currentVersion, channel: model.settings.updateChannel) {
                model.update.phase = .available(r)
                let skipped = model.state.skippedVersion == r.version.description || model.state.neverRemindUpdates
                if !manual && !skipped && model.settings.notifyUpdates {
                    System.notify(L("An update is available"), body: Lf(L("%@ %@ is ready to download."), AppInfo.name, r.version.description),
                                  id: "update-\(r.version)", category: Updater.category)
                }
                model.log.log("Update available: \(r.version)")
            } else {
                model.update.phase = .upToDate
            }
        } catch {
            model.state.lastUpdateCheck = Date()
            model.state.lastCheckFailed = true
            model.update.phase = .failed(L("Can't check right now. Try again later."))
            model.log.log("Update check failed: \(error.localizedDescription)")
        }
        reschedule()
    }

    /// Download & install: opens the release's disk image (or its page) in the browser.
    func download(_ r: Release) {
        if let u = r.downloadURL ?? r.pageURL { System.open(u) }
    }

    func skip(_ r: Release) { model.state.skippedVersion = r.version.description }

    /// Release notes for What's new: the feed with 3 tries (30 s each, waiting 1 s then 2 s), or the notes bundled
    /// with the app when checks are off.
    func releaseNotes(waits: [TimeInterval] = [1, 2]) async throws -> [Release] {
        guard let url = feedURL, !isOff else { return BundledReleaseNotes.all }
        let data = try await Retrying.run(waits: waits) { try await System.fetch(url, timeout: 30) }
        let r = try ReleaseFeed.parse(data)
        return r.isEmpty ? BundledReleaseNotes.all : r
    }

    var statusText: String {
        switch model.update.phase {
        case .idle: return L("Not checked yet")
        case .checking: return L("Checking…")
        case .upToDate: return L("You're up to date")
        case .available(let r): return Lf(L("Version %@ is available"), r.version.description)
        case .failed(let m): return m
        case .off: return offReason ?? L("Update checks are off.")
        }
    }
}

// MARK: Backups, export and import

final class Backups: ObservableObject {
    let model: AppModel
    weak var controller: AppController?
    struct Info: Equatable { var file: String; var sourceMac: String; var createdAt: Date; var matches: Bool }
    @Published var latest: Info?
    @Published var result: (text: String, isError: Bool)?
    private var resultTimer: Timer?
    /// History, bookmarks and filters can be left out of an export.
    static let historyFolders = ["History", "Bookmarks", "Filters"]

    init(model: AppModel, controller: AppController) { self.model = model; self.controller = controller }

    var folder: URL {
        if !model.settings.backupFolder.isEmpty { return URL(fileURLWithPath: model.settings.backupFolder) }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(AppInfo.name).appendingPathComponent(L("Backups"))
    }

    func currentDocument() -> BackupDocument {
        BackupDocument(appVersion: AppInfo.version, createdAt: Date(), sourceMac: Host.current().localizedName ?? "",
                       settings: model.store.snapshot(),
                       files: BackupDocument.collectFiles(in: model.dataFolder, skipping: AppModel.notBackedUp))
    }

    func backupFiles() -> [(url: URL, date: Date)] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter { $0.pathExtension == AppInfo.backupExtension }.map { u in
            (u, (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
    }

    func latestBackup() -> (url: URL, doc: BackupDocument)? {
        for b in backupFiles().sorted(by: { $0.date > $1.date }) {
            if let d = try? Data(contentsOf: b.url), let doc = try? BackupDocument.decode(d) { return (b.url, doc) }
        }
        return nil
    }

    /// The info lines: "Current settings match / differ from the backup at …".
    func refresh() {
        guard let (url, doc) = latestBackup() else { latest = nil; return }
        latest = Info(file: url.lastPathComponent, sourceMac: doc.sourceMac, createdAt: doc.createdAt, matches: doc.sameContent(as: currentDocument()))
    }

    func show(_ text: String, error: Bool = false) {
        result = (text, error)
        model.log.log("Backup: \(text)")
        resultTimer?.invalidate()
        resultTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in self?.result = nil }
    }

    func backUp() {
        let doc = currentDocument()
        if let last = latestBackup(), last.doc.sameContent(as: doc) {
            show(L("Nothing changed since the last backup."))
            refresh()
            return
        }
        let url = folder.appendingPathComponent(BackupFiles.name(appName: AppInfo.name, date: doc.createdAt, ext: AppInfo.backupExtension))
        do {
            try System.write(doc.encoded(), to: url)
            for old in BackupFiles.toPrune(backupFiles(), now: Date()) { try? System.trash(old) }
            show(L("Backup done."))
        } catch {
            show(Lf(L("Can't use this location: %@"), error.localizedDescription), error: true)
        }
        refresh()
    }

    func restoreLatest() {
        guard let (url, doc) = latestBackup() else { return show(L("No backup found."), error: true) }
        let a = System.ask("restore", title: L("Restore settings from the backup?"),
                           text: Lf(L("All settings, layouts, workspaces, templates and presets are replaced by those in “%@” from %@."),
                                        url.lastPathComponent, Formatting.relative(doc.createdAt)),
                           buttons: [L("Restore"), L("Cancel")])
        guard a == 0 else { return }
        apply(doc)
        show(L("Settings restored."))
    }

    /// Replaces every setting and data file with the document's, then applies them at once.
    func apply(_ doc: BackupDocument) {
        model.store.replaceAll(with: doc.settings)
        try? doc.restoreFiles(into: model.dataFolder, skipping: AppModel.notBackedUp)
        model.settings = model.store.load(AppSettings.key, default: AppSettings())
        model.objectWillChange.send()
        refresh()
    }

    func export(to url: URL, includeHistory: Bool) {
        var doc = currentDocument()
        if !includeHistory { doc = doc.excluding(folders: Backups.historyFolders) }
        do {
            try System.write(doc.encoded(), to: url)
            show(Lf(L("Settings exported to “%@”."), url.lastPathComponent))
        } catch { show(Lf(L("Couldn't export: %@"), error.localizedDescription), error: true) }
    }

    /// Import: reads the file, asks before replacing.
    func importFile(_ url: URL) {
        do {
            let doc = try BackupDocument.decode(Data(contentsOf: url))
            let a = System.ask("import", title: Lf(L("Replace all settings with those in “%@”?"), url.lastPathComponent),
                               text: Lf(L("Made on %@ (%@) with version %@. Your current settings are replaced."),
                                            Formatting.relative(doc.createdAt), doc.sourceMac.isEmpty ? L("unknown Mac") : doc.sourceMac, doc.appVersion),
                               buttons: [L("Replace"), L("Cancel")])
            guard a == 0 else { return }
            apply(doc)
            show(L("Settings imported."))
        } catch {
            show(Lf(L("Settings file is damaged: %@"), error.localizedDescription), error: true)
        }
    }

    /// Reset all settings (and data files unless kept).
    func resetAll(keepData: Bool) {
        for k in model.store.keys() { model.store.setRawText(nil, key: k) }
        if !keepData {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: model.dataFolder.path)) ?? [] where !AppModel.notBackedUp.contains(name) {
                try? System.trash(model.dataFolder.appendingPathComponent(name))
            }
        }
        for t in ToolCatalog.all { model.module(t.id)?.resetSettings() }
        model.settings = AppSettings()
        model.log.log("All settings reset (data kept: \(keepData))")
    }
}

// MARK: Bug reports and crashes

final class Reports: ObservableObject {
    let model: AppModel
    enum Phase: Equatable { case idle, collecting, done(URL), failed(String) }
    @Published var phase: Phase = .idle
    @Published var crashLog: (url: URL, text: String)?
    /// Where bug reports go (the Desktop; the self-test sets a scratch folder).
    var destination = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]

    init(model: AppModel) { self.model = model }

    static var issueFooter: String {
        "\n\n---\n\(AppInfo.name) \(AppInfo.version), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }

    /// Makes a zip of the logs and settings (no personal files) on the Desktop.
    func create(completion: (() -> Void)? = nil) {
        phase = .collecting
        let name = BugReportContents.name(appName: AppInfo.name, date: Date())
        let staging = (System.scratchRoot ?? FileManager.default.temporaryDirectory).appendingPathComponent("toolbox-report-\(getpid())")
        let zip = staging.appendingPathComponent(name + ".zip")
        let folder = staging.appendingPathComponent(name)
        let settings = model.store.snapshot()
        let logs = model.log.files
        let about = "\(AppInfo.name) \(AppInfo.version)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
            + "Tools on: \(model.activeModules.map(\.id).joined(separator: ", "))\n"
        let dest = destination.appendingPathComponent(name + ".zip")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var outcome: Phase
            do {
                try? FileManager.default.removeItem(at: staging)
                try BugReportContents.stage(into: folder, logs: logs, settings: settings, about: about,
                                            home: FileManager.default.homeDirectoryForCurrentUser.path)
                let code = System.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", folder.path, zip.path], writesTo: zip)
                guard code == 0 else { throw ToolError(message: L("The zip couldn't be made.")) }
                try System.copyItem(zip, to: dest)
                outcome = .done(dest)
            } catch {
                outcome = .failed(Lf(L("Couldn't create the bug report: %@"), error.localizedDescription))
            }
            try? FileManager.default.removeItem(at: staging)
            DispatchQueue.main.async {
                self?.phase = outcome
                self?.model.log.log("Bug report: \(outcome)")
                completion?()
            }
        }
    }

    /// After a crash, the next start offers to report it.
    func checkForCrash(in folder: URL, controller: AppController) {
        let since = model.state.lastCrashCheck
        model.state.lastCrashCheck = Date()
        guard since != nil, !model.isHidden("crash-report"),
              let latest = CrashReports.find(in: folder, executable: AppInfo.executable, since: since).first,
              let text = try? String(contentsOf: latest, encoding: .utf8) else { return }
        crashLog = (latest, String(text.prefix(60_000)))
        controller.windows.show("crash", title: L("Report a Crash"), size: CGSize(width: 640, height: 520), min: CGSize(width: 480, height: 420)) {
            CrashReportView(reports: self, model: model, controller: controller)
        }
    }

    /// Opens a prefilled GitHub issue; the crash log goes on the clipboard (too long for a link).
    func reportCrash(comment: String) {
        guard let log = crashLog else { return }
        System.copy(log.text)
        let body = comment + "\n\n" + L("(The crash log is on the clipboard: paste it here.)") + Reports.issueFooter
        if let url = IssueLink.make(repo: AppInfo.repoURL, title: Lf(L("Crash: %@"), log.url.lastPathComponent), body: body) {
            System.open(url)
        }
    }
}

// MARK: Permissions helpers

enum Permissions {
    /// The kept Full Disk Access answer (fix round 7): read once per launch, on Check Again and after the user went to
    /// grant it, never on every refresh (each read without the permission logs a sandbox refusal).
    static var fullDiskAccess = FullDiskAccessCheck()

    static func fullDiskAccessGranted() -> Bool { fullDiskAccess.granted(probe: readFullDiskAccess) }

    /// Check Again: the next question reads macOS's answer again.
    static func checkFullDiskAccessAgain() {
        if System.selfTest { System.record("full disk access: read again") }
        fullDiskAccess.forget()
    }

    /// The user is on the way to grant it (Grant…, Open Full Disk Access): read again when they come back.
    static func fullDiskAccessMayChange() {
        if System.selfTest { System.record("full disk access: read on return") }
        fullDiskAccess.expectChange()
    }

    /// Opens macOS's privacy database read-only (only Full Disk Access allows it; no prompt appears either way). Never
    /// touches another app's container or data: macOS shows "Data Access Blocked" for those (see
    /// `FullDiskAccessProbe`). The self-test never comes here (its permissions are stubs).
    static func readFullDiskAccess() -> Bool {
        if System.selfTest { System.record("full disk access: read"); return System.stubPermissions[.fullDiskAccess] == .granted }
        for path in FullDiskAccessProbe.paths(home: NSHomeDirectory()) where FileManager.default.fileExists(atPath: path) {
            let fd = open(path, O_RDONLY)
            if fd >= 0 { close(fd); return true }
            return false
        }
        return false
    }

    /// Moom's help says macOS 27.3 moves window control to "System & App Protection Override" (not confirmed).
    static var windowControlName: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return (v.majorVersion, v.minorVersion) >= (27, 3) || v.majorVersion > 27
            ? L("Accessibility (or System & App Protection Override)") : L("Accessibility")
    }
}
