import AppKit
import Quartz
import ToolboxCore

/// File Search's outside effects. In the self-test volumes are a stub (never the real disks), files are only
/// changed inside the scratch folder, and panels, Quick Look and other apps are only recorded.
extension System {
    static var stubSearchVolumes: [VolumeInfo] = []
    static var stubConflict: (choice: Int, all: Bool) = (0, false)
    static var stubSpotlight: [String] = []

    /// Mounted volumes to offer for indexing.
    static func searchVolumes() -> [VolumeInfo] {
        if selfTest { return stubSearchVolumes }
        return VolumeInfo.mounted()
    }

    /// Opens files with their default apps (or one chosen app).
    static func openFiles(_ urls: [URL], with app: URL? = nil) {
        if selfTest { return record("open \(urls.map(\.lastPathComponent).joined(separator: ","))\(app.map { " with " + $0.lastPathComponent } ?? "")") }
        if let app {
            NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            for u in urls { NSWorkspace.shared.open(u) }
        }
    }

    /// Shows a folder in the chosen file manager (Finder when none is set).
    static func openFolder(_ folder: URL, selecting item: URL?, manager: String) {
        if selfTest { return record("show folder \(folder.lastPathComponent)\(manager.isEmpty ? "" : " in " + (manager as NSString).lastPathComponent)") }
        if !manager.isEmpty, FileManager.default.fileExists(atPath: manager) {
            NSWorkspace.shared.open([folder], withApplicationAt: URL(fileURLWithPath: manager), configuration: NSWorkspace.OpenConfiguration())
        } else if let item {
            NSWorkspace.shared.activateFileViewerSelecting([item])
        } else {
            NSWorkspace.shared.open(folder)
        }
    }

    /// Moves or renames an item. In the self-test only inside the scratch folder.
    static func moveItem(_ src: URL, to dst: URL) throws {
        if selfTest, !(isScratch(src) && isScratch(dst)) { return record("move \(src.lastPathComponent) → \(dst.lastPathComponent)") }
        try FileManager.default.moveItem(at: src, to: dst)
    }

    /// Copies an item (no replacing: the caller decides about clashes first).
    static func copyNew(_ src: URL, to dst: URL) throws {
        if selfTest, !isScratch(dst) { return record("copy file \(dst.lastPathComponent)") }
        try FileManager.default.copyItem(at: src, to: dst)
    }

    /// Deletes an item outright (after the user agreed). In the self-test only inside the scratch folder.
    static func deleteNow(_ url: URL) throws {
        if selfTest {
            record("delete \(url.lastPathComponent)")
            if isScratch(url) { try FileManager.default.removeItem(at: url) }
            return
        }
        try FileManager.default.removeItem(at: url)
    }

    /// Moves to the Trash and returns where it went (for undo).
    static func trashReturning(_ url: URL) throws -> URL? {
        if selfTest {
            record("trash \(url.lastPathComponent)")
            guard isScratch(url), let root = scratchRoot else { return nil }
            let bin = root.appendingPathComponent(".Trash-test")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let dst = bin.appendingPathComponent(ResultAction.keepBothName(url.lastPathComponent) { FileManager.default.fileExists(atPath: bin.appendingPathComponent($0).path) })
            let firstTry = bin.appendingPathComponent(url.lastPathComponent)
            let target = FileManager.default.fileExists(atPath: firstTry.path) ? dst : firstTry
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        return out as URL?
    }

    static func makeAlias(of target: URL, at alias: URL) throws {
        if selfTest, !isScratch(alias) { return record("alias \(alias.lastPathComponent)") }
        let data = try target.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(data, to: alias)
    }

    static func setDates(_ url: URL, created: Date?, modified: Date?, accessed: Date?) throws {
        if selfTest, !isScratch(url) { return record("set dates \(url.lastPathComponent)") }
        var attrs: [FileAttributeKey: Any] = [:]
        if let created { attrs[.creationDate] = created }
        if let modified { attrs[.modificationDate] = modified }
        if !attrs.isEmpty { try FileManager.default.setAttributes(attrs, ofItemAtPath: url.path) }
        if let accessed {
            var u = url
            var v = URLResourceValues()
            v.contentAccessDate = accessed
            try u.setResourceValues(v)
        }
    }

    static func makeFolder(_ url: URL) throws {
        if selfTest, !isScratch(url) { return record("new folder \(url.lastPathComponent)") }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    /// A file conflict while copying or moving: Keep Both (0), Replace (1), Skip (2), with "do this for the rest".
    static func askConflict(name: String, folder: String, remaining: Int) -> (choice: Int, all: Bool) {
        if selfTest { record("ask search.conflict: \(name)"); return stubConflict }
        let a = NSAlert()
        a.messageText = Lf(L("“%@” already exists in “%@”."), name, folder)
        a.informativeText = L("Replacing puts the item that is there now in the Trash.")
        for b in [L("Keep Both"), L("Replace"), L("Skip")] { a.addButton(withTitle: b) }
        if remaining > 0 {
            a.showsSuppressionButton = true
            a.suppressionButton?.title = Lf(L("Do the same for the other %d conflicts"), remaining)
        }
        NSApp.activate()
        let r = a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return (r, a.suppressionButton?.state == .on)
    }

    /// Text answers for `askText` in the self-test (names), before the numeric stubs.
    static var stubTextAnswers: [String: String] = [:]

    /// Asks for a number or text (run count). nil = cancelled.
    static func askText(_ id: String, title: String, text: String, value: String) -> String? {
        if selfTest { record("ask \(id): \(title)"); return stubTextAnswers[id] ?? stubAnswers[id].map(String.init) }
        let a = NSAlert()
        a.messageText = title; a.informativeText = text
        a.addButton(withTitle: L("OK")); a.addButton(withTitle: L("Cancel"))
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        a.accessoryView = field
        a.window.initialFirstResponder = field
        NSApp.activate()
        return a.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    /// The Quick Look panel for these files (Space).
    static func quickLook(_ urls: [URL], controller: QuickLookSource) {
        if selfTest { return record("quick look \(urls.count)") }
        controller.quickLookItems = urls
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists() && panel.isVisible { panel.orderOut(nil) } else { panel.makeKeyAndOrderFront(nil) }
    }

    /// Spotlight's own index for `spotlight:` searches (only paths inside the given roots are kept).
    static func spotlightPaths(_ query: String, limit: Int = 5000) -> [String] {
        if selfTest { return stubSpotlight }
        let q = query.contains("kMDItem") || query.contains("==") ? query : "kMDItemFSName == '*\(query.replacingOccurrences(of: "'", with: ""))*'cd"
        guard let mdq = MDQueryCreate(kCFAllocatorDefault, q as CFString, nil, nil) else { return [] }
        MDQuerySetMaxCount(mdq, limit)
        guard MDQueryExecute(mdq, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        var out: [String] = []
        for k in 0..<MDQueryGetResultCount(mdq) {
            guard let raw = MDQueryGetResultAtIndex(mdq, k) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            if let p = MDItemCopyAttribute(item, kMDItemPath) as? String { out.append(p) }
        }
        return out
    }

    /// Size of a folder read from disk (for folders the index holds no size for).
    static func folderSize(_ url: URL, cancelled: () -> Bool) -> Int64 {
        var total: Int64 = 0
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey], options: []) else { return 0 }
        for case let u as URL in e {
            if cancelled() { break }
            let v = try? u.resourceValues(forKeys: [.fileSizeKey])
            total += Int64(v?.fileSize ?? 0)
        }
        return total
    }
}

/// Something that feeds the Quick Look panel.
protocol QuickLookSource: AnyObject {
    var quickLookItems: [URL] { get set }
}
