import AppKit
import ApplicationServices
import ToolboxCore

/// Another app's window, as the window tools see it. Real windows go through Accessibility; the self-test uses
/// `FakeWindow`. Frames are in top-left global points (see ToolboxCore's Zones notes).
protocol WindowHandle: AnyObject {
    /// Stable while the window lives: pid plus the window's identity.
    var key: String { get }
    var pid: pid_t { get }
    var bundleID: String? { get }
    var appName: String { get }
    var title: String { get }
    var frame: CGRect? { get }
    /// AXStandardWindow, AXDialog, AXFloatingWindow, AXSystemDialog…
    var subrole: String { get }
    var canMove: Bool { get }
    var canResize: Bool { get }
    var isFullScreen: Bool { get }
    var isMinimized: Bool { get }
    /// Still open (closed windows stop answering).
    var isAlive: Bool { get }
    /// What a drag needs to know, read in one go; nil when a read didn't answer in time (a slow app), which is
    /// "don't know yet", never "refused" (BUG 42).
    var facts: WindowFacts? { get }
}

/// A window's kind, state and place as read at one moment.
struct WindowFacts: Equatable {
    var subrole: String
    var isFullScreen: Bool
    var canMove: Bool
    var frame: CGRect
    var isStandard: Bool { subrole == "AXStandardWindow" }
    var isChild: Bool { ["AXDialog", "AXFloatingWindow", "AXSystemFloatingWindow"].contains(subrole) }
}

extension WindowHandle {
    var isStandard: Bool { subrole == "AXStandardWindow" }
    var isChild: Bool { ["AXDialog", "AXFloatingWindow", "AXSystemFloatingWindow"].contains(subrole) }
    var label: String { title.isEmpty ? appName : "\(appName) – \(title)" }
}

/// A window reached through the Accessibility API.
final class AXWindow: WindowHandle {
    let element: AXUIElement
    let pid: pid_t
    private let app: NSRunningApplication?

    init(_ element: AXUIElement, pid: pid_t) {
        self.element = element
        self.pid = pid
        app = NSRunningApplication(processIdentifier: pid)
        AXUIElementSetMessagingTimeout(element, 0.3)
    }

    var key: String {
        var n: CFTypeRef?
        // AXWindowNumber isn't documented everywhere; fall back to the element's hash.
        if AXUIElementCopyAttributeValue(element, "_AXWindowNumber" as CFString, &n) == .success, let num = n as? Int { return "\(pid):\(num)" }
        return "\(pid):\(CFHash(element))"
    }
    var bundleID: String? { app?.bundleIdentifier }
    var appName: String { app?.localizedName ?? "?" }
    var title: String { string(kAXTitleAttribute) ?? "" }
    var subrole: String { string(kAXSubroleAttribute) ?? "" }

    var frame: CGRect? {
        guard let p = point(kAXPositionAttribute), let s = size(kAXSizeAttribute) else { return nil }
        return CGRect(origin: p, size: s)
    }

    var canMove: Bool { settable(kAXPositionAttribute) }
    var canResize: Bool { settable(kAXSizeAttribute) }

    var facts: WindowFacts? {
        // A missing attribute is an answer (no full screen on this kind of window); no answer in time is not.
        func answered(_ e: AXError) -> Bool { e == .success || e == .attributeUnsupported || e == .noValue }
        var sub: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &sub) == .success, let subrole = sub as? String else { return nil }
        var fs: CFTypeRef?
        let fsErr = AXUIElementCopyAttributeValue(element, "AXFullScreen" as CFString, &fs)
        guard answered(fsErr) else { return nil }
        var settable: DarwinBoolean = false
        let mvErr = AXUIElementIsAttributeSettable(element, kAXPositionAttribute as CFString, &settable)
        guard answered(mvErr), let frame else { return nil }
        return WindowFacts(subrole: subrole, isFullScreen: fsErr == .success && ((fs as? Bool) ?? false),
                           canMove: mvErr == .success && settable.boolValue, frame: frame)
    }
    var isFullScreen: Bool { bool("AXFullScreen") }
    var isMinimized: Bool { bool(kAXMinimizedAttribute) }
    /// Only "this window no longer exists" means closed; a busy app that misses the time limit (Finder right after
    /// its own drag) is still open (BUG 42: a timed-out read here used to skip the drop's placing without a word).
    var isAlive: Bool {
        var v: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &v) {
        case .success: return true
        case .invalidUIElement: return false
        // No answer: still open while its app runs (a quit app's windows can answer like this too).
        default: return app.map { !$0.isTerminated } ?? false
        }
    }

    func setFrame(_ r: CGRect) -> Bool {
        var origin = r.origin, size = r.size
        guard let pv = AXValueCreate(.cgPoint, &origin), let sv = AXValueCreate(.cgSize, &size) else { return false }
        // Size, place, then size again: macOS limits a size that wouldn't fit where the window was.
        let a = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sv)
        let b = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, pv)
        let c = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sv)
        return b == .success && (a == .success || c == .success || !canResize)
    }

    func setPosition(_ p: CGPoint) -> Bool {
        var origin = p
        guard let pv = AXValueCreate(.cgPoint, &origin) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, pv) == .success
    }

    func raise() {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        app?.activate()
    }

    func setFullScreen(_ on: Bool) {
        AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, on as CFBoolean)
    }

    private func string(_ a: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, a as CFString, &v) == .success else { return nil }
        return v as? String
    }
    private func bool(_ a: String) -> Bool {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, a as CFString, &v) == .success else { return false }
        return (v as? Bool) ?? false
    }
    private func settable(_ a: String) -> Bool {
        var s: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, a as CFString, &s) == .success && s.boolValue
    }
    private func point(_ a: String) -> CGPoint? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, a as CFString, &v) == .success, let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }
    private func size(_ a: String) -> CGSize? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, a as CFString, &v) == .success, let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }
}

/// A window that exists only in the self-test.
final class FakeWindow: WindowHandle {
    let key: String
    let pid: pid_t = 99999
    var bundleID: String?
    var appName: String
    var title: String
    var frame: CGRect?
    var subrole = "AXStandardWindow"
    var canMove = true
    var canResize = true
    var isFullScreen = false
    var isMinimized = false
    var isAlive = true
    /// Self-test: this many reads of `facts` time out first.
    var factsMisses = 0
    var facts: WindowFacts? {
        if factsMisses > 0 { factsMisses -= 1; return nil }
        return frame.map { WindowFacts(subrole: subrole, isFullScreen: isFullScreen, canMove: canMove, frame: $0) }
    }
    init(key: String, app: String = "Test App", bundleID: String? = "test.app", title: String = "Document", frame: CGRect) {
        self.key = key; appName = app; self.bundleID = bundleID; self.title = title; self.frame = frame
    }
}

/// What lies under the pointer: a window, maybe one of its title-bar buttons.
struct PointerTarget {
    var window: WindowHandle
    /// AXCloseButton, AXMinimizeButton, AXZoomButton, AXFullScreenButton, or nil.
    var buttonSubrole: String?
    var buttonFrame: CGRect?
}

extension System {
    // MARK: Displays

    /// Stand-in displays for the self-test and snapshots.
    static var stubDisplays: [DisplayInfo] = [
        DisplayInfo(key: "test-main", number: 1, name: "Test Display", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                    visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875), scale: 2),
    ]

    /// Every display, numbered left to right, frames in top-left points.
    static func displays() -> [DisplayInfo] {
        if selfTest { return Displays.numbered(stubDisplays) }
        guard let main = NSScreen.screens.first else { return [] }
        let h = main.frame.height
        let list = NSScreen.screens.map { s -> DisplayInfo in
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "display-\(id)"
            return DisplayInfo(key: uuid, number: 0, name: s.localizedName, frame: Displays.flip(s.frame, mainHeight: h),
                               visibleFrame: Displays.flip(s.visibleFrame, mainHeight: h), scale: Double(s.backingScaleFactor))
        }
        return Displays.numbered(list)
    }

    /// Height of the main display (for converting between AppKit and top-left coordinates).
    static var mainHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 900 }

    /// Top-left rectangle → AppKit screen rectangle.
    static func appKitRect(_ r: CGRect) -> CGRect { Displays.flip(r, mainHeight: selfTest ? 900 : mainHeight) }

    static var pointer: CGPoint {
        if selfTest { return stubPointer }
        return Displays.flip(NSEvent.mouseLocation, mainHeight: mainHeight)
    }
    static var stubPointer = CGPoint(x: 400, y: 300)

    // MARK: Windows

    static var stubFocused: WindowHandle?
    static var stubUnderPointer: WindowHandle?
    /// Self-test: this many window lookups under the pointer fail first, like a slow app missing the time limit.
    static var stubTargetMisses = 0
    static var stubWindows: [WindowHandle] = []

    private static let systemWide: AXUIElement = {
        let e = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(e, 0.25)
        return e
    }()

    /// Apps whose windows are system surfaces (never grabbed or zoned).
    static let systemApps: Set<String> = ["com.apple.dock", "com.apple.systemuiserver", "com.apple.controlcenter",
                                          "com.apple.notificationcenterui", "com.apple.WindowManager", "com.apple.Spotlight"]

    /// The front app's focused window.
    static func focusedWindow() -> WindowHandle? {
        if selfTest { return stubFocused }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        let a = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(a, 0.3)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(a, kAXFocusedWindowAttribute as CFString, &v) == .success, let v else { return nil }
        return AXWindow(v as! AXUIElement, pid: app.processIdentifier)
    }

    /// The window (and title-bar button) under a point; nil over the desktop, the Dock, menus and our own windows.
    static func target(at p: CGPoint) -> PointerTarget? {
        if ownWindowOnTop(at: p) { return nil }
        if selfTest {
            record("look under pointer")
            if stubTargetMisses > 0 { stubTargetMisses -= 1; return nil }
            return stubUnderPointer.map { PointerTarget(window: $0, buttonSubrole: nil, buttonFrame: nil) }
        }
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(p.x), Float(p.y), &el) == .success, let el else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(el, &pid)
        guard pid != getpid(), let app = NSRunningApplication(processIdentifier: pid),
              !systemApps.contains(app.bundleIdentifier ?? "") else { return nil }
        func attr(_ e: AXUIElement, _ a: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
        }
        let role = attr(el, kAXRoleAttribute) as? String
        if role == (kAXMenuRole as String) || role == (kAXMenuItemRole as String) || role == (kAXMenuBarRole as String) { return nil }
        var windowEl: AXUIElement?
        if role == (kAXWindowRole as String) { windowEl = el }
        else if let w = attr(el, kAXWindowAttribute) { windowEl = (w as! AXUIElement) }
        guard let windowEl else { return nil }
        let w = AXWindow(windowEl, pid: pid)
        var button: String?
        var buttonFrame: CGRect?
        if role == (kAXButtonRole as String), let sr = attr(el, kAXSubroleAttribute) as? String,
           ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(sr) {
            button = sr
            let b = AXWindow(el, pid: pid)
            buttonFrame = b.frame
        }
        return PointerTarget(window: w, buttonSubrole: button, buttonFrame: buttonFrame)
    }

    /// Standard windows of every app on the current Space (front to back is not guaranteed).
    static func visibleWindows() -> [WindowHandle] {
        if selfTest { return stubWindows }
        var out: [WindowHandle] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isHidden && app.processIdentifier != getpid() {
            let a = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(a, 0.3)
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(a, kAXWindowsAttribute as CFString, &v) == .success, let list = v as? [AXUIElement] else { continue }
            for el in list {
                let w = AXWindow(el, pid: app.processIdentifier)
                if w.isStandard && !w.isMinimized && !w.isFullScreen { out.append(w) }
            }
        }
        return out
    }

    /// The front window under a point, as the window server has it right now: its app and bounds. Fast (no app is
    /// asked), so a drag's start place can be read at the press, before a slow app answers (BUG 42).
    static func windowBounds(at p: CGPoint) -> (pid: pid_t, bounds: CGRect)? {
        if selfTest { return stubOwnWindowOnTop ? nil : stubUnderPointer.flatMap { w in w.frame.map { (w.pid, $0) } } }
        if ownWindowOnTop(at: p) { return nil }
        return frontToBackBounds().first { $0.pid != getpid() && $0.bounds.contains(p) }
    }

    /// Self-test: one of our own windows is the top one under the point.
    static var stubOwnWindowOnTop = false
    /// One of this app's own windows (normal or floating, not the click-through overlays high above) is the top one
    /// under the point. Window server only: nothing is asked. Accessibility must never ask our own app about a point
    /// over its window: the request is answered on our main thread, and during a live resize SwiftUI stopped the app
    /// (BUG 63 in run 16: SIGTRAP on dragging Preview Sample's bottom edge, right after "NSAccessibility Request").
    static func ownWindowOnTop(at p: CGPoint) -> Bool {
        if selfTest { return stubOwnWindowOnTop }
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        for d in info {
            guard let layer = d[kCGWindowLayer as String] as? Int, layer >= 0, layer < 20,
                  let b = d[kCGWindowBounds as String] as? [String: CGFloat],
                  CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).contains(p) else { continue }
            if (d[kCGWindowAlpha as String] as? Double ?? 1) <= 0 { continue }
            return (d[kCGWindowOwnerPID as String] as? pid_t) == getpid()
        }
        return false
    }

    /// Self-test: how the pressed window's app answers when a drag finds no window.
    static var stubAppAnswer: AXProbe.AppAnswer?
    /// Self-test: how `appWindow(pid:matching:)` answers (nil: no match).
    static var stubAppWindow: WindowHandle?
    /// The window of one app with these bounds, asked for with a 1 s limit per read (a drag's look, off the event
    /// watch; BUG 42 in run 10, where the 0.25 s lookup at a point missed on a busy Mac).
    static func appWindow(pid: pid_t, matching bounds: CGRect) -> WindowHandle? {
        if selfTest { return stubAppWindow }
        guard pid != getpid() else { return nil }
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 1.0)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(a, kAXWindowsAttribute as CFString, &v) == .success, let list = v as? [AXUIElement] else { return nil }
        for el in list {
            let w = AXWindow(el, pid: pid)
            AXUIElementSetMessagingTimeout(el, 1.0)
            guard let f = w.frame else { continue }
            if abs(f.minX - bounds.minX) <= 2 && abs(f.minY - bounds.minY) <= 2 && abs(f.width - bounds.width) <= 2 && abs(f.height - bounds.height) <= 2 { return w }
        }
        return nil
    }

    /// A number that changes when any other app's on-screen window moves, resizes, opens or closes (window server
    /// only, no Accessibility: cheap enough to ask every few seconds).
    static func windowLayoutSignature() -> Int {
        var h = Hasher()
        for w in frontToBackBounds() where w.pid != getpid() {
            h.combine(w.pid); h.combine(w.bounds.minX); h.combine(w.bounds.minY); h.combine(w.bounds.width); h.combine(w.bounds.height)
        }
        return h.finalize()
    }

    /// Windows in on-screen order, front first (CGWindowList; only numbers and bounds are read).
    static func frontToBackBounds() -> [(pid: pid_t, bounds: CGRect)] {
        if selfTest { return stubWindows.compactMap { w in w.frame.map { (w.pid, $0) } } }
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return info.compactMap { d in
            guard (d[kCGWindowLayer as String] as? Int) == 0, let pid = d[kCGWindowOwnerPID as String] as? pid_t,
                  let b = d[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            return (pid, CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0))
        }
    }

    /// Moves and resizes another app's window. In the self-test only fake windows move, and the move is recorded.
    @discardableResult
    static func setFrame(_ w: WindowHandle, _ r: CGRect) -> Bool {
        if selfTest {
            record("move \(w.title) \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))")
            if let f = w as? FakeWindow, f.canMove { f.frame = f.canResize ? r : CGRect(origin: r.origin, size: f.frame?.size ?? r.size); return true }
            return false
        }
        guard let a = w as? AXWindow else { return false }
        return a.setFrame(r)
    }

    @discardableResult
    static func setPosition(_ w: WindowHandle, _ p: CGPoint) -> Bool {
        if selfTest {
            record("position \(w.title) \(Int(p.x)),\(Int(p.y))")
            if let f = w as? FakeWindow, let fr = f.frame { f.frame = CGRect(origin: p, size: fr.size) }
            return true
        }
        return (w as? AXWindow)?.setPosition(p) ?? false
    }

    static func raise(_ w: WindowHandle) {
        if selfTest { return record("raise \(w.title)") }
        (w as? AXWindow)?.raise()
    }

    static func setFullScreen(_ w: WindowHandle, _ on: Bool) {
        if selfTest { record("full screen \(w.title) \(on)"); (w as? FakeWindow)?.isFullScreen = on; return }
        (w as? AXWindow)?.setFullScreen(on)
    }

    /// The front app fills a display in full screen (stands in for "Game Mode is on").
    static var frontAppIsFullScreen: Bool {
        if selfTest { return stubFullScreenFront }
        return focusedWindow()?.isFullScreen ?? false
    }
    static var stubFullScreenFront = false

    /// The modifier keys held right now, read from the system (an event tap can miss a release during an app switch).
    static var modifierFlagsNow: UInt64 {
        if selfTest { return stubModifierFlags }
        return CGEventSource.flagsState(.combinedSessionState).rawValue
    }
    static var stubModifierFlags: UInt64 = 0

    /// macOS's own window tiling (drag to the screen edge) and Stage Manager, read from the window manager's
    /// preferences (read only; we never change them).
    static var macOSTiling: (edgeTiling: Bool, stageManager: Bool) {
        if selfTest { return (true, false) }
        let d = UserDefaults(suiteName: "com.apple.WindowManager")
        let tiling = d?.object(forKey: "EnableTilingByEdgeDrag") as? Bool ?? true
        let stage = d?.bool(forKey: "GloballyEnabled") ?? false
        return (tiling, stage)
    }

    static func openDesktopAndDock() {
        if selfTest { return record("open pane desktop") }
        if let u = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") { NSWorkspace.shared.open(u) }
    }

    /// Haptic tap on Force Touch trackpads (editors).
    static func haptic() {
        if selfTest { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    // MARK: Event tap

    /// Starts watching (and, where needed, holding back) mouse and modifier events everywhere. Needs Accessibility.
    /// Returns nil in the self-test (recorded) or when macOS refuses.
    static func startEventTap(id: String = "zones", _ handler: @escaping EventTap.Handler) -> EventTap? {
        if selfTest { record("event tap"); return nil }
        return EventTap(id: id, handler: handler)
    }

    /// Posts a click we held back (a modifier-click that didn't become a drag), marked so our tap lets it through.
    static func replayClick(at p: CGPoint, button: CGMouseButton, flags: CGEventFlags) {
        if selfTest { return record("replay click") }
        let src = CGEventSource(stateID: .hidSystemState)
        let (down, up): (CGEventType, CGEventType) = button == .right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        for t in [down, up] {
            guard let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: button) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: EventTap.marker)
            e.post(tap: .cghidEventTap)
        }
    }
}

/// A session-wide event tap on mouse and modifier events. The handler returns false to hold an event back.
final class EventTap {
    typealias Handler = (CGEventType, CGEvent) -> Bool
    static let marker: Int64 = 0x4757_5442
    let handler: Handler
    let id: String
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    init?(id: String, handler: @escaping Handler) {
        self.handler = handler
        self.id = id
        let types: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                    .otherMouseDown, .otherMouseUp, .otherMouseDragged, .mouseMoved, .scrollWheel, .flagsChanged, .keyDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<EventTap>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let p = tap.port { CGEvent.tapEnable(tap: p, enable: true) }
                WatchStatus.shared.reenabled(tap.id)
                return Unmanaged.passUnretained(event)
            }
            if event.getIntegerValueField(.eventSourceUserData) == EventTap.marker { return Unmanaged.passUnretained(event) }
            return tap.handler(type, event) ? Unmanaged.passUnretained(event) : nil
        }, userInfo: me) else { return nil }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func stop() {
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        port = nil; source = nil
    }

    deinit { stop() }
}
