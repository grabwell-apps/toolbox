import Foundation

// MARK: Settings

public enum RowUnderline: String, Codable, CaseIterable, Sendable { case always, hover, never }
public enum ResultsView: String, Codable, CaseIterable, Sendable {
    case details, medium, large, extraLarge
    public var title: String {
        switch self { case .details: return L("Details"); case .medium: return L("Medium thumbnails"); case .large: return L("Large thumbnails"); case .extraLarge: return L("Extra large thumbnails") }
    }
    public var thumbnailSize: Double { switch self { case .details: return 0; case .medium: return 96; case .large: return 160; case .extraLarge: return 256 } }
}

/// What a new window or tab starts with: each part "last used" (nil) or fixed.
public struct HomeSearch: Codable, Equatable, Sendable {
    public var text: String? = ""
    public var filter: String? = "everything"
    public var match: MatchOptions? = nil
    public var columns: [String]? = nil
    public var sort: SortSpec? = nil
    public var view: ResultsView? = nil
    public init() {}
}

public struct SearchSettings: Codable, Equatable, Sendable {
    // Search box
    public var match = MatchOptions()
    public var syntax = SyntaxOptions()
    /// ms before searching (0 = at once).
    public var delay = 0
    /// Delay only applies while there are many results (above this many items in the index).
    public var delayOnlyForLargeIndex = false
    public var compositionDelay = 0
    public var hideWhenEmpty = false
    public var selectAllOnClick = false
    public var focusOnActivate = true
    // Results
    public var columns = ResultColumns.defaults
    public var sort = SortSpec()
    public var keepSort = true
    public var foldersFirst = true
    public var newestFirst = true
    public var largestFirst = true
    public var sizeStyle: SizeStyle = .decimal
    public var sizeUnit: ByteUnit = .auto
    public var highlight = true
    public var highlightColour = "#F5C400"
    public var alternateRows = true
    public var hoverHighlight = true
    /// Duplicates by a column: a line between groups, and its colour.
    public var groupDividers = true
    public var dividerColour = "#8E8E93"
    public var singleClickOpen = false
    public var underline: RowUnderline = .never
    public var keepSelection = false
    public var view: ResultsView = .details
    public var previewShown = false
    public var filterSidebar = true
    public var folderSidebar = false
    public var textScale = 100
    public var statusFormat = "%size% · %modified%"
    public var windowTitleFormat = "%search% – %app%"
    public var externalFileManager = ""
    // Acting on results
    /// Opening more than this many asks first (0 = never asks).
    public var openManyThreshold = 10
    public var quotePaths = false
    public var renameSelectsStem = true
    public var confirmPermanentDelete = true
    public var closeAfterOpen = false
    public var thumbnailsInLists = false
    // History
    public var historyOn = false
    public var historyDays = 90
    public var runHistoryOn = true
    public var runHistoryDays = 0
    public var omissionsOn = true
    public var journalOn = true
    public var journalMax = 5000
    /// Slow properties and file text remembered in the background (Settings › File Search › Index properties).
    public var propertyIndex = PropertyIndexSettings()
    // Windows
    public var home = HomeSearch()
    public var restoreSession = false
    public var newSearchesInTabs = false
    /// Keep the index in memory between searches (from the app's start, once it exists). Off: it is loaded when a
    /// search window opens and saved and released `releaseMinutes` after the last one closes; changes made meanwhile
    /// are caught up from macOS's change history when it is loaded again.
    public var keepIndexLoaded = false
    public var releaseMinutes = 5
    // Index
    public var index = IndexSettings()
    public init() {}

    /// The index starts with the app only when it is kept in memory and already exists (the first search window
    /// builds it): a Mac that never searches never walks its disk or follows its file changes.
    public func startsIndexAtLaunch(indexExists: Bool) -> Bool { keepIndexLoaded && indexExists }

    /// Whether a running index with no search window left is saved and released.
    public func releasesIndex(windowsOpen: Int, busy: Bool) -> Bool { !keepIndexLoaded && windowsOpen == 0 && !busy }
}

// MARK: Filters, bookmarks, macros

public struct SearchFilter: Codable, Equatable, Identifiable, Sendable {
    public var id: String = UUID().uuidString
    public var name: String
    public var search: String
    /// Typing `name:` (or the macro word alone) in the box uses this filter's search.
    public var macro: String = ""
    public var match: MatchOptions? = nil
    public var columns: [String]? = nil
    public var sort: SortSpec? = nil
    public var shortcut: String = ""
    public var separator = false
    public init(id: String = UUID().uuidString, name: String, search: String, macro: String = "", separator: Bool = false) {
        self.id = id; self.name = name; self.search = search; self.macro = macro; self.separator = separator
    }
    public static func separatorItem() -> SearchFilter { SearchFilter(name: "", search: "", separator: true) }
}

public struct SearchBookmark: Codable, Equatable, Identifiable, Sendable {
    public var id: String = UUID().uuidString
    public var name: String
    public var search: String
    public var filter: String? = nil
    public var match: MatchOptions? = nil
    public var columns: [String]? = nil
    public var sort: SortSpec? = nil
    public var view: ResultsView? = nil
    /// A file list path instead of the main index.
    public var fileList: String? = nil
    public var folder = ""
    public var macro = ""
    public var separator = false
    /// The bookmark folder it is filed in (Organize Bookmarks); nil or empty = the top level.
    public var group: String? = nil
    public var groupName: String { group ?? "" }
    /// Offered as a global shortcut command.
    public var isCommand = false
    public init(name: String, search: String, folder: String = "") { self.name = name; self.search = search; self.folder = folder }
}

/// Filters, bookmarks and macros live in their own file (`Search/library.json`) so a change made outside the app
/// (another Mac via a synced folder, a text editor) can be noticed and offered for reloading.
public struct SearchLibrary: Codable, Equatable, Sendable {
    public var kind = SearchLibrary.kindTag
    public var filters: [SearchFilter] = SearchLibrary.builtInFilters
    public var bookmarks: [SearchBookmark] = []
    public var macros: [String: String] = [:]
    public init() {}
    public static let kindTag = "grabwell-search-library"

    public static let builtInFilters: [SearchFilter] = [
        SearchFilter(id: "everything", name: L("Everything"), search: ""),
        SearchFilter(id: "audio", name: L("Audio"), search: "audio:", macro: "audio"),
        SearchFilter(id: "zip", name: L("Compressed"), search: "zip:", macro: "zip"),
        SearchFilter(id: "doc", name: L("Document"), search: "doc:", macro: "doc"),
        SearchFilter(id: "exe", name: L("Executable"), search: "exe:", macro: "exe"),
        SearchFilter(id: "folder", name: L("Folder"), search: "folder:"),
        SearchFilter(id: "pic", name: L("Image"), search: "pic:", macro: "pic"),
        SearchFilter(id: "video", name: L("Video"), search: "video:", macro: "video"),
    ]

    public func filter(_ id: String?) -> SearchFilter? { filters.first { $0.id == id && !$0.separator } }

    /// Custom macros from filters and bookmarks plus the plain macro table (`av:` = `audio:|video:` style).
    public var allMacros: [String: String] {
        var m = macros
        for f in filters where !f.macro.isEmpty && !f.separator && QueryParser.macros[f.macro] == nil { m[f.macro.lowercased()] = f.search }
        for b in bookmarks where !b.macro.isEmpty && !b.separator { m[b.macro.lowercased()] = b.search }
        return m
    }

    /// The typed text combined with the chosen filter (the filter applies on top: `<typed> <filter>`).
    public func combined(_ text: String, filter id: String?) -> String {
        guard let f = filter(id), !f.search.isEmpty else { return text }
        let t = text.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? f.search : "<\(t)> <\(f.search)>"
    }

    public func encoded() -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }
    public static func decode(_ d: Data) throws -> SearchLibrary {
        guard let lib = try? JSONDecoder().decode(SearchLibrary.self, from: d), lib.kind == kindTag else {
            throw ToolboxFileError(L("This isn't a search filters and bookmarks file."))
        }
        return lib
    }
}

// MARK: History

/// Searches typed (off by default). Saved on Return or when acting on a result.
public struct SearchHistory: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable { public var text: String; public var count: Int; public var last: Date }
    public var entries: [Entry] = []
    public init() {}

    public mutating func add(_ text: String, now: Date = Date()) {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        if let k = entries.firstIndex(where: { $0.text == t }) { entries[k].count += 1; entries[k].last = now }
        else { entries.append(Entry(text: t, count: 1, last: now)) }
    }
    /// Newest first; with a prefix, entries starting with it come first (completion).
    public func suggestions(_ prefix: String = "", limit: Int = 20) -> [String] {
        let p = prefix.lowercased()
        let sorted = entries.sorted { $0.last > $1.last }
        let starts = sorted.filter { p.isEmpty || $0.text.lowercased().hasPrefix(p) }
        let contains = p.isEmpty ? [] : sorted.filter { !$0.text.lowercased().hasPrefix(p) && $0.text.lowercased().contains(p) }
        return Array((starts + contains).map(\.text).prefix(limit))
    }
    /// Completion for the box: the newest entry that starts with what was typed.
    public func completion(_ prefix: String) -> String? {
        guard !prefix.isEmpty else { return nil }
        return suggestions(prefix, limit: 1).first.flatMap { $0.lowercased().hasPrefix(prefix.lowercased()) && $0 != prefix ? $0 : nil }
    }
    public mutating func prune(days: Int, now: Date = Date()) {
        guard days > 0 else { return }
        let limit = now.addingTimeInterval(-Double(days) * 86400)
        entries.removeAll { $0.last < limit }
    }
    public mutating func remove(_ text: String) { entries.removeAll { $0.text == text } }
}

/// How often each file was opened from the app (raised on open, set by hand, kept N days).
public struct RunHistory: Codable, Equatable, Sendable {
    public var records: [String: RunRecord] = [:]
    public init() {}
    public mutating func opened(_ path: String, now: Date = Date()) {
        var r = records[path] ?? RunRecord(count: 0, last: now)
        r.count += 1; r.last = now
        records[path] = r
    }
    public mutating func set(_ path: String, count: Int, now: Date = Date()) {
        if count <= 0 { records[path] = nil } else { records[path] = RunRecord(count: count, last: records[path]?.last ?? now) }
    }
    public mutating func renamed(_ from: String, to: String) {
        for (p, r) in records where p == from || p.hasPrefix(from + "/") {
            records[p] = nil
            records[to + p.dropFirst(from.count)] = r
        }
    }
    public mutating func prune(days: Int, now: Date = Date()) {
        guard days > 0 else { return }
        let limit = now.addingTimeInterval(-Double(days) * 86400)
        records = records.filter { $0.value.last >= limit }
    }
    /// The item among `paths` opened most (Return from the search box).
    public func mostRun(_ paths: [String]) -> Int? {
        var best: (Int, Int)?
        for (k, p) in paths.enumerated() {
            guard let r = records[p] else { continue }
            if best == nil || r.count > best!.1 { best = (k, r.count) }
        }
        return best?.0
    }
}

/// Results hidden from every search without un-indexing them.
public struct Omissions: Codable, Equatable, Sendable {
    public var paths: [String] = []
    /// Name or path wildcards (`*.tmp`, `/Users/*/Library/Caches`).
    public var patterns: [String] = []
    public init() {}
    public mutating func add(_ p: String) { if !paths.contains(p) { paths.append(p) } }
    public mutating func remove(_ p: String) { paths.removeAll { $0 == p }; patterns.removeAll { $0 == p } }
    public var isEmpty: Bool { paths.isEmpty && patterns.isEmpty }

    public func exportCSV() -> Data {
        var out = "Kind,Value\n"
        for p in paths { out += "path," + CSV.quote(p) + "\n" }
        for p in patterns { out += "pattern," + CSV.quote(p) + "\n" }
        return Data(out.utf8)
    }
    public static func importCSV(_ d: Data) -> Omissions {
        var o = Omissions()
        let text = String(decoding: d, as: UTF8.self)
        for line in text.components(separatedBy: .newlines).dropFirst() where !line.isEmpty {
            let f = CSV.parseLine(line)
            guard f.count >= 2 else { if f.count == 1 { o.add(f[0]) }; continue }
            if f[0] == "pattern" { if !o.patterns.contains(f[1]) { o.patterns.append(f[1]) } } else { o.add(f[1]) }
        }
        return o
    }
}

/// Live list of changes noticed while the app runs (a ring buffer of the newest `max` entries).
public struct ChangeJournal: Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case created, deleted, modified, renamed, moved
        public var title: String {
            switch self { case .created: return L("Created"); case .deleted: return L("Deleted"); case .modified: return L("Modified"); case .renamed: return L("Renamed"); case .moved: return L("Moved") }
        }
    }
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var id: Int
        public var date: Date
        public var action: Action
        public var path: String
        public var newPath: String?
        public var isFolder: Bool
        public var size: Int64
        public var name: String { (path as NSString).lastPathComponent }
    }
    public private(set) var entries: [Entry] = []
    public var max: Int
    private var next = 0
    public init(max: Int = 5000) { self.max = max }

    public mutating func add(_ action: Action, path: String, newPath: String? = nil, isFolder: Bool = false, size: Int64 = 0, date: Date = Date()) {
        next += 1
        entries.append(Entry(id: next, date: date, action: action, path: path, newPath: newPath, isFolder: isFolder, size: size))
        if entries.count > max { entries.removeFirst(entries.count - max) }
    }
    /// A delete followed by a create of the same name in another folder (or another name in the same folder)
    /// within a second becomes one move or rename.
    public mutating func addPaired(created: [(String, Bool, Int64)], deleted: [(String, Bool, Int64)], date: Date = Date()) {
        var unmatched = created
        for d in deleted {
            let name = (d.0 as NSString).lastPathComponent, folder = (d.0 as NSString).deletingLastPathComponent
            if let k = unmatched.firstIndex(where: { ($0.0 as NSString).lastPathComponent == name && $0.1 == d.1 && $0.2 == d.2 }) {
                add(.moved, path: d.0, newPath: unmatched[k].0, isFolder: d.1, size: d.2, date: date); unmatched.remove(at: k)
            } else if let k = unmatched.firstIndex(where: { ($0.0 as NSString).deletingLastPathComponent == folder && $0.1 == d.1 && $0.2 == d.2 }) {
                add(.renamed, path: d.0, newPath: unmatched[k].0, isFolder: d.1, size: d.2, date: date); unmatched.remove(at: k)
            } else { add(.deleted, path: d.0, isFolder: d.1, size: d.2, date: date) }
        }
        for c in unmatched { add(.created, path: c.0, isFolder: c.1, size: c.2, date: date) }
    }
    public func filtered(_ text: String, actions: Set<Action>? = nil) -> [Entry] {
        let t = text.lowercased()
        return entries.filter { e in (actions?.contains(e.action) ?? true) && (t.isEmpty || e.path.lowercased().contains(t) || (e.newPath?.lowercased().contains(t) ?? false)) }
    }
    public mutating func clear() { entries.removeAll() }
    /// Deletes entries from the journal (the files are not touched).
    public mutating func remove(_ ids: Set<Int>) { entries.removeAll { ids.contains($0.id) } }
    public func csv() -> Data {
        let f = CSV.dateFormatter
        var out = "Date,Action,Path,New Path,Size\n"
        for e in entries { out += [f.string(from: e.date), e.action.rawValue, CSV.quote(e.path), CSV.quote(e.newPath ?? ""), String(e.size)].joined(separator: ",") + "\n" }
        return Data(out.utf8)
    }
}

// MARK: File operations and undo

/// One step the app did to files, kept so it can be undone (renames, moves, copies, Trash, new folders, dates).
public struct FileOperation: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case rename, move, copy, trash, newFolder, alias, setDates }
    public struct Pair: Codable, Equatable, Sendable {
        public var from: String
        public var to: String
        public init(from: String, to: String) { self.from = from; self.to = to }
    }
    public struct Dates: Codable, Equatable, Sendable {
        public var path: String
        public var created: Date?
        public var modified: Date?
        public var accessed: Date?
        public init(path: String, created: Date?, modified: Date?, accessed: Date?) { self.path = path; self.created = created; self.modified = modified; self.accessed = accessed }
    }
    public var id = UUID().uuidString
    public var kind: Kind
    public var date = Date()
    /// rename/move: original → new; copy/alias/newFolder: source → created; trash: original → place in the Trash.
    public var pairs: [Pair] = []
    /// setDates: the dates before the change (undo) and after (redo).
    public var before: [Dates] = []
    public var after: [Dates] = []
    public init(kind: Kind, pairs: [Pair] = []) { self.kind = kind; self.pairs = pairs }

    public var title: String {
        let n = max(pairs.count, before.count)
        let what = n == 1 ? "“" + ((pairs.first?.from ?? before.first?.path ?? "") as NSString).lastPathComponent + "”" : Lf(L("%d items"), n)
        switch kind {
        case .rename: return Lf(L("Rename %@"), what)
        case .move: return Lf(L("Move %@"), what)
        case .copy: return Lf(L("Copy %@"), what)
        case .trash: return Lf(L("Move %@ to the Trash"), what)
        case .newFolder: return Lf(L("New folder %@"), what)
        case .alias: return Lf(L("Make alias of %@"), what)
        case .setDates: return Lf(L("Set dates of %@"), what)
        }
    }

    /// What undoing does, as moves (from → to) and items to put in the Trash (created copies, aliases, folders).
    /// Undo never deletes outright: things the step created go to the Trash.
    public var undoMoves: [Pair] {
        switch kind {
        case .rename, .move, .trash: return pairs.map { Pair(from: $0.to, to: $0.from) }
        default: return []
        }
    }
    public var undoTrash: [String] {
        switch kind {
        case .copy, .alias, .newFolder: return pairs.map(\.to)
        default: return []
        }
    }
}

/// Undo and redo stacks of file operations (a window lists them; undoing a chosen step undoes the later ones first).
public struct UndoLog: Codable, Equatable, Sendable {
    public var done: [FileOperation] = []
    public var undone: [FileOperation] = []
    public var max = 100
    public init() {}
    public mutating func record(_ op: FileOperation) {
        done.append(op); undone.removeAll()
        if done.count > max { done.removeFirst(done.count - max) }
    }
    public var canUndo: Bool { !done.isEmpty }
    public var canRedo: Bool { !undone.isEmpty }
    /// Steps to undo (newest first) to get back to before `id`.
    public func stepsToUndo(through id: String) -> [FileOperation] {
        guard let k = done.firstIndex(where: { $0.id == id }) else { return [] }
        return done[k...].reversed()
    }
    public mutating func markUndone(_ op: FileOperation) {
        done.removeAll { $0.id == op.id }; undone.append(op)
    }
    public mutating func markRedone(_ op: FileOperation) {
        undone.removeAll { $0.id == op.id }; done.append(op)
    }
}

/// Questions asked before acting on results (all by the `System` gateway in the app).
public enum ResultAction {
    /// Opening more than `threshold` items asks first.
    public static func needsOpenConfirmation(count: Int, threshold: Int) -> Bool { threshold > 0 && count > threshold }

    public enum DeleteQuestion: Equatable {
        case oneFile(String), oneFolder(String), many(Int)
        public var id: String { switch self { case .oneFile: return "search.delete.file"; case .oneFolder: return "search.delete.folder"; case .many: return "search.delete.many" } }
        public var title: String {
            switch self {
            case .oneFile(let n): return Lf(L("Delete “%@” immediately?"), n)
            case .oneFolder(let n): return Lf(L("Delete the folder “%@” and everything in it immediately?"), n)
            case .many(let k): return Lf(L("Delete %d items immediately?"), k)
            }
        }
        public var text: String { L("This can't be undone: the items don't go to the Trash.") }
    }
    public static func deleteQuestion(_ items: [(name: String, isFolder: Bool)]) -> DeleteQuestion {
        if items.count == 1 { return items[0].isFolder ? .oneFolder(items[0].name) : .oneFile(items[0].name) }
        return .many(items.count)
    }

    /// Pasting into several selected folders asks first (the same files land in each).
    public static func pasteNeedsConfirmation(folders: Int) -> Bool { folders > 1 }

    /// "name 2.ext", "name 3.ext"… — the first name not taken.
    public static func keepBothName(_ name: String, exists: (String) -> Bool) -> String {
        let ext = (name as NSString).pathExtension, stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !exists(candidate) { return candidate }
            n += 1
        }
    }

    /// The text range selected when renaming (the stem, not the extension, when the option is on).
    public static func renameSelection(_ name: String, isFolder: Bool, stemOnly: Bool) -> NSRange {
        let full = NSRange(location: 0, length: (name as NSString).length)
        guard stemOnly, !isFolder else { return full }
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, (name as NSString).length > (ext as NSString).length + 1 else { return full }
        return NSRange(location: 0, length: (name as NSString).length - (ext as NSString).length - 1)
    }

    /// Paths copied as text (one per line), optionally in quotes.
    public static func pathText(_ paths: [String], quoted: Bool) -> String {
        paths.map { quoted ? "\"\($0)\"" : $0 }.joined(separator: "\n")
    }

    /// Names that can't be used for a rename (empty, `/`, `.` / `..`, a leading dot hides the item: allowed).
    public static func renameProblem(_ name: String) -> String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return L("A name can't be empty.") }
        if name.contains("/") || name.contains(":") { return L("A name can't contain “/” or “:”.") }
        if name == "." || name == ".." { return L("That name is reserved.") }
        if name.utf8.count > 255 { return L("That name is too long.") }
        return nil
    }
}

// MARK: Advanced search form

/// Builds a search from a form, for people who'd rather not learn the syntax.
public struct AdvancedSearch: Equatable, Sendable {
    public var allWords = ""
    public var anyWords = ""
    public var noneWords = ""
    public var phrase = ""
    public var contentPhrase = ""
    public var nameList = ""
    public var folder = ""
    public var subfolders = true
    public var kind: Kind = .any
    public var extensions = ""
    public var sizeMin = ""
    public var sizeMax = ""
    public var modifiedFrom: Date?
    public var modifiedTo: Date?
    public var matchCase = false
    public var wholeWords = false
    public enum Kind: String, CaseIterable, Sendable { case any, files, folders }
    public init() {}

    public var query: String {
        var parts: [String] = []
        func quoted(_ s: String) -> String { s.contains(" ") || s.contains("|") || s.contains("!") || s.contains("<") ? "\"\(s)\"" : s }
        func words(_ s: String) -> [String] { s.split(whereSeparator: { $0 == " " }).map(String.init) }
        if !folder.isEmpty { parts.append(subfolders ? quoted(folder.hasSuffix("/") ? folder : folder + "/") : "parent:" + quoted(folder)) }
        parts += words(allWords).map(quoted)
        let any = words(anyWords).map(quoted)
        if any.count == 1 { parts.append(any[0]) } else if any.count > 1 { parts.append("<" + any.joined(separator: "|") + ">") }
        parts += words(noneWords).map { "!" + quoted($0) }
        if !phrase.isEmpty { parts.append("\"\(phrase)\"") }
        let names = nameList.components(separatedBy: CharacterSet(charactersIn: ";\n")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !names.isEmpty { parts.append("<" + names.map { "name:=" + quoted($0) }.joined(separator: "|") + ">") }
        switch kind { case .any: break; case .files: parts.append("file:"); case .folders: parts.append("folder:") }
        let exts = extensions.replacingOccurrences(of: ",", with: ";").replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ".", with: "")
        if !exts.isEmpty { parts.append("ext:" + exts) }
        if !sizeMin.isEmpty && !sizeMax.isEmpty { parts.append("size:\(sizeMin)..\(sizeMax)") }
        else if !sizeMin.isEmpty { parts.append("size:>=\(sizeMin)") }
        else if !sizeMax.isEmpty { parts.append("size:<=\(sizeMax)") }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        if let a = modifiedFrom, let b = modifiedTo { parts.append("dm:\(f.string(from: a))..\(f.string(from: b))") }
        else if let a = modifiedFrom { parts.append("dm:>=\(f.string(from: a))") }
        else if let b = modifiedTo { parts.append("dm:<=\(f.string(from: b))") }
        if !contentPhrase.isEmpty { parts.append("content:" + quoted(contentPhrase)) }
        var q = parts.joined(separator: " ")
        if matchCase { q = "case:<" + q + ">" }
        if wholeWords { q = "ww:<" + q + ">" }
        return q
    }
}

// MARK: Session, title, status

public struct SearchTabState: Codable, Equatable, Sendable {
    public var text: String
    public var filter: String?
    public var match: MatchOptions
    public var columns: [String]
    public var sort: SortSpec
    public var view: ResultsView
    public var fileList: String?
    public init(text: String = "", filter: String? = nil, match: MatchOptions = MatchOptions(), columns: [String] = ResultColumns.defaults,
                sort: SortSpec = SortSpec(), view: ResultsView = .details, fileList: String? = nil) {
        self.text = text; self.filter = filter; self.match = match; self.columns = columns; self.sort = sort; self.view = view; self.fileList = fileList
    }

    /// A new tab from the home search, falling back to the last used values for parts set to "last used".
    public static func home(_ h: HomeSearch, last: SearchTabState) -> SearchTabState {
        SearchTabState(text: h.text ?? last.text, filter: h.filter ?? last.filter, match: h.match ?? last.match, columns: h.columns ?? last.columns,
                       sort: h.sort ?? last.sort, view: h.view ?? last.view, fileList: nil)
    }
}

public struct SearchSession: Codable, Equatable, Sendable {
    public var windows: [[SearchTabState]] = []
    public var closed: [SearchTabState] = []
    public init() {}
    public mutating func closedTab(_ t: SearchTabState) { closed.append(t); if closed.count > 20 { closed.removeFirst() } }
    public mutating func reopen() -> SearchTabState? { closed.popLast() }
}

/// Back and forward through searches in one tab.
public struct SearchNavigation: Equatable, Sendable {
    public private(set) var back: [String] = []
    public private(set) var forward: [String] = []
    public init() {}
    /// Called when a search settles (after a pause in typing); the previous text goes on the back stack.
    public mutating func moved(from old: String, to new: String) {
        guard old != new else { return }
        if back.last != old { back.append(old) }
        if back.count > 100 { back.removeFirst() }
        forward.removeAll()
    }
    public mutating func goBack(current: String) -> String? {
        guard let t = back.popLast() else { return nil }
        forward.append(current); return t
    }
    public mutating func goForward(current: String) -> String? {
        guard let t = forward.popLast() else { return nil }
        back.append(current); return t
    }
}

/// `%search%`, `%count%`, `%app%`, `%filter%`, `%size%`, `%modified%`, `%name%`, `%path%` in title and status formats.
public enum TextFormat {
    public static func render(_ format: String, _ values: [String: String]) -> String {
        var out = format
        for (k, v) in values { out = out.replacingOccurrences(of: "%\(k)%", with: v) }
        while let r = out.range(of: "%[a-z]+%", options: .regularExpression) { out.removeSubrange(r) }
        return out.trimmingCharacters(in: CharacterSet(charactersIn: " ·–-")).replacingOccurrences(of: "  ", with: " ")
    }
}

/// Where search words appear in a name, for highlighting (case- and accent-insensitive by default).
public enum Highlighter {
    public static func ranges(in text: String, terms: [String], matchCase: Bool = false) -> [NSRange] {
        let ns = text as NSString
        var out: [NSRange] = []
        let opts: NSString.CompareOptions = matchCase ? [] : [.caseInsensitive, .diacriticInsensitive]
        for t in terms where !t.isEmpty {
            let pieces = t.split(whereSeparator: { $0 == "*" || $0 == "?" }).map(String.init)
            for p in pieces where !p.isEmpty {
                var from = 0
                while from < ns.length {
                    let r = ns.range(of: p, options: opts, range: NSRange(location: from, length: ns.length - from))
                    if r.location == NSNotFound { break }
                    out.append(r); from = r.location + max(r.length, 1)
                }
            }
        }
        return merge(out)
    }
    static func merge(_ rs: [NSRange]) -> [NSRange] {
        let sorted = rs.sorted { $0.location < $1.location }
        var out: [NSRange] = []
        for r in sorted {
            if let last = out.last, r.location <= last.location + last.length {
                out[out.count - 1].length = max(last.location + last.length, r.location + r.length) - last.location
            } else { out.append(r) }
        }
        return out
    }
}

/// Type-to-jump in the list: letters typed within a second build a prefix; the next matching name is selected.
public struct TypeToJump: Equatable, Sendable {
    public private(set) var typed = ""
    private var last: Date = .distantPast
    public init() {}
    public mutating func type(_ s: String, now: Date = Date()) -> String {
        if now.timeIntervalSince(last) > 1.0 { typed = "" }
        typed += s; last = now
        return typed
    }
    public mutating func clear() { typed = "" }
    /// The first name at or after `start` (wrapping) beginning with the typed text.
    public static func find(_ prefix: String, in names: [String], start: Int) -> Int? {
        guard !names.isEmpty, !prefix.isEmpty else { return nil }
        let p = prefix.lowercased()
        for k in 0..<names.count {
            let i = (start + k) % names.count
            if names[i].lowercased().hasPrefix(p) { return i }
        }
        return nil
    }
}

/// What to turn off to save memory (settings › Index), from the current settings and index size.
public enum MemoryGuidance {
    public static func tips(_ s: IndexSettings, items: Int) -> [String] {
        var out: [String] = []
        let perMillion = { (bytes: Int) in Lf(L("about %@ per million items"), SizeText.format(Int64(bytes) * 1_000_000)) }
        if s.dateAccessed { out.append(L("Turn off Date accessed: ") + perMillion(4)) }
        if s.recentChanges { out.append(L("Turn off Recent changes: ") + perMillion(4)) }
        if s.folderSizes { out.append(L("Turn off Folder sizes (searches by size then skip folders): saves the time to add them up, little memory.")) }
        if !s.skipHidden { out.append(L("Leave out hidden files: most of them are app and system data.")) }
        out.append(L("Leave out folders you never search (Library caches, build folders, package folders)."))
        if items > 5_000_000 { out.append(L("Index only the volumes you search; leave out large backup or archive drives.")) }
        return out
    }
}
