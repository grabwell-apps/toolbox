import AppKit
import ToolboxCore

/// Draws overlay shapes for one display (global top-left points made local).
final class PointerCanvas: NSView {
    var display: CGRect = .zero
    var shapes: [OverlayShape] = [] { didSet { if shapes != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    override func draw(_ dirty: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        for s in shapes { draw(s) }
    }

    private func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -display.minX, dy: -display.minY) }

    private func path(_ r: CGRect, _ shape: HaloShape) -> NSBezierPath {
        switch shape {
        case .circle, .ring: return NSBezierPath(ovalIn: r)
        case .square: return NSBezierPath(roundedRect: r, xRadius: r.width * 0.22, yRadius: r.height * 0.22)
        }
    }

    private func draw(_ s: OverlayShape) {
        let colour = NSColor(hex: s.color).withAlphaComponent(CGFloat(max(0, min(1, s.alpha))))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if s.glow {
            let sh = NSShadow()
            sh.shadowColor = NSColor(hex: s.color).withAlphaComponent(0.9)
            sh.shadowBlurRadius = 14
            sh.shadowOffset = .zero
            sh.set()
        }
        switch s.kind {
        case .dim:
            let p = NSBezierPath(rect: bounds)
            if let hole = s.rect { p.append(path(local(hole), s.shape)) }
            p.windingRule = .evenOdd
            colour.setFill()
            p.fill()
        case .fill:
            guard let r = s.rect else { return }
            colour.setFill()
            path(local(r), s.shape).fill()
        case .stroke:
            guard let r = s.rect else { return }
            let p = path(local(r).insetBy(dx: s.lineWidth / 2, dy: s.lineWidth / 2), s.shape)
            p.lineWidth = s.lineWidth
            if s.dashed { p.setLineDash([6, 4], count: 2, phase: 0) }
            colour.setStroke()
            p.stroke()
        case .rect:
            guard let r = s.rect else { return }
            colour.setFill()
            local(r).fill(using: .sourceOver)
        }
    }

    /// The canvas as a picture (snapshots), on a backdrop so see-through effects show.
    func image(backdrop: NSColor) -> NSBitmapImageRep? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        backdrop.setFill()
        bounds.fill()
        NSGraphicsContext.restoreGraphicsState()
        cacheDisplay(in: bounds, to: rep)
        return rep
    }
}

/// A click-through panel above everything on one display (screen-saver level, every Space, over full-screen apps).
final class PointerPanel: NSPanel {
    let canvas = PointerCanvas()
    init(display: DisplayInfo) {
        super.init(contentRect: System.appKitRect(display.frame), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        canvas.display = display.frame
        canvas.frame = CGRect(origin: .zero, size: display.frame.size)
        contentView = canvas
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// One overlay panel per display, shown only while something is drawn.
final class PointerOverlay {
    private var panels: [String: PointerPanel] = [:]
    /// What each display would show (the self-test reads it; nothing is put on screen there).
    private(set) var lastShapes: [String: [OverlayShape]] = [:]
    private(set) var isShowing = false

    func update(_ e: PointerEffects, _ s: PointerSettings, displays: [DisplayInfo], now: TimeInterval, reduceMotion: Bool) {
        if e.isEmpty(s, now: now) { return hide() }
        var shapes: [String: [OverlayShape]] = [:]
        for d in displays { shapes[d.key] = PointerScene.shapes(e, s, display: d.frame, now: now, reduceMotion: reduceMotion) }
        lastShapes = shapes
        if !isShowing { System.record("pointer overlay show") }
        isShowing = true
        guard !System.selfTest else { return }
        for d in displays {
            let p: PointerPanel
            if let old = panels[d.key], old.canvas.display == d.frame { p = old } else {
                panels[d.key]?.orderOut(nil)
                p = PointerPanel(display: d)
                panels[d.key] = p
            }
            p.canvas.shapes = shapes[d.key] ?? []
            if !p.isVisible { p.orderFrontRegardless() }
        }
        for (k, p) in panels where !displays.contains(where: { $0.key == k }) { p.orderOut(nil); panels[k] = nil }
    }

    func hide() {
        // Called on every mouse move while nothing is drawn: nothing to do then.
        guard isShowing || !lastShapes.isEmpty else { return }
        if isShowing { System.record("pointer overlay hide") }
        isShowing = false
        lastShapes = [:]
        for p in panels.values { p.orderOut(nil) }
    }

    /// Drops the panels (display changes, the tool switched off).
    func reset() {
        hide()
        panels = [:]
    }
}
