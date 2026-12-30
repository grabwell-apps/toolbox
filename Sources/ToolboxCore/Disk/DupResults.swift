import Foundation

/// What decides which copy of a group is kept (the others can be marked for removal).
public enum KeepCriterion: Codable, Equatable, Hashable, Sendable {
    case largest, smallest, newest, oldest, noCopyName, copyName, shallowest, deepest, shortestPath, longestPath
    case inFolder(String), notInFolder(String), kind(String), largestDimensions, highestBitrate, longestDuration

    public var title: String {
        switch self {
        case .largest: return L("Largest")
        case .smallest: return L("Smallest")
        case .newest: return L("Newest")
        case .oldest: return L("Oldest")
        case .noCopyName: return L("Name without “copy” or a trailing number")
        case .copyName: return L("Name with “copy” or a trailing number")
        case .shallowest: return L("Nearest the top (fewest folders above)")
        case .deepest: return L("Deepest in folders")
        case .shortestPath: return L("Shortest path")
        case .longestPath: return L("Longest path")
        case .inFolder(let f): return Lf(L("In folder %@"), f)
        case .notInFolder(let f): return Lf(L("Not in folder %@"), f)
        case .kind(let k): return Lf(L("Kind %@"), k)
        case .largestDimensions: return L("Largest picture")
        case .highestBitrate: return L("Highest bitrate")
        case .longestDuration: return L("Longest")
        }
    }

    /// Our default rule (stated in the window): a Reference folder always wins, then the largest, then a name
    /// without "copy" or a trailing number, then the one nearest the top.
    public static let defaults: [KeepCriterion] = [.largest, .noCopyName, .shallowest]
    public static var defaultRuleText: String {
        L("Kept copy: a file in a Reference folder; otherwise the largest; then a name without “copy” or a trailing number; then the one nearest the top of its folders.")
    }

    /// <0 when `a` should be kept over `b`, >0 for `b`, 0 = undecided.
    func compare(_ a: DupFile, _ b: DupFile) -> Int {
        func by<T: Comparable>(_ x: T, _ y: T, larger: Bool) -> Int { x == y ? 0 : ((x > y) == larger ? -1 : 1) }
        switch self {
        case .largest: return by(a.size, b.size, larger: true)
        case .smallest: return by(a.size, b.size, larger: false)
        case .newest: return by(a.modified, b.modified, larger: true)
        case .oldest: return by(a.modified, b.modified, larger: false)
        case .noCopyName, .copyName:
            let x = NameMatch.looksLikeCopy(a.name), y = NameMatch.looksLikeCopy(b.name)
            if x == y { return 0 }
            return (self == .noCopyName ? !x : x) ? -1 : 1
        case .shallowest: return by(a.depth, b.depth, larger: false)
        case .deepest: return by(a.depth, b.depth, larger: true)
        case .shortestPath: return by(a.path.count, b.path.count, larger: false)
        case .longestPath: return by(a.path.count, b.path.count, larger: true)
        case .inFolder(let f):
            let x = SpaceTargets.isInside(a.path, f), y = SpaceTargets.isInside(b.path, f)
            return x == y ? 0 : (x ? -1 : 1)
        case .notInFolder(let f):
            let x = SpaceTargets.isInside(a.path, f), y = SpaceTargets.isInside(b.path, f)
            return x == y ? 0 : (x ? 1 : -1)
        case .kind(let k):
            let x = a.ext == k, y = b.ext == k
            return x == y ? 0 : (x ? -1 : 1)
        case .largestDimensions: return by(a.width * a.height, b.width * b.height, larger: true)
        case .highestBitrate: return by(a.bitrate, b.bitrate, larger: true)
        case .longestDuration: return by(a.duration, b.duration, larger: true)
        }
    }
}

/// One group of copies.
public struct DupGroup: Codable, Equatable, Sendable {
    public var id: Int
    /// Indices into `DupResults.files`, the kept copy first.
    public var members: [Int]
    public var percent: [Int: Int]
    public var keep: Int { members[0] }
    public var dupes: ArraySlice<Int> { members.dropFirst() }
    public init(id: Int, members: [Int], percent: [Int: Int]) { self.id = id; self.members = members; self.percent = percent }
}

/// A duplicate scan's results and everything done to them.
public struct DupResults: Codable, Equatable, Sendable {
    public var files: [DupFile] = []
    public var groups: [DupGroup] = []
    public var marked: Set<Int> = []
    public var scanType: DupScanType = .contents
    public var mode: DupMode = .standard
    public var created = Date()
    /// Matches left out because they were already ignored or made only of reference files.
    public var discarded = 0
    /// Failed actions, per file (they stay listed and marked).
    public var problems: [Int: String] = [:]
    public var unreadable: [SpaceProblem] = []
    public var roots: [String] = []
    public var saved = true
    public init() {}

    // MARK: Building

    /// Groups from the matcher: pairs on the ignore list dropped, groups of only reference files dropped, the kept
    /// copy chosen by the rule.
    public static func make(files: [DupFile], raw: [DupMatcher.Raw], scanType: DupScanType, mode: DupMode, ignore: DupIgnoreList, rule: [KeepCriterion] = KeepCriterion.defaults) -> DupResults {
        var r = DupResults()
        r.files = files; r.scanType = scanType; r.mode = mode
        var id = 0
        for g in raw {
            var members = g.members
            // Drop members ignored against every other member.
            members = members.filter { m in members.contains { o in o != m && !ignore.contains(files[m].path, files[o].path) } }
            if members.count < 2 { r.discarded += g.members.count - 1; continue }
            if members.allSatisfy({ files[$0].isReference }) { r.discarded += members.count - 1; continue }
            id += 1
            var grp = DupGroup(id: id, members: members, percent: g.percent)
            grp.members = r.ordered(members, rule: rule)
            r.groups.append(grp)
        }
        r.saved = false
        return r
    }

    /// Members with the kept copy first: Reference-folder files win, then the criteria in order, then the path.
    func ordered(_ members: [Int], rule: [KeepCriterion]) -> [Int] {
        let keep = members.min { a, b in better(files[a], files[b], rule: rule) } ?? members[0]
        return [keep] + members.filter { $0 != keep }.sorted { files[$0].path.localizedStandardCompare(files[$1].path) == .orderedAscending }
    }

    func better(_ a: DupFile, _ b: DupFile, rule: [KeepCriterion]) -> Bool {
        if a.isReference != b.isReference { return a.isReference }
        for c in rule { let v = c.compare(a, b); if v != 0 { return v < 0 } }
        return a.path.localizedStandardCompare(b.path) == .orderedAscending
    }

    // MARK: Counting

    public var duplicateCount: Int { groups.reduce(0) { $0 + $1.members.count - 1 } }
    public var duplicateBytes: Int64 { groups.reduce(Int64(0)) { s, g in s + g.dupes.reduce(Int64(0)) { $0 + files[$1].allocated } } }
    public var markedBytes: Int64 { marked.reduce(Int64(0)) { $0 + files[$1].allocated } }

    public func group(of file: Int) -> Int? { groups.firstIndex { $0.members.contains(file) } }

    /// "N matches in M groups (X discarded)".
    public var statusLine: String {
        var s = Lf(L("%d duplicates in %d groups"), duplicateCount, groups.count)
        if discarded > 0 { s += " " + Lf(L("(%d discarded)"), discarded) }
        return s
    }

    // MARK: Showing

    public struct Row: Equatable, Sendable {
        public var file: Int
        public var group: Int
        public var isKept: Bool
    }

    /// Rows shown for a filter (whole path, wildcard or regular expression; an invalid expression is ignored) and the
    /// "duplicates only" switch. Groups without a match are hidden; members that don't match stay in their group
    /// as context (`matches` says which ones can be marked).
    public func rows(filter: String, regex: Bool, dupesOnly: Bool) -> (rows: [Row], matches: Set<Int>) {
        let test = DupResults.filterTest(filter, regex: regex)
        var out: [Row] = []
        var matches = Set<Int>()
        for (gi, g) in groups.enumerated() {
            let hits = g.members.filter { test(files[$0].path) }
            if hits.isEmpty { continue }
            matches.formUnion(hits)
            for m in g.members {
                let kept = m == g.keep
                if dupesOnly && kept { continue }
                out.append(Row(file: m, group: gi, isKept: kept))
            }
        }
        return (out, matches)
    }

    public static func filterTest(_ filter: String, regex: Bool) -> (String) -> Bool {
        let f = filter.trimmingCharacters(in: .whitespaces)
        if f.isEmpty { return { _ in true } }
        if regex {
            guard let r = try? NSRegularExpression(pattern: f, options: [.caseInsensitive]) else { return { _ in true } }
            return { s in r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
        }
        if f.contains("*") || f.contains("?") { return { Wildcard.match(f.hasPrefix("*") ? f : "*" + f + "*", $0, caseSensitive: false) } }
        return { $0.localizedCaseInsensitiveContains(f) }
    }

    // MARK: Marking (one concept: marked = will be removed)

    public enum MarkResult: Equatable, Sendable { case done, reference, lastCopy }

    /// Can this file be marked? Reference-folder files never; marking the last unmarked copy of a group needs a
    /// confirmation (`confirmLastCopy`).
    public func canMark(_ f: Int, confirmLastCopy: Bool = false) -> MarkResult {
        if files[f].isReference { return .reference }
        guard let gi = group(of: f) else { return .done }
        let unmarked = groups[gi].members.filter { !marked.contains($0) && $0 != f }
        if unmarked.isEmpty && !confirmLastCopy { return .lastCopy }
        return .done
    }

    @discardableResult
    public mutating func setMarked(_ f: Int, _ on: Bool, confirmLastCopy: Bool = false) -> MarkResult {
        if !on { marked.remove(f); return .done }
        let r = canMark(f, confirmLastCopy: confirmLastCopy)
        if r == .done { marked.insert(f) }
        return r
    }

    /// Mark All / None / Invert act only on visible duplicates (never kept copies or reference files).
    public mutating func markAll(visible: Set<Int>) { for g in groups { for m in g.dupes where visible.contains(m) && !files[m].isReference { marked.insert(m) } } }
    public mutating func markNone(visible: Set<Int>) { marked.subtract(visible) }
    public mutating func invert(visible: Set<Int>) {
        for g in groups { for m in g.dupes where visible.contains(m) && !files[m].isReference { if marked.contains(m) { marked.remove(m) } else { marked.insert(m) } } }
    }

    /// Space on selected rows: a mixed selection becomes all marked; an alike one toggles.
    public mutating func markSelected(_ ids: [Int]) {
        let markable = ids.filter { !files[$0].isReference && group(of: $0).map { groups[$0].keep != $0 } ?? false }
        guard !markable.isEmpty else { return }
        let allMarked = markable.allSatisfy { marked.contains($0) }
        let noneMarked = markable.allSatisfy { !marked.contains($0) }
        if allMarked { marked.subtract(markable) } else if noneMarked || !allMarked { marked.formUnion(markable) }
    }

    public enum GroupPick: String, Codable, CaseIterable, Sendable { case automatic, newest, oldest, largest, smallest, manual
        public var title: String {
            switch self {
            case .automatic: return L("All but the kept copy")
            case .newest: return L("All but the newest")
            case .oldest: return L("All but the oldest")
            case .largest: return L("All but the largest")
            case .smallest: return L("All but the smallest")
            case .manual: return L("None (pick by hand)")
            }
        }
    }

    /// Marks per group by a simple choice.
    public mutating func pick(_ p: GroupPick, groupIndex: Int? = nil) {
        let targets = groupIndex.map { [$0] } ?? Array(groups.indices)
        for gi in targets {
            let g = groups[gi]
            var keep = g.keep
            switch p {
            case .automatic: break
            case .newest: keep = g.members.max { files[$0].modified < files[$1].modified } ?? keep
            case .oldest: keep = g.members.min { files[$0].modified < files[$1].modified } ?? keep
            case .largest: keep = g.members.max { files[$0].size < files[$1].size } ?? keep
            case .smallest: keep = g.members.min { files[$0].size < files[$1].size } ?? keep
            case .manual: marked.subtract(g.members); continue
            }
            if let ref = g.members.first(where: { files[$0].isReference }) { keep = ref }
            for m in g.members { if m == keep || files[m].isReference { marked.remove(m) } else { marked.insert(m) } }
        }
    }

    // MARK: Kept copies

    /// Makes the first selected file of each group its kept copy (a Reference-folder kept copy stays); it loses its
    /// mark. Returns the new kept copies (the selection follows them).
    @discardableResult
    public mutating func makeKept(_ selected: [Int]) -> [Int] {
        var done = Set<Int>()
        var out: [Int] = []
        for f in selected {
            guard let gi = group(of: f), !done.contains(gi) else { continue }
            done.insert(gi)
            if files[groups[gi].keep].isReference && !files[f].isReference { out.append(groups[gi].keep); continue }
            groups[gi].members.removeAll { $0 == f }
            groups[gi].members.insert(f, at: 0)
            marked.remove(f)
            out.append(f)
        }
        return out
    }

    /// Chooses kept copies again by ordered criteria; returns how many groups changed.
    @discardableResult
    public mutating func reprioritize(_ rule: [KeepCriterion]) -> Int {
        var changed = 0
        for i in groups.indices {
            let old = groups[i].keep
            groups[i].members = ordered(groups[i].members, rule: rule)
            if groups[i].keep != old { changed += 1; marked.remove(groups[i].keep) }
        }
        return changed
    }

    // MARK: Smart selection

    public struct SmartRules: Codable, Equatable, Sendable {
        public var alwaysSelectIn: [String] = []
        public var neverSelectIn: [String] = []
        /// Leave hard-linked copies alone (removing them frees nothing).
        public var skipHardLinks = true
        public init() {}
    }

    /// Marks every duplicate the rules allow; returns how many were marked (0 → "nothing to select automatically").
    @discardableResult
    public mutating func smartSelect(_ rules: SmartRules) -> Int {
        var n = 0
        for g in groups {
            for m in g.members {
                let f = files[m]
                if f.isReference { continue }
                if rules.neverSelectIn.contains(where: { SpaceTargets.isInside(f.path, $0) }) { continue }
                if rules.skipHardLinks && f.links > 1 { continue }
                let forced = rules.alwaysSelectIn.contains { SpaceTargets.isInside(f.path, $0) }
                if m == g.keep && !forced { continue }
                // Never leave a group without one unmarked copy.
                let others = g.members.filter { $0 != m && !marked.contains($0) }
                if others.isEmpty { continue }
                if marked.insert(m).inserted { n += 1 }
            }
        }
        return n
    }

    // MARK: Actions and their outcome

    /// After trashing, moving or deleting: done files leave the results (groups with one file left disappear);
    /// failed ones stay listed and marked, with the reason.
    public mutating func applyOutcome(done: Set<Int>, failed: [Int: String]) {
        problems = failed
        marked.subtract(done)
        for i in groups.indices { groups[i].members.removeAll { done.contains($0) } }
        groups.removeAll { $0.members.count < 2 }
        saved = false
    }

    /// Removes files from the results only (the files are untouched).
    public mutating func removeFromResults(_ ids: Set<Int>) {
        marked.subtract(ids)
        for i in groups.indices { groups[i].members.removeAll { ids.contains($0) } }
        groups.removeAll { $0.members.count < 2 }
        saved = false
    }

    /// "Never match these again": each file is paired off with every other member of its group, then leaves the results.
    public mutating func ignore(_ ids: [Int], into list: inout DupIgnoreList) {
        for f in ids {
            guard let gi = group(of: f) else { continue }
            for o in groups[gi].members where o != f { list.add(files[f].path, files[o].path) }
        }
        removeFromResults(Set(ids))
    }

    /// Files that vanished since the scan leave the results.
    public mutating func dropVanished(exists: (String) -> Bool) -> Int {
        let gone = Set(files.indices.filter { i in groups.contains { $0.members.contains(i) } && !exists(files[i].path) })
        removeFromResults(gone)
        return gone.count
    }

    // MARK: Categories and the quick clean

    public enum Category: String, CaseIterable, Sendable {
        case folders, apps, archives, audio, movies, documents, photos, other, similar, lessPreferable
        public var title: String {
            switch self {
            case .folders: return L("Folders")
            case .apps: return L("Apps")
            case .archives: return L("Archives")
            case .audio: return L("Audio")
            case .movies: return L("Movies")
            case .documents: return L("Documents")
            case .photos: return L("Photos")
            case .other: return L("Other")
            case .similar: return L("Similar")
            case .lessPreferable: return L("Less preferable shots")
            }
        }
        public var help: String {
            switch self {
            case .similar: return L("Look alike or sound alike but aren't byte-for-byte copies: check before removing.")
            case .lessPreferable: return L("Blurry or noisy shots among similar photos.")
            case .folders: return L("Whole folders with identical contents.")
            default: return Lf(L("Identical %@."), title.lowercased())
            }
        }
    }

    public func category(of g: DupGroup) -> Category {
        if !scanType.isExact { return .similar }
        let f = files[g.keep]
        if f.tags["isFolder"] == "1" { return .folders }
        switch FileKind.of(name: f.name) {
        case .apps: return .apps
        case .archives, .diskImages: return .archives
        case .audio: return .audio
        case .videos: return .movies
        case .documents: return .documents
        case .pictures: return .photos
        default: return .other
        }
    }

    public func summary() -> [(Category, groups: Int, bytes: Int64)] {
        var map: [Category: (Int, Int64)] = [:]
        for g in groups {
            let c = category(of: g)
            let b = g.dupes.reduce(Int64(0)) { $0 + files[$1].allocated }
            map[c, default: (0, 0)].0 += 1; map[c, default: (0, 0)].1 += b
            let flawed = g.members.filter { files[$0].flaw != "" }
            if !flawed.isEmpty { map[.lessPreferable, default: (0, 0)].0 += 1; map[.lessPreferable, default: (0, 0)].1 += flawed.reduce(Int64(0)) { $0 + files[$1].allocated } }
        }
        return Category.allCases.compactMap { c in map[c].map { (c, $0.0, $0.1) } }
    }

    /// Duplicates that are certainly safe to remove: byte-for-byte copies, not in Reference folders, not hard-linked,
    /// with the kept copy staying.
    public func safeOnes() -> [Int] {
        guard scanType.isExact else { return [] }
        return groups.flatMap { g in g.dupes.filter { !files[$0].isReference && files[$0].links < 2 } }
    }

    // MARK: How copies differ

    /// Differences from the kept copy (shown as icons and highlighted cells).
    public func differences(_ f: Int) -> [String] {
        guard let gi = group(of: f), groups[gi].keep != f else { return [] }
        let k = files[groups[gi].keep], x = files[f]
        var out: [String] = []
        if k.allocated != x.allocated { out.append("size") }
        if k.ext != x.ext { out.append("extension") }
        if abs(k.modified.timeIntervalSince(x.modified)) >= 1 { out.append("modified") }
        if k.folder != x.folder { out.append("location") }
        if k.width != x.width || k.height != x.height { out.append("dimensions") }
        if k.bitrate != x.bitrate { out.append("bitrate") }
        for t in ["artist", "album"] where (k.tags[t] ?? "").lowercased() != (x.tags[t] ?? "").lowercased() { out.append(t) }
        return out
    }

    // MARK: Files

    public func encoded() -> Data { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; e.dateEncodingStrategy = .iso8601; return (try? e.encode(self)) ?? Data() }

    /// Loads saved results: files that vanished are left out; marks and kept copies come back.
    public static func load(_ data: Data, exists: (String) -> Bool) throws -> (DupResults, vanished: Int) {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        var r = try d.decode(DupResults.self, from: data)
        let n = r.dropVanished(exists: exists)
        r.saved = true
        return (r, n)
    }

    public enum Column: String, Codable, CaseIterable, Sendable {
        case name, folder, size, allocated, kind, modified, match, words, count, duration, bitrate, sampleRate, title, artist, album, genre, year, track, dimensions, taken
        public var title: String {
            switch self {
            case .name: return L("Name")
            case .folder: return L("Folder")
            case .size: return L("Size")
            case .allocated: return L("Space on disk")
            case .kind: return L("Kind")
            case .modified: return L("Modified")
            case .match: return L("Match %")
            case .words: return L("Words used")
            case .count: return L("Copies")
            case .duration: return L("Time")
            case .bitrate: return L("Bitrate")
            case .sampleRate: return L("Sample rate")
            case .title: return L("Title")
            case .artist: return L("Artist")
            case .album: return L("Album")
            case .genre: return L("Genre")
            case .year: return L("Year")
            case .track: return L("Track")
            case .dimensions: return L("Dimensions")
            case .taken: return L("Taken")
            }
        }
        public static func defaults(_ m: DupMode) -> [Column] {
            switch m {
            case .standard: return [.name, .folder, .size, .modified, .match]
            case .music: return [.name, .size, .duration, .bitrate, .artist, .title, .match]
            case .pictures: return [.name, .folder, .size, .dimensions, .taken, .match]
            }
        }
    }

    public func value(_ c: Column, file f: Int, delta: Bool = false, style: SizeStyle = .decimal) -> String {
        let x = files[f]
        let k: DupFile? = delta ? group(of: f).map { files[groups[$0].keep] } : nil
        let isKept = group(of: f).map { groups[$0].keep == f } ?? true
        func sz(_ v: Int64, _ kv: Int64?) -> String {
            if let kv, !isKept { let d = v - kv; return d == 0 ? "=" : (d > 0 ? "+" : "−") + SizeText.format(abs(d), style: style) }
            return SizeText.format(v, style: style)
        }
        switch c {
        case .name: return x.name
        case .folder: return x.folder
        case .size: return sz(x.size, k?.size)
        case .allocated: return sz(x.allocated, k?.allocated)
        case .kind: return x.tags["isFolder"] == "1" ? L("Folder") : (x.ext.isEmpty ? L("Document") : x.ext.uppercased())
        case .modified:
            if let k, !isKept { let d = x.modified.timeIntervalSince(k.modified); return abs(d) < 1 ? "=" : String(format: "%@%.0f d", d > 0 ? "+" : "−", abs(d) / 86400) }
            return x.modified.formatted(date: .abbreviated, time: .shortened)
        case .match: return group(of: f).flatMap { groups[$0].percent[f] }.map { "\($0)" } ?? ""
        case .words: return NameMatch.words(x.name).joined(separator: ", ")
        case .count: return group(of: f).map { "\(groups[$0].members.count)" } ?? ""
        case .duration: return x.duration > 0 ? String(format: "%d:%02d", Int(x.duration) / 60, Int(x.duration) % 60) : ""
        case .bitrate: return x.bitrate > 0 ? "\(x.bitrate / 1000) kbps" : ""
        case .sampleRate: return x.sampleRate > 0 ? "\(x.sampleRate) Hz" : ""
        case .title, .artist, .album, .genre, .year, .track: return x.tags[c.rawValue] ?? ""
        case .dimensions:
            if let k, !isKept, x.width > 0 { let d = x.width * x.height - k.width * k.height; return d == 0 ? "=" : "\(x.width) × \(x.height)" }
            return x.width > 0 ? "\(x.width) × \(x.height)" : ""
        case .taken: return x.taken.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
        }
    }

    /// CSV: a Group ID column, then the visible columns in the shown order.
    public func csv(columns: [Column], onlyMarked: Bool = false) -> String {
        var out = ([L("Group ID"), L("Kept")] + columns.map(\.title)).map { CSVText.field($0, ",") }.joined(separator: ",") + "\n"
        for g in groups {
            for m in g.members where !onlyMarked || marked.contains(m) {
                out += (["\(g.id)", m == g.keep ? "1" : "0"] + columns.map { CSVText.field(value($0, file: m), ",") }).joined(separator: ",") + "\n"
            }
        }
        return out
    }

    /// A self-contained HTML page: each group's kept copy first (not indented).
    public func html(columns: [Column], title: String) -> String {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
        var s = "<!doctype html><meta charset=\"utf-8\"><title>\(esc(title))</title><style>body{font:13px -apple-system,sans-serif;margin:24px}table{border-collapse:collapse;width:100%}td,th{padding:4px 8px;border-bottom:1px solid #ddd;text-align:left}tr.kept td{font-weight:600;background:#eef4ff}tr.dupe td:first-child{padding-left:28px}@media(prefers-color-scheme:dark){body{background:#1e1e1e;color:#ddd}tr.kept td{background:#243050}td,th{border-color:#444}}</style>"
        s += "<h1>\(esc(title))</h1><p>\(esc(statusLine))</p><table><tr>" + columns.map { "<th>\(esc($0.title))</th>" }.joined() + "</tr>"
        for g in groups {
            for m in g.members {
                s += "<tr class=\"\(m == g.keep ? "kept" : "dupe")\">" + columns.map { "<td>\(esc(value($0, file: m)))</td>" }.joined() + "</tr>"
            }
        }
        return s + "</table>"
    }
}

/// Pairs never matched again.
public struct DupIgnoreList: Codable, Equatable, Sendable {
    public var pairs: [[String]] = []
    public init() {}
    public func contains(_ a: String, _ b: String) -> Bool { pairs.contains { ($0[0] == a && $0[1] == b) || ($0[0] == b && $0[1] == a) } }
    public mutating func add(_ a: String, _ b: String) { if !contains(a, b) { pairs.append([a, b].sorted()) } }
    public mutating func remove(at offsets: IndexSet) { for i in offsets.reversed() where i < pairs.count { pairs.remove(at: i) } }
    public mutating func clear() { pairs = [] }
}

/// Watches the user's manual choices and offers a rule once a habit shows ("you seem to keep the newer ones").
public struct DupLearning: Codable, Equatable, Sendable {
    public struct Rule: Codable, Equatable, Sendable, Identifiable {
        public var id: String { criterion.title }
        public var criterion: KeepCriterion
        public var enabled = true
    }
    /// Counts of what the kept file had over the one given up.
    public var votes: [String: Int] = [:]
    public var rules: [Rule] = []
    public var declined: [String] = []
    public init() {}

    static let watched: [KeepCriterion] = [.newest, .oldest, .largest, .smallest, .shallowest, .noCopyName]

    /// The user kept `kept` over `given` by hand.
    public mutating func noteChoice(kept: DupFile, over given: DupFile) {
        for c in DupLearning.watched where c.compare(kept, given) < 0 { votes[c.title, default: 0] += 1 }
        for c in DupLearning.watched where c.compare(kept, given) > 0 { votes[c.title, default: 0] -= 1 }
    }

    /// A habit seen at least three times and never contradicted, not yet a rule or declined.
    public var suggestion: KeepCriterion? {
        DupLearning.watched.first { c in (votes[c.title] ?? 0) >= 3 && !rules.contains { $0.criterion == c } && !declined.contains(c.title) }
    }

    public static func question(_ c: KeepCriterion) -> String {
        switch c {
        case .newest: return L("You seem to keep the newer copies. Keep the newest copy by default in future scans?")
        case .oldest: return L("You seem to keep the older copies. Keep the oldest copy by default in future scans?")
        case .largest: return L("You seem to keep the larger copies. Keep the largest copy by default in future scans?")
        case .smallest: return L("You seem to keep the smaller copies. Keep the smallest copy by default in future scans?")
        case .shallowest: return L("You seem to keep the copy nearest the top of its folders. Do that by default in future scans?")
        default: return L("You seem to keep copies without “copy” in their names. Do that by default in future scans?")
        }
    }

    public mutating func accept(_ c: KeepCriterion) { rules.append(Rule(criterion: c)); votes[c.title] = 0 }
    public mutating func decline(_ c: KeepCriterion) { declined.append(c.title); votes[c.title] = 0 }

    /// The rule for new scans: learned rules first, then the defaults.
    public var keepRule: [KeepCriterion] {
        var out = rules.filter(\.enabled).map(\.criterion)
        for c in KeepCriterion.defaults where !out.contains(c) { out.append(c) }
        return out
    }
}
