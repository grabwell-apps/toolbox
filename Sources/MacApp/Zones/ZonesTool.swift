import AppKit
import ApplicationServices
import Combine
import SwiftUI
import ToolboxCore

/// Window Zones: zone layouts per display, drag-to-zone, keyboard moves, edge snap, the title-button palette,
/// grab and move, and pinned copies on top. Every move of another app's window goes through `System.setFrame`.
final class ZonesTool: ObservableObject, ToolModule {
    let id = "zones"
    let model: AppModel
    weak var controller: AppController?
    /// Re-registers shortcuts after a setting changes which ones exist.
    var reregister: (() -> Void)?

    @Published var settings: ZonesSettings
    @Published private(set) var library = ZoneLibrary()
    @Published private(set) var displays: [DisplayInfo] = []
    /// Shown on the page when something went wrong (damaged file, a window that wouldn't move).
    @Published var status = ""
    /// macOS refused the mouse tap although it is needed (the page offers the Accessibility pane).
    @Published private(set) var tapRefused = false

    let overlays = ZoneOverlays()
    lazy var drag = ZoneDragController(tool: self)
    lazy var grab = GrabController(tool: self)
    lazy var palette = PaletteController(tool: self)
    lazy var pins = PinController(tool: self)
    lazy var editor = LayoutEditorController(tool: self)
    private(set) var tap: EventTap?
    private(set) var active = false
    /// Waits for Accessibility: 3 s, then longer each time (at most a minute), and at once when the app comes back to
    /// the front (the user returning from System Settings).
    let permissionRetry = BackoffRetry("zones.permission-retry")
    private var activationObserver: NSObjectProtocol?
    private var tapCounted = false
    private func countTap(_ on: Bool) {
        guard on != tapCounted else { return }
        tapCounted = on
        if on { IdleWork.shared.begin("zones.tap") } else { IdleWork.shared.end("zones.tap") }
    }
    private let displayWatch = DisplayChangeWatch(settle: 1.0)
    private var watcher: DispatchSourceFileSystemObject?
    private var lastWritten: Data?
    private var subscriptions: Set<AnyCancellable> = []
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private let windowWatch = NewWindowWatch()

    /// Where each window was before this tool first moved it (Revert, restore size when dragged out). Kept while the
    /// window stays where we put it; a window moved by hand meanwhile remembers its new place at our next change.
    var revert = RevertMemory()
    /// Windows we put in zones: window key → (display, layout, zones) and the order they joined.
    /// Windows this tool put in zones, with the frame they had when placed (a window moved since by anything else is
    /// no longer "in its zone": BUG 49).
    var zoned: [String: (display: String, layout: String, indices: [Int], since: Date, window: WindowHandle, placedAt: CGRect)] = [:]
    var loops = ChainLoops()
    /// Windows seen already (so only new ones open in their app's last zone).
    private var seenWindows: Set<String> = []

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("zones", default: ZonesSettings())
        library = loadLibrary()
        model.$settings.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.partsChanged() } }.store(in: &subscriptions)
    }

    // MARK: Parts (switches under the tool's own switch)

    static var parts: [ToolPart] { ToolCatalog.tool("zones")?.parts ?? [] }

    func partOn(_ p: String) -> Bool {
        guard let part = ZonesTool.parts.first(where: { $0.id == p }) else { return false }
        return active && ToolStates.isPartEnabled(part, of: descriptor, in: model.settings)
    }

    private var lastParts: [Bool] = []
    private func partsChanged() {
        guard active else { return }
        let now = ZonesTool.parts.map { partOn($0.id) }
        guard now != lastParts else { return }
        lastParts = now
        updateTap()
        if !partOn("pin") { pins.unpinAll() }
        if !partOn("palette") { palette.hide() }
        reregister?()
    }

    // MARK: Settings and the layouts file

    func save(_ s: ZonesSettings) {
        let shortcutsChange = s.keyboardMoves != settings.keyboardMoves || s.keyboardMode != settings.keyboardMode
            || s.switchStackedWindows != settings.switchStackedWindows || s.quickLayoutSwitch != settings.quickLayoutSwitch
            || s.rotateAcrossDisplays != settings.rotateAcrossDisplays
        let watchChange = s.openInLastZone != settings.openInLastZone || s.openOnPointerDisplay != settings.openOnPointerDisplay
        let lookChange = s.pin != settings.pin
        settings = s
        model.saveToolSettings(id, s)
        if lookChange { pins.lookChanged() }
        if shortcutsChange { reregister?() }
        if watchChange { updateWindowWatch() }
    }

    func update(_ change: (inout ZonesSettings) -> Void) {
        var s = settings
        change(&s)
        if s != settings { save(s) }
    }

    var libraryURL: URL { model.dataFolder.appendingPathComponent(ZoneLibrary.folder).appendingPathComponent(ZoneLibrary.fileName) }

    private func loadLibrary() -> ZoneLibrary {
        let data = try? Data(contentsOf: libraryURL)
        do {
            return try ZoneLibrary.read(data)
        } catch {
            DispatchQueue.main.async { [weak self] in self?.offerReset(error.localizedDescription) }
            return ZoneLibrary()
        }
    }

    /// The layouts file can't be read: keep a copy and start over, or keep using the defaults for now.
    private func offerReset(_ message: String) {
        status = message
        let a = System.ask("zones-damaged", title: L("Your zone layouts couldn't be read"),
                           text: message + " " + L("Reset Layouts keeps a copy of the file next to it and starts with the built-in layouts."),
                           buttons: [L("Reset Layouts"), L("Not Now")])
        guard a == 0 else { return }
        let copy = libraryURL.deletingPathExtension().appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: libraryURL, to: copy)
        library = ZoneLibrary()
        writeLibrary()
        status = ""
        model.log.log("Zones: damaged layouts file kept as \(copy.lastPathComponent), defaults used")
    }

    /// Changes the library and saves it at once.
    func changeLibrary(_ change: (inout ZoneLibrary) -> Void) {
        var l = library
        change(&l)
        guard l != library else { return }
        let old = library
        library = l
        writeLibrary()
        reregister?()
        layoutsChanged(from: old)
    }

    private func writeLibrary() {
        let data = library.encoded()
        lastWritten = data
        try? FileManager.default.createDirectory(at: libraryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: libraryURL, options: .atomic)
    }

    /// Changes from outside (the command line, an import, a hand edit) apply at once.
    private func watchLibrary() {
        let folder = libraryURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in self?.reloadFromDisk() }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    func reloadFromDisk() {
        let data = try? Data(contentsOf: libraryURL)
        guard data != lastWritten else { return }
        lastWritten = data
        guard let fresh = try? ZoneLibrary.read(data), fresh != library else { return }
        let old = library
        library = fresh
        model.log.log("Zones: layouts changed outside the app, applied")
        reregister?()
        layoutsChanged(from: old)
    }

    /// A display's layout changed: with "move to the new shapes" on, its zoned windows keep their zone numbers.
    private func layoutsChanged(from old: ZoneLibrary) {
        guard settings.moveToNewShapes else { return }
        for d in displays where old.layout(for: d, spanning: spanning) != library.layout(for: d, spanning: spanning) {
            refit(display: d)
        }
    }

    // MARK: Displays and areas

    var spanning: Bool { settings.spanAllDisplays && displays.count > 1 && Displays.canSpan(displays) }

    func refreshDisplays() {
        displays = System.displays()
        let before = library
        var l = library
        if !spanning { _ = l.adoptDefaults(for: displays) }
        if l != before { library = l; writeLibrary() }
    }

    /// The usable area zones fill on a display (the combined area while spanning; minus the Stage Manager strip).
    func area(for d: DisplayInfo) -> CGRect {
        var a = spanning ? Displays.combinedArea(displays) : d.visibleFrame
        if settings.avoidStageManager && System.macOSTiling.stageManager && !spanning {
            a = CGRect(x: a.minX + ZonesTool.stageStrip, y: a.minY, width: a.width - ZonesTool.stageStrip, height: a.height)
        }
        return a
    }
    /// Space left for the Stage Manager strip (its width isn't published; this is a measured guess).
    static let stageStrip: CGFloat = 170

    func layout(for d: DisplayInfo) -> ZoneLayout { library.layout(for: d, spanning: spanning) }
    func zoneRects(_ d: DisplayInfo) -> [CGRect] { ZoneMath.rects(layout(for: d), in: area(for: d)) }
    func displayKey(_ d: DisplayInfo) -> String { spanning ? ZoneLibrary.spanKey : d.key }

    func display(at p: CGPoint) -> DisplayInfo? { Displays.at(p, in: displays) }
    func display(of w: WindowHandle) -> DisplayInfo? { w.frame.flatMap { Displays.holding($0, in: displays) } }

    /// The display a zone keyboard move or quick switch acts on: the one under the pointer.
    var pointerDisplay: DisplayInfo? { display(at: System.pointer) ?? displays.first }

    // MARK: Which windows we handle

    /// Why a window can't be zoned, or nil when it can.
    func refusal(_ w: WindowHandle, forZones: Bool = true) -> String? {
        if AppRef.matches(settings.excludedApps, bundleID: w.bundleID, name: w.appName) && forZones { return Lf(L("%@ is excluded from zones."), w.appName) }
        if w.isFullScreen { return L("Full-screen windows live on their own Space and can't be moved.") }
        if !w.isStandard && !(settings.includeChildWindows && w.isChild) { return L("Dialogs and panels aren't zoned (Settings › Which windows).") }
        if !w.canMove { return Lf(L("%@ doesn't let other apps move this window."), w.appName) }
        return nil
    }

    /// The same rules on facts already read (a drag reads them once, off the event watch: BUG 42).
    func refusal(_ w: WindowHandle, facts f: WindowFacts, forZones: Bool = true) -> String? {
        if AppRef.matches(settings.excludedApps, bundleID: w.bundleID, name: w.appName) && forZones { return Lf(L("%@ is excluded from zones."), w.appName) }
        if f.isFullScreen { return L("Full-screen windows live on their own Space and can't be moved.") }
        if !f.isStandard && !(settings.includeChildWindows && f.isChild) { return L("Dialogs and panels aren't zoned (Settings › Which windows).") }
        if !f.canMove { return Lf(L("%@ doesn't let other apps move this window."), w.appName) }
        return nil
    }

    // MARK: Placing windows

    /// Moves a window and remembers what it needs for Revert and keyboard moves. Says so when the window refuses.
    @discardableResult
    func place(_ w: WindowHandle, _ r: CGRect, zone: (display: DisplayInfo, indices: [Int])? = nil) -> Bool {
        revert.willChange(w.key, current: w.frame)
        let ok = System.setFrame(w, r)
        if ok { revert.didChange(w.key, to: w.frame ?? r) }
        if !ok {
            report(Lf(L("%@ didn't let its window be moved or resized."), w.appName))
        } else if let f = w.frame, !System.selfTest, abs(f.width - r.width) > 20 || abs(f.height - r.height) > 20, w.canResize {
            report(Lf(L("%@ kept its own size limits, so the window doesn't fill the zone exactly."), w.appName))
        }
        if let z = zone {
            let layoutID = library.layoutID(for: z.display, spanning: spanning)
            let since = zoned[w.key]?.indices == z.indices ? zoned[w.key]!.since : Date()
            zoned[w.key] = (displayKey(z.display), layoutID, z.indices, since, w, w.frame ?? r)
            if let b = w.bundleID {
                let lz = LastZone(displayKey: displayKey(z.display), layoutID: layoutID, indices: z.indices)
                if library.lastZones[b] != lz { changeLibrary { $0.lastZones[b] = lz } }
            }
        } else {
            zoned[w.key] = nil
        }
        return ok
    }

    func report(_ text: String) {
        status = text
        model.log.log("Zones: \(text)")
    }

    /// Puts zoned windows of a display back into their zones (display change, new layout shapes). A window that was
    /// moved since this tool placed it (by hand, macOS tiling, another app) is forgotten instead of moved (BUG 49).
    func refit(display d: DisplayInfo? = nil) {
        for (key, z) in zoned {
            guard z.window.isAlive else { zoned[key] = nil; continue }
            if let now = z.window.frame, !WindowMatcher.isPlaced(now, z.placedAt, tolerance: 4) { zoned[key] = nil; continue }
            guard let disp = displays.first(where: { displayKey($0) == z.display }) ?? (spanning ? displays.first : nil) else { continue }
            if let d, displayKey(d) != z.display { continue }
            let rects = zoneRects(disp)
            let ids = z.indices.filter { $0 < rects.count }
            guard let first = ids.first else { continue }
            let r = ids.dropFirst().reduce(rects[first]) { $0.union(rects[$1]) }
            _ = System.setFrame(z.window, r)
            zoned[key] = (z.display, library.layoutID(for: disp, spanning: spanning), ids, z.since, z.window, z.window.frame ?? r)
        }
    }

    // MARK: Starting and stopping

    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on {
            settings = model.toolSettings(id, default: ZonesSettings())
            library = loadLibrary()
            refreshDisplays()
            watchLibrary()
            lastParts = ZonesTool.parts.map { partOn($0.id) }
            updateTap()
            // Waits 1 s for the screen layout to settle before re-fitting windows.
            displayWatch.onSettled = { [weak self] in self?.displaysChanged() }
            displayWatch.start()
            updateWindowWatch()
            pins.restore()
            if !System.selfTest {
                // Another app in front during a hold: grab and move re-reads the real modifier keys.
                workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.grab.frontAppChanged()
                    self?.pins.frontChanged()
                })
            }
        } else {
            for o in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
            workspaceObservers = []
            WatchStatus.shared.set(id, nil)
            tap?.stop(); tap = nil
            countTap(false)
            stopWaitingForPermission()
            watcher?.cancel(); watcher = nil
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers = []
            displayWatch.stop()
            windowWatch.stop()
            overlays.hideAll()
            palette.hide()
            drag.cancel()
            grab.cancel()
            pins.unpinAll(remember: true)
            editor.close()
        }
    }

    /// The event tap runs while a part that needs it is on and Accessibility is granted (checked again every 3 s).
    func updateTap() {
        let wanted = active && (partOn("drag") || partOn("edges") || partOn("palette") || partOn("grab"))
        if !wanted {
            tap?.stop(); tap = nil; countTap(false); stopWaitingForPermission(); tapRefused = false
            WatchStatus.shared.set(id, active ? EventWatchState(tool: descriptor.name, phase: .off, permission: .accessibility) : nil)
            return
        }
        guard tap == nil else { return }
        if System.permissionStatus(.accessibility) != .granted {
            WatchStatus.shared.set(id, EventWatchState(tool: descriptor.name, phase: .refused, permission: .accessibility))
            waitForPermission()
            return
        }
        tap = System.startEventTap(id: id) { [weak self] type, event in self?.handle(type, event) ?? true }
        if tap == nil && !System.selfTest {
            tapRefused = true
            WatchStatus.shared.set(id, EventWatchState(tool: descriptor.name, phase: .refused, permission: .accessibility))
            report(Lf(L("macOS didn't let Window Zones watch the mouse: %@ is missing. Allow Grabwell Toolbox there; zones start by themselves once it is allowed."),
                          Permission.accessibility.title))
            waitForPermission()
            return
        }
        countTap(true)
        stopWaitingForPermission()
        tapRefused = false
        WatchStatus.shared.set(id, EventWatchState(tool: descriptor.name, phase: .running, permission: .accessibility))
        if status.hasPrefix(L("macOS didn't let Window Zones")) { status = "" }
    }

    /// Tries again later with a growing wait (never a fixed 3 s poll), and at once when the app becomes active.
    private func waitForPermission() {
        if activationObserver == nil && !System.selfTest {
            activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.tap == nil, System.permissionStatus(.accessibility) == .granted else { return }
                self.permissionRetry.cancel()
                self.model.refreshPermissions()
                self.updateTap()
            }
        }
        permissionRetry.schedule { [weak self] in
            guard let self, self.active, self.tap == nil else { return }
            if System.permissionStatus(.accessibility) == .granted { self.model.refreshPermissions() }
            self.updateTap()
        }
    }

    private func stopWaitingForPermission() {
        permissionRetry.cancel()
        if let o = activationObserver { NotificationCenter.default.removeObserver(o) }
        activationObserver = nil
    }

    /// Every mouse and modifier event: grab and move first, then drag-to-zone and edge snap, then the palette.
    func handle(_ type: CGEventType, _ e: CGEvent) -> Bool {
        if !grab.handle(type, e) { return false }
        if grab.isBusy { return true }
        if !drag.handle(type, e) { return false }
        if drag.isDragging { return true }
        return palette.handle(type, e)
    }

    func displaysChanged() {
        let before = displays
        refreshDisplays()
        // macOS also reports a change when nothing changed (opening System Settings did on the test Mac): then zoned
        // windows stay where they are (BUG 49).
        guard displays != before else { return }
        if settings.keepInZonesOnDisplayChange { refit() }
    }

    // MARK: New windows (open in the app's last zone, or on the pointer's display)

    private func updateWindowWatch() {
        windowWatch.stop()
        guard active, settings.openInLastZone || settings.openOnPointerDisplay, !System.selfTest else { return }
        windowWatch.onWindow = { [weak self] w in self?.windowAppeared(w) }
        windowWatch.start()
    }

    /// A new window: into its app's last zone, else onto the display under the pointer (once per window).
    func windowAppeared(_ w: WindowHandle) {
        guard !seenWindows.contains(w.key) else { return }
        seenWindows.insert(w.key)
        guard refusal(w) == nil, let frame = w.frame else { return }
        if settings.openInLastZone, let b = w.bundleID, let lz = library.lastZones[b] {
            let order = [displays.first { displayKey($0) == lz.displayKey }, pointerDisplay, displays.first].compactMap { $0 }
            for d in order where library.layoutID(for: d, spanning: spanning) == lz.layoutID {
                let rects = zoneRects(d)
                let ids = lz.indices.filter { $0 < rects.count }
                guard let first = ids.first else { continue }
                place(w, ids.dropFirst().reduce(rects[first]) { $0.union(rects[$1]) }, zone: (d, ids))
                return
            }
        }
        if settings.openOnPointerDisplay, let target = pointerDisplay, let from = Displays.holding(frame, in: displays), from.key != target.key {
            place(w, Displays.keepSize(frame, from: from.visibleFrame, to: target.visibleFrame))
        }
    }

    // MARK: Commands

    static let hyper = Shortcut.control | Shortcut.option | Shortcut.command
    static func cmd(_ id: String, _ title: String, _ key: UInt16?, _ label: String, extra: UInt = 0) -> ShortcutCommand {
        ShortcutCommand(id: "zones.\(id)", title: title, owner: "zones",
                        defaultShortcut: key.map { Shortcut(keyCode: $0, modifiers: hyper | extra, keyLabel: label) })
    }
    static let digitKeys: [UInt16] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]

    var commands: [ShortcutCommand] {
        var out: [ShortcutCommand] = []
        if partOn("keys") || !active {
            out.append(ZonesTool.cmd("editor", L("Open or close the layout editor"), 50, "`"))
            if settings.keyboardMoves {
                out += [(Direction.left, 123, "←"), (.right, 124, "→"), (.up, 126, "↑"), (.down, 125, "↓")].compactMap { d, k, l in
                    if settings.keyboardMode == .zoneIndex && (d == .up || d == .down) { return nil }
                    return ZonesTool.cmd("move.\(d.rawValue)", Lf(L("Move the front window to the zone: %@"), d.title), UInt16(k), l)
                }
                if settings.keyboardMode == .relative {
                    out += [(Direction.left, 123, "←"), (.right, 124, "→"), (.up, 126, "↑"), (.down, 125, "↓")].map { d, k, l in
                        ZonesTool.cmd("grow.\(d.rawValue)", Lf(L("Grow the front window over the next zone: %@"), d.title), UInt16(k), l, extra: Shortcut.shift)
                    }
                }
            }
            if settings.switchStackedWindows {
                out.append(ZonesTool.cmd("next", L("Next window in the same zone"), 30, "]"))
                out.append(ZonesTool.cmd("previous", L("Previous window in the same zone"), 33, "["))
            }
            if settings.quickLayoutSwitch {
                for l in library.custom where l.quickKey != nil {
                    let k = l.quickKey!
                    out.append(ZonesTool.cmd("layout.\(k)", Lf(L("Apply layout %d (%@)"), k, l.name), ZonesTool.digitKeys[k], "\(k)"))
                }
            }
            if settings.rotateAcrossDisplays {
                out.append(ZonesTool.cmd("rotate.next", L("Rotate windows to the next display"), 47, "."))
                out.append(ZonesTool.cmd("rotate.previous", L("Rotate windows to the previous display"), 43, ","))
            }
            out.append(ZonesTool.cmd("grid", L("Place the front window on a grid"), nil, ""))
            out.append(ZonesTool.cmd("actions", L("Choose a custom action for the front window"), nil, ""))
        }
        if partOn("pin") || !active {
            out.append(ZonesTool.cmd("pin", L("Pin a copy of the front window on top (or unpin)"), 17, "T"))
            // Claimed only while a copy is under the pointer or the front window is pinned.
            if !active || pins.claimsOpacityKeys {
                out.append(ZonesTool.cmd("pin.more", L("Pinned copy: less see-through"), 24, "="))
                out.append(ZonesTool.cmd("pin.less", L("Pinned copy: more see-through"), 27, "-"))
            }
        }
        let drag = ShortcutCommand(id: "zones.drag", title: L("Drop a window into a zone"), owner: "zones",
                                   activationHint: settings.holdKeyToShow ? Lf(L("Hold %@ while dragging"), settings.activationKey.display) : L("Drag a window"))
        if partOn("drag") || !active { out.append(drag) }
        if partOn("grab") || !active {
            out.append(ShortcutCommand(id: "zones.grabhint", title: L("Move a window from anywhere inside it"), owner: "zones",
                                       activationHint: Lf(L("%@ + drag"), settings.grab.modifier.display)))
        }
        return out
    }

    func perform(_ commandID: String) {
        let c = commandID.replacingOccurrences(of: "zones.", with: "")
        switch c {
        case "editor": editor.toggle()
        case "next": cycleStack(forward: true)
        case "previous": cycleStack(forward: false)
        case "rotate.next": rotate(forward: true)
        case "rotate.previous": rotate(forward: false)
        case "grid": palette.showGridForFrontWindow()
        case "actions": palette.showChooserForFrontWindow()
        case "pin": pins.toggleFrontWindow()
        case "pin.more": pins.changeOpacity(by: 10)
        case "pin.less": pins.changeOpacity(by: -10)
        default:
            if c.hasPrefix("move."), let d = Direction(rawValue: String(c.dropFirst(5))) { moveFrontWindow(d, grow: false) }
            else if c.hasPrefix("grow."), let d = Direction(rawValue: String(c.dropFirst(5))) { moveFrontWindow(d, grow: true) }
            else if c.hasPrefix("layout."), let k = Int(c.dropFirst(7)) { quickSwitch(k) }
        }
    }

    // MARK: Keyboard: zones, stacks, quick switch, rotation

    /// Moves (or grows) the front window to the next zone. Windows that can't be zoned, or displays with no zones,
    /// are left alone.
    func moveFrontWindow(_ dir: Direction, grow: Bool) {
        guard let w = System.focusedWindow(), refusal(w) == nil, let frame = w.frame, var d = display(of: w) else { return }
        var rects = zoneRects(d)
        guard !rects.isEmpty else { return report(L("This display has no zones (No layout).")) }
        let current = zoned[w.key].flatMap { z in z.display == displayKey(d) ? z.indices : nil } ?? ZoneMath.zones(filling: frame, in: rects)
        if grow {
            guard let hit = ZoneMath.extend(current.isEmpty ? [ZoneMath.neighbour(of: frame, dir, in: rects, excluding: []) ?? 0] : current, dir, in: rects) else { return }
            place(w, hit.rect, zone: (d, hit.indices))
            return
        }
        switch settings.keyboardMode {
        case .zoneIndex:
            let forward = dir == .right || dir == .down
            if let i = ZoneMath.indexMove(current: current, count: rects.count, forward: forward, wrap: !(settings.keyboardAcrossDisplays && displays.count > 1 && !spanning)) {
                place(w, rects[i], zone: (d, [i]))
            } else if let next = Displays.next(after: d, in: displays, forward: forward) {
                d = next
                rects = zoneRects(d)
                guard !rects.isEmpty else { return }
                let i = forward ? 0 : rects.count - 1
                place(w, rects[i], zone: (d, [i]))
            }
        case .relative:
            if let i = ZoneMath.neighbour(of: frame, dir, in: rects, excluding: current) {
                place(w, rects[i], zone: (d, [i]))
            } else if let next = Displays.neighbour(of: d, dir, in: displays, loop: displays.count == 1), next.key != d.key {
                let nr = zoneRects(next)
                let moved = Displays.proportional(frame, from: d.visibleFrame, to: next.visibleFrame)
                if let i = ZoneMath.neighbour(of: moved.offsetBy(dx: dir == .right ? -moved.width : dir == .left ? moved.width : 0,
                                                                   dy: dir == .down ? -moved.height : dir == .up ? moved.height : 0), dir, in: nr, excluding: []) {
                    place(w, nr[i], zone: (next, [i]))
                }
            } else if displays.count == 1, let i = ZoneMath.neighbour(of: frame.offsetBy(dx: dir == .right ? -area(for: d).width : dir == .left ? area(for: d).width : 0,
                                                                                         dy: dir == .down ? -area(for: d).height : dir == .up ? area(for: d).height : 0), dir, in: rects, excluding: current) {
                place(w, rects[i], zone: (d, [i]))
            }
        }
    }

    /// Next or previous window in the front window's zone, in the order they joined it.
    func cycleStack(forward: Bool) {
        guard let w = System.focusedWindow(), let z = zoned[w.key] else { return }
        let stack = zoned.filter { $0.value.display == z.display && $0.value.indices == z.indices && $0.value.window.isAlive }
            .sorted { $0.value.since < $1.value.since }.map(\.value.window)
        guard stack.count > 1, let i = stack.firstIndex(where: { $0.key == w.key }) else { return }
        System.raise(stack[(i + (forward ? 1 : stack.count - 1)) % stack.count])
    }

    /// Modifiers + 0–9: applies that layout on the display under the pointer and flashes its zones.
    func quickSwitch(_ key: Int, duringDrag: Bool = false) {
        guard let l = library.layout(forQuickKey: key), let d = pointerDisplay else { return }
        apply(l.id, to: d, flash: !duringDrag)
    }

    func apply(_ layoutID: String, to d: DisplayInfo, flash: Bool) {
        changeLibrary { $0.apply(layoutID, to: displayKey(d)) }
        let name = library.layout(layoutID)?.displayName ?? ""
        if flash && settings.flashOnQuickSwitch {
            let targets = spanning ? [(d, zoneRects(d))] : displays.map { ($0, zoneRects($0)) }
            overlays.flash(displays: targets, settings: settings)
            overlays.showName(name, on: d, settings: settings, duration: 0.7)
        } else if !flash {
            overlays.showName(name, on: d, settings: settings)
        }
    }

    /// Every window moves to the next display, keeping its share of the screen; zoned windows leave their zones.
    func rotate(forward: Bool) {
        guard displays.count > 1, !spanning else { return }
        let windows = System.visibleWindows().filter { refusal($0) == nil }
        let targets = Rotation.targets(windows.compactMap { w in w.frame.map { (w.key, $0) } }, displays: displays, forward: forward)
        for (d) in displays { overlays.flash(displays: [(d, windows.compactMap(\.frame).filter { Displays.holding($0, in: displays)?.key == d.key })], settings: settings, duration: 0.9) }
        let apply = { [weak self] in
            for w in windows { if let r = targets[w.key] { self?.place(w, r) } }
        }
        if System.selfTest { apply() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: apply) }
    }

    // MARK: Custom actions on a window

    /// Runs a custom action (or a standard placement) on a window. Folders open a chooser at the pointer.
    func run(_ a: CustomAction, on w: WindowHandle, display override: DisplayInfo? = nil) {
        guard let frame = w.frame, let d = override ?? display(of: w) else { return }
        if a.kind == .chain && a.chainMode != .runAll {
            if let step = loops.next(a, window: w.key) { run(step, on: w, display: override) }
            return
        }
        let ctx = ActionContext(window: frame, display: d, displays: displays, gaps: settings.gaps,
                                standardGrid: (settings.gridColumns, settings.gridRows), original: revert.original(w.key))
        switch ActionEngine.outcome(a, ctx) {
        case .frame(let r):
            if a.kind == .revert { _ = System.setFrame(w, r); revert.setOriginal(w.key, nil); zoned[w.key] = nil } else { place(w, r) }
        case .toggleFullScreen: System.setFullScreen(w, !w.isFullScreen)
        case .showGrid(let c, let r): palette.showGrid(for: w, columns: c, rows: r)
        case .menu(let items): palette.showChooser(items, for: w)
        case .applyLayout(let id):
            guard let ws = model.module("workspaces") as? WorkspacesTool, model.isActive(ws.descriptor) else {
                return report(L("Layout actions need Workspaces switched on."))
            }
            ws.applyLayout(id, activeWindow: w, flipFront: ws.shiftFlip())
        case .nothing: break
        }
    }

    func run(_ p: Placement, on w: WindowHandle, display override: DisplayInfo? = nil) {
        guard let frame = w.frame, let d = override ?? display(of: w) else { return }
        place(w, p.rect(window: frame, area: d.visibleFrame, gaps: settings.gaps))
    }

    func customAction(_ id: String) -> CustomAction? { ActionEngine.find(id, in: settings.customActions) }

    /// A custom-action edit from the settings window; the Edit menu undoes and redoes it under `title`.
    func changeActions(_ title: String, undo: UndoManager?, _ f: (inout [CustomAction]) -> Void) {
        var list = settings.customActions
        f(&list)
        setActions(list, title: title, undo: undo)
    }

    func setActions(_ list: [CustomAction], title: String, undo: UndoManager?) {
        let old = settings.customActions
        guard list != old else { return }
        update { $0.customActions = list }
        undo?.registerUndo(withTarget: self) { t in t.setActions(old, title: title, undo: undo) }
        undo?.setActionName(title)
    }

    // MARK: Menu, page, command line

    var busyDescription: String? { nil }

    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = [ClosureMenuItem(title: L("Layout Editor…")) { [weak self] in self?.editor.open() }]
        if let d = pointerDisplay {
            let sub = NSMenu()
            for l in library.all {
                let i = ClosureMenuItem(title: l.displayName) { [weak self] in self?.apply(l.id, to: d, flash: true) }
                i.state = library.layoutID(for: d, spanning: spanning) == l.id ? .on : .off
                sub.addItem(i)
            }
            let holder = NSMenuItem(title: Lf(L("Layout for %@"), d.name), action: nil, keyEquivalent: "")
            holder.submenu = sub
            items.append(holder)
        }
        if partOn("pin") {
            items.append(ClosureMenuItem(title: L("Pin a Copy of the Front Window")) { [weak self] in self?.pins.toggleFrontWindow(afterMenu: true) })
            if !pins.pinned.isEmpty { items.append(ClosureMenuItem(title: L("Unpin All Copies")) { [weak self] in self?.pins.unpinAll() }) }
        }
        return items
    }

    func settingsContent() -> AnyView { AnyView(ZonesSettingsPage(tool: self, model: model)) }

    var openWindow: (() -> Void)? { { [weak self] in self?.editor.open() } }

    /// "Drag to zones" says what a drag does with the current key settings (BUG 57 in run 13: it always said "Hold ⇧").
    func partSummary(_ partID: String) -> String? {
        guard partID == "drag" else { return nil }
        let key = settings.activationKey.display
        if settings.activationKey.isEmpty { return L("Zones show while dragging a window; drop it into one.") }
        return settings.holdKeyToShow ? Lf(L("Hold %@ while dragging a window to drop it into a zone."), key)
            : Lf(L("Zones show while dragging a window; hold %@ to hide them."), key)
    }
    var menuBarText: String? { nil }

    func run(_ action: String, arguments: [String]) throws -> String {
        switch action {
        case "editor": editor.toggle(); return ""
        case "pin": pins.toggleFrontWindow(); return ""
        case "probe":
            let n = arguments.compactMap { Double($0) }
            guard n.count >= 2 else { throw ToolError(message: "probe X Y") }
            guard !System.selfTest else { return "" }
            let p = CGPoint(x: n[0], y: n[1])
            let r = AXProbe.probe(p); model.log.log("AX probe, point:\n" + r)
            AXProbe.inSeparateProcess(p, force: true) { [weak self] out in self?.model.log.log("AX probe in a separate process:\n" + out) }
            return r
        case "settings": controller?.openSettings(id); return ""
        default:
            var lib = library
            let r = ZonesCLI.run(action, arguments, library: &lib, displays: displays, spanning: spanning, pointerDisplay: pointerDisplay)
            if r.code != 0 { throw ToolError(message: r.output) }
            if r.changed { changeLibrary { $0 = lib } }
            return r.output
        }
    }

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "zones.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("editor", L("Layout editor"), ["layout", "template", "grid", "canvas", "columns", "rows", "priority"]),
            e("drag", L("Drag windows into zones"), ["shift", "modifier", "span", "overlap", "wheel"]),
            e("windows", L("Which windows are zoned"), ["exclude", "dialog", "display change", "last zone"]),
            e("appearance", L("Zone colours and layout name"), ["colour", "color", "opacity", "number", "indicator"]),
            e("keyboard", L("Moving windows between zones by keyboard"), ["arrow", "quick switch", "rotate"]),
            e("edges", L("Snap at screen edges and corners"), ["edge", "corner", "snap"]),
            e("palette", L("Palette on the green button"), ["green button", "moom"]),
            e("placing", L("Placing windows: grid, gaps, outline"), ["grid", "gap", "outline", "darken", "stage manager"]),
            e("actions", L("Custom window actions"), ["folder", "chain", "move", "resize", "center"]),
            e("grab", L("Grab and move"), ["alt drag", "modifier drag", "resize"]),
            e("pin", L("Pin a copy on top"), ["always on top", "float", "pin", "border"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(ZonesSettings()) ?? [:] }

    func resetSettings() {
        save(ZonesSettings())
    }
}
