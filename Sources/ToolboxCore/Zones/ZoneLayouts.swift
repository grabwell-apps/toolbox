import CoreGraphics
import Foundation

// Window Zones: layouts and the library that keeps them (one JSON file in the app's Layouts folder).
//
// Coordinates: every rectangle in ToolboxCore uses the global "top-left" space the Accessibility API and Quartz
// events use: origin at the top-left corner of the main display, y growing downwards, in points. The app converts
// NSScreen frames (bottom-left origin) with `Displays.flip`.

/// A rectangle in a layout's own unit space (0…1 across the area it is applied to).
public struct UnitRect: Codable, Hashable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
    public var area: Double { w * h }
    public var center: (x: Double, y: Double) { (x + w / 2, y + h / 2) }

    /// The rectangle in an area of the screen.
    public func scaled(to a: CGRect) -> CGRect {
        CGRect(x: a.minX + x * a.width, y: a.minY + y * a.height, width: w * a.width, height: h * a.height)
    }

    /// The unit rectangle of `r` inside area `a`.
    public static func of(_ r: CGRect, in a: CGRect) -> UnitRect {
        guard a.width > 0, a.height > 0 else { return UnitRect(0, 0, 1, 1) }
        return UnitRect((r.minX - a.minX) / a.width, (r.minY - a.minY) / a.height, r.width / a.width, r.height / a.height)
    }

    /// Rounded to 1/10000 so sums of splits stay exact enough to compare.
    public var rounded: UnitRect {
        func r(_ v: Double) -> Double { (v * 10000).rounded() / 10000 }
        return UnitRect(r(x), r(y), r(w), r(h))
    }

    public func intersects(_ o: UnitRect, eps: Double = 1e-6) -> Bool {
        x < o.maxX - eps && o.x < maxX - eps && y < o.maxY - eps && o.y < maxY - eps
    }

    public func union(_ o: UnitRect) -> UnitRect {
        let nx = min(x, o.x), ny = min(y, o.y)
        return UnitRect(nx, ny, max(maxX, o.maxX) - nx, max(maxY, o.maxY) - ny)
    }

    public static let full = UnitRect(0, 0, 1, 1)
}

/// The six built-in layouts. Their shapes follow our own rules (see `ZoneTemplates`).
public enum TemplateKind: String, Codable, CaseIterable, Sendable {
    case blank, focus, columns, rows, grid, priorityGrid

    public var title: String {
        switch self {
        case .blank: return L("No layout")
        case .focus: return L("Focus")
        case .columns: return L("Columns")
        case .rows: return L("Rows")
        case .grid: return L("Grid")
        case .priorityGrid: return L("Priority Grid")
        }
    }
    /// Grid-type layouts tile the area, so space around zones applies to them.
    public var isGridType: Bool { self != .blank && self != .focus }
    public var layoutID: String { "template.\(rawValue)" }
}

public enum LayoutType: String, Codable, CaseIterable, Sendable {
    /// A built-in shape with a zone count.
    case template
    /// A custom layout that tiles the area (split and merge).
    case grid
    /// A custom layout of free, possibly overlapping zones.
    case canvas
}

/// A zone layout: a template with its settings, or a custom grid or canvas layout.
public struct ZoneLayout: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var type: LayoutType
    public var template: TemplateKind?
    /// Custom zones in unit space (empty for templates: they are made from `zoneCount`).
    public var zones: [UnitRect]
    /// Templates: how many zones (1–128).
    public var zoneCount: Int
    /// Space around zones (grid-type layouts): on/off and size in points (−10…1000).
    public var showSpacing: Bool
    public var spacing: Int
    /// How close (points) the pointer must be to a neighbouring zone to span both (0…1000).
    public var highlightDistance: Int
    /// Quick layout switch key 0–9 (custom layouts only).
    public var quickKey: Int?

    public static let defaultSpacing = 16
    public static let defaultHighlightDistance = 20
    public static let spacingRange = -10...1000
    public static let distanceRange = 0...1000
    public static let zoneCountRange = 1...128

    public init(id: String, name: String, type: LayoutType, template: TemplateKind? = nil, zones: [UnitRect] = [],
                zoneCount: Int = 3, showSpacing: Bool = true, spacing: Int = ZoneLayout.defaultSpacing,
                highlightDistance: Int = ZoneLayout.defaultHighlightDistance, quickKey: Int? = nil) {
        self.id = id; self.name = name; self.type = type; self.template = template; self.zones = zones
        self.zoneCount = zoneCount; self.showSpacing = showSpacing; self.spacing = spacing
        self.highlightDistance = highlightDistance; self.quickKey = quickKey
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? L("Layout")
        type = try c.decodeIfPresent(LayoutType.self, forKey: .type) ?? .canvas
        template = try c.decodeIfPresent(TemplateKind.self, forKey: .template)
        zones = try c.decodeIfPresent([UnitRect].self, forKey: .zones) ?? []
        zoneCount = try c.decodeIfPresent(Int.self, forKey: .zoneCount) ?? 3
        showSpacing = try c.decodeIfPresent(Bool.self, forKey: .showSpacing) ?? true
        spacing = try c.decodeIfPresent(Int.self, forKey: .spacing) ?? ZoneLayout.defaultSpacing
        highlightDistance = try c.decodeIfPresent(Int.self, forKey: .highlightDistance) ?? ZoneLayout.defaultHighlightDistance
        quickKey = try c.decodeIfPresent(Int.self, forKey: .quickKey)
    }

    public static func template(_ k: TemplateKind) -> ZoneLayout {
        ZoneLayout(id: k.layoutID, name: k.title, type: .template, template: k, zoneCount: 3)
    }

    public var isCustom: Bool { type != .template }
    public var isBlank: Bool { type == .template && template == .blank }

    /// Grid-type layouts get space around zones; canvas and focus zones are placed as drawn.
    public var usesSpacing: Bool {
        switch type {
        case .grid: return true
        case .canvas: return false
        case .template: return template?.isGridType ?? false
        }
    }

    /// The zones in unit space.
    public var unitZones: [UnitRect] {
        if type == .template { return ZoneTemplates.zones(template ?? .blank, count: zoneCount) }
        return zones
    }

    /// Effective space between zones in points.
    public var effectiveSpacing: Double { usesSpacing && showSpacing ? Double(spacing) : 0 }

    /// The display name of a template follows the language; a custom layout keeps the user's name.
    public var displayName: String { type == .template ? (template?.title ?? name) : name }
}

/// Our own template shapes.
public enum ZoneTemplates {
    public static func zones(_ kind: TemplateKind, count raw: Int) -> [UnitRect] {
        let n = max(1, min(128, raw))
        switch kind {
        case .blank: return []
        case .columns: return (0..<n).map { UnitRect(Double($0) / Double(n), 0, 1 / Double(n), 1) }
        case .rows: return (0..<n).map { UnitRect(0, Double($0) / Double(n), 1, 1 / Double(n)) }
        case .grid: return grid(n)
        case .focus: return focus(n)
        case .priorityGrid: return priority(n)
        }
    }

    /// Rows of equal height; zones spread so rows differ by at most one zone, the fuller rows at the bottom.
    static func grid(_ n: Int) -> [UnitRect] {
        let cols = Int(Double(n).squareRoot().rounded(.up))
        let rows = Int((Double(n) / Double(cols)).rounded(.up))
        let base = n / rows, extra = n % rows
        var out: [UnitRect] = []
        for r in 0..<rows {
            let inRow = base + (r >= rows - extra ? 1 : 0)
            for c in 0..<inRow {
                out.append(UnitRect(Double(c) / Double(inRow), Double(r) / Double(rows), 1 / Double(inRow), 1 / Double(rows)))
            }
        }
        return out
    }

    /// Overlapping zones, each 40 % of the width and height plus a little, cascading from the top left.
    static func focus(_ n: Int) -> [UnitRect] {
        let size = 0.6
        let step = n > 1 ? min(0.05, (1 - size) / Double(n - 1)) : 0
        return (0..<n).map { UnitRect(0.1 + Double($0) * step * 0.5, 0.1 + Double($0) * step * 0.5, size, size) }
            .map { r in UnitRect(min(r.x, 1 - r.w), min(r.y, 1 - r.h), r.w, r.h) }
    }

    /// A wide main zone in the middle with stacks of smaller zones on the sides (up to 11 zones; a grid above).
    static func priority(_ n: Int) -> [UnitRect] {
        switch n {
        case 1: return [.full]
        case 2: return [UnitRect(0, 0, 2.0 / 3, 1), UnitRect(2.0 / 3, 0, 1.0 / 3, 1)]
        case 3...11:
            let side = n - 1
            let left = (side + 1) / 2, right = side / 2
            var out: [UnitRect] = []
            for i in 0..<left { out.append(UnitRect(0, Double(i) / Double(left), 0.25, 1 / Double(left))) }
            out.append(UnitRect(0.25, 0, 0.5, 1))
            for i in 0..<right { out.append(UnitRect(0.75, Double(i) / Double(right), 0.25, 1 / Double(right))) }
            return out
        default: return grid(n)
        }
    }
}

/// Where a new app window goes when its app had a zone before (Open in the last zone).
public struct LastZone: Codable, Hashable, Sendable {
    public var displayKey: String
    public var layoutID: String
    public var indices: [Int]
    public init(displayKey: String, layoutID: String, indices: [Int]) {
        self.displayKey = displayKey; self.layoutID = layoutID; self.indices = indices
    }
}

/// Every layout and which display uses which (saved at once; the file is watched so outside changes apply live).
public struct ZoneLibrary: Codable, Equatable, Sendable {
    public var version = 1
    /// The six templates with the user's settings (zone count, spacing, distance).
    public var templates: [ZoneLayout] = TemplateKind.allCases.map(ZoneLayout.template)
    public var custom: [ZoneLayout] = []
    /// Display key (or `ZoneLibrary.spanKey` while zones span all displays) → layout id.
    public var applied: [String: String] = [:]
    /// Used for a display that has no layout of its own yet.
    public var horizontalDefault: String? = TemplateKind.priorityGrid.layoutID
    public var verticalDefault: String? = TemplateKind.rows.layoutID
    /// App bundle id → where its windows were last zoned.
    public var lastZones: [String: LastZone] = [:]

    public static let spanKey = "all-displays"
    public static let fileName = "zones.json"
    public static let folder = "Layouts"

    public init() {}

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        let stored = try c.decodeIfPresent([ZoneLayout].self, forKey: .templates) ?? []
        // Every template exists once, whatever the file says.
        templates = TemplateKind.allCases.map { k in
            var t = stored.first { $0.template == k } ?? ZoneLayout.template(k)
            t.id = k.layoutID; t.type = .template; t.template = k; t.quickKey = nil
            return t
        }
        custom = (try c.decodeIfPresent([ZoneLayout].self, forKey: .custom) ?? []).filter { $0.type != .template }
        applied = try c.decodeIfPresent([String: String].self, forKey: .applied) ?? [:]
        horizontalDefault = try c.decodeIfPresent(String.self, forKey: .horizontalDefault)
        verticalDefault = try c.decodeIfPresent(String.self, forKey: .verticalDefault)
        lastZones = try c.decodeIfPresent([String: LastZone].self, forKey: .lastZones) ?? [:]
    }

    public static let factory = ZoneLibrary()

    // MARK: Reading and writing

    public func encoded() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }

    public enum ReadError: Error, Equatable, LocalizedError {
        case damaged(String)
        public var errorDescription: String? {
            if case .damaged(let name) = self { return Lf(L("The layouts file “%@” couldn't be read."), name) }
            return nil
        }
    }

    /// Reads a library; a missing file is the factory library, a damaged one an error (the caller offers a reset).
    public static func read(_ data: Data?, name: String = ZoneLibrary.fileName) throws -> ZoneLibrary {
        guard let data, !data.isEmpty else { return ZoneLibrary() }
        do { return try JSONDecoder().decode(ZoneLibrary.self, from: data) } catch { throw ReadError.damaged(name) }
    }

    // MARK: Finding layouts

    public var all: [ZoneLayout] { templates + custom }

    public func layout(_ id: String?) -> ZoneLayout? {
        guard let id else { return nil }
        return all.first { $0.id == id }
    }

    /// By id, name (any case, spaces and dashes ignored) or template kind ("priority-grid").
    public func find(_ text: String) -> ZoneLayout? {
        let norm = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        let t = norm(text)
        if let l = all.first(where: { $0.id == text }) { return l }
        return custom.first { norm($0.name) == t }
            ?? templates.first { norm($0.displayName) == t || norm($0.template?.rawValue ?? "") == t || (t == "none" && $0.isBlank) }
    }

    /// The layout a display uses: its own, else the default for its orientation, else no layout.
    public func layoutID(for display: DisplayInfo, spanning: Bool = false) -> String {
        let key = spanning ? ZoneLibrary.spanKey : display.key
        if let id = applied[key], layout(id) != nil { return id }
        let d = display.isPortrait ? verticalDefault : horizontalDefault
        if let d, layout(d) != nil { return d }
        return TemplateKind.blank.layoutID
    }

    public func layout(for display: DisplayInfo, spanning: Bool = false) -> ZoneLayout {
        layout(layoutID(for: display, spanning: spanning)) ?? ZoneLayout.template(.blank)
    }

    // MARK: Changing

    public mutating func apply(_ layoutID: String, to displayKey: String) {
        applied[displayKey] = layoutID
    }

    /// Gives a display without a layout of its own the default for its orientation (display set changed).
    public mutating func adoptDefaults(for displays: [DisplayInfo]) -> [String] {
        var adopted: [String] = []
        for d in displays where applied[d.key] == nil {
            applied[d.key] = layoutID(for: d)
            adopted.append(d.key)
        }
        return adopted
    }

    public mutating func update(_ l: ZoneLayout) {
        if let i = templates.firstIndex(where: { $0.id == l.id }) {
            var t = l
            t.quickKey = nil
            t.zoneCount = max(ZoneLayout.zoneCountRange.lowerBound, min(ZoneLayout.zoneCountRange.upperBound, t.zoneCount))
            templates[i] = t
        } else if let i = custom.firstIndex(where: { $0.id == l.id }) {
            custom[i] = l
        } else {
            custom.append(l)
        }
    }

    /// "Custom layout N" with the next free number.
    public func nextCustomName() -> String {
        let base = L("Custom layout")
        var n = 1
        let names = Set(custom.map(\.name))
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// "<name> (n)" with the next free number.
    public func copyName(of name: String) -> String {
        let names = Set(all.map(\.name))
        var n = 1
        while names.contains("\(name) (\(n))") { n += 1 }
        return "\(name) (\(n))"
    }

    /// A new custom layout: a grid starts with three columns, a canvas with one zone.
    @discardableResult
    public mutating func create(name: String, type: LayoutType, id: String = UUID().uuidString) -> ZoneLayout {
        let zones: [UnitRect] = type == .grid ? ZoneTemplates.zones(.columns, count: 3) : [CanvasEdit.firstZone]
        let l = ZoneLayout(id: id, name: name, type: type == .template ? .canvas : type, zones: zones)
        custom.append(l)
        return l
    }

    /// Duplicate (custom) or "Create custom layout" (template): a copy with its own name, saved at once.
    @discardableResult
    public mutating func duplicate(_ id: String, newID: String = UUID().uuidString) -> ZoneLayout? {
        guard let src = layout(id), !src.isBlank else { return nil }
        var copy = src
        copy.id = newID
        copy.name = copyName(of: src.displayName)
        copy.quickKey = nil
        if src.type == .template {
            copy.type = src.template == .focus ? .canvas : .grid
            copy.zones = src.unitZones
            copy.template = nil
        }
        custom.append(copy)
        return copy
    }

    /// Deletes a custom layout: displays using it get No layout, defaults and its quick key are cleared.
    public mutating func delete(_ id: String) {
        guard custom.contains(where: { $0.id == id }) else { return }
        custom.removeAll { $0.id == id }
        for (k, v) in applied where v == id { applied[k] = TemplateKind.blank.layoutID }
        if horizontalDefault == id { horizontalDefault = nil }
        if verticalDefault == id { verticalDefault = nil }
        for (k, v) in lastZones where v.layoutID == id { lastZones[k] = nil }
    }

    // MARK: Quick keys (modifiers + 0–9)

    public func layout(forQuickKey key: Int) -> ZoneLayout? { custom.first { $0.quickKey == key } }

    /// Keys a layout may take: its own and the ones nobody has.
    public func freeQuickKeys(for id: String) -> [Int] {
        (0...9).filter { k in custom.first { $0.quickKey == k }.map { $0.id == id } ?? true }
    }

    public enum KeyError: Error, Equatable, LocalizedError {
        case outOfRange, notCustom(String), noLayout(String), noneOnKey(Int)
        public var errorDescription: String? {
            switch self {
            case .outOfRange: return L("A layout shortcut key must be a number from 0 to 9.")
            case .notCustom(let n): return Lf(L("“%@” is a template; only custom layouts can have a shortcut key."), n)
            case .noLayout(let n): return Lf(L("There is no layout called “%@”."), n)
            case .noneOnKey(let k): return Lf(L("No layout uses the key %d."), k)
            }
        }
    }

    /// Gives a custom layout a key (taking it from any other layout), or clears it with nil.
    public mutating func setQuickKey(_ key: Int?, for id: String) throws {
        if let key, !(0...9).contains(key) { throw KeyError.outOfRange }
        guard let i = custom.firstIndex(where: { $0.id == id }) else {
            throw layout(id).map { KeyError.notCustom($0.displayName) } ?? KeyError.noLayout(id)
        }
        if let key { for j in custom.indices where custom[j].quickKey == key { custom[j].quickKey = nil } }
        custom[i].quickKey = key
    }

    public mutating func removeQuickKey(_ key: Int) throws {
        guard (0...9).contains(key) else { throw KeyError.outOfRange }
        guard let i = custom.firstIndex(where: { $0.quickKey == key }) else { throw KeyError.noneOnKey(key) }
        custom[i].quickKey = nil
    }

    /// Layouts the mouse wheel cycles through during a drag: those with quick keys in key order when two or more
    /// have one, else every custom layout. Fewer than two: no cycling.
    public var wheelCycle: [ZoneLayout] {
        let keyed = custom.filter { $0.quickKey != nil }.sorted { $0.quickKey! < $1.quickKey! }
        let list = keyed.count >= 2 ? keyed : custom
        return list.count >= 2 ? list : []
    }

    /// The next (or previous) layout in a cycle, wrapping; the first when the current one isn't in it.
    public static func cycle(_ list: [ZoneLayout], from current: String, forward: Bool) -> ZoneLayout? {
        guard !list.isEmpty else { return nil }
        guard let i = list.firstIndex(where: { $0.id == current }) else { return forward ? list.first : list.last }
        return list[(i + (forward ? 1 : list.count - 1)) % list.count]
    }

    // MARK: Text preview (command line)

    /// A small character drawing of a layout: each zone's number fills its area.
    public static func textPreview(_ l: ZoneLayout, width: Int = 24, height: Int = 6) -> [String] {
        let zones = l.unitZones
        guard !zones.isEmpty else { return [String(repeating: ".", count: width)] + Array(repeating: String(repeating: ".", count: width), count: height - 1) }
        var grid = Array(repeating: Array(repeating: Character("."), count: width), count: height)
        for (i, z) in zones.enumerated() {
            let mark: Character = i < 9 ? Character(String(i + 1)) : Character(UnicodeScalar(UInt8(65 + min(25, i - 9))))
            let x0 = Int((z.x * Double(width)).rounded()), x1 = Int((z.maxX * Double(width)).rounded())
            let y0 = Int((z.y * Double(height)).rounded()), y1 = Int((z.maxY * Double(height)).rounded())
            for y in max(0, y0)..<min(height, max(y0 + 1, y1)) { for x in max(0, x0)..<min(width, max(x0 + 1, x1)) { grid[y][x] = mark } }
        }
        return grid.map { String($0) }
    }
}
