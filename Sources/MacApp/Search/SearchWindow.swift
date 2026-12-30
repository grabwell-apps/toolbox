import AppKit
import Quartz
import QuickLookThumbnailing
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// What the sidebar shows (filters, bookmarks, folders) and changes.
final class SidebarModel: ObservableObject {
    @Published var filter: String?
    @Published var folderPath: String?
    @Published var subfolders = true
    @Published var browse: String?
    @Published var version = 0
}

/// One search window (one tab: tabs are windows grouped by macOS). Search box and filter on top, results as a list
/// or thumbnails, sidebar with filters, bookmarks and folders, a preview pane, and a status bar.
final class SearchWindowController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate,
                                    NSCollectionViewDataSource, NSCollectionViewDelegate, NSMenuDelegate, QuickLookSource,
                                    QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    unowned let tool: SearchTool
    let controller: SearchController
    let sidebar = SidebarModel()
    var quickLookItems: [URL] = []

    let searchField = NSSearchField()
    let filterPopup = NSPopUpButton()
    let backButton = NSButton()
    let forwardButton = NSButton()
    let table = ResultsTable()
    let tableScroll = NSScrollView()
    let grid = ThumbnailGrid()
    let gridScroll = NSScrollView()
    let statusLabel = NSTextField(labelWithString: "")
    let optionStack = NSStackView()
    let noteLabel = NSTextField(labelWithString: "")
    let split = NSSplitView()
    let sidebarHost: NSHostingView<AnyView>
    let previewBox = NSView()
    var previewView: NSView?
    private var noteTimer: DispatchWorkItem?
    private var previewTask: DispatchWorkItem?
    private var restoring = false
    private var keepPaths: Set<String> = []
    private var jump = TypeToJump()
    private var editingRow: Int?
    private var iconCache: [String: NSImage] = [:]
    private let thumbCache = NSCache<NSString, NSImage>()

    init(tool: SearchTool, state: SearchTabState, list: (URL, FileIndex)?) {
        self.tool = tool
        controller = SearchController(tool: tool, state: state, list: list)
        let side = SidebarView(window: nil, model: sidebar, tool: tool)
        sidebarHost = NSHostingView(rootView: AnyView(side))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: true)
        w.title = L("File Search")
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 560, height: 360)
        w.tabbingIdentifier = "grabwell.search"
        w.tabbingMode = .preferred
        w.collectionBehavior.insert(.fullScreenPrimary)
        super.init(window: w)
        w.delegate = self
        sidebarHost.rootView = AnyView(SidebarView(window: self, model: sidebar, tool: tool))
        sidebar.filter = state.filter
        build()
        controller.onChange = { [weak self] in self?.reload() }
        controller.runNow()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Building

    private func build() {
        guard let w = window else { return }
        let root = NSView()
        w.contentView = root

        // Top bar.
        for (b, sym, tip, sel) in [(backButton, "chevron.left", L("Back (⌘[)"), #selector(goBack)), (forwardButton, "chevron.right", L("Forward (⌘])"), #selector(goForward))] {
            b.image = NSImage(systemSymbolName: sym, accessibilityDescription: tip)
            b.bezelStyle = .texturedRounded
            b.toolTip = tip; b.target = self; b.action = sel
            b.setAccessibilityLabel(tip)
        }
        searchField.placeholderString = L("Search file names")
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.stringValue = controller.state.text
        searchField.setAccessibilityLabel(L("Search"))
        searchField.searchMenuTemplate = historyMenu()
        filterPopup.target = self
        filterPopup.action = #selector(filterChosen)
        filterPopup.setAccessibilityLabel(L("Filter"))
        let advanced = NSButton(image: NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: L("Advanced search"))!, target: self, action: #selector(showAdvanced))
        advanced.bezelStyle = .texturedRounded
        advanced.toolTip = L("Advanced search…")
        let top = NSStackView(views: [backButton, forwardButton, searchField, filterPopup, advanced])
        top.orientation = .horizontal
        top.spacing = 6
        top.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        filterPopup.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        // Results list.
        table.owner = self
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = tool.settings.alternateRows
        table.style = .fullWidth
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.columnAutoresizingStyle = .reverseSequentialColumnAutoresizingStyle
        table.doubleAction = #selector(doubleClicked)
        table.target = self
        table.action = #selector(clicked)
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: false)
        table.headerView?.menu = headerMenu()
        table.setAccessibilityLabel(L("Results"))
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.hasHorizontalScroller = true
        tableScroll.autohidesScrollers = true
        buildColumns()

        // Thumbnails.
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = 8; layout.minimumLineSpacing = 8
        layout.sectionInset = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        grid.collectionViewLayout = layout
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.owner = self
        grid.register(ThumbItem.self, forItemWithIdentifier: ThumbItem.id)
        grid.backgroundColors = [.textBackgroundColor]
        gridScroll.documentView = grid
        gridScroll.hasVerticalScroller = true
        gridScroll.autohidesScrollers = true

        // Status bar.
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        noteLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        noteLabel.textColor = .systemOrange
        noteLabel.lineBreakMode = .byTruncatingTail
        noteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        optionStack.orientation = .horizontal
        optionStack.spacing = 4
        let status = NSStackView(views: [statusLabel, noteLabel, NSView(), optionStack])
        status.orientation = .horizontal
        status.spacing = 8
        status.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)

        let resultsBox = NSView()
        for v in [tableScroll, gridScroll] {
            v.translatesAutoresizingMaskIntoConstraints = false
            resultsBox.addSubview(v)
            NSLayoutConstraint.activate([v.leadingAnchor.constraint(equalTo: resultsBox.leadingAnchor), v.trailingAnchor.constraint(equalTo: resultsBox.trailingAnchor),
                                         v.topAnchor.constraint(equalTo: resultsBox.topAnchor), v.bottomAnchor.constraint(equalTo: resultsBox.bottomAnchor)])
        }
        let center = NSStackView(views: [top, resultsBox, status])
        center.orientation = .vertical
        center.spacing = 0
        center.setHuggingPriority(.defaultLow, for: .horizontal)
        top.setContentHuggingPriority(.required, for: .vertical)
        status.setContentHuggingPriority(.required, for: .vertical)

        previewBox.wantsLayer = true
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(sidebarHost)
        split.addArrangedSubview(center)
        split.addArrangedSubview(previewBox)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 2)
        sidebarHost.widthAnchor.constraint(greaterThanOrEqualToConstant: 150).isActive = true
        previewBox.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        center.widthAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true
        split.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(split)
        NSLayoutConstraint.activate([split.leadingAnchor.constraint(equalTo: root.leadingAnchor), split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                                     split.topAnchor.constraint(equalTo: root.topAnchor), split.bottomAnchor.constraint(equalTo: root.bottomAnchor)])
        split.autosaveName = "Toolbox.search.split"
        rebuildFilterPopup()
        applyPanes()
    }

    /// Sidebar and preview follow the settings; sizes are kept by the split view.
    func applyPanes() {
        sidebarHost.isHidden = !(tool.settings.filterSidebar || tool.settings.folderSidebar)
        previewBox.isHidden = !tool.settings.previewShown && controller.parsed.view.preview != true
        if !sidebarHost.isHidden && sidebarHost.frame.width < 150 { split.setPosition(190, ofDividerAt: 0) }
        if !previewBox.isHidden, let w = window, previewBox.frame.width < 200 { split.setPosition(w.frame.width - 300, ofDividerAt: 1) }
        let thumbs = controller.state.view != .details
        tableScroll.isHidden = thumbs
        gridScroll.isHidden = !thumbs
        if thumbs, let l = grid.collectionViewLayout as? NSCollectionViewFlowLayout {
            let s = controller.state.view.thumbnailSize
            l.itemSize = NSSize(width: s + 16, height: s + 40)
        }
    }

    func buildColumns() {
        for c in table.tableColumns { table.removeTableColumn(c) }
        let widths: [String: CGFloat] = ["name": 280, "path": 320, "size": 90, "dm": 150, "dc": 150, "da": 150, "rc": 150, "ext": 60, "runcount": 60]
        // Dates never shrink below the width of a full date and time (BUG 26: "2026-…:22:11"); the window takes
        // the shrinking from the last column first, then the ones before it (reverse sequential).
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize * CGFloat(tool.settings.textScale) / 100)
        let dateWidth = ceil(("2026-12-31 23:59:59" as NSString).size(withAttributes: [.font: font]).width) + 14
        for id in controller.state.columns {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = ResultColumns.title(id)
            c.width = widths[id] ?? 130
            c.minWidth = 40
            if ResultColumns.isDate(id) { c.minWidth = dateWidth; c.width = max(c.width, dateWidth) }
            c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: !ResultColumns.isDate(id) && id != "size")
            if ResultColumns.isNumeric(id) { c.headerCell.alignment = .right }
            table.addTableColumn(c)
        }
        let s = controller.effectiveSort()
        table.sortDescriptors = [NSSortDescriptor(key: s.column, ascending: s.ascending)]
        table.autosaveName = nil
    }

    func rebuildFilterPopup() {
        filterPopup.removeAllItems()
        for f in tool.library.filters {
            if f.separator { filterPopup.menu?.addItem(.separator()); continue }
            filterPopup.addItem(withTitle: f.name)
            filterPopup.lastItem?.representedObject = f.id
        }
        filterPopup.menu?.addItem(.separator())
        filterPopup.addItem(withTitle: L("Organize Filters…"))
        filterPopup.lastItem?.representedObject = "__organize"
        let i = filterPopup.itemArray.firstIndex { ($0.representedObject as? String) == (controller.state.filter ?? "everything") } ?? 0
        filterPopup.selectItem(at: i)
    }

    func historyMenu() -> NSMenu {
        let m = NSMenu(title: L("Recent"))
        let recents = NSMenuItem(title: L("Recent Searches"), action: nil, keyEquivalent: "")
        recents.tag = Int(NSSearchField.recentsTitleMenuItemTag)
        m.addItem(recents)
        let r = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        r.tag = Int(NSSearchField.recentsMenuItemTag)
        m.addItem(r)
        let none = NSMenuItem(title: L("History is off (Settings › File Search › History)"), action: nil, keyEquivalent: "")
        none.tag = Int(NSSearchField.noRecentsMenuItemTag)
        m.addItem(none)
        m.addItem(.separator())
        let clear = NSMenuItem(title: L("Clear History"), action: nil, keyEquivalent: "")
        clear.tag = Int(NSSearchField.clearRecentsMenuItemTag)
        m.addItem(clear)
        return m
    }

    // MARK: Showing and closing

    func show(tabbingWith host: SearchWindowController?) {
        guard let w = window else { return }
        if System.selfTest { System.record("window search"); return }
        if let hw = host?.window, hw !== w { hw.addTabbedWindow(w, ordered: .above) }
        else if !w.isVisible { w.setFrameAutosaveName("Toolbox.search"); if w.frame.origin == .zero { w.center() } }
        System.bringToFront(w)
        if tool.settings.focusOnActivate { w.makeFirstResponder(searchField) }
    }

    /// Closes without asking (tool switched off, toggling).
    func closeQuietly() {
        window?.delegate = nil
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible, QLPreviewPanel.shared().dataSource === self { QLPreviewPanel.shared().orderOut(nil) }
        tool.windowClosed(self)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if tool.settings.focusOnActivate && window?.firstResponder === window { window?.makeFirstResponder(searchField) }
    }

    /// ⌘T: a new tab with the home search.
    override func newWindowForTab(_ sender: Any?) { tool.newWindow(nil, asTab: true) }

    // MARK: State in, state out

    func apply(_ s: SearchTabState) {
        controller.state = s
        searchField.stringValue = s.text
        sidebar.filter = s.filter
        rebuildFilterPopup()
        buildColumns()
        applyPanes()
        controller.runNow()
    }

    func setFilter(_ id: String) {
        controller.state.filter = id
        sidebar.filter = id
        rebuildFilterPopup()
        if let f = tool.library.filter(id) {
            if let m = f.match { controller.state.match = m }
            if let c = f.columns { controller.state.columns = c; buildColumns() }
            if let s = f.sort { controller.state.sort = s }
        }
        controller.runNow()
    }

    func libraryChanged() {
        rebuildFilterPopup()
        sidebar.version += 1
    }

    func select(path: String) {
        guard let row = controller.results.firstIndex(where: { i in controller.index.read { controller.index.path(i) } == path }) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        selectionChanged()
    }

    func statusChanged() { updateStatus() }

    // MARK: Reloading

    /// New results or settings: keeps the selection (by path) for live updates; a new search clears it unless the
    /// setting keeps it.
    func reload() {
        guard window != nil else { return }
        let before = Set(selectedItems.map { i in controller.index.read { controller.index.path(i) } })
        if controller.state.columns != table.tableColumns.map(\.identifier.rawValue) { buildColumns() }
        table.usesAlternatingRowBackgroundColors = tool.settings.alternateRows
        let scale = CGFloat(tool.settings.textScale) / 100
        table.rowHeight = max(17, 17 * scale + 3)
        applyPanes()
        if controller.state.view == .details { table.reloadData() } else { grid.reloadData() }
        if !before.isEmpty && (tool.settings.keepSelection || controller.busy == .idle) {
            var rows = IndexSet()
            let wanted = before
            controller.index.read {
                for (r, i) in controller.results.enumerated().prefix(200_000) where wanted.contains(controller.index.path(i)) { rows.insert(r) }
            }
            table.selectRowIndexes(rows, byExtendingSelection: false)
        }
        controller.selected = selectedItems
        updateTitle()
        updateStatus()
        backButton.isEnabled = !controller.nav.back.isEmpty
        forwardButton.isEnabled = !controller.nav.forward.isEmpty
    }

    func updateTitle() {
        let t = TextFormat.render(tool.settings.windowTitleFormat, ["search": controller.state.text, "app": L("File Search"),
                                                                   "count": String(controller.results.count),
                                                                   "filter": tool.library.filter(controller.state.filter)?.name ?? ""])
        window?.title = t.isEmpty ? L("File Search") : t
        if let list = controller.listURL { window?.title = list.lastPathComponent + " – " + L("File List") }
    }

    var statusText: String { statusLabel.stringValue }

    func updateStatus() {
        var parts = SearchController.countParts(resultsShown: controller.resultsShown, busy: controller.busy,
                                                count: controller.results.count, phase: tool.status.phase)
        let sel = selectedItems
        if sel.count == 1, let i = sel.first {
            let line = TextFormat.render(tool.settings.statusFormat, ["size": controller.value("size", i), "modified": controller.value("dm", i),
                                                                      "name": controller.name(i), "path": controller.value("path", i), "type": controller.value("type", i)])
            if !line.isEmpty { parts.append(line) }
        } else if sel.count > 1 {
            let total = controller.index.read { sel.reduce(Int64(0)) { $0 + controller.index.sizeOf($1) } }
            parts.append(Lf(L("%d selected, %@"), sel.count, SizeText.format(total, style: tool.settings.sizeStyle)))
        }
        if !jump.typed.isEmpty { parts.append(Lf(L("Jump to: %@"), jump.typed)) }
        if let f = controller.folderScope { parts.append(Lf(L("In %@"), (f.path as NSString).lastPathComponent)) }
        if tool.status.phase != .ready && controller.listURL == nil { parts.append(tool.status.line) }
        else if tool.status.updatesPaused { parts.append(L("Index updates paused")) }
        if let g = tool.gatherer.line { parts.append(g) }
        statusLabel.stringValue = parts.joined(separator: " · ")
        noteLabel.stringValue = controller.note
        // Options in use: double-click one to turn it off.
        optionStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (key, title) in controller.state.match.activeNames {
            let b = OptionButton(title: title) { [weak self] in self?.turnOff(key) }
            optionStack.addArrangedSubview(b)
        }
        if let f = tool.library.filter(controller.state.filter), f.id != "everything" {
            optionStack.addArrangedSubview(OptionButton(title: f.name) { [weak self] in self?.setFilter("everything") })
        }
        if let g = controller.grouping {
            let title = g.describe(columnTitle: ResultColumns.title(g.column))
                + (g.mode == .duplicates || g.mode == .duplicatesExceptFirst ? " · " + Lf(L("%d groups"), controller.groupCount) : "")
            let b = OptionButton(title: title, singleClick: true) { [weak self] in self?.controller.grouping = nil }
            b.toolTip = L("Click to show all results again")
            optionStack.addArrangedSubview(b)
        }
    }

    func turnOff(_ key: String) {
        controller.state.match.turnOff(key)
        controller.runNow()
    }

    func showNote(_ text: String) {
        controller.note = text
        noteLabel.stringValue = text
        noteTimer?.cancel()
        let t = DispatchWorkItem { [weak self] in
            guard let self, self.controller.note == text else { return }
            self.controller.note = ""; self.noteLabel.stringValue = ""
        }
        noteTimer = t
        if !System.selfTest { DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: t) }
    }

    // MARK: Search box

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchField else { return }
        let composing = (searchField.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if composing && tool.settings.compositionDelay > 0 { return }
        controller.setText(searchField.stringValue, composing: composing)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard control === searchField else { return false }
        switch sel {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            window?.makeFirstResponder(table)
            if table.selectedRow < 0 && !controller.results.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
            return true
        case #selector(NSResponder.insertNewline(_:)):
            returnInSearchBox()
            return true
        case #selector(NSResponder.insertTab(_:)):
            if let c = tool.history.completion(searchField.stringValue) { searchField.stringValue = c; controller.setText(c); return true }
            return false
        case #selector(NSResponder.deleteWordBackward(_:)):
            return false
        default:
            return false
        }
    }

    /// Return in the box: the search is remembered, and the item opened most (else the first) is selected.
    func returnInSearchBox() {
        controller.settle(saveHistory: true)
        searchField.recentSearches = tool.history.suggestions()
        guard let row = controller.mostRunRow() else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        window?.makeFirstResponder(table)
        selectionChanged()
    }

    @objc func filterChosen() {
        guard let id = filterPopup.selectedItem?.representedObject as? String else { return }
        if id == "__organize" { rebuildFilterPopup(); return SearchPanels.organizeFilters(tool) }
        setFilter(id)
    }

    @objc func goBack() { controller.goBack(); searchField.stringValue = controller.state.text }
    @objc func goForward() { controller.goForward(); searchField.stringValue = controller.state.text }
    @objc func showAdvanced() { SearchPanels.advanced(tool, window: self) }

    func focusSearch() { window?.makeFirstResponder(searchField) }

    // MARK: Table

    var selectedItems: [UInt32] {
        if controller.state.view != .details {
            return grid.selectionIndexPaths.map(\.item).sorted().compactMap { $0 < controller.results.count ? controller.results[$0] : nil }
        }
        return table.selectedRowIndexes.compactMap { $0 < controller.results.count ? controller.results[$0] : nil }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { controller.results.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let v = (tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("groupRow"), owner: nil) as? GroupRowView) ?? {
            let r = GroupRowView(); r.identifier = NSUserInterfaceItemIdentifier("groupRow"); return r
        }()
        v.lineColour = tool.settings.groupDividers && controller.groupStarts.contains(row) ? NSColor(hex: tool.settings.dividerColour) : nil
        v.needsDisplay = true
        return v
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn?.identifier.rawValue, row < controller.results.count else { return nil }
        let i = controller.results[row]
        let id = NSUserInterfaceItemIdentifier("cell." + (col == "name" ? "name" : "text"))
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? makeCell(id, withIcon: col == "name")
        let scale = CGFloat(tool.settings.textScale) / 100
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize * scale)
        let text = controller.value(col, i)
        cell.textField?.font = font
        cell.textField?.alignment = ResultColumns.isNumeric(col) ? .right : .natural
        let p = controller.parsed
        let highlightOn: Bool = tool.settings.highlight && !p.noHighlight && !p.highlights.isEmpty
        if (col == "name" || col == "path" || col == "fullpath") && highlightOn {
            // An attributed value brings its own line breaking: keep it on one line, shortened in the middle.
            let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingMiddle
            let a = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
            let colour = NSColor(hex: tool.settings.highlightColour)
            for r in Highlighter.ranges(in: text, terms: controller.parsed.highlights, matchCase: controller.state.match.matchCase) {
                a.addAttribute(.backgroundColor, value: colour.withAlphaComponent(0.45), range: r)
            }
            if col == "name" && (tool.settings.underline == .always || (tool.settings.underline == .hover && table.hoveredRow == row)) {
                a.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: a.length))
            }
            cell.textField?.attributedStringValue = a
        } else if col == "name" && (tool.settings.underline == .always || (tool.settings.underline == .hover && table.hoveredRow == row)) {
            let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingMiddle
            cell.textField?.attributedStringValue = NSAttributedString(string: text, attributes: [.font: font, .underlineStyle: NSUnderlineStyle.single.rawValue, .paragraphStyle: para])
        } else {
            cell.textField?.stringValue = text
        }
        // Dates and numbers lose their end, never their middle (BUG 26).
        cell.textField?.lineBreakMode = (col == "name" || col == "path" || col == "fullpath") ? .byTruncatingMiddle : .byTruncatingTail
        cell.textField?.toolTip = col == "name" || col == "path" || ResultColumns.isDate(col) ? text : nil
        if col == "name" { cell.imageView?.image = icon(for: i) }
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, withIcon: Bool) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let tf = NSTextField(labelWithString: "")
        tf.lineBreakMode = .byTruncatingMiddle
        tf.usesSingleLineMode = true
        tf.maximumNumberOfLines = 1
        tf.cell?.wraps = false
        tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.delegate = self
        cell.addSubview(tf)
        cell.textField = tf
        if withIcon {
            let iv = NSImageView()
            iv.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(iv)
            cell.imageView = iv
            NSLayoutConstraint.activate([iv.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                                         iv.widthAnchor.constraint(equalToConstant: 16), iv.heightAnchor.constraint(equalToConstant: 16),
                                         tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 4)])
        } else {
            tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
        }
        NSLayoutConstraint.activate([tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }

    func icon(for i: UInt32) -> NSImage {
        let (name, folder, pkg) = controller.index.read { (controller.index.name(i), controller.index.isFolder(i), controller.index.flagSet(i).contains(.package)) }
        let ext = folder && !pkg ? "/folder" : (name as NSString).pathExtension.lowercased()
        if pkg && ext == "app" && !System.selfTest { return NSWorkspace.shared.icon(forFile: controller.url(i).path) }
        if let c = iconCache[ext] { return c }
        let img: NSImage
        if ext == "/folder" { img = NSWorkspace.shared.icon(for: .folder) }
        else if let t = UTType(filenameExtension: ext) { img = NSWorkspace.shared.icon(for: t) }
        else { img = NSWorkspace.shared.icon(for: .data) }
        iconCache[ext] = img
        return img
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let key = tableView.sortDescriptors.first?.key, key != controller.state.sort.column || tableView.sortDescriptors.first?.ascending != controller.state.sort.ascending else { return }
        controller.sort(by: key)
        let s = controller.state.sort
        if tableView.sortDescriptors.first?.ascending != s.ascending { tableView.sortDescriptors = [NSSortDescriptor(key: s.column, ascending: s.ascending)] }
    }

    func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged() }

    func selectionChanged() {
        controller.selected = selectedItems
        updateStatus()
        schedulePreview()
        if QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible {
            quickLookItems = controller.urls(selectedItems)
            QLPreviewPanel.shared().reloadData()
        }
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? { nil }

    /// Letters typed in the list select the next name starting with them (cleared after a second).
    func typeToJump(_ s: String) {
        let typed = jump.type(s)
        let names = controller.results.prefix(100_000).map { controller.name($0) }
        let start = typed.count == 1 ? table.selectedRow + 1 : max(0, table.selectedRow)
        if let r = TypeToJump.find(typed, in: names, start: max(0, start)) {
            table.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
            table.scrollRowToVisible(r)
        }
        updateStatus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(self.table.lastTyped) >= 1 { self.jump.clear(); self.updateStatus() }
        }
    }

    @objc func clicked() {
        guard tool.settings.singleClickOpen, table.clickedRow >= 0, table.clickedColumn >= 0 else { return }
        open(selectedItems)
    }

    @objc func doubleClicked() {
        guard table.clickedRow >= 0, table.clickedRow < controller.results.count else { return }
        let i = controller.results[table.clickedRow]
        // Double-click in the Path column opens the folder that holds the item.
        if table.clickedColumn >= 0, table.tableColumns[table.clickedColumn].identifier.rawValue == "path" {
            System.openFolder(controller.url(i).deletingLastPathComponent(), selecting: controller.url(i), manager: tool.settings.externalFileManager)
            return
        }
        open([i])
    }

    func open(_ items: [UInt32]) {
        if controller.open(items) && tool.settings.closeAfterOpen { window?.performClose(nil) }
    }

    // Drag out, drop onto folders.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard row < controller.results.count else { return nil }
        return controller.url(controller.results[row]) as NSURL
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard op == .on, row < controller.results.count, controller.isFolder(controller.results[row]), !controller.isFileList else { return [] }
        return NSEvent.modifierFlags.contains(.option) ? .copy : .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty else { return false }
        let folder = controller.url(controller.results[row])
        tool.transfer(urls, to: folder, move: !NSEvent.modifierFlags.contains(.option))
        return true
    }

    // Rename in place.
    func beginRename() {
        guard selectedItems.count == 1, let i = selectedItems.first, !controller.isFileList, let row = controller.results.firstIndex(of: i),
              let col = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == "name" }),
              let cell = table.view(atColumn: col, row: row, makeIfNecessary: true) as? NSTableCellView, let tf = cell.textField else {
            return showNote(L("Select one item and show the Name column to rename it."))
        }
        editingRow = row
        tf.stringValue = controller.name(i)
        tf.isEditable = true
        tf.isBezeled = true
        window?.makeFirstResponder(tf)
        if let ed = tf.currentEditor() {
            ed.selectedRange = ResultAction.renameSelection(tf.stringValue, isFolder: controller.isFolder(i), stemOnly: tool.settings.renameSelectsStem)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let tf = obj.object as? NSTextField, tf !== searchField, let row = editingRow else { return }
        editingRow = nil
        tf.isEditable = false
        tf.isBezeled = false
        let moved = (obj.userInfo?["NSTextMovement"] as? Int) ?? 0
        guard moved != NSTextMovement.cancel.rawValue, row < controller.results.count else { return reload() }
        let i = controller.results[row]
        tool.rename(controller.url(i), to: tf.stringValue)
        window?.makeFirstResponder(table)
    }

    // MARK: Preview

    func schedulePreview() {
        guard !previewBox.isHidden else { return }
        previewTask?.cancel()
        let t = DispatchWorkItem { [weak self] in self?.updatePreview() }
        previewTask = t
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.1, Double(tool.settings.delay) / 1000), execute: t)
    }

    func updatePreview() {
        guard let i = selectedItems.first else { previewView?.removeFromSuperview(); previewView = nil; return }
        let url = controller.url(i)
        // File lists describe other disks: no previews unless asked for (opening a missing item would fail or wake a disk).
        if controller.isFileList && !tool.settings.thumbnailsInLists { return }
        if System.selfTest {
            let l = NSTextField(wrappingLabelWithString: url.lastPathComponent)
            setPreview(l)
            return
        }
        let ql = (previewView as? QLPreviewView) ?? QLPreviewView(frame: previewBox.bounds, style: .compact)!
        ql.previewItem = url as NSURL
        setPreview(ql)
    }

    private func setPreview(_ v: NSView) {
        if previewView !== v {
            previewView?.removeFromSuperview()
            v.frame = previewBox.bounds
            v.autoresizingMask = [.width, .height]
            previewBox.addSubview(v)
            previewView = v
        }
    }

    // MARK: Thumbnails

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { controller.results.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: ThumbItem.id, for: indexPath)
        guard let t = item as? ThumbItem, indexPath.item < controller.results.count else { return item }
        let i = controller.results[indexPath.item]
        t.label.stringValue = controller.name(i)
        let path = controller.index.read { controller.index.path(i) }
        t.path = path
        if let img = thumbCache.object(forKey: path as NSString) { t.image.image = img; return t }
        t.image.image = icon(for: i)
        if !System.selfTest && !(controller.isFileList && !tool.settings.thumbnailsInLists) {
            let size = CGSize(width: controller.state.view.thumbnailSize, height: controller.state.view.thumbnailSize)
            let scale = window?.backingScaleFactor ?? 2
            let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: size, scale: scale, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { [weak self, weak t] rep, _ in
                guard let rep else { return }
                let img = rep.nsImage
                DispatchQueue.main.async {
                    self?.thumbCache.setObject(img, forKey: path as NSString)
                    if t?.path == path { t?.image.image = img }
                }
            }
        }
        return t
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { selectionChanged() }

    /// ⌘ + scroll wheel changes the thumbnail size.
    func zoomThumbnails(_ delta: CGFloat) {
        let order: [ResultsView] = [.details, .medium, .large, .extraLarge]
        guard let k = order.firstIndex(of: controller.state.view) else { return }
        let next = delta > 0 ? min(order.count - 1, k + 1) : max(0, k - 1)
        setView(order[next])
    }

    func setView(_ v: ResultsView) {
        controller.state.view = v
        tool.update { $0.view = v }
        applyPanes()
        reload()
    }

    // MARK: Quick Look panel

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self; panel.delegate = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { quickLookItems.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { quickLookItems[index] as NSURL }

    func quickLook() {
        let items = selectedItems
        guard !items.isEmpty else { return }
        if controller.isFileList && !tool.settings.thumbnailsInLists { return showNote(L("Previews are off for file lists (Settings › File Search › Results).")) }
        System.quickLook(controller.urls(items), controller: self)
    }

    // MARK: Menus

    func headerMenu() -> NSMenu {
        let m = NSMenu(title: L("Columns"))
        m.delegate = self
        return m
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === table.headerView?.menu { fillHeaderMenu(menu) } else { fillContextMenu(menu) }
    }

    static let offeredColumns = ["name", "path", "size", "ext", "type", "dm", "dc", "da", "rc", "runcount", "dr", "attributes", "fullpath",
                                 "dimensions", "duration", "artist", "album", "title", "author", "pages", "version", "kind", "tags", "allocsize", "linecount"]

    func fillHeaderMenu(_ m: NSMenu) {
        let clicked = table.headerView.map { h -> String? in
            let p = h.convert(h.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
            let c = h.column(at: p)
            return c >= 0 ? table.tableColumns[c].identifier.rawValue : nil
        } ?? nil
        if let c = clicked {
            m.addItem(ClosureMenuItem(title: Lf(L("Search by “%@”"), ResultColumns.title(c))) { [weak self] in self?.searchByColumn(c) })
            let then = NSMenu()
            for col in controller.state.columns where col != controller.state.sort.column {
                then.addItem(ClosureMenuItem(title: ResultColumns.title(col)) { [weak self] in
                    guard let self else { return }
                    self.controller.state.sort.then = [SortSpec.SortKey(column: col, ascending: true)]
                    self.controller.runNow()
                })
            }
            let thenItem = NSMenuItem(title: L("Then Sort By"), action: nil, keyEquivalent: ""); thenItem.submenu = then
            m.addItem(thenItem)
            m.addItem(groupingItem(column: c))
            m.addItem(ClosureMenuItem(title: L("Remove This Column")) { [weak self] in
                guard let self else { return }
                self.controller.setColumns(self.controller.state.columns.filter { $0 != c })
            })
            m.addItem(.separator())
        }
        for col in Self.offeredColumns {
            let on = controller.state.columns.contains(col)
            let item = ClosureMenuItem(title: ResultColumns.title(col)) { [weak self] in
                guard let self else { return }
                var cols = self.controller.state.columns
                if on { cols.removeAll { $0 == col } } else { cols.append(col) }
                self.controller.setColumns(cols)
            }
            item.state = on ? .on : .off
            if !ResultColumns.isIndexed(col) { item.toolTip = L("Read from each file (slower)") }
            m.addItem(item)
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: L("Add Any Property…")) { [weak self] in
            guard let self, let name = System.askText("search.addcolumn", title: L("Add a column"), text: L("Type a property name, such as width, artist or sha256 (Help › File Search lists them)."), value: "") else { return }
            let n = name.trimmingCharacters(in: .whitespaces).lowercased()
            guard SearchFunctions.function(n) != nil || ResultColumns.isIndexed(n) else { return self.showNote(Lf(L("There is no property called “%@”."), n)) }
            self.controller.setColumns(self.controller.state.columns + [SearchFunctions.canonical(n) ?? n])
        })
        m.addItem(ClosureMenuItem(title: L("Reset Columns")) { [weak self] in self?.controller.setColumns(ResultColumns.defaults) })
    }

    /// Header menu › Duplicates by this column: duplicates, except the first, unique, distinct; which copy stands for
    /// a group; Show All Results.
    func groupingItem(column c: String) -> NSMenuItem {
        let sub = NSMenu()
        let current = controller.grouping
        for mode in ResultGrouping.Mode.allCases {
            let item = ClosureMenuItem(title: mode.title) { [weak self] in
                guard let self else { return }
                self.controller.grouping = ResultGrouping(mode: mode, column: c, pick: current?.pick ?? .first)
            }
            item.state = current?.mode == mode && current?.column == c ? .on : .off
            sub.addItem(item)
        }
        sub.addItem(.separator())
        let pickMenu = NSMenu()
        for pick in ResultGrouping.Pick.allCases {
            let item = ClosureMenuItem(title: pick.title) { [weak self] in
                guard let self else { return }
                var g = self.controller.grouping ?? ResultGrouping(mode: .distinct, column: c)
                g.pick = pick
                self.controller.grouping = g
            }
            item.state = (current?.pick ?? .first) == pick ? .on : .off
            pickMenu.addItem(item)
        }
        let pickItem = NSMenuItem(title: L("Copy That Stands for a Group"), action: nil, keyEquivalent: ""); pickItem.submenu = pickMenu
        sub.addItem(pickItem)
        if current != nil {
            sub.addItem(.separator())
            sub.addItem(ClosureMenuItem(title: L("Show All Results")) { [weak self] in self?.controller.grouping = nil })
        }
        let item = NSMenuItem(title: Lf(L("Duplicates by “%@”"), ResultColumns.title(c)), action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    func searchByColumn(_ c: String) {
        let prefix = c == "name" ? "name:" : (c == "path" ? "parent:" : c + ":")
        searchField.stringValue = (searchField.stringValue.isEmpty ? "" : searchField.stringValue + " ") + prefix
        controller.setText(searchField.stringValue)
        focusSearch()
        searchField.currentEditor()?.selectedRange = NSRange(location: (searchField.stringValue as NSString).length, length: 0)
    }

    func contextMenu() -> NSMenu {
        let m = NSMenu()
        m.delegate = self
        return m
    }

    func fillContextMenu(_ m: NSMenu) {
        let items = selectedItems
        guard !items.isEmpty else { return }
        let urls = controller.urls(items)
        let one = items.count == 1
        let folder = one && controller.isFolder(items[0])
        let list = controller.isFileList
        func add(_ title: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command], _ run: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, keyEquivalent: key, action: run)
            if !key.isEmpty { i.keyEquivalentModifierMask = mods }
            m.addItem(i)
        }
        add(L("Open")) { [weak self] in self?.open(items) }
        if one { add(L("Open With…")) { System.openWith(urls[0]) } }
        add(L("Show in Finder")) { [weak self] in self?.controller.reveal(items) }
        if folder { add(L("Search in This Folder")) { [weak self] in self?.controller.folderScope = (urls[0].path, true); self?.reload() } }
        add(L("Quick Look"), " ", []) { [weak self] in self?.quickLook() }
        m.addItem(.separator())
        add(L("Copy")) { [weak self] in self?.controller.copyFiles(items) }
        if !list { add(L("Cut")) { [weak self] in self?.controller.cutFiles(items) } }
        if !list && items.contains(where: controller.isFolder) { add(L("Paste")) { [weak self] in self?.controller.paste(into: items) } }
        add(L("Copy Full Path"), "c", [.command, .option]) { [weak self] in self?.controller.copyPaths(items, full: true) }
        add(L("Copy Folder Path")) { [weak self] in self?.controller.copyPaths(items, full: false) }
        add(L("Copy Name")) { [weak self] in self?.controller.copyNames(items) }
        add(L("Copy as CSV")) { [weak self] in self?.controller.copyTable(items, tsv: false) }
        add(L("Copy as TSV")) { [weak self] in self?.controller.copyTable(items, tsv: true) }
        if !list {
            m.addItem(.separator())
            if one { add(L("Rename")) { [weak self] in self?.beginRename() } }
            add(L("Move to Trash"), "\u{8}") { [weak self] in self?.tool.trash(urls) }
            add(L("Delete Immediately…"), "\u{8}", [.command, .option]) { [weak self] in self?.tool.deleteNow(urls) }
            add(L("Copy to Folder…")) { [weak self] in if let f = System.chooseFolder(title: L("Copy to")) { self?.tool.transfer(urls, to: f, move: false) } }
            add(L("Move to Folder…")) { [weak self] in if let f = System.chooseFolder(title: L("Move to")) { self?.tool.transfer(urls, to: f, move: true) } }
            add(L("Make Alias")) { [weak self] in self?.tool.makeAliases(urls) }
            add(L("Set File Dates…")) { [weak self] in if let self { SearchPanels.setDates(self.tool, urls: urls) } }
            if folder { add(L("Calculate Size")) { [weak self] in self?.calculateSize(urls[0]) } }
        }
        add(L("Get Info"), "i") { [weak self] in if let self { SearchPanels.info(self.tool, controller: self.controller, items: items) } }
        m.addItem(.separator())
        if one && !list {
            add(L("Set Run Count…")) { [weak self] in
                guard let self else { return }
                let cur = self.tool.runHistory.records[urls[0].path]?.count ?? 0
                if let t = System.askText("search.runcount", title: L("Run count"), text: L("How many times this item counts as opened (0 clears it)."), value: String(cur)), let n = Int(t) {
                    self.tool.setRunCount(urls[0].path, n)
                }
            }
        }
        add(L("Hide from Results")) { [weak self] in self?.tool.omit(urls.map(\.path), temporarily: false) }
        add(L("Hide Until Quit")) { [weak self] in self?.tool.omit(urls.map(\.path), temporarily: true) }
        if one {
            add(L("Search for This Name")) { [weak self] in
                guard let self else { return }
                let stem = (urls[0].lastPathComponent as NSString).deletingPathExtension
                self.searchField.stringValue = "\"\(stem)\""; self.controller.setText(self.searchField.stringValue)
            }
        }
        if !list { add(L("Read from Disk Again")) { [weak self] in self?.tool.readAgain(urls) } }
    }

    func calculateSize(_ url: URL) {
        showNote(Lf(L("Adding up “%@”…"), url.lastPathComponent))
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let size = System.folderSize(url, cancelled: { false })
            DispatchQueue.main.async { self?.showNote(Lf(L("“%@” holds %@."), url.lastPathComponent, SizeText.format(size, style: self?.tool.settings.sizeStyle ?? .decimal))) }
        }
    }

    // MARK: Responder actions (Edit and Search menus)

    @objc func undo(_ sender: Any?) { tool.undo() }
    @objc func redo(_ sender: Any?) { tool.redo() }
    @objc func performFindPanelAction(_ sender: Any?) { focusSearch() }

    func exportResults() {
        let items = controller.results
        guard !items.isEmpty else { return showNote(L("There are no results to export.")) }
        guard let url = System.chooseSaveURL(name: L("Search Results") + ".efu", type: nil) else { return }
        let format = FileListFormat.from(extension: url.pathExtension) ?? .efu
        let d = ResultsExport.export(items, index: controller.index, columns: controller.state.columns, format: format) { [unowned self] c, i in self.controller.value(c, i) }
        do { try System.write(d, to: url); showNote(Lf(L("Exported %d items to %@."), items.count, url.lastPathComponent)) }
        catch { showNote(error.localizedDescription) }
    }

    func selectFiles(folders: Bool?) {
        var rows = IndexSet()
        for (r, i) in controller.results.enumerated() {
            let f = controller.isFolder(i)
            if folders == nil || f == folders! { rows.insert(r) }
        }
        table.selectRowIndexes(rows, byExtendingSelection: false)
        selectionChanged()
    }

    func invertSelection() {
        var rows = IndexSet(integersIn: 0..<controller.results.count)
        rows.subtract(table.selectedRowIndexes)
        table.selectRowIndexes(rows, byExtendingSelection: false)
        selectionChanged()
    }
}

// MARK: - Results list

/// The results table: keys (Return opens, Space previews, ⌘⌫ Trash, letters jump), the right-click menu, hover
/// highlight and the extra mouse buttons (back and forward).
final class ResultsTable: NSTableView {
    weak var owner: SearchWindowController?
    var hoveredRow = -1
    var lastTyped = Date.distantPast
    private var tracking: NSTrackingArea?

    override func keyDown(with e: NSEvent) {
        guard let o = owner else { return super.keyDown(with: e) }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        switch e.keyCode {
        case 36, 76: o.open(o.selectedItems)                              // Return
        case 49 where mods.isEmpty: o.quickLook()                          // Space
        case 51 where mods == [.command]: o.tool.trash(o.controller.urls(o.selectedItems))
        case 51 where mods == [.command, .option]: o.tool.deleteNow(o.controller.urls(o.selectedItems))
        case 120 where mods.isEmpty: o.beginRename()                       // F2
        default:
            if mods.isEmpty || mods == [.shift], let s = e.characters, s.count == 1, s.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || CharacterSet.punctuationCharacters.contains($0) }) {
                lastTyped = Date()
                o.typeToJump(s)
            } else {
                super.keyDown(with: e)
            }
        }
    }

    @objc func copy(_ sender: Any?) { owner.map { $0.controller.copyFiles($0.selectedItems) } }
    @objc func cut(_ sender: Any?) { owner.map { $0.controller.cutFiles($0.selectedItems) } }
    @objc func paste(_ sender: Any?) { owner.map { $0.controller.paste(into: $0.selectedItems) } }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0 && !selectedRowIndexes.contains(row) { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        return owner?.contextMenu()
    }

    override func otherMouseDown(with e: NSEvent) {
        if e.buttonNumber == 3 { owner?.goBack(); return }
        if e.buttonNumber == 4 { owner?.goForward(); return }
        super.otherMouseDown(with: e)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with e: NSEvent) {
        guard let o = owner, o.tool.settings.hoverHighlight || o.tool.settings.singleClickOpen || o.tool.settings.underline == .hover else { return }
        let r = row(at: convert(e.locationInWindow, from: nil))
        guard r != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = r
        // Single-click mode selects what the pointer is over.
        if o.tool.settings.singleClickOpen && r >= 0 { selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false) }
        for x in [old, r] where x >= 0 && x < numberOfRows { reloadData(forRowIndexes: IndexSet(integer: x), columnIndexes: IndexSet(integersIn: 0..<numberOfColumns)) }
    }

    override func mouseExited(with e: NSEvent) {
        let old = hoveredRow
        hoveredRow = -1
        if old >= 0 && old < numberOfRows { reloadData(forRowIndexes: IndexSet(integer: old), columnIndexes: IndexSet(integersIn: 0..<numberOfColumns)) }
    }

    override func drawRow(_ row: Int, clipRect: NSRect) {
        if row == hoveredRow, owner?.tool.settings.hoverHighlight == true, !selectedRowIndexes.contains(row) {
            NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
            rect(ofRow: row).fill()
        }
        super.drawRow(row, clipRect: clipRect)
    }
}

/// A results row that can draw a line along its top (the first row of a group of duplicates by a column).
final class GroupRowView: NSTableRowView {
    var lineColour: NSColor?
    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard let c = lineColour else { return }
        c.setFill()
        NSRect(x: bounds.minX, y: isFlipped ? bounds.minY : bounds.maxY - 2, width: bounds.width, height: 2).fill()
    }
}

/// Thumbnails grid: ⌘ + scroll wheel changes the size; same keys as the list.
final class ThumbnailGrid: NSCollectionView {
    weak var owner: SearchWindowController?
    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.command), abs(e.scrollingDeltaY) > 0.5 { owner?.zoomThumbnails(e.scrollingDeltaY); return }
        super.scrollWheel(with: e)
    }
    override func keyDown(with e: NSEvent) {
        guard let o = owner else { return super.keyDown(with: e) }
        switch e.keyCode {
        case 36, 76: o.open(o.selectedItems)
        case 49: o.quickLook()
        default: super.keyDown(with: e)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? { owner?.contextMenu() }
}

final class ThumbItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("thumb")
    let image = NSImageView()
    let label = NSTextField(labelWithString: "")
    var path = ""
    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 6
        image.imageScaling = .scaleProportionallyUpOrDown
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for s in [image, label] as [NSView] { s.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(s) }
        NSLayoutConstraint.activate([image.topAnchor.constraint(equalTo: v.topAnchor, constant: 4), image.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
                                     image.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -4), image.bottomAnchor.constraint(equalTo: label.topAnchor, constant: -4),
                                     label.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 2), label.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -2),
                                     label.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -4), label.heightAnchor.constraint(equalToConstant: 16)])
        view = v
    }
    override var isSelected: Bool {
        didSet { view.layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor : nil }
    }
}

/// A status-bar label for an option in use: double-click turns it off.
final class OptionButton: NSButton {
    private let off: () -> Void
    private let singleClick: Bool
    init(title: String, singleClick: Bool = false, off: @escaping () -> Void) {
        self.off = off
        self.singleClick = singleClick
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .inline
        controlSize = .small
        font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        toolTip = singleClick ? L("Click to turn this off") : L("Double-click to turn this off")
        setAccessibilityLabel(String(format: singleClick ? L("%@ is on. Click to turn it off.") : L("%@ is on. Double-click to turn it off."), title))
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func mouseDown(with e: NSEvent) { if e.clickCount == 2 || singleClick { off() } }
    func turnOff() { off() }
}
