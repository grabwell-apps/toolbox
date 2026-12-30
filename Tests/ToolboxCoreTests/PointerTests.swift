import CoreGraphics
import XCTest
@testable import ToolboxCore

private let left = DisplayInfo(key: "L", number: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                               visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875), scale: 2)
private let right = DisplayInfo(key: "R", number: 2, name: "Studio", frame: CGRect(x: 1440, y: -200, width: 2560, height: 1440),
                                visibleFrame: CGRect(x: 1440, y: -200, width: 2560, height: 1440), scale: 2)

final class PointerInputTests: XCTestCase {
    func testHexColour() {
        XCTAssertEqual(HexColor.alpha("#00FF0080"), 128.0 / 255, accuracy: 0.001)
        XCTAssertEqual(HexColor.alpha("#FF0000"), 1)
        XCTAssertEqual(HexColor.rgb("#00ff0080"), "#00FF00")
        XCTAssertEqual(HexColor.with("#FF0000", alpha: 0.5), "#FF000080")
    }

    func testDoublePress() {
        var d = DoublePressDetector(interval: 0.5)
        XCTAssertFalse(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 1))
        XCTAssertTrue(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 1.3))
        XCTAssertFalse(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 2))
        XCTAssertFalse(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 2.7), "too slow")
        d.interrupt()
        XCTAssertFalse(d.keyDown(matches: true, commandHeld: false, requireCommand: false, at: 2.9), "another key in between starts over")
        var c = DoublePressDetector(interval: 0.5)
        XCTAssertFalse(c.keyDown(matches: true, commandHeld: false, requireCommand: true, at: 1))
        XCTAssertFalse(c.keyDown(matches: true, commandHeld: false, requireCommand: true, at: 1.2), "needs ⌘ held")
        XCTAssertFalse(c.keyDown(matches: true, commandHeld: true, requireCommand: true, at: 1.3))
        XCTAssertTrue(c.keyDown(matches: true, commandHeld: true, requireCommand: true, at: 1.5))
    }

    func testShake() {
        var s = ShakeDetector(minDistance: 1000, interval: 1, sensitivity: 400)
        // A straight sweep isn't a shake.
        var fired = false
        for i in 0..<20 { fired = fired || s.move(to: CGPoint(x: Double(i) * 100, y: 300), at: Double(i) * 0.02) }
        XCTAssertFalse(fired)
        s.reset()
        for i in 0..<20 { fired = fired || s.move(to: CGPoint(x: i % 2 == 0 ? 400 : 560, y: 300), at: 5 + Double(i) * 0.03) }
        XCTAssertTrue(fired, "quick back and forth")
    }
}

final class PointerDrawingTests: XCTestCase {
    func testCrosshairs() {
        var s = CrosshairsSettings()
        let p = CGPoint(x: 500, y: 400)
        let shapes = CrosshairGeometry.shapes(p, display: left.frame, s)
        XCTAssertEqual(shapes.count, 8, "four lines and their borders")
        let lines = shapes.suffix(4).compactMap(\.rect)
        XCTAssertEqual(lines[0], CGRect(x: 497.5, y: 0, width: 5, height: 380), "vertical line stops at the gap")
        XCTAssertEqual(lines[3].minX, 520)
        XCTAssertEqual(shapes[0].rect, lines[0].insetBy(dx: -1, dy: -1), "border around each line")
        s.orientation = .horizontal; s.borderSize = 0; s.fixedLength = true; s.length = 100
        let h = CrosshairGeometry.shapes(p, display: left.frame, s)
        XCTAssertEqual(h.count, 2)
        XCTAssertEqual(h[0].rect, CGRect(x: 380, y: 397.5, width: 100, height: 5))
    }

    func testCurves() {
        let f = FindSettings()
        XCTAssertEqual(EffectCurves.findRadius(age: 0, f, reduceMotion: false), 900)
        XCTAssertEqual(EffectCurves.findRadius(age: 1, f, reduceMotion: false), 100)
        XCTAssertEqual(EffectCurves.findRadius(age: 0, f, reduceMotion: true), 100, "no animation with Reduce Motion")
        XCTAssertEqual(EffectCurves.fade(sinceRelease: nil, delayMs: 400, fadeMs: 400), 1)
        XCTAssertEqual(EffectCurves.fade(sinceRelease: 0.3, delayMs: 400, fadeMs: 400), 1)
        XCTAssertEqual(EffectCurves.fade(sinceRelease: 0.6, delayMs: 400, fadeMs: 400), 0.5, accuracy: 0.001)
        XCTAssertEqual(EffectCurves.fade(sinceRelease: 1, delayMs: 400, fadeMs: 400), 0)
        let h = HighlighterSettings()
        XCTAssertNotNil(EffectCurves.ripple(age: 0.1, h))
        XCTAssertNil(EffectCurves.ripple(age: 0.5, h))
    }

    func testScene() {
        var s = PointerSettings()
        var e = PointerEffects(pointer: CGPoint(x: 300, y: 300))
        XCTAssertTrue(e.isEmpty(s, now: 0))
        e.findStarted = 0
        let find = PointerScene.shapes(e, s, display: left.frame, now: 1, reduceMotion: false)
        XCTAssertEqual(find.first?.kind, .dim)
        XCTAssertEqual(find.first?.rect, OverlayShape.circle(CGPoint(x: 300, y: 300), 100))
        e.findStarted = nil
        e.haloOn = true
        let halo = PointerScene.shapes(e, s, display: left.frame, now: 1, reduceMotion: false)
        XCTAssertEqual(halo.map(\.kind), [.fill, .stroke])
        e.haloVisible = false
        XCTAssertTrue(e.isEmpty(s, now: 1))
        e.highlighterOn = true
        e.marks = [ClickMark(point: CGPoint(x: 10, y: 10), secondary: false, down: 0, up: 0.05)]
        XCTAssertEqual(PointerScene.shapes(e, s, display: left.frame, now: 0.1, reduceMotion: false).first?.kind, .stroke, "ripple")
        e.prune(s.highlighter, now: 2)
        XCTAssertTrue(e.marks.isEmpty, "faded marks are dropped")
        s.highlighter.alwaysColor = "#FFFF0080"
        s.highlighter.style = .circle
        XCTAssertFalse(e.isEmpty(s, now: 2), "an always-on highlight is drawn")
        e.crosshairsOn = true
        let onRight = PointerScene.shapes(e, s, display: right.frame, now: 2, reduceMotion: false)
        XCTAssertFalse(onRight.contains { $0.kind == .rect }, "crosshairs only on the pointer's display")
    }
}

final class PointerMovementTests: XCTestCase {
    func testWrapOneDisplay() {
        let d = [left.frame]
        XCTAssertEqual(WrapMath.wrap(CGPoint(x: 0, y: 300), delta: CGVector(dx: -5, dy: 0), displays: d, orientation: .both), CGPoint(x: 1438, y: 300))
        XCTAssertEqual(WrapMath.wrap(CGPoint(x: 1439, y: 300), delta: CGVector(dx: 5, dy: 0), displays: d, orientation: .both), CGPoint(x: 1, y: 300))
        XCTAssertEqual(WrapMath.wrap(CGPoint(x: 500, y: 0), delta: CGVector(dx: 0, dy: -3), displays: d, orientation: .both), CGPoint(x: 500, y: 898))
        XCTAssertNil(WrapMath.wrap(CGPoint(x: 500, y: 0), delta: CGVector(dx: 0, dy: -3), displays: d, orientation: .horizontal))
        XCTAssertNil(WrapMath.wrap(CGPoint(x: 500, y: 300), delta: CGVector(dx: -5, dy: 0), displays: d, orientation: .both), "not at an edge")
    }

    func testWrapTwoDisplays() {
        let d = [left.frame, right.frame]
        XCTAssertEqual(WrapMath.wrap(CGPoint(x: 0, y: 300), delta: CGVector(dx: -5, dy: 0), displays: d, orientation: .both), CGPoint(x: 3998, y: 300),
                       "the left edge of the left display comes back on the right display")
        XCTAssertNil(WrapMath.wrap(CGPoint(x: 1439, y: 300), delta: CGVector(dx: 5, dy: 0), displays: d, orientation: .both), "inner edges don't wrap")
        XCTAssertEqual(WrapMath.wrap(CGPoint(x: 3999, y: 1000), delta: CGVector(dx: 5, dy: 0), displays: d, orientation: .both), CGPoint(x: 1441, y: 1000),
                       "below the left display the row is only the right display")
    }

    func testJumpLayout() {
        let l = JumpLayout(displays: [left, right], maxWidth: 1600, maxHeight: 1200, screen: left.visibleFrame, look: JumpLook())
        XCTAssertLessThanOrEqual(l.size.width, 1440 * 0.9 + 0.5)
        XCTAssertEqual(l.thumbnails.count, 2)
        XCTAssertLessThan(l.thumbnails[0].maxX, l.thumbnails[1].minX + 0.01)
        let target = l.target(for: CGPoint(x: l.thumbnails[1].midX, y: l.thumbnails[1].midY))!
        XCTAssertEqual(target.x, right.frame.midX, accuracy: 4)
        XCTAssertEqual(target.y, right.frame.midY, accuracy: 4)
        XCTAssertNil(l.target(for: CGPoint(x: 1, y: 1)), "the frame around the thumbnails")
        XCTAssertEqual(l.choose(.digit(2), current: 0), 1)
        XCTAssertNil(l.choose(.digit(3), current: 0))
        XCTAssertEqual(l.choose(.next, current: 1), 0)
        XCTAssertEqual(l.choose(.previous, current: 0), 1)
        XCTAssertEqual(l.choose(.last, current: 0), 1)
        XCTAssertEqual(l.choose(.main, current: 1), 0)
        let tiny = JumpLayout(displays: [left], maxWidth: 10, maxHeight: 10, screen: left.visibleFrame, look: JumpLook())
        XCTAssertGreaterThanOrEqual(tiny.size.width, 150, "at least 160 × 120 including its frame")
    }

    func testGliding() {
        var g = GlidingCursor(area: left.frame)
        XCTAssertNil(g.press())
        XCTAssertEqual(g.phase, .xFast)
        g.tick(0.1, speed: 25, slowSpeed: 5)
        XCTAssertEqual(g.x, 25, accuracy: 0.01, "25 = 250 points a second")
        XCTAssertNil(g.press())
        g.tick(0.1, speed: 25, slowSpeed: 5)
        XCTAssertEqual(g.x, 30, accuracy: 0.01)
        XCTAssertNil(g.press())
        XCTAssertTrue(g.showsHorizontal)
        g.tick(0.2, speed: 25, slowSpeed: 5)
        XCTAssertNil(g.press())
        let click = g.press()
        XCTAssertEqual(click, CGPoint(x: 30, y: 50))
        XCTAssertEqual(g.phase, .idle)
        g = GlidingCursor(area: CGRect(x: 0, y: 0, width: 100, height: 100))
        _ = g.press()
        g.tick(0.5, speed: 25, slowSpeed: 5)
        XCTAssertEqual(g.x, 0, "starts again at the near edge")
        g.tick(0.1, speed: 25, slowSpeed: 5)
        XCTAssertEqual(g.x, 25, "and sweeps on")
    }

    func testCLISwitch() throws {
        XCTAssertNil(try PointerCLI.switchValue([]))
        XCTAssertEqual(try PointerCLI.switchValue(["on"]), true)
        XCTAssertEqual(try PointerCLI.switchValue(["arg00=off"]), false)
        XCTAssertThrowsError(try PointerCLI.switchValue(["maybe"]))
    }
}
