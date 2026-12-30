import Foundation

/// File Search's index: every indexed name in a few flat arrays (no object per file), so a million files cost tens
/// of megabytes, not hundreds. Entry `i` is described by `parent[i]`, its name bytes, size, dates and flags; folders
/// link their children through `firstChild`/`nextSibling`. A child always has a higher index than its parent (new
/// items are appended), which lets folder sizes be summed in one backward pass.
///
/// Thread safety: every read and write goes through `read`/`write`, which take one lock. Searches hold it while they
/// scan; the indexer takes it once per folder it adds.
public final class FileIndex: @unchecked Sendable {
    public static let none = UInt32.max

    public struct Flags: OptionSet, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let folder = Flags(rawValue: 1)
        public static let hidden = Flags(rawValue: 2)
        public static let package = Flags(rawValue: 4)
        public static let symlink = Flags(rawValue: 8)
        public static let locked = Flags(rawValue: 16)
        public static let deleted = Flags(rawValue: 32)
        /// The folder's contents weren't read (no permission, a cloud folder whose list isn't downloaded, excluded).
        public static let unread = Flags(rawValue: 64)
        public static let root = Flags(rawValue: 128)
    }

    /// One place the index starts from: a volume, a folder, or a file list (names only, the originals may be offline).
    public struct Root: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case volume, folder, fileList }
        public var index: UInt32
        public var path: String
        /// Shown instead of `path` (a folder indexed "under another path", a file list's root after a drive moved).
        public var display: String
        public var kind: Kind
        /// Volume name, or the file list's name.
        public var label = ""
        /// A volume that was unplugged while "drop offline volumes" is off: its names stay, marked offline.
        public var offline = false
        public var subfolders = true
        /// FSEvents bookkeeping for catching up after the app was closed.
        public var volumeUUID = ""
        public var lastEventID: UInt64 = 0
        public var lastScan: Date?
        public init(index: UInt32, path: String, display: String = "", kind: Kind, subfolders: Bool = true) {
            self.index = index; self.path = path; self.display = display.isEmpty ? path : display; self.kind = kind; self.subfolders = subfolders
        }
    }

    // Storage (struct of arrays).
    private(set) var parent: [UInt32] = []
    private(set) var firstChild: [UInt32] = []
    private(set) var nextSibling: [UInt32] = []
    private(set) var nameStart: [UInt32] = []
    private(set) var nameLen: [UInt16] = []
    private(set) var size: [Int64] = []
    private(set) var modified: [Int32] = []
    private(set) var created: [Int32] = []
    /// Only kept when "Index date accessed" is on (4 bytes per item); empty otherwise.
    private(set) var accessed: [Int32] = []
    /// When the index noticed a change (0 = not since the first index): "recently changed".
    private(set) var changed: [Int32] = []
    private(set) var flags: [UInt8] = []
    /// UTF-8 names as stored on disk.
    private(set) var names: [UInt8] = []
    /// Folded (lower case, no accents) names, only for names that aren't plain ASCII: `foldStart[i]` points to a
    /// 2-byte length followed by the bytes, or is `none` (fold the ASCII name on the fly).
    private(set) var foldStart: [UInt32] = []
    private(set) var folded: [UInt8] = []

    public private(set) var roots: [Root] = []
    public private(set) var deletedCount = 0
    /// Bumped on every change; compaction bumps `layout` too (indices change, result lists must be redone).
    public private(set) var generation = 0
    public private(set) var layout = 0
    public var keepsAccessed: Bool { !accessed.isEmpty || (count == 0 && wantsAccessed) }
    private var wantsAccessed = false

    private let lock = NSRecursiveLock()

    public init(keepAccessed: Bool = false) { wantsAccessed = keepAccessed }

    public var count: Int { parent.count }
    public var liveCount: Int { count - deletedCount }

    @inline(__always) public func read<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }
    @inline(__always) public func write<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock(); generation &+= 1 }
        return try body()
    }

    // MARK: Dates

    public static func stamp(_ secondsSince1970: Int) -> Int32 {
        let s = secondsSince1970 - 978_307_200
        return Int32(clamping: s)
    }
    public static func stamp(_ d: Date?) -> Int32 { d.map { Int32(clamping: Int($0.timeIntervalSinceReferenceDate.rounded(.down))) } ?? 0 }
    public static func date(_ s: Int32) -> Date? { s == 0 ? nil : Date(timeIntervalSinceReferenceDate: Double(s)) }

    // MARK: Reading one entry (call inside `read`)

    @inline(__always) public func isLive(_ i: UInt32) -> Bool { flags[Int(i)] & Flags.deleted.rawValue == 0 }
    @inline(__always) public func flagSet(_ i: UInt32) -> Flags { Flags(rawValue: flags[Int(i)]) }
    @inline(__always) public func isFolder(_ i: UInt32) -> Bool { flags[Int(i)] & Flags.folder.rawValue != 0 }
    @inline(__always) public func parentOf(_ i: UInt32) -> UInt32 { parent[Int(i)] }
    @inline(__always) public func sizeOf(_ i: UInt32) -> Int64 { size[Int(i)] }
    @inline(__always) public func modifiedOf(_ i: UInt32) -> Int32 { modified[Int(i)] }
    @inline(__always) public func createdOf(_ i: UInt32) -> Int32 { created[Int(i)] }
    @inline(__always) public func accessedOf(_ i: UInt32) -> Int32 { accessed.isEmpty ? 0 : accessed[Int(i)] }
    @inline(__always) public func changedOf(_ i: UInt32) -> Int32 { changed[Int(i)] }

    /// Where a name's UTF-8 bytes are in the buffer `withNames` hands out.
    @inline(__always) public func nameRange(_ i: UInt32) -> Range<Int> {
        let s = Int(nameStart[Int(i)])
        return s..<(s + Int(nameLen[Int(i)]))
    }

    /// Where a non-ASCII name's folded bytes are in the folded buffer; nil = fold the ASCII name on the fly.
    @inline(__always) public func foldedRange(_ i: UInt32) -> Range<Int>? {
        let f = foldStart[Int(i)]
        if f == FileIndex.none { return nil }
        let s = Int(f)
        let n = Int(folded[s]) | (Int(folded[s + 1]) << 8)
        return (s + 2)..<(s + 2 + n)
    }

    /// The name buffers for fast scans (inside `read`).
    public func withNames<T>(_ body: (UnsafeBufferPointer<UInt8>, UnsafeBufferPointer<UInt8>) throws -> T) rethrows -> T {
        try names.withUnsafeBufferPointer { n in try folded.withUnsafeBufferPointer { f in try body(n, f) } }
    }

    public func nameBytes(_ i: UInt32) -> ArraySlice<UInt8> { names[nameRange(i)] }

    public func name(_ i: UInt32) -> String {
        let s = Int(nameStart[Int(i)]), n = Int(nameLen[Int(i)])
        return String(decoding: names[s..<(s + n)], as: UTF8.self)
    }

    /// Folded bytes when the name isn't ASCII; nil = fold the plain name's ASCII letters on the fly.
    public func foldedBytes(_ i: UInt32) -> ArraySlice<UInt8>? { foldedRange(i).map { folded[$0] } }

    public func root(of i: UInt32) -> Root? {
        var r = i
        while parent[Int(r)] != FileIndex.none { r = parent[Int(r)] }
        return roots.first { $0.index == r }
    }

    public func rootIndex(of i: UInt32) -> UInt32 {
        var r = i
        while parent[Int(r)] != FileIndex.none { r = parent[Int(r)] }
        return r
    }

    public func depth(_ i: UInt32) -> Int {
        var d = 0, r = i
        while parent[Int(r)] != FileIndex.none { r = parent[Int(r)]; d += 1 }
        return d
    }

    /// Full path. Roots store their full path as their name.
    public func path(_ i: UInt32) -> String {
        var parts: [UInt32] = []
        var r = i
        while r != FileIndex.none { parts.append(r); r = parent[Int(r)] }
        var out = name(parts.last!)
        for p in parts.dropLast().reversed() {
            if !out.hasSuffix("/") { out += "/" }
            out += name(p)
        }
        return out
    }

    /// The path as shown (a root's display path replaces its real one).
    public func displayPath(_ i: UInt32) -> String {
        let p = path(i)
        guard let r = root(of: i), r.display != r.path else { return p }
        return r.display + p.dropFirst(r.path.count)
    }

    /// Path of the folder holding the item ("" for a root).
    public func parentPath(_ i: UInt32) -> String {
        let p = parent[Int(i)]
        return p == FileIndex.none ? "" : path(p)
    }

    public func children(_ i: UInt32) -> [UInt32] {
        var out: [UInt32] = []
        var c = firstChild[Int(i)]
        while c != FileIndex.none { out.append(c); c = nextSibling[Int(c)] }
        return out
    }

    public func childCount(_ i: UInt32) -> (files: Int, folders: Int) {
        var f = 0, d = 0
        var c = firstChild[Int(i)]
        while c != FileIndex.none { if isFolder(c) { d += 1 } else { f += 1 }; c = nextSibling[Int(c)] }
        return (f, d)
    }

    /// Every live item below `i` (not `i` itself), depth first.
    public func descendants(_ i: UInt32, limit: Int = .max, _ body: (UInt32) -> Bool) {
        var stack = [i]
        var seen = 0
        while let top = stack.popLast() {
            var c = firstChild[Int(top)]
            while c != FileIndex.none {
                if !body(c) { return }
                seen += 1
                if seen >= limit { return }
                if isFolder(c) { stack.append(c) }
                c = nextSibling[Int(c)]
            }
        }
    }

    public func isAncestor(_ a: UInt32, of i: UInt32) -> Bool {
        var r = parent[Int(i)]
        while r != FileIndex.none { if r == a { return true }; r = parent[Int(r)] }
        return false
    }

    /// The child of `folder` with exactly these name bytes (then, failing that, the same name ignoring case, as on
    /// a case-insensitive volume).
    public func child(of folder: UInt32, named name: String) -> UInt32? {
        let target = Array(name.utf8)
        var c = firstChild[Int(folder)]
        var loose: UInt32?
        let lowered = name.lowercased()
        while c != FileIndex.none {
            let b = nameBytes(c)
            if b.count == target.count && b.elementsEqual(target) { return c }
            if loose == nil && self.name(c).lowercased() == lowered { loose = c }
            c = nextSibling[Int(c)]
        }
        return loose
    }

    /// The entry for a full path, through the root that holds it.
    public func find(_ path: String) -> UInt32? {
        let p = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        var best: Root?
        for r in roots where isLive(r.index) {
            if p == r.path || p.hasPrefix(r.path == "/" ? "/" : r.path + "/") {
                if best == nil || r.path.count > best!.path.count { best = r }
            }
        }
        guard let root = best else { return nil }
        if p == root.path { return root.index }
        let rest = p.dropFirst(root.path == "/" ? 1 : root.path.count + 1)
        var cur = root.index
        for comp in rest.split(separator: "/", omittingEmptySubsequences: true) {
            guard let c = child(of: cur, named: String(comp)) else { return nil }
            cur = c
        }
        return cur
    }

    // MARK: Changing (call inside `write`)

    public struct NewItem {
        public var name: String
        public var isFolder: Bool
        public var size: Int64
        public var modified: Int32
        public var created: Int32
        public var accessed: Int32
        public var flags: Flags
        public init(name: String, isFolder: Bool, size: Int64 = 0, modified: Int32 = 0, created: Int32 = 0, accessed: Int32 = 0, flags: Flags = []) {
            self.name = name; self.isFolder = isFolder; self.size = size; self.modified = modified; self.created = created
            self.accessed = accessed; self.flags = flags
        }
    }

    @discardableResult
    public func addRoot(path: String, display: String = "", kind: Root.Kind, label: String = "", subfolders: Bool = true, modified: Int32 = 0) -> UInt32 {
        let i = append(NewItem(name: path, isFolder: true, modified: modified, flags: [.root]), parent: FileIndex.none)
        var r = Root(index: i, path: path, display: display, kind: kind, subfolders: subfolders)
        r.label = label
        roots.append(r)
        return i
    }

    public func updateRoot(_ index: UInt32, _ f: (inout Root) -> Void) {
        if let k = roots.firstIndex(where: { $0.index == index }) { f(&roots[k]) }
    }

    /// Adds an item to a folder. With `sizes`, the folder sizes above it grow by its size.
    @discardableResult
    public func add(_ item: NewItem, to folder: UInt32, sizes: Bool = true, noticed: Int32 = 0) -> UInt32 {
        let i = append(item, parent: folder)
        nextSibling[Int(i)] = firstChild[Int(folder)]
        firstChild[Int(folder)] = i
        changed[Int(i)] = noticed
        if sizes && !item.isFolder && item.size != 0 { addSize(item.size, above: i) }
        return i
    }

    private func append(_ item: NewItem, parent p: UInt32) -> UInt32 {
        let i = UInt32(parent.count)
        parent.append(p)
        firstChild.append(FileIndex.none)
        nextSibling.append(FileIndex.none)
        let bytes = Array(item.name.utf8)
        let n = min(bytes.count, Int(UInt16.max))
        nameStart.append(UInt32(names.count))
        nameLen.append(UInt16(n))
        names.append(contentsOf: bytes[0..<n])
        if bytes.contains(where: { $0 >= 0x80 }) {
            let f = Array(FileIndex.fold(item.name).utf8.prefix(Int(UInt16.max)))
            foldStart.append(UInt32(folded.count))
            folded.append(UInt8(f.count & 0xFF)); folded.append(UInt8(f.count >> 8))
            folded.append(contentsOf: f)
        } else {
            foldStart.append(FileIndex.none)
        }
        size.append(item.isFolder ? 0 : item.size)
        modified.append(item.modified)
        created.append(item.created)
        if wantsAccessed { accessed.append(item.accessed) }
        changed.append(0)
        var fl = item.flags
        if item.isFolder { fl.insert(.folder) }
        flags.append(fl.rawValue)
        return i
    }

    private func addSize(_ delta: Int64, above i: UInt32) {
        var r = parent[Int(i)]
        while r != FileIndex.none { size[Int(r)] &+= delta; r = parent[Int(r)] }
    }

    /// New size, dates or flags for an existing item (folder sizes above follow a file's size change).
    public func update(_ i: UInt32, size newSize: Int64? = nil, modified m: Int32? = nil, created c: Int32? = nil,
                       accessed a: Int32? = nil, flags f: Flags? = nil, noticed: Int32 = 0) {
        var any = false
        if let s = newSize, !isFolder(i), size[Int(i)] != s {
            addSize(s - size[Int(i)], above: i); size[Int(i)] = s; any = true
        }
        if let m, modified[Int(i)] != m { modified[Int(i)] = m; any = true }
        if let c, created[Int(i)] != c { created[Int(i)] = c; any = true }
        if let a, !accessed.isEmpty, accessed[Int(i)] != a { accessed[Int(i)] = a }
        if let f {
            let keep = flags[Int(i)] & (Flags.folder.rawValue | Flags.deleted.rawValue | Flags.root.rawValue | Flags.unread.rawValue)
            let new = keep | (f.rawValue & ~(Flags.folder.rawValue | Flags.deleted.rawValue | Flags.root.rawValue | Flags.unread.rawValue))
            if new != flags[Int(i)] { flags[Int(i)] = new; any = true }
        }
        if any && noticed != 0 { changed[Int(i)] = noticed }
    }

    public func setUnread(_ i: UInt32, _ on: Bool) {
        if on { flags[Int(i)] |= Flags.unread.rawValue } else { flags[Int(i)] &= ~Flags.unread.rawValue }
    }

    /// Removes an item and everything below it (marked deleted until the next compaction). Returns how many went.
    @discardableResult
    public func remove(_ i: UInt32) -> Int {
        guard isLive(i) else { return 0 }
        let p = parent[Int(i)]
        if p != FileIndex.none {
            if firstChild[Int(p)] == i { firstChild[Int(p)] = nextSibling[Int(i)] }
            else {
                var c = firstChild[Int(p)]
                while c != FileIndex.none && nextSibling[Int(c)] != i { c = nextSibling[Int(c)] }
                if c != FileIndex.none { nextSibling[Int(c)] = nextSibling[Int(i)] }
            }
            let s = size[Int(i)]
            if s != 0 { addSize(-s, above: i) }
        } else {
            roots.removeAll { $0.index == i }
        }
        var n = 0
        var stack = [i]
        while let t = stack.popLast() {
            flags[Int(t)] |= Flags.deleted.rawValue
            n += 1
            var c = firstChild[Int(t)]
            while c != FileIndex.none { stack.append(c); c = nextSibling[Int(c)] }
            firstChild[Int(t)] = FileIndex.none
        }
        deletedCount += n
        return n
    }

    /// Sums file sizes into every folder (after a bulk add without `sizes`).
    public func recomputeFolderSizes(from start: UInt32 = 0) {
        let n = count
        guard n > 0 else { return }
        // Folders at or after `start` restart from zero; children always come after parents.
        for i in Int(start)..<n where flags[i] & Flags.folder.rawValue != 0 { size[i] = 0 }
        var i = n - 1
        while i >= Int(start) {
            if flags[i] & Flags.deleted.rawValue == 0 {
                let p = parent[i]
                if p != FileIndex.none && Int(p) >= Int(start) { size[Int(p)] &+= size[i] }
                else if p != FileIndex.none { addSize(size[i], above: UInt32(i)) }
            }
            if i == 0 { break }
            i -= 1
        }
    }

    /// Drops deleted entries and renumbers (bumps `layout`). Worth it when a quarter of the entries are deleted.
    public var needsCompaction: Bool { deletedCount > 10_000 && deletedCount * 4 > count }

    public func compact() {
        guard deletedCount > 0 else { return }
        var map = [UInt32](repeating: FileIndex.none, count: count)
        var keep: [Int] = []
        keep.reserveCapacity(liveCount)
        for i in 0..<count where flags[i] & Flags.deleted.rawValue == 0 {
            map[i] = UInt32(keep.count); keep.append(i)
        }
        func remap(_ v: UInt32) -> UInt32 { v == FileIndex.none ? v : map[Int(v)] }
        var np: [UInt32] = [], nf: [UInt32] = [], ns: [UInt32] = [], nst: [UInt32] = [], nl: [UInt16] = []
        var nsz: [Int64] = [], nm: [Int32] = [], nc: [Int32] = [], na: [Int32] = [], nch: [Int32] = [], nfl: [UInt8] = []
        var nn: [UInt8] = [], nfs: [UInt32] = [], nfo: [UInt8] = []
        np.reserveCapacity(keep.count); nf.reserveCapacity(keep.count); ns.reserveCapacity(keep.count)
        for i in keep {
            np.append(remap(parent[i])); nf.append(remap(firstChild[i])); ns.append(remap(nextSibling[i]))
            let s = Int(nameStart[i]), l = Int(nameLen[i])
            nst.append(UInt32(nn.count)); nl.append(nameLen[i]); nn.append(contentsOf: names[s..<(s + l)])
            if foldStart[i] == FileIndex.none { nfs.append(FileIndex.none) } else {
                let fs = Int(foldStart[i]); let fl = Int(folded[fs]) | (Int(folded[fs + 1]) << 8)
                nfs.append(UInt32(nfo.count)); nfo.append(contentsOf: folded[fs..<(fs + 2 + fl)])
            }
            nsz.append(size[i]); nm.append(modified[i]); nc.append(created[i])
            if !accessed.isEmpty { na.append(accessed[i]) }
            nch.append(changed[i]); nfl.append(flags[i])
        }
        parent = np; firstChild = nf; nextSibling = ns; nameStart = nst; nameLen = nl; names = nn; foldStart = nfs; folded = nfo
        size = nsz; modified = nm; created = nc; accessed = na; changed = nch; flags = nfl
        for k in roots.indices { roots[k].index = map[Int(roots[k].index)] }
        roots.removeAll { $0.index == FileIndex.none }
        deletedCount = 0
        layout &+= 1
    }

    /// Removes everything.
    public func clear() {
        parent = []; firstChild = []; nextSibling = []; nameStart = []; nameLen = []; size = []; modified = []
        created = []; accessed = []; changed = []; flags = []; names = []; foldStart = []; folded = []
        roots = []; deletedCount = 0; layout &+= 1
    }

    /// Switches the accessed-date column on or off (off frees its memory).
    public func setKeepsAccessed(_ on: Bool) {
        wantsAccessed = on
        if on && accessed.isEmpty { accessed = [Int32](repeating: 0, count: count) }
        if !on { accessed = [] }
    }

    // MARK: Folding (the one rule for case- and accent-insensitive matching)

    public static func fold(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    // MARK: Memory

    /// Bytes the arrays hold now (what the settings page shows).
    public var memoryBytes: Int {
        read {
            count * (5 * 4 + 2 + 8 + 4 * 3 + 1) + accessed.count * 4 + names.count + folded.count
        }
    }

    /// Estimated bytes per item for the parts of the index, for the settings page (untested on a real
    /// disk): the fixed arrays, plus an average name of 24 bytes and folded copies for one name in twenty.
    public static let bytesPerItem: [String: Int] = [
        "base": 4 + 4 + 4 + 4 + 2 + 4 + 1 + 4 + 24 + 2,  // links, name, created, flags, fold, name bytes, folded share
        "size": 8, "modified": 4, "accessed": 4, "changed": 4,
    ]
}

// MARK: - Saving and loading

/// The index file: a header, the roots as JSON, the arrays as they are in memory (little-endian), and a checksum.
/// Anything that doesn't add up is "damaged": the caller rebuilds instead of giving up (lesson from the original,
/// which quits until restarted).
extension FileIndex {
    public static let magic = Array("GWSIDX01".utf8)
    public static let fileVersion: UInt32 = 1

    public enum LoadError: Error, LocalizedError, Equatable {
        case missing, damaged(String), newerVersion
        public var errorDescription: String? {
            switch self {
            case .missing: return L("There is no saved index yet.")
            case .damaged(let why): return Lf(L("The saved index is damaged (%@)."), why)
            case .newerVersion: return L("The saved index was written by a newer version.")
            }
        }
    }

    struct Header: Codable { var roots: [Root]; var savedAt: Date; var deleted: Int }

    /// Writes the index to `url` atomically (a temporary file renamed over it). The previous file is kept as
    /// `<name>.bak`. The arrays are streamed to disk in pieces, so saving never holds a second copy of the index in
    /// memory.
    public func save(to url: URL, keepBackup: Bool = true) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if keepBackup && fm.fileExists(atPath: url.path) {
            let bak = FileIndex.backupURL(for: url)
            try? fm.removeItem(at: bak)
            try? fm.copyItem(at: url, to: bak)
        }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).saving")
        try? fm.removeItem(at: tmp)
        guard fm.createFile(atPath: tmp.path, contents: nil) else { throw CocoaError(.fileWriteNoPermission) }
        let handle = try FileHandle(forWritingTo: tmp)
        var w = IndexFileWriter(handle: handle)
        do {
            try read {
                try w.append(FileIndex.magic)
                let header = (try? JSONEncoder().encode(Header(roots: roots, savedAt: Date(), deleted: deletedCount))) ?? Data()
                for v in [FileIndex.fileVersion, UInt32(count), UInt32(names.count), UInt32(folded.count), accessed.isEmpty ? 0 : 1, UInt32(header.count)] {
                    try withUnsafeBytes(of: v.littleEndian) { try w.append($0) }
                }
                try w.append(header)
                func arr<T>(_ a: [T]) throws { try a.withUnsafeBytes { try w.append($0) } }
                try arr(parent); try arr(firstChild); try arr(nextSibling); try arr(nameStart); try arr(nameLen); try arr(size)
                try arr(modified); try arr(created)
                if !accessed.isEmpty { try arr(accessed) }
                try arr(changed); try arr(flags); try arr(foldStart); try arr(names); try arr(folded)
            }
            try w.finish()
            try handle.close()
        } catch {
            try? handle.close()
            try? fm.removeItem(at: tmp)
            throw error
        }
        guard rename(tmp.path, url.path) == 0 else {
            let e = errno
            try? fm.removeItem(at: tmp)
            throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EIO)
        }
    }

    public static func backupURL(for url: URL) -> URL { url.appendingPathExtension("bak") }

    /// Reads a saved index; throws `LoadError.damaged` for anything inconsistent.
    public static func load(from url: URL) throws -> (FileIndex, Date) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw LoadError.missing }
        return try decode(data)
    }

    public static func decode(_ data: Data) throws -> (FileIndex, Date) {
        guard data.count >= magic.count + 24 + 8 else { throw LoadError.damaged(L("too short")) }
        guard Array(data.prefix(magic.count)) == magic else { throw LoadError.damaged(L("not an index file")) }
        let body = data.prefix(data.count - 8)
        let stored = data.suffix(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.littleEndian
        guard checksum(body) == stored else { throw LoadError.damaged(L("checksum")) }
        var pos = data.startIndex + magic.count
        func u32() throws -> UInt32 {
            guard pos + 4 <= data.endIndex - 8 else { throw LoadError.damaged(L("too short")) }
            let v = data[pos..<(pos + 4)].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian
            pos += 4
            return v
        }
        let version = try u32()
        if version > fileVersion { throw LoadError.newerVersion }
        let n = Int(try u32()), nameBytes = Int(try u32()), foldBytes = Int(try u32())
        let hasAccessed = try u32() == 1
        let headerLen = Int(try u32())
        guard pos + headerLen <= data.endIndex - 8, let header = try? JSONDecoder().decode(Header.self, from: data[pos..<(pos + headerLen)]) else {
            throw LoadError.damaged(L("header"))
        }
        pos += headerLen
        func arr<T>(_ type: T.Type, _ count: Int) throws -> [T] {
            let bytes = count * MemoryLayout<T>.stride
            guard pos + bytes <= data.endIndex - 8 else { throw LoadError.damaged(L("too short")) }
            var out = [T]()
            out.reserveCapacity(count)
            data[pos..<(pos + bytes)].withUnsafeBytes { raw in
                for k in 0..<count { out.append(raw.loadUnaligned(fromByteOffset: k * MemoryLayout<T>.stride, as: T.self)) }
            }
            pos += bytes
            return out
        }
        let idx = FileIndex(keepAccessed: hasAccessed)
        idx.parent = try arr(UInt32.self, n); idx.firstChild = try arr(UInt32.self, n); idx.nextSibling = try arr(UInt32.self, n)
        idx.nameStart = try arr(UInt32.self, n); idx.nameLen = try arr(UInt16.self, n); idx.size = try arr(Int64.self, n)
        idx.modified = try arr(Int32.self, n); idx.created = try arr(Int32.self, n)
        if hasAccessed { idx.accessed = try arr(Int32.self, n) }
        idx.changed = try arr(Int32.self, n); idx.flags = try arr(UInt8.self, n); idx.foldStart = try arr(UInt32.self, n)
        idx.names = try arr(UInt8.self, nameBytes); idx.folded = try arr(UInt8.self, foldBytes)
        guard pos == data.endIndex - 8 else { throw LoadError.damaged(L("length")) }
        // Every link must stay inside the arrays.
        for i in 0..<n {
            let p = idx.parent[i], c = idx.firstChild[i], s = idx.nextSibling[i]
            if (p != none && Int(p) >= i) || (c != none && Int(c) >= n) || (s != none && Int(s) >= n) { throw LoadError.damaged(L("links")) }
            if Int(idx.nameStart[i]) + Int(idx.nameLen[i]) > nameBytes { throw LoadError.damaged(L("names")) }
            if idx.foldStart[i] != none && Int(idx.foldStart[i]) + 2 > foldBytes { throw LoadError.damaged(L("names")) }
        }
        for r in header.roots where Int(r.index) >= n { throw LoadError.damaged(L("roots")) }
        idx.roots = header.roots
        idx.deletedCount = idx.flags.reduce(0) { $0 + ($1 & Flags.deleted.rawValue != 0 ? 1 : 0) }
        return (idx, header.savedAt)
    }

    /// FNV-1a, 64-bit, eight bytes at a time folded in (fast enough for tens of megabytes). `IndexFileWriter`
    /// computes the same value while streaming.
    static func checksum(_ d: Data) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        d.withUnsafeBytes { raw in
            let n = raw.count
            var i = 0
            while i + 8 <= n {
                h = (h ^ raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)) &* 0x0000_0100_0000_01B3
                i += 8
            }
            while i < n { h = (h ^ UInt64(raw[i])) &* 0x0000_0100_0000_01B3; i += 1 }
        }
        return h
    }
}

/// Streams an index file in 1 MB pieces and folds the same checksum as `FileIndex.checksum` as it goes (whole
/// eight-byte words from the start of the file, then the last bytes one by one), appending it at the end.
struct IndexFileWriter {
    let handle: FileHandle
    private var buffer = Data()
    private var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    static let piece = 1 << 20

    init(handle: FileHandle) { self.handle = handle; buffer.reserveCapacity(IndexFileWriter.piece + 8) }

    mutating func append<C: Collection>(_ bytes: C) throws where C.Element == UInt8 {
        buffer.append(contentsOf: bytes)
        if buffer.count >= IndexFileWriter.piece { try flush(final: false) }
    }

    mutating func append(_ raw: UnsafeRawBufferPointer) throws {
        var offset = 0
        while offset < raw.count {
            let n = min(IndexFileWriter.piece, raw.count - offset)
            buffer.append(contentsOf: UnsafeRawBufferPointer(rebasing: raw[offset..<(offset + n)]))
            offset += n
            if buffer.count >= IndexFileWriter.piece { try flush(final: false) }
        }
    }

    /// Writes whole words (all bytes when `final`), folding them into the checksum; keeps the 0–7 bytes left over.
    private mutating func flush(final: Bool) throws {
        let words = buffer.count / 8 * 8
        var h = hash
        buffer.withUnsafeBytes { raw in
            var i = 0
            while i < words { h = (h ^ raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)) &* 0x0000_0100_0000_01B3; i += 8 }
            if final { while i < raw.count { h = (h ^ UInt64(raw[i])) &* 0x0000_0100_0000_01B3; i += 1 } }
        }
        hash = h
        let n = final ? buffer.count : words
        try handle.write(contentsOf: buffer.prefix(n))
        let rest = Data(buffer.dropFirst(n))
        buffer.removeAll(keepingCapacity: true)
        buffer.append(rest)
    }

    mutating func finish() throws {
        try flush(final: true)
        var sum = hash.littleEndian
        try handle.write(contentsOf: Data(bytes: &sum, count: 8))
    }
}

/// A growable array of plain values (bytes, numbers) in memory mapped straight from macOS, for big short-lived work
/// such as sort keys. Measured in fix round 5 (BUG 35): the allocator keeps freed blocks of any size for reuse (and
/// `malloc_zone_pressure_relief` gave nothing back), so the keys of every sort stayed in the app's footprint; pages
/// mapped here go back to macOS when the array goes.
/// Only for trivial types (no references inside).
public final class PageArray<T> {
    public private(set) var count = 0
    private var capacity = 0
    private var base: UnsafeMutablePointer<T>?
    private var bytes = 0

    public init(capacity: Int = 0) { if capacity > 0 { grow(to: capacity) } }
    deinit { if let base { munmap(base, bytes) } }

    private func grow(to n: Int) {
        let size = max(n * MemoryLayout<T>.stride, 1)
        let page = Int(getpagesize())
        let rounded = (size + page - 1) / page * page
        guard let raw = mmap(nil, rounded, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), raw != MAP_FAILED else {
            fatalError("out of memory (\(rounded) bytes)")
        }
        let p = raw.bindMemory(to: T.self, capacity: rounded / MemoryLayout<T>.stride)
        if let base {
            p.update(from: base, count: count)
            munmap(base, bytes)
        }
        base = p; bytes = rounded; capacity = rounded / MemoryLayout<T>.stride
    }

    @inline(__always) public func append(_ v: T) {
        if count == capacity { grow(to: max(1024, capacity * 2)) }
        (base! + count).initialize(to: v)
        count += 1
    }

    public func append(contentsOf b: UnsafeBufferPointer<T>) {
        if count + b.count > capacity { grow(to: max(count + b.count, capacity * 2)) }
        if let src = b.baseAddress, b.count > 0 { (base! + count).initialize(from: src, count: b.count) }
        count += b.count
    }

    @inline(__always) public subscript(i: Int) -> T {
        get { base![i] }
        set { base![i] = newValue }
    }

    /// The values in place (empty when nothing was added).
    public var buffer: UnsafeMutableBufferPointer<T> { UnsafeMutableBufferPointer(start: base, count: count) }
}
