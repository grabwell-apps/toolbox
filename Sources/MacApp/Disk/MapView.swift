import AppKit
import SwiftUI
import ToolboxCore

/// The treemap or sunburst, drawn with MapRenderer. Click selects, double-click zooms in, right-click offers actions.
struct MapView: NSViewRepresentable {
    @ObservedObject var doc: SpaceDocument
    let revision: Int

    func makeNSView(context: Context) -> MapNSView { let v = MapNSView(); v.doc = doc; v.clipsToBounds = true; return v }
    func updateNSView(_ v: MapNSView, context: Context) {
        v.doc = doc
        v.focusMaybeChanged()
        v.invalidate()
    }
}

final class MapNSView: NSView, NSDraggingSource, NSViewToolTipOwner {
    weak var doc: SpaceDocument?
    private var tiles: [MapTile] = []
    private var free: CGRect?
    private var arcs: [MapArc] = []
    private var bubbles: [MapBubble] = []
    private var laidOut: (CGSize, Int32, Int, MapOptions, String)?
    private var downAt: (CGPoint, Int32)?
    private var hoverNode: Int32?
    private var tracking: NSTrackingArea?
    private var purgeableRect: CGRect?
    private var shownFocus: Int32 = -1
    private var scrollSum: CGFloat = 0
    private var pinchSum: CGFloat = 0
    private var zoomAnim: (image: NSImage, from: CGRect, to: CGRect, start: Date)?
    private var animTimer: Timer?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func invalidate() { laidOut = nil; needsDisplay = true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(t)
        tracking = t
    }

    private func layout(_ t: SpaceTree, _ d: SpaceDocument) {
        let o = d.settings.map
        let key = (bounds.size, d.focus, d.revision, o, (d.filterID ?? "") + "|" + (d.maskID ?? ""))
        if let l = laidOut, l.0 == key.0, l.1 == key.1, l.2 == key.2, l.3 == key.3, l.4 == key.4 { return }
        laidOut = key
        let mask = d.maskTest
        tiles = []; free = nil; arcs = []; bubbles = []; purgeableRect = nil
        switch o.style {
        case .treemap:
            // Free space, and (with the option) purgeable space as its own part of that tile.
            let purge = o.splitPurgeable ? (t.volume?.purgeable ?? 0) : 0
            let freeBytes = o.showFreeSpace && d.focus == 0 ? (t.volume?.free ?? 0) + purge : 0
            let r = MapLayout.treemap(t, root: d.focus, bounds: bounds, options: o, freeSpace: freeBytes, masked: mask)
            tiles = r.tiles; free = r.free; purgeableRect = nil
            if let f = r.free, purge > 0 {
                let parts = FreeTiles.split(f, free: t.volume?.free ?? 0, purgeable: purge)
                free = parts.free; purgeableRect = parts.purgeable
            }
        case .sunburst:
            arcs = MapLayout.sunburst(t, root: d.focus, rings: o.sunburstRings, measure: o.measure)
        case .bubbles:
            bubbles = MapLayout.bubbles(t, root: d.focus, bounds: bounds, options: o, masked: mask)
        }
    }

    override func draw(_ dirty: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        guard let d = doc, let t = d.shown, t.count > 0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        layout(t, d)
        var marks = MapRenderer.Marks()
        marks.selected = d.selection
        if let h = hoverNode { marks.outlined = t.ancestors(h).filter { $0 != d.focus } }
        if !d.mapSearch.isEmpty { marks.highlighted = SpaceOutline.matchingFiles(t, root: d.focus, text: d.mapSearch) }
        marks.purgeable = purgeableRect
        MapRenderer.draw(t, root: d.focus, in: ctx, size: bounds.size, options: d.settings.map, tiles: tiles, free: free, arcs: arcs, marks: marks,
                         masked: d.maskTest, bubbles: bubbles)
        drawZoom()
    }

    func node(at p: CGPoint) -> Int32? {
        guard let d = doc else { return nil }
        if d.settings.map.style == .treemap { return MapLayout.tile(at: p, in: tiles)?.node }
        if d.settings.map.style == .bubbles {
            guard let b = MapLayout.bubble(at: p, in: bubbles) else { return nil }
            return b.node >= 0 ? b.node : b.parent
        }
        let centre = CGPoint(x: bounds.midX, y: bounds.midY)
        let hit = MapLayout.arc(at: p, centre: centre, ringWidth: MapRenderer.ringWidth(size: bounds.size, rings: d.settings.map.sunburstRings), arcs: arcs)
        if hit.ring == 0 { return d.focus }
        guard let a = hit.arc, a.node >= 0 else { return nil }
        return a.node
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil)
        guard let d = doc, let n = node(at: p) else { return }
        downAt = (p, n)
        if e.clickCount == 2 {
            if d.settings.map.style == .sunburst && n == d.focus { d.zoomOut() } else { d.zoom(into: n) }
        } else { d.select(n) }
    }

    override func mouseMoved(with e: NSEvent) {
        guard let d = doc, let t = d.shown else { return }
        let p = convert(e.locationInWindow, from: nil)
        let n = node(at: p)
        if n != hoverNode {
            hoverNode = n
            tipText = n.map { "\(t.path($0))\n\(d.size(t.value($0, d.measure)))" }
            placeTip(at: p)
            needsDisplay = true
        } else if tipText != nil && !tipRect.contains(p) {
            placeTip(at: p)
        }
    }

    // The tooltip lives in a small area around the pointer (BUG 30): macOS shows it there and hides it as soon as
    // the pointer moves on; a whole-view tooltip changed on every move was shown at stale places and stayed.
    private var tipText: String?
    private var tipRect = NSRect.zero

    private func placeTip(at p: CGPoint) {
        removeAllToolTips()
        tipRect = .zero
        guard tipText != nil else { return }
        tipRect = NSRect(x: p.x - 12, y: p.y - 12, width: 24, height: 24)
        addToolTip(tipRect, owner: self, userData: nil)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        tipText ?? ""
    }

    override func mouseExited(with event: NSEvent) { hoverNode = nil; tipText = nil; removeAllToolTips(); tipRect = .zero; needsDisplay = true }

    /// Dragging a tile out to Finder or another app (only with "Drag items out of the map" on; copies only).
    override func mouseDragged(with e: NSEvent) {
        guard let d = doc, let (start, n) = downAt else { return }
        let p = convert(e.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) > 4, let u = d.dragURL(n) else { return }
        downAt = nil
        System.dragFiles([u], from: self, event: e, source: self)
    }

    override func mouseUp(with event: NSEvent) { downAt = nil }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    override func menu(for e: NSEvent) -> NSMenu? {
        guard let d = doc, let n = node(at: convert(e.locationInWindow, from: nil)) else { return nil }
        d.select(n)
        return SpaceMenus.menu(d, nodes: [n])
    }

    override func keyDown(with e: NSEvent) {
        guard let d = doc else { return super.keyDown(with: e) }
        switch e.keyCode {
        case 36: if let s = d.selection { d.zoom(into: s) }          // Return
        case 51: d.zoomOut()                                          // Delete key = up a level
        case 49: if let s = d.selection { d.quickLook([s]) }         // Space = Quick Look
        case 123: move(.left)
        case 124: move(.right)
        case 125: move(.down)
        case 126: move(.up)
        default: super.keyDown(with: e)
        }
    }

    /// Arrow keys move the selection to the neighbouring tile.
    func move(_ dir: MapNeighbour.Direction) {
        guard let d = doc, d.settings.map.style == .treemap else { return }
        let from = d.selection ?? tiles.first { !$0.isFrame }?.node ?? d.focus
        if let n = MapNeighbour.next(from: from, in: tiles, direction: dir) { d.select(n); needsDisplay = true }
    }

    /// Pinching zooms in (into the selection or the item under the pointer) or out.
    override func magnify(with e: NSEvent) {
        guard let d = doc else { return }
        pinchSum += e.magnification
        if e.phase == .ended || e.phase == .cancelled { pinchSum = 0; return }
        if pinchSum > 0.35 {
            pinchSum = 0
            let p = convert(e.locationInWindow, from: nil)
            if let n = node(at: p) ?? d.selection, n != d.focus { d.zoom(into: n) }
        } else if pinchSum < -0.35 { pinchSum = 0; d.zoomOut() }
    }

    /// The scroll wheel moves the selection out to the enclosing folders and back in.
    override func scrollWheel(with e: NSEvent) {
        guard let d = doc, d.selection != nil else { return super.scrollWheel(with: e) }
        scrollSum += e.scrollingDeltaY
        if e.phase == .ended { scrollSum = 0 }
        if scrollSum > 12 { scrollSum = 0; d.selectParent() } else if scrollSum < -12 { scrollSum = 0; d.selectChild() }
        needsDisplay = true
    }

    /// Animated zoom: the old picture grows into the new folder (or shrinks into its tile when going out).
    func focusMaybeChanged() {
        guard let d = doc else { return }
        let old = shownFocus
        shownFocus = d.focus
        guard old >= 0, old != d.focus, d.settings.map.animatedZoom, d.settings.map.style == .treemap, !System.selfTest, window != nil,
              let t = d.shown, bounds.width > 20, bounds.height > 20, let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return }
        cacheDisplay(in: bounds, to: rep)
        let oldTiles = tiles
        laidOut = nil
        layout(t, d)
        let zoomIn = oldTiles.first { $0.node == d.focus }?.rect
        let zoomOutTo = zoomIn == nil ? tiles.first { $0.node == old }?.rect : nil
        guard let target = zoomIn ?? zoomOutTo, target.width > 1, target.height > 1 else { return }
        let img = NSImage(size: bounds.size); img.addRepresentation(rep)
        let to: CGRect
        if let r = zoomIn {
            let sx = bounds.width / r.width, sy = bounds.height / r.height
            to = CGRect(x: bounds.minX - (r.minX - bounds.minX) * sx, y: bounds.minY - (r.minY - bounds.minY) * sy, width: bounds.width * sx, height: bounds.height * sy)
        } else { to = target }
        zoomAnim = (img, bounds, to, Date())
        animTimer?.invalidate()
        animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            guard let self, let a = self.zoomAnim, Date().timeIntervalSince(a.start) < MapNSView.zoomTime else { t.invalidate(); self?.zoomAnim = nil; self?.needsDisplay = true; return }
            self.needsDisplay = true
        }
    }

    static let zoomTime = 0.28
    private func drawZoom() {
        guard let a = zoomAnim else { return }
        let p = min(1, Date().timeIntervalSince(a.start) / MapNSView.zoomTime)
        let e = 1 - pow(1 - p, 3)
        func lerp(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * e }
        let r = CGRect(x: lerp(a.from.minX, a.to.minX), y: lerp(a.from.minY, a.to.minY), width: lerp(a.from.width, a.to.width), height: lerp(a.from.height, a.to.height))
        a.image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1 - p, respectFlipped: true, hints: nil)
    }
}

/// The right-click menu shared by the tree and the map.
enum SpaceMenus {
    static func menu(_ d: SpaceDocument, nodes: [Int32]) -> NSMenu {
        let m = NSMenu()
        guard let t = d.shown, let n = nodes.first else { return m }
        func add(_ title: String, _ enabled: Bool = true, _ f: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, action: f)
            i.isEnabled = enabled
            m.addItem(i)
        }
        add(L("Open")) { nodes.forEach { d.open($0) } }
        add(L("Quick Look")) { d.quickLook(nodes) }
        add(L("Show in Finder")) { nodes.forEach { d.reveal($0) } }
        add(L("Get Info")) { System.getInfo(URL(fileURLWithPath: t.path(n))) }
        add(L("Make Alias"), nodes.count == 1) { d.makeAlias(n) }
        add(L("Tags…"), nodes.count == 1) { d.editTags(n) }
        add(L("Compress")) { d.compress(nodes) }
        if t.isFolder(n) { add(L("Open in Terminal")) { System.openTerminal(at: URL(fileURLWithPath: t.path(n))) } }
        m.addItem(.separator())
        add(L("Zoom In"), t.isFolder(n)) { d.zoom(into: n) }
        add(L("Rescan This Folder"), t.isFolder(n) && !d.isScanning && d.tree?.loadedFromFile != true) { d.rescan(n) }
        m.addItem(.separator())
        add(L("Copy Path")) { d.copyPaths(nodes) }
        add(L("Copy Sizes")) { d.copySizes(nodes) }
        m.addItem(.separator())
        let fromDisk = d.tree?.loadedFromFile != true || d.indexFolder != nil
        add(L("Copy"), fromDisk) { d.copyItems(nodes) }
        add(L("Cut"), fromDisk) { d.cutItems(nodes) }
        add(L("Paste"), fromDisk && d.canPaste) { d.paste(into: n) }
        add(L("Rename…"), fromDisk && nodes.count == 1) { d.renameItem(n) }
        add(L("New Folder…"), fromDisk) { d.newFolder(in: n) }
        m.addItem(.separator())
        let refusal = nodes.compactMap { d.refusal($0) }.first
        add(L("Add to Collector"), refusal == nil) { d.addToCollector(nodes) }
        add(L("Move to Trash"), refusal == nil) { d.remove(nodes, permanently: false) }
        if let r = refusal { let i = NSMenuItem(title: r, action: nil, keyEquivalent: ""); i.isEnabled = false; m.addItem(i) }
        return m
    }
}
