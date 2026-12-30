import AppKit
import CoreImage
import ToolboxCore

/// The palette's buttons (drawn by the canvas, so it needs no window of its own).
enum PaletteButton: Equatable {
    case tool(DrawTool), color(PenColor), undo, redo, eraseAll, help, done, grip
}

/// Draws one display's drawing layer: an optional still picture of the screen (zoomed or not), the sketch pad, the
/// drawings, the stroke in progress, typed text with its caret, the palette, the key list and short messages.
/// Mouse and key events go to `session`; the canvas itself decides nothing.
final class DrawCanvas: NSView, NSViewToolTipOwner {
    weak var session: DrawSession?
    /// The screen picture (pixels) and the part of the screen it shows (local points; nil = all of it).
    var background: CGImage? { didSet { blurCache = [:]; needsDisplay = true } }
    var source: CGRect? { didSet { if source != oldValue { needsDisplay = true } } }
    var smooth = true { didSet { needsDisplay = true } }
    var board = DrawBoard() { didSet { needsDisplay = true } }
    var current: DrawItem? { didSet { needsDisplay = true } }
    var text: TextEntry? { didSet { needsDisplay = true } }
    var showHelp = false { didSet { needsDisplay = true } }
    var toast: String? { didSet { needsDisplay = true } }
    var showPalette = true { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var paletteOffset = CGPoint.zero { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var tool: DrawTool = .pen { didSet { needsDisplay = true } }
    var color: PenColor = .red { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var penWidth = 5 { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var highlighter = false { didSet { needsDisplay = true } }
    /// A favourite colour (keys 1–5) instead of a named pen, and the gradient pen's second colour (key 6).
    var customColor: String? { didSet { needsDisplay = true; window?.invalidateCursorRects(for: self) } }
    var gradientTo: String? { didSet { needsDisplay = true } }
    /// Selected drawings (⌘ drag or click), the selection rectangle being dragged, and the crop area of ⇧⌘C / ⇧⌘S.
    var selection: Set<Int> = [] { didSet { needsDisplay = true } }
    var marquee: CGRect? { didSet { needsDisplay = true } }
    var cropRect: CGRect? { didSet { needsDisplay = true } }
    /// The pen's colour as drawn.
    var penHex: String { customColor ?? color.hex }
    /// A short line near the pointer: tool, colour, width (nil = none).
    var hint: String? { didSet { needsDisplay = true } }
    var hintPoint = CGPoint.zero { didSet { if hint != nil { needsDisplay = true } } }
    var fontName = ""
    var fontBold = true
    var passingThrough = false { didSet { needsDisplay = true } }
    private var blurCache: [Int: CGImage] = [:]
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: Fonts

    static func font(_ name: String, bold: Bool, size: CGFloat) -> NSFont {
        var f = name.isEmpty ? NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular) : (NSFont(name: name, size: size) ?? NSFont.systemFont(ofSize: size))
        if bold && !name.isEmpty { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
        return f
    }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        drawContent(ctx, viewSize: bounds.size)
        drawChrome(ctx)
    }

    /// The part that is saved or copied: picture, pad, drawings, text being typed.
    func drawContent(_ ctx: CGContext, viewSize: CGSize) {
        if let bg = background {
            let src = source ?? CGRect(origin: .zero, size: viewSize)
            drawPicture(bg, source: src, in: ctx, viewSize: viewSize)
        }
        switch board.pad {
        case .none: break
        case .white: ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(origin: .zero, size: viewSize))
        case .black: ctx.setFillColor(NSColor.black.cgColor); ctx.fill(CGRect(origin: .zero, size: viewSize))
        }
        for item in board.items { draw(item, ctx, viewSize: viewSize) }
        if let c = current { draw(c, ctx, viewSize: viewSize) }
        if let t = text { drawText(t.item(id: 0, created: 0), ctx, caret: true) }
    }

    /// Draws `src` (screen points) of the picture so it fills the view (zoom), smooth or pixelated.
    func drawPicture(_ img: CGImage, source src: CGRect, in ctx: CGContext, viewSize: CGSize) {
        let sx = CGFloat(img.width) / max(1, viewSizeOfScreen.width), sy = CGFloat(img.height) / max(1, viewSizeOfScreen.height)
        let px = CGRect(x: src.minX * sx, y: src.minY * sy, width: src.width * sx, height: src.height * sy).integral
        guard let part = img.cropping(to: px) else { return }
        ctx.saveGState()
        ctx.interpolationQuality = smooth ? .high : .none
        // CGImage rows go top to bottom; the view is flipped.
        ctx.translateBy(x: 0, y: viewSize.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(part, in: CGRect(origin: .zero, size: viewSize))
        ctx.restoreGState()
    }

    /// The screen's size in points (the canvas covers the whole display).
    var viewSizeOfScreen: CGSize { bounds.size.width > 0 ? bounds.size : CGSize(width: 1440, height: 900) }

    func nsColor(_ hex: String, highlighter: Bool) -> CGColor {
        let c = NSColor(hex: hex)
        return (highlighter ? c.withAlphaComponent(0.5) : c).cgColor
    }

    func path(_ item: DrawItem) -> CGPath {
        let p = CGMutablePath()
        let pts = item.points
        switch item.shape {
        case .freehand, .blur:
            guard let f = pts.first else { return p }
            p.move(to: f)
            if pts.count == 1 { p.addLine(to: CGPoint(x: f.x + 0.1, y: f.y)) }
            for i in 1..<max(1, pts.count) {
                let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
                p.addQuadCurve(to: mid, control: pts[i - 1])
            }
            if let l = pts.last, pts.count > 1 { p.addLine(to: l) }
        case .line, .arrow:
            guard let a = pts.first, let b = pts.last else { return p }
            p.move(to: a); p.addLine(to: b)
            if item.shape == .arrow {
                let (l, r) = DrawGeometry.arrowHead(from: a, tip: b, width: item.width)
                p.move(to: l); p.addLine(to: b); p.addLine(to: r)
            }
        case .rectangle: p.addRect(DrawGeometry.rect(pts))
        case .ellipse: p.addEllipse(in: DrawGeometry.rect(pts))
        case .text: break
        }
        return p
    }

    func draw(_ item: DrawItem, _ ctx: CGContext, viewSize: CGSize) {
        if item.shape == .text { return drawText(item, ctx, caret: false) }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let p = path(item)
        if item.shape == .blur {
            guard let bg = background, let blurred = blurredPicture(bg, strength: item.blur) else { return }
            let stroke = p.copy(strokingWithWidth: max(12, item.width * 4), lineCap: .round, lineJoin: .round, miterLimit: 10)
            ctx.addPath(stroke)
            ctx.clip()
            drawPicture(blurred, source: source ?? CGRect(origin: .zero, size: viewSize), in: ctx, viewSize: viewSize)
            return
        }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(item.width)
        let col = nsColor(item.color, highlighter: item.highlighter)
        // Multiply keeps text under a highlighter readable; on the black page it would vanish.
        if item.highlighter && board.pad != .black { ctx.setBlendMode(.multiply) }
        if item.filled && (item.shape == .rectangle || item.shape == .ellipse) {
            ctx.setFillColor(NSColor(hex: item.color).withAlphaComponent(CGFloat(session?.fillOpacity ?? 0.3)).cgColor)
            ctx.addPath(p)
            ctx.fillPath()
        }
        if let to = item.gradientTo, let a = item.points.first, let b = item.points.last {
            let stroke = p.copy(strokingWithWidth: item.width, lineCap: .round, lineJoin: .round, miterLimit: 10)
            ctx.addPath(stroke)
            ctx.clip()
            let box = item.bounds
            let (s, e) = a == b ? (CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY)) : (a, b)
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [col, nsColor(to, highlighter: item.highlighter)] as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(g, start: s, end: e, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            return
        }
        ctx.setStrokeColor(col)
        ctx.addPath(p)
        ctx.strokePath()
    }

    func drawText(_ item: DrawItem, _ ctx: CGContext, caret: Bool) {
        guard let o = item.points.first else { return }
        let f = DrawCanvas.font(fontName, bold: fontBold, size: CGFloat(item.textSize))
        let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: NSColor(hex: item.color)]
        let lineH = ceil(f.ascender - f.descender + f.leading) + 2
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        for (i, line) in item.lines.enumerated() {
            let s = line as NSString
            let w = s.size(withAttributes: attrs).width
            let x = item.rightAligned ? o.x - w : o.x
            let y = o.y + CGFloat(i) * lineH
            s.draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
            if caret && i == item.lines.count - 1 {
                let cx = item.rightAligned ? o.x + 2 : x + w + 2
                ctx.setFillColor(NSColor(hex: item.color).cgColor)
                ctx.fill(CGRect(x: cx, y: y + 2, width: max(2, f.pointSize / 14), height: lineH - 4))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    func blurredPicture(_ img: CGImage, strength: Int) -> CGImage? {
        let s = max(1, strength)
        if let c = blurCache[s] { return c }
        let ci = CIImage(cgImage: img)
        guard let f = CIFilter(name: "CIGaussianBlur") else { return nil }
        f.setValue(ci.clampedToExtent(), forKey: kCIInputImageKey)
        f.setValue(Double(s) * 10 * (Double(img.width) / max(1, Double(viewSizeOfScreen.width))), forKey: kCIInputRadiusKey)
        guard let out = f.outputImage?.cropped(to: ci.extent), let cg = CIContext(options: nil).createCGImage(out, from: ci.extent) else { return nil }
        blurCache[s] = cg
        return cg
    }

    // MARK: Palette, hint, key list, messages

    static let paletteButtons: [PaletteButton] = [.grip] + DrawTool.allCases.map { .tool($0) } + PenColor.allCases.map { .color($0) }
        + [.undo, .redo, .eraseAll, .help, .done]
    static let buttonSize: CGFloat = 30

    var paletteFrame: CGRect {
        let w = CGFloat(DrawCanvas.paletteButtons.count) * DrawCanvas.buttonSize + 16
        return CGRect(x: (bounds.width - w) / 2 + paletteOffset.x, y: 16 + paletteOffset.y, width: w, height: DrawCanvas.buttonSize + 12)
    }

    func buttonFrame(_ i: Int) -> CGRect {
        let f = paletteFrame
        return CGRect(x: f.minX + 8 + CGFloat(i) * DrawCanvas.buttonSize, y: f.minY + 6, width: DrawCanvas.buttonSize, height: DrawCanvas.buttonSize)
    }

    func paletteButton(at p: CGPoint) -> PaletteButton? {
        guard showPalette, paletteFrame.contains(p) else { return nil }
        for (i, b) in DrawCanvas.paletteButtons.enumerated() where buttonFrame(i).contains(p) { return b }
        return .grip
    }

    func tooltip(_ b: PaletteButton) -> String {
        switch b {
        case .tool(let t): return t.title
        case .color(let c): return c.title + " (" + String(c.key).uppercased() + ")"
        case .undo: return L("Undo")
        case .redo: return L("Redo")
        case .eraseAll: return L("Erase everything")
        case .help: return L("Keys")
        case .done: return L("Stop drawing")
        case .grip: return L("Move the palette")
        }
    }

    func drawChrome(_ ctx: CGContext) {
        if !selection.isEmpty {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [5, 4])
            for item in board.items where selection.contains(item.id) { ctx.stroke(item.bounds.insetBy(dx: -3, dy: -3)) }
            ctx.restoreGState()
        }
        for (r, tint) in [(marquee, NSColor.controlAccentColor), (cropRect, NSColor.white)] {
            guard let r else { continue }
            ctx.saveGState()
            ctx.setFillColor(tint.withAlphaComponent(0.12).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(tint.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.stroke(r)
            ctx.restoreGState()
        }
        if showPalette { drawPalette(ctx) }
        if let h = hint, !passingThrough { label(h, at: CGPoint(x: hintPoint.x + 18, y: hintPoint.y + 18), ctx, size: 12) }
        if passingThrough { banner(L("Clicks go to the apps underneath while the key is held"), ctx) }
        if let t = toast { banner(t, ctx) }
        if showHelp { drawHelp(ctx) }
    }

    func drawPalette(_ ctx: CGContext) {
        let f = paletteFrame
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 8, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.setFillColor(NSColor(white: 0.12, alpha: 0.92).cgColor)
        ctx.addPath(CGPath(roundedRect: f, cornerWidth: 10, cornerHeight: 10, transform: nil))
        ctx.fillPath()
        ctx.restoreGState()
        for (i, b) in DrawCanvas.paletteButtons.enumerated() {
            let r = buttonFrame(i).insetBy(dx: 3, dy: 3)
            var selected = false
            switch b {
            case .tool(let t): selected = t == tool
            case .color(let c): selected = c == color && customColor == nil
            default: break
            }
            if selected {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.22).cgColor)
                ctx.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
                ctx.fillPath()
            }
            switch b {
            case .color(let c):
                ctx.setFillColor(NSColor(hex: c.hex).cgColor)
                ctx.fillEllipse(in: r.insetBy(dx: 5, dy: 5))
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: r.insetBy(dx: 5, dy: 5))
            default:
                let name: String
                switch b {
                case .tool(let t): name = t.symbol
                case .undo: name = "arrow.uturn.backward"
                case .redo: name = "arrow.uturn.forward"
                case .eraseAll: name = "trash"
                case .help: name = "questionmark.circle"
                case .done: name = "xmark.circle"
                default: name = "line.3.horizontal"
                }
                symbol(name, in: r, ctx)
            }
        }
    }

    func symbol(_ name: String, in r: CGRect, _ ctx: CGContext) {
        let cfg = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        let tinted = NSImage(size: img.size, flipped: false) { rect in
            img.draw(in: rect)
            NSColor.white.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let s = tinted.size
        tinted.draw(in: CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height))
        NSGraphicsContext.restoreGraphicsState()
    }

    func label(_ s: String, at p: CGPoint, _ ctx: CGContext, size: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .medium), .foregroundColor: NSColor.white]
        let ts = (s as NSString).size(withAttributes: attrs)
        let r = CGRect(x: p.x, y: p.y, width: ts.width + 12, height: ts.height + 6)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.7).cgColor)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (s as NSString).draw(at: CGPoint(x: r.minX + 6, y: r.minY + 3), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    func banner(_ s: String, _ ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .semibold)]
        let w = min(bounds.width - 32, (s as NSString).size(withAttributes: attrs).width + 28)
        label(s, at: CGPoint(x: (bounds.width - w) / 2, y: bounds.height - 90), ctx, size: 15)
    }

    func drawHelp(_ ctx: CGContext) {
        let rows = DrawKeys.list
        let keyAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white]
        let textAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 0.9, alpha: 1)]
        let keyW = rows.map { ($0.keys as NSString).size(withAttributes: keyAttrs).width }.max() ?? 100
        let textW = min(bounds.width - keyW - 100, rows.map { ($0.what as NSString).size(withAttributes: textAttrs).width }.max() ?? 300)
        // Below the palette, so the list never covers it; rows tighten on short screens so all of them fit.
        let top = showPalette ? min(bounds.height / 3, paletteFrame.maxY + 8) : 8
        let lineH = max(15, min(21, (bounds.height - top - 8 - 58) / CGFloat(rows.count)))
        let w = keyW + textW + 56, h = CGFloat(rows.count) * lineH + 58
        let r = CGRect(x: (bounds.width - w) / 2, y: max(top, (bounds.height - h) / 2), width: w, height: min(h, bounds.height - top - 8))
        ctx.setFillColor(NSColor(white: 0.08, alpha: 0.9).cgColor)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 14, cornerHeight: 14, transform: nil))
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (L("Drawing keys") as NSString).draw(at: CGPoint(x: r.minX + 20, y: r.minY + 14),
                                             withAttributes: [.font: NSFont.systemFont(ofSize: 16, weight: .bold), .foregroundColor: NSColor.white])
        for (i, row) in rows.enumerated() {
            let y = r.minY + 44 + CGFloat(i) * lineH
            guard y + lineH < r.maxY else { break }
            (row.keys as NSString).draw(at: CGPoint(x: r.minX + 20, y: y), withAttributes: keyAttrs)
            (row.what as NSString).draw(in: CGRect(x: r.minX + 36 + keyW, y: y, width: textW, height: lineH), withAttributes: textAttrs)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: Pointer showing the pen

    /// A round pointer in the pen's colour and size (a crosshair dot for thin pens).
    func penCursor() -> NSCursor {
        let d = CGFloat(max(8, min(48, penWidth + 6)))
        let img = NSImage(size: NSSize(width: d, height: d), flipped: false) { r in
            NSColor(hex: self.penHex).withAlphaComponent(self.highlighter ? 0.5 : 0.9).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 3, dy: 3)).fill()
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5))
            ring.lineWidth = 1.5
            ring.stroke()
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: d / 2, y: d / 2))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == .text ? .iBeam : penCursor())
        // Palette tooltips (Pen, Arrow, Red (R), Undo…).
        removeAllToolTips()
        guard showPalette else { return }
        for i in DrawCanvas.paletteButtons.indices { addToolTip(buttonFrame(i), owner: self, userData: nil) }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        paletteButton(at: point).map(tooltip) ?? ""
    }

    // MARK: Events (forwarded)

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { session?.mouseDown(point(e), mods: KeyWatch.mods(e.cgEvent?.flags ?? []), tab: session?.tabHeld ?? false, secondary: false) }
    override func mouseDragged(with e: NSEvent) { session?.mouseDragged(point(e), shift: e.modifierFlags.contains(.shift), pressure: Double(e.pressure)) }
    override func mouseUp(with e: NSEvent) { session?.mouseUp(point(e)) }
    override func rightMouseDown(with e: NSEvent) { session?.rightClick() }
    override func mouseMoved(with e: NSEvent) { session?.pointerMoved(point(e)) }
    override func scrollWheel(with e: NSEvent) {
        let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 10 : e.scrollingDeltaY
        if abs(dy) >= 0.5 { session?.scroll(up: dy > 0, control: e.modifierFlags.contains(.control)) }
    }
    override func keyDown(with e: NSEvent) {
        if let i = e.cgEvent.flatMap({ KeyWatch.input(.keyDown, $0) }) { session?.key(i.press) }
    }
    override func keyUp(with e: NSEvent) { if e.keyCode == 48 { session?.tabHeld = false } }
    override func flagsChanged(with e: NSEvent) { session?.controlChanged(e.modifierFlags.contains(.control)) }
    override func tabletPoint(with e: NSEvent) { mouseDragged(with: e) }
    func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
}

/// The drawing panel: borderless, over everything on the display under the pointer, every Space and full-screen
/// apps; it becomes key so keys reach it, except while it only shows drawings left on screen (then clicks pass).
final class DrawPanel: NSPanel {
    let canvas = DrawCanvas()
    var takesKeys = true
    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        acceptsMouseMovedEvents = true
        canvas.frame = CGRect(origin: .zero, size: frame.size)
        contentView = canvas
    }
    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
}
