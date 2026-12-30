import AppKit
import ToolboxCore

/// What the keystroke overlay shows right now (worked out by the tool, drawn by `KeystrokeView`).
struct KeystrokeFrame: Equatable {
    struct Bubble: Equatable { var text: String; var alpha: Double; var note: Bool }
    var bubbles: [Bubble] = []
    var style: KeyStyle = .bubbles
    var isEmpty: Bool { bubbles.isEmpty }
}

/// Draws the bubbles: stacked from the bottom (newest at the bottom), a single line, or one big "held now" bubble.
final class KeystrokeView: NSView {
    var frameData = KeystrokeFrame() { didSet { if frameData != oldValue { needsDisplay = true } } }
    var settings = KeystrokeSettings()
    /// Dragging: began at (window origin, mouse location in screen points).
    private var dragStart: (NSPoint, NSPoint)?
    var onDragBegan: (() -> Void)?
    var onDragEnded: ((NSRect) -> Void)?
    override var isFlipped: Bool { true }

    static let padding: CGFloat = 12
    static let gap: CGFloat = 10

    var font: NSFont {
        let size = CGFloat(frameData.style == .heldKeys ? min(settings.heldFontSize, Int(Double(settings.heldBubbleSize) * 0.8)) : settings.fontSize)
        return NSFont.systemFont(ofSize: max(8, size), weight: .semibold)
    }

    func textSize(_ s: String) -> CGSize {
        (s as NSString).size(withAttributes: [.font: font])
    }

    /// Bubble rectangles in drawing order (oldest first), and the size of the whole overlay.
    func layout() -> ([CGRect], CGSize) {
        let f = font
        switch frameData.style {
        case .heldKeys:
            guard let b = frameData.bubbles.first else { return ([], .zero) }
            let h = CGFloat(settings.heldBubbleSize)
            let w = max(h, textSize(b.text).width + h * 0.4)
            return ([CGRect(x: 0, y: 0, width: w, height: h)], CGSize(width: w, height: h))
        case .bubbles, .singleLine:
            let h = max(32, ceil(f.ascender - f.descender) + 12)
            var rects: [CGRect] = []
            var maxW: CGFloat = 0
            let n = frameData.bubbles.count
            for (i, b) in frameData.bubbles.enumerated() {
                let w = textSize(b.text).width + KeystrokeView.padding * 2
                let y = CGFloat(i) * (h + KeystrokeView.gap)
                rects.append(CGRect(x: 0, y: y, width: max(h, w), height: h))
                maxW = max(maxW, max(h, w))
            }
            let total = n == 0 ? 0 : CGFloat(n) * h + CGFloat(n - 1) * KeystrokeView.gap
            return (rects, CGSize(width: ceil(maxW), height: ceil(total)))
        }
    }

    override func draw(_ dirty: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        let (rects, size) = layout()
        let f = font
        for (i, b) in frameData.bubbles.enumerated() where i < rects.count {
            var r = rects[i]
            if frameData.style == .heldKeys && settings.heldAnchorRight { r.origin.x = bounds.width - r.width }
            let radius = frameData.style == .heldKeys ? CGFloat(settings.heldCornerRadius) : min(16, r.height / 2)
            let bg = NSColor(hex: settings.bubbleColor)
            let fg = b.note ? NSColor(hex: "#FFD60AFF") : NSColor(hex: settings.textColor)
            bg.withAlphaComponent(bg.alphaComponent * b.alpha).setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: fg.withAlphaComponent(fg.alphaComponent * b.alpha)]
            let ts = (b.text as NSString).size(withAttributes: attrs)
            NSGraphicsContext.saveGraphicsState()
            if frameData.style == .heldKeys && settings.heldShadow {
                let sh = NSShadow()
                sh.shadowColor = NSColor.black.withAlphaComponent(0.6 * b.alpha)
                sh.shadowBlurRadius = 4
                sh.shadowOffset = NSSize(width: 0, height: -1)
                sh.set()
            }
            (b.text as NSString).draw(at: CGPoint(x: r.midX - ts.width / 2, y: r.midY - ts.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
        _ = size
    }

    // MARK: Dragging to a new place

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with e: NSEvent) {
        guard let w = window else { return }
        dragStart = (w.frame.origin, NSEvent.mouseLocation)
        onDragBegan?()
    }

    override func mouseDragged(with e: NSEvent) {
        guard let w = window, let (o, m) = dragStart else { return }
        let now = NSEvent.mouseLocation
        w.setFrameOrigin(NSPoint(x: o.x + now.x - m.x, y: o.y + now.y - m.y))
    }

    override func mouseUp(with e: NSEvent) {
        guard dragStart != nil, let w = window else { return }
        dragStart = nil
        onDragEnded?(w.frame)
    }

    /// The overlay as a picture (snapshots), on a backdrop.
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

/// A borderless panel above everything, on every Space and over full-screen apps; it takes clicks only to be
/// dragged (it is no bigger than its bubbles) and never becomes key.
final class KeystrokePanel: NSPanel {
    let view = KeystrokeView()
    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 100, height: 40), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        contentView = view
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
