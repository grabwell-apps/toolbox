import Foundation

public struct TemplateSettings: Codable, Equatable, Sendable {
    /// Empty = the default folder (Templates in the app's data folder).
    public var folder = ""
    public var hideExtension = true
    public var hideLeadingDigits = false
    public var replaceVariables = false
    public var askName = true
    public init() {}
    public init(from decoder: Decoder) throws {
        let d = TemplateSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        folder = v(.folder, d.folder); hideExtension = v(.hideExtension, d.hideExtension)
        hideLeadingDigits = v(.hideLeadingDigits, d.hideLeadingDigits); replaceVariables = v(.replaceVariables, d.replaceVariables)
        askName = v(.askName, d.askName)
    }
}

/// One template: a file, folder or alias in the templates folder.
public struct TemplateEntry: Equatable, Sendable, Identifiable {
    public var url: URL
    public var isFolder: Bool
    /// What the menu shows (extension and number prefix hidden as set, variables resolved).
    public var title: String
    /// The name the new item gets (before a number is added for a clash).
    public var newName: String
    public var id: String { url.path }
}

public enum Templates {
    public static let folderName = "Templates"

    /// Templates in Finder's order: folders first, then files, each in natural order ("2" before "10"). Hidden and
    /// system files are left out; hidden folders are listed.
    public static func list(_ folder: URL, settings s: TemplateSettings, now: Date = Date(), parent: String = "", user: String = NSUserName()) -> [TemplateEntry] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        var out: [TemplateEntry] = []
        for n in names {
            if n == ".DS_Store" || n == "Icon\r" || n.hasPrefix("._") || n == ".localized" { continue }
            let url = folder.appendingPathComponent(n)
            var dir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &dir) else { continue }
            let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
            let isFolder = dir.boolValue && !isPackage
            if n.hasPrefix(".") && !isFolder { continue }
            if !isFolder, (try? url.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true { continue }
            let shown = displayName(n, isFolder: isFolder, settings: s)
            let created = itemName(n, isFolder: isFolder, settings: s)
            let resolved = s.replaceVariables ? resolve(created, now: now, parent: parent, user: user) : created
            let title = s.replaceVariables ? resolve(shown, now: now, parent: parent, user: user) : shown
            out.append(TemplateEntry(url: url, isFolder: isFolder, title: title, newName: resolved))
        }
        return out.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
        }
    }

    /// Leading digits followed by ".", " ", ". " or " ." are dropped (all-digit names stay).
    public static func stripNumber(_ name: String) -> String {
        let digits = name.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count < name.count else { return name }
        let rest = name.dropFirst(digits.count)
        // "1. Notes", "01 - Notes", "2_Notes", "3) Notes": the number and its separator go.
        let separators: Set<Character> = [".", " ", "-", "_", ")"]
        guard let f = rest.first, separators.contains(f) else { return name }
        let tail = rest.drop { separators.contains($0) }
        return tail.isEmpty ? name : String(tail)
    }

    public static func displayName(_ name: String, isFolder: Bool, settings s: TemplateSettings) -> String {
        var n = name
        if s.hideLeadingDigits { n = stripNumber(n) }
        if s.hideExtension && !isFolder {
            let base = (n as NSString).deletingPathExtension
            if !base.isEmpty { n = base }
        }
        return n
    }

    /// The name the created item gets: the template's own (minus the number prefix when hidden).
    public static func itemName(_ name: String, isFolder: Bool, settings s: TemplateSettings) -> String {
        s.hideLeadingDigits ? stripNumber(name) : name
    }

    public static let variables: [(token: String, meaning: String)] = [
        ("$YYYY", L("Year (2026)")), ("$MM", L("Month (07)")), ("$DD", L("Day (05)")), ("$hh", L("Hour (21)")), ("$mm", L("Minute (04)")),
        ("$ss", L("Second (08)")), ("$PARENT", L("Name of the folder the item goes in")), ("$USER", L("Your account name")), ("$$", L("A $ sign")),
    ]

    /// Replaces the variables; characters names can't hold become spaces.
    public static func resolve(_ name: String, now: Date, parent: String, user: String, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        func two(_ n: Int?) -> String { String(format: "%02d", n ?? 0) }
        let map: [(String, String)] = [("$YYYY", String(c.year ?? 0)), ("$MM", two(c.month)), ("$DD", two(c.day)), ("$hh", two(c.hour)),
                                       ("$mm", two(c.minute)), ("$ss", two(c.second)), ("$PARENT", parent), ("$USER", user)]
        var out = ""
        var rest = name[...]
        outer: while let i = rest.firstIndex(of: "$") {
            out += rest[..<i]
            let tail = rest[i...]
            if tail.hasPrefix("$$") { out += "$"; rest = tail.dropFirst(2); continue }
            for (k, v) in map where tail.hasPrefix(k) {
                out += v.replacingOccurrences(of: "/", with: " ").replacingOccurrences(of: ":", with: " ")
                rest = tail.dropFirst(k.count)
                continue outer
            }
            out += "$"; rest = tail.dropFirst()
        }
        return out + rest
    }

    /// Copies a template into a folder under a name (" (1)", " (2)" added when taken); the copy is dated now.
    @discardableResult
    public static func create(_ t: TemplateEntry, in folder: URL, name: String? = nil, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        var n = (name ?? t.newName).trimmingCharacters(in: .whitespaces)
        if n.isEmpty { n = t.newName }
        n = n.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if !t.isFolder { n = keepingExtension(n, of: t.url.lastPathComponent) }
        let target = UniqueName.file(n, in: folder, isFolder: t.isFolder)
        do { try fm.copyItem(at: t.url, to: target) }
        catch {
            throw ToolboxFileError(Lf(L("“%@” couldn't be created from the template “%@”: %@"), target.lastPathComponent, t.title, error.localizedDescription))
        }
        try? fm.setAttributes([.modificationDate: now, .creationDate: now], ofItemAtPath: target.path)
        return target
    }

    /// A name typed without an extension keeps the template's (BUG 22: "Run2 note" from "Markdown note.md" becomes
    /// "Run2 note.md"), as Finder and Windows' New menu do. A typed extension (letters and digits, up to 10, no
    /// spaces) is kept as typed.
    public static func keepingExtension(_ name: String, of templateName: String) -> String {
        func ext(_ s: String) -> String? {
            let e = (s as NSString).pathExtension
            guard !e.isEmpty, e.count <= 10, e.allSatisfy({ $0.isLetter || $0.isNumber }), (s as NSString).deletingPathExtension.count > 0 else { return nil }
            return e
        }
        guard ext(name) == nil, let e = ext(templateName) else { return name }
        return name + "." + e
    }

    /// Example templates for a new or empty templates folder.
    public static func installExamples(in folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func write(_ name: String, _ text: String, in dir: URL = folder) throws { try Data(text.utf8).write(to: dir.appendingPathComponent(name)) }
        try write(L("About templates.txt"), L("""
        Everything in this folder appears under “New File Here” when you right-click in a Finder window or on the \
        desktop. Choose one and a copy is made where you clicked, under the name you give.

        Put in any file, a folder (it is copied with everything inside) or an alias. Numbers in front of a name, like \
        “1. Notes.txt”, can set the order when “Hide leading numbers” is on in Settings.
        """))
        try write(L("Text document.txt"), "")
        try write(L("Markdown note.md"), "# " + L("Title") + "\n\n")
        try write(L("Rich text document.rtf"), "{\\rtf1\\ansi\\deff0 {\\fonttbl {\\f0 Helvetica;}}\\f0\\fs24 \\par}")
        let ex = folder.appendingPathComponent(L("Example folder"))
        try fm.createDirectory(at: ex, withIntermediateDirectories: true)
        try write(L("Notes.txt"), "", in: ex)
        try write(L("To do.txt"), "", in: ex)
    }

    /// True when the folder is missing or holds nothing visible.
    public static func isEmpty(_ folder: URL) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return !names.contains { !$0.hasPrefix(".") && $0 != "Icon\r" }
    }
}
