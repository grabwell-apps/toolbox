import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// A tool as the app sees it: switched on and off, its menu section, settings page, shortcuts, command-line actions.
/// M2–M11 each replace their `PlaceholderTool` with a real module and flip `isBuilt` in `ToolCatalog`.
protocol ToolModule: AnyObject {
    var id: String { get }
    /// Called when the tool starts (switched on, app started, resumed) or stops (switched off, paused, quitting).
    func setActive(_ active: Bool)
    /// Work that quitting would interrupt (a scan, a conversion, a workspace launch), described for the user.
    var busyDescription: String? { get }
    /// The tool's section of the menu bar menu (shown while it is on).
    func menuItems() -> [NSMenuItem]
    /// Below the frame's switch on the tool's settings page.
    func settingsContent() -> AnyView
    /// Commands a shortcut can start.
    var commands: [ShortcutCommand] { get }
    func perform(_ commandID: String)
    /// The shortcut's key was let go (most tools ignore it).
    func released(_ commandID: String)
    /// Opens the tool's own window (Quick actions, popover, URL `tool/<id>`); nil when it has none.
    var openWindow: (() -> Void)? { get }
    /// Short text next to the menu bar icon (e.g. time left), nil for none.
    var menuBarText: String? { get }
    /// Command line and URL actions: returns what to print, or throws with the reason.
    func run(_ action: String, arguments: [String]) throws -> String
    /// Settings search entries for its page.
    var settingEntries: [SettingEntry] { get }
    /// The tool's settings with every default, for the All settings list and Restore defaults.
    var defaultSettings: [String: Any] { get }
    /// Puts the tool's settings back to their defaults.
    func resetSettings()
    /// A part's line on the settings page when it depends on the tool's settings (nil: the catalogue's text).
    func partSummary(_ partID: String) -> String?
}

extension ToolModule {
    func released(_ commandID: String) {}
    func partSummary(_ partID: String) -> String? { nil }
    var descriptor: ToolDescriptor { ToolCatalog.tool(id)! }
}

struct ToolError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Stands in for a tool until its milestone builds it: a page that says what is coming, no menu, no actions.
final class PlaceholderTool: ToolModule {
    let id: String
    init(id: String) { self.id = id }
    func setActive(_ active: Bool) {}
    var busyDescription: String? { nil }
    func menuItems() -> [NSMenuItem] { [] }
    func settingsContent() -> AnyView { AnyView(PlaceholderPage(tool: descriptor)) }
    var commands: [ShortcutCommand] { [] }
    func perform(_ commandID: String) {}
    var openWindow: (() -> Void)? { nil }
    var menuBarText: String? { nil }
    func run(_ action: String, arguments: [String]) throws -> String {
        throw ToolError(message: Lf(L("%@ arrives in a later version."), descriptor.name))
    }
    var settingEntries: [SettingEntry] { [] }
    var defaultSettings: [String: Any] { [:] }
    func resetSettings() {}
}

/// App-wide state: settings (saved at once), tool switches, permissions, update status, warnings.
final class AppModel: ObservableObject {
    let store: SettingsStore
    let defaults: UserDefaults
    /// Application Support folder: layouts, workspaces, templates, presets (backed up), plus Logs and damaged copies.
    let dataFolder: URL
    let log: RotatingLog
    static let notBackedUp: Set<String> = ["Logs", "Damaged settings", autoBackupFolder, searchIndexFolder, diskCacheFolder]
    /// Disk Space's file fingerprints (rebuilt by the next duplicate search; never backed up).
    static let diskCacheFolder = "Disk Space Cache"
    /// File Search's index (large, rebuilt from the disks; never backed up).
    static let searchIndexFolder = "Search Index"
    /// Automatic copies of saved window positions (rotated; kept out of the manual backup).
    static let autoBackupFolder = "Automatic backups"

    @Published var settings: AppSettings { didSet { if settings != oldValue { settingsChanged(from: oldValue) } } }
    @Published var state: AppState { didSet { if state != oldValue { store.save(state, key: AppState.key) } } }
    @Published var managed: ManagedPolicy
    @Published var permissions: [Permission: PermissionStatus] = [:]
    /// Permissions whose Grant… was pressed this launch: their rows say how to add the app by hand if it isn't listed.
    @Published var grantPressed: Set<Permission> = []
    @Published var update = UpdateStatus()
    @Published private(set) var hotKeyFailures: [String: HotKey.Problem] = [:]
    /// Rebuilt when settings change (menu, status item, tools, shortcuts): set by the controller.
    var onApply: ((AppSettings, AppSettings) -> Void)?
    private(set) var modules: [String: ToolModule] = [:]
    var reserved: [ReservedShortcut] = []

    init(defaults: UserDefaults, dataFolder: URL, logFolder: URL, managed: ManagedPolicy = .init()) {
        self.defaults = defaults
        self.dataFolder = dataFolder
        store = SettingsStore(defaults: defaults)
        settings = store.load(AppSettings.key, default: AppSettings())
        state = store.load(AppState.key, default: AppState())
        self.managed = managed
        log = RotatingLog(folder: logFolder)
        for t in ToolCatalog.all { modules[t.id] = PlaceholderTool(id: t.id) }
        try? FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
    }

    /// Later milestones register their tool here (replacing the placeholder).
    func register(_ m: ToolModule) { modules[m.id] = m }
    func module(_ id: String) -> ToolModule? { modules[id] }

    private func settingsChanged(from old: AppSettings) {
        store.save(settings, key: AppSettings.key)
        if settings.detailedLogging { log.log("Settings changed") }
        onApply?(old, settings)
    }

    /// Re-reads settings saved by another process (the command line).
    func reloadFromDisk() {
        CFPreferencesAppSynchronize(AppInfo.bundleID as CFString)
        defaults.synchronize()
        let fresh = store.load(AppSettings.key, default: AppSettings())
        if fresh != settings { settings = fresh }
        // Tools pick up their own settings values changed in the file (they gather changes for a moment first).
        NotificationCenter.default.post(name: AppModel.toolSettingsReloaded, object: self)
    }

    static let toolSettingsReloaded = Notification.Name("ToolboxToolSettingsReloaded")

    // MARK: Tools

    func isEnabled(_ t: ToolDescriptor) -> Bool { ToolStates.isEnabled(t, in: settings, managed: managed) }
    func isActive(_ t: ToolDescriptor) -> Bool { ToolStates.isActive(t, in: settings, managed: managed) }

    /// The Home switch. Returns the reason when it can't change.
    @discardableResult
    func setEnabled(_ id: String, _ on: Bool) -> String? {
        var s = settings
        do {
            let t = try ToolStates.set(id, on: on, in: &s, managed: managed)
            settings = s
            if on { requestPermissionsIfNeeded(t) }
            log.log("\(t.id) switched \(on ? "on" : "off")")
            return nil
        } catch { return error.localizedDescription }
    }

    var activeModules: [ToolModule] { ToolCatalog.all.filter(isActive).compactMap { modules[$0.id] } }

    /// Every command a shortcut can start: the app's own, then each tool's that is on.
    var allCommands: [ShortcutCommand] { AppCommands.all + activeModules.flatMap(\.commands) }

    func markSeen(_ id: String) {
        if !state.seenTools.contains(id) { state.seenTools.append(id) }
    }
    func isNew(_ t: ToolDescriptor) -> Bool { t.isBuilt && !t.since.isEmpty && !state.seenTools.contains(t.id) }

    // MARK: Tool settings (one JSON value per tool)

    func toolSettings<T: Codable>(_ id: String, default d: T) -> T { store.load("settings.tool.\(id)", default: d) }
    func saveToolSettings<T: Codable>(_ id: String, _ v: T) {
        store.save(v, key: "settings.tool.\(id)")
        objectWillChange.send()
    }

    // MARK: Shortcuts

    func setShortcut(_ sc: Shortcut?, for c: ShortcutCommand) { settings.setShortcut(sc, for: c) }
    func resetShortcut(_ c: ShortcutCommand) { settings.resetShortcut(for: c) }
    func clash(for sc: Shortcut, command: ShortcutCommand) -> String? {
        ShortcutConflicts.clash(for: sc, command: command, among: allCommands, settings: settings, reserved: reserved)
    }
    var conflicts: [ShortcutConflict] { ShortcutConflicts.find(allCommands, settings: settings, reserved: reserved) }
    func hotKeyProblem(_ id: String) -> String? { hotKeyFailures[id]?.message }
    func setHotKeyFailures(_ f: [String: HotKey.Problem]) { if f != hotKeyFailures { hotKeyFailures = f } }

    // MARK: Warnings ("Don't show again")

    func isHidden(_ warning: String) -> Bool { settings.hiddenWarnings.contains(warning) }
    func hide(_ warning: String) { if !isHidden(warning) { settings.hiddenWarnings.append(warning) } }
    func suppression(_ warning: String) -> (isHidden: Bool, hide: () -> Void) { (isHidden(warning), { [weak self] in self?.hide(warning) }) }

    // MARK: Permissions

    /// `userAsked`: a Check Again button. Only then (and once per launch, and after the user went to grant it) is Full
    /// Disk Access read again from macOS; other refreshes use the kept answer (fix round 7).
    func refreshPermissions(userAsked: Bool = false) {
        if userAsked { Permissions.checkFullDiskAccessAgain() }
        var p: [Permission: PermissionStatus] = [:]
        for perm in Permission.allCases { p[perm] = System.permissionStatus(perm) }
        if p != permissions { permissions = p }
    }

    func status(_ p: Permission) -> PermissionStatus { permissions[p] ?? .unknown }

    /// Tools that need a permission (the ones that are on first).
    func tools(needing p: Permission) -> [ToolDescriptor] {
        ToolCatalog.all.filter { $0.permissions.contains(p) }.sorted { isEnabled($0) && !isEnabled($1) }
    }

    /// Permissions a tool needs that are missing.
    func missingPermissions(_ t: ToolDescriptor) -> [Permission] {
        t.permissions.filter { $0.statusIsReadable && status($0) != .granted }
    }

    /// Asking happens only when a tool that needs it is switched on: the tool's page shows the warning bar, and
    /// macOS's own prompt appears the first time the tool uses the feature.
    private func requestPermissionsIfNeeded(_ t: ToolDescriptor) { refreshPermissions() }

    // MARK: Activity

    func recordActivity(_ kind: ActivityTotals.Kind, _ amount: Double) { state.activity.record(kind, amount) }
}

/// The app's own commands (Keyboard page); tools add theirs.
enum AppCommands {
    static let quickAccess = ShortcutCommand(id: "app.quickAccess", title: L("Show quick access"), owner: "app")
    static let menuAtPointer = ShortcutCommand(id: "app.menuAtPointer", title: L("Show the menu at the pointer"), owner: "app")
    static let settings = ShortcutCommand(id: "app.settings", title: L("Open Settings"), owner: "app")
    static let pause = ShortcutCommand(id: "app.pause", title: L("Pause or resume all tools"), owner: "app")
    static let all = [quickAccess, menuAtPointer, settings, pause]
}

/// What the update checker knows.
struct UpdateStatus: Equatable {
    enum Phase: Equatable { case idle, checking, upToDate, available(Release), failed(String), off }
    var phase: Phase = .idle
    var available: Release? { if case .available(let r) = phase { return r } else { return nil } }
}
