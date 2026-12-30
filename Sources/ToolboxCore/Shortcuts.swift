import Foundation

/// A keyboard shortcut: a key and its modifiers.
public struct Shortcut: Codable, Hashable, Sendable {
    public var keyCode: UInt16
    /// NSEvent.ModifierFlags raw value, limited to ⌃⌥⇧⌘.
    public var modifiers: UInt
    public var keyLabel: String

    public init(keyCode: UInt16, modifiers: UInt, keyLabel: String) {
        self.keyCode = keyCode; self.modifiers = modifiers & Shortcut.mask; self.keyLabel = keyLabel
    }

    public static let shift: UInt = 1 << 17, control: UInt = 1 << 18, option: UInt = 1 << 19, command: UInt = 1 << 20
    public static let mask: UInt = control | option | shift | command

    public var display: String {
        var s = ""
        if modifiers & Shortcut.control != 0 { s += "⌃" }
        if modifiers & Shortcut.option != 0 { s += "⌥" }
        if modifiers & Shortcut.shift != 0 { s += "⇧" }
        if modifiers & Shortcut.command != 0 { s += "⌘" }
        return s + keyLabel
    }

    /// Same keys (the label may differ between keyboard layouts).
    public func sameKeys(as o: Shortcut) -> Bool { keyCode == o.keyCode && modifiers == o.modifiers }
    public var keysID: String { "\(keyCode):\(modifiers)" }

    public enum Issue: Equatable, Sendable {
        /// Must contain ⌘, ⌃ or ⌥ (⇧ alone isn't enough): refused.
        case needsModifier
        /// ⌥ with only ⇧ types characters on some keyboard layouts: allowed with a warning.
        case optionTypesCharacters
        public var message: String {
            switch self {
            case .needsModifier: return L("A shortcut needs ⌘, ⌃ or ⌥ (⇧ alone isn't enough).")
            case .optionTypesCharacters: return L("⌥ combinations type special characters on some keyboard layouts.")
            }
        }
        public var isError: Bool { self == .needsModifier }
    }

    /// Function keys (F1–F20) may stand alone; every other key needs ⌘, ⌃ or ⌥.
    public static let functionKeyCodes: Set<UInt16> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]

    public var issues: [Issue] {
        let strong = modifiers & (Shortcut.command | Shortcut.control | Shortcut.option)
        if strong == 0 && !Shortcut.functionKeyCodes.contains(keyCode) { return [.needsModifier] }
        if modifiers & (Shortcut.command | Shortcut.control) == 0 && modifiers & Shortcut.option != 0 { return [.optionTypesCharacters] }
        return []
    }
}

/// Something a shortcut can start: an app command or a tool's command.
public struct ShortcutCommand: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// Tool id, or "app".
    public var owner: String
    public var defaultShortcut: Shortcut?
    /// How the tool is used when it isn't a key (e.g. "⇧ + drag"), for the Shortcuts card.
    public var activationHint: String?
    public init(id: String, title: String, owner: String, defaultShortcut: Shortcut? = nil, activationHint: String? = nil) {
        self.id = id; self.title = title; self.owner = owner; self.defaultShortcut = defaultShortcut; self.activationHint = activationHint
    }

    /// The shortcut in effect: the user's change, none if cleared, else the default.
    public func current(in s: AppSettings) -> Shortcut? {
        if s.clearedShortcuts.contains(id) { return nil }
        return s.shortcuts[id] ?? defaultShortcut
    }
}

extension AppSettings {
    public mutating func setShortcut(_ sc: Shortcut?, for command: ShortcutCommand) {
        if let sc {
            if let d = command.defaultShortcut, d.sameKeys(as: sc) { shortcuts[command.id] = nil } else { shortcuts[command.id] = sc }
            clearedShortcuts.removeAll { $0 == command.id }
        } else {
            shortcuts[command.id] = nil
            if command.defaultShortcut != nil, !clearedShortcuts.contains(command.id) { clearedShortcuts.append(command.id) }
        }
    }
    public mutating func resetShortcut(for command: ShortcutCommand) {
        shortcuts[command.id] = nil
        clearedShortcuts.removeAll { $0 == command.id }
    }
}

/// A shortcut taken by macOS or another app we know of.
public struct ReservedShortcut: Hashable, Sendable {
    public var shortcut: Shortcut
    public var owner: String
    public var title: String
    public init(_ shortcut: Shortcut, owner: String, title: String) { self.shortcut = shortcut; self.owner = owner; self.title = title }
}

public enum ReservedShortcuts {
    static let c = Shortcut.control, o = Shortcut.option, s = Shortcut.shift, m = Shortcut.command

    /// macOS defaults (used when its own list can't be read) plus Grabwell Hotkeys' window keys.
    public static let builtIn: [ReservedShortcut] = [
        ReservedShortcut(Shortcut(keyCode: 49, modifiers: m, keyLabel: "Space"), owner: "macOS", title: L("Spotlight")),
        ReservedShortcut(Shortcut(keyCode: 49, modifiers: c, keyLabel: "Space"), owner: "macOS", title: L("Select the previous input source")),
        ReservedShortcut(Shortcut(keyCode: 20, modifiers: m | s, keyLabel: "3"), owner: "macOS", title: L("Screenshot of the screen")),
        ReservedShortcut(Shortcut(keyCode: 21, modifiers: m | s, keyLabel: "4"), owner: "macOS", title: L("Screenshot of an area")),
        ReservedShortcut(Shortcut(keyCode: 23, modifiers: m | s, keyLabel: "5"), owner: "macOS", title: L("Screenshot and recording options")),
        ReservedShortcut(Shortcut(keyCode: 126, modifiers: c, keyLabel: "↑"), owner: "macOS", title: L("Mission Control")),
        ReservedShortcut(Shortcut(keyCode: 125, modifiers: c, keyLabel: "↓"), owner: "macOS", title: L("Application windows")),
        ReservedShortcut(Shortcut(keyCode: 123, modifiers: c, keyLabel: "←"), owner: "macOS", title: L("Move left a space")),
        ReservedShortcut(Shortcut(keyCode: 124, modifiers: c, keyLabel: "→"), owner: "macOS", title: L("Move right a space")),
        ReservedShortcut(Shortcut(keyCode: 48, modifiers: m, keyLabel: "Tab"), owner: "macOS", title: L("Switch apps")),
        ReservedShortcut(Shortcut(keyCode: 50, modifiers: m, keyLabel: "`"), owner: "macOS", title: L("Next window of the app")),
        ReservedShortcut(Shortcut(keyCode: 2, modifiers: m | o, keyLabel: "D"), owner: "macOS", title: L("Show or hide the Dock")),
        ReservedShortcut(Shortcut(keyCode: 12, modifiers: c | m, keyLabel: "Q"), owner: "macOS", title: L("Lock screen")),
        ReservedShortcut(Shortcut(keyCode: 3, modifiers: c | m, keyLabel: "F"), owner: "macOS", title: L("Full screen")),
        ReservedShortcut(Shortcut(keyCode: 53, modifiers: m | o, keyLabel: "⎋"), owner: "macOS", title: L("Force Quit")),
        ReservedShortcut(Shortcut(keyCode: 49, modifiers: c | m, keyLabel: "Space"), owner: "macOS", title: L("Emoji & Symbols")),
        ReservedShortcut(Shortcut(keyCode: 123, modifiers: c | o, keyLabel: "←"), owner: "Grabwell Hotkeys", title: L("Window to the left half")),
        ReservedShortcut(Shortcut(keyCode: 124, modifiers: c | o, keyLabel: "→"), owner: "Grabwell Hotkeys", title: L("Window to the right half")),
        ReservedShortcut(Shortcut(keyCode: 126, modifiers: c | o, keyLabel: "↑"), owner: "Grabwell Hotkeys", title: L("Window to the top half")),
        ReservedShortcut(Shortcut(keyCode: 125, modifiers: c | o, keyLabel: "↓"), owner: "Grabwell Hotkeys", title: L("Window to the bottom half")),
    ]

    /// Reads macOS's own shortcut list (the `AppleSymbolicHotKeys` dictionary of the symbolic hot keys
    /// preferences): enabled entries with a key code. Each entry's parameters are [character, key code, modifiers].
    public static func fromSymbolicHotKeys(_ dict: [String: Any]) -> [ReservedShortcut] {
        var out: [ReservedShortcut] = []
        for (id, value) in dict {
            guard let entry = value as? [String: Any], (entry["enabled"] as? Bool ?? (entry["enabled"] as? Int == 1)),
                  let v = entry["value"] as? [String: Any], let p = v["parameters"] as? [Any], p.count >= 3,
                  let code = (p[1] as? NSNumber)?.intValue, code != 65535, let mods = (p[2] as? NSNumber)?.uintValue else { continue }
            let ch = (p[0] as? NSNumber)?.intValue ?? 65535
            let label = (ch > 32 && ch < 127) ? String(UnicodeScalar(UInt8(ch))).uppercased() : keyName(UInt16(code))
            let title = symbolicTitles[Int(id) ?? -1] ?? Lf(L("macOS shortcut %@"), id)
            out.append(ReservedShortcut(Shortcut(keyCode: UInt16(code), modifiers: mods, keyLabel: label), owner: "macOS", title: title))
        }
        return out.sorted { $0.title < $1.title }
    }

    static let symbolicTitles: [Int: String] = [
        7: L("Move focus to the menu bar"), 8: L("Move focus to the Dock"), 28: L("Screenshot of the screen"),
        29: L("Copy a screenshot of the screen"), 30: L("Screenshot of an area"), 31: L("Copy a screenshot of an area"),
        32: L("Mission Control"), 33: L("Application windows"), 36: L("Show Desktop"), 52: L("Show or hide the Dock"),
        60: L("Select the previous input source"), 61: L("Select the next input source"), 64: L("Spotlight"),
        65: L("Finder search window"), 79: L("Move left a space"), 81: L("Move right a space"), 184: L("Screenshot and recording options"),
    ]

    public static func keyName(_ code: UInt16) -> String {
        switch code {
        case 49: return "Space"; case 36: return "↩"; case 48: return "Tab"; case 53: return "⎋"; case 51: return "⌫"
        case 123: return "←"; case 124: return "→"; case 125: return "↓"; case 126: return "↑"
        case 122: return "F1"; case 120: return "F2"; case 99: return "F3"; case 118: return "F4"; case 96: return "F5"
        case 97: return "F6"; case 98: return "F7"; case 100: return "F8"; case 101: return "F9"; case 109: return "F10"
        case 103: return "F11"; case 111: return "F12"
        default: return "#\(code)"
        }
    }
}

/// Shortcuts used more than once, or taken by macOS.
public struct ShortcutConflict: Hashable, Sendable, Identifiable {
    public var shortcut: Shortcut
    public var commands: [ShortcutCommand]
    public var reserved: [ReservedShortcut]
    public var id: String { shortcut.keysID }
}

public enum ShortcutConflicts {
    /// Groups the commands' shortcuts by keys; a group is a conflict when two commands share keys or one meets a
    /// reserved shortcut. Ignored entries ("<keys>|<command id>") drop out; a group left with one command and no
    /// reserved owner is no conflict.
    public static func find(_ commands: [ShortcutCommand], settings s: AppSettings, reserved: [ReservedShortcut]) -> [ShortcutConflict] {
        var byKeys: [String: (Shortcut, [ShortcutCommand])] = [:]
        for c in commands {
            guard let sc = c.current(in: s) else { continue }
            if s.ignoredConflicts.contains("\(sc.keysID)|\(c.id)") { continue }
            byKeys[sc.keysID, default: (sc, [])].1.append(c)
        }
        var out: [ShortcutConflict] = []
        for (keys, (sc, cmds)) in byKeys {
            let res = reserved.filter { $0.shortcut.keysID == keys }
            if cmds.count > 1 || !res.isEmpty { out.append(ShortcutConflict(shortcut: sc, commands: cmds, reserved: res)) }
        }
        return out.sorted { $0.shortcut.display < $1.shortcut.display }
    }

    /// What the shortcut field says about a shortcut picked for `command`.
    public static func clash(for sc: Shortcut, command: ShortcutCommand, among commands: [ShortcutCommand],
                             settings s: AppSettings, reserved: [ReservedShortcut]) -> String? {
        if let other = commands.first(where: { $0.id != command.id && $0.current(in: s)?.sameKeys(as: sc) == true }) {
            return Lf(L("Used by another tool: %@"), other.title)
        }
        if let r = reserved.first(where: { $0.shortcut.sameKeys(as: sc) }) {
            return r.owner == "macOS" ? Lf(L("Used by a macOS shortcut: %@"), r.title)
                : Lf(L("Used by %@: %@"), r.owner, r.title)
        }
        return nil
    }

    public static func countText(_ n: Int) -> String {
        n == 0 ? L("No conflicts") : n == 1 ? L("1 conflict") : Lf(L("%d conflicts"), n)
    }
}
