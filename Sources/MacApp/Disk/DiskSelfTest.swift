import AppKit
import ToolboxCore

/// Disk Space checks. Only small generated trees under the scratch folder are scanned, searched, cleaned or trashed
/// (never the real disk, the home folder or /): every scanner refuses places outside the scratch folder, disks,
/// snapshots and running apps are stubs, the admin prompt only records, and "the Trash" is a scratch folder.
extension SelfTest {
    static func makeDiskTree(_ tree: URL) {
        let fm = FileManager.default
        func file(_ rel: String, _ bytes: Int, _ byte: UInt8 = 65) {
            let u = tree.appendingPathComponent(rel)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: u.path, contents: Data(repeating: byte, count: bytes))
        }
        for i in 1...300 { file(String(format: "Documents/doc-%03d.txt", i), 200 + i) }
        for i in 1...400 { file(String(format: "Photos/2026/img-%04d.jpg", i), 600) }
        for i in 1...200 { file(String(format: "Code/build/obj-%03d.o", i), 100) }
        file("Videos/holiday.mov", 400_000)
        file("Videos/clip.mp4", 150_000)
        file(".hidden/secret.txt", 50)
        file("Locked/inside.txt", 10)
        try? fm.linkItem(atPath: tree.appendingPathComponent("Videos/clip.mp4").path, toPath: tree.appendingPathComponent("Documents/clip-link.mp4").path)
        try? fm.createSymbolicLink(atPath: tree.appendingPathComponent("Documents/loop").path, withDestinationPath: tree.path)
        chmod(tree.appendingPathComponent("Locked").path, 0o000)
    }

    static func diskChecks(_ model: AppModel, _ c: AppController, _ tool: DiskTool, _ sc: Scratch) {
        System.resetRecorded()
        let fm = FileManager.default
        let base = sc.root.appendingPathComponent("Disk")
        let tree = base.appendingPathComponent("Tree")
        makeDiskTree(tree)
        defer { chmod(tree.appendingPathComponent("Locked").path, 0o755) }
        System.stubDiskVolumes = [SpaceVolume(path: tree.path, name: "Test Disk", kinds: [.internalDisk],
                                              figures: VolumeFigures(total: 100_000_000, free: 50_000_000, availableImportant: 51_000_000))]
        System.stubSnapshots = [LocalSnapshot(name: "com.apple.TimeMachine.2026-12-20-101010.local", date: Date(), isTimeMachine: true)]
        System.stubContainerVolumes = [ContainerVolume(name: "VM", roles: ["VM"], used: 1_000_000)]
        System.stubFullDiskAccess = true

        // The tool, its parts and its safety rules.
        check(ToolCatalog.tool("disk")?.isBuilt == true, "disk space: built")
        if !tool.active { check(model.setEnabled("disk", true) == nil, "disk space: switches on") }
        check(tool.active, "disk space: active")
        check(tool.partOn("space") && tool.partOn("duplicates") && tool.partOn("cleaner") && tool.partOn("uninstaller") && !tool.partOn("trashwatch"),
              "disk space: the Trash watcher is off by default, the other parts on")
        let s = tool.makeScanner()
        check(!s.allowRoot("/") && !s.allowRoot(NSHomeDirectory()) && s.allowRoot(tree.path), "disk space: the self-test scanner refuses / and the home folder")
        check((try? s.scan(["/"])) == nil && (try? s.scan([NSHomeDirectory()])) == nil, "disk space: scanning / or the home folder is refused in the self-test")
        check(!System.allowedScanRoot("/") && !System.allowedScanRoot(NSHomeDirectory()) && !System.allowedScanRoot("/Applications"),
              "disk space: collectors, cleaners and the uninstaller are refused outside the scratch folder")
        check(AppModel.notBackedUp.contains(AppModel.diskCacheFolder), "disk space: fingerprints are left out of backups")
        check(tool.settingEntries.count == 10, "disk space: its settings are searchable")
        check(tool.commands.contains { $0.id == "disk.dupes" } && tool.commands.contains { $0.id == "disk.map" }, "disk space: commands can take shortcuts")
        check(tool.busyDescription == nil, "disk space: nothing to wait for when idle")
        check(tool.settings.space.deleteMode == .filesAndFolders && tool.settings.space.alwaysConfirm && tool.settings.duplicates.removal == .trash,
              "disk space: deleting goes to the Trash and asks by default")

        // A scan of the generated tree.
        let doc = tool.openSpace([tree.path], newWindow: true)
        check(System.didRecord("window disk-space-"), "disk space: the map opens in its window")
        wait(20) { doc.phase == .done }
        guard let t = doc.tree else { check(false, "disk space: the scan finishes"); return }
        check(t.files[0] >= 900, "disk space: every file counted (\(t.files[0]))")
        check(t.unreadable.contains { $0.path.hasSuffix("/Locked") }, "disk space: unreadable folders are listed, not skipped silently")
        check(doc.message.contains("couldn't be read"), "disk space: the window says folders couldn't be read")
        if let loop = t.find(tree.path + "/Documents/loop") { check(t.childCount[Int(loop)] == 0 && t.flags(loop).contains(.symlink), "disk space: symbolic links are never followed") }
        else { check(false, "disk space: the symbolic link is listed") }
        check(!System.didRecord("admin"), "disk space: no admin prompt unless asked")
        let rows = doc.rows()
        check(rows.count >= 5 && rows.first?.kind == .item, "disk space: the tree shows rows")
        doc.expandAll(level: 2)
        check(doc.rows().count > rows.count, "disk space: expand to a level")
        if let st = doc.shown {
            let big = SpaceStats.largest(st, root: 0, measure: doc.measure, limit: 3)
            check(big.count == 3 && st.name(big[0]) == "holiday.mov", "disk space: largest files, biggest first")
            let found = SpaceOutline.findFolders(st, root: 0, named: "BUILD")
            check(found.count == 1, "disk space: find a folder by name, not case sensitive")
            if let f = found.first { doc.reveal(inTree: f); check(doc.selection == f && doc.rows().contains { $0.node == f }, "disk space: Show in Tree expands to the folder") }
            let csv = base.appendingPathComponent("types.csv")
            doc.exportTypes(to: csv)
            let lines = ((try? String(contentsOf: csv, encoding: .utf8)) ?? "").split(separator: "\n")
            check(lines.count >= 4 && lines.contains { $0.hasPrefix("jpg,") }, "disk space: file types export to CSV")
        }
        check(doc.hidden?.parts.contains { $0.kind == .snapshots } == true && doc.hidden?.parts.contains { $0.kind == .otherVolumes } == true,
              "disk space: hidden space explains snapshots and other volumes")

        // Filters change the view without rescanning.
        let before = doc.shown?.count ?? 0
        doc.filterID = "builtin.nohidden"
        check((doc.shown?.count ?? 0) < before && doc.shown?.find(tree.path + "/.hidden") == nil, "disk space: a filter hides items without rescanning")
        doc.filterID = nil

        // Refusals: home, a whole disk, other users.
        if let home = doc.shown { _ = home }
        check(SpaceSafety.refusal(path: NSHomeDirectory(), home: NSHomeDirectory()) != nil && SpaceSafety.refusal(path: "/", home: NSHomeDirectory()) != nil,
              "disk space: the home folder and whole disks can't be deleted")
        check(doc.refusal(0) != nil, "disk space: the scanned disk itself can't be deleted")

        // Trash with undo (the Trash is a scratch folder).
        guard let st = doc.shown, let mov = st.find(tree.path + "/Videos/holiday.mov") else { check(false, "disk space: finds the video"); return }
        let videosBefore = t.allocated[Int(t.find(tree.path + "/Videos")!)]
        System.resetRecorded()
        doc.remove([mov], permanently: false)
        check(System.didRecord("ask disk.trash") && System.didRecord("trash holiday.mov"), "disk space: asks, then moves to the Trash")
        check(!fm.fileExists(atPath: tree.path + "/Videos/holiday.mov") && doc.shown?.find(tree.path + "/Videos/holiday.mov") == nil, "disk space: the item is gone from disk and the tree")
        check(t.allocated[Int(t.find(tree.path + "/Videos")!)] < videosBefore, "disk space: folder sizes drop at once")
        check(doc.canUndo && doc.message.contains("Trash"), "disk space: Undo is offered")
        doc.undoLast()
        check(fm.fileExists(atPath: tree.path + "/Videos/holiday.mov"), "disk space: Undo puts it back")
        wait(10) { doc.phase == .done }

        // Delete immediately asks separately; Cancel leaves the file.
        System.stubAnswers["disk.delete-now"] = 1
        if let clip = doc.shown?.find(tree.path + "/Videos/clip.mp4") {
            check(doc.freedText([clip]).contains("hard-linked"), "disk space: a hard-linked file is said to free nothing")
            doc.remove([clip], permanently: true)
            check(System.didRecord("ask disk.delete-now") && fm.fileExists(atPath: tree.path + "/Videos/clip.mp4"), "disk space: deleting immediately asks and Cancel keeps the file")
        }
        System.stubAnswers["disk.delete-now"] = nil

        // The collector absorbs items inside a gathered folder.
        if let tr = doc.shown, let build = tr.find(tree.path + "/Code/build"), let obj = tr.find(tree.path + "/Code/build/obj-001.o") {
            doc.addToCollector([obj]); doc.addToCollector([build])
            check(doc.collector == [build], "disk space: a gathered folder absorbs items inside it")
            doc.collector = []
        }

        // Export, picture, save and open a saved scan.
        let csv = base.appendingPathComponent("export.csv"), png = base.appendingPathComponent("map.png"), saved = base.appendingPathComponent("scan.gwspace")
        doc.exportText(to: csv, options: SpaceExportOptions())
        doc.exportPicture(to: png, width: 640, height: 400)
        doc.save(to: saved)
        check(((try? String(contentsOf: csv, encoding: .utf8)) ?? "").contains("Documents"), "disk space: CSV export")
        check(NSImage(contentsOf: png)?.size.width == 640, "disk space: picture export")
        let other = SpaceDocument(tool: tool)
        other.load(saved)
        check(other.tree?.loadedFromFile == true && other.tree?.files[0] == doc.tree?.files[0], "disk space: a saved scan opens with the same totals")

        // Rescanning one folder updates its size.
        if let tr = doc.tree, let docs = tr.find(tree.path + "/Documents") {
            let old = tr.logical[Int(docs)]
            fm.createFile(atPath: tree.path + "/Documents/new.bin", contents: Data(repeating: 1, count: 50_000))
            doc.rescan(docs)
            wait(10) { doc.phase == .done && (doc.tree?.find(tree.path + "/Documents/new.bin") != nil) }
            if let d2 = doc.tree?.find(tree.path + "/Documents") { check((doc.tree?.logical[Int(d2)] ?? 0) >= old + 50_000, "disk space: rescanning a folder updates it") }
        }

        // Scan as administrator: only when asked; the prompt is a stub that records the command.
        System.stubAdminResult = .success("")
        tool.state.adminBannerShown = false
        tool.scanAsAdmin(doc)
        check(System.didRecord("ask disk.admin-scan") && System.recorded.contains { $0.hasPrefix("admin ") && $0.contains("--scan-as-root") },
              "disk space: Scan as Administrator explains, then relaunches the scanner with rights")

        // Two scans of one disk wait for each other.
        let jobs = DiskJobs()
        var order: [Int] = []
        var finish: [() -> Void] = []
        jobs.run(device: "1") { done in order.append(1); finish.append(done) }
        jobs.run(device: "1") { done in order.append(2); finish.append(done) }
        jobs.run(device: "2") { done in order.append(3); finish.append(done) }
        check(order == [1, 3] && jobs.waitingCount == 1, "disk space: a second scan of the same disk waits")
        finish[0]()
        check(order == [1, 3, 2], "disk space: and starts when the first ends")

        duplicateChecks(tool, base)
        cleanerChecks(tool, base)
        uninstallerChecks(model, tool, base)
        diskFixupChecks(model, tool, base, doc, tree)

        // Finder's right-click items.
        if let ft = model.module("filetools") as? FileToolsTool {
            if !ft.active { _ = model.setEnabled("filetools", true) }
            let spec = ft.finderSpec()
            check(["diskmap", "dupes", "uninstall"].allSatisfy { id in spec.commands.contains { $0.id == id && $0.placement != .hidden } },
                  "disk space: Finder items for the map, duplicates and the uninstaller")
            let n = tool.documents.count
            ft.perform(finder: FinderHandoff(action: "diskmap", target: tree.appendingPathComponent("Photos").path, paths: []))
            check(tool.documents.count == n + 1, "disk space: Show Disk Space from Finder opens a map of the folder")
            wait(10) { tool.documents.last?.phase == .done }
        }

        // The command line (read-only, refused outside the scratch folder).
        let cli = scratch("diskcli")
        defer { cli.cleanUp() }
        func run(_ a: [String]) -> CLIRunner.Outcome {
            guard let inv = try? CLIParser.parse(a + ["--domain", cli.suite]) else { return .init(output: "parse error", code: 2) }
            return CLIRunner.run(inv)
        }
        _ = run(["enable", "disk"])
        let out = base.appendingPathComponent("cli.csv")
        let r1 = run(["run", "disk", "scan", tree.appendingPathComponent("Documents").path, "--csv", out.path])
        check(r1.code == 0 && fm.fileExists(atPath: out.path), "disk space cli: scan writes a CSV")
        check(run(["run", "disk", "scan", "/"]).code == 1 && run(["run", "disk", "scan", NSHomeDirectory()]).code == 1, "disk space cli: / and the home folder are refused in the self-test")
        check(run(["run", "disk", "import", saved.path]).output.contains("files"), "disk space cli: import a saved scan")
        check(run(["run", "disk", "scan"]).code == 1, "disk space cli: scan without a folder says so")

        for d in tool.documents { d.stop() }
        System.stubDiskVolumes = []; System.stubSnapshots = []; System.stubContainerVolumes = []
    }

    // MARK: Duplicates

    static func duplicateChecks(_ tool: DiskTool, _ base: URL) {
        let fm = FileManager.default
        let d = base.appendingPathComponent("Dupes")
        func file(_ rel: String, _ bytes: Int, _ byte: UInt8) {
            let u = d.appendingPathComponent(rel)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: u.path, contents: Data(repeating: byte, count: bytes))
        }
        for i in 0..<12 { file("A/photo-\(i)a.jpg", 20_000 + i, UInt8(i)); file("B/photo-\(i)a copy.jpg", 20_000 + i, UInt8(i)) }
        file("Ref/keep.dat", 30_000, 200); file("A/keep-dupe.dat", 30_000, 200)
        file("A/unique.txt", 15_000, 99)
        let ses = tool.dupes
        tool.state.dupFolders = DupFolderList()
        ses.addFolder(d.appendingPathComponent("A").path)
        ses.addFolder(d.appendingPathComponent("B").path)
        ses.addFolder(d.path)
        check(ses.folders.roots == [d.path], "duplicates: adding a parent folder replaces the folders inside it")
        ses.setRole(.reference, for: d.appendingPathComponent("Ref").path)
        tool.update { $0.duplicates.options = DupOptions() }
        System.resetRecorded()
        ses.scan()
        wait(20) { !ses.busy }
        check(ses.results.groups.count == 13, "duplicates: finds every group (\(ses.results.groups.count))")
        let refGroup = ses.results.groups.first { g in g.members.contains { ses.results.files[$0].path.hasSuffix("Ref/keep.dat") } }
        check(refGroup.map { ses.results.files[$0.keep].isReference } == true, "duplicates: the Reference folder's copy is always kept")
        check(ses.results.groups.allSatisfy { g in !NameMatch.looksLikeCopy(ses.results.files[g.keep].name) || ses.results.files[g.keep].isReference },
              "duplicates: the default rule keeps the copy without “copy” in its name")
        check(System.didRecord("sound Glass"), "duplicates: a sound when done")
        ses.filter = "photo-1"
        let shown = ses.visible.rows.map(\.file)
        ses.markAll()
        check(!ses.results.marked.isEmpty && ses.results.marked.allSatisfy { shown.contains($0) }, "duplicates: Mark All acts on the rows shown only")
        ses.filter = ""
        ses.markNone(); ses.markAll()
        check(!ses.results.marked.contains { ses.results.files[$0].isReference }, "duplicates: Reference files are never marked")
        // One marked file vanishes before removal: it fails and stays listed.
        let marked = ses.results.marked.sorted()
        let gonePath = ses.results.files[marked[0]].path
        try? fm.removeItem(atPath: gonePath)
        ses.performMarked()
        check(System.didRecord("ask disk.dupes-act"), "duplicates: asks before removing")
        check(ses.results.problems.count == 1 && ses.results.files.contains { $0.path == gonePath }, "duplicates: a failed item stays listed with the reason")
        check(fm.fileExists(atPath: d.appendingPathComponent("A/photo-0a.jpg").path) && !fm.fileExists(atPath: d.appendingPathComponent("B/photo-3a copy.jpg").path),
              "duplicates: marked copies went to the Trash, kept ones stayed")
        ses.undo()
        check(fm.fileExists(atPath: d.appendingPathComponent("B/photo-3a copy.jpg").path), "duplicates: Undo puts them back")
        // Opening many asks first.
        ses.selection = Set(ses.results.files.indices.prefix(11))
        ses.openSelected()
        check(System.didRecord("ask disk.dupes-open-many"), "duplicates: opening more than 10 files asks")
        // Cancel asks.
        System.resetRecorded()
        ses.scan()
        ses.cancel()
        check(System.didRecord("ask disk.dupes-cancel") || !ses.busy, "duplicates: stopping asks first")
        wait(10) { !ses.busy }
        check(tool.dupes.results.encoded().count > 0, "duplicates: results can be saved")
    }

    // MARK: Cleaner

    static func cleanerChecks(_ tool: DiskTool, _ base: URL) {
        let fm = FileManager.default
        let home = base.appendingPathComponent("Home")
        func file(_ rel: String, _ bytes: Int) {
            let u = home.appendingPathComponent(rel)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: u.path, contents: Data(repeating: 1, count: bytes))
        }
        file("Library/Caches/com.example.Editor/cache.db", 40_000)
        file("Library/Caches/com.example.Browser/blob", 60_000)
        file("Library/Logs/Editor/old.log", 5_000)
        file("Downloads/setup.dmg", 2_000)
        let ses = tool.cleaner
        ses.roots = CleanerRoots(home: home.path, system: home.appendingPathComponent("System").path, tmp: home.appendingPathComponent("tmp").path)
        ses.scanJunk()
        wait(20) { !ses.busy }
        let caches = ses.junk.first { $0.category == .userCaches }
        check((caches?.items.count ?? 0) == 2, "cleaner: finds caches in the scratch home only")
        check(ses.junk.allSatisfy { r in r.items.allSatisfy { $0.path.hasPrefix(home.path) } }, "cleaner: never looks in the real home folder")
        System.resetRecorded()
        ses.clean()
        check(System.didRecord("ask disk.clean") && !fm.fileExists(atPath: home.appendingPathComponent("Library/Caches/com.example.Editor/cache.db").path) ,
              "cleaner: asks, then moves junk to the Trash")
        check(tool.state.lastCleanup != nil, "cleaner: remembers the clean-up")
        ses.scanDownloads()
        check(ses.downloads.count == 1, "cleaner: lists downloads by origin")
        ses.tasks = [.flushDNS]
        System.stubAdminResult = .success("")
        ses.runTasks()
        check(System.recorded.contains { $0.hasPrefix("admin ") && $0.contains("dscacheutil") }, "cleaner: upkeep runs after one password prompt")
        check(MaintenanceTask.all.first { $0.id == .permissions }?.command == nil, "cleaner: repairing permissions isn't offered")
    }

    // MARK: Uninstaller and the Trash watcher

    static func makeFakeApp(_ at: URL, id: String, name: String) {
        let fm = FileManager.default
        let contents = at.appendingPathComponent("Contents")
        try? fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleShortVersionString": "1.0", "CFBundlePackageType": "APPL", "CFBundleExecutable": name]
        if let d = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) { fm.createFile(atPath: contents.appendingPathComponent("Info.plist").path, contents: d) }
        fm.createFile(atPath: contents.appendingPathComponent("MacOS/\(name)").path, contents: Data(repeating: 0, count: 2000))
    }

    static func uninstallerChecks(_ model: AppModel, _ tool: DiskTool, _ base: URL) {
        let fm = FileManager.default
        let home = base.appendingPathComponent("AppHome")
        let apps = base.appendingPathComponent("Apps")
        let app = apps.appendingPathComponent("Sketcher.app")
        makeFakeApp(app, id: "com.example.Sketcher", name: "Sketcher")
        func file(_ rel: String, _ bytes: Int) {
            let u = home.appendingPathComponent(rel)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: u.path, contents: Data(repeating: 2, count: bytes))
        }
        file("Library/Application Support/com.example.Sketcher/data.db", 9_000)
        file("Library/Preferences/com.example.Sketcher.plist", 300)
        file("Library/Caches/com.example.Sketcher/c", 4_000)
        let agent: [String: Any] = ["Label": "com.example.Sketcher.helper", "Program": "/Applications/Sketcher.app/Contents/MacOS/helper"]
        let agentURL = home.appendingPathComponent("Library/LaunchAgents/com.example.Sketcher.helper.plist")
        try? fm.createDirectory(at: agentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0) { fm.createFile(atPath: agentURL.path, contents: d) }
        let ses = tool.uninstaller
        ses.roots = CleanerRoots(home: home.path, system: home.appendingPathComponent("System").path)
        System.resetRecorded()
        ses.add([app.path])
        check(ses.view == .review && ses.current?.bundleID == "com.example.Sketcher", "uninstaller: a dropped app opens its review")
        check(ses.leftovers.count >= 5, "uninstaller: finds support files, preferences, caches and its launch agent (\(ses.leftovers.count))")
        check(ses.leftovers.allSatisfy { $0.path.hasPrefix(home.path) || $0.path == app.path }, "uninstaller: looks only in the scratch home")
        System.stubRunningApps = ["com.example.Sketcher"]
        tool.update { $0.uninstaller.protectRunning = false }
        ses.remove()
        check(System.didRecord("ask disk.uninstall-quit") && System.didRecord("quit com.example.Sketcher"), "uninstaller: an open app is quit first (after asking)")
        check(System.didRecord("stop agent com.example.Sketcher.helper"), "uninstaller: background items are stopped before they go")
        check(!fm.fileExists(atPath: app.path) && !fm.fileExists(atPath: home.appendingPathComponent("Library/Preferences/com.example.Sketcher.plist").path),
              "uninstaller: the app and its files went to the Trash")
        System.stubRunningApps = []
        tool.update { $0.uninstaller.protectRunning = true }
        ses.undo()
        check(fm.fileExists(atPath: app.path), "uninstaller: Undo puts the app back")
        // Protection.
        let own = apps.appendingPathComponent("Toolbox.app")
        makeFakeApp(own, id: AppInfo.bundleID, name: "Toolbox")
        ses.view = .list
        ses.add([own.path])
        check(ses.view == .list && ses.message.contains(Protection.ourselves.title), "uninstaller: refuses to remove itself, and says why")
        ses.add([home.appendingPathComponent("Library/Preferences").path])
        check(!ses.message.isEmpty && ses.view == .list, "uninstaller: refuses things that aren't apps, and says why")

        // The Trash watcher: an app trashed by hand gets its leftovers offered; our own trashing doesn't.
        model.settings.enabled["disk/trashwatch"] = true
        tool.partsChanged()
        check(System.didRecord("watch trash"), "trash watcher: watches the Trash when switched on")
        let bin = tool.trashFolder
        try? fm.createDirectory(at: bin, withIntermediateDirectories: true)
        tool.syncTrashWatch()
        ses.view = .list
        try? fm.moveItem(at: app, to: bin.appendingPathComponent("Sketcher.app"))
        file("Library/Caches/com.example.Sketcher/again", 100)
        System.resetRecorded()
        tool.trashChanged()
        check(ses.view == .review && ses.alreadyTrashed && System.didRecord("notify"), "trash watcher: offers the leftovers of an app trashed in Finder")
        ses.view = .list
        let other = apps.appendingPathComponent("Other.app")
        makeFakeApp(other, id: "com.example.Other", name: "Other")
        file("Library/Caches/com.example.Other/c", 100)
        tool.ownTrashing.insert(other.path)
        _ = try? System.trashReturning(other)
        tool.trashChanged()
        check(ses.view == .list, "trash watcher: ignores apps this app trashed itself")
        model.settings.enabled["disk/trashwatch"] = false
        tool.partsChanged()
    }
}
