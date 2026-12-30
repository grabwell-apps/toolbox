import AppKit
import SwiftUI
import ToolboxCore

/// Fix round 15 (the minor bugs left at convergence: BUG 55, 56, 59, 60): the app-side checks. Nothing on the Mac
/// changes; the zoom works on a stand-in screen picture.
extension SelfTest {
    static func fixRound15Checks(_ model: AppModel, _ c: AppController, _ tools: Tools.Registered, _ sc: Scratch) {
        // BUG 55: after Zoom In, a press that drags draws at once; a plain click only switches to drawing.
        let p = tools.presenter, s = p.draw
        System.stubPermissions[.screenRecording] = .granted
        if s.mode != .idle { s.close() }
        p.perform("presenter.zoom")
        s.mouseDown(CGPoint(x: 200, y: 200), mods: [], tab: false, secondary: false)
        s.mouseDragged(CGPoint(x: 320, y: 260), shift: false)
        s.mouseUp(CGPoint(x: 320, y: 260))
        check(s.mode == .drawing && s.board.items.count == 1, "BUG 55: the first stroke after Zoom In is drawn (\(s.board.items.count) items)")
        s.close()
        p.perform("presenter.zoom")
        s.mouseDown(CGPoint(x: 200, y: 200), mods: [], tab: false, secondary: false)
        s.mouseUp(CGPoint(x: 200, y: 200))
        check(s.mode == .drawing && s.board.items.isEmpty, "BUG 55: a plain click after Zoom In leaves no dot (\(s.board.items.count) items)")
        s.close()

        // BUG 60: one spotlight item in the whole menu.
        let wasPointer = model.settings.enabled["pointer"]
        model.settings.enabled["pointer"] = true
        c.syncTools()
        let items = model.activeModules.flatMap { $0.menuItems() }.map(\.title)
        check(items.filter { $0.contains("Spotlight") }.count == 1, "BUG 60: the spotlight shows once in the menu (\(items.filter { $0.contains("Spotlight") }))")
        model.settings.enabled["pointer"] = wasPointer
        c.syncTools()

        // BUG 59: a resizable tool window takes only its minimum from the content, not its size.
        let w = c.windows.show("round15-probe", title: "Probe", size: CGSize(width: 700, height: 500), min: CGSize(width: 300, height: 200)) {
            Text("tall").frame(idealHeight: 5000)
        }
        w.contentView?.layoutSubtreeIfNeeded()
        check(w.frame.height < 1500,
              "BUG 59: a window doesn't grow to its content's ideal size (\(Int(w.frame.height)) high)")
        c.windows.forget("round15-probe")
        System.resetRecorded()
    }
}

extension SelfTest {
    /// Fix round 17 (run 16, BUG 63): a press on one of our own windows never asks Accessibility about it.
    static func fixRound17Checks(_ model: AppModel, _ tools: Tools.Registered) {
        System.resetRecorded()
        System.stubOwnWindowOnTop = true
        defer { System.stubOwnWindowOnTop = false }
        check(System.target(at: CGPoint(x: 100, y: 100)) == nil && !System.recorded.contains("look under pointer"),
              "BUG 63: no lookup under the pointer over our own window")
        check(System.windowBounds(at: CGPoint(x: 100, y: 100)) == nil, "BUG 63: our own window isn't taken for the window under the press")
        System.resetRecorded()
    }
}
