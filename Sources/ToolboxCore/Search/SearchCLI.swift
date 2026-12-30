import Foundation

/// File Search from the command line. `find` (print mode) and `filelist` run in the command-line process: `find`
/// reads the index the app keeps (asking a running app to save it first) and prints results; `filelist` walks one
/// folder. The other actions are sent to the app.
public enum SearchCLI {
    public static let actions: [CLIAction] = [
        CLIAction("find", arguments: "<search…> [--sort name|path|size|dm|dc|… [--descending]] [--columns name,path,size,dm] [--limit N] [--offset N] [--csv|--tsv|--json|--efu|--txt] [--export file] [--count] [--case] [--whole-words] [--path] [--diacritics] [--regex] [--folder path] [--list file.efu]", summary: L("Print matching files from the index")),
        CLIAction("open", arguments: "[search…] [--filter id] [--sort col] [--select path] [--new-window] [--case] [--whole-words] [--path] [--regex]", summary: L("Open a search window with this search")),
        CLIAction("rescan", arguments: "[folder]", summary: L("Read a folder (or every indexed place) from disk again")),
        CLIAction("rebuild", summary: L("Build the index again from scratch")),
        CLIAction("pause", summary: L("Pause index updates (changes are kept and applied on resume)")),
        CLIAction("resume", summary: L("Apply held changes and keep the index current again")),
        CLIAction("status", summary: L("Show the index state: items, last save, problems")),
        CLIAction("filelist", arguments: "<folder> [--out file] [--format efu|csv|txt|m3u|m3u8] [--include *.jpg;*.png] [--exclude *.tmp] [--no-subfolders] [--skip-hidden]", summary: L("Make a file list of a folder")),
        CLIAction("list", arguments: "<file.efu>", summary: L("Open a file list in a search window")),
    ]

    public struct Failure: Error, LocalizedError, Equatable {
        public var message: String
        public init(_ m: String) { message = m }
        public var errorDescription: String? { message }
    }

    public enum Output: String, Equatable, Sendable { case plain, csv, tsv, json, efu, txt }

    public struct FindRequest: Equatable {
        public var query = ""
        public var match: MatchOptions
        public var sort: SortSpec?
        public var columns: [String] = ["fullpath"]
        public var columnsGiven = false
        public var limit: Int?
        public var offset = 0
        public var output: Output = .plain
        public var export: String?
        public var countOnly = false
        public var folder: String?
        public var list: String?
    }

    static func value(_ args: [String], _ i: inout Int, _ name: String) throws -> String {
        i += 1
        guard i < args.count else { throw Failure(Lf(L("%@ needs a value."), name)) }
        return args[i]
    }

    static func matchFlag(_ a: String, _ m: inout MatchOptions) -> Bool {
        switch a {
        case "--case": m.matchCase = true
        case "--whole-words", "--ww": m.wholeWord = true
        case "--path": m.matchPath = true
        case "--diacritics": m.matchDiacritics = true
        case "--regex": m.regex = true
        case "--prefix": m.prefix = true
        case "--suffix": m.suffix = true
        default: return false
        }
        return true
    }

    public static func parseFind(_ args: [String], saved: SearchSettings) throws -> FindRequest {
        var r = FindRequest(match: saved.match)
        var words: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            if matchFlag(a, &r.match) { i += 1; continue }
            switch a {
            case "--sort", "-s":
                var v = try value(args, &i, a).lowercased()
                var asc = true
                if v.hasSuffix("-desc") { v.removeLast(5); asc = false }
                guard ResultColumns.isIndexed(v) || SearchFunctions.function(v) != nil || ["runcount", "rc"].contains(v) else {
                    throw Failure(Lf(L("Can't sort by “%@”: use name, path, size, ext, dm, dc, da or a property name."), v))
                }
                r.sort = SortSpec(column: v, ascending: r.sort?.ascending ?? asc)
            case "--descending", "-d":
                r.sort = SortSpec(column: r.sort?.column ?? "name", ascending: false)
            case "--columns", "-c":
                let v = try value(args, &i, a)
                r.columns = v.split(whereSeparator: { $0 == "," || $0 == ";" }).map { String($0).lowercased() }
                guard !r.columns.isEmpty else { throw Failure(L("--columns needs at least one column.")) }
                r.columnsGiven = true
            case "--limit", "-n":
                let v = try value(args, &i, a)
                guard let n = Int(v), n > 0 else { throw Failure(Lf(L("“%@” isn't a valid number for %@."), v, a)) }
                r.limit = n
            case "--offset":
                let v = try value(args, &i, a)
                guard let n = Int(v), n >= 0 else { throw Failure(Lf(L("“%@” isn't a valid number for %@."), v, a)) }
                r.offset = n
            case "--csv": r.output = .csv
            case "--tsv": r.output = .tsv
            case "--json": r.output = .json
            case "--efu": r.output = .efu
            case "--txt": r.output = .txt
            case "--export", "-o": r.export = try value(args, &i, a)
            case "--count": r.countOnly = true
            case "--folder": r.folder = try value(args, &i, a)
            case "--list": r.list = try value(args, &i, a)
            default:
                if a.hasPrefix("--") { throw Failure(Lf(L("Unknown option “%@”. `help search` lists the options."), a)) }
                words.append(a.contains(" ") && !a.hasPrefix("\"") ? "\"\(a)\"" : a)
            }
            i += 1
        }
        r.query = words.joined(separator: " ")
        if let e = r.export, r.output == .plain {
            r.output = Output(rawValue: (e as NSString).pathExtension.lowercased()) ?? .txt
        }
        if !r.columnsGiven && [.csv, .tsv, .json].contains(r.output) { r.columns = ["name", "path", "size", "dm"] }
        return r
    }

    /// Runs a find request on an index and returns the text to print (or write).
    public static func find(_ r: FindRequest, index: FileIndex, settings: SearchSettings, library: SearchLibrary = SearchLibrary(),
                            runHistory: RunHistory = RunHistory(), omissions: Omissions = Omissions(), now: Date = Date()) throws -> String {
        var env = SearchEnvironment()
        env.syntax = settings.syntax
        env.now = now
        env.macros = library.allMacros
        env.runHistory = runHistory.records
        env.omittedPaths = Set(omissions.paths)
        env.omittedPatterns = omissions.patterns
        env.omissionsOn = settings.omissionsOn
        if let f = r.folder { env.folder = (f, true) }
        let parsed = QueryParser.parse(r.query, options: r.match, syntax: settings.syntax, macros: env.macros)
        if let w = parsed.warnings.first { throw Failure(w) }
        let run = QueryRun(parsed, index: index, env: env)
        guard var items = run.run() else { throw Failure(L("The search was stopped.")) }
        if r.countOnly { return String(items.count) }
        let spec = r.sort ?? parsed.view.sort.map { SortSpec(column: $0, ascending: !(parsed.view.descending ?? false)) } ?? settings.sort
        let reader = PropertyReader()
        let value: (String, UInt32) -> String = { c, i in ResultText.value(c, i, index: index, settings: settings, runHistory: runHistory, properties: reader) }
        let runs: [UInt32: RunRecord] = index.read {
            var m: [UInt32: RunRecord] = [:]
            if !runHistory.records.isEmpty { for i in items { if let rr = runHistory.records[index.path(i)] { m[i] = rr } } }
            return m
        }
        _ = ResultSorter.sort(&items, index: index, spec: spec, foldersFirst: parsed.view.foldersFirst ?? settings.foldersFirst, runHistory: runs,
                              value: { c, i in value(c, i) })
        if r.offset > 0 { items = Array(items.dropFirst(r.offset)) }
        if let n = r.limit { items = Array(items.prefix(n)) }
        switch r.output {
        case .plain:
            return index.read { items.map { i in r.columns.map { value($0, i) }.joined(separator: "\t") }.joined(separator: "\n") }
        case .csv, .tsv:
            return String(decoding: ResultsExport.export(items, index: index, columns: r.columns, format: r.output == .csv ? .csv : .tsv, value: value), as: UTF8.self)
        case .efu, .txt:
            return String(decoding: ResultsExport.export(items, index: index, columns: r.columns, format: r.output == .efu ? .efu : .txt, value: value), as: UTF8.self)
        case .json:
            let rows: [[String: String]] = index.read { items.map { i in Dictionary(uniqueKeysWithValues: r.columns.map { ($0, value($0, i)) }) } }
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            return String(decoding: (try? e.encode(rows)) ?? Data(), as: UTF8.self)
        }
    }

    public struct FileListRequest: Equatable {
        public var folder: String
        public var out: String?
        public var format: FileListFormat = .efu
        public var include: [String] = []
        public var exclude: [String] = []
        public var subfolders = true
        public var skipHidden = false
    }

    public static func parseFileList(_ args: [String]) throws -> FileListRequest {
        var folder: String?
        var r = FileListRequest(folder: "")
        var i = 0
        func patterns(_ s: String) -> [String] { s.split(whereSeparator: { $0 == ";" || $0 == "," }).map { String($0).trimmingCharacters(in: .whitespaces) } }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--out", "-o": r.out = try value(args, &i, a)
            case "--format", "-f":
                let v = try value(args, &i, a)
                guard let f = FileListFormat.from(extension: v) else { throw Failure(Lf(L("Unknown format “%@”: use efu, csv, txt, m3u or m3u8."), v)) }
                r.format = f
            case "--include": r.include += patterns(try value(args, &i, a))
            case "--exclude": r.exclude += patterns(try value(args, &i, a))
            case "--no-subfolders": r.subfolders = false
            case "--skip-hidden": r.skipHidden = true
            default:
                if a.hasPrefix("--") { throw Failure(Lf(L("Unknown option “%@”."), a)) }
                guard folder == nil else { throw Failure(L("Give one folder.")) }
                folder = a
            }
            i += 1
        }
        guard let f = folder else { throw Failure(L("Give the folder to list.")) }
        r.folder = f
        if let o = r.out, !args.contains("--format") && !args.contains("-f"), let f = FileListFormat.from(extension: (o as NSString).pathExtension) { r.format = f }
        return r
    }

    public struct OpenRequest: Equatable {
        public var query = ""
        public var filter: String?
        public var sort: SortSpec?
        public var select: String?
        public var newWindow = false
        public var match: MatchOptions?
    }

    /// `open` arguments as they arrive from a link (`arg00=…`, `filter=…`).
    public static func parseOpen(_ args: [String]) -> OpenRequest {
        var r = OpenRequest()
        var m = MatchOptions(), anyMatch = false
        var words: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            if matchFlag(a, &m) { anyMatch = true; i += 1; continue }
            switch a {
            case "--filter": i += 1; if i < args.count { r.filter = args[i] }
            case "--sort": i += 1; if i < args.count { r.sort = SortSpec(column: args[i].lowercased()) }
            case "--select": i += 1; if i < args.count { r.select = args[i] }
            case "--new-window": r.newWindow = true
            case "--descending": r.sort = SortSpec(column: r.sort?.column ?? "name", ascending: false)
            default: words.append(a)
            }
            i += 1
        }
        r.query = words.joined(separator: " ")
        if anyMatch { r.match = m }
        return r
    }
}

/// Text of one result column (shared by the window, export and the command line).
public enum ResultText {
    public static func value(_ column: String, _ i: UInt32, index idx: FileIndex, settings: SearchSettings, runHistory: RunHistory,
                             properties: PropertyReader) -> String {
        let f = CSV.dateFormatter
        func date(_ s: Int32) -> String { FileIndex.date(s).map(f.string) ?? "" }
        switch column {
        case "name": return idx.name(i)
        case "path": return idx.parentPath(i)
        case "fullpath": return idx.path(i)
        case "size":
            if idx.isFolder(i) && !settings.index.folderSizes { return "" }
            return SizeText.format(idx.sizeOf(i), style: settings.sizeStyle, unit: settings.sizeUnit)
        case "ext": return idx.isFolder(i) ? "" : (idx.name(i) as NSString).pathExtension
        case "type": return ResultColumns.typeDescription(idx.name(i), isFolder: idx.isFolder(i))
        case "dm": return date(idx.modifiedOf(i))
        case "dc": return date(idx.createdOf(i))
        case "da": return date(idx.accessedOf(i))
        case "rc": return date(idx.changedOf(i))
        case "attributes": return ResultColumns.attributes(idx.flagSet(i))
        case "runcount": return runHistory.records[idx.path(i)].map { String($0.count) } ?? ""
        case "dr": return runHistory.records[idx.path(i)].map { f.string(from: $0.last) } ?? ""
        default:
            return properties.value(column, path: idx.path(i), isFolder: idx.isFolder(i))?.text ?? ""
        }
    }
}
