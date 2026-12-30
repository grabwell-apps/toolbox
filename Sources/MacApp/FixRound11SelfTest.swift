import AppKit
import ToolboxCore

/// Fix round 11 (Sidedesk run 10, a starved desk: BUG 42 with "didn't answer in time", BUG 50 with "0 apps"): the
/// app-side checks. Fake windows and events only; nothing on the Mac moves and no app is asked.
extension SelfTest {
    static func fixRound11Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        pressedWindowLookChecks(model, tools.zones)
        System.resetRecorded()
    }

    // BUG 42: the drag finds its window through the app the window server had under the press, even when the lookup
    // at a point gets no answer.
    static func pressedWindowLookChecks(_ model: AppModel, _ tool: ZonesTool) {
        let wasActive = tool.active
        System.stubPermissions[.accessibility] = .granted
        model.settings.enabled["zones/drag"] = true
        model.settings.paused = false
        if !tool.active { _ = model.setEnabled("zones", true) }
        defer {
            tool.drag.cancel(); System.stubUnderPointer = nil; System.stubAppWindow = nil; System.stubTargetMisses = 0
            if !wasActive { _ = model.setEnabled("zones", false) }
        }
        tool.refreshDisplays()
        guard let d = tool.displays.first, let target = tool.zoneRects(d).first else { return check(false, "BUG 42 (round 11): zones") }
        let flags: CGEventFlags = tool.settings.zonesShown(held: [], toggled: false) ? [] : .maskShift
        let start = CGRect(x: target.maxX + 200, y: d.visibleFrame.minY + 100, width: 500, height: 400)
        let press = CGPoint(x: start.minX + 150, y: start.minY + 10)
        let w = FakeWindow(key: "busy11", app: "Finder", bundleID: "com.apple.finder", title: "Folder", frame: start)
        System.stubUnderPointer = w            // gives the window server's bounds at the press
        System.stubAppWindow = w               // the app's own answer
        System.stubTargetMisses = 99           // the lookup at a point never answers
        System.resetRecorded()
        func send(_ t: CGEventType, _ p: CGPoint, _ f: CGEventFlags = []) {
            let e = CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)
            e?.flags = f
            if let e { _ = tool.drag.handle(t, e) }
        }
        send(.leftMouseDown, press)
        send(.leftMouseDragged, CGPoint(x: press.x - 5, y: press.y))
        check(tool.drag.window === w && !System.recorded.contains("look under pointer"),
              "BUG 42 (round 11): the dragged window is found through its app when the lookup at a point doesn't answer")
        let drop = CGPoint(x: target.midX, y: target.midY)
        w.frame = start.offsetBy(dx: drop.x - press.x, dy: drop.y - press.y)
        send(.leftMouseUp, drop, flags)
        check(tool.zoned[w.key] != nil, "BUG 42 (round 11): and the drop lands in the zone")
        tool.zoned[w.key] = nil
    }
}
