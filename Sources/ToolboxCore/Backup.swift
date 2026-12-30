import Foundation

/// A backup or exported settings file: every setting plus the files in the app's data folder (layouts, workspaces,
/// templates, presets, hosts profiles …). One JSON file, so it can sit in iCloud Drive or be mailed to another Mac.
public struct BackupDocument: Codable, Equatable, Sendable {
    public static let formatName = "grabwell-toolbox-backup"
    public var format = BackupDocument.formatName
    public var formatVersion = 1
    public var appVersion: String
    public var createdAt: Date
    /// The Mac's name the backup was made on (shown in General, never sent anywhere).
    public var sourceMac: String
    /// Settings key → JSON text.
    public var settings: [String: String]
    /// Path inside the data folder → contents.
    public var files: [String: Data]

    public init(appVersion: String, createdAt: Date, sourceMac: String, settings: [String: String], files: [String: Data]) {
        self.appVersion = appVersion; self.createdAt = createdAt; self.sourceMac = sourceMac
        self.settings = settings; self.files = files
    }

    public struct ReadError: Error, LocalizedError {
        public var reason: String
        public var errorDescription: String? { reason }
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(self)
    }

    public static func decode(_ data: Data) throws -> BackupDocument {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let doc = try? d.decode(BackupDocument.self, from: data), doc.format == formatName else {
            throw ReadError(reason: L("This isn't a settings file of this app, or it is damaged."))
        }
        if doc.formatVersion > 1 {
            throw ReadError(reason: L("This settings file was made by a newer version. Update the app to use it."))
        }
        return doc
    }

    /// Same settings and files (when and where it was made don't count). Settings are compared as JSON values, so
    /// key order doesn't matter.
    public func sameContent(as o: BackupDocument) -> Bool {
        guard files == o.files, Set(settings.keys) == Set(o.settings.keys) else { return false }
        for (k, v) in settings {
            guard let w = o.settings[k] else { return false }
            if v != w, JSONObject.parse(v).map({ JSONObject.text($0) }) != JSONObject.parse(w).map({ JSONObject.text($0) }) { return false }
        }
        return true
    }

    /// A copy without the files under the given top-level folders (e.g. history and bookmarks left out of an export).
    public func excluding(folders: [String]) -> BackupDocument {
        var d = self
        d.files = files.filter { path, _ in !folders.contains { path == $0 || path.hasPrefix($0 + "/") } }
        return d
    }

    // MARK: Data folder

    /// Reads every file under `folder`, skipping the given top-level names (logs, damaged copies …).
    public static func collectFiles(in folder: URL, skipping: Set<String>) -> [String: Data] {
        var out: [String: Data] = [:]
        let base = folder.standardizedFileURL.resolvingSymlinksInPath().path
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let url as URL in e {
            let full = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard full.hasPrefix(base + "/") else { continue }
            let rel = String(full.dropFirst(base.count + 1))
            if let top = rel.split(separator: "/").first, skipping.contains(String(top)) {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { e.skipDescendants() }
                continue
            }
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true, let d = try? Data(contentsOf: url) {
                out[rel] = d
            }
        }
        return out
    }

    /// Writes the backup's files into `folder`, replacing what is there (except the skipped top-level names).
    /// Paths that would leave the folder are refused.
    public func restoreFiles(into folder: URL, skipping: Set<String>) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where !skipping.contains(name) {
            try fm.removeItem(at: folder.appendingPathComponent(name))
        }
        for (rel, data) in files {
            let parts = rel.split(separator: "/")
            guard !parts.isEmpty, !parts.contains(".."), !rel.hasPrefix("/") else { continue }
            let url = folder.appendingPathComponent(rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    }
}

/// Backup file names and which old ones to delete.
public enum BackupFiles {
    /// "PowerToys for Mac backup 2026-12-24 104205.toolboxbackup"
    public static func name(appName: String, date: Date, ext: String) -> String {
        "\(appName) \(L("backup")) \(stamp.string(from: date)).\(ext)"
    }

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return f
    }()

    /// Keeps the newest `keepNewest` backups plus any younger than `keepDays` days; returns the others.
    public static func toPrune(_ backups: [(url: URL, date: Date)], now: Date, keepNewest: Int = 10, keepDays: Double = 60) -> [URL] {
        let sorted = backups.sorted { $0.date > $1.date }
        return sorted.enumerated().filter { i, b in i >= keepNewest && now.timeIntervalSince(b.date) > keepDays * 86_400 }.map(\.element.url)
    }
}

/// Totals of what the tools have done (Home's optional Activity card), per month.
public struct ActivityTotals: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case spaceFreed, duplicatesRemoved, filesRenamed, imagesConverted, workspacesLaunched, awakeSessions
        public var title: String {
            switch self {
            case .spaceFreed: return L("Space freed")
            case .duplicatesRemoved: return L("Duplicates removed")
            case .filesRenamed: return L("Files renamed")
            case .imagesConverted: return L("Pictures converted")
            case .workspacesLaunched: return L("Workspaces launched")
            case .awakeSessions: return L("Keep-awake sessions")
            }
        }
        public var isBytes: Bool { self == .spaceFreed }
    }
    /// Kind → "yyyy-MM" → amount.
    public var months: [String: [String: Double]] = [:]
    public init() {}

    static func month(_ d: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month], from: d)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    public mutating func record(_ kind: Kind, _ amount: Double, at date: Date = Date(), calendar: Calendar = .current) {
        months[kind.rawValue, default: [:]][Self.month(date, calendar), default: 0] += amount
    }

    public func total(_ kind: Kind) -> Double { months[kind.rawValue]?.values.reduce(0, +) ?? 0 }

    public func thisMonth(_ kind: Kind, now: Date = Date(), calendar: Calendar = .current) -> Double {
        months[kind.rawValue]?[Self.month(now, calendar)] ?? 0
    }

    public func lastMonth(_ kind: Kind, now: Date = Date(), calendar: Calendar = .current) -> Double {
        guard let prev = calendar.date(byAdding: .month, value: -1, to: now) else { return 0 }
        return months[kind.rawValue]?[Self.month(prev, calendar)] ?? 0
    }

    public var isEmpty: Bool { Kind.allCases.allSatisfy { total($0) == 0 } }
}
