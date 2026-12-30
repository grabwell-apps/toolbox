import CoreGraphics
import Foundation

/// A set of modifier keys (⌃ ⌥ ⇧ ⌘ fn) for drags and hover moves.
public struct ModifierSet: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let control = ModifierSet(rawValue: 1)
    public static let option = ModifierSet(rawValue: 2)
    public static let shift = ModifierSet(rawValue: 4)
    public static let command = ModifierSet(rawValue: 8)
    public static let function = ModifierSet(rawValue: 16)
    public static let all: [ModifierSet] = [.control, .option, .shift, .command, .function]

    public var display: String {
        if isEmpty { return L("None") }
        var s = ""
        if contains(.function) { s += "fn" }
        if contains(.control) { s += "⌃" }
        if contains(.option) { s += "⌥" }
        if contains(.shift) { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }

    /// From CGEventFlags / NSEvent.ModifierFlags raw bits (both use the same masks).
    public init(eventFlags f: UInt64) {
        var m: ModifierSet = []
        if f & 0x40000 != 0 { m.insert(.control) }
        if f & 0x80000 != 0 { m.insert(.option) }
        if f & 0x20000 != 0 { m.insert(.shift) }
        if f & 0x100000 != 0 { m.insert(.command) }
        if f & 0x800000 != 0 { m.insert(.function) }
        self = m
    }

    /// Back to event flag bits.
    public var eventFlags: UInt64 {
        var f: UInt64 = 0
        if contains(.control) { f |= 0x40000 }
        if contains(.option) { f |= 0x80000 }
        if contains(.shift) { f |= 0x20000 }
        if contains(.command) { f |= 0x100000 }
        if contains(.function) { f |= 0x800000 }
        return f
    }

    public init(from d: Decoder) throws { rawValue = try d.singleValueContainer().decode(Int.self) }
    public func encode(to e: Encoder) throws { var c = e.singleValueContainer(); try c.encode(rawValue) }
}

/// An app picked from a list (matched by bundle id, or by exact name for apps without one).
public struct AppRef: Codable, Hashable, Identifiable, Sendable {
    public var bundleID: String
    public var name: String
    public var id: String { bundleID.isEmpty ? name : bundleID }
    public init(bundleID: String, name: String) { self.bundleID = bundleID; self.name = name }

    /// Exact matches only: "Notepad" never catches "Notepad++".
    public static func matches(_ list: [AppRef], bundleID: String?, name: String?) -> Bool {
        list.contains { r in
            if !r.bundleID.isEmpty, let b = bundleID { return r.bundleID.caseInsensitiveCompare(b) == .orderedSame }
            if let n = name { return r.name.caseInsensitiveCompare(n) == .orderedSame }
            return false
        }
    }
}

/// A modifier that shows a chosen layout's zones while dragging.
public struct ModifierLayout: Codable, Hashable, Sendable {
    public var modifier: ModifierSet
    public var layoutID: String
    public init(modifier: ModifierSet, layoutID: String) { self.modifier = modifier; self.layoutID = layoutID }
}

public enum MouseToggle: String, Codable, CaseIterable, Sendable {
    case off, right, middle, extra
    public var title: String {
        switch self { case .off: return L("Off"); case .right: return L("Right button"); case .middle: return L("Middle button"); case .extra: return L("Extra buttons (4 and 5)") }
    }
}

public enum RestoreSize: String, Codable, CaseIterable, Sendable {
    case off, fromZones, fromAnyPosition
    public var title: String {
        switch self {
        case .off: return L("Never")
        case .fromZones: return L("When dragged out of a zone")
        case .fromAnyPosition: return L("When dragged from any place this tool set")
        }
    }
}

public enum IndicatorPosition: String, Codable, CaseIterable, Sendable {
    case topLeft, topCenter, topRight, center, bottomLeft, bottomCenter, bottomRight
    public var title: String {
        switch self {
        case .topLeft: return L("Top left"); case .topCenter: return L("Top centre"); case .topRight: return L("Top right")
        case .center: return L("Centre"); case .bottomLeft: return L("Bottom left"); case .bottomCenter: return L("Bottom centre")
        case .bottomRight: return L("Bottom right")
        }
    }
    /// The label's frame inside a usable area, kept `margin` from the edges.
    public func frame(size: CGSize, in a: CGRect, margin: CGFloat = 24) -> CGRect {
        let x: CGFloat, y: CGFloat
        switch self {
        case .topLeft, .bottomLeft: x = a.minX + margin
        case .topRight, .bottomRight: x = a.maxX - margin - size.width
        default: x = a.midX - size.width / 2
        }
        switch self {
        case .topLeft, .topCenter, .topRight: y = a.minY + margin
        case .center: y = a.midY - size.height / 2
        default: y = a.maxY - margin - size.height
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height).roundedRect
    }
}

public enum TitleButton: String, Codable, CaseIterable, Sendable {
    case close, minimize, zoom
    public var title: String { self == .close ? L("Close (red)") : self == .minimize ? L("Minimise (yellow)") : L("Zoom (green)") }
}

public enum TitleClick: String, Codable, CaseIterable, Sendable {
    case normal, fill, nothing
    public var title: String {
        switch self {
        case .normal: return L("The app's own action (full screen, close or minimise)")
        case .fill: return L("Fill the screen, and back on the next click")
        case .nothing: return L("Nothing (no full screen by accident)")
        }
    }
}

public enum OutlineStyle: String, Codable, CaseIterable, Sendable {
    case accent, white, blackAndWhite
    public var title: String { self == .accent ? L("Accent colour") : self == .white ? L("White") : L("Black and white") }
}

public enum EditorDisplay: String, Codable, CaseIterable, Sendable {
    case pointer, focusedWindow
    public var title: String { self == .pointer ? L("The display under the pointer") : L("The display with the front window") }
}

public enum HoverResizeMode: String, Codable, CaseIterable, Sendable {
    case bottomRight, nearestCorner
    public var title: String { self == .bottomRight ? L("From the bottom-right corner") : L("From the nearest corner") }
}

public struct ZoneColors: Codable, Equatable, Sendable {
    public var followSystem = true
    public var highlight = "#0078D7"
    public var inactive = "#F5FCFF"
    public var border = "#FFFFFF"
    public var number = "#000000"
    public init() {}
}

public struct LayoutIndicator: Codable, Equatable, Sendable {
    public var on = true
    public var position: IndicatorPosition = .topCenter
    public var textColor = "#FFFFFF"
    public var backgroundColor = "#262626"
    public var textSize = 36
    public var padding = 12
    public var durationMs = 1500
    public init() {}
    public static let textSizeRange = 8...128
    public static let paddingRange = 0...64
    public static let durationRange = 300...10000
}

/// Grab and move settings.
public struct GrabSettings: Codable, Equatable, Sendable {
    /// Drag anywhere inside a window with these held (macOS's own hidden setting uses ⌃⌘ too).
    public var modifier: ModifierSet = [.control, .command]
    public var resizeWithModifier = true
    /// Held with the modifier: the far edge moves instead of the near one. Empty = off.
    public var oppositeEdgeKey: ModifierSet = .shift
    public var hoverMove = false
    public var hoverMoveModifier: ModifierSet = [.control, .shift]
    public var hoverResize = false
    public var hoverResizeModifier: ModifierSet = [.control, .option, .shift]
    public var hoverResizeMode: HoverResizeMode = .bottomRight
    public var showOutline = true
    public var showGeometry = false
    public var bringToFront = false
    public var excludedApps: [AppRef] = []
    /// Typed lines (app name, bundle id or part of a window title) for windows that are never grabbed.
    public var excludedText = ""
    /// Apps in front of which the modifier isn't touched at all.
    public var untouchedApps: [AppRef] = []
    /// Typed lines for front apps or windows in front of which the keys are left alone.
    public var untouchedText = ""
    public var skipFullScreenFront = true
    public init() {}

    /// Never grabbed: a listed app, or a typed line matching the app or the window title.
    public func isExcluded(appName: String?, bundleID: String?, title: String?) -> Bool {
        AppRef.matches(excludedApps, bundleID: bundleID, name: appName) || TextMatch.matches(excludedText, appName: appName, bundleID: bundleID, title: title)
    }

    /// Keys left alone in front of this app or window.
    public func isUntouched(appName: String?, bundleID: String?, title: String?) -> Bool {
        AppRef.matches(untouchedApps, bundleID: bundleID, name: appName) || TextMatch.matches(untouchedText, appName: appName, bundleID: bundleID, title: title)
    }

    /// Problems to show under the settings.
    public var warnings: [String] {
        var w: [String] = []
        if modifier.isEmpty { w.append(L("Choose at least one modifier key, or every drag would move windows.")) }
        if modifier == [.option] || modifier == [.command] {
            w.append(L("⌥-drag and ⌘-drag already mean something in many apps (copying, selecting). A pair such as ⌃⌘ is safer."))
        }
        if !oppositeEdgeKey.isEmpty && modifier.intersection(oppositeEdgeKey) == oppositeEdgeKey {
            w.append(L("The opposite-edge key is already part of the grab modifier, so it can't switch modes."))
        }
        if hoverMove && hoverResize && hoverMoveModifier == hoverResizeModifier {
            w.append(L("Hover move and hover resize use the same keys; moving wins."))
        }
        if hoverMove && hoverMoveModifier == [.control, .option] {
            w.append(L("⌃⌥ is what Grabwell Hotkeys uses for halves: holding it to press a Hotkeys shortcut would move the window under the pointer."))
        }
        return w
    }
}

/// Pin a copy on top settings.
public struct PinSettings: Codable, Equatable, Sendable {
    public var border = true
    public var borderFollowsAccent = true
    public var borderColor = "#0099CC"
    public var borderOpacity = 100
    public var borderThickness = 4
    public var sounds = true
    public var excludedApps: [AppRef] = []
    public var skipFullScreenFront = true
    /// Pin the copy again when the app's window comes back after the app reopens.
    public var repinOnReopen = false
    public init() {}
    public static let thicknessRange = 1...30
    /// Copy opacity steps.
    public static let opacitySteps = stride(from: 20, through: 100, by: 10).map { $0 }
}

/// What the palette shows, in order.
public struct PaletteItem: Codable, Hashable, Identifiable, Sendable {
    /// "placement.<name>", "grid", "menu" or "custom.<id>".
    public var id: String
    public var hidden: Bool
    public init(id: String, hidden: Bool = false) { self.id = id; self.hidden = hidden }
    public var isStandard: Bool { !id.hasPrefix("custom.") }
    public static let standard: [PaletteItem] = Placement.palette.map { PaletteItem(id: "placement.\($0.rawValue)") }
        + [PaletteItem(id: "grid"), PaletteItem(id: "menu")]
}

/// Every Window Zones setting (one JSON value). Part switches (drag, palette, edges, grab, pin) live in the app's
/// tool switches.
public struct ZonesSettings: Codable, Equatable, Sendable {
    // Drag to zone
    public var holdKeyToShow = true
    public var activationKey: ModifierSet = .shift
    public var mouseToggle: MouseToggle = .off
    public var middleClickMultiSelect = false
    public var multiSelectKey: ModifierSet = .command
    public var showOnAllDisplays = false
    public var overlapRule: OverlapRule = .smallest
    public var wheelSwitchesLayouts = false
    public var restoreSize: RestoreSize = .off
    public var modifierLayouts: [ModifierLayout] = []
    public var spanAllDisplays = false
    // Which windows
    public var includeChildWindows = false
    public var excludedApps: [AppRef] = []
    public var keepInZonesOnDisplayChange = true
    public var moveToNewShapes = false
    public var openInLastZone = false
    public var openOnPointerDisplay = false
    // Appearance
    public var colors = ZoneColors()
    public var opacity = 50
    public var showNumbers = true
    public var indicator = LayoutIndicator()
    // Keyboard
    public var keyboardMoves = false
    public var keyboardMode: ZoneMath.KeyboardMode = .zoneIndex
    public var keyboardAcrossDisplays = false
    public var switchStackedWindows = true
    public var quickLayoutSwitch = true
    public var flashOnQuickSwitch = true
    public var rotateAcrossDisplays = false
    public var editorOpensOn: EditorDisplay = .pointer
    // Edge snap
    public var edgeSnapDelay = 0.2
    public var ignoreSharedEdges = true
    public var edgeActions: [String: EdgeAction] = Dictionary(uniqueKeysWithValues: EdgeZone.allCases.map { ($0.rawValue, $0.defaultAction) })
    // Palette, grid and placement
    public var paletteButton: TitleButton = .zoom
    public var paletteDelay = 0.4
    public var paletteSize = 40
    public var titleClick: TitleClick = .normal
    public var paletteItems: [PaletteItem] = PaletteItem.standard
    public var customMenuOnHover = false
    public var gridColumns = 6
    public var gridRows = 4
    public var gridStart: GridChooser.Start = .nearWindow
    public var outline: OutlineStyle = .accent
    public var animateOutline = false
    /// 0 = off; up to 0.8 darkens the rest of the screen around the window being changed.
    public var dimOthers = 0.0
    public var animateMoves = false
    public var gap = 0
    public var gapAtEdges = true
    public var avoidStageManager = true
    public var customActions: [CustomAction] = CustomAction.starters
    // Grab and move, pin a copy
    public var grab = GrabSettings()
    public var pin = PinSettings()

    public init() {}

    public static let delayRange = 0.0...3.0
    public static let paletteSizeRange = 10...70

    public var gaps: Gaps { Gaps(size: Double(gap), atEdges: gapAtEdges) }

    public func edgeAction(_ z: EdgeZone) -> EdgeAction { edgeActions[z.rawValue] ?? z.defaultAction }

    /// The layout a held modifier picks during a drag (exact keys), if any.
    public func layout(forModifier m: ModifierSet) -> String? {
        modifierLayouts.first { $0.modifier == m && !m.isEmpty }?.layoutID
    }

    /// Whether zones show during a drag right now: the activation key (or its inverse), the mouse-button toggle
    /// (an either/or flip) and a modifier that picks a layout all count.
    public func zonesShown(held: ModifierSet, toggled: Bool) -> Bool {
        if layout(forModifier: held) != nil { return true }
        var on: Bool
        if holdKeyToShow { on = held.contains(activationKey) && !activationKey.isEmpty } else { on = !(held.contains(activationKey) && !activationKey.isEmpty) }
        if mouseToggle != .off && toggled { on.toggle() }
        if !holdKeyToShow && mouseToggle == .off && activationKey.isEmpty { on = true }
        return on
    }

    /// Settings that clash with each other, shown under the drag settings.
    public var warnings: [String] {
        var w: [String] = []
        for ml in modifierLayouts where ml.modifier == activationKey && holdKeyToShow {
            w.append(Lf(L("%@ both shows zones and picks a layout; the layout wins."), ml.modifier.display))
        }
        if multiSelectKey == activationKey { w.append(L("The key for several zones is the same as the key that shows zones.")) }
        return w
    }
}
