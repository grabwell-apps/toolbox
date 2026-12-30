import Foundation

/// A mounted volume as the Volumes card shows it.
public struct VolumeInfo: Codable, Equatable, Sendable {
    public var path: String
    public var name: String
    public var uuid: String
    public var isInternal: Bool
    public var isRemovable: Bool
    public var isLocal: Bool
    public var isRoot: Bool
    public var format: String
    public init(path: String, name: String, uuid: String = "", isInternal: Bool = true, isRemovable: Bool = false, isLocal: Bool = true,
                isRoot: Bool = false, format: String = "APFS") {
        self.path = path; self.name = name; self.uuid = uuid; self.isInternal = isInternal; self.isRemovable = isRemovable
        self.isLocal = isLocal; self.isRoot = isRoot; self.format = format
    }
    /// Key under which the user's choice for this volume is kept (its UUID, else its mount path).
    public var key: String { uuid.isEmpty ? path : uuid }

    /// Mounted volumes the user can browse (read with Foundation; the self-test never calls this).
    public static func mounted() -> [VolumeInfo] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeUUIDStringKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
                                      .volumeIsLocalKey, .volumeIsRootFileSystemKey, .volumeLocalizedFormatDescriptionKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { u in
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.volumeIsBrowsable != false else { return nil }
            return VolumeInfo(path: u.path, name: v.volumeName ?? u.lastPathComponent, uuid: v.volumeUUIDString ?? "",
                              isInternal: v.volumeIsInternal ?? false, isRemovable: (v.volumeIsRemovable ?? false) || (v.volumeIsEjectable ?? false),
                              isLocal: v.volumeIsLocal ?? true, isRoot: v.volumeIsRootFileSystem ?? (u.path == "/"),
                              format: v.volumeLocalizedFormatDescription ?? "")
        }
    }
}

/// The user's choice for one volume.
public struct VolumeChoice: Codable, Equatable, Sendable {
    /// nil = follow the automatic rule.
    public var include: Bool?
    /// Only these folders of the volume (empty = all of it).
    public var includeOnly: [String] = []
    public init(include: Bool? = nil, includeOnly: [String] = []) { self.include = include; self.includeOnly = includeOnly }
}

/// When a folder or volume without change events is read again.
public struct RescanSchedule: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case never, interval, daily }
    public var kind: Kind = .daily
    public var minutes = 60
    /// Minutes after midnight for `daily` (default 3:00).
    public var at = 180
    public init(kind: Kind = .daily, minutes: Int = 60, at: Int = 180) { self.kind = kind; self.minutes = minutes; self.at = at }

    public func isDue(lastScan: Date?, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch kind {
        case .never: return false
        case .interval: return lastScan.map { now.timeIntervalSince($0) >= Double(max(1, minutes)) * 60 } ?? true
        case .daily:
            let start = calendar.startOfDay(for: now).addingTimeInterval(Double(at) * 60)
            let due = now >= start ? start : start.addingTimeInterval(-86400)
            // Missed rescans run at start.
            return (lastScan ?? .distantPast) < due
        }
    }

    public var title: String {
        switch kind {
        case .never: return L("Never")
        case .interval: return minutes % 60 == 0 ? Lf(L("Every %d hours"), minutes / 60) : Lf(L("Every %d minutes"), minutes)
        case .daily: return Lf(L("Daily at %02d:%02d"), at / 60, at % 60)
        }
    }
}

/// A folder the user added to the index (a share, a NAS, a cloud folder, a disc).
public struct FolderSource: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID().uuidString
    public var path: String
    /// Shown instead of the real path (empty = the real path).
    public var display = ""
    public var subfolders = true
    /// Follow changes with FSEvents (off for shares: other computers' changes aren't reported).
    public var watch = true
    public var schedule = RescanSchedule(kind: .never)
    public var enabled = true
    public init(path: String, display: String = "", subfolders: Bool = true, watch: Bool = true, schedule: RescanSchedule = RescanSchedule(kind: .never)) {
        self.path = path; self.display = display; self.subfolders = subfolders; self.watch = watch; self.schedule = schedule
    }
}

/// A file list added to the index (offline discs, backups, removed drives).
public struct FileListSource: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID().uuidString
    public var path: String
    /// Change of root: paths starting with `rootFrom` are shown under `rootTo` (a drive that mounts elsewhere).
    public var rootFrom = ""
    public var rootTo = ""
    public var enabled = true
    public init(path: String, rootFrom: String = "", rootTo: String = "") { self.path = path; self.rootFrom = rootFrom; self.rootTo = rootTo }
}

/// One place the engine indexes.
public struct IndexSource: Equatable, Sendable {
    public var path: String
    public var display: String
    public var kind: FileIndex.Root.Kind
    public var label: String
    public var subfolders = true
    public var watch = true
    public var schedule = RescanSchedule(kind: .never)
    public var rootFrom = ""
    public var rootTo = ""
    public init(path: String, display: String = "", kind: FileIndex.Root.Kind, label: String = "", subfolders: Bool = true, watch: Bool = true,
                schedule: RescanSchedule = RescanSchedule(kind: .never)) {
        self.path = path; self.display = display.isEmpty ? path : display; self.kind = kind; self.label = label
        self.subfolders = subfolders; self.watch = watch; self.schedule = schedule
    }
}

/// Index settings (part of File Search's settings).
public struct IndexSettings: Codable, Equatable, Sendable {
    public var autoIncludeInternal = true
    public var autoIncludeRemovable = true
    public var autoIncludeNetwork = false
    /// Unplugged volumes leave the index (off = their names stay, marked offline).
    public var dropOffline = true
    public var volumes: [String: VolumeChoice] = [:]
    public var folders: [FolderSource] = []
    public var fileLists: [FileListSource] = []
    /// Network volumes have no change events: read again on this schedule.
    public var networkSchedule = RescanSchedule(kind: .daily)
    // What the index holds
    public var folderSizes = true
    public var dateAccessed = false
    public var recentChanges = true
    // Exclusions
    public var skipHidden = false
    public var skipSystem = true
    /// Other apps' containers and group containers are read only when the user switches this on (macOS asks or
    /// blocks such reads with a "Data Access Blocked" notice).
    public var otherAppsData = false
    /// Other people's home folders are indexed only when switched on (their files are theirs, and indexing them can
    /// multiply the index's size on a shared Mac).
    public var otherUsersHomes = false
    public var excludedFolders: [String] = []
    public var excludedPatterns: [String] = []
    public var includeOnlyFiles: [String] = []
    public var excludeFiles: [String] = []
    public var exclusionListsOn = true
    // Where and when
    public var indexFolder = ""
    public var perComputerName = false
    public var dailySave = true
    public var pauseWhenBusy = true
    public init() {}

    public var rules: IndexRules {
        var r = IndexRules()
        r.skipHidden = skipHidden; r.skipSystem = skipSystem; r.skipOtherAppsData = !otherAppsData
        r.skipOtherHomes = !otherUsersHomes
        r.excludedFolders = excludedFolders.map { ($0 as NSString).expandingTildeInPath }.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        r.excludedPatterns = excludedPatterns; r.includeOnlyFiles = includeOnlyFiles; r.excludeFiles = excludeFiles
        r.listsOn = exclusionListsOn
        return r
    }

    /// The index file's name: one per computer and user when asked (an index folder shared between Macs).
    public func indexFileName(host: String, user: String) -> String {
        guard perComputerName else { return "index.gwsindex" }
        let safe = { (s: String) in s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: " ", with: "-") }
        return "index-\(safe(host))-\(safe(user)).gwsindex"
    }
}

public enum IndexPlan {
    /// Whether a volume is indexed (the user's choice, else the automatic rule).
    public static func includes(_ v: VolumeInfo, _ s: IndexSettings) -> Bool {
        if let c = s.volumes[v.key]?.include { return c }
        if v.isRoot { return true }
        if !v.isLocal { return s.autoIncludeNetwork }
        if v.isRemovable { return s.autoIncludeRemovable }
        return v.isInternal ? s.autoIncludeInternal : s.autoIncludeRemovable
    }

    /// Everything to index for these settings and volumes. Folders already inside an indexed volume are left out
    /// (they would be indexed twice), unless shown under another path or without subfolders.
    public static func sources(_ s: IndexSettings, volumes: [VolumeInfo]) -> [IndexSource] {
        var out: [IndexSource] = []
        var whole: [String] = []
        for v in volumes where includes(v, s) {
            let only = s.volumes[v.key]?.includeOnly.filter { !$0.isEmpty } ?? []
            let schedule = v.isLocal ? RescanSchedule(kind: .never) : s.networkSchedule
            if only.isEmpty {
                out.append(IndexSource(path: v.path, kind: .volume, label: v.name, watch: v.isLocal, schedule: schedule))
                whole.append(v.path)
            } else {
                for f in only {
                    let p = (f as NSString).expandingTildeInPath
                    out.append(IndexSource(path: p, kind: .folder, label: v.name, watch: v.isLocal, schedule: schedule))
                }
            }
        }
        for f in s.folders where f.enabled && !f.path.isEmpty {
            let p = (f.path as NSString).expandingTildeInPath
            let covered = f.display.isEmpty && f.subfolders && whole.contains { p == $0 || p.hasPrefix($0 == "/" ? "/" : $0 + "/") }
                && !(whole.contains("/") && p.hasPrefix("/Volumes/"))
            if covered { continue }
            out.append(IndexSource(path: p, display: f.display, kind: .folder, label: (p as NSString).lastPathComponent, subfolders: f.subfolders,
                                   watch: f.watch, schedule: f.schedule))
        }
        for l in s.fileLists where l.enabled && !l.path.isEmpty {
            var src = IndexSource(path: (l.path as NSString).expandingTildeInPath, kind: .fileList, label: (l.path as NSString).lastPathComponent, watch: false)
            src.rootFrom = l.rootFrom; src.rootTo = l.rootTo
            out.append(src)
        }
        return out
    }

    /// Memory the index needs per million items for the chosen contents (an estimate).
    public static func bytesPerMillion(_ s: IndexSettings) -> Int {
        let b = FileIndex.bytesPerItem
        var per = b["base"]! + b["modified"]! + b["size"]! + b["changed"]!
        if s.dateAccessed { per += b["accessed"]! }
        // Search results and sorting keep a few more bytes per item while a window is open.
        per += 8
        return per * 1_000_000
    }
}
