import AppKit
import SwiftUI
import ToolboxCore

/// Drawing a custom layout's zones on the display itself, with a small floating window for hints, Save and Cancel.
final class ZoneEditorSession {
    let display: DisplayInfo
    private var panel: KeyPanel?
    private var hint: NSPanel?
    let view: ZoneEditView
    private let done: (ZoneLayout?) -> Void
    private var finished = false

    init(layout: ZoneLayout, display: DisplayInfo, area: CGRect, settings: ZonesSettings, done: @escaping (ZoneLayout?) -> Void) {
        self.display = display
        self.done = done
        view = ZoneEditView(frame: CGRect(origin: .zero, size: area.size))
        view.layout = layout
        view.palette = ZonePalette(settings, dark: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        view.onSave = { [weak self] in self?.save() }
        view.onCancel = { [weak self] in self?.cancel() }
        if System.selfTest { System.record("window zone-editor"); return }
        let p = KeyPanel(contentRect: System.appKitRect(area), styleMask: [.borderless], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .floating
        p.isReleasedWhenClosed = false
        p.contentView = view
        panel = p
        let h = NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel, .utilityWindow, .fullSizeContentView], backing: .buffered, defer: false)
        h.titleVisibility = .hidden
        h.titlebarAppearsTransparent = true
        h.level = .floating + 1
        h.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: ZoneEditorHints(view: view))
        h.contentView = host
        let size = host.fittingSize
        h.setContentSize(CGSize(width: max(360, size.width), height: size.height))
        h.setFrameTopLeftPoint(CGPoint(x: System.appKitRect(area).midX - max(360, size.width) / 2, y: System.appKitRect(area).maxY - 20))
        hint = h
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(view)
        h.orderFront(nil)
    }

    func save() {
        guard !finished else { return }
        finished = true
        close()
        done(view.result)
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        close()
        done(nil)
    }

    private func close() { panel?.orderOut(nil); hint?.orderOut(nil); panel = nil; hint = nil }
}

/// The floating hint window of the zone editors.
struct ZoneEditorHints: View {
    @ObservedObject var view: ZoneEditView
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(view.layout.name).font(.headline)
            if view.layout.type == .grid {
                Text(L("Click to split a zone. Hold ⇧ for a vertical split.")).font(.callout)
                Text(L("Merge or delete: drag across zones, then click Merge zones.")).font(.callout)
                Text(L("Move a line by dragging its round handle.")).font(.callout)
                Text(L("Keyboard: Tab moves between zones and lines, S splits (⇧S the other way), Delete removes a line, arrows move it.")).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L("Drag zones to move them, drag their edges to resize. Zones may overlap.")).font(.callout)
                Text(L("Keyboard: Tab moves between zones, arrows move (⌥ finer), ⇧-arrows resize, Delete removes.")).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if view.layout.type == .canvas { Button { view.addZone() } label: { Label(L("Add zone"), systemImage: "plus") } }
                Spacer()
                Button(L("Cancel")) { view.onCancel?() }.keyboardShortcut(.cancelAction)
                Button(L("Save")) { view.onSave?() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 380)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The editing surface: zones in unit space over the display's usable area.
final class ZoneEditView: NSView, ObservableObject {
    @Published var layout = ZoneLayout(id: "", name: "", type: .grid)
    var palette = ZonePalette(ZonesSettings(), dark: false)
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    /// Grid: the smallest zone in points.
    static let minZone: CGFloat = 100

    private var hover: CGPoint?
    private var shift = false
    private var selection: Set<Int> = []
    private var selecting: Int?
    private var draggingDivider: GridDivider?
    private var focus: Int?
    private var mergeButton: CGRect?
    private var canvasDrag: (index: Int, edges: Set<CanvasEdit.Edge>, start: CGPoint, frame: CGRect)?
    private var lastSnapped = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var result: ZoneLayout {
        var l = layout
        if l.type == .grid && !GridEdit.tiles(l.zones) { l.zones = ZoneTemplates.zones(.columns, count: max(1, l.zones.count)) }
        return l
    }

    var minW: Double { Double(ZoneEditView.minZone / max(1, bounds.width)) }
    var minH: Double { Double(ZoneEditView.minZone / max(1, bounds.height)) }
    func rect(_ u: UnitRect) -> CGRect { u.scaled(to: bounds) }
    func unit(_ p: CGPoint) -> (Double, Double) { (Double(p.x / max(1, bounds.width)), Double(p.y / max(1, bounds.height))) }
    var dividers: [GridDivider] { layout.type == .grid ? GridEdit.dividers(layout.zones) : [] }

    func handleRect(_ d: GridDivider) -> CGRect {
        let mid = (d.start + d.end) / 2
        let c = d.vertical ? CGPoint(x: CGFloat(d.position) * bounds.width, y: CGFloat(mid) * bounds.height)
                           : CGPoint(x: CGFloat(mid) * bounds.width, y: CGFloat(d.position) * bounds.height)
        return CGRect(x: c.x - 10, y: c.y - 10, width: 20, height: 20)
    }

    override func updateTrackingAreas() {
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        let zones = layout.zones
        for (i, z) in zones.enumerated() {
            let r = rect(z).insetBy(dx: 2, dy: 2)
            let sel = selection.contains(i) || focus == i
            let path = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
            (sel ? palette.highlight.withAlphaComponent(0.55) : palette.inactive.withAlphaComponent(0.75)).setFill()
            path.fill()
            (focus == i ? NSColor.keyboardFocusIndicatorColor : palette.border).setStroke()
            path.lineWidth = focus == i ? 4 : 2
            path.stroke()
            let num = "\(i + 1)" as NSString
            let size = max(24, min(96, min(r.width, r.height) / 3))
            let na: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: palette.number]
            let ns = num.size(withAttributes: na)
            num.draw(at: CGPoint(x: r.midX - ns.width / 2, y: r.midY - ns.height / 2 - size * 0.25), withAttributes: na)
            let dims = "\(Int(r.width + 4)) × \(Int(r.height + 4))" as NSString
            let da: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: max(12, size / 3.5), weight: .regular), .foregroundColor: palette.number]
            let ds = dims.size(withAttributes: da)
            dims.draw(at: CGPoint(x: r.midX - ds.width / 2, y: r.midY + size * 0.45), withAttributes: da)
            if layout.type == .canvas {
                let x = closeRect(r)
                NSColor.systemRed.withAlphaComponent(0.85).setFill()
                NSBezierPath(ovalIn: x).fill()
                ("×" as NSString).draw(at: CGPoint(x: x.minX + 5, y: x.minY), withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: NSColor.white])
            }
        }
        if layout.type == .grid {
            for (k, d) in dividers.enumerated() {
                let h = handleRect(d)
                let isFocus = focus == zones.count + k
                (isFocus ? NSColor.keyboardFocusIndicatorColor : NSColor.white).setFill()
                NSBezierPath(ovalIn: h).fill()
                NSColor.black.withAlphaComponent(0.5).setStroke()
                NSBezierPath(ovalIn: h).stroke()
            }
            if let p = hover, selecting == nil, draggingDivider == nil, selection.isEmpty, let i = zoneIndex(at: p) {
                let r = rect(zones[i])
                let line = NSBezierPath()
                if shift { line.move(to: CGPoint(x: p.x, y: r.minY)); line.line(to: CGPoint(x: p.x, y: r.maxY)) }
                else { line.move(to: CGPoint(x: r.minX, y: p.y)); line.line(to: CGPoint(x: r.maxX, y: p.y)) }
                line.lineWidth = 2
                line.setLineDash([6, 4], count: 2, phase: 0)
                NSColor.white.setStroke()
                line.stroke()
            }
            if selection.count > 1 {
                let box = selection.reduce(CGRect.null) { $0.union(rect(zones[$1])) }
                let b = CGRect(x: box.midX - 70, y: box.midY - 18, width: 140, height: 36)
                mergeButton = b
                NSColor.controlAccentColor.setFill()
                NSBezierPath(roundedRect: b, xRadius: 8, yRadius: 8).fill()
                let t = L("Merge zones") as NSString
                let ta: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white]
                let ts = t.size(withAttributes: ta)
                t.draw(at: CGPoint(x: b.midX - ts.width / 2, y: b.midY - ts.height / 2), withAttributes: ta)
            } else { mergeButton = nil }
        }
    }

    func closeRect(_ r: CGRect) -> CGRect { CGRect(x: r.maxX - 28, y: r.minY + 6, width: 22, height: 22) }

    func zoneIndex(at p: CGPoint) -> Int? {
        if layout.type == .canvas { return layout.zones.indices.reversed().first { rect(layout.zones[$0]).contains(p) } }
        let (x, y) = unit(p)
        return GridEdit.zone(at: x, y, in: layout.zones)
    }

    // MARK: Mouse

    override func mouseMoved(with e: NSEvent) {
        hover = convert(e.locationInWindow, from: nil)
        shift = e.modifierFlags.contains(.shift)
        needsDisplay = true
    }
    override func flagsChanged(with e: NSEvent) { shift = e.modifierFlags.contains(.shift); needsDisplay = true }
    override func mouseExited(with e: NSEvent) { hover = nil; needsDisplay = true }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        window?.makeFirstResponder(self)
        if layout.type == .grid {
            if let b = mergeButton, b.contains(p) { merge(); return }
            if let d = dividers.first(where: { handleRect($0).insetBy(dx: -4, dy: -4).contains(p) }) { draggingDivider = d; return }
            selection = []
            selecting = zoneIndex(at: p)
        } else {
            canvasDown(p)
        }
    }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        hover = p
        if layout.type == .grid {
            if let d = draggingDivider {
                let (x, y) = unit(p)
                let (z, clamped) = GridEdit.move(layout.zones, d, to: d.vertical ? x : y, minW: minW, minH: minH)
                if clamped && !lastSnapped { System.haptic() }
                lastSnapped = clamped
                layout.zones = z
                draggingDivider = GridEdit.dividers(z).first { $0.vertical == d.vertical && Set($0.before) == Set(d.before) } ?? d
            } else if let s = selecting, let cur = zoneIndex(at: p), cur != s || !selection.isEmpty {
                selection = GridEdit.grow(layout.zones, [s, cur])
            }
        } else if let c = canvasDrag {
            canvasDragged(p, c)
        }
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        defer { selecting = nil; draggingDivider = nil; canvasDrag = nil; needsDisplay = true }
        guard layout.type == .grid, draggingDivider == nil, let s = selecting else { return }
        if selection.count > 1 { return }
        selection = []
        // A click: split the zone at the pointer, lined up with nearby lines.
        let (x, y) = unit(p)
        let vertical = e.modifierFlags.contains(.shift)
        let (pos, snapped) = GridEdit.snap(vertical ? x : y, vertical: vertical, zones: layout.zones, threshold: Double(12 / max(1, vertical ? bounds.width : bounds.height)))
        if let z = GridEdit.split(layout.zones, s, at: pos, vertical: vertical, minW: minW, minH: minH) {
            layout.zones = z
            if snapped { System.haptic() }
        }
    }

    // MARK: Canvas

    private func canvasDown(_ p: CGPoint) {
        guard let i = zoneIndex(at: p) else { focus = nil; return }
        let r = rect(layout.zones[i])
        if closeRect(r.insetBy(dx: 2, dy: 2)).contains(p) { deleteZone(i); return }
        var edges: Set<CanvasEdit.Edge> = []
        let grip: CGFloat = 10
        if p.x - r.minX < grip { edges.insert(.left) }
        if r.maxX - p.x < grip { edges.insert(.right) }
        if p.y - r.minY < grip { edges.insert(.top) }
        if r.maxY - p.y < grip { edges.insert(.bottom) }
        focus = i
        canvasDrag = (i, edges, p, r)
    }

    private func canvasDragged(_ p: CGPoint, _ c: (index: Int, edges: Set<CanvasEdit.Edge>, start: CGPoint, frame: CGRect)) {
        let rects = layout.zones.map(rect)
        let out: CGRect
        let snapped: Bool
        if c.edges.isEmpty {
            (out, snapped) = CanvasEdit.move(rects, c.index, to: c.frame.offsetBy(dx: p.x - c.start.x, dy: p.y - c.start.y), area: bounds)
        } else {
            (out, snapped) = CanvasEdit.resize(rects, c.index, edges: c.edges, to: p, area: bounds)
        }
        if snapped && !lastSnapped { System.haptic() }
        lastSnapped = snapped
        layout.zones[c.index] = UnitRect.of(out, in: bounds).rounded
    }

    func addZone() {
        let r = CanvasEdit.added(layout.zones.map(rect), area: bounds)
        layout.zones.append(UnitRect.of(r, in: bounds).rounded)
        focus = layout.zones.count - 1
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: L("New zone added")])
        needsDisplay = true
    }

    func deleteZone(_ i: Int) {
        guard layout.zones.indices.contains(i) else { return }
        layout.zones.remove(at: i)
        focus = nil
        needsDisplay = true
    }

    func merge() {
        guard let (z, i) = GridEdit.merge(layout.zones, selection) else { return }
        layout.zones = z
        selection = []
        focus = i
        needsDisplay = true
    }

    // MARK: Keyboard

    override func keyDown(with e: NSEvent) {
        let shiftKey = e.modifierFlags.contains(.shift)
        let fine = e.modifierFlags.contains(.option)
        let count = layout.zones.count + dividers.count
        switch e.keyCode {
        case 53: onCancel?(); return
        case 36, 76: onSave?(); return
        case 48: // Tab
            guard count > 0 else { return }
            focus = ((focus ?? -1) + (shiftKey ? count - 1 : 1)) % count
        case 51, 117: // Delete
            guard let f = focus else { return }
            if layout.type == .canvas { deleteZone(f) }
            else if f >= layout.zones.count, let z = GridEdit.remove(layout.zones, dividers[f - layout.zones.count]) { layout.zones = z; focus = nil }
        case 123, 124, 125, 126:
            let dir: Direction = [123: .left, 124: .right, 126: .up, 125: .down][e.keyCode]!
            guard let f = focus else { return }
            if layout.type == .canvas {
                let r = CanvasEdit.nudge(rect(layout.zones[f]), dir, resize: shiftKey, fine: fine, area: bounds)
                layout.zones[f] = UnitRect.of(r, in: bounds).rounded
            } else if f >= layout.zones.count {
                let d = dividers[f - layout.zones.count]
                let step = (fine ? 1.0 : 10.0) / Double(d.vertical ? bounds.width : bounds.height)
                let delta = (dir == .left || dir == .up) ? -step : step
                guard d.vertical == (dir == .left || dir == .right) else { return }
                let (z, clamped) = GridEdit.move(layout.zones, d, to: d.position + delta, minW: minW, minH: minH)
                if clamped { System.haptic() }
                layout.zones = z
            }
        default:
            if e.charactersIgnoringModifiers?.lowercased() == "s", layout.type == .grid, let f = focus, f < layout.zones.count {
                let z = layout.zones[f]
                let vertical = shiftKey
                if let n = GridEdit.split(layout.zones, f, at: vertical ? z.x + z.w / 2 : z.y + z.h / 2, vertical: vertical, minW: minW, minH: minH) { layout.zones = n }
            } else { super.keyDown(with: e) }
        }
        needsDisplay = true
    }

    // MARK: Self-test

    func simulateClick(_ p: CGPoint, shift: Bool = false) {
        selecting = zoneIndex(at: p)
        let (x, y) = unit(p)
        if let s = selecting, let z = GridEdit.split(layout.zones, s, at: shift ? x : y, vertical: shift, minW: minW, minH: minH) { layout.zones = z }
        selecting = nil
    }
    func simulateSelect(_ a: Int, _ b: Int) { selection = GridEdit.grow(layout.zones, [a, b]) }
}
