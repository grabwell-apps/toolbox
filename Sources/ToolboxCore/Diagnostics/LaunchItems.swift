import Foundation

// Launch items: everything that starts with the Mac or runs on its own (launch agents and daemons, login and
// background items, cron jobs, extensions and plug-ins). The app reads the folders; this file turns what it read into
// items, filters them, compares a saved scan with the one on screen and writes reports.

/// Who signed a program.
public struct SignInfo: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case apple, appStore, developerID, otherSigned, adHoc, unsigned, invalid, unknown
        public var title: String {
            switch self {
            case .apple: return L("Apple"); case .appStore: return L("App Store"); case .developerID: return L("Developer ID")
            case .otherSigned: return L("Signed"); case .adHoc: return L("Ad-hoc signed"); case .unsigned: return L("Unsigned")
            case .invalid: return L("Signature broken"); case .unknown: return L("Unknown")
            }
        }
        /// Rows shown pink in the list.
        public var isWarning: Bool { self == .adHoc || self == .unsigned || self == .invalid }
    }
    public var kind: Kind
    public var teamID = ""
    public var signer = ""
    public var notarized = false
    public init(kind: Kind, teamID: String = "", signer: String = "", notarized: Bool = false) { self.kind = kind; self.teamID = teamID; self.signer = signer; self.notarized = notarized }
    public var summary: String {
        var s = kind.title
        if !signer.isEmpty && kind != .apple { s += " · " + signer }
        if !teamID.isEmpty { s += " (\(teamID))" }
        if notarized { s += " · " + L("notarised") }
        return s
    }
}

/// The kinds of launch items, with where they live. "~" is the user's home; other paths are on the startup disk.
public enum LaunchCategory: String, Codable, CaseIterable, Sendable {
    case loginItems, userAgents, globalAgents, daemons, backgroundItems, cronJobs, periodicScripts, kernelExtensions, systemExtensions,
         browserExtensions, spotlightImporters, quickLookPlugins, authorizationPlugins, directoryServices, audioPlugins, inputMethods, libraryInserts

    public var title: String {
        switch self {
        case .loginItems: return L("Login Items"); case .userAgents: return L("Launch Agents (you)"); case .globalAgents: return L("Launch Agents (all users)")
        case .daemons: return L("Launch Daemons"); case .backgroundItems: return L("Background Items"); case .cronJobs: return L("Cron Jobs")
        case .periodicScripts: return L("Periodic Scripts"); case .kernelExtensions: return L("Kernel Extensions"); case .systemExtensions: return L("System Extensions")
        case .browserExtensions: return L("Browser Extensions"); case .spotlightImporters: return L("Spotlight Importers"); case .quickLookPlugins: return L("Quick Look Plug-ins")
        case .authorizationPlugins: return L("Authorization Plug-ins"); case .directoryServices: return L("Directory Services Plug-ins")
        case .audioPlugins: return L("Audio Plug-ins"); case .inputMethods: return L("Input Methods"); case .libraryInserts: return L("Library Inserts")
        }
    }
    public var summary: String {
        switch self {
        case .loginItems: return L("Apps and helpers that open when you log in")
        case .userAgents: return L("Programs launchd starts for you")
        case .globalAgents: return L("Programs launchd starts for every user")
        case .daemons: return L("Programs launchd starts as the system, before anyone logs in")
        case .backgroundItems: return L("The system's list of login and background items (System Settings › Login Items)")
        case .cronJobs: return L("Commands run on a schedule by cron")
        case .periodicScripts: return L("Daily, weekly and monthly upkeep scripts")
        case .kernelExtensions: return L("Drivers loaded into the kernel")
        case .systemExtensions: return L("Drivers, network filters and security tools that run outside the kernel")
        case .browserExtensions: return L("Extensions installed in Safari, Chrome, Edge, Brave and Firefox")
        case .spotlightImporters: return L("Plug-ins that read files for Spotlight")
        case .quickLookPlugins: return L("Older Quick Look plug-ins")
        case .authorizationPlugins: return L("Plug-ins that take part in logging in and password prompts")
        case .directoryServices: return L("Plug-ins for accounts from directory servers")
        case .audioPlugins: return L("Sound drivers loaded by the audio system")
        case .inputMethods: return L("Keyboard input methods")
        case .libraryInserts: return L("Libraries forced into other programs (DYLD_INSERT_LIBRARIES)")
        }
    }
    /// Letter for the command line.
    public var letter: Character {
        switch self {
        case .loginItems: return "l"; case .userAgents: return "u"; case .globalAgents: return "g"; case .daemons: return "d"; case .backgroundItems: return "b"
        case .cronJobs: return "c"; case .periodicScripts: return "p"; case .kernelExtensions: return "k"; case .systemExtensions: return "s"; case .browserExtensions: return "w"
        case .spotlightImporters: return "i"; case .quickLookPlugins: return "q"; case .authorizationPlugins: return "a"; case .directoryServices: return "r"
        case .audioPlugins: return "h"; case .inputMethods: return "m"; case .libraryInserts: return "y"
        }
    }
    /// Folders read for this category (plists or bundles), "~" = home.
    public var folders: [String] {
        switch self {
        case .userAgents: return ["~/Library/LaunchAgents"]
        case .globalAgents: return ["/Library/LaunchAgents", "/System/Library/LaunchAgents"]
        case .daemons: return ["/Library/LaunchDaemons", "/System/Library/LaunchDaemons"]
        case .periodicScripts: return ["/etc/periodic/daily", "/etc/periodic/weekly", "/etc/periodic/monthly"]
        case .kernelExtensions: return ["/Library/Extensions"]
        case .spotlightImporters: return ["~/Library/Spotlight", "/Library/Spotlight"]
        case .quickLookPlugins: return ["~/Library/QuickLook", "/Library/QuickLook"]
        case .authorizationPlugins: return ["/Library/Security/SecurityAgentPlugins"]
        case .directoryServices: return ["/Library/DirectoryServices/PlugIns"]
        case .audioPlugins: return ["/Library/Audio/Plug-Ins/HAL", "~/Library/Audio/Plug-Ins/HAL"]
        case .inputMethods: return ["/Library/Input Methods", "~/Library/Input Methods"]
        default: return []
        }
    }
    /// Only these extensions count in its folders (empty = any file).
    public var bundleExtensions: [String] {
        switch self {
        case .userAgents, .globalAgents, .daemons: return ["plist"]
        case .kernelExtensions: return ["kext"]
        case .spotlightImporters: return ["mdimporter"]
        case .quickLookPlugins: return ["qlgenerator"]
        case .authorizationPlugins: return ["bundle"]
        case .directoryServices: return ["dsplug"]
        case .audioPlugins: return ["driver", "plugin"]
        case .inputMethods: return ["app", "bundle"]
        default: return []
        }
    }
    /// Seen only with administrator rights (shown after a password prompt, on request).
    public var needsAdmin: Bool { self == .backgroundItems }
    public static func from(letters: String) -> [LaunchCategory] { allCases.filter { letters.contains($0.letter) } }
}

/// One launch item.
public struct LaunchItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var category: LaunchCategory
    public var name: String
    public var label = ""
    /// The plist, bundle or file the item comes from.
    public var path: String
    /// The program it runs.
    public var program = ""
    public var arguments: [String] = []
    public var runAtLoad = false
    public var keepAlive = false
    public var interval: Int?
    public var calendar: [[String: Int]] = []
    public var watchPaths: [String] = []
    public var disabled = false
    public var programMissing = false
    public var signature: SignInfo?
    public var hashes: [String: String] = [:]
    public var modified: Date?
    public var size: Int64?
    public var command = ""
    public var insertedLibraries: [String] = []
    public var quarantined = false
    public var virusTotal: String?
    public var flagged = false
    /// Read from another user's account or another system on a mounted disk: shown, never changed.
    public var source: String?
    public init(id: String, category: LaunchCategory, name: String, path: String) { self.id = id; self.category = category; self.name = name; self.path = path }

    public var isApple: Bool { signature?.kind == .apple || label.hasPrefix("com.apple.") || path.hasPrefix("/System/") }
    /// Who made it: Apple, a Team ID, unsigned.
    public var publisher: String { signature.map { $0.kind == .apple ? L("Apple") : ($0.teamID.isEmpty ? $0.kind.title : $0.signer.isEmpty ? $0.teamID : "\($0.signer) (\($0.teamID))") } ?? "" }
    public var kindText: String {
        switch category {
        case .userAgents, .globalAgents: return L("Agent")
        case .daemons: return L("Daemon")
        default: return category.title
        }
    }
    /// When it runs, in plain words.
    public var schedule: String {
        var parts: [String] = []
        if runAtLoad { parts.append(L("At load")) }
        if keepAlive { parts.append(L("Kept running")) }
        if let i = interval { parts.append(LaunchSchedule.every(i)) }
        for c in calendar { parts.append(LaunchSchedule.calendar(c)) }
        if !watchPaths.isEmpty { parts.append(Lf(L("When %@ changes"), (watchPaths[0] as NSString).lastPathComponent)) }
        if !command.isEmpty && category == .cronJobs { parts.append(command) }
        return parts.joined(separator: ", ")
    }
    /// Description used in reports and the copy command.
    public var details: String {
        var lines = ["\(L("Name")): \(name)", "\(L("Category")): \(category.title)", "\(L("Path")): \(path)"]
        if !label.isEmpty { lines.append("\(L("Label")): \(label)") }
        if !program.isEmpty { lines.append("\(L("Program")): \(program)\(programMissing ? " (" + L("missing") + ")" : "")") }
        if !arguments.isEmpty { lines.append("\(L("Arguments")): \(arguments.joined(separator: " "))") }
        if !schedule.isEmpty { lines.append("\(L("Runs")): \(schedule)") }
        if let s = signature { lines.append("\(L("Signed by")): \(s.summary)") }
        for (k, v) in hashes.sorted(by: { $0.key < $1.key }) { lines.append("\(k): \(v)") }
        if disabled { lines.append(L("Disabled")) }
        if let vt = virusTotal { lines.append("VirusTotal: \(vt)") }
        return lines.joined(separator: "\n")
    }
}

public enum LaunchSchedule {
    public static func every(_ seconds: Int) -> String {
        if seconds % 86400 == 0 { return seconds == 86400 ? L("Every day") : Lf(L("Every %d days"), seconds / 86400) }
        if seconds % 3600 == 0 { return seconds == 3600 ? L("Every hour") : Lf(L("Every %d hours"), seconds / 3600) }
        if seconds % 60 == 0 { return seconds == 60 ? L("Every minute") : Lf(L("Every %d minutes"), seconds / 60) }
        return Lf(L("Every %d seconds"), seconds)
    }
    public static let weekdays = [L("Sundays"), L("Mondays"), L("Tuesdays"), L("Wednesdays"), L("Thursdays"), L("Fridays"), L("Saturdays")]
    public static func calendar(_ c: [String: Int]) -> String {
        let time: String? = c["Hour"].map { String(format: "%d:%02d", $0, c["Minute"] ?? 0) } ?? c["Minute"].map { Lf(L("at minute %d of every hour"), $0) }
        var s: String
        if let w = c["Weekday"] { s = weekdays[((w % 7) + 7) % 7] }
        else if let d = c["Day"] { s = c["Month"].map { Lf(L("On %d/%d"), d, $0) } ?? Lf(L("On day %d of each month"), d) }
        else { s = L("Every day") }
        if let t = time { s += c["Hour"] != nil ? " " + Lf(L("at %@"), t) : " " + t }
        return s
    }
}

/// Reading items from what the app found on disk.
public enum LaunchParse {
    /// A launchd property list. `overrides` = labels launchd was told to keep off.
    public static func plist(_ data: Data, path: String, category: LaunchCategory, disabledLabels: Set<String> = [], programExists: (String) -> Bool) -> LaunchItem {
        var item = LaunchItem(id: path, category: category, name: ((path as NSString).lastPathComponent as NSString).deletingPathExtension, path: path)
        guard let d = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { item.programMissing = true; return item }
        item.label = d["Label"] as? String ?? ""
        if !item.label.isEmpty { item.name = item.label }
        let args = d["ProgramArguments"] as? [String] ?? []
        item.program = d["Program"] as? String ?? args.first ?? ""
        item.arguments = d["Program"] != nil ? args : Array(args.dropFirst())
        item.runAtLoad = d["RunAtLoad"] as? Bool ?? false
        if let k = d["KeepAlive"] as? Bool { item.keepAlive = k } else if d["KeepAlive"] is [String: Any] { item.keepAlive = true }
        item.interval = d["StartInterval"] as? Int
        if let c = d["StartCalendarInterval"] as? [String: Int] { item.calendar = [c] } else if let cs = d["StartCalendarInterval"] as? [[String: Int]] { item.calendar = cs }
        item.watchPaths = d["WatchPaths"] as? [String] ?? []
        item.disabled = (d["Disabled"] as? Bool ?? false) || disabledLabels.contains(item.label)
        if let env = d["EnvironmentVariables"] as? [String: String], let ins = env["DYLD_INSERT_LIBRARIES"] { item.insertedLibraries = ins.split(separator: ":").map(String.init) }
        if !item.program.isEmpty && item.program.hasPrefix("/") { item.programMissing = !programExists(item.program) }
        return item
    }

    /// `launchctl print-disabled` output: "label" => disabled / true.
    public static func disabledLabels(_ text: String) -> Set<String> {
        var out = Set<String>()
        for line in text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("\""), let end = t.dropFirst().firstIndex(of: "\"") else { continue }
            let label = String(t[t.index(after: t.startIndex)..<end])
            if t.hasSuffix("disabled") || t.hasSuffix("true") { out.insert(label) }
        }
        return out
    }

    /// One crontab: comment and blank lines skipped, environment lines skipped.
    public static func crontab(_ text: String, owner: String) -> [LaunchItem] {
        var out: [LaunchItem] = []
        for (n, raw) in text.split(separator: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            if f.count < 2 || (f[0].contains("=") && !f[0].hasPrefix("@")) { continue }
            let isMacro = f[0].hasPrefix("@")
            guard isMacro || f.count >= 6 else { continue }
            let command = f.dropFirst(isMacro ? 1 : 5).joined(separator: " ")
            var item = LaunchItem(id: "cron:\(owner):\(n)", category: .cronJobs, name: command, path: "crontab (\(owner))")
            item.command = isMacro ? String(f[0]) : f.prefix(5).joined(separator: " ")
            item.program = String(command.split(separator: " ").first ?? "")
            out.append(item)
        }
        return out
    }

    /// The background items list from `sfltool dumpbtm` (read as administrator).
    public static func backgroundItems(_ text: String) -> [LaunchItem] {
        var out: [LaunchItem] = []
        var cur: [String: String] = [:]
        func flush() {
            guard let name = cur["Name"], !name.isEmpty, name != "(null)" else { cur = [:]; return }
            let url = cur["URL"].map { $0.replacingOccurrences(of: "file://", with: "").removingPercentEncoding ?? $0 } ?? ""
            var item = LaunchItem(id: "btm:\(cur["Identifier"] ?? name):\(url)", category: .backgroundItems, name: name, path: url)
            item.label = cur["Identifier"] ?? ""
            item.disabled = !(cur["Disposition"] ?? "").contains("enabled") || (cur["Disposition"] ?? "").contains("disabled")
            item.signature = cur["Developer Name"].map { SignInfo(kind: .otherSigned, teamID: cur["Team Identifier"] ?? "", signer: $0) }
            out.append(item)
            cur = [:]
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") && line.contains(":") { flush(); continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if ["Name", "URL", "Identifier", "Disposition", "Developer Name", "Team Identifier", "Type"].contains(key) { cur[key] = value }
        }
        flush()
        return out
    }

    /// A browser extension manifest (Chromium style); `__MSG_` names fall back to the folder id.
    public static func browserExtension(_ data: Data, id: String, browser: String, path: String) -> LaunchItem? {
        guard let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var name = d["name"] as? String ?? id
        if name.hasPrefix("__MSG_") { name = id }
        var item = LaunchItem(id: "browser:\(browser):\(id)", category: .browserExtensions, name: "\(name) (\(browser))", path: path)
        item.label = id
        item.command = d["version"] as? String ?? ""
        return item
    }
}

/// The list as shown: filters and hiding.
public struct LaunchView: Codable, Equatable, Sendable {
    public var hideApple = true
    public var hideClean = false
    public var hideEmpty = false
    public var text = ""
    public init() {}
    public func shows(_ i: LaunchItem) -> Bool {
        if hideApple && i.isApple { return false }
        if hideClean && i.virusTotal != nil && !i.flagged { return false }
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return true }
        return i.name.localizedCaseInsensitiveContains(t) || i.path.localizedCaseInsensitiveContains(t) || i.program.localizedCaseInsensitiveContains(t) || i.label.localizedCaseInsensitiveContains(t)
    }
    public func items(_ all: [LaunchItem], in c: LaunchCategory) -> [LaunchItem] {
        all.filter { $0.category == c && shows($0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    public func categories(_ all: [LaunchItem]) -> [(LaunchCategory, Int)] {
        LaunchCategory.allCases.map { ($0, items(all, in: $0).count) }.filter { !hideEmpty || $0.1 > 0 }
    }
    /// "Found N items (M hidden)".
    public func foundLine(_ all: [LaunchItem]) -> String {
        let shown = all.filter(shows).count
        return shown == all.count ? Lf(L("Found %d items"), shown) : Lf(L("Found %d items (%d hidden by the view settings)"), shown, all.count - shown)
    }
}

/// Saving a scan and comparing a saved one with the results on screen.
public enum LaunchCompare {
    public struct Saved: Codable, Sendable { public var date: Date; public var items: [LaunchItem] }
    public enum Change: String, Codable, Sendable { case added, removed, changed
        public var symbol: String { switch self { case .added: return "+"; case .removed: return "−"; case .changed: return "~" } }
    }
    public struct Difference: Hashable, Sendable { public var change: Change; public var item: LaunchItem; public var reasons: [String] }

    public static func fileName(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return "Launch Items \(f.string(from: date)).json"
    }
    public static func encode(_ items: [LaunchItem], date: Date) -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; e.dateEncodingStrategy = .iso8601
        return (try? e.encode(Saved(date: date, items: items))) ?? Data()
    }
    public static func decode(_ d: Data) throws -> Saved {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try dec.decode(Saved.self, from: d)
    }
    /// Removed, added, changed (hash, signature, name, plist or command differs). Empty = no changes.
    public static func compare(saved: [LaunchItem], current: [LaunchItem]) -> [Difference] {
        let old = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Difference] = []
        for (id, o) in old where now[id] == nil { out.append(Difference(change: .removed, item: o, reasons: [])) }
        for (id, n) in now {
            guard let o = old[id] else { out.append(Difference(change: .added, item: n, reasons: [])); continue }
            var r: [String] = []
            if o.name != n.name { r.append(L("name")) }
            if !o.hashes.isEmpty && !n.hashes.isEmpty && o.hashes != n.hashes { r.append(L("file contents (hash)")) }
            if o.signature != n.signature && o.signature != nil && n.signature != nil { r.append(L("signature")) }
            if o.program != n.program || o.arguments != n.arguments || o.command != n.command { r.append(L("command")) }
            if o.label != n.label || o.runAtLoad != n.runAtLoad || o.keepAlive != n.keepAlive || o.interval != n.interval || o.calendar != n.calendar || o.disabled != n.disabled { r.append(L("property list")) }
            if !r.isEmpty { out.append(Difference(change: .changed, item: n, reasons: r)) }
        }
        return out.sorted { ($0.item.category.rawValue, $0.change.rawValue, $0.item.name) < ($1.item.category.rawValue, $1.change.rawValue, $1.item.name) }
    }
}

/// Reports for the command line and Save.
public enum LaunchItemsReport {
    public enum Format: String, CaseIterable, Sendable { case text, csv, tab, json, xml }
    public static let columns = ["Category", "Name", "Label", "Path", "Program", "Arguments", "Runs", "Signer", "Team ID", "Enabled", "Program missing", "SHA-256", "Modified"]
    static func values(_ i: LaunchItem, utc: Bool) -> [String] {
        let f = ISO8601DateFormatter()
        if !utc { f.timeZone = .current }
        return [i.category.title, i.name, i.label, i.path, i.program, i.arguments.joined(separator: " "), i.schedule, i.signature?.kind.title ?? "", i.signature?.teamID ?? "",
                i.disabled ? "No" : "Yes", i.programMissing ? "Yes" : "No", i.hashes["SHA-256"] ?? "", i.modified.map { f.string(from: $0) } ?? ""]
    }
    public static func render(_ items: [LaunchItem], format: Format, utc: Bool = false) -> String {
        switch format {
        case .text:
            var out: [String] = []
            for c in LaunchCategory.allCases {
                let list = items.filter { $0.category == c }
                guard !list.isEmpty else { continue }
                out.append("\(c.title) (\(list.count))")
                for i in list { out.append("  \(i.name)\t\(i.program.isEmpty ? i.path : i.program)\t\(i.publisher)") }
            }
            return out.isEmpty ? L("No launch items found.") : out.joined(separator: "\n")
        case .csv, .tab:
            let sep = format == .csv ? "," : "\t"
            func q(_ s: String) -> String { format == .csv && (s.contains(",") || s.contains("\"")) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s.replacingOccurrences(of: "\t", with: " ") }
            return ([columns.joined(separator: sep)] + items.map { values($0, utc: utc).map(q).joined(separator: sep) }).joined(separator: "\n") + "\n"
        case .json:
            let list = items.map { Dictionary(uniqueKeysWithValues: zip(columns, values($0, utc: utc))) }
            let d = (try? JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return String(decoding: d, as: UTF8.self)
        case .xml:
            func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
            var out = ["<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<launchItems>"]
            for i in items {
                out.append("  <item>" + zip(columns, values(i, utc: utc)).map { "<\($0.0.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: ""))>\(esc($0.1))</\($0.0.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: ""))>" }.joined() + "</item>")
            }
            out.append("</launchItems>")
            return out.joined(separator: "\n")
        }
    }
}

/// `launchitems` on the command line.
public enum LaunchCLI {
    public struct Request: Equatable, Sendable {
        public var categories = LaunchCategory.allCases.filter { !$0.needsAdmin }
        public var format: LaunchItemsReport.Format = .text
        public var hashes = false
        public var hideApple = true
        public var verify = false
        public var utc = false
        public var onlyUnsigned = false
        public init() {}
    }
    public static func parse(_ args: [String]) throws -> Request {
        var r = Request()
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--csv": r.format = .csv
            case "--tab": r.format = .tab
            case "--json": r.format = .json
            case "--xml": r.format = .xml
            case "--hashes": r.hashes = true
            case "--all", "--show-apple": r.hideApple = false
            case "--verify": r.verify = true
            case "--utc": r.utc = true
            case "--unsigned": r.onlyUnsigned = true; r.verify = true
            case "--categories", "-c":
                i += 1
                guard i < args.count else { throw LocksCLI.Failure(message: L("--categories needs letters such as ugd."), toErrorStream: false) }
                let list = LaunchCategory.from(letters: args[i])
                guard !list.isEmpty else { throw LocksCLI.Failure(message: Lf(L("No category letters in “%@”. Letters: %@"), args[i], String(LaunchCategory.allCases.map(\.letter))), toErrorStream: false) }
                r.categories = list
            default: throw LocksCLI.Failure(message: Lf(L("Unknown option: %@"), a), toErrorStream: true)
            }
            i += 1
        }
        return r
    }
    public static var categoryHelp: String { LaunchCategory.allCases.map { "\($0.letter) \($0.title)" }.joined(separator: "\n") }
}

/// A launch agent or daemon as the task editor sees it.
public struct LaunchTask: Codable, Equatable, Sendable {
    public enum Scope: String, Codable, CaseIterable, Sendable { case me, everyone, root
        public var title: String { switch self { case .me: return L("Only me"); case .everyone: return L("Every user"); case .root: return L("The system (as root)") } }
        public var folder: String { switch self { case .me: return "~/Library/LaunchAgents"; case .everyone: return "/Library/LaunchAgents"; case .root: return "/Library/LaunchDaemons" } }
        public var needsAdmin: Bool { self != .me }
    }
    public enum What: String, Codable, CaseIterable, Sendable { case command, script, app, shortcut
        public var title: String { switch self { case .command: return L("A command"); case .script: return L("A shell script"); case .app: return L("An app"); case .shortcut: return L("A shortcut") } }
    }
    public var label = ""
    public var enabled = true
    public var scope: Scope = .me
    public var what: What = .command
    /// Command line, script text, app path or shortcut name.
    public var target = ""
    public var runAtLoad = false
    public var keepAlive = false
    public var relaunchOnCrash = false
    public var interval: Int?
    public var calendar: [[String: Int]] = []
    public var watchPaths: [String] = []
    public var startOnMount = false
    public var standardOut = ""
    public var standardError = ""
    public var workingDirectory = ""
    /// Keys the simple editor doesn't show, kept as they were.
    public var extra: [String: PlistValue] = [:]
    public init() {}

    public enum Problem: Equatable, Sendable { case noLabel, labelSpaces, nothingToRun, neverRuns, appMissing
        public var message: String {
            switch self {
            case .noLabel: return L("Give the task a name (for example com.example.backup).")
            case .labelSpaces: return L("The name can't contain spaces or slashes.")
            case .nothingToRun: return L("Say what the task should run.")
            case .neverRuns: return L("Choose when the task runs: at load, on a schedule, when a file changes or kept running.")
            case .appMissing: return L("The app can't be found.")
            }
        }
    }
    public func problems(appExists: (String) -> Bool = { _ in true }) -> [Problem] {
        var p: [Problem] = []
        if label.trimmingCharacters(in: .whitespaces).isEmpty { p.append(.noLabel) } else if label.contains(" ") || label.contains("/") { p.append(.labelSpaces) }
        if target.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { p.append(.nothingToRun) }
        if what == .app && !target.isEmpty && !appExists(target) { p.append(.appMissing) }
        if !runAtLoad && !keepAlive && !relaunchOnCrash && interval == nil && calendar.isEmpty && watchPaths.isEmpty && !startOnMount { p.append(.neverRuns) }
        return p
    }

    /// A command that a single launchd command line can't run (pipes, redirection, several commands, variables).
    public static func looksTooComplex(_ command: String) -> Bool {
        let markers = ["|", ">", "<", "&&", "||", ";", "$(", "`", "*", "~", "$"]
        return markers.contains { command.contains($0) }
    }

    /// Splits a command line into words (quotes and backslashes respected).
    public static func words(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quote: Character?, escape = false, any = false
        for ch in s {
            if escape { cur.append(ch); escape = false; continue }
            if ch == "\\" && quote != "'" { escape = true; continue }
            if let q = quote { if ch == q { quote = nil } else { cur.append(ch) }; continue }
            if ch == "\"" || ch == "'" { quote = ch; any = true; continue }
            if ch == " " || ch == "\t" { if !cur.isEmpty || any { out.append(cur); cur = ""; any = false }; continue }
            cur.append(ch)
        }
        if !cur.isEmpty || any { out.append(cur) }
        return out
    }

    /// The property list the task saves as.
    public func plist(scriptPath: String? = nil) -> [String: Any] {
        var d: [String: Any] = [:]
        for (k, v) in extra { d[k] = v.any }
        d["Label"] = label
        switch what {
        case .command: d["ProgramArguments"] = LaunchTask.words(target)
        case .script: d["ProgramArguments"] = ["/bin/sh", scriptPath ?? "\(label).sh"]
        case .app: d["ProgramArguments"] = ["/usr/bin/open", "-W", target]
        case .shortcut: d["ProgramArguments"] = ["/usr/bin/shortcuts", "run", target]
        }
        if !enabled { d["Disabled"] = true } else { d["Disabled"] = nil }
        if runAtLoad { d["RunAtLoad"] = true } else { d["RunAtLoad"] = nil }
        if keepAlive { d["KeepAlive"] = true } else if relaunchOnCrash { d["KeepAlive"] = ["SuccessfulExit": false] } else { d["KeepAlive"] = nil }
        d["StartInterval"] = interval
        d["StartCalendarInterval"] = calendar.isEmpty ? nil : (calendar.count == 1 ? calendar[0] as Any : calendar as Any)
        d["WatchPaths"] = watchPaths.isEmpty ? nil : watchPaths
        d["StartOnMount"] = startOnMount ? true : nil
        d["StandardOutPath"] = standardOut.isEmpty ? nil : standardOut
        d["StandardErrorPath"] = standardError.isEmpty ? nil : standardError
        d["WorkingDirectory"] = workingDirectory.isEmpty ? nil : workingDirectory
        return d
    }

    public func plistData(scriptPath: String? = nil) -> Data {
        (try? PropertyListSerialization.data(fromPropertyList: plist(scriptPath: scriptPath), format: .xml, options: 0)) ?? Data()
    }

    /// Reads a task back from its property list (keys the editor doesn't know are kept in `extra`).
    public static func read(_ data: Data, scope: Scope = .me) -> LaunchTask? {
        guard let d = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        var t = LaunchTask()
        t.scope = scope
        t.label = d["Label"] as? String ?? ""
        t.enabled = !(d["Disabled"] as? Bool ?? false)
        let args = d["ProgramArguments"] as? [String] ?? (d["Program"] as? String).map { [$0] } ?? []
        if args.count == 3, args[0] == "/usr/bin/open", args[1] == "-W" { t.what = .app; t.target = args[2] }
        else if args.count == 3, args[0] == "/usr/bin/shortcuts", args[1] == "run" { t.what = .shortcut; t.target = args[2] }
        else { t.what = .command; t.target = args.map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ") }
        t.runAtLoad = d["RunAtLoad"] as? Bool ?? false
        if let k = d["KeepAlive"] as? Bool { t.keepAlive = k } else if let k = d["KeepAlive"] as? [String: Any], k["SuccessfulExit"] as? Bool == false { t.relaunchOnCrash = true }
        t.interval = d["StartInterval"] as? Int
        if let c = d["StartCalendarInterval"] as? [String: Int] { t.calendar = [c] } else if let cs = d["StartCalendarInterval"] as? [[String: Int]] { t.calendar = cs }
        t.watchPaths = d["WatchPaths"] as? [String] ?? []
        t.startOnMount = d["StartOnMount"] as? Bool ?? false
        t.standardOut = d["StandardOutPath"] as? String ?? ""
        t.standardError = d["StandardErrorPath"] as? String ?? ""
        t.workingDirectory = d["WorkingDirectory"] as? String ?? ""
        let known: Set<String> = ["Label", "Disabled", "ProgramArguments", "Program", "RunAtLoad", "KeepAlive", "StartInterval", "StartCalendarInterval", "WatchPaths", "StartOnMount", "StandardOutPath", "StandardErrorPath", "WorkingDirectory"]
        for (k, v) in d where !known.contains(k) { if let pv = PlistValue(v) { t.extra[k] = pv } }
        return t
    }

    /// Name of an earlier revision kept beside the saved file ("label 2026-12-25 101010.plist").
    public static func revisionName(_ label: String, date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        return "\(label) \(f.string(from: date)).plist"
    }
    public static func revisionDate(_ fileName: String, label: String) -> Date? {
        guard fileName.hasPrefix(label + " "), fileName.hasSuffix(".plist") else { return nil }
        let stamp = String(fileName.dropFirst(label.count + 1).dropLast(6))
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HHmmss"; f.locale = Locale(identifier: "en_US_POSIX")
        return f.date(from: stamp)
    }
}

/// A property list value the editor keeps without understanding it.
public indirect enum PlistValue: Codable, Equatable, Sendable {
    case string(String), int(Int), double(Double), bool(Bool), array([PlistValue]), dict([String: PlistValue]), date(Date), data(Data)
    public init?(_ v: Any) {
        switch v {
        case let b as Bool where CFGetTypeID(v as CFTypeRef) == CFBooleanGetTypeID(): self = .bool(b)
        case let i as Int: self = .int(i)
        case let d as Double: self = .double(d)
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.compactMap(PlistValue.init))
        case let m as [String: Any]: self = .dict(m.compactMapValues(PlistValue.init))
        case let d as Date: self = .date(d)
        case let d as Data: self = .data(d)
        default: return nil
        }
    }
    public var any: Any {
        switch self {
        case .string(let s): return s; case .int(let i): return i; case .double(let d): return d; case .bool(let b): return b
        case .array(let a): return a.map(\.any); case .dict(let d): return d.mapValues(\.any); case .date(let d): return d; case .data(let d): return d
        }
    }
}

/// Every launchd key the advanced editor lists, with an explanation in our words.
public struct LaunchKey: Hashable, Sendable {
    public enum Kind: String, Sendable { case string, bool, int, array, dict }
    public var key: String
    public var group: String
    public var kind: Kind
    public var help: String
    public static let all: [LaunchKey] = {
        func k(_ key: String, _ g: String, _ kind: Kind, _ help: String) -> LaunchKey { LaunchKey(key: key, group: g, kind: kind, help: help) }
        let paths = L("Paths"), run = L("When it runs"), limits = L("Limits"), who = L("User and group"), misc = L("Other")
        return [
            k("Label", misc, .string, L("Unique name of the task (reverse domain style).")),
            k("Program", paths, .string, L("The program to run; when missing, the first of the program arguments is used.")),
            k("ProgramArguments", paths, .array, L("The program and its arguments, one word per entry.")),
            k("WorkingDirectory", paths, .string, L("Folder the program starts in.")),
            k("StandardInPath", paths, .string, L("File read as the program's input.")),
            k("StandardOutPath", paths, .string, L("File the program's output is added to.")),
            k("StandardErrorPath", paths, .string, L("File the program's error messages are added to.")),
            k("RootDirectory", paths, .string, L("Runs the program with this folder as its root (daemons only).")),
            k("EnvironmentVariables", paths, .dict, L("Variables set for the program.")),
            k("RunAtLoad", run, .bool, L("Start as soon as the task is loaded (at log-in for agents, at start-up for daemons).")),
            k("KeepAlive", run, .bool, L("Start again whenever it exits, or only under the conditions given.")),
            k("StartInterval", run, .int, L("Start every this many seconds.")),
            k("StartCalendarInterval", run, .dict, L("Start at set times: minute, hour, day, weekday, month.")),
            k("WatchPaths", run, .array, L("Start when one of these files or folders changes.")),
            k("QueueDirectories", run, .array, L("Start while one of these folders is not empty.")),
            k("StartOnMount", run, .bool, L("Start whenever a disk is mounted.")),
            k("ThrottleInterval", limits, .int, L("Wait at least this many seconds between starts (default 10).")),
            k("ExitTimeOut", limits, .int, L("Seconds to wait after asking it to stop before ending it.")),
            k("TimeOut", limits, .int, L("Seconds of idling before it may be stopped.")),
            k("Nice", limits, .int, L("Priority, from -20 (highest) to 20 (lowest).")),
            k("ProcessType", limits, .string, L("Background, Standard, Adaptive or Interactive: how much the system favours it.")),
            k("LowPriorityIO", limits, .bool, L("Reads and writes at low priority.")),
            k("LowPriorityBackgroundIO", limits, .bool, L("Reads and writes at low priority while in the background.")),
            k("SoftResourceLimits", limits, .dict, L("Limits it may raise itself (files open, memory, CPU time …).")),
            k("HardResourceLimits", limits, .dict, L("Limits it can't go beyond.")),
            k("UserName", who, .string, L("Account to run as (daemons only).")),
            k("GroupName", who, .string, L("Group to run as (daemons only).")),
            k("InitGroups", who, .bool, L("Sets up the account's groups before starting.")),
            k("Umask", who, .int, L("Default permissions for files it creates.")),
            k("SessionCreate", who, .bool, L("Gives it its own security session.")),
            k("LimitLoadToSessionType", misc, .string, L("Aqua, Background, LoginWindow, StandardIO or System: where it loads.")),
            k("LimitLoadToHardware", misc, .dict, L("Loads only on matching hardware.")),
            k("MachServices", misc, .dict, L("Services other programs can reach it by.")),
            k("Sockets", misc, .dict, L("Network or local sockets launchd opens for it.")),
            k("AbandonProcessGroup", misc, .bool, L("Leaves programs it started running when it exits.")),
            k("EnableTransactions", misc, .bool, L("Lets it tell launchd when it is busy.")),
            k("AssociatedBundleIdentifiers", misc, .array, L("Apps shown with it in System Settings › Login Items.")),
            k("Disabled", misc, .bool, L("Keeps it from loading.")),
            k("Debug", misc, .bool, L("Extra launchd logging for it.")),
        ]
    }()
}

/// "Run ~/backup.sh every day at 9:00" → a task. Understands what to run (a command, a script path, "open <app>"),
/// when (every N minutes/hours/days, every day/weekday at a time, at login, when a path changes, keep running).
public enum TaskPhrase {
    public static func parse(_ text: String) -> LaunchTask? {
        var t = LaunchTask()
        let lower = text.lowercased()
        var command = text
        // When.
        func time(after word: String) -> (Int, Int)? {
            guard let r = lower.range(of: word) else { return nil }
            let rest = lower[r.upperBound...].trimmingCharacters(in: .whitespaces)
            let token = rest.split(separator: " ").first.map(String.init) ?? ""
            var h = 0, m = 0
            let pm = rest.hasPrefix(token + " pm") || token.hasSuffix("pm"), am = rest.hasPrefix(token + " am") || token.hasSuffix("am")
            let digits = token.replacingOccurrences(of: "pm", with: "").replacingOccurrences(of: "am", with: "")
            let parts = digits.split(separator: ":")
            guard let hh = Int(parts.first ?? "") else { return nil }
            h = hh; m = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
            if pm && h < 12 { h += 12 }
            if am && h == 12 { h = 0 }
            guard (0..<24).contains(h), (0..<60).contains(m) else { return nil }
            return (h, m)
        }
        let units: [(String, Int)] = [("second", 1), ("minute", 60), ("hour", 3600), ("day", 86400)]
        var scheduled = false
        if let r = lower.range(of: #"every\s+(\d+)\s+(second|minute|hour|day)s?"#, options: .regularExpression) {
            let words = lower[r].split(separator: " ")
            if words.count >= 3, let n = Int(words[1]), let u = units.first(where: { words[2].hasPrefix($0.0) }) { t.interval = n * u.1; scheduled = true }
            command = cut(command, lower, r)
        } else if let r = lower.range(of: #"every\s+(minute|hour)"#, options: .regularExpression) {
            t.interval = lower[r].contains("minute") ? 60 : 3600; scheduled = true
            command = cut(command, lower, r)
        }
        let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        if !scheduled {
            let at = time(after: " at ")
            if let d = days.firstIndex(where: { lower.contains("every " + $0) || lower.contains("on " + $0) }) {
                var c = ["Weekday": d]
                if let at { c["Hour"] = at.0; c["Minute"] = at.1 } else { c["Hour"] = 9; c["Minute"] = 0 }
                t.calendar = [c]; scheduled = true
            } else if lower.contains("every weekday") || lower.contains("on weekdays") {
                t.calendar = (1...5).map { ["Weekday": $0, "Hour": at?.0 ?? 9, "Minute": at?.1 ?? 0] }; scheduled = true
            } else if lower.contains("every day") || lower.contains("daily") || at != nil {
                t.calendar = [["Hour": at?.0 ?? 9, "Minute": at?.1 ?? 0]]; scheduled = true
            }
        }
        if lower.contains("at login") || lower.contains("at log in") || lower.contains("at startup") || lower.contains("when i log in") { t.runAtLoad = true; scheduled = true }
        if lower.contains("keep running") || lower.contains("keep it running") || lower.contains("always running") { t.keepAlive = true; t.runAtLoad = true; scheduled = true }
        if let r = lower.range(of: #"when\s+(\S+)\s+changes"#, options: .regularExpression) {
            let path = String(text[r].split(separator: " ")[1])
            t.watchPaths = [path]; scheduled = true
        }
        guard scheduled else { return nil }
        // What.
        var what = command
        for marker in [" every ", " at ", " on ", " when ", " daily", " keep "] {
            if let r = what.lowercased().range(of: marker) { what = String(what[..<r.lowerBound]) }
        }
        what = what.trimmingCharacters(in: .whitespaces)
        for prefix in ["run ", "start ", "execute ", "launch "] where what.lowercased().hasPrefix(prefix) { what = String(what.dropFirst(prefix.count)) }
        if what.lowercased().hasPrefix("open ") {
            t.what = .app
            let app = String(what.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            t.target = app.hasPrefix("/") ? app : "/Applications/\(app.hasSuffix(".app") ? app : app + ".app")"
        } else if what.lowercased().hasPrefix("shortcut ") {
            t.what = .shortcut; t.target = String(what.dropFirst(9)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        } else {
            t.what = .command; t.target = what
        }
        guard !t.target.isEmpty else { return nil }
        let base = (t.target.split(separator: " ").first.map { ($0 as NSString).lastPathComponent } ?? "task")
            .lowercased().replacingOccurrences(of: ".app", with: "").replacingOccurrences(of: ".sh", with: "")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" }
        t.label = "local.task." + (base.isEmpty ? "task" : base)
        return t
    }
    private static func cut(_ s: String, _ lower: String, _ r: Range<String.Index>) -> String {
        let a = lower.distance(from: lower.startIndex, to: r.lowerBound), b = lower.distance(from: lower.startIndex, to: r.upperBound)
        guard a <= s.count, b <= s.count else { return s }
        return String(s.prefix(a)) + String(s.dropFirst(b))
    }
}

/// Smart folders: tasks matching any, all or none of some rules.
public struct TaskSmartFolder: Codable, Equatable, Sendable, Identifiable {
    public enum Match: String, Codable, CaseIterable, Sendable { case all, any, none
        public var title: String { switch self { case .all: return L("All"); case .any: return L("Any"); case .none: return L("None") } }
    }
    public struct Rule: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case enabled, disabled, hasKey, nameContains, programContains, hasTag
            public var title: String {
                switch self { case .enabled: return L("is enabled"); case .disabled: return L("is disabled"); case .hasKey: return L("has the key"); case .nameContains: return L("name contains"); case .programContains: return L("program contains"); case .hasTag: return L("has the tag") }
            }
            public var needsValue: Bool { [.hasKey, .nameContains, .programContains, .hasTag].contains(self) }
        }
        public var kind: Kind
        public var value = ""
        public init(kind: Kind, value: String = "") { self.kind = kind; self.value = value }
        func test(_ i: LaunchItem, keys: Set<String>, tags: [String] = []) -> Bool {
            switch kind {
            case .enabled: return !i.disabled
            case .disabled: return i.disabled
            case .hasKey: return keys.contains(value)
            case .nameContains: return !value.isEmpty && i.name.localizedCaseInsensitiveContains(value)
            case .programContains: return !value.isEmpty && i.program.localizedCaseInsensitiveContains(value)
            case .hasTag: return tags.contains { $0.caseInsensitiveCompare(value.trimmingCharacters(in: .whitespaces)) == .orderedSame }
            }
        }
    }
    public var id = UUID().uuidString
    public var name: String
    public var match: Match = .all
    public var rules: [Rule] = []
    public init(name: String, match: Match = .all, rules: [Rule] = []) { self.name = name; self.match = match; self.rules = rules }
    public var header: String { Lf(L("%@ of the following are true"), match.title) }
    public func matches(_ i: LaunchItem, keys: Set<String> = [], tags: [String] = []) -> Bool {
        let results = rules.map { $0.test(i, keys: keys, tags: tags) }
        switch match {
        case .all: return !results.isEmpty && results.allSatisfy { $0 }
        case .any: return results.contains(true)
        case .none: return !results.contains(true)
        }
    }
}

public enum LaunchLayout: String, Codable, CaseIterable, Sendable { case list, grid, timeline
    public var title: String { switch self { case .list: return L("List"); case .grid: return L("Icons"); case .timeline: return L("Timeline") } }
    public var symbol: String { switch self { case .list: return "list.bullet"; case .grid: return "square.grid.2x2"; case .timeline: return "calendar.day.timeline.left" } }
}

/// The next runs of scheduled items: calendar times (launchd's StartCalendarInterval: missing fields mean "every"),
/// fixed intervals counted from now, cron lines are left out (their schedule text is shown instead).
public enum LaunchTimeline {
    public struct Run: Hashable, Sendable { public var date: Date; public var item: LaunchItem }

    /// Next times one calendar entry matches after `from`, minute by minute up to `horizon` (at most `limit`).
    public static func next(_ c: [String: Int], after from: Date, horizon: TimeInterval, limit: Int, calendar cal: Calendar = .current) -> [Date] {
        var out: [Date] = []
        var t = (cal.dateInterval(of: .minute, for: from)?.start ?? from).addingTimeInterval(60)
        let end = from.addingTimeInterval(horizon)
        while t <= end && out.count < limit {
            let d = cal.dateComponents([.minute, .hour, .day, .weekday, .month], from: t)
            func ok(_ key: String, _ v: Int?) -> Bool { guard let want = c[key] else { return true }; return want == v }
            let weekdayOK = c["Weekday"].map { (($0 % 7) + 7) % 7 == ((d.weekday ?? 1) - 1) } ?? true
            let dayOK = ok("Day", d.day), monthOK = ok("Month", d.month), hourOK = ok("Hour", d.hour), minuteOK = ok("Minute", d.minute)
            if weekdayOK && dayOK && monthOK && hourOK && minuteOK { out.append(t) }
            // Jump ahead: a wrong hour skips to the next hour, a wrong day to the next midnight.
            if !(weekdayOK && dayOK && monthOK) {
                t = cal.startOfDay(for: t.addingTimeInterval(86_400))
            } else if !hourOK {
                t = (cal.dateInterval(of: .hour, for: t)?.start ?? t).addingTimeInterval(3600)
            } else {
                t = t.addingTimeInterval(60)
            }
        }
        return out
    }

    /// Every run of the given items within `horizon` (default one week), earliest first, at most `limit` in all.
    public static func runs(_ items: [LaunchItem], from: Date, horizon: TimeInterval = 7 * 86_400, limit: Int = 500, calendar cal: Calendar = .current) -> [Run] {
        var out: [Run] = []
        for i in items where !i.disabled {
            for c in i.calendar { out += next(c, after: from, horizon: horizon, limit: 50, calendar: cal).map { Run(date: $0, item: i) } }
            if let s = i.interval, s > 0 {
                let n = min(50, Int(horizon / Double(s)))
                if n > 0 { out += (1...n).map { Run(date: from.addingTimeInterval(Double($0 * s)), item: i) } }
            }
        }
        return Array(out.sorted { $0.date < $1.date }.prefix(limit))
    }
}

/// A script wrapped as a small app, so it shows under its own name in privacy settings and can be opened like an app.
public enum ScriptApp {
    /// The files of the bundle, relative to the .app folder: an Info.plist and the script as the executable.
    public static func files(name: String, script: String, bundleID: String) -> [(path: String, data: Data, executable: Bool)] {
        let exe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let plist: [String: Any] = ["CFBundleName": name, "CFBundleExecutable": exe, "CFBundleIdentifier": bundleID, "CFBundlePackageType": "APPL",
                                    "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1", "LSUIElement": true, "LSMinimumSystemVersion": "14.0"]
        let data = (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? Data()
        let body = script.hasPrefix("#!") ? script : "#!/bin/sh\n" + script
        return [("Contents/Info.plist", data, false), ("Contents/MacOS/" + exe, Data(body.utf8), true)]
    }
}
