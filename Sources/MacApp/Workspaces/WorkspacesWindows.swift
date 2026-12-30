import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

// MARK: - Display setups

/// Saved display setups: list (current one in bold), a drawing of each arrangement, a picture of its windows with
/// zoom, rename, delete, profiles, Make Active, swapping identical displays, stored windows and actions.
final class DisplaySetupsController: ObservableObject {
    unowned let tool: WorkspacesTool
    static let windowName = "workspaces-setups"
    static let size = CGSize(width: 900, height: 620)
    static let minSize = CGSize(width: 600, height: 420)
    @Published var selected: String?
    @Published var selectedAction: String?
    @Published var zoom = 1.0
    @Published var message = ""
    private var openInTest = false

    init(tool: WorkspacesTool) { self.tool = tool }

    var isOpen: Bool { (tool.controller?.windows.windows[DisplaySetupsController.windowName]?.isVisible ?? false) || (System.selfTest && openInTest) }

    func open() {
        tool.refreshDisplays()
        // Make sure the current setup is listed.
        if tool.library.configurations.firstIndex(where: { $0.key == DisplaySetup.key(tool.displays) }) == nil && !tool.displays.isEmpty {
            tool.change { _ = $0.ensureConfiguration(for: tool.displays) }
        }
        selected = selected ?? tool.currentConfiguration?.id ?? tool.library.configurations.first?.id
        tool.controller?.windows.show(DisplaySetupsController.windowName, title: L("Display Setups"), size: DisplaySetupsController.size,
                                      min: DisplaySetupsController.minSize) {
            DisplaySetupsView(c: self, tool: self.tool).frame(minWidth: DisplaySetupsController.minSize.width, minHeight: DisplaySetupsController.minSize.height)
        }
        openInTest = true
    }

    var index: Int? { tool.library.configurations.firstIndex { $0.id == selected } }
    var configuration: SavedConfiguration? { index.map { tool.library.configurations[$0] } }

    func change(_ f: (inout SavedConfiguration) -> Void) {
        guard let i = index else { return }
        tool.change { f(&$0.configurations[i]) }
    }

    func delete() {
        guard let c = configuration else { return }
        let a = System.ask("workspaces-delete-setup", title: L("Delete all stored windows for this display setup?"),
                           text: Lf(L("“%@”, its profiles, remembered positions and actions are removed."), c.name), buttons: [L("Delete"), L("Cancel")])
        guard a == 0 else { return }
        tool.change { $0.configurations.removeAll { $0.id == c.id } }
        selected = tool.library.configurations.first?.id
    }

    func makeActive() {
        guard let c = configuration else { return }
        do { message = try tool.makeActive(c.id) } catch { message = error.localizedDescription }
    }

    func addProfile() {
        change { c in
            let p = WindowProfile(name: Lf(L("Profile %d"), c.profiles.count + 1))
            c.profiles.append(p)
        }
    }

    func removeProfile(_ id: String) {
        change { c in
            guard c.profiles.count > 1 else { return }
            c.profiles.removeAll { $0.id == id }
            if c.activeProfile == id { c.activeProfile = c.profiles[0].id }
        }
    }

    func addAction(_ kind: SetupAction.Kind, text: String = "", name: String? = nil) {
        let a = SetupAction(name: name ?? kind.title, kind: kind, text: text)
        change { $0.actions.append(a) }
        selectedAction = a.id
    }

    func importAction() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.plainText, .text, UTType(filenameExtension: "applescript") ?? .text, .shellScript]
        guard p.runModal() == .OK, let url = p.url else { return }
        guard let data = try? Data(contentsOf: url) else { message = L("The file couldn't be read."); return }
        guard let text = SetupAction.importedText(data) else { message = L("Only plain text files can be imported."); return }
        let kind: SetupAction.Kind = ["sh", "zsh", "bash", "command"].contains(url.pathExtension.lowercased()) ? .shell : .appleScript
        addAction(kind, text: text, name: url.deletingPathExtension().lastPathComponent)
    }
}

struct DisplaySetupsView: View {
    @ObservedObject var c: DisplaySetupsController
    @ObservedObject var tool: WorkspacesTool

    var body: some View {
        HSplitView {
            list.frame(minWidth: 180, idealWidth: 220, maxWidth: 300)
            ScrollView {
                if let conf = c.configuration { SetupDetail(c: c, tool: tool, conf: conf).padding(18) }
                else { Text(L("No display setups yet. They are added as you use your displays.")).foregroundStyle(.secondary).padding(40) }
            }
            .frame(minWidth: 400)
        }
    }

    var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: $c.selected) {
                ForEach(tool.library.configurations) { conf in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(conf.name).fontWeight(conf.key == DisplaySetup.key(tool.displays) ? .bold : .regular)
                        Text(DisplaySetup.summary(conf.displays)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.tag(conf.id)
                }
            }
            HStack {
                Button { c.delete() } label: { Image(systemName: "minus") }.disabled(c.configuration == nil)
                    .accessibilityLabel(L("Delete display setup"))
                Spacer()
                Text(L("Bold: connected now")).font(.caption).foregroundStyle(.secondary)
            }.padding(8)
        }
    }
}

struct SetupDetail: View {
    @ObservedObject var c: DisplaySetupsController
    @ObservedObject var tool: WorkspacesTool
    let conf: SavedConfiguration

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField(L("Name"), text: Binding(get: { conf.name }, set: { v in c.change { $0.name = v } })).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                Spacer()
                Button(L("Make Active")) { c.makeActive() }
                    .disabled(DisplaySetup.arrangement(toMatch: conf.displays, current: tool.displays) == nil || conf.key == DisplaySetup.key(tool.displays))
                    .help(L("Arranges the connected displays as this setup, when the same displays are connected at the same resolutions."))
            }
            if !c.message.isEmpty { Label(c.message, systemImage: "info.circle").font(.caption) }
            ForEach(conf.displays, id: \.key) { d in Text(DisplaySetup.describe(d)).font(.caption).foregroundStyle(.secondary) }
            LayoutPreview2(windowSet: WindowSet(displays: conf.displays, windows: []), showWindows: false).frame(height: 110)
            ForEach(Array(conf.identicalDisplayPairs.enumerated()), id: \.offset) { _, pair in
                HStack {
                    Label(L("Two displays look alike; if their windows came back on the wrong sides, swap them."), systemImage: "arrow.left.arrow.right")
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                    Button(L("Swap Windows")) { c.change { $0.swapDisplays(pair.0, pair.1) } }
                }
            }
            profiles
            windowsPicture
            ActionsEditor(c: c, conf: conf)
        }
    }

    var profiles: some View {
        Card(L("Profiles"), symbol: "person.2") {
            Text(L("Several sets of stored windows for the same displays (Work, Presentations…). The checked one is restored."))
                .font(.caption).foregroundStyle(.secondary)
            ForEach(conf.profiles) { p in
                HStack {
                    Image(systemName: p.id == conf.activeProfile ? "checkmark.circle.fill" : "circle")
                        .onTapGesture { c.change { $0.activeProfile = p.id } }
                        .accessibilityLabel(p.id == conf.activeProfile ? L("Active profile") : L("Make active"))
                    TextField(L("Profile name"), text: Binding(get: { p.name }, set: { v in c.change { conf in
                        if let i = conf.profiles.firstIndex(where: { $0.id == p.id }) { conf.profiles[i].name = v }
                    } })).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                    Text(p.windows.count == 1 ? L("1 window") : Lf(L("%d windows"), p.windows.count)).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { c.removeProfile(p.id) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                        .disabled(conf.profiles.count < 2).accessibilityLabel(L("Remove profile"))
                }
            }
            HStack {
                Button { c.addProfile() } label: { Label(L("Add Profile"), systemImage: "plus") }
                Button(L("Edit Stored Windows…")) { StoredWindowsWindow.show(tool: tool, setupID: conf.id) }
            }
        }
    }

    var windowsPicture: some View {
        Card(L("Windows"), symbol: "macwindow.on.rectangle") {
            let set = conf.hasStored ? conf.set() : conf.lastKnownSet
            Text(conf.hasStored ? Lf(L("Stored in profile %@"), conf.profile.name)
                 : conf.lastKnown.isEmpty ? L("Nothing stored or remembered yet.") : L("Remembered automatically") + " " + (conf.lastKnownAt.map { LastLaunchedText.ago($0) } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(L("Zoom")).font(.caption)
                Slider(value: $c.zoom, in: 1...3).frame(maxWidth: 200)
            }
            ScrollView([.horizontal, .vertical]) {
                LayoutPreview2(windowSet: set).frame(width: 520 * c.zoom, height: 220 * c.zoom)
            }.frame(height: 230)
        }
    }
}

struct ActionsEditor: View {
    @ObservedObject var c: DisplaySetupsController
    let conf: SavedConfiguration

    var body: some View {
        Card(L("Actions"), symbol: "bolt") {
            Text(L("Scripts run when these displays become active (for example to change the wallpaper or open an app)."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(conf.actions) { a in
                HStack {
                    Image(systemName: a.kind == .shortcut ? "square.2.layers.3d" : "applescript")
                    Text(a.name).fontWeight(c.selectedAction == a.id ? .semibold : .regular)
                    Text(a.kind.title).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Toggle("", isOn: Binding(get: { a.enabled }, set: { v in update(a.id) { $0.enabled = v } })).labelsHidden()
                }
                .contentShape(Rectangle())
                .onTapGesture { c.selectedAction = a.id }
            }
            HStack {
                Menu(L("Add Action")) {
                    ForEach(SetupAction.Kind.allCases, id: \.self) { k in Button(k.title) { c.addAction(k) } }
                    Divider()
                    Button(L("Import from a File…")) { c.importAction() }
                }.fixedSize()
                if let id = c.selectedAction, conf.actions.contains(where: { $0.id == id }) {
                    Button(L("Remove"), role: .destructive) { c.change { $0.actions.removeAll { $0.id == id } }; c.selectedAction = nil }
                }
            }
            if let a = conf.actions.first(where: { $0.id == c.selectedAction }) { detail(a) }
        }
    }

    func update(_ id: String, _ f: (inout SetupAction) -> Void) {
        c.change { conf in if let i = conf.actions.firstIndex(where: { $0.id == id }) { f(&conf.actions[i]) } }
    }

    func detail(_ a: SetupAction) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L("Name"), text: Binding(get: { a.name }, set: { v in update(a.id) { $0.name = v } })).textFieldStyle(.roundedBorder)
            if a.kind == .shortcut {
                TextField(L("Name of the Shortcut"), text: Binding(get: { a.text }, set: { v in update(a.id) { $0.text = v } })).textFieldStyle(.roundedBorder)
            } else {
                TextEditor(text: Binding(get: { a.text }, set: { v in update(a.id) { $0.text = v } }))
                    .font(.system(.body, design: .monospaced)).frame(minHeight: 120)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.15)))
            }
            Toggle(L("Only when the displays change (off: also on Restore Window Positions)"), isOn: Binding(get: { a.onlyOnDisplayChange }, set: { v in update(a.id) { $0.onlyOnDisplayChange = v } }))
            HStack {
                if a.kind == .appleScript {
                    Button(L("Check")) { c.message = System.compileAppleScript(a.text).map { L("The script has an error:") + " " + $0 } ?? L("The script is fine.") }
                }
                Button(L("Run")) { c.message = System.runSetupAction(a).map { L("The action failed:") + " " + $0 } ?? L("The action ran.") }
            }
            if a.kind == .appleScript {
                Text(L("Scripts that control other apps make macOS ask for Automation permission the first time.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Stored windows

/// Edit stored windows: apps (− removes all their windows) and their windows (label, title pattern, pattern only).
/// Both lists stretch with the window.
enum StoredWindowsWindow {
    static let name = "workspaces-stored"
    static func show(tool: WorkspacesTool, setupID: String) {
        tool.controller?.windows.show(name, title: L("Stored Windows"), size: CGSize(width: 760, height: 460), min: CGSize(width: 600, height: 360)) {
            StoredWindowsView(tool: tool, setupID: setupID).frame(minWidth: 600, minHeight: 360)
        }
    }
}

struct StoredWindowsView: View {
    @ObservedObject var tool: WorkspacesTool
    let setupID: String
    @State private var app: String?

    var index: Int? { tool.library.configurations.firstIndex { $0.id == setupID } }
    var conf: SavedConfiguration? { index.map { tool.library.configurations[$0] } }
    var windows: [SavedWindow] { conf?.profile.windows ?? [] }
    var apps: [SavedWindow] {
        var seen: Set<String> = []
        return windows.filter { seen.insert($0.bundleID).inserted }
    }

    func change(_ f: (inout [SavedWindow]) -> Void) {
        guard let i = index else { return }
        tool.change { lib in
            let p = lib.configurations[i].profileIndex
            f(&lib.configurations[i].profiles[p].windows)
        }
    }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading) {
                Text(L("Applications")).font(.headline).padding([.top, .horizontal], 10)
                List(selection: $app) {
                    ForEach(apps, id: \.bundleID) { a in
                        HStack {
                            Image(nsImage: System.appIcon(bundleID: a.bundleID, path: a.appPath)).resizable().frame(width: 18, height: 18)
                            Text(a.appName)
                        }.tag(a.bundleID)
                    }
                }
                Button { if let a = app { change { $0.removeAll { $0.bundleID == a } }; app = nil } } label: { Image(systemName: "minus") }
                    .disabled(app == nil).padding(8).accessibilityLabel(L("Remove the app's stored windows"))
            }
            .frame(minWidth: 180, idealWidth: 220)
            VStack(alignment: .leading) {
                Text(L("Windows")).font(.headline).padding([.top, .horizontal], 10)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(windows.filter { app == nil || $0.bundleID == app }) { w in row(w) }
                        if windows.isEmpty { Text(L("Nothing stored for this profile yet.")).foregroundStyle(.secondary) }
                    }.padding(10)
                }
            }
            .frame(minWidth: 380)
        }
    }

    func row(_ w: SavedWindow) -> some View {
        func bind<T>(_ kp: WritableKeyPath<SavedWindow, T>) -> Binding<T> {
            Binding(get: { w[keyPath: kp] }, set: { v in change { list in if let i = list.firstIndex(where: { $0.id == w.id }) { list[i][keyPath: kp] = v } } })
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(w.appName).font(.caption).foregroundStyle(.secondary)
                Text(w.title.isEmpty ? L("(no title)") : "“\(w.title)”").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button { change { $0.removeAll { $0.id == w.id } } } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    .accessibilityLabel(L("Remove stored window"))
            }
            TextField(L("Descriptive label"), text: bind(\.label)).textFieldStyle(.roundedBorder)
            HStack {
                TextField(L("Regular expression"), text: bind(\.titlePattern)).textFieldStyle(.roundedBorder)
                Toggle(L("Match by pattern only"), isOn: bind(\.patternOnly)).disabled(w.titlePattern.isEmpty)
            }
            if !WindowMatcher.isValidPattern(w.titlePattern) {
                Label(L("This pattern isn't a valid regular expression."), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            if !w.links.isEmpty {
                Text(L("Linked titles:") + " " + w.links.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
    }
}

// MARK: - Link the active window

/// When a window is no longer recognised, pick its stored counterpart: the window is moved there and the link kept.
enum LinkChooser {
    static let name = "workspaces-link"
    static func show(tool: WorkspacesTool) {
        tool.refreshDisplays()
        guard let f = System.focusedWindow(), let b = f.bundleID else { return tool.tellIfNoWindow(tool.report(L("There is no window in front to link."))) }
        guard let conf = tool.currentConfiguration, conf.hasStored else { return tool.tellIfNoWindow(tool.report(L("Nothing is stored for these displays yet."))) }
        tool.controller?.windows.show(name, title: L("Link Active Window"), size: CGSize(width: 520, height: 460), min: CGSize(width: 420, height: 320)) {
            LinkChooserView(tool: tool, title: f.title, bundleID: b, appName: f.appName, close: { tool.controller?.windows.close(name) })
                .frame(minWidth: 420, minHeight: 320)
        }
    }

    /// Links and puts the window in its stored place. Asks before replacing a link to another stored window.
    @discardableResult
    static func link(tool: WorkspacesTool, title: String, to savedID: String) -> Bool {
        guard let i = tool.library.configurationIndex(for: tool.displays) else { return false }
        var conf = tool.library.configurations[i]
        if !conf.link(title: title, to: savedID, replace: false) {
            let a = System.ask("workspaces-relink", title: L("The active window is already linked to another stored window. Replace the link?"),
                               text: "", buttons: [L("Replace"), L("Cancel")])
            guard a == 0 else { return false }
            _ = conf.link(title: title, to: savedID, replace: true)
        }
        tool.change { $0.configurations[i] = conf }
        if let s = conf.profile.windows.first(where: { $0.id == savedID }) {
            tool.restore(WindowSet(displays: conf.displays, windows: [s]), reason: L("Linked"), onlyApp: s.bundleID, bringToFront: true, quiet: true)
        }
        return true
    }
}

struct LinkChooserView: View {
    @ObservedObject var tool: WorkspacesTool
    let title: String
    let bundleID: String
    let appName: String
    let close: () -> Void
    @State private var choice: String?

    var stored: [SavedWindow] {
        let all = tool.currentConfiguration?.profile.windows ?? []
        return all.filter { $0.bundleID == bundleID } + all.filter { $0.bundleID != bundleID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Lf(L("Which stored window is “%@” (%@)?"), title, appName)).font(.headline).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(stored) { s in
                        HStack(spacing: 10) {
                            LayoutPreview2(windowSet: WindowSet(displays: tool.currentConfiguration?.displays ?? [], windows: [s]), highlight: s.id)
                                .frame(width: 120, height: 60)
                            VStack(alignment: .leading) {
                                Text(s.appName)
                                Text(s.displayLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(choice == s.id ? Color.accentColor.opacity(0.2) : Color.clear))
                        .contentShape(Rectangle())
                        .onTapGesture { choice = s.id }
                    }
                }
            }
            Text(L("Pictures show where each stored window goes (no screenshots are taken).")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("Cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(L("Link and Move")) { if let c = choice, LinkChooser.link(tool: tool, title: title, to: c) { close() } }
                    .keyboardShortcut(.defaultAction).disabled(choice == nil)
            }
        }
        .padding(16)
    }
}

// MARK: - Quick profile chooser

/// The profile shortcut shows a floating list and moves to the next profile; pressing it again (keys still held)
/// moves on; letting go of the keys picks the profile and restores it.
final class ProfileChooser: ObservableObject {
    unowned let tool: WorkspacesTool
    @Published private(set) var index = 0
    @Published private(set) var profiles: [WindowProfile] = []
    private var panel: NSPanel?
    private var timer: Timer?
    private(set) var isShowing = false
    static let size = CGSize(width: 269, height: 281)

    init(tool: WorkspacesTool) { self.tool = tool }

    func advance() {
        tool.refreshDisplays()
        guard let conf = tool.currentConfiguration, conf.profiles.count > 1 else {
            tool.tellIfNoWindow(tool.report(L("These displays have only one profile. Add more in Display Setups.")))
            return
        }
        if !isShowing {
            profiles = conf.profiles
            index = conf.profileIndex
            show()
        }
        index = (index + 1) % profiles.count
    }

    private func show() {
        isShowing = true
        if System.selfTest { return System.record("profile chooser") }
        let p = NSPanel(contentRect: CGRect(origin: .zero, size: ProfileChooser.size), styleMask: [.nonactivatingPanel, .titled, .utilityWindow, .hudWindow], backing: .buffered, defer: false)
        p.title = L("Profiles")
        p.level = .floating
        p.contentView = NSHostingView(rootView: ProfileChooserView(chooser: self))
        p.center()
        p.orderFrontRegardless()
        panel = p
        // Let go of the modifier keys to choose.
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            if NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty { self?.choose() }
        }
    }

    func choose() {
        guard isShowing, profiles.indices.contains(index) else { return hide() }
        let id = profiles[index].id
        hide()
        tool.switchProfile(id)
    }

    func hide() {
        isShowing = false
        timer?.invalidate(); timer = nil
        panel?.orderOut(nil); panel = nil
    }
}

struct ProfileChooserView: View {
    @ObservedObject var chooser: ProfileChooser
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(chooser.profiles.enumerated()), id: \.offset) { i, p in
                    Text(p.name)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(i == chooser.index ? Color.accentColor.opacity(0.35) : .clear))
                }
            }.padding(10)
        }
        .frame(width: ProfileChooser.size.width, height: ProfileChooser.size.height - 28)
    }
}
