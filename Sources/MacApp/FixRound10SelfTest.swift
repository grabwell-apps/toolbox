import AppKit
import ToolboxCore

/// Fix round 10 (Sidedesk run 9: BUG 42 still, BUG 50): the app-side checks. Fake windows and events handed to the
/// drag handler only; nothing on the Mac moves and no app is asked.
extension SelfTest {
    static func fixRound10Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        quickDropChecks(model, tools.zones)
        slowAppCaptureChecks(tools.workspaces)
        check(Lf(L("Renamed %d items."), 1) == "Renamed 1 item." && Lf(L("Undo Last Rename (%d items)"), 1) == "Undo Last Rename (1 item)",
              "BUG 51: a count of one takes the singular")
        check(singularCounts("21 items, 1.5 files, 3 folders") == "21 items, 1.5 files, 3 folders"
              && singularCounts("1 items and 1 patterns hidden; 11 until quit") == "1 item and 1 pattern hidden; 11 until quit",
              "BUG 51: other counts keep their plural")
        MemoryWatch.resetForSelfTest(100 << 20)
        let quiet = MemoryWatch.line(peak: 300 << 20, now: 200 << 20, after: "x")
        let loud = MemoryWatch.line(peak: 400 << 20, now: 380 << 20, after: "File Search loading → ready")
        let again = MemoryWatch.line(peak: 500 << 20, now: 380 << 20, after: "a minute went by")
        check(quiet == nil && loud == "Memory: peak 400 MB, now 380 MB (after: File Search loading → ready)" && again == nil,
              "run 9 memory note: the log notes the memory peak each time it grows by another 256 MB, with what ran just before")
        MemoryWatch.resetForSelfTest()
        System.resetRecorded()
    }

    private static func ev10(_ type: CGEventType, _ p: CGPoint, _ flags: CGEventFlags = []) -> CGEvent? {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
        e?.flags = flags
        return e
    }

    // BUG 42: a quick drag whose move is only seen after the button comes up still lands in the zone, and a slow
    // answer that comes after the window moved still counts as a move (the press-time place is the start).
    static func quickDropChecks(_ model: AppModel, _ tool: ZonesTool) {
        let wasActive = tool.active
        System.stubPermissions[.accessibility] = .granted
        model.settings.enabled["zones/drag"] = true
        model.settings.paused = false
        if !tool.active { _ = model.setEnabled("zones", true) }
        defer { tool.drag.cancel(); System.stubUnderPointer = nil; if !wasActive { _ = model.setEnabled("zones", false) } }
        tool.refreshDisplays()
        guard let d = tool.displays.first else { return check(false, "BUG 42 (round 10): displays") }
        let rects = tool.zoneRects(d)
        guard let target = rects.first else { return check(false, "BUG 42 (round 10): zones") }
        let flags: CGEventFlags = tool.settings.zonesShown(held: [], toggled: false) ? [] : .maskShift
        let start = CGRect(x: target.maxX + 200, y: d.visibleFrame.minY + 100, width: 500, height: 400)
        let press = CGPoint(x: start.minX + 150, y: start.minY + 10)
        let drop = CGPoint(x: target.midX, y: target.midY)

        // 1. The move is seen only after the button is up.
        let w = FakeWindow(key: "quick10", app: "Finder", bundleID: "com.apple.finder", title: "Folder", frame: start)
        System.stubUnderPointer = w
        if let e = ev10(.leftMouseDown, press) { _ = tool.drag.handle(.leftMouseDown, e) }
        if let e = ev10(.leftMouseDragged, CGPoint(x: press.x - 5, y: press.y)) { _ = tool.drag.handle(.leftMouseDragged, e) }
        check(!tool.drag.isDragging, "BUG 42 (round 10): before the window moves the drag isn't a move yet")
        w.frame = start.offsetBy(dx: drop.x - press.x, dy: drop.y - press.y)     // the app moved it meanwhile
        if let e = ev10(.leftMouseUp, drop, flags) { _ = tool.drag.handle(.leftMouseUp, e) }
        check(tool.zoned[w.key] != nil && w.frame.map { abs($0.minX - target.minX) < 2 && abs($0.width - target.width) < 2 } == true,
              "BUG 42 (round 10): a quick drag confirmed only after the drop still lands in the zone under the pointer")
        tool.zoned[w.key] = nil

        // 2. The details answer after the window has already moved: the press-time place is the start.
        tool.drag.cancel()
        let v = FakeWindow(key: "late10", app: "Finder", bundleID: "com.apple.finder", title: "Folder", frame: start)
        System.stubUnderPointer = v
        if let e = ev10(.leftMouseDown, press) { _ = tool.drag.handle(.leftMouseDown, e) }
        v.frame = start.offsetBy(dx: -120, dy: 30)
        if let e = ev10(.leftMouseDragged, CGPoint(x: press.x - 120, y: press.y + 30), flags) { _ = tool.drag.handle(.leftMouseDragged, e) }
        check(tool.drag.isDragging, "BUG 42 (round 10): a window read only after it moved still counts as moving")
        tool.drag.cancel()

        // 3. A click, and a drag inside a window that doesn't move it (selecting text), never place anything.
        let u = FakeWindow(key: "still10", app: "TextEdit", bundleID: "com.apple.TextEdit", title: "Untitled", frame: start)
        System.stubUnderPointer = u
        if let e = ev10(.leftMouseDown, press) { _ = tool.drag.handle(.leftMouseDown, e) }
        if let e = ev10(.leftMouseUp, press, flags) { _ = tool.drag.handle(.leftMouseUp, e) }
        if let e = ev10(.leftMouseDown, press) { _ = tool.drag.handle(.leftMouseDown, e) }
        if let e = ev10(.leftMouseDragged, CGPoint(x: press.x + 40, y: press.y + 40)) { _ = tool.drag.handle(.leftMouseDragged, e) }
        if let e = ev10(.leftMouseUp, drop, flags) { _ = tool.drag.handle(.leftMouseUp, e) }
        check(u.frame == start && tool.zoned[u.key] == nil, "BUG 42 (round 10): a click or a text selection drag moves no window")
    }

    // BUG 50: an app that doesn't answer in time is named in the capture, not silently left out.
    static func slowAppCaptureChecks(_ tool: WorkspacesTool) {
        let keepWindows = System.stubWindows
        defer { System.stubWindows = keepWindows; System.stubSlowApps = [] }
        let a = FakeWindow(key: "cap50a", app: "TextEdit", bundleID: "com.apple.TextEdit", title: "Untitled", frame: CGRect(x: 40, y: 80, width: 500, height: 400))
        let b = FakeWindow(key: "cap50b", app: "Finder", bundleID: "com.apple.finder", title: "Folder", frame: CGRect(x: 600, y: 80, width: 500, height: 400))
        System.stubWindows = [a, b]
        System.stubSlowApps = ["Finder"]
        let r = tool.captureNow(includeMinimized: true, patient: true)
        check(r.set.windows.map(\.appName) == ["TextEdit"] && r.skipped.contains { $0.appName == "Finder" && $0.reason == L("didn't answer in time") },
              "BUG 50: a capture names an app that didn't answer in time (\(r.skipped.map(\.appName)))")
        System.stubSlowApps = []
        let r2 = tool.captureNow(includeMinimized: true, patient: true)
        check(r2.set.windows.count == 2 && r2.skipped.isEmpty, "BUG 50: with every app answering, every window is recorded")
    }
}
