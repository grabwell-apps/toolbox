import AppKit
import FinderSync
import ToolboxCore
import UniformTypeIdentifiers

/// The Finder extension as macOS reports it.
enum FinderExtensionStatus: Equatable {
    case on, off, notRegistered, notBundled
    /// macOS knows the extension only from another copy of the app, at this path.
    case otherCopy(String)
    var title: String {
        switch self {
        case .on: return L("On")
        case .off: return L("Off: switch it on to see the items in Finder's right-click menu")
        case .notRegistered: return L("Not registered yet: macOS registers it once the app runs from Applications")
        case .notBundled: return L("Only in the packaged app (this is a development build)")
        case .otherCopy(let p): return Lf(L("macOS uses the extension of another copy of the app (%@): open this copy once from its place, or remove the other one"), p)
        }
    }

    init(_ s: ExtensionRegistry.State) {
        switch s {
        case .on: self = .on
        case .off: self = .off
        case .notRegistered: self = .notRegistered
        case .otherCopy(let p): self = .otherCopy(p)
        }
    }
}

/// File Tools' part of the gateway: the Finder extension, administrator renames, files on the clipboard, the Dock
/// icon, sleep, and the open and save panels. In the self-test these only record (and answer from stubs).
extension System {
    static var stubFinderStatus: FinderExtensionStatus = .off
    static var stubChosenFolder: URL?
    static var stubChosenFiles: [URL] = []
    static var stubSaveURL: URL?
    static var stubClipboardText: String?

    static let finderExtensionID = AppInfo.bundleID + ".finder"

    /// What macOS uses for the running copy's Finder extension (fix round 6): its row in the plug-in registry (not
    /// another copy's), the user's choice when there is one, else what macOS reports as the default.
    static var finderExtensionStatus: FinderExtensionStatus {
        if usesRegistryStub { return finderStatus(rows: ourExtensionRows()) }
        if selfTest { return stubFinderStatus }
        let appex = Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/\(AppInfo.executable)Finder.appex")
        guard FileManager.default.fileExists(atPath: appex.path) else { return .notBundled }
        return finderStatus(rows: ourExtensionRows())
    }

    static func finderStatus(rows: [ExtensionRegistry.Row]) -> FinderExtensionStatus {
        // The default is asked only when it matters (no choice made for our copy).
        let mine = rows.first { $0.id == finderExtensionID && ExtensionRegistry.belongs($0, to: runningAppPath) && $0.election == .none }
        return FinderExtensionStatus(ExtensionRegistry.state(id: finderExtensionID, rows: rows, runningApp: runningAppPath,
                                                             defaultOn: mine != nil && finderExtensionOnByDefault))
    }

    /// Asks macOS to switch the extension on (the user's own choice, as in System Settings).
    @discardableResult
    static func enableFinderExtension() -> Bool {
        if selfTest { record("finder extension on"); stubFinderStatus = .on; return true }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        p.arguments = ["-e", "use", "-i", finderExtensionID]
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    static func showFinderExtensionSettings() {
        if selfTest { return record("open finder extension settings") }
        FIFinderSyncController.showExtensionManagementInterface()
    }

    /// One rename with the administrator password (no helper). Returns the error text, or nil when it worked.
    static func renameAsAdmin(_ from: String, _ to: String) -> String? {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        switch runAsAdmin("/bin/mv -n \(q(from)) \(q(to))", reason: Lf(L("%@ needs your password to rename “%@”."), AppInfo.name, (from as NSString).lastPathComponent)) {
        case .success: return nil
        case .failure(let e): return e.cancelled ? L("Cancelled.") : e.message
        }
    }

    /// Makes this app the default for files with these extensions (the user's own request). Returns how many were set.
    static func makeDefaultApp(forExtensions exts: [String]) -> Int {
        if selfTest { record("default app for \(exts.count) extensions"); return exts.count }
        var n = 0
        for e in exts {
            guard let t = UTType(filenameExtension: e) else { continue }
            NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: t) { _ in }
            n += 1
        }
        return n
    }

    /// Puts files on the clipboard, ready to paste in Finder.
    static func copyFiles(_ urls: [URL]) {
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        if selfTest { record("copy files \(urls.count)") }
    }

    static var clipboardText: String? {
        if selfTest { return stubClipboardText ?? pasteboard.string(forType: .string) }
        return pasteboard.string(forType: .string)
    }

    static func bounceDock() {
        if selfTest { return record("bounce dock") }
        NSApp.requestUserAttention(.informationalRequest)
    }

    /// Progress on the Dock icon (nil removes it).
    static func dockProgress(_ fraction: Double?) {
        if selfTest { return record("dock progress \(fraction.map { String(Int($0 * 100)) } ?? "off")") }
        let tile = NSApp.dockTile
        if let f = fraction {
            let v = (tile.contentView as? DockProgressView) ?? DockProgressView(frame: NSRect(origin: .zero, size: tile.size))
            v.fraction = f
            tile.contentView = v
        } else { tile.contentView = nil }
        tile.display()
    }

    static func sleepMac() {
        if selfTest { return record("sleep mac") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["sleepnow"]
        try? p.run()
    }

    static func quitApp() {
        if selfTest { return record("quit") }
        NSApp.terminate(nil)
    }

    static func revealAll(_ urls: [URL]) {
        if selfTest { return record("reveal \(urls.map(\.lastPathComponent).joined(separator: ","))") }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// "Open With…": the user picks an app.
    static func openWith(_ url: URL) {
        if selfTest { return record("open with \(url.lastPathComponent)") }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = L("Open")
        panel.message = Lf(L("Choose an app to open “%@”"), url.lastPathComponent)
        guard panel.runModal() == .OK, let app = panel.url else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func chooseFolder(title: String, start: URL? = nil) -> URL? {
        if selfTest { record("choose folder"); return stubChosenFolder }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.message = title; p.prompt = L("Choose")
        if let start { p.directoryURL = start }
        NSApp.activate()
        return p.runModal() == .OK ? p.url : nil
    }

    static func chooseFiles(title: String, types: [UTType] = [], folders: Bool = true) -> [URL] {
        if selfTest { record("choose files"); return stubChosenFiles }
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true; p.canChooseDirectories = folders; p.canChooseFiles = true
        if !types.isEmpty { p.allowedContentTypes = types }
        p.message = title; p.prompt = L("Add")
        NSApp.activate()
        return p.runModal() == .OK ? p.urls : []
    }

    static func chooseSaveURL(name: String, type: UTType?, start: URL? = nil) -> URL? {
        if selfTest { record("save panel \(name)"); return stubSaveURL }
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        if let type { p.allowedContentTypes = [type] }
        if let start { p.directoryURL = start }
        NSApp.activate()
        return p.runModal() == .OK ? p.url : nil
    }

    /// Runs on the main thread (gateway calls from background jobs).
    static func onMain<T>(_ f: () throws -> T) rethrows -> T {
        if Thread.isMainThread { return try f() }
        return try DispatchQueue.main.sync(execute: f)
    }

    /// Writes File Tools' own files (hand-off lists, the Finder menu, rename history) in the data folder.
    static func writeOwn(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// A progress bar drawn over the Dock icon.
final class DockProgressView: NSView {
    var fraction = 0.0 { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let bar = NSRect(x: bounds.width * 0.1, y: bounds.height * 0.08, width: bounds.width * 0.8, height: bounds.height * 0.1)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2).fill()
        var fill = bar.insetBy(dx: 2, dy: 2)
        fill.size.width *= max(0, min(1, fraction))
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: fill, xRadius: fill.height / 2, yRadius: fill.height / 2).fill()
    }
}
