import AppKit
import ToolboxCore

extension NSColor {
    /// "#RRGGBB" (or "#RRGGBBAA"); grey when it can't be read.
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        if s.count == 8 {
            self.init(srgbRed: CGFloat((v >> 24) & 0xFF) / 255, green: CGFloat((v >> 16) & 0xFF) / 255, blue: CGFloat((v >> 8) & 0xFF) / 255, alpha: CGFloat(v & 0xFF) / 255)
        } else if s.count == 6 {
            self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        } else {
            self.init(white: 0.5, alpha: 1)
        }
    }

    var hexString: String {
        guard let c = usingColorSpace(.sRGB) else { return "#808080" }
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
}

/// The colours zones are drawn with (the system's accent and appearance, or the user's own).
struct ZonePalette {
    var highlight: NSColor
    var inactive: NSColor
    var border: NSColor
    var number: NSColor
    var opacity: CGFloat

    init(_ s: ZonesSettings, dark: Bool) {
        if s.colors.followSystem {
            highlight = .controlAccentColor
            inactive = dark ? NSColor(white: 0.15, alpha: 1) : NSColor(white: 0.97, alpha: 1)
            border = dark ? NSColor(white: 0.6, alpha: 1) : .white
            number = dark ? .white : .black
        } else {
            highlight = NSColor(hex: s.colors.highlight)
            inactive = NSColor(hex: s.colors.inactive)
            border = NSColor(hex: s.colors.border)
            number = NSColor(hex: s.colors.number)
        }
        opacity = CGFloat(max(0, min(100, s.opacity))) / 100
    }
}

/// A borderless panel above other windows that never takes clicks or focus (zones, outlines, labels).
final class OverlayPanel: NSPanel {
    init(frame: CGRect, level: NSWindow.Level = .floating) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        self.level = level
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
    }
    override var canBecomeKey: Bool { false }
}

/// Draws a layout's zones on one display: numbers, the highlighted target, sizes when editing.
final class ZoneOverlayView: NSView {
    /// Zones in top-left global points; `origin` is the display's top-left corner.
    var zones: [CGRect] = [] { didSet { needsDisplay = true } }
    var highlighted: Set<Int> = [] { didSet { needsDisplay = true } }
    /// The drop rectangle when it isn't one whole zone (spans, split overlaps).
    var target: CGRect? { didSet { needsDisplay = true } }
    var origin: CGPoint = .zero
    var palette = ZonePalette(ZonesSettings(), dark: false) { didSet { needsDisplay = true } }
    var showNumbers = true
    var showSizes = false

    override var isFlipped: Bool { true }

    func local(_ r: CGRect) -> CGRect { r.offsetBy(dx: -origin.x, dy: -origin.y) }

    override func draw(_ dirty: NSRect) {
        let p = palette
        for (i, z) in zones.enumerated() {
            let r = local(z).insetBy(dx: 1, dy: 1)
            let on = highlighted.contains(i)
            let path = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
            (on ? p.highlight : p.inactive).withAlphaComponent(p.opacity * (on ? 1 : 0.8)).setFill()
            path.fill()
            p.border.withAlphaComponent(min(1, p.opacity + 0.3)).setStroke()
            path.lineWidth = 2
            path.stroke()
            if showNumbers {
                let text = "\(i + 1)" as NSString
                let size = max(18, min(72, min(r.width, r.height) / 4))
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .semibold),
                                                            .foregroundColor: on ? NSColor.white : p.number]
                let ts = text.size(withAttributes: attrs)
                text.draw(at: CGPoint(x: r.midX - ts.width / 2, y: r.midY - ts.height / 2 - (showSizes ? size * 0.3 : 0)), withAttributes: attrs)
                if showSizes {
                    let st = "\(Int(z.width)) × \(Int(z.height))" as NSString
                    let sa: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: max(11, size / 3), weight: .regular), .foregroundColor: p.number]
                    let ss = st.size(withAttributes: sa)
                    st.draw(at: CGPoint(x: r.midX - ss.width / 2, y: r.midY + size * 0.45), withAttributes: sa)
                }
            }
        }
        if let t = target {
            let path = NSBezierPath(roundedRect: local(t).insetBy(dx: 2, dy: 2), xRadius: 10, yRadius: 10)
            p.highlight.withAlphaComponent(0.25).setFill()
            path.fill()
            p.highlight.setStroke()
            path.lineWidth = 4
            path.stroke()
        }
    }
}

/// The zone overlays: one panel per display, the layout name label and the snap outline.
final class ZoneOverlays {
    private var panels: [String: (panel: OverlayPanel, view: ZoneOverlayView)] = [:]
    private var labelPanel: OverlayPanel?
    private var outlinePanel: OverlayPanel?
    private var dimPanels: [OverlayPanel] = []
    private var hideTimer: Timer?
    private var labelTimer: Timer?
    /// What was shown last (the self-test reads it).
    private(set) var shownDisplays: Set<String> = []
    private(set) var lastHighlight: [Int] = []
    private(set) var lastLabel: String?
    private(set) var lastOutline: CGRect?

    var isShowing: Bool { !shownDisplays.isEmpty }

    /// Shows (or updates) a display's zones.
    func show(display d: DisplayInfo, zones: [CGRect], highlighted: [Int], target: CGRect?, settings s: ZonesSettings, fade: Bool = true) {
        hideTimer?.invalidate()
        shownDisplays.insert(d.key)
        lastHighlight = highlighted
        if System.selfTest { return }
        let entry = panels[d.key] ?? {
            let p = OverlayPanel(frame: System.appKitRect(d.frame))
            let v = ZoneOverlayView(frame: CGRect(origin: .zero, size: d.frame.size))
            p.contentView = v
            return (p, v)
        }()
        panels[d.key] = entry
        entry.panel.setFrame(System.appKitRect(d.frame), display: false)
        entry.view.frame = CGRect(origin: .zero, size: d.frame.size)
        entry.view.origin = d.frame.origin
        entry.view.palette = ZonePalette(s, dark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        entry.view.showNumbers = s.showNumbers
        entry.view.zones = zones
        entry.view.highlighted = Set(highlighted)
        let whole = highlighted.count == 1 && target == zones[safe: highlighted[0]]
        entry.view.target = whole ? nil : target
        if !entry.panel.isVisible {
            entry.panel.alphaValue = fade ? 0 : 1
            entry.panel.orderFrontRegardless()
            if fade { NSAnimationContext.runAnimationGroup { $0.duration = 0.2; entry.panel.animator().alphaValue = 1 } }
        }
    }

    func hide(display key: String) {
        shownDisplays.remove(key)
        panels[key]?.panel.orderOut(nil)
    }

    func hideAll() {
        hideTimer?.invalidate()
        shownDisplays = []
        lastHighlight = []
        for (_, e) in panels { e.panel.orderOut(nil) }
        hideOutline()
    }

    /// Shows zones briefly and fades them out (quick layout switch).
    func flash(displays: [(DisplayInfo, [CGRect])], settings s: ZonesSettings, duration: TimeInterval = 0.7) {
        for (d, z) in displays { show(display: d, zones: z, highlighted: [], target: nil, settings: s, fade: false) }
        hideTimer?.invalidate()
        if System.selfTest { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            guard let self else { return }
            for (_, e) in self.panels where e.panel.isVisible {
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; e.panel.animator().alphaValue = 0 }, completionHandler: { e.panel.orderOut(nil) })
            }
            self.shownDisplays = []
        }
    }

    /// The layout's name, briefly, on a display (fades in and out within the set time).
    func showName(_ name: String, on d: DisplayInfo, settings s: ZonesSettings, duration: TimeInterval? = nil) {
        guard s.indicator.on else { return }
        lastLabel = name
        if System.selfTest { return }
        let ind = s.indicator
        let size = CGFloat(max(8, ind.textSize))
        let pad = CGFloat(ind.padding)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor(hex: ind.textColor)]
        let text = NSAttributedString(string: name, attributes: attrs)
        let ts = text.size()
        let box = CGSize(width: ceil(ts.width) + pad * 4, height: ceil(ts.height) + pad * 2)
        let frame = ind.position.frame(size: box, in: d.visibleFrame)
        let panel = labelPanel ?? OverlayPanel(frame: .zero, level: .statusBar)
        labelPanel = panel
        let field = NSTextField(labelWithAttributedString: text)
        let bg = NSView(frame: CGRect(origin: .zero, size: box))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(hex: ind.backgroundColor).withAlphaComponent(0.9).cgColor
        bg.layer?.cornerRadius = min(16, box.height / 4)
        field.frame = CGRect(x: pad * 2, y: pad, width: ceil(ts.width) + 2, height: ceil(ts.height))
        bg.addSubview(field)
        panel.contentView = bg
        panel.setFrame(System.appKitRect(frame), display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        let total = max(0.3, duration ?? Double(ind.durationMs) / 1000)
        let fade = min(0.25, total / 4)
        NSAnimationContext.runAnimationGroup { $0.duration = fade; panel.animator().alphaValue = 1 }
        labelTimer?.invalidate()
        labelTimer = Timer.scheduledTimer(withTimeInterval: total - fade, repeats: false) { _ in
            NSAnimationContext.runAnimationGroup({ $0.duration = fade; panel.animator().alphaValue = 0 }, completionHandler: { panel.orderOut(nil) })
        }
    }

    /// An outline where a window will go (edge snap, palette and grid previews) or follows it (grab and move).
    func showOutline(_ r: CGRect, style: OutlineStyle, wash: Bool = false, gold: Bool = false, label: String? = nil, dim: Double = 0, displays: [DisplayInfo] = []) {
        lastOutline = r
        if System.selfTest { return }
        let panel = outlinePanel ?? OverlayPanel(frame: .zero, level: .statusBar)
        outlinePanel = panel
        let view = (panel.contentView as? OutlineView) ?? OutlineView()
        view.style = style; view.wash = wash; view.gold = gold; view.label = label
        panel.contentView = view
        panel.setFrame(System.appKitRect(r.insetBy(dx: -3, dy: -3)), display: true)
        view.needsDisplay = true
        if !panel.isVisible { panel.alphaValue = 1; panel.orderFrontRegardless() }
        showDim(around: r, amount: dim, displays: displays)
    }

    func hideOutline() {
        lastOutline = nil
        outlinePanel?.orderOut(nil)
        for p in dimPanels { p.orderOut(nil) }
    }

    /// Darkens the rest of the screen around the window being changed.
    private func showDim(around r: CGRect, amount: Double, displays: [DisplayInfo]) {
        guard amount > 0 else { for p in dimPanels { p.orderOut(nil) }; return }
        while dimPanels.count < displays.count { dimPanels.append(OverlayPanel(frame: .zero, level: .floating)) }
        for (i, d) in displays.enumerated() {
            let p = dimPanels[i]
            let v = (p.contentView as? DimView) ?? DimView()
            v.hole = r.offsetBy(dx: -d.frame.minX, dy: -d.frame.minY)
            v.amount = amount
            p.contentView = v
            p.setFrame(System.appKitRect(d.frame), display: true)
            v.needsDisplay = true
            p.orderFrontRegardless()
        }
    }
}

final class OutlineView: NSView {
    var style: OutlineStyle = .accent
    var wash = false
    var gold = false
    var label: String?
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: 3, dy: 3)
        let path = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
        if wash { NSColor.white.withAlphaComponent(0.15).setFill(); path.fill() }
        path.lineWidth = 4
        if gold { NSColor(srgbRed: 0.95, green: 0.74, blue: 0.2, alpha: 1).setStroke(); path.stroke() }
        else {
            switch style {
            case .accent: NSColor.controlAccentColor.setStroke(); path.stroke()
            case .white: NSColor.white.setStroke(); path.stroke()
            case .blackAndWhite:
                NSColor.black.setStroke(); path.stroke()
                path.lineWidth = 2; path.setLineDash([6, 6], count: 2, phase: 0); NSColor.white.setStroke(); path.stroke()
            }
        }
        if let label {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
            let s = NSAttributedString(string: label, attributes: attrs)
            let sz = s.size()
            let box = CGRect(x: r.midX - sz.width / 2 - 8, y: r.midY - sz.height / 2 - 6, width: sz.width + 16, height: sz.height + 12)
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
            s.draw(in: box.insetBy(dx: 8, dy: 6))
        }
    }
}

final class DimView: NSView {
    var hole: CGRect = .zero
    var amount = 0.3
    override var isFlipped: Bool { true }
    override func draw(_ dirty: NSRect) {
        let p = NSBezierPath(rect: bounds)
        p.append(NSBezierPath(roundedRect: hole, xRadius: 10, yRadius: 10))
        p.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(CGFloat(amount)).setFill()
        p.fill()
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
