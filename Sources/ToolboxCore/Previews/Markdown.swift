import Foundation

/// Where a picture in a Markdown document comes from, decided by the caller (it may read files).
public enum PictureOutcome: Equatable, Sendable {
    /// Use this address (a `cid:` attachment or a `data:` address).
    case embed(String)
    case remote, missing, outside, notPicture, off
    /// The picture is inside another app's private folder: not read (macOS reports such reads as data access).
    case privateFolder
}

/// Our own Markdown renderer: GitHub-flavoured Markdown (tables, task lists, strikethrough, autolinks, footnotes)
/// plus the extras the previews offer (alerts, admonitions, definition lists, wiki links, highlight, sub- and
/// superscript, mentions, hashtags, emoji, math, front matter, heading anchors, a table of contents).
/// Foundation only; compiled into the extensions too.
public struct MarkdownRenderer {
    public var options: MarkdownOptions
    public var settings: PreviewSettings
    public var showFrontMatter: Bool
    public var picture: (String) -> PictureOutcome
    public var links: LinkBook
    public private(set) var notes: [String] = []
    public private(set) var headings: [(level: Int, id: String, text: String)] = []
    public private(set) var hasMath = false
    /// A Mermaid block was drawn (the page needs `Mermaid.css`).
    public private(set) var usesMermaid = false

    var refs: [String: (String, String?)] = [:]
    var footnoteDefs: [String: [Block]] = [:]
    var footnoteOrder: [String] = []
    var usedIDs: [String: Int] = [:]

    public init(options: MarkdownOptions, settings: PreviewSettings, showFrontMatter: Bool, base: URL?,
                picture: @escaping (String) -> PictureOutcome) {
        self.options = options; self.settings = settings; self.showFrontMatter = showFrontMatter
        self.picture = picture; self.links = LinkBook(base: base)
    }

    indirect enum Block {
        case heading(Int, String)
        case paragraph(String)
        case code(String, String)
        case quote([Block])
        case alert(String, [Block])
        case admonition(String, String, [Block])
        case list(Bool, Int, Bool, [Item])
        case table([String], [String], [[String]])
        case rule
        case html(String)
        case math(String)
        case definitions([(String, [[Block]])])
        case frontMatter(String)
    }
    struct Item { var task: Bool?; var blocks: [Block] }

    mutating func note(_ s: String) { if !notes.contains(s) { notes.append(s) } }

    // MARK: Entry

    /// The document's HTML (an `<article>`, with the table of contents beside it when there is one).
    public mutating func render(_ source: String) -> String {
        var lines = source.components(separatedBy: "\n").map(expandLeadingTabs)
        var blocks: [Block] = []
        // Front matter.
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { let t = $0.trimmingCharacters(in: .whitespaces); return t == "---" || t == "..." }) {
            let yaml = lines[1..<end].joined(separator: "\n")
            if showFrontMatter { blocks.append(.frontMatter(yaml)) }
            lines.removeSubrange(0...end)
        }
        blocks += parseBlocks(lines)
        if options.tildeConflict {
            note(L("Single ~ is set for both strikethrough and subscript: ~text~ is shown as subscript. Change one of them in Settings."))
        }
        var body = blocks.map { renderBlock($0, tight: false) }.joined(separator: "\n")
        if options.footnotes && !footnoteOrder.isEmpty {
            body += "<section class=\"footnotes\"><hr><ol>"
            for id in footnoteOrder {
                let inner = (footnoteDefs[id] ?? []).map { renderBlock($0, tight: false) }.joined()
                body += "<li id=\"fn-\(HTML.escape(id))\">\(inner) <a class=\"back\" href=\"#fnref-\(HTML.escape(id))\" aria-label=\"\(HTML.escape(L("Back to the text")))\">↩︎</a></li>"
            }
            body += "</ol></section>"
        }
        var page = "<article class=\"md\">\(body)</article>"
        if options.tableOfContents && headings.count >= 3 {
            var toc = "<nav class=\"toc\"><p>\(HTML.escape(L("Contents")))</p><ul>"
            let top = headings.map(\.level).min() ?? 1
            for h in headings where h.level <= top + 2 {
                toc += "<li class=\"lv\(h.level - top)\"><a href=\"#\(HTML.escape(h.id))\">\(HTML.escape(h.text))</a></li>"
            }
            toc += "</ul></nav>"
            page = toc + page
        }
        return "<div class=\"mdwrap\">\(page)</div>"
    }

    // MARK: Lines

    func expandLeadingTabs(_ l: String) -> String {
        guard l.hasPrefix("\t") || l.hasPrefix(" \t") || l.hasPrefix("  \t") || l.hasPrefix("   \t") else { return l }
        var col = 0
        var out = ""
        var rest = Substring(l)
        while let c = rest.first, c == " " || c == "\t" {
            if c == "\t" { let n = 4 - col % 4; out += String(repeating: " ", count: n); col += n } else { out += " "; col += 1 }
            rest = rest.dropFirst()
        }
        return out + rest
    }

    func indent(_ l: String) -> Int { var n = 0; for c in l { if c == " " { n += 1 } else { break } }; return n }
    func blank(_ l: String) -> Bool { isBlankLine(l) }
    func strip(_ l: String, _ n: Int) -> String { String(l.dropFirst(min(n, indent(l)))) }
    func trim(_ l: String) -> String { l.trimmingCharacters(in: .whitespaces) }

    func fence(_ body: String) -> (Character, Int, String)? {
        guard let c = body.first, c == "`" || c == "~" else { return nil }
        let n = body.prefix { $0 == c }.count
        guard n >= 3 else { return nil }
        let info = trim(String(body.dropFirst(n)))
        if c == "`" && info.contains("`") { return nil }
        return (c, n, info)
    }

    func atx(_ body: String) -> (Int, String)? {
        let n = body.prefix { $0 == "#" }.count
        guard n >= 1 && n <= 6 else { return nil }
        let rest = body.dropFirst(n)
        guard rest.isEmpty || rest.first == " " || rest.first == "\t" else { return nil }
        var t = trim(String(rest))
        // Closing hashes.
        if let r = t.range(of: "\\s+#+$", options: .regularExpression) { t = String(t[..<r.lowerBound]) } else if t.allSatisfy({ $0 == "#" }) { t = "" }
        return (n, t)
    }

    func isRule(_ body: String) -> Bool {
        let t = body.filter { $0 != " " && $0 != "\t" }
        guard t.count >= 3, let c = t.first, c == "-" || c == "*" || c == "_" else { return false }
        return t.allSatisfy { $0 == c }
    }

    func setext(_ l: String) -> Int? {
        let t = trim(l)
        guard !t.isEmpty, indent(l) < 4 else { return nil }
        if t.allSatisfy({ $0 == "=" }) { return 1 }
        if t.allSatisfy({ $0 == "-" }) { return 2 }
        return nil
    }

    struct Marker { var ordered: Bool; var start: Int; var char: Character; var width: Int; var emptyAfter: Bool }

    func marker(_ body: String) -> Marker? {
        guard let c = body.first else { return nil }
        if c == "-" || c == "*" || c == "+" {
            let rest = body.dropFirst()
            if rest.isEmpty { return Marker(ordered: false, start: 1, char: c, width: 2, emptyAfter: true) }
            guard rest.first == " " || rest.first == "\t" else { return nil }
            let spaces = min(4, rest.prefix { $0 == " " }.count)
            let content = rest.dropFirst(spaces)
            return Marker(ordered: false, start: 1, char: c, width: 1 + (spaces >= 4 || content.isEmpty ? 1 : spaces), emptyAfter: content.isEmpty)
        }
        let digits = body.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 9 else { return nil }
        let after = body.dropFirst(digits.count)
        guard let d = after.first, d == "." || d == ")" else { return nil }
        let rest = after.dropFirst()
        if rest.isEmpty { return Marker(ordered: true, start: Int(digits) ?? 1, char: d, width: digits.count + 2, emptyAfter: true) }
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let spaces = min(4, rest.prefix { $0 == " " }.count)
        let content = rest.dropFirst(spaces)
        return Marker(ordered: true, start: Int(digits) ?? 1, char: d, width: digits.count + 1 + (spaces >= 4 || content.isEmpty ? 1 : spaces), emptyAfter: content.isEmpty)
    }

    static let blockTags: Set<String> = ["address", "article", "aside", "blockquote", "body", "center", "details", "dialog", "dd", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "html", "iframe", "legend", "li", "main", "nav", "ol", "p", "picture", "pre", "script", "section", "style", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul", "video", "audio", "svg", "img", "br", "a", "span", "kbd", "sub", "sup", "b", "i", "em", "strong", "source", "noscript", "object", "embed", "textarea", "title", "meta", "link"]

    func htmlStart(_ body: String) -> Bool {
        guard body.hasPrefix("<") else { return false }
        if body.hasPrefix("<!--") || body.hasPrefix("<?") || body.hasPrefix("<!") { return true }
        var s = body.dropFirst()
        if s.first == "/" { s = s.dropFirst() }
        let name = s.prefix { $0.isLetter || $0.isNumber }.lowercased()
        guard !name.isEmpty, MarkdownRenderer.blockTags.contains(name) else { return false }
        let after = s.dropFirst(name.count).first
        return after == nil || after == " " || after == ">" || after == "/"
    }

    func startsBlock(_ l: String) -> Bool {
        let ind = indent(l)
        guard ind < 4 else { return false }
        let b = String(l.dropFirst(ind))
        if fence(b) != nil || atx(b) != nil || isRule(b) || b.hasPrefix(">") || htmlStart(b) { return true }
        if let m = marker(b), !m.emptyAfter, !m.ordered || m.start == 1 { return true }
        if options.math && b.hasPrefix("$$") { return true }
        if options.admonitions && (b.hasPrefix("!!! ") || b.hasPrefix("??? ")) { return true }
        return false
    }

    func alertKind(_ t: String) -> String? {
        let kinds = ["[!NOTE]": "note", "[!TIP]": "tip", "[!IMPORTANT]": "important", "[!WARNING]": "warning", "[!CAUTION]": "caution"]
        return kinds[t.uppercased()]
    }

    func splitRow(_ l: String) -> [String] {
        var t = trim(l)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        var cells: [String] = []
        var cur = ""
        var inCode = false
        var prev: Character = " "
        for c in t {
            if c == "`" { inCode.toggle() }
            if c == "|" && !inCode && prev != "\\" { cells.append(trim(cur)); cur = "" } else if c == "|" && prev == "\\" { cur.removeLast(); cur.append(c) } else { cur.append(c) }
            prev = c
        }
        cells.append(trim(cur))
        return cells
    }

    func delimiterRow(_ l: String) -> [String]? {
        let t = trim(l)
        guard t.contains("-"), t.allSatisfy({ "|:- \t".contains($0) }) else { return nil }
        let cells = splitRow(t)
        var aligns: [String] = []
        for c in cells {
            guard !c.isEmpty, c.contains("-") else { return nil }
            let left = c.hasPrefix(":"), right = c.hasSuffix(":")
            aligns.append(left && right ? "center" : right ? "right" : left ? "left" : "")
        }
        return aligns
    }

    // MARK: Blocks

    mutating func parseBlocks(_ lines: [String]) -> [Block] {
        var out: [Block] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if blank(line) { i += 1; continue }
            let ind = indent(line)
            if ind >= 4 {
                var buf: [String] = []
                while i < lines.count && (indent(lines[i]) >= 4 || blank(lines[i])) { buf.append(strip(lines[i], 4)); i += 1 }
                while let l = buf.last, blank(l) { buf.removeLast() }
                out.append(.code("", buf.joined(separator: "\n")))
                continue
            }
            let body = String(line.dropFirst(ind))
            if let (fc, fn, info) = fence(body) {
                var buf: [String] = []
                i += 1
                while i < lines.count {
                    let l = lines[i]
                    let lb = trim(l)
                    if indent(l) < 4, lb.first == fc, lb.prefix(while: { $0 == fc }).count >= fn, lb.allSatisfy({ $0 == fc }) { i += 1; break }
                    buf.append(strip(l, ind))
                    i += 1
                }
                out.append(.code(info, buf.joined(separator: "\n")))
                continue
            }
            if options.math && body.hasPrefix("$$") {
                let rest = String(body.dropFirst(2))
                if let r = rest.range(of: "$$") {
                    out.append(.math(String(rest[..<r.lowerBound]))); i += 1; continue
                }
                var buf = [rest]
                i += 1
                while i < lines.count {
                    let l = lines[i]
                    if let r = l.range(of: "$$") { buf.append(String(l[..<r.lowerBound])); i += 1; break }
                    buf.append(l); i += 1
                }
                out.append(.math(buf.joined(separator: "\n")))
                continue
            }
            if let (level, text) = atx(body) { out.append(.heading(level, text)); i += 1; continue }
            if isRule(body) { out.append(.rule); i += 1; continue }
            if body.hasPrefix(">") {
                var buf: [String] = []
                while i < lines.count {
                    let l = lines[i]
                    let li = indent(l)
                    let lb = l.dropFirst(li)
                    if li < 4 && lb.hasPrefix(">") {
                        var x = lb.dropFirst()
                        if x.hasPrefix(" ") { x = x.dropFirst() }
                        buf.append(String(x)); i += 1
                    } else if !blank(l), let last = buf.last, !blank(last), !startsBlock(l) {
                        buf.append(l); i += 1
                    } else { break }
                }
                if options.alerts, let first = buf.first, let kind = alertKind(trim(first)) {
                    out.append(.alert(kind, parseBlocks(Array(buf.dropFirst()))))
                } else {
                    out.append(.quote(parseBlocks(buf)))
                }
                continue
            }
            if options.admonitions && (body.hasPrefix("!!! ") || body.hasPrefix("??? ")) {
                var rest = trim(String(body.dropFirst(4)))
                if rest.hasPrefix("+") { rest = trim(String(rest.dropFirst())) }
                var kind = rest, title = ""
                if let q = rest.firstIndex(of: "\"") {
                    kind = trim(String(rest[..<q]))
                    title = String(rest[rest.index(after: q)...]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                }
                kind = kind.split(separator: " ").first.map(String.init)?.lowercased() ?? "note"
                if title.isEmpty && !rest.contains("\"") { title = kind.prefix(1).uppercased() + kind.dropFirst() }
                i += 1
                var buf: [String] = []
                while i < lines.count {
                    let l = lines[i]
                    if blank(l) {
                        var k = i
                        while k < lines.count && blank(lines[k]) { k += 1 }
                        if k < lines.count && indent(lines[k]) >= 4 { buf.append(""); i += 1; continue }
                        break
                    }
                    if indent(l) >= 4 { buf.append(strip(l, 4)); i += 1 } else { break }
                }
                out.append(.admonition(kind, title, parseBlocks(buf)))
                continue
            }
            if let m = marker(body) {
                out.append(parseList(lines, &i, first: m))
                continue
            }
            if htmlStart(body) {
                var buf: [String] = []
                while i < lines.count && !blank(lines[i]) { buf.append(lines[i]); i += 1 }
                out.append(.html(buf.joined(separator: "\n")))
                continue
            }
            if options.footnotes, body.hasPrefix("[^"), let close = body.firstIndex(of: "]"),
               body[body.index(after: close)...].hasPrefix(":") {
                let id = String(body[body.index(body.startIndex, offsetBy: 2)..<close])
                var buf = [trim(String(body[body.index(close, offsetBy: 2)...]))]
                i += 1
                while i < lines.count {
                    let l = lines[i]
                    if blank(l) {
                        var k = i
                        while k < lines.count && blank(lines[k]) { k += 1 }
                        if k < lines.count && indent(lines[k]) >= 4 { buf.append(""); i += 1; continue }
                        break
                    }
                    if indent(l) >= 4 { buf.append(strip(l, 4)); i += 1 } else if !startsBlock(l), let last = buf.last, !blank(last) { buf.append(trim(l)); i += 1 } else { break }
                }
                footnoteDefs[id] = parseBlocks(buf)
                continue
            }
            if body.hasPrefix("["), !body.hasPrefix("[^"),
               let m = body.range(of: #"^\[([^\]]+)\]:[ \t]*<?([^\s>]+)>?(?:[ \t]+["'(](.*)["')])?[ \t]*$"#, options: .regularExpression) {
                let def = String(body[m])
                if let close = def.firstIndex(of: "]") {
                    let label = String(def[def.index(after: def.startIndex)..<close]).lowercased()
                    let rest = trim(String(def[def.index(close, offsetBy: 2)...]))
                    var parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
                    var url = parts.isEmpty ? "" : parts.removeFirst()
                    url = url.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
                    let title = parts.first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"'() ")) }
                    if refs[label] == nil { refs[label] = (url, title) }
                }
                i += 1
                continue
            }
            if options.tables && body.contains("|") && i + 1 < lines.count, let aligns = delimiterRow(lines[i + 1]) {
                let header = splitRow(body)
                if header.count == aligns.count {
                    i += 2
                    var rows: [[String]] = []
                    while i < lines.count && !blank(lines[i]) && !startsBlock(lines[i]) {
                        var r = splitRow(lines[i])
                        if r.count < header.count { r += Array(repeating: "", count: header.count - r.count) }
                        rows.append(Array(r.prefix(header.count)))
                        i += 1
                    }
                    out.append(.table(header, aligns, rows))
                    continue
                }
            }
            // Paragraph, setext heading or definition list.
            var para = [body]
            i += 1
            var done = false
            while i < lines.count {
                let l = lines[i]
                if blank(l) { break }
                if let level = setext(l) {
                    out.append(.heading(level, para.joined(separator: "\n"))); para = []; i += 1; done = true; break
                }
                if options.definitionLists && para.count == 1 && indent(l) < 4 && l.dropFirst(indent(l)).hasPrefix(": ") {
                    out.append(parseDefinitions(lines, &i, term: para[0])); para = []; done = true; break
                }
                if startsBlock(l) { break }
                para.append(String(l.drop { $0 == " " }))
                i += 1
            }
            _ = done
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))) }
        }
        return out
    }

    mutating func parseDefinitions(_ lines: [String], _ i: inout Int, term first: String) -> Block {
        var items: [(String, [[Block]])] = []
        var term = first
        while true {
            var defs: [[Block]] = []
            while i < lines.count, indent(lines[i]) < 4, lines[i].dropFirst(indent(lines[i])).hasPrefix(": ") {
                var buf = [String(lines[i].dropFirst(indent(lines[i]) + 2))]
                i += 1
                while i < lines.count && !blank(lines[i]) && indent(lines[i]) >= 2 && !lines[i].dropFirst(indent(lines[i])).hasPrefix(": ") {
                    buf.append(strip(lines[i], 4)); i += 1
                }
                defs.append(parseBlocks(buf))
            }
            items.append((term, defs))
            var k = i
            while k < lines.count && blank(lines[k]) { k += 1 }
            if k + 1 < lines.count, !blank(lines[k]), !startsBlock(lines[k]), lines[k + 1].drop(while: { $0 == " " }).hasPrefix(": ") {
                term = trim(lines[k]); i = k + 1; continue
            }
            break
        }
        return .definitions(items)
    }

    mutating func parseList(_ lines: [String], _ i: inout Int, first: Marker) -> Block {
        var items: [Item] = []
        var loose = false
        while i < lines.count {
            let l = lines[i]
            let li = indent(l)
            guard li < 4, let m = marker(String(l.dropFirst(li))), m.ordered == first.ordered, m.char == first.char else { break }
            let contentIndent = li + m.width
            var buf = [m.emptyAfter ? "" : String(l.dropFirst(min(contentIndent, l.count)))]
            i += 1
            var sawBlank = false
            while i < lines.count {
                let n = lines[i]
                if blank(n) { buf.append(""); sawBlank = true; i += 1; continue }
                let ni = indent(n)
                if ni >= contentIndent { buf.append(String(n.dropFirst(contentIndent))); i += 1; continue }
                if ni < 4, marker(String(n.dropFirst(ni))) != nil { break }
                if !sawBlank, let last = buf.last, !blank(last), !startsBlock(n) { buf.append(String(n.drop { $0 == " " })); i += 1; continue }
                break
            }
            var trailing = false
            while let last = buf.last, blank(last), buf.count > 1 { buf.removeLast(); trailing = true }
            if buf.count > 1, let idx = buf.firstIndex(where: isBlankLine), idx + 1 < buf.count, indent(buf[idx + 1]) < 2 {
                // A blank line between two blocks of one item makes the list loose (not one inside a nested list).
                loose = true
            }
            var task: Bool?
            if options.taskLists, let f = buf.first {
                if f.hasPrefix("[ ] ") || f == "[ ]" { task = false; buf[0] = String(f.dropFirst(min(4, f.count))) }
                else if f.hasPrefix("[x] ") || f.hasPrefix("[X] ") || f == "[x]" || f == "[X]" { task = true; buf[0] = String(f.dropFirst(min(4, f.count))) }
            }
            items.append(Item(task: task, blocks: parseBlocks(buf)))
            if trailing, i < lines.count, let nm = marker(String(lines[i].dropFirst(indent(lines[i])))), nm.ordered == first.ordered, nm.char == first.char, indent(lines[i]) < 4 { loose = true }
            if trailing && (i >= lines.count || marker(String(lines[i].dropFirst(indent(lines[i])))) == nil) { break }
        }
        return .list(first.ordered, first.start, !loose, items)
    }

    // MARK: Rendering blocks

    mutating func renderBlock(_ b: Block, tight: Bool) -> String {
        switch b {
        case .heading(let level, let text):
            let html = inline(text)
            let plain = HTMLFilter.text(html)
            var id = slug(plain)
            if let n = usedIDs[id] { usedIDs[id] = n + 1; id += "-\(n)" } else { usedIDs[id] = 1 }
            headings.append((level, id, plain))
            let anchor = options.headingAnchors ? " id=\"\(HTML.escape(id))\"" : ""
            return "<h\(level)\(anchor)>\(html)</h\(level)>"
        case .paragraph(let text):
            let html = inline(text)
            return tight ? html : "<p>\(html)</p>"
        case .code(let info, let text):
            return codeBlock(info, text)
        case .quote(let blocks):
            return "<blockquote>" + blocks.map { renderBlock($0, tight: false) }.joined(separator: "\n") + "</blockquote>"
        case .alert(let kind, let blocks):
            let titles = ["note": L("Note"), "tip": L("Tip"), "important": L("Important"), "warning": L("Warning"), "caution": L("Caution")]
            let icons = ["note": "ⓘ", "tip": "💡", "important": "❗", "warning": "⚠️", "caution": "⛔"]
            return "<div class=\"alert \(kind)\"><p class=\"alert-title\">\(icons[kind] ?? "") \(HTML.escape(titles[kind] ?? kind))</p>" + blocks.map { renderBlock($0, tight: false) }.joined() + "</div>"
        case .admonition(let kind, let title, let blocks):
            let k = kind.filter { $0.isLetter || $0 == "-" }
            return "<div class=\"admonition \(k)\">" + (title.isEmpty ? "" : "<p class=\"admonition-title\">\(inline(title))</p>") + blocks.map { renderBlock($0, tight: false) }.joined() + "</div>"
        case .list(let ordered, let start, let isTight, let items):
            let tag = ordered ? "ol" : "ul"
            let startAttr = ordered && start != 1 ? " start=\"\(start)\"" : ""
            let isTaskList = items.contains { $0.task != nil }
            var h = "<\(tag)\(startAttr)\(isTaskList ? " class=\"tasks\"" : "")>"
            for it in items {
                var inner = it.blocks.map { renderBlock($0, tight: isTight) }.joined(separator: isTight ? "\n" : "")
                if let t = it.task {
                    let box = "<input type=\"checkbox\" disabled\(t ? " checked" : "")> "
                    if inner.hasPrefix("<p>") { inner = "<p>" + box + inner.dropFirst(3) } else { inner = box + inner }
                    h += "<li class=\"task\">\(inner)</li>"
                } else {
                    h += "<li>\(inner)</li>"
                }
            }
            return h + "</\(tag)>"
        case .table(let header, let aligns, let rows):
            func cell(_ tag: String, _ text: String, _ k: Int) -> String {
                let a = k < aligns.count && !aligns[k].isEmpty ? " style=\"text-align:\(aligns[k])\"" : ""
                return "<\(tag)\(a)>\(inline(text))</\(tag)>"
            }
            var h = "<div class=\"tablewrap\"><table><thead><tr>"
            for (k, c) in header.enumerated() { h += cell("th", c, k) }
            h += "</tr></thead><tbody>"
            for r in rows {
                h += "<tr>"
                for (k, c) in r.enumerated() { h += cell("td", c, k) }
                h += "</tr>"
            }
            return h + "</tbody></table></div>"
        case .rule:
            return "<hr>"
        case .html(let raw):
            return filterHTML(raw)
        case .math(let tex):
            hasMath = true
            return "<div class=\"math\">\(TeXMath.mathML(tex, display: true))</div>"
        case .definitions(let items):
            var h = "<dl>"
            for (term, defs) in items {
                h += "<dt>\(inline(term))</dt>"
                for d in defs { h += "<dd>" + d.map { renderBlock($0, tight: d.count == 1) }.joined() + "</dd>" }
            }
            return h + "</dl>"
        case .frontMatter(let yaml):
            if settings.markdown.frontMatterAsTable, let node = SimpleYAML.parse(yaml) {
                return "<div class=\"frontmatter\">\(SimpleYAML.html(node))</div>"
            }
            return codeBlock("yaml", yaml)
        }
    }

    func slug(_ s: String) -> String {
        var out = ""
        for c in s.lowercased() {
            if c.isLetter || c.isNumber || c == "-" || c == "_" { out.append(c) } else if c == " " { out.append("-") }
        }
        return out.isEmpty ? "section" : out
    }

    mutating func filterHTML(_ raw: String) -> String {
        if !options.rawHTML {
            let text = HTMLFilter.process(raw, allowRaw: false, tagFilter: true, rewrite: { _, _, v in v })
            if text.contains(where: { !$0.isWhitespace }) { return "<p>\(text)</p>" }
            return ""
        }
        var me = self
        let out = HTMLFilter.process(raw, allowRaw: true, tagFilter: options.tagFilter) { tag, attr, value in
            if attr == "src" || attr == "srcset" || attr == "poster" || attr == "background" || attr == "data" {
                if tag == "img" || tag == "source" {
                    switch me.resolvePicture(value) { case .embed(let s): return s; default: return nil }
                }
                return nil
            }
            if attr == "href" || attr == "xlink:href" { return me.links.href(value, allowData: true) }
            return nil
        }
        self = me
        return out
    }

    mutating func resolvePicture(_ src: String) -> PictureOutcome {
        let r = picture(src)
        switch r {
        case .remote: note(L("Pictures from the internet aren't loaded in previews."))
        case .off: note(L("Pictures aren't shown: Local pictures is off in Settings › Previews."))
        case .outside: note(L("Only pictures in the document's folder (or folders inside it) are shown."))
        case .missing: note(L("Some pictures couldn't be found."))
        case .notPicture: note(L("Some linked files aren't pictures and aren't shown."))
        case .privateFolder: note(L("Pictures inside another app's private folder aren't read by previews."))
        case .embed: break
        }
        return r
    }

    mutating func codeBlock(_ info: String, _ text: String) -> String {
        let lang = info.split(separator: " ").first.map { String($0).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "{}.")) } ?? ""
        if lang == "math" && options.math {
            hasMath = true
            return "<div class=\"math\">\(TeXMath.mathML(text, display: true))</div>"
        }
        if lang == "mermaid" {
            if let svg = Mermaid.svg(text) { usesMermaid = true; return "<div class=\"mermaid\">\(svg)</div>" }
            note(Mermaid.sourceNote(text))
        }
        let language = options.codeColours && !lang.isEmpty ? SyntaxLanguages.lookup(lang) : nil
        let lines = SyntaxHighlighter.htmlLines(text, language: language)
        var cls = language != nil ? "code hl" : "code"
        if options.codeLineNumbers { cls += " ln" }
        if options.codeWrapColumn > 0 { cls += " wrapcol" }
        let tab = options.codeTabWidth > 0 ? options.codeTabWidth : 8
        let wrap = options.codeWrapColumn > 0 ? ";--wrap:\(options.codeWrapColumn)ch" : ""
        let label = lang.isEmpty ? "" : " data-lang=\"\(HTML.escape(lang))\""
        return "<pre class=\"\(cls)\"\(label) style=\"tab-size:\(tab)\(wrap)\"><code>" + lines.enumerated().map { "<span class=\"l\" data-n=\"\($0.offset + 1)\">\($0.element)</span>" }.joined(separator: "\n") + "</code></pre>"
    }

    // MARK: Inline

    enum Piece { case text(String), html(String), delim(Unicode.Scalar, Int, Bool, Bool) }

    static func isPunct(_ c: Unicode.Scalar) -> Bool { c.properties.generalCategory.isPunctuationOrSymbol }
    static func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\n" || c == "\t" || c == "\r" || c.properties.isWhitespace }
    static func isAlnum(_ c: Unicode.Scalar) -> Bool { c.properties.isAlphabetic || c.properties.numericType != nil }

    func matchBracket(_ s: [Unicode.Scalar], _ open: Int) -> Int? {
        var depth = 0, k = open
        while k < s.count {
            let c = s[k]
            if c == "\\" { k += 2; continue }
            if c == "`" {
                var n = 0
                while k + n < s.count && s[k + n] == "`" { n += 1 }
                var m = k + n
                var closed = false
                while m < s.count { if s[m] == "`" { var r = 0; while m + r < s.count && s[m + r] == "`" { r += 1 }; if r == n { m += r; closed = true; break }; m += r } else { m += 1 } }
                k = closed ? m : k + n
                continue
            }
            if c == "[" { depth += 1 } else if c == "]" { depth -= 1; if depth == 0 { return k } }
            k += 1
        }
        return nil
    }

    /// `(dest "title")` starting at `from` (the "("): destination, title and the index after ")".
    func linkTail(_ s: [Unicode.Scalar], _ from: Int) -> (String, String?, Int)? {
        guard from < s.count, s[from] == "(" else { return nil }
        var k = from + 1
        while k < s.count && (s[k] == " " || s[k] == "\n") { k += 1 }
        var dest = ""
        if k < s.count && s[k] == "<" {
            k += 1
            while k < s.count && s[k] != ">" && s[k] != "\n" { dest.unicodeScalars.append(s[k]); k += 1 }
            guard k < s.count, s[k] == ">" else { return nil }
            k += 1
        } else {
            var depth = 0
            while k < s.count && !MarkdownRenderer.isSpace(s[k]) {
                if s[k] == "\\" && k + 1 < s.count { dest.unicodeScalars.append(s[k + 1]); k += 2; continue }
                if s[k] == "(" { depth += 1 }
                if s[k] == ")" { if depth == 0 { break }; depth -= 1 }
                dest.unicodeScalars.append(s[k]); k += 1
            }
        }
        while k < s.count && (s[k] == " " || s[k] == "\n") { k += 1 }
        var title: String?
        if k < s.count && (s[k] == "\"" || s[k] == "'" || s[k] == "(") {
            let close: Unicode.Scalar = s[k] == "(" ? ")" : s[k]
            k += 1
            var t = ""
            while k < s.count && s[k] != close { if s[k] == "\\" && k + 1 < s.count { k += 1 }; t.unicodeScalars.append(s[k]); k += 1 }
            guard k < s.count else { return nil }
            k += 1
            title = t
            while k < s.count && (s[k] == " " || s[k] == "\n") { k += 1 }
        }
        guard k < s.count, s[k] == ")" else { return nil }
        return (dest, title, k + 1)
    }

    static func string(_ s: [Unicode.Scalar], _ a: Int, _ b: Int) -> String { String(String.UnicodeScalarView(s[a..<b])) }

    public mutating func inline(_ src: String) -> String {
        let s = Array(src.unicodeScalars)
        var pieces: [Piece] = []
        var buf = String.UnicodeScalarView()
        func flush() { if !buf.isEmpty { pieces.append(.text(String(buf))); buf = String.UnicodeScalarView() } }
        func boundaryBefore(_ k: Int) -> Bool { k == 0 || MarkdownRenderer.isSpace(s[k - 1]) || "([{\"'*_~".unicodeScalars.contains(s[k - 1]) }
        var i = 0
        let smart = options.smartPunctuation
        while i < s.count {
            let c = s[i]
            // Escapes and hard breaks.
            if c == "\\" && i + 1 < s.count {
                let n = s[i + 1]
                if n == "\n" { flush(); pieces.append(.html("<br>\n")); i += 2; continue }
                if n.value < 128 && MarkdownRenderer.isPunct(n) { buf.append(n); i += 2; continue }
            }
            if c == "`" {
                var n = 0
                while i + n < s.count && s[i + n] == "`" { n += 1 }
                var m = i + n
                var end = -1
                while m < s.count {
                    if s[m] == "`" { var r = 0; while m + r < s.count && s[m + r] == "`" { r += 1 }; if r == n { end = m; break }; m += r } else { m += 1 }
                }
                if end >= 0 {
                    var code = MarkdownRenderer.string(s, i + n, end).replacingOccurrences(of: "\n", with: " ")
                    if code.hasPrefix(" ") && code.hasSuffix(" ") && code.count > 2 && code.contains(where: { $0 != " " }) { code = String(code.dropFirst().dropLast()) }
                    flush(); pieces.append(.html("<code>\(HTML.escape(code))</code>"))
                    i = end + n; continue
                }
                buf.append(contentsOf: String(repeating: "`", count: n).unicodeScalars); i += n; continue
            }
            if c == "\n" {
                var spaces = 0
                while let last = buf.last, last == " " { buf.removeLast(); spaces += 1 }
                flush()
                if spaces >= 2 || options.hardBreaks { pieces.append(.html("<br>\n")) } else { pieces.append(.text(options.noSoftBreaks ? " " : "\n")) }
                i += 1; continue
            }
            if c == "*" || c == "_" || c == "~" || c == "=" {
                var n = 0
                while i + n < s.count && s[i + n] == c { n += 1 }
                let usable: Bool
                switch c {
                case "=": usable = options.highlight && n == 2
                case "~": usable = n <= 2 && (options.strikethrough != .off || options.subSuperscript)
                default: usable = true
                }
                if !usable { buf.append(contentsOf: String(repeating: String(c), count: n).unicodeScalars); i += n; continue }
                let before: Unicode.Scalar = i > 0 ? s[i - 1] : " "
                let after: Unicode.Scalar = i + n < s.count ? s[i + n] : " "
                let left = !MarkdownRenderer.isSpace(after) && (!MarkdownRenderer.isPunct(after) || MarkdownRenderer.isSpace(before) || MarkdownRenderer.isPunct(before))
                let right = !MarkdownRenderer.isSpace(before) && (!MarkdownRenderer.isPunct(before) || MarkdownRenderer.isSpace(after) || MarkdownRenderer.isPunct(after))
                var canOpen = left, canClose = right
                if c == "_" { canOpen = left && (!right || MarkdownRenderer.isPunct(before)); canClose = right && (!left || MarkdownRenderer.isPunct(after)) }
                flush(); pieces.append(.delim(c, n, canOpen, canClose))
                i += n; continue
            }
            if c == "^" && options.subSuperscript {
                var m = i + 1
                while m < s.count && s[m] != "^" && !MarkdownRenderer.isSpace(s[m]) { m += 1 }
                if m < s.count && s[m] == "^" && m > i + 1 {
                    flush(); pieces.append(.html("<sup>\(inline(MarkdownRenderer.string(s, i + 1, m)))</sup>")); i = m + 1; continue
                }
            }
            if c == "!" && i + 1 < s.count && s[i + 1] == "[", let close = matchBracket(s, i + 1) {
                let alt = HTMLFilter.text(inline(MarkdownRenderer.string(s, i + 2, close)))
                var dest: String?, title: String?, next = close + 1
                if let (d, t, e) = linkTail(s, close + 1) { dest = d; title = t; next = e }
                else if let (d, t, e) = refAfter(s, close, label: MarkdownRenderer.string(s, i + 2, close)) { dest = d; title = t; next = e }
                if let dest {
                    flush()
                    let t = title.map { " title=\"\(HTML.escape($0))\"" } ?? ""
                    switch resolvePicture(dest) {
                    case .embed(let src): pieces.append(.html("<img src=\"\(HTML.escape(src))\" alt=\"\(HTML.escape(alt))\"\(t)>"))
                    case .remote: pieces.append(.html("<span class=\"noimg\" title=\"\(HTML.escape(dest))\">🖼 \(HTML.escape(alt.isEmpty ? L("Picture from the internet") : alt))</span>"))
                    case .missing: pieces.append(.html("<span class=\"noimg broken\" title=\"\(HTML.escape(dest))\">🖼 \(HTML.escape(Lf(L("Not found: %@"), dest)))</span>"))
                    default: pieces.append(.html("<span class=\"noimg\" title=\"\(HTML.escape(dest))\">🖼 \(HTML.escape(alt.isEmpty ? dest : alt))</span>"))
                    }
                    i = next; continue
                }
            }
            if c == "[" {
                // Footnote reference.
                if options.footnotes && i + 1 < s.count && s[i + 1] == "^", let close = matchBracket(s, i) {
                    let id = MarkdownRenderer.string(s, i + 2, close)
                    if footnoteDefs[id] != nil {
                        if !footnoteOrder.contains(id) { footnoteOrder.append(id) }
                        let n = (footnoteOrder.firstIndex(of: id) ?? 0) + 1
                        flush(); pieces.append(.html("<sup class=\"fnref\"><a href=\"#fn-\(HTML.escape(id))\" id=\"fnref-\(HTML.escape(id))\">\(n)</a></sup>"))
                        i = close + 1; continue
                    }
                }
                // Wiki link.
                if options.wikiLinks && i + 1 < s.count && s[i + 1] == "[" {
                    var m = i + 2
                    while m + 1 < s.count && !(s[m] == "]" && s[m + 1] == "]") && s[m] != "\n" { m += 1 }
                    if m + 1 < s.count && s[m] == "]" {
                        let inner = MarkdownRenderer.string(s, i + 2, m)
                        let parts = inner.split(separator: "|", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
                        let page = parts.first ?? inner
                        let text = parts.count > 1 ? parts[1] : page
                        let target = (page as NSString).pathExtension.isEmpty ? page + ".md" : page
                        flush()
                        if let href = links.href(target.replacingOccurrences(of: " ", with: "%20")) {
                            pieces.append(.html("<a class=\"wiki\" href=\"\(HTML.escape(href))\">\(HTML.escape(text))</a>"))
                        } else { pieces.append(.text(text)) }
                        i = m + 2; continue
                    }
                }
                if let close = matchBracket(s, i) {
                    let label = MarkdownRenderer.string(s, i + 1, close)
                    var dest: String?, title: String?, next = close + 1
                    if let (d, t, e) = linkTail(s, close + 1) { dest = d; title = t; next = e }
                    else if let (d, t, e) = refAfter(s, close, label: label) { dest = d; title = t; next = e }
                    if let dest {
                        flush()
                        let text = inline(label)
                        if let href = links.href(dest) {
                            let t = title.map { " title=\"\(HTML.escape($0))\"" } ?? ""
                            pieces.append(.html("<a href=\"\(HTML.escape(href))\"\(t)>\(text)</a>"))
                        } else { pieces.append(.html(text)) }
                        i = next; continue
                    }
                }
            }
            if c == "<" {
                var m = i + 1
                while m < s.count && s[m] != ">" && s[m] != "<" && s[m] != "\n" { m += 1 }
                if m < s.count && s[m] == ">" {
                    let inner = MarkdownRenderer.string(s, i + 1, m)
                    if !inner.contains(" ") && (inner.contains("://") || inner.lowercased().hasPrefix("mailto:")) {
                        flush()
                        if let href = links.href(inner) { pieces.append(.html("<a href=\"\(HTML.escape(href))\">\(HTML.escape(inner))</a>")) } else { pieces.append(.text(inner)) }
                        i = m + 1; continue
                    }
                    if !inner.contains(" ") && inner.contains("@") && inner.contains(".") && !inner.hasPrefix("/") {
                        flush(); pieces.append(.html("<a href=\"mailto:\(HTML.escape(inner))\">\(HTML.escape(inner))</a>")); i = m + 1; continue
                    }
                    if let f = inner.unicodeScalars.first, f.properties.isAlphabetic || f == "/" || f == "!" {
                        // Raw inline HTML: a script or style element is removed with its content.
                        let name = inner.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased()
                        var end = m + 1
                        if (name == "script" || name == "style") && !inner.hasPrefix("/") {
                            let closeTag = Array("</\(name)".unicodeScalars)
                            var k = m + 1
                            while k < s.count && !SyntaxHighlighter.at(s, k, closeTag, true) { k += 1 }
                            while k < s.count && s[k] != ">" { k += 1 }
                            end = min(k + 1, s.count)
                        }
                        flush()
                        pieces.append(.html(filterHTML(MarkdownRenderer.string(s, i, end)).replacingOccurrences(of: "<p>", with: "").replacingOccurrences(of: "</p>", with: "")))
                        i = end; continue
                    }
                }
            }
            if c == "$" && options.math && i + 1 < s.count && s[i + 1] != " " && s[i + 1] != "$" {
                var m = i + 1
                while m < s.count && s[m] != "$" && s[m] != "\n" { if s[m] == "\\" { m += 1 }; m += 1 }
                if m < s.count && s[m] == "$" && s[m - 1] != " " && !(m + 1 < s.count && MarkdownRenderer.isAlnum(s[m + 1]) && s[m + 1].value < 128 && (s[m + 1] >= "0" && s[m + 1] <= "9")) {
                    hasMath = true
                    flush(); pieces.append(.html(TeXMath.mathML(MarkdownRenderer.string(s, i + 1, m), display: false)))
                    i = m + 1; continue
                }
            }
            if c == "&" {
                var m = i + 1
                while m < s.count && m < i + 10 && (MarkdownRenderer.isAlnum(s[m]) || s[m] == "#") { m += 1 }
                if m < s.count && s[m] == ";" && m > i + 1 { flush(); pieces.append(.html(MarkdownRenderer.string(s, i, m + 1))); i = m + 1; continue }
            }
            if c == "@" && options.mentions && (i == 0 || !MarkdownRenderer.isAlnum(s[i - 1])) && i + 1 < s.count && MarkdownRenderer.isAlnum(s[i + 1]) {
                var m = i + 1
                while m < s.count && (MarkdownRenderer.isAlnum(s[m]) || s[m] == "-") && s[m].value < 128 { m += 1 }
                let user = MarkdownRenderer.string(s, i + 1, m)
                flush(); pieces.append(.html("<a class=\"mention\" href=\"https://github.com/\(HTML.escape(user))\">@\(HTML.escape(user))</a>"))
                i = m; continue
            }
            if c == "#" && options.hashtags && (i == 0 || MarkdownRenderer.isSpace(s[i - 1])) && i + 1 < s.count && s[i + 1].properties.isAlphabetic {
                var m = i + 1
                while m < s.count && (MarkdownRenderer.isAlnum(s[m]) || s[m] == "-" || s[m] == "_" || s[m] == "/") { m += 1 }
                let tag = MarkdownRenderer.string(s, i + 1, m)
                flush(); pieces.append(.html("<span class=\"hashtag\">#\(HTML.escape(tag))</span>"))
                i = m; continue
            }
            if c == ":" && options.emoji == .glyphs && i + 2 < s.count {
                var m = i + 1
                while m < s.count && m < i + 40 && (s[m].value < 128 && (MarkdownRenderer.isAlnum(s[m]) || s[m] == "_" || s[m] == "+" || s[m] == "-")) { m += 1 }
                if m < s.count && s[m] == ":" && m > i + 1, let glyph = Emoji.table[MarkdownRenderer.string(s, i + 1, m)] {
                    buf.append(contentsOf: glyph.unicodeScalars); i = m + 1; continue
                }
            }
            if options.autolinks && boundaryBefore(i) && (c == "h" || c == "w" || c == "H" || c == "W") {
                let rest = MarkdownRenderer.string(s, i, min(s.count, i + 8)).lowercased()
                if rest.hasPrefix("http://") || rest.hasPrefix("https://") || rest.hasPrefix("www.") {
                    var m = i
                    while m < s.count && !MarkdownRenderer.isSpace(s[m]) && s[m] != "<" { m += 1 }
                    // Trailing punctuation and an unbalanced ")" stay outside the link.
                    while m > i && ".,:;!?\"'*_~".unicodeScalars.contains(s[m - 1]) { m -= 1 }
                    var url = MarkdownRenderer.string(s, i, m)
                    while url.hasSuffix(")") && url.filter({ $0 == ")" }).count > url.filter({ $0 == "(" }).count { url.removeLast(); m -= 1 }
                    if url.count > 4 {
                        let href = url.lowercased().hasPrefix("www.") ? "http://" + url : url
                        flush(); pieces.append(.html("<a href=\"\(HTML.escape(href))\">\(HTML.escape(url))</a>"))
                        i = m; continue
                    }
                }
            }
            if options.autolinks && MarkdownRenderer.isAlnum(c) && boundaryBefore(i) {
                // An e-mail address: only when the word has an @ in it.
                var m = i
                var at = -1
                while m < s.count && !MarkdownRenderer.isSpace(s[m]) && s[m] != "<" { if s[m] == "@" { at = m }; m += 1 }
                if at > i {
                    let word = MarkdownRenderer.string(s, i, m)
                    if let r = word.range(of: #"^[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+"#, options: .regularExpression) {
                        var mail = String(word[r])
                        while mail.hasSuffix(".") || mail.hasSuffix("-") { mail.removeLast() }
                        flush(); pieces.append(.html("<a href=\"mailto:\(HTML.escape(mail))\">\(HTML.escape(mail))</a>"))
                        i += mail.unicodeScalars.count; continue
                    }
                }
            }
            if smart {
                if c == "-" && i + 1 < s.count && s[i + 1] == "-" {
                    if i + 2 < s.count && s[i + 2] == "-" { buf.append("\u{2014}"); i += 3 } else { buf.append("\u{2013}"); i += 2 }
                    continue
                }
                if c == "." && i + 2 < s.count && s[i + 1] == "." && s[i + 2] == "." { buf.append("\u{2026}"); i += 3; continue }
                if c == "\"" || c == "'" {
                    let prev: Unicode.Scalar? = buf.last ?? (i > 0 ? s[i - 1] : nil)
                    let opening = prev == nil || MarkdownRenderer.isSpace(prev!) || "([{\u{2014}\u{2013}-".unicodeScalars.contains(prev!)
                    if c == "\"" { buf.append(opening ? "\u{201C}" : "\u{201D}") } else { buf.append(opening ? "\u{2018}" : "\u{2019}") }
                    i += 1; continue
                }
            }
            buf.append(c)
            i += 1
        }
        flush()
        processEmphasis(&pieces)
        var out = ""
        for p in pieces {
            switch p {
            case .text(let t): out += HTML.escape(t)
            case .html(let h): out += h
            case .delim(let c, let n, _, _): out += String(repeating: String(c), count: n)
            }
        }
        return out
    }

    func refAfter(_ s: [Unicode.Scalar], _ close: Int, label: String) -> (String, String?, Int)? {
        // [text][ref], [text][] or [text].
        if close + 1 < s.count && s[close + 1] == "[", let c2 = matchBracket(s, close + 1) {
            var ref = MarkdownRenderer.string(s, close + 2, c2)
            if ref.isEmpty { ref = label }
            if let r = refs[ref.lowercased()] { return (r.0, r.1, c2 + 1) }
            return nil
        }
        if let r = refs[label.lowercased()] { return (r.0, r.1, close + 1) }
        return nil
    }

    func emphasisTags(_ c: Unicode.Scalar, _ on: Int, _ cn: Int) -> (Int, String, String)? {
        switch c {
        case "*", "_":
            return on >= 2 && cn >= 2 ? (2, "<strong>", "</strong>") : (1, "<em>", "</em>")
        case "~":
            if on >= 2 && cn >= 2 { return options.strikethrough != .off ? (2, "<del>", "</del>") : nil }
            if on == 1 && cn == 1 {
                if options.subSuperscript { return (1, "<sub>", "</sub>") }
                if options.strikethrough == .single { return (1, "<del>", "</del>") }
            }
            return nil
        case "=":
            return on >= 2 && cn >= 2 ? (2, "<mark>", "</mark>") : nil
        default: return nil
        }
    }

    func processEmphasis(_ p: inout [Piece]) {
        var ci = 0
        while ci < p.count {
            guard case let .delim(cc, cn, _, canClose) = p[ci], canClose, cn > 0 else { ci += 1; continue }
            var found = -1
            var k = ci - 1
            while k >= 0 {
                if case let .delim(oc, on, canOpen, _) = p[k], oc == cc, canOpen, on > 0, emphasisTags(cc, on, cn) != nil { found = k; break }
                k -= 1
            }
            guard found >= 0, case let .delim(_, on, oo, oc2) = p[found], let (use, open, close) = emphasisTags(cc, on, cn),
                  case let .delim(_, _, co, cc2) = p[ci] else { ci += 1; continue }
            p[found] = .delim(cc, on - use, oo, oc2)
            p[ci] = .delim(cc, cn - use, co, cc2)
            if found + 1 < ci {
                for m in (found + 1)..<ci { if case let .delim(c, n, _, _) = p[m] { p[m] = .text(String(repeating: String(c), count: n)) } }
            }
            p.insert(.html(close), at: ci)
            p.insert(.html(open), at: found + 1)
            ci += 2
        }
    }

    // MARK: Style

    public static func css(_ o: MarkdownOptions) -> String {
        let width = o.contentWidth > 0 ? o.contentWidth : 860
        return """
        .mdwrap{display:flex;justify-content:center}
        article.md{box-sizing:border-box;width:100%;max-width:\(width + 64)px;padding:24px 32px 40px;font-size:\(o.baseFontSize)px;line-height:1.6;overflow-wrap:break-word}
        .md h1,.md h2{border-bottom:1px solid var(--border);padding-bottom:.3em}
        .md h1{font-size:2em;margin:.67em 0 .6em}.md h2{font-size:1.5em;margin:1.4em 0 .6em}.md h3{font-size:1.25em;margin:1.2em 0 .5em}
        .md h4,.md h5,.md h6{margin:1em 0 .4em}
        .md p,.md ul,.md ol,.md dl,.md table,.md blockquote,.md pre{margin:0 0 1em}
        .md img{max-width:100%}
        .md blockquote{padding:0 1em;color:var(--muted);border-left:.25em solid var(--border)}
        .md code{font:.88em ui-monospace,SFMono-Regular,Menlo,monospace;background:var(--soft);padding:.15em .35em;border-radius:5px}
        .md pre.code{background:var(--soft);border-radius:8px;padding:12px 14px;overflow:auto;font:13px/1.45 ui-monospace,SFMono-Regular,Menlo,monospace}
        .md pre.code code{background:none;padding:0;font:inherit}
        .md pre.code .l{display:block;min-height:1.45em}
        .md pre.ln .l::before{content:attr(data-n);display:inline-block;width:2.5em;margin-right:1em;text-align:right;color:var(--ln,var(--muted));user-select:none}
        .md pre.wrapcol .l{white-space:pre-wrap;max-width:var(--wrap)}
        .md .tablewrap{overflow:auto;margin-bottom:1em}
        .md table{border-collapse:collapse}
        .md th,.md td{border:1px solid var(--border);padding:6px 13px}
        .md tr:nth-child(2n) td{background:var(--soft)}
        .md hr{border:0;border-top:2px solid var(--border);margin:1.5em 0}
        .md mark{background:var(--mark);color:inherit;padding:0 .1em}
        .md ul.tasks{list-style:none;padding-left:1.4em}
        .md li.task input{margin:0 .4em 0 -1.3em;vertical-align:middle}
        .md .alert{border-left:.25em solid;padding:.4em 1em;margin:0 0 1em;border-radius:0 6px 6px 0}
        .md .alert-title{font-weight:600;margin:.2em 0 .4em}
        .md .alert.note{border-color:#0969da;background:rgba(9,105,218,.07)}.md .alert.tip{border-color:#1a7f37;background:rgba(26,127,55,.07)}
        .md .alert.important{border-color:#8250df;background:rgba(130,80,223,.07)}.md .alert.warning{border-color:#9a6700;background:rgba(154,103,0,.08)}
        .md .alert.caution{border-color:#cf222e;background:rgba(207,34,46,.07)}
        .md .admonition{border:1px solid var(--border);border-left:.3em solid #448aff;border-radius:6px;padding:0 1em;margin:0 0 1em}
        .md .admonition-title{font-weight:600;margin:.5em 0}
        .md .admonition.warning,.md .admonition.caution,.md .admonition.attention{border-left-color:#ff9100}
        .md .admonition.danger,.md .admonition.error,.md .admonition.failure,.md .admonition.bug{border-left-color:#ff1744}
        .md .admonition.tip,.md .admonition.hint,.md .admonition.success{border-left-color:#00c853}
        .md dt{font-weight:600}.md dd{margin:0 0 .6em 1.5em}
        .md .noimg{display:inline-block;border:1px dashed var(--border);border-radius:6px;padding:2px 8px;color:var(--muted);font-size:.9em}
        .md .noimg.broken{border-color:#cf222e}
        .md .hashtag{color:var(--link);background:var(--soft);border-radius:4px;padding:0 .25em}
        .md .footnotes{font-size:.9em;color:var(--muted)}
        .md .footnotes .back{text-decoration:none}
        .md .math{overflow-x:auto;margin:0 0 1em}
        .md math{font-size:1.1em}
        .md .frontmatter table{font-size:.9em;margin-bottom:1.2em}
        .md .frontmatter th{text-align:left;vertical-align:top}
        .md h1:target,.md h2:target,.md h3:target,.md h4:target{scroll-margin-top:12px}
        nav.toc{display:none}
        @media (min-width:1080px){nav.toc{display:block;position:sticky;top:0;align-self:flex-start;max-height:100vh;overflow:auto;width:220px;flex:none;padding:28px 0 0 16px;font-size:13px}
          nav.toc p{font-weight:600;margin:0 0 6px}nav.toc ul{list-style:none;margin:0;padding:0}nav.toc li{margin:3px 0}
          nav.toc li.lv1{padding-left:12px}nav.toc li.lv2{padding-left:24px}nav.toc a{color:var(--muted);text-decoration:none}nav.toc a:hover{color:var(--link)}}
        """
    }
}

func isBlankLine(_ l: String) -> Bool { l.allSatisfy { $0 == " " || $0 == "\t" || $0 == "\r" } }

extension Unicode.GeneralCategory {
    var isPunctuationOrSymbol: Bool {
        switch self {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: return true
        default: return false
        }
    }
}

extension SyntaxLanguages {
    /// A language named in a Markdown code block ("js", "py", "objective-c", "shell"…).
    public static func lookup(_ name: String) -> SyntaxLanguage? {
        let n = name.lowercased()
        let aliases = ["console": "shell", "shell": "shell", "shellsession": "shell", "terminal": "shell", "zsh": "shell", "objective-c": "objc", "objectivec": "objc",
                       "golang": "go", "text": "plain", "plaintext": "plain", "txt": "plain", "md": "markdown", "markdown": "markdown", "ts": "typescript",
                       "make": "make", "makefile": "make", "docker": "dockerfile", "ps": "powershell", "pwsh": "powershell", "tex": "latex", "c#": "csharp",
                       "f#": "ocaml", "fsharp": "ocaml", "vbnet": "vb", "vba": "vb", "hcl": "terraform", "patch": "diff", "jsonl": "json", "proto": "protobuf",
                       "postgres": "sql", "postgresql": "sql", "plsql": "sql", "objc++": "objc", "rs": "rust", "kt": "kotlin", "svg": "xml", "vue": "html"]
        if let a = aliases[n], let l = language(a) { return l }
        if let l = language(n) { return l }
        if let l = all.first(where: { $0.extensions.contains(n) }) { return l }
        return all.first { $0.name.lowercased() == n }
    }
}
