import CoreGraphics
import Foundation

/// One hold of the grab modifier, from pressing it to letting it go (grab and move). Decides whether a press may
/// grab, and whether it grabs at once:
/// - after a first grab, further presses during the same hold grab at once, and a press without movement does nothing;
/// - once a modifier-click went to an app (or a full-screen check let it through), the rest of the hold passes through;
///   presses on system surfaces and excluded apps don't count;
/// - another key pressed before any grab hands the modifier to the app until it is pressed again.
public struct GrabHold: Equatable, Sendable {
    public enum State: Equatable, Sendable { case idle, fresh, grabbed, passThrough }
    public private(set) var state: State = .idle
    public init() {}

    /// The grab modifier is held (true) or no longer held (false).
    public mutating func modifier(held: Bool) {
        if !held { state = .idle } else if state == .idle { state = .fresh }
    }

    /// A key other than a modifier went down while the modifier was held.
    public mutating func otherKey() {
        if state == .fresh || state == .idle { state = .passThrough }
    }

    /// A press went to the app as a normal click. Presses on system surfaces or excluded apps don't end the hold.
    public mutating func passedThrough(countsForHold: Bool) {
        guard countsForHold else { return }
        if state != .grabbed { state = .passThrough }
    }

    /// A press became a grab (moved past the drag distance).
    public mutating func grabbed() { state = .grabbed }

    /// Whether a press may start a grab.
    public var mayGrab: Bool { state != .passThrough }
    /// Whether a press grabs without waiting for the drag distance (and does nothing if it doesn't move).
    public var grabsAtOnce: Bool { state == .grabbed }
}

/// Where Revert goes back to. The frame from before our first change is kept while the window stays where we put
/// it; once the user moves or resizes it by hand, our next change remembers that new frame instead. No time limit;
/// closed windows are forgotten.
public struct RevertMemory: Equatable, Sendable {
    public private(set) var originals: [String: CGRect] = [:]
    public private(set) var lastSet: [String: CGRect] = [:]
    public static let tolerance: CGFloat = 4
    public init() {}

    /// Before we change a window: remember where it is unless we already know where it was before us.
    public mutating func willChange(_ key: String, current: CGRect?) {
        guard let current else { return }
        guard originals[key] != nil else { originals[key] = current; return }
        // Moved by hand since our last change: that place is the new "before".
        if let set = lastSet[key], !RevertMemory.same(set, current) { originals[key] = current }
    }

    /// We put the window here.
    public mutating func didChange(_ key: String, to r: CGRect) { lastSet[key] = r }

    public func original(_ key: String) -> CGRect? { originals[key] }

    public mutating func setOriginal(_ key: String, _ r: CGRect?) {
        originals[key] = r
        if r == nil { lastSet[key] = nil }
    }

    /// Keeps only the windows still open.
    public mutating func keepOnly(_ keys: Set<String>) {
        originals = originals.filter { keys.contains($0.key) }
        lastSet = lastSet.filter { keys.contains($0.key) }
    }

    public static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}

/// Typed lines that pick apps or windows (one per line): a line matches an app whose name or bundle id equals it, or
/// a window whose title contains it. Case doesn't matter; blank lines and spaces around a line are ignored.
public enum TextMatch {
    public static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public static func matches(_ text: String, appName: String?, bundleID: String?, title: String?) -> Bool {
        lines(text).contains { l in
            if let n = appName, n.caseInsensitiveCompare(l) == .orderedSame { return true }
            if let b = bundleID, b.caseInsensitiveCompare(l) == .orderedSame { return true }
            if let t = title, !t.isEmpty, t.range(of: l, options: .caseInsensitive) != nil { return true }
            return false
        }
    }
}
