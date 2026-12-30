import AppKit
import ToolboxCore

/// Draws the break countdown over a plain colour, the faded desktop or a picture.
final class BreakView: NSView {
    var text = "10:00" { didSet { if text != oldValue { needsDisplay = true } } }
    var settings = BreakSettings() { didSet { needsDisplay = true } }
    var fontName = ""
    var fontBold = true
    var desktop: CGImage? { didSet { needsDisplay = true } }
    var picture: NSImage? { didSet { needsDisplay = true } }
    var problem: String? { didSet { needsDisplay = true } }
    var showKeys = true { didSet { needsDisplay = true } }
    weak var controller: BreakController?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let bg = NSColor(hex: settings.backgroundColor)
        bg.setFill()
        bounds.fill()
        switch settings.background {
        case .solid: break
        case .fadedDesktop:
            if let d = desktop {
                ctx.saveGState()
                ctx.translateBy(x: 0, y: bounds.height)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(d, in: bounds)
                ctx.restoreGState()
                bg.withAlphaComponent(0.6).setFill()
                bounds.fill(using: .sourceOver)
            }
        case .image:
            if let p = picture {
                let r: CGRect
                if settings.scaleImage {
                    r = bounds
                } else {
                    let s = p.size
                    r = CGRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
                }
                p.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        let size = max(48, min(bounds.width / 5, bounds.height / 3.2))
        let font = DrawCanvas.font(fontName, bold: fontBold, size: size)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(hex: settings.textColor)]
        let ts = (text as NSString).size(withAttributes: attrs)
        let f = GridPlacement.frame(settings.position, size: ts, screen: bounds.size, margin: Double(size) / 2)
        (text as NSString).draw(at: f.origin, withAttributes: attrs)
        var lines: [String] = []
        if let p = problem { lines.append(p) }
        if showKeys { lines.append(L("↑ ↓ a minute more or less · ← → ten seconds · ⎋ ends the break")) }
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .medium),
                                                     .foregroundColor: NSColor(hex: settings.textColor).withAlphaComponent(0.7)]
        for (i, l) in lines.reversed().enumerated() {
            let s = (l as NSString).size(withAttributes: small)
            let at = CGPoint(x: (bounds.width - s.width) / 2, y: bounds.height - 40 - CGFloat(i) * 24)
            if settings.background != .solid {
                // A dark backing keeps the small lines readable over a picture or the faded desktop.
                NSColor.black.withAlphaComponent(0.6).setFill()
                NSBezierPath(roundedRect: CGRect(x: at.x - 8, y: at.y - 2, width: s.width + 16, height: s.height + 4),
                             xRadius: 6, yRadius: 6).fill()
            }
            (l as NSString).draw(at: at, withAttributes: small)
        }
    }

    override func keyDown(with e: NSEvent) {
        let ch = e.charactersIgnoringModifiers?.lowercased().first
        controller?.key(e.keyCode, character: ch, shift: e.modifierFlags.contains(.shift))
    }
    override func scrollWheel(with e: NSEvent) {
        guard e.modifierFlags.contains(.control) else { return }
        let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 10 : e.scrollingDeltaY
        if abs(dy) >= 0.5 { controller?.addMinutes(dy > 0 ? 1 : -1) }
    }
    override func mouseDown(with e: NSEvent) { window?.makeKey() }

    func image() -> NSBitmapImageRep? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep
    }
}

final class BreakPanel: NSPanel {
    let view = BreakView()
    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        // Switching to another app hides it; the countdown keeps running and the menu brings it back.
        hidesOnDeactivate = true
        view.frame = CGRect(origin: .zero, size: frame.size)
        contentView = view
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The break countdown: started from the shortcut, menu or command line; keys change it while it shows; it keeps
/// running while hidden; a sound at zero if chosen; the overrun counted after zero.
final class BreakController {
    unowned let tool: PresenterTool
    private(set) var clock: BreakClock?
    private(set) var panel: BreakPanel?
    private var timer: Timer?
    private(set) var rang = false
    private(set) var hidden = false
    /// Ticks so far (the self-test counts restarts).
    private(set) var tickRestarts = 0

    init(tool: PresenterTool) { self.tool = tool }

    var settings: BreakSettings { tool.settings.breakTimer }
    var isRunning: Bool { clock != nil }
    var now: TimeInterval { tool.now }
    var text: String { clock?.text(at: now, showElapsed: settings.showElapsed) ?? BreakClock.format(settings.minutes * 60) }

    func start(minutes: Int? = nil) {
        if isRunning { return show() }
        clock = BreakClock(minutes: minutes ?? settings.minutes, now: now)
        rang = false
        let displays = System.displays()
        guard let d = Displays.at(System.pointer, in: displays) ?? displays.first else { return }
        let p = BreakPanel(frame: System.appKitRect(d.frame))
        p.view.controller = self
        p.alphaValue = CGFloat(min(max(settings.opacity, BreakSettings.opacityRange.lowerBound), BreakSettings.opacityRange.upperBound)) / 100
        panel = p
        apply()
        if settings.background == .fadedDesktop {
            System.captureScreen(d) { [weak self] img in
                guard let self, let v = self.panel?.view else { return }
                v.desktop = img
                if img == nil { v.problem = L("The faded desktop needs Screen Recording; a plain colour is shown instead.") }
            }
        }
        if settings.screenSaverAtStart { System.startScreenSaver() }
        show()
        restartTick()
        tool.breakChanged()
    }

    /// Settings, font and picture onto the view.
    func apply() {
        guard let v = panel?.view else { return }
        v.settings = settings
        v.fontName = tool.settings.fontName
        v.fontBold = tool.settings.fontBold
        v.problem = nil
        if settings.background == .image {
            if !settings.imageFile.isEmpty, System.fileReadable(settings.imageFile), let img = System.selfTest ? NSImage(size: NSSize(width: 8, height: 8)) : NSImage(contentsOfFile: settings.imageFile) {
                v.picture = img
            } else {
                v.picture = nil
                v.problem = L("The chosen background picture can't be opened.")
            }
        }
        v.text = text
    }

    func show() {
        guard let p = panel else { return }
        hidden = false
        System.showOverlay(p, name: "break", key: true)
        if !System.selfTest { p.makeFirstResponder(p.view) }
        tool.breakChanged()
    }

    /// Our app was left (the panel hides by itself): the countdown keeps going.
    func wentToBackground() {
        guard isRunning else { return }
        hidden = true
        tool.breakChanged()
    }

    func end() {
        timer?.invalidate(); timer = nil
        System.hideOverlay(panel, name: "break")
        panel = nil
        clock = nil
        hidden = false
        tool.breakChanged()
    }

    /// Redraws every second; changing the time restarts the tick so the display never skips.
    func restartTick() {
        tickRestarts += 1
        timer?.invalidate(); timer = nil
        tick()
        guard !System.selfTest, isRunning else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func tick() {
        guard let c = clock else { return }
        panel?.view.text = text
        if c.isOver(at: now) && !rang {
            rang = true
            if settings.playSound {
                if !settings.soundFile.isEmpty && !System.fileReadable(settings.soundFile) {
                    panel?.view.problem = L("The chosen sound file can't be opened.")
                    _ = System.playSound(file: "")
                } else if !System.playSound(file: settings.soundFile) {
                    panel?.view.problem = L("The chosen sound file can't be opened.")
                }
            }
        }
        if hidden { tool.breakChanged() }
    }

    func addMinutes(_ n: Int) {
        guard clock != nil else { return }
        clock!.addMinutes(n, at: now)
        rang = clock!.isOver(at: now) ? rang : false
        restartTick()
    }

    func addTenSeconds(_ n: Int) {
        guard clock != nil else { return }
        clock!.addTenSeconds(n, at: now)
        rang = clock!.isOver(at: now) ? rang : false
        restartTick()
    }

    /// Keys while the countdown shows: arrows change it, colour keys recolour it (⇧ = background), ⎋ ends.
    func key(_ code: UInt16, character: Character?, shift: Bool) {
        switch code {
        case 53: end()
        case 126: addMinutes(1)
        case 125: addMinutes(-1)
        case 124: addTenSeconds(1)
        case 123: addTenSeconds(-1)
        default:
            if let ch = character, let col = PenColor.forKey(ch) {
                tool.update { s in if shift { s.breakTimer.backgroundColor = col.hex } else { s.breakTimer.textColor = col.hex } }
                apply()
            }
        }
    }
}
