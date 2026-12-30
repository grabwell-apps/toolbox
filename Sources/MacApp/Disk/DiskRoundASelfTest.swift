import AppKit
import ToolboxCore

/// Checks for round A's disk additions. Scans, renames, tags, aliases, Trash bins and installers stay inside the
/// scratch folder; Quick Look, compressing, full screen and custom commands are only recorded; disks, signatures and
/// installed apps come from stubs.
extension SelfTest {
    static func diskRoundAChecks(_ tool: DiskTool, _ base: URL, _ doc: SpaceDocument, _ tree: URL) {
        let fm = FileManager.default
        wait(10) { doc.phase == .done }
        guard let t = doc.shown, let photos = t.find(tree.path + "/Photos"), let year = t.find(tree.path + "/Photos/2026"),
              let note = t.find(tree.path + "/Documents/doc-010.txt") else { check(false, "disk round A: the scan is there"); return }

        // Back, forward, enclosing folder and back to the child.
        doc.focus = 0; doc.history.reset()
        doc.zoom(into: photos)
        doc.zoom(into: year)
        doc.goBack()
        check(doc.focus == photos && doc.history.canGoForward, "disk space: Back returns to the folder shown before")
        doc.goForward()
        check(doc.focus == year, "disk space: Forward goes on again")
        doc.focus = 0
        doc.select(year)
        doc.selectParent()
        check(doc.selection == photos, "disk space: Select Enclosing Folder")
        doc.selectChild()
        check(doc.selection == year, "disk space: Select Previous Child comes back to where it was")

        // Finder-like commands (Quick Look and Compress recorded; alias and tags in the scratch folder).
        System.resetRecorded()
        doc.quickLook([note])
        check(System.didRecord("quick look 1"), "disk space: Quick Look shows the item (recorded)")
        doc.compress([note])
        check(System.didRecord("compress 1"), "disk space: Compress makes a zip next to the item (recorded)")
        wait(10) { doc.phase == .done }
        if let st = doc.shown, let n = st.find(tree.path + "/Documents/doc-010.txt") {
            doc.makeAlias(n)
            check(fm.fileExists(atPath: tree.path + "/Documents/doc-010.txt " + L("alias")), "disk space: Make Alias makes a Finder alias next to it")
            wait(10) { doc.phase == .done }
        }
        if let st = doc.shown, let n = st.find(tree.path + "/Documents/doc-011.txt") {
            System.stubAnswers["disk.tags"] = 7
            doc.editTags(n)
            System.stubAnswers["disk.tags"] = nil
            check(System.tags(URL(fileURLWithPath: tree.path + "/Documents/doc-011.txt")) == ["7"], "disk space: Tags sets Finder tags")
        }
        System.toggleFullScreen(nil)
        check(System.didRecord("full screen"), "disk space: Enter Full Screen (recorded)")

        // Collect all, and the quit warning while items wait in the collector.
        if let st = doc.shown, let docs = st.find(tree.path + "/Documents") {
            doc.focus = docs
            doc.collectAll()
            check(doc.collector.count >= 290, "disk space: Collect All gathers the folder's items")
            check(tool.busyDescription?.contains(L("collector")) == true, "disk space: quitting with collected items asks first")
            doc.collector = []
            doc.focus = 0
        }
        check(tool.busyDescription == nil, "disk space: nothing to wait for once the collector is empty")

        // The scope bar, the finished message, tooltips and the map's arrow keys.
        check(doc.scopeProblem == nil, "disk space: no scope warning while the scanned folder is there")
        check(SpaceScope.problem(roots: [tree.path + "-gone"], shown: nil) { fm.fileExists(atPath: $0) } != nil, "disk space: a vanished disk or folder is reported")
        if let st = doc.shown {
            check(SpaceTooltip.text(st, photos, mode: .preview, measure: .allocated, style: .decimal)?.contains("2026") == true, "disk space: preview tooltips list the folder's contents")
            check(SpaceTooltip.text(st, photos, mode: .cutOff, measure: .allocated, style: .decimal) == nil, "disk space: short names get no cut-off tooltip")
            let tiles = MapLayout.treemap(st, root: 0, bounds: CGRect(x: 0, y: 0, width: 800, height: 600), options: MapOptions()).tiles
            let leaf = tiles.first { !$0.isFrame }?.node ?? 0
            let moves = [MapNeighbour.Direction.left, .right, .up, .down].compactMap { MapNeighbour.next(from: leaf, in: tiles, direction: $0) }
            check(!moves.isEmpty && !moves.contains(leaf), "disk space: arrow keys move to a neighbouring tile")
            check(!doc.dates(note).isEmpty, "disk space: the info panel shows the selected item's dates")
            check(SpaceColumns.value(.percentOfScan, tree: st, node: 0, measure: .allocated, style: .decimal) == "100.0 %", "disk space: a % of Scan column")
        }

        // Quick duplicates in the tree and a filter that skips folders while scanning.
        let qd = base.appendingPathComponent("Quick")
        for rel in ["A/same.bin", "B/same.bin", "A/other.bin", ".git/objects/pack.bin"] {
            let u = qd.appendingPathComponent(rel)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: u.path, contents: Data(repeating: 1, count: rel.contains("other") ? 900 : 2000))
        }
        let q = tool.openSpace(newWindow: true)
        q.filterID = "builtin.novcs"
        q.scan([qd.path])
        wait(10) { q.phase == .done }
        if let qt = q.shown, let a = qt.find(qd.path + "/A/same.bin") {
            check(qt.find(qd.path + "/.git") == nil && q.tree?.find(qd.path + "/.git") == nil, "disk space: a filter's folder rules skip those folders while scanning")
            check(q.message.hasPrefix(String(ScanTimeText.finished(1, cancelled: false).prefix(13))), "disk space: the end of a scan says how long it took")
            tool.update { $0.space.quickDuplicates = .nameSize }
            check(q.quickDups.copies(a) == 2 && q.quickDups.others(a).count == 1, "disk space: quick duplicates find the same name and size")
            tool.update { $0.space.quickDupesOnly = true }
            q.expandAll(level: 3)
            let names = Set(q.rows().map { qt.name($0.node) })
            check(names.contains("same.bin") && !names.contains("other.bin"), "disk space: Only Files with Copies hides the rest")
            tool.update { $0.space.quickDupesOnly = false; $0.space.quickDuplicates = .off }
        } else { check(false, "disk space: the quick duplicate scan finished") }
        tool.closed(q)

        // The filter editor: new, edit, save, remove; a shipped filter edited then restored.
        System.resetRecorded()
        tool.openFilterEditor()
        check(System.didRecord("window disk-filters"), "disk space: Edit Filters opens the filter window")
        let ed = tool.filterEditor
        let before = tool.settings.space.filters.all.count
        ed.newFilter()
        check(tool.settings.space.filters.all.count == before + 1 && ed.draft != nil, "filter editor: New adds a filter")
        ed.addRule()
        ed.draft?.rules[1] = SpaceRule(what: .size, test: .largerThan, value: "huge")
        ed.save()
        check(ed.message.contains(SpaceRule.What.size.title), "filter editor: a broken rule isn't saved and says why")
        ed.draft?.rules[1].value = "5 MB"
        ed.draft?.name = "Big things"
        ed.save()
        check(tool.settings.space.filters.all.contains { $0.name == "Big things" && $0.rules.count == 2 }, "filter editor: Save keeps the rules")
        System.stubAnswers["disk.filter-remove"] = 0
        ed.remove()
        check(tool.settings.space.filters.all.count == before, "filter editor: Remove deletes a user filter")
        ed.choose(SpaceFilter.noCloudID)
        ed.draft?.name = "Cloud off"
        ed.save()
        check(tool.settings.space.filters.isEdited(SpaceFilter.noCloudID), "filter editor: a shipped filter can be edited")
        ed.remove()
        check(!tool.settings.space.filters.isEdited(SpaceFilter.noCloudID) && ed.draft?.name != "Cloud off", "filter editor: removing an edited shipped filter restores it")
        System.stubAnswers["disk.filter-remove"] = nil

        dupRoundAChecks(tool, base)
        cleanerRoundAChecks(tool, tree)
    }

    static func dupRoundAChecks(_ tool: DiskTool, _ base: URL) {
        let fm = FileManager.default
        let d = base.appendingPathComponent("DupRoundA")
        func make(_ rel: String, _ n: Int, _ byte: UInt8) {
            let u = d.appendingPathComponent(rel)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: u.path, contents: Data(repeating: byte, count: n))
        }
        make("A/a.txt", 15_000, 1); make("B/a.txt", 15_000, 1); make("C/a.txt", 15_000, 1)
        make("A/b.txt", 16_000, 2); make("B/c.txt", 16_000, 2)
        let ses = tool.dupes
        tool.state.dupFolders = DupFolderList()
        for f in ["A", "B", "C"] { ses.addFolder(d.appendingPathComponent(f).path) }
        func search() { ses.scan(); wait(20) { !ses.busy } }
        search()
        check(ses.results.groups.count == 2, "duplicates: two groups before search terms")
        ses.update { $0.options.minCopies = 3 }
        search()
        check(ses.results.groups.count == 1 && ses.results.groups[0].members.count == 3, "duplicates: At least 3 copies drops pairs")
        ses.update { $0.options.minCopies = 2; $0.options.alsoSame = [.name] }
        search()
        check(ses.results.groups.count == 1 && ses.results.files[ses.results.groups[0].keep].name == "a.txt", "duplicates: copies must also share the name")
        ses.update { $0.options.alsoSame = []; $0.options.maxCopies = 2 }
        search()
        check(ses.results.groups.count == 1 && ses.results.groups[0].members.count == 2, "duplicates: At most 2 copies")
        ses.update { $0.options.maxCopies = 0 }
        search()
        ses.sort(.count)
        check(ses.results.groups.first?.members.count == 3, "duplicates: groups sort by number of copies")
        ses.collapseAll()
        check(ses.visible.rows.allSatisfy(\.isKept), "duplicates: Collapse All Groups shows only the kept copies")
        ses.expandAll()
        check(ses.visible.rows.count == 5, "duplicates: Expand All Groups")
        ses.dupesOnly = true
        check(ses.visible.rows.count == 3 && !ses.visible.rows.contains(where: \.isKept), "duplicates: Duplicates Only hides the kept copies")
        ses.dupesOnly = false

        // Columns, rename and the custom command.
        ses.toggleColumn(.count)
        check(ses.extraColumns.contains(.count), "duplicates: columns can be added")
        ses.resetColumns()
        check(!ses.extraColumns.contains(.count), "duplicates: Reset Columns")
        guard let g = ses.results.groups.first, let dupe = g.dupes.first else { check(false, "duplicates: a group to work on"); return }
        ses.selection = [dupe]
        let oldPath = ses.results.files[dupe].path
        System.stubAnswers["disk.dupes-rename"] = 9
        ses.renameSelected()
        System.stubAnswers["disk.dupes-rename"] = nil
        check(!fm.fileExists(atPath: oldPath) && ses.results.files[dupe].name == "9", "duplicates: Rename")
        System.resetRecorded()
        ses.runCustomCommand()
        check(ses.message.contains("%d"), "duplicates: the custom command asks to be set first")
        ses.update { $0.customCommand = "echo %d %k" }
        ses.runCustomCommand()
        check(System.didRecord("custom command: echo '"), "duplicates: Run Custom Command passes the duplicate and the kept copy (recorded)")
        ses.update { $0.customCommand = "" }

        // Removing, the review list and Put Back.
        let gone = ses.results.files[dupe].path
        ses.results.marked = [dupe]
        System.stubAnswers["disk.dupes-act"] = 0
        _ = ses.performMarked()
        System.stubAnswers["disk.dupes-act"] = nil
        check(ses.message.contains(L("Clean-up complete:")) && !fm.fileExists(atPath: gone), "duplicates: Clean-up complete says what was removed")
        let entry = tool.state.removed.entries.last { $0.original == gone }
        check(entry?.canPutBack == true, "duplicates: the removal is listed for Put Back")
        if let entry { ses.putBack([entry], confirmed: true) }
        check(fm.fileExists(atPath: gone) && !tool.state.removed.entries.contains { $0.original == gone }, "duplicates: Put Back moves the file back")

        // The fingerprint cache.
        fm.createFile(atPath: tool.hashCacheURL.path, contents: Data("{}".utf8))
        System.stubAnswers["disk.dupes-clear-cache"] = 0
        ses.clearCache()
        check(fm.fileExists(atPath: tool.hashCacheURL.path), "duplicates: Clear Cache with No keeps it")
        System.stubAnswers["disk.dupes-clear-cache"] = 1
        ses.clearCache()
        check(!fm.fileExists(atPath: tool.hashCacheURL.path) && ses.message == L("Cache cleared."), "duplicates: Clear Cache empties it")
        System.stubAnswers["disk.dupes-clear-cache"] = nil
        ses.results = DupResults()
        ses.sort(.size)
    }

    static func cleanerRoundAChecks(_ tool: DiskTool, _ tree: URL) {
        let fm = FileManager.default
        let home = tool.cleaner.roots.home
        let homeTrash = home + "/.Trash/old.txt"
        let diskTrash = tree.path + "/.Trashes/\(getuid())/older.txt"
        for p in [homeTrash, diskTrash] {
            try? fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: p, contents: Data(repeating: 3, count: 4000))
        }
        check(tool.cleaner.trashBins.contains(home + "/.Trash") && tool.cleaner.trashBins.contains(tree.path + "/.Trashes/\(getuid())"), "cleaner: every disk's Trash bin is listed")
        System.stubAnswers["disk.empty-all-trash"] = 1
        tool.cleaner.emptyAllTrash()
        check(fm.fileExists(atPath: homeTrash), "cleaner: Empty All Trash Bins asks; Cancel empties nothing")
        System.stubAnswers["disk.empty-all-trash"] = 0
        tool.cleaner.emptyAllTrash()
        check(!fm.fileExists(atPath: homeTrash) && !fm.fileExists(atPath: diskTrash) && tool.cleaner.message.contains("2"), "cleaner: Empty All Trash Bins empties every bin")
        System.stubAnswers["disk.empty-all-trash"] = nil
        try? fm.removeItem(atPath: tree.path + "/.Trashes")

        // Installers lying around, and signatures in the app list.
        let ses = tool.uninstaller
        let pkg = ses.roots.home + "/Downloads/setup.pkg"
        try? fm.createDirectory(atPath: (pkg as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: pkg, contents: Data(repeating: 4, count: 3000))
        ses.findInstallers()
        wait(10) { ses.showInstallers }
        check(ses.installers.contains { $0.path == pkg }, "uninstaller: finds installers and disk images in Downloads")
        ses.trashInstallers([pkg])
        check(!fm.fileExists(atPath: pkg) && !ses.installers.contains { $0.path == pkg }, "uninstaller: moves installers to the Trash")
        ses.showInstallers = false

        // Widgets inside apps, unsigned apps, and the list's groups.
        let app = tree.deletingLastPathComponent().appendingPathComponent("AppsA/Clock.app")
        makeFakeApp(app, id: "com.example.Clock", name: "Clock")
        let appex = app.appendingPathComponent("Contents/PlugIns/ClockWidget.appex/Contents")
        try? fm.createDirectory(at: appex, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleName": "Clock Widget", "NSExtension": ["NSExtensionPointIdentifier": WidgetFinder.widgetPoint]]
        if let d = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0) { fm.createFile(atPath: appex.appendingPathComponent("Info.plist").path, contents: d) }
        if case .success(let item) = RemovableItem.read(app.path) { System.stubInstalledApps = [item] }
        System.stubSigners[app.path] = SignInfo(kind: .unsigned)
        ses.loadList()
        wait(10) { !ses.loading && !ses.items.isEmpty }
        let widget = ses.items.first { $0.kind == .widget }
        check(widget?.name == "Clock Widget" && widget?.appPath == app.path, "uninstaller: widgets inside apps are listed under Widgets")
        check(ses.items.first { $0.kind == .app }?.suspicious == true, "uninstaller: unsigned apps are flagged")
        ses.filter = .suspicious; ses.group = 0
        check(ses.shown.map(\.name) == ["Clock"], "uninstaller: the Unsigned filter")
        ses.group = 1; ses.filter = .all
        check(ses.shown.count == 1 && ses.shown[0].kind == .widget, "uninstaller: the Widgets group")
        ses.group = 0
        System.stubInstalledApps = []; System.stubSigners[app.path] = nil
    }
}
