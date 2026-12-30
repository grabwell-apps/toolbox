import AppKit
import ToolboxCore

/// File Search checks. Only a small generated tree under the scratch folder is indexed (never the real disks,
/// the home folder or /): volumes are a stub, and the engine refuses roots outside the scratch folder.
extension SelfTest {
    /// About 1,500 small files in a few folders.
    static func makeSearchTree(_ tree: URL) {
        let fm = FileManager.default
        func file(_ rel: String, _ bytes: Int = 8) {
            let u = tree.appendingPathComponent(rel)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: u.path, contents: Data(repeating: 65, count: bytes))
        }
        for i in 1...200 { file(String(format: "Documents/report-%03d.txt", i), i) }
        for i in 1...100 { file(String(format: "Documents/notes-%03d.md", i)) }
        for i in 1...400 { file(String(format: "Photos/img-%04d.jpg", i), 16) }
        file("Photos/big-photo.jpg", 50_000)
        for i in 1...200 { file(String(format: "Music/song-%03d.mp3", i), 32) }
        for i in 1...300 { file(String(format: "Code/src/module-%03d.swift", i)) }
        for i in 1...280 { file(String(format: "Code/build/object-%03d.o", i)) }
        file("Deep/a/b/c/d/deep-file.txt")
        file("Work/alpha.txt", 100)
        file("Work/beta.txt", 100)
        file("Work/gamma.txt", 100)
        file("Work/Dest/alpha.txt", 10)
        try? fm.createDirectory(at: tree.appendingPathComponent("Work/Sub1"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: tree.appendingPathComponent("Work/Sub2"), withIntermediateDirectories: true)
    }

    static func searchToolChecks(_ model: AppModel, _ c: AppController, _ tool: SearchTool, _ sc: Scratch) {
        System.resetRecorded()
        let fm = FileManager.default
        let base = sc.root.appendingPathComponent("FileSearch")
        let tree = base.appendingPathComponent("Tree")
        let extra = base.appendingPathComponent("Extra")
        makeSearchTree(tree)
        try? fm.createDirectory(at: extra, withIntermediateDirectories: true)
        for i in 1...20 { fm.createFile(atPath: extra.appendingPathComponent("backup-\(i).zip").path, contents: Data("z".utf8)) }
        System.stubSearchVolumes = []

        check(ToolCatalog.tool("search")?.isBuilt == true, "file search: built")
        if !tool.active { check(model.setEnabled("search", true) == nil, "file search: switches on") }
        check(tool.active && tool.engine != nil, "file search: the index starts with the tool in the self-test")
        check(tool.engine?.allowRoot("/") == false && tool.engine?.allowRoot(NSHomeDirectory()) == false,
              "file search: the self-test never indexes / or the home folder")
        check(AppModel.notBackedUp.contains(AppModel.searchIndexFolder), "file search: the index is left out of backups")
        check(tool.settingEntries.count == 15 && tool.settingEntries.contains { $0.id == "search.volumes" }, "file search: its settings are searchable")
        check(tool.commands.contains { $0.id == "search.toggle" } && tool.commands.contains { $0.id == "search.filter.pic" },
              "file search: window and filter commands can take shortcuts")
        c.nav.open("search")
        let toolPage = c.nav.page
        c.nav.open("settings-search")
        check(toolPage == "search" && c.nav.page == "settings-search", "file search: its settings page and the settings search results are different pages")
        c.nav.open("home")
        check(tool.settings.historyOn == false && tool.settings.confirmPermanentDelete && tool.settings.openManyThreshold == 10,
              "file search: history off, delete asks and opening many asks by default")

        // Index the scratch tree.
        tool.updateIndex { $0.folders = [FolderSource(path: tree.path)] }
        let inIndex: (String) -> Bool = { p in tool.index.read { tool.index.find(p) } != nil }
        wait(30) { tool.status.phase == .ready && inIndex(tree.appendingPathComponent("Work/gamma.txt").path) }
        check(tool.status.items >= 1500 && tool.status.items < 2000, "file search: the scratch tree is indexed (\(tool.status.items) items)")
        let builtAt = tool.status.lastBuilt

        // A search with no window.
        let h = SearchController(tool: tool, state: SearchTabState(text: "", columns: ["name", "path", "size", "dm"], sort: SortSpec(column: "name", ascending: true)))
        tool.headless.append(h)
        func q(_ text: String, filter: String? = nil) -> [String] {
            h.state.text = text; h.state.filter = filter
            h.runNow()
            wait(10) { !h.running }
            return h.results.map(h.name)
        }
        check(q("report").count == 200, "file search: name search finds every match")
        check(q("report-00").count == 9, "file search: substring search")
        check(q("ext:jpg").count == 401, "file search: ext: function")
        check(q("report | song").count == 400, "file search: OR")
        check(q("report !report-1").count == 100, "file search: NOT")
        check(q("module-01*.swift").count == 10, "file search: wildcards")
        check(q("file: size:>10kb") == ["big-photo.jpg"], "file search: size comparison")
        check(q("", filter: "pic").count == 401, "file search: the Picture filter")
        check(q("", filter: "audio").count == 200, "file search: the Audio filter")
        check(q("deep-file").first == "deep-file.txt", "file search: items deep in the tree")
        check(q("folder:sub").count == 2, "file search: folder: function")
        _ = q("report")
        h.sort(by: "size")
        wait(10) { !h.running }
        check(h.results.first.map(h.name) == "report-200.txt", "file search: sizes sort largest first on the first click")
        h.sort(by: "size")
        wait(10) { !h.running }
        check(h.results.first.map(h.name) == "report-001.txt", "file search: a second click reverses the sort")
        h.state.sort = SortSpec(column: "name", ascending: true)
        if let docs = tool.index.read({ tool.index.find(tree.appendingPathComponent("Documents").path) }) {
            check(h.value("size", docs) != "", "file search: folders show their size")
        } else { check(false, "file search: the Documents folder is in the index") }
        h.folderScope = (tree.appendingPathComponent("Music").path, true)
        wait(10) { !h.running }
        let inMusic = q("0")
        check(!inMusic.isEmpty && inMusic.allSatisfy { $0.hasPrefix("song-") }, "file search: Search Here limits results to the folder")
        h.folderScope = nil
        wait(10) { !h.running }

        // Duplicates, unique and distinct by a column; substitution.
        let both = q("report | song").count
        h.grouping = ResultGrouping(mode: .duplicates, column: "ext")
        wait(10) { !h.running }
        let dupCount = q("report | song").count, groups = h.groupCount
        check(groups >= 1 && dupCount == both && h.groupStarts.count == groups - 1, "file search: duplicates by a column group the results (\(groups) groups)")
        h.grouping = ResultGrouping(mode: .duplicatesExceptFirst, column: "ext")
        check(q("report | song").count == both - groups, "file search: duplicates except the first leave one of each group out")
        h.grouping = ResultGrouping(mode: .distinct, column: "ext", pick: .largest)
        let distinct = q("report | song")
        check(distinct.count == groups && distinct.contains("report-200.txt"), "file search: distinct keeps one of each, the largest when asked")
        h.grouping = ResultGrouping(mode: .unique, column: "name")
        check(q("report | song").count == both, "file search: unique by name keeps names that appear once")
        h.grouping = nil
        wait(10) { !h.running }
        check(q("report-001 stem:=$stem:").count == 1 && q("report-001 stem:!=$stem:").isEmpty, "file search: $property: compares two properties of one file")
        check(q("report-00 name:$stem:.txt").count == 9 && q("report-00 nosubst name:$stem:.txt").isEmpty, "file search: substitution inside a value, off with nosubst")
        check(q("report-001 size:<=$size:").count == 1, "file search: substitution compares numbers")
        searchRoundAChecks(tool, h, tree, q: { q($0) })

        // Hidden results.
        let first = tree.appendingPathComponent("Documents/report-001.txt").path
        tool.omit([first], temporarily: true)
        check(q("report").count == 199, "file search: a hidden result leaves the list")
        tool.clearTemporaryOmissions()
        check(q("report").count == 200, "file search: results hidden until quit come back when cleared")
        tool.omit([first], temporarily: false)
        check(q("report").count == 199 && fm.fileExists(atPath: tool.omissionsURL.path), "file search: hidden results are saved")
        tool.setOmissions(Omissions())
        check(q("report").count == 200, "file search: the hidden list can be emptied")

        // History: off by default, then on.
        h.state.text = "report"
        h.settle(saveHistory: true)
        check(tool.history.entries.isEmpty, "file search: no search history unless switched on")
        tool.update { $0.historyOn = true }
        h.settle(saveHistory: true)
        check(tool.history.entries.first?.text == "report" && fm.fileExists(atPath: tool.historyURL.path), "file search: history keeps searches once on")
        tool.update { $0.historyOn = false }
        check(tool.history.entries.isEmpty && !fm.fileExists(atPath: tool.historyURL.path), "file search: switching history off forgets it")

        // Opening: run counts, and many at once asks first.
        _ = q("report")
        System.resetRecorded()
        let fifth = h.results[4]
        check(h.open([fifth]) && System.didRecord("open report-005.txt"), "file search: opening a result (recorded only)")
        check(tool.runHistory.records[h.url(fifth).path]?.count == 1, "file search: opening counts a run")
        check(h.mostRunRow() == 4, "file search: Return picks the item opened most")
        System.resetRecorded()
        System.stubAnswers["search.open.many"] = 1
        check(!h.open(Array(h.results.prefix(12))) && System.didRecord("ask search.open.many") && !System.didRecord("open "),
              "file search: opening more than ten asks first, and Cancel opens nothing")
        System.stubAnswers["search.open.many"] = 0
        check(h.open(Array(h.results.prefix(12))) && System.didRecord("open "), "file search: Open opens them all")
        check(h.open(Array(h.results.prefix(3))) && System.recorded.filter { $0.hasPrefix("ask search.open.many") }.count == 2,
              "file search: a few items open without asking")
        System.stubAnswers["search.open.many"] = nil
        tool.clearRunHistory()

        // Trash and undo.
        let work = tree.appendingPathComponent("Work")
        let alpha = work.appendingPathComponent("alpha.txt"), beta = work.appendingPathComponent("beta.txt")
        let gamma = work.appendingPathComponent("gamma.txt")
        System.resetRecorded()
        tool.trash([gamma])
        check(!fm.fileExists(atPath: gamma.path) && System.didRecord("trash gamma.txt") && tool.undoLog.done.last?.kind == .trash,
              "file search: Move to Trash (the scratch bin) is recorded for undo")
        tool.undo()
        check(fm.fileExists(atPath: gamma.path), "file search: undo puts the item back from the Trash")

        // Delete immediately: one question per case, and a setting to skip it.
        let sub1 = work.appendingPathComponent("Sub1"), sub2 = work.appendingPathComponent("Sub2")
        System.resetRecorded()
        System.stubAnswers["search.delete.file"] = 1
        tool.deleteNow([gamma])
        check(System.didRecord("ask search.delete.file") && fm.fileExists(atPath: gamma.path), "file search: deleting one file asks, Cancel keeps it")
        System.stubAnswers["search.delete.folder"] = 1
        tool.deleteNow([sub2])
        check(System.didRecord("ask search.delete.folder") && fm.fileExists(atPath: sub2.path), "file search: deleting a folder has its own question")
        System.stubAnswers["search.delete.many"] = 1
        tool.deleteNow([gamma, sub2])
        check(System.didRecord("ask search.delete.many") && fm.fileExists(atPath: gamma.path), "file search: deleting several items has its own question")
        System.stubAnswers["search.delete.file"] = 0
        tool.deleteNow([gamma])
        check(!fm.fileExists(atPath: gamma.path), "file search: Delete removes the item")
        fm.createFile(atPath: gamma.path, contents: Data(repeating: 65, count: 100))
        tool.update { $0.confirmPermanentDelete = false }
        System.resetRecorded()
        let doomed = work.appendingPathComponent("doomed.txt")
        fm.createFile(atPath: doomed.path, contents: Data("x".utf8))
        tool.deleteNow([doomed])
        check(!System.didRecord("ask search.delete") && !fm.fileExists(atPath: doomed.path), "file search: the setting skips the delete question")
        tool.update { $0.confirmPermanentDelete = true }
        for k in ["search.delete.file", "search.delete.folder", "search.delete.many"] { System.stubAnswers[k] = nil }

        // Rename in place.
        let renamed = work.appendingPathComponent("alpha renamed.txt")
        check(tool.rename(alpha, to: "alpha renamed.txt") == nil && fm.fileExists(atPath: renamed.path), "file search: rename in place")
        check(tool.rename(renamed, to: "beta.txt") != nil && fm.fileExists(atPath: renamed.path), "file search: a rename onto an existing name is refused")
        check(tool.rename(renamed, to: "a/b") != nil, "file search: a name with a slash is refused")
        tool.undo()
        check(fm.fileExists(atPath: alpha.path) && !fm.fileExists(atPath: renamed.path), "file search: undo renames back")

        // Copy into a folder with a clash: Keep Both, Replace (old one to the Trash), Skip.
        let dest = work.appendingPathComponent("Dest")
        System.resetRecorded()
        System.stubConflict = (0, false)
        tool.transfer([alpha], to: dest, move: false)
        check(System.didRecord("ask search.conflict") && fm.fileExists(atPath: dest.appendingPathComponent("alpha 2.txt").path), "file search: Keep Both adds a number")
        System.stubConflict = (1, false)
        tool.transfer([alpha], to: dest, move: false)
        let replacedSize = (try? dest.appendingPathComponent("alpha.txt").resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        check(replacedSize == 100 && System.recorded.contains("trash alpha.txt"), "file search: Replace puts the old item in the Trash")
        System.stubConflict = (2, false)
        let before = (try? fm.contentsOfDirectory(atPath: dest.path).count) ?? 0
        tool.transfer([alpha], to: dest, move: false)
        check(((try? fm.contentsOfDirectory(atPath: dest.path).count) ?? 0) == before, "file search: Skip leaves the folder alone")
        System.stubConflict = (0, false)
        tool.transfer([beta], to: sub1, move: true)
        check(fm.fileExists(atPath: sub1.appendingPathComponent("beta.txt").path) && !fm.fileExists(atPath: beta.path), "file search: move to a folder")
        tool.undo()
        check(fm.fileExists(atPath: beta.path), "file search: undo moves it back")

        // Paste into several selected folders asks first.
        wait(10) { inIndex(sub1.path) && inIndex(sub2.path) }
        System.copyFiles([alpha])
        let folders = [sub1.path, sub2.path].compactMap { p in tool.index.read { tool.index.find(p) } }
        System.resetRecorded()
        System.stubAnswers["search.paste.many"] = 1
        h.paste(into: folders)
        check(System.didRecord("ask search.paste.many") && !fm.fileExists(atPath: sub1.appendingPathComponent("alpha.txt").path),
              "file search: pasting into several folders asks first, Cancel pastes nothing")
        System.stubAnswers["search.paste.many"] = 0
        h.paste(into: folders)
        check(fm.fileExists(atPath: sub1.appendingPathComponent("alpha.txt").path) && fm.fileExists(atPath: sub2.appendingPathComponent("alpha.txt").path),
              "file search: Paste copies into each folder")
        System.stubAnswers["search.paste.many"] = nil

        // Alias and dates.
        tool.makeAliases([gamma])
        check(fm.fileExists(atPath: work.appendingPathComponent("gamma.txt alias").path), "file search: make alias")
        let modDate = { (try? fm.attributesOfItem(atPath: gamma.path))?[.modificationDate] as? Date }
        let oldDate = modDate()
        let y2001 = Date(timeIntervalSince1970: 978_307_200 + 86_400)
        tool.setDates([gamma], created: nil, modified: y2001, accessed: nil)
        let set = modDate()
        check(set.map { abs($0.timeIntervalSince(y2001)) < 2 } == true, "file search: set the modified date")
        tool.undo()
        let back = modDate()
        check(back != nil && oldDate != nil && abs(back!.timeIntervalSince(oldDate!)) < 2, "file search: undo restores the date")
        check(tool.undoLog.done.count + tool.undoLog.undone.count >= 6 && fm.fileExists(atPath: tool.undoURL.path), "file search: the undo history is kept")

        // Live updates from change events (FSEvents on the scratch tree).
        let live = tree.appendingPathComponent("Documents/live-added-file.txt")
        _ = q("live-added")
        fm.createFile(atPath: live.path, contents: Data("x".utf8))
        wait(15) { h.results.count == 1 }
        check(h.results.count == 1, "file search: a new file appears in open results")
        try? fm.removeItem(at: live)
        wait(15) { h.results.isEmpty }
        check(h.results.isEmpty, "file search: a deleted file leaves open results")
        wait(5) { tool.journal.entries.contains { $0.path.hasSuffix("live-added-file.txt") } }
        check(tool.journal.entries.contains { $0.path.hasSuffix("live-added-file.txt") }, "file search: the change journal lists what changed")

        // Paused updates are held, then applied.
        _ = try? tool.run("pause", arguments: [])
        wait(5) { tool.status.updatesPaused }
        let held = tree.appendingPathComponent("Documents/held-file.txt")
        fm.createFile(atPath: held.path, contents: Data("x".utf8))
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        check(tool.status.updatesPaused && !inIndex(held.path), "file search: paused updates wait")
        _ = try? tool.run("resume", arguments: [])
        wait(10) { inIndex(held.path) }
        check(inIndex(held.path), "file search: resuming applies the held changes")

        // Command-line actions inside the app.
        check((try? tool.run("find", arguments: ["report", "--count"]))?.trimmingCharacters(in: .whitespacesAndNewlines) == "200", "file search cli: find --count")
        check((try? tool.run("status", arguments: []))?.isEmpty == false, "file search cli: status")
        check((try? tool.run("nonsense", arguments: [])) == nil, "file search cli: an unknown action fails with a reason")
        let listURL = base.appendingPathComponent("photos.efu")
        let made = SearchLocalCLI.run("filelist", [tree.appendingPathComponent("Photos").path, "--out", listURL.path], domain: sc.suite)
        check(made?.code == 0 && fm.fileExists(atPath: listURL.path), "file search cli: filelist writes a file list without the app")
        let found = SearchLocalCLI.run("find", ["img-000", "--count", "--list", listURL.path], domain: sc.suite)
        check(found?.output.trimmingCharacters(in: .whitespacesAndNewlines) == "9", "file search cli: find in a file list without the app")

        // Search windows (off screen).
        System.resetRecorded()
        let w = tool.newWindow(SearchTabState(text: "report", columns: ["name", "path", "size", "dm"], sort: SortSpec(column: "name", ascending: true)))
        wait(10) { !w.controller.running && w.controller.results.count == 200 }
        check(System.didRecord("window search") && tool.visibleWindowCount == 1, "file search: a search window opens (recorded only)")
        check(w.statusText.contains("200"), "file search: the status bar counts results")
        check(w.table.numberOfRows == 200, "file search: the results list shows the results")
        w.controller.state.match.matchCase = true
        w.updateStatus()
        check(w.optionStack.arrangedSubviews.count == 1, "file search: options in use show in the status bar")
        (w.optionStack.arrangedSubviews.first as? OptionButton)?.turnOff()
        check(!w.controller.state.match.matchCase, "file search: double-clicking an option turns it off")
        let gItem = w.groupingItem(column: "size")
        check(gItem.submenu?.items.map(\.title).contains(L("Duplicates Except the First")) == true, "file search: the header menu offers duplicates by a column")
        w.controller.grouping = ResultGrouping(mode: .distinct, column: "ext")
        wait(10) { !w.controller.running }
        w.updateStatus()
        let gButton = w.optionStack.arrangedSubviews.compactMap { $0 as? OptionButton }.first { $0.title.contains(L("Distinct (One of Each)")) }
        check(gButton != nil, "file search: the status bar shows the duplicates mode")
        gButton?.turnOff()
        wait(10) { !w.controller.running }
        check(w.controller.grouping == nil && w.controller.results.count == 200, "file search: clicking the mode shows all results again")
        w.controller.settle(saveHistory: false)
        w.controller.setText("song")
        wait(10) { !w.controller.running }
        w.controller.settle(saveHistory: false)
        w.goBack()
        wait(10) { !w.controller.running }
        check(w.controller.state.text == "report", "file search: Back returns to the previous search")
        w.goForward()
        check(w.controller.state.text == "song", "file search: Forward goes again")
        w.apply(SearchTabState(text: "report", columns: ["name", "path", "size", "dm"], sort: SortSpec(column: "name", ascending: true)))
        wait(10) { !w.controller.running }
        w.reload()
        w.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        w.selectionChanged()
        let menu = NSMenu()
        w.fillContextMenu(menu)
        let menuTitles = menu.items.map(\.title)
        check(menuTitles.contains(L("Move to Trash")) && menuTitles.contains(L("Rename")) && menuTitles.contains(L("Show in Finder")),
              "file search: the right-click menu offers the file actions")
        check(w.statusText.components(separatedBy: " · ").count >= 3, "file search: the status bar describes the selection (\(w.statusText))")
        w.setView(.medium)
        check(w.controller.state.view == .medium, "file search: thumbnail view")
        w.setView(.details)
        tool.opened(w.controller.url(w.controller.results[7]).path)
        w.returnInSearchBox()
        check(w.table.selectedRow == 7, "file search: Return selects the item opened most")
        tool.clearRunHistory()
        let exportURL = base.appendingPathComponent("export.efu")
        System.stubSaveURL = exportURL
        w.exportResults()
        check((try? FileList.read(exportURL).count) == 200, "file search: results export to a file list")
        System.stubSaveURL = nil
        w.selectFiles(folders: false)
        check(w.table.selectedRowIndexes.count == 200, "file search: select all files")
        w.invertSelection()
        check(w.table.selectedRowIndexes.isEmpty, "file search: invert selection")

        // A file list in its own window.
        let before2 = tool.windows.count
        tool.openFileList(listURL)
        let lw = tool.windows.last
        wait(10) { lw?.controller.running == false }
        check(tool.windows.count == before2 + 1 && lw?.controller.isFileList == true && (lw?.controller.results.count ?? 0) >= 401,
              "file search: a file list opens in its own window")

        // Finder's Search Here.
        if let ft = model.module("filetools") as? FileToolsTool {
            ft.perform(finder: FinderHandoff(action: "searchhere", target: tree.appendingPathComponent("Code").path, paths: []))
            let fw = tool.windows.last
            check(tool.windows.count == before2 + 2 && fw?.controller.folderScope?.path.hasSuffix("Code") == true, "file search: Finder's Search Here opens a window for that folder")
        }
        _ = try? tool.run("open", arguments: ["arg00=notes", "--new-window"])
        check(tool.windows.last?.controller.state.text == "notes", "file search: open from the command line or a link")
        let n = tool.windows.count
        tool.perform("search.toggle")
        check(tool.windows.count == n - 1, "file search: the toggle command hides the window")
        tool.perform("search.new")
        check(tool.windows.count == n, "file search: the new-window command")
        for x in tool.windows { x.closeQuietly(); tool.windowClosed(x) }
        check(tool.windows.isEmpty && tool.session.closed.count >= 1, "file search: closed tabs can be reopened")

        // Filters and bookmarks changed outside the app.
        var outside = tool.library
        outside.filters.append(SearchFilter(id: "selftest", name: "Self-test", search: "ext:md"))
        try? outside.encoded().write(to: tool.libraryURL, options: .atomic)
        System.resetRecorded()
        System.stubAnswers["search.library.reload"] = 1
        tool.checkLibraryFile()
        check(System.didRecord("ask search.library.reload") && tool.library.filter("selftest") == nil
              && (try? SearchLibrary.decode(Data(contentsOf: tool.libraryURL)))?.filter("selftest") == nil,
              "file search: a library changed outside asks, Keep Mine writes ours back")
        try? outside.encoded().write(to: tool.libraryURL, options: .atomic)
        System.stubAnswers["search.library.reload"] = 0
        tool.checkLibraryFile()
        check(tool.library.filter("selftest") != nil, "file search: Reload uses the changed library")
        try? Data("{broken".utf8).write(to: tool.libraryURL)
        System.stubAnswers["search.library.damaged"] = 0
        tool.checkLibraryFile()
        check(System.didRecord("ask search.library.damaged") && (try? SearchLibrary.decode(Data(contentsOf: tool.libraryURL))) != nil,
              "file search: a damaged library file is reported and can be written again")
        for k in ["search.library.reload", "search.library.damaged"] { System.stubAnswers[k] = nil }

        // A second folder joins without rebuilding.
        tool.updateIndex { $0.folders.append(FolderSource(path: extra.path)) }
        wait(15) { inIndex(extra.appendingPathComponent("backup-3.zip").path) }
        wait(5) { tool.status.message.contains("without rebuilding") }
        check(inIndex(extra.appendingPathComponent("backup-3.zip").path) && tool.status.lastBuilt == builtAt
              && inIndex(tree.appendingPathComponent("Work/gamma.txt").path),
              "file search: a new folder is added without rebuilding the index")

        // Off and on again: changes made meanwhile are caught up from the saved index.
        check(model.setEnabled("search", false) == nil && !tool.active && fm.fileExists(atPath: tool.indexURL.path), "file search: switching off saves the index")
        let caught = tree.appendingPathComponent("Documents/caught-up-file.txt")
        fm.createFile(atPath: caught.path, contents: Data("x".utf8))
        try? fm.removeItem(at: tree.appendingPathComponent("Documents/notes-001.md"))
        check(model.setEnabled("search", true) == nil && tool.active, "file search: switches on again")
        wait(20) { tool.status.phase == .ready && inIndex(caught.path) }
        check(inIndex(caught.path) && !inIndex(tree.appendingPathComponent("Documents/notes-001.md").path), "file search: changes made while off are caught up")
        check(tool.status.lastBuilt == nil || tool.status.lastBuilt == builtAt, "file search: catching up doesn't rebuild")

        // A damaged index is built again, never a stop.
        _ = model.setEnabled("search", false)
        try? Data("not an index".utf8).write(to: tool.indexURL)
        try? fm.removeItem(at: FileIndex.backupURL(for: tool.indexURL))
        _ = model.setEnabled("search", true)
        wait(30) { tool.status.phase == .ready && inIndex(caught.path) }
        check(tool.active && inIndex(caught.path) && tool.status.rebuildReason.contains("damaged"), "file search: a damaged index is rebuilt automatically (\(tool.status.phase), \(tool.status.rebuildReason), \(tool.status.message))")

        // BUG 12: an index no window uses is saved and released, then loaded again (caught up) for the next search.
        for w in tool.windows { w.closeQuietly() }
        tool.windows = []
        tool.headless = []
        wait(10) { tool.status.phase == .ready && (tool.engine?.isIdle ?? false) }
        weak var heldIndex = tool.engine?.index
        tool.update { $0.keepIndexLoaded = true }
        SearchTool.releaseDelayForTest = 0
        tool.scheduleRelease()
        check(tool.engine != nil, "file search: an index kept in memory is not released")
        tool.update { $0.keepIndexLoaded = false }
        tool.headless = [h]
        tool.releaseIfUnused()
        check(tool.engine != nil, "file search: an index a search still uses is not released")
        tool.headless = []
        tool.scheduleRelease()
        h.indexReplaced()
        check(tool.engine == nil && tool.status.phase == .unloaded && fm.fileExists(atPath: tool.indexURL.path),
              "file search: with no search window left, the index is saved and released (\(tool.status.line))")
        check(heldIndex == nil, "file search: the released index's memory is freed")
        check(!IdleWork.shared.names.contains("search.index"), "file search: nothing follows the disk while the index is released")
        let afterRelease = tree.appendingPathComponent("Documents/after-release.txt")
        fm.createFile(atPath: afterRelease.path, contents: Data("x".utf8))
        let oneOff = try? SearchCLI.find(SearchCLI.parseFind(["after-release"], saved: tool.settings), index: tool.indexForReading()!, settings: tool.settings,
                                        library: tool.library, runHistory: tool.runHistory, omissions: tool.omissions)
        check(tool.engine == nil && oneOff != nil, "file search: a one-off read uses the saved index without loading it for good")
        tool.loadedEngine()
        wait(20) { tool.status.phase == .ready && inIndex(afterRelease.path) }
        check(inIndex(afterRelease.path) && inIndex(caught.path), "file search: loaded again, it catches up on changes made while released")
        SearchTool.releaseDelayForTest = nil

        // Clean up: stop watching before the scratch folder goes.
        _ = model.setEnabled("search", false)
        System.stubConflict = (0, false)
        try? fm.removeItem(at: base)
    }
}
