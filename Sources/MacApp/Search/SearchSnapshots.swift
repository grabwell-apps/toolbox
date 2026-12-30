import AppKit
import SwiftUI
import ToolboxCore

/// File Search pictures: the settings page, a search window at its minimum and at a laptop size, and the panels.
/// Only a small generated tree under the scratch folder is indexed.
extension Snapshot {
    static func searchSnapshots(_ tool: SearchTool, model: AppModel, c: AppController, root: URL, dir: URL,
                                save: (AnyView, String, CGFloat, CGFloat?) -> Void, settings: (String, String, CGFloat, CGFloat) -> Void) {
        let tree = root.appendingPathComponent("SearchTree")
        SelfTest.makeSearchTree(tree)
        System.stubSearchVolumes = []
        if !tool.active { _ = model.setEnabled("search", true) }
        c.nav.query = ""
        tool.updateIndex { $0.folders = [FolderSource(path: tree.path)] }
        SelfTest.wait(30) { tool.status.phase == .ready && tool.index.liveCount > 1500 }
        // A few changes for the journal.
        for i in 1...6 { FileManager.default.createFile(atPath: tree.appendingPathComponent("Documents/new-\(i).txt").path, contents: Data("x".utf8)) }
        SelfTest.wait(5) { tool.journal.entries.count >= 6 }
        tool.omit([tree.appendingPathComponent("Documents/report-001.txt").path], temporarily: false)
        tool.trash([tree.appendingPathComponent("Work/gamma.txt")])

        settings("search", "settings-filesearch-laptop", 1100, 720)
        settings("search", "settings-filesearch-min", 480, 480)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("search")!, wide: false).padding(24)), "page-filesearch-narrow-full", 480, nil)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("search")!, wide: true).padding(24)), "page-filesearch-wide-full", 900, nil)

        let w = tool.newWindow(SearchTabState(text: "report", columns: ["name", "path", "size", "dm"], sort: SortSpec(column: "name", ascending: true)))
        SelfTest.wait(10) { !w.controller.running }
        w.searchField.stringValue = "report"
        func shot(_ name: String, _ size: CGSize) {
            guard let win = w.window, let v = win.contentView else { return }
            win.setContentSize(size)
            v.frame.size = size
            v.layoutSubtreeIfNeeded()
            w.reload()
            v.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            // The window draws its background behind the views; do the same here (off screen nothing else does).
            guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds), let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ctx
            NSColor.windowBackgroundColor.setFill()
            v.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
            v.displayIgnoringOpacity(v.bounds, in: ctx)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        }
        shot("search-window-laptop", CGSize(width: 1100, height: 700))  // the first drawing settles the layout
        shot("search-window-laptop", CGSize(width: 1100, height: 700))
        w.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        w.selectionChanged()
        w.controller.state.match.matchCase = true
        w.setFilter("doc")
        SelfTest.wait(5) { !w.controller.running }
        shot("search-window-min", CGSize(width: 560, height: 360))
        w.setFilter("everything")
        w.controller.state.match.matchCase = false
        tool.update { $0.previewShown = true; $0.folderSidebar = true }
        SelfTest.wait(5) { !w.controller.running }
        w.table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        w.selectionChanged()
        shot("search-window-panes-laptop", CGSize(width: 1100, height: 700))
        shot("search-window-panes-min", CGSize(width: 560, height: 360))
        tool.update { $0.previewShown = false; $0.folderSidebar = false }
        w.apply(SearchTabState(text: "ext:jpg", columns: ["name", "path", "size", "dm"], sort: SortSpec(column: "name", ascending: true), view: .medium))
        SelfTest.wait(5) { !w.controller.running }
        shot("search-window-thumbnails", CGSize(width: 900, height: 600))
        // Duplicates by a column: groups with lines between them, the mode in the status bar.
        w.apply(SearchTabState(text: "report-00 | song-00", columns: ["name", "path", "size", "ext"], sort: SortSpec(column: "name", ascending: true)))
        w.controller.grouping = ResultGrouping(mode: .duplicates, column: "ext")
        SelfTest.wait(5) { !w.controller.running }
        w.updateStatus()
        shot("search-window-duplicates-laptop", CGSize(width: 1100, height: 700))
        shot("search-window-duplicates-min", CGSize(width: 560, height: 360))
        w.controller.grouping = nil
        SelfTest.wait(5) { !w.controller.running }

        // Panels, at their size and their minimum.
        save(AnyView(LibraryEditor(tool: tool, page: .filters, done: {})), "search-library", 760, 520)
        var lib = tool.library
        var b1 = SearchBookmark(name: "Big photos", search: "pic: size:>1mb"); b1.group = "Photos"
        var b2 = SearchBookmark(name: "This week", search: "dm:thisweek"); b2.group = "Photos"
        lib.bookmarks += [SearchBookmark(name: "Reports", search: "report"), b1, b2]
        tool.saveLibrary(lib)
        save(AnyView(LibraryEditor(tool: tool, page: .bookmarks, done: {})), "search-library-bookmarks-min", 560, 420)
        save(AnyView(LibraryEditor(tool: tool, page: .macros, done: {})), "search-library-macros-min", 560, 420)
        save(AnyView(AdvancedSearchView { _ in }), "search-advanced", 520, 560)
        save(AnyView(AdvancedSearchView { _ in }), "search-advanced-min", 440, 420)
        save(AnyView(SetDatesView(urls: [tree.appendingPathComponent("Work/alpha.txt")]) { _ in }), "search-dates-min", 420, 280)
        if !w.controller.results.isEmpty {
            save(AnyView(InfoView(tool: tool, controller: w.controller, items: [w.controller.results[0]])), "search-info-min", 380, 300)
        }
        save(AnyView(SyntaxHelpView()), "search-syntax", 720, 620)
        save(AnyView(SyntaxHelpView()), "search-syntax-min", 480, 400)
        save(AnyView(JournalView(tool: tool).frame(width: 520, height: 360)), "search-journal-min", 520, 360)
        save(AnyView(JournalView(tool: tool, showStats: true).frame(width: 820, height: 520)), "search-journal-stats", 820, 520)
        save(AnyView(JournalView(tool: tool, showStats: true).frame(width: 520, height: 360)), "search-journal-stats-min", 520, 360)
        tool.update {
            $0.propertyIndex.on = true; $0.propertyIndex.properties = ["width", "height", "pages", "artist"]
            $0.propertyIndex.includeFolders = [tree.appendingPathComponent("Photos").path]; $0.propertyIndex.content = true
        }
        SelfTest.wait(10) { !tool.gatherer.running }
        save(AnyView(PropertyIndexCard(tool: tool, gatherer: tool.gatherer).padding(24)), "search-properties-narrow", 480, nil)
        save(AnyView(PropertyIndexCard(tool: tool, gatherer: tool.gatherer).padding(24)), "search-properties-wide", 900, nil)
        tool.update { $0.propertyIndex = PropertyIndexSettings() }
        save(AnyView(UndoHistoryView(tool: tool)), "search-undo-min", 420, 300)
        save(AnyView(OmissionsView(tool: tool)), "search-omissions-min", 460, 360)
        let list = FileListEditorModel(tool: tool)
        let efu = root.appendingPathComponent("photos.efu")
        try? FileList.write(FileList.make(folder: tree.appendingPathComponent("Photos").path, subfolders: true, include: [], exclude: [], skipHidden: false), format: .efu).write(to: efu)
        list.open(efu)
        save(AnyView(FileListEditorView(model: list)), "search-filelist", 760, 520)
        save(AnyView(FileListEditorView(model: list)), "search-filelist-min", 520, 360)

        for x in tool.windows { x.closeQuietly(); tool.windowClosed(x) }
        _ = model.setEnabled("search", false)
    }
}
