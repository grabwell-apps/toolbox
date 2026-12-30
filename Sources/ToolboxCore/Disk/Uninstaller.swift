import Foundation

/// Something that can be removed with its leftovers: an app, a widget or a plug-in.
public struct RemovableItem: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case app, widget, preferencePane, quickLook, spotlight, screenSaver, internetPlugin, mailPlugin, audioPlugin, inputMethod, service,
             contextMenu, driverExtension, framework, appExtension, dynamicLibrary, colorPicker
        public var title: String {
            switch self {
            case .app: return L("App")
            case .widget: return L("Widget")
            case .preferencePane: return L("Settings pane")
            case .quickLook: return L("Quick Look plug-in")
            case .spotlight: return L("Spotlight importer")
            case .screenSaver: return L("Screen saver")
            case .internetPlugin: return L("Internet plug-in")
            case .mailPlugin: return L("Mail plug-in")
            case .audioPlugin: return L("Audio plug-in")
            case .inputMethod: return L("Input method")
            case .service: return L("Service")
            case .contextMenu: return L("Contextual menu item")
            case .driverExtension: return L("Driver")
            case .framework: return L("Framework")
            case .appExtension: return L("App extension")
            case .dynamicLibrary: return L("Library")
            case .colorPicker: return L("Colour picker")
            }
        }
        /// Shown under Applications, Widgets or Plug-ins in the list.
        public var listGroup: Int { self == .app ? 0 : self == .widget ? 1 : 2 }
    }
    public var path: String
    public var name: String
    public var kind: Kind
    public var bundleID: String
    public var version: String
    public var size: Int64 = 0
    public var lastUsed: Date?
    public var fromAppStore = false
    public var is32BitOnly = false
    public var teamID = ""
    /// Unsigned, ad-hoc signed or with a broken signature.
    public var suspicious = false
    /// For a widget: the app it lives in (it goes away with that app).
    public var appPath = ""
    public init(path: String, name: String, kind: Kind, bundleID: String, version: String) {
        self.path = path; self.name = name; self.kind = kind; self.bundleID = bundleID; self.version = version
    }
    public var id: String { path }

    /// What kind a dropped item is, or why it is refused.
    public static func kind(ofPath path: String) -> Result<Kind, Refused> {
        let ext = (path as NSString).pathExtension.lowercased()
        let name = (path as NSString).lastPathComponent
        switch ext {
        case "app": return path.contains("/Input Methods/") ? .success(.inputMethod) : .success(.app)
        case "wdgt": return .success(.widget)
        case "prefpane": return .success(.preferencePane)
        case "qlgenerator": return .success(.quickLook)
        case "mdimporter": return .success(.spotlight)
        case "saver": return .success(.screenSaver)
        case "plugin", "webplugin": return path.contains("/Internet Plug-Ins/") ? .success(.internetPlugin) : .success(.contextMenu)
        case "mailbundle": return .success(.mailPlugin)
        case "component", "vst", "vst3", "aaxplugin": return .success(.audioPlugin)
        case "service": return .success(.service)
        case "dext", "kext": return .success(.driverExtension)
        case "framework": return .success(.framework)
        case "appex": return .success(name.lowercased().contains("widget") ? .widget : .appExtension)
        case "dylib": return .success(.dynamicLibrary)
        case "colorpicker": return .success(.colorPicker)
        case "bundle": return path.contains("/Mail/Bundles/") ? .success(.mailPlugin) : .success(.contextMenu)
        case "":
            return .failure(Refused(name: name, reason: L("Folders and documents can't be removed here: only apps, widgets and plug-ins.")))
        case "dmg", "iso", "pkg", "mpkg":
            return .failure(Refused(name: name, reason: L("This is an installer or disk image, not an installed app. Move it to the Trash in Finder.")))
        default:
            return .failure(Refused(name: name, reason: Lf(L("A .%@ file isn't an app, widget or plug-in."), ext)))
        }
    }

    public struct Refused: Error, Equatable, Sendable {
        public var name: String
        public var reason: String
        public var message: String { Lf(L("“%@” can't be removed here. %@"), name, reason) }
    }

    /// Reads a bundle's Info.plist (name, id, version).
    public static func read(_ path: String) -> Result<RemovableItem, Refused> {
        switch kind(ofPath: path) {
        case .failure(let r): return .failure(r)
        case .success(let k):
            let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist") as? [String: Any] ?? NSDictionary(contentsOfFile: path + "/Info.plist") as? [String: Any] ?? [:]
            let bid = info["CFBundleIdentifier"] as? String ?? ""
            let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let version = info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String ?? ""
            var item = RemovableItem(path: path, name: name, kind: k, bundleID: bid, version: version)
            item.fromAppStore = FileManager.default.fileExists(atPath: path + "/Contents/_MASReceipt/receipt")
            if let exe = info["CFBundleExecutable"] as? String { item.is32BitOnly = MachO.is32BitOnly(path + "/Contents/MacOS/" + exe) }
            return .success(item)
        }
    }
}

/// Reading the processor types in a program file (header only).
public enum MachO {
    public static func is32BitOnly(_ path: String) -> Bool {
        guard let h = FileHandle(forReadingAtPath: path), let d = try? h.read(upToCount: 4096), d.count >= 8 else { return false }
        try? h.close()
        let magic = d.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        switch magic {
        case 0xfeedface, 0xcefaedfe: return true            // 32-bit thin
        case 0xfeedfacf, 0xcffaedfe: return false           // 64-bit thin
        case 0xcafebabe, 0xbebafeca:                         // universal: 64-bit if any slice has the 64-bit flag
            let n = Int(UInt32(bigEndian: d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }))
            for i in 0..<min(n, 20) {
                let off = 8 + i * 20
                guard off + 4 <= d.count else { break }
                let cpu = UInt32(bigEndian: d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: off, as: UInt32.self) })
                if cpu & 0x0100_0000 != 0 { return false }
            }
            return n > 0
        default: return false
        }
    }
}

/// One related file found for an item.
public struct Leftover: Codable, Equatable, Sendable, Identifiable {
    public enum Group: String, Codable, CaseIterable, Sendable {
        case bundle, support, caches, preferences, containers, logs, savedState, webData, launchItems, helpers, receipts, plugins, other, diskImage
        public var title: String {
            switch self {
            case .bundle: return L("The item itself")
            case .support: return L("Application support")
            case .caches: return L("Caches")
            case .preferences: return L("Preferences")
            case .containers: return L("Containers")
            case .logs: return L("Logs")
            case .savedState: return L("Saved window state")
            case .webData: return L("Web data and cookies")
            case .launchItems: return L("Background items")
            case .helpers: return L("Helper tools")
            case .receipts: return L("Installer receipts")
            case .plugins: return L("Plug-ins")
            case .other: return L("Other")
            case .diskImage: return L("Disk image")
            }
        }
    }
    public var id: String { path }
    public var path: String
    public var group: Group
    public var size: Int64
    /// Rows that can't be ticked (protected by macOS).
    public var selectable = true
    public var selected = true
    public var needsAdmin = false
    /// A launch agent or daemon: stopped before it goes to the Trash.
    public var launchLabel: String?
    public var isDaemon = false
    /// Holds the user's own data (warned before removal).
    public var userData = false
    /// Found by name only (could rarely belong to something else).
    public var byNameOnly = false
    public init(path: String, group: Group, size: Int64) { self.path = path; self.group = group; self.size = size }
}

/// Finds an item's related files in the Library folders, by bundle id first and by name where that is safe.
public struct LeftoverFinder {
    public var roots: CleanerRoots
    public var allowPath: (String) -> Bool = { _ in true }
    public var isWritable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: ($0 as NSString).deletingLastPathComponent) }
    public init(roots: CleanerRoots) { self.roots = roots }

    struct Place { let template: String; let group: Leftover.Group; let byName: Bool; let system: Bool }
    static let places: [Place] = [
        Place(template: "~/Library/Application Support", group: .support, byName: true, system: false),
        Place(template: "~/Library/Caches", group: .caches, byName: true, system: false),
        Place(template: "~/Library/Preferences", group: .preferences, byName: false, system: false),
        Place(template: "~/Library/Preferences/ByHost", group: .preferences, byName: false, system: false),
        Place(template: "~/Library/Containers", group: .containers, byName: false, system: false),
        Place(template: "~/Library/Group Containers", group: .containers, byName: false, system: false),
        Place(template: "~/Library/Application Scripts", group: .containers, byName: false, system: false),
        Place(template: "~/Library/Logs", group: .logs, byName: true, system: false),
        Place(template: "~/Library/Saved Application State", group: .savedState, byName: false, system: false),
        Place(template: "~/Library/HTTPStorages", group: .webData, byName: false, system: false),
        Place(template: "~/Library/WebKit", group: .webData, byName: false, system: false),
        Place(template: "~/Library/Cookies", group: .webData, byName: false, system: false),
        Place(template: "~/Library/LaunchAgents", group: .launchItems, byName: false, system: false),
        Place(template: "/Library/Application Support", group: .support, byName: true, system: true),
        Place(template: "/Library/Caches", group: .caches, byName: false, system: true),
        Place(template: "/Library/Preferences", group: .preferences, byName: false, system: true),
        Place(template: "/Library/LaunchAgents", group: .launchItems, byName: false, system: true),
        Place(template: "/Library/LaunchDaemons", group: .launchItems, byName: false, system: true),
        Place(template: "/Library/PrivilegedHelperTools", group: .helpers, byName: false, system: true),
        Place(template: "/Library/Logs", group: .logs, byName: true, system: true),
        Place(template: "/private/var/db/receipts", group: .receipts, byName: false, system: true),
    ]

    /// Names too generic to search by (a folder called "Utilities" could belong to anything).
    static let genericNames: Set<String> = ["utilities", "app", "apps", "helper", "update", "updater", "support", "tools", "data", "cache", "logs", "settings", "preferences", "plugins", "default"]

    public func find(_ item: RemovableItem, userDataApps: [UserDataApp] = UserDataApp.builtIn) -> [Leftover] {
        var out: [Leftover] = [Leftover(path: item.path, group: .bundle, size: JunkScanner.size(item.path))]
        out[0].needsAdmin = !isWritable(item.path)
        let bid = item.bundleID.lowercased()
        let name = item.name.lowercased()
        let nameUsable = name.count >= 4 && !LeftoverFinder.genericNames.contains(name)
        var seen: Set<String> = [item.path]
        for place in LeftoverFinder.places {
            let folder = roots.expand(place.template)
            guard allowPath(folder), let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            for n in names {
                let ln = n.lowercased()
                var hit = false, byName = false
                if !bid.isEmpty {
                    let stem = ln.hasSuffix(".plist") ? String(ln.dropLast(6)) : ln.hasSuffix(".savedstate") ? String(ln.dropLast(11)) : ln.hasSuffix(".binarycookies") ? String(ln.dropLast(14)) : ln
                    if stem == bid || stem.hasPrefix(bid + ".") { hit = true }
                    // Group containers are named <team id>.<bundle id> or group.<bundle id>.
                    if place.template.hasSuffix("Group Containers") && (stem.hasSuffix("." + bid) || stem == "group." + bid) { hit = true }
                    if place.group == .receipts && stem.hasPrefix(bid) { hit = true }
                }
                if !hit && place.byName && nameUsable && ln == name { hit = true; byName = true }
                guard hit else { continue }
                let p = folder + "/" + n
                guard seen.insert(p).inserted else { continue }
                var l = Leftover(path: p, group: place.group, size: JunkScanner.size(p))
                l.byNameOnly = byName
                l.needsAdmin = place.system || !isWritable(p)
                if place.group == .launchItems {
                    l.launchLabel = JunkScanner.launchLabel(p) ?? (n as NSString).deletingPathExtension
                    l.isDaemon = place.template.hasSuffix("LaunchDaemons")
                }
                if userDataApps.contains(where: { $0.matches(bundleID: item.bundleID, folder: p) }) { l.userData = true; l.selected = false }
                out.append(l)
            }
        }
        return out
    }
}

/// Apps whose folders hold the user's own data (vaults, libraries, databases): removing them asks first, and their
/// folders start unticked. Our own list, plus any support folder that looks like a document library.
public struct UserDataApp: Codable, Equatable, Sendable {
    public var bundlePrefix: String
    public var folderNames: [String]
    public init(_ bundlePrefix: String, _ folderNames: [String]) { self.bundlePrefix = bundlePrefix; self.folderNames = folderNames }

    public func matches(bundleID: String, folder: String) -> Bool {
        guard !bundlePrefix.isEmpty, bundleID.lowercased().hasPrefix(bundlePrefix.lowercased()) else { return false }
        let leaf = (folder as NSString).lastPathComponent
        return folderNames.isEmpty || folderNames.contains { leaf.localizedCaseInsensitiveContains($0) } || folder.contains("/Group Containers/") || folder.contains("/Application Support/")
    }

    public static let builtIn: [UserDataApp] = [
        UserDataApp("com.1password", []), UserDataApp("com.agilebits", []), UserDataApp("com.devon-technologies", []),
        UserDataApp("com.bloombuilt.dayone", []), UserDataApp("net.shinyfrog.bear", []), UserDataApp("md.obsidian", []),
        UserDataApp("com.culturedcode.ThingsMac", []), UserDataApp("com.omnigroup.OmniFocus", []), UserDataApp("com.apple.iBooksX", []),
        UserDataApp("com.lukilabs.lukiapp", []), UserDataApp("com.flexibits.fantastical", []), UserDataApp("com.microsoft.Outlook", []),
        UserDataApp("org.mozilla.thunderbird", []), UserDataApp("com.bitwarden", []), UserDataApp("com.keepassxc", []),
        UserDataApp("com.zotero", []), UserDataApp("com.literatureandlatte.scrivener", []), UserDataApp("com.ulyssesapp", []),
    ]

    /// A folder with many documents in it looks like a library the user made.
    public static func looksLikeLibrary(documentCount: Int) -> Bool { documentCount >= 20 }
}

/// Why an item can't be removed.
public enum Protection: Equatable, Sendable {
    case system, userProtected, running, ourselves
    public var title: String {
        switch self {
        case .system: return L("Can't remove system apps")
        case .userProtected, .running: return L("Can't remove protected apps")
        case .ourselves: return L("This is Grabwell Toolbox itself")
        }
    }
    public var text: String {
        switch self {
        case .system: return L("This app is part of macOS and protected by it.")
        case .userProtected: return L("You can choose which apps are protected in the settings.")
        case .running: return L("It is open. Quit it first, or turn off “Protect open apps” in the settings.")
        case .ourselves: return L("Use Finder to move this app to the Trash.")
        }
    }

    public static func check(_ item: RemovableItem, protectedIDs: [String], protectRunning: Bool, running: Set<String>, ownID: String) -> Protection? {
        if item.path.hasPrefix("/System/") || (item.bundleID.hasPrefix("com.apple.") && item.path.hasPrefix("/Applications/") && !item.fromAppStore) { return .system }
        if item.bundleID == ownID && !ownID.isEmpty { return .ourselves }
        if protectedIDs.contains(item.bundleID) { return .userProtected }
        if protectRunning && running.contains(item.bundleID) { return .running }
        return nil
    }
}

/// Leftovers of apps that are already gone: reverse-DNS named Library items no installed app claims.
public enum OrphanFinder {
    public static func find(roots: CleanerRoots, installed: Set<String>, allowPath: (String) -> Bool = { _ in true }) -> [Leftover] {
        var out: [Leftover] = []
        let lowerInstalled = Set(installed.map { $0.lowercased() })
        let places: [(String, Leftover.Group)] = [("~/Library/Application Support", .support), ("~/Library/Caches", .caches), ("~/Library/Preferences", .preferences),
                                                  ("~/Library/Containers", .containers), ("~/Library/Saved Application State", .savedState), ("~/Library/HTTPStorages", .webData),
                                                  ("~/Library/Logs", .logs), ("~/Library/LaunchAgents", .launchItems)]
        for (t, g) in places {
            let folder = roots.expand(t)
            guard allowPath(folder), let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            for n in names {
                var stem = n.lowercased()
                for suf in [".plist", ".savedstate", ".binarycookies"] where stem.hasSuffix(suf) { stem = String(stem.dropLast(suf.count)) }
                let parts = stem.split(separator: ".")
                guard parts.count >= 3, ["com", "org", "net", "io", "app", "de", "co", "dev", "me"].contains(String(parts[0])) else { continue }
                if stem.hasPrefix("com.apple.") || stem.hasPrefix("app.grabwell.") { continue }
                // Claimed when an installed app's id equals it or is its start (helpers, plugins).
                if lowerInstalled.contains(where: { stem == $0 || stem.hasPrefix($0 + ".") || $0.hasPrefix(stem + ".") }) { continue }
                let p = folder + "/" + n
                var l = Leftover(path: p, group: g, size: JunkScanner.size(p))
                if g == .launchItems { l.launchLabel = JunkScanner.launchLabel(p) }
                out.append(l)
            }
        }
        return out.sorted { $0.size > $1.size }
    }
}

/// Should a trashed app be offered for leftover removal?
public enum TrashWatch {
    public enum Decision: Equatable, Sendable {
        case offer
        case ignore(String)
    }

    public static func decide(path: String, bundleID: String, uninstallerOpen: Bool, ownTrashing: Set<String>, installedElsewhere: Bool, watcherOn: Bool) -> Decision {
        guard watcherOn else { return .ignore("off") }
        guard (path as NSString).pathExtension.lowercased() == "app" else { return .ignore("not an app") }
        if ownTrashing.contains(path) || ownTrashing.contains((path as NSString).lastPathComponent) { return .ignore("trashed by us") }
        if uninstallerOpen { return .ignore("uninstaller open") }
        // An updater replaced it: the app is still installed.
        if installedElsewhere { return .ignore("still installed (update)") }
        if bundleID.isEmpty { return .ignore("no bundle id") }
        return .offer
    }
}

/// Filters for the app list.
public enum AppListFilter: String, Codable, CaseIterable, Sendable {
    case all, unused, bit32, suspicious, leftovers, appStore, otherSources, vendor
    public var title: String {
        switch self {
        case .all: return L("All")
        case .unused: return L("Not opened for six months")
        case .bit32: return L("32-bit (won't open)")
        case .suspicious: return L("Unsigned or damaged signature")
        case .leftovers: return L("Leftovers of removed apps")
        case .appStore: return L("From the App Store")
        case .otherSources: return L("From other sources")
        case .vendor: return L("By vendor")
        }
    }
    public func accepts(_ i: RemovableItem, now: Date = Date()) -> Bool {
        switch self {
        case .all, .leftovers, .vendor: return true
        case .unused: return i.lastUsed.map { now.timeIntervalSince($0) > 182 * 86400 } ?? false
        case .bit32: return i.is32BitOnly
        case .suspicious: return i.suspicious
        case .appStore: return i.fromAppStore
        case .otherSources: return !i.fromAppStore
        }
    }
    /// The vendor part of a bundle id ("com.example" of "com.example.App").
    public static func vendor(_ bundleID: String) -> String {
        let p = bundleID.split(separator: ".")
        return p.count >= 2 ? p.prefix(2).joined(separator: ".") : bundleID
    }
}

/// An uninstall as steps, so they can be shown, checked and undone.
public struct UninstallPlan: Equatable, Sendable {
    public var quitApp: String?
    /// Background items to stop first (`launchctl bootout`), user agents and (admin) daemons.
    public var stopAgents: [(label: String, path: String)]
    public var stopDaemons: [(label: String, path: String)]
    public var userItems: [String]
    public var adminItems: [String]
    public var warnUserData: [String]
    public var bytes: Int64

    public static func == (a: UninstallPlan, b: UninstallPlan) -> Bool {
        a.quitApp == b.quitApp && a.userItems == b.userItems && a.adminItems == b.adminItems && a.bytes == b.bytes
            && a.stopAgents.map(\.label) == b.stopAgents.map(\.label) && a.stopDaemons.map(\.label) == b.stopDaemons.map(\.label)
    }

    public static func make(_ item: RemovableItem, leftovers: [Leftover], running: Bool) -> UninstallPlan {
        let chosen = leftovers.filter { $0.selected && $0.selectable }
        return UninstallPlan(quitApp: running ? item.bundleID : nil,
                             stopAgents: chosen.filter { $0.launchLabel != nil && !$0.isDaemon }.map { ($0.launchLabel!, $0.path) },
                             stopDaemons: chosen.filter { $0.launchLabel != nil && $0.isDaemon }.map { ($0.launchLabel!, $0.path) },
                             userItems: chosen.filter { !$0.needsAdmin }.map(\.path),
                             adminItems: chosen.filter(\.needsAdmin).map(\.path),
                             warnUserData: chosen.filter(\.userData).map(\.path),
                             bytes: chosen.reduce(0) { $0 + $1.size })
    }

    /// The one administrator command for root-owned items: stop daemons, then move each item into the user's Trash
    /// (under a unique name), so Undo can put it back.
    public static func adminScript(daemons: [(label: String, path: String)], moves: [(from: String, to: String)], agentsUID: Int? = nil) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var parts: [String] = daemons.map { "/bin/launchctl bootout system " + q($0.path) + " 2>/dev/null" }
        parts += moves.map { "/bin/mv " + q($0.from) + " " + q($0.to) }
        return parts.joined(separator: "; ")
    }
}
