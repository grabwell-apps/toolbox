import CoreGraphics
import XCTest
@testable import ToolboxCore

private let laptop = DisplayInfo(key: "A", number: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                 visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875), scale: 2)
private let right = DisplayInfo(key: "B", number: 2, name: "Studio", frame: CGRect(x: 1440, y: -200, width: 2560, height: 1440),
                                visibleFrame: CGRect(x: 1440, y: -200, width: 2560, height: 1440), scale: 2)
private let portrait = DisplayInfo(key: "C", number: 3, name: "Portrait", frame: CGRect(x: -1080, y: 0, width: 1080, height: 1920),
                                   visibleFrame: CGRect(x: -1080, y: 0, width: 1080, height: 1920), scale: 1)

final class ZoneTemplateTests: XCTestCase {
    func testTemplatesTileTheArea() {
        for k in TemplateKind.allCases where k.isGridType {
            for n in [1, 2, 3, 4, 5, 7, 11, 12, 30, 128] {
                let z = ZoneTemplates.zones(k, count: n)
                XCTAssertEqual(z.count, n, "\(k) \(n)")
                XCTAssertTrue(GridEdit.tiles(z), "\(k) with \(n) zones tiles the area")
            }
        }
        XCTAssertTrue(ZoneTemplates.zones(.blank, count: 3).isEmpty)
        let focus = ZoneTemplates.zones(.focus, count: 3)
        XCTAssertEqual(focus.count, 3)
        XCTAssertTrue(focus.allSatisfy { $0.x >= 0 && $0.maxX <= 1 && $0.y >= 0 && $0.maxY <= 1 })
        XCTAssertTrue(focus[0].intersects(focus[1]), "focus zones overlap")
        XCTAssertEqual(ZoneTemplates.zones(.priorityGrid, count: 3)[1], UnitRect(0.25, 0, 0.5, 1), "main zone in the middle")
        XCTAssertEqual(ZoneTemplates.zones(.columns, count: 200).count, 128, "at most 128 zones")
    }

    func testSpacingAndRects() {
        let l = ZoneLayout.template(.columns)
        let area = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let r = ZoneMath.rects(l, in: area)
        XCTAssertEqual(r[0], CGRect(x: 16, y: 16, width: 376, height: 768), "outer edges get the full space, inner half")
        XCTAssertEqual(r[1].minX - r[0].maxX, 16, "space between zones")
        var c = l
        c.showSpacing = false
        XCTAssertEqual(ZoneMath.rects(c, in: area)[0], CGRect(x: 0, y: 0, width: 400, height: 800))
        var canvas = ZoneLayout(id: "x", name: "c", type: .canvas, zones: [UnitRect(0.1, 0.1, 0.5, 0.5)])
        canvas.spacing = 40
        XCTAssertEqual(ZoneMath.rects(canvas, in: area)[0], CGRect(x: 120, y: 80, width: 600, height: 400), "no spacing on canvas")
    }

    func testHitSpanAndOverlap() {
        let area = CGRect(x: 0, y: 0, width: 1200, height: 800)
        var l = ZoneLayout.template(.columns)
        l.showSpacing = false
        let r = ZoneMath.rects(l, in: area)
        XCTAssertEqual(ZoneMath.hit(CGPoint(x: 200, y: 400), in: r, distance: 20, rule: .smallest)?.indices, [0])
        let span = ZoneMath.hit(CGPoint(x: 395, y: 400), in: r, distance: 20, rule: .smallest)
        XCTAssertEqual(span?.indices, [0, 1], "near the shared edge both zones highlight")
        XCTAssertEqual(span?.rect, CGRect(x: 0, y: 0, width: 800, height: 800))
        XCTAssertEqual(ZoneMath.hit(CGPoint(x: 395, y: 400), in: r, distance: 0, rule: .smallest)?.indices, [0], "distance 0: no span")
        // Overlapping zones.
        let big = CGRect(x: 0, y: 0, width: 800, height: 800), small = CGRect(x: 400, y: 200, width: 300, height: 300)
        let p = CGPoint(x: 450, y: 250)
        XCTAssertEqual(ZoneMath.hit(p, in: [big, small], distance: 0, rule: .smallest)?.indices, [1])
        XCTAssertEqual(ZoneMath.hit(p, in: [big, small], distance: 0, rule: .largest)?.indices, [0])
        XCTAssertEqual(ZoneMath.hit(p, in: [big, small], distance: 0, rule: .closestCentre)?.indices, [1])
        XCTAssertEqual(ZoneMath.hit(p, in: [big, small], distance: 0, rule: .split)?.rect, small)
        XCTAssertNil(ZoneMath.hit(CGPoint(x: 5000, y: 5), in: r, distance: 20, rule: .smallest))
        // In the gap between spaced zones: still a target.
        let spaced = ZoneMath.rects(ZoneLayout.template(.columns), in: area)
        XCTAssertEqual(ZoneMath.hit(CGPoint(x: 404, y: 400), in: spaced, distance: 20, rule: .smallest)?.indices, [0, 1])
    }

    func testMultiSelectGrowsToWholeZones() {
        let area = CGRect(x: 0, y: 0, width: 900, height: 900)
        var l = ZoneLayout.template(.grid)
        l.zoneCount = 9
        l.showSpacing = false
        let r = ZoneMath.rects(l, in: area)
        let s = ZoneMath.select(from: [0], to: [4], in: r)
        XCTAssertEqual(s.indices, [0, 1, 3, 4])
        XCTAssertEqual(s.rect, CGRect(x: 0, y: 0, width: 600, height: 600))
        // Priority grid: selecting the left top and the middle takes the whole left column too.
        var p = ZoneLayout.template(.priorityGrid)
        p.zoneCount = 5
        p.showSpacing = false
        let pr = ZoneMath.rects(p, in: area)
        XCTAssertEqual(ZoneMath.select(from: [0], to: [2], in: pr).indices, [0, 1, 2])
    }

    func testKeyboardMoves() {
        XCTAssertEqual(ZoneMath.indexMove(current: [], count: 3, forward: true, wrap: true), 0, "unzoned → first with right")
        XCTAssertEqual(ZoneMath.indexMove(current: [], count: 3, forward: false, wrap: true), 2, "unzoned → last with left")
        XCTAssertEqual(ZoneMath.indexMove(current: [2], count: 3, forward: true, wrap: true), 0, "wraps")
        XCTAssertNil(ZoneMath.indexMove(current: [2], count: 3, forward: true, wrap: false), "end: hand over to the next display")
        let area = CGRect(x: 0, y: 0, width: 900, height: 900)
        var g = ZoneLayout.template(.grid); g.zoneCount = 4; g.showSpacing = false
        let r = ZoneMath.rects(g, in: area)
        XCTAssertEqual(ZoneMath.neighbour(of: r[0], .right, in: r, excluding: [0]), 1)
        XCTAssertEqual(ZoneMath.neighbour(of: r[0], .down, in: r, excluding: [0]), 2)
        XCTAssertNil(ZoneMath.neighbour(of: r[0], .left, in: r, excluding: [0]))
        XCTAssertEqual(ZoneMath.zones(filling: r[0].insetBy(dx: 3, dy: 3), in: r), [0])
        XCTAssertEqual(ZoneMath.zones(filling: r[0].union(r[1]), in: r), [0, 1])
        XCTAssertEqual(ZoneMath.extend([0], .right, in: r)?.indices, [0, 1])
        XCTAssertEqual(ZoneMath.extend([0, 1], .down, in: r)?.indices, [0, 1, 2, 3])
    }
}

final class DisplayTests: XCTestCase {
    func testDisplayMatching() {
        let list = Displays.numbered([right, laptop, portrait])
        XCTAssertEqual(list.map(\.key), ["C", "A", "B"], "numbered left to right")
        XCTAssertEqual(list.map(\.number), [1, 2, 3])
        XCTAssertEqual(Displays.at(CGPoint(x: 2000, y: 100), in: list)?.key, "B")
        XCTAssertEqual(Displays.at(CGPoint(x: 700, y: 1500), in: list)?.key, "A", "nearest when outside all")
        XCTAssertEqual(Displays.holding(CGRect(x: 1300, y: 0, width: 400, height: 300), in: list)?.key, "B")
        XCTAssertEqual(Displays.neighbour(of: laptop, .right, in: list, loop: false)?.key, "B")
        XCTAssertEqual(Displays.neighbour(of: right, .right, in: list, loop: true)?.key, "C", "loops round")
        XCTAssertNil(Displays.neighbour(of: right, .right, in: list, loop: false))
        XCTAssertFalse(Displays.canSpan(list), "mixed scales can't span")
        XCTAssertTrue(Displays.canSpan([laptop, right]))
        XCTAssertTrue(portrait.isPortrait)
        XCTAssertEqual(Displays.flip(CGRect(x: 0, y: 0, width: 100, height: 50), mainHeight: 900), CGRect(x: 0, y: 850, width: 100, height: 50))
        let moved = Displays.proportional(CGRect(x: 0, y: 25, width: 720, height: 875), from: laptop.visibleFrame, to: right.visibleFrame)
        XCTAssertEqual(moved, CGRect(x: 1440, y: -200, width: 1280, height: 1440), "same share of the screen")
    }

    func testLibraryDefaultsAndOrientation() {
        var lib = ZoneLibrary()
        XCTAssertEqual(lib.layoutID(for: laptop), "template.priorityGrid", "landscape default")
        XCTAssertEqual(lib.layoutID(for: portrait), "template.rows", "portrait default")
        let adopted = lib.adoptDefaults(for: [laptop, portrait])
        XCTAssertEqual(Set(adopted), ["A", "C"])
        lib.apply("template.columns", to: "A")
        XCTAssertEqual(lib.layout(for: laptop).template, .columns)
        XCTAssertEqual(lib.layout(for: laptop, spanning: true).template, .priorityGrid, "spanning has its own entry")
        lib.horizontalDefault = nil
        XCTAssertEqual(lib.layoutID(for: right), "template.blank")
    }

    func testRotationAndEdgeSnap() {
        let t = Rotation.targets([("w", CGRect(x: 0, y: 25, width: 720, height: 875))], displays: [laptop, right], forward: true)
        XCTAssertEqual(t["w"]?.minX, 1440)
        XCTAssertTrue(Rotation.targets([("w", .zero)], displays: [laptop], forward: true).isEmpty, "one display: nothing")
        let f = laptop.frame
        XCTAssertEqual(EdgeSnap.zone(at: CGPoint(x: 0, y: 450), display: f), .left)
        XCTAssertEqual(EdgeSnap.zone(at: CGPoint(x: 1439, y: 10), display: f), .topRight)
        XCTAssertEqual(EdgeSnap.zone(at: CGPoint(x: 700, y: 899), display: f), .bottom)
        XCTAssertNil(EdgeSnap.zone(at: CGPoint(x: 700, y: 450), display: f))
        XCTAssertTrue(EdgeSnap.bordersAnother(.right, at: CGPoint(x: 1439, y: 450), display: laptop, in: [laptop, right]))
        XCTAssertFalse(EdgeSnap.bordersAnother(.left, at: CGPoint(x: 0, y: 450), display: laptop, in: [laptop, right]))
        XCTAssertEqual(EdgeSnap.menuIndex(at: CGPoint(x: 720, y: 0), zone: .top, display: f, count: 4), 2)
        XCTAssertEqual(EdgeSnap.menuIndex(at: CGPoint(x: 0, y: 0), zone: .top, display: f, count: 4), 0)
    }
}

final class GridEditTests: XCTestCase {
    func testSplitMergeAndDividers() {
        var z = ZoneTemplates.zones(.columns, count: 3)
        XCTAssertEqual(GridEdit.dividers(z).count, 2)
        z = GridEdit.split(z, 0, at: 0.5, vertical: false, minW: 0.05, minH: 0.05)!
        XCTAssertEqual(z.count, 4)
        XCTAssertTrue(GridEdit.tiles(z))
        XCTAssertNil(GridEdit.split(z, 0, at: 0.01, vertical: false, minW: 0.05, minH: 0.05), "too small to split")
        let ds = GridEdit.dividers(z)
        let vertical = ds.first { $0.vertical && abs($0.position - 1.0 / 3) < 1e-3 }!
        XCTAssertEqual(vertical.before.count, 2, "both halves of the split column are left of the line")
        let (moved, clamped) = GridEdit.move(z, vertical, to: 0.4, minW: 0.05, minH: 0.05)
        XCTAssertFalse(clamped)
        XCTAssertTrue(GridEdit.tiles(moved))
        XCTAssertEqual(moved[0].w, 0.4, accuracy: 1e-4)
        let (stopped, hit) = GridEdit.move(z, vertical, to: 0.99, minW: 0.05, minH: 0.05)
        XCTAssertTrue(hit, "stops at the minimum size")
        XCTAssertTrue(GridEdit.tiles(stopped))
        // Merge the two left halves back.
        let (merged, idx) = GridEdit.merge(z, [0, 1])!
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged[idx], UnitRect(0, 0, 1.0 / 3, 1).rounded)
        // Selecting the top-left half and the middle column grows to include the bottom-left half.
        XCTAssertEqual(GridEdit.grow(z, [0, 2]), [0, 1, 2])
        XCTAssertNil(GridEdit.merge(z, [2]), "one zone: nothing to merge")
        let line = GridEdit.dividers(z).first { !$0.vertical }!
        XCTAssertEqual(GridEdit.remove(z, line)?.count, 3, "deleting a divider merges its zones")
        XCTAssertEqual(GridEdit.snap(0.34, vertical: true, zones: z, threshold: 0.02).0, 1.0 / 3, accuracy: 1e-3)
        XCTAssertEqual(GridEdit.zone(at: 0.9, 0.5, in: z), 3)
    }

    func testCanvasEditing() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let a = CanvasEdit.added([], area: area)
        XCTAssertEqual(a.size, CGSize(width: 400, height: 320))
        let b = CanvasEdit.added([a], area: area)
        XCTAssertGreaterThan(b.minX, a.minX, "cascaded")
        let zones = [CGRect(x: 100, y: 100, width: 200, height: 200), CGRect(x: 500, y: 100, width: 200, height: 200)]
        let (m, snapped) = CanvasEdit.move(zones, 1, to: CGRect(x: 306, y: 104, width: 200, height: 200), area: area)
        XCTAssertTrue(snapped)
        XCTAssertEqual(m.minX, 300, "left edge snaps to the other zone's right edge")
        XCTAssertEqual(m.minY, 100)
        let (r, _) = CanvasEdit.resize(zones, 0, edges: [.right], to: CGPoint(x: 120, y: 0), area: area)
        XCTAssertEqual(r.width, CanvasEdit.minSize.width, "never below the minimum")
        XCTAssertEqual(CanvasEdit.nudge(zones[0], .left, resize: false, fine: true, area: area).minX, 99)
        XCTAssertEqual(CanvasEdit.nudge(zones[0], .right, resize: true, fine: false, area: area).width, 210)
        XCTAssertEqual(CanvasEdit.move(zones, 0, to: CGRect(x: -50, y: 0, width: 200, height: 200), area: area).0.minX, 0, "kept inside")
    }
}

final class LibraryTests: XCTestCase {
    func testCreateDuplicateDeleteAndKeys() throws {
        var lib = ZoneLibrary()
        XCTAssertEqual(lib.nextCustomName(), "Custom layout 1")
        let g = lib.create(name: lib.nextCustomName(), type: .grid, id: "g")
        XCTAssertEqual(g.zones.count, 3, "a new grid starts with three columns")
        XCTAssertEqual(lib.nextCustomName(), "Custom layout 2")
        let c = lib.create(name: "Mine", type: .canvas, id: "c")
        XCTAssertEqual(c.zones.count, 1, "a canvas starts with one zone")
        let d = lib.duplicate("g", newID: "g2")!
        XCTAssertEqual(d.name, "Custom layout 1 (1)")
        XCTAssertEqual(lib.duplicate("g", newID: "g3")?.name, "Custom layout 1 (2)")
        let fromTemplate = lib.duplicate("template.focus", newID: "f")!
        XCTAssertEqual(fromTemplate.type, .canvas, "focus becomes a canvas layout")
        XCTAssertEqual(lib.duplicate("template.rows", newID: "r")?.type, .grid)
        XCTAssertNil(lib.duplicate("template.blank"), "no copy of No layout")

        try lib.setQuickKey(1, for: "g")
        try lib.setQuickKey(1, for: "c")
        XCTAssertNil(lib.layout("g")?.quickKey, "a key moves to the new layout")
        XCTAssertEqual(lib.layout(forQuickKey: 1)?.id, "c")
        XCTAssertFalse(lib.freeQuickKeys(for: "g").contains(1))
        XCTAssertTrue(lib.freeQuickKeys(for: "c").contains(1))
        XCTAssertThrowsError(try lib.setQuickKey(12, for: "g"))
        XCTAssertThrowsError(try lib.setQuickKey(2, for: "template.grid"))
        XCTAssertThrowsError(try lib.removeQuickKey(5))

        lib.apply("c", to: "A")
        lib.horizontalDefault = "c"
        lib.lastZones["app"] = LastZone(displayKey: "A", layoutID: "c", indices: [0])
        lib.delete("c")
        XCTAssertEqual(lib.applied["A"], "template.blank", "displays using it get No layout")
        XCTAssertNil(lib.horizontalDefault)
        XCTAssertNil(lib.layout(forQuickKey: 1))
        XCTAssertTrue(lib.lastZones.isEmpty)
    }

    func testWheelCycleAndFind() throws {
        var lib = ZoneLibrary()
        XCTAssertTrue(lib.wheelCycle.isEmpty, "fewer than two custom layouts: no cycling")
        lib.create(name: "One", type: .grid, id: "1")
        lib.create(name: "Two", type: .grid, id: "2")
        lib.create(name: "Three", type: .canvas, id: "3")
        XCTAssertEqual(lib.wheelCycle.map(\.id), ["1", "2", "3"])
        try lib.setQuickKey(5, for: "3")
        try lib.setQuickKey(2, for: "1")
        XCTAssertEqual(lib.wheelCycle.map(\.id), ["1", "3"], "with two or more keys: those in key order")
        XCTAssertEqual(ZoneLibrary.cycle(lib.wheelCycle, from: "3", forward: true)?.id, "1", "wraps")
        XCTAssertEqual(ZoneLibrary.cycle(lib.wheelCycle, from: "1", forward: false)?.id, "3")
        XCTAssertEqual(lib.find("priority-grid")?.id, "template.priorityGrid")
        XCTAssertEqual(lib.find("Priority Grid")?.id, "template.priorityGrid")
        XCTAssertEqual(lib.find("three")?.id, "3")
        XCTAssertEqual(lib.find("none")?.id, "template.blank")
    }

    func testFileRoundTripAndDamage() throws {
        var lib = ZoneLibrary()
        lib.create(name: "Saved", type: .canvas, id: "s")
        lib.templates[2].zoneCount = 5
        let back = try ZoneLibrary.read(lib.encoded())
        XCTAssertEqual(back, lib)
        XCTAssertEqual(try ZoneLibrary.read(nil), ZoneLibrary(), "no file: the factory library")
        XCTAssertThrowsError(try ZoneLibrary.read(Data("{oops".utf8)))
        // A file missing templates and fields still reads.
        let partial = try ZoneLibrary.read(Data(#"{"custom":[{"id":"x","type":"canvas","zones":[{"x":0,"y":0,"w":1,"h":1}]}]}"#.utf8))
        XCTAssertEqual(partial.templates.count, 6)
        XCTAssertEqual(partial.custom.first?.highlightDistance, 20)
        let preview = ZoneLibrary.textPreview(ZoneLayout.template(.columns), width: 6, height: 2)
        XCTAssertEqual(preview, ["112233", "112233"])
    }
}

final class WindowActionTests: XCTestCase {
    let ctx = ActionContext(window: CGRect(x: 100, y: 100, width: 600, height: 400), display: laptop, displays: [laptop, right])

    func testPlacementsAndGaps() {
        let a = laptop.visibleFrame
        XCTAssertEqual(Placement.leftHalf.rect(window: .zero, area: a), CGRect(x: 0, y: 25, width: 720, height: 875))
        XCTAssertEqual(Placement.bottomRight.rect(window: .zero, area: a), CGRect(x: 720, y: 463, width: 720, height: 437))
        XCTAssertEqual(Placement.leftHalf.withOption, .topLeft)
        let g = Gaps(size: 10, atEdges: true)
        XCTAssertEqual(Placement.leftHalf.rect(window: .zero, area: a, gaps: g), CGRect(x: 10, y: 35, width: 705, height: 855))
        XCTAssertEqual(Placement.leftHalf.rect(window: .zero, area: a, gaps: Gaps(size: 10, atEdges: false)).minX, 0)
        let c = Placement.center.rect(window: CGRect(x: 0, y: 0, width: 400, height: 275), area: a)
        XCTAssertEqual(c.minX, 520)
        XCTAssertEqual(c.minY, 25 + 200, "a third of the free height above")
    }

    func testCustomActions() {
        var a = CustomAction(name: "x", kind: .moveResize)
        a.rect = UnitRect(0, 0, 0.5, 1)
        XCTAssertEqual(ActionEngine.outcome(a, ctx), .frame(CGRect(x: 0, y: 25, width: 720, height: 875)))
        a = CustomAction(name: "m", kind: .move); a.amountX = 2000; a.confine = true
        if case .frame(let r) = ActionEngine.outcome(a, ctx) { XCTAssertEqual(r.maxX, 1440, "confined") } else { XCTFail() }
        a = CustomAction(name: "e", kind: .moveToEdge); a.anchor = .right; a.keepOtherAxis = true
        XCTAssertEqual(ActionEngine.outcome(a, ctx), .frame(CGRect(x: 840, y: 100, width: 600, height: 400)))
        a.keepOtherAxis = false
        XCTAssertEqual(ActionEngine.outcome(a, ctx), .frame(CGRect(x: 840, y: 263, width: 600, height: 400)), "middle of the edge")
        a = CustomAction(name: "d", kind: .moveToDisplay); a.direction = .right
        if case .frame(let r) = ActionEngine.outcome(a, ctx) { XCTAssertGreaterThanOrEqual(r.minX, 1440) } else { XCTFail() }
        a = CustomAction(name: "r", kind: .resize); a.amountX = 50; a.unit = .percent; a.anchor = .topLeft
        XCTAssertEqual(ActionEngine.outcome(a, ctx), .frame(CGRect(x: 100, y: 100, width: 720, height: 400)), "0 keeps a dimension")
        a = CustomAction(name: "g", kind: .grow); a.amountX = 100; a.anchor = .right
        XCTAssertEqual(ActionEngine.outcome(a, ctx), .frame(CGRect(x: 100, y: 100, width: 700, height: 400)), "grows toward the right")
        a = CustomAction(name: "s", kind: .shrink); a.amountX = 1000
        if case .frame(let r) = ActionEngine.outcome(a, ctx) { XCTAssertEqual(r.width, GrabMath.minSize.width) } else { XCTFail() }
        XCTAssertEqual(ActionEngine.outcome(CustomAction(name: "f", kind: .toggleFullScreen), ctx), .toggleFullScreen)
        XCTAssertEqual(ActionEngine.outcome(CustomAction(name: "u", kind: .useGrid), ctx), .showGrid(columns: 6, rows: 4))
        XCTAssertEqual(ActionEngine.outcome(CustomAction(name: "v", kind: .revert), ctx), .nothing, "nothing to revert to")
        var withOriginal = ctx; withOriginal.original = CGRect(x: 1, y: 2, width: 300, height: 300)
        XCTAssertEqual(ActionEngine.outcome(CustomAction(name: "v", kind: .revert), withOriginal), .frame(CGRect(x: 1, y: 2, width: 300, height: 300)))
        XCTAssertTrue(CustomAction(name: ".hidden", kind: .center).hiddenFromMenus)
    }

    func testChains() {
        let chain = CustomAction.starters[1]
        XCTAssertEqual(ActionEngine.steps(chain).count, 2)
        var loops = ChainLoops()
        XCTAssertEqual(loops.next(chain, window: "w1")?.id, "starter.half")
        XCTAssertEqual(loops.next(chain, window: "w1")?.id, "starter.twothirds")
        XCTAssertEqual(loops.next(chain, window: "w2")?.id, "starter.half", "separately for each window")
        XCTAssertEqual(loops.next(chain, window: "w1")?.id, "starter.half", "loops round")
        loops.pick(chain, step: 0, window: "w1")
        XCTAssertEqual(loops.next(chain, window: "w1")?.id, "starter.twothirds", "continues after the picked step")
        var all = chain; all.chainMode = .runAll
        all.children.append(CustomAction(name: "-", kind: .separator))
        XCTAssertEqual(ActionEngine.steps(all).count, 2, "non-moving items skipped")
        XCTAssertEqual(ActionEngine.runAll(all, ctx), CGRect(x: 0, y: 25, width: 960, height: 875), "the last step wins")
        XCTAssertNotNil(ActionEngine.find("starter.third1", in: CustomAction.starters))
        // Decoding a hand-written action fills the rest.
        let d = try? JSONDecoder().decode(CustomAction.self, from: Data(#"{"id":"q","kind":"center"}"#.utf8))
        XCTAssertEqual(d?.centerStyle, .macOS)
    }

    func testGrabMath() {
        let f = CGRect(x: 0, y: 0, width: 300, height: 300)
        XCTAssertEqual(GrabMath.nearestHandle(CGPoint(x: 10, y: 10), in: f), .topLeft)
        XCTAssertEqual(GrabMath.nearestHandle(CGPoint(x: 150, y: 290), in: f), .bottom)
        XCTAssertEqual(GrabMath.nearestHandle(CGPoint(x: 110, y: 150), in: f), .left, "middle goes to the closest edge")
        XCTAssertEqual(GrabMath.Handle.topLeft.opposite, .bottomRight)
        XCTAssertEqual(GrabMath.resize(f, handle: .right, by: CGVector(dx: 50, dy: 0)), CGRect(x: 0, y: 0, width: 350, height: 300))
        XCTAssertEqual(GrabMath.resize(f, handle: .left, by: CGVector(dx: 280, dy: 0)).width, 150, "stops at 150 wide")
        XCTAssertEqual(GrabMath.resize(f, handle: .bottom, by: CGVector(dx: 0, dy: -290)).height, 50, "stops at 50 high")
        XCTAssertEqual(GrabMath.nearestCorner(CGPoint(x: 250, y: 20), in: f), .topRight)
        let r = GrabMath.restored(CGRect(x: 0, y: 0, width: 1000, height: 800), to: CGSize(width: 500, height: 400), pointer: CGPoint(x: 500, y: 10))
        XCTAssertEqual(r.minX, 250, "pointer stays at the same relative spot")
        XCTAssertTrue(GrabMath.geometryText(f).contains("W: 300"))
    }

    func testGridChooser() {
        let a = CGRect(x: 0, y: 0, width: 600, height: 400)
        let c = GridChooser.cell(at: CGPoint(x: 350, y: 390), columns: 6, rows: 4, area: a)
        XCTAssertEqual(c, GridChooser.Cell(3, 3))
        XCTAssertEqual(GridChooser.rect(GridChooser.Cell(0, 0), c, columns: 6, rows: 4, area: a), CGRect(x: 0, y: 0, width: 400, height: 400))
        XCTAssertEqual(GridChooser.step(GridChooser.Cell(0, 0), .left, columns: 6, rows: 4), GridChooser.Cell(0, 0), "stays inside")
        XCTAssertEqual(GridChooser.startCell(.nearWindow, window: CGRect(x: 120, y: 120, width: 50, height: 50), pointer: .zero, columns: 6, rows: 4, area: a), GridChooser.Cell(1, 1))
    }
}

final class ZoneSettingsTests: XCTestCase {
    func testActivation() {
        var s = ZonesSettings()
        XCTAssertFalse(s.zonesShown(held: [], toggled: false), "default: hold ⇧ to show zones")
        XCTAssertTrue(s.zonesShown(held: .shift, toggled: false))
        s.mouseToggle = .right
        XCTAssertTrue(s.zonesShown(held: [], toggled: true), "the mouse button flips it")
        XCTAssertFalse(s.zonesShown(held: .shift, toggled: true))
        s.holdKeyToShow = false
        s.mouseToggle = .off
        XCTAssertTrue(s.zonesShown(held: [], toggled: false), "off: zones on every drag")
        XCTAssertFalse(s.zonesShown(held: .shift, toggled: false), "and the key hides them")
        s.modifierLayouts = [ModifierLayout(modifier: .option, layoutID: "x")]
        XCTAssertTrue(s.zonesShown(held: .option, toggled: false))
        XCTAssertEqual(s.layout(forModifier: .option), "x")
        XCTAssertNil(s.layout(forModifier: [.option, .shift]), "exact keys only")
        XCTAssertEqual(ModifierSet(eventFlags: 0x40000 | 0x100000), [.control, .command])
        XCTAssertEqual(ModifierSet([.control, .command]).display, "⌃⌘")
    }

    func testWarningsAndApps() {
        var g = GrabSettings()
        XCTAssertTrue(g.warnings.isEmpty)
        g.modifier = .option
        XCTAssertFalse(g.warnings.isEmpty)
        g.modifier = [.control, .shift]; g.oppositeEdgeKey = .shift
        XCTAssertTrue(g.warnings.contains { $0.contains("opposite") })
        let list = [AppRef(bundleID: "com.example.notepad", name: "Notepad")]
        XCTAssertTrue(AppRef.matches(list, bundleID: "com.example.notepad", name: nil))
        XCTAssertFalse(AppRef.matches(list, bundleID: "com.example.notepadpp", name: "Notepad++"), "no substring matching")
        let roundTrip = try? JSONDecoder().decode(ZonesSettings.self, from: JSONEncoder().encode(ZonesSettings()))
        XCTAssertEqual(roundTrip, ZonesSettings())
        XCTAssertEqual(ZonesSettings().edgeAction(.left), .placement(.leftHalf))
        XCTAssertEqual(EdgeAction(id: "custom.abc"), .custom("abc"))
        XCTAssertEqual(IndicatorPosition.topCenter.frame(size: CGSize(width: 100, height: 40), in: CGRect(x: 0, y: 0, width: 1000, height: 800)),
                       CGRect(x: 450, y: 24, width: 100, height: 40))
    }
}

final class ZonesCLITests: XCTestCase {
    func testCommands() {
        var lib = ZoneLibrary()
        let ds = [laptop, right]
        var r = ZonesCLI.run("displays", [], library: &lib, displays: ds, spanning: false, pointerDisplay: laptop)
        XCTAssertEqual(r.code, 0)
        XCTAssertTrue(r.output.contains("Built-in") && r.output.contains("2880×1800"))
        r = ZonesCLI.run("apply", ["Columns", "--display", "2"], library: &lib, displays: ds, spanning: false, pointerDisplay: laptop)
        XCTAssertTrue(r.changed && r.output.contains("display 2"))
        XCTAssertEqual(lib.applied["B"], "template.columns")
        r = ZonesCLI.run("apply", ["Rows", "--all"], library: &lib, displays: ds, spanning: false, pointerDisplay: laptop)
        XCTAssertEqual(lib.applied["A"], "template.rows")
        XCTAssertEqual(ZonesCLI.run("apply", ["Rows", "--all", "--display", "1"], library: &lib, displays: ds, spanning: false, pointerDisplay: nil).code, 1)
        let missing = ZonesCLI.run("apply", ["Nope"], library: &lib, displays: ds, spanning: false, pointerDisplay: nil)
        XCTAssertTrue(missing.code == 1 && missing.output.contains("Priority Grid"), "lists the template names")
        let badDisplay = ZonesCLI.run("active", ["--display", "7"], library: &lib, displays: ds, spanning: false, pointerDisplay: nil)
        XCTAssertTrue(badDisplay.code == 1 && badDisplay.output.contains("1 to 2"))
        lib.create(name: "Work", type: .grid, id: "w")
        XCTAssertEqual(ZonesCLI.run("set-key", ["3", "Work"], library: &lib, displays: ds, spanning: false, pointerDisplay: nil).code, 0)
        XCTAssertTrue(ZonesCLI.run("keys", [], library: &lib, displays: ds, spanning: false, pointerDisplay: nil).output.contains("3  Work"))
        XCTAssertEqual(ZonesCLI.run("set-key", ["3", "Rows"], library: &lib, displays: ds, spanning: false, pointerDisplay: nil).code, 1, "templates can't have keys")
        XCTAssertEqual(ZonesCLI.run("set-key", ["10", "Work"], library: &lib, displays: ds, spanning: false, pointerDisplay: nil).code, 1)
        XCTAssertEqual(ZonesCLI.run("remove-key", ["3"], library: &lib, displays: ds, spanning: false, pointerDisplay: nil).code, 0)
        XCTAssertEqual(ZonesCLI.run("remove-key", ["3"], library: &lib, displays: ds, spanning: false, pointerDisplay: nil).code, 1)
        XCTAssertTrue(ZonesCLI.run("layouts", [], library: &lib, displays: ds, spanning: false, pointerDisplay: nil).output.contains("Work"))
        XCTAssertEqual(ZonesCLI.run("bogus", [], library: &lib, displays: ds, spanning: false, pointerDisplay: nil).code, 1)
        XCTAssertEqual(ZonesCLI.run("displays", [], library: &lib, displays: [], spanning: false, pointerDisplay: nil).code, 1, "displays not read in time")
        r = ZonesCLI.run("apply", ["Grid"], library: &lib, displays: ds, spanning: true, pointerDisplay: nil)
        XCTAssertEqual(lib.applied[ZoneLibrary.spanKey], "template.grid")
    }
}

final class ActionTreeTests: XCTestCase {
    func testEditing() {
        var list = CustomAction.starters
        XCTAssertEqual(ActionTree.parent(of: "starter.third1", in: list), "starter.thirds")
        ActionTree.update(&list, "starter.third1") { $0.name = "Middle" }
        XCTAssertEqual(ActionEngine.find("starter.third1", in: list)?.name, "Middle")
        ActionTree.move(&list, "starter.third1", up: true)
        XCTAssertEqual(list[0].children.map(\.id), ["starter.third1", "starter.third0", "starter.third2"])
        let copy = ActionTree.duplicate(&list, "starter.thirds")!
        XCTAssertEqual(list[1].id, copy.id, "the copy follows the original")
        XCTAssertNotEqual(copy.children[0].id, list[0].children[0].id, "the copy has its own ids")
        XCTAssertEqual(ActionTree.remove(&list, "starter.third2")?.id, "starter.third2")
        XCTAssertNil(ActionEngine.find("starter.third2", in: list))
        ActionTree.insert(CustomAction(id: "new", name: "N", kind: .center), into: &list, parent: "starter.thirds")
        XCTAssertEqual(list[0].children.last?.id, "new")
        ActionTree.wrapInFolder(&list, "starter.center", folderName: "Box")
        XCTAssertEqual(ActionTree.parent(of: "starter.center", in: list).flatMap { p in ActionEngine.find(p, in: list)?.name }, "Box")
        XCTAssertEqual(ActionEngine.flatten(list).filter { $0.id == "starter.center" }.count, 1, "moved, not copied")
        var collapsed = list
        ActionTree.update(&collapsed, "starter.thirds") { $0.collapsed = true }
        XCTAssertLessThan(ActionTree.rows(collapsed).count, ActionTree.rows(list).count)
    }
}
