import AppKit
import CNVMe
import SwiftUI
import ToolboxCore

/// Round B gateway calls for System Diagnostics. In the self-test and snapshots each one answers from a stub or only
/// records; a real read bumps `realDiagReads`.
extension System {
    /// NVMe health logs by whole-disk name (log, identify).
    static var stubNVMe: [String: (log: Data, identify: Data?)] = [:]

    /// The drive's NVMe health log and controller identify bytes, or nil when it has no NVMe SMART interface.
    static func nvmeHealth(_ bsd: String) -> (log: Data, identify: Data?)? {
        if selfTest { record("read nvme \(bsd)"); return stubNVMe[bsd] }
        noteRealDiagRead()
        var log = [UInt8](repeating: 0, count: 512)
        var ident = [UInt8](repeating: 0, count: 4096)
        let r = bsd.withCString { gw_nvme_read($0, &log, &ident) }
        guard r == 0 else { return nil }
        return (Data(log), ident.contains { $0 != 0 } ? Data(ident) : nil)
    }

    /// The drive alarm sound: a chosen file or the system alert, at a volume 0–100.
    static func playAlarmSound(file: String, volume: Int) {
        if selfTest { return record("alarm sound \(file.isEmpty ? "alert" : (file as NSString).lastPathComponent) \(volume)") }
        let s = file.isEmpty ? NSSound(named: "Sosumi") : NSSound(contentsOf: URL(fileURLWithPath: file), byReference: true)
        guard let s else { NSSound.beep(); return }
        s.volume = Float(max(0, min(100, volume))) / 100
        s.play()
    }

    /// A new mail message to someone (nothing is sent without the user). Recorded only in tests.
    static func composeEmail(to: String, subject: String, body: String) {
        if selfTest { return record("email \(to) \(subject)") }
        guard let s = NSSharingService(named: .composeEmail) else { return }
        s.recipients = to.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        s.subject = subject
        s.perform(withItems: [body])
    }
}

/// Makes a fake NVMe health log for tests and snapshots (bytes laid out as the drive would send them).
enum FakeNVMe {
    static func log(tempC: Int = 38, spare: UInt8 = 100, threshold: UInt8 = 10, used: UInt8 = 3, warnings: UInt8 = 0,
                    written: UInt64 = 40_000_000, read: UInt64 = 52_000_000, hours: UInt64 = 2_315, cycles: UInt64 = 812,
                    unsafe: UInt64 = 14, mediaErrors: UInt64 = 0) -> Data {
        var b = [UInt8](repeating: 0, count: 512)
        b[0] = warnings
        let k = UInt16(tempC + 273)
        b[1] = UInt8(k & 0xFF); b[2] = UInt8(k >> 8)
        b[3] = spare; b[4] = threshold; b[5] = used
        func put(_ v: UInt64, _ o: Int) { for i in 0..<8 { b[o + i] = UInt8((v >> (8 * UInt64(i))) & 0xFF) } }
        put(read, 32); put(written, 48); put(read * 9, 64); put(written * 7, 80); put(hours * 3, 96)
        put(cycles, 112); put(hours, 128); put(unsafe, 144); put(mediaErrors, 160); put(mediaErrors * 2, 176)
        let k2 = UInt16(tempC + 271)
        b[200] = UInt8(k2 & 0xFF); b[201] = UInt8(k2 >> 8)
        return Data(b)
    }

    static func identify(model: String, serial: String, firmware: String) -> Data {
        var b = [UInt8](repeating: 0, count: 4096)
        func put(_ s: String, _ o: Int, _ n: Int) { let u = Array(s.utf8.prefix(n)); for i in 0..<n { b[o + i] = i < u.count ? u[i] : 0x20 } }
        put(serial, 4, 20); put(model, 24, 40); put(firmware, 64, 8)
        return Data(b)
    }
}

// MARK: Processes: icons, windows, picking on screen, admin diagnostics

extension System {
    /// The window under a screen point picked with the crosshair (pid, app, title).
    static var stubPickedWindow: (pid: Int32, app: String, title: String)?
    static var stubWindowActionOK = true
    private static var iconCache: [String: NSImage] = [:]

    /// The program's icon (the app bundle's icon for apps, a generic one otherwise), cached by path.
    static func processIcon(path: String, isApp: Bool) -> NSImage? {
        let key = isApp ? path : (path.isEmpty ? "-" : "tool")
        if let i = iconCache[key] { return i }
        var img: NSImage?
        if selfTest || !isApp || path.isEmpty {
            img = NSImage(systemSymbolName: isApp ? "app" : "terminal", accessibilityDescription: nil)
        } else {
            var bundle = path
            if let r = path.range(of: ".app/", options: .backwards) { bundle = String(path[..<r.lowerBound]) + ".app" }
            img = NSWorkspace.shared.icon(forFile: bundle)
        }
        img?.size = NSSize(width: 16, height: 16)
        iconCache[key] = img
        return img
    }

    /// Minimise, restore, zoom or close the app's front window through Accessibility. False when not allowed.
    static func windowAction(_ pid: Int32, _ action: String) -> Bool {
        if selfTest { record("window \(action) \(pid)"); return stubWindowActionOK }
        guard AXIsProcessTrusted() else { return false }
        let app = AXUIElementCreateApplication(pid)
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &v) == .success || AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &v) == .success,
              let w = v, CFGetTypeID(w) == AXUIElementGetTypeID() else {
            // A minimised window isn't focused: restore the first minimised one.
            if action == "restore", AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v) == .success, let list = v as? [AXUIElement] {
                for w in list { AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
                return true
            }
            return false
        }
        let win = w as! AXUIElement
        switch action {
        case "minimise": return AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
        case "restore": return AXUIElementSetAttributeValue(win, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
        case "zoom", "close":
            var b: CFTypeRef?
            let attr = action == "zoom" ? kAXZoomButtonAttribute : kAXCloseButtonAttribute
            guard AXUIElementCopyAttributeValue(win, attr as CFString, &b) == .success, let btn = b, CFGetTypeID(btn) == AXUIElementGetTypeID() else { return false }
            return AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) == .success
        default: return false
        }
    }

    /// The topmost normal window at a point (top-left screen coordinates), skipping our own windows. Needs no
    /// permission for the owner; titles need Screen Recording.
    static func windowAt(_ p: CGPoint) -> (pid: Int32, app: String, title: String)? {
        if selfTest { record("window at point"); return stubPickedWindow }
        noteRealDiagRead()
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let me = getpid()
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32, pid != me, (w[kCGWindowLayer as String] as? Int ?? 1) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if r.contains(p) { return (pid, w[kCGWindowOwnerName as String] as? String ?? "", w[kCGWindowName as String] as? String ?? "") }
        }
        return nil
    }

    /// Runs `spindump` (every process, or one) or `sysdiagnose` with the administrator password, writing into
    /// `folder`; off the main thread. Recorded only in the self-test.
    static func adminDiagnostic(_ kind: String, pid: Int32?, folder: URL) -> Result<String, AdminError> {
        let q = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let cmd: String
        switch kind {
        case "spindump":
            let out = folder.appendingPathComponent(pid.map { "spindump-\($0).txt" } ?? "spindump.txt").path
            cmd = "/usr/sbin/spindump " + (pid.map { "\($0) " } ?? "") + "10 10 -file " + q(out) + " && /usr/sbin/chown $USER " + q(out)
        case "spotlight":
            let out = folder.appendingPathComponent("spotlight-diagnostics").path
            cmd = "/usr/bin/mddiagnose -f " + q(out) + " && /usr/sbin/chown -R $USER " + q(out) + "*"
        default:
            cmd = "/usr/bin/sysdiagnose -u -f " + q(folder.path) + " -A sysdiagnose-grabwell"
        }
        let reason: String
        switch kind {
        case "spindump": reason = L("Spindump records what every thread is doing for 10 seconds.")
        case "spotlight": reason = L("Spotlight diagnostics gathers Spotlight's state and logs (this takes a few minutes).")
        default: reason = L("System diagnostics gathers logs and reports from the whole Mac (this takes several minutes).")
        }
        return runAsAdmin(cmd, reason: reason)
    }
}

/// A full-screen, see-through panel with a crosshair cursor: the next click picks the window under it, Esc cancels.
final class WindowPickerPanel: NSPanel {
    var onPick: ((CGPoint?) -> Void)?
    static func make(on screen: NSScreen) -> WindowPickerPanel {
        let p = WindowPickerPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.backgroundColor = NSColor.black.withAlphaComponent(0.04)
        p.isOpaque = false
        p.ignoresMouseEvents = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = PickView(frame: NSRect(origin: .zero, size: screen.frame.size))
        p.contentView = v
        return p
    }
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { onPick?(nil) } else { super.keyDown(with: event) } }
    override func mouseDown(with event: NSEvent) {
        let p = NSEvent.mouseLocation
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - p.y
        onPick?(CGPoint(x: p.x, y: top))
    }
    final class PickView: NSView {
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func draw(_ dirtyRect: NSRect) {
            let s = NSAttributedString(string: L("Click a window to find its process · Esc cancels"), attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.white, .backgroundColor: NSColor.black.withAlphaComponent(0.6)])
            s.draw(at: NSPoint(x: (bounds.width - s.size().width) / 2, y: bounds.height - 80))
        }
    }
}

extension ProcSession {
    /// Minimise, restore, zoom or close the process's front window; without Accessibility says how to allow it.
    func windowCommand(_ pid: Int32, _ action: String) {
        if System.windowAction(pid, action) { return }
        if System.permissionStatus(.accessibility) != .granted {
            message = L("Minimise, zoom and close need Accessibility permission: System Settings › Privacy & Security › Accessibility.")
            System.openSettingsPane("com.apple.preference.security?Privacy_Accessibility")
        } else {
            message = L("That window doesn't offer this command.")
        }
    }

    /// The crosshair: a see-through panel on each display; the next click selects the process that owns the window.
    func pickOnScreen() {
        if System.selfTest {
            System.record("overlay diag-pick")
            finishPick(System.windowAt(.zero))
            return
        }
        var panels: [WindowPickerPanel] = []
        let done: (CGPoint?) -> Void = { [weak self] p in
            panels.forEach { $0.orderOut(nil) }
            panels = []
            guard let p else { return }
            self?.finishPick(System.windowAt(p))
        }
        for screen in NSScreen.screens {
            let panel = WindowPickerPanel.make(on: screen)
            panel.onPick = done
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        NSApp.activate()
        panels.first?.makeKey()
    }

    private func finishPick(_ w: (pid: Int32, app: String, title: String)?) {
        guard let w else { message = L("No window there."); return }
        select(w.pid)
        message = Lf(L("%@ (PID %d) owns that window."), w.app, w.pid)
    }

    /// Spindump (10 s, one process or all), Spotlight diagnostics or a full system diagnostics report, with the administrator password.
    func adminDiagnostic(_ kind: String, pid: Int32? = nil) {
        let ask: String, busy: String, done: String
        switch kind {
        case "spindump": ask = L("Where should the spindump report go?"); busy = L("Spindump runs for about 10 seconds…"); done = L("Spindump saved.")
        case "spotlight": ask = L("Where should the Spotlight diagnostics go?"); busy = L("Gathering Spotlight diagnostics; this takes a few minutes…"); done = L("Spotlight diagnostics saved.")
        default: ask = L("Where should the system diagnostics archive go?"); busy = L("Gathering system diagnostics; this takes several minutes…"); done = L("System diagnostics saved.")
        }
        guard let folder = System.chooseFolder(title: ask) else { return }
        message = busy
        let work = { [weak self] in
            let r = System.adminDiagnostic(kind, pid: pid, folder: folder)
            let finish: () -> Void = {
                switch r {
                case .success: self?.message = done; System.reveal(folder)
                case .failure(let e): self?.message = e.cancelled ? "" : e.message
                }
            }
            if Thread.isMainThread { finish() } else { DispatchQueue.main.async(execute: finish) }
        }
        if System.selfTest { work() } else { DispatchQueue.global(qos: .utility).async(execute: work) }
    }
}

extension ProcSession {
    /// Applies the "highlight new and ended processes" choice at once.
    func applyHighlight() { table.highlightSeconds = settings.highlightNew ? settings.highlightSeconds : 0 }
}

// MARK: System Information: paired graphs and volumes

/// Two speeds (read / written, received / sent) as two lines, two graphs, a stack or opposed around a middle line.
struct PairGraph: View {
    let first: History
    let second: History
    let style: DiagSettings.PairGraph
    let firstName: String
    let secondName: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch style {
            case .combined:
                HistoryGraph(history: first, second: second, color: .blue, secondColor: .red, format: { DiagFormat.rate($0) }).frame(height: 120)
            case .separate:
                HistoryGraph(history: first, color: .blue, format: { DiagFormat.rate($0) }).frame(height: 70)
                HistoryGraph(history: second, color: .red, format: { DiagFormat.rate($0) }).frame(height: 70)
            case .stacked:
                HistoryGraph(history: PairGraph.sum(first, second), second: first, color: .red, secondColor: .blue, format: { DiagFormat.rate($0) }).frame(height: 120)
            case .opposed:
                let top = max(first.peak, second.peak, 1)
                VStack(spacing: 0) {
                    HistoryGraph(history: first, maximum: top, color: .blue, format: { DiagFormat.rate($0) }).frame(height: 60)
                    HistoryGraph(history: second, maximum: top, color: .red, format: { DiagFormat.rate($0) }).frame(height: 60).scaleEffect(x: 1, y: -1)
                }
            }
            HStack(spacing: 10) {
                Label(firstName, systemImage: "square.fill").foregroundStyle(.blue)
                Label(secondName, systemImage: "square.fill").foregroundStyle(.red)
            }.font(.caption).labelStyle(.titleAndIcon)
        }
    }
    static func sum(_ a: History, _ b: History) -> History {
        var h = History(capacity: a.capacity)
        let n = min(a.values.count, b.values.count)
        for i in 0..<n { h.add(a.values[a.values.count - n + i] + b.values[b.values.count - n + i]) }
        return h
    }
}

extension System {
    /// Mounted volumes with total, free and purgeable space (stub disks' volumes in the self-test).
    static func volumeSpaces() -> [(name: String, path: String, total: Int64, free: Int64, purgeable: Int64)] {
        if selfTest { return stubDrives.flatMap(\.volumes).map { ($0.name, $0.mountPoint, $0.total, $0.free, $0.free / 10) } }
        noteRealDiagRead()
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []).compactMap { u in
            guard let r = try? u.resourceValues(forKeys: Set(keys)), let t = r.volumeTotalCapacity, t > 0 else { return nil }
            let free = Int64(r.volumeAvailableCapacity ?? 0)
            let important = r.volumeAvailableCapacityForImportantUsage ?? free
            return (r.volumeName ?? u.lastPathComponent, u.path, Int64(t), free, max(0, important - free))
        }
    }
}

/// Used, free and purgeable space per mounted volume (read when the Disk tab opens and on Refresh).
struct VolumeList: View {
    @State private var list: [(name: String, path: String, total: Int64, free: Int64, purgeable: Int64)] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(L("Volumes")).font(.headline); Spacer(); Button(L("Refresh")) { list = System.volumeSpaces() } }
            ForEach(list, id: \.path) { v in
                HStack {
                    Text(v.name).frame(minWidth: 110, alignment: .leading).lineLimit(1)
                    ShareBar(value: v.total > 0 ? Double(v.total - v.free) / Double(v.total) : 0).frame(maxWidth: 200)
                    Text(Lf(L("%@ used · %@ free · %@ purgeable"), DiagFormat.bytes(v.total - v.free), DiagFormat.bytes(v.free), DiagFormat.bytes(v.purgeable))).font(.caption).lineLimit(1)
                    Spacer(minLength: 0)
                    Button { System.open(URL(fileURLWithPath: v.path)) } label: { Image(systemName: "folder") }.buttonStyle(.plain).help(L("Show in Finder"))
                }
            }
        }
        .onAppear { list = System.volumeSpaces() }
    }
}
