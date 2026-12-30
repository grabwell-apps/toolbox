import CoreGraphics
import Foundation

// Round A additions to the disk tools: typed paths, navigation history, tree tooltips, moving between map tiles,
// the purgeable tile, scan times, quick duplicates in the tree, scan-time filters, duplicate search terms, the
// removal log for Put Back, other Trash bins and widgets inside apps.

/// A path typed into the start screen's box.
public enum SpaceTyped {
    /// `~` expanded, quotes and escaped spaces undone, file URLs accepted; nil unless it is an absolute path.
    public static func path(_ text: String, home: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count >= 2, (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) { s = String(s.dropFirst().dropLast()) }
        if s.hasPrefix("file://"), let u = URL(string: s) { s = u.path }
        s = s.replacingOccurrences(of: "\\ ", with: " ")
        if s == "~" { s = home } else if s.hasPrefix("~/") { s = home + String(s.dropFirst()) }
        guard s.hasPrefix("/") else { return nil }
        let std = (s as NSString).standardizingPath
        return std.isEmpty ? "/" : std
    }
}

/// Back and forward through the folders shown (like a browser).
public struct SpaceHistory: Equatable, Sendable {
    public private(set) var back: [Int32] = []
    public private(set) var forward: [Int32] = []
    public init() {}
    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }
    /// Called when the shown folder changes by any other way than back or forward.
    public mutating func visit(from old: Int32) {
        if back.last != old { back.append(old) }
        if back.count > 100 { back.removeFirst() }
        forward = []
    }
    public mutating func goBack(current: Int32) -> Int32? {
        guard let p = back.popLast() else { return nil }
        forward.append(current)
        return p
    }
    public mutating func goForward(current: Int32) -> Int32? {
        guard let n = forward.popLast() else { return nil }
        back.append(current)
        return n
    }
    public mutating func reset() { back = []; forward = [] }
}

/// Selecting the enclosing folder and coming back to the child it was reached from.
public struct SpaceParentTrail: Equatable, Sendable {
    public private(set) var children: [Int32] = []
    public init() {}
    public mutating func wentUp(from child: Int32) { children.append(child); if children.count > 64 { children.removeFirst() } }
    /// The child to reselect when `current` is still its parent, else nil (and the trail is dropped).
    public mutating func back(current: Int32, parentOf: (Int32) -> Int32) -> Int32? {
        guard let c = children.last else { return nil }
        if parentOf(c) == current { children.removeLast(); return c }
        children = []
        return nil
    }
    public mutating func reset() { children = [] }
}

/// The text of a tree row's tooltip, by the setting.
public enum SpaceTooltip {
    /// Names longer than this are probably cut off in the tree (it can't measure the drawn text).
    public static let cutOffLength = 34

    public static func text(_ t: SpaceTree, _ n: Int32, mode: SpaceSettings.Tooltips, measure: SizeMeasure, style: SizeStyle,
                            withTime: Bool = false) -> String? {
        let name = t.name(n).isEmpty ? t.path(n) : t.name(n)
        func sz(_ v: Int64) -> String { SizeText.format(v, style: style) }
        func day(_ s: Int32) -> String? { t.date(s).map { $0.formatted(date: .abbreviated, time: withTime ? .shortened : .omitted) } }
        switch mode {
        case .cutOff:
            return name.count > cutOffLength ? name : nil
        case .detailed:
            var lines = [t.path(n), Lf(L("%@ on disk · %@ in files"), sz(t.allocated[Int(n)]), sz(t.logical[Int(n)]))]
            if t.isFolder(n) {
                lines.append(Lf(L("%d files · %d folders"), Int(t.files[Int(n)]), Int(t.folders[Int(n)])))
                if let d = day(t.newest[Int(n)]) { lines.append(Lf(L("Newest inside: %@"), d)) }
            } else if let d = day(t.modified[Int(n)]) { lines.append(Lf(L("Modified: %@"), d)) }
            let flags = SpaceExport.flagText(t.flags(n))
            if !flags.isEmpty { lines.append(flags) }
            return lines.joined(separator: "\n")
        case .preview:
            guard t.isFolder(n) else { return text(t, n, mode: .detailed, measure: measure, style: style, withTime: withTime) }
            let total = max(1, t.value(n, measure))
            let kids = t.sortedChildren(n, by: measure)
            var lines = [name + " — " + sz(t.value(n, measure))]
            for k in kids.prefix(8) {
                let share = Double(t.value(k, measure)) * 100 / Double(total)
                lines.append(String(format: "%@  %@ (%.0f %%)", t.name(k), sz(t.value(k, measure)), share))
            }
            if kids.count > 8 { lines.append(Lf(L("…and %d more"), kids.count - 8)) }
            if kids.isEmpty { lines.append(L("Empty folder")) }
            return lines.joined(separator: "\n")
        }
    }
}

/// Moving between map tiles with the arrow keys.
public enum MapNeighbour {
    public enum Direction: Sendable { case left, right, up, down }

    /// The tile next to the selected one in a direction: among tiles at the same depth (falling back to any leaf),
    /// the nearest whose centre lies that way, preferring ones that overlap on the other axis.
    public static func next(from node: Int32, in tiles: [MapTile], direction d: Direction) -> Int32? {
        guard let me = tiles.first(where: { $0.node == node }) else { return tiles.first { !$0.isFrame }?.node }
        let r = me.rect
        let c = CGPoint(x: r.midX, y: r.midY)
        func candidates(_ list: [MapTile]) -> Int32? {
            var best: (Int32, CGFloat)?
            for t in list where t.node != node {
                let q = CGPoint(x: t.rect.midX, y: t.rect.midY)
                let ahead: CGFloat, side: CGFloat, overlaps: Bool
                switch d {
                case .left: ahead = c.x - q.x; side = abs(q.y - c.y); overlaps = t.rect.maxY > r.minY && t.rect.minY < r.maxY && t.rect.maxX <= r.minX + 0.5
                case .right: ahead = q.x - c.x; side = abs(q.y - c.y); overlaps = t.rect.maxY > r.minY && t.rect.minY < r.maxY && t.rect.minX >= r.maxX - 0.5
                case .up: ahead = c.y - q.y; side = abs(q.x - c.x); overlaps = t.rect.maxX > r.minX && t.rect.minX < r.maxX && t.rect.maxY <= r.minY + 0.5
                case .down: ahead = q.y - c.y; side = abs(q.x - c.x); overlaps = t.rect.maxX > r.minX && t.rect.minX < r.maxX && t.rect.minY >= r.maxY - 0.5
                }
                guard ahead > 0.5 else { continue }
                let score = ahead + side * 2 + (overlaps ? 0 : 10_000)
                if best == nil || score < best!.1 { best = (t.node, score) }
            }
            return best?.0
        }
        return candidates(tiles.filter { $0.depth == me.depth && $0.isFrame == me.isFrame }) ?? candidates(tiles.filter { !$0.isFrame })
    }
}

/// The free-space tile split into truly free and purgeable (what macOS can clear when space is needed).
public enum FreeTiles {
    public static func split(_ rect: CGRect, free: Int64, purgeable: Int64) -> (free: CGRect, purgeable: CGRect?) {
        let total = free + purgeable
        guard purgeable > 0, total > 0 else { return (rect, nil) }
        let share = CGFloat(Double(purgeable) / Double(total))
        if rect.height >= rect.width {
            let h = rect.height * share
            return (CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - h), CGRect(x: rect.minX, y: rect.maxY - h, width: rect.width, height: h))
        }
        let w = rect.width * share
        return (CGRect(x: rect.minX, y: rect.minY, width: rect.width - w, height: rect.height), CGRect(x: rect.maxX - w, y: rect.minY, width: w, height: rect.height))
    }
}

/// Scan times in words.
public enum ScanTimeText {
    public static func left(_ seconds: Double?) -> String? {
        guard let s = seconds, s.isFinite else { return nil }
        if s < 10 { return L("Almost done") }
        if s < 60 { return L("Less than a minute left") }
        let m = Int((s / 60).rounded())
        if m < 90 { return m == 1 ? L("About a minute left") : Lf(L("About %d minutes left"), m) }
        return Lf(L("About %.1f hours left"), s / 3600)
    }
    public static func duration(_ s: TimeInterval) -> String {
        if s < 60 { return Lf(L("%d s"), max(1, Int(s.rounded()))) }
        return Lf(L("%d min %02d s"), Int(s) / 60, Int(s) % 60)
    }
    public static func finished(_ s: TimeInterval, cancelled: Bool) -> String {
        cancelled ? Lf(L("Scan cancelled after %@."), duration(s)) : Lf(L("Scan complete in %@."), duration(s))
    }
}

/// What the scope bar says when the scanned place or the shown folder is gone.
public enum SpaceScope {
    public static func problem(roots: [String], shown: String?, exists: (String) -> Bool) -> String? {
        if let r = roots.first(where: { !exists($0) }) {
            return Lf(L("“%@” is no longer there (disk ejected or folder moved). The scan stays as it was; rescan when it is back."), (r as NSString).lastPathComponent.isEmpty ? r : (r as NSString).lastPathComponent)
        }
        if let s = shown, !s.isEmpty, !exists(s) {
            return Lf(L("The folder “%@” is missing: it was moved or deleted outside the app. Rescan recommended."), (s as NSString).lastPathComponent)
        }
        return nil
    }

    /// Help text for disk images (sparse images report capacity they don't use; deleting inside doesn't shrink them).
    public static let diskImageNote = L("This is a disk image. Its capacity is what the image may grow to, not what it takes on the disk holding it; a sparse image only takes what is written. Deleting files inside frees room inside the image but doesn't shrink the image file: compact it in Disk Utility (Images › Compact) or with hdiutil compact.")
}

/// Quick duplicates (same name and size, optionally date) of a scan, looked up per row.
public struct QuickDupIndex: Sendable {
    public private(set) var groupOf: [Int32: Int] = [:]
    public private(set) var groups: [[Int32]] = []
    public init() {}
    public init(_ tree: SpaceTree, root: Int32, mode: SpaceStats.QuickMode) {
        groups = SpaceStats.quickDuplicates(tree, root: root, mode: mode)
        for (i, g) in groups.enumerated() { for n in g { groupOf[n] = i } }
    }
    public func others(_ n: Int32) -> [Int32] { groupOf[n].map { groups[$0].filter { $0 != n } } ?? [] }
    public func copies(_ n: Int32) -> Int { groupOf[n].map { groups[$0].count } ?? 0 }
    /// Bytes the other copies take.
    public func wasted(_ tree: SpaceTree, _ n: Int32) -> Int64 { others(n).reduce(0) { $0 + tree.allocated[Int($1)] } }
    /// Files with copies and the folders holding them (for "duplicates only").
    public func keepSet(_ tree: SpaceTree) -> Set<Int32> {
        var out = Set<Int32>()
        for n in groupOf.keys { out.insert(n); for a in tree.ancestors(n) { out.insert(a) } }
        return out
    }
}

extension SpaceFilter {
    /// Folders a scan can skip outright: exclusions by folder name (equals or wildcard) and paths that start with a
    /// prefix. Other rules wait for filtering after the scan.
    public func scanSkips() -> (paths: [String], names: [String]) {
        var paths: [String] = [], names: [String] = []
        for r in rules where r.enabled && r.problem == nil && !r.include {
            switch (r.what, r.test) {
            case (.folderName, .equals), (.folderName, .wildcard): names.append(r.value)
            case (.path, .startsWith): paths.append((r.value as NSString).standardizingPath)
            case (.path, .equals): paths.append((r.value as NSString).standardizingPath)
            default: break
            }
        }
        return (paths, names)
    }
}

/// Extra properties a duplicate group must share (on top of the scan type) and how many copies it may have.
public enum DupKey: String, Codable, CaseIterable, Sendable {
    case name, ext, modified, size, folderName
    public var title: String {
        switch self {
        case .name: return L("Name")
        case .ext: return L("Extension")
        case .modified: return L("Date modified")
        case .size: return L("Size")
        case .folderName: return L("Folder name")
        }
    }
}

public enum DupRefine {
    /// Splits groups by the extra keys, then keeps groups with `minCopies…maxCopies` members (0 = no upper limit),
    /// and, when asked, only groups with a copy in a Reference folder.
    public static func apply(_ raw: [DupMatcher.Raw], files: [DupFile], keys: [DupKey], minCopies: Int, maxCopies: Int, requireReference: Bool) -> [DupMatcher.Raw] {
        var out: [DupMatcher.Raw] = []
        for g in raw {
            var parts: [String: [Int]] = [:]
            var order: [String] = []
            for m in g.members {
                let f = files[m]
                let k = keys.map { key -> String in
                    switch key {
                    case .name: return f.name.lowercased()
                    case .ext: return f.ext
                    case .modified: return String(Int(f.modified.timeIntervalSince1970))
                    case .size: return String(f.size)
                    case .folderName: return (f.folder as NSString).lastPathComponent.lowercased()
                    }
                }.joined(separator: "\u{1}")
                if parts[k] == nil { order.append(k) }
                parts[k, default: []].append(m)
            }
            for k in order {
                let members = parts[k]!
                guard members.count >= max(2, minCopies), maxCopies <= 0 || members.count <= maxCopies else { continue }
                if requireReference && !members.contains(where: { files[$0].isReference }) { continue }
                out.append(DupMatcher.Raw(members: members, percent: g.percent.filter { members.contains($0.key) }))
            }
        }
        return out
    }
}

/// Files removed by the duplicate finder, for the review list and Put Back.
public struct DupRemovalLog: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var original: String
        /// Where it went (the Trash or a chosen folder); empty when deleted outright.
        public var now: String
        public var size: Int64
        public var date: Date
        public var how: String
        /// On a network disk (removed outright there: no Trash to put it back from).
        public var network = false
        public var id: String { original + "|" + now }
        public init(original: String, now: String, size: Int64, date: Date = Date(), how: String, network: Bool = false) {
            self.original = original; self.now = now; self.size = size; self.date = date; self.how = how; self.network = network
        }
        /// Network files and deleted files can't come back.
        public var canPutBack: Bool { !now.isEmpty && !network }
    }
    public var entries: [Entry] = []
    public init() {}

    public var total: Int64 { entries.reduce(0) { $0 + $1.size } }
    public var summary: String { Lf(L("%@ in %d files removed."), SizeText.format(total), entries.count) }
    public mutating func add(_ e: Entry) { entries.append(e); if entries.count > 5000 { entries.removeFirst(entries.count - 5000) } }
    public mutating func remove(_ ids: Set<String>) { entries.removeAll { ids.contains($0.id) } }
}

/// The other Trash bins: one per mounted volume, for this user.
public enum TrashBins {
    public static func paths(volumes: [String], uid: UInt32, home: String) -> [String] {
        var out = [home + "/.Trash"]
        for v in volumes where v != "/" && !v.isEmpty { out.append(v + "/.Trashes/\(uid)") }
        return out
    }
}

/// Widgets live inside apps as extensions; they are listed under Widgets and go away with their app.
public enum WidgetFinder {
    public static let widgetPoint = "com.apple.widgetkit-extension"
    public static func isWidget(extensionInfo info: [String: Any]) -> Bool {
        (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String == widgetPoint
    }
    /// Widget extensions inside an app bundle.
    public static func widgets(inApp path: String, read: (String) -> [String: Any]?, list: (String) -> [String]) -> [(path: String, name: String)] {
        let plugins = path + "/Contents/PlugIns"
        return list(plugins).filter { $0.hasSuffix(".appex") }.compactMap { n in
            let p = plugins + "/" + n
            guard let info = read(p + "/Contents/Info.plist"), isWidget(extensionInfo: info) else { return nil }
            let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? (n as NSString).deletingPathExtension
            return (p, name)
        }
    }
}

/// Colour choices for the duplicate list.
public enum DupColour: String, Codable, CaseIterable, Sendable {
    case blue, green, orange, red, purple, grey
    public var title: String {
        switch self {
        case .blue: return L("Blue"); case .green: return L("Green"); case .orange: return L("Orange")
        case .red: return L("Red"); case .purple: return L("Purple"); case .grey: return L("Grey")
        }
    }
}

extension DupResults {
    public enum GroupSort: String, Codable, CaseIterable, Sendable {
        case size, name, count, marked
        public var title: String {
            switch self {
            case .size: return L("By Size"); case .name: return L("By Name"); case .count: return L("By Number of Copies"); case .marked: return L("By Marked Copies")
            }
        }
    }
    /// Groups in the chosen order (largest, most copies and most marked first; names A to Z).
    public mutating func sortGroups(_ by: GroupSort) {
        func name(_ g: DupGroup) -> String { files[g.keep].name }
        func bytes(_ g: DupGroup) -> Int64 { g.members.reduce(0) { $0 + files[$1].allocated } }
        func markedCount(_ g: DupGroup) -> Int { g.members.filter { marked.contains($0) }.count }
        groups.sort { a, b in
            switch by {
            case .size: return bytes(a) != bytes(b) ? bytes(a) > bytes(b) : a.id < b.id
            case .name: let c = name(a).localizedStandardCompare(name(b)); return c != .orderedSame ? c == .orderedAscending : a.id < b.id
            case .count: return a.members.count != b.members.count ? a.members.count > b.members.count : a.id < b.id
            case .marked: return markedCount(a) != markedCount(b) ? markedCount(a) > markedCount(b) : a.id < b.id
            }
        }
    }
}
