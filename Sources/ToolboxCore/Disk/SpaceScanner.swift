import Darwin
import Foundation

/// One directory entry with everything a space scan needs.
public struct SpaceEntry: Equatable, Sendable {
    public enum Kind: Sendable { case folder, file, symlink, other }
    public var name: String
    public var kind: Kind
    public var device: Int32
    public var fileID: UInt64
    public var modified: Int32
    public var bsdFlags: UInt32
    public var linkCount: UInt32
    public var logical: Int64
    public var allocated: Int64
    /// Bytes only this file holds (nil when the file system doesn't say).
    public var privateSize: Int64?
    /// Same id = the same APFS data stream (a full clone).
    public var cloneID: UInt64?
    public var extFlags: UInt64

    public var isHidden: Bool { bsdFlags & UInt32(UF_HIDDEN) != 0 || name.hasPrefix(".") }
    public var isDataless: Bool { bsdFlags & 0x4000_0000 != 0 }
    public var isCompressed: Bool { bsdFlags & UInt32(UF_COMPRESSED) != 0 }
    public var maySharesBlocks: Bool { extFlags & 0x1 != 0 }
    public var isPurgeable: Bool { extFlags & 0x8 != 0 }
    public var isSparse: Bool { extFlags & 0x10 != 0 }
}

/// Reads a folder with `getattrlistbulk`, asking for allocated sizes, file ids and (on APFS) private sizes and
/// clone ids. Never follows symbolic links; never opens files.
public enum SpaceReader {
    // Values from <sys/attr.h> (spelled out: not every one is imported into Swift).
    static let cmnName: UInt32 = 0x0000_0001, cmnDevID: UInt32 = 0x0000_0002, cmnObjType: UInt32 = 0x0000_0008
    static let cmnModTime: UInt32 = 0x0000_0400, cmnFlags: UInt32 = 0x0004_0000, cmnFileID: UInt32 = 0x0200_0000
    static let cmnReturned: UInt32 = 0x8000_0000
    static let fileLinkCount: UInt32 = 0x1, fileTotalSize: UInt32 = 0x2, fileAllocSize: UInt32 = 0x4
    static let extPrivateSize: UInt32 = 0x8, extCloneID: UInt32 = 0x100, extFlags: UInt32 = 0x200
    static let optCmnExtended: UInt64 = 0x20

    /// Calls `body` per entry; 0 or the error number. `extended` turns false when the file system refuses the APFS
    /// extras (then sizes are still right, clones just can't be told apart).
    @discardableResult
    public static func read(_ path: String, extended: inout Bool, _ body: (SpaceEntry) -> Void) -> Int32 {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { return errno }
        defer { close(fd) }
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = cmnReturned | cmnName | cmnDevID | cmnObjType | cmnModTime | cmnFlags | cmnFileID
        al.fileattr = fileLinkCount | fileTotalSize | fileAllocSize
        al.forkattr = extended ? (extPrivateSize | extCloneID | extFlags) : 0
        let bufSize = 128 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { buf.deallocate() }
        var first = true
        while true {
            let n = getattrlistbulk(fd, &al, buf, bufSize, extended ? optCmnExtended : 0)
            if n < 0 {
                let e = errno
                if first && extended && (e == EINVAL || e == ENOTSUP) {
                    extended = false
                    al.forkattr = 0
                    continue
                }
                if first && (e == ENOTSUP || e == EINVAL) { return readSlowly(path, body) }
                return e
            }
            first = false
            if n == 0 { return 0 }
            var p = buf
            for _ in 0..<n {
                let length = Int(p.loadUnaligned(as: UInt32.self))
                var f = p + 4
                let returned = f.loadUnaligned(as: attribute_set_t.self)
                f += MemoryLayout<attribute_set_t>.size
                var e = SpaceEntry(name: "", kind: .other, device: 0, fileID: 0, modified: 0, bsdFlags: 0, linkCount: 1, logical: 0,
                                   allocated: 0, privateSize: nil, cloneID: nil, extFlags: 0)
                let c = returned.commonattr
                if c & cmnName != 0 {
                    let off = Int(f.loadUnaligned(as: Int32.self))
                    let len = Int(f.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                    let start = (f + off).assumingMemoryBound(to: UInt8.self)
                    e.name = String(decoding: UnsafeBufferPointer(start: start, count: max(0, len - 1)), as: UTF8.self)
                    f += 8
                }
                if c & cmnDevID != 0 { e.device = f.loadUnaligned(as: Int32.self); f += 4 }
                var type: UInt32 = 0
                if c & cmnObjType != 0 { type = f.loadUnaligned(as: UInt32.self); f += 4 }
                if c & cmnModTime != 0 { e.modified = FileIndex.stamp(f.loadUnaligned(as: Int.self)); f += MemoryLayout<timespec>.size }
                if c & cmnFlags != 0 { e.bsdFlags = f.loadUnaligned(as: UInt32.self); f += 4 }
                if c & cmnFileID != 0 { e.fileID = f.loadUnaligned(as: UInt64.self); f += 8 }
                let fa = returned.fileattr
                if fa & fileLinkCount != 0 { e.linkCount = f.loadUnaligned(as: UInt32.self); f += 4 }
                if fa & fileTotalSize != 0 { e.logical = f.loadUnaligned(as: Int64.self); f += 8 }
                if fa & fileAllocSize != 0 { e.allocated = f.loadUnaligned(as: Int64.self); f += 8 }
                let xa = returned.forkattr
                if xa & extPrivateSize != 0 { e.privateSize = f.loadUnaligned(as: Int64.self); f += 8 }
                if xa & extCloneID != 0 { e.cloneID = f.loadUnaligned(as: UInt64.self); f += 8 }
                if xa & extFlags != 0 { e.extFlags = f.loadUnaligned(as: UInt64.self); f += 8 }
                switch type {
                case UInt32(VDIR.rawValue): e.kind = .folder; e.logical = 0; e.allocated = 0
                case UInt32(VREG.rawValue): e.kind = .file
                case UInt32(VLNK.rawValue): e.kind = .symlink
                default: e.kind = .other
                }
                if !e.name.isEmpty { body(e) }
                p += length
            }
        }
    }

    /// Names first, then `lstat` each (file systems without bulk reads, such as some network shares).
    static func readSlowly(_ path: String, _ body: (SpaceEntry) -> Void) -> Int32 {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return EACCES }
        for name in names { if let e = entry(path == "/" ? "/" + name : path + "/" + name) { body(e) } }
        return 0
    }

    /// One item read with `lstat` (a scan's top, or a single item).
    public static func entry(_ path: String) -> SpaceEntry? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let k = st.st_mode & S_IFMT
        let kind: SpaceEntry.Kind = k == S_IFDIR ? .folder : k == S_IFREG ? .file : k == S_IFLNK ? .symlink : .other
        return SpaceEntry(name: (path as NSString).lastPathComponent, kind: kind, device: st.st_dev, fileID: st.st_ino,
                          modified: FileIndex.stamp(Int(st.st_mtimespec.tv_sec)), bsdFlags: st.st_flags, linkCount: UInt32(st.st_nlink),
                          logical: kind == .folder ? 0 : Int64(st.st_size), allocated: kind == .folder ? 0 : Int64(st.st_blocks) * 512,
                          privateSize: nil, cloneID: nil, extFlags: 0)
    }
}

/// Scans folders into a `SpaceTree`: one folder at a time from a stack, at background priority, pausing while the
/// Mac is busy. Symbolic links are listed but never followed; other volumes mounted inside are not entered; hard
/// links and full APFS clones are counted once; online-only cloud items are counted by their cloud size and never
/// opened; folders that can't be read are listed with the reason. Cancelling keeps what was gathered.
public final class SpaceScanner {
    public struct Options: Equatable, Sendable {
        /// Folders whose path matches are skipped while scanning (the scan filter).
        public var skipFolders: [String] = []
        public var skipFolderNames: [String] = []
        /// Enter other volumes mounted inside the scanned folder.
        public var crossVolumes = false
        public var pauseWhenBusy = true
        public init() {}
    }

    public struct Progress: Equatable, Sendable {
        public enum Phase: String, Sendable { case waiting, scanning, totalling, done, cancelled }
        public var phase: Phase = .waiting
        public var files = 0
        public var folders = 0
        public var bytes: Int64 = 0
        public var unreadable = 0
        public var current = ""
        public var paused = false
        public var estimatedTotal: Int?
        public var started = Date()
        public init() {}
        public var fraction: Double? {
            guard let t = estimatedTotal, t > 0 else { return nil }
            return min(0.99, Double(files + folders) / Double(t))
        }
        /// Seconds left from the rate so far (nil while unknown).
        public func secondsLeft(now: Date = Date()) -> Double? {
            guard let f = fraction, f > 0.02 else { return nil }
            let spent = now.timeIntervalSince(started)
            return max(0, spent / f - spent)
        }
    }

    public var options: Options
    /// Tests refuse every place outside their scratch folder.
    public var allowRoot: (String) -> Bool = { _ in true }
    public var busyCheck: () -> Bool = { SystemLoad.isBusy() }
    /// Called about five times a second and at the end (on the scanning thread).
    public var onProgress: (Progress) -> Void = { _ in }
    /// Seconds between progress reports.
    public var reportInterval: TimeInterval = 0.2
    /// The filter's own test for files and folders found (nil = keep everything).
    public var keepItem: ((_ path: String, _ name: String, _ isFolder: Bool) -> Bool)?
    private let lock = NSLock()
    private var _cancel = false
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancel }
    public func cancel() { lock.lock(); _cancel = true; lock.unlock() }

    public init(options: Options = Options()) { self.options = options }

    public struct Refusal: Error, LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// Scans one or more places (each must exist and none may sit inside another). Runs on the calling thread.
    public func scan(_ roots: [String], volume: VolumeFigures? = nil) throws -> SpaceTree {
        let problems = SpaceTargets.problems(roots, exists: { FileManager.default.fileExists(atPath: $0) })
        if let p = problems.first { throw Refusal(message: p) }
        for r in roots where !allowRoot(r) { throw Refusal(message: Lf(L("“%@” can't be scanned here."), r)) }
        SystemLoad.lowerCurrentThread()
        let tree = SpaceTree()
        tree.volume = volume
        var progress = Progress()
        progress.phase = .scanning
        progress.started = Date()
        if roots.count == 1, let n = DirectoryReader.itemEstimate(roots[0]), roots[0] == "/" || roots[0].hasPrefix("/Volumes/") && roots[0].split(separator: "/").count == 2 {
            progress.estimatedTotal = n
        }
        let start = Date()
        var stack: [Int32] = []
        // Tops.
        if roots.count > 1 {
            tree.append(name: "", parent: -1, flags: [.folder, .virtualRoot])
            let s = Int32(tree.count)
            for r in roots { addTop(r, parent: 0, tree: tree, stack: &stack) }
            tree.setChildren(0, start: s, count: Int32(roots.count))
        } else {
            addTop(roots[0], parent: -1, tree: tree, stack: &stack)
        }
        var devices: [String: Set<Int32>] = [:]
        var topDevice: [Int32: Set<Int32>] = [:]
        for (k, r) in roots.enumerated() {
            let node = Int32(roots.count > 1 ? k + 1 : 0)
            var set: Set<Int32> = []
            if let e = SpaceReader.entry(r) { set.insert(e.device) }
            // The startup disk's data volume is joined to it: scanning / covers both.
            if r == "/", let d = SpaceReader.entry("/System/Volumes/Data") { set.insert(d.device) }
            devices[r] = set
            topDevice[node] = set
        }
        var hardlinks = Set<FileKey>()
        var clones = Set<FileKey>()
        var extended = true
        var lastReport = Date.distantPast
        var foldersSinceCheck = 0
        var stackTop: [Int32: Int32] = [:]   // folder → its top (for the device rule)
        for t in topDevice.keys { stackTop[t] = t }

        while let folder = stack.popLast() {
            if isCancelled { break }
            foldersSinceCheck += 1
            if options.pauseWhenBusy && foldersSinceCheck >= 200 {
                foldersSinceCheck = 0
                while busyCheck() && !isCancelled {
                    progress.paused = true
                    onProgress(progress)
                    Thread.sleep(forTimeInterval: 1)
                }
                progress.paused = false
            }
            let path = tree.path(folder)
            let top = stackTop[folder] ?? 0
            let allowedDevices = topDevice[top] ?? []
            var entries: [SpaceEntry] = []
            let err = SpaceReader.read(path, extended: &extended) { entries.append($0) }
            if err != 0 {
                tree.insertFlags(folder, .unreadable)
                tree.unreadable.append(SpaceProblem(path: path, reason: SpaceProblem.reason(errno: err)))
                progress.unreadable += 1
                continue
            }
            let first = Int32(tree.count)
            var added: Int32 = 0
            for e in entries {
                let childPath = path == "/" ? "/" + e.name : path + "/" + e.name
                var f: SpaceFlags = []
                if e.isHidden { f.insert(.hidden) }
                switch e.kind {
                case .folder:
                    f.insert(.folder)
                    if DirEntry.packageExtensions.contains((e.name as NSString).pathExtension.lowercased()) { f.insert(.package) }
                    if SpaceScanner.skipped(childPath, rootIsSlash: roots.contains("/")) { continue }
                    if options.skipFolders.contains(where: { childPath == $0 || childPath.hasPrefix($0 + "/") }) { continue }
                    if options.skipFolderNames.contains(where: { Wildcard.match($0, e.name, caseSensitive: false) }) { continue }
                    if let keep = keepItem, !keep(childPath, e.name, true) { continue }
                    if !options.crossVolumes && !allowedDevices.contains(e.device) { f.insert(.otherVolume) }
                    if e.isDataless { f.insert(.cloud) }
                    let k = tree.append(name: e.name, parent: folder, flags: f, modified: e.modified)
                    added += 1
                    progress.folders += 1
                    if !f.contains(.otherVolume) && !f.contains(.cloud) { stack.append(k); stackTop[k] = top }
                case .symlink:
                    f.insert(.symlink)
                    tree.append(name: e.name, parent: folder, flags: f, logical: e.logical, allocated: e.allocated, modified: e.modified)
                    added += 1
                case .file, .other:
                    if let keep = keepItem, !keep(childPath, e.name, false) { continue }
                    var alloc = e.allocated
                    var logical = e.logical
                    if e.isCompressed { f.insert(.compressed) }
                    if e.isPurgeable { f.insert(.purgeable) }
                    if e.isSparse { f.insert(.sparse) }
                    if e.isDataless {
                        f.insert(.cloud)
                        tree.cloudBytes += e.logical
                        tree.cloudFiles += 1
                        alloc = 0
                    }
                    if e.linkCount > 1 {
                        f.insert(.hardlink)
                        if !hardlinks.insert(FileKey(device: e.device, id: e.fileID)).inserted {
                            f.insert(.hardlinkSecondary); alloc = 0; logical = 0
                        }
                    }
                    var privateBytes: Int64?
                    if e.maySharesBlocks, !f.contains(.hardlinkSecondary) {
                        f.insert(.clone)
                        privateBytes = e.privateSize
                        if let cid = e.cloneID, cid != 0, !clones.insert(FileKey(device: e.device, id: cid)).inserted {
                            // The shared blocks are counted with the first copy; here only what this copy holds alone.
                            f.insert(.cloneSecondary)
                            alloc = e.privateSize ?? 0
                        }
                    }
                    let k = tree.append(name: e.name, parent: folder, flags: f, logical: logical, allocated: alloc, modified: e.modified)
                    if let pb = privateBytes { tree.privateBytes[k] = pb }
                    added += 1
                    progress.files += 1
                    progress.bytes += alloc
                }
            }
            tree.setChildren(folder, start: first, count: added)
            if Date().timeIntervalSince(lastReport) >= reportInterval {
                lastReport = Date()
                progress.current = path
                onProgress(progress)
            }
        }
        if isCancelled {
            tree.cancelled = true
            for f in stack { tree.insertFlags(f, .unscanned) }
        }
        progress.phase = .totalling
        onProgress(progress)
        tree.totalUp()
        tree.duration = Date().timeIntervalSince(start)
        tree.scannedAt = start
        progress.phase = isCancelled ? .cancelled : .done
        onProgress(progress)
        return tree
    }

    private func addTop(_ r: String, parent: Int32, tree: SpaceTree, stack: inout [Int32]) {
        var f: SpaceFlags = [.folder]
        let e = SpaceReader.entry(r)
        if let e, e.kind != .folder {
            // A single file as a scan target: a one-item result.
            let k = tree.append(name: r, parent: parent, flags: [], logical: e.logical, allocated: e.allocated, modified: e.modified)
            _ = k
            return
        }
        if DirEntry.packageExtensions.contains((r as NSString).pathExtension.lowercased()) { f.insert(.package) }
        let k = tree.append(name: r, parent: parent, flags: f, modified: e?.modified ?? 0)
        stack.append(k)
    }

    /// Parts of the startup disk a scan of / leaves out: the data volume's second path and the other system volumes
    /// (counted under "other volumes" in hidden space instead).
    public static func skipped(_ path: String, rootIsSlash: Bool) -> Bool {
        guard rootIsSlash else { return false }
        return path == "/System/Volumes" || path == "/dev" || path == "/.vol"
    }

    struct FileKey: Hashable { let device: Int32; let id: UInt64 }
}

/// Checking the places chosen for one scan.
public enum SpaceTargets {
    /// Messages for places that can't be scanned together (empty = fine).
    public static func problems(_ roots: [String], exists: (String) -> Bool) -> [String] {
        var out: [String] = []
        if roots.isEmpty { return [L("Choose a disk or folder to scan.")] }
        var seen = Set<String>()
        for r in roots {
            if !seen.insert(r).inserted { out.append(Lf(L("“%@” is chosen twice."), r)); continue }
            if !exists(r) { out.append(Lf(L("“%@” doesn't exist."), r)) }
        }
        for a in roots { for b in roots where a != b && isInside(b, a) {
            out.append(Lf(L("“%@” is inside “%@”, which is already chosen."), b, a))
        } }
        return out
    }

    public static func isInside(_ path: String, _ folder: String) -> Bool {
        folder == "/" ? path != "/" : path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Adds a place to a list: one inside a listed place is refused; listed places inside the new one are replaced.
    public static func add(_ path: String, to list: inout [String]) -> String? {
        if list.contains(path) { return Lf(L("“%@” is already in the list."), path) }
        if let outer = list.first(where: { isInside(path, $0) }) { return Lf(L("“%@” is inside “%@”, which is already in the list."), path, outer) }
        list.removeAll { isInside($0, path) }
        list.append(path)
        return nil
    }
}
