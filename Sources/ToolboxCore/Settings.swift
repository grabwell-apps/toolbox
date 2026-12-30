import Foundation

/// Every user-facing string goes through here so it can be translated later (Localizable.strings in the app bundle).
/// "{app}" in a string stands for the app's name (APP_NAME in app.env), so no message spells the name out.
public func L(_ s: String) -> String {
    let t = NSLocalizedString(s, bundle: .main, comment: "")
    return t.contains("{app}") ? t.replacingOccurrences(of: "{app}", with: appDisplayName) : t
}

/// The app's name as people see it: from the app's (or, in an extension, the containing app's) Info.plist.
public var appDisplayName: String {
    let info = Bundle.main.infoDictionary ?? [:]
    return info["ToolboxAppName"] as? String ?? info["CFBundleDisplayName"] as? String ?? "PowerToys for Mac"
}

/// Something wrong with saved settings, found while reading them.
public struct SettingsProblem: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case unreadable, wrongShape }
    public var key: String
    public var kind: Kind
    /// What was stored, kept so a copy can be saved before defaults are used.
    public var raw: String
}

/// Settings storage: one JSON value per area ("settings.app", "settings.tool.zones", …) in one preferences domain.
///
/// - Missing keys take their defaults, so older settings keep working when new options arrive.
/// - Keys this version doesn't know (written by a newer version) are kept when saving, never dropped.
/// - A value that can't be read is reported in `problems` and the defaults are used until the user decides.
public final class SettingsStore {
    public let defaults: UserDefaults
    /// Keys under this prefix are settings (backed up and exported); "state." keys are bookkeeping that isn't.
    public static let settingsPrefix = "settings."
    public static let statePrefix = "state."
    public private(set) var problems: [SettingsProblem] = []

    public init(defaults: UserDefaults) { self.defaults = defaults }

    // MARK: Typed access

    /// Reads a value, filling every missing field (at any depth) from `fallback`.
    public func load<T: Codable>(_ key: String, default fallback: T) -> T {
        guard let text = defaults.string(forKey: key) else { return fallback }
        guard let stored = JSONObject.parse(text) else {
            report(SettingsProblem(key: key, kind: .unreadable, raw: text))
            return fallback
        }
        guard let base = JSONObject.encode(fallback) else { return fallback }
        let merged = JSONObject.merge(base, over: stored)
        guard let value: T = JSONObject.decode(merged) else {
            report(SettingsProblem(key: key, kind: .wrongShape, raw: text))
            return fallback
        }
        return value
    }

    /// Saves a value, keeping any keys a newer version stored that this version doesn't know.
    public func save<T: Codable>(_ value: T, key: String) {
        guard let encoded = JSONObject.encode(value) else { return }
        var out = encoded
        if problems.contains(where: { $0.key == key }) {
            // The user chose defaults for a damaged value: replace it outright.
            problems.removeAll { $0.key == key }
        } else if let text = defaults.string(forKey: key), let stored = JSONObject.parse(text) {
            out = JSONObject.merge(stored, over: encoded)
        }
        defaults.set(JSONObject.text(out), forKey: key)
    }

    private func report(_ p: SettingsProblem) {
        if !problems.contains(p) { problems.append(p) }
    }

    /// Forgets a problem after the user has chosen what to do (the damaged copy has been saved elsewhere).
    public func resolve(_ key: String) {
        problems.removeAll { $0.key == key }
        defaults.removeObject(forKey: key)
    }

    // MARK: Raw access (backups, the command line, the All settings list)

    public func rawText(_ key: String) -> String? { defaults.string(forKey: key) }
    public func setRawText(_ text: String?, key: String) {
        if let text { defaults.set(text, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    /// Every stored key that starts with `prefix`, sorted.
    public func keys(prefix: String = SettingsStore.settingsPrefix) -> [String] {
        defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }.sorted()
    }

    /// All settings (not state) as key → JSON text.
    public func snapshot() -> [String: String] {
        var out: [String: String] = [:]
        for k in keys() { if let t = defaults.string(forKey: k) { out[k] = t } }
        return out
    }

    /// Replaces all settings with `values` (keys missing from `values` go back to their defaults).
    public func replaceAll(with values: [String: String]) {
        for k in keys() where values[k] == nil { defaults.removeObject(forKey: k) }
        for (k, v) in values where k.hasPrefix(SettingsStore.settingsPrefix) { defaults.set(v, forKey: k) }
        problems.removeAll()
    }

    /// Removes every setting and every state key.
    public func removeAll() {
        for k in keys(prefix: SettingsStore.settingsPrefix) + keys(prefix: SettingsStore.statePrefix) {
            defaults.removeObject(forKey: k)
        }
        problems.removeAll()
    }

    /// Sets one field of a stored value from a dotted path ("settings.app" + "updateSchedule"), with the new
    /// value given as JSON text or a bare word. Used by the command line (`set`).
    public func setField(key: String, path: String, valueText: String) throws {
        let value: Any = JSONObject.parseFragment(valueText) ?? valueText
        var obj = rawText(key).flatMap(JSONObject.parse) ?? [:]
        obj = try JSONObject.setting(path.split(separator: ".").map(String.init), to: value, in: obj)
        defaults.set(JSONObject.text(obj), forKey: key)
    }

    public func field(key: String, path: String) -> Any? {
        guard let obj = rawText(key).flatMap(JSONObject.parse) else { return nil }
        var cur: Any = obj
        for p in path.split(separator: ".") {
            guard let d = cur as? [String: Any], let next = d[String(p)] else { return nil }
            cur = next
        }
        return cur
    }
}

/// Small helpers over JSONSerialization objects.
public enum JSONObject {
    public static func parse(_ text: String) -> [String: Any]? {
        guard let d = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    public static func parseFragment(_ text: String) -> Any? {
        guard let d = text.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed)
    }

    public static func text(_ obj: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .fragmentsAllowed]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }

    public static func encode<T: Encodable>(_ v: T) -> [String: Any]? {
        guard let d = try? JSONEncoder().encode(v) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    public static func decode<T: Decodable>(_ obj: [String: Any]) -> T? {
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    /// `top` laid over `base`: nested objects are merged key by key, everything else in `top` wins.
    public static func merge(_ base: [String: Any], over top: [String: Any]) -> [String: Any] {
        var out = base
        for (k, v) in top {
            if let b = base[k] as? [String: Any], let t = v as? [String: Any] {
                out[k] = merge(b, over: t)
            } else {
                out[k] = v
            }
        }
        return out
    }

    public struct PathError: Error, LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
    }

    static func setting(_ path: [String], to value: Any, in obj: [String: Any]) throws -> [String: Any] {
        guard let first = path.first else { throw PathError(message: L("No setting name given")) }
        var out = obj
        if path.count == 1 {
            out[first] = value
        } else {
            let inner = (obj[first] as? [String: Any]) ?? [:]
            if obj[first] != nil, !(obj[first] is [String: Any]) {
                throw PathError(message: Lf(L("“%@” is not a group of settings"), first))
            }
            out[first] = try setting(Array(path.dropFirst()), to: value, in: inner)
        }
        return out
    }

    /// Flattens an object into "a.b.c" → value pairs (arrays and scalars are leaves).
    public static func flatten(_ obj: [String: Any], prefix: String = "") -> [(String, Any)] {
        var out: [(String, Any)] = []
        for k in obj.keys.sorted() {
            let path = prefix.isEmpty ? k : prefix + "." + k
            if let d = obj[k] as? [String: Any], !d.isEmpty { out += flatten(d, prefix: path) } else { out.append((path, obj[k]!)) }
        }
        return out
    }
}

// MARK: App-wide settings

public enum IconPlacement: String, Codable, CaseIterable, Sendable {
    case menuBar, dock, both, none
    public var title: String {
        switch self {
        case .menuBar: return L("Menu bar")
        case .dock: return L("Dock")
        case .both: return L("Menu bar and Dock")
        case .none: return L("Neither (runs in the background)")
        }
    }
    public var showsMenuBarIcon: Bool { self == .menuBar || self == .both }
    /// The note under the choice: how to get back to the app with it.
    public func note(appName: String) -> String {
        switch self {
        case .menuBar: return L("Click the icon in the menu bar for quick access; ⌥-click or right-click it for the menu. ⌘-drag it to move it; it keeps its place.")
        case .dock: return Lf(L("Click %@ in the Dock to open Settings. There is no menu bar icon; shortcuts and tools keep working."), appName)
        case .both: return L("The icon shows in the menu bar and in the Dock; clicking the Dock icon opens Settings.")
        case .none: return Lf(L("Tools keep running. To get back here, open %@ again from Finder, Launchpad or Spotlight."), appName)
        }
    }
    public var showsDockIcon: Bool { self == .dock || self == .both }
}

public enum Theme: String, Codable, CaseIterable, Sendable {
    case system, light, dark
    public var title: String { self == .system ? L("Follow system") : self == .light ? L("Light") : L("Dark") }
}

public enum ToolSort: String, Codable, CaseIterable, Sendable {
    case alphabetical, byStatus
    public var title: String { self == .alphabetical ? L("Alphabetically") : L("By status") }
}

/// Settings of the app itself (General page). Backed up and exported.
public struct AppSettings: Codable, Equatable, Sendable {
    public static let key = "settings.app"

    /// Tool (or "tool/part") → on or off. Missing entries use the tool's default.
    public var enabled: [String: Bool] = [:]
    /// Stops every tool without changing the switches.
    public var paused = false
    public var toolSort: ToolSort = .alphabetical

    public var iconPlacement: IconPlacement = .menuBar
    public var dockWhileSettingsOpen = true
    public var showSettingsAtLaunch = false
    /// Short text next to the menu bar icon (e.g. time left), when a tool offers one.
    public var showMenuBarText = true

    public var quickAccessOn = true
    /// Order of the popover's items (tool ids); tools not listed follow in catalogue order.
    public var quickAccessOrder: [String] = []
    public var quickAccessHidden: [String] = []

    public var theme: Theme = .system
    /// Text size in lists and tool windows: 1 = default.
    public var textScale: Double = 1
    /// "" = follow macOS.
    public var language = ""

    public var updateSchedule: UpdateSchedule = .daily
    public var updateChannel: UpdateChannel = .stable
    public var showReleaseNotesAfterUpdate = true
    public var notifyUpdates = true

    /// "" = the default folder (Documents/<app name>/Backups).
    public var backupFolder = ""
    public var detailedLogging = false
    public var showAdvanced = false
    /// Links from other apps and scripts may switch tools and run their actions (opening pages is always allowed).
    public var allowURLActions = true
    /// Warnings and confirmations the user ticked "Don't show again" on.
    public var hiddenWarnings: [String] = []
    /// Folders the user picked instead of granting Full Disk Access.
    public var grantedFolders: [String] = []

    /// Shortcut changes: command id → shortcut. `clearedShortcuts` lists commands the user left without one.
    public var shortcuts: [String: Shortcut] = [:]
    public var clearedShortcuts: [String] = []
    /// Shortcut conflicts the user chose to ignore ("<keys>|<command id>").
    public var ignoredConflicts: [String] = []

    public init() {}
}

/// Bookkeeping that isn't a setting: never backed up, exported or compared.
public struct AppState: Codable, Equatable, Sendable {
    public static let key = "state.app"
    public var welcomeDone = false
    public var lastSeenVersion = ""
    public var lastUpdateCheck: Date?
    public var lastCheckFailed = false
    public var skippedVersion = ""
    public var neverRemindUpdates = false
    public var lastCrashCheck: Date?
    /// Tools the user has seen (no NEW badge any more).
    public var seenTools: [String] = []
    public var activity = ActivityTotals()
    public init() {}
}
