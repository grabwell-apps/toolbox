import AppKit
import Combine
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// File Tools: batch rename, resize and convert pictures, new files from templates, checksums, and the Finder
/// right-click items (a Finder Sync extension, with Services as the fallback).
final class FileToolsTool: ObservableObject, ToolModule {
    let id = "filetools"
    let model: AppModel
    weak var controller: AppController?
    var reregister: (() -> Void)?

    @Published var settings: FileToolsSettings
    @Published private(set) var history = RenameHistory()
    @Published var status = ""
    @Published private(set) var extensionStatus: FinderExtensionStatus = .off
    private(set) var active = false
    lazy var renameModel = RenameModel(tool: self)
    lazy var images = ImageRunner(tool: self)
    lazy var checksums = ChecksumModel(tool: self)
    /// Runners started without the window (Finder presets, drop zones, watched folders, links).
    private(set) var backgroundRunners: [ImageRunner] = []
    private var watchers: [String: FolderWatch] = [:]
    /// Keeps the Finder menu's template list current when files are added to or removed from the templates folder.
    private(set) var templatesWatch: FolderWatch?
    private var observers: [NSObjectProtocol] = []
    let services = FileServices()
    private var reloadTask: DispatchWorkItem?
    private var subscriptions: Set<AnyCancellable> = []
    private var lastParts: [Bool] = []

    init(model: AppModel) {
        self.model = model
        settings = model.toolSettings("filetools", default: FileToolsSettings())
        history = RenameHistory.read(try? Data(contentsOf: historyURL))
        services.tool = self
        model.$settings.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.partsChanged() } }.store(in: &subscriptions)
    }

    /// A part switched on or off: the Finder menu, watched folders and shortcuts follow.
    func partsChanged() {
        guard active else { return }
        let now = descriptor.parts.map { partOn($0.id) }
        guard now != lastParts else { return }
        lastParts = now
        writeFinderSpec()
        syncWatches()
        reregister?()
    }

    // MARK: Folders

    var finderFolder: URL { model.dataFolder.appendingPathComponent("Finder") }
    var handoffFolder: URL { finderFolder.appendingPathComponent("Handoff") }
    var historyURL: URL { model.dataFolder.appendingPathComponent(RenameHistory.folder).appendingPathComponent(RenameHistory.fileName) }
    var logURL: URL { model.dataFolder.appendingPathComponent(RenameHistory.folder).appendingPathComponent("rename log.txt") }
    var templatesFolder: URL {
        settings.templates.folder.isEmpty ? model.dataFolder.appendingPathComponent(Templates.folderName)
            : URL(fileURLWithPath: (settings.templates.folder as NSString).expandingTildeInPath)
    }

    func partOn(_ p: String) -> Bool {
        guard let part = descriptor.parts.first(where: { $0.id == p }) else { return true }
        return ToolStates.isPartEnabled(part, of: descriptor, in: model.settings)
    }

    // MARK: Settings

    func save(_ s: FileToolsSettings) {
        let old = settings
        settings = s
        model.saveToolSettings(id, s)
        if old.images != s.images { images.settingsReloaded(); syncWatches() }
        if old.checksums.algorithms != s.checksums.algorithms || old.checksums.upperCase != s.checksums.upperCase { checksums.settingsChanged() }
        if old.templates != s.templates || old.finder != s.finder || old.images.presets != s.images.presets { writeFinderSpec() }
        if old.templates.folder != s.templates.folder && active { watchTemplates() }
    }

    func update(_ f: (inout FileToolsSettings) -> Void) { var s = settings; f(&s); if s != settings { save(s) } }
    func updateRename(_ f: (inout RenameSettings) -> Void) { update { f(&$0.rename) } }
    func updateImages(_ f: (inout ImageSettings) -> Void) { update { f(&$0.images) } }
    func updateChecksums(_ f: (inout ChecksumSettings) -> Void) { update { f(&$0.checksums) } }
    func updateTemplates(_ f: (inout TemplateSettings) -> Void) { update { f(&$0.templates) } }
    func updateFinder(_ f: (inout FinderSettings) -> Void) { update { f(&$0.finder) } }

    /// Settings changed in the file (command line, another copy): picked up after a short pause.
    func reloadFromStore() {
        reloadTask?.cancel()
        let t = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let fresh = self.model.toolSettings(self.id, default: FileToolsSettings())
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
            settings = model.toolSettings(id, default: FileToolsSettings())
            if partOn("templates") && Templates.isEmpty(templatesFolder) { try? Templates.installExamples(in: templatesFolder) }
            writeFinderSpec()
            syncWatches()
            watchTemplates()
            if !System.selfTest {
                NSApp.servicesProvider = services
                NSUpdateDynamicServices()
            }
            observers.append(NotificationCenter.default.addObserver(forName: AppModel.toolSettingsReloaded, object: model, queue: .main) { [weak self] _ in self?.reloadFromStore() })
        } else {
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers = []
            watchers.values.forEach { $0.stop() }
            watchers = [:]
            templatesWatch?.stop(); templatesWatch = nil
            // The extension reads this: with the tool off its items disappear.
            var spec = FinderMenuSpec()
            spec.enabled = false
            System.writeOwn(spec.encoded(), to: finderFolder.appendingPathComponent("menu.json"))
        }
    }

    /// Opening Settings or the logs cancels a Quit-when-done countdown.
    func cancelPendingQuit() { ([images] + backgroundRunners).forEach { if $0.quitCountdown != nil { $0.cancelQuit() } } }

    var busyDescription: String? {
        let all = [images] + backgroundRunners
        return all.contains(where: \.running) ? L("Pictures are being converted.") : nil
    }

    func refreshExtensionStatus() {
        let s = System.finderExtensionStatus
        if s != extensionStatus { extensionStatus = s }
    }

    // MARK: Menu, commands, settings page

    func menuItems() -> [NSMenuItem] {
        var out: [NSMenuItem] = []
        if partOn("rename") {
            out.append(ClosureMenuItem(title: L("Rename Files…")) { [weak self] in self?.openRename([]) })
            if let b = history.lastUndoable {
                out.append(ClosureMenuItem(title: Lf(L("Undo Last Rename (%d items)"), b.entries.count)) { [weak self] in self?.undoLastRename() })
            }
        }
        if partOn("images") { out.append(ClosureMenuItem(title: L("Resize and Convert Pictures…")) { [weak self] in self?.openImages([]) }) }
        if partOn("checksums") { out.append(ClosureMenuItem(title: L("Checksums…")) { [weak self] in self?.openChecksums(System.chooseFiles(title: L("Choose files to check"))) }) }
        if partOn("automation") && !settings.images.tiles.isEmpty { out.append(ClosureMenuItem(title: L("Drop Zones")) { [weak self] in self?.openDropZones() }) }
        return out
    }

    func settingsContent() -> AnyView { AnyView(FileToolsSettingsPage(tool: self, model: model)) }

    var commands: [ShortcutCommand] {
        var out: [ShortcutCommand] = []
        if partOn("rename") { out.append(ShortcutCommand(id: "filetools.rename", title: L("Open batch rename"), owner: id)) }
        if partOn("images") { out.append(ShortcutCommand(id: "filetools.images", title: L("Open resize and convert"), owner: id)) }
        if partOn("checksums") { out.append(ShortcutCommand(id: "filetools.checksums", title: L("Open checksums"), owner: id)) }
        if partOn("automation") { out.append(ShortcutCommand(id: "filetools.dropzones", title: L("Show drop zones"), owner: id)) }
        return out
    }

    func perform(_ commandID: String) {
        switch commandID {
        case "filetools.rename": openRename([])
        case "filetools.images": openImages([])
        case "filetools.checksums": openChecksums([])
        case "filetools.dropzones": openDropZones()
        default: break
        }
    }

    var openWindow: (() -> Void)? { { [weak self] in self?.openRename([]) } }
    var menuBarText: String? { nil }

    var settingEntries: [SettingEntry] {
        let page = id, title = descriptor.name, sym = descriptor.symbol
        func e(_ a: String, _ t: String, _ k: [String] = []) -> SettingEntry { SettingEntry(id: "filetools.\(a)", title: t, page: page, pageTitle: title, symbol: sym, keywords: k) }
        return [
            e("finder", L("Finder right-click items and extension"), ["finder", "extension", "context menu", "right-click", "services"]),
            e("rename", L("Batch rename: recent text, presets, undo"), ["rename", "autocomplete", "presets", "undo", "log"]),
            e("presets", L("Picture presets: sizes, formats, folders"), ["resize", "presets", "size", "format", "jpeg", "heic", "webp"]),
            e("encoding", L("Encoding: quality, fallback format, PNG, TIFF"), ["quality", "jpeg", "png", "tiff", "fallback"]),
            e("output", L("Results: file names, destination, originals, dates"), ["name", "destination", "folder", "trash", "replace", "dates"]),
            e("jobs", L("Conversion jobs: parallel, when done"), ["parallel", "sound", "quit", "sleep", "clipboard"]),
            e("dropzones", L("Drop zones and watched folders"), ["drop", "zone", "tile", "watch", "folder"]),
            e("templates", L("New file from templates"), ["template", "new file", "new+"]),
            e("checksums", L("Checksums: algorithms, colours, export"), ["checksum", "hash", "md5", "sha", "virustotal"]),
        ]
    }

    var defaultSettings: [String: Any] { JSONObject.encode(FileToolsSettings()) ?? [:] }
    func resetSettings() { save(FileToolsSettings()) }

    // MARK: Windows

    func openRename(_ urls: [URL]) {
        guard let c = controller else { return }
        if !c.windows.isVisible("rename") { renameModel.clear(); renameModel.status = "" }
        if !urls.isEmpty { renameModel.add(urls) }
        c.windows.show("rename", title: L("Batch Rename"), size: CGSize(width: 1100, height: 680), min: CGSize(width: 720, height: 460)) {
            RenameView(model: renameModel, tool: self) { [weak c] in c?.windows.close("rename") }
        }
    }

    func openImages(_ urls: [URL]) {
        guard let c = controller else { return }
        if !c.windows.isVisible("images") && !images.running { images.items = []; images.skipped = []; images.status = ""; images.page = .input }
        images.add(urls)
        images.closeWindow = { [weak c] in c?.windows.close("images") }
        c.windows.show("images", title: L("Resize and Convert Pictures"), size: CGSize(width: 540, height: 660), min: CGSize(width: 460, height: 420)) {
            ImageView(runner: images, tool: self) { [weak c] in c?.windows.close("images") }
        }
    }

    /// A background runner that failed shows its results in the window.
    func showImages(_ runner: ImageRunner) {
        guard let c = controller else { return }
        c.windows.forget("images-results")
        c.windows.show("images-results", title: L("Converted Pictures"), size: CGSize(width: 540, height: 560), min: CGSize(width: 460, height: 360)) {
            ImageView(runner: runner, tool: self) { [weak c] in c?.windows.close("images-results") }
        }
    }

    /// The picture the crop, colour and metadata windows start with: the given one, the queue's first, or one chosen.
    func picture(_ url: URL?) -> URL? {
        if let url { return url }
        if let first = images.items.first(where: { $0.kind != .documents })?.url { return first }
        return System.chooseFiles(title: L("Choose a picture"), types: ImageRunner.pictureTypes, folders: false).first
    }

    /// "Cropping – <file>": sets the crop every job uses.
    func openCrop(_ url: URL? = nil) {
        guard let c = controller, let u = picture(url) else { return }
        let m = CropModel(url: u, start: settings.images.crop, aspect: settings.images.cropAspect)
        c.windows.forget("image-crop")
        c.windows.show("image-crop", title: Lf(L("Cropping – %@"), u.lastPathComponent), size: CGSize(width: 860, height: 620), min: CGSize(width: 600, height: 440)) {
            CropView(model: m, tool: self) { [weak c] in c?.windows.close("image-crop") }
        }
    }

    func openAdjust(preview url: URL? = nil) {
        guard let c = controller else { return }
        let m = AdjustModel(tool: self, source: url ?? images.items.first(where: { $0.kind != .documents })?.url)
        let choices = images.items.filter { $0.kind != .documents }.map(\.url)
        c.windows.forget("image-adjust")
        c.windows.show("image-adjust", title: L("Adjust Colours"), size: CGSize(width: 900, height: 580), min: CGSize(width: 680, height: 440)) {
            AdjustView(model: m, tool: self, choices: choices) { [weak c] in c?.windows.close("image-adjust") }
        }
    }

    func openMetadata(_ url: URL? = nil) {
        guard let c = controller, let u = picture(url) else { return }
        let m = MetadataModel(url: u)
        c.windows.forget("image-metadata")
        c.windows.show("image-metadata", title: Lf(L("Metadata – %@"), u.lastPathComponent), size: CGSize(width: 560, height: 480), min: CGSize(width: 460, height: 340)) {
            MetadataView(model: m, tool: self) { [weak c] in c?.windows.close("image-metadata") }
        }
    }

    func showImageDetails(_ url: URL) {
        guard let c = controller else { return }
        c.windows.forget("image-details")
        c.windows.show("image-details", title: Lf(L("Details – %@"), url.lastPathComponent), size: CGSize(width: 520, height: 520), min: CGSize(width: 360, height: 300)) {
            ImageDetailsView(url: url)
        }
    }

    /// Writes tags into an original: a new copy is written beside it, the old file goes to the Trash (so it can be
    /// put back) and the copy takes its name. Nil when it worked, else why not.
    func saveTags(_ values: [String: String], to url: URL) -> String? {
        if System.selfTest && !System.isScratch(url) { System.record("tags \(url.lastPathComponent)"); return nil }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try MetadataWriter.write(values, from: url, to: tmp)
            try System.trash(url)
            try FileManager.default.moveItem(at: tmp, to: url)
            return nil
        } catch {
            return (error as? ImageError)?.message ?? error.localizedDescription
        }
    }

    /// Opens files in the one checksum window (more files are added to it).
    func openChecksums(_ urls: [URL]) {
        guard let c = controller else { return }
        let fresh = !c.windows.isVisible("checksums")
        if fresh { checksums = ChecksumModel(tool: self); c.windows.forget("checksums") }
        if !urls.isEmpty { checksums.open(urls) }
        else if fresh { checksums.status = L("Drop files here to hash them.") }
        c.windows.show("checksums", title: L("Checksums"), size: CGSize(width: 760, height: 480), min: CGSize(width: 520, height: 360)) {
            ChecksumView(model: checksums, tool: self) { [weak c] in c?.windows.close("checksums") }
        }
    }

    func openDropZones() {
        guard let c = controller else { return }
        DropZonesPanel.show(tool: self, controller: c)
    }

    /// Files dropped on the Dock icon or opened with the app: to the tool window in front, checksum files to the
    /// checksum window, pictures to resize, anything else to rename.
    func openFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let key = NSApp.keyWindow?.title
        if key == L("Batch Rename") { return openRename(urls) }
        if key == L("Checksums") { return openChecksums(urls) }
        if key == L("Resize and Convert Pictures") { return openImages(urls) }
        if urls.allSatisfy(ChecksumFile.isChecksumFile) { return openChecksums(urls) }
        if urls.allSatisfy({ ImageCodecs.isImage($0) }) { return openImages(urls) }
        openRename(urls)
    }

    // MARK: Rename history

    func record(_ b: RenameBatch) {
        history.add(b)
        System.writeOwn(history.encoded(), to: historyURL)
        let lines = RenameHistory.logLines(b).joined(separator: "\n") + "\n"
        if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(Data(lines.utf8)); try? h.close() }
        else { System.writeOwn(Data(lines.utf8), to: logURL) }
        model.recordActivity(.filesRenamed, Double(b.entries.count))
    }

    /// Puts the last batch back (only items still at their new names).
    func undoLastRename() {
        guard let i = history.batches.lastIndex(where: { !$0.undone && !$0.entries.isEmpty }) else { status = L("There is no rename to undo."); return }
        let batch = history.batches[i]
        let r = RenameExecutor.undo(batch)
        history.batches[i].undone = true
        renameModel.followUndo(batch)
        System.writeOwn(history.encoded(), to: historyURL)
        status = r.failures.isEmpty ? Lf(L("Put back %d items."), r.restored)
            : Lf(L("Put back %d items; %d couldn't go back: %@"), r.restored, r.failures.count, r.failures.joined(separator: "; "))
        renameModel.status = status
        if !System.selfTest && !(controller?.windows.isVisible("rename") ?? false) { controller?.tell(status) }
    }

    // MARK: Templates

    func templates() -> [TemplateEntry] { Templates.list(templatesFolder, settings: settings.templates) }

    /// New File Here: asks for the name first (prefilled), creates the copy, then shows it selected in Finder.
    func newFile(template index: Int, in folder: URL) {
        let list = Templates.list(templatesFolder, settings: settings.templates, parent: folder.lastPathComponent)
        guard index >= 0, index < list.count else { return tell(L("That template isn't in the templates folder any more.")) }
        let t = list[index]
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            return tell(Lf(L("New items can't be made in “%@”: you don't have permission to write there."), folder.lastPathComponent))
        }
        if !settings.templates.askName { _ = create(t, in: folder, name: nil); return }
        guard let c = controller else { return }
        c.windows.forget("newfile")
        c.windows.show("newfile", title: Lf(L("New %@"), t.title), size: CGSize(width: 440, height: 170), min: CGSize(width: 380, height: 150), resizable: false) {
            NewFilePanel(template: t, folder: folder) { [weak self, weak c] name in
                c?.windows.close("newfile")
                if let name { self?.create(t, in: folder, name: name) }
            }
        }
    }

    @discardableResult
    func create(_ t: TemplateEntry, in folder: URL, name: String?) -> URL? {
        do {
            if System.selfTest && !System.isScratch(folder.appendingPathComponent("x")) { System.record("new file \(name ?? t.newName)"); return nil }
            let u = try Templates.create(t, in: folder, name: name)
            System.reveal(u)
            return u
        } catch { tell(error.localizedDescription); return nil }
    }

    func openTemplatesFolder() {
        if Templates.isEmpty(templatesFolder) { try? Templates.installExamples(in: templatesFolder) }
        System.open(templatesFolder)
    }

    func tell(_ text: String) {
        status = text
        controller?.tell(text)
    }

    // MARK: Pictures from elsewhere

    /// Converts files with a preset without the window (Finder preset items, drop zones, watched folders, links).
    @discardableResult
    func convert(_ urls: [URL], presetID: String, folder: URL? = nil) -> ImageRunner? {
        guard let p = settings.images.preset(id: presetID) else { tell(L("That preset doesn't exist any more.")); return nil }
        let r = ImageRunner(tool: self)
        r.headless = true
        r.add(urls)
        backgroundRunners.append(r)
        if r.items.isEmpty {
            tell(r.skipped.isEmpty ? L("Nothing to convert.") : Lf(L("Nothing to convert: %@"), r.skipped.map { "\($0.name) (\($0.reason))" }.joined(separator: ", ")))
            return r
        }
        if !r.skipped.isEmpty { tell(Lf(L("%d files were left out: %@"), r.skipped.count, r.skipped.map(\.name).joined(separator: ", "))) }
        r.start(preset: p, folder: folder)
        backgroundRunners.removeAll { !$0.running && $0 !== r }
        return r
    }

    // MARK: Watched folders

    func syncWatches() {
        let wanted = active && partOn("automation") ? settings.images.watches.filter(\.enabled) : []
        for (k, w) in watchers where !wanted.contains(where: { $0.id == k && $0.path == w.path }) { w.stop(); watchers[k] = nil }
        for w in wanted where watchers[w.id] == nil {
            let fw = FolderWatch(path: (w.path as NSString).expandingTildeInPath) { [weak self] new in
                guard let self, let current = self.settings.images.watches.first(where: { $0.id == w.id }) else { return }
                let pictures = new.filter { ImageCodecs.isImage($0) && !$0.lastPathComponent.hasPrefix(".") }
                guard !pictures.isEmpty else { return }
                // Results go into a "Converted" folder so they aren't picked up again.
                let out = URL(fileURLWithPath: (current.path as NSString).expandingTildeInPath).appendingPathComponent(L("Converted"))
                self.convert(pictures, presetID: current.preset, folder: out)
            }
            fw.start()
            watchers[w.id] = fw
        }
    }

    func watchTemplates() {
        templatesWatch?.stop()
        try? FileManager.default.createDirectory(at: templatesFolder, withIntermediateDirectories: true)
        let w = FolderWatch(path: templatesFolder.path) { _ in }
        w.onAnyChange = { [weak self] in self?.writeFinderSpec() }
        w.start()
        templatesWatch = w
    }

    var watchCount: Int { watchers.count }
    func watcher(_ id: String) -> FolderWatch? { watchers[id] }

    // MARK: Finder

    /// The menu the Finder extension shows, written whenever it may change.
    func finderSpec() -> FinderMenuSpec {
        var s = FinderMenuSpec()
        s.enabled = active
        s.submenuTitle = AppInfo.name
        s.hideIcons = settings.finder.hideIcons
        let parts: [String: String] = ["rename": "rename", "images": "images", "checksums": "checksums", "newfile": "templates", "copypath": "", "searchhere": "", "diskmap": "", "dupes": "", "uninstall": "", "whosusing": ""]
        let titles: [String: (String, String)] = [
            "rename": (L("Rename…"), "pencil"), "images": (L("Resize and Convert"), "photo"), "checksums": (L("Checksums…"), "number"),
            "newfile": (L("New File Here"), "doc.badge.plus"), "copypath": (L("Copy Path"), "doc.on.clipboard"),
            "searchhere": (L("Search Here…"), "magnifyingglass"),
            "diskmap": (L("Show Disk Space"), "chart.pie"), "dupes": (L("Find Duplicates"), "doc.on.doc"),
            "uninstall": (L("Uninstall with Leftovers…"), "trash.square"),
            "whosusing": (L("What's Using This?"), "lock.doc"),
        ]
        let diskParts: [String: String] = ["diskmap": "space", "dupes": "duplicates", "uninstall": "uninstaller"]
        for id in FinderSettings.order {
            let part = parts[id] ?? ""
            var placement = settings.finder.placement(id)
            if !part.isEmpty && !partOn(part) { placement = .hidden }
            // Search Here needs File Search switched on.
            if id == "searchhere", let t = ToolCatalog.tool("search"), !model.isActive(t) { placement = .hidden }
            // Disk Space's items need that tool (and the part) switched on.
            if let dp = diskParts[id] {
                let disk = controller?.model.module("disk") as? DiskTool
                if let t = ToolCatalog.tool("disk"), !model.isActive(t) || disk?.partOn(dp) == false { placement = .hidden }
            }
            // What's Using This needs System Diagnostics (and its part) switched on.
            if id == "whosusing" {
                let diag = controller?.model.module("system") as? DiagTool
                if let t = ToolCatalog.tool("system"), !model.isActive(t) || diag?.partOn("locks") == false { placement = .hidden }
            }
            s.commands.append(FinderCommandSpec(id: id, title: titles[id]!.0, symbol: titles[id]!.1, placement: placement))
        }
        s.presets = settings.images.presets.filter(\.enabled).map { p in
            FinderPresetSpec(id: p.id, title: p.name, folder: p.folder, accepts: [])
        }
        s.templates = templates().enumerated().map { FinderTemplateSpec(index: $0.offset, title: $0.element.title, isFolder: $0.element.isFolder, path: $0.element.url.path) }
        s.imageExtensions = FileToolsTool.imageExtensions
        s.strings = [
            "resizeWindow": L("Resize or Convert…"), "configure": L("Configure Presets…"), "openTemplates": L("Open Templates Folder"),
            "noTemplates": L("No templates yet"), "cantWrite": L("Can't create items here"), "copyPath": L("Copy Path"),
            "copyQuoted": L("Copy Path for Terminal (quoted)"), "copyName": L("Copy Name"),
        ]
        return s
    }

    static let imageExtensions: [String] = {
        let ids = (CGImageSourceCopyTypeIdentifiers() as? [String]) ?? []
        var exts = Set<String>()
        for id in ids { if let t = UTType(id) { for e in t.tags[.filenameExtension] ?? [] { exts.insert(e.lowercased()) } } }
        return exts.sorted()
    }()

    func writeFinderSpec() {
        System.writeOwn(finderSpec().encoded(), to: finderFolder.appendingPathComponent("menu.json"))
    }

    /// A choice made in Finder: the extension wrote the list file and sent `run/filetools/finder?list=<name>`.
    func handleHandoff(_ name: String) throws {
        guard FinderHandoff.isValidName(name) else { throw ToolError(message: L("That Finder hand-off isn't valid.")) }
        let url = handoffFolder.appendingPathComponent(name + ".txt")
        guard let data = try? Data(contentsOf: url), let h = FinderHandoff.decode(data) else {
            throw ToolError(message: L("The items chosen in Finder couldn't be read. Try again."))
        }
        try? FileManager.default.removeItem(at: url)
        perform(finder: h)
    }

    func perform(finder h: FinderHandoff) {
        let urls = h.paths.map { URL(fileURLWithPath: $0) }
        let parts = h.action.split(separator: ":").map(String.init)
        switch parts.first ?? "" {
        case "rename": openRename(urls)
        case "images":
            if parts.count >= 3, parts[1] == "preset" { convert(urls, presetID: parts[2...].joined(separator: ":")) }
            else if parts.count == 2, parts[1] == "configure" { controller?.openSettings("filetools"); controller?.nav.open("filetools", highlight: "filetools.presets") }
            else { openImages(urls) }
        case "checksums": openChecksums(urls)
        case "newfile":
            let folder = URL(fileURLWithPath: h.target.isEmpty ? (urls.first?.path ?? NSHomeDirectory()) : h.target)
            newFile(template: Int(parts.count > 1 ? parts[1] : "") ?? -1, in: folder)
        case "templates": openTemplatesFolder()
        case "diskmap", "dupes", "uninstall":
            let paths = urls.isEmpty ? [h.target].filter { !$0.isEmpty } : urls.map(\.path)
            (controller?.model.module("disk") as? DiskTool)?.perform(finder: parts[0], paths: paths)
        case "whosusing":
            let paths = urls.isEmpty ? [h.target].filter { !$0.isEmpty } : urls.map(\.path)
            (controller?.model.module("system") as? DiagTool)?.perform(finder: "whosusing", paths: paths)
        case "searchhere":
            let folder = h.target.isEmpty ? (urls.first?.path ?? "") : h.target
            guard let search = controller?.model.module("search") as? SearchTool else { return }
            search.searchIn(folder: folder)
        case "copypath":
            let style = parts.count > 1 ? parts[1] : "plain"
            let text = urls.map { u -> String in
                switch style {
                case "quoted": return "'" + u.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
                case "name": return u.lastPathComponent
                default: return u.path
                }
            }.joined(separator: style == "quoted" ? " " : "\n")
            System.copy(text)
        default:
            tell(Lf(L("Unknown Finder action “%@”."), h.action))
        }
    }

    // MARK: Command line and links

    func run(_ action: String, arguments: [String]) throws -> String {
        // Positional arguments arrive as arg00=… (or plain), named ones as key=value.
        let parsed = RunArguments(arguments)
        let named = parsed.named, positional = parsed.positional
        let files = (positional + (named["files"]?.split(separator: "\n").map(String.init) ?? [])).filter { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        switch action {
        case "finder":
            try handleHandoff(named["list"] ?? "")
            return ""
        case "rename":
            guard partOn("rename") else { throw ToolError(message: L("Batch rename is switched off.")) }
            openRename(files); return ""
        case "undo-rename":
            undoLastRename(); return status
        case "images":
            guard partOn("images") else { throw ToolError(message: L("Resize and convert is switched off.")) }
            openImages(files); return ""
        case "checksums":
            guard partOn("checksums") else { throw ToolError(message: L("Checksums are switched off.")) }
            openChecksums(files); return ""
        case "drop-zones": openDropZones(); return ""
        case "new":
            guard positional.count >= 2 else { throw ToolError(message: L("Give a template name and a folder.")) }
            let list = templates()
            guard let i = list.firstIndex(where: { $0.title.caseInsensitiveCompare(positional[0]) == .orderedSame || $0.url.lastPathComponent == positional[0] }) else {
                throw ToolError(message: Lf(L("There is no template called “%@”."), positional[0]))
            }
            let folder = URL(fileURLWithPath: (positional[1] as NSString).expandingTildeInPath)
            return create(list[i], in: folder, name: positional.count > 2 ? positional[2] : nil)?.path ?? ""
        case "convert", "resize":
            // From a link: convert with a preset, then call back x-success / x-error with the result.
            guard let presetName = named["preset"],
                  let p = settings.images.presets.first(where: { $0.id == presetName || $0.name.caseInsensitiveCompare(presetName) == .orderedSame || $0.path.caseInsensitiveCompare(presetName) == .orderedSame }) else {
                throw ToolError(message: L("Give preset=<name> with one of your presets."))
            }
            var list = files
            if let l = named["list"], let text = try? String(contentsOfFile: (l as NSString).expandingTildeInPath, encoding: .utf8) {
                list += FileToolsCLI.listFile(text).map { URL(fileURLWithPath: $0) }
            }
            let folder = named["destination"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            var job = ImageJob(preset: p, settings: settings.images, folder: folder,
                               ops: ImageFileOps(trash: { u in try System.onMain { try System.trash(u) } }))
            if named["remove-original"] == "yes" { job.settings.afterSuccess = .trash }
            if let c = named["crop"] {
                let n = c.split(separator: ",").compactMap { Double($0) }
                if n.count == 4 { job.settings.crop = CropRect(x: n[0], y: n[1], width: n[2], height: n[3]) }
            }
            if named["stitch"] == "yes" { job.preset.format = .pdf; job.settings.stitchPDF = true }
            let results: [ImageResult] = job.settings.stitchPDF ? [ImageProcessor.stitchPDF(list, job: job, name: named["name"] ?? "")]
                : list.map { ImageProcessor.process($0, job: job) }
            let ok = results.allSatisfy { $0.status == .done || $0.status == .copied }
            let outputs = results.flatMap(\.outputs).map(\.path)
            let callback = ok ? named["x-success"] : named["x-error"]
            if let cb = callback, var comps = URLComponents(string: cb) {
                comps.queryItems = (comps.queryItems ?? []) + (ok ? [URLQueryItem(name: "output", value: outputs.joined(separator: "\n"))]
                    : [URLQueryItem(name: "errorMessage", value: results.filter { $0.status != .done && $0.status != .copied }.map { "\($0.input.lastPathComponent): \($0.message)" }.joined(separator: "; "))])
                if let u = comps.url { System.open(u) }
            }
            if !ok && callback == nil { tell(L("Some files couldn't be converted.")) }
            return outputs.joined(separator: "\n")
        default:
            throw ToolError(message: Lf(L("File Tools has no action “%@”."), action))
        }
    }
}

/// Watches a folder for new files (kernel events on the folder, then a comparison of its contents). A file counts
/// as arrived when its size stayed the same for a moment.
final class FolderWatch {
    let path: String
    private var source: DispatchSourceFileSystemObject?
    private var known: Set<String> = []
    private let onNew: ([URL]) -> Void
    /// Called on any change of the folder's contents (added, removed or renamed items).
    var onAnyChange: (() -> Void)?
    private var pending: DispatchWorkItem?

    init(path: String, onNew: @escaping ([URL]) -> Void) {
        self.path = path; self.onNew = onNew
    }

    func listing() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []) }

    func start() {
        known = listing()
        if System.selfTest { return }
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        s.setEventHandler { [weak self] in self?.changed() }
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    func stop() { source?.cancel(); source = nil; pending?.cancel() }

    /// Something changed: wait until new files stop growing, then report them.
    func changed() {
        pending?.cancel()
        let t = DispatchWorkItem { [weak self] in self?.check() }
        pending = t
        if System.selfTest { t.perform() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: t) }
    }

    func check() {
        let now = listing()
        let new = now.subtracting(known)
        let any = now != known
        known = now
        if any { onAnyChange?() }
        let urls = new.sorted().map { URL(fileURLWithPath: path).appendingPathComponent($0) }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        if !urls.isEmpty { onNew(urls) }
    }
}

/// Services (right-click › Services or Quick Actions): the fallback when the Finder extension is off.
final class FileServices: NSObject {
    weak var tool: FileToolsTool?

    static func files(_ pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    @objc func renameFiles(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        tool?.openRename(Self.files(pb))
    }
    @objc func resizeImages(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        tool?.openImages(Self.files(pb))
    }
    @objc func checksums(_ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        tool?.openChecksums(Self.files(pb))
    }
}
