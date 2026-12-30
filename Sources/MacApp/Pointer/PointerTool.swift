import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// Pointer Tools: Find My Pointer, the click highlighter with halo and spotlight, crosshairs, Pointer Jump, Pointer
/// Wrap and the gliding cursor. Overlays are click-through panels, one per display; events are watched, never held.
final class PointerTool: ObservableObject, ToolModule {
    let id = "pointer"
    let model: AppModel
    weak var controller: AppController?
    var reregister: (() -> Void)?

    @Published var settings: PointerSettings
    @Published var status = ""
    @Published private(set) var highlighterOn = false
    @Published private(set) var haloOn = false
    @Published private(set) var spotlightOn = false
    @Published private(set) var crosshairsOn = false
    @Published private(set) var wrapOn = false
    @Published private(set) var watchSeesKeys = true

    let overlay = PointerOverlay()
    lazy var jump = PointerJumpController(tool: self)
    private(set) var effects = PointerEffects(pointer: .zero)
    private(set) var active = false
    private(set) var watch: PointerWatch?
    /// Seconds since start-up (the self-test moves it).
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var doublePress = DoublePressDetector(interval: 0.5)
    private var shake = ShakeDetector(minDistance: 1000, interval: 1, sensitivity: 400)
    private var lastMove: TimeInterval = 0
    /// The pointer moved since Find My Pointer started (its idle countdown only runs after that).
    private(set) var findMoved = false
    private var wrapGuard = WrapGuard()
    private var lockObserver: NSObjectProtocol?
    private var flags = PointerInput(kind: .flags, point: .zero)
    private(set) var displays: [DisplayInfo] = []
    private var animTimer: Repeater?
    private var slowTimer: Repeater?
    private var glideTimer: Repeater?
    private var lastGlideTick: TimeInterval = 0
    private let displayWatch = DisplayChangeWatch(settle: 0.5)
    private var subscriptions: Set<AnyCancellable> = []
    private var reloadObserver: NSObjectProtocol?

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("pointer", default: PointerSettings())
        model.$settings.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.partsChanged() } }.store(in: &subscriptions)
    }

    var now: TimeInterval { clock() }

    // MARK: Parts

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
        if !partOn("highlighter") { highlighterOn = false; haloOn = false; spotlightOn = false }
        if !partOn("crosshairs") { crosshairsOn = false }
        if !partOn("wrap") { wrapOn = false }
        if !partOn("find") { effects.findStarted = nil }
        if !partOn("gliding") { effects.gliding = nil }
        if !partOn("jump") { jump.close() }
        updateWatch()
        redraw()
        reregister?()
    }

    // MARK: Settings

    func save(_ s: PointerSettings) {
        settings = s
        model.saveToolSettings(id, s)
        applySettings()
    }

    func update(_ change: (inout PointerSettings) -> Void) {
        var s = settings
        change(&s)
        if s != settings { save(s) }
    }

    private func applySettings() {
        doublePress.interval = System.doubleClickInterval
        shake = ShakeDetector(minDistance: Double(settings.find.shakeDistance), interval: Double(settings.find.shakeInterval) / 1000,
                              sensitivity: Double(settings.find.shakeSensitivity))
        updateWatch()
        redraw()
    }

    func reloadFromStore() {
        let fresh = model.toolSettings(id, default: PointerSettings())
        if fresh != settings { settings = fresh; applySettings() }
    }

    // MARK: Starting and stopping

    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on {
            settings = model.toolSettings(id, default: PointerSettings())
            displays = System.displays()
            lastParts = descriptor.parts.map { partOn($0.id) }
            highlighterOn = partOn("highlighter") && settings.highlighter.onAtStart
            haloOn = partOn("highlighter") && settings.halo.onAtStart
            crosshairsOn = partOn("crosshairs") && settings.crosshairs.onAtStart
            wrapOn = partOn("wrap") && settings.wrap.onAtStart
            effects = PointerEffects(pointer: System.pointer)
            applySettings()
            displayWatch.onSettled = { [weak self] in self?.displaysChanged() }
            displayWatch.start()
            if !System.selfTest {
                lockObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                    self?.screenLocked()
                }
                reloadObserver = NotificationCenter.default.addObserver(forName: AppModel.toolSettingsReloaded, object: nil, queue: .main) { [weak self] _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self?.reloadFromStore() }
                }
            }
        } else {
            watch?.stop(); watch = nil
            countWatch(false)
            waitForInputMonitoring(false)
            displayWatch.stop()
            if let o = reloadObserver { NotificationCenter.default.removeObserver(o) }
            reloadObserver = nil
            if let o = lockObserver { DistributedNotificationCenter.default().removeObserver(o) }
            lockObserver = nil
            WatchStatus.shared.set("pointer", nil)
            highlighterOn = false; haloOn = false; spotlightOn = false; crosshairsOn = false; wrapOn = false
            effects = PointerEffects(pointer: .zero)
            stopTimers()
            jump.close()
            overlay.reset()
        }
    }

    func displaysChanged() {
        displays = System.displays()
        overlay.reset()
        redraw()
    }

    /// Something needs to see the mouse or keys: start watching (macOS asks for Input Monitoring the first time);
    /// nothing needs it: stop.
    func updateWatch() {
        let keys = partOn("find") && settings.find.activation != .shortcutOnly && settings.find.activation != .shake
        let mouse = keys || (partOn("find") && settings.find.activation == .shake) || effects.findStarted != nil
            || highlighterOn || haloOn || spotlightOn || crosshairsOn || wrapOn || (effects.gliding?.phase ?? .idle) != .idle
        if !(keys || mouse) || !active {
            watch?.stop(); watch = nil
            countWatch(false)
            waitForInputMonitoring(false)
            WatchStatus.shared.set("pointer", active ? EventWatchState(tool: descriptor.name, phase: .off, permission: .inputMonitoring) : nil)
            return
        }
        guard watch == nil && !(System.selfTest && watchCounted) else { return showWatchPhase(needsKeys: keys) }
        WatchStatus.shared.set("pointer", nil)
        if System.selfTest {
            _ = System.startPointerWatch { _ in }
            countWatch(true)
        } else {
            watch = System.startPointerWatch { [weak self] i in self?.handle(i) }
            countWatch(watch != nil)
        }
        showWatchPhase(needsKeys: keys)
    }

    /// The watcher's line on General › Permissions and the page's note. Keys arrive only with Input Monitoring, even
    /// when macOS let the event tap be made without it (run 5 said "watching" while the permission was missing).
    private func showWatchPhase(needsKeys keys: Bool) {
        let running = System.selfTest ? watchCounted : watch != nil
        let allowed = System.permissionStatus(.inputMonitoring) == .granted && (System.selfTest || watch?.seesKeys == true)
        watchSeesKeys = running && allowed
        let phase = EventWatchState.watcherPhase(running: running, keysAllowed: allowed, needsKeys: keys)
        WatchStatus.shared.set("pointer", EventWatchState(tool: descriptor.name, phase: phase, permission: .inputMonitoring,
                                                          reenabled: WatchStatus.shared.states["pointer"]?.reenabled ?? 0))
        waitForInputMonitoring(running && !allowed)
        if keys && !watchSeesKeys {
            status = L("Pressing ⌃ twice needs Input Monitoring (General › Permissions). Clicks and movement still work; shaking the mouse or a shortcut can find the pointer meanwhile.")
        } else if status.hasPrefix(L("Pressing ⌃ twice")) { status = "" }
    }

    /// While keys aren't allowed: coming back to the app (from System Settings) checks Input Monitoring again, and once
    /// it is granted the watcher is made again so it sees keys. No timer.
    private var activeObserver: NSObjectProtocol?
    private func waitForInputMonitoring(_ on: Bool) {
        if on && activeObserver == nil && !System.selfTest {
            activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                self?.inputMonitoringMayHaveChanged()
            }
        } else if !on, let o = activeObserver {
            NotificationCenter.default.removeObserver(o)
            activeObserver = nil
        }
    }

    /// Input Monitoring may have been granted: start the watcher again if it was waiting for keys.
    func inputMonitoringMayHaveChanged() {
        guard active, System.permissionStatus(.inputMonitoring) == .granted, !watchSeesKeys else { return }
        model.refreshPermissions()
        watch?.stop(); watch = nil
        countWatch(false)
        updateWatch()
    }

    /// The watcher is woken by every mouse event while it runs (listed for the idle check).
    private var watchCounted = false
    private func countWatch(_ on: Bool) {
        guard on != watchCounted else { return }
        watchCounted = on
        if on { IdleWork.shared.begin("pointer.watch") } else { IdleWork.shared.end("pointer.watch") }
    }

    // MARK: Events

    func handle(_ i: PointerInput) {
        let t = now
        switch i.kind {
        case .flags:
            flags = i
            let watched: UInt16? = settings.find.activation == .leftControlTwice ? 59 : settings.find.activation == .rightControlTwice ? 62 : nil
            if let k = watched, partOn("find") {
                if i.keyCode == k && i.control && effects.findStarted != nil {
                    // A third ⌃ closes it.
                    doublePress.interrupt()
                    endFind()
                } else if i.keyCode == k && i.control {
                    if doublePress.keyDown(matches: true, commandHeld: i.command, requireCommand: settings.find.requireCommand, at: t, point: i.point) { startFind() }
                } else if i.keyCode != k && i.keyCode != 55 && i.keyCode != 54 {
                    doublePress.interrupt()
                }
            }
        case .key:
            doublePress.interrupt()
            if effects.findStarted != nil { endFind() }
            if i.keyCode == 53, effects.gliding != nil { cancelGliding() }
            // Esc ends the spotlight, as it ends Find My Pointer (BUG 60 in run 14).
            if i.keyCode == 53, spotlightOn { setSpotlight(false) }
        case .down:
            doublePress.interrupt()
            if effects.findStarted != nil { endFind() }
            // A click doesn't cancel the gliding cursor (a switch user may click by accident); Esc does.
            effects.pointer = i.point
            effects.lastClick = t
            if highlighterOn { effects.marks.append(ClickMark(point: i.point, secondary: i.secondary, down: t)) }
        case .up:
            effects.pointer = i.point
            if let idx = effects.marks.lastIndex(where: { $0.up == nil && $0.secondary == i.secondary }) { effects.marks[idx].up = t }
            if i.secondary && highlighterOn && settings.highlighter.crosshairsOnRightRelease {
                effects.crosshairsFlashUntil = t + Double(settings.highlighter.fadeDelayMs + settings.highlighter.fadeMs) / 1000
            }
        case .move, .drag:
            effects.pointer = i.point
            lastMove = t
            doublePress.moved(to: i.point)
            if effects.findStarted != nil { findMoved = true }
            if partOn("find") && settings.find.activation == .shake && effects.findStarted == nil && shake.move(to: i.point, at: t) { startFind() }
            if wrapOn { wrap(i) }
        case .scroll:
            if effects.findStarted != nil { lastMove = t }
        }
        redraw()
    }

    // MARK: Find My Pointer

    /// Why it won't start now (a full-screen app or an excluded app is in front), nil when it may.
    func findRefusal() -> String? {
        if settings.find.skipFullScreen && System.frontAppIsFullScreen { return L("a full-screen app is in front") }
        if let f = System.frontApp, AppRef.matches(settings.find.excludedApps, bundleID: f.bundleID, name: f.name) { return Lf(L("%@ is excluded"), f.name) }
        return nil
    }

    func startFind() {
        guard partOn("find") else { return }
        if let r = findRefusal() { return model.log.log("Find My Pointer not started: \(r)") }
        effects.pointer = System.pointer
        effects.findStarted = now
        lastMove = now
        findMoved = false
        updateWatch()
        redraw()
    }

    func endFind() {
        effects.findStarted = nil
        findMoved = false
        updateWatch()
        redraw()
    }

    /// The shortcut opens it, and closes it again while it shows.
    func toggleFind() { effects.findStarted == nil ? startFind() : endFind() }

    /// Locking the screen ends Find My Pointer and the gliding cursor.
    func screenLocked() {
        if effects.findStarted != nil { endFind() }
        if effects.gliding != nil { cancelGliding() }
    }

    // MARK: Switches

    func setHighlighter(_ on: Bool) { guard partOn("highlighter") || !on else { return }; highlighterOn = on; if !on { effects.marks = [] }; switched() }
    func setHalo(_ on: Bool) { guard partOn("highlighter") || !on else { return }; haloOn = on; switched(shortcuts: true) }
    func setSpotlight(_ on: Bool) { guard partOn("highlighter") || !on else { return }; spotlightOn = on; switched(shortcuts: true) }
    func setCrosshairs(_ on: Bool) { guard partOn("crosshairs") || !on else { return }; crosshairsOn = on; switched() }
    func setWrap(_ on: Bool) { guard partOn("wrap") || !on else { return }; wrapOn = on; switched() }

    private func switched(shortcuts: Bool = false) {
        effects.pointer = System.pointer
        lastMove = now
        updateWatch()
        redraw()
        if shortcuts { reregister?() }
        objectWillChange.send()
    }

    /// The halo, spotlight or ripple size from ⌃= / ⌃-.
    func changeSize(by d: Int) {
        update { s in
            if spotlightOn { s.spotlight.size = min(max(s.spotlight.size + d * 2, SpotlightSettings.sizeRange.lowerBound), SpotlightSettings.sizeRange.upperBound) }
            if haloOn { s.halo.size = min(max(s.halo.size + d, HaloSettings.sizeRange.lowerBound), HaloSettings.sizeRange.upperBound) }
        }
    }

    // MARK: Wrap

    func wrap(_ i: PointerInput) {
        let w = settings.wrap
        if i.kind == .drag && w.offWhileDragging { return }
        switch w.activation {
        case .always: break
        case .holdControl: guard i.control || flags.control else { return }
        case .holdShift: guard i.shift || flags.shift else { return }
        }
        if w.offWithOneDisplay && displays.count < 2 { return }
        guard wrapGuard.mayWrap(at: i.point) else { return }
        guard let target = WrapMath.wrap(i.point, delta: i.delta, displays: displays.map(\.frame), orientation: w.orientation) else { return }
        if w.offFullScreen && System.frontAppIsFullScreen { return }
        System.warpPointer(to: target)
        wrapGuard.wrapped(to: target)
        effects.pointer = target
    }

    // MARK: Gliding cursor

    func glidingPress() {
        guard partOn("gliding") else { return }
        if effects.gliding == nil {
            let p = System.pointer
            let area = (Displays.at(p, in: displays) ?? displays.first)?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
            effects.gliding = GlidingCursor(area: area)
        }
        if let click = effects.gliding?.press() {
            effects.gliding = nil
            // Nothing is left on screen after the click: crosshairs go off too.
            if crosshairsOn { crosshairsOn = false; objectWillChange.send() }
            if !System.postClick(at: click) { status = L("The gliding cursor needs Accessibility to click (General › Permissions).") }
        }
        updateWatch()
        startGlideTimer()
        redraw()
    }

    /// Esc: stops the gliding cursor and leaves no lines (crosshairs off). `keepCrosshairs` is the crosshairs shortcut
    /// pressed while gliding: it stops gliding and leaves the crosshairs on.
    func cancelGliding(keepCrosshairs: Bool = false) {
        if !keepCrosshairs && crosshairsOn { crosshairsOn = false; objectWillChange.send() }
        effects.gliding = nil
        glideTimer?.invalidate(); glideTimer = nil
        updateWatch()
        redraw()
    }

    /// Moves the sweeping line (every 10 ms while it runs; the self-test calls it by hand).
    func glideTick(_ dt: TimeInterval) {
        effects.gliding?.tick(dt, speed: settings.gliding.speed, slowSpeed: settings.gliding.slowSpeed)
        redraw()
    }

    private func startGlideTimer() {
        guard (effects.gliding?.phase ?? .idle) != .idle else { glideTimer?.invalidate(); glideTimer = nil; return }
        guard glideTimer == nil else { return }
        lastGlideTick = now
        glideTimer = Repeater("pointer.gliding", every: 0.01, tolerance: 0.1) { [weak self] in
            guard let self else { return }
            let n = self.now
            self.glideTick(n - self.lastGlideTick)
            self.lastGlideTick = n
            if (self.effects.gliding?.phase ?? .idle) == .idle { self.glideTimer?.invalidate(); self.glideTimer = nil }
        }
    }

    // MARK: Drawing

    /// Updates the overlays; runs a frame timer only while something changes by itself.
    func redraw() {
        guard active else { return }
        let t = now
        effects.highlighterOn = highlighterOn
        effects.haloOn = haloOn
        effects.spotlightOn = spotlightOn
        effects.crosshairsOn = crosshairsOn
        effects.prune(settings.highlighter, now: t)
        if let f = effects.findStarted, findMoved {
            let idle = t - lastMove, age = t - f
            if age * 1000 > Double(settings.find.animationMs) && idle * 1000 > Double(settings.find.idleDismissMs) { effects.findStarted = nil; findMoved = false; updateWatch() }
        }
        let h = settings.halo
        effects.haloVisible = !(h.hideWhenIdle > 0 && t - lastMove > Double(h.hideWhenIdle)) && !(h.onlyOnClick && (effects.lastClick.map { t - $0 > 0.6 } ?? true))
        if let until = effects.crosshairsFlashUntil, until <= t { effects.crosshairsFlashUntil = nil }
        overlay.update(effects, settings, displays: displays, now: t, reduceMotion: System.reduceMotion)
        scheduleTimers()
    }

    /// Frames (60 a second) only while something on screen changes by itself; nothing while nothing is shown.
    private func scheduleTimers() {
        if PointerTool.needsFrames(effects, settings, now: now) {
            if animTimer == nil { animTimer = Repeater("pointer.frames", every: 1.0 / 60, tolerance: 0.1) { [weak self] in self?.redraw() } }
        } else { animTimer?.invalidate(); animTimer = nil }
        let needsSlow = haloOn && (settings.halo.hideWhenIdle > 0 || settings.halo.onlyOnClick)
        if needsSlow && slowTimer == nil {
            slowTimer = Repeater("pointer.halo-idle", every: 0.25, tolerance: 0.2) { [weak self] in self?.redraw() }
        } else if !needsSlow { slowTimer?.invalidate(); slowTimer = nil }
    }

    /// Whether the overlay needs frames: something animates and something is (or was just) drawn.
    static func needsFrames(_ e: PointerEffects, _ s: PointerSettings, now: TimeInterval) -> Bool {
        e.isAnimating(now: now) && !(e.isEmpty(s, now: now) && e.findStarted == nil && (e.gliding?.phase ?? .idle) == .idle)
    }

    private func stopTimers() {
        animTimer?.invalidate(); animTimer = nil
        slowTimer?.invalidate(); slowTimer = nil
        glideTimer?.invalidate(); glideTimer = nil
    }

    // MARK: ToolModule

    var busyDescription: String? { nil }

    func menuItems() -> [NSMenuItem] {
        var out: [NSMenuItem] = []
        func toggle(_ title: String, _ on: Bool, _ c: String, _ f: @escaping (Bool) -> Void) {
            let i = ClosureMenuItem(title: title) { f(!on) }
            i.state = on ? .on : .off
            out.append(i)
        }
        if partOn("find") { out.append(ClosureMenuItem(title: L("Find My Pointer")) { [weak self] in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.startFind() } }) }
        if partOn("highlighter") {
            toggle(L("Click Highlighter"), highlighterOn, "highlighter") { [weak self] in self?.setHighlighter($0) }
            toggle(L("Pointer Halo"), haloOn, "halo") { [weak self] in self?.setHalo($0) }
            toggle(L("Spotlight"), spotlightOn, "spotlight") { [weak self] in self?.setSpotlight($0) }
        }
        if partOn("crosshairs") { toggle(L("Crosshairs"), crosshairsOn, "crosshairs") { [weak self] in self?.setCrosshairs($0) } }
        if partOn("jump") { out.append(ClosureMenuItem(title: L("Pointer Jump…")) { [weak self] in self?.jump.open() }) }
        if partOn("wrap") { toggle(L("Pointer Wrap"), wrapOn, "wrap") { [weak self] in self?.setWrap($0) } }
        return out
    }

    func settingsContent() -> AnyView { AnyView(PointerSettingsPage(tool: self, model: model)) }

    static let hyper = Shortcut.control | Shortcut.option | Shortcut.shift
    static func cmd(_ id: String, _ title: String, _ key: UInt16?, _ label: String = "", mods: UInt = hyper, hint: String? = nil) -> ShortcutCommand {
        ShortcutCommand(id: "pointer.\(id)", title: title, owner: "pointer",
                        defaultShortcut: key.map { Shortcut(keyCode: $0, modifiers: mods, keyLabel: label) }, activationHint: hint)
    }

    var commands: [ShortcutCommand] {
        var out: [ShortcutCommand] = []
        let all = !active
        if partOn("find") || all {
            out.append(PointerTool.cmd("find", L("Find My Pointer"), nil))
            if settings.find.activation != .shortcutOnly {
                out.append(PointerTool.cmd("findhint", L("Find My Pointer (without a shortcut)"), nil, hint: settings.find.activation.title))
            }
        }
        if partOn("highlighter") || all {
            out.append(PointerTool.cmd("highlighter", L("Click highlighter on or off"), 4, "H"))
            out.append(PointerTool.cmd("halo", L("Pointer halo on or off"), 8, "C"))
            out.append(PointerTool.cmd("spotlight", L("Spotlight around the pointer on or off"), 1, "S"))
            if haloOn || spotlightOn {
                out.append(PointerTool.cmd("bigger", L("Halo or spotlight bigger"), 24, "=", mods: Shortcut.control))
                out.append(PointerTool.cmd("smaller", L("Halo or spotlight smaller"), 27, "-", mods: Shortcut.control))
            }
        }
        if partOn("crosshairs") || all { out.append(PointerTool.cmd("crosshairs", L("Crosshairs on or off"), 35, "P")) }
        if partOn("jump") || all { out.append(PointerTool.cmd("jump", L("Pointer Jump: show the display map"), 38, "J")) }
        if partOn("wrap") || all { out.append(PointerTool.cmd("wrap", L("Pointer Wrap on or off"), nil)) }
        if partOn("gliding") || all { out.append(PointerTool.cmd("gliding", L("Gliding cursor: next step"), nil)) }
        return out
    }

    func perform(_ commandID: String) {
        switch commandID {
        case "pointer.find": toggleFind()
        case "pointer.highlighter": setHighlighter(!highlighterOn)
        case "pointer.halo": setHalo(!haloOn)
        case "pointer.spotlight": setSpotlight(!spotlightOn)
        case "pointer.bigger": changeSize(by: 10)
        case "pointer.smaller": changeSize(by: -10)
        case "pointer.crosshairs":
            if let g = effects.gliding, g.phase != .idle { cancelGliding(keepCrosshairs: true); setCrosshairs(true) } else { setCrosshairs(!crosshairsOn) }
        case "pointer.jump": jump.toggle()
        case "pointer.wrap": setWrap(!wrapOn)
        case "pointer.gliding": glidingPress()
        default: break
        }
    }

    var openWindow: (() -> Void)? { nil }
    var menuBarText: String? { nil }

    func run(_ action: String, arguments: [String]) throws -> String {
        func flip(_ current: Bool, _ part: String, _ set: (Bool) -> Void) throws -> String {
            guard partOn(part) else { throw ToolError(message: L("That part of Pointer Tools is switched off.")) }
            let v: Bool?
            do { v = try PointerCLI.switchValue(arguments) } catch { throw ToolError(message: error.localizedDescription) }
            set(v ?? !current)
            return (v ?? !current) ? L("On") : L("Off")
        }
        switch action {
        case "find":
            guard partOn("find") else { throw ToolError(message: L("Find My Pointer is switched off.")) }
            startFind(); return ""
        case "highlighter": return try flip(highlighterOn, "highlighter", setHighlighter)
        case "halo": return try flip(haloOn, "highlighter", setHalo)
        case "spotlight": return try flip(spotlightOn, "highlighter", setSpotlight)
        case "crosshairs": return try flip(crosshairsOn, "crosshairs", setCrosshairs)
        case "wrap": return try flip(wrapOn, "wrap", setWrap)
        case "jump":
            guard partOn("jump") else { throw ToolError(message: L("Pointer Jump is switched off.")) }
            jump.open(); return ""
        case "status":
            let on = [("highlighter", highlighterOn), ("halo", haloOn), ("spotlight", spotlightOn), ("crosshairs", crosshairsOn), ("wrap", wrapOn)]
            return on.map { "\($0.0): \($0.1 ? "on" : "off")" }.joined(separator: "\n")
        default: throw ToolError(message: Lf(L("Pointer Tools has no action “%@”."), action))
        }
    }

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "pointer.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("find", L("Find My Pointer: double ⌃, shake, look"), ["find", "shake", "control", "spotlight", "locate"]),
            e("highlighter", L("Click highlighter: style, colours, ripple"), ["click", "highlight", "ripple", "circle"]),
            e("halo", L("Pointer halo and spotlight"), ["halo", "spotlight", "presentation", "cursor"]),
            e("crosshairs", L("Crosshairs: colour, thickness, length"), ["crosshair", "lines"]),
            e("jump", L("Pointer Jump: display map"), ["jump", "display", "monitor", "teleport"]),
            e("wrap", L("Pointer Wrap at screen edges"), ["wrap", "edge"]),
            e("gliding", L("Gliding cursor"), ["switch", "accessibility", "gliding"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(PointerSettings()) ?? [:] }
    func resetSettings() { save(PointerSettings()) }
}
