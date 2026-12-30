import AppKit
import ToolboxCore

/// Grab and move: hold the modifier and drag anywhere inside a window to move it, right-drag to resize from the
/// nearest edge or corner, add the opposite-edge key to move the far edge. Hover move and hover resize follow the
/// pointer while their keys are held, with no click.
final class GrabController {
    unowned let tool: ZonesTool
    init(tool: ZonesTool) { self.tool = tool }

    enum Mode: Equatable { case none, move, resize(GrabMath.Handle), hoverMove, hoverResize(GrabMath.Handle) }
    private(set) var mode: Mode = .none
    private(set) var window: WindowHandle?
    private var startPoint = CGPoint.zero
    private var startFrame = CGRect.zero
    private var lastApply = Date.distantPast
    private(set) var moved = false
    /// This press grabbed at once (a later press in the same hold): no drag distance, no click when it doesn't move.
    private var instant = false
    private var button: CGMouseButton = .left
    private var flags: CGEventFlags = []
    private var lastFrame: CGRect?
    /// The modifier hold this press belongs to.
    private(set) var hold = GrabHold()
    /// Releases to hold back: a second button pressed mid-drag, or the button of a press whose click was already
    /// delivered when the modifier was let go early.
    private var swallowUps: Set<UInt32> = []

    var isBusy: Bool { mode != .none }
    var g: GrabSettings { tool.settings.grab }

    func cancel() {
        mode = .none; window = nil; moved = false; instant = false; lastFrame = nil
        tool.overlays.hideOutline()
    }

    private func frontAppUntouched() -> Bool {
        let front = NSWorkspace.shared.frontmostApplication
        let title = System.selfTest ? nil : System.focusedWindow()?.title
        return g.isUntouched(appName: front?.localizedName, bundleID: front?.bundleIdentifier, title: title)
    }

    private func baseHeld(_ held: ModifierSet) -> Bool { !g.modifier.isEmpty && held.isSuperset(of: g.modifier) }

    /// Mouse events posted by another app (remote control, automation tools) never start a grab; our own replays are
    /// let through by the tap before they get here.
    static func isPostedByAnApp(_ e: CGEvent) -> Bool {
        let pid = pid_t(e.getIntegerValueField(.eventSourceUnixProcessID))
        guard pid > 0, pid != getpid() else { return false }
        return NSRunningApplication(processIdentifier: pid) != nil
    }

    /// Returns false to hold the event back.
    func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        guard tool.partOn("grab") else { if isBusy { cancel() }; hold = GrabHold(); return true }
        let held = ModifierSet(eventFlags: e.flags.rawValue)
        switch type {
        case .leftMouseDown, .rightMouseDown:
            let pressed: CGMouseButton = type == .rightMouseDown ? .right : .left
            if mode == .move || isResizeDrag {
                // The modifier is gone (its release was missed): the stuck drag ends and the press goes to the app.
                if !baseHeld(held) { endEarly(deliver: false); return true }
                // A second button during a drag is held back with its release.
                if pressed != button { swallowUps.insert(pressed.rawValue); return false }
                return false
            }
            if mode != .none { return true }
            if GrabController.isPostedByAnApp(e) { return true }
            let base = g.modifier
            guard !base.isEmpty else { return true }
            let opposite = g.resizeWithModifier && !g.oppositeEdgeKey.isEmpty && held == base.union(g.oppositeEdgeKey) && base.union(g.oppositeEdgeKey) != base
            guard held == base || opposite else { return true }
            if hold.state == .idle { hold.modifier(held: true) }
            guard hold.mayGrab else { return true }
            let right = pressed == .right
            // Resizing off: a modifier-right-click is a normal right-click (context menus keep working).
            if right && !g.resizeWithModifier { hold.passedThrough(countsForHold: true); return true }
            switch begin(at: e.location, right: right, opposite: opposite, flags: e.flags) {
            case .started: return false
            case .refused(let counts): hold.passedThrough(countsForHold: counts); return true
            }
        case .leftMouseDragged, .rightMouseDragged:
            guard mode == .move || isResizeDrag else { return true }
            follow(e.location)
            return false
        case .leftMouseUp, .rightMouseUp:
            let released: CGMouseButton = type == .rightMouseUp ? .right : .left
            if swallowUps.remove(released.rawValue) != nil { return false }
            guard (mode == .move || isResizeDrag) && released == button else { return true }
            finish(at: e.location)
            return false
        case .flagsChanged:
            let down = baseHeld(held)
            // Modifier let go before the pointer moved: the click is delivered now, its release held back later.
            if !down && (mode == .move || isResizeDrag) { endEarly(deliver: true) }
            // (after ending, so the next hold starts fresh)
            hold.modifier(held: down)
            hoverKeys(held, at: e.location)
        case .keyDown:
            // Another key before a grab: the modifier belongs to that shortcut, not to us, until pressed again.
            if mode == .none && hold.state != .idle { hold.otherKey() }
        case .mouseMoved:
            if mode == .hoverMove || isHoverResize { follow(e.location) }
        default: break
        }
        return true
    }

    /// The press is over while the button is still down (modifier let go, or a stuck drag): a press that hadn't
    /// moved goes to the app as a click; a drag ends where the window is. Its button release is held back.
    private func endEarly(deliver: Bool) {
        if deliver && !moved && !instant {
            System.replayClick(at: startPoint, button: button, flags: flags)
            hold.passedThrough(countsForHold: true)
        }
        swallowUps.insert(button.rawValue)
        cancel()
    }

    /// Another app came to the front during a hold: an event tap can miss key releases then, so the real modifier
    /// state is read again; held keys are forgotten, and a press or drag whose modifier is gone ends.
    func frontAppChanged() {
        let held = ModifierSet(eventFlags: System.modifierFlagsNow)
        let down = baseHeld(held)
        if !down {
            if mode == .move || isResizeDrag { endEarly(deliver: true) }
            else if mode == .hoverMove || isHoverResize { cancel() }
        }
        hold = GrabHold()
        if down { hold.modifier(held: true) }
    }

    private var isResizeDrag: Bool { if case .resize = mode { return true }; return false }
    private var isHoverResize: Bool { if case .hoverResize = mode { return true }; return false }

    enum BeginResult: Equatable { case started, refused(countsForHold: Bool) }

    /// Starts a grab. A refusal says whether it counts as the press going to an app (front app left alone, full-screen
    /// app) or not (system surfaces, excluded apps, windows that can't move).
    @discardableResult
    func begin(at p: CGPoint, right: Bool, opposite: Bool, flags f: CGEventFlags) -> BeginResult {
        if frontAppUntouched() { return .refused(countsForHold: true) }
        if g.skipFullScreenFront && System.frontAppIsFullScreen { return .refused(countsForHold: true) }
        guard let t = System.target(at: p), t.buttonSubrole == nil else { return .refused(countsForHold: false) }
        let w = t.window
        if g.isExcluded(appName: w.appName, bundleID: w.bundleID, title: w.title) { return .refused(countsForHold: false) }
        guard w.canMove, !w.isFullScreen, let frame = w.frame else { return .refused(countsForHold: false) }
        // Fixed-size windows let a resize drag through as a normal click.
        if (right || opposite) && !w.canResize { return .refused(countsForHold: true) }
        window = w
        startPoint = p
        startFrame = frame
        moved = false
        instant = hold.grabsAtOnce
        button = right ? .right : .left
        flags = f
        let handle = GrabMath.nearestHandle(p, in: frame)
        mode = opposite ? .resize(handle.opposite) : right ? .resize(handle) : .move
        if g.bringToFront { System.raise(w) }
        return .started
    }

    func follow(_ p: CGPoint) {
        guard let w = window else { return }
        let d = CGVector(dx: p.x - startPoint.x, dy: p.y - startPoint.y)
        if !moved {
            guard hypot(d.dx, d.dy) >= GrabMath.dragDistance || instant || mode == .hoverMove || isHoverResize else { return }
            guard d.dx != 0 || d.dy != 0 else { return }
            moved = true
            if mode == .move || isResizeDrag { hold.grabbed() }
            tool.revert.willChange(w.key, current: startFrame)
            tool.zoned[w.key] = nil
        }
        // About 60 updates a second for moves, 120 for resizes.
        let interval: TimeInterval = (mode == .move || mode == .hoverMove) ? 0.016 : 0.008
        guard Date().timeIntervalSince(lastApply) >= interval || System.selfTest else { return }
        lastApply = Date()
        let target: CGRect
        switch mode {
        case .move, .hoverMove: target = startFrame.offsetBy(dx: d.dx, dy: d.dy)
        case .resize(let h), .hoverResize(let h): target = GrabMath.resize(startFrame, handle: h, by: d)
        case .none: return
        }
        if mode == .move || mode == .hoverMove { _ = System.setPosition(w, target.origin) } else { _ = System.setFrame(w, target) }
        lastFrame = target
        if g.showOutline || g.showGeometry {
            tool.overlays.showOutline(target, style: .accent, wash: g.showOutline, gold: g.showOutline, label: g.showGeometry ? GrabMath.geometryText(target) : nil)
        }
        // Hover-move hands over to edge snap and to layouts picked by its modifier.
        if mode == .hoverMove { tool.drag.update(p, flags: flags, windowOverride: w) }
    }

    func finish(at p: CGPoint) {
        defer { cancel() }
        if moved, let w = window, let f = lastFrame { tool.revert.didChange(w.key, to: f) }
        if !moved && !instant {
            // Just a modifier-click: it reaches the app as one (and the rest of this hold passes through).
            System.replayClick(at: startPoint, button: button, flags: flags)
            hold.passedThrough(countsForHold: true)
        }
        // A later press in the same hold that didn't move does nothing.
    }

    private func hoverKeys(_ held: ModifierSet, at p: CGPoint) {
        if mode == .hoverMove || isHoverResize {
            let still = (mode == .hoverMove && held == g.hoverMoveModifier) || (isHoverResize && held == g.hoverResizeModifier)
            if !still {
                if let w = window, let f = lastFrame { tool.revert.didChange(w.key, to: f) }
                if mode == .hoverMove, let w = window { tool.drag.externalDrop(w) }
                cancel()
            }
            return
        }
        guard mode == .none else { return }
        let move = g.hoverMove && !g.hoverMoveModifier.isEmpty && held == g.hoverMoveModifier
        let resize = g.hoverResize && !g.hoverResizeModifier.isEmpty && held == g.hoverResizeModifier && !move
        guard move || resize, !frontAppUntouched(), !(g.skipFullScreenFront && System.frontAppIsFullScreen) else { return }
        guard let t = System.target(at: p), !g.isExcluded(appName: t.window.appName, bundleID: t.window.bundleID, title: t.window.title),
              t.window.canMove, let frame = t.window.frame else { return }
        window = t.window
        startPoint = p
        startFrame = frame
        moved = false
        flags = CGEventFlags(rawValue: held.eventFlags)
        if move { mode = .hoverMove } else {
            guard t.window.canResize else { window = nil; return }
            mode = .hoverResize(g.hoverResizeMode == .bottomRight ? .bottomRight : GrabMath.nearestCorner(p, in: frame))
        }
    }

    // MARK: Self-test

    /// One press-drag-release in a fresh hold of the modifier.
    func simulate(_ w: WindowHandle, from p: CGPoint, to q: CGPoint, right: Bool = false, opposite: Bool = false) {
        System.stubUnderPointer = w
        hold = GrabHold()
        hold.modifier(held: true)
        guard begin(at: p, right: right, opposite: opposite, flags: []) == .started else { return }
        follow(q)
        finish(at: q)
    }
}
