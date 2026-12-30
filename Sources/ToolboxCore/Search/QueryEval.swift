import Foundation
import UniformTypeIdentifiers

/// Run history of one file (raised when it is opened from the search window).
public struct RunRecord: Codable, Equatable, Sendable {
    public var count: Int
    public var last: Date
    public init(count: Int, last: Date) { self.count = count; self.last = last }
}

/// What a search needs besides the index and the typed text.
public struct SearchEnvironment {
    public var syntax = SyntaxOptions()
    public var now = Date()
    public var calendar = Calendar.current
    /// Full path → run history.
    public var runHistory: [String: RunRecord] = [:]
    /// Hidden from results (paths) and patterns (`*.tmp`); `omissionsOn` = the setting (a search can override).
    public var omittedPaths: Set<String> = []
    public var omittedPatterns: [String] = []
    public var omissionsOn = true
    /// Mounted volumes (name, mount path) for `vol:`.
    public var volumes: [(name: String, path: String)] = []
    /// Custom macros from filters and bookmarks (name → search).
    public var macros: [String: String] = [:]
    public var properties = PropertyReader()
    /// Runs a Spotlight query and returns full paths (injected; the app's runs MDQuery).
    public var spotlight: (String) -> [String] = { _ in [] }
    /// Only items in this folder (and its subfolders when `subfolders`).
    public var folder: (path: String, subfolders: Bool)?
    /// Search within these results only.
    public var within: Set<UInt32>?
    /// Reading files is allowed (off for file lists, whose originals may be offline).
    public var allowDisk = true
    public init() {}
}

/// One search over an index: compiled once, then run (cancellable, with progress for slow terms) or asked about
/// single entries (live updates).
public final class QueryRun {
    public let parsed: ParsedQuery
    let index: FileIndex
    var env: SearchEnvironment
    private var root: Node = .all
    private var compiled = false
    public private(set) var isSlow = false
    /// Regex capture groups of the first regex text term (shown as columns).
    public private(set) var captureRegex: NSRegularExpression?
    private var runCounts: [UInt32: RunRecord] = [:]
    private var omitted: Set<UInt32> = []
    private var folderIndex: UInt32?
    private var pathBuf: [UInt8] = []
    private var cachedParent: UInt32 = FileIndex.none
    private var cachedParentPath: [UInt8] = []
    private var cachedParentFolded: [UInt8] = []

    public init(_ parsed: ParsedQuery, index: FileIndex, env: SearchEnvironment) {
        self.parsed = parsed; self.index = index; self.env = env
    }

    indirect enum Node {
        case all, never
        case and([Node]), or([Node]), not(Node)
        case name(NameTest)
        case test(cost: Int, (UInt32) -> Bool)
        case set(Set<UInt32>)

        var cost: Int {
            switch self {
            case .all, .never: return 0
            case .set: return 1
            case .name(let n): return n.cost
            case .test(let c, _): return c
            case .not(let x): return x.cost
            case .and(let a), .or(let a): return a.reduce(0) { $0 + $1.cost }
            }
        }
    }

    // MARK: Compiling (inside the index's read lock)

    func compile() {
        guard !compiled else { return }
        compiled = true
        if !env.runHistory.isEmpty {
            for (p, r) in env.runHistory { if let i = index.find(p) { runCounts[i] = r } }
        }
        let omissionsOn = parsed.omissions ?? env.omissionsOn
        if omissionsOn { for p in env.omittedPaths { if let i = index.find(p) { omitted.insert(i) } } }
        if let f = env.folder { folderIndex = index.find(f.path) ?? FileIndex.none }
        root = node(parsed.root, depth: 0)
        if omissionsOn && !env.omittedPatterns.isEmpty {
            let pats = env.omittedPatterns
            root = .and([root, .not(.test(cost: 5) { [unowned self] i in IndexRules.matches(pats, name: self.index.name(i), path: pats.contains { $0.contains("/") } ? self.index.path(i) : "") })])
        }
    }

    private func node(_ q: QueryNode, depth: Int) -> Node {
        switch q {
        case .all: return .all
        case .and(let a):
            let kids = a.map { node($0, depth: depth) }.sorted { $0.cost < $1.cost }
            return .and(kids)
        case .or(let a): return .or(a.map { node($0, depth: depth) }.sorted { $0.cost < $1.cost })
        case .not(let x): return .not(node(x, depth: depth))
        case .text(let s, let o): return textNode(s, o)
        case .macro(let name, let o):
            guard depth < 8 else { return .never }
            let text = env.macros[name] ?? QueryParser.macros[name] ?? ""
            let sub = QueryParser.parse(text, options: o.match, syntax: env.syntax, macros: env.macros)
            return node(sub.root, depth: depth + 1)
        case .function(let name, let op, let value, let o): return functionNode(name, op, value, o)
        }
    }

    private func textNode(_ s: String, _ o: TermOptions) -> Node {
        let usePath = o.match.matchPath || (env.syntax.autoPath && s.contains("/"))
        if o.regex {
            guard let r = RegexText.compile(s, o) else { return .never }
            if captureRegex == nil && r.numberOfCaptureGroups > 0 { captureRegex = r }
            return .test(cost: 50) { [unowned self] i in
                let t = usePath ? self.index.path(i) : self.index.name(i)
                return r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
            }
        }
        let t = NameTest(s, o, path: usePath, wholeName: env.syntax.wildcardsWholeName)
        return .name(t)
    }

    func regexOptions(_ o: TermOptions) -> NSRegularExpression.Options {
        var r: NSRegularExpression.Options = []
        if !o.match.matchCase { r.insert(.caseInsensitive) }
        if o.dotAll { r.insert(.dotMatchesLineSeparators) }
        if o.multiLine { r.insert(.anchorsMatchLines) }
        return r
    }

    // MARK: Running

    /// Matching entries in index order; nil when cancelled.
    public func run(cancelled: () -> Bool = { false }, progress: (Int, Int) -> Void = { _, _ in }) -> [UInt32]? {
        index.read {
            compile()
            var out: [UInt32] = []
            let n = index.count
            let slow = root.cost >= 200
            isSlow = slow
            var candidates: [UInt32]?
            if let w = env.within { candidates = w.sorted() }
            if let f = folderIndex {
                guard f != FileIndex.none else { return [] }
                var list: [UInt32] = []
                if env.folder!.subfolders { index.descendants(f) { list.append($0); return true } } else { list = index.children(f) }
                list.sort()
                if let c = candidates { let s = Set(c); list = list.filter { s.contains($0) } }
                candidates = list
            }
            let total = candidates?.count ?? n
            var k = 0
            func consider(_ i: UInt32) -> Bool {
                k += 1
                if k & 1023 == 0 {
                    if cancelled() { return false }
                    if slow { progress(k, total) }
                } else if slow && k & 15 == 0 && cancelled() { return false }
                if !index.isLive(i) || omitted.contains(i) { return true }
                if index.flagSet(i).contains(.root) && parsed.root != .all { return true }
                if eval(root, i) { out.append(i) }
                return true
            }
            if let c = candidates {
                for i in c { if !consider(i) { return nil } }
            } else {
                var i: UInt32 = 0
                while Int(i) < n { if !consider(i) { return nil }; i += 1 }
            }
            return out
        }
    }

    /// Does one entry match? (Caller holds the read lock; used for live updates.)
    public func matches(_ i: UInt32) -> Bool {
        compile()
        guard Int(i) < index.count, index.isLive(i), !omitted.contains(i) else { return false }
        if index.flagSet(i).contains(.root) && parsed.root != .all { return false }
        if let f = folderIndex {
            if f == FileIndex.none { return false }
            if env.folder!.subfolders ? !index.isAncestor(f, of: i) : index.parentOf(i) != f { return false }
        }
        if let w = env.within, !w.contains(i) { return false }
        return eval(root, i)
    }

    func eval(_ n: Node, _ i: UInt32) -> Bool {
        switch n {
        case .all: return true
        case .never: return false
        case .and(let a): for x in a where !eval(x, i) { return false }; return true
        case .or(let a): for x in a where eval(x, i) { return true }; return false
        case .not(let x): return !eval(x, i)
        case .set(let s): return s.contains(i)
        case .test(_, let f): return f(i)
        case .name(let t): return evalName(t, i)
        }
    }

    // MARK: Names and paths (bytes, no strings on the fast path)

    private func evalName(_ t: NameTest, _ i: UInt32) -> Bool {
        if t.slow { return t.slowMatch(t.path ? index.path(i) : index.name(i)) }
        if !t.path {
            return index.withNames { names, folded in
                if t.fold {
                    if let fr = index.foldedRange(i) { return t.match(UnsafeBufferPointer(rebasing: folded[fr]), lower: false) }
                    return t.match(UnsafeBufferPointer(rebasing: names[index.nameRange(i)]), lower: true)
                }
                let r = index.nameRange(i)
                // Exact matching of a non-ASCII name: compare normalised strings.
                if index.foldedRange(i) != nil { return t.slowMatch(index.name(i)) }
                return t.match(UnsafeBufferPointer(rebasing: names[r]), lower: false)
            }
        }
        buildPath(i, folded: t.fold)
        return pathBuf.withUnsafeBufferPointer { t.match($0, lower: false) }
    }

    private func buildPath(_ i: UInt32, folded: Bool) {
        let p = index.parentOf(i)
        pathBuf.removeAll(keepingCapacity: true)
        if p == FileIndex.none {
            let s = index.name(i)
            pathBuf.append(contentsOf: folded ? Array(FileIndex.fold(s).utf8) : Array(s.utf8))
            return
        }
        if p != cachedParent {
            cachedParent = p
            let s = index.path(p)
            cachedParentPath = Array(s.utf8)
            cachedParentFolded = Array(FileIndex.fold(s).utf8)
        }
        pathBuf.append(contentsOf: folded ? cachedParentFolded : cachedParentPath)
        if pathBuf.last != UInt8(ascii: "/") { pathBuf.append(UInt8(ascii: "/")) }
        if folded {
            if let f = index.foldedBytes(i) { pathBuf.append(contentsOf: f) }
            else { for b in index.nameBytes(i) { pathBuf.append(b >= 65 && b <= 90 ? b | 0x20 : b) } }
        } else {
            pathBuf.append(contentsOf: index.nameBytes(i))
        }
    }

    // MARK: Functions

    private func functionNode(_ name: String, _ op: CompareOp, _ value: String, _ o: TermOptions) -> Node {
        guard let fn = SearchFunctions.function(name) else { return .never }
        let idx = index
        let metric = env.syntax.metricUnits
        // `stem:=$ext:` compares two properties of the same item; `dm:>$dc:` orders them; `name:$parentname:*`
        // puts one property's value inside a pattern for another (`nosubst` turns all of this off).
        if !parsed.noSubstitution, let sub = Substitution.parse(value) {
            if let other = sub.whole {
                let numeric = [.size, .number, .duration].contains(fn.type) && [.size, .number, .duration].contains(other.type)
                let dated = fn.type == .date && other.type == .date
                return .test(cost: max(fn.cost, other.cost)) { [unowned self] i in
                    if numeric {
                        guard let a = self.number(fn.canonical, i, fromDisk: o.fromDisk), let b = self.number(other.canonical, i, fromDisk: o.fromDisk) else { return false }
                        return Substitution.compare(a, b, op)
                    }
                    if dated {
                        guard let a = self.date(fn.canonical, i, fromDisk: o.fromDisk), let b = self.date(other.canonical, i, fromDisk: o.fromDisk) else { return false }
                        return Substitution.compare(a.timeIntervalSinceReferenceDate, b.timeIntervalSinceReferenceDate, op)
                    }
                    guard let a = self.substText(fn.canonical, i), let b = self.substText(other.canonical, i) else { return false }
                    let x = o.match.matchCase ? a : FileIndex.fold(a), y = o.match.matchCase ? b : FileIndex.fold(b)
                    switch op {
                    case .lt: return x < y
                    case .gt: return x > y
                    case .le: return x <= y
                    case .ge: return x >= y
                    case .ne: return x != y
                    default: return x == y
                    }
                }
            }
            let negate = op == .ne
            return .test(cost: max(fn.cost, 20)) { [unowned self] i in
                guard let built = sub.fill({ self.substText($0, i) }), let s = self.substText(fn.canonical, i) else { return negate }
                return TextTest(built, op: op, options: o, wholeByDefault: true).matches(s) != negate
            }
        }
        if o.convert != .none, fn.source != .spotlight, let n = convertedNode(fn, op, value, o) { return n }
        switch fn.source {
        case .spotlight:
            let paths = env.spotlight(value)
            var s = Set<UInt32>()
            for p in paths.prefix(200_000) { if let i = idx.find(p) { s.insert(i) } }
            return .set(s)
        case .index, .disk:
            break
        }
        switch fn.type {
        case .flag:
            let want = !(["no", "false", "0", "off"].contains(value.lowercased()))
            return .test(cost: fn.cost) { [unowned self] i in (self.flag(fn.canonical, i) ?? false) == want }
        case .size, .number, .duration:
            if fn.canonical.hasPrefix("dm") && fn.canonical.count > 2, let t = datePartTest(fn.canonical, op, value) { return t }
            guard let test = NumberTest.parse(op, value, type: fn.type, metric: metric) else {
                parsedWarning(Lf(L("“%@” isn't a value %@ understands."), value, fn.canonical + ":"))
                return .never
            }
            return .test(cost: fn.cost) { [unowned self] i in
                guard let v = self.number(fn.canonical, i, fromDisk: o.fromDisk) else { return false }
                return test.matches(v)
            }
        case .date:
            guard let test = DateTest.parse(op, value, now: env.now, calendar: env.calendar) else {
                parsedWarning(Lf(L("“%@” isn't a date %@ understands."), value, fn.canonical + ":"))
                return .never
            }
            return .test(cost: fn.cost) { [unowned self] i in test.matches(self.date(fn.canonical, i, fromDisk: o.fromDisk)) }
        case .extList:
            let wanted = Set(value.split(separator: ";", omittingEmptySubsequences: false).map { FileIndex.fold(String($0)).trimmingCharacters(in: .init(charactersIn: ".")) })
            let wild = wanted.contains { $0.contains("*") || $0.contains("?") }
            return .test(cost: 3) { i in
                if idx.isFolder(i) && !idx.flagSet(i).contains(.package) { return false }
                let e = QueryRun.ext(idx.name(i))
                if wild { return wanted.contains { Wildcard.match($0, e, caseSensitive: false) } }
                return op == .ne ? !wanted.contains(FileIndex.fold(e)) : wanted.contains(FileIndex.fold(e))
            }
        case .text:
            return textFunction(fn, op, value, o)
        }
    }

    /// `tostring:size:*00`, `tonumber:version:>2`, `tointeger:aspectratio:1`, `hextonumber:stem:>0x100`.
    private func convertedNode(_ fn: SearchFunctions.Function, _ op: CompareOp, _ value: String, _ o: TermOptions) -> Node? {
        let numeric = [.size, .number, .duration].contains(fn.type)
        if o.convert == .string {
            let test = TextTest(value, op: op, options: o, wholeByDefault: op == .eq)
            let negate = op == .ne
            return .test(cost: max(fn.cost, 4)) { [unowned self] i in
                let text: String?
                if numeric { text = self.number(fn.canonical, i, fromDisk: o.fromDisk).map { PropertyValue.number($0).text ?? "" } }
                else { text = self.substText(fn.canonical, i) }
                guard let text else { return negate }
                return test.matches(text) != negate
            }
        }
        guard fn.type != .date, fn.type != .flag, fn.type != .extList else { return nil }
        guard let test = NumberTest.parse(op, ValueConvert.wanted(value, o.convert), type: .number, metric: env.syntax.metricUnits) else {
            parsedWarning(Lf(L("“%@” isn't a value %@ understands."), value, fn.canonical + ":"))
            return .never
        }
        return .test(cost: max(fn.cost, 4)) { [unowned self] i in
            var v: Double?
            if numeric, o.convert != .hexNumber { v = self.number(fn.canonical, i, fromDisk: o.fromDisk).map { o.convert == .integer ? $0.rounded(.towardZero) : $0 } }
            else if let t = numeric ? self.number(fn.canonical, i).map({ String(Int64($0)) }) : self.substText(fn.canonical, i) { v = ValueConvert.number(t, o.convert) }
            guard let v else { return false }
            return test.matches(v)
        }
    }

    private func parsedWarning(_ s: String) { warnings.append(s) }
    public private(set) var warnings: [String] = []

    private func datePartTest(_ name: String, _ op: CompareOp, _ value: String) -> Node? {
        let comp: Calendar.Component
        switch name {
        case "dmyear": comp = .year
        case "dmmonth": comp = .month
        case "dmday": comp = .day
        case "dmweekday": comp = .weekday
        case "dmhour": comp = .hour
        default: return nil
        }
        var v = value
        let days = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        if comp == .weekday, let k = days.firstIndex(where: { value.lowercased().hasPrefix($0) }) { v = String(k + 1) }
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        if comp == .month, let k = months.firstIndex(where: { value.lowercased().hasPrefix($0) }) { v = String(k + 1) }
        guard let test = NumberTest.parse(op, v, type: .number, metric: true) else { return nil }
        let cal = env.calendar
        return .test(cost: 4) { [unowned self] i in
            guard let d = FileIndex.date(self.index.modifiedOf(i)) else { return false }
            return test.matches(Double(cal.component(comp, from: d)))
        }
    }

    private func textFunction(_ fn: SearchFunctions.Function, _ op: CompareOp, _ value: String, _ o: TermOptions) -> Node {
        let idx = index
        let name = fn.canonical
        switch name {
        case "parent", "ancestor":
            let target = (value as NSString).expandingTildeInPath
            let clean = target.count > 1 && target.hasSuffix("/") ? String(target.dropLast()) : target
            return .test(cost: 10) { [unowned self] i in
                guard let f = self.folderCache(clean) else { return false }
                return name == "parent" ? idx.parentOf(i) == f : idx.isAncestor(f, of: i)
            }
        case "vol":
            let want = FileIndex.fold(value)
            let vols = env.volumes
            return .test(cost: 8) { i in
                let p = idx.path(i)
                // The deepest mount path holding the item.
                guard let v = vols.filter({ p == $0.path || p.hasPrefix($0.path == "/" ? "/" : $0.path + "/") }).max(by: { $0.path.count < $1.path.count }) else { return false }
                return FileIndex.fold(v.name) == want || FileIndex.fold(v.path) == want || FileIndex.fold(v.name).hasPrefix(want)
            }
        case "child", "childfile", "childfolder", "sibling", "siblingfile", "siblingfolder":
            let test = TextTest(value, op: op, options: o, wholeByDefault: false)
            return .test(cost: fn.cost) { i in
                let isSibling = name.hasPrefix("sibling")
                guard isSibling || idx.isFolder(i) else { return false }
                let folder = isSibling ? idx.parentOf(i) : i
                guard folder != FileIndex.none else { return false }
                for c in idx.children(folder) where c != i {
                    if name.hasSuffix("file") && idx.isFolder(c) { continue }
                    if name.hasSuffix("folder") && !idx.isFolder(c) { continue }
                    if test.matches(idx.name(c)) { return true }
                }
                return false
            }
        case "descendant":
            let test = TextTest(value, op: op, options: o)
            return .test(cost: fn.cost) { i in
                guard idx.isFolder(i) else { return false }
                var found = false
                idx.descendants(i) { c in if test.matches(idx.name(c)) { found = true; return false }; return true }
                return found
            }
        case "filelist":
            let test = TextTest(value, op: op, options: o)
            return .test(cost: 6) { i in
                guard let r = idx.root(of: i), r.kind == .fileList else { return false }
                return value.isEmpty || test.matches(r.label) || test.matches(r.display)
            }
        case "soundex":
            let want = SoundsLike.soundex(value)
            return .test(cost: 30) { i in
                let stem = (idx.name(i) as NSString).deletingPathExtension
                return SoundsLike.soundex(stem) == want || stem.split(whereSeparator: { !$0.isLetter }).contains { SoundsLike.soundex(String($0)) == want }
            }
        case "pinyin":
            let want = FileIndex.fold(value).replacingOccurrences(of: " ", with: "")
            return .test(cost: 40) { i in
                let n = idx.name(i)
                guard n.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) else { return false }
                let (full, initials) = SoundsLike.pinyin(n)
                return full.contains(want) || initials.contains(want)
            }
        case "spotlight": return .never
        default:
            let test = TextTest(value, op: op, options: o)
            let negate = op == .ne
            if name == "ancestorname" {
                return .test(cost: 12) { i in
                    var p = idx.parentOf(i)
                    while p != FileIndex.none { if test.matches(idx.name(p)) { return !negate }; p = idx.parentOf(p) }
                    return negate
                }
            }
            return .test(cost: fn.cost) { [unowned self] i in
                guard let s = self.propertyText(name, i) else { return negate }
                return test.matches(s) != negate
            }
        }
    }

    private var folderLookups: [String: UInt32?] = [:]
    private func folderCache(_ p: String) -> UInt32? {
        if let v = folderLookups[p] { return v }
        let f = index.find(p)
        folderLookups[p] = f
        return f
    }

    // MARK: Property values

    static func ext(_ name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...])
    }

    func flag(_ name: String, _ i: UInt32) -> Bool? {
        let f = index.flagSet(i)
        switch name {
        case "file": return !f.contains(.folder) || f.contains(.package)
        case "folder": return f.contains(.folder) && !f.contains(.package)
        case "hidden": return f.contains(.hidden)
        case "locked": return f.contains(.locked)
        case "symlink": return f.contains(.symlink)
        case "package": return f.contains(.package)
        case "toplevel": return index.parentOf(i) != FileIndex.none && index.flagSet(index.parentOf(i)).contains(.root)
        case "empty": return f.contains(.folder) && !f.contains(.unread) && index.childCount(i) == (0, 0)
        default:
            guard env.allowDisk else { return nil }
            return env.properties.value(name, path: index.path(i), isFolder: f.contains(.folder))?.flag
        }
    }

    func number(_ name: String, _ i: UInt32, fromDisk: Bool = false) -> Double? {
        switch name {
        case "size":
            if fromDisk && env.allowDisk, let e = DirectoryReader.entry(index.path(i)), !e.isFolder { return Double(e.size) }
            return Double(index.sizeOf(i))
        case "runcount": return Double(runCounts[i]?.count ?? 0)
        case "len": return Double(index.name(i).count)
        case "pathlen": return Double(index.path(i).count)
        case "depth": return Double(index.depth(i))
        case "childcount": let c = index.childCount(i); return index.isFolder(i) ? Double(c.files + c.folders) : nil
        case "childfilecount": return index.isFolder(i) ? Double(index.childCount(i).files) : nil
        case "childfoldercount": return index.isFolder(i) ? Double(index.childCount(i).folders) : nil
        case "descendantcount", "descendantfile", "descendantfolder":
            guard index.isFolder(i) else { return nil }
            var n = 0
            index.descendants(i) { c in
                if name == "descendantcount" || (name == "descendantfile") != index.isFolder(c) { n += 1 }
                return true
            }
            return Double(n)
        default:
            guard env.allowDisk else { return nil }
            return env.properties.value(name, path: index.path(i), isFolder: index.isFolder(i))?.number
        }
    }

    func date(_ name: String, _ i: UInt32, fromDisk: Bool = false) -> Date? {
        if fromDisk && env.allowDisk, ["dm", "dc", "da"].contains(name), let e = DirectoryReader.entry(index.path(i)) {
            return FileIndex.date(name == "dm" ? e.modified : name == "dc" ? e.created : e.accessed)
        }
        switch name {
        case "dm": return FileIndex.date(index.modifiedOf(i))
        case "dc": return FileIndex.date(index.createdOf(i))
        case "da":
            if index.keepsAccessed { return FileIndex.date(index.accessedOf(i)) }
            guard env.allowDisk, let e = DirectoryReader.entry(index.path(i)) else { return nil }
            return FileIndex.date(e.accessed)
        case "rc": return FileIndex.date(index.changedOf(i))
        case "dr": return runCounts[i]?.last
        default:
            guard env.allowDisk else { return nil }
            return env.properties.value(name, path: index.path(i), isFolder: index.isFolder(i))?.date
        }
    }

    /// A property's value as text for substitution: text properties as they are, dates as year-month-day,
    /// numbers as whole numbers.
    func substText(_ name: String, _ i: UInt32) -> String? {
        if let fn = SearchFunctions.function(name) {
            if fn.type == .date { return date(fn.canonical, i).map { Substitution.day.string(from: $0) } }
            if [.size, .number, .duration].contains(fn.type), !["size", "len", "pathlen", "depth", "runcount"].contains(fn.canonical) {
                return number(fn.canonical, i).map { String(Int64($0)) }
            }
            return propertyText(fn.canonical, i)
        }
        return propertyText(name, i)
    }

    func propertyText(_ name: String, _ i: UInt32) -> String? {
        switch name {
        case "name": return index.name(i)
        case "stem": let n = index.name(i); return index.isFolder(i) && !index.flagSet(i).contains(.package) ? n : (n as NSString).deletingPathExtension
        case "ext": return QueryRun.ext(index.name(i))
        case "fullpath": return index.path(i)
        case "parentname": let p = index.parentOf(i); return p == FileIndex.none ? nil : index.name(p)
        case "type": return ResultColumns.typeDescription(index.name(i), isFolder: index.isFolder(i) && !index.flagSet(i).contains(.package))
        case "kind": return ResultColumns.kind(index.name(i), isFolder: index.isFolder(i) && !index.flagSet(i).contains(.package))
        case "size", "runcount", "len", "pathlen", "depth": return number(name, i).map { String(Int64($0)) }
        default:
            guard env.allowDisk else { return nil }
            return env.properties.value(name, path: index.path(i), isFolder: index.isFolder(i))?.text
        }
    }
}

// MARK: - Name tests

struct NameTest {
    var needle: [UInt8] = []
    var pattern: [UInt8]?
    var noExtension = false
    var fold: Bool
    var path: Bool
    var whole: Bool
    var prefix: Bool
    var suffix: Bool
    var startWith: Bool
    var endWith: Bool
    var slow: Bool
    let text: String
    let options: TermOptions
    let wholeName: Bool

    init(_ s: String, _ o: TermOptions, path: Bool, wholeName: Bool) {
        text = s; options = o; self.path = path; self.wholeName = wholeName
        let m = o.match
        fold = !m.matchCase && !m.matchDiacritics
        whole = m.wholeWord; prefix = m.prefix; suffix = m.suffix; startWith = o.startWith; endWith = o.endWith
        // Case-only or accents-only matching, punctuation and spaces: compare strings (slower).
        slow = (m.matchCase != m.matchDiacritics) || m.ignorePunctuation || m.ignoreWhitespace
        var t = s
        if o.wildcards && (t.contains("*") || t.contains("?")) {
            if t.hasSuffix(".") && !t.hasSuffix("..") && !path { noExtension = true; t.removeLast() }
            var p = t
            if !wholeName && !startWith && !endWith { p = "*" + p + "*" }
            else if !wholeName && startWith && !endWith { p = p + "*" }
            else if !wholeName && endWith && !startWith { p = "*" + p }
            pattern = Array((fold ? FileIndex.fold(p) : p).utf8)
        }
        needle = Array((fold ? FileIndex.fold(t) : t).utf8)
    }

    var cost: Int { slow ? 40 : (path ? 15 : 1) }

    func match(_ hay: UnsafeBufferPointer<UInt8>, lower: Bool) -> Bool {
        if noExtension && hay.contains(UInt8(ascii: ".")) { return false }
        if let p = pattern { return NameTest.wild(p, 0, hay, 0, lower: lower) }
        let n = needle.count
        if n == 0 { return true }
        if hay.count < n { return false }
        if startWith && endWith && hay.count != n { return false }
        let first = needle[0]
        var i = startWith ? 0 : (endWith ? hay.count - n : 0)
        let last = startWith ? 0 : hay.count - n
        while i <= last {
            var b = hay[i]
            if lower && b >= 65 && b <= 90 { b |= 0x20 }
            if b == first {
                var ok = true
                var k = 1
                while k < n {
                    var c = hay[i + k]
                    if lower && c >= 65 && c <= 90 { c |= 0x20 }
                    if c != needle[k] { ok = false; break }
                    k += 1
                }
                if ok && boundaries(hay, i, i + n) { return true }
            }
            i += 1
        }
        return false
    }

    @inline(__always) static func isWordByte(_ b: UInt8) -> Bool {
        (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b >= 0x80
    }

    func boundaries(_ h: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> Bool {
        let startOK = s == 0 || !NameTest.isWordByte(h[s - 1])
        let endOK = e == h.count || !NameTest.isWordByte(h[e])
        if whole && !(startOK && endOK) { return false }
        if prefix && !startOK { return false }
        if suffix && !endOK { return false }
        return true
    }

    /// `*` within a folder name, `**` across folders, `?` one character (one UTF-8 sequence).
    static func wild(_ p: [UInt8], _ pi0: Int, _ t: UnsafeBufferPointer<UInt8>, _ ti0: Int, lower: Bool) -> Bool {
        var pi = pi0, ti = ti0
        var starP = -1, starT = -1, deep = false
        @inline(__always) func at(_ k: Int) -> UInt8 { let b = t[k]; return lower && b >= 65 && b <= 90 ? b | 0x20 : b }
        @inline(__always) func scalarLen(_ k: Int) -> Int {
            let b = t[k]
            if b < 0x80 { return 1 }
            var n = 1
            while k + n < t.count && t[k + n] & 0xC0 == 0x80 { n += 1 }
            return n
        }
        while ti < t.count {
            if pi < p.count && p[pi] == UInt8(ascii: "*") {
                deep = pi + 1 < p.count && p[pi + 1] == UInt8(ascii: "*")
                pi += deep ? 2 : 1
                starP = pi; starT = ti
                continue
            }
            if pi < p.count {
                if p[pi] == UInt8(ascii: "?") && t[ti] != UInt8(ascii: "/") { ti += scalarLen(ti); pi += 1; continue }
                if p[pi] == at(ti) { pi += 1; ti += 1; continue }
            }
            if starP >= 0 && (deep || t[starT] != UInt8(ascii: "/")) {
                starT += scalarLen(starT); ti = starT; pi = starP
                continue
            }
            return false
        }
        while pi < p.count && p[pi] == UInt8(ascii: "*") { pi += 1 }
        return pi == p.count
    }

    /// String comparison for the option mixes bytes can't do.
    func slowMatch(_ s: String) -> Bool {
        let m = options.match
        func prep(_ x: String) -> String {
            var v = x.precomposedStringWithCanonicalMapping
            if !m.matchCase { v = v.lowercased() }
            if !m.matchDiacritics { v = v.folding(options: [.diacriticInsensitive], locale: nil) }
            if m.ignorePunctuation { v = String(v.unicodeScalars.filter { !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.symbols.contains($0) }.map(Character.init)) }
            if m.ignoreWhitespace { v = String(v.unicodeScalars.filter { !CharacterSet.whitespaces.contains($0) }.map(Character.init)) }
            return v
        }
        let hay = prep(s)
        if pattern != nil {
            var p = prep(text)
            if noExtension { if hay.contains(".") { return false }; if p.hasSuffix(".") { p.removeLast() } }
            if !wholeName { p = "*" + p + "*" }
            return Wildcard.match(p, hay, caseSensitive: true)
        }
        let nd = prep(text)
        if nd.isEmpty { return true }
        var searchRange = hay.startIndex..<hay.endIndex
        while let r = hay.range(of: nd, range: searchRange) {
            let startOK = r.lowerBound == hay.startIndex || !(hay[hay.index(before: r.lowerBound)].isLetter || hay[hay.index(before: r.lowerBound)].isNumber)
            let endOK = r.upperBound == hay.endIndex || !(hay[r.upperBound].isLetter || hay[r.upperBound].isNumber)
            var ok = true
            if (whole && !(startOK && endOK)) || (prefix && !startOK) || (suffix && !endOK) { ok = false }
            if startWith && r.lowerBound != hay.startIndex { ok = false }
            if endWith && r.upperBound != hay.endIndex { ok = false }
            if ok { return true }
            searchRange = hay.index(after: r.lowerBound)..<hay.endIndex
        }
        return false
    }
}

// MARK: - Sorting and columns

/// A column of the results list (indexed ones sort at once; properties read from files show "Sorting…").
public struct ResultColumns {
    public static let indexed: [String] = ["name", "path", "size", "ext", "type", "dm", "dc", "da", "rc", "runcount", "dr", "attributes", "fullpath"]
    public static let defaults = ["name", "path", "size", "dm"]

    public static func title(_ id: String) -> String {
        switch id {
        case "name": return L("Name")
        case "path": return L("Path")
        case "fullpath": return L("Full Path")
        case "size": return L("Size")
        case "ext": return L("Extension")
        case "type": return L("Type")
        case "dm": return L("Date Modified")
        case "dc": return L("Date Created")
        case "da": return L("Date Accessed")
        case "rc": return L("Date Changed (seen)")
        case "runcount": return L("Run Count")
        case "dr": return L("Date Run")
        case "attributes": return L("Attributes")
        default:
            if id.hasPrefix("regex"), let n = Int(id.dropFirst(5)) { return Lf(L("Regex %d"), n) }
            return id.prefix(1).uppercased() + id.dropFirst()
        }
    }

    public static func isIndexed(_ id: String) -> Bool { indexed.contains(id) || id.hasPrefix("regex") }
    public static func isNumeric(_ id: String) -> Bool {
        ["size", "runcount"].contains(id) || [.size, .number, .duration].contains(SearchFunctions.function(id)?.type)
    }
    public static func isDate(_ id: String) -> Bool { ["dm", "dc", "da", "rc", "dr"].contains(id) || SearchFunctions.function(id)?.type == .date }

    private static var typeCache: [String: String] = [:]
    private static let typeLock = NSLock()

    public static func typeDescription(_ name: String, isFolder: Bool) -> String {
        if isFolder { return L("Folder") }
        let e = QueryRun.ext(name).lowercased()
        typeLock.lock(); defer { typeLock.unlock() }
        if let t = typeCache[e] { return t }
        let d = e.isEmpty ? L("Document") : (UTType(filenameExtension: e)?.localizedDescription ?? Lf(L("%@ file"), e.uppercased()))
        typeCache[e] = d
        return d
    }

    /// audio, image, video, document, archive, app, code, text, folder, other.
    public static func kind(_ name: String, isFolder: Bool) -> String {
        if isFolder { return "folder" }
        let e = QueryRun.ext(name).lowercased()
        guard !e.isEmpty, let t = UTType(filenameExtension: e) else { return "other" }
        if t.conforms(to: .application) || t.conforms(to: .executable) { return "app" }
        if t.conforms(to: .audio) { return "audio" }
        if t.conforms(to: .movie) || t.conforms(to: .video) { return "video" }
        if t.conforms(to: .image) { return "image" }
        if t.conforms(to: .archive) || t.conforms(to: .diskImage) { return "archive" }
        if t.conforms(to: .sourceCode) || t.conforms(to: .script) { return "code" }
        if t.conforms(to: .plainText) || t.conforms(to: .text) { return "text" }
        if t.conforms(to: .pdf) || t.conforms(to: .presentation) || t.conforms(to: .spreadsheet) || t.conforms(to: .content) { return "document" }
        return "other"
    }

    public static func attributes(_ f: FileIndex.Flags) -> String {
        var s = ""
        if f.contains(.folder) && !f.contains(.package) { s += "D" }
        if f.contains(.package) { s += "P" }
        if f.contains(.hidden) { s += "H" }
        if f.contains(.locked) { s += "L" }
        if f.contains(.symlink) { s += "S" }
        return s
    }
}

public enum SizeStyle: String, Codable, CaseIterable, Sendable { case decimal, binary, jedec }
public enum ByteUnit: String, Codable, CaseIterable, Sendable { case auto, bytes, kb, mb, gb }

public enum SizeText {
    static let oneDigit: NumberFormatter = { let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 1; return f }()
    static let noDigits: NumberFormatter = { let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 0; return f }()

    public static func format(_ n: Int64, style: SizeStyle = .decimal, unit: ByteUnit = .auto) -> String {
        let base: Double = style == .decimal ? 1000 : 1024
        let names: [String] = style == .binary ? ["bytes", "KiB", "MiB", "GiB", "TiB", "PiB"] : ["bytes", "KB", "MB", "GB", "TB", "PB"]
        let v = Double(n)
        func fmt(_ x: Double, _ k: Int) -> String {
            if k == 0 { return NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal) + " " + (n == 1 ? L("byte") : L("bytes")) }
            let f = x < 10 ? SizeText.oneDigit : SizeText.noDigits
            return (f.string(from: NSNumber(value: x)) ?? "\(x)") + " " + names[k]
        }
        switch unit {
        case .bytes: return fmt(v, 0)
        case .kb: return fmt(v / base, 1)
        case .mb: return fmt(v / pow(base, 2), 2)
        case .gb: return fmt(v / pow(base, 3), 3)
        case .auto:
            var k = 0, x = v
            while x >= base && k < names.count - 1 { x /= base; k += 1 }
            return fmt(x, k)
        }
    }
}

public struct SortSpec: Codable, Equatable, Sendable {
    public var column: String
    public var ascending: Bool
    public var then: [SortKey] = []
    public struct SortKey: Codable, Equatable, Sendable {
        public var column: String
        public var ascending: Bool
        public init(column: String, ascending: Bool) { self.column = column; self.ascending = ascending }
    }
    public init(column: String = "name", ascending: Bool = true) { self.column = column; self.ascending = ascending }
}

public enum ResultSorter {
    /// Sorts in place. Indexed columns use keys read once per item; property columns call `value` (slow) and can be
    /// cancelled. Ties fall back to name, then path (the default order).
    ///
    /// Memory (BUG 35): a key per item used to be its own small array (and every path a copy of its folder's path):
    /// about 500 MB at the peak for 1.6 M items, and the allocator kept most of it after the sort. Text keys now live
    /// in one byte buffer per column (a folder's path once for all its items), in pages mapped for the sort and given
    /// back to macOS when it ends (`PageArray`).
    public static func sort(_ items: inout [UInt32], index: FileIndex, spec: SortSpec, foldersFirst: Bool,
                            runHistory: [UInt32: RunRecord] = [:], value: ((String, UInt32) -> String?)? = nil,
                            cancelled: () -> Bool = { false }) -> Bool {
        if items.count < 2 { return true }
        var seen = Set<String>()
        let keys = ([SortSpec.SortKey(column: spec.column, ascending: spec.ascending)] + spec.then + [SortSpec.SortKey(column: "name", ascending: true), SortSpec.SortKey(column: "path", ascending: true)])
            .filter { seen.insert($0.column).inserted } // a column already sorted on can't break a tie
        // Keys are read under the index lock (quick); the sort itself runs without it, so drawing rows or updating
        // the index never waits for a long sort.
        let read: ([SortColumn], [Bool])? = index.read {
            var columns: [SortColumn] = []
            for k in keys {
                if cancelled() { return nil }
                columns.append(column(k.column, items, index, runHistory, value))
            }
            let folder: [Bool] = foldersFirst ? items.map { index.isFolder($0) && !index.flagSet($0).contains(.package) } : []
            return (columns, folder)
        }
        guard let (columns, folder) = read, !cancelled() else { return false }
        let n = items.count
        let ascending = keys.map(\.ascending)
        let order = PageArray<UInt32>(capacity: n)
        for k in 0..<n { order.append(UInt32(k)) }
        let original = items
        var slots = order.buffer
        slots.sort { a, b in
            let a = Int(a), b = Int(b)
            if foldersFirst && folder[a] != folder[b] { return folder[a] }
            for ci in 0..<columns.count {
                let c = columns[ci].compare(a, b)
                if c != 0 { return ascending[ci] ? c < 0 : c > 0 }
            }
            return original[a] < original[b]
        }
        if cancelled() { return false }
        items = order.buffer.map { original[Int($0)] }
        return true
    }

    /// Text is compared by a key made once per value: case and accents folded, runs of digits compared as numbers
    /// ("file 9" before "file 10"). Used for property columns, whose values come from outside the index.
    enum SortValue: Comparable {
        case num(Double), text(TextKey), none
        static func text(_ s: String) -> SortValue { .text(TextKey(s)) }
        static func < (a: SortValue, b: SortValue) -> Bool {
            switch (a, b) {
            case (.num(let x), .num(let y)): return x < y
            case (.text(let x), .text(let y)): return x < y
            case (.none, .none): return false
            case (.none, _): return false
            case (_, .none): return true
            case (.num, .text): return true
            case (.text, .num): return false
            }
        }
    }

    public struct TextKey: Comparable {
        let bytes: [UInt8]
        public init(_ s: String) {
            var b: [UInt8] = []
            ResultSorter.appendKey(s, to: &b)
            bytes = b
        }
        public static func == (a: TextKey, b: TextKey) -> Bool { a.bytes == b.bytes }
        public static func < (a: TextKey, b: TextKey) -> Bool {
            a.bytes.withUnsafeBufferPointer { x in
                b.bytes.withUnsafeBufferPointer { y in
                    ResultSorter.naturalCompare(KeyBytes(x.baseAddress, 0, x.count), KeyBytes(y.baseAddress, 0, y.count)) < 0
                }
            }
        }
    }

    /// The folded key of a text: plain ASCII is lower-cased, anything else folded for case, accents and width.
    static func appendKey(_ s: String, to out: inout [UInt8]) {
        if s.utf8.allSatisfy({ $0 < 0x80 }) {
            for c in s.utf8 { out.append(c >= 0x41 && c <= 0x5A ? c + 32 : c) }
        } else {
            out.append(contentsOf: s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8)
        }
    }

    /// A key's bytes: one piece of a buffer, optionally followed by a second piece (a folder's path, then a name).
    struct KeyBytes {
        let p: UnsafePointer<UInt8>?
        let s0: Int, l0: Int, s1: Int, count: Int
        init(_ p: UnsafePointer<UInt8>?, _ start: Int, _ length: Int, then s1: Int = 0, _ l1: Int = 0) {
            self.p = p; s0 = start; l0 = length; self.s1 = s1; count = length + l1
        }
        @inline(__always) subscript(k: Int) -> UInt8 { k < l0 ? p![s0 + k] : p![s1 + k - l0] }
    }

    /// Three-way natural compare: bytes in order, except that runs of digits compare as numbers (leading zeros
    /// skipped, then the longer run is bigger, then digit by digit; equal values: fewer leading zeros first).
    /// 0 only for identical bytes.
    static func naturalCompare(_ x: KeyBytes, _ y: KeyBytes) -> Int {
        let xn = x.count, yn = y.count
        var i = 0, j = 0
        while i < xn && j < yn {
            let c = x[i], d = y[j]
            if isDigit(c) && isDigit(d) {
                var si = i, sj = j
                while si < xn && x[si] == 0x30 { si += 1 }
                while sj < yn && y[sj] == 0x30 { sj += 1 }
                var ei = si, ej = sj
                while ei < xn && isDigit(x[ei]) { ei += 1 }
                while ej < yn && isDigit(y[ej]) { ej += 1 }
                if ei - si != ej - sj { return ei - si < ej - sj ? -1 : 1 }
                var k = 0
                while si + k < ei {
                    let a = x[si + k], b = y[sj + k]
                    if a != b { return a < b ? -1 : 1 }
                    k += 1
                }
                if si - i != sj - j { return si - i < sj - j ? -1 : 1 }
                i = ei; j = ej
                continue
            }
            if c != d { return c < d ? -1 : 1 }
            i += 1; j += 1
        }
        let rx = xn - i, ry = yn - j
        return rx == ry ? 0 : (rx < ry ? -1 : 1)
    }
    @inline(__always) static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }

    /// Text keys of one column for every item, in one buffer: value `v` is `bytes[starts[v]..<starts[v + 1]]`. Item
    /// `a` uses value `first[a]` (or `a` itself without `first`), followed by value `second[a]` when there is
    /// one (`none` = nothing follows).
    final class TextColumn {
        let bytes: PageArray<UInt8>
        let starts: PageArray<UInt32>
        let first: PageArray<UInt32>?
        let second: PageArray<UInt32>?
        init(bytes: PageArray<UInt8>, starts: PageArray<UInt32>, first: PageArray<UInt32>? = nil, second: PageArray<UInt32>? = nil) {
            self.bytes = bytes; self.starts = starts; self.first = first; self.second = second
        }

        @inline(__always) func compare(_ a: Int, _ b: Int) -> Int {
            let fa = first.map { Int($0[a]) } ?? a, fb = first.map { Int($0[b]) } ?? b
            let sa = second?[a] ?? FileIndex.none, sb = second?[b] ?? FileIndex.none
            if fa == fb && sa == sb { return 0 }
            let buf = UnsafePointer(bytes.buffer.baseAddress)
            @inline(__always) func key(_ f: Int, _ s: UInt32) -> KeyBytes {
                let s0 = Int(starts[f]), l0 = Int(starts[f + 1]) - s0
                if s == FileIndex.none { return KeyBytes(buf, s0, l0) }
                let s1 = Int(starts[Int(s)])
                return KeyBytes(buf, s0, l0, then: s1, Int(starts[Int(s) + 1]) - s1)
            }
            return ResultSorter.naturalCompare(key(fa, sa), key(fb, sb))
        }

        /// The folded name of item `i`, added to `bytes` (no String made).
        static func appendName(_ i: UInt32, _ idx: FileIndex, _ names: UnsafeBufferPointer<UInt8>, _ folded: UnsafeBufferPointer<UInt8>, to bytes: PageArray<UInt8>) {
            if let r = idx.foldedRange(i) {
                bytes.append(contentsOf: UnsafeBufferPointer(rebasing: folded[r]))
            } else {
                for c in UnsafeBufferPointer(rebasing: names[idx.nameRange(i)]) { bytes.append(c >= 0x41 && c <= 0x5A ? c + 32 : c) }
            }
        }

        static func appendKey(_ s: String, to bytes: PageArray<UInt8>) {
            var b: [UInt8] = []
            ResultSorter.appendKey(s, to: &b)
            b.withUnsafeBufferPointer { bytes.append(contentsOf: $0) }
        }

        /// Names, folded as the index stores them.
        static func names(_ items: [UInt32], _ idx: FileIndex) -> TextColumn {
            // Exact sizes first, so the buffer is made once.
            var total = 0
            for i in items { total += idx.foldedRange(i)?.count ?? idx.nameRange(i).count }
            let bytes = PageArray<UInt8>(capacity: total)
            let starts = PageArray<UInt32>(capacity: items.count + 1)
            starts.append(0)
            idx.withNames { names, folded in
                for i in items {
                    appendName(i, idx, names, folded, to: bytes)
                    starts.append(UInt32(bytes.count))
                }
            }
            return TextColumn(bytes: bytes, starts: starts)
        }

        /// The folder each item is in (its path made once per folder), or the full path: the folder's path with a
        /// slash, then the name.
        static func paths(_ items: [UInt32], _ idx: FileIndex, full: Bool) -> TextColumn {
            let bytes = PageArray<UInt8>(capacity: 1 << 20)
            let starts = PageArray<UInt32>(capacity: full ? items.count + items.count / 4 : 1 << 16)
            starts.append(0)
            let first = PageArray<UInt32>(capacity: items.count)
            let second: PageArray<UInt32>? = full ? PageArray<UInt32>(capacity: items.count) : nil
            var slots: [UInt32: UInt32] = [:]
            func add(_ s: String) -> UInt32 {
                appendKey(s, to: bytes)
                starts.append(UInt32(bytes.count))
                return UInt32(starts.count - 2)
            }
            idx.withNames { names, folded in
                for i in items {
                    let p = idx.parentOf(i)
                    if full && p == FileIndex.none {
                        first.append(add(idx.path(i))); second?.append(FileIndex.none)
                        continue
                    }
                    let slot: UInt32
                    if let s = slots[p] { slot = s } else {
                        var text = p == FileIndex.none ? "" : idx.path(p)
                        if full && !text.hasSuffix("/") { text += "/" }
                        slot = add(text)
                        slots[p] = slot
                    }
                    first.append(slot)
                    if let second {
                        appendName(i, idx, names, folded, to: bytes)
                        starts.append(UInt32(bytes.count))
                        second.append(UInt32(starts.count - 2))
                    }
                }
            }
            return TextColumn(bytes: bytes, starts: starts, first: first, second: second)
        }

        /// Texts with few distinct values (extension, kind, attributes): each value stored once.
        static func distinct(_ items: [UInt32], _ text: (UInt32) -> String) -> TextColumn {
            let bytes = PageArray<UInt8>()
            let starts = PageArray<UInt32>()
            starts.append(0)
            let first = PageArray<UInt32>(capacity: items.count)
            var slots: [String: UInt32] = [:]
            for i in items {
                let s = text(i)
                if let k = slots[s] { first.append(k); continue }
                appendKey(s, to: bytes)
                starts.append(UInt32(bytes.count))
                let k = UInt32(starts.count - 2)
                slots[s] = k
                first.append(k)
            }
            return TextColumn(bytes: bytes, starts: starts, first: first)
        }
    }

    /// One column's keys for every item.
    final class SortColumn {
        let text: TextColumn?
        let numbers: PageArray<Double>?
        let values: [SortValue]
        init(text: TextColumn) { self.text = text; numbers = nil; values = [] }
        init(numbers items: [UInt32], _ value: (UInt32) -> Double) {
            let n = PageArray<Double>(capacity: items.count)
            for i in items { n.append(value(i)) }
            text = nil; numbers = n; values = []
        }
        init(values: [SortValue]) { text = nil; numbers = nil; self.values = values }

        @inline(__always) func compare(_ a: Int, _ b: Int) -> Int {
            if let t = text { return t.compare(a, b) }
            if let n = numbers {
                let x = n[a], y = n[b]
                return x < y ? -1 : (y < x ? 1 : 0)
            }
            let x = values[a], y = values[b]
            return x == y ? 0 : (x < y ? -1 : 1)
        }
    }

    static func column(_ col: String, _ items: [UInt32], _ idx: FileIndex, _ runs: [UInt32: RunRecord], _ value: ((String, UInt32) -> String?)?) -> SortColumn {
        switch col {
        case "name": return SortColumn(text: .names(items, idx))
        case "path": return SortColumn(text: .paths(items, idx, full: false))
        case "fullpath": return SortColumn(text: .paths(items, idx, full: true))
        case "size": return SortColumn(numbers: items) { Double(idx.sizeOf($0)) }
        case "ext": return SortColumn(text: .distinct(items) { idx.isFolder($0) ? "" : QueryRun.ext(idx.name($0)).lowercased() })
        case "type": return SortColumn(text: .distinct(items) { ResultColumns.typeDescription(idx.name($0), isFolder: idx.isFolder($0) && !idx.flagSet($0).contains(.package)) })
        case "dm": return SortColumn(numbers: items) { Double(idx.modifiedOf($0)) }
        case "dc": return SortColumn(numbers: items) { Double(idx.createdOf($0)) }
        case "da": return SortColumn(numbers: items) { Double(idx.accessedOf($0)) }
        case "rc": return SortColumn(numbers: items) { Double(idx.changedOf($0)) }
        case "runcount": return SortColumn(numbers: items) { Double(runs[$0]?.count ?? 0) }
        case "dr": return SortColumn(values: items.map { runs[$0].map { .num($0.last.timeIntervalSinceReferenceDate) } ?? .none })
        case "attributes": return SortColumn(text: .distinct(items) { ResultColumns.attributes(idx.flagSet($0)) })
        default:
            guard let value else { return SortColumn(values: items.map { _ in .none }) }
            let numeric = ResultColumns.isNumeric(col)
            return SortColumn(values: items.map { i in
                guard let s = value(col, i) else { return .none }
                if numeric, let d = Double(s.split(separator: " ").first ?? "") { return .num(d) }
                return .text(s)
            })
        }
    }
}


// MARK: - Substitution

/// `$name:` inside a function's value stands for that property of the same item.
struct Substitution {
    enum Part { case text(String), property(String) }
    var parts: [Part]
    /// The value is a single `$name:`: the two properties are compared directly.
    var whole: SearchFunctions.Function?

    static let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    static func parse(_ value: String) -> Substitution? {
        guard value.contains("$") else { return nil }
        var parts: [Part] = []
        var text = ""
        var rest = Substring(value)
        var found = false
        while let d = rest.firstIndex(of: "$") {
            text += rest[..<d]
            let after = rest[rest.index(after: d)...]
            if let colon = after.firstIndex(of: ":"), let fn = SearchFunctions.function(String(after[..<colon]).lowercased()),
               !after[..<colon].isEmpty, after[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) {
                if !text.isEmpty { parts.append(.text(text)); text = "" }
                parts.append(.property(fn.canonical))
                found = true
                rest = after[after.index(after: colon)...]
            } else {
                text += "$"
                rest = after
            }
        }
        text += rest
        if !text.isEmpty { parts.append(.text(text)) }
        guard found else { return nil }
        var s = Substitution(parts: parts)
        if parts.count == 1, case .property(let n) = parts[0] { s.whole = SearchFunctions.function(n) }
        return s
    }

    func fill(_ value: (String) -> String?) -> String? {
        var out = ""
        for p in parts {
            switch p {
            case .text(let t): out += t
            case .property(let n): guard let v = value(n) else { return nil }; out += v
            }
        }
        return out
    }

    static func compare(_ a: Double, _ b: Double, _ op: CompareOp) -> Bool {
        switch op {
        case .lt: return a < b
        case .gt: return a > b
        case .le: return a <= b
        case .ge: return a >= b
        case .ne: return a != b
        default: return a == b
        }
    }
}
