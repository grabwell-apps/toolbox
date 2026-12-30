import AppKit
import SwiftUI
import ToolboxCore

extension Snapshot {
    /// Presenter Tools drawn off screen: the Settings page, the keystroke overlay in each style, the drawing layer
    /// (live, on a still picture, zoomed, with the key list), and the break timer, at laptop and small display sizes.
    static func presenterSnapshots(_ tool: PresenterTool, model: AppModel, c: AppController, save: (AnyView, String, CGFloat, CGFloat?) -> Void,
                                   settings: (String, String, CGFloat, CGFloat) -> Void, write: (NSBitmapImageRep, String) -> Void) {
        model.settings.enabled["presenter"] = true
        c.syncTools()
        tool.status = L("Zoom needs Screen Recording to take a still picture of the screen. Allow it under Presenter Tools › Permissions, then try again.")
        settings("presenter", "settings-presenter-laptop", 1100, 720)
        settings("presenter", "settings-presenter-min", 480, 480)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("presenter")!, wide: true).padding(24)), "page-presenter-wide-full", 900, nil)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("presenter")!, wide: false).padding(24)), "page-presenter-narrow-full", 480, nil)
        tool.update { $0.keys.style = .heldKeys; $0.breakTimer.playSound = true; $0.breakTimer.background = .image; $0.draw.autoErase = .afterSeconds }
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("presenter")!, wide: false).padding(24)), "page-presenter-narrow-options-full", 480, nil)
        tool.resetSettings()
        tool.status = ""

        // Keystroke overlay: each style, on a grey backdrop.
        func keys(_ name: String, _ style: KeyStyle, _ bubbles: [KeystrokeFrame.Bubble], _ change: (inout KeystrokeSettings) -> Void = { _ in }) {
            let v = KeystrokeView()
            var s = KeystrokeSettings()
            change(&s)
            v.settings = s
            v.frameData = KeystrokeFrame(bubbles: bubbles, style: style)
            let (_, size) = v.layout()
            v.frame = CGRect(x: 0, y: 0, width: size.width + 40, height: size.height + 40)
            let host = NSView(frame: v.frame)
            v.frame = CGRect(x: 20, y: 20, width: size.width, height: size.height)
            host.addSubview(v)
            if let rep = v.image(backdrop: NSColor(white: 0.85, alpha: 1)) { write(rep, name) }
        }
        keys("presenter-keys-bubbles", .bubbles, [.init(text: "⌘C", alpha: 1, note: false), .init(text: "hello world", alpha: 1, note: false),
                                                  .init(text: "⇧⌘Z", alpha: 0.5, note: false)])
        keys("presenter-keys-note", .bubbles, [.init(text: L("Keystrokes need Input Monitoring: see Presenter Tools in Grabwell Toolbox Settings"), alpha: 1, note: true),
                                               .init(text: L("Password field: keys hidden"), alpha: 1, note: true)])
        keys("presenter-keys-line", .singleLine, [.init(text: "git commit ⌘S ⌥⌘← ↩", alpha: 1, note: false)])
        keys("presenter-keys-held", .heldKeys, [.init(text: "⇧⌘Z", alpha: 1, note: false)])
        keys("presenter-keys-big", .bubbles, [.init(text: "⌃⌥⌘K", alpha: 1, note: false)]) { $0.fontSize = 48; $0.bubbleColor = "#2F7BFFE6" }

        // Drawing layer at a laptop size and a small display.
        for (suffix, size) in [("laptop", CGSize(width: 1440, height: 900)), ("small", CGSize(width: 1024, height: 640))] {
            func canvas(_ name: String, still: Bool, _ build: (DrawCanvas) -> Void) {
                let cv = DrawCanvas(frame: CGRect(origin: .zero, size: size))
                if still { cv.background = System.testPicture(size) }
                build(cv)
                guard let rep = cv.bitmapImageRepForCachingDisplay(in: cv.bounds) else { return }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                if !still { NSColor(white: 0.85, alpha: 1).setFill(); cv.bounds.fill() }
                NSGraphicsContext.restoreGraphicsState()
                cv.cacheDisplay(in: cv.bounds, to: rep)
                write(rep, "\(name)-\(suffix)")
            }
            func sample(_ b: inout DrawBoard) {
                func add(_ shape: DrawShape, _ pts: [CGPoint], _ col: PenColor, _ w: Double = 5, highlighter: Bool = false, filled: Bool = false) {
                    var i = DrawItem(id: b.newID(), shape: shape, points: pts, color: col.hex, width: w, created: 0)
                    i.highlighter = highlighter; i.filled = filled
                    b.add(i)
                }
                let sx = size.width / 1440, sy = size.height / 900
                func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
                add(.freehand, (0..<40).map { i in p(220 + Double(i) * 8, 300 + sin(Double(i) / 4) * 30) }, .red)
                add(.arrow, [p(700, 520), p(900, 380)], .blue, 6)
                add(.rectangle, [p(980, 250), p(1250, 420)], .green, 4)
                add(.ellipse, [p(260, 520), p(560, 700)], .orange, 5, filled: true)
                add(.freehand, (0..<30).map { i in p(300 + Double(i) * 12, 220) }, .yellow, 22, highlighter: true)
                var t = DrawItem(id: b.newID(), shape: .text, points: [p(980, 480)], color: PenColor.pink.hex, width: 0, created: 0)
                t.lines = ["Look here", "and here"]; t.textSize = 32
                b.add(t)
            }
            canvas("presenter-draw-live", still: false) { cv in
                sample(&cv.board)
                cv.hint = L("Pen") + " · " + L("Red") + " · 5"
                cv.hintPoint = CGPoint(x: size.width * 0.6, y: size.height * 0.7)
                cv.toast = Lf(L("Line width %d"), 6)
            }
            canvas("presenter-draw-still", still: true) { cv in
                sample(&cv.board)
                var blur = DrawItem(id: cv.board.newID(), shape: .blur, points: (0..<20).map { CGPoint(x: size.width * 0.2 + Double($0) * 14, y: size.height * 0.27) }, color: "#000000", width: 8, created: 0)
                blur.blur = 1
                cv.board.add(blur)
                cv.text = { var e = TextEntry(origin: CGPoint(x: size.width * 0.1, y: size.height * 0.82), rightAligned: false, size: 28, color: PenColor.blue.hex); e.type("Typing…"); return e }()
            }
            canvas("presenter-draw-select", still: true) { cv in
                sample(&cv.board)
                var g = DrawItem(id: cv.board.newID(), shape: .freehand, points: (0..<50).map { i in CGPoint(x: size.width * 0.15 + Double(i) * size.width / 90, y: size.height * 0.85 - sin(Double(i) / 6) * 40) }, color: "#FF2D2D", width: 12, created: 0)
                g.gradientTo = "#2F7BFF"
                cv.board.add(g)
                cv.customColor = "#FF2D2D"; cv.gradientTo = "#2F7BFF"
                cv.selection = Set(cv.board.items.prefix(2).map(\.id))
                cv.marquee = CGRect(x: size.width * 0.6, y: size.height * 0.2, width: size.width * 0.3, height: size.height * 0.3)
                cv.cropRect = CGRect(x: size.width * 0.05, y: size.height * 0.05, width: size.width * 0.4, height: size.height * 0.25)
            }
            canvas("presenter-draw-help", still: true) { cv in cv.showHelp = true }
            canvas("presenter-draw-passthrough", still: false) { cv in sample(&cv.board); cv.showPalette = false; cv.passingThrough = true }
            canvas("presenter-zoom", still: true) { cv in
                cv.showPalette = false
                cv.source = ZoomMath.sourceRect(pointer: CGPoint(x: size.width * 0.3, y: size.height * 0.3), screen: size, level: 3)
                cv.smooth = false
            }
            canvas("presenter-pad-black", still: true) { cv in cv.board.togglePad(.black); sample(&cv.board) }

            // Break timer.
            func breakShot(_ name: String, _ change: (inout BreakSettings) -> Void, problem: String? = nil, desktop: Bool = false) {
                let v = BreakView(frame: CGRect(origin: .zero, size: size))
                var s = BreakSettings()
                change(&s)
                v.settings = s
                v.text = "9:41"
                v.problem = problem
                if desktop { v.desktop = System.testPicture(size) }
                if let rep = v.image() { write(rep, "\(name)-\(suffix)") }
            }
            breakShot("presenter-break-centre", { _ in })
            breakShot("presenter-break-topleft", { $0.position = .topLeft; $0.textColor = PenColor.yellow.hex; $0.backgroundColor = "#1B2A4A" })
            breakShot("presenter-break-faded", { $0.background = .fadedDesktop; $0.position = .bottomRight }, desktop: true)
            breakShot("presenter-break-problem", { $0.background = .image }, problem: L("The chosen background picture can't be opened."))
        }
        model.settings.enabled["presenter"] = nil
        c.syncTools()
    }
}
