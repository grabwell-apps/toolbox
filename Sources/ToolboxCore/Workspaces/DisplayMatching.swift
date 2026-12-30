import CoreGraphics
import Foundation

/// How close the current displays are to a saved set of displays.
public enum SetupQuality: Int, Comparable, Sendable {
    /// Nothing in common.
    case different = 0
    /// Same number of displays, but not recognisably the same ones.
    case sameCount = 1
    /// Every saved display has a look-alike now (same name and size), arrangement may differ.
    case similar = 2
    /// The same displays (same ids), arranged or sized differently.
    case sameDisplays = 3
    /// Same displays, same resolutions and arrangement.
    case exact = 4
    public static func < (a: SetupQuality, b: SetupQuality) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .different: return L("Different displays")
        case .sameCount: return L("Same number of displays")
        case .similar: return L("Displays like the saved ones")
        case .sameDisplays: return L("The saved displays, arranged differently")
        case .exact: return L("The saved displays")
        }
    }
}

/// Display setups: a key for each, names, loose matching between a saved setup and the current one, and moving
/// window frames from a saved display to the display it matches now.
public enum DisplaySetup {
    /// Same displays, same resolutions, same arrangement → same key.
    public static func key(_ list: [DisplayInfo]) -> String {
        list.map { d in "\(d.key)@\(Int(d.frame.minX)),\(Int(d.frame.minY)),\(Int(d.frame.width))x\(Int(d.frame.height))" }
            .sorted().joined(separator: "|")
    }

    public static func defaultName(_ list: [DisplayInfo]) -> String {
        list.count == 1 ? L("1 Display") : Lf(L("%d Displays"), list.count)
    }

    /// "1920×1080 (at 0, 0) (main display)" per display.
    public static func describe(_ d: DisplayInfo) -> String {
        var s = Lf(L("%@ %d×%d (at %d, %d)"), d.name, Int(d.frame.width), Int(d.frame.height), Int(d.frame.minX), Int(d.frame.minY))
        if isMain(d) { s += " " + L("(main display)") }
        return s
    }

    public static func summary(_ list: [DisplayInfo]) -> String {
        list.map { "\($0.name) \(Int($0.frame.width))×\(Int($0.frame.height))" }.joined(separator: ", ")
    }

    /// The main display holds the menu bar and sits at 0, 0.
    public static func isMain(_ d: DisplayInfo) -> Bool { d.frame.origin == .zero }
    public static func main(_ list: [DisplayInfo]) -> DisplayInfo? { list.first(where: isMain) ?? list.first }

    static func looksAlike(_ a: DisplayInfo, _ b: DisplayInfo) -> Bool { a.name == b.name && a.frame.size == b.frame.size }

    public static func identicalPairs(_ list: [DisplayInfo]) -> [(String, String)] {
        var out: [(String, String)] = []
        for i in list.indices { for j in list.indices where j > i && looksAlike(list[i], list[j]) { out.append((list[i].key, list[j].key)) } }
        return out
    }

    public static func quality(saved: [DisplayInfo], current: [DisplayInfo]) -> SetupQuality {
        guard !saved.isEmpty, !current.isEmpty else { return .different }
        if key(saved) == key(current) { return .exact }
        let savedKeys = Set(saved.map(\.key)), currentKeys = Set(current.map(\.key))
        if savedKeys == currentKeys { return .sameDisplays }
        if saved.count == current.count {
            let m = match(saved: saved, current: current)
            if saved.allSatisfy({ s in m[s.key].map { looksAlike(s, $0) || $0.key == s.key } ?? false }) { return .similar }
            return .sameCount
        }
        return .different
    }

    /// Which current display stands for each saved display. The same display id wins; then look-alikes by name and
    /// size, placed on the same side (so identical monitors keep their left/right places even when their ids change);
    /// then the same size; then the same side. Saved displays with no partner are left out.
    public static func match(saved: [DisplayInfo], current: [DisplayInfo]) -> [String: DisplayInfo] {
        var out: [String: DisplayInfo] = [:]
        var free = current
        for s in saved {
            if let i = free.firstIndex(where: { $0.key == s.key }) { out[s.key] = free.remove(at: i) }
        }
        let rest = saved.filter { out[$0.key] == nil }
        guard !rest.isEmpty, !free.isEmpty else { return out }
        let savedOrder = Displays.numbered(saved), currentOrder = Displays.numbered(current)
        func rank(_ d: DisplayInfo, in order: [DisplayInfo]) -> Double {
            let i = Double(order.firstIndex { $0.key == d.key } ?? 0)
            return order.count > 1 ? i / Double(order.count - 1) : 0
        }
        func score(_ s: DisplayInfo, _ c: DisplayInfo) -> Double {
            var v = 0.0
            if s.name == c.name { v += 4 }
            if s.frame.size == c.frame.size { v += 4 } else if abs(s.frame.width / max(1, s.frame.height) - c.frame.width / max(1, c.frame.height)) < 0.05 { v += 1 }
            if s.scale == c.scale { v += 0.5 }
            if isMain(s) == isMain(c) { v += 1 }
            v += 2 * (1 - abs(rank(s, in: savedOrder) - rank(c, in: currentOrder)))
            return v
        }
        var pairs: [(String, Int, Double)] = []
        for s in rest { for (j, c) in free.enumerated() { pairs.append((s.key, j, score(s, c))) } }
        pairs.sort { $0.2 > $1.2 }
        var taken: Set<Int> = []
        for (sk, j, v) in pairs where out[sk] == nil && !taken.contains(j) && v >= 2 {
            out[sk] = free[j]
            taken.insert(j)
        }
        return out
    }

    /// Where windows of a saved display go when it has no partner: the current display on the same side, else the
    /// main one.
    public static func fallback(for s: DisplayInfo, saved: [DisplayInfo], current: [DisplayInfo]) -> DisplayInfo? {
        guard let main = main(current) else { return nil }
        guard let savedMain = self.main(saved), current.count > 1 else { return main }
        let dx = s.frame.midX - savedMain.frame.midX, dy = s.frame.midY - savedMain.frame.midY
        let others = current.filter { $0.key != main.key }
        let sameSide = others.min { a, b in
            func off(_ d: DisplayInfo) -> CGFloat {
                let ox = d.frame.midX - main.frame.midX, oy = d.frame.midY - main.frame.midY
                return hypot(ox - dx, oy - dy)
            }
            return off(a) < off(b)
        }
        if s.key == savedMain.key { return main }
        return sameSide ?? main
    }

    /// A saved frame on its display, moved to the display that stands for it now: the same size and place when the
    /// usable areas are the same size, otherwise the same share of the usable area (gaps between windows scale too).
    /// Always kept inside the usable area.
    public static func map(_ frame: CGRect, from s: DisplayInfo, to c: DisplayInfo) -> CGRect {
        let a = s.visibleFrame, b = c.visibleFrame
        let r: CGRect
        if a.size == b.size {
            r = frame.offsetBy(dx: b.minX - a.minX, dy: b.minY - a.minY)
        } else {
            r = Displays.proportional(frame, from: a, to: b)
        }
        return Displays.clamp(r, in: b).roundedRect
    }

    /// New origins (top-left) for the current displays so they are arranged as saved; nil unless the same number of
    /// displays is connected at the same resolutions.
    public static func arrangement(toMatch saved: [DisplayInfo], current: [DisplayInfo]) -> [String: CGPoint]? {
        guard saved.count == current.count, saved.count > 1 else { return nil }
        let m = match(saved: saved, current: current)
        guard m.count == saved.count, saved.allSatisfy({ s in m[s.key]?.frame.size == s.frame.size }) else { return nil }
        var out: [String: CGPoint] = [:]
        for s in saved { out[m[s.key]!.key] = s.frame.origin }
        return out
    }
}
