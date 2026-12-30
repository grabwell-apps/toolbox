import AppKit
import Combine
import SwiftUI
import ToolboxCore

/// Previews: Quick Look extensions inside the app (one per family, plus thumbnails) draw code, Markdown, SVG, tables
/// and 3D files. The app keeps their settings, shows their state, and offers a sample window, a theme editor and a
/// file check. The extensions read `Previews/settings.json` from the data folder on every preview.
final class PreviewsTool: ObservableObject, ToolModule {
    let id = "previews"
    let model: AppModel
    weak var controller: AppController?
    var reregister: (() -> Void)?

    @Published var settings: PreviewSettings
    @Published var status = ""
    @Published private(set) var familyStatus: [PreviewFamily: QuickLookExtensionStatus] = [:]
    @Published private(set) var thumbnailStatus: QuickLookExtensionStatus = .off
    @Published private(set) var others: [PreviewCheck.OtherExtension] = []
    private(set) var active = false
    lazy var lab = PreviewLab(tool: self)
    private var observers: [NSObjectProtocol] = []
    private var reloadTask: DispatchWorkItem?

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("previews", default: PreviewSettings())
    }

    // MARK: Files the extensions read

    var folder: URL { model.dataFolder.appendingPathComponent(PreviewSettings.folderName) }
    var settingsFileURL: URL { folder.appendingPathComponent(PreviewSettings.fileName) }
    var logURL: URL { folder.appendingPathComponent("Logs/preview.log") }
    var debugFolder: URL { folder.appendingPathComponent("Debug") }

    /// What the extensions see: the settings, switched off while the tool is off.
    func writeExtensionSettings() {
        var s = settings
        s.enabled = active && settings.enabled
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try s.encoded().write(to: settingsFileURL, options: .atomic)
        } catch {
            tell(Lf(L("Error saving the preview settings for Quick Look: %@. Previews keep the settings they had."), error.localizedDescription))
        }
    }

    // MARK: Settings

    func save(_ s: PreviewSettings) {
        settings = s
        model.saveToolSettings(id, s)
        writeExtensionSettings()
        lab.settingsChanged()
    }

    func update(_ f: (inout PreviewSettings) -> Void) { var s = settings; f(&s); if s != settings { save(s) } }
    func updateMarkdown(_ f: (inout MarkdownOptions) -> Void) { update { f(&$0.markdown) } }

    func reloadFromStore() {
        reloadTask?.cancel()
        let t = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let fresh = self.model.toolSettings(self.id, default: PreviewSettings())
            if fresh != self.settings { self.save(fresh) }
        }
        reloadTask = t
        if System.selfTest { t.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: t) }
    }

    // MARK: Starting and stopping

    func setActive(_ on: Bool) {
        if on == active { return }
        active = on
        if on {
            settings = model.toolSettings(id, default: PreviewSettings())
            observers.append(NotificationCenter.default.addObserver(forName: AppModel.toolSettingsReloaded, object: model, queue: .main) { [weak self] _ in self?.reloadFromStore() })
        } else {
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers = []
        }
        writeExtensionSettings()
        // Their state (pluginkit) is read when General or the Previews page shows it, not at launch.
    }

    var busyDescription: String? { nil }

    /// Reads each extension's state and the other previewers from macOS (pluginkit).
    func refreshStatus() {
        var fam: [PreviewFamily: QuickLookExtensionStatus] = [:]
        // One registry read for all five (fix round 6), only when the bundle has extensions to look up.
        let rows = System.ourExtensionRowsIfBundled()
        for f in PreviewFamily.allCases { fam[f] = System.quickLookStatus(id: System.previewExtensionID(f), appex: System.previewAppexName(f), rows: rows) }
        if fam != familyStatus { familyStatus = fam }
        let t = System.quickLookStatus(id: System.thumbnailExtensionID, appex: System.thumbnailAppexName, rows: rows)
        if t != thumbnailStatus { thumbnailStatus = t }
        let o = PreviewCheck.otherExtensions(pluginkitOutput: System.quickLookListing, ourPrefix: AppInfo.bundleID)
        if o != others { others = o }
    }

    func status(_ f: PreviewFamily) -> QuickLookExtensionStatus { familyStatus[f] ?? .off }

    /// One line for General › Permissions: how many of the extensions are on.
    var extensionsSummary: String {
        let all = PreviewFamily.allCases.map { status($0) } + [thumbnailStatus]
        // All in the same state other than on: say which (not registered, another copy's, off…).
        if let first = all.first, first != .on, all.allSatisfy({ $0 == first }) { return first.title }
        let on = all.filter { $0 == .on }.count
        return on == all.count ? L("All on") : Lf(L("%d of %d on"), on, all.count)
    }

    func switchOn(_ extensionID: String) {
        if !System.enableQuickLookExtension(extensionID) { System.open(.loginItems) }
        refreshStatus()
    }

    /// Resets the thumbnail cache; Finder is relaunched only after asking (its windows close and reopen).
    func resetThumbnails(relaunchFinder: Bool) {
        guard System.resetThumbnailCache() else { return tell(L("macOS didn't reset the thumbnail cache. Try again after a restart.")) }
        guard relaunchFinder else { return tell(L("Thumbnails will be drawn again the next time Finder shows them.")) }
        let a = System.ask("previews.relaunch-finder", title: L("Relaunch Finder?"),
                           text: L("Finder quits and opens again so its icons are redrawn now. Its windows come back; copies in progress in Finder are stopped."),
                           buttons: [L("Relaunch Finder"), L("Cancel")])
        if a == 0 { System.relaunchFinder(); tell(L("Finder was relaunched; thumbnails are drawn again.")) }
        else { tell(L("Thumbnails will be drawn again the next time Finder shows them.")) }
    }

    func tell(_ text: String) {
        status = text
        if System.selfTest { System.record("tell \(text)") }
    }

    // MARK: Rendering and checking (also used by the command line)

    static func render(url: URL, data: Data?, settings: PreviewSettings, forceFormat: String? = nil, inline: Bool = true) -> PreviewPage {
        var r = PreviewRequest(url: url, data: data, settings: settings)
        r.bundleID = AppInfo.bundleID
        r.appName = AppInfo.name
        r.forceFormat = forceFormat
        r.inlinePictures = inline
        return PreviewRenderer.render(r)
    }

    static func verdict(_ url: URL, settings: PreviewSettings) -> PreviewVerdict {
        let t = System.contentType(of: url)
        return PreviewCheck.verdict(fileName: url.lastPathComponent, typeID: t.id, conforms: t.conforms, settings: settings, bundleID: AppInfo.bundleID)
    }

    static func checkText(_ url: URL, settings: PreviewSettings) -> String {
        let v = verdict(url, settings: settings)
        var lines = [v.sentence, "", Lf(L("Type: %@"), v.typeID), Lf(L("Format: %@"), v.formatTitle)]
        if let f = v.family { lines.append(Lf(L("Extension: %@"), f.title)) }
        if let l = v.language { lines.append(Lf(L("Colours: %@"), l)) }
        return lines.joined(separator: "\n")
    }

    // MARK: Menu, commands, settings page

    func menuItems() -> [NSMenuItem] {
        [ClosureMenuItem(title: L("Preview Sample…")) { [weak self] in self?.openLab(nil) }]
    }

    func settingsContent() -> AnyView { AnyView(PreviewsSettingsPage(tool: self, model: model)) }

    var commands: [ShortcutCommand] {
        [ShortcutCommand(id: "previews.sample", title: L("Open the preview sample window"), owner: id),
         ShortcutCommand(id: "previews.themes", title: L("Open the colour scheme editor"), owner: id)]
    }

    func perform(_ commandID: String) {
        switch commandID {
        case "previews.sample": openLab(nil)
        case "previews.themes": openThemes()
        default: break
        }
    }

    var openWindow: (() -> Void)? { { [weak self] in self?.openLab(nil) } }
    var menuBarText: String? { nil }

    func run(_ action: String, arguments: [String]) throws -> String {
        let files = RunArguments(arguments).words
        switch action {
        case "sample":
            openLab(files.first.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) })
            return ""
        case "reset-thumbnails":
            resetThumbnails(relaunchFinder: false)
            return status
        case "check":
            guard let f = files.first else { throw ToolError(message: L("check needs a file.")) }
            return PreviewsTool.checkText(URL(fileURLWithPath: (f as NSString).expandingTildeInPath), settings: settings)
        case "formats":
            return PreviewCLI.formatsText(json: arguments.contains("--json"), bundleID: AppInfo.bundleID)
        case "render":
            let o = PreviewsLocalCLI.render(files, settings: settings)
            if o.code != 0 { throw ToolError(message: o.output) }
            return o.output
        default:
            throw ToolError(message: Lf(L("Previews has no action “%@”."), action))
        }
    }

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "previews.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("extensions", L("Quick Look extensions and their state"), ["quick look", "extension", "login items", "pluginkit", "space"]),
            e("formats", L("Formats: previews and thumbnails per file type"), ["formats", "types", "thumbnail", "svg", "csv", "json", "stl", "gcode", "qoi"]),
            e("check", L("Which previewer handles this file?"), ["check", "verdict", "type", "uti"]),
            e("text", L("Text and code: font, wrapping, line numbers, size limit"), ["font", "wrap", "line numbers", "tabs", "size", "limit", "encoding"]),
            e("themes", L("Colour schemes for code"), ["theme", "colours", "scheme", "dark", "light"]),
            e("markdown", L("Markdown: extensions, math, front matter, pictures"), ["markdown", "math", "emoji", "footnotes", "toc", "front matter", "yaml"]),
            e("pictures", L("Pictures and 3D: background, model colour"), ["background", "checkerboard", "svg", "stl", "colour"]),
            e("rules", L("Languages for file names"), ["rules", "pattern", "language", "extension"]),
            e("overrides", L("Per-format settings and custom CSS"), ["override", "css", "per format", "style"]),
            e("advanced", L("Window size, footer, debug mode, support folder"), ["size", "footer", "debug", "log", "support"]),
            e("thumbnails", L("Reset Quick Look thumbnails"), ["thumbnails", "cache", "qlmanage", "finder", "relaunch"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(PreviewSettings()) ?? [:] }
    func resetSettings() { save(PreviewSettings()) }

    // MARK: Windows

    func openLab(_ file: URL?) {
        guard let c = controller else { return }
        if let file { lab.open(file) }
        c.windows.show("preview-lab", title: L("Preview Sample"), size: CGSize(width: 1100, height: 720), min: CGSize(width: 640, height: 460), fitsContent: false) {
            PreviewLabView(lab: lab, tool: self)
        }
    }

    func openThemes(select: String? = nil) {
        guard let c = controller else { return }
        let m = ThemeEditorModel(tool: self, select: select ?? settings.themeLight)
        c.windows.forget("preview-themes")
        c.windows.show("preview-themes", title: L("Colour Schemes"), size: CGSize(width: 820, height: 600), min: CGSize(width: 560, height: 420)) {
            ThemeEditorView(model: m)
        }
    }
}
