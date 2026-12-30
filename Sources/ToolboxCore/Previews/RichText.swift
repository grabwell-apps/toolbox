import Foundation

/// The rich-text engine: previews as RTF instead of a web page (lighter, no web view; fewer features). Code keeps
/// its colours from the chosen scheme; Markdown keeps headings, emphasis, lists, quotes, code, links and tables as
/// tab-separated rows. Tables, JSON trees, pictures, 3D models, diagrams and math need the web page engine.
/// Foundation only; compiled into the extensions too.
public enum PreviewEngine: String, Codable, CaseIterable, Sendable {
    case web, richText
    public var title: String { self == .web ? L("Web page (every feature)") : L("Rich text (lighter)") }
}

public enum RichText {
    // MARK: Writing RTF

    struct Colors {
        var list: [String] = []
        mutating func index(_ hex: String) -> Int {
            let h = hex.uppercased()
            if let k = list.firstIndex(of: h) { return k + 1 }
            list.append(h)
            return list.count
        }
        var table: String {
            "{\\colortbl;" + list.map { h -> String in
                let v = UInt32(h.trimmingCharacters(in: CharacterSet(charactersIn: "#")).prefix(6), radix: 16) ?? 0
                return "\\red\((v >> 16) & 0xFF)\\green\((v >> 8) & 0xFF)\\blue\(v & 0xFF);"
            }.joined() + "}"
        }
    }

    /// RTF text escaping: braces, backslashes and every character outside ASCII as `\uN?`.
    public static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count + 16)
        for u in s.unicodeScalars {
            switch u {
            case "\\": out += "\\\\"
            case "{": out += "\\{"
            case "}": out += "\\}"
            case "\n": out += "\\line "
            case "\t": out += "\\tab "
            default:
                if u.value < 0x80 { out.unicodeScalars.append(u) }
                else if u.value <= 0xFFFF { out += "\\u\(Int16(bitPattern: UInt16(u.value)))?" }
                else {
                    // Characters beyond the basic plane are written as their two UTF-16 halves.
                    for unit in String(u).utf16 { out += "\\u\(Int16(bitPattern: unit))?" }
                }
            }
        }
        return out
    }

    static func document(fonts: [String], colors: Colors, body: String) -> String {
        let ft = "{\\fonttbl" + fonts.enumerated().map { "{\\f\($0.offset)\\fnil \($0.element);}" }.joined() + "}"
        return "{\\rtf1\\ansi\\ansicpg1252\\cocoartf2700\\deff0" + ft + colors.table + "\\pard\\sa0 " + body + "}"
    }

    // MARK: Code

    /// Code (or plain text) in the scheme's colours, with line numbers when asked.
    public static func code(_ text: String, language: SyntaxLanguage?, theme: CodeTheme, font: String, size: Double, lineNumbers: Bool) -> String {
        var colors = Colors()
        let fg = colors.index(theme.foreground), ln = colors.index(theme.lineNumber), bg = colors.index(theme.background)
        let half = Int((size * 2).rounded())
        let scalars = Array(text.unicodeScalars)
        var toks: [SyntaxToken] = []
        if let language, language.mode != .plain { toks = SyntaxHighlighter.tokens(text, language: language) }
        var styleColors: [String: Int] = [:]
        var body = "\\f0\\fs\(half)\\cb\(bg)\\cf\(fg) "
        var lineNo = 1
        let digits = String(text.split(separator: "\n", omittingEmptySubsequences: false).count).count
        func number() -> String {
            guard lineNumbers else { return "" }
            let n = String(lineNo)
            return "{\\cf\(ln) " + String(repeating: " ", count: max(0, digits - n.count)) + n + "  }"
        }
        func plain(_ a: Int, _ b: Int) {
            var chunk = ""
            for k in a..<b {
                if scalars[k] == "\n" {
                    body += escape(chunk) + "\\par\n"; chunk = ""
                    lineNo += 1; body += number()
                } else if scalars[k] != "\r" { chunk.unicodeScalars.append(scalars[k]) }
            }
            body += escape(chunk)
        }
        body += number()
        var pos = 0
        for t in toks where t.start >= pos && t.end > t.start && t.end <= scalars.count {
            plain(pos, t.start)
            if let st = theme.style(t.kind) {
                let ci = styleColors[t.kind.rawValue] ?? colors.index(st.color)
                styleColors[t.kind.rawValue] = ci
                var open = "{\\cf\(ci)"
                if st.bold { open += "\\b" }
                if st.italic { open += "\\i" }
                if st.underline { open += "\\ul" }
                body += open + " "
                plain(t.start, t.end)
                body += "}"
            } else { plain(t.start, t.end) }
            pos = t.end
        }
        plain(pos, scalars.count)
        let fontName = font.isEmpty ? "Menlo-Regular" : font.replacingOccurrences(of: ";", with: "")
        return document(fonts: [fontName], colors: colors, body: body)
    }

    // MARK: Markdown (from our own HTML)

    /// Rich text from the HTML our Markdown renderer writes (only its own tags are understood).
    public static func fromHTML(_ html: String, baseSize: Double = 15, codeFont: String = "Menlo-Regular") -> String {
        var colors = Colors()
        let link = colors.index("#0A62C9"), muted = colors.index("#6B6B6B"), codeBG = colors.index("#F0F0F0")
        let half = Int((baseSize * 2).rounded())
        var out = "\\f0\\fs\(half) "
        var i = html.startIndex
        var listStack: [(ordered: Bool, n: Int)] = []
        var skipDepth = 0
        var skipTag = ""
        var pre = false
        var pending = ""   // text waiting for the end of a tag
        func flush() { if !pending.isEmpty { out += escape(entities(pending)); pending = "" } }
        while i < html.endIndex {
            if html[i] == "<" {
                guard let close = html[i...].firstIndex(of: ">") else { break }
                let raw = String(html[html.index(after: i)..<close])
                i = html.index(after: close)
                let closing = raw.hasPrefix("/")
                let name = String((closing ? raw.dropFirst() : Substring(raw)).prefix { $0.isLetter || $0.isNumber }).lowercased()
                if skipDepth > 0 {
                    if name == skipTag { skipDepth += closing ? -1 : (raw.hasSuffix("/") ? 0 : 1) }
                    continue
                }
                if ["style", "script", "svg", "math", "nav", "footer", "summary"].contains(name), !closing {
                    flush()
                    if name == "svg" { out += "{\\cf\(muted) " + escape(L("[diagram]")) + "}" }
                    if name == "math" { out += "{\\cf\(muted) " + escape(L("[formula]")) + "}" }
                    skipTag = name; skipDepth = raw.hasSuffix("/") ? 0 : 1
                    continue
                }
                flush()
                switch (name, closing) {
                case ("h1", false), ("h2", false), ("h3", false), ("h4", false), ("h5", false), ("h6", false):
                    let level = Int(String(name.dropFirst())) ?? 1
                    let scale = [2.0, 1.6, 1.3, 1.15, 1.0, 0.9][level - 1]
                    out += "\\pard\\sb240\\sa120{\\b\\fs\(Int(Double(half) * scale)) "
                case ("h1", true), ("h2", true), ("h3", true), ("h4", true), ("h5", true), ("h6", true): out += "}\\par\n"
                case ("p", false): out += "\\pard\\sa160" + (listStack.isEmpty ? "" : "\\li\(360 * listStack.count)") + " "
                case ("p", true): out += "\\par\n"
                case ("br", _): out += "\\line "
                case ("hr", _): out += "\\pard\\qc{\\cf\(muted) \\u8212?\\u8212?\\u8212?}\\par\n"
                case ("strong", false), ("b", false): out += "{\\b "
                case ("em", false), ("i", false): out += "{\\i "
                case ("del", false), ("s", false): out += "{\\strike "
                case ("mark", false): out += "{\\highlight\(codeBG) "
                case ("sup", false): out += "{\\super "
                case ("sub", false): out += "{\\sub "
                case ("code", false): out += pre ? "" : "{\\f1\\cb\(codeBG) "
                case ("code", true): out += pre ? "" : "}"
                case ("a", false): out += "{\\cf\(link)\\ul "
                case ("strong", true), ("b", true), ("em", true), ("i", true), ("del", true), ("s", true), ("mark", true), ("sup", true), ("sub", true), ("a", true): out += "}"
                case ("pre", false): pre = true; out += "\\pard\\sa160\\li240{\\f1\\fs\(max(16, half - 4))\\cb\(codeBG) "
                case ("pre", true): pre = false; out += "}\\par\n"
                case ("blockquote", false): out += "\\pard\\li480{\\cf\(muted) "
                case ("blockquote", true): out += "}\\pard\\par\n"
                case ("ul", false): listStack.append((false, 0))
                case ("ol", false): listStack.append((true, 0))
                case ("ul", true), ("ol", true): _ = listStack.popLast(); if listStack.isEmpty { out += "\\pard " }
                case ("li", false):
                    let depth = max(1, listStack.count)
                    var marker = "\\u8226?"
                    if !listStack.isEmpty, listStack[listStack.count - 1].ordered { listStack[listStack.count - 1].n += 1; marker = "\(listStack[listStack.count - 1].n)." }
                    out += "\\pard\\li\(360 * depth)\\fi-240\\sa60 " + marker + "\\tab "
                case ("li", true): out += "\\par\n"
                case ("tr", true): out += "\\par\n"
                case ("tr", false): out += "\\pard\\sa40 "
                case ("td", false), ("th", false): out += name == "th" ? "{\\b " : ""
                case ("td", true), ("th", true): out += (name == "th" ? "}" : "") + "\\tab "
                case ("img", _):
                    let alt = raw.range(of: #"alt="([^"]*)""#, options: .regularExpression).map { String(raw[$0].dropFirst(5).dropLast()) } ?? ""
                    out += "{\\cf\(muted) [" + escape(alt.isEmpty ? L("picture") : alt) + "]}"
                case ("div", true): if !pre { out += "" }
                default: break
                }
                continue
            }
            let next = html[i...].firstIndex(of: "<") ?? html.endIndex
            var text = String(html[i..<next])
            if !pre { text = text.replacingOccurrences(of: "\n", with: " ") }
            pending += text
            i = next
        }
        flush()
        return document(fonts: ["Helvetica", codeFont], colors: colors, body: out)
    }

    static func entities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var t = s
        for (k, v) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", "\u{A0}")] { t = t.replacingOccurrences(of: k, with: v) }
        while let r = t.range(of: "&#[xX]?[0-9a-fA-F]+;", options: .regularExpression) {
            let body = t[r].dropFirst(2).dropLast()
            let v = body.first == "x" || body.first == "X" ? UInt32(body.dropFirst(), radix: 16) : UInt32(body)
            t.replaceSubrange(r, with: v.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? "")
        }
        return t.replacingOccurrences(of: "&amp;", with: "&")
    }

    /// The body of a page our renderer built (between `<body …>` and the footer).
    public static func body(of page: String) -> String {
        guard let b = page.range(of: "<body"), let start = page[b.upperBound...].firstIndex(of: ">") else { return page }
        var inner = String(page[page.index(after: start)...])
        if let f = inner.range(of: "<footer") { inner = String(inner[..<f.lowerBound]) }
        if let e = inner.range(of: "</body>") { inner = String(inner[..<e.lowerBound]) }
        // The message band and the page's own notes aren't part of the document.
        if let band = inner.range(of: "<div class=\"band\""), let end = inner[band.upperBound...].range(of: "</div>") { inner.removeSubrange(band.lowerBound..<end.upperBound) }
        return inner
    }
}
