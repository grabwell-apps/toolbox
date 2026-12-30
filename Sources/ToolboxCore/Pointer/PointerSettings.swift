import Foundation

/// How Find My Pointer starts.
public enum FindActivation: String, Codable, CaseIterable, Sendable {
    case leftControlTwice, rightControlTwice, shake, shortcutOnly
    public var title: String {
        switch self {
        case .leftControlTwice: return L("Press left ⌃ twice")
        case .rightControlTwice: return L("Press right ⌃ twice")
        case .shake: return L("Shake the mouse")
        case .shortcutOnly: return L("Only the shortcut")
        }
    }
}

public enum HighlightStyle: String, Codable, CaseIterable, Sendable {
    case spotlight, circle, ripple
    public var title: String {
        switch self {
        case .spotlight: return L("Spotlight")
        case .circle: return L("Circle")
        case .ripple: return L("Ripple")
        }
    }
}

public enum HaloShape: String, Codable, CaseIterable, Sendable {
    case circle, ring, square
    public var title: String { self == .circle ? L("Circle") : self == .ring ? L("Ring") : L("Rounded square") }
}

public enum BorderStyle: String, Codable, CaseIterable, Sendable {
    case none, solid, dashed
    public var title: String { self == .none ? L("None") : self == .solid ? L("Solid") : L("Dashed") }
}

public enum LineOrientation: String, Codable, CaseIterable, Sendable {
    case both, vertical, horizontal
    public var title: String { self == .both ? L("Both lines") : self == .vertical ? L("Vertical only") : L("Horizontal only") }
    public var vertical: Bool { self != .horizontal }
    public var horizontal: Bool { self != .vertical }
}

public enum WrapActivation: String, Codable, CaseIterable, Sendable {
    case always, holdControl, holdShift
    public var title: String {
        switch self {
        case .always: return L("Always")
        case .holdControl: return L("Only while holding ⌃")
        case .holdShift: return L("Only while holding ⇧")
        }
    }
}

public enum JumpStyle: String, Codable, CaseIterable, Sendable {
    case compact, bezelled, custom
    public var title: String { self == .compact ? L("Compact") : self == .bezelled ? L("Bezelled") : L("Custom") }
}

/// Colours are "#RRGGBBAA" (alpha last) or "#RRGGBB".
public struct FindSettings: Codable, Equatable, Sendable {
    public var activation = FindActivation.leftControlTwice
    /// The double press needs ⌘ held as well.
    public var requireCommand = false
    public var shakeDistance = 1000
    public var shakeInterval = 1000
    /// Percent of the screen diagonal the shake must travel within the interval.
    public var shakeSensitivity = 400
    public var backgroundColor = "#000000B4"
    public var spotlightColor = "#FFFFFF00"
    public var radius = 100
    public var zoom = 9
    public var animationMs = 500
    /// Ends this long after the mouse stops.
    public var idleDismissMs = 1000
    /// Don't start while a full-screen app is in front (the Mac's nearest to "a game is running").
    public var skipFullScreen = true
    public var excludedApps: [AppRef] = []
    public init() {}
}

public struct HighlighterSettings: Codable, Equatable, Sendable {
    public var style = HighlightStyle.ripple
    public var primaryColor = "#00FF0080"
    public var secondaryColor = "#0000FF80"
    /// Follows the pointer all the time; fully transparent = off (Spotlight and Circle).
    public var alwaysColor = "#FFFF0000"
    public var radius = 30
    public var fadeDelayMs = 400
    public var fadeMs = 400
    public var rippleSize = 60
    public var rippleIntensity = 0.7
    public var rippleMs = 480
    public var followWhileHeld = true
    public var crosshairsOnRightRelease = false
    public var onAtStart = false
    public init() {}
    public static let radiusRange = 5...200
    public static let rippleSizeRange = 10...300
    public static let rippleIntensityRange = 0.15...1.35
    public static let rippleMsRange = 60...2000
}

/// Always-on halo around the pointer.
public struct HaloSettings: Codable, Equatable, Sendable {
    public var shape = HaloShape.circle
    public var size = 60
    public var color = "#FFD60A"
    public var opacity = 0.35
    public var border = BorderStyle.solid
    public var borderColor = "#FFD60A"
    public var borderWidth = 2
    public var glow = false
    public var pulseOnClick = true
    /// Shows only briefly when clicking.
    public var onlyOnClick = false
    /// Hides after the mouse has been still this long (seconds; 0 = never).
    public var hideWhenIdle = 0
    public var onAtStart = false
    public init() {}
    public static let sizeRange = 20...300
}

/// The rest of the screen darkened around the pointer, until turned off.
public struct SpotlightSettings: Codable, Equatable, Sendable {
    public var shape = HaloShape.circle
    public var size = 140
    /// 0–1.
    public var dim = 0.6
    public init() {}
    public static let sizeRange = 40...600
}

public struct CrosshairsSettings: Codable, Equatable, Sendable {
    public var color = "#FF0000"
    public var opacity = 0.75
    public var gap = 20
    public var thickness = 5
    public var borderColor = "#FFFFFF"
    public var borderSize = 1
    public var orientation = LineOrientation.both
    public var fixedLength = false
    public var length = 400
    public var onAtStart = false
    public init() {}
}

public struct JumpLook: Codable, Equatable, Sendable {
    public var backgroundTop = "#2C2C2E"
    public var backgroundBottom = "#1C1C1E"
    public var borderWidth = 2
    public var borderColor = "#8E8E93"
    public var border3D = 0
    public var padding = 8
    public var bezelWidth = 0
    public var bezelColor = "#000000"
    public var bezel3D = 0
    public var spacing = 6
    public var screenColor = "#3A3A3C"
    public init() {}

    public static let compact = JumpLook()
    public static var bezelled: JumpLook {
        var l = JumpLook()
        l.backgroundTop = "#E5E5EA"; l.backgroundBottom = "#C7C7CC"; l.borderColor = "#636366"; l.border3D = 2
        l.padding = 14; l.bezelWidth = 6; l.bezelColor = "#1C1C1E"; l.bezel3D = 1; l.spacing = 12
        return l
    }
}

public struct JumpSettings: Codable, Equatable, Sendable {
    public var maxWidth = 1600
    public var maxHeight = 1200
    public var style = JumpStyle.compact
    public var custom = JumpLook()
    public init() {}
    public static let minSize = (w: 160, h: 120)
    public var look: JumpLook { style == .compact ? .compact : style == .bezelled ? .bezelled : custom }
}

public struct WrapSettings: Codable, Equatable, Sendable {
    public var orientation = LineOrientation.both
    public var activation = WrapActivation.always
    public var offWhileDragging = true
    public var offWithOneDisplay = false
    public var offFullScreen = false
    public var onAtStart = true
    public init() {}
}

public struct GlidingSettings: Codable, Equatable, Sendable {
    public var speed = 25
    public var slowSpeed = 5
    public var color = "#FF3B30"
    public init() {}
    public static let speedRange = 1...100
}

/// Pointer Tools' settings (one JSON value).
public struct PointerSettings: Codable, Equatable, Sendable {
    public var find = FindSettings()
    public var highlighter = HighlighterSettings()
    public var halo = HaloSettings()
    public var spotlight = SpotlightSettings()
    public var crosshairs = CrosshairsSettings()
    public var jump = JumpSettings()
    public var wrap = WrapSettings()
    public var gliding = GlidingSettings()
    public init() {}
}
