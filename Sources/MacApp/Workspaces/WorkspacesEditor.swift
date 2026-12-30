import AppKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

// MARK: - Capture mode

/// Capture: the editor steps aside, a thin red frame marks every display (clicks go through it) and a small floating
/// window offers Capture and Cancel. The desktop stays usable meanwhile.
final class CaptureController: ObservableObject {
    unowned let tool: WorkspacesTool
    @Published private(set) var isCapturing = false
    private var frames: [NSPanel] = []
    private var panel: NSPanel?
    private var completion: ((WindowSet?, [Capture.Skipped]) -> Void)?
    static let panelSize = CGSize(width: 420, height: 144)

    init(tool: WorkspacesTool) { self.tool = tool }

    func start(_ done: @escaping (WindowSet?, [Capture.Skipped]) -> Void) {
        if isCapturing { end() }
        isCapturing = true
        completion = done
        tool.editor.stepAside()
        tool.refreshDisplays()
        if System.selfTest { return System.record("capture mode") }
        for d in tool.displays {
            let p = NSPanel(contentRect: System.appKitRect(d.frame), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            p.contentView = NSHostingView(rootView: Rectangle().strokeBorder(Color.red, lineWidth: 4).ignoresSafeArea())
            p.orderFrontRegardless()
            frames.append(p)
        }
        let p = NSPanel(contentRect: CGRect(origin: .zero, size: CaptureController.panelSize), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        p.title = L("Capture Workspace")
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: CapturePanelView(capture: self))
        if let main = tool.displays.first { let r = System.appKitRect(main.visibleFrame); p.setFrameOrigin(CGPoint(x: r.midX - 210, y: r.maxY - 200)) }
        p.makeKeyAndOrderFront(nil)
        NSApp.activate()
        panel = p
    }

    /// The editor's shortcut (or the menu) during a capture: only the capture panel comes forward; the capture goes on.
    func bringForward() {
        guard isCapturing else { return }
        if System.selfTest { return System.record("capture panel forward") }
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func finish() {
        guard isCapturing else { return }
        // Without Accessibility no window can be read: say so instead of returning an empty capture.
        if !System.selfTest && System.permissionStatus(.accessibility) != .granted {
            let done = completion
            end()
            tool.report(Lf(L("Capture failed: reading windows needs %@ (General › Permissions)."), Permission.accessibility.title))
            done?(nil, [])
            return
        }
        let r = tool.captureNow(includeMinimized: true, patient: true)
        let done = completion
        end()
        done?(r.set, r.skipped)
    }

    /// Cancel, Esc in the panel, or bringing the editor back.
    func cancel() {
        guard isCapturing else { return }
        let done = completion
        end()
        done?(nil, [])
    }

    private func end() {
        isCapturing = false
        completion = nil
        for f in frames { f.orderOut(nil) }
        frames = []
        panel?.orderOut(nil)
        panel = nil
    }
}

struct CapturePanelView: View {
    @ObservedObject var capture: CaptureController
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Arrange your windows, then click Capture."))
            Text(L("Every app window on this Space is recorded, minimised ones too."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("Cancel")) { capture.cancel() }.keyboardShortcut(.cancelAction)
                Button(L("Capture")) { capture.finish() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: CaptureController.panelSize.width, height: CaptureController.panelSize.height - 28)
    }
}

// MARK: - Editor

/// The Workspaces editor: an overview of workspaces and an edit page for one.
final class WorkspacesEditorController: ObservableObject {
    unowned let tool: WorkspacesTool
    static let windowName = "workspaces-editor"
    static let size = CGSize(width: 1100, height: 760)
    static let minSize = CGSize(width: 750, height: 680)

    @Published var draft: Workspace?
    @Published var setIndex = 0
    @Published var isNew = false
    @Published private(set) var original: Workspace?
    /// The workspace before a Launch & edit capture (Revert).
    @Published var beforeLaunchEdit: Workspace?
    @Published var query = ""
    @Published var expanded: Set<String> = []
    @Published var missingDisplay = false
    @Published var notice = ""
    private var openInTest = false

    init(tool: WorkspacesTool) { self.tool = tool }

    var hasUnsavedEdits: Bool { draft != nil && (isNew || draft != original) }
    var window: NSWindow? { tool.controller?.windows.windows[WorkspacesEditorController.windowName] }
    var isOpen: Bool { (window?.isVisible ?? false) || (System.selfTest && openInTest) }

    /// The shortcut, the Settings button and the command line toggle: in front → closes; otherwise comes forward.
    /// During a capture only the capture panel comes forward (the capture isn't lost).
    func toggle() {
        if tool.capture.isCapturing { tool.capture.bringForward(); return }
        if isOpen && (System.selfTest || window?.isKeyWindow == true) { close() } else { open() }
    }

    func open(edit id: String? = nil, missingDisplay: Bool = false) {
        if tool.capture.isCapturing { tool.capture.bringForward(); return }
        if let id, let w = tool.library.workspace(id) { begin(w, isNew: false) }
        self.missingDisplay = missingDisplay
        show()
    }

    /// The minimum size, lowered to the screen on a screen smaller than it, so the window never exceeds the screen.
    static func minimum(for screen: CGSize?) -> CGSize {
        guard let s = screen else { return minSize }
        return CGSize(width: min(minSize.width, s.width), height: min(minSize.height, s.height))
    }
    var minimum: CGSize { WorkspacesEditorController.minimum(for: System.selfTest ? nil : NSScreen.main?.visibleFrame.size) }

    private func show() {
        guard let c = tool.controller else { return }
        c.windows.show(WorkspacesEditorController.windowName, title: L("Workspaces"), size: WorkspacesEditorController.size,
                       min: minimum) {
            WorkspacesEditorView(editor: self, tool: self.tool)
        }
        openInTest = true
    }

    func close() {
        openInTest = false
        tool.controller?.windows.close(WorkspacesEditorController.windowName)
    }

    func stepAside() {
        if !System.selfTest { window?.orderOut(nil) }
    }

    // MARK: Pages

    func begin(_ w: Workspace, isNew new: Bool) {
        var w = w
        // A launcher deleted by hand is forgotten (the page then offers Make Launcher again). When its folder
        // can't be read, it is left as it is.
        if !new, !w.launcherPath.isEmpty, tool.launcherState(w.launcherPath) == .missing {
            tool.forgetLauncher(of: w.id)
            w.launcherPath = ""
        }
        draft = w
        original = new ? nil : w
        isNew = new
        beforeLaunchEdit = nil
        expanded = []
        notice = ""
        tool.refreshDisplays()
        setIndex = w.setIndex(for: tool.displays) ?? 0
    }

    /// "+ Create Workspace": capture, then the new workspace's edit page.
    func create() {
        tool.capture.start { [weak self] set, skipped in
            guard let self else { return }
            defer { self.show() }
            guard let set else { return }
            self.begin(Workspace(name: self.tool.library.nextName(), sets: [set]), isNew: true)
            self.note(skipped)
            // Nothing to record: say so (Save and Launch & Edit stay off until an app is added).
            if set.windows.isEmpty {
                let left = self.notice
                self.notice = L("No windows to capture: no app window on this Space could be recorded. Open your apps and Recapture, or add apps with Add App.")
                if !left.isEmpty { self.notice += " " + left }
            }
        }
    }

    func edit(_ id: String) {
        guard let w = tool.library.workspace(id) else { return }
        begin(w, isNew: false)
        missingDisplay = false
    }

    private func note(_ skipped: [Capture.Skipped]) {
        notice = skipped.isEmpty ? "" : L("Left out:") + " " + skipped.map { "\($0.appName) (\($0.reason))" }.joined(separator: ", ")
    }

    /// Back or Esc: to the overview. Unsaved edits are only dropped after asking (a lesson from the original).
    func back() {
        if hasUnsavedEdits {
            let a = System.ask("workspaces-discard", title: isNew ? L("Discard this new workspace?") : L("Discard your changes?"),
                               text: L("Your edits to this workspace haven't been saved."), buttons: [L("Discard"), L("Keep Editing")])
            if a != 0 { return }
        }
        draft = nil
        original = nil
        beforeLaunchEdit = nil
        missingDisplay = false
        query = ""
        if tool.changedOnDisk { tool.reloadFromDisk() }
    }

    var currentSet: WindowSet? {
        guard let d = draft, d.sets.indices.contains(setIndex) else { return draft?.sets.first }
        return d.sets[setIndex]
    }

    func update(_ f: (inout Workspace) -> Void) {
        guard var d = draft else { return }
        f(&d)
        draft = d
    }

    func updateSet(_ f: (inout WindowSet) -> Void) {
        update { d in
            guard d.sets.indices.contains(setIndex) else { return }
            f(&d.sets[setIndex])
        }
    }

    func updateWindow(_ id: String, _ f: (inout SavedWindow) -> Void) {
        updateSet { s in if let i = s.windows.firstIndex(where: { $0.id == id }) { f(&s.windows[i]) } }
    }

    var problems: [Workspace.Problem] {
        guard let d = draft, let s = currentSet else { return [.noApps] }
        return d.problems(in: s)
    }

    func save() {
        guard var d = draft, problems.isEmpty, !tool.changedOnDisk else { return }
        // Changed on disk since it was opened (other than a newer Last launched): the bar says so, Save waits.
        if !isNew && tool.checkChangedOnDisk(original: original, id: d.id) { return }
        if let l = tool.library.workspace(d.id)?.lastLaunched, l > (d.lastLaunched ?? .distantPast) { d.lastLaunched = l }
        let renamed = original.map { $0.name != d.name } ?? false
        tool.change { $0.save(d) }
        if renamed, let saved = tool.library.workspace(d.id) { tool.renameLauncher(of: saved) }
        tool.report(Lf(L("Saved “%@”."), d.name))
        draft = nil; original = nil; isNew = false; beforeLaunchEdit = nil; missingDisplay = false
    }

    func delete() {
        guard let d = draft, !tool.changedOnDisk else { return }
        if tool.checkChangedOnDisk(original: original, id: d.id) { return }
        let a = System.ask("workspaces-delete", title: L("Delete this workspace?"), text: Lf(L("“%@” and its launcher are removed."), d.name),
                           buttons: [L("Delete"), L("Cancel")])
        guard a == 0 else { return }
        let removed = tool.library.workspace(d.id)
        tool.change { $0.delete(d.id) }
        if let removed { tool.removeLauncher(path: removed.launcherPath) }
        // The notice above the list says what just happened (it kept "Saved …" before: BUG 48).
        tool.report(Lf(L("Deleted “%@”."), d.name))
        draft = nil; original = nil; isNew = false
    }

    /// Launches the workspace as edited (unsaved edits included, Last launched not updated), then captures again so the
    /// windows can be adjusted; per-app settings stay for apps still there.
    func launchAndEdit() {
        guard let d = draft else { return }
        beforeLaunchEdit = d
        if let err = tool.launch(d.id, draft: d, recordLaunch: false, done: { [weak self] r in
            guard let self else { return }
            // Nothing started and no window was moved: explain instead of doing nothing.
            if !r.apps.contains(where: { $0.result == .arranged || $0.result == .launched }) {
                self.notice = r.cancelled ? L("The launch was cancelled, so capture didn't start.")
                    : L("Nothing was launched or moved (every app failed, was skipped or was removed), so capture didn't start. Check the apps below, or Recapture.")
                self.beforeLaunchEdit = nil
                return
            }
            self.recapture()
        }) {
            notice = err
            beforeLaunchEdit = nil
        }
    }

    /// Captures again. From the Recapture button, an existing layout for these displays is replaced or merged
    /// (merge keeps windows that aren't open now and adds the new ones), after asking.
    func recapture(ask: Bool = false) {
        tool.capture.start { [weak self] set, skipped in
            guard let self else { return }
            defer { self.show() }
            guard let set else { return }
            var merge = false
            if ask, self.draft?.sets.contains(where: { $0.setupKey == set.setupKey }) == true {
                let a = System.ask("workspaces-recapture", title: Lf(L("Replace the saved layout of “%@”, or merge the new one in?"), self.draft?.name ?? ""),
                                   text: L("Merge keeps saved windows that aren't open now and adds the new ones."),
                                   buttons: [L("Replace"), L("Merge"), L("Cancel")])
                if a == 2 { return }
                merge = a == 1
            }
            self.update { $0.store(set, merge: merge) }
            self.setIndex = self.draft?.sets.firstIndex { $0.setupKey == set.setupKey } ?? 0
            self.missingDisplay = false
            self.note(skipped)
        }
    }

    func revert() {
        guard let b = beforeLaunchEdit else { return }
        draft = b
        beforeLaunchEdit = nil
    }

    /// From a card: launches, or opens the edit page when a saved display can't be matched.
    func launch(_ id: String) {
        guard let w = tool.library.workspace(id) else { return }
        if w.launchApps && tool.needsDisplayChoice(w) {
            begin(w, isNew: false)
            missingDisplay = true
            return
        }
        if let err = tool.launch(id) { tool.report(err) }
    }

    /// Windows of a saved display go to a connected display instead.
    func useConnected(_ current: DisplayInfo, for missing: String) {
        updateSet { s in
            if s.display(current.key) == nil { s.displays.append(current) }
            s.remap(display: missing, to: current.key)
            s.displays.removeAll { d in d.key == missing && !s.windows.contains { $0.displayKey == missing } }
        }
        missingDisplay = false
    }

    var missingDisplays: [DisplayInfo] {
        guard let s = currentSet else { return [] }
        let m = DisplaySetup.match(saved: s.displays, current: tool.displays)
        return s.displays.filter { d in m[d.key] == nil && s.included.contains { $0.displayKey == d.key } }
    }

    func addApp(at url: URL) {
        guard let b = Bundle(url: url), let id = b.bundleIdentifier, let s = currentSet else { return }
        let name = (b.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? (b.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let d = DisplaySetup.main(s.displays) ?? DisplaySetup.main(tool.displays)
        guard let d else { return }
        let a = d.visibleFrame
        var w = SavedWindow(bundleID: id, appName: name, appPath: url.path, displayKey: d.key,
                            frame: CGRect(x: a.minX + a.width * 0.2, y: a.minY + a.height * 0.15, width: a.width * 0.6, height: a.height * 0.7).roundedRect,
                            order: (s.windows.map(\.order).max() ?? -1) + 1)
        w.number = s.windows.filter { $0.bundleID == id }.count + 1
        updateSet { set in
            if set.display(d.key) == nil { set.displays.append(d) }
            set.windows.append(w)
        }
        expanded.insert(w.id)
    }
}

// MARK: - Views

struct WorkspacesEditorView: View {
    @ObservedObject var editor: WorkspacesEditorController
    @ObservedObject var tool: WorkspacesTool

    var body: some View {
        VStack(spacing: 0) {
            problemBars
            if editor.draft != nil {
                WorkspaceEditPage(editor: editor, tool: tool)
            } else {
                WorkspacesOverview(editor: editor, tool: tool)
            }
        }
        .frame(minWidth: editor.minimum.width, minHeight: editor.minimum.height)
    }

    @ViewBuilder var problemBars: some View {
        if let p = tool.loadProblem {
            ProblemBar(text: L("Couldn't load all workspaces.") + " " + p, buttons: [(L("Try Again"), { tool.retryLoad() }), (L("Start Over"), { tool.startOver() })])
        }
        if tool.changedOnDisk {
            ProblemBar(text: L("The workspaces changed on disk. Reloading discards your unsaved edits."),
                       buttons: [(L("Discard Changes and Reload"), {
                           // Reopens the workspace being edited (the overview if it was deleted elsewhere).
                           let id = editor.isNew ? nil : editor.draft?.id
                           editor.draft = nil
                           tool.reloadFromDisk()
                           if let id, tool.library.workspace(id) != nil { editor.edit(id) }
                       })])
        }
        if let p = tool.saveProblem {
            ProblemBar(text: p, buttons: [(L("Try Again"), { tool.writeLibrary() })])
        }
    }
}

struct ProblemBar: View {
    let text: String
    let buttons: [(String, () -> Void)]
    var body: some View {
        HStack {
            Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            Spacer()
            ForEach(Array(buttons.enumerated()), id: \.offset) { _, b in Button(b.0, action: b.1) }
        }
        .padding(10)
        .background(Color.orange.opacity(0.12))
    }
}

/// Content column at most 1000 wide, centred.
struct CentredColumn<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            content.frame(maxWidth: 1000)
            Spacer(minLength: 0)
        }
    }
}

struct WorkspacesOverview: View {
    @ObservedObject var editor: WorkspacesEditorController
    @ObservedObject var tool: WorkspacesTool
    @FocusState private var searchFocused: Bool

    var list: [Workspace] { tool.library.sorted(tool.library.filtered(editor.query), by: tool.settings.sort) }

    var body: some View {
        ScrollView {
            CentredColumn {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text(L("Workspaces")).font(.title2.bold())
                        Spacer()
                        Button { editor.create() } label: { Label(L("Create Workspace"), systemImage: "plus") }
                            .buttonStyle(.borderedProminent)
                    }
                    HStack {
                        TextField(L("Search for workspaces or apps"), text: $editor.query)
                            .textFieldStyle(.roundedBorder).focused($searchFocused)
                            .onExitCommand { editor.query = "" }
                            .frame(maxWidth: 360)
                        Button("") { searchFocused = true }.keyboardShortcut("f").opacity(0).frame(width: 0).accessibilityHidden(true)
                        Spacer()
                        Picker(L("Sort by"), selection: Binding(get: { tool.settings.sort }, set: { v in tool.update { $0.sort = v } })) {
                            ForEach(WorkspaceSort.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.fixedSize()
                    }
                    if !tool.status.isEmpty {
                        HStack {
                            Label(tool.status, systemImage: "info.circle").font(.callout)
                            Spacer()
                            Button(L("Dismiss")) { tool.status = "" }.buttonStyle(.link)
                        }
                    }
                    if tool.library.workspaces.isEmpty {
                        empty(L("There are no saved workspaces."), L("Arrange the apps you use together, then Create Workspace records them and where their windows are."))
                    } else if list.isEmpty {
                        empty(L("No workspaces match the search."), "")
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            LazyVStack(spacing: 10) {
                                ForEach(list) { w in WorkspaceCard(workspace: w, now: ctx.date, editor: editor) }
                            }
                        }
                    }
                }
                .padding(24)
            }
        }
        // The search box has focus whenever the overview shows.
        .onAppear { DispatchQueue.main.async { searchFocused = true } }
    }

    func empty(_ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up").font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            if !text.isEmpty { Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity).padding(40)
    }
}

struct AppIcons: View {
    let apps: [SavedWindow]
    var size: CGFloat = 24
    var body: some View {
        HStack(spacing: 4) {
            ForEach(apps.prefix(14), id: \.id) { a in
                Image(nsImage: System.appIcon(bundleID: a.bundleID, path: a.appPath)).resizable().frame(width: size, height: size)
                    .help(a.appName)
            }
            if apps.count > 14 { Text("+\(apps.count - 14)").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct WorkspaceCard: View {
    let workspace: Workspace
    let now: Date
    @ObservedObject var editor: WorkspacesEditorController

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(workspace.name).font(.headline)
                AppIcons(apps: workspace.apps)
                HStack(spacing: 12) {
                    Text(workspace.appCountText)
                    Text(LastLaunchedText.text(workspace.lastLaunched, now: now))
                    if !workspace.launchApps { Text(L("arranges open windows only")) }
                    if workspace.sets.count > 1 { Text(Lf(L("%d display setups"), workspace.sets.count)) }
                }.font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("Launch")) { editor.launch(workspace.id) }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
        .contentShape(Rectangle())
        .onTapGesture { editor.edit(workspace.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(L("Opens the workspace for editing"))
    }
}

struct WorkspaceEditPage: View {
    @ObservedObject var editor: WorkspacesEditorController
    @ObservedObject var tool: WorkspacesTool
    @State private var nameBefore = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        if let d = editor.draft, let set = editor.currentSet {
            VStack(spacing: 0) {
                toolbar(d)
                Divider()
                ScrollView {
                    CentredColumn {
                        VStack(alignment: .leading, spacing: 14) {
                            nameField(d)
                            if !editor.notice.isEmpty { Label(editor.notice, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }
                            if !editor.problems.isEmpty {
                                ForEach(editor.problems, id: \.message) { p in Label(p.message, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
                            }
                            if editor.missingDisplay || !editor.missingDisplays.isEmpty { missingBar }
                            if d.sets.count > 1 { setPicker(d) }
                            LayoutPreview2(windowSet: set, highlight: nil).frame(height: 220)
                            WorkspaceOptions(editor: editor, tool: tool, workspace: d, windowSet: set)
                            WorkspaceAppList(editor: editor, tool: tool, windowSet: set)
                        }
                        .padding(24)
                    }
                }
            }
            .onExitCommand { editor.back() }
        }
    }

    func toolbar(_ d: Workspace) -> some View {
        HStack(spacing: 10) {
            Button { editor.back() } label: { Label(L("Back"), systemImage: "chevron.left") }
            Text(editor.isNew ? L("Create Workspace") : L("Edit Workspace")).font(.title3.bold())
            Spacer()
            Button(L("Revert")) { editor.revert() }.disabled(editor.beforeLaunchEdit == nil)
                .help(L("Back to how the workspace was before Launch & Edit"))
            Button(L("Launch & Edit")) { editor.launchAndEdit() }
                .disabled(tool.isLaunching || tool.capture.isCapturing || (editor.currentSet?.included.isEmpty ?? true))
                .help(L("Launches it as edited, then captures again so you can adjust the windows"))
            Button(L("Save")) { editor.save() }.keyboardShortcut("s").buttonStyle(.borderedProminent)
                .disabled(!editor.problems.isEmpty || tool.changedOnDisk)
            if !editor.isNew {
                Button { editor.delete() } label: { Image(systemName: "trash") }.help(L("Delete workspace")).accessibilityLabel(L("Delete workspace"))
                    .disabled(tool.changedOnDisk)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    func nameField(_ d: Workspace) -> some View {
        HStack {
            Text(L("Name")).foregroundStyle(.secondary)
            TextField(L("Name"), text: Binding(get: { d.name }, set: { v in editor.update { $0.name = v } }))
                .textFieldStyle(.roundedBorder).frame(maxWidth: 420)
                .focused($nameFocused)
                // The name applies as you type; Return ends editing; Esc puts back the name it had when the field got focus.
                .onChange(of: nameFocused) { _, on in if on { nameBefore = editor.draft?.name ?? "" } }
                .onSubmit { nameBefore = editor.draft?.name ?? ""; nameFocused = false }
                .onExitCommand { editor.update { $0.name = nameBefore }; nameFocused = false }
        }
    }

    var missingBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L("The saved displays don't match the ones connected now. Capture again, or send a missing display's windows to a connected display."),
                  systemImage: "display.trianglebadge.exclamationmark").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("Recapture Current Layout")) { editor.recapture(ask: true) }
                ForEach(editor.missingDisplays, id: \.key) { m in
                    Menu(Lf(L("Windows of %@ go to…"), m.name)) {
                        ForEach(tool.displays, id: \.key) { c in Button(c.name) { editor.useConnected(c, for: m.key) } }
                    }.fixedSize()
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.1)))
    }

    func setPicker(_ d: Workspace) -> some View {
        HStack {
            Picker(L("Display setup"), selection: $editor.setIndex) {
                ForEach(Array(d.sets.enumerated()), id: \.offset) { i, s in
                    Text(DisplaySetup.defaultName(s.displays) + ": " + DisplaySetup.summary(s.displays)
                         + (DisplaySetup.quality(saved: s.displays, current: tool.displays) >= .similar ? " " + L("(connected now)") : "")).tag(i)
                }
            }
            Button(L("Remove This Setup")) {
                let i = editor.setIndex
                editor.update { $0.sets.remove(at: i) }
                editor.setIndex = 0
            }
        }
    }
}

struct WorkspaceOptions: View {
    @ObservedObject var editor: WorkspacesEditorController
    @ObservedObject var tool: WorkspacesTool
    let workspace: Workspace
    let windowSet: WindowSet

    func bind<T>(_ kp: WritableKeyPath<Workspace, T>) -> Binding<T> {
        Binding(get: { workspace[keyPath: kp] }, set: { v in editor.update { $0[keyPath: kp] = v } })
    }

    var autoChoice: Binding<String> {
        Binding(get: {
            switch workspace.autoApply.kind { case .never: return "never"; case .matchingSetup: return "match"; case .displayCount: return "n\(workspace.autoApply.count)" }
        }, set: { v in
            editor.update { w in
                if v == "never" { w.autoApply = AutoApply() } else if v == "match" { w.autoApply = AutoApply(kind: .matchingSetup) }
                else { w.autoApply = AutoApply(kind: .displayCount, count: Int(v.dropFirst()) ?? 1) }
            }
        })
    }

    var body: some View {
        Card(L("When it launches"), symbol: "play.circle") {
            Toggle(L("Open apps that aren't open"), isOn: bind(\.launchApps))
                .disabled(workspace.matching.isAnyApp)
            Toggle(L("Move windows of apps that are already open (off: ask them for a new window)"), isOn: bind(\.moveExisting))
                .disabled(!workspace.launchApps || workspace.matching.isAnyApp)
            Picker(L("Other apps"), selection: bind(\.others)) { ForEach(OthersAction.allCases, id: \.self) { Text($0.title).tag($0) } }
            Toggle(L("Bring the windows to the front (off: placed behind the app you're using)"), isOn: bind(\.bringToFront))
            Picker(L("Which windows go where"), selection: Binding(get: { workspace.matching }, set: { v in
                editor.update { $0.matching = v; if v.isAnyApp { $0.launchApps = false } }
            })) { ForEach(SlotMode.allCases, id: \.self) { Text($0.title).tag($0) } }
            if workspace.matching.isAnyApp && windowSet.displays.count == 1 {
                Toggle(L("Use the display of the front window"), isOn: bind(\.onActiveDisplay))
            }
            Picker(L("Apply by itself"), selection: autoChoice) {
                Text(L("Never")).tag("never")
                ForEach(1...4, id: \.self) { n in Text(AutoApply(kind: .displayCount, count: n).title(nil)).tag("n\(n)") }
                Text(AutoApply(kind: .matchingSetup).title(nil)).tag("match")
            }
            Text(L("Applying by itself arranges the open windows; it doesn't open apps.")).font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Button(L("Make Launcher…")) { makeLauncher() }.disabled(editor.isNew)
                Button(L("Copy Link")) { if let u = tool.link(for: workspace) { System.copy(u.absoluteString) } }.disabled(editor.isNew)
                if windowSet.hasOverlaps {
                    Button(L("Keep Only Unobstructed Windows")) { editor.updateSet { $0 = $0.unobstructed() } }
                        .help(L("Drops windows that are mostly hidden behind others"))
                }
                Button(L("Make Custom Actions")) { extract() }
                    .help(L("Adds a folder of Move & Resize actions to Window Zones, one per window"))
            }
            if !workspace.launcherPath.isEmpty {
                let url = URL(fileURLWithPath: workspace.launcherPath)
                switch tool.launcherState(workspace.launcherPath) {
                case .present:
                    HStack {
                        Label(Lf(L("Launcher: %@"), url.lastPathComponent), systemImage: "link").font(.caption)
                        Button(L("Show in Finder")) { System.reveal(url) }.buttonStyle(.link).font(.caption)
                    }
                case .missing, .unknown:
                    Label(Lf(L("The launcher “%@” can't be checked right now; it is left as it is."), url.lastPathComponent), systemImage: "questionmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(L("A launcher is a small file that opens the workspace: keep it on the Desktop or drag it to the Dock. The link works in Shortcuts (Open URL) and scripts too. Save first."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    func makeLauncher() {
        let p = NSSavePanel()
        p.nameFieldStringValue = workspace.name + ".webloc"
        p.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        p.allowedContentTypes = [UTType(filenameExtension: "webloc") ?? .data]
        guard p.runModal() == .OK, let url = p.url else { return }
        tool.makeLauncher(workspace, at: url)
    }

    func extract() {
        guard let zones = tool.model.module("zones") as? ZonesTool else { return }
        let folder = LayoutActions.extractAll(windowSet, name: workspace.name)
        zones.update { $0.customActions.append(folder) }
        tool.report(Lf(L("Added %d actions to Window Zones › Custom actions."), folder.children.count))
    }
}

struct WorkspaceAppList: View {
    @ObservedObject var editor: WorkspacesEditorController
    @ObservedObject var tool: WorkspacesTool
    let windowSet: WindowSet

    var groups: [(String, [SavedWindow])] {
        var out: [(String, [SavedWindow])] = []
        for d in Displays.numbered(windowSet.displays) {
            let ws = windowSet.windows.filter { $0.displayKey == d.key && $0.state != .minimized }.sorted { $0.order < $1.order }
            if !ws.isEmpty { out.append((Lf(L("Screen %d: %@"), d.number, d.name), ws)) }
        }
        let unknown = windowSet.windows.filter { w in w.state != .minimized && windowSet.display(w.displayKey) == nil }
        if !unknown.isEmpty { out.append((L("Unknown display"), unknown)) }
        let mins = windowSet.windows.filter { $0.state == .minimized }
        if !mins.isEmpty { out.append((L("Minimised apps"), mins)) }
        return out
    }

    var body: some View {
        Card(L("Apps"), symbol: "app.badge") {
            ForEach(groups, id: \.0) { g in
                Text(g.0).font(.subheadline.bold()).padding(.top, 4)
                ForEach(g.1) { w in AppRowView(editor: editor, tool: tool, windowSet: windowSet, window: w) }
            }
            Button(L("Add App…")) { addApp() }
        }
    }

    func addApp() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.application]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        guard p.runModal() == .OK, let url = p.url else { return }
        editor.addApp(at: url)
    }
}

struct AppRowView: View {
    @ObservedObject var editor: WorkspacesEditorController
    @ObservedObject var tool: WorkspacesTool
    let windowSet: WindowSet
    let window: SavedWindow

    var isOpen: Bool { editor.expanded.contains(window.id) }
    var display: DisplayInfo? { windowSet.display(window.displayKey) }

    func bind<T>(_ kp: WritableKeyPath<SavedWindow, T>) -> Binding<T> {
        Binding(get: { window[keyPath: kp] }, set: { v in editor.updateWindow(window.id) { $0[keyPath: kp] = v } })
    }

    /// Left/Top relative to the window's display, width and height in points.
    func coord(_ which: Int) -> Binding<Int> {
        let o = display?.frame.origin ?? .zero
        return Binding(get: {
            let f = window.frame
            return [Int(f.minX - o.x), Int(f.minY - o.y), Int(f.width), Int(f.height)][which]
        }, set: { v in
            editor.updateWindow(window.id) { w in
                switch which {
                case 0: w.frame.origin.x = o.x + CGFloat(v)
                case 1: w.frame.origin.y = o.y + CGFloat(v)
                case 2: w.frame.size.width = CGFloat(v)
                default: w.frame.size.height = CGFloat(v)
                }
            }
        })
    }

    var summary: String {
        var parts: [String] = []
        if window.state != .normal { parts.append(window.state.title) }
        if !window.title.isEmpty { parts.append("“\(window.title)”") }
        if !window.arguments.isEmpty { parts.append(window.arguments) }
        if !window.openItem.isEmpty { parts.append(window.openItem) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { toggle() } label: { Image(systemName: isOpen ? "chevron.down" : "chevron.right") }
                    .buttonStyle(.borderless).disabled(!window.included).accessibilityLabel(isOpen ? L("Collapse") : L("Expand"))
                Image(nsImage: System.appIcon(bundleID: window.bundleID, path: window.appPath)).resizable().frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(window.name(numbered: windowSet.isNumbered(window)))
                    if !summary.isEmpty { Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    if !window.isAnyApp && System.appURL(bundleID: window.bundleID, path: window.appPath) == nil {
                        Label(L("The app can't be found."), systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer()
                Button(window.included ? L("Remove") : L("Add Back")) {
                    editor.updateWindow(window.id) { $0.included.toggle() }
                    editor.expanded.remove(window.id)
                }
            }
            .opacity(window.included ? 1 : 0.45)
            if isOpen && window.included { details }
        }
        .padding(.vertical, 4)
    }

    func toggle() { if isOpen { editor.expanded.remove(window.id) } else { editor.expanded.insert(window.id) } }

    var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L("Launch arguments"), text: bind(\.arguments)).textFieldStyle(.roundedBorder)
            TextField(L("Web address or file to open with it"), text: bind(\.openItem)).textFieldStyle(.roundedBorder)
            Text(L("Arguments reach an app only when it starts fresh; a web address or file is opened by the app either way."))
                .font(.caption).foregroundStyle(.secondary)
            Picker(L("Window"), selection: bind(\.state)) { ForEach(WindowState.allCases, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            if window.state == .normal {
                HStack {
                    NumberField(title: L("Left"), value: coord(0))
                    NumberField(title: L("Top"), value: coord(1))
                    NumberField(title: L("Width"), value: coord(2))
                    NumberField(title: L("Height"), value: coord(3))
                }
            }
            Picker(L("Display"), selection: Binding(get: { window.displayKey }, set: { v in editor.updateSet { $0.move(window.id, toDisplay: v) } })) {
                ForEach(Displays.numbered(windowSet.displays), id: \.key) { d in Text("\(d.number): \(d.name)").tag(d.key) }
            }.fixedSize()
        }
        .padding(.leading, 34)
    }
}

/// The saved displays to scale in their arrangement, each window as a rectangle with its app's icon (and number when
/// an app has several); minimised apps in a strip below; overlapping windows see-through.
struct LayoutPreview2: View {
    let windowSet: WindowSet
    var highlight: String?
    var showWindows = true

    var body: some View {
        GeometryReader { geo in
            let windows = windowSet.included.filter { $0.state != .minimized }
            let minimised = windowSet.included.filter { $0.state == .minimized }
            let strip: CGFloat = minimised.isEmpty ? 0 : 30
            let bounds = windowSet.displays.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            let avail = CGSize(width: geo.size.width, height: max(20, geo.size.height - strip))
            let scale = bounds.isNull ? 1 : min(avail.width / max(1, bounds.width), avail.height / max(1, bounds.height))
            let offX = (avail.width - bounds.width * scale) / 2, offY = (avail.height - bounds.height * scale) / 2
            let map = { (r: CGRect) -> CGRect in
                CGRect(x: (r.minX - bounds.minX) * scale + offX, y: (r.minY - bounds.minY) * scale + offY, width: r.width * scale, height: r.height * scale)
            }
            ZStack(alignment: .topLeading) {
                ForEach(windowSet.displays, id: \.key) { d in
                    let r = map(d.frame)
                    ZStack(alignment: .top) {
                        RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06))
                        RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.35))
                        if DisplaySetup.isMain(d) { Rectangle().fill(Color.primary.opacity(0.25)).frame(height: max(2, 25 * scale)) }
                        Text(d.name).font(.caption2).foregroundStyle(.secondary).padding(.top, max(2, 25 * scale) + 2)
                    }
                    .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
                }
                if showWindows {
                    ForEach(windows.sorted { $0.order > $1.order }) { w in
                        let r = map(w.frame)
                        ZStack {
                            RoundedRectangle(cornerRadius: 3).fill(Color.accentColor.opacity(highlight == w.id ? 0.55 : 0.28))
                            RoundedRectangle(cornerRadius: 3).strokeBorder(Color.accentColor.opacity(0.9))
                            VStack(spacing: 2) {
                                Image(nsImage: System.appIcon(bundleID: w.bundleID, path: w.appPath)).resizable()
                                    .frame(width: min(28, max(10, r.height * 0.4)), height: min(28, max(10, r.height * 0.4)))
                                if r.height > 40 && windowSet.isNumbered(w) { Text("\(w.number)").font(.caption2.bold()) }
                                if r.height > 56 && w.isAnyApp { Text(w.name(numbered: true)).font(.caption2) }
                            }
                        }
                        .frame(width: max(4, r.width), height: max(4, r.height)).offset(x: r.minX, y: r.minY)
                        .opacity(windowSet.hasOverlaps ? 0.85 : 1)
                    }
                }
                if !minimised.isEmpty {
                    HStack(spacing: 6) {
                        Text(L("Minimised:")).font(.caption).foregroundStyle(.secondary)
                        AppIcons(apps: minimised, size: 18)
                    }
                    .offset(x: 0, y: avail.height + 6)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Lf(L("Preview of %d windows on %d displays"), windowSet.included.count, windowSet.displays.count))
    }
}
