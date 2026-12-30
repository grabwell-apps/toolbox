import CoreGraphics
import Foundation

// Presenter round B: favourite colours and the gradient pen, selecting drawings, copying and pasting them, the
// crop area for copy and save, and the auto-erase toggle while drawing.

public enum PenFavourites {
    public static let defaults = ["#FF2D2D", "#FFE01A", "#22C55E", "#2F7BFF", "#FFFFFF"]

    /// The favourite on key 1–5 (nil for other keys or an empty slot).
    public static func colour(forKey ch: Character, in list: [String]) -> String? {
        guard let n = ch.wholeNumberValue, (1...5).contains(n), n <= list.count else { return nil }
        let hex = list[n - 1]
        return hex.isEmpty ? nil : hex
    }

    /// Two bright colours far apart on the colour wheel (key 6), from a random hue.
    public static func gradient(hue: Double) -> (String, String) {
        let h = hue - floor(hue)
        return (hex(h, 0.85, 1), hex((h + 0.42).truncatingRemainder(dividingBy: 1), 0.85, 1))
    }

    public static func hex(_ h: Double, _ s: Double, _ v: Double) -> String {
        let i = Int(h * 6) % 6, f = h * 6 - floor(h * 6)
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        let (r, g, b): (Double, Double, Double)
        switch i {
        case 0: (r, g, b) = (v, t, p)
        case 1: (r, g, b) = (q, v, p)
        case 2: (r, g, b) = (p, v, t)
        case 3: (r, g, b) = (p, q, v)
        case 4: (r, g, b) = (t, p, v)
        default: (r, g, b) = (v, p, q)
        }
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    public static func isHex(_ s: String) -> Bool {
        s.count == 7 && s.hasPrefix("#") && s.dropFirst().allSatisfy(\.isHexDigit)
    }
}

public enum DrawSelection {
    /// Items touched by a selection rectangle (bounds overlap).
    public static func ids(in rect: CGRect, items: [DrawItem]) -> Set<Int> {
        Set(items.filter { !$0.bounds.isNull && $0.bounds.intersects(rect) }.map(\.id))
    }
    /// ⌘ click: the item under the point is added to or taken out of the selection; empty space clears it.
    public static func click(_ p: CGPoint, items: [DrawItem], selection: Set<Int>) -> Set<Int> {
        guard let hit = items.last(where: { $0.hit(p) }) else { return [] }
        var s = selection
        if s.contains(hit.id) { s.remove(hit.id) } else { s.insert(hit.id) }
        return s
    }
    public static func bounds(_ ids: Set<Int>, items: [DrawItem]) -> CGRect {
        items.filter { ids.contains($0.id) }.map(\.bounds).reduce(CGRect.null) { $0.union($1) }
    }
    /// Pasted drawings land 20 points down and right when copies would sit exactly on top of what's there.
    public static func pasteOffset(_ pasted: [DrawItem], existing: [DrawItem]) -> CGPoint {
        let here = Set(existing.map { $0.points.first.map { "\($0.x),\($0.y)" } ?? "" })
        return pasted.contains { here.contains($0.points.first.map { "\($0.x),\($0.y)" } ?? "") } ? CGPoint(x: 20, y: 20) : .zero
    }
}

/// Drawings on the clipboard (our own type, JSON), so they can be pasted into another drawing session.
public enum AnnotationClipboard {
    public static let type = "app.grabwell.toolbox.drawings"
    public static func encode(_ items: [DrawItem]) -> Data? { try? JSONEncoder().encode(items) }
    public static func decode(_ d: Data?) -> [DrawItem] { d.flatMap { try? JSONDecoder().decode([DrawItem].self, from: $0) } ?? [] }
}

/// ⌃ tapped alone while drawing turns auto-erase on or off for this session.
public enum AutoEraseToggle {
    public static func next(current: AutoErase, setting: AutoErase) -> AutoErase {
        if current != .never { return .never }
        return setting == .never ? .afterSeconds : setting
    }
    /// A tap: ⌃ went down and up within this time with nothing else in between.
    public static let tapSeconds = 0.4
}

/// The crop area of ⇧⌘C / ⇧⌘S in pixels of a picture `scale` times the view.
public enum CropArea {
    public static func pixels(_ r: CGRect, scale: Double, limit: CGSize) -> CGRect? {
        let px = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale).integral
            .intersection(CGRect(origin: .zero, size: CGSize(width: limit.width, height: limit.height)))
        return px.isNull || px.width < 2 || px.height < 2 ? nil : px
    }
}
