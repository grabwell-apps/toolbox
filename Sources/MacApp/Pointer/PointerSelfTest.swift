import AppKit
import ToolboxCore

extension SelfTest {
    /// Pointer Tools off screen: events are fed by hand, the overlays only work out what they would draw, pointer
    /// moves and clicks are recorded by `System`, the clock is moved by hand.
    static func pointerChecks(_ model: AppModel, _ c: AppController, _ tool: PointerTool, _ sc: Scratch) {
        System.resetRecorded()
        var t: TimeInterval = 1000
        tool.clock = { t }
        System.stubPointer = CGPoint(x: 400, y: 300)
        System.stubFullScreenFront = false
        System.stubFocused = nil
        func ev(_ k: PointerInput.Kind, _ p: CGPoint = System.stubPointer, secondary: Bool = false, delta: CGVector = .zero,
                control: Bool = false, keyCode: UInt16 = 0, at: CGPoint? = nil) {
            tool.handle(PointerInput(kind: k, point: at ?? p, secondary: secondary, delta: delta, control: control, keyCode: keyCode))
        }
        let main = "test-main"

        // Input Monitoring granted (stub) for the tool's own checks; fix round 7 checks the waiting state.
        let savedIM = System.stubPermissions[.inputMonitoring]
        System.stubPermissions[.inputMonitoring] = .granted
        defer { System.stubPermissions[.inputMonitoring] = savedIM }
        check(!ToolCatalog.tool("pointer")!.defaultEnabled, "Pointer Tools is off until chosen (it needs permissions)")
        _ = model.setEnabled("pointer", false)
        System.resetRecorded()
        tool.updateWatch()
        check(!System.didRecord("pointer watch"), "nothing is watched while it is off")
        check(model.setEnabled("pointer", true) == nil && tool.active, "switching it on starts it")
        check(System.didRecord("pointer watch"), "it watches the mouse and keys once switched on")
        check(WatchStatus.shared.states["pointer"]?.phase == .running, "the Permissions card shows its watcher running")
        check(c.hotKeys.keys["pointer.highlighter"] != nil && c.hotKeys.keys["pointer.crosshairs"] != nil, "its shortcuts register")
        check(c.hotKeys.keys["pointer.jump"] == nil, "parts that are off by default have no shortcuts")

        // Find My Pointer: left ⌃ twice.
        ev(.flags, control: true, keyCode: 59); ev(.flags, keyCode: 59)
        t += 0.2
        ev(.flags, control: true, keyCode: 59)
        check(tool.effects.findStarted != nil && tool.overlay.isShowing, "pressing left ⌃ twice spotlights the pointer")
        check(tool.overlay.lastShapes[main]?.first?.kind == .dim && tool.overlay.lastShapes[main]?.first?.rect?.width == 1800,
              "the screen dims around the pointer, starting zoomed out")
        t += 0.6
        ev(.move, CGPoint(x: 410, y: 300))
        check(tool.overlay.lastShapes[main]?.first?.rect?.width == 200, "the spotlight shrinks to its radius")
        ev(.key, keyCode: 0)
        check(tool.effects.findStarted == nil && !tool.overlay.isShowing, "any key ends it")
        ev(.flags, control: true, keyCode: 59); t += 0.2; ev(.flags, control: true, keyCode: 59)
        t += 2
        tool.redraw()
        check(tool.effects.findStarted != nil, "it waits for the pointer to move before counting the idle second")
        t += 0.1; ev(.flags, control: true, keyCode: 59)
        check(tool.effects.findStarted == nil, "a third ⌃ closes it")
        ev(.flags, control: true, keyCode: 59); t += 0.2; ev(.flags, control: true, keyCode: 59)
        ev(.move, CGPoint(x: 405, y: 300))
        t += 2
        tool.redraw()
        check(tool.effects.findStarted == nil, "it ends about a second after the mouse stops")
        t += 1
        ev(.flags, control: true, keyCode: 59); t += 0.2; ev(.flags, control: true, keyCode: 59, at: CGPoint(x: 480, y: 300))
        check(tool.effects.findStarted == nil, "the pointer moved between the presses: not a double ⌃")
        t += 1
        tool.perform("pointer.find")
        check(tool.effects.findStarted != nil, "the shortcut finds the pointer")
        tool.perform("pointer.find")
        check(tool.effects.findStarted == nil, "and closes it again")
        tool.perform("pointer.find"); tool.screenLocked()
        check(tool.effects.findStarted == nil, "locking the screen closes it")
        ev(.flags, control: true, keyCode: 62); t += 0.2; ev(.flags, control: true, keyCode: 62)
        check(tool.effects.findStarted == nil, "the right ⌃ key doesn't start it while the left one is chosen")
        t += 1
        ev(.flags, control: true, keyCode: 59); t += 0.1; ev(.flags, keyCode: 56); t += 0.1; ev(.flags, control: true, keyCode: 59)
        check(tool.effects.findStarted == nil, "another key in between starts over")
        t += 1
        ev(.flags, control: true, keyCode: 59); t += 0.9; ev(.flags, control: true, keyCode: 59)
        check(tool.effects.findStarted == nil, "two presses slower than a double-click don't count")
        System.stubFullScreenFront = true
        tool.startFind()
        check(tool.effects.findStarted == nil, "not while a full-screen app is in front")
        System.stubFullScreenFront = false
        tool.update { $0.find.excludedApps = [AppRef(bundleID: "com.example.game", name: "Game")] }
        System.stubFocused = FakeWindow(key: "g", app: "Game", bundleID: "com.example.game", frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        tool.startFind()
        check(tool.effects.findStarted == nil, "not while an excluded app is in front")
        System.stubFocused = nil
        tool.update { $0.find.excludedApps = []; $0.find.activation = .shake }
        for i in 0..<20 { t += 0.03; ev(.move, CGPoint(x: i % 2 == 0 ? 400 : 560, y: 300)) }
        check(tool.effects.findStarted != nil, "shaking the mouse finds the pointer")
        tool.endFind()
        System.stubReduceMotion = true
        tool.startFind()
        check(tool.overlay.lastShapes[main]?.first?.rect?.width == 200, "with Reduce Motion it doesn't zoom")
        System.stubReduceMotion = false
        tool.endFind()
        tool.update { $0.find.activation = .leftControlTwice }

        // Click highlighter.
        c.hotKeys.keys["pointer.highlighter"]?.fire()
        check(tool.highlighterOn, "the shortcut turns the click highlighter on")
        ev(.down, CGPoint(x: 200, y: 200))
        check(tool.effects.marks.count == 1 && tool.overlay.lastShapes[main]?.contains { $0.kind == .stroke } == true, "a click shows a ripple")
        ev(.up, CGPoint(x: 200, y: 200))
        t += 2
        tool.redraw()
        check(tool.effects.marks.isEmpty && !tool.overlay.isShowing, "it fades away")
        ev(.down, CGPoint(x: 200, y: 200))
        t += 1; tool.redraw()
        check(tool.overlay.lastShapes[main]?.contains { $0.kind == .stroke && $0.glow } == true, "a held button shows a glowing ring until released")
        ev(.up, CGPoint(x: 200, y: 200))
        t += 2; tool.redraw()
        check(tool.effects.marks.isEmpty, "the ring fades after release")
        tool.update { $0.highlighter.style = .circle }
        ev(.down, CGPoint(x: 220, y: 220), secondary: true)
        let fill = tool.overlay.lastShapes[main]?.first { $0.kind == .fill }
        check(fill?.color == "#0000FF", "a right click shows in the right-click colour")
        ev(.up, CGPoint(x: 220, y: 220), secondary: true)
        t += 0.3; tool.redraw()
        check(tool.overlay.lastShapes[main]?.first { $0.kind == .fill }?.alpha ?? 0 > 0.4, "it stays during the fade delay")
        t += 0.4; tool.redraw()
        check(tool.overlay.lastShapes[main]?.first { $0.kind == .fill }?.alpha ?? 1 < 0.3, "then fades out")
        tool.update { $0.highlighter.style = .ripple }
        tool.setHighlighter(false)
        t += 2; tool.redraw()

        // Halo and spotlight, with the size keys only while on.
        tool.perform("pointer.halo")
        check(tool.haloOn && tool.overlay.lastShapes[main]?.contains { $0.kind == .fill } == true, "the halo follows the pointer")
        check(c.hotKeys.keys["pointer.bigger"] != nil, "⌃= and ⌃- work while the halo is on")
        let size = tool.settings.halo.size
        tool.perform("pointer.bigger")
        check(tool.settings.halo.size == size + 10, "⌃= makes the halo bigger")
        tool.update { $0.halo.hideWhenIdle = 2 }
        t += 3; tool.redraw()
        check(!tool.effects.haloVisible && !tool.overlay.isShowing, "the halo hides when the mouse is still (option)")
        ev(.move, CGPoint(x: 300, y: 300))
        check(tool.effects.haloVisible && tool.overlay.isShowing, "and comes back when it moves")
        tool.update { $0.halo.hideWhenIdle = 0; $0.halo.size = size }
        tool.perform("pointer.halo")
        check(!tool.haloOn && c.hotKeys.keys["pointer.bigger"] == nil, "the size keys are free again when it's off")
        tool.perform("pointer.spotlight")
        check(tool.overlay.lastShapes[main]?.first?.kind == .dim, "the spotlight darkens everything but the pointer")
        tool.perform("pointer.spotlight")

        // Crosshairs.
        tool.perform("pointer.crosshairs")
        check(tool.crosshairsOn && tool.overlay.lastShapes[main]?.filter { $0.kind == .rect }.count == 8, "crosshairs: four lines with borders")
        check(tool.menuItems().first { $0.title == L("Crosshairs") }?.state == .on, "the menu shows crosshairs ticked")
        check((try? tool.run("crosshairs", arguments: ["arg00=off"])) == L("Off") && !tool.crosshairsOn, "run pointer crosshairs off")
        check((try? tool.run("crosshairs", arguments: ["arg00=sideways"])) == nil, "a wrong value is refused")
        check(!tool.overlay.isShowing, "nothing on screen when every effect is off")

        // Parts that are off by default: Wrap, Jump, Gliding.
        check((try? tool.run("wrap", arguments: [])) == nil, "a part that is off can't be used")
        model.settings.enabled["pointer/wrap"] = true
        model.settings.enabled["pointer/jump"] = true
        model.settings.enabled["pointer/gliding"] = true
        SelfTest.wait(2) { c.hotKeys.keys["pointer.jump"] != nil }
        check(c.hotKeys.keys["pointer.jump"] != nil, "switching a part on registers its shortcut")
        tool.setWrap(true)
        System.resetRecorded()
        ev(.move, CGPoint(x: 0, y: 300), delta: CGVector(dx: -5, dy: 0))
        check(System.didRecord("warp 1438,300"), "leaving the left edge brings the pointer back at the right edge")
        System.resetRecorded()
        ev(.drag, CGPoint(x: 0, y: 300), delta: CGVector(dx: -5, dy: 0))
        check(!System.didRecord("warp"), "not while dragging (default)")
        System.resetRecorded()
        ev(.move, CGPoint(x: 1439, y: 300), delta: CGVector(dx: 5, dy: 0))
        check(!System.didRecord("warp"), "right after a wrap it doesn't wrap back until the pointer moved 50 points")
        tool.update { $0.wrap.activation = .holdControl }
        ev(.flags, keyCode: 59)
        ev(.move, CGPoint(x: 0, y: 300), delta: CGVector(dx: -5, dy: 0))
        check(!System.didRecord("warp"), "only while ⌃ is held (option)")
        ev(.move, CGPoint(x: 0, y: 300), delta: CGVector(dx: -5, dy: 0), control: true)
        check(System.didRecord("warp"), "with ⌃ held it wraps")
        tool.update { $0.wrap.activation = .always; $0.wrap.offWithOneDisplay = true }
        System.resetRecorded()
        ev(.move, CGPoint(x: 0, y: 300), delta: CGVector(dx: -5, dy: 0))
        check(!System.didRecord("warp"), "off with a single display (option)")
        tool.update { $0.wrap.offWithOneDisplay = false }
        tool.setWrap(false)

        System.stubPointer = CGPoint(x: 400, y: 300)
        tool.jump.open()
        check(System.didRecord("pointer jump open") && tool.jump.layout?.thumbnails.count == 1, "Pointer Jump shows a map of the displays")
        check(tool.jump.key(19, characters: "2") && tool.jump.isOpen, "a display number that doesn't exist does nothing")
        System.resetRecorded()
        _ = tool.jump.key(18, characters: "1")
        check(System.didRecord("warp 720,450") && !tool.jump.isOpen, "1 moves the pointer to the first display's centre")
        tool.jump.open()
        if let r = tool.jump.layout?.thumbnails.first {
            tool.jump.click(at: CGPoint(x: r.minX + r.width / 4, y: r.minY + r.height / 4))
            check(System.didRecord("warp 360,225") && !tool.jump.isOpen, "clicking the map moves the pointer there")
        }
        tool.jump.open()
        _ = tool.jump.key(53, characters: "")
        check(!tool.jump.isOpen, "Esc closes the map")
        tool.jump.open(); tool.jump.rightClick()
        check(!tool.jump.isOpen, "a right-click closes the map")
        System.resetRecorded()
        tool.jump.open(); _ = tool.jump.key(124, characters: "")
        check(System.didRecord("warp 720,450") && !tool.jump.isOpen, "→ jumps to the next display's centre and closes")

        System.resetRecorded()
        System.stubPointer = CGPoint(x: 400, y: 300)
        tool.perform("pointer.gliding")
        check(tool.effects.gliding?.phase == .xFast && tool.overlay.isShowing, "the gliding cursor's first press starts a sweeping line")
        tool.glideTick(0.4)
        tool.perform("pointer.gliding"); tool.glideTick(0.2)
        tool.perform("pointer.gliding"); tool.glideTick(0.2)
        tool.perform("pointer.gliding"); tool.glideTick(0.2)
        tool.perform("pointer.gliding")
        check(System.didRecord("click 110,60") && tool.effects.gliding == nil, "the fifth press clicks where the lines cross")
        tool.perform("pointer.gliding")
        check(tool.effects.gliding?.x == 0 && tool.effects.gliding?.y == 450, "it starts at the left edge, mid-height")
        ev(.down, CGPoint(x: 300, y: 300)); ev(.up, CGPoint(x: 300, y: 300))
        check(tool.effects.gliding != nil, "a click doesn't cancel it")
        tool.setCrosshairs(true)
        ev(.key, keyCode: 53)
        check(tool.effects.gliding == nil && !tool.crosshairsOn, "Esc cancels the gliding cursor and turns crosshairs off")
        tool.perform("pointer.gliding")
        tool.perform("pointer.crosshairs")
        check(tool.effects.gliding == nil && tool.crosshairsOn, "the crosshairs shortcut stops gliding and leaves the crosshairs on")
        for _ in 0..<5 { tool.perform("pointer.gliding") }
        check(tool.effects.gliding == nil && !tool.crosshairsOn, "after the click no lines are left (crosshairs off)")

        // Links, status, and switching off.
        model.settings.allowURLActions = true
        c.handleURL(URL(string: "\(AppInfo.scheme)://run/pointer/highlighter?arg00=on")!)
        check(tool.highlighterOn, "a link turns the highlighter on")
        check((try? tool.run("status", arguments: []))?.contains("highlighter: on") == true, "run pointer status")
        check(tool.settingEntries.count == 7, "settings search entries")
        _ = model.setEnabled("pointer", false)
        check(!tool.active && !tool.highlighterOn && !tool.overlay.isShowing, "switching it off removes every overlay")
        model.settings.enabled["pointer/wrap"] = nil
        model.settings.enabled["pointer/jump"] = nil
        model.settings.enabled["pointer/gliding"] = nil
        model.settings.enabled["pointer"] = nil
        tool.resetSettings()
        check(tool.settings == PointerSettings(), "Restore defaults")
        System.stubPointer = CGPoint(x: 400, y: 300)
        tool.clock = { ProcessInfo.processInfo.systemUptime }
    }
}
