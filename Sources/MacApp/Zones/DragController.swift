import AppKit
import ToolboxCore

/// Drag-to-zone and edge snap. A drag counts as a window move once the window under the press point has moved
/// while keeping its size (title bars, toolbars and tab strips all work that way).
final class ZoneDragController {
    unowned let tool: ZonesTool
    init(tool: ZonesTool) { self.tool = tool }

    private(set) var isDragging = false
    private var pressPoint: CGPoint?
    private var looked = false
    /// Looks at the window under the pointer so far in this drag, and when the last one was (BUG 42).
    private var lookTries = 0
    private var lastLook = Date.distantPast
    /// The dragged window's facts, read once per drag; zones, edges and the drop use these (BUG 42).
    private(set) var facts: WindowFacts?
    /// Accessibility reads run off the event watch, one at a time; answers from an older drag are dropped.
    private var generation = 0
    private var lookInFlight = false
    private var frameInFlight = false
    /// The window under the press point as the window server had it at the press (BUG 42): the true start place,
    /// even when the app answers only after its window has already moved.
    private var pressBounds: (pid: pid_t, bounds: CGRect)?
    /// The same, for the reads on the background queue (written and read only there, in order).
    private final class PressBox { var value: (pid: pid_t, bounds: CGRect)?; var own = false }
    private var pressBox = PressBox()
    /// The button came up before the move was confirmed (a quick drag, a slow app): the drop waits for the answer.
    private var pendingDrop: (point: CGPoint, flags: CGEventFlags)?
    private static let axQueue = DispatchQueue(label: "app.grabwell.toolbox.zones.drag", qos: .userInteractive)
    private(set) var window: WindowHandle?
    private var startFrame: CGRect?
    private var lastCheck = Date.distantPast
    private var lastPoint = CGPoint.zero
    private var lastFlags: CGEventFlags = []
    /// The mouse-button toggle flipped during this drag.
    private var toggled = false
    private var stickyMulti = false
    private var swallowedButton = false
    private var anchor: [Int]?
    private(set) var hit: ZoneHit?
    private(set) var hitDisplay: DisplayInfo?
    private var wasZoned = false
    // Edge snap
    private(set) var edgeZone: EdgeZone?
    private var edgeTimer: Timer?
    private(set) var edgeTarget: (frame: CGRect?, action: EdgeAction, display: DisplayInfo, menu: [CustomAction], menuIndex: Int?)?
    private var edgeDisplay: DisplayInfo?

    var s: ZonesSettings { tool.settings }
    static let maxLooks = 4

    func cancel() {
        isDragging = false; pressPoint = nil; looked = false; window = nil; startFrame = nil; lookTries = 0; lastLook = .distantPast
        facts = nil; generation += 1; lookInFlight = false; frameInFlight = false; pressBounds = nil; pendingDrop = nil; lastCheck = .distantPast
        toggled = false; stickyMulti = false; anchor = nil; hit = nil; hitDisplay = nil; swallowedButton = false
        clearEdge()
        tool.overlays.hideAll()
    }

    /// Returns false to hold the event back.
    func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        guard tool.partOn("drag") || tool.partOn("edges") else { return true }
        switch type {
        case .leftMouseDown:
            cancel()
            pressPoint = e.location
            // The start place, read at once (the drag's own reads queue behind this one).
            let gen = generation, at = e.location
            let box = PressBox()
            pressBox = box
            offWatch({ () -> (pid: pid_t, bounds: CGRect)? in
                // A press on one of our own windows isn't a drag Window Zones handles (BUG 63).
                box.own = System.ownWindowOnTop(at: at)
                let b = box.own ? nil : System.windowBounds(at: at)
                box.value = b
                return b
            }) { [weak self] b in
                guard let self, gen == self.generation else { return }
                self.pressBounds = b
            }
        case .leftMouseDragged:
            guard let press = pressPoint else { return true }
            lastPoint = e.location; lastFlags = e.flags
            if !looked, !lookInFlight, Date().timeIntervalSince(lastLook) > 0.05 { look(press: press, now: e.location) }
            guard let w = window, let start = startFrame else { return true }
            if !isDragging, !frameInFlight, Date().timeIntervalSince(lastCheck) > 0.05 {
                lastCheck = Date()
                frameInFlight = true
                let gen = generation
                offWatch({ w.frame }) { [weak self] now in
                    guard let self, gen == self.generation else { return }
                    self.frameInFlight = false
                    self.checkMoved(w, start: start, now: now)
                }
            }
            if isDragging { update(lastPoint, flags: lastFlags) }
        case .leftMouseUp:
            if isDragging { finish() }
            else if pressPoint != nil, tool.partOn("drag"), window != nil || lookInFlight {
                // Up before the move was confirmed: decide once the answers are in (BUG 42).
                pendingDrop = (e.location, e.flags)
                if !lookInFlight { resolvePendingDrop() }
            } else { cancelQuietly() }
        case .rightMouseDown, .otherMouseDown:
            guard isDragging else { return true }
            let button = e.getIntegerValueField(.mouseEventButtonNumber)
            if button == 2 && s.middleClickMultiSelect && type == .otherMouseDown {
                stickyMulti.toggle(); anchor = nil
            } else if toggleMatches(type: type, button: button) {
                toggled.toggle()
            } else { return true }
            swallowedButton = true
            update(lastPoint, flags: lastFlags)
            return false
        case .rightMouseUp, .otherMouseUp:
            if swallowedButton { swallowedButton = false; return false }
        case .scrollWheel:
            guard isDragging, s.wheelSwitchesLayouts, tool.overlays.isShowing, let d = hitDisplay ?? tool.display(at: e.location) else { return true }
            let cycle = tool.library.wheelCycle
            guard cycle.count >= 2 else { return true }
            let delta = e.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            guard delta != 0 else { return false }
            if let next = ZoneLibrary.cycle(cycle, from: tool.library.layoutID(for: d, spanning: tool.spanning), forward: delta < 0) {
                tool.apply(next.id, to: d, flash: false)
                update(lastPoint, flags: lastFlags)
            }
            return false
        case .flagsChanged:
            if isDragging { lastFlags = e.flags; update(lastPoint, flags: e.flags) }
        case .keyDown:
            // Escape while zones show: drop without snapping.
            if isDragging && e.getIntegerValueField(.keyboardEventKeycode) == 53 { hit = nil; clearEdge(); tool.overlays.hideAll(); window = nil; isDragging = false }
        default: break
        }
        return true
    }

    /// Not a window move after all: forget it without touching the overlays.
    private func cancelQuietly() {
        pressPoint = nil; looked = false; window = nil; startFrame = nil; lookTries = 0; lastLook = .distantPast
        facts = nil; generation += 1; lookInFlight = false; frameInFlight = false; pressBounds = nil; pendingDrop = nil; lastCheck = .distantPast
    }

    /// The button came up before the app confirmed the move: read where the window is now; moved with its size kept,
    /// it is a window drag after all, dropped where the button came up (zones decide as during a drag).
    private func resolvePendingDrop() {
        guard let drop = pendingDrop, let w = window, let start = startFrame else { return cancelQuietly() }
        let gen = generation
        offWatch({ w.frame }) { [weak self] now in
            guard let self, gen == self.generation else { return }
            guard let now, (abs(now.minX - start.minX) > 2 || abs(now.minY - start.minY) > 2),
                  abs(now.width - start.width) < 1, abs(now.height - start.height) < 1 else { return self.cancelQuietly() }
            self.pendingDrop = nil
            self.lastPoint = drop.point; self.lastFlags = drop.flags
            self.began(w)
            self.update(drop.point, flags: drop.flags)
            if self.hit != nil { self.tool.model.log.log("Window Zones: the drop came before the window's move was confirmed; placed after the drop.") }
            self.finish()
        }
    }

    /// Finds the window being dragged, off the event watch. A slow app (Finder above all) can miss the Accessibility
    /// time limit; that is "don't know yet", so it looks again, up to four times 50 ms apart, the first at the press
    /// point and later ones under the pointer (the window moves with it). Only a real answer refuses (BUG 42).
    private func look(press: CGPoint, now: CGPoint) {
        lookTries += 1
        lastLook = Date()
        lookInFlight = true
        let at = lookTries == 1 ? press : now
        let gen = generation
        let box = pressBox
        let last = lookTries >= ZoneDragController.maxLooks
        var answer: AXProbe.AppAnswer?
        offWatch({ () -> (PointerTarget, WindowFacts?)? in
            if box.own { return nil }
            // First the window the window server had under the press, asked for by its app with time to answer (a
            // busy Mac misses the short limit of the lookup at a point: run 10); then the lookup at the point.
            if let b = box.value, let w = System.appWindow(pid: b.pid, matching: b.bounds) {
                return (PointerTarget(window: w, buttonSubrole: nil, buttonFrame: nil), w.facts)
            }
            if let t = System.target(at: at) { return (t, t.buttonSubrole == nil ? t.window.facts : nil) }
            // The last look found nothing: how the pressed window's app answers, for the log.
            if last, let b = box.value { answer = System.selfTest ? System.stubAppAnswer : AXProbe.appAnswer(pid: b.pid) }
            return nil
        }) { [weak self] result in
            guard let self, gen == self.generation else { return }
            self.lookInFlight = false
            if box.own {
                // Our own window: nothing to look at, nothing to log.
                self.looked = true
                if self.pendingDrop != nil { self.cancelQuietly() }
                return
            }
            if let (t, f) = result {
                if t.buttonSubrole != nil {
                    self.looked = true
                } else if let f {
                    self.looked = true
                    if self.tool.refusal(t.window, facts: f, forZones: false) == nil {
                        self.window = t.window
                        // A slow answer can come after the window has moved: the press-time place is the start then.
                        if let b = self.pressBounds, b.pid == t.window.pid,
                           abs(b.bounds.width - f.frame.width) < 1, abs(b.bounds.height - f.frame.height) < 1 {
                            self.startFrame = b.bounds
                        } else {
                            self.startFrame = f.frame
                        }
                        self.facts = f
                    }
                }
            }
            if !self.looked && self.lookTries >= ZoneDragController.maxLooks {
                self.looked = true
                self.logMiss(answer, at: at)
            }
            // The button is already up: finish the drop now that the window is known (or give up).
            if self.pendingDrop != nil {
                if self.window != nil { self.resolvePendingDrop() }
                else if self.looked { self.cancelQuietly() }
                else if let press = self.pressPoint { self.look(press: press, now: self.pendingDrop!.point) }
            }
        }
    }

    /// Why a drag found no window, in the log (run 12: "didn't answer in time" was logged while macOS was answering
    /// at once, each window as its app). A window answered as its app also runs the probes in a second process.
    func logMiss(_ answer: AXProbe.AppAnswer?, at p: CGPoint) {
        let app = pressBounds.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName } ?? L("the app")
        let log = tool.model.log
        switch answer {
        case .appOnly?:
            log.log(Lf(L("Window Zones: macOS answered for %@ as a whole, not for its windows (no window with a place to move); this drag shows no zones."), app))
            AXProbe.inSeparateProcess(p) { out in log.log("AX probe in a separate process (after that drag):\n" + out) }
        case .noWindows?:
            log.log(Lf(L("Window Zones: macOS lists no windows for %@; this drag shows no zones."), app))
        case .noMatch(let n)?:
            log.log(Lf(L("Window Zones: none of the %d windows of %@ is at the dragged window's place; this drag shows no zones."), n, app))
        case .error(let e)?:
            log.log(Lf(L("Window Zones: %@ didn't give its windows (%@); this drag shows no zones."), app, e))
        case .noAnswer?, nil:
            log.log("Window Zones: the window under the pointer didn't answer in time; this drag shows no zones.")
        }
        // Any answer that wasn't a timeout: the probes in a second process too (BUG 58 in run 13: Finder's windows
        // answered with places that matched nothing, and no probe followed).
        switch answer {
        case .noWindows?, .noMatch?, .error?:
            AXProbe.inSeparateProcess(p) { out in log.log("AX probe in a separate process (after that drag):\n" + out) }
        default: break
        }
    }

    /// The window moved while keeping its size: a move, so zones may show. Resized: an edge or corner resize.
    private func checkMoved(_ w: WindowHandle, start: CGRect, now: CGRect?) {
        guard !isDragging, let now else { return }
        if (abs(now.minX - start.minX) > 2 || abs(now.minY - start.minY) > 2) && abs(now.width - start.width) < 1 && abs(now.height - start.height) < 1 {
            began(w)
            update(lastPoint, flags: lastFlags)
        } else if abs(now.width - start.width) >= 1 || abs(now.height - start.height) >= 1 {
            // An edge or corner resize: never shows zones; a zoned window resized by hand forgets its old size.
            tool.revert.setOriginal(w.key, nil)
            window = nil
        }
    }

    /// Accessibility work away from the event watch (a slow answer there makes macOS pause the watch); the answer
    /// comes back on the main thread. The self-test runs it at once.
    private func offWatch<T>(_ work: @escaping () -> T, then: @escaping (T) -> Void) {
        if System.selfTest { return then(work()) }
        Self.axQueue.async {
            let r = work()
            DispatchQueue.main.async { then(r) }
        }
    }

    /// Refused for zones or edges, from the facts read for this drag when there are some.
    private func refused(_ w: WindowHandle, forZones: Bool) -> Bool {
        if let f = facts, w === window { return tool.refusal(w, facts: f, forZones: forZones) != nil }
        return tool.refusal(w, forZones: forZones) != nil
    }

    private func toggleMatches(type: CGEventType, button: Int64) -> Bool {
        switch s.mouseToggle {
        case .off: return false
        case .right: return type == .rightMouseDown
        case .middle: return button == 2
        case .extra: return button >= 3
        }
    }

    private func began(_ w: WindowHandle) {
        isDragging = true
        wasZoned = tool.zoned[w.key] != nil
        // A zoned window that starts moving leaves its zone; its app's last zone on that display is forgotten.
        if let z = tool.zoned[w.key] {
            tool.zoned[w.key] = nil
            if let b = w.bundleID, tool.library.lastZones[b]?.displayKey == z.display { tool.changeLibrary { $0.lastZones[b] = nil } }
        }
    }

    /// While moving: zones (when shown) or edge snap.
    func update(_ p: CGPoint, flags: CGEventFlags, windowOverride: WindowHandle? = nil) {
        guard let w = windowOverride ?? window, let d = tool.display(at: p) else { return }
        let held = ModifierSet(eventFlags: flags.rawValue)
        let modifierLayout = s.layout(forModifier: held).flatMap { tool.library.layout($0) }
        let show = tool.partOn("drag") && !refused(w, forZones: true)
            && (windowOverride == nil ? s.zonesShown(held: held, toggled: toggled) : modifierLayout != nil)
        guard show else {
            if hit != nil || tool.overlays.isShowing { hit = nil; anchor = nil; tool.overlays.hideAll() }
            if tool.partOn("edges") { trackEdge(p, display: d, window: w) }
            return
        }
        clearEdge()
        let layout = modifierLayout ?? tool.layout(for: d)
        let area = tool.area(for: d)
        let rects = ZoneMath.rects(layout, in: area)
        guard !rects.isEmpty else { hit = nil; tool.overlays.hideAll(); return }
        var h = ZoneMath.hit(p, in: rects, distance: Double(layout.highlightDistance), rule: s.overlapRule)
        let multi = stickyMulti || (!s.multiSelectKey.isEmpty && held.isSuperset(of: s.multiSelectKey) && s.multiSelectKey != s.activationKey)
        if multi, let cur = h {
            if anchor == nil { anchor = cur.indices }
            h = ZoneMath.select(from: anchor!, to: cur.indices, in: rects)
        } else if !multi { anchor = nil }
        hit = h
        hitDisplay = d
        tool.overlays.show(display: d, zones: rects, highlighted: h?.indices ?? [], target: h?.rect, settings: s)
        if s.showOnAllDisplays && !tool.spanning {
            for other in tool.displays where other.key != d.key {
                tool.overlays.show(display: other, zones: tool.zoneRects(other), highlighted: [], target: nil, settings: s)
            }
        } else {
            for other in tool.displays where other.key != d.key { tool.overlays.hide(display: other.key) }
        }
    }

    // MARK: Edge snap

    func trackEdge(_ p: CGPoint, display d: DisplayInfo, window w: WindowHandle) {
        guard let z = EdgeSnap.zone(at: p, display: d.frame),
              !(s.ignoreSharedEdges && EdgeSnap.bordersAnother(z, at: p, display: d, in: tool.displays)),
              s.edgeAction(z) != .nothing, !refused(w, forZones: false) else {
            clearEdge(); return
        }
        if z == edgeZone, edgeDisplay?.key == d.key {
            // Sliding along an edge with a menu moves through it.
            if var t = edgeTarget, !t.menu.isEmpty, let i = EdgeSnap.menuIndex(at: p, zone: z, display: d.frame, count: t.menu.count), i != t.menuIndex {
                t.menuIndex = i
                t.frame = frame(for: t.menu[i], window: w, display: d)
                edgeTarget = t
                showEdge()
            }
            return
        }
        clearEdge()
        edgeZone = z
        edgeDisplay = d
        let fire = { [weak self] in
            guard let self, self.edgeZone == z else { return }
            let action = self.s.edgeAction(z)
            var menu: [CustomAction] = []
            var f: CGRect?
            switch action {
            case .nothing: return
            case .placement(let pl): f = pl.rect(window: w.frame ?? .zero, area: d.visibleFrame, gaps: self.s.gaps)
            case .custom(let id):
                guard let a = self.tool.customAction(id) else { return }
                if a.kind == .folder && !z.isCorner {
                    menu = a.children.filter { $0.kind.movesWindow || $0.kind == .chain }
                } else if a.kind == .folder {
                    // Corners take the folder's first item.
                    if let first = a.children.first(where: { $0.kind.movesWindow }) { f = self.frame(for: first, window: w, display: d); menu = [] }
                } else {
                    f = self.frame(for: a, window: w, display: d)
                }
            }
            let idx = menu.isEmpty ? nil : EdgeSnap.menuIndex(at: self.lastPoint, zone: z, display: d.frame, count: menu.count)
            if let idx { f = self.frame(for: menu[idx], window: w, display: d) }
            self.edgeTarget = (f, action, d, menu, idx)
            self.showEdge()
        }
        if System.selfTest || s.edgeSnapDelay <= 0 { fire() } else {
            edgeTimer = Timer.scheduledTimer(withTimeInterval: s.edgeSnapDelay, repeats: false) { _ in fire() }
        }
    }

    private func frame(for a: CustomAction, window w: WindowHandle, display d: DisplayInfo) -> CGRect? {
        guard let f = w.frame else { return nil }
        let ctx = ActionContext(window: f, display: d, displays: tool.displays, gaps: s.gaps, original: tool.revert.original(w.key))
        if a.kind == .chain {
            return a.chainMode == .runAll ? ActionEngine.runAll(a, ctx) : ActionEngine.steps(a).first.flatMap { if case .frame(let r) = ActionEngine.outcome($0, ctx) { return r } else { return nil } }
        }
        if case .frame(let r) = ActionEngine.outcome(a, ctx) { return r }
        return nil
    }

    private func showEdge() {
        guard let t = edgeTarget, let f = t.frame else { tool.overlays.hideOutline(); return }
        let label = t.menuIndex.map { i in t.menu.enumerated().map { $0.offset == i ? "▶ " + $0.element.displayName : "   " + $0.element.displayName }.joined(separator: "\n") }
        tool.overlays.showOutline(f, style: s.outline, wash: true, label: label, dim: s.dimOthers, displays: tool.displays)
    }

    private func clearEdge() {
        edgeTimer?.invalidate(); edgeTimer = nil
        if edgeTarget != nil { tool.overlays.hideOutline() }
        edgeZone = nil; edgeTarget = nil; edgeDisplay = nil
    }

    // MARK: Drop

    private func finish() {
        defer { cancel() }
        // Checks that ask the app (still open, full screen) wait for the placing step, off the event watch (BUG 42).
        guard let w = window, !(facts?.isFullScreen ?? false) else { return }
        if let h = hit, let d = hitDisplay {
            let indices = h.indices
            let rect = h.rect
            // Let the app finish its own drag first.
            after(0.05) { [tool] in
                guard w.isAlive else { return tool.model.log.log("Window Zones: the window closed before it could be placed.") }
                guard !w.isFullScreen else { return }
                tool.place(w, rect, zone: (d, indices))
            }
            return
        }
        if let t = edgeTarget {
            let menuItem = t.menuIndex.map { t.menu[$0] }
            after(0.05) { [tool] in
                if let item = menuItem { tool.run(item, on: w, display: t.display); return }
                switch t.action {
                case .placement(let p): tool.run(p, on: w, display: t.display)
                case .custom(let id): if let a = tool.customAction(id) {
                    if a.kind == .folder, let first = a.children.first(where: { $0.kind.movesWindow }) { tool.run(first, on: w, display: t.display) } else { tool.run(a, on: w, display: t.display) }
                }
                case .nothing: break
                }
            }
            return
        }
        // A moved window dropped with no zone while zones were to show: say why, so a slip can be traced (run 11 saw one
        // Finder drop with no log line at all).
        if tool.partOn("drag"), s.zonesShown(held: ModifierSet(eventFlags: lastFlags.rawValue), toggled: toggled) {
            let why = facts.flatMap { tool.refusal(w, facts: $0, forZones: true) } ?? (tool.overlays.isShowing ? "no zone under the pointer" : "zones weren't showing")
            tool.model.log.log("Window Zones: \(w.appName) dropped at \(Int(lastPoint.x)),\(Int(lastPoint.y)) without a zone (\(why)).")
        }
        // Dragged out of a zone: the window gets its earlier size back.
        let restore = s.restoreSize == .fromAnyPosition || (s.restoreSize == .fromZones && wasZoned)
        if restore, let original = tool.revert.original(w.key) {
            let pointer = lastPoint
            after(0.05) { [tool] in
                guard let now = w.frame else { return }
                let back = GrabMath.restored(now, to: original.size, pointer: pointer)
                tool.model.log.log(String(format: "Window Zones: %@ dragged out of a zone; earlier size given back (%d×%d at %d,%d).",
                                          w.appName, Int(back.width), Int(back.height), Int(back.minX), Int(back.minY)))
                _ = System.setFrame(w, back)
                tool.revert.setOriginal(w.key, nil)
            }
        }
    }

    private func after(_ t: TimeInterval, _ f: @escaping () -> Void) {
        if System.selfTest { f() } else { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
    }

    // MARK: Self-test entry points (a drag without real events)

    func simulate(press: CGPoint, window w: WindowHandle) {
        cancel()
        pressPoint = press; looked = true; window = w; startFrame = w.frame; facts = w.facts
        began(w)
    }
    func simulateMove(to p: CGPoint, flags: CGEventFlags) { lastPoint = p; lastFlags = flags; update(p, flags: flags) }
    func simulateDrop() { finish() }

    /// Hover-move ended over a zone or an edge: drop there.
    func externalDrop(_ w: WindowHandle) {
        guard hit != nil || edgeTarget != nil else { return }
        window = w
        finish()
    }
}
