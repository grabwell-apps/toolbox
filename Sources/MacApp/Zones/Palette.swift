import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// The palette that pops up over a window's title button, the click option for that button, the overlay grid,
/// and the custom action chooser.
final class PaletteController {
    unowned let tool: ZonesTool
    init(tool: ZonesTool) { self.tool = tool }

    private var panel: NSPanel?
    private(set) var paletteWindow: WindowHandle?
    private var buttonFrame: CGRect?
    private var hoverTimer: Timer?
    private var hoverButton: CGRect?
    private var lastMove = Date.distantPast
    private var heldClick: WindowHandle?
    private var grid: GridOverlay?
    /// Frames before "Fill" so the next click puts them back.
    private var filledFrom: [String: CGRect] = [:]
    /// What was shown last (the self-test reads it).
    private(set) var lastShown: String?

    var s: ZonesSettings { tool.settings }
    var isShowing: Bool { panel?.isVisible == true || (System.selfTest && lastShown == "palette") }

    var buttonSubrole: String {
        switch s.paletteButton {
        case .close: return "AXCloseButton"
        case .minimize: return "AXMinimizeButton"
        case .zoom: return "AXZoomButton"
        }
    }

    func hide() {
        hoverTimer?.invalidate(); hoverTimer = nil
        panel?.orderOut(nil)
        paletteWindow = nil
        if lastShown == "palette" { lastShown = nil }
    }

    /// Returns false to hold the event back.
    func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        guard tool.partOn("palette") else { return true }
        let p = e.location
        switch type {
        case .mouseMoved:
            guard Date().timeIntervalSince(lastMove) > 0.06 else { return true }
            lastMove = Date()
            if let f = panelFrame, f.insetBy(dx: -12, dy: -12).contains(p) { return true }
            let t = System.target(at: p)
            if let t, t.buttonSubrole == buttonSubrole || (buttonSubrole == "AXZoomButton" && t.buttonSubrole == "AXFullScreenButton") {
                // macOS's own menu on the green button still shows while ⌘ is held.
                if e.flags.contains(.maskCommand) { return true }
                if hoverButton != t.buttonFrame {
                    hoverButton = t.buttonFrame
                    hoverTimer?.invalidate()
                    let w = t.window, bf = t.buttonFrame
                    hoverTimer = Timer.scheduledTimer(withTimeInterval: max(0.05, s.paletteDelay), repeats: false) { [weak self] _ in
                        self?.show(for: w, button: bf)
                    }
                }
            } else {
                hoverButton = nil
                hoverTimer?.invalidate()
                if isShowing, let bf = buttonFrame, !bf.insetBy(dx: -8, dy: -8).contains(p) { hide() }
            }
        case .leftMouseDown:
            guard s.titleClick != .normal, let t = System.target(at: p), t.buttonSubrole == buttonSubrole
                    || (buttonSubrole == "AXZoomButton" && t.buttonSubrole == "AXFullScreenButton") else { return true }
            heldClick = t.window
            return false
        case .leftMouseUp:
            guard let w = heldClick else { return true }
            heldClick = nil
            titleClick(w)
            return false
        default: break
        }
        return true
    }

    /// The chosen title button was clicked and its own action is replaced.
    func titleClick(_ w: WindowHandle) {
        switch s.titleClick {
        case .normal, .nothing: return
        case .fill:
            guard let f = w.frame, let d = tool.display(of: w) else { return }
            if let back = filledFrom[w.key], abs(f.width - d.visibleFrame.width) < 30 {
                filledFrom[w.key] = nil
                _ = System.setFrame(w, back)
            } else {
                filledFrom[w.key] = f
                tool.place(w, Placement.fill.rect(window: f, area: d.visibleFrame, gaps: s.gaps))
            }
        }
    }

    private var panelFrame: CGRect? {
        guard let p = panel, p.isVisible else { return nil }
        return Displays.flip(p.frame, mainHeight: System.mainHeight)
    }

    // MARK: The palette

    func show(for w: WindowHandle, button: CGRect?) {
        paletteWindow = w
        buttonFrame = button
        lastShown = "palette"
        if System.selfTest { return }
        let view = PaletteView(controller: self, size: CGFloat(s.paletteSize))
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let anchor = button ?? CGRect(origin: System.pointer, size: .zero)
        var f = CGRect(x: anchor.minX - 8, y: anchor.maxY + 4, width: size.width, height: size.height)
        if let d = tool.display(at: anchor.origin) { f = Displays.clamp(f, in: d.visibleFrame) }
        let p = panel ?? makePanel()
        panel = p
        p.contentView = host
        p.setFrame(System.appKitRect(f), display: true)
        p.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .popUpMenu
        p.hasShadow = true
        p.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        return p
    }

    /// A palette well was used.
    func use(_ item: PaletteItem, option: Bool, towards dir: Direction? = nil) {
        guard let w = paletteWindow else { return }
        hide()
        if item.id == "grid" { return showGrid(for: w, columns: s.gridColumns, rows: s.gridRows) }
        if item.id == "menu" { return showChooser(s.customActions, for: w) }
        if item.id.hasPrefix("placement."), let p = Placement(rawValue: String(item.id.dropFirst(10))) {
            var d = tool.display(of: w)
            if let dir, let from = d { d = Displays.neighbour(of: from, dir, in: tool.displays, loop: false) ?? from }
            tool.run(option ? p.withOption : p, on: w, display: d)
        } else if item.id.hasPrefix("custom."), let a = tool.customAction(String(item.id.dropFirst(7))) {
            tool.run(a, on: w)
        }
    }

    /// A rectangle drawn on the palette's small grid.
    func useMiniGrid(_ a: GridChooser.Cell, _ b: GridChooser.Cell) {
        guard let w = paletteWindow, let d = tool.display(of: w) else { return }
        hide()
        tool.place(w, s.gaps.apply(GridChooser.rect(a, b, columns: s.gridColumns, rows: s.gridRows, area: d.visibleFrame), in: d.visibleFrame))
    }

    func title(_ item: PaletteItem) -> String {
        if item.id == "grid" { return L("Grid") }
        if item.id == "menu" { return L("Custom actions") }
        if item.id.hasPrefix("placement."), let p = Placement(rawValue: String(item.id.dropFirst(10))) { return p.title }
        return tool.customAction(String(item.id.dropFirst(7)))?.displayName ?? L("Missing action")
    }

    func symbol(_ item: PaletteItem, option: Bool) -> String {
        if item.id == "grid" { return "square.grid.3x3" }
        if item.id == "menu" { return "list.bullet.rectangle" }
        if item.id.hasPrefix("placement."), let p = Placement(rawValue: String(item.id.dropFirst(10))) { return (option ? p.withOption : p).symbol }
        return tool.customAction(String(item.id.dropFirst(7)))?.kind.symbol ?? "questionmark"
    }

    // MARK: Overlay grid

    func showGridForFrontWindow() {
        guard let w = System.focusedWindow() else { return }
        showGrid(for: w, columns: s.gridColumns, rows: s.gridRows)
    }

    func showGrid(for w: WindowHandle, columns: Int, rows: Int) {
        lastShown = "grid"
        if System.selfTest { return }
        guard let d = tool.display(of: w) ?? tool.pointerDisplay else { return }
        grid?.close()
        grid = GridOverlay(tool: tool, window: w, display: d, columns: max(1, min(GridChooser.maxSize, columns)), rows: max(1, min(GridChooser.maxSize, rows)))
    }

    // MARK: Custom action chooser

    func showChooserForFrontWindow() {
        guard let w = System.focusedWindow() else { return }
        showChooser(s.customActions, for: w)
    }

    /// A pop-up menu at the pointer: arrows, Return, type to select, submenus for folders; a chain's submenu lists
    /// its steps (picking one continues the loop from the next step).
    func showChooser(_ items: [CustomAction], for w: WindowHandle) {
        lastShown = "chooser"
        let menu = chooserMenu(items, for: w)
        if System.selfTest { return }
        NSApp.activate()
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func chooserMenu(_ items: [CustomAction], for w: WindowHandle) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for a in items where !a.hiddenFromMenus {
            switch a.kind {
            case .separator: menu.addItem(.separator())
            case .header: menu.addItem(NSMenuItem.sectionHeader(title: a.displayName))
            case .folder:
                let i = NSMenuItem(title: a.displayName, action: nil, keyEquivalent: "")
                i.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
                i.submenu = chooserMenu(a.children, for: w)
                menu.addItem(i)
            case .chain:
                let run = ClosureMenuItem(title: a.displayName) { [weak self] in self?.tool.run(a, on: w) }
                run.image = NSImage(systemSymbolName: "link", accessibilityDescription: nil)
                let sub = NSMenu()
                sub.addItem(ClosureMenuItem(title: L("Run")) { [weak self] in self?.tool.run(a, on: w) })
                sub.addItem(.separator())
                for (i, step) in ActionEngine.steps(a).enumerated() {
                    sub.addItem(ClosureMenuItem(title: step.displayName) { [weak self] in
                        guard let self else { return }
                        self.tool.loops.pick(a, step: i, window: w.key)
                        self.tool.run(step, on: w)
                    })
                }
                run.submenu = sub
                menu.addItem(run)
            default:
                let i = ClosureMenuItem(title: a.displayName) { [weak self] in self?.tool.run(a, on: w) }
                i.image = NSImage(systemSymbolName: a.kind.symbol, accessibilityDescription: nil)
                menu.addItem(i)
            }
        }
        if menu.items.isEmpty { menu.addItem(withTitle: L("No custom actions yet"), action: nil, keyEquivalent: "").isEnabled = false }
        return menu
    }
}

/// The palette: wells with the standard places, the grid, the custom actions menu and the user's own actions,
/// plus a small grid to draw a place on.
struct PaletteView: View {
    let controller: PaletteController
    let size: CGFloat
    @State private var option = NSEvent.modifierFlags.contains(.option)
    @State private var dragDir: [String: Direction] = [:]
    @State private var miniStart: GridChooser.Cell?
    @State private var miniEnd: GridChooser.Cell?
    let timer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    var body: some View {
        let s = controller.tool.settings
        let items = s.paletteItems.filter { !$0.hidden }
        VStack(spacing: 6) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(size + 6), spacing: 4), count: min(max(1, items.count), 7)), spacing: 4) {
                ForEach(items) { item in
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: controller.symbol(item, option: option))
                            .font(.system(size: size * 0.55))
                            .frame(width: size, height: size)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)))
                        if let d = dragDir[item.id] {
                            Image(systemName: d == .left ? "arrow.left" : d == .right ? "arrow.right" : d == .up ? "arrow.up" : "arrow.down")
                                .font(.system(size: max(8, size * 0.3), weight: .bold)).foregroundStyle(Color.accentColor)
                        }
                    }
                    .help(controller.title(item))
                    .accessibilityLabel(controller.title(item))
                    .onTapGesture { controller.use(item, option: option) }
                    .onHover { inside in
                        // "Open the custom actions menu on hover": resting on the menu well opens it without a click.
                        if inside && item.id == "menu" && s.customMenuOnHover { controller.use(item, option: false) }
                    }
                    .gesture(DragGesture(minimumDistance: 8).onChanged { v in
                        guard item.id.hasPrefix("placement.") else { return }
                        let t = v.translation
                        if hypot(t.width, t.height) > 24 {
                            dragDir[item.id] = abs(t.width) > abs(t.height) ? (t.width < 0 ? .left : .right) : (t.height < 0 ? .up : .down)
                        } else {
                            dragDir[item.id] = nil
                        }
                    }.onEnded { v in
                        let d = dragDir[item.id]
                        dragDir[item.id] = nil
                        if hypot(v.translation.width, v.translation.height) < 24 { controller.use(item, option: true) }
                        else { controller.use(item, option: option, towards: d) }
                    })
                }
            }
            miniGrid(s)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
        .onReceive(timer) { _ in option = NSEvent.modifierFlags.contains(.option) }
    }

    func miniGrid(_ s: ZonesSettings) -> some View {
        let cols = max(1, min(12, s.gridColumns)), rows = max(1, min(8, s.gridRows))
        let cell: CGFloat = max(10, size / 3)
        let w = CGFloat(cols) * cell, h = CGFloat(rows) * cell
        func at(_ p: CGPoint) -> GridChooser.Cell { GridChooser.cell(at: p, columns: cols, rows: rows, area: CGRect(x: 0, y: 0, width: w, height: h)) }
        return Canvas { ctx, sz in
            for r in 0..<rows { for c in 0..<cols {
                let rect = CGRect(x: CGFloat(c) * cell + 1, y: CGFloat(r) * cell + 1, width: cell - 2, height: cell - 2)
                var on = false
                if let a = miniStart, let b = miniEnd {
                    on = (min(a.col, b.col)...max(a.col, b.col)).contains(c) && (min(a.row, b.row)...max(a.row, b.row)).contains(r)
                }
                ctx.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(on ? .accentColor : .primary.opacity(0.12)))
            } }
        }
        .frame(width: w, height: h)
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            if miniStart == nil { miniStart = at(v.startLocation) }
            miniEnd = at(v.location)
        }.onEnded { _ in
            if let a = miniStart, let b = miniEnd {
                // The palette's grid has its own size when the standard grid is bigger than fits.
                let sx = Double(s.gridColumns) / Double(cols), sy = Double(s.gridRows) / Double(rows)
                controller.useMiniGrid(GridChooser.Cell(Int(Double(a.col) * sx), Int(Double(a.row) * sy)),
                                       GridChooser.Cell(Int(Double(b.col + 1) * sx) - 1, Int(Double(b.row + 1) * sy) - 1))
            }
            miniStart = nil; miniEnd = nil
        })
        .accessibilityLabel(L("Draw a place on the grid"))
    }
}

/// The full-screen grid: drag a rectangle, or move a cell with the arrows and extend it with ⇧-arrows; Return
/// applies, Escape cancels, "," opens the settings.
final class GridOverlay: NSObject {
    let tool: ZonesTool
    let window: WindowHandle
    let display: DisplayInfo
    let columns: Int, rows: Int
    private var panel: KeyPanel?
    private var view: GridOverlayView?

    init(tool: ZonesTool, window: WindowHandle, display: DisplayInfo, columns: Int, rows: Int) {
        self.tool = tool; self.window = window; self.display = display; self.columns = columns; self.rows = rows
        super.init()
        let area = display.visibleFrame
        let start = GridChooser.startCell(tool.settings.gridStart, window: window.frame, pointer: System.pointer, columns: columns, rows: rows, area: area)
        let p = KeyPanel(contentRect: System.appKitRect(area), styleMask: [.borderless], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .popUpMenu
        p.isReleasedWhenClosed = false
        let v = GridOverlayView(frame: CGRect(origin: .zero, size: area.size))
        v.columns = columns; v.rows = rows; v.a = start; v.b = start; v.style = tool.settings.outline
        v.done = { [weak self] apply in self?.finish(apply) }
        v.openSettings = { [weak self] in self?.close(); self?.tool.controller?.openSettings("zones") }
        p.contentView = v
        panel = p
        view = v
        NSApp.activate()
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(v)
    }

    func finish(_ apply: Bool) {
        guard let v = view else { return }
        let area = display.visibleFrame
        if apply { tool.place(window, tool.settings.gaps.apply(GridChooser.rect(v.a, v.b, columns: columns, rows: rows, area: area), in: area), zone: nil) }
        close()
    }

    func close() { panel?.orderOut(nil); panel = nil; view = nil }
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class GridOverlayView: NSView {
    var columns = 6, rows = 4
    var a = GridChooser.Cell(0, 0), b = GridChooser.Cell(0, 0)
    var style: OutlineStyle = .accent
    var done: ((Bool) -> Void)?
    var openSettings: (() -> Void)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func cell(_ p: CGPoint) -> GridChooser.Cell { GridChooser.cell(at: p, columns: columns, rows: rows, area: bounds) }

    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(0.25).setFill()
        bounds.fill()
        let cw = bounds.width / CGFloat(columns), rh = bounds.height / CGFloat(rows)
        let sel = GridChooser.rect(a, b, columns: columns, rows: rows, area: bounds)
        for r in 0..<rows { for c in 0..<columns {
            let rect = CGRect(x: CGFloat(c) * cw, y: CGFloat(r) * rh, width: cw, height: rh).insetBy(dx: 3, dy: 3)
            let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            (sel.intersects(rect) ? NSColor.controlAccentColor.withAlphaComponent(0.45) : NSColor.white.withAlphaComponent(0.12)).setFill()
            path.fill()
            (style == .blackAndWhite ? NSColor.black : NSColor.white).withAlphaComponent(0.6).setStroke()
            path.lineWidth = 1
            path.stroke()
        } }
        let hint = L("Drag or use the arrow keys (⇧ extends) · Return places the window · Escape cancels · , opens settings") as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: NSColor.white]
        let sz = hint.size(withAttributes: attrs)
        let box = CGRect(x: bounds.midX - sz.width / 2 - 12, y: bounds.maxY - sz.height - 40, width: sz.width + 24, height: sz.height + 12)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        hint.draw(at: CGPoint(x: box.minX + 12, y: box.minY + 6), withAttributes: attrs)
    }

    override func mouseDown(with e: NSEvent) { a = cell(convert(e.locationInWindow, from: nil)); b = a; needsDisplay = true }
    override func mouseDragged(with e: NSEvent) { b = cell(convert(e.locationInWindow, from: nil)); needsDisplay = true }
    override func mouseUp(with e: NSEvent) { b = cell(convert(e.locationInWindow, from: nil)); done?(true) }

    override func keyDown(with e: NSEvent) {
        let shift = e.modifierFlags.contains(.shift)
        let dir: Direction? = [123: .left, 124: .right, 126: .up, 125: .down][e.keyCode]
        if let dir {
            if shift { b = GridChooser.step(b, dir, columns: columns, rows: rows) }
            else { a = GridChooser.step(a, dir, columns: columns, rows: rows); b = a }
            needsDisplay = true
        } else if e.keyCode == 36 || e.keyCode == 76 { done?(true) }
        else if e.keyCode == 53 { done?(false) }
        else if e.charactersIgnoringModifiers == "," { openSettings?() }
        else { super.keyDown(with: e) }
    }
}
