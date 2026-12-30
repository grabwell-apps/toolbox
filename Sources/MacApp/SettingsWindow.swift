import AppKit
import SwiftUI
import ToolboxCore

// MARK: Shared pieces

private struct TextScaleKey: EnvironmentKey { static let defaultValue: Double = 1 }
extension EnvironmentValues {
    /// Text size in lists and tool windows (View › Bigger / Smaller).
    var textScale: Double {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}

/// Which Settings page is showing, the search box, and the setting to scroll to and highlight.
final class SettingsNavigation: ObservableObject {
    @Published var page = "home"
    @Published var highlight: String?
    @Published var query = ""
    @Published var suggestions: [SettingEntry] = []
    private var searchTask: Task<Void, Never>?

    func open(_ page: String, highlight: String? = nil) {
        let p = page.lowercased()
        self.page = ToolCatalog.find(p)?.id ?? (["home", "general", "keyboard", "all-settings", "settings-search"].contains(p) ? p : "home")
        self.highlight = highlight
        if highlight != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                if self?.highlight == highlight { self?.highlight = nil }
            }
        }
    }

    /// Suggestions appear 0.5 s after the last key.
    func queryChanged(entries: @escaping () -> [SettingEntry]) {
        searchTask?.cancel()
        let q = query
        if q.trimmingCharacters(in: .whitespaces).isEmpty { suggestions = []; return }
        searchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(SettingsSearch.delay * 1e9))
            guard !Task.isCancelled, let self, self.query == q else { return }
            self.suggestions = SettingsSearch.search(q, in: entries(), limit: SettingsSearch.suggestionCount)
        }
    }
}

extension View {
    /// Greys every control of a card whose switch (a tool part) is off, the same way on every page.
    func greyed(_ off: Bool) -> some View { disabled(off).opacity(off ? 0.5 : 1) }
}

/// Lines typed one per line (apps or window titles), saved as you type.
struct TypedLinesField: View {
    let title: String
    let hint: String
    @Binding var text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.bold())
            TextEditor(text: $text)
                .font(.system(.callout, design: .monospaced))
                .frame(minHeight: 48, maxHeight: 90)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.15)))
                .accessibilityLabel(title)
            Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct Card<Content: View>: View {
    var title: String?
    var symbol: String?
    @ViewBuilder var content: Content
    init(_ title: String? = nil, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title; self.symbol = symbol; self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                if let symbol { Label(title, systemImage: symbol).font(.headline) } else { Text(title).font(.headline) }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// Marks a setting so search can scroll to it and highlight it.
struct SettingAnchor: ViewModifier {
    let id: String
    @EnvironmentObject var nav: SettingsNavigation
    func body(content: Content) -> some View {
        content
            .id(id)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(nav.highlight == id ? 0.18 : 0)).padding(-4))
            .animation(.easeInOut(duration: 0.3), value: nav.highlight)
    }
}

extension View {
    func anchor(_ id: String) -> some View { modifier(SettingAnchor(id: id)) }
}

struct Badge: View {
    let text: String
    var color: Color = .accentColor
    var body: some View {
        Text(text).font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.18))).foregroundStyle(color)
    }
}

// MARK: Window content

struct SettingsRoot: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @ObservedObject var nav: SettingsNavigation

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 760
            HStack(spacing: 0) {
                SettingsSidebar(model: model, controller: controller, nav: nav, compact: compact)
                    .frame(width: compact ? 56 : 240)
                Divider()
                VStack(spacing: 0) {
                    if compact { SearchBox(model: model, controller: controller, nav: nav).padding(10); Divider() }
                    SettingsPageHost(model: model, controller: controller, nav: nav, width: geo.size.width - (compact ? 56 : 240))
                }
            }
        }
        .environmentObject(nav)
        .environment(\.textScale, model.settings.textScale)
        .frame(minWidth: 480, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(SearchShortcut(nav: nav))
    }
}

/// ⌘F puts the cursor in the search box.
private struct SearchShortcut: View {
    @ObservedObject var nav: SettingsNavigation
    var body: some View {
        Button("") { NotificationCenter.default.post(name: .focusSettingsSearch, object: nil) }
            .keyboardShortcut("f", modifiers: .command).opacity(0).frame(width: 0, height: 0)
    }
}

extension Notification.Name { static let focusSettingsSearch = Notification.Name("toolbox.focusSearch") }

struct SearchBox: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @ObservedObject var nav: SettingsNavigation
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(L("Search settings"), text: $nav.query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { if !nav.query.isEmpty { nav.open("settings-search") } }
                .onChange(of: nav.query) { nav.queryChanged { SettingsIndex.entries(model: model) } }
                .onReceive(NotificationCenter.default.publisher(for: .focusSettingsSearch)) { _ in focused = true }
            if !nav.suggestions.isEmpty && !nav.query.isEmpty && nav.page != "settings-search" {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(nav.suggestions) { e in
                        Button { nav.open(e.page, highlight: e.id); nav.query = "" } label: {
                            HStack(spacing: 6) {
                                Image(systemName: e.symbol).frame(width: 16)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(e.title).lineLimit(1)
                                    Text(e.pageTitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).padding(.vertical, 2)
                    }
                    Divider()
                    Button(L("Show all results")) { nav.open("settings-search") }.buttonStyle(.link)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)).shadow(radius: 2))
            }
        }
    }
}

struct SettingsSidebar: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @ObservedObject var nav: SettingsNavigation
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !compact { SearchBox(model: model, controller: controller, nav: nav).padding(10) }
            // The pages and the Welcome / Quit links scroll together, so a short window never hides a tool behind them;
            // in a tall window the links sit at the bottom.
            GeometryReader { geo in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        pages
                        Spacer(minLength: 0)
                        Divider()
                        links
                    }
                    .frame(minHeight: geo.size.height, alignment: .top)
                }
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }

    var pages: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("home", L("Home"), "house")
            row("general", L("General"), "gearshape", badge: model.update.available != nil)
            row("keyboard", L("Keyboard"), "keyboard")
            if model.settings.showAdvanced { row("all-settings", L("All settings"), "list.bullet.rectangle") }
            ForEach(ToolGroup.allCases, id: \.self) { g in
                if compact { Divider().padding(.vertical, 4) } else {
                    Label(g.title, systemImage: g.symbol).font(.caption.bold()).foregroundStyle(.secondary)
                        .padding(.top, 10).padding(.horizontal, 8)
                }
                ForEach(ToolCatalog.tools(in: g)) { t in
                    row(t.id, t.name, t.symbol, dim: !model.isActive(t), new: model.isNew(t))
                }
            }
        }
        .padding(.horizontal, 6).padding(.bottom, 8)
    }

    var links: some View {
        VStack(alignment: .leading, spacing: 2) {
            footer(L("Welcome"), "hand.wave") { controller.openWelcome() }
            footer(L("What's new"), "sparkles") { controller.openWhatsNew() }
            footer(L("Give feedback"), "bubble.left") { controller.reportBug() }
            footer(L("Quit"), "power") { controller.quitAsking() }
        }
        .padding(6)
    }

    private func row(_ page: String, _ title: String, _ symbol: String, dim: Bool = false, badge: Bool = false, new: Bool = false) -> some View {
        Button {
            nav.open(page)
            model.markSeen(page)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 20)
                if !compact {
                    Text(title).lineLimit(1).opacity(dim ? 0.6 : 1)
                    Spacer(minLength: 0)
                    if new { Badge(text: L("NEW")) }
                }
                if badge { Circle().fill(Color.accentColor).frame(width: 7, height: 7) }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(nav.page == page ? Color.accentColor.opacity(0.2) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func footer(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 20)
                if !compact { Text(title); Spacer(minLength: 0) }
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).help(title).accessibilityLabel(title)
    }
}

struct SettingsPageHost: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @ObservedObject var nav: SettingsNavigation
    let width: CGFloat

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                page
                    .frame(maxWidth: 1000, alignment: .topLeading)
                    .padding(24)
                    .frame(maxWidth: .infinity)
                    .id("top-\(nav.page)")
            }
            .onChange(of: nav.highlight) {
                if let h = nav.highlight { withAnimation { proxy.scrollTo(h, anchor: .center) } }
            }
            .onChange(of: nav.page) { proxy.scrollTo("top-\(nav.page)", anchor: .top) }
        }
    }

    @ViewBuilder var page: some View {
        switch nav.page {
        case "home": HomePage(model: model, controller: controller, wide: width >= 840)
        case "general": GeneralPage(model: model, controller: controller, backups: controller.backups, wide: width >= 700)
        case "keyboard": KeyboardPage(model: model, controller: controller)
        case "all-settings": AllSettingsPage(model: model)
        case "settings-search": SearchResultsPage(model: model, nav: nav)
        default:
            if let t = ToolCatalog.tool(nav.page) { ToolPage(model: model, controller: controller, tool: t, wide: width >= 700) }
        }
    }
}

// MARK: Home

struct HomePage: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    let wide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if model.settings.paused {
                Card {
                    HStack {
                        Label(L("All tools are paused."), systemImage: "pause.circle.fill").foregroundStyle(.orange)
                        Spacer()
                        Button(L("Resume")) { model.settings.paused = false }
                    }
                }
            }
            if wide {
                HStack(alignment: .top, spacing: 16) {
                    VStack(spacing: 16) { quickActions; shortcuts; activity }.frame(minWidth: 300, maxWidth: .infinity)
                    tools.frame(minWidth: 400, maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 16) { tools; quickActions; shortcuts; activity }
            }
        }
    }

    /// The tools in the order the Sort menu asks for.
    static func toolList(_ model: AppModel) -> [ToolDescriptor] {
        ToolStates.sorted(ToolCatalog.all, by: model.settings.toolSort, in: model.settings, managed: model.managed)
    }

    /// A line under every row but the last one shown (the last in the sorted list, not in the catalogue).
    static func dividerAfter(_ id: String, in list: [ToolDescriptor]) -> Bool { list.last?.id != id }

    var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage()).resizable().frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(AppInfo.name).font(.title.bold())
                Text(L("Everyday tools for your Mac: windows, files, disk, system and network, in one menu bar app."))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Text(Lf(L("Version %@"), AppInfo.version)).font(.caption).foregroundStyle(.secondary)
                    Button(L("What's new")) { controller.openWhatsNew() }.buttonStyle(.link).font(.caption)
                    Button(controller.updater.statusText) { controller.openSettings("general"); controller.nav.open("general", highlight: "general.updates") }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
        .anchor("home.header")
    }

    var tools: some View {
        Card(L("Tools"), symbol: "square.grid.2x2") {
            HStack {
                Text(L("Switch tools on or off. Changes apply at once.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker(L("Sort"), selection: $model.settings.toolSort) {
                    ForEach(ToolSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden().fixedSize()
            }
            let list = HomePage.toolList(model)
            ForEach(list) { t in
                ToolRow(model: model, tool: t) { controller.openSettings(t.id) }
                if HomePage.dividerAfter(t.id, in: list) { Divider() }
            }
        }
        .anchor("home.tools")
    }

    var quickActions: some View {
        let tools = ToolCatalog.all.filter { model.isActive($0) && $0.hasWindow && model.module($0.id)?.openWindow != nil }
        return Card(L("Quick actions"), symbol: "bolt") {
            if tools.isEmpty {
                Text(L("Nothing to show yet. Tools with a window of their own get a button here when they're on.")).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(tools) { t in
                Button { model.module(t.id)?.openWindow?() } label: { Label(t.name, systemImage: t.symbol) }
            }
        }
        .anchor("home.actions")
    }

    var shortcuts: some View {
        let cmds = model.allCommands.filter { $0.current(in: model.settings) != nil || $0.activationHint != nil }
        let conflicts = model.conflicts.count
        return Card(L("Shortcuts"), symbol: "command") {
            if cmds.isEmpty { Text(L("No shortcuts to show.")).font(.callout).foregroundStyle(.secondary) }
            ForEach(cmds) { c in
                HStack {
                    Text(c.title)
                    Spacer()
                    Text(c.current(in: model.settings)?.display ?? c.activationHint ?? "").font(.body.monospaced()).foregroundStyle(.secondary)
                }
            }
            Button { controller.openConflicts() } label: {
                Label(ShortcutConflicts.countText(conflicts), systemImage: conflicts == 0 ? "checkmark.circle" : "exclamationmark.triangle")
            }
        }
        .anchor("home.shortcuts")
    }

    @ViewBuilder var activity: some View {
        let a = model.state.activity
        if !a.isEmpty {
            Card(L("What the tools have done for you"), symbol: "chart.bar") {
                ForEach(ActivityTotals.Kind.allCases.filter { a.total($0) > 0 }, id: \.self) { k in
                    let fmt = { (v: Double) in k.isBytes ? Formatting.bytes(v) : String(Int(v)) }
                    HStack {
                        Text(k.title)
                        Spacer()
                        Text(fmt(a.total(k))).bold()
                        Text(Lf(L("this month %@, last month %@"), fmt(a.thisMonth(k)), fmt(a.lastMonth(k))))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct ToolRow: View {
    @ObservedObject var model: AppModel
    let tool: ToolDescriptor
    let open: () -> Void
    @Environment(\.textScale) var scale

    var body: some View {
        let locked = model.managed.isLocked(tool.id)
        HStack(spacing: 10) {
            Image(systemName: tool.symbol).font(.system(size: 18 * scale)).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(tool.name).font(.system(size: 13 * scale, weight: .semibold))
                    if model.isNew(tool) { Badge(text: L("NEW")) }
                    if locked { Image(systemName: "lock.fill").font(.caption).help(L("Managed by your organisation")) }
                    if !tool.isBuilt { Badge(text: L("Coming soon"), color: .secondary) }
                }
                Text(tool.summary).font(.system(size: 11 * scale)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: Binding(get: { model.isEnabled(tool) && tool.isBuilt }, set: { model.setEnabled(tool.id, $0) }))
                .toggleStyle(.switch).labelsHidden()
                .disabled(locked || !tool.isBuilt)
                .accessibilityLabel(Lf(L("%@ on or off"), tool.name))
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
    }
}

// MARK: Tool page frame

/// The same frame on every tool page: title, description, picture, Enable switch, permission warnings, then the
/// tool's own settings (greyed while off), and a Related column.
struct ToolPage: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    let tool: ToolDescriptor
    let wide: Bool

    var body: some View {
        let on = model.isActive(tool)
        let locked = model.managed.isLocked(tool.id)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(LinearGradient(colors: [.accentColor.opacity(0.7), .accentColor], startPoint: .top, endPoint: .bottom))
                    Image(systemName: tool.symbol).font(.system(size: 30)).foregroundStyle(.white)
                }.frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tool.name).font(.title.bold())
                    Text(tool.summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            Card {
                HStack {
                    VStack(alignment: .leading) {
                        Text(Lf(L("Enable %@"), tool.name)).font(.headline)
                        if locked { Label(L("Managed by your organisation"), systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary) }
                        if !tool.isBuilt { Text(L("Arrives in a later version.")).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { model.isEnabled(tool) && tool.isBuilt }, set: { model.setEnabled(tool.id, $0) }))
                        .toggleStyle(.switch).labelsHidden().disabled(locked || !tool.isBuilt)
                }
                ForEach(tool.parts) { part in
                    Toggle(isOn: Binding(get: { ToolStates.isPartEnabled(part, of: tool, in: model.settings) },
                                         set: { model.settings.enabled["\(tool.id)/\(part.id)"] = $0 })) {
                        VStack(alignment: .leading) { Text(part.name); Text(model.module(tool.id)?.partSummary(part.id) ?? part.summary).font(.caption).foregroundStyle(.secondary) }
                    }.disabled(!on)
                }
            }
            .anchor("\(tool.id).enable")
            if model.isEnabled(tool) && tool.isBuilt {
                ForEach(model.missingPermissions(tool), id: \.self) { p in
                    PermissionWarning(permission: p, why: p.why(forTool: tool.id)) { controller.grant(p) }
                }
                if tool.permissions.contains(.inputMonitoring) && System.isSecureInputOn && !model.isHidden("secure-input") {
                    Card {
                        Label(L("Secure keyboard entry is on (a password field is active), so key-based features pause until it ends."), systemImage: "lock.shield")
                        Button(L("Don't show again")) { model.hide("secure-input") }.buttonStyle(.link)
                    }
                }
            }
            if wide {
                HStack(alignment: .top, spacing: 16) {
                    content(on: on).frame(maxWidth: .infinity, alignment: .topLeading)
                    related.frame(width: 220)
                }
            } else {
                content(on: on)
                related
            }
        }
        .onAppear { model.markSeen(tool.id); model.refreshPermissions() }
    }

    @ViewBuilder func content(on: Bool) -> some View {
        let m = model.module(tool.id)
        VStack(alignment: .leading, spacing: 12) {
            if let m {
                if tool.isBuilt {
                    m.settingsContent().disabled(!on).opacity(on ? 1 : 0.5)
                } else {
                    m.settingsContent()
                }
            }
        }
    }

    var related: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Related")).font(.headline)
            Button(L("Learn more")) { controller.openHelp(tool.id) }.buttonStyle(.link)
            Button(L("How to use it")) { controller.openWelcome(page: tool.id) }.buttonStyle(.link)
            if !tool.permissions.isEmpty {
                Text(L("Needs")).font(.subheadline.bold()).padding(.top, 4)
                ForEach(tool.permissions, id: \.self) { p in
                    Label(p.title, systemImage: model.status(p).symbol).font(.caption)
                }
            }
            if tool.isBuilt {
                Button(L("Restore defaults")) {
                    let a = System.ask("restore-tool", title: Lf(L("Restore the defaults of %@?"), tool.name),
                                       text: L("Its settings go back to how they were when the app was installed."), buttons: [L("Restore Defaults"), L("Cancel")])
                    if a == 0 { model.module(tool.id)?.resetSettings() }
                }.padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

struct PermissionWarning: View {
    let permission: Permission
    var why: String? = nil
    let grant: () -> Void
    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading) {
                Text(Lf(L("%@ is needed"), permission.title)).bold()
                Text(why ?? permission.why).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("Grant…"), action: grant)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }
}

/// The page of a tool that a later version builds.
struct PlaceholderPage: View {
    let tool: ToolDescriptor
    var body: some View {
        Card(L("Coming in a later version"), symbol: "hammer") {
            Text(tool.intro).fixedSize(horizontal: false, vertical: true)
            if !tool.permissions.isEmpty {
                Text(Lf(L("It will need: %@."), tool.permissions.map(\.title).joined(separator: ", ")))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Keyboard page

struct KeyboardPage: View {
    @ObservedObject var model: AppModel
    let controller: AppController
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Keyboard")).font(.title.bold())
            Text(L("Every command that can have a shortcut. Shortcuts work in any app.")).foregroundStyle(.secondary)
            HStack {
                TextField(L("Filter"), text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                Spacer()
                Button(ShortcutConflicts.countText(model.conflicts.count)) { controller.openConflicts() }
            }
            let owners = ["app"] + ToolCatalog.all.map(\.id)
            ForEach(owners, id: \.self) { owner in
                let cmds = model.allCommands.filter { $0.owner == owner && (filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter)) }
                if !cmds.isEmpty {
                    Card(owner == "app" ? AppInfo.name : (ToolCatalog.tool(owner)?.name ?? owner)) {
                        ForEach(cmds) { c in
                            HStack {
                                Text(c.title)
                                Spacer()
                                ShortcutField(model: model, command: c)
                            }
                            .anchor("keyboard.\(c.id)")
                        }
                    }
                }
            }
            Text(L("Commands in menus can also get shortcuts in System Settings › Keyboard › Keyboard Shortcuts › App Shortcuts."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: Search results

struct SearchResultsPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var nav: SettingsNavigation

    var body: some View {
        let results = SettingsSearch.search(nav.query, in: SettingsIndex.entries(model: model))
        VStack(alignment: .leading, spacing: 16) {
            Text(Lf(L("Results for “%@”"), nav.query)).font(.title.bold())
            if results.isEmpty {
                Text(Lf(L("No results for “%@”."), nav.query)).foregroundStyle(.secondary)
            }
            ForEach(SettingsSearch.grouped(results), id: \.page) { g in
                Card(g.title) {
                    ForEach(g.entries) { e in
                        Button { nav.open(e.page, highlight: e.id) } label: {
                            Label(e.title, systemImage: e.symbol).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// Everything settings search can find.
enum SettingsIndex {
    static func entries(model: AppModel) -> [SettingEntry] {
        let g = L("General"), gs = "gearshape"
        var out: [SettingEntry] = [
            SettingEntry(id: "home.tools", title: L("Switch tools on or off"), page: "home", pageTitle: L("Home"), symbol: "house", keywords: ["enable", "disable"]),
            SettingEntry(id: "home.shortcuts", title: L("Shortcuts"), page: "home", pageTitle: L("Home"), symbol: "house", keywords: ["keys"]),
            SettingEntry(id: "general.pause", title: L("Pause all tools"), page: "general", pageTitle: g, symbol: gs, keywords: ["stop", "resume"]),
            SettingEntry(id: "general.permissions", title: L("Permissions"), page: "general", pageTitle: g, symbol: gs,
                         keywords: ["accessibility", "screen recording", "full disk access", "privacy", "input monitoring", "local network"]),
            SettingEntry(id: "general.login", title: L("Launch at login"), page: "general", pageTitle: g, symbol: gs, keywords: ["startup", "start"]),
            SettingEntry(id: "general.icon", title: L("Menu bar and Dock icon"), page: "general", pageTitle: g, symbol: gs, keywords: ["hide", "status", "tray"]),
            SettingEntry(id: "general.quick", title: L("Quick access"), page: "general", pageTitle: g, symbol: gs, keywords: ["popover", "launcher"]),
            SettingEntry(id: "general.language", title: L("Language"), page: "general", pageTitle: g, symbol: gs),
            SettingEntry(id: "general.theme", title: L("Theme and text size"), page: "general", pageTitle: g, symbol: gs, keywords: ["dark", "light", "appearance", "font"]),
            SettingEntry(id: "general.updates", title: L("Updates"), page: "general", pageTitle: g, symbol: gs, keywords: ["version", "check", "release"]),
            SettingEntry(id: "general.backup", title: L("Back up & restore"), page: "general", pageTitle: g, symbol: gs, keywords: ["export", "import", "icloud"]),
            SettingEntry(id: "general.privacy", title: L("Privacy"), page: "general", pageTitle: g, symbol: gs, keywords: ["data", "analytics"]),
            SettingEntry(id: "general.logs", title: L("Logs and bug report"), page: "general", pageTitle: g, symbol: gs, keywords: ["debug", "crash"]),
            SettingEntry(id: "general.cli", title: L("Command line and links"), page: "general", pageTitle: g, symbol: gs, keywords: ["terminal", "url", "shortcuts", "script"]),
            SettingEntry(id: "general.files", title: L("Settings files and reset"), page: "general", pageTitle: g, symbol: gs, keywords: ["reset", "defaults", "advanced", "remove"]),
            SettingEntry(id: "general.warnings", title: L("Reset warnings"), page: "general", pageTitle: g, symbol: gs, keywords: ["don't show again"]),
            SettingEntry(id: "general.about", title: L("About"), page: "general", pageTitle: g, symbol: gs, keywords: ["version", "credits"]),
        ]
        for c in model.allCommands {
            out.append(SettingEntry(id: "keyboard.\(c.id)", title: c.title, page: "keyboard", pageTitle: L("Keyboard"), symbol: "keyboard", keywords: ["shortcut"]))
        }
        for t in ToolCatalog.all {
            out.append(SettingEntry(id: "\(t.id).enable", title: t.name, page: t.id, pageTitle: t.name, symbol: t.symbol, keywords: t.keywords))
            out += model.module(t.id)?.settingEntries ?? []
        }
        return out
    }
}

// MARK: All settings (advanced)

struct AllSettingsPage: View {
    @ObservedObject var model: AppModel
    @State private var filter = ""
    @State private var onlyChanged = false

    struct Row: Identifiable { var key: String; var path: String; var value: Any; var defaultValue: Any?; var id: String { key + "/" + path } }

    func rows() -> [Row] {
        var out: [Row] = []
        let areas: [(String, [String: Any])] = [(AppSettings.key, JSONObject.encode(AppSettings()) ?? [:])]
            + ToolCatalog.all.map { ($0.settingsKey, model.module($0.id)?.defaultSettings ?? [:]) }
        for (key, defaults) in areas {
            let stored = model.store.rawText(key).flatMap(JSONObject.parse) ?? [:]
            let merged = JSONObject.merge(defaults, over: stored)
            let flatDefaults = Dictionary(JSONObject.flatten(defaults), uniquingKeysWith: { a, _ in a })
            for (path, v) in JSONObject.flatten(merged) {
                out.append(Row(key: key, path: path, value: v, defaultValue: flatDefaults[path]))
            }
        }
        return out
    }

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return JSONObject.text(a) == JSONObject.text(b)
    }

    var body: some View {
        let all = rows()
        let shown = all.filter { r in
            (filter.isEmpty || r.path.localizedCaseInsensitiveContains(filter) || r.key.localizedCaseInsensitiveContains(filter))
                && (!onlyChanged || !Self.same(r.value, r.defaultValue))
        }
        let changed = all.filter { !Self.same($0.value, $0.defaultValue) }.count
        VStack(alignment: .leading, spacing: 12) {
            Text(L("All settings")).font(.title.bold())
            if changed > 0 {
                Label(Lf(L("%d settings differ from their defaults."), changed), systemImage: "info.circle")
                    .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
            }
            HStack {
                TextField(L("Filter"), text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                Toggle(L("Show only changed"), isOn: $onlyChanged)
            }
            Card {
                ForEach(shown) { r in
                    HStack(alignment: .firstTextBaseline) {
                        Circle().fill(Self.same(r.value, r.defaultValue) ? Color.clear : Color.accentColor).frame(width: 6, height: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.path).font(.body.monospaced())
                            Text(r.key.replacingOccurrences(of: "settings.", with: "")).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(JSONObject.text(r.value)).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).frame(maxWidth: 260, alignment: .trailing)
                        Button(L("Reset")) { reset(r) }.disabled(Self.same(r.value, r.defaultValue) || r.defaultValue == nil)
                    }
                }
            }
        }
    }

    func reset(_ r: Row) {
        guard let d = r.defaultValue else { return }
        try? model.store.setField(key: r.key, path: r.path, valueText: JSONObject.text(d))
        if r.key == AppSettings.key { model.settings = model.store.load(AppSettings.key, default: AppSettings()) }
        model.objectWillChange.send()
    }
}
