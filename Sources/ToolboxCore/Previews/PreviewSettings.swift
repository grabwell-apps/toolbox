import Foundation

// Quick Look previews: settings shared by the app and the preview extensions. This file is Foundation only and is
// compiled into the extensions too (scripts/build-app.sh), so it must not use other ToolboxCore types.

/// The preview extensions, one per family, so each can be switched on or off in System Settings.
public enum PreviewFamily: String, Codable, CaseIterable, Sendable {
    case markdown, code, images, print3d

    public var title: String {
        switch self {
        case .markdown: return L("Markdown")
        case .code: return L("Code and data")
        case .images: return L("Pictures (SVG, QOI)")
        case .print3d: return L("3D models and printing")
        }
    }
    /// Suffix of the extension's bundle identifier (`<app id>.preview.<suffix>`).
    public var extensionSuffix: String { "preview.\(rawValue)" }
}

public enum PreviewAppearance: String, Codable, CaseIterable, Sendable {
    case system, light, dark
    public var title: String {
        switch self { case .system: return L("Follow the system"); case .light: return L("Light"); case .dark: return L("Dark") }
    }
}

public enum WrapMode: String, Codable, CaseIterable, Sendable {
    case none, soft, hard
    public var title: String {
        switch self { case .none: return L("Don't wrap"); case .soft: return L("At the window's width"); case .hard: return L("At a column") }
    }
}

public enum LineNumbers: String, Codable, CaseIterable, Sendable {
    case hidden, shown, zeroFilled
    public var title: String {
        switch self { case .hidden: return L("Hidden"); case .shown: return L("Shown"); case .zeroFilled: return L("Shown, zero-filled") }
    }
}

public enum BinaryHandling: String, Codable, CaseIterable, Sendable {
    case system, hexDump
    public var title: String {
        switch self { case .system: return L("Leave to macOS"); case .hexDump: return L("Show a hex dump") }
    }
}

public enum ImageBackground: String, Codable, CaseIterable, Sendable {
    case system, solid, checker
    public var title: String {
        switch self { case .system: return L("Window background"); case .solid: return L("Solid colour"); case .checker: return L("Checkerboard") }
    }
}

public enum CheckerShade: String, Codable, CaseIterable, Sendable {
    case light, medium, dark
    public var title: String {
        switch self { case .light: return L("Light"); case .medium: return L("Medium"); case .dark: return L("Dark") }
    }
}

public enum StrikeMode: String, Codable, CaseIterable, Sendable {
    case double, single, off
    public var title: String {
        switch self { case .double: return L("~~double~~ only"); case .single: return L("~single~ and ~~double~~"); case .off: return L("Off") }
    }
}

public enum FrontMatterMode: String, Codable, CaseIterable, Sendable {
    case off, rmdQuarto, all
    public var title: String {
        switch self { case .off: return L("Hidden"); case .rmdQuarto: return L("Only R Markdown and Quarto"); case .all: return L("All Markdown files") }
    }
}

public enum EmojiMode: String, Codable, CaseIterable, Sendable {
    case glyphs, off
    public var title: String { self == .glyphs ? L("As emoji") : L("Leave as text") }
}

public enum CSSMode: String, Codable, CaseIterable, Sendable {
    case extend, replace
    public var title: String { self == .extend ? L("Add to the built-in style") : L("Replace the built-in style") }
}

/// Markdown options: which extensions and page parts the Markdown preview uses.
public struct MarkdownOptions: Codable, Equatable, Sendable {
    public var baseFontSize: Double = 15
    public var smartPunctuation = true
    public var footnotes = true
    public var hardBreaks = false
    public var noSoftBreaks = false
    public var rawHTML = false
    public var tagFilter = true
    public var showSource = false
    public var tableOfContents = true
    public var autolinks = true
    public var emoji: EmojiMode = .glyphs
    public var definitionLists = true
    public var alerts = true
    public var mentions = false
    public var hashtags = false
    public var headingAnchors = true
    public var highlight = true
    public var localImages = true
    public var math = true
    public var admonitions = true
    public var strikethrough: StrikeMode = .double
    public var subSuperscript = false
    public var codeColours = true
    public var codeLineNumbers = false
    /// Tab width in code blocks: 0 = leave tabs as they are.
    public var codeTabWidth = 4
    /// Wrap code blocks at this column; 0 = don't wrap (scroll sideways).
    public var codeWrapColumn = 0
    public var tables = true
    public var taskLists = true
    public var wikiLinks = true
    public var frontMatter: FrontMatterMode = .rmdQuarto
    public var frontMatterAsTable = true
    public var cssMode: CSSMode = .extend
    public var customCSS = ""
    /// Width of the text column in points; 0 = the built-in 860.
    public var contentWidth = 0
    public init() {}

    /// Single-tilde strikethrough and subscript both want `~x~`; subscript wins and the user is told.
    public var tildeConflict: Bool { subSuperscript && strikethrough == .single }
}

/// One colour role of the code colour schemes.
public enum TokenKind: String, Codable, CaseIterable, Sendable {
    case keyword, type, literal, string, number, comment, meta, tag, attribute, function, variable, regex, operatorSign, inserted, deleted, heading

    public var title: String {
        switch self {
        case .keyword: return L("Keywords")
        case .type: return L("Types")
        case .literal: return L("Constants (true, nil…)")
        case .string: return L("Strings")
        case .number: return L("Numbers")
        case .comment: return L("Comments")
        case .meta: return L("Preprocessor and annotations")
        case .tag: return L("Tags")
        case .attribute: return L("Attributes and keys")
        case .function: return L("Function calls")
        case .variable: return L("Variables")
        case .regex: return L("Regular expressions")
        case .operatorSign: return L("Operators")
        case .inserted: return L("Added lines")
        case .deleted: return L("Removed lines")
        case .heading: return L("Headings and sections")
        }
    }
    /// CSS class of the span.
    public var css: String {
        switch self {
        case .keyword: return "k"; case .type: return "t"; case .literal: return "c"; case .string: return "s"; case .number: return "n"
        case .comment: return "m"; case .meta: return "p"; case .tag: return "g"; case .attribute: return "a"; case .function: return "f"
        case .variable: return "v"; case .regex: return "r"; case .operatorSign: return "o"; case .inserted: return "i"; case .deleted: return "d"
        case .heading: return "h"
        }
    }
}

public struct TokenStyle: Codable, Equatable, Sendable {
    public var color: String
    public var bold = false
    public var italic = false
    public var underline = false
    public init(_ color: String, bold: Bool = false, italic: Bool = false, underline: Bool = false) {
        self.color = color; self.bold = bold; self.italic = italic; self.underline = underline
    }
}

/// A code colour scheme. Built-in schemes can only be duplicated; the user's own are kept in the settings.
public struct CodeTheme: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var dark: Bool
    public var background: String
    public var foreground: String
    public var lineNumber: String
    public var styles: [String: TokenStyle]
    public var builtIn = false
    public var note = ""

    public init(id: String, name: String, dark: Bool, background: String, foreground: String, lineNumber: String,
                styles: [TokenKind: TokenStyle], builtIn: Bool = false, note: String = "") {
        self.id = id; self.name = name; self.dark = dark; self.background = background; self.foreground = foreground
        self.lineNumber = lineNumber; self.builtIn = builtIn; self.note = note
        self.styles = Dictionary(uniqueKeysWithValues: styles.map { ($0.key.rawValue, $0.value) })
    }

    public func style(_ k: TokenKind) -> TokenStyle? { styles[k.rawValue] }

    /// Our own schemes (colours picked for this app).
    public static let builtIns: [CodeTheme] = [
        CodeTheme(id: "paper", name: "Paper", dark: false, background: "#FFFFFF", foreground: "#24292E", lineNumber: "#A0A7B0", styles: [
            .keyword: TokenStyle("#B4237A", bold: true), .type: TokenStyle("#6F42C1"), .literal: TokenStyle("#005CC5"), .string: TokenStyle("#0A7D32"),
            .number: TokenStyle("#1750EB"), .comment: TokenStyle("#6A737D", italic: true), .meta: TokenStyle("#7A5A00"), .tag: TokenStyle("#22863A"),
            .attribute: TokenStyle("#6F42C1"), .function: TokenStyle("#3D5AFE"), .variable: TokenStyle("#B35900"), .regex: TokenStyle("#C2185B"),
            .operatorSign: TokenStyle("#555B63"), .inserted: TokenStyle("#116329"), .deleted: TokenStyle("#B31D28"), .heading: TokenStyle("#005CC5", bold: true)],
            builtIn: true),
        CodeTheme(id: "ink", name: "Ink", dark: true, background: "#1E1F24", foreground: "#D8DEE9", lineNumber: "#5C6370", styles: [
            .keyword: TokenStyle("#FF7AB2", bold: true), .type: TokenStyle("#DABAFF"), .literal: TokenStyle("#79C0FF"), .string: TokenStyle("#A5D6A7"),
            .number: TokenStyle("#D9C97C"), .comment: TokenStyle("#7F8C98", italic: true), .meta: TokenStyle("#FFA14F"), .tag: TokenStyle("#7EE787"),
            .attribute: TokenStyle("#DABAFF"), .function: TokenStyle("#82AAFF"), .variable: TokenStyle("#FFB86C"), .regex: TokenStyle("#F78C6C"),
            .operatorSign: TokenStyle("#A8B1BD"), .inserted: TokenStyle("#7EE787"), .deleted: TokenStyle("#FF7B72"), .heading: TokenStyle("#79C0FF", bold: true)],
            builtIn: true),
        CodeTheme(id: "sand", name: "Sand", dark: false, background: "#FBF7EF", foreground: "#3B3A36", lineNumber: "#B3AA98", styles: [
            .keyword: TokenStyle("#9C3D10", bold: true), .type: TokenStyle("#7B4FA0"), .literal: TokenStyle("#1F6F8B"), .string: TokenStyle("#5E7A1E"),
            .number: TokenStyle("#B5651D"), .comment: TokenStyle("#958D7C", italic: true), .meta: TokenStyle("#8A6D00"), .tag: TokenStyle("#2F7D5B"),
            .attribute: TokenStyle("#7B4FA0"), .function: TokenStyle("#2B5EA7"), .variable: TokenStyle("#A0522D"), .regex: TokenStyle("#B03060"),
            .operatorSign: TokenStyle("#6B665C"), .inserted: TokenStyle("#3F7A1E"), .deleted: TokenStyle("#A8322D"), .heading: TokenStyle("#1F6F8B", bold: true)],
            builtIn: true),
        CodeTheme(id: "harbor", name: "Harbor", dark: true, background: "#14202B", foreground: "#C9D6E2", lineNumber: "#4D6070", styles: [
            .keyword: TokenStyle("#5FB3F9", bold: true), .type: TokenStyle("#4FD1C5"), .literal: TokenStyle("#F6AD55"), .string: TokenStyle("#9AE6B4"),
            .number: TokenStyle("#FBD38D"), .comment: TokenStyle("#6B8293", italic: true), .meta: TokenStyle("#F687B3"), .tag: TokenStyle("#68D391"),
            .attribute: TokenStyle("#4FD1C5"), .function: TokenStyle("#90CDF4"), .variable: TokenStyle("#FEB2B2"), .regex: TokenStyle("#F6AD55"),
            .operatorSign: TokenStyle("#A0AEC0"), .inserted: TokenStyle("#68D391"), .deleted: TokenStyle("#FC8181"), .heading: TokenStyle("#5FB3F9", bold: true)],
            builtIn: true),
        CodeTheme(id: "contrast-light", name: "High Contrast Light", dark: false, background: "#FFFFFF", foreground: "#000000", lineNumber: "#595959", styles: [
            .keyword: TokenStyle("#0000B0", bold: true), .type: TokenStyle("#6A0DAD", bold: true), .literal: TokenStyle("#8B0000", bold: true), .string: TokenStyle("#005A00"),
            .number: TokenStyle("#8B0000"), .comment: TokenStyle("#4B4B4B", italic: true), .meta: TokenStyle("#7A3E00"), .tag: TokenStyle("#0000B0"),
            .attribute: TokenStyle("#6A0DAD"), .function: TokenStyle("#00008B", underline: false), .variable: TokenStyle("#7A3E00"), .regex: TokenStyle("#8B0000"),
            .operatorSign: TokenStyle("#000000"), .inserted: TokenStyle("#005A00", bold: true), .deleted: TokenStyle("#B00000", bold: true), .heading: TokenStyle("#0000B0", bold: true, underline: true)],
            builtIn: true),
        CodeTheme(id: "contrast-dark", name: "High Contrast Dark", dark: true, background: "#000000", foreground: "#FFFFFF", lineNumber: "#B0B0B0", styles: [
            .keyword: TokenStyle("#7FD4FF", bold: true), .type: TokenStyle("#E0A8FF", bold: true), .literal: TokenStyle("#FFD866", bold: true), .string: TokenStyle("#9CFF9C"),
            .number: TokenStyle("#FFD866"), .comment: TokenStyle("#C8C8C8", italic: true), .meta: TokenStyle("#FFB070"), .tag: TokenStyle("#7FD4FF"),
            .attribute: TokenStyle("#E0A8FF"), .function: TokenStyle("#B5E3FF"), .variable: TokenStyle("#FFB070"), .regex: TokenStyle("#FFD866"),
            .operatorSign: TokenStyle("#FFFFFF"), .inserted: TokenStyle("#9CFF9C", bold: true), .deleted: TokenStyle("#FF8080", bold: true), .heading: TokenStyle("#7FD4FF", bold: true, underline: true)],
            builtIn: true),
    ]
}

/// What one format may change compared with the general settings.
public struct FormatOverride: Codable, Equatable, Sendable {
    /// Language used for colours: "" = automatic (from the file name), "plain" = no colours.
    public var language = ""
    public var themeLight = ""
    public var themeDark = ""
    public var wrap: WrapMode?
    public var lineNumbers: LineNumbers?
    public var fontSize: Double?
    public var css = ""
    public init() {}
    public var isEmpty: Bool { self == FormatOverride() }
}

/// "Files named like this are coloured as that language."
public struct NameRule: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID().uuidString
    /// A wildcard pattern (`*.conf`, `Dockerfile*`) or, with `regex`, a regular expression.
    public var pattern = ""
    public var regex = false
    public var caseSensitive = false
    public var language = "plain"
    public init(pattern: String = "", regex: Bool = false, caseSensitive: Bool = false, language: String = "plain") {
        self.pattern = pattern; self.regex = regex; self.caseSensitive = caseSensitive; self.language = language
    }

    public func matches(_ name: String) -> Bool {
        guard !pattern.isEmpty else { return false }
        var opts: String.CompareOptions = [.regularExpression]
        if !caseSensitive { opts.insert(.caseInsensitive) }
        if regex { return name.range(of: pattern, options: opts) != nil }
        var re = "^"
        for c in pattern {
            switch c {
            case "*": re += ".*"
            case "?": re += "."
            default: re += NSRegularExpression.escapedPattern(for: String(c))
            }
        }
        return name.range(of: re + "$", options: opts) != nil
    }

    /// Whether the pattern can be used (a broken regular expression can't).
    public var isValid: Bool { !regex || (try? NSRegularExpression(pattern: pattern)) != nil }
}

public struct PreferredSize: Codable, Equatable, Sendable {
    public var automatic = true
    public var width = 960
    public var height = 1000
    public init() {}
}

/// Everything the previews read. Stored as the tool's settings value and copied to `Previews/settings.json` in the
/// app's data folder, where the extensions read it at every preview (changes apply to the next preview at once).
public struct PreviewSettings: Codable, Equatable, Sendable {
    /// False while the Previews tool is switched off: the extensions then leave every file to macOS.
    public var enabled = true
    /// Format or language ids whose preview is off (left to macOS).
    public var previewsOff: [String] = []
    /// Format ids with content thumbnails (Finder icons).
    public var thumbnails: [String] = ["svg", "qoi", "stl", "obj", "gcode", "bgcode"]
    public var appearance: PreviewAppearance = .system
    /// Web page (every feature) or rich text (lighter: code and Markdown only, light colours).
    public var engine: PreviewEngine = .web

    // Text and code
    /// Font family; "" = the system's monospaced font.
    public var font = ""
    public var fontSize: Double = 13
    public var wrap: WrapMode = .soft
    public var wrapColumn = 80
    public var indentWrapped = true
    /// With wrapping off, still wrap files that are one very long line (minified).
    public var wrapMinified = true
    public var lineNumbers: LineNumbers = .shown
    /// Tab width: 0 = leave tabs as they are.
    public var tabWidth = 4
    public var indentGuides = false
    public var themeLight = "paper"
    public var themeDark = "ink"
    public var prettyPrint = false
    public var jsonAsTree = true
    public var csvHeaderRow = true
    public var csvRowLimit = 5000
    public var convertLineEndings = true
    public var repairUTF8 = true
    /// Show at most this much of a text file (KB, 1 KB = 1024 bytes); 0 = no limit. Bigger files show their start.
    public var sizeLimitKB = 8192
    public var binaries: BinaryHandling = .system
    public var footer = false
    public var debug = false
    public var customCSS = ""
    public var preferredSize = PreferredSize()

    public var markdown = MarkdownOptions()

    // Pictures
    public var background: ImageBackground = .system
    public var backgroundColor = "#FFFFFF"
    public var checkerShade: CheckerShade = .light

    // 3D
    public var modelColor = "#FFC924"

    public var overrides: [String: FormatOverride] = [:]
    public var userThemes: [CodeTheme] = []
    /// File-name rules checked before the extension (e.g. `*.conf` → INI, `Jenkinsfile*` → Groovy).
    public var nameRules: [NameRule] = []

    public init() {}

    /// The language a name rule gives this file name, if any.
    public func ruleLanguage(for fileName: String) -> String? {
        nameRules.first { $0.matches(fileName) }?.language
    }

    public func isPreviewOn(_ id: String) -> Bool { !previewsOff.contains(id) }
    public func isThumbnailOn(_ id: String) -> Bool { thumbnails.contains(id) }
    public func override(_ id: String) -> FormatOverride { overrides[id] ?? FormatOverride() }

    public var allThemes: [CodeTheme] { CodeTheme.builtIns + userThemes }
    public func theme(_ id: String, dark: Bool) -> CodeTheme {
        if let t = allThemes.first(where: { $0.id == id }) { return t }
        return dark ? CodeTheme.builtIns[1] : CodeTheme.builtIns[0]
    }

    /// Settings a theme is used by (for the warning before deleting it), in plain words.
    public func usesOfTheme(_ id: String) -> [String] {
        var out: [String] = []
        if themeLight == id { out.append(L("Light scheme for all code")) }
        if themeDark == id { out.append(L("Dark scheme for all code")) }
        for (k, o) in overrides.sorted(by: { $0.key < $1.key }) {
            let name = PreviewFormats.title(of: k)
            if o.themeLight == id { out.append(Lf(L("%@ (light)"), name)) }
            if o.themeDark == id { out.append(Lf(L("%@ (dark)"), name)) }
        }
        return out
    }

    /// Removes a user theme; every setting that used it falls back to the built-in Paper (light) or Ink (dark).
    public mutating func deleteTheme(_ id: String) {
        guard let i = userThemes.firstIndex(where: { $0.id == id }) else { return }
        userThemes.remove(at: i)
        if themeLight == id { themeLight = "paper" }
        if themeDark == id { themeDark = "ink" }
        for k in overrides.keys {
            if overrides[k]?.themeLight == id { overrides[k]?.themeLight = "" }
            if overrides[k]?.themeDark == id { overrides[k]?.themeDark = "" }
        }
    }

    /// A fresh id for a copy of a theme.
    public func newThemeID(from base: String) -> String {
        var n = 1
        while allThemes.contains(where: { $0.id == "\(base)-\(n)" }) { n += 1 }
        return "\(base)-\(n)"
    }

    // MARK: File shared with the extensions

    public static let folderName = "Previews"
    public static let fileName = "settings.json"

    public func encoded() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(self)) ?? Data("{}".utf8)
    }

    /// Reads the shared file; missing keys take their defaults, unknown keys are ignored, a damaged file gives the
    /// defaults (and `damaged` true, so the preview can say so).
    public static func read(_ data: Data?) -> (settings: PreviewSettings, damaged: Bool) {
        guard let data else { return (PreviewSettings(), false) }
        guard let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return (PreviewSettings(), true) }
        let base = (try? JSONSerialization.jsonObject(with: PreviewSettings().encoded())) as? [String: Any] ?? [:]
        let merged = merge(base, stored)
        guard let d = try? JSONSerialization.data(withJSONObject: merged),
              let s = try? JSONDecoder().decode(PreviewSettings.self, from: d) else { return (PreviewSettings(), true) }
        return (s, false)
    }

    private static func merge(_ base: [String: Any], _ top: [String: Any]) -> [String: Any] {
        var out = base
        for (k, v) in top {
            if let b = base[k] as? [String: Any], let t = v as? [String: Any] { out[k] = merge(b, t) } else { out[k] = v }
        }
        return out
    }
}

// Tolerant decoding for values kept inside dictionaries and lists (the settings merge only fills in the top-level
// defaults): a missing key takes its default instead of making the whole settings value unreadable.
extension FormatOverride {
    enum CodingKeys: String, CodingKey { case language, themeLight, themeDark, wrap, lineNumbers, fontSize, css }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        language = (try? c.decodeIfPresent(String.self, forKey: .language)) ?? ""
        themeLight = (try? c.decodeIfPresent(String.self, forKey: .themeLight)) ?? ""
        themeDark = (try? c.decodeIfPresent(String.self, forKey: .themeDark)) ?? ""
        wrap = try? c.decodeIfPresent(WrapMode.self, forKey: .wrap)
        lineNumbers = try? c.decodeIfPresent(LineNumbers.self, forKey: .lineNumbers)
        fontSize = try? c.decodeIfPresent(Double.self, forKey: .fontSize)
        css = (try? c.decodeIfPresent(String.self, forKey: .css)) ?? ""
    }
}

extension NameRule {
    enum CodingKeys: String, CodingKey { case id, pattern, regex, caseSensitive, language }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(pattern: (try? c.decodeIfPresent(String.self, forKey: .pattern)) ?? "",
                  regex: (try? c.decodeIfPresent(Bool.self, forKey: .regex)) ?? false,
                  caseSensitive: (try? c.decodeIfPresent(Bool.self, forKey: .caseSensitive)) ?? false,
                  language: (try? c.decodeIfPresent(String.self, forKey: .language)) ?? "plain")
        if let i = try? c.decodeIfPresent(String.self, forKey: .id) { id = i }
    }
}

extension TokenStyle {
    enum CodingKeys: String, CodingKey { case color, bold, italic, underline }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(String.self, forKey: .color),
                  bold: (try? c.decodeIfPresent(Bool.self, forKey: .bold)) ?? false,
                  italic: (try? c.decodeIfPresent(Bool.self, forKey: .italic)) ?? false,
                  underline: (try? c.decodeIfPresent(Bool.self, forKey: .underline)) ?? false)
    }
}

extension CodeTheme {
    enum CodingKeys: String, CodingKey { case id, name, dark, background, foreground, lineNumber, styles, builtIn, note }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let dark = (try? c.decodeIfPresent(Bool.self, forKey: .dark)) ?? false
        self.init(id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name), dark: dark,
                  background: (try? c.decodeIfPresent(String.self, forKey: .background)) ?? (dark ? "#1E1F24" : "#FFFFFF"),
                  foreground: (try? c.decodeIfPresent(String.self, forKey: .foreground)) ?? (dark ? "#D8DEE9" : "#24292E"),
                  lineNumber: (try? c.decodeIfPresent(String.self, forKey: .lineNumber)) ?? "#8A8F98",
                  styles: [:], builtIn: false,
                  note: (try? c.decodeIfPresent(String.self, forKey: .note)) ?? "")
        let raw = (try? c.decodeIfPresent([String: TokenStyle].self, forKey: .styles)) ?? [:]
        styles = raw.filter { TokenKind(rawValue: $0.key) != nil }
        builtIn = (try? c.decodeIfPresent(Bool.self, forKey: .builtIn)) ?? false
    }

    /// A theme file (export/import). Import refuses anything that isn't a theme.
    public func exported() -> Data {
        var t = self
        t.builtIn = false
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(t)) ?? Data()
    }

    public static func imported(_ data: Data) -> CodeTheme? {
        guard var t = try? JSONDecoder().decode(CodeTheme.self, from: data), !t.id.isEmpty, !t.name.isEmpty,
              PreviewColor.parse(t.background) != nil, PreviewColor.parse(t.foreground) != nil else { return nil }
        t.builtIn = false
        return t
    }
}

/// `#RGB` / `#RRGGBB` colours as 0…1 components.
public enum PreviewColor {
    public static func parse(_ s: String) -> (r: Double, g: Double, b: Double)? {
        var h = s.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }
    public static func string(_ r: Double, _ g: Double, _ b: Double) -> String {
        func c(_ x: Double) -> Int { max(0, min(255, Int((x * 255).rounded()))) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }
}
