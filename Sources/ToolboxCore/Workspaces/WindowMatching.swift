import CoreGraphics
import Foundation

/// An open window as the planners see it (the app turns Accessibility windows into these).
public struct OpenWindow: Hashable, Sendable {
    public var key: String
    public var bundleID: String
    public var appName: String
    public var appPath: String
    public var title: String
    public var frame: CGRect
    public var isMinimized: Bool
    public var isFullScreen: Bool
    public var isStandard: Bool
    public var canMove: Bool
    /// Front-to-back position (0 = front); unknown windows go last.
    public var order: Int
    public init(key: String, bundleID: String, appName: String, appPath: String = "", title: String, frame: CGRect,
                isMinimized: Bool = false, isFullScreen: Bool = false, isStandard: Bool = true, canMove: Bool = true, order: Int = 0) {
        self.key = key; self.bundleID = bundleID; self.appName = appName; self.appPath = appPath; self.title = title
        self.frame = frame; self.isMinimized = isMinimized; self.isFullScreen = isFullScreen; self.isStandard = isStandard
        self.canMove = canMove; self.order = order
    }
}

/// Which windows a capture records.
public enum Capture {
    public struct Skipped: Hashable, Sendable {
        public var appName: String
        public var reason: String
        public init(appName: String, reason: String) { self.appName = appName; self.reason = reason }
    }

    /// Each visible app window with a non-zero size and a normal frame, from an app we can identify; dialogs and
    /// panels, ignored apps and (unless asked) minimised windows are left out. A full-screen window we can see is
    /// recorded as full screen on its display (it is put back into full screen).
    public static func windows(_ open: [OpenWindow], displays: [DisplayInfo], includeMinimized: Bool,
                               ignored: (String) -> Bool) -> (set: WindowSet, skipped: [Skipped]) {
        var out: [SavedWindow] = []
        var skipped: [Skipped] = []
        for w in open.sorted(by: { $0.order < $1.order }) {
            if w.bundleID.isEmpty { skipped.append(Skipped(appName: w.appName, reason: L("the app can't be identified"))); continue }
            if ignored(w.bundleID) { continue }
            if !w.isStandard { continue }
            if w.isMinimized && !includeMinimized { continue }
            if w.frame.width < 1 || w.frame.height < 1 { continue }
            let d = Displays.holding(w.frame, in: displays)
            var state = WindowState.normal
            var frame = w.frame
            if w.isFullScreen { state = .fullScreen; if let d { frame = d.frame } }
            else if w.isMinimized { state = .minimized }
            else if let d, isFilling(w.frame, d.visibleFrame) { state = .maximized }
            out.append(SavedWindow(bundleID: w.bundleID, appName: w.appName, appPath: w.appPath, title: w.title,
                                   displayKey: d?.key ?? "", frame: frame.roundedRect, state: state, order: out.count))
        }
        var set = WindowSet(displays: displays, windows: out)
        set.renumber()
        return (set, skipped)
    }

    /// Fills the usable area (within a few points): saved as "fill the display".
    public static func isFilling(_ r: CGRect, _ area: CGRect) -> Bool {
        abs(r.minX - area.minX) <= 4 && abs(r.minY - area.minY) <= 4 && abs(r.width - area.width) <= 8 && abs(r.height - area.height) <= 8
    }
}

/// Where one open window goes.
public struct WindowTarget: Hashable, Sendable {
    public var windowKey: String
    public var savedID: String
    public var frame: CGRect
    public var state: WindowState
    public var displayKey: String
    /// The saved display isn't connected: placed on another one, scaled.
    public var adapted: Bool
}

/// A saved window that wasn't matched to an open one, and why.
public struct Unmatched: Hashable, Sendable {
    public var savedID: String
    public var label: String
    public var appName: String
    public var reason: Reason
    public enum Reason: String, Sendable {
        case appNotOpen, windowNotFound, fullScreen, refused, ignored
        public var title: String {
            switch self {
            case .appNotOpen: return L("the app isn't open")
            case .windowNotFound: return L("no matching window on this Space (closed, or on another Space)")
            case .fullScreen: return L("it is in full screen (left as it is)")
            case .refused: return L("the app didn't let it move")
            case .ignored: return L("the app is on the ignore list")
            }
        }
    }
}

public struct RestorePlan: Sendable {
    public var targets: [WindowTarget]
    public var unmatched: [Unmatched]
    /// Saved displays with no partner now (their windows were adapted to another display).
    public var missingDisplays: [String]
}

/// Pairs saved windows with open windows and works out each frame on today's displays.
public enum WindowMatcher {
    /// Title likeness from 0 to 1 (shared words, ignoring case and counters like "(2)").
    public static func similarity(_ a: String, _ b: String) -> Double {
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 1 && Int($0) == nil })
        }
        let wa = words(a), wb = words(b)
        if wa.isEmpty && wb.isEmpty { return a == b ? 1 : 0 }
        let inter = wa.intersection(wb).count, union = wa.union(wb).count
        return union == 0 ? 0 : Double(inter) / Double(union)
    }

    public static func patternMatches(_ pattern: String, _ title: String) -> Bool {
        guard !pattern.isEmpty, let re = try? NSRegularExpression(pattern: pattern) else { return false }
        return re.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
    }

    public static func isValidPattern(_ pattern: String) -> Bool { pattern.isEmpty || (try? NSRegularExpression(pattern: pattern)) != nil }

    /// How well an open window fits a saved one of the same app (0 = not at all).
    static func score(_ s: SavedWindow, _ o: OpenWindow, rankInApp: Int, appWindows: Int, savedInApp: Int) -> Double {
        if s.links.contains(o.title) { return 100 }
        let pattern = patternMatches(s.titlePattern, o.title)
        if s.patternOnly { return pattern ? 80 : 0 }
        if !s.title.isEmpty && s.title == o.title { return 90 }
        if pattern { return 80 }
        let sim = similarity(s.title, o.title)
        if sim >= 0.5 { return 40 + sim * 30 }
        // Titles change (documents, web pages): fall back to the window's place among the app's windows.
        if savedInApp == 1 && appWindows == 1 { return 30 }
        return rankInApp + 1 == s.number ? 20 : 10 - min(9, Double(abs(rankInApp + 1 - s.number)))
    }

    /// Saved ↔ open pairs by app and title. A saved window with a title pattern also takes every other open window
    /// whose title matches (one saved window can serve several open ones).
    public static func pairByApp(_ saved: [SavedWindow], _ open: [OpenWindow]) -> [(SavedWindow, OpenWindow)] {
        var pairs: [(Double, Int, Int)] = []
        for (i, s) in saved.enumerated() where !s.isAnyApp {
            let appWindows = open.enumerated().filter { $0.element.bundleID == s.bundleID }.sorted { $0.element.order < $1.element.order }
            let savedInApp = saved.filter { $0.bundleID == s.bundleID }.count
            for (rank, (j, o)) in appWindows.enumerated() {
                let v = score(s, o, rankInApp: rank, appWindows: appWindows.count, savedInApp: savedInApp)
                if v > 0 { pairs.append((v, i, j)) }
            }
        }
        pairs.sort { $0.0 != $1.0 ? $0.0 > $1.0 : ($0.1, $0.2) < ($1.1, $1.2) }
        var usedS: Set<Int> = [], usedO: Set<Int> = []
        var out: [(SavedWindow, OpenWindow)] = []
        for (_, i, j) in pairs where !usedS.contains(i) && !usedO.contains(j) {
            usedS.insert(i); usedO.insert(j)
            out.append((saved[i], open[j]))
        }
        for (i, s) in saved.enumerated() where !s.titlePattern.isEmpty {
            for (j, o) in open.enumerated() where !usedO.contains(j) && o.bundleID == s.bundleID && patternMatches(s.titlePattern, o.title) {
                usedO.insert(j)
                _ = i
                out.append((s, o))
            }
        }
        return out
    }

    /// Any-app slots (saved windows in slot order) filled by open windows.
    public static func pairSlots(_ saved: [SavedWindow], _ open: [OpenWindow], mode: SlotMode, frames: [String: CGRect]) -> [(SavedWindow, OpenWindow)] {
        let slots = saved.sorted { $0.number < $1.number }
        let front = open.sorted { $0.order < $1.order }
        func centre(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
        func dist(_ s: SavedWindow, _ o: OpenWindow) -> CGFloat {
            let a = centre(frames[s.id] ?? s.frame), b = centre(o.frame)
            return hypot(a.x - b.x, a.y - b.y)
        }
        switch mode {
        case .byApp: return pairByApp(saved, open)
        case .frontmost: return Array(zip(slots, front))
        case .nearestFrontmost:
            var free = slots
            var out: [(SavedWindow, OpenWindow)] = []
            for o in front.prefix(slots.count) {
                guard let k = free.indices.min(by: { dist(free[$0], o) < dist(free[$1], o) }) else { break }
                out.append((free.remove(at: k), o))
            }
            return out
        case .nearest:
            var all: [(CGFloat, Int, Int)] = []
            for (i, s) in slots.enumerated() { for (j, o) in open.enumerated() { all.append((dist(s, o), i, j)) } }
            all.sort { $0.0 < $1.0 }
            var usedS: Set<Int> = [], usedO: Set<Int> = []
            var out: [(SavedWindow, OpenWindow)] = []
            for (_, i, j) in all where !usedS.contains(i) && !usedO.contains(j) {
                usedS.insert(i); usedO.insert(j)
                out.append((slots[i], open[j]))
            }
            return out
        }
    }

    /// Where a saved window goes on today's displays.
    public static func targetFrame(_ s: SavedWindow, set: WindowSet, mapping: [String: DisplayInfo], current: [DisplayInfo],
                                   activeDisplay: DisplayInfo? = nil) -> (frame: CGRect, display: DisplayInfo, adapted: Bool)? {
        let saved = set.display(s.displayKey) ?? DisplaySetup.main(set.displays)
        var target: DisplayInfo?
        var adapted = false
        if let active = activeDisplay { target = active; adapted = saved?.key != active.key }
        else if let saved, let m = mapping[saved.key] { target = m }
        else if let saved { target = DisplaySetup.fallback(for: saved, saved: set.displays, current: current); adapted = true }
        else { target = DisplaySetup.main(current); adapted = true }
        guard let t = target else { return nil }
        let from = saved ?? t
        let frame: CGRect
        switch s.state {
        case .maximized: frame = t.visibleFrame
        case .fullScreen: frame = t.frame
        case .normal, .minimized: frame = DisplaySetup.map(s.frame, from: from, to: t)
        }
        return (frame, t, adapted)
    }

    /// The restore plan: which open window goes where, and what couldn't be matched.
    public static func plan(_ set: WindowSet, open: [OpenWindow], current: [DisplayInfo], mode: SlotMode = .byApp,
                            onlyApp: String? = nil, activeDisplay: DisplayInfo? = nil, ignored: (String) -> Bool = { _ in false }) -> RestorePlan {
        let mapping = DisplaySetup.match(saved: set.displays, current: current)
        var saved = set.included
        if let b = onlyApp { saved = saved.filter { $0.bundleID == b } }
        var unmatched: [Unmatched] = []
        let usable = open.filter { o in !ignored(o.bundleID) }
        for s in saved where !s.isAnyApp && ignored(s.bundleID) {
            unmatched.append(Unmatched(savedID: s.id, label: s.displayLabel, appName: s.appName, reason: .ignored))
        }
        saved.removeAll { !$0.isAnyApp && ignored($0.bundleID) }
        // Full-screen windows only take part for apps with a window saved in full screen (else they're left alone).
        let fullScreenApps = Set(saved.filter { $0.state == .fullScreen }.map(\.bundleID))
        let candidates = usable.filter { $0.isStandard && (!$0.isFullScreen || fullScreenApps.contains($0.bundleID)) }
        var frames: [String: CGRect] = [:]
        var info: [String: (CGRect, DisplayInfo, Bool)] = [:]
        for s in saved {
            if let t = targetFrame(s, set: set, mapping: mapping, current: current, activeDisplay: activeDisplay) {
                info[s.id] = t
                frames[s.id] = t.0
            }
        }
        let pairs = mode == .byApp ? pairByApp(saved, candidates) : pairSlots(saved, candidates.filter { !$0.isMinimized }, mode: mode, frames: frames)
        var targets: [WindowTarget] = []
        var matched: Set<String> = []
        for (s, o) in pairs {
            guard let t = info[s.id] else { continue }
            matched.insert(s.id)
            if o.isFullScreen && s.state != .fullScreen {
                unmatched.append(Unmatched(savedID: s.id, label: s.displayLabel, appName: s.appName, reason: .fullScreen))
                continue
            }
            if !o.canMove && !(o.isFullScreen && s.state == .fullScreen) {
                unmatched.append(Unmatched(savedID: s.id, label: s.displayLabel, appName: s.appName, reason: .refused))
                continue
            }
            targets.append(WindowTarget(windowKey: o.key, savedID: s.id, frame: t.0, state: s.state, displayKey: t.1.key, adapted: t.2))
        }
        for s in saved where !matched.contains(s.id) {
            if s.isAnyApp { continue }
            let appOpen = open.contains { $0.bundleID == s.bundleID }
            let fullScreen = open.contains { $0.bundleID == s.bundleID && $0.isFullScreen }
            unmatched.append(Unmatched(savedID: s.id, label: s.displayLabel, appName: s.appName,
                                       reason: !appOpen ? .appNotOpen : fullScreen ? .fullScreen : .windowNotFound))
        }
        let missing = set.displays.filter { mapping[$0.key] == nil }.map(\.key)
        return RestorePlan(targets: targets, unmatched: unmatched, missingDisplays: missing)
    }

    /// Frames close enough to count as placed (apps round sizes and keep their own limits).
    public static func isPlaced(_ actual: CGRect?, _ wanted: CGRect, tolerance: CGFloat = 12) -> Bool {
        guard let a = actual else { return false }
        return abs(a.minX - wanted.minX) <= tolerance && abs(a.minY - wanted.minY) <= tolerance
            && abs(a.width - wanted.width) <= tolerance * 4 && abs(a.height - wanted.height) <= tolerance * 4
    }
}

/// One app's step in a workspace launch.
public struct LaunchStep: Hashable, Sendable {
    public enum Action: String, Hashable, Sendable {
        /// An open window of the app is moved into place.
        case arrange
        /// The app is opened (or asked for a window) and its new window is placed.
        case launch
        /// The app is removed from the workspace or ignored.
        case skip
    }
    public var savedID: String
    public var bundleID: String
    public var appName: String
    public var appPath: String
    public var action: Action
    /// The open window to move (arrange).
    public var windowKey: String?
    public var frame: CGRect
    public var state: WindowState
    public var displayKey: String
    public var adapted: Bool
    public var arguments: [String]
    public var openItem: String
}

public enum LaunchPlanner {
    /// The steps of a launch in the saved order. With `moveExisting`, apps already open get their nearest window
    /// moved (closest first) and only apps without a free window are launched. Without `launchApps` nothing is
    /// launched (a saved layout applied to the open windows).
    public static func plan(_ w: Workspace, set: WindowSet, open: [OpenWindow], current: [DisplayInfo],
                            activeDisplay: DisplayInfo? = nil, ignored: (String) -> Bool = { _ in false }) -> (steps: [LaunchStep], missingDisplays: [String]) {
        let mapping = DisplaySetup.match(saved: set.displays, current: current)
        if w.matching.isAnyApp {
            let plan = WindowMatcher.plan(set, open: open, current: current, mode: w.matching,
                                          activeDisplay: w.onActiveDisplay && set.displays.count == 1 ? activeDisplay : nil, ignored: ignored)
            let steps = plan.targets.map { t -> LaunchStep in
                let o = open.first { $0.key == t.windowKey }
                return LaunchStep(savedID: t.savedID, bundleID: o?.bundleID ?? "", appName: o?.appName ?? "", appPath: o?.appPath ?? "",
                                  action: .arrange, windowKey: t.windowKey, frame: t.frame, state: t.state, displayKey: t.displayKey,
                                  adapted: t.adapted, arguments: [], openItem: "")
            }
            return (steps, plan.missingDisplays)
        }
        var free = open.filter { !$0.isFullScreen && $0.isStandard && $0.canMove }
        var steps: [LaunchStep] = []
        let ordered = set.windows.sorted { $0.order < $1.order }
        // Title matches first, so a document window goes to its own place.
        var reserved: [String: String] = [:]
        if w.moveExisting {
            for (s, o) in WindowMatcher.pairByApp(ordered.filter { $0.included && !ignored($0.bundleID) }, free) where reserved[s.id] == nil {
                if WindowMatcher.score(s, o, rankInApp: 0, appWindows: 2, savedInApp: 2) >= 40 { reserved[s.id] = o.key }
            }
            free.removeAll { reserved.values.contains($0.key) }
        }
        for s in ordered {
            guard let t = WindowMatcher.targetFrame(s, set: set, mapping: mapping, current: current) else { continue }
            var step = LaunchStep(savedID: s.id, bundleID: s.bundleID, appName: s.appName, appPath: s.appPath, action: .launch,
                                  windowKey: nil, frame: t.frame, state: s.state, displayKey: t.display.key, adapted: t.adapted,
                                  arguments: s.argumentList, openItem: s.openItem)
            if !s.included || ignored(s.bundleID) { step.action = .skip; steps.append(step); continue }
            if w.moveExisting {
                if let k = reserved[s.id] {
                    step.action = .arrange; step.windowKey = k
                } else if let k = free.filter({ $0.bundleID == s.bundleID })
                            .min(by: { hypot($0.frame.midX - t.frame.midX, $0.frame.midY - t.frame.midY) < hypot($1.frame.midX - t.frame.midX, $1.frame.midY - t.frame.midY) }) {
                    step.action = .arrange; step.windowKey = k.key
                    free.removeAll { $0.key == k.key }
                }
            }
            if step.action == .launch && !w.launchApps { step.action = .skip }
            steps.append(step)
        }
        let missing = set.displays.filter { d in mapping[d.key] == nil && set.included.contains { $0.displayKey == d.key } }.map(\.key)
        return (steps, missing)
    }
}

/// Saved layouts ↔ single window actions (Window Zones' custom actions).
public enum LayoutActions {
    /// One window as a Move & Resize action, in % of its display.
    public static func extract(_ w: SavedWindow, in set: WindowSet) -> CustomAction {
        let d = set.display(w.displayKey) ?? DisplaySetup.main(set.displays)
        var a = CustomAction(name: w.isAnyApp ? w.name(numbered: true) : "\(w.appName) – \(w.displayLabel)", kind: .moveResize)
        if let d { a.rect = UnitRect.of(w.frame, in: d.visibleFrame).rounded }
        return a
    }

    public static func extractAll(_ set: WindowSet, name: String) -> CustomAction {
        var folder = CustomAction(name: name, kind: .folder)
        folder.children = set.included.filter { $0.state != .minimized }.map { extract($0, in: set) }
        return folder
    }

    /// Move & Resize actions become numbered slots of an any-app workspace on one display.
    public static func compile(_ actions: [CustomAction], on d: DisplayInfo, name: String) -> Workspace? {
        let places = actions.filter { $0.kind == .moveResize }
        guard !places.isEmpty else { return nil }
        let windows = places.enumerated().map { i, a in
            SavedWindow(bundleID: "", appName: a.displayName, displayKey: d.key, frame: a.rect.scaled(to: d.visibleFrame).roundedRect,
                        number: i + 1, order: i)
        }
        var w = Workspace(name: name, sets: [WindowSet(displays: [d], windows: windows)])
        w.launchApps = false
        w.matching = .nearestFrontmost
        return w
    }
}

/// Apps that are left alone by default: their windows are unusual (game launchers, X11 bridges, menu bar managers,
/// desktop widgets) and moving them tends to go wrong. Our own list; it grows with testing.
public enum IncompatibleApps {
    public static let list: [AppRef] = [
        AppRef(bundleID: "com.valvesoftware.steam", name: "Steam"),
        AppRef(bundleID: "org.xquartz.X11", name: "XQuartz"),
        AppRef(bundleID: "org.macosforge.xquartz.X11", name: "XQuartz"),
        AppRef(bundleID: "com.surteesstudios.Bartender", name: "Bartender"),
        AppRef(bundleID: "com.jordanbaird.Ice", name: "Ice"),
        AppRef(bundleID: "tracesOf.Uebersicht", name: "Übersicht"),
    ]
    public static func contains(_ bundleID: String) -> Bool { list.contains { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame } }
}
