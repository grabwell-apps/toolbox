import Darwin
import Foundation

/// One directory entry as the walker reads it.
public struct DirEntry: Equatable, Sendable {
    public var name: String
    public var isFolder: Bool
    public var isSymlink: Bool
    public var size: Int64
    public var modified: Int32
    public var created: Int32
    public var accessed: Int32
    public var bsdFlags: UInt32
    public var device: Int32
    public var linkCount: UInt32

    public var isHidden: Bool { bsdFlags & UInt32(UF_HIDDEN) != 0 || name.hasPrefix(".") }
    public var isLocked: Bool { bsdFlags & UInt32(UF_IMMUTABLE) != 0 }
    /// A cloud folder or file whose contents aren't on this Mac (listing a dataless folder would download it).
    public var isDataless: Bool { bsdFlags & 0x4000_0000 != 0 }
    public var isPackage: Bool { isFolder && DirEntry.packageExtensions.contains((name as NSString).pathExtension.lowercased()) }

    public var indexFlags: FileIndex.Flags {
        var f: FileIndex.Flags = []
        if isHidden { f.insert(.hidden) }
        if isLocked { f.insert(.locked) }
        if isSymlink { f.insert(.symlink) }
        if isPackage { f.insert(.package) }
        return f
    }

    public var newItem: FileIndex.NewItem {
        FileIndex.NewItem(name: name, isFolder: isFolder, size: size, modified: modified, created: created, accessed: accessed, flags: indexFlags)
    }

    /// Folders macOS shows as one file (checked by extension: asking Launch Services per folder would be slow).
    public static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "appex", "xpc", "qlgenerator", "mdimporter", "prefpane", "saver",
        "rtfd", "pages", "numbers", "key", "photoslibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle",
        "xcodeproj", "xcworkspace", "playground", "logicx", "band", "lproj_", "scptd", "wdgt", "pkg", "mpkg", "sparsebundle",
        "photolibrary", "aplibrary", "textbundle", "bear", "dSYM".lowercased(), "docset", "component", "vst", "vst3", "au",
    ]
}

/// Reads directories with `getattrlistbulk` (names, kinds, sizes, dates and flags for many entries per call), the
/// fastest way macOS offers; falls back to reading the names and `lstat` each when a file system can't do that.
public enum DirectoryReader {
    /// Calls `body` for each entry; returns 0, or the error number when the folder couldn't be opened or read.
    @discardableResult
    public static func read(_ path: String, _ body: (DirEntry) -> Void) -> Int32 {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 { return errno }
        defer { close(fd) }
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(truncatingIfNeeded: ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(truncatingIfNeeded: ATTR_CMN_NAME) | attrgroup_t(truncatingIfNeeded: ATTR_CMN_DEVID)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_OBJTYPE) | attrgroup_t(truncatingIfNeeded: ATTR_CMN_CRTIME) | attrgroup_t(truncatingIfNeeded: ATTR_CMN_MODTIME) | attrgroup_t(truncatingIfNeeded: ATTR_CMN_ACCTIME)
            | attrgroup_t(truncatingIfNeeded: ATTR_CMN_FLAGS)
        al.fileattr = attrgroup_t(truncatingIfNeeded: ATTR_FILE_LINKCOUNT) | attrgroup_t(truncatingIfNeeded: ATTR_FILE_TOTALSIZE)
        let bufSize = 128 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { buf.deallocate() }
        var first = true
        while true {
            let n = getattrlistbulk(fd, &al, buf, bufSize, 0)
            if n < 0 {
                let e = errno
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
                var name = ""
                var device: Int32 = 0
                var type: UInt32 = 0
                var crt: Int32 = 0, mod: Int32 = 0, acc: Int32 = 0
                var bsd: UInt32 = 0
                var links: UInt32 = 1
                var size: Int64 = 0
                let c = returned.commonattr
                if c & attrgroup_t(truncatingIfNeeded: ATTR_CMN_NAME) != 0 {
                    let off = Int(f.loadUnaligned(as: Int32.self))
                    let len = Int(f.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                    let start = (f + off).assumingMemoryBound(to: UInt8.self)
                    name = String(decoding: UnsafeBufferPointer(start: start, count: max(0, len - 1)), as: UTF8.self)
                    f += 8
                }
                if c & attrgroup_t(truncatingIfNeeded: ATTR_CMN_DEVID) != 0 { device = f.loadUnaligned(as: Int32.self); f += 4 }
                if c & attrgroup_t(truncatingIfNeeded: ATTR_CMN_OBJTYPE) != 0 { type = f.loadUnaligned(as: UInt32.self); f += 4 }
                func ts() -> Int32 {
                    let s = f.loadUnaligned(as: Int.self)
                    f += MemoryLayout<timespec>.size
                    return FileIndex.stamp(s)
                }
                if c & attrgroup_t(truncatingIfNeeded: ATTR_CMN_CRTIME) != 0 { crt = ts() }
                if c & attrgroup_t(truncatingIfNeeded: ATTR_CMN_MODTIME) != 0 { mod = ts() }
                if c & attrgroup_t(truncatingIfNeeded: ATTR_CMN_ACCTIME) != 0 { acc = ts() }
                if c & attrgroup_t(truncatingIfNeeded: ATTR_CMN_FLAGS) != 0 { bsd = f.loadUnaligned(as: UInt32.self); f += 4 }
                let fa = returned.fileattr
                if fa & attrgroup_t(truncatingIfNeeded: ATTR_FILE_LINKCOUNT) != 0 { links = f.loadUnaligned(as: UInt32.self); f += 4 }
                if fa & attrgroup_t(truncatingIfNeeded: ATTR_FILE_TOTALSIZE) != 0 { size = f.loadUnaligned(as: Int64.self); f += 8 }
                let isDir = type == UInt32(VDIR.rawValue)
                let isLink = type == UInt32(VLNK.rawValue)
                if !name.isEmpty {
                    body(DirEntry(name: name, isFolder: isDir, isSymlink: isLink, size: isDir ? 0 : size, modified: mod, created: crt,
                                  accessed: acc, bsdFlags: bsd, device: device, linkCount: links))
                }
                p += length
            }
        }
    }

    /// Names first, then `lstat` for each (file systems without bulk reads).
    static func readSlowly(_ path: String, _ body: (DirEntry) -> Void) -> Int32 {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return EACCES }
        for name in names {
            if let e = entry(path == "/" ? "/" + name : path + "/" + name) { body(e) }
        }
        return 0
    }

    /// One item read with `lstat` (also used for a root and for single changed files).
    public static func entry(_ path: String) -> DirEntry? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let kind = st.st_mode & S_IFMT
        return DirEntry(name: (path as NSString).lastPathComponent, isFolder: kind == S_IFDIR, isSymlink: kind == S_IFLNK,
                        size: kind == S_IFDIR ? 0 : Int64(st.st_size), modified: FileIndex.stamp(Int(st.st_mtimespec.tv_sec)),
                        created: FileIndex.stamp(Int(st.st_birthtimespec.tv_sec)), accessed: FileIndex.stamp(Int(st.st_atimespec.tv_sec)),
                        bsdFlags: st.st_flags, device: st.st_dev, linkCount: UInt32(st.st_nlink))
    }

    /// Items on the volume holding `path` (from the file system's own count), for an honest progress estimate.
    public static func itemEstimate(_ path: String) -> Int? {
        var s = statfs()
        guard statfs(path, &s) == 0, s.f_files > s.f_ffree else { return nil }
        let used = Int(s.f_files - s.f_ffree)
        return used > 0 ? used : nil
    }
}

/// What the index leaves out (settings › Exclusions). Shown on the settings page in full (lesson: say clearly what
/// isn't indexed).
public struct IndexRules: Sendable, Equatable {
    public var skipHidden = false
    public var skipSystem = true
    /// Private folders stay out: other apps' containers and macOS's own private data (see `PrivateData`).
    public var skipOtherAppsData = true
    /// Other people's home folders (`/Users/<someone else>`) stay out.
    public var skipOtherHomes = true
    /// This user's home folder (the one home that is indexed when `skipOtherHomes` is on).
    public var home = NSHomeDirectory()
    /// Folders left out with everything inside them (full paths, `~` already expanded).
    public var excludedFolders: [String] = []
    /// Folder name or path patterns: wildcards (`*`, `?`) or `regex:` followed by an expression.
    public var excludedPatterns: [String] = []
    /// Only files matching one of these are indexed (folders always are); empty = all files.
    public var includeOnlyFiles: [String] = []
    public var excludeFiles: [String] = []
    /// False = the exclusion lists are off (hidden/system choices still apply).
    public var listsOn = true
    public init() {}

    /// Folders macOS keeps for itself, never useful in results (left out when "Leave out system folders" is on).
    public static let systemFolders = [
        "/System/Volumes", "/dev", "/private/var/vm", "/private/var/folders", "/private/var/db", "/.Spotlight-V100", "/.fseventsd",
        "/.DocumentRevisions-V100", "/.MobileBackups", "/.vol", "/.TemporaryItems", "/Library/Caches", "/System/Library/Caches",
        "/private/var/tmp",
    ]
    /// Always left out (the firmlinked copy of the data volume and other volumes' mount points are indexed as their own
    /// roots).
    public static let alwaysExcluded = ["/System/Volumes/Data", "/Volumes"]

    public func skipFolder(path: String, name: String, hidden: Bool) -> Bool {
        if skipHidden && hidden { return true }
        if skipSystem && IndexRules.systemFolders.contains(path) { return true }
        if skipOtherAppsData && PrivateData.isPrivateFolder(path, home: home) { return true }
        if skipOtherHomes && isOtherHome(path, name: name) { return true }
        if listsOn {
            if excludedFolders.contains(where: { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) { return true }
            if !excludedPatterns.isEmpty && IndexRules.matches(excludedPatterns, name: name, path: path) { return true }
        }
        return false
    }

    /// `/Users/<name>` for anyone but this user (Shared is everyone's).
    public func isOtherHome(_ path: String, name: String) -> Bool {
        guard path.hasPrefix("/Users/"), path.count > 7, !path.dropFirst(7).contains("/") else { return false }
        return name != "Shared" && path != home && !name.hasPrefix(".")
    }

    /// The folder or one of the folders holding it below `root` is left out (change events, refreshes). The root
    /// itself and what holds it are the user's choice and never count.
    public func excludes(path: String, below root: String) -> Bool {
        var p = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        let top = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
        guard p != top, p.hasPrefix(top == "/" ? "/" : top + "/") else { return false }
        while p.count > top.count && p.count > 1 {
            let name = (p as NSString).lastPathComponent
            if IndexRules.alwaysExcluded.contains(p) { return true }
            if skipFolder(path: p, name: name, hidden: name.hasPrefix(".") && skipHidden) { return true }
            p = (p as NSString).deletingLastPathComponent
        }
        return false
    }

    public func skipFile(path: String, name: String, hidden: Bool) -> Bool {
        if skipHidden && hidden { return true }
        guard listsOn else { return false }
        if !includeOnlyFiles.isEmpty && !IndexRules.matches(includeOnlyFiles, name: name, path: path) { return true }
        if !excludeFiles.isEmpty && IndexRules.matches(excludeFiles, name: name, path: path) { return true }
        return false
    }

    /// A pattern with `/` matches the full path, otherwise the name; `regex:` patterns are regular expressions.
    public static func matches(_ patterns: [String], name: String, path: String) -> Bool {
        for p in patterns where !p.isEmpty {
            if p.hasPrefix("regex:") {
                if let r = try? NSRegularExpression(pattern: String(p.dropFirst(6)), options: [.caseInsensitive]) {
                    let target = p.contains("/") ? path : name
                    if r.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)) != nil { return true }
                }
            } else if Wildcard.match(p, p.contains("/") ? path : name, caseSensitive: false) { return true }
        }
        return false
    }
}

/// Is the Mac busy? The walker pauses while it is (load above 1.5 per core, or little free memory).
public enum SystemLoad {
    public static func freeMemoryPercent() -> Int {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return 100 }
        let free = UInt64(stats.free_count) + UInt64(stats.inactive_count) + UInt64(stats.purgeable_count) + UInt64(stats.speculative_count)
        let pageSize = UInt64(vm_kernel_page_size)
        let total = ProcessInfo.processInfo.physicalMemory
        guard total > 0 else { return 100 }
        return Int(min(100, free * pageSize * 100 / total))
    }

    public static func loadPerCore() -> Double {
        var l = [Double](repeating: 0, count: 3)
        guard getloadavg(&l, 3) > 0 else { return 0 }
        return l[0] / Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
    }

    public static func isBusy(maxLoadPerCore: Double = 1.5, minFreePercent: Int = 15) -> Bool {
        loadPerCore() > maxLoadPerCore || freeMemoryPercent() < minFreePercent
    }

    /// Background priority for the current thread's disk reads and CPU.
    public static func lowerCurrentThread() {
        setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_THROTTLE)
        setpriority(PRIO_DARWIN_THREAD, 0, PRIO_DARWIN_BG)
    }
}

/// Walks folders into the index: reads each folder (outside the lock), then adds its items in one locked step.
/// No object is kept per file; the to-do list is a stack of folder numbers.
public final class IndexWalker {
    public struct Progress: Equatable, Sendable {
        public var files = 0
        public var folders = 0
        public var unreadable = 0
        public var skipped = 0
        public var current = ""
        public var estimatedTotal: Int?
        public var paused = false
        public init() {}
        public var items: Int { files + folders }
        /// 0…1 when the volume's item count is known (an estimate: the volume also holds what we leave out).
        public var fraction: Double? {
            guard let t = estimatedTotal, t > 0 else { return nil }
            return min(0.99, Double(items) / Double(t))
        }
    }

    public let index: FileIndex
    public var rules: IndexRules
    /// Devices whose folders are entered (the volume's own, plus the data volume for "/"); empty = any.
    public var devices: Set<Int32> = []
    public var shouldStop: () -> Bool = { false }
    public var isBusy: () -> Bool = { false }
    public var onProgress: (Progress) -> Void = { _ in }
    public private(set) var progress = Progress()
    /// Time stamp written as "noticed" on items found by a rescan (0 during a first index).
    public var noticed: Int32 = 0
    /// Folders whose list couldn't be read (shown as "couldn't be read" with the Full Disk Access advice).
    public private(set) var unreadableFolders: [String] = []
    /// Folders marked unread (refused by macOS, cloud-only, other volumes) are read again only when this is on: a
    /// rescan the user asked for. Automatic work (change events, catching up, schedules) never asks macOS again for a
    /// folder it refused, so a refusal (and its "Data Access Blocked" notice) can't repeat on its own.
    public var retryUnread = false
    /// Called with every folder about to be listed (tests check what is read).
    public var willRead: (String) -> Void = { _ in }

    public init(index: FileIndex, rules: IndexRules) {
        self.index = index; self.rules = rules
    }

    /// Indexes everything below `folder` (an entry already in the index). Folder sizes are summed at the end.
    public func walk(_ folder: UInt32, subfolders: Bool = true) {
        let start = index.read { UInt32(index.count) }
        var stack: [UInt32] = [folder]
        var sinceCheck = 0
        var lastReport = Date.distantPast
        while let f = stack.popLast() {
            if shouldStop() { break }
            sinceCheck += 1
            if sinceCheck >= 64 { sinceCheck = 0; waitWhileBusy() }
            let path = index.read { index.path(f) }
            var items: [DirEntry] = []
            willRead(path)
            let err = DirectoryReader.read(path) { items.append($0) }
            progress.current = path
            if err == ENOENT || err == ENOTDIR {
                // Gone between the parent's list and now (an app copy being replaced): not a refusal.
                index.write { _ = index.remove(f) }
                continue
            }
            if err != 0 {
                progress.unreadable += 1
                if unreadableFolders.count < 200 { unreadableFolders.append(path) }
                index.write { index.setUnread(f, true) }
                continue
            }
            var newFolders: [UInt32] = []
            index.write {
                index.setUnread(f, false)
                for e in items {
                    let full = path == "/" ? "/" + e.name : path + "/" + e.name
                    if e.isFolder {
                        if rules.skipFolder(path: full, name: e.name, hidden: e.isHidden) || IndexRules.alwaysExcluded.contains(full) {
                            progress.skipped += 1; continue
                        }
                        let i = index.add(e.newItem, to: f, sizes: false, noticed: noticed)
                        progress.folders += 1
                        let otherVolume = !devices.isEmpty && !devices.contains(e.device)
                        if otherVolume || e.isDataless || !subfolders { index.setUnread(i, true) } else { newFolders.append(i) }
                    } else {
                        if rules.skipFile(path: full, name: e.name, hidden: e.isHidden) { progress.skipped += 1; continue }
                        index.add(e.newItem, to: f, sizes: false, noticed: noticed)
                        progress.files += 1
                    }
                }
            }
            stack.append(contentsOf: newFolders.reversed())
            if Date().timeIntervalSince(lastReport) > 0.25 { lastReport = Date(); onProgress(progress) }
        }
        index.write { index.recomputeFolderSizes(from: start) }
        onProgress(progress)
    }

    // MARK: Rescans (changes from FSEvents, network rescans)

    public enum Change: Equatable, Sendable {
        case created(String, isFolder: Bool, size: Int64)
        case deleted(String, isFolder: Bool, size: Int64)
        case modified(String, size: Int64)
    }

    /// Compares one folder's list with the index: new items are added (new folders walked), gone ones removed,
    /// changed sizes, dates and flags updated. Returns what changed and the entries touched.
    @discardableResult
    public func rescan(_ folder: UInt32, deep: Bool = false, fast: Bool = false) -> (changes: [Change], touched: [UInt32]) {
        var changes: [Change] = []
        var touched: [UInt32] = []
        // Started inside a folder the rules leave out (a change event or refresh under an index saved with other
        // rules): that stale part leaves without being read. Folders below are checked one by one as they come.
        let stale: Bool = index.read {
            guard index.isLive(folder), !index.flagSet(folder).contains(.root), let root = index.root(of: folder) else { return false }
            return rules.excludes(path: index.path(folder), below: root.path)
        }
        if stale {
            index.write { _ = index.remove(folder) }
            return (changes, touched)
        }
        var queue: [UInt32] = [folder]
        var sinceCheck = 0
        while let f = queue.popLast() {
            if shouldStop() { break }
            sinceCheck += 1
            if sinceCheck >= 64 { sinceCheck = 0; waitWhileBusy() }
            let (path, known, storedModified, unread, isRoot): (String, [String: UInt32], Int32, Bool, Bool) = index.read {
                guard index.isLive(f) else { return ("", [:], 0, false, false) }
                var m: [String: UInt32] = [:]
                for c in index.children(f) { m[index.name(c)] = c }
                let fl = index.flagSet(f)
                return (index.path(f), m, index.modifiedOf(f), fl.contains(.unread), fl.contains(.root))
            }
            if path.isEmpty { continue }
            // A folder the rules now leave out (an index saved under other rules) leaves without being read.
            if !isRoot && (rules.skipFolder(path: path, name: (path as NSString).lastPathComponent, hidden: (path as NSString).lastPathComponent.hasPrefix("."))
                           || IndexRules.alwaysExcluded.contains(path)) {
                index.write { _ = index.remove(f) }
                continue
            }
            // A folder macOS refused (or one left unread on purpose) is not asked for again unless the user asked.
            if unread && !retryUnread && !PrivateData.mayRetryUnread(path) { continue }
            guard let selfEntry = DirectoryReader.entry(path), selfEntry.isFolder else {
                // The folder itself has gone: remove it (its parent's rescan reports it).
                index.write { _ = index.remove(f) }
                continue
            }
            if fast && selfEntry.modified == storedModified && !known.isEmpty {
                if deep { queue.append(contentsOf: index.read { index.children(f).filter { index.isFolder($0) && index.isLive($0) } }) }
                continue
            }
            var items: [DirEntry] = []
            willRead(path)
            let err = DirectoryReader.read(path) { items.append($0) }
            if err == ENOENT || err == ENOTDIR {
                index.write { _ = index.remove(f) }
                continue
            }
            if err != 0 {
                if unreadableFolders.count < 200 { unreadableFolders.append(path) }
                index.write { index.setUnread(f, true) }
                continue
            }
            var walkNew: [UInt32] = []
            var subfolders: [UInt32] = []
            index.write {
                index.setUnread(f, false)
                index.update(f, modified: selfEntry.modified)
                var seen = Set<String>()
                for e in items {
                    let full = path == "/" ? "/" + e.name : path + "/" + e.name
                    seen.insert(e.name)
                    let skip = e.isFolder ? (rules.skipFolder(path: full, name: e.name, hidden: e.isHidden) || IndexRules.alwaysExcluded.contains(full))
                        : rules.skipFile(path: full, name: e.name, hidden: e.isHidden)
                    if let k = known[e.name] {
                        if skip || index.isFolder(k) != e.isFolder {
                            changes.append(.deleted(full, isFolder: index.isFolder(k), size: index.sizeOf(k)))
                            index.remove(k)
                            if skip { continue }
                        } else {
                            let before = (index.sizeOf(k), index.modifiedOf(k), index.flagSet(k))
                            index.update(k, size: e.size, modified: e.modified, created: e.created, accessed: e.accessed, flags: e.indexFlags, noticed: noticed)
                            if !e.isFolder && (before.0 != e.size || before.1 != e.modified || before.2 != index.flagSet(k)) {
                                changes.append(.modified(full, size: e.size)); touched.append(k)
                            } else if e.isFolder && before.2 != index.flagSet(k) { touched.append(k) }
                            if e.isFolder && deep {
                                // Unread folders are tried again only on request, and never cloud-only ones or other volumes.
                                let sameVolume = devices.isEmpty || devices.contains(e.device)
                                if !index.flagSet(k).contains(.unread) || ((retryUnread || PrivateData.mayRetryUnread(full)) && !e.isDataless && sameVolume) { subfolders.append(k) }
                            }
                            continue
                        }
                    }
                    if skip { continue }
                    let i = index.add(e.newItem, to: f, sizes: true, noticed: noticed)
                    touched.append(i)
                    changes.append(.created(full, isFolder: e.isFolder, size: e.size))
                    let otherVolume = !devices.isEmpty && !devices.contains(e.device)
                    if e.isFolder { if otherVolume || e.isDataless { index.setUnread(i, true) } else { walkNew.append(i) } }
                }
                for (name, k) in known where !seen.contains(name) && index.isLive(k) {
                    changes.append(.deleted(path == "/" ? "/" + name : path + "/" + name, isFolder: index.isFolder(k), size: index.sizeOf(k)))
                    index.remove(k)
                }
            }
            for w in walkNew {
                let before = index.read { index.count }
                walk(w)
                let after = index.read { index.count }
                touched.append(contentsOf: (before..<after).map { UInt32($0) })
            }
            queue.append(contentsOf: subfolders)
        }
        return (changes, touched)
    }

    /// Waits while the Mac is busy (or indexing is paused), reporting "paused".
    private func waitWhileBusy() {
        while isBusy() && !shouldStop() {
            progress.paused = true
            onProgress(progress)
            Thread.sleep(forTimeInterval: 2)
        }
        if progress.paused { progress.paused = false; onProgress(progress) }
    }

    // MARK: Pruning

    /// Removes every entry the rules leave out (an index saved under older rules or by an older version): such
    /// folders leave without ever being read. Only folders are checked unless the rules can leave out files.
    /// Call inside `index.write`. Returns how many entries went.
    @discardableResult
    public static func prune(_ index: FileIndex, rules: IndexRules) -> Int {
        let checkFiles = rules.skipHidden || (rules.listsOn && (!rules.includeOnlyFiles.isEmpty || !rules.excludeFiles.isEmpty))
        var removed = 0
        var stack: [(UInt32, String)] = index.roots.filter { $0.kind != .fileList }.compactMap { r in index.isLive(r.index) ? (r.index, r.path) : nil }
        while let (f, path) = stack.popLast() {
            for c in index.children(f) {
                let isFolder = index.isFolder(c)
                if !isFolder && !checkFiles { continue }
                let name = index.name(c)
                let full = path == "/" ? "/" + name : path + "/" + name
                let hidden = index.flagSet(c).contains(.hidden)
                if isFolder {
                    if rules.skipFolder(path: full, name: name, hidden: hidden) || IndexRules.alwaysExcluded.contains(full) {
                        removed += index.remove(c)
                    } else {
                        stack.append((c, full))
                    }
                } else if rules.skipFile(path: full, name: name, hidden: hidden) {
                    removed += index.remove(c)
                }
            }
        }
        return removed
    }
}

/// `*` (not across `/`), `**` (across folders), `?` (one character) matching for exclusion lists and file lists.
public enum Wildcard {
    public static func match(_ pattern: String, _ text: String, caseSensitive: Bool) -> Bool {
        let p = Array((caseSensitive ? pattern : FileIndex.fold(pattern)).unicodeScalars)
        let t = Array((caseSensitive ? text : FileIndex.fold(text)).unicodeScalars)
        return matchScalars(p, 0, t, 0)
    }

    static func matchScalars(_ p: [Unicode.Scalar], _ pi: Int, _ t: [Unicode.Scalar], _ ti: Int) -> Bool {
        var pi = pi, ti = ti
        var starP = -1, starT = -1, deep = false
        while ti < t.count {
            if pi < p.count && p[pi] == "*" {
                deep = pi + 1 < p.count && p[pi + 1] == "*"
                pi += deep ? 2 : 1
                starP = pi; starT = ti
                continue
            }
            if pi < p.count && (p[pi] == "?" ? t[ti] != "/" : p[pi] == t[ti]) { pi += 1; ti += 1; continue }
            if starP >= 0 && (deep || t[starT] != "/") {
                starT += 1; ti = starT; pi = starP
                continue
            }
            return false
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
