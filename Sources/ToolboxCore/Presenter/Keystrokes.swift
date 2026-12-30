import CoreGraphics
import Foundation

/// Modifier keys held with a key.
public struct KeyMods: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let control = KeyMods(rawValue: 1)
    public static let option = KeyMods(rawValue: 2)
    public static let shift = KeyMods(rawValue: 4)
    public static let command = KeyMods(rawValue: 8)
    public static let fn = KeyMods(rawValue: 16)
    public static let capsLock = KeyMods(rawValue: 32)

    /// The Mac's symbols in the usual order: ⌃ ⌥ ⇧ ⌘ (fn and Caps Lock only when asked).
    public func symbols(fn showFn: Bool = false) -> String {
        var s = ""
        if showFn && contains(.fn) { s += "fn " }
        if contains(.control) { s += "⌃" }
        if contains(.option) { s += "⌥" }
        if contains(.shift) { s += "⇧" }
        if contains(.command) { s += "⌘" }
        return s
    }
    /// ⌘ or ⌃ held: a shortcut.
    public var isShortcut: Bool { contains(.command) || contains(.control) }
    public var hasAny: Bool { !intersection([.control, .option, .shift, .command]).isEmpty }
}

/// One key going down (or up), as the keystroke display sees it.
public struct KeyPress: Equatable, Sendable {
    public var keyCode: UInt16
    /// What the key types with the modifiers applied.
    public var characters: String
    /// What it types without modifiers (for the glyph and capitals).
    public var plain: String
    public var mods: KeyMods
    public var isRepeat: Bool
    public init(keyCode: UInt16, characters: String, plain: String, mods: KeyMods = [], isRepeat: Bool = false) {
        self.keyCode = keyCode; self.characters = characters; self.plain = plain; self.mods = mods; self.isRepeat = isRepeat
    }
}

/// Names and glyphs for keys that don't type a visible character.
public enum KeyGlyphs {
    public static let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    /// The glyph of a special key, nil for keys that type a character.
    public static func special(_ code: UInt16, shift: Bool = false) -> String? {
        switch code {
        case 36: return "↩"
        case 76: return "⌤"
        case 48: return shift ? "⇤" : "⇥"
        case 49: return "␣"
        case 51: return "⌫"
        case 117: return "⌦"
        case 53: return "⎋"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 115: return "↖"
        case 119: return "↘"
        case 116: return "⇞"
        case 121: return "⇟"
        case 71: return "⌧"
        case 114: return "?⃝"
        case 122: return "F1"; case 120: return "F2"; case 99: return "F3"; case 118: return "F4"; case 96: return "F5"
        case 97: return "F6"; case 98: return "F7"; case 100: return "F8"; case 101: return "F9"; case 109: return "F10"
        case 103: return "F11"; case 111: return "F12"; case 105: return "F13"; case 107: return "F14"; case 113: return "F15"
        case 106: return "F16"; case 64: return "F17"; case 79: return "F18"; case 80: return "F19"; case 90: return "F20"
        default: return nil
        }
    }

    public static func isModifier(_ code: UInt16) -> Bool { modifierKeyCodes.contains(code) }

    /// The modifier a modifier key code stands for.
    public static func modifier(_ code: UInt16) -> KeyMods? {
        switch code {
        case 55, 54: return .command
        case 56, 60: return .shift
        case 58, 61: return .option
        case 59, 62: return .control
        case 63: return .fn
        case 57: return .capsLock
        default: return nil
        }
    }
}

/// The text a key press shows, and whether the chosen filter lets it through.
public enum KeyFormatter {
    public static func passes(_ k: KeyPress, _ f: KeyFilter) -> Bool {
        switch f {
        case .shortcuts: return k.mods.isShortcut
        case .modified: return k.mods.hasAny
        case .all: return true
        }
    }

    /// "⌘C", "⇧⌘Z", "a", "↩", "⇤" (⇧⇥), or with "Apply Modifiers" the typed character for ⇧/⌥ combinations.
    public static func text(_ k: KeyPress, applyModifiers: Bool) -> String {
        let shift = k.mods.contains(.shift)
        if let g = KeyGlyphs.special(k.keyCode, shift: shift) {
            // ⇧⇥ already says ⇧ in its glyph.
            var m = k.mods
            if k.keyCode == 48 { m.remove(.shift) }
            return m.symbols() + g
        }
        let onlyTyping = !k.mods.isShortcut
        if applyModifiers && onlyTyping {
            // ⇧ and ⌥ combinations show what they type.
            let c = k.characters.isEmpty ? k.plain : k.characters
            return c
        }
        let base = k.plain.isEmpty ? k.characters : k.plain
        let letter = (k.mods.isShortcut || shift) ? base.uppercased() : base
        return k.mods.symbols() + letter
    }
}

/// One bubble of the default style.
public struct KeyBubble: Equatable, Sendable, Identifiable {
    public var id: Int
    public var text: String
    public var isShortcut: Bool
    public var started: TimeInterval
    public var lastKey: TimeInterval
    public var isNote: Bool
}

/// The default style's bubbles: keys typed within the line-break delay join one bubble; a ⌘/⌃ shortcut always starts
/// a new one; bubbles stack, each lingers after its last key and then fades; the stack closes up as they go.
public struct KeyCaster: Equatable, Sendable {
    public private(set) var bubbles: [KeyBubble] = []
    private var nextID = 1
    /// While the overlay is being dragged, time stands still for fading.
    private var pausedAt: TimeInterval?
    public var lineBreakDelay: TimeInterval
    public var linger: TimeInterval
    public var fade: TimeInterval
    public static let maxBubbles = 8
    public init(lineBreakDelay: TimeInterval = 0.5, linger: TimeInterval = 2, fade: TimeInterval = 0.2) {
        self.lineBreakDelay = lineBreakDelay
        self.linger = linger
        self.fade = fade
    }

    public init(_ s: KeystrokeSettings) {
        self.init(lineBreakDelay: Double(s.lineBreakDelayMs) / 1000, linger: Double(s.lingerMs) / 1000, fade: Double(s.fadeMs) / 1000)
    }

    /// A linger of 0 counts as 2 s.
    public var effectiveLinger: TimeInterval { linger <= 0 ? 2 : linger }

    public mutating func add(_ text: String, shortcut: Bool, at t: TimeInterval) {
        guard !text.isEmpty else { return }
        if !shortcut, let last = bubbles.last, !last.isShortcut, !last.isNote, t - last.lastKey <= lineBreakDelay, alpha(last, at: t) >= 1 {
            bubbles[bubbles.count - 1].text += text
            bubbles[bubbles.count - 1].lastKey = t
            return
        }
        bubbles.append(KeyBubble(id: nextID, text: text, isShortcut: shortcut, started: t, lastKey: t, isNote: false))
        nextID += 1
        if bubbles.count > KeyCaster.maxBubbles { bubbles.removeFirst(bubbles.count - KeyCaster.maxBubbles) }
    }

    /// A message bubble (missing permission, secure input): never joined by keys.
    public mutating func note(_ text: String, at t: TimeInterval) {
        if let i = bubbles.firstIndex(where: { $0.isNote && $0.text == text }) {
            bubbles[i].lastKey = t
            return
        }
        bubbles.append(KeyBubble(id: nextID, text: text, isShortcut: true, started: t, lastKey: t, isNote: true))
        nextID += 1
    }

    /// 1 while lingering, falling to 0 over the fade time.
    public func alpha(_ b: KeyBubble, at t: TimeInterval) -> Double {
        let now = pausedAt ?? t
        let fadeStart = b.lastKey + effectiveLinger
        if now < fadeStart { return 1 }
        guard fade > 0 else { return 0 }
        return max(0, 1 - (now - fadeStart) / fade)
    }

    public mutating func prune(at t: TimeInterval) {
        guard pausedAt == nil else { return }
        let me = self
        bubbles.removeAll { me.alpha($0, at: t) <= 0 }
    }

    public func visible(at t: TimeInterval) -> [(KeyBubble, Double)] {
        bubbles.compactMap { b in let a = alpha(b, at: t); return a > 0 ? (b, a) : nil }
    }

    /// Fading is still running (the overlay needs frames).
    public func isFading(at t: TimeInterval) -> Bool { bubbles.contains { let a = alpha($0, at: t); return a > 0 && a < 1 } }

    /// The next moment something changes by itself (for a timer), nil when nothing is shown.
    public func nextChange(after t: TimeInterval) -> TimeInterval? {
        bubbles.map { max(t, $0.lastKey + effectiveLinger) }.min()
    }

    public mutating func pause(at t: TimeInterval) { if pausedAt == nil { pausedAt = t } }
    public mutating func resume(at t: TimeInterval) {
        guard let p = pausedAt else { return }
        let d = t - p
        for i in bubbles.indices { bubbles[i].lastKey += d }
        pausedAt = nil
    }
    public var isPaused: Bool { pausedAt != nil }

    public mutating func clear() { bubbles = [] }
}

/// The single-line style: one line of recent keys, cut from the left when long.
public struct KeyLine: Equatable, Sendable {
    public private(set) var text = ""
    public private(set) var lastKey: TimeInterval = 0
    public static let maxCharacters = 48
    public init() {}

    public mutating func add(_ s: String, shortcut: Bool, at t: TimeInterval, gap: TimeInterval) {
        guard !s.isEmpty else { return }
        if !text.isEmpty && (shortcut || t - lastKey > gap) && !text.hasSuffix(" ") { text += " " }
        text += s
        if shortcut { text += " " }
        if text.count > KeyLine.maxCharacters { text = String(text.suffix(KeyLine.maxCharacters)) }
        lastKey = t
    }

    public func alpha(at t: TimeInterval, linger: TimeInterval, fade: TimeInterval) -> Double {
        guard !text.isEmpty else { return 0 }
        let l = linger <= 0 ? 2 : linger
        let start = lastKey + l
        if t < start { return 1 }
        return fade > 0 ? max(0, 1 - (t - start) / fade) : 0
    }

    public mutating func clearIfFaded(at t: TimeInterval, linger: TimeInterval, fade: TimeInterval) {
        if alpha(at: t, linger: linger, fade: fade) <= 0 { text = "" }
    }

    public mutating func clear() { text = "" }
}

/// The "keys held now" style: modifier symbols while held, the key while it is down, nothing after release; key
/// repeat is ignored.
public struct HeldKeys: Equatable, Sendable {
    public private(set) var mods: KeyMods = []
    /// Keys down now, in the order pressed (key code → label).
    public private(set) var keys: [(UInt16, String)] = []
    public init() {}

    public static func == (a: HeldKeys, b: HeldKeys) -> Bool { a.mods == b.mods && a.keys.map(\.0) == b.keys.map(\.0) && a.keys.map(\.1) == b.keys.map(\.1) }

    public mutating func modifiersChanged(_ m: KeyMods) { mods = m }

    public mutating func keyDown(_ k: KeyPress, which: HeldKeysWhich) {
        guard !k.isRepeat, !keys.contains(where: { $0.0 == k.keyCode }) else { return }
        let special = KeyGlyphs.special(k.keyCode) != nil
        switch which {
        case .modifiers: return
        case .special: guard special else { return }
        case .all: break
        }
        let label = KeyGlyphs.special(k.keyCode) ?? (k.plain.isEmpty ? k.characters : k.plain).uppercased()
        keys.append((k.keyCode, label))
    }

    public mutating func keyUp(_ code: UInt16) { keys.removeAll { $0.0 == code } }

    public func text(includeFn: Bool) -> String {
        mods.symbols(fn: includeFn) + keys.map(\.1).joined()
    }

    public mutating func clear() { mods = []; keys = [] }
}

/// Where the keystroke overlay goes: the saved place when it is still on a screen, else bottom-left of the main
/// screen (the most common "nothing shows" case after a display change).
public enum KeyOverlayPlacement {
    public static let margin = 10.0
    public static let bottomGap = 60.0

    /// `size` of the overlay; result is its bottom-left corner in top-left points.
    public static func resolve(saved: CGPoint?, size: CGSize, displays: [CGRect], main: CGRect?) -> CGPoint {
        if let p = saved {
            // At least a corner of the overlay must be on some screen.
            let r = CGRect(x: p.x, y: p.y - max(size.height, 20), width: max(size.width, 40), height: max(size.height, 20))
            if displays.contains(where: { $0.intersection(r).width >= 20 && $0.intersection(r).height >= 10 }) { return p }
        }
        return defaultPoint(main: main ?? displays.first ?? CGRect(x: 0, y: 0, width: 1440, height: 900))
    }

    public static func defaultPoint(main: CGRect) -> CGPoint { CGPoint(x: main.minX + margin, y: main.maxY - bottomGap) }

    /// True when the saved place is used as is.
    public static func isOnScreen(_ saved: CGPoint, size: CGSize, displays: [CGRect]) -> Bool {
        resolve(saved: saved, size: size, displays: displays, main: CGRect(x: -99999, y: -99999, width: 1, height: 1)) == saved
    }
}
