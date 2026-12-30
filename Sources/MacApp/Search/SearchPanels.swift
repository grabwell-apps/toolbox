import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// File Search's smaller windows: filters and bookmarks, advanced search, file dates, info, syntax help, change
/// journal, undo history, hidden results and the file list editor.
enum SearchPanels {
    static func show<V: View>(_ tool: SearchTool, _ name: String, _ title: String, _ size: CGSize, _ min: CGSize, @ViewBuilder _ view: () -> V) {
        guard let c = tool.controller else { return }
        c.windows.forget(name)
        c.windows.show(name, title: title, size: size, min: min, view: view)
    }
    static func close(_ tool: SearchTool, _ name: String) { tool.controller?.windows.close(name) }

    static func organizeFilters(_ tool: SearchTool, page: LibraryEditor.Page = .filters) {
        show(tool, "search.library", L("Filters and Bookmarks"), CGSize(width: 760, height: 520), CGSize(width: 560, height: 420)) {
            LibraryEditor(tool: tool, page: page, done: { close(tool, "search.library") })
        }
    }

    /// Adds the window's current search as a filter or a bookmark.
    static func addCurrent(_ w: SearchWindowController, asBookmark: Bool) {
        let tool = w.tool
        var lib = tool.library
        let s = w.controller.state
        let name = s.text.isEmpty ? L("New search") : s.text
        if asBookmark {
            var b = SearchBookmark(name: name, search: s.text, folder: w.controller.folderScope?.path ?? "")
            b.filter = s.filter; b.match = s.match; b.columns = s.columns; b.sort = s.sort; b.view = s.view; b.fileList = s.fileList
            lib.bookmarks.append(b)
        } else {
            var f = SearchFilter(name: name, search: tool.library.combined(s.text, filter: s.filter))
            f.match = s.match; f.columns = s.columns; f.sort = s.sort
            lib.filters.append(f)
        }
        tool.saveLibrary(lib)
        w.showNote(asBookmark ? Lf(L("Bookmark “%@” added."), name) : Lf(L("Filter “%@” added."), name))
    }

    static func advanced(_ tool: SearchTool, window: SearchWindowController) {
        show(tool, "search.advanced", L("Advanced Search"), CGSize(width: 520, height: 560), CGSize(width: 440, height: 420)) {
            AdvancedSearchView { [weak window] q in
                close(tool, "search.advanced")
                guard let q, let window else { return }
                window.searchField.stringValue = q
                window.controller.setText(q)
            }
        }
    }

    static func setDates(_ tool: SearchTool, urls: [URL]) {
        show(tool, "search.dates", L("Set File Dates"), CGSize(width: 460, height: 300), CGSize(width: 420, height: 280)) {
            SetDatesView(urls: urls) { r in
                close(tool, "search.dates")
                if let r { tool.setDates(urls, created: r.0, modified: r.1, accessed: r.2) }
            }
        }
    }

    static func info(_ tool: SearchTool, controller: SearchController, items: [UInt32]) {
        show(tool, "search.info", L("Info"), CGSize(width: 480, height: 420), CGSize(width: 380, height: 300)) {
            InfoView(tool: tool, controller: controller, items: items)
        }
    }

    static func syntax(_ tool: SearchTool) {
        show(tool, "search.syntax", L("Search Syntax"), CGSize(width: 720, height: 620), CGSize(width: 480, height: 400)) { SyntaxHelpView() }
    }

    static func journal(_ tool: SearchTool) {
        show(tool, "search.journal", L("Change Journal"), CGSize(width: 820, height: 520), CGSize(width: 520, height: 360)) { JournalView(tool: tool) }
    }

    static func undoHistory(_ tool: SearchTool) {
        show(tool, "search.undo", L("Undo History"), CGSize(width: 560, height: 420), CGSize(width: 420, height: 300)) { UndoHistoryView(tool: tool) }
    }

    static func omissions(_ tool: SearchTool) {
        show(tool, "search.omissions", L("Hidden Results"), CGSize(width: 600, height: 460), CGSize(width: 460, height: 360)) { OmissionsView(tool: tool) }
    }

    static func fileListEditor(_ tool: SearchTool, open url: URL? = nil) {
        let model = FileListEditorModel(tool: tool)
        if let url { model.open(url) }
        guard let c = tool.controller else { return }
        c.windows.forget("search.filelist")
        c.windows.shouldClose["search.filelist"] = { model.confirmClose() }
        c.windows.show("search.filelist", title: L("File List Editor"), size: CGSize(width: 760, height: 520), min: CGSize(width: 520, height: 360)) {
            FileListEditorView(model: model)
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    weak var window: SearchWindowController?
    @ObservedObject var model: SidebarModel
    @ObservedObject var tool: SearchTool

    var body: some View {
        List {
            if tool.settings.filterSidebar {
                Section(L("Filters")) {
                    ForEach(tool.library.filters.filter { !$0.separator }) { f in
                        row(f.name, symbol: symbol(f.id), selected: (model.filter ?? "everything") == f.id) { model.filter = f.id; window?.setFilter(f.id) }
                    }
                }
                Section(L("Bookmarks")) {
                    let tree = tool.library.bookmarkTree
                    ForEach(tree.top.filter { !$0.separator }) { b in
                        row(b.name, symbol: "bookmark", selected: false) { tool.openBookmark(b, in: window) }
                    }
                    ForEach(tree.folders, id: \.name) { f in
                        DisclosureGroup {
                            ForEach(f.items.filter { !$0.separator }) { b in
                                row(b.name, symbol: "bookmark", selected: false) { tool.openBookmark(b, in: window) }
                            }
                        } label: { Label(f.name, systemImage: "folder") }
                    }
                    Button(L("Add Bookmark")) { if let w = window { SearchPanels.addCurrent(w, asBookmark: true) } }.buttonStyle(.link).font(.caption)
                }
            }
            if tool.settings.folderSidebar { folders }
        }
        .listStyle(.sidebar)
        .id(model.version)
    }

    var folders: some View {
        Section(L("Folders")) {
            let idx = window?.controller.index ?? tool.index
            if let b = model.browse, let i = idx.read({ idx.find(b) }) {
                row(L("Up"), symbol: "arrow.up", selected: false) {
                    let parent = (b as NSString).deletingLastPathComponent
                    model.browse = idx.read { idx.roots.contains { $0.path == b } } ? nil : parent
                }
                row((b as NSString).lastPathComponent, symbol: "folder.fill", selected: model.folderPath == b) { choose(b) }
                ForEach(idx.read { idx.children(i).filter { idx.isFolder($0) && !idx.flagSet($0).contains(.package) }.prefix(300).map { idx.path($0) } }.sorted(), id: \.self) { p in
                    row((p as NSString).lastPathComponent, symbol: "folder", selected: model.folderPath == p) { choose(p); model.browse = p }
                }
            } else {
                ForEach(idx.read { idx.roots.map(\.path) }, id: \.self) { p in
                    row(p == "/" ? L("Whole disk") : (p as NSString).lastPathComponent, symbol: "externaldrive", selected: model.folderPath == p) { choose(p); model.browse = p }
                }
            }
            Toggle(L("Include subfolders"), isOn: Binding(get: { model.subfolders }, set: { model.subfolders = $0; if let p = model.folderPath { window?.controller.folderScope = (p, $0) } }))
                .font(.caption)
            if model.folderPath != nil {
                Button(L("Search everywhere")) { model.folderPath = nil; window?.controller.folderScope = nil }.buttonStyle(.link).font(.caption)
            }
        }
    }

    func choose(_ p: String) {
        model.folderPath = p
        window?.controller.folderScope = (p, model.subfolders)
    }

    func symbol(_ id: String) -> String {
        ["everything": "tray.full", "audio": "music.note", "zip": "doc.zipper", "doc": "doc.text", "exe": "terminal", "folder": "folder", "pic": "photo", "video": "film"][id] ?? "line.3.horizontal.decrease.circle"
    }

    func row(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 1)
        .background(selected ? Color.accentColor.opacity(0.18) : .clear)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Filters and bookmarks

struct LibraryEditor: View {
    enum Page: String, CaseIterable { case filters, bookmarks, macros }
    @ObservedObject var tool: SearchTool
    @State var page: Page
    var done: () -> Void
    @State private var lib = SearchLibrary()
    @State private var selection: String?
    @State private var newMacroName = ""
    @State private var newMacroValue = ""

    init(tool: SearchTool, page: Page, done: @escaping () -> Void) {
        self.tool = tool; self.done = done
        _page = State(initialValue: page)
        _lib = State(initialValue: tool.library)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $page) {
                Text(L("Filters")).tag(Page.filters); Text(L("Bookmarks")).tag(Page.bookmarks); Text(L("Macros")).tag(Page.macros)
            }.pickerStyle(.segmented).labelsHidden()
            switch page {
            case .filters: filters
            case .bookmarks: bookmarks
            case .macros: macros
            }
            HStack {
                Text(L("Shortcuts for filters and bookmarks are set on the Keyboard page.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Cancel")) { done() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) { tool.saveLibrary(lib); done() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16)
    }

    var filters: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading) {
                List(selection: $selection) {
                    ForEach(lib.filters) { f in
                        Text(f.separator ? "———" : f.name).foregroundStyle(f.separator ? .secondary : .primary).tag(f.id)
                    }
                }.frame(minWidth: 180)
                listButtons(add: { lib.filters.append(SearchFilter(name: L("New filter"), search: "")); selection = lib.filters.last?.id },
                            separator: { lib.filters.append(.separatorItem()) },
                            remove: { removeFilter() },
                            move: { d in move(&lib.filters, d) })
            }
            if let k = lib.filters.firstIndex(where: { $0.id == selection }), !lib.filters[k].separator {
                Form {
                    TextField(L("Name"), text: $lib.filters[k].name)
                    TextField(L("Search"), text: $lib.filters[k].search).font(.system(.body, design: .monospaced))
                    TextField(L("Macro (typed as name:)"), text: $lib.filters[k].macro)
                    matchToggles(Binding(get: { lib.filters[k].match ?? MatchOptions() }, set: { lib.filters[k].match = $0 }))
                    TextField(L("Columns (blank = keep)"), text: Binding(get: { lib.filters[k].columns?.joined(separator: ";") ?? "" },
                                                                        set: { lib.filters[k].columns = $0.isEmpty ? nil : $0.split(separator: ";").map(String.init) }))
                    TextField(L("Sort by (blank = keep)"), text: Binding(get: { lib.filters[k].sort?.column ?? "" },
                                                                        set: { lib.filters[k].sort = $0.isEmpty ? nil : SortSpec(column: $0) }))
                }
            } else {
                Text(L("Choose a filter to edit it.")).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
    }

    var bookmarks: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading) {
                List(selection: $selection) {
                    let tree = lib.bookmarkTree
                    ForEach(tree.top) { b in Text(b.separator ? "———" : b.name).tag(b.id) }
                    ForEach(tree.folders, id: \.name) { f in
                        Section {
                            ForEach(f.items) { b in Text(b.separator ? "———" : b.name).padding(.leading, 8).tag(b.id) }
                        } header: { Label(f.name, systemImage: "folder") }
                    }
                }.frame(minWidth: 180)
                listButtons(add: { addBookmark() },
                            separator: { var s = SearchBookmark(name: "", search: ""); s.separator = true; s.group = currentGroup; lib.bookmarks.append(s) },
                            remove: { removeBookmark() },
                            move: { d in moveInGroup(d) })
                folderButtons
            }
            if let k = lib.bookmarks.firstIndex(where: { $0.id == selection }), !lib.bookmarks[k].separator {
                Form {
                    TextField(L("Name"), text: $lib.bookmarks[k].name)
                    TextField(L("Search"), text: $lib.bookmarks[k].search).font(.system(.body, design: .monospaced))
                    Picker(L("Bookmark folder"), selection: Binding(get: { lib.bookmarks[k].groupName }, set: { lib.bookmarks[k].group = $0.isEmpty ? nil : $0 })) {
                        Text(L("None (top level)")).tag("")
                        ForEach(lib.bookmarkFolders, id: \.self) { Text($0).tag($0) }
                    }
                    TextField(L("Only in folder"), text: $lib.bookmarks[k].folder)
                    TextField(L("Macro (typed as name:)"), text: $lib.bookmarks[k].macro)
                    Picker(L("Filter"), selection: Binding(get: { lib.bookmarks[k].filter ?? "" }, set: { lib.bookmarks[k].filter = $0.isEmpty ? nil : $0 })) {
                        Text(L("Keep the current one")).tag("")
                        ForEach(lib.filters.filter { !$0.separator }) { Text($0.name).tag($0.id) }
                    }
                    Toggle(L("Offer as a keyboard shortcut command"), isOn: $lib.bookmarks[k].isCommand)
                }
            } else {
                Text(L("Choose a bookmark to edit it.")).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
        }
    }

    var macros: some View {
        VStack(alignment: .leading) {
            Text(L("A macro is a word that stands for a search: type it with a colon (for example av: for audio or video).")).font(.caption).foregroundStyle(.secondary)
            List {
                ForEach(lib.macros.keys.sorted(), id: \.self) { k in
                    HStack {
                        Text(k + ":").font(.system(.body, design: .monospaced))
                        Text(lib.macros[k] ?? "").foregroundStyle(.secondary)
                        Spacer()
                        Button(L("Remove")) { lib.macros[k] = nil }.buttonStyle(.link)
                    }
                }
            }
            HStack {
                TextField(L("Word"), text: $newMacroName).frame(width: 120)
                TextField(L("Search it stands for"), text: $newMacroValue)
                Button(L("Add")) {
                    let k = newMacroName.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ": "))
                    guard !k.isEmpty, !newMacroValue.isEmpty else { return }
                    lib.macros[k] = newMacroValue; newMacroName = ""; newMacroValue = ""
                }
            }
        }
    }

    // MARK: Bookmark folders and deleting

    /// The bookmark folder of the selected bookmark (new bookmarks join it).
    var currentGroup: String? { lib.bookmarks.first { $0.id == selection }?.group }

    func addBookmark() {
        var b = SearchBookmark(name: L("New bookmark"), search: "")
        b.group = currentGroup
        lib.bookmarks.append(b); selection = b.id
    }

    /// Asks first (Organize Bookmarks never deletes without asking).
    func removeBookmark() {
        guard let b = lib.bookmarks.first(where: { $0.id == selection }) else { return }
        if !b.separator {
            let a = System.ask("search.bookmark.delete", title: Lf(L("Delete the bookmark “%@”?"), b.name), text: L("This can't be undone after you save."),
                               buttons: [L("Delete"), L("Cancel")])
            guard a == 0 else { return }
        }
        lib.bookmarks.removeAll { $0.id == b.id }
        selection = nil
    }

    func removeFilter() {
        guard let f = lib.filters.first(where: { $0.id == selection }), f.id != "everything" else { return }
        if !f.separator {
            let a = System.ask("search.filter.delete", title: Lf(L("Delete the filter “%@”?"), f.name), text: L("This can't be undone after you save."),
                               buttons: [L("Delete"), L("Cancel")])
            guard a == 0 else { return }
        }
        lib.filters.removeAll { $0.id == f.id }
        selection = nil
    }

    /// Up and down move a bookmark among the ones in its own folder.
    func moveInGroup(_ d: Int) {
        guard let k = lib.bookmarks.firstIndex(where: { $0.id == selection }) else { return }
        let g = lib.bookmarks[k].groupName
        var j = k + d
        while j >= 0 && j < lib.bookmarks.count && lib.bookmarks[j].groupName != g { j += d }
        guard j >= 0, j < lib.bookmarks.count else { return }
        lib.bookmarks.swapAt(k, j)
    }

    var folderButtons: some View {
        Menu(L("Folders")) {
            Button(L("New Folder…")) { newFolder() }
            Button(L("Rename Folder…")) { renameFolder() }.disabled((currentGroup ?? "").isEmpty)
            Button(L("Delete Folder…")) { deleteFolder() }.disabled((currentGroup ?? "").isEmpty)
        }.controlSize(.small).fixedSize()
    }

    func askFolderName(_ title: String, value: String, renaming old: String? = nil) -> String? {
        guard let name = System.askText("search.bookmark.folder", title: title, text: L("Bookmark folder names must be different from each other."), value: value) else { return nil }
        switch lib.folderNameProblem(name, renaming: old) {
        case .empty?: return nil
        case .taken?:
            System.ask("search.bookmark.folder-taken", title: Lf(L("There is already a folder named “%@”."), name), text: L("Choose another name."),
                       buttons: [L("OK")], style: .informational)
            return nil
        case nil: return name.trimmingCharacters(in: .whitespaces)
        }
    }

    func newFolder() {
        guard let name = askFolderName(L("New bookmark folder"), value: L("New Folder")) else { return }
        // A folder exists while it holds a bookmark: the selected bookmark moves into it, or a new one is made there.
        if let k = lib.bookmarks.firstIndex(where: { $0.id == selection }) { lib.bookmarks[k].group = name }
        else { var b = SearchBookmark(name: L("New bookmark"), search: ""); b.group = name; lib.bookmarks.append(b); selection = b.id }
    }

    func renameFolder() {
        guard let old = currentGroup, !old.isEmpty, let name = askFolderName(L("Rename bookmark folder"), value: old, renaming: old) else { return }
        lib.renameBookmarkFolder(old, to: name)
    }

    func deleteFolder() {
        guard let g = currentGroup, !g.isEmpty else { return }
        let n = lib.bookmarks.filter { $0.groupName == g && !$0.separator }.count
        let a = System.ask("search.bookmark.folder-delete", title: Lf(L("Delete the folder “%@”?"), g),
                           text: Lf(L("The %d bookmarks in it are deleted too."), n), buttons: [L("Delete"), L("Cancel")])
        guard a == 0 else { return }
        lib.deleteBookmarkFolder(g)
        selection = nil
    }

    func listButtons(add: @escaping () -> Void, separator: @escaping () -> Void, remove: @escaping () -> Void, move: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 4) {
            Button(action: add) { Image(systemName: "plus") }.accessibilityLabel(L("Add"))
            Button(action: remove) { Image(systemName: "minus") }.accessibilityLabel(L("Remove"))
            Button(action: { move(-1) }) { Image(systemName: "arrow.up") }.accessibilityLabel(L("Move up"))
            Button(action: { move(1) }) { Image(systemName: "arrow.down") }.accessibilityLabel(L("Move down"))
            Button(L("Separator"), action: separator)
        }.controlSize(.small)
    }

    func move<T: Identifiable>(_ a: inout [T], _ d: Int) where T.ID == String {
        guard let k = a.firstIndex(where: { $0.id == selection }), k + d >= 0, k + d < a.count else { return }
        a.swapAt(k, k + d)
    }

    func matchToggles(_ m: Binding<MatchOptions>) -> some View {
        HStack {
            Toggle(L("Case"), isOn: m.matchCase)
            Toggle(L("Whole words"), isOn: m.wholeWord)
            Toggle(L("Path"), isOn: m.matchPath)
            Toggle(L("Regex"), isOn: m.regex)
        }.toggleStyle(.checkbox)
    }
}

// MARK: - Advanced search

struct AdvancedSearchView: View {
    var done: (String?) -> Void
    @State private var a = AdvancedSearch()
    @State private var useFrom = false
    @State private var useTo = false
    @State private var from = Date()
    @State private var to = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                Form {
                    TextField(L("All of these words"), text: $a.allWords)
                    TextField(L("Any of these words"), text: $a.anyWords)
                    TextField(L("None of these words"), text: $a.noneWords)
                    TextField(L("This exact phrase in the name"), text: $a.phrase)
                    TextField(L("These names (separated by ;)"), text: $a.nameList)
                    HStack {
                        TextField(L("In folder"), text: $a.folder)
                        Button(L("Choose…")) { if let f = System.chooseFolder(title: L("Search in")) { a.folder = f.path } }
                    }
                    Toggle(L("Include subfolders"), isOn: $a.subfolders)
                    Picker(L("Kind"), selection: $a.kind) {
                        Text(L("Files and folders")).tag(AdvancedSearch.Kind.any); Text(L("Files only")).tag(AdvancedSearch.Kind.files); Text(L("Folders only")).tag(AdvancedSearch.Kind.folders)
                    }
                    TextField(L("Extensions (pdf;docx)"), text: $a.extensions)
                    HStack { TextField(L("Size at least"), text: $a.sizeMin); TextField(L("at most"), text: $a.sizeMax) }
                    HStack {
                        Toggle(L("Modified from"), isOn: $useFrom); DatePicker("", selection: $from, displayedComponents: .date).labelsHidden().disabled(!useFrom)
                    }
                    HStack {
                        Toggle(L("to"), isOn: $useTo); DatePicker("", selection: $to, displayedComponents: .date).labelsHidden().disabled(!useTo)
                    }
                    TextField(L("Text inside files (slow)"), text: $a.contentPhrase)
                    Toggle(L("Match case"), isOn: $a.matchCase)
                    Toggle(L("Whole words"), isOn: $a.wholeWords)
                }
            }
            Text(query).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
            HStack {
                Spacer()
                Button(L("Cancel")) { done(nil) }.keyboardShortcut(.cancelAction)
                Button(L("Search")) { done(query) }.keyboardShortcut(.defaultAction)
            }
        }.padding(16)
    }

    var query: String {
        var x = a
        x.modifiedFrom = useFrom ? from : nil
        x.modifiedTo = useTo ? to : nil
        return x.query
    }
}

// MARK: - Dates, info

struct SetDatesView: View {
    let urls: [URL]
    var done: ((Date?, Date?, Date?)?) -> Void
    @State private var c = Date()
    @State private var m = Date()
    @State private var a = Date()
    @State private var useC = false
    @State private var useM = true
    @State private var useA = false

    init(urls: [URL], done: @escaping ((Date?, Date?, Date?)?) -> Void) {
        self.urls = urls; self.done = done
        let v = urls.first.flatMap { try? $0.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .contentAccessDateKey]) }
        _c = State(initialValue: v?.creationDate ?? Date()); _m = State(initialValue: v?.contentModificationDate ?? Date()); _a = State(initialValue: v?.contentAccessDate ?? Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(urls.count == 1 ? Lf(L("Dates of “%@”"), urls[0].lastPathComponent) : Lf(L("Dates of %d items"), urls.count)).font(.headline)
            HStack { Toggle(L("Created"), isOn: $useC).frame(width: 110, alignment: .leading); DatePicker("", selection: $c).labelsHidden().disabled(!useC) }
            HStack { Toggle(L("Modified"), isOn: $useM).frame(width: 110, alignment: .leading); DatePicker("", selection: $m).labelsHidden().disabled(!useM) }
            HStack { Toggle(L("Last opened"), isOn: $useA).frame(width: 110, alignment: .leading); DatePicker("", selection: $a).labelsHidden().disabled(!useA) }
            Text(L("Undo (⌘Z) puts the old dates back.")).font(.caption).foregroundStyle(.secondary)
            Spacer()
            HStack {
                Spacer()
                Button(L("Cancel")) { done(nil) }.keyboardShortcut(.cancelAction)
                Button(L("Set Dates")) { done((useC ? c : nil, useM ? m : nil, useA ? a : nil)) }.keyboardShortcut(.defaultAction).disabled(!useC && !useM && !useA)
            }
        }.padding(16)
    }
}

struct InfoView: View {
    let tool: SearchTool
    let controller: SearchController
    let items: [UInt32]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if items.count == 1, let i = items.first {
                    Text(controller.name(i)).font(.headline).textSelection(.enabled)
                    ForEach(["fullpath", "size", "type", "dm", "dc", "da", "attributes", "runcount", "dimensions", "duration", "version"], id: \.self) { c in
                        let v = controller.value(c, i)
                        if !v.isEmpty { LabeledContent(ResultColumns.title(c)) { Text(v).textSelection(.enabled) } }
                    }
                    if controller.isFolder(i) {
                        let n = controller.index.read { controller.index.childCount(i) }
                        LabeledContent(L("Inside")) { Text(Lf(L("%d files, %d folders"), n.files, n.folders)) }
                    }
                } else {
                    let total = controller.index.read { items.reduce(Int64(0)) { $0 + controller.index.sizeOf($1) } }
                    Text(Lf(L("%d items"), items.count)).font(.headline)
                    LabeledContent(L("Total size")) { Text(SizeText.format(total, style: tool.settings.sizeStyle)) }
                }
                HStack {
                    Button(L("Show in Finder")) { controller.reveal(items) }
                    Button(L("Copy Paths")) { controller.copyPaths(items, full: true) }
                }.padding(.top, 8)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }
}

// MARK: - Syntax help

struct SyntaxHelpView: View {
    @State private var page = 0
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $page) { Text(L("Search syntax")).tag(0); Text(L("Functions")).tag(1); Text(L("Regular expressions")).tag(2) }
                .pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    switch page {
                    case 0: ForEach(SyntaxHelpView.syntax, id: \.0) { line($0.0, $0.1) }
                    case 1:
                        TextField(L("Find a function"), text: $filter)
                        ForEach(SearchFunctions.all.filter { f in filter.isEmpty || f.names.contains { $0.contains(filter.lowercased()) } }, id: \.canonical) { f in
                            line(f.names.map { $0 + ":" }.joined(separator: "  "), "\(SearchFunctions.groupTitle(f.group)) · \(f.source == .index ? L("instant") : L("reads each file"))")
                        }
                    default: ForEach(SyntaxHelpView.regex, id: \.0) { line($0.0, $0.1) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(16)
    }

    func line(_ a: String, _ b: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(a).font(.system(.body, design: .monospaced)).frame(minWidth: 160, alignment: .leading).textSelection(.enabled)
            Text(b).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    static let syntax: [(String, String)] = [
        ("a b", L("both words (AND)")), ("a | b", L("either word (OR)")), ("!a", L("not this word")), ("<a | b> c", L("grouping")),
        ("\"a b\"", L("exact text, spaces and operators included")), ("*.jpg", L("wildcards: * any text, ? one character")),
        ("*.", L("names without an extension")), ("folder/ name", L("a term with / matches the whole path")),
        ("/Users/me/Documents/", L("only inside that folder (end with /)")), ("case:Name", L("match case for one term (also ww: path: diacritics: regex:)")),
        ("nocase:<a b>", L("a modifier over a group")), ("file: / folder:", L("files only, folders only")),
        ("ext:pdf;docx", L("extensions")), ("size:>10mb", L("size with units; ranges size:1mb..5mb; words tiny, small, large…")),
        ("dm:today", L("modified today; also yesterday, thisweek, lastmonth, 2024, 2024-05, pastweek, last3days")),
        ("dc: da: rc:", L("created, last opened, recently changed")), ("pic: audio: video: doc: zip: exe:", L("kinds of files (macros)")),
        ("parent:/path", L("directly in a folder; ancestor: anywhere below")), ("empty:", L("empty folders")),
        ("content:text", L("text inside files, PDF and Office documents included (slow unless their text is remembered)")), ("width:>1920", L("picture width (reads each file)")),
        ("eachline:content:=TODO*", L("test each line on its own")), ("allstrings:content:\"red blue\"", L("every word must be found; multistring: any one of them")),
        ("tonumber:version:>2", L("compare text as a number; tointeger: hextonumber: tostring:size:*00")),
        ("deleted:today", L("put in the Trash today (items in the Trash)")), ("noreorder:", L("rows keep their places when files change")),
        ("spotlight:query", L("ask Spotlight's own index")), ("sort:size-descending", L("sort from the search; columns:name;size; view:thumbnails")),
        ("&quot: &vert: &excl: &lt: &gt: &sp:", L("literal \" | ! < > and space")),
    ]

    static let regex: [(String, String)] = [
        (".", L("any character")), ("\\d \\w \\s", L("digit, word character, space")), ("^ $", L("start, end of the name")),
        ("a* a+ a?", L("none or more, one or more, optional")), ("a{2,4}", L("2 to 4 times")), ("[abc] [^abc]", L("one of, none of")),
        ("(a|b)", L("group and alternatives (captures show as columns regex1, regex2…)")), ("\\.", L("a literal dot")),
        ("regex:^IMG_\\d+", L("one regex term; Search › Regular Expressions makes the whole search one expression")),
        ("ungreedy:regex:<.+>", L("quantifiers take as little as they can (dotall: and multiline: too)")),
    ]
}

// MARK: - Journal, undo history, omissions

struct UndoHistoryView: View {
    @ObservedObject var tool: SearchTool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if tool.undoLog.done.isEmpty && tool.undoLog.undone.isEmpty {
                Text(L("Renames, moves, copies and Trash moves made in File Search show here.")).foregroundStyle(.secondary)
            }
            List {
                ForEach(tool.undoLog.done.reversed()) { op in
                    HStack {
                        Text(op.title)
                        Spacer()
                        Text(op.date.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
                        Button(L("Undo to Here")) { tool.undo(through: op.id) }
                    }
                }
                if !tool.undoLog.undone.isEmpty {
                    Section(L("Undone")) { ForEach(tool.undoLog.undone.reversed()) { op in Text(op.title).foregroundStyle(.secondary) } }
                }
            }
            HStack {
                Button(L("Undo")) { tool.undo() }.disabled(!tool.undoLog.canUndo)
                Button(L("Redo")) { tool.redo() }.disabled(!tool.undoLog.canRedo)
                Spacer()
                Text(L("Undo never deletes: what a step created goes to the Trash.")).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(12)
    }
}

struct OmissionsView: View {
    @ObservedObject var tool: SearchTool
    @State private var pattern = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Hidden results stay in the index but don't show in searches (unless a search says noomissions:).")).font(.caption).foregroundStyle(.secondary)
            List {
                Section(L("Items")) {
                    ForEach(tool.omissions.paths, id: \.self) { p in row(p) }
                }
                Section(L("Patterns")) {
                    ForEach(tool.omissions.patterns, id: \.self) { p in row(p) }
                }
                if !tool.temporaryOmissions.isEmpty {
                    Section(L("Until quit")) {
                        ForEach(tool.temporaryOmissions.sorted(), id: \.self) { Text($0).foregroundStyle(.secondary) }
                        Button(L("Show Them Again")) { tool.clearTemporaryOmissions() }
                    }
                }
            }
            HStack {
                TextField(L("Pattern, such as *.tmp or a path with /"), text: $pattern)
                Button(L("Add")) {
                    guard !pattern.isEmpty else { return }
                    var o = tool.omissions; if !o.patterns.contains(pattern) { o.patterns.append(pattern) }; tool.setOmissions(o); pattern = ""
                }
            }
            HStack {
                Button(L("Import…")) {
                    if let u = System.chooseFiles(title: L("Choose a hidden-results file"), types: [.commaSeparatedText], folders: false).first, let d = try? Data(contentsOf: u) {
                        var o = tool.omissions; let add = Omissions.importCSV(d)
                        for p in add.paths { o.add(p) }; for p in add.patterns where !o.patterns.contains(p) { o.patterns.append(p) }
                        tool.setOmissions(o)
                    }
                }
                Button(L("Export…")) { if let u = System.chooseSaveURL(name: L("Hidden Results") + ".csv", type: .commaSeparatedText) { try? System.write(tool.omissions.exportCSV(), to: u) } }
                Spacer()
                Toggle(L("Hide them in searches"), isOn: Binding(get: { tool.settings.omissionsOn }, set: { v in tool.update { $0.omissionsOn = v } }))
            }
        }.padding(12)
    }

    func row(_ p: String) -> some View {
        HStack {
            Text(p).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button(L("Show Again")) { var o = tool.omissions; o.remove(p); tool.setOmissions(o) }.buttonStyle(.link)
        }
    }
}

// MARK: - File list editor

final class FileListEditorModel: ObservableObject {
    unowned let tool: SearchTool
    @Published var doc = FileListDocument()
    @Published var selection = Set<String>()
    @Published var message = ""
    init(tool: SearchTool) { self.tool = tool }

    var title: String { doc.url?.lastPathComponent ?? L("Untitled list") }

    func open(_ url: URL) {
        do { doc = FileListDocument(entries: try FileList.read(url), url: url) } catch { message = error.localizedDescription }
    }
    func openChosen() {
        guard confirmClose() else { return }
        if let u = System.chooseFiles(title: L("Open a file list"), folders: false).first { open(u) }
    }
    func newList() { guard confirmClose() else { return }; doc = FileListDocument() }
    func addItems() { let urls = System.chooseFiles(title: L("Add files and folders")); doc.add(urls.map(\.path)) }
    func merge() {
        for u in System.chooseFiles(title: L("Merge file lists"), folders: false) {
            if let e = try? FileList.read(u) { doc.merge(e) } else { message = Lf(L("“%@” isn't a file list."), u.lastPathComponent) }
        }
    }
    func remove() { doc.remove(selection); selection = [] }
    func removeDuplicates() {
        let n = doc.removeDuplicates()
        message = n == 0 ? L("No item is listed twice.") : Lf(L("Removed %d duplicate entries."), n)
    }
    func update() {
        let missing = doc.updateFromDisk()
        message = missing == 0 ? L("Sizes and dates read again.") : Lf(L("Read again; %d items aren't on this Mac now."), missing)
    }
    @discardableResult
    func save(as format: FileListFormat? = nil) -> Bool {
        var url = doc.url
        if url == nil || format != nil {
            guard let u = System.chooseSaveURL(name: (doc.url?.deletingPathExtension().lastPathComponent ?? L("File List")) + "." + (format ?? .efu).rawValue, type: nil) else { return false }
            url = u
        }
        guard let target = url else { return false }
        let f = format ?? FileListFormat.from(extension: target.pathExtension) ?? .efu
        do {
            try System.write(FileList.write(doc.entries, format: f), to: target)
            if f == .efu || format == nil { doc.url = target; doc.dirty = false }
            message = Lf(L("Saved %@."), target.lastPathComponent)
            return true
        } catch { message = error.localizedDescription; return false }
    }
    /// Unsaved changes: Save, Don't Save or Cancel.
    func confirmClose() -> Bool {
        guard doc.dirty else { return true }
        let a = System.ask("search.filelist.unsaved", title: Lf(L("Save changes to “%@”?"), title), text: L("Your changes are lost if you don't save them."),
                           buttons: [L("Save"), L("Don't Save"), L("Cancel")])
        switch a {
        case 0: return save()
        case 1: doc.dirty = false; return true
        default: return false
        }
    }
}

struct FileListEditorView: View {
    @ObservedObject var model: FileListEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WrapRow(spacing: 6) {
                Button(L("New")) { model.newList() }
                Button(L("Open…")) { model.openChosen() }
                Button(L("Add Files…")) { model.addItems() }
                Button(L("Merge…")) { model.merge() }
                Button(L("Remove")) { model.remove() }.disabled(model.selection.isEmpty)
                Button(L("Remove Duplicates")) { model.removeDuplicates() }
                Button(L("Update from Disk")) { model.update() }
                Menu(L("Export")) {
                    ForEach(FileListFormat.allCases.filter { $0 != .tsv }, id: \.self) { f in Button(f.title) { model.save(as: f) } }
                }.fixedSize()
                Button(L("Save")) { model.save() }.keyboardShortcut("s")
            }.controlSize(.small)
            Table(model.doc.entries, selection: $model.selection) {
                TableColumn(L("Path")) { e in Text(e.path).lineLimit(1).truncationMode(.middle) }
                TableColumn(L("Size")) { e in Text(e.isFolder ? "" : SizeText.format(e.size)) }.width(min: 60, ideal: 90)
                TableColumn(L("Date Modified")) { e in Text(e.modified?.formatted(date: .abbreviated, time: .shortened) ?? "") }.width(min: 100, ideal: 150)
            }
            HStack {
                Text(Lf(L("%d items"), model.doc.entries.count) + (model.doc.dirty ? " · " + L("not saved") : "")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(model.message).font(.caption).foregroundStyle(.secondary)
            }
        }.padding(12)
    }
}

extension FileListEntry: Identifiable { public var id: String { path } }
