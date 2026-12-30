import AppKit
import SwiftUI
import ToolboxCore

/// The hosts editor: profiles (local, remote, combined), the one that is active is the system hosts file. Edits are
/// kept per profile until Save; a save writes once (one password prompt for the active profile), keeps the user's
/// layout, and asks before overwriting a change another app made.
final class HostsSession: ObservableObject {
    unowned let tool: NetworkTool
    @Published var library = HostsLibrary()
    @Published var selected = ""
    /// Working text and saved text of each profile (unsaved = they differ).
    @Published private(set) var working: [String: String] = [:]
    @Published private(set) var saved: [String: String] = [:]
    @Published private(set) var doc = HostsDocument(text: "")
    @Published var tableSelection: Set<Int> = []
    @Published var filter = HostsFilter()
    @Published var showFilter = false
    @Published var textMode = false
    @Published var outsideChange = false
    @Published var status = ""
    @Published var statusIsError = false
    @Published var busy = false
    @Published var draft: EntryDraft?
    @Published var additionalDraft: String?
    @Published var remoteDraft: String?
    @Published var renaming: String?
    @Published var pings: [Int: PingState] = [:]
    @Published var warningShown = false
    @Published var downloading = 0
    @Published private(set) var version = 0

    enum PingState: Equatable { case busy, reachable, unreachable }

    struct EntryDraft: Equatable, Identifiable {
        var id: Int?
        var address = ""
        var names = ""
        var comment = ""
        var active = true
        var identity: String { id.map(String.init) ?? "new" }
    }

    private var undo: [String: [String]] = [:]
    private var redo: [String: [String]] = [:]
    /// The system file's text as we last read or wrote it (a different text on disk = changed outside).
    private(set) var systemExpected: String?
    private var acceptedOutside: String?
    private var backedUp = false
    private var watcher: AnyObject?
    private var pathWatcher: AnyObject?
    private var remoteTimer: Timer?
    private(set) var loaded = false
    var windowOpen = false

    init(tool: NetworkTool) { self.tool = tool }

    var settings: HostsSettings { tool.settings.hosts }
    var folder: URL { tool.folder.appendingPathComponent("Hosts") }
    var libraryURL: URL { folder.appendingPathComponent(HostsLibrary.fileName) }
    func fileURL(_ id: String) -> URL { folder.appendingPathComponent(id + ".hosts") }
    var backupFolder: URL { settings.backupFolder.isEmpty ? tool.folder.appendingPathComponent("Hosts Backups") : URL(fileURLWithPath: (settings.backupFolder as NSString).expandingTildeInPath) }

    // MARK: Loading

    func readSystem() -> String? { System.readHosts().map { HostsEncoding.decode($0).text } }

    /// Reads the profiles; on the first run the current hosts file is kept as "Original File" and is active.
    func load() {
        library = HostsLibrary.decode(try? Data(contentsOf: libraryURL))
        working = [:]; saved = [:]
        let system = readSystem()
        if library.profiles.isEmpty {
            var p = HostsProfile(name: L("Original File"), kind: .local)
            p.isOriginal = true
            library.profiles = [p]
            library.activeID = p.id
            System.writeOwn(Data((system ?? HostsLibrary.defaultLocalText).utf8), to: fileURL(p.id))
            saveLibrary()
        }
        for p in library.profiles { saved[p.id] = readProfile(p) }
        working = saved
        systemExpected = system
        if !library.profiles.contains(where: { $0.id == selected }) { selected = library.activeID ?? library.ordered.first?.id ?? "" }
        loaded = true
        rebuild()
        // Changed while we weren't looking: the active profile and the file differ.
        if let s = system, let a = library.active, (activeText(a) ?? s) != s { outsideChange = true }
    }

    func readProfile(_ p: HostsProfile) -> String {
        if p.kind == .combined { return combinedText(p) }
        return (try? Data(contentsOf: fileURL(p.id))).map { HostsEncoding.decode($0).text } ?? ""
    }

    func combinedText(_ p: HostsProfile) -> String {
        HostsLibrary.combinedText(p.members.compactMap { id in library.profile(id).map { ($0.name, saved[$0.id] ?? readProfile($0)) } })
    }

    /// The text the active profile puts in the system file (its saved text; combined files rebuilt).
    func activeText(_ p: HostsProfile) -> String? {
        if p.kind == .remote && p.downloaded == nil { return nil }
        return p.kind == .combined ? combinedText(p) : saved[p.id]
    }

    func saveLibrary() { System.writeOwn(library.encoded(), to: libraryURL) }

    // MARK: Selection and edits

    var current: HostsProfile? { library.profile(selected) }
    var text: String { working[selected] ?? "" }
    func isDirty(_ id: String) -> Bool { (working[id] ?? "") != (saved[id] ?? "") }
    var dirty: Bool { isDirty(selected) }
    var anyDirty: Bool { library.profiles.contains { isDirty($0.id) } }
    var readOnly: Bool { current?.isReadOnly ?? true }
    var style: HostsStyle { doc.detectedStyle(indentActive: settings.indentActive) }
    var duplicates: Set<Int> { doc.duplicates(loopbackCounts: settings.loopbackDuplicates) }
    var visibleEntries: [HostsEntry] { let d = duplicates; return doc.orderedEntries.filter { filter.matches($0, duplicates: d) } }
    var canUndo: Bool { !(undo[selected] ?? []).isEmpty }
    var canRedo: Bool { !(redo[selected] ?? []).isEmpty }

    func select(_ id: String) {
        guard id != selected, library.profile(id) != nil else { return }
        selected = id
        tableSelection = []
        pings = [:]
        rebuild()
    }

    func rebuild() {
        doc = HostsDocument(text: text)
        version += 1
    }

    /// Replaces the working text (one undo step).
    func setText(_ t: String, undoable: Bool = true) {
        guard !readOnly, t != text else { return }
        if undoable { undo[selected, default: []].append(text); redo[selected] = [] }
        working[selected] = t
        rebuild()
    }

    /// The text view types here: one undo step per pause is the text view's own job, so no step here.
    func textEdited(_ t: String) {
        guard !readOnly, t != text else { return }
        if (undo[selected] ?? []).last != text { undo[selected, default: []].append(text); redo[selected] = [] }
        working[selected] = t
        doc = HostsDocument(text: t)
    }

    func edit(_ f: (inout HostsDocument) -> Void) {
        var d = doc
        f(&d)
        setText(d.text)
    }

    func undoStep() {
        guard var u = undo[selected], let last = u.popLast() else { return }
        redo[selected, default: []].append(text)
        undo[selected] = u
        working[selected] = last
        rebuild()
    }

    func redoStep() {
        guard var r = redo[selected], let next = r.popLast() else { return }
        undo[selected, default: []].append(text)
        redo[selected] = r
        working[selected] = next
        rebuild()
    }

    func revert() { setText(saved[selected] ?? "") }

    // MARK: Entries

    func newEntry() { guard !readOnly else { return }; draft = EntryDraft() }

    func editEntry(_ id: Int) {
        guard !readOnly, let e = doc.entry(id) else { return }
        draft = EntryDraft(id: id, address: e.address, names: e.namesText, comment: e.comment, active: e.active)
    }

    /// The copy is a pre-filled new entry that goes to the end.
    func duplicateEntry(_ id: Int) {
        guard !readOnly, let e = doc.entry(id) else { return }
        draft = EntryDraft(id: nil, address: e.address, names: e.namesText, comment: e.comment, active: e.active)
    }

    func commit(_ d: EntryDraft) {
        let e = HostsEntry(id: d.id ?? 0, address: d.address.trimmingCharacters(in: .whitespaces), names: HostsEntry.splitNames(d.names), comment: d.comment.trimmingCharacters(in: .whitespaces), active: d.active)
        let s = style
        if d.id != nil { edit { $0.update(e, style: s) } } else { edit { $0.add(e, style: s) } }
        if let id = d.id { pings[id] = nil }
        draft = nil
    }

    func setActive(_ id: Int, _ on: Bool) { guard !readOnly else { return }; edit { $0.setActive(id, on) } }

    /// Asks first ("Are you sure…"), titled with the entry's address.
    func deleteEntries(_ ids: Set<Int>) {
        guard !readOnly, !ids.isEmpty else { return }
        let first = ids.compactMap { doc.entry($0) }.first
        let title = ids.count == 1 ? (first?.address ?? "") : Lf(L("%d entries"), ids.count)
        let a = System.ask("network.hosts.delete", title: title, text: ids.count == 1 ? L("Are you sure you want to delete this entry?") : L("Are you sure you want to delete these entries?"), buttons: [L("Delete"), L("Cancel")])
        guard a == 0 else { return }
        edit { d in for i in ids { d.delete(i) } }
        tableSelection.subtract(ids)
    }

    func move(_ id: Int, by delta: Int) { guard !readOnly, !filter.isOn else { return }; edit { $0.move(id, by: delta) } }
    func move(fromOffsets s: IndexSet, toOffset d: Int) { guard !readOnly, !filter.isOn else { return }; edit { $0.move(fromOffsets: s, toOffset: d) } }

    func editAdditional() { guard !readOnly else { return }; additionalDraft = doc.additionalText }
    func commitAdditional(_ t: String) {
        let top = settings.additionalAtTop
        edit { $0.setAdditional(t, atTop: top) }
        additionalDraft = nil
    }

    var hasLongLines: Bool { doc.orderedEntries.contains(where: \.isLong) }
    var showLongLineTip: Bool { hasLongLines && !tool.state.shownLongLineTip.contains(selected) && !readOnly }
    func splitLongLines() { let s = style; edit { _ = $0.splitLongLines(style: s) }; dismissLongLineTip() }
    func dismissLongLineTip() { tool.state.shownLongLineTip.append(selected); tool.saveState(); objectWillChange.send() }

    /// Busy, then reachable or unreachable (gives up after 4 s; one try per press).
    func ping(_ id: Int) {
        guard let e = doc.entry(id) else { return }
        pings[id] = .busy
        let address = e.address
        let work = { [weak self] in
            let r = System.makeProber().ping(address, timeoutMs: 4000)
            let done: () -> Void = { self?.pings[id] = { if case .reply = r { return .reachable } else { return .unreachable } }() }
            if Thread.isMainThread { done() } else { DispatchQueue.main.async(execute: done) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }

    func copyEntries(_ ids: Set<Int>) {
        let lines = doc.orderedEntries.filter { ids.contains($0.id) }.map { HostsDocument.render($0, style: style) }
        if !lines.isEmpty { System.copy(lines.joined(separator: "\n")) }
    }

    // MARK: Saving and activating

    func note(_ s: String, error: Bool = false) {
        status = s; statusIsError = error
        if error { tool.model.log.log("Hosts: " + s) }
        if !s.isEmpty { appendLog(error ? L("Problem: ") + s : s) }
    }

    /// Before writing the system file: if another app changed it since we read it, ask (Overwrite / Reload).
    private func confirmOverwrite() -> Bool {
        guard let disk = readSystem(), let expected = systemExpected, disk != expected, disk != acceptedOutside else { return true }
        let a = System.ask("network.hosts.outside", title: L("The hosts file changed outside"),
                           text: L("Another app changed the hosts file after it was read here. Overwrite it with your version, or reload its version?"),
                           buttons: [L("Overwrite"), L("Reload"), L("Cancel")])
        if a == 1 { reloadOutside() }
        return a == 0
    }

    /// Writes the system file once (with the backup the first time in a session); false when it failed.
    private func writeSystem(_ t: String, reason: String) -> Bool {
        if settings.backups && !backedUp, let data = System.readHosts() {
            let dest = backupFolder.appendingPathComponent(HostsBackups.name(at: Date()))
            do { try System.write(data, to: dest); backedUp = true } catch { note(Lf(L("The backup copy couldn't be made: %@"), error.localizedDescription), error: true) }
        }
        let data = HostsEncoding.encode(t, bom: settings.encoding == .utf8BOM)
        busy = true
        defer { busy = false }
        switch System.writeHosts(data, flush: true, reason: reason, temp: tool.folder.appendingPathComponent("hosts.new")) {
        case .success:
            systemExpected = t
            acceptedOutside = nil
            outsideChange = false
            return true
        case .failure(let e):
            note(e.cancelled ? L("Not saved: the password was cancelled.") : Lf(L("Not saved: %@"), e.message), error: true)
            return false
        }
    }

    /// Save (⌘S): the active profile writes the system file first; if that fails the profile stays unsaved.
    func save() {
        guard let p = current, p.kind == .local, dirty else { return }
        let t = text
        if library.activeID == p.id {
            guard confirmOverwrite() else { return }
            guard writeSystem(t, reason: Lf(L("%@ wants to save the hosts file."), AppInfo.name)) else { return }
        }
        System.writeOwn(Data(t.utf8), to: fileURL(p.id))
        saved[p.id] = t
        note(Lf(L("Saved “%@”."), p.name))
        memberChanged(p.id, why: Lf(L("“%@” was saved"), p.name))
        objectWillChange.send()
    }

    /// Makes a profile the system hosts file (one prompt covers writing and flushing the DNS cache).
    @discardableResult
    func activate(_ id: String, fromShortcut: Bool = false) -> Bool {
        guard let p = library.profile(id) else { return false }
        if isDirty(id) && p.kind == .local {
            let a = System.ask("network.hosts.activate-unsaved", title: Lf(L("“%@” has unsaved changes"), p.name), text: L("Save them and make it the hosts file?"), buttons: [L("Save and Activate"), L("Cancel")])
            guard a == 0 else { return false }
            System.writeOwn(Data((working[id] ?? "").utf8), to: fileURL(id))
            saved[id] = working[id]
        }
        guard let t = activeText(p) else { note(Lf(L("“%@” hasn't been downloaded yet."), p.name), error: true); return false }
        guard confirmOverwrite() else { return false }
        guard writeSystem(t, reason: Lf(L("%@ wants to make “%@” the hosts file."), AppInfo.name, p.name)) else { return false }
        library.activeID = id
        library.modify(id) { $0.updateReady = false }
        saveLibrary()
        note(Lf(L("“%@” is now the hosts file."), p.name))
        if settings.notifyActivated { System.notify(L("Hosts file activated"), body: p.name, id: "network.hosts.activated") }
        tool.menuChanged()
        return true
    }

    /// Previous / next profile (shortcuts): Local, Remote, Combined, wrapping, skipping files not downloaded.
    func step(_ delta: Int) {
        ensureLoaded()
        guard let next = library.step(from: library.activeID, by: delta) else { return }
        activate(next.id, fromShortcut: true)
    }

    func ensureLoaded() { if !loaded { load() } }

    /// "Update ready": an active remote or combined profile changed in the background; Apply asks for the password.
    var updateReady: HostsProfile? { library.active.flatMap { $0.updateReady ? $0 : nil } }
    func applyUpdate() { if let p = updateReady { activate(p.id) } }

    /// A member changed: combined profiles that include it are rebuilt; an active one waits for Apply.
    func memberChanged(_ id: String, why: String) {
        for c in library.combinedContaining(id) {
            saved[c.id] = combinedText(c); working[c.id] = saved[c.id]
            if library.activeID == c.id {
                library.modify(c.id) { $0.updateReady = true }
                note(Lf(L("Update ready for “%@” (%@). Click Apply to put it in the hosts file."), c.name, why))
            }
        }
        if library.active?.kind == .remote, library.activeID == id, let p = library.profile(id), p.downloaded != nil, systemExpected != saved[id] {
            library.modify(id) { $0.updateReady = true }
        }
        saveLibrary()
        if library.profile(selected)?.kind == .combined { rebuild() }
        tool.menuChanged()
    }

    // MARK: Changes made by other apps

    /// Watches the file while the editor is open, or while "offer to put it back" is on (no polling).
    func syncWatcher() {
        let want = tool.active && tool.partOn("hosts") && (windowOpen || (settings.offerRestore && library.activeID != nil))
        if want && watcher == nil && !System.selfTest { watcher = System.watchHosts { [weak self] in self?.systemChanged() } }
        if want && System.selfTest && !watching { watching = true; _ = System.watchHosts { [weak self] in self?.systemChanged() } }
        if !want { System.stopWatching(watcher); watcher = nil; watching = false }
    }
    private var watching = false

    func systemChanged() {
        guard watching || watcher != nil else { return }
        let disk = readSystem() ?? ""
        guard disk != systemExpected, disk != acceptedOutside else { return }   // our own save, or already known
        outsideChange = true
        tool.traffic.alert(.hostsChanged, L("Another app changed the hosts file."))
        if settings.offerRestore, let a = library.active, let t = activeText(a) {
            let r = System.ask("network.hosts.restore", title: L("Another app changed the hosts file"), text: Lf(L("Put “%@” back?"), a.name), buttons: [L("Put It Back"), L("Keep the Change")])
            if r == 0, writeSystem(t, reason: Lf(L("%@ wants to put “%@” back in the hosts file."), AppInfo.name, a.name)) {
                System.notify(L("Hosts file restored"), body: Lf(L("Another app changed the hosts file; “%@” was put back."), a.name), id: "network.hosts.restored")
            }
        }
    }

    /// Reload: the file's text becomes the active profile's working text (rows update in place; nothing is saved).
    func reloadOutside() {
        let disk = readSystem() ?? ""
        systemExpected = disk
        acceptedOutside = nil
        outsideChange = false
        guard let a = library.active, a.kind == .local else { note(L("The hosts file was reloaded.")); return }
        let old = doc.orderedEntries
        if selected != a.id { selected = a.id }
        if disk != text {
            undo[a.id, default: []].append(text)
            working[a.id] = disk
            rebuild()
            let fresh = Dictionary(uniqueKeysWithValues: doc.orderedEntries.map { ($0.id, $0) })
            for e in old where fresh[e.id] != e { pings[e.id] = nil }
        }
        note(Lf(L("Reloaded the hosts file into “%@”. Save to keep it."), a.name))
    }

    /// Keep mine: the banner goes; the next save overwrites without asking again for this change.
    func keepMine() { acceptedOutside = readSystem(); outsideChange = false }

    // MARK: Profiles

    func newLocal() {
        let p = HostsProfile(name: library.uniqueName(L("Hosts File")), kind: .local)
        library.profiles.append(p)
        System.writeOwn(Data(HostsLibrary.defaultLocalText.utf8), to: fileURL(p.id))
        saved[p.id] = HostsLibrary.defaultLocalText; working[p.id] = saved[p.id]
        saveLibrary()
        select(p.id)
        renaming = p.id
        tool.menuChanged()
    }

    func newCombined() {
        guard !library.combinable.isEmpty else { note(L("No hosts files are available to combine."), error: true); return }
        let p = HostsProfile(name: library.uniqueName(L("Combined File")), kind: .combined)
        library.profiles.append(p)
        saved[p.id] = ""; working[p.id] = ""
        saveLibrary()
        select(p.id)
        renaming = p.id
        tool.menuChanged()
    }

    func toggleMember(_ member: String, in combined: String) {
        guard let c = library.profile(combined), c.kind == .combined else { return }
        library.modify(combined) { if $0.members.contains(member) { $0.members.removeAll { $0 == member } } else { $0.members.append(member) } }
        let t = combinedText(library.profile(combined)!)
        saved[combined] = t; working[combined] = t
        if library.activeID == combined { library.modify(combined) { $0.updateReady = true }; note(Lf(L("Update ready for “%@”. Click Apply to put it in the hosts file."), c.name)) }
        saveLibrary()
        rebuild()
    }

    /// Adds a remote profile (http and https only; an address already added is selected instead).
    func addRemote(_ s: String) {
        guard let url = HostsLibrary.remoteURL(s) else { note(L("Type an http:// or https:// address."), error: true); return }
        if let existing = library.profiles.first(where: { $0.kind == .remote && $0.url == url.absoluteString }) {
            select(existing.id); remoteDraft = nil
            note(Lf(L("That address is already added as “%@”."), existing.name))
            return
        }
        var p = HostsProfile(name: library.remoteName(for: url), kind: .remote)
        p.url = url.absoluteString
        library.profiles.append(p)
        saved[p.id] = ""; working[p.id] = ""
        saveLibrary()
        remoteDraft = nil
        select(p.id)
        updateRemotes(only: [p.id])
        syncRemoteTimer()
        tool.menuChanged()
    }

    /// Opening or dropping a file imports a local copy named after it; one already in the list is selected.
    /// Something dropped on the window: a file becomes a local profile, a web link a remote one.
    func dropped(_ url: URL) {
        if url.isFileURL { importFile(url) } else { addRemote(url.absoluteString) }
    }

    func importFile(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { note(Lf(L("“%@” couldn't be read."), url.lastPathComponent), error: true); return }
        let t = HostsEncoding.decode(data).text
        if let same = library.profiles.first(where: { $0.kind == .local && saved[$0.id] == t }) { select(same.id); return }
        let p = HostsProfile(name: library.importName(for: url.lastPathComponent), kind: .local)
        library.profiles.append(p)
        System.writeOwn(Data(t.utf8), to: fileURL(p.id))
        saved[p.id] = t; working[p.id] = t
        saveLibrary()
        select(p.id)
        tool.menuChanged()
    }

    func rename(_ id: String, to name: String) {
        renaming = nil
        do {
            guard try library.rename(id, to: name) else { return }
            saveLibrary()
            memberChanged(id, why: L("a member was renamed"))
            tool.menuChanged()
        } catch {
            System.ask("network.hosts.rename", title: L("The name can't be used"), text: error.localizedDescription, buttons: [L("OK")], style: .informational)
        }
    }

    /// Always to the Trash, after a question that names the profile that becomes active.
    func remove(_ id: String) {
        guard library.canRemove, let p = library.profile(id) else { return }
        var text = L("It goes to the Trash.")
        let next = library.successorOnRemove(id)
        if let n = next { text += " " + Lf(L("“%@” will become the hosts file."), n.name) }
        guard System.ask("network.hosts.remove", title: Lf(L("Remove “%@”?"), p.name), text: text, buttons: [L("Move to Trash"), L("Cancel")]) == 0 else { return }
        if let n = next, !activate(n.id) { return }
        if p.kind != .combined { try? System.trash(fileURL(id)) }
        library.remove(id)
        saved[id] = nil; working[id] = nil; undo[id] = nil; redo[id] = nil
        saveLibrary()
        memberChanged(id, why: Lf(L("“%@” was removed"), p.name))
        if selected == id { selected = library.activeID ?? library.ordered.first?.id ?? ""; rebuild() }
        syncRemoteTimer()
        tool.menuChanged()
    }

    /// An editable local copy with the same name; the remote one is removed (if it was active, the copy is).
    func moveToLocal(_ id: String) {
        guard let r = library.profile(id), r.kind == .remote else { return }
        var p = HostsProfile(name: r.name, kind: .local)
        let t = saved[id] ?? ""
        library.profiles.removeAll { $0.id == id }
        p.name = library.uniqueName(r.name)
        library.profiles.append(p)
        for i in library.profiles.indices { library.profiles[i].members = library.profiles[i].members.map { $0 == id ? p.id : $0 } }
        if library.activeID == id { library.activeID = p.id }
        System.writeOwn(Data(t.utf8), to: fileURL(p.id))
        try? System.trash(fileURL(id))
        saved[p.id] = t; working[p.id] = t; saved[id] = nil; working[id] = nil
        saveLibrary()
        select(p.id)
        syncRemoteTimer()
        tool.menuChanged()
    }

    func showInFinder(_ id: String) { System.reveal(fileURL(id)) }
    func openURL(_ id: String) { if let s = library.profile(id)?.url, let u = URL(string: s) { System.open(u) } }
    func openInEditor() { System.open(System.hostsURL) }

    // MARK: Remote downloads

    var remotes: [HostsProfile] { library.profiles.filter { $0.kind == .remote } }

    /// Downloads remote files (all, or some). Unchanged replies do nothing; a changed file is saved and notified;
    /// "Failed to download" is notified once until it works again; an active file waits as "update ready".
    func updateRemotes(only: [String]? = nil, manual: Bool = false) {
        if manual && downloading > 0 { return }
        let list = remotes.filter { only == nil || only!.contains($0.id) }
        guard !list.isEmpty else { return }
        remoteTimer?.invalidate(); remoteTimer = nil
        for p in list {
            guard let url = URL(string: p.url) else { continue }
            downloading += 1
            let previous = saved[p.id]
            let first = p.downloaded == nil
            let lm = p.lastModified
            Task { @MainActor [weak self] in
                let result: (RemoteHosts.Outcome, String)
                do {
                    let reply = try await System.fetchRemote(url, lastModified: lm)
                    result = (RemoteHosts.evaluate(reply, previousText: first ? nil : previous, previousLastModified: lm), reply.lastModified)
                } catch let e as URLError where e.code == .notConnectedToInternet {
                    result = (.failed(L("Not connected to the Internet.")), lm)
                } catch {
                    result = (.failed(Lf(L("Failed to download: %@"), error.localizedDescription)), lm)
                }
                let (outcome, lastModified) = result
                self?.finished(p.id, outcome, lastModified: lastModified, first: first)
            }
        }
    }

    private func finished(_ id: String, _ outcome: RemoteHosts.Outcome, lastModified: String, first: Bool) {
        downloading -= 1
        guard let p = library.profile(id) else { return }
        switch outcome {
        case .unchanged:
            library.modify(id) { $0.lastError = ""; $0.failureNotified = false; if $0.downloaded == nil { $0.downloaded = Date() } }
        case .updated(let t):
            System.writeOwn(Data(t.utf8), to: fileURL(id))
            saved[id] = t; working[id] = t
            library.modify(id) { $0.lastError = ""; $0.failureNotified = false; $0.downloaded = Date(); $0.lastModified = lastModified }
            if !first { System.notify(L("Hosts file updated"), body: p.name, id: "network.hosts.updated." + id) }
            appendLog(Lf(L("Downloaded a new version of “%@”."), p.name))
            if library.activeID == id { library.modify(id) { $0.updateReady = true }; note(Lf(L("Update ready for “%@”. Click Apply to put it in the hosts file."), p.name)) }
            memberChanged(id, why: Lf(L("“%@” was updated"), p.name))
            if selected == id { rebuild() }
        case .refused(let why), .failed(let why):
            library.modify(id) { $0.lastError = why }
            if p.lastError != why { appendLog(Lf(L("Couldn't download “%@”: %@"), p.name, why)) }
            if !p.failureNotified {
                System.notify(L("Failed to download"), body: "\(p.name): \(why)", id: "network.hosts.failed." + id)
                library.modify(id) { $0.failureNotified = true }
            }
        }
        saveLibrary()
        tool.menuChanged()
        if downloading == 0 { syncRemoteTimer() }
    }

    /// One timer of the chosen interval, started when the last download ends; stopped while offline.
    func syncRemoteTimer() {
        remoteTimer?.invalidate(); remoteTimer = nil
        let want = tool.active && tool.partOn("hosts") && !remotes.isEmpty
        if want && pathWatcher == nil && !watchingPath {
            watchingPath = true
            pathWatcher = System.watchPath { [weak self] online in self?.networkChanged(online) }
        }
        if !want { System.stopWatching(pathWatcher); pathWatcher = nil; watchingPath = false; return }
        guard online, downloading == 0, !System.selfTest else { return }
        let t = Timer(timeInterval: settings.remoteInterval, repeats: false) { [weak self] _ in self?.updateRemotes() }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        remoteTimer = t
    }
    private var watchingPath = false
    private(set) var online = true
    var timerRunning: Bool { remoteTimer != nil }

    func networkChanged(_ isOnline: Bool) {
        let was = online
        online = isOnline
        if !isOnline { remoteTimer?.invalidate(); remoteTimer = nil; return }
        if !was {
            if RemoteHosts.onReconnect(remotes) { updateRemotes() } else { syncRemoteTimer() }
        }
    }

    func stop() {
        remoteTimer?.invalidate(); remoteTimer = nil
        System.stopWatching(watcher); watcher = nil; watching = false
        System.stopWatching(pathWatcher); pathWatcher = nil; watchingPath = false
    }

    /// Start-up clean-up of old backups (only files named like backups; to the Trash).
    func cleanBackups() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: backupFolder.path) else { return }
        let files: [(name: String, created: Date)] = names.compactMap { n in
            let u = backupFolder.appendingPathComponent(n)
            guard let d = (try? u.resourceValues(forKeys: [.creationDateKey]))?.creationDate else { return nil }
            return (n, d)
        }
        for n in HostsBackups.toDelete(files, mode: settings.cleanup, keep: settings.keepCount, days: settings.keepDays, now: Date()) {
            try? System.trash(backupFolder.appendingPathComponent(n))
        }
    }

    // MARK: Menu

    /// Group titles only when files exist in more than one group; files not downloaded are greyed out.
    func profileMenuItems() -> [NSMenuItem] {
        ensureLoaded()
        var out: [NSMenuItem] = []
        let groups = HostsProfileKind.allCases.filter { k in library.profiles.contains { $0.kind == k } }
        for k in groups {
            if groups.count > 1 {
                let h = NSMenuItem(title: k.title, action: nil, keyEquivalent: "")
                h.isEnabled = false
                out.append(h)
            }
            for p in library.ordered where p.kind == k {
                let i = ClosureMenuItem(title: p.name) { [weak self] in self?.activate(p.id) }
                i.state = library.activeID == p.id ? .on : .off
                i.isEnabled = p.isAvailable
                if groups.count > 1 { i.indentationLevel = 1 }
                out.append(i)
            }
        }
        if let u = updateReady { out.append(ClosureMenuItem(title: Lf(L("Apply Update to “%@”…"), u.name)) { [weak self] in self?.applyUpdate() }) }
        if !remotes.isEmpty { out.append(ClosureMenuItem(title: L("Update Remote Files")) { [weak self] in self?.updateRemotes(manual: true) }) }
        return out
    }
}
