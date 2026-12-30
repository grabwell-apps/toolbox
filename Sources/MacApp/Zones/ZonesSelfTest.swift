import AppKit
import ToolboxCore

/// Window Zones checks for `--selftest`. Only fake windows move (System.setFrame records every move), displays are
/// stand-ins, and no overlay, palette, copy or editor panel is put on screen.
extension SelfTest {
    static func zonesChecks(_ model: AppModel, _ c: AppController, _ tool: ZonesTool, _ sc: Scratch) {
        System.stubPermissions[.accessibility] = .granted
        System.stubPermissions[.screenRecording] = .granted
        for p in ["drag", "keys", "edges", "palette", "grab", "pin"] { model.settings.enabled["zones/\(p)"] = true }
        model.settings.paused = false
        _ = model.setEnabled("zones", false)
        System.resetRecorded()
        check(model.setEnabled("zones", true) == nil && tool.active, "Window Zones switches on")
        check(System.didRecord("event tap"), "zones: the mouse watch starts with the tool (recorded only)")
        check(FileManager.default.fileExists(atPath: tool.libraryURL.path), "zones: the layouts file is written in the data folder")
        guard let d = tool.displays.first else { return check(false, "zones: displays are read") }
        let rects = tool.zoneRects(d)
        check(tool.layout(for: d).template == .priorityGrid && rects.count == 3, "zones: a landscape display starts with Priority Grid")
        check(rects.allSatisfy { d.visibleFrame.contains($0) }, "zones: zones stay inside the usable area")

        let w = FakeWindow(key: "w1", title: "Document", frame: CGRect(x: 100, y: 100, width: 500, height: 400))
        System.stubWindows = [w]
        System.stubFocused = w
        System.stubUnderPointer = w
        let mid = { (r: CGRect) in CGPoint(x: r.midX, y: r.midY) }

        // Drag into a zone (zones show only while ⇧ is held).
        tool.drag.simulate(press: CGPoint(x: 200, y: 110), window: w)
        tool.drag.simulateMove(to: mid(rects[1]), flags: [])
        check(!tool.overlays.isShowing, "zones: zones stay hidden without the key")
        tool.drag.simulateMove(to: mid(rects[1]), flags: .maskShift)
        check(tool.overlays.isShowing && tool.overlays.lastHighlight == [1], "zones: holding ⇧ shows zones and highlights the one under the pointer")
        System.resetRecorded()
        tool.drag.simulateDrop()
        check(w.frame == rects[1] && System.didRecord("move Document"), "zones: dropping puts the window in the zone (recorded move)")
        check(tool.zoned["w1"]?.indices == [1] && tool.library.lastZones["test.app"]?.indices == [1], "zones: the zone is remembered for the app")
        check(!tool.overlays.isShowing, "zones: zones hide after the drop")

        // Span zones with ⌘.
        tool.drag.simulate(press: mid(rects[1]), window: w)
        tool.drag.simulateMove(to: mid(rects[0]), flags: [.maskShift, .maskCommand])
        tool.drag.simulateMove(to: mid(rects[2]), flags: [.maskShift, .maskCommand])
        tool.drag.simulateDrop()
        check(w.frame == rects[0].union(rects[2]) && tool.zoned["w1"]?.indices == [0, 1, 2], "zones: ⇧⌘ spans several zones")

        // Dragged out with "restore size" on: the earlier size comes back.
        tool.update { $0.restoreSize = .fromZones }
        tool.drag.simulate(press: mid(rects[1]), window: w)
        tool.drag.simulateMove(to: CGPoint(x: 700, y: 400), flags: [])
        tool.drag.simulateDrop()
        check(w.frame?.size == CGSize(width: 500, height: 400), "zones: a window dragged out of its zone gets its earlier size back")
        tool.update { $0.restoreSize = .off }

        // Keyboard moves.
        tool.update { $0.keyboardMoves = true }
        check(tool.commands.contains { $0.id == "zones.move.right" } && !tool.commands.contains { $0.id == "zones.move.up" },
              "zones: arrow shortcuts appear when keyboard moves are on (left/right in zone-number mode)")
        check(tool.commands.allSatisfy { $0.defaultShortcut.map { $0.modifiers & ZonesTool.hyper == ZonesTool.hyper } ?? true },
              "zones: every zone shortcut uses ⌃⌥⌘")
        tool.perform("zones.move.right")
        let first = tool.zoned["w1"]?.indices
        tool.perform("zones.move.right")
        check(first != nil && tool.zoned["w1"]?.indices != first && w.frame == rects[tool.zoned["w1"]?.indices.first ?? 0],
              "zones: ⌃⌥⌘→ moves the front window to the next zone")
        tool.update { $0.keyboardMode = .relative }
        check(tool.commands.contains { $0.id == "zones.grow.left" }, "zones: relative mode adds grow shortcuts")
        tool.update { $0.keyboardMode = .zoneIndex }

        // Excluded apps are never moved.
        tool.update { $0.excludedApps = [AppRef(bundleID: "test.app", name: "Test App")] }
        System.resetRecorded()
        tool.perform("zones.move.right")
        check(!System.didRecord("move") && tool.refusal(w) != nil, "zones: excluded apps are left alone")
        tool.update { $0.excludedApps = [] }

        // Stacked windows in one zone.
        let w2 = FakeWindow(key: "w2", title: "Second", frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        if let z = tool.zoned["w1"] { tool.place(w2, rects[z.indices[0]], zone: (d, z.indices)) }
        System.resetRecorded()
        tool.perform("zones.next")
        check(System.didRecord("raise Second"), "zones: ⌃⌥⌘] brings the next window in the same zone forward")

        // Layout shortcut keys.
        var made: ZoneLayout?
        tool.changeLibrary { made = $0.create(name: "Test layout", type: .grid); try? $0.setQuickKey(1, for: made!.id) }
        check(tool.commands.contains { $0.id == "zones.layout.1" }, "zones: a layout with a key gets a ⌃⌥⌘ number shortcut")
        tool.perform("zones.layout.1")
        check(tool.library.layoutID(for: d) == made?.id && tool.overlays.lastLabel == "Test layout", "zones: the number key applies the layout and shows its name")

        // Edge snap: the left edge gives the left half.
        tool.drag.simulate(press: CGPoint(x: 200, y: 110), window: w)
        tool.drag.simulateMove(to: CGPoint(x: 0, y: 450), flags: [])
        tool.drag.simulateDrop()
        let left = Placement.leftHalf.rect(window: .zero, area: d.visibleFrame, gaps: tool.settings.gaps)
        check(w.frame == left, "zones: dropping at the left edge fills the left half")
        tool.drag.simulate(press: CGPoint(x: 200, y: 110), window: w)
        tool.drag.simulateMove(to: CGPoint(x: 700, y: 899), flags: [])
        check(tool.drag.edgeTarget == nil, "zones: the bottom edge does nothing by default")
        tool.drag.cancel()

        // Grab and move.
        w.frame = CGRect(x: 200, y: 200, width: 600, height: 400)
        tool.grab.simulate(w, from: CGPoint(x: 400, y: 400), to: CGPoint(x: 450, y: 420))
        check(w.frame?.origin == CGPoint(x: 250, y: 220) && w.frame?.size == CGSize(width: 600, height: 400), "zones: ⌃⌘-drag moves the window from anywhere inside")
        tool.grab.simulate(w, from: CGPoint(x: 840, y: 610), to: CGPoint(x: 900, y: 650), right: true)
        check(w.frame?.size == CGSize(width: 660, height: 440), "zones: ⌃⌘-right-drag resizes from the nearest corner")
        tool.grab.simulate(w, from: CGPoint(x: 900, y: 650), to: CGPoint(x: 100, y: 100), right: true)
        check((w.frame?.width ?? 0) >= GrabMath.minSize.width && (w.frame?.height ?? 0) >= GrabMath.minSize.height, "zones: a grab resize stops at the smallest size")
        System.resetRecorded()
        tool.grab.simulate(w, from: CGPoint(x: 300, y: 300), to: CGPoint(x: 301, y: 301))
        check(System.didRecord("replay click"), "zones: a modifier-click that doesn't move reaches the app as a click")
        check(!tool.grab.isBusy, "zones: grab ends with the mouse button")

        // One hold of the modifier, fed as events (made here, never posted).
        let mod = CGEventFlags(rawValue: tool.settings.grab.modifier.eventFlags)
        func mouse(_ type: CGEventType, _ p: CGPoint, _ f: CGEventFlags, right: Bool = false) -> Bool {
            guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: right ? .right : .left) else { return true }
            e.flags = f
            return tool.grab.handle(type, e)
        }
        func modifier(_ down: Bool) {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: 59, keyDown: down) else { return }
            e.type = .flagsChanged
            e.flags = down ? mod : []
            _ = tool.grab.handle(.flagsChanged, e)
        }
        func key() {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true) else { return }
            e.flags = mod
            _ = tool.grab.handle(.keyDown, e)
        }
        w.frame = CGRect(x: 200, y: 200, width: 600, height: 400)
        System.stubUnderPointer = w
        tool.revert.setOriginal(w.key, nil)
        modifier(false); modifier(true)
        _ = mouse(.leftMouseDown, CGPoint(x: 400, y: 400), mod)
        _ = mouse(.leftMouseDragged, CGPoint(x: 450, y: 420), mod)
        _ = mouse(.leftMouseUp, CGPoint(x: 450, y: 420), mod)
        check(w.frame?.origin == CGPoint(x: 250, y: 220), "zones: a grab from events moves the window")
        check(tool.revert.original(w.key) == CGRect(x: 200, y: 200, width: 600, height: 400), "zones: Revert remembers where it was before the grab")
        System.resetRecorded()
        _ = mouse(.leftMouseDown, CGPoint(x: 450, y: 420), mod)
        _ = mouse(.leftMouseUp, CGPoint(x: 450, y: 420), mod)
        check(!System.didRecord("replay click") && w.frame?.origin == CGPoint(x: 250, y: 220), "zones: a later press in the same hold that doesn't move does nothing")
        _ = mouse(.leftMouseDown, CGPoint(x: 450, y: 420), mod)
        _ = mouse(.leftMouseDragged, CGPoint(x: 452, y: 421), mod)
        _ = mouse(.leftMouseUp, CGPoint(x: 452, y: 421), mod)
        check(w.frame?.origin == CGPoint(x: 252, y: 221), "zones: later presses in the same hold grab at once (no drag distance)")
        modifier(false); modifier(true)
        key()
        check(mouse(.leftMouseDown, CGPoint(x: 400, y: 400), mod), "zones: another key first hands the modifier to that shortcut (the click passes)")
        _ = mouse(.leftMouseUp, CGPoint(x: 400, y: 400), mod)
        modifier(false); modifier(true)
        System.resetRecorded()
        check(!mouse(.leftMouseDown, CGPoint(x: 400, y: 400), mod), "zones: a fresh hold grabs again")
        modifier(false)
        check(System.didRecord("replay click") && !tool.grab.isBusy, "zones: letting the modifier go before moving delivers the click")
        check(!mouse(.leftMouseUp, CGPoint(x: 400, y: 400), []), "zones: and its release is held back")
        modifier(true)
        tool.update { $0.grab.excludedText = "Test App" }
        check(mouse(.leftMouseDown, CGPoint(x: 400, y: 400), mod), "zones: a typed excluded app isn't grabbed")
        _ = mouse(.leftMouseUp, CGPoint(x: 400, y: 400), mod)
        tool.update { $0.grab.excludedText = "" }
        check(!mouse(.leftMouseDown, CGPoint(x: 400, y: 400), mod), "zones: an excluded app doesn't end the hold")
        _ = mouse(.leftMouseUp, CGPoint(x: 400, y: 400), mod)
        if let other = NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier != getpid() && $0.processIdentifier > 0 }),
           let e = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: 400, y: 400), mouseButton: .left) {
            modifier(false); modifier(true)
            e.flags = mod
            e.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(other.processIdentifier))
            check(tool.grab.handle(.leftMouseDown, e) && !tool.grab.isBusy, "zones: a click posted by another app is never grabbed")
            _ = mouse(.leftMouseUp, CGPoint(x: 400, y: 400), mod)
        }
        modifier(false)

        // Palette on the green button.
        tool.palette.show(for: w, button: nil)
        check(tool.palette.isShowing, "zones: the palette opens for the window (recorded only)")
        tool.palette.use(PaletteItem(id: "placement.fill"), option: false)
        check(w.frame == Placement.fill.rect(window: .zero, area: d.visibleFrame, gaps: tool.settings.gaps) && !tool.palette.isShowing, "zones: Fill in the palette fills the screen")
        tool.palette.show(for: w, button: nil)
        tool.palette.use(PaletteItem(id: "grid"), option: false)
        check(tool.palette.lastShown == "grid", "zones: the palette's grid opens the grid chooser")
        tool.palette.show(for: w, button: nil)
        tool.palette.use(PaletteItem(id: "placement.leftHalf"), option: true)
        check(w.frame == Placement.leftHalf.withOption.rect(window: .zero, area: d.visibleFrame, gaps: tool.settings.gaps), "zones: ⌥ turns halves into quarters")

        // Custom actions.
        if let thirds = tool.customAction("starter.thirds"), let firstThird = thirds.children.first {
            tool.run(firstThird, on: w)
            check(abs((w.frame?.width ?? 0) - d.visibleFrame.width / 3) < 2, "zones: a starter custom action puts the window in a third")
        } else { check(false, "zones: starter custom actions exist") }
        let original = tool.revert.original("w1")
        tool.run(CustomAction(id: "r", name: "Revert", kind: .revert), on: w)
        check(original != nil && w.frame == original && tool.revert.original("w1") == nil, "zones: Revert puts the window back where it was before this tool moved it")

        // Pinned copy on top.
        System.resetRecorded()
        tool.perform("zones.pin")
        check(tool.pins.pinned.count == 1 && System.didRecord("pin Document") && System.didRecord("sound Pop"), "zones: ⌃⌥⌘T pins a copy of the front window (no panel in the self-test)")
        check(tool.pins.claimsOpacityKeys && c.hotKeys.keys["zones.pin.less"] != nil, "zones: the see-through keys are claimed while the front window is pinned")
        tool.perform("zones.pin.less")
        check(tool.pins.pinned.first?.opacity == 90, "zones: ⌃⌥⌘- makes the copy more see-through")
        let saved = tool.pins.savedPins
        check(saved.count == 1, "zones: pins are remembered for the next start")
        tool.perform("zones.pin")
        check(tool.pins.pinned.isEmpty && System.didRecord("unpin Document"), "zones: the same shortcut unpins")
        check(!tool.pins.claimsOpacityKeys && c.hotKeys.keys["zones.pin.less"] == nil, "zones: with nothing pinned ⌃⌥⌘+ and ⌃⌥⌘- are free for other apps")
        tool.update { $0.pin.excludedApps = [AppRef(bundleID: "test.app", name: "Test App")] }
        tool.perform("zones.pin")
        check(tool.pins.pinned.isEmpty && tool.status.contains("excluded"), "zones: excluded apps can't be pinned, and the page says why")
        tool.update { $0.pin.excludedApps = [] }

        // Layout editor and the zone editor.
        System.resetRecorded()
        tool.perform("zones.editor")
        check(tool.editor.isOpen && System.didRecord("window zones-editor"), "zones: ⌃⌥⌘` opens the layout editor")
        let count = tool.library.custom.count
        tool.editor.create(name: "Drawn", type: .grid)
        check(tool.library.custom.count == count + 1 && System.didRecord("window zone-editor"), "zones: New Layout makes a layout and opens the zone editor")
        if let session = tool.editor.zoneEditor {
            session.view.frame = CGRect(origin: .zero, size: tool.area(for: d).size)
            session.view.simulateClick(CGPoint(x: 100, y: 300))
            session.view.simulateClick(CGPoint(x: 100, y: 100), shift: true)
            let n = session.view.layout.zones.count
            session.save()
            let drawn = tool.library.custom.first { $0.name == "Drawn" }
            check(n == 5 && drawn?.zones.count == 5 && tool.library.layoutID(for: d) == drawn?.id, "zones: clicks split zones; Save keeps them and applies the new layout")
        } else { check(false, "zones: the zone editor opens") }
        if let drawn = tool.library.custom.first(where: { $0.name == "Drawn" }) {
            tool.editor.duplicate(drawn.id)
            check(tool.library.custom.contains { $0.name == "Drawn (1)" || $0.name.hasPrefix("Drawn (") }, "zones: Duplicate makes a numbered copy")
            System.stubAnswers["zones-delete"] = 1
            tool.editor.delete(drawn.id)
            check(tool.library.layout(drawn.id) != nil, "zones: Cancel keeps the layout")
            System.stubAnswers["zones-delete"] = 0
            tool.editor.delete(drawn.id)
            check(tool.library.layout(drawn.id) == nil && tool.library.layoutID(for: d) == TemplateKind.blank.layoutID, "zones: Delete asks first; the display switches to No layout")
        }
        tool.perform("zones.editor")
        check(!tool.editor.isOpen, "zones: the same shortcut closes the editor")

        // Command line (through the app and on its own).
        tool.changeLibrary { $0.apply(TemplateKind.columns.layoutID, to: d.key) }
        check((try? tool.run("layouts", arguments: []))?.contains("Columns") == true, "zones cli: layouts")
        check((try? tool.run("apply", arguments: ["Rows"])) != nil && tool.library.layoutID(for: d) == TemplateKind.rows.layoutID, "zones cli: apply")
        check((try? tool.run("apply", arguments: ["Nothing like this"])) == nil, "zones cli: an unknown layout fails with a reason")
        check((try? tool.run("apply", arguments: ["Rows", "--display", "3"])) == nil, "zones cli: an unknown display fails with a reason")
        let cli = scratch("zonescli")
        if let inv = try? CLIParser.parse(["run", "zones", "layouts", "--domain", cli.suite]) {
            let r = CLIRunner.run(inv)
            check(r.code == 0 && r.output.contains("Priority Grid"), "zones cli: layouts are read without the app")
        }
        if let inv = try? CLIParser.parse(["run", "zones", "set-key", "2", "Grid", "--domain", cli.suite]) {
            let r = CLIRunner.run(inv)
            check(r.code == 1 && r.output.contains("template"), "zones cli: only custom layouts take a shortcut key")
        }
        try? FileManager.default.removeItem(at: ZonesLocalCLI.dataFolder(domain: cli.suite))
        cli.cleanUp()

        // The layouts file changed outside the app.
        var outside = tool.library
        outside.apply(TemplateKind.grid.layoutID, to: d.key)
        try? outside.encoded().write(to: tool.libraryURL, options: .atomic)
        tool.reloadFromDisk()
        check(tool.library.layoutID(for: d) == TemplateKind.grid.layoutID, "zones: changes to the layouts file apply at once")

        // Display change: zoned windows keep their zones on the new shape.
        tool.changeLibrary { $0.apply(TemplateKind.columns.layoutID, to: d.key) }
        let zr = tool.zoneRects(d)
        tool.place(w, zr[0], zone: (d, [0]))
        let oldDisplays = System.stubDisplays
        System.stubDisplays = [DisplayInfo(key: "test-main", number: 1, name: "Test Display", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                           visibleFrame: CGRect(x: 0, y: 25, width: 1920, height: 1055), scale: 2)]
        tool.refreshDisplays()
        tool.refit()
        check(w.frame == tool.zoneRects(tool.displays[0])[0], "zones: after a display change, zoned windows are put back in their zones")
        System.stubDisplays = oldDisplays
        tool.refreshDisplays()

        // New windows open in their app's last zone.
        tool.update { $0.openInLastZone = true }
        let w3 = FakeWindow(key: "w3", title: "New", frame: CGRect(x: 10, y: 10, width: 200, height: 200))
        tool.windowAppeared(w3)
        check(w3.frame == tool.zoneRects(d)[0], "zones: a new window opens in its app's last zone")
        tool.update { $0.openInLastZone = false }

        // Settings search, reset and switching off.
        check(SettingsIndex.entries(model: model).contains { $0.id == "zones.pin" }, "zones: settings are in the search")
        tool.perform("zones.pin")
        _ = model.setEnabled("zones", false)
        check(!tool.active && tool.pins.pinned.isEmpty && !tool.overlays.isShowing, "zones: switching off stops everything and removes copies")
        let remembered = tool.pins.savedPins
        check(remembered.count == 1, "zones: copies come back when the tool is switched on again")
        model.store.save(PinController.State(), key: PinController.stateKey)
        System.stubWindows = []; System.stubFocused = nil; System.stubUnderPointer = nil
    }
}
