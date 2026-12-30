import CoreGraphics
import Foundation

/// "#RRGGBB" or "#RRGGBBAA" colours: alpha and the colour without it.
public enum HexColor {
    public static func digits(_ hex: String) -> String {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        return s.uppercased()
    }
    /// 0–1 (1 when the colour has no alpha).
    public static func alpha(_ hex: String) -> Double {
        let d = digits(hex)
        guard d.count == 8, let v = UInt8(d.suffix(2), radix: 16) else { return 1 }
        return Double(v) / 255
    }
    public static func rgb(_ hex: String) -> String { "#" + digits(hex).prefix(6) }
    public static func with(_ hex: String, alpha: Double) -> String {
        rgb(hex) + String(format: "%02X", Int((min(1, max(0, alpha)) * 255).rounded()))
    }
}

/// Two presses of the same modifier key in quick succession (Find My Pointer's double ⌃). Any other key or click in
/// between starts over. The pointer must stay still between the presses (a ⌃-drag or ⌃-scroll isn't a double press),
/// and presses closer together than `minimumGap` (key bounce) don't count.
public struct DoublePressDetector: Sendable {
    public var interval: TimeInterval
    /// How far the pointer may move between the presses.
    public static let stillDistance = 3.0
    private var lastDown: TimeInterval?
    private var lastPoint: CGPoint?
    public init(interval: TimeInterval) { self.interval = interval }

    /// Presses closer than this are a bounce, not a double press.
    public var minimumGap: TimeInterval { min(0.05, interval / 5) }

    /// The watched key went down (`matches`) or another modifier changed. Returns true on the second press.
    public mutating func keyDown(matches: Bool, commandHeld: Bool, requireCommand: Bool, at t: TimeInterval, point: CGPoint? = nil) -> Bool {
        guard matches, !requireCommand || commandHeld else { interrupt(); return false }
        if let l = lastDown {
            let gap = t - l
            let still = bothPoints(lastPoint, point).map { hypot($0.x - $1.x, $0.y - $1.y) <= DoublePressDetector.stillDistance } ?? true
            if gap < minimumGap { return false }
            if gap <= interval && still { interrupt(); return true }
        }
        lastDown = t
        lastPoint = point
        return false
    }
    /// The pointer moved: too far since the first press starts over.
    public mutating func moved(to p: CGPoint) {
        guard let l = lastPoint else { return }
        if hypot(l.x - p.x, l.y - p.y) > DoublePressDetector.stillDistance { interrupt() }
    }
    public mutating func interrupt() { lastDown = nil; lastPoint = nil }
}

private func bothPoints(_ a: CGPoint?, _ b: CGPoint?) -> (CGPoint, CGPoint)? {
    guard let a, let b else { return nil }
    return (a, b)
}

/// A quick back-and-forth shake of the mouse.
public struct ShakeDetector: Sendable {
    public var minDistance: Double
    public var interval: TimeInterval
    /// Percent: the path must be this many times (÷100) the size of the area it covered.
    public var sensitivity: Double
    private var points: [(p: CGPoint, t: TimeInterval)] = []
    public init(minDistance: Double, interval: TimeInterval, sensitivity: Double) {
        self.minDistance = minDistance; self.interval = interval; self.sensitivity = sensitivity
    }

    public mutating func move(to p: CGPoint, at t: TimeInterval) -> Bool {
        points.append((p, t))
        points.removeAll { t - $0.t > interval }
        guard points.count >= 4 else { return false }
        var path = 0.0
        var minX = points[0].p.x, maxX = minX, minY = points[0].p.y, maxY = minY
        for i in 1..<points.count {
            path += hypot(points[i].p.x - points[i - 1].p.x, points[i].p.y - points[i - 1].p.y)
            minX = min(minX, points[i].p.x); maxX = max(maxX, points[i].p.x)
            minY = min(minY, points[i].p.y); maxY = max(maxY, points[i].p.y)
        }
        let extent = max(1, hypot(maxX - minX, maxY - minY))
        if path >= minDistance && path >= extent * sensitivity / 100 { points = []; return true }
        return false
    }
    public mutating func reset() { points = [] }
}

/// One thing to draw on the pointer overlay, in global top-left points.
public struct OverlayShape: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case dim, fill, stroke, rect }
    public var kind: Kind
    /// The shape's bounds (for `dim`, the bright hole; nil hole = all dimmed).
    public var rect: CGRect?
    public var shape: HaloShape
    public var color: String
    public var alpha: Double
    public var lineWidth: Double
    public var dashed: Bool
    public var glow: Bool
    public init(_ kind: Kind, rect: CGRect?, shape: HaloShape = .circle, color: String, alpha: Double, lineWidth: Double = 0,
                dashed: Bool = false, glow: Bool = false) {
        self.kind = kind; self.rect = rect; self.shape = shape; self.color = color; self.alpha = alpha
        self.lineWidth = lineWidth; self.dashed = dashed; self.glow = glow
    }
    public static func circle(_ c: CGPoint, _ r: Double) -> CGRect { CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2) }
}

/// Crosshairs: the lines (and their borders) through the pointer on one display.
public enum CrosshairGeometry {
    public static func shapes(_ p: CGPoint, display: CGRect, _ s: CrosshairsSettings) -> [OverlayShape] {
        let t = Double(max(1, s.thickness)), g = Double(max(0, s.gap)), b = Double(max(0, s.borderSize))
        var lines: [CGRect] = []
        if s.orientation.vertical {
            let top = s.fixedLength ? max(display.minY, p.y - g - Double(s.length)) : display.minY
            let bottom = s.fixedLength ? min(display.maxY, p.y + g + Double(s.length)) : display.maxY
            lines.append(CGRect(x: p.x - t / 2, y: top, width: t, height: max(0, p.y - g - top)))
            lines.append(CGRect(x: p.x - t / 2, y: p.y + g, width: t, height: max(0, bottom - p.y - g)))
        }
        if s.orientation.horizontal {
            let left = s.fixedLength ? max(display.minX, p.x - g - Double(s.length)) : display.minX
            let right = s.fixedLength ? min(display.maxX, p.x + g + Double(s.length)) : display.maxX
            lines.append(CGRect(x: left, y: p.y - t / 2, width: max(0, p.x - g - left), height: t))
            lines.append(CGRect(x: p.x + g, y: p.y - t / 2, width: max(0, right - p.x - g), height: t))
        }
        lines = lines.filter { $0.width > 0 && $0.height > 0 }
        var out: [OverlayShape] = []
        if b > 0 { out += lines.map { OverlayShape(.rect, rect: $0.insetBy(dx: -b, dy: -b), color: s.borderColor, alpha: s.opacity) } }
        out += lines.map { OverlayShape(.rect, rect: $0, color: s.color, alpha: s.opacity) }
        return out
    }
}

/// Timing curves for the effects.
public enum EffectCurves {
    /// Find My Pointer's spotlight radius: starts `zoom` times bigger and shrinks to the radius (no animation when the
    /// system asks for reduced motion).
    public static func findRadius(age: TimeInterval, _ s: FindSettings, reduceMotion: Bool) -> Double {
        let r = Double(s.radius)
        guard !reduceMotion, s.animationMs > 0 else { return r }
        let p = min(1, age * 1000 / Double(s.animationMs))
        let ease = 1 - pow(1 - p, 3)
        return r * (Double(max(1, s.zoom)) - Double(max(1, s.zoom) - 1) * ease)
    }

    /// Opacity factor of a click mark: full while held and during the delay, then fading out.
    public static func fade(sinceRelease: TimeInterval?, delayMs: Int, fadeMs: Int) -> Double {
        guard let t = sinceRelease else { return 1 }
        let ms = t * 1000
        if ms <= Double(delayMs) { return 1 }
        guard fadeMs > 0 else { return 0 }
        return max(0, 1 - (ms - Double(delayMs)) / Double(fadeMs))
    }

    /// A ripple: radius grows to the size while it fades out.
    public static func ripple(age: TimeInterval, _ s: HighlighterSettings) -> (radius: Double, alpha: Double)? {
        let p = age * 1000 / Double(max(1, s.rippleMs))
        guard p < 1 else { return nil }
        return (Double(s.rippleSize) * (0.2 + 0.8 * p), min(1, s.rippleIntensity) * (1 - p))
    }

    /// A press held at least this long shows a ring (with a glow) until it's released, instead of one ripple.
    public static let holdThreshold: TimeInterval = 0.18

    public enum RippleLook: Equatable, Sendable {
        /// One ripple growing and fading.
        case ripple(radius: Double, alpha: Double)
        /// The held ring (full size, with glow); `alpha` falls after release.
        case ring(radius: Double, alpha: Double)
    }

    /// What a click mark looks like in the Ripple style: a short press is one ripple; a hold of 180 ms or more is a
    /// glowing ring while held, fading out over the ripple time after release. Nil when it has gone.
    public static func rippleLook(down: TimeInterval, up: TimeInterval?, now: TimeInterval, _ s: HighlighterSettings) -> RippleLook? {
        let held = (up ?? now) - down
        if held < holdThreshold {
            return ripple(age: now - down, s).map { .ripple(radius: $0.radius, alpha: $0.alpha) }
        }
        let full = min(1, s.rippleIntensity)
        guard let up else { return .ring(radius: Double(s.rippleSize), alpha: full) }
        let p = (now - up) * 1000 / Double(max(1, s.rippleMs))
        guard p < 1 else { return nil }
        return .ring(radius: Double(s.rippleSize), alpha: full * (1 - p))
    }
}

/// Pointer Wrap: leaving an outer edge of the desktop brings the pointer back at the opposite outer edge of the same
/// row or column. An edge with another display within `innerGap` points beyond it counts as inner (displays arranged
/// with a small gap between them don't wrap).
public enum WrapMath {
    public static let innerGap = 50.0

    /// `p` is where the pointer is (macOS keeps it on screen), `delta` the movement that pushed it outwards.
    public static func wrap(_ p: CGPoint, delta: CGVector, displays: [CGRect], orientation: LineOrientation) -> CGPoint? {
        guard let here = displays.first(where: { $0.insetBy(dx: -1, dy: -1).contains(p) }) else { return nil }
        /// Another display lies within the gap beyond this edge, level with the pointer.
        func near(_ strip: CGRect) -> Bool { displays.contains { $0 != here && $0.intersects(strip) } }
        let edge = 1.5, g = innerGap
        if orientation.horizontal {
            let row = displays.filter { p.y >= $0.minY && p.y < $0.maxY }
            if delta.dx < 0 && p.x <= here.minX + edge && !near(CGRect(x: here.minX - g, y: p.y, width: g, height: 1)) {
                let far = row.max { $0.maxX < $1.maxX } ?? here
                return CGPoint(x: far.maxX - 2, y: p.y)
            }
            if delta.dx > 0 && p.x >= here.maxX - edge && !near(CGRect(x: here.maxX, y: p.y, width: g, height: 1)) {
                let far = row.min { $0.minX < $1.minX } ?? here
                return CGPoint(x: far.minX + 1, y: p.y)
            }
        }
        if orientation.vertical {
            let column = displays.filter { p.x >= $0.minX && p.x < $0.maxX }
            if delta.dy < 0 && p.y <= here.minY + edge && !near(CGRect(x: p.x, y: here.minY - g, width: 1, height: g)) {
                let far = column.max { $0.maxY < $1.maxY } ?? here
                return CGPoint(x: p.x, y: far.maxY - 2)
            }
            if delta.dy > 0 && p.y >= here.maxY - edge && !near(CGRect(x: p.x, y: here.maxY, width: 1, height: g)) {
                let far = column.min { $0.minY < $1.minY } ?? here
                return CGPoint(x: p.x, y: far.minY + 1)
            }
        }
        return nil
    }
}

/// After a wrap, no new wrap until the pointer has moved `distance` points from where it landed (so it doesn't bounce
/// back and forth at the edge).
public struct WrapGuard: Equatable, Sendable {
    public static let distance = 50.0
    private var landed: CGPoint?
    public init() {}
    public mutating func mayWrap(at p: CGPoint) -> Bool {
        guard let l = landed else { return true }
        if hypot(p.x - l.x, p.y - l.y) >= WrapGuard.distance { landed = nil; return true }
        return false
    }
    public mutating func wrapped(to p: CGPoint) { landed = p }
    public mutating func reset() { landed = nil }
}

/// Pointer Jump's preview: every display drawn small, as arranged.
public struct JumpLayout: Equatable, Sendable {
    public var displays: [DisplayInfo]
    public var scale: Double
    /// Size of the whole preview (with padding).
    public var size: CGSize
    /// Each display's thumbnail inside the preview (top-left origin), in `displays` order.
    public var thumbnails: [CGRect]
    public var union: CGRect
    public var padding: Double

    /// Fits the arrangement into the maximum size and a share of the screen it opens on.
    public init(displays: [DisplayInfo], maxWidth: Int, maxHeight: Int, screen: CGRect, look: JumpLook) {
        self.displays = displays
        padding = Double(look.padding + look.borderWidth)
        union = displays.reduce(CGRect.null) { $0.union($1.frame) }
        let maxW = Double(max(JumpSettings.minSize.w, min(maxWidth, Int(screen.width * 0.9)))) - padding * 2
        let maxH = Double(max(JumpSettings.minSize.h, min(maxHeight, Int(screen.height * 0.9)))) - padding * 2
        let u = union.isNull ? CGRect(x: 0, y: 0, width: 1, height: 1) : union
        scale = min(maxW / u.width, maxH / u.height, 0.5)
        let pad = padding, sc = scale, half = Double(look.spacing) / 2
        thumbnails = displays.map { d in
            CGRect(x: pad + (d.frame.minX - u.minX) * sc, y: pad + (d.frame.minY - u.minY) * sc,
                   width: d.frame.width * sc, height: d.frame.height * sc).insetBy(dx: half, dy: half)
        }
        size = CGSize(width: u.width * scale + padding * 2, height: u.height * scale + padding * 2)
    }

    /// Where a click in the preview sends the pointer (nil = between the thumbnails).
    public func target(for p: CGPoint) -> CGPoint? {
        guard let i = thumbnails.firstIndex(where: { $0.contains(p) }) else { return nil }
        let t = thumbnails[i], f = displays[i].frame
        let x = f.minX + (p.x - t.minX) / t.width * f.width
        let y = f.minY + (p.y - t.minY) / t.height * f.height
        return CGPoint(x: min(max(x, f.minX), f.maxX - 1), y: min(max(y, f.minY), f.maxY - 1))
    }

    public func centre(of index: Int) -> CGPoint? {
        guard displays.indices.contains(index) else { return nil }
        return CGPoint(x: displays[index].frame.midX, y: displays[index].frame.midY)
    }

    /// Keys: 1–9 a display, ←/→ cycle, Home/End first/last, P the main display. Returns the display index chosen.
    public enum Key: Equatable, Sendable { case digit(Int), next, previous, first, last, main }
    public func choose(_ key: Key, current: Int) -> Int? {
        guard !displays.isEmpty else { return nil }
        let n = displays.count
        switch key {
        case .digit(let d): return (1...n).contains(d) ? d - 1 : nil
        case .next: return (current + 1) % n
        case .previous: return (current - 1 + n) % n
        case .first: return 0
        case .last: return n - 1
        case .main: return displays.firstIndex { $0.frame.origin == .zero } ?? 0
        }
    }
}

/// The gliding cursor: a line sweeps across the display, presses slow it and fix it, the fifth press clicks where the
/// two lines cross. It starts at the left edge (the pointer's place at mid-height); a sweep that reaches the far edge
/// starts again from the near edge at full speed.
public struct GlidingCursor: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case idle, xFast, xSlow, yFast, ySlow }
    public private(set) var phase = Phase.idle
    public private(set) var x: Double = 0
    public private(set) var y: Double = 0
    public var area: CGRect
    public init(area: CGRect) { self.area = area }

    /// Returns the point to click on the fifth press.
    public mutating func press() -> CGPoint? {
        switch phase {
        case .idle: phase = .xFast; x = area.minX; y = area.midY
        case .xFast: phase = .xSlow
        case .xSlow: phase = .yFast; y = area.minY
        case .yFast: phase = .ySlow
        case .ySlow: phase = .idle; return CGPoint(x: x, y: y)
        }
        return nil
    }
    public mutating func cancel() { phase = .idle }

    /// Moves the sweeping line: speeds are tenths of points per millisecond (25 = 250 points a second).
    public mutating func tick(_ dt: TimeInterval, speed: Int, slowSpeed: Int) {
        let fast = Double(speed) * 10 * dt, slow = Double(slowSpeed) * 10 * dt
        switch phase {
        case .xFast, .xSlow:
            x += phase == .xFast ? fast : slow
            if x >= area.maxX - 1 { x = area.minX; phase = .xFast }
        case .yFast, .ySlow:
            y += phase == .yFast ? fast : slow
            if y >= area.maxY - 1 { y = area.minY; phase = .yFast }
        case .idle: break
        }
    }
    public var showsVertical: Bool { phase != .idle }
    public var showsHorizontal: Bool { phase == .yFast || phase == .ySlow }
}
