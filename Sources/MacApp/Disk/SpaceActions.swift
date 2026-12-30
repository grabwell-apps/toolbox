import AppKit
import PDFKit
import SwiftUI
import ToolboxCore
import UniformTypeIdentifiers

/// Space window additions: the PDF report and printing, masks, Finder-like file commands, dragging items out, and
/// opening a second view of the same scan.
extension SpaceDocument {
    // MARK: Masks

    /// What the chosen mask hides on the map (nil = no mask).
    var maskTest: ((Int32) -> Bool)? {
        guard let id = maskID, let f = settings.filters.filter(id), !f.isEmpty, let t = shown else { return nil }
        return SpaceMask.test(f, tree: t)
    }

    var maskName: String? { maskID.flatMap { settings.filters.filter($0)?.name } }

    /// "Rescan with the mask as a filter": the mask's filter becomes the window's filter (sizes recalculated).
    func useMaskAsFilter() {
        guard let id = maskID else { return }
        maskID = nil
        filterID = id
        message = Lf(L("Filtered by “%@”: sizes are recalculated without what the mask hid."), settings.filters.filter(id)?.name ?? "")
    }

    // MARK: Report and printing

    /// The visible tree rows as a PDF (expand fully first for a full report), with a picture of the map.
    func reportPDF() -> Data? {
        guard let t = shown else { return nil }
        let lines = SpaceReport.lines(t, rows: rows(), measure: measure, style: settings.sizeStyle, unit: settings.unit, rootTitle: title)
        let opts = settings.map
        let mask = maskTest
        let map: ((CGContext, CGSize) -> Void)? = settings.reportWithMap ? { ctx, size in
            MapRenderer.drawWhole(t, root: 0, in: ctx, size: size, options: opts, masked: mask)
        } : nil
        return SpaceReport.pdf(title: Lf(L("Disk Space: %@"), title), summary: DiskCLI.summary(t, style: settings.sizeStyle),
                               lines: lines, paper: settings.reportPaper, map: map)
    }

    func saveReport(to url: URL) {
        guard let d = reportPDF() else { return }
        do { try System.write(d, to: url); message = Lf(L("Saved %@."), url.lastPathComponent) } catch { message = error.localizedDescription }
    }

    func printReport() {
        guard let d = reportPDF() else { return }
        System.printPDF(d, title: title)
    }

    // MARK: Finder-like file commands

    func url(_ n: Int32) -> URL? { shown.map { URL(fileURLWithPath: $0.path(n)) } }

    /// Puts the items on the clipboard (Finder can paste them too).
    func copyItems(_ nodes: [Int32]) {
        let urls = nodes.compactMap(url)
        guard !urls.isEmpty else { return }
        System.copyFiles(urls)
        tool.cutPaths = []
        message = Lf(L("Copied %d items."), urls.count)
    }

    /// Like Copy, but Paste here moves them.
    func cutItems(_ nodes: [Int32]) {
        let ok = nodes.filter { refusal($0) == nil }
        guard !ok.isEmpty else { message = nodes.compactMap { refusal($0) }.first ?? ""; return }
        let urls = ok.compactMap(url)
        System.copyFiles(urls)
        tool.cutPaths = urls.map(\.path)
        message = Lf(L("Cut %d items: choose Paste in a folder to move them there."), urls.count)
    }

    /// The folder a paste or new folder goes into (the item itself, or the folder it's in).
    func folderFor(_ n: Int32) -> Int32? {
        guard let t = shown, n < t.count else { return nil }
        if t.isFolder(n) && !t.flags(n).contains(.virtualRoot) { return n }
        let p = t.parent[Int(n)]
        return p >= 0 ? p : nil
    }

    var canPaste: Bool { !System.clipboardFiles().isEmpty && tree?.loadedFromFile != true }

    /// Copies (or moves, after Cut) the files on the clipboard into the folder; names that clash get a number.
    func paste(into n: Int32) {
        guard let folderNode = folderFor(n), let t = shown else { return }
        let folder = URL(fileURLWithPath: t.path(folderNode))
        let files = System.clipboardFiles()
        guard !files.isEmpty else { message = L("There are no files on the clipboard."); return }
        var done = 0, failed: [String] = []
        let moving = Set(tool.cutPaths)
        var touched = Set<String>()
        for src in files {
            if src.path == folder.path || SpaceTargets.isInside(folder.path, src.path) { failed.append("\(src.lastPathComponent): " + L("can't go inside itself")); continue }
            let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            let name = UniqueName.next(src.lastPathComponent, taken: taken)
            let dst = folder.appendingPathComponent(name)
            do {
                if moving.contains(src.path) { try System.moveItem(src, to: dst); touched.insert(src.deletingLastPathComponent().path) }
                else { try System.copyNew(src, to: dst) }
                done += 1
            } catch { failed.append("\(src.lastPathComponent): \(error.localizedDescription)") }
        }
        if !moving.isEmpty { tool.cutPaths = [] }
        message = String(format: moving.isEmpty ? L("Copied %d items here.") : L("Moved %d items here."), done) + (failed.isEmpty ? "" : "\n" + L("Not done:") + " " + failed.joined(separator: "; "))
        rescanAfterChange([folder.path] + Array(touched))
    }

    /// Renames an item (asks for the new name).
    func renameItem(_ n: Int32) {
        guard let t = shown, let src = url(n) else { return }
        if let r = refusal(n) { message = r; return }
        guard let typed = System.askText("disk.rename", title: L("Rename"), text: Lf(L("New name for “%@”:"), t.name(n)), value: t.name(n)) else { return }
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains("/"), name != "." && name != ".." else { message = L("That name can't be used."); return }
        guard name != t.name(n) else { return }
        let dst = src.deletingLastPathComponent().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dst.path) { message = Lf(L("“%@” already exists there."), name); return }
        do { try System.moveItem(src, to: dst); message = Lf(L("Renamed to “%@”."), name); rescanAfterChange([src.deletingLastPathComponent().path]) }
        catch { message = error.localizedDescription }
    }

    /// Makes a new folder inside the item's folder (asks for the name).
    func newFolder(in n: Int32) {
        guard let folderNode = folderFor(n), let t = shown else { return }
        let folder = URL(fileURLWithPath: t.path(folderNode))
        let taken = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        guard let typed = System.askText("disk.new-folder", title: L("New Folder"), text: Lf(L("Name of the new folder in “%@”:"), folder.lastPathComponent),
                                         value: UniqueName.next(L("untitled folder"), taken: taken)) else { return }
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains("/") else { message = L("That name can't be used."); return }
        if taken.contains(name) { message = Lf(L("“%@” already exists there."), name); return }
        do { try System.makeFolder(folder.appendingPathComponent(name)); message = Lf(L("Made the folder “%@”."), name); rescanAfterChange([folder.path]) }
        catch { message = error.localizedDescription }
    }

    /// Scans again the outermost of the changed folders that the tree knows.
    func rescanAfterChange(_ folders: [String]) {
        guard let t = tree, t.loadedFromFile != true || indexFolder != nil else { return }
        let nodes = Set(folders.compactMap { t.find($0) })
        let outer = nodes.filter { n in !nodes.contains { $0 != n && t.isAncestor($0, of: n) } }
        for n in outer { rescan(n) }
    }

    // MARK: Dragging out

    /// File URLs to drag out for an item (only with the setting on; refused items can't be dragged).
    func dragURL(_ n: Int32) -> URL? {
        guard settings.dragOut, let t = shown, n < t.count, !t.flags(n).contains(.virtualRoot), t.path(n) != "" else { return nil }
        return url(n)
    }
}

extension DiskTool {
    /// A second window on the same scan: independent, or a twin that moves with this one.
    @discardableResult
    func openView(of doc: SpaceDocument, twin: Bool) -> SpaceDocument {
        let d = SpaceDocument(tool: self)
        d.adopt(doc, twin: twin)
        addDocument(d)
        show(d)
        return d
    }

    /// File Search when it's on and has an index (loaded or saved).
    var searchTool: SearchTool? {
        guard let s = model.module("search") as? SearchTool, model.isActive(ToolCatalog.find("search")!), s.hasIndex else { return nil }
        return s
    }

    /// The File Search index for a one-off read (read from its file when it isn't loaded).
    var searchIndex: FileIndex? { searchTool?.indexForReading() }

    /// Resets every privacy permission of the app to "never asked" (Full Disk Access, folders, Automation…).
    func resetPrivacy() {
        let a = System.ask("disk.privacy-reset", title: L("Reset this app's privacy permissions?"),
                           text: L("Full Disk Access, folder access, Automation and the other permissions go back to “never asked”. macOS asks again when a tool needs one. Restart the app afterwards."),
                           buttons: [L("Reset"), L("Cancel")])
        guard a == 0 else { return }
        if System.resetPrivacy(bundleID: AppInfo.bundleID) {
            if System.ask("disk.privacy-restart", title: L("Permissions reset"), text: L("Restart Grabwell Toolbox now so the change takes effect?"),
                          buttons: [L("Restart"), L("Later")], style: .informational) == 0 { System.relaunch() }
        } else {
            System.copy(PrivacyReset.terminalLine(bundleID: AppInfo.bundleID))
            _ = System.ask("disk.privacy-terminal", title: L("Couldn't reset from the app"),
                           text: L("The Terminal command is on the clipboard: paste it into Terminal and press Return, then restart the app."),
                           buttons: [L("OK")], style: .informational)
        }
    }
}

extension System {
    /// Files on the clipboard (file URLs only).
    static func clipboardFiles() -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    /// Prints a PDF with the standard print panel (preview, page setup and Save as PDF included). Recorded in tests.
    static func printPDF(_ data: Data, title: String) {
        if selfTest { return record("print \(title)") }
        guard let doc = PDFDocument(data: data) else { return }
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        guard let op = doc.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else { return }
        op.jobTitle = title
        op.printPanel.options.formUnion([.showsPreview, .showsPaperSize, .showsOrientation, .showsScaling])
        NSApp.activate()
        op.run()
    }

    /// `tccutil reset All <id>` for our own bundle id (a public command, no password). Recorded in tests.
    static func resetPrivacy(bundleID: String) -> Bool {
        if selfTest { record("tccutil " + PrivacyReset.arguments(bundleID: bundleID).joined(separator: " ")); return true }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = PrivacyReset.arguments(bundleID: bundleID)
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Starts dragging files out of a view (copies only, so a slip never moves anything). Recorded in tests.
    static func dragFiles(_ urls: [URL], from view: NSView, event: NSEvent, source: NSDraggingSource) {
        if selfTest { return record("drag \(urls.map(\.lastPathComponent).joined(separator: ","))") }
        let items = urls.map { u -> NSDraggingItem in
            let i = NSDraggingItem(pasteboardWriter: u as NSURL)
            let icon = NSWorkspace.shared.icon(forFile: u.path)
            let p = view.convert(event.locationInWindow, from: nil)
            i.setDraggingFrame(NSRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32), contents: icon)
            return i
        }
        view.beginDraggingSession(with: items, event: event, source: source)
    }
}
