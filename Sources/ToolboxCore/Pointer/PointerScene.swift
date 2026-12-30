import CoreGraphics
import Foundation

/// A click the highlighter shows: where, which button, when it went down and up.
public struct ClickMark: Equatable, Sendable {
    public var point: CGPoint
    public var secondary: Bool
    public var down: TimeInterval
    public var up: TimeInterval?
    public init(point: CGPoint, secondary: Bool, down: TimeInterval, up: TimeInterval? = nil) {
        self.point = point; self.secondary = secondary; self.down = down; self.up = up
    }
}

/// Everything the pointer overlay shows at one moment (filled by the app; drawn per display).
public struct PointerEffects: Equatable, Sendable {
    public var pointer: CGPoint
    /// Find My Pointer started at this time.
    public var findStarted: TimeInterval?
    public var highlighterOn = false
    public var marks: [ClickMark] = []
    public var haloOn = false
    /// The halo is shown (false while hidden for idleness, or between clicks with "only on click").
    public var haloVisible = true
    public var lastClick: TimeInterval?
    public var spotlightOn = false
    public var crosshairsOn = false
    /// Crosshairs shown briefly after a right-click release (highlighter option).
    public var crosshairsFlashUntil: TimeInterval?
    public var gliding: GlidingCursor?
    public init(pointer: CGPoint) { self.pointer = pointer }

    /// Whether anything is drawn (the overlay panels are hidden otherwise).
    public func isEmpty(_ s: PointerSettings, now: TimeInterval) -> Bool {
        findStarted == nil && marks.isEmpty && !(haloOn && haloVisible) && !spotlightOn && !crosshairsOn
            && (crosshairsFlashUntil ?? 0) <= now && (gliding?.phase ?? .idle) == .idle
            && !(highlighterOn && HexColor.alpha(s.highlighter.alwaysColor) > 0 && s.highlighter.style != .ripple)
    }

    /// Whether something changes by itself over time (so the overlay redraws on a timer, not only on movement).
    public func isAnimating(now: TimeInterval) -> Bool {
        findStarted != nil || !marks.isEmpty || (lastClick.map { now - $0 < 0.4 } ?? false)
            || (crosshairsFlashUntil ?? 0) > now || (gliding?.phase ?? .idle) != .idle
    }

    /// Drops marks that have faded out.
    public mutating func prune(_ s: HighlighterSettings, now: TimeInterval) {
        marks.removeAll { m in
            guard let up = m.up else { return false }
            if s.style == .ripple { return EffectCurves.rippleLook(down: m.down, up: up, now: now, s) == nil }
            return EffectCurves.fade(sinceRelease: now - up, delayMs: s.fadeDelayMs, fadeMs: s.fadeMs) <= 0
        }
    }
}

public enum PointerScene {
    /// The shapes for one display (global top-left points), back to front.
    public static func shapes(_ e: PointerEffects, _ s: PointerSettings, display: CGRect, now: TimeInterval, reduceMotion: Bool) -> [OverlayShape] {
        var out: [OverlayShape] = []
        let p = e.pointer
        // Darkened screens with a bright area.
        if let f = e.findStarted {
            let r = EffectCurves.findRadius(age: now - f, s.find, reduceMotion: reduceMotion)
            let hole = OverlayShape.circle(p, r)
            out.append(OverlayShape(.dim, rect: hole, color: HexColor.rgb(s.find.backgroundColor), alpha: HexColor.alpha(s.find.backgroundColor)))
            let spot = HexColor.alpha(s.find.spotlightColor)
            if spot > 0 { out.append(OverlayShape(.fill, rect: hole, color: HexColor.rgb(s.find.spotlightColor), alpha: spot)) }
        } else if e.spotlightOn {
            let size = Double(s.spotlight.size)
            let hole = CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size)
            out.append(OverlayShape(.dim, rect: hole, shape: s.spotlight.shape == .ring ? .circle : s.spotlight.shape, color: "#000000", alpha: s.spotlight.dim))
        }
        let h = s.highlighter
        if e.highlighterOn {
            // Always-on highlight (Spotlight and Circle styles).
            let always = HexColor.alpha(h.alwaysColor)
            if always > 0 && h.style != .ripple && e.marks.allSatisfy({ $0.up != nil }) {
                out.append(OverlayShape(.fill, rect: OverlayShape.circle(p, Double(h.radius)), color: HexColor.rgb(h.alwaysColor), alpha: always))
            }
            for m in e.marks {
                let colour = m.secondary ? h.secondaryColor : h.primaryColor
                let at = (m.up == nil && h.followWhileHeld) ? p : m.point
                switch h.style {
                case .ripple:
                    switch EffectCurves.rippleLook(down: m.down, up: m.up, now: now, h) {
                    case .ripple(let radius, let alpha):
                        out.append(OverlayShape(.stroke, rect: OverlayShape.circle(at, radius), color: HexColor.rgb(colour), alpha: alpha, lineWidth: 4))
                    case .ring(let radius, let alpha):
                        out.append(OverlayShape(.stroke, rect: OverlayShape.circle(at, radius), color: HexColor.rgb(colour), alpha: alpha, lineWidth: 4, glow: true))
                    case nil: break
                    }
                case .circle:
                    let a = HexColor.alpha(colour) * EffectCurves.fade(sinceRelease: m.up.map { now - $0 }, delayMs: h.fadeDelayMs, fadeMs: h.fadeMs)
                    out.append(OverlayShape(.fill, rect: OverlayShape.circle(at, Double(h.radius)), color: HexColor.rgb(colour), alpha: a))
                case .spotlight:
                    let a = 0.5 * EffectCurves.fade(sinceRelease: m.up.map { now - $0 }, delayMs: h.fadeDelayMs, fadeMs: h.fadeMs)
                    out.insert(OverlayShape(.dim, rect: OverlayShape.circle(at, Double(h.radius)), color: "#000000", alpha: a), at: 0)
                    out.append(OverlayShape(.fill, rect: OverlayShape.circle(at, Double(h.radius)), color: HexColor.rgb(colour),
                                            alpha: HexColor.alpha(colour) * a))
                }
            }
        }
        if e.haloOn && e.haloVisible {
            let hs = s.halo
            var size = Double(hs.size)
            if hs.pulseOnClick, let c = e.lastClick, now - c < 0.4 { size *= 1 + 0.35 * sin((now - c) / 0.4 * .pi) }
            let r = CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size)
            if hs.shape != .ring { out.append(OverlayShape(.fill, rect: r, shape: hs.shape, color: HexColor.rgb(hs.color), alpha: hs.opacity, glow: hs.glow)) }
            if hs.border != .none || hs.shape == .ring {
                out.append(OverlayShape(.stroke, rect: r, shape: hs.shape == .ring ? .circle : hs.shape, color: HexColor.rgb(hs.border == .none ? hs.color : hs.borderColor),
                                        alpha: hs.shape == .ring ? max(hs.opacity, 0.6) : 1, lineWidth: Double(max(1, hs.shape == .ring ? hs.borderWidth * 2 : hs.borderWidth)),
                                        dashed: hs.border == .dashed, glow: hs.glow))
            }
        }
        if (e.crosshairsOn || (e.crosshairsFlashUntil ?? 0) > now) && display.contains(p) {
            out += CrosshairGeometry.shapes(p, display: display, s.crosshairs)
        }
        if let g = e.gliding, g.phase != .idle {
            let colour = HexColor.rgb(s.gliding.color)
            if g.showsVertical && g.x >= display.minX && g.x < display.maxX {
                out.append(OverlayShape(.rect, rect: CGRect(x: g.x - 1.5, y: g.area.minY, width: 3, height: g.area.height), color: colour, alpha: 0.9))
            }
            if g.showsHorizontal {
                out.append(OverlayShape(.rect, rect: CGRect(x: g.area.minX, y: g.y - 1.5, width: g.area.width, height: 3), color: colour, alpha: 0.9))
            }
        }
        // Dims cover every display; the rest only where they fall.
        return out.filter { $0.kind == .dim || ($0.rect?.intersects(display) ?? true) }
    }
}
