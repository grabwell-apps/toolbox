import AppKit
import ToolboxCore
import UniformTypeIdentifiers

/// Drawing and zoom on the display under the pointer: one panel, one board, the rules of every key and click.
/// Modes: zoom (looking around a still picture), drawing (the panel takes the mouse and keys), lingering (drawings
/// left over the live screen while clicks pass through), idle.
final class DrawSession {
    enum Mode: Equatable { case idle, zoom, drawing, lingering }
    enum Start { case tap, hold }

    unowned let tool: PresenterTool
    private(set) var mode: Mode = .idle
    private(set) var panel: DrawPanel?
    private(set) var display: DisplayInfo?
    var canvas: DrawCanvas? { panel?.canvas }
    /// A still picture under the drawings (frozen or zoomed).
    private(set) var frozen = false
    private(set) var level = 1.0
    private var targetLevel = 1.0
    private var animFrom = 1.0
    private var animStart: TimeInterval?
    /// Where the pointer was last (local points), for panning the zoom.
    private(set) var pointer = CGPoint.zero
    /// Drawing began from a zoomed view (right click goes back to looking around).
    private(set) var zoomedDraw = false
    /// When the draw shortcut went down, and whether it was a hold.
    private var pressedAt: TimeInterval?
    private(set) var startedByHold = false
    var tabHeld = false
    private var lingerUntil: TimeInterval?
    private var timer: Timer?
    private var dragStart: CGPoint?
    private var paletteDrag: (CGPoint, CGPoint)?
    private var shapeByPalette = false
    private(set) var lastMessage = ""
    private var toastUntil: TimeInterval = 0
    /// Auto-erase turned on or off with a ⌃ tap for this session (nil = as in Settings).
    var sessionAutoErase: AutoErase?
    var ctrlDownAt: TimeInterval?
    /// ⇧⌘C / ⇧⌘S wait for a dragged area (true = save).
    var pendingCrop: Bool?
    var cropStart: CGPoint?
    var selectStart: CGPoint?

    init(tool: PresenterTool) { self.tool = tool }

    var settings: DrawSettings { tool.settings.draw }
    var fillOpacity: Double { settings.fillOpacity }
    var now: TimeInterval { tool.now }
    var isActive: Bool { mode != .idle }
    var board: DrawBoard { canvas?.board ?? DrawBoard() }

    // MARK: Opening and closing

    /// Makes the panel on the display under the pointer.
    private func open() {
        let displays = System.displays()
        let p = System.pointer
        guard let d = Displays.at(p, in: displays) ?? displays.first else { return }
        display = d
        let panel = DrawPanel(frame: System.appKitRect(d.frame))
        panel.canvas.session = self
        panel.canvas.smooth = tool.settings.zoom.smooth
        panel.canvas.fontName = tool.settings.fontName
        panel.canvas.fontBold = tool.settings.fontBold
        panel.canvas.color = settings.color
        panel.canvas.penWidth = settings.width
        panel.canvas.showPalette = settings.showPalette
        if settings.rememberDrawings, let saved = tool.savedDrawings { panel.canvas.board.restore(saved) }
        self.panel = panel
        pointer = CGPoint(x: p.x - d.frame.minX, y: p.y - d.frame.minY)
    }

    private func show(key: Bool) {
        guard let panel else { return }
        panel.takesKeys = key
        panel.ignoresMouseEvents = !key
        System.showOverlay(panel, name: key ? "draw" : "draw drawings", key: key)
        if key, !System.selfTest { panel.makeFirstResponder(panel.canvas) }
        startTimer()
    }

    /// Ends everything: drawings are kept for next time when that is chosen, else they go.
    func close() {
        if let c = canvas, settings.rememberDrawings { tool.saveDrawings(c.board.page) }
        System.hideOverlay(panel, name: "draw")
        panel = nil
        mode = .idle
        frozen = false
        zoomedDraw = false
        level = 1
        lingerUntil = nil
        pressedAt = nil
        startedByHold = false
        sessionAutoErase = nil
        pendingCrop = nil; cropStart = nil; selectStart = nil; ctrlDownAt = nil
        timer?.invalidate(); timer = nil
        tool.drawChanged()
    }

    // MARK: Draw shortcut (tap or hold)

    /// The draw shortcut went down.
    func drawPressed() {
        pressedAt = now
        startedByHold = false
        switch mode {
        case .zoom: return message(L("Click to draw on the zoomed screen."))   // the shortcut does nothing while zoomed
        case .drawing: return leaveDrawing()                                       // the shortcut again ends drawing
        case .lingering:
            mode = .drawing
            lingerUntil = nil
            show(key: true)
        case .idle:
            open()
            if settings.freezeScreen {
                guard let d = display else { return }
                System.captureScreen(d) { [weak self] img in
                    guard let self else { return }
                    guard let img else {
                        self.tool.status = L("Drawing on a still picture needs Screen Recording (General › Permissions); drawing over the live screen instead.")
                        return self.beginDrawing()
                    }
                    self.canvas?.background = img
                    self.frozen = true
                    self.beginDrawing()
                }
            } else { beginDrawing() }
        }
        tool.drawChanged()
    }

    private func beginDrawing() {
        mode = .drawing
        updateHint()
        show(key: true)
        tool.drawChanged()
    }

    /// The draw shortcut was let go: a short tap keeps drawing on; after a hold, drawing ends.
    func drawReleased() {
        guard let t = pressedAt else { return }
        pressedAt = nil
        guard mode == .drawing, now - t >= Double(settings.tapMs) / 1000 else { return }
        startedByHold = true
        if let c = canvas, c.current != nil { mouseUp(c.current?.points.last ?? pointer) }
        commitText()
        if frozen { return close() }
        linger()
    }

    /// Live drawings stay over the screen, clicks pass through; they go after the set time (0 = until cleared).
    private func linger() {
        mode = .lingering
        canvas?.showHelp = false
        canvas?.hint = nil
        canvas?.showPalette = false
        let keep = settings.keepAfterReleaseSeconds
        lingerUntil = keep > 0 ? now + Double(keep) : nil
        if board.isEmpty { return close() }
        show(key: false)
        tool.drawChanged()
    }

    /// Right click or the shortcut while drawing.
    func leaveDrawing() {
        guard mode == .drawing else { return }
        commitText()
        if zoomedDraw { mode = .zoom; zoomedDraw = false; canvas?.showPalette = false; canvas?.hint = nil; return tool.drawChanged() }
        if frozen { return close() }
        linger()
    }

    /// Clear Drawings (menu, shortcut, command line).
    func clearDrawings() {
        tool.saveDrawings(nil)
        guard let c = canvas else { return }
        c.board.eraseAll()
        if mode == .lingering { close() }
    }

    // MARK: Zoom

    func startZoom(level requested: Double? = nil) {
        if mode == .zoom { return close() }   // the shortcut again leaves zoom
        if mode != .idle { close() }
        open()
        guard let d = display else { return }
        System.captureScreen(d) { [weak self] img in
            guard let self else { return }
            guard let img else {
                self.panel = nil
                self.mode = .idle
                self.tool.status = L("Zoom needs Screen Recording to take a still picture of the screen. Allow it under Presenter Tools › Permissions, then try again.")
                self.tool.openPage()
                return
            }
            self.canvas?.background = img
            self.frozen = true
            self.mode = .zoom
            self.targetLevel = requested ?? self.tool.settings.zoom.initialLevel
            if self.tool.settings.zoom.animate && !System.reduceMotion {
                self.animFrom = 1
                self.level = 1
                self.animStart = self.now
            } else { self.level = self.targetLevel }
            self.applyZoom()
            self.show(key: true)
            self.tool.drawChanged()
        }
    }

    /// The visible part of the picture follows the pointer while looking around; it stays put while drawing.
    func applyZoom() {
        guard let c = canvas, let d = display else { return }
        c.source = level <= 1.0001 ? nil : ZoomMath.sourceRect(pointer: pointer, screen: d.frame.size, level: level)
    }

    func zoomStep(up: Bool) {
        guard mode == .zoom else { return }
        let to = ZoomMath.step(animStart == nil ? level : targetLevel, up: up)
        if tool.settings.zoom.animate && !System.reduceMotion { animFrom = level; animStart = now } else { level = to }
        targetLevel = to
        applyZoom()
        tool.drawChanged()
    }

    /// One animation frame (every 10 ms while animating; the self-test calls it with its own clock).
    func tick() {
        let t = now
        if let s = animStart {
            let e = t - s
            level = ZoomMath.animated(from: animFrom, to: targetLevel, elapsed: e)
            if e >= ZoomMath.animationSeconds { level = targetLevel; animStart = nil }
            applyZoom()
        }
        if let until = lingerUntil, t >= until { close() ; return }
        let erase = sessionAutoErase ?? settings.autoErase
        if erase != .never, let c = canvas {
            var b = c.board
            if b.prune(now: t, erase, seconds: settings.autoEraseSeconds) { c.board = b; c.selection = c.selection.intersection(b.items.map(\.id)) }
        }
        if toastUntil > 0 && t >= toastUntil { canvas?.toast = nil; toastUntil = 0 }
        checkPassThrough()
        if mode == .lingering, board.isEmpty { close() }
    }

    var isAnimating: Bool { animStart != nil }

    private func startTimer() {
        guard !System.selfTest, timer == nil else { return }
        let t = Timer(timeInterval: ZoomMath.frameInterval, repeats: true) { [weak self] _ in self?.frameTick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Runs every 10 ms while animating, otherwise every 10th tick (100 ms) for pass-through, auto-erase and timers.
    private var slowCount = 0
    private func frameTick() {
        slowCount += 1
        if isAnimating || slowCount >= 10 { slowCount = 0; tick() }
    }

    // MARK: Letting clicks through (live drawing only)

    func checkPassThrough() {
        guard mode == .drawing, !frozen, let panel, let c = canvas else { return }
        let m = System.currentModifiers
        let held: Bool
        switch settings.passThrough {
        case .fn: held = m.contains(.fn)
        case .capsLock: held = m.contains(.capsLock)
        case .none: held = false
        }
        guard held != c.passingThrough else { return }
        c.passingThrough = held
        panel.ignoresMouseEvents = held
        if !held { System.showOverlay(panel, name: "draw", key: true) }
    }

    // MARK: Mouse

    func pointerMoved(_ p: CGPoint) {
        // Choosing an area (⇧⌘C / ⇧⌘S): the view holds still, so the area is the part you see (BUG 47).
        if pendingCrop != nil { canvas?.hintPoint = p; return }
        pointer = p
        if mode == .zoom { applyZoom() }
        canvas?.hintPoint = p
    }

    /// The stroke began with the click that left zoom for drawing (dropped if it's only a click).
    private var strokeFromZoomClick = false

    func mouseDown(_ p: CGPoint, mods: KeyMods, tab: Bool, secondary: Bool) {
        guard let c = canvas else { return }
        ctrlDownAt = nil
        if secondary { return rightClick() }
        if pendingCrop != nil, mode == .drawing || mode == .zoom { cropStart = p; c.cropRect = CGRect(origin: p, size: .zero); return }
        if let b = c.paletteButton(at: p), mode == .drawing { return palette(b, at: p) }
        var fromZoom = false
        if mode == .zoom {
            // Left click while zoomed starts drawing on the zoomed view, and a press that drags draws at once (BUG 55
            // in run 12: the first stroke after Zoom In was only the switch to drawing). A plain click leaves no dot.
            mode = .drawing
            zoomedDraw = true
            c.showPalette = settings.showPalette
            updateHint()
            tool.drawChanged()
            fromZoom = true
        }
        guard mode == .drawing else { return }
        // Text and the eraser wait for a click of their own.
        if fromZoom && (c.tool == .text || c.tool == .eraser || mods.contains(.command)) { return }
        strokeFromZoomClick = fromZoom
        if c.text != nil { commitText(); return }
        if mods.contains(.command) { selectStart = p; c.marquee = CGRect(origin: p, size: .zero); return }
        if !c.selection.isEmpty { c.selection = [] }
        if c.tool == .text { return startText(at: p, right: mods.contains(.shift)) }
        if c.tool == .eraser {
            if let hit = c.board.item(at: p) { c.board.remove(hit.id) }
            return
        }
        guard let shape = ShapeRules.shape(control: mods.contains(.control), shift: mods.contains(.shift), tab: tab, tool: c.tool) else { return }
        shapeByPalette = ShapeRules.chosenByPalette(control: mods.contains(.control), shift: mods.contains(.shift), tab: tab)
        var item = DrawItem(id: 0, shape: shape, points: [p], color: c.penHex, width: Double(c.penWidth), created: now)
        item.highlighter = c.highlighter && shape != .blur
        item.gradientTo = c.gradientTo
        item.filled = mods.contains(.option)
        if tool.blurPen > 0 && shape == .freehand {
            item.shape = .blur
            item.blur = tool.blurPen
        }
        if shape != .freehand && item.shape != .blur { item.points = [p, p] }
        c.current = item
        dragStart = p
    }

    func mouseDragged(_ p: CGPoint, shift: Bool, pressure: Double = 1) {
        guard let c = canvas else { return }
        if let s = cropStart { c.cropRect = DrawGeometry.rect([s, p]); return }
        pointer = p
        if let s = selectStart { c.marquee = DrawGeometry.rect([s, p]); return }
        if let (start, offset) = paletteDrag {
            c.paletteOffset = CGPoint(x: offset.x + p.x - start.x, y: offset.y + p.y - start.y)
            return
        }
        guard var item = c.current, let s = dragStart else { return }
        switch item.shape {
        case .freehand, .blur: item.points.append(p)
        default:
            item.points = [s, shift && shapeByPalette ? DrawGeometry.constrain(s, p, shape: item.shape) : p]
        }
        c.current = item
        c.hintPoint = p
    }

    func mouseUp(_ p: CGPoint) {
        paletteDrag = nil
        if let s = cropStart, let save = pendingCrop {
            cropStart = nil; pendingCrop = nil
            canvas?.cropRect = nil
            return finishCrop(DrawGeometry.rect([s, p]), save: save)
        }
        if let s = selectStart, let c = canvas {
            selectStart = nil
            c.marquee = nil
            let r = DrawGeometry.rect([s, p])
            c.selection = r.width < 4 && r.height < 4 ? DrawSelection.click(p, items: c.board.items, selection: c.selection) : DrawSelection.ids(in: r, items: c.board.items)
            if !c.selection.isEmpty { message(Lf(L("%d selected: ⌫ deletes, ⌘C copies"), c.selection.count)) }
            return
        }
        guard let c = canvas, var item = c.current else { return }
        if strokeFromZoomClick {
            strokeFromZoomClick = false
            if DrawGeometry.rect(item.points).width < 3 && DrawGeometry.rect(item.points).height < 3 { c.current = nil; dragStart = nil; return }
        }
        item.id = c.board.newID()
        item.created = now
        c.current = nil
        dragStart = nil
        c.board.add(item)
        tool.drawChanged()
    }

    /// Steps back one level: typing, then drawing, then zoom; with nothing left, ends.
    func rightClick() {
        guard let c = canvas else { return }
        if c.text != nil { return commitText() }
        switch mode {
        case .drawing: leaveDrawing()
        case .zoom: close()
        default: break
        }
    }

    private func palette(_ b: PaletteButton, at p: CGPoint) {
        guard let c = canvas else { return }
        switch b {
        case .grip: paletteDrag = (p, c.paletteOffset)
        case .tool(let t): c.tool = t; tool.blurPen = 0; updateHint()
        case .color(let col): setColor(col, highlighter: false)
        case .undo: undo()
        case .redo: c.board.redo()
        case .eraseAll: c.board.eraseAll()
        case .help: c.showHelp.toggle()
        case .done: leaveDrawing()
        }
    }

    // MARK: Keys

    func key(_ k: KeyPress) {
        guard let c = canvas else { return }
        ctrlDownAt = nil
        if k.keyCode == 48 { tabHeld = true; return }
        if k.keyCode == 53 { return escape() }
        if mode == .zoom { return zoomKey(k) }
        guard mode == .drawing else { return }
        if c.text != nil { return textKey(k) }
        let ch = k.plain.lowercased().first
        let cmd = k.mods.contains(.command), ctrl = k.mods.contains(.control), shift = k.mods.contains(.shift)
        switch (k.keyCode, ch) {
        case (_, "z") where cmd && shift: c.board.redo()
        case (_, "z") where cmd || ctrl: undo()
        case (_, "c") where cmd && shift: startCrop(save: false)
        case (_, "s") where cmd && shift: startCrop(save: true)
        case (_, "c") where cmd && !c.selection.isEmpty: copySelection()
        case (_, "c") where cmd: copyPicture()
        case (_, "s") where cmd: savePicture()
        case (_, "v") where cmd: pasteDrawings()
        case (_, "a") where cmd: c.selection = Set(c.board.items.map(\.id))
        case (51, _) where !c.selection.isEmpty, (117, _) where !c.selection.isEmpty:
            let n = c.selection.count
            c.board.remove(c.selection); c.selection = []
            message(Lf(L("Deleted %d: ⌘Z brings them back"), n))
        case (_, "6") where !cmd && !ctrl: gradientPen()
        case (_, let d?) where !cmd && !ctrl && d.isNumber && PenFavourites.colour(forKey: d, in: settings.favourites) != nil:
            setFavourite(PenFavourites.colour(forKey: d, in: settings.favourites)!)
        case (_, "w") where ctrl: c.board.togglePad(.white)
        case (_, "k") where ctrl: c.board.togglePad(.black)
        case (126, _) where ctrl, (_, "]"): changeWidth(by: 1)
        case (125, _) where ctrl, (_, "["): changeWidth(by: -1)
        case (51, _), (117, _), (_, "e"): c.board.eraseAll(); message(L("Erased: ⌘Z brings it back"))
        case (_, "/"), (_, "?"): c.showHelp.toggle()
        case (49, _): centrePointer()
        case (_, "t"): startText(at: pointer, right: shift)
        case (_, "x"):
            guard frozen else { return message(L("The blur pen needs a still screen: zoom first, or turn on “Draw on a still picture”.")) }
            tool.blurPen = shift ? 2 : 1
            c.tool = .pen
            updateHint()
        default:
            if let chr = ch, !cmd, !ctrl, let col = PenColor.forKey(chr) { setColor(col, highlighter: shift) }
        }
        tool.drawChanged()
    }

    private func zoomKey(_ k: KeyPress) {
        let ch = k.plain.lowercased().first
        switch (k.keyCode, ch) {
        case (126, _): zoomStep(up: true)
        case (125, _): zoomStep(up: false)
        case (_, "c") where k.mods.contains(.command) && k.mods.contains(.shift): startCrop(save: false)
        case (_, "s") where k.mods.contains(.command) && k.mods.contains(.shift): startCrop(save: true)
        case (_, "c") where k.mods.contains(.command): copyPicture()
        case (_, "s") where k.mods.contains(.command): savePicture()
        default: break
        }
    }

    func escape() {
        guard let c = canvas else { return }
        if c.text != nil { return commitText() }
        if c.showHelp { c.showHelp = false; return }
        if pendingCrop != nil { pendingCrop = nil; cropStart = nil; c.cropRect = nil; return message(L("No area chosen")) }
        if !c.selection.isEmpty { c.selection = []; return }
        close()
    }

    func scroll(up: Bool, control: Bool) {
        guard let c = canvas else { return }
        if mode == .zoom { return zoomStep(up: up) }
        if var t = c.text { t.size = Double(PenSize.stepText(Int(t.size), by: up ? 2 : -2)); c.text = t; return }
        if control { changeWidth(by: up ? 1 : -1) }
    }

    func undo() {
        guard let c = canvas, c.current == nil else { return }   // ⌃Z in the middle of a stroke is ignored
        c.board.undo()
    }

    func setColor(_ col: PenColor, highlighter: Bool) {
        guard let c = canvas else { return }
        c.color = col
        c.customColor = nil
        c.gradientTo = nil
        c.highlighter = highlighter
        tool.blurPen = 0
        if c.tool == .eraser || c.tool == .text { c.tool = .pen }
        tool.update { $0.draw.color = col }
        updateHint()
    }

    func changeWidth(by d: Int) {
        guard let c = canvas else { return }
        let (w, text) = PenSize.step(c.penWidth, by: d)
        c.penWidth = w
        tool.update { $0.draw.width = w }
        message(text)
        updateHint()
    }

    func centrePointer() {
        guard let d = display else { return }
        System.warpPointer(to: CGPoint(x: d.frame.midX, y: d.frame.midY))
        pointer = CGPoint(x: d.frame.width / 2, y: d.frame.height / 2)
    }

    // MARK: Text

    func startText(at p: CGPoint, right: Bool) {
        guard let c = canvas else { return }
        c.text = TextEntry(origin: p, rightAligned: right, size: Double(settings.textSize), color: c.color.hex)
        updateHint()
    }

    private func textKey(_ k: KeyPress) {
        guard let c = canvas, var t = c.text else { return }
        switch k.keyCode {
        case 36, 76: t.type("\n")
        case 51: t.backspace()
        case 126: t.size = Double(PenSize.stepText(Int(t.size), by: 2))
        case 125: t.size = Double(PenSize.stepText(Int(t.size), by: -2))
        default:
            // ⌃ + a colour key recolours the text from here on (plain letters are text).
            if k.mods.contains(.control), let ch = k.plain.lowercased().first, let col = PenColor.forKey(ch) {
                t.color = col.hex
                c.color = col
            } else if !k.mods.contains(.command) && !k.mods.contains(.control) {
                t.type(k.characters)
            }
        }
        c.text = t
    }

    /// Ends typing; the text becomes one undo step (nothing when empty).
    func commitText() {
        guard let c = canvas, let t = c.text else { return }
        c.text = nil
        if !t.isEmpty { c.board.add(t.item(id: c.board.newID(), created: now)) }
        settingsTextSize(Int(t.size))
    }

    private func settingsTextSize(_ s: Int) { if s != settings.textSize { tool.update { $0.draw.textSize = s } } }

    // MARK: Hint, messages

    func updateHint() {
        guard let c = canvas else { return }
        guard settings.showToolHint else { c.hint = nil; return }
        let what: String
        if tool.blurPen > 0 { what = tool.blurPen > 1 ? L("Strong blur") : L("Blur") }
        else if c.text != nil || c.tool == .text { what = L("Text") }
        else if c.tool == .eraser { what = L("Eraser") }
        else { what = (c.highlighter ? L("Highlighter") : c.tool.title) + " · " + c.color.title }
        c.hint = "\(what) · \(c.penWidth)"
        c.hintPoint = pointer
    }

    func message(_ s: String) {
        lastMessage = s
        canvas?.toast = s
        toastUntil = now + 1.6
    }

    // MARK: Copy and save

    /// The screen with the drawings: as shown (zoomed) or at the screen's real size.
    func picture(actualSize: Bool) -> NSBitmapImageRep? {
        guard let c = canvas, let d = display else { return nil }
        let viewSize = d.frame.size
        let scale = CGFloat(max(1, d.scale))
        let outSize = viewSize
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(outSize.width * scale), pixelsHigh: Int(outSize.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let g = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let ctx = g.cgContext
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: outSize.height)
        ctx.scaleBy(x: 1, y: -1)
        if actualSize, let s = c.source, level > 1 {
            // Whole screen at its real size, the drawings placed where they sit on it.
            let src = c.source
            c.source = nil
            if let bg = c.background { c.drawPicture(bg, source: CGRect(origin: .zero, size: viewSize), in: ctx, viewSize: viewSize) }
            ctx.saveGState()
            ctx.translateBy(x: s.minX, y: s.minY)
            ctx.scaleBy(x: s.width / viewSize.width, y: s.height / viewSize.height)
            let bg = c.background
            c.background = nil
            c.drawContent(ctx, viewSize: viewSize)
            c.background = bg
            ctx.restoreGState()
            c.source = src
        } else {
            if c.background == nil {
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fill(CGRect(origin: .zero, size: viewSize))
            }
            c.drawContent(ctx, viewSize: viewSize)
        }
        return rep
    }

    func copyPicture() {
        guard let png = picture(actualSize: tool.settings.zoom.saveActualSize)?.representation(using: .png, properties: [:]) else { return }
        System.copyImage(png)
        shutter()
        message(L("Copied to the clipboard"))
        if !frozen { tool.status = L("Copied drawings without the screen behind them: turn on “Draw on a still picture” to include it.") }
    }

    func savePicture() {
        guard let rep = picture(actualSize: tool.settings.zoom.saveActualSize) else { return }
        save(rep)
    }

    /// The cover sits at screen-saver level, above the save step: it drops to an ordinary window while the save step
    /// is open, so the step comes up in front of the picture, and goes back up (and takes the keys again) after (BUG 44).
    private func chooseSaveURLAboveZoom(name: String, type: UTType) -> URL? {
        let p = panel
        let was = p?.level
        p?.level = .normal
        defer {
            if let p, let was {
                p.level = was
                if p.takesKeys && !System.selfTest { p.makeKeyAndOrderFront(nil); p.makeFirstResponder(p.canvas) }
            }
        }
        if System.selfTest { System.record("save step above zoom \(p?.level == .normal)") }
        return System.chooseSaveURL(name: name, type: type)
    }

    func save(_ rep: NSBitmapImageRep) {
        let fmt = tool.settings.zoom.saveFormat
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let name = Lf(L("Drawing %@"), df.string(from: Date())) + "." + fmt.fileExtension
        let type: UTType = fmt == .png ? .png : fmt == .jpeg ? .jpeg : .heic
        guard let url = chooseSaveURLAboveZoom(name: name, type: type) else { return }
        guard let data = PresenterTool.encode(rep, fmt) else { return message(L("Couldn't save the picture: this Mac can't write that format.")) }
        do {
            try System.write(data, to: url)
            shutter()
            message(Lf(L("Saved to %@"), url.lastPathComponent))
        } catch {
            message(Lf(L("Couldn't save the picture: %@"), error.localizedDescription))
        }
    }
}
