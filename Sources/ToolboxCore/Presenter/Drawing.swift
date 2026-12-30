import CoreGraphics
import Foundation

/// What a drawn item is.
public enum DrawShape: String, Codable, Sendable {
    case freehand, line, arrow, rectangle, ellipse, text, blur
}

/// One stroke, shape or block of text (view coordinates of one display, top-left origin).
public struct DrawItem: Codable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var shape: DrawShape
    /// Freehand and blur: the path; shapes: start and end; text: the origin (left or right edge of the first line).
    public var points: [CGPoint]
    public var color: String
    public var width: Double
    /// See-through highlighter.
    public var highlighter = false
    /// Shapes filled semi-transparently.
    public var filled = false
    /// Blur strength (1 normal, 2 strong).
    public var blur = 0
    public var lines: [String] = []
    public var textSize: Double = 0
    public var rightAligned = false
    /// When it was finished (auto-erase counts from here).
    public var created: TimeInterval
    /// Gradient pen: the colour the stroke ends in (added later, so optional).
    public var gradientTo: String?

    public init(id: Int, shape: DrawShape, points: [CGPoint], color: String, width: Double, created: TimeInterval) {
        self.id = id; self.shape = shape; self.points = points; self.color = color; self.width = width; self.created = created
    }

    /// Rough bounds (eraser hits, blur areas).
    public var bounds: CGRect {
        guard let f = points.first else { return .null }
        var r = CGRect(origin: f, size: .zero)
        for p in points { r = r.union(CGRect(origin: p, size: .zero)) }
        if shape == .text {
            let w = Double(lines.map(\.count).max() ?? 0) * textSize * 0.6, h = Double(max(1, lines.count)) * textSize * 1.25
            r = CGRect(x: rightAligned ? f.x - w : f.x, y: f.y, width: w, height: h)
        }
        return r.insetBy(dx: -width / 2 - 2, dy: -width / 2 - 2)
    }

    /// Whether a point touches the item (eraser).
    public func hit(_ p: CGPoint, tolerance: Double = 8) -> Bool {
        let tol = tolerance + width / 2
        switch shape {
        case .freehand, .blur:
            if points.count == 1 { return hypot(points[0].x - p.x, points[0].y - p.y) <= tol }
            for i in 1..<points.count where DrawGeometry.distance(p, points[i - 1], points[i]) <= tol { return true }
            return false
        case .line, .arrow:
            guard points.count >= 2 else { return false }
            return DrawGeometry.distance(p, points[0], points[points.count - 1]) <= tol
        case .rectangle, .ellipse:
            let r = DrawGeometry.rect(points)
            if filled { return r.insetBy(dx: -tol, dy: -tol).contains(p) }
            if shape == .rectangle {
                return r.insetBy(dx: -tol, dy: -tol).contains(p) && !r.insetBy(dx: tol, dy: tol).contains(p)
            }
            guard r.width > 0, r.height > 0 else { return r.insetBy(dx: -tol, dy: -tol).contains(p) }
            let nx = (p.x - r.midX) / (r.width / 2), ny = (p.y - r.midY) / (r.height / 2)
            let d = sqrt(nx * nx + ny * ny)
            return abs(d - 1) * min(r.width, r.height) / 2 <= tol
        case .text:
            return bounds.contains(p)
        }
    }
}

public enum DrawGeometry {
    public static func rect(_ pts: [CGPoint]) -> CGRect {
        guard let a = pts.first, let b = pts.last else { return .null }
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Distance from p to the segment a–b.
    public static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// ⇧ while dragging a shape chosen in the palette: squares, circles, lines at 45° steps.
    public static func constrain(_ start: CGPoint, _ end: CGPoint, shape: DrawShape) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        switch shape {
        case .rectangle, .ellipse:
            let s = max(abs(dx), abs(dy))
            return CGPoint(x: start.x + (dx < 0 ? -s : s), y: start.y + (dy < 0 ? -s : s))
        case .line, .arrow:
            let len = hypot(dx, dy)
            let step = Double.pi / 4
            let a = (atan2(dy, dx) / step).rounded() * step
            return CGPoint(x: start.x + cos(a) * len, y: start.y + sin(a) * len)
        default: return end
        }
    }

    /// The two barbs of an arrow head at `tip`, coming from `from`.
    public static func arrowHead(from: CGPoint, tip: CGPoint, width: Double) -> (CGPoint, CGPoint) {
        let a = atan2(tip.y - from.y, tip.x - from.x)
        let len = max(14, width * 4), spread = Double.pi / 7
        return (CGPoint(x: tip.x - cos(a - spread) * len, y: tip.y - sin(a - spread) * len),
                CGPoint(x: tip.x - cos(a + spread) * len, y: tip.y - sin(a + spread) * len))
    }
}

/// The blank page behind the drawings.
public enum SketchPad: String, Codable, Sendable {
    case none, white, black
}

/// The drawings of one session with a bounded undo: each stroke, shape, line of text, sketch-pad change and erase-all
/// is one step; "erase all" can be undone (ZoomIt empties its history there: a lesson we don't copy).
public struct DrawBoard: Codable, Equatable, Sendable {
    public struct Page: Codable, Equatable, Sendable {
        public var items: [DrawItem] = []
        public var pad: SketchPad = .none
        public init() {}
    }
    public private(set) var page = Page()
    private var undoStack: [Page] = []
    private var redoStack: [Page] = []
    private var nextID = 1
    /// At least ZoomIt's 32 steps.
    public static let undoLimit = 50
    public init() {}

    public var items: [DrawItem] { page.items }
    public var pad: SketchPad { page.pad }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoCount: Int { undoStack.count }
    public var isEmpty: Bool { page.items.isEmpty && page.pad == .none }

    public mutating func newID() -> Int { defer { nextID += 1 }; return nextID }

    private mutating func step(_ change: (inout Page) -> Void) {
        let before = page
        change(&page)
        guard page != before else { return }
        undoStack.append(before)
        if undoStack.count > DrawBoard.undoLimit { undoStack.removeFirst(undoStack.count - DrawBoard.undoLimit) }
        redoStack = []
    }

    public mutating func add(_ item: DrawItem) { step { $0.items.append(item) } }
    public mutating func remove(_ id: Int) { step { $0.items.removeAll { $0.id == id } } }
    /// Removes the chosen items as one undo step.
    public mutating func remove(_ ids: Set<Int>) { step { $0.items.removeAll { ids.contains($0.id) } } }
    /// Adds several items as one undo step with fresh ids (pasting); returns the new ids.
    @discardableResult
    public mutating func paste(_ list: [DrawItem], offset: CGPoint, now: TimeInterval) -> Set<Int> {
        var made: [DrawItem] = []
        for var i in list {
            i.id = newID()
            i.points = i.points.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) }
            i.created = now
            made.append(i)
        }
        step { $0.items += made }
        return Set(made.map(\.id))
    }
    /// Removes everything (drawings and sketch pad) as one undoable step.
    public mutating func eraseAll() { step { $0 = Page() } }
    /// White or black page; the same pad again goes back to the screen.
    public mutating func togglePad(_ p: SketchPad) { step { $0.pad = $0.pad == p ? .none : p } }

    public mutating func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(page)
        page = prev
    }

    public mutating func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(page)
        page = next
    }

    /// Drops drawings whose auto-erase time has passed (not an undo step; they would come back already expired).
    public mutating func prune(now: TimeInterval, _ mode: AutoErase, seconds: Int) -> Bool {
        guard let delay = DrawBoard.eraseDelay(mode, seconds: seconds) else { return false }
        let before = page.items.count
        page.items.removeAll { now - $0.created >= delay }
        return page.items.count != before
    }

    /// Seconds after which a finished drawing goes, nil = never.
    public static func eraseDelay(_ mode: AutoErase, seconds: Int) -> TimeInterval? {
        switch mode {
        case .never: return nil
        case .immediately: return 0.6
        case .afterSeconds: return Double(max(1, seconds))
        }
    }

    /// The topmost item under a point (eraser).
    public func item(at p: CGPoint) -> DrawItem? { page.items.last { $0.hit(p) } }

    /// Replaces the board with saved drawings (remembered between sessions); history starts empty.
    public mutating func restore(_ p: Page) { page = p; undoStack = []; redoStack = [] }
}

/// Which shape a drag makes, from the keys held when the button goes down (ZoomIt's way) or the palette tool.
public enum ShapeRules {
    public static func shape(control: Bool, shift: Bool, tab: Bool, tool: DrawTool) -> DrawShape? {
        if control && shift { return .arrow }
        if control { return .rectangle }
        if shift { return .line }
        if tab { return .ellipse }
        switch tool {
        case .pen: return .freehand
        case .line: return .line
        case .arrow: return .arrow
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .text, .eraser: return nil
        }
    }

    /// The shape came from the palette (⇧ while dragging then constrains it).
    public static func chosenByPalette(control: Bool, shift: Bool, tab: Bool) -> Bool { !control && !shift && !tab }
}

/// Pen width and text size changes, with the message shown at the limits.
public enum PenSize {
    public static func step(_ width: Int, by d: Int) -> (Int, String) {
        let r = DrawSettings.widthRange
        let n = min(max(width + d, r.lowerBound), r.upperBound)
        if n == r.lowerBound && d < 0 { return (n, Lf(L("Thinnest line (%d)"), n)) }
        if n == r.upperBound && d > 0 { return (n, Lf(L("Thickest line (%d)"), n)) }
        return (n, Lf(L("Line width %d"), n))
    }

    public static func stepText(_ size: Int, by d: Int) -> Int {
        let r = DrawSettings.textSizeRange
        return min(max(size + d, r.lowerBound), r.upperBound)
    }
}

/// Typing on the screen: left-aligned (T) or right-aligned (⇧T), Return for a new line, Backspace back across lines.
public struct TextEntry: Equatable, Sendable {
    public var origin: CGPoint
    public var rightAligned: Bool
    public var lines: [String] = [""]
    public var size: Double
    public var color: String
    public init(origin: CGPoint, rightAligned: Bool, size: Double, color: String) {
        self.origin = origin; self.rightAligned = rightAligned; self.size = size; self.color = color
    }

    public mutating func type(_ s: String) {
        for ch in s {
            if ch == "\r" || ch == "\n" { lines.append("") } else { lines[lines.count - 1].append(ch) }
        }
    }

    public mutating func backspace() {
        if lines[lines.count - 1].isEmpty { if lines.count > 1 { lines.removeLast() } } else { lines[lines.count - 1].removeLast() }
    }

    public var isEmpty: Bool { lines.allSatisfy(\.isEmpty) }

    public func item(id: Int, created: TimeInterval) -> DrawItem {
        var i = DrawItem(id: id, shape: .text, points: [origin], color: color, width: 0, created: created)
        var ls = lines
        while ls.last?.isEmpty == true && ls.count > 1 { ls.removeLast() }
        i.lines = ls
        i.textSize = size
        i.rightAligned = rightAligned
        return i
    }
}

/// Every key of drawing mode in one list: the "/" overlay and Settings show it, so keys are never a secret.
public enum DrawKeys {
    public static var list: [(keys: String, what: String)] {
        let colours = PenColor.allCases.map { String($0.key).uppercased() }.joined(separator: " ")
        return [
            (L("Drag"), L("Draw with the pen (or the tool chosen in the palette)")),
            (L("⇧ drag"), L("Straight line")),
            (L("⌃ drag"), L("Rectangle")),
            (L("⇥ drag"), L("Ellipse (hold Tab)")),
            (L("⌃⇧ drag"), L("Arrow")),
            (L("⌥ drag"), L("Filled rectangle or ellipse")),
            (L("⌘ drag or ⌘ click"), L("Select drawings (⌫ deletes them, ⌘C copies, ⌘V pastes)")),
            (L("⌃ (tap)"), L("Turn auto-erase on or off while drawing")),
            (colours, L("Pen colour: red, green, blue, orange, yellow, pink, white, black")),
            ("1 – 5 / 6", L("Favourite colours (Settings) / a random gradient pen")),
            (L("⇧ + colour"), L("Highlighter in that colour")),
            ("X / ⇧X", L("Blur pen / strong blur (on a still or zoomed screen)")),
            (L("[ ]  or  ⌃ scroll  or  ⌃↑ ⌃↓"), L("Thinner or thicker line")),
            (L("T / ⇧T"), L("Type text, left- or right-aligned; scroll or ↑ ↓ change its size")),
            ("⌘Z / ⌃Z", L("Undo (up to 50 steps)")),
            ("⇧⌘Z", L("Redo")),
            (L("E or ⌫"), L("Erase everything (undo brings it back)")),
            ("⌃W / ⌃K", L("White or black page (again: back to the screen)")),
            (L("Space"), L("Move the pointer to the centre of the screen")),
            ("⌘C / ⌘S", L("Copy or save the screen with the drawings")),
            ("⇧⌘C / ⇧⌘S", L("Drag an area first, then copy or save just that")),
            ("/", L("Show or hide this list")),
            (L("Right click"), L("Step back: typing, then drawing, then zoom")),
            ("⎋", L("Stop typing, or leave drawing")),
        ]
    }
}
