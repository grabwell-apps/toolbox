import AppKit
import ToolboxCore

/// Round B checks for drawing: favourites and the gradient pen, ⌘ selection with delete, copy and paste, the ⇧⌘C /
/// ⇧⌘S crop area and the shutter sound, and the ⌃ tap auto-erase toggle. Private pasteboard and scratch files only.
extension SelfTest {
    static func drawRoundBChecks(_ tool: PresenterTool, _ sc: Scratch) {
        let s = tool.draw
        let oldClock = tool.clock
        var t = oldClock()
        tool.clock = { t }
        defer { tool.clock = oldClock }
        func press(_ k: UInt16, _ ch: String, _ mods: KeyMods = []) { s.key(KeyPress(keyCode: k, characters: ch, plain: ch.lowercased(), mods: mods)) }
        func stroke(_ a: CGPoint, _ b: CGPoint, _ mods: KeyMods = []) {
            s.mouseDown(a, mods: mods, tab: false, secondary: false); s.mouseDragged(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), shift: false); s.mouseDragged(b, shift: false); s.mouseUp(b)
        }
        System.resetRecorded()
        tool.perform("presenter.draw")
        guard s.mode == .drawing, let c = s.canvas else { return check(false, "draw B: drawing starts") }
        c.board.eraseAll()

        // Favourites 1–5 and the gradient pen.
        tool.update { $0.draw.favourites = ["#123456", "#ABCDEF", "#FF0000", "#00FF00", "#0000FF"] }
        press(19, "2")
        stroke(CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 120))
        check(c.board.items.last?.color == "#ABCDEF" && c.board.items.last?.gradientTo == nil, "drawing: key 2 picks the second favourite colour")
        press(22, "6")
        stroke(CGPoint(x: 100, y: 200), CGPoint(x: 300, y: 220))
        let g = c.board.items.last
        check(g?.gradientTo != nil && g?.gradientTo != g?.color && s.lastMessage == L("Gradient pen"), "drawing: key 6 draws with a random gradient pen")
        press(15, "r")
        check(c.customColor == nil && c.gradientTo == nil && c.color == .red, "drawing: a colour letter goes back to the named pen")

        // ⌘ selection: drag a box, delete as one undo step, ⌘ click toggles.
        stroke(CGPoint(x: 600, y: 600), CGPoint(x: 700, y: 650))
        let before = c.board.items.count
        stroke(CGPoint(x: 80, y: 80), CGPoint(x: 320, y: 240), [.command])
        check(c.selection.count == 2 && c.board.items.count == before && c.marquee == nil, "drawing: ⌘ drag selects the drawings it touches (and draws nothing)")
        s.mouseDown(CGPoint(x: 650, y: 625), mods: [.command], tab: false, secondary: false); s.mouseUp(CGPoint(x: 650, y: 625))
        check(c.selection.count == 3, "drawing: ⌘ click adds a drawing to the selection")

        // Copy the selection, paste it back (offset), delete it.
        System.pasteboard.clearContents()
        press(8, "c", [.command])
        check(System.didRecord("copy drawings 3") && System.pasteboard.data(forType: NSPasteboard.PasteboardType(AnnotationClipboard.type)) != nil
              && System.pasteboard.data(forType: .png) != nil, "drawing: ⌘C with a selection copies the drawings and a picture of them")
        press(9, "v", [.command])
        check(c.board.items.count == before + 3 && c.selection.count == 3 && c.board.items.last?.points.first?.x == 620, "drawing: ⌘V pastes the drawings, selected and moved a little")
        press(51, "")
        check(c.board.items.count == before && c.selection.isEmpty, "drawing: ⌫ deletes only the selection")
        press(6, "z", [.command])
        check(c.board.items.count == before + 3, "drawing: deleting the selection is one undo step")
        c.selection = [c.board.items[0].id]
        press(53, "")
        check(c.selection.isEmpty && s.mode == .drawing, "drawing: ⎋ clears the selection before leaving")

        // ⇧⌘C: drag an area, then only that part is copied, with the shutter sound.
        System.resetRecorded()
        System.pasteboard.clearContents()
        press(8, "C", [.command, .shift])
        stroke(CGPoint(x: 50, y: 60), CGPoint(x: 250, y: 160))
        let png = System.pasteboard.data(forType: .png).flatMap(NSBitmapImageRep.init(data:))
        let scale = Double(max(1, s.display?.scale ?? 1))
        check(png.map { abs(Double($0.pixelsWide) - 200 * scale) <= 2 && abs(Double($0.pixelsHigh) - 100 * scale) <= 2 } == true && System.didRecord("sound shutter"),
              "drawing: ⇧⌘C copies just the dragged area, with the shutter sound")
        check(c.board.items.count == before + 3, "drawing: dragging the area draws nothing")
        let out = sc.root.appendingPathComponent("Saved/area.png")
        System.stubSaveURL = out
        press(1, "S", [.command, .shift])
        stroke(CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 60))
        check((try? Data(contentsOf: out)).flatMap(NSBitmapImageRep.init(data:)).map { abs(Double($0.pixelsWide) - 100 * scale) <= 2 } == true, "drawing: ⇧⌘S saves just the dragged area")
        tool.update { $0.zoom.shutterSound = false }
        System.resetRecorded()
        press(8, "c", [.command])
        check(!System.didRecord("sound shutter"), "drawing: the shutter sound can be turned off")
        tool.update { $0.zoom.shutterSound = true }

        // ⌃ tapped alone turns auto-erase on (as set, or after a few seconds) and off again; ⌃ drag doesn't.
        s.controlChanged(true); t += 0.1; s.controlChanged(false)
        check(s.sessionAutoErase == .afterSeconds && s.lastMessage.contains(L("Auto-erase on").components(separatedBy: ":")[0]), "drawing: a ⌃ tap turns auto-erase on")
        stroke(CGPoint(x: 400, y: 400), CGPoint(x: 450, y: 450))
        let n = c.board.items.count
        t += Double(tool.settings.draw.autoEraseSeconds) + 0.5
        s.tick()
        check(c.board.items.count < n, "drawing: …and drawings then go by themselves")
        s.controlChanged(true); t += 0.1; s.controlChanged(false)
        check(s.sessionAutoErase == .never, "drawing: another ⌃ tap turns it off")
        s.controlChanged(true)
        stroke(CGPoint(x: 400, y: 400), CGPoint(x: 450, y: 450), [.control])
        t += 0.1; s.controlChanged(false)
        check(s.sessionAutoErase == .never && c.board.items.last?.shape == .rectangle, "drawing: ⌃ held for a rectangle doesn't toggle auto-erase")
        press(53, ""); press(53, "")
        check(s.mode == .idle && s.sessionAutoErase == nil, "drawing: the toggle lasts for this session only")
        tool.update { $0.draw.favourites = PenFavourites.defaults }
        check(DrawKeys.list.contains { $0.keys.contains("⌘") && $0.what.contains("Select") } && DrawKeys.list.contains { $0.keys == "1 – 5 / 6" }, "drawing: the key list shows selection, favourites and the gradient pen")
    }
}
