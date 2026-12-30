import Foundation

/// File Tools from the command line. `resize`, `convert` and `checksum` run in the command-line process itself (no
/// app needed): options not given come from the saved settings, and nothing given here is ever saved.
public enum FileToolsCLI {
    public static let actions: [CLIAction] = [
        CLIAction("rename", arguments: "<files…>", summary: L("Open the batch-rename window with these files")),
        CLIAction("undo-rename", summary: L("Put back the last batch of renames")),
        CLIAction("resize", arguments: "<files…> [--width N] [--height N] [--unit px|%|cm|in] [--fit fill|fit|stretch|bars] [--preset N|name] [--shrink-only] [--replace] [--ignore-orientation on|off] [--remove-metadata] [--quality N] [--keep-date] [--name \"%1 (%2)\"] [--to folder] [--format jpeg|png|heic|…] [--show-settings]", summary: L("Resize pictures (paths can also come from a pipe)")),
        CLIAction("convert", arguments: "--preset <name> [--list file] [files…] [--to folder]", summary: L("Convert files with a preset; --list reads one path per line")),
        CLIAction("images", arguments: "<files…>", summary: L("Open the resize and convert window with these files")),
        CLIAction("checksum", arguments: "[--algorithm sha256,md5] <files…>", summary: L("Print checksums (sha256 by default)")),
        CLIAction("checksums", arguments: "<files…>", summary: L("Open the checksum window with these files")),
        CLIAction("new", arguments: "<template> <folder> [name]", summary: L("Make a new item from a template")),
        CLIAction("drop-zones", summary: L("Show the drop zones window")),
    ]

    public struct Failure: Error, LocalizedError, Equatable {
        public var message: String
        public init(_ m: String) { message = m }
        public var errorDescription: String? { message }
    }

    public struct ResizeRequest: Equatable {
        public var inputs: [String] = []
        public var preset: ImagePreset
        public var settings: ImageSettings
        public var folder: String?
        public var showSettings = false
    }

    /// Reads `resize` options over the saved settings.
    public static func parseResize(_ args: [String], saved: ImageSettings) throws -> ResizeRequest {
        var s = saved
        var custom = saved.custom
        var preset: ImagePreset? = saved.preset(id: saved.lastPreset)
        var usedCustom = false
        var r = ResizeRequest(preset: preset ?? custom, settings: s)
        var i = 0
        func value(_ name: String) throws -> String {
            i += 1
            guard i < args.count, !args[i].hasPrefix("--") || Double(args[i]) != nil else { throw Failure(Lf(L("%@ needs a value."), name)) }
            return args[i]
        }
        func number(_ name: String) throws -> Double {
            let v = try value(name)
            guard let d = Double(v), d >= 0, d <= 100_000 else { throw Failure(Lf(L("“%@” isn't a valid size for %@ (0–100000)."), v, name)) }
            return d
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--width", "-w": custom.width = try number(a); usedCustom = true
            case "--height", "-h": custom.height = try number(a); usedCustom = true
            case "--unit", "-u":
                let v = try value(a).lowercased()
                switch v {
                case "px", "pixel", "pixels": custom.unit = .pixels
                case "%", "percent": custom.unit = .percent
                case "cm", "centimeter", "centimeters", "centimetre", "centimetres": custom.unit = .centimeters
                case "in", "inch", "inches": custom.unit = .inches
                default: throw Failure(Lf(L("Unknown unit “%@”: use px, %%, cm or in."), v))
                }
                usedCustom = true
            case "--fit", "-f":
                let v = try value(a).lowercased()
                switch v {
                case "fill": custom.fit = .fill
                case "fit": custom.fit = .fit
                case "stretch": custom.fit = .stretch
                case "bars", "letterbox": custom.fit = .letterbox
                default: throw Failure(Lf(L("Unknown fit “%@”: use fill, fit, stretch or bars."), v))
                }
                usedCustom = true
            case "--preset", "-p":
                let v = try value(a)
                if let n = Int(v) {
                    guard n >= 0, n < saved.presets.count else { throw Failure(Lf(L("There is no preset number %d (0–%d). No files were changed."), n, saved.presets.count - 1)) }
                    preset = saved.presets[n]
                } else if let p = saved.presets.first(where: { $0.name.caseInsensitiveCompare(v) == .orderedSame || $0.path.caseInsensitiveCompare(v) == .orderedSame || $0.id == v }) {
                    preset = p
                } else { throw Failure(Lf(L("There is no preset called “%@”. No files were changed."), v)) }
            case "--shrink-only", "-s": s.shrinkOnly = true
            case "--replace", "-r": s.replaceOriginals = true
            case "--ignore-orientation":
                let v = try value(a).lowercased()
                guard ["on", "off", "yes", "no", "true", "false"].contains(v) else { throw Failure(L("--ignore-orientation takes on or off.")) }
                s.ignoreOrientation = ["on", "yes", "true"].contains(v)
            case "--remove-metadata", "-m": s.metadata = .stripAll
            case "--quality", "-q":
                let v = try value(a)
                guard let q = Int(v), (1...100).contains(q) else { throw Failure(Lf(L("“%@” isn't a quality from 1 to 100."), v)) }
                for f in ImageFormat.allCases where f.isLossy { s.qualities[f.rawValue] = q }
            case "--keep-date", "-k": s.keepDates = true
            case "--name", "-n": s.namePattern = try value(a)
            case "--to", "-d", "--destination": r.folder = try value(a)
            case "--format":
                let v = try value(a).lowercased()
                guard let f = ImageFormat.allCases.first(where: { $0.rawValue.lowercased() == v || $0.extensions.contains(v) }) else {
                    throw Failure(Lf(L("Unknown format “%@”."), v))
                }
                custom.format = f; preset?.format = f
            case "--show-settings": r.showSettings = true
            default:
                if a.hasPrefix("-") && a.count > 1 { throw Failure(Lf(L("Unknown option “%@”. `help` lists the options."), a)) }
                r.inputs.append(a)
            }
            i += 1
        }
        if custom.unit == .pixels && usedCustom && custom.width == 0 && custom.height == 0 { throw Failure(L("Give --width, --height, or both.")) }
        r.preset = usedCustom ? custom : (preset ?? custom)
        r.settings = s
        return r
    }

    /// Expands wildcards (in name order), drops duplicates (other spelling, links) and keeps the order given.
    public static func expand(_ inputs: [String], cwd: String = FileManager.default.currentDirectoryPath) -> (paths: [URL], unmatched: [String]) {
        var out: [URL] = []
        var unmatched: [String] = []
        var seen = Set<String>()
        for raw in inputs {
            let p = (raw as NSString).expandingTildeInPath
            let abs = p.hasPrefix("/") ? p : (cwd as NSString).appendingPathComponent(p)
            var matches: [String] = []
            if abs.contains("*") || abs.contains("?") || abs.contains("[") {
                var g = glob_t()
                if glob(abs, 0, nil, &g) == 0 {
                    for k in 0..<Int(g.gl_pathc) { if let c = g.gl_pathv[k] { matches.append(String(cString: c)) } }
                }
                globfree(&g)
                matches.sort { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
                if matches.isEmpty { unmatched.append(raw) }
            } else { matches = [abs] }
            for m in matches {
                let key = URL(fileURLWithPath: m).resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
                if seen.insert(key).inserted { out.append(URL(fileURLWithPath: m).standardizedFileURL) }
            }
        }
        return (out, unmatched)
    }

    /// Lines of a list file (one path per line; blank lines and `#` comments skipped).
    public static func listFile(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    public static func settingsText(_ s: ImageSettings) -> String {
        var lines = [L("Presets:")]
        for (i, p) in s.presets.enumerated() { lines.append("  \(i): \(p.path) — \(p.summary)") }
        lines.append(Lf(L("Custom: %@"), s.custom.summary))
        lines.append(Lf(L("Shrink only: %@"), s.shrinkOnly ? L("on") : L("off")))
        lines.append(Lf(L("Ignore orientation: %@"), s.ignoreOrientation ? L("on") : L("off")))
        lines.append(Lf(L("File name: %@"), s.namePattern))
        lines.append(Lf(L("Metadata: %@"), s.metadata.title))
        lines.append(Lf(L("Keep dates: %@"), s.keepDates ? L("on") : L("off")))
        return lines.joined(separator: "\n")
    }

    /// Runs a resize or convert job and reports line by line (screen readers read each step). Exit 0 when every
    /// file succeeded, 1 otherwise.
    public static func run(_ urls: [URL], preset: ImagePreset, settings: ImageSettings, folder: URL?, ops: ImageFileOps = ImageFileOps(),
                           out: (String) -> Void) -> Int32 {
        guard !urls.isEmpty else { out(L("No files were given.")); return 1 }
        out(Lf(L("Processing %d file(s)…"), urls.count))
        var errors = 0
        var lastPct = -1
        for (i, u) in urls.enumerated() {
            let r = ImageProcessor.process(u, job: ImageJob(preset: preset, settings: settings, folder: folder, ops: ops))
            switch r.status {
            case .failed, .cancelled: errors += 1; out(Lf(L("%@: %@"), u.lastPathComponent, r.message))
            case .skipped: errors += 1; out(Lf(L("%@ skipped: %@"), u.lastPathComponent, r.message))
            default: if !r.message.isEmpty { out(Lf(L("%@: %@"), u.lastPathComponent, r.message)) }
            }
            let pct = (i + 1) * 100 / urls.count
            if pct != lastPct { out(Lf(L("Progress: %d%%"), pct)); lastPct = pct }
        }
        if errors == 0 { out(urls.count == 1 ? L("The file succeeded.") : Lf(L("All %d files succeeded."), urls.count)); return 0 }
        out(Lf(L("Completed with %d errors."), errors))
        return 1
    }

    /// `checksum`: one line per file and algorithm, as `*sum` tools print them.
    public static func checksum(_ args: [String], out: (String) -> Void) -> Int32 {
        var algs: [HashAlgorithm] = [.sha256]
        var files: [String] = []
        var i = 0
        while i < args.count {
            if args[i] == "--algorithm" || args[i] == "-a" {
                i += 1
                guard i < args.count else { out(L("--algorithm needs a value.")); return 1 }
                let list = args[i].split(separator: ",").map { HashAlgorithm.named(String($0)) }
                guard !list.contains(where: { $0 == nil }) else {
                    out(Lf(L("Unknown algorithm in “%@”. Known: %@."), args[i], HashAlgorithm.allCases.map(\.rawValue).joined(separator: ", "))); return 1
                }
                algs = list.compactMap { $0 }
            } else if args[i].hasPrefix("-") { out(Lf(L("Unknown option “%@”."), args[i])); return 1 }
            else { files.append(args[i]) }
            i += 1
        }
        let (urls, unmatched) = expand(files)
        for u in unmatched { out(Lf(L("No files match %@."), u)) }
        guard !urls.isEmpty else { out(L("No files were given.")); return 1 }
        var code: Int32 = unmatched.isEmpty ? 0 : 1
        for u in urls {
            do {
                let h = try MultiHasher.hash(file: u, algorithms: Set(algs))
                for a in algs { if let d = h[a] { out((algs.count > 1 ? a.title + " " : "") + Hex.string(d) + "  " + u.path) } }
            } catch { out("\(u.path): \(error.localizedDescription)"); code = 1 }
        }
        return code
    }
}
