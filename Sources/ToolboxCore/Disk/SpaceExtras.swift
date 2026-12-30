import CoreGraphics
import CoreText
import Darwin
import Foundation

// Disk Space map additions: tree columns, the PDF report, the bubble map, masks and folder sizes taken from File
// Search's index.

// MARK: Columns of the folder tree

/// Extra columns the tree can show (name, bar and size are always there). Mac flags replace Windows attributes.
public enum SpaceColumn: String, Codable, CaseIterable, Sendable {
    case allocated, logical, percent, files, folders, newest, modified, kind, depth, path, average, pathLength, flags
    case created, accessed, owner, permissions, percentOfScan

    public var title: String {
        switch self {
        case .allocated: return L("Space on Disk")
        case .logical: return L("File Size")
        case .percent: return L("% of Folder")
        case .percentOfScan: return L("% of Scan")
        case .files: return L("Files")
        case .folders: return L("Folders")
        case .newest: return L("Newest Inside")
        case .modified: return L("Modified")
        case .kind: return L("Kind")
        case .depth: return L("Depth")
        case .path: return L("Containing Folder")
        case .average: return L("Average File Size")
        case .pathLength: return L("Path Length")
        case .flags: return L("Flags")
        case .created: return L("Created")
        case .accessed: return L("Last Opened")
        case .owner: return L("Owner")
        case .permissions: return L("Permissions")
        }
    }

    /// Width in points the row gives this column.
    public var width: Double {
        switch self {
        case .path: return 180
        case .flags: return 110
        case .newest, .modified, .created, .accessed: return 96
        case .kind: return 80
        case .permissions: return 86
        case .owner: return 70
        case .depth, .pathLength, .percent, .percentOfScan: return 54
        default: return 76
        }
    }

    /// Read from the disk for each shown row (owner, permissions and dates the scan doesn't keep).
    public var needsStat: Bool { [.created, .accessed, .owner, .permissions].contains(self) }
}

public enum SpaceColumns {
    /// The text of one cell. `withTime` adds the time to dates.
    public static func value(_ c: SpaceColumn, tree t: SpaceTree, node n: Int32, measure: SizeMeasure, style: SizeStyle, unit: ByteUnit = .auto,
                             withTime: Bool = false, stat: FileStat? = nil) -> String {
        let i = Int(n)
        func date(_ s: Int32) -> String {
            guard let d = t.date(s) else { return "" }
            return d.formatted(date: .numeric, time: withTime ? .shortened : .omitted)
        }
        switch c {
        case .allocated: return SizeText.format(t.allocated[i], style: style, unit: unit)
        case .logical: return SizeText.format(t.logical[i], style: style, unit: unit)
        case .percent:
            let p = t.parent[i]
            let whole = p >= 0 ? t.value(p, measure) : t.value(n, measure)
            return whole > 0 ? String(format: "%.1f %%", Double(t.value(n, measure)) * 100 / Double(whole)) : ""
        case .percentOfScan:
            let whole = t.value(0, measure)
            return whole > 0 ? String(format: "%.1f %%", Double(t.value(n, measure)) * 100 / Double(whole)) : ""
        case .files: return t.isFolder(n) ? "\(t.files[i])" : ""
        case .folders: return t.isFolder(n) ? "\(t.folders[i])" : ""
        case .newest: return date(t.newest[i])
        case .modified: return date(t.modified[i])
        case .kind:
            if t.isFolder(n) { return t.flags(n).contains(.package) ? L("Package") : L("Folder") }
            return FileKind.of(name: t.name(n)).title
        case .depth: return "\(t.depth(n))"
        case .path: return (t.path(n) as NSString).deletingLastPathComponent
        case .average:
            guard t.isFolder(n), t.files[i] > 0 else { return "" }
            return SizeText.format(t.logical[i] / Int64(t.files[i]), style: style, unit: unit)
        case .pathLength: return "\(t.path(n).count)"
        case .flags: return SpaceExport.flagText(t.flags(n))
        case .created: return stat.map { $0.created.formatted(date: .numeric, time: withTime ? .shortened : .omitted) } ?? ""
        case .accessed: return stat.map { $0.accessed.formatted(date: .numeric, time: withTime ? .shortened : .omitted) } ?? ""
        case .owner: return stat?.owner ?? ""
        case .permissions: return stat?.permissions ?? ""
        }
    }

    /// The default set (nothing extra: name, bar, share and size).
    public static let defaults: [SpaceColumn] = []
}

/// What `lstat` says about one item (never follows a symbolic link).
public struct FileStat: Equatable, Sendable {
    public var created: Date
    public var accessed: Date
    public var owner: String
    public var permissions: String

    public static func read(_ path: String) -> FileStat? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let owner = getpwuid(st.st_uid).flatMap { String(validatingUTF8: $0.pointee.pw_name) } ?? "\(st.st_uid)"
        return FileStat(created: Date(timeIntervalSince1970: Double(st.st_birthtimespec.tv_sec)), accessed: Date(timeIntervalSince1970: Double(st.st_atimespec.tv_sec)),
                        owner: owner, permissions: permissionText(UInt16(st.st_mode)))
    }

    /// "drwxr-xr-x" style.
    public static func permissionText(_ mode: UInt16) -> String {
        let type: Character = (mode & 0o170000) == 0o040000 ? "d" : (mode & 0o170000) == 0o120000 ? "l" : "-"
        var s = String(type)
        let bits: [(UInt16, Character)] = [(0o400, "r"), (0o200, "w"), (0o100, "x"), (0o040, "r"), (0o020, "w"), (0o010, "x"), (0o004, "r"), (0o002, "w"), (0o001, "x")]
        for (b, ch) in bits { s.append(mode & b != 0 ? ch : "-") }
        return s
    }
}

// MARK: PDF report

/// A printable report of the scan: the visible tree rows (expand fully for a full report) with sizes, under a header
/// and, when asked, a picture of the map. Pages are A4 or Letter; AppKit's print panel adds preview and page setup.
public enum SpaceReport {
    public enum Paper: String, Codable, CaseIterable, Sendable { case a4, letter
        public var size: CGSize { self == .a4 ? CGSize(width: 595, height: 842) : CGSize(width: 612, height: 792) }
    }

    public struct Line: Equatable, Sendable {
        public var name: String
        public var depth: Int
        public var size: String
        public var share: String
        public var files: String
        public var isFolder: Bool
        public init(name: String, depth: Int, size: String, share: String, files: String, isFolder: Bool) {
            self.name = name; self.depth = depth; self.size = size; self.share = share; self.files = files; self.isFolder = isFolder
        }
    }

    /// Report lines for the rows shown in the tree.
    public static func lines(_ t: SpaceTree, rows: [SpaceRow], measure: SizeMeasure, style: SizeStyle, unit: ByteUnit = .auto, rootTitle: String) -> [Line] {
        rows.map { r in
            switch r.kind {
            case .item:
                let p = t.parent[Int(r.node)]
                let whole = p >= 0 ? t.value(p, measure) : r.value
                let share = whole > 0 ? String(format: "%.1f %%", Double(r.value) * 100 / Double(whole)) : ""
                let name = t.name(r.node).isEmpty || r.node == 0 ? rootTitle : t.name(r.node)
                return Line(name: name, depth: r.depth, size: SizeText.format(r.value, style: style, unit: unit), share: share,
                            files: t.isFolder(r.node) ? "\(t.files[Int(r.node)])" : "", isFolder: t.isFolder(r.node))
            case .looseFiles, .smallItems:
                let title = r.kind == .looseFiles ? Lf(L("[%d files]"), r.members.count) : Lf(L("[%d smaller items]"), r.members.count)
                return Line(name: title, depth: r.depth, size: SizeText.format(r.value, style: style, unit: unit), share: "", files: "\(r.members.count)", isFolder: false)
            }
        }
    }

    static let margin: CGFloat = 40
    static let lineHeight: CGFloat = 14

    /// Rows per page after the first (the first page also holds the header and the map picture).
    public static func rowsPerPage(_ paper: Paper) -> Int { Int((paper.size.height - margin * 2 - 30) / lineHeight) }

    /// The report as PDF data.
    public static func pdf(title: String, summary: String, lines: [Line], paper: Paper = .a4, map: ((CGContext, CGSize) -> Void)? = nil, date: Date = Date()) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: paper.size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Grabwell Toolbox"] as CFDictionary) else { return Data() }
        let w = paper.size.width, h = paper.size.height
        let colSize = w - margin - 150, colShare = w - margin - 80, colFiles = w - margin
        var page = 0
        var y: CGFloat = 0
        func newPage() {
            if page > 0 { footer(); ctx.restoreGState(); ctx.endPDFPage() }
            page += 1
            ctx.beginPDFPage(nil)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: h)
            ctx.scaleBy(x: 1, y: -1)
            y = margin
            if page == 1 {
                MapRenderer.text(title, in: CGRect(x: margin, y: y, width: w - margin * 2, height: 22), ctx: ctx, size: 16, colour: RGB(0, 0, 0))
                y += 22
                MapRenderer.text(date.formatted(date: .long, time: .shortened), in: CGRect(x: margin, y: y, width: w - margin * 2, height: 14), ctx: ctx, size: 9, colour: RGB(0.35, 0.35, 0.35))
                y += 16
                for s in summary.split(separator: "\n").prefix(6) {
                    MapRenderer.text(String(s), in: CGRect(x: margin, y: y, width: w - margin * 2, height: 14), ctx: ctx, size: 9, colour: RGB(0.2, 0.2, 0.2))
                    y += 13
                }
                y += 6
                if let map {
                    let size = CGSize(width: w - margin * 2, height: min(300, (w - margin * 2) * 0.55))
                    ctx.saveGState()
                    ctx.translateBy(x: margin, y: y)
                    ctx.clip(to: CGRect(origin: .zero, size: size))
                    map(ctx, size)
                    ctx.restoreGState()
                    y += size.height + 12
                }
            }
            // Column heads.
            header(L("Name"), x: margin, right: false)
            header(L("Size"), x: colSize, right: true)
            header(L("Share"), x: colShare, right: true)
            header(L("Files"), x: colFiles, right: true)
            y += lineHeight
            ctx.setStrokeColor(CGColor(gray: 0.6, alpha: 1)); ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: margin, y: y - 2)); ctx.addLine(to: CGPoint(x: w - margin, y: y - 2)); ctx.strokePath()
        }
        func header(_ s: String, x: CGFloat, right: Bool) { cell(s, x: x, right: right, bold: true) }
        func cell(_ s: String, x: CGFloat, right: Bool, bold: Bool = false, indent: CGFloat = 0, width: CGFloat = 70) {
            let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, 9, nil)
            let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                         NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            if right {
                MapRenderer.text(s, in: CGRect(x: x - min(width, lineWidth + 1), y: y, width: min(width, lineWidth + 1) + 1, height: lineHeight), ctx: ctx, size: 9, colour: RGB(0, 0, 0))
            } else {
                let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
                let fitted = CTLineCreateTruncatedLine(line, Double(width - indent), .end, token) ?? line
                ctx.saveGState()
                ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                ctx.textPosition = CGPoint(x: x + indent, y: y + 9)
                CTLineDraw(fitted, ctx)
                ctx.restoreGState()
            }
        }
        func footer() {
            MapRenderer.text(Lf(L("Page %d"), page), in: CGRect(x: w - margin - 60, y: h - margin + 12, width: 60, height: 12), ctx: ctx, size: 8, colour: RGB(0.4, 0.4, 0.4))
        }
        newPage()
        for l in lines {
            if y + lineHeight > h - margin { newPage() }
            cell(l.name, x: margin, right: false, bold: l.isFolder && l.depth == 0, indent: CGFloat(min(l.depth, 12)) * 10, width: colSize - margin - 70)
            cell(l.size, x: colSize, right: true)
            cell(l.share, x: colShare, right: true)
            cell(l.files, x: colFiles, right: true)
            y += lineHeight
        }
        footer()
        ctx.restoreGState()
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    /// Pages in PDF data (for checks).
    public static func pageCount(_ data: Data) -> Int {
        guard let p = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(p) else { return 0 }
        return doc.numberOfPages
    }
}

// MARK: Bubble map

/// One circle of a bubble map (folders contain their items' circles).
public struct MapBubble: Equatable, Sendable {
    /// -1 = several small items of `parent` drawn as one grey bubble.
    public var node: Int32
    public var parent: Int32
    public var centre: CGPoint
    public var radius: Double
    public var depth: Int
    public var isFolder: Bool
    public var groupedCount: Int
    public init(node: Int32, parent: Int32, centre: CGPoint, radius: Double, depth: Int, isFolder: Bool, groupedCount: Int = 0) {
        self.node = node; self.parent = parent; self.centre = centre; self.radius = radius; self.depth = depth; self.isFolder = isFolder; self.groupedCount = groupedCount
    }
    public func contains(_ p: CGPoint) -> Bool { hypot(p.x - centre.x, p.y - centre.y) <= radius }
}

extension MapLayout {
    /// At most this many circles per folder; the rest join one grey "smaller items" bubble.
    public static let bubblesPerFolder = 30

    /// Circles packed without overlapping (our own method: each circle, largest first, goes to the spot touching two
    /// placed circles that lies nearest the middle), areas proportional to size, nested for folders.
    public static func bubbles(_ tree: SpaceTree, root: Int32, bounds: CGRect, options o: MapOptions, masked: ((Int32) -> Bool)? = nil) -> [MapBubble] {
        guard tree.count > 0, bounds.width >= 8, bounds.height >= 8 else { return [] }
        var out: [MapBubble] = []
        let r = Double(min(bounds.width, bounds.height)) / 2 - 2
        let depthLimit = o.maxDepth > 0 ? o.maxDepth : 4
        func go(_ n: Int32, centre: CGPoint, radius: Double, depth: Int) {
            let isFolder = tree.isFolder(n)
            out.append(MapBubble(node: n, parent: depth == 0 ? -1 : tree.parent[Int(n)], centre: centre, radius: radius, depth: depth, isFolder: isFolder))
            guard isFolder, depth < depthLimit, radius > 12 else { return }
            var kids = tree.sortedChildren(n, by: o.measure).filter { tree.value($0, o.measure) > 0 && !(masked?($0) == true && !tree.isFolder($0)) }
            guard !kids.isEmpty else { return }
            var rest: [Int32] = []
            if kids.count > bubblesPerFolder { rest = Array(kids[bubblesPerFolder...]); kids = Array(kids[..<bubblesPerFolder]) }
            var values = kids.map { Double(tree.value($0, o.measure)) }
            if !rest.isEmpty { values.append(rest.reduce(0) { $0 + Double(tree.value($1, o.measure)) }) }
            let placed = pack(values.map { sqrt(max($0, 1)) })
            let inner = radius * (depth == 0 ? 0.98 : 0.92) - (o.showNames && radius > 60 ? 8 : 0)
            let (cx, cy, enclosing) = enclose(placed)
            let k = enclosing > 0 ? inner / enclosing : 0
            for (i, c) in placed.enumerated() {
                let p = CGPoint(x: centre.x + (c.x - cx) * k, y: centre.y + (c.y - cy) * k + (o.showNames && radius > 60 ? 4 : 0))
                let rr = c.r * k
                if rr < 1.5 { continue }
                if i < kids.count { go(kids[i], centre: p, radius: rr, depth: depth + 1) }
                else { out.append(MapBubble(node: -1, parent: n, centre: p, radius: rr, depth: depth + 1, isFolder: false, groupedCount: rest.count)) }
            }
        }
        go(root, centre: CGPoint(x: bounds.midX, y: bounds.midY), radius: r, depth: 0)
        return out
    }

    /// Places circles of the given radii (largest first) side by side without overlap.
    public static func pack(_ radii: [Double]) -> [(x: Double, y: Double, r: Double)] {
        var placed: [(x: Double, y: Double, r: Double)] = []
        func free(_ x: Double, _ y: Double, _ r: Double) -> Bool {
            for p in placed where hypot(p.x - x, p.y - y) < p.r + r - 1e-6 { return false }
            return true
        }
        for r in radii {
            if placed.isEmpty { placed.append((0, 0, r)); continue }
            if placed.count == 1 { placed.append((placed[0].r + r, 0, r)); continue }
            var best: (Double, Double)?
            var bestD = Double.infinity
            for a in 0..<placed.count {
                for b in (a + 1)..<placed.count {
                    for (x, y) in tangent(placed[a], placed[b], r) where free(x, y, r) {
                        let d = hypot(x, y) + r
                        if d < bestD { bestD = d; best = (x, y) }
                    }
                }
            }
            if let best { placed.append((best.0, best.1, r)) }
            else {
                // Nothing fits between two circles (rare): put it outside the rest on the right.
                let maxX = placed.map { $0.x + $0.r }.max() ?? 0
                placed.append((maxX + r, 0, r))
            }
        }
        return placed
    }

    /// The two spots where a circle of radius r touches both a and b.
    static func tangent(_ a: (x: Double, y: Double, r: Double), _ b: (x: Double, y: Double, r: Double), _ r: Double) -> [(Double, Double)] {
        let dx = b.x - a.x, dy = b.y - a.y
        let d = hypot(dx, dy)
        let ra = a.r + r, rb = b.r + r
        guard d > 1e-9, d <= ra + rb, d >= abs(ra - rb) else { return [] }
        let along = (ra * ra - rb * rb + d * d) / (2 * d)
        let h2 = ra * ra - along * along
        guard h2 >= 0 else { return [] }
        let h = sqrt(h2)
        let mx = a.x + dx * along / d, my = a.y + dy * along / d
        return [(mx + h * -dy / d, my + h * dx / d), (mx - h * -dy / d, my - h * dx / d)]
    }

    /// A circle around all placed circles (centre of their bounding box, radius to the farthest edge).
    static func enclose(_ c: [(x: Double, y: Double, r: Double)]) -> (Double, Double, Double) {
        guard !c.isEmpty else { return (0, 0, 0) }
        let minX = c.map { $0.x - $0.r }.min()!, maxX = c.map { $0.x + $0.r }.max()!
        let minY = c.map { $0.y - $0.r }.min()!, maxY = c.map { $0.y + $0.r }.max()!
        let cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
        let r = c.map { hypot($0.x - cx, $0.y - cy) + $0.r }.max()!
        return (cx, cy, r)
    }

    /// The innermost bubble under a point.
    public static func bubble(at p: CGPoint, in bubbles: [MapBubble]) -> MapBubble? { bubbles.last { $0.contains(p) } }
}

extension MapRenderer {
    static func drawBubbles(_ tree: SpaceTree, ctx: CGContext, bubbles: [MapBubble], colours: MapColours, options: MapOptions, marks: Marks) {
        for b in bubbles {
            let rect = CGRect(x: b.centre.x - b.radius, y: b.centre.y - b.radius, width: b.radius * 2, height: b.radius * 2)
            var c: RGB
            if b.node < 0 { c = RGB(0.45, 0.45, 0.47) }
            else if b.depth == 0 { c = RGB(0.22, 0.22, 0.24) }
            else { c = colours.colour(b.node); if b.isFolder { c = c.scaled(0.55) } }
            if options.greyscale { c = c.grey }
            if marks.highlighted.contains(b.node) { c = c.mixed(RGB(1, 0.9, 0.1), 0.5) }
            ctx.setFillColor(c.cg)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.4)); ctx.setLineWidth(0.6)
            ctx.strokeEllipse(in: rect)
            if marks.outlined.contains(b.node) { ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.7)); ctx.setLineWidth(1.5); ctx.strokeEllipse(in: rect) }
            if b.node >= 0, marks.selected == b.node { ctx.setStrokeColor(CGColor(gray: 1, alpha: marks.pulse)); ctx.setLineWidth(3); ctx.strokeEllipse(in: rect.insetBy(dx: 1.5, dy: 1.5)) }
        }
        // Names after all circles, so a neighbour never covers one; a big folder's name sits near its top edge,
        // as wide as the circle is there.
        guard options.showNames else { return }
        // Files and groups first; a folder's name is left out where it would run into a name already there.
        let order = bubbles.filter { $0.depth > 0 && $0.radius > 22 }.sorted { a, b in
            let fa = a.isFolder && a.node >= 0, fb = b.isFolder && b.node >= 0
            return fa != fb ? !fa : a.radius > b.radius
        }
        var taken: [CGRect] = []
        for b in order {
            let name = b.node < 0 ? Lf(L("%d smaller items"), b.groupedCount) : tree.name(b.node)
            let top = b.isFolder && b.radius > 60
            let y = top ? b.centre.y - b.radius * 0.86 : b.centre.y - 6
            let half = top ? b.radius * 0.5 : b.radius * 0.75
            let rect = CGRect(x: b.centre.x - half, y: y, width: half * 2, height: 13)
            if taken.contains(where: { $0.intersects(rect.insetBy(dx: 0, dy: 1)) }) { continue }
            taken.append(rect)
            text(name, in: rect, ctx: ctx, size: 10, colour: b.isFolder || b.node < 0 ? RGB(1, 1, 1) : RGB(0.05, 0.05, 0.05))
        }
    }
}

// MARK: Masks

public enum SpaceMask {
    /// What a mask hides: the items its filter would leave out keep their space but get no tile or bubble.
    public static func test(_ filter: SpaceFilter, tree: SpaceTree) -> (Int32) -> Bool {
        let keep = filter.keeper(tree)
        // A file is hidden when it or any folder above it (below the top) is left out by the filter.
        var state = [UInt8](repeating: 0, count: tree.count)   // 0 unknown, 1 shown, 2 hidden
        var hidden = [Bool](repeating: false, count: tree.count)
        for i in 0..<tree.count where state[i] == 0 {
            var chain: [Int] = []
            var j = i
            while j > 0, j < tree.count, state[j] == 0, chain.count < 4096 { chain.append(j); j = Int(tree.parent[j]) }
            var above = j > 0 && j < tree.count && state[j] == 2
            for k in chain.reversed() {
                above = above || !keep(Int32(k))
                state[k] = above ? 2 : 1
                hidden[k] = above
            }
        }
        return { n in n >= 0 && Int(n) < hidden.count && !tree.isFolder(n) && hidden[Int(n)] }
    }
}

// MARK: Sizes from File Search's index

extension SpaceTree {
    /// A space tree made at once from File Search's index (no scan): file sizes as the index knows them (space on
    /// disk is taken to be the same), folders the index couldn't read flagged. nil when the folder isn't indexed.
    public static func fromIndex(_ index: FileIndex, folder path: String) -> SpaceTree? {
        index.read {
            guard let top = index.find(path), index.isLive(top), index.isFolder(top) else { return nil }
            let t = SpaceTree()
            func flags(_ i: UInt32) -> SpaceFlags {
                let f = index.flagSet(i)
                var s: SpaceFlags = []
                if f.contains(.folder) { s.insert(.folder) }
                if f.contains(.hidden) { s.insert(.hidden) }
                if f.contains(.package) { s.insert(.package) }
                if f.contains(.symlink) { s.insert(.symlink) }
                if f.contains(.unread) && f.contains(.folder) { s.insert(.unreadable) }
                return s
            }
            _ = t.append(name: path, parent: -1, flags: flags(top), modified: index.modifiedOf(top))
            var queue: [(UInt32, Int32)] = [(top, 0)], qi = 0
            while qi < queue.count {
                let (i, mine) = queue[qi]; qi += 1
                for c in index.children(i) where index.isLive(c) {
                    let f = flags(c)
                    let size = f.contains(.folder) || f.contains(.symlink) ? 0 : index.sizeOf(c)
                    let k = t.append(name: index.name(c), parent: mine, flags: f, logical: size, allocated: size, modified: index.modifiedOf(c))
                    if f.contains(.folder) { queue.append((c, k)) }
                }
            }
            let out = SpaceArchive.rebuilt(t)
            out.loadedFromFile = false
            out.comment = "index"
            return out
        }
    }
}
