import AppKit
import Quartz
import QuickLookThumbnailing
import ToolboxCore

/// Round A's outside effects for the disk tools. In the self-test they only record, or act inside the scratch
/// folder (aliases, tags); Quick Look, compressing, full screen, other volumes' Trash bins and thumbnails never run.
extension System {
    /// Shows files in the Quick Look panel (Space in the tree or map).
    static func quickLook(_ urls: [URL]) {
        if selfTest { return record("quick look \(urls.count)") }
        QuickLookFeeder.shared.show(urls)
    }

    /// Makes a Finder alias next to the item ("name alias").
    @discardableResult
    static func makeAlias(_ url: URL) throws -> URL {
        let dst = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + " " + L("alias"))
        if selfTest && !isScratch(dst) { record("alias \(url.lastPathComponent)"); return dst }
        let data = try url.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(data, to: dst)
        if selfTest { record("alias \(url.lastPathComponent)") }
        return dst
    }

    /// Finder tags of an item.
    static func tags(_ url: URL) -> [String] { (try? url.resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? [] }
    static func setTags(_ tags: [String], on url: URL) throws {
        if selfTest && !isScratch(url) { return record("tags \(url.lastPathComponent)") }
        try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
        if selfTest { record("tags \(url.lastPathComponent): \(tags.joined(separator: ","))") }
    }

    /// Compresses items into a .zip next to the first (like Finder's Compress).
    static func compress(_ urls: [URL]) -> URL? {
        guard let first = urls.first else { return nil }
        let folder = first.deletingLastPathComponent()
        var name = urls.count == 1 ? first.lastPathComponent + ".zip" : L("Archive") + ".zip"
        var i = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) { name = (urls.count == 1 ? first.lastPathComponent : L("Archive")) + " \(i).zip"; i += 1 }
        let dst = folder.appendingPathComponent(name)
        if selfTest { record("compress \(urls.count) → \(dst.lastPathComponent)"); return dst }
        let args = urls.count == 1 ? ["-c", "-k", "--sequesterRsrc", "--keepParent", first.path, dst.path] : ["-c", "-k", "--sequesterRsrc"] + urls.map(\.path) + [dst.path]
        return run("/usr/bin/ditto", args, writesTo: folder) == 0 ? dst : nil
    }

    /// Full screen for a tool window.
    static func toggleFullScreen(_ window: NSWindow?) {
        if selfTest { return record("full screen") }
        window?.toggleFullScreen(nil)
    }

    /// Paths of mounted volumes other than the startup disk (their Trash bins live there).
    static func otherVolumePaths() -> [String] {
        if selfTest { return stubDiskVolumes.map(\.path) }
        return diskVolumes().map(\.path).filter { $0 != "/" }
    }

    /// Empties Trash bins: in the self-test only folders inside the scratch folder are emptied, others are recorded.
    static func emptyTrash(_ folder: String) -> (count: Int, bytes: Int64, error: String?) {
        let fm = FileManager.default
        let u = URL(fileURLWithPath: folder)
        if selfTest && !isScratch(u.appendingPathComponent("x")) { record("empty trash \(folder)"); return (0, 0, nil) }
        guard let names = try? fm.contentsOfDirectory(atPath: folder) else { return (0, 0, fm.fileExists(atPath: folder) ? L("Can't open it (Full Disk Access may be needed).") : nil) }
        var count = 0, bytes: Int64 = 0, err: String?
        for n in names {
            let p = u.appendingPathComponent(n)
            let b = JunkScanner.size(p.path)
            do { try fm.removeItem(at: p); count += 1; bytes += b } catch { err = error.localizedDescription }
        }
        if selfTest { record("empty trash \(u.lastPathComponent)") }
        return (count, bytes, err)
    }

    /// A small picture of a file (Quick Look's thumbnail service); the self-test gets none.
    static func thumbnail(_ url: URL, size: CGFloat, done: @escaping (NSImage?) -> Void) {
        if selfTest { record("thumbnail \(url.lastPathComponent)"); return done(nil) }
        let r = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size), scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: r) { rep, _ in
            DispatchQueue.main.async { done(rep?.nsImage) }
        }
    }

    /// Runs the user's own command for a duplicate: %d = the duplicate, %k = the kept copy (quoted for the shell).
    static func runCustomCommand(_ template: String, dupe: String, kept: String) -> Int32 {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let line = template.replacingOccurrences(of: "%d", with: q(dupe)).replacingOccurrences(of: "%k", with: q(kept))
        if selfTest { record("custom command: \(line)"); return 0 }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-c", line]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        return 0
    }
}

/// Feeds the shared Quick Look panel.
final class QuickLookFeeder: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookFeeder()
    private var urls: [URL] = []
    func show(_ list: [URL]) {
        urls = list
        guard let p = QLPreviewPanel.shared() else { return }
        p.dataSource = self
        p.delegate = self
        p.reloadData()
        p.makeKeyAndOrderFront(nil)
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { urls[index] as NSURL }
}
