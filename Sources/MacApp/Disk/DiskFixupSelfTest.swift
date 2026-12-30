import AppKit
import ToolboxCore

/// Checks for the fix-up round's Disk Space additions. Everything stays in the scratch folder: the clipboard is the
/// private pasteboard, printing, the privacy reset and dragging are only recorded, the watcher gets no change events.
extension SelfTest {
    static func diskFixupChecks(_ model: AppModel, _ tool: DiskTool, _ base: URL, _ doc: SpaceDocument, _ tree: URL) {
        let fm = FileManager.default
        wait(10) { doc.phase == .done }
        guard let t = doc.shown, let docs = t.find(tree.path + "/Documents") else { check(false, "disk fix-up: the scan is there"); return }

        // Columns.
        tool.update { $0.space.columns = [.files, .owner, .permissions] }
        check(SpaceColumns.value(.files, tree: t, node: docs, measure: doc.measure, style: .decimal) == "\(t.files[Int(docs)])", "disk space: a Files column")
        check(FileStat.read(t.path(docs))?.permissions.hasPrefix("d") == true, "disk space: owner and permission columns read the item itself")
        tool.update { $0.space.columns = [] }

        // PDF report and printing.
        let pdf = base.appendingPathComponent("report.pdf")
        doc.expandAll(level: 2)
        doc.saveReport(to: pdf)
        let pdfData = (try? Data(contentsOf: pdf)) ?? Data()
        check(SpaceReport.pageCount(pdfData) >= 1, "disk space: Save PDF Report writes a PDF of the visible rows")
        System.resetRecorded()
        doc.printReport()
        check(System.didRecord("print "), "disk space: Print hands the report to the print panel (recorded)")

        // Masks.
        doc.maskID = "builtin.nohidden"
        let hiddenFile = doc.shown?.find(tree.path + "/.hidden/secret.txt")
        check(hiddenFile.map { doc.maskTest?($0) == true } == true, "disk space: a mask hides what its filter leaves out")
        if let st = doc.shown, let h = hiddenFile {
            let tiles = MapLayout.treemap(st, root: 0, bounds: CGRect(x: 0, y: 0, width: 800, height: 600), options: MapOptions(), masked: doc.maskTest).tiles
            check(!tiles.contains { $0.node == h }, "disk space: masked files keep their space but aren't drawn")
        }
        doc.useMaskAsFilter()
        check(doc.maskID == nil && doc.filterID == "builtin.nohidden" && doc.shown?.find(tree.path + "/.hidden") == nil, "disk space: Use Mask as Filter")
        doc.filterID = nil
        wait(5) { doc.shown != nil }

        // Bubble map.
        var opts = MapOptions(); opts.style = .bubbles
        if let st = doc.shown {
            let b = MapLayout.bubbles(st, root: 0, bounds: CGRect(x: 0, y: 0, width: 700, height: 500), options: opts)
            check(b.count > 5 && b.first?.node == 0, "disk space: the bubble map lays out the scan")
        }

        // Second views: a duplicate view is independent, a twin follows.
        let n = tool.documents.count
        let twin = tool.openView(of: doc, twin: true)
        let solo = tool.openView(of: doc, twin: false)
        check(tool.documents.count == n + 2 && twin.tree === doc.tree && solo.tree === doc.tree, "disk space: second views show the same scan without scanning")
        if let photos = doc.shown?.find(tree.path + "/Photos") {
            doc.zoom(into: photos)
            check(twin.focus == photos && solo.focus != photos, "disk space: a twin view moves with its window, a second view doesn't")
            doc.focus = 0
        }
        tool.closed(twin); tool.closed(solo)

        // Finder-like file commands.
        guard let st = doc.shown, let note = st.find(tree.path + "/Documents/doc-001.txt"), let code = st.find(tree.path + "/Code") else { check(false, "disk fix-up: finds the test files"); return }
        System.resetRecorded()
        doc.copyItems([note])
        check(System.didRecord("copy files 1") && System.clipboardFiles().count == 1, "disk space: Copy puts the file on the clipboard")
        doc.paste(into: code)
        check(fm.fileExists(atPath: tree.path + "/Code/doc-001.txt") && fm.fileExists(atPath: tree.path + "/Documents/doc-001.txt"), "disk space: Paste copies it into the folder")
        wait(10) { doc.phase == .done }
        if let st2 = doc.shown, let n2 = st2.find(tree.path + "/Documents/doc-002.txt"), let code2 = st2.find(tree.path + "/Code") {
            doc.cutItems([n2])
            doc.paste(into: code2)
            check(fm.fileExists(atPath: tree.path + "/Code/doc-002.txt") && !fm.fileExists(atPath: tree.path + "/Documents/doc-002.txt"), "disk space: Cut and Paste moves it")
            wait(10) { doc.phase == .done }
        }
        if let st3 = doc.shown, let n3 = st3.find(tree.path + "/Documents/doc-003.txt") {
            System.stubAnswers["disk.rename"] = 42
            doc.renameItem(n3)
            check(fm.fileExists(atPath: tree.path + "/Documents/42") && !fm.fileExists(atPath: tree.path + "/Documents/doc-003.txt"), "disk space: Rename asks for the name and renames")
            wait(10) { doc.phase == .done }
            System.stubAnswers["disk.rename"] = nil
        }
        if let st4 = doc.shown, let d4 = st4.find(tree.path + "/Documents") {
            System.stubAnswers["disk.new-folder"] = 7
            doc.newFolder(in: d4)
            var isDir: ObjCBool = false
            check(fm.fileExists(atPath: tree.path + "/Documents/7", isDirectory: &isDir) && isDir.boolValue, "disk space: New Folder makes a folder")
            wait(10) { doc.phase == .done }
            System.stubAnswers["disk.new-folder"] = nil
        }

        // Dragging out only with the setting on.
        if let st5 = doc.shown, let v = st5.find(tree.path + "/Videos/clip.mp4") {
            check(doc.dragURL(v) == nil, "disk space: dragging out is off by default")
            tool.update { $0.space.dragOut = true }
            check(doc.dragURL(v)?.lastPathComponent == "clip.mp4", "disk space: with the setting on, items drag out as files")
            tool.update { $0.space.dragOut = false }
        }

        // Privacy reset (recorded; never run in tests).
        System.resetRecorded()
        System.stubAnswers["disk.privacy-reset"] = 0; System.stubAnswers["disk.privacy-restart"] = 1
        tool.resetPrivacy()
        check(System.recorded.contains("tccutil reset All \(AppInfo.bundleID)") && !System.didRecord("relaunch"), "disk space: Reset Privacy Permissions asks, then runs tccutil for this app only")
        System.stubAnswers["disk.privacy-reset"] = nil; System.stubAnswers["disk.privacy-restart"] = nil

        // Sizes from File Search's index (an index of the scratch tree only).
        let idx = FileIndex()
        let r = idx.write { idx.addRoot(path: tree.path, kind: .folder) }
        IndexWalker(index: idx, rules: IndexRules()).walk(r)
        let quick = SpaceDocument(tool: tool)
        check(quick.loadFromIndex(tree.path + "/Documents", index: idx) == nil && (quick.tree?.files[0] ?? 0) >= 290 && quick.phase == .done,
              "disk space: folder sizes come at once from the search index")
        check(quick.loadFromIndex(base.appendingPathComponent("Nowhere").path, index: idx) != nil, "disk space: a folder outside the index says so")
        quick.stop()

        dupFixupChecks(tool, base)
        watcherChecks(tool, base)
        overallCheckChecks(tool, base)
        diskRoundAChecks(tool, base, doc, tree)
    }

    static func dupFixupChecks(_ tool: DiskTool, _ base: URL) {
        let fm = FileManager.default
        let d = base.appendingPathComponent("DupFix")
        func make(_ rel: String, _ n: Int, _ byte: UInt8) {
            let u = d.appendingPathComponent(rel)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: u.path, contents: Data(repeating: byte, count: n))
        }
        make("A/song.mp3", 30_000, 3); make("B/song.mp3", 30_000, 3)
        make("A/report.pdf", 20_000, 4); make("B/report copy.pdf", 20_000, 4)
        let ses = tool.dupes
        tool.state.dupFolders = DupFolderList()
        ses.addFolder(d.appendingPathComponent("A").path); ses.addFolder(d.appendingPathComponent("B").path)
        ses.scan()
        wait(20) { !ses.busy }
        check(ses.results.groups.count == 2, "duplicates: two groups to sort into categories")
        ses.category = .audio
        check(ses.visible.rows.count == 2 && ses.visible.rows.allSatisfy { ses.results.files[$0.file].ext == "mp3" }, "duplicates: the sidebar shows one category")
        ses.category = nil
        check(ses.results.ring().count == 2, "duplicates: the summary ring has a segment per category")
        let dupe = ses.results.groups[0].dupes.first!
        check(!ses.results.details(dupe).isEmpty && ses.results.details(dupe).contains { $0.label == "Folder" && $0.differs }, "duplicates: the preview pane compares with the kept copy")
        System.resetRecorded()
        System.stubAnswers["disk.dupes-act"] = 0
        ses.cleanSafeOnes()
        check(System.didRecord("ask disk.dupes-act") && ses.results.groups.isEmpty, "duplicates: Clean Up Safe Ones asks once, then trashes the exact copies")
        check(fm.fileExists(atPath: d.appendingPathComponent("A/song.mp3").path) || fm.fileExists(atPath: d.appendingPathComponent("B/song.mp3").path), "duplicates: one copy of each stays")
        System.stubAnswers["disk.dupes-act"] = nil
        ses.undo()
    }

    static func watcherChecks(_ tool: DiskTool, _ base: URL) {
        let fm = FileManager.default
        let w = base.appendingPathComponent("Watched")
        try? fm.createDirectory(at: w, withIntermediateDirectories: true)
        fm.createFile(atPath: w.appendingPathComponent("photo.jpg").path, contents: Data(repeating: 9, count: 8000))
        check(!tool.watcher.running, "duplicate watcher: off by default")
        tool.update { $0.duplicates.watcherOn = true; $0.duplicates.watcherFolders = [w.path] }
        check(tool.watcher.running && tool.watcher.index.fileCount == 1, "duplicate watcher: starts and remembers the folder's files")
        System.resetRecorded()
        fm.createFile(atPath: w.appendingPathComponent("photo (1).jpg").path, contents: Data(repeating: 9, count: 8000))
        fm.createFile(atPath: w.appendingPathComponent("other.jpg").path, contents: Data(repeating: 8, count: 8000))
        tool.watcher.look(at: [(w.path, false)])
        check(tool.watcher.index.findings.count == 1 && tool.watcher.index.findings[0].path.hasSuffix("photo (1).jpg"), "duplicate watcher: a new exact copy is found, a same-size other file isn't")
        check(System.didRecord("notify"), "duplicate watcher: notifies about new duplicates")
        check(tool.watcher.menuItem()?.title.contains("1") == true, "duplicate watcher: the menu bar menu lists the find")
        tool.watcher.review()
        check(tool.dupes.results.groups.count == 1 && tool.dupes.tab == .results, "duplicate watcher: Review opens the finds in the duplicate finder")
        tool.watcher.trash(tool.watcher.index.findings[0])
        check(!fm.fileExists(atPath: w.appendingPathComponent("photo (1).jpg").path) && tool.watcher.index.findings.isEmpty, "duplicate watcher: Move to Trash")
        try? Data("{broken".utf8).write(to: tool.watcher.url)
        tool.watcher.stop()
        try? Data("{broken".utf8).write(to: tool.watcher.url)
        tool.watcher.start()
        check(tool.watcher.status.contains("damaged") && tool.watcher.running, "duplicate watcher: a damaged list starts afresh")
        tool.update { $0.duplicates.watcherOn = false; $0.duplicates.watcherFolders = [] }
        check(!tool.watcher.running, "duplicate watcher: stops when switched off")
    }

    static func overallCheckChecks(_ tool: DiskTool, _ base: URL) {
        let fm = FileManager.default
        let home = tool.cleaner.roots.home
        for name in ["Downloads/a.zip", "Desktop/a.zip"] {
            let u = URL(fileURLWithPath: home).appendingPathComponent(name)
            try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: u.path, contents: Data(repeating: 5, count: 12_000))
        }
        let ch = tool.check
        ch.run()
        wait(30) { !ch.running }
        check(ch.tiles.count == 5 && ch.tiles.allSatisfy { $0.state == .done }, "overall check: every module looks and fills its tile")
        check(ch.tiles.first { $0.module == .duplicates }?.items == 1, "overall check: finds the duplicate in the usual folders")
        System.resetRecorded()
        ch.copyLog()
        check(System.pasteboard.string(forType: .string)?.contains("Duplicates") == true, "overall check: Copy Log")
        tool.dupes.objectWillChange.send()
        System.stubAnswers["disk.check-run-all"] = 1
        ch.runAll()
        check(System.didRecord("ask disk.check-run-all") && fm.fileExists(atPath: home + "/Desktop/a.zip") && fm.fileExists(atPath: home + "/Downloads/a.zip"), "overall check: Run All asks first; Cancel removes nothing")
        System.stubAnswers["disk.check-run-all"] = nil
        ch.review(.duplicates)
        check(tool.dupes.results.groups.count == 1, "overall check: Review opens a module with the check's results")
    }
}
