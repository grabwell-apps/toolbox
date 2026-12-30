import Foundation

/// Our extensions as macOS's plug-in registry reports them (fix round 6). Read from `pluginkit -m -A -D -v` output
/// (every registered copy, with its election tag and path), so the app reports what macOS uses for the copy that is
/// running, not for some other copy and not only what the user elected.
public enum ExtensionRegistry {
    /// The tag at the start of a `pluginkit -m` line.
    public enum Election: Equatable, Sendable {
        /// "+": the user chose to use it.
        case use
        /// "-": the user chose to ignore it.
        case ignore
        /// "!": used for debugging (counts as on).
        case debug
        /// "=": another copy supersedes this one.
        case superseded
        /// " " or "?": no choice made; the extension point's default applies.
        case none
    }

    public struct Row: Equatable, Sendable {
        public var election: Election
        public var id: String
        public var version: String
        public var path: String
        public init(election: Election, id: String, version: String, path: String) {
            self.election = election; self.id = id; self.version = version; self.path = path
        }
        /// The app bundle holding the extension (`…/Name.app`), or the path itself.
        public var appPath: String {
            guard let r = path.range(of: ".app/Contents/", options: .backwards) else { return path }
            return String(path[..<path.index(r.lowerBound, offsetBy: 4)])
        }
    }

    /// What macOS does with one of our extensions for the running copy.
    public enum State: Equatable, Sendable {
        case on
        case off
        /// macOS doesn't know the extension at all (a development build, or the app never ran from its place).
        case notRegistered
        /// macOS knows it only from another copy of the app (that copy's extension is the one used).
        case otherCopy(String)
    }

    /// Lines of `pluginkit -m [-A] [-D] [-v]`: `<tag><spaces><id>(<version>)` then, with -v, tab-separated UUID, date
    /// and path. Lines without an id are skipped.
    public static func parse(_ output: String) -> [Row] {
        var rows: [Row] = []
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            guard let first = line.first else { continue }
            let election: Election
            switch first {
            case "+": election = .use
            case "-": election = .ignore
            case "!": election = .debug
            case "=": election = .superseded
            default: election = .none
            }
            let body = line.drop { "+-!=? ".contains($0) }
            let fields = body.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let head = fields.first, !head.isEmpty else { continue }
            var id = head, version = ""
            if let open = head.lastIndex(of: "("), head.hasSuffix(")") {
                id = String(head[..<open]).trimmingCharacters(in: .whitespaces)
                version = String(head[head.index(after: open)..<head.index(before: head.endIndex)])
            }
            guard !id.isEmpty, !id.contains(" ") else { continue }
            let path = fields.dropFirst().first { $0.hasPrefix("/") } ?? ""
            rows.append(Row(election: election, id: id, version: version, path: path))
        }
        return rows
    }

    /// The same path whichever name macOS used for it: the data volume's second name and `/private` links removed,
    /// no trailing slash, compared without case (APFS on a Mac is case-insensitive by default).
    public static func normalized(_ path: String) -> String {
        var p = path
        for prefix in ["/System/Volumes/Data/", "/private/var/", "/private/tmp/"] where p.hasPrefix(prefix) {
            p = prefix == "/System/Volumes/Data/" ? "/" + p.dropFirst(prefix.count) : String(p.dropFirst("/private".count))
        }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p.lowercased()
    }

    /// Whether a registered row belongs to the running app. A translocated app (macOS runs a quarantined copy from a
    /// temporary folder) has extensions registered under its real place, so it is matched by the bundle's name.
    public static func belongs(_ row: Row, to runningApp: String) -> Bool {
        let app = normalized(runningApp), mine = normalized(row.appPath)
        if mine == app { return true }
        if app.contains("/apptranslocation/") { return (mine as NSString).lastPathComponent == (app as NSString).lastPathComponent }
        return false
    }

    /// What macOS uses for extension `id` of the running app. `defaultOn` is the extension point's behaviour when the
    /// user made no choice (Quick Look: on; Finder: as the system reports it).
    public static func state(id: String, rows: [Row], runningApp: String, defaultOn: Bool) -> State {
        let all = rows.filter { $0.id == id }
        guard !all.isEmpty else { return .notRegistered }
        let mine = all.filter { belongs($0, to: runningApp) }
        let others = all.filter { !belongs($0, to: runningApp) }
        // Our copy is superseded (or not listed): macOS uses another copy's extension, if it lists one in use.
        guard let row = mine.first(where: { $0.election != .superseded }) else {
            let used = others.first { $0.election != .superseded } ?? others.first
            return used.map { .otherCopy($0.appPath) } ?? .notRegistered
        }
        switch row.election {
        case .use, .debug: return .on
        case .ignore: return .off
        case .none: return defaultOn ? .on : .off
        case .superseded: return .notRegistered
        }
    }

    /// Only our rows (ids starting with the app's bundle id and a dot).
    public static func ours(_ rows: [Row], bundleID: String) -> [Row] { rows.filter { $0.id.hasPrefix(bundleID + ".") } }
}
