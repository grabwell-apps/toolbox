import CoreGraphics
import Foundation

// One model serves workspaces (launch a set of apps into their places), saved layouts (apply window positions on
// demand or automatically) and display restore (windows go back when displays come and go): a `WindowSet`, which is a
// snapshot of app windows tied to the displays it was taken on. Frames are top-left global points, as in Zones.

/// How a saved window comes back.
public enum WindowState: String, Codable, CaseIterable, Sendable {
    case normal, maximized, minimized, fullScreen
    public var title: String {
        switch self {
        case .normal: return L("Custom")
        case .maximized: return L("Fill the display")
        case .minimized: return L("Minimised")
        case .fullScreen: return L("Full screen")
        }
    }
}

/// One window in a snapshot. An empty `bundleID` is a slot any app's window can fill (any-app layouts).
public struct SavedWindow: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var bundleID: String
    public var appName: String
    /// Where the app was at capture (used when the bundle id no longer finds it).
    public var appPath: String
    public var title: String
    /// Descriptive label (editable; e.g. "Home Folder" for a Finder window).
    public var label: String
    /// Regular expression: any window whose title matches gets this frame. Empty = normal matching.
    public var titlePattern: String
    /// Only the pattern matches (normal matching off for this window).
    public var patternOnly: Bool
    /// Titles linked to this saved window by hand ("Link the active window").
    public var links: [String]
    public var displayKey: String
    public var frame: CGRect
    public var state: WindowState
    /// 1-based number among the app's windows (shown when an app has several).
    public var number: Int
    /// Front-to-back order at capture (0 = front).
    public var order: Int
    /// Removed in the editor: kept, greyed, left out of preview, save and launch.
    public var included: Bool
    /// Launch arguments (reach an app only when it starts fresh).
    public var arguments: String
    /// A web address or file the app opens when launched (the Mac way to give an app something to show).
    public var openItem: String

    public init(id: String = UUID().uuidString, bundleID: String, appName: String, appPath: String = "", title: String = "",
                displayKey: String, frame: CGRect, state: WindowState = .normal, number: Int = 1, order: Int = 0) {
        self.id = id; self.bundleID = bundleID; self.appName = appName; self.appPath = appPath; self.title = title
        label = ""; titlePattern = ""; patternOnly = false; links = []
        self.displayKey = displayKey; self.frame = frame; self.state = state; self.number = number; self.order = order
        included = true; arguments = ""; openItem = ""
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString,
                  bundleID: try c.decodeIfPresent(String.self, forKey: .bundleID) ?? "",
                  appName: try c.decodeIfPresent(String.self, forKey: .appName) ?? "",
                  displayKey: try c.decodeIfPresent(String.self, forKey: .displayKey) ?? "",
                  frame: try c.decodeIfPresent(CGRect.self, forKey: .frame) ?? .zero)
        appPath = try c.decodeIfPresent(String.self, forKey: .appPath) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        titlePattern = try c.decodeIfPresent(String.self, forKey: .titlePattern) ?? ""
        patternOnly = try c.decodeIfPresent(Bool.self, forKey: .patternOnly) ?? false
        links = try c.decodeIfPresent([String].self, forKey: .links) ?? []
        state = try c.decodeIfPresent(WindowState.self, forKey: .state) ?? .normal
        number = try c.decodeIfPresent(Int.self, forKey: .number) ?? 1
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
        included = try c.decodeIfPresent(Bool.self, forKey: .included) ?? true
        arguments = try c.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        openItem = try c.decodeIfPresent(String.self, forKey: .openItem) ?? ""
    }

    public var isAnyApp: Bool { bundleID.isEmpty }
    /// What lists show: the label, else the title, else the app.
    public var displayLabel: String { !label.isEmpty ? label : !title.isEmpty ? title : appName }
    /// "Safari" or "Safari 2" when an app has several windows.
    public func name(numbered: Bool) -> String {
        let base = isAnyApp ? Lf(L("Slot %d"), number) : appName
        return numbered && !isAnyApp ? "\(base) \(number)" : base
    }
    /// Launch arguments split like a shell would (quotes group words).
    public var argumentList: [String] { ArgumentSplitter.split(arguments) }
}

/// Windows on the displays they were saved with.
public struct WindowSet: Codable, Hashable, Sendable {
    public var displays: [DisplayInfo]
    public var windows: [SavedWindow]
    public var captured: Date
    public init(displays: [DisplayInfo], windows: [SavedWindow], captured: Date = Date()) {
        self.displays = displays; self.windows = windows; self.captured = captured
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        displays = try c.decodeIfPresent([DisplayInfo].self, forKey: .displays) ?? []
        windows = try c.decodeIfPresent([SavedWindow].self, forKey: .windows) ?? []
        captured = try c.decodeIfPresent(Date.self, forKey: .captured) ?? Date(timeIntervalSince1970: 0)
    }

    public var setupKey: String { DisplaySetup.key(displays) }
    public var included: [SavedWindow] { windows.filter(\.included) }
    public func display(_ key: String) -> DisplayInfo? { displays.first { $0.key == key } }
    /// Apps with several windows show numbers.
    public func isNumbered(_ w: SavedWindow) -> Bool { windows.filter { $0.bundleID == w.bundleID }.count > 1 }

    /// Every included window's display is part of the set.
    public var displaysAreKnown: Bool { included.allSatisfy { w in w.state == .minimized || display(w.displayKey) != nil } }

    /// Moves a window to another display of the set, keeping its share of the usable area.
    public mutating func move(_ id: String, toDisplay key: String) {
        guard let i = windows.firstIndex(where: { $0.id == id }), let to = display(key) else { return }
        let from = display(windows[i].displayKey)
        windows[i].frame = from.map { Displays.proportional(windows[i].frame, from: $0.visibleFrame, to: to.visibleFrame) }
            ?? Displays.clamp(windows[i].frame, in: to.visibleFrame)
        windows[i].displayKey = key
    }

    /// Windows of a missing display go to a display of the set (the improvement over "recapture only").
    public mutating func remap(display missing: String, to key: String) {
        for w in windows where w.displayKey == missing { move(w.id, toDisplay: key) }
        for i in windows.indices where windows[i].displayKey == missing { windows[i].displayKey = key }
    }

    /// Swaps the windows of two displays (identical monitors that changed sides after reconnecting).
    public mutating func swapDisplays(_ a: String, _ b: String) {
        guard let da = display(a), let db = display(b) else { return }
        for i in windows.indices {
            if windows[i].displayKey == a {
                windows[i].frame = Displays.proportional(windows[i].frame, from: da.visibleFrame, to: db.visibleFrame)
                windows[i].displayKey = b
            } else if windows[i].displayKey == b {
                windows[i].frame = Displays.proportional(windows[i].frame, from: db.visibleFrame, to: da.visibleFrame)
                windows[i].displayKey = a
            }
        }
    }

    /// Numbers each app's windows 1, 2, … in front-to-back order.
    public mutating func renumber() {
        var seen: [String: Int] = [:]
        for i in windows.indices.sorted(by: { windows[$0].order < windows[$1].order }) {
            let k = windows[i].bundleID.isEmpty ? "*" : windows[i].bundleID
            seen[k, default: 0] += 1
            windows[i].number = seen[k]!
        }
    }

    /// Replace with a new capture, keeping what the user set per window (label, pattern, links, arguments, open item,
    /// removed) where the same app and title are still there.
    public func replaced(by new: WindowSet) -> WindowSet {
        var out = new
        var used: Set<String> = []
        for i in out.windows.indices {
            let n = out.windows[i]
            let old = windows.first { !used.contains($0.id) && $0.bundleID == n.bundleID && $0.title == n.title }
                ?? windows.first { !used.contains($0.id) && $0.bundleID == n.bundleID && $0.number == n.number }
            guard let old else { continue }
            used.insert(old.id)
            out.windows[i].id = old.id
            out.windows[i].label = old.label
            out.windows[i].titlePattern = old.titlePattern
            out.windows[i].patternOnly = old.patternOnly
            out.windows[i].links = old.links
            out.windows[i].arguments = old.arguments
            out.windows[i].openItem = old.openItem
            out.windows[i].included = old.included
        }
        return out
    }

    /// Merge: windows of the new capture update their saved twin or are added; none are removed.
    public func merged(with new: WindowSet) -> WindowSet {
        var out = self
        for d in new.displays where out.display(d.key) == nil { out.displays.append(d) }
        var used: Set<String> = []
        for n in new.windows {
            if let i = out.windows.firstIndex(where: { !used.contains($0.id) && $0.bundleID == n.bundleID && $0.title == n.title }) {
                used.insert(out.windows[i].id)
                out.windows[i].frame = n.frame
                out.windows[i].displayKey = n.displayKey
                out.windows[i].state = n.state
            } else {
                var a = n
                a.order = (out.windows.map(\.order).max() ?? -1) + 1
                out.windows.append(a)
                used.insert(a.id)
            }
        }
        out.renumber()
        out.captured = new.captured
        return out
    }

    /// Drops windows mostly covered by windows in front of them (Moom's "unobstructed" for overlapping layouts).
    public func unobstructed(coverage limit: Double = 0.9) -> WindowSet {
        var out = self
        let byOrder = windows.filter { $0.state != .minimized }.sorted { $0.order < $1.order }
        var drop: Set<String> = []
        for (i, w) in byOrder.enumerated() where i > 0 {
            let front = byOrder[..<i].map(\.frame)
            if Coverage.fraction(of: w.frame, coveredBy: Array(front)) >= limit { drop.insert(w.id) }
        }
        out.windows.removeAll { drop.contains($0.id) }
        return out
    }

    /// The set has overlapping windows (only then does "unobstructed" mean anything).
    public var hasOverlaps: Bool {
        let f = included.filter { $0.state != .minimized }.map(\.frame)
        for i in f.indices { for j in f.indices where j > i { if f[i].intersects(f[j]) { return true } } }
        return false
    }
}

/// How much of a rectangle other rectangles cover (sampled on a grid: good enough for "mostly hidden").
public enum Coverage {
    public static func fraction(of r: CGRect, coveredBy others: [CGRect], samples: Int = 24) -> Double {
        guard r.width > 0, r.height > 0, !others.isEmpty else { return 0 }
        var hit = 0
        for i in 0..<samples {
            for j in 0..<samples {
                let p = CGPoint(x: r.minX + (CGFloat(i) + 0.5) / CGFloat(samples) * r.width,
                                y: r.minY + (CGFloat(j) + 0.5) / CGFloat(samples) * r.height)
                if others.contains(where: { $0.contains(p) }) { hit += 1 }
            }
        }
        return Double(hit) / Double(samples * samples)
    }
}

/// What to do with the other apps when a workspace is launched or a layout applied.
public enum OthersAction: String, Codable, CaseIterable, Sendable {
    case leave, hide, minimize
    public var title: String {
        switch self {
        case .leave: return L("Leave them")
        case .hide: return L("Hide them")
        case .minimize: return L("Minimise their windows")
        }
    }
}

/// How saved windows find open windows.
public enum SlotMode: String, Codable, CaseIterable, Sendable {
    /// By app and title (the normal way).
    case byApp
    /// Numbered slots filled by the front windows in front-to-back order, whatever the app.
    case frontmost
    /// The front windows, each to the nearest free slot.
    case nearestFrontmost
    /// Each slot gets the window nearest to it.
    case nearest
    public var title: String {
        switch self {
        case .byApp: return L("By app and window title")
        case .frontmost: return L("Any app: front windows in front-to-back order")
        case .nearestFrontmost: return L("Any app: front windows, each to the nearest slot")
        case .nearest: return L("Any app: the window nearest each slot")
        }
    }
    public var isAnyApp: Bool { self != .byApp }
}

/// Apply a workspace by itself when the displays change.
public struct AutoApply: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case never, displayCount, matchingSetup }
    public var kind: Kind
    public var count: Int
    public init(kind: Kind = .never, count: Int = 1) { self.kind = kind; self.count = count }
    public func title(_ set: WindowSet?) -> String {
        switch kind {
        case .never: return L("Never")
        case .displayCount: return count == 1 ? L("When switching to 1 display") : Lf(L("When switching to %d displays"), count)
        case .matchingSetup: return L("When the displays match the saved ones")
        }
    }
    /// Fires for these displays?
    public func fires(for current: [DisplayInfo], set: WindowSet?) -> Bool {
        switch kind {
        case .never: return false
        case .displayCount: return current.count == count
        case .matchingSetup:
            guard let set else { return false }
            return DisplaySetup.quality(saved: set.displays, current: current) >= .similar
        }
    }
}

/// A named set of apps with their window places, launched in one step (or applied to open windows).
public struct Workspace: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var created: Date
    public var lastLaunched: Date?
    /// One snapshot per display setup it was captured on.
    public var sets: [WindowSet]
    /// Open apps that are missing (off: only arrange windows that are open, like a saved layout).
    public var launchApps: Bool
    /// Move windows of apps that are already open instead of asking them for a new one.
    public var moveExisting: Bool
    public var others: OthersAction
    /// Bring the arranged windows to the front (off: placed behind the active app; minimised ones stay minimised).
    public var bringToFront: Bool
    public var matching: SlotMode
    /// Any-app layouts with one display: use the display of the front window instead of the saved one.
    public var onActiveDisplay: Bool
    public var autoApply: AutoApply
    /// Launcher file made for it (renamed and removed with the workspace).
    public var launcherPath: String

    public init(id: String = UUID().uuidString, name: String, created: Date = Date(), sets: [WindowSet] = []) {
        self.id = id; self.name = name; self.created = created; self.sets = sets
        lastLaunched = nil; launchApps = true; moveExisting = true; others = .leave; bringToFront = true
        matching = .byApp; onActiveDisplay = false; autoApply = AutoApply(); launcherPath = ""
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString,
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
                  created: try c.decodeIfPresent(Date.self, forKey: .created) ?? Date(timeIntervalSince1970: 0),
                  sets: try c.decodeIfPresent([WindowSet].self, forKey: .sets) ?? [])
        lastLaunched = try c.decodeIfPresent(Date.self, forKey: .lastLaunched)
        launchApps = try c.decodeIfPresent(Bool.self, forKey: .launchApps) ?? true
        moveExisting = try c.decodeIfPresent(Bool.self, forKey: .moveExisting) ?? true
        others = try c.decodeIfPresent(OthersAction.self, forKey: .others) ?? .leave
        bringToFront = try c.decodeIfPresent(Bool.self, forKey: .bringToFront) ?? true
        matching = try c.decodeIfPresent(SlotMode.self, forKey: .matching) ?? .byApp
        onActiveDisplay = try c.decodeIfPresent(Bool.self, forKey: .onActiveDisplay) ?? false
        autoApply = try c.decodeIfPresent(AutoApply.self, forKey: .autoApply) ?? AutoApply()
        launcherPath = try c.decodeIfPresent(String.self, forKey: .launcherPath) ?? ""
    }

    /// The set that best fits the current displays (exact setup first, then the closest, then the newest).
    public func bestSet(for current: [DisplayInfo]) -> WindowSet? {
        sets.max { a, b in
            let qa = DisplaySetup.quality(saved: a.displays, current: current), qb = DisplaySetup.quality(saved: b.displays, current: current)
            return qa != qb ? qa < qb : a.captured < b.captured
        }
    }

    public func setIndex(for current: [DisplayInfo]) -> Int? {
        guard let best = bestSet(for: current) else { return nil }
        return sets.firstIndex(of: best)
    }

    /// Apps in the workspace (each once, first set that has windows).
    public var apps: [SavedWindow] {
        var seen: Set<String> = []
        return (sets.first?.included ?? []).filter { seen.insert($0.isAnyApp ? $0.id : $0.bundleID).inserted }
    }
    public var appCountText: String { apps.count == 1 ? L("1 app") : Lf(L("%d apps"), apps.count) }

    /// Puts a new capture in: replaces the set for the same display setup, or adds one for a new setup.
    public mutating func store(_ set: WindowSet, merge: Bool = false) {
        if let i = sets.firstIndex(where: { $0.setupKey == set.setupKey }) {
            sets[i] = merge ? sets[i].merged(with: set) : sets[i].replaced(by: set)
        } else if merge, let best = bestSet(for: set.displays), let i = sets.firstIndex(of: best),
                  DisplaySetup.quality(saved: best.displays, current: set.displays) >= .similar {
            sets[i] = sets[i].merged(with: set)
        } else {
            sets.append(set)
        }
    }

    // MARK: Checks before saving

    public enum Problem: Equatable, Sendable {
        case emptyName, noApps, badSize(String), unknownDisplay
        public var message: String {
            switch self {
            case .emptyName: return L("Give the workspace a name.")
            case .noApps: return L("Include at least one app.")
            case .badSize(let app): return Lf(L("%@ needs a width and height above 0."), app)
            case .unknownDisplay: return L("A window is on a display this workspace doesn't know. Choose a display for it, map the missing display, or capture again.")
            }
        }
    }

    public func problems(in set: WindowSet) -> [Problem] {
        var out: [Problem] = []
        if name.trimmingCharacters(in: .whitespaces).isEmpty { out.append(.emptyName) }
        if set.included.isEmpty { out.append(.noApps) }
        for w in set.included where w.state == .normal && (w.frame.width <= 0 || w.frame.height <= 0) { out.append(.badSize(w.appName)) }
        if !set.displaysAreKnown { out.append(.unknownDisplay) }
        return out
    }
}

/// A script run when a display setup becomes active (and, if wanted, on a manual restore).
public struct SetupAction: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case appleScript, shell, shortcut
        public var title: String {
            switch self {
            case .appleScript: return L("AppleScript")
            case .shell: return L("Shell script")
            case .shortcut: return L("Shortcut")
            }
        }
    }
    public var id: String
    public var name: String
    public var kind: Kind
    /// Script text, or the Shortcut's name.
    public var text: String
    public var onlyOnDisplayChange: Bool
    public var enabled: Bool
    public init(id: String = UUID().uuidString, name: String, kind: Kind, text: String = "") {
        self.id = id; self.name = name; self.kind = kind; self.text = text; onlyOnDisplayChange = true; enabled = true
    }

    /// Text from an imported file: plain text only.
    public static func importedText(_ data: Data) -> String? {
        guard !data.contains(0), let s = String(data: data, encoding: .utf8) else { return nil }
        return s
    }
}

/// Stored windows for one named purpose (Work, Presentations…) under a display setup.
public struct WindowProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var windows: [SavedWindow]
    public var stored: Date?
    public init(id: String = UUID().uuidString, name: String, windows: [SavedWindow] = []) {
        self.id = id; self.name = name; self.windows = windows
    }
}

/// A display setup we have seen: which displays, their resolutions and arrangement; its stored profiles, the last
/// known window positions (kept up to date automatically) and its actions.
public struct SavedConfiguration: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var displays: [DisplayInfo]
    public var profiles: [WindowProfile]
    public var activeProfile: String
    /// Window positions remembered automatically while this setup was active.
    public var lastKnown: [SavedWindow]
    public var lastKnownAt: Date?
    public var actions: [SetupAction]
    public var lastSeen: Date?

    public init(id: String = UUID().uuidString, displays: [DisplayInfo], name: String? = nil) {
        self.id = id
        self.displays = displays
        self.name = name ?? DisplaySetup.defaultName(displays)
        let p = WindowProfile(name: L("Default"))
        profiles = [p]
        activeProfile = p.id
        lastKnown = []
        actions = []
    }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString,
                  displays: try c.decodeIfPresent([DisplayInfo].self, forKey: .displays) ?? [])
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? name
        profiles = try c.decodeIfPresent([WindowProfile].self, forKey: .profiles) ?? profiles
        if profiles.isEmpty { profiles = [WindowProfile(name: L("Default"))] }
        activeProfile = try c.decodeIfPresent(String.self, forKey: .activeProfile) ?? profiles[0].id
        lastKnown = try c.decodeIfPresent([SavedWindow].self, forKey: .lastKnown) ?? []
        lastKnownAt = try c.decodeIfPresent(Date.self, forKey: .lastKnownAt)
        actions = try c.decodeIfPresent([SetupAction].self, forKey: .actions) ?? []
        lastSeen = try c.decodeIfPresent(Date.self, forKey: .lastSeen)
    }

    public var key: String { DisplaySetup.key(displays) }
    public var profileIndex: Int { profiles.firstIndex { $0.id == activeProfile } ?? 0 }
    public var profile: WindowProfile { profiles[profileIndex] }
    public var hasStored: Bool { !profile.windows.isEmpty }

    public func set(profile id: String? = nil) -> WindowSet {
        let p = profiles.first { $0.id == (id ?? activeProfile) } ?? profile
        return WindowSet(displays: displays, windows: p.windows, captured: p.stored ?? Date(timeIntervalSince1970: 0))
    }
    public var lastKnownSet: WindowSet { WindowSet(displays: displays, windows: lastKnown, captured: lastKnownAt ?? Date(timeIntervalSince1970: 0)) }

    public enum StoreOutcome: Equatable, Sendable { case stored, alreadyStored }

    /// Stores every window (replacing what was stored when `replace`, else answering `.alreadyStored`).
    public mutating func storeAll(_ windows: [SavedWindow], replace: Bool, at date: Date = Date()) -> StoreOutcome {
        let i = profileIndex
        if !profiles[i].windows.isEmpty && !replace { return .alreadyStored }
        profiles[i].windows = WindowSet(displays: displays, windows: profiles[i].windows).replaced(by: WindowSet(displays: displays, windows: windows)).windows
        profiles[i].stored = date
        return .stored
    }

    /// Stores one app's windows; other apps' stored windows stay.
    public mutating func storeApp(_ bundleID: String, _ windows: [SavedWindow], replace: Bool, at date: Date = Date()) -> StoreOutcome {
        let i = profileIndex
        let old = profiles[i].windows.filter { $0.bundleID == bundleID }
        if !old.isEmpty && !replace { return .alreadyStored }
        let kept = WindowSet(displays: displays, windows: old).replaced(by: WindowSet(displays: displays, windows: windows)).windows
        profiles[i].windows.removeAll { $0.bundleID == bundleID }
        profiles[i].windows += kept
        profiles[i].stored = date
        return .stored
    }

    /// Stores one window; the app's other stored windows stay. An identical one (same app and title) is replaced only
    /// when asked.
    public mutating func storeWindow(_ w: SavedWindow, replace: Bool, at date: Date = Date()) -> StoreOutcome {
        let i = profileIndex
        if let j = profiles[i].windows.firstIndex(where: { $0.bundleID == w.bundleID && $0.title == w.title }) {
            if !replace { return .alreadyStored }
            var n = w
            let old = profiles[i].windows[j]
            n.id = old.id; n.label = old.label; n.titlePattern = old.titlePattern; n.patternOnly = old.patternOnly; n.links = old.links
            profiles[i].windows[j] = n
        } else {
            var n = w
            n.number = profiles[i].windows.filter { $0.bundleID == w.bundleID }.count + 1
            profiles[i].windows.append(n)
        }
        profiles[i].stored = date
        return .stored
    }

    /// Links a window title to a stored window by hand. Returns false when the title is linked elsewhere and
    /// `replace` isn't set.
    public mutating func link(title: String, to savedID: String, replace: Bool) -> Bool {
        let i = profileIndex
        if let other = profiles[i].windows.firstIndex(where: { $0.id != savedID && $0.links.contains(title) }) {
            guard replace else { return false }
            profiles[i].windows[other].links.removeAll { $0 == title }
        }
        if let j = profiles[i].windows.firstIndex(where: { $0.id == savedID }), !profiles[i].windows[j].links.contains(title) {
            profiles[i].windows[j].links.append(title)
        }
        return true
    }

    public mutating func swapDisplays(_ a: String, _ b: String) {
        for i in profiles.indices {
            var s = set(profile: profiles[i].id)
            s.swapDisplays(a, b)
            profiles[i].windows = s.windows
        }
        var s = lastKnownSet
        s.swapDisplays(a, b)
        lastKnown = s.windows
    }

    /// Display pairs that look alike (same name and size): their windows can swap sides after a reconnect.
    public var identicalDisplayPairs: [(String, String)] { DisplaySetup.identicalPairs(displays) }
}

/// Every workspace and saved display setup: the file `Layouts/workspaces.json` in the data folder (so it is in every
/// backup, next to the zone layouts).
public struct WorkspaceLibrary: Codable, Equatable, Sendable {
    /// At most this many remembered windows of apps that aren't open are kept per display setup (newest first).
    public static let keptClosedWindows = 200
    public var version = 1
    public var workspaces: [Workspace] = []
    public var configurations: [SavedConfiguration] = []
    /// Launcher files whose removal failed (tried again at the next start).
    public var pendingRemovals: [String] = []

    public static let fileName = "workspaces.json"
    public static let folder = ZoneLibrary.folder
    public init() {}

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        workspaces = try c.decodeIfPresent([Workspace].self, forKey: .workspaces) ?? []
        configurations = try c.decodeIfPresent([SavedConfiguration].self, forKey: .configurations) ?? []
        pendingRemovals = try c.decodeIfPresent([String].self, forKey: .pendingRemovals) ?? []
    }

    public enum ReadError: Error, Equatable, LocalizedError {
        case damaged(String), newer
        public var errorDescription: String? {
            switch self {
            case .damaged(let n): return Lf(L("“%@” is damaged and can't be read."), n)
            case .newer: return L("The workspaces file was written by a newer version. Update the app to use it.")
            }
        }
    }

    public static func read(_ data: Data?, name: String = fileName) throws -> WorkspaceLibrary {
        guard let data, !data.isEmpty else { return WorkspaceLibrary() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        let lib: WorkspaceLibrary
        do { lib = try d.decode(WorkspaceLibrary.self, from: data) } catch { throw ReadError.damaged(name) }
        if lib.version > 1 { throw ReadError.newer }
        return lib
    }

    public func encoded() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return (try? e.encode(self)) ?? Data()
    }

    // MARK: Workspaces

    public func workspace(_ id: String) -> Workspace? { workspaces.first { $0.id == id } }

    /// "Workspace N": one more than the highest number used.
    public func nextName() -> String {
        let base = L("Workspace")
        let used = workspaces.compactMap { w -> Int? in
            guard w.name.hasPrefix(base + " ") else { return nil }
            return Int(w.name.dropFirst(base.count + 1))
        }
        return "\(base) \((used.max() ?? 0) + 1)"
    }

    public mutating func save(_ w: Workspace) {
        if let i = workspaces.firstIndex(where: { $0.id == w.id }) { workspaces[i] = w } else { workspaces.append(w) }
    }

    /// Before Save or Delete: has the workspace changed on disk since it was opened? A newer Last launched alone
    /// doesn't count (a launch from the menu while editing); a workspace deleted elsewhere does.
    public static func changedOnDisk(original: Workspace?, disk: WorkspaceLibrary, id: String) -> Bool {
        guard let original else { return false }
        guard var now = disk.workspace(id) else { return true }
        if let l = now.lastLaunched, l >= (original.lastLaunched ?? .distantPast) { now.lastLaunched = original.lastLaunched }
        return now != original
    }

    /// An app found at a new place (updated or moved): every saved window of it in the workspace gets the new path.
    @discardableResult
    public mutating func updateAppPath(workspace id: String, bundleID: String, path: String) -> Bool {
        guard !bundleID.isEmpty, !path.isEmpty, let i = workspaces.firstIndex(where: { $0.id == id }) else { return false }
        var changed = false
        for s in workspaces[i].sets.indices {
            for w in workspaces[i].sets[s].windows.indices where workspaces[i].sets[s].windows[w].bundleID == bundleID
                && workspaces[i].sets[s].windows[w].appPath != path {
                workspaces[i].sets[s].windows[w].appPath = path
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    public mutating func delete(_ id: String) -> Workspace? {
        guard let i = workspaces.firstIndex(where: { $0.id == id }) else { return nil }
        return workspaces.remove(at: i)
    }

    /// Search on part of a workspace name or any app name, ignoring case.
    public func filtered(_ query: String) -> [Workspace] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return workspaces }
        return workspaces.filter { w in
            w.name.localizedCaseInsensitiveContains(q) || w.sets.contains { $0.windows.contains { $0.appName.localizedCaseInsensitiveContains(q) } }
        }
    }

    public func sorted(_ list: [Workspace], by order: WorkspaceSort) -> [Workspace] {
        switch order {
        case .lastLaunched:
            return list.sorted { ($0.lastLaunched ?? .distantPast, $0.created) > ($1.lastLaunched ?? .distantPast, $1.created) }
        case .created: return list.sorted { $0.created > $1.created }
        case .name: return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    // MARK: Display setups

    /// The saved setup for these displays: the same setup, else the closest similar one.
    public func configurationIndex(for displays: [DisplayInfo]) -> Int? {
        if let i = configurations.firstIndex(where: { $0.key == DisplaySetup.key(displays) }) { return i }
        let scored = configurations.indices.map { ($0, DisplaySetup.quality(saved: configurations[$0].displays, current: displays)) }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= .sameDisplays else { return nil }
        return best.0
    }

    public func configuration(for displays: [DisplayInfo]) -> SavedConfiguration? { configurationIndex(for: displays).map { configurations[$0] } }

    /// The exact setup's index, made when new (the closest similar setup is not reused for storing).
    public mutating func ensureConfiguration(for displays: [DisplayInfo], at date: Date = Date()) -> Int {
        if let i = configurations.firstIndex(where: { $0.key == DisplaySetup.key(displays) }) {
            configurations[i].displays = displays
            configurations[i].lastSeen = date
            return i
        }
        var c = SavedConfiguration(displays: displays)
        c.lastSeen = date
        // Same name for the second "2 Displays": add a number.
        if configurations.contains(where: { $0.name == c.name }) {
            var n = 2
            while configurations.contains(where: { $0.name == "\(c.name) (\(n))" }) { n += 1 }
            c.name = "\(c.name) (\(n))"
        }
        configurations.append(c)
        return configurations.count - 1
    }

    /// Remembers where windows are now for the current setup. Returns true when something changed.
    @discardableResult
    public mutating func remember(_ windows: [SavedWindow], displays: [DisplayInfo], at date: Date = Date()) -> Bool {
        let i = ensureConfiguration(for: displays, at: date)
        let old = configurations[i].lastKnown
        var new = WindowSet(displays: displays, windows: old).replaced(by: WindowSet(displays: displays, windows: windows)).windows
        // Apps with no window in this look (quit, or windows elsewhere) keep their last places, so an app that opens
        // again goes back to where it was when it quit (BUG 52 in run 12: a remember while it was closed forgot it).
        let seen = Set(windows.map(\.bundleID))
        new += old.filter { !seen.contains($0.bundleID) }.prefix(Self.keptClosedWindows)
        let same = old.count == new.count && zip(old, new).allSatisfy { $0.bundleID == $1.bundleID && $0.title == $1.title && $0.frame == $1.frame && $0.state == $1.state }
        guard !same else { return false }
        configurations[i].lastKnown = new
        configurations[i].lastKnownAt = date
        return true
    }
}

public enum WorkspaceSort: String, Codable, CaseIterable, Sendable {
    case lastLaunched, created, name
    public var title: String {
        switch self {
        case .lastLaunched: return L("Last launched")
        case .created: return L("Created")
        case .name: return L("Name")
        }
    }
}

/// "Last launched" in words.
public enum LastLaunchedText {
    public static func text(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return L("Last launched: never") }
        return Lf(L("Last launched: %@"), ago(date, now: now))
    }

    public static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, now.timeIntervalSince(date))
        let m = Int(s / 60), h = Int(s / 3600), d = Int(s / 86400)
        switch s {
        case ..<60: return L("just now")
        case ..<120: return L("a minute ago")
        case ..<3600: return Lf(L("%d minutes ago"), m)
        case ..<7200: return L("an hour ago")
        case ..<86400: return Lf(L("%d hours ago"), h)
        case ..<172_800: return L("yesterday")
        case ..<(30 * 86400): return Lf(L("%d days ago"), d)
        case ..<(60 * 86400): return L("a month ago")
        case ..<(365 * 86400): return Lf(L("%d months ago"), d / 30)
        case ..<(730 * 86400): return L("a year ago")
        default: return Lf(L("%d years ago"), d / 365)
        }
    }
}

/// Splits launch arguments like a shell: spaces separate, quotes group, backslash escapes.
public enum ArgumentSplitter {
    public static func split(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quote: Character?
        var escaped = false
        var any = false
        for ch in s {
            if escaped { cur.append(ch); escaped = false; any = true; continue }
            if ch == "\\" { escaped = true; continue }
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch) }
                continue
            }
            if ch == "\"" || ch == "'" { quote = ch; any = true; continue }
            if ch == " " || ch == "\t" || ch == "\n" {
                if any || !cur.isEmpty { out.append(cur); cur = ""; any = false }
                continue
            }
            cur.append(ch); any = true
        }
        if any || !cur.isEmpty { out.append(cur) }
        return out
    }
}
