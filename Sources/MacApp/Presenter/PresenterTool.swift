import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// Presenter Tools: the keystroke display, drawing on the screen (while a key is held, or until ⎋), zoom into a still
/// picture of the screen, and the break timer. The pointer spotlight, halo and click rings are Pointer Tools' (M4);
/// this tool links to them rather than drawing its own.
final class PresenterTool: ObservableObject, ToolModule {
    let id = "presenter"
    let model: AppModel
    weak var controller: AppController?
    var reregister: (() -> Void)?

    @Published var settings: PresenterSettings
    @Published var status = ""
    @Published private(set) var casting = false
    /// Casting was asked for but macOS hasn't given Input Monitoring yet (re-checked every 2 s).
    @Published private(set) var waitingForPermission = false
    /// Redrawn when drawing, zoom or the break timer change (menu and page).
    @Published private(set) var revision = 0

    private(set) var active = false
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var now: TimeInterval { clock() }

    // Keystroke display
    private(set) var caster = KeyCaster()
    private(set) var line = KeyLine()
    private(set) var held = HeldKeys()
    private(set) var watch: KeyWatch?
    let keyPanel = KeystrokePanel()
    private(set) var keyFrame = KeystrokeFrame()
    private(set) var keyOrigin = CGPoint.zero
    private(set) var keyPanelShown = false
    private var keyTimer: Repeater?
    private var recheckTimer: Repeater?
    private var lastSecureNote: TimeInterval = -10
    /// The click ring (KeyCastr's way: shown while the button is held, follows drags, fades on release).
    private(set) var ring: (point: CGPoint, upAt: TimeInterval?)?
    private var ringPanels: [String: PointerPanel] = [:]
    private(set) var ringShapes: [OverlayShape] = []

    // Drawing, zoom, break
    lazy var draw = DrawSession(tool: self)
    lazy var breakTimer = BreakController(tool: self)
    /// 1 normal blur pen, 2 strong, 0 off.
    var blurPen = 0
    private(set) var savedDrawings: DrawBoard.Page?

    private var subscriptions: Set<AnyCancellable> = []
    private var observers: [NSObjectProtocol] = []

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("presenter", default: PresenterSettings())
        savedDrawings = PresenterTool.readDrawings(model.dataFolder)
        model.$settings.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.partsChanged() } }.store(in: &subscriptions)
        keyPanel.view.onDragBegan = { [weak self] in guard let self else { return }; self.caster.pause(at: self.now) }
        keyPanel.view.onDragEnded = { [weak self] f in self?.keyPanelMoved(f) }
    }

    // MARK: Parts and settings

    func partOn(_ p: String) -> Bool {
        guard let part = descriptor.parts.first(where: { $0.id == p }) else { return false }
        return active && ToolStates.isPartEnabled(part, of: descriptor, in: model.settings)
    }

    private var lastParts: [Bool] = []
    private func partsChanged() {
        guard active else { return }
        let nowParts = descriptor.parts.map { partOn($0.id) }
        guard nowParts != lastParts else { return }
        lastParts = nowParts
        if !partOn("keys") { stopCasting() }
        if !partOn("draw") && draw.mode != .zoom && draw.isActive { draw.close() }
        if !partOn("zoom") && draw.mode == .zoom { draw.close() }
        if !partOn("breaktimer") { breakTimer.end() }
        reregister?()
        revision += 1
    }

    func save(_ s: PresenterSettings) {
        settings = s
        model.saveToolSettings(id, s)
        applySettings()
    }

    func update(_ change: (inout PresenterSettings) -> Void) {
        var s = settings
        change(&s)
        if s != settings { save(s) }
    }

    private func applySettings() {
        caster.lineBreakDelay = Double(settings.keys.lineBreakDelayMs) / 1000
        caster.linger = Double(settings.keys.lingerMs) / 1000
        caster.fade = Double(settings.keys.fadeMs) / 1000
        keyPanel.view.settings = settings.keys
        if let c = draw.canvas {
            c.smooth = settings.zoom.smooth
            c.fontName = settings.fontName
            c.fontBold = settings.fontBold
            c.showPalette = settings.draw.showPalette && draw.mode == .drawing
        }
        if breakTimer.isRunning { breakTimer.apply() }
        redrawKeys()
    }

    func reloadFromStore() {
        let fresh = model.toolSettings(id, default: PresenterSettings())
        if fresh != settings { settings = fresh; applySettings() }
    }

    // MARK: Starting and stopping

    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on {
            settings = model.toolSettings(id, default: PresenterSettings())
            lastParts = descriptor.parts.map { partOn($0.id) }
            caster = KeyCaster(settings.keys)
            applySettings()
            if partOn("keys") && settings.keys.startAtLaunch { startCasting() }
            if !System.selfTest {
                let ws = NSWorkspace.shared.notificationCenter
                observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.appSwitched() })
                observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.breakTimer.wentToBackground()
                })
                observers.append(NotificationCenter.default.addObserver(forName: AppModel.toolSettingsReloaded, object: nil, queue: .main) { [weak self] _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self?.reloadFromStore() }
                })
            }
        } else {
            for o in observers { NotificationCenter.default.removeObserver(o); NSWorkspace.shared.notificationCenter.removeObserver(o) }
            observers = []
            stopCasting()
            if draw.isActive { draw.close() }
            breakTimer.end()
            WatchStatus.shared.set("presenter", nil)
        }
    }

    // MARK: Keystroke display

    /// The casting shortcut (never shown in the bubbles).
    var toggleShortcut: Shortcut? { commands.first { $0.id == "presenter.keys" }?.current(in: model.settings) }

    func startCasting() {
        guard partOn("keys") else { status = L("The keystroke display is switched off on the Presenter Tools page."); return }
        if casting { return }
        let (w, allowed) = System.startKeyWatch { [weak self] i in self?.handleKey(i) }
        watch = w
        casting = true
        caster = KeyCaster(settings.keys)
        line.clear()
        held.clear()
        if allowed {
            waitingForPermission = false
            recheckTimer?.invalidate(); recheckTimer = nil
            if status.hasPrefix(L("The keystroke display needs")) { status = "" }
            WatchStatus.shared.set("presenter", EventWatchState(tool: descriptor.name, phase: .running, permission: .inputMonitoring))
        } else {
            // KeyCastr stays silent here; we say what's missing, on screen and on the page, and keep checking.
            waitingForPermission = true
            status = L("The keystroke display needs Input Monitoring. Allow Grabwell Toolbox under Privacy & Security › Input Monitoring; it starts by itself as soon as you do.")
            caster.note(L("Keystrokes need Input Monitoring: see Presenter Tools in Grabwell Toolbox Settings"), at: now)
            WatchStatus.shared.set("presenter", EventWatchState(tool: descriptor.name, phase: .refused, permission: .inputMonitoring))
            startRecheck()
        }
        redrawKeys()
        revision += 1
    }

    func stopCasting() {
        watch?.stop(); watch = nil
        recheckTimer?.invalidate(); recheckTimer = nil
        let was = casting || waitingForPermission
        casting = false
        waitingForPermission = false
        caster.clear()
        line.clear()
        held.clear()
        ring = nil
        redrawKeys()
        redrawRing()
        if active { WatchStatus.shared.set("presenter", EventWatchState(tool: descriptor.name, phase: .off, permission: .inputMonitoring)) }
        if was { revision += 1 }
    }

    func toggleCasting() { casting ? stopCasting() : startCasting() }

    private func startRecheck() {
        guard recheckTimer == nil else { return }
        // Only while the user has asked for the keystroke display and the note about the permission shows.
        recheckTimer = Repeater("presenter.permission-wait", every: 2, tolerance: 0.25) { [weak self] in self?.recheckPermission() }
    }

    /// Live re-check: once Input Monitoring is allowed, casting starts without being asked again.
    func recheckPermission() {
        guard waitingForPermission else { return }
        guard System.permissionStatus(.inputMonitoring) == .granted else { return }
        casting = false
        watch?.stop(); watch = nil
        startCasting()
    }

    func appSwitched() {
        // No stuck ⌘ after switching apps.
        held.clear()
        redrawKeys()
    }

    func handleKey(_ i: KeyInput) {
        let t = now
        let k = settings.keys
        if System.secureInputOn && (i.kind == .down || i.kind == .up) {
            // Belt and braces: macOS already hides keys typed into password fields; we never show them either.
            if t - lastSecureNote > 1.5 { caster.note(L("Password field: keys hidden"), at: t); lastSecureNote = t }
            held.clear()
            return redrawKeys()
        }
        switch i.kind {
        case .flags:
            held.modifiersChanged(i.press.mods)
        case .down:
            if let sc = toggleShortcut, sc.keyCode == i.press.keyCode, PresenterTool.mods(sc.modifiers) == i.press.mods.subtracting([.fn, .capsLock]) { break }
            if KeyGlyphs.isModifier(i.press.keyCode) { break }
            let text = KeyFormatter.text(i.press, applyModifiers: k.applyModifiers)
            switch k.style {
            case .bubbles:
                if KeyFormatter.passes(i.press, k.filter) { caster.add(text, shortcut: i.press.mods.isShortcut, at: t) }
            case .singleLine:
                if k.singleLineAllKeys || i.press.mods.isShortcut { line.add(text, shortcut: i.press.mods.isShortcut, at: t, gap: caster.lineBreakDelay) }
            case .heldKeys:
                held.keyDown(i.press, which: k.heldWhich)
            }
        case .up:
            held.keyUp(i.press.keyCode)
        case .mouseDown:
            if k.clicks.bubble && k.style == .bubbles { caster.add(i.press.mods.symbols() + "🖱", shortcut: true, at: t) }
            if k.clicks.ring { ring = (i.point, nil); redrawRing() }
        case .mouseDrag:
            if k.clicks.ring, ring?.upAt == nil, ring != nil { ring = (i.point, nil); redrawRing() }
        case .mouseUp:
            if k.clicks.ring, let r = ring { ring = (i.point.x == 0 && i.point.y == 0 ? r.point : i.point, t); redrawRing() }
        }
        redrawKeys()
    }

    static func mods(_ m: UInt) -> KeyMods {
        var out: KeyMods = []
        if m & Shortcut.control != 0 { out.insert(.control) }
        if m & Shortcut.option != 0 { out.insert(.option) }
        if m & Shortcut.shift != 0 { out.insert(.shift) }
        if m & Shortcut.command != 0 { out.insert(.command) }
        return out
    }

    /// What the overlay shows now.
    func currentKeyFrame() -> KeystrokeFrame {
        let t = now
        let k = settings.keys
        var f = KeystrokeFrame(style: k.style)
        // Notes (permission, password field) always use bubbles.
        let notes = caster.visible(at: t).filter { $0.0.isNote }
        switch k.style {
        case .bubbles:
            f.bubbles = caster.visible(at: t).map { .init(text: $0.0.text, alpha: $0.1, note: $0.0.isNote) }
        case .singleLine:
            let a = line.alpha(at: t, linger: caster.linger, fade: caster.fade)
            f.bubbles = notes.map { .init(text: $0.0.text, alpha: $0.1, note: true) } + (a > 0 ? [.init(text: line.text.trimmingCharacters(in: .whitespaces), alpha: a, note: false)] : [])
            if !notes.isEmpty { f.style = .bubbles }
        case .heldKeys:
            let s = held.text(includeFn: k.heldIncludeFn)
            if !notes.isEmpty { f.style = .bubbles; f.bubbles = notes.map { .init(text: $0.0.text, alpha: $0.1, note: true) } }
            else if !s.isEmpty { f.bubbles = [.init(text: s, alpha: 1, note: false)] }
        }
        return f
    }

    /// Updates the overlay's contents, size and place; frames run only while something fades.
    func redrawKeys() {
        let t = now
        caster.prune(at: t)
        line.clearIfFaded(at: t, linger: caster.linger, fade: caster.fade)
        keyFrame = currentKeyFrame()
        let v = keyPanel.view
        v.settings = settings.keys
        v.frameData = keyFrame
        if keyFrame.isEmpty {
            if keyPanelShown { System.hideOverlay(keyPanel, name: "keys") }
            keyPanelShown = false
            keyTimer?.invalidate(); keyTimer = nil
            return
        }
        let (_, size) = v.layout()
        let displays = System.displays()
        let main = displays.first { $0.frame.origin == .zero } ?? displays.first
        let anchorRight = keyFrame.style == .heldKeys && settings.keys.heldAnchorRight
        var saved = settings.keys.position?.point
        if anchorRight, let s = saved { saved = CGPoint(x: s.x - size.width, y: s.y) }
        keyOrigin = KeyOverlayPlacement.resolve(saved: saved, size: size, displays: displays.map(\.frame), main: main?.frame)
        if anchorRight && saved == nil, let m = main?.frame { keyOrigin.x = m.maxX - KeyOverlayPlacement.margin - size.width }
        let topLeft = CGRect(x: keyOrigin.x, y: keyOrigin.y - size.height, width: max(1, size.width), height: max(1, size.height))
        if !System.selfTest {
            keyPanel.setFrame(System.appKitRect(topLeft), display: false)
            v.frame = CGRect(origin: .zero, size: topLeft.size)
        } else {
            v.frame = CGRect(origin: .zero, size: topLeft.size)
        }
        if !keyPanelShown { System.showOverlay(keyPanel, name: "keys", key: false) }
        keyPanelShown = true
        scheduleKeyTimer()
    }

    private func scheduleKeyTimer() {
        guard keyTimer == nil else { return }
        keyTimer = Repeater("presenter.key-frames", every: 1.0 / 30, tolerance: 0.1) { [weak self] in
            guard let self else { return }
            self.redrawKeys()
            if self.ring != nil { self.redrawRing() }
        }
    }

    /// The overlay was dragged: remember the new place (bottom-left corner, or right edge when anchored right).
    func keyPanelMoved(_ appKitFrame: NSRect) {
        let tl = Displays.flip(appKitFrame, mainHeight: System.selfTest ? 900 : System.mainHeight)
        let anchorRight = keyFrame.style == .heldKeys && settings.keys.heldAnchorRight
        let p = CGPoint(x: anchorRight ? tl.maxX : tl.minX, y: tl.maxY)
        update { $0.keys.position = SavedPoint(p) }
        caster.resume(at: now)
        redrawKeys()
    }

    func resetKeyPosition() {
        update { $0.keys.position = nil }
        redrawKeys()
    }

    /// The click ring: 44 pt across, 2 pt line, in the bubble colour; fades over 0.3 s after release.
    func redrawRing() {
        guard let r = ring else {
            ringShapes = []
            for p in ringPanels.values { System.hideOverlay(p, name: "ring") }
            ringPanels = [:]
            return
        }
        var alpha = 1.0
        if let up = r.upAt { alpha = max(0, 1 - (now - up) / 0.3) }
        if alpha <= 0 { ring = nil; return redrawRing() }
        let colour = HexColor.rgb(settings.keys.bubbleColor)
        ringShapes = [OverlayShape(.stroke, rect: OverlayShape.circle(r.point, 22), color: colour == "#000000" ? "#FFFFFF" : colour, alpha: alpha * 0.9, lineWidth: 2),
                      OverlayShape(.stroke, rect: OverlayShape.circle(r.point, 24), color: "#000000", alpha: alpha * 0.4, lineWidth: 1)]
        for d in System.displays() {
            guard d.frame.insetBy(dx: -30, dy: -30).contains(r.point) else { continue }
            let p = ringPanels[d.key] ?? PointerPanel(display: d)
            if ringPanels[d.key] == nil { ringPanels[d.key] = p; System.showOverlay(p, name: "ring", key: false) }
            p.canvas.shapes = ringShapes
        }
        scheduleKeyTimer()
    }

    // MARK: Drawing, zoom, break: shared bits

    func drawChanged() { revision += 1 }
    func breakChanged() { revision += 1; controller?.refreshStatusItem() }

    func openPage() {
        controller?.openSettings(id)
    }

    func saveDrawings(_ page: DrawBoard.Page?) {
        if let p = page, !(p.items.isEmpty && p.pad == .none) { savedDrawings = p } else { savedDrawings = nil }
        let url = PresenterTool.drawingsURL(model.dataFolder)
        if let p = savedDrawings, let data = try? JSONEncoder().encode(p) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func drawingsURL(_ data: URL) -> URL { data.appendingPathComponent("Presenter/drawings.json") }
    static func readDrawings(_ data: URL) -> DrawBoard.Page? {
        guard let d = try? Data(contentsOf: drawingsURL(data)) else { return nil }
        return try? JSONDecoder().decode(DrawBoard.Page.self, from: d)
    }

    /// PNG, JPEG or HEIC data of a picture.
    static func encode(_ rep: NSBitmapImageRep, _ f: ZoomImageFormat) -> Data? {
        switch f {
        case .png: return rep.representation(using: .png, properties: [:])
        case .jpeg: return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        case .heic:
            guard let cg = rep.cgImage else { return nil }
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out, "public.heic" as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            return CGImageDestinationFinalize(dest) ? out as Data : nil
        }
    }

    /// Pointer Tools' spotlight and halo (M4), when that tool is on.
    var pointerTool: PointerTool? {
        guard let p = model.module("pointer") as? PointerTool, model.isActive(p.descriptor) else { return nil }
        return p
    }

    // MARK: ToolModule

    var busyDescription: String? {
        breakTimer.isRunning ? Lf(L("The break timer is running (%@)"), breakTimer.text) : nil
    }

    func menuItems() -> [NSMenuItem] {
        var out: [NSMenuItem] = []
        if partOn("keys") {
            let title = waitingForPermission ? L("Show Keystrokes (needs Input Monitoring…)") : L("Show Keystrokes")
            let i = ClosureMenuItem(title: title) { [weak self] in
                guard let self else { return }
                if self.waitingForPermission { self.openPage() } else { self.toggleCasting() }
            }
            i.state = casting && !waitingForPermission ? .on : .off
            out.append(i)
            if settings.keys.position != nil { out.append(ClosureMenuItem(title: L("Reset Keystroke Position")) { [weak self] in self?.resetKeyPosition() }) }
        }
        if partOn("draw") {
            if draw.mode == .drawing {
                out.append(ClosureMenuItem(title: L("Stop Drawing")) { [weak self] in self?.draw.close() })
            } else {
                out.append(ClosureMenuItem(title: L("Draw on Screen")) { [weak self] in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.draw.drawPressed() } })
            }
            if draw.mode == .lingering || savedDrawings != nil {
                out.append(ClosureMenuItem(title: L("Clear Drawings")) { [weak self] in self?.draw.clearDrawings() })
            }
        }
        if partOn("zoom") {
            out.append(ClosureMenuItem(title: L("Zoom In")) { [weak self] in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.draw.startZoom() } })
        }
        if partOn("breaktimer") {
            if breakTimer.isRunning {
                out.append(ClosureMenuItem(title: Lf(L("Show Break Timer (%@)"), breakTimer.text)) { [weak self] in self?.breakTimer.show() })
                out.append(ClosureMenuItem(title: L("End Break")) { [weak self] in self?.breakTimer.end() })
            } else {
                out.append(ClosureMenuItem(title: Lf(L("Break Timer (%d min)"), settings.breakTimer.minutes)) { [weak self] in self?.breakTimer.start() })
            }
        }
        // The spotlight is Pointer Tools' and is in its section of the menu; a second item here ticked along with it
        // (BUG 60 in run 14), so there is none.
        return out
    }

    func settingsContent() -> AnyView { AnyView(PresenterSettingsPage(tool: self, model: model)) }

    static let hyper = Shortcut.control | Shortcut.option | Shortcut.shift
    static func cmd(_ id: String, _ title: String, _ key: UInt16?, _ label: String = "", mods: UInt = hyper) -> ShortcutCommand {
        ShortcutCommand(id: "presenter.\(id)", title: title, owner: "presenter",
                        defaultShortcut: key.map { Shortcut(keyCode: $0, modifiers: mods, keyLabel: label) })
    }

    var commands: [ShortcutCommand] {
        var out: [ShortcutCommand] = []
        let all = !active
        if partOn("keys") || all {
            out.append(PresenterTool.cmd("keys", L("Keystroke display on or off"), 40, "K", mods: Shortcut.control | Shortcut.option | Shortcut.command))
            out.append(PresenterTool.cmd("resetkeys", L("Keystroke display: back to the bottom left"), nil))
        }
        if partOn("draw") || all {
            out.append(PresenterTool.cmd("draw", L("Draw on screen (hold to draw, tap to stay on)"), 2, "D"))
            out.append(PresenterTool.cmd("clear", L("Clear drawings left on screen"), nil))
        }
        if partOn("zoom") || all { out.append(PresenterTool.cmd("zoom", L("Zoom into a still picture of the screen"), 6, "Z")) }
        if partOn("breaktimer") || all { out.append(PresenterTool.cmd("break", L("Start or show the break timer"), 11, "B")) }
        return out
    }

    func perform(_ commandID: String) {
        switch commandID {
        case "presenter.keys": toggleCasting()
        case "presenter.resetkeys": resetKeyPosition()
        case "presenter.draw": draw.drawPressed()
        case "presenter.clear": draw.clearDrawings()
        case "presenter.zoom": draw.startZoom()
        case "presenter.break": breakTimer.isRunning ? breakTimer.show() : breakTimer.start()
        default: break
        }
    }

    func released(_ commandID: String) {
        if commandID == "presenter.draw" { draw.drawReleased() }
    }

    var openWindow: (() -> Void)? { nil }

    var menuBarText: String? { breakTimer.isRunning ? breakTimer.text : nil }

    func run(_ action: String, arguments: [String]) throws -> String {
        func need(_ part: String, _ name: String) throws {
            guard partOn(part) else { throw ToolError(message: Lf(L("%@ is switched off on the Presenter Tools page."), name)) }
        }
        do {
            switch action {
            case "keys":
                try need("keys", L("The keystroke display"))
                let v = try PresenterCLI.switchValue(arguments) ?? !casting
                v ? startCasting() : stopCasting()
                return waitingForPermission ? status : (casting ? L("On") : L("Off"))
            case "draw":
                try need("draw", L("Drawing"))
                if draw.mode != .drawing { draw.drawPressed() }
                return ""
            case "clear":
                draw.clearDrawings(); return ""
            case "zoom":
                try need("zoom", L("Zoom"))
                draw.startZoom(level: try PresenterCLI.level(arguments)); return ""
            case "break":
                try need("breaktimer", L("The break timer"))
                if breakTimer.isRunning { breakTimer.show(); return breakTimer.text }
                breakTimer.start(minutes: try PresenterCLI.minutes(arguments))
                return breakTimer.text
            case "stop":
                if draw.isActive { draw.close() }
                breakTimer.end()
                return ""
            case "status":
                return [
                    "keys: \(casting ? (waitingForPermission ? "waiting for Input Monitoring" : "on") : "off")",
                    "draw: \(draw.mode == .drawing ? "on" : draw.mode == .lingering ? "drawings on screen" : "off")",
                    "zoom: \(draw.mode == .zoom ? String(format: "%.2fx", draw.level) : "off")",
                    "break: \(breakTimer.isRunning ? breakTimer.text : "off")",
                ].joined(separator: "\n")
            default: throw ToolError(message: Lf(L("Presenter Tools has no action “%@”."), action))
            }
        } catch let e as PresenterCLI.ParseError { throw ToolError(message: e.localizedDescription) }
    }

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "presenter.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("permissions", L("Presenter permissions: Input Monitoring, Screen Recording"), ["permission", "input monitoring", "screen recording"]),
            e("keys", L("Keystroke display: which keys, style, timing, colours"), ["keystroke", "keycastr", "keys", "bubble", "cast"]),
            e("draw", L("Draw on screen: hold key, pen, auto-erase, palette"), ["draw", "annotate", "pen", "highlighter", "whiteboard"]),
            e("zoom", L("Zoom: starting level, animation, smoothing, saving"), ["zoom", "magnify", "zoomit"]),
            e("break", L("Break timer: length, sound, position, background"), ["break", "timer", "countdown"]),
            e("font", L("Font for typed text and the break timer"), ["font", "text"]),
            e("cursor", L("Pointer spotlight and halo (Pointer Tools)"), ["spotlight", "halo", "cursor"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(PresenterSettings()) ?? [:] }
    func resetSettings() { save(PresenterSettings()) }
}
