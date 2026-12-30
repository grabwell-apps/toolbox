import AppKit
import FinderSync

/// The Finder right-click items. The extension only draws the menu the app describes in `Finder/menu.json` (in the
/// app's data folder) and, when an item is chosen, writes the chosen paths to a hand-off file and asks the app to act
/// on it through its link. All the work happens in the app; nothing here touches the files themselves.
/// Built by scripts/build-app.sh together with Sources/ToolboxCore/Files/FinderMenuSpec.swift (shared format).
@objc(FinderSyncExtension)
final class FinderSyncExtension: FIFinderSync {
    /// Actions of the menu last shown, by item tag (Finder copies menu items and keeps only tag and title).
    private static var actions: [String] = []
    private static var target = ""

    private let info = Bundle.main.infoDictionary ?? [:]
    private var appID: String { info["ToolboxAppBundleID"] as? String ?? "" }
    private var scheme: String { info["ToolboxURLScheme"] as? String ?? "" }

    /// The app's data folder in the user's real home (the sandbox's home is the extension's container).
    private var folder: URL {
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir.map { String(cString: $0) } } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support").appendingPathComponent(appID).appendingPathComponent("Finder")
    }

    override init() {
        super.init()
        watchVolumes()
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(volumesChanged), name: NSWorkspace.didMountNotification, object: nil)
        nc.addObserver(self, selector: #selector(volumesChanged), name: NSWorkspace.didUnmountNotification, object: nil)
    }

    @objc private func volumesChanged() { watchVolumes() }

    /// Every folder: the start disk and every mounted volume.
    private func watchVolumes() {
        var urls: Set<URL> = [URL(fileURLWithPath: "/")]
        for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [] { urls.insert(v) }
        FIFinderSyncController.default().directoryURLs = urls
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let menu = NSMenu(title: "")
        guard menuKind == .contextualMenuForItems || menuKind == .contextualMenuForContainer,
              let data = try? Data(contentsOf: folder.appendingPathComponent("menu.json")),
              let spec = FinderMenuSpec.read(data) else { return menu }
        let c = FIFinderSyncController.default()
        let sel: FinderSelection
        if menuKind == .contextualMenuForItems {
            let items = (c.selectedItemURLs() ?? []).map { FinderSelection.Item(path: $0.path, isFolder: $0.hasDirectoryPath) }
            sel = FinderSelection(kind: .items, items: items, target: c.targetedURL()?.path, targetWritable: true)
        } else {
            sel = FinderSelection(kind: .background, items: [], target: c.targetedURL()?.path, targetWritable: true)
        }
        FinderSyncExtension.actions = []
        FinderSyncExtension.target = sel.target ?? ""
        for e in spec.entries(for: sel, optionHeld: NSEvent.modifierFlags.contains(.option)) { add(e, to: menu) }
        return menu
    }

    private func add(_ e: FinderMenuEntry, to menu: NSMenu) {
        switch e {
        case .separator:
            menu.addItem(.separator())
        case .item(let title, let symbol, let action, let enabled):
            let item = NSMenuItem(title: title, action: enabled ? #selector(choose(_:)) : nil, keyEquivalent: "")
            item.tag = FinderSyncExtension.actions.count
            FinderSyncExtension.actions.append(action)
            item.isEnabled = enabled
            if !symbol.isEmpty { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            menu.addItem(item)
        case .submenu(let title, let symbol, let children):
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            if !symbol.isEmpty { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            let sub = NSMenu(title: title)
            for child in children { add(child, to: sub) }
            item.submenu = sub
            menu.addItem(item)
        }
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < FinderSyncExtension.actions.count, !scheme.isEmpty else { return }
        let action = FinderSyncExtension.actions[sender.tag]
        let c = FIFinderSyncController.default()
        let paths = (c.selectedItemURLs() ?? []).map(\.path)
        let target = c.targetedURL()?.path ?? FinderSyncExtension.target
        let name = UUID().uuidString
        let dir = folder.appendingPathComponent("Handoff")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FinderHandoff(action: action, target: target, paths: paths).encoded().write(to: dir.appendingPathComponent(name + ".txt"), options: .atomic)
        } catch { return }
        if let url = URL(string: "\(scheme)://run/filetools/finder?list=\(name)") { NSWorkspace.shared.open(url) }
    }
}
