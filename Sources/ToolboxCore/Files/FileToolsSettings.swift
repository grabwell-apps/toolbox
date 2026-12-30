import Foundation

public struct RenameSettings: Codable, Equatable, Sendable {
    public var autoComplete = true
    /// 0–20.
    public var maxRecent = 10
    /// Options and recent strings come back next time (options are saved as they change).
    public var remember = true
    public var lastOptions = RenameOptions()
    public var recentSearch: [String] = []
    public var recentReplace: [String] = []
    public var presets: [RenamePreset] = []
    public init() {}
    public init(from decoder: Decoder) throws {
        let d = RenameSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? def }
        autoComplete = v(.autoComplete, d.autoComplete); maxRecent = v(.maxRecent, d.maxRecent); remember = v(.remember, d.remember)
        lastOptions = v(.lastOptions, d.lastOptions); recentSearch = v(.recentSearch, d.recentSearch)
        recentReplace = v(.recentReplace, d.recentReplace); presets = v(.presets, d.presets)
    }
}

public struct FinderSettings: Codable, Equatable, Sendable {
    public var placements: [String: FinderPlacement] = FinderSettings.defaultPlacements
    public var hideIcons = false
    public static let defaultPlacements: [String: FinderPlacement] = [
        "rename": .submenu, "images": .submenu, "checksums": .submenu, "newfile": .topLevel, "copypath": .optionKey, "searchhere": .submenu,
        "diskmap": .submenu, "dupes": .submenu, "uninstall": .submenu, "whosusing": .submenu,
    ]
    public static let order = ["rename", "images", "newfile", "checksums", "copypath", "searchhere", "diskmap", "dupes", "uninstall", "whosusing"]
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        placements = FinderSettings.defaultPlacements.merging((try? c.decodeIfPresent([String: FinderPlacement].self, forKey: .placements)) ?? [:]) { $1 }
        hideIcons = (try? c.decodeIfPresent(Bool.self, forKey: .hideIcons)) ?? false
    }
    public func placement(_ id: String) -> FinderPlacement { placements[id] ?? .submenu }
}

extension FinderPlacement {
    public var title: String {
        switch self {
        case .topLevel: return L("In the right-click menu")
        case .submenu: return Lf(L("In the %@ submenu"), (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "Grabwell Toolbox")
        case .optionKey: return L("Only while ⌥ is held")
        case .hidden: return L("Hidden")
        }
    }
}

/// File Tools' settings: one JSON value under `settings.tool.filetools`.
public struct FileToolsSettings: Codable, Equatable, Sendable {
    public var rename = RenameSettings()
    public var images = ImageSettings()
    public var templates = TemplateSettings()
    public var checksums = ChecksumSettings()
    public var finder = FinderSettings()
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rename = (try? c.decodeIfPresent(RenameSettings.self, forKey: .rename)) ?? RenameSettings()
        images = (try? c.decodeIfPresent(ImageSettings.self, forKey: .images)) ?? ImageSettings()
        templates = (try? c.decodeIfPresent(TemplateSettings.self, forKey: .templates)) ?? TemplateSettings()
        checksums = (try? c.decodeIfPresent(ChecksumSettings.self, forKey: .checksums)) ?? ChecksumSettings()
        finder = (try? c.decodeIfPresent(FinderSettings.self, forKey: .finder)) ?? FinderSettings()
    }
}

/// Image presets files (export and import).
public enum ImagePresetFile {
    public static let kind = "grabwell-image-presets"
    struct Doc: Codable { var kind: String; var presets: [ImagePreset] }
    public static func encode(_ p: [ImagePreset]) -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(Doc(kind: kind, presets: p))) ?? Data()
    }
    public static func decode(_ d: Data) throws -> [ImagePreset] {
        guard let doc = try? JSONDecoder().decode(Doc.self, from: d), doc.kind == kind else {
            throw ToolboxFileError(L("Some presets could not be read: this isn't an image presets file."))
        }
        return doc.presets
    }
    /// Imported presets go into their folders (same-named folders merge); a name clash in a folder gets " (2)".
    /// Returns the new list and the id of the first imported preset.
    public static func merge(_ incoming: [ImagePreset], into list: [ImagePreset]) -> ([ImagePreset], String?) {
        var out = list
        var first: String?
        for var p in incoming {
            p.id = UUID().uuidString
            p.builtIn = false
            p.name = UniqueName.next(p.name, taken: Set(out.filter { $0.folder == p.folder }.map(\.name)))
            out.append(p)
            if first == nil { first = p.id }
        }
        return (out, first)
    }

    /// Presets to export: one preset, or every preset inside a folder.
    public static func selection(_ list: [ImagePreset], preset: String?, folder: [String]?) -> [ImagePreset] {
        if let preset { return list.filter { $0.id == preset } }
        if let folder { return list.filter { Array($0.folder.prefix(folder.count)) == folder } }
        return list
    }

    /// A new preset goes right after the selected one (end of the list when nothing is selected), named
    /// "New size N", and starts as a picture preset.
    public static func addNew(to list: [ImagePreset], after id: String?) -> ([ImagePreset], ImagePreset) {
        var n = 1
        while list.contains(where: { $0.name == Lf(L("New size %d"), n) }) { n += 1 }
        let folder = list.first { $0.id == id }?.folder ?? []
        let p = ImagePreset(name: Lf(L("New size %d"), n), folder: folder, fit: .fit, width: 1280, height: 720)
        var out = list
        if let id, let i = out.firstIndex(where: { $0.id == id }) { out.insert(p, at: i + 1) } else { out.append(p) }
        return (out, p)
    }
}
