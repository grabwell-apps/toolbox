import Foundation

/// Disk Space settings (one JSON value, defaults for missing keys from the store).
public struct DiskSettings: Codable, Equatable, Sendable {
    public var space = SpaceSettings()
    public var duplicates = DupSettings()
    public var cleaner = CleanerSettings()
    public var uninstaller = UninstallerSettings()
    /// Scan as administrator every time (asked once, explained in a banner).
    public var alwaysAsAdmin = false
    public var pauseWhenBusy = true
    public init() {}
}

public struct SpaceSettings: Codable, Equatable, Sendable {
    public enum Panes: String, Codable, CaseIterable, Sendable { case tree, treeAndDetails, treeAndMap
        public var title: String { switch self { case .tree: return L("Tree only"); case .treeAndDetails: return L("Tree and contents"); case .treeAndMap: return L("Tree and map") } }
    }
    public enum MapPlace: String, Codable, CaseIterable, Sendable { case right, below
        public var title: String { self == .right ? L("Right of the tree") : L("Below the tree") }
    }
    public enum DeleteMode: String, Codable, CaseIterable, Sendable { case off, files, filesAndFolders
        public var title: String { switch self { case .off: return L("Don't allow deleting"); case .files: return L("Files only"); case .filesAndFolders: return L("Files and folders") } }
    }
    public enum Tooltips: String, Codable, CaseIterable, Sendable { case cutOff, detailed, preview
        public var title: String { switch self { case .cutOff: return L("Only for cut-off names"); case .detailed: return L("Details"); case .preview: return L("Preview of the folder's contents") } }
    }
    public enum AfterLastView: String, Codable, CaseIterable, Sendable { case welcome, nothing
        public var title: String { self == .welcome ? L("Show the start window") : L("Do nothing") }
    }
    public var map = MapOptions()
    public var sizeStyle: SizeStyle = .decimal
    public var unit: ByteUnit = .auto
    public var panes: Panes = .treeAndMap
    public var mapPlace: MapPlace = .right
    public var defaultFilterOn = true
    public var defaultFilter = SpaceFilter.noCloudID
    public var scanWhenChosen = false
    public var watchForChanges = false
    public var closeOldAfterRescan = false
    /// Group a folder's files into one row when there are at least this many (0 = never).
    public var looseFilesMinimum = 0
    public var boldLarge = true
    public var sizeBars = true
    public var iconsByExtension = true
    public var tooltips: Tooltips = .cutOff
    public var deleteMode: DeleteMode = .filesAndFolders
    /// Trash by default; immediately only when chosen per action.
    public var alwaysConfirm = true
    public var packagesAsFiles = true
    public var newestDateForFolders = true
    public var showUnreadableAfterScan = false
    public var freedMessage = true
    public var dragOut = false
    public var openOnDoubleClick = true
    public var quickDuplicates: SpaceStats.QuickMode = .off
    public var afterLastView: AfterLastView = .welcome
    public var largestLimit = 1000
    public var filters = SpaceFilterLibrary()
    public var export = SpaceExportOptions()
    public var imageWidth = 1920
    public var imageHeight = 1080
    public var oneThread = false
    public var hiddenFolders = false
    /// Extra tree columns (name, bar, share and size are always shown).
    public var columns: [SpaceColumn] = []
    public var datesWithTime = false
    public var reportPaper: SpaceReport.Paper = .a4
    public var reportWithMap = true
    /// Optional map toolbar buttons the user hid (ids from the map window's Toolbar menu).
    public var toolbarHidden: [String] = []
    /// Quick duplicates: show only files with copies (and their folders).
    public var quickDupesOnly = false
    public init() {}
}

public struct DupSettings: Codable, Equatable, Sendable {
    public enum Removal: String, Codable, CaseIterable, Sendable { case trash, move, copy, delete, link
        public var title: String {
            switch self {
            case .trash: return L("Move to the Trash")
            case .move: return L("Move to a folder")
            case .copy: return L("Copy to a folder")
            case .delete: return L("Delete immediately")
            case .link: return L("Replace with links to the kept copy")
            }
        }
    }
    public enum LinkKind: String, Codable, CaseIterable, Sendable { case clone, hardLink, symlink
        public var title: String {
            switch self {
            case .clone: return L("APFS clone (an independent copy that takes no extra space)")
            case .hardLink: return L("Hard link (the same file under two names)")
            case .symlink: return L("Symbolic link (points to the kept copy)")
            }
        }
    }
    public var options = DupOptions()
    public var exclusions = ExclusionList()
    public var exclusionsOn = true
    public var smart = DupResults.SmartRules()
    public var removal: Removal = .trash
    public var linkKind: LinkKind = .clone
    public var reminder: CleanupReminder = .never
    public var sounds = true
    public var boldKept = true
    public var textScale = 1.0
    public var columns: [String: [DupResults.Column]] = [:]
    public var restoreSession = true
    public var warnLastCopy = true
    public var reviewReminder = true
    public var watcherOn = false
    public var watcherFolders: [String] = []
    public var watcherNotify = true
    public var detailsShown = true
    public var customCommand = ""
    public var openManyThreshold = 10
    /// Show sizes, dates and picture sizes relative to the kept copy.
    public var deltaValues = false
    /// Show the duplicate watcher's finds in the menu bar menu.
    public var watcherInMenu = true
    /// Colours for the kept copy and for values that differ from it.
    public var keptColour: DupColour = .blue
    public var diffColour: DupColour = .orange
    /// Thumbnails instead of rows.
    public var grid = false
    public var groupSort: DupResults.GroupSort = .size
    public init() {}

    public func columns(for m: DupMode) -> [DupResults.Column] { columns[m.rawValue] ?? DupResults.Column.defaults(m) }
}

public struct CleanerSettings: Codable, Equatable, Sendable {
    public var categories: [JunkCategory.ID] = JunkCategory.all.filter(\.onByDefault).map(\.id)
    public var ignore: [String: [String]] = [:]
    public var checkModules: [String] = ["junk", "large", "duplicates", "apps", "leftovers"]
    public var largeOld = LargeOldFilter()
    public var largeFolders: [String] = ["~"]
    public var dupFolders: [String] = ["~/Downloads", "~/Desktop", "~/Documents"]
    public var reminder: CleanupReminder = .never
    public var notifyDriveConnected = false
    public var scanDrivesLargerThanGB = 0
    public var suggestions = true
    public var quitAppsAsk = true
    public init() {}
}

public struct UninstallerSettings: Codable, Equatable, Sendable {
    public enum StartView: String, Codable, CaseIterable, Sendable { case dropZone, appList
        public var title: String { self == .dropZone ? L("Drop zone") : L("App list") }
    }
    public var startView: StartView = .dropZone
    public var showProtected = true
    public var protectRunning = true
    public var protectedIDs: [String] = []
    public var askUserData = true
    public var askFullDiskAccess = true
    public var sounds = true
    public var findOrphans = true
    public init() {}
}

/// What the tool remembers (its own file in the data folder, so it is in backups).
public struct DiskState: Codable, Equatable, Sendable {
    public var recentScans: [String] = []
    public var starred: [String] = []
    public var freedTotal: Int64 = 0
    public var dupFolders = DupFolderList()
    public var recentResults: [String] = []
    public var recentFolders: [String] = []
    public var ignore = DupIgnoreList()
    public var learning = DupLearning()
    public var lastCleanup: Date?
    public var lastDupScan: Date?
    public var lastReminder: Date?
    public var adminBannerShown = false
    public var log: [String] = []
    /// What the duplicate finder removed, for the review list and Put Back.
    public var removed = DupRemovalLog()
    public init() {}

    public mutating func remember(scan path: String, limit: Int = 12) {
        recentScans.removeAll { $0 == path }
        recentScans.insert(path, at: 0)
        if recentScans.count > limit { recentScans.removeLast(recentScans.count - limit) }
    }
    public mutating func remember(results path: String) {
        recentResults.removeAll { $0 == path }; recentResults.insert(path, at: 0)
        if recentResults.count > 10 { recentResults.removeLast(recentResults.count - 10) }
    }
    public mutating func remember(folder path: String) {
        recentFolders.removeAll { $0 == path }; recentFolders.insert(path, at: 0)
        if recentFolders.count > 10 { recentFolders.removeLast(recentFolders.count - 10) }
    }
    public mutating func toggleStar(_ path: String) { if starred.contains(path) { starred.removeAll { $0 == path } } else { starred.append(path) } }
    public mutating func addLog(_ line: String, date: Date = Date()) {
        log.append(ISO8601DateFormatter().string(from: date) + " " + line)
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    /// Reads the file, keeping defaults for anything missing or damaged.
    public static func decode(_ data: Data?) -> DiskState {
        guard let data, let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let base = JSONObject.encode(DiskState()) else { return DiskState() }
        return JSONObject.decode(JSONObject.merge(base, over: stored)) ?? DiskState()
    }
}

/// The command line: `run disk scan|dupes|junk|leftovers|import|open|uninstall|status`.
public enum DiskCLI {
    public static let actions: [CLIAction] = [
        CLIAction("scan", arguments: "<folder> [--csv file | --tsv file] [--png file] [--depth n] [--folders-only | --files-only] [--filter id] [--stamp]", summary: L("Scan a disk or folder; export CSV/TSV and a treemap picture.")),
        CLIAction("import", arguments: "<file.csv | file.gwspace>", summary: L("Read an earlier export or saved scan and print its summary.")),
        CLIAction("dupes", arguments: "<folder…> [--names] [--min-size 10kb] [--csv file]", summary: L("Find duplicate files.")),
        CLIAction("junk", summary: L("List junk the cleaner would offer (nothing is removed).")),
        CLIAction("leftovers", arguments: "<app>", summary: L("List an app's related files (nothing is removed).")),
        CLIAction("open", arguments: "<folder>", summary: L("Open the space map and scan a folder.")),
        CLIAction("uninstall", arguments: "<app>", summary: L("Open the uninstaller's review for an app.")),
        CLIAction("status", summary: L("Scans running and the last result.")),
    ]

    public struct ScanRequest: Equatable, Sendable {
        public var folder = ""
        public var csv: String?
        public var tab = false
        public var png: String?
        public var width = 1920
        public var height = 1080
        public var grey = false
        public var freeSpace = false
        public var depth = 0
        public var foldersOnly = false
        public var filesOnly = false
        public var filter: String?
        public var stamp = false
        public var sortByName = false
        public init() {}
    }

    public struct UsageError: Error, LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    public static func parseScan(_ args: [String]) throws -> ScanRequest {
        var r = ScanRequest()
        var i = 0
        func next() throws -> String {
            i += 1
            guard i < args.count else { throw UsageError(message: Lf(L("%@ needs a value."), args[i - 1])) }
            return args[i]
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--csv": r.csv = try next()
            case "--tsv": r.csv = try next(); r.tab = true
            case "--png": r.png = try next()
            case "--width": r.width = Int(try next()) ?? 1920
            case "--height": r.height = Int(try next()) ?? 1080
            case "--grey", "--gray": r.grey = true
            case "--free": r.freeSpace = true
            case "--depth": guard let d = Int(try next()), d >= 0 else { throw UsageError(message: L("--depth needs a number.")) }; r.depth = d
            case "--folders-only": r.foldersOnly = true
            case "--files-only": r.filesOnly = true
            case "--filter": r.filter = try next()
            case "--stamp": r.stamp = true
            case "--sort": r.sortByName = (try next()) == "name"
            default:
                if a.hasPrefix("--") { throw UsageError(message: Lf(L("Unknown option %@."), a)) }
                guard r.folder.isEmpty else { throw UsageError(message: L("Give one folder to scan.")) }
                r.folder = a
            }
            i += 1
        }
        if r.folder.isEmpty { throw UsageError(message: L("Give the disk or folder to scan.")) }
        if r.foldersOnly && r.filesOnly { throw UsageError(message: L("Choose --folders-only or --files-only, not both.")) }
        return r
    }

    /// `report.csv` → `report 2026-12-25 1030.csv` when asked.
    public static func stamped(_ path: String, date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmm"
        let ext = (path as NSString).pathExtension
        let base = (path as NSString).deletingPathExtension
        return base + " " + f.string(from: date) + (ext.isEmpty ? "" : "." + ext)
    }

    /// One summary line block for a scan.
    public static func summary(_ t: SpaceTree, style: SizeStyle = .decimal) -> String {
        guard t.count > 0 else { return L("Nothing scanned.") }
        var s = Lf(L("%@: %@ on disk (%@ in files), %d files, %d folders"), t.path(0).isEmpty ? L("Several places") : t.path(0),
                       SizeText.format(t.allocated[0], style: style), SizeText.format(t.logical[0], style: style), Int(t.files[0]), Int(t.folders[0]))
        if !t.unreadable.isEmpty { s += "\n" + Lf(L("Folders that couldn't be read: %d."), t.unreadable.count) }
        if t.cloudFiles > 0 { s += "\n" + Lf(L("%d online-only cloud files (%@ in the cloud, not on this Mac)."), t.cloudFiles, SizeText.format(t.cloudBytes, style: style)) }
        return s
    }
}
