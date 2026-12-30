import AppKit
import Combine
import SwiftUI
import ToolboxCore

// MARK: Quick access popover (fixed 400×516; the list scrolls)

/// A click target laid over a control in quick access. The popover of a menu bar app often isn't the key window, and
/// SwiftUI's controls then ignore the click. Quick access's event monitor finds the target under a click
/// (`target(in:at:)`) and runs its action itself; the control under it still serves the keyboard and VoiceOver.
struct FirstClickArea: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> CatcherView { let v = CatcherView(); v.action = action; return v }
    func updateNSView(_ v: CatcherView, context: Context) { v.action = action }

    final class CatcherView: NSView {
        var action: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {}
        override func mouseUp(with event: NSEvent) {}
    }

    /// The visible target under a point in window coordinates, searching the view tree from `root`.
    static func target(in root: NSView?, at point: NSPoint) -> CatcherView? {
        guard let root, !root.isHidden else { return nil }
        if let c = root as? CatcherView {
            // Its frame in the window, cut to any scroll view it sits in (rows scrolled out of sight don't count).
            var visible = c.convert(c.bounds, to: nil)
            var up = c.superview
            while let v = up { if v is NSClipView { visible = visible.intersection(v.convert(v.bounds, to: nil)) }; up = v.superview }
            return !visible.isEmpty && visible.contains(point) ? c : nil
        }
        for v in root.subviews.reversed() { if let c = target(in: v, at: point) { return c } }
        return nil
    }
}

extension View {
    func firstClick(_ action: @escaping () -> Void) -> some View { overlay(FirstClickArea(action: action)) }
}

struct QuickAccessView: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    let close: () -> Void
    @State private var showAll = false
    @Environment(\.textScale) var scale

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "wrench.and.screwdriver")
                Text(AppInfo.name).font(.headline)
                Spacer()
                if model.settings.paused {
                    Button(L("Resume")) { model.settings.paused = false }.controlSize(.small)
                }
            }.padding(12)
            if let r = model.update.available {
                Button { controller.openSettings("general"); close() } label: {
                    Label(Lf(L("Version %@ is available"), r.version.description), systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain).padding(8).background(Color.accentColor.opacity(0.15))
                .firstClick { controller.openSettings("general"); close() }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if showAll {
                        ForEach(ToolCatalog.all) { t in ToolRow(model: model, tool: t) { controller.openSettings(t.id); close() } }
                    } else {
                        let items = ToolStates.quickAccessItems(model.settings, managed: model.managed)
                        if items.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "square.grid.2x2").font(.largeTitle).foregroundStyle(.secondary)
                                Text(L("No tools are on yet.")).font(.headline)
                                Text(L("Switch tools on in Settings › Home, or press More to see them all.")).multilineTextAlignment(.center).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity).padding(.top, 60)
                        }
                        ForEach(items) { t in
                            let cmd = model.module(t.id)?.commands.first
                            Button { controller.openFromQuickAccess(t.id) } label: {
                                HStack {
                                    Image(systemName: t.symbol).font(.system(size: 18 * scale)).frame(width: 30)
                                    VStack(alignment: .leading) {
                                        Text(t.name).font(.system(size: 13 * scale, weight: .semibold))
                                        Text(t.summary).font(.system(size: 11 * scale)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    if let sc = cmd?.current(in: model.settings) { Text(sc.display).font(.caption.monospaced()).foregroundStyle(.secondary) }
                                }
                                .padding(8).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .firstClick { controller.openFromQuickAccess(t.id) }
                        }
                    }
                }.padding(10)
            }
            Divider()
            HStack {
                Button(L("Settings")) { controller.openSettings(); close() }.firstClick { controller.openSettings(); close() }
                Button(L("Help")) { controller.openHelp(); close() }.firstClick { controller.openHelp(); close() }
                Button(L("Report a bug")) { controller.reportBug(); close() }.firstClick { controller.reportBug(); close() }
                Spacer()
                Button(showAll ? L("Less") : L("More")) { showAll.toggle() }.firstClick { showAll.toggle() }
            }
            .buttonStyle(.borderless).padding(10)
        }
        .frame(width: 400, height: 516)
    }
}

// MARK: Welcome, setup and intro pages (1100×700, min 480×480; sidebar 296, compact when narrow)

struct WelcomeView: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @State var page: String
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 760
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            item("start", L("Getting started"), "sparkles", compact)
                            item("setup", L("Set up"), "checklist", compact)
                            if !compact { Text(L("Tools")).font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 10).padding(.horizontal, 8) }
                            ForEach(ToolCatalog.all) { t in item(t.id, t.name, t.symbol, compact) }
                        }.padding(6)
                    }
                    Divider()
                    Button { controller.openWhatsNew() } label: { Label(compact ? "" : L("What's new"), systemImage: "sparkles") }
                        .buttonStyle(.plain).padding(10).help(L("What's new"))
                }
                .frame(width: compact ? 56 : 296)
                .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
                Divider()
                ScrollView {
                    content.frame(maxWidth: 760, alignment: .topLeading).padding(28).frame(maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: 480, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    func item(_ id: String, _ title: String, _ symbol: String, _ compact: Bool) -> some View {
        Button { page = id } label: {
            HStack { Image(systemName: symbol).frame(width: 20); if !compact { Text(title); Spacer() } }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(page == id ? Color.accentColor.opacity(0.2) : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title)
    }

    @ViewBuilder var content: some View {
        if page == "start" { start } else if page == "setup" { SetupSteps(model: model, controller: controller) { page = "start" } }
        else if let t = ToolCatalog.tool(page) { intro(t) }
    }

    var start: some View {
        VStack(alignment: .leading, spacing: 18) {
            Hero(reduceMotion: reduceMotion).frame(height: 220)
            Text(Lf(L("Welcome to %@"), AppInfo.name)).font(.largeTitle.bold())
            Text(L("A set of everyday tools in one app: window zones and workspaces, file tools and previews, instant file search, disk space and cleaning, system diagnostics, network tools, keep awake and presenter extras."))
                .font(.title3).fixedSize(horizontal: false, vertical: true)
            Label(L("It lives in the menu bar, at the top right of the screen: look for the wrench and screwdriver. Click it for quick access, or ⌥-click it for the menu."),
                  systemImage: "menubar.arrow.up.rectangle").fixedSize(horizontal: false, vertical: true)
            Label(L("No data leaves your Mac."), systemImage: "hand.raised")
            HStack {
                Button(L("Set Up")) { page = "setup" }.keyboardShortcut(.defaultAction).controlSize(.large)
                Button(L("Help")) { controller.openHelp("start") }.buttonStyle(.link)
            }
        }
    }

    func intro(_ t: ToolDescriptor) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(t.name, systemImage: t.symbol).font(.largeTitle.bold())
            Text(t.intro).font(.title3).fixedSize(horizontal: false, vertical: true)
            let cmds = model.module(t.id)?.commands ?? []
            if !cmds.isEmpty {
                Text(L("How to use it")).font(.headline)
                ForEach(cmds) { c in
                    HStack { Text(c.title); Spacer(); Text(c.current(in: model.settings)?.display ?? c.activationHint ?? L("No shortcut")).font(.body.monospaced()) }
                }
            }
            if !t.tips.isEmpty {
                Text(L("Tips")).font(.headline)
                ForEach(t.tips, id: \.self) { Text("• " + $0) }
            }
            if !t.isBuilt { Label(L("This tool arrives in a later version."), systemImage: "hammer").foregroundStyle(.secondary) }
            HStack {
                Button(L("Open Settings")) { controller.openSettings(t.id) }
                Button(L("Learn more")) { controller.openHelp(t.id) }.buttonStyle(.link)
            }
        }
    }
}

/// The overview picture: tool symbols drifting gently (a still picture with Reduce Motion).
struct Hero: View {
    let reduceMotion: Bool
    @State private var phase = false
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18).fill(LinearGradient(colors: [Color(red: 0.16, green: 0.42, blue: 0.86), Color(red: 0.36, green: 0.22, blue: 0.78)],
                                                                    startPoint: .topLeading, endPoint: .bottomTrailing))
            let symbols = ToolCatalog.all.map(\.symbol)
            ForEach(Array(symbols.enumerated()), id: \.offset) { i, s in
                let angle = Double(i) / Double(symbols.count) * 2 * .pi
                Image(systemName: s).font(.system(size: 22)).foregroundStyle(.white.opacity(0.85))
                    .offset(x: cos(angle) * (phase ? 150 : 140), y: sin(angle) * (phase ? 70 : 62))
            }
            Image(systemName: "wrench.and.screwdriver.fill").font(.system(size: 54)).foregroundStyle(.white)
        }
        .onAppear {
            guard !reduceMotion, !System.selfTest else { return }
            // A few slow drifts, then still: an endless animation keeps redrawing (and costs power) while the window is open.
            withAnimation(.easeInOut(duration: 2.4).repeatCount(5, autoreverses: true)) { phase = true }
        }
    }
}

struct SetupSteps: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    let done: () -> Void
    @State private var preset: SetupPreset = .recommended
    @State private var step = 0
    @State private var login = System.loginItemStatus == .on

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(Lf(L("Step %d of 4"), step + 1)).font(.caption).foregroundStyle(.secondary)
                // The same reading of the permissions as General shows, fresh when the list appears and after System
                // Settings.
                .onChange(of: step) { if step == 3 { model.refreshPermissions() } }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshPermissions() }
            switch step {
            case 0:
                Text(L("Which tools do you want?")).font(.title.bold())
                ForEach(SetupPreset.allCases, id: \.self) { p in
                    Button { preset = p } label: {
                        HStack(alignment: .top) {
                            Image(systemName: preset == p ? "largecircle.fill.circle" : "circle")
                            VStack(alignment: .leading) { Text(p.title).bold(); Text(p.summary).foregroundStyle(.secondary) }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Text(L("Tools that aren't built yet switch on by themselves when they arrive, if they're in your choice.")).font(.caption).foregroundStyle(.secondary)
            case 1:
                Text(L("Open at login?")).font(.title.bold())
                Toggle(L("Open when I log in, so the tools are always there"), isOn: $login)
            case 2:
                Text(L("Check for updates?")).font(.title.bold())
                Picker(L("Check"), selection: $model.settings.updateSchedule) {
                    ForEach(UpdateSchedule.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.radioGroup)
                Text(L("Only the list of releases is fetched from GitHub. Nothing is installed without asking.")).font(.caption).foregroundStyle(.secondary)
            default:
                Text(L("Permissions")).font(.title.bold())
                let perms = preset.permissions()
                if perms.isEmpty { Text(L("The tools you chose need no special permission.")) }
                ForEach(perms, id: \.self) { p in
                    PermissionRow(model: model, controller: controller, permission: p, detail: p.why)
                }
                Text(L("You can do this later in Settings › General › Permissions.")).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if step > 0 { Button(L("Back")) { step -= 1 } }
                Spacer()
                Button(step == 3 ? L("Done") : L("Continue")) { next() }.keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { model.refreshPermissions() }
    }

    func next() {
        if step == 0 { preset.apply(to: &model.settings, managed: model.managed) }
        if step == 1 { try? System.setLoginItem(login) }
        if step == 3 {
            done()
            controller.windows.close("welcome")
            controller.openSettings()
        } else { step += 1 }
    }
}

// MARK: What's new (1100×700; versions and notes scroll separately)

struct WhatsNewView: View {
    let controller: AppController
    @State private var releases: [Release] = []
    @State private var selected: String?
    @State private var failed = false
    @State private var loading = true

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $selected) {
                let finals = releases.filter { !$0.isPrerelease }, pre = releases.filter(\.isPrerelease)
                Section(L("Versions")) { ForEach(finals) { row($0) } }
                if !pre.isEmpty { Section(L("Pre-releases")) { ForEach(pre) { row($0) } } }
            }
            .frame(width: 260)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if loading { ProgressView(L("Loading release notes…")) }
                    if failed {
                        Label(L("Couldn't load the release notes."), systemImage: "wifi.exclamationmark").font(.headline)
                        Button(L("Retry")) { Task { await load() } }
                    }
                    if let r = releases.first(where: { $0.id == selected }) ?? releases.first {
                        Text(r.name).font(.largeTitle.bold())
                        if let d = r.publishedAt { Text(Formatting.relative(d)).foregroundStyle(.secondary) }
                        Text(r.notes).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        if let p = r.pageURL { Button(L("View on GitHub")) { System.open(p) } }
                    }
                }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 480, minHeight: 480)
        .task { await load() }
    }

    func row(_ r: Release) -> some View {
        VStack(alignment: .leading) {
            Text(r.version.description).bold()
            if let d = r.publishedAt { Text(d, style: .date).font(.caption).foregroundStyle(.secondary) }
        }.tag(r.id)
    }

    @MainActor func load() async {
        loading = true
        failed = false
        do {
            releases = try await controller.updater.releaseNotes()
        } catch {
            failed = true
            releases = BundledReleaseNotes.all
        }
        selected = selected ?? releases.first?.id
        loading = false
    }
}

// MARK: Shortcut conflicts (900×1000, min 480×600; the groups scroll)

struct ConflictsView: View {
    @ObservedObject var model: AppModel
    let controller: AppController

    var body: some View {
        let groups = model.conflicts
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("Shortcut conflicts")).font(.title.bold())
                Text(ShortcutConflicts.countText(groups.count)).foregroundStyle(.secondary)
                if groups.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.seal").font(.system(size: 40)).foregroundStyle(.green)
                        Text(L("All shortcuts work.")).font(.title3)
                    }.frame(maxWidth: .infinity).padding(.top, 40)
                }
                ForEach(groups) { g in
                    Card(g.shortcut.display) {
                        ForEach(g.reserved, id: \.self) { r in
                            HStack {
                                Label(Lf(L("%@ uses it for %@"), r.owner, r.title), systemImage: "apple.logo")
                                Spacer()
                                if r.owner == "macOS" { Button(L("Keyboard Shortcuts settings…")) { System.open(.keyboardShortcuts) } }
                            }
                        }
                        ForEach(g.commands) { c in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(c.title)
                                    Text(c.owner == "app" ? AppInfo.name : ToolCatalog.tool(c.owner)?.name ?? c.owner).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                ShortcutField(model: model, command: c)
                                Button(L("Ignore")) { model.settings.ignoredConflicts.append("\(g.shortcut.keysID)|\(c.id)") }
                            }
                        }
                    }
                }
                if !model.settings.ignoredConflicts.isEmpty {
                    Button(Lf(L("Show %d ignored again"), model.settings.ignoredConflicts.count)) { model.settings.ignoredConflicts = [] }.buttonStyle(.link)
                }
            }.padding(24)
        }
        .frame(minWidth: 480, minHeight: 600)
    }
}

// MARK: Bug report (fixed 480×270) and crash report

struct BugReportView: View {
    @ObservedObject var reports: Reports
    let controller: AppController
    @State private var dots = 0
    let timer = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L("Bug report"), systemImage: "ladybug").font(.title2.bold())
            switch reports.phase {
            case .idle:
                Text(L("Makes a zip of the app's logs and settings on your Desktop. It holds no personal files; look inside before you send it."))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                HStack { Spacer(); Button(L("Close")) { controller.windows.close("bug-report") }; Button(L("Create Bug Report")) { reports.create() }.keyboardShortcut(.defaultAction) }
            case .collecting:
                Text(L("Collecting") + String(repeating: ".", count: dots % 4) + " " + L("(up to a minute)"))
                    .onReceive(timer) { _ in dots += 1 }
                ProgressView().progressViewStyle(.linear)
                Spacer()
            case .done(let url):
                Text(L("The bug report is ready:"))
                Text(url.path.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")).font(.callout.monospaced()).textSelection(.enabled)
                Spacer()
                HStack {
                    Button(L("Reveal in Finder")) { System.reveal(url) }
                    if !AppInfo.repoURL.isEmpty { Button(L("Report on GitHub")) { controller.reportBug() } }
                    Spacer()
                    Button(L("Close")) { reports.phase = .idle; controller.windows.close("bug-report") }
                }
            case .failed(let m):
                Label(m, systemImage: "xmark.octagon").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                Spacer()
                HStack { Spacer(); Button(L("Close")) { reports.phase = .idle; controller.windows.close("bug-report") }; Button(L("Try Again")) { reports.create() } }
            }
        }
        .padding(20)
        .frame(width: 480, height: 270)
    }
}

struct CrashReportView: View {
    @ObservedObject var reports: Reports
    @ObservedObject var model: AppModel
    let controller: AppController
    @State private var comment = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(Lf(L("%@ quit unexpectedly last time"), AppInfo.name), systemImage: "exclamationmark.triangle").font(.title2.bold())
            Text(L("You can report it on GitHub. Nothing is sent by the app: the issue page opens in your browser and the crash log goes on the clipboard for you to paste."))
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(reports.crashLog?.text ?? "").font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
            Text(L("What were you doing when it happened? (optional)")).font(.caption)
            TextEditor(text: $comment).frame(height: 60).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.15)))
            HStack {
                Button(L("Don't Ask Again")) { model.hide("crash-report"); controller.windows.close("crash") }
                Spacer()
                Button(L("Close")) { controller.windows.close("crash") }
                Button(L("Report on GitHub")) { reports.reportCrash(comment: comment); controller.windows.close("crash") }
                    .keyboardShortcut(.defaultAction).disabled(AppInfo.repoURL.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 480, minHeight: 420)
    }
}

// MARK: Log window

struct LogsView: View {
    @ObservedObject var model: AppModel
    @State private var sessions: [(title: String, text: String)] = []
    @State private var selected = 0

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding(get: { selected }, set: { selected = $0 ?? 0 })) {
                ForEach(Array(sessions.enumerated()), id: \.offset) { i, s in Text(s.title).font(.caption).tag(i) }
            }.frame(width: 240)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    Text(sessions.indices.contains(selected) ? sessions[selected].text : L("The log is empty."))
                        .font(.system(size: 11 * model.settings.textScale, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                }
                Divider()
                HStack {
                    Button(L("Save…")) { save() }
                    Button(L("Clear")) { model.log.clear(); reload() }
                    Button(L("Reveal in Finder")) { System.reveal(model.log.current) }
                    Spacer()
                    Button(L("Refresh")) { reload() }
                }.padding(10)
            }
        }
        .frame(minWidth: 520, minHeight: 360)
        .onAppear(perform: reload)
    }

    func reload() { sessions = model.log.sessions(); selected = 0 }

    func save() {
        if System.selfTest { return System.record("panel save log") }
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(AppInfo.name) log.txt"
        if p.runModal() == .OK, let u = p.url {
            try? System.write(Data(sessions.map { $0.title + "\n" + $0.text }.joined(separator: "\n\n").utf8), to: u)
        }
    }
}

// MARK: Help (searchable, text size)

struct HelpView: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @State var initial: String
    @State private var query = ""

    var body: some View {
        let topics = HelpTopics.all(appName: AppInfo.name, cliName: AppInfo.cliName, scheme: AppInfo.scheme)
        let shown = topics.filter { $0.matches(query) }
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                TextField(L("Search help"), text: $query).textFieldStyle(.roundedBorder).padding(8)
                List(selection: Binding(get: { initial }, set: { initial = $0 ?? initial })) {
                    ForEach(shown) { t in Label(t.title, systemImage: t.symbol).tag(t.id) }
                }
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    if let home = AppInfo.homeURL { Button(L("Website")) { System.open(home) }.buttonStyle(.link) }
                    Button(L("Report a bug")) { controller.reportBug() }.buttonStyle(.link)
                    if !AppInfo.repoURL.isEmpty { Button(L("Request a feature")) { controller.requestFeature() }.buttonStyle(.link) }
                    Button(L("Release notes")) { controller.openWhatsNew() }.buttonStyle(.link)
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(width: 240)
            Divider()
            ScrollView {
                if let t = topics.first(where: { $0.id == initial }) {
                    VStack(alignment: .leading, spacing: 12) {
                        Label(t.title, systemImage: t.symbol).font(.system(size: 24 * model.settings.textScale, weight: .bold))
                        Text(t.body).font(.system(size: 13 * model.settings.textScale)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if ToolCatalog.tool(t.id) != nil { Button(L("Open its settings")) { controller.openSettings(t.id) } }
                    }.padding(24).frame(maxWidth: 720, alignment: .leading)
                }
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    Button { model.settings.textScale = max(0.8, model.settings.textScale - 0.1) } label: { Image(systemName: "textformat.size.smaller") }
                        .keyboardShortcut("-", modifiers: .command)
                    Button { model.settings.textScale = min(1.6, model.settings.textScale + 0.1) } label: { Image(systemName: "textformat.size.larger") }
                        .keyboardShortcut("=", modifiers: .command)
                }.buttonStyle(.borderless).padding(8)
            }
        }
        .frame(minWidth: 480, minHeight: 400)
    }
}

// MARK: About (fixed)

struct AboutView: View {
    let controller: AppController
    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().frame(width: 96, height: 96)
            Text(AppInfo.name).font(.title.bold())
            Text(Lf(L("Version %@"), AppInfo.version)).foregroundStyle(.secondary)
            Text(AppInfo.copyright).font(.caption)
            Divider().padding(.horizontal, 40)
            Text(L("Credits")).font(.headline)
            Text(L("Made by Grabwell Utilities. Built only with Apple's frameworks: no third-party code is included, so there are no other licences to list."))
                .multilineTextAlignment(.center).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                if let home = AppInfo.homeURL { Button(L("Website")) { System.open(home) } }
                if let repo = URL(string: AppInfo.repoURL), !AppInfo.repoURL.isEmpty { Button(L("Source code")) { System.open(repo) } }
            }
            Text(L("Free, with no data collection.")).font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 420, height: 400)
    }
}

// MARK: Full Disk Access guide

struct FullDiskAccessGuide: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @State private var bounce = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(L("Full Disk Access"), systemImage: "externaldrive.badge.checkmark").font(.title.bold())
                Text(L("File search, disk space and cleaning tools see every folder with it, and find more. They read names and sizes only, never what is inside your files. Without it, macOS asks separately for Desktop, Documents, Mail and others, and some folders stay hidden."))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Image(systemName: model.status(.fullDiskAccess).symbol)
                    Text(model.status(.fullDiskAccess) == .granted ? L("Granted.") : L("Not granted yet."))
                }.font(.headline)
                Text(L("1. Open Privacy & Security › Full Disk Access.")).bold()
                Button(L("Open Full Disk Access")) { System.open(.fullDiskAccess) }
                Text(L("2. Drag this icon into the list (or press + and pick the app).")).bold()
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().frame(width: 64, height: 64)
                        .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
                        .help(L("Drag me into the Full Disk Access list"))
                    Image(systemName: "arrow.right").font(.title).offset(x: bounce ? 8 : 0)
                    Image(systemName: "list.bullet.rectangle").font(.system(size: 40)).foregroundStyle(.secondary)
                }
                .onAppear { if !System.selfTest { withAnimation(.easeInOut(duration: 0.8).repeatCount(7)) { bounce = true } } }
                Text(L("3. Relaunch so the tools see the new access.")).bold()
                HStack { Button(L("Relaunch")) { System.relaunch() }; Button(L("Check Again")) { model.refreshPermissions(userAsked: true) } }
                Divider()
                Text(L("Skip for now")).font(.headline)
                Text(L("Pick the folders the tools may read instead. They see only those.")).font(.callout).foregroundStyle(.secondary)
                ForEach(model.settings.grantedFolders, id: \.self) { f in
                    HStack {
                        Image(systemName: "folder")
                        Text(f.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button(L("Remove")) { model.settings.grantedFolders.removeAll { $0 == f } }
                    }
                }
                Button(L("Choose Folders…")) { chooseFolders() }
            }
            .padding(24)
        }
        .frame(minWidth: 480, minHeight: 480)
        .onAppear { model.refreshPermissions() }
    }

    func chooseFolders() {
        if System.selfTest { return System.record("panel folders") }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        p.prompt = L("Allow")
        if p.runModal() == .OK {
            for u in p.urls where !model.settings.grantedFolders.contains(u.path) { model.settings.grantedFolders.append(u.path) }
        }
    }
}
