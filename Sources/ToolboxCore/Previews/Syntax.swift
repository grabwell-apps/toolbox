import Foundation

/// Our own syntax colouring: a small table-driven scanner (languages in SyntaxLanguages.swift). It recognises
/// comments, strings, numbers, keywords, types, constants, function calls, variables, preprocessor lines,
/// annotations, tags and attributes, keys, and a few line-based kinds (diff, Markdown source). Good enough for a
/// preview; it is not a parser. Foundation only; compiled into the extensions too.
public struct SyntaxLanguage: Sendable {
    public enum Mode: Sendable { case generic, markup, ini, diff, markdown, plain }

    public var id: String
    public var name: String
    public var extensions: [String]
    public var fileNames: [String]
    public var shebangs: [String]
    public var mode: Mode
    var lineComments: [[Unicode.Scalar]]
    var blockComments: [([Unicode.Scalar], [Unicode.Scalar])]
    var nestedComments: Bool
    var strings: [[Unicode.Scalar]]
    var multilineStrings: Bool
    var keywords: Set<String>
    var types: Set<String>
    var literals: Set<String>
    var caseInsensitive: Bool
    var identExtra: Set<Unicode.Scalar>
    var variablePrefixes: Set<Unicode.Scalar>
    var hashPreprocessor: Bool
    var annotations: Bool
    var capitalizedTypes: Bool
    var keyBefore: Set<Unicode.Scalar>
    var regexLiterals: Bool
    var shortSingleQuote: Bool
    var commentAtLineStartOnly: Bool
    var backslashEscapes: Bool

    init(_ id: String, _ name: String, ext: String = "", files: String = "", shebang: String = "", mode: Mode = .generic,
         lc: String = "", bc: String = "", nested: Bool = false, str: String = "\" '", multiline: Bool = false,
         kw: String = "", ty: String = "", lit: String = "", ci: Bool = false, extra: String = "", vars: String = "",
         hashPre: Bool = false, at: Bool = false, caps: Bool = false, keys: String = "", regex: Bool = false,
         shortQuote: Bool = false, lineStartComment: Bool = false, esc: Bool = true) {
        func words(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }
        func set(_ s: String) -> Set<String> { Set(words(s).map { ci ? $0.lowercased() : $0 }) }
        self.id = id; self.name = name; self.extensions = words(ext); self.fileNames = words(files); self.shebangs = words(shebang)
        self.mode = mode
        self.lineComments = words(lc).map { Array($0.unicodeScalars) }
        let b = words(bc)
        self.blockComments = stride(from: 0, to: b.count - 1, by: 2).map { (Array(b[$0].unicodeScalars), Array(b[$0 + 1].unicodeScalars)) }
        self.nestedComments = nested
        self.strings = words(str).map { Array($0.unicodeScalars) }.sorted { $0.count > $1.count }
        self.multilineStrings = multiline
        self.keywords = set(kw); self.types = set(ty); self.literals = set(lit); self.caseInsensitive = ci
        self.identExtra = Set(extra.unicodeScalars); self.variablePrefixes = Set(vars.unicodeScalars)
        self.hashPreprocessor = hashPre; self.annotations = at; self.capitalizedTypes = caps
        self.keyBefore = Set(keys.unicodeScalars); self.regexLiterals = regex; self.shortSingleQuote = shortQuote
        self.commentAtLineStartOnly = lineStartComment
        self.backslashEscapes = esc
    }
}

public struct SyntaxToken: Equatable, Sendable {
    public var start: Int
    public var end: Int
    public var kind: TokenKind
}

public enum SyntaxHighlighter {
    /// Tokens of `text` (offsets in Unicode scalars).
    public static func tokens(_ text: String, language: SyntaxLanguage) -> [SyntaxToken] {
        let s = Array(text.unicodeScalars)
        var out: [SyntaxToken] = []
        scan(s, 0, s.count, language, &out)
        return out
    }

    /// HTML of each line, with `<span class="…">` around coloured parts (classes from `TokenKind.css`); `guides`
    /// wraps each line's leading whitespace for indent guides.
    public static func htmlLines(_ text: String, language: SyntaxLanguage?, guides: Bool = false) -> [String] {
        let s = Array(text.unicodeScalars)
        var toks: [SyntaxToken] = []
        if let language, language.mode != .plain { scan(s, 0, s.count, language, &toks) }
        var lines: [String] = []
        var line = ""
        line.reserveCapacity(120)
        var t = 0
        var i = 0
        var open: TokenKind?
        var atLineStart = true
        func openSpan(_ k: TokenKind) { line += "<span class=\"\(k.css)\">"; open = k }
        func closeSpan() { if open != nil { line += "</span>"; open = nil } }
        while i < s.count {
            while t < toks.count && toks[t].end <= i { t += 1 }
            let inTok = t < toks.count && toks[t].start <= i
            if atLineStart && guides && !inTok {
                var j = i
                while j < s.count && (s[j] == " " || s[j] == "\t") { j += 1 }
                if j > i {
                    line += "<span class=\"ig\">"
                    for k in i..<j { line.unicodeScalars.append(s[k]) }
                    line += "</span>"
                    i = j
                    atLineStart = false
                    continue
                }
            }
            atLineStart = false
            let c = s[i]
            if c == "\n" {
                closeSpan()
                lines.append(line)
                line = ""
                atLineStart = true
                i += 1
                continue
            }
            let want: TokenKind? = inTok ? toks[t].kind : nil
            if want != open { closeSpan(); if let w = want { openSpan(w) } }
            switch c {
            case "&": line += "&amp;"
            case "<": line += "&lt;"
            case ">": line += "&gt;"
            default: line.unicodeScalars.append(c)
            }
            i += 1
        }
        closeSpan()
        lines.append(line)
        return lines
    }

    // MARK: Scanning

    static func isIdentStart(_ c: Unicode.Scalar, _ l: SyntaxLanguage) -> Bool {
        if c.value < 128 {
            return (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || c == "_" || (l.identExtra.contains(c) && c != "-")
        }
        return c.properties.isAlphabetic
    }
    static func isIdent(_ c: Unicode.Scalar, _ l: SyntaxLanguage) -> Bool {
        if c.value < 128 { return (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9") || c == "_" || l.identExtra.contains(c) }
        return c.properties.isAlphabetic || c.properties.numericType != nil
    }
    static func isDigit(_ c: Unicode.Scalar) -> Bool { c >= "0" && c <= "9" }

    static func at(_ s: [Unicode.Scalar], _ i: Int, _ m: [Unicode.Scalar], _ ci: Bool = false) -> Bool {
        guard !m.isEmpty, i + m.count <= s.count else { return false }
        for k in 0..<m.count {
            if s[i + k] != m[k] {
                if ci, s[i + k].value < 128, m[k].value < 128, Character(s[i + k]).lowercased() == Character(m[k]).lowercased() { continue }
                return false
            }
        }
        return true
    }

    static func endOfLine(_ s: [Unicode.Scalar], _ i: Int, _ end: Int) -> Int {
        var j = i
        while j < end && s[j] != "\n" { j += 1 }
        return j
    }

    static func scan(_ s: [Unicode.Scalar], _ from: Int, _ end: Int, _ l: SyntaxLanguage, _ out: inout [SyntaxToken]) {
        switch l.mode {
        case .plain: return
        case .markup: scanMarkup(s, from, end, l, &out)
        case .diff: scanDiff(s, from, end, &out)
        case .markdown: scanMarkdown(s, from, end, &out)
        case .generic, .ini: scanGeneric(s, from, end, l, &out)
        }
    }

    static func scanGeneric(_ s: [Unicode.Scalar], _ from: Int, _ end: Int, _ l: SyntaxLanguage, _ out: inout [SyntaxToken]) {
        var i = from
        var lineStart = true
        var lastSignificant: Unicode.Scalar = "\n"
        var lastWasWordOrValue = false
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { if b > a { out.append(SyntaxToken(start: a, end: b, kind: k)) } }
        func nextNonSpace(_ j: Int) -> Unicode.Scalar? {
            var k = j
            while k < end && (s[k] == " " || s[k] == "\t") { k += 1 }
            return k < end ? s[k] : nil
        }
        while i < end {
            let c = s[i]
            if c == "\n" { lineStart = true; i += 1; lastSignificant = "\n"; lastWasWordOrValue = false; continue }
            if c == " " || c == "\t" || c == "\r" { i += 1; continue }
            let wasLineStart = lineStart
            lineStart = false

            // INI-like sections: [name] at the start of a line.
            if l.mode == .ini && wasLineStart && c == "[" {
                let e = endOfLine(s, i, end)
                var j = i
                while j < e && s[j] != "]" { j += 1 }
                if j < e { add(i, j + 1, .heading); i = j + 1; continue }
            }
            if l.hashPreprocessor && wasLineStart && c == "#" {
                var e = endOfLine(s, i, end)
                // Continued lines (backslash at the end).
                while e < end && e > i && s[e - 1] == "\\" { e = endOfLine(s, e + 1, end) }
                add(i, e, .meta); i = e; continue
            }
            // Block comments.
            var matched = false
            for (open, close) in l.blockComments where at(s, i, open) {
                var j = i + open.count
                var depth = 1
                while j < end {
                    if l.nestedComments && at(s, j, open) { depth += 1; j += open.count; continue }
                    if at(s, j, close) { depth -= 1; j += close.count; if depth == 0 { break }; continue }
                    j += 1
                }
                add(i, min(j, end), .comment); i = min(j, end); matched = true; break
            }
            if matched { continue }
            // Line comments.
            if !l.commentAtLineStartOnly || wasLineStart {
                for m in l.lineComments where at(s, i, m, l.caseInsensitive) {
                    // "REM" and similar word comments need a word boundary.
                    if let last = m.last, isIdent(last, l), i + m.count < end, isIdent(s[i + m.count], l) { continue }
                    // "#" inside a word ($# in shell) isn't a comment.
                    if m == ["#"], i > from, isIdent(s[i - 1], l) || s[i - 1] == "$" { continue }
                    let e = endOfLine(s, i, end)
                    add(i, e, .comment); i = e; matched = true; break
                }
                if matched { continue }
            }
            // Strings.
            for q in l.strings where at(s, i, q) {
                if q == ["'"] && l.shortSingleQuote {
                    // A char literal closes within a few characters; otherwise it's a lifetime or a prime.
                    var j = i + 1, ok = false
                    while j < min(end, i + 8) && s[j] != "\n" { if s[j] == "\\" { j += 2; continue }; if s[j] == "'" { ok = true; break }; j += 1 }
                    if !ok { continue }
                }
                let multi = q.count == 3 || q == ["`"] || l.multilineStrings
                var j = i + q.count
                var closed = false
                while j < end {
                    if s[j] == "\\" && l.backslashEscapes { j += 2; continue }
                    if at(s, j, q) { j += q.count; closed = true; break }
                    if s[j] == "\n" && !multi { break }
                    j += 1
                }
                let e = min(j, end)
                if closed, !l.keyBefore.isEmpty, let n = nextNonSpace(e), l.keyBefore.contains(n) { add(i, e, .attribute) } else { add(i, e, .string) }
                i = e; matched = true; lastWasWordOrValue = true; break
            }
            if matched { continue }
            // Numbers.
            if isDigit(c) || (c == "." && i + 1 < end && isDigit(s[i + 1]) && !lastWasWordOrValue) {
                var j = i + 1
                let hex = c == "0" && j < end && (s[j] == "x" || s[j] == "X")
                while j < end {
                    let d = s[j]
                    if isIdent(d, l) && d != "$" || d == "." && j + 1 < end && isDigit(s[j + 1]) { j += 1; continue }
                    if !hex && (d == "+" || d == "-") && (s[j - 1] == "e" || s[j - 1] == "E") { j += 1; continue }
                    break
                }
                add(i, j, .number); i = j; lastWasWordOrValue = true; lastSignificant = "0"; continue
            }
            // Variables ($name, ${…}, $(…), @name).
            if l.variablePrefixes.contains(c) && i + 1 < end {
                let n = s[i + 1]
                if n == "{" || n == "(" {
                    let close: Unicode.Scalar = n == "{" ? "}" : ")"
                    var j = i + 2, depth = 1
                    while j < end && s[j] != "\n" { if s[j] == n { depth += 1 } else if s[j] == close { depth -= 1; if depth == 0 { j += 1; break } }; j += 1 }
                    add(i, j, .variable); i = j; lastWasWordOrValue = true; continue
                }
                if isIdent(n, l) || "#?@*!0123456789".unicodeScalars.contains(n) {
                    var j = i + 2
                    while j < end && isIdent(s[j], l) { j += 1 }
                    add(i, j, .variable); i = j; lastWasWordOrValue = true; continue
                }
            }
            // Annotations / attributes (@Name, #[…] handled as meta by the caller's rules).
            if l.annotations && c == "@" && i + 1 < end && isIdentStart(s[i + 1], l) {
                var j = i + 1
                while j < end && (isIdent(s[j], l) || s[j] == ".") { j += 1 }
                add(i, j, .meta); i = j; continue
            }
            // Regular expression literals after an operator or at the start.
            if l.regexLiterals && c == "/" && !lastWasWordOrValue && i + 1 < end && s[i + 1] != "/" && s[i + 1] != "*" && s[i + 1] != " " {
                var j = i + 1, inClass = false, ok = false
                while j < end && s[j] != "\n" {
                    if s[j] == "\\" { j += 2; continue }
                    if s[j] == "[" { inClass = true } else if s[j] == "]" { inClass = false } else if s[j] == "/" && !inClass { ok = true; break }
                    j += 1
                }
                if ok {
                    j += 1
                    while j < end && s[j].value < 128 && (s[j] >= "a" && s[j] <= "z") { j += 1 }
                    add(i, j, .regex); i = j; lastWasWordOrValue = true; continue
                }
            }
            // Words.
            if isIdentStart(c, l) {
                var j = i + 1
                while j < end && isIdent(s[j], l) { j += 1 }
                // A word ending in "-" (CSS, Lisp) shouldn't swallow a following minus sign of an expression.
                let word = String(String.UnicodeScalarView(s[i..<j]))
                let key = l.caseInsensitive ? word.lowercased() : word
                if l.literals.contains(key) { add(i, j, .literal) }
                else if l.keywords.contains(key) { add(i, j, .keyword) }
                else if l.types.contains(key) { add(i, j, .type) }
                else if !l.keyBefore.isEmpty, let n = nextNonSpace(j), l.keyBefore.contains(n), (wasLineStart || lastSignificant == "\n" || lastSignificant == "-" || lastSignificant == "{" || lastSignificant == ",") {
                    add(i, j, .attribute)
                } else if let n = nextNonSpace(j), n == "(" { add(i, j, .function) }
                else if l.capitalizedTypes, let f = word.unicodeScalars.first, f.properties.isUppercase { add(i, j, .type) }
                i = j; lastWasWordOrValue = !l.keywords.contains(key) || ["self", "this", "super", "true", "false", "nil", "null"].contains(key)
                lastSignificant = "a"
                continue
            }
            // Everything else: operators and punctuation.
            if "+-*/%=<>!&|^~?:".unicodeScalars.contains(c) { add(i, i + 1, .operatorSign) }
            lastSignificant = c
            lastWasWordOrValue = c == ")" || c == "]" || c == "}"
            i += 1
        }
    }

    static func scanMarkup(_ s: [Unicode.Scalar], _ from: Int, _ end: Int, _ l: SyntaxLanguage, _ out: inout [SyntaxToken]) {
        var i = from
        func add(_ a: Int, _ b: Int, _ k: TokenKind) { if b > a { out.append(SyntaxToken(start: a, end: b, kind: k)) } }
        func find(_ m: String, _ j: Int) -> Int {
            let ms = Array(m.unicodeScalars)
            var k = j
            while k < end { if at(s, k, ms) { return k + ms.count }; k += 1 }
            return end
        }
        while i < end {
            let c = s[i]
            if c == "&" {
                var j = i + 1
                while j < end && j < i + 12 && (isIdent(s[j], l) || s[j] == "#") { j += 1 }
                if j < end && s[j] == ";" { add(i, j + 1, .literal); i = j + 1; continue }
                i += 1; continue
            }
            guard c == "<" else { i += 1; continue }
            if at(s, i, Array("<!--".unicodeScalars)) { let e = find("-->", i + 4); add(i, e, .comment); i = e; continue }
            if at(s, i, Array("<![CDATA[".unicodeScalars)) { let e = find("]]>", i + 9); add(i, e, .string); i = e; continue }
            if i + 1 < end && (s[i + 1] == "?" || s[i + 1] == "!") { let e = find(">", i + 1); add(i, e, .meta); i = e; continue }
            // A tag: name, attributes, values.
            var j = i + 1
            if j < end && s[j] == "/" { j += 1 }
            let nameStart = j
            while j < end && (isIdent(s[j], l) || s[j] == ":" || s[j] == "-" || s[j] == ".") { j += 1 }
            if j == nameStart { i += 1; continue }
            add(i, j, .tag)
            let tagName = String(String.UnicodeScalarView(s[nameStart..<j])).lowercased()
            let closing = s[i + 1] == "/"
            while j < end && s[j] != ">" {
                let d = s[j]
                if d == "\"" || d == "'" {
                    var k = j + 1
                    while k < end && s[k] != d { k += 1 }
                    add(j, min(k + 1, end), .string); j = min(k + 1, end); continue
                }
                if isIdentStart(d, l) || d == ":" || d == "@" {
                    var k = j + 1
                    while k < end && (isIdent(s[k], l) || s[k] == ":" || s[k] == "-" || s[k] == ".") { k += 1 }
                    add(j, k, .attribute); j = k; continue
                }
                if d == "/" { add(j, j + 1, .tag) }
                j += 1
            }
            if j < end { add(j, j + 1, .tag); j += 1 }
            i = j
            // Scripts and style sheets inside HTML are coloured as JavaScript and CSS.
            if !closing && (tagName == "script" || tagName == "style"), let inner = SyntaxLanguages.language(tagName == "script" ? "javascript" : "css") {
                let close = Array("</\(tagName)".unicodeScalars)
                var k = i
                while k < end && !at(s, k, close, true) { k += 1 }
                scan(s, i, k, inner, &out)
                i = k
            }
        }
    }

    static func scanDiff(_ s: [Unicode.Scalar], _ from: Int, _ end: Int, _ out: inout [SyntaxToken]) {
        var i = from
        while i < end {
            let e = endOfLine(s, i, end)
            if e > i {
                let line = String(String.UnicodeScalarView(s[i..<min(e, i + 4)]))
                let k: TokenKind? = line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff") || line.hasPrefix("inde") ? .heading
                    : line.hasPrefix("@@") ? .meta : line.hasPrefix("+") || line.hasPrefix(">") ? .inserted : line.hasPrefix("-") || line.hasPrefix("<") ? .deleted : nil
                if let k { out.append(SyntaxToken(start: i, end: e, kind: k)) }
            }
            i = e + 1
        }
    }

    static func scanMarkdown(_ s: [Unicode.Scalar], _ from: Int, _ end: Int, _ out: inout [SyntaxToken]) {
        var i = from
        var fence: [Unicode.Scalar]?
        var fenceStart = 0
        while i < end {
            let e = endOfLine(s, i, end)
            var j = i
            while j < e && s[j] == " " { j += 1 }
            let rest = Array(s[j..<e])
            if let f = fence {
                if rest.starts(with: f) { out.append(SyntaxToken(start: fenceStart, end: e, kind: .string)); fence = nil }
            } else if rest.starts(with: Array("```".unicodeScalars)) || rest.starts(with: Array("~~~".unicodeScalars)) {
                fence = Array(rest.prefix(3)); fenceStart = i
            } else if rest.first == "#" {
                out.append(SyntaxToken(start: j, end: e, kind: .heading))
            } else if rest.first == ">" {
                out.append(SyntaxToken(start: j, end: e, kind: .comment))
            } else {
                if let f = rest.first, (f == "-" || f == "*" || f == "+") && rest.count > 1 && rest[1] == " " {
                    out.append(SyntaxToken(start: j, end: j + 1, kind: .keyword))
                }
                // Inline code and link targets.
                var k = j
                while k < e {
                    if s[k] == "`" {
                        var m = k + 1
                        while m < e && s[m] != "`" { m += 1 }
                        if m < e { out.append(SyntaxToken(start: k, end: m + 1, kind: .string)); k = m + 1; continue }
                    }
                    if s[k] == "]" && k + 1 < e && s[k + 1] == "(" {
                        var m = k + 2
                        while m < e && s[m] != ")" { m += 1 }
                        out.append(SyntaxToken(start: k + 1, end: min(m + 1, e), kind: .attribute)); k = m + 1; continue
                    }
                    if (s[k] == "*" || s[k] == "_") && k + 1 < e && s[k + 1] == s[k] {
                        var m = k + 2
                        while m + 1 < e && !(s[m] == s[k] && s[m + 1] == s[k]) { m += 1 }
                        if m + 1 < e { out.append(SyntaxToken(start: k, end: m + 2, kind: .keyword)); k = m + 2; continue }
                    }
                    k += 1
                }
            }
            i = e + 1
        }
        if fence != nil { out.append(SyntaxToken(start: fenceStart, end: end, kind: .string)) }
    }
}
