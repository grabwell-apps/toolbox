import Compression
import Foundation
import PDFKit

// File Search, round A: ungreedy expressions, several-string and per-line matching, value conversions, rows that
// keep their places, text inside PDF and Office files, journal statistics and reversals, remembered properties.

// MARK: - Regular expressions

public enum RegexText {
    /// The same expression with every quantifier's appetite swapped: `a.*b` takes as little as it can, and a
    /// quantifier that was already lazy (`.*?`) becomes greedy. Possessive ones (`.*+`) stay as they are.
    public static func ungreedy(_ pattern: String) -> String {
        let c = Array(pattern)
        var out = ""
        var i = 0
        var inClass = false
        func quantifierEnd(_ k: Int) -> Int? {
            // `{n}`, `{n,}` or `{n,m}` starting at k; nil when the brace is a plain character.
            guard k < c.count, c[k] == "{" else { return nil }
            var j = k + 1, digits = 0
            while j < c.count, c[j].isNumber { j += 1; digits += 1 }
            guard digits > 0, j < c.count else { return nil }
            if c[j] == "}" { return j }
            guard c[j] == "," else { return nil }
            j += 1
            while j < c.count, c[j].isNumber { j += 1 }
            return j < c.count && c[j] == "}" ? j : nil
        }
        func afterQuantifier() {
            if i < c.count, c[i] == "?" { i += 1; return }   // lazy → greedy
            if i < c.count, c[i] == "+" { out.append("+"); i += 1; return }   // possessive stays
            out.append("?")
        }
        while i < c.count {
            let ch = c[i]
            if ch == "\\" {
                if i + 1 < c.count, c[i + 1] == "Q" {
                    // \Q … \E is literal text.
                    var j = i + 2
                    while j + 1 < c.count, !(c[j] == "\\" && c[j + 1] == "E") { j += 1 }
                    let end = min(c.count, j + 2)
                    out.append(contentsOf: c[i..<end]); i = end; continue
                }
                out.append(ch)
                if i + 1 < c.count { out.append(c[i + 1]) }
                i += 2; continue
            }
            if inClass {
                out.append(ch); i += 1
                if ch == "]" { inClass = false }
                continue
            }
            switch ch {
            case "[":
                inClass = true; out.append(ch); i += 1
                // A `]` right after `[` or `[^` is a member, not the end.
                if i < c.count, c[i] == "^" { out.append("^"); i += 1 }
                if i < c.count, c[i] == "]" { out.append("]"); i += 1 }
            case "(":
                out.append(ch); i += 1
                if i < c.count, c[i] == "?" { out.append("?"); i += 1 }   // group syntax, not a quantifier
            case "*", "+", "?":
                out.append(ch); i += 1
                afterQuantifier()
            case "{":
                if let end = quantifierEnd(i) {
                    out.append(contentsOf: c[i...end]); i = end + 1
                    afterQuantifier()
                } else { out.append(ch); i += 1 }
            default:
                out.append(ch); i += 1
            }
        }
        return out
    }

    /// The expression a term compiles to, with its options (case, dot-all, multi-line, ungreedy).
    public static func compile(_ pattern: String, _ o: TermOptions) -> NSRegularExpression? {
        var r: NSRegularExpression.Options = []
        if !o.match.matchCase { r.insert(.caseInsensitive) }
        if o.dotAll { r.insert(.dotMatchesLineSeparators) }
        if o.multiLine { r.insert(.anchorsMatchLines) }
        return try? NSRegularExpression(pattern: o.ungreedy ? ungreedy(pattern) : pattern, options: r)
    }
}

// MARK: - Value conversions

public enum ValueConvert {
    /// A number read from the start of a text value (`2.5.1` → 2.5, `12px` → 12, `0x1F` → 31 for hex).
    public static func number(_ text: String, _ c: TermOptions.Conversion) -> Double? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if c == .hexNumber {
            var h = Substring(t.lowercased())
            if h.hasPrefix("0x") { h = h.dropFirst(2) } else if h.hasPrefix("#") || h.hasPrefix("$") { h = h.dropFirst() }
            let digits = h.prefix { $0.isHexDigit }
            guard !digits.isEmpty, digits.count <= 16, let v = UInt64(digits, radix: 16) else { return nil }
            return Double(v)
        }
        var end = t.startIndex
        var seenDot = false, seenDigit = false
        if end < t.endIndex, t[end] == "-" || t[end] == "+" { end = t.index(after: end) }
        while end < t.endIndex {
            let ch = t[end]
            if ch.isASCII && ch.isNumber { seenDigit = true } else if ch == "." && !seenDot { seenDot = true } else { break }
            end = t.index(after: end)
        }
        guard seenDigit else { return nil }
        var s = String(t[..<end])
        if s.hasSuffix(".") { s.removeLast() }
        guard let v = Double(s) else { return nil }
        return c == .integer ? v.rounded(.towardZero) : v
    }

    /// A number given by the user for a hex comparison (`0x100`, `ff`) or a plain one.
    public static func wanted(_ value: String, _ c: TermOptions.Conversion) -> String {
        guard c == .hexNumber else { return value }
        // Keep the comparison words and ranges, turn each hex number into decimal.
        func conv(_ s: Substring) -> String {
            let t = s.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { return "" }
            return number(t, .hexNumber).map { String(UInt64($0)) } ?? t
        }
        if let r = value.range(of: "..") { return conv(value[..<r.lowerBound]) + ".." + conv(value[r.upperBound...]) }
        return value.split(separator: ";", omittingEmptySubsequences: false).map(conv).joined(separator: ";")
    }
}

// MARK: - Rows that keep their places

public enum ResultOrder {
    /// `noreorder:`: rows that still match stay where they were; new matches join at the end (in index order).
    public static func keep(_ previous: [UInt32], matching: Set<UInt32>) -> [UInt32] {
        var out = previous.filter { matching.contains($0) }
        let had = Set(out)
        out += matching.subtracting(had).sorted()
        return out
    }
}

// MARK: - Text inside documents

/// Text from PDF files (PDFKit) and from Office Open XML and OpenDocument files (their XML parts read from the ZIP).
/// Apple's iWork files keep their text in a private format: Spotlight's `spotlight:` still finds it.
public enum DocumentText {
    public static let officeExtensions: Set<String> = ["docx", "docm", "dotx", "xlsx", "xlsm", "pptx", "pptm", "ppsx", "odt", "ods", "odp", "ott"]
    public static func handles(_ path: String) -> Bool {
        let e = (path as NSString).pathExtension.lowercased()
        return e == "pdf" || officeExtensions.contains(e)
    }

    public static func text(_ path: String, limit: Int = 32 * 1024 * 1024) -> String? {
        let e = (path as NSString).pathExtension.lowercased()
        if e == "pdf" {
            guard let d = PDFDocument(url: URL(fileURLWithPath: path)), !d.isLocked else { return nil }
            return d.string
        }
        guard officeExtensions.contains(e), let names = ZipDirectory.names(path) else { return nil }
        let parts: [String]
        switch e {
        case "docx", "docm", "dotx":
            parts = ["word/document.xml"] + names.filter { $0.hasPrefix("word/header") || $0.hasPrefix("word/footer") || $0 == "word/footnotes.xml" }.sorted()
        case "xlsx", "xlsm":
            parts = ["xl/sharedStrings.xml"] + names.filter { $0.hasPrefix("xl/worksheets/sheet") }.sorted(by: numbered)
        case "pptx", "pptm", "ppsx":
            parts = names.filter { $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }.sorted(by: numbered)
                + names.filter { $0.hasPrefix("ppt/notesSlides/") && $0.hasSuffix(".xml") }.sorted(by: numbered)
        default:
            parts = ["content.xml"]
        }
        var out: [String] = []
        var total = 0
        for p in parts where names.contains(p) {
            guard let d = ZipDirectory.entry(path, name: p, limit: limit) else { continue }
            let t = xmlText(d)
            total += t.utf8.count
            if !t.isEmpty { out.append(t) }
            if total > limit { break }
        }
        return out.isEmpty && !parts.contains(where: names.contains) ? nil : out.joined(separator: "\n")
    }

    static func numbered(_ a: String, _ b: String) -> Bool { a.compare(b, options: .numeric) == .orderedAscending }

    /// The readable text of an XML part: element text in order, a line break at the end of each paragraph, row or
    /// shared string, tabs where the document has them.
    public static func xmlText(_ d: Data) -> String {
        let s = String(decoding: d, as: UTF8.self)
        var out = ""
        out.reserveCapacity(s.utf8.count / 3)
        var i = s.startIndex
        let lineEnds: Set<String> = ["w:p", "a:p", "text:p", "text:h", "si", "row", "x:row", "p:txBody", "table:table-row", "text:list-item"]
        while i < s.endIndex {
            if s[i] == "<" {
                guard let close = s[i...].firstIndex(of: ">") else { break }
                let tag = s[s.index(after: i)..<close]
                var name = tag.split(whereSeparator: { $0 == " " || $0 == "/" || $0 == "\t" || $0 == "\n" }).first.map(String.init) ?? ""
                if tag.hasPrefix("/") { name = String(tag.dropFirst()).split(separator: " ").first.map(String.init) ?? "" ; if lineEnds.contains(name) { out.append("\n") } }
                else if ["w:tab", "text:tab", "a:tab"].contains(name) { out.append("\t") }
                else if ["w:br", "a:br", "text:line-break", "w:cr"].contains(name) { out.append("\n") }
                else if name == "text:s" { out.append(" ") }
                else if name == "c" || name == "x:c" || name == "table:table-cell" { if !out.isEmpty && !out.hasSuffix("\n") && !out.hasSuffix("\t") { out.append("\t") } }
                i = s.index(after: close)
                continue
            }
            let next = s[i...].firstIndex(of: "<") ?? s.endIndex
            out.append(entities(s[i..<next]))
            i = next
        }
        // Spreadsheet cells hold numbers or indexes into the shared strings: keep them, they are values people search.
        return out.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func entities(_ s: Substring) -> String {
        guard s.contains("&") else { return String(s) }
        var t = String(s)
        for (k, v) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#10;", "\n"), ("&#9;", "\t")] { t = t.replacingOccurrences(of: k, with: v) }
        // Numeric references.
        while let r = t.range(of: "&#[xX]?[0-9a-fA-F]+;", options: .regularExpression) {
            let body = t[r].dropFirst(2).dropLast()
            let v = body.first == "x" || body.first == "X" ? UInt32(body.dropFirst(), radix: 16) : UInt32(body)
            t.replaceSubrange(r, with: v.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? "")
        }
        return t.replacingOccurrences(of: "&amp;", with: "&")
    }
}

extension ZipDirectory {
    /// One member's bytes (stored or deflated members; others give nil).
    public static func entry(_ path: String, name wanted: String, limit: Int = 64 * 1024 * 1024) -> Data? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd(), size >= 22 else { return nil }
        let tail = min(size, 65_557)
        try? h.seek(toOffset: size - tail)
        let end = [UInt8](h.readData(ofLength: Int(tail)))
        var eocd = -1
        var k = end.count - 22
        while k >= 0 { if end[k] == 0x50 && end[k + 1] == 0x4B && end[k + 2] == 0x05 && end[k + 3] == 0x06 { eocd = k; break }; k -= 1 }
        guard eocd >= 0 else { return nil }
        func u16(_ a: [UInt8], _ o: Int) -> Int { Int(a[o]) | Int(a[o + 1]) << 8 }
        func u32(_ a: [UInt8], _ o: Int) -> Int { u16(a, o) | u16(a, o + 2) << 16 }
        let cdSize = u32(end, eocd + 12), cdOffset = u32(end, eocd + 16)
        guard cdOffset + cdSize <= Int(size), cdSize < 64 * 1024 * 1024 else { return nil }
        try? h.seek(toOffset: UInt64(cdOffset))
        let cd = [UInt8](h.readData(ofLength: cdSize))
        var p = 0
        while p + 46 <= cd.count {
            guard cd[p] == 0x50, cd[p + 1] == 0x4B, cd[p + 2] == 0x01, cd[p + 3] == 0x02 else { return nil }
            let method = u16(cd, p + 10), packed = u32(cd, p + 20), plain = u32(cd, p + 24)
            let nameLen = u16(cd, p + 28), extra = u16(cd, p + 30), comment = u16(cd, p + 32), local = u32(cd, p + 42)
            guard p + 46 + nameLen <= cd.count else { return nil }
            let name = String(decoding: cd[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            if name == wanted {
                guard plain <= limit, packed <= limit else { return nil }
                try? h.seek(toOffset: UInt64(local))
                let lh = [UInt8](h.readData(ofLength: 30))
                guard lh.count == 30, lh[0] == 0x50, lh[1] == 0x4B, lh[2] == 0x03, lh[3] == 0x04 else { return nil }
                try? h.seek(toOffset: UInt64(local + 30 + u16(lh, 26) + u16(lh, 28)))
                let raw = h.readData(ofLength: packed)
                guard raw.count == packed else { return nil }
                if method == 0 { return raw }
                guard method == 8 else { return nil }
                return inflate(raw, size: plain)
            }
            p += 46 + nameLen + extra + comment
        }
        return nil
    }

    /// Raw deflate (as ZIP stores it) through the system's Compression library.
    static func inflate(_ d: Data, size: Int) -> Data? {
        if size == 0 { return Data() }
        var out = Data(count: size)
        let n = out.withUnsafeMutableBytes { dst in
            d.withUnsafeBytes { src in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, size,
                                          src.bindMemory(to: UInt8.self).baseAddress!, d.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n == size ? out : (n > 0 ? out.prefix(n) : nil)
    }
}

// MARK: - Journal statistics and reversals

extension ChangeJournal {
    public struct Statistics: Equatable, Sendable {
        public var total = 0
        public var byAction: [Action: Int] = [:]
        /// The busiest folders, most changes first (at most 5).
        public var folders: [(path: String, count: Int)] = []
        /// Changes per day, oldest first (the days that have any).
        public var days: [(day: Date, count: Int)] = []
        public var bytesCreated: Int64 = 0
        public var first: Date?
        public var last: Date?
        public static func == (a: Statistics, b: Statistics) -> Bool {
            a.total == b.total && a.byAction == b.byAction && a.folders.map(\.path) == b.folders.map(\.path) && a.days.map(\.count) == b.days.map(\.count)
        }
    }

    public func statistics(calendar: Calendar = .current) -> Statistics {
        var s = Statistics()
        var folders: [String: Int] = [:], days: [Date: Int] = [:]
        for e in entries {
            s.total += 1
            s.byAction[e.action, default: 0] += 1
            folders[(e.path as NSString).deletingLastPathComponent, default: 0] += 1
            days[calendar.startOfDay(for: e.date), default: 0] += 1
            if e.action == .created { s.bytesCreated += e.size }
            s.first = Swift.min(s.first ?? e.date, e.date); s.last = Swift.max(s.last ?? e.date, e.date)
        }
        s.folders = folders.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(5).map { ($0.key, $0.value) }
        s.days = days.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        return s
    }

    public enum Reversal: Equatable, Sendable {
        /// Move `from` back to `to`.
        case ready(from: String, to: String)
        /// Only renames and moves can be put back.
        case notAMove
        /// The item is no longer where the change put it.
        case gone
        /// Something else now has the old name.
        case occupied
    }

    /// What putting a rename or move back would do (checked against the disk through `exists`).
    public static func reversal(_ e: Entry, exists: (String) -> Bool) -> Reversal {
        guard e.action == .renamed || e.action == .moved, let now = e.newPath else { return .notAMove }
        guard exists(now) else { return .gone }
        guard !exists(e.path) else { return .occupied }
        return .ready(from: now, to: e.path)
    }
}

// MARK: - Remembered properties (property index and content index)

/// Settings › File Search › Index properties: slow properties (and, if chosen, file text) read once in the background
/// and remembered per file version, so searching and sorting by them is quick.
public struct PropertyIndexSettings: Codable, Equatable, Sendable {
    public var on = false
    /// Function names (`width`, `pages`, `artist` …).
    public var properties: [String] = []
    /// Only items inside these folders (empty = everything indexed).
    public var includeFolders: [String] = []
    public var excludeFolders: [String] = []
    /// Files larger than this (bytes) are skipped.
    public var maxFileSize: Int64 = 500_000_000
    /// Cloud files whose data isn't on this Mac are skipped, so gathering never downloads them.
    public var skipCloud = true
    /// Remember the text of files too, so `content:` answers at once.
    public var content = false
    /// Files larger than this (bytes) aren't read for text.
    public var contentMaxFileSize: Int64 = 2_000_000
    /// The remembered text stops growing at this size (megabytes).
    public var contentLimitMB = 200
    public init() {}

    /// Properties worth remembering (read from each file; hashes and content have their own switches).
    public static var candidates: [SearchFunctions.Function] {
        SearchFunctions.all.filter { $0.source == .disk && !["content", "utf8content", "binarycontent", "hexcontent", "allcontent", "exists", "running"].contains($0.canonical) }
    }

    /// Does this item belong in the property index?
    public func wants(_ path: String, isFolder: Bool, size: Int64) -> Bool {
        if isFolder && !path.hasSuffix(".app") { return false }
        if !isFolder && size > maxFileSize { return false }
        func inside(_ f: String) -> Bool { let f = f.hasSuffix("/") ? String(f.dropLast()) : f; return path == f || path.hasPrefix(f + "/") }
        if !includeFolders.isEmpty && !includeFolders.contains(where: inside) { return false }
        return !excludeFolders.contains(where: inside)
    }

    public func wantsContent(_ path: String, isFolder: Bool, size: Int64) -> Bool {
        content && !isFolder && size <= contentMaxFileSize && wants(path, isFolder: isFolder, size: size)
    }
}

/// The remembered values. Each file's values hold the size and modification date they were read at, so a changed
/// file is read again. Text is kept apart from the other values and stops at its limit.
public final class PropertyStore: @unchecked Sendable {
    public struct Record: Codable, Equatable, Sendable {
        public var size: Int64
        public var modified: Double
        public var values: [String: PropertyValue] = [:]
        /// Properties read that had no value for this file.
        public var none: [String] = []
    }
    struct ContentRecord: Codable { var size: Int64; var modified: Double; var text: String }

    private var records: [String: Record] = [:]
    private var contents: [String: ContentRecord] = [:]
    private var contentBytes = 0
    public var contentLimit = 200 * 1024 * 1024
    private let lock = NSLock()
    public private(set) var changed = false
    public init() {}

    public var count: Int { lock.lock(); defer { lock.unlock() }; return records.count }
    public var contentCount: Int { lock.lock(); defer { lock.unlock() }; return contents.count }
    public var contentSize: Int { lock.lock(); defer { lock.unlock() }; return contentBytes }
    public var isContentFull: Bool { contentSize >= contentLimit }

    /// nil = not remembered (or the file changed since); `.some(nil)` = remembered as having no value.
    public func value(_ name: String, path: String, size: Int64, modified: Double) -> PropertyValue?? {
        lock.lock(); defer { lock.unlock() }
        guard let r = records[path], r.size == size, r.modified == modified else { return nil }
        if let v = r.values[name] { return .some(v) }
        if r.none.contains(name) { return .some(nil) }
        return nil
    }

    public func text(path: String, size: Int64, modified: Double) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let r = contents[path], r.size == size, r.modified == modified else { return nil }
        return r.text
    }

    /// Is this file's set of properties (and text, when asked) already up to date?
    public func isCurrent(_ path: String, size: Int64, modified: Double, properties: [String], content: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if !properties.isEmpty {
            guard let r = records[path], r.size == size, r.modified == modified,
                  properties.allSatisfy({ r.values[$0] != nil || r.none.contains($0) }) else { return false }
        }
        if content { guard let c = contents[path], c.size == size, c.modified == modified else { return contentBytes >= contentLimit } }
        return true
    }

    public func remember(_ path: String, size: Int64, modified: Double, values: [String: PropertyValue?]) {
        lock.lock(); defer { lock.unlock() }
        var r = records[path].flatMap { $0.size == size && $0.modified == modified ? $0 : nil } ?? Record(size: size, modified: modified)
        for (k, v) in values {
            if let v { r.values[k] = v; r.none.removeAll { $0 == k } } else { r.values[k] = nil; if !r.none.contains(k) { r.none.append(k) } }
        }
        records[path] = r
        changed = true
    }

    /// Returns false when the text limit is reached (nothing more is kept).
    @discardableResult
    public func rememberText(_ path: String, size: Int64, modified: Double, text: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let old = contents[path] { contentBytes -= old.text.utf8.count }
        let n = text.utf8.count
        guard contentBytes + n <= contentLimit else { contents[path] = nil; return false }
        contents[path] = ContentRecord(size: size, modified: modified, text: text)
        contentBytes += n
        changed = true
        return true
    }

    /// Forgets files that are gone and properties no longer chosen.
    public func prune(keep: (String) -> Bool, properties: Set<String>, content: Bool) {
        lock.lock(); defer { lock.unlock() }
        for (p, r) in records {
            if !keep(p) { records[p] = nil; changed = true; continue }
            if r.values.keys.contains(where: { !properties.contains($0) }) || r.none.contains(where: { !properties.contains($0) }) {
                var r = r
                r.values = r.values.filter { properties.contains($0.key) }; r.none = r.none.filter(properties.contains)
                records[p] = r.values.isEmpty && r.none.isEmpty ? nil : r
                changed = true
            }
        }
        if !content { if !contents.isEmpty { contents = [:]; contentBytes = 0; changed = true } }
        else {
            for (p, c) in contents where !keep(p) { contents[p] = nil; contentBytes -= c.text.utf8.count; changed = true }
        }
    }

    public func clear() { lock.lock(); records = [:]; contents = [:]; contentBytes = 0; changed = true; lock.unlock() }

    // Saved as two files: values (small) and text (large, read only when content is remembered).
    public func save(values url: URL, text textURL: URL) throws {
        lock.lock()
        let r = records, c = contents
        changed = false
        lock.unlock()
        try JSONEncoder().encode(r).write(to: url, options: .atomic)
        if c.isEmpty { try? FileManager.default.removeItem(at: textURL) } else { try JSONEncoder().encode(c).write(to: textURL, options: .atomic) }
    }

    public func load(values url: URL, text textURL: URL?) {
        let r = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
        let c = textURL.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: ContentRecord].self, from: $0) } ?? [:]
        lock.lock()
        records = r; contents = c; contentBytes = c.values.reduce(0) { $0 + $1.text.utf8.count }; changed = false
        lock.unlock()
    }
}

/// Cloud placeholder files (their data lives online): reading them would start a download.
public enum CloudPlaceholder {
    public static func isDataless(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return st.st_flags & 0x4000_0000 != 0   // SF_DATALESS
    }
}

// MARK: - Deleted dates

/// When an item went to the Trash: the Trash keeps the date each item was added to it (Finder's Date Added there).
/// Items inside a trashed folder share that folder's date. Items outside a Trash have no deleted date.
public enum TrashDates {
    /// The trashed item holding `path` (the Trash's direct child), or nil when the path isn't in a Trash.
    public static func trashedItem(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let k = parts.firstIndex(where: { $0 == ".Trash" || $0 == ".Trashes" }) else { return nil }
        // ~/.Trash/<item> or /Volumes/X/.Trashes/<uid>/<item>
        let depth = parts[k] == ".Trashes" ? k + 2 : k + 1
        guard parts.count > depth else { return nil }
        return parts[...depth].joined(separator: "/")
    }

    public static func deleted(_ path: String) -> Date? {
        guard let item = trashedItem(path) else { return nil }
        let u = URL(fileURLWithPath: item)
        return (try? u.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate
    }
}

// MARK: - Bookmark folders

/// Bookmark folders: names are unique (ignoring case); deleting a folder deletes the bookmarks filed in it.
extension SearchLibrary {
    public var bookmarkFolders: [String] {
        var seen = Set<String>(), out: [String] = []
        for b in bookmarks { let g = b.groupName; if !g.isEmpty, seen.insert(g.lowercased()).inserted { out.append(g) } }
        return out
    }

    public enum FolderProblem: Equatable, Sendable { case empty, taken }

    public func folderNameProblem(_ name: String, renaming old: String? = nil) -> FolderProblem? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return .empty }
        if bookmarkFolders.contains(where: { $0.lowercased() == n.lowercased() && $0 != old }) { return .taken }
        return nil
    }

    public mutating func renameBookmarkFolder(_ old: String, to new: String) {
        let n = new.trimmingCharacters(in: .whitespaces)
        for k in bookmarks.indices where bookmarks[k].groupName == old { bookmarks[k].group = n }
    }

    /// Deletes a folder and the bookmarks in it; returns how many bookmarks went.
    @discardableResult
    public mutating func deleteBookmarkFolder(_ name: String) -> Int {
        let before = bookmarks.count
        bookmarks.removeAll { $0.groupName == name }
        return before - bookmarks.count
    }

    /// The bookmarks as the menu and sidebar show them: top-level ones in order, then each folder with its own.
    public var bookmarkTree: (top: [SearchBookmark], folders: [(name: String, items: [SearchBookmark])]) {
        let top = bookmarks.filter { $0.groupName.isEmpty }
        let folders = bookmarkFolders.map { f in (f, bookmarks.filter { $0.groupName == f }) }
        return (top, folders)
    }
}
