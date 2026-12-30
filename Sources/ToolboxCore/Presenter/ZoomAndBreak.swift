import CoreGraphics
import Foundation

/// Zoom on a still picture of the screen: which part shows, and how the level changes.
public enum ZoomMath {
    public static let minLevel = 1.0
    public static let maxLevel = 16.0
    /// Each wheel notch or ↑/↓ press multiplies or divides the level by this.
    public static let stepFactor = 1.25
    /// Zoom animations last this long and draw a frame every 10 ms.
    public static let animationSeconds = 0.25
    public static let frameInterval = 0.01

    /// The part of the screen (local points, top-left origin) shown at `level` with the pointer at `pointer`: the
    /// pointer's place across the screen picks the same place across the picture, so every corner can be reached by
    /// moving the pointer.
    public static func sourceRect(pointer: CGPoint, screen: CGSize, level: Double) -> CGRect {
        let l = max(minLevel, level)
        let w = screen.width / l, h = screen.height / l
        let fx = max(0, min(1, pointer.x / max(1, screen.width))), fy = max(0, min(1, pointer.y / max(1, screen.height)))
        return CGRect(x: (screen.width - w) * fx, y: (screen.height - h) * fy, width: w, height: h)
    }

    public static func step(_ level: Double, up: Bool) -> Double {
        let n = up ? level * stepFactor : level / stepFactor
        return min(max(n, minLevel), maxLevel)
    }

    /// The level shown `elapsed` seconds into an animation from `from` to `to` (eased).
    public static func animated(from: Double, to: Double, elapsed: Double, duration: Double = animationSeconds) -> Double {
        guard duration > 0 else { return to }
        let t = max(0, min(1, elapsed / duration))
        let e = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
        return from + (to - from) * e
    }

    /// The nearest offered starting level.
    public static func nearestInitial(_ v: Double) -> Double {
        ZoomSettings.levels.min { abs($0 - v) < abs($1 - v) } ?? 2
    }

    /// Maps a point on the zoomed view back to the screen picture.
    public static func toScreen(_ p: CGPoint, source: CGRect, view: CGSize) -> CGPoint {
        CGPoint(x: source.minX + p.x / max(1, view.width) * source.width, y: source.minY + p.y / max(1, view.height) * source.height)
    }
}

/// The break countdown. Times are seconds on a steady clock; nothing here reads the clock itself.
public struct BreakClock: Equatable, Sendable {
    public private(set) var endsAt: TimeInterval
    public init(minutes: Int, now: TimeInterval) { endsAt = now + Double(max(1, minutes)) * 60 }

    /// Seconds left (negative after zero).
    public func remaining(at t: TimeInterval) -> Double { endsAt - t }

    /// Whole seconds left, never below 0.
    public func secondsLeft(at t: TimeInterval) -> Int { max(0, Int(ceil(remaining(at: t) - 0.0001))) }

    public func isOver(at t: TimeInterval) -> Bool { remaining(at: t) <= 0 }

    /// ↑/↓ (or ⌃-scroll): whole minutes more or less; never below zero.
    public mutating func addMinutes(_ n: Int, at t: TimeInterval) {
        let left = Double(secondsLeft(at: t))
        endsAt = t + max(0, left + Double(n) * 60)
    }

    /// ←/→: ten seconds more or less, rounded to the nearest 10-second mark; never below zero.
    public mutating func addTenSeconds(_ n: Int, at t: TimeInterval) {
        let left = secondsLeft(at: t) + n * 10
        let target = Int((Double(left) / 10).rounded()) * 10
        endsAt = t + Double(max(0, target))
    }

    /// "9:59", "0:00", then "+0:12" for the overrun when that is shown (or "0:00" when not).
    public func text(at t: TimeInterval, showElapsed: Bool) -> String {
        let r = remaining(at: t)
        if r > 0 { return BreakClock.format(secondsLeft(at: t)) }
        guard showElapsed else { return "0:00" }
        let over = Int(floor(-r))
        return over == 0 ? "0:00" : "+" + BreakClock.format(over)
    }

    public static func format(_ s: Int) -> String {
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }
}

/// Where a block of `size` sits on a screen of `screen` size for a 3 × 3 position (local, top-left origin).
public enum GridPlacement {
    public static func frame(_ pos: GridPosition, size: CGSize, screen: CGSize, margin: Double = 48) -> CGRect {
        let x: Double, y: Double
        switch pos.column {
        case 0: x = margin
        case 1: x = (screen.width - size.width) / 2
        default: x = screen.width - size.width - margin
        }
        switch pos.row {
        case 0: y = margin
        case 1: y = (screen.height - size.height) / 2
        default: y = screen.height - size.height - margin
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

/// Presenter Tools' command-line and URL actions.
public enum PresenterCLI {
    public static let actions: [CLIAction] = [
        CLIAction("keys", arguments: "[on|off]", summary: L("Show typed keys on screen (or stop)")),
        CLIAction("draw", summary: L("Start drawing on the screen")),
        CLIAction("clear", summary: L("Remove drawings left on the screen")),
        CLIAction("zoom", arguments: "[level]", summary: L("Zoom into a still picture of the screen")),
        CLIAction("break", arguments: "[minutes]", summary: L("Start the break timer (default from Settings)")),
        CLIAction("stop", summary: L("End drawing, zoom and the break timer")),
        CLIAction("status", summary: L("What is showing now")),
    ]

    public enum ParseError: Error, Equatable, LocalizedError {
        case badSwitch(String), badMinutes(String), badLevel(String)
        public var errorDescription: String? {
            switch self {
            case .badSwitch(let s): return Lf(L("“%@” isn't on, off or toggle."), s)
            case .badMinutes(let s): return Lf(L("“%@” isn't a number of minutes from 1 to 99."), s)
            case .badLevel(let s): return Lf(L("“%@” isn't a zoom level from 1 to 16."), s)
            }
        }
    }

    /// nil = toggle.
    public static func switchValue(_ args: [String]) throws -> Bool? {
        guard let a = args.first?.lowercased() else { return nil }
        switch a {
        case "on", "true", "1", "start": return true
        case "off", "false", "0", "stop": return false
        case "toggle": return nil
        default: throw ParseError.badSwitch(a)
        }
    }

    public static func minutes(_ args: [String]) throws -> Int? {
        guard let a = args.first(where: { !$0.contains("=") }) ?? args.first(where: { $0.hasPrefix("minutes=") }).map({ String($0.dropFirst(8)) }) else { return nil }
        guard let m = Int(a), BreakSettings.minuteRange.contains(m) else { throw ParseError.badMinutes(a) }
        return m
    }

    public static func level(_ args: [String]) throws -> Double? {
        guard let a = args.first else { return nil }
        guard let v = Double(a.replacingOccurrences(of: "x", with: "")), v >= ZoomMath.minLevel, v <= ZoomMath.maxLevel else { throw ParseError.badLevel(a) }
        return v
    }
}
