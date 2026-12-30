import AppKit
import SwiftUI
import ToolboxCore

/// Pointer Jump: a borderless map of every display, centred on the display with the pointer. Click a spot to move the
/// pointer there; 1–9 pick a display, ←/→ the next or previous one, Home/End first/last, P the main display (each
/// jumps to that display's centre and closes), Return jumps to the selected one; Esc, a right-click or clicking
/// elsewhere closes.
final class PointerJumpController: ObservableObject {
    unowned let tool: PointerTool
    @Published private(set) var layout: JumpLayout?
    @Published var selected = 0
    /// Fresh pictures of each display (display key → picture).
    @Published private(set) var images: [String: CGImage] = [:]
    /// The pictures from the last time, shown blurred until fresh ones arrive.
    @Published private(set) var stale = false
    private var window: NSPanel?
    private var keyMonitor: Any?
    private var rightClickMonitors: [Any] = []
    private var resignObserver: NSObjectProtocol?

    init(tool: PointerTool) { self.tool = tool }

    var isOpen: Bool { layout != nil }

    func toggle() { isOpen ? close() : open() }

    func open() {
        guard tool.partOn("jump") else { return }
        let displays = System.displays()
        guard !displays.isEmpty else { return }
        let p = System.pointer
        let here = Displays.at(p, in: displays) ?? displays[0]
        let l = JumpLayout(displays: displays, maxWidth: tool.settings.jump.maxWidth, maxHeight: tool.settings.jump.maxHeight,
                           screen: here.visibleFrame, look: tool.settings.jump.look)
        layout = l
        selected = displays.firstIndex(of: here) ?? 0
        stale = !images.isEmpty
        if System.selfTest { return System.record("pointer jump open") }
        let frame = CGRect(x: here.visibleFrame.midX - l.size.width / 2, y: here.visibleFrame.midY - l.size.height / 2, width: l.size.width, height: l.size.height)
        let w = KeyPanel(contentRect: System.appKitRect(frame), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.level = .popUpMenu
        w.hasShadow = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: PointerJumpView(controller: self, look: tool.settings.jump.look))
        window = w
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isOpen else { return e }
            return self.key(e.keyCode, characters: e.charactersIgnoringModifiers ?? "") ? nil : e
        }
        // A right-click (on the map or anywhere else) closes it.
        if let m = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown, handler: { [weak self] e in self?.close(); return nil }) {
            rightClickMonitors.append(m)
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown], handler: { [weak self] _ in self?.close() }) {
            rightClickMonitors.append(m)
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: w, queue: .main) { [weak self] _ in self?.close() }
        let side = max(l.thumbnails.map { max($0.width, $0.height) }.max() ?? 400, 160)
        Task { @MainActor [weak self] in
            let fresh = await System.captureDisplays(maxSide: Int(side))
            guard let self, self.isOpen else { return }
            if !fresh.isEmpty { self.images = fresh }
            self.stale = false
        }
    }

    func close() {
        guard layout != nil else { return }
        layout = nil
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
        for m in rightClickMonitors { NSEvent.removeMonitor(m) }
        rightClickMonitors = []
        if let o = resignObserver { NotificationCenter.default.removeObserver(o) }
        resignObserver = nil
        window?.orderOut(nil)
        window = nil
        if System.selfTest { System.record("pointer jump close") }
    }

    /// A right-click closes the map.
    func rightClick() { close() }

    /// A click in the map (top-left points inside it).
    func click(at p: CGPoint) {
        guard let l = layout, let target = l.target(for: p) else { return }
        jump(to: target)
    }

    func jump(to p: CGPoint) {
        close()
        System.warpPointer(to: p)
        tool.model.log.log("Pointer Jump: moved")
    }

    /// Returns true when the key was used.
    func key(_ code: UInt16, characters: String) -> Bool {
        guard let l = layout else { return false }
        let choice: JumpLayout.Key?
        switch code {
        case 53: close(); return true
        case 36, 76: if let c = l.centre(of: selected) { jump(to: c) }; return true
        case 123: choice = .previous
        case 124: choice = .next
        case 115: choice = .first
        case 119: choice = .last
        default:
            if let d = Int(characters), (1...9).contains(d) { choice = .digit(d) }
            else if characters.lowercased() == "p" { choice = .main }
            else { choice = nil }
        }
        guard let c = choice, let i = l.choose(c, current: selected) else { return choice != nil }
        selected = i
        // Every choice jumps to that display's centre and closes the map.
        if let p = l.centre(of: i) { jump(to: p) }
        return true
    }
}

struct PointerJumpView: View {
    @ObservedObject var controller: PointerJumpController
    let look: JumpLook

    var body: some View {
        if let l = controller.layout {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: look.backgroundTop)), Color(nsColor: NSColor(hex: look.backgroundBottom))],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(nsColor: NSColor(hex: look.borderColor)), lineWidth: CGFloat(look.borderWidth)))
                    .shadow(color: .black.opacity(look.border3D > 0 ? 0.35 : 0), radius: CGFloat(look.border3D) * 2)
                ForEach(Array(l.displays.enumerated()), id: \.offset) { i, d in
                    let r = l.thumbnails[i]
                    screen(d, index: i)
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                }
            }
            .frame(width: l.size.width, height: l.size.height)
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { v in controller.click(at: v.location) })
        }
    }

    func screen(_ d: DisplayInfo, index i: Int) -> some View {
        ZStack {
            Rectangle().fill(Color(nsColor: NSColor(hex: look.screenColor)))
            if let img = controller.images[d.key] {
                Image(decorative: img, scale: 1).resizable().blur(radius: controller.stale ? 6 : 0)
            } else {
                VStack(spacing: 2) {
                    Text("\(i + 1)").font(.title.bold())
                    Text(d.name).font(.caption).lineLimit(1)
                }.foregroundStyle(.white.opacity(0.85))
            }
        }
        .overlay(Rectangle().strokeBorder(Color(nsColor: NSColor(hex: look.bezelColor)), lineWidth: CGFloat(look.bezelWidth)))
        .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: controller.selected == i ? 3 : 0))
        .shadow(color: .black.opacity(look.bezel3D > 0 ? 0.4 : 0), radius: CGFloat(look.bezel3D) * 3)
    }
}
