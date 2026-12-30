import CoreGraphics
import XCTest
@testable import ToolboxCore

final class KeystrokeTests: XCTestCase {
    func k(_ code: UInt16, _ ch: String, _ mods: KeyMods = [], plain: String? = nil) -> KeyPress {
        KeyPress(keyCode: code, characters: ch, plain: plain ?? ch.lowercased(), mods: mods)
    }

    func testFilters() {
        XCTAssertTrue(KeyFormatter.passes(k(8, "c", [.command]), .shortcuts))
        XCTAssertTrue(KeyFormatter.passes(k(8, "c", [.control]), .shortcuts))
        XCTAssertFalse(KeyFormatter.passes(k(8, "ç", [.option], plain: "c"), .shortcuts), "⌥ alone isn't a shortcut")
        XCTAssertFalse(KeyFormatter.passes(k(8, "C", [.shift], plain: "c"), .shortcuts))
        XCTAssertTrue(KeyFormatter.passes(k(8, "ç", [.option], plain: "c"), .modified))
        XCTAssertFalse(KeyFormatter.passes(k(8, "c"), .modified))
        XCTAssertTrue(KeyFormatter.passes(k(8, "c"), .all))
    }

    func testText() {
        XCTAssertEqual(KeyFormatter.text(k(8, "c", [.command]), applyModifiers: false), "⌘C")
        XCTAssertEqual(KeyFormatter.text(k(6, "z", [.shift, .command]), applyModifiers: false), "⇧⌘Z")
        XCTAssertEqual(KeyFormatter.text(k(0, "a"), applyModifiers: false), "a")
        XCTAssertEqual(KeyFormatter.text(k(36, "\r"), applyModifiers: false), "↩")
        XCTAssertEqual(KeyFormatter.text(k(48, "", [.shift]), applyModifiers: false), "⇤", "⇧⇥ shows as a left tab")
        XCTAssertEqual(KeyFormatter.text(k(123, "", [.command, .option]), applyModifiers: false), "⌥⌘←")
        XCTAssertEqual(KeyFormatter.text(k(18, "!", [.shift], plain: "1"), applyModifiers: false), "⇧1")
        XCTAssertEqual(KeyFormatter.text(k(18, "!", [.shift], plain: "1"), applyModifiers: true), "!")
        XCTAssertEqual(KeyFormatter.text(k(8, "c", [.command, .shift]), applyModifiers: true), "⇧⌘C", "shortcuts keep their symbols")
        XCTAssertEqual(KeyMods([.command, .control, .shift, .option]).symbols(), "⌃⌥⇧⌘")
    }

    func testBubbleGrouping() {
        var c = KeyCaster(lineBreakDelay: 0.5, linger: 2, fade: 0.2)
        c.add("h", shortcut: false, at: 0)
        c.add("i", shortcut: false, at: 0.3)
        XCTAssertEqual(c.bubbles.map(\.text), ["hi"])
        c.add("!", shortcut: false, at: 0.9)
        XCTAssertEqual(c.bubbles.map(\.text), ["hi", "!"], "a pause longer than the delay starts a new bubble")
        c.add("⌘C", shortcut: true, at: 1.0)
        c.add("x", shortcut: false, at: 1.1)
        XCTAssertEqual(c.bubbles.map(\.text), ["hi", "!", "⌘C", "x"], "shortcuts stand alone")
        XCTAssertEqual(c.alpha(c.bubbles[0], at: 2.2), 1)
        XCTAssertEqual(c.alpha(c.bubbles[0], at: 2.4), 0.5, accuracy: 0.001)
        c.prune(at: 2.6)
        XCTAssertEqual(c.bubbles.map(\.text), ["!", "⌘C", "x"], "the stack closes up as bubbles go")
        XCTAssertTrue(c.isFading(at: 3.0))
    }

    func testLingerZeroAndPause() {
        var c = KeyCaster(lineBreakDelay: 0.5, linger: 0, fade: 0.2)
        c.add("a", shortcut: false, at: 0)
        XCTAssertEqual(c.effectiveLinger, 2)
        XCTAssertEqual(c.alpha(c.bubbles[0], at: 1.9), 1)
        c.pause(at: 1)
        XCTAssertEqual(c.alpha(c.bubbles[0], at: 50), 1, "nothing fades while dragged")
        c.prune(at: 50)
        XCTAssertEqual(c.bubbles.count, 1)
        c.resume(at: 10)
        XCTAssertEqual(c.alpha(c.bubbles[0], at: 10.5), 1)
        c.prune(at: 12)
        XCTAssertTrue(c.bubbles.isEmpty)
        for i in 0..<20 { c.add("⌘\(i)", shortcut: true, at: 20) }
        XCTAssertEqual(c.bubbles.count, KeyCaster.maxBubbles)
    }

    func testNotesNeverJoin() {
        var c = KeyCaster()
        c.note("Password field: keys hidden", at: 0)
        c.add("a", shortcut: false, at: 0.1)
        c.note("Password field: keys hidden", at: 0.2)
        XCTAssertEqual(c.bubbles.map(\.text), ["Password field: keys hidden", "a"])
        XCTAssertTrue(c.bubbles[0].isNote)
    }

    func testSingleLine() {
        var l = KeyLine()
        l.add("h", shortcut: false, at: 0, gap: 0.5)
        l.add("i", shortcut: false, at: 0.1, gap: 0.5)
        l.add("⌘S", shortcut: true, at: 0.2, gap: 0.5)
        l.add("x", shortcut: false, at: 2, gap: 0.5)
        XCTAssertEqual(l.text, "hi ⌘S x")
        for _ in 0..<60 { l.add("a", shortcut: false, at: 2.1, gap: 0.5) }
        XCTAssertEqual(l.text.count, KeyLine.maxCharacters)
        XCTAssertEqual(l.alpha(at: 4.15, linger: 2, fade: 0.1), 0.5, accuracy: 0.01)
    }

    func testHeldKeys() {
        var h = HeldKeys()
        h.modifiersChanged([.command, .shift])
        XCTAssertEqual(h.text(includeFn: true), "⇧⌘")
        h.keyDown(KeyPress(keyCode: 6, characters: "z", plain: "z", mods: [.command, .shift]), which: .all)
        h.keyDown(KeyPress(keyCode: 6, characters: "z", plain: "z", mods: [.command, .shift], isRepeat: true), which: .all)
        XCTAssertEqual(h.text(includeFn: true), "⇧⌘Z")
        h.keyUp(6)
        XCTAssertEqual(h.text(includeFn: true), "⇧⌘")
        h.keyDown(KeyPress(keyCode: 0, characters: "a", plain: "a"), which: .special)
        XCTAssertEqual(h.text(includeFn: true), "⇧⌘", "letters are left out with special keys only")
        h.keyDown(KeyPress(keyCode: 123, characters: "", plain: ""), which: .special)
        XCTAssertEqual(h.text(includeFn: true), "⇧⌘←")
        h.modifiersChanged([.fn])
        XCTAssertEqual(h.text(includeFn: false), "←")
        XCTAssertEqual(h.text(includeFn: true), "fn ←")
        h.clear()
        XCTAssertEqual(h.text(includeFn: true), "")
    }

    func testPlacement() {
        let main = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let side = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let size = CGSize(width: 120, height: 40)
        XCTAssertEqual(KeyOverlayPlacement.resolve(saved: nil, size: size, displays: [main], main: main), CGPoint(x: 10, y: 840))
        XCTAssertEqual(KeyOverlayPlacement.resolve(saved: CGPoint(x: 1600, y: 1000), size: size, displays: [main, side], main: main), CGPoint(x: 1600, y: 1000))
        XCTAssertEqual(KeyOverlayPlacement.resolve(saved: CGPoint(x: 1600, y: 1000), size: size, displays: [main], main: main), CGPoint(x: 10, y: 840),
                       "a place on a display that's gone comes back to the bottom left")
        XCTAssertFalse(KeyOverlayPlacement.isOnScreen(CGPoint(x: -500, y: 300), size: size, displays: [main]))
    }

    func testGlyphsAndModifiers() {
        XCTAssertEqual(KeyGlyphs.special(53), "⎋")
        XCTAssertEqual(KeyGlyphs.special(117), "⌦")
        XCTAssertEqual(KeyGlyphs.special(122), "F1")
        XCTAssertNil(KeyGlyphs.special(0))
        XCTAssertEqual(KeyGlyphs.modifier(55), .command)
        XCTAssertEqual(KeyGlyphs.modifier(63), .fn)
        XCTAssertTrue(KeyGlyphs.isModifier(59))
    }
}

final class DrawingTests: XCTestCase {
    func item(_ b: inout DrawBoard, _ shape: DrawShape = .freehand, _ pts: [CGPoint] = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10)], at t: TimeInterval = 0) -> DrawItem {
        DrawItem(id: b.newID(), shape: shape, points: pts, color: "#FF0000", width: 4, created: t)
    }

    func testUndoRedoAndEraseAll() {
        var b = DrawBoard()
        b.add(item(&b))
        b.add(item(&b, .rectangle))
        XCTAssertEqual(b.items.count, 2)
        b.undo()
        XCTAssertEqual(b.items.count, 1)
        b.redo()
        XCTAssertEqual(b.items.count, 2)
        b.eraseAll()
        XCTAssertTrue(b.isEmpty)
        b.undo()
        XCTAssertEqual(b.items.count, 2, "erase all is undoable")
        b.togglePad(.white)
        XCTAssertEqual(b.pad, .white)
        b.togglePad(.white)
        XCTAssertEqual(b.pad, .none)
        b.undo()
        XCTAssertEqual(b.pad, .white, "a sketch-pad change is one step")
        b.add(item(&b))
        XCTAssertFalse(b.canRedo, "a new drawing drops the redo steps")
    }

    func testUndoIsBoundedAboveZoomIts32() {
        var b = DrawBoard()
        for _ in 0..<80 { b.add(item(&b)) }
        XCTAssertEqual(b.undoCount, DrawBoard.undoLimit)
        XCTAssertGreaterThanOrEqual(DrawBoard.undoLimit, 32)
        for _ in 0..<100 { b.undo() }
        XCTAssertEqual(b.items.count, 80 - DrawBoard.undoLimit)
    }

    func testAutoErase() {
        var b = DrawBoard()
        b.add(item(&b, at: 0))
        b.add(item(&b, at: 2))
        XCTAssertFalse(b.prune(now: 100, .never, seconds: 3))
        XCTAssertTrue(b.prune(now: 3.5, .afterSeconds, seconds: 3))
        XCTAssertEqual(b.items.count, 1)
        XCTAssertTrue(b.prune(now: 2.7, .immediately, seconds: 3))
        XCTAssertTrue(b.items.isEmpty)
        XCTAssertEqual(DrawBoard.eraseDelay(.afterSeconds, seconds: 0), 1, "at least a second")
    }

    func testShapeRules() {
        XCTAssertEqual(ShapeRules.shape(control: false, shift: true, tab: false, tool: .pen), .line)
        XCTAssertEqual(ShapeRules.shape(control: true, shift: false, tab: false, tool: .pen), .rectangle)
        XCTAssertEqual(ShapeRules.shape(control: false, shift: false, tab: true, tool: .pen), .ellipse)
        XCTAssertEqual(ShapeRules.shape(control: true, shift: true, tab: false, tool: .pen), .arrow)
        XCTAssertEqual(ShapeRules.shape(control: false, shift: false, tab: false, tool: .ellipse), .ellipse)
        XCTAssertNil(ShapeRules.shape(control: false, shift: false, tab: false, tool: .text))
        XCTAssertTrue(ShapeRules.chosenByPalette(control: false, shift: false, tab: false))
    }

    func testGeometry() {
        let s = CGPoint(x: 0, y: 0)
        XCTAssertEqual(DrawGeometry.constrain(s, CGPoint(x: 30, y: 10), shape: .rectangle), CGPoint(x: 30, y: 30))
        let l = DrawGeometry.constrain(s, CGPoint(x: 100, y: 8), shape: .line)
        XCTAssertEqual(l.y, 0, accuracy: 0.001)
        XCTAssertEqual(DrawGeometry.distance(CGPoint(x: 5, y: 5), CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0)), 5)
        var b = DrawBoard()
        let ring = item(&b, .ellipse, [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)])
        XCTAssertTrue(ring.hit(CGPoint(x: 100, y: 50)))
        XCTAssertFalse(ring.hit(CGPoint(x: 50, y: 50)), "an outline isn't hit in its middle")
        b.add(ring)
        XCTAssertEqual(b.item(at: CGPoint(x: 1, y: 50))?.id, ring.id)
    }

    func testPenSizeAndColours() {
        XCTAssertEqual(PenSize.step(5, by: 1).0, 6)
        XCTAssertEqual(PenSize.step(40, by: 1).0, 40)
        XCTAssertTrue(PenSize.step(40, by: 1).1.contains("40"))
        XCTAssertEqual(PenSize.step(1, by: -1).0, 1)
        XCTAssertEqual(PenSize.stepText(158, by: 4), 160)
        XCTAssertEqual(PenColor.forKey("K"), .black)
        XCTAssertEqual(PenColor.forKey("y"), .yellow)
        XCTAssertNil(PenColor.forKey("x"), "X is the blur pen, not a colour")
        XCTAssertEqual(Set(PenColor.allCases.map(\.key)).count, PenColor.allCases.count)
        XCTAssertTrue(DrawKeys.list.contains { $0.keys.contains("R G B O Y P W K") })
    }

    func testTextEntry() {
        var t = TextEntry(origin: CGPoint(x: 10, y: 10), rightAligned: false, size: 30, color: "#FFFFFF")
        t.type("Hi\nthere")
        XCTAssertEqual(t.lines, ["Hi", "there"])
        for _ in 0..<6 { t.backspace() }
        XCTAssertEqual(t.lines, ["Hi"], "backspace goes back across lines")
        t.type("\n")
        let i = t.item(id: 3, created: 1)
        XCTAssertEqual(i.lines, ["Hi"], "an empty last line is dropped")
        XCTAssertEqual(i.shape, .text)
    }
}

final class ZoomBreakTests: XCTestCase {
    func testSourceRect() {
        let screen = CGSize(width: 1440, height: 900)
        XCTAssertEqual(ZoomMath.sourceRect(pointer: .zero, screen: screen, level: 2), CGRect(x: 0, y: 0, width: 720, height: 450))
        XCTAssertEqual(ZoomMath.sourceRect(pointer: CGPoint(x: 1440, y: 900), screen: screen, level: 2), CGRect(x: 720, y: 450, width: 720, height: 450))
        XCTAssertEqual(ZoomMath.sourceRect(pointer: CGPoint(x: 720, y: 450), screen: screen, level: 4).midX, 720)
        let src = ZoomMath.sourceRect(pointer: .zero, screen: screen, level: 2)
        XCTAssertEqual(ZoomMath.toScreen(CGPoint(x: 1440, y: 900), source: src, view: screen), CGPoint(x: 720, y: 450))
    }

    func testLevels() {
        XCTAssertEqual(ZoomMath.step(2, up: true), 2.5)
        XCTAssertEqual(ZoomMath.step(1, up: false), 1)
        XCTAssertEqual(ZoomMath.step(16, up: true), 16)
        XCTAssertEqual(ZoomMath.animated(from: 1, to: 2, elapsed: 0), 1)
        XCTAssertEqual(ZoomMath.animated(from: 1, to: 2, elapsed: 0.125), 1.5, accuracy: 0.001)
        XCTAssertEqual(ZoomMath.animated(from: 1, to: 2, elapsed: 1), 2)
        XCTAssertEqual(ZoomMath.nearestInitial(2.2), 2)
        XCTAssertEqual(ZoomSettings.levels, [1.25, 1.5, 1.75, 2, 3, 4])
        XCTAssertEqual(ZoomMath.frameInterval, 0.01)
    }

    func testBreakClock() {
        var c = BreakClock(minutes: 10, now: 0)
        XCTAssertEqual(c.text(at: 0, showElapsed: true), "10:00")
        XCTAssertEqual(c.text(at: 1, showElapsed: true), "9:59")
        c.addMinutes(1, at: 1)
        XCTAssertEqual(c.text(at: 1, showElapsed: true), "10:59")
        c.addMinutes(-20, at: 1)
        XCTAssertEqual(c.text(at: 1, showElapsed: true), "0:00", "never below zero")
        c = BreakClock(minutes: 1, now: 0)
        XCTAssertEqual(c.secondsLeft(at: 1), 59)
        c.addTenSeconds(1, at: 1)
        XCTAssertEqual(c.secondsLeft(at: 1), 70, "59 + 10 lands on 1:10")
        c.addTenSeconds(-1, at: 1)
        XCTAssertEqual(c.secondsLeft(at: 1), 60)
        c.addTenSeconds(-10, at: 1)
        XCTAssertEqual(c.secondsLeft(at: 1), 0)
        XCTAssertEqual(c.text(at: 13, showElapsed: true), "+0:12", "the overrun is counted")
        XCTAssertEqual(c.text(at: 13, showElapsed: false), "0:00")
        XCTAssertEqual(BreakClock.format(3725), "1:02:05")
    }

    func testGrid() {
        let screen = CGSize(width: 1000, height: 800), size = CGSize(width: 200, height: 100)
        XCTAssertEqual(GridPlacement.frame(.center, size: size, screen: screen), CGRect(x: 400, y: 350, width: 200, height: 100))
        XCTAssertEqual(GridPlacement.frame(.topLeft, size: size, screen: screen, margin: 10).origin, CGPoint(x: 10, y: 10))
        XCTAssertEqual(GridPlacement.frame(.bottomRight, size: size, screen: screen, margin: 10).origin, CGPoint(x: 790, y: 690))
        XCTAssertEqual(GridPosition.right.column, 2)
        XCTAssertEqual(GridPosition.bottom.row, 2)
    }

    func testCLI() throws {
        XCTAssertNil(try PresenterCLI.switchValue([]))
        XCTAssertEqual(try PresenterCLI.switchValue(["ON"]), true)
        XCTAssertThrowsError(try PresenterCLI.switchValue(["perhaps"]))
        XCTAssertEqual(try PresenterCLI.minutes(["15"]), 15)
        XCTAssertEqual(try PresenterCLI.minutes(["minutes=5"]), 5)
        XCTAssertNil(try PresenterCLI.minutes([]))
        XCTAssertThrowsError(try PresenterCLI.minutes(["0"]))
        XCTAssertThrowsError(try PresenterCLI.minutes(["100"]))
        XCTAssertEqual(try PresenterCLI.level(["3x"]), 3)
        XCTAssertThrowsError(try PresenterCLI.level(["0.5"]))
        XCTAssertEqual(PresenterCLI.actions.map(\.name), ["keys", "draw", "clear", "zoom", "break", "stop", "status"])
    }

    func testSettingsDefaults() throws {
        let s = PresenterSettings()
        XCTAssertFalse(s.keys.startAtLaunch, "keystrokes don't start at launch by default")
        XCTAssertEqual(s.keys.filter, .shortcuts)
        XCTAssertEqual(s.keys.fontSize, 16)
        XCTAssertEqual(s.keys.lineBreakDelayMs, 500)
        XCTAssertEqual(s.keys.lingerMs, 2000)
        XCTAssertEqual(s.keys.fadeMs, 200)
        XCTAssertEqual(s.keys.bubbleColor, "#000000CC")
        XCTAssertEqual(s.keys.heldFontSize, 80)
        XCTAssertEqual(s.zoom.initialLevel, 2)
        XCTAssertTrue(s.zoom.animate)
        XCTAssertEqual(s.breakTimer.minutes, 10)
        XCTAssertTrue(s.breakTimer.showElapsed)
        XCTAssertFalse(s.breakTimer.playSound)
        XCTAssertEqual(s.breakTimer.opacity, 100)
        XCTAssertEqual(s.breakTimer.position, .center)
        // Old or partial settings fill in from the defaults.
        let store = SettingsStore(defaults: UserDefaults(suiteName: "app.grabwell.toolbox.unittests.presenter.\(getpid())")!)
        store.defaults.set(#"{"keys":{"fontSize":30}}"#, forKey: "settings.tool.presenter")
        let loaded = store.load("settings.tool.presenter", default: PresenterSettings())
        XCTAssertEqual(loaded.keys.fontSize, 30)
        XCTAssertEqual(loaded.keys.lingerMs, 2000)
        store.defaults.removePersistentDomain(forName: "app.grabwell.toolbox.unittests.presenter.\(getpid())")
    }
}
