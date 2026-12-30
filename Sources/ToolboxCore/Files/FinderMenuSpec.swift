import Foundation

// Shared word for word with the Finder extension (scripts/build-app.sh compiles this file into it), so it uses
// Foundation only. The app writes the spec (titles already translated) to `<data folder>/Finder/menu.json`; the
// extension reads it each time Finder asks for a menu, decides what fits the selection, and hands the choice back
// to the app through a list file in `Finder/Handoff` and a link.

/// Where a Finder command shows.
public enum FinderPlacement: String, Codable, CaseIterable, Sendable {
    case topLevel, submenu, optionKey, hidden
}

public struct FinderCommandSpec: Codable, Equatable, Sendable {
    /// "rename", "images", "checksums", "newfile", "copypath", "searchhere", "diskmap", "dupes", "uninstall", "whosusing".
    public var id: String
    public var title: String
    public var symbol: String
    public var placement: FinderPlacement
    public init(id: String, title: String, symbol: String, placement: FinderPlacement) {
        self.id = id; self.title = title; self.symbol = symbol; self.placement = placement
    }
}

public struct FinderPresetSpec: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var folder: [String]
    /// Lower-case extensions this preset accepts (empty = every picture).
    public var accepts: [String]
    public init(id: String, title: String, folder: [String], accepts: [String] = []) {
        self.id = id; self.title = title; self.folder = folder; self.accepts = accepts
    }
}

public struct FinderTemplateSpec: Codable, Equatable, Sendable {
    public var index: Int
    public var title: String
    public var isFolder: Bool
    /// Path of the template (the extension asks Finder-side for its icon).
    public var path: String
    public init(index: Int, title: String, isFolder: Bool, path: String) { self.index = index; self.title = title; self.isFolder = isFolder; self.path = path }
}

public struct FinderMenuSpec: Codable, Equatable, Sendable {
    public var version = 1
    public var enabled = true
    public var submenuTitle = ""
    public var hideIcons = false
    public var commands: [FinderCommandSpec] = []
    public var presets: [FinderPresetSpec] = []
    public var templates: [FinderTemplateSpec] = []
    /// Lower-case extensions counted as pictures.
    public var imageExtensions: [String] = []
    /// Fixed titles: "convertTo", "configure", "openTemplates", "noTemplates", "cantWrite", "copyPath", "copyQuoted",
    /// "copyName", "resizeWindow".
    public var strings: [String: String] = [:]
    public init() {}

    public func text(_ k: String) -> String { strings[k] ?? k }

    public static func read(_ data: Data?) -> FinderMenuSpec? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(FinderMenuSpec.self, from: data)
    }
    public func encoded() -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }
}

/// What Finder handed over.
public struct FinderSelection: Equatable, Sendable {
    public enum Kind: Sendable { case items, background }
    public struct Item: Equatable, Sendable {
        public var path: String
        public var isFolder: Bool
        public init(path: String, isFolder: Bool) { self.path = path; self.isFolder = isFolder }
        public var ext: String { (path as NSString).pathExtension.lowercased() }
    }
    public var kind: Kind
    public var items: [Item]
    /// The folder a right-click on the background (or a single selected folder) points at.
    public var target: String?
    public var targetWritable: Bool
    public init(kind: Kind, items: [Item], target: String?, targetWritable: Bool) {
        self.kind = kind; self.items = items; self.target = target; self.targetWritable = targetWritable
    }
}

/// A menu entry the extension turns into an NSMenuItem.
public indirect enum FinderMenuEntry: Equatable, Sendable {
    case item(title: String, symbol: String, action: String, enabled: Bool)
    case submenu(title: String, symbol: String, children: [FinderMenuEntry])
    case separator
}

extension FinderMenuSpec {
    /// The entries for a selection: top-level ones first, then our submenu with the rest. Nothing fits = empty.
    public func entries(for sel: FinderSelection, optionHeld: Bool) -> [FinderMenuEntry] {
        guard enabled else { return [] }
        var top: [FinderMenuEntry] = []
        var inner: [FinderMenuEntry] = []
        for c in commands {
            switch c.placement {
            case .hidden: continue
            case .optionKey where !optionHeld: continue
            default: break
            }
            guard let e = entry(c, sel) else { continue }
            if c.placement == .topLevel { top.append(e) } else { inner.append(e) }
        }
        if !inner.isEmpty { top.append(.submenu(title: submenuTitle, symbol: "wand.and.stars", children: inner)) }
        return top
    }

    func icon(_ s: String) -> String { hideIcons ? "" : s }

    func entry(_ c: FinderCommandSpec, _ sel: FinderSelection) -> FinderMenuEntry? {
        let files = sel.items.filter { !$0.isFolder }
        switch c.id {
        case "rename":
            // Shown when at least one selected item can be renamed (not the disk itself).
            guard sel.kind == .items, sel.items.contains(where: { $0.path != "/" && !($0.path.hasPrefix("/Volumes/") && $0.path.split(separator: "/").count == 2) }) else { return nil }
            return .item(title: c.title, symbol: icon(c.symbol), action: "rename", enabled: true)
        case "images":
            guard sel.kind == .items else { return nil }
            let pictures = files.filter { imageExtensions.contains($0.ext) || $0.ext == "pdf" }
            let folders = sel.items.filter(\.isFolder)
            // Shown when any selected file is a picture (or a folder that may hold some); the window lists the rest.
            guard !pictures.isEmpty || !folders.isEmpty else { return nil }
            var children: [FinderMenuEntry] = [.item(title: text("resizeWindow"), symbol: icon("photo.on.rectangle"), action: "images", enabled: true)]
            if !presets.isEmpty {
                children.append(.separator)
                children += presetEntries(selected: pictures, allPictures: pictures.count == files.count)
            }
            children.append(.separator)
            children.append(.item(title: text("configure"), symbol: icon("gearshape"), action: "images:configure", enabled: true))
            return .submenu(title: c.title, symbol: icon(c.symbol), children: children)
        case "checksums":
            guard sel.kind == .items, !sel.items.isEmpty else { return nil }
            return .item(title: c.title, symbol: icon(c.symbol), action: "checksums", enabled: true)
        case "newfile":
            // On the background, or inside a single selected folder.
            let target: String?
            if sel.kind == .background { target = sel.target }
            else if sel.items.count == 1, sel.items[0].isFolder { target = sel.items[0].path }
            else { target = nil }
            guard target != nil else { return nil }
            var children: [FinderMenuEntry] = []
            if !sel.targetWritable {
                children.append(.item(title: text("cantWrite"), symbol: "", action: "none", enabled: false))
            } else if templates.isEmpty {
                children.append(.item(title: text("noTemplates"), symbol: "", action: "none", enabled: false))
            } else {
                children += templates.map { .item(title: $0.title, symbol: icon($0.isFolder ? "folder" : "doc"), action: "newfile:\($0.index)", enabled: true) }
            }
            children.append(.separator)
            children.append(.item(title: text("openTemplates"), symbol: icon("folder.badge.gearshape"), action: "templates:open", enabled: true))
            return .submenu(title: c.title, symbol: icon(c.symbol), children: children)
        case "copypath":
            guard sel.kind == .items, !sel.items.isEmpty else { return nil }
            return .submenu(title: c.title, symbol: icon(c.symbol), children: [
                .item(title: text("copyPath"), symbol: "", action: "copypath:plain", enabled: true),
                .item(title: text("copyQuoted"), symbol: "", action: "copypath:quoted", enabled: true),
                .item(title: text("copyName"), symbol: "", action: "copypath:name", enabled: true),
            ])
        case "searchhere":
            // File Search limited to the folder: on the background, or with one folder selected.
            if sel.kind == .background || (sel.items.count == 1 && sel.items[0].isFolder) {
                return .item(title: c.title, symbol: icon(c.symbol), action: "searchhere", enabled: true)
            }
            return nil
        case "diskmap":
            // Disk Space map of the folder: on the background, or with folders selected.
            if sel.kind == .background || (!sel.items.isEmpty && sel.items.allSatisfy { $0.isFolder && $0.ext != "app" }) {
                return .item(title: c.title, symbol: icon(c.symbol), action: "diskmap", enabled: true)
            }
            return nil
        case "dupes":
            if sel.kind == .background || (!sel.items.isEmpty && sel.items.allSatisfy { $0.isFolder && $0.ext != "app" }) {
                return .item(title: c.title, symbol: icon(c.symbol), action: "dupes", enabled: true)
            }
            return nil
        case "uninstall":
            if sel.kind == .items, sel.items.count == 1, sel.items[0].ext == "app" {
                return .item(title: c.title, symbol: icon(c.symbol), action: "uninstall", enabled: true)
            }
            return nil
        case "whosusing":
            // What's using the selected files or folders (or the folder shown, on the background).
            if sel.kind == .background || !sel.items.isEmpty {
                return .item(title: c.title, symbol: icon(c.symbol), action: "whosusing", enabled: true)
            }
            return nil
        default:
            return nil
        }
    }

    /// Presets in their folders (nested submenus); a preset is greyed when it doesn't accept every selected picture.
    func presetEntries(selected: [FinderSelection.Item], allPictures: Bool) -> [FinderMenuEntry] {
        func accepts(_ p: FinderPresetSpec) -> Bool {
            p.accepts.isEmpty || selected.allSatisfy { p.accepts.contains($0.ext) }
        }
        func build(_ list: [FinderPresetSpec], depth: Int) -> [FinderMenuEntry] {
            var out: [FinderMenuEntry] = []
            var seenFolders: [String] = []
            for p in list {
                if p.folder.count > depth {
                    let name = p.folder[depth]
                    if seenFolders.contains(name) { continue }
                    seenFolders.append(name)
                    let inside = list.filter { $0.folder.count > depth && $0.folder[depth] == name }
                    out.append(.submenu(title: name, symbol: icon("folder"), children: build(inside, depth: depth + 1)))
                } else {
                    out.append(.item(title: p.title, symbol: "", action: "images:preset:\(p.id)", enabled: accepts(p)))
                }
            }
            return out
        }
        return build(presets, depth: 0)
    }
}

/// The list file the extension writes for the app: line 1 the action, line 2 the target folder (may be empty),
/// then one path per line. Paths with line breaks are written with `\n` escaped.
public struct FinderHandoff: Equatable, Sendable {
    public var action: String
    public var target: String
    public var paths: [String]
    public init(action: String, target: String, paths: [String]) { self.action = action; self.target = target; self.paths = paths }

    static func escape(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n") }
    static func unescape(_ s: String) -> String {
        var out = "", esc = false
        for c in s {
            if esc { out.append(c == "n" ? "\n" : c); esc = false } else if c == "\\" { esc = true } else { out.append(c) }
        }
        return out
    }

    public func encoded() -> Data {
        Data(([action, FinderHandoff.escape(target)] + paths.map(FinderHandoff.escape)).joined(separator: "\n").utf8)
    }

    public static func decode(_ d: Data) -> FinderHandoff? {
        guard let text = String(data: d, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\n")
        guard lines.count >= 2, !lines[0].isEmpty else { return nil }
        return FinderHandoff(action: lines[0], target: unescape(lines[1]), paths: lines.dropFirst(2).filter { !$0.isEmpty }.map(unescape))
    }

    /// A hand-off file name the app accepts (no folders, no dots).
    public static func isValidName(_ n: String) -> Bool {
        !n.isEmpty && n.count <= 64 && n.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }
}
