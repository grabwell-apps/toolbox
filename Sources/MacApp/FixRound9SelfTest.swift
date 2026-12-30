import AppKit
import ToolboxCore

/// Fix round 9 (Sidedesk run 8: BUG 42 still, BUG 48, BUG 49, the BUG 40 slip): the app-side checks. Fake windows,
/// stand-in displays and events handed to the drag handler only; nothing on the Mac moves.
extension SelfTest {
    static func fixRound9Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        dragFactsChecks(model, tools.zones)
        refitChecks(model, tools.zones)
        workspaceNoticeChecks(tools.workspaces)
        check(System.bringToFrontRetries.count >= 3 && (System.bringToFrontRetries.max() ?? 0) >= 1,
              "BUG 40: a window asked to the front asks again for about a second if macOS dropped the activation")
        System.resetRecorded()
    }

    private static func ev(_ type: CGEventType, _ p: CGPoint) -> CGEvent? {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
    }

    // BUG 42: a read that times out is "don't know yet", the facts are read once per drag, and the drop's own checks
    // wait for the placing step.
    static func dragFactsChecks(_ model: AppModel, _ tool: ZonesTool) {
        let wasActive = tool.active
        System.stubPermissions[.accessibility] = .granted
        model.settings.enabled["zones/drag"] = true
        model.settings.paused = false
        if !tool.active { _ = model.setEnabled("zones", true) }
        defer { System.stubTargetMisses = 0; tool.drag.cancel(); if !wasActive { _ = model.setEnabled("zones", false) } }
        let w = FakeWindow(key: "slow9", app: "Finder", bundleID: "com.apple.finder", title: "Folder", frame: CGRect(x: 100, y: 100, width: 600, height: 400))
        System.stubUnderPointer = w
        System.stubTargetMisses = 0
        w.factsMisses = 2
        System.resetRecorded()
        if let down = ev(.leftMouseDown, CGPoint(x: 300, y: 110)) { _ = tool.drag.handle(.leftMouseDown, down) }
        for i in 1...4 {
            Thread.sleep(forTimeInterval: 0.06)
            if let e = ev(.leftMouseDragged, CGPoint(x: 300 + Double(i) * 20, y: 110)) { _ = tool.drag.handle(.leftMouseDragged, e) }
        }
        let looks = System.recorded.filter { $0 == "look under pointer" }.count
        check(looks == 3 && tool.drag.window === w && tool.drag.facts?.isStandard == true,
              "BUG 42: a window whose details time out twice is looked at again, not refused (\(looks) looks)")
        if let up = ev(.leftMouseUp, CGPoint(x: 380, y: 110)) { _ = tool.drag.handle(.leftMouseUp, up) }

        // During the drag the facts read at the start count, not a read that times out later.
        guard let d = tool.displays.first else { return check(false, "BUG 42: displays") }
        let rects = tool.zoneRects(d)
        let flags: CGEventFlags = tool.settings.zonesShown(held: [], toggled: false) ? [] : .maskShift
        w.frame = CGRect(x: 100, y: 100, width: 600, height: 400)
        tool.drag.simulate(press: CGPoint(x: 300, y: 110), window: w)
        w.subrole = ""          // what a timed-out read gives
        w.canMove = false
        tool.drag.simulateMove(to: CGPoint(x: rects[0].midX, y: rects[0].midY), flags: flags)
        check(tool.overlays.isShowing && tool.drag.hit != nil, "BUG 42: a slow answer in the middle of a drag doesn't hide the zones")
        w.subrole = "AXStandardWindow"; w.canMove = true
        w.isAlive = false
        let before = w.frame
        tool.drag.simulateDrop()
        check(w.frame == before, "BUG 42: a window closed during the drag isn't placed (checked when placing)")
        w.isAlive = true
        tool.overlays.hideAll()
    }

    // BUG 49: zoned windows move back only on a real display change, and not when moved since by anything else.
    static func refitChecks(_ model: AppModel, _ tool: ZonesTool) {
        let wasActive = tool.active
        if !tool.active { _ = model.setEnabled("zones", true) }
        let keep = tool.settings.keepInZonesOnDisplayChange
        tool.update { $0.keepInZonesOnDisplayChange = true }
        let oldDisplays = System.stubDisplays
        defer {
            System.stubDisplays = oldDisplays
            tool.refreshDisplays()
            tool.update { $0.keepInZonesOnDisplayChange = keep }
            if !wasActive { _ = model.setEnabled("zones", false) }
        }
        tool.refreshDisplays()
        guard let d = tool.displays.first else { return check(false, "BUG 49: displays") }
        let zr = tool.zoneRects(d)
        let w = FakeWindow(key: "edit49", app: "TextEdit", bundleID: "com.apple.TextEdit", title: "Untitled", frame: CGRect(x: 10, y: 40, width: 500, height: 400))
        tool.place(w, zr[0], zone: (d, [0]))
        let leftHalf = CGRect(x: d.visibleFrame.minX, y: d.visibleFrame.minY, width: d.visibleFrame.width / 2, height: d.visibleFrame.height)
        w.frame = leftHalf      // moved by something else (macOS tiling, by hand)
        tool.displaysChanged()
        check(w.frame == leftHalf && tool.zoned[w.key] != nil, "BUG 49: a display “change” with the same displays moves nothing")
        System.stubDisplays = [DisplayInfo(key: d.key, number: 1, name: d.name, frame: d.frame,
                                           visibleFrame: d.visibleFrame.insetBy(dx: 0, dy: 20), scale: d.scale)]
        tool.displaysChanged()
        check(w.frame == leftHalf && tool.zoned[w.key] == nil, "BUG 49: a window moved since it was zoned is left where it is and forgotten")
        let v = FakeWindow(key: "stay49", title: "Zoned", frame: CGRect(x: 10, y: 40, width: 500, height: 400))
        tool.place(v, tool.zoneRects(tool.displays[0])[1], zone: (tool.displays[0], [1]))
        System.stubDisplays = oldDisplays
        tool.displaysChanged()
        check(v.frame == tool.zoneRects(tool.displays[0])[1], "BUG 49: a window still where it was zoned follows its zone on a real change")
        tool.zoned[v.key] = nil
    }

    // BUG 48 and the "1 windows" wording.
    static func workspaceNoticeChecks(_ tool: WorkspacesTool) {
        let ws = Workspace(name: "Temp48")
        tool.change { $0.save(ws) }
        tool.report(Lf(L("Saved “%@”."), ws.name))
        tool.editor.edit(ws.id)
        System.stubAnswers["workspaces-delete"] = 0
        tool.editor.delete()
        check(tool.library.workspace(ws.id) == nil && tool.status == Lf(L("Deleted “%@”."), "Temp48"),
              "BUG 48: deleting a workspace replaces the “Saved …” notice (\(tool.status))")
        tool.editor.close()
        let one = RestoreReport(date: Date(), reason: "System Settings opened", placed: 1, adapted: 0, unplaced: [], notFound: [])
        let two = RestoreReport(date: Date(), reason: "System Settings opened", placed: 2, adapted: 0, unplaced: [], notFound: [])
        check(one.summary == "System Settings opened: 1 window put back." && two.summary == "System Settings opened: 2 windows put back.",
              "BUG 49 note: “1 window put back”, not “1 windows”")
    }
}
