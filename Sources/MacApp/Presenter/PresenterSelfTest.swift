import AppKit
import ToolboxCore

/// The presenter checks' clock (moved by hand).
private var presenterClock: TimeInterval = 5000

extension SelfTest {
    /// Presenter Tools off screen: keys and clicks are fed by hand, the key listener, screen pictures, sounds, the
    /// screen saver and every overlay are only recorded by `System`, the clock is moved by hand.
    static func presenterChecks(_ model: AppModel, _ c: AppController, _ tool: PresenterTool, _ sc: Scratch) {
        System.resetRecorded()
        presenterClock = 5000
        tool.clock = { presenterClock }
        let savedPermissions = System.stubPermissions
        System.stubPermissions[.inputMonitoring] = .granted
        System.stubPermissions[.screenRecording] = .granted
        System.stubPointer = CGPoint(x: 400, y: 300)
        System.stubModifiers = []
        System.stubSecureInput = false
        System.stubKeyWatchAllowed = true
        defer {
            System.stubPermissions = savedPermissions
            System.stubModifiers = []
            System.stubSecureInput = false
            System.stubKeyWatchAllowed = true
            System.stubSaveURL = nil
        }
        let d = ToolCatalog.tool("presenter")!
        check(d.isBuilt && !d.defaultEnabled && d.parts.map(\.id) == ["keys", "draw", "zoom", "breaktimer"],
              "Presenter Tools is built, off until chosen, with four parts")
        check(!d.permissions.contains(.accessibility), "it doesn't ask for Accessibility (nothing in it needs it)")
        check(!tool.active, "nothing runs while it is off")
        check(model.setEnabled("presenter", true) == nil && tool.active, "switching it on starts it")
        check(!System.didRecord("key watch") && !tool.casting && !PresenterSettings().keys.startAtLaunch,
              "keystrokes don't start by themselves: “start at launch” is off by default")
        check(["keys", "draw", "zoom", "break"].allSatisfy { c.hotKeys.keys["presenter.\($0)"] != nil }, "its shortcuts register")
        let defaults = Dictionary(uniqueKeysWithValues: tool.commands.compactMap { cmd in cmd.defaultShortcut.map { (cmd.id, $0.display) } })
        check(defaults["presenter.keys"] == "⌃⌥⌘K" && defaults["presenter.draw"] == "⌃⌥⇧D", "default shortcuts: ⌃⌥⌘K keystrokes, ⌃⌥⇧D draw")
        check(ShortcutConflicts.find(model.allCommands, settings: model.settings, reserved: ReservedShortcuts.builtIn).filter { $0.commands.contains { $0.owner == "presenter" } }.isEmpty,
              "presenter shortcuts clash with nothing else in the app or macOS")

        keystrokeChecks(model, c, tool)
        drawChecks(model, c, tool, sc)
        drawRoundBChecks(tool, sc)
        zoomChecks(model, c, tool, sc)
        breakChecks(model, c, tool)

        // Menu and command line.
        tool.perform("presenter.keys")
        let titles = tool.menuItems().map(\.title)
        check(titles.contains(L("Show Keystrokes")) && titles.contains(L("Draw on Screen")) && titles.contains(L("Zoom In"))
              && titles.contains { $0.hasPrefix(L("Break Timer")) }, "menu: keystrokes, draw, zoom, break timer")
        check(tool.menuItems().first { $0.title == L("Show Keystrokes") }?.state == .on, "the menu ticks the keystroke display while it shows")
        check((try? tool.run("keys", arguments: ["off"])) == L("Off") && !tool.casting, "command line: keys off")
        check((try? tool.run("keys", arguments: ["maybe"])) == nil, "command line: a bad switch value is refused")
        check((try? tool.run("status", arguments: []))?.contains("break: off") == true, "command line: status")
        check((try? tool.run("fly", arguments: [])) == nil, "command line: unknown actions are refused")
        model.settings.enabled["pointer"] = true
        c.syncTools()
        check(!tool.menuItems().contains { $0.title == L("Pointer Spotlight") }, "BUG 60: the spotlight is listed once, in Pointer Tools' section, not again under Presenter Tools")
        model.settings.enabled["pointer"] = false
        c.syncTools()
        model.settings.enabled["presenter/keys"] = false
        check(!tool.menuItems().contains { $0.title == L("Show Keystrokes") } && c.hotKeys.keys["presenter.keys"] == nil,
              "a part switched off leaves the menu and frees its shortcut")
        model.settings.enabled["presenter/keys"] = nil
        check(!System.didRecord("open pane"), "System Settings was never opened by itself")
        check(model.setEnabled("presenter", false) == nil && !tool.active, "switching it off stops it")
        tool.clock = { ProcessInfo.processInfo.systemUptime }
    }

    static func key(_ tool: PresenterTool, _ code: UInt16, _ ch: String, _ mods: KeyMods = [], kind: KeyInput.Kind = .down, plain: String? = nil, repeats: Bool = false) {
        tool.handleKey(KeyInput(kind: kind, press: KeyPress(keyCode: code, characters: ch, plain: plain ?? ch.lowercased(), mods: mods, isRepeat: repeats)))
    }

    // MARK: Keystroke display

    static func keystrokeChecks(_ model: AppModel, _ c: AppController, _ tool: PresenterTool) {
        System.resetRecorded()
        c.hotKeys.keys["presenter.keys"]?.fire()
        check(tool.casting && System.didRecord("key watch") && WatchStatus.shared.states["presenter"]?.phase == .running,
              "the shortcut starts the keystroke display; its listener shows on the Permissions card")
        func texts() -> [String] { tool.keyFrame.bubbles.map(\.text) }
        key(tool, 0, "a")
        check(tool.keyFrame.isEmpty, "shortcuts only (default): plain typing isn't shown")
        key(tool, 8, "c", [.command])
        check(texts() == ["⌘C"] && System.didRecord("overlay keys"), "a ⌘ shortcut shows in a bubble (overlay recorded, not shown)")
        key(tool, 8, "ç", [.option], plain: "c")
        check(texts() == ["⌘C"], "⌥ alone doesn't make a shortcut")
        key(tool, 8, "c", [.control])
        check(texts() == ["⌘C", "⌃C"], "⌃ does")
        key(tool, 40, "k", [.control, .option, .command])
        check(texts().count == 2, "the display's own shortcut never shows")

        tool.update { $0.keys.filter = .all }
        presenterClock += 3
        tool.redrawKeys()
        key(tool, 4, "h"); presenterClock += 0.2; key(tool, 34, "i")
        check(texts().last == "hi", "keys typed within the line-break delay join one bubble")
        presenterClock += 0.7; key(tool, 0, "a")
        check(texts().suffix(2) == ["hi", "a"], "a longer pause starts a new bubble")
        key(tool, 6, "z", [.command]); key(tool, 0, "a")
        check(texts().suffix(3) == ["a", "⌘Z", "a"], "a ⌘ shortcut always starts a new bubble, and so does the key after it")
        presenterClock += 2.1
        tool.redrawKeys()
        check(tool.keyFrame.bubbles.contains { $0.alpha < 1 }, "bubbles linger 2 s after their last key, then fade")
        presenterClock += 0.3
        tool.redrawKeys()
        check(tool.keyFrame.isEmpty && System.didRecord("overlay hide keys"), "faded bubbles go and the overlay hides")
        tool.update { $0.keys.lingerMs = 0 }
        key(tool, 0, "a"); presenterClock += 1.5; tool.redrawKeys()
        check(!tool.keyFrame.isEmpty, "a linger of 0 counts as 2 s")
        presenterClock += 0.8; tool.redrawKeys()
        check(tool.keyFrame.isEmpty, "…and then it fades")
        tool.update { $0.keys.lingerMs = 2000 }

        // Glyphs and the typed character.
        key(tool, 36, "\r"); key(tool, 48, "", [.shift]); key(tool, 123, "", [.command])
        check(texts().last == "↩⇤⌘←" || texts().suffix(2) == ["↩⇤", "⌘←"], "Return, ⇧Tab and arrows show as glyphs")
        presenterClock += 3; tool.redrawKeys()
        key(tool, 18, "!", [.shift], plain: "1")
        check(texts().last == "⇧1", "without “apply modifiers”, ⇧1 shows its symbols")
        tool.update { $0.keys.applyModifiers = true }
        presenterClock += 3; tool.redrawKeys()
        key(tool, 18, "!", [.shift], plain: "1")
        check(texts().last == "!", "with it, ⇧1 shows “!”")
        tool.update { $0.keys.applyModifiers = false }

        // Passwords: never shown.
        presenterClock += 3; tool.redrawKeys()
        System.stubSecureInput = true
        key(tool, 35, "p")
        check(!texts().contains("p") && texts().contains(L("Password field: keys hidden")), "keys typed into password fields are never shown; a note says so")
        System.stubSecureInput = false

        // Single line and keys held now.
        presenterClock += 3; tool.redrawKeys()
        tool.update { $0.keys.style = .singleLine }
        key(tool, 4, "h"); key(tool, 34, "i"); key(tool, 1, "s", [.command])
        check(texts() == ["hi ⌘S"], "single line: every key on one line")
        tool.update { $0.keys.singleLineAllKeys = false }
        presenterClock += 3; tool.redrawKeys()
        key(tool, 4, "h"); key(tool, 1, "s", [.command])
        check(texts() == ["⌘S"], "single line with “every key” off: only shortcuts")
        tool.update { $0.keys.style = .heldKeys }
        key(tool, 55, "", [.command], kind: .flags)
        check(texts() == ["⌘"], "keys held now: a held modifier shows")
        key(tool, 8, "c", [.command])
        key(tool, 8, "c", [.command], repeats: true)
        check(texts() == ["⌘C"], "the key shows while it is down; key repeat is ignored")
        key(tool, 8, "c", [.command], kind: .up)
        key(tool, 55, "", [], kind: .flags)
        check(tool.keyFrame.isEmpty, "everything clears on release")
        key(tool, 55, "", [.command], kind: .flags)
        tool.appSwitched()
        check(tool.keyFrame.isEmpty, "switching apps clears a held ⌘ (no stuck modifier)")
        tool.update { $0.keys.style = .bubbles; $0.keys.clicks = .both }

        // Clicks.
        presenterClock += 3; tool.redrawKeys()
        tool.handleKey(KeyInput(kind: .mouseDown, press: KeyPress(keyCode: 0, characters: "", plain: "", mods: [.command]), point: CGPoint(x: 300, y: 200)))
        check(texts().last == "⌘🖱" && tool.ring?.point == CGPoint(x: 300, y: 200) && System.didRecord("overlay ring"),
              "a click shows in a bubble with the held modifiers, and a ring at the pointer")
        tool.handleKey(KeyInput(kind: .mouseDrag, press: KeyPress(keyCode: 0, characters: "", plain: ""), point: CGPoint(x: 320, y: 210)))
        check(tool.ring?.point == CGPoint(x: 320, y: 210), "the ring follows a drag while the button is held")
        tool.handleKey(KeyInput(kind: .mouseUp, press: KeyPress(keyCode: 0, characters: "", plain: ""), point: CGPoint(x: 320, y: 210)))
        presenterClock += 0.1; tool.redrawRing()
        check(tool.ring != nil && (tool.ringShapes.first?.alpha ?? 1) < 0.9, "it fades after release")
        presenterClock += 0.3; tool.redrawRing()
        check(tool.ring == nil, "…and goes")
        tool.update { $0.keys.clicks = .off }

        // Where it sits.
        let main = System.displays()[0].frame
        key(tool, 0, "a")
        check(tool.keyOrigin == KeyOverlayPlacement.defaultPoint(main: main), "it starts at the bottom left of the main screen")
        let p = tool.keyPanel
        check(p.level == .screenSaver && p.collectionBehavior.contains(.canJoinAllSpaces) && p.collectionBehavior.contains(.fullScreenAuxiliary) && !p.canBecomeKey,
              "the overlay sits above everything, on every Space and over full-screen apps, and never takes the keyboard")
        p.view.onDragBegan?()
        presenterClock += 10; tool.redrawKeys()
        check(!tool.keyFrame.isEmpty, "fading pauses while it is being dragged")
        let dropped = NSRect(x: 200, y: 300, width: 60, height: 32)
        tool.keyPanelMoved(dropped)
        let tl = Displays.flip(dropped, mainHeight: 900)
        check(tool.settings.keys.position == SavedPoint(x: tl.minX, y: tl.maxY) && tool.keyOrigin == CGPoint(x: tl.minX, y: tl.maxY),
              "dropping it remembers the new place")
        check(tool.menuItems().contains { $0.title == L("Reset Keystroke Position") }, "the menu offers Reset Keystroke Position once it was moved")
        tool.update { $0.keys.position = SavedPoint(x: 9000, y: -4000) }
        tool.redrawKeys()
        check(tool.keyOrigin == KeyOverlayPlacement.defaultPoint(main: main), "a saved place off every screen goes back to the bottom left")
        tool.resetKeyPosition()
        check(tool.settings.keys.position == nil, "Reset Position forgets the place")

        // Stopping, and a missing permission.
        tool.perform("presenter.keys")
        check(!tool.casting && tool.keyFrame.isEmpty, "the shortcut again stops it and clears the screen")
        System.stubKeyWatchAllowed = false
        System.stubPermissions[.inputMonitoring] = .notGranted
        System.resetRecorded()
        tool.startCasting()
        check(tool.waitingForPermission && tool.status.contains(L("Input Monitoring")) && tool.keyFrame.bubbles.first?.note == true,
              "without Input Monitoring it says so on screen and on the page (KeyCastr stays silent)")
        check(WatchStatus.shared.states["presenter"]?.phase == .refused, "the Permissions card shows the listener refused")
        check(!System.didRecord("open pane") && !System.didRecord("request input monitoring"), "it never opens System Settings or asks by itself")
        check(tool.menuItems().contains { $0.title.contains(L("needs Input Monitoring")) }, "the menu says what is missing")
        System.stubKeyWatchAllowed = true
        tool.recheckPermission()
        check(tool.waitingForPermission, "the live re-check waits while it is still missing")
        System.stubPermissions[.inputMonitoring] = .granted
        tool.recheckPermission()
        check(!tool.waitingForPermission && tool.casting && WatchStatus.shared.states["presenter"]?.phase == .running,
              "once allowed, it starts by itself")
        tool.stopCasting()
        tool.update { $0.keys.startAtLaunch = true }
        _ = model.setEnabled("presenter", false); _ = model.setEnabled("presenter", true)
        check(tool.casting, "with “start at launch” on, it starts with the app")
        tool.update { $0.keys.startAtLaunch = false }
        tool.stopCasting()
    }

    // MARK: Drawing

    static func drawChecks(_ model: AppModel, _ c: AppController, _ tool: PresenterTool, _ sc: Scratch) {
        System.resetRecorded()
        let s = tool.draw
        func press(_ k: UInt16, _ ch: String, _ mods: KeyMods = []) { s.key(KeyPress(keyCode: k, characters: ch, plain: ch.lowercased(), mods: mods)) }
        func stroke(_ a: CGPoint, _ b: CGPoint, _ mods: KeyMods = [], tab: Bool = false) {
            s.mouseDown(a, mods: mods, tab: tab, secondary: false); s.mouseDragged(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), shift: false); s.mouseDragged(b, shift: false); s.mouseUp(b)
        }
        var items: [DrawItem] { s.board.items }
        tool.perform("presenter.draw")
        check(s.mode == .drawing && System.didRecord("overlay draw") && !System.didRecord("capture screen"),
              "the draw shortcut draws over the live screen (no Screen Recording needed)")
        check(s.panel?.level == .screenSaver && s.panel?.collectionBehavior.contains(.fullScreenAuxiliary) == true && s.panel?.canBecomeKey == true,
              "the drawing panel covers the display above everything and takes the keys")
        stroke(CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 140))
        check(items.count == 1 && items[0].shape == .freehand && items[0].color == PenColor.red.hex && items[0].points.count == 3, "a drag draws with the red pen")
        stroke(CGPoint(x: 100, y: 200), CGPoint(x: 300, y: 200), [.shift])
        stroke(CGPoint(x: 100, y: 300), CGPoint(x: 300, y: 380), [.control])
        stroke(CGPoint(x: 400, y: 300), CGPoint(x: 500, y: 380), tab: true)
        stroke(CGPoint(x: 600, y: 300), CGPoint(x: 700, y: 380), [.control, .shift])
        check(items.suffix(4).map(\.shape) == [.line, .rectangle, .ellipse, .arrow], "keys held at the press pick the shape: ⇧ line, ⌃ rectangle, Tab ellipse, ⌃⇧ arrow")
        s.canvas?.tool = .rectangle
        stroke(CGPoint(x: 800, y: 300), CGPoint(x: 880, y: 400), [.option])
        check(items.last?.shape == .rectangle && items.last?.filled == true, "⌥ fills a shape")
        s.mouseDown(CGPoint(x: 10, y: 10), mods: [], tab: false, secondary: false); s.mouseDragged(CGPoint(x: 90, y: 40), shift: true); s.mouseUp(CGPoint(x: 90, y: 40))
        if let r = items.last.map({ DrawGeometry.rect($0.points) }) { check(r.width == r.height, "⇧ while dragging a palette shape makes a square") }
        s.canvas?.tool = .pen
        press(5, "g")
        check(s.canvas?.color == .green && s.canvas?.highlighter == false && tool.settings.draw.color == .green, "G picks the green pen (and is remembered)")
        press(5, "G", [.shift])
        stroke(CGPoint(x: 50, y: 500), CGPoint(x: 300, y: 500))
        check(items.last?.highlighter == true && items.last?.color == PenColor.green.hex, "⇧ + a colour key gives a see-through highlighter")
        press(15, "r")
        let w0 = s.canvas?.penWidth ?? 0
        press(30, "]")
        check(s.canvas?.penWidth == w0 + 1 && s.lastMessage == Lf(L("Line width %d"), w0 + 1), "] makes the line thicker and says so")
        for _ in 0..<50 { press(30, "]") }
        check(s.canvas?.penWidth == DrawSettings.widthRange.upperBound && s.lastMessage.hasPrefix(L("Thickest line").components(separatedBy: " (")[0]), "…up to a limit, which it says")
        s.scroll(up: false, control: true)
        check(s.canvas?.penWidth == DrawSettings.widthRange.upperBound - 1, "⌃ scroll changes the width too")
        tool.update { $0.draw.width = 5 }
        s.canvas?.penWidth = 5

        // Text.
        s.pointerMoved(CGPoint(x: 500, y: 600))
        press(17, "t")
        for ch in "Hi" { press(0, String(ch)) }
        s.key(KeyPress(keyCode: 36, characters: "\r", plain: "\r"))
        for ch in "there" { press(0, String(ch)) }
        s.key(KeyPress(keyCode: 51, characters: "", plain: ""))
        s.key(KeyPress(keyCode: 126, characters: "", plain: ""))
        press(53, "")
        check(items.last?.shape == .text && items.last?.lines == ["Hi", "ther"] && items.last?.textSize == Double(DrawSettings().textSize + 2),
              "T types text: Return for a new line, Backspace, ↑ bigger, ⎋ ends it")
        press(17, "T", [.shift]); press(0, "x"); s.rightClick()
        check(items.last?.rightAligned == true && s.mode == .drawing, "⇧T types right-aligned; a right click ends typing first")
        let count = items.count

        // Undo, redo, erase all.
        press(6, "z", [.command])
        check(items.count == count - 1, "⌘Z undoes the last drawing")
        press(6, "Z", [.command, .shift])
        check(items.count == count, "⇧⌘Z redoes it")
        s.mouseDown(CGPoint(x: 5, y: 5), mods: [], tab: false, secondary: false)
        press(6, "z", [.control])
        s.mouseUp(CGPoint(x: 9, y: 9))
        check(items.count == count + 1, "⌃Z in the middle of a stroke is ignored")
        press(14, "e")
        check(items.isEmpty && s.lastMessage.contains("⌘Z"), "E erases everything")
        press(6, "z", [.command])
        check(items.count == count + 1, "…and undo brings it all back (ZoomIt can't)")
        press(13, "w", [.control])
        check(s.board.pad == .white, "⌃W puts up a white page")
        press(13, "w", [.control])
        check(s.board.pad == .none, "⌃W again goes back to the screen")
        press(40, "k", [.control]); press(6, "z", [.command])
        check(s.board.pad == .none, "a page change is one undo step")
        press(14, "e")
        for i in 0..<60 { stroke(CGPoint(x: Double(i), y: 0), CGPoint(x: Double(i), y: 10)) }
        for _ in 0..<60 { press(6, "z", [.command]) }
        check(items.count == 10 && s.board.undoCount == 0, "undo keeps the last 50 steps (ZoomIt keeps 32)")
        press(14, "e")

        // Keys list, centring, blur on the live screen.
        press(44, "/")
        check(s.canvas?.showHelp == true, "/ shows every drawing key on screen")
        press(53, "")
        check(s.canvas?.showHelp == false && s.mode == .drawing, "⎋ first closes the key list")
        press(49, " ")
        check(System.warpedTo == CGPoint(x: 720, y: 450), "Space puts the pointer in the middle of the screen")
        press(7, "x")
        check(s.lastMessage.contains(L("still screen")) && tool.blurPen == 0, "the blur pen explains it needs a still screen")

        // Letting clicks through while fn is held.
        System.stubModifiers = [.fn]
        s.tick()
        check(s.canvas?.passingThrough == true && s.panel?.ignoresMouseEvents == true, "holding fn lets clicks through to the apps underneath")
        System.stubModifiers = []
        s.tick()
        check(s.canvas?.passingThrough == false && s.panel?.ignoresMouseEvents == false, "letting go takes the mouse back")

        // Auto-erase.
        tool.update { $0.draw.autoErase = .afterSeconds; $0.draw.autoEraseSeconds = 3 }
        stroke(CGPoint(x: 1, y: 1), CGPoint(x: 50, y: 50))
        presenterClock += 2; s.tick()
        check(items.count == 1, "auto-erase waits its time")
        presenterClock += 1.2; s.tick()
        check(items.isEmpty, "then the drawing goes by itself")
        tool.update { $0.draw.autoErase = .never }

        // Esc leaves; the shortcut as a hold or a tap.
        press(53, "")
        check(s.mode == .idle && System.didRecord("overlay hide draw"), "⎋ removes the drawings and leaves")
        tool.perform("presenter.draw"); presenterClock += 0.1; c.hotKeys.keys["presenter.draw"]?.fireRelease()
        check(s.mode == .drawing, "a short tap keeps drawing on")
        stroke(CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 60))
        s.rightClick()
        check(s.mode == .lingering && s.panel?.ignoresMouseEvents == true && items.count == 1, "a right click leaves drawing; the drawings stay over the live screen and clicks pass")
        tool.perform("presenter.draw")
        check(s.mode == .drawing && items.count == 1, "the shortcut again draws on them")
        press(53, "")
        tool.perform("presenter.draw"); presenterClock += 0.8
        stroke(CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 60))
        c.hotKeys.keys["presenter.draw"]?.fireRelease()
        check(s.mode == .lingering, "after holding the key, letting go ends drawing; the drawing stays a moment")
        presenterClock += Double(tool.settings.draw.keepAfterReleaseSeconds) + 0.1
        s.tick()
        check(s.mode == .idle, "…then goes")
        tool.perform("presenter.draw"); presenterClock += 0.8; c.hotKeys.keys["presenter.draw"]?.fireRelease()
        check(s.mode == .idle, "holding and letting go with nothing drawn just ends")

        // Copy and save the screen with the drawings.
        tool.perform("presenter.draw")
        stroke(CGPoint(x: 10, y: 10), CGPoint(x: 600, y: 400))
        press(8, "c", [.command])
        check(System.didRecord("copy image") && System.pasteboard.data(forType: .png) != nil, "⌘C copies the drawings as a picture")
        let out = sc.root.appendingPathComponent("Saved/drawing.png")
        System.stubSaveURL = out
        press(1, "s", [.command])
        check(FileManager.default.fileExists(atPath: out.path) && s.lastMessage.contains("drawing.png"), "⌘S saves it where you choose")
        tool.update { $0.zoom.saveFormat = .jpeg }
        let jpg = sc.root.appendingPathComponent("Saved/drawing.jpg")
        System.stubSaveURL = jpg
        press(1, "s", [.command])
        check((try? Data(contentsOf: jpg))?.starts(with: [0xFF, 0xD8]) == true, "…as JPEG when chosen")
        tool.update { $0.zoom.saveFormat = .png }

        // Remember drawings.
        tool.update { $0.draw.rememberDrawings = true }
        press(53, "")
        check(tool.savedDrawings?.items.count == 1 && FileManager.default.fileExists(atPath: PresenterTool.drawingsURL(model.dataFolder).path),
              "with “keep drawings”, they are kept when drawing ends")
        tool.perform("presenter.draw")
        check(items.count == 1, "…and come back next time")
        press(53, "")
        check(tool.menuItems().contains { $0.title == L("Clear Drawings") }, "the menu offers Clear Drawings while some are kept")
        tool.perform("presenter.clear")
        check(tool.savedDrawings == nil && !FileManager.default.fileExists(atPath: PresenterTool.drawingsURL(model.dataFolder).path), "Clear Drawings forgets them")
        tool.update { $0.draw.rememberDrawings = false }

        // A still picture under the drawings; the blur pen.
        tool.update { $0.draw.freezeScreen = true }
        System.resetRecorded()
        tool.perform("presenter.draw")
        check(s.frozen && System.didRecord("capture screen") && s.canvas?.background != nil, "“draw on a still picture” takes a picture of the screen first")
        press(7, "x")
        stroke(CGPoint(x: 300, y: 300), CGPoint(x: 400, y: 320))
        check(items.last?.shape == .blur && items.last?.blur == 1, "X blurs what is under the stroke")
        press(7, "X", [.shift])
        check(tool.blurPen == 2, "⇧X is the strong blur")
        press(15, "r")
        check(tool.blurPen == 0, "a colour key goes back to the pen")
        press(53, "")
        System.stubPermissions[.screenRecording] = .notGranted
        tool.perform("presenter.draw")
        check(!s.frozen && s.mode == .drawing && tool.status.contains(L("Screen Recording")), "without Screen Recording it draws over the live screen and says why")
        press(53, "")
        System.stubPermissions[.screenRecording] = .granted
        tool.update { $0.draw.freezeScreen = false }
        tool.status = ""
    }

    // MARK: Zoom

    static func zoomChecks(_ model: AppModel, _ c: AppController, _ tool: PresenterTool, _ sc: Scratch) {
        System.resetRecorded()
        let s = tool.draw
        System.stubReduceMotion = false
        tool.perform("presenter.zoom")
        check(s.mode == .zoom && System.didRecord("capture screen") && s.canvas?.background != nil, "the zoom shortcut freezes the screen")
        check(s.isAnimating && s.level == 1, "it animates in (default on)")
        presenterClock += 0.1; s.tick()
        check(s.level > 1 && s.level < 2, "frames run every 10 ms while animating")
        presenterClock += 0.3; s.tick()
        check(s.level == 2 && !s.isAnimating, "it lands on the starting level, 2× by default")
        s.pointerMoved(CGPoint(x: 0, y: 0))
        check(s.canvas?.source?.origin == .zero && s.canvas?.source?.width == 720, "moving the pointer pans: top left shows the top-left quarter")
        s.pointerMoved(CGPoint(x: 1440, y: 900))
        check(s.canvas?.source?.maxX == 1440 && s.canvas?.source?.maxY == 900, "…bottom right the bottom-right one")
        s.scroll(up: true, control: false)
        presenterClock += 0.3; s.tick()
        check(abs(s.level - 2.5) < 0.001, "scrolling up zooms in")
        s.key(KeyPress(keyCode: 125, characters: "", plain: ""))
        presenterClock += 0.3; s.tick()
        check(s.level == 2, "↓ zooms out")
        System.stubReduceMotion = true
        s.key(KeyPress(keyCode: 126, characters: "", plain: ""))
        check(abs(s.level - 2.5) < 0.001 && !s.isAnimating, "with Reduce Motion, no animation")
        System.stubReduceMotion = false
        tool.perform("presenter.draw")
        check(s.mode == .zoom, "the draw shortcut does nothing while zoomed (click to draw)")
        let shown = s.canvas?.source
        s.mouseDown(CGPoint(x: 200, y: 200), mods: [], tab: false, secondary: false)
        check(s.mode == .drawing && s.zoomedDraw, "a left click starts drawing on the zoomed view")
        s.mouseDown(CGPoint(x: 200, y: 200), mods: [], tab: false, secondary: false); s.mouseDragged(CGPoint(x: 300, y: 260), shift: false); s.mouseUp(CGPoint(x: 300, y: 260))
        s.pointerMoved(CGPoint(x: 10, y: 10))
        check(s.canvas?.source == shown, "the view stays put while drawing")
        let full = s.picture(actualSize: true), asShown = s.picture(actualSize: false)
        check(full != nil && asShown != nil && full?.pixelsWide == asShown?.pixelsWide, "copy and save work zoomed or at the real size")
        s.rightClick()
        check(s.mode == .zoom && s.board.items.count == 1, "a right click goes back to looking around, keeping the view and drawings")
        s.rightClick()
        check(s.mode == .idle, "another right click leaves zoom")
        tool.perform("presenter.zoom"); presenterClock += 0.5; s.tick()
        s.escape()
        check(s.mode == .idle, "⎋ leaves zoom at once")
        tool.update { $0.zoom.smooth = false; $0.zoom.animate = false }
        _ = try? tool.run("zoom", arguments: ["3"])
        check(s.mode == .zoom && s.level == 3 && s.canvas?.smooth == false, "command line zoom 3: no animation, pixelated as set")
        check((try? tool.run("zoom", arguments: ["40"])) == nil || s.mode == .idle, "a level out of range is refused")
        if s.isActive { s.close() }
        tool.update { $0.zoom.smooth = true; $0.zoom.animate = true }
        System.stubPermissions[.screenRecording] = .notGranted
        System.resetRecorded()
        tool.status = ""
        tool.perform("presenter.zoom")
        check(s.mode == .idle && tool.status.contains(L("Screen Recording")) && System.didRecord("window settings") && !System.didRecord("open pane"),
              "without Screen Recording zoom explains why on our own page; System Settings stays closed")
        System.stubPermissions[.screenRecording] = .granted
        tool.status = ""
        c.windows.close("settings")
    }

    // MARK: Break timer

    static func breakChecks(_ model: AppModel, _ c: AppController, _ tool: PresenterTool) {
        System.resetRecorded()
        let b = tool.breakTimer
        tool.perform("presenter.break")
        check(b.isRunning && b.text == "10:00" && System.didRecord("overlay break"), "the break shortcut shows a 10-minute countdown")
        check(b.panel?.hidesOnDeactivate == true && b.panel?.level == .screenSaver, "the countdown covers the screen and hides when you switch away")
        presenterClock += 1; b.tick()
        check(b.panel?.view.text == "9:59", "it counts down every second")
        let ticks = b.tickRestarts
        b.key(126, character: nil, shift: false)
        check(b.text == "10:59" && b.tickRestarts == ticks + 1, "↑ adds a whole minute and restarts the tick")
        b.key(125, character: nil, shift: false); b.key(125, character: nil, shift: false)
        check(b.text == "8:59", "↓ takes one off")
        b.key(124, character: nil, shift: false)
        check(b.text == "9:10", "→ adds ten seconds, landing on a 10-second mark")
        b.key(123, character: nil, shift: false); b.key(123, character: nil, shift: false)
        check(b.text == "8:50", "← takes ten seconds off")
        b.key(15, character: "g", shift: false)
        check(tool.settings.breakTimer.textColor == PenColor.green.hex && b.panel?.view.settings.textColor == PenColor.green.hex, "colour keys recolour the timer")
        b.key(40, character: "k", shift: true)
        check(tool.settings.breakTimer.backgroundColor == PenColor.black.hex, "⇧ + a colour key recolours the background")
        b.wentToBackground()
        check(b.hidden && b.isRunning && tool.menuBarText == b.text, "switching away keeps it running; the time shows next to the menu bar icon")
        check(tool.menuItems().contains { $0.title.hasPrefix(L("Show Break Timer").components(separatedBy: " (")[0]) }, "the menu brings it back")
        tool.perform("presenter.break")
        check(!b.hidden && b.isRunning, "…as does the shortcut")
        check(tool.busyDescription != nil, "quitting while it runs asks first")
        tool.update { $0.breakTimer.playSound = true }
        System.resetRecorded()
        presenterClock += 530; b.tick()
        check(System.didRecord("sound Glass") && b.rang, "a sound plays at zero (Glass by default)")
        presenterClock += 5; b.tick()
        check(b.panel?.view.text == "+0:05", "after zero it counts the overrun")
        tool.update { $0.breakTimer.showElapsed = false }
        b.tick()
        check(b.panel?.view.text == "0:00", "…or stays at 0:00 when that is off")
        b.key(53, character: nil, shift: false)
        check(!b.isRunning && System.didRecord("overlay hide break") && tool.menuBarText == nil, "⎋ ends the break")
        tool.update { $0.breakTimer = BreakSettings(); $0.breakTimer.playSound = true; $0.breakTimer.soundFile = "/Missing/alarm.aiff"
            $0.breakTimer.screenSaverAtStart = true; $0.breakTimer.opacity = 60; $0.breakTimer.background = .image; $0.breakTimer.imageFile = "/Missing/bg.png" }
        System.stubSoundFileOK = false
        System.resetRecorded()
        b.start(minutes: 1)
        check(System.didRecord("screen saver"), "the screen saver can start with the break (the documented way to lock)")
        check(abs((b.panel?.alphaValue ?? 0) - 0.6) < 0.01, "opacity applies")
        check(b.panel?.view.problem == L("The chosen background picture can't be opened."), "a background picture that can't be opened is reported")
        presenterClock += 61; b.tick()
        check(b.panel?.view.problem == L("The chosen sound file can't be opened.") && System.didRecord("sound Glass"), "a sound file that can't be opened is reported (Glass plays instead)")
        b.end()
        System.stubSoundFileOK = true
        tool.update { $0.breakTimer = BreakSettings(); $0.breakTimer.background = .fadedDesktop }
        System.stubPermissions[.screenRecording] = .notGranted
        b.start()
        check(b.panel?.view.problem?.contains(L("Screen Recording")) == true, "the faded desktop without Screen Recording says so and shows a plain colour")
        b.end()
        System.stubPermissions[.screenRecording] = .granted
        tool.update { $0.breakTimer = BreakSettings() }
        check((try? tool.run("break", arguments: ["5"])) == "5:00" && b.isRunning, "command line: break 5")
        check((try? tool.run("stop", arguments: [])) != nil && !b.isRunning, "command line: stop")
        check((try? tool.run("break", arguments: ["0"])) == nil && !b.isRunning, "command line: a length out of range is refused")
    }
}
