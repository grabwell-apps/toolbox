import AppKit
import SwiftUI
import ToolboxCore

/// The uninstaller: drop an app (or pick it from the list), review everything that belongs to it, and move it all
/// to the Trash with undo. Also lists leftovers of apps already gone, and offers them when an app is trashed in Finder.
final class UninstallSession: ObservableObject {
    enum View: String { case drop, list, review, orphans }
    unowned let tool: DiskTool
    @Published var view: View = .list
    @Published private(set) var items: [RemovableItem] = []
    @Published var filter: AppListFilter = .all
    @Published var search = ""
    @Published var listSelection: String?
    @Published private(set) var current: RemovableItem?
    @Published var leftovers: [Leftover] = []
    /// The app itself is already in the Trash (offered by the Trash watcher).
    @Published private(set) var alreadyTrashed = false
    @Published private(set) var orphans: [Leftover] = []
    @Published var message = ""
    @Published private(set) var loading = false
    /// Where apps and leftovers are looked for (the self-test points these into the scratch folder).
    var roots = CleanerRoots(home: NSHomeDirectory(), system: "", tmp: NSTemporaryDirectory())
    var appFolders: [String] {
        let h = roots.home
        return ["/Applications", h + "/Applications", h + "/Library/PreferencePanes", "/Library/PreferencePanes",
                h + "/Library/Screen Savers", "/Library/Screen Savers", h + "/Library/QuickLook", "/Library/QuickLook", h + "/Library/Services",
                h + "/Library/Spotlight", "/Library/Spotlight", h + "/Library/Input Methods", "/Library/Input Methods",
                h + "/Library/Internet Plug-Ins", "/Library/Internet Plug-Ins", h + "/Library/Mail/Bundles",
                h + "/Library/Audio/Plug-Ins/Components", "/Library/Audio/Plug-Ins/Components", "/Library/Audio/Plug-Ins/VST", "/Library/Audio/Plug-Ins/VST3",
                h + "/Library/ColorPickers", "/Library/ColorPickers"]
    }
    /// Applications, Widgets or Plug-ins in the list.
    @Published var group = 0
    @Published var vendor = ""
    @Published var installers: [InstallerFile] = []
    @Published var showInstallers = false

    init(tool: DiskTool) { self.tool = tool }
    var settings: UninstallerSettings { tool.settings.uninstaller }
    func update(_ f: (inout UninstallerSettings) -> Void) { tool.update { f(&$0.uninstaller) } }
    func size(_ n: Int64) -> String { SizeText.format(n, style: tool.settings.space.sizeStyle) }
    func stop() {}

    // MARK: The list

    func loadList() {
        loading = true
        let folders = appFolders
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var list = System.installedItems(roots: folders)
            // Widgets live inside apps: listed under Widgets, removed with their app.
            for app in list where app.kind == .app {
                for w in WidgetFinder.widgets(inApp: app.path, read: { NSDictionary(contentsOfFile: $0) as? [String: Any] },
                                              list: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }) {
                    var item = RemovableItem(path: w.path, name: w.name, kind: .widget, bundleID: app.bundleID, version: app.version)
                    item.appPath = app.path
                    list.append(item)
                }
            }
            for i in list.indices {
                list[i].size = list[i].appPath.isEmpty ? JunkScanner.size(list[i].path) : 0
                list[i].is32BitOnly = list[i].kind == .app && MachO.is32BitOnly(list[i].path)
                if list[i].kind == .app {
                    let sig = System.signature(list[i].path).info
                    list[i].teamID = sig.teamID
                    list[i].suspicious = [.unsigned, .adHoc, .invalid].contains(sig.kind)
                }
                let used = (try? URL(fileURLWithPath: list[i].path).resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate
                list[i].lastUsed = used
            }
            list.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async { self?.items = list; self?.loading = false }
        }
    }

    var vendors: [String] { Array(Set(items.map { AppListFilter.vendor($0.bundleID) }.filter { !$0.isEmpty })).sorted() }

    var shown: [RemovableItem] {
        items.filter { $0.kind.listGroup == group && filter.accepts($0) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.bundleID.localizedCaseInsensitiveContains(search)) }
            .filter { filter != .vendor || vendor.isEmpty || AppListFilter.vendor($0.bundleID) == vendor }
            .filter { settings.showProtected || protection($0) == nil }
    }

    func protection(_ i: RemovableItem) -> Protection? {
        Protection.check(i, protectedIDs: settings.protectedIDs, protectRunning: settings.protectRunning, running: System.runningAppIDs, ownID: AppInfo.bundleID)
    }

    // MARK: Review

    func leftovers(for item: RemovableItem) -> [Leftover] {
        var f = LeftoverFinder(roots: roots)
        f.allowPath = { System.allowedScanRoot(($0 as NSString).deletingLastPathComponent) || System.allowedScanRoot($0) }
        return f.find(item)
    }

    /// Items dropped or opened: the first one goes to review; refusals are said, never silent.
    func add(_ paths: [String]) {
        // A widget goes away with its app: review the app.
        let paths = paths.map { p in items.first { $0.path == p && !$0.appPath.isEmpty }?.appPath ?? p }
        for p in paths {
            switch RemovableItem.read(p) {
            case .failure(let r): message = r.message
            case .success(let item):
                if let pr = protection(item) { message = pr.title + ". " + pr.text; continue }
                review(item)
                return
            }
        }
    }

    /// Installers and disk images lying in Downloads, Desktop and Documents (two levels deep).
    func findInstallers() {
        let places = ["Downloads", "Desktop", "Documents"].map { roots.home + "/" + $0 }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var out: [InstallerFile] = []
            let fm = FileManager.default
            for p in places {
                guard let e = fm.enumerator(atPath: p) else { continue }
                while let rel = e.nextObject() as? String {
                    if e.level >= 2 { e.skipDescendants() }
                    if (rel as NSString).lastPathComponent.hasPrefix(".") { continue }
                    guard InstallerFile.extensions.contains((rel as NSString).pathExtension.lowercased()) else { continue }
                    if (rel as NSString).pathExtension.lowercased() == "sparsebundle" { e.skipDescendants() }
                    let full = p + "/" + rel
                    let r = try? URL(fileURLWithPath: full).resourceValues(forKeys: [.contentAccessDateKey, .fileSizeKey])
                    out.append(InstallerFile(path: full, size: r?.fileSize.map(Int64.init) ?? JunkScanner.size(full), opened: r?.contentAccessDate))
                }
            }
            out.sort { $0.size > $1.size }
            DispatchQueue.main.async { self?.installers = out; self?.showInstallers = true }
        }
    }

    func trashInstallers(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        var undo: [(URL, URL)] = [], failed: [String] = []
        for p in paths {
            let u = URL(fileURLWithPath: p)
            do { if let d = try System.trashReturning(u) { undo.append((u, d)) }; tool.ownTrashing.insert(p) } catch { failed.append(u.lastPathComponent) }
        }
        if !undo.isEmpty { tool.pushUndo(undo) }
        installers.removeAll { p in paths.contains(p.path) && !failed.contains((p.path as NSString).lastPathComponent) }
        message = Lf(L("Moved %d installers to the Trash."), undo.count) + (failed.isEmpty ? "" : " " + L("Not removed:") + " " + failed.joined(separator: ", "))
    }

    func review(_ item: RemovableItem) {
        current = item
        alreadyTrashed = false
        leftovers = leftovers(for: item)
        view = .review
    }

    func offerTrashed(_ item: RemovableItem, leftovers found: [Leftover]) {
        current = item
        alreadyTrashed = true
        leftovers = found
        view = .review
    }

    var chosenBytes: Int64 { leftovers.filter { $0.selected && $0.selectable }.reduce(0) { $0 + $1.size } }

    /// Removes the chosen items: quits the app if open, stops its background items, then moves everything to the
    /// Trash (system items with one administrator prompt). Undo puts the user's items back.
    func remove() {
        guard let item = current else { return }
        let running = System.runningAppIDs.contains(item.bundleID)
        let plan = UninstallPlan.make(item, leftovers: leftovers, running: running)
        guard !plan.userItems.isEmpty || !plan.adminItems.isEmpty else { message = L("Nothing is ticked."); return }
        if settings.askFullDiskAccess && !System.hasFullDiskAccess {
            let a = System.ask("disk.uninstall-fda", title: L("Some leftovers may be missed"),
                               text: L("Without Full Disk Access, containers and some Library folders can't be read, so their leftovers aren't listed."),
                               buttons: [L("Open System Settings"), L("Remove Anyway"), L("Cancel")])
            if a == 0 { System.open(.fullDiskAccess); return }
            if a == 2 { return }
        }
        if !plan.warnUserData.isEmpty && settings.askUserData {
            let a = System.ask("disk.uninstall-userdata", title: L("These items hold your own files"),
                               text: plan.warnUserData.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") + "\n" + L("Libraries, projects or settings you made may be lost if you empty the Trash."),
                               buttons: [L("Remove"), L("Cancel")], suppression: (isHidden: !settings.askUserData, hide: { [weak self] in self?.update { $0.askUserData = false } }))
            if a != 0 { return }
        }
        if let q = plan.quitApp {
            let a = System.ask("disk.uninstall-quit", title: Lf(L("Quit %@?"), item.name), text: L("It has to be closed before it can be removed."), buttons: [L("Quit"), L("Cancel")])
            if a != 0 { return }
            System.quitApp(bundleID: q)
        }
        for a in plan.stopAgents { System.stopAgent(label: a.label, path: a.path) }
        var undo: [(URL, URL)] = []
        var failed: [String] = []
        var done = Set<String>()
        for p in plan.userItems {
            if alreadyTrashed && p == item.path { continue }
            let u = URL(fileURLWithPath: p)
            do { if let d = try System.trashReturning(u) { undo.append((u, d)) }; tool.ownTrashing.insert(p); done.insert(p) }
            catch { failed.append("\(u.lastPathComponent): \(error.localizedDescription)") }
        }
        if !plan.adminItems.isEmpty || !plan.stopDaemons.isEmpty {
            let trash = roots.home + "/.Trash/"
            let moves = plan.adminItems.map { ($0, trash + ($0 as NSString).lastPathComponent + " " + String(UUID().uuidString.prefix(6))) }
            switch System.runAsAdmin(UninstallPlan.adminScript(daemons: plan.stopDaemons, moves: moves), reason: Lf(L("Grabwell Toolbox wants to remove %@."), item.name)) {
            case .success:
                plan.adminItems.forEach { done.insert($0) }
                undo += moves.map { (URL(fileURLWithPath: $0.0), URL(fileURLWithPath: $0.1)) }
            case .failure(let e): failed.append(e.cancelled ? L("Items that need your password were left.") : e.message)
            }
        }
        if !undo.isEmpty { tool.pushUndo(undo) }
        leftovers.removeAll { done.contains($0.path) }
        items.removeAll { $0.path == item.path && done.contains(item.path) }
        tool.state.freedTotal += plan.bytes
        tool.state.addLog("uninstalled \(item.name): \(done.count) items")
        tool.saveState()
        message = Lf(L("Moved %d items of %@ to the Trash (%@ when emptied)."), done.count, item.name, size(plan.bytes))
            + (failed.isEmpty ? "" : "\n" + L("Not removed:") + " " + failed.joined(separator: "; "))
        if settings.sounds { System.play(failed.isEmpty ? "Glass" : "Basso") }
        if failed.isEmpty { view = .list; current = nil }
    }

    func undo() {
        let back = tool.popUndo()
        message = back.isEmpty ? L("There is nothing to undo.") : Lf(L("Put back %d items."), back.count)
        if !back.isEmpty { loadList() }
    }

    // MARK: Leftovers of apps already gone

    func findOrphans() {
        let installed = Set(items.map(\.bundleID))
        orphans = OrphanFinder.find(roots: roots, installed: installed, allowPath: { System.allowedScanRoot($0) })
        view = .orphans
        message = orphans.isEmpty ? L("No leftovers of removed apps found.") : Lf(L("%d leftovers of apps no longer installed."), orphans.count)
    }

    func removeOrphans(_ chosen: [Leftover]) {
        guard !chosen.isEmpty else { return }
        if System.ask("disk.orphans", title: Lf(L("Move %d items to the Trash?"), chosen.count), text: L("You can put them back with Undo."), buttons: [L("Move to Trash"), L("Cancel")]) != 0 { return }
        var undo: [(URL, URL)] = []
        for o in chosen {
            let u = URL(fileURLWithPath: o.path)
            if let d = try? System.trashReturning(u) { undo.append((u, d)); tool.ownTrashing.insert(o.path) }
        }
        if !undo.isEmpty { tool.pushUndo(undo) }
        let gone = Set(undo.map { $0.0.path })
        orphans.removeAll { gone.contains($0.path) }
        message = Lf(L("Moved %d items to the Trash."), undo.count) + (undo.count < chosen.count ? " " + Lf(L("%d couldn't be moved."), chosen.count - undo.count) : "")
    }
}

struct UninstallerView: View {
    @ObservedObject var session: UninstallSession
    var body: some View {
        VStack(spacing: 0) {
            switch session.view {
            case .drop: DropZonePane(session: session)
            case .list: AppListPane(session: session)
            case .review: ReviewPane(session: session)
            case .orphans: OrphansPane(session: session)
            }
            if !session.message.isEmpty {
                Divider()
                HStack { Text(session.message).font(.callout).lineLimit(3).textSelection(.enabled); Spacer()
                    Button(L("Undo")) { session.undo() }.disabled(!session.tool.canUndo) }.padding(8)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers { _ = p.loadObject(ofClass: URL.self) { u, _ in if let u { DispatchQueue.main.async { session.add([u.path]) } } } }
            return true
        }
        .onAppear { if session.items.isEmpty && !System.selfTest { session.loadList() } }
        .sheet(isPresented: $session.showInstallers) { InstallersView(session: session) }
    }
}

struct AppListPane: View {
    @ObservedObject var session: UninstallSession
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("", selection: $session.group) { Text(L("Applications")).tag(0); Text(L("Widgets")).tag(1); Text(L("Plug-ins")).tag(2) }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField(L("Search apps"), text: $session.search).textFieldStyle(.roundedBorder).frame(minWidth: 120, maxWidth: 240)
                Picker("", selection: $session.filter) { ForEach(AppListFilter.allCases.filter { $0 != .leftovers }, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().frame(maxWidth: 200)
                if session.filter == .vendor {
                    Picker("", selection: $session.vendor) { Text(L("Any vendor")).tag(""); ForEach(session.vendors, id: \.self) { Text($0).tag($0) } }.labelsHidden().frame(maxWidth: 180)
                }
                Spacer(minLength: 0)
                Menu(L("More")) {
                    Button(L("Show Drop View")) { session.view = .drop }
                    Button(L("Leftovers of Removed Apps")) { session.findOrphans() }
                    Button(L("Installers and Disk Images…")) { session.findInstallers() }
                }.fixedSize()
            }.padding(10)
            Divider()
            List(selection: $session.listSelection) {
                ForEach(session.shown) { i in
                    let pr = session.protection(i)
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: i.path)).resizable().frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(i.name).lineLimit(1)
                            Text([i.kind.title, i.version.isEmpty ? nil : i.version, i.fromAppStore ? L("App Store") : nil, i.is32BitOnly ? L("32-bit") : nil].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if i.suspicious { Image(systemName: "exclamationmark.shield").foregroundStyle(.orange).help(L("Unsigned or its signature is damaged")) }
                        if !i.appPath.isEmpty { Text(Lf(L("in %@"), (i.appPath as NSString).lastPathComponent)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        if let pr { Image(systemName: "lock").help(pr.title).foregroundStyle(.secondary) }
                        Text(session.size(i.size)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .tag(i.path)
                    .opacity(pr == nil ? 1 : 0.6)
                }
            }
            .overlay {
                if session.loading { ProgressView() }
                else if session.shown.isEmpty {
                    VStack(spacing: 6) { Image(systemName: "arrow.down.app").font(.largeTitle); Text(L("Drop an app here, or pick one from the list.")) }.foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Text(Lf(L("%d items"), session.shown.count)).foregroundStyle(.secondary)
                Spacer()
                Button(L("Review…")) { if let p = session.listSelection, let i = session.items.first(where: { $0.path == p }) { session.add([i.path]) } }
                    .disabled(session.listSelection == nil).keyboardShortcut(.defaultAction)
            }.padding(10)
        }
    }
}

/// An installer or disk image found lying around.
/// The drop view: a big target for apps dragged from Finder, with a way to the list.
struct DropZonePane: View {
    @ObservedObject var session: UninstallSession
    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "arrow.down.app").font(.system(size: 64)).foregroundStyle(.secondary)
            Text(L("Drop an app, widget or plug-in here")).font(.title2)
            Text(L("Its leftovers are found and shown before anything is removed.")).foregroundStyle(.secondary)
            Button(L("Show App List")) { session.view = .list; if session.items.isEmpty && !System.selfTest { session.loadList() } }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6])).foregroundStyle(.tertiary).padding(20))
    }
}

struct InstallerFile: Identifiable, Equatable {
    static let extensions: Set<String> = ["pkg", "mpkg", "dmg", "iso", "sparseimage", "sparsebundle", "xip"]
    var path: String
    var size: Int64
    var opened: Date?
    var id: String { path }
    /// Not opened for 30 days.
    var unused: Bool { opened.map { Date().timeIntervalSince($0) > 30 * 86400 } ?? true }
}

struct InstallersView: View {
    @ObservedObject var session: UninstallSession
    @State private var picked = Set<String>()
    var body: some View {
        VStack(spacing: 0) {
            Text(L("Installers and disk images in Downloads, Desktop and Documents. Once an app is installed they are usually not needed."))
                .font(.callout).foregroundStyle(.secondary).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            List(selection: $picked) {
                ForEach(session.installers) { f in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: f.path)).resizable().frame(width: 20, height: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text((f.path as NSString).lastPathComponent).lineLimit(1)
                            Text((f.path as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        if f.unused { Text(L("not opened for a month")).font(.caption).foregroundStyle(.secondary) }
                        Text(session.size(f.size)).monospacedDigit().foregroundStyle(.secondary)
                    }.tag(f.path)
                }
            }
            .overlay { if session.installers.isEmpty { Text(L("No installers or disk images found.")).foregroundStyle(.secondary) } }
            Divider()
            HStack {
                Button(L("Select Unused")) { picked = Set(session.installers.filter(\.unused).map(\.path)) }
                Spacer()
                Button(L("Move to Trash")) { session.trashInstallers(Array(picked)); picked = [] }.disabled(picked.isEmpty)
                Button(L("Done")) { session.showInstallers = false }.keyboardShortcut(.defaultAction)
            }.padding(10)
        }
        .frame(minWidth: 520, idealWidth: 640, minHeight: 300, idealHeight: 420)
    }
}

struct ReviewPane: View {
    @ObservedObject var session: UninstallSession
    var body: some View {
        let groups = Leftover.Group.allCases.filter { g in session.leftovers.contains { $0.group == g } }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { session.view = .list } label: { Image(systemName: "chevron.left") }.accessibilityLabel(L("Back"))
                if let i = session.current {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: i.path)).resizable().frame(width: 32, height: 32)
                    VStack(alignment: .leading) {
                        Text(i.name).font(.headline)
                        Text(session.alreadyTrashed ? L("Already in the Trash: these are the files it left behind.") : i.bundleID).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }.padding(10)
            Divider()
            List {
                ForEach(groups, id: \.self) { g in
                    Section(g.title) {
                        ForEach(session.leftovers.filter { $0.group == g }) { l in
                            HStack {
                                Toggle("", isOn: Binding(get: { l.selected }, set: { v in if let k = session.leftovers.firstIndex(where: { $0.path == l.path }) { session.leftovers[k].selected = v } }))
                                    .labelsHidden().disabled(!l.selectable)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(l.path).lineLimit(1).truncationMode(.middle)
                                    HStack(spacing: 6) {
                                        if l.needsAdmin { Label(L("Needs your password"), systemImage: "lock").font(.caption) }
                                        if l.launchLabel != nil { Label(L("Stopped first"), systemImage: "stop.circle").font(.caption) }
                                        if l.userData { Label(L("Your own files"), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                                        if l.byNameOnly { Label(L("Matched by name only"), systemImage: "questionmark.circle").font(.caption) }
                                    }.foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(session.size(l.size)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .contextMenu { Button(L("Show in Finder")) { System.reveal(URL(fileURLWithPath: l.path)) } }
                        }
                    }
                }
            }
            Divider()
            HStack {
                Text(Lf(L("%@ chosen"), session.size(session.chosenBytes))).monospacedDigit()
                Spacer()
                Button(L("Cancel")) { session.view = .list }
                Button(session.alreadyTrashed ? L("Remove Leftovers") : L("Remove")) { session.remove() }.keyboardShortcut(.defaultAction).anchor("disk.uninstall.remove")
            }.padding(10)
        }
    }
}

struct OrphansPane: View {
    @ObservedObject var session: UninstallSession
    @State private var chosen: Set<String> = []
    var body: some View {
        VStack(spacing: 0) {
            HStack { Button { session.view = .list } label: { Image(systemName: "chevron.left") }.accessibilityLabel(L("Back"))
                Text(L("Leftovers of removed apps")).font(.headline); Spacer() }.padding(10)
            Divider()
            List(selection: $chosen) {
                ForEach(session.orphans) { o in
                    HStack { Text(o.path).lineLimit(1).truncationMode(.middle); Spacer(); Text(o.group.title).font(.caption).foregroundStyle(.secondary); Text(session.size(o.size)).monospacedDigit() }.tag(o.path)
                }
            }
            .overlay { if session.orphans.isEmpty { Text(L("No leftovers found.")).foregroundStyle(.secondary) } }
            Divider()
            HStack { Text(L("Named after apps that are no longer installed. Check before removing.")).font(.caption).foregroundStyle(.secondary); Spacer()
                Button(L("Move to Trash")) { session.removeOrphans(session.orphans.filter { chosen.contains($0.path) }) }.disabled(chosen.isEmpty) }.padding(10)
        }
    }
}
