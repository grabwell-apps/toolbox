import AppKit
import ToolboxCore

/// The Search menu in the menu bar (shown while a window is open). Items act on the search window in front; with
/// none, the window commands open one.
enum SearchMenus {
    static func front(_ c: AppController) -> SearchWindowController? {
        (NSApp.keyWindow?.windowController as? SearchWindowController) ?? (c.model.module("search") as? SearchTool)?.windows.last
    }
    static func tool(_ c: AppController) -> SearchTool? { c.model.module("search") as? SearchTool }
    /// Kept alive for the Bookmarks submenu (menus hold their delegate weakly).
    static var bookmarksDelegate: BookmarksMenu?

    static func install(_ main: NSMenu, _ c: AppController) {
        let m = NSMenu(title: L("Search"))
        func add(_ title: String, _ key: String, _ mods: NSEvent.ModifierFlags = [.command], _ run: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, keyEquivalent: key, action: run)
            if !key.isEmpty { i.keyEquivalentModifierMask = mods }
            m.addItem(i)
        }
        func onFront(_ title: String, _ key: String, _ mods: NSEvent.ModifierFlags = [.command], _ run: @escaping (SearchWindowController) -> Void) {
            add(title, key, mods) { if let w = front(c) { run(w) } }
        }
        func match(_ title: String, _ key: String, _ path: WritableKeyPath<MatchOptions, Bool>) {
            onFront(title, key, [.command, .option]) { w in w.controller.state.match[keyPath: path].toggle(); w.controller.runNow() }
        }
        add(L("New Search Window"), "n") { tool(c)?.newWindow() }
        add(L("New Search Tab"), "t") { tool(c)?.newWindow(nil, asTab: true) }
        add(L("Reopen Closed Tab"), "t", [.command, .shift]) { tool(c)?.reopenClosedTab() }
        onFront(L("Duplicate Tab"), "") { w in w.tool.newWindow(w.controller.state, asTab: true) }
        onFront(L("Close Other Tabs"), "") { w in closeTabs(w) { _ in true } }
        onFront(L("Close Tabs to the Right"), "") { w in
            let tabs = w.window?.tabbedWindows ?? []
            guard let k = tabs.firstIndex(where: { $0 === w.window }) else { return }
            closeTabs(w) { other in (tabs.firstIndex(of: other) ?? 0) > k }
        }
        m.addItem(.separator())
        onFront(L("Find"), "l") { $0.focusSearch() }
        onFront(L("Back"), "[") { $0.goBack() }
        onFront(L("Forward"), "]") { $0.goForward() }
        onFront(L("Refresh"), "r") { w in w.tool.refreshFolders(w.controller.urls(w.selectedItems)); w.controller.runNow() }
        onFront(L("Search Within Results"), "") { w in w.controller.within = Set(w.controller.results); w.searchField.stringValue = ""; w.controller.setText("") }
        onFront(L("Search Everything Again"), "") { w in w.controller.within = nil; w.controller.folderScope = nil }
        onFront(L("Advanced Search…"), "f", [.command, .option]) { SearchPanels.advanced($0.tool, window: $0) }
        m.addItem(.separator())
        match(L("Match Case"), "i", \.matchCase)
        match(L("Match Whole Words"), "w", \.wholeWord)
        match(L("Match Path"), "p", \.matchPath)
        match(L("Match Diacritics"), "d", \.matchDiacritics)
        match(L("Regular Expressions"), "x", \.regex)
        m.addItem(.separator())
        onFront(L("Add Filter from Search…"), "") { SearchPanels.addCurrent($0, asBookmark: false) }
        add(L("Organize Filters…"), "") { if let t = tool(c) { SearchPanels.organizeFilters(t) } }
        onFront(L("Add Bookmark"), "d") { SearchPanels.addCurrent($0, asBookmark: true) }
        add(L("Organize Bookmarks…"), "") { if let t = tool(c) { SearchPanels.organizeFilters(t, page: .bookmarks) } }
        let bookmarks = NSMenuItem(title: L("Bookmarks"), action: nil, keyEquivalent: "")
        let bm = NSMenu(title: L("Bookmarks"))
        bookmarksDelegate = BookmarksMenu(c)
        bm.delegate = bookmarksDelegate
        bookmarks.submenu = bm
        m.addItem(bookmarks)
        m.addItem(.separator())
        onFront(L("Select Files Only"), "") { $0.selectFiles(folders: false) }
        onFront(L("Select Folders Only"), "") { $0.selectFiles(folders: true) }
        onFront(L("Invert Selection"), "") { $0.invertSelection() }
        onFront(L("Export Results…"), "e") { $0.exportResults() }
        add(L("Undo History…"), "") { if let t = tool(c) { SearchPanels.undoHistory(t) } }
        add(L("Hidden Results…"), "") { if let t = tool(c) { SearchPanels.omissions(t) } }
        add(L("Change Journal…"), "") { if let t = tool(c) { SearchPanels.journal(t) } }
        add(L("Open File List…"), "o", [.command, .option]) {
            if let t = tool(c), let u = System.chooseFiles(title: L("Open a file list"), folders: false).first { t.openFileList(u) }
        }
        add(L("File List Editor…"), "") { if let t = tool(c) { SearchPanels.fileListEditor(t) } }
        m.addItem(.separator())
        onFront(L("Details"), "1", [.command, .option]) { $0.setView(.details) }
        onFront(L("Medium Thumbnails"), "2", [.command, .option]) { $0.setView(.medium) }
        onFront(L("Large Thumbnails"), "3", [.command, .option]) { $0.setView(.large) }
        onFront(L("Extra Large Thumbnails"), "4", [.command, .option]) { $0.setView(.extraLarge) }
        add(L("Show or Hide Preview"), "p", [.command, .shift, .option]) { if let t = tool(c) { t.update { $0.previewShown.toggle() }; t.windows.forEach { $0.applyPanes(); $0.schedulePreview() } } }
        add(L("Show or Hide Sidebar"), "s", [.command, .control]) { if let t = tool(c) { t.update { $0.filterSidebar.toggle() }; t.windows.forEach { $0.applyPanes() } } }
        add(L("Bigger Results Text"), "=", [.command, .option]) { tool(c)?.update { $0.textScale = min(200, $0.textScale + 10) } }
        add(L("Smaller Results Text"), "-", [.command, .option]) { tool(c)?.update { $0.textScale = max(75, $0.textScale - 10) } }
        add(L("Actual Size Results Text"), "0", [.command, .option]) { tool(c)?.update { $0.textScale = 100 } }
        m.addItem(.separator())
        add(L("Search Syntax…"), "") { if let t = tool(c) { SearchPanels.syntax(t) } }
        let holder = NSMenuItem(title: L("Search"), action: nil, keyEquivalent: "")
        holder.submenu = m
        // Before Window and Help.
        main.insertItem(holder, at: max(0, main.items.count - 1))
    }

    static func closeTabs(_ w: SearchWindowController, _ which: (NSWindow) -> Bool) {
        for other in w.window?.tabbedWindows ?? [] where other !== w.window && which(other) { other.performClose(nil) }
    }
}
