import Foundation

/// "Which previewer handles this file?" in plain words: its type, our format, the colours used and the verdict.
public struct PreviewVerdict: Equatable, Sendable {
    public enum Kind: String, Sendable { case ours, oursUnlessReserved, systemOnly, switchedOff, unclaimed, plainOrSystem, systemFirst, systemLikely }
    public var kind: Kind
    public var typeID: String
    public var formatTitle: String
    public var family: PreviewFamily?
    public var language: String?
    public var sentence: String
}

public enum PreviewCheck {
    /// `typeID` and `conforms` come from macOS (the file's content type and its parents).
    /// `systemMajor` is the macOS major version (types macOS 26 and later keep for their own previewer, BUG 23).
    public static func verdict(fileName: String, typeID: String, conforms: [String], settings: PreviewSettings, bundleID: String,
                               systemMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> PreviewVerdict {
        let all = Set([typeID] + conforms)
        let format = PreviewFormats.format(forFileName: fileName)
        let ext = (fileName as NSString).pathExtension.lowercased()
        let isOursImage = format.family == .images
        if !isOursImage && (!all.isDisjoint(with: PreviewFormats.systemOnlyTypes) || all.contains("public.image")) {
            return PreviewVerdict(kind: .systemOnly, typeID: typeID, formatTitle: format.title, family: nil, language: nil,
                                  sentence: Lf(L("macOS keeps .%@ files (%@) for its own preview; no other app can take them over."), ext.isEmpty ? fileName : ext, typeID))
        }
        let language = format.family == .code && !["csv", "tsv", "json"].contains(format.id)
            ? (settings.ruleLanguage(for: fileName).flatMap(SyntaxLanguages.language) ?? SyntaxLanguages.detect(fileName: fileName, firstLine: nil)) : nil
        if !settings.enabled || !settings.isPreviewOn(format.id) || (language.map { !settings.isPreviewOn($0.id) } ?? false) {
            return PreviewVerdict(kind: .switchedOff, typeID: typeID, formatTitle: format.title, family: format.family, language: language?.name,
                                  sentence: L("Our preview for this kind of file is switched off in Settings, so macOS shows its own."))
        }
        // Do our extensions claim this type (or one of its parents)?
        var claimed = Set<String>()
        for f in PreviewFormats.all where f.family == format.family { claimed.formUnion(f.resolvedTypes(bundleID: bundleID)) }
        if all.isDisjoint(with: claimed) {
            return PreviewVerdict(kind: .unclaimed, typeID: typeID, formatTitle: format.title, family: format.family, language: language?.name,
                                  sentence: Lf(L("Another app has given .%@ files its own type (%@), which our previews don't list. Use Open With or the sample window to view it."), ext, typeID))
        }
        // What can be known without asking Quick Look (which has no public way to say who will answer), from the
        // real-Mac test on macOS 27.2: macOS's built-in previewers keep some types even when we list them exactly,
        // and when we list only a parent of the file's type, macOS's own plain-text preview answers first.
        if format.keptBySystem && systemMajor >= 26 {
            return PreviewVerdict(kind: .systemFirst, typeID: typeID, formatTitle: format.title, family: format.family, language: language?.name,
                                  sentence: Lf(L("macOS %d shows .%@ files (%@) with its own built-in preview, although ours lists the type: no app's preview can take it over on this macOS version. Ours shows in the Preview Sample window (run previews sample <file>), and may be used on older macOS versions."), systemMajor, ext.isEmpty ? fileName : ext, typeID))
        }
        if !claimed.contains(typeID) && !typeID.hasPrefix("dyn.") {
            let parent = conforms.first { claimed.contains($0) } ?? ""
            return PreviewVerdict(kind: .systemLikely, typeID: typeID, formatTitle: format.title, family: format.family, language: language?.name,
                                  sentence: Lf(L("Another app gives .%@ files their own type (%@), and our previews list only a parent type (%@), so macOS's own plain-text preview is likely to answer first. The Preview Sample window shows ours."), ext, typeID, parent))
        }
        if format.id == "other" && language == nil {
            return PreviewVerdict(kind: .plainOrSystem, typeID: typeID, formatTitle: format.title, family: .code, language: nil,
                                  sentence: L("Shown as plain text when it is text; anything else is left to macOS."))
        }
        let what = language.map { Lf(L("%@ with %@ colours"), format.title, $0.name) } ?? format.title
        if format.sometimesReserved {
            return PreviewVerdict(kind: .oursUnlessReserved, typeID: typeID, formatTitle: format.title, family: format.family, language: language?.name,
                                  sentence: Lf(L("Our %@ preview (%@) is used, unless this macOS version keeps the type for itself."), format.family.title, what))
        }
        return PreviewVerdict(kind: .ours, typeID: typeID, formatTitle: format.title, family: format.family, language: language?.name,
                              sentence: Lf(L("Our %@ preview shows it (%@)."), format.family.title, what))
    }

    /// Other Quick Look extensions on this Mac, from `pluginkit -m -v -p com.apple.quicklook.preview` output:
    /// bundle id, path and whether they look like Markdown or code previewers.
    public struct OtherExtension: Equatable, Sendable {
        public var bundleID: String
        public var path: String
        public var enabled: Bool
        public var competes: Bool
    }

    public static func otherExtensions(pluginkitOutput: String, ourPrefix: String) -> [OtherExtension] {
        var out: [OtherExtension] = []
        for raw in pluginkitOutput.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let enabled = !line.hasPrefix("-")
            let body = line.drop { $0 == "+" || $0 == "-" || $0 == "!" || $0 == "=" || $0 == " " }
            let fields = body.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let first = fields.first else { continue }
            let id = first.split(separator: "(").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? first
            if id.hasPrefix(ourPrefix) || id.hasPrefix("com.apple.") { continue }
            let path = fields.first { $0.hasPrefix("/") } ?? ""
            let l = (id + " " + path).lowercased()
            let competes = ["markdown", "syntax", "sourcecode", "source-code", "code", "qlmd", "peek", "glance", "qlstephen", "colorcode", "json", "svg", "stl", "gcode"].contains { l.contains($0) }
            out.append(OtherExtension(bundleID: id, path: path, enabled: enabled, competes: competes))
        }
        return out
    }
}

/// `run previews …` from the command line: render a file to HTML with the app's own settings (options given on the
/// command line win for that run only), check which previewer handles a file, list formats.
public enum PreviewCLI {
    public static let actions: [CLIAction] = [
        CLIAction("render", arguments: "<file> [--out file.html|file.rtf|folder] [--format html|rtf] [--appearance light|dark|system] [--theme id] [--as language] [--source] [--line-numbers on|off] [--wrap none|soft|hard] [--font-size N] [--width N]", summary: L("Write a file's preview as a web page or rich text (uses your preview settings)")),
        CLIAction("check", arguments: "<file>", summary: L("Say which previewer shows a file and why")),
        CLIAction("formats", arguments: "[--json]", summary: L("List the formats the previews handle")),
        CLIAction("reset-thumbnails", summary: L("Ask macOS to redraw Quick Look thumbnails")),
        CLIAction("sample", arguments: "[file]", summary: L("Open the preview sample window")),
    ]

    public struct RenderOptions: Equatable {
        public var file = ""
        public var out: String?
        public var forceFormat: String?
        public var settings: PreviewSettings
        /// Rich text instead of a web page (`--format rtf`, or an output file ending in .rtf).
        public var rtf = false
    }

    public struct Failure: Error, Equatable { public var message: String }

    public static func parseRender(_ args: [String], settings base: PreviewSettings) throws -> RenderOptions {
        var o = RenderOptions(settings: base)
        var i = 0
        func value() throws -> String {
            guard i + 1 < args.count else { throw Failure(message: Lf(L("%@ needs a value."), args[i])) }
            i += 1
            return args[i]
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--out", "-o": o.out = try value()
            case "--appearance":
                guard let v = PreviewAppearance(rawValue: try value()) else { throw Failure(message: L("--appearance is light, dark or system.")) }
                o.settings.appearance = v
            case "--theme":
                let id = try value()
                guard let t = o.settings.allThemes.first(where: { $0.id == id || $0.name.lowercased() == id.lowercased() }) else {
                    throw Failure(message: Lf(L("No colour scheme called %@. Schemes: %@"), id, o.settings.allThemes.map(\.id).joined(separator: ", ")))
                }
                if t.dark { o.settings.themeDark = t.id; if o.settings.appearance == .system { o.settings.appearance = .dark } }
                else { o.settings.themeLight = t.id; if o.settings.appearance == .system { o.settings.appearance = .light } }
            case "--as": o.forceFormat = try value()
            case "--format":
                let v = try value().lowercased()
                guard v == "html" || v == "rtf" else { throw Failure(message: L("--format is html or rtf.")) }
                o.rtf = v == "rtf"
            case "--source": o.settings.markdown.showSource = true
            case "--line-numbers":
                let v = try value()
                guard v == "on" || v == "off" else { throw Failure(message: L("--line-numbers is on or off.")) }
                o.settings.lineNumbers = v == "on" ? .shown : .hidden
            case "--wrap":
                guard let v = WrapMode(rawValue: try value()) else { throw Failure(message: L("--wrap is none, soft or hard.")) }
                o.settings.wrap = v
            case "--font-size":
                guard let v = Double(try value()), v >= 6, v <= 72 else { throw Failure(message: L("--font-size is a number from 6 to 72.")) }
                o.settings.fontSize = v
            case "--width":
                guard let v = Int(try value()), v > 0 else { throw Failure(message: L("--width is a number of characters.")) }
                o.settings.wrap = .hard; o.settings.wrapColumn = v
            default:
                if a.hasPrefix("-") { throw Failure(message: Lf(L("Unknown option %@."), a)) }
                guard o.file.isEmpty else { throw Failure(message: L("Give one file at a time.")) }
                o.file = a
            }
            i += 1
        }
        guard !o.file.isEmpty else { throw Failure(message: L("render needs a file.")) }
        if let out = o.out, out.lowercased().hasSuffix(".rtf") { o.rtf = true }
        o.settings.engine = o.rtf ? .richText : .web
        // A preview from the command line always shows, even when the tool or the format is switched off.
        o.settings.enabled = true
        o.settings.previewsOff = []
        return o
    }

    /// Where `render` writes: the given file, a file in the given folder, or nil for standard output.
    public static func outputURL(_ out: String?, for file: String, rtf: Bool = false) -> URL? {
        guard let out else { return nil }
        let u = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue {
            return u.appendingPathComponent((file as NSString).lastPathComponent + (rtf ? ".rtf" : ".html"))
        }
        return u
    }

    public static func formatsText(json: Bool, bundleID: String) -> String {
        if json {
            let list = PreviewFormats.all.map { f -> [String: Any] in
                ["id": f.id, "family": f.family.rawValue, "title": f.title, "types": f.resolvedTypes(bundleID: bundleID), "extensions": f.extensions, "thumbnail": f.thumbnail]
            }
            let langs = SyntaxLanguages.all.map { ["id": $0.id, "name": $0.name, "extensions": $0.extensions] as [String: Any] }
            let d = (try? JSONSerialization.data(withJSONObject: ["formats": list, "languages": langs], options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return String(decoding: d, as: UTF8.self)
        }
        var lines: [String] = []
        for fam in PreviewFamily.allCases {
            lines.append(fam.title)
            for f in PreviewFormats.formats(in: fam) {
                let exts = f.extensions == ["*"] ? L("(source code, see languages)") : f.extensions.map { "." + $0 }.joined(separator: " ")
                lines.append("  \(f.title): \(exts)")
            }
        }
        lines.append(Lf(L("Languages with colours: %d"), SyntaxLanguages.all.count))
        return lines.joined(separator: "\n")
    }
}
