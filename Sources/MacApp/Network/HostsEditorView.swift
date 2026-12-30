import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// The hosts editor: hosts files (profiles) on the left, the chosen file as a table or as text on the right.
struct HostsEditorView: View {
    @ObservedObject var session: HostsSession
    @State private var dropTarget = false

    var body: some View {
        HStack(spacing: 0) {
            HostsSidebar(session: session).frame(width: 180)
            Divider()
            VStack(spacing: 0) {
                banners
                toolbar
                Divider()
                if session.current?.kind == .combined { HostsMembers(session: session); Divider() }
                if session.textMode { HostsTextEditor(session: session) } else { HostsTable(session: session) }
                Divider()
                statusBar
            }
            .frame(minWidth: 370)
        }
        .onDrop(of: [.fileURL, .url], isTargeted: $dropTarget) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { DispatchQueue.main.async { session.dropped(url) } } }
            }
            return true
        }
        .sheet(item: $session.draft) { d in EntrySheet(session: session, draft: d) }
        .sheet(isPresented: Binding(get: { session.additionalDraft != nil }, set: { if !$0 { session.additionalDraft = nil } })) { AdditionalSheet(session: session, text: session.additionalDraft ?? "") }
        .sheet(isPresented: Binding(get: { session.remoteDraft != nil }, set: { if !$0 { session.remoteDraft = nil } })) { RemoteSheet(session: session, text: session.remoteDraft ?? "") }
    }

    // MARK: Banners

    @ViewBuilder var banners: some View {
        if session.warningShown {
            Banner(symbol: "exclamationmark.shield", text: L("The hosts file decides where names on this Mac go. A wrong entry can stop websites or apps from working. Saving the active file asks for your password."), tint: .orange) {
                Button(L("OK")) { session.warningShown = false }
                Button(L("Don't Show Again")) { session.warningShown = false; session.tool.update { $0.hosts.showWarning = false } }
            }
        }
        if session.outsideChange {
            Banner(symbol: "arrow.triangle.2.circlepath", text: L("Another app changed the hosts file while it was open here."), tint: .orange) {
                Button(L("Reload")) { session.reloadOutside() }
                Button(L("Keep Mine")) { session.keepMine() }
            }
        }
        if let u = session.updateReady {
            Banner(symbol: "arrow.down.circle", text: Lf(L("An update to “%@” is ready. It goes into the hosts file when you apply it (asks for your password)."), u.name), tint: .accentColor) {
                Button(L("Apply")) { session.applyUpdate() }
            }
        }
        if session.showLongLineTip {
            Banner(symbol: "text.line.first.and.arrowtriangle.forward", text: Lf(L("Some lines have more than %d names. Long lines can be split so every name is read."), HostsEntry.namesPerLine), tint: .accentColor) {
                Button(L("Split Long Lines")) { session.splitLongLines() }
                Button(L("Not Now")) { session.dismissLongLineTip() }
            }
        }
    }

    // MARK: Toolbar

    var toolbar: some View {
        let ro = session.readOnly
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { modePicker; entryButtons(ro); Spacer(minLength: 4); historyButtons(ro); saveButtons }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) { modePicker; entryButtons(ro) }
                HStack(spacing: 8) { historyButtons(ro); Spacer(minLength: 4); saveButtons }
            }
        }
        .padding(8)
        .fixedSize(horizontal: false, vertical: true)
    }

    var modePicker: some View {
        Picker("", selection: $session.textMode) {
            Label(L("Table"), systemImage: "tablecells").tag(false)
            Label(L("Text"), systemImage: "doc.plaintext").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .accessibilityLabel(L("View as"))
    }

    func entryButtons(_ ro: Bool) -> some View {
        HStack(spacing: 6) {
            Button { session.newEntry() } label: { Label(L("New Entry"), systemImage: "plus") }.disabled(ro).keyboardShortcut("n", modifiers: [.command, .shift])
            Button(L("Other Lines…")) { session.editAdditional() }.disabled(ro).help(L("Comments and lines that aren't entries"))
            Toggle(isOn: $session.showFilter) { Image(systemName: "line.3.horizontal.decrease.circle") }.toggleStyle(.button).help(L("Filter")).accessibilityLabel(session.filter.isOn ? L("Filter (on)") : L("Filter")).disabled(session.textMode)
                .overlay(alignment: .topTrailing) { if session.filter.isOn { Circle().fill(Color.accentColor).frame(width: 7, height: 7).offset(x: 2, y: -2).allowsHitTesting(false) } }
        }.fixedSize()
    }

    func historyButtons(_ ro: Bool) -> some View {
        HStack(spacing: 6) {
            Button { session.undoStep() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!session.canUndo || ro).keyboardShortcut("z", modifiers: .command).help(L("Undo")).accessibilityLabel(L("Undo"))
            Button { session.redoStep() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!session.canRedo || ro).keyboardShortcut("z", modifiers: [.command, .shift]).help(L("Redo")).accessibilityLabel(L("Redo"))
            Button(L("Revert")) { session.revert() }.disabled(!session.dirty || ro)
        }.fixedSize()
    }

    var saveButtons: some View {
        HStack(spacing: 6) {
            Button(L("Save")) { session.save() }.disabled(!session.dirty || session.readOnly).keyboardShortcut("s", modifiers: .command)
            Button(L("Activate")) { session.activate(session.selected) }.keyboardShortcut("y", modifiers: .command)
                .disabled(session.library.activeID == session.selected && !session.dirty || !(session.current?.isAvailable ?? false))
                .help(L("Make this the system hosts file"))
        }.fixedSize()
    }

    var statusBar: some View {
        HStack(spacing: 8) {
            if !session.status.isEmpty {
                Image(systemName: session.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle").foregroundStyle(session.statusIsError ? .orange : .secondary)
                Text(session.status).lineLimit(2).foregroundStyle(session.statusIsError ? .primary : .secondary)
            }
            Spacer(minLength: 4)
            if session.downloading > 0 { ProgressView().controlSize(.small); Text(L("Downloading…")).foregroundStyle(.secondary) }
            if session.readOnly { Label(L("Read-only"), systemImage: "lock.fill").foregroundStyle(.secondary).help(L("This file can't be edited here (remote, combined, or the hosts file can't be read).")) }
            Text(counts).foregroundStyle(.secondary).monospacedDigit()
            if session.dirty { Text(L("Edited")).foregroundStyle(.orange) }
        }
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 5)
    }

    var counts: String {
        let all = session.doc.orderedEntries
        let on = all.filter(\.active).count
        return Lf(L("%d entries, %d on"), all.count, on)
    }
}

/// A coloured strip above the editor with its buttons.
struct Banner<Buttons: View>: View {
    let symbol: String
    let text: String
    var tint: Color = .accentColor
    @ViewBuilder var buttons: Buttons
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                buttons.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) { Image(systemName: symbol).foregroundStyle(tint); Text(text).font(.callout).fixedSize(horizontal: false, vertical: true) }
                HStack { Spacer(); buttons }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(tint.opacity(0.12))
    }
}

// MARK: Sidebar

struct HostsSidebar: View {
    @ObservedObject var session: HostsSession
    @State private var renameText = ""

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { session.selected }, set: { if let v = $0 { session.select(v) } })) {
                ForEach(groups, id: \.self) { k in
                    Section(k.title) {
                        ForEach(session.library.ordered.filter { $0.kind == k }) { p in row(p).tag(p.id).contextMenu { menu(p) } }
                    }
                }
            }
            .listStyle(.sidebar)
            Divider()
            HStack(spacing: 4) {
                Menu {
                    Button(L("New Local File")) { session.newLocal() }.keyboardShortcut("n", modifiers: [.command, .option])
                    Button(L("New Combined File")) { session.newCombined() }.keyboardShortcut("n", modifiers: [.command, .control])
                    Button(L("Add Remote File…")) { session.remoteDraft = "" }.keyboardShortcut("u", modifiers: [.command, .shift])
                    Divider()
                    Button(L("Import File…")) {
                        if let u = System.chooseFiles(title: L("Import a Hosts File"), types: [], folders: false).first { session.importFile(u) }
                    }
                    Divider()
                    Button(L("Show Log")) { session.showLog() }
                } label: { Image(systemName: "plus") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L("Add a hosts file"))
                ZStack {
                    Button("") { session.newLocal() }.keyboardShortcut("n", modifiers: [.command, .option])
                    Button("") { session.newCombined() }.keyboardShortcut("n", modifiers: [.command, .control])
                    Button("") { session.remoteDraft = "" }.keyboardShortcut("u", modifiers: [.command, .shift])
                }.opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
                Button { session.remove(session.selected) } label: { Image(systemName: "minus") }
                    .buttonStyle(.borderless).disabled(!session.library.canRemove).accessibilityLabel(L("Remove"))
                Spacer()
                if !session.remotes.isEmpty {
                    Button { session.updateRemotes(manual: true) } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help(L("Update Remote Files")).accessibilityLabel(L("Update Remote Files"))
                }
            }
            .padding(6)
        }
    }

    var groups: [HostsProfileKind] { HostsProfileKind.allCases.filter { k in session.library.profiles.contains { $0.kind == k } } }

    @ViewBuilder func row(_ p: HostsProfile) -> some View {
        HStack(spacing: 6) {
            Image(systemName: session.library.activeID == p.id ? "checkmark.circle.fill" : "doc.text")
                .foregroundStyle(session.library.activeID == p.id ? Color.accentColor : .secondary)
            if session.renaming == p.id {
                TextField(L("Name"), text: $renameText, onCommit: { session.rename(p.id, to: renameText) })
                    .textFieldStyle(.roundedBorder)
                    .onAppear { renameText = p.name }
                    .onExitCommand { session.renaming = nil }
            } else {
                Text(p.name).lineLimit(1).truncationMode(.middle).foregroundStyle(p.isAvailable ? .primary : .secondary)
                    .onTapGesture(count: 2) { session.renaming = p.id }
            }
            Spacer(minLength: 0)
            if p.updateReady { Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor).help(L("Update ready")) }
            if !p.lastError.isEmpty { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(p.lastError) }
            if session.isDirty(p.id) { Circle().fill(Color.orange).frame(width: 6, height: 6).accessibilityLabel(L("Edited")) }
        }
        .help(p.kind == .remote ? p.url : p.name)
    }

    @ViewBuilder func menu(_ p: HostsProfile) -> some View {
        Button(L("Activate")) { session.activate(p.id) }.disabled(!p.isAvailable)
        Button(L("Rename")) { session.select(p.id); session.renaming = p.id }
        if p.kind == .remote {
            Button(L("Update Now")) { session.updateRemotes(only: [p.id], manual: true) }
            Button(L("Open Address in Browser")) { session.openURL(p.id) }
        }
        if p.kind != .local { Button(L("Make a Local Copy")) { session.moveToLocal(p.id) } }
        Button(L("Show in Finder")) { session.showInFinder(p.id) }.disabled(p.kind == .combined)
        if session.library.activeID == p.id { Button(L("Open System File in Text Editor")) { session.openInEditor() } }
        Divider()
        Button(L("Move to Trash")) { session.remove(p.id) }.disabled(!session.library.canRemove)
    }
}

/// A combined file's members, ticked on or off.
struct HostsMembers: View {
    @ObservedObject var session: HostsSession
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Files in this combined file")).font(.subheadline.bold())
            if session.library.combinable.isEmpty { Text(L("No hosts files are available to combine.")).foregroundStyle(.secondary) }
            WrapRow {
                ForEach(session.library.combinable) { m in
                    Toggle(m.name, isOn: Binding(get: { session.current?.members.contains(m.id) ?? false }, set: { _ in session.toggleMember(m.id, in: session.selected) }))
                        .toggleStyle(.checkbox).fixedSize()
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Table

struct HostsTable: View {
    @ObservedObject var session: HostsSession
    @State private var width: CGFloat = 800
    /// Narrow windows drop the comment column (it stays in the tooltip and the entry sheet).
    var compact: Bool { width < 620 }
    var addressWidth: CGFloat { compact ? 140 : 170 }

    var body: some View {
        VStack(spacing: 0) {
            if session.showFilter { filterBar; Divider() }
            header
            Divider()
            let entries = session.visibleEntries
            let dups = session.duplicates
            List(selection: $session.tableSelection) {
                ForEach(entries) { e in
                    row(e, duplicate: dups.contains(e.id)).tag(e.id)
                        .contextMenu { menu(e) }
                }
                .onMove(perform: session.filter.isOn || session.readOnly ? nil : { s, d in session.move(fromOffsets: s, toOffset: d) })
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .background(GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w } })
            .onDeleteCommand { session.deleteEntries(session.tableSelection) }
            .background(shortcuts)
            .overlay {
                if entries.isEmpty {
                    EmptyState(symbol: session.filter.isOn ? "line.3.horizontal.decrease.circle" : "list.bullet", title: session.filter.isOn ? L("No entries match the filter") : L("No entries"),
                               detail: session.readOnly ? "" : L("Add one with New Entry, or type lines in Text view."))
                }
            }
            if session.filter.isOn, !session.readOnly {
                Text(L("Drag to reorder is off while the filter is on.")).font(.caption).foregroundStyle(.secondary).padding(4)
            }
        }
    }

    var filterBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { fields; Toggle(L("Only duplicates"), isOn: $session.filter.onlyDuplicates).toggleStyle(.checkbox).fixedSize(); clear }
            VStack(alignment: .leading, spacing: 4) { HStack(spacing: 6) { fields }; HStack { Toggle(L("Only duplicates"), isOn: $session.filter.onlyDuplicates).toggleStyle(.checkbox); clear } }
        }.padding(6).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder var fields: some View {
        TextField(L("Address"), text: $session.filter.address).textFieldStyle(.roundedBorder)
        TextField(L("Host name"), text: $session.filter.host).textFieldStyle(.roundedBorder)
        TextField(L("Comment"), text: $session.filter.comment).textFieldStyle(.roundedBorder)
    }
    var clear: some View { Button(L("Clear")) { session.filter = HostsFilter() }.disabled(!session.filter.isOn) }

    var header: some View {
        HStack(spacing: 8) {
            Text(L("On")).frame(width: 30, alignment: .leading)
            Text(L("Address")).frame(width: addressWidth, alignment: .leading)
            Text(L("Host names")).frame(maxWidth: .infinity, alignment: .leading)
            if !compact { Text(L("Comment")).frame(width: 150, alignment: .leading) }
            Text("").frame(width: 54)
        }
        .font(.caption.bold()).foregroundStyle(.secondary)
        .padding(.horizontal, 16).padding(.vertical, 4)
    }

    func row(_ e: HostsEntry, duplicate: Bool) -> some View {
        let addrBad = HostsEntry.addressProblem(e.address) != nil
        let namesBad = HostsEntry.namesProblem(e.namesText) != nil
        return HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { e.active }, set: { session.setActive(e.id, $0) })).labelsHidden().toggleStyle(.checkbox).frame(width: 30, alignment: .leading)
                .disabled(session.readOnly).accessibilityLabel(L("On"))
            Text(e.address).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle).frame(width: addressWidth, alignment: .leading)
                .underline(addrBad, pattern: .dot, color: .red).help(HostsEntry.addressProblem(e.address) ?? e.address)
            Text(e.namesText).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                .underline(namesBad, pattern: .dot, color: .red).help(HostsEntry.namesProblem(e.namesText) ?? (e.comment.isEmpty ? e.namesText : e.namesText + " # " + e.comment))
            if !compact { Text(e.comment).lineLimit(1).foregroundStyle(.secondary).frame(width: 150, alignment: .leading).help(e.comment) }
            HStack(spacing: 4) {
                if duplicate { Image(systemName: "square.on.square").foregroundStyle(.orange).help(L("This name appears on more than one active line.")).accessibilityLabel(L("Duplicate")) }
                pingIcon(e.id)
                if e.isLong { Image(systemName: "text.line.last.and.arrowtriangle.forward").foregroundStyle(.orange).help(Lf(L("More than %d names on one line."), HostsEntry.namesPerLine)) }
            }.frame(width: 54, alignment: .trailing)
        }
        .opacity(e.active ? 1 : 0.6)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { session.editEntry(e.id) }
    }

    @ViewBuilder func pingIcon(_ id: Int) -> some View {
        switch session.pings[id] {
        case .busy?: ProgressView().controlSize(.mini)
        case .reachable?: Image(systemName: "circle.fill").foregroundStyle(.green).help(L("Answers ping"))
        case .unreachable?: Image(systemName: "circle.fill").foregroundStyle(.red).help(L("No answer to ping"))
        case nil: EmptyView()
        }
    }

    /// ⌘E edit, ⌘D duplicate, ⌘P ping, ⌥⌘↑ / ⌥⌘↓ move, on the first selected row.
    var shortcuts: some View {
        let first = session.visibleEntries.first { session.tableSelection.contains($0.id) }?.id
        let ro = session.readOnly
        return ZStack {
            Button("") { if let f = first { session.editEntry(f) } }.keyboardShortcut("e", modifiers: .command).disabled(first == nil || ro)
            Button("") { if let f = first { session.duplicateEntry(f) } }.keyboardShortcut("d", modifiers: .command).disabled(first == nil || ro)
            Button("") { if let f = first { session.ping(f) } }.keyboardShortcut("p", modifiers: .command).disabled(first == nil)
            Button("") { if let f = first { session.move(f, by: -1) } }.keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(first == nil || ro || session.filter.isOn)
            Button("") { if let f = first { session.move(f, by: 1) } }.keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled(first == nil || ro || session.filter.isOn)
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    @ViewBuilder func menu(_ e: HostsEntry) -> some View {
        let ids = session.tableSelection.contains(e.id) ? session.tableSelection : [e.id]
        Button(L("Edit…")) { session.editEntry(e.id) }.disabled(session.readOnly).keyboardShortcut("e", modifiers: .command)
        Button(L("Duplicate…")) { session.duplicateEntry(e.id) }.disabled(session.readOnly).keyboardShortcut("d", modifiers: .command)
        Button(e.active ? L("Turn Off") : L("Turn On")) { for i in ids { session.setActive(i, !e.active) } }.disabled(session.readOnly)
        Divider()
        Button(L("Move Up")) { session.move(e.id, by: -1) }.disabled(session.readOnly || session.filter.isOn).keyboardShortcut(.upArrow, modifiers: [.command, .option])
        Button(L("Move Down")) { session.move(e.id, by: 1) }.disabled(session.readOnly || session.filter.isOn).keyboardShortcut(.downArrow, modifiers: [.command, .option])
        Divider()
        Button(L("Ping")) { session.ping(e.id) }.keyboardShortcut("p", modifiers: .command)
        Button(L("Copy")) { session.copyEntries(ids) }
        Divider()
        Button(L("Delete…")) { session.deleteEntries(ids) }.disabled(session.readOnly)
    }
}

// MARK: Text view

/// The file as plain text, not wrapped, with comments and addresses coloured and problems underlined with dots.
struct HostsTextEditor: NSViewRepresentable {
    @ObservedObject var session: HostsSession

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let tv = scroll.documentView as! NSTextView
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.textContainerInset = NSSize(width: 6, height: 6)
        // No wrapping: long lines scroll sideways.
        tv.isHorizontallyResizable = true
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.delegate = context.coordinator
        tv.setAccessibilityLabel(L("Hosts file text"))
        context.coordinator.textView = tv
        context.coordinator.load()
        return scroll
    }

    func updateNSView(_ v: NSScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.load()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: HostsTextEditor
        weak var textView: NSTextView?
        private var shownVersion = -1
        private var shownProfile = ""
        init(_ p: HostsTextEditor) { parent = p }

        func load() {
            guard let tv = textView else { return }
            let s = parent.session
            tv.isEditable = !s.readOnly
            if s.selected != shownProfile || (tv.string != s.text && s.version != shownVersion) {
                shownProfile = s.selected
                tv.string = s.text
                colour()
            }
            shownVersion = s.version
        }

        func textDidChange(_ n: Notification) {
            guard let tv = textView else { return }
            parent.session.textEdited(tv.string)
            colour()
        }

        func colour() {
            guard let tv = textView, let storage = tv.textStorage else { return }
            let full = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.setAttributes([.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.textColor], range: full)
            if parent.session.settings.syntaxColours {
                var offset = 0
                for line in tv.string.components(separatedBy: "\n") {
                    for sp in HostsSyntax.spans(line) {
                        let r = NSRange(location: offset + sp.location, length: sp.length)
                        guard r.location + r.length <= storage.length else { continue }
                        switch sp.kind {
                        case .comment: storage.addAttribute(.foregroundColor, value: NSColor.systemGreen, range: r)
                        case .address: storage.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: r)
                        case .invalidAddress, .invalidName:
                            storage.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue, .underlineColor: NSColor.systemRed], range: r)
                        }
                    }
                    offset += (line as NSString).length + 1
                }
            }
            storage.endEditing()
        }
    }
}

// MARK: Sheets

struct EntrySheet: View {
    @ObservedObject var session: HostsSession
    @State var draft: HostsSession.EntryDraft
    @Environment(\.dismiss) private var dismiss

    init(session: HostsSession, draft: HostsSession.EntryDraft) { self.session = session; _draft = State(initialValue: draft) }

    var addressProblem: String? { draft.address.isEmpty ? nil : HostsEntry.addressProblem(draft.address) }
    var namesProblem: String? { draft.names.isEmpty ? nil : HostsEntry.namesProblem(draft.names) }
    var canSave: Bool { !draft.address.isEmpty && !draft.names.isEmpty && addressProblem == nil && namesProblem == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(draft.id == nil ? L("New Entry") : L("Edit Entry")).font(.headline)
            field(L("Address"), text: $draft.address, prompt: "127.0.0.1", problem: addressProblem)
            field(L("Host names"), text: $draft.names, prompt: "example.test www.example.test", problem: namesProblem)
            Text(L("Separate names with spaces.")).font(.caption).foregroundStyle(.secondary)
            field(L("Comment"), text: $draft.comment, prompt: L("Optional"), problem: nil)
            Toggle(L("On (used by the Mac)"), isOn: $draft.active).toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button(L("Cancel")) { session.draft = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) { session.commit(draft); dismiss() }.keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(16).frame(minWidth: 380, idealWidth: 440)
    }

    func field(_ title: String, text: Binding<String>, prompt: String, problem: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline)
            TextField(title, text: text, prompt: Text(prompt)).textFieldStyle(.roundedBorder).labelsHidden()
            if let problem { Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct AdditionalSheet: View {
    @ObservedObject var session: HostsSession
    @State var text: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Other Lines")).font(.headline)
            Text(L("Comments, blank lines and anything that isn't an entry. Lines you keep stay where they are; new lines go at the top or bottom (see Settings).")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text).font(.system(.body, design: .monospaced)).frame(minHeight: 180)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.15)))
            HStack {
                Spacer()
                Button(L("Cancel")) { session.additionalDraft = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Done")) { session.commitAdditional(text); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(minWidth: 440, idealWidth: 540, minHeight: 320)
    }
}

struct RemoteSheet: View {
    @ObservedObject var session: HostsSession
    @State var text: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Add Remote File")).font(.headline)
            Text(L("A hosts list on the web (http or https). It downloads now and then on its timer; changes to the active file wait for you to apply them.")).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(L("Address"), text: $text, prompt: Text("https://example.com/hosts")).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button(L("Cancel")) { session.remoteDraft = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Add")) { session.addRemote(text) }.keyboardShortcut(.defaultAction).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }.padding(16).frame(minWidth: 420)
    }
}
