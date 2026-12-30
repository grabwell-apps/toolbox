import CoreGraphics
import Foundation

// Window placements and custom actions (used by the title-button palette, edge snap zones and menus), plus the
// maths of grab-and-move and the overlay grid. Fixed placements by hotkey belong to Grabwell Hotkeys; here they are
// started by the mouse.

/// Gaps between placed windows.
public struct Gaps: Codable, Equatable, Sendable {
    public var size: Double
    public var atEdges: Bool
    public init(size: Double = 0, atEdges: Bool = true) { self.size = size; self.atEdges = atEdges }
    public static let none = Gaps()

    /// A rectangle in an area with the gap applied: half the gap between windows, the full gap at the edges.
    public func apply(_ r: CGRect, in area: CGRect) -> CGRect {
        guard size != 0 else { return r }
        let s = CGFloat(size), t: CGFloat = 1
        let left = abs(r.minX - area.minX) < t ? (atEdges ? s : 0) : s / 2
        let right = abs(r.maxX - area.maxX) < t ? (atEdges ? s : 0) : s / 2
        let top = abs(r.minY - area.minY) < t ? (atEdges ? s : 0) : s / 2
        let bottom = abs(r.maxY - area.maxY) < t ? (atEdges ? s : 0) : s / 2
        return CGRect(x: r.minX + left, y: r.minY + top, width: max(1, r.width - left - right), height: max(1, r.height - top - bottom)).roundedRect
    }
}

/// Standard positions on a display.
public enum Placement: String, Codable, CaseIterable, Sendable {
    case fill, leftHalf, rightHalf, topHalf, bottomHalf, topLeft, topRight, bottomLeft, bottomRight, center, centerExact

    public var title: String {
        switch self {
        case .fill: return L("Fill")
        case .leftHalf: return L("Left half")
        case .rightHalf: return L("Right half")
        case .topHalf: return L("Top half")
        case .bottomHalf: return L("Bottom half")
        case .topLeft: return L("Top-left quarter")
        case .topRight: return L("Top-right quarter")
        case .bottomLeft: return L("Bottom-left quarter")
        case .bottomRight: return L("Bottom-right quarter")
        case .center: return L("Centre (a little high, as macOS does)")
        case .centerExact: return L("Centre of the display")
        }
    }

    public var symbol: String {
        switch self {
        case .fill: return "rectangle.fill"
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .topLeft: return "rectangle.inset.topleft.filled"
        case .topRight: return "rectangle.inset.topright.filled"
        case .bottomLeft: return "rectangle.inset.bottomleft.filled"
        case .bottomRight: return "rectangle.inset.bottomright.filled"
        case .center, .centerExact: return "rectangle.center.inset.filled"
        }
    }

    /// The five standard palette actions.
    public static let palette: [Placement] = [.fill, .leftHalf, .rightHalf, .topHalf, .bottomHalf]

    /// With ⌥ held the palette's halves become quarters (going round clockwise from the left half).
    public var withOption: Placement {
        switch self {
        case .leftHalf: return .topLeft
        case .topHalf: return .topRight
        case .rightHalf: return .bottomRight
        case .bottomHalf: return .bottomLeft
        case .fill: return .center
        default: return self
        }
    }

    public func rect(window: CGRect, area a: CGRect, gaps: Gaps = .none) -> CGRect {
        let hw = (a.width / 2).rounded(), hh = (a.height / 2).rounded()
        let r: CGRect
        switch self {
        case .fill: r = a
        case .leftHalf: r = CGRect(x: a.minX, y: a.minY, width: hw, height: a.height)
        case .rightHalf: r = CGRect(x: a.minX + hw, y: a.minY, width: a.width - hw, height: a.height)
        case .topHalf: r = CGRect(x: a.minX, y: a.minY, width: a.width, height: hh)
        case .bottomHalf: r = CGRect(x: a.minX, y: a.minY + hh, width: a.width, height: a.height - hh)
        case .topLeft: r = CGRect(x: a.minX, y: a.minY, width: hw, height: hh)
        case .topRight: r = CGRect(x: a.minX + hw, y: a.minY, width: a.width - hw, height: hh)
        case .bottomLeft: r = CGRect(x: a.minX, y: a.minY + hh, width: hw, height: a.height - hh)
        case .bottomRight: r = CGRect(x: a.minX + hw, y: a.minY + hh, width: a.width - hw, height: a.height - hh)
        case .center, .centerExact:
            return CenterStyle(rawValue: self == .center ? "macOS" : "exact")!.rect(window: window, area: a)
        }
        return gaps.apply(r, in: a)
    }
}

public enum CenterStyle: String, Codable, CaseIterable, Sendable {
    case macOS, exact
    public var title: String { self == .macOS ? L("Standard macOS centre (a little high)") : L("Actual centre of the display") }
    /// Keeps the size (shrunk to fit); macOS style leaves a third of the free height above, two thirds below.
    public func rect(window w: CGRect, area a: CGRect) -> CGRect {
        let width = min(w.width, a.width), height = min(w.height, a.height)
        let x = a.minX + (a.width - width) / 2
        let freeY = a.height - height
        let y = a.minY + (self == .macOS ? freeY / 3 : freeY / 2)
        return CGRect(x: x, y: y, width: width, height: height).roundedRect
    }
}

// MARK: - Edge and corner snap zones

public enum EdgeZone: String, Codable, CaseIterable, Sendable {
    case topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight
    public var title: String {
        switch self {
        case .topLeft: return L("Top-left corner")
        case .top: return L("Top edge")
        case .topRight: return L("Top-right corner")
        case .left: return L("Left edge")
        case .right: return L("Right edge")
        case .bottomLeft: return L("Bottom-left corner")
        case .bottom: return L("Bottom edge")
        case .bottomRight: return L("Bottom-right corner")
        }
    }
    public var isCorner: Bool { [.topLeft, .topRight, .bottomLeft, .bottomRight].contains(self) }
    /// Factory actions: quarters in the corners, halves on the sides, fill at the top, nothing at the bottom
    /// (macOS shows the Dock there).
    public var defaultAction: EdgeAction {
        switch self {
        case .topLeft: return .placement(.topLeft)
        case .topRight: return .placement(.topRight)
        case .bottomLeft: return .placement(.bottomLeft)
        case .bottomRight: return .placement(.bottomRight)
        case .left: return .placement(.leftHalf)
        case .right: return .placement(.rightHalf)
        case .top: return .placement(.fill)
        case .bottom: return .nothing
        }
    }
}

/// What an edge snap zone (or a palette well) does.
public enum EdgeAction: Codable, Hashable, Sendable {
    case nothing
    case placement(Placement)
    /// A custom action by id (a folder on an edge middle shows the edge menu).
    case custom(String)

    public var id: String {
        switch self {
        case .nothing: return "-"
        case .placement(let p): return "placement.\(p.rawValue)"
        case .custom(let id): return "custom.\(id)"
        }
    }

    public init(id: String) {
        if id.hasPrefix("placement."), let p = Placement(rawValue: String(id.dropFirst(10))) { self = .placement(p) }
        else if id.hasPrefix("custom.") { self = .custom(String(id.dropFirst(7))) }
        else { self = .nothing }
    }

    public init(from d: Decoder) throws { self.init(id: try d.singleValueContainer().decode(String.self)) }
    public func encode(to e: Encoder) throws { var c = e.singleValueContainer(); try c.encode(id) }
}

public enum EdgeSnap {
    /// How far from a corner (points) the corner zones reach along each edge.
    public static let cornerSize: CGFloat = 48
    /// The pointer counts as at the edge within this many points.
    public static let edgeTolerance: CGFloat = 2

    /// The edge zone under the pointer on a display, if the pointer is at an edge.
    public static func zone(at p: CGPoint, display f: CGRect) -> EdgeZone? {
        guard f.insetBy(dx: -1, dy: -1).contains(p) else { return nil }
        let atLeft = p.x <= f.minX + edgeTolerance, atRight = p.x >= f.maxX - 1 - edgeTolerance
        let atTop = p.y <= f.minY + edgeTolerance, atBottom = p.y >= f.maxY - 1 - edgeTolerance
        let nearLeft = p.x <= f.minX + cornerSize, nearRight = p.x >= f.maxX - cornerSize
        let nearTop = p.y <= f.minY + cornerSize, nearBottom = p.y >= f.maxY - cornerSize
        if (atTop && nearLeft) || (atLeft && nearTop) { return .topLeft }
        if (atTop && nearRight) || (atRight && nearTop) { return .topRight }
        if (atBottom && nearLeft) || (atLeft && nearBottom) { return .bottomLeft }
        if (atBottom && nearRight) || (atRight && nearBottom) { return .bottomRight }
        if atLeft { return .left }
        if atRight { return .right }
        if atTop { return .top }
        if atBottom { return .bottom }
        return nil
    }

    /// The edge at the pointer touches another display (so the pointer would cross over rather than stop).
    public static func bordersAnother(_ z: EdgeZone, at p: CGPoint, display d: DisplayInfo, in list: [DisplayInfo]) -> Bool {
        let f = d.frame
        let probes: [CGPoint]
        switch z {
        case .left: probes = [CGPoint(x: f.minX - 2, y: p.y)]
        case .right: probes = [CGPoint(x: f.maxX + 1, y: p.y)]
        case .top: probes = [CGPoint(x: p.x, y: f.minY - 2)]
        case .bottom: probes = [CGPoint(x: p.x, y: f.maxY + 1)]
        case .topLeft: probes = [CGPoint(x: f.minX - 2, y: p.y), CGPoint(x: p.x, y: f.minY - 2)]
        case .topRight: probes = [CGPoint(x: f.maxX + 1, y: p.y), CGPoint(x: p.x, y: f.minY - 2)]
        case .bottomLeft: probes = [CGPoint(x: f.minX - 2, y: p.y), CGPoint(x: p.x, y: f.maxY + 1)]
        case .bottomRight: probes = [CGPoint(x: f.maxX + 1, y: p.y), CGPoint(x: p.x, y: f.maxY + 1)]
        }
        return probes.contains { q in list.contains { $0.key != d.key && $0.frame.contains(q) } }
    }

    /// Edge menu: the item under the pointer as it slides along the edge (items spread over the middle half).
    public static func menuIndex(at p: CGPoint, zone: EdgeZone, display f: CGRect, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let horizontal = zone == .top || zone == .bottom
        let start = horizontal ? f.minX + f.width / 4 : f.minY + f.height / 4
        let length = (horizontal ? f.width : f.height) / 2
        let v = horizontal ? p.x : p.y
        let i = Int(((v - start) / length * CGFloat(count)).rounded(.down))
        return min(max(i, 0), count - 1)
    }
}

// MARK: - Custom actions

/// A custom window action, folder, chain, menu header or separator (our palette, snap zones and choosers use them).
public struct CustomAction: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case folder, chain, moveResize, move, moveToEdge, moveToDisplay, center, resize, grow, shrink
        case toggleFullScreen, useGrid, revert, placement, layout, header, separator

        public var title: String {
            switch self {
            case .folder: return L("Folder")
            case .chain: return L("Chain")
            case .moveResize: return L("Move & Resize")
            case .move: return L("Move")
            case .moveToEdge: return L("Move to Edge or Corner")
            case .moveToDisplay: return L("Move to Other Display")
            case .center: return L("Center")
            case .resize: return L("Resize")
            case .grow: return L("Grow")
            case .shrink: return L("Shrink")
            case .toggleFullScreen: return L("Toggle Full Screen")
            case .useGrid: return L("Use Grid")
            case .revert: return L("Revert")
            case .placement: return L("Standard position")
            case .layout: return L("Layout (several windows)")
            case .header: return L("Menu Header")
            case .separator: return L("Menu Separator")
            }
        }
        public var symbol: String {
            switch self {
            case .folder: return "folder"
            case .chain: return "link"
            case .moveResize: return "rectangle.dashed"
            case .move: return "arrow.up.and.down.and.arrow.left.and.right"
            case .moveToEdge: return "arrow.up.left.and.arrow.down.right"
            case .moveToDisplay: return "display.2"
            case .center: return "rectangle.center.inset.filled"
            case .resize: return "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left"
            case .grow: return "plus.rectangle"
            case .shrink: return "minus.rectangle"
            case .toggleFullScreen: return "arrow.up.left.and.arrow.down.right"
            case .useGrid: return "square.grid.3x3"
            case .revert: return "arrow.uturn.backward"
            case .placement: return "rectangle.split.2x1"
            case .layout: return "square.stack.3d.up"
            case .header: return "textformat"
            case .separator: return "minus"
            }
        }
        /// Kinds that change a window (chains skip the rest).
        public var movesWindow: Bool { ![.folder, .chain, .header, .separator, .layout].contains(self) }
    }

    public enum Unit: String, Codable, CaseIterable, Sendable {
        case points, percent
        public var title: String { self == .points ? L("points") : L("% of the display") }
    }

    public enum ChainMode: String, Codable, CaseIterable, Sendable {
        case runAll, loop, loopPerWindow
        public var title: String {
            switch self {
            case .runAll: return L("Run all steps as one action")
            case .loop: return L("Each use runs the next step")
            case .loopPerWindow: return L("Each use runs the next step, separately for each window")
            }
        }
    }

    /// Nine-way anchor (Move to Edge uses the eight outer ones).
    public enum Anchor: String, Codable, CaseIterable, Sendable {
        case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
        public var title: String {
            switch self {
            case .topLeft: return L("Top left"); case .top: return L("Top"); case .topRight: return L("Top right")
            case .left: return L("Left"); case .center: return L("Centre"); case .right: return L("Right")
            case .bottomLeft: return L("Bottom left"); case .bottom: return L("Bottom"); case .bottomRight: return L("Bottom right")
            }
        }
        var fx: CGFloat { [.topLeft, .left, .bottomLeft].contains(self) ? 0 : [.topRight, .right, .bottomRight].contains(self) ? 1 : 0.5 }
        var fy: CGFloat { [.topLeft, .top, .topRight].contains(self) ? 0 : [.bottomLeft, .bottom, .bottomRight].contains(self) ? 1 : 0.5 }
    }

    public var id: String
    public var name: String
    public var kind: Kind
    /// Move & Resize: the window's place on a grid (unit space), and that grid's size (0 = the standard grid).
    public var rect: UnitRect
    public var gridColumns: Int
    public var gridRows: Int
    /// Move, Resize, Grow, Shrink amounts.
    public var amountX: Double
    public var amountY: Double
    public var unit: Unit
    /// Move: stay inside the display.
    public var confine: Bool
    /// Move to Edge; Resize, Grow and Shrink anchor.
    public var anchor: Anchor
    /// Move to Edge: keep the other axis (true) or go to the middle of that edge.
    public var keepOtherAxis: Bool
    /// Move to Other Display.
    public var direction: Direction
    public var proportional: Bool
    public var loop: Bool
    public var centerStyle: CenterStyle
    /// Resize then centre.
    public var centerAfter: Bool
    public var placement: Placement
    /// Layout: the workspace whose windows it arranges (Workspaces).
    public var layoutID: String
    public var children: [CustomAction]
    public var chainMode: ChainMode
    public var collapsed: Bool

    public init(id: String = UUID().uuidString, name: String, kind: Kind) {
        self.id = id; self.name = name; self.kind = kind
        rect = UnitRect(0, 0, 0.5, 1); gridColumns = 0; gridRows = 0
        amountX = 0; amountY = 0; unit = .points; confine = true
        anchor = .center; keepOtherAxis = true; direction = .right; proportional = true; loop = true
        centerStyle = .macOS; centerAfter = false; placement = .fill; layoutID = ""; children = []; chainMode = .runAll; collapsed = false
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let base = CustomAction(id: try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString,
                                name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
                                kind: try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .separator)
        self = base
        rect = try c.decodeIfPresent(UnitRect.self, forKey: .rect) ?? base.rect
        gridColumns = try c.decodeIfPresent(Int.self, forKey: .gridColumns) ?? 0
        gridRows = try c.decodeIfPresent(Int.self, forKey: .gridRows) ?? 0
        amountX = try c.decodeIfPresent(Double.self, forKey: .amountX) ?? 0
        amountY = try c.decodeIfPresent(Double.self, forKey: .amountY) ?? 0
        unit = try c.decodeIfPresent(Unit.self, forKey: .unit) ?? .points
        confine = try c.decodeIfPresent(Bool.self, forKey: .confine) ?? true
        anchor = try c.decodeIfPresent(Anchor.self, forKey: .anchor) ?? .center
        keepOtherAxis = try c.decodeIfPresent(Bool.self, forKey: .keepOtherAxis) ?? true
        direction = try c.decodeIfPresent(Direction.self, forKey: .direction) ?? .right
        proportional = try c.decodeIfPresent(Bool.self, forKey: .proportional) ?? true
        loop = try c.decodeIfPresent(Bool.self, forKey: .loop) ?? true
        centerStyle = try c.decodeIfPresent(CenterStyle.self, forKey: .centerStyle) ?? .macOS
        centerAfter = try c.decodeIfPresent(Bool.self, forKey: .centerAfter) ?? false
        placement = try c.decodeIfPresent(Placement.self, forKey: .placement) ?? .fill
        layoutID = try c.decodeIfPresent(String.self, forKey: .layoutID) ?? ""
        children = try c.decodeIfPresent([CustomAction].self, forKey: .children) ?? []
        chainMode = try c.decodeIfPresent(ChainMode.self, forKey: .chainMode) ?? .runAll
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
    }

    /// A leading "." hides an action from menus and choosers (it still works from snap zones and the palette).
    public var hiddenFromMenus: Bool { name.hasPrefix(".") }
    public var displayName: String { hiddenFromMenus ? String(name.dropFirst()) : (name.isEmpty ? kind.title : name) }
    public var isContainer: Bool { kind == .folder || kind == .chain }

    /// A few to start with.
    public static let starters: [CustomAction] = {
        var thirds = CustomAction(id: "starter.thirds", name: L("Thirds"), kind: .folder)
        thirds.children = [0, 1, 2].map { i in
            var a = CustomAction(id: "starter.third\(i)", name: [L("Left third"), L("Middle third"), L("Right third")][i], kind: .moveResize)
            a.rect = UnitRect(Double(i) / 3, 0, 1.0 / 3, 1)
            return a
        }
        var cycle = CustomAction(id: "starter.cycle", name: L("Left half, then left two thirds"), kind: .chain)
        cycle.chainMode = .loopPerWindow
        var half = CustomAction(id: "starter.half", name: L("Left half"), kind: .placement); half.placement = .leftHalf
        var twoThirds = CustomAction(id: "starter.twothirds", name: L("Left two thirds"), kind: .moveResize); twoThirds.rect = UnitRect(0, 0, 2.0 / 3, 1)
        cycle.children = [half, twoThirds]
        var next = CustomAction(id: "starter.nextdisplay", name: L("Next display"), kind: .moveToDisplay); next.direction = .right
        let center = CustomAction(id: "starter.center", name: L("Centre"), kind: .center)
        return [thirds, cycle, next, center]
    }()
}

/// The window and its surroundings an action works on.
public struct ActionContext: Sendable {
    public var window: CGRect
    public var display: DisplayInfo
    public var displays: [DisplayInfo]
    public var gaps: Gaps
    public var standardGrid: (columns: Int, rows: Int)
    /// Where the window was before we first moved it (for Revert).
    public var original: CGRect?
    public init(window: CGRect, display: DisplayInfo, displays: [DisplayInfo], gaps: Gaps = .none,
                standardGrid: (Int, Int) = (6, 4), original: CGRect? = nil) {
        self.window = window; self.display = display; self.displays = displays; self.gaps = gaps
        self.standardGrid = standardGrid; self.original = original
    }
}

public enum ActionOutcome: Equatable, Sendable {
    case frame(CGRect)
    case toggleFullScreen
    case showGrid(columns: Int, rows: Int)
    case menu([CustomAction])
    /// Arrange several windows as a workspace says.
    case applyLayout(String)
    case nothing
}

public enum ActionEngine {
    public static func outcome(_ a: CustomAction, _ c: ActionContext) -> ActionOutcome {
        let area = c.display.visibleFrame
        let w = c.window
        func amount(_ v: Double, _ along: CGFloat) -> CGFloat { a.unit == .percent ? CGFloat(v) / 100 * along : CGFloat(v) }
        switch a.kind {
        case .header, .separator: return .nothing
        case .layout: return a.layoutID.isEmpty ? .nothing : .applyLayout(a.layoutID)
        case .folder: return .menu(a.children)
        case .chain: return runAll(a, c).map { .frame($0) } ?? .nothing
        case .placement: return .frame(a.placement.rect(window: w, area: area, gaps: c.gaps))
        case .moveResize: return .frame(c.gaps.apply(a.rect.scaled(to: area).roundedRect, in: area))
        case .move:
            var r = w.offsetBy(dx: amount(a.amountX, area.width), dy: amount(a.amountY, area.height))
            if a.confine { r = Displays.clamp(r, in: area) }
            return .frame(r.roundedRect)
        case .moveToEdge:
            var r = w
            r.size = CGSize(width: min(w.width, area.width), height: min(w.height, area.height))
            let fx = a.anchor.fx, fy = a.anchor.fy
            let g = c.gaps.atEdges ? CGFloat(c.gaps.size) : 0
            if fx == 0 { r.origin.x = area.minX + g } else if fx == 1 { r.origin.x = area.maxX - r.width - g }
            else if !a.keepOtherAxis { r.origin.x = area.minX + (area.width - r.width) / 2 }
            if fy == 0 { r.origin.y = area.minY + g } else if fy == 1 { r.origin.y = area.maxY - r.height - g }
            else if !a.keepOtherAxis { r.origin.y = area.minY + (area.height - r.height) / 2 }
            return .frame(Displays.clamp(r, in: area).roundedRect)
        case .moveToDisplay:
            guard let target = Displays.neighbour(of: c.display, a.direction, in: c.displays, loop: a.loop) else { return .nothing }
            return .frame(a.proportional ? Displays.proportional(w, from: area, to: target.visibleFrame)
                                         : Displays.keepSize(w, from: area, to: target.visibleFrame))
        case .center: return .frame(a.centerStyle.rect(window: w, area: area))
        case .resize:
            let nw = a.amountX == 0 ? w.width : min(area.width, amount(a.amountX, area.width))
            let nh = a.amountY == 0 ? w.height : min(area.height, amount(a.amountY, area.height))
            var r = anchored(w, size: CGSize(width: nw, height: nh), anchor: a.anchor)
            r = Displays.clamp(r, in: area)
            if a.centerAfter { r = a.centerStyle.rect(window: r, area: area) }
            return .frame(r.roundedRect)
        case .grow, .shrink:
            let sign: CGFloat = a.kind == .grow ? 1 : -1
            let dw = sign * amount(a.amountX, area.width), dh = sign * amount(a.amountY, area.height)
            let nw = max(GrabMath.minSize.width, min(area.width, w.width + dw)), nh = max(GrabMath.minSize.height, min(area.height, w.height + dh))
            // The anchor stays put: growing "toward the right" keeps the left edge.
            let r = anchored(w, size: CGSize(width: nw, height: nh), anchor: opposite(a.anchor))
            return .frame(Displays.clamp(r, in: area).roundedRect)
        case .toggleFullScreen: return .toggleFullScreen
        case .useGrid:
            return .showGrid(columns: a.gridColumns > 0 ? a.gridColumns : c.standardGrid.columns, rows: a.gridRows > 0 ? a.gridRows : c.standardGrid.rows)
        case .revert:
            guard let o = c.original else { return .nothing }
            return .frame(o)
        }
    }

    /// Keeps the anchor point of the old frame where it was while the size changes.
    static func anchored(_ w: CGRect, size: CGSize, anchor: CustomAction.Anchor) -> CGRect {
        let ax = w.minX + w.width * anchor.fx, ay = w.minY + w.height * anchor.fy
        return CGRect(x: ax - size.width * anchor.fx, y: ay - size.height * anchor.fy, width: size.width, height: size.height)
    }

    static func opposite(_ a: CustomAction.Anchor) -> CustomAction.Anchor {
        switch a {
        case .topLeft: return .bottomRight; case .top: return .bottom; case .topRight: return .bottomLeft
        case .left: return .right; case .center: return .center; case .right: return .left
        case .bottomLeft: return .topRight; case .bottom: return .top; case .bottomRight: return .topLeft
        }
    }

    /// The steps of a chain: folders inside are flattened, nested run-all chains count as one step, items that don't
    /// move a window are skipped.
    public static func steps(_ chain: CustomAction) -> [CustomAction] {
        var out: [CustomAction] = []
        for c in chain.children {
            switch c.kind {
            case .folder: out += steps(c)
            case .chain where c.chainMode == .runAll: out.append(c)
            case .chain: out += steps(c)
            default: if c.kind.movesWindow { out.append(c) }
            }
        }
        return out
    }

    /// Runs every step in turn on the frame the previous one gave.
    public static func runAll(_ chain: CustomAction, _ c: ActionContext) -> CGRect? {
        var ctx = c
        var last: CGRect?
        for s in steps(chain) {
            if case .frame(let r) = outcome(s, ctx) {
                last = r
                ctx.window = r
                if let d = Displays.holding(r, in: ctx.displays) { ctx.display = d }
            }
        }
        return last
    }

    /// Every action at any depth (palette and snap zone pickers).
    public static func flatten(_ list: [CustomAction]) -> [CustomAction] {
        list.flatMap { [$0] + flatten($0.children) }
    }

    public static func find(_ id: String, in list: [CustomAction]) -> CustomAction? { flatten(list).first { $0.id == id } }
}

/// Where each looping chain is (globally and per window).
public struct ChainLoops: Sendable {
    var global: [String: Int] = [:]
    var perWindow: [String: Int] = [:]
    public init() {}

    /// The step a chain runs now, advancing for the next use.
    public mutating func next(_ chain: CustomAction, window: String) -> CustomAction? {
        let s = ActionEngine.steps(chain)
        guard !s.isEmpty else { return nil }
        let key = chain.chainMode == .loopPerWindow ? "\(chain.id)|\(window)" : chain.id
        let i = (chain.chainMode == .loopPerWindow ? perWindow[key] : global[key]) ?? 0
        let step = s[i % s.count]
        if chain.chainMode == .loopPerWindow { perWindow[key] = (i + 1) % s.count } else { global[key] = (i + 1) % s.count }
        return step
    }

    /// Picking one step by hand: the chain continues from the step after it.
    public mutating func pick(_ chain: CustomAction, step: Int, window: String) {
        let n = max(1, ActionEngine.steps(chain).count)
        let key = chain.chainMode == .loopPerWindow ? "\(chain.id)|\(window)" : chain.id
        if chain.chainMode == .loopPerWindow { perWindow[key] = (step + 1) % n } else { global[key] = (step + 1) % n }
    }
}

// MARK: - Grab and move

public enum GrabMath {
    /// Resizing stops here.
    public static let minSize = CGSize(width: 150, height: 50)
    /// A modifier-click that moves less than this reaches the app as a normal click.
    public static let dragDistance: CGFloat = 4

    public enum Handle: String, CaseIterable, Sendable {
        case topLeft, top, topRight, left, right, bottomLeft, bottom, bottomRight
        public var opposite: Handle {
            switch self {
            case .topLeft: return .bottomRight; case .top: return .bottom; case .topRight: return .bottomLeft
            case .left: return .right; case .right: return .left
            case .bottomLeft: return .topRight; case .bottom: return .top; case .bottomRight: return .topLeft
            }
        }
        var movesLeft: Bool { [.topLeft, .left, .bottomLeft].contains(self) }
        var movesRight: Bool { [.topRight, .right, .bottomRight].contains(self) }
        var movesTop: Bool { [.topLeft, .top, .topRight].contains(self) }
        var movesBottom: Bool { [.bottomLeft, .bottom, .bottomRight].contains(self) }
    }

    /// The nearest of eight handles: the window is cut into thirds each way; the middle goes to the closest edge.
    public static func nearestHandle(_ p: CGPoint, in f: CGRect) -> Handle {
        let col = p.x < f.minX + f.width / 3 ? 0 : p.x > f.maxX - f.width / 3 ? 2 : 1
        let row = p.y < f.minY + f.height / 3 ? 0 : p.y > f.maxY - f.height / 3 ? 2 : 1
        switch (col, row) {
        case (0, 0): return .topLeft
        case (1, 0): return .top
        case (2, 0): return .topRight
        case (0, 1): return .left
        case (2, 1): return .right
        case (0, 2): return .bottomLeft
        case (1, 2): return .bottom
        case (2, 2): return .bottomRight
        default:
            let d = [(Handle.left, p.x - f.minX), (.right, f.maxX - p.x), (.top, p.y - f.minY), (.bottom, f.maxY - p.y)]
            return d.min { $0.1 < $1.1 }!.0
        }
    }

    /// The nearest corner (hover-resize "nearest corner" mode).
    public static func nearestCorner(_ p: CGPoint, in f: CGRect) -> Handle {
        switch (p.x < f.midX, p.y < f.midY) {
        case (true, true): return .topLeft
        case (false, true): return .topRight
        case (true, false): return .bottomLeft
        case (false, false): return .bottomRight
        }
    }

    /// The frame after dragging a handle by a distance, never smaller than the minimum (the other side stays put).
    public static func resize(_ f: CGRect, handle h: Handle, by d: CGVector, min m: CGSize = minSize) -> CGRect {
        var minX = f.minX, maxX = f.maxX, minY = f.minY, maxY = f.maxY
        if h.movesLeft { minX = min(f.minX + d.dx, maxX - m.width) }
        if h.movesRight { maxX = max(f.maxX + d.dx, minX + m.width) }
        if h.movesTop { minY = min(f.minY + d.dy, maxY - m.height) }
        if h.movesBottom { maxY = max(f.maxY + d.dy, minY + m.height) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// A zoomed window grabbed for a move gets its earlier size back, with the pointer at the same relative spot.
    public static func restored(_ zoomed: CGRect, to size: CGSize, pointer p: CGPoint) -> CGRect {
        let rx = (p.x - zoomed.minX) / max(1, zoomed.width), ry = (p.y - zoomed.minY) / max(1, zoomed.height)
        return CGRect(x: p.x - rx * size.width, y: p.y - ry * size.height, width: size.width, height: size.height)
    }

    /// Text of the geometry label.
    public static func geometryText(_ f: CGRect) -> String {
        "X: \(Int(f.minX))  Y: \(Int(f.minY))\nW: \(Int(f.width))  H: \(Int(f.height))"
    }
}

// MARK: - Overlay grid

public enum GridChooser {
    public struct Cell: Hashable, Sendable { public var col: Int, row: Int; public init(_ c: Int, _ r: Int) { col = c; row = r } }

    public enum Start: String, Codable, CaseIterable, Sendable {
        case topLeft, nearWindow, nearPointer
        public var title: String {
            switch self { case .topLeft: return L("At the display's top-left"); case .nearWindow: return L("Near the window's top-left"); case .nearPointer: return L("Near the pointer") }
        }
    }

    public static func cell(at p: CGPoint, columns: Int, rows: Int, area a: CGRect) -> Cell {
        let c = Int(((p.x - a.minX) / a.width * CGFloat(columns)).rounded(.down))
        let r = Int(((p.y - a.minY) / a.height * CGFloat(rows)).rounded(.down))
        return Cell(min(max(c, 0), columns - 1), min(max(r, 0), rows - 1))
    }

    /// The rectangle covering two cells and everything between.
    public static func rect(_ a: Cell, _ b: Cell, columns: Int, rows: Int, area: CGRect) -> CGRect {
        let c0 = min(a.col, b.col), c1 = max(a.col, b.col), r0 = min(a.row, b.row), r1 = max(a.row, b.row)
        let cw = area.width / CGFloat(columns), rh = area.height / CGFloat(rows)
        return CGRect(x: area.minX + CGFloat(c0) * cw, y: area.minY + CGFloat(r0) * rh,
                      width: CGFloat(c1 - c0 + 1) * cw, height: CGFloat(r1 - r0 + 1) * rh).roundedRect
    }

    /// Arrow keys move the cell; with ⇧ they move the far corner (extending the selection).
    public static func step(_ c: Cell, _ d: Direction, columns: Int, rows: Int) -> Cell {
        switch d {
        case .left: return Cell(max(0, c.col - 1), c.row)
        case .right: return Cell(min(columns - 1, c.col + 1), c.row)
        case .up: return Cell(c.col, max(0, c.row - 1))
        case .down: return Cell(c.col, min(rows - 1, c.row + 1))
        }
    }

    public static func startCell(_ s: Start, window: CGRect?, pointer: CGPoint, columns: Int, rows: Int, area: CGRect) -> Cell {
        switch s {
        case .topLeft: return Cell(0, 0)
        case .nearWindow: return window.map { cell(at: CGPoint(x: $0.minX + 1, y: $0.minY + 1), columns: columns, rows: rows, area: area) } ?? Cell(0, 0)
        case .nearPointer: return cell(at: pointer, columns: columns, rows: rows, area: area)
        }
    }

    /// The largest grid the palette and overlay accept.
    public static let maxSize = 50
}

// MARK: - Rotating windows across displays

public enum Rotation {
    /// Every window moves to the next (or previous) display, keeping its place and size relative to the usable area.
    public static func targets(_ windows: [(key: String, frame: CGRect)], displays: [DisplayInfo], forward: Bool) -> [String: CGRect] {
        guard displays.count > 1 else { return [:] }
        var out: [String: CGRect] = [:]
        for w in windows {
            guard let from = Displays.holding(w.frame, in: displays), let to = Displays.next(after: from, in: displays, forward: forward) else { continue }
            out[w.key] = Displays.proportional(w.frame, from: from.visibleFrame, to: to.visibleFrame)
        }
        return out
    }
}

// MARK: - Editing the custom actions list (folders and chains nest)

public enum ActionTree {
    /// Changes the action with this id wherever it is.
    public static func update(_ list: inout [CustomAction], _ id: String, _ change: (inout CustomAction) -> Void) {
        for i in list.indices {
            if list[i].id == id { change(&list[i]); return }
            update(&list[i].children, id, change)
        }
    }

    /// Removes an action (and what it holds); returns it.
    @discardableResult
    public static func remove(_ list: inout [CustomAction], _ id: String) -> CustomAction? {
        if let i = list.firstIndex(where: { $0.id == id }) { return list.remove(at: i) }
        for i in list.indices { if let r = remove(&list[i].children, id) { return r } }
        return nil
    }

    /// Adds an action inside a folder or chain (`parent`), or at the top level; after `after` when given.
    public static func insert(_ a: CustomAction, into list: inout [CustomAction], parent: String?, after: String? = nil) {
        if let parent {
            update(&list, parent) { p in
                if let after, let i = p.children.firstIndex(where: { $0.id == after }) { p.children.insert(a, at: i + 1) } else { p.children.append(a) }
            }
            return
        }
        if let after, let i = list.firstIndex(where: { $0.id == after }) { list.insert(a, at: i + 1) } else { list.append(a) }
    }

    /// Moves an action one place up or down among its siblings.
    public static func move(_ list: inout [CustomAction], _ id: String, up: Bool) {
        if let i = list.firstIndex(where: { $0.id == id }) {
            let j = up ? i - 1 : i + 1
            if list.indices.contains(j) { list.swapAt(i, j) }
            return
        }
        for i in list.indices { move(&list[i].children, id, up: up) }
    }

    /// A copy with new ids throughout, placed after the original.
    @discardableResult
    public static func duplicate(_ list: inout [CustomAction], _ id: String) -> CustomAction? {
        guard let src = ActionEngine.find(id, in: list) else { return nil }
        func renew(_ a: CustomAction) -> CustomAction {
            var c = a
            c.id = UUID().uuidString
            c.children = a.children.map(renew)
            return c
        }
        var copy = renew(src)
        copy.name = src.name.isEmpty ? "" : src.name + " " + L("copy")
        insert(copy, into: &list, parent: parent(of: id, in: list), after: id)
        return copy
    }

    /// Puts an action into a new folder in its place.
    public static func wrapInFolder(_ list: inout [CustomAction], _ id: String, folderName: String) {
        guard let src = ActionEngine.find(id, in: list) else { return }
        let p = parent(of: id, in: list)
        var folder = CustomAction(name: folderName, kind: .folder)
        folder.children = [src]
        insert(folder, into: &list, parent: p, after: id)
        remove(&list, id)
        // `remove` takes the first match: the original comes before the folder, so the folder keeps its copy.
    }

    /// The id of the folder or chain holding an action (nil at the top level).
    public static func parent(of id: String, in list: [CustomAction]) -> String? {
        for a in list {
            if a.children.contains(where: { $0.id == id }) { return a.id }
            if let p = parent(of: id, in: a.children) { return p }
        }
        return nil
    }

    /// Depth-first with nesting levels (for the list on screen); collapsed folders hide their contents.
    public static func rows(_ list: [CustomAction], level: Int = 0) -> [(action: CustomAction, level: Int)] {
        list.flatMap { a in [(a, level)] + (a.isContainer && !a.collapsed ? rows(a.children, level: level + 1) : []) }
    }
}
