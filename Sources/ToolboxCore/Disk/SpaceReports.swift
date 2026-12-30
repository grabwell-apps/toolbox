import Foundation

/// One row of the folder tree as shown: an item, or a group of loose files ("[N files in …]") or of small items.
public struct SpaceRow: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case item, looseFiles, smallItems }
    public var kind: Kind
    public var node: Int32
    /// For groups: the folder they belong to and the items inside.
    public var members: [Int32]
    public var depth: Int
    public var value: Int64
    public init(kind: Kind, node: Int32, members: [Int32] = [], depth: Int, value: Int64) {
        self.kind = kind; self.node = node; self.members = members; self.depth = depth; self.value = value
    }
}

public enum SpaceSort: String, Codable, CaseIterable, Sendable {
    case size, name, files, modified
    public var title: String {
        switch self { case .size: return L("By Size"); case .name: return L("By Name"); case .files: return L("By File Count"); case .modified: return L("By Date Modified") }
    }
}

/// The visible rows of the tree for the expanded folders.
public enum SpaceOutline {
    /// - looseFilesMinimum: a folder's files are grouped into one row when there are at least this many (0 = never).
    /// - maxRowsPerFolder: the rest of a long folder becomes one "smaller items" row (expand it to see them).
    public static func rows(_ tree: SpaceTree, root: Int32, expanded: Set<Int32>, measure: SizeMeasure, sort: SpaceSort = .size, ascending: Bool = false,
                            looseFilesMinimum: Int = 0, expandedGroups: Set<Int32> = [], maxRowsPerFolder: Int = 500,
                            packagesAsFiles: Bool = true, hidden: ((Int32) -> Bool)? = nil) -> [SpaceRow] {
        var out: [SpaceRow] = []
        guard tree.count > 0 else { return out }
        func add(_ n: Int32, depth: Int) {
            var kids = tree.children(n).filter { hidden?($0) != true }
            kids = ordered(tree, kids, measure: measure, sort: sort, ascending: ascending)
            var files: [Int32] = []
            if looseFilesMinimum > 0 {
                files = kids.filter { !tree.isFolder($0) }
                if files.count >= looseFilesMinimum && !expandedGroups.contains(n) { kids.removeAll { !tree.isFolder($0) } } else { files = [] }
            }
            var shown = kids
            var rest: [Int32] = []
            if shown.count > maxRowsPerFolder && !expandedGroups.contains(-n - 1) { rest = Array(shown[maxRowsPerFolder...]); shown = Array(shown[..<maxRowsPerFolder]) }
            var looseAdded = files.isEmpty
            let looseValue = files.reduce(Int64(0)) { $0 + tree.value($1, measure) }
            for k in shown {
                if !looseAdded && sort == .size && !ascending && looseValue >= tree.value(k, measure) {
                    out.append(SpaceRow(kind: .looseFiles, node: n, members: files, depth: depth, value: looseValue)); looseAdded = true
                }
                out.append(SpaceRow(kind: .item, node: k, depth: depth, value: tree.value(k, measure)))
                if expanded.contains(k) && tree.isFolder(k) && !(packagesAsFiles && tree.flags(k).contains(.package)) { add(k, depth: depth + 1) }
            }
            if !looseAdded { out.append(SpaceRow(kind: .looseFiles, node: n, members: files, depth: depth, value: looseValue)) }
            if !rest.isEmpty { out.append(SpaceRow(kind: .smallItems, node: n, members: rest, depth: depth, value: rest.reduce(Int64(0)) { $0 + tree.value($1, measure) })) }
        }
        add(root, depth: 0)
        return out
    }

    public static func ordered(_ tree: SpaceTree, _ items: [Int32], measure: SizeMeasure, sort: SpaceSort, ascending: Bool) -> [Int32] {
        items.sorted { a, b in
            let r: Bool
            switch sort {
            case .size:
                let x = tree.value(a, measure), y = tree.value(b, measure)
                if x == y { return tree.name(a).localizedStandardCompare(tree.name(b)) == .orderedAscending }
                r = x < y
            case .name: r = tree.name(a).localizedStandardCompare(tree.name(b)) == .orderedAscending
            case .files:
                let x = tree.files[Int(a)], y = tree.files[Int(b)]
                if x == y { return tree.name(a).localizedStandardCompare(tree.name(b)) == .orderedAscending }
                r = x < y
            case .modified:
                let x = tree.newest[Int(a)], y = tree.newest[Int(b)]
                if x == y { return tree.name(a).localizedStandardCompare(tree.name(b)) == .orderedAscending }
                r = x < y
            }
            // Size, files and dates read largest/newest first unless reversed; names A–Z unless reversed.
            return sort == .name ? (ascending ? r : !r) : (ascending ? r : !r)
        }
    }

    /// Folders to expand for "expand to level N" (1–6) below `root`; `files` also opens folders holding only files.
    public static func expansion(_ tree: SpaceTree, root: Int32, level: Int) -> Set<Int32> {
        var out: Set<Int32> = [root]
        guard level > 0 else { return out }
        var frontier: [Int32] = [root]
        for _ in 0..<level {
            var next: [Int32] = []
            for f in frontier { for c in tree.children(f) where tree.isFolder(c) { out.insert(c); next.append(c) } }
            frontier = next
        }
        return out
    }

    /// Folders whose name contains the text (not case sensitive), in tree order.
    public static func findFolders(_ tree: SpaceTree, root: Int32, named text: String, limit: Int = 200) -> [Int32] {
        guard !text.isEmpty else { return [] }
        var out: [Int32] = []
        tree.walk(root) { n in
            if out.count >= limit { return false }
            if tree.isFolder(n) && tree.name(n).localizedCaseInsensitiveContains(text) { out.append(n) }
            return true
        }
        return out
    }

    /// Files whose name contains the text (the map's search highlights them).
    public static func matchingFiles(_ tree: SpaceTree, root: Int32, text: String, limit: Int = 5000) -> Set<Int32> {
        guard !text.isEmpty else { return [] }
        var out = Set<Int32>()
        tree.walk(root) { n in
            if out.count >= limit { return false }
            if !tree.isFolder(n) && tree.name(n).localizedCaseInsensitiveContains(text) { out.insert(n) }
            return true
        }
        return out
    }
}

/// Summaries of a scan: file types, largest files, quick duplicates.
public enum SpaceStats {
    public struct TypeRow: Equatable, Sendable {
        public var ext: String
        public var kind: FileKind
        public var logical: Int64
        public var allocated: Int64
        public var files: Int
    }

    public static func types(_ tree: SpaceTree, root: Int32) -> [TypeRow] {
        var map: [String: TypeRow] = [:]
        tree.walk(root) { n in
            if !tree.isFolder(n) && !tree.flags(n).contains(.symlink) {
                let e = tree.ext(n)
                var r = map[e] ?? TypeRow(ext: e, kind: FileKind.of(ext: e), logical: 0, allocated: 0, files: 0)
                r.logical += tree.logical[Int(n)]; r.allocated += tree.allocated[Int(n)]; r.files += 1
                map[e] = r
            }
            return true
        }
        return map.values.sorted { $0.allocated != $1.allocated ? $0.allocated > $1.allocated : $0.ext < $1.ext }
    }

    public static func typesCSV(_ rows: [TypeRow], total: Int64, separator: String = ",") -> String {
        var out = [L("Extension"), L("Kind"), L("Size"), L("Space on disk"), L("Percent"), L("Files")].joined(separator: separator) + "\n"
        for r in rows {
            let pct = total > 0 ? String(format: "%.2f", Double(r.allocated) * 100 / Double(total)) : "0"
            out += [CSVText.field(r.ext.isEmpty ? L("(no extension)") : r.ext, separator), CSVText.field(r.kind.title, separator), "\(r.logical)", "\(r.allocated)", pct, "\(r.files)"].joined(separator: separator) + "\n"
        }
        return out
    }

    /// The largest files under `root` (0 = all, still sorted). Uses a bounded list, so it stays quick on big scans.
    public static func largest(_ tree: SpaceTree, root: Int32, measure: SizeMeasure, limit: Int) -> [Int32] {
        var all: [Int32] = []
        tree.walk(root) { n in if !tree.isFolder(n) && !tree.flags(n).contains(.symlink) { all.append(n) }; return true }
        let m = measure == .count ? .allocated : measure
        if limit > 0 && all.count > limit * 4 {
            // Partial selection: keep only candidates at least as large as the limit-th largest seen so far.
            var top = Array(all.prefix(limit)).sorted { tree.value($0, m) > tree.value($1, m) }
            var floor = tree.value(top.last ?? 0, m)
            for n in all.dropFirst(limit) where tree.value(n, m) > floor {
                top.append(n)
                if top.count > limit * 2 { top.sort { tree.value($0, m) > tree.value($1, m) }; top.removeLast(top.count - limit); floor = tree.value(top.last!, m) }
            }
            all = top
        }
        all.sort { tree.value($0, m) != tree.value($1, m) ? tree.value($0, m) > tree.value($1, m) : $0 < $1 }
        return limit > 0 ? Array(all.prefix(limit)) : all
    }

    /// Quick duplicates (no content check): files with the same name and size (and date). Groups of 2+.
    public enum QuickMode: String, Codable, CaseIterable, Sendable { case off, nameSize, nameSizeDate
        public var title: String {
            switch self { case .off: return L("Off"); case .nameSize: return L("Same name and size"); case .nameSizeDate: return L("Same name, size and date") }
        }
    }
    public static func quickDuplicates(_ tree: SpaceTree, root: Int32, mode: QuickMode, minSize: Int64 = 1) -> [[Int32]] {
        guard mode != .off else { return [] }
        struct Key: Hashable { let name: String; let size: Int64; let date: Int32 }
        var map: [Key: [Int32]] = [:]
        tree.walk(root) { n in
            if !tree.isFolder(n), !tree.flags(n).contains(.symlink), !tree.flags(n).contains(.hardlinkSecondary), tree.logical[Int(n)] >= minSize {
                map[Key(name: tree.name(n).lowercased(), size: tree.logical[Int(n)], date: mode == .nameSizeDate ? tree.modified[Int(n)] : 0), default: []].append(n)
            }
            return true
        }
        return map.values.filter { $0.count > 1 }.sorted { tree.logical[Int($0[0])] * Int64($0.count) > tree.logical[Int($1[0])] * Int64($1.count) }
    }
}

/// Text helpers for CSV and TSV files.
public enum CSVText {
    public static func field(_ s: String, _ sep: String) -> String {
        if sep == "\t" { return s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ") }
        if s.contains(sep) || s.contains("\"") || s.contains("\n") || s.hasPrefix(" ") { return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return s
    }

    /// Splits one CSV line (quotes, doubled quotes).
    public static func split(_ line: String, _ sep: Character) -> [String] {
        var out: [String] = [], cur = "", quoted = false
        var it = Array(line)
        var i = 0
        while i < it.count {
            let c = it[i]
            if quoted {
                if c == "\"" { if i + 1 < it.count && it[i + 1] == "\"" { cur.append("\""); i += 1 } else { quoted = false } } else { cur.append(c) }
            } else if c == "\"" { quoted = true } else if c == sep { out.append(cur); cur = "" } else { cur.append(c) }
            i += 1
        }
        out.append(cur)
        it = []
        return out
    }
}

/// Export of a scan to CSV or TSV.
public struct SpaceExportOptions: Codable, Equatable, Sendable {
    public enum What: String, Codable, CaseIterable, Sendable { case tree, files, selection
        public var title: String { switch self { case .tree: return L("Folder tree"); case .files: return L("File list"); case .selection: return L("Selection only") } }
    }
    public var what: What = .tree
    public var tab = false
    /// 0 = every level.
    public var maxDepth = 0
    public var includeFiles = true
    public var includeFolders = true
    public var headers = true
    public var splitName = false
    public var percentOfParent = true
    public var modified = true
    public var counts = true
    public var allocated = true
    public var flagsColumn = false
    public var driveInfo = false
    public init() {}
}

public enum SpaceExport {
    public static func text(_ tree: SpaceTree, root: Int32, selection: [Int32] = [], options o: SpaceExportOptions, volume: VolumeFigures? = nil) -> String {
        let sep = o.tab ? "\t" : ","
        var out = ""
        if o.driveInfo, let v = volume {
            out += [L("Total"), "\(v.total)", L("Used"), "\(v.used)", L("Free"), "\(v.free)", L("Purgeable"), "\(v.purgeable)"].joined(separator: sep) + "\n"
        }
        var header: [String] = []
        if o.splitName { header += [L("Folder"), L("Name"), L("Extension")] } else { header.append(L("Path")) }
        header.append(L("Size"))
        if o.allocated { header.append(L("Space on disk")) }
        if o.percentOfParent { header.append(L("Percent of parent")) }
        if o.counts { header += [L("Files"), L("Folders")] }
        if o.modified { header.append(L("Modified")) }
        if o.flagsColumn { header.append(L("Flags")) }
        if o.headers { out += header.joined(separator: sep) + "\n" }
        let iso = ISO8601DateFormatter()
        let baseDepth = tree.depth(root)
        func row(_ n: Int32) {
            let path = tree.path(n)
            var cols: [String] = []
            if o.splitName {
                let folder = (path as NSString).deletingLastPathComponent
                let name = tree.name(n)
                let ext = tree.isFolder(n) ? "" : tree.ext(n)
                cols += [CSVText.field(folder, sep), CSVText.field((name as NSString).lastPathComponent, sep), ext]
            } else { cols.append(CSVText.field(tree.isFolder(n) && !path.hasSuffix("/") ? path + "/" : path, sep)) }
            cols.append("\(tree.logical[Int(n)])")
            if o.allocated { cols.append("\(tree.allocated[Int(n)])") }
            if o.percentOfParent {
                let p = tree.parent[Int(n)]
                let pv = p >= 0 ? tree.allocated[Int(p)] : tree.allocated[Int(n)]
                cols.append(pv > 0 ? String(format: "%.1f", Double(tree.allocated[Int(n)]) * 100 / Double(pv)) : "0")
            }
            if o.counts { cols += ["\(tree.files[Int(n)])", "\(tree.folders[Int(n)])"] }
            if o.modified { cols.append(tree.date(tree.isFolder(n) ? tree.newest[Int(n)] : tree.modified[Int(n)]).map { iso.string(from: $0) } ?? "") }
            if o.flagsColumn { cols.append(SpaceExport.flagText(tree.flags(n))) }
            out += cols.joined(separator: sep) + "\n"
        }
        switch o.what {
        case .selection:
            for n in selection { row(n) }
        case .files:
            for n in SpaceStats.largest(tree, root: root, measure: .allocated, limit: 0) { row(n) }
        case .tree:
            tree.walk(root) { n in
                let d = tree.depth(n) - baseDepth
                if o.maxDepth > 0 && d > o.maxDepth { return false }
                if tree.flags(n).contains(.virtualRoot) { return true }
                let isF = tree.isFolder(n)
                if (isF && o.includeFolders) || (!isF && o.includeFiles) { row(n) }
                return true
            }
        }
        return out
    }

    public static func flagText(_ f: SpaceFlags) -> String {
        var s = ""
        if f.contains(.hidden) { s += "H" }
        if f.contains(.hardlink) { s += "L" }
        if f.contains(.clone) { s += "C" }
        if f.contains(.compressed) { s += "Z" }
        if f.contains(.cloud) { s += "O" }
        if f.contains(.symlink) { s += "S" }
        if f.contains(.package) { s += "P" }
        if f.contains(.unreadable) { s += "R" }
        return s
    }

    /// "64.82 GB /Users/…" lines for the clipboard.
    public static func sizeLines(_ tree: SpaceTree, _ nodes: [Int32], measure: SizeMeasure, style: SizeStyle) -> String {
        nodes.map { n in
            let v = tree.value(n, measure)
            return (measure == .count ? Lf(L("%d files"), v) : SizeText.format(v, style: style)) + " " + tree.path(n)
        }.joined(separator: "\n")
    }
}

/// Saving a scan and loading it later (here or on another Mac). Plain text: a header, then one line per item, depth
/// first: depth, flags, size, space on disk, modified, name. Readable and diffable; errors name the line.
public enum SpaceArchive {
    public static let magic = "GWSPACE 1"
    public static let fileExtension = "gwspace"

    public static func encode(_ tree: SpaceTree) -> Data {
        var s = magic + "\n"
        let iso = ISO8601DateFormatter()
        s += "scanned\t\(iso.string(from: tree.scannedAt))\n"
        s += "duration\t\(tree.duration)\n"
        if !tree.filterName.isEmpty { s += "filter\t\(tree.filterName.replacingOccurrences(of: "\t", with: " "))\n" }
        if !tree.comment.isEmpty { s += "comment\t\(tree.comment.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: " "))\n" }
        if let v = tree.volume { s += "volume\t\(v.total)\t\(v.free)\t\(v.availableImportant)\n" }
        s += "cloud\t\(tree.cloudBytes)\t\(tree.cloudFiles)\n"
        if tree.cancelled { s += "cancelled\n" }
        for p in tree.unreadable { s += "unreadable\t\(p.path)\t\(p.reason)\n" }
        s += "items\n"
        guard tree.count > 0 else { return Data(s.utf8) }
        let base = tree.depth(0)
        tree.walk(0) { n in
            let pb = tree.privateBytes[n].map { "\t\($0)" } ?? ""
            s += "\(tree.depth(n) - base)\t\(tree.flags(n).rawValue)\t\(tree.isFolder(n) ? 0 : tree.logical[Int(n)])\t\(tree.isFolder(n) ? 0 : tree.allocated[Int(n)])\t\(tree.modified[Int(n)])\t\(tree.name(n).replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " "))\(pb)\n"
            return true
        }
        return Data(s.utf8)
    }

    public struct LoadError: Error, LocalizedError, Equatable {
        public var line: Int
        public var message: String
        public var errorDescription: String? { line > 0 ? Lf(L("Line %d: %@"), line, message) : message }
    }

    /// Estimated memory a file would take once loaded (for the "needs more memory than this Mac has" warning).
    public static func estimatedMemory(fileSize: Int64) -> Int64 { fileSize * 2 }

    public static func decode(_ data: Data) throws -> SpaceTree {
        guard let text = String(data: data, encoding: .utf8) else { throw LoadError(line: 0, message: L("The file isn't text.")) }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).makeIterator()
        guard let first = lines.next(), first == magic else {
            if text.hasPrefix(L("Path")) || text.contains(",") { return try importCSV(text) }
            throw LoadError(line: 1, message: L("This isn't a saved scan."))
        }
        let tree = SpaceTree()
        tree.loadedFromFile = true
        let iso = ISO8601DateFormatter()
        var lineNo = 1
        var inItems = false
        var stack: [(node: Int32, depth: Int)] = []
        var pendingChildren: [Int32: (Int32, Int32)] = [:]
        while let raw = lines.next() {
            lineNo += 1
            if raw.isEmpty { continue }
            let cols = raw.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if !inItems {
                switch cols[0] {
                case "scanned": tree.scannedAt = cols.count > 1 ? iso.date(from: cols[1]) ?? Date() : Date()
                case "duration": tree.duration = cols.count > 1 ? Double(cols[1]) ?? 0 : 0
                case "filter": tree.filterName = cols.count > 1 ? cols[1] : ""
                case "comment": tree.comment = cols.count > 1 ? cols[1].replacingOccurrences(of: "\\n", with: "\n") : ""
                case "volume":
                    guard cols.count >= 4, let t = Int64(cols[1]), let f = Int64(cols[2]), let a = Int64(cols[3]) else { throw LoadError(line: lineNo, message: L("The volume figures are damaged.")) }
                    tree.volume = VolumeFigures(total: t, free: f, availableImportant: a)
                case "cloud": tree.cloudBytes = cols.count > 1 ? Int64(cols[1]) ?? 0 : 0; tree.cloudFiles = cols.count > 2 ? Int(cols[2]) ?? 0 : 0
                case "cancelled": tree.cancelled = true
                case "unreadable": if cols.count >= 3 { tree.unreadable.append(SpaceProblem(path: cols[1], reason: cols[2])) }
                case "items": inItems = true
                default: break   // later versions may add lines: skip what we don't know
                }
                continue
            }
            guard cols.count >= 6, let depth = Int(cols[0]), let fl = UInt32(cols[1]), let l = Int64(cols[2]), let a = Int64(cols[3]), let m = Int32(cols[4]) else {
                throw LoadError(line: lineNo, message: L("This line isn't a scan item."))
            }
            while let last = stack.last, last.depth >= depth { stack.removeLast() }
            if depth > 0 && stack.isEmpty { throw LoadError(line: lineNo, message: L("An item has no folder above it.")) }
            if let last = stack.last, depth != last.depth + 1 { throw LoadError(line: lineNo, message: L("An item skips a level.")) }
            let parent = stack.last?.node ?? -1
            if depth == 0 && tree.count > 0 { throw LoadError(line: lineNo, message: L("The file holds more than one top item.")) }
            let k = tree.append(name: cols[5], parent: parent, flags: SpaceFlags(rawValue: fl), logical: l, allocated: a, modified: m)
            if cols.count >= 7, let pb = Int64(cols[6]) { tree.privateBytes[k] = pb }
            if parent >= 0 {
                if let (s, c) = pendingChildren[parent] {
                    // Children must be contiguous: depth-first order breaks that, so collect and rebuild below.
                    pendingChildren[parent] = (s, c + 1)
                } else { pendingChildren[parent] = (k, 1) }
            }
            stack.append((k, depth))
        }
        if !inItems { throw LoadError(line: lineNo, message: L("The file ends before its items.")) }
        if tree.count == 0 { throw LoadError(line: lineNo, message: L("The saved scan is empty.")) }
        // Depth-first order puts grandchildren between children: rebuild with children side by side.
        return rebuilt(tree)
    }

    /// Rebuilds a tree whose items were appended depth first (children not contiguous) using parent links only.
    static func rebuilt(_ t: SpaceTree) -> SpaceTree {
        var kids: [[Int32]] = Array(repeating: [], count: t.count)
        for i in 1..<max(1, t.count) where t.parent[i] >= 0 { kids[Int(t.parent[i])].append(Int32(i)) }
        let out = SpaceTree()
        out.copyInfo(from: t)
        var map: [Int32: Int32] = [0: out.append(name: t.name(0), parent: -1, flags: t.flags(0), logical: t.logical[0], allocated: t.allocated[0], modified: t.modified[0])]
        var queue: [Int32] = [0], qi = 0
        while qi < queue.count {
            let n = queue[qi]; qi += 1
            guard !kids[Int(n)].isEmpty, let np = map[n] else { continue }
            let start = Int32(out.count)
            for c in kids[Int(n)] {
                let k = out.append(name: t.name(c), parent: np, flags: t.flags(c), logical: t.logical[Int(c)], allocated: t.allocated[Int(c)], modified: t.modified[Int(c)])
                if let pb = t.privateBytes[c] { out.privateBytes[k] = pb }
                map[c] = k; queue.append(c)
            }
            out.setChildren(np, start: start, count: Int32(kids[Int(n)].count))
        }
        out.totalUp()
        out.loadedFromFile = true
        return out
    }

    /// An earlier CSV export (first column a path ending in / for folders, then size and space on disk) as a tree,
    /// to compare with today's scan.
    public static func importCSV(_ text: String) throws -> SpaceTree {
        let sep: Character = text.contains("\t") ? "\t" : ","
        let tree = SpaceTree()
        tree.loadedFromFile = true
        var byPath: [String: Int32] = [:]
        var lineNo = 0
        var rootPath: String?
        for raw in text.split(separator: "\n") {
            lineNo += 1
            let cols = CSVText.split(String(raw), sep)
            guard cols.count >= 2 else { continue }
            if lineNo == 1 && Int64(cols[1]) == nil { continue }   // header
            var path = cols[0]
            let isFolder = path.hasSuffix("/") && path != "/"
            if isFolder { path.removeLast() }
            guard path.hasPrefix("/") || path == "/" else { throw LoadError(line: lineNo, message: L("The first column must be a full path.")) }
            guard let size = Int64(cols[1]) else { throw LoadError(line: lineNo, message: L("The size isn't a number.")) }
            let alloc = cols.count > 2 ? Int64(cols[2]) ?? size : size
            if rootPath == nil {
                rootPath = path
                byPath[path] = tree.append(name: path, parent: -1, flags: isFolder ? [.folder] : [], logical: size, allocated: alloc)
                continue
            }
            let parentPath = (path as NSString).deletingLastPathComponent
            guard let p = byPath[parentPath] else { throw LoadError(line: lineNo, message: L("The folder of this item isn't listed before it.")) }
            byPath[path] = tree.append(name: (path as NSString).lastPathComponent, parent: p, flags: isFolder ? [.folder] : [], logical: size, allocated: alloc)
        }
        guard tree.count > 0 else { throw LoadError(line: lineNo, message: L("No items found.")) }
        return rebuilt(tree)
    }
}

/// What deleting or trashing chosen items would really give back, and which items can't be removed.
public enum SpaceSafety {
    public enum Refusal: Equatable, Sendable {
        case requiredByMacOS, homeFolder, volumeRoot, timeMachine, otherUser, readOnly, groupRow, hiddenSpace, freeSpace, cloudApp, snapshot, missing
        public var text: String {
            switch self {
            case .requiredByMacOS: return L("Required by macOS")
            case .homeFolder: return L("Your home folder")
            case .volumeRoot: return L("A whole disk")
            case .timeMachine: return L("Time Machine data: use the Time Machine interface")
            case .otherUser: return L("Another user's files")
            case .readOnly: return L("On a read-only disk")
            case .groupRow: return L("Smaller objects: expand the group first")
            case .hiddenSpace: return L("Hidden space isn't a file")
            case .freeSpace: return L("Already free")
            case .cloudApp: return L("A cloud app's own folder (remove files inside it instead)")
            case .snapshot: return L("Another app's snapshot: use the app that created it")
            case .missing: return L("No longer there")
            }
        }
    }

    static let systemPaths = ["/System", "/Library", "/bin", "/sbin", "/usr", "/private", "/etc", "/var", "/tmp", "/cores", "/opt", "/Applications",
                              "/Users", "/Volumes", "/dev", "/Network"]

    /// Why an item can't be collected or deleted (nil = it can).
    public static func refusal(path: String, home: String, users: String = "/Users", isTimeMachine: Bool = false, readOnly: Bool = false, exists: Bool = true) -> Refusal? {
        if !exists { return .missing }
        if isTimeMachine { return .timeMachine }
        if readOnly { return .readOnly }
        if path == "/" || (path.hasPrefix("/Volumes/") && path.split(separator: "/").count == 2) { return .volumeRoot }
        if systemPaths.contains(path) || path.hasPrefix("/System/") || path.hasPrefix("/usr/") && !path.hasPrefix("/usr/local/") || path.hasPrefix("/bin/") || path.hasPrefix("/sbin/") { return .requiredByMacOS }
        if path == home { return .homeFolder }
        for cloud in ["Library/Mobile Documents", "Library/CloudStorage"] where path == home + "/" + cloud { return .cloudApp }
        if path.hasPrefix(users + "/"), !path.hasPrefix(home + "/"), path != home, !path.hasPrefix(users + "/Shared") {
            return .otherUser
        }
        return nil
    }

    /// Space really freed once these items are gone (and the Trash emptied): hard-linked files still linked elsewhere
    /// free nothing; clones free only what they hold alone. Folders count what's inside.
    public static func freed(_ tree: SpaceTree, _ nodes: [Int32]) -> (bytes: Int64, linked: Int, clones: Int) {
        var total: Int64 = 0, linked = 0, clones = 0
        var seen = Set<Int32>()
        for n in nodes {
            tree.walk(n) { k in
                guard seen.insert(k).inserted else { return false }
                if tree.isFolder(k) { return true }
                let f = tree.flags(k)
                if f.contains(.hardlink) { linked += 1; return true }
                if f.contains(.clone) {
                    clones += 1
                    total += tree.privateBytes[k] ?? 0
                    return true
                }
                total += tree.allocated[Int(k)]
                return true
            }
        }
        return (total, linked, clones)
    }
}
