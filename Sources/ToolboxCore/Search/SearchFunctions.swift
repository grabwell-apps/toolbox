import Foundation

/// Search functions (`size:>10mb`, `dm:today`, `width:>1920` …): their names, what kind of value they take, and
/// whether the index answers them at once or each file has to be read (slow: the window says "Querying…").
public enum SearchFunctions {
    public enum Source: String, Sendable { case index, disk, spotlight }
    public enum ValueType: String, Sendable { case size, number, date, text, flag, extList, duration }

    public struct Function: Sendable {
        public let names: [String]
        public let type: ValueType
        public let source: Source
        public let group: String
        /// Spotlight attribute read for this property (disk functions with a metadata route).
        public let spotlight: String?
        public var canonical: String { names[0] }
        init(_ names: [String], _ type: ValueType, _ source: Source, _ group: String, spotlight: String? = nil) {
            self.names = names; self.type = type; self.source = source; self.group = group; self.spotlight = spotlight
        }
        /// Relative cost: AND terms run cheapest first.
        public var cost: Int {
            switch source {
            case .index: return ["child", "childcount", "childfile", "childfilecount", "childfolder", "childfoldercount", "sibling",
                                 "siblingfile", "siblingfolder"].contains(canonical) ? 20
                : (["descendant", "descendantcount", "descendantfile", "descendantfolder"].contains(canonical) ? 60 : 2)
            case .spotlight: return 30
            case .disk:
                if ["content", "utf8content", "binarycontent", "hexcontent", "allcontent", "linecount", "wordcount", "crc32", "crc64",
                    "md5", "sha1", "sha256", "zipname", "zipcount"].contains(canonical) { return 1000 }
                return 200
            }
        }
    }

    public static let all: [Function] = [
        // Index (instant)
        Function(["size"], .size, .index, "size"),
        Function(["dm", "datemodified", "modified"], .date, .index, "dates"),
        Function(["dc", "datecreated", "created"], .date, .index, "dates"),
        Function(["da", "dateaccessed", "accessed"], .date, .index, "dates"),
        Function(["rc", "recentchange", "daterecentlychanged", "changed"], .date, .index, "dates"),
        Function(["dr", "daterun", "lastrun"], .date, .index, "history"),
        Function(["datedeleted", "deleted", "dd"], .date, .disk, "dates"),
        Function(["runcount"], .number, .index, "history"),
        Function(["dmyear"], .number, .index, "dates"), Function(["dmmonth"], .number, .index, "dates"),
        Function(["dmday"], .number, .index, "dates"), Function(["dmweekday"], .number, .index, "dates"),
        Function(["dmhour"], .number, .index, "dates"),
        Function(["ext", "extension"], .extList, .index, "name"),
        Function(["name"], .text, .index, "name"),
        Function(["stem"], .text, .index, "name"),
        Function(["fullpath", "pathname"], .text, .index, "name"),
        Function(["parent", "infolder", "location"], .text, .index, "name"),
        Function(["parentname"], .text, .index, "name"),
        Function(["ancestor", "insubfolder"], .text, .index, "name"),
        Function(["ancestorname"], .text, .index, "name"),
        Function(["len", "namelength"], .number, .index, "name"),
        Function(["pathlen", "pathlength"], .number, .index, "name"),
        Function(["depth"], .number, .index, "name"),
        Function(["toplevel", "root"], .flag, .index, "name"),
        Function(["child"], .text, .index, "tree"), Function(["childcount"], .number, .index, "tree"),
        Function(["childfile"], .text, .index, "tree"), Function(["childfilecount"], .number, .index, "tree"),
        Function(["childfolder"], .text, .index, "tree"), Function(["childfoldercount"], .number, .index, "tree"),
        Function(["descendant"], .text, .index, "tree"), Function(["descendantcount"], .number, .index, "tree"),
        Function(["descendantfile"], .number, .index, "tree"), Function(["descendantfolder"], .number, .index, "tree"),
        Function(["sibling"], .text, .index, "tree"), Function(["siblingfile"], .text, .index, "tree"), Function(["siblingfolder"], .text, .index, "tree"),
        Function(["empty"], .flag, .index, "tree"),
        Function(["file"], .flag, .index, "attributes"), Function(["folder"], .flag, .index, "attributes"),
        Function(["hidden"], .flag, .index, "attributes"), Function(["locked"], .flag, .index, "attributes"),
        Function(["symlink"], .flag, .index, "attributes"), Function(["package", "bundle"], .flag, .index, "attributes"),
        Function(["vol", "volume", "drive"], .text, .index, "index"),
        Function(["filelist"], .text, .index, "index"),
        Function(["type"], .text, .index, "type"), Function(["kind"], .text, .index, "type"),
        Function(["soundex"], .text, .index, "sound"), Function(["pinyin"], .text, .index, "sound"),
        // Read from each file (slow)
        Function(["alias"], .flag, .disk, "attributes"), Function(["tag", "tags"], .text, .disk, "attributes"),
        Function(["label", "color"], .text, .disk, "attributes"), Function(["exists"], .flag, .disk, "links"),
        Function(["hardlinks", "linkcount"], .number, .disk, "links"), Function(["linktarget", "target"], .text, .disk, "links"),
        Function(["fileid", "inode"], .number, .disk, "links"), Function(["xattr", "xattrname"], .text, .disk, "links"),
        Function(["xattrcount"], .number, .disk, "links"), Function(["cloud", "downloaded"], .text, .disk, "links"),
        Function(["allocsize", "sizeondisk"], .size, .disk, "size"),
        Function(["crc32"], .text, .disk, "hash"), Function(["crc64"], .text, .disk, "hash"), Function(["md5"], .text, .disk, "hash"),
        Function(["sha1"], .text, .disk, "hash"), Function(["sha256"], .text, .disk, "hash"),
        Function(["content", "text"], .text, .disk, "content"), Function(["utf8content"], .text, .disk, "content"),
        Function(["binarycontent"], .text, .disk, "content"), Function(["hexcontent"], .text, .disk, "content"),
        Function(["allcontent"], .text, .disk, "content"),
        Function(["linecount", "lines"], .number, .disk, "content"), Function(["wordcount", "words"], .number, .disk, "content"),
        Function(["encoding"], .text, .disk, "content"), Function(["signature", "magic"], .text, .disk, "content"),
        Function(["width"], .number, .disk, "image", spotlight: "kMDItemPixelWidth"),
        Function(["height"], .number, .disk, "image", spotlight: "kMDItemPixelHeight"),
        Function(["dimensions", "dim"], .text, .disk, "image"),
        Function(["aspectratio"], .number, .disk, "image"),
        Function(["bitdepth"], .number, .disk, "image", spotlight: "kMDItemBitsPerSample"),
        Function(["orientation"], .text, .disk, "image", spotlight: "kMDItemOrientation"),
        Function(["dpi", "resolution"], .number, .disk, "image", spotlight: "kMDItemResolutionWidthDPI"),
        Function(["cameramake", "make"], .text, .disk, "image", spotlight: "kMDItemAcquisitionMake"),
        Function(["cameramodel", "model"], .text, .disk, "image", spotlight: "kMDItemAcquisitionModel"),
        Function(["lens"], .text, .disk, "image", spotlight: "kMDItemLensModel"),
        Function(["datetaken", "dt"], .date, .disk, "image", spotlight: "kMDItemContentCreationDate"),
        Function(["aperture", "fnumber"], .number, .disk, "image", spotlight: "kMDItemFNumber"),
        Function(["exposure", "exposuretime"], .number, .disk, "image", spotlight: "kMDItemExposureTimeSeconds"),
        Function(["iso"], .number, .disk, "image", spotlight: "kMDItemISOSpeed"),
        Function(["flash"], .flag, .disk, "image", spotlight: "kMDItemFlashOnOff"),
        Function(["focallength"], .number, .disk, "image", spotlight: "kMDItemFocalLength"),
        Function(["gps"], .flag, .disk, "image", spotlight: "kMDItemLatitude"),
        Function(["software", "creator"], .text, .disk, "image", spotlight: "kMDItemCreator"),
        Function(["album"], .text, .disk, "audio", spotlight: "kMDItemAlbum"),
        Function(["artist"], .text, .disk, "audio", spotlight: "kMDItemAuthors"),
        Function(["composer"], .text, .disk, "audio", spotlight: "kMDItemComposer"),
        Function(["genre"], .text, .disk, "audio", spotlight: "kMDItemMusicalGenre"),
        Function(["track"], .number, .disk, "audio", spotlight: "kMDItemAudioTrackNumber"),
        Function(["year"], .number, .disk, "audio", spotlight: "kMDItemRecordingYear"),
        Function(["duration", "length"], .duration, .disk, "audio", spotlight: "kMDItemDurationSeconds"),
        Function(["bitrate"], .number, .disk, "audio", spotlight: "kMDItemAudioBitRate"),
        Function(["samplerate"], .number, .disk, "audio", spotlight: "kMDItemAudioSampleRate"),
        Function(["channels"], .number, .disk, "audio", spotlight: "kMDItemAudioChannelCount"),
        Function(["bpm", "tempo"], .number, .disk, "audio", spotlight: "kMDItemTempo"),
        Function(["musickey"], .text, .disk, "audio", spotlight: "kMDItemKeySignature"),
        Function(["publisher"], .text, .disk, "audio", spotlight: "kMDItemPublishers"),
        Function(["framerate"], .number, .disk, "video", spotlight: "kMDItemVideoFrameRate"),
        Function(["codec", "codecs"], .text, .disk, "video", spotlight: "kMDItemCodecs"),
        Function(["videobitrate"], .number, .disk, "video", spotlight: "kMDItemVideoBitRate"),
        Function(["director"], .text, .disk, "video", spotlight: "kMDItemDirector"),
        Function(["producer"], .text, .disk, "video", spotlight: "kMDItemProducer"),
        Function(["title"], .text, .disk, "document", spotlight: "kMDItemTitle"),
        Function(["subject"], .text, .disk, "document", spotlight: "kMDItemSubject"),
        Function(["author", "authors"], .text, .disk, "document", spotlight: "kMDItemAuthors"),
        Function(["company", "organization"], .text, .disk, "document", spotlight: "kMDItemOrganizations"),
        Function(["comment", "comments"], .text, .disk, "document", spotlight: "kMDItemComment"),
        Function(["keywords"], .text, .disk, "document", spotlight: "kMDItemKeywords"),
        Function(["rating"], .number, .disk, "document", spotlight: "kMDItemStarRating"),
        Function(["pages", "pagecount"], .number, .disk, "document", spotlight: "kMDItemNumberOfPages"),
        Function(["language"], .text, .disk, "document", spotlight: "kMDItemLanguages"),
        Function(["copyright"], .text, .disk, "document", spotlight: "kMDItemCopyright"),
        Function(["wherefrom", "url"], .text, .disk, "document", spotlight: "kMDItemWhereFroms"),
        Function(["version"], .text, .disk, "app"), Function(["productname", "appname"], .text, .disk, "app"),
        Function(["bundleid"], .text, .disk, "app"), Function(["signedby", "signer"], .text, .disk, "app"),
        Function(["signedtime"], .date, .disk, "app"), Function(["running"], .flag, .disk, "app"),
        Function(["zipname", "zipfilename"], .text, .disk, "archive"), Function(["zipcount", "zipfilecount"], .number, .disk, "archive"),
        // The system index
        Function(["spotlight", "si", "mdfind"], .text, .spotlight, "index"),
    ]

    static let byName: [String: Function] = {
        var m: [String: Function] = [:]
        for f in all { for n in f.names { m[n] = f } }
        return m
    }()

    public static func canonical(_ name: String) -> String? { byName[name.lowercased()]?.canonical }
    public static func function(_ name: String) -> Function? { byName[name.lowercased()] }

    public static func groupTitle(_ g: String) -> String {
        switch g {
        case "size": return L("Size")
        case "dates": return L("Dates")
        case "history": return L("Run history")
        case "name": return L("Names and paths")
        case "tree": return L("Folders and their contents")
        case "attributes": return L("Attributes and tags")
        case "index": return L("Index")
        case "type": return L("Kind and type")
        case "sound": return L("Sounds-like and pinyin")
        case "links": return L("Links and extended attributes")
        case "hash": return L("Hashes (slow)")
        case "content": return L("Content (slow)")
        case "image": return L("Pictures and cameras")
        case "audio": return L("Audio")
        case "video": return L("Video")
        case "document": return L("Documents")
        case "app": return L("Apps")
        case "archive": return L("Archives")
        default: return g
        }
    }
}

// MARK: - Values

/// Numbers with units: sizes (`10mb`, `1.5GiB`, size words), durations (`3:30`, `2m`, `1h30m`), counts.
public enum ValueParser {
    public static func size(_ s: String, metric: Bool) -> Double? {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        if t.hasPrefix("0x"), let v = UInt64(t.dropFirst(2), radix: 16) { return Double(v) }
        let k: Double = metric ? 1000 : 1024
        let units: [(String, Double)] = [("kib", 1024), ("mib", 1024 * 1024), ("gib", pow(1024, 3)), ("tib", pow(1024, 4)),
                                         ("kb", k), ("mb", k * k), ("gb", pow(k, 3)), ("tb", pow(k, 4)), ("pb", pow(k, 5)),
                                         ("k", k), ("m", k * k), ("g", pow(k, 3)), ("t", pow(k, 4)), ("bytes", 1), ("b", 1)]
        for (u, mult) in units where t.hasSuffix(u) {
            if let v = Double(t.dropLast(u.count).trimmingCharacters(in: .whitespaces)) { return v * mult }
        }
        return Double(t)
    }

    /// Everything-style size words (our own thresholds): empty, tiny, small, medium, large, huge, gigantic.
    public static func sizeWord(_ s: String) -> ClosedRange<Double>? {
        switch s.lowercased() {
        case "empty": return 0...0
        case "tiny": return 0...10_000
        case "small": return 10_001...100_000
        case "medium": return 100_001...1_000_000
        case "large": return 1_000_001...16_000_000
        case "huge": return 16_000_001...128_000_000
        case "gigantic": return 128_000_001...Double.greatestFiniteMagnitude
        default: return nil
        }
    }

    public static func duration(_ s: String) -> Double? {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        if t.contains(":") {
            let parts = t.split(separator: ":").compactMap { Double($0) }
            guard !parts.isEmpty else { return nil }
            return parts.reduce(0) { $0 * 60 + $1 }
        }
        var total = 0.0, num = "", found = false
        for c in t {
            if c.isNumber || c == "." { num.append(c); continue }
            guard let v = Double(num) else { return nil }
            switch c { case "h": total += v * 3600; case "m": total += v * 60; case "s": total += v; default: return nil }
            num = ""; found = true
        }
        if !num.isEmpty { guard let v = Double(num) else { return nil }; total += v; found = true }
        return found ? total : nil
    }

    public static func number(_ s: String, type: SearchFunctions.ValueType, metric: Bool) -> Double? {
        switch type {
        case .size: return size(s, metric: metric)
        case .duration: return duration(s)
        default:
            let t = s.lowercased().trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("0x"), let v = UInt64(t.dropFirst(2), radix: 16) { return Double(v) }
            return Double(t)
        }
    }
}

/// A numeric test: comparison, range `a..b`, list `a;b`.
public enum NumberTest: Equatable, Sendable {
    case compare(CompareOp, Double)
    case range(Double, Double)
    case any([NumberTest])

    public func matches(_ v: Double) -> Bool {
        switch self {
        case .compare(let op, let x):
            switch op {
            case .eq, .present: return v == x
            case .ne: return v != x
            case .lt: return v < x
            case .gt: return v > x
            case .le: return v <= x
            case .ge: return v >= x
            }
        case .range(let a, let b): return v >= a && v <= b
        case .any(let list): return list.contains { $0.matches(v) }
        }
    }

    public static func parse(_ op: CompareOp, _ value: String, type: SearchFunctions.ValueType, metric: Bool) -> NumberTest? {
        let parts = value.split(separator: ";").map(String.init)
        if parts.count > 1 {
            let list = parts.compactMap { parse(.eq, $0, type: type, metric: metric) }
            return list.count == parts.count ? .any(list) : nil
        }
        if type == .size, let w = ValueParser.sizeWord(value) {
            switch op {
            case .gt: return .compare(.gt, w.upperBound)
            case .lt: return .compare(.lt, w.lowerBound)
            case .ge: return .compare(.ge, w.lowerBound)
            case .le: return .compare(.le, w.upperBound)
            default: return .range(w.lowerBound, w.upperBound)
            }
        }
        if let r = value.range(of: "..") {
            let a = String(value[..<r.lowerBound]), b = String(value[r.upperBound...])
            let lo = a.isEmpty ? -Double.greatestFiniteMagnitude : ValueParser.number(a, type: type, metric: metric)
            let hi = b.isEmpty ? Double.greatestFiniteMagnitude : ValueParser.number(b, type: type, metric: metric)
            guard let lo, let hi else { return nil }
            return .range(lo, hi)
        }
        guard let v = ValueParser.number(value, type: type, metric: metric) else { return nil }
        return .compare(op == .present ? .eq : op, v)
    }
}

/// Date words and ISO dates as time spans: `today`, `yesterday`, `thisweek`, `lastmonth`, `last10minutes`,
/// `past3days`, `2024`, `2024-05`, `2024-05-01`, `2024-05-01T10:30`, month and weekday names, `today-7`, `now-1h`.
public enum DateExpr {
    public static func parse(_ s: String, now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        let cal = calendar
        func day(_ d: Date) -> DateInterval { cal.dateInterval(of: .day, for: d)! }
        func span(_ c: Calendar.Component, _ d: Date) -> DateInterval { cal.dateInterval(of: c, for: d)! }
        switch t {
        case "today": return day(now)
        case "yesterday": return day(cal.date(byAdding: .day, value: -1, to: now)!)
        case "tomorrow": return day(cal.date(byAdding: .day, value: 1, to: now)!)
        case "thisweek": return span(.weekOfYear, now)
        case "lastweek": return span(.weekOfYear, cal.date(byAdding: .weekOfYear, value: -1, to: now)!)
        case "thismonth": return span(.month, now)
        case "lastmonth": return span(.month, cal.date(byAdding: .month, value: -1, to: now)!)
        case "thisyear": return span(.year, now)
        case "lastyear": return span(.year, cal.date(byAdding: .year, value: -1, to: now)!)
        case "pastweek": return DateInterval(start: cal.date(byAdding: .day, value: -7, to: now)!, end: now)
        case "pastmonth": return DateInterval(start: cal.date(byAdding: .month, value: -1, to: now)!, end: now)
        case "pastyear": return DateInterval(start: cal.date(byAdding: .year, value: -1, to: now)!, end: now)
        case "now": return DateInterval(start: now, end: now)
        default: break
        }
        // today-7 / now-1h (WizTree style)
        for base in ["today", "now"] where t.hasPrefix(base + "-") || t.hasPrefix(base + "+") {
            let sign: Double = t.dropFirst(base.count).first == "-" ? -1 : 1
            let rest = String(t.dropFirst(base.count + 1))
            if base == "today", let n = Int(rest) {
                let d = cal.date(byAdding: .day, value: Int(sign) * n, to: now)!
                return DateInterval(start: day(d).start, end: now)
            }
            if let secs = relativeSeconds(rest) {
                let d = now.addingTimeInterval(sign * secs)
                return DateInterval(start: min(d, now), end: max(d, now))
            }
        }
        // last10minutes, past3days, 10mins
        for prefix in ["last", "past"] where t.hasPrefix(prefix) {
            var rest = String(t.dropFirst(prefix.count))
            if let f = rest.first, !f.isNumber { rest = "1" + rest }
            if let secs = relativeSeconds(rest) { return DateInterval(start: now.addingTimeInterval(-secs), end: now) }
        }
        if t.first?.isNumber == true, t.contains(where: \.isLetter), let secs = relativeSeconds(t) {
            return DateInterval(start: now.addingTimeInterval(-secs), end: now)
        }
        let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        if let m = months.firstIndex(where: { $0 == t || (t.count >= 3 && $0.hasPrefix(t)) }), !t.allSatisfy(\.isNumber) {
            var c = cal.dateComponents([.year], from: now)
            c.month = m + 1; c.day = 1
            var d = cal.date(from: c)!
            if d > now { d = cal.date(byAdding: .year, value: -1, to: d)! }
            return span(.month, d)
        }
        let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if let w = weekdays.firstIndex(where: { $0 == t || (t.count >= 3 && $0.hasPrefix(t)) }) {
            var d = now
            for _ in 0..<7 { if cal.component(.weekday, from: d) == w + 1 { break }; d = cal.date(byAdding: .day, value: -1, to: d)! }
            return day(d)
        }
        return iso(t, calendar: cal)
    }

    static func relativeSeconds(_ s: String) -> Double? {
        var num = "", unit = ""
        for c in s { if c.isNumber || c == "." { if !unit.isEmpty { return nil }; num.append(c) } else { unit.append(c) } }
        guard let n = Double(num) else { return nil }
        let u: Double
        switch unit {
        case "s", "sec", "secs", "second", "seconds": u = 1
        case "min", "mins", "minute", "minutes", "mi": u = 60
        case "h", "hr", "hrs", "hour", "hours": u = 3600
        case "d", "day", "days": u = 86400
        case "w", "wk", "week", "weeks": u = 7 * 86400
        case "mo", "mon", "month", "months": u = 30.44 * 86400
        case "y", "yr", "year", "years": u = 365.25 * 86400
        default: return nil
        }
        return n * u
    }

    static func iso(_ t: String, calendar cal: Calendar) -> DateInterval? {
        let s = t.replacingOccurrences(of: "/", with: "-")
        let dateTime = s.split(separator: "t", maxSplits: 1).map(String.init)
        let d = dateTime[0].split(separator: "-").map(String.init)
        guard !d.isEmpty, d.count <= 3, let y = Int(d[0]), d[0].count == 4 else { return nil }
        var c = DateComponents(); c.year = y
        var unit: Calendar.Component = .year
        if d.count >= 2 { guard let m = Int(d[1]), (1...12).contains(m) else { return nil }; c.month = m; unit = .month }
        if d.count == 3 { guard let dd = Int(d[2]), (1...31).contains(dd) else { return nil }; c.day = dd; unit = .day }
        if dateTime.count == 2 {
            let tm = dateTime[1].split(separator: ":").compactMap { Int($0) }
            guard d.count == 3, !tm.isEmpty else { return nil }
            c.hour = tm[0]; unit = .hour
            if tm.count > 1 { c.minute = tm[1]; unit = .minute }
            if tm.count > 2 { c.second = tm[2]; unit = .second }
        }
        guard let start = cal.date(from: c) else { return nil }
        return cal.dateInterval(of: unit, for: start)
    }
}

/// A date test from an operator and a value (`dm:>2024`, `dm:2024-01..2024-03`, `dm:today;yesterday`).
public enum DateTest: Equatable, Sendable {
    case within(DateInterval)
    case before(Date, inclusive: Bool)
    case after(Date, inclusive: Bool)
    case not(DateInterval)
    case any([DateTest])

    public func matches(_ d: Date?) -> Bool {
        guard let d else { return false }
        switch self {
        case .within(let i): return d >= i.start && d < i.end || (i.duration == 0 && d == i.start)
        case .before(let x, let inc): return inc ? d <= x : d < x
        case .after(let x, let inc): return inc ? d >= x : d > x
        case .not(let i): return !(d >= i.start && d < i.end)
        case .any(let l): return l.contains { $0.matches(d) }
        }
    }

    public static func parse(_ op: CompareOp, _ value: String, now: Date = Date(), calendar: Calendar = .current) -> DateTest? {
        let parts = value.split(separator: ";").map(String.init)
        if parts.count > 1 {
            let l = parts.compactMap { parse(.eq, $0, now: now, calendar: calendar) }
            return l.count == parts.count ? .any(l) : nil
        }
        if let r = value.range(of: "..") {
            let a = String(value[..<r.lowerBound]), b = String(value[r.upperBound...])
            let lo = a.isEmpty ? Date.distantPast : DateExpr.parse(a, now: now, calendar: calendar)?.start
            let hi = b.isEmpty ? Date.distantFuture : DateExpr.parse(b, now: now, calendar: calendar)?.end
            guard let lo, let hi, hi >= lo else { return nil }
            return .within(DateInterval(start: lo, end: hi))
        }
        guard let i = DateExpr.parse(value, now: now, calendar: calendar) else { return nil }
        switch op {
        case .eq, .present: return .within(i)
        case .ne: return .not(i)
        case .lt: return .before(i.start, inclusive: false)
        case .le: return .before(i.end, inclusive: true)
        case .gt: return .after(i.end, inclusive: false)
        case .ge: return .after(i.start, inclusive: true)
        }
    }
}

/// Text tests for function values: substring by default, wildcards when `*` or `?` appear, whole value with `=`
/// (when written `name:=x`), lists `a;b`.
public struct TextTest: Equatable, Sendable {
    public enum Mode: Equatable, Sendable { case contains, equals, wildcard }
    public var alternatives: [String]
    public var mode: Mode
    public var caseSensitive: Bool
    public var regex: NSRegularExpression?
    /// Every alternative must be found (`allstrings:`); otherwise any one is enough.
    public var needsAll = false
    /// Each line of the value is tested on its own (`eachline:`).
    public var eachLine = false

    public init(_ value: String, op: CompareOp, options: TermOptions, wholeByDefault: Bool = false) {
        var raw = value.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        if options.strings != .one { raw = raw.flatMap { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) } }
        needsAll = options.strings == .all
        eachLine = options.eachLine
        caseSensitive = options.match.matchCase
        if options.regex {
            alternatives = [value]; mode = .contains
            regex = RegexText.compile(value, options)
            return
        }
        regex = nil
        let cs = caseSensitive
        alternatives = raw.map { cs ? $0 : FileIndex.fold($0) }
        let hasWildcards = raw.contains(where: { $0.contains("*") || $0.contains("?") })
        if hasWildcards && options.wildcards { mode = .wildcard }
        else if wholeByDefault || options.match.wholeWord { mode = .equals }
        else { mode = .contains }
    }

    public func matches(_ s: String) -> Bool {
        if eachLine {
            var any = false
            s.enumerateLines { line, stop in if self.matchesWhole(line) { any = true; stop = true } }
            return any
        }
        return matchesWhole(s)
    }

    private func matchesWhole(_ s: String) -> Bool {
        if let r = regex { return r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
        let t = caseSensitive ? s : FileIndex.fold(s)
        func one(_ a: String) -> Bool {
            switch mode {
            case .contains: return a.isEmpty || t.contains(a)
            case .equals: return t == a
            case .wildcard: return Wildcard.match(a, t, caseSensitive: true)
            }
        }
        return needsAll ? alternatives.allSatisfy(one) : alternatives.contains(where: one)
    }

    public static func == (a: TextTest, b: TextTest) -> Bool {
        a.alternatives == b.alternatives && a.mode == b.mode && a.caseSensitive == b.caseSensitive && a.needsAll == b.needsAll && a.eachLine == b.eachLine
    }
}
