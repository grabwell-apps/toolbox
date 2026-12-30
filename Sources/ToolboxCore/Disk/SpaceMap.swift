import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Kinds of files for colouring and summaries (decided by extension: reading files would be slow).
public enum FileKind: String, Codable, CaseIterable, Sendable {
    case pictures, videos, audio, documents, archives, code, apps, diskImages, system, other

    public var title: String {
        switch self {
        case .pictures: return L("Pictures")
        case .videos: return L("Videos")
        case .audio: return L("Audio")
        case .documents: return L("Documents")
        case .archives: return L("Archives")
        case .code: return L("Code")
        case .apps: return L("Apps and packages")
        case .diskImages: return L("Disk images")
        case .system: return L("System and data")
        case .other: return L("Other")
        }
    }

    static let table: [String: FileKind] = {
        var t: [String: FileKind] = [:]
        func add(_ k: FileKind, _ exts: String) { for e in exts.split(separator: " ") { t[String(e)] = k } }
        add(.pictures, "jpg jpeg png gif heic heif tif tiff bmp webp raw cr2 cr3 nef arw dng orf rw2 raf psd svg ico icns avif jxl qoi")
        add(.videos, "mov mp4 m4v avi mkv wmv flv webm mpg mpeg 3gp mts m2ts vob prores braw")
        add(.audio, "mp3 m4a aac wav aif aiff aifc flac ogg opus wma m4p alac caf mid midi logicx band")
        add(.documents, "pdf doc docx xls xlsx ppt pptx pages numbers key txt rtf rtfd md csv tsv epub odt ods odp tex html htm xml json yaml yml")
        add(.archives, "zip rar 7z tar gz tgz bz2 xz zst lz4 cab sit sitx cpio")
        add(.code, "swift c h m mm cpp hpp cc js ts tsx jsx py rb go rs java kt cs php sh zsh pl lua sql o a dylib class jar pyc")
        add(.apps, "app framework bundle plugin kext appex xpc prefpane saver pkg mpkg ipa apk exe msi")
        add(.diskImages, "dmg iso img sparseimage sparsebundle vmdk vdi qcow2 vhd vhdx hdd")
        add(.system, "db sqlite sqlite3 log plist cache tmp swap vm dat bin idx lock store realm")
        return t
    }()

    public static func of(ext: String) -> FileKind { table[ext.lowercased()] ?? .other }

    public static func of(name: String) -> FileKind {
        let e = (name as NSString).pathExtension.lowercased()
        return e.isEmpty ? .other : of(ext: e)
    }
}

/// How tiles are coloured.
public enum MapColouring: String, Codable, CaseIterable, Sendable {
    case kind, ext, folder, topFolder, level, name, size, modified, nothing
    public var title: String {
        switch self {
        case .kind: return L("File kind")
        case .ext: return L("Extension")
        case .folder: return L("Folder")
        case .topFolder: return L("Top folder")
        case .level: return L("Depth")
        case .name: return L("Name")
        case .size: return L("Size")
        case .modified: return L("Date modified")
        case .nothing: return L("Nothing")
        }
    }
}

/// A colour as red, green, blue (0–1), so the core can draw without AppKit.
public struct RGB: Codable, Equatable, Hashable, Sendable {
    public var r: Double, g: Double, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    public init(hex: UInt32) { r = Double((hex >> 16) & 0xff) / 255; g = Double((hex >> 8) & 0xff) / 255; b = Double(hex & 0xff) / 255 }
    public func scaled(_ k: Double) -> RGB { RGB(min(1, r * k), min(1, g * k), min(1, b * k)) }
    public var grey: RGB { let y = 0.3 * r + 0.59 * g + 0.11 * b; return RGB(y, y, y) }
    public var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    public func mixed(_ o: RGB, _ t: Double) -> RGB { RGB(r + (o.r - r) * t, g + (o.g - g) * t, b + (o.b - b) * t) }
}

/// Fifteen palettes, one of them safe for colour blindness.
public enum MapPalette: String, Codable, CaseIterable, Sendable {
    case standard, colourBlind, pastel, ocean, forest, sunset, earth, neon, mono, rainbow, autumn, berry, sky, candy, classic

    public var title: String {
        switch self {
        case .standard: return L("Standard")
        case .colourBlind: return L("Colour-blind safe")
        case .pastel: return L("Pastel")
        case .ocean: return L("Ocean")
        case .forest: return L("Forest")
        case .sunset: return L("Sunset")
        case .earth: return L("Earth")
        case .neon: return L("Neon")
        case .mono: return L("Greys")
        case .rainbow: return L("Rainbow")
        case .autumn: return L("Autumn")
        case .berry: return L("Berry")
        case .sky: return L("Sky")
        case .candy: return L("Candy")
        case .classic: return L("Classic")
        }
    }

    public var colours: [RGB] {
        let hex: [UInt32]
        switch self {
        case .standard: hex = [0x4E79A7, 0xF28E2B, 0xE15759, 0x76B7B2, 0x59A14F, 0xEDC948, 0xB07AA1, 0xFF9DA7, 0x9C755F, 0xBAB0AC]
        case .colourBlind: hex = [0x0072B2, 0xE69F00, 0x009E73, 0xCC79A7, 0x56B4E9, 0xD55E00, 0xF0E442, 0x999999]
        case .pastel: hex = [0xA1C9F4, 0xFFB482, 0x8DE5A1, 0xFF9F9B, 0xD0BBFF, 0xDEBB9B, 0xFAB0E4, 0xCFCFCF, 0xFFFEA3, 0xB9F2F0]
        case .ocean: hex = [0x03045E, 0x023E8A, 0x0077B6, 0x0096C7, 0x00B4D8, 0x48CAE4, 0x90E0EF, 0xADE8F4]
        case .forest: hex = [0x2D6A4F, 0x40916C, 0x52B788, 0x74C69D, 0x95D5B2, 0x1B4332, 0x081C15, 0xB7E4C7]
        case .sunset: hex = [0xF94144, 0xF3722C, 0xF8961E, 0xF9844A, 0xF9C74F, 0x90BE6D, 0x43AA8B, 0x577590]
        case .earth: hex = [0x8D6E63, 0xA1887F, 0x6D4C41, 0xBCAAA4, 0x795548, 0x5D4037, 0xD7CCC8, 0x4E342E]
        case .neon: hex = [0xFF00FF, 0x00FFFF, 0x39FF14, 0xFFFF00, 0xFF3131, 0x1F51FF, 0xFF5F1F, 0xBC13FE]
        case .mono: hex = [0x3A3A3A, 0x555555, 0x707070, 0x8B8B8B, 0xA6A6A6, 0xC1C1C1, 0x4A4A4A, 0x666666]
        case .rainbow: hex = [0xE6194B, 0xF58231, 0xFFE119, 0x3CB44B, 0x42D4F4, 0x4363D8, 0x911EB4, 0xF032E6]
        case .autumn: hex = [0x9C2706, 0xC8553D, 0xE09F3E, 0xF2CC8F, 0x81B29A, 0x3D405B, 0xB5651D, 0x6B4226]
        case .berry: hex = [0x6A0572, 0xAB83A1, 0x8E4162, 0xC4A69F, 0x5F0F40, 0x9A031E, 0xFB8B24, 0xE36414]
        case .sky: hex = [0x8ECAE6, 0x219EBC, 0x023047, 0xFFB703, 0xFB8500, 0x6CB4EE, 0x4A90D9, 0x1D3557]
        case .candy: hex = [0xFF6F91, 0xFF9671, 0xFFC75F, 0xF9F871, 0xD65DB1, 0x845EC2, 0x2C73D2, 0x0081CF]
        case .classic: hex = [0xFF0000, 0x00C000, 0x0000FF, 0xFFFF00, 0xFF00FF, 0x00FFFF, 0xFF8000, 0x8000FF]
        }
        return hex.map { RGB(hex: $0) }
    }
}

/// One rectangle of a treemap.
public struct MapTile: Equatable, Sendable {
    public var node: Int32
    public var rect: CGRect
    public var depth: Int
    public var isFolder: Bool
    /// A folder drawn as a frame around its contents (nested style) rather than a leaf.
    public var isFrame: Bool
    public init(node: Int32, rect: CGRect, depth: Int, isFolder: Bool, isFrame: Bool) {
        self.node = node; self.rect = rect; self.depth = depth; self.isFolder = isFolder; self.isFrame = isFrame
    }
}

/// One slice of a sunburst ring.
public struct MapArc: Equatable, Sendable {
    /// -1 = the "smaller objects" slice of `parent`.
    public var node: Int32
    public var parent: Int32
    public var ring: Int
    public var start: Double
    public var end: Double
    public var isFolder: Bool
    public var groupedCount: Int
    public init(node: Int32, parent: Int32, ring: Int, start: Double, end: Double, isFolder: Bool, groupedCount: Int = 0) {
        self.node = node; self.parent = parent; self.ring = ring; self.start = start; self.end = end; self.isFolder = isFolder; self.groupedCount = groupedCount
    }
}

/// Map display choices.
public struct MapOptions: Codable, Equatable, Sendable {
    public enum Style: String, Codable, CaseIterable, Sendable { case treemap, sunburst, bubbles
        public var title: String { switch self { case .treemap: return L("Treemap"); case .sunburst: return L("Sunburst"); case .bubbles: return L("Bubbles") } }
    }
    public var style: Style = .treemap
    public var measure: SizeMeasure = .allocated
    public var colouring: MapColouring = .kind
    public var palette: MapPalette = .standard
    /// Folders drawn as frames around their contents (off = only files as tiles).
    public var nested = true
    public var cushion = true
    public var showNames = true
    public var showFreeSpace = false
    /// Tiles smaller than this many square points are not drawn on their own (level of detail; 0 = draw all).
    public var minTileArea: Double = 12
    /// Hide everything below this depth under the shown folder (0 = no limit).
    public var maxDepth = 0
    public var greyscale = false
    /// Masked items keep their space but are drawn blank.
    public var showMasked = true
    public var animatedZoom = true
    /// The free-space tile shows purgeable space as its own part.
    public var splitPurgeable = true
    public var sunburstRings = 6
    public init() {}
}

/// Squarified treemap layout (our own implementation of the well-known method: rows whose rectangles stay as square
/// as possible), and sunburst rings.
public enum MapLayout {
    /// Tiles for the folder `root` drawn into `bounds`. `masked` items keep their space but get no tile of their own.
    public static func treemap(_ tree: SpaceTree, root: Int32, bounds: CGRect, options o: MapOptions,
                               freeSpace: Int64 = 0, masked: ((Int32) -> Bool)? = nil) -> (tiles: [MapTile], free: CGRect?) {
        var tiles: [MapTile] = []
        guard tree.count > 0, bounds.width >= 1, bounds.height >= 1 else { return ([], nil) }
        var area = bounds
        var freeRect: CGRect?
        let rootValue = Double(max(0, tree.value(root, o.measure)))
        if o.showFreeSpace, freeSpace > 0, o.measure != .count, rootValue + Double(freeSpace) > 0 {
            let share = Double(freeSpace) / (rootValue + Double(freeSpace))
            if area.width >= area.height {
                let w = area.width * share
                freeRect = CGRect(x: area.maxX - w, y: area.minY, width: w, height: area.height)
                area.size.width -= w
            } else {
                let h = area.height * share
                freeRect = CGRect(x: area.minX, y: area.maxY - h, width: area.width, height: h)
                area.size.height -= h
            }
        }
        layout(tree, node: root, rect: area, depth: 0, options: o, masked: masked, into: &tiles)
        return (tiles, freeRect)
    }

    static func layout(_ tree: SpaceTree, node: Int32, rect: CGRect, depth: Int, options o: MapOptions, masked: ((Int32) -> Bool)?, into tiles: inout [MapTile]) {
        let isFolder = tree.isFolder(node)
        let kids = isFolder ? tree.sortedChildren(node, by: o.measure).filter { tree.value($0, o.measure) > 0 } : []
        let tooDeep = o.maxDepth > 0 && depth >= o.maxDepth
        if !isFolder || kids.isEmpty || tooDeep || rect.width * rect.height < max(4, o.minTileArea) * 2 {
            if masked?(node) == true && !isFolder { return }
            tiles.append(MapTile(node: node, rect: rect, depth: depth, isFolder: isFolder, isFrame: false))
            return
        }
        var inner = rect
        if o.nested && depth > 0 {
            tiles.append(MapTile(node: node, rect: rect, depth: depth, isFolder: true, isFrame: true))
            let pad: CGFloat = rect.width > 24 && rect.height > 24 ? 2 : 0
            inner = rect.insetBy(dx: pad, dy: pad)
            if o.showNames && rect.height > 60 && rect.width > 60 { inner.origin.y += 12; inner.size.height -= 12 }
        }
        let total = Double(tree.value(node, o.measure))
        guard total > 0, inner.width > 0, inner.height > 0 else { return }
        let scale = Double(inner.width * inner.height) / total
        // Areas; the tail too small to see is left as the folder's own colour (level of detail).
        var items: [(Int32, Double)] = []
        for k in kids {
            let a = Double(tree.value(k, o.measure)) * scale
            if o.minTileArea > 0 && a < o.minTileArea { break }
            items.append((k, a))
        }
        if items.isEmpty {
            tiles.append(MapTile(node: node, rect: rect, depth: depth, isFolder: true, isFrame: false))
            return
        }
        for (k, r) in squarify(items.map(\.1), in: inner).enumerated() {
            layout(tree, node: items[k].0, rect: r, depth: depth + 1, options: o, masked: masked, into: &tiles)
        }
    }

    /// Rectangles for the given areas (largest first), filling `rect` row by row.
    public static func squarify(_ areas: [Double], in rect: CGRect) -> [CGRect] {
        var out: [CGRect] = []
        var r = rect
        var i = 0
        let total = areas.reduce(0, +)
        // Scale to the rectangle (the tail left out keeps its share empty).
        let fill = Double(rect.width * rect.height)
        let k = total > fill ? fill / total : 1
        let a = areas.map { $0 * k }
        while i < a.count {
            let short = Double(min(r.width, r.height))
            guard short > 0 else { break }
            var row: [Double] = [a[i]]
            var j = i + 1
            while j < a.count {
                let next = row + [a[j]]
                if worst(next, short) <= worst(row, short) { row = next; j += 1 } else { break }
            }
            let rowArea = row.reduce(0, +)
            let thick = rowArea / short
            var pos: Double = 0
            if r.width >= r.height {
                // Column on the left.
                for v in row {
                    let h = v / thick
                    out.append(CGRect(x: r.minX, y: r.minY + pos, width: thick, height: h))
                    pos += h
                }
                r = CGRect(x: r.minX + thick, y: r.minY, width: max(0, r.width - thick), height: r.height)
            } else {
                for v in row {
                    let w = v / thick
                    out.append(CGRect(x: r.minX + pos, y: r.minY, width: w, height: thick))
                    pos += w
                }
                r = CGRect(x: r.minX, y: r.minY + thick, width: r.width, height: max(0, r.height - thick))
            }
            i = j
        }
        return out
    }

    static func worst(_ row: [Double], _ w: Double) -> Double {
        let s = row.reduce(0, +)
        guard s > 0, let mx = row.max(), let mn = row.min(), mn > 0 else { return .infinity }
        return max(w * w * mx / (s * s), s * s / (w * w * mn))
    }

    /// Rings of a sunburst for `root` (angles in radians from 12 o'clock, clockwise). Slices thinner than
    /// `minAngle` are grouped per folder as "smaller objects".
    public static func sunburst(_ tree: SpaceTree, root: Int32, rings: Int, measure: SizeMeasure, minAngle: Double = 0.012) -> [MapArc] {
        var out: [MapArc] = []
        func go(_ n: Int32, ring: Int, start: Double, end: Double) {
            guard ring <= rings, tree.isFolder(n) else { return }
            let total = Double(tree.value(n, measure))
            guard total > 0 else { return }
            var a = start
            var groupedSpan = 0.0, grouped = 0
            for c in tree.sortedChildren(n, by: measure) {
                let v = Double(tree.value(c, measure))
                guard v > 0 else { continue }
                let span = (end - start) * v / total
                if span < minAngle { groupedSpan += span; grouped += 1; continue }
                out.append(MapArc(node: c, parent: n, ring: ring, start: a, end: a + span, isFolder: tree.isFolder(c)))
                go(c, ring: ring + 1, start: a, end: a + span)
                a += span
            }
            if grouped > 0 { out.append(MapArc(node: -1, parent: n, ring: ring, start: a, end: a + groupedSpan, isFolder: false, groupedCount: grouped)) }
        }
        go(root, ring: 1, start: 0, end: 2 * .pi)
        return out
    }

    /// The arc under a point (`centre`, ring thickness), or nil; ring 0 = the centre circle.
    public static func arc(at p: CGPoint, centre: CGPoint, ringWidth: Double, arcs: [MapArc]) -> (ring: Int, arc: MapArc?) {
        let dx = Double(p.x - centre.x), dy = Double(p.y - centre.y)
        let r = (dx * dx + dy * dy).squareRoot()
        let ring = Int(r / ringWidth)
        if ring == 0 { return (0, nil) }
        var angle = atan2(dx, -dy)   // 0 at 12 o'clock, clockwise (y grows downwards)
        if angle < 0 { angle += 2 * .pi }
        return (ring, arcs.first { $0.ring == ring && angle >= $0.start && angle < $0.end })
    }

    /// The deepest tile under a point.
    public static func tile(at p: CGPoint, in tiles: [MapTile]) -> MapTile? {
        tiles.last { $0.rect.contains(p) && !$0.isFrame } ?? tiles.last { $0.rect.contains(p) }
    }
}

/// Colours for tiles and slices.
public struct MapColours {
    public let tree: SpaceTree
    public let options: MapOptions
    public let root: Int32
    let palette: [RGB]
    let newestDate: Int32
    let oldestDate: Int32
    let rootDepth: Int

    public init(tree: SpaceTree, root: Int32, options: MapOptions) {
        self.tree = tree; self.root = root; self.options = options
        palette = options.palette.colours
        rootDepth = tree.count > 0 ? tree.depth(root) : 0
        if options.colouring == .modified, tree.count > 0 {
            var lo = Int32.max, hi = Int32.min
            tree.walk(root) { n in if !tree.isFolder(n), tree.modified[Int(n)] != 0 { lo = min(lo, tree.modified[Int(n)]); hi = max(hi, tree.modified[Int(n)]) }; return true }
            oldestDate = lo == .max ? 0 : lo; newestDate = hi == .min ? 0 : hi
        } else { oldestDate = 0; newestDate = 0 }
    }

    static func hash(_ s: String) -> Int {
        var h: UInt32 = 2166136261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Int(h & 0x7fff_ffff)
    }

    public func colour(_ n: Int32) -> RGB {
        let c = rawColour(n)
        return options.greyscale ? c.grey : c
    }

    func rawColour(_ n: Int32) -> RGB {
        let grey = RGB(0.62, 0.62, 0.64)
        let f = tree.flags(n)
        if f.contains(.unreadable) { return RGB(0.55, 0.35, 0.35) }
        if f.contains(.cloud) { return RGB(0.70, 0.80, 0.92) }
        switch options.colouring {
        case .nothing: return grey
        case .kind:
            if tree.isFolder(n) && !f.contains(.package) { return grey.scaled(1.1) }
            let k = f.contains(.package) ? FileKind.apps : FileKind.of(ext: tree.ext(n))
            return palette[(FileKind.allCases.firstIndex(of: k) ?? 0) % palette.count]
        case .ext:
            let e = tree.ext(n)
            return e.isEmpty ? grey : palette[MapColours.hash(e) % palette.count]
        case .name: return palette[MapColours.hash(tree.name(n)) % palette.count]
        case .folder:
            let p = tree.parent[Int(n)]
            return palette[MapColours.hash(p >= 0 ? tree.name(p) : "") % palette.count]
        case .topFolder:
            var t = n
            while tree.parent[Int(t)] >= 0 && tree.parent[Int(t)] != root { t = tree.parent[Int(t)] }
            return palette[Int(t) % palette.count]
        case .level:
            return palette[max(0, tree.depth(n) - rootDepth) % palette.count]
        case .size:
            let total = Double(max(1, tree.value(root, options.measure)))
            let share = Double(tree.value(n, options.measure)) / total
            let t = min(1, max(0, (log10(max(share, 1e-6)) + 6) / 6))
            return palette[0].mixed(palette[min(2, palette.count - 1)], t)
        case .modified:
            guard newestDate > oldestDate, tree.modified[Int(n)] != 0 else { return grey }
            let t = Double(tree.modified[Int(n)] - oldestDate) / Double(newestDate - oldestDate)
            return RGB(0.35, 0.40, 0.70).mixed(RGB(0.95, 0.55, 0.20), t)   // older blue → more recent orange
        }
    }

    /// Legend entries for colourings whose colours mean something.
    public func legend() -> [(String, RGB)] {
        switch options.colouring {
        case .kind: return FileKind.allCases.enumerated().map { ($0.element.title, palette[$0.offset % palette.count]) }
        case .modified: return [(L("Older"), RGB(0.35, 0.40, 0.70)), (L("More recent"), RGB(0.95, 0.55, 0.20))]
        case .size: return [(L("Small share"), palette[0]), (L("Large share"), palette[min(2, palette.count - 1)])]
        default: return []
        }
    }
}

/// Draws a treemap or sunburst with CoreGraphics (used by the window and for picture export).
public enum MapRenderer {
    public struct Marks {
        public var selected: Int32?
        /// Folders around the hovered item (outlined).
        public var outlined: [Int32] = []
        public var highlighted: Set<Int32> = []
        public var pulse: Double = 1
        /// The purgeable part of the free-space tile.
        public var purgeable: CGRect?
        public init() {}
    }

    /// Draws with the origin at the top left (the caller flips the context when needed).
    public static func draw(_ tree: SpaceTree, root: Int32, in ctx: CGContext, size: CGSize, options: MapOptions, tiles: [MapTile],
                            free: CGRect?, arcs: [MapArc], marks: Marks = Marks(), masked: ((Int32) -> Bool)? = nil, bubbles: [MapBubble] = []) {
        let colours = MapColours(tree: tree, root: root, options: options)
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0.15, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        if options.style == .bubbles {
            drawBubbles(tree, ctx: ctx, bubbles: bubbles, colours: colours, options: options, marks: marks)
            ctx.restoreGState()
            return
        }
        if options.style == .sunburst {
            drawSunburst(tree, root: root, ctx: ctx, size: size, arcs: arcs, colours: colours, options: options, marks: marks)
            ctx.restoreGState()
            return
        }
        for t in tiles {
            let c = colours.colour(t.node)
            if t.isFrame {
                ctx.setFillColor(c.scaled(0.55).cg)
                ctx.fill(t.rect)
                if options.showNames && t.rect.height > 60 && t.rect.width > 60 {
                    text(tree.name(t.node), in: CGRect(x: t.rect.minX + 4, y: t.rect.minY + 1, width: t.rect.width - 8, height: 12), ctx: ctx, size: 9, colour: RGB(1, 1, 1))
                }
                continue
            }
            if masked?(t.node) == true && !options.showMasked { continue }
            let r = t.rect
            if options.cushion && r.width > 3 && r.height > 3 {
                let space = CGColorSpace(name: CGColorSpace.sRGB)!
                if let g = CGGradient(colorsSpace: space, colors: [c.scaled(1.25).cg, c.cg, c.scaled(0.6).cg] as CFArray, locations: [0, 0.45, 1]) {
                    ctx.saveGState()
                    ctx.clip(to: r)
                    ctx.drawRadialGradient(g, startCenter: CGPoint(x: r.minX + r.width * 0.35, y: r.minY + r.height * 0.3), startRadius: 0,
                                           endCenter: CGPoint(x: r.midX, y: r.midY), endRadius: max(r.width, r.height) * 0.75, options: [.drawsAfterEndLocation])
                    ctx.restoreGState()
                } else { ctx.setFillColor(c.cg); ctx.fill(r) }
            } else {
                ctx.setFillColor(c.cg)
                ctx.fill(r)
            }
            if r.width > 2 && r.height > 2 {
                ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.35))
                ctx.setLineWidth(0.5)
                ctx.stroke(r)
            }
            if options.showNames && r.width > 50 && r.height > 16 {
                text(tree.name(t.node), in: r.insetBy(dx: 3, dy: 2), ctx: ctx, size: 10, colour: RGB(0.05, 0.05, 0.05))
            }
        }
        if let free {
            ctx.setFillColor(CGColor(gray: 0.85, alpha: 1))
            ctx.fill(free)
            if free.width > 60 && free.height > 20 { text(L("Free space"), in: free.insetBy(dx: 6, dy: 4), ctx: ctx, size: 11, colour: RGB(0.2, 0.2, 0.2)) }
        }
        if let p = marks.purgeable, p.width >= 1, p.height >= 1 {
            ctx.setFillColor(CGColor(gray: 0.93, alpha: 1))
            ctx.fill(p)
            ctx.saveGState()
            ctx.clip(to: p)
            ctx.setStrokeColor(CGColor(gray: 0.72, alpha: 1)); ctx.setLineWidth(1)
            var x = p.minX - p.height
            while x < p.maxX { ctx.move(to: CGPoint(x: x, y: p.maxY)); ctx.addLine(to: CGPoint(x: x + p.height, y: p.minY)); x += 8 }
            ctx.strokePath()
            ctx.restoreGState()
            if p.width > 60 && p.height > 20 { text(L("Purgeable"), in: p.insetBy(dx: 6, dy: 4), ctx: ctx, size: 11, colour: RGB(0.25, 0.25, 0.25)) }
        }
        // Marks: search matches, folders around the pointer, the locked selection.
        let tileOf = Dictionary(tiles.map { ($0.node, $0.rect) }, uniquingKeysWith: { a, _ in a })
        for h in marks.highlighted { if let r = tileOf[h] { ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.9, blue: 0.1, alpha: marks.pulse)); ctx.setLineWidth(2); ctx.stroke(r.insetBy(dx: 1, dy: 1)) } }
        for o in marks.outlined { if let r = tileOf[o] { ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.7)); ctx.setLineWidth(1.5); ctx.stroke(r) } }
        if let s = marks.selected, let r = tileOf[s] ?? rectOfFolder(s, tree: tree, tiles: tiles) {
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: marks.pulse)); ctx.setLineWidth(3); ctx.stroke(r.insetBy(dx: 1.5, dy: 1.5))
        }
        ctx.restoreGState()
    }

    /// Bounding box of a folder drawn as leaves only.
    static func rectOfFolder(_ n: Int32, tree: SpaceTree, tiles: [MapTile]) -> CGRect? {
        var r: CGRect?
        for t in tiles where t.node == n || tree.isAncestor(n, of: t.node) { r = r.map { $0.union(t.rect) } ?? t.rect }
        return r
    }

    static func drawSunburst(_ tree: SpaceTree, root: Int32, ctx: CGContext, size: CGSize, arcs: [MapArc], colours: MapColours, options: MapOptions, marks: Marks) {
        let centre = CGPoint(x: size.width / 2, y: size.height / 2)
        let rw = ringWidth(size: size, rings: options.sunburstRings)
        ctx.setFillColor(CGColor(gray: 0.35, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: centre.x - rw, y: centre.y - rw, width: rw * 2, height: rw * 2))
        for a in arcs {
            let inner = rw * Double(a.ring), outer = inner + rw
            let path = CGMutablePath()
            let s = a.start - .pi / 2, e = a.end - .pi / 2
            path.addArc(center: centre, radius: outer, startAngle: s, endAngle: e, clockwise: false)
            path.addArc(center: centre, radius: inner, startAngle: e, endAngle: s, clockwise: true)
            path.closeSubpath()
            var c: RGB
            if a.node < 0 { c = RGB(0.45, 0.45, 0.47) } else if a.isFolder { c = colours.colour(a.node) } else { c = RGB(0.7, 0.7, 0.72) }
            if options.greyscale { c = c.grey }
            if let s = marks.selected, a.node == s { c = c.scaled(1.3) }
            ctx.addPath(path)
            ctx.setFillColor(c.cg)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(gray: 0.1, alpha: 1))
            ctx.setLineWidth(0.6)
            ctx.strokePath()
        }
        let label = tree.count > 0 ? tree.name(root) : ""
        let name = (label as NSString).lastPathComponent
        // Centred, on two lines when one is too narrow (run 2: "GrabwellToolb…" for a name that fits on two).
        let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
        let oneLine = Double(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: name, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])), nil, nil, nil))
        let lines = oneLine <= rw * 2 - 8 ? [name] : centreLines(name)
        for (k, line) in lines.enumerated() {
            let dy = lines.count == 1 ? 0.0 : (k == 0 ? -6.0 : 6.0)
            let chord = 2 * (max(0, rw * rw - (abs(dy) + 7) * (abs(dy) + 7))).squareRoot() - 8
            let w = Double(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])), nil, nil, nil))
            let shown = min(w, chord)
            text(line, in: CGRect(x: centre.x - shown / 2, y: centre.y + dy - 7, width: max(shown, 9), height: 14), ctx: ctx, size: 10, colour: RGB(1, 1, 1))
        }
    }

    /// A name split into two lines: at the space nearest the middle, else where a capital letter or a digit starts a
    /// word ("Grabwell" / "ToolboxTest"), else in the middle.
    public static func centreLines(_ name: String) -> [String] {
        let chars = Array(name)
        guard chars.count > 3 else { return [name] }
        let mid = chars.count / 2
        var best: Int?
        for i in 1..<chars.count {
            let breakHere = chars[i] == " " || chars[i] == "-" || chars[i] == "_" || (chars[i].isUppercase && chars[i - 1].isLowercase)
                || (chars[i].isNumber && !chars[i - 1].isNumber)
            if breakHere, best == nil || abs(i - mid) < abs(best! - mid) { best = i }
        }
        let cut = best ?? mid
        let a = String(chars[..<cut]).trimmingCharacters(in: .whitespaces)
        let b = String(chars[cut...]).trimmingCharacters(in: .whitespaces)
        return [a, b].filter { !$0.isEmpty }
    }

    public static func ringWidth(size: CGSize, rings: Int) -> Double {
        Double(min(size.width, size.height)) / 2 / Double(max(1, rings) + 1)
    }

    /// Draws a name clipped to a rectangle (top-left origin context).
    static func text(_ s: String, in r: CGRect, ctx: CGContext, size: CGFloat, colour: RGB) {
        guard r.width > 8, r.height > 8 else { return }
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                     NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour.cg]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
        let fitted = CTLineCreateTruncatedLine(line, Double(r.width), .end, token) ?? line
        ctx.saveGState()
        ctx.clip(to: r)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: r.minX, y: r.minY + size)
        CTLineDraw(fitted, ctx)
        ctx.restoreGState()
    }

    /// The whole map as a picture (PNG or TIFF data) of the given size.
    public static func image(_ tree: SpaceTree, root: Int32, width: Int, height: Int, options: MapOptions, freeSpace: Int64 = 0, tiff: Bool = false,
                             masked: ((Int32) -> Bool)? = nil) -> Data? {
        let w = max(16, min(width, 7680)), h = max(16, min(height, 4320))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        let size = CGSize(width: w, height: h)
        drawWhole(tree, root: root, in: ctx, size: size, options: options, freeSpace: freeSpace, masked: masked)
        guard let img = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, (tiff ? UTType.tiff : UTType.png).identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Lays out and draws the whole map in one go (pictures and the PDF report).
    public static func drawWhole(_ tree: SpaceTree, root: Int32, in ctx: CGContext, size: CGSize, options: MapOptions, freeSpace: Int64 = 0, masked: ((Int32) -> Bool)? = nil) {
        let bounds = CGRect(origin: .zero, size: size)
        let (tiles, free) = options.style == .treemap ? MapLayout.treemap(tree, root: root, bounds: bounds, options: options, freeSpace: freeSpace, masked: masked) : ([], nil)
        let arcs = options.style == .sunburst ? MapLayout.sunburst(tree, root: root, rings: options.sunburstRings, measure: options.measure) : []
        let bubbles = options.style == .bubbles ? MapLayout.bubbles(tree, root: root, bounds: bounds, options: options, masked: masked) : []
        draw(tree, root: root, in: ctx, size: size, options: options, tiles: tiles, free: free, arcs: arcs, masked: masked, bubbles: bubbles)
    }

    /// Picture sizes offered when saving the map.
    public static let presets: [(String, Int, Int)] = [
        ("1280 × 720", 1280, 720), ("1920 × 1080", 1920, 1080), ("2560 × 1440", 2560, 1440), ("3840 × 2160", 3840, 2160), ("7680 × 4320", 7680, 4320),
    ]
}
