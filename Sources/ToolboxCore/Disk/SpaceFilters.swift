import Foundation

/// One test of a filter: what is looked at, how, and the value.
public struct SpaceRule: Codable, Equatable, Identifiable, Sendable {
    public enum What: String, Codable, CaseIterable, Sendable {
        case name, path, folderName, ext, kind, size, modified, hardLinked, package, hidden, cloud
        public var title: String {
            switch self {
            case .name: return L("Name")
            case .path: return L("Path")
            case .folderName: return L("Folder name")
            case .ext: return L("Extension")
            case .kind: return L("Kind")
            case .size: return L("Size")
            case .modified: return L("Date modified")
            case .hardLinked: return L("Hard-linked copy")
            case .package: return L("Package")
            case .hidden: return L("Hidden")
            case .cloud: return L("Online-only cloud file")
            }
        }
        public var tests: [Test] {
            switch self {
            case .name, .path, .folderName, .ext: return [.contains, .startsWith, .endsWith, .equals, .wildcard, .regex]
            case .kind: return [.isKind]
            case .size: return [.largerThan, .smallerThan]
            case .modified: return [.before, .after, .between]
            case .hardLinked, .package, .hidden, .cloud: return [.isTrue]
            }
        }
        /// Folder tests always exclude the whole folder.
        public var isFolderTest: Bool { self == .folderName }
    }
    public enum Test: String, Codable, CaseIterable, Sendable {
        case contains, startsWith, endsWith, equals, wildcard, regex, isKind, largerThan, smallerThan, before, after, between, isTrue
        public var title: String {
            switch self {
            case .contains: return L("contains")
            case .startsWith: return L("starts with")
            case .endsWith: return L("ends with")
            case .equals: return L("is")
            case .wildcard: return L("matches wildcard")
            case .regex: return L("matches regular expression")
            case .isKind: return L("is of kind")
            case .largerThan: return L("is larger than")
            case .smallerThan: return L("is smaller than")
            case .before: return L("is before")
            case .after: return L("is after")
            case .between: return L("is between")
            case .isTrue: return L("is yes")
            }
        }
    }
    public var id = UUID().uuidString
    public var what: What = .name
    public var test: Test = .contains
    public var value = ""
    public var value2 = ""
    /// Items that pass are kept (include) or dropped (exclude).
    public var include = false
    public var enabled = true
    public var caseSensitive = false
    public init(what: What = .name, test: Test = .contains, value: String = "", value2: String = "", include: Bool = false, enabled: Bool = true) {
        self.what = what; self.test = test; self.value = value; self.value2 = value2; self.include = include; self.enabled = enabled
    }

    /// Why the rule can't be used (nil = fine).
    public var problem: String? {
        if !what.tests.contains(test) { return L("This test doesn't fit what is tested.") }
        switch test {
        case .contains, .startsWith, .endsWith, .equals, .wildcard:
            return value.isEmpty ? L("Type a value.") : nil
        case .regex:
            if value.isEmpty { return L("Type a regular expression.") }
            do { _ = try NSRegularExpression(pattern: value) } catch { return L("The regular expression isn't valid.") }
            return nil
        case .isKind: return FileKind(rawValue: value) == nil ? L("Choose a kind.") : nil
        case .largerThan, .smallerThan: return SpaceRule.bytes(value) == nil ? L("Type a size such as 10 MB.") : nil
        case .before, .after: return SpaceRule.day(value) == nil ? L("Type a date as YYYY-MM-DD.") : nil
        case .between: return SpaceRule.day(value) == nil || SpaceRule.day(value2) == nil ? L("Type two dates as YYYY-MM-DD.") : nil
        case .isTrue: return nil
        }
    }

    public static func bytes(_ s: String) -> Int64? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "")
        guard !t.isEmpty else { return nil }
        let units: [(String, Double)] = [("tb", 1e12), ("gb", 1e9), ("mb", 1e6), ("kb", 1e3), ("t", 1e12), ("g", 1e9), ("m", 1e6), ("k", 1e3), ("b", 1)]
        for (u, m) in units where t.hasSuffix(u) {
            guard let n = Double(t.dropLast(u.count)), n >= 0 else { return nil }
            return Int64(n * m)
        }
        guard let n = Double(t), n >= 0 else { return nil }
        return Int64(n)
    }

    static let dayFormat: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()
    public static func day(_ s: String) -> Date? { s.lowercased() == "today" ? Calendar.current.startOfDay(for: Date()) : dayFormat.date(from: s.trimmingCharacters(in: .whitespaces)) }

    /// Does the item pass this test?
    public func matches(name: String, path: String, isFolder: Bool, size: Int64, modified: Date?, flags: SpaceFlags) -> Bool {
        func text(_ s: String) -> Bool {
            let a = caseSensitive ? s : s.lowercased(), v = caseSensitive ? value : value.lowercased()
            switch test {
            case .contains: return a.contains(v)
            case .startsWith: return a.hasPrefix(v)
            case .endsWith: return a.hasSuffix(v)
            case .equals: return a == v
            case .wildcard: return Wildcard.match(value, s, caseSensitive: caseSensitive)
            case .regex:
                guard let r = try? NSRegularExpression(pattern: value, options: caseSensitive ? [] : [.caseInsensitive]) else { return false }
                return r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
            default: return false
            }
        }
        switch what {
        case .name: return text(name)
        case .path: return text(path)
        case .folderName: return isFolder && text(name)
        case .ext: return !isFolder && text((name as NSString).pathExtension)
        case .kind: return !isFolder && FileKind.of(name: name).rawValue == value
        case .size:
            guard !isFolder, let b = SpaceRule.bytes(value) else { return false }
            return test == .largerThan ? size > b : size < b
        case .modified:
            guard let d = modified, let a = SpaceRule.day(value) else { return false }
            switch test {
            case .before: return d < a
            case .after: return d >= a
            case .between:
                guard let b = SpaceRule.day(value2) else { return false }
                return d >= a && d < b.addingTimeInterval(86400)
            default: return false
            }
        case .hardLinked: return flags.contains(.hardlinkSecondary)
        case .package: return flags.contains(.package)
        case .hidden: return flags.contains(.hidden)
        case .cloud: return flags.contains(.cloud)
        }
    }
}

/// A named set of rules.
public struct SpaceFilter: Codable, Equatable, Identifiable, Sendable {
    public enum Combine: String, Codable, CaseIterable, Sendable { case all, any, none
        public var title: String { switch self { case .all: return L("Match all included rules"); case .any: return L("Match any included rule"); case .none: return L("Match none of the included rules") } }
    }
    public var id = UUID().uuidString
    public var name: String
    public var rules: [SpaceRule] = []
    public var combine: Combine = .any
    public var hideEmptyFolders = true
    /// Shipped with the app (removing an edited one restores it).
    public var builtIn = false
    public init(id: String = UUID().uuidString, name: String, rules: [SpaceRule] = [], combine: Combine = .any, builtIn: Bool = false) {
        self.id = id; self.name = name; self.rules = rules; self.combine = combine; self.builtIn = builtIn
    }

    public var problems: [String] { rules.filter(\.enabled).compactMap { r in r.problem.map { "\(r.what.title): \($0)" } } }
    public var isEmpty: Bool { rules.filter(\.enabled).isEmpty }

    /// Is the item kept?
    public func keeps(name: String, path: String, isFolder: Bool, size: Int64 = 0, modified: Date? = nil, flags: SpaceFlags = []) -> Bool {
        let active = rules.filter { $0.enabled && $0.problem == nil }
        // Exclusions (folder tests always exclude, whatever their switch says).
        for r in active where !r.include || r.what.isFolderTest {
            if r.matches(name: name, path: path, isFolder: isFolder, size: size, modified: modified, flags: flags) { return false }
        }
        if isFolder { return true }
        let inc = active.filter { $0.include && !$0.what.isFolderTest }
        guard !inc.isEmpty else { return true }
        let hits = inc.map { $0.matches(name: name, path: path, isFolder: false, size: size, modified: modified, flags: flags) }
        switch combine {
        case .all: return hits.allSatisfy { $0 }
        case .any: return hits.contains(true)
        case .none: return !hits.contains(true)
        }
    }

    /// The test for a tree's items.
    public func keeper(_ tree: SpaceTree) -> (Int32) -> Bool {
        { n in
            self.keeps(name: tree.name(n), path: tree.path(n), isFolder: tree.isFolder(n), size: tree.logical[Int(n)],
                       modified: tree.date(tree.modified[Int(n)]), flags: tree.flags(n))
        }
    }

    /// During a scan only names and paths are known: rules about them apply, the rest wait for filtering afterwards.
    public func scanKeeps(path: String, name: String, isFolder: Bool) -> Bool {
        let nameOnly = SpaceFilter(name: self.name, rules: rules.filter { [.name, .path, .folderName, .ext, .kind].contains($0.what) }, combine: combine)
        return nameOnly.keeps(name: name, path: path, isFolder: isFolder)
    }

    // MARK: Shipped filters and tests

    public static let noCloudID = "builtin.nocloud"
    public static let shipped: [SpaceFilter] = [
        SpaceFilter(id: noCloudID, name: L("No online-only cloud files"), rules: [SpaceRule(what: .cloud, test: .isTrue)], builtIn: true),
        SpaceFilter(id: "builtin.nohardlinks", name: L("No hard-linked copies"), rules: [SpaceRule(what: .hardLinked, test: .isTrue)], builtIn: true),
        SpaceFilter(id: "builtin.novcs", name: L("No version control folders"), rules: [
            SpaceRule(what: .folderName, test: .equals, value: ".git"), SpaceRule(what: .folderName, test: .equals, value: ".svn"),
            SpaceRule(what: .folderName, test: .equals, value: ".hg"),
        ], builtIn: true),
        SpaceFilter(id: "builtin.nohidden", name: L("No hidden items"), rules: [SpaceRule(what: .hidden, test: .isTrue)], builtIn: true),
        SpaceFilter(id: "builtin.huge", name: L("Only huge files (over 1 GB)"), rules: [SpaceRule(what: .size, test: .largerThan, value: "1 GB", include: true)], builtIn: true),
        SpaceFilter(id: "builtin.large", name: L("Only large files (over 100 MB)"), rules: [SpaceRule(what: .size, test: .largerThan, value: "100 MB", include: true)], builtIn: true),
        SpaceFilter(id: "builtin.tiny", name: L("Only tiny files (under 10 KB)"), rules: [SpaceRule(what: .size, test: .smallerThan, value: "10 KB", include: true)], builtIn: true),
        SpaceFilter(id: "builtin.pictures", name: L("Only pictures"), rules: [SpaceRule(what: .kind, test: .isKind, value: FileKind.pictures.rawValue, include: true)], builtIn: true),
        SpaceFilter(id: "builtin.audio", name: L("Only audio"), rules: [SpaceRule(what: .kind, test: .isKind, value: FileKind.audio.rawValue, include: true)], builtIn: true),
        SpaceFilter(id: "builtin.videos", name: L("Only videos"), rules: [SpaceRule(what: .kind, test: .isKind, value: FileKind.videos.rawValue, include: true)], builtIn: true),
        SpaceFilter(id: "builtin.packages", name: L("No packages"), rules: [SpaceRule(what: .package, test: .isTrue)], builtIn: true),
    ]
}

/// The user's filters with the shipped ones; an edited shipped filter keeps its id, and removing it restores the
/// original. Saved when OK is pressed (never only at quit).
public struct SpaceFilterLibrary: Codable, Equatable, Sendable {
    public var filters: [SpaceFilter] = []
    public init() {}

    /// Shipped filters (edited copies win) and the user's own.
    public var all: [SpaceFilter] {
        var out: [SpaceFilter] = SpaceFilter.shipped.map { s in filters.first { $0.id == s.id } ?? s }
        out += filters.filter { f in !SpaceFilter.shipped.contains { $0.id == f.id } }
        return out
    }

    public func filter(_ id: String) -> SpaceFilter? { all.first { $0.id == id } }

    public mutating func save(_ f: SpaceFilter) {
        if let i = filters.firstIndex(where: { $0.id == f.id }) { filters[i] = f } else { filters.append(f) }
    }

    /// Removes a user filter; for a shipped one, drops the edits (the original comes back). Returns true when the
    /// shipped original was restored.
    @discardableResult
    public mutating func remove(_ id: String) -> Bool {
        filters.removeAll { $0.id == id }
        return SpaceFilter.shipped.contains { $0.id == id }
    }

    public func isEdited(_ id: String) -> Bool { SpaceFilter.shipped.contains { $0.id == id } && filters.contains { $0.id == id } }

    public static func export(_ list: [SpaceFilter]) -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(list)) ?? Data()
    }

    /// Imported filters get new ids (never replace existing ones).
    public static func importing(_ data: Data) throws -> [SpaceFilter] {
        var list = try JSONDecoder().decode([SpaceFilter].self, from: data)
        for i in list.indices { list[i].id = UUID().uuidString; list[i].builtIn = false }
        return list
    }
}
