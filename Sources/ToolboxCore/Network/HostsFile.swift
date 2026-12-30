import Foundation
#if canImport(Darwin)
import Darwin
#endif

// The hosts file: reading it into entries without losing anything, editing single lines so the user's layout and
// comments stay as written, duplicates, filters, the text view's colours and underlines, and backups.

public enum IPFamily: String, Codable, Sendable { case v4, v6 }

/// Address text: IPv4 dotted quads and IPv6 (with an optional zone such as `%lo0`).
public enum IPText {
    public static func v4(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var v: UInt32 = 0
        for p in parts {
            guard !p.isEmpty, p.count <= 3, p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = UInt32(p), n <= 255 else { return nil }
            v = v << 8 | n
        }
        return v
    }

    public static func v4String(_ v: UInt32) -> String { "\(v >> 24).\((v >> 16) & 255).\((v >> 8) & 255).\(v & 255)" }

    /// The 16 bytes of an IPv6 address (the zone is checked, then left out).
    public static func v6(_ s: String) -> [UInt8]? {
        var t = s
        if let pct = t.firstIndex(of: "%") {
            let zone = t[t.index(after: pct)...]
            guard !zone.isEmpty, zone.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            t = String(t[..<pct])
        }
        guard t.contains(":") else { return nil }
        var a = in6_addr()
        guard inet_pton(AF_INET6, t, &a) == 1 else { return nil }
        return withUnsafeBytes(of: &a) { Array($0) }
    }

    public static func v6String(_ b: [UInt8]) -> String {
        guard b.count == 16 else { return "" }
        var a = in6_addr()
        withUnsafeMutableBytes(of: &a) { $0.copyBytes(from: b) }
        var buf = [CChar](repeating: 0, count: 64)
        guard inet_ntop(AF_INET6, &a, &buf, 64) != nil else { return "" }
        return String(cString: buf)
    }

    public static func family(_ s: String) -> IPFamily? { v4(s) != nil ? .v4 : v6(s) != nil ? .v6 : nil }
    public static func isValid(_ s: String) -> Bool { family(s) != nil }

    /// One spelling per address, for comparing ("::0001" and "::1" are the same).
    public static func canonical(_ s: String) -> String {
        if let v = v4(s) { return v4String(v) }
        if let b = v6(s) {
            let zone = s.firstIndex(of: "%").map { String(s[$0...]).lowercased() } ?? ""
            return v6String(b) + zone
        }
        return s.lowercased()
    }

    /// 0.0.0.0, 127.0.0.1, :: and ::1 in any spelling.
    public static func isLoopbackOrAny(_ s: String) -> Bool {
        if let v = v4(s) { return v == 0 || v == 0x7F00_0001 }
        if let b = v6(s) { return b.dropLast().allSatisfy { $0 == 0 } && (b[15] == 0 || b[15] == 1) }
        return false
    }

    /// Addresses that stay on this network: private, link-local, loopback, multicast.
    public static func isLocal(_ s: String) -> Bool {
        if let v = v4(s) {
            let a = v >> 24, b = (v >> 16) & 255
            return a == 10 || a == 127 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254) || a >= 224 || v == 0
        }
        if let b = v6(s) {
            if b.dropLast().allSatisfy({ $0 == 0 }) { return true }
            return (b[0] == 0xFE && (b[1] & 0xC0) == 0x80) || (b[0] & 0xFE) == 0xFC || b[0] == 0xFF
        }
        return false
    }
}

/// Host names as the resolver accepts them: letters, digits, hyphens and underscores in dot-separated labels.
public enum HostName {
    public static func isValid(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 253, IPText.v4(s) == nil else { return false }
        var t = Substring(s)
        if t.hasSuffix(".") { t = t.dropLast() }
        guard !t.isEmpty else { return false }
        for l in t.split(separator: ".", omittingEmptySubsequences: false) {
            guard (1...63).contains(l.count), l.first != "-", l.last != "-",
                  l.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return false }
        }
        return true
    }
}

/// One address line of the hosts file (switched off = kept as a comment).
public struct HostsEntry: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: Int
    public var address: String
    public var names: [String]
    public var comment: String
    public var active: Bool

    public init(id: Int = 0, address: String, names: [String], comment: String = "", active: Bool = true) {
        self.id = id; self.address = address; self.names = names; self.comment = comment; self.active = active
    }

    public var namesText: String { names.joined(separator: " ") }
    public var family: IPFamily? { IPText.family(address) }
    /// More names than the Windows resolver reads from one line (macOS has no known limit; a soft warning only).
    public static let namesPerLine = 9
    public var isLong: Bool { names.count > HostsEntry.namesPerLine }

    /// The entry dialog's checks.
    public static func addressProblem(_ s: String) -> String? {
        IPText.isValid(s.trimmingCharacters(in: .whitespaces)) ? nil : L("Must be a valid IPv4 or IPv6 address.")
    }
    public static func namesProblem(_ s: String) -> String? {
        let names = splitNames(s)
        return !names.isEmpty && names.allSatisfy(HostName.isValid) ? nil : L("Must be one or more valid host names separated by spaces.")
    }
    public static func splitNames(_ s: String) -> [String] { s.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "," }).map(String.init) }
}

/// How lines we write look: the separator after the address and whether active lines are indented.
public struct HostsStyle: Equatable, Sendable {
    public var separator: String
    public var indentActive: Bool
    public init(separator: String = "\t", indentActive: Bool = false) { self.separator = separator; self.indentActive = indentActive }
}

/// File encoding: UTF-8, with or without the byte-order mark.
public enum HostsEncoding: String, Codable, CaseIterable, Sendable {
    case utf8, utf8BOM
    public var title: String { self == .utf8 ? L("UTF-8") : L("UTF-8 with BOM") }
    public static func decode(_ data: Data) -> (text: String, bom: Bool) {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        if data.starts(with: bom) { return (String(decoding: data.dropFirst(3), as: UTF8.self), true) }
        return (String(decoding: data, as: UTF8.self), false)
    }
    public static func encode(_ text: String, bom: Bool) -> Data {
        var d = bom ? Data([0xEF, 0xBB, 0xBF]) : Data()
        d.append(Data(text.utf8))
        return d
    }
}

/// The hosts file as lines. Lines that hold an entry know its id; every other line (comments, blank lines, lines
/// that can't be read) is kept exactly as written. Edits change only the lines they touch.
public struct HostsDocument: Equatable, Sendable {
    public struct Line: Equatable, Sendable {
        public var raw: String
        public var entryID: Int?
    }

    public private(set) var lines: [Line] = []
    public private(set) var entries: [Int: HostsEntry] = [:]
    public var lineEnding = "\n"
    public var endsWithNewline = true
    private var nextID = 1

    public init(text: String) {
        lineEnding = text.contains("\r\n") ? "\r\n" : "\n"
        var body = text.replacingOccurrences(of: "\r\n", with: "\n")
        endsWithNewline = body.isEmpty || body.hasSuffix("\n")
        if body.hasSuffix("\n") { body.removeLast() }
        guard !text.isEmpty else { return }
        for raw in body.components(separatedBy: "\n") {
            if let p = HostsDocument.parseEntry(raw) {
                let id = nextID; nextID += 1
                entries[id] = HostsEntry(id: id, address: p.address, names: p.names, comment: p.comment, active: p.active)
                lines.append(Line(raw: raw, entryID: id))
            } else {
                lines.append(Line(raw: raw, entryID: nil))
            }
        }
    }

    public var text: String {
        let joined = lines.map(\.raw).joined(separator: lineEnding)
        return joined + (endsWithNewline && !lines.isEmpty ? lineEnding : "")
    }

    /// Entries in file order.
    public var orderedEntries: [HostsEntry] { lines.compactMap { $0.entryID.flatMap { entries[$0] } } }
    public func entry(_ id: Int) -> HostsEntry? { entries[id] }

    /// Reads one line: an address with names is an entry; a commented one that still looks like an entry is a
    /// switched-off entry; anything else is not an entry.
    public static func parseEntry(_ raw: String) -> (active: Bool, address: String, names: [String], comment: String)? {
        var s = Substring(raw).drop(while: { $0 == " " || $0 == "\t" })
        var active = true
        if s.hasPrefix("#") {
            active = false
            s = s.drop(while: { $0 == "#" }).drop(while: { $0 == " " || $0 == "\t" })
        }
        var body = s
        var comment = ""
        if let h = s.firstIndex(of: "#") {
            body = s[..<h]
            comment = s[s.index(after: h)...].trimmingCharacters(in: .whitespaces)
        }
        let tokens = body.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard tokens.count >= 2, IPText.isValid(tokens[0]) else { return nil }
        let names = Array(tokens.dropFirst())
        guard names.allSatisfy(HostName.isValid) else { return nil }
        return (active, tokens[0], names, comment)
    }

    /// The separator the file already uses (a tab if any entry line has one).
    public func detectedStyle(indentActive: Bool) -> HostsStyle {
        let entryLines = lines.filter { $0.entryID != nil }.map(\.raw)
        let usesTab = entryLines.isEmpty || entryLines.contains { $0.trimmingCharacters(in: .whitespaces).contains("\t") }
        return HostsStyle(separator: usesTab ? "\t" : " ", indentActive: indentActive)
    }

    public static func render(_ e: HostsEntry, style: HostsStyle, leading: String = "") -> String {
        var s = e.active ? (style.indentActive && leading.isEmpty ? "  " : leading) : leading + "# "
        s += e.address + style.separator + e.names.joined(separator: " ")
        if !e.comment.isEmpty { s += " # " + e.comment }
        return s
    }

    private func lineIndex(_ id: Int) -> Int? { lines.firstIndex { $0.entryID == id } }
    private static func leading(_ raw: String) -> String { String(raw.prefix(while: { $0 == " " || $0 == "\t" })) }

    // MARK: Editing (each changes only the lines it touches)

    /// Adds at the end of the file; returns the new id.
    @discardableResult
    public mutating func add(_ e: HostsEntry, style: HostsStyle) -> Int {
        let id = nextID; nextID += 1
        var n = e; n.id = id
        entries[id] = n
        lines.append(Line(raw: HostsDocument.render(n, style: style), entryID: id))
        if lines.count == 1 { endsWithNewline = true }
        return id
    }

    public mutating func update(_ e: HostsEntry, style: HostsStyle) {
        guard let i = lineIndex(e.id), let old = entries[e.id], old != e else { return }
        entries[e.id] = e
        if old.address == e.address && old.names == e.names && old.comment == e.comment {
            lines[i].raw = HostsDocument.toggled(lines[i].raw, active: e.active)
        } else {
            lines[i].raw = HostsDocument.render(e, style: style, leading: HostsDocument.leading(lines[i].raw))
        }
    }

    public mutating func setActive(_ id: Int, _ on: Bool) {
        guard var e = entries[id], e.active != on, let i = lineIndex(id) else { return }
        e.active = on
        entries[id] = e
        lines[i].raw = HostsDocument.toggled(lines[i].raw, active: on)
    }

    /// Switching on removes the leading "#" (and one space); switching off puts "# " after the indentation.
    static func toggled(_ raw: String, active: Bool) -> String {
        let lead = leading(raw)
        var rest = Substring(raw.dropFirst(lead.count))
        if active {
            guard rest.hasPrefix("#") else { return raw }
            rest = rest.drop(while: { $0 == "#" })
            if rest.hasPrefix(" ") { rest = rest.dropFirst() }
            return lead + rest
        }
        return rest.hasPrefix("#") ? raw : lead + "# " + rest
    }

    public mutating func delete(_ id: Int) {
        guard let i = lineIndex(id) else { return }
        lines.remove(at: i)
        entries[id] = nil
    }

    /// Puts the entries in a new order. Entries swap places among the entry lines; every other line stays put.
    public mutating func reorder(_ order: [Int]) {
        let slots = lines.indices.filter { lines[$0].entryID != nil }
        let current = slots.compactMap { lines[$0].entryID }
        guard Set(order) == Set(current), order.count == current.count, order != current else { return }
        let rawByID = Dictionary(uniqueKeysWithValues: slots.map { (lines[$0].entryID!, lines[$0].raw) })
        for (slot, id) in zip(slots, order) { lines[slot] = Line(raw: rawByID[id] ?? "", entryID: id) }
    }

    /// Moves one entry up (-1) or down (+1) among the entries.
    public mutating func move(_ id: Int, by delta: Int) {
        var order = orderedEntries.map(\.id)
        guard let i = order.firstIndex(of: id) else { return }
        let j = i + delta
        guard order.indices.contains(j) else { return }
        order.swapAt(i, j)
        reorder(order)
    }

    /// Moves entries the way a list's drag and drop does (offsets into the entry list).
    public mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var order = orderedEntries.map(\.id)
        let moving = source.sorted().map { order[$0] }
        let before = source.filter { $0 < destination }.count
        for i in source.sorted(by: >) { order.remove(at: i) }
        order.insert(contentsOf: moving, at: max(0, min(order.count, destination - before)))
        reorder(order)
    }

    /// Splits lines with more than nine names into several lines with the same address (and the comment on the first).
    public mutating func splitLongLines(style: HostsStyle) -> Int {
        var count = 0
        var i = 0
        while i < lines.count {
            if let id = lines[i].entryID, let e = entries[id], e.isLong {
                count += 1
                let chunks = stride(from: 0, to: e.names.count, by: HostsEntry.namesPerLine).map { Array(e.names[$0..<min($0 + HostsEntry.namesPerLine, e.names.count)]) }
                var first = e; first.names = chunks[0]
                entries[id] = first
                let lead = HostsDocument.leading(lines[i].raw)
                lines[i].raw = HostsDocument.render(first, style: style, leading: lead)
                for c in chunks.dropFirst() {
                    let nid = nextID; nextID += 1
                    let n = HostsEntry(id: nid, address: e.address, names: c, comment: "", active: e.active)
                    entries[nid] = n
                    i += 1
                    lines.insert(Line(raw: HostsDocument.render(n, style: style, leading: lead), entryID: nid), at: i)
                }
            }
            i += 1
        }
        return count
    }

    // MARK: Additional content (lines that aren't entries)

    private var additionalIndices: [Int] { lines.indices.filter { lines[$0].entryID == nil && !lines[$0].raw.trimmingCharacters(in: .whitespaces).isEmpty } }
    public var additionalLines: [String] { additionalIndices.map { lines[$0].raw } }
    public var additionalText: String { additionalLines.joined(separator: "\n") }

    /// Applies the edited block: lines kept stay where they are, removed lines go, new lines go next to the kept line
    /// before them (or at the top or bottom when nothing was kept).
    public mutating func setAdditional(_ text: String, atTop: Bool) {
        var new = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while let l = new.last, l.trimmingCharacters(in: .whitespaces).isEmpty { new.removeLast() }
        let oldIdx = additionalIndices
        let old = oldIdx.map { lines[$0].raw }
        guard old != new else { return }
        let pairs = HostsDocument.lcs(old, new)
        let keptOld = Set(pairs.map(\.0))
        if pairs.isEmpty {
            var out = lines.filter { !($0.entryID == nil && !$0.raw.trimmingCharacters(in: .whitespaces).isEmpty) }
            let added = new.map { Line(raw: $0, entryID: nil) }
            if atTop { out.insert(contentsOf: added, at: 0) } else { out.append(contentsOf: added) }
            lines = out
            return
        }
        // New lines before the first kept one, and after each kept one.
        var before: [String] = []
        var after: [Int: [String]] = [:]
        var lastOld: Int?
        var p = 0
        for (j, l) in new.enumerated() {
            if p < pairs.count, pairs[p].1 == j { lastOld = pairs[p].0; p += 1; continue }
            if let k = lastOld { after[k, default: []].append(l) } else { before.append(l) }
        }
        var out: [Line] = []
        let firstKeptLine = oldIdx[pairs[0].0]
        for (li, line) in lines.enumerated() {
            if li == firstKeptLine { out += before.map { Line(raw: $0, entryID: nil) } }
            if let k = oldIdx.firstIndex(of: li) {
                guard keptOld.contains(k) else { continue }
                out.append(line)
                out += (after[k] ?? []).map { Line(raw: $0, entryID: nil) }
            } else {
                out.append(line)
            }
        }
        lines = out
    }

    /// Longest common subsequence of two line lists, as increasing (old, new) index pairs.
    static func lcs(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var t = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                t[i][j] = a[i] == b[j] ? t[i + 1][j + 1] + 1 : max(t[i + 1][j], t[i][j + 1])
            }
        }
        var out: [(Int, Int)] = []
        var i = 0, j = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] { out.append((i, j)); i += 1; j += 1 } else if t[i + 1][j] >= t[i][j + 1] { i += 1 } else { j += 1 }
        }
        return out
    }

    // MARK: Duplicates

    /// Lines of the same address family that share a host name, or that repeat one address with room to spare
    /// (each under nine names). Switched-off lines count. Loopback and "any" addresses only when asked.
    public func duplicates(loopbackCounts: Bool) -> Set<Int> {
        var byName: [String: Set<Int>] = [:]
        var byAddress: [String: [Int]] = [:]
        for e in orderedEntries {
            guard let f = e.family else { continue }
            let loop = IPText.isLoopbackOrAny(e.address)
            if loop && !loopbackCounts { continue }
            for n in Set(e.names.map { $0.lowercased() }) { byName["\(f.rawValue)|\(n)", default: []].insert(e.id) }
            if e.names.count < HostsEntry.namesPerLine {
                let key = loop ? "\(f.rawValue)|loopback" : "\(f.rawValue)|" + IPText.canonical(e.address)
                byAddress[key, default: []].append(e.id)
            }
        }
        var out = Set<Int>()
        for ids in byName.values where ids.count > 1 { out.formUnion(ids) }
        for ids in byAddress.values where ids.count > 1 { out.formUnion(ids) }
        return out
    }
}

/// The filter panel: text contained in the address, names or comment (case ignored), and "only duplicates".
public struct HostsFilter: Equatable, Sendable {
    public var address = ""
    public var host = ""
    public var comment = ""
    public var onlyDuplicates = false
    public init() {}
    public var isOn: Bool { !address.isEmpty || !host.isEmpty || !comment.isEmpty || onlyDuplicates }
    public func matches(_ e: HostsEntry, duplicates: Set<Int>) -> Bool {
        (address.isEmpty || e.address.localizedCaseInsensitiveContains(address))
            && (host.isEmpty || e.names.contains { $0.localizedCaseInsensitiveContains(host) })
            && (comment.isEmpty || e.comment.localizedCaseInsensitiveContains(comment))
            && (!onlyDuplicates || duplicates.contains(e.id))
    }
}

/// Colours and underlines for the text view, per line, as UTF-16 ranges.
public enum HostsSyntax {
    public enum Kind: Equatable, Sendable { case comment, address, invalidAddress, invalidName }
    public struct Span: Equatable, Sendable {
        public var kind: Kind
        public var location: Int
        public var length: Int
    }

    public static func spans(_ line: String) -> [Span] {
        let u = Array(line.utf16)
        var out: [Span] = []
        var i = 0
        while i < u.count, u[i] == 32 || u[i] == 9 { i += 1 }
        guard i < u.count else { return [] }
        let hash: UInt16 = 35
        if u[i] == hash { return [Span(kind: .comment, location: i, length: u.count - i)] }
        let end = u.firstIndex(of: hash) ?? u.count
        if end < u.count { out.append(Span(kind: .comment, location: end, length: u.count - end)) }
        // Tokens before the comment: the address, then the names.
        var tokens: [(Int, Int)] = []
        var j = i
        while j < end {
            while j < end, u[j] == 32 || u[j] == 9 { j += 1 }
            let s = j
            while j < end, u[j] != 32 && u[j] != 9 { j += 1 }
            if j > s { tokens.append((s, j - s)) }
        }
        for (n, t) in tokens.enumerated() {
            let word = String(decoding: u[t.0..<(t.0 + t.1)], as: UTF16.self)
            if n == 0 {
                // An address with no names after it is underlined too.
                let kind: Kind = !IPText.isValid(word) ? .invalidAddress : tokens.count == 1 ? .invalidName : .address
                out.append(Span(kind: kind, location: t.0, length: t.1))
            } else if !HostName.isValid(word) {
                out.append(Span(kind: .invalidName, location: t.0, length: t.1))
            }
        }
        return out.sorted { $0.location < $1.location }
    }

    /// Lines with something underlined (1-based), for the status line.
    public static func problemLines(_ text: String) -> [Int] {
        text.components(separatedBy: "\n").enumerated().compactMap { i, l in
            spans(l).contains { $0.kind == .invalidAddress || $0.kind == .invalidName } ? i + 1 : nil
        }
    }
}

/// Backup copies made before the first save of a session, and their clean-up at start-up.
public enum HostsBackups {
    public enum Cleanup: String, Codable, CaseIterable, Sendable {
        case never, count, ageAndCount
        public var title: String {
            switch self {
            case .never: return L("Never")
            case .count: return L("Keep a number of backups")
            case .ageAndCount: return L("Delete old backups, keep a number")
            }
        }
    }

    public static let prefix = "hosts_", suffix = ".bak"

    public static func name(at date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return prefix + f.string(from: date) + suffix
    }

    public static func isBackupName(_ n: String) -> Bool {
        guard n.hasPrefix(prefix), n.hasSuffix(suffix) else { return false }
        let mid = n.dropFirst(prefix.count).dropLast(suffix.count)
        return mid.count == 15 && mid.enumerated().allSatisfy { i, c in i == 8 ? c == "_" : c.isNumber }
    }

    /// Which backups to delete. Count: keep the newest `keep` (nothing when under 1). Age: delete those older than
    /// `days` but keep the newest `keep` (nothing when days is under 1). Only files named like backups are touched.
    public static func toDelete(_ files: [(name: String, created: Date)], mode: Cleanup, keep: Int, days: Int, now: Date) -> [String] {
        let list = files.filter { isBackupName($0.name) }.sorted { $0.created > $1.created }
        switch mode {
        case .never: return []
        case .count:
            guard keep >= 1 else { return [] }
            return list.dropFirst(keep).map(\.name)
        case .ageAndCount:
            guard days >= 1 else { return [] }
            let limit = now.addingTimeInterval(-Double(days) * 86400)
            return list.dropFirst(max(0, keep)).filter { $0.created < limit }.map(\.name)
        }
    }
}
