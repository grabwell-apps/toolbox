import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ScreenCaptureKit
import ToolboxCore

/// One key or click as the keystroke display sees it.
struct KeyInput {
    enum Kind { case down, up, flags, mouseDown, mouseUp, mouseDrag }
    var kind: Kind
    var press: KeyPress
    /// Global top-left points (clicks).
    var point: CGPoint = .zero
}

/// Listens to keys and clicks everywhere without holding any back (a listen-only event tap: Input Monitoring).
/// macOS never passes keys typed into password fields (secure input) to it.
final class KeyWatch {
    typealias Handler = (KeyInput) -> Void
    let handler: Handler
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    /// nil when macOS refuses the tap (no Input Monitoring).
    init?(handler: @escaping Handler) {
        self.handler = handler
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                    .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask,
                                           callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let w = Unmanaged<KeyWatch>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let p = w.port { CGEvent.tapEnable(tap: p, enable: true) }
                WatchStatus.shared.reenabled("presenter")
            } else if let i = KeyWatch.input(type, event) {
                w.handler(i)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: me) else { return nil }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    static func mods(_ f: CGEventFlags) -> KeyMods {
        var m: KeyMods = []
        if f.contains(.maskControl) { m.insert(.control) }
        if f.contains(.maskAlternate) { m.insert(.option) }
        if f.contains(.maskShift) { m.insert(.shift) }
        if f.contains(.maskCommand) { m.insert(.command) }
        if f.contains(.maskSecondaryFn) { m.insert(.fn) }
        if f.contains(.maskAlphaShift) { m.insert(.capsLock) }
        return m
    }

    static func input(_ type: CGEventType, _ e: CGEvent) -> KeyInput? {
        let code = UInt16(e.getIntegerValueField(.keyboardEventKeycode))
        var m = mods(e.flags)
        // Arrow and function keys carry fn on Mac keyboards; it isn't something the user pressed.
        if KeyGlyphs.special(code) != nil && type != .flagsChanged { m.remove(.fn) }
        var chars = "", plain = ""
        if type == .keyDown || type == .keyUp, let ns = NSEvent(cgEvent: e) {
            chars = ns.characters ?? ""
            plain = ns.charactersIgnoringModifiers ?? ""
            // ⇧ changes charactersIgnoringModifiers; ask for the unshifted one.
            if m.contains(.shift), let u = ns.characters(byApplyingModifiers: []) { plain = u }
        }
        // Control characters aren't anything to show.
        chars = String(chars.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }.map(Character.init))
        plain = String(plain.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }.map(Character.init))
        let press = KeyPress(keyCode: code, characters: chars, plain: plain, mods: m, isRepeat: e.getIntegerValueField(.keyboardEventAutorepeat) != 0)
        switch type {
        case .keyDown: return KeyInput(kind: .down, press: press)
        case .keyUp: return KeyInput(kind: .up, press: press)
        case .flagsChanged: return KeyInput(kind: .flags, press: press)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: return KeyInput(kind: .mouseDown, press: press, point: e.location)
        case .leftMouseUp, .rightMouseUp, .otherMouseUp: return KeyInput(kind: .mouseUp, press: press, point: e.location)
        case .leftMouseDragged, .rightMouseDragged: return KeyInput(kind: .mouseDrag, press: press, point: e.location)
        default: return nil
        }
    }

    func stop() {
        if let port { CGEvent.tapEnable(tap: port, enable: false); CFMachPortInvalidate(port) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        port = nil; source = nil
    }

    deinit { stop() }
}

/// Presenter Tools' part of the gateway: the key listener, permission questions, screen pictures, sounds, the
/// screen saver, overlays coming to the front, the current modifier keys. In the self-test nothing is listened to,
/// captured, played or shown; it's recorded and answered from stubs.
extension System {
    static var stubSecureInput = false
    /// The self-test's answer to "would macOS give us the key listener?".
    static var stubKeyWatchAllowed = true
    static var stubModifiers: KeyMods = []
    static var stubScreenImage: CGImage?
    static var stubSoundFileOK = true

    static var secureInputOn: Bool { selfTest ? stubSecureInput : IsSecureEventInputEnabled() }

    /// Starts the key listener; nil when macOS refuses (the first refusal makes macOS show its own prompt).
    static func startKeyWatch(_ handler: @escaping KeyWatch.Handler) -> (KeyWatch?, Bool) {
        if selfTest { record("key watch"); return (nil, stubKeyWatchAllowed) }
        let w = KeyWatch(handler: handler)
        return (w, w != nil)
    }

    /// Asks macOS for Input Monitoring (its own prompt); only when the user presses our button.
    static func requestInputMonitoring() {
        if selfTest { return record("request input monitoring") }
        _ = CGRequestListenEventAccess()
    }

    /// Asks macOS for Screen Recording (its own prompt); only when the user presses our button.
    static func requestScreenRecording() {
        if selfTest { return record("request screen recording") }
        _ = CGRequestScreenCaptureAccess()
    }

    /// The modifier keys held now (fn and Caps Lock for letting clicks through while drawing). Needs no permission.
    static var currentModifiers: KeyMods {
        if selfTest { return stubModifiers }
        let f = NSEvent.modifierFlags
        var m: KeyMods = []
        if f.contains(.control) { m.insert(.control) }
        if f.contains(.option) { m.insert(.option) }
        if f.contains(.shift) { m.insert(.shift) }
        if f.contains(.command) { m.insert(.command) }
        if f.contains(.function) { m.insert(.fn) }
        if f.contains(.capsLock) { m.insert(.capsLock) }
        return m
    }

    /// Our windows that a screen picture leaves out: overlays, panels and menus (pop-up menu level and up: the drawing
    /// and zoom cover, keystrokes, pointer overlays, Pointer Jump). Our ordinary windows (Settings, tool windows, pinned
    /// copies) stay in the picture, like any other app's (BUG 45, BUG 46).
    static func ourOverlayWindows(in content: SCShareableContent) -> [SCWindow] {
        content.windows.filter { $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier && isOverlayLayer($0.windowLayer) }
    }

    static func isOverlayLayer(_ layer: Int) -> Bool { layer >= NSWindow.Level.popUpMenu.rawValue }

    /// A still picture of one display (Screen Recording), our overlays left out; nil without the permission.
    static func captureScreen(_ display: DisplayInfo, completion: @escaping (CGImage?) -> Void) {
        if selfTest {
            record("capture screen")
            return completion(permissionStatus(.screenRecording) == .granted ? (stubScreenImage ?? testPicture(display.frame.size)) : nil)
        }
        guard CGPreflightScreenCaptureAccess() else { return completion(nil) }
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
                return await MainActor.run { completion(nil) }
            }
            let target = content.displays.first { d in
                let uuid = CGDisplayCreateUUIDFromDisplayID(d.displayID).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "display-\(d.displayID)"
                return uuid == display.key
            } ?? content.displays.first
            guard let d = target else { return await MainActor.run { completion(nil) } }
            let ours = ourOverlayWindows(in: content)
            let cfg = SCStreamConfiguration()
            cfg.width = Int(Double(d.width) * display.scale)
            cfg.height = Int(Double(d.height) * display.scale)
            cfg.showsCursor = false
            let filter = SCContentFilter(display: d, excludingWindows: ours)
            let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            await MainActor.run { completion(img) }
        }
    }

    /// A made-up screen (stripes and a grid) for tests and snapshots.
    static func testPicture(_ size: CGSize) -> CGImage? {
        let w = max(16, Int(size.width)), h = max(16, Int(size.height))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.93, green: 0.94, blue: 0.96, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.45, blue: 0.85, alpha: 1))
        ctx.fill(CGRect(x: 0, y: h - 28, width: w, height: 28))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: w / 8, y: h / 6, width: w * 3 / 4, height: h * 2 / 3))
        ctx.setStrokeColor(CGColor(red: 0.6, green: 0.62, blue: 0.66, alpha: 1))
        for i in stride(from: h / 6 + 40, to: h * 5 / 6, by: 36) {
            ctx.fill(CGRect(x: w / 8 + 40, y: i, width: w / 2, height: 10))
            ctx.setFillColor(CGColor(red: 0.75, green: 0.77, blue: 0.8, alpha: 1))
        }
        return ctx.makeImage()
    }

    /// Plays the break timer's sound: a file, or the built-in "Glass". False when the file can't be read.
    static func playSound(file: String) -> Bool {
        if selfTest {
            record("sound \(file.isEmpty ? "Glass" : (file as NSString).lastPathComponent)")
            return file.isEmpty || stubSoundFileOK
        }
        if file.isEmpty { NSSound(named: "Glass")?.play(); return true }
        guard let s = NSSound(contentsOf: URL(fileURLWithPath: file), byReference: true) else { return false }
        s.play()
        return true
    }

    static func fileReadable(_ path: String) -> Bool {
        if selfTest && !path.hasPrefix(scratchRoot?.path ?? "/nonexistent") { return stubSoundFileOK }
        return FileManager.default.isReadableFile(atPath: path)
    }

    /// Puts an overlay panel in front (and makes it key when it takes keys). Recorded only in the self-test.
    static func showOverlay(_ w: NSWindow, name: String, key: Bool) {
        if selfTest { return record("overlay \(name)") }
        if key {
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
        } else {
            w.orderFrontRegardless()
        }
    }

    static func hideOverlay(_ w: NSWindow?, name: String) {
        if selfTest { return record("overlay hide \(name)") }
        w?.orderOut(nil)
    }

    /// Copies a picture to the clipboard.
    static func copyImage(_ png: Data) {
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        if selfTest { record("copy image") }
    }
}
