import CoreGraphics
import Foundation

// MARK: Keystroke display

/// Which keys the bubbles show.
public enum KeyFilter: String, Codable, CaseIterable, Sendable {
    /// ⌘ or ⌃ held (⌥ or ⇧ alone don't make a shortcut).
    case shortcuts
    /// Any of ⌃ ⌥ ⇧ ⌘ held.
    case modified
    case all
    public var title: String {
        switch self {
        case .shortcuts: return L("Shortcuts only (⌘ or ⌃ held)")
        case .modified: return L("Keys pressed with any modifier")
        case .all: return L("Every key")
        }
    }
}

/// How the keys are shown.
public enum KeyStyle: String, Codable, CaseIterable, Sendable {
    /// Bubbles that stack, linger and fade.
    case bubbles
    /// One compact line.
    case singleLine
    /// Only the keys held right now, cleared on release.
    case heldKeys
    public var title: String {
        switch self {
        case .bubbles: return L("Bubbles")
        case .singleLine: return L("Single line")
        case .heldKeys: return L("Keys held now")
        }
    }
}

/// Mouse clicks next to the keys.
public enum ClickDisplay: String, Codable, CaseIterable, Sendable {
    case off, inBubble, ring, both
    public var title: String {
        switch self {
        case .off: return L("Don't show clicks")
        case .inBubble: return L("In the key bubbles")
        case .ring: return L("As a ring at the pointer")
        case .both: return L("Both")
        }
    }
    public var bubble: Bool { self == .inBubble || self == .both }
    public var ring: Bool { self == .ring || self == .both }
}

/// What the "keys held now" style shows.
public enum HeldKeysWhich: String, Codable, CaseIterable, Sendable {
    case modifiers, special, all
    public var title: String {
        switch self {
        case .modifiers: return L("Modifier keys only")
        case .special: return L("Modifiers and special keys")
        case .all: return L("Every key")
        }
    }
}

/// A point in global top-left coordinates (Codable without CoreGraphics' own coding, so old files stay readable).
public struct SavedPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public init(_ p: CGPoint) { x = Double(p.x); y = Double(p.y) }
    public var point: CGPoint { CGPoint(x: x, y: y) }
}

public struct KeystrokeSettings: Codable, Equatable, Sendable {
    /// Off by default: a presenter tool shouldn't show keys unasked (decision 25 Dec 2026).
    public var startAtLaunch = false
    public var style: KeyStyle = .bubbles
    public var filter: KeyFilter = .shortcuts
    /// ⇧ and ⌥ combinations show the character they type instead of the symbols.
    public var applyModifiers = false
    public var fontSize = 16
    /// Keys typed within this pause join the same bubble.
    public var lineBreakDelayMs = 500
    /// How long a bubble stays after its last key (0 counts as 2 s).
    public var lingerMs = 2000
    public var fadeMs = 200
    public var bubbleColor = "#000000CC"
    public var textColor = "#FFFFFFFF"
    public var clicks: ClickDisplay = .off
    /// Single-line style: every key (on, the default) or only ⌘/⌃ shortcuts.
    public var singleLineAllKeys = true
    /// Keys held now.
    public var heldWhich: HeldKeysWhich = .all
    public var heldIncludeFn = true
    public var heldAnchorRight = false
    public var heldFontSize = 80
    public var heldBubbleSize = 100
    public var heldCornerRadius = 10
    public var heldShadow = true
    /// Bottom-left corner of the overlay (left or right edge for "keys held now" anchored right), top-left points.
    public var position: SavedPoint?
    public init() {}

    public static let fontRange = 10...72
    public static let delayRange = 0...3000
    public static let lingerRange = 0...10000
    public static let fadeRange = 0...3000
    public static let heldFontRange = 20...200
    public static let heldBubbleRange = 40...240
}

// MARK: Drawing

/// Pen colours with their keys (one source of truth: the keys list, the help overlay and Settings read it).
public enum PenColor: String, Codable, CaseIterable, Sendable {
    case red, green, blue, orange, yellow, pink, white, black
    public var key: Character {
        switch self {
        case .red: return "r"
        case .green: return "g"
        case .blue: return "b"
        case .orange: return "o"
        case .yellow: return "y"
        case .pink: return "p"
        case .white: return "w"
        case .black: return "k"
        }
    }
    public var hex: String {
        switch self {
        case .red: return "#FF2D2D"
        case .green: return "#22C55E"
        case .blue: return "#2F7BFF"
        case .orange: return "#FF8C1A"
        case .yellow: return "#FFE01A"
        case .pink: return "#FF4FC3"
        case .white: return "#FFFFFF"
        case .black: return "#000000"
        }
    }
    public var title: String {
        switch self {
        case .red: return L("Red")
        case .green: return L("Green")
        case .blue: return L("Blue")
        case .orange: return L("Orange")
        case .yellow: return L("Yellow")
        case .pink: return L("Pink")
        case .white: return L("White")
        case .black: return L("Black")
        }
    }
    public static func forKey(_ c: Character) -> PenColor? {
        let l = Character(c.lowercased())
        return allCases.first { $0.key == l }
    }
}

/// The tool chosen in the palette (shapes can also be picked by keys held when the button goes down).
public enum DrawTool: String, Codable, CaseIterable, Sendable {
    case pen, line, arrow, rectangle, ellipse, text, eraser
    public var title: String {
        switch self {
        case .pen: return L("Pen")
        case .line: return L("Line")
        case .arrow: return L("Arrow")
        case .rectangle: return L("Rectangle")
        case .ellipse: return L("Ellipse")
        case .text: return L("Text")
        case .eraser: return L("Eraser")
        }
    }
    public var symbol: String {
        switch self {
        case .pen: return "scribble"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .text: return "textformat"
        case .eraser: return "eraser"
        }
    }
}

/// When drawings remove themselves.
public enum AutoErase: String, Codable, CaseIterable, Sendable {
    case never, immediately, afterSeconds
    public var title: String {
        switch self {
        case .never: return L("Never")
        case .immediately: return L("As soon as the stroke ends")
        case .afterSeconds: return L("After a few seconds")
        }
    }
}

/// The key that lets clicks through to the apps underneath while it is held (live drawing only).
public enum PassThroughKey: String, Codable, CaseIterable, Sendable {
    case fn, capsLock, none
    public var title: String {
        switch self {
        case .fn: return L("fn (hold)")
        case .capsLock: return L("Caps Lock (while on)")
        case .none: return L("None")
        }
    }
}

public struct DrawSettings: Codable, Equatable, Sendable {
    public var color: PenColor = .red
    public var width = 5
    public var textSize = 32
    public var autoErase: AutoErase = .never
    public var autoEraseSeconds = 3
    /// A press of the draw shortcut shorter than this is a tap: drawing stays on until Esc or the shortcut again. A
    /// longer press is a hold: drawing ends when the key is released.
    public var tapMs = 350
    /// After a held draw key is released, the drawings stay this long over the live screen (0 = until cleared).
    public var keepAfterReleaseSeconds = 4
    public var passThrough: PassThroughKey = .fn
    /// Draw on a still picture of the screen instead of over the live screen (needs Screen Recording).
    public var freezeScreen = false
    public var showPalette = true
    public var showToolHint = true
    /// Drawings left on screen come back the next time drawing starts (until cleared).
    public var rememberDrawings = false
    /// Filled shapes (⌥ held when the button goes down) use this opacity.
    public var fillOpacity = 0.3
    /// Colours on the keys 1–5 (6 is a random gradient).
    public var favourites: [String] = PenFavourites.defaults
    public init() {}

    public static let widthRange = 1...40
    public static let textSizeRange = 10...160
}

// MARK: Zoom

public enum ZoomImageFormat: String, Codable, CaseIterable, Sendable {
    case png, jpeg, heic
    public var title: String { self == .png ? "PNG" : self == .jpeg ? "JPEG" : "HEIC" }
    public var fileExtension: String { self == .png ? "png" : self == .jpeg ? "jpg" : "heic" }
}

public struct ZoomSettings: Codable, Equatable, Sendable {
    public var initialLevel = 2.0
    public var animate = true
    /// Smooth (on) or pixelated (off) when magnified.
    public var smooth = true
    public var saveFormat: ZoomImageFormat = .png
    /// Save the picture at the screen's real size instead of as zoomed.
    public var saveActualSize = false
    /// The camera shutter sound when a picture is copied or saved.
    public var shutterSound = true
    public init() {}

    public static let levels: [Double] = [1.25, 1.5, 1.75, 2, 3, 4]
}

// MARK: Break timer

/// Where the countdown sits.
public enum GridPosition: String, Codable, CaseIterable, Sendable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
    public var column: Int { [0, 1, 2, 0, 1, 2, 0, 1, 2][GridPosition.allCases.firstIndex(of: self)!] }
    public var row: Int { GridPosition.allCases.firstIndex(of: self)! / 3 }
    public var title: String {
        switch self {
        case .topLeft: return L("Top left")
        case .top: return L("Top")
        case .topRight: return L("Top right")
        case .left: return L("Left")
        case .center: return L("Centre")
        case .right: return L("Right")
        case .bottomLeft: return L("Bottom left")
        case .bottom: return L("Bottom")
        case .bottomRight: return L("Bottom right")
        }
    }
}

public enum BreakBackground: String, Codable, CaseIterable, Sendable {
    case solid, fadedDesktop, image
    public var title: String {
        switch self {
        case .solid: return L("Plain colour")
        case .fadedDesktop: return L("Faded desktop")
        case .image: return L("Picture file")
        }
    }
}

public struct BreakSettings: Codable, Equatable, Sendable {
    public var minutes = 10
    public var showElapsed = true
    public var playSound = false
    /// Empty: the built-in "Glass" sound.
    public var soundFile = ""
    /// Starts the screen saver when the break starts (it locks the Mac when "Require password" is set to Immediately).
    public var screenSaverAtStart = false
    public var opacity = 100
    public var position: GridPosition = .center
    public var background: BreakBackground = .solid
    public var imageFile = ""
    public var scaleImage = true
    public var textColor = PenColor.red.hex
    public var backgroundColor = "#101010"
    public init() {}

    public static let minuteRange = 1...99
    public static let opacityRange = 10...100
}

/// Presenter Tools' settings (one JSON value under `settings.tool.presenter`).
public struct PresenterSettings: Codable, Equatable, Sendable {
    public var keys = KeystrokeSettings()
    public var draw = DrawSettings()
    public var zoom = ZoomSettings()
    public var breakTimer = BreakSettings()
    /// Font for typed text and the break timer ("" = the system font).
    public var fontName = ""
    public var fontBold = true
    public init() {}
}
