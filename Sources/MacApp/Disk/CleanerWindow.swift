import AppKit
import SwiftUI
import ToolboxCore

/// The cleaner: junk by category (reviewed before anything goes, to the Trash), large and old files, downloads by
/// where they came from, upkeep tasks, and short suggestions.
final class CleanerSession: ObservableObject {
    enum Page: String, CaseIterable { case check, junk, large, downloads, maintenance
        var title: String { switch self { case .check: return L("Overall Check"); case .junk: return L("Junk"); case .large: return L("Large & Old"); case .downloads: return L("Downloads"); case .maintenance: return L("Upkeep") } }
        var symbol: String { switch self { case .check: return "checkmark.seal"; case .junk: return "sparkles"; case .large: return "externaldrive"; case .downloads: return "arrow.down.circle"; case .maintenance: return "wrench.and.screwdriver" } }
    }
    struct Download: Identifiable, Equatable { var id: String { path }; let path: String; let size: Int64; let modified: Date?; let group: String }
    struct Big: Identifiable, Equatable { var id: String { path }; let path: String; let size: Int64; let modified: Date? }

    unowned let tool: DiskTool
    @Published var page: Page = .junk
    @Published private(set) var junk: [JunkResult] = []
    /// Items left unticked by the user (everything found starts ticked, except categories with a warning).
    @Published var unticked: Set<String> = []
    @Published var expanded: Set<JunkCategory.ID> = []
    @Published private(set) var large: [Big] = []
    @Published var largeSelection: Set<String> = []
    @Published private(set) var downloads: [Download] = []
    @Published var downloadSelection: Set<String> = []
    @Published var tasks: Set<MaintenanceTask.ID> = []
    @Published private(set) var busy = false
    @Published var message = ""
    @Published private(set) var suggestions: [CleanerSuggestion] = []
    /// Where junk is looked for (the self-test points this at a fake home folder in the scratch folder).
    var roots = CleanerRoots(home: NSHomeDirectory(), system: "", tmp: NSTemporaryDirectory())
    private var cancelFlag = false

    init(tool: DiskTool) { self.tool = tool }
    var settings: CleanerSettings { tool.settings.cleaner }
    var isBusy: Bool { busy }
    func update(_ f: (inout CleanerSettings) -> Void) { tool.update { f(&$0.cleaner) } }
    func size(_ n: Int64) -> String { SizeText.format(n, style: tool.settings.space.sizeStyle) }
    func stop() { cancelFlag = true }

    // MARK: Junk

    func scanJunk() {
        guard !busy else { return }
        busy = true; cancelFlag = false; message = L("Looking for junk…")
        let s = JunkScanner(roots: roots)
        s.allowPath = { System.allowedScanRoot($0) }
        s.ignore = settings.ignore
        s.isCancelled = { [weak self] in self?.cancelFlag ?? true }
        let ids = settings.categories
        DispatchQueue.global(qos: .utility).async { [weak self] in
            SystemLoad.lowerCurrentThread()
            let r = s.scan(ids)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.junk = r
                // Categories with a strong warning start unticked.
                self.unticked = Set(r.filter { !JunkCategory.category($0.category).warning.isEmpty }.flatMap { $0.items.map(\.path) })
                let total = r.reduce(Int64(0)) { $0 + $1.bytes }
                self.message = Lf(L("Found %@ of junk. Review it, then Clean moves it to the Trash."), self.size(total))
                if r.contains(where: { !$0.unreadable.isEmpty }) { self.message += " " + L("Some places couldn't be read (see each category).") }
                self.makeSuggestions()
            }
        }
    }

    func chosen(_ r: JunkResult) -> [JunkItem] { JunkCategory.category(r.category).reportOnly ? [] : r.items.filter { !unticked.contains($0.path) } }
    var chosenBytes: Int64 { junk.reduce(Int64(0)) { $0 + chosen($1).reduce(0) { $0 + $1.size } } }

    func toggleCategory(_ r: JunkResult, _ on: Bool) {
        let paths = r.items.map(\.path)
        if on {
            let w = JunkCategory.category(r.category).warning
            if !w.isEmpty, System.ask("disk.junk-warning-\(r.category.rawValue)", title: JunkCategory.category(r.category).name, text: w, buttons: [L("Include"), L("Cancel")]) != 0 { return }
            unticked.subtract(paths)
        } else { unticked.formUnion(paths) }
    }

    /// Moves the chosen junk to the Trash; system items go with one administrator prompt. Failures stay listed.
    func clean(confirmed: Bool = false) {
        let user = junk.flatMap { r in chosen(r).filter { _ in !JunkCategory.category(r.category).needsAdmin } }
        let admin = junk.flatMap { r in chosen(r).filter { _ in JunkCategory.category(r.category).needsAdmin } }
        guard !user.isEmpty || !admin.isEmpty else { message = L("Nothing is ticked."); return }
        let total = (user + admin).reduce(Int64(0)) { $0 + $1.size }
        if !confirmed, System.ask("disk.clean", title: Lf(L("Move %d items to the Trash?"), user.count + admin.count),
                      text: Lf(L("About %@ is freed once the Trash is emptied."), size(total)), buttons: [L("Clean"), L("Cancel")]) != 0 { return }
        if settings.quitAppsAsk {
            let owners = Set(user.map(\.owner).filter { !$0.isEmpty }).intersection(System.runningAppIDs)
            if !owners.isEmpty, System.ask("disk.clean-quit", title: L("Some apps using these files are open"),
                                           text: L("Quit them first so they don't recreate the files right away?"), buttons: [L("Quit Them"), L("Leave Them Open")]) == 0 {
                owners.forEach { System.quitApp(bundleID: $0) }
            }
        }
        var failed: [String] = []
        var done = Set<String>()
        var undo: [(URL, URL)] = []
        for i in user {
            let u = URL(fileURLWithPath: i.path)
            do { if let dst = try System.trashReturning(u) { undo.append((u, dst)) }; tool.ownTrashing.insert(i.path); done.insert(i.path) }
            catch { failed.append("\((i.path as NSString).lastPathComponent): \(error.localizedDescription)") }
        }
        if !admin.isEmpty {
            let trash = NSHomeDirectory() + "/.Trash/"
            let moves = admin.map { ($0.path, trash + (($0.path as NSString).lastPathComponent) + " " + UUID().uuidString.prefix(6)) }
            switch System.runAsAdmin(UninstallPlan.adminScript(daemons: [], moves: moves), reason: L("Grabwell Toolbox wants to move system junk to the Trash.")) {
            case .success: admin.forEach { done.insert($0.path) }
            case .failure(let e): failed.append(e.cancelled ? L("System items were left (no password given).") : e.message)
            }
        }
        if !undo.isEmpty { tool.pushUndo(undo) }
        for k in junk.indices { junk[k].items.removeAll { done.contains($0.path) } }
        tool.state.lastCleanup = Date()
        tool.state.freedTotal += total
        tool.state.addLog("cleaner: \(done.count) items")
        tool.saveState()
        message = Lf(L("Moved %d items to the Trash."), done.count) + (failed.isEmpty ? "" : "\n" + L("Not removed:") + " " + failed.joined(separator: "; "))
    }

    /// Never offered again for this category.
    func ignore(_ item: JunkItem, in c: JunkCategory.ID) {
        update { $0.ignore[c.rawValue, default: []].append(item.path) }
        if let k = junk.firstIndex(where: { $0.category == c }) { junk[k].items.removeAll { $0.path == item.path } }
    }

    // MARK: Large and old files, downloads

    func scanLarge() {
        guard !busy else { return }
        let folders = settings.largeFolders.map { ($0 as NSString).expandingTildeInPath }.map { $0 == NSHomeDirectory() && roots.home != NSHomeDirectory() ? roots.home : $0 }
        let filter = settings.largeOld
        busy = true; message = L("Looking for large files…")
        let s = tool.makeScanner()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var out: [Big] = []
            var problem: String?
            for f in folders {
                do {
                    let t = try s.scan([f])
                    t.walk(0) { n in
                        if !t.isFolder(n), filter.accepts(name: t.name(n), size: t.logical[Int(n)], lastOpened: t.date(t.modified[Int(n)])) {
                            out.append(Big(path: t.path(n), size: t.logical[Int(n)], modified: t.date(t.modified[Int(n)])))
                        }
                        return !t.flags(n).contains(.package)
                    }
                } catch { problem = error.localizedDescription }
            }
            out.sort { $0.size > $1.size }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.large = Array(out.prefix(2000))
                self.message = problem ?? Lf(L("%d large files."), out.count)
            }
        }
    }

    func scanDownloads() {
        let folder = roots.home + "/Downloads"
        guard System.allowedScanRoot(folder) else { message = L("The Downloads folder isn't available."); return }
        var out: [Download] = []
        for n in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where !n.hasPrefix(".") {
            let p = folder + "/" + n
            let q = xattr(p, "com.apple.quarantine").map { String(decoding: $0, as: UTF8.self) }
            let w = xattr(p, "com.apple.metadata:kMDItemWhereFroms").map { DownloadOrigin.urls(whereFroms: $0) } ?? []
            let a = try? FileManager.default.attributesOfItem(atPath: p)
            out.append(Download(path: p, size: JunkScanner.size(p), modified: a?[.modificationDate] as? Date, group: DownloadOrigin.group(quarantine: q, whereFroms: w)))
        }
        downloads = out.sorted { $0.group == $1.group ? $0.size > $1.size : $0.group < $1.group }
    }

    private func xattr(_ path: String, _ name: String) -> Data? {
        let n = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard n > 0 else { return nil }
        var d = Data(count: n)
        let r = d.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, n, 0, XATTR_NOFOLLOW) }
        return r > 0 ? d : nil
    }

    func trash(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        if System.ask("disk.cleaner-trash", title: Lf(L("Move %d items to the Trash?"), paths.count), text: L("You can put them back with Undo."),
                      buttons: [L("Move to Trash"), L("Cancel")]) != 0 { return }
        var undo: [(URL, URL)] = []
        var failed: [String] = []
        var gone = Set<String>()
        for p in paths {
            let u = URL(fileURLWithPath: p)
            do { if let d = try System.trashReturning(u) { undo.append((u, d)) }; tool.ownTrashing.insert(p); gone.insert(p) }
            catch { failed.append("\(u.lastPathComponent): \(error.localizedDescription)") }
        }
        if !undo.isEmpty { tool.pushUndo(undo) }
        large.removeAll { gone.contains($0.path) }
        downloads.removeAll { gone.contains($0.path) }
        largeSelection.subtract(gone); downloadSelection.subtract(gone)
        message = Lf(L("Moved %d items to the Trash."), gone.count) + (failed.isEmpty ? "" : " " + L("Not removed:") + " " + failed.joined(separator: "; "))
    }

    // MARK: Upkeep and suggestions

    func runTasks() {
        let ids = MaintenanceTask.all.filter { tasks.contains($0.id) && $0.command != nil }.map(\.id)
        guard let script = MaintenanceTask.script(ids, hasPeriodic: FileManager.default.fileExists(atPath: "/usr/sbin/periodic")) else { message = L("Choose a task first."); return }
        switch System.runAsAdmin(script, reason: L("Grabwell Toolbox wants to run upkeep tasks.")) {
        case .success: message = Lf(L("Done: %@."), MaintenanceTask.all.filter { ids.contains($0.id) }.map(\.name).joined(separator: ", "))
        case .failure(let e): message = e.cancelled ? L("Nothing was run.") : e.message
        }
    }

    /// Every Trash bin this user has: the home Trash and one on each other mounted disk.
    var trashBins: [String] { TrashBins.paths(volumes: System.otherVolumePaths(), uid: getuid(), home: roots.home) }

    /// Empties all Trash bins after one question (can't be undone). Mail's deleted messages stay Mail's to erase.
    func emptyAllTrash() {
        let bins = trashBins.filter { FileManager.default.fileExists(atPath: $0) }
        let bytes = bins.reduce(Int64(0)) { $0 + JunkScanner.size($1) }
        guard System.ask("disk.empty-all-trash", title: Lf(L("Empty %d Trash bins?"), bins.count),
                         text: Lf(L("%@ is deleted for good: it can't be put back. Mail's deleted messages are erased in Mail (Mailbox › Erase Deleted Items)."), size(bytes)),
                         buttons: [L("Empty"), L("Cancel")], style: .critical) == 0 else { return }
        var count = 0, freed: Int64 = 0, problems: [String] = []
        for b in bins {
            let r = System.emptyTrash(b)
            count += r.count; freed += r.bytes
            if let e = r.error { problems.append("\(b): \(e)") }
        }
        tool.state.freedTotal += freed
        tool.state.addLog("emptied \(bins.count) trash bins: \(count) items")
        tool.saveState()
        message = Lf(L("Emptied %d items (%@) from %d Trash bins."), count, size(freed), bins.count) + (problems.isEmpty ? "" : "\n" + problems.joined(separator: "\n"))
    }

    func makeSuggestions() {
        let caches = junk.first { $0.category == .userCaches }?.bytes ?? 0
        let trash = junk.first { $0.category == .trash }?.bytes ?? 0
        let old = downloads.filter { ($0.modified ?? Date()) < Date().addingTimeInterval(-91 * 86400) }.count
        let unused = tool.uninstaller.items.filter { AppListFilter.unused.accepts($0) }.count
        suggestions = settings.suggestions ? CleanerSuggestion.make(trashBytes: trash, cachesBytes: caches, unusedApps: unused, oldDownloads: old, snapshots: 0, style: tool.settings.space.sizeStyle) : []
    }

    func act(_ s: CleanerSuggestion) {
        switch s.action {
        case .emptyTrash, .cleanCaches: page = .junk
        case .reviewApps: tool.openUninstaller()
        case .reviewDownloads: page = .downloads; scanDownloads()
        case .deleteSnapshots: tool.openSpace(["/"])
        case .findDuplicates: tool.openDuplicates()
        }
    }
}

struct CleanerView: View {
    @ObservedObject var session: CleanerSession
    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { session.page }, set: { if let p = $0 { session.page = p } })) {
                ForEach(CleanerSession.Page.allCases, id: \.self) { p in Label(p.title, systemImage: p.symbol).tag(p) }
                Section(L("Also")) {
                    Button { session.tool.openDuplicates() } label: { Label(L("Duplicates"), systemImage: "doc.on.doc") }.buttonStyle(.plain)
                    Button { session.tool.openUninstaller() } label: { Label(L("Apps"), systemImage: "trash.square") }.buttonStyle(.plain)
                }
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 180, max: 220)
        } detail: {
            VStack(spacing: 0) {
                if !session.suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(session.suggestions) { s in HStack { Image(systemName: "lightbulb"); Text(s.text); Spacer(); Button(L("Show")) { session.act(s) } } }
                    }.padding(10).background(Color.yellow.opacity(0.12))
                }
                switch session.page {
                case .check: OverallCheckPane(check: session.tool.check)
                case .junk: JunkPane(session: session)
                case .large: LargePane(session: session)
                case .downloads: DownloadsPane(session: session)
                case .maintenance: MaintenancePane(session: session)
                }
                if !session.message.isEmpty {
                    Divider()
                    HStack { Text(session.message).font(.callout).lineLimit(3).textSelection(.enabled); Spacer() }.padding(8)
                }
            }
        }
    }
}

struct JunkPane: View {
    @ObservedObject var session: CleanerSession
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("Caches, logs and other files apps make again when needed.")).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button(L("Empty All Trash Bins…")) { session.emptyAllTrash() }.help(L("The Trash of your account and of every other mounted disk"))
                if session.busy { ProgressView().controlSize(.small); Button(L("Stop")) { session.stop() } }
                else { Button(session.junk.isEmpty ? L("Scan") : L("Scan Again")) { session.scanJunk() }.anchor("disk.cleaner.scan") }
            }.padding(10)
            Divider()
            List {
                ForEach(session.junk, id: \.category) { r in
                    let c = JunkCategory.category(r.category)
                    DisclosureGroup(isExpanded: Binding(get: { session.expanded.contains(r.category) }, set: { if $0 { session.expanded.insert(r.category) } else { session.expanded.remove(r.category) } })) {
                        if c.reportOnly { Text(c.reason).font(.caption).foregroundStyle(.secondary) }
                        ForEach(r.items.prefix(500)) { i in
                            HStack {
                                if !c.reportOnly {
                                    Toggle("", isOn: Binding(get: { !session.unticked.contains(i.path) }, set: { if $0 { session.unticked.remove(i.path) } else { session.unticked.insert(i.path) } })).labelsHidden()
                                }
                                Text(i.path).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(session.size(i.size)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .contextMenu {
                                Button(L("Show in Finder")) { System.reveal(URL(fileURLWithPath: i.path)) }
                                Button(L("Never Offer This Again")) { session.ignore(i, in: r.category) }
                            }
                        }
                        if r.items.count > 500 { Text(Lf(L("and %d more"), r.items.count - 500)).font(.caption).foregroundStyle(.secondary) }
                        ForEach(r.unreadable, id: \.path) { p in Text("\(p.path): \(p.reason)").font(.caption).foregroundStyle(.orange) }
                    } label: {
                        HStack {
                            if !c.reportOnly {
                                Toggle("", isOn: Binding(get: { !r.items.isEmpty && r.items.allSatisfy { !session.unticked.contains($0.path) } }, set: { session.toggleCategory(r, $0) })).labelsHidden()
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                HStack { Text(c.name); if c.needsAdmin { Image(systemName: "lock").font(.caption).help(L("Needs your password")) } }
                                Text(c.reportOnly ? L("Shown only, not removed") : c.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Text(session.size(r.bytes)).monospacedDigit()
                        }
                    }
                }
            }
            .overlay { if session.junk.isEmpty && !session.busy { Text(L("Press Scan to look for junk. Nothing is removed until you review it.")).foregroundStyle(.secondary).padding() } }
            Divider()
            HStack {
                Text(Lf(L("%@ ticked"), session.size(session.chosenBytes))).monospacedDigit()
                Spacer()
                Button(L("Undo")) { _ = session.tool.popUndo(); session.message = L("Put back the last items moved to the Trash.") }.disabled(!session.tool.canUndo)
                Button(L("Clean")) { session.clean() }.disabled(session.chosenBytes == 0 || session.busy).keyboardShortcut(.defaultAction)
            }.padding(10)
        }
    }
}

struct LargePane: View {
    @ObservedObject var session: CleanerSession
    var body: some View {
        let f = session.settings.largeOld
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack { pickers(f); Spacer(); scanButton }
                VStack(alignment: .leading) { HStack { pickers(f) }; scanButton }
            }.padding(10)
            Divider()
            List(selection: $session.largeSelection) {
                ForEach(session.large) { b in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: b.path)).resizable().frame(width: 16, height: 16)
                        VStack(alignment: .leading) { Text((b.path as NSString).lastPathComponent).lineLimit(1); Text((b.path as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                        Spacer()
                        Text(session.size(b.size)).monospacedDigit()
                    }.tag(b.path)
                }
            }
            .overlay { if session.large.isEmpty && !session.busy { Text(L("Large files in your home folder appear here.")).foregroundStyle(.secondary) } }
            Divider()
            HStack { Spacer(); Button(L("Show in Finder")) { System.revealAll(session.largeSelection.map { URL(fileURLWithPath: $0) }) }.disabled(session.largeSelection.isEmpty)
                Button(L("Move to Trash")) { session.trash(Array(session.largeSelection)) }.disabled(session.largeSelection.isEmpty) }.padding(10)
        }
    }
    @ViewBuilder func pickers(_ f: LargeOldFilter) -> some View {
        Picker(L("Kind"), selection: Binding(get: { f.kind }, set: { v in session.update { $0.largeOld.kind = v } })) { ForEach(LargeOldFilter.Kind.allCases, id: \.self) { Text($0.title).tag($0) } }.frame(maxWidth: 200)
        Picker(L("Size"), selection: Binding(get: { f.size }, set: { v in session.update { $0.largeOld.size = v } })) { ForEach(LargeOldFilter.SizeBand.allCases, id: \.self) { Text($0.title).tag($0) } }.frame(maxWidth: 180)
        Picker(L("Age"), selection: Binding(get: { f.age }, set: { v in session.update { $0.largeOld.age = v } })) { ForEach(LargeOldFilter.Age.allCases, id: \.self) { Text($0.title).tag($0) } }.frame(maxWidth: 240)
    }
    var scanButton: some View { Button(L("Scan")) { session.scanLarge() }.disabled(session.busy) }
}

struct DownloadsPane: View {
    @ObservedObject var session: CleanerSession
    var body: some View {
        let groups = Dictionary(grouping: session.downloads, by: \.group).sorted { $0.key < $1.key }
        VStack(spacing: 0) {
            HStack { Text(L("Downloads grouped by the app or site they came from.")).foregroundStyle(.secondary); Spacer(); Button(L("Scan")) { session.scanDownloads() } }.padding(10)
            Divider()
            List(selection: $session.downloadSelection) {
                ForEach(groups, id: \.key) { g in
                    Section(String(format: "%@ · %@", g.key, session.size(g.value.reduce(0) { $0 + $1.size }))) {
                        ForEach(g.value) { d in HStack { Text((d.path as NSString).lastPathComponent).lineLimit(1); Spacer(); Text(session.size(d.size)).monospacedDigit().foregroundStyle(.secondary) }.tag(d.path) }
                    }
                }
            }
            Divider()
            HStack { Spacer(); Button(L("Move to Trash")) { session.trash(Array(session.downloadSelection)) }.disabled(session.downloadSelection.isEmpty) }.padding(10)
        }
    }
}

struct MaintenancePane: View {
    @ObservedObject var session: CleanerSession
    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach(MaintenanceTask.all) { t in
                    HStack(alignment: .top) {
                        Toggle("", isOn: Binding(get: { session.tasks.contains(t.id) }, set: { if $0 { session.tasks.insert(t.id) } else { session.tasks.remove(t.id) } }))
                            .labelsHidden().disabled(t.command == nil)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.name).foregroundStyle(t.command == nil ? .secondary : .primary)
                            Text(t.reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            Divider()
            HStack { Text(L("One password prompt runs the chosen tasks.")).font(.caption).foregroundStyle(.secondary); Spacer(); Button(L("Run")) { session.runTasks() }.disabled(session.tasks.isEmpty) }.padding(10)
        }
    }
}
