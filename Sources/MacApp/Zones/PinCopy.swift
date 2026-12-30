import AppKit
import CoreMedia
import ScreenCaptureKit
import ToolboxCore

/// Pin a copy on top (decision D2): macOS has no public way to keep another app's window above the others, so a
/// live copy of the window floats in our own panel, clearly labelled as a copy. Clicking it brings the real window
/// forward; while the real window is in front the copy steps aside. Needs Screen Recording.
final class PinController {
    unowned let tool: ZonesTool
    init(tool: ZonesTool) { self.tool = tool }

    /// Pages that show the count (Window Zones' "n pinned now") follow it as it changes (BUG 43).
    private(set) var pinned: [PinnedCopy] = [] { didSet { tool.objectWillChange.send() } }
    /// The opacity shortcuts are registered only while there is a copy to act on (the pointer is over one, or the
    /// front window is pinned); otherwise the keys reach the app untouched.
    private(set) var claimsOpacityKeys = false
    private var timer: Timer?
    private var launchObserver: NSObjectProtocol?
    static let stateKey = "state.zones.pins"

    var p: PinSettings { tool.settings.pin }

    func isPinned(_ w: WindowHandle) -> Bool { pinned.contains { $0.window.key == w.key } }

    /// The shortcut: pin the front window, or unpin it when it is pinned.
    func toggleFrontWindow(afterMenu: Bool = false) {
        guard let w = System.focusedWindow() else { return tool.report(L("There is no front window to pin.")) }
        if let c = pinned.first(where: { $0.window.key == w.key }) { return unpin(c) }
        pin(w)
    }

    func pin(_ w: WindowHandle) {
        if AppRef.matches(p.excludedApps, bundleID: w.bundleID, name: w.appName) { return tool.report(Lf(L("%@ is excluded from pinning."), w.appName)) }
        if p.skipFullScreenFront && System.frontAppIsFullScreen { return }
        if System.permissionStatus(.screenRecording) != .granted && !System.selfTest {
            tool.report(L("Pinning a copy needs Screen Recording (General › Permissions)."))
            tool.model.refreshPermissions()
            return
        }
        guard !isPinned(w) else { return }
        let c = PinnedCopy(window: w, controller: self)
        pinned.append(c)
        c.start()
        if p.sounds { System.play("Pop") }
        System.record("pin \(w.title)")
        saveState()
        startTimer()
        updateOpacityKeys()
    }

    func unpin(_ c: PinnedCopy, sound: Bool = true) {
        c.stop()
        pinned.removeAll { $0 === c }
        if sound && p.sounds { System.play("Bottle") }
        System.record("unpin \(c.window.title)")
        saveState()
        if pinned.isEmpty { timer?.invalidate(); timer = nil }
        updateOpacityKeys()
    }

    /// Turning the tool off unpins everything; `remember` keeps the list so the next start pins them again.
    func unpinAll(remember: Bool = false) {
        for c in pinned { c.stop() }
        pinned = []
        timer?.invalidate(); timer = nil
        if !remember { saveState() }
        updateOpacityKeys()
    }

    /// The copy the opacity keys act on: the one under the pointer, else the front window's.
    func opacityTarget() -> PinnedCopy? {
        let p = System.pointer
        if let c = pinned.last(where: { $0.isShown && ($0.window.frame?.contains(p) ?? false) }) { return c }
        guard let f = System.focusedWindow() else { return nil }
        return pinned.first { $0.window.key == f.key }
    }

    /// Registers or releases the opacity shortcuts when the target comes or goes.
    func updateOpacityKeys() {
        let claim = opacityTarget() != nil
        guard claim != claimsOpacityKeys else { return }
        claimsOpacityKeys = claim
        tool.reregister?()
    }

    /// Another app came forward: upkeep at once (whatever the border setting).
    func frontChanged() { if !pinned.isEmpty { tick() } }

    /// Border on/off and its look apply to the copies already pinned.
    func lookChanged() { for c in pinned { c.applyLook(p) } }

    /// A pinned copy more or less see-through, in 10 % steps from 20 % to 100 % (the copy only: the real window's own
    /// transparency is never touched, so unpinning, excluding the app or switching the tool off leaves it as it was).
    func changeOpacity(by step: Int) {
        guard let w = opacityTarget() else { return }
        let next = max(20, min(100, w.opacity + step))
        guard next != w.opacity else { return }
        w.opacity = next
        if p.sounds { System.play(step > 0 ? "Tink" : "Morse") }
    }

    /// Follows each window's place and look every 100 ms (moves, resizes, minimising, closing, coming to the front).
    private func startTimer() {
        guard timer == nil, !System.selfTest else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// Upkeep (closed windows dropped, copies following, coming back after minimising) runs whatever the border
    /// setting is.
    func tick() {
        let front = System.focusedWindow()?.key
        for c in pinned {
            guard c.window.isAlive else { unpin(c, sound: false); continue }
            c.follow(frontKey: front)
        }
        updateOpacityKeys()
    }

    // MARK: Remembered pins

    struct Saved: Codable, Equatable { var bundleID: String; var title: String }
    /// Stored as an object (the settings store keeps objects, not bare lists).
    struct State: Codable, Equatable { var pins: [Saved] = [] }
    var savedPins: [Saved] { tool.model.store.load(PinController.stateKey, default: State()).pins }

    private func saveState() {
        let list = pinned.compactMap { c in c.window.bundleID.map { Saved(bundleID: $0, title: c.window.title) } }
        tool.model.store.save(State(pins: list), key: PinController.stateKey)
    }

    /// Pins come back after the tool restarts; with "re-pin when the app reopens", also when the app opens again.
    func restore() {
        let saved = savedPins
        guard !saved.isEmpty || p.repinOnReopen else { return }
        repin(saved)
        if launchObserver == nil && p.repinOnReopen && !System.selfTest {
            launchObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                let saved = self.savedPins
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.repin(saved) }
            }
        }
    }

    private func repin(_ saved: [Saved]) {
        guard !saved.isEmpty else { return }
        let windows = System.visibleWindows()
        for s in saved {
            if let w = windows.first(where: { $0.bundleID == s.bundleID && $0.title == s.title }) ?? windows.first(where: { $0.bundleID == s.bundleID }),
               !isPinned(w) { pin(w) }
        }
    }
}

/// One live copy: a floating panel with the window's picture, a "Copy" label and an optional border.
final class PinnedCopy: NSObject, SCStreamOutput, SCStreamDelegate {
    let window: WindowHandle
    unowned let controller: PinController
    private var panel: CopyPanel?
    private var stream: SCStream?
    private var lastFrame: CGRect?
    var opacity = 100 { didSet { panel?.alphaValue = CGFloat(opacity) / 100 } }
    /// Border settings the copy was last drawn with (the self-test reads them).
    private(set) var look: PinSettings
    /// The copy is on screen (the self-test counts every copy as shown unless its window is minimised).
    var isShown: Bool { System.selfTest ? !window.isMinimized : (panel?.isVisible ?? false) }
    private let queue = DispatchQueue(label: "toolbox.pin")

    init(window: WindowHandle, controller: PinController) {
        self.window = window
        self.controller = controller
        look = controller.p
    }

    func applyLook(_ p: PinSettings) {
        look = p
        panel?.applyBorder(p)
    }

    func start() {
        guard !System.selfTest, let f = window.frame else { return }
        let panel = CopyPanel(frame: System.appKitRect(f), settings: controller.p, label: Lf(L("Copy of %@ · click to use the window"), window.appName))
        panel.onClick = { [weak self] in guard let self else { return }; System.raise(self.window) }
        panel.onClose = { [weak self] in guard let self else { return }; self.controller.unpin(self) }
        self.panel = panel
        panel.orderFrontRegardless()
        Task { await startStream(frame: f) }
    }

    private func startStream(frame f: CGRect) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let candidates = content.windows.filter { $0.owningApplication?.processID == window.pid && $0.windowLayer == 0 }
            guard let scw = candidates.min(by: { distance($0.frame, f) < distance($1.frame, f) }) else {
                await MainActor.run { controller.tool.report(L("The window to pin couldn't be found for copying.")); controller.unpin(self, sound: false) }
                return
            }
            let config = SCStreamConfiguration()
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            config.width = Int(scw.frame.width * scale)
            config.height = Int(scw.frame.height * scale)
            config.showsCursor = false
            config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            config.queueDepth = 3
            config.pixelFormat = kCVPixelFormatType_32BGRA
            let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: scw), configuration: config, delegate: self)
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try await s.startCapture()
            stream = s
        } catch {
            await MainActor.run {
                controller.tool.report(Lf(L("Couldn't copy the window: %@"), error.localizedDescription))
                controller.unpin(self, sound: false)
            }
        }
    }

    private func distance(_ a: CGRect, _ b: CGRect) -> CGFloat { abs(a.minX - b.minX) + abs(a.minY - b.minY) + abs(a.width - b.width) + abs(a.height - b.height) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let px = CMSampleBufferGetImageBuffer(sb), let surface = CVPixelBufferGetIOSurface(px)?.takeUnretainedValue() else { return }
        DispatchQueue.main.async { [weak self] in self?.panel?.show(surface) }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in guard let self else { return }; self.controller.unpin(self, sound: false) }
    }

    /// Keeps the copy over the real window, steps aside while the real one is in front, hides while minimised.
    func follow(frontKey: String?) {
        guard let panel else { return }
        if window.isMinimized || frontKey == window.key {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        if let f = window.frame, f != lastFrame {
            lastFrame = f
            panel.setFrame(System.appKitRect(f), display: true)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func stop() {
        panel?.orderOut(nil)
        panel = nil
        if let s = stream { Task { try? await s.stopCapture() } }
        stream = nil
    }
}

/// The floating panel holding a copy: picture, border, a small "Copy" label with a close button.
final class CopyPanel: NSPanel {
    var onClick: (() -> Void)?
    var onClose: (() -> Void)?
    private let imageLayer = CALayer()

    init(frame: CGRect, settings p: PinSettings, label: String) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        let root = ClickView(frame: CGRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        root.onClick = { [weak self] in self?.onClick?() }
        imageLayer.contentsGravity = .resize
        imageLayer.cornerRadius = 10
        imageLayer.masksToBounds = true
        root.layer?.addSublayer(imageLayer)
        root.layer?.cornerRadius = 10
        let badge = NSButton(title: "✕  " + label, target: nil, action: nil)
        badge.bezelStyle = .inline
        badge.controlSize = .small
        badge.font = .systemFont(ofSize: 11, weight: .medium)
        badge.target = self
        badge.action = #selector(closeTapped)
        badge.toolTip = L("Unpin this copy")
        badge.setAccessibilityLabel(L("Unpin this copy"))
        badge.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(badge)
        NSLayoutConstraint.activate([badge.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
                                     badge.topAnchor.constraint(equalTo: root.topAnchor, constant: 8)])
        contentView = root
        root.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: root, queue: .main) { [weak self] _ in
            self?.imageLayer.frame = root.bounds
        }
        imageLayer.frame = root.bounds
        applyBorder(p)
    }

    /// Border on or off, colour, opacity and thickness (also for copies already pinned).
    func applyBorder(_ p: PinSettings) {
        guard let layer = contentView?.layer else { return }
        layer.borderWidth = p.border ? CGFloat(max(1, min(30, p.borderThickness))) : 0
        layer.borderColor = (p.borderFollowsAccent ? NSColor.controlAccentColor : NSColor(hex: p.borderColor))
            .withAlphaComponent(CGFloat(p.borderOpacity) / 100).cgColor
    }

    override var canBecomeKey: Bool { false }

    @objc private func closeTapped() { onClose?() }

    func show(_ surface: IOSurface) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = surface
        imageLayer.frame = contentView?.bounds ?? .zero
        CATransaction.commit()
    }
}

final class ClickView: NSView {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
