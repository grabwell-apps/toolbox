import AppKit
import SwiftUI
import ToolboxCore

/// A column of a diagnostics table.
struct DiagColumn: Equatable {
    var id: String
    var title: String
    var width: Double
    var numeric = false
}

/// What a table shows, handed to `DiagTable` (rebuilt on every refresh).
struct DiagTableData {
    var columns: [DiagColumn]
    var count: Int
    var version: Int
    /// Stable id of each row (selection survives refreshes).
    var rowID: (Int) -> String
    var text: (Int, String) -> String
    var tooltip: ((Int, String) -> String?)?
    var background: ((Int) -> NSColor?)?
    var textColor: ((Int) -> NSColor?)?
    /// 0…1 shading for a numeric cell.
    var heat: ((Int, String) -> Double)?
    /// Indent level of the first column, and whether the row has children (tree views).
    var indent: ((Int) -> (level: Int, children: Bool, open: Bool))?
    /// A small icon before the first column's text.
    var icon: ((Int) -> NSImage?)? = nil
    /// Draw guide lines for each tree level in the indent.
    var treeLines = false
    var sortColumn: String?
    var ascending = false
    var gridLines = false
    var stripes = true
}

/// An NSTableView for the diagnostics windows: column click sorts (again reverses), columns resize and move, type to
/// select by the first column, tooltips for cut-off cells, right-click menus, double-click, and tree indentation with
/// a disclosure arrow.
struct DiagTable: NSViewRepresentable {
    var data: DiagTableData
    @Binding var selection: Set<String>
    var onSort: ((String) -> Void)? = nil
    var onDoubleClick: ((Int) -> Void)? = nil
    var onToggle: ((Int) -> Void)? = nil
    var menu: ((Int) -> NSMenu?)? = nil
    var onColumnsChanged: (([String], [String: Double]) -> Void)? = nil
    var allowsMultiple = true
    /// Space in the list (the process and connection windows pause with it).
    var onSpace: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let t = ClickTable()
        t.coordinator = context.coordinator
        t.usesAlternatingRowBackgroundColors = data.stripes
        t.allowsMultipleSelection = allowsMultiple
        t.allowsColumnReordering = true
        t.allowsColumnResizing = true
        t.columnAutoresizingStyle = .noColumnAutoresizing
        t.rowHeight = 20
        t.intercellSpacing = NSSize(width: 6, height: 1)
        t.style = .fullWidth
        t.dataSource = context.coordinator
        t.delegate = context.coordinator
        t.target = context.coordinator
        t.doubleAction = #selector(Coordinator.doubleClicked)
        t.action = #selector(Coordinator.clicked)
        t.menu = NSMenu()
        t.menu?.delegate = context.coordinator
        scroll.documentView = t
        context.coordinator.table = t
        context.coordinator.apply(data, force: true)
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.scheduleApply()
    }

    final class ClickTable: NSTableView {
        weak var coordinator: Coordinator?
        override func keyDown(with event: NSEvent) {
            // Return opens, Space is left to the window (pause), the rest is type-to-select.
            if event.keyCode == 36, selectedRow >= 0 { coordinator?.parent.onDoubleClick?(selectedRow); return }
            if event.keyCode == 49, let f = coordinator?.parent.onSpace { f(); return }
            super.keyDown(with: event)
        }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var parent: DiagTable
        weak var table: NSTableView?
        private var columns: [DiagColumn] = []
        private var version = -1
        private var applying = false
        private var scheduled = false
        init(_ p: DiagTable) { parent = p }

        /// SwiftUI can update the view while the table is inside one of its own delegate calls; reloading there is
        /// re-entrant, so the reload waits for the next turn of the run loop (several updates make one reload).
        func scheduleApply() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.apply(self.parent.data, force: false)
            }
        }

        func apply(_ d: DiagTableData, force: Bool) {
            guard let t = table else { return }
            applying = true
            defer { applying = false }
            if force || d.columns.map(\.id) != columns.map(\.id) || d.columns.map(\.title) != columns.map(\.title) {
                for c in t.tableColumns { t.removeTableColumn(c) }
                for c in d.columns {
                    let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.id))
                    col.title = c.title
                    col.width = c.width
                    col.minWidth = 30
                    col.headerCell.alignment = c.numeric ? .right : .left
                    col.sortDescriptorPrototype = NSSortDescriptor(key: c.id, ascending: true)
                    t.addTableColumn(col)
                }
                columns = d.columns
            }
            t.gridStyleMask = d.gridLines ? [.solidVerticalGridLineMask, .solidHorizontalGridLineMask] : []
            t.usesAlternatingRowBackgroundColors = d.stripes
            for c in t.tableColumns {
                let on = c.identifier.rawValue == d.sortColumn
                t.setIndicatorImage(on ? NSImage(named: d.ascending ? "NSAscendingSortIndicator" : "NSDescendingSortIndicator") : nil, in: c)
            }
            if force || d.version != version {
                version = d.version
                t.reloadData()
                let want = parent.selection
                var set = IndexSet()
                for i in 0..<d.count where want.contains(d.rowID(i)) { set.insert(i) }
                t.selectRowIndexes(set, byExtendingSelection: false)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { parent.data.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let col = tableColumn, row < parent.data.count else { return nil }
            let id = col.identifier.rawValue
            let cell = (tableView.makeView(withIdentifier: col.identifier, owner: nil) as? CellView) ?? CellView(identifier: col.identifier)
            let numeric = columns.first { $0.id == id }?.numeric ?? false
            var text = parent.data.text(row, id)
            var indent: CGFloat = 0
            var levels = 0
            let first = id == columns.first?.id
            let icon = first ? parent.data.icon?(row) : nil
            var arrow: String?
            if first, let ind = parent.data.indent?(row) {
                indent = CGFloat(ind.level) * 14
                levels = parent.data.treeLines ? ind.level : 0
                if icon == nil { text = (ind.children ? (ind.open ? "▾ " : "▸ ") : "   ") + text }
                else { arrow = ind.children ? (ind.open ? "▾" : "▸") : "" }
            }
            cell.set(text: text, numeric: numeric, indent: indent, color: parent.data.textColor?(row),
                     heat: numeric ? (parent.data.heat?(row, id) ?? 0) : 0, icon: icon, arrow: arrow, guides: levels)
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let v = TintRow()
            v.tint = row < parent.data.count ? parent.data.background?(row) : nil
            return v
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            guard let first = columns.first, tableColumn?.identifier.rawValue == first.id else { return nil }
            return parent.data.text(row, first.id)
        }

        func tableView(_ tableView: NSTableView, toolTipFor cell: NSCell, rect: NSRectPointer, tableColumn: NSTableColumn?, row: Int, mouseLocation: NSPoint) -> String {
            guard let id = tableColumn?.identifier.rawValue else { return "" }
            return parent.data.tooltip?(row, id) ?? parent.data.text(row, id)
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !applying, let key = tableView.sortDescriptors.first?.key else { return }
            parent.onSort?(key)
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !applying, let t = table else { return }
            let ids = Set(t.selectedRowIndexes.filter { $0 < parent.data.count }.map { parent.data.rowID($0) })
            if ids != parent.selection { DispatchQueue.main.async { self.parent.selection = ids } }
        }

        func tableViewColumnDidResize(_ notification: Notification) { columnsChanged() }
        func tableViewColumnDidMove(_ notification: Notification) { columnsChanged() }
        private func columnsChanged() {
            guard !applying, let t = table else { return }
            let order = t.tableColumns.map(\.identifier.rawValue)
            let widths = Dictionary(uniqueKeysWithValues: t.tableColumns.map { ($0.identifier.rawValue, Double($0.width)) })
            // Saved after the table finishes its own layout (saving inside it would reload the table re-entrantly).
            DispatchQueue.main.async { [weak self] in self?.parent.onColumnsChanged?(order, widths) }
        }

        @objc func doubleClicked() {
            guard let t = table, t.clickedRow >= 0 else { return }
            parent.onDoubleClick?(t.clickedRow)
        }

        @objc func clicked() {
            guard let t = table, t.clickedRow >= 0, t.clickedColumn == 0, let ind = parent.data.indent?(t.clickedRow), ind.children else { return }
            // A click on the arrow opens or closes the branch.
            let rect = t.frameOfCell(atColumn: 0, row: t.clickedRow)
            let point = t.convert(t.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
            if point.x - rect.minX < CGFloat(ind.level) * 14 + 18 { parent.onToggle?(t.clickedRow) }
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let t = table, t.clickedRow >= 0 else { return }
            if !t.selectedRowIndexes.contains(t.clickedRow) { t.selectRowIndexes([t.clickedRow], byExtendingSelection: false) }
            guard let m = parent.menu?(t.clickedRow) else { return }
            for item in m.items { m.removeItem(item); menu.addItem(item) }
        }
    }

    final class TintRow: NSTableRowView {
        var tint: NSColor?
        override func drawBackground(in dirtyRect: NSRect) {
            super.drawBackground(in: dirtyRect)
            if let tint, !isSelected { tint.setFill(); bounds.fill() }
        }
    }

    final class CellView: NSTableCellView {
        let label = NSTextField(labelWithString: "")
        let picture = NSImageView()
        let arrowLabel = NSTextField(labelWithString: "")
        var heat: CGFloat = 0
        var guides = 0
        var leading: NSLayoutConstraint!
        var pictureLeading: NSLayoutConstraint!
        var arrowLeading: NSLayoutConstraint!
        init(identifier: NSUserInterfaceItemIdentifier) {
            super.init(frame: .zero)
            self.identifier = identifier
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize + 1)
            addSubview(label)
            arrowLabel.translatesAutoresizingMaskIntoConstraints = false
            arrowLabel.font = label.font
            addSubview(arrowLabel)
            arrowLeading = arrowLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2)
            NSLayoutConstraint.activate([arrowLeading, arrowLabel.centerYAnchor.constraint(equalTo: centerYAnchor)])
            picture.translatesAutoresizingMaskIntoConstraints = false
            picture.imageScaling = .scaleProportionallyDown
            addSubview(picture)
            leading = label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2)
            pictureLeading = picture.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2)
            NSLayoutConstraint.activate([leading, label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2), label.centerYAnchor.constraint(equalTo: centerYAnchor),
                                         pictureLeading, picture.centerYAnchor.constraint(equalTo: centerYAnchor), picture.widthAnchor.constraint(equalToConstant: 16), picture.heightAnchor.constraint(equalToConstant: 16)])
            textField = label
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        func set(text: String, numeric: Bool, indent: CGFloat, color: NSColor?, heat h: Double, icon: NSImage? = nil, arrow: String? = nil, guides g: Int = 0) {
            arrowLabel.stringValue = arrow ?? ""
            arrowLabel.isHidden = arrow == nil
            arrowLeading.constant = 2 + indent
            picture.image = icon
            picture.isHidden = icon == nil
            guides = g
            label.stringValue = text
            label.alignment = numeric ? .right : .left
            label.font = numeric ? NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .regular) : NSFont.systemFont(ofSize: NSFont.smallSystemFontSize + 1)
            label.textColor = color ?? .labelColor
            // The tree arrow comes first, then the icon, then the name.
            let arrowWidth: CGFloat = arrow == nil ? 0 : 13
            pictureLeading.constant = 2 + indent + arrowWidth
            leading.constant = 2 + indent + arrowWidth + (icon == nil ? 0 : 20)
            heat = CGFloat(h)
            needsDisplay = true
        }
        override func draw(_ dirtyRect: NSRect) {
            if heat > 0 { NSColor.systemOrange.withAlphaComponent(0.12 + heat * 0.45).setFill(); bounds.insetBy(dx: -2, dy: 0).fill() }
            if guides > 0 {
                NSColor.tertiaryLabelColor.setFill()
                for k in 0..<guides { NSRect(x: 6 + CGFloat(k) * 14, y: 0, width: 1, height: bounds.height).fill() }
            }
            super.draw(dirtyRect)
        }
    }
}

/// A line graph of a history, with an optional second series; hovering shows the value and note at that moment.
struct HistoryGraph: View {
    var history: History
    var second: History? = nil
    var maximum: Double? = nil
    var color: Color = .accentColor
    var secondColor: Color = .red
    var format: (Double) -> String = { String(format: "%.0f", $0) }
    @State private var hover: CGFloat?

    var body: some View {
        GeometryReader { g in
            let top = max(maximum ?? max(history.peak, second?.peak ?? 0, 1), 0.0001)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.04))
                path(history, top, g.size).fill(color.opacity(0.18))
                line(history, top, g.size).stroke(color, lineWidth: 1.2)
                if let s = second { line(s, top, g.size).stroke(secondColor, lineWidth: 1.2) }
                if let x = hover, let p = history.point(at: Double(x / max(1, g.size.width))) {
                    Rectangle().fill(Color.primary.opacity(0.3)).frame(width: 1).offset(x: x)
                    Text(p.note.isEmpty ? format(p.value) : "\(format(p.value)) — \(p.note)")
                        .font(.caption2).padding(3).background(RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                        .offset(x: min(max(0, x - 40), max(0, g.size.width - 160)), y: 2)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let p) = phase { hover = p.x } else { hover = nil }
            }
        }
    }

    func points(_ h: History, _ top: Double, _ size: CGSize) -> [CGPoint] {
        let n = h.capacity
        let start = n - h.values.count
        return h.values.enumerated().map { i, v in
            CGPoint(x: size.width * CGFloat(start + i) / CGFloat(max(1, n - 1)), y: size.height - size.height * CGFloat(min(1, v / top)))
        }
    }
    func line(_ h: History, _ top: Double, _ size: CGSize) -> Path {
        Path { p in let pts = points(h, top, size); if let f = pts.first { p.move(to: f); pts.dropFirst().forEach { p.addLine(to: $0) } } }
    }
    func path(_ h: History, _ top: Double, _ size: CGSize) -> Path {
        Path { p in
            let pts = points(h, top, size)
            guard let f = pts.first, let l = pts.last else { return }
            p.move(to: CGPoint(x: f.x, y: size.height)); pts.forEach { p.addLine(to: $0) }; p.addLine(to: CGPoint(x: l.x, y: size.height)); p.closeSubpath()
        }
    }
}

/// A horizontal bar for a share (0…1), coloured by level.
struct ShareBar: View {
    var value: Double
    var warnAt = 0.75
    var badAt = 0.9
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(value >= badAt ? Color.red : value >= warnAt ? Color.orange : Color.green).frame(width: g.size.width * CGFloat(min(1, max(0, value))))
            }
        }.frame(height: 6)
    }
}

/// Label: value rows that wrap their values.
struct InfoRows: View {
    var rows: [(String, String)]
    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            ForEach(Array(rows.filter { !$0.1.isEmpty }.enumerated()), id: \.offset) { _, r in
                GridRow {
                    Text(r.0).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Text(r.1).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.font(.callout)
    }
}

/// The empty state with a large refresh symbol (also a button).
struct EmptyState: View {
    var symbol = "arrow.clockwise"
    var title: String
    var detail = ""
    var action: (() -> Void)?
    var body: some View {
        VStack(spacing: 10) {
            if let action { Button(action: action) { Image(systemName: symbol).font(.system(size: 40)) }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(L("Reload")) }
            else { Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(.secondary) }
            Text(title).font(.title3)
            if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).padding()
    }
}

/// Menus built from closures.
func menuOf(_ items: [(String, () -> Void)?]) -> NSMenu {
    let m = NSMenu()
    m.autoenablesItems = false
    for i in items {
        if let i { m.addItem(ClosureMenuItem(title: i.0, action: i.1)) } else { m.addItem(.separator()) }
    }
    return m
}

/// Is the app showing in dark mode (for the row colours)?
var appIsDark: Bool { NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
