import Foundation

/// JSON kept in its own order (Foundation's parser loses the order of keys), with comments and trailing commas
/// allowed (JSONC). Foundation only.
public indirect enum JSONValue: Equatable, Sendable {
    case object([JSONMember])
    case array([JSONValue])
    case string(String)
    case number(String)
    case bool(Bool)
    case null
}

public struct JSONMember: Equatable, Sendable {
    public var key: String
    public var value: JSONValue
}

public enum OrderedJSON {
    public struct Failure: Error, Equatable, Sendable {
        public var line: Int
        public var column: Int
        public var message: String
    }

    public static func parse(_ text: String) throws -> JSONValue {
        var p = Parser(Array(text.utf8))
        p.skip()
        let v = try p.value(depth: 0)
        p.skip()
        if p.i < p.b.count { throw p.fail(L("Unexpected text after the end of the data.")) }
        return v
    }

    struct Parser {
        let b: [UInt8]
        var i = 0
        init(_ b: [UInt8]) { self.b = b; if b.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 } }

        func fail(_ m: String) -> Failure {
            var line = 1, col = 1
            for k in 0..<min(i, b.count) { if b[k] == 10 { line += 1; col = 1 } else { col += 1 } }
            return Failure(line: line, column: col, message: m)
        }

        mutating func skip() {
            while i < b.count {
                let c = b[i]
                if c == 32 || c == 9 || c == 10 || c == 13 { i += 1; continue }
                if c == 47, i + 1 < b.count, b[i + 1] == 47 { while i < b.count && b[i] != 10 { i += 1 }; continue }
                if c == 47, i + 1 < b.count, b[i + 1] == 42 {
                    i += 2
                    while i + 1 < b.count && !(b[i] == 42 && b[i + 1] == 47) { i += 1 }
                    i = min(i + 2, b.count); continue
                }
                break
            }
        }

        mutating func value(depth: Int) throws -> JSONValue {
            guard depth < 512 else { throw fail(L("The data is nested too deeply.")) }
            guard i < b.count else { throw fail(L("The data ends too early.")) }
            switch b[i] {
            case UInt8(ascii: "{"):
                i += 1
                var members: [JSONMember] = []
                skip()
                if i < b.count && b[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
                while true {
                    skip()
                    if i < b.count && b[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
                    guard i < b.count, b[i] == UInt8(ascii: "\"") else { throw fail(L("A name in quotes was expected.")) }
                    let k = try string()
                    skip()
                    guard i < b.count, b[i] == UInt8(ascii: ":") else { throw fail(L("A colon was expected after the name.")) }
                    i += 1
                    skip()
                    members.append(JSONMember(key: k, value: try value(depth: depth + 1)))
                    skip()
                    guard i < b.count else { throw fail(L("The data ends too early.")) }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "}") { i += 1; return .object(members) }
                    throw fail(L("A comma or } was expected."))
                }
            case UInt8(ascii: "["):
                i += 1
                var items: [JSONValue] = []
                while true {
                    skip()
                    if i < b.count && b[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                    items.append(try value(depth: depth + 1))
                    skip()
                    guard i < b.count else { throw fail(L("The data ends too early.")) }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
                    throw fail(L("A comma or ] was expected."))
                }
            case UInt8(ascii: "\""):
                return .string(try string())
            case UInt8(ascii: "t"):
                guard b[i...].starts(with: Array("true".utf8)) else { throw fail(L("Unexpected word.")) }
                i += 4; return .bool(true)
            case UInt8(ascii: "f"):
                guard b[i...].starts(with: Array("false".utf8)) else { throw fail(L("Unexpected word.")) }
                i += 5; return .bool(false)
            case UInt8(ascii: "n"):
                guard b[i...].starts(with: Array("null".utf8)) else { throw fail(L("Unexpected word.")) }
                i += 4; return .null
            default:
                let s = i
                while i < b.count, let c = Optional(b[i]), (c >= 48 && c <= 57) || c == 45 || c == 43 || c == 46 || c == 101 || c == 69 { i += 1 }
                guard i > s, let t = String(bytes: b[s..<i], encoding: .ascii), Double(t) != nil else { throw fail(L("Unexpected character.")) }
                return .number(t)
            }
        }

        mutating func string() throws -> String {
            i += 1
            var out = [UInt8]()
            while i < b.count {
                let c = b[i]
                if c == UInt8(ascii: "\"") { i += 1; return String(decoding: out, as: UTF8.self) }
                if c == UInt8(ascii: "\\") && i + 1 < b.count {
                    let e = b[i + 1]
                    i += 2
                    switch e {
                    case UInt8(ascii: "n"): out.append(10)
                    case UInt8(ascii: "t"): out.append(9)
                    case UInt8(ascii: "r"): out.append(13)
                    case UInt8(ascii: "b"): out.append(8)
                    case UInt8(ascii: "f"): out.append(12)
                    case UInt8(ascii: "u"):
                        guard i + 4 <= b.count, let h = String(bytes: b[i..<(i + 4)], encoding: .ascii), var v = UInt32(h, radix: 16) else { throw fail(L("Bad \\u escape.")) }
                        i += 4
                        if v >= 0xD800 && v < 0xDC00, i + 6 <= b.count, b[i] == 92, b[i + 1] == 117,
                           let h2 = String(bytes: b[(i + 2)..<(i + 6)], encoding: .ascii), let lo = UInt32(h2, radix: 16), lo >= 0xDC00 && lo < 0xE000 {
                            v = 0x10000 + ((v - 0xD800) << 10) + (lo - 0xDC00); i += 6
                        }
                        out.append(contentsOf: Array(String(Unicode.Scalar(v) ?? "\u{FFFD}").utf8))
                    default: out.append(e)
                    }
                    continue
                }
                if c == 10 { throw fail(L("A string isn't closed on its line.")) }
                out.append(c)
                i += 1
            }
            throw fail(L("A string isn't closed."))
        }
    }

    /// Indented text, keys in their own order.
    public static func pretty(_ v: JSONValue, indent: Int = 0) -> String {
        let pad = String(repeating: "  ", count: indent + 1), end = String(repeating: "  ", count: indent)
        switch v {
        case .object(let m):
            if m.isEmpty { return "{}" }
            return "{\n" + m.map { "\(pad)\(quote($0.key)): \(pretty($0.value, indent: indent + 1))" }.joined(separator: ",\n") + "\n\(end)}"
        case .array(let a):
            if a.isEmpty { return "[]" }
            return "[\n" + a.map { "\(pad)\(pretty($0, indent: indent + 1))" }.joined(separator: ",\n") + "\n\(end)]"
        case .string(let s): return quote(s)
        case .number(let n): return n
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        }
    }

    static func quote(_ s: String) -> String {
        var o = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": o += "\\\""
            case "\\": o += "\\\\"
            case "\n": o += "\\n"
            case "\t": o += "\\t"
            case "\r": o += "\\r"
            default: if u.value < 0x20 { o += String(format: "\\u%04x", u.value) } else { o.unicodeScalars.append(u) }
            }
        }
        return o + "\""
    }

    /// A folding tree (`<details>`, no script): the first levels open, a cap on how many values are drawn.
    public static func tree(_ v: JSONValue, limit: Int = 50_000) -> (html: String, shown: Int, total: Int) {
        var shown = 0, total = 0
        func count(_ v: JSONValue) -> Int {
            switch v { case .object(let m): return 1 + m.reduce(0) { $0 + count($1.value) }; case .array(let a): return 1 + a.reduce(0) { $0 + count($1) }; default: return 1 }
        }
        total = count(v)
        func scalarHTML(_ v: JSONValue) -> String {
            switch v {
            case .string(let s): return "<span class=\"s\">\(HTML.escape(quote(s)))</span>"
            case .number(let n): return "<span class=\"n\">\(HTML.escape(n))</span>"
            case .bool(let b): return "<span class=\"c\">\(b)</span>"
            case .null: return "<span class=\"c\">null</span>"
            default: return ""
            }
        }
        func node(_ key: String?, _ v: JSONValue, depth: Int) -> String {
            shown += 1
            let label = key.map { "<span class=\"a\">\(HTML.escape($0))</span>: " } ?? ""
            switch v {
            case .object(let m):
                return container(label, m.map { ($0.key, $0.value) }, "{", "}", depth, count: Lf(L("%d keys"), m.count))
            case .array(let a):
                return container(label, a.enumerated().map { (String($0.offset), $0.element) }, "[", "]", depth, count: Lf(L("%d items"), a.count))
            default:
                return "<div class=\"jrow\">\(label)\(scalarHTML(v))</div>"
            }
        }
        func container(_ label: String, _ kids: [(String, JSONValue)], _ open: String, _ close: String, _ depth: Int, count: String) -> String {
            if kids.isEmpty { return "<div class=\"jrow\">\(label)<span class=\"o\">\(open)\(close)</span></div>" }
            var h = "<details class=\"jnode\"\(depth < 3 ? " open" : "")><summary>\(label)<span class=\"o\">\(open)</span> <span class=\"cnt\">\(HTML.escape(count))</span></summary><div class=\"kids\">"
            for (k, child) in kids {
                if shown >= limit { h += "<div class=\"jrow more\">…</div>"; break }
                h += node(k, child, depth: depth + 1)
            }
            return h + "</div><div class=\"jclose o\">\(close)</div></details>"
        }
        let html = "<div class=\"json hl\">\(node(nil, v, depth: 0))</div>"
        return (html, shown, total)
    }

    public static let css = """
    .json{font:13px/1.5 ui-monospace,SFMono-Regular,Menlo,monospace;padding:12px 16px;min-height:100vh;box-sizing:border-box}
    .json details>summary{cursor:pointer;list-style:none;margin-left:-14px}
    .json details>summary::before{content:"▸";display:inline-block;width:14px;color:var(--ln)}
    .json details[open]>summary::before{content:"▾"}
    .json details[open]>summary .cnt{display:none}
    .json .cnt{color:var(--ln);font-style:italic}
    .json .kids{padding-left:20px;border-left:1px dotted var(--ln);margin-left:2px}
    .json .jrow,.json .jclose{white-space:pre-wrap;overflow-wrap:anywhere}
    .json .jnode{margin-left:14px}.json>.jnode{margin-left:14px}
    """
}

/// CSV and TSV as a table: the delimiter is found from the first lines, quotes follow RFC 4180, number columns
/// are right-aligned, only the first rows are drawn. Foundation only.
public enum CSVTable {
    public static func delimiter(for text: String, fileExtension: String) -> Character {
        if fileExtension == "tsv" || fileExtension == "tab" { return "\t" }
        let sample = text.split(separator: "\n", maxSplits: 30, omittingEmptySubsequences: true).prefix(30)
        var best: Character = ",", bestScore = -1
        for d in [",", ";", "\t", "|"] as [Character] {
            let counts = sample.map { line -> Int in
                var n = 0, quoted = false
                for c in line { if c == "\"" { quoted.toggle() } else if c == d && !quoted { n += 1 } }
                return n
            }
            guard let first = counts.first, first > 0 else { continue }
            let same = counts.filter { $0 == first }.count
            let score = same * 100 + first
            if score > bestScore { best = d; bestScore = score }
        }
        return best
    }

    /// Records (up to `limit`) and how many there are in all.
    public static func parse(_ text: String, delimiter: Character, limit: Int) -> (rows: [[String]], total: Int) {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var total = 0
        var atFieldStart = true
        let chars = Array(text.unicodeScalars)
        let d = delimiter.unicodeScalars.first!
        var i = 0
        func endRow() {
            row.append(field); field = ""
            if !(row.count == 1 && row[0].isEmpty) {
                total += 1
                if rows.count < limit { rows.append(row) }
            }
            row = []
        }
        while i < chars.count {
            let c = chars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" { field.unicodeScalars.append("\""); i += 2; continue }
                    quoted = false; i += 1; continue
                }
                field.unicodeScalars.append(c); i += 1; continue
            }
            if c == "\"" && atFieldStart { quoted = true; atFieldStart = false; i += 1; continue }
            if c == d { row.append(field); field = ""; atFieldStart = true; i += 1; continue }
            if c == "\n" || c == "\r" {
                if c == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
                endRow(); atFieldStart = true; i += 1; continue
            }
            field.unicodeScalars.append(c); atFieldStart = false; i += 1
        }
        if !field.isEmpty || !row.isEmpty { endRow() }
        return (rows, total)
    }

    static func isNumber(_ s: String) -> Bool {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return false }
        for sym in ["%", "$", "€", "£", "¥"] { t = t.replacingOccurrences(of: sym, with: "") }
        t = t.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "\u{00A0}", with: "")
        return Double(t) != nil
    }

    public static func html(_ rows: [[String]], header: Bool) -> String {
        guard !rows.isEmpty else { return "" }
        let width = rows.map(\.count).max() ?? 0
        let body = header ? Array(rows.dropFirst()) : rows
        var numeric: [Bool] = []
        for col in 0..<width {
            let cells = body.compactMap { col < $0.count ? $0[col] : nil }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            numeric.append(!cells.isEmpty && cells.filter(isNumber).count * 10 >= cells.count * 8)
        }
        var h = "<div class=\"csv\"><table>"
        if header {
            h += "<thead><tr><th class=\"rn\"></th>"
            for col in 0..<width { h += "<th\(numeric[col] ? " class=\"num\"" : "")>\(HTML.escape(col < rows[0].count ? rows[0][col] : ""))</th>" }
            h += "</tr></thead>"
        }
        h += "<tbody>"
        for (r, row) in body.enumerated() {
            h += "<tr><td class=\"rn\">\(r + 1)</td>"
            for col in 0..<width { h += "<td\(numeric[col] ? " class=\"num\"" : "")>\(HTML.escape(col < row.count ? row[col] : ""))</td>" }
            h += "</tr>"
        }
        return h + "</tbody></table></div>"
    }

    public static let css = """
    .csv{padding:0;overflow:auto}
    .csv table{border-collapse:separate;border-spacing:0;font:12.5px -apple-system,BlinkMacSystemFont,sans-serif;min-width:100%}
    .csv th,.csv td{border-bottom:1px solid var(--border);border-right:1px solid var(--border);padding:4px 10px;white-space:nowrap;max-width:420px;overflow:hidden;text-overflow:ellipsis;text-align:left}
    .csv thead th{position:sticky;top:0;background:var(--soft);font-weight:600;z-index:1}
    .csv tbody tr:nth-child(2n) td{background:color-mix(in srgb,var(--soft) 55%,transparent)}
    .csv .num{text-align:right;font-variant-numeric:tabular-nums}
    .csv .rn{color:var(--muted);text-align:right;background:var(--soft);font-variant-numeric:tabular-nums;position:sticky;left:0}
    """
}

public enum BinaryText {
    /// Offset, hex bytes and printable characters, 16 bytes a line.
    public static func hexDump(_ data: Data, limit: Int = 64 * 1024) -> String {
        let bytes = [UInt8](data.prefix(limit))
        var out = ""
        out.reserveCapacity(bytes.count * 4 + 64)
        var off = 0
        while off < bytes.count {
            let chunk = bytes[off..<min(off + 16, bytes.count)]
            out += String(format: "%08x  ", off)
            for (k, b) in chunk.enumerated() { out += String(format: "%02x ", b); if k == 7 { out += " " } }
            if chunk.count < 16 { out += String(repeating: "   ", count: 16 - chunk.count) + (chunk.count <= 8 ? " " : "") }
            out += " |"
            for b in chunk { out.unicodeScalars.append(b >= 32 && b < 127 ? Unicode.Scalar(b) : ".") }
            out += "|\n"
            off += 16
        }
        return out
    }

    /// A binary property list as XML text; nil when the data isn't a binary plist.
    public static func plistAsXML(_ data: Data) -> String? {
        guard data.starts(with: Array("bplist".utf8)) else { return nil }
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let xml = try? PropertyListSerialization.data(fromPropertyList: obj, format: .xml, options: 0) else { return nil }
        return String(decoding: xml, as: UTF8.self)
    }

    /// Indented XML; nil when it can't be read as XML.
    public static func prettyXML(_ text: String) -> String? {
        #if canImport(FoundationXML)
        return nil
        #else
        guard let doc = try? XMLDocument(xmlString: text, options: [.nodePreserveAll]) else { return nil }
        return doc.xmlString(options: [.nodePrettyPrint, .nodePreserveAll])
        #endif
    }
}
