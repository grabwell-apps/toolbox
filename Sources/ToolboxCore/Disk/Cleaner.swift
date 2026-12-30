import Foundation

/// Where the cleaner and uninstaller look: the home folder and the system's top (tests pass a scratch folder for both).
public struct CleanerRoots: Equatable, Sendable {
    public var home: String
    public var system: String
    public var tmp: String
    public init(home: String, system: String = "", tmp: String = "") { self.home = home; self.system = system; self.tmp = tmp }
    public func expand(_ template: String) -> String {
        if template.hasPrefix("~/") { return home + template.dropFirst(1) }
        if template.hasPrefix("$TMPDIR") { return (tmp.isEmpty ? NSTemporaryDirectory() : tmp) + template.dropFirst(7) }
        if template.hasPrefix("/") { return system + template }
        return template
    }
}

/// A kind of junk, with the one-line reason shown next to it.
public struct JunkCategory: Equatable, Sendable, Identifiable {
    public enum ID: String, Codable, CaseIterable, Sendable {
        case userCaches, systemCaches, userLogs, systemLogs, temporaryFiles, brokenPreferences, brokenLoginItems, xcodeJunk,
             iosBackups, iosUpdates, mailDownloads, trash, aiClutter, oldUpdates, deletedUsers, languages, architectures, documentVersions
    }
    public var id: ID
    public var name: String
    public var reason: String
    /// Folder templates (`~/…` in the home folder, `/…` on the system).
    public var locations: [String]
    /// What goes: each item inside the folders, or only files older than `olderThanDays`.
    public var olderThanDays: Int
    public var needsAdmin: Bool
    public var onByDefault: Bool
    /// A strong warning shown before cleaning (projects may break, backups lost…).
    public var warning: String
    /// Listed with the reason it isn't offered (removing parts of signed apps breaks them).
    public var reportOnly: Bool

    public static let all: [JunkCategory] = [
        JunkCategory(id: .userCaches, name: L("User caches"), reason: L("Apps rebuild their caches when needed; they only make the first start after cleaning a little slower."),
                     locations: ["~/Library/Caches"], olderThanDays: 0, needsAdmin: false, onByDefault: true, warning: "", reportOnly: false),
        JunkCategory(id: .systemCaches, name: L("System caches"), reason: L("Caches shared by all users; macOS rebuilds them. Needs the administrator password."),
                     locations: ["/Library/Caches"], olderThanDays: 0, needsAdmin: true, onByDefault: false, warning: "", reportOnly: false),
        JunkCategory(id: .userLogs, name: L("User logs"), reason: L("Activity records apps write for troubleshooting; old ones are rarely read."),
                     locations: ["~/Library/Logs"], olderThanDays: 7, needsAdmin: false, onByDefault: true, warning: "", reportOnly: false),
        JunkCategory(id: .systemLogs, name: L("System logs"), reason: L("System activity records older than a week. Needs the administrator password."),
                     locations: ["/Library/Logs", "/private/var/log"], olderThanDays: 7, needsAdmin: true, onByDefault: false, warning: "", reportOnly: false),
        JunkCategory(id: .temporaryFiles, name: L("Temporary files"), reason: L("Files apps left in temporary folders more than three days ago."),
                     locations: ["$TMPDIR", "~/Library/Caches/TemporaryItems"], olderThanDays: 3, needsAdmin: false, onByDefault: true, warning: "", reportOnly: false),
        JunkCategory(id: .brokenPreferences, name: L("Damaged preference files"), reason: L("Settings files that can't be read any more; the app makes a fresh one."),
                     locations: ["~/Library/Preferences"], olderThanDays: 0, needsAdmin: false, onByDefault: true, warning: "", reportOnly: false),
        JunkCategory(id: .brokenLoginItems, name: L("Broken launch items"), reason: L("Background items whose program no longer exists; they fail at every login."),
                     locations: ["~/Library/LaunchAgents"], olderThanDays: 0, needsAdmin: false, onByDefault: true, warning: "", reportOnly: false),
        JunkCategory(id: .xcodeJunk, name: L("Xcode junk"), reason: L("Build products, old device support files and simulator caches; Xcode makes them again."),
                     locations: ["~/Library/Developer/Xcode/DerivedData", "~/Library/Developer/Xcode/iOS DeviceSupport", "~/Library/Developer/CoreSimulator/Caches"],
                     olderThanDays: 0, needsAdmin: false, onByDefault: false, warning: "", reportOnly: false),
        JunkCategory(id: .iosBackups, name: L("iPhone and iPad backups"), reason: L("Device backups made by Finder. Only remove those you no longer need."),
                     locations: ["~/Library/Application Support/MobileSync/Backup"], olderThanDays: 0, needsAdmin: false, onByDefault: false,
                     warning: L("A removed backup can't be used to restore a device."), reportOnly: false),
        JunkCategory(id: .iosUpdates, name: L("iOS update files"), reason: L("Downloaded device software updates; Finder downloads them again when needed."),
                     locations: ["~/Library/iTunes/iPhone Software Updates", "~/Library/iTunes/iPad Software Updates"], olderThanDays: 0, needsAdmin: false, onByDefault: true, warning: "", reportOnly: false),
        JunkCategory(id: .mailDownloads, name: L("Mail attachments"), reason: L("Local copies of attachments you opened in Mail; the originals stay in your mailbox. Edited files are kept."),
                     locations: ["~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", "~/Library/Mail Downloads"], olderThanDays: 0, needsAdmin: false, onByDefault: false, warning: "", reportOnly: false),
        JunkCategory(id: .trash, name: L("Trash"), reason: L("Items already in the Trash. Emptying it can't be undone."),
                     locations: ["~/.Trash"], olderThanDays: 0, needsAdmin: false, onByDefault: false, warning: L("Emptying the Trash can't be undone."), reportOnly: false),
        JunkCategory(id: .aiClutter, name: L("AI tools' caches and models"), reason: L("Downloaded language models and AI tool caches (Ollama, LM Studio, Hugging Face)."),
                     locations: ["~/.ollama/models", "~/.cache/lm-studio", "~/.lmstudio/models", "~/.cache/huggingface"], olderThanDays: 0, needsAdmin: false, onByDefault: false,
                     warning: L("Projects that use these models will have to download them again, and may not work offline."), reportOnly: false),
        JunkCategory(id: .oldUpdates, name: L("Old software updates"), reason: L("Installer files of updates already installed. Needs the administrator password."),
                     locations: ["/Library/Updates"], olderThanDays: 0, needsAdmin: true, onByDefault: false, warning: "", reportOnly: false),
        JunkCategory(id: .deletedUsers, name: L("Deleted users' files"), reason: L("Disk images macOS keeps of user accounts that were deleted. Needs the administrator password."),
                     locations: ["/Users/Deleted Users"], olderThanDays: 0, needsAdmin: true, onByDefault: false, warning: L("A deleted user's files can't be recovered afterwards."), reportOnly: false),
        JunkCategory(id: .languages, name: L("Unused languages in apps"), reason: L("Not offered: removing parts of a signed app breaks its signature and can stop it from opening."),
                     locations: [], olderThanDays: 0, needsAdmin: false, onByDefault: false, warning: "", reportOnly: true),
        JunkCategory(id: .architectures, name: L("Extra processor types in apps"), reason: L("Not offered: stripping a signed app breaks its signature and can stop it from opening."),
                     locations: [], olderThanDays: 0, needsAdmin: false, onByDefault: false, warning: "", reportOnly: true),
        JunkCategory(id: .documentVersions, name: L("Old document versions"), reason: L("Not offered: macOS manages them itself and removes old ones when space is short; deleting the store by hand can damage it."),
                     locations: [], olderThanDays: 0, needsAdmin: false, onByDefault: false, warning: "", reportOnly: true),
    ]

    public static func category(_ id: ID) -> JunkCategory { all.first { $0.id == id }! }
}

/// One thing the cleaner found.
public struct JunkItem: Codable, Equatable, Sendable, Identifiable {
    public var id: String { path }
    public var path: String
    public var size: Int64
    public var modified: Date?
    /// Bundle id of the app the item belongs to, when the name says so (for "quit apps holding files").
    public var owner: String
    public init(path: String, size: Int64, modified: Date? = nil, owner: String = "") { self.path = path; self.size = size; self.modified = modified; self.owner = owner }
}

public struct JunkResult: Equatable, Sendable {
    public var category: JunkCategory.ID
    public var items: [JunkItem]
    public var unreadable: [SpaceProblem] = []
    public var bytes: Int64 { items.reduce(0) { $0 + $1.size } }
}

/// Finds junk. Reads names, sizes and dates only; for broken preferences and launch items it reads those small files.
public final class JunkScanner {
    public var roots: CleanerRoots
    public var allowPath: (String) -> Bool = { _ in true }
    public var ignore: [String: [String]] = [:]
    public var now = Date()
    public var exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    public var isCancelled: () -> Bool = { false }
    public init(roots: CleanerRoots) { self.roots = roots }

    public func scan(_ ids: [JunkCategory.ID]) -> [JunkResult] {
        ids.map { scan(JunkCategory.category($0)) }
    }

    public func scan(_ c: JunkCategory) -> JunkResult {
        var r = JunkResult(category: c.id, items: [])
        guard !c.reportOnly else { return r }
        let ignored = Set(ignore[c.id.rawValue] ?? [])
        for t in c.locations {
            if isCancelled() { break }
            let folder = roots.expand(t)
            guard allowPath(folder) else { continue }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else { continue }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else {
                r.unreadable.append(SpaceProblem(path: folder, reason: SpaceProblem.reason(errno: EACCES)))
                continue
            }
            for n in names.sorted() where n != ".DS_Store" && n != ".localized" {
                let p = folder + "/" + n
                if ignored.contains(p) { continue }
                switch c.id {
                case .brokenPreferences:
                    guard n.hasSuffix(".plist"), !JunkScanner.plistReadable(p) else { continue }
                    r.items.append(JunkItem(path: p, size: JunkScanner.size(p), modified: JunkScanner.modified(p), owner: String(n.dropLast(6))))
                case .brokenLoginItems:
                    guard n.hasSuffix(".plist"), let prog = JunkScanner.launchProgram(p), !exists(roots.expand(prog)) && !exists(prog) else { continue }
                    r.items.append(JunkItem(path: p, size: JunkScanner.size(p), modified: JunkScanner.modified(p)))
                default:
                    if c.id == .mailDownloads && JunkScanner.wasEdited(p) { continue }
                    if c.olderThanDays > 0 {
                        // Only files and folders untouched for that long (a folder counts by its newest item).
                        let m = JunkScanner.newest(p)
                        guard let m, now.timeIntervalSince(m) > Double(c.olderThanDays) * 86400 else { continue }
                        r.items.append(JunkItem(path: p, size: JunkScanner.size(p), modified: m, owner: JunkScanner.owner(n)))
                    } else {
                        let s = JunkScanner.size(p)
                        guard s > 0 || c.id == .trash else { continue }
                        r.items.append(JunkItem(path: p, size: s, modified: JunkScanner.modified(p), owner: JunkScanner.owner(n)))
                    }
                }
            }
        }
        r.items.sort { $0.size > $1.size }
        return r
    }

    /// Space on disk of a file or folder (symbolic links not followed).
    public static func size(_ path: String) -> Int64 {
        guard let e = SpaceReader.entry(path) else { return 0 }
        if e.kind != .folder { return e.allocated }
        var total: Int64 = 0
        var stack = [path]
        var extended = false
        var seen = Set<SpaceScanner.FileKey>()
        while let f = stack.popLast() {
            SpaceReader.read(f, extended: &extended) { x in
                switch x.kind {
                case .folder: stack.append(f + "/" + x.name)
                case .file, .symlink, .other:
                    if x.linkCount > 1 && !seen.insert(SpaceScanner.FileKey(device: x.device, id: x.fileID)).inserted { return }
                    total += x.allocated
                }
            }
        }
        return total
    }

    static func modified(_ path: String) -> Date? { (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date }

    /// Newest modification date of a file or of anything in a folder.
    static func newest(_ path: String) -> Date? {
        guard let e = SpaceReader.entry(path) else { return nil }
        var best = e.modified
        if e.kind == .folder {
            var stack = [path]
            var extended = false
            while let f = stack.popLast() {
                SpaceReader.read(f, extended: &extended) { x in
                    if x.modified > best { best = x.modified }
                    if x.kind == .folder { stack.append(f + "/" + x.name) }
                }
            }
        }
        return Date(timeIntervalSinceReferenceDate: Double(best))
    }

    /// Changed more than a minute after it arrived (an attachment the user edited: kept).
    static func wasEdited(_ path: String) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: path), let c = a[.creationDate] as? Date, let n = newest(path) else { return false }
        return n.timeIntervalSince(c) > 60
    }

    static func plistReadable(_ path: String) -> Bool {
        guard let d = FileManager.default.contents(atPath: path) else { return true }   // unreadable ≠ damaged
        if d.isEmpty { return false }
        return (try? PropertyListSerialization.propertyList(from: d, format: nil)) != nil
    }

    /// The program a launch item runs (Program, or the first ProgramArguments entry).
    public static func launchProgram(_ path: String) -> String? {
        guard let d = FileManager.default.contents(atPath: path),
              let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return nil }
        if let prog = p["Program"] as? String { return prog }
        if let args = p["ProgramArguments"] as? [String], let first = args.first, first.hasPrefix("/") || first.hasPrefix("~") { return first }
        return nil
    }

    public static func launchLabel(_ path: String) -> String? {
        guard let d = FileManager.default.contents(atPath: path),
              let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return nil }
        return p["Label"] as? String
    }

    /// A reverse-DNS name in a cache folder is the bundle id of the app that owns it.
    static func owner(_ name: String) -> String {
        let parts = name.split(separator: ".")
        return parts.count >= 3 && ["com", "org", "net", "io", "app", "de", "co", "dev", "me"].contains(String(parts[0])) ? name : ""
    }
}

/// Large and old files.
public struct LargeOldFilter: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case all, archives, audio, documents, images, videos, other
        public var title: String {
            switch self { case .all: return L("All kinds"); case .archives: return L("Archives"); case .audio: return L("Audio"); case .documents: return L("Documents"); case .images: return L("Pictures"); case .videos: return L("Videos"); case .other: return L("Other") }
        }
        func accepts(_ k: FileKind) -> Bool {
            switch self {
            case .all: return true
            case .archives: return k == .archives || k == .diskImages
            case .audio: return k == .audio
            case .documents: return k == .documents
            case .images: return k == .pictures
            case .videos: return k == .videos
            case .other: return ![.archives, .diskImages, .audio, .documents, .pictures, .videos].contains(k)
            }
        }
    }
    public enum SizeBand: String, Codable, CaseIterable, Sendable { case over50MB, over100MB, over500MB, over1GB, over5GB
        public var bytes: Int64 { switch self { case .over50MB: return 50_000_000; case .over100MB: return 100_000_000; case .over500MB: return 500_000_000; case .over1GB: return 1_000_000_000; case .over5GB: return 5_000_000_000 } }
        public var title: String { switch self { case .over50MB: return L("Over 50 MB"); case .over100MB: return L("Over 100 MB"); case .over500MB: return L("Over 500 MB"); case .over1GB: return L("Over 1 GB"); case .over5GB: return L("Over 5 GB") } }
    }
    public enum Age: String, Codable, CaseIterable, Sendable { case any, week, month, threeMonths, sixMonths, year
        public var days: Int { switch self { case .any: return 0; case .week: return 7; case .month: return 30; case .threeMonths: return 91; case .sixMonths: return 182; case .year: return 365 } }
        public var title: String { switch self { case .any: return L("Any time"); case .week: return L("Not opened for a week"); case .month: return L("Not opened for a month"); case .threeMonths: return L("Not opened for 3 months"); case .sixMonths: return L("Not opened for 6 months"); case .year: return L("Not opened for a year") } }
    }
    public var kind: Kind = .all
    public var size: SizeBand = .over100MB
    public var age: Age = .any
    public init() {}

    public func accepts(name: String, size s: Int64, lastOpened: Date?, now: Date = Date()) -> Bool {
        guard s >= size.bytes, kind.accepts(FileKind.of(name: name)) else { return false }
        if age.days > 0, let d = lastOpened, now.timeIntervalSince(d) < Double(age.days) * 86400 { return false }
        return true
    }
}

/// Where a download came from: the "where from" record and the quarantine mark macOS keeps on downloaded files.
public enum DownloadOrigin {
    /// The app named in a quarantine value such as `0083;6763f0a2;Safari;9C1F…`.
    public static func app(quarantine: String) -> String? {
        let parts = quarantine.split(separator: ";", omittingEmptySubsequences: false)
        guard parts.count >= 3, !parts[2].isEmpty else { return nil }
        return String(parts[2])
    }

    /// Web addresses from the binary property list macOS stores as "where from".
    public static func urls(whereFroms data: Data) -> [String] {
        (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String]) ?? []
    }

    /// A group name: the downloading app, else the site, else "Unknown".
    public static func group(quarantine: String?, whereFroms: [String]) -> String {
        if let q = quarantine, let a = app(quarantine: q) { return a }
        if let u = whereFroms.first, let h = URL(string: u)?.host { return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
        return L("Unknown source")
    }
}

/// Upkeep tasks; most run system tools as root, so one administrator prompt covers the chosen ones.
public struct MaintenanceTask: Equatable, Sendable, Identifiable {
    public enum ID: String, Codable, CaseIterable, Sendable { case freeRAM, freePurgeable, thinSnapshots, flushDNS, reindexSpotlight, periodic, mailIndex, permissions }
    public var id: ID
    public var name: String
    public var reason: String
    /// The shell command (nil = not offered, `reason` says why).
    public var command: String?
    public var needsAdmin: Bool

    public static let all: [MaintenanceTask] = [
        MaintenanceTask(id: .freeRAM, name: L("Free up memory"), reason: L("Asks macOS to drop cached files from memory. Apps may feel slower for a moment while it fills again."), command: "/usr/sbin/purge", needsAdmin: true),
        MaintenanceTask(id: .freePurgeable, name: L("Free up purgeable space"), reason: L("Thins local snapshots so macOS hands back purgeable space now instead of later. Experimental: some space usually remains."), command: "/usr/bin/tmutil thinlocalsnapshots / 999999999999 4", needsAdmin: true),
        MaintenanceTask(id: .thinSnapshots, name: L("Thin Time Machine snapshots"), reason: L("Removes older local snapshots; Time Machine backups on your backup disk are not touched."), command: "/usr/bin/tmutil thinlocalsnapshots / 10000000000 4", needsAdmin: true),
        MaintenanceTask(id: .flushDNS, name: L("Flush the DNS cache"), reason: L("Forgets remembered web addresses; helps when a site moved or doesn't load."), command: "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder", needsAdmin: true),
        MaintenanceTask(id: .reindexSpotlight, name: L("Rebuild the Spotlight index"), reason: L("Spotlight indexes the startup disk again (takes a while; search results are incomplete until it finishes)."), command: "/usr/bin/mdutil -E /", needsAdmin: true),
        MaintenanceTask(id: .periodic, name: L("Run maintenance scripts"), reason: L("The daily, weekly and monthly upkeep scripts, where this macOS still has them."), command: "/usr/sbin/periodic daily weekly monthly", needsAdmin: true),
        MaintenanceTask(id: .mailIndex, name: L("Speed up Mail"), reason: L("Not offered: rebuilding Mail's index means deleting its database by hand; use Mailbox › Rebuild in Mail instead."), command: nil, needsAdmin: false),
        MaintenanceTask(id: .permissions, name: L("Repair disk permissions"), reason: L("Not offered: macOS protects its own files and has not needed this since 2015 (OS X El Capitan)."), command: nil, needsAdmin: false),
    ]

    /// One command line for the chosen tasks (one password prompt).
    public static func script(_ ids: [ID], hasPeriodic: Bool) -> String? {
        let parts = all.filter { ids.contains($0.id) && $0.command != nil && ($0.id != .periodic || hasPeriodic) }.map { $0.command! }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }
}

/// A short recommendation with a one-click action.
public struct CleanerSuggestion: Equatable, Sendable, Identifiable {
    public enum Action: String, Sendable { case emptyTrash, reviewApps, cleanCaches, reviewDownloads, deleteSnapshots, findDuplicates }
    public var id: Action { action }
    public var text: String
    public var action: Action

    public static func make(trashBytes: Int64, cachesBytes: Int64, unusedApps: Int, oldDownloads: Int, snapshots: Int, style: SizeStyle = .decimal) -> [CleanerSuggestion] {
        var out: [CleanerSuggestion] = []
        if trashBytes > 1_000_000_000 { out.append(CleanerSuggestion(text: Lf(L("The Trash holds %@. Empty it?"), SizeText.format(trashBytes, style: style)), action: .emptyTrash)) }
        if cachesBytes > 2_000_000_000 { out.append(CleanerSuggestion(text: Lf(L("Caches take %@. Clean them?"), SizeText.format(cachesBytes, style: style)), action: .cleanCaches)) }
        if unusedApps > 0 { out.append(CleanerSuggestion(text: Lf(L("%d apps haven't been opened for six months."), unusedApps), action: .reviewApps)) }
        if oldDownloads > 10 { out.append(CleanerSuggestion(text: Lf(L("%d downloads are older than three months."), oldDownloads), action: .reviewDownloads)) }
        if snapshots > 0 { out.append(CleanerSuggestion(text: Lf(L("%d local snapshots hold deleted files."), snapshots), action: .deleteSnapshots)) }
        return out
    }
}

/// When a reminder is due.
public enum CleanupReminder: String, Codable, CaseIterable, Sendable {
    case never, weekly, monthly, quarterly, yearly
    public var title: String { switch self { case .never: return L("Never"); case .weekly: return L("Weekly"); case .monthly: return L("Monthly"); case .quarterly: return L("Every three months"); case .yearly: return L("Yearly") } }
    public var days: Int { switch self { case .never: return 0; case .weekly: return 7; case .monthly: return 30; case .quarterly: return 91; case .yearly: return 365 } }
    public func isDue(last: Date?, now: Date = Date()) -> Bool {
        guard days > 0 else { return false }
        guard let last else { return false }   // first reminder only after a first clean-up
        return now.timeIntervalSince(last) >= Double(days) * 86400
    }
}
