import Foundation

/// One line of a file list.
public struct FileListEntry: Equatable, Sendable {
    public var path: String
    public var size: Int64
    public var modified: Date?
    public var created: Date?
    public var isFolder: Bool
    public var hidden: Bool
    public init(path: String, size: Int64 = 0, modified: Date? = nil, created: Date? = nil, isFolder: Bool = false, hidden: Bool = false) {
        self.path = path; self.size = size; self.modified = modified; self.created = created; self.isFolder = isFolder; self.hidden = hidden
    }
}

public enum FileListFormat: String, CaseIterable, Sendable {
    case efu, csv, txt, m3u, m3u8, tsv
    public var title: String {
        switch self {
        case .efu: return L("File list (EFU)")
        case .csv: return L("Comma-separated (CSV)")
        case .txt: return L("Plain text (one path per line)")
        case .m3u: return L("Playlist (M3U)")
        case .m3u8: return L("Playlist (M3U8, UTF-8)")
        case .tsv: return L("Tab-separated (TSV)")
        }
    }
    public static func from(extension e: String) -> FileListFormat? { FileListFormat(rawValue: e.lowercased()) }
}

/// File lists: CSV text files of names, sizes, dates and attributes (the EFU layout, so lists from other search
/// tools open too), plain path lists and playlists. They can be searched like the index, and added to it to search
/// offline discs, backups and removed drives.
public enum FileList {
    public struct ReadError: Error, LocalizedError { public var message: String; public var errorDescription: String? { message } }

    // FILETIME: 100-ns steps since 1601-01-01 (UTC).
    static let filetimeOffset: Double = 11_644_473_600
    static func filetime(_ d: Date?) -> String {
        guard let d else { return "" }
        return String(Int64((d.timeIntervalSince1970 + filetimeOffset) * 10_000_000))
    }
    static func date(filetime s: String) -> Date? {
        guard let v = Double(s), v > 0 else { return nil }
        return Date(timeIntervalSince1970: v / 10_000_000 - filetimeOffset)
    }

    public static func read(_ url: URL) throws -> [FileListEntry] {
        guard let data = try? Data(contentsOf: url) else { throw ReadError(message: Lf(L("“%@” couldn't be opened."), url.lastPathComponent)) }
        if let (idx, _) = try? FileIndex.decode(data) { return fromIndex(idx) }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(data: data, encoding: .windowsCP1252) else {
            throw ReadError(message: Lf(L("“%@” isn't a text file."), url.lastPathComponent))
        }
        return parse(text, format: FileListFormat.from(extension: url.pathExtension))
    }

    /// An old index opened as a file list (recovering names from it).
    public static func fromIndex(_ idx: FileIndex) -> [FileListEntry] {
        idx.read {
            var out: [FileListEntry] = []
            for k in 0..<idx.count {
                let i = UInt32(k)
                guard idx.isLive(i), !idx.flagSet(i).contains(.root) else { continue }
                out.append(FileListEntry(path: idx.path(i), size: idx.isFolder(i) ? 0 : idx.sizeOf(i), modified: FileIndex.date(idx.modifiedOf(i)),
                                         created: FileIndex.date(idx.createdOf(i)), isFolder: idx.isFolder(i), hidden: idx.flagSet(i).contains(.hidden)))
            }
            return out
        }
    }

    public static func parse(_ text: String, format: FileListFormat? = nil) -> [FileListEntry] {
        var lines = text.components(separatedBy: .newlines)
        if lines.first?.hasPrefix("\u{FEFF}") == true { lines[0].removeFirst() }
        lines = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first = lines.first else { return [] }
        let csvHeader = CSV.parseLine(first).map { $0.lowercased() }
        if format == .m3u || format == .m3u8 || first.hasPrefix("#EXTM3U") {
            return lines.filter { !$0.hasPrefix("#") }.map { FileListEntry(path: normalisePath($0)) }
        }
        if csvHeader.contains("filename") || csvHeader.contains("path") || csvHeader.contains("full path") || csvHeader.contains("name") {
            let col = { (names: [String]) in names.compactMap { csvHeader.firstIndex(of: $0) }.first }
            let pathCol = col(["filename", "full path", "path"]) ?? 0
            let nameCol = csvHeader.contains("filename") || csvHeader.contains("full path") ? nil : (csvHeader.contains("path") && csvHeader.contains("name") ? csvHeader.firstIndex(of: "name") : nil)
            let sizeCol = col(["size"]), dmCol = col(["date modified", "modified"]), dcCol = col(["date created", "created"]), attrCol = col(["attributes"])
            return lines.dropFirst().compactMap { line in
                let f = CSV.parseLine(line)
                guard pathCol < f.count else { return nil }
                var path = normalisePath(f[pathCol])
                if let n = nameCol, n < f.count { path = (path as NSString).appendingPathComponent(f[n]) }
                let attrs = attrCol.flatMap { $0 < f.count ? Int(f[$0]) : nil } ?? 0
                func dateField(_ c: Int?) -> Date? {
                    guard let c, c < f.count else { return nil }
                    return date(filetime: f[c]) ?? ISO8601DateFormatter().date(from: f[c]) ?? CSV.dateFormatter.date(from: f[c])
                }
                return FileListEntry(path: path, size: sizeCol.flatMap { $0 < f.count ? Int64(f[$0]) : nil } ?? 0, modified: dateField(dmCol),
                                     created: dateField(dcCol), isFolder: attrs & 0x10 != 0 || path.hasSuffix("/"), hidden: attrs & 0x2 != 0)
            }
        }
        return lines.map { FileListEntry(path: normalisePath($0), isFolder: $0.hasSuffix("/")) }
    }

    /// Windows paths (`C:\Users\x`) become `/C:/Users/x`; trailing slashes go.
    static func normalisePath(_ s: String) -> String {
        var p = s.trimmingCharacters(in: .whitespaces)
        if p.contains("\\") { p = p.replacingOccurrences(of: "\\", with: "/") }
        if p.count >= 2, p.dropFirst().first == ":", p.first!.isLetter { p = "/" + p }
        if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    public static func write(_ entries: [FileListEntry], format: FileListFormat) -> Data {
        var out = ""
        switch format {
        case .efu:
            out = "Filename,Size,Date Modified,Date Created,Attributes\r\n"
            for e in entries {
                let attrs = (e.isFolder ? 0x10 : 0) | (e.hidden ? 0x2 : 0)
                out += [CSV.quote(e.path, force: true), e.isFolder ? "" : String(e.size), filetime(e.modified), filetime(e.created), String(attrs)].joined(separator: ",") + "\r\n"
            }
        case .csv, .tsv:
            let sep = format == .csv ? "," : "\t"
            out = ["Path", "Size", "Date Modified", "Date Created", "Kind"].joined(separator: sep) + "\n"
            for e in entries {
                out += [format == .csv ? CSV.quote(e.path) : e.path, String(e.size), e.modified.map(CSV.dateFormatter.string) ?? "",
                        e.created.map(CSV.dateFormatter.string) ?? "", e.isFolder ? "folder" : "file"].joined(separator: sep) + "\n"
            }
        case .txt: out = entries.map(\.path).joined(separator: "\n") + (entries.isEmpty ? "" : "\n")
        case .m3u, .m3u8: out = "#EXTM3U\n" + entries.filter { !$0.isFolder }.map(\.path).joined(separator: "\n") + "\n"
        }
        if format == .m3u { return out.data(using: .windowsCP1252, allowLossyConversion: true) ?? Data(out.utf8) }
        return Data(out.utf8)
    }

    /// Adds a list to an index under one root (the folder all its paths share), creating the folders between.
    /// Call inside `index.write`.
    @discardableResult
    public static func add(_ entries: [FileListEntry], to index: FileIndex, label: String, listPath: String, rootFrom: String = "", rootTo: String = "") -> UInt32 {
        let start = UInt32(index.count)
        let mapped: [FileListEntry] = entries.map { e in
            var x = e
            if !rootFrom.isEmpty, x.path == rootFrom || x.path.hasPrefix(rootFrom.hasSuffix("/") ? rootFrom : rootFrom + "/") {
                x.path = rootTo + x.path.dropFirst(rootFrom.count)
            }
            return x
        }
        let root = commonFolder(mapped.map(\.path))
        let r = index.addRoot(path: root, display: root, kind: .fileList, label: label)
        index.updateRoot(r) { $0.volumeUUID = listPath }
        var folders: [String: UInt32] = [root: r]
        func folder(_ p: String) -> UInt32 {
            if let f = folders[p] { return f }
            let parentPath = (p as NSString).deletingLastPathComponent
            let parent = p == root || parentPath == p ? r : folder(parentPath.isEmpty ? "/" : parentPath)
            let f = index.add(FileIndex.NewItem(name: (p as NSString).lastPathComponent, isFolder: true), to: parent, sizes: false)
            folders[p] = f
            return f
        }
        for e in mapped where e.path != root && !e.path.isEmpty {
            let parentPath = (e.path as NSString).deletingLastPathComponent
            let parent = folder(parentPath.count < root.count ? root : parentPath)
            let item = FileIndex.NewItem(name: (e.path as NSString).lastPathComponent, isFolder: e.isFolder, size: e.size,
                                         modified: FileIndex.stamp(e.modified), created: FileIndex.stamp(e.created), flags: e.hidden ? [.hidden] : [])
            if e.isFolder {
                if let f = folders[e.path] { index.update(f, modified: item.modified, created: item.created) }
                else { folders[e.path] = index.add(item, to: parent, sizes: false) }
            } else {
                index.add(item, to: parent, sizes: false)
            }
        }
        index.recomputeFolderSizes(from: start)
        return r
    }

    static func commonFolder(_ paths: [String]) -> String {
        guard var common = paths.first.map({ ($0 as NSString).deletingLastPathComponent.split(separator: "/").map(String.init) }) else { return "/" }
        for p in paths.dropFirst() {
            let parts = (p as NSString).deletingLastPathComponent.split(separator: "/").map(String.init)
            var k = 0
            while k < common.count && k < parts.count && common[k] == parts[k] { k += 1 }
            common = Array(common.prefix(k))
            if common.isEmpty { break }
        }
        return "/" + common.joined(separator: "/")
    }

    /// A new index holding just this list (opened in its own search window).
    public static func index(_ entries: [FileListEntry], label: String, listPath: String) -> FileIndex {
        let idx = FileIndex()
        idx.write { _ = add(entries, to: idx, label: label, listPath: listPath) }
        return idx
    }

    /// A list made by walking a folder (command line `filelist`), with include/exclude patterns.
    public static func make(folder: String, subfolders: Bool = true, include: [String] = [], exclude: [String] = [], skipHidden: Bool = false) -> [FileListEntry] {
        let idx = FileIndex()
        var rules = IndexRules()
        rules.skipSystem = false
        rules.skipHidden = skipHidden
        rules.includeOnlyFiles = include
        rules.excludeFiles = exclude
        let r = idx.write { idx.addRoot(path: folder, kind: .folder) }
        IndexWalker(index: idx, rules: rules).walk(r, subfolders: subfolders)
        return fromIndex(idx)
    }
}

/// The file list editor's document: entries, add/remove/merge, update from disk, unsaved changes.
public struct FileListDocument: Equatable {
    public var entries: [FileListEntry] = []
    public var url: URL?
    public var dirty = false
    public init(entries: [FileListEntry] = [], url: URL? = nil) { self.entries = entries; self.url = url }

    public mutating func add(_ paths: [String], walkFolders: Bool = true) {
        var seen = Set(entries.map(\.path))
        for p in paths {
            guard let e = DirectoryReader.entry(p) else { continue }
            if !seen.contains(p) {
                entries.append(FileListEntry(path: p, size: e.size, modified: FileIndex.date(e.modified), created: FileIndex.date(e.created), isFolder: e.isFolder, hidden: e.isHidden))
                seen.insert(p)
            }
            if e.isFolder && walkFolders {
                for x in FileList.make(folder: p) where !seen.contains(x.path) { entries.append(x); seen.insert(x.path) }
            }
        }
        dirty = true
    }

    public mutating func remove(_ paths: Set<String>) {
        let before = entries.count
        entries.removeAll { paths.contains($0.path) }
        if entries.count != before { dirty = true }
    }

    /// Entries listed more than once (a list written by another app) keep their first copy; returns how many left.
    @discardableResult
    public mutating func removeDuplicates() -> Int {
        var seen = Set<String>()
        let before = entries.count
        entries = entries.filter { seen.insert($0.path).inserted }
        let gone = before - entries.count
        if gone > 0 { dirty = true }
        return gone
    }

    public mutating func merge(_ other: [FileListEntry]) {
        var seen = Set(entries.map(\.path))
        for e in other where !seen.contains(e.path) { entries.append(e); seen.insert(e.path) }
        dirty = true
    }

    /// Sizes and dates read again for entries that exist now; returns how many were missing.
    @discardableResult
    public mutating func updateFromDisk() -> Int {
        var missing = 0
        for k in entries.indices {
            guard let e = DirectoryReader.entry(entries[k].path) else { missing += 1; continue }
            entries[k].size = e.size; entries[k].modified = FileIndex.date(e.modified); entries[k].created = FileIndex.date(e.created)
        }
        dirty = true
        return missing
    }
}

/// Results written out: EFU, CSV, TXT, or copied as CSV/TSV, with the visible columns.
public enum ResultsExport {
    public static func export(_ items: [UInt32], index: FileIndex, columns: [String], format: FileListFormat,
                              value: (String, UInt32) -> String) -> Data {
        switch format {
        case .efu, .txt, .m3u, .m3u8:
            let entries: [FileListEntry] = index.read {
                items.map { i in FileListEntry(path: index.path(i), size: index.isFolder(i) ? 0 : index.sizeOf(i), modified: FileIndex.date(index.modifiedOf(i)),
                                               created: FileIndex.date(index.createdOf(i)), isFolder: index.isFolder(i), hidden: index.flagSet(i).contains(.hidden)) }
            }
            return FileList.write(entries, format: format)
        case .csv, .tsv:
            let sep = format == .csv ? "," : "\t"
            var out = columns.map { format == .csv ? CSV.quote(ResultColumns.title($0)) : ResultColumns.title($0) }.joined(separator: sep) + "\n"
            for i in items {
                out += columns.map { c in let v = value(c, i); return format == .csv ? CSV.quote(v) : v.replacingOccurrences(of: "\t", with: " ") }.joined(separator: sep) + "\n"
            }
            return Data(out.utf8)
        }
    }
}

/// Minimal CSV reading and writing (quotes, doubled quotes, commas inside quotes).
public enum CSV {
    public static func quote(_ s: String, force: Bool = false) -> String {
        if force || s.contains(",") || s.contains("\"") || s.contains("\n") || s.contains("\r") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }

    public static func parseLine(_ line: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inQ = false
        var it = Array(line)
        if it.last == "\r" { it.removeLast() }
        var k = 0
        while k < it.count {
            let c = it[k]
            if inQ {
                if c == "\"" {
                    if k + 1 < it.count && it[k + 1] == "\"" { cur.append("\""); k += 1 } else { inQ = false }
                } else { cur.append(c) }
            } else if c == "\"" { inQ = true }
            else if c == "," || c == "\t" { out.append(cur); cur = "" }
            else { cur.append(c) }
            k += 1
        }
        out.append(cur)
        return out
    }

    public static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}
