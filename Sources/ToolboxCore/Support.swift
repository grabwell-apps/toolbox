import Foundation

/// A small log file that rotates itself: when it passes `maxBytes` it becomes "<name>.1.log" (older copies shift up,
/// the oldest beyond `keep` is deleted). Each app start begins a session line.
public final class RotatingLog {
    public let folder: URL
    public let name: String
    public let maxBytes: Int
    public let keep: Int
    private let lock = NSLock()
    public static let sessionMarker = "=== Session started"

    public init(folder: URL, name: String = "Toolbox", maxBytes: Int = 512 * 1024, keep: Int = 3) {
        self.folder = folder; self.name = name; self.maxBytes = maxBytes; self.keep = keep
    }

    public var current: URL { folder.appendingPathComponent("\(name).log") }
    func rotated(_ i: Int) -> URL { folder.appendingPathComponent("\(name).\(i).log") }
    /// The current file and the rotated copies that exist, newest first.
    public var files: [URL] { ([current] + (1...keep).map(rotated)).filter { FileManager.default.fileExists(atPath: $0.path) } }

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    public func startSession(version: String, date: Date = Date()) {
        write("\(RotatingLog.sessionMarker) \(RotatingLog.stamp.string(from: date)), version \(version) ===", date: nil)
    }

    public func log(_ message: String, date: Date = Date()) { write(message, date: date) }

    private func write(_ text: String, date: Date?) {
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let line = (date.map { RotatingLog.stamp.string(from: $0) + "  " } ?? "") + text + "\n"
        if let size = (try? fm.attributesOfItem(atPath: current.path))?[.size] as? Int, size + line.utf8.count > maxBytes {
            try? fm.removeItem(at: rotated(keep))
            for i in stride(from: keep - 1, through: 1, by: -1) where fm.fileExists(atPath: rotated(i).path) {
                try? fm.moveItem(at: rotated(i), to: rotated(i + 1))
            }
            try? fm.moveItem(at: current, to: rotated(1))
        }
        if let h = try? FileHandle(forWritingTo: current) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: current)
        }
    }

    /// The log split into sessions, newest first (title line, body).
    public func sessions() -> [(title: String, text: String)] {
        let all = files.reversed().compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        var out: [(String, String)] = []
        var title = L("Earlier"), body: [Substring] = []
        for line in all.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix(RotatingLog.sessionMarker) {
                if !body.isEmpty { out.append((title, body.joined(separator: "\n"))) }
                title = line.replacingOccurrences(of: "===", with: "").trimmingCharacters(in: .whitespaces)
                body = []
            } else if !line.isEmpty { body.append(line) }
        }
        if !body.isEmpty || title != L("Earlier") { out.append((title, body.joined(separator: "\n"))) }
        return out.reversed()
    }

    public func clear() {
        lock.lock(); defer { lock.unlock() }
        for f in files { try? FileManager.default.removeItem(at: f) }
    }
}

/// Where the app was started from (to offer moving it to Applications).
public enum InstallLocation: Equatable, Sendable {
    case applications, userApplications, downloads, diskImage, translocated, other

    public static func classify(_ bundlePath: String, home: String) -> InstallLocation {
        let p = (bundlePath as NSString).standardizingPath
        if p.contains("/AppTranslocation/") { return .translocated }
        if p.hasPrefix("/Applications/") { return .applications }
        if p.hasPrefix(home + "/Applications/") { return .userApplications }
        if p.hasPrefix("/Volumes/") { return .diskImage }
        if p.hasPrefix(home + "/Downloads/") { return .downloads }
        return .other
    }

    /// Finder extensions only register for an app in an Applications folder, so offer to move from these.
    public var offersMove: Bool { self == .downloads || self == .diskImage || self == .translocated }
}

/// Crash reports macOS wrote for our app (in ~/Library/Logs/DiagnosticReports: "<executable>-<date>.ips").
public enum CrashReports {
    public static func find(in folder: URL, executable: String, since: Date?) -> [URL] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter { u in
            let n = u.lastPathComponent
            guard n.hasPrefix(executable + "-") || n.hasPrefix(executable + "_"), n.hasSuffix(".ips") || n.hasSuffix(".crash") else { return false }
            guard let since else { return true }
            let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return d > since
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}

public enum Formatting {
    /// "Today at 10:42", "Yesterday at 09:15", otherwise the date and time.
    public static func relative(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let time = DateFormatter()
        time.locale = locale; time.dateStyle = .none; time.timeStyle = .short
        if calendar.isDate(date, inSameDayAs: now) { return Lf(L("Today at %@"), time.string(from: date)) }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: y) {
            return Lf(L("Yesterday at %@"), time.string(from: date))
        }
        let full = DateFormatter()
        full.locale = locale; full.dateStyle = .medium; full.timeStyle = .short
        return full.string(from: date)
    }

    public static func bytes(_ n: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}

/// Which files a bug report holds: the logs and the settings (as text), never personal files.
public enum BugReportContents {
    public static func name(appName: String, date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return "\(appName) \(L("bug report")) \(f.string(from: date))"
    }

    /// Writes the report's files into `folder` (later zipped): logs, settings.json, about.txt. The home folder's
    /// path is written as "~" so the report doesn't carry the user's account name.
    public static func stage(into folder: URL, logs: [URL], settings: [String: String], about: String, home: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("Logs"), withIntermediateDirectories: true)
        func redact(_ t: String) -> String { home.isEmpty ? t : t.replacingOccurrences(of: home, with: "~") }
        for l in logs {
            guard let t = try? String(contentsOf: l, encoding: .utf8) else { continue }
            try Data(redact(t).utf8).write(to: folder.appendingPathComponent("Logs").appendingPathComponent(l.lastPathComponent))
        }
        var obj: [String: Any] = [:]
        for (k, v) in settings { obj[k] = JSONObject.parse(v) ?? v }
        let d = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try Data(redact(String(decoding: d, as: UTF8.self)).utf8).write(to: folder.appendingPathComponent("settings.json"))
        try Data(about.utf8).write(to: folder.appendingPathComponent("about.txt"))
    }
}

/// One event watcher (Window Zones' mouse tap, Pointer Tools' listener) as the Permissions card shows it.
public struct EventWatchState: Equatable, Sendable {
    /// `waiting`: a part that is on needs the permission and macOS hasn't given it yet (fix round 7: Pointer Tools
    /// said "watching" while Input Monitoring was missing).
    public enum Phase: Equatable, Sendable { case off, running, limited, refused, waiting }
    public var tool: String
    public var phase: Phase
    /// The permission it needs (named when macOS refuses it).
    public var permission: Permission
    /// How often macOS switched it off and we switched it back on.
    public var reenabled: Int
    public init(tool: String, phase: Phase, permission: Permission, reenabled: Int = 0) {
        self.tool = tool; self.phase = phase; self.permission = permission; self.reenabled = reenabled
    }

    public var text: String {
        var t: String
        switch phase {
        case .off: t = L("not running (no part that needs it is on)")
        case .running: t = L("watching")
        case .limited: t = Lf(L("watching the mouse only (keys need %@)"), permission.title)
        case .refused: t = Lf(L("macOS refused: %@ is missing"), permission.title)
        case .waiting:
            t = Lf(L("waiting for %@: press Grant… and allow the app under Privacy & Security › %@; it starts by itself once allowed"),
                       permission.title, permission.title)
        }
        if reenabled > 0 && phase != .off && phase != .waiting {
            t += " · " + (reenabled == 1 ? L("macOS paused it once; switched back on") : Lf(L("macOS paused it %d times; switched back on each time"), reenabled))
        }
        return t
    }

    /// Whether the user has something to grant (the line shows Grant…).
    public var needsGrant: Bool { phase == .refused || phase == .limited || phase == .waiting }

    /// A mouse-and-key watcher's phase: keys come only with the permission, whatever macOS answered when the watcher
    /// was made (an event tap can be created without Input Monitoring; it then gets no key events).
    public static func watcherPhase(running: Bool, keysAllowed: Bool, needsKeys: Bool) -> Phase {
        guard running else { return needsKeys ? .waiting : .off }
        if keysAllowed { return .running }
        return needsKeys ? .waiting : .limited
    }
}

/// Automatic copies of a data file (saved window positions): at most one an hour, the newest `keep` kept.
public enum AutoBackups {
    public static let keep = 10
    public static let minimumGap: TimeInterval = 3600

    /// File name for a copy made at `date`: `<base>-YYYYMMDD-HHmmss.json`.
    public static func name(base: String, date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return "\(base)-\(f.string(from: date)).json"
    }

    /// Whether a new copy is due, and which old copies to remove after making it (oldest first beyond `keep`).
    public static func plan(base: String, existing: [String], now: Date) -> (write: String?, remove: [String]) {
        let mine = existing.filter { $0.hasPrefix(base + "-") && $0.hasSuffix(".json") }.sorted()
        if let last = mine.last, let lastDate = date(from: last, base: base), now.timeIntervalSince(lastDate) < minimumGap {
            return (nil, [])
        }
        let new = name(base: base, date: now)
        let all = (mine + [new]).sorted()
        return (new, Array(all.dropLast(keep)))
    }

    static func date(from name: String, base: String) -> Date? {
        let stamp = name.dropFirst(base.count + 1).dropLast(5)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.date(from: String(stamp))
    }
}
