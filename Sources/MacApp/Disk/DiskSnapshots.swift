import AppKit
import ImageIO
import SwiftUI
import ToolboxCore

/// Disk Space pictures: the settings page, and each window at its minimum size and at a laptop size. Only small
/// generated trees under the scratch folder are scanned; disks and snapshots are stubs.
extension Snapshot {
    static func diskSnapshots(_ tool: DiskTool, model: AppModel, c: AppController, root: URL,
                              save: (AnyView, String, CGFloat, CGFloat?) -> Void, settings: (String, String, CGFloat, CGFloat) -> Void) {
        let base = root.appendingPathComponent("DiskSnap")
        let tree = base.appendingPathComponent("Tree")
        SelfTest.makeDiskTree(tree)
        defer { chmod(tree.appendingPathComponent("Locked").path, 0o755) }
        System.stubDiskVolumes = [
            SpaceVolume(path: tree.path, name: "Macintosh HD", kinds: [.startup, .encrypted], figures: VolumeFigures(total: 494_000_000_000, free: 15_500_000_000, availableImportant: 18_000_000_000)),  // run 2's figures (its line was cut)
            SpaceVolume(path: base.path, name: "Backup Disk", kinds: [.usb, .timeMachine], figures: VolumeFigures(total: 2_000_000_000_000, free: 1_100_000_000_000, availableImportant: 1_100_000_000_000)),
        ]
        System.stubSnapshots = [LocalSnapshot(name: "com.apple.TimeMachine.2026-12-20-101010.local", date: Date(), isTimeMachine: true)]
        System.stubContainerVolumes = [ContainerVolume(name: "Preboot", roles: ["Preboot"], used: 6_000_000_000), ContainerVolume(name: "VM", roles: ["VM"], used: 2_000_000_000)]
        if !tool.active { _ = model.setEnabled("disk", true) }

        settings("disk", "settings-disk-laptop", 1100, 720)
        settings("disk", "settings-disk-min", 480, 480)
        save(AnyView(ToolPage(model: model, controller: c, tool: ToolCatalog.tool("disk")!, wide: false).padding(24)), "page-disk-narrow-full", 480, nil)

        // The start screen, then a scan.
        let start = SpaceDocument(tool: tool)
        save(AnyView(SpaceWindowView(doc: start, tool: tool)), "space-start-laptop", 1180, 760)
        save(AnyView(SpaceWindowView(doc: start, tool: tool)), "space-start-min", 720, 480)
        let doc = SpaceDocument(tool: tool)
        doc.scan([tree.path])
        SelfTest.wait(20) { doc.phase == .done }
        doc.expandAll(level: 1)
        if let t = doc.shown, let v = t.find(tree.path + "/Videos") { doc.select(v) }
        save(AnyView(SpaceWindowView(doc: doc, tool: tool)), "space-scan-laptop", 1180, 760)
        save(AnyView(SpaceWindowView(doc: doc, tool: tool)), "space-scan-min", 720, 480)
        tool.update { $0.space.panes = .treeAndDetails }
        save(AnyView(SpaceWindowView(doc: doc, tool: tool)), "space-contents-min", 720, 480)
        tool.update { $0.space.panes = .treeAndMap }
        save(AnyView(SpaceListsView(doc: doc, page: .largest)), "space-largest-min", 560, 360)
        save(AnyView(SpaceListsView(doc: doc, page: .types)), "space-types-min", 560, 360)
        doc.showInfo = true
        if let t = doc.shown, let a = t.find(tree.path + "/Code/build"), let b = t.find(tree.path + "/Videos/holiday.mov") { doc.addToCollector([a, b]) }
        save(AnyView(SpaceWindowView(doc: doc, tool: tool)), "space-info-collector-laptop", 1180, 760)
        save(AnyView(SpaceWindowView(doc: doc, tool: tool)), "space-info-collector-min", 720, 480)
        tool.update { $0.space.map.style = .sunburst }
        doc.showInfo = false; doc.collector = []
        save(AnyView(SpaceWindowView(doc: doc, tool: tool)), "space-sunburst-laptop", 1180, 760)
        // Fix-up round: extra columns, the bubble map with a mask.
        tool.update { $0.space.map.style = .bubbles; $0.space.columns = [.files, .modified, .kind] }
        doc.maskID = "builtin.nohidden"
        save(AnyView(SpaceWindowView(doc: doc, tool: tool)), "space-bubbles-columns-laptop", 1180, 760)
        save(AnyView(SpaceWindowView(doc: doc, tool: tool)), "space-bubbles-columns-min", 720, 480)
        doc.maskID = nil
        tool.update { $0.space.map.style = .treemap; $0.space.columns = [] }
        if let pdf = doc.reportPDF(), let rep = NSPDFImageRep(data: pdf) {
            let img = NSImage(size: rep.size); img.addRepresentation(rep)
            save(AnyView(Image(nsImage: img).resizable().frame(width: 595, height: 842).background(Color.white)), "space-report-page1", 595, 842)
        }
        // Round A: quick duplicates and tooltips in the tree, the filter editor, the purgeable tile.
        tool.update { $0.space.quickDuplicates = .nameSize; $0.space.map.showFreeSpace = true; $0.space.columns = [.newest, .percentOfScan] }
        doc.focus = 0
        doc.expandAll(level: 2)
        save(AnyView(SpaceWindowView(doc: doc, tool: tool)), "space-roundA-laptop", 1180, 760)
        save(AnyView(SpaceWindowView(doc: doc, tool: tool)), "space-roundA-min", 720, 480)
        tool.update { $0.space.quickDuplicates = .off; $0.space.map.showFreeSpace = false; $0.space.columns = [] }
        tool.filterEditor.choose("builtin.novcs")
        save(AnyView(SpaceFilterEditor(model: tool.filterEditor)), "space-filters-laptop", 820, 480)
        save(AnyView(SpaceFilterEditor(model: tool.filterEditor)), "space-filters-min", 660, 360)
        doc.stop()

        // Duplicates.
        let d = base.appendingPathComponent("Dupes")
        Snapshot.writeSamplePicture(d.appendingPathComponent("Photos/beach.png"), shade: 0.6)
        Snapshot.writeSamplePicture(d.appendingPathComponent("Backup/Photos/beach.png"), shade: 0.6)
        for i in 0..<8 {
            for folder in ["Photos", "Backup/Photos"] {
                let u = d.appendingPathComponent("\(folder)/IMG_\(1000 + i)\(folder.hasPrefix("Backup") ? " copy" : "").jpg")
                try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: u.path, contents: Data(repeating: UInt8(i), count: 30_000 + i * 1000))
            }
        }
        let ses = tool.dupes
        tool.state.dupFolders = DupFolderList()
        ses.addFolder(d.appendingPathComponent("Photos").path)
        ses.addFolder(d.appendingPathComponent("Backup").path)
        ses.setRole(.reference, for: d.appendingPathComponent("Photos").path)
        ses.tab = .folders
        save(AnyView(DuplicatesView(session: ses)), "dupes-folders-laptop", 1040, 700)
        save(AnyView(DuplicatesView(session: ses)), "dupes-folders-min", 680, 460)
        ses.update { $0.options.ignoreSmallerOn = false }   // the sample pictures are small
        ses.scan()
        SelfTest.wait(20) { !ses.busy }
        ses.smartSelect()
        ses.message = ""
        save(AnyView(DuplicatesView(session: ses)), "dupes-results-laptop", 1040, 700)
        save(AnyView(DuplicatesView(session: ses)), "dupes-results-min", 680, 460)
        if let g = ses.results.groups.first(where: { ses.results.files[$0.keep].ext == "png" }), let f = g.dupes.first { ses.selection = [f] }
        save(AnyView(DuplicatesView(session: ses)), "dupes-preview-laptop", 1040, 700)
        save(AnyView(DuplicatesView(session: ses)), "dupes-preview-min", 680, 460)
        ses.selection = []
        // Round A: extra columns, thumbnails, the removed list, search terms.
        ses.update { $0.columns[DupMode.standard.rawValue] = [.name, .folder, .size, .modified, .match, .count, .kind] }
        save(AnyView(DuplicatesView(session: ses)), "dupes-columns-min", 680, 460)
        ses.update { $0.columns[DupMode.standard.rawValue] = nil; $0.grid = true }
        save(AnyView(DuplicatesView(session: ses)), "dupes-grid-laptop", 1040, 700)
        save(AnyView(DuplicatesView(session: ses)), "dupes-grid-min", 680, 460)
        ses.update { $0.grid = false }
        tool.state.removed = DupRemovalLog()
        tool.state.removed.add(.init(original: d.path + "/Backup/Photos/IMG_1001 copy.jpg", now: d.path + "/.Trash/IMG_1001 copy.jpg", size: 31_000, how: "trash"))
        tool.state.removed.add(.init(original: d.path + "/Backup/Photos/IMG_1002 copy.jpg", now: "", size: 32_000, how: "delete"))
        save(AnyView(DupRemovedView(session: ses)), "dupes-removed-min", 560, 320)
        tool.state.removed = DupRemovalLog()
        ses.tab = .exclusions
        save(AnyView(DuplicatesView(session: ses)), "dupes-exclusions-min", 680, 460)

        // Cleaner.
        let home = base.appendingPathComponent("Home")
        for (rel, n) in [("Library/Caches/com.example.Editor/cache.db", 4_000_000), ("Library/Caches/com.example.Browser/blob", 9_000_000), ("Library/Logs/Editor/old.log", 300_000)] {
            let u = home.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: u.path, contents: Data(count: n))
        }
        tool.cleaner.roots = CleanerRoots(home: home.path, system: home.appendingPathComponent("System").path, tmp: home.appendingPathComponent("tmp").path)
        tool.cleaner.scanJunk()
        SelfTest.wait(20) { !tool.cleaner.busy }
        tool.cleaner.expanded = [.userCaches]
        save(AnyView(CleanerView(session: tool.cleaner)), "cleaner-junk-laptop", 980, 680)
        save(AnyView(CleanerView(session: tool.cleaner)), "cleaner-junk-min", 640, 460)
        tool.cleaner.page = .maintenance
        save(AnyView(CleanerView(session: tool.cleaner)), "cleaner-upkeep-min", 640, 460)
        tool.cleaner.page = .check
        tool.check.run()
        SelfTest.wait(30) { !tool.check.running }
        save(AnyView(CleanerView(session: tool.cleaner)), "cleaner-check-laptop", 980, 680)
        save(AnyView(CleanerView(session: tool.cleaner)), "cleaner-check-min", 640, 460)
        tool.cleaner.page = .large
        save(AnyView(CleanerView(session: tool.cleaner)), "cleaner-large-min", 640, 460)

        // Uninstaller.
        let apps = base.appendingPathComponent("Apps")
        SelfTest.makeFakeApp(apps.appendingPathComponent("Sketcher.app"), id: "com.example.Sketcher", name: "Sketcher")
        SelfTest.makeFakeApp(apps.appendingPathComponent("Notes Pro.app"), id: "com.example.NotesPro", name: "Notes Pro")
        for rel in ["Library/Application Support/com.example.Sketcher/data.db", "Library/Preferences/com.example.Sketcher.plist", "Library/Caches/com.example.Sketcher/c"] {
            let u = home.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: u.path, contents: Data(count: 20_000))
        }
        let un = tool.uninstaller
        un.roots = CleanerRoots(home: home.path, system: home.appendingPathComponent("System").path)
        System.stubInstalledApps = [apps.appendingPathComponent("Sketcher.app").path, apps.appendingPathComponent("Notes Pro.app").path].compactMap {
            if case .success(let i) = RemovableItem.read($0) { return i }; return nil
        }
        un.loadList()
        SelfTest.wait(10) { !un.loading && !un.items.isEmpty }
        un.view = .list
        save(AnyView(UninstallerView(session: un)), "uninstaller-list-laptop", 900, 640)
        save(AnyView(UninstallerView(session: un)), "uninstaller-list-min", 600, 440)
        un.view = .drop
        save(AnyView(UninstallerView(session: un)), "uninstaller-drop-min", 600, 440)
        un.view = .list
        let dl = home.appendingPathComponent("Downloads")
        try? FileManager.default.createDirectory(at: dl, withIntermediateDirectories: true)
        for n in ["Editor 2.4.dmg", "Driver Installer.pkg"] { FileManager.default.createFile(atPath: dl.appendingPathComponent(n).path, contents: Data(count: 50_000)) }
        un.findInstallers()
        SelfTest.wait(10) { un.showInstallers }
        un.showInstallers = false
        save(AnyView(InstallersView(session: un)), "uninstaller-installers-min", 520, 300)
        un.add([apps.appendingPathComponent("Sketcher.app").path])
        save(AnyView(UninstallerView(session: un)), "uninstaller-review-laptop", 900, 640)
        save(AnyView(UninstallerView(session: un)), "uninstaller-review-min", 600, 440)

        System.stubDiskVolumes = []; System.stubSnapshots = []; System.stubContainerVolumes = []; System.stubInstalledApps = []
    }

    /// A small generated picture (a gradient with a circle) for preview snapshots.
    static func writeSamplePicture(_ url: URL, shade: CGFloat) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let ctx = CGContext(data: nil, width: 480, height: 320, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        for y in 0..<32 { ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4 + CGFloat(y) / 80, blue: shade + CGFloat(y) / 100, alpha: 1)); ctx.fill(CGRect(x: 0, y: y * 10, width: 480, height: 10)) }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.85, blue: 0.3, alpha: 1)); ctx.fillEllipse(in: CGRect(x: 300, y: 180, width: 100, height: 100))
        guard let img = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }
}
