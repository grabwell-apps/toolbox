import AppKit
import SwiftUI
import ToolboxCore

/// Round A commands of a space window: back and forward, enclosing folder and back to the child, collecting a whole
/// folder, Quick Look, aliases, tags, compressing, and the scope bar's warning when the scanned place is gone.
extension SpaceDocument {
    func goBack() {
        guard let p = history.goBack(current: focus), let t = shown, p < t.count else { return }
        navigating = true; focus = p; navigating = false
        expanded.insert(p)
    }
    func goForward() {
        guard let n = history.goForward(current: focus), let t = shown, n < t.count else { return }
        navigating = true; focus = n; navigating = false
        expanded.insert(n)
    }

    /// Selects the folder holding the selection (remembering where it came from).
    func selectParent() {
        guard let t = shown, let s = selection, s != 0 else { return }
        let p = t.parent[Int(s)]
        guard p >= 0 else { return }
        parentTrail.wentUp(from: s)
        selection = p
        if !t.isAncestor(focus, of: p) && focus != p { navigating = true; focus = p; navigating = false }
    }
    /// Back down to the child Select Enclosing Folder left.
    func selectChild() {
        guard let t = shown, let s = selection else { return }
        if let c = parentTrail.back(current: s, parentOf: { t.parent[Int($0)] }) { select(c) }
        else if let first = t.sortedChildren(s, by: measure).first { select(first) }
    }

    /// Every item of the shown folder into the collector.
    func collectAll() {
        guard let t = shown else { return }
        let kids = t.children(focus).filter { refusal($0) == nil }
        addToCollector(kids)
        message = kids.isEmpty ? L("Nothing here can be collected.") : Lf(L("Collected %d items from “%@”."), kids.count, focus == 0 ? title : t.name(focus))
    }

    func quickLook(_ nodes: [Int32]) {
        let urls = nodes.compactMap { url($0) }
        if !urls.isEmpty { System.quickLook(urls) }
    }

    func makeAlias(_ n: Int32) {
        guard let u = url(n) else { return }
        do { let a = try System.makeAlias(u); message = Lf(L("Made “%@”."), a.lastPathComponent); rescanAfterChange([u.deletingLastPathComponent().path]) }
        catch { message = error.localizedDescription }
    }

    /// Finder tags, typed as a comma-separated list.
    func editTags(_ n: Int32) {
        guard let u = url(n) else { return }
        let now = System.tags(u)
        guard let typed = System.askText("disk.tags", title: L("Tags"), text: Lf(L("Tags for “%@”, separated by commas:"), u.lastPathComponent),
                                         value: now.joined(separator: ", ")) else { return }
        let tags = typed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        do { try System.setTags(tags, on: u); message = tags.isEmpty ? L("Tags removed.") : Lf(L("Tagged: %@."), tags.joined(separator: ", ")) }
        catch { message = error.localizedDescription }
    }

    func compress(_ nodes: [Int32]) {
        let urls = nodes.compactMap { url($0) }
        guard let first = urls.first else { return }
        if let z = System.compress(urls) { message = Lf(L("Compressed into “%@”."), z.lastPathComponent); rescanAfterChange([first.deletingLastPathComponent().path]) }
        else { message = L("Couldn't compress the items.") }
    }

    /// The scope bar's warning: the scanned disk or folder, or the shown folder, is gone.
    var scopeProblem: String? {
        guard let t = shown, tree?.loadedFromFile != true, !isScanning else { return nil }
        return SpaceScope.problem(roots: roots, shown: focus == 0 ? nil : t.path(focus)) { FileManager.default.fileExists(atPath: $0) }
    }

    /// Whether the scanned disk is a disk image (its figures need explaining).
    var isDiskImage: Bool {
        guard roots.count == 1 else { return false }
        return System.diskVolumes().first { $0.path == roots[0] }?.kinds.contains(.diskImage) ?? false
    }

    /// Created, modified and opened dates of an item.
    func dates(_ n: Int32) -> [(String, String)] {
        guard let t = shown, let st = FileStat.read(t.path(n)) else { return [] }
        let time = settings.datesWithTime ? Date.FormatStyle.TimeStyle.shortened : .omitted
        var out = [(L("Created"), st.created.formatted(date: .abbreviated, time: time))]
        if let m = t.date(t.modified[Int(n)]) { out.append((L("Modified"), m.formatted(date: .abbreviated, time: time))) }
        if t.isFolder(n), let d = t.date(t.newest[Int(n)]) { out.append((L("Newest inside"), d.formatted(date: .abbreviated, time: time))) }
        out.append((L("Last opened"), st.accessed.formatted(date: .abbreviated, time: time)))
        return out
    }

    func isToolbarShown(_ id: String) -> Bool { !settings.toolbarHidden.contains(id) }
}

/// Optional buttons of the map window's toolbar (hide or show them from the More menu).
enum SpaceToolbarItem: String, CaseIterable {
    case history, quickLook, highlight, styles
    var title: String {
        switch self {
        case .history: return L("Back and Forward")
        case .quickLook: return L("Quick Look")
        case .highlight: return L("Highlight Field")
        case .styles: return L("Map Styles")
        }
    }
}

/// Holds the ⌥ key state for views that change while it is down (the disk gauge).
final class OptionKeyWatch: ObservableObject {
    @Published private(set) var down = false
    private var monitor: Any?
    init() {
        down = NSEvent.modifierFlags.contains(.option)
        if System.selfTest { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.down = e.modifierFlags.contains(.option)
            return e
        }
    }
    deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
}

/// The free-space figures on the start screen: refreshed every two seconds while it is open.
final class VolumeFeed: ObservableObject {
    @Published private(set) var volumes: [SpaceVolume] = []
    private var timer: Timer?
    init() {
        volumes = System.diskVolumes()
    }
    func start() {
        timer?.invalidate()
        guard !System.selfTest else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func stop() { timer?.invalidate(); timer = nil }
    func refresh() {
        let v = System.diskVolumes()
        if v != volumes { volumes = v }
    }
}

/// Keyboard commands of a space window (hidden buttons): back/forward, enclosing folder, into the selection,
/// zoom in/out/reset and Quick Look.
struct SpaceKeyCommands: View {
    @ObservedObject var doc: SpaceDocument
    var body: some View {
        ZStack {
            Button("") { doc.goBack() }.keyboardShortcut("[", modifiers: .command)
            Button("") { doc.goForward() }.keyboardShortcut("]", modifiers: .command)
            Button("") { doc.zoomOut() }.keyboardShortcut(.upArrow, modifiers: .command)
            Button("") { if let s = doc.selection { doc.zoom(into: s) } }.keyboardShortcut(.downArrow, modifiers: .command)
            Button("") { if let s = doc.selection { doc.zoom(into: s) } }.keyboardShortcut("+", modifiers: .command)
            Button("") { if let s = doc.selection { doc.zoom(into: s) } }.keyboardShortcut("=", modifiers: .command)
            Button("") { doc.zoomOut() }.keyboardShortcut("-", modifiers: .command)
            Button("") { doc.focus = 0 }.keyboardShortcut("0", modifiers: .command)
            Button("") { if let s = doc.selection { doc.quickLook([s]) } }.keyboardShortcut("y", modifiers: .command)
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }
}
