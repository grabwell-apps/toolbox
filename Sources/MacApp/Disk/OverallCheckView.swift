import AppKit
import SwiftUI
import ToolboxCore

/// The one-button overall check: the chosen modules look one after another (junk, large and old files, exact
/// duplicates in the usual folders, apps, leftovers of removed apps); each gets a tile with Review. Run All cleans
/// only what is certainly safe (the ticked junk and byte-for-byte duplicates) after one question, to the Trash.
final class OverallCheckSession: ObservableObject {
    unowned let tool: DiskTool
    @Published private(set) var tiles: [OverallCheck.Tile] = []
    @Published private(set) var running = false
    @Published private(set) var started: Date?
    @Published var message = ""
    private(set) var dupResults = DupResults()
    private(set) var orphans: [Leftover] = []
    private var timer: Timer?

    init(tool: DiskTool) { self.tool = tool }
    var modules: [OverallCheck.Module] { OverallCheck.modules(tool.settings.cleaner.checkModules) }
    var style: SizeStyle { tool.settings.space.sizeStyle }

    func run() {
        guard !running else { return }
        if tool.dupes.isBusy || tool.cleaner.isBusy || tool.documents.contains(where: \.isScanning) || tool.uninstaller.loading {
            message = L("A scan is already running in another part of Disk Space. Try again when it has finished.")
            return
        }
        guard !modules.isEmpty else { message = L("No module takes part: choose them in the settings."); return }
        tiles = modules.map { OverallCheck.Tile(module: $0) }
        started = Date()
        running = true
        message = ""
        next()
    }

    func stop() { timer?.invalidate(); timer = nil; running = false; tool.cleaner.stop() }

    private func set(_ m: OverallCheck.Module, _ f: (inout OverallCheck.Tile) -> Void) {
        if let k = tiles.firstIndex(where: { $0.module == m }) { f(&tiles[k]) }
    }

    private func next() {
        guard running else { return }
        guard let t = tiles.first(where: { $0.state == .waiting }) else { finished(); return }
        let m = t.module
        set(m) { $0.state = .running }
        switch m {
        case .junk:
            tool.cleaner.scanJunk()
            wait({ !self.tool.cleaner.isBusy }) {
                let items = self.tool.cleaner.junk.flatMap { self.tool.cleaner.chosen($0) }
                self.set(m) { $0.state = .done; $0.items = items.count; $0.bytes = self.tool.cleaner.chosenBytes }
            }
        case .large:
            tool.cleaner.scanLarge()
            wait({ !self.tool.cleaner.isBusy }) {
                let l = self.tool.cleaner.large
                self.set(m) { $0.state = .done; $0.items = l.count; $0.bytes = l.reduce(0) { $0 + $1.size } }
            }
        case .duplicates:
            quickDuplicates { r in
                self.dupResults = r
                self.set(m) { $0.state = .done; $0.items = r.duplicateCount; $0.bytes = r.duplicateBytes; $0.note = r.groups.isEmpty ? "" : Lf(L("%d groups"), r.groups.count) }
            }
        case .apps:
            tool.uninstaller.loadList()
            wait({ !self.tool.uninstaller.loading }) {
                let a = self.tool.uninstaller.items.filter { $0.kind == .app }
                self.set(m) { $0.state = .done; $0.items = a.count; $0.bytes = a.reduce(0) { $0 + $1.size } }
            }
        case .leftovers:
            let afterList = {
                let installed = Set(self.tool.uninstaller.items.map(\.bundleID))
                self.orphans = OrphanFinder.find(roots: self.tool.uninstaller.roots, installed: installed, allowPath: { System.allowedScanRoot($0) })
                self.set(m) { $0.state = .done; $0.items = self.orphans.count; $0.bytes = self.orphans.reduce(0) { $0 + $1.size } }
            }
            if tool.uninstaller.items.isEmpty { tool.uninstaller.loadList(); wait({ !self.tool.uninstaller.loading }, then: afterList) } else { afterList(); next() }
        }
    }

    /// Waits for a module to finish (checked a few times a second), then goes on with the next one.
    private func wait(_ done: @escaping () -> Bool, then: @escaping () -> Void) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] t in
            guard let self, done() else { return }
            t.invalidate(); self.timer = nil
            then()
            self.next()
        }
    }

    /// Exact duplicates in the cleaner's duplicate folders (Downloads, Desktop, Documents by default).
    private func quickDuplicates(_ done: @escaping (DupResults) -> Void) {
        let home = tool.cleaner.roots.home
        var list = DupFolderList()
        for f in tool.settings.cleaner.dupFolders {
            var p = (f as NSString).expandingTildeInPath
            if home != NSHomeDirectory(), p.hasPrefix(NSHomeDirectory()) { p = home + p.dropFirst(NSHomeDirectory().count) }
            if System.allowedScanRoot(p), FileManager.default.fileExists(atPath: p) { _ = list.add(p, exists: true) }
        }
        var opts = DupOptions(); opts.scanType = .contents; opts.mode = .standard
        let exclusions = tool.settings.duplicates.exclusions, ignore = tool.state.ignore
        let collector = DupCollector()
        collector.allowRoot = { System.allowedScanRoot($0) }
        if System.selfTest { collector.busyCheck = { false } }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            SystemLoad.lowerCurrentThread()
            var files = list.roots.isEmpty ? [] : collector.collect(list, exclusions: exclusions, options: opts).files
            let m = DupMatcher(cache: HashCache(), options: opts)
            let raw = files.isEmpty ? [] : m.match(&files)
            var r = DupResults.make(files: files, raw: raw, scanType: .contents, mode: .standard, ignore: ignore)
            r.roots = list.roots
            DispatchQueue.main.async {
                guard let self else { return }
                done(r)
                self.next()
            }
        }
    }

    private func finished() {
        running = false
        let total = tiles.reduce(Int64(0)) { $0 + $1.bytes }
        message = Lf(L("Check done: %@ found. Review each tile, or Run All to clean what is certainly safe."), SizeText.format(total, style: style))
        tool.state.addLog("overall check: " + tiles.map { "\($0.module.rawValue) \($0.items)" }.joined(separator: ", "))
        tool.saveState()
    }

    var safeToClean: (items: Int, bytes: Int64) {
        let junk = tiles.first { $0.module == .junk && $0.state == .done }
        let d = dupResults.safeOnes()
        return ((junk?.items ?? 0) + d.count, (junk?.bytes ?? 0) + d.reduce(Int64(0)) { $0 + dupResults.files[$1].allocated })
    }

    /// Cleans the ticked junk and the byte-for-byte duplicates after one question.
    func runAll() {
        let s = safeToClean
        guard s.items > 0 else { message = L("Nothing is certainly safe to clean."); return }
        let a = System.ask("disk.check-run-all", title: Lf(L("Move %d items to the Trash?"), s.items),
                           text: Lf(L("The ticked junk and exact duplicates (kept copies stay). About %@ is freed once the Trash is emptied."), SizeText.format(s.bytes, style: style)),
                           buttons: [L("Run All"), L("Cancel")])
        guard a == 0 else { return }
        if tiles.contains(where: { $0.module == .junk && $0.items > 0 }) {
            tool.cleaner.clean(confirmed: true)
            set(.junk) { $0.state = .cleaned($0.items) }
        }
        let safe = dupResults.safeOnes()
        if !safe.isEmpty {
            tool.dupes.results = dupResults
            tool.dupes.results.marked = Set(safe)
            tool.dupes.performMarked(.trash, confirmed: true)
            dupResults = tool.dupes.results
            set(.duplicates) { $0.state = .cleaned(safe.count) }
        }
        message = L("Cleaned. Undo in the Cleaner or the duplicate finder puts the items back.")
    }

    func review(_ m: OverallCheck.Module) {
        switch m {
        case .junk: tool.openCleaner(); tool.cleaner.page = .junk
        case .large: tool.openCleaner(); tool.cleaner.page = .large
        case .duplicates:
            tool.openDuplicates()
            tool.dupes.results = dupResults
            tool.dupes.tab = .results
        case .apps: tool.openUninstaller(); tool.uninstaller.view = .list
        case .leftovers: tool.openUninstaller(); tool.uninstaller.findOrphans()
        }
    }

    func copyLog() {
        guard let s = started else { return }
        System.copy(OverallCheck.log(tiles, started: s, style: style))
        message = L("The check's log is on the clipboard.")
    }
}

struct OverallCheckPane: View {
    @ObservedObject var check: OverallCheckSession
    let columns = [GridItem(.adaptive(minimum: 200), spacing: 10)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Overall check")).font(.title3.bold())
                        Text(L("Looks for junk, large files, duplicates, apps and leftovers in one go. Nothing is removed without your say.")).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if check.running { ProgressView().controlSize(.small); Button(L("Stop")) { check.stop() } }
                    else { Button(L("Check")) { check.run() }.keyboardShortcut(.defaultAction) }
                }
                if !check.message.isEmpty { Text(check.message).font(.callout).fixedSize(horizontal: false, vertical: true) }
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(check.tiles) { t in tile(t) }
                }
                if !check.tiles.isEmpty && !check.running {
                    HStack {
                        Button(L("Run All")) { check.runAll() }.disabled(check.safeToClean.items == 0)
                        Button(L("Copy Log")) { check.copyLog() }
                        Spacer()
                    }
                }
            }
            .padding(14)
        }
    }

    func tile(_ t: OverallCheck.Tile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: t.module.symbol).font(.title3).foregroundStyle(.tint)
                Text(t.module.title).font(.headline).lineLimit(2)
                Spacer(minLength: 0)
                if t.state == .running { ProgressView().controlSize(.small) }
            }
            Text(t.summary(style: check.style)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            if !t.note.isEmpty { Text(t.note).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(L("Review")) { check.review(t.module) }.disabled(t.state != .done || t.items == 0)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
    }
}
