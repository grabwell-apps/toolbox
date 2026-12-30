import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// The duplicate finder: folders with roles, a scan in the background, results grouped with the kept copy first,
/// marking with safe rules, and removal to the Trash (failures stay listed).
final class DupSession: ObservableObject {
    enum Tab: String, CaseIterable { case folders, results, exclusions, ignored
        var title: String { switch self { case .folders: return L("Folders"); case .results: return L("Results"); case .exclusions: return L("Exclusions"); case .ignored: return L("Ignored pairs") } }
    }
    unowned let tool: DiskTool
    @Published var tab: Tab = .folders
    @Published var results = DupResults()
    @Published private(set) var busy = false
    @Published private(set) var stage = ""
    @Published private(set) var fraction: Double?
    @Published var filter = ""
    @Published var dupesOnly = false
    /// The sidebar's category (nil = all results).
    @Published var category: DupResults.Category?
    /// Preview pane zoom (nil = best fit) and whether it shows the kept copy in the selected file's place.
    @Published var zoom: Double?
    @Published var swapped = false
    @Published var selection: Set<Int> = []
    @Published var message = ""
    @Published var newExclusion = ""
    @Published var exclusionTest = ""
    /// Groups showing only their kept copy (ids).
    @Published var collapsed: Set<Int> = []
    @Published var showRemoved = false
    private var collector: DupCollector?
    private var cancelled = false
    private var restored = false

    init(tool: DiskTool) { self.tool = tool }

    var settings: DupSettings { tool.settings.duplicates }
    var options: DupOptions { settings.options }
    var isBusy: Bool { busy }
    func update(_ f: (inout DupSettings) -> Void) { tool.update { f(&$0.duplicates) } }
    func size(_ n: Int64) -> String { SizeText.format(n, style: tool.settings.space.sizeStyle) }

    // MARK: Folders

    var folders: DupFolderList { tool.state.dupFolders }

    func addFolder(_ path: String) {
        var l = tool.state.dupFolders
        if let problem = l.add(path, exists: FileManager.default.fileExists(atPath: path)) { message = problem; return }
        tool.state.dupFolders = l
        tool.state.remember(folder: path)
        tool.saveState()
        objectWillChange.send()
    }
    func removeFolder(_ path: String) { tool.state.dupFolders.remove(path); tool.saveState(); objectWillChange.send() }
    func setRole(_ r: DupRole, for path: String) { tool.state.dupFolders.setRole(r, for: path); tool.saveState(); objectWillChange.send() }
    func chooseFolder() { if let u = System.chooseFolder(title: L("Choose a folder to search for duplicates")) { addFolder(u.path) } }

    // MARK: Scanning

    func scan() {
        guard !busy else { return }
        let list = tool.state.dupFolders
        guard !list.roots.isEmpty else { message = L("Add at least one folder first."); return }
        let missing = list.roots.filter { !FileManager.default.fileExists(atPath: $0) }
        if !missing.isEmpty { message = Lf(L("Not found, left out: %@"), missing.joined(separator: ", ")) }
        let opts = options
        let exclusions = settings.exclusionsOn ? settings.exclusions : ExclusionList(rules: [])
        let ignore = tool.state.ignore
        let rule = tool.state.learning.keepRule
        let cacheURL = tool.hashCacheURL
        let groupSort = settings.groupSort
        busy = true; cancelled = false; stage = L("Collecting files…"); fraction = nil
        let c = DupCollector()
        c.allowRoot = { System.allowedScanRoot($0) }
        if System.selfTest || !tool.settings.pauseWhenBusy { c.busyCheck = { false } }
        c.onProgress = { [weak self] n, _ in DispatchQueue.main.async { self?.stage = Lf(L("Collecting files… %d"), n) } }
        collector = c
        DispatchQueue.global(qos: .utility).async { [weak self] in
            SystemLoad.lowerCurrentThread()
            let got = c.collect(list, exclusions: exclusions, options: opts)
            var files = got.files
            let cache = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONDecoder().decode(HashCache.self, from: $0) } ?? HashCache()
            let m = DupMatcher(cache: cache, options: opts)
            m.isCancelled = { c.isCancelled }
            m.onStage = { s, f in DispatchQueue.main.async { self?.stage = s; self?.fraction = f } }
            let raw: [DupMatcher.Raw]
            if opts.scanType == .folders {
                let r = m.folders(files, roots: list.roots); files = r.folders; raw = r.groups
            } else { raw = m.match(&files) }
            // Search terms on top of the scan type: shared properties and how many copies a group may have.
            let refined = opts.alsoSame.isEmpty && opts.minCopies <= 2 && opts.maxCopies <= 0 && !opts.requireReference ? raw
                : DupRefine.apply(raw, files: files, keys: opts.alsoSame, minCopies: opts.minCopies, maxCopies: opts.maxCopies, requireReference: opts.requireReference)
            var res = DupResults.make(files: files, raw: refined, scanType: opts.scanType, mode: opts.mode, ignore: ignore, rule: rule)
            res.unreadable = got.unreadable
            res.roots = list.roots
            res.sortGroups(groupSort)
            var newCache = m.cache
            newCache.prune { FileManager.default.fileExists(atPath: $0) }
            if let d = try? JSONEncoder().encode(newCache) { System.writeOwn(d, to: cacheURL) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false; self.collector = nil; self.fraction = nil
                if c.isCancelled { self.stage = L("Search stopped."); return }
                self.results = res
                self.selection = []
                self.collapsed = []
                self.stage = ""
                self.tool.state.lastDupScan = Date(); self.tool.saveState()
                self.message = res.groups.isEmpty ? L("No duplicates found.") : res.statusLine
                if !res.unreadable.isEmpty { self.message += " " + Lf(L("Folders that couldn't be read: %d."), res.unreadable.count) }
                self.tab = .results
                if self.settings.sounds { System.play("Glass") }
            }
        }
    }

    func cancel(asked: Bool = false) {
        guard busy else { return }
        if !asked {
            let a = System.ask("disk.dupes-cancel", title: L("Stop the search?"), text: L("Nothing found so far is kept."), buttons: [L("Stop"), L("Keep Going")])
            if a != 0 { return }
        }
        cancelled = true
        collector?.cancel()
    }

    func stop() { collector?.cancel() }

    // MARK: Results

    var visible: (rows: [DupResults.Row], matches: Set<Int>) {
        let v = results.rows(filter: filter, regex: options.regexFilter, dupesOnly: dupesOnly, category: category)
        guard !collapsed.isEmpty else { return v }
        return (v.rows.filter { $0.isKept || $0.group >= results.groups.count || !collapsed.contains(results.groups[$0.group].id) }, v.matches)
    }
    func collapseAll() { collapsed = Set(results.groups.map(\.id)) }
    func expandAll() { collapsed = [] }
    func toggleCollapsed(_ group: Int) { guard group < results.groups.count else { return }; let id = results.groups[group].id; if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) } }
    func sort(_ by: DupResults.GroupSort) { update { $0.groupSort = by }; results.sortGroups(by) }

    /// "Clean up safe ones": marks only byte-for-byte copies (never Reference files, hard links or kept copies) and
    /// moves them to the Trash after one question.
    func cleanSafeOnes() {
        guard results.scanType.isExact else { message = L("These are similar matches, not exact copies: review them instead."); return }
        let safe = Set(results.safeOnes())
        guard !safe.isEmpty else { message = L("Nothing is certainly safe to remove: review the results instead."); return }
        let before = results.marked
        results.marked = safe
        if !performMarked(.trash) { results.marked = before }
    }

    func markFlawed() {
        let n = results.markFlawed()
        message = n == 0 ? L("No blurry or noisy shots to mark.") : Lf(L("Marked %d blurry or noisy shots."), n)
    }

    func toggle(_ f: Int) {
        switch results.setMarked(f, !results.marked.contains(f)) {
        case .reference: message = L("Files in a Reference folder are never removed.")
        case .lastCopy:
            if !settings.warnLastCopy || System.ask("disk.last-copy", title: L("Mark every copy in this group?"),
                                                    text: L("Then no copy of this file would be kept."), buttons: [L("Mark Anyway"), L("Cancel")]) == 0 {
                _ = results.setMarked(f, true, confirmLastCopy: true)
            }
        case .done: break
        }
    }

    func markAll() { results.markAll(visible: Set(visible.rows.map(\.file))) }
    func markNone() { results.markNone(visible: Set(visible.rows.map(\.file))) }
    func invert() { results.invert(visible: Set(visible.rows.map(\.file))) }
    func smartSelect() {
        let n = results.smartSelect(settings.smart)
        message = n == 0 ? L("Nothing to select automatically: every copy is kept, referenced or hard-linked.") : Lf(L("Marked %d duplicates."), n)
    }
    func makeKept() {
        let before = results
        let changed = results.makeKept(Array(selection))
        for f in changed {
            if let g = before.group(of: f) { tool.state.learning.noteChoice(kept: results.files[f], over: before.files[before.groups[g].keep]) }
        }
        tool.saveState()
        if let s = tool.state.learning.suggestion {
            let a = System.ask("disk.learn", title: L("Make this a rule?"), text: DupLearning.question(s), buttons: [L("Yes"), L("No")], style: .informational)
            if a == 0 { tool.state.learning.accept(s) } else { tool.state.learning.decline(s) }
            tool.saveState()
        }
    }
    func ignoreSelected() {
        results.ignore(Array(selection), into: &tool.state.ignore)
        tool.saveState()
        selection = []
    }

    /// Acts on the marked files with the chosen removal; failures stay listed with the reason.
    @discardableResult
    func performMarked(_ removal: DupSettings.Removal? = nil, destination: URL? = nil, confirmed: Bool = false) -> Bool {
        let how = removal ?? settings.removal
        let ids = results.marked.sorted()
        guard !ids.isEmpty else { message = L("Mark the copies to remove first."); return false }
        let bytes = ids.reduce(Int64(0)) { $0 + (results.files[$1].links > 1 ? 0 : results.files[$1].allocated) }
        let text = Lf(L("%d files, about %@ freed once the Trash is emptied."), ids.count, size(bytes))
        if how == .delete {
            if System.ask("disk.dupes-delete", title: Lf(L("Delete %d files immediately?"), ids.count), text: L("They can't be put back.") + " " + text,
                          buttons: [L("Delete"), L("Cancel")], style: .critical) != 0 { return false }
        } else if !confirmed, System.ask("disk.dupes-act", title: how.title + "?", text: text, buttons: [how.title, L("Cancel")]) != 0 { return false }
        var target = destination
        if how == .move || how == .copy, target == nil {
            target = System.chooseFolder(title: L("Choose where the files go"))
            if target == nil { return false }
        }
        busy = true
        var done = Set<Int>()
        var failed: [Int: String] = [:]
        var undo: [(URL, URL)] = []
        var logged: [DupRemovalLog.Entry] = []
        for f in ids {
            let file = results.files[f]
            let u = URL(fileURLWithPath: file.path)
            let network = (try? u.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false
            do {
                switch how {
                case .trash:
                    if let dst = try System.trashReturning(u) { undo.append((u, dst)); logged.append(.init(original: file.path, now: dst.path, size: file.allocated, how: how.rawValue, network: network)) }
                    else { logged.append(.init(original: file.path, now: "", size: file.allocated, how: how.rawValue, network: network)) }
                    tool.ownTrashing.insert(file.path)
                case .delete: try System.deleteNow(u); logged.append(.init(original: file.path, now: "", size: file.allocated, how: how.rawValue, network: network))
                case .move, .copy:
                    let rel = options.recreateRelativePath ? results.roots.first { file.path.hasPrefix($0 + "/") }.map { String(file.folder.dropFirst($0.count)) } ?? "" : ""
                    let folder = target!.appendingPathComponent(rel)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let dst = folder.appendingPathComponent(file.name)
                    if how == .move { try System.moveItem(u, to: dst); logged.append(.init(original: file.path, now: dst.path, size: file.allocated, how: how.rawValue, network: network)) }
                    else { try System.copyNew(u, to: dst) }
                case .link:
                    guard let g = results.group(of: f) else { throw ToolError(message: L("No kept copy.")) }
                    try System.link(u, to: URL(fileURLWithPath: results.files[results.groups[g].keep].path), kind: settings.linkKind)
                }
                done.insert(f)
            } catch {
                failed[f] = error.localizedDescription
            }
        }
        if how != .copy && how != .link { results.applyOutcome(done: done, failed: failed) }
        else { results.marked.subtract(done); results.problems = failed }
        if !undo.isEmpty { tool.pushUndo(undo) }
        if how == .trash || how == .delete || how == .move, options.removeEmptyFolders {
            let gone = done.map { results.files[$0].path }
            for folder in EmptyFolders.toRemove(after: gone, roots: results.roots, contents: { try? FileManager.default.contentsOfDirectory(atPath: $0) }) {
                _ = try? System.trashReturning(URL(fileURLWithPath: folder))
            }
        }
        busy = false
        for e in logged { tool.state.removed.add(e) }
        if !logged.isEmpty {
            var batch = DupRemovalLog(); logged.forEach { batch.add($0) }
            message = L("Clean-up complete:") + " " + batch.summary + (failed.isEmpty ? "" : " " + Lf(L("%d failed and stay listed with the reason."), failed.count))
        } else {
            message = Lf(L("%d done."), done.count) + (failed.isEmpty ? "" : " " + Lf(L("%d failed and stay listed with the reason."), failed.count))
        }
        tool.state.addLog("duplicates \(how.rawValue): \(done.count) done, \(failed.count) failed")
        tool.saveState()
        if settings.sounds { System.play(failed.isEmpty ? "Glass" : "Basso") }
        return true
    }

    /// Moves removed files back where they were (not ones deleted outright or on network disks).
    func putBack(_ entries: [DupRemovalLog.Entry], confirmed: Bool = false) {
        let able = entries.filter(\.canPutBack)
        guard !able.isEmpty else { message = L("These files can't be put back: they were deleted outright or were on a network disk."); return }
        if able.count > 1 && !confirmed,
           System.ask("disk.dupes-putback", title: Lf(L("Put back %d files?"), able.count), text: L("Each goes back to the folder it came from."),
                      buttons: [L("Put Back"), L("Cancel")]) != 0 { return }
        var back = Set<String>(), failed: [String] = []
        for e in able {
            let src = URL(fileURLWithPath: e.now), dst = URL(fileURLWithPath: e.original)
            if FileManager.default.fileExists(atPath: dst.path) { failed.append(Lf(L("%@: a file of that name is there again"), dst.lastPathComponent)); continue }
            do {
                try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                try System.moveItem(src, to: dst); back.insert(e.id); tool.ownTrashing.remove(dst.path)
            } catch { failed.append("\(dst.lastPathComponent): \(error.localizedDescription)") }
        }
        tool.state.removed.remove(back)
        tool.saveState()
        message = Lf(L("Put back %d files."), back.count) + (failed.isEmpty ? "" : "\n" + failed.joined(separator: "; "))
        objectWillChange.send()
    }

    /// Clears the saved fingerprints (asks; No is the default).
    func clearCache() {
        guard System.ask("disk.dupes-clear-cache", title: L("Clear the fingerprint cache?"),
                         text: L("The next search reads every file again, which takes longer."), buttons: [L("No"), L("Clear Cache")]) == 1 else { return }
        try? FileManager.default.removeItem(at: tool.hashCacheURL)
        message = L("Cache cleared.")
    }

    func renameSelected() {
        guard selection.count == 1, let f = selection.first else { message = L("Select one file to rename."); return }
        let file = results.files[f]
        guard let typed = System.askText("disk.dupes-rename", title: L("Rename"), text: Lf(L("New name for “%@”:"), file.name), value: file.name) else { return }
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains("/"), name != file.name else { return }
        let dst = URL(fileURLWithPath: file.folder).appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dst.path) { message = Lf(L("“%@” already exists there."), name); return }
        do { try System.moveItem(URL(fileURLWithPath: file.path), to: dst); results.files[f].path = dst.path; message = Lf(L("Renamed to “%@”."), name) }
        catch { message = error.localizedDescription }
    }

    /// The user's command (Settings › Duplicates) for each selected duplicate and its kept copy.
    func runCustomCommand() {
        let cmd = settings.customCommand.trimmingCharacters(in: .whitespaces)
        guard !cmd.isEmpty else { message = L("Set a command in Settings › Disk Space › Duplicates first: %d stands for the duplicate, %k for the kept copy."); return }
        var n = 0
        for f in selection.sorted() {
            guard let g = results.group(of: f) else { continue }
            if System.runCustomCommand(cmd, dupe: results.files[f].path, kept: results.files[results.groups[g].keep].path) == 0 { n += 1 }
        }
        message = Lf(L("Ran the command for %d files."), n)
    }

    func undo() {
        let back = tool.popUndo()
        message = back.isEmpty ? L("There is nothing to undo.") : Lf(L("Put back %d files. Scan again to see them in the results."), back.count)
    }

    func openSelected() {
        let files = selection.map { URL(fileURLWithPath: results.files[$0].path) }
        if files.count > settings.openManyThreshold {
            let a = System.ask("disk.dupes-open-many", title: Lf(L("Open %d files?"), files.count), text: L("Each opens in its app."), buttons: [L("Open"), L("Cancel")])
            if a != 0 { return }
        }
        System.openFiles(files)
    }

    func export(html: Bool) {
        let name = html ? "Duplicates.html" : "Duplicates.csv"
        guard let u = System.chooseSaveURL(name: name, type: html ? .html : .commaSeparatedText) else { return }
        let cols = settings.columns(for: results.mode)
        let text = html ? results.html(columns: cols, title: L("Duplicates")) : results.csv(columns: cols)
        do { try System.write(Data(text.utf8), to: u); message = Lf(L("Exported %@."), u.lastPathComponent) } catch { message = error.localizedDescription }
    }

    // MARK: Saved results and the session

    var sessionURL: URL { tool.resultsFolder.appendingPathComponent("last session.json") }
    func saveSession() {
        guard settings.restoreSession, !results.groups.isEmpty else { return }
        System.writeOwn(results.encoded(), to: sessionURL)
    }
    func restoreIfWanted() {
        guard !restored, settings.restoreSession, results.groups.isEmpty, let d = try? Data(contentsOf: sessionURL) else { restored = true; return }
        restored = true
        if let r = try? DupResults.load(d, exists: { FileManager.default.fileExists(atPath: $0) }) {
            results = options.dropVanished ? r.0 : r.0
            if r.vanished > 0 { message = Lf(L("%d files from the last results are gone and were dropped."), r.vanished) }
            if !results.groups.isEmpty { tab = .results }
        }
    }
}

struct DuplicatesView: View {
    @ObservedObject var session: DupSession

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $session.tab) { ForEach(DupSession.Tab.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 420)
                Spacer()
                if session.busy {
                    if let f = session.fraction { ProgressView(value: f).frame(width: 120) } else { ProgressView().controlSize(.small) }
                    Text(session.stage).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Button(L("Stop")) { session.cancel() }
                } else {
                    Button(L("Search")) { session.scan() }.keyboardShortcut(.defaultAction).anchor("disk.dupes.search")
                }
            }
            .padding(10)
            Divider()
            Group {
                switch session.tab {
                case .folders: DupFoldersPane(session: session)
                case .results: DupResultsPane(session: session)
                case .exclusions: DupExclusionsPane(session: session)
                case .ignored: DupIgnoredPane(session: session)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !session.message.isEmpty {
                Divider()
                HStack { Text(session.message).font(.callout).lineLimit(3).textSelection(.enabled); Spacer()
                    Button { session.message = "" } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).accessibilityLabel(L("Dismiss")) }
                    .padding(8)
            }
        }
        .background { DupKeyCommands(session: session) }
        .sheet(isPresented: $session.showRemoved) { DupRemovedView(session: session) }
    }
}

struct DupFoldersPane: View {
    @ObservedObject var session: DupSession
    var body: some View {
        let s = session.settings
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("Folders to search")).font(.headline)
                    Spacer()
                    Menu(L("Add")) {
                        Button(L("Music Folder")) { session.addFolder(NSHomeDirectory() + "/Music") }
                        Button(L("Pictures Folder")) { session.addFolder(NSHomeDirectory() + "/Pictures") }
                        Button(L("Downloads Folder")) { session.addFolder(NSHomeDirectory() + "/Downloads") }
                    }.fixedSize().help(L("The Photos library itself is left out: removing files inside it damages the library. Photos lists its own duplicates under Utilities › Duplicates."))
                    Button(L("Add Folder…")) { session.chooseFolder() }
                }
                List {
                    ForEach(session.folders.roots, id: \.self) { root in
                        HStack {
                            Image(systemName: "folder")
                            VStack(alignment: .leading, spacing: 0) {
                                Text((root as NSString).lastPathComponent).lineLimit(1)
                                Text((root as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                            }.help(root)
                            Spacer()
                            Picker("", selection: Binding(get: { session.folders.role(of: root, exclusions: s.exclusions) }, set: { session.setRole($0, for: root) })) {
                                ForEach(DupRole.allCases, id: \.self) { Text($0.title).tag($0) }
                            }.labelsHidden().frame(width: 110)
                            Button { session.removeFolder(root) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).accessibilityLabel(L("Remove"))
                        }
                    }
                }
                .frame(minHeight: 120)
                .overlay { if session.folders.roots.isEmpty { Text(L("Drop folders here or use Add Folder.")).foregroundStyle(.secondary) } }
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    for p in providers { _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { session.addFolder(u.path) } } } }
                    return true
                }
                Text(L("Reference folders are searched but never changed: their files are always the kept copy. Adding a folder that contains folders already listed replaces them.")).font(.caption).foregroundStyle(.secondary)
                Text(KeepCriterion.defaultRuleText).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(minWidth: 300, maxWidth: .infinity)
            Divider()
            ScrollView { DupOptionsForm(session: session).padding(12) }.frame(minWidth: 280, idealWidth: 340, maxWidth: 380)
        }
    }
}

struct DupOptionsForm: View {
    @ObservedObject var session: DupSession
    var body: some View {
        let o = session.options
        VStack(alignment: .leading, spacing: 10) {
            Text(L("What to look for")).font(.headline)
            Picker(L("Mode"), selection: Binding(get: { o.mode }, set: { v in session.update { $0.options.mode = v } })) {
                ForEach(DupMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker(L("Match"), selection: Binding(get: { o.scanType }, set: { v in session.update { $0.options.scanType = v } })) {
                ForEach(o.mode.scanTypes, id: \.self) { Text($0.title).tag($0) }
            }
            if !o.scanType.isExact { Text(L("Similar matches aren't exact copies: check them before removing.")).font(.caption).foregroundStyle(.orange) }
            LabeledSlider(title: L("Similarity"), value: Binding(get: { Double(o.similarity) }, set: { v in session.update { $0.options.similarity = Int(v) } }), range: 1...100, step: 1, format: "%.0f %%")
                .greyed(!o.applies(.similarity))
            Toggle(L("Weigh words by length"), isOn: Binding(get: { o.wordWeighting }, set: { v in session.update { $0.options.wordWeighting = v } })).greyed(!o.applies(.wordWeighting))
            Toggle(L("Match similar words"), isOn: Binding(get: { o.similarWords }, set: { v in session.update { $0.options.similarWords = v } })).greyed(!o.applies(.similarWords))
            Toggle(L("Match pictures of different sizes"), isOn: Binding(get: { o.matchDifferentSizes }, set: { v in session.update { $0.options.matchDifferentSizes = v } })).greyed(!o.applies(.pictureSizes))
            Toggle(L("Match rotated pictures"), isOn: Binding(get: { o.matchRotations }, set: { v in session.update { $0.options.matchRotations = v } })).greyed(!o.applies(.rotations))
            Text(L("Copies must also share")).font(.subheadline)
            WrapRow {
                ForEach(DupKey.allCases, id: \.self) { k in
                    Toggle(k.title, isOn: Binding(get: { o.alsoSame.contains(k) }, set: { on in session.update { s in s.options.alsoSame.removeAll { $0 == k }; if on { s.options.alsoSame.append(k) } } }))
                        .toggleStyle(.checkbox)
                }
            }
            HStack {
                Stepper(Lf(L("At least %d copies"), o.minCopies), value: Binding(get: { o.minCopies }, set: { v in session.update { $0.options.minCopies = max(2, v) } }), in: 2...99)
                Stepper(o.maxCopies == 0 ? L("No upper limit") : Lf(L("At most %d"), o.maxCopies), value: Binding(get: { o.maxCopies }, set: { v in session.update { $0.options.maxCopies = max(0, v) } }), in: 0...99)
            }
            Toggle(L("Only groups with a copy in a Reference folder"), isOn: Binding(get: { o.requireReference }, set: { v in session.update { $0.options.requireReference = v } }))
            Divider()
            Text(L("Files")).font(.headline)
            HStack {
                Toggle(L("Ignore files smaller than"), isOn: Binding(get: { o.ignoreSmallerOn }, set: { v in session.update { $0.options.ignoreSmallerOn = v } }))
                TextField("", value: Binding(get: { o.ignoreSmallerKB }, set: { v in session.update { $0.options.ignoreSmallerKB = max(0, v) } }), format: .number).frame(width: 60).greyed(!o.ignoreSmallerOn)
                Text("KB")
            }
            HStack {
                Toggle(L("Ignore files larger than"), isOn: Binding(get: { o.ignoreLargerOn }, set: { v in session.update { $0.options.ignoreLargerOn = v } }))
                TextField("", value: Binding(get: { o.ignoreLargerMB }, set: { v in session.update { $0.options.ignoreLargerMB = max(1, v) } }), format: .number).frame(width: 60).greyed(!o.ignoreLargerOn)
                Text("MB")
            }
            Toggle(L("Compare only the start of very large files (faster, less sure)"), isOn: Binding(get: { o.partialHashOn }, set: { v in session.update { $0.options.partialHashOn = v } })).greyed(!o.applies(.partialHash))
            Toggle(L("Leave out hard links to the same file"), isOn: Binding(get: { o.ignoreHardlinks }, set: { v in session.update { $0.options.ignoreHardlinks = v } }))
            Toggle(L("Remove folders left empty"), isOn: Binding(get: { o.removeEmptyFolders }, set: { v in session.update { $0.options.removeEmptyFolders = v } }))
            Toggle(L("Reuse fingerprints of files whose date changed"), isOn: Binding(get: { o.ignoreChangedDatesInCache }, set: { v in session.update { $0.options.ignoreChangedDatesInCache = v } }))
            Button(L("Clear Cache…")) { session.clearCache() }
            Divider()
            Text(L("Removing")).font(.headline)
            Picker(L("Marked files"), selection: Binding(get: { session.settings.removal }, set: { v in session.update { $0.removal = v } })) {
                ForEach(DupSettings.Removal.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if session.settings.removal == .link {
                Picker(L("Link kind"), selection: Binding(get: { session.settings.linkKind }, set: { v in session.update { $0.linkKind = v } })) {
                    ForEach(DupSettings.LinkKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
        }
    }
}

struct DupResultsPane: View {
    @ObservedObject var session: DupSession
    var body: some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                // Narrow windows trade the sidebar for a category menu in the bar, so the list keeps its room.
                if g.size.width >= 820 && !session.results.groups.isEmpty {
                    DupSidebar(session: session).frame(width: 200)
                    Divider()
                }
                VStack(spacing: 0) {
                    main(narrow: g.size.width < 820)
                    if session.settings.detailsShown, let f = session.selection.first, f < session.results.files.count, !session.results.groups.isEmpty {
                        Divider()
                        DupPreviewPane(session: session, file: f).frame(height: min(240, max(150, g.size.height * 0.36)))
                    }
                }
            }
        }
    }

    @ViewBuilder func main(narrow: Bool) -> some View {
        let r = session.results
        let v = session.visible
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                resultBar(r, wide: true, narrow: narrow)
                resultBar(r, wide: false, narrow: narrow)
            }
            .padding(8)
            Divider()
            if r.groups.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.on.doc").font(.largeTitle).foregroundStyle(.secondary)
                    Text(L("No results yet. Choose folders and press Search.")).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if session.settings.grid {
                    DupGridView(session: session, rows: v.rows)
                } else {
                DupColumnHeader(session: session)
                List(selection: $session.selection) {
                    ForEach(v.rows, id: \.file) { row in DupRowView(session: session, row: row).tag(row.file) }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .contextMenu(forSelectionType: Int.self) { _ in
                    Button(L("Make Kept Copy")) { session.makeKept() }
                    Button(L("Mark or Unmark")) { session.results.markSelected(Array(session.selection)) }
                    Button(L("Open")) { session.openSelected() }
                    Button(L("Show in Finder")) { System.revealAll(session.selection.map { URL(fileURLWithPath: session.results.files[$0].path) }) }
                    Button(L("Rename…")) { session.renameSelected() }.disabled(session.selection.count != 1)
                    Button(L("Run Custom Command")) { session.runCustomCommand() }
                    Button(L("Ignore These Pairs from Now On")) { session.ignoreSelected() }
                    Button(L("Remove from Results")) { session.results.removeFromResults(session.selection); session.selection = [] }
                }
                .onKeyPress(.space) { session.results.markSelected(Array(session.selection)); return .handled }
                }
            }
            Divider()
            HStack(spacing: 8) {
                Text(Lf(L("%@ · %d marked (%@)"), r.statusLine, r.marked.count, session.size(r.markedBytes))).font(.callout).lineLimit(1)
                Spacer()
                Button(L("Removed Files…")) { session.showRemoved = true }.disabled(session.tool.state.removed.entries.isEmpty)
                Button(L("Undo")) { session.undo() }.disabled(!session.tool.canUndo)
                Button(session.settings.removal.title) { session.performMarked() }.disabled(r.marked.isEmpty || session.busy).anchor("disk.dupes.remove")
            }
            .padding(8)
        }
    }

    @ViewBuilder func resultBar(_ r: DupResults, wide: Bool, narrow: Bool) -> some View {
        HStack(spacing: 8) {
            TextField(L("Filter results"), text: $session.filter).textFieldStyle(.roundedBorder).frame(minWidth: 120, maxWidth: 240)
            if narrow && !r.groups.isEmpty {
                Picker("", selection: $session.category) {
                    Text(L("All")).tag(DupResults.Category?.none)
                    ForEach(r.summary(), id: \.0) { c in Text(c.0.title).tag(DupResults.Category?.some(c.0)) }
                }.labelsHidden().frame(width: 120).help(L("Category"))
            }
            Toggle(L("Duplicates only"), isOn: $session.dupesOnly).help(L("Hide the kept copies"))
            Menu(L("Mark")) {
                Button(L("Mark All Shown")) { session.markAll() }
                Button(L("Mark None Shown")) { session.markNone() }
                Button(L("Invert Marking")) { session.invert() }
                Divider()
                Button(L("Smart Select")) { session.smartSelect() }
                Button(L("Mark Blurry and Noisy Shots")) { session.markFlawed() }
                Menu(L("In Every Group")) { ForEach(DupResults.GroupPick.allCases, id: \.self) { p in Button(p.title) { session.results.pick(p) } } }
            }.frame(width: 90)
            if wide {
                Button(L("Make Kept Copy")) { session.makeKept() }.disabled(session.selection.isEmpty)
                Menu(L("Export")) { Button(L("CSV…")) { session.export(html: false) }; Button(L("Web Page…")) { session.export(html: true) } }.frame(width: 90)
            }
            Menu {
                Toggle(L("Values Relative to the Kept Copy"), isOn: Binding(get: { session.settings.deltaValues }, set: { v in session.update { $0.deltaValues = v } }))
                Toggle(L("Preview Pane"), isOn: Binding(get: { session.settings.detailsShown }, set: { v in session.update { $0.detailsShown = v } }))
                Toggle(L("Thumbnails"), isOn: Binding(get: { session.settings.grid }, set: { v in session.update { $0.grid = v } }))
                Divider()
                Picker(L("Sort Groups"), selection: Binding(get: { session.settings.groupSort }, set: { session.sort($0) })) {
                    ForEach(DupResults.GroupSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Button(L("Expand All Groups")) { session.expandAll() }
                Button(L("Collapse All Groups")) { session.collapseAll() }
                Divider()
                DupColumnMenu(session: session)
                Menu(L("Text Size")) {
                    Button(L("Bigger")) { session.update { $0.textScale = min(1.6, $0.textScale + 0.1) } }
                    Button(L("Smaller")) { session.update { $0.textScale = max(0.8, $0.textScale - 0.1) } }
                    Button(L("Actual Size")) { session.update { $0.textScale = 1 } }
                }
                Picker(L("Kept Copy Colour"), selection: Binding(get: { session.settings.keptColour }, set: { v in session.update { $0.keptColour = v } })) {
                    ForEach(DupColour.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker(L("Difference Colour"), selection: Binding(get: { session.settings.diffColour }, set: { v in session.update { $0.diffColour = v } })) {
                    ForEach(DupColour.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } label: { Image(systemName: "eye") }.frame(width: 44).help(L("View")).accessibilityLabel(L("View"))
            Spacer(minLength: 0)
        }
    }
}

struct DupRowView: View {
    @ObservedObject var session: DupSession
    let row: DupResults.Row
    var body: some View {
        // Rows can outlive the results they came from for a moment (a new search replaced them).
        if row.file < session.results.files.count { content }
    }
    @ViewBuilder var content: some View {
        let r = session.results
        let f = r.files[row.file]
        HStack(spacing: 8) {
            if row.isKept {
                Button { session.toggleCollapsed(row.group) } label: {
                    Image(systemName: (row.group < r.groups.count && session.collapsed.contains(r.groups[row.group].id)) ? "chevron.right" : "chevron.down").font(.caption2)
                }.buttonStyle(.borderless).frame(width: 10).accessibilityLabel(L("Show or hide the copies"))
                Image(systemName: f.isReference ? "lock.fill" : "checkmark.seal.fill").foregroundStyle(session.settings.keptColour.color).frame(width: 18)
                    .help(f.isReference ? L("In a Reference folder: never removed") : L("Kept copy"))
            } else {
                Toggle("", isOn: Binding(get: { r.marked.contains(row.file) }, set: { _ in session.toggle(row.file) })).labelsHidden().frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(f.name).fontWeight(row.isKept && session.settings.boldKept ? .semibold : .regular).lineLimit(1)
                    .foregroundStyle(row.isKept ? session.settings.keptColour.color : .primary)
                Text(f.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let p = r.problems[row.file] { Text(p).font(.caption).foregroundStyle(.red).lineLimit(2) }
            }
            .padding(.leading, row.isKept ? 0 : 16)
            Spacer()
            if !f.flaw.isEmpty { Image(systemName: "camera.metering.unknown").foregroundStyle(.orange).help(DupFileExtras.flawTitle(f.flaw)) }
            if !row.isKept {
                let diffs = r.differences(row.file)
                HStack(spacing: 2) {
                    ForEach(diffs, id: \.self) { d in Image(systemName: DupResults.differenceTitle(d).symbol).font(.caption2).foregroundStyle(session.settings.diffColour.color).help(DupResults.differenceTitle(d).title) }
                }
                if diffs.isEmpty && r.scanType.isExact { Text(L("no differences")).font(.caption2).foregroundStyle(.tertiary) }
            }
            if !r.scanType.isExact, !row.isKept, let g = r.group(of: row.file), let pc = r.groups[g].percent[row.file] { Text("\(pc) %").font(.caption).monospacedDigit() }
            let delta = session.settings.deltaValues
            Text(r.value(.size, file: row.file, delta: delta, style: session.tool.settings.space.sizeStyle)).monospacedDigit().foregroundStyle(.secondary)
            Text(delta && !row.isKept ? r.value(.modified, file: row.file, delta: true) : f.modified.formatted(date: .numeric, time: .omitted)).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 80, alignment: .trailing)
            ForEach(session.extraColumns, id: \.self) { c in
                Text(r.value(c, file: row.file, delta: delta, style: session.tool.settings.space.sizeStyle)).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: DupColumnHeader.width(c), alignment: .trailing)
            }
        }
        .font(.system(size: NSFont.systemFontSize * session.settings.textScale))
        .accessibilityElement(children: .combine)
    }
}

struct DupExclusionsPane: View {
    @ObservedObject var session: DupSession
    var body: some View {
        let e = session.settings.exclusions
        let test = e.test(session.exclusionTest)
        VStack(alignment: .leading, spacing: 8) {
            Toggle(L("Use exclusion rules"), isOn: Binding(get: { session.settings.exclusionsOn }, set: { v in session.update { $0.exclusionsOn = v } }))
            Text(L("Names and paths that match are left out. A rule without “/” tests the name; with “/” the whole path. * and ? are wildcards; rules are case-sensitive.")).font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField(L("New rule, e.g. *.tmp"), text: $session.newExclusion).textFieldStyle(.roundedBorder)
                Button(L("Add")) {
                    var l = e
                    if let err = l.add(session.newExclusion) { session.message = err } else { session.update { $0.exclusions = l }; session.newExclusion = "" }
                }.disabled(session.newExclusion.isEmpty)
            }
            List {
                ForEach(Array(e.rules.enumerated()), id: \.offset) { i, rule in
                    HStack {
                        Toggle("", isOn: Binding(get: { rule.enabled }, set: { v in var l = e; if let err = l.setEnabled(i, v) { session.message = err } else { session.update { $0.exclusions = l } } })).labelsHidden()
                        Text(rule.pattern).font(.body.monospaced())
                        if let err = e.error(at: i) { Text(err).font(.caption).foregroundStyle(.red) }
                        Spacer()
                        if !session.exclusionTest.isEmpty && i < test.rules.count && test.rules[i] { Text(L("matches")).font(.caption).foregroundStyle(.orange) }
                    }
                }
                .onDelete { idx in var l = e; l.rules.remove(atOffsets: idx); session.update { $0.exclusions = l } }
            }
            HStack {
                TextField(L("Test a name or path"), text: $session.exclusionTest).textFieldStyle(.roundedBorder)
                Button(L("Restore Defaults")) { var l = e; l.restoreDefaults(); session.update { $0.exclusions = l } }
            }
        }
        .padding(12)
    }
}

struct DupIgnoredPane: View {
    @ObservedObject var session: DupSession
    var body: some View {
        let pairs = session.tool.state.ignore.pairs
        VStack(alignment: .leading, spacing: 8) {
            Text(L("These pairs are never shown as duplicates again.")).font(.caption).foregroundStyle(.secondary)
            List {
                ForEach(Array(pairs.enumerated()), id: \.offset) { _, p in
                    VStack(alignment: .leading) { Text(p.first ?? "").lineLimit(1).truncationMode(.middle); Text(p.last ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
                .onDelete { idx in session.tool.state.ignore.remove(at: idx); session.tool.saveState(); session.objectWillChange.send() }
            }
            .overlay { if pairs.isEmpty { Text(L("No ignored pairs.")).foregroundStyle(.secondary) } }
            HStack { Spacer(); Button(L("Clear All")) { session.tool.state.ignore.clear(); session.tool.saveState(); session.objectWillChange.send() }.disabled(pairs.isEmpty) }
        }
        .padding(12)
    }
}
