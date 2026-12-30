import Darwin
import Foundation

/// What we know about one item of a space scan.
public struct SpaceFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let folder = SpaceFlags(rawValue: 1 << 0)
    public static let package = SpaceFlags(rawValue: 1 << 1)
    public static let symlink = SpaceFlags(rawValue: 1 << 2)
    public static let hidden = SpaceFlags(rawValue: 1 << 3)
    /// A folder we couldn't read: shown empty, its size is part of the hidden space.
    public static let unreadable = SpaceFlags(rawValue: 1 << 4)
    /// Has more than one hard link.
    public static let hardlink = SpaceFlags(rawValue: 1 << 5)
    /// A later link of a file already counted: size zero here.
    public static let hardlinkSecondary = SpaceFlags(rawValue: 1 << 6)
    /// May share its blocks with an APFS clone.
    public static let clone = SpaceFlags(rawValue: 1 << 7)
    /// A clone whose shared blocks were already counted for another copy.
    public static let cloneSecondary = SpaceFlags(rawValue: 1 << 8)
    /// Compressed by the file system (takes less space than its size).
    public static let compressed = SpaceFlags(rawValue: 1 << 9)
    /// A cloud file or folder whose contents aren't on this Mac (never opened or downloaded by the scan).
    public static let cloud = SpaceFlags(rawValue: 1 << 10)
    /// Gone since the scan (found by a check or the change watcher): struck through.
    public static let missing = SpaceFlags(rawValue: 1 << 11)
    /// Something inside changed since the scan.
    public static let changed = SpaceFlags(rawValue: 1 << 12)
    /// Another volume mounted here (not crossed).
    public static let otherVolume = SpaceFlags(rawValue: 1 << 13)
    /// Deleted or moved to the Trash from the app.
    public static let deleted = SpaceFlags(rawValue: 1 << 14)
    /// The joint top of a scan of several places.
    public static let virtualRoot = SpaceFlags(rawValue: 1 << 15)
    /// macOS may delete it by itself when space runs short.
    public static let purgeable = SpaceFlags(rawValue: 1 << 16)
    /// The scan was cancelled before this folder was read.
    public static let unscanned = SpaceFlags(rawValue: 1 << 17)
    /// Left out by the scan filter.
    public static let filteredOut = SpaceFlags(rawValue: 1 << 18)
    /// A sparse file (holes take no space).
    public static let sparse = SpaceFlags(rawValue: 1 << 19)
}

/// How sizes are counted.
public enum SizeMeasure: String, Codable, CaseIterable, Sendable {
    /// Space on disk: what deleting would free (compressed files count smaller, holes not at all). The default.
    case allocated
    /// The size files report.
    case logical
    /// Number of files.
    case count

    public var title: String {
        switch self {
        case .allocated: return L("Space on disk")
        case .logical: return L("File size")
        case .count: return L("Number of files")
        }
    }
}

/// The result of a space scan: one compact tree (no object per item). Children of a folder sit next to each other
/// (`childStart` … `childStart + childCount`), so the tree needs no per-folder lists. Folder sizes are totals.
public final class SpaceTree {
    public private(set) var count = 0
    var nameBytes: [UInt8] = []
    var nameStart: [UInt32] = []
    var nameLen: [UInt16] = []
    public internal(set) var parent: [Int32] = []
    public internal(set) var childStart: [Int32] = []
    public internal(set) var childCount: [Int32] = []
    public internal(set) var flagBits: [UInt32] = []
    public internal(set) var logical: [Int64] = []
    public internal(set) var allocated: [Int64] = []
    /// Files inside (1 for a file).
    public internal(set) var files: [Int32] = []
    public internal(set) var folders: [Int32] = []
    public internal(set) var modified: [Int32] = []
    /// Newest modification date of anything inside (own date for files).
    public internal(set) var newest: [Int32] = []
    /// Bytes only this file holds (APFS clones share the rest), for the few files that may share blocks.
    public internal(set) var privateBytes: [Int32: Int64] = [:]

    /// When and how the scan ran.
    public var scannedAt = Date()
    public var duration: TimeInterval = 0
    public var cancelled = false
    /// Online-only cloud files: their size in the cloud (not on this Mac).
    public var cloudBytes: Int64 = 0
    public var cloudFiles = 0
    /// Folders that couldn't be read, with the reason.
    public var unreadable: [SpaceProblem] = []
    /// Name of the filter used while scanning ("" = none).
    public var filterName = ""
    /// The user's note, saved with the scan.
    public var comment = ""
    /// Volume figures when the scan started (for hidden space and "freed since").
    public var volume: VolumeFigures?
    /// Space freed from this result since the scan (deleted or trashed in the app).
    public var freedSince: Int64 = 0
    public var deletedCount = 0
    /// True when loaded from a file (only rescans, no refresh).
    public var loadedFromFile = false

    public init() {}

    // MARK: Building

    @discardableResult
    func append(name: String, parent p: Int32, flags f: SpaceFlags, logical l: Int64 = 0, allocated a: Int64 = 0,
                modified m: Int32 = 0) -> Int32 {
        let i = Int32(count)
        let bytes = Array(name.utf8.prefix(Int(UInt16.max)))
        nameStart.append(UInt32(nameBytes.count))
        nameLen.append(UInt16(bytes.count))
        nameBytes.append(contentsOf: bytes)
        parent.append(p)
        childStart.append(0)
        childCount.append(0)
        flagBits.append(f.rawValue)
        logical.append(l)
        allocated.append(a)
        let isFile = !f.contains(.folder)
        files.append(isFile && !f.contains(.symlink) ? 1 : 0)
        folders.append(0)
        modified.append(m)
        newest.append(m)
        count += 1
        return i
    }

    func setChildren(_ i: Int32, start: Int32, count n: Int32) { childStart[Int(i)] = start; childCount[Int(i)] = n }
    func setFlags(_ i: Int32, _ f: SpaceFlags) { flagBits[Int(i)] = f.rawValue }
    func insertFlags(_ i: Int32, _ f: SpaceFlags) { flagBits[Int(i)] |= f.rawValue }
    func removeFlags(_ i: Int32, _ f: SpaceFlags) { flagBits[Int(i)] &= ~f.rawValue }

    /// Adds every item's size to its folders (children always come after their parent).
    func totalUp() {
        for i in 0..<count where flagBits[i] & SpaceFlags.folder.rawValue != 0 && childCount[i] > 0 {
            logical[i] = 0; allocated[i] = 0; files[i] = 0; folders[i] = 0; newest[i] = modified[i]
        }
        var i = count - 1
        while i > 0 {
            let p = Int(parent[i])
            if p >= 0 && flagBits[i] & SpaceFlags.deleted.rawValue == 0 && !isDeadIndex(i) {
                logical[p] += logical[i]
                allocated[p] += allocated[i]
                files[p] += files[i]
                folders[p] += folders[i] + (flagBits[i] & SpaceFlags.folder.rawValue != 0 ? 1 : 0)
                if newest[i] > newest[p] { newest[p] = newest[i] }
            }
            i -= 1
        }
    }

    /// Nodes cut off by a rescan (their parent no longer lists them).
    var dead = IndexSet()
    func isDeadIndex(_ i: Int) -> Bool { !dead.isEmpty && dead.contains(i) }

    // MARK: Reading

    public func name(_ i: Int32) -> String {
        let s = Int(nameStart[Int(i)]), n = Int(nameLen[Int(i)])
        return nameBytes.withUnsafeBufferPointer { String(decoding: UnsafeBufferPointer(rebasing: $0[s..<(s + n)]), as: UTF8.self) }
    }
    public func flags(_ i: Int32) -> SpaceFlags { SpaceFlags(rawValue: flagBits[Int(i)]) }
    public func isFolder(_ i: Int32) -> Bool { flagBits[Int(i)] & SpaceFlags.folder.rawValue != 0 }
    public func isGone(_ i: Int32) -> Bool { flagBits[Int(i)] & (SpaceFlags.deleted.rawValue) != 0 || isDeadIndex(Int(i)) }

    /// Children in storage order (not sorted), without deleted ones.
    public func children(_ i: Int32) -> [Int32] {
        let s = childStart[Int(i)], n = childCount[Int(i)]
        guard n > 0 else { return [] }
        return (s..<(s + n)).filter { flagBits[Int($0)] & SpaceFlags.deleted.rawValue == 0 }
    }

    /// Children, largest first by the measure (ties by name).
    public func sortedChildren(_ i: Int32, by m: SizeMeasure) -> [Int32] {
        children(i).sorted { a, b in
            let x = value(a, m), y = value(b, m)
            return x != y ? x > y : name(a).localizedStandardCompare(name(b)) == .orderedAscending
        }
    }

    public func value(_ i: Int32, _ m: SizeMeasure) -> Int64 {
        switch m {
        case .allocated: return allocated[Int(i)]
        case .logical: return logical[Int(i)]
        case .count: return Int64(files[Int(i)])
        }
    }

    public var root: Int32 { 0 }
    public var isMultiRoot: Bool { count > 0 && flags(0).contains(.virtualRoot) }

    /// Full path of an item (the joint top of a multi-place scan has no path: "").
    public func path(_ i: Int32) -> String {
        var parts: [String] = []
        var n = i
        while n >= 0 {
            let p = parent[Int(n)]
            if p < 0 {
                if !flags(n).contains(.virtualRoot) { parts.append(name(n)) }
                break
            }
            if flags(p).contains(.virtualRoot) { parts.append(name(n)); break }
            parts.append(name(n))
            n = p
        }
        guard let top = parts.last else { return "" }
        var out = top
        for comp in parts.dropLast().reversed() { out += (out.hasSuffix("/") ? "" : "/") + comp }
        return out
    }

    public func depth(_ i: Int32) -> Int {
        var d = 0, n = parent[Int(i)]
        while n >= 0 { d += 1; n = parent[Int(n)] }
        return d
    }

    public func ancestors(_ i: Int32) -> [Int32] {
        var out: [Int32] = [], n = parent[Int(i)]
        while n >= 0 { out.append(n); n = parent[Int(n)] }
        return out
    }

    public func isAncestor(_ a: Int32, of b: Int32) -> Bool {
        var n = parent[Int(b)]
        while n >= 0 { if n == a { return true }; n = parent[Int(n)] }
        return false
    }

    /// The item at a path, or nil.
    public func find(_ path: String) -> Int32? {
        guard count > 0 else { return nil }
        let tops: [Int32] = isMultiRoot ? children(0) : [0]
        for t in tops {
            let tp = self.path(t)
            if path == tp { return t }
            let prefix = tp.hasSuffix("/") ? tp : tp + "/"
            guard path.hasPrefix(prefix) else { continue }
            var node = t
            for comp in path.dropFirst(prefix.count).split(separator: "/") {
                guard let next = children(node).first(where: { name($0) == comp }) else { return nil }
                node = next
            }
            return node
        }
        return nil
    }

    /// Lower-case extension of a file ("" when none).
    public func ext(_ i: Int32) -> String {
        let n = name(i)
        guard let dot = n.lastIndex(of: "."), dot != n.startIndex else { return "" }
        let e = n[n.index(after: dot)...]
        return e.count <= 12 && !e.contains(" ") ? e.lowercased() : ""
    }

    public func date(_ s: Int32) -> Date? { s == 0 ? nil : Date(timeIntervalSinceReferenceDate: Double(s)) }

    /// About how much memory the result takes (shown next to Forget).
    public var memoryBytes: Int {
        nameBytes.count + count * (4 + 2 + 4 * 4 + 4 + 8 * 2 + 4 * 4) + privateBytes.count * 24
    }

    /// Every live item under (and including) `i`, depth first.
    public func walk(_ i: Int32, _ body: (Int32) -> Bool) {
        var stack: [Int32] = [i]
        while let n = stack.popLast() {
            if isGone(n) { continue }
            if !body(n) { continue }
            if childCount[Int(n)] > 0 { stack.append(contentsOf: children(n).reversed()) }
        }
    }

    // MARK: Changing after the scan

    /// Marks an item deleted and takes its size out of every folder above it. Returns the space it held.
    @discardableResult
    public func markDeleted(_ i: Int32) -> Int64 {
        guard !isGone(i), i != 0 else { return 0 }
        let a = allocated[Int(i)], l = logical[Int(i)], f = files[Int(i)], fo = folders[Int(i)] + (isFolder(i) ? 1 : 0)
        insertFlags(i, .deleted)
        for p in ancestors(i) {
            allocated[Int(p)] -= a; logical[Int(p)] -= l; files[Int(p)] -= f; folders[Int(p)] -= fo
        }
        deletedCount += 1
        return a
    }

    public func markMissing(_ i: Int32, _ on: Bool = true) { if on { insertFlags(i, .missing) } else { removeFlags(i, .missing) } }
    public func markChanged(_ i: Int32) { insertFlags(i, .changed) }
    public func clearChanged(_ i: Int32) { removeFlags(i, .changed) }

    /// Puts a fresh scan of one folder in place of what was there (results swapped in), keeping the rest.
    public func graft(_ sub: SpaceTree, at node: Int32) {
        guard sub.count > 0, node >= 0, Int(node) < count else { return }
        // Old children (and everything below them) are cut off.
        let s = childStart[Int(node)], n = childCount[Int(node)]
        if n > 0 { for c in s..<(s + n) { walk(c) { dead.insert(Int($0)); return true } } }
        var map: [Int32: Int32] = [0: node]
        // Children of a folder are contiguous in `sub` and stay contiguous here (appended in the same order).
        for j in 1..<sub.count {
            let sp = sub.parent[j]
            guard let p = map[sp] else { continue }
            let k = append(name: sub.name(Int32(j)), parent: p, flags: sub.flags(Int32(j)), logical: sub.logical[j], allocated: sub.allocated[j], modified: sub.modified[j])
            if let pb = sub.privateBytes[Int32(j)] { privateBytes[k] = pb }
            map[Int32(j)] = k
        }
        // Child ranges: translate from `sub`.
        for (sj, k) in map where sub.childCount[Int(sj)] > 0 {
            if let first = map[sub.childStart[Int(sj)]] { setChildren(k, start: first, count: sub.childCount[Int(sj)]) }
        }
        if sub.childCount[0] == 0 { setChildren(node, start: 0, count: 0) }
        var f = flags(node)
        f.remove([.changed, .missing, .unreadable, .unscanned])
        f.formUnion(sub.flags(0).intersection([.unreadable]))
        setFlags(node, f)
        unreadable.removeAll { $0.path == path(node) || $0.path.hasPrefix(path(node) + "/") }
        unreadable += sub.unreadable
        totalUp()
    }

    /// Drops the space of nodes cut off by rescans (a new copy of the live part).
    public func compacted() -> SpaceTree {
        let out = SpaceTree()
        out.copyInfo(from: self)
        guard count > 0 else { return out }
        var map: [Int32: Int32] = [:]
        var queue: [Int32] = [0]
        map[0] = out.append(name: name(0), parent: -1, flags: flags(0), logical: logical[0], allocated: allocated[0], modified: modified[0])
        var qi = 0
        while qi < queue.count {
            let n = queue[qi]; qi += 1
            let kids = children(n)
            guard !kids.isEmpty, let np = map[n] else { continue }
            let start = Int32(out.count)
            for c in kids {
                let k = out.append(name: name(c), parent: np, flags: flags(c), logical: logical[Int(c)], allocated: allocated[Int(c)], modified: modified[Int(c)])
                if let pb = privateBytes[c] { out.privateBytes[k] = pb }
                map[c] = k
                queue.append(c)
            }
            out.setChildren(np, start: start, count: Int32(kids.count))
        }
        out.totalUp()
        return out
    }

    func copyInfo(from t: SpaceTree) {
        scannedAt = t.scannedAt; duration = t.duration; cancelled = t.cancelled; cloudBytes = t.cloudBytes; cloudFiles = t.cloudFiles
        unreadable = t.unreadable; filterName = t.filterName; comment = t.comment; volume = t.volume; freedSince = t.freedSince
        deletedCount = t.deletedCount; loadedFromFile = t.loadedFromFile
    }

    /// A new result holding only what the filter lets through (no rescan): folder sizes recalculated, empty folders
    /// dropped when asked. Folders always stay when something inside matches.
    public func filtered(_ keep: (Int32) -> Bool, hideEmptyFolders: Bool = true) -> SpaceTree {
        let out = SpaceTree()
        out.copyInfo(from: self)
        guard count > 0 else { return out }
        // Folders the filter leaves out take everything inside with them (parents come before their children).
        var dropped = [Bool](repeating: false, count: count)
        for j in 1..<max(1, count) where !isGone(Int32(j)) {
            let p = Int(parent[j])
            dropped[j] = (p >= 0 && dropped[p]) || (isFolder(Int32(j)) && !keep(Int32(j)))
        }
        // Which folders hold a kept file somewhere below.
        var keepNode = [Bool](repeating: false, count: count)
        var i = count - 1
        while i >= 0 {
            let n = Int32(i)
            if !isGone(n) && !dropped[i] {
                if isFolder(n) {
                    if !hideEmptyFolders { keepNode[i] = true }
                } else if keep(n) { keepNode[i] = true }
                if keepNode[i], parent[i] >= 0 { keepNode[Int(parent[i])] = true }
            }
            i -= 1
        }
        keepNode[0] = true
        var map: [Int32: Int32] = [0: out.append(name: name(0), parent: -1, flags: flags(0), modified: modified[0])]
        var queue: [Int32] = [0]
        var qi = 0
        while qi < queue.count {
            let n = queue[qi]; qi += 1
            let kids = children(n).filter { keepNode[Int($0)] }
            guard !kids.isEmpty, let np = map[n] else { continue }
            let start = Int32(out.count)
            for c in kids {
                let k = out.append(name: name(c), parent: np, flags: flags(c), logical: isFolder(c) ? 0 : logical[Int(c)],
                                   allocated: isFolder(c) ? 0 : allocated[Int(c)], modified: modified[Int(c)])
                if let pb = privateBytes[c] { out.privateBytes[k] = pb }
                map[c] = k
                queue.append(c)
            }
            out.setChildren(np, start: start, count: Int32(kids.count))
        }
        out.totalUp()
        return out
    }
}

/// A folder or file the scan or an action couldn't handle, with the reason.
public struct SpaceProblem: Codable, Equatable, Sendable {
    public var path: String
    public var reason: String
    public init(path: String, reason: String) { self.path = path; self.reason = reason }

    public static func reason(errno e: Int32) -> String {
        switch e {
        case EACCES, EPERM: return L("No permission to read it")
        case ENOENT: return L("It was removed during the scan")
        case ENOTDIR: return L("It is no longer a folder")
        case EIO: return L("The disk didn't answer (read error)")
        case ETIMEDOUT: return L("The disk took too long to answer")
        default: return String(cString: strerror(e))
        }
    }
}
