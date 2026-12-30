import AppKit
import SwiftUI
import ToolboxCore

extension DupColour {
    var color: Color {
        switch self {
        case .blue: return .blue; case .green: return .green; case .orange: return .orange
        case .red: return .red; case .purple: return .purple; case .grey: return .gray
        }
    }
}

extension DupSession {
    /// Columns beyond the ones every row shows (name, folder, size, date, match).
    var extraColumns: [DupResults.Column] {
        settings.columns(for: results.mode).filter { ![.name, .folder, .size, .modified, .match].contains($0) }
    }
    func toggleColumn(_ c: DupResults.Column) {
        let mode = results.mode
        update { s in
            var cols = s.columns(for: mode)
            if let i = cols.firstIndex(of: c) { cols.remove(at: i) } else { cols.append(c) }
            s.columns[mode.rawValue] = cols
        }
    }
    func resetColumns() { let mode = results.mode; update { $0.columns[mode.rawValue] = nil } }
}

/// Heads of the extra columns; right-click chooses them.
struct DupColumnHeader: View {
    @ObservedObject var session: DupSession
    static func width(_ c: DupResults.Column) -> CGFloat {
        switch c {
        case .title, .artist, .album, .genre, .kind, .words: return 100
        case .dimensions, .taken: return 110
        default: return 64
        }
    }
    var body: some View {
        let extra = session.extraColumns
        HStack(spacing: 8) {
            Text(L("Name")).padding(.leading, 30)
            Spacer()
            Text(L("Size")); Text(L("Modified")).frame(width: 80, alignment: .trailing)
            ForEach(extra, id: \.self) { c in Text(c.title).lineLimit(1).frame(width: DupColumnHeader.width(c), alignment: .trailing) }
        }
        .font(.caption.bold()).foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 3)
        .contentShape(Rectangle())
        .contextMenu { DupColumnMenu(session: session) }
        .help(L("Right-click to choose columns"))
    }
}

struct DupColumnMenu: View {
    @ObservedObject var session: DupSession
    var body: some View {
        Menu(L("Columns")) {
            let cols = session.settings.columns(for: session.results.mode)
            ForEach(DupResults.Column.allCases.filter { ![.name, .folder, .size, .modified, .match].contains($0) }, id: \.self) { c in
                Button((cols.contains(c) ? "✓ " : "") + c.title) { session.toggleColumn(c) }
            }
            Divider()
            Button(L("Reset Columns")) { session.resetColumns() }
        }
    }
}

/// Results as a grid of thumbnails, one block per group with the kept copy first.
struct DupGridView: View {
    @ObservedObject var session: DupSession
    let rows: [DupResults.Row]
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 180), spacing: 10)], spacing: 10) {
                ForEach(rows, id: \.file) { row in DupThumb(session: session, row: row) }
            }.padding(10)
        }
    }
}

struct DupThumb: View {
    @ObservedObject var session: DupSession
    let row: DupResults.Row
    @State private var image: NSImage?
    var body: some View {
        if row.file < session.results.files.count { content }
    }
    @ViewBuilder var content: some View {
        let r = session.results
        let f = r.files[row.file]
        let picked = session.selection.contains(row.file)
        VStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                Group {
                    if let image { Image(nsImage: image).resizable().scaledToFit() }
                    else { Image(nsImage: NSWorkspace.shared.icon(forFile: f.path)).resizable().scaledToFit().padding(18) }
                }
                .frame(width: 120, height: 96)
                if row.isKept { Image(systemName: "checkmark.seal.fill").foregroundStyle(session.settings.keptColour.color).padding(4) }
                else {
                    Toggle("", isOn: Binding(get: { r.marked.contains(row.file) }, set: { _ in session.toggle(row.file) })).labelsHidden().padding(4)
                }
            }
            Text(f.name).font(.caption).lineLimit(1).truncationMode(.middle)
            Text(session.size(f.size)).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8).fill(picked ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(row.isKept ? session.settings.keptColour.color.opacity(0.6) : .clear))
        .onTapGesture { session.selection = [row.file] }
        .onAppear { System.thumbnail(URL(fileURLWithPath: f.path), size: 120) { image = $0 } }
        .help(f.path)
    }
}

/// What the duplicate finder removed: Put Back one file or all of them.
struct DupRemovedView: View {
    @ObservedObject var session: DupSession
    @State private var picked = Set<String>()
    var body: some View {
        let log = session.tool.state.removed
        VStack(alignment: .leading, spacing: 0) {
            Text(log.summary).font(.headline).padding(12)
            Divider()
            List(selection: $picked) {
                ForEach(log.entries.reversed()) { e in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text((e.original as NSString).lastPathComponent).lineLimit(1)
                            Text((e.original as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        if !e.canPutBack { Text(e.network ? L("network file: can't come back") : L("deleted: can't come back")).font(.caption).foregroundStyle(.orange) }
                        Text(session.size(e.size)).monospacedDigit().foregroundStyle(.secondary)
                        Text(e.date.formatted(date: .numeric, time: .shortened)).font(.caption).foregroundStyle(.secondary).frame(width: 120, alignment: .trailing)
                    }.tag(e.id)
                }
            }
            Divider()
            HStack {
                Button(L("Clear List")) { session.tool.state.removed = DupRemovalLog(); session.tool.saveState(); session.objectWillChange.send() }
                Spacer()
                Button(L("Put Back")) { session.putBack(log.entries.filter { picked.contains($0.id) }, confirmed: true); picked = [] }.disabled(picked.isEmpty)
                Button(L("Put Back All…")) { session.putBack(log.entries) }.disabled(!log.entries.contains(where: \.canPutBack))
                Button(L("Done")) { session.showRemoved = false }.keyboardShortcut(.defaultAction)
            }.padding(10)
        }
        .frame(minWidth: 560, idealWidth: 680, minHeight: 320, idealHeight: 440)
    }
}

/// Keyboard shortcuts of the duplicate finder (hidden buttons; the menus show the same commands).
struct DupKeyCommands: View {
    @ObservedObject var session: DupSession
    var body: some View {
        ZStack {
            Button("") { session.scan() }.keyboardShortcut("r", modifiers: .command)
            Button("") { session.cancel() }.keyboardShortcut(".", modifiers: .command)
            Button("") { session.markAll() }.keyboardShortcut("a", modifiers: [.command, .shift])
            Button("") { session.markNone() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("") { session.invert() }.keyboardShortcut("i", modifiers: [.command, .shift])
            Button("") { session.results.markSelected(Array(session.selection)) }.keyboardShortcut("m", modifiers: .command)
            Button("") { _ = session.performMarked() }.keyboardShortcut(.delete, modifiers: .command)
            Button("") { session.results.removeFromResults(session.selection); session.selection = [] }.keyboardShortcut(.delete, modifiers: [.command, .shift])
            Button("") { session.ignoreSelected() }.keyboardShortcut("g", modifiers: [.command, .shift])
            Button("") { session.makeKept() }.keyboardShortcut("k", modifiers: .command)
            Button("") { session.openSelected() }.keyboardShortcut("o", modifiers: .command)
            Button("") { System.revealAll(session.selection.map { URL(fileURLWithPath: session.results.files[$0].path) }) }.keyboardShortcut("r", modifiers: [.command, .shift])
            Button("") { session.runCustomCommand() }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("") { session.renameSelected() }.keyboardShortcut("r", modifiers: [.command, .option])
            Button("") { session.update { $0.detailsShown.toggle() } }.keyboardShortcut("i", modifiers: .command)
            Button("") { session.dupesOnly.toggle() }.keyboardShortcut("d", modifiers: .command)
            Button("") { session.update { $0.deltaValues.toggle() } }.keyboardShortcut("d", modifiers: [.command, .shift])
            Button("") { session.export(html: false) }.keyboardShortcut("s", modifiers: .command)
            Button("") { session.clearCache() }.keyboardShortcut("k", modifiers: [.command, .shift])
            Button("") { session.undo() }.keyboardShortcut("z", modifiers: .command)
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    /// The list for the Help text and the settings page.
    static let list: [(String, String)] = [
        ("⌘R", L("Search")), ("⌘.", L("Stop")), ("⇧⌘A", L("Mark all shown")), ("⇧⌘N", L("Mark none")), ("⇧⌘I", L("Invert marking")),
        ("⌘M / Space", L("Mark or unmark the selected")), ("⌘⌫", L("Remove the marked")), ("⇧⌘⌫", L("Remove the selected from the list")),
        ("⇧⌘G", L("Ignore these pairs")), ("⌘K", L("Make kept copy")), ("⌘O", L("Open")), ("⇧⌘R", L("Show in Finder")),
        ("⇧⌘E", L("Run custom command")), ("⌥⌘R", L("Rename")), ("⌘I", L("Preview pane")), ("⌘D", L("Duplicates only")),
        ("⇧⌘D", L("Values relative to the kept copy")), ("⌘S", L("Save results as CSV")), ("⇧⌘K", L("Clear cache")), ("⌘Z", L("Undo")),
    ]
}
