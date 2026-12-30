import Foundation

/// How terms match by default (Search menu); a term's modifiers (`case:`, `ww:`, `nopath:`…) override them.
public struct MatchOptions: Codable, Equatable, Hashable, Sendable {
    public var matchCase = false
    public var wholeWord = false
    public var matchPath = false
    public var matchDiacritics = false
    public var prefix = false
    public var suffix = false
    public var ignorePunctuation = false
    public var ignoreWhitespace = false
    /// The whole search is one regular expression (operators, wildcards and functions are off: the window says so).
    public var regex = false
    public init() {}

    /// Names of the options that are on, for the status bar.
    public var activeNames: [(key: String, title: String)] {
        var out: [(String, String)] = []
        if matchCase { out.append(("matchCase", L("Case"))) }
        if wholeWord { out.append(("wholeWord", L("Whole words"))) }
        if matchPath { out.append(("matchPath", L("Path"))) }
        if matchDiacritics { out.append(("matchDiacritics", L("Accents"))) }
        if prefix { out.append(("prefix", L("Prefix"))) }
        if suffix { out.append(("suffix", L("Suffix"))) }
        if ignorePunctuation { out.append(("ignorePunctuation", L("No punctuation"))) }
        if ignoreWhitespace { out.append(("ignoreWhitespace", L("No spaces"))) }
        if regex { out.append(("regex", L("Regex"))) }
        return out
    }

    public mutating func turnOff(_ key: String) {
        switch key {
        case "matchCase": matchCase = false
        case "wholeWord": wholeWord = false
        case "matchPath": matchPath = false
        case "matchDiacritics": matchDiacritics = false
        case "prefix": prefix = false
        case "suffix": suffix = false
        case "ignorePunctuation": ignorePunctuation = false
        case "ignoreWhitespace": ignoreWhitespace = false
        case "regex": regex = false
        default: break
        }
    }
}

/// Grammar choices (settings › Search).
public struct SyntaxOptions: Codable, Equatable, Hashable, Sendable {
    /// false (default) = OR binds tighter than AND: `a b|c` means a AND (b OR c).
    public var andBeforeOr = false
    public var roundBrackets = false
    public var wordOperators = false
    /// Wildcards must match the whole name (off = anywhere in it).
    public var wildcardsWholeName = true
    /// A term with `/` matches the full path.
    public var autoPath = true
    /// 1 kB = 1000 bytes (as Finder shows sizes); off = 1024.
    public var metricUnits = true
    public init() {}
}

/// One search term's own way of matching (the defaults plus its modifiers).
public struct TermOptions: Equatable, Hashable, Sendable {
    public var match: MatchOptions
    public var startWith = false
    public var endWith = false
    public var regex = false
    public var wildcards = true
    public var kind: Kind = .any
    public var dotAll = false
    public var multiLine = false
    public var fromDisk = false
    /// Quantifiers take as little as they can (`ungreedy:`); `greedy:` turns it back off.
    public var ungreedy = false
    /// Content and text values: test each line on its own (`eachline:`).
    public var eachLine = false
    /// The value is several strings split at spaces: any of them (`multistring:`) or all of them (`allstrings:`).
    public var strings: Strings = .one
    /// Compare a property after turning it into another kind of value (`tonumber:`, `tostring:` …).
    public var convert: Conversion = .none
    public enum Kind: Hashable, Sendable { case any, files, folders }
    public enum Strings: Hashable, Sendable { case one, any, all }
    public enum Conversion: Hashable, Sendable { case none, integer, number, string, hexNumber }
    public init(_ m: MatchOptions) { match = m; regex = false }
}

public enum CompareOp: String, Equatable, Sendable { case eq = "=", lt = "<", gt = ">", le = "<=", ge = ">=", ne = "!=", present = "" }

/// A parsed search.
public indirect enum QueryNode: Equatable, Sendable {
    case all
    case and([QueryNode])
    case or([QueryNode])
    case not(QueryNode)
    case text(String, TermOptions)
    case function(name: String, op: CompareOp, value: String, options: TermOptions)
    case macro(String, TermOptions)
}

/// What a search asks of the window rather than of the files (`sort:size`, `columns:name;size`, `view:thumbnails`).
public struct ViewDirectives: Equatable, Sendable {
    public var sort: String?
    public var descending: Bool?
    public var columns: [String]?
    public var view: String?
    public var preview: Bool?
    public var foldersFirst: Bool?
    public init() {}
    public var isEmpty: Bool { self == ViewDirectives() }
}

public struct ParsedQuery: Equatable, Sendable {
    public var root: QueryNode
    public var view = ViewDirectives()
    public var noHighlight = false
    /// nil = the setting decides.
    public var omissions: Bool?
    public var noSubstitution = false
    /// Rows keep their places when files change (new matches join at the end) instead of moving to their sorted place.
    public var noReorder = false
    /// Words to highlight in results (positive text terms).
    public var highlights: [String] = []
    /// Problems worth showing (a regular expression that doesn't compile, an unknown size unit).
    public var warnings: [String] = []
    public init(root: QueryNode) { self.root = root }
}

/// Turns typed text into a `ParsedQuery`. Space = AND, `|` = OR, `!` = NOT, `< >` (and optionally `( )`) group,
/// quotes make text literal, `modifier:term`, `function:value`, macros, character codes (`&quot:` …).
public enum QueryParser {
    public static let modifiers: [String: (inout TermOptions) -> Void] = {
        var m: [String: (inout TermOptions) -> Void] = [:]
        func pair(_ names: [String], _ on: @escaping (inout TermOptions) -> Void, _ offNames: [String], _ off: @escaping (inout TermOptions) -> Void) {
            for n in names { m[n] = on }
            for n in offNames { m[n] = off }
        }
        pair(["case"], { $0.match.matchCase = true }, ["nocase"], { $0.match.matchCase = false })
        pair(["diacritics", "accents"], { $0.match.matchDiacritics = true }, ["nodiacritics", "noaccents"], { $0.match.matchDiacritics = false })
        pair(["path"], { $0.match.matchPath = true }, ["nopath"], { $0.match.matchPath = false })
        pair(["wholeword", "ww", "wholewords"], { $0.match.wholeWord = true }, ["nowholeword", "noww", "nowholewords"], { $0.match.wholeWord = false })
        pair(["prefix"], { $0.match.prefix = true }, ["noprefix"], { $0.match.prefix = false })
        pair(["suffix"], { $0.match.suffix = true }, ["nosuffix"], { $0.match.suffix = false })
        pair(["startwith", "startswith"], { $0.startWith = true }, ["nostartwith"], { $0.startWith = false })
        pair(["endwith", "endswith"], { $0.endWith = true }, ["noendwith"], { $0.endWith = false })
        pair(["ignorepunc", "ignorepunctuation"], { $0.match.ignorePunctuation = true }, ["noignorepunc", "noignorepunctuation"], { $0.match.ignorePunctuation = false })
        pair(["ignorews", "ignorewhitespace"], { $0.match.ignoreWhitespace = true }, ["noignorews", "noignorewhitespace"], { $0.match.ignoreWhitespace = false })
        pair(["regex"], { $0.regex = true }, ["noregex"], { $0.regex = false })
        pair(["wildcards", "wild"], { $0.wildcards = true }, ["nowildcards", "nowild"], { $0.wildcards = false })
        pair(["file", "files"], { $0.kind = .files }, ["folder", "folders"], { $0.kind = .folders })
        pair(["dotall"], { $0.dotAll = true }, ["multiline"], { $0.multiLine = true })
        pair(["fromdisk", "disk"], { $0.fromDisk = true }, [], { _ in })
        pair(["ungreedy", "lazy"], { $0.ungreedy = true }, ["greedy"], { $0.ungreedy = false })
        pair(["eachline"], { $0.eachLine = true }, ["noeachline"], { $0.eachLine = false })
        pair(["multistring", "anystring", "anystrings"], { $0.strings = .any }, ["allstrings"], { $0.strings = .all })
        pair(["tointeger", "toint"], { $0.convert = .integer }, ["tonumber"], { $0.convert = .number })
        pair(["tostring", "totext"], { $0.convert = .string }, ["hextonumber", "fromhex"], { $0.convert = .hexNumber })
        return m
    }()

    /// Result modifiers: change the search as a whole, not one term.
    static let resultModifiers: Set<String> = ["nohighlight", "omissions", "noomissions", "nosubst", "nosubstitution", "noreorder"]

    public static let macros: [String: String] = [
        "audio": "ext:aac;ac3;aif;aifc;aiff;alac;amr;ape;au;caf;flac;m4a;m4b;m4p;mid;midi;mka;mp2;mp3;mpa;oga;ogg;opus;ra;wav;wma;wv",
        "zip": "ext:7z;ace;arj;bz2;cab;cpgz;dmg;gz;gzip;iso;lha;lzh;lzma;rar;sit;sitx;tar;tbz;tbz2;tgz;txz;xar;xz;z;zip;zipx;zst",
        "doc": "ext:c;cpp;cs;css;csv;doc;docm;docx;dot;dotx;epub;h;htm;html;java;js;json;key;log;markdown;md;numbers;odp;ods;odt;pages;pdf;ppt;pptx;py;rtf;rtfd;swift;tex;txt;wpd;wps;xls;xlsm;xlsx;xml;yaml;yml",
        "exe": "ext:app;applescript;bash;bin;command;csh;jar;mpkg;pkg;pl;py;rb;scpt;sh;tool;workflow;zsh",
        "pic": "ext:ani;arw;avif;bmp;cr2;cr3;dng;gif;heic;heif;icns;ico;jp2;jpeg;jpg;jxl;nef;orf;png;psd;qoi;raf;raw;rw2;svg;tga;tif;tiff;webp",
        "video": "ext:3g2;3gp;asf;avi;divx;flv;m2ts;m4v;mkv;mov;mp4;mpeg;mpg;mts;ogm;ogv;rm;rmvb;vob;webm;wmv",
    ]
    public static let macroAliases: [String: String] = ["compressed": "zip", "archive": "zip", "document": "doc", "executable": "exe", "image": "pic", "picture": "pic", "movie": "video", "music": "audio"]

    // MARK: Tokens

    enum Token: Equatable {
        case word(String, quoteAt: Int?)
        case or, not, open, close, and
        case spaceBefore
    }

    static let codes: [String: String] = ["quot": "\"", "vert": "|", "excl": "!", "lt": "<", "gt": ">", "sp": " ", "amp": "&", "colon": ":", "star": "*", "quest": "?"]

    /// `size:>1mb`, `dm:<=2024`, `size:1kb..<2kb`: a comparison right after a function's colon, not a group.
    static func comparisonFollows(_ word: String) -> Bool {
        guard let colon = word.lastIndex(of: ":") else { return false }
        let tail = word[word.index(after: colon)...]
        guard tail.isEmpty || tail == "=" || tail == "!" else { return word.hasSuffix("..") }
        let head = word[..<colon].split(separator: ":").last.map { $0.lowercased() } ?? ""
        return SearchFunctions.canonical(head) != nil
    }

    static func tokenize(_ s: String, _ syntax: SyntaxOptions) -> [(Token, glued: Bool)] {
        var out: [(Token, Bool)] = []
        var word = ""
        var quoteAt: Int?
        var inQuote = false
        var hadSpace = true
        var wordGlued = false
        let chars = Array(s)
        func flush() {
            if !word.isEmpty || quoteAt != nil {
                out.append((.word(word, quoteAt: quoteAt), wordGlued))
                hadSpace = false
            }
            word = ""; quoteAt = nil
        }
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                if quoteAt == nil { quoteAt = word.count }
                if word.isEmpty && quoteAt == 0 && !inQuote { wordGlued = !hadSpace }
                inQuote.toggle(); i += 1; continue
            }
            if inQuote { word.append(c); i += 1; continue }
            if c == "&", let semi = chars[(i + 1)...].prefix(12).firstIndex(of: ":") {
                let code = String(chars[(i + 1)..<semi])
                var lit: String?
                if let v = codes[code.lowercased()] { lit = v }
                else if code.hasPrefix("#x"), let n = UInt32(code.dropFirst(2), radix: 16), let u = Unicode.Scalar(n) { lit = String(Character(u)) }
                else if code.hasPrefix("#"), let n = UInt32(code.dropFirst()), let u = Unicode.Scalar(n) { lit = String(Character(u)) }
                if let lit {
                    if word.isEmpty && quoteAt == nil { wordGlued = !hadSpace }
                    // A literal from a code counts as quoted text from here on.
                    if quoteAt == nil { quoteAt = word.count }
                    word += lit; i = semi + 1; continue
                }
            }
            if c.isWhitespace { flush(); hadSpace = true; i += 1; continue }
            if c == "|" { flush(); out.append((.or, !hadSpace)); hadSpace = false; i += 1; continue }
            if (c == "<" || c == ">") && comparisonFollows(word) { word.append(c); i += 1; continue }
            if c == "<" || (syntax.roundBrackets && c == "(") { flush(); out.append((.open, !hadSpace)); hadSpace = false; i += 1; continue }
            if c == ">" || (syntax.roundBrackets && c == ")") {
                flush(); out.append((.close, false)); hadSpace = false; i += 1; continue
            }
            if c == "!" && word.isEmpty && quoteAt == nil { out.append((.not, !hadSpace)); hadSpace = false; i += 1; continue }
            if word.isEmpty && quoteAt == nil { wordGlued = !hadSpace }
            word.append(c); i += 1
        }
        flush()
        if syntax.wordOperators {
            out = out.map { t in
                if case .word(let w, nil) = t.0 {
                    switch w { case "AND": return (.and, t.1); case "OR": return (.or, t.1); case "NOT": return (.not, t.1); default: break }
                }
                return t
            }
        }
        return out
    }

    // MARK: Parsing

    public static func parse(_ text: String, options: MatchOptions, syntax: SyntaxOptions, macros custom: [String: String] = [:]) -> ParsedQuery {
        var pq = ParsedQuery(root: .all)
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return pq }
        if options.regex {
            // Regex mode: the whole text is one expression.
            var t = TermOptions(options); t.regex = true
            pq.root = .text(trimmed, t)
            if (try? NSRegularExpression(pattern: trimmed)) == nil { pq.warnings.append(L("The regular expression isn't valid.")) }
            return pq
        }
        let p = Parser(tokens: tokenize(trimmed, syntax), syntax: syntax, base: TermOptions(options), macros: custom)
        p.pq = pq
        pq.root = simplify(p.parseExpression(TermOptions(options), depth: 0))
        pq.view = p.pq.view; pq.noHighlight = p.pq.noHighlight; pq.omissions = p.pq.omissions; pq.noSubstitution = p.pq.noSubstitution; pq.noReorder = p.pq.noReorder
        pq.warnings = p.pq.warnings
        pq.highlights = highlightTerms(pq.root, negated: false)
        return pq
    }

    static func simplify(_ n: QueryNode) -> QueryNode {
        switch n {
        case .and(let a):
            let s = a.map(simplify).filter { $0 != .all }
            return s.isEmpty ? .all : (s.count == 1 ? s[0] : .and(s))
        case .or(let a):
            let s = a.map(simplify)
            if s.contains(.all) { return .all }
            return s.count == 1 ? s[0] : .or(s)
        case .not(let x): return .not(simplify(x))
        default: return n
        }
    }

    static func highlightTerms(_ n: QueryNode, negated: Bool) -> [String] {
        switch n {
        case .and(let a), .or(let a): return a.flatMap { highlightTerms($0, negated: negated) }
        case .not(let x): return highlightTerms(x, negated: !negated)
        case .text(let s, let o) where !negated && !o.regex:
            return s.split(whereSeparator: { "*?".contains($0) }).map(String.init).filter { !$0.isEmpty }
        default: return []
        }
    }

    final class Parser {
        let tokens: [(Token, glued: Bool)]
        var pos = 0
        let syntax: SyntaxOptions
        let base: TermOptions
        let macros: [String: String]
        var pq = ParsedQuery(root: .all)
        var expanding: Set<String> = []

        init(tokens: [(Token, glued: Bool)], syntax: SyntaxOptions, base: TermOptions, macros: [String: String]) {
            self.tokens = tokens; self.syntax = syntax; self.base = base; self.macros = macros
        }

        var atEnd: Bool { pos >= tokens.count }
        func peek() -> Token? { atEnd ? nil : tokens[pos].0 }

        /// expression := sequence of AND-joined units, with OR binding tighter (default) or looser.
        func parseExpression(_ opts: TermOptions, depth: Int) -> QueryNode {
            if syntax.andBeforeOr {
                var alts: [QueryNode] = [parseAndList(opts, depth: depth)]
                while peek() == .or { pos += 1; alts.append(parseAndList(opts, depth: depth)) }
                return alts.count == 1 ? alts[0] : .or(alts)
            }
            var all: [QueryNode] = []
            while let t = peek(), t != .close {
                if t == .and || t == .or { pos += 1; continue }
                all.append(parseOrList(opts, depth: depth))
            }
            return all.count == 1 ? all[0] : .and(all)
        }

        func parseAndList(_ opts: TermOptions, depth: Int) -> QueryNode {
            var all: [QueryNode] = []
            while let t = peek(), t != .close, t != .or {
                if t == .and { pos += 1; continue }
                all.append(parseUnary(opts, depth: depth))
            }
            return all.isEmpty ? .all : (all.count == 1 ? all[0] : .and(all))
        }

        func parseOrList(_ opts: TermOptions, depth: Int) -> QueryNode {
            var alts: [QueryNode] = [parseUnary(opts, depth: depth)]
            while peek() == .or {
                pos += 1
                if let t = peek(), t != .close { alts.append(parseUnary(opts, depth: depth)) }
            }
            return alts.count == 1 ? alts[0] : .or(alts)
        }

        func parseUnary(_ opts: TermOptions, depth: Int) -> QueryNode {
            guard let t = peek() else { return .all }
            switch t {
            case .not:
                pos += 1
                return .not(parseUnary(opts, depth: depth))
            case .open:
                pos += 1
                let inner = depth > 40 ? .all : parseExpression(opts, depth: depth + 1)
                if peek() == .close { pos += 1 }
                return inner
            case .close, .or, .and, .spaceBefore:
                pos += 1
                return .all
            case .word(let w, let q):
                pos += 1
                // `case:<a|b>`: modifiers over a group.
                if q == nil, w.hasSuffix(":"), peek() == .open, tokens[pos].glued, let o = modifiersOnly(String(w.dropLast()), opts) {
                    pos += 1
                    let inner = parseExpression(o, depth: depth + 1)
                    if peek() == .close { pos += 1 }
                    return applyKind(inner, o)
                }
                return parseWord(w, quoteAt: q, opts)
            }
        }

        /// "case:path" → options when every part is a modifier.
        func modifiersOnly(_ s: String, _ opts: TermOptions) -> TermOptions? {
            var o = opts
            for part in s.split(separator: ":", omittingEmptySubsequences: false) {
                guard let m = QueryParser.modifiers[part.lowercased()] else { return nil }
                m(&o)
            }
            return o
        }

        func applyKind(_ n: QueryNode, _ o: TermOptions) -> QueryNode {
            switch o.kind {
            case .any: return n
            case .files: return .and([.function(name: "file", op: .present, value: "", options: o), n])
            case .folders: return .and([.function(name: "folder", op: .present, value: "", options: o), n])
            }
        }

        func parseWord(_ word: String, quoteAt: Int?, _ inherited: TermOptions) -> QueryNode {
            var opts = inherited
            var rest = Substring(word)
            var consumed = 0
            let limit = quoteAt ?? Int.max
            while let colon = rest.firstIndex(of: ":") {
                let headLen = rest.distance(from: rest.startIndex, to: colon)
                if consumed + headLen >= limit { break }
                let head = rest[rest.startIndex..<colon].lowercased()
                let after = rest[rest.index(after: colon)...]
                if let m = QueryParser.modifiers[head] {
                    m(&opts); rest = after; consumed += headLen + 1
                    continue
                }
                if QueryParser.resultModifiers.contains(head) {
                    switch head {
                    case "nohighlight": pq.noHighlight = true
                    case "omissions": pq.omissions = true
                    case "noomissions": pq.omissions = false
                    case "noreorder": pq.noReorder = true
                    default: pq.noSubstitution = true
                    }
                    rest = after; consumed += headLen + 1
                    continue
                }
                if let directive = viewDirective(head, String(after)) {
                    _ = directive
                    return .all
                }
                let macroName = QueryParser.macroAliases[head] ?? head
                if QueryParser.macros[macroName] != nil || macros[head] != nil {
                    let name = macros[head] != nil ? head : macroName
                    let m = QueryNode.macro(name, opts)
                    if after.isEmpty { return applyKind(m, opts) }
                    let more = parseWord(String(after), quoteAt: quoteAt.map { $0 - consumed - headLen - 1 }, opts)
                    return .and([m, more])
                }
                if let canonical = SearchFunctions.canonical(head) {
                    var value = String(after)
                    var op = CompareOp.present
                    for candidate in [CompareOp.le, .ge, .ne, .lt, .gt, .eq] where value.hasPrefix(candidate.rawValue) && (quoteAt == nil || consumed + headLen + 1 < limit) {
                        op = candidate; value = String(value.dropFirst(candidate.rawValue.count)); break
                    }
                    var fopts = opts
                    // `name:=x` (an explicit equals sign) matches the whole value; `name:x` matches part of it.
                    if op == .eq && SearchFunctions.function(canonical)?.type == .text { fopts.match.wholeWord = true }
                    if op == .present && !value.isEmpty { op = .eq }
                    if opts.regex, let regexError = regexProblem(value) { pq.warnings.append(regexError) }
                    return applyKind(.function(name: canonical, op: op, value: value, options: fopts), opts)
                }
                break
            }
            let text = String(rest)
            if text.isEmpty {
                // A bare modifier such as `file:` or `folder:`.
                return applyKind(.all, opts)
            }
            if opts.regex, let problem = regexProblem(opts.ungreedy ? RegexText.ungreedy(text) : text) { pq.warnings.append(problem) }
            return applyKind(.text(text, opts), opts)
        }

        func regexProblem(_ s: String) -> String? {
            (try? NSRegularExpression(pattern: s)) == nil ? Lf(L("“%@” isn't a valid regular expression."), s) : nil
        }

        /// `sort:size-descending`, `columns:name;size`, `view:thumbnails`, `preview:`, `foldersfirst:`.
        func viewDirective(_ head: String, _ value: String) -> Bool? {
            switch head {
            case "sort":
                var v = value.lowercased()
                var desc: Bool?
                if v.hasPrefix("-") { desc = true; v.removeFirst() }
                for suffix in ["-descending", "-desc"] where v.hasSuffix(suffix) { desc = true; v = String(v.dropLast(suffix.count)) }
                for suffix in ["-ascending", "-asc"] where v.hasSuffix(suffix) { desc = false; v = String(v.dropLast(suffix.count)) }
                pq.view.sort = v; pq.view.descending = desc
                return true
            case "columns", "column", "addcolumn":
                pq.view.columns = value.split(separator: ";").map { $0.lowercased() }
                return true
            case "view":
                pq.view.view = value.lowercased()
                return true
            case "preview": pq.view.preview = true; return true
            case "nopreview": pq.view.preview = false; return true
            case "foldersfirst": pq.view.foldersFirst = true; return true
            case "nofoldersfirst": pq.view.foldersFirst = false; return true
            default: return nil
            }
        }
    }
}
