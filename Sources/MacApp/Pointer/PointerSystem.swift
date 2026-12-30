import AppKit
import ApplicationServices
import ScreenCaptureKit
import ToolboxCore

/// One mouse or keyboard event as the pointer tools see it (from the event tap, the fallback monitors, or the
/// self-test).
struct PointerInput {
    enum Kind { case move, drag, down, up, flags, key, scroll }
    var kind: Kind
    /// Global top-left points.
    var point: CGPoint
    var secondary = false
    var delta = CGVector.zero
    var control = false, shift = false, command = false, option = false
    var keyCode: UInt16 = 0
}

/// Watches mouse and key events everywhere without holding any back: a listen-only event tap (Input Monitoring), or,
/// when macOS doesn't allow one, mouse-only monitors that need no permission.
final class PointerWatch {
    typealias Handler = (PointerInput) -> Void
    let handler: Handler
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var monitors: [Any] = []
    /// Keys and modifiers can be seen (false with the mouse-only fallback).
    private(set) var seesKeys = false

    init(handler: @escaping Handler) {
        self.handler = handler
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseDown, .leftMouseUp,
                                    .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .flagsChanged, .keyDown, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        if let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask,
                                        callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let w = Unmanaged<PointerWatch>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let p = w.port { CGEvent.tapEnable(tap: p, enable: true) }
                WatchStatus.shared.reenabled("pointer")
            } else if let i = PointerWatch.input(type, event) {
                w.handler(i)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: me) {
            self.port = port
            source = CFMachPortCreateRunLoopSource(nil, port, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            seesKeys = true
        } else {
            let mouse: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseDown,
                                               .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel]
            if let m = NSEvent.addGlobalMonitorForEvents(matching: mouse, handler: { [weak self] e in
                if let i = PointerWatch.input(e) { self?.handler(i) }
            }) { monitors.append(m) }
            // Our own windows (Settings, the jump map) don't reach the global monitors.
            if let m = NSEvent.addLocalMonitorForEvents(matching: mouse, handler: { [weak self] e in
                if let i = PointerWatch.input(e) { self?.handler(i) }
                return e
            }) { monitors.append(m) }
        }
    }

    static func input(_ type: CGEventType, _ e: CGEvent) -> PointerInput? {
        let kind: PointerInput.Kind
        var secondary = false
        switch type {
        case .mouseMoved: kind = .move
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: kind = .drag
        case .leftMouseDown: kind = .down
        case .rightMouseDown, .otherMouseDown: kind = .down; secondary = true
        case .leftMouseUp: kind = .up
        case .rightMouseUp, .otherMouseUp: kind = .up; secondary = true
        case .flagsChanged: kind = .flags
        case .keyDown: kind = .key
        case .scrollWheel: kind = .scroll
        default: return nil
        }
        let f = e.flags
        return PointerInput(kind: kind, point: e.location, secondary: secondary,
                            delta: CGVector(dx: e.getDoubleValueField(.mouseEventDeltaX), dy: e.getDoubleValueField(.mouseEventDeltaY)),
                            control: f.contains(.maskControl), shift: f.contains(.maskShift), command: f.contains(.maskCommand),
                            option: f.contains(.maskAlternate), keyCode: UInt16(e.getIntegerValueField(.keyboardEventKeycode)))
    }

    static func input(_ e: NSEvent) -> PointerInput? {
        let kind: PointerInput.Kind
        var secondary = false
        switch e.type {
        case .mouseMoved: kind = .move
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: kind = .drag
        case .leftMouseDown: kind = .down
        case .rightMouseDown, .otherMouseDown: kind = .down; secondary = true
        case .leftMouseUp: kind = .up
        case .rightMouseUp, .otherMouseUp: kind = .up; secondary = true
        case .scrollWheel: kind = .scroll
        default: return nil
        }
        let f = e.modifierFlags
        let hasDelta = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged].contains(e.type)
        return PointerInput(kind: kind, point: System.pointer, secondary: secondary,
                            delta: hasDelta ? CGVector(dx: e.deltaX, dy: e.deltaY) : .zero,
                            control: f.contains(.control), shift: f.contains(.shift), command: f.contains(.command), option: f.contains(.option))
    }

    func stop() {
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        port = nil; source = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
    }

    deinit { stop() }
}

/// Pointer Tools' part of the gateway: watching events, moving the pointer, clicking, the front app, motion settings,
/// screen thumbnails. In the self-test nothing is watched, moved, clicked or captured; it's recorded.
extension System {
    static var stubReduceMotion = false
    static private(set) var warpedTo: CGPoint?

    static func startPointerWatch(_ handler: @escaping PointerWatch.Handler) -> PointerWatch? {
        if selfTest { record("pointer watch"); return nil }
        return PointerWatch(handler: handler)
    }

    /// Moves the pointer (global top-left points).
    static func warpPointer(to p: CGPoint) {
        if selfTest { warpedTo = p; stubPointer = p; return record("warp \(Int(p.x)),\(Int(p.y))") }
        CGWarpMouseCursorPosition(p)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Clicks at a point (the gliding cursor). Needs Accessibility.
    static func postClick(at p: CGPoint) -> Bool {
        if selfTest { record("click \(Int(p.x)),\(Int(p.y))"); return true }
        guard AXIsProcessTrusted() else { return false }
        CGWarpMouseCursorPosition(p)
        let src = CGEventSource(stateID: .hidSystemState)
        for t in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
        return true
    }

    static var reduceMotion: Bool {
        if selfTest { return stubReduceMotion }
        return NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static var doubleClickInterval: TimeInterval { selfTest ? 0.5 : NSEvent.doubleClickInterval }

    /// Pictures of every display for Pointer Jump (Screen Recording); empty without the permission.
    static func captureDisplays(maxSide: Int) async -> [String: CGImage] {
        if selfTest { record("capture displays"); return [:] }
        guard CGPreflightScreenCaptureAccess(), let content = try? await SCShareableContent.current else { return [:] }
        var out: [String: CGImage] = [:]
        for d in content.displays {
            let cfg = SCStreamConfiguration()
            let scale = min(1, Double(maxSide) / Double(max(d.width, d.height)))
            cfg.width = max(16, Int(Double(d.width) * scale * 2))
            cfg.height = max(16, Int(Double(d.height) * scale * 2))
            cfg.showsCursor = false
            let filter = SCContentFilter(display: d, excludingWindows: ourOverlayWindows(in: content))
            guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) else { continue }
            let uuid = CGDisplayCreateUUIDFromDisplayID(d.displayID).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "display-\(d.displayID)"
            out[uuid] = img
        }
        return out
    }
}
