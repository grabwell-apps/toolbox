import AppKit
import Combine
import ToolboxCore

/// Fix round 8 (Sidedesk run 7: BUG 42–47): the app-side checks. Fake windows, events that are only handed to the
/// drag handler (never posted), stub screen pictures and a cancelled save step; nothing is captured or written.
extension SelfTest {
    static func fixRound8Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        slowWindowLookupChecks(model, tools.zones)
        pinCountChecks(model, tools.zones)
        overlayLayerChecks()
        grantHintChecks(model, c)
        zoomSaveAndAreaChecks(model, tools.presenter)
        System.resetRecorded()
    }

    private static func mouse(_ type: CGEventType, _ p: CGPoint) -> CGEvent? {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
    }

    // BUG 42: a window lookup that misses the time limit (Finder) is tried again during the drag.
    static func slowWindowLookupChecks(_ model: AppModel, _ tool: ZonesTool) {
        let wasActive = tool.active
        System.stubPermissions[.accessibility] = .granted
        model.settings.enabled["zones/drag"] = true
        model.settings.paused = false
        if !tool.active { _ = model.setEnabled("zones", true) }
        let w = FakeWindow(key: "slow1", app: "Finder", bundleID: "com.apple.finder", title: "Folder", frame: CGRect(x: 100, y: 100, width: 600, height: 400))
        System.stubUnderPointer = w
        func drag(misses: Int, steps: Int) -> Int {
            System.stubTargetMisses = misses
            System.resetRecorded()
            guard let down = mouse(.leftMouseDown, CGPoint(x: 300, y: 110)) else { return -1 }
            _ = tool.drag.handle(.leftMouseDown, down)
            for i in 1...steps {
                Thread.sleep(forTimeInterval: 0.06)
                let p = CGPoint(x: 300 + Double(i) * 20, y: 110 + Double(i) * 10)
                if let e = mouse(.leftMouseDragged, p) { _ = tool.drag.handle(.leftMouseDragged, e) }
            }
            return System.recorded.filter { $0 == "look under pointer" }.count
        }
        let looks = drag(misses: 2, steps: 4)
        check(looks == 3 && tool.drag.window === w, "BUG 42: two missed lookups, the third finds the window and the drag goes on (\(looks) looks)")
        if let up = mouse(.leftMouseUp, CGPoint(x: 380, y: 150)) { _ = tool.drag.handle(.leftMouseUp, up) }
        let none = drag(misses: 20, steps: 6)
        check(none == ZoneDragController.maxLooks && tool.drag.window == nil, "BUG 42: it stops trying after \(ZoneDragController.maxLooks) looks (\(none))")
        if let up = mouse(.leftMouseUp, CGPoint(x: 400, y: 170)) { _ = tool.drag.handle(.leftMouseUp, up) }
        let fast = drag(misses: 0, steps: 3)
        check(fast == 1 && tool.drag.window === w, "BUG 42: an app that answers at once is looked at only once (\(fast))")
        if let up = mouse(.leftMouseUp, CGPoint(x: 360, y: 140)) { _ = tool.drag.handle(.leftMouseUp, up) }
        System.stubTargetMisses = 0
        tool.drag.cancel()
        if !wasActive { _ = model.setEnabled("zones", false) }
    }

    // BUG 43: the page follows the pinned count as it changes.
    static func pinCountChecks(_ model: AppModel, _ tool: ZonesTool) {
        let wasActive = tool.active
        model.settings.enabled["zones/pin"] = true
        if !tool.active { _ = model.setEnabled("zones", true) }
        let w = FakeWindow(key: "pin8", title: "Notes", frame: CGRect(x: 100, y: 100, width: 400, height: 300))
        System.stubFocused = w
        System.stubWindows = [w]
        var changes = 0
        let sub = tool.objectWillChange.sink { _ in changes += 1 }
        tool.perform("zones.pin")
        let afterPin = changes
        tool.perform("zones.pin")
        check(afterPin > 0 && changes > afterPin && tool.pins.pinned.isEmpty, "BUG 43: pinning and unpinning tell the Window Zones page, so “1 pinned now” goes at once")
        sub.cancel()
        tool.pins.unpinAll()
        if !wasActive { _ = model.setEnabled("zones", false) }
    }

    // BUG 41 (Input Monitoring part): after Grant…, a row still not granted says how to add the app with +.
    static func grantHintChecks(_ model: AppModel, _ c: AppController) {
        System.stubPermissions[.inputMonitoring] = .notGranted
        model.refreshPermissions()
        model.grantPressed = []
        check(PermissionRow.addByHandHint(.inputMonitoring, status: model.status(.inputMonitoring), pressed: model.grantPressed) == nil,
              "BUG 41: no hint before Grant… is pressed")
        System.resetRecorded()
        c.grant(.inputMonitoring)
        let hint = PermissionRow.addByHandHint(.inputMonitoring, status: model.status(.inputMonitoring), pressed: model.grantPressed)
        check(System.didRecord("request inputMonitoring") && hint?.contains("+") == true, "BUG 41: after Grant… the Input Monitoring row says how to add the app with +")
        check(PermissionRow.addByHandHint(.inputMonitoring, status: .granted, pressed: model.grantPressed) == nil
              && PermissionRow.addByHandHint(.notifications, status: .notGranted, pressed: [.notifications]) == nil,
              "BUG 41: no hint once granted, nor for lists without +")
        model.grantPressed = []
    }

    // BUG 45, BUG 46: screen pictures leave out only our overlays, not our ordinary windows.
    static func overlayLayerChecks() {
        let left = [NSWindow.Level.popUpMenu, .screenSaver].allSatisfy { System.isOverlayLayer($0.rawValue) }
        let kept = [NSWindow.Level.normal, .floating, .statusBar, .modalPanel].allSatisfy { !System.isOverlayLayer($0.rawValue) }
        check(left, "BUG 45: the Pointer Jump panel (pop-up menu level) and the screen covers are left out of pictures")
        check(kept, "BUG 46: Settings and our other windows (normal, floating, menu bar, dialogs) stay in the zoom picture")
    }

    // BUG 44: ⌘S in zoom brings the save step in front; BUG 47: the view holds still while an area is chosen.
    static func zoomSaveAndAreaChecks(_ model: AppModel, _ tool: PresenterTool) {
        let s = tool.draw
        if s.isActive { s.close() }
        let wasActive = tool.active
        let savedPermissions = System.stubPermissions
        defer {
            System.stubPermissions = savedPermissions
            if !wasActive { _ = model.setEnabled("presenter", false) }
        }
        System.stubPermissions[.screenRecording] = .granted
        System.stubPermissions[.inputMonitoring] = .granted
        model.settings.enabled["presenter/zoom"] = true
        model.settings.paused = false
        if !tool.active { _ = model.setEnabled("presenter", true) }
        let anim = tool.settings.zoom.animate
        tool.update { $0.zoom.animate = false }
        defer { tool.update { $0.zoom.animate = anim } }
        System.resetRecorded()
        _ = try? tool.run("zoom", arguments: ["3"])
        guard s.mode == .zoom, let panel = s.panel else { return check(false, "fix round 8: zoom starts for the checks (\(s.mode), active \(tool.active))") }
        System.stubSaveURL = nil
        System.resetRecorded()
        s.savePicture()
        check(System.didRecord("save step above zoom true") && System.didRecord("save panel "),
              "BUG 44: while the save step is open the zoom picture sits below it")
        check(panel.level == .screenSaver && s.mode == .zoom, "BUG 44: after the save step the zoom is back on top and still zoomed")

        s.pointerMoved(CGPoint(x: 300, y: 300))
        let before = s.canvas?.source
        s.startCrop(save: false)
        s.pointerMoved(CGPoint(x: 1200, y: 800))
        check(s.canvas?.source == before, "BUG 47: after ⇧⌘C the view holds still while you move to the area")
        s.mouseDown(CGPoint(x: 200, y: 350), mods: [], tab: false, secondary: false)
        s.mouseDragged(CGPoint(x: 600, y: 500), shift: false)
        check(s.canvas?.source == before && s.canvas?.cropRect == CGRect(x: 200, y: 350, width: 400, height: 150),
              "BUG 47: dragging the area doesn't pan, and the box is the one dragged")
        s.mouseUp(CGPoint(x: 600, y: 500))
        check(s.lastMessage == L("Copied the area to the clipboard"), "BUG 47: the area is copied")
        s.pointerMoved(CGPoint(x: 1200, y: 800))
        check(s.canvas?.source != before, "BUG 47: once the area is taken, moving the pointer pans again")
        s.close()
    }
}
