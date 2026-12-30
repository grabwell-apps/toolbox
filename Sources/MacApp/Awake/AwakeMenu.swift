import AppKit
import ToolboxCore
import UniformTypeIdentifiers

/// Keep Awake's menu: in the app's menu bar menu, and as its own icon's menu.
enum AwakeMenu {
    static func items(_ tool: AwakeTool, compact: Bool) -> [NSMenuItem] {
        let s = tool.session
        var out: [NSMenuItem] = []
        let header = NSMenuItem(title: AwakeText.state(s, now: tool.now), action: nil, keyEquivalent: "")
        header.isEnabled = false
        header.tag = AwakeMenu.headerTag
        out.append(header)
        if compact {
            // The app's menu keeps it short when Keep Awake has its own icon.
            out.append(ClosureMenuItem(title: s == nil ? Lf(L("Keep Awake (%@)"), AwakeDuration.label(tool.settings.defaultPreset)) : L("Allow Sleep")) { tool.toggle() })
            return out
        }
        let presets = NSMenu()
        for p in tool.settings.presets where p > 0 {
            // Choosing another length mid-session starts it afresh with that length.
            let i = presetItem(tool, p, AwakeDuration.label(p)) { tool.startPreset(p) }
            i.state = s?.kind == .duration && s?.length == p ? .on : .off
            presets.addItem(i)
            presets.addItem(defaultAlternate(tool, p, for: i))
        }
        presets.addItem(.separator())
        presets.addItem(ClosureMenuItem(title: L("Custom Time…")) { tool.controller?.openSettings("awake"); tool.controller?.nav.highlight = "awake.mode" })
        let forItem = NSMenuItem(title: L("Keep Awake For"), action: nil, keyEquivalent: "")
        forItem.submenu = presets
        forItem.state = s?.kind == .duration ? .on : .off
        out.append(forItem)
        let until = ClosureMenuItem(title: L("Until a Date and Time…")) { tool.controller?.openSettings("awake"); tool.controller?.nav.highlight = "awake.mode" }
        until.state = s?.kind == .until ? .on : .off
        out.append(until)
        let indefinite = presetItem(tool, 0, L("Indefinitely")) { tool.startIndefinitely() }
        indefinite.state = s?.kind == .indefinite && s?.end == nil ? .on : .off
        out.append(indefinite)
        out.append(defaultAlternate(tool, 0, for: indefinite))

        let apps = NSMenu()
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        for a in running where !System.selfTest {
            let i = ClosureMenuItem(title: a.localizedName ?? "?") { tool.startWhile(app: AppRef(bundleID: a.bundleIdentifier ?? "", name: a.localizedName ?? "?")) }
            i.state = s?.kind == .app && s?.target == a.bundleIdentifier ? .on : .off
            apps.addItem(i)
        }
        if apps.items.isEmpty { apps.addItem(withTitle: L("No apps open"), action: nil, keyEquivalent: "").isEnabled = false }
        let appItem = NSMenuItem(title: L("While an App Runs"), action: nil, keyEquivalent: "")
        appItem.submenu = apps
        appItem.state = s?.kind == .app ? .on : .off
        out.append(appItem)
        let file = ClosureMenuItem(title: L("While a File Downloads…")) { chooseDownload(tool) }
        file.state = s?.kind == .file ? .on : .off
        out.append(file)
        let off = ClosureMenuItem(title: L("Off")) { tool.stop() }
        off.state = s == nil ? .on : .off
        out.append(off)

        out.append(.separator())
        let screen = ClosureMenuItem(title: L("Keep Screen On")) { tool.setScreenOn(!tool.settings.keepScreenOn) }
        screen.state = tool.settings.keepScreenOn ? .on : .off
        screen.isEnabled = s != nil
        out.append(screen)
        let lockItem = ClosureMenuItem(title: L("Allow Screen to Turn Off While Locked")) { tool.update { $0.allowScreenOffWhileLocked.toggle() } }
        lockItem.state = tool.settings.allowScreenOffWhileLocked ? .on : .off
        lockItem.isEnabled = s != nil && tool.settings.keepScreenOn
        out.append(lockItem)
        if s?.end != nil {
            out.append(ClosureMenuItem(title: Lf(L("Add %@"), AwakeDuration.label(tool.settings.extendMinutes * 60))) { tool.extend() })
        }
        out.append(ClosureMenuItem(title: L("Keep Awake Settings…")) { tool.controller?.openSettings("awake") })
        return out
    }

    static let headerTag = 4711

    /// A duration; the default one carries a grey "(Default)".
    static func presetItem(_ tool: AwakeTool, _ seconds: Int, _ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
        let isDefault = seconds == tool.settings.defaultPreset
        let i = ClosureMenuItem(title: isDefault ? title + " " + L("(Default)") : title, action: action)
        if isDefault {
            let t = NSMutableAttributedString(string: title + " ", attributes: [.font: NSFont.menuFont(ofSize: 0)])
            t.append(NSAttributedString(string: L("(Default)"), attributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.secondaryLabelColor]))
            i.attributedTitle = t
        }
        return i
    }

    /// Shown instead of a duration while ⌥ is held: makes it the default (the icon's click starts it).
    static func defaultAlternate(_ tool: AwakeTool, _ seconds: Int, for base: NSMenuItem) -> NSMenuItem {
        MenuBuilder.alternate(Lf(L("Set %@ as Default"), seconds == 0 ? L("Indefinitely") : AwakeDuration.label(seconds)), for: base) {
            tool.update { $0.defaultPreset = seconds }
        }
    }

    static func chooseDownload(_ tool: AwakeTool) {
        if System.selfTest { return System.record("choose download") }
        let p = NSOpenPanel()
        p.message = L("Choose the file being downloaded (for example a .download or .crdownload file). Keep Awake ends when it finishes.")
        p.canChooseDirectories = true
        p.treatsFilePackagesAsDirectories = false
        p.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        NSApp.activate()
        if p.runModal() == .OK, let u = p.url { tool.startWhile(file: u.path) }
    }
}

/// Keep Awake's own menu bar icon (optional): click to toggle with the default duration, right-click or ⌃-click for the
/// menu; the symbol shows the state and the title the time left.
final class AwakeStatusItem: NSObject, NSMenuDelegate {
    unowned let tool: AwakeTool
    private(set) var item: NSStatusItem?
    private var menuTimer: Timer?
    /// What the icon shows (for the self-test, which has no real item).
    private(set) var shownSymbol = ""
    private(set) var shownTitle = ""
    private(set) var shownTooltip = ""

    init(tool: AwakeTool) { self.tool = tool }

    var wanted: Bool { tool.active && tool.settings.ownIcon }

    func update() {
        guard wanted else { return hide() }
        let s = tool.settings
        let on = tool.session != nil
        shownSymbol = on ? s.iconStyle.symbols.on : s.iconStyle.symbols.off
        shownTitle = s.showTimeLeft ? (AwakeText.short(tool.session, now: tool.now) ?? "") : ""
        shownTooltip = AwakeText.tooltip(tool.session, appName: L("Keep Awake"), now: tool.now)
        if System.selfTest { System.record("awake icon \(shownSymbol)"); return }
        item?.isVisible = true
        if item == nil {
            item = System.makeStatusItem(autosave: "Toolbox.awake")
            item?.button?.target = self
            item?.button?.action = #selector(clicked)
            item?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            item?.button?.setAccessibilityLabel(L("Keep Awake"))
        }
        guard let b = item?.button else { return }
        let img = NSImage(systemSymbolName: shownSymbol, accessibilityDescription: L("Keep Awake"))
        img?.isTemplate = true
        b.image = img
        b.title = shownTitle.isEmpty ? "" : " " + shownTitle
        b.imagePosition = shownTitle.isEmpty ? .imageOnly : .imageLeading
        b.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        b.toolTip = shownTooltip
        b.appearsDisabled = !on && s.highlightIcon
    }

    /// Hidden, not removed: macOS then keeps the icon's place for when it comes back.
    func hide() { item?.isVisible = false }

    func remove() { hide() }

    @objc private func clicked() {
        let e = NSApp.currentEvent
        if AwakeStatusItem.opensMenu(rightClick: e?.type == .rightMouseUp, flags: e?.modifierFlags ?? []) { showMenu() } else { tool.toggle() }
    }

    /// A right-click, ⌃-click or ⌥-click opens the menu; a plain click starts or stops.
    static func opensMenu(rightClick: Bool, flags: NSEvent.ModifierFlags) -> Bool {
        rightClick || flags.contains(.control) || flags.contains(.option)
    }

    func showMenu() {
        guard let item else { return }
        let m = NSMenu()
        for i in AwakeMenu.items(tool, compact: false) { m.addItem(i) }
        m.delegate = self
        m.autoenablesItems = false
        item.menu = m
        item.button?.performClick(nil)
        item.menu = nil
    }

    // The time left keeps counting while the menu is open.
    func menuWillOpen(_ menu: NSMenu) {
        let t = Timer(timeInterval: 1, repeats: true) { [weak self, weak menu] _ in
            guard let self, let header = menu?.item(withTag: AwakeMenu.headerTag) else { return }
            header.title = AwakeText.state(self.tool.session, now: self.tool.now)
        }
        RunLoop.main.add(t, forMode: .common)
        menuTimer = t
    }

    func menuDidClose(_ menu: NSMenu) { menuTimer?.invalidate(); menuTimer = nil }
}
