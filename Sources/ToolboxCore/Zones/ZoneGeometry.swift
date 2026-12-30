import CoreGraphics
import Foundation

/// A display as the zone tools see it (frames in top-left global points).
public struct DisplayInfo: Codable, Hashable, Sendable {
    /// Stable id (the display's UUID).
    public var key: String
    /// 1-based, left to right.
    public var number: Int
    public var name: String
    public var frame: CGRect
    /// Usable area: without the menu bar and the Dock.
    public var visibleFrame: CGRect
    public var scale: Double
    public init(key: String, number: Int, name: String, frame: CGRect, visibleFrame: CGRect, scale: Double = 2) {
        self.key = key; self.number = number; self.name = name; self.frame = frame; self.visibleFrame = visibleFrame; self.scale = scale
    }
    public var isPortrait: Bool { frame.height > frame.width }
    public var pixelSize: (w: Int, h: Int) { (Int(frame.width * scale), Int(frame.height * scale)) }
    public var scalePercent: Int { Int((scale * 100).rounded()) }
}

public enum Direction: String, Codable, CaseIterable, Sendable {
    case left, right, up, down
    public var title: String {
        switch self { case .left: return L("Left"); case .right: return L("Right"); case .up: return L("Above"); case .down: return L("Below") }
    }
}

public enum Displays {
    /// Left to right, then top to bottom, numbered from 1.
    public static func numbered(_ list: [DisplayInfo]) -> [DisplayInfo] {
        list.sorted { $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
            .enumerated().map { i, d in var d = d; d.number = i + 1; d.name = displayName(d.name, number: i + 1); return d }
    }

    /// A display with no name of its own (a virtual or AirPlay display reported as " (AirPlay)") is called "Display
    /// N", keeping any "(…)" note: "Display 2 (AirPlay)". Run 2 showed "Layout for  (AirPlay)".
    public static func displayName(_ raw: String, number: Int) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return Lf(L("Display %d"), number) }
        if t.hasPrefix("(") { return Lf(L("Display %d"), number) + " " + t }
        return t
    }

    /// Converts between AppKit's bottom-left screen space and the top-left space (the same formula both ways).
    public static func flip(_ r: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func flip(_ p: CGPoint, mainHeight: CGFloat) -> CGPoint { CGPoint(x: p.x, y: mainHeight - p.y) }

    /// The display under a point, or the nearest one.
    public static func at(_ p: CGPoint, in list: [DisplayInfo]) -> DisplayInfo? {
        if let d = list.first(where: { $0.frame.contains(p) }) { return d }
        return list.min { distance(p, $0.frame) < distance(p, $1.frame) }
    }

    /// The display holding most of a rectangle.
    public static func holding(_ r: CGRect, in list: [DisplayInfo]) -> DisplayInfo? {
        let best = list.max { area($0.frame.intersection(r)) < area($1.frame.intersection(r)) }
        if let best, area(best.frame.intersection(r)) > 0 { return best }
        return at(CGPoint(x: r.midX, y: r.midY), in: list)
    }

    static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    public static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Zones may span displays only when every display has the same scale.
    public static func canSpan(_ list: [DisplayInfo]) -> Bool { Set(list.map(\.scale)).count <= 1 }

    /// One rectangle covering every display's usable area (zones spanning all displays).
    public static func combinedArea(_ list: [DisplayInfo]) -> CGRect {
        list.map(\.visibleFrame).reduce(CGRect.null) { $0.union($1) }
    }

    /// The display next to `d` in a direction (closest centre in that half-plane); `loop` wraps around in left/right
    /// order (left and up go backwards).
    public static func neighbour(of d: DisplayInfo, _ dir: Direction, in list: [DisplayInfo], loop: Bool) -> DisplayInfo? {
        let c = CGPoint(x: d.frame.midX, y: d.frame.midY)
        let others = list.filter { $0.key != d.key }
        let inDir = others.filter { o in
            switch dir {
            case .left: return o.frame.midX < c.x - 1
            case .right: return o.frame.midX > c.x + 1
            case .up: return o.frame.midY < c.y - 1
            case .down: return o.frame.midY > c.y + 1
            }
        }
        func score(_ o: DisplayInfo) -> CGFloat {
            let dx = o.frame.midX - c.x, dy = o.frame.midY - c.y
            let along = (dir == .left || dir == .right) ? abs(dx) : abs(dy)
            let across = (dir == .left || dir == .right) ? abs(dy) : abs(dx)
            return along + across * 2
        }
        if let best = inDir.min(by: { score($0) < score($1) }) { return best }
        guard loop, list.count > 1 else { return nil }
        let order = numbered(list)
        guard let i = order.firstIndex(where: { $0.key == d.key }) else { return nil }
        let forward = dir == .right || dir == .down
        return order[(i + (forward ? 1 : order.count - 1)) % order.count]
    }

    /// The next display in left-to-right order (wrapping).
    public static func next(after d: DisplayInfo, in list: [DisplayInfo], forward: Bool) -> DisplayInfo? {
        let order = numbered(list)
        guard order.count > 1, let i = order.firstIndex(where: { $0.key == d.key }) else { return nil }
        return order[(i + (forward ? 1 : order.count - 1)) % order.count]
    }

    /// Keeps a rectangle's share of the usable area when it moves to another display.
    public static func proportional(_ r: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
        let u = UnitRect.of(r, in: a)
        return u.scaled(to: b).roundedRect
    }

    /// Moves a rectangle to another area keeping its size where it fits, centred on the same relative spot.
    public static func keepSize(_ r: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
        let w = min(r.width, b.width), h = min(r.height, b.height)
        let cx = b.minX + (r.midX - a.minX) / max(1, a.width) * b.width
        let cy = b.minY + (r.midY - a.minY) / max(1, a.height) * b.height
        return clamp(CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h), in: b).roundedRect
    }

    /// Moves (not resizes) a rectangle so it lies inside an area as far as it can.
    public static func clamp(_ r: CGRect, in a: CGRect) -> CGRect {
        var o = r
        if o.width > a.width { o.size.width = a.width }
        if o.height > a.height { o.size.height = a.height }
        o.origin.x = min(max(o.minX, a.minX), a.maxX - o.width)
        o.origin.y = min(max(o.minY, a.minY), a.maxY - o.height)
        return o
    }
}

// MARK: - Zones on screen

/// Which zones a drop would fill, and the rectangle the window gets.
public struct ZoneHit: Equatable, Sendable {
    public var indices: [Int]
    public var rect: CGRect
    public init(indices: [Int], rect: CGRect) { self.indices = indices; self.rect = rect }
}

/// When zones overlap under the pointer.
public enum OverlapRule: String, Codable, CaseIterable, Sendable {
    case smallest, largest, split, closestCentre
    public var title: String {
        switch self {
        case .smallest: return L("Smallest zone by area")
        case .largest: return L("Largest zone by area")
        case .split: return L("Split the overlap into its own target")
        case .closestCentre: return L("Zone whose centre is closest to the pointer")
        }
    }
}

public enum ZoneMath {
    /// The zones of a layout on an area, with space around zones for grid-type layouts: outer edges get the full
    /// space, edges between zones half of it on each side.
    public static func rects(_ l: ZoneLayout, in area: CGRect) -> [CGRect] {
        rects(l.unitZones, spacing: l.effectiveSpacing, in: area)
    }

    public static func rects(_ zones: [UnitRect], spacing s: Double, in area: CGRect) -> [CGRect] {
        let eps = 1e-6
        return zones.map { u in
            let r = u.scaled(to: area)
            guard s != 0 else { return r.roundedRect }
            let left = u.x <= eps ? s : s / 2, right = u.maxX >= 1 - eps ? s : s / 2
            let top = u.y <= eps ? s : s / 2, bottom = u.maxY >= 1 - eps ? s : s / 2
            let out = CGRect(x: r.minX + left, y: r.minY + top, width: max(1, r.width - left - right), height: max(1, r.height - top - bottom))
            return CGRect(x: out.minX.rounded(), y: out.minY.rounded(), width: out.width.rounded(), height: out.height.rounded())
        }
    }

    /// The drop target under the pointer. Inside one zone and within `distance` of a touching neighbour: both
    /// (spanning). Inside several overlapping zones: the overlap rule decides.
    public static func hit(_ p: CGPoint, in rects: [CGRect], distance: Double, rule: OverlapRule) -> ZoneHit? {
        let inside = rects.indices.filter { rects[$0].contains(p) }
        if inside.count > 1 {
            switch rule {
            case .smallest:
                let i = inside.min { area(rects[$0]) < area(rects[$1]) }!
                return ZoneHit(indices: [i], rect: rects[i])
            case .largest:
                let i = inside.max { area(rects[$0]) < area(rects[$1]) }!
                return ZoneHit(indices: [i], rect: rects[i])
            case .closestCentre:
                let i = inside.min { dist(p, rects[$0]) < dist(p, rects[$1]) }!
                return ZoneHit(indices: [i], rect: rects[i])
            case .split:
                let r = inside.dropFirst().reduce(rects[inside[0]]) { $0.intersection(rects[$1]) }
                return ZoneHit(indices: inside.sorted(), rect: r)
            }
        }
        let d = CGFloat(distance)
        if let i = inside.first {
            // A neighbour within the highlight distance whose edge faces this zone: span both.
            let near = rects.indices.filter { j in
                j != i && rects[j].insetBy(dx: -d, dy: -d).contains(p) && touches(rects[i], rects[j], gap: d * 2 + 1)
            }
            if let j = near.min(by: { Displays.distance(p, rects[$0]) < Displays.distance(p, rects[$1]) }) {
                return ZoneHit(indices: [i, j].sorted(), rect: rects[i].union(rects[j]))
            }
            return ZoneHit(indices: [i], rect: rects[i])
        }
        // In the space between zones: the closest within the distance, two if both are.
        let near = rects.indices.filter { rects[$0].insetBy(dx: -d, dy: -d).contains(p) }
            .sorted { Displays.distance(p, rects[$0]) < Displays.distance(p, rects[$1]) }
        guard let first = near.first else { return nil }
        if near.count > 1, touches(rects[first], rects[near[1]], gap: d * 2 + 1) {
            return ZoneHit(indices: [first, near[1]].sorted(), rect: rects[first].union(rects[near[1]]))
        }
        return ZoneHit(indices: [first], rect: rects[first])
    }

    /// Several zones: every zone in the rectangle from the first zone to the one under the pointer, grown until it
    /// holds whole zones.
    public static func select(from anchor: [Int], to current: [Int], in rects: [CGRect]) -> ZoneHit {
        let ids = anchor + current
        guard !ids.isEmpty else { return ZoneHit(indices: [], rect: .null) }
        var box = ids.dropFirst().reduce(rects[ids[0]]) { $0.union(rects[$1]) }
        var chosen = Set(ids)
        while true {
            let more = rects.indices.filter { !chosen.contains($0) && overlapArea(rects[$0], box) > 1 }
            if more.isEmpty { break }
            for m in more { chosen.insert(m); box = box.union(rects[m]) }
        }
        return ZoneHit(indices: chosen.sorted(), rect: box)
    }

    /// The zones a window already fills (its frame equals one zone or the union of several), within a tolerance.
    public static func zones(filling frame: CGRect, in rects: [CGRect], tolerance: CGFloat = 12) -> [Int] {
        if let i = rects.indices.first(where: { near(rects[$0], frame, tolerance) }) { return [i] }
        let inside = rects.indices.filter { frame.insetBy(dx: -tolerance, dy: -tolerance).contains(rects[$0]) }
        guard !inside.isEmpty else { return [] }
        let u = inside.dropFirst().reduce(rects[inside[0]]) { $0.union(rects[$1]) }
        return near(u, frame, tolerance) ? inside : []
    }

    static func near(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= t && abs(a.minY - b.minY) <= t && abs(a.maxX - b.maxX) <= t && abs(a.maxY - b.maxY) <= t
    }

    static func area(_ r: CGRect) -> CGFloat { r.width * r.height }
    static func overlapArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b); return i.isNull ? 0 : i.width * i.height
    }
    static func dist(_ p: CGPoint, _ r: CGRect) -> CGFloat { hypot(p.x - r.midX, p.y - r.midY) }

    /// Two rectangles face each other across a gap no wider than `gap`, with some overlap along the shared side.
    static func touches(_ a: CGRect, _ b: CGRect, gap: CGFloat) -> Bool {
        let overlapX = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let overlapY = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        let hGap = max(b.minX - a.maxX, a.minX - b.maxX)
        let vGap = max(b.minY - a.maxY, a.minY - b.maxY)
        return (overlapY > 0 && hGap <= gap && hGap >= -gap) || (overlapX > 0 && vGap <= gap && vGap >= -gap)
    }

    // MARK: Keyboard

    public enum KeyboardMode: String, Codable, CaseIterable, Sendable {
        case zoneIndex, relative
        public var title: String { self == .zoneIndex ? L("Zone index (left and right go through the zones by number)") : L("Relative position (all four arrows go to the zone in that direction)") }
    }

    /// Zone index mode: the next or previous zone by number. A window in no zone goes to the first (right) or
    /// last (left) zone. Returns nil at the end of the list when `wrap` is off (the caller moves to the next display).
    public static func indexMove(current: [Int], count: Int, forward: Bool, wrap: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let pivot = forward ? current.max() : current.min() else { return forward ? 0 : count - 1 }
        let n = pivot + (forward ? 1 : -1)
        if n >= 0 && n < count { return n }
        return wrap ? (forward ? 0 : count - 1) : nil
    }

    /// Relative mode: the zone next to the window in a direction, among the zones it doesn't already cover.
    public static func neighbour(of frame: CGRect, _ dir: Direction, in rects: [CGRect], excluding: [Int]) -> Int? {
        let c = CGPoint(x: frame.midX, y: frame.midY)
        let candidates = rects.indices.filter { i in
            guard !excluding.contains(i) else { return false }
            let r = rects[i]
            switch dir {
            case .left: return r.midX < frame.minX + 1 || (r.maxX <= frame.minX + 4)
            case .right: return r.midX > frame.maxX - 1 || (r.minX >= frame.maxX - 4)
            case .up: return r.midY < frame.minY + 1 || (r.maxY <= frame.minY + 4)
            case .down: return r.midY > frame.maxY - 1 || (r.minY >= frame.maxY - 4)
            }
        }
        func score(_ i: Int) -> CGFloat {
            let r = rects[i]
            let horizontal = dir == .left || dir == .right
            let along = horizontal ? abs(r.midX - c.x) : abs(r.midY - c.y)
            // Prefer zones that overlap the window across the direction.
            let overlap = horizontal ? min(r.maxY, frame.maxY) - max(r.minY, frame.minY) : min(r.maxX, frame.maxX) - max(r.minX, frame.minX)
            let across = horizontal ? abs(r.midY - c.y) : abs(r.midX - c.x)
            return along + (overlap > 0 ? 0 : 10000) + across * 0.5
        }
        return candidates.min { score($0) < score($1) }
    }

    /// Grows a span over the next zone in a direction (repeated presses keep extending).
    public static func extend(_ current: [Int], _ dir: Direction, in rects: [CGRect]) -> ZoneHit? {
        guard !current.isEmpty else { return nil }
        let box = current.dropFirst().reduce(rects[current[0]]) { $0.union(rects[$1]) }
        guard let n = neighbour(of: box, dir, in: rects, excluding: current) else { return nil }
        return select(from: current, to: [n], in: rects)
    }
}

// MARK: - Editing grid layouts (zones that tile the area)

/// A line between zones in a grid layout that can be dragged.
public struct GridDivider: Equatable, Sendable {
    /// Vertical line (zones left and right of it) or horizontal (above and below).
    public var vertical: Bool
    public var position: Double
    public var start: Double, end: Double
    public var before: [Int], after: [Int]
}

public enum GridEdit {
    static let eps = 1e-6

    /// Splits a zone at a unit coordinate: a horizontal line (top and bottom parts) or vertical (left and right).
    /// Nil when either part would be smaller than the minimum.
    public static func split(_ zones: [UnitRect], _ i: Int, at pos: Double, vertical: Bool, minW: Double, minH: Double) -> [UnitRect]? {
        guard zones.indices.contains(i) else { return nil }
        let z = zones[i]
        var out = zones
        if vertical {
            guard pos - z.x >= minW - eps, z.maxX - pos >= minW - eps else { return nil }
            out[i] = UnitRect(z.x, z.y, pos - z.x, z.h).rounded
            out.insert(UnitRect(pos, z.y, z.maxX - pos, z.h).rounded, at: i + 1)
        } else {
            guard pos - z.y >= minH - eps, z.maxY - pos >= minH - eps else { return nil }
            out[i] = UnitRect(z.x, z.y, z.w, pos - z.y).rounded
            out.insert(UnitRect(z.x, pos, z.w, z.maxY - pos).rounded, at: i + 1)
        }
        return out
    }

    /// A split position pulled onto a nearby existing edge (so lines line up), within `threshold`.
    public static func snap(_ pos: Double, vertical: Bool, zones: [UnitRect], threshold: Double) -> (Double, snapped: Bool) {
        let edges = zones.flatMap { vertical ? [$0.x, $0.maxX] : [$0.y, $0.maxY] }.filter { $0 > eps && $0 < 1 - eps }
        if let e = edges.min(by: { abs($0 - pos) < abs($1 - pos) }), abs(e - pos) <= threshold { return (e, true) }
        return (pos, false)
    }

    /// Every divider: a run of zones on both sides of one line.
    public static func dividers(_ zones: [UnitRect]) -> [GridDivider] {
        var out: [GridDivider] = []
        for vertical in [true, false] {
            let positions = Set(zones.map { ($0.maxX * 10000).rounded() / 10000 }.filter { _ in vertical } +
                                zones.map { ($0.maxY * 10000).rounded() / 10000 }.filter { _ in !vertical })
                .filter { $0 > eps && $0 < 1 - eps }.sorted()
            for p in positions {
                let before = zones.indices.filter { abs((vertical ? zones[$0].maxX : zones[$0].maxY) - p) < 1e-4 }
                let after = zones.indices.filter { abs((vertical ? zones[$0].x : zones[$0].y) - p) < 1e-4 }
                // Group into runs that overlap along the line.
                var items = (before.map { ($0, true) } + after.map { ($0, false) }).map { (i, b) -> (Int, Bool, Double, Double) in
                    let z = zones[i]
                    return vertical ? (i, b, z.y, z.maxY) : (i, b, z.x, z.maxX)
                }
                items.sort { $0.2 < $1.2 }
                var groups: [[(Int, Bool, Double, Double)]] = []
                var curEnd = -1.0
                for it in items {
                    if let _ = groups.last, it.2 < curEnd - 1e-4 { groups[groups.count - 1].append(it); curEnd = max(curEnd, it.3) }
                    else { groups.append([it]); curEnd = it.3 }
                }
                for g in groups {
                    let b = g.filter { $0.1 }.map(\.0), a = g.filter { !$0.1 }.map(\.0)
                    guard !b.isEmpty, !a.isEmpty else { continue }
                    out.append(GridDivider(vertical: vertical, position: p, start: g.map(\.2).min()!, end: g.map(\.3).max()!, before: b.sorted(), after: a.sorted()))
                }
            }
        }
        return out
    }

    /// Moves a divider, stopping where a zone on either side would get smaller than the minimum.
    /// Returns the zones and whether it hit the limit.
    public static func move(_ zones: [UnitRect], _ d: GridDivider, to raw: Double, minW: Double, minH: Double) -> ([UnitRect], clamped: Bool) {
        let minSize = d.vertical ? minW : minH
        let lo = d.before.map { d.vertical ? zones[$0].x : zones[$0].y }.max()! + minSize
        let hi = d.after.map { d.vertical ? zones[$0].maxX : zones[$0].maxY }.min()! - minSize
        guard lo <= hi else { return (zones, true) }
        let pos = min(max(raw, lo), hi)
        var out = zones
        for i in d.before {
            if d.vertical { out[i].w = pos - out[i].x } else { out[i].h = pos - out[i].y }
            out[i] = out[i].rounded
        }
        for i in d.after {
            if d.vertical { let e = out[i].maxX; out[i].x = pos; out[i].w = e - pos } else { let e = out[i].maxY; out[i].y = pos; out[i].h = e - pos }
            out[i] = out[i].rounded
        }
        return (out, pos != raw)
    }

    /// The selection grown to the smallest rectangle made of whole zones.
    public static func grow(_ zones: [UnitRect], _ selected: Set<Int>) -> Set<Int> {
        guard let first = selected.first else { return [] }
        var chosen = selected
        var box = chosen.reduce(zones[first]) { $0.union(zones[$1]) }
        while true {
            let more = zones.indices.filter { !chosen.contains($0) && zones[$0].intersects(box) }
            if more.isEmpty { return chosen }
            for m in more { chosen.insert(m); box = box.union(zones[m]) }
        }
    }

    /// Merges the selected zones (grown to whole zones) into one. Returns the zones and the merged zone's index.
    public static func merge(_ zones: [UnitRect], _ selected: Set<Int>) -> ([UnitRect], Int)? {
        let all = grow(zones, selected)
        guard all.count > 1, let first = all.min() else { return nil }
        let box = all.reduce(zones[first]) { $0.union(zones[$1]) }.rounded
        var out: [UnitRect] = []
        var mergedIndex = 0
        for (i, z) in zones.enumerated() {
            if i == first { mergedIndex = out.count; out.append(box) } else if !all.contains(i) { out.append(z) }
        }
        return (out, mergedIndex)
    }

    /// Deleting a divider merges the zones on both sides.
    public static func remove(_ zones: [UnitRect], _ d: GridDivider) -> [UnitRect]? {
        merge(zones, Set(d.before + d.after))?.0
    }

    /// The zone at a unit point.
    public static func zone(at x: Double, _ y: Double, in zones: [UnitRect]) -> Int? {
        zones.indices.first { x >= zones[$0].x && x < zones[$0].maxX && y >= zones[$0].y && y < zones[$0].maxY }
    }

    /// The zones cover the area once, without gaps or overlaps (checked before saving a grid layout).
    public static func tiles(_ zones: [UnitRect]) -> Bool {
        let total = zones.reduce(0) { $0 + $1.area }
        guard abs(total - 1) < 1e-3 else { return false }
        for i in zones.indices { for j in zones.indices where j > i { if zones[i].intersects(zones[j], eps: 1e-4) { return false } } }
        return true
    }
}

// MARK: - Editing canvas layouts (free zones, in points)

public enum CanvasEdit {
    /// A canvas starts with this zone.
    public static let firstZone = UnitRect(0.1, 0.1, 0.4, 0.4)
    /// The smallest canvas zone in points.
    public static let minSize = CGSize(width: 64, height: 72)

    /// A new zone: 40 % of the width and height, cascaded from the last one.
    public static func added(_ zones: [CGRect], area: CGRect) -> CGRect {
        let w = (area.width * 0.4).rounded(), h = (area.height * 0.4).rounded()
        let step: CGFloat = 32
        let n = CGFloat(zones.count % 8)
        let r = CGRect(x: area.minX + 40 + n * step, y: area.minY + 40 + n * step, width: w, height: h)
        return Displays.clamp(r, in: area)
    }

    public enum Edge: Hashable, Sendable { case left, right, top, bottom }

    /// Pulls a value onto the nearest target within the threshold.
    public static func snap(_ v: CGFloat, to targets: [CGFloat], threshold: CGFloat) -> (CGFloat, Bool) {
        guard let t = targets.min(by: { abs($0 - v) < abs($1 - v) }), abs(t - v) <= threshold else { return (v, false) }
        return (t, true)
    }

    /// Moves a zone, kept inside the area, with its edges pulled onto other zones' and the area's edges.
    public static func move(_ zones: [CGRect], _ i: Int, to proposed: CGRect, area: CGRect, magnet: CGFloat = 10) -> (CGRect, snapped: Bool) {
        var r = Displays.clamp(proposed, in: area)
        let others = zones.indices.filter { $0 != i }.map { zones[$0] }
        let xs = others.flatMap { [$0.minX, $0.maxX] } + [area.minX, area.maxX]
        let ys = others.flatMap { [$0.minY, $0.maxY] } + [area.minY, area.maxY]
        var snapped = false
        let (l, sl) = snap(r.minX, to: xs, threshold: magnet), (rr, sr) = snap(r.maxX, to: xs, threshold: magnet)
        if sl && (!sr || abs(l - r.minX) <= abs(rr - r.maxX)) { r.origin.x = l; snapped = true } else if sr { r.origin.x = rr - r.width; snapped = true }
        let (t, st) = snap(r.minY, to: ys, threshold: magnet), (b, sb) = snap(r.maxY, to: ys, threshold: magnet)
        if st && (!sb || abs(t - r.minY) <= abs(b - r.maxY)) { r.origin.y = t; snapped = true } else if sb { r.origin.y = b - r.height; snapped = true }
        return (Displays.clamp(r, in: area), snapped)
    }

    /// Resizes a zone by dragging some of its edges to a point, never below the minimum size, edges magnetic.
    public static func resize(_ zones: [CGRect], _ i: Int, edges: Set<Edge>, to p: CGPoint, area: CGRect, magnet: CGFloat = 10) -> (CGRect, snapped: Bool) {
        var r = zones[i]
        let others = zones.indices.filter { $0 != i }.map { zones[$0] }
        let xs = others.flatMap { [$0.minX, $0.maxX] } + [area.minX, area.maxX]
        let ys = others.flatMap { [$0.minY, $0.maxY] } + [area.minY, area.maxY]
        var snapped = false
        func sx(_ v: CGFloat) -> CGFloat { let (o, s) = snap(v, to: xs, threshold: magnet); if s { snapped = true }; return o }
        func sy(_ v: CGFloat) -> CGFloat { let (o, s) = snap(v, to: ys, threshold: magnet); if s { snapped = true }; return o }
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        if edges.contains(.left) { minX = min(max(area.minX, sx(p.x)), maxX - minSize.width) }
        if edges.contains(.right) { maxX = max(min(area.maxX, sx(p.x)), minX + minSize.width) }
        if edges.contains(.top) { minY = min(max(area.minY, sy(p.y)), maxY - minSize.height) }
        if edges.contains(.bottom) { maxY = max(min(area.maxY, sy(p.y)), minY + minSize.height) }
        r = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        return (r, snapped)
    }

    /// Keyboard: arrows move 10 points (1 with ⌥); ⇧-arrows resize 10 points (2 with ⌥).
    public static func nudge(_ r: CGRect, _ dir: Direction, resize: Bool, fine: Bool, area: CGRect) -> CGRect {
        let step: CGFloat = resize ? (fine ? 2 : 10) : (fine ? 1 : 10)
        var o = r
        if resize {
            switch dir {
            case .left: o.size.width = max(minSize.width, o.width - step)
            case .right: o.size.width = min(area.maxX - o.minX, o.width + step)
            case .up: o.size.height = max(minSize.height, o.height - step)
            case .down: o.size.height = min(area.maxY - o.minY, o.height + step)
            }
            return o
        }
        switch dir {
        case .left: o.origin.x -= step
        case .right: o.origin.x += step
        case .up: o.origin.y -= step
        case .down: o.origin.y += step
        }
        return Displays.clamp(o, in: area)
    }
}

extension CGRect {
    /// Origin and size rounded to whole points (keeps the size, unlike `integral`).
    public var roundedRect: CGRect {
        CGRect(x: minX.rounded(), y: minY.rounded(), width: width.rounded(), height: height.rounded())
    }
}
