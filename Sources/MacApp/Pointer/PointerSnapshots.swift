import AppKit
import SwiftUI
import ToolboxCore

extension Snapshot {
    /// Keep Awake and Pointer Tools, drawn off screen: their Settings pages, the pointer overlays (each effect on a
    /// grey backdrop at laptop size) and the Pointer Jump map.
    static func everydaySnapshots(_ awake: AwakeTool, _ pointer: PointerTool, model: AppModel, c: AppController,
                                  save: (AnyView, String, CGFloat, CGFloat?) -> Void, write: (NSBitmapImageRep, String) -> Void) {
        // Keep Awake with a session and a rule, so the page shows its live parts.
        awake.update { s in
            var r = AwakeRule(id: "snap", kind: .schedule)
            r.keepScreenOn = true
            var a = AwakeRule(id: "snap-app", kind: .appRunning)
            a.app = AppRef(bundleID: "com.apple.Keynote", name: "Keynote")
            var j = AwakeRule(id: "snap-joined", kind: .ipAddress)
            j.addresses = "192.168.1.0/24, 10.0.0.5-20"
            j.also = [AwakeRule(id: "snap-vpn", kind: .vpn), AwakeRule(id: "snap-idle", kind: .idle)]
            j.also[0].reverse = true
            j.screenSaverMinutes = 5
            s.rules = [r, a, j]
            s.keepDrivesAwake = true
            s.drives = ["/Volumes/Backup"]
            s.moveCursor = true
        }
        awake.startPreset(5400, notify: false)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("awake")!, wide: true).padding(24)), "page-awake-wide-full", 900, nil)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("awake")!, wide: false).padding(24)), "page-awake-narrow-full", 480, nil)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("pointer")!, wide: true).padding(24)), "page-pointer-wide-full", 900, nil)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("pointer")!, wide: false).padding(24)), "page-pointer-narrow-full", 480, nil)

        // Overlays: one display at laptop size.
        let display = System.displays().first!
        let p = CGPoint(x: 700, y: 430)
        func overlay(_ name: String, _ build: (inout PointerEffects, inout PointerSettings) -> TimeInterval) {
            var e = PointerEffects(pointer: p)
            var s = PointerSettings()
            let now = build(&e, &s)
            let v = PointerCanvas(frame: CGRect(origin: .zero, size: display.frame.size))
            v.display = display.frame
            v.shapes = PointerScene.shapes(e, s, display: display.frame, now: now, reduceMotion: false)
            if let rep = v.image(backdrop: NSColor(white: 0.85, alpha: 1)) { write(rep, name) }
        }
        overlay("pointer-find-start") { e, _ in e.findStarted = 0; return 0.05 }
        overlay("pointer-find-end") { e, _ in e.findStarted = 0; return 1 }
        overlay("pointer-highlighter-ripple") { e, _ in
            e.highlighterOn = true
            e.marks = [ClickMark(point: p, secondary: false, down: 0.8), ClickMark(point: CGPoint(x: 400, y: 300), secondary: true, down: 0.9)]
            return 1
        }
        overlay("pointer-highlighter-circle") { e, s in
            s.highlighter.style = .circle
            s.highlighter.alwaysColor = "#FFFF0060"
            e.highlighterOn = true
            e.marks = [ClickMark(point: CGPoint(x: 400, y: 300), secondary: false, down: 0.5, up: 0.7)]
            return 1
        }
        overlay("pointer-halo") { e, s in s.halo.border = .dashed; s.halo.glow = true; e.haloOn = true; return 1 }
        overlay("pointer-spotlight") { e, _ in e.spotlightOn = true; return 1 }
        overlay("pointer-crosshairs") { e, _ in e.crosshairsOn = true; return 1 }
        overlay("pointer-gliding") { e, _ in
            var g = GlidingCursor(area: display.frame)
            _ = g.press(); g.tick(2, speed: 25, slowSpeed: 5); _ = g.press(); _ = g.press(); g.tick(1.5, speed: 25, slowSpeed: 5)
            e.gliding = g
            return 1
        }

        // Pointer Jump with two displays side by side (numbered screens, as without Screen Recording).
        let saved = System.stubDisplays
        System.stubDisplays.append(DisplayInfo(key: "test-second", number: 2, name: "Studio Display", frame: CGRect(x: 1440, y: -200, width: 2560, height: 1440),
                                               visibleFrame: CGRect(x: 1440, y: -200, width: 2560, height: 1440)))
        model.settings.enabled["pointer"] = true
        model.settings.enabled["pointer/jump"] = true
        c.syncTools()
        for style in JumpStyle.allCases {
            pointer.update { $0.jump.style = style }
            pointer.jump.open()
            if let l = pointer.jump.layout {
                save(AnyView(PointerJumpView(controller: pointer.jump, look: pointer.settings.jump.look)), "pointer-jump-\(style.rawValue)", l.size.width, l.size.height)
            }
            pointer.jump.close()
        }
        System.stubDisplays = saved
    }
}
