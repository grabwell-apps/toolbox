import Foundation

/// One row of the batch-rename list.
public struct RenameRow: Identifiable, Equatable, Sendable {
    public var id: Int
    public var url: URL
    public var info: RenameItemInfo
    /// Indent level (items inside a selected folder are one deeper per level).
    public var depth: Int
    /// Index of the parent row, when this item was found inside a selected folder.
    public var parent: Int?
    public var ticked = true
    public var isPackage = false
    public var isImage = false

    public init(id: Int, url: URL, info: RenameItemInfo, depth: Int = 0, parent: Int? = nil, isPackage: Bool = false, isImage: Bool = false) {
        self.id = id; self.url = url; self.info = info; self.depth = depth; self.parent = parent; self.isPackage = isPackage; self.isImage = isImage
    }
}

public enum RenameProblem: Equatable, Sendable {
    case emptyName, tooLong, forbidden(String), taken, protected, unreachable
    public var text: String {
        switch self {
        case .emptyName: return L("The new name would be empty.")
        case .tooLong: return L("The new name is too long (255 bytes at most, and the whole path under 1,024).")
        case .forbidden(let c): return Lf(L("Names can't contain “%@”."), c)
        case .taken: return L("Another item already has this name.")
        case .protected: return L("This item belongs to macOS or is your home folder; it is left alone.")
        case .unreachable: return L("The item can't be reached any more (moved, deleted, or its disk is gone).")
        }
    }
}

public enum RenameWarning: Equatable, Sendable {
    case hides, extensionChanges, app
    public var text: String {
        switch self {
        case .hides: return L("A name starting with a dot hides the item in Finder.")
        case .extensionChanges: return L("The extension changes, so a different app may open it.")
        case .app: return L("Renaming an app can stop it from updating or opening from shortcuts.")
        }
    }
}

/// What a row will do.
public struct RenameOutcome: Equatable, Sendable {
    public var newName: String
    /// Will be renamed (ticked, changed and no problem).
    public var willRename: Bool
    public var problem: RenameProblem?
    public var warnings: [RenameWarning] = []
    /// The name was taken and a number was added ("name 2").
    public var numbered = false
    /// The name was taken and the item is skipped.
    public var skipped = false
    public var changed: Bool
}

/// The preview: one outcome per row, plus counts and the reason Apply is off.
public struct RenamePreview: Equatable, Sendable {
    public var outcomes: [RenameOutcome]
    public var searchError: String?
    public var textError: String?
    public var renameCount: Int { outcomes.filter(\.willRename).count }
    public var problemCount: Int { outcomes.filter { $0.problem != nil }.count }
    public var canApply: Bool { searchError == nil && textError == nil && renameCount > 0 }
    public init(outcomes: [RenameOutcome] = [], searchError: String? = nil, textError: String? = nil) {
        self.outcomes = outcomes; self.searchError = searchError; self.textError = textError
    }
}

public enum RenamePlanner {
    /// Names a volume refuses (Mac: `/`, and `:` which Finder shows as `/`).
    static let forbidden: [Character] = ["/", ":"]

    /// Protected items: the home folder, top-level system folders, anything in /System.
    public static func isProtected(_ url: URL, home: String) -> Bool {
        let p = url.standardizedFileURL.path
        if p == home || p == "/" { return true }
        let top: Set<String> = ["/System", "/Library", "/Applications", "/Users", "/usr", "/bin", "/sbin", "/etc", "/var", "/private", "/opt", "/Volumes", "/cores", "/tmp"]
        if top.contains(p) || p.hasPrefix("/System/") { return true }
        for sub in ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public", "Applications"] where p == home + "/" + sub { return true }
        return false
    }

    /// Computes the preview. `exists` answers whether a path is taken on disk (tests pass a set).
    public static func preview(rows: [RenameRow], engine: RenameEngine, editedNames: [String]? = nil,
                               home: String = NSHomeDirectory(), exists: (String) -> Bool) -> RenamePreview {
        var outcomes: [RenameOutcome] = []
        let opt = engine.options
        let searchError = engine.searchError
        var textError: String?
        var edited: [String]?
        if opt.mode == .text, let lines = editedNames {
            let ticked = rows.filter { $0.ticked && eligible($0, opt) }.count
            if lines.count != ticked {
                textError = Lf(L("There are %d names in the list and %d new names. Give one new name per line."), ticked, lines.count)
            } else { edited = lines }
        }
        var matchIndex = 0, position = 0, editedIndex = 0
        for (i, row) in rows.enumerated() {
            var newName = row.info.name
            let elig = row.ticked && eligible(row, opt)
            if elig && searchError == nil {
                if opt.mode == .text {
                    if let e = edited { newName = e[editedIndex] }
                    editedIndex += 1
                } else {
                    let matched = opt.mode == .rules ? engine.matches(row.info) : true
                    newName = engine.newName(row.info, index: position, matchIndex: matchIndex)
                    if matched { matchIndex += 1 }
                }
                position += 1
            }
            let changed = elig && newName.precomposedStringWithCanonicalMapping != row.info.name.precomposedStringWithCanonicalMapping
            var o = RenameOutcome(newName: newName, willRename: changed, changed: changed)
            if changed {
                if let p = problem(for: newName, row: row, home: home) { o.problem = p; o.willRename = false }
                if newName.hasPrefix(".") && !row.info.name.hasPrefix(".") { o.warnings.append(.hides) }
                if !row.info.isFolder && (newName as NSString).pathExtension.lowercased() != (row.info.name as NSString).pathExtension.lowercased() { o.warnings.append(.extensionChanges) }
                if row.isPackage && row.url.pathExtension.lowercased() == "app" { o.warnings.append(.app) }
            }
            outcomes.append(o)
            _ = i
        }
        resolveClashes(rows: rows, outcomes: &outcomes, clash: opt.clash, exists: exists)
        return RenamePreview(outcomes: outcomes, searchError: searchError, textError: textError)
    }

    static func eligible(_ row: RenameRow, _ o: RenameOptions) -> Bool {
        row.info.isFolder ? o.includeFolders : o.includeFiles
    }

    static func problem(for name: String, row: RenameRow, home: String) -> RenameProblem? {
        if name.isEmpty || name == "." || name == ".." { return .emptyName }
        if let c = name.first(where: { forbidden.contains($0) }) { return .forbidden(String(c)) }
        let parent = row.url.deletingLastPathComponent().path
        if name.utf8.count > 255 || (parent + "/" + name).utf8.count > 1023 { return .tooLong }
        if isProtected(row.url, home: home) { return .protected }
        return nil
    }

    /// Two items aiming at the same name, or a name taken by an item that stays: add " 2", " 3"… or skip.
    static func resolveClashes(rows: [RenameRow], outcomes: inout [RenameOutcome], clash: NameClash, exists: (String) -> Bool) {
        func key(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
        // Names that end up occupied in each folder: items that stay keep theirs.
        var occupied: [String: Set<String>] = [:]
        var leaving: [String: Set<String>] = [:]
        for (i, r) in rows.enumerated() {
            let folder = r.url.deletingLastPathComponent().path
            if outcomes[i].willRename { leaving[folder, default: []].insert(key(r.info.name)) }
            else { occupied[folder, default: []].insert(key(r.info.name)) }
        }
        for (i, r) in rows.enumerated() where outcomes[i].willRename {
            let folder = r.url.deletingLastPathComponent().path
            func taken(_ name: String) -> Bool {
                let k = key(name)
                if occupied[folder]?.contains(k) == true { return true }
                // On disk and not an item of this batch that moves away (or this item itself, for case-only changes).
                if k == key(r.info.name) { return false }
                return exists(folder + "/" + name) && leaving[folder]?.contains(k) != true
            }
            var name = outcomes[i].newName
            if taken(name) {
                if clash == .skip {
                    outcomes[i].willRename = false; outcomes[i].skipped = true; outcomes[i].problem = .taken
                    continue
                }
                let ext = r.info.isFolder ? "" : (name as NSString).pathExtension
                let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
                var n = 2
                repeat { name = base + " \(n)" + (ext.isEmpty ? "" : "." + ext); n += 1 } while taken(name) && n < 10_000
                outcomes[i].newName = name
                outcomes[i].numbered = true
            }
            occupied[folder, default: []].insert(key(name))
        }
    }

    /// Rows the "only items that will be renamed" filter keeps: renamed rows and their parents.
    public static func filtered(_ rows: [RenameRow], _ p: RenamePreview, onlyRenamed: Bool, searchEmpty: Bool) -> [Int] {
        guard onlyRenamed, !searchEmpty else { return rows.indices.map { $0 } }
        var keep = Set<Int>()
        for i in rows.indices where i < p.outcomes.count && (p.outcomes[i].willRename || p.outcomes[i].problem != nil) {
            keep.insert(i)
            var parent = rows[i].parent
            while let pi = parent { keep.insert(pi); parent = rows[pi].parent }
        }
        return rows.indices.filter { keep.contains($0) }
    }
}

/// Reads the selection from disk: sorted by name, folder contents under their parent (when asked), missing items
/// reported instead of dropped.
public enum RenameListing {
    public struct Result: Sendable {
        public var rows: [RenameRow]
        /// Paths that were given but couldn't be found, with the reason.
        public var skipped: [(path: String, reason: String)]
    }

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "heic", "heif", "avif"]

    public static func list(_ urls: [URL], includeSubfolders: Bool, limit: Int = 100_000) -> Result {
        let fm = FileManager.default
        var rows: [RenameRow] = []
        var skipped: [(String, String)] = []
        var seen = Set<String>()
        let top = urls.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        func add(_ url: URL, depth: Int, parent: Int?) {
            guard rows.count < limit else { return }
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .creationDateKey, .contentModificationDateKey, .contentAccessDateKey]
            guard let v = try? url.resourceValues(forKeys: keys) else { return }
            let isPackage = v.isPackage ?? false
            let isFolder = (v.isDirectory ?? false) && !isPackage
            let info = RenameItemInfo(name: url.lastPathComponent, isFolder: isFolder, created: v.creationDate,
                                      modified: v.contentModificationDate, accessed: v.contentAccessDate)
            let index = rows.count
            rows.append(RenameRow(id: index, url: url, info: info, depth: depth, parent: parent, isPackage: isPackage,
                                  isImage: !isFolder && imageExtensions.contains(url.pathExtension.lowercased())))
            if isFolder && includeSubfolders {
                let kids = ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? [])
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                for k in kids { add(k, depth: depth + 1, parent: index) }
            }
        }
        for u in top {
            if !fm.fileExists(atPath: u.path) {
                skipped.append((u.path, L("It no longer exists (moved or deleted).")))
                continue
            }
            if u.path == "/" { skipped.append((u.path, L("The startup disk itself can't be renamed here."))); continue }
            add(u, depth: 0, parent: nil)
        }
        return Result(rows: rows, skipped: skipped)
    }
}

/// One finished batch, for undo and the log.
public struct RenameBatch: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable { public var from: String; public var to: String
        public init(from: String, to: String) { self.from = from; self.to = to } }
    public var date: Date
    public var entries: [Entry]
    public var undone = false
    public init(date: Date, entries: [Entry]) { self.date = date; self.entries = entries }
}

/// The rename history file (`Rename/history.json` in the data folder): the newest 20 batches.
public struct RenameHistory: Codable, Equatable, Sendable {
    public static let folder = "Rename"
    public static let fileName = "history.json"
    public static let keep = 20
    public var batches: [RenameBatch] = []
    public init() {}

    public static func read(_ data: Data?) -> RenameHistory {
        guard let data else { return RenameHistory() }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return (try? d.decode(RenameHistory.self, from: data)) ?? RenameHistory()
    }
    public func encoded() -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }
    public mutating func add(_ b: RenameBatch) {
        batches.append(b)
        if batches.count > RenameHistory.keep { batches.removeFirst(batches.count - RenameHistory.keep) }
    }
    public var lastUndoable: RenameBatch? { batches.last { !$0.undone && !$0.entries.isEmpty } }

    /// A plain-text log line per rename.
    public static func logLines(_ b: RenameBatch) -> [String] {
        let f = ISO8601DateFormatter()
        return b.entries.map { "\(f.string(from: b.date))\t\($0.from)\t→\t\(($0.to as NSString).lastPathComponent)" }
    }
}

/// Renames on disk: deepest items first, case-only changes in two steps, chains and swaps through a temporary
/// name, and a decision asked for each refusal (skip, skip all, retry, stop; or the administrator password).
public enum RenameExecutor {
    public enum Decision: Sendable { case skip, skipAll, retry, stop, admin }
    public struct Failure: Sendable { public var path: String; public var newName: String; public var reason: String; public var needsRights: Bool }
    public struct Result: Sendable {
        public var batch: RenameBatch
        public var failures: [Failure]
        public var stopped: Bool
        /// Row index → its path after the batch.
        public var renamed: [Int: URL]
    }

    public static func apply(rows: [RenameRow], preview: RenamePreview, now: Date = Date(),
                             decide: (Failure) -> Decision,
                             admin: (String, String) -> String? = { _, _ in L("No administrator prompt is available.") }) -> Result {
        let fm = FileManager.default
        // Work list: deepest first, so parent paths stay valid; within a depth in list order.
        var work: [(Int, URL, String)] = rows.indices.compactMap { i in
            guard i < preview.outcomes.count, preview.outcomes[i].willRename else { return nil }
            return (i, rows[i].url, preview.outcomes[i].newName)
        }
        work.sort { rows[$0.0].depth != rows[$1.0].depth ? rows[$0.0].depth > rows[$1.0].depth : $0.0 < $1.0 }
        var entries: [RenameBatch.Entry] = []
        var failures: [Failure] = []
        var renamed: [Int: URL] = [:]
        var skipAll = false
        var stopped = false
        var pending = work
        var parked: [(Int, URL, String)] = []
        /// Where a parked item came from, so it goes back there if its final rename fails or the user stops.
        var origin: [Int: URL] = [:]
        func key(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }
        func unpark(_ i: Int, _ tmp: URL) -> Bool {
            guard let o = origin[i] else { return true }
            if (try? fm.moveItem(at: tmp, to: o)) != nil { entries.append(.init(from: tmp.path, to: o.path)); origin[i] = nil; return true }
            return false
        }

        func move(_ from: URL, _ to: URL) -> (ok: Bool, reason: String, rights: Bool) {
            do {
                if key(from.lastPathComponent) == key(to.lastPathComponent) && from.lastPathComponent != to.lastPathComponent {
                    // Case-only (or composition-only) change on a case-insensitive volume: through a temporary name.
                    let tmp = from.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).renaming")
                    try fm.moveItem(at: from, to: tmp)
                    do { try fm.moveItem(at: tmp, to: to) } catch { try? fm.moveItem(at: tmp, to: from); throw error }
                } else {
                    try fm.moveItem(at: from, to: to)
                }
                return (true, "", false)
            } catch {
                let ns = error as NSError
                let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? 0
                let rights = ns.code == NSFileWriteNoPermissionError || posix == Int(EACCES) || posix == Int(EPERM)
                var reason = rights ? L("You don't have permission to rename it.") : ns.localizedDescription
                if ns.code == NSFileWriteFileExistsError || posix == Int(EEXIST) { reason = L("Another item already has this name.") }
                if ns.code == NSFileNoSuchFileError || posix == Int(ENOENT) { reason = RenameProblem.unreachable.text }
                if ns.code == NSFileWriteVolumeReadOnlyError || posix == Int(EROFS) { reason = L("The disk is read-only.") }
                return (false, reason, rights)
            }
        }

        // Chains (a→b while b→c) wait for the other item to leave; a swap cycle parks one item on a temporary name.
        var guardCount = 0
        while !pending.isEmpty && !stopped && guardCount < work.count * 4 + 10 {
            guardCount += 1
            var progressed = false
            var next: [(Int, URL, String)] = []
            for item in pending {
                if stopped { next.append(item); continue }
                let (i, from, newName) = item
                let to = from.deletingLastPathComponent().appendingPathComponent(newName)
                let occupiedByOther = fm.fileExists(atPath: to.path) && key(to.lastPathComponent) != key(from.lastPathComponent)
                if occupiedByOther && pending.contains(where: { key($0.1.standardizedFileURL.path) == key(to.standardizedFileURL.path) }) {
                    next.append(item); continue // wait for that one to move
                }
                var attempt = move(from, to)
                while !attempt.ok {
                    let f = Failure(path: from.path, newName: newName, reason: attempt.reason, needsRights: attempt.rights)
                    let d = skipAll ? .skip : decide(f)
                    if d == .retry { attempt = move(from, to); continue }
                    if d == .admin {
                        if let err = admin(from.path, to.path) {
                            failures.append(Failure(path: from.path, newName: newName, reason: err, needsRights: true))
                            break
                        }
                        attempt = (true, "", false)
                        continue
                    }
                    if d == .skipAll { skipAll = true }
                    if d == .stop { stopped = true }
                    var failure = f
                    failure.path = origin[i]?.path ?? from.path
                    if !unpark(i, from) { failure.reason += " " + Lf(L("It was left as “%@”."), from.lastPathComponent) }
                    failures.append(failure)
                    break
                }
                if attempt.ok {
                    entries.append(.init(from: from.path, to: to.path))
                    renamed[i] = to
                    origin[i] = nil
                    progressed = true
                }
            }
            pending = next
            if !progressed && !pending.isEmpty {
                // A cycle: park the first on a temporary name and go on.
                let (i, from, newName) = pending.removeFirst()
                let tmp = from.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).renaming")
                if (try? fm.moveItem(at: from, to: tmp)) != nil {
                    parked.append((i, tmp, newName))
                    origin[i] = from
                    entries.append(.init(from: from.path, to: tmp.path))
                } else {
                    failures.append(Failure(path: from.path, newName: newName, reason: L("The names swap and no temporary name could be used."), needsRights: false))
                }
            }
            if pending.isEmpty && !parked.isEmpty { pending = parked; parked = [] }
        }
        // Stopped (or out of tries): parked items go back to their old names; nothing is left on a temporary name.
        for (i, tmp, newName) in pending + parked where origin[i] != nil {
            let o = origin[i]!
            if !unpark(i, tmp) {
                failures.append(Failure(path: o.path, newName: newName, reason: Lf(L("It was left as “%@”."), tmp.lastPathComponent), needsRights: false))
            }
        }
        // Collapse temporary hops in the record (a → tmp → b becomes a → b).
        var collapsed: [RenameBatch.Entry] = []
        for e in entries {
            if let j = collapsed.firstIndex(where: { $0.to == e.from }) { collapsed[j].to = e.to } else { collapsed.append(e) }
        }
        return Result(batch: RenameBatch(date: now, entries: collapsed.filter { $0.from != $0.to }), failures: failures, stopped: stopped, renamed: renamed)
    }

    /// Puts a batch back: only items still at their new path, newest first (parents before what was inside them),
    /// with chains and swaps handled as when renaming; returns what couldn't go back.
    public static func undo(_ b: RenameBatch) -> (restored: Int, failures: [String]) {
        let list = Array(b.entries.reversed())
        let rows = list.enumerated().map { k, e in
            RenameRow(id: k, url: URL(fileURLWithPath: e.to), info: RenameItemInfo(name: (e.to as NSString).lastPathComponent))
        }
        let outcomes = list.map { e in RenameOutcome(newName: (e.from as NSString).lastPathComponent, willRename: true, problem: nil, changed: true) }
        let r = apply(rows: rows, preview: RenamePreview(outcomes: outcomes), decide: { _ in .skip })
        let failures = r.failures.map { f -> String in
            let name = (f.path as NSString).lastPathComponent
            if f.reason == RenameProblem.unreachable.text { return Lf(L("%@ isn't where it was renamed to any more."), name) }
            if f.reason == L("Another item already has this name.") { return Lf(L("%@ can't go back: its old name is taken."), name) }
            return "\(name): \(f.reason)"
        }
        return (r.renamed.count, failures)
    }
}

/// Recent search and replace strings: newest first, a reused string moves to the top, at most `limit`.
public enum RecentList {
    public static func add(_ s: String, to list: [String], limit: Int) -> [String] {
        guard !s.isEmpty, limit > 0 else { return Array(list.prefix(max(0, limit))) }
        return Array(([s] + list.filter { $0 != s }).prefix(limit))
    }
}

/// A saved set of rename options.
public struct RenamePreset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var options: RenameOptions
    public init(id: String = UUID().uuidString, name: String, options: RenameOptions) { self.id = id; self.name = name; self.options = options }
}

/// Preset files (export and import): `{"kind": "grabwell-rename-presets", "presets": [...]}`.
public enum RenamePresetFile {
    public static let kind = "grabwell-rename-presets"
    struct Doc: Codable { var kind: String; var presets: [RenamePreset] }
    public static func encode(_ p: [RenamePreset]) -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(Doc(kind: kind, presets: p))) ?? Data()
    }
    public static func decode(_ d: Data) throws -> [RenamePreset] {
        guard let doc = try? JSONDecoder().decode(Doc.self, from: d), doc.kind == kind else {
            throw ToolboxFileError(L("This isn't a rename presets file."))
        }
        return doc.presets
    }
    /// Imported presets keep their names; a clash gets " (2)", " (3)"….
    public static func merge(_ incoming: [RenamePreset], into list: [RenamePreset]) -> [RenamePreset] {
        var out = list
        for var p in incoming {
            p.id = UUID().uuidString
            p.name = UniqueName.next(p.name, taken: Set(out.map(\.name)))
            out.append(p)
        }
        return out
    }
}

/// A plain error with a message for the user.
public struct ToolboxFileError: Error, LocalizedError, Equatable {
    public var message: String
    public init(_ m: String) { message = m }
    public var errorDescription: String? { message }
}

public enum UniqueName {
    /// "Name", "Name (2)", "Name (3)"… the first not taken.
    public static func next(_ name: String, taken: Set<String>) -> String {
        if !taken.contains(name) { return name }
        var n = 2
        while taken.contains("\(name) (\(n))") { n += 1 }
        return "\(name) (\(n))"
    }

    /// A free file name in a folder: "name.ext", "name (1).ext", "name (2).ext"…
    public static func file(_ name: String, in folder: URL, isFolder: Bool = false, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL {
        var url = folder.appendingPathComponent(name)
        if !exists(url.path) { return url }
        let ext = isFolder ? "" : (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var n = 1
        repeat {
            url = folder.appendingPathComponent(base + " (\(n))" + (ext.isEmpty ? "" : "." + ext))
            n += 1
        } while exists(url.path) && n < 100_000
        return url
    }
}
