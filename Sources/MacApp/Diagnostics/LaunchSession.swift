import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// Launch items: what starts with the Mac, scanned on request (never on its own), with save and compare, enable and
/// disable, delete to the Trash, details, VirusTotal (only with the user's key) and the task editor.
final class StartupSession: ObservableObject {
    unowned let tool: DiagTool
    @Published private(set) var items: [LaunchItem] = []
    @Published var category: LaunchCategory = .userAgents
    @Published var selection: Set<String> = []
    @Published private(set) var scanning = false
    @Published private(set) var progress = ""
    @Published private(set) var scannedAt: Date?
    @Published private(set) var partial = false
    @Published var message = ""
    @Published var differences: [LaunchCompare.Difference]?
    @Published var comparedWith = ""
    @Published var detail: LaunchItem?
    @Published var plistText: (String, String)?
    @Published var unknown: [LaunchItem] = []
    /// Results of VirusTotal submits by item id.
    @Published var submitResults: [String: String] = [:]
    @Published var showUnknown = false
    @Published var smartFolder: TaskSmartFolder?
    @Published var vtState = ""
    private var stopFlag = false
    private var generation = 0
    private var watchers: [DispatchSourceFileSystemObject] = []
    var watchSnapshot: [String: Date] = [:]
    private(set) var lastScanWasAdmin = false

    init(tool: DiagTool) { self.tool = tool }
    var settings: LaunchSettings { tool.settings.launch }
    func update(_ f: (inout LaunchSettings) -> Void) { tool.update { f(&$0.launch) } }

    /// Shows only disabled items across every category (with Enable as the fix).
    @Published var disabledOnly = false

    var shown: [LaunchItem] {
        if disabledOnly { return items.filter { $0.disabled && settings.view.shows($0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        if let f = smartFolder { return items.filter { f.matches($0, tags: settings.tags[$0.id] ?? []) && settings.view.shows($0) } }
        return settings.view.items(items, in: category)
    }

    func stop() { stopScan() }

    // MARK: Opening (Full Disk Access step, the background-items question, change watcher opt-in)

    func opened() {
        if !settings.changeWatcherAsked {
            let a = System.ask("diag.watcher-optin", title: L("Tell you when launch items change?"),
                               text: L("While Grabwell Toolbox runs, it can notice launch agents and daemons being added, changed or removed, and notify you. You can change this in the settings."),
                               buttons: [L("Notify Me"), L("Not Now")], style: .informational)
            update { $0.changeWatcherAsked = true; $0.changeWatcher = a == 0 }
        }
        if items.isEmpty && !scanning { scan() }
    }

    var hasFullDiskAccess: Bool { System.permissionStatus(.fullDiskAccess) == .granted }

    // MARK: Scanning

    func stopScan() { stopFlag = true; generation += 1; if scanning { scanning = false; progress = L("Stopped. No results are shown for a stopped scan.") ; items = [] } }

    /// When the scan began: the Stop button takes Scan's place, so a press in the first moment was meant for Scan
    /// (BUG 31: the window's own scan started under the pointer and the press stopped it).
    private(set) var scanStartedAt = Date.distantPast
    static let stopGrace: TimeInterval = 1.5

    /// The toolbar's Stop: ignored within `stopGrace` of the scan's start.
    func stopPressed(now: Date = Date()) {
        guard now.timeIntervalSince(scanStartedAt) >= StartupSession.stopGrace else { return }
        stopScan()
    }

    /// Scans every category (off the main thread). A stopped scan shows nothing.
    func scan(includeBackground: Bool = false) {
        guard !scanning else { return }
        generation += 1
        let gen = generation
        stopFlag = false
        scanning = true
        scanStartedAt = Date()
        partial = !hasFullDiskAccess
        progress = L("Scanning…")
        message = ""
        let st = settings
        var background: [LaunchItem] = []
        if includeBackground {
            switch System.runAsAdmin("/usr/bin/sfltool dumpbtm", reason: L("Grabwell Toolbox wants to read the list of login and background items.")) {
            case .success(let out): background = LaunchParse.backgroundItems(out); lastScanWasAdmin = true
            case .failure(let e): if !e.cancelled { message = e.message }
            }
        }
        let work = { [weak self] in
            guard let self else { return }
            var found = LaunchScanner.scan(settings: st, progress: { p in DispatchQueue.main.async { if gen == self.generation && self.scanning { self.progress = p } } }, stop: { self.stopFlag })
            found += background
            if st.verifySignatures || st.hashes {
                for i in found.indices {
                    if self.stopFlag { break }
                    // One pool per item: signature checks and hashing leave temporary objects behind (BUG 53).
                    autoreleasepool {
                        let target = LaunchScanner.target(found[i])
                        guard !target.isEmpty else { return }
                        if st.verifySignatures && found[i].signature == nil { found[i].signature = System.signature(target).info }
                        if st.hashes && (System.selfTest || FileManager.default.isReadableFile(atPath: target)) { found[i].hashes = System.fileHashes(target) }
                    }
                }
                DispatchQueue.main.async { MemoryWatch.note("Launch Items: signatures and hashes") }
            }
            let done: () -> Void = {
                guard gen == self.generation else { return }
                self.scanning = false
                if self.stopFlag { self.items = []; return }
                self.items = found
                self.scannedAt = Date()
                self.progress = self.settings.view.foundLine(found) + (self.partial ? " · " + L("partial: no Full Disk Access") : "")
                self.tool.processes.labels = self.programLabels()
                if st.virusTotal { self.checkVirusTotal() }
            }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    /// Background items: asked once per scan request; "remember" is kept only for Yes.
    func scanWithBackgroundItems() {
        var include = tool.state.elevatedChoice == true
        if !include {
            let a = System.ask("diag.elevated", title: L("Include login and background items?"),
                               text: L("The system's list of login and background items can only be read with your administrator password. Without it, everything else is still scanned."),
                               buttons: [L("Include"), L("Not Now")], style: .informational,
                               suppression: (isHidden: false, hide: { [weak self] in self?.tool.state.elevatedChoice = true; self?.tool.saveState() }))
            include = a == 0
        }
        scan(includeBackground: include)
    }

    /// Program path → label, so the process list can say which agent started a process.
    func programLabels() -> [String: String] {
        var out: [String: String] = [:]
        for i in items where !i.label.isEmpty && i.program.hasPrefix("/") { out[i.program] = i.label }
        return out
    }

    func item(label: String) -> LaunchItem? { items.first { $0.label == label } }
    func select(label: String) {
        guard let i = item(label: label) else { return }
        smartFolder = nil
        category = i.category
        selection = [i.id]
    }

    // MARK: Enable, disable, delete

    func setEnabled(_ i: LaunchItem, _ on: Bool) {
        if let src = i.source { message = Lf(L("Items from %@ are shown only, never changed."), src); return }
        switch i.category {
        case .userAgents, .globalAgents, .daemons:
            let domain = i.category == .daemons ? "system" : (i.category == .globalAgents && i.path.hasPrefix("/Library") ? "gui/\(getuid())" : "gui/\(getuid())")
            let admin = i.category == .daemons
            let r = System.launchctl([on ? "enable" : "disable", "\(domain)/\(i.label)"], admin: admin)
            if !r.ok { message = Lf(L("%@ couldn't be changed: %@"), i.name, r.output); return }
            if !on { _ = System.launchctl(["bootout", "\(domain)/\(i.label)"], admin: admin) } else { _ = System.launchctl(["bootstrap", domain, i.path], admin: admin) }
            replace(i) { $0.disabled = !on }
        default:
            message = L("This kind of item can't be switched off here; remove it or use the app that installed it.")
        }
    }

    /// Moves the item's file to the Trash after asking (launchd stops it first). Undo puts it back.
    func delete(_ i: LaunchItem) {
        if let src = i.source { message = Lf(L("Items from %@ are shown only, never changed."), src); return }
        guard i.path.hasPrefix("/") || i.path.hasPrefix(System.launchRoots.home) else { message = L("This item has no file to remove."); return }
        let a = System.ask("diag.launch-delete", title: Lf(L("Move “%@” to the Trash?"), i.name),
                           text: L("It stops running and won't start again. You can put it back from the Trash (or with Undo)."), buttons: [L("Move to Trash"), L("Cancel")])
        guard a == 0 else { return }
        if [.userAgents, .globalAgents, .daemons].contains(i.category), !i.label.isEmpty {
            let domain = i.category == .daemons ? "system" : "gui/\(getuid())"
            _ = System.launchctl(["bootout", "\(domain)/\(i.label)"], admin: i.category == .daemons)
        }
        let url = URL(fileURLWithPath: i.path)
        if i.path.hasPrefix("/Library/") && !System.selfTest {
            func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            let trash = (NSHomeDirectory() as NSString).appendingPathComponent(".Trash/" + url.lastPathComponent)
            if case .failure(let e) = System.runAsAdmin("/bin/mv \(q(i.path)) \(q(trash)) && /usr/sbin/chown \(getuid()) \(q(trash))", reason: L("Grabwell Toolbox wants to move a system launch item to the Trash.")) {
                message = e.cancelled ? "" : e.message; return
            }
            undo = (url, URL(fileURLWithPath: trash))
        } else {
            do {
                var out: NSURL?
                if System.selfTest, let root = System.scratchRoot {
                    // The self-test's "Trash" is a scratch folder, so Undo can be checked.
                    let t = root.appendingPathComponent(".Trash-test").appendingPathComponent(url.lastPathComponent)
                    try FileManager.default.createDirectory(at: t.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try System.moveItem(url, to: t)
                    out = t as NSURL
                } else { try FileManager.default.trashItem(at: url, resultingItemURL: &out) }
                undo = (url, (out as URL?) ?? url)
            } catch { message = error.localizedDescription; return }
        }
        items.removeAll { $0.id == i.id }
    }

    @Published private(set) var undo: (URL, URL)?
    func undoDelete() {
        guard let (orig, trashed) = undo else { return }
        do { try System.moveItem(trashed, to: orig); undo = nil; scan() } catch { message = error.localizedDescription }
    }

    private func replace(_ i: LaunchItem, _ f: (inout LaunchItem) -> Void) {
        guard let k = items.firstIndex(where: { $0.id == i.id }) else { return }
        f(&items[k])
    }

    // MARK: Save, compare, export

    func saveScan() {
        guard let url = System.chooseSaveURL(name: LaunchCompare.fileName(Date()), type: .json) else { return }
        do { try System.write(LaunchCompare.encode(items, date: Date()), to: url); message = Lf(L("Saved %@"), url.lastPathComponent) } catch { message = error.localizedDescription }
    }

    /// Compares a saved scan with what's on screen now (no new scan).
    func compare() {
        guard let url = System.chooseFiles(title: L("Choose a saved launch item scan"), types: [.json], folders: false).first else { return }
        compare(with: url)
    }

    func compare(with url: URL) {
        do {
            let saved = try LaunchCompare.decode(Data(contentsOf: url))
            differences = LaunchCompare.compare(saved: saved.items, current: items)
            comparedWith = Lf(L("Compared with the scan of %@"), DiagFormat.dateTime(saved.date))
        } catch { message = Lf(L("“%@” isn't a saved launch item scan."), url.lastPathComponent) }
    }

    func export() {
        guard let url = System.chooseSaveURL(name: L("Launch Items") + ".csv", type: nil) else { return }
        let format: LaunchItemsReport.Format = ["json": .json, "xml": .xml, "txt": .text, "tsv": .tab][url.pathExtension.lowercased()] ?? .csv
        try? System.write(Data(LaunchItemsReport.render(items, format: format).utf8), to: url)
    }

    func copy(_ list: [LaunchItem]) { System.copy(LaunchItemsReport.render(list, format: .text)) }

    func showPlist(_ i: LaunchItem) {
        guard let d = System.readLaunchFile(i.path), let p = try? PropertyListSerialization.propertyList(from: d, format: nil),
              let x = try? PropertyListSerialization.data(fromPropertyList: p, format: .xml, options: 0) else { message = L("The property list can't be read."); return }
        plistText = (i.name, String(decoding: x, as: UTF8.self))
    }

    // MARK: Other accounts and offline systems (read-only)

    /// Other users' launch agents on this Mac: their home folders need administrator rights, so one admin command
    /// copies the agents into a private temporary folder, which is then read and removed.
    func scanOtherUsers() {
        let tmp = (System.selfTest ? (System.scratchRoot ?? FileManager.default.temporaryDirectory) : FileManager.default.temporaryDirectory)
            .appendingPathComponent("toolbox-launch-users-\(UUID().uuidString.prefix(8))")
        let cmd = OfflineSystem.copyCommand(into: tmp.path, me: NSUserName(), uid: getuid())
        switch System.runAsAdmin(cmd, reason: L("Grabwell Toolbox wants to read other users' launch agents (read only).")) {
        case .failure(let e): if !e.cancelled { message = e.message }; return
        case .success: break
        }
        let fm = FileManager.default
        var found: [LaunchItem] = []
        for user in ((try? fm.contentsOfDirectory(atPath: tmp.path)) ?? []).sorted() where !user.hasPrefix(".") {
            let dir = tmp.appendingPathComponent(user).path
            for n in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where n.hasSuffix(".plist") {
                guard let d = fm.contents(atPath: (dir as NSString).appendingPathComponent(n)) else { continue }
                let original = "/Users/\(user)/Library/LaunchAgents/\(n)"
                var item = LaunchParse.plist(d, path: original, category: .userAgents) { System.selfTest ? !$0.contains("missing") : fm.fileExists(atPath: $0) }
                item.id = "user:\(user):" + n
                item.source = Lf(L("the account “%@”"), user)
                item.name += " (" + user + ")"
                found.append(item)
            }
        }
        try? fm.removeItem(at: tmp)
        items.removeAll { $0.id.hasPrefix("user:") }
        items += found
        category = .userAgents
        message = found.isEmpty ? L("Other accounts have no launch agents (or none could be read).") : Lf(L("%d launch agents of other accounts added (shown only)."), found.count)
    }

    /// Another Mac system on a mounted disk: its launch items, read only.
    func scanVolume(_ volume: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: (volume as NSString).appendingPathComponent("Library")) else {
            message = Lf(L("“%@” doesn't look like a Mac system disk (it has no Library folder)."), (volume as NSString).lastPathComponent); return
        }
        let st = settings
        let homes = OfflineSystem.homes(volume: volume) { (try? fm.contentsOfDirectory(atPath: $0)) ?? [] }
        let name = (volume as NSString).lastPathComponent
        var found = LaunchScanner.scan(settings: st, progress: { _ in }, stop: { false }, roots: (homes.first ?? volume + "/var/empty", volume))
        for h in homes.dropFirst() {
            let user = (h as NSString).lastPathComponent
            found += LaunchScanner.scan(settings: st, progress: { _ in }, stop: { false }, roots: (h, volume), only: [.userAgents, .browserExtensions]).map { var x = $0; x.name += " (" + user + ")"; return x }
        }
        for k in found.indices { found[k].source = Lf(L("the disk “%@”"), name); found[k].id = "offline:" + found[k].id }
        stopScan()
        items = found
        scannedAt = Date()
        progress = Lf(L("%d items on “%@” (shown only)"), found.count, name)
    }

    /// Mounted disks other than the startup disk that hold a Mac system.
    static func systemVolumes() -> [String] {
        let fm = FileManager.default
        let base = System.selfTest ? (System.scratchRoot?.appendingPathComponent("Volumes").path ?? "/Volumes") : "/Volumes"
        return ((try? fm.contentsOfDirectory(atPath: base)) ?? []).sorted().map { (base as NSString).appendingPathComponent($0) }
            .filter { fm.fileExists(atPath: ($0 as NSString).appendingPathComponent("Library")) && fm.fileExists(atPath: ($0 as NSString).appendingPathComponent("Users")) }
    }

    // MARK: VirusTotal (key + switch; never Apple items; stops at the rate limit)

    func checkVirusTotal() {
        guard settings.virusTotal, let key = System.keychainKey("virustotal"), !key.isEmpty else { vtState = L("VirusTotal is off or has no key."); return }
        let todo = items.filter { !$0.isApple && $0.hashes["SHA-256"] != nil && $0.virusTotal == nil }
        guard !todo.isEmpty else { return }
        vtState = Lf(L("Checking %d items with VirusTotal…"), todo.count)
        Task { @MainActor in
            var unknownList: [LaunchItem] = []
            for i in todo {
                guard let h = i.hashes["SHA-256"] else { continue }
                switch await System.virusTotal(sha256: h, key: key) {
                case .found(let ratio, let flagged): replace(i) { $0.virusTotal = ratio; $0.flagged = flagged }
                case .unknown: replace(i) { $0.virusTotal = L("unknown") }; unknownList.append(i)
                case .rateLimited: vtState = L("VirusTotal's limit is reached; the rest is checked on the next scan."); unknown = unknownList; return
                case .failed(let why): vtState = Lf(L("VirusTotal failed: %@"), why); return
                }
            }
            unknown = unknownList
            vtState = unknownList.isEmpty ? L("VirusTotal checked every item.") : Lf(L("%d items are unknown to VirusTotal."), unknownList.count)
        }
    }

    /// Opens VirusTotal's upload page and shows the file (uploading is the user's own step in the browser).
    /// Submit: with a VirusTotal key, uploads the file after asking and opens its report; without one, opens the
    /// upload page and shows the file.
    func submit(_ i: LaunchItem) {
        let t = LaunchScanner.target(i)
        guard settings.virusTotal, let key = System.keychainKey("virustotal"), !key.isEmpty else {
            System.reveal(URL(fileURLWithPath: t))
            System.open(URL(string: "https://www.virustotal.com/gui/home/upload")!)
            return
        }
        uploadToVirusTotal([i], key: key)
    }

    // MARK: Change watcher (while the app runs)

    var watchedFolders: [String] {
        let r = System.launchRoots
        return [LaunchCategory.userAgents, .globalAgents, .daemons].flatMap { c in c.folders.filter { !$0.hasPrefix("/System") } }.map { f in
            f.hasPrefix("~") ? r.home + f.dropFirst() : r.system + f
        }
    }

    func startWatcher() {
        guard watchers.isEmpty else { return }
        watchSnapshot = folderSnapshot()
        noticeChangesWhileAway()
        if System.selfTest { System.record("watch launch folders"); return }
        for f in watchedFolders {
            let fd = open(f, O_EVTONLY)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            src.setEventHandler { [weak self] in DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.foldersChanged() } }
            src.setCancelHandler { close(fd) }
            src.resume()
            watchers.append(src)
        }
    }

    func stopWatcher() { watchers.forEach { $0.cancel() }; watchers = []; saveWatchSnapshot() }

    func folderSnapshot() -> [String: Date] {
        var out: [String: Date] = [:]
        let fm = FileManager.default
        for f in watchedFolders {
            for n in (try? fm.contentsOfDirectory(atPath: f)) ?? [] where n.hasSuffix(".plist") {
                let p = (f as NSString).appendingPathComponent(n)
                if settings.unwatched.contains(p) { continue }
                out[p] = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date ?? .distantPast
            }
        }
        return out
    }

    /// Says what was added, changed or removed since the last look.
    func foldersChanged() {
        let now = folderSnapshot()
        var lines: [String] = []
        for (p, d) in now { if let old = watchSnapshot[p] { if old != d { lines.append(Lf(L("Changed: %@"), (p as NSString).lastPathComponent)) } } else { lines.append(Lf(L("Added: %@"), (p as NSString).lastPathComponent)) } }
        for p in watchSnapshot.keys where now[p] == nil { lines.append(Lf(L("Removed: %@"), (p as NSString).lastPathComponent)) }
        watchSnapshot = now
        saveWatchSnapshot()
        guard !lines.isEmpty else { return }
        System.notify(Lf(L("%@ noticed a change"), AppInfo.name), body: lines.sorted().joined(separator: "\n"))
    }
}

/// Reads launch items from disk (the self-test points it at scratch folders).
enum LaunchScanner {
    static func path(_ folder: String) -> String {
        let r = System.launchRoots
        return folder.hasPrefix("~") ? r.home + folder.dropFirst() : r.system + folder
    }

    /// The file whose signature and hash count: the program, else the bundle's executable, else the file itself.
    static func target(_ i: LaunchItem) -> String {
        if i.program.hasPrefix("/") { return i.program }
        if i.category == .cronJobs { return "" }
        return System.executable(of: i.path)
    }

    /// `roots` scans another system on a mounted disk (or a copied folder) instead of this Mac: read-only, nothing
    /// asked of this Mac's live services (cron, launchctl, Safari); `only` limits the categories.
    static func scan(settings: LaunchSettings, progress: (String) -> Void, stop: () -> Bool, roots: (home: String, system: String)? = nil,
                     only: Set<LaunchCategory>? = nil) -> [LaunchItem] {
        let fm = FileManager.default
        let live = roots == nil
        func at(_ f: String) -> String {
            guard let r = roots else { return path(f) }
            return f.hasPrefix("~") ? r.home + f.dropFirst() : r.system + f
        }
        let disabled = live ? LaunchParse.disabledLabels(System.disabledLabelsText()) : []
        var out: [LaunchItem] = []
        for c in LaunchCategory.allCases where !c.needsAdmin && (only?.contains(c) ?? true) {
            if stop() { return [] }
            if settings.onlyThisUser && ![.userAgents, .loginItems, .cronJobs, .browserExtensions].contains(c) { continue }
            progress(Lf(L("Scanning %@…"), c.title))
            switch c {
            case .userAgents, .globalAgents, .daemons:
                for f in c.folders {
                    let dir = at(f)
                    for n in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where n.hasSuffix(".plist") {
                        let p = (dir as NSString).appendingPathComponent(n)
                        guard let d = fm.contents(atPath: p) else { continue }
                        var item = LaunchParse.plist(d, path: p, category: c, disabledLabels: disabled) { System.selfTest ? !$0.contains("missing") : fm.fileExists(atPath: (roots?.system ?? "") + $0) }
                        let a = try? fm.attributesOfItem(atPath: p)
                        item.modified = a?[.modificationDate] as? Date
                        item.size = (a?[.size] as? NSNumber)?.int64Value
                        item.quarantined = live && !item.program.isEmpty && System.isQuarantined(item.program)
                        out.append(item)
                        if !item.insertedLibraries.isEmpty {
                            var ins = LaunchItem(id: "insert:" + p, category: .libraryInserts, name: item.insertedLibraries.joined(separator: ", "), path: p)
                            ins.label = item.label; ins.program = item.insertedLibraries.first ?? ""
                            out.append(ins)
                        }
                    }
                }
            case .loginItems:
                // Helpers that apps register as login items live inside the app (Contents/Library/LoginItems).
                for apps in [at("/Applications"), at("~/Applications")] {
                    for app in ((try? fm.contentsOfDirectory(atPath: apps)) ?? []).sorted() where app.hasSuffix(".app") {
                        let li = (apps as NSString).appendingPathComponent(app + "/Contents/Library/LoginItems")
                        for h in (try? fm.contentsOfDirectory(atPath: li)) ?? [] where h.hasSuffix(".app") {
                            var item = LaunchItem(id: "login:" + li + "/" + h, category: .loginItems, name: (h as NSString).deletingPathExtension, path: (li as NSString).appendingPathComponent(h))
                            item.label = Bundle(path: item.path)?.bundleIdentifier ?? ""
                            item.command = Lf(L("Inside %@"), app)
                            out.append(item)
                        }
                    }
                }
            case .cronJobs:
                if live { out += LaunchParse.crontab(System.cronTable(), owner: NSUserName()) }
            case .browserExtensions:
                let home = at("~/Library/Application Support")
                for (browser, sub) in [("Chrome", "Google/Chrome"), ("Edge", "Microsoft Edge"), ("Brave", "BraveSoftware/Brave-Browser"), ("Chromium", "Chromium")] {
                    let base = (home as NSString).appendingPathComponent(sub)
                    for profile in (try? fm.contentsOfDirectory(atPath: base)) ?? [] where profile == "Default" || profile.hasPrefix("Profile") {
                        let ext = "\(base)/\(profile)/Extensions"
                        for id in (try? fm.contentsOfDirectory(atPath: ext)) ?? [] {
                            guard let ver = ((try? fm.contentsOfDirectory(atPath: "\(ext)/\(id)")) ?? []).sorted().last,
                                  let d = fm.contents(atPath: "\(ext)/\(id)/\(ver)/manifest.json"),
                                  let item = LaunchParse.browserExtension(d, id: id, browser: browser, path: "\(ext)/\(id)/\(ver)") else { continue }
                            out.append(item)
                        }
                    }
                }
                let ff = (home as NSString).appendingPathComponent("Firefox/Profiles")
                for profile in (try? fm.contentsOfDirectory(atPath: ff)) ?? [] {
                    for x in (try? fm.contentsOfDirectory(atPath: "\(ff)/\(profile)/extensions")) ?? [] where x.hasSuffix(".xpi") {
                        var item = LaunchItem(id: "browser:Firefox:\(x)", category: .browserExtensions, name: (x as NSString).deletingPathExtension + " (Firefox)", path: "\(ff)/\(profile)/extensions/\(x)")
                        item.label = x
                        out.append(item)
                    }
                }
                for s in live ? System.safariExtensions() : [] {
                    var item = LaunchItem(id: "browser:Safari:\(s)", category: .browserExtensions, name: s + " (Safari)", path: "")
                    item.label = s
                    out.append(item)
                }
            case .systemExtensions:
                let dir = at("/Library/SystemExtensions")
                for uuid in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                    for x in (try? fm.contentsOfDirectory(atPath: (dir as NSString).appendingPathComponent(uuid))) ?? [] where x.hasSuffix(".systemextension") {
                        out.append(LaunchItem(id: "sysext:\(uuid)/\(x)", category: .systemExtensions, name: (x as NSString).deletingPathExtension, path: "\(dir)/\(uuid)/\(x)"))
                    }
                }
            case .libraryInserts, .backgroundItems:
                break
            default:
                for f in c.folders {
                    let dir = at(f)
                    for n in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() where c.bundleExtensions.isEmpty || c.bundleExtensions.contains((n as NSString).pathExtension.lowercased()) {
                        guard !n.hasPrefix(".") else { continue }
                        let p = (dir as NSString).appendingPathComponent(n)
                        var item = LaunchItem(id: p, category: c, name: (n as NSString).deletingPathExtension, path: p)
                        item.label = Bundle(path: p)?.bundleIdentifier ?? ""
                        item.modified = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date
                        out.append(item)
                    }
                }
            }
        }
        return out
    }
}

extension System {
    static func readLaunchFile(_ path: String) -> Data? { FileManager.default.contents(atPath: path) }
}
