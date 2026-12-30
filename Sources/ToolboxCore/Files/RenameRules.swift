import Foundation

/// Which way of renaming the batch-rename window uses. `rules` is the full editor; the others are the quick modes
/// Finder users know, plus a pattern mode and editing every name as text.
public enum RenameMode: String, Codable, CaseIterable, Sendable {
    case rules, replaceText, addText, format, pattern, text
    public var title: String {
        switch self {
        case .rules: return L("Rules")
        case .replaceText: return L("Replace Text")
        case .addText: return L("Add Text")
        case .format: return L("Format")
        case .pattern: return L("Pattern")
        case .text: return L("Edit as Text")
        }
    }
}

public enum RenameScope: String, Codable, CaseIterable, Sendable {
    case nameOnly, nameAndExtension, extensionOnly
    public var title: String {
        switch self {
        case .nameOnly: return L("Name only")
        case .nameAndExtension: return L("Name and extension")
        case .extensionOnly: return L("Extension only")
        }
    }
}

public enum TextCase: String, Codable, CaseIterable, Sendable {
    case none, lower, upper, sentence, title, capitalized
    public var title: String {
        switch self {
        case .none: return L("Leave as it is")
        case .lower: return L("lowercase")
        case .upper: return L("UPPERCASE")
        case .sentence: return L("Sentence case")
        case .title: return L("Title Case")
        case .capitalized: return L("Capitalize Each Word")
        }
    }
}

public enum FileDateSource: String, Codable, CaseIterable, Sendable {
    case created, modified, accessed
    public var title: String {
        switch self {
        case .created: return L("Created")
        case .modified: return L("Modified")
        case .accessed: return L("Last opened")
        }
    }
}

public enum MetadataSource: String, Codable, CaseIterable, Sendable {
    case exif, xmp
    public var title: String { self == .exif ? L("EXIF (camera)") : L("XMP (document)") }
}

public enum FormatStyle: String, Codable, CaseIterable, Sendable {
    case nameAndIndex, nameAndCounter, nameAndDate
    public var title: String {
        switch self {
        case .nameAndIndex: return L("Name and Index")
        case .nameAndCounter: return L("Name and Counter")
        case .nameAndDate: return L("Name and Date")
        }
    }
}

public enum TextPosition: String, Codable, CaseIterable, Sendable {
    case before, after
    public var title: String { self == .before ? L("Before name") : L("After name") }
}

/// What happens when a new name is already taken.
public enum NameClash: String, Codable, CaseIterable, Sendable {
    case addNumber, skip
    public var title: String { self == .addNumber ? L("Add a number (name 2)") : L("Skip the item") }
}

/// Every option of the batch-rename window (saved as it changes when "Remember" is on, and in presets).
public struct RenameOptions: Codable, Equatable, Sendable {
    public var mode: RenameMode = .rules
    // Rules
    public var search = ""
    public var replace = ""
    public var useRegex = false
    public var matchAll = true
    public var caseSensitive = false
    public var ignoreDiacritics = false
    public var scope: RenameScope = .nameOnly
    public var includeFiles = true
    public var includeFolders = true
    public var includeSubfolders = true
    public var textCase: TextCase = .none
    /// Leading spaces and trailing spaces and dots are removed (visible option, on by default).
    public var trim = true
    public var collapseSpaces = false
    public var enumerate = true
    public var randomValues = false
    public var dateSource: FileDateSource = .created
    public var metadataSource: MetadataSource = .exif
    // Quick modes
    public var addText = ""
    public var addPosition: TextPosition = .after
    public var formatStyle: FormatStyle = .nameAndIndex
    public var formatName = ""
    public var formatPosition: TextPosition = .after
    public var formatStart = 1
    public var formatDigits = 5
    public var formatDate = "yyyy-MM-dd"
    public var patternFrom = "*"
    public var patternTo = "%1"
    // Shared
    public var clash: NameClash = .addNumber

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = RenameOptions()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        mode = v(.mode, d.mode); search = v(.search, d.search); replace = v(.replace, d.replace)
        useRegex = v(.useRegex, d.useRegex); matchAll = v(.matchAll, d.matchAll); caseSensitive = v(.caseSensitive, d.caseSensitive)
        ignoreDiacritics = v(.ignoreDiacritics, d.ignoreDiacritics); scope = v(.scope, d.scope)
        includeFiles = v(.includeFiles, d.includeFiles); includeFolders = v(.includeFolders, d.includeFolders)
        includeSubfolders = v(.includeSubfolders, d.includeSubfolders); textCase = v(.textCase, d.textCase)
        trim = v(.trim, d.trim); collapseSpaces = v(.collapseSpaces, d.collapseSpaces); enumerate = v(.enumerate, d.enumerate)
        randomValues = v(.randomValues, d.randomValues); dateSource = v(.dateSource, d.dateSource)
        metadataSource = v(.metadataSource, d.metadataSource); addText = v(.addText, d.addText)
        addPosition = v(.addPosition, d.addPosition); formatStyle = v(.formatStyle, d.formatStyle)
        formatName = v(.formatName, d.formatName); formatPosition = v(.formatPosition, d.formatPosition)
        formatStart = v(.formatStart, d.formatStart); formatDigits = v(.formatDigits, d.formatDigits)
        formatDate = v(.formatDate, d.formatDate); patternFrom = v(.patternFrom, d.patternFrom)
        patternTo = v(.patternTo, d.patternTo); clash = v(.clash, d.clash)
    }
}

/// What the engine knows about one item (read from disk by `RenameListing`, made up in tests).
public struct RenameItemInfo: Equatable, Sendable {
    public var name: String
    public var isFolder: Bool
    public var created: Date?
    public var modified: Date?
    public var accessed: Date?
    public init(name: String, isFolder: Bool = false, created: Date? = nil, modified: Date? = nil, accessed: Date? = nil) {
        self.name = name; self.isFolder = isFolder; self.created = created; self.modified = modified; self.accessed = accessed
    }
    func date(_ s: FileDateSource) -> Date? {
        switch s { case .created: return created ?? modified; case .modified: return modified; case .accessed: return accessed ?? modified }
    }
}

/// Builds new names from the options. Pure: the item, its position among matched items, and the metadata reader.
public struct RenameEngine {
    public var options: RenameOptions
    public var locale: Locale
    public var calendar: Calendar
    /// Photo metadata for an item (only asked for image files; nil = none).
    public var metadata: (Int) -> [String: String]?
    public var random: () -> UInt64

    public init(options: RenameOptions, locale: Locale = .current, calendar: Calendar = .current,
                metadata: @escaping (Int) -> [String: String]? = { _ in nil },
                random: @escaping () -> UInt64 = { UInt64.random(in: 0...UInt64.max) }) {
        self.options = options; self.locale = locale; self.calendar = calendar; self.metadata = metadata; self.random = random
    }

    // MARK: Regular expression

    /// Why the search can't be used (an invalid regular expression), or nil.
    public var searchError: String? {
        guard options.mode == .rules, options.useRegex, !options.search.isEmpty else { return nil }
        do { _ = try NSRegularExpression(pattern: options.search, options: regexOptions) ; return nil }
        catch { return L("The regular expression isn't valid. Check brackets, and put a \\ before special characters you mean literally.") }
    }

    var regexOptions: NSRegularExpression.Options { options.caseSensitive ? [] : [.caseInsensitive] }

    // MARK: Splitting names

    /// The part the rules work on, and how to put the name back together.
    public static func split(_ name: String, isFolder: Bool, scope: RenameScope) -> (part: String, rebuild: (String) -> String)? {
        if isFolder {
            // Folders always use the whole name; "extension only" leaves them alone.
            if scope == .extensionOnly { return nil }
            return (name, { $0 })
        }
        let ns = name as NSString
        let ext = ns.pathExtension
        // A leading dot (".profile") is part of the name, not an extension.
        let hasExt = !ext.isEmpty && ns.deletingPathExtension.count > 0
        switch scope {
        case .nameAndExtension: return (name, { $0 })
        case .nameOnly:
            guard hasExt else { return (name, { $0 }) }
            return (ns.deletingPathExtension, { $0 + "." + ext })
        case .extensionOnly:
            guard hasExt else { return nil }
            let base = ns.deletingPathExtension
            return (ext, { $0.isEmpty ? base : base + "." + $0 })
        }
    }

    // MARK: Rules mode

    /// Whether the search finds anything in this name (counters advance only on matched items).
    public func matches(_ info: RenameItemInfo) -> Bool {
        guard let (part, _) = RenameEngine.split(info.name, isFolder: info.isFolder, scope: options.scope) else { return false }
        if options.search.isEmpty { return false }
        if options.useRegex {
            guard let re = try? NSRegularExpression(pattern: options.search, options: regexOptions) else { return false }
            return re.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)) != nil
        }
        return part.range(of: options.search, options: plainOptions) != nil
    }

    var plainOptions: String.CompareOptions {
        var o: String.CompareOptions = []
        if !options.caseSensitive { o.insert(.caseInsensitive) }
        if options.ignoreDiacritics { o.insert(.diacriticInsensitive) }
        return o
    }

    /// The new name for an item in rules mode. `matchIndex` counts matched items before this one.
    public func rulesName(_ info: RenameItemInfo, index: Int, matchIndex: Int) -> String {
        guard let (part, rebuild) = RenameEngine.split(info.name, isFolder: info.isFolder, scope: options.scope) else { return info.name }
        var out = part
        if !options.search.isEmpty {
            let replacement = expand(options.replace, info: info, index: index, counterIndex: matchIndex, forRegex: options.useRegex)
            if options.useRegex {
                if let re = try? NSRegularExpression(pattern: options.search, options: regexOptions) {
                    let ns = part as NSString
                    let matches = re.matches(in: part, range: NSRange(location: 0, length: ns.length))
                    let use = options.matchAll ? matches : Array(matches.prefix(1))
                    let result = NSMutableString(string: part)
                    for m in use.reversed() {
                        let piece = re.replacementString(for: m, in: part, offset: 0, template: replacement)
                        result.replaceCharacters(in: m.range, with: piece)
                    }
                    out = result as String
                }
            } else {
                out = RenameEngine.replacePlain(part, search: options.search, with: replacement, options: plainOptions, all: options.matchAll)
            }
        }
        out = applyCase(out)
        return finish(rebuild(out), original: info.name)
    }

    static func replacePlain(_ s: String, search: String, with r: String, options: String.CompareOptions, all: Bool) -> String {
        var out = ""
        var rest = s[...]
        while let range = rest.range(of: search, options: options) {
            out += rest[..<range.lowerBound] + r
            rest = rest[range.upperBound...]
            if !all || range.isEmpty { break }
        }
        return out + rest
    }

    // MARK: Quick modes

    public func newName(_ info: RenameItemInfo, index: Int, matchIndex: Int) -> String {
        switch options.mode {
        case .rules: return rulesName(info, index: index, matchIndex: matchIndex)
        case .replaceText:
            guard !options.search.isEmpty, let (part, rebuild) = RenameEngine.split(info.name, isFolder: info.isFolder, scope: options.scope) else { return info.name }
            return finish(rebuild(RenameEngine.replacePlain(part, search: options.search, with: options.replace, options: plainOptions, all: true)), original: info.name)
        case .addText:
            guard !options.addText.isEmpty, let (part, rebuild) = RenameEngine.split(info.name, isFolder: info.isFolder, scope: .nameOnly) else { return info.name }
            let text = expand(options.addText, info: info, index: index, counterIndex: index, forRegex: false)
            return finish(rebuild(options.addPosition == .before ? text + part : part + text), original: info.name)
        case .format:
            guard let (part, rebuild) = RenameEngine.split(info.name, isFolder: info.isFolder, scope: .nameOnly) else { return info.name }
            let base = options.formatName.isEmpty ? part : options.formatName
            let value: String
            switch options.formatStyle {
            case .nameAndIndex: value = String(options.formatStart + index)
            case .nameAndCounter: value = RenameEngine.pad(options.formatStart + index, options.formatDigits)
            case .nameAndDate:
                let f = DateFormatter()
                f.locale = locale; f.calendar = calendar; f.dateFormat = options.formatDate
                value = f.string(from: info.date(options.dateSource) ?? Date()).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
            }
            return finish(rebuild(options.formatPosition == .before ? value + " " + base : base + " " + value), original: info.name)
        case .pattern:
            guard let (part, rebuild) = RenameEngine.split(info.name, isFolder: info.isFolder, scope: options.scope),
                  let groups = RenameEngine.patternGroups(options.patternFrom, part, caseSensitive: options.caseSensitive) else { return info.name }
            var out = ""
            let to = Array(options.patternTo)
            var i = 0
            while i < to.count {
                if to[i] == "%", i + 1 < to.count, let n = to[i + 1].wholeNumberValue, n >= 1 {
                    out += n <= groups.count ? groups[n - 1] : ""
                    i += 2
                } else { out.append(to[i]); i += 1 }
            }
            out = expand(out, info: info, index: index, counterIndex: index, forRegex: false)
            return finish(rebuild(applyCase(out)), original: info.name)
        case .text:
            return info.name // filled from the edited lines by the plan
        }
    }

    /// "Old name" pattern: `*` is any text, `?` one character; each becomes %1, %2… in order. Nil = no match.
    public static func patternGroups(_ pattern: String, _ name: String, caseSensitive: Bool) -> [String]? {
        var re = "^"
        for ch in pattern {
            switch ch {
            case "*": re += "(.*?)"
            case "?": re += "(.)"
            default: re += NSRegularExpression.escapedPattern(for: String(ch))
            }
        }
        re += "$"
        guard let r = try? NSRegularExpression(pattern: re, options: caseSensitive ? [] : [.caseInsensitive]),
              let m = r.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
        return (1..<max(1, m.numberOfRanges)).map { i in Range(m.range(at: i), in: name).map { String(name[$0]) } ?? "" }
    }

    // MARK: Case and tidying

    static let minorWords: Set<String> = ["a", "an", "the", "and", "but", "or", "nor", "for", "so", "yet", "at", "by", "in",
                                          "of", "off", "on", "per", "to", "up", "via", "as", "from", "into", "with", "over"]

    public func applyCase(_ s: String) -> String {
        switch options.textCase {
        case .none: return s
        case .lower: return s.lowercased(with: locale)
        case .upper: return s.uppercased(with: locale)
        case .sentence:
            let lower = s.lowercased(with: locale)
            guard let i = lower.firstIndex(where: { $0.isLetter }) else { return lower }
            return lower[..<i] + String(lower[i]).uppercased(with: locale) + lower[lower.index(after: i)...]
        case .capitalized: return RenameEngine.mapWords(s.lowercased(with: locale)) { w, _ in w.prefix(1).uppercased(with: locale) + w.dropFirst() }
        case .title:
            return RenameEngine.mapWords(s.lowercased(with: locale)) { w, first in
                first || !RenameEngine.minorWords.contains(w) ? w.prefix(1).uppercased(with: locale) + w.dropFirst() : w
            }
        }
    }

    /// Maps each run of letters and digits; separators stay.
    static func mapWords(_ s: String, _ f: (String, Bool) -> String) -> String {
        var out = "", word = "", first = true
        func flush() { if !word.isEmpty { out += f(word, first); first = false; word = "" } }
        for ch in s {
            if ch.isLetter || ch.isNumber || ch == "'" || ch == "’" { word.append(ch) } else { flush(); out.append(ch) }
        }
        flush()
        return out
    }

    func finish(_ name: String, original: String) -> String {
        var n = name
        if options.collapseSpaces { while n.contains("  ") { n = n.replacingOccurrences(of: "  ", with: " ") } }
        if options.trim {
            n = String(n.drop { $0 == " " || $0 == "\u{00A0}" })
            while let last = n.last, last == " " || last == "." || last == "\u{00A0}" { n.removeLast() }
        }
        return n
    }

    static func pad(_ n: Int, _ digits: Int) -> String {
        let s = String(abs(n))
        return (n < 0 ? "-" : "") + String(repeating: "0", count: max(0, digits - s.count)) + s
    }

    // MARK: Tokens

    /// Date and time tokens (24), longest first so `$YYYY` wins over `$YY` and `$Y`.
    public static let dateTokens: [(token: String, format: String, help: String)] = [
        ("$YYYY", "yyyy", L("Year, four digits (2026)")), ("$YY", "yy", L("Year, two digits (26)")), ("$Y", "y", L("Year, as few digits as needed")),
        ("$MMMM", "LLLL", L("Month name (December)")), ("$MMM", "LLL", L("Short month name (Dec)")), ("$MM", "MM", L("Month, two digits (07)")), ("$M", "M", L("Month (7)")),
        ("$DDDD", "EEEE", L("Day name (Friday)")), ("$DDD", "EEE", L("Short day name (Fri)")), ("$DD", "dd", L("Day of month, two digits (05)")), ("$D", "d", L("Day of month (5)")),
        ("$hh", "HH", L("Hour, 24-hour clock, two digits (09, 21)")), ("$h", "H", L("Hour, 24-hour clock (9, 21)")),
        ("$HH", "hh", L("Hour, 12-hour clock, two digits (09)")), ("$H", "h", L("Hour, 12-hour clock (9)")),
        ("$TT", "a", L("AM or PM")), ("$tt", "a", L("am or pm")),
        ("$mm", "mm", L("Minute, two digits (04)")), ("$m", "m", L("Minute (4)")),
        ("$ss", "ss", L("Second, two digits (08)")), ("$s", "s", L("Second (8)")),
        ("$fff", "SSS", L("Milliseconds (123)")), ("$ff", "SS", L("Hundredths of a second (12)")), ("$f", "S", L("Tenths of a second (1)")),
    ]

    /// Photo metadata tokens (EXIF and XMP); a missing value leaves the token as it is.
    public static let exifTokens: [(token: String, help: String)] = [
        ("$CAMERA_MAKE", L("Camera maker")), ("$CAMERA_MODEL", L("Camera model")), ("$LENS", L("Lens")), ("$ISO", L("ISO speed")),
        ("$APERTURE", L("Aperture (f/2.8)")), ("$SHUTTER", L("Shutter speed (1/250)")), ("$FOCAL", L("Focal length (35mm)")),
        ("$FLASH", L("Flash fired (Flash / No flash)")), ("$WIDTH", L("Width in pixels")), ("$HEIGHT", L("Height in pixels")),
        ("$AUTHOR", L("Artist")), ("$COPYRIGHT", L("Copyright")), ("$LATITUDE", L("Latitude")), ("$LONGITUDE", L("Longitude")),
        ("$ALTITUDE", L("Altitude (m)")), ("$EXPOSURE_BIAS", L("Exposure bias")), ("$ORIENTATION", L("Orientation")),
        ("$COLOR_SPACE", L("Colour space")),
        ("$TAKEN_YYYY", L("Date taken: year")), ("$TAKEN_MM", L("Date taken: month")), ("$TAKEN_DD", L("Date taken: day")),
        ("$TAKEN_hh", L("Date taken: hour")), ("$TAKEN_mm", L("Date taken: minute")), ("$TAKEN_ss", L("Date taken: second")),
    ]
    public static let xmpTokens: [(token: String, help: String)] = [
        ("$TITLE", L("Title")), ("$DESCRIPTION", L("Description")), ("$CREATOR", L("Creator")), ("$RIGHTS", L("Rights")),
        ("$SUBJECT", L("Subject (keywords)")), ("$CREATOR_TOOL", L("Made with (app)")), ("$DOCUMENT_ID", L("Document id")),
        ("$INSTANCE_ID", L("Instance id")), ("$CREATED_YYYY", L("Created: year")), ("$CREATED_MM", L("Created: month")),
        ("$CREATED_DD", L("Created: day")), ("$CREATED_hh", L("Created: hour")), ("$CREATED_mm", L("Created: minute")),
        ("$CREATED_ss", L("Created: second")),
    ]

    /// Every `$NAME` token, longest first.
    static let allNamedTokens: [String] = (dateTokens.map(\.token) + exifTokens.map(\.token) + xmpTokens.map(\.token))
        .sorted { $0.count > $1.count }

    /// Replaces our tokens in a replacement text. For regex replacements the produced text is escaped for the
    /// template, and `$1`… stay for the capture groups.
    public func expand(_ text: String, info: RenameItemInfo, index: Int, counterIndex: Int, forRegex: Bool) -> String {
        let chars = Array(text)
        var out = ""
        func lit(_ s: String) { out += forRegex ? NSRegularExpression.escapedTemplate(for: s) : s }
        var i = 0
        var meta: [String: String]?
        var metaLoaded = false
        while i < chars.count {
            let c = chars[i]
            if c == "\\" && forRegex && i + 1 < chars.count { out.append(c); out.append(chars[i + 1]); i += 2; continue }
            guard c == "$", i + 1 < chars.count else { lit(String(c)); i += 1; continue }
            let next = chars[i + 1]
            if next == "$" { lit("$"); i += 2; continue }
            if next.isNumber {
                if forRegex { out.append("$"); out.append(next) } else { lit("$" + String(next)) }
                i += 2; continue
            }
            if next == "{", let close = chars[(i + 2)...].firstIndex(of: "}") {
                let body = String(chars[(i + 2)..<close])
                if let v = braceToken(body, counterIndex: counterIndex) { lit(v); i = close + 1; continue }
            }
            let rest = String(chars[i...])
            if let tok = RenameEngine.allNamedTokens.first(where: { rest.hasPrefix($0) }) {
                if let d = RenameEngine.dateTokens.first(where: { $0.token == tok }) {
                    if let date = info.date(options.dateSource) { lit(dateText(date, d)) } else { lit(tok) }
                } else {
                    if !metaLoaded { meta = metadata(index); metaLoaded = true }
                    if let v = meta?[tok], !v.isEmpty { lit(RenameEngine.cleanForName(v)) } else { lit(tok) }
                }
                i += tok.count
                continue
            }
            lit("$"); i += 1
        }
        return out
    }

    func dateText(_ date: Date, _ d: (token: String, format: String, help: String)) -> String {
        let f = DateFormatter()
        f.locale = locale; f.calendar = calendar; f.timeZone = calendar.timeZone
        f.dateFormat = d.format
        let s = f.string(from: date)
        if d.token == "$TT" { return s.uppercased(with: locale) }
        if d.token == "$tt" { return s.lowercased(with: locale) }
        return s
    }

    /// `${}` counters (with start, increment, padding in any combination) and random values.
    func braceToken(_ body: String, counterIndex: Int) -> String? {
        let b = body.replacingOccurrences(of: " ", with: "")
        if b.hasPrefix("rstring") || b == "ruuidv4" {
            guard options.randomValues else { return nil }
            if b == "ruuidv4" { return uuid() }
            let parts = b.split(separator: "=")
            guard parts.count == 2, let n = Int(parts[1]), (0...256).contains(n) else { return nil }
            let set: [Character]
            switch parts[0] {
            case "rstringalnum": set = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
            case "rstringalpha": set = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
            case "rstringdigit": set = Array("0123456789")
            default: return nil
            }
            return String((0..<n).map { _ in set[Int(random() % UInt64(set.count))] })
        }
        guard options.enumerate else { return nil }
        var start = 0, increment = 1, padding = 0
        if !b.isEmpty {
            for part in b.split(separator: ",") {
                let kv = part.split(separator: "=")
                guard kv.count == 2, let n = Int(kv[1]) else { return nil }
                switch kv[0] {
                case "start": start = n
                case "increment": increment = n
                case "padding": padding = max(0, min(n, 32))
                default: return nil
                }
            }
        }
        return RenameEngine.pad(start + increment * counterIndex, padding)
    }

    func uuid() -> String {
        var bytes = (0..<16).map { _ in UInt8(truncatingIfNeeded: random()) }
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let a = Array(hex)
        return String(a[0..<8]) + "-" + String(a[8..<12]) + "-" + String(a[12..<16]) + "-" + String(a[16..<20]) + "-" + String(a[20..<32])
    }

    /// Metadata values made safe for names.
    public static func cleanForName(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        out = out.components(separatedBy: .newlines).joined(separator: " ")
        return out.trimmingCharacters(in: .whitespaces)
    }
}

/// The regular-expression help: 12 snippets, clicking one adds it to Search.
public enum RenameHelp {
    public static let regexSnippets: [(snippet: String, meaning: String)] = [
        ("^", L("Start of the name")), ("$", L("End of the name")), (".", L("Any one character")),
        ("+", L("One or more of the previous")), ("?", L("Zero or one of the previous")), ("*", L("Zero or more of the previous")),
        ("\\d", L("A digit")), ("\\D", L("Anything but a digit")), ("\\w", L("A letter, digit or _")),
        ("\\s", L("A space or tab")), ("\\S", L("Anything but a space")), ("\\b", L("Start or end of a word")),
    ]
    /// Worked examples: search, replace, what it does.
    public static let examples: [(search: String, replace: String, meaning: String)] = [
        ("^", "Draft ", L("Add “Draft ” at the start of every name")),
        ("$", " (old)", L("Add “ (old)” at the end of every name")),
        ("^(.*)(?<!\\.txt)$", "$1.txt", L("Add .txt where it is missing (with Name and extension)")),
        ("(\\d{2})-(\\d{2})-(\\d{4})", "$3-$2-$1", L("Turn 24-12-2026 into 2026-12-24")),
        ("^.{3}", "", L("Remove the first 3 characters")),
        (".{3}$", "", L("Remove the last 3 characters")),
    ]
    public static let counterHelp: [(token: String, meaning: String)] = [
        ("${}", L("A counter: 0, 1, 2…")), ("${start=10}", L("Counting from 10")), ("${increment=5}", L("Counting in steps of 5")),
        ("${padding=3}", L("At least 3 digits: 000, 001…")), ("${start=1,padding=2}", L("Combined: 01, 02…")),
    ]
    public static let randomHelp: [(token: String, meaning: String)] = [
        ("${rstringalnum=8}", L("8 random letters and digits")), ("${rstringalpha=8}", L("8 random letters")),
        ("${rstringdigit=6}", L("6 random digits")), ("${ruuidv4}", L("A random unique id")),
    ]
}
