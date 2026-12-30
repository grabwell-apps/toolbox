import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// The batch-rename window's state: the list, the options (saved as they change), the preview (worked out in the
/// background after every change), and Apply.
final class RenameModel: ObservableObject {
    unowned let tool: FileToolsTool
    @Published private(set) var rows: [RenameRow] = []
    @Published private(set) var skipped: [(path: String, reason: String)] = []
    @Published var options: RenameOptions { didSet { if options != oldValue { optionsChanged() } } }
    @Published var editedText = "" { didSet { if editedText != oldValue { schedule() } } }
    @Published private(set) var preview = RenamePreview(outcomes: [], searchError: nil, textError: nil)
    /// Shown 300 ms after typing stops.
    @Published private(set) var shownSearchError: String?
    @Published var onlyRenamed = false
    @Published var status = ""
    @Published var failures: [String] = []
    private var generation = 0
    private var errorTask: DispatchWorkItem?
    private var metadataCache: [String: [String: String]] = [:]

    init(tool: FileToolsTool) {
        self.tool = tool
        let s = tool.settings.rename
        var o = s.remember ? s.lastOptions : RenameOptions()
        // Random values start off each time; counters keep what was saved.
        o.randomValues = false
        options = o
    }

    var settings: RenameSettings { tool.settings.rename }

    // MARK: List

    func add(_ urls: [URL]) {
        let existing = rows.filter { $0.depth == 0 }.map(\.url)
        let r = RenameListing.list(existing + urls, includeSubfolders: options.includeSubfolders)
        rows = r.rows
        skipped = r.skipped
        if rows.isEmpty && !urls.isEmpty {
            status = r.skipped.isEmpty ? L("None of the items could be listed.") : L("Nothing to rename: none of the items given could be found.")
        }
        resetEditedText()
        schedule()
    }

    func clear() { rows = []; skipped = []; editedText = ""; schedule() }

    func setTicked(_ id: Int, _ on: Bool) {
        guard id < rows.count else { return }
        rows[id].ticked = on
        schedule()
    }

    func tickAll(_ on: Bool) {
        for i in rows.indices { rows[i].ticked = on }
        schedule()
    }

    var allTicked: Bool { !rows.isEmpty && rows.allSatisfy(\.ticked) }

    func resetEditedText() {
        editedText = rows.filter { $0.ticked && ($0.info.isFolder ? options.includeFolders : options.includeFiles) }.map(\.info.name).joined(separator: "\n")
    }

    var editedNames: [String] {
        var lines = editedText.components(separatedBy: "\n")
        while lines.last == "" && lines.count > 1 { lines.removeLast() }
        return editedText.isEmpty ? [] : lines
    }

    // MARK: Options

    private func optionsChanged() {
        if settings.remember { tool.updateRename { $0.lastOptions = options } }
        if options.includeSubfolders != rows.contains(where: { $0.depth > 0 }) && rows.contains(where: { $0.info.isFolder }) {
            let tops = rows.filter { $0.depth == 0 }.map(\.url)
            rows = RenameListing.list(tops, includeSubfolders: options.includeSubfolders).rows
        }
        schedule()
        // The regex error shows after a short pause; clearing it is immediate.
        errorTask?.cancel()
        let err = RenameEngine(options: options).searchError
        if err == nil { if shownSearchError != nil { shownSearchError = nil; announce(L("The regular expression is valid again.")) } }
        else {
            let t = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.shownSearchError = RenameEngine(options: self.options).searchError
                if let e = self.shownSearchError { self.announce(e) }
            }
            errorTask = t
            if System.selfTest { t.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: t) }
        }
    }

    func announce(_ text: String) {
        if System.selfTest { return System.record("announce \(text.prefix(30))") }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Preview

    func schedule() {
        generation += 1
        let gen = generation
        let rows = self.rows, options = self.options, edited = editedNames
        let cache = metadataCache
        let work: () -> (RenamePreview, [String: [String: String]]) = {
            var meta = cache
            let engine = RenameEngine(options: options, metadata: { i in
                guard i >= 0 else { return nil }
                // `i` is the position among eligible items; find that row.
                let eligible = rows.filter { $0.ticked && ($0.info.isFolder ? options.includeFolders : options.includeFiles) }
                guard i < eligible.count, eligible[i].isImage else { return nil }
                let key = eligible[i].url.path + "|" + options.metadataSource.rawValue
                if let m = meta[key] { return m }
                let m = PhotoMetadata.tokens(eligible[i].url, source: options.metadataSource)
                meta[key] = m
                return m
            })
            let p = RenamePlanner.preview(rows: rows, engine: engine, editedNames: edited) { FileManager.default.fileExists(atPath: $0) }
            return (p, meta)
        }
        if System.selfTest {
            let (p, m) = work()
            preview = p; metadataCache = m
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (p, m) = work()
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                self.preview = p
                self.metadataCache.merge(m) { a, _ in a }
            }
        }
    }

    var visible: [Int] { RenamePlanner.filtered(rows, preview, onlyRenamed: onlyRenamed, searchEmpty: options.mode == .rules && options.search.isEmpty) }

    func outcome(_ i: Int) -> RenameOutcome? { i < preview.outcomes.count ? preview.outcomes[i] : nil }

    // MARK: Apply

    /// Renames, keeps the window for another pass, records the batch for Undo, and says what failed and why.
    @discardableResult
    func apply() -> Bool {
        guard preview.canApply, preview.outcomes.count == rows.count else { return false }
        let p = preview
        let result = RenameExecutor.apply(rows: rows, preview: p, decide: { f in
            var buttons = [L("Skip"), L("Skip All"), L("Try Again"), L("Stop")]
            if f.needsRights { buttons.insert(L("Use Password…"), at: 0) }
            let i = System.ask("rename-failure", title: Lf(L("“%@” can't be renamed"), (f.path as NSString).lastPathComponent),
                               text: f.reason, buttons: buttons)
            let map: [RenameExecutor.Decision] = (f.needsRights ? [.admin] : []) + [.skip, .skipAll, .retry, .stop]
            return i < map.count ? map[i] : .skip
        }, admin: { System.renameAsAdmin($0, $1) })
        // Renamed rows take their new names (no re-reading the disk).
        for (i, url) in result.renamed {
            rows[i].url = url
            rows[i].info.name = url.lastPathComponent
        }
        // Items inside renamed folders follow their parent.
        for i in rows.indices { if let parent = rows[i].parent, result.renamed[parent] != nil { rows[i].url = rows[parent].url.appendingPathComponent(rows[i].info.name) } }
        if !result.batch.entries.isEmpty { tool.record(result.batch) }
        tool.updateRename { s in
            s.recentSearch = RecentList.add(options.search, to: s.recentSearch, limit: s.maxRecent)
            s.recentReplace = RecentList.add(options.replace, to: s.recentReplace, limit: s.maxRecent)
        }
        failures = result.failures.map { "\(($0.path as NSString).lastPathComponent): \($0.reason)" }
        let n = result.batch.entries.count
        status = result.failures.isEmpty ? Lf(L("Renamed %d items."), n)
            : Lf(L("Renamed %d items; %d couldn't be renamed (listed below)."), n, result.failures.count)
        if result.stopped { status += " " + L("Stopped at your request.") }
        resetEditedText()
        schedule()
        return result.failures.isEmpty
    }

    /// After Undo Last Rename (from anywhere): rows that were renamed by that batch take their old names back, so
    /// the list and the preview are ready for another Apply (BUG 21).
    func followUndo(_ batch: RenameBatch) {
        let back = Dictionary(batch.entries.map { ($0.to, $0.from) }, uniquingKeysWith: { a, _ in a })
        var changed = false
        for i in rows.indices {
            guard let from = back[rows[i].url.path], FileManager.default.fileExists(atPath: from) else { continue }
            rows[i].url = URL(fileURLWithPath: from)
            rows[i].info.name = (from as NSString).lastPathComponent
            changed = true
        }
        guard changed else { return }
        for i in rows.indices { if let parent = rows[i].parent { rows[i].url = rows[parent].url.appendingPathComponent(rows[i].info.name) } }
        failures = []
        resetEditedText()
        schedule()
    }

    // MARK: Presets

    func savePreset(named name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        tool.updateRename { s in
            if let i = s.presets.firstIndex(where: { $0.name == n }) { s.presets[i].options = options }
            else { s.presets.append(RenamePreset(name: n, options: options)) }
        }
        status = Lf(L("Saved the preset “%@”."), n)
    }

    func load(_ p: RenamePreset) { options = p.options; status = Lf(L("Loaded the preset “%@”."), p.name) }

    func exportPresets() {
        guard let url = System.chooseSaveURL(name: L("Rename presets.json"), type: .json) else { return }
        do { try System.write(RenamePresetFile.encode(settings.presets), to: url); status = L("Presets exported.") }
        catch { status = error.localizedDescription }
    }

    func importPresets() {
        guard let url = System.chooseFiles(title: L("Choose a rename presets file"), types: [.json], folders: false).first else { return }
        do {
            let incoming = try RenamePresetFile.decode(Data(contentsOf: url))
            tool.updateRename { $0.presets = RenamePresetFile.merge(incoming, into: $0.presets) }
            status = Lf(L("Imported %d presets."), incoming.count)
        } catch { status = error.localizedDescription }
    }
}

// MARK: - The window

struct RenameView: View {
    @ObservedObject var model: RenameModel
    @ObservedObject var tool: FileToolsTool
    var close: () -> Void
    @State private var regexHelp = false
    @State private var termsHelp = false
    @State private var presetName = ""
    @State private var savingPreset = false

    func bind<T>(_ kp: WritableKeyPath<RenameOptions, T>) -> Binding<T> {
        Binding(get: { model.options[keyPath: kp] }, set: { model.options[keyPath: kp] = $0 })
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ScrollView { options.padding(14) }
                Divider()
                footer.padding(10)
            }
            .frame(minWidth: 300, idealWidth: 360, maxWidth: 400)
            Divider()
            list.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in FileDrops.load(providers) { model.add($0) }; return true }
        .background(Button("") { close() }.keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0))
    }

    // MARK: Options panel

    var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(L("Mode"), selection: bind(\.mode)) { ForEach(RenameMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                .accessibilityLabel(L("Mode"))
            switch model.options.mode {
            case .rules: rules
            case .replaceText:
                field(L("Find"), bind(\.search), recent: tool.settings.rename.recentSearch)
                field(L("Replace with"), bind(\.replace), recent: tool.settings.rename.recentReplace)
                Toggle(L("Case sensitive"), isOn: bind(\.caseSensitive))
                scopePicker
            case .addText:
                field(L("Text"), bind(\.addText), recent: [])
                Picker(L("Where"), selection: bind(\.addPosition)) { ForEach(TextPosition.allCases, id: \.self) { Text($0.title).tag($0) } }
            case .format: format
            case .pattern:
                field(L("Old names look like"), bind(\.patternFrom), recent: [])
                Text(L("* stands for any text and ? for one character; each becomes %1, %2… in order.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                field(L("New names"), bind(\.patternTo), recent: [])
                Text(L("Use %1, %2… for the parts, plus the date and time terms of Rules (e.g. $YYYY).")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle(L("Case sensitive"), isOn: bind(\.caseSensitive))
                scopePicker
            case .text:
                Text(L("One new name per line, in the order of the list. Edit them like any text, then Apply.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $model.editedText).font(.system(.callout, design: .monospaced)).frame(minHeight: 160)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.15)))
                    .accessibilityLabel(L("New names"))
                if let e = model.preview.textError { Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                Button(L("Start Again from the Current Names")) { model.resetEditedText() }
            }
            Divider()
            Group {
                Toggle(L("Rename files"), isOn: bind(\.includeFiles))
                Toggle(L("Rename folders"), isOn: bind(\.includeFolders))
                Toggle(L("Include what is inside folders"), isOn: bind(\.includeSubfolders))
                Toggle(L("Remove spaces at the start and spaces or dots at the end"), isOn: bind(\.trim))
                Toggle(L("Turn double spaces into one"), isOn: bind(\.collapseSpaces))
                Picker(L("When a name is taken"), selection: bind(\.clash)) { ForEach(NameClash.allCases, id: \.self) { Text($0.title).tag($0) } }
            }
            Divider()
            presets
        }
    }

    var scopePicker: some View {
        Picker(L("Apply to"), selection: bind(\.scope)) { ForEach(RenameScope.allCases, id: \.self) { Text($0.title).tag($0) } }
    }

    var rules: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom) {
                field(L("Search for"), bind(\.search), recent: tool.settings.rename.recentSearch)
                Button { regexHelp.toggle() } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.borderless).help(L("Regular expression help")).accessibilityLabel(L("Regular expression help"))
                    .popover(isPresented: $regexHelp) { RegexHelpView { model.options.search += $0 } }
            }
            if let e = model.shownSearchError {
                Label(e, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .bottom) {
                field(L("Replace with"), bind(\.replace), recent: tool.settings.rename.recentReplace)
                Button { termsHelp.toggle() } label: { Image(systemName: "text.badge.plus") }
                    .buttonStyle(.borderless).help(L("Counters, dates, random values and photo details")).accessibilityLabel(L("Replace terms"))
                    .popover(isPresented: $termsHelp) { TermsHelpView(options: model.options) { model.options.replace += $0 } }
            }
            Text(L("Empty: the text found is removed.")).font(.caption).foregroundStyle(.secondary)
            Toggle(L("Use regular expressions"), isOn: bind(\.useRegex))
            Toggle(L("Match all occurrences"), isOn: bind(\.matchAll))
            Toggle(L("Case sensitive"), isOn: bind(\.caseSensitive))
            Toggle(L("Ignore accents (é matches e)"), isOn: bind(\.ignoreDiacritics)).disabled(model.options.useRegex)
            scopePicker
            Picker(L("Text case"), selection: bind(\.textCase)) { ForEach(TextCase.allCases, id: \.self) { Text($0.title).tag($0) } }
            Toggle(L("Counters (${…})"), isOn: bind(\.enumerate))
            Toggle(L("Random values (${rstring…})"), isOn: bind(\.randomValues))
            Picker(L("Dates from"), selection: bind(\.dateSource)) { ForEach(FileDateSource.allCases, id: \.self) { Text($0.title).tag($0) } }
            Picker(L("Photo details from"), selection: bind(\.metadataSource)) { ForEach(MetadataSource.allCases, id: \.self) { Text($0.title).tag($0) } }
        }
    }

    var format: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(L("Format"), selection: bind(\.formatStyle)) { ForEach(FormatStyle.allCases, id: \.self) { Text($0.title).tag($0) } }
            field(L("Custom name (blank keeps each name)"), bind(\.formatName), recent: [])
            Picker(L("Where"), selection: bind(\.formatPosition)) { ForEach(TextPosition.allCases, id: \.self) { Text($0.title).tag($0) } }
            if model.options.formatStyle == .nameAndDate {
                field(L("Date format"), bind(\.formatDate), recent: [])
                Picker(L("Dates from"), selection: bind(\.dateSource)) { ForEach(FileDateSource.allCases, id: \.self) { Text($0.title).tag($0) } }
            } else {
                Stepper(Lf(L("Start numbers at %d"), model.options.formatStart), value: bind(\.formatStart), in: 0...999_999)
                if model.options.formatStyle == .nameAndCounter {
                    Stepper(Lf(L("Digits: %d"), model.options.formatDigits), value: bind(\.formatDigits), in: 1...12)
                }
            }
        }
    }

    func field(_ title: String, _ text: Binding<String>, recent: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                TextField(title, text: text).textFieldStyle(.roundedBorder).labelsHidden()
                    .onSubmit { if model.preview.canApply { model.apply() } }
                if tool.settings.rename.autoComplete && !recent.isEmpty && tool.settings.rename.maxRecent > 0 {
                    Menu {
                        ForEach(recent.prefix(tool.settings.rename.maxRecent), id: \.self) { r in Button(r) { text.wrappedValue = r } }
                    } label: { Image(systemName: "clock.arrow.circlepath") }
                        .menuStyle(.borderlessButton).fixedSize().help(L("Recent")).accessibilityLabel(Lf(L("Recent: %@"), title))
                }
            }
        }
    }

    var presets: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Presets")).font(.subheadline.bold())
            HStack {
                Menu(L("Load")) {
                    if tool.settings.rename.presets.isEmpty { Text(L("No presets yet")) }
                    ForEach(tool.settings.rename.presets) { p in Button(p.name) { model.load(p) } }
                }.fixedSize()
                Button(L("Save…")) { savingPreset = true }
                Menu(L("More")) {
                    Button(L("Import…")) { model.importPresets() }
                    Button(L("Export…")) { model.exportPresets() }.disabled(tool.settings.rename.presets.isEmpty)
                    Button(L("Reset Options")) { model.options = RenameOptions() }
                }.fixedSize()
            }
            if savingPreset {
                HStack {
                    TextField(L("Preset name"), text: $presetName).textFieldStyle(.roundedBorder)
                    Button(L("Save")) { model.savePreset(named: presetName); savingPreset = false; presetName = "" }.disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button(L("Cancel")) { savingPreset = false }
                }
            }
        }
    }

    var footer: some View {
        HStack {
            Button { tool.controller?.openSettings("filetools") } label: { Image(systemName: "gearshape") }
                .help(L("File Tools settings")).accessibilityLabel(L("Settings"))
            Button { tool.controller?.openHelp("filetools-rename") } label: { Image(systemName: "questionmark.circle") }
                .help(L("Help")).accessibilityLabel(L("Help"))
            Spacer()
            // Undo stays reachable when nothing is left to apply, which is right after a rename (BUG 20).
            if tool.history.lastUndoable != nil {
                Button(L("Undo Last Rename")) { tool.undoLastRename() }
                    .help(L("Put the items of the last rename back to their old names"))
            }
            Menu {
                Button(L("Apply and Close")) { if model.apply() { close() } }
                Button(L("Undo Last Rename")) { tool.undoLastRename() }.disabled(tool.history.lastUndoable == nil)
            } label: { Text(L("Apply")) } primaryAction: { model.apply() }
                .menuStyle(.borderedButton).fixedSize()
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!model.preview.canApply)
        }
    }

    // MARK: Preview list

    struct Line: Identifiable { let id: Int }

    var tickAll: some View {
        Toggle(isOn: Binding(get: { model.allTicked }, set: { model.tickAll($0) })) { EmptyView() }
            .toggleStyle(.checkbox).help(L("Tick or untick all")).accessibilityLabel(L("Select all"))
    }
    var counts: some View {
        HStack(spacing: 10) {
            Text(Lf(L("Original (%d)"), model.rows.count)).font(.headline).fixedSize()
            Text(Lf(L("Renamed (%d)"), model.preview.renameCount)).font(.headline).foregroundStyle(.secondary).fixedSize()
        }
    }
    var filter: some View {
        Picker(L("Show"), selection: $model.onlyRenamed) {
            Text(L("All")).tag(false); Text(L("Only renamed")).tag(true)
        }.pickerStyle(.segmented).fixedSize().labelsHidden().accessibilityLabel(L("Show"))
    }
    var addButton: some View { Button { addFiles() } label: { Label(L("Add Files…"), systemImage: "plus") }.fixedSize() }

    var list: some View {
        VStack(spacing: 0) {
            // Wide: one row. Narrow: counts on the first row, the filter and Add Files on the second.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { tickAll; counts; Spacer(minLength: 8); filter; addButton }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) { tickAll; counts }
                    HStack(spacing: 10) { filter; Spacer(minLength: 8); addButton }
                }
            }
            .padding(10)
            Divider()
            if model.rows.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "pencil.and.list.clipboard").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text(L("Drop files and folders here, or use Add Files…")).foregroundStyle(.secondary)
                    if !model.status.isEmpty { Text(model.status).font(.callout) }
                    ForEach(model.skipped.prefix(10), id: \.path) { s in
                        Text("\((s.path as NSString).lastPathComponent): \(s.reason)").font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding()
            } else {
                List(model.visible.map { Line(id: $0) }) { line in row(line.id) }
                    .listStyle(.inset)
                messages
            }
        }
    }

    func row(_ i: Int) -> some View {
        let r = model.rows[i]
        let o = model.outcome(i)
        let problem = o?.problem
        return HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { r.ticked }, set: { model.setTicked(i, $0) })) { EmptyView() }.toggleStyle(.checkbox)
                .accessibilityLabel(Lf(L("Rename %@"), r.info.name))
            HStack(spacing: 4) {
                Image(nsImage: FileIcons.icon(r.url)).resizable().frame(width: 16, height: 16)
                Text(r.info.name).lineLimit(1).truncationMode(.middle)
            }
            .padding(.leading, CGFloat(r.depth) * 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let problem {
                    Label(o?.newName ?? "", systemImage: "exclamationmark.circle.fill").foregroundStyle(.red).help(problem.text)
                        .accessibilityLabel(Lf(L("Problem: %@"), problem.text))
                } else if let o, o.willRename {
                    HStack(spacing: 4) {
                        Text(o.newName).foregroundStyle(Color.accentColor).lineLimit(1).truncationMode(.middle)
                        if o.numbered { Image(systemName: "number.circle").help(L("The name was taken, so a number was added.")) }
                        if !o.warnings.isEmpty { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(o.warnings.map(\.text).joined(separator: "\n")) }
                    }
                } else {
                    Text(r.info.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 1)
        .background(problem != nil ? Color.red.opacity(0.08) : Color.clear)
    }

    @ViewBuilder var messages: some View {
        if !model.status.isEmpty || !model.failures.isEmpty || !model.skipped.isEmpty {
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if !model.status.isEmpty { Text(model.status).font(.callout) }
                    ForEach(model.failures, id: \.self) { Text($0).font(.caption).foregroundStyle(.red) }
                    ForEach(model.skipped, id: \.path) { s in Text(Lf(L("Not listed: %@ (%@)"), (s.path as NSString).lastPathComponent, s.reason)).font(.caption).foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }.frame(maxHeight: 90)
        }
    }

    func addFiles() { model.add(System.chooseFiles(title: L("Choose files and folders to rename"))) }
}

struct RegexHelpView: View {
    var insert: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Regular expressions")).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                ForEach(RenameHelp.regexSnippets, id: \.snippet) { s in
                    GridRow {
                        Button(s.snippet) { insert(s.snippet) }.font(.system(.body, design: .monospaced)).buttonStyle(.link)
                        Text(s.meaning).font(.callout)
                    }
                }
            }
            Divider()
            Text(L("Examples")).font(.subheadline.bold())
            ForEach(RenameHelp.examples, id: \.meaning) { e in
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(e.search)  →  \(e.replace.isEmpty ? L("(empty)") : e.replace)").font(.system(.caption, design: .monospaced))
                    Text(e.meaning).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(L("Groups in brackets become $1, $2… in Replace. macOS uses ICU syntax, which is close to what other apps use; lookbehinds must have a fixed length.")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Link(L("Learn more"), destination: URL(string: "https://unicode-org.github.io/icu/userguide/strings/regexp.html")!)
        }
        .padding(14).frame(width: 360)
    }
}

struct TermsHelpView: View {
    let options: RenameOptions
    var insert: (String) -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                section(L("Counters"), RenameHelp.counterHelp.map { ($0.token, $0.meaning) }, note: options.enumerate ? nil : L("Counters are off in the options."))
                section(L("Random values"), RenameHelp.randomHelp.map { ($0.token, $0.meaning) }, note: options.randomValues ? nil : L("Random values are off in the options."))
                section(Lf(L("File date and time (%@)"), options.dateSource.title), RenameEngine.dateTokens.map { ($0.token, $0.help) },
                        note: L("$$ writes a $ sign. Last-opened dates may lag behind: macOS updates them lazily."))
                section(L("Photo details (EXIF)"), RenameEngine.exifTokens.map { ($0.token, $0.help) }, note: L("Only for JPEG, PNG, TIFF, HEIC and AVIF pictures; a missing detail stays as written."))
                section(L("Document details (XMP)"), RenameEngine.xmpTokens.map { ($0.token, $0.help) }, note: nil)
            }.padding(14)
        }
        .frame(width: 380, height: 440)
    }

    func section(_ title: String, _ items: [(String, String)], note: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.bold())
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            ForEach(items, id: \.0) { t in
                HStack(alignment: .firstTextBaseline) {
                    Button(t.0) { insert(t.0) }.buttonStyle(.link).font(.system(.callout, design: .monospaced))
                    Text(t.1).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// File drops on our windows.
enum FileDrops {
    static func load(_ providers: [NSItemProvider], done: @escaping ([URL]) -> Void) {
        var urls: [URL] = []
        let group = DispatchGroup()
        let lock = NSLock()
        for p in providers where p.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { u, _ in
                if let u, u.isFileURL { lock.lock(); urls.append(u); lock.unlock() }
                group.leave()
            }
        }
        group.notify(queue: .main) { if !urls.isEmpty { done(urls) } }
    }
}

enum FileIcons {
    static func icon(_ url: URL) -> NSImage {
        if System.selfTest { return NSImage(systemSymbolName: "doc", accessibilityDescription: nil) ?? NSImage() }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
